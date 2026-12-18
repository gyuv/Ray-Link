#import "RLADBClient.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <sys/stat.h>

@implementation RLMdnsServiceInfo
@end

@interface RLADBClient () {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *_devicePropCache;
}
@property (nonatomic, assign, readwrite) BOOL didStartServer;
@property (nonatomic, copy, nullable, readwrite) NSString *resolvedAdbExecutable;
@end

@implementation RLADBClient

+ (instancetype)shared {
    static RLADBClient *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[RLADBClient alloc] init];
    });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        const char *envPort = getenv("ANDROID_ADB_SERVER_PORT");
        _serverPort = (envPort && atoi(envPort) > 0) ? (uint16_t)atoi(envPort) : 5037;
        _devicePropCache = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark - ADB Binary Discovery & Installer

- (nullable NSString *)findAdbExecutable {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *custom = [RLAppSettings shared].customAdbPath;
    if (custom.length > 0) [candidates addObject:custom];

    NSString *appSupportAdb = [[RLAppSettings appSupportDirectory] stringByAppendingPathComponent:@"platform-tools/adb"];
    [candidates addObject:appSupportAdb];

    const char *ah = getenv("ANDROID_HOME");
    if (ah) [candidates addObject:[[NSString stringWithUTF8String:ah] stringByAppendingPathComponent:@"platform-tools/adb"]];
    const char *asr = getenv("ANDROID_SDK_ROOT");
    if (asr) [candidates addObject:[[NSString stringWithUTF8String:asr] stringByAppendingPathComponent:@"platform-tools/adb"]];

    [candidates addObject:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Android/sdk/platform-tools/adb"]];
    [candidates addObject:@"/opt/homebrew/bin/adb"];
    [candidates addObject:@"/usr/local/bin/adb"];

    const char *pathEnv = getenv("PATH");
    if (pathEnv) {
        for (NSString *dir in [[NSString stringWithUTF8String:pathEnv] componentsSeparatedByString:@":"]) {
            if (dir.length > 0) [candidates addObject:[dir stringByAppendingPathComponent:@"adb"]];
        }
    }

    for (NSString *p in candidates) {
        if ([fm isExecutableFileAtPath:p]) {
            _resolvedAdbExecutable = p;
            return p;
        }
    }
    return nil;
}

- (void)installOfficialPlatformToolsWithProgress:(void (^)(double progress, NSString *status))progress
                                        completion:(void (^)(BOOL success, NSString * _Nullable errorMsg))completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (progress) progress(0.1, @"Downloading Google platform-tools (macOS Universal)...");
    });
    NSURL *url = [NSURL URLWithString:@"https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"];
    NSURLSessionDownloadTask *task = [[NSURLSession sharedSession] downloadTaskWithURL:url
        completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
            if (error || !location) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, error.localizedDescription ?: @"Download failed");
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (progress) progress(0.7, @"Extracting adb...");
            });
            NSString *destDir = [RLAppSettings appSupportDirectory];
            NSString *ptDir = [destDir stringByAppendingPathComponent:@"platform-tools"];
            [[NSFileManager defaultManager] removeItemAtPath:ptDir error:nil];

            NSTask *unzip = [[NSTask alloc] init];
            unzip.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
            unzip.arguments = @[@"-x", @"-k", location.path, destDir];
            NSError *taskErr = nil;
            [unzip launchAndReturnError:&taskErr];
            [unzip waitUntilExit];

            NSString *adbBin = [ptDir stringByAppendingPathComponent:@"adb"];
            BOOL ok = (unzip.terminationStatus == 0 && [[NSFileManager defaultManager] isExecutableFileAtPath:adbBin]);
            if (ok) {
                self->_resolvedAdbExecutable = adbBin;
                chmod(adbBin.UTF8String, 0755);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (progress) progress(1.0, ok ? @"adb ready" : @"Failed");
                if (completion) completion(ok, ok ? nil : (taskErr.localizedDescription ?: @"Unzip failed"));
            });
        }];
    [task resume];
}

#pragma mark - Protocol Framing & Static Parsers

+ (NSData *)encodeRequestFrame:(NSString *)payload {
    NSData *utf = [payload dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSString *hdr = [NSString stringWithFormat:@"%04lx", (unsigned long)utf.length];
    NSMutableData *out = [[hdr dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
    [out appendData:utf];
    return out;
}

+ (nullable NSArray<RLDevice *> *)parseDevicesLOutput:(NSString *)output {
    NSMutableArray<RLDevice *> *devices = [NSMutableArray array];
    for (NSString *rawLine in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (line.length == 0) continue;
        NSArray<NSString *> *parts = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSMutableArray<NSString *> *tokens = [NSMutableArray array];
        for (NSString *p in parts) if (p.length > 0) [tokens addObject:p];
        if (tokens.count < 2) continue;

        NSString *serial = tokens[0];
        NSString *state = tokens[1];
        NSString *model = nil;
        uint64_t tid = 0;

        for (NSUInteger i = 2; i < tokens.count; i++) {
            NSString *t = tokens[i];
            if ([t hasPrefix:@"model:"]) {
                model = [[t substringFromIndex:6] stringByReplacingOccurrencesOfString:@"_" withString:@" "];
            } else if ([t hasPrefix:@"transport_id:"]) {
                tid = (uint64_t)[[t substringFromIndex:13] longLongValue];
            }
        }

        BOOL isWiFi = [serial containsString:@":"] || [serial hasPrefix:@"adb-"];
        RLDevice *d = [[RLDevice alloc] init];
        d.deviceId = [NSString stringWithFormat:@"android:%@", serial];
        d.adbSerial = serial;
        d.adbTransportId = tid;
        d.platform = RLPlatformAndroid;
        d.transport = isWiFi ? RLTransportWiFi : RLTransportUSB;
        d.modelName = model ?: @"Android Device";
        d.displayName = model ?: serial;
        d.osVersion = @"Android";
        d.isAuthorized = [state isEqualToString:@"device"];
        if ([state isEqualToString:@"device"]) {
            d.statusText = isWiFi ? @"Ready · Wi-Fi (ADB)" : @"Ready · USB (ADB)";
        } else if ([state isEqualToString:@"unauthorized"]) {
            d.statusText = @"Unauthorized · Tap Allow USB Debugging";
        } else {
            d.statusText = [NSString stringWithFormat:@"Status: %@", state];
        }
        [devices addObject:d];
    }
    return devices;
}

+ (nullable NSString *)parseWlanIPFromOutput:(NSString *)ipOutput {
    for (NSString *rawLine in [ipOutput componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![line hasPrefix:@"inet "]) continue;
        NSString *rest = [line substringFromIndex:5];
        NSRange slash = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/ "]];
        NSString *addr = (slash.location != NSNotFound) ? [rest substringToIndex:slash.location] : rest;
        if ([addr hasPrefix:@"127."] || [addr hasPrefix:@"169.254."]) continue;
        NSArray<NSString *> *octets = [addr componentsSeparatedByString:@"."];
        if (octets.count == 4) return addr;
    }
    return nil;
}

+ (NSArray<RLMdnsServiceInfo *> *)parseMdnsServicesOutput:(NSString *)output {
    NSMutableArray<RLMdnsServiceInfo *> *out = [NSMutableArray array];
    for (NSString *line in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSArray<NSString *> *cols = [line componentsSeparatedByString:@"\t"];
        if (cols.count < 3) continue;
        NSString *host = @"";
        uint16_t port = 0;
        if (![self parseEndpoint:cols[2] outHost:&host outPort:&port]) continue;
        RLMdnsServiceInfo *info = [[RLMdnsServiceInfo alloc] init];
        info.name = [cols[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        info.kind = [cols[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        info.host = host;
        info.port = port;
        [out addObject:info];
    }
    return out;
}

+ (BOOL)parseEndpoint:(NSString *)endpoint outHost:(NSString * _Nonnull * _Nonnull)outHost outPort:(uint16_t *)outPort {
    NSString *s = [endpoint stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange colon = [s rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location == NSNotFound || colon.location == 0) return NO;
    NSString *h = [[s substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSString *pStr = [[s substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSInteger p = [pStr integerValue];
    if (h.length == 0 || h.length > 253 || p <= 0 || p > 65535) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    if ([h rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) return NO;
    *outHost = h;
    *outPort = (uint16_t)p;
    return YES;
}

+ (NSString *)wirelessQRPayloadWithName:(NSString *)name password:(NSString *)password {
    return [NSString stringWithFormat:@"WIFI:T:ADB;S:%@;P:%@;;", name, password];
}

#pragma mark - Low-Level TCP ADB Socket

- (int)connectToAdbServerTimeoutSec:(int)timeoutSec {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct timeval tv = { .tv_sec = timeoutSec, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = inet_addr("127.0.0.1");
    addr.sin_port = htons(_serverPort);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static BOOL RLADBReadExact(int fd, void *buf, size_t len) {
    size_t got = 0;
    while (got < len) {
        ssize_t n = recv(fd, (uint8_t *)buf + got, len - got, 0);
        if (n <= 0) return NO;
        got += (size_t)n;
    }
    return YES;
}

static BOOL RLADBWriteAll(int fd, const void *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, (const uint8_t *)buf + sent, len - sent, 0);
        if (n <= 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

- (nullable NSData *)readFrameFromFD:(int)fd {
    char lenHex[5] = {0};
    if (!RLADBReadExact(fd, lenHex, 4)) return nil;
    unsigned int len = 0;
    if (sscanf(lenHex, "%4x", &len) != 1) return nil;
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    if (len > 0 && !RLADBReadExact(fd, buf.mutableBytes, len)) return nil;
    return buf;
}

- (BOOL)readStatusFromFD:(int)fd error:(NSError **)error {
    char status[5] = {0};
    if (!RLADBReadExact(fd, status, 4)) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:1 userInfo:@{NSLocalizedDescriptionKey: @"ADB socket closed"}];
        return NO;
    }
    if (memcmp(status, "OKAY", 4) == 0) return YES;
    if (memcmp(status, "FAIL", 4) == 0) {
        NSData *msgData = [self readFrameFromFD:fd];
        NSString *msg = msgData ? [[NSString alloc] initWithData:msgData encoding:NSUTF8StringEncoding] : @"ADB FAIL";
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:2 userInfo:@{NSLocalizedDescriptionKey: msg ?: @"ADB FAIL"}];
        return NO;
    }
    if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Unexpected ADB status"}];
    return NO;
}

- (nullable NSData *)hostQuery:(NSString *)query timeoutSec:(int)timeoutSec error:(NSError **)error {
    int fd = [self connectToAdbServerTimeoutSec:timeoutSec];
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:4 userInfo:@{NSLocalizedDescriptionKey: @"ADB server not running"}];
        return nil;
    }
    NSData *req = [RLADBClient encodeRequestFrame:query];
    if (!RLADBWriteAll(fd, req.bytes, req.length) || ![self readStatusFromFD:fd error:error]) {
        close(fd);
        return nil;
    }
    NSData *payload = [self readFrameFromFD:fd];
    close(fd);
    return payload;
}

- (BOOL)ensureServerRunning:(NSError **)error {
    int probe = [self connectToAdbServerTimeoutSec:1];
    if (probe >= 0) {
        close(probe);
        return YES;
    }
    NSString *adb = [self findAdbExecutable];
    if (!adb) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:404 userInfo:@{NSLocalizedDescriptionKey: @"adb is not installed yet"}];
        return NO;
    }
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:adb];
    t.arguments = @[@"start-server"];
    [t launchAndReturnError:error];
    [t waitUntilExit];
    if (t.terminationStatus == 0) {
        _didStartServer = YES;
        return YES;
    }
    return NO;
}

- (void)stopServerIfStartedByUs {
    if (_didStartServer) {
        [self hostQuery:@"host:kill" timeoutSec:2 error:nil];
        _didStartServer = NO;
    }
}

#pragma mark - Device Operations

- (NSArray<RLDevice *> *)listDevices:(NSError **)error {
    if (![self ensureServerRunning:error]) return @[];
    NSData *d = [self hostQuery:@"host:devices-l" timeoutSec:3 error:error];
    if (!d) return @[];
    NSString *txt = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    NSArray<RLDevice *> *list = [RLADBClient parseDevicesLOutput:txt] ?: @[];
    for (RLDevice *dev in list) {
        if (dev.isAuthorized) {
            NSDictionary *cached = _devicePropCache[dev.adbSerial];
            if (cached) {
                if ([cached[@"name"] length] > 0) dev.displayName = cached[@"name"];
                if ([cached[@"ver"] length] > 0) dev.osVersion = cached[@"ver"];
                continue;
            }
            NSString *props = [self shellOnSerial:dev.adbSerial
                                          command:@"getprop ro.product.marketname; echo '|'; getprop ro.product.model; echo '|'; getprop ro.build.version.release"
                                            error:nil];
            if (props.length > 0) {
                NSArray *parts = [props componentsSeparatedByString:@"|"];
                if (parts.count >= 3) {
                    NSString *mkt = [parts[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    NSString *mdl = [parts[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    NSString *ver = [parts[2] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (mkt.length > 0) dev.displayName = mkt;
                    else if (mdl.length > 0) dev.displayName = mdl;
                    if (ver.length > 0) dev.osVersion = [NSString stringWithFormat:@"Android %@", ver];
                    _devicePropCache[dev.adbSerial] = @{
                        @"name": dev.displayName ?: @"",
                        @"ver": dev.osVersion ?: @"",
                    };
                }
            }
        }
    }
    return list;
}

- (int)openDeviceService:(NSString *)service serial:(NSString *)serial error:(NSError **)error {
    int fd = [self connectToAdbServerTimeoutSec:10];
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:4 userInfo:@{NSLocalizedDescriptionKey: @"ADB server unavailable"}];
        return -1;
    }
    NSData *tReq = [RLADBClient encodeRequestFrame:[NSString stringWithFormat:@"host:transport:%@", serial]];
    if (!RLADBWriteAll(fd, tReq.bytes, tReq.length) || ![self readStatusFromFD:fd error:error]) {
        close(fd);
        return -1;
    }
    NSData *sReq = [RLADBClient encodeRequestFrame:service];
    if (!RLADBWriteAll(fd, sReq.bytes, sReq.length) || ![self readStatusFromFD:fd error:error]) {
        close(fd);
        return -1;
    }
    return fd;
}

- (nullable NSString *)shellOnSerial:(NSString *)serial command:(NSString *)cmd error:(NSError **)error {
    int fd = [self openDeviceService:[NSString stringWithFormat:@"shell:%@", cmd] serial:serial error:error];
    if (fd < 0) return nil;
    NSMutableData *out = [NSMutableData data];
    uint8_t buf[4096];
    ssize_t n;
    while ((n = recv(fd, buf, sizeof(buf), 0)) > 0) {
        [out appendBytes:buf length:(NSUInteger)n];
        if (out.length > 262144) break;
    }
    close(fd);
    return [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding];
}

- (BOOL)pushData:(NSData *)data toRemotePath:(NSString *)remotePath serial:(NSString *)serial error:(NSError **)error {
    int fd = [self openDeviceService:@"sync:" serial:serial error:error];
    if (fd < 0) return NO;

    NSString *spec = [NSString stringWithFormat:@"%@,33188", remotePath]; // 0100644
    NSData *specData = [spec dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t specLenLE = CFSwapInt32HostToLittle((uint32_t)specData.length);
    NSMutableData *sendHdr = [NSMutableData dataWithBytes:"SEND" length:4];
    [sendHdr appendBytes:&specLenLE length:4];
    [sendHdr appendData:specData];
    if (!RLADBWriteAll(fd, sendHdr.bytes, sendHdr.length)) { close(fd); return NO; }

    const size_t chunkMax = 64 * 1024;
    size_t offset = 0;
    while (offset < data.length) {
        size_t chunkLen = MIN(chunkMax, data.length - offset);
        uint32_t chunkLenLE = CFSwapInt32HostToLittle((uint32_t)chunkLen);
        if (!RLADBWriteAll(fd, "DATA", 4) ||
            !RLADBWriteAll(fd, &chunkLenLE, 4) ||
            !RLADBWriteAll(fd, (const uint8_t *)data.bytes + offset, chunkLen)) {
            close(fd);
            return NO;
        }
        offset += chunkLen;
    }

    uint32_t mtimeLE = CFSwapInt32HostToLittle((uint32_t)[[NSDate date] timeIntervalSince1970]);
    if (!RLADBWriteAll(fd, "DONE", 4) || !RLADBWriteAll(fd, &mtimeLE, 4)) {
        close(fd);
        return NO;
    }

    uint8_t reply[8] = {0};
    BOOL ok = RLADBReadExact(fd, reply, 8) && memcmp(reply, "OKAY", 4) == 0;
    RLADBWriteAll(fd, "QUIT\0\0\0\0", 8);
    close(fd);
    return ok;
}

- (BOOL)pushFileURL:(NSURL *)fileURL toRemoteDir:(NSString *)remoteDir serial:(NSString *)serial progress:(void (^ _Nullable)(double))progress error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfURL:fileURL options:NSDataReadingMappedIfSafe error:error];
    if (!data) return NO;
    NSString *remotePath = [remoteDir stringByAppendingPathComponent:fileURL.lastPathComponent];
    BOOL ok = [self pushData:data toRemotePath:remotePath serial:serial error:error];
    if (progress) progress(1.0);
    return ok;
}

- (BOOL)installAPKAtURL:(NSURL *)apkURL serial:(NSString *)serial error:(NSError **)error {
    NSString *adb = [self findAdbExecutable];
    if (!adb) return NO;
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:adb];
    t.arguments = @[@"-s", serial, @"install", @"-r", apkURL.path];
    [t launchAndReturnError:error];
    [t waitUntilExit];
    return t.terminationStatus == 0;
}

- (BOOL)forwardSerial:(NSString *)serial localPort:(uint16_t)localPort remoteSocket:(NSString *)remoteSocket error:(NSError **)error {
    NSString *q = [NSString stringWithFormat:@"host-serial:%@:forward:tcp:%u;%@", serial, localPort, remoteSocket];
    int fd = [self connectToAdbServerTimeoutSec:5];
    if (fd < 0) return NO;
    NSData *req = [RLADBClient encodeRequestFrame:q];
    BOOL ok = RLADBWriteAll(fd, req.bytes, req.length) && [self readStatusFromFD:fd error:error];
    close(fd);
    return ok;
}

- (void)removeForwardSerial:(NSString *)serial localPort:(uint16_t)localPort {
    NSString *q = [NSString stringWithFormat:@"host-serial:%@:killforward:tcp:%u", serial, localPort];
    int fd = [self connectToAdbServerTimeoutSec:2];
    if (fd >= 0) {
        NSData *req = [RLADBClient encodeRequestFrame:q];
        RLADBWriteAll(fd, req.bytes, req.length);
        close(fd);
    }
}

#pragma mark - Wireless ADB

- (nullable NSString *)switchUSBDeviceToWiFi:(NSString *)serial error:(NSError **)error {
    NSString *ipOut = [self shellOnSerial:serial command:@"ip -f inet addr show wlan0" error:error];
    NSString *ip = [RLADBClient parseWlanIPFromOutput:ipOut ?: @""];
    if (!ip) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:10 userInfo:@{NSLocalizedDescriptionKey: @"Phone is not connected to Wi-Fi (no wlan0 IP)"}];
        return nil;
    }
    int fd = [self openDeviceService:@"tcpip:5555" serial:serial error:error];
    if (fd >= 0) close(fd);
    usleep(800000); // give adbd a moment to restart on port 5555
    NSString *reply = nil;
    if ([self connectWiFiEndpoint:ip port:5555 replyOut:&reply]) {
        return [NSString stringWithFormat:@"%@:5555", ip];
    }
    if (error) *error = [NSError errorWithDomain:@"RayLinkADB" code:11 userInfo:@{NSLocalizedDescriptionKey: reply ?: @"Failed to connect over Wi-Fi"}];
    return nil;
}

- (BOOL)connectWiFiEndpoint:(NSString *)host port:(uint16_t)port replyOut:(NSString * _Nullable * _Nullable)replyOut {
    NSError *err = nil;
    NSData *d = [self hostQuery:[NSString stringWithFormat:@"host:connect:%@:%u", host, port] timeoutSec:15 error:&err];
    NSString *txt = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : err.localizedDescription;
    if (replyOut) *replyOut = txt;
    return [txt hasPrefix:@"connected to"] || [txt hasPrefix:@"already connected to"];
}

- (BOOL)pairWiFiEndpoint:(NSString *)host port:(uint16_t)port code:(NSString *)code replyOut:(NSString * _Nullable * _Nullable)replyOut {
    NSError *err = nil;
    NSString *cleanCode = [code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSData *d = [self hostQuery:[NSString stringWithFormat:@"host:pair:%@:%@:%u", cleanCode, host, port] timeoutSec:20 error:&err];
    NSString *txt = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : err.localizedDescription;
    if (replyOut) *replyOut = txt;
    return [txt hasPrefix:@"Successfully paired"];
}

- (NSArray<RLMdnsServiceInfo *> *)mdnsServices {
    NSData *d = [self hostQuery:@"host:mdns:services" timeoutSec:3 error:nil];
    if (!d) return @[];
    NSString *txt = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    return [RLADBClient parseMdnsServicesOutput:txt];
}

#pragma mark - Android Apps Launcher

- (NSArray<RLAndroidApp *> *)listLaunchableAppsForSerial:(NSString *)serial {
    NSString *out = [self shellOnSerial:serial command:@"pm list packages -3" error:nil] ?: @"";
    NSMutableArray<RLAndroidApp *> *apps = [NSMutableArray array];
    for (NSString *raw in [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![line hasPrefix:@"package:"]) continue;
        NSString *pkg = [line substringFromIndex:8];
        if (pkg.length == 0) continue;
        RLAndroidApp *app = [[RLAndroidApp alloc] init];
        app.packageName = pkg;
        NSArray<NSString *> *segs = [pkg componentsSeparatedByString:@"."];
        NSString *pretty = segs.lastObject ?: pkg;
        app.label = [pretty capitalizedString];
        [apps addObject:app];
    }
    [apps sortUsingComparator:^NSComparisonResult(RLAndroidApp *a, RLAndroidApp *b) {
        return [a.label caseInsensitiveCompare:b.label];
    }];
    return apps;
}

- (void)launchPackage:(NSString *)packageName serial:(NSString *)serial {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *cmd = [NSString stringWithFormat:@"monkey -p %@ -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1", packageName];
        [self shellOnSerial:serial command:cmd error:nil];
    });
}

@end
