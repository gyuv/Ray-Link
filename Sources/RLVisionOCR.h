#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface RLVisionOCR : NSObject

+ (instancetype)shared;
@property (nonatomic, readonly) NSArray<NSString *> *history;

- (void)recognizeTextInPixelBuffer:(CVPixelBufferRef)pixelBuffer
                        completion:(void (^)(NSString * _Nullable text, NSError * _Nullable error))completion;

- (void)recognizeTextInCGImage:(CGImageRef)image
                    completion:(void (^)(NSString * _Nullable text, NSError * _Nullable error))completion;

- (void)copyTextToPasteboard:(NSString *)text;
- (void)clearHistory;

@end

NS_ASSUME_NONNULL_END
