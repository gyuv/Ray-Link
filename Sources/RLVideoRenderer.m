#import "RLVideoRenderer.h"
#import <VideoToolbox/VideoToolbox.h>

@interface RLVideoRendererView () {
    AVSampleBufferDisplayLayer *_displayLayer;
    CMVideoFormatDescriptionRef _formatDesc;
    NSMutableData *_spsData;
    NSMutableData *_ppsData;
    NSMutableData *_vpsData;
    BOOL _isHEVC;
    uint32_t _videoW;
    uint32_t _videoH;

    // Frame timing & FPS tracking
    uint64_t _frameCountInWindow;
    CFTimeInterval _fpsWindowStart;
    double _measuredFPS;

    // Snapshot / OCR support
    CVPixelBufferRef _latestPixelBuffer;
    CMSampleBufferRef _latestEncodedSample;
    CMSampleBufferRef _latestKeyframeSample;
    NSLock *_captureLock;
    BOOL _mouseDown;
}
@end

@implementation RLVideoRendererView

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor colorWithRed:0.04 green:0.04 blue:0.07 alpha:1.0].CGColor;
        _displayLayer = [AVSampleBufferDisplayLayer layer];
        _displayLayer.videoGravity = AVLayerVideoGravityResizeAspect;
        _displayLayer.backgroundColor = [NSColor clearColor].CGColor;
        [self.layer addSublayer:_displayLayer];

        _captureLock = [[NSLock alloc] init];
        _fpsWindowStart = CACurrentMediaTime();

        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (void)dealloc {
    [self resetStream];
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (void)layout {
    [super layout];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _displayLayer.frame = self.bounds;
    [self updateLayerTransform];
    [CATransaction commit];
}

- (void)setRotationDegrees:(NSInteger)rotationDegrees {
    _rotationDegrees = ((rotationDegrees % 360) + 360) % 360;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self updateLayerTransform];
    [CATransaction commit];
}

static void RLApplyRotationToLayer(AVSampleBufferDisplayLayer *layer, CGRect viewBounds, NSInteger rotationDegrees) {
    if (!layer) return;
    layer.affineTransform = CGAffineTransformIdentity;
    BOOL swapped = (rotationDegrees == 90 || rotationDegrees == 270);
    layer.bounds = swapped
        ? CGRectMake(0, 0, viewBounds.size.height, viewBounds.size.width)
        : viewBounds;
    layer.position = CGPointMake(CGRectGetMidX(viewBounds), CGRectGetMidY(viewBounds));
    if (rotationDegrees != 0) {
        CGFloat rad = (CGFloat)rotationDegrees * M_PI / 180.0;
        layer.affineTransform = CGAffineTransformMakeRotation(-rad);
    }
}

- (void)updateLayerTransform {
    RLApplyRotationToLayer(_displayLayer, self.bounds, _rotationDegrees);
}

- (uint32_t)videoWidth { return _videoW; }
- (uint32_t)videoHeight { return _videoH; }
- (double)currentFPS { return _measuredFPS; }

- (void)resetStream {
    [_captureLock lock];
    if (_latestPixelBuffer) { CVPixelBufferRelease(_latestPixelBuffer); _latestPixelBuffer = NULL; }
    if (_latestEncodedSample) { CFRelease(_latestEncodedSample); _latestEncodedSample = NULL; }
    if (_latestKeyframeSample) { CFRelease(_latestKeyframeSample); _latestKeyframeSample = NULL; }
    [_captureLock unlock];

    if (_formatDesc) {
        CFRelease(_formatDesc);
        _formatDesc = NULL;
    }
    _spsData = nil;
    _ppsData = nil;
    _vpsData = nil;
    _videoW = 0;
    _videoH = 0;
    _rotationDegrees = 0;
    _measuredFPS = 0.0;
    _frameCountInWindow = 0;
    _fpsWindowStart = CACurrentMediaTime();

    AVSampleBufferDisplayLayer *layer = _displayLayer;
    if (layer) {
        if ([NSThread isMainThread]) {
            RLApplyRotationToLayer(layer, self.bounds, 0);
            [layer flushAndRemoveImage];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                RLApplyRotationToLayer(layer, layer.superlayer ? layer.superlayer.bounds : layer.bounds, 0);
                [layer flushAndRemoveImage];
            });
        }
    }
}

#pragma mark - AirPlay Atom Config & Frames

- (BOOL)configureWithAtom:(NSData *)atomData isHEVC:(BOOL)isHEVC width:(uint32_t)width height:(uint32_t)height {
    if (atomData.length < 7) return NO;
    uint32_t prevW = _videoW;
    uint32_t prevH = _videoH;
    _isHEVC = isHEVC;
    _videoW = width > 0 ? width : 1920;
    _videoH = height > 0 ? height : 1080;

    NSString *atomKey = isHEVC ? @"hvcC" : @"avcC";
    NSDictionary *extensions = @{
        (__bridge NSString *)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: @{
            atomKey: atomData
        }
    };
    CMVideoFormatDescriptionRef newDesc = NULL;
    OSStatus st = CMVideoFormatDescriptionCreate(
        kCFAllocatorDefault,
        isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
        (int32_t)_videoW,
        (int32_t)_videoH,
        (__bridge CFDictionaryRef)extensions,
        &newDesc
    );
    if (st != noErr || !newDesc) {
        return NO;
    }
    [_captureLock lock];
    if (_formatDesc) CFRelease(_formatDesc);
    _formatDesc = newDesc;
    CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(_formatDesc);
    if (dims.width > 0 && dims.height > 0) {
        _videoW = (uint32_t)dims.width;
        _videoH = (uint32_t)dims.height;
    }
    [_captureLock unlock];

    if (prevW > 0 && prevH > 0 && (_videoW != prevW || _videoH != prevH)) {
        AVSampleBufferDisplayLayer *layer = _displayLayer;
        dispatch_async(dispatch_get_main_queue(), ^{
            [layer flush];
        });
    }
    return YES;
}

static BOOL RLAVCCContainsKeyframe(const uint8_t *b, size_t len, BOOL isHEVC) {
    size_t pos = 0;
    while (pos + 5 <= len) {
        uint32_t sz = ((uint32_t)b[pos] << 24) | ((uint32_t)b[pos + 1] << 16) |
                      ((uint32_t)b[pos + 2] << 8) | (uint32_t)b[pos + 3];
        if (sz == 0 || pos + 4 + sz > len) break;
        uint8_t first = b[pos + 4];
        if (!isHEVC) {
            if ((first & 0x1F) == 5) return YES;
        } else {
            uint8_t nalType = (first >> 1) & 0x3F;
            if (nalType == 19 || nalType == 20) return YES;
        }
        pos += 4 + sz;
    }
    return NO;
}

- (void)enqueueLengthPrefixedFrame:(NSData *)frameData {
    if (frameData.length < 5) return;
    [_captureLock lock];
    BOOL hasDesc = (_formatDesc != NULL);
    [_captureLock unlock];
    if (!hasDesc) return;
    BOOL isKey = RLAVCCContainsKeyframe((const uint8_t *)frameData.bytes, frameData.length, _isHEVC);
    [self submitAVCCPayload:frameData.bytes length:frameData.length isKeyframe:isKey];
}

#pragma mark - Annex-B Parser (Android scrcpy)

static NSArray<NSData *> *RLSplitAnnexBNALs(const uint8_t *bytes, size_t len) {
    NSMutableArray<NSData *> *nals = [NSMutableArray array];
    size_t i = 0;
    size_t nalStart = NSNotFound;
    while (i + 2 < len) {
        size_t scLen = 0;
        if (bytes[i] == 0 && bytes[i + 1] == 0) {
            if (bytes[i + 2] == 1) {
                scLen = 3;
            } else if (i + 3 < len && bytes[i + 2] == 0 && bytes[i + 3] == 1) {
                scLen = 4;
            }
        }
        if (scLen > 0) {
            if (nalStart != NSNotFound && i > nalStart) {
                [nals addObject:[NSData dataWithBytes:bytes + nalStart length:i - nalStart]];
            }
            nalStart = i + scLen;
            i += scLen;
        } else {
            i++;
        }
    }
    if (nalStart != NSNotFound && nalStart < len) {
        [nals addObject:[NSData dataWithBytes:bytes + nalStart length:len - nalStart]];
    }
    return nals;
}

- (void)enqueueAnnexBPacket:(NSData *)packet isHEVC:(BOOL)isHEVC isConfig:(BOOL)isConfig width:(uint32_t)width height:(uint32_t)height {
    _isHEVC = isHEVC;
    if (width > 0 && height > 0) {
        _videoW = width;
        _videoH = height;
    }

    NSArray<NSData *> *nals = RLSplitAnnexBNALs((const uint8_t *)packet.bytes, packet.length);
    if (nals.count == 0) return;

    NSMutableData *avccPayload = [NSMutableData dataWithCapacity:packet.length + 16];
    BOOL paramUpdated = NO;
    BOOL containsIDR = NO;

    for (NSData *nal in nals) {
        if (nal.length == 0) continue;
        uint8_t first = ((const uint8_t *)nal.bytes)[0];
        if (!isHEVC) {
            uint8_t nalType = first & 0x1F;
            if (nalType == 7) { _spsData = nal.mutableCopy; paramUpdated = YES; continue; }
            if (nalType == 8) { _ppsData = nal.mutableCopy; paramUpdated = YES; continue; }
            if (nalType == 5) containsIDR = YES;
        } else {
            uint8_t nalType = (first >> 1) & 0x3F;
            if (nalType == 32) { _vpsData = nal.mutableCopy; paramUpdated = YES; continue; }
            if (nalType == 33) { _spsData = nal.mutableCopy; paramUpdated = YES; continue; }
            if (nalType == 34) { _ppsData = nal.mutableCopy; paramUpdated = YES; continue; }
            if (nalType == 19 || nalType == 20) containsIDR = YES;
        }
        uint32_t beLen = CFSwapInt32HostToBig((uint32_t)nal.length);
        [avccPayload appendBytes:&beLen length:4];
        [avccPayload appendData:nal];
    }

    if (paramUpdated) {
        [self rebuildFormatDescFromParams];
    }
    if (avccPayload.length > 0 && _formatDesc) {
        [self submitAVCCPayload:avccPayload.bytes length:avccPayload.length isKeyframe:containsIDR];
    }
}

- (void)rebuildFormatDescFromParams {
    CMVideoFormatDescriptionRef newDesc = NULL;
    OSStatus st = -1;
    if (!_isHEVC && _spsData && _ppsData) {
        const uint8_t *ptrs[2] = { _spsData.bytes, _ppsData.bytes };
        size_t sizes[2] = { _spsData.length, _ppsData.length };
        st = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            kCFAllocatorDefault, 2, ptrs, sizes, 4, &newDesc);
    } else if (_isHEVC && _vpsData && _spsData && _ppsData) {
        const uint8_t *ptrs[3] = { _vpsData.bytes, _spsData.bytes, _ppsData.bytes };
        size_t sizes[3] = { _vpsData.length, _spsData.length, _ppsData.length };
        st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            kCFAllocatorDefault, 3, ptrs, sizes, 4, NULL, &newDesc);
    }
    if (st == noErr && newDesc) {
        if (_formatDesc) CFRelease(_formatDesc);
        _formatDesc = newDesc;
        CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(_formatDesc);
        if (dims.width > 0 && dims.height > 0) {
            _videoW = (uint32_t)dims.width;
            _videoH = (uint32_t)dims.height;
        }
    }
}

- (void)submitAVCCPayload:(const void *)bytes length:(size_t)len isKeyframe:(BOOL)isKeyframe {
    if (!_formatDesc || len == 0) return;
    CMBlockBufferRef blockBuf = NULL;
    OSStatus st = CMBlockBufferCreateWithMemoryBlock(
        kCFAllocatorDefault, NULL, len, kCFAllocatorDefault, NULL, 0, len, 0, &blockBuf);
    if (st != noErr || !blockBuf) return;

    st = CMBlockBufferReplaceDataBytes(bytes, blockBuf, 0, len);
    if (st != noErr) {
        CFRelease(blockBuf);
        return;
    }

    CMSampleTimingInfo timing = kCMTimingInfoInvalid;
    timing.presentationTimeStamp = CMTimeMakeWithSeconds(CACurrentMediaTime(), 90000);
    timing.duration = CMTimeMake(1, 60);

    CMSampleBufferRef sampleBuf = NULL;
    size_t sampleSize = len;
    st = CMSampleBufferCreateReady(
        kCFAllocatorDefault, blockBuf, _formatDesc, 1, 1, &timing, 1, &sampleSize, &sampleBuf);
    CFRelease(blockBuf);
    if (st != noErr || !sampleBuf) return;

    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuf, true);
    if (attachments && CFArrayGetCount(attachments) > 0) {
        CFMutableDictionaryRef dict = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(dict, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        if (!isKeyframe) {
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
        }
    }

    [_captureLock lock];
    if (_latestEncodedSample) CFRelease(_latestEncodedSample);
    _latestEncodedSample = (CMSampleBufferRef)CFRetain(sampleBuf);
    if (isKeyframe) {
        if (_latestKeyframeSample) CFRelease(_latestKeyframeSample);
        _latestKeyframeSample = (CMSampleBufferRef)CFRetain(sampleBuf);
    }
    [_captureLock unlock];

    [self displaySampleBuffer:sampleBuf];
    CFRelease(sampleBuf);
}

#pragma mark - Direct CMSampleBuffer (Apple CoreMediaIO USB)

- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer {
    if (!sampleBuffer) return;
    CVImageBufferRef imgBuf = CMSampleBufferGetImageBuffer(sampleBuffer);
    BOOL dimsChanged = NO;
    if (imgBuf) {
        uint32_t newW = (uint32_t)CVPixelBufferGetWidth(imgBuf);
        uint32_t newH = (uint32_t)CVPixelBufferGetHeight(imgBuf);
        if (_videoW > 0 && _videoH > 0 && (newW != _videoW || newH != _videoH)) {
            dimsChanged = YES;
        }
        _videoW = newW;
        _videoH = newH;
        [_captureLock lock];
        if (_latestPixelBuffer) CVPixelBufferRelease(_latestPixelBuffer);
        _latestPixelBuffer = CVPixelBufferRetain(imgBuf);
        [_captureLock unlock];
    }
    [self displaySampleBuffer:sampleBuffer flushFirst:dimsChanged];
}

- (void)displaySampleBuffer:(CMSampleBufferRef)sampleBuffer {
    [self displaySampleBuffer:sampleBuffer flushFirst:NO];
}

- (void)displaySampleBuffer:(CMSampleBufferRef)sampleBuffer flushFirst:(BOOL)flushFirst {
    CFRetain(sampleBuffer);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (flushFirst || self->_displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
            [self->_displayLayer flush];
        }
        [self->_displayLayer enqueueSampleBuffer:sampleBuffer];
        CFRelease(sampleBuffer);

        self->_frameCountInWindow++;
        CFTimeInterval now = CACurrentMediaTime();
        CFTimeInterval elapsed = now - self->_fpsWindowStart;
        if (elapsed >= 0.5) {
            self->_measuredFPS = (double)self->_frameCountInWindow / elapsed;
            self->_frameCountInWindow = 0;
            self->_fpsWindowStart = now;
        }
    });
}

#pragma mark - Snapshot & OCR Extraction

- (void)captureCurrentFrame:(void (^)(CGImageRef _Nullable image))completion {
    [_captureLock lock];
    CVPixelBufferRef pb = _latestPixelBuffer ? CVPixelBufferRetain(_latestPixelBuffer) : NULL;
    CMSampleBufferRef encoded = _latestEncodedSample ? (CMSampleBufferRef)CFRetain(_latestEncodedSample) : NULL;
    CMSampleBufferRef keyframe = _latestKeyframeSample ? (CMSampleBufferRef)CFRetain(_latestKeyframeSample) : NULL;
    CMVideoFormatDescriptionRef fmt = _formatDesc ? (CMVideoFormatDescriptionRef)CFRetain(_formatDesc) : NULL;
    [_captureLock unlock];

    if (pb) {
        CGImageRef img = NULL;
        VTCreateCGImageFromCVPixelBuffer(pb, NULL, &img);
        CVPixelBufferRelease(pb);
        if (encoded) CFRelease(encoded);
        if (keyframe) CFRelease(keyframe);
        if (fmt) CFRelease(fmt);
        if (completion) completion(img);
        if (img) CGImageRelease(img);
        return;
    }

    CMSampleBufferRef targetSample = encoded ?: keyframe;
    if (!targetSample || !fmt) {
        if (encoded) CFRelease(encoded);
        if (keyframe) CFRelease(keyframe);
        if (fmt) CFRelease(fmt);
        if (completion) completion(NULL);
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block CGImageRef decodedImg = NULL;
        VTDecompressionOutputCallbackRecord cb = {
            .decompressionOutputCallback = RLDecompressCallback,
            .decompressionOutputRefCon = &decodedImg
        };
        VTDecompressionSessionRef session = NULL;
        OSStatus st = VTDecompressionSessionCreate(
            kCFAllocatorDefault, fmt, NULL, NULL, &cb, &session);
        if (st == noErr && session) {
            if (keyframe && keyframe != targetSample) {
                VTDecompressionSessionDecodeFrame(session, keyframe, 0, NULL, NULL);
            }
            VTDecompressionSessionDecodeFrame(session, targetSample, 0, NULL, NULL);
            VTDecompressionSessionWaitForAsynchronousFrames(session);
            VTDecompressionSessionInvalidate(session);
            CFRelease(session);
        }
        if (encoded) CFRelease(encoded);
        if (keyframe) CFRelease(keyframe);
        CFRelease(fmt);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(decodedImg);
            if (decodedImg) CGImageRelease(decodedImg);
        });
    });
}

static void RLDecompressCallback(void *decompressionOutputRefCon,
                                 void *sourceFrameRefCon,
                                 OSStatus status,
                                 VTDecodeInfoFlags infoFlags,
                                 CVImageBufferRef imageBuffer,
                                 CMTime presentationTimeStamp,
                                 CMTime presentationDuration) {
    if (status == noErr && imageBuffer) {
        CGImageRef *outImg = (CGImageRef *)decompressionOutputRefCon;
        if (*outImg) CGImageRelease(*outImg);
        VTCreateCGImageFromCVPixelBuffer(imageBuffer, NULL, outImg);
    }
}

#pragma mark - Normalized Touch / Scroll / Key / Drag-Drop Mapping

- (BOOL)normalizedPointFromEvent:(NSEvent *)event outU:(float *)outU outV:(float *)outV {
    if (_videoW == 0 || _videoH == 0) return NO;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    NSRect bounds = self.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return NO;

    CGFloat dispW = (_rotationDegrees == 90 || _rotationDegrees == 270) ? _videoH : _videoW;
    CGFloat dispH = (_rotationDegrees == 90 || _rotationDegrees == 270) ? _videoW : _videoH;
    CGFloat scale = MIN(bounds.size.width / dispW, bounds.size.height / dispH);
    CGFloat drawW = dispW * scale;
    CGFloat drawH = dispH * scale;
    CGFloat originX = (bounds.size.width - drawW) * 0.5;
    CGFloat originY = (bounds.size.height - drawH) * 0.5;

    // AppKit y=0 is bottom; video y=0 is top
    CGFloat relX = (pt.x - originX) / drawW;
    CGFloat relY = 1.0 - ((pt.y - originY) / drawH);
    if (relX < 0 || relX > 1 || relY < 0 || relY > 1) {
        relX = fmax(0.0, fmin(1.0, relX));
        relY = fmax(0.0, fmin(1.0, relY));
    }

    if (_rotationDegrees == 90) {
        CGFloat tmp = relX;
        relX = relY;
        relY = 1.0 - tmp;
    } else if (_rotationDegrees == 180) {
        relX = 1.0 - relX;
        relY = 1.0 - relY;
    } else if (_rotationDegrees == 270) {
        CGFloat tmp = relX;
        relX = 1.0 - relY;
        relY = tmp;
    }

    *outU = (float)relX;
    *outV = (float)relY;
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    _mouseDown = YES;
    float u = 0, v = 0;
    if ([self normalizedPointFromEvent:event outU:&u outV:&v]) {
        if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidTouchAction:normalizedX:normalizedY:)]) {
            [_touchDelegate mirrorViewDidTouchAction:0 normalizedX:u normalizedY:v];
        }
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_mouseDown) return;
    float u = 0, v = 0;
    if ([self normalizedPointFromEvent:event outU:&u outV:&v]) {
        if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidTouchAction:normalizedX:normalizedY:)]) {
            [_touchDelegate mirrorViewDidTouchAction:2 normalizedX:u normalizedY:v];
        }
    }
}

- (void)mouseUp:(NSEvent *)event {
    if (!_mouseDown) return;
    _mouseDown = NO;
    float u = 0, v = 0;
    if ([self normalizedPointFromEvent:event outU:&u outV:&v]) {
        if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidTouchAction:normalizedX:normalizedY:)]) {
            [_touchDelegate mirrorViewDidTouchAction:1 normalizedX:u normalizedY:v];
        }
    }
}

- (void)scrollWheel:(NSEvent *)event {
    float u = 0, v = 0;
    if ([self normalizedPointFromEvent:event outU:&u outV:&v]) {
        if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidScrollDeltaX:deltaY:normalizedX:normalizedY:)]) {
            [_touchDelegate mirrorViewDidScrollDeltaX:(float)event.scrollingDeltaX
                                             deltaY:(float)event.scrollingDeltaY
                                        normalizedX:u
                                        normalizedY:v];
        }
    }
}

- (void)keyDown:(NSEvent *)event {
    if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidPressKey:isDown:)]) {
        [_touchDelegate mirrorViewDidPressKey:event isDown:YES];
    }
}

- (void)keyUp:(NSEvent *)event {
    if ([_touchDelegate respondsToSelector:@selector(mirrorViewDidPressKey:isDown:)]) {
        [_touchDelegate mirrorViewDidPressKey:event isDown:NO];
    }
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return NSDragOperationCopy;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]]
                                               options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count > 0 && [_touchDelegate respondsToSelector:@selector(mirrorViewDidDropFiles:)]) {
        [_touchDelegate mirrorViewDidDropFiles:urls];
        return YES;
    }
    return NO;
}

@end
