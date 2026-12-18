#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, RLAudioStreamFormat) {
    RLAudioStreamFormatPCM48kStereo = 0, // scrcpy raw PCM: 48000 Hz, 2ch, s16le
    RLAudioStreamFormatAACELD44k    = 1, // AirPlay AAC-ELD: 44100 Hz, 2ch, 480 spf
};

@interface RLAudioEngine : NSObject

@property (nonatomic, assign) BOOL muted;
@property (nonatomic, assign) float volume; // 0.0 .. 1.0
@property (nonatomic, readonly) BOOL isRunning;

- (BOOL)startWithFormat:(RLAudioStreamFormat)format error:(NSError **)error;
- (void)enqueueAudioPacket:(NSData *)packet;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
