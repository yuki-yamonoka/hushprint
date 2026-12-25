#import "HPViews.h"

#define BLK 256
#define OVH 22.0   // overview strip height
#define RUL 22.0   // ruler height

static NSColor *C(int rgb, double a) { return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:a]; }

typedef struct { float *mn, *mx; long n; } peaks;

static void peaks_free(peaks *p) { free(p->mn); free(p->mx); p->mn = p->mx = NULL; p->n = 0; }

// min/max per block of BLK frames over all channels; sign -1 with b: peaks of a - b (what was removed)
static peaks peaks_make(const audio *a, const audio *b)
{
    peaks p; long i, k; int c, ch = a->channels;
    p.n = (a->frames + BLK - 1) / BLK;
    p.mn = malloc(sizeof(float) * (p.n ? p.n : 1)); p.mx = malloc(sizeof(float) * (p.n ? p.n : 1));
    for (i = 0; i < p.n; i++) {
        float lo = 0, hi = 0; long e = (i + 1) * BLK < a->frames ? (i + 1) * BLK : a->frames;
        for (k = i * BLK; k < e; k++) for (c = 0; c < ch; c++) {
            float v = a->data[k * ch + c];
            if (b) v -= b->data[k * ch + c];
            if (v < lo) lo = v;
            if (v > hi) hi = v;
        }
        p.mn[i] = lo; p.mx[i] = hi;
    }
    return p;
}

static NSString *fmtTime(double s, double step)
{
    int m = (int)(s / 60); double r = s - m * 60;
    if (step >= 1) return m ? [NSString stringWithFormat:@"%d:%02.0f", m, floor(r + 1e-6)] : [NSString stringWithFormat:@"%.0f s", r];
    if (step >= 0.1) return m ? [NSString stringWithFormat:@"%d:%04.1f", m, r] : [NSString stringWithFormat:@"%.1f", r];
    return m ? [NSString stringWithFormat:@"%d:%06.3f", m, r] : [NSString stringWithFormat:@"%.3f", r];
}

@implementation HPWaveView {
    const audio *_a, *_p;
    peaks _pa, _pp, _pr;
    long _viewStart; double _fpp;
    long _anchor; BOOL _dragged; int _dragZone; // 0 wave, 1 overview, 2 ruler
}

- (instancetype)initWithFrame:(NSRect)r
{
    if ((self = [super initWithFrame:r])) {
        _selB = _noiseB = -1; _fpp = 1;
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}
- (void)dealloc { peaks_free(&_pa); peaks_free(&_pp); peaks_free(&_pr); }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (long)viewStart { return _viewStart; }
- (double)framesPerPixel { return _fpp; }

- (NSRect)waveRect { NSRect b = self.bounds; return NSMakeRect(0, OVH, b.size.width, b.size.height - OVH - RUL); }

- (void)setOriginal:(const audio *)a
{
    peaks_free(&_pa); peaks_free(&_pp); peaks_free(&_pr);
    _a = a; _p = NULL;
    if (a) _pa = peaks_make(a, NULL);
    _selA = 0; _selB = _noiseB = -1; _noiseA = 0; _playhead = 0;
    [self zoomToFit];
}

- (void)setProcessed:(const audio *)p
{
    peaks_free(&_pp); peaks_free(&_pr);
    _p = p;
    if (p && _a && p->frames == _a->frames && p->channels == _a->channels) { _pp = peaks_make(p, NULL); _pr = peaks_make(_a, p); }
    else _p = NULL;
    [self setNeedsDisplay:YES];
}

- (void)setSelA:(long)v { _selA = v; [self setNeedsDisplay:YES]; }
- (void)setSelB:(long)v { _selB = v; [self setNeedsDisplay:YES]; }
- (void)setNoiseA:(long)v { _noiseA = v; [self setNeedsDisplay:YES]; }
- (void)setNoiseB:(long)v { _noiseB = v; [self setNeedsDisplay:YES]; }
- (void)setPlayhead:(long)v { _playhead = v; [self setNeedsDisplay:YES]; }
- (void)setShow:(HPShow)s { _show = s; [self setNeedsDisplay:YES]; }
- (void)setMessage:(NSString *)m { _message = [m copy]; [self setNeedsDisplay:YES]; }

- (double)minFpp { return 1.0 / 16; }
- (double)maxFpp { double w = MAX(self.bounds.size.width, 1); return _a ? MAX((double)_a->frames / w, 1) : 1; }
- (void)clampView
{
    double w = self.bounds.size.width;
    if (_fpp > [self maxFpp]) _fpp = [self maxFpp];
    if (_fpp < [self minFpp]) _fpp = [self minFpp];
    long span = (long)(w * _fpp), total = _a ? _a->frames : 0;
    if (_viewStart > total - span) _viewStart = total - span;
    if (_viewStart < 0) _viewStart = 0;
}
- (long)visibleEnd { return _viewStart + (long)(self.bounds.size.width * _fpp); }
- (void)zoomToFit { _viewStart = 0; _fpp = [self maxFpp]; [self setNeedsDisplay:YES]; }
- (void)zoomBy:(double)f around:(long)frame atX:(double)x
{
    _fpp /= f; [self clampView];
    _viewStart = frame - (long)(x * _fpp); [self clampView]; [self setNeedsDisplay:YES];
}
- (void)zoomBy:(double)f
{
    double w = self.bounds.size.width; long centre = _viewStart + (long)(w * _fpp / 2);
    BOOL phVisible = _playhead >= _viewStart && _playhead <= [self visibleEnd];
    long fr = phVisible ? _playhead : centre;
    [self zoomBy:f around:fr atX:(fr - _viewStart) / _fpp];
}
- (void)scrollToFrame:(long)frame
{
    long end = [self visibleEnd];
    if (frame < _viewStart || frame > end) { _viewStart = frame - (long)(self.bounds.size.width * _fpp * 0.1); [self clampView]; [self setNeedsDisplay:YES]; }
}
- (void)setFrameSize:(NSSize)s { BOOL fit = _a && fabs(_fpp - [self maxFpp]) < 1e-9; [super setFrameSize:s]; if (fit) _fpp = [self maxFpp]; [self clampView]; }

- (double)xForFrame:(long)f { return (f - _viewStart) / _fpp; }
- (long)frameForX:(double)x { long f = _viewStart + (long)llround(x * _fpp); long t = _a ? _a->frames : 0; return f < 0 ? 0 : f > t ? t : f; }

// min/max of frames [f0, f1) from the block peaks, or the samples themselves when zoomed in
static void range_mm(const audio *a, const audio *b, const peaks *pk, long f0, long f1, float *lo, float *hi)
{
    long i, k; int c;
    *lo = 0; *hi = 0;
    if (f0 < 0) f0 = 0;
    if (f1 > a->frames) f1 = a->frames;
    if (f1 <= f0) { if (f0 < a->frames) f1 = f0 + 1; else return; }
    if (f1 - f0 >= 2 * BLK) {
        long b0 = f0 / BLK, b1 = (f1 + BLK - 1) / BLK;
        if (b1 > pk->n) b1 = pk->n;
        for (i = b0; i < b1; i++) { if (pk->mn[i] < *lo) *lo = pk->mn[i]; if (pk->mx[i] > *hi) *hi = pk->mx[i]; }
        return;
    }
    *lo = 1e9f; *hi = -1e9f;
    for (k = f0; k < f1; k++) for (c = 0; c < a->channels; c++) {
        float v = a->data[k * a->channels + c] - (b ? b->data[k * a->channels + c] : 0.f);
        if (v < *lo) *lo = v;
        if (v > *hi) *hi = v;
    }
}

- (void)drawPeaksOf:(const audio *)a minus:(const audio *)b peaks:(const peaks *)pk inRect:(NSRect)r
              start:(long)start fpp:(double)fpp color:(NSColor *)col
{
    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    double mid = NSMidY(r), half = r.size.height / 2 - 2; int x, w = (int)r.size.width;
    CGContextSetStrokeColorWithColor(cg, col.CGColor);
    CGContextSetLineWidth(cg, 1.0);
    for (x = 0; x < w; x++) {
        long f0 = start + (long)floor(x * fpp), f1 = start + (long)floor((x + 1) * fpp);
        float lo, hi;
        if (f0 >= a->frames) break;
        range_mm(a, b, pk, f0, f1, &lo, &hi);
        if (lo > hi) continue;
        double y0 = mid - hi * half, y1 = mid - lo * half;
        if (y1 - y0 < 1) { y0 -= 0.5; y1 += 0.5; }
        CGContextMoveToPoint(cg, r.origin.x + x + 0.5, y0);
        CGContextAddLineToPoint(cg, r.origin.x + x + 0.5, y1);
    }
    CGContextStrokePath(cg);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = self.bounds, wr = [self waveRect];
    [C(0x14171c, 1) setFill]; NSRectFill(b);
    [C(0x1a1e25, 1) setFill]; NSRectFill(wr);
    NSDictionary *small = @{ NSFontAttributeName: [NSFont systemFontOfSize:10], NSForegroundColorAttributeName: C(0x8b95a3, 1) };
    if (!_a) {
        NSString *m = _message ?: @"Open an audio file, or drop one here";
        NSDictionary *at = @{ NSFontAttributeName: [NSFont systemFontOfSize:15], NSForegroundColorAttributeName: C(0x8b95a3, 1) };
        NSSize s = [m sizeWithAttributes:at];
        [m drawAtPoint:NSMakePoint(NSMidX(b) - s.width / 2, NSMidY(b) - s.height / 2) withAttributes:at];
        return;
    }
    long total = _a->frames; double w = b.size.width;
    // overview of the whole file, with the visible window marked
    NSRect ov = NSMakeRect(0, 1, w, OVH - 3);
    [C(0x101317, 1) setFill]; NSRectFill(ov);
    [self drawPeaksOf:_a minus:NULL peaks:&_pa inRect:ov start:0 fpp:(double)total / w color:C(0x56606d, 1)];
    if (_noiseB > _noiseA) { [C(0xf0a040, 0.35) setFill]; NSRectFillUsingOperation(NSMakeRect(_noiseA * w / total, ov.origin.y, MAX(1, (_noiseB - _noiseA) * w / total), ov.size.height), NSCompositingOperationSourceOver); }
    NSRect vis = NSMakeRect(_viewStart * w / total, ov.origin.y, MAX(3, (double)([self visibleEnd] - _viewStart) * w / total), ov.size.height);
    [C(0xffffff, 0.10) setFill]; NSRectFillUsingOperation(vis, NSCompositingOperationSourceOver);
    [C(0xffffff, 0.45) setStroke]; [NSBezierPath strokeRect:NSInsetRect(vis, 0.5, 0.5)];
    double phx = _playhead * w / total;
    [C(0xff5a5f, 0.9) setFill]; NSRectFill(NSMakeRect(phx, ov.origin.y, 1, ov.size.height));

    // centre line, noise print, selection
    [C(0x2a303a, 1) setFill]; NSRectFill(NSMakeRect(0, floor(NSMidY(wr)), w, 1));
    if (_noiseB > _noiseA) {
        double x0 = [self xForFrame:_noiseA], x1 = [self xForFrame:_noiseB];
        NSRect nr = NSIntersectionRect(NSMakeRect(x0, wr.origin.y, x1 - x0, wr.size.height), wr);
        [C(0xf0a040, 0.13) setFill]; NSRectFillUsingOperation(nr, NSCompositingOperationSourceOver);
        [C(0xf0a040, 0.8) setFill];
        if (x0 >= 0 && x0 <= w) NSRectFill(NSMakeRect(x0, wr.origin.y, 1, wr.size.height));
        if (x1 >= 0 && x1 <= w) NSRectFill(NSMakeRect(x1 - 1, wr.origin.y, 1, wr.size.height));
        if (nr.size.width > 60)
            [@"Noise print" drawAtPoint:NSMakePoint(nr.origin.x + 5, wr.origin.y + 4)
                     withAttributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:10], NSForegroundColorAttributeName: C(0xf0a040, 1) }];
    }
    // waveforms: original underneath, the chosen view on top
    if (_p && _show != HPShowOriginal) {
        [self drawPeaksOf:_a minus:NULL peaks:&_pa inRect:wr start:_viewStart fpp:_fpp color:C(0x4a525e, 1)];
        if (_show == HPShowCleaned) [self drawPeaksOf:_p minus:NULL peaks:&_pp inRect:wr start:_viewStart fpp:_fpp color:C(0x3fd0c0, 1)];
        else [self drawPeaksOf:_a minus:_p peaks:&_pr inRect:wr start:_viewStart fpp:_fpp color:C(0xf0a040, 1)];
    } else [self drawPeaksOf:_a minus:NULL peaks:&_pa inRect:wr start:_viewStart fpp:_fpp color:C(0x9aa4b1, 1)];
    if (_selB > _selA) {
        double x0 = [self xForFrame:_selA], x1 = [self xForFrame:_selB];
        NSRect sr = NSIntersectionRect(NSMakeRect(x0, wr.origin.y, MAX(1, x1 - x0), wr.size.height), wr);
        [C(0x7fb2ff, 0.20) setFill]; NSRectFillUsingOperation(sr, NSCompositingOperationSourceOver);
        [C(0x7fb2ff, 0.9) setFill];
        if (x0 >= 0 && x0 <= w) NSRectFill(NSMakeRect(x0, wr.origin.y, 1, wr.size.height));
        if (x1 >= 0 && x1 <= w) NSRectFill(NSMakeRect(x1 - 1, wr.origin.y, 1, wr.size.height));
    }
    // ruler
    NSRect rr = NSMakeRect(0, NSMaxY(wr), w, RUL);
    [C(0x101317, 1) setFill]; NSRectFill(rr);
    {
        double secPerPx = _fpp / _a->rate, steps[] = { 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600 };
        double step = 3600; int i;
        for (i = 0; i < (int)(sizeof steps / sizeof *steps); i++) if (steps[i] / secPerPx >= 80) { step = steps[i]; break; }
        double t0 = (double)_viewStart / _a->rate, t = ceil(t0 / step) * step;
        [C(0x56606d, 1) setFill];
        for (; t * _a->rate < [self visibleEnd]; t += step) {
            double x = [self xForFrame:(long)llround(t * _a->rate)];
            NSRectFill(NSMakeRect(floor(x), rr.origin.y, 1, 6));
            [fmtTime(t, step) drawAtPoint:NSMakePoint(floor(x) + 3, rr.origin.y + 5) withAttributes:small];
        }
    }
    // playhead
    double px = [self xForFrame:_playhead];
    if (px >= 0 && px <= w) { [C(0xff5a5f, 1) setFill]; NSRectFill(NSMakeRect(floor(px), wr.origin.y, 1.5, wr.size.height + RUL)); }
}

// ---- mouse ----
- (int)zoneAt:(NSPoint)p { NSRect wr = [self waveRect]; return p.y < wr.origin.y ? 1 : p.y > NSMaxY(wr) ? 2 : 0; }

- (void)overviewTo:(double)x
{
    if (!_a) return;
    long centre = (long)(x / self.bounds.size.width * _a->frames);
    _viewStart = centre - (long)(self.bounds.size.width * _fpp / 2); [self clampView]; [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)e
{
    if (!_a) return;
    [self.window makeFirstResponder:self];
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    _dragZone = [self zoneAt:p]; _dragged = NO;
    if (_dragZone == 1) { [self overviewTo:p.x]; return; }
    if (_dragZone == 2) { [self.delegate waveSeek:[self frameForX:p.x]]; return; }
    long f = [self frameForX:p.x];
    if ((e.modifierFlags & NSEventModifierFlagShift) && _selB > _selA) {
        _anchor = llabs(f - _selA) > llabs(f - _selB) ? _selA : _selB;
        [self mouseDragged:e];
    } else _anchor = f;
}

- (void)mouseDragged:(NSEvent *)e
{
    if (!_a) return;
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (_dragZone == 1) { [self overviewTo:p.x]; return; }
    if (_dragZone == 2) { [self.delegate waveSeek:[self frameForX:p.x]]; return; }
    if (p.x < 0) { _viewStart -= (long)(20 * _fpp); [self clampView]; }
    if (p.x > self.bounds.size.width) { _viewStart += (long)(20 * _fpp); [self clampView]; }
    long f = [self frameForX:MAX(0, MIN(p.x, self.bounds.size.width))];
    _dragged = YES;
    _selA = MIN(_anchor, f); _selB = MAX(_anchor, f);
    [self setNeedsDisplay:YES];
    [self.delegate waveSelectionChanged];
}

- (void)mouseUp:(NSEvent *)e
{
    if (!_a || _dragZone != 0) return;
    if (!_dragged) {
        _selA = 0; _selB = -1;
        [self.delegate waveSelectionChanged];
        [self.delegate waveSeek:_anchor];
    }
}

- (void)scrollWheel:(NSEvent *)e
{
    if (!_a) return;
    double dx = e.scrollingDeltaX, dy = e.scrollingDeltaY;
    if (!e.hasPreciseScrollingDeltas) { dx *= 12; dy *= 12; }
    if (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {
        NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
        [self zoomBy:pow(1.01, dy) around:[self frameForX:p.x] atX:p.x];
        return;
    }
    double d = fabs(dx) > fabs(dy) ? -dx : -dy;
    _viewStart += (long)(d * _fpp); [self clampView]; [self setNeedsDisplay:YES];
}

- (void)magnifyWithEvent:(NSEvent *)e
{
    if (!_a) return;
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    [self zoomBy:1 + e.magnification around:[self frameForX:p.x] atX:p.x];
}

// ---- drop a file ----
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s { return NSDragOperationCopy; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)s
{
    NSArray *urls = [s.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    if (!urls.count) return NO;
    [self.delegate waveOpenFile:urls.firstObject];
    return YES;
}
@end

// ================= spectrum =================
@implementation HPSpectrumView {
    NSData *_before, *_after, *_noise; int _n, _rate;
}
- (BOOL)isFlipped { return YES; }
- (void)setBefore:(NSData *)before after:(NSData *)after noise:(NSData *)noise bins:(int)n rate:(int)rate
{
    _before = before; _after = after; _noise = noise; _n = n; _rate = rate; [self setNeedsDisplay:YES];
}
- (void)setCaption:(NSString *)c { _caption = [c copy]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty
{
    NSRect b = self.bounds;
    [C(0x14171c, 1) setFill]; NSRectFill(b);
    NSRect pr = NSMakeRect(34, 22, b.size.width - 42, b.size.height - 40);
    [C(0x1a1e25, 1) setFill]; NSRectFill(pr);
    NSDictionary *small = @{ NSFontAttributeName: [NSFont systemFontOfSize:9], NSForegroundColorAttributeName: C(0x8b95a3, 1) };
    NSDictionary *cap = @{ NSFontAttributeName: [NSFont boldSystemFontOfSize:10], NSForegroundColorAttributeName: C(0xc5cdd8, 1) };
    [(_caption ?: @"Spectrum") drawAtPoint:NSMakePoint(6, 4) withAttributes:cap];
    double fmin = 20, fmax = _rate > 0 ? _rate / 2.0 : 22050, dbTop = 0, dbBot = -120;
    double (^X)(double) = ^double(double f) { return pr.origin.x + log(f / fmin) / log(fmax / fmin) * pr.size.width; };
    double (^Y)(double) = ^double(double db) { return pr.origin.y + (dbTop - db) / (dbTop - dbBot) * pr.size.height; };
    double grid[] = { 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 }; int i;
    NSArray *gl = @[@"50", @"100", @"200", @"500", @"1k", @"2k", @"5k", @"10k", @"20k"];
    for (i = 0; i < 9; i++) {
        if (grid[i] >= fmax) break;
        double x = X(grid[i]);
        [C(0x262b33, 1) setFill]; NSRectFill(NSMakeRect(floor(x), pr.origin.y, 1, pr.size.height));
        [gl[i] drawAtPoint:NSMakePoint(floor(x) - 6, NSMaxY(pr) + 2) withAttributes:small];
    }
    for (double db = -20; db > dbBot; db -= 20) {
        double y = Y(db);
        [C(0x262b33, 1) setFill]; NSRectFill(NSMakeRect(pr.origin.x, floor(y), pr.size.width, 1));
        [[NSString stringWithFormat:@"%.0f", db] drawAtPoint:NSMakePoint(4, y - 6) withAttributes:small];
    }
    [@"dB" drawAtPoint:NSMakePoint(10, pr.origin.y) withAttributes:small];
    NSArray *sets = @[_before ?: [NSNull null], _after ?: [NSNull null], _noise ?: [NSNull null]];
    NSArray *cols = @[C(0x8b95a3, 1), C(0x3fd0c0, 1), C(0xf0a040, 1)];
    NSArray *names = @[@"Before", @"After", @"Noise print"];
    double lx = NSMaxX(pr) - 8;
    for (int s = 2; s >= 0; s--) {
        if (sets[s] == [NSNull null]) continue;
        const double *v = [(NSData *)sets[s] bytes]; int n = (int)([(NSData *)sets[s] length] / sizeof(double));
        NSBezierPath *path = [NSBezierPath bezierPath]; BOOL started = NO;
        // one point per pixel column: max power of the bins that fall in it
        for (int px = 0; px < (int)pr.size.width; px++) {
            double f0 = fmin * pow(fmax / fmin, px / pr.size.width), f1 = fmin * pow(fmax / fmin, (px + 1) / pr.size.width);
            int k0 = (int)floor(f0 / fmax * (n - 1)), k1 = (int)ceil(f1 / fmax * (n - 1)); double m = 0;
            if (k0 < 1) k0 = 1;
            if (k1 > n - 1) k1 = n - 1;
            if (k1 < k0) k1 = k0;
            for (int k = k0; k <= k1; k++) if (v[k] > m) m = v[k];
            double db = m > 1e-20 ? 10 * log10(m) : dbBot;
            if (db < dbBot) db = dbBot;
            if (db > dbTop) db = dbTop;
            NSPoint pt = NSMakePoint(pr.origin.x + px, Y(db));
            if (!started) { [path moveToPoint:pt]; started = YES; } else [path lineToPoint:pt];
        }
        [cols[s] setStroke]; path.lineWidth = s == 1 ? 1.4 : 1.0;
        if (s == 2) { CGFloat dash[] = { 3, 2 }; [path setLineDash:dash count:2 phase:0]; }
        [NSGraphicsContext saveGraphicsState]; NSRectClip(pr); [path stroke]; [NSGraphicsContext restoreGraphicsState];
    }
    for (int s = 2; s >= 0; s--) {
        if (sets[s] == [NSNull null]) continue;
        NSDictionary *la = @{ NSFontAttributeName: [NSFont systemFontOfSize:9], NSForegroundColorAttributeName: cols[s] };
        NSSize sz = [names[s] sizeWithAttributes:la];
        lx -= sz.width; [names[s] drawAtPoint:NSMakePoint(lx, 5) withAttributes:la]; lx -= 10;
    }
}
@end
