// HPPlayer - audio output for preview. Every call into AVAudioEngine runs on a private serial queue,
// so a stuck audio system (coreaudiod not answering) can never freeze the window.
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

typedef NS_ENUM(NSInteger, HPPlayerState) { HPPlayerIdle = 0, HPPlayerStarting, HPPlayerReady, HPPlayerUnavailable };

@interface HPPlayer : NSObject
@property (readonly) HPPlayerState state;
@property (readonly) BOOL playing;
@property (readonly) long position;            // frame in the file, updated about 30 times a second
@property (copy) void (^onChange)(void);       // called on the main thread when state/playing changes
@property (copy) NSString *problem;            // why playback is unavailable

// Play `first` (which starts at file frame `startFrame`), then, if `loopBuf` is set, loop it
// (it starts at file frame `loopStart`). Replaces whatever is playing.
- (void)playFirst:(AVAudioPCMBuffer *)first startFrame:(long)startFrame
             loop:(AVAudioPCMBuffer *)loopBuf loopStart:(long)loopStart;
- (void)stop;
@end
