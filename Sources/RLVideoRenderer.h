#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

@protocol RLVideoTouchDelegate <NSObject>
@optional
- (void)mirrorViewDidTouchAction:(uint8_t)action normalizedX:(float)u normalizedY:(float)v;
- (void)mirrorViewDidScrollDeltaX:(float)dx deltaY:(float)dy normalizedX:(float)u normalizedY:(float)v;
- (void)mirrorViewDidDropFiles:(NSArray<NSURL *> *)urls;
- (void)mirrorViewDidPressKey:(NSEvent *)event isDown:(BOOL)isDown;
@end

@interface RLVideoRendererView : NSView

@property (nonatomic, weak, nullable) id<RLVideoTouchDelegate> touchDelegate;
@property (nonatomic, assign) NSInteger rotationDegrees; // 0, 90, 180, 270
@property (nonatomic, readonly) uint32_t videoWidth;
@property (nonatomic, readonly) uint32_t videoHeight;
@property (nonatomic, readonly) double currentFPS;

/// Configure from raw avcC / hvcC atom (used by AirPlay)
- (BOOL)configureWithAtom:(NSData *)atomData isHEVC:(BOOL)isHEVC width:(uint32_t)width height:(uint32_t)height;

/// Enqueue 4-byte length-prefixed AVCC/HVCC access unit (used by AirPlay)
- (void)enqueueLengthPrefixedFrame:(NSData *)frameData;

/// Enqueue Annex-B config or media packet (used by Android scrcpy)
- (void)enqueueAnnexBPacket:(NSData *)packet isHEVC:(BOOL)isHEVC isConfig:(BOOL)isConfig width:(uint32_t)width height:(uint32_t)height;

/// Enqueue a ready CMSampleBuffer directly (used by CoreMediaIO Apple USB capture)
- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer;

/// Capture current frame as CGImage (for Vision OCR or PNG snapshot)
- (void)captureCurrentFrame:(void (^)(CGImageRef _Nullable image))completion;

- (void)resetStream;

@end

NS_ASSUME_NONNULL_END
