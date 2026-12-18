#import "RLScrcpySession.h"
#import "RLADBClient.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <unistd.h>

static const uint32_t kCodecH265 = 0x68323635;
static const uint32_t kCodecRAW  = 0x00726177;

@interface RLScrcpySession () {
    int _shellFD;
    int _videoFD;
    int _audioFD;
    int _controlFD;
    uint16_t _forwardPort;
    BOOL _running;
    BOOL _shellEnded;
    uint32_t _videoW;
    uint32_t _videoH;
    BOOL _isHEVC;
    NSLock *_controlWriteLock;
    dispatch_queue_t _workQueue;
}
@property (nonatomic, copy, nullable, readwrite) NSString *activeSerial;
@end

@implementation RLScrcpySession

- (instancetype)init {
    if ((self = [super init])) {
        _shellFD = -1;
        _videoFD = -1;
        _audioFD = -1;
        _controlFD = -1;
        _controlWriteLock = [[NSLock alloc] init];
        _workQueue = dispatch_queue_create("com.gyuv.raylink.scrcpy", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)isRunning { return _running; }
- (uint32_t)videoWidth { return _videoW; }
- (uint32_t)videoHeight { return _videoH; }
- (BOOL)isHEVC { return _isHEVC; }

#pragma mark - Control Message Encoders

+ (NSData *)encodeKeyAction:(uint8_t)action keycode:(int32_t)keycode repeat:(int32_t)repeat meta:(int32_t)meta {
    uint8_t buf[14];
    buf[0] = 0; // TYPE_INJECT_KEYCODE
    buf[1] = action;
    uint32_t kc = CFSwapInt32HostToBig((uint32_t)keycode);
    uint32_t rp = CFSwapInt32HostToBig((uint32_t)repeat);
    uint32_t mt = CFSwapInt32HostToBig((uint32_t)meta);
    memcpy(buf + 2, &kc, 4);
    memcpy(buf + 6, &rp, 4);
    memcpy(buf + 10, &mt, 4);
    return [NSData dataWithBytes:buf length:14];
}

+ (NSData *)encodeText:(NSString *)text {
    NSData *utf = [text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    if (utf.length > 300) {
        // Trim cleanly to <= 300 bytes on UTF-8 boundary
        NSUInteger len = 300;
        const uint8_t *b = utf.bytes;
        while (len > 0 && (b[len] & 0xC0) == 0x80) len--;
        utf = [utf subdataWithRange:NSMakeRange(0, len)];
    }
    NSMutableData *out = [NSMutableData dataWithCapacity:5 + utf.length];
    uint8_t t = 1; // TYPE_INJECT_TEXT
    uint32_t lenBE = CFSwapInt32HostToBig((uint32_t)utf.length);
    [out appendBytes:&t length:1];
    [out appendBytes:&lenBE length:4];
    [out appendData:utf];
    return out;
}

+ (NSData *)encodeTouchAction:(uint8_t)action pointer:(int64_t)pointer x:(int32_t)x y:(int32_t)y width:(uint16_t)w height:(uint16_t)h pressure:(float)pressure {
    uint8_t buf[32] = {0};
    buf[0] = 2; // TYPE_INJECT_TOUCH_EVENT
    buf[1] = action;
    uint64_t ptrBE = CFSwapInt64HostToBig((uint64_t)pointer);
    uint32_t xBE = CFSwapInt32HostToBig((uint32_t)x);
    uint32_t yBE = CFSwapInt32HostToBig((uint32_t)y);
    uint16_t wBE = CFSwapInt16HostToBig(w);
    uint16_t hBE = CFSwapInt16HostToBig(h);
    float clamped = fmaxf(0.0f, fminf(1.0f, pressure));
    uint16_t pVal = (clamped >= 1.0f) ? 0xFFFF : (uint16_t)(clamped * 65536.0f);
    uint16_t pBE = CFSwapInt16HostToBig(pVal);

    memcpy(buf + 2, &ptrBE, 8);
    memcpy(buf + 10, &xBE, 4);
    memcpy(buf + 14, &yBE, 4);
    memcpy(buf + 18, &wBE, 2);
    memcpy(buf + 20, &hBE, 2);
    memcpy(buf + 22, &pBE, 2);
    return [NSData dataWithBytes:buf length:32];
}

+ (NSData *)encodeScrollX:(int32_t)x y:(int32_t)y width:(uint16_t)w height:(uint16_t)h hDelta:(float)hd vDelta:(float)vd {
    uint8_t buf[21] = {0};
    buf[0] = 3; // TYPE_INJECT_SCROLL_EVENT
    uint32_t xBE = CFSwapInt32HostToBig((uint32_t)x);
    uint32_t yBE = CFSwapInt32HostToBig((uint32_t)y);
    uint16_t wBE = CFSwapInt16HostToBig(w);
    uint16_t hBE = CFSwapInt16HostToBig(h);
    float ch = fmaxf(-1.0f, fminf(1.0f, hd / 16.0f));
    float cv = fmaxf(-1.0f, fminf(1.0f, vd / 16.0f));
    int16_t ih = (int16_t)MIN(0x7FFF, (int32_t)(ch * 32768.0f));
    int16_t iv = (int16_t)MIN(0x7FFF, (int32_t)(cv * 32768.0f));
    uint16_t ihBE = CFSwapInt16HostToBig((uint16_t)ih);
    uint16_t ivBE = CFSwapInt16HostToBig((uint16_t)iv);

    memcpy(buf + 1, &xBE, 4);
    memcpy(buf + 5, &yBE, 4);
    memcpy(buf + 9, &wBE, 2);
    memcpy(buf + 11, &hBE, 2);
    memcpy(buf + 13, &ihBE, 2);
    memcpy(buf + 15, &ivBE, 2);
    return [NSData dataWithBytes:buf length:21];
}

+ (NSData *)encodeSetDisplayPower:(BOOL)on {
    uint8_t buf[2] = {10, on ? 1 : 0};
    return [NSData dataWithBytes:buf length:2];
}

+ (NSData *)encodeStartApp:(NSString *)packageName {
    NSData *utf = [packageName dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    uint8_t len = (uint8_t)MIN((NSUInteger)255, utf.length);
    NSMutableData *out = [NSMutableData dataWithCapacity:2 + len];
    uint8_t t = 16; // TYPE_START_APP
    [out appendBytes:&t length:1];
    [out appendBytes:&len length:1];
    [out appendBytes:utf.bytes length:len];
    return out;
}

#pragma mark - Start / Stop

- (nullable NSData *)loadBundledScrcpyServer:(NSError **)error {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"scrcpy-server-v5.0.1" ofType:nil];
    if (!path || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        // Fallback for local CLI / test execution
        NSString *devPath = [NSHomeDirectory() stringByAppendingPathComponent:@"Ray-Link/Resources/scrcpy-server-v5.0.1"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:devPath]) path = devPath;
    }
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!data) {
        if (error) *error = [NSError errorWithDomain:@"RayLinkScrcpy" code:404 userInfo:@{NSLocalizedDescriptionKey: @"Missing bundled scrcpy-server-v5.0.1"}];
        return nil;
    }
    return data;
}

- (uint16_t)pickFreeLocalPort {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 27183;
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = inet_addr("127.0.0.1");
    addr.sin_port = 0;
    uint16_t port = 27183;
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
        socklen_t len = sizeof(addr);
        getsockname(fd, (struct sockaddr *)&addr, &len);
        port = ntohs(addr.sin_port);
    }
    close(fd);
    return port;
}

- (int)connectLocalPort:(uint16_t)port waitForDummy:(BOOL)waitForDummy {
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 10.0;
    while (_running && !_shellEnded && CFAbsoluteTimeGetCurrent() < deadline) {
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd >= 0) {
            struct sockaddr_in addr = {0};
            addr.sin_family = AF_INET;
            addr.sin_addr.s_addr = inet_addr("127.0.0.1");
            addr.sin_port = htons(port);
            if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
                int one = 1;
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
                if (!waitForDummy) return fd;
                struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                uint8_t dummy = 0;
                ssize_t n = recv(fd, &dummy, 1, 0);
                if (n == 1) {
                    struct timeval none = {0};
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, sizeof(none));
                    return fd;
                }
            }
            close(fd);
        }
        usleep(40000);
    }
    return -1;
}

static BOOL RLScrcpyReadExact(int fd, void *buf, size_t len) {
    size_t got = 0;
    while (got < len) {
        ssize_t n = recv(fd, (uint8_t *)buf + got, len - got, 0);
        if (n <= 0) return NO;
        got += (size_t)n;
    }
    return YES;
}

- (void)startWithSerial:(NSString *)serial settings:(RLAppSettings *)settings {
    [self stop];
    _running = YES;
    _shellEnded = NO;
    self.activeSerial = serial;

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate scrcpyDidChangeState:RLMirrorStateConnecting message:@"Pushing scrcpy server..."];
    });

    dispatch_async(_workQueue, ^{
        NSError *err = nil;
        NSData *jar = [self loadBundledScrcpyServer:&err];
        if (!jar) { [self failWithMessage:err.localizedDescription]; return; }

        RLADBClient *adb = [RLADBClient shared];
        if (![adb pushData:jar toRemotePath:@"/data/local/tmp/scrcpy-server.jar" serial:serial error:&err]) {
            [self failWithMessage:err.localizedDescription ?: @"Failed to push scrcpy-server"];
            return;
        }

        NSString *sdkStr = [adb shellOnSerial:serial command:@"getprop ro.build.version.sdk" error:nil];
        int sdk = sdkStr ? [sdkStr intValue] : 33;
        BOOL useAudio = settings.audioEnabled && (sdk == 0 || sdk >= 30);

        uint32_t scid = arc4random() & 0x7FFFFFFF;
        NSString *remoteSock = [NSString stringWithFormat:@"localabstract:scrcpy_%08x", scid];
        self->_forwardPort = [self pickFreeLocalPort];
        if (![adb forwardSerial:serial localPort:self->_forwardPort remoteSocket:remoteSock error:&err]) {
            [self failWithMessage:err.localizedDescription ?: @"adb forward failed"];
            return;
        }

        NSMutableString *cmd = [NSMutableString stringWithFormat:
            @"CLASSPATH=/data/local/tmp/scrcpy-server.jar app_process / com.genymobile.scrcpy.Server 5.0.1 "
            "scid=%08x log_level=info video_codec=%@ control=true clipboard_autosync=false tunnel_forward=true",
            scid, settings.preferHEVC ? @"h265" : @"h264"];
        if (useAudio) {
            if (settings.audioKeepOnDevice && sdk >= 33) {
                [cmd appendString:@" audio=true audio_codec=raw audio_source=playback audio_dup=true"];
            } else {
                [cmd appendString:@" audio=true audio_codec=raw"];
            }
        } else {
            [cmd appendString:@" audio=false"];
        }
        if (settings.maxSize > 0) [cmd appendFormat:@" max_size=%u", settings.maxSize];
        if (settings.bitRateMbps > 0) [cmd appendFormat:@" video_bit_rate=%u", settings.bitRateMbps * 1000000U];
        if (settings.maxFps > 0) [cmd appendFormat:@" max_fps=%u", settings.maxFps];

        self->_shellFD = [adb openDeviceService:[NSString stringWithFormat:@"shell:%@", cmd] serial:serial error:&err];
        if (self->_shellFD < 0) {
            [adb removeForwardSerial:serial localPort:self->_forwardPort];
            [self failWithMessage:err.localizedDescription ?: @"Failed to start scrcpy server"];
            return;
        }

        int sfd = self->_shellFD;
        dispatch_async(self->_workQueue, ^{
            uint8_t buf[1024];
            while (recv(sfd, buf, sizeof(buf), 0) > 0) {}
            self->_shellEnded = YES;
        });

        self->_videoFD = [self connectLocalPort:self->_forwardPort waitForDummy:YES];
        if (self->_videoFD < 0) {
            [adb removeForwardSerial:serial localPort:self->_forwardPort];
            [self failWithMessage:@"Timed out waiting for scrcpy video socket"];
            return;
        }
        if (useAudio) {
            self->_audioFD = [self connectLocalPort:self->_forwardPort waitForDummy:NO];
        }
        self->_controlFD = [self connectLocalPort:self->_forwardPort waitForDummy:NO];
        [adb removeForwardSerial:serial localPort:self->_forwardPort];

        // Read 64-byte device name + 4-byte codec
        uint8_t meta[64];
        uint32_t vCodecBE = 0;
        if (!RLScrcpyReadExact(self->_videoFD, meta, 64) || !RLScrcpyReadExact(self->_videoFD, &vCodecBE, 4)) {
            [self failWithMessage:@"scrcpy video header truncated"];
            return;
        }
        uint32_t vCodec = CFSwapInt32BigToHost(vCodecBE);
        if (vCodec == 0 || vCodec == 1) {
            [self failWithMessage:@"Device encoder disabled or failed"];
            return;
        }
        self->_isHEVC = (vCodec == kCodecH265);

        NSString *devName = [[NSString alloc] initWithBytes:meta length:strnlen((char *)meta, 64) encoding:NSUTF8StringEncoding] ?: serial;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate scrcpyDidChangeState:RLMirrorStateStreaming message:devName];
        });

        if (self->_audioFD >= 0) {
            dispatch_async(self->_workQueue, ^{ [self readAudioLoop]; });
        }
        if (self->_controlFD >= 0) {
            dispatch_async(self->_workQueue, ^{ [self drainControlLoop]; });
        }
        [self readVideoLoop];
    });
}

- (void)readVideoLoop {
    uint8_t hdr[12];
    while (_running && _videoFD >= 0) {
        if (!RLScrcpyReadExact(_videoFD, hdr, 12)) break;
        if (hdr[0] & 0x80) {
            uint32_t wBE, hBE;
            memcpy(&wBE, hdr + 4, 4);
            memcpy(&hBE, hdr + 8, 4);
            _videoW = CFSwapInt32BigToHost(wBE);
            _videoH = CFSwapInt32BigToHost(hBE);
            continue;
        }
        uint64_t flagsBE = 0;
        uint32_t lenBE = 0;
        memcpy(&flagsBE, hdr, 8);
        memcpy(&lenBE, hdr + 8, 4);
        uint64_t flags = CFSwapInt64BigToHost(flagsBE);
        uint32_t len = CFSwapInt32BigToHost(lenBE);
        if (len == 0 || len > (32 << 20)) break;

        NSMutableData *payload = [NSMutableData dataWithLength:len];
        if (!RLScrcpyReadExact(_videoFD, payload.mutableBytes, len)) break;
        BOOL isConfig = (flags & (1ULL << 62)) != 0;
        [self.delegate scrcpyDidReceiveVideoPacket:payload isHEVC:_isHEVC isConfig:isConfig width:_videoW height:_videoH];
    }
    if (_running) {
        [self failWithMessage:@"Mirroring session ended"];
    }
}

- (void)readAudioLoop {
    uint32_t aCodecBE = 0;
    if (!RLScrcpyReadExact(_audioFD, &aCodecBE, 4)) return;
    uint32_t aCodec = CFSwapInt32BigToHost(aCodecBE);
    if (aCodec != kCodecRAW) return;

    uint8_t hdr[12];
    while (_running && _audioFD >= 0) {
        if (!RLScrcpyReadExact(_audioFD, hdr, 12)) break;
        if (hdr[0] & 0x80) continue;
        uint64_t flagsBE = 0;
        uint32_t lenBE = 0;
        memcpy(&flagsBE, hdr, 8);
        memcpy(&lenBE, hdr + 8, 4);
        uint64_t flags = CFSwapInt64BigToHost(flagsBE);
        uint32_t len = CFSwapInt32BigToHost(lenBE);
        if (len == 0 || len > (4 << 20)) break;
        NSMutableData *pcm = [NSMutableData dataWithLength:len];
        if (!RLScrcpyReadExact(_audioFD, pcm.mutableBytes, len)) break;
        if ((flags & (1ULL << 62)) == 0) {
            [self.delegate scrcpyDidReceiveAudioPCM:pcm];
        }
    }
}

- (void)drainControlLoop {
    uint8_t type = 0;
    while (_running && _controlFD >= 0) {
        if (!RLScrcpyReadExact(_controlFD, &type, 1)) break;
        if (type == 0) { // DEVICE_CLIPBOARD
            uint32_t lenBE = 0;
            if (!RLScrcpyReadExact(_controlFD, &lenBE, 4)) break;
            uint32_t len = CFSwapInt32BigToHost(lenBE);
            if (len > (1 << 18)) break;
            NSMutableData *d = [NSMutableData dataWithLength:len];
            if (len > 0 && !RLScrcpyReadExact(_controlFD, d.mutableBytes, len)) break;
            NSString *txt = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
            if (txt) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.delegate scrcpyDidReceiveDeviceClipboard:txt];
                });
            }
        } else if (type == 1) { // ACK_CLIPBOARD
            uint8_t skip[8];
            if (!RLScrcpyReadExact(_controlFD, skip, 8)) break;
        } else if (type == 2) { // UHID_OUTPUT
            uint8_t hdr[4];
            if (!RLScrcpyReadExact(_controlFD, hdr, 4)) break;
            uint16_t sz = ((uint16_t)hdr[2] << 8) | hdr[3];
            if (sz > 0) {
                NSMutableData *skip = [NSMutableData dataWithLength:sz];
                if (!RLScrcpyReadExact(_controlFD, skip.mutableBytes, sz)) break;
            }
        } else {
            break;
        }
    }
}

- (void)failWithMessage:(NSString *)msg {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self stop];
        [self.delegate scrcpyDidChangeState:RLMirrorStateError message:msg];
    });
}

- (void)stop {
    _running = NO;
    if (_videoFD >= 0) { shutdown(_videoFD, SHUT_RDWR); close(_videoFD); _videoFD = -1; }
    if (_audioFD >= 0) { shutdown(_audioFD, SHUT_RDWR); close(_audioFD); _audioFD = -1; }
    if (_controlFD >= 0) { shutdown(_controlFD, SHUT_RDWR); close(_controlFD); _controlFD = -1; }
    if (_shellFD >= 0) { shutdown(_shellFD, SHUT_RDWR); close(_shellFD); _shellFD = -1; }
}

#pragma mark - Control Sending

- (void)sendControlPayload:(NSData *)payload {
    if (!_running || _controlFD < 0 || payload.length == 0) return;
    int fd = _controlFD;
    dispatch_async(_workQueue, ^{
        [self->_controlWriteLock lock];
        size_t sent = 0;
        while (sent < payload.length) {
            ssize_t n = send(fd, (const uint8_t *)payload.bytes + sent, payload.length - sent, 0);
            if (n <= 0) break;
            sent += (size_t)n;
        }
        [self->_controlWriteLock unlock];
    });
}

- (void)sendTouchAction:(uint8_t)action normalizedX:(float)u normalizedY:(float)v {
    if (_videoW == 0 || _videoH == 0) return;
    int32_t x = (int32_t)fmaxf(0, fminf((float)_videoW - 1, u * (float)_videoW));
    int32_t y = (int32_t)fmaxf(0, fminf((float)_videoH - 1, v * (float)_videoH));
    float pressure = (action == 1) ? 0.0f : 1.0f;
    [self sendControlPayload:[RLScrcpySession encodeTouchAction:action pointer:-2 x:x y:y
                                                          width:(uint16_t)_videoW height:(uint16_t)_videoH pressure:pressure]];
}

- (void)sendScrollDeltaX:(float)dx deltaY:(float)dy normalizedX:(float)u normalizedY:(float)v {
    if (_videoW == 0 || _videoH == 0) return;
    int32_t x = (int32_t)fmaxf(0, fminf((float)_videoW - 1, u * (float)_videoW));
    int32_t y = (int32_t)fmaxf(0, fminf((float)_videoH - 1, v * (float)_videoH));
    [self sendControlPayload:[RLScrcpySession encodeScrollX:x y:y width:(uint16_t)_videoW height:(uint16_t)_videoH
                                                     hDelta:fmaxf(-16.0f, fminf(16.0f, dx * 0.25f))
                                                     vDelta:fmaxf(-16.0f, fminf(16.0f, dy * 0.25f))]];
}

- (void)sendKeycode:(int32_t)keycode action:(uint8_t)action meta:(int32_t)meta {
    [self sendControlPayload:[RLScrcpySession encodeKeyAction:action keycode:keycode repeat:0 meta:meta]];
}

- (void)sendKeyTap:(int32_t)keycode meta:(int32_t)meta {
    [self sendKeycode:keycode action:0 meta:meta];
    [self sendKeycode:keycode action:1 meta:meta];
}

- (void)sendText:(NSString *)text {
    [self sendControlPayload:[RLScrcpySession encodeText:text]];
}

- (void)sendBackOrScreenOn {
    uint8_t down[2] = {4, 0};
    uint8_t up[2]   = {4, 1};
    [self sendControlPayload:[NSData dataWithBytes:down length:2]];
    [self sendControlPayload:[NSData dataWithBytes:up length:2]];
}

- (void)sendExpandNotifications {
    uint8_t msg = 5;
    [self sendControlPayload:[NSData dataWithBytes:&msg length:1]];
}

- (void)sendExpandSettings {
    uint8_t msg = 6;
    [self sendControlPayload:[NSData dataWithBytes:&msg length:1]];
}

- (void)sendSetClipboard:(NSString *)text paste:(BOOL)paste {
    NSData *utf = [text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSMutableData *out = [NSMutableData dataWithCapacity:14 + utf.length];
    uint8_t t = 9;
    uint64_t seqBE = CFSwapInt64HostToBig(1);
    uint8_t p = paste ? 1 : 0;
    uint32_t lenBE = CFSwapInt32HostToBig((uint32_t)utf.length);
    [out appendBytes:&t length:1];
    [out appendBytes:&seqBE length:8];
    [out appendBytes:&p length:1];
    [out appendBytes:&lenBE length:4];
    [out appendData:utf];
    [self sendControlPayload:out];
}

- (void)sendSetDisplayPower:(BOOL)on {
    [self sendControlPayload:[RLScrcpySession encodeSetDisplayPower:on]];
}

- (void)sendRotateDevice {
    uint8_t msg = 11;
    [self sendControlPayload:[NSData dataWithBytes:&msg length:1]];
}

- (void)sendStartApp:(NSString *)packageName {
    [self sendControlPayload:[RLScrcpySession encodeStartApp:packageName]];
}

@end
