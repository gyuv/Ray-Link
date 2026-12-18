#import <Foundation/Foundation.h>
#import "RayLinkModels.h"

NS_ASSUME_NONNULL_BEGIN

@protocol RLScrcpySessionDelegate <NSObject>
- (void)scrcpyDidChangeState:(RLMirrorState)state message:(nullable NSString *)message;
- (void)scrcpyDidReceiveVideoPacket:(NSData *)packet isHEVC:(BOOL)isHEVC isConfig:(BOOL)isConfig width:(uint32_t)width height:(uint32_t)height;
- (void)scrcpyDidReceiveAudioPCM:(NSData *)pcmData;
- (void)scrcpyDidReceiveDeviceClipboard:(NSString *)text;
@end

@interface RLScrcpySession : NSObject

@property (nonatomic, weak, nullable) id<RLScrcpySessionDelegate> delegate;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) uint32_t videoWidth;
@property (nonatomic, readonly) uint32_t videoHeight;
@property (nonatomic, readonly) BOOL isHEVC;
@property (nonatomic, readonly, copy, nullable) NSString *activeSerial;

- (void)startWithSerial:(NSString *)serial settings:(RLAppSettings *)settings;
- (void)stop;

// Control actions
- (void)sendTouchAction:(uint8_t)action normalizedX:(float)u normalizedY:(float)v;
- (void)sendScrollDeltaX:(float)dx deltaY:(float)dy normalizedX:(float)u normalizedY:(float)v;
- (void)sendKeycode:(int32_t)keycode action:(uint8_t)action meta:(int32_t)meta;
- (void)sendKeyTap:(int32_t)keycode meta:(int32_t)meta;
- (void)sendText:(NSString *)text;
- (void)sendBackOrScreenOn;
- (void)sendExpandNotifications;
- (void)sendExpandSettings;
- (void)sendSetClipboard:(NSString *)text paste:(BOOL)paste;
- (void)sendSetDisplayPower:(BOOL)on;
- (void)sendRotateDevice;
- (void)sendStartApp:(NSString *)packageName;

// Wire encoders exposed for byte-level protocol verification tests
+ (NSData *)encodeKeyAction:(uint8_t)action keycode:(int32_t)keycode repeat:(int32_t)repeat meta:(int32_t)meta;
+ (NSData *)encodeText:(NSString *)text;
+ (NSData *)encodeTouchAction:(uint8_t)action pointer:(int64_t)pointer x:(int32_t)x y:(int32_t)y width:(uint16_t)w height:(uint16_t)h pressure:(float)pressure;
+ (NSData *)encodeScrollX:(int32_t)x y:(int32_t)y width:(uint16_t)w height:(uint16_t)h hDelta:(float)hd vDelta:(float)vd;
+ (NSData *)encodeSetDisplayPower:(BOOL)on;
+ (NSData *)encodeStartApp:(NSString *)packageName;

@end

NS_ASSUME_NONNULL_END
