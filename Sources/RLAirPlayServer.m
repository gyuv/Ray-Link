#import "RLAirPlayServer.h"
#import "ThirdParty/playfair/playfair.h"
#import "ThirdParty/tweetnacl/tweetnacl.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#include <dns_sd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <ifaddrs.h>
#include <fcntl.h>
#include <poll.h>
#import <AppKit/AppKit.h>

// Deterministic seed override used ONLY by unit tests under lock
static const uint8_t *gTestSeedOverride = NULL;
void RLAirPlaySetTestSeed(const uint8_t *seed32) { gTestSeedOverride = seed32; }

static void RLEd25519KeypairFromSeed(const uint8_t seed32[32], uint8_t pk[32], uint8_t sk[64]) {
    // TweetNaCl crypto_sign_keypair reads 32 random bytes; we mirror its exact clamping & scalarbase
    // by calling crypto_sign_keypair while randombytes is untouched for production, or deriving via TweetNaCl.
    // Even simpler: temporarily hook? No, let's check: TweetNaCl's crypto_sign_keypair calls randombytes(sk, 32).
    // We declare our own hook in RayLinkModels.m? Wait: randombytes is in RayLinkModels.m!
    // Let's keep production 100% clean and support test seed via a weak/extern pointer!
    extern void RLSetRandomBytesOverride(const uint8_t *bytes, size_t len);
    RLSetRandomBytesOverride(seed32, 32);
    crypto_sign_keypair(pk, sk);
    RLSetRandomBytesOverride(NULL, 0);
}

#pragma mark - RLAirPlayIdentity

@implementation RLAirPlayIdentity

+ (instancetype)loadOrCreateInDirectory:(NSString *)dir {
    NSString *path = [dir stringByAppendingPathComponent:@"airplay.json"];
    NSData *raw = [NSData dataWithContentsOfFile:path];
    if (raw) {
        NSDictionary *d = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
        NSString *seedHex = d[@"seed"];
        NSString *mac = d[@"mac"];
        NSData *seed = RLDataFromHexString(seedHex ?: @"");
        if (seed.length == 32 && mac.length == 17) {
            return [[RLAirPlayIdentity alloc] initWithSeed32:seed macAddress:mac];
        }
    }
    uint8_t seedBytes[32];
    arc4random_buf(seedBytes, sizeof(seedBytes));
    uint8_t macBytes[6];
    arc4random_buf(macBytes, sizeof(macBytes));
    macBytes[0] = (macBytes[0] & 0xFE) | 0x02; // locally administered unicast
    NSString *mac = [NSString stringWithFormat:@"%02X:%02X:%02X:%02X:%02X:%02X",
                     macBytes[0], macBytes[1], macBytes[2], macBytes[3], macBytes[4], macBytes[5]];
    NSData *seed = [NSData dataWithBytes:seedBytes length:32];
    NSDictionary *saveObj = @{@"seed": RLHexStringFromData(seed), @"mac": mac};
    NSData *outData = [NSJSONSerialization dataWithJSONObject:saveObj options:NSJSONWritingPrettyPrinted error:nil];
    if (outData) [outData writeToFile:path atomically:YES];
    return [[RLAirPlayIdentity alloc] initWithSeed32:seed macAddress:mac];
}

- (instancetype)initWithSeed32:(NSData *)seed macAddress:(NSString *)mac {
    if ((self = [super init])) {
        uint8_t pk[32], sk[64];
        RLEd25519KeypairFromSeed((const uint8_t *)seed.bytes, pk, sk);
        _publicKey = [NSData dataWithBytes:pk length:32];
        _secretKey = [NSData dataWithBytes:sk length:64];
        _macAddress = [mac copy];
    }
    return self;
}

@end

#pragma mark - RLAirPlayPairVerify

@interface RLAirPlayPairVerify () {
    uint8_t _oursSecret[32];
    uint8_t _theirsX[32];
    uint8_t _theirsEd[32];
    BOOL _hasStep1;
}
@end

@implementation RLAirPlayPairVerify

+ (NSData *)ctrTransform:(NSData *)data secret:(NSData *)secret {
    NSData *key = RLSHA512_16(@[[@"Pair-Verify-AES-Key" dataUsingEncoding:NSUTF8StringEncoding], secret]);
    NSData *iv  = RLSHA512_16(@[[@"Pair-Verify-AES-IV" dataUsingEncoding:NSUTF8StringEncoding], secret]);
    return [RLAirPlayServer aes128CTRTransform:data key:key iv:iv];
}

- (NSData *)handleBody:(NSData *)body identity:(RLAirPlayIdentity *)identity {
    return [self handleBody:body identity:identity fixedX25519Secret:nil];
}

- (NSData *)handleBody:(NSData *)body identity:(RLAirPlayIdentity *)identity fixedX25519Secret:(nullable NSData *)fixedSecret {
    const uint8_t *b = (const uint8_t *)body.bytes;
    if (body.length == 68 && b[0] == 1) {
        memcpy(_theirsX, b + 4, 32);
        memcpy(_theirsEd, b + 36, 32);
        if (fixedSecret.length == 32) {
            memcpy(_oursSecret, fixedSecret.bytes, 32);
        } else {
            arc4random_buf(_oursSecret, 32);
        }
        uint8_t oursPub[32];
        crypto_scalarmult_base(oursPub, _oursSecret);

        uint8_t shared[32];
        crypto_scalarmult(shared, _oursSecret, _theirsX);
        _sharedSecret = [NSData dataWithBytes:shared length:32];
        _hasStep1 = YES;

        // Sign oursPub || theirsX with Ed25519
        uint8_t msg[64];
        memcpy(msg, oursPub, 32);
        memcpy(msg + 32, _theirsX, 32);

        uint8_t signedMsg[64 + 64];
        unsigned long long smlen = 0;
        crypto_sign(signedMsg, &smlen, msg, 64, (const uint8_t *)identity.secretKey.bytes);
        NSData *sig = [NSData dataWithBytes:signedMsg length:64];
        NSData *encSig = [RLAirPlayPairVerify ctrTransform:sig secret:_sharedSecret];

        NSMutableData *out = [NSMutableData dataWithCapacity:64];
        [out appendBytes:oursPub length:32];
        [out appendData:encSig];
        return out;
    }
    if (body.length == 68 && b[0] == 0 && _hasStep1 && _sharedSecret) {
        // Skip first 64 bytes of keystream, decrypt client signature (non-fatal if mismatch)
        NSMutableData *streamBuf = [NSMutableData dataWithLength:64];
        [streamBuf appendBytes:b + 4 length:64];
        NSData *dec = [RLAirPlayPairVerify ctrTransform:streamBuf secret:_sharedSecret];
        if (dec.length == 128) {
            uint8_t oursPub[32];
            crypto_scalarmult_base(oursPub, _oursSecret);
            uint8_t signedClient[64 + 64];
            memcpy(signedClient, (const uint8_t *)dec.bytes + 64, 64);
            memcpy(signedClient + 64, _theirsX, 32);
            memcpy(signedClient + 96, oursPub, 32);
            uint8_t opened[128];
            unsigned long long mlen = 0;
            if (crypto_sign_open(opened, &mlen, signedClient, 128, _theirsEd) != 0) {
                NSLog(@"raylink-airplay: pair-verify signature mismatch (continuing)");
            }
        }
    }
    return [NSData data];
}

@end

#pragma mark - RLAirPlayFairPlay

static NSString *const kFairPlayReplies[4] = {
    @"46504c59030102000000008202000f9f3f9e0a2521dbdf312ab2bfb29e8d232b6376a8c818701d22ae93d82737feaf9db4fdf41c2dba9d1f49caaabf6591ac1f7bc6f7e0663d21afe01565953eab81f418ceed095adb7c3d0e254909a79831d49c3982973434facb42c63a1cd911a6fe941a8a6d4a743b46c3a7649e44c78955e49d8155009549c4e2f7a3f6d5ba",
    @"46504c5903010200000000820201cf32a25714b2524f8aa0ad7af164e37bcf4424e200047efc0ad67afcd95ded1c2730bb591b962ed63a9c4ded88ba8fc78de64d91ccfd5c7b56da88e31f5cceafc7431995a01665a54e1939d25b94db64b9e45d8d063e1e6af07e9656162b0efa404275ea5a44d9591c7256b9fbe6513898b80227721988571650942ad946688a",
    @"46504c5903010200000000820202c169a352eeed35b18cdd9c58d64f16c1519a89eb5317bd0d4336cd68f638ff9d016a5b52b7fa9216b2b65482c78444118121a2c7fed83db7119e9182aad7d18c7063e2a457555910af9e0efc76347d164043807f581ee4fbe42ca9dedc1b5eb2a3aa3d2ecd59e7eee70b3629f22afd161d877353ddb99adc8e07006e56f850ce",
    @"46504c59030102000000008202039001e1727e0f57f9f5880db104a6257a23f5cfff1abbe1e93045251afb97eb9fc0011ebe0f3a81df5b691d76acb2f7a5c708e3d328f56bb39dbde5f29c8a17f481487e3ae863c678325422e6f78e166d18aa7fd636258bce28726f661f738893ce44311e4be6c0535193e5ef72e8686233729c227d820c999445d89246c8c359"
};

@interface RLAirPlayFairPlay ()
@property (nonatomic, strong, nullable) NSData *keyMsg;
@end

@implementation RLAirPlayFairPlay

- (nullable NSData *)handleSetupBody:(NSData *)body {
    const uint8_t *b = (const uint8_t *)body.bytes;
    if (body.length < 5 || b[4] != 0x03) return nil;
    if (body.length == 16) {
        _keyMsg = nil;
        uint8_t idx = b[14];
        if (idx < 4) {
            return RLDataFromHexString(kFairPlayReplies[idx]);
        }
        return nil;
    }
    if (body.length == 164) {
        _keyMsg = [body copy];
        NSMutableData *out = [RLDataFromHexString(@"46504c590301040000000014") mutableCopy];
        [out appendBytes:b + 144 length:20];
        return out;
    }
    return nil;
}

- (nullable NSData *)decryptEKey:(NSData *)ekey {
    if (!_keyMsg || _keyMsg.length != 164 || ekey.length != 72) return nil;
    uint8_t outKey[16];
    uint8_t msgCopy[164];
    uint8_t ekeyCopy[72];
    memcpy(msgCopy, _keyMsg.bytes, 164);
    memcpy(ekeyCopy, ekey.bytes, 72);
    playfair_decrypt(msgCopy, ekeyCopy, outKey);
    return [NSData dataWithBytes:outKey length:16];
}

@end

#pragma mark - RLAirPlayServer

@interface RLAirPlayServer () {
    int _rtspListenFD;
    DNSServiceRef _airplayService;
    DNSServiceRef _raopService;
    dispatch_queue_t _serverQueue;
    RLAirPlayIdentity *_identity;
    NSString *_name;
    BOOL _allowHEVC;
    BOOL _running;

    // Active session handles
    int _mirrorListenFD;
    int _audioDataFD;
    int _audioControlFD;
    int _timingFD;
    uint64_t _sessionGen;
    NSString *_activePeerIP;
}
@end

@implementation RLAirPlayServer

- (instancetype)init {
    if ((self = [super init])) {
        _rtspListenFD = -1;
        _mirrorListenFD = -1;
        _audioDataFD = -1;
        _audioControlFD = -1;
        _timingFD = -1;
        _serverQueue = dispatch_queue_create("com.gyuv.raylink.airplay", DISPATCH_QUEUE_CONCURRENT);
        _identity = [RLAirPlayIdentity loadOrCreateInDirectory:[RLAppSettings appSupportDirectory]];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)isRunning {
    return _running;
}

#pragma mark - LAN Reachability & macOS Firewall Helpers

+ (nullable NSString *)primaryWiFiIPv4Address {
    struct ifaddrs *addrs = NULL;
    if (getifaddrs(&addrs) != 0 || !addrs) return nil;
    NSString *fallback = nil;
    NSString *preferred = nil;
    for (struct ifaddrs *p = addrs; p != NULL; p = p->ifa_next) {
        if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET) continue;
        NSString *ifName = [NSString stringWithUTF8String:p->ifa_name];
        if ([ifName isEqualToString:@"lo0"]) continue;
        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *sin = (struct sockaddr_in *)p->ifa_addr;
        inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf));
        NSString *ip = [NSString stringWithUTF8String:buf];
        if ([ip hasPrefix:@"169.254."] || [ip hasPrefix:@"127."]) continue;
        if ([ifName isEqualToString:@"en0"]) {
            preferred = ip;
            break;
        }
        if (!fallback) fallback = ip;
    }
    freeifaddrs(addrs);
    return preferred ?: fallback;
}

+ (BOOL)isLANReachableOnIP:(NSString *)ip port:(uint16_t)port {
    if (ip.length == 0 || port == 0) return NO;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    inet_pton(AF_INET, ip.UTF8String, &addr.sin_addr);

    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    BOOL reachable = NO;
    if (rc == 0) {
        reachable = YES;
    } else if (errno == EINPROGRESS) {
        struct pollfd pfd = { .fd = fd, .events = POLLOUT };
        if (poll(&pfd, 1, 350) > 0 && (pfd.revents & POLLOUT)) {
            int soErr = 0;
            socklen_t slen = sizeof(soErr);
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &slen);
            reachable = (soErr == 0);
        }
    }
    close(fd);
    return reachable;
}

+ (BOOL)isMacOSFirewallEnabled {
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/libexec/ApplicationFirewall/socketfilterfw"];
    t.arguments = @[@"--getglobalstate"];
    NSPipe *pipe = [NSPipe pipe];
    t.standardOutput = pipe;
    t.standardError = pipe;
    if (![t launchAndReturnError:nil]) return NO;
    [t waitUntilExit];
    NSData *d = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *out = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    return [out localizedCaseInsensitiveContainsString:@"enabled"];
}

+ (BOOL)authorizeAppInMacOSFirewallWithError:(NSString * _Nullable * _Nullable)errorMsg {
    NSString *appPath = [[NSBundle mainBundle] bundlePath];
    if (appPath.length == 0 || ![appPath hasSuffix:@".app"]) {
        if (errorMsg) *errorMsg = @"Run from Ray-Link.app to register in macOS Firewall.";
        return NO;
    }
    NSString *escaped = [appPath stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSString *cmd = [NSString stringWithFormat:
        @"/usr/libexec/ApplicationFirewall/socketfilterfw --add \\\"%@\\\" --unblockapp \\\"%@\\\"",
        escaped, escaped];
    NSString *scriptSrc = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", cmd];
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:scriptSrc];
    NSDictionary *errInfo = nil;
    NSAppleEventDescriptor *res = [script executeAndReturnError:&errInfo];
    if (!res) {
        if (errorMsg) *errorMsg = errInfo[NSAppleScriptErrorMessage] ?: @"Administrator permission cancelled.";
        return NO;
    }
    return YES;
}

#pragma mark - Crypto & Frame Static Helpers

+ (NSData *)sessionKeyFromFairPlay:(NSData *)fpKey ecdhSecret:(nullable NSData *)ecdhSecret {
    if (ecdhSecret.length == 32) {
        return RLSHA512_16(@[fpKey, ecdhSecret]);
    }
    return fpKey;
}

+ (void)streamKey:(NSData * _Nonnull * _Nonnull)outKey iv:(NSData * _Nonnull * _Nonnull)outIV fromAESKey:(NSData *)aesKey streamConnectionID:(uint64_t)streamID {
    NSData *kPrefix = [[NSString stringWithFormat:@"AirPlayStreamKey%llu", streamID] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *iPrefix = [[NSString stringWithFormat:@"AirPlayStreamIV%llu", streamID] dataUsingEncoding:NSUTF8StringEncoding];
    *outKey = RLSHA512_16(@[kPrefix, aesKey]);
    *outIV  = RLSHA512_16(@[iPrefix, aesKey]);
}

+ (NSData *)aes128CTRTransform:(NSData *)input key:(NSData *)key iv:(NSData *)iv {
    if (input.length == 0 || key.length != 16 || iv.length != 16) return [NSData data];
    CCCryptorRef cryptor = NULL;
    CCCryptorStatus st = CCCryptorCreateWithMode(
        kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding,
        iv.bytes, key.bytes, 16, NULL, 0, 0, kCCModeOptionCTR_BE, &cryptor);
    if (st != kCCSuccess || !cryptor) return [NSData data];
    NSMutableData *out = [NSMutableData dataWithLength:input.length];
    size_t moved = 0;
    CCCryptorUpdate(cryptor, input.bytes, input.length, out.mutableBytes, out.length, &moved);
    CCCryptorRelease(cryptor);
    return out;
}

+ (NSData *)aes128CBCDecryptWholeBlocks:(NSData *)input key:(NSData *)key iv:(NSData *)iv {
    if (input.length == 0 || key.length != 16 || iv.length != 16) return input;
    size_t blocksLen = (input.length / 16) * 16;
    NSMutableData *out = [input mutableCopy];
    if (blocksLen > 0) {
        size_t outLen = 0;
        CCCrypt(kCCDecrypt, kCCAlgorithmAES, 0,
                key.bytes, 16, iv.bytes,
                input.bytes, blocksLen,
                out.mutableBytes, blocksLen, &outLen);
    }
    return out;
}

+ (nullable NSData *)extractHVCCFromSampleEntry:(NSData *)entry {
    if (entry.length < 35) return nil;
    const uint8_t *b = (const uint8_t *)entry.bytes;
    for (size_t i = 4; i + 4 <= entry.length; i++) {
        if (b[i] == 'h' && b[i+1] == 'v' && b[i+2] == 'c' && b[i+3] == 'C') {
            uint32_t boxSize = ((uint32_t)b[i-4] << 24) | ((uint32_t)b[i-3] << 16) |
                               ((uint32_t)b[i-2] << 8) | (uint32_t)b[i-1];
            if (boxSize < 31 || (i - 4 + boxSize) > entry.length) return nil;
            return [NSData dataWithBytes:b + i + 4 length:boxSize - 8];
        }
    }
    return nil;
}

+ (BOOL)isValidNALChain:(NSData *)data {
    if (data.length < 5) return NO;
    const uint8_t *b = (const uint8_t *)data.bytes;
    size_t pos = 0;
    while (pos + 4 <= data.length) {
        uint32_t sz = ((uint32_t)b[pos] << 24) | ((uint32_t)b[pos+1] << 16) |
                      ((uint32_t)b[pos+2] << 8) | (uint32_t)b[pos+3];
        if (sz == 0 || pos + 4 + sz > data.length || (b[pos + 4] & 0x80) != 0) {
            return NO;
        }
        pos += 4 + sz;
    }
    return pos == data.length;
}

#pragma mark - Start / Stop & mDNS

- (int)bindTCPPort:(uint16_t)port outPort:(uint16_t *)outPort {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, sizeof(yes));

    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons(port);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 8) != 0) {
        close(fd);
        return -1;
    }
    if (outPort) {
        socklen_t len = sizeof(addr);
        getsockname(fd, (struct sockaddr *)&addr, &len);
        *outPort = ntohs(addr.sin_port);
    }
    return fd;
}

- (int)bindUDPPort:(uint16_t *)outPort {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    if (outPort) {
        socklen_t len = sizeof(addr);
        getsockname(fd, (struct sockaddr *)&addr, &len);
        *outPort = ntohs(addr.sin_port);
    }
    return fd;
}

static void RLAppendTXTPair(TXTRecordRef *txt, const char *key, NSString *val) {
    NSData *d = [val dataUsingEncoding:NSUTF8StringEncoding];
    TXTRecordSetValue(txt, key, (uint8_t)d.length, d.bytes);
}

- (BOOL)startWithName:(NSString *)name port:(uint16_t)port allowHEVC:(BOOL)allowHEVC error:(NSError **)error {
    [self stop];
    _name = name.length > 0 ? [name copy] : @"Ray-Link";
    _allowHEVC = allowHEVC;

    uint16_t bound = 0;
    _rtspListenFD = [self bindTCPPort:port outPort:&bound];
    if (_rtspListenFD < 0) {
        NSString *msg = [NSString stringWithFormat:@"Could not open AirPlay port %u. Close other AirPlay receivers and retry.", port];
        if (error) *error = [NSError errorWithDomain:@"RayLinkAirPlay" code:1 userInfo:@{NSLocalizedDescriptionKey: msg}];
        return NO;
    }
    _boundPort = bound;
    _running = YES;
    _sessionGen++;

    [self registerBonjourOnPort:bound];

    uint64_t gen = _sessionGen;
    int listenFD = _rtspListenFD;
    dispatch_async(_serverQueue, ^{
        while (self->_running && self->_sessionGen == gen) {
            struct sockaddr_in peer = {0};
            socklen_t plen = sizeof(peer);
            int clientFD = accept(listenFD, (struct sockaddr *)&peer, &plen);
            if (clientFD < 0) {
                if (!self->_running) break;
                usleep(50000);
                continue;
            }
            int one = 1;
            setsockopt(clientFD, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
            char ipBuf[INET_ADDRSTRLEN] = {0};
            inet_ntop(AF_INET, &peer.sin_addr, ipBuf, sizeof(ipBuf));
            NSString *peerIP = [NSString stringWithUTF8String:ipBuf];
            dispatch_async(self->_serverQueue, ^{
                [self handleRTSPClient:clientFD peerIP:peerIP generation:gen];
            });
        }
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate airPlayServerDidChangeState:RLMirrorStateWaitingAirPlay deviceName:nil];
    });
    return YES;
}

- (void)registerBonjourOnPort:(uint16_t)port {
    NSString *pkHex = RLHexStringFromData(_identity.publicKey);
    NSString *ft = _allowHEVC ? @"0x5A7FFEE6,0x400" : @"0x5A7FFEE6,0x0";

    // _airplay._tcp
    TXTRecordRef txtAir;
    TXTRecordCreate(&txtAir, 256, NULL);
    RLAppendTXTPair(&txtAir, "deviceid", _identity.macAddress);
    RLAppendTXTPair(&txtAir, "features", ft);
    RLAppendTXTPair(&txtAir, "flags", @"0x4");
    RLAppendTXTPair(&txtAir, "model", @"AppleTV3,2");
    RLAppendTXTPair(&txtAir, "pk", pkHex);
    RLAppendTXTPair(&txtAir, "pi", @"2e388006-13ba-4041-9a67-25dd4a43d536");
    RLAppendTXTPair(&txtAir, "srcvers", @"220.68");
    RLAppendTXTPair(&txtAir, "vv", @"2");
    DNSServiceRegister(&_airplayService, 0, 0, _name.UTF8String, "_airplay._tcp", NULL, NULL,
                       htons(port), TXTRecordGetLength(&txtAir), TXTRecordGetBytesPtr(&txtAir), NULL, NULL);
    TXTRecordDeallocate(&txtAir);

    // _raop._tcp (<MACNoColons>@<Name>)
    NSString *cleanMac = [_identity.macAddress stringByReplacingOccurrencesOfString:@":" withString:@""];
    NSString *raopName = [NSString stringWithFormat:@"%@@%@", cleanMac, _name];
    TXTRecordRef txtRaop;
    TXTRecordCreate(&txtRaop, 512, NULL);
    RLAppendTXTPair(&txtRaop, "ch", @"2");
    RLAppendTXTPair(&txtRaop, "cn", @"0,1,2,3");
    RLAppendTXTPair(&txtRaop, "da", @"true");
    RLAppendTXTPair(&txtRaop, "et", @"0,3,5");
    RLAppendTXTPair(&txtRaop, "vv", @"2");
    RLAppendTXTPair(&txtRaop, "ft", ft);
    RLAppendTXTPair(&txtRaop, "am", @"AppleTV3,2");
    RLAppendTXTPair(&txtRaop, "md", @"0,1,2");
    RLAppendTXTPair(&txtRaop, "rhd", @"5.6.0.0");
    RLAppendTXTPair(&txtRaop, "pw", @"false");
    RLAppendTXTPair(&txtRaop, "sf", @"0x4");
    RLAppendTXTPair(&txtRaop, "sr", @"44100");
    RLAppendTXTPair(&txtRaop, "ss", @"16");
    RLAppendTXTPair(&txtRaop, "sv", @"false");
    RLAppendTXTPair(&txtRaop, "tp", @"UDP");
    RLAppendTXTPair(&txtRaop, "txtvers", @"1");
    RLAppendTXTPair(&txtRaop, "vs", @"220.68");
    RLAppendTXTPair(&txtRaop, "vn", @"65537");
    RLAppendTXTPair(&txtRaop, "pk", pkHex);
    DNSServiceRegister(&_raopService, 0, 0, raopName.UTF8String, "_raop._tcp", NULL, NULL,
                       htons(port), TXTRecordGetLength(&txtRaop), TXTRecordGetBytesPtr(&txtRaop), NULL, NULL);
    TXTRecordDeallocate(&txtRaop);
}

- (void)closeMediaSockets {
    if (_mirrorListenFD >= 0) { close(_mirrorListenFD); _mirrorListenFD = -1; }
    if (_audioDataFD >= 0) { close(_audioDataFD); _audioDataFD = -1; }
    if (_audioControlFD >= 0) { close(_audioControlFD); _audioControlFD = -1; }
    if (_timingFD >= 0) { close(_timingFD); _timingFD = -1; }
}

- (void)stop {
    _running = NO;
    _sessionGen++;
    if (_airplayService) { DNSServiceRefDeallocate(_airplayService); _airplayService = NULL; }
    if (_raopService) { DNSServiceRefDeallocate(_raopService); _raopService = NULL; }
    if (_rtspListenFD >= 0) { close(_rtspListenFD); _rtspListenFD = -1; }
    [self closeMediaSockets];
}

#pragma mark - RTSP Session Loop

static BOOL RLReadExact(int fd, void *buf, size_t len) {
    size_t got = 0;
    while (got < len) {
        ssize_t n = recv(fd, (uint8_t *)buf + got, len - got, 0);
        if (n <= 0) return NO;
        got += (size_t)n;
    }
    return YES;
}

static BOOL RLWriteAll(int fd, const void *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, (const uint8_t *)buf + sent, len - sent, 0);
        if (n <= 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

- (void)handleRTSPClient:(int)fd peerIP:(NSString *)peerIP generation:(uint64_t)gen {
    RLAirPlayFairPlay *fairplay = [[RLAirPlayFairPlay alloc] init];
    RLAirPlayPairVerify *pair = [[RLAirPlayPairVerify alloc] init];
    NSData *aesKey = nil;
    NSData *aesIV = nil;

    NSMutableData *readBuf = [NSMutableData dataWithCapacity:4096];
    uint8_t tmp[4096];

    while (_running && _sessionGen == gen) {
        NSRange hdrEnd = [readBuf rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding]
                                      options:0 range:NSMakeRange(0, readBuf.length)];
        while (hdrEnd.location == NSNotFound) {
            ssize_t n = recv(fd, tmp, sizeof(tmp), 0);
            if (n <= 0) goto cleanup;
            [readBuf appendBytes:tmp length:(NSUInteger)n];
            if (readBuf.length > (1 << 20)) goto cleanup;
            hdrEnd = [readBuf rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding]
                                  options:0 range:NSMakeRange(0, readBuf.length)];
        }

        NSData *hdrData = [readBuf subdataWithRange:NSMakeRange(0, hdrEnd.location)];
        [readBuf replaceBytesInRange:NSMakeRange(0, hdrEnd.location + 4) withBytes:NULL length:0];

        NSString *hdrText = [[NSString alloc] initWithData:hdrData encoding:NSUTF8StringEncoding];
        NSArray<NSString *> *lines = [hdrText componentsSeparatedByString:@"\r\n"];
        if (lines.count == 0) continue;
        NSArray<NSString *> *first = [lines[0] componentsSeparatedByString:@" "];
        if (first.count < 2) continue;
        NSString *method = first[0];
        NSString *url = first[1];

        NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
        for (NSUInteger i = 1; i < lines.count; i++) {
            NSRange col = [lines[i] rangeOfString:@":"];
            if (col.location != NSNotFound) {
                NSString *k = [[lines[i] substringToIndex:col.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
                NSString *v = [[lines[i] substringFromIndex:col.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                headers[k] = v;
            }
        }
        NSUInteger contentLen = (NSUInteger)[headers[@"content-length"] integerValue];
        if (contentLen > (1 << 20)) goto cleanup;
        while (readBuf.length < contentLen) {
            ssize_t n = recv(fd, tmp, sizeof(tmp), 0);
            if (n <= 0) goto cleanup;
            [readBuf appendBytes:tmp length:(NSUInteger)n];
        }
        NSData *body = contentLen > 0 ? [readBuf subdataWithRange:NSMakeRange(0, contentLen)] : [NSData data];
        if (contentLen > 0) {
            [readBuf replaceBytesInRange:NSMakeRange(0, contentLen) withBytes:NULL length:0];
        }

        NSString *cseq = headers[@"cseq"] ?: @"0";
        NSString *status = @"200 OK";
        NSMutableDictionary *extraHeaders = [NSMutableDictionary dictionary];
        NSData *respBody = [NSData data];

        if ([method isEqualToString:@"GET"] && [url isEqualToString:@"/info"]) {
            extraHeaders[@"Content-Type"] = @"application/x-apple-binary-plist";
            respBody = [self buildInfoResponseWithContentType:headers[@"content-type"] body:body];
        } else if ([method isEqualToString:@"POST"] && [url isEqualToString:@"/pair-setup"]) {
            extraHeaders[@"Content-Type"] = @"application/octet-stream";
            respBody = _identity.publicKey;
        } else if ([method isEqualToString:@"POST"] && [url isEqualToString:@"/pair-verify"]) {
            extraHeaders[@"Content-Type"] = @"application/octet-stream";
            respBody = [pair handleBody:body identity:_identity];
        } else if ([method isEqualToString:@"POST"] && [url isEqualToString:@"/fp-setup"]) {
            NSData *fpResp = [fairplay handleSetupBody:body];
            if (fpResp) {
                extraHeaders[@"Content-Type"] = @"application/octet-stream";
                respBody = fpResp;
            } else {
                status = @"501 Not Implemented";
            }
        } else if ([method isEqualToString:@"OPTIONS"]) {
            extraHeaders[@"Public"] = @"SETUP, RECORD, FLUSH, TEARDOWN, OPTIONS, GET_PARAMETER, SET_PARAMETER";
        } else if ([method isEqualToString:@"SETUP"]) {
            extraHeaders[@"Content-Type"] = @"application/x-apple-binary-plist";
            respBody = [self handleSetupBody:body peerIP:peerIP fairplay:fairplay pair:pair
                                   outAESKey:&aesKey outAESIV:&aesIV generation:gen];
        } else if ([method isEqualToString:@"GET_PARAMETER"]) {
            NSString *bodyStr = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
            if ([bodyStr containsString:@"volume"]) {
                extraHeaders[@"Content-Type"] = @"text/parameters";
                respBody = [@"volume: 0.000000\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            }
        } else if ([method isEqualToString:@"RECORD"]) {
            extraHeaders[@"Audio-Latency"] = @"11025";
            extraHeaders[@"Audio-Jack-Status"] = @"connected; type=analog";
        } else if ([method isEqualToString:@"TEARDOWN"]) {
            NSDictionary *d = [NSPropertyListSerialization propertyListWithData:body options:0 format:NULL error:nil];
            NSArray *streams = [d isKindOfClass:[NSDictionary class]] ? d[@"streams"] : nil;
            if (!streams || streams.count == 0) {
                [self closeMediaSockets];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.delegate airPlayServerDidChangeState:RLMirrorStateWaitingAirPlay deviceName:nil];
                });
            }
        }

        NSMutableString *respHdr = [NSMutableString stringWithFormat:@"RTSP/1.0 %@\r\nCSeq: %@\r\nServer: AirTunes/220.68\r\n", status, cseq];
        for (NSString *k in extraHeaders) {
            [respHdr appendFormat:@"%@: %@\r\n", k, extraHeaders[k]];
        }
        [respHdr appendFormat:@"Content-Length: %lu\r\n\r\n", (unsigned long)respBody.length];
        NSMutableData *wire = [[respHdr dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [wire appendData:respBody];
        if (!RLWriteAll(fd, wire.bytes, wire.length)) goto cleanup;
    }

cleanup:
    close(fd);
    if ([_activePeerIP isEqualToString:peerIP]) {
        _activePeerIP = nil;
        [self closeMediaSockets];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate airPlayServerDidChangeState:RLMirrorStateWaitingAirPlay deviceName:nil];
        });
    }
}

- (NSData *)buildTXTRecordBytes:(NSArray<NSString *> *)pairs {
    NSMutableData *d = [NSMutableData data];
    for (NSString *item in pairs) {
        NSData *utf = [item dataUsingEncoding:NSUTF8StringEncoding];
        uint8_t len = (uint8_t)MIN((NSUInteger)255, utf.length);
        [d appendBytes:&len length:1];
        [d appendBytes:utf.bytes length:len];
    }
    return d;
}

- (NSData *)buildInfoResponseWithContentType:(nullable NSString *)ct body:(NSData *)body {
    NSMutableDictionary *res = [NSMutableDictionary dictionary];
    NSString *pkHex = RLHexStringFromData(_identity.publicKey);
    uint64_t featLo = 0x5A7FFEE6ULL;
    uint64_t featHi = _allowHEVC ? 0x400ULL : 0ULL;
    NSString *ft = [NSString stringWithFormat:@"0x%llX,0x%llX", featLo, featHi];

    if ([ct containsString:@"binary-plist"] && body.length > 0) {
        NSDictionary *req = [NSPropertyListSerialization propertyListWithData:body options:0 format:NULL error:nil];
        NSString *qual = ([req[@"qualifier"] isKindOfClass:[NSArray class]]) ? [req[@"qualifier"] firstObject] : nil;
        if ([qual isEqualToString:@"txtAirPlay"]) {
            res[@"txtAirPlay"] = [self buildTXTRecordBytes:@[
                [NSString stringWithFormat:@"deviceid=%@", _identity.macAddress],
                [NSString stringWithFormat:@"features=%@", ft],
                @"flags=0x4", @"model=AppleTV3,2",
                [NSString stringWithFormat:@"pk=%@", pkHex],
                @"pi=2e388006-13ba-4041-9a67-25dd4a43d536",
                @"srcvers=220.68", @"vv=2"
            ]];
        } else if ([qual isEqualToString:@"txtRAOP"]) {
            res[@"txtRAOP"] = [self buildTXTRecordBytes:@[
                @"ch=2", @"cn=0,1,2,3", @"da=true", @"et=0,3,5", @"vv=2",
                [NSString stringWithFormat:@"ft=%@", ft],
                @"am=AppleTV3,2", @"md=0,1,2", @"rhd=5.6.0.0", @"pw=false",
                @"sf=0x4", @"sr=44100", @"ss=16", @"sv=false", @"tp=UDP",
                @"txtvers=1", @"vs=220.68", @"vn=65537",
                [NSString stringWithFormat:@"pk=%@", pkHex]
            ]];
        }
        return [NSPropertyListSerialization dataWithPropertyList:res format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] ?: [NSData data];
    }

    res[@"deviceID"] = _identity.macAddress;
    res[@"macAddress"] = _identity.macAddress;
    res[@"pk"] = _identity.publicKey;
    res[@"features"] = @((featHi << 32) | featLo);
    res[@"name"] = _name ?: @"Ray-Link";
    res[@"pi"] = @"2e388006-13ba-4041-9a67-25dd4a43d536";
    res[@"vv"] = @(2);
    res[@"statusFlags"] = @(68);
    res[@"keepAliveLowPower"] = @YES;
    res[@"sourceVersion"] = @"220.68";
    res[@"keepAliveSendStatsAsBody"] = @YES;
    res[@"model"] = @"AppleTV3,2";
    res[@"initialVolume"] = @(0.0);
    res[@"audioLatencies"] = @[
        @{@"type": @100, @"audioType": @"default", @"inputLatencyMicros": @0, @"outputLatencyMicros": @0},
        @{@"type": @101, @"audioType": @"default", @"inputLatencyMicros": @0, @"outputLatencyMicros": @0}
    ];
    res[@"audioFormats"] = @[
        @{@"type": @100, @"audioInputFormats": @(0x3FFFFFC), @"audioOutputFormats": @(0x3FFFFFC)},
        @{@"type": @101, @"audioInputFormats": @(0x3FFFFFC), @"audioOutputFormats": @(0x3FFFFFC)}
    ];
    res[@"displays"] = @[@{
        @"uuid": @"e0ff8a27-6738-3d56-8a16-cc53aacee925",
        @"widthPhysical": @0, @"heightPhysical": @0,
        @"width": @1920, @"height": @1080,
        @"widthPixels": @1920, @"heightPixels": @1080,
        @"rotation": @NO, @"refreshRate": @(1.0 / 60.0),
        @"maxFPS": @60, @"overscanned": @NO, @"features": @14
    }];
    return [NSPropertyListSerialization dataWithPropertyList:res format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] ?: [NSData data];
}

- (NSData *)handleSetupBody:(NSData *)body
                     peerIP:(NSString *)peerIP
                   fairplay:(RLAirPlayFairPlay *)fairplay
                       pair:(RLAirPlayPairVerify *)pair
                  outAESKey:(NSData **)outAESKey
                   outAESIV:(NSData **)outAESIV
                 generation:(uint64_t)gen {
    NSDictionary *req = [NSPropertyListSerialization propertyListWithData:body options:0 format:NULL error:nil];
    if (![req isKindOfClass:[NSDictionary class]]) return [NSData data];
    NSMutableDictionary *res = [NSMutableDictionary dictionary];

    NSData *ekey = req[@"ekey"];
    NSData *eiv = req[@"eiv"];
    if ([ekey isKindOfClass:[NSData class]] && [eiv isKindOfClass:[NSData class]] && eiv.length == 16) {
        NSData *fp = [fairplay decryptEKey:ekey];
        if (!fp) {
            return [NSPropertyListSerialization dataWithPropertyList:res format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] ?: [NSData data];
        }
        *outAESKey = [RLAirPlayServer sessionKeyFromFairPlay:fp ecdhSecret:pair.sharedSecret];
        *outAESIV = eiv;
        _activePeerIP = peerIP;

        NSString *devName = req[@"name"] ?: (req[@"model"] ?: @"iPhone / iPad");
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate airPlayServerDidChangeState:RLMirrorStateConnecting deviceName:devName];
        });

        uint16_t timingPort = 0;
        if (_timingFD >= 0) close(_timingFD);
        _timingFD = [self bindUDPPort:&timingPort];
        if (_timingFD >= 0) {
            res[@"timingPort"] = @(timingPort);
            res[@"eventPort"] = @(0);
            uint16_t theirTimingPort = (uint16_t)[req[@"timingPort"] unsignedLongLongValue];
            if (theirTimingPort > 0) {
                int tfd = _timingFD;
                dispatch_async(_serverQueue, ^{
                    [self runNTPKeepaliveOnFD:tfd peerIP:peerIP port:theirTimingPort generation:gen];
                });
            }
        }
    }

    NSArray *reqStreams = req[@"streams"];
    NSMutableArray *respStreams = [NSMutableArray array];
    if ([reqStreams isKindOfClass:[NSArray class]] && *outAESKey && *outAESIV) {
        for (NSDictionary *st in reqStreams) {
            if (![st isKindOfClass:[NSDictionary class]]) continue;
            uint64_t type = [st[@"type"] unsignedLongLongValue];
            if (type == 110) {
                uint64_t streamID = (uint64_t)[st[@"streamConnectionID"] longLongValue];
                NSData *sKey = nil, *sIV = nil;
                [RLAirPlayServer streamKey:&sKey iv:&sIV fromAESKey:*outAESKey streamConnectionID:streamID];
                if (_mirrorListenFD >= 0) close(_mirrorListenFD);
                uint16_t vPort = 0;
                _mirrorListenFD = [self bindTCPPort:0 outPort:&vPort];
                if (_mirrorListenFD >= 0) {
                    int mfd = _mirrorListenFD;
                    dispatch_async(_serverQueue, ^{
                        [self acceptMirrorVideoOnFD:mfd key:sKey iv:sIV generation:gen];
                    });
                    [respStreams addObject:@{@"dataPort": @(vPort), @"type": @110}];
                }
            } else if (type == 96) {
                if (_audioDataFD >= 0) close(_audioDataFD);
                if (_audioControlFD >= 0) close(_audioControlFD);
                uint16_t dPort = 0, cPort = 0;
                _audioDataFD = [self bindUDPPort:&dPort];
                _audioControlFD = [self bindUDPPort:&cPort];
                uint64_t ct = [st[@"ct"] unsignedLongLongValue];
                if (_audioDataFD >= 0) {
                    int afd = _audioDataFD;
                    NSData *k = *outAESKey, *v = *outAESIV;
                    dispatch_async(_serverQueue, ^{
                        [self runAudioReceiverOnFD:afd key:k iv:v ct:ct generation:gen];
                    });
                    [respStreams addObject:@{@"dataPort": @(dPort), @"controlPort": @(cPort), @"type": @96}];
                }
            }
        }
    }

    if (respStreams.count > 0) res[@"streams"] = respStreams;
    return [NSPropertyListSerialization dataWithPropertyList:res format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] ?: [NSData data];
}

static void RLFillNTPTimestamp(uint8_t *out8) {
    double now = [[NSDate date] timeIntervalSince1970] + 2208988800.0;
    uint32_t sec = (uint32_t)now;
    uint32_t frac = (uint32_t)((now - (double)sec) * 4294967296.0);
    uint32_t beSec = CFSwapInt32HostToBig(sec);
    uint32_t beFrac = CFSwapInt32HostToBig(frac);
    memcpy(out8, &beSec, 4);
    memcpy(out8 + 4, &beFrac, 4);
}

- (void)runNTPKeepaliveOnFD:(int)fd peerIP:(NSString *)peerIP port:(uint16_t)port generation:(uint64_t)gen {
    struct sockaddr_in dst = {0};
    dst.sin_family = AF_INET;
    dst.sin_port = htons(port);
    inet_pton(AF_INET, peerIP.UTF8String, &dst.sin_addr);
    CFTimeInterval lastKeepalive = 0;

    while (_running && _sessionGen == gen && fd == _timingFD) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, 500);
        if (pr > 0 && (pfd.revents & POLLIN)) {
            uint8_t req[64];
            struct sockaddr_in from = {0};
            socklen_t flen = sizeof(from);
            ssize_t n = recvfrom(fd, req, sizeof(req), 0, (struct sockaddr *)&from, &flen);
            if (n >= 32 && (req[1] & 0x7F) == 0x52) {
                uint8_t resp[32] = {0x80, 0xD3, 0x00, 0x07};
                memcpy(resp + 8, req + 24, 8);
                RLFillNTPTimestamp(resp + 16);
                RLFillNTPTimestamp(resp + 24);
                sendto(fd, resp, sizeof(resp), 0, (struct sockaddr *)&from, flen);
            }
        }
        CFTimeInterval now = CFAbsoluteTimeGetCurrent();
        if (now - lastKeepalive >= 3.0) {
            uint8_t pkt[32] = {0x80, 0xD2, 0x00, 0x07};
            RLFillNTPTimestamp(pkt + 24);
            if (sendto(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst)) < 0) break;
            lastKeepalive = now;
        }
    }
}

- (void)acceptMirrorVideoOnFD:(int)listenFD key:(NSData *)key iv:(NSData *)iv generation:(uint64_t)gen {
    while (_running && _sessionGen == gen && listenFD == _mirrorListenFD) {
        struct sockaddr_in peer = {0};
        socklen_t plen = sizeof(peer);
        int vfd = accept(listenFD, (struct sockaddr *)&peer, &plen);
        if (vfd < 0) break;
        int one = 1;
        setsockopt(vfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        int rcvBuf = 1048576;
        setsockopt(vfd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, sizeof(rcvBuf));
        dispatch_async(_serverQueue, ^{
            [self readMirrorVideoFromFD:vfd key:key iv:iv generation:gen];
        });
    }
}

- (void)readMirrorVideoFromFD:(int)fd key:(NSData *)key iv:(NSData *)iv generation:(uint64_t)gen {
    CCCryptorRef cryptor = NULL;
    CCCryptorCreateWithMode(kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding,
                            iv.bytes, key.bytes, 16, NULL, 0, 0, kCCModeOptionCTR_BE, &cryptor);
    uint8_t hdr[128];
    BOOL streamingNotified = NO;

    while (_running && _sessionGen == gen) {
        if (!RLReadExact(fd, hdr, 128)) break;
        uint32_t size = (uint32_t)hdr[0] | ((uint32_t)hdr[1] << 8) | ((uint32_t)hdr[2] << 16) | ((uint32_t)hdr[3] << 24);
        uint8_t kind = hdr[4];
        if (size > (16 << 20)) break;

        NSMutableData *payload = [NSMutableData dataWithLength:size];
        if (size > 0 && !RLReadExact(fd, payload.mutableBytes, size)) break;

        if (kind == 0 && size > 0 && cryptor) {
            NSMutableData *plain = [NSMutableData dataWithLength:size];
            size_t moved = 0;
            CCCryptorUpdate(cryptor, payload.bytes, size, plain.mutableBytes, size, &moved);
            if (![RLAirPlayServer isValidNALChain:plain]) {
                // Retry with restarted keystream
                CCCryptorRef fresh = NULL;
                CCCryptorCreateWithMode(kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding,
                                        iv.bytes, key.bytes, 16, NULL, 0, 0, kCCModeOptionCTR_BE, &fresh);
                NSMutableData *retry = [NSMutableData dataWithLength:size];
                size_t moved2 = 0;
                CCCryptorUpdate(fresh, payload.bytes, size, retry.mutableBytes, size, &moved2);
                if ([RLAirPlayServer isValidNALChain:retry]) {
                    CCCryptorRelease(cryptor);
                    cryptor = fresh;
                    plain = retry;
                } else {
                    CCCryptorRelease(fresh);
                    continue;
                }
            }
            if (!streamingNotified) {
                streamingNotified = YES;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.delegate airPlayServerDidChangeState:RLMirrorStateStreaming deviceName:nil];
                });
            }
            [self.delegate airPlayServerDidReceiveVideoFrame:plain];
        } else if (kind == 1 && size >= 8) {
            float fw = 0, fh = 0;
            memcpy(&fw, hdr + 56, 4);
            memcpy(&fh, hdr + 60, 4);
            uint32_t w = (uint32_t)fw;
            uint32_t h = (uint32_t)fh;
            const uint8_t *p = (const uint8_t *)payload.bytes;
            BOOL isHEVC = (size >= 8 && p[4] == 'h' && p[5] == 'v' && p[6] == 'c' && p[7] == '1');
            NSData *cfg = isHEVC ? [RLAirPlayServer extractHVCCFromSampleEntry:payload] : payload;
            if (cfg) {
                [self.delegate airPlayServerDidReceiveVideoConfig:cfg isHEVC:isHEVC width:w height:h];
            }
        }
    }
    if (cryptor) CCCryptorRelease(cryptor);
    close(fd);
}

- (void)runAudioReceiverOnFD:(int)fd key:(NSData *)key iv:(NSData *)iv ct:(uint64_t)ct generation:(uint64_t)gen {
    uint8_t buf[2048];
    NSMutableDictionary<NSNumber *, NSData *> *reorder = [NSMutableDictionary dictionary];
    BOOL hasNext = NO;
    uint16_t nextSeq = 0;

    while (_running && _sessionGen == gen && fd == _audioDataFD) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n < 12) {
            if (n < 0) break;
            continue;
        }
        if (ct != 8) continue;
        uint16_t seq = ((uint16_t)buf[2] << 8) | (uint16_t)buf[3];
        if (!hasNext) {
            nextSeq = seq;
            hasNext = YES;
        }
        if ((uint16_t)(seq - nextSeq) > 0x8000) continue; // stale packet
        reorder[@(seq)] = [NSData dataWithBytes:buf + 12 length:(NSUInteger)(n - 12)];

        while (YES) {
            NSData *pkt = reorder[@(nextSeq)];
            if (pkt) {
                [reorder removeObjectForKey:@(nextSeq)];
                nextSeq++;
                NSData *plain = [RLAirPlayServer aes128CBCDecryptWholeBlocks:pkt key:key iv:iv];
                if (plain.length > 0) {
                    [self.delegate airPlayServerDidReceiveAudioPacket:plain];
                }
            } else if (reorder.count > 6) {
                nextSeq++;
            } else {
                break;
            }
        }
    }
}

@end
