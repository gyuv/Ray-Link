#import <Foundation/Foundation.h>
#import "RayLinkModels.h"

NS_ASSUME_NONNULL_BEGIN

@protocol RLAirPlayServerDelegate <NSObject>
- (void)airPlayServerDidChangeState:(RLMirrorState)state deviceName:(nullable NSString *)deviceName;
- (void)airPlayServerDidReceiveVideoConfig:(NSData *)atomData isHEVC:(BOOL)isHEVC width:(uint32_t)width height:(uint32_t)height;
- (void)airPlayServerDidReceiveVideoFrame:(NSData *)avccFrame;
- (void)airPlayServerDidReceiveAudioPacket:(NSData *)aacEldFrame;
- (void)airPlayServerDidFailWithError:(NSString *)message;
@end

@interface RLAirPlayServer : NSObject

@property (nonatomic, weak, nullable) id<RLAirPlayServerDelegate> delegate;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) uint16_t boundPort;

- (BOOL)startWithName:(NSString *)name port:(uint16_t)port allowHEVC:(BOOL)allowHEVC error:(NSError **)error;
- (void)stop;

// Exposed for LAN reachability & macOS Firewall check
+ (nullable NSString *)primaryWiFiIPv4Address;
+ (BOOL)isLANReachableOnIP:(NSString *)ip port:(uint16_t)port;
+ (BOOL)isMacOSFirewallEnabled;
+ (BOOL)authorizeAppInMacOSFirewallWithError:(NSString * _Nullable * _Nullable)errorMsg;

// Exposed for deterministic protocol verification tests
+ (NSData *)sessionKeyFromFairPlay:(NSData *)fpKey ecdhSecret:(nullable NSData *)ecdhSecret;
+ (void)streamKey:(NSData * _Nonnull * _Nonnull)outKey iv:(NSData * _Nonnull * _Nonnull)outIV fromAESKey:(NSData *)aesKey streamConnectionID:(uint64_t)streamID;
+ (nullable NSData *)extractHVCCFromSampleEntry:(NSData *)entry;
+ (BOOL)isValidNALChain:(NSData *)data;
+ (NSData *)aes128CTRTransform:(NSData *)input key:(NSData *)key iv:(NSData *)iv;
+ (NSData *)aes128CBCDecryptWholeBlocks:(NSData *)input key:(NSData *)key iv:(NSData *)iv;

@end

// Identity & PairVerify classes exposed for tests
@interface RLAirPlayIdentity : NSObject
@property (nonatomic, readonly) NSData *publicKey; // 32 bytes
@property (nonatomic, readonly) NSData *secretKey; // 64 bytes (TweetNaCl format)
@property (nonatomic, readonly) NSString *macAddress;
+ (instancetype)loadOrCreateInDirectory:(NSString *)dir;
- (instancetype)initWithSeed32:(NSData *)seed macAddress:(NSString *)mac;
@end

@interface RLAirPlayPairVerify : NSObject
@property (nonatomic, readonly, nullable) NSData *sharedSecret;
- (NSData *)handleBody:(NSData *)body identity:(RLAirPlayIdentity *)identity;
- (NSData *)handleBody:(NSData *)body identity:(RLAirPlayIdentity *)identity fixedX25519Secret:(nullable NSData *)fixedSecret;
@end

@interface RLAirPlayFairPlay : NSObject
- (nullable NSData *)handleSetupBody:(NSData *)body;
- (nullable NSData *)decryptEKey:(NSData *)ekey;
@end

NS_ASSUME_NONNULL_END
