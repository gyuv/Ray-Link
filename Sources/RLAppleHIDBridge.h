#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RLAppleHIDProbeResult : NSObject
@property (nonatomic, strong) NSArray<NSDictionary *> *usbDevices;
@property (nonatomic, strong) NSArray<NSString *> *wifiPairedUDIDs;
@property (nonatomic, strong) NSArray<NSString *> *wifiOnlineUDIDs;
@end

@protocol RLAppleHIDBridgeDelegate <NSObject>
@optional
- (void)appleHIDBridgeDidConnectOverWiFi:(BOOL)isWiFi udid:(NSString *)udid;
- (void)appleHIDBridgeDidReceiveStatus:(NSString *)message;
- (void)appleHIDBridgeDidDisconnectWithError:(nullable NSString *)errorMessage;
@end

@interface RLAppleHIDBridge : NSObject

@property (nonatomic, weak, nullable) id<RLAppleHIDBridgeDelegate> delegate;
@property (nonatomic, readonly) BOOL isSessionActive;
@property (nonatomic, readonly) BOOL isWiFiSession;

+ (nullable NSString *)helperExecutablePath;
+ (BOOL)hasAnyWiFiPairingRecord;

- (void)probeWithCompletion:(void (^)(RLAppleHIDProbeResult * _Nullable result))completion;
- (void)prepareWiFiForUDID:(NSString *)udid
              statusUpdate:(void (^ _Nullable)(NSString *status))statusUpdate
                completion:(void (^)(BOOL success, NSString *message))completion;

- (void)startSessionOverWiFi:(BOOL)overWiFi udid:(nullable NSString *)udid;
- (void)stopSession;

- (void)sendTouchContact:(BOOL)contact normalizedU:(float)u normalizedV:(float)v isLandscape:(BOOL)isLandscape;
- (void)sendSwipeFromU1:(float)u1 v1:(float)v1 toU2:(float)u2 v2:(float)v2 isLandscape:(BOOL)isLandscape;
- (void)sendText:(NSString *)text;
- (void)sendHIDUsages:(NSArray<NSNumber *> *)usages;
- (void)sendButton:(NSString *)buttonName;
- (void)sendAction:(NSString *)actionName text:(nullable NSString *)text;

@end

NS_ASSUME_NONNULL_END
