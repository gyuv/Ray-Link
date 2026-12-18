#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import "RayLinkModels.h"

NS_ASSUME_NONNULL_BEGIN

@protocol RLAppleUSBBridgeDelegate <NSObject>
- (void)appleUSBBridgeDidUpdateDevices:(NSArray<RLDevice *> *)devices;
- (void)appleUSBBridgeDidOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer;
- (void)appleUSBBridgeDidChangeState:(RLMirrorState)state message:(nullable NSString *)message;
@end

@interface RLAppleUSBBridge : NSObject

@property (nonatomic, weak, nullable) id<RLAppleUSBBridgeDelegate> delegate;
@property (nonatomic, assign) BOOL muted;
@property (nonatomic, assign) float volume;
@property (nonatomic, readonly) BOOL isMirroring;

- (void)enableScreenCaptureDevices;
- (NSArray<RLDevice *> *)discoverAppleUSBDevices;
- (BOOL)startMirroringDeviceWithUniqueID:(NSString *)uniqueID error:(NSError **)error;
- (void)stopMirroring;

@end

NS_ASSUME_NONNULL_END
