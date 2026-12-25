// HPViews - the waveform (whole-file overview, zoom, selection, noise print, playhead) and the spectrum.
#import <Cocoa/Cocoa.h>
#include "audio_io.h"

@protocol HPWaveDelegate <NSObject>
- (void)waveSelectionChanged;
- (void)waveSeek:(long)frame;              // click or scrub on the ruler / waveform
- (void)waveOpenFile:(NSURL *)url;         // a file was dropped on the view
@end

typedef NS_ENUM(NSInteger, HPShow) { HPShowOriginal = 0, HPShowCleaned = 1, HPShowRemoved = 2 };

@interface HPWaveView : NSView
@property (weak) id<HPWaveDelegate> delegate;
@property (nonatomic) long selA, selB;     // selection in frames; none if selB <= selA
@property (nonatomic) long noiseA, noiseB; // noise print range; none if noiseB <= noiseA
@property (nonatomic) long playhead;
@property (nonatomic) HPShow show;
@property (nonatomic, copy) NSString *message;  // centred hint when no file is open
@property (readonly) long viewStart;
@property (readonly) double framesPerPixel;
- (void)setOriginal:(const audio *)a;      // the view keeps the pointer; the caller owns the data
- (void)setProcessed:(const audio *)p;     // NULL to clear
- (void)zoomBy:(double)factor;
- (void)zoomToFit;
- (void)scrollToFrame:(long)frame;         // keep a frame (the playhead) on screen
- (long)visibleEnd;
@end

@interface HPSpectrumView : NSView
@property (nonatomic, copy) NSString *caption;
// powers per bin (n bins, 0..rate/2), already normalised to full scale; any may be nil
- (void)setBefore:(NSData *)before after:(NSData *)after noise:(NSData *)noise bins:(int)n rate:(int)rate;
@end
