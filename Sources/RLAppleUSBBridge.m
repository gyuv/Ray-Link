#import "RLAppleUSBBridge.h"
#import <CoreMediaIO/CMIOHardware.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

@interface RLAppleUSBBridge () <AVCaptureVideoDataOutputSampleBufferDelegate> {
    AVCaptureSession *_session;
    AVCaptureAudioPreviewOutput *_audioPreview;
    dispatch_queue_t _videoQueue;
    BOOL _screenCaptureEnabled;
    BOOL _isMirroring;
}
@end

@implementation RLAppleUSBBridge

- (instancetype)init {
    if ((self = [super init])) {
        _volume = 1.0f;
        _videoQueue = dispatch_queue_create("com.gyuv.raylink.appleusb.video", DISPATCH_QUEUE_SERIAL);
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(devicesChanged:)
                                                     name:AVCaptureDeviceWasConnectedNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(devicesChanged:)
                                                     name:AVCaptureDeviceWasDisconnectedNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopMirroring];
}

- (BOOL)isMirroring {
    return _isMirroring;
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    if (_audioPreview) {
        _audioPreview.volume = _muted ? 0.0f : _volume;
    }
}

- (void)setVolume:(float)volume {
    _volume = fmaxf(0.0f, fminf(1.0f, volume));
    if (_audioPreview) {
        _audioPreview.volume = _muted ? 0.0f : _volume;
    }
}

- (void)enableScreenCaptureDevices {
    if (_screenCaptureEnabled) return;
    CMIOObjectPropertyAddress prop = {
        kCMIOHardwarePropertyAllowScreenCaptureDevices,
        kCMIOObjectPropertyScopeGlobal,
        kCMIOObjectPropertyElementMain
    };
    UInt32 allow = 1;
    CMIOObjectSetPropertyData(kCMIOObjectSystemObject, &prop, 0, NULL, sizeof(allow), &allow);
    _screenCaptureEnabled = YES;
}

- (void)devicesChanged:(NSNotification *)note {
    NSArray<RLDevice *> *devs = [self discoverAppleUSBDevices];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate appleUSBBridgeDidUpdateDevices:devs];
    });
}

+ (BOOL)isLikelyAppleMobileCaptureDevice:(AVCaptureDevice *)dev {
    NSString *model = dev.modelID ?: @"";
    NSString *mfr = dev.manufacturer ?: @"";
    NSString *name = dev.localizedName ?: @"";

    // Exclude wireless Continuity Camera webcams ("iPhone Camera", "Continuity Camera")
    if (@available(macOS 14.0, *)) {
        if ([dev.deviceType isEqualToString:AVCaptureDeviceTypeContinuityCamera]) {
            return NO;
        }
    }
    if ([model localizedCaseInsensitiveContainsString:@"Continuity"] ||
        [name localizedCaseInsensitiveContainsString:@"Desk View"] ||
        [name localizedCaseInsensitiveContainsString:@"FaceTime"] ||
        [model localizedCaseInsensitiveContainsString:@"UVC"]) {
        return NO;
    }

    // CoreMediaIO USB iOS Screen Capture devices expose AVMediaTypeMuxed and modelID "iOS Device"
    BOOL isApple = ([mfr localizedCaseInsensitiveContainsString:@"Apple"] ||
                    [model localizedCaseInsensitiveContainsString:@"iOS"] ||
                    [model localizedCaseInsensitiveContainsString:@"iPad"] ||
                    [model localizedCaseInsensitiveContainsString:@"iPhone"]);
    return isApple && [dev hasMediaType:AVMediaTypeMuxed];
}

/// Optional quick usbmuxd DeviceList query via /var/run/usbmuxd for friendly iOS metadata
+ (NSArray<NSDictionary *> *)queryUsbmuxdDeviceList {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return @[];
    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, "/var/run/usbmuxd", sizeof(addr.sun_path) - 1);
    struct timeval tv = { .tv_sec = 0, .tv_usec = 300000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return @[];
    }
    NSDictionary *req = @{
        @"MessageType": @"ListDevices",
        @"ClientVersionString": @"Ray-Link-1.0",
        @"ProgName": @"Ray-Link"
    };
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:req format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    if (!plist) { close(fd); return @[]; }
    uint32_t hdr[4] = {
        (uint32_t)(16 + plist.length),
        1, // version plist
        8, // plist message
        1  // tag
    };
    send(fd, hdr, 16, 0);
    send(fd, plist.bytes, plist.length, 0);

    uint32_t rHdr[4] = {0};
    ssize_t n = recv(fd, rHdr, 16, MSG_WAITALL);
    if (n != 16 || rHdr[0] <= 16 || rHdr[0] > (1 << 20)) {
        close(fd);
        return @[];
    }
    uint32_t bodyLen = rHdr[0] - 16;
    NSMutableData *body = [NSMutableData dataWithLength:bodyLen];
    ssize_t got = recv(fd, body.mutableBytes, bodyLen, MSG_WAITALL);
    close(fd);
    if (got != (ssize_t)bodyLen) return @[];
    NSDictionary *resp = [NSPropertyListSerialization propertyListWithData:body options:0 format:NULL error:nil];
    NSArray *list = [resp isKindOfClass:[NSDictionary class]] ? resp[@"DeviceList"] : nil;
    return [list isKindOfClass:[NSArray class]] ? list : @[];
}

- (NSArray<RLDevice *> *)discoverAppleUSBDevices {
    [self enableScreenCaptureDevices];
    NSMutableArray<RLDevice *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seenIDs = [NSMutableSet set];

    // CoreMediaIO iOS Screen Capture devices (AVMediaTypeMuxed) appear via +[AVCaptureDevice devices]
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<AVCaptureDevice *> *legacyDevices = [AVCaptureDevice devices];
#pragma clang diagnostic pop
    for (AVCaptureDevice *dev in legacyDevices) {
        if (![RLAppleUSBBridge isLikelyAppleMobileCaptureDevice:dev]) continue;
        if ([seenIDs containsObject:dev.uniqueID]) continue;
        [seenIDs addObject:dev.uniqueID];

        RLDevice *d = [[RLDevice alloc] init];
        d.deviceId = [NSString stringWithFormat:@"apple-usb:%@", dev.uniqueID];
        d.avDeviceUniqueID = dev.uniqueID;
        d.displayName = dev.localizedName.length > 0 ? dev.localizedName : @"iPhone / iPad";
        d.modelName = dev.modelID ?: @"Apple Mobile Device";
        d.osVersion = @"iOS / iPadOS (USB Cable)";
        d.platform = RLPlatformApple;
        d.transport = RLTransportUSB;
        d.isAuthorized = YES;
        d.statusText = @"Ready · USB Screen Capture (60 fps)";
        [out addObject:d];
    }

    // Check usbmuxd for USB-plugged iPhones/iPads awaiting "Trust This Computer" or unlock
    if (out.count == 0) {
        NSArray<NSDictionary *> *mux = [RLAppleUSBBridge queryUsbmuxdDeviceList];
        for (NSDictionary *entry in mux) {
            NSDictionary *props = entry[@"Properties"];
            if (![props[@"ConnectionType"] isEqualToString:@"USB"]) continue;
            NSString *serial = props[@"SerialNumber"] ?: @"";
            RLDevice *d = [[RLDevice alloc] init];
            d.deviceId = [NSString stringWithFormat:@"apple-mux:%@", serial];
            d.displayName = @"iPhone / iPad (USB Cable)";
            d.modelName = @"USB Connected";
            d.osVersion = @"Unlock & tap 'Trust This Computer'";
            d.platform = RLPlatformApple;
            d.transport = RLTransportUSB;
            d.isAuthorized = NO;
            d.statusText = @"Tap 'Trust' on iPhone & unlock screen";
            [out addObject:d];
        }
    }
    return out;
}

- (BOOL)startMirroringDeviceWithUniqueID:(NSString *)uniqueID error:(NSError **)error {
    [self stopMirroring];
    [self enableScreenCaptureDevices];

    AVCaptureDevice *device = [AVCaptureDevice deviceWithUniqueID:uniqueID];
    if (!device) {
        if (error) {
            *error = [NSError errorWithDomain:@"RayLinkAppleUSB" code:404
                                     userInfo:@{NSLocalizedDescriptionKey: @"Apple USB device not found. Unlock device and tap Trust This Computer."}];
        }
        return NO;
    }

    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    session.sessionPreset = AVCaptureSessionPresetHigh;

    NSError *inputErr = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&inputErr];
    if (!input || ![session canAddInput:input]) {
        if (error) *error = inputErr;
        return NO;
    }
    [session addInput:input];

    AVCaptureVideoDataOutput *videoOut = [[AVCaptureVideoDataOutput alloc] init];
    videoOut.alwaysDiscardsLateVideoFrames = YES;
    videoOut.videoSettings = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    };
    [videoOut setSampleBufferDelegate:self queue:_videoQueue];
    if ([session canAddOutput:videoOut]) {
        [session addOutput:videoOut];
        AVCaptureConnection *conn = [videoOut connectionWithMediaType:AVMediaTypeVideo];
        if (conn) {
            if (@available(macOS 14.0, *)) {
                if ([conn isVideoRotationAngleSupported:0.0]) {
                    conn.videoRotationAngle = 0.0;
                }
            } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                if (conn.isVideoOrientationSupported) {
                    conn.videoOrientation = AVCaptureVideoOrientationPortrait;
                }
#pragma clang diagnostic pop
            }
        }
    }

    AVCaptureAudioPreviewOutput *audioPreview = [[AVCaptureAudioPreviewOutput alloc] init];
    audioPreview.volume = _muted ? 0.0f : _volume;
    if ([session canAddOutput:audioPreview]) {
        [session addOutput:audioPreview];
        _audioPreview = audioPreview;
    }

    _session = session;
    _isMirroring = YES;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [session startRunning];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate appleUSBBridgeDidChangeState:RLMirrorStateStreaming message:device.localizedName];
        });
    });
    return YES;
}

- (void)stopMirroring {
    _isMirroring = NO;
    if (_session) {
        AVCaptureSession *s = _session;
        _session = nil;
        _audioPreview = nil;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            if (s.isRunning) [s stopRunning];
        });
    }
}

- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    if (!_isMirroring) return;
    [self.delegate appleUSBBridgeDidOutputSampleBuffer:sampleBuffer];
}

@end
