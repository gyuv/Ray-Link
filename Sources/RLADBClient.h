#import <Foundation/Foundation.h>
#import "RayLinkModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface RLMdnsServiceInfo : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *kind;
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) uint16_t port;
@end

@interface RLADBClient : NSObject

@property (nonatomic, assign) uint16_t serverPort; // default 5037
@property (nonatomic, readonly, nullable) NSString *resolvedAdbExecutable;
@property (nonatomic, readonly) BOOL didStartServer;

+ (instancetype)shared;

/// Locate adb on the Mac (PATH, Android SDK, Homebrew, or RayLink AppSupport)
- (nullable NSString *)findAdbExecutable;

/// Download and install official Google macOS platform-tools (~8MB, Universal)
- (void)installOfficialPlatformToolsWithProgress:(void (^)(double progress, NSString *status))progress
                                        completion:(void (^)(BOOL success, NSString * _Nullable errorMsg))completion;

/// Ensure adb daemon is running on localhost:5037
- (BOOL)ensureServerRunning:(NSError **)error;
- (void)stopServerIfStartedByUs;

/// ADB Host Protocol framing (exposed for unit tests)
+ (NSData *)encodeRequestFrame:(NSString *)payload;
+ (nullable NSArray<RLDevice *> *)parseDevicesLOutput:(NSString *)output;
+ (nullable NSString *)parseWlanIPFromOutput:(NSString *)ipOutput;
+ (NSArray<RLMdnsServiceInfo *> *)parseMdnsServicesOutput:(NSString *)output;
+ (BOOL)parseEndpoint:(NSString *)endpoint outHost:(NSString * _Nonnull * _Nonnull)outHost outPort:(uint16_t *)outPort;
+ (NSString *)wirelessQRPayloadWithName:(NSString *)name password:(NSString *)password;

/// Live ADB queries
- (NSArray<RLDevice *> *)listDevices:(NSError **)error;
- (nullable NSString *)shellOnSerial:(NSString *)serial command:(NSString *)cmd error:(NSError **)error;
- (BOOL)pushData:(NSData *)data toRemotePath:(NSString *)remotePath serial:(NSString *)serial error:(NSError **)error;
- (BOOL)pushFileURL:(NSURL *)fileURL toRemoteDir:(NSString *)remoteDir serial:(NSString *)serial progress:(void (^ _Nullable)(double))progress error:(NSError **)error;
- (BOOL)installAPKAtURL:(NSURL *)apkURL serial:(NSString *)serial error:(NSError **)error;
- (BOOL)forwardSerial:(NSString *)serial localPort:(uint16_t)localPort remoteSocket:(NSString *)remoteSocket error:(NSError **)error;
- (void)removeForwardSerial:(NSString *)serial localPort:(uint16_t)localPort;
- (int)openDeviceService:(NSString *)service serial:(NSString *)serial error:(NSError **)error;

/// Wireless ADB helpers
- (nullable NSString *)switchUSBDeviceToWiFi:(NSString *)serial error:(NSError **)error;
- (BOOL)connectWiFiEndpoint:(NSString *)host port:(uint16_t)port replyOut:(NSString * _Nullable * _Nullable)replyOut;
- (BOOL)pairWiFiEndpoint:(NSString *)host port:(uint16_t)port code:(NSString *)code replyOut:(NSString * _Nullable * _Nullable)replyOut;
- (NSArray<RLMdnsServiceInfo *> *)mdnsServices;

/// Android Apps Launcher
- (NSArray<RLAndroidApp *> *)listLaunchableAppsForSerial:(NSString *)serial;
- (void)launchPackage:(NSString *)packageName serial:(NSString *)serial;

@end

NS_ASSUME_NONNULL_END
