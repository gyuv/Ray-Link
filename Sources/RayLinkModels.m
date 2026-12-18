#import "RayLinkModels.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <stdlib.h>

// Required by TweetNaCl (with optional deterministic override for protocol unit tests)
static const uint8_t *gRandomBytesOverride = NULL;
static size_t gRandomBytesOverrideLen = 0;

void RLSetRandomBytesOverride(const uint8_t *bytes, size_t len) {
    gRandomBytesOverride = bytes;
    gRandomBytesOverrideLen = len;
}

void randombytes(unsigned char *buf, unsigned long long len) {
    if (gRandomBytesOverride && len <= gRandomBytesOverrideLen) {
        memcpy(buf, gRandomBytesOverride, (size_t)len);
        return;
    }
    arc4random_buf(buf, (size_t)len);
}

@implementation RLDevice
@end

@implementation RLSessionStats
- (instancetype)init {
    if ((self = [super init])) {
        _codecName = @"H.264";
        _modeLabel = @"Idle";
        _deviceName = @"";
    }
    return self;
}
@end

@implementation RLAndroidApp
@end

@implementation RLAppSettings

+ (instancetype)shared {
    static RLAppSettings *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[RLAppSettings alloc] init];
        [instance load];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _maxSize = 1920;
        _bitRateMbps = 12;
        _maxFps = 60;
        _preferHEVC = NO;
        _airPlayHEVC = YES;
        _audioEnabled = YES;
        _audioKeepOnDevice = NO;
        _airPlayName = @"Ray-Link";
        _airPlayPort = 7100;
        _showLiveStats = YES;
        _borderlessOBSMode = NO;
        _alwaysOnTop = NO;
        _minimizeToMenuBarOnClose = YES;
    }
    return self;
}

+ (NSString *)appSupportDirectory {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = paths.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *dir = [base stringByAppendingPathComponent:@"RayLink"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

+ (NSString *)logsDirectory {
    NSString *dir = [[self appSupportDirectory] stringByAppendingPathComponent:@"logs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

+ (NSString *)settingsPath {
    return [[self appSupportDirectory] stringByAppendingPathComponent:@"settings.json"];
}

- (void)load {
    NSData *data = [NSData dataWithContentsOfFile:[RLAppSettings settingsPath]];
    if (!data) return;
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![dict isKindOfClass:[NSDictionary class]]) return;

    if (dict[@"maxSize"]) _maxSize = [dict[@"maxSize"] unsignedIntValue];
    if (dict[@"bitRateMbps"]) _bitRateMbps = [dict[@"bitRateMbps"] unsignedIntValue];
    if (dict[@"maxFps"]) _maxFps = [dict[@"maxFps"] unsignedIntValue];
    if (dict[@"preferHEVC"]) _preferHEVC = [dict[@"preferHEVC"] boolValue];
    if (dict[@"airPlayHEVC"]) _airPlayHEVC = [dict[@"airPlayHEVC"] boolValue];
    if (dict[@"audioEnabled"]) _audioEnabled = [dict[@"audioEnabled"] boolValue];
    if (dict[@"audioKeepOnDevice"]) _audioKeepOnDevice = [dict[@"audioKeepOnDevice"] boolValue];
    if ([dict[@"airPlayName"] isKindOfClass:[NSString class]] && [dict[@"airPlayName"] length] > 0) {
        _airPlayName = [dict[@"airPlayName"] copy];
    }
    if (dict[@"airPlayPort"]) {
        uint16_t p = (uint16_t)[dict[@"airPlayPort"] unsignedIntValue];
        if (p > 0) _airPlayPort = p;
    }
    if (dict[@"showLiveStats"]) _showLiveStats = [dict[@"showLiveStats"] boolValue];
    if (dict[@"borderlessOBSMode"]) _borderlessOBSMode = [dict[@"borderlessOBSMode"] boolValue];
    if (dict[@"alwaysOnTop"]) _alwaysOnTop = [dict[@"alwaysOnTop"] boolValue];
    if (dict[@"minimizeToMenuBarOnClose"]) _minimizeToMenuBarOnClose = [dict[@"minimizeToMenuBarOnClose"] boolValue];
    if ([dict[@"customAdbPath"] isKindOfClass:[NSString class]]) {
        _customAdbPath = [dict[@"customAdbPath"] copy];
    }
}

- (void)save {
    NSMutableDictionary *dict = [@{
        @"maxSize": @(_maxSize),
        @"bitRateMbps": @(_bitRateMbps),
        @"maxFps": @(_maxFps),
        @"preferHEVC": @(_preferHEVC),
        @"airPlayHEVC": @(_airPlayHEVC),
        @"audioEnabled": @(_audioEnabled),
        @"audioKeepOnDevice": @(_audioKeepOnDevice),
        @"airPlayName": _airPlayName ?: @"Ray-Link",
        @"airPlayPort": @(_airPlayPort),
        @"showLiveStats": @(_showLiveStats),
        @"borderlessOBSMode": @(_borderlessOBSMode),
        @"alwaysOnTop": @(_alwaysOnTop),
        @"minimizeToMenuBarOnClose": @(_minimizeToMenuBarOnClose),
    } mutableCopy];
    if (_customAdbPath.length > 0) {
        dict[@"customAdbPath"] = _customAdbPath;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:nil];
    if (data) {
        [data writeToFile:[RLAppSettings settingsPath] atomically:YES];
    }
}

+ (BOOL)saveKeychainSecret:(NSString *)secret account:(NSString *)account {
    if (!secret || !account) return NO;
    [self deleteKeychainSecretForAccount:account];
    NSData *secretData = [secret dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: RAYLINK_BUNDLE_ID,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecValueData: secretData,
    };
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
    return status == errSecSuccess;
}

+ (nullable NSString *)loadKeychainSecretForAccount:(NSString *)account {
    if (!account) return nil;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: RAYLINK_BUNDLE_ID,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecSuccess && result != NULL) {
        NSData *data = (__bridge_transfer NSData *)result;
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    return nil;
}

+ (void)deleteKeychainSecretForAccount:(NSString *)account {
    if (!account) return;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: RAYLINK_BUNDLE_ID,
        (__bridge id)kSecAttrAccount: account,
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

@end

NSString *RLHexStringFromData(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; i++) {
        [s appendFormat:@"%02x", bytes[i]];
    }
    return s;
}

NSData * _Nullable RLDataFromHexString(NSString *hex) {
    NSString *clean = [hex stringByReplacingOccurrencesOfString:@" " withString:@""];
    if (clean.length % 2 != 0) return nil;
    NSMutableData *data = [NSMutableData dataWithCapacity:clean.length / 2];
    for (NSUInteger i = 0; i < clean.length; i += 2) {
        unsigned int byteVal = 0;
        NSScanner *scanner = [NSScanner scannerWithString:[clean substringWithRange:NSMakeRange(i, 2)]];
        if (![scanner scanHexInt:&byteVal]) return nil;
        uint8_t b = (uint8_t)byteVal;
        [data appendBytes:&b length:1];
    }
    return data;
}

NSData *RLSHA256(NSData *data) {
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:CC_SHA256_DIGEST_LENGTH];
}

NSData *RLSHA512_16(NSArray<NSData *> *parts) {
    CC_SHA512_CTX ctx;
    CC_SHA512_Init(&ctx);
    for (NSData *p in parts) {
        CC_SHA512_Update(&ctx, p.bytes, (CC_LONG)p.length);
    }
    uint8_t digest[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512_Final(digest, &ctx);
    return [NSData dataWithBytes:digest length:16];
}
