// Hushprint - a noise-print noise remover for macOS. One window: waveform, noise print, controls,
// A/B preview, spectrum, export. The DSP is dp_core.c, the same code as the denoiseprint command line tool.
// Copyright (C) 2026 the Hushprint authors. AGPL-3.0 licence, see LICENSE.
#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/stat.h>
#include "audio_io.h"
#include "dp_core.h"
#import "HPViews.h"
#import "HPPlayer.h"
#import <Sparkle/Sparkle.h>

#define APPNAME @"Hushprint"
#define HP_HEAD_H 16      // control group header height
#define HP_HEAD_GAP 8     // header to box
#define HP_HEAD_TOP 12    // waveform to header

// ---------- audio held by an object, so background work keeps it alive ----------
@interface HPAudio : NSObject { @public audio a; }
+ (instancetype)copyOf:(const audio *)src;
@end
@implementation HPAudio
+ (instancetype)copyOf:(const audio *)src
{
    HPAudio *h = [HPAudio new]; size_t n = (size_t)src->frames * src->channels;
    h->a = *src; h->a.data = malloc(sizeof(float) * (n ? n : 1)); memcpy(h->a.data, src->data, sizeof(float) * n);
    return h;
}
- (void)dealloc { free(a.data); }
@end

static NSSavePanel *g_exportPanel;   // the open export panel, so the format popup can fix the extension

typedef struct { volatile long *cur; long gen; volatile double *frac; } jobctx;
static int job_progress(void *ctx, double f) { jobctx *j = ctx; *j->frac = f; return *j->cur != j->gen; }

// content types for file name extensions, for open and save panels
static NSArray<UTType *> *types(NSArray<NSString *> *exts)
{
    NSMutableArray *t = [NSMutableArray new];
    for (NSString *e in exts) { UTType *u = [UTType typeWithFilenameExtension:e]; if (u) [t addObject:u]; }
    return t;
}

static NSTextField *label(NSString *s, CGFloat size, BOOL bold)
{
    NSTextField *t = [NSTextField labelWithString:s];
    t.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    return t;
}

@interface HPController : NSObject <NSApplicationDelegate, NSWindowDelegate, HPWaveDelegate, SPUUpdaterDelegate>
@end

@implementation HPController {
    NSWindow *_win;
    HPWaveView *_wave; HPSpectrumView *_spec;
    NSButton *_openBtn, *_playBtn, *_loopBox, *_exportBtn, *_useSelBtn, *_findBtn, *_dehissBox, *_resetBtn;
    NSSegmentedControl *_listen;
    NSPopUpButton *_source, *_fft, *_overlap, *_window, *_dehissHz;
    NSSlider *_reduction, *_level, *_printLen, *_attack, *_release;
    NSTextField *_reductionVal, *_levelVal, *_printLenVal, *_attackVal, *_releaseVal, *_printInfo, *_status, *_selInfo;
    NSProgressIndicator *_progress;
    HPPlayer *_player;

    HPAudio *_orig, *_proc, *_noiseFile; NSURL *_url; NSString *_noiseFileName;
    long _noiseA, _noiseB;                 // noise print range in frames (selection mode)
    volatile long _gen; volatile double _frac; BOOL _busy, _exporting;
    long _specGen;
    NSTimer *_progTimer;
    NSMutableArray<NSString *> *_script;   // --hp-* test steps
    BOOL _scripted;
    NSURL *_pendingURL;                   // a file macOS asked us to open before the window existed
    SPUStandardUpdaterController *_updater;   // Sparkle, as in Neutron: feed URL and public key from Info.plist
    BOOL _updateTest;                     // --hp-update-check: install a found update without asking, no relaunch
    int _exitCode;
}

// ================= window =================
- (NSSlider *)slider:(double)min max:(double)max value:(double)v
{
    NSSlider *s = [NSSlider sliderWithValue:v minValue:min maxValue:max target:self action:@selector(controlsChanged:)];
    s.controlSize = NSControlSizeSmall; s.continuous = YES;
    return s;
}
- (NSPopUpButton *)popup:(NSArray *)titles tags:(NSArray *)tags select:(NSInteger)tag
{
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    p.controlSize = NSControlSizeSmall; p.font = [NSFont systemFontOfSize:11];
    for (NSUInteger i = 0; i < titles.count; i++) { [p addItemWithTitle:titles[i]]; p.lastItem.tag = [tags[i] integerValue]; }
    [p selectItemWithTag:tag]; p.target = self; p.action = @selector(controlsChanged:);
    return p;
}
// a control group: an untitled box with its header as a label above it, so the header has room
// above (from the waveform) and below (to the box) instead of sitting on the box's edge
- (NSBox *)box:(NSString *)title frame:(NSRect)r in:(NSView *)cv
{
    NSBox *b = [[NSBox alloc] initWithFrame:r];
    b.titlePosition = NSNoTitle; b.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    NSTextField *h = label(title, 12, YES);
    h.frame = NSMakeRect(r.origin.x + 4, NSMaxY(r) + HP_HEAD_GAP, r.size.width - 8, HP_HEAD_H);
    h.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [cv addSubview:h];
    return b;
}
// a labelled slider row in a box: name on the left, value on the right, slider below
- (void)row:(NSView *)v y:(CGFloat)y name:(NSString *)name slider:(NSSlider *)s value:(NSTextField *)val
{
    CGFloat w = v.frame.size.width;
    NSTextField *n = label(name, 11, NO); n.frame = NSMakeRect(8, y + 18, w - 70, 15); [v addSubview:n];
    val.frame = NSMakeRect(w - 70, y + 18, 62, 15); val.alignment = NSTextAlignmentRight; val.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    [v addSubview:val];
    s.frame = NSMakeRect(6, y, w - 12, 18); [v addSubview:s];
}
- (void)popRow:(NSView *)v y:(CGFloat)y name:(NSString *)name popup:(NSPopUpButton *)p
{
    CGFloat w = v.frame.size.width;
    NSTextField *n = label(name, 11, NO); n.frame = NSMakeRect(8, y + 3, 78, 15); [v addSubview:n];
    p.frame = NSMakeRect(84, y, w - 90, 22); [v addSubview:p];
}

- (void)buildWindow
{
    NSRect fr = NSMakeRect(0, 0, 1200, 780);
    _win = [[NSWindow alloc] initWithContentRect:fr styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    _win.title = APPNAME; _win.minSize = NSMakeSize(1060, 640); _win.delegate = self;
    _win.releasedWhenClosed = NO;
    if (@available(macOS 10.14, *)) _win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [_win center];
    NSView *cv = _win.contentView; CGFloat W = fr.size.width, H = fr.size.height;

    // ---- top bar ----
    CGFloat ty = H - 38;
    _openBtn = [NSButton buttonWithTitle:@"Open…" target:self action:@selector(openDocument:)];
    _openBtn.frame = NSMakeRect(10, ty, 90, 28);
    _playBtn = [NSButton buttonWithTitle:@"Play" target:self action:@selector(togglePlay:)];
    _playBtn.frame = NSMakeRect(110, ty, 80, 28); _playBtn.toolTip = @"Play or stop (space)";
    _loopBox = [NSButton checkboxWithTitle:@"Loop selection" target:self action:@selector(loopChanged:)];
    _loopBox.frame = NSMakeRect(198, ty + 4, 120, 20);
    NSTextField *ll = label(@"Listen:", 12, NO); ll.frame = NSMakeRect(326, ty + 6, 48, 16);
    _listen = [NSSegmentedControl segmentedControlWithLabels:@[@"Original", @"Cleaned", @"Noise only"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(listenChanged:)];
    _listen.frame = NSMakeRect(374, ty + 2, 260, 24); _listen.selectedSegment = 1;
    _listen.toolTip = @"A/B: hear the original, the cleaned result, or only what is being removed";
    NSButton *zo = [NSButton buttonWithTitle:@"−" target:self action:@selector(zoomOut:)], *zi = [NSButton buttonWithTitle:@"+" target:self action:@selector(zoomIn:)],
             *zf = [NSButton buttonWithTitle:@"Fit" target:self action:@selector(zoomFit:)];
    NSTextField *zl = label(@"Zoom:", 12, NO); zl.frame = NSMakeRect(650, ty + 6, 42, 16);
    zo.frame = NSMakeRect(692, ty, 36, 28); zi.frame = NSMakeRect(726, ty, 36, 28); zf.frame = NSMakeRect(760, ty, 50, 28);
    _exportBtn = [NSButton buttonWithTitle:@"Export…" target:self action:@selector(exportDocument:)];
    _exportBtn.frame = NSMakeRect(W - 110, ty, 100, 28); _exportBtn.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    _exportBtn.keyEquivalent = @"";
    for (NSView *v in @[_openBtn, _playBtn, _loopBox, ll, _listen, zl, zo, zi, zf]) { v.autoresizingMask = NSViewMaxXMargin | NSViewMinYMargin; [cv addSubview:v]; }
    [cv addSubview:_exportBtn];

    // ---- bottom: status bar ----
    _progress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(10, 6, 160, 14)];
    _progress.style = NSProgressIndicatorStyleBar; _progress.indeterminate = NO; _progress.minValue = 0; _progress.maxValue = 1;
    _progress.controlSize = NSControlSizeSmall; _progress.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    _status = label(@"", 11, NO); _status.frame = NSMakeRect(180, 5, 620, 16); _status.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _selInfo = label(@"", 11, NO); _selInfo.frame = NSMakeRect(W - 330, 5, 320, 16); _selInfo.alignment = NSTextAlignmentRight;
    _selInfo.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin; _selInfo.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    [cv addSubview:_progress]; [cv addSubview:_status]; [cv addSubview:_selInfo];

    // ---- bottom panel: spectrum + four control groups ----
    // ph is the boxes' height; their headers sit above them, so the panel ends at top
    CGFloat py = 28, ph = 222, bw = 196, gap = 6, bx = W - 4 * bw - 3 * gap - 10;
    CGFloat top = py + ph + HP_HEAD_GAP + HP_HEAD_H;
    _spec = [[HPSpectrumView alloc] initWithFrame:NSMakeRect(10, py + 4, bx - 20, top - py - 4)];
    _spec.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin; _spec.caption = @"Spectrum";
    [cv addSubview:_spec];

    NSBox *b1 = [self box:@"Noise print" frame:NSMakeRect(bx, py, bw, ph) in:cv];
    NSView *v1 = b1.contentView; CGFloat cw = v1.frame.size.width, chh = v1.frame.size.height;
    _source = [self popup:@[@"Automatic (quietest parts)", @"From the noise print range", @"Separate noise recording…"] tags:@[@(DP_NOISE_AUTO), @(DP_NOISE_RANGE), @(DP_NOISE_FILE)] select:DP_NOISE_AUTO];
    _source.action = @selector(sourceChanged:);
    _source.frame = NSMakeRect(4, chh - 28, cw - 8, 22); [v1 addSubview:_source];
    _useSelBtn = [NSButton buttonWithTitle:@"Use selection" target:self action:@selector(useSelection:)];
    _useSelBtn.controlSize = NSControlSizeSmall; _useSelBtn.font = [NSFont systemFontOfSize:11];
    _useSelBtn.frame = NSMakeRect(4, chh - 58, (cw - 12) / 2, 24); _useSelBtn.toolTip = @"Take the noise print from the selected stretch (noise only, no wanted sound)";
    _findBtn = [NSButton buttonWithTitle:@"Find noise" target:self action:@selector(findNoise:)];
    _findBtn.controlSize = NSControlSizeSmall; _findBtn.font = [NSFont systemFontOfSize:11];
    _findBtn.frame = NSMakeRect(8 + (cw - 12) / 2, chh - 58, (cw - 12) / 2, 24); _findBtn.toolTip = @"Find the quietest stretch of the chosen length and use it as the noise print";
    [v1 addSubview:_useSelBtn]; [v1 addSubview:_findBtn];
    _printLen = [self slider:0.5 max:10 value:2.5]; _printLen.action = @selector(printLenChanged:); _printLenVal = label(@"", 11, NO);
    [self row:v1 y:chh - 104 name:@"Find length" slider:_printLen value:_printLenVal];
    _printInfo = label(@"", 11, NO); _printInfo.frame = NSMakeRect(8, 8, cw - 16, 64);
    _printInfo.textColor = [NSColor secondaryLabelColor]; _printInfo.maximumNumberOfLines = 4; _printInfo.lineBreakMode = NSLineBreakByWordWrapping;
    [_printInfo.cell setWraps:YES];
    [v1 addSubview:_printInfo];

    NSBox *b2 = [self box:@"Reduction" frame:NSMakeRect(bx + (bw + gap), py, bw, ph) in:cv];
    NSView *v2 = b2.contentView;
    _reduction = [self slider:0 max:40 value:12]; _reductionVal = label(@"", 11, NO);
    _reduction.toolTip = @"How far the noise is pushed down";
    [self row:v2 y:chh - 46 name:@"Noise Reduction" slider:_reduction value:_reductionVal];
    _level = [self slider:0 max:100 value:50]; _levelVal = label(@"", 11, NO);
    _level.toolTip = @"How much counts as noise: higher removes more, and starts eating quiet wanted sound";
    [self row:v2 y:chh - 96 name:@"Noise Level" slider:_level value:_levelVal];
    _dehissBox = [NSButton checkboxWithTitle:@"De-hiss above" target:self action:@selector(controlsChanged:)];
    _dehissBox.controlSize = NSControlSizeSmall; _dehissBox.font = [NSFont systemFontOfSize:11];
    _dehissBox.frame = NSMakeRect(6, chh - 132, 104, 20);
    _dehissBox.toolTip = @"Hiss mode: leave everything below the chosen frequency untouched";
    _dehissHz = [self popup:@[@"2 kHz", @"3 kHz", @"4 kHz", @"6 kHz", @"8 kHz", @"10 kHz"] tags:@[@2000, @3000, @4000, @6000, @8000, @10000] select:4000];
    _dehissHz.frame = NSMakeRect(cw - 84, chh - 134, 80, 22);
    [v2 addSubview:_dehissBox]; [v2 addSubview:_dehissHz];

    NSBox *b3 = [self box:@"Analysis" frame:NSMakeRect(bx + 2 * (bw + gap), py, bw, ph) in:cv];
    NSView *v3 = b3.contentView;
    _fft = [self popup:@[@"1024", @"2048", @"4096", @"8192"] tags:@[@1024, @2048, @4096, @8192] select:2048];
    _overlap = [self popup:@[@"50 %", @"66 %", @"75 %", @"87.5 %"] tags:@[@2, @3, @4, @8] select:4];
    _window = [self popup:@[@"Hann", @"Hamming", @"Blackman"] tags:@[@(DP_WIN_HANN), @(DP_WIN_HAMMING), @(DP_WIN_BLACKMAN)] select:DP_WIN_HANN];
    [self popRow:v3 y:chh - 30 name:@"FFT size" popup:_fft];
    [self popRow:v3 y:chh - 60 name:@"Overlap" popup:_overlap];
    [self popRow:v3 y:chh - 90 name:@"Window" popup:_window];
    NSTextField *hint = label(@"Larger FFT: finer frequency detail, more smearing in time.", 10, NO);
    hint.textColor = [NSColor secondaryLabelColor]; hint.frame = NSMakeRect(8, 8, cw - 16, 44); [hint.cell setWraps:YES]; hint.maximumNumberOfLines = 3;
    [v3 addSubview:hint];

    NSBox *b4 = [self box:@"Smoothing" frame:NSMakeRect(bx + 3 * (bw + gap), py, bw, ph) in:cv];
    NSView *v4 = b4.contentView;
    _attack = [self slider:0 max:200 value:40]; _attackVal = label(@"", 11, NO);
    _attack.toolTip = @"Smooth attack: how early the gain opens before a sound starts";
    [self row:v4 y:chh - 46 name:@"Smooth attack" slider:_attack value:_attackVal];
    _release = [self slider:0 max:500 value:45]; _releaseVal = label(@"", 11, NO);
    _release.toolTip = @"Smooth release: how slowly the gain closes after a sound";
    [self row:v4 y:chh - 96 name:@"Smooth release" slider:_release value:_releaseVal];
    _resetBtn = [NSButton buttonWithTitle:@"Reset all settings" target:self action:@selector(resetSettings:)];
    _resetBtn.controlSize = NSControlSizeSmall; _resetBtn.font = [NSFont systemFontOfSize:11];
    _resetBtn.frame = NSMakeRect(4, 8, cw - 8, 24);
    [v4 addSubview:_resetBtn];
    for (NSBox *b in @[b1, b2, b3, b4]) [cv addSubview:b];

    // ---- waveform ----
    _wave = [[HPWaveView alloc] initWithFrame:NSMakeRect(10, top + HP_HEAD_TOP, W - 20, ty - (top + HP_HEAD_TOP) - 8)];
    _wave.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; _wave.delegate = self; _wave.show = HPShowCleaned;
    [cv addSubview:_wave];

    // after the views exist, so a restored window size lays them out (before, they kept the default size's places)
    [_win setFrameAutosaveName:@"main"];
    [self updateLabels]; [self updateEnabled]; [self updateSelInfo];
    [_win makeKeyAndOrderFront:nil];
    [_win makeFirstResponder:_wave];
}

- (void)buildMenu
{
    NSMenu *bar = [NSMenu new], *app = [NSMenu new], *file = [[NSMenu alloc] initWithTitle:@"File"], *view = [[NSMenu alloc] initWithTitle:@"View"],
           *play = [[NSMenu alloc] initWithTitle:@"Playback"], *win = [[NSMenu alloc] initWithTitle:@"Window"];
    NSMenuItem *it;
    [app addItemWithTitle:@"About " APPNAME action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    it = [app addItemWithTitle:@"Check for Updates…" action:@selector(checkForUpdates:) keyEquivalent:@""]; it.target = _updater;
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:@"Hide " APPNAME action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit " APPNAME action:@selector(terminate:) keyEquivalent:@"q"];
    [file addItemWithTitle:@"Open…" action:@selector(openDocument:) keyEquivalent:@"o"];
    [file addItemWithTitle:@"Export…" action:@selector(exportDocument:) keyEquivalent:@"e"];
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    [view addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"+"];
    [view addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@"-"];
    [view addItemWithTitle:@"Zoom to Fit" action:@selector(zoomFit:) keyEquivalent:@"0"];
    it = [play addItemWithTitle:@"Play / Stop" action:@selector(togglePlay:) keyEquivalent:@" "]; it.keyEquivalentModifierMask = 0;
    [play addItemWithTitle:@"Listen to Original" action:@selector(listenOriginal:) keyEquivalent:@"1"];
    [play addItemWithTitle:@"Listen to Cleaned" action:@selector(listenCleaned:) keyEquivalent:@"2"];
    [play addItemWithTitle:@"Listen to Noise Only" action:@selector(listenRemoved:) keyEquivalent:@"3"];
    [win addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    for (NSMenu *m in @[app, file, view, play, win]) { NSMenuItem *top = [NSMenuItem new]; top.submenu = m; [bar addItem:top]; }
    NSApp.mainMenu = bar; NSApp.windowsMenu = win;
}

// ================= labels and state =================
- (double)secondsOf:(long)f { return _orig ? (double)f / _orig->a.rate : 0; }
static double ms_round(double s) { return round(s * 1000.0) / 1000.0; }

- (void)updateLabels
{
    _reduction.doubleValue = round(_reduction.doubleValue); _level.doubleValue = round(_level.doubleValue);
    _attack.doubleValue = round(_attack.doubleValue); _release.doubleValue = round(_release.doubleValue);
    _printLen.doubleValue = round(_printLen.doubleValue * 10) / 10;
    _reductionVal.stringValue = [NSString stringWithFormat:@"%.0f dB", dp_knob_to_db(_reduction.doubleValue)];
    _levelVal.stringValue = [NSString stringWithFormat:@"%.0f", _level.doubleValue];
    _attackVal.stringValue = [NSString stringWithFormat:@"%.0f ms", _attack.doubleValue];
    _releaseVal.stringValue = [NSString stringWithFormat:@"%.0f ms", _release.doubleValue];
    _printLenVal.stringValue = [NSString stringWithFormat:@"%.1f s", _printLen.doubleValue];
    NSInteger src = _source.selectedTag;
    if (!_orig) _printInfo.stringValue = @"Select a stretch with only noise, then Use selection. Or press Find noise.";
    else if (src == DP_NOISE_AUTO) _printInfo.stringValue = @"Estimated from the quietest tenth of the file. For best results, select noise only and press Use selection.";
    else if (src == DP_NOISE_RANGE && _noiseB > _noiseA)
        _printInfo.stringValue = [NSString stringWithFormat:@"Noise print: %.3f – %.3f s (%.2f s), marked in orange.", [self secondsOf:_noiseA], [self secondsOf:_noiseB], [self secondsOf:_noiseB - _noiseA]];
    else if (src == DP_NOISE_FILE && _noiseFile) _printInfo.stringValue = [NSString stringWithFormat:@"From %@ (%.2f s).", _noiseFileName, (double)_noiseFile->a.frames / _noiseFile->a.rate];
    else _printInfo.stringValue = @"No noise print yet.";
    _dehissHz.enabled = _dehissBox.state == NSControlStateValueOn;
}

- (void)updateEnabled
{
    BOOL has = _orig != nil;
    for (NSControl *c in @[_playBtn, _exportBtn, _useSelBtn, _findBtn, _listen, _loopBox]) c.enabled = has && !(c == _exportBtn && _exporting);
    _useSelBtn.enabled = has && _wave.selB > _wave.selA;
    NSString *t = _player.playing ? @"Stop" : @"Play";
    if (![_playBtn.title isEqualToString:t]) _playBtn.title = t;
}

- (void)updateSelInfo
{
    if (!_orig) { _selInfo.stringValue = @""; return; }
    if (_wave.selB > _wave.selA)
        _selInfo.stringValue = [NSString stringWithFormat:@"Selection %.3f – %.3f s (%.3f s)", [self secondsOf:_wave.selA], [self secondsOf:_wave.selB], [self secondsOf:_wave.selB - _wave.selA]];
    else _selInfo.stringValue = [NSString stringWithFormat:@"Position %.3f s", [self secondsOf:_wave.playhead]];
}

- (void)setStatus:(NSString *)s { _status.stringValue = s ?: @""; }

- (NSString *)fileSummary
{
    if (!_orig) return @"";
    audio *a = &_orig->a; double d = (double)a->frames / a->rate;
    return [NSString stringWithFormat:@"%@ · %.1f kHz · %@ · %d:%04.1f", _url.lastPathComponent, a->rate / 1000.0,
            a->channels == 1 ? @"mono" : a->channels == 2 ? @"stereo" : [NSString stringWithFormat:@"%d channels", a->channels], (int)(d / 60), fmod(d, 60)];
}

// ================= parameters: the one place controls turn into DSP settings =================
- (dp_params)params
{
    dp_params P; dp_defaults(&P);
    P.reduction_db = dp_knob_to_db(_reduction.doubleValue);
    P.sensitivity = _level.doubleValue;
    P.nfft = (int)_fft.selectedTag; P.ovl = (int)_overlap.selectedTag; P.window = (int)_window.selectedTag;
    P.attack_ms = _attack.doubleValue; P.release_ms = _release.doubleValue;
    P.dehiss_hz = _dehissBox.state == NSControlStateValueOn ? (double)_dehissHz.selectedTag : 0;
    P.noise_mode = (int)_source.selectedTag;
    if (P.noise_mode == DP_NOISE_RANGE && _orig) { P.noise_t0 = ms_round([self secondsOf:_noiseA]); P.noise_t1 = ms_round([self secondsOf:_noiseB]); }
    return P;
}

// ================= open =================
- (void)openDocument:(id)sender
{
    NSOpenPanel *op = [NSOpenPanel openPanel];
    op.allowedContentTypes = types(@[@"wav", @"wave", @"mp3", @"m4a", @"aac", @"aif", @"aiff", @"aifc", @"flac", @"caf", @"mp4"]);
    op.message = @"Choose an audio file to clean. The file itself is never changed.";
    [op beginSheetModalForWindow:_win completionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) [self openURL:op.URL then:nil]; }];
}
// Finder "Open With", a file dropped on the Dock icon, or a double-click that launches the app.
// This can arrive before the window exists; then the file waits until launch has finished.
// With --hp-open on the command line, its paths are handled by the test steps, not here.
- (BOOL)application:(NSApplication *)app openFile:(NSString *)path
{
    for (NSString *a in [NSProcessInfo processInfo].arguments) if ([a isEqualToString:@"--hp-open"]) return YES;
    NSURL *u = [NSURL fileURLWithPath:path];
    if (!_win) { _pendingURL = u; return YES; }
    [self openURL:u then:nil];
    return YES;
}
- (void)waveOpenFile:(NSURL *)url { [self openURL:url then:nil]; }

- (void)openURL:(NSURL *)url then:(void (^)(BOOL ok))done
{
    [_player stop];
    [self setStatus:[NSString stringWithFormat:@"Opening %@…", url.lastPathComponent]];
    _progress.indeterminate = YES; [_progress startAnimation:nil];
    _wave.message = @"Opening…";
    NSString *path = url.path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        audio a; memset(&a, 0, sizeof a);
        int rc = audio_read(path.fileSystemRepresentation, &a);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_progress stopAnimation:nil]; self->_progress.indeterminate = NO; self->_progress.doubleValue = 0;
            if (rc || a.frames <= 0 || a.channels <= 0) {
                free(a.data);
                self->_wave.message = nil;
                [self setStatus:[NSString stringWithFormat:@"Could not read %@. Use wav, mp3, m4a, aiff or flac.", url.lastPathComponent]];
                if (done) done(NO);
                return;
            }
            HPAudio *h = [HPAudio new]; h->a = a;
            self->_gen++;
            [self->_wave setProcessed:NULL]; [self->_wave setOriginal:NULL];
            self->_orig = h; self->_proc = nil; self->_url = url; self->_noiseA = 0; self->_noiseB = -1;
            if (self->_source.selectedTag == DP_NOISE_RANGE) [self->_source selectItemWithTag:DP_NOISE_AUTO];
            [self->_wave setOriginal:&h->a];
            self->_wave.message = nil;
            self->_win.title = [NSString stringWithFormat:@"%@ — %@", APPNAME, url.lastPathComponent];
            [[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:url];
            [self setStatus:[self fileSummary]];
            [self updateLabels]; [self updateEnabled]; [self updateSelInfo];
            [self processNow];
            if (done) done(YES);
        });
    });
}

// ================= processing (preview) =================
- (void)controlsChanged:(id)sender
{
    [self updateLabels];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(processNow) object:nil];
    [self performSelector:@selector(processNow) withObject:nil afterDelay:0.35];
}

- (void)processNow
{
    if (!_orig) return;
    dp_params P = [self params];
    if (P.noise_mode == DP_NOISE_RANGE && (long)((P.noise_t1 - P.noise_t0) * _orig->a.rate) < P.nfft) {
        [self setStatus:@"The noise print is shorter than one FFT frame. Select a longer stretch of noise."]; return;
    }
    if (P.noise_mode == DP_NOISE_FILE && !_noiseFile) { [self setStatus:@"Choose a noise recording first."]; return; }
    long gen = ++_gen;
    HPAudio *work = [HPAudio copyOf:&_orig->a], *noise = _noiseFile;
    _busy = YES; _frac = 0; [self startProgress];
    [self setStatus:@"Cleaning…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        jobctx j = { &self->_gen, gen, &self->_frac }; const char *msg = NULL;
        int rc = dp_process(&work->a, &P, noise ? &noise->a : NULL, job_progress, &j, &msg);
        NSString *m = msg ? @(msg) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_gen) return;          // superseded by newer settings or another file
            self->_busy = NO; [self stopProgress];
            if (rc) { [self setStatus:m ?: @"Processing failed."]; return; }
            self->_proc = work;
            [self->_wave setProcessed:&work->a];
            [self setStatus:[self fileSummary]];
            [self updateSpectrum];
            if (self->_player.playing && self->_listen.selectedSegment != 0) [self restartPlayback];
            [self stepDone:@"process"];
        });
    });
}

- (void)startProgress
{
    if (_progTimer) return;
    _progTimer = [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *t) { self->_progress.doubleValue = self->_frac; }];
}
- (void)stopProgress { [_progTimer invalidate]; _progTimer = nil; _progress.doubleValue = _busy || _exporting ? _frac : 0; }

// spectrum of the selection (or the visible part), before and after, plus the noise print
- (void)updateSpectrum
{
    if (!_orig) return;
    long f0, f1;
    if (_wave.selB > _wave.selA) { f0 = _wave.selA; f1 = _wave.selB; _spec.caption = @"Spectrum of the selection"; }
    else { f0 = _wave.viewStart; f1 = [_wave visibleEnd]; _spec.caption = @"Spectrum of the visible part"; }
    long maxLen = (long)_orig->a.rate * 30; if (f1 - f0 > maxLen) f1 = f0 + maxLen;
    HPAudio *o = _orig, *p = _proc, *nf = _noiseFile; dp_params P = [self params]; long g = ++_specGen;
    if (P.noise_mode == DP_NOISE_RANGE && (long)((P.noise_t1 - P.noise_t0) * o->a.rate) < P.nfft) P.noise_mode = DP_NOISE_AUTO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int N = P.nfft, B = N / 2 + 1; double norm = pow(N * dp_window_gain(P.window) / 2, 2);
        NSMutableData *bd = [NSMutableData dataWithLength:B * sizeof(double)], *ad = p ? [NSMutableData dataWithLength:B * sizeof(double)] : nil,
                      *nd = [NSMutableData dataWithLength:B * sizeof(double)];
        dp_avg_spectrum(&o->a, f0, f1, N, P.window, bd.mutableBytes);
        if (p) dp_avg_spectrum(&p->a, f0, f1, N, P.window, ad.mutableBytes);
        dp_noise_print(&o->a, 0, &P, nf ? &nf->a : NULL, nd.mutableBytes);
        for (NSMutableData *d in @[bd, nd]) { double *v = d.mutableBytes; for (int i = 0; i < B; i++) v[i] /= norm; }
        if (ad) { double *v = ad.mutableBytes; for (int i = 0; i < B; i++) v[i] /= norm; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g == self->_specGen) [self->_spec setBefore:bd after:ad noise:nd bins:B rate:o->a.rate];
        });
    });
}

// ================= noise print =================
- (void)sourceChanged:(id)sender
{
    if (_source.selectedTag == DP_NOISE_FILE) {
        NSOpenPanel *op = [NSOpenPanel openPanel];
        op.allowedContentTypes = types(@[@"wav", @"wave", @"mp3", @"m4a", @"aac", @"aif", @"aiff", @"flac", @"caf"]);
        op.message = @"Choose a recording that contains only the noise (room tone, hiss, hum).";
        [op beginSheetModalForWindow:_win completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) { [self->_source selectItemWithTag:self->_noiseB > self->_noiseA ? DP_NOISE_RANGE : DP_NOISE_AUTO]; [self updateLabels]; return; }
            audio a; memset(&a, 0, sizeof a);
            if (audio_read(op.URL.path.fileSystemRepresentation, &a) || a.frames <= 0) {
                free(a.data); [self setStatus:@"Could not read that noise recording."];
                [self->_source selectItemWithTag:DP_NOISE_AUTO]; [self updateLabels]; return;
            }
            HPAudio *h = [HPAudio new]; h->a = a; self->_noiseFile = h; self->_noiseFileName = op.URL.lastPathComponent;
            [self->_wave setNoiseA:0]; [self->_wave setNoiseB:-1];
            [self controlsChanged:nil];
        }];
        return;
    }
    if (_source.selectedTag == DP_NOISE_RANGE && !(_noiseB > _noiseA)) {
        if (_wave.selB > _wave.selA) { [self useSelection:nil]; return; }
        [self findNoise:nil]; return;
    }
    _wave.noiseA = 0; _wave.noiseB = _source.selectedTag == DP_NOISE_RANGE ? _noiseB : -1;
    if (_source.selectedTag == DP_NOISE_RANGE) _wave.noiseA = _noiseA;
    [self controlsChanged:nil];
}

- (void)setNoiseFrom:(long)a to:(long)b
{
    int r = _orig->a.rate;   // snap to whole milliseconds, so the range reads the same as typed seconds
    _noiseA = (long)llround(ms_round((double)a / r) * r); _noiseB = (long)llround(ms_round((double)b / r) * r);
    _wave.noiseA = _noiseA; _wave.noiseB = _noiseB;
    [_source selectItemWithTag:DP_NOISE_RANGE];
    [self controlsChanged:nil];
}

- (void)useSelection:(id)sender
{
    if (!_orig || !(_wave.selB > _wave.selA)) { [self setStatus:@"Select a stretch of noise on the waveform first."]; return; }
    if (_wave.selB - _wave.selA < (long)_fft.selectedTag) { [self setStatus:@"The selection is too short for a noise print (it must be longer than one FFT frame)."]; return; }
    [self setNoiseFrom:_wave.selA to:_wave.selB];
}

- (void)findNoise:(id)sender
{
    if (!_orig) return;
    long len = (long)(_printLen.doubleValue * _orig->a.rate);
    if (len > _orig->a.frames) len = _orig->a.frames;
    long s = dp_find_quiet(&_orig->a, len);
    [self setNoiseFrom:s to:s + len];
    _wave.selA = _noiseA; _wave.selB = _noiseB;
    [_wave scrollToFrame:_noiseA];
    [self updateSelInfo]; [self updateEnabled];
}

- (void)printLenChanged:(id)sender { [self updateLabels]; }

- (void)resetSettings:(id)sender
{
    _reduction.doubleValue = 12; _level.doubleValue = 50; _attack.doubleValue = 40; _release.doubleValue = 45; _printLen.doubleValue = 2.5;
    [_fft selectItemWithTag:2048]; [_overlap selectItemWithTag:4]; [_window selectItemWithTag:DP_WIN_HANN];
    _dehissBox.state = NSControlStateValueOff; [_dehissHz selectItemWithTag:4000];
    [self controlsChanged:nil];
}

// ================= waveform callbacks =================
- (void)waveSelectionChanged
{
    [self updateSelInfo]; [self updateEnabled];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(updateSpectrum) object:nil];
    [self performSelector:@selector(updateSpectrum) withObject:nil afterDelay:0.15];
}
- (void)waveSeek:(long)frame
{
    _wave.playhead = frame; [self updateSelInfo];
    if (_player.playing) [self restartPlaybackFrom:frame];
}

- (void)zoomIn:(id)s { [_wave zoomBy:2]; [self waveSelectionChanged]; }
- (void)zoomOut:(id)s { [_wave zoomBy:0.5]; [self waveSelectionChanged]; }
- (void)zoomFit:(id)s { [_wave zoomToFit]; [self waveSelectionChanged]; }

// ================= playback =================
- (HPAudio *)listenSource
{
    if (_listen.selectedSegment == 0 || !_proc) return _orig;
    return _proc;
}

// a deinterleaved float buffer of frames [a, b) of the chosen listen source
- (AVAudioPCMBuffer *)bufferFrom:(long)a to:(long)b
{
    HPAudio *src = [self listenSource]; const audio *x = &src->a, *o = &_orig->a;
    BOOL removed = _listen.selectedSegment == 2 && _proc;
    if (b > x->frames) b = x->frames;
    if (a < 0) a = 0;
    if (b - a < 1) return nil;
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:x->rate channels:(AVAudioChannelCount)x->channels];
    AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:(AVAudioFrameCount)(b - a)];
    buf.frameLength = (AVAudioFrameCount)(b - a);
    for (int c = 0; c < x->channels; c++) {
        float *d = buf.floatChannelData[c];
        for (long k = a; k < b; k++) d[k - a] = removed ? o->data[k * o->channels + c] - x->data[k * x->channels + c] : x->data[k * x->channels + c];
    }
    return buf;
}

- (void)togglePlay:(id)sender
{
    if (!_orig) return;
    if (_player.playing) { [_player stop]; [self updateEnabled]; return; }
    [self restartPlayback];
}

- (void)restartPlayback { [self restartPlaybackFrom:-1]; }
- (void)restartPlaybackFrom:(long)from
{
    if (!_orig) return;
    long total = _orig->a.frames, pos = from >= 0 ? from : _player.playing ? _player.position : _wave.playhead;
    BOOL sel = _wave.selB > _wave.selA, loop = _loopBox.state == NSControlStateValueOn;
    long la = sel ? _wave.selA : 0, lb = sel ? _wave.selB : total;
    AVAudioPCMBuffer *first, *loopBuf = nil;
    if (loop) {
        if (pos < la || pos >= lb) pos = la;
        first = [self bufferFrom:pos to:lb]; loopBuf = [self bufferFrom:la to:lb];
    } else {
        if (sel && !_player.playing && (pos < la || pos >= lb)) pos = la;   // play the selection from its start
        if (pos >= total - 1) pos = 0;
        first = [self bufferFrom:pos to:sel && pos < lb ? lb : total];
    }
    if (!first) return;
    if (_player.state == HPPlayerUnavailable) { [self setStatus:_player.problem]; return; }
    [_player playFirst:first startFrame:pos loop:loopBuf loopStart:la];
}

- (void)playerChanged
{
    if (_player.state == HPPlayerUnavailable) [self setStatus:_player.problem];
    else if (_player.state == HPPlayerStarting) [self setStatus:@"Starting audio output…"];
    else if ([_status.stringValue isEqualToString:@"Starting audio output…"]) [self setStatus:[self fileSummary]];
    if (_player.playing) { _wave.playhead = _player.position; [_wave scrollToFrame:_player.position]; [self updateSelInfo]; }
    [self updateEnabled];
}

- (void)loopChanged:(id)s { if (_player.playing) [self restartPlayback]; }
- (void)listenChanged:(id)s
{
    _wave.show = (HPShow)_listen.selectedSegment;
    if (_listen.selectedSegment != 0 && !_proc) [self setStatus:@"Still cleaning; you hear the original until it is done."];
    if (_player.playing) [self restartPlayback];
}
- (void)listenOriginal:(id)s { _listen.selectedSegment = 0; [self listenChanged:s]; }
- (void)listenCleaned:(id)s { _listen.selectedSegment = 1; [self listenChanged:s]; }
- (void)listenRemoved:(id)s { _listen.selectedSegment = 2; [self listenChanged:s]; }

// ================= export =================
- (void)exportDocument:(id)sender
{
    if (!_orig || _exporting) return;
    NSSavePanel *sp = [NSSavePanel savePanel];
    NSView *acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 440, 60)];
    NSTextField *fl = label(@"Format:", 12, NO); fl.frame = NSMakeRect(10, 33, 60, 18);
    NSPopUpButton *fmt = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(70, 28, 250, 26) pullsDown:NO];
    [fmt addItemsWithTitles:@[@"WAV, 24-bit", @"WAV, 16-bit", @"WAV, 32-bit float", @"M4A (AAC, 256 kbit/s)"]];
    NSButton *inv = [NSButton checkboxWithTitle:@"Only the removed noise (to check what is taken out)" target:nil action:nil];
    inv.frame = NSMakeRect(68, 4, 370, 20);
    [acc addSubview:fl]; [acc addSubview:fmt]; [acc addSubview:inv];
    sp.accessoryView = acc;
    sp.allowedContentTypes = types(@[@"wav"]); sp.allowsOtherFileTypes = NO;
    fmt.target = self; fmt.action = @selector(exportFormatChanged:);
    g_exportPanel = sp;
    NSString *base = _url.lastPathComponent.stringByDeletingPathExtension;
    sp.nameFieldStringValue = [base stringByAppendingString:@" cleaned.wav"];
    sp.directoryURL = _url.URLByDeletingLastPathComponent;
    [sp beginSheetModalForWindow:_win completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSInteger f = fmt.indexOfSelectedItem;
        [self exportToURL:sp.URL format:f == 3 ? @"m4a" : f == 1 ? @"wav16" : f == 2 ? @"wav32f" : @"wav24" inverse:inv.state == NSControlStateValueOn];
    }];
}

- (void)exportFormatChanged:(NSPopUpButton *)p
{
    NSString *ext = p.indexOfSelectedItem == 3 ? @"m4a" : @"wav";
    g_exportPanel.allowedContentTypes = types(@[ext]);
    g_exportPanel.nameFieldStringValue = [g_exportPanel.nameFieldStringValue.stringByDeletingPathExtension stringByAppendingPathExtension:ext];
}

static BOOL same_file(NSURL *a, NSURL *b)
{
    struct stat sa, sb;
    if ([a.URLByResolvingSymlinksInPath.path isEqualToString:b.URLByResolvingSymlinksInPath.path]) return YES;
    if (stat(a.path.fileSystemRepresentation, &sa) == 0 && stat(b.path.fileSystemRepresentation, &sb) == 0) return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
    return NO;
}

- (void)exportToURL:(NSURL *)url format:(NSString *)format inverse:(BOOL)inverse
{
    if (same_file(url, _url)) {
        [self setStatus:@"Not exported: that is the original file, and Hushprint never overwrites it. Choose another name."];
        [self stepFailed:@"export would overwrite the source"]; return;
    }
    dp_params P = [self params]; P.inverse = inverse ? 1 : 0;
    if (P.noise_mode == DP_NOISE_RANGE && (long)((P.noise_t1 - P.noise_t0) * _orig->a.rate) < P.nfft) { [self setStatus:@"The noise print is too short."]; [self stepFailed:@"noise print too short"]; return; }
    HPAudio *work = [HPAudio copyOf:&_orig->a], *noise = _noiseFile;
    _exporting = YES; [self updateEnabled];
    static volatile long never = 0;   // exports are not cancelled by new preview settings
    _frac = 0; [self startProgress];
    [self setStatus:[NSString stringWithFormat:@"Exporting %@…", url.lastPathComponent]];
    NSString *path = url.path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        jobctx j = { &never, 0, &self->_frac }; const char *msg = NULL; int rc;
        rc = dp_process(&work->a, &P, noise ? &noise->a : NULL, job_progress, &j, &msg);
        NSString *err = rc ? (msg ? @(msg) : @"processing failed") : nil;
        if (!rc) {
            NSString *tmp = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.hushprint-tmp", path.lastPathComponent]];
            int wr = [format isEqualToString:@"m4a"] ? audio_write_m4a(tmp.fileSystemRepresentation, &work->a, 256)
                   : audio_write_wav(tmp.fileSystemRepresentation, &work->a, [format isEqualToString:@"wav16"] ? 16 : [format isEqualToString:@"wav32f"] ? 32 : 24);
            if (wr) { unlink(tmp.fileSystemRepresentation); err = @"could not write the file (is the folder writable?)"; }
            else if (rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation)) { unlink(tmp.fileSystemRepresentation); err = @"could not move the file into place"; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_exporting = NO; [self stopProgress]; [self updateEnabled];
            if (err) { [self setStatus:[NSString stringWithFormat:@"Export failed: %@.", err]]; [self stepFailed:err]; return; }
            [self setStatus:[NSString stringWithFormat:@"Exported %@.", url.lastPathComponent]];
            fprintf(stderr, "hushprint: exported %s\n", path.fileSystemRepresentation);
            [self stepDone:@"export"];
        });
    });
}

// ================= updates (Sparkle) =================
// Only the test step changes Sparkle's behaviour; a normal run uses Sparkle's standard dialogs.
- (void)updater:(SPUUpdater *)u didFindValidUpdate:(SUAppcastItem *)item
{
    fprintf(stderr, "hushprint: update found %s (build %s)\n", item.displayVersionString.UTF8String, item.versionString.UTF8String);
}
- (void)updaterDidNotFindUpdate:(SPUUpdater *)u error:(NSError *)e
{
    fprintf(stderr, "hushprint: no update (%s)\n", e.localizedDescription.UTF8String);
    if (_updateTest) { [self endUpdateTest]; [self stepDone:@"update"]; }
}
- (void)updater:(SPUUpdater *)u didAbortWithError:(NSError *)e
{
    fprintf(stderr, "hushprint: update aborted: %s\n", e.localizedDescription.UTF8String);
    if (_updateTest) { [self endUpdateTest]; [self stepFailed:@"update"]; }
}
- (void)updater:(SPUUpdater *)u didDownloadUpdate:(SUAppcastItem *)item { fprintf(stderr, "hushprint: update downloaded\n"); }
- (void)updater:(SPUUpdater *)u didExtractUpdate:(SUAppcastItem *)item { fprintf(stderr, "hushprint: update extracted and its signature checked\n"); }
- (BOOL)updater:(SPUUpdater *)u willInstallUpdateOnQuit:(SUAppcastItem *)item immediateInstallationBlock:(void (^)(void))install
{
    if (!_updateTest) return NO;
    fprintf(stderr, "hushprint: installing update %s\n", item.displayVersionString.UTF8String);
    [self endUpdateTest];
    install();
    // without a relaunch Sparkle leaves quitting to us; its installer replaces the app once we are gone
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    return YES;
}
- (void)endUpdateTest { [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"SUAutomaticallyUpdate"]; }
- (BOOL)updaterShouldRelaunchApplication:(SPUUpdater *)u { return !_updateTest; }
- (void)updater:(SPUUpdater *)u willInstallUpdate:(SUAppcastItem *)item { fprintf(stderr, "hushprint: update installing now\n"); }

// ================= app =================
- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    // test runs (--hp-* steps) don't check for updates on their own
    BOOL scripted = NO;
    for (NSString *a in [NSProcessInfo processInfo].arguments) if ([a hasPrefix:@"--hp-"]) scripted = YES;
    _updater = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:!scripted updaterDelegate:self userDriverDelegate:nil];
    [self buildMenu];
    [self buildWindow];
    _player = [HPPlayer new];
    __weak HPController *ws = self;
    _player.onChange = ^{ [ws playerChanged]; };
    [NSApp activateIgnoringOtherApps:YES];
    [self startScript];
    if (_pendingURL) { [self openURL:_pendingURL then:nil]; _pendingURL = nil; }
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }
- (void)applicationWillTerminate:(NSNotification *)n { fflush(stderr); _exit(_exitCode); }   // never wait for a stuck audio system

// ================= test script: --hp-open F --hp-select A-B --hp-use-selection --hp-set k=v --hp-wait --hp-export F [--hp-format wav24|wav16|wav32f|m4a] [--hp-inverse] --hp-quit
- (void)startScript
{
    NSArray *args = [NSProcessInfo processInfo].arguments; _script = [NSMutableArray new];
    for (NSUInteger i = 1; i < args.count; i++) if ([args[i] hasPrefix:@"--hp-"]) {
        NSString *a = args[i];
        BOOL takesValue = [@[@"--hp-open", @"--hp-select", @"--hp-set", @"--hp-export", @"--hp-format", @"--hp-view", @"--hp-sleep", @"--hp-listen", @"--hp-snapshot", @"--hp-about"] containsObject:a];
        if (takesValue && i + 1 < args.count) { [_script addObject:[NSString stringWithFormat:@"%@\t%@", a, args[++i]]]; }
        else [_script addObject:a];
    }
    _scripted = _script.count > 0;
    if (_script.count) dispatch_async(dispatch_get_main_queue(), ^{ [self runStep]; });
}
- (void)stepDone:(NSString *)what { if (_script && [_script.firstObject hasPrefix:[@"wait:" stringByAppendingString:what]]) { [_script removeObjectAtIndex:0]; [self runStep]; } }
- (void)stepFailed:(NSString *)why { if (_scripted) { fprintf(stderr, "hushprint: test step failed: %s\n", why.UTF8String); _exitCode = 1; [NSApp terminate:nil]; } }
- (void)waitIdleThen
{
    if (_busy || _exporting) { [self performSelector:@selector(waitIdleThen) withObject:nil afterDelay:0.1]; return; }
    [self runStep];
}
- (void)runStep
{
    if (!_script.count) return;
    if ([_script.firstObject hasPrefix:@"wait:"]) return;
    NSString *s = _script.firstObject; [_script removeObjectAtIndex:0];
    NSArray *kv = [s componentsSeparatedByString:@"\t"]; NSString *k = kv[0], *v = kv.count > 1 ? kv[1] : @"";
    fprintf(stderr, "hushprint: step %s %s\n", k.UTF8String, v.UTF8String);
    if ([k isEqualToString:@"--hp-open"]) {
        [self openURL:[NSURL fileURLWithPath:v] then:^(BOOL ok) { if (!ok) [self stepFailed:@"open"]; else [self waitIdleThen]; }];
        return;
    }
    if ([k isEqualToString:@"--hp-select"] || [k isEqualToString:@"--hp-view"]) {
        double a = 0, b = 0; sscanf(v.UTF8String, "%lf-%lf", &a, &b);
        long fa = (long)llround(a * _orig->a.rate), fb = (long)llround(b * _orig->a.rate);
        if ([k isEqualToString:@"--hp-select"]) { _wave.selA = fa; _wave.selB = fb; [self waveSelectionChanged]; }
        else { [_wave zoomToFit]; [_wave zoomBy:(double)_orig->a.frames / (fb - fa)]; [_wave scrollToFrame:fa]; [self waveSelectionChanged]; }
    } else if ([k isEqualToString:@"--hp-use-selection"]) [self useSelection:nil];
    else if ([k isEqualToString:@"--hp-find-noise"]) [self findNoise:nil];
    else if ([k isEqualToString:@"--hp-set"]) {
        NSArray *p = [v componentsSeparatedByString:@"="]; NSString *n = p[0]; double x = p.count > 1 ? [p[1] doubleValue] : 0;
        if ([n isEqualToString:@"reduction"]) _reduction.doubleValue = x;
        else if ([n isEqualToString:@"level"]) _level.doubleValue = x;
        else if ([n isEqualToString:@"attack"]) _attack.doubleValue = x;
        else if ([n isEqualToString:@"release"]) _release.doubleValue = x;
        else if ([n isEqualToString:@"fft"]) [_fft selectItemWithTag:(NSInteger)x];
        else if ([n isEqualToString:@"overlap"]) [_overlap selectItemWithTag:x < 58 ? 2 : x < 70 ? 3 : x < 80 ? 4 : 8];
        else if ([n isEqualToString:@"window"]) [_window selectItemWithTag:[p[1] isEqualToString:@"hamming"] ? DP_WIN_HAMMING : [p[1] isEqualToString:@"blackman"] ? DP_WIN_BLACKMAN : DP_WIN_HANN];
        else if ([n isEqualToString:@"dehiss"]) { _dehissBox.state = x > 0 ? NSControlStateValueOn : NSControlStateValueOff; if (x > 0) [_dehissHz selectItemWithTag:(NSInteger)x]; }
        else if ([n isEqualToString:@"source"]) [_source selectItemWithTag:[p[1] isEqualToString:@"auto"] ? DP_NOISE_AUTO : DP_NOISE_RANGE];
        [self controlsChanged:nil];
    } else if ([k isEqualToString:@"--hp-listen"]) { _listen.selectedSegment = [v intValue]; [self listenChanged:nil]; }
    else if ([k isEqualToString:@"--hp-wait"]) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(processNow) object:nil];
        [self processNow]; [self waitIdleThen]; return;
    } else if ([k isEqualToString:@"--hp-play"]) { [self togglePlay:nil]; }
    else if ([k isEqualToString:@"--hp-sleep"]) { [self performSelector:@selector(runStep) withObject:nil afterDelay:v.doubleValue]; return; }
    else if ([k isEqualToString:@"--hp-status"]) {
        fprintf(stderr, "hushprint: status '%s' player state %ld playing %d position %ld\n", _status.stringValue.UTF8String, (long)_player.state, _player.playing, _player.position);
    } else if ([k isEqualToString:@"--hp-about"]) {   // open the About panel and snapshot it, to check what it shows
        [NSApp orderFrontStandardAboutPanel:nil];
        NSWindow *about = nil;
        for (NSWindow *w in NSApp.windows) if (w != _win && w.isVisible) about = w;
        NSView *cv = about.contentView.superview ?: about.contentView; [cv displayIfNeeded];
        NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
        [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
        BOOL ok = about && [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:v atomically:YES];
        fprintf(stderr, "hushprint: about panel '%s' snapshot %s\n", about.title.UTF8String, ok ? "written" : "FAILED");
        [about close];
    } else if ([k isEqualToString:@"--hp-snapshot"]) {   // the window's content as AppKit draws it, to a PNG
        NSView *cv = _win.contentView.superview ?: _win.contentView; [cv displayIfNeeded];   // the frame view: title bar and background too
        NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
        [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        BOOL ok = [png writeToFile:v atomically:YES];
        fprintf(stderr, "hushprint: snapshot %s %s (%ldx%ld)\n", v.UTF8String, ok ? "written" : "FAILED", (long)rep.pixelsWide, (long)rep.pixelsHigh);
    } else if ([k isEqualToString:@"--hp-window-id"]) {
        NSRect f = _win.frame, scr = NSScreen.screens.firstObject.frame;   // top-left based rect for screencapture -R
        printf("%ld %.0f,%.0f,%.0f,%.0f\n", (long)_win.windowNumber, f.origin.x, scr.size.height - NSMaxY(f), f.size.width, f.size.height); fflush(stdout);
        fprintf(stderr, "hushprint: window id %ld\n", (long)_win.windowNumber);
    } else if ([k isEqualToString:@"--hp-export"]) {
        NSString *fmt = @"wav24"; BOOL inv = NO;
        while (_script.count && ([_script.firstObject hasPrefix:@"--hp-format"] || [_script.firstObject isEqualToString:@"--hp-inverse"])) {
            NSString *o = _script.firstObject; [_script removeObjectAtIndex:0];
            if ([o hasPrefix:@"--hp-format"]) fmt = [o componentsSeparatedByString:@"\t"][1]; else inv = YES;
        }
        [_script insertObject:@"wait:export" atIndex:0];
        [self exportToURL:[NSURL fileURLWithPath:v] format:fmt inverse:inv];
        return;
    } else if ([k isEqualToString:@"--hp-update-check"]) {   // check the feed; a newer version is downloaded, verified and installed
        _updateTest = YES;
        _updater.updater.automaticallyDownloadsUpdates = YES;   // silent download; the setting is removed again below
        NSError *e = nil;
        if (![_updater.updater startUpdater:&e]) { [self stepFailed:[NSString stringWithFormat:@"updater: %@", e.localizedDescription]]; return; }
        fprintf(stderr, "hushprint: update feed %s\n", _updater.updater.feedURL.absoluteString.UTF8String);
        [_script insertObject:@"wait:update" atIndex:0];
        [_updater.updater checkForUpdatesInBackground];
        return;
    } else if ([k isEqualToString:@"--hp-quit"]) { [NSApp terminate:nil]; return; }
    [self runStep];
}
@end

int main(int argc, const char **argv)
{
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        HPController *c = [HPController new];
        app.delegate = c;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        [app run];
    }
    return 0;
}
