#import "HPPlayer.h"

@implementation HPPlayer {
    dispatch_queue_t _q;
    AVAudioEngine *_engine;          // touched only on _q
    AVAudioPlayerNode *_node;        // touched only on _q
    AVAudioFormat *_connected;       // touched only on _q
    long _token;                     // main thread
    BOOL _pollPending;               // main thread
    NSTimer *_timer;
    // describing what is scheduled (main thread copy)
    long _start, _firstLen, _loopStart, _loopLen;
}

- (instancetype)init
{
    if ((self = [super init])) _q = dispatch_queue_create("hushprint.audio", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (void)changed { if (self.onChange) self.onChange(); }

- (void)setStateMain:(HPPlayerState)s { _state = s; [self changed]; }

- (void)playFirst:(AVAudioPCMBuffer *)first startFrame:(long)startFrame loop:(AVAudioPCMBuffer *)loopBuf loopStart:(long)loopStart
{
    if (_state == HPPlayerUnavailable) { [self changed]; return; }
    if (_state == HPPlayerStarting) return;     // still waiting for the audio system
    long token = ++_token;
    _start = startFrame; _firstLen = first.frameLength; _loopStart = loopStart; _loopLen = loopBuf ? loopBuf.frameLength : 0;
    _position = startFrame;
    BOOL needStart = (_engine == nil);
    if (needStart) {
        _state = HPPlayerStarting; [self changed];
        // if the audio system does not answer within 5 s, give up on playback for this session
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (self->_state == HPPlayerStarting) {
                self.problem = @"The Mac's audio output is not responding, so preview playback is off. Processing and export still work.";
                self->_playing = NO;
                [self setStateMain:HPPlayerUnavailable];
            }
        });
    }
    dispatch_async(_q, ^{
        NSError *err = nil;
        if (!self->_engine) {
            AVAudioEngine *e = [[AVAudioEngine alloc] init];
            AVAudioPlayerNode *n = [[AVAudioPlayerNode alloc] init];
            [e attachNode:n];
            [e connect:n to:e.mainMixerNode format:first.format];
            self->_connected = first.format;
            [e prepare];
            if (![e startAndReturnError:&err]) {
                NSString *why = err.localizedDescription ?: @"unknown error";
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.problem = [NSString stringWithFormat:@"Audio output could not start (%@). Processing and export still work.", why];
                    [self setStateMain:HPPlayerUnavailable];
                });
                return;
            }
            self->_engine = e; self->_node = n;
        }
        if (![self->_connected isEqual:first.format]) {
            [self->_node stop];
            [self->_engine stop];
            [self->_engine disconnectNodeOutput:self->_node];
            [self->_engine connect:self->_node to:self->_engine.mainMixerNode format:first.format];
            self->_connected = first.format;
            if (![self->_engine startAndReturnError:&err]) {
                dispatch_async(dispatch_get_main_queue(), ^{ self.problem = @"Audio output could not restart."; [self setStateMain:HPPlayerUnavailable]; });
                return;
            }
        }
        [self->_node stop];
        if (!self->_engine.isRunning) [self->_engine startAndReturnError:&err];
        [self->_node scheduleBuffer:first atTime:nil options:0 completionHandler:loopBuf ? nil : ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                if (token == self->_token && self->_playing) { self->_playing = NO; [self stopTimer]; [self changed]; }
            });
        }];
        if (loopBuf) [self->_node scheduleBuffer:loopBuf atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil];
        [self->_node play];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != self->_token) return;
            if (self->_state != HPPlayerUnavailable) self->_state = HPPlayerReady;
            if (self->_state == HPPlayerReady) { self->_playing = YES; [self startTimer]; }
            [self changed];
        });
    });
}

- (void)stop
{
    _token++;
    BOOL was = _playing;
    _playing = NO;
    [self stopTimer];
    if (_state == HPPlayerReady || _state == HPPlayerStarting)
        dispatch_async(_q, ^{ [self->_node stop]; });
    if (was) [self changed];
}

- (void)startTimer
{
    if (_timer) return;
    _timer = [NSTimer timerWithTimeInterval:1.0 / 30 target:self selector:@selector(poll) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)stopTimer { [_timer invalidate]; _timer = nil; }

- (void)poll
{
    if (_pollPending || !_playing) return;
    _pollPending = YES;
    long token = _token, start = _start, firstLen = _firstLen, loopStart = _loopStart, loopLen = _loopLen;
    dispatch_async(_q, ^{
        long pos = -1;
        AVAudioTime *nt = self->_node.lastRenderTime;
        if (nt) {
            AVAudioTime *pt = [self->_node playerTimeForNodeTime:nt];
            if (pt && pt.sampleTimeValid) {
                long t = (long)pt.sampleTime;
                if (t < 0) t = 0;
                if (t < firstLen || loopLen <= 0) pos = start + (t < firstLen ? t : firstLen);
                else pos = loopStart + (t - firstLen) % loopLen;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_pollPending = NO;
            if (token == self->_token && pos >= 0) { self->_position = pos; [self changed]; }
        });
    });
}
@end
