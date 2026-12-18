#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define RAYLINK_VERSION @"1.1.1"
#define RAYLINK_BUNDLE_ID @"com.gyuv.raylink"

typedef NS_ENUM(NSInteger, RLPlatform) {
    RLPlatformAndroid = 0,
    RLPlatformApple   = 1,
};

typedef NS_ENUM(NSInteger, RLTransport) {
    RLTransportUSB  = 0,
    RLTransportWiFi = 1,
};

typedef NS_ENUM(NSInteger, RLMirrorState) {
    RLMirrorStateIdle = 0,
    RLMirrorStateConnecting,
    RLMirrorStateWaitingAirPlay,
    RLMirrorStateStreaming,
    RLMirrorStateError,
};

@interface RLDevice : NSObject
@property (nonatomic, copy) NSString *deviceId;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy, nullable) NSString *modelName;
@property (nonatomic, copy, nullable) NSString *osVersion;
@property (nonatomic, assign) RLPlatform platform;
@property (nonatomic, assign) RLTransport transport;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, assign) BOOL isAuthorized;
@property (nonatomic, assign) BOOL isAirPlayReceiver;
@property (nonatomic, copy, nullable) NSString *ipAddress;
@property (nonatomic, copy, nullable) NSString *avDeviceUniqueID;
@property (nonatomic, copy, nullable) NSString *adbSerial;
@property (nonatomic, assign) uint64_t adbTransportId;
@end

@interface RLSessionStats : NSObject
@property (nonatomic, assign) uint32_t videoWidth;
@property (nonatomic, assign) uint32_t videoHeight;
@property (nonatomic, assign) double fps;
@property (nonatomic, assign) double bitrateMbps;
@property (nonatomic, assign) double latencyMs;
@property (nonatomic, copy) NSString *codecName;
@property (nonatomic, copy) NSString *modeLabel;
@property (nonatomic, copy) NSString *deviceName;
@property (nonatomic, assign) BOOL audioActive;
@end

@interface RLAndroidApp : NSObject
@property (nonatomic, copy) NSString *packageName;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) BOOL isSystem;
@end

@interface RLAppSettings : NSObject
@property (nonatomic, assign) uint32_t maxSize;         // 0 = native, default 1920
@property (nonatomic, assign) uint32_t bitRateMbps;     // default 12
@property (nonatomic, assign) uint32_t maxFps;          // default 60
@property (nonatomic, assign) BOOL preferHEVC;          // Android HEVC toggle
@property (nonatomic, assign) BOOL airPlayHEVC;         // AirPlay HEVC toggle
@property (nonatomic, assign) BOOL audioEnabled;        // default YES
@property (nonatomic, assign) BOOL audioKeepOnDevice;   // Android 13+ audio_dup
@property (nonatomic, copy) NSString *airPlayName;      // default @"Ray-Link"
@property (nonatomic, assign) uint16_t airPlayPort;     // default 7100
@property (nonatomic, assign) BOOL showLiveStats;       // default YES
@property (nonatomic, assign) BOOL borderlessOBSMode;   // default NO
@property (nonatomic, assign) BOOL alwaysOnTop;         // default NO
@property (nonatomic, assign) BOOL minimizeToMenuBarOnClose; // default YES
@property (nonatomic, copy, nullable) NSString *customAdbPath;

+ (instancetype)shared;
- (void)load;
- (void)save;
+ (NSString *)appSupportDirectory;
+ (NSString *)logsDirectory;
+ (BOOL)saveKeychainSecret:(NSString *)secret account:(NSString *)account;
+ (nullable NSString *)loadKeychainSecretForAccount:(NSString *)account;
+ (void)deleteKeychainSecretForAccount:(NSString *)account;
@end

// Hex & Crypto helpers
NSString *RLHexStringFromData(NSData *data);
NSData * _Nullable RLDataFromHexString(NSString *hex);
NSData *RLSHA256(NSData *data);
NSData *RLSHA512_16(NSArray<NSData *> *parts);

NS_ASSUME_NONNULL_END
