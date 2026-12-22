#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Objective-C boundary around whisper.cpp. Keeping GGML headers inside this
/// target prevents their declarations from colliding with llama.cpp in Swift.
@interface WBWhisperEngine : NSObject

- (nullable instancetype)initWithModelPath:(NSString *)path
    NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (nullable NSArray<NSDictionary<NSString *, id> *> *)transcribeSamples:(const float *)samples
                                                         count:(int32_t)count
                                                      language:(NSString *)language
                                                       threads:(NSInteger)threads;

@end

NS_ASSUME_NONNULL_END
