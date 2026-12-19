#import "WhisperBridge.h"
#import <whisper/whisper.h>

@implementation WBWhisperEngine {
    struct whisper_context *_context;
}

- (nullable instancetype)initWithModelPath:(NSString *)path {
    self = [super init];
    if (self == nil) {
        return nil;
    }

    struct whisper_context_params params = whisper_context_default_params();
    params.use_gpu = false;
    _context = whisper_init_from_file_with_params(path.fileSystemRepresentation, params);

    if (_context == nullptr) {
        return nil;
    }
    return self;
}

- (void)dealloc {
    if (_context != nullptr) {
        whisper_free(_context);
        _context = nullptr;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)transcribeSamples:(const float *)samples
                                                         count:(int32_t)count
                                                      language:(NSString *)language
                                                       threads:(NSInteger)threads {
    if (_context == nullptr || samples == nullptr || count <= 0) {
        return @[];
    }

    struct whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.print_realtime = false;
    params.print_progress = false;
    params.print_timestamps = false;
    params.print_special = false;
    params.translate = false;
    params.language = language.UTF8String;
    params.n_threads = (int)threads;
    params.no_context = true;

    const int result = whisper_full(_context, params, samples, count);
    if (result != 0) {
        return @[];
    }

    const int segments = whisper_full_n_segments(_context);
    NSMutableArray<NSDictionary<NSString *, id> *> *output =
        [NSMutableArray arrayWithCapacity:(NSUInteger)MAX(segments, 0)];

    for (int i = 0; i < segments; i++) {
        const char *rawText = whisper_full_get_segment_text(_context, i);
        if (rawText == nullptr) {
            continue;
        }

        NSString *text = [NSString stringWithUTF8String:rawText];
        if (text.length == 0) {
            continue;
        }

        const double start = (double)whisper_full_get_segment_t0(_context, i) / 100.0;
        [output addObject:@{ @"text": text, @"start": @(start) }];
    }

    return output;
}

@end
