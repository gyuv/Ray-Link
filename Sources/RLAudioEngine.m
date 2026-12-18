#import "RLAudioEngine.h"
#import <AudioToolbox/AudioToolbox.h>

static const int kNumAudioBuffers = 12;

typedef struct {
    const void *data;
    UInt32 size;
    AudioStreamPacketDescription pktDesc;
    BOOL consumed;
} RLAACELDPacketCtx;

static OSStatus RLAACELDInputProc(AudioConverterRef inAudioConverter,
                                  UInt32 *ioNumberDataPackets,
                                  AudioBufferList *ioData,
                                  AudioStreamPacketDescription **outDataPacketDescription,
                                  void *inUserData) {
    RLAACELDPacketCtx *ctx = (RLAACELDPacketCtx *)inUserData;
    if (ctx->consumed || ctx->size == 0) {
        *ioNumberDataPackets = 0;
        ioData->mBuffers[0].mData = NULL;
        ioData->mBuffers[0].mDataByteSize = 0;
        return -1; // No more data in this single-packet pass
    }
    ctx->consumed = YES;
    *ioNumberDataPackets = 1;
    ioData->mNumberBuffers = 1;
    ioData->mBuffers[0].mNumberChannels = 2;
    ioData->mBuffers[0].mData = (void *)ctx->data;
    ioData->mBuffers[0].mDataByteSize = ctx->size;
    if (outDataPacketDescription) {
        ctx->pktDesc.mStartOffset = 0;
        ctx->pktDesc.mVariableFramesInPacket = 0;
        ctx->pktDesc.mDataByteSize = ctx->size;
        *outDataPacketDescription = &ctx->pktDesc;
    }
    return noErr;
}

@interface RLAudioEngine () {
    AudioQueueRef _queue;
    AudioQueueBufferRef _buffers[kNumAudioBuffers];
    AudioConverterRef _aacConverter;
    NSMutableData *_ringBuffer;
    NSLock *_ringLock;
    RLAudioStreamFormat _format;
    BOOL _running;
    double _sampleRate;
}
- (void)fillQueueBuffer:(AudioQueueBufferRef)buffer;
@end

static void RLAudioQueueOutputCallback(void *inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer) {
    RLAudioEngine *engine = (__bridge RLAudioEngine *)inUserData;
    [engine fillQueueBuffer:inBuffer];
}

@implementation RLAudioEngine

- (instancetype)init {
    if ((self = [super init])) {
        _volume = 1.0f;
        _ringLock = [[NSLock alloc] init];
        _ringBuffer = [[NSMutableData alloc] initWithCapacity:65536];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)isRunning {
    return _running;
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    [self applyGain];
}

- (void)setVolume:(float)volume {
    _volume = fmaxf(0.0f, fminf(1.0f, volume));
    [self applyGain];
}

- (void)applyGain {
    if (_queue) {
        Float32 gain = _muted ? 0.0f : _volume;
        AudioQueueSetParameter(_queue, kAudioQueueParam_Volume, gain);
    }
}

- (BOOL)startWithFormat:(RLAudioStreamFormat)format error:(NSError **)error {
    [self stop];
    _format = format;
    _sampleRate = (format == RLAudioStreamFormatPCM48kStereo) ? 48000.0 : 44100.0;

    if (format == RLAudioStreamFormatAACELD44k) {
        if (![self setupAACELDDecoder:error]) {
            return NO;
        }
    }

    AudioStreamBasicDescription outDesc = {0};
    outDesc.mSampleRate = _sampleRate;
    outDesc.mFormatID = kAudioFormatLinearPCM;
    outDesc.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    outDesc.mFramesPerPacket = 1;
    outDesc.mChannelsPerFrame = 2;
    outDesc.mBitsPerChannel = 16;
    outDesc.mBytesPerFrame = 4;
    outDesc.mBytesPerPacket = 4;

    OSStatus st = AudioQueueNewOutput(&outDesc, RLAudioQueueOutputCallback, (__bridge void *)self,
                                      NULL, NULL, 0, &_queue);
    if (st != noErr || !_queue) {
        if (error) {
            *error = [NSError errorWithDomain:@"RayLinkAudio" code:st
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to initialize CoreAudio output"}];
        }
        return NO;
    }

    // 480 frames * 4 bytes = 1920 bytes (~10.8 ms at 44.1 kHz, 10 ms at 48 kHz)
    UInt32 bufBytes = (format == RLAudioStreamFormatAACELD44k) ? 1920 * 2 : 1920 * 2;
    for (int i = 0; i < kNumAudioBuffers; i++) {
        st = AudioQueueAllocateBuffer(_queue, bufBytes, &_buffers[i]);
        if (st == noErr && _buffers[i]) {
            memset(_buffers[i]->mAudioData, 0, bufBytes);
            _buffers[i]->mAudioDataByteSize = bufBytes;
            AudioQueueEnqueueBuffer(_queue, _buffers[i], 0, NULL);
        }
    }

    _running = YES;
    [self applyGain];
    st = AudioQueueStart(_queue, NULL);
    if (st != noErr) {
        [self stop];
        if (error) {
            *error = [NSError errorWithDomain:@"RayLinkAudio" code:st
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to start AudioQueue"}];
        }
        return NO;
    }
    return YES;
}

- (BOOL)setupAACELDDecoder:(NSError **)error {
    AudioStreamBasicDescription inDesc = {0};
    inDesc.mSampleRate = 44100.0;
    inDesc.mFormatID = kAudioFormatMPEG4AAC_ELD;
    inDesc.mFramesPerPacket = 480;
    inDesc.mChannelsPerFrame = 2;

    AudioStreamBasicDescription outDesc = {0};
    outDesc.mSampleRate = 44100.0;
    outDesc.mFormatID = kAudioFormatLinearPCM;
    outDesc.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    outDesc.mFramesPerPacket = 1;
    outDesc.mChannelsPerFrame = 2;
    outDesc.mBitsPerChannel = 16;
    outDesc.mBytesPerFrame = 4;
    outDesc.mBytesPerPacket = 4;

    OSStatus st = AudioConverterNew(&inDesc, &outDesc, &_aacConverter);
    if (st != noErr || !_aacConverter) {
        if (error) {
            *error = [NSError errorWithDomain:@"RayLinkAudio" code:st
                                     userInfo:@{NSLocalizedDescriptionKey: @"AudioToolbox AAC-ELD decoder unavailable"}];
        }
        return NO;
    }

    // Build MP4 ESDS magic cookie wrapping ASC [0xF8, 0xE8, 0x50, 0x00] (AirPlay AAC-ELD 44.1kHz stereo 480spf)
    static const uint8_t esdsCookie[] = {
        0x03, 0x80, 0x80, 0x80, 0x25,       // ES_Descriptor tag + size
        0x00, 0x00, 0x00,                   // ES_ID + flags
        0x04, 0x80, 0x80, 0x80, 0x17,       // DecoderConfigDescriptor
        0x40,                               // MPEG-4 Audio
        0x15,                               // Audio stream
        0x00, 0x00, 0x00,                   // bufferSizeDB
        0x00, 0x00, 0x00, 0x00,             // maxBitrate
        0x00, 0x00, 0x00, 0x00,             // avgBitrate
        0x05, 0x80, 0x80, 0x80, 0x04,       // DecoderSpecificInfo (4 bytes)
        0xF8, 0xE8, 0x50, 0x00,             // AudioSpecificConfig: ELD 44.1k stereo
        0x06, 0x80, 0x80, 0x80, 0x01, 0x02  // SLConfigDescriptor
    };
    st = AudioConverterSetProperty(_aacConverter, kAudioConverterDecompressionMagicCookie,
                                   sizeof(esdsCookie), esdsCookie);
    if (st != noErr) {
        // Fallback: try passing raw 4-byte ASC directly
        static const uint8_t rawASC[4] = {0xF8, 0xE8, 0x50, 0x00};
        AudioConverterSetProperty(_aacConverter, kAudioConverterDecompressionMagicCookie,
                                  sizeof(rawASC), rawASC);
    }
    return YES;
}

- (void)enqueueAudioPacket:(NSData *)packet {
    if (!_running || packet.length == 0) return;

    if (_format == RLAudioStreamFormatPCM48kStereo) {
        [self pushPCMData:packet.bytes length:packet.length];
        return;
    }

    if (!_aacConverter) return;
    uint8_t pcmOut[480 * 4 * 2];
    AudioBufferList outList;
    outList.mNumberBuffers = 1;
    outList.mBuffers[0].mNumberChannels = 2;
    outList.mBuffers[0].mData = pcmOut;
    outList.mBuffers[0].mDataByteSize = sizeof(pcmOut);

    UInt32 outPackets = 480;
    RLAACELDPacketCtx ctx = {
        .data = packet.bytes,
        .size = (UInt32)packet.length,
        .consumed = NO
    };
    OSStatus st = AudioConverterFillComplexBuffer(_aacConverter, RLAACELDInputProc, &ctx,
                                                  &outPackets, &outList, NULL);
    if ((st == noErr || st == -1) && outList.mBuffers[0].mDataByteSize > 0) {
        [self pushPCMData:outList.mBuffers[0].mData length:outList.mBuffers[0].mDataByteSize];
    }
}

- (void)pushPCMData:(const void *)bytes length:(NSUInteger)len {
    [_ringLock lock];
    // Adaptive latency cap: keep buffer <= ~140 ms (~26 KB) so lip-sync stays tight over Wi-Fi
    const NSUInteger maxBytes = (NSUInteger)(_sampleRate * 4 * 0.14);
    if (_ringBuffer.length > maxBytes) {
        NSUInteger drop = _ringBuffer.length - (maxBytes / 2);
        drop = (drop / 4) * 4;
        if (drop > 0 && drop < _ringBuffer.length) {
            [_ringBuffer replaceBytesInRange:NSMakeRange(0, drop) withBytes:NULL length:0];
        }
    }
    [_ringBuffer appendBytes:bytes length:len];
    [_ringLock unlock];
}

- (void)fillQueueBuffer:(AudioQueueBufferRef)buffer {
    if (!_running) return;
    UInt32 capacity = buffer->mAudioDataBytesCapacity;
    [_ringLock lock];
    NSUInteger avail = _ringBuffer.length;
    if (avail >= capacity) {
        memcpy(buffer->mAudioData, _ringBuffer.bytes, capacity);
        [_ringBuffer replaceBytesInRange:NSMakeRange(0, capacity) withBytes:NULL length:0];
    } else if (avail > 0) {
        memcpy(buffer->mAudioData, _ringBuffer.bytes, avail);
        memset((uint8_t *)buffer->mAudioData + avail, 0, capacity - avail);
        [_ringBuffer setLength:0];
    } else {
        memset(buffer->mAudioData, 0, capacity);
    }
    [_ringLock unlock];
    buffer->mAudioDataByteSize = capacity;
    AudioQueueEnqueueBuffer(_queue, buffer, 0, NULL);
}

- (void)stop {
    _running = NO;
    if (_queue) {
        AudioQueueStop(_queue, true);
        AudioQueueDispose(_queue, true);
        _queue = NULL;
    }
    if (_aacConverter) {
        AudioConverterDispose(_aacConverter);
        _aacConverter = NULL;
    }
    [_ringLock lock];
    [_ringBuffer setLength:0];
    [_ringLock unlock];
}

@end
