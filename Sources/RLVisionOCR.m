#import "RLVisionOCR.h"
#import <Vision/Vision.h>
#import <AppKit/AppKit.h>

@interface RLVisionOCR ()
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableHistory;
@end

@implementation RLVisionOCR

+ (instancetype)shared {
    static RLVisionOCR *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[RLVisionOCR alloc] init];
    });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _mutableHistory = [NSMutableArray array];
    }
    return self;
}

- (NSArray<NSString *> *)history {
    return [_mutableHistory copy];
}

- (void)clearHistory {
    [_mutableHistory removeAllObjects];
}

- (void)copyTextToPasteboard:(NSString *)text {
    if (text.length == 0) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:text forType:NSPasteboardTypeString];
    if (![_mutableHistory.lastObject isEqualToString:text]) {
        [_mutableHistory addObject:text];
        if (_mutableHistory.count > 25) {
            [_mutableHistory removeObjectAtIndex:0];
        }
    }
}

- (void)recognizeTextInPixelBuffer:(CVPixelBufferRef)pixelBuffer
                        completion:(void (^)(NSString * _Nullable text, NSError * _Nullable error))completion {
    if (!pixelBuffer) {
        if (completion) completion(nil, nil);
        return;
    }
    CVPixelBufferRetain(pixelBuffer);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixelBuffer options:@{}];
        [self runOCRWithHandler:handler completion:^(NSString *text, NSError *err) {
            CVPixelBufferRelease(pixelBuffer);
            if (completion) completion(text, err);
        }];
    });
}

- (void)recognizeTextInCGImage:(CGImageRef)image
                    completion:(void (^)(NSString * _Nullable text, NSError * _Nullable error))completion {
    if (!image) {
        if (completion) completion(nil, nil);
        return;
    }
    CGImageRetain(image);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
        [self runOCRWithHandler:handler completion:^(NSString *text, NSError *err) {
            CGImageRelease(image);
            if (completion) completion(text, err);
        }];
    });
}

- (void)runOCRWithHandler:(VNImageRequestHandler *)handler
               completion:(void (^)(NSString * _Nullable text, NSError * _Nullable error))completion {
    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *req, NSError *err) {
        if (err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(nil, err);
            });
            return;
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (VNRecognizedTextObservation *obs in req.results) {
            VNRecognizedText *top = [obs topCandidates:1].firstObject;
            if (top.string.length > 0) {
                [lines addObject:top.string];
            }
        }
        NSString *joined = [lines componentsJoinedByString:@"\n"];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (joined.length > 0) {
                [self copyTextToPasteboard:joined];
            }
            if (completion) completion(joined, nil);
        });
    }];
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection = NO;
    NSError *performError = nil;
    [handler performRequests:@[request] error:&performError];
    if (performError) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, performError);
        });
    }
}

@end
