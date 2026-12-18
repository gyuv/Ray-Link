#import "RLAppleHIDBridge.h"
#import "RayLinkModels.h"

@implementation RLAppleHIDProbeResult
@end

@interface RLAppleHIDBridge () {
    NSTask *_sessionTask;
    NSFileHandle *_stdinHandle;
    NSLock *_writeLock;
    BOOL _sessionActive;
    BOOL _isWiFiSession;
    BOOL _touchDownActive;
    float _lastSentU;
    float _lastSentV;
    CFTimeInterval _lastMoveTime;
}
@end

@implementation RLAppleHIDBridge

- (instancetype)init {
    if ((self = [super init])) {
        _writeLock = [[NSLock alloc] init];
    }
    return self;
}

- (void)dealloc {
    [self stopSession];
}

- (BOOL)isSessionActive { return _sessionActive; }
- (BOOL)isWiFiSession { return _isWiFiSession; }

+ (nullable NSString *)helperExecutablePath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];

    NSString *bundled = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"Contents/MacOS/raylink-apple-hid"];
    [candidates addObject:bundled];
    [candidates addObject:[[RLAppSettings appSupportDirectory] stringByAppendingPathComponent:@"bin/raylink-apple-hid"]];
    [candidates addObject:[NSHomeDirectory() stringByAppendingPathComponent:@"Ray-Link/Resources/bin/raylink-apple-hid"]];

    for (NSString *p in candidates) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

+ (BOOL)hasAnyWiFiPairingRecord {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@".pymobiledevice3"];
    NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *name in items) {
        if ([name hasPrefix:@"remote_"] && [name hasSuffix:@".plist"]) {
            return YES;
        }
    }
    return NO;
}

- (void)probeWithCompletion:(void (^)(RLAppleHIDProbeResult * _Nullable result))completion {
    NSString *helper = [RLAppleHIDBridge helperExecutablePath];
    if (!helper) {
        if (completion) completion(nil);
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *t = [[NSTask alloc] init];
        t.executableURL = [NSURL fileURLWithPath:helper];
        t.arguments = @[@"probe"];
        NSPipe *pipe = [NSPipe pipe];
        t.standardOutput = pipe;
        t.standardError = [NSPipe pipe];
        if (![t launchAndReturnError:nil]) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(nil); });
            return;
        }
        NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
        [t waitUntilExit];
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        RLAppleHIDProbeResult *res = nil;
        if ([json isKindOfClass:[NSDictionary class]] && json[@"usb"]) {
            res = [[RLAppleHIDProbeResult alloc] init];
            res.usbDevices = [json[@"usb"] isKindOfClass:[NSArray class]] ? json[@"usb"] : @[];
            res.wifiPairedUDIDs = [json[@"wifi_paired_udids"] isKindOfClass:[NSArray class]] ? json[@"wifi_paired_udids"] : @[];
            res.wifiOnlineUDIDs = [json[@"wifi_online_udids"] isKindOfClass:[NSArray class]] ? json[@"wifi_online_udids"] : @[];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(res);
        });
    });
}

- (void)prepareWiFiForUDID:(NSString *)udid
              statusUpdate:(void (^ _Nullable)(NSString *status))statusUpdate
                completion:(void (^)(BOOL success, NSString *message))completion {
    NSString *helper = [RLAppleHIDBridge helperExecutablePath];
    if (!helper) {
        if (completion) completion(NO, @"Apple HID helper binary not installed in bundle.");
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *t = [[NSTask alloc] init];
        t.executableURL = [NSURL fileURLWithPath:helper];
        t.arguments = @[@"prepare-wifi", udid];
        NSPipe *outPipe = [NSPipe pipe];
        t.standardOutput = outPipe;
        t.standardError = outPipe;
        if (![t launchAndReturnError:nil]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(NO, @"Failed to launch Apple HID helper.");
            });
            return;
        }
        NSFileHandle *fh = outPipe.fileHandleForReading;
        NSMutableData *buf = [NSMutableData data];
        BOOL ok = NO;
        NSString *finalMsg = @"Setup finished";
        while (YES) {
            NSData *chunk = [fh availableData];
            if (chunk.length == 0) break;
            [buf appendData:chunk];
            while (YES) {
                NSRange nl = [buf rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, buf.length)];
                if (nl.location == NSNotFound) break;
                NSData *lineData = [buf subdataWithRange:NSMakeRange(0, nl.location)];
                [buf replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
                if (lineData.length == 0) continue;
                NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
                if (![obj isKindOfClass:[NSDictionary class]]) continue;
                NSString *ev = obj[@"event"];
                NSString *msg = obj[@"message"];
                if ([ev isEqualToString:@"status"] && msg && statusUpdate) {
                    dispatch_async(dispatch_get_main_queue(), ^{ statusUpdate(msg); });
                } else if ([ev isEqualToString:@"prepared"]) {
                    ok = [obj[@"ok"] boolValue];
                    finalMsg = msg ?: finalMsg;
                } else if ([ev isEqualToString:@"error"]) {
                    ok = NO;
                    finalMsg = msg ?: @"Pairing error";
                }
            }
        }
        [t waitUntilExit];
        if (!ok && [finalMsg isEqualToString:@"Setup finished"] && t.terminationStatus != 0) {
            finalMsg = [NSString stringWithFormat:@"Apple HID helper exited with status %d", t.terminationStatus];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok, finalMsg);
        });
    });
}

- (void)startSessionOverWiFi:(BOOL)overWiFi udid:(nullable NSString *)udid {
    [self stopSession];
    NSString *helper = [RLAppleHIDBridge helperExecutablePath];
    if (!helper) return;

    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:helper];
    NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObjects:@"session", overWiFi ? @"--wifi" : @"--usb", nil];
    if (udid.length > 0) [args addObject:udid];
    t.arguments = args;

    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    t.standardInput = inPipe;
    t.standardOutput = outPipe;
    t.standardError = outPipe;

    if (![t launchAndReturnError:nil]) return;
    _sessionTask = t;
    _stdinHandle = inPipe.fileHandleForWriting;
    _isWiFiSession = overWiFi;

    NSFileHandle *readFH = outPipe.fileHandleForReading;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableData *buf = [NSMutableData data];
        while (YES) {
            NSData *chunk = [readFH availableData];
            if (chunk.length == 0) break;
            [buf appendData:chunk];
            while (YES) {
                NSRange nl = [buf rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, buf.length)];
                if (nl.location == NSNotFound) break;
                NSData *lineData = [buf subdataWithRange:NSMakeRange(0, nl.location)];
                [buf replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
                NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
                if (![obj isKindOfClass:[NSDictionary class]]) continue;
                NSString *ev = obj[@"event"];
                NSString *msg = obj[@"message"];
                if ([ev isEqualToString:@"ready"]) {
                    NSString *u = obj[@"udid"] ?: @"";
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) s = weakSelf;
                        if (!s) return;
                        s->_sessionActive = YES;
                        if ([s.delegate respondsToSelector:@selector(appleHIDBridgeDidConnectOverWiFi:udid:)]) {
                            [s.delegate appleHIDBridgeDidConnectOverWiFi:overWiFi udid:u];
                        }
                    });
                } else if (([ev isEqualToString:@"status"] || [ev isEqualToString:@"note"]) && msg) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) s = weakSelf;
                        if ([s.delegate respondsToSelector:@selector(appleHIDBridgeDidReceiveStatus:)]) {
                            [s.delegate appleHIDBridgeDidReceiveStatus:msg];
                        }
                    });
                } else if ([ev isEqualToString:@"error"]) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) s = weakSelf;
                        if (!s) return;
                        s->_sessionActive = NO;
                        if ([s.delegate respondsToSelector:@selector(appleHIDBridgeDidDisconnectWithError:)]) {
                            [s.delegate appleHIDBridgeDidDisconnectWithError:msg];
                        }
                    });
                }
            }
        }
    });
}

- (void)stopSession {
    _sessionActive = NO;
    if (_stdinHandle) {
        [self sendJSON:@{@"cmd": @"quit"}];
        @try { [_stdinHandle closeFile]; } @catch (__unused NSException *e) {}
        _stdinHandle = nil;
    }
    if (_sessionTask) {
        if (_sessionTask.isRunning) [_sessionTask terminate];
        _sessionTask = nil;
    }
}

- (void)sendJSON:(NSDictionary *)dict {
    if (!_stdinHandle) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:dict options:0 error:nil];
    if (!d) return;
    NSMutableData *line = [d mutableCopy];
    [line appendBytes:"\n" length:1];
    [_writeLock lock];
    @try {
        [_stdinHandle writeData:line];
    } @catch (__unused NSException *e) {}
    [_writeLock unlock];
}

static void RLMapPortrait(float u, float v, BOOL isLandscape, float *outU, float *outV) {
    if (!isLandscape) {
        *outU = u;
        *outV = v;
    } else {
        // Video landscape (90 deg CCW from portrait): map back to portrait touchscreen
        *outU = 1.0f - v;
        *outV = u;
    }
}

- (void)sendTouchContact:(BOOL)contact normalizedU:(float)u normalizedV:(float)v isLandscape:(BOOL)isLandscape {
    if (!_sessionActive) return;
    float pu = 0, pv = 0;
    RLMapPortrait(u, v, isLandscape, &pu, &pv);
    if (!contact) {
        _touchDownActive = NO;
        [self sendJSON:@{@"cmd": @"touch", @"contact": @NO, @"u": @(pu), @"v": @(pv)}];
        return;
    }
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (_touchDownActive) {
        float dist = fabsf(pu - _lastSentU) + fabsf(pv - _lastSentV);
        if ((now - _lastMoveTime) < 0.025 && dist < 0.08f) {
            return;
        }
    }
    _touchDownActive = YES;
    _lastSentU = pu;
    _lastSentV = pv;
    _lastMoveTime = now;
    [self sendJSON:@{@"cmd": @"touch", @"contact": @YES, @"u": @(pu), @"v": @(pv)}];
}

- (void)sendSwipeFromU1:(float)u1 v1:(float)v1 toU2:(float)u2 v2:(float)v2 isLandscape:(BOOL)isLandscape {
    if (!_sessionActive) return;
    float pu1 = 0, pv1 = 0, pu2 = 0, pv2 = 0;
    RLMapPortrait(u1, v1, isLandscape, &pu1, &pv1);
    RLMapPortrait(u2, v2, isLandscape, &pu2, &pv2);
    [self sendJSON:@{@"cmd": @"swipe", @"u1": @(pu1), @"v1": @(pv1), @"u2": @(pu2), @"v2": @(pv2)}];
}

- (void)sendText:(NSString *)text {
    if (!_sessionActive || text.length == 0) return;
    [self sendJSON:@{@"cmd": @"text", @"text": text}];
}

- (void)sendHIDUsages:(NSArray<NSNumber *> *)usages {
    if (!_sessionActive) return;
    [self sendJSON:@{@"cmd": @"keys", @"usages": usages ?: @[]}];
}

- (void)sendButton:(NSString *)buttonName {
    if (!_sessionActive || buttonName.length == 0) return;
    [self sendJSON:@{@"cmd": @"button", @"name": buttonName}];
}

- (void)sendAction:(NSString *)actionName text:(nullable NSString *)text {
    if (!_sessionActive || actionName.length == 0) return;
    [self sendJSON:@{@"cmd": @"action", @"name": actionName, @"text": text ?: @""}];
}

@end
