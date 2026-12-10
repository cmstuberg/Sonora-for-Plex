#import "SNNowPlayingView.h"
#import "SNArt.h"

#include <math.h>

@interface SNNowPlayingView (Private)
- (void)layoutLayers;
- (void)layoutAnimated:(BOOL)anim;
- (void)reloadRows;
@end
@interface SNNowBar (Private)
- (void)layoutLayers;
@end

static NSString *mmss(double s)
{
    int t = s > 0 ? (int)(s + 0.5) : 0;
    return [NSString stringWithFormat:@"%d:%02d", t / 60, t % 60];
}

/* A CGImage that owns its pixels (NSBitmapImageRep -CGImage shares the rep's buffer,
 * which goes away with the rep). Autoreleased, like an object. */
CGImageRef SNCGImage(NSImage *img)
{
    NSEnumerator *e = [[img representations] objectEnumerator];
    NSImageRep *r;
    NSBitmapImageRep *best = nil;
    NSData *tiff;
    /* the biggest bitmap it holds: never a smaller copy cached from drawing it small */
    while ((r = [e nextObject]))
        if ([r isKindOfClass:[NSBitmapImageRep class]] && (!best || [r pixelsWide] > [best pixelsWide]))
            best = (NSBitmapImageRep *)r;
    if (best && [best respondsToSelector:@selector(CGImage)] && [best CGImage]) {
        /* a copy of its own: the rep's CGImage reads the rep's memory, which goes when the
         * rep does (Core Animation then read freed memory: a crash on the quad) */
        CGImageRef src = [best CGImage];
        size_t w = CGImageGetWidth(src), h = CGImageGetHeight(src);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef cx = w && h ? CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast) : NULL;
        CGImageRef copy = NULL;
        if (cx) {
            CGContextDrawImage(cx, CGRectMake(0, 0, w, h), src);
            copy = CGBitmapContextCreateImage(cx);
            CGContextRelease(cx);
        }
        CGColorSpaceRelease(cs);
        if (copy)
            return (CGImageRef)[(id)copy autorelease];
    }
    tiff = [img TIFFRepresentation];
    CGImageSourceRef src = tiff ? CGImageSourceCreateWithData((CFDataRef)tiff, NULL) : NULL;
    CGImageRef cg = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (src)
        CFRelease(src);
    return cg ? (CGImageRef)[(id)cg autorelease] : NULL;
}

static int backdropMode;
static NSColor *customColor;
static BOOL customAlways;

void SNSetBackdropMode(int mode) { backdropMode = mode; }

void SNSetBackdropColor(NSColor *c, BOOL always)
{
    [customColor release];
    customColor = [[c colorUsingColorSpaceName:NSDeviceRGBColorSpace] retain];
    customAlways = always;
}

void SNApplyBackdrop(CALayer *l, NSImage *img)
{
    CGColorRef c = NULL;
    if (customColor && (!img || customAlways)) {        /* Background Colors */
        c = CGColorCreateGenericRGB([customColor redComponent], [customColor greenComponent], [customColor blueComponent], 1);
        [l setContents:nil];
        [l setBackgroundColor:c];
        CGColorRelease(c);
        return;
    }
    if (backdropMode == SNBackdropBlur || !img) {
        [l setContents:img ? (id)SNCGImage(img) : nil];
        [l setBackgroundColor:NULL];
        return;
    }
    if (backdropMode == SNBackdropBlack)
        c = CGColorCreateGenericGray(0, 1);
    else {                                               /* plain: the cover's colour, deep */
        NSColor *a = [[SNArt averageColorOf:img] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
        c = CGColorCreateGenericRGB([a redComponent] * 0.55f, [a greenComponent] * 0.55f, [a blueComponent] * 0.55f, 1);
    }
    [l setContents:nil];
    [l setBackgroundColor:c];
    CGColorRelease(c);
}

BOOL SNDragWindow(NSView *v, NSEvent *e)
{
    NSWindow *w = [v window];
    NSPoint start = [NSEvent mouseLocation];
    NSRect wf = [w frame], vf = [[w screen] visibleFrame];
    BOOL moved = NO;
    for (;;) {
        NSEvent *ev = [w nextEventMatchingMask:NSLeftMouseDraggedMask | NSLeftMouseUpMask];
        NSPoint now = [NSEvent mouseLocation], o;
        if ([ev type] == NSLeftMouseUp)
            break;
        if (!moved && fabs(now.x - start.x) + fabs(now.y - start.y) < 4)
            continue;
        moved = YES;
        o = NSMakePoint(wf.origin.x + now.x - start.x, wf.origin.y + now.y - start.y);
        if ([w screen] && o.y + wf.size.height > NSMaxY(vf))     /* not up under the menu bar */
            o.y = NSMaxY(vf) - wf.size.height;
        [w setFrameOrigin:o];
    }
    return moved;
}

void SNKick(NSView *v)
{
    NSView *sup = [v superview];
    if (sup)
        [sup setNeedsDisplayInRect:[v frame]];
}

/* ---- scroll bars ---- */

CGRect SNKnobRect(CGRect f, BOOL vertical, float total, float visible, float offset)
{
    float len = vertical ? f.size.height : f.size.width, maxO = total - visible, kl, room, pos;
    if (total <= 0 || maxO <= 0)
        return f;
    kl = len * visible / total;
    if (kl < 30)
        kl = 30;
    if (kl > len)
        kl = len;
    room = len - kl;
    if (offset < 0)
        offset = 0;
    if (offset > maxO)
        offset = maxO;
    pos = room * offset / maxO;
    if (vertical)
        return CGRectMake(f.origin.x + 2, f.origin.y + room - pos, f.size.width - 4, kl);
    return CGRectMake(f.origin.x + pos, f.origin.y + 2, kl, f.size.height - 4);
}

@implementation SNScroller
- (id)initVertical:(BOOL)v in:(CALayer *)parent
{
    if ((self = [super init])) {
        CGColorRef tc = CGColorCreateGenericGray(1, 0.08f), kc = CGColorCreateGenericGray(1, 0.45f);
        vertical = v;
        track = [[CALayer layer] retain];
        knob = [[CALayer layer] retain];
        [track setAnchorPoint:CGPointMake(0, 0)];
        [knob setAnchorPoint:CGPointMake(0, 0)];
        [track setBackgroundColor:tc];
        [knob setBackgroundColor:kc];
        [track setCornerRadius:5];
        [knob setCornerRadius:3];
        [track setHidden:YES];
        [knob setHidden:YES];
        [parent addSublayer:track];
        [parent addSublayer:knob];
        CGColorRelease(tc);
        CGColorRelease(kc);
    }
    return self;
}

- (void)dealloc
{
    [track removeFromSuperlayer];
    [knob removeFromSuperlayer];
    [track release];
    [knob release];
    [super dealloc];
}

- (BOOL)active { return total > visible + 1; }
- (BOOL)dragging { return dragging; }
- (void)mouseUp { dragging = NO; }

- (void)setFrame:(CGRect)f total:(float)t visible:(float)v offset:(float)o
{
    frame = f;
    total = t;
    visible = v;
    offset = o;
    [track setHidden:![self active]];
    [knob setHidden:![self active]];
    if ([self active]) {
        [track setFrame:f];
        [knob setFrame:SNKnobRect(f, vertical, t, v, o)];
    }
}

- (BOOL)hit:(CGPoint)p
{
    return [self active] && CGRectContainsPoint(CGRectInset(frame, -5, -3), p);
}

- (float)clamp:(float)o
{
    float maxO = total - visible;
    return o > maxO ? maxO : (o < 0 ? 0 : o);
}

- (float)mouseDown:(CGPoint)p
{
    CGRect k = SNKnobRect(frame, vertical, total, visible, offset);
    float along = vertical ? p.y : p.x, kStart = vertical ? k.origin.y : k.origin.x;
    float kLen = vertical ? k.size.height : k.size.width;
    if (along >= kStart - 3 && along <= kStart + kLen + 3) {
        dragging = YES;
        grab = along - kStart;
        return offset;
    }
    dragging = NO;
    if (vertical)                                   /* above the knob: towards the top */
        return [self clamp:offset + (along > kStart ? -1 : 1) * visible * 0.9f];
    return [self clamp:offset + (along < kStart ? -1 : 1) * visible * 0.9f];
}

- (float)mouseDragged:(CGPoint)p
{
    CGRect k = SNKnobRect(frame, vertical, total, visible, offset);
    float len = vertical ? frame.size.height : frame.size.width;
    float kLen = vertical ? k.size.height : k.size.width, room = len - kLen, pos;
    if (!dragging || room <= 0)
        return offset;
    if (vertical)
        pos = room - (p.y - grab - frame.origin.y);
    else
        pos = p.x - grab - frame.origin.x;
    return [self clamp:pos / room * (total - visible)];
}
@end

static CGColorRef cgColor(NSColor *c, float alpha)        /* caller releases */
{
    NSColor *d = [c colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    return CGColorCreateGenericRGB([d redComponent], [d greenComponent], [d blueComponent], alpha);
}

static void starPath(NSBezierPath *p, NSPoint c, float r)
{
    int i;
    for (i = 0; i < 10; i++) {
        float a = M_PI / 2 + i * M_PI / 5, rr = (i % 2) ? r * 0.45f : r;
        NSPoint q = NSMakePoint(c.x + rr * cosf(a), c.y + rr * sinf(a));
        if (i == 0)
            [p moveToPoint:q];
        else
            [p lineToPoint:q];
    }
    [p closePath];
}

/* Glyphs, drawn in white (alpha set per state by the layer's opacity). */
NSImage *SNGlyph(NSString *name, float s)
{
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(s, s)] autorelease];
    NSBezierPath *p = [NSBezierPath bezierPath];
    float m = s * 0.18f, w = s - 2 * m, lw = MAX(1.5f, s * 0.075f);
    [img lockFocus];
    [[NSColor whiteColor] set];
    [p setLineWidth:lw];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if ([name isEqual:@"play"]) {
        [p moveToPoint:NSMakePoint(m + w * 0.18f, m)];
        [p lineToPoint:NSMakePoint(m + w * 0.18f, m + w)];
        [p lineToPoint:NSMakePoint(m + w, m + w / 2)];
        [p closePath];
        [p fill];
    } else if ([name hasPrefix:@"skipback:"] || [name hasPrefix:@"skipfwd:"]) {   /* a round arrow with the seconds */
        BOOL fwd = [name hasPrefix:@"skipfwd:"];
        NSString *num = [name substringFromIndex:[name rangeOfString:@":"].location + 1];
        NSPoint c = NSMakePoint(m + w / 2, m + w / 2);
        float r = w / 2, a0 = fwd ? 120 : 60, a1 = fwd ? 420 : -240;
        NSDictionary *at = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:s * 0.30f], NSFontAttributeName,
                            [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        NSSize ns = [num sizeWithAttributes:at];
        NSPoint tip = NSMakePoint(c.x + r * cosf(a0 * M_PI / 180), c.y + r * sinf(a0 * M_PI / 180));
        [p appendBezierPathWithArcWithCenter:c radius:r startAngle:a0 endAngle:a0 + (fwd ? 300 : -300) clockwise:!fwd];
        [p stroke];
        (void)a1;
        p = [NSBezierPath bezierPath];                   /* the arrow head at the start */
        [p moveToPoint:NSMakePoint(tip.x + (fwd ? -w * 0.18f : w * 0.18f), tip.y + w * 0.08f)];
        [p lineToPoint:tip];
        [p lineToPoint:NSMakePoint(tip.x + (fwd ? -w * 0.02f : w * 0.02f), tip.y - w * 0.2f)];
        [p setLineWidth:lw];
        [p setLineCapStyle:NSRoundLineCapStyle];
        [p stroke];
        [num drawAtPoint:NSMakePoint(c.x - ns.width / 2, c.y - ns.height / 2) withAttributes:at];
    } else if ([name isEqual:@"globe"]) {          /* settings: Language */
        NSRect r = NSMakeRect(m, m, w, w);
        [p appendBezierPathWithOvalInRect:r];
        [p appendBezierPathWithOvalInRect:NSInsetRect(r, w * 0.28f, 0)];
        [p moveToPoint:NSMakePoint(m, m + w / 2)];
        [p lineToPoint:NSMakePoint(m + w, m + w / 2)];
        [p moveToPoint:NSMakePoint(m + w * 0.12f, m + w * 0.76f)];
        [p lineToPoint:NSMakePoint(m + w * 0.88f, m + w * 0.76f)];
        [p moveToPoint:NSMakePoint(m + w * 0.12f, m + w * 0.24f)];
        [p lineToPoint:NSMakePoint(m + w * 0.88f, m + w * 0.24f)];
        [p stroke];
    } else if ([name isEqual:@"sliders"]) {        /* settings: Experience, the equalizer */
        float ys[3] = { 0.2f, 0.5f, 0.8f }, ks[3] = { 0.7f, 0.3f, 0.58f };
        int i;
        for (i = 0; i < 3; i++) {
            [p moveToPoint:NSMakePoint(m, m + w * ys[i])];
            [p lineToPoint:NSMakePoint(m + w, m + w * ys[i])];
        }
        [p stroke];
        for (i = 0; i < 3; i++)
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(m + w * ks[i] - w * 0.12f, m + w * ys[i] - w * 0.12f,
                                                               w * 0.24f, w * 0.24f)] fill];
    } else if ([name isEqual:@"sparkle"]) {        /* settings: Sonic Sage & AI */
        float c = m + w * 0.42f, r = w * 0.42f, k = w * 0.08f;
        [p moveToPoint:NSMakePoint(c, c + r)];
        [p curveToPoint:NSMakePoint(c + r, c) controlPoint1:NSMakePoint(c + k, c + k) controlPoint2:NSMakePoint(c + k, c + k)];
        [p curveToPoint:NSMakePoint(c, c - r) controlPoint1:NSMakePoint(c + k, c - k) controlPoint2:NSMakePoint(c + k, c - k)];
        [p curveToPoint:NSMakePoint(c - r, c) controlPoint1:NSMakePoint(c - k, c - k) controlPoint2:NSMakePoint(c - k, c - k)];
        [p curveToPoint:NSMakePoint(c, c + r) controlPoint1:NSMakePoint(c - k, c + k) controlPoint2:NSMakePoint(c - k, c + k)];
        [p fill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(m + w * 0.78f, m + w * 0.78f, w * 0.2f, w * 0.2f)] fill];
    } else if ([name isEqual:@"bug"]) {            /* settings: Debugging */
        NSRect body = NSMakeRect(m + w * 0.26f, m + w * 0.04f, w * 0.48f, w * 0.7f);
        [p appendBezierPathWithOvalInRect:body];
        [p appendBezierPathWithOvalInRect:NSMakeRect(m + w * 0.36f, m + w * 0.7f, w * 0.28f, w * 0.24f)];
        [p moveToPoint:NSMakePoint(m + w / 2, m + w * 0.06f)];
        [p lineToPoint:NSMakePoint(m + w / 2, m + w * 0.7f)];
        [p moveToPoint:NSMakePoint(m, m + w * 0.62f)];  [p lineToPoint:NSMakePoint(m + w * 0.27f, m + w * 0.52f)];
        [p moveToPoint:NSMakePoint(m, m + w * 0.38f)];  [p lineToPoint:NSMakePoint(m + w * 0.26f, m + w * 0.38f)];
        [p moveToPoint:NSMakePoint(m, m + w * 0.12f)];  [p lineToPoint:NSMakePoint(m + w * 0.28f, m + w * 0.22f)];
        [p moveToPoint:NSMakePoint(m + w, m + w * 0.62f)];  [p lineToPoint:NSMakePoint(m + w * 0.73f, m + w * 0.52f)];
        [p moveToPoint:NSMakePoint(m + w, m + w * 0.38f)];  [p lineToPoint:NSMakePoint(m + w * 0.74f, m + w * 0.38f)];
        [p moveToPoint:NSMakePoint(m + w, m + w * 0.12f)];  [p lineToPoint:NSMakePoint(m + w * 0.72f, m + w * 0.22f)];
        [p stroke];
    } else if ([name isEqual:@"info"]) {           /* settings: About */
        [p appendBezierPathWithOvalInRect:NSMakeRect(m, m, w, w)];
        [p moveToPoint:NSMakePoint(m + w / 2, m + w * 0.22f)];
        [p lineToPoint:NSMakePoint(m + w / 2, m + w * 0.55f)];
        [p stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(m + w / 2 - lw, m + w * 0.68f, 2 * lw, 2 * lw)] fill];
    } else if ([name isEqual:@"pause"]) {
        NSRectFill(NSMakeRect(m + w * 0.15f, m, w * 0.24f, w));
        NSRectFill(NSMakeRect(m + w * 0.61f, m, w * 0.24f, w));
    } else if ([name isEqual:@"next"] || [name isEqual:@"prev"]) {
        /* |<  and  >|  (Plexamp's style) */
        [p moveToPoint:NSMakePoint(m + w * 0.1f, m + w * 0.08f)];
        [p lineToPoint:NSMakePoint(m + w * 0.1f, m + w * 0.92f)];
        [p lineToPoint:NSMakePoint(m + w * 0.78f, m + w / 2)];
        [p closePath];
        [p appendBezierPathWithRect:NSMakeRect(m + w * 0.80f, m + w * 0.08f, w * 0.12f, w * 0.84f)];
        if ([name isEqual:@"prev"]) {
            NSAffineTransform *t = [NSAffineTransform transform];
            [t translateXBy:s yBy:0];
            [t scaleXBy:-1 yBy:1];
            [p transformUsingAffineTransform:t];
        }
        [p fill];
    } else if ([name isEqual:@"shuffle"]) {
        /* two crossing arrows */
        [p moveToPoint:NSMakePoint(m, m + w * 0.25f)];
        [p curveToPoint:NSMakePoint(m + w * 0.85f, m + w * 0.78f) controlPoint1:NSMakePoint(m + w * 0.45f, m + w * 0.25f)
          controlPoint2:NSMakePoint(m + w * 0.45f, m + w * 0.78f)];
        [p moveToPoint:NSMakePoint(m, m + w * 0.78f)];
        [p curveToPoint:NSMakePoint(m + w * 0.85f, m + w * 0.25f) controlPoint1:NSMakePoint(m + w * 0.45f, m + w * 0.78f)
          controlPoint2:NSMakePoint(m + w * 0.45f, m + w * 0.25f)];
        [p moveToPoint:NSMakePoint(m + w * 0.70f, m + w * 0.93f)];
        [p lineToPoint:NSMakePoint(m + w * 0.88f, m + w * 0.78f)];
        [p lineToPoint:NSMakePoint(m + w * 0.70f, m + w * 0.63f)];
        [p moveToPoint:NSMakePoint(m + w * 0.70f, m + w * 0.40f)];
        [p lineToPoint:NSMakePoint(m + w * 0.88f, m + w * 0.25f)];
        [p lineToPoint:NSMakePoint(m + w * 0.70f, m + w * 0.10f)];
        [p stroke];
    } else if ([name isEqual:@"repeat"]) {
        /* a loop with arrow heads */
        [p appendBezierPathWithRoundedRect:NSMakeRect(m + w * 0.05f, m + w * 0.22f, w * 0.9f, w * 0.56f)
                                   xRadius:w * 0.22f yRadius:w * 0.22f];
        [p stroke];
        p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(m + w * 0.38f, m + w * 0.92f)];
        [p lineToPoint:NSMakePoint(m + w * 0.56f, m + w * 0.78f)];
        [p lineToPoint:NSMakePoint(m + w * 0.38f, m + w * 0.64f)];
        [p closePath];
        [p moveToPoint:NSMakePoint(m + w * 0.62f, m + w * 0.36f)];
        [p lineToPoint:NSMakePoint(m + w * 0.44f, m + w * 0.22f)];
        [p lineToPoint:NSMakePoint(m + w * 0.62f, m + w * 0.08f)];
        [p closePath];
        [p fill];
    } else if ([name isEqual:@"star"] || [name isEqual:@"staroff"] || [name isEqual:@"starhalf"]) {
        starPath(p, NSMakePoint(s / 2, s / 2 - s * 0.03f), s * 0.46f);
        if ([name isEqual:@"star"]) {
            [p fill];
        } else {
            [[NSColor colorWithDeviceWhite:1 alpha:0.35f] set];
            [p fill];
            if ([name isEqual:@"starhalf"]) {
                [[NSColor whiteColor] set];
                [NSGraphicsContext saveGraphicsState];
                NSRectClip(NSMakeRect(0, 0, s / 2, s));
                [p fill];
                [NSGraphicsContext restoreGraphicsState];
            }
        }
    } else if ([name isEqual:@"queue"]) {
        int i;
        for (i = 0; i < 3; i++)
            NSRectFill(NSMakeRect(m + w * 0.3f, m + w * (0.12f + i * 0.33f), w * 0.7f, lw));
        [p moveToPoint:NSMakePoint(m, m + w * 0.95f)];
        [p lineToPoint:NSMakePoint(m + w * 0.2f, m + w * 0.8f)];
        [p lineToPoint:NSMakePoint(m, m + w * 0.65f)];
        [p closePath];
        [p fill];
    } else if ([name isEqual:@"more"]) {
        int i;
        for (i = 0; i < 3; i++)
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(m + w * (0.08f + i * 0.34f), s / 2 - w * 0.08f,
                                                               w * 0.16f, w * 0.16f)] fill];
    } else if ([name isEqual:@"vmore"]) {
        int i;
        for (i = 0; i < 3; i++)
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(s / 2 - w * 0.08f, m + w * (0.08f + i * 0.34f),
                                                               w * 0.16f, w * 0.16f)] fill];
    } else if ([name isEqual:@"speaker"]) {
        [p moveToPoint:NSMakePoint(m, m + w * 0.35f)];
        [p lineToPoint:NSMakePoint(m + w * 0.22f, m + w * 0.35f)];
        [p lineToPoint:NSMakePoint(m + w * 0.5f, m + w * 0.1f)];
        [p lineToPoint:NSMakePoint(m + w * 0.5f, m + w * 0.9f)];
        [p lineToPoint:NSMakePoint(m + w * 0.22f, m + w * 0.65f)];
        [p lineToPoint:NSMakePoint(m, m + w * 0.65f)];
        [p closePath];
        [p fill];
        p = [NSBezierPath bezierPath];
        [p setLineWidth:lw];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(m + w * 0.5f, s / 2) radius:w * 0.25f startAngle:-45 endAngle:45];
        [p stroke];
        p = [NSBezierPath bezierPath];
        [p setLineWidth:lw];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(m + w * 0.5f, s / 2) radius:w * 0.45f startAngle:-45 endAngle:45];
        [p stroke];
    } else if ([name isEqual:@"home"]) {
        [p moveToPoint:NSMakePoint(m, m + w * 0.5f)];
        [p lineToPoint:NSMakePoint(s / 2, m + w)];
        [p lineToPoint:NSMakePoint(s - m, m + w * 0.5f)];
        [p moveToPoint:NSMakePoint(m + w * 0.15f, m + w * 0.62f)];
        [p lineToPoint:NSMakePoint(m + w * 0.15f, m)];
        [p lineToPoint:NSMakePoint(m + w * 0.85f, m)];
        [p lineToPoint:NSMakePoint(m + w * 0.85f, m + w * 0.62f)];
        [p appendBezierPathWithRect:NSMakeRect(m + w * 0.40f, m, w * 0.20f, w * 0.32f)];
        [p stroke];
    } else if ([name isEqual:@"library"] || [name isEqual:@"note"]) {
        /* a note in a rounded square (library), or just the note */
        BOOL boxed = [name isEqual:@"library"];
        float k = boxed ? 0.62f : 1.0f, ox = boxed ? m + w * 0.19f : m, oy = boxed ? m + w * 0.19f : m;
        if (boxed)
            [p appendBezierPathWithRoundedRect:NSMakeRect(m, m, w, w) xRadius:w * 0.18f yRadius:w * 0.18f];
        [p stroke];
        p = [NSBezierPath bezierPath];
        [p appendBezierPathWithOvalInRect:NSMakeRect(ox, oy, w * 0.42f * k, w * 0.32f * k)];
        [p fill];
        p = [NSBezierPath bezierPath];
        [p setLineWidth:lw];
        [p moveToPoint:NSMakePoint(ox + w * 0.40f * k, oy + w * 0.16f * k)];
        [p lineToPoint:NSMakePoint(ox + w * 0.40f * k, oy + w * 1.0f * k)];
        [p lineToPoint:NSMakePoint(ox + w * 0.78f * k, oy + w * 0.84f * k)];
        [p stroke];
        if (!boxed) {                               /* standing alone: a faint tile behind */
            [[NSColor colorWithDeviceWhite:1 alpha:0.08f] set];
            NSRectFillUsingOperation(NSMakeRect(0, 0, s, s), NSCompositeDestinationOver);
        }
    } else if ([name isEqual:@"search"]) {
        [p appendBezierPathWithOvalInRect:NSMakeRect(m, m + w * 0.32f, w * 0.68f, w * 0.68f)];
        [p moveToPoint:NSMakePoint(m + w * 0.58f, m + w * 0.42f)];
        [p lineToPoint:NSMakePoint(m + w, m)];
        [p stroke];
    } else if ([name isEqual:@"download"]) {
        [p moveToPoint:NSMakePoint(s / 2, m + w)];
        [p lineToPoint:NSMakePoint(s / 2, m + w * 0.25f)];
        [p moveToPoint:NSMakePoint(m + w * 0.2f, m + w * 0.55f)];
        [p lineToPoint:NSMakePoint(s / 2, m + w * 0.25f)];
        [p lineToPoint:NSMakePoint(m + w * 0.8f, m + w * 0.55f)];
        [p moveToPoint:NSMakePoint(m, m)];
        [p lineToPoint:NSMakePoint(m + w, m)];
        [p stroke];
    } else if ([name isEqual:@"settings"]) {
        int i;
        for (i = 0; i < 8; i++) {                     /* teeth */
            float a = i * M_PI / 4;
            [p moveToPoint:NSMakePoint(s / 2 + w * 0.32f * cosf(a), s / 2 + w * 0.32f * sinf(a))];
            [p lineToPoint:NSMakePoint(s / 2 + w * 0.5f * cosf(a), s / 2 + w * 0.5f * sinf(a))];
        }
        [p appendBezierPathWithOvalInRect:NSMakeRect(s / 2 - w * 0.33f, s / 2 - w * 0.33f, w * 0.66f, w * 0.66f)];
        [p appendBezierPathWithOvalInRect:NSMakeRect(s / 2 - w * 0.13f, s / 2 - w * 0.13f, w * 0.26f, w * 0.26f)];
        [p setLineWidth:lw * 1.2f];
        [p stroke];
    } else if ([name isEqual:@"back"] || [name isEqual:@"chevron"]) {
        BOOL back = [name isEqual:@"back"];
        [p setLineWidth:s * 0.09f];
        [p moveToPoint:NSMakePoint(back ? m + w * 0.68f : m + w * 0.32f, m)];
        [p lineToPoint:NSMakePoint(back ? m + w * 0.25f : m + w * 0.75f, s / 2)];
        [p lineToPoint:NSMakePoint(back ? m + w * 0.68f : m + w * 0.32f, m + w)];
        [p stroke];
    } else if ([name isEqual:@"radio"]) {
        [p appendBezierPathWithOvalInRect:NSMakeRect(s / 2 - w * 0.1f, s / 2 - w * 0.1f, w * 0.2f, w * 0.2f)];
        [p fill];
        p = [NSBezierPath bezierPath];
        [p setLineWidth:lw];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(s / 2, s / 2) radius:w * 0.28f startAngle:-50 endAngle:50];
        [p moveToPoint:NSMakePoint(s / 2 + w * 0.46f * cosf(-60 * M_PI / 180), s / 2 + w * 0.46f * sinf(-60 * M_PI / 180))];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(s / 2, s / 2) radius:w * 0.46f startAngle:-60 endAngle:60];
        [p moveToPoint:NSMakePoint(s / 2 - w * 0.28f * cosf(50 * M_PI / 180), s / 2 + w * 0.28f * sinf(50 * M_PI / 180))];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(s / 2, s / 2) radius:w * 0.28f startAngle:130 endAngle:230];
        [p moveToPoint:NSMakePoint(s / 2 - w * 0.46f * cosf(60 * M_PI / 180), s / 2 + w * 0.46f * sinf(60 * M_PI / 180))];
        [p appendBezierPathWithArcWithCenter:NSMakePoint(s / 2, s / 2) radius:w * 0.46f startAngle:120 endAngle:240];
        [p stroke];
    } else if ([name isEqual:@"flame"]) {
        [[NSColor colorWithDeviceRed:1 green:0.62f blue:0.2f alpha:1] set];
        [p moveToPoint:NSMakePoint(s / 2, m)];
        [p curveToPoint:NSMakePoint(s / 2, m + w) controlPoint1:NSMakePoint(m - w * 0.1f, m + w * 0.1f)
          controlPoint2:NSMakePoint(m + w * 0.2f, m + w * 0.7f)];
        [p curveToPoint:NSMakePoint(s / 2, m) controlPoint1:NSMakePoint(m + w * 0.95f, m + w * 0.6f)
          controlPoint2:NSMakePoint(m + w * 1.1f, m + w * 0.1f)];
        [p fill];
    } else if ([name isEqual:@"close"]) {
        [p setLineWidth:s * 0.08f];
        [p moveToPoint:NSMakePoint(m, m + w * 0.68f)];
        [p lineToPoint:NSMakePoint(s / 2, m + w * 0.32f)];
        [p lineToPoint:NSMakePoint(s - m, m + w * 0.68f)];
        [p stroke];
    } else if ([name isEqual:@"sort"]) {                /* three lines, shorter downwards */
        [p moveToPoint:NSMakePoint(m, m + w * 0.85f)];
        [p lineToPoint:NSMakePoint(m + w, m + w * 0.85f)];
        [p moveToPoint:NSMakePoint(m + w * 0.18f, m + w * 0.5f)];
        [p lineToPoint:NSMakePoint(m + w * 0.82f, m + w * 0.5f)];
        [p moveToPoint:NSMakePoint(m + w * 0.36f, m + w * 0.15f)];
        [p lineToPoint:NSMakePoint(m + w * 0.64f, m + w * 0.15f)];
        [p stroke];
    } else if ([name isEqual:@"playnext"] || [name isEqual:@"upnext"] || [name isEqual:@"addqueue"] ||
               [name isEqual:@"playlistadd"]) {
        /* lines of a list, with an arrow (next: top, up next: middle, queue: bottom) or a + */
        int i;
        float ay = [name isEqual:@"playnext"] ? 0.85f : ([name isEqual:@"upnext"] ? 0.5f : 0.15f);
        for (i = 0; i < 3; i++) {
            [p moveToPoint:NSMakePoint(m + w * 0.38f, m + w * (0.15f + i * 0.35f))];
            [p lineToPoint:NSMakePoint(m + w, m + w * (0.15f + i * 0.35f))];
        }
        if ([name isEqual:@"playlistadd"]) {
            [p moveToPoint:NSMakePoint(m, m + w * 0.85f)];
            [p lineToPoint:NSMakePoint(m + w * 0.26f, m + w * 0.85f)];
            [p moveToPoint:NSMakePoint(m + w * 0.13f, m + w * 0.72f)];
            [p lineToPoint:NSMakePoint(m + w * 0.13f, m + w * 0.98f)];
        } else {
            [p moveToPoint:NSMakePoint(m, m + w * (ay + 0.13f))];
            [p lineToPoint:NSMakePoint(m + w * 0.2f, m + w * ay)];
            [p lineToPoint:NSMakePoint(m, m + w * (ay - 0.13f))];
        }
        [p stroke];
    } else if ([name isEqual:@"person"]) {
        [p appendBezierPathWithOvalInRect:NSMakeRect(m + w * 0.3f, m + w * 0.52f, w * 0.4f, w * 0.4f)];
        [p moveToPoint:NSMakePoint(m + w * 0.08f, m)];
        [p curveToPoint:NSMakePoint(m + w * 0.92f, m) controlPoint1:NSMakePoint(m + w * 0.1f, m + w * 0.5f)
          controlPoint2:NSMakePoint(m + w * 0.9f, m + w * 0.5f)];
        [p stroke];
    } else if ([name isEqual:@"disc"]) {
        [p appendBezierPathWithOvalInRect:NSMakeRect(m, m, w, w)];
        [p appendBezierPathWithOvalInRect:NSMakeRect(m + w * 0.4f, m + w * 0.4f, w * 0.2f, w * 0.2f)];
        [p stroke];
    } else if ([name isEqual:@"check"]) {
        [p moveToPoint:NSMakePoint(m + w * 0.05f, m + w * 0.5f)];
        [p lineToPoint:NSMakePoint(m + w * 0.38f, m + w * 0.15f)];
        [p lineToPoint:NSMakePoint(m + w * 0.95f, m + w * 0.85f)];
        [p stroke];
    } else if ([name isEqual:@"folder"]) {
        [p moveToPoint:NSMakePoint(m, m + w * 0.1f)];
        [p lineToPoint:NSMakePoint(m, m + w * 0.85f)];
        [p lineToPoint:NSMakePoint(m + w * 0.35f, m + w * 0.85f)];
        [p lineToPoint:NSMakePoint(m + w * 0.45f, m + w * 0.72f)];
        [p lineToPoint:NSMakePoint(m + w, m + w * 0.72f)];
        [p lineToPoint:NSMakePoint(m + w, m + w * 0.1f)];
        [p closePath];
        [p stroke];
    } else if ([name isEqual:@"tag"]) {
        [p moveToPoint:NSMakePoint(m, m + w * 0.55f)];
        [p lineToPoint:NSMakePoint(m, m + w)];
        [p lineToPoint:NSMakePoint(m + w * 0.45f, m + w)];
        [p lineToPoint:NSMakePoint(m + w, m + w * 0.45f)];
        [p lineToPoint:NSMakePoint(m + w * 0.55f, m)];
        [p closePath];
        [p appendBezierPathWithOvalInRect:NSMakeRect(m + w * 0.18f, m + w * 0.7f, w * 0.12f, w * 0.12f)];
        [p stroke];
    } else if ([name isEqual:@"plus"] || [name isEqual:@"minus"] || [name isEqual:@"x"]) {
        if ([name isEqual:@"x"]) {
            [p moveToPoint:NSMakePoint(m + w * 0.1f, m + w * 0.1f)];
            [p lineToPoint:NSMakePoint(m + w * 0.9f, m + w * 0.9f)];
            [p moveToPoint:NSMakePoint(m + w * 0.1f, m + w * 0.9f)];
            [p lineToPoint:NSMakePoint(m + w * 0.9f, m + w * 0.1f)];
        } else {
            [p moveToPoint:NSMakePoint(m, m + w / 2)];
            [p lineToPoint:NSMakePoint(m + w, m + w / 2)];
            if ([name isEqual:@"plus"]) {
                [p moveToPoint:NSMakePoint(m + w / 2, m)];
                [p lineToPoint:NSMakePoint(m + w / 2, m + w)];
            }
        }
        [p stroke];
    } else if ([name isEqual:@"dj"]) {                 /* headphones */
        [p appendBezierPathWithArcWithCenter:NSMakePoint(s / 2, m + w * 0.45f) radius:w * 0.45f startAngle:0 endAngle:180];
        [p stroke];
        NSRectFill(NSMakeRect(m, m + w * 0.05f, w * 0.22f, w * 0.42f));
        NSRectFill(NSMakeRect(m + w * 0.78f, m + w * 0.05f, w * 0.22f, w * 0.42f));
    } else if ([name isEqual:@"filter"]) {             /* a funnel */
        [p moveToPoint:NSMakePoint(m, m + w * 0.92f)];
        [p lineToPoint:NSMakePoint(m + w, m + w * 0.92f)];
        [p lineToPoint:NSMakePoint(m + w * 0.6f, m + w * 0.45f)];
        [p lineToPoint:NSMakePoint(m + w * 0.6f, m + w * 0.05f)];
        [p lineToPoint:NSMakePoint(m + w * 0.4f, m + w * 0.18f)];
        [p lineToPoint:NSMakePoint(m + w * 0.4f, m + w * 0.45f)];
        [p closePath];
        [p stroke];
    } else if ([name isEqual:@"grid"]) {
        [p appendBezierPathWithRect:NSMakeRect(m, m, w * 0.4f, w * 0.4f)];
        [p appendBezierPathWithRect:NSMakeRect(m + w * 0.6f, m, w * 0.4f, w * 0.4f)];
        [p appendBezierPathWithRect:NSMakeRect(m, m + w * 0.6f, w * 0.4f, w * 0.4f)];
        [p appendBezierPathWithRect:NSMakeRect(m + w * 0.6f, m + w * 0.6f, w * 0.4f, w * 0.4f)];
        [p stroke];
    } else if ([name isEqual:@"list"]) {
        int i;
        for (i = 0; i < 3; i++) {
            [p moveToPoint:NSMakePoint(m, m + w * (0.15f + i * 0.35f))];
            [p lineToPoint:NSMakePoint(m + w, m + w * (0.15f + i * 0.35f))];
        }
        [p stroke];
    }
    [img unlockFocus];
    return img;
}

static CATextLayer *textLayer(float size, BOOL bold, float alpha)
{
    CATextLayer *t = [CATextLayer layer];
    NSFont *f = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    CGColorRef c = CGColorCreateGenericRGB(1, 1, 1, alpha);
    [t setFont:(CFTypeRef)[f fontName]];
    [t setFontSize:size];
    [t setForegroundColor:c];
    CGColorRelease(c);
    [t setTruncationMode:kCATruncationEnd];
    [t setAnchorPoint:CGPointMake(0, 0)];
    [t setContentsGravity:kCAGravityCenter];     /* no stretching while a frame animates */
    return t;
}

static CALayer *buttonLayer(NSImage *img)
{
    CALayer *l = [CALayer layer];
    [l setContents:(id)SNCGImage(img)];
    [l setAnchorPoint:CGPointMake(0, 0)];
    return l;
}

static void noAnimations(void)
{
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];   /* 10.5 */
}

/* ---- waveform ---- */

/* the shadow under a side x side cover, as a picture 36 px bigger all round, drawn by
 * Quartz once per size (a layer shadow would be drawn through an offscreen buffer by the
 * graphics card every frame, and the Cube's GeForce driver wedges on those) */
static CGImageRef shadowImage(int side)
{
    static CGImageRef img;
    static int made;
    if (side < 8)
        side = 8;
    if (!img || made != side) {
        int n = side + 2 * 36;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef cx = CGBitmapContextCreate(NULL, n, n, 8, n * 4, cs, kCGImageAlphaPremultipliedLast);
        CGColorRef c = CGColorCreateGenericGray(0, 0.65f);
        if (img)
            CGImageRelease(img);
        CGContextSetShadowWithColor(cx, CGSizeMake(0, -8), 18, c);
        CGContextSetRGBFillColor(cx, 0, 0, 0, 1);
        CGContextFillRect(cx, CGRectMake(36, 36, side, side));
        img = CGBitmapContextCreateImage(cx);
        made = side;
        CGColorRelease(c);
        CGContextRelease(cx);
        CGColorSpaceRelease(cs);
    }
    return img;
}

@implementation SNWaveLayer
- (void)dealloc
{
    if (accent)
        CGColorRelease(accent);
    [super dealloc];
}
- (void)setLevels:(NSArray *)db
{
    int i;
    float lo = 0, hi = -100, v;
    nlevels = (int)MIN([db count], 256u);
    /* scale to this track's own range (from a bit under its quiet parts to its peak),
     * so a loud master still shows its shape, as Plexamp's does */
    for (i = 0; i < nlevels; i++) {
        v = [[db objectAtIndex:i] floatValue];
        if (v > hi) hi = v;
    }
    {
        float sorted[256], tmp;
        int j, k;
        for (i = 0; i < nlevels; i++)
            sorted[i] = [[db objectAtIndex:i] floatValue];
        for (j = 1; j < nlevels; j++)                    /* insertion sort, n <= 256 */
            for (k = j; k > 0 && sorted[k - 1] > sorted[k]; k--) {
                tmp = sorted[k]; sorted[k] = sorted[k - 1]; sorted[k - 1] = tmp;
            }
        lo = nlevels ? sorted[nlevels / 10] - 6 : -40;   /* 10th percentile, minus 6 dB */
        if (hi - lo < 12)
            lo = hi - 12;
    }
    for (i = 0; i < nlevels; i++) {
        float h;
        v = [[db objectAtIndex:i] floatValue];
        h = (v - lo) / (hi - lo);
        levels[i] = h < 0.06f ? 0.06f : (h > 1 ? 1 : h);
    }
    [self setNeedsDisplay];
}
- (void)setProgress:(double)p
{
    if (fabs(p - progress) * [self bounds].size.width < 0.5)
        return;
    progress = p;
    [self setNeedsDisplay];
}
- (void)setThin:(BOOL)yn { thin = yn; }
- (void)setPlain:(BOOL)yn { plain = yn; [self setNeedsDisplay]; }
- (void)setAccent:(NSColor *)c
{
    if (accent)
        CGColorRelease(accent);
    accent = c ? cgColor(c, 1) : NULL;
    [self setNeedsDisplay];
}

/* the mirrored, smoothed loudness outline */
- (CGPathRef)outline:(CGRect)b
{
    CGMutablePathRef path = CGPathCreateMutable();
    int i, n = nlevels ? nlevels : 2;
    float mid = b.size.height / 2, half = b.size.height / 2, dx = b.size.width / (n - 1);
    if (plain) {                                         /* a plain bar, 6 px */
        CGPathAddRect(path, NULL, CGRectMake(0, mid - 3, b.size.width, 6));
        return path;
    }
    CGPathMoveToPoint(path, NULL, 0, mid);
    for (i = 0; i < n; i++) {
        float h = nlevels ? levels[i] : 0.1f;
        float hp = i > 0 && nlevels ? levels[i - 1] : h, hn = i + 1 < n && nlevels ? levels[i + 1] : h;
        CGPathAddLineToPoint(path, NULL, i * dx, mid + half * (hp + 2 * h + hn) / 4);
    }
    for (i = n - 1; i >= 0; i--) {
        float h = nlevels ? levels[i] : 0.1f;
        float hp = i > 0 && nlevels ? levels[i - 1] : h, hn = i + 1 < n && nlevels ? levels[i + 1] : h;
        CGPathAddLineToPoint(path, NULL, i * dx, mid - half * (hp + 2 * h + hn) / 4);
    }
    CGPathCloseSubpath(path);
    return path;
}

- (void)drawInContext:(CGContextRef)cx
{
    CGRect b = [self bounds];
    float played = b.size.width * progress;
    CGPathRef path;
    if (thin) {
        CGContextSetRGBFillColor(cx, 0, 0, 0, 0.30);  /* the rest: a dark edge, not a pale stripe */
        CGContextFillRect(cx, b);
        if (accent)
            CGContextSetFillColorWithColor(cx, accent);
        else
            CGContextSetRGBFillColor(cx, 1, 1, 1, 0.85);
        CGContextFillRect(cx, CGRectMake(0, 0, played, b.size.height));
        return;
    }
    path = [self outline:b];
    /* the rest: faint */
    CGContextSaveGState(cx);
    CGContextClipToRect(cx, CGRectMake(played, 0, b.size.width - played, b.size.height));
    CGContextAddPath(cx, path);
    CGContextSetRGBFillColor(cx, 1, 1, 1, 0.22);
    CGContextFillPath(cx);
    CGContextRestoreGState(cx);
    /* played: the accent */
    CGContextSaveGState(cx);
    CGContextClipToRect(cx, CGRectMake(0, 0, played, b.size.height));
    CGContextAddPath(cx, path);
    if (accent)
        CGContextSetFillColorWithColor(cx, accent);
    else
        CGContextSetRGBFillColor(cx, 1, 1, 1, 0.9);
    CGContextFillPath(cx);
    CGContextRestoreGState(cx);
    /* the thin centre line */
    CGContextSetRGBFillColor(cx, 1, 1, 1, 0.35);
    CGContextFillRect(cx, CGRectMake(played, b.size.height / 2 - 0.5f, b.size.width - played, 1));
    CGPathRelease(path);
}
@end

/* ---- Now Playing ---- */

@implementation SNNowPlayingView

- (id)initWithFrame:(NSRect)f target:(id)t
{
    if ((self = [super initWithFrame:f])) {
        CALayer *root = [CALayer layer];
        CGColorRef black = CGColorCreateGenericGray(0, 1), shadeColor = CGColorCreateGenericGray(0, 0.25);
        CGColorRef white = CGColorCreateGenericGray(1, 1), faint = CGColorCreateGenericGray(1, 0.28);
        int i;
        target = t;
        volume = 1;
        playImg = [SNGlyph(@"play", 56) retain];
        pauseImg = [SNGlyph(@"pause", 56) retain];
        starOn = [SNGlyph(@"star", 20) retain];
        starOff = [SNGlyph(@"staroff", 20) retain];
        starHalf = [SNGlyph(@"starhalf", 20) retain];
        [root setBackgroundColor:black];
        [root setMasksToBounds:YES];       /* the aspect-fill backdrop overflows otherwise */
        [self setLayer:root];
        [self setWantsLayer:YES];

        backdrop = [CALayer layer];
        [backdrop setContentsGravity:kCAGravityResizeAspectFill];
        [backdrop setMinificationFilter:kCAFilterLinear];
        [backdrop setMagnificationFilter:kCAFilterLinear];
        [root addSublayer:backdrop];
        shade = [CALayer layer];
        [shade setBackgroundColor:shadeColor];
        [root addSublayer:shade];

        /* the cover's shadow: a picture drawn once (a layer shadow is drawn through an
         * offscreen buffer every frame, and the Cube's GeForce driver wedges on those) */
        artShadow = [CALayer layer];
        [root addSublayer:artShadow];
        art = [CALayer layer];
        [art setContentsGravity:kCAGravityResizeAspect];
        [root addSublayer:art];
        reflection = [CALayer layer];      /* an image of the art upside down, fading (gotArt:) */
        [reflection setContentsGravity:kCAGravityResize];
        [root addSublayer:reflection];

        artist = textLayer(20, NO, 0.92);
        title = textLayer(28, YES, 1);
        album = textLayer(17, NO, 0.6);
        codec = textLayer(13, NO, 0.6);
        rate = textLayer(13, NO, 0.6);
        elapsed = textLayer(13, NO, 0.85);
        total = textLayer(13, NO, 0.85);
        [total setAlignmentMode:kCAAlignmentRight];
        [elapsed setAlignmentMode:kCAAlignmentRight];
        {
            CATextLayer *tl[7] = { artist, title, album, codec, rate, elapsed, total };
            for (i = 0; i < 7; i++)
                [root addSublayer:tl[i]];
        }
        for (i = 0; i < 5; i++) {
            stars[i] = buttonLayer(starOff);
            [root addSublayer:stars[i]];
        }

        wave = [SNWaveLayer layer];
        [wave setNeedsDisplayOnBoundsChange:YES];
        [wave setAnchorPoint:CGPointMake(0, 0)];
        [root addSublayer:wave];

        shuffleBtn = buttonLayer(SNGlyph(@"shuffle", 30));
        prevBtn = buttonLayer(SNGlyph(@"prev", 36));
        playCircle = [CALayer layer];
        [playCircle setAnchorPoint:CGPointMake(0, 0)];
        [playCircle setCornerRadius:36];
        [playCircle setBackgroundColor:faint];
        playBtn = buttonLayer(playImg);
        nextBtn = buttonLayer(SNGlyph(@"next", 36));
        repeatBtn = buttonLayer(SNGlyph(@"repeat", 30));
        [shuffleBtn setOpacity:0.45f];
        [repeatBtn setOpacity:0.45f];

        speaker = buttonLayer(SNGlyph(@"speaker", 26));
        volTrack = [CALayer layer];
        [volTrack setBackgroundColor:faint];
        [volTrack setCornerRadius:2];
        [volTrack setAnchorPoint:CGPointMake(0, 0)];
        volFill = [CALayer layer];
        [volFill setBackgroundColor:white];
        [volFill setCornerRadius:2];
        [volFill setAnchorPoint:CGPointMake(0, 0)];
        volKnob = [CALayer layer];
        [volKnob setBackgroundColor:white];
        [volKnob setCornerRadius:8];
        [volKnob setAnchorPoint:CGPointMake(0, 0)];

        djBtn = buttonLayer(SNGlyph(@"dj", 28));
        [djBtn setOpacity:0.75f];
        [root addSublayer:djBtn];
        djLine = textLayer(12, NO, 0.75f);
        [djLine setAlignmentMode:kCAAlignmentCenter];
        [djLine setWrapped:YES];
        [root addSublayer:djLine];
        backBtn = buttonLayer(SNGlyph(@"skipback:10", 30));
        fwdBtn = buttonLayer(SNGlyph(@"skipfwd:30", 30));
        [backBtn setOpacity:0];
        [fwdBtn setOpacity:0];
        [root addSublayer:backBtn];
        [root addSublayer:fwdBtn];
        skipBack = 10;
        skipFwd = 30;
        moreBtn = buttonLayer(SNGlyph(@"more", 28));
        queueBtn = buttonLayer(SNGlyph(@"queue", 28));
        closeBtn = buttonLayer(SNGlyph(@"close", 30));
        {
            CALayer *bl[13] = { shuffleBtn, prevBtn, playCircle, playBtn, nextBtn, repeatBtn, speaker, volTrack,
                                volFill, volKnob, moreBtn, queueBtn, closeBtn };
            for (i = 0; i < 13; i++)
                [root addSublayer:bl[i]];
        }
        [moreBtn setOpacity:0.75f];
        [queueBtn setOpacity:0.75f];
        [closeBtn setOpacity:0.75f];

        /* the queue: a highlight behind its button, the tabs, the list */
        queueHilite = [CALayer layer];
        [queueHilite setAnchorPoint:CGPointMake(0, 0)];
        [queueHilite setCornerRadius:8];
        [queueHilite setBackgroundColor:faint];
        [queueHilite setOpacity:0];
        [root insertSublayer:queueHilite below:queueBtn];
        {
            NSString *names[3] = { @"BACK TO", @"UP NEXT", @"RELATED" };
            for (i = 0; i < 3; i++) {
                tabs[i] = textLayer(15, YES, 1);
                [tabs[i] setString:names[i]];
                [tabs[i] setAlignmentMode:kCAAlignmentCenter];
                [tabs[i] setOpacity:0];
                [root addSublayer:tabs[i]];
            }
        }
        tabRule = [CALayer layer];
        [tabRule setAnchorPoint:CGPointMake(0, 0)];
        [tabRule setBackgroundColor:faint];
        [tabRule setOpacity:0];
        [root addSublayer:tabRule];
        tabLine = [CALayer layer];
        [tabLine setAnchorPoint:CGPointMake(0, 0)];
        [tabLine setBackgroundColor:white];
        [tabLine setOpacity:0];
        [root addSublayer:tabLine];
        listClip = [CALayer layer];
        [listClip setAnchorPoint:CGPointMake(0, 0)];
        [listClip setMasksToBounds:YES];
        [listClip setHidden:YES];          /* shown and hidden, never faded: a fading group draws offscreen */
        [root addSublayer:listClip];
        listNote = textLayer(15, NO, 0.6);
        [listNote setAlignmentMode:kCAAlignmentCenter];
        [listClip addSublayer:listNote];
        listBar = [[SNScroller alloc] initVertical:YES in:root];
        tab = 1;
        CGColorRelease(black);
        CGColorRelease(shadeColor);
        CGColorRelease(white);
        CGColorRelease(faint);
        [self layoutLayers];
    }
    return self;
}

- (void)dealloc
{
    [artThumb release];
    [playImg release];
    [pauseImg release];
    [starOn release];
    [starOff release];
    [starHalf release];
    [accent release];
    [queueItems release];
    [related release];
    [listBar release];
    {
        int i;
        for (i = 0; i < 11; i++)
            if (rowStars[i])
                CGImageRelease(rowStars[i]);
    }
    [super dealloc];
}

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

/* The text and controls, as one stack from the top down, either left-aligned (beside the
 * art) or centred (under it, and in the queue's column). Gaps shrink in a short window.
 * waveFirst: the order of the queue's column (art, waveform, text...), as Plexamp has it. */
- (void)stackAt:(float)y x:(float)tx width:(float)tw centred:(BOOL)c waveFirst:(BOOL)wf gap:(float)g
{
    float cx = tx + tw / 2, row, wh = wf ? 30 : 56, s, vw, sx;
    /* in the queue's column the text steps back, so the art can be bigger */
    float aH = wf ? 18 : 26, tH = wf ? 24 : 36, alH = wf ? 16 : 22;
    int i;
    NSString *align = c ? kCAAlignmentCenter : kCAAlignmentLeft;
    if (wf) {
        row = y - wh;
        [elapsed setFrame:CGRectMake(tx, row + (wh - 18) / 2, 40, 18)];
        [wave setFrame:CGRectMake(tx + 48, row, tw - 96, wh)];
        [total setFrame:CGRectMake(tx + tw - 44, row + (wh - 18) / 2, 44, 18)];
        y = row - 10 * g;
    }
    [artist setFontSize:wf ? 14 : 20];                   /* animates with the frames */
    [title setFontSize:wf ? 19 : 28];
    [album setFontSize:wf ? 12 : 17];
    [artist setAlignmentMode:align];
    [title setAlignmentMode:align];
    [album setAlignmentMode:align];
    [artist setFrame:CGRectMake(tx, y - aH, tw, aH)];
    [title setFrame:CGRectMake(tx, y - aH - 2 - tH, tw, tH)];
    [album setFrame:CGRectMake(tx, y - aH - 2 - tH - 4 - alH, tw, alH)];
    y -= aH + 2 + tH + 4 + alH + (wf ? 8 : 14) * g;

    /* codec  * * * * *  rate (smaller beside the queue, so the art can be bigger) */
    {
        float st = wf ? 16 : 20, sp = wf ? 18 : 22;
        row = y - st;
        if (c) {
            sx = cx - (4 * sp + st) / 2;
            [codec setAlignmentMode:kCAAlignmentRight];
            [codec setFrame:CGRectMake(sx - 12 - 80, row + (st - 18) / 2 + 1, 80, 18)];
            [rate setFrame:CGRectMake(sx + 4 * sp + st + 10, row + (st - 18) / 2 + 1, 120, 18)];
        } else {
            sx = tx + 58;
            [codec setAlignmentMode:kCAAlignmentLeft];
            [codec setFrame:CGRectMake(tx, row + 1, 56, 18)];
            [rate setFrame:CGRectMake(sx + 110 + 12, row + 1, 120, 18)];
        }
        for (i = 0; i < 5; i++) {
            [stars[i] setFrame:CGRectMake(sx + i * sp, row, st, st)];
            [stars[i] setHidden:hideCodec];
        }
        [codec setHidden:hideCodec];
        [rate setHidden:hideCodec];
        y = row - (wf ? 10 : 26) * g;
    }

    if (!wf) {
        row = y - wh;
        [elapsed setFrame:CGRectMake(tx, row + 19, 40, 18)];
        [wave setFrame:CGRectMake(tx + 48, row, tw - 96, wh)];
        [total setFrame:CGRectMake(tx + tw - 44, row + 19, 44, 18)];
        y = row - 22 * g;
    }

    /* shuffle  |<  ( > )  >|  repeat: k scales them down beside the queue */
    {
        float k = wf ? 0.7f : 1, pc = 72 * k, pb = 56 * k, nb = 36 * k, sb = 30 * k;
        s = (tw - 2 * pc - 60) / 4;
        s = s > 30 * k ? 30 * k : (s < 10 ? 10 : s);
        row = y - pc;
        [playCircle setFrame:CGRectMake(cx - pc / 2, row, pc, pc)];
        [playCircle setCornerRadius:pc / 2];
        [playBtn setFrame:CGRectMake(cx - pb / 2, row + (pc - pb) / 2, pb, pb)];
        [prevBtn setFrame:CGRectMake(cx - pc / 2 - s - nb, row + (pc - nb) / 2, nb, nb)];
        [nextBtn setFrame:CGRectMake(cx + pc / 2 + s, row + (pc - nb) / 2, nb, nb)];
        [shuffleBtn setFrame:CGRectMake(cx - pc / 2 - s - nb - s - sb, row + (pc - sb) / 2, sb, sb)];
        [repeatBtn setFrame:CGRectMake(cx + pc / 2 + s + nb + s, row + (pc - sb) / 2, sb, sb)];
        y = row - (wf ? 8 : 22) * g;

        /* volume */
        vw = tw - 60 < (wf ? 200 : 266) ? tw - 60 : (wf ? 200 : 266);
        row = y - 20 * k;
        sx = cx - (vw + 34 * k) / 2;
        [speaker setFrame:CGRectMake(sx, row + 10 * k - 13 * k, 26 * k, 26 * k)];
        [volTrack setFrame:CGRectMake(sx + 34 * k, row + 10 * k - 2, vw, 4)];
        [volFill setFrame:CGRectMake(sx + 34 * k, row + 10 * k - 2, vw * volume, 4)];
        [volKnob setFrame:CGRectMake(sx + 34 * k + vw * volume - 8 * k, row + 10 * k - 8 * k, 16 * k, 16 * k)];
        [volKnob setCornerRadius:8 * k];
        [speaker setHidden:hideVolume];
        [volTrack setHidden:hideVolume];
        [volFill setHidden:hideVolume];
        [volKnob setHidden:hideVolume];
        y = row - (wf ? 14 : 46) * g;

        /* DJ  more  queue  collapse: a row of their own, the DJ's line under it */
        row = y - 30 * k;
        [djBtn setFrame:CGRectMake(cx - 113 * k, row + k, 28 * k, 28 * k)];
        [moreBtn setFrame:CGRectMake(cx - 47 * k, row + k, 28 * k, 28 * k)];
        [queueBtn setFrame:CGRectMake(cx + 19 * k, row + k, 28 * k, 28 * k)];
        [queueHilite setFrame:CGRectMake(cx + 12 * k, row - 6 * k, 42 * k, 42 * k)];
        [queueHilite setCornerRadius:8 * k];
        [closeBtn setFrame:CGRectMake(cx + 85 * k, row, 30 * k, 30 * k)];
        [backBtn setFrame:CGRectMake(cx - 179 * k, row, 30 * k, 30 * k)];
        [fwdBtn setFrame:CGRectMake(cx + 151 * k, row, 30 * k, 30 * k)];
        [djLine setFrame:CGRectMake(tx, row - 52, tw, 48)];     /* up to three lines */
    }
}

/* stack heights without gaps, and the gaps at full size */
#define STACK_FIXED      334.0f
#define STACK_GAPS       136.0f
#define QSTACK_FIXED     250.0f
#define QSTACK_GAPS       50.0f
/* to the bottom of the icon row exactly: text 90, stars 20, wave 56, buttons 72, volume 20,
 * icons 29; the gaps 14 26 22 22 46 (x g). Beside the queue: 195 and 50. */
#define STACK_TEXT       280.0f
#define STACK_SPACE      130.0f
#define QSTACK_TEXT      195.0f
#define QSTACK_SPACE      50.0f

static float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }

/* Art on the left, the column of text and controls on the right (art on top in a tall,
 * narrow window). With the queue up: the art and controls in a column on the left, the
 * list on the right. Sizes follow the window, so the 10-foot mode later is this view,
 * full screen. */
- (void)layoutAnimated:(BOOL)anim
{
    CGRect b = NSRectToCGRect([self bounds]);
    float W = b.size.width, H = b.size.height, pad = MAX(24, W * 0.04f), side, x, y, tx, tw, top, g, stackH;
    BOOL wide = W > H * 1.15f;
    float shown = queueShown ? 1 : 0;
    int i;
    [CATransaction begin];
    if (anim)
        [CATransaction setValue:[NSNumber numberWithFloat:0.4f] forKey:kCATransactionAnimationDuration];
    else
        noAnimations();
    [backdrop setFrame:b];
    [shade setFrame:b];
    if (queueShown) {
        /* the left column runs from the tabs' top to the list's bottom: the art takes what
         * the controls under it leave, and the column is as wide as the art */
        float colTop = H - pad * 0.6f, colBot = pad * 0.4f, lx, lw, ruleY, L;
        g = 1;
        stackH = QSTACK_TEXT + QSTACK_SPACE * g;
        side = colTop - colBot - stackH - 18 * g;
        L = side + pad * 1.4f;                           /* art plus a margin each side */
        if (L < 300)
            L = 300;
        if (W - L < 360) {                               /* the list keeps a usable width */
            L = MAX(300, W - 360);
            side = MIN(side, L - pad * 1.4f);
        }
        if (side < 110)
            side = 110;
        tx = pad * 0.7f;
        tw = L - tx - pad * 0.3f;
        top = colTop;
        [art setFrame:CGRectMake(tx + (tw - side) / 2, top - side, side, side)];
        [artShadow setFrame:CGRectInset(CGRectMake(tx + (tw - side) / 2, top - side, side, side), -36, -36)];
        [artShadow setContents:(id)shadowImage((int)side)];
        [reflection setFrame:CGRectMake(tx + (tw - side) / 2, top - side - side * 0.30f - 2, side, side * 0.30f)];
        [self stackAt:top - side - 18 * g x:tx width:tw centred:YES waveFirst:YES gap:g];

        lx = queueAlone ? pad * 0.7f : L + pad * 0.4f;  /* Side by Side off: the list takes the window */
        lw = W - lx - pad * 0.7f;
        ruleY = H - pad * 0.6f - 34;
        for (i = 0; i < 3; i++)
            [tabs[i] setFrame:CGRectMake(lx + i * lw / 3, ruleY + 10, lw / 3, 22)];
        [tabRule setFrame:CGRectMake(lx, ruleY, lw, 1)];
        [tabLine setFrame:CGRectMake(lx + tab * lw / 3 + 16, ruleY - 1, lw / 3 - 32, 3)];
        listRect = NSMakeRect(lx, colBot, lw, ruleY - 6 - colBot);
        if (queueAlone) {                                /* the queue and close buttons get a strip of their own */
            listRect.origin.y += 44;
            listRect.size.height -= 44;
            [queueBtn setFrame:CGRectMake(W / 2 - 40, colBot + 6, 28, 28)];
            [queueHilite setFrame:CGRectMake(W / 2 - 47, colBot - 1, 42, 42)];
            [closeBtn setFrame:CGRectMake(W / 2 + 14, colBot + 5, 30, 30)];
        }
        [listClip setFrame:NSRectToCGRect(listRect)];
    } else if (wide) {
        /* the art with the same margin left, above and below; the column beside it from
         * the artist's name at the art's top to the icon row at its bottom */
        float m = pad, gapX = pad, need = 300;
        side = H - 2 * m;
        if (W - 2 * m - gapX - side < need) {          /* narrow: the art gives way, centred */
            side = MAX(160, W - 2 * m - gapX - need);
            m = (H - side) / 2;
        }
        x = MIN(m, pad * 1.6f);
        y = (H - side) / 2;
        tx = x + side + gapX;
        tw = W - tx - x;
        g = clampf((side + 3 - STACK_TEXT) / STACK_SPACE, 0.35f, 5);
        stackH = STACK_TEXT + STACK_SPACE * g;
        top = y + side + 3;                             /* the name's letters level with the art's top */
        if (stackH > side + 3)                          /* too short for the controls: centre them on it */
            top = y + side / 2 + stackH / 2;
        [art setFrame:CGRectMake(x, y, side, side)];
        [artShadow setFrame:CGRectInset(CGRectMake(x, y, side, side), -36, -36)];
        [artShadow setContents:(id)shadowImage((int)side)];
        [reflection setFrame:CGRectMake(x, y - side * 0.30f - 2, side, side * 0.30f)];
        [self stackAt:top x:tx width:tw centred:NO waveFirst:NO gap:g];
    } else {
        g = 1;
        stackH = STACK_FIXED + STACK_GAPS;
        side = clampf(H - stackH - pad * 2.2f, 120, W * 0.6f);
        if (side == 120)
            g = clampf((H - pad * 2.2f - 120 - STACK_FIXED) / STACK_GAPS, 0.35f, 1);
        x = (W - side) / 2;
        y = H - side - pad;
        [art setFrame:CGRectMake(x, y, side, side)];
        [artShadow setFrame:CGRectInset(CGRectMake(x, y, side, side), -36, -36)];
        [artShadow setContents:(id)shadowImage((int)side)];
        [reflection setFrame:CGRectMake(x, y - side * 0.30f - 2, side, side * 0.30f)];
        [self stackAt:y - pad * 0.6f x:pad width:W - 2 * pad centred:YES waveFirst:NO gap:g];
    }
    {   /* Side by Side off: the queue alone, the player's column out of sight */
        CALayer *col[] = { art, reflection, artist, title, album, codec, rate, elapsed, total, wave, shuffleBtn, prevBtn,
                           playCircle, playBtn, nextBtn, repeatBtn, speaker, volTrack, volFill, volKnob, djBtn, djLine,
                           moreBtn, backBtn, fwdBtn, stars[0], stars[1], stars[2], stars[3], stars[4] };
        int c;
        for (c = 0; c < (int)(sizeof col / sizeof col[0]); c++)
            [col[c] setHidden:queueShown && queueAlone];
        if (!(queueShown && queueAlone)) {               /* the Player settings' own hiding again */
            CALayer *cr[] = { codec, rate, stars[0], stars[1], stars[2], stars[3], stars[4] },
                    *vol[] = { speaker, volTrack, volFill, volKnob };
            for (c = 0; c < 7; c++)
                [cr[c] setHidden:hideCodec];
            for (c = 0; c < 4; c++)
                [vol[c] setHidden:hideVolume];
        }
    }
    /* what belongs to one mode or the other */
    [reflection setOpacity:queueShown || !wide ? 0 : 1];
    [artShadow setHidden:queueAlone && queueShown];
    [queueHilite setOpacity:shown];
    [queueBtn setOpacity:queueShown ? 1.0f : 0.75f];
    for (i = 0; i < 3; i++)
        [tabs[i] setOpacity:queueShown ? (i == tab ? 1.0f : 0.5f) : 0];
    [tabRule setOpacity:shown];
    [tabLine setOpacity:shown];
    [listClip setHidden:!queueShown];
    if (!queueShown)
        [listBar setFrame:CGRectZero total:0 visible:0 offset:0];
    [CATransaction commit];
    if (queueShown)
        [self reloadRows];
    SNKick(self);
}

- (void)layoutLayers { [self layoutAnimated:NO]; }

- (void)setFrameSize:(NSSize)s
{
    [super setFrameSize:s];
    [self layoutLayers];
}

/* The art's bottom 30%, upside down, from 30% opacity fading to nothing. */
static NSImage *reflectionOf(NSImage *img)
{
    NSSize s = [img size];
    float h = s.height * 0.30f;
    NSImage *r = [[[NSImage alloc] initWithSize:NSMakeSize(s.width, h)] autorelease];
    NSAffineTransform *t = [NSAffineTransform transform];
    int i;
    [r lockFocus];
    [t translateXBy:0 yBy:h];
    [t scaleXBy:1 yBy:-1];
    [t concat];
    [img drawInRect:NSMakeRect(0, 0, s.width, h) fromRect:NSMakeRect(0, 0, s.width, h)
          operation:NSCompositeCopy fraction:1.0];
    [t invert];
    [t concat];
    for (i = 0; i < (int)h; i++) {                  /* keep this much of each row */
        float a = 0.30f * (float)i / h;              /* the top row, next to the art: 0.30 */
        [[NSColor colorWithDeviceWhite:0 alpha:a] set];
        NSRectFillUsingOperation(NSMakeRect(0, i, s.width, 1), NSCompositeDestinationIn);
    }
    [r unlockFocus];
    return r;
}

- (void)applyAccent
{
    CGColorRef c = cgColor(accent, 1), soft = cgColor(accent, 0.32f);
    [wave setAccent:accent];
    [volFill setBackgroundColor:c];
    [playCircle setBackgroundColor:soft];
    CGColorRelease(c);
    CGColorRelease(soft);
}

- (void)gotArt:(NSImage *)img
{
    /* contents changes crossfade on their own (an implicit CA animation) */
    [art setContents:(id)SNCGImage(img)];
    [reflection setContents:(id)SNCGImage(reflectionOf(img))];
    [accent release];
    accent = [[SNArt accentColorOf:img] retain];
    [self applyAccent];
    SNKick(self);
}

- (void)gotBackdrop:(NSImage *)img
{
    [CATransaction begin];
    [CATransaction setValue:[NSNumber numberWithFloat:0.8f] forKey:kCATransactionAnimationDuration];
    SNApplyBackdrop(backdrop, img);
    [CATransaction commit];
    SNKick(self);
}

- (void)setLevels:(NSArray *)levels { [wave setLevels:levels]; }

- (void)setOptions:(NSDictionary *)o
{
    int b = [[o objectForKey:@"back"] intValue], f = [[o objectForKey:@"forward"] intValue];
    hideCodec = ![[o objectForKey:@"codecRating"] boolValue];
    hideVolume = ![[o objectForKey:@"volume"] boolValue];
    hideYear = ![[o objectForKey:@"year"] boolValue];
    queueAlone = [o objectForKey:@"sideBySide"] && ![[o objectForKey:@"sideBySide"] boolValue];
    [wave setPlain:[[o objectForKey:@"plainSeek"] boolValue]];
    skipShown = [[o objectForKey:@"skip"] boolValue];
    if (b > 0 && b != skipBack) {
        skipBack = b;
        [backBtn setContents:(id)SNCGImage(SNGlyph([NSString stringWithFormat:@"skipback:%d", b], 30))];
    }
    if (f > 0 && f != skipFwd) {
        skipFwd = f;
        [fwdBtn setContents:(id)SNCGImage(SNGlyph([NSString stringWithFormat:@"skipfwd:%d", f], 30))];
    }
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    [backBtn setOpacity:skipShown ? 0.75f : 0];
    [fwdBtn setOpacity:skipShown ? 0.75f : 0];
    [CATransaction commit];
    [self layoutLayers];
}

- (int)artPixelWidth { return [art contents] ? (int)CGImageGetWidth((CGImageRef)[art contents]) : 0; }

/* After the screen saver or sleep: the graphics card may have let go of the pictures;
 * make them again (new images mean new textures). */
- (void)refreshArt
{
    NSImage *img;
    if (!artThumb)
        return;
    if ((img = [[SNArt shared] image:artThumb size:600 for:self selector:@selector(gotArt:)]))
        [self gotArt:img];
    if ((img = [[SNArt shared] backdrop:artThumb for:self selector:@selector(gotBackdrop:)]))
        [self gotBackdrop:img];
    if (queueShown)
        [self reloadRows];
}

- (void)showTrack:(PKTrack *)t
{
    NSString *thumb = [t parentThumb] ? [t parentThumb] : [t thumb];
    NSImage *img;
    NSString *alb = [t parentTitle] ? [t parentTitle] : @"";
    int year = [t integer:@"parentYear"] ? (int)[t integer:@"parentYear"] : [t year];
    [artist setString:[t grandparentTitle] ? [t grandparentTitle] : @""];
    [title setString:[t title] ? [t title] : @""];
    [album setString:year && !hideYear ? [NSString stringWithFormat:@"%@ (%d)", alb, year] : alb];
    [codec setString:[t codec] ? [[t codec] uppercaseString] : @""];
    [rate setString:[t sampleRate] ? [NSString stringWithFormat:@"%g%@", [t sampleRate] / 1000.0,
                                      [t bitDepth] ? [NSString stringWithFormat:@" / %d", [t bitDepth]] : @""] : @""];
    [self setRating:[t userRating]];
    if (thumb && ![thumb isEqual:artThumb]) {
        [artThumb release];
        artThumb = [thumb copy];
        if ((img = [[SNArt shared] image:thumb size:600 for:self selector:@selector(gotArt:)]))
            [self gotArt:img];
        if ((img = [[SNArt shared] backdrop:thumb for:self selector:@selector(gotBackdrop:)]))
            [self gotBackdrop:img];
    }
    SNKick(self);
}

- (void)setRating:(int)r
{
    int i;
    rating = r;
    [CATransaction begin];
    noAnimations();
    for (i = 0; i < 5; i++)
        [stars[i] setContents:(id)SNCGImage(r >= (i + 1) * 2 ? starOn : (r == i * 2 + 1 ? starHalf : starOff))];
    [CATransaction commit];
    SNKick(self);
}

- (void)setShuffle:(BOOL)s repeat:(BOOL)r
{
    shuffleOn = s;
    repeatOn = r;
    [shuffleBtn setOpacity:s ? 1.0f : 0.4f];
    [repeatBtn setOpacity:r ? 1.0f : 0.4f];
    SNKick(self);
}

- (void)setVolume:(float)v
{
    volume = v < 0 ? 0 : (v > 1 ? 1 : v);
    [self layoutLayers];
}

- (void)showStatus:(const sa_status *)st duration:(double)d
{
    BOOL nowPlaying = st->state == SA_PLAYING;
    [CATransaction begin];
    noAnimations();
    [wave setProgress:d > 0 ? st->position / d : 0];
    [elapsed setString:mmss(st->position)];
    [total setString:d > 0 ? mmss(d) : @""];
    if (nowPlaying != playing) {
        playing = nowPlaying;
        [playBtn setContents:(id)SNCGImage(playing ? pauseImg : playImg)];
    }
    [CATransaction commit];
    SNKick(self);
}


/* ---- the queue list ---- */

#define ROW_H 62.0f

- (BOOL)queueShown { return queueShown; }
- (int)queueTab { return tab; }

- (void)setQueueShown:(BOOL)yn
{
    if (yn == queueShown)
        return;
    queueShown = yn;
    scroll = 0;
    [self layoutAnimated:YES];
    if (yn && tab == 2 && !relatedLoaded)
        [target relatedWanted];
}

- (void)setQueueTab:(int)t
{
    if (t < 0 || t > 2)
        return;
    tab = t;
    scroll = 0;
    if (queueShown) {
        CGRect r = [tabLine frame];
        float lw = [tabRule frame].size.width;
        int i;
        r.origin.x = [tabRule frame].origin.x + tab * lw / 3 + 16;
        [tabLine setFrame:r];                          /* slides across (implicit animation) */
        for (i = 0; i < 3; i++)
            [tabs[i] setOpacity:i == tab ? 1.0f : 0.5f];
        [self reloadRows];
    }
    if (tab == 2 && !relatedLoaded)
        [target relatedWanted];
}

- (void)setQueue:(NSArray *)items current:(int)index
{
    [queueItems autorelease];
    queueItems = [items retain];
    queueCurrent = index;
    if (queueShown && tab != 2)
        [self reloadRows];
}

- (void)setRelated:(NSArray *)tracks
{
    [related autorelease];
    related = [tracks retain];
    relatedLoaded = tracks != nil;
    if (queueShown && tab == 2) {
        scroll = 0;
        [self reloadRows];
    }
}

/* the tracks of the tab showing: Back To is newest first */
- (NSArray *)rowItems
{
    int n = (int)[queueItems count], i;
    if (tab == 2)
        return related;
    if (tab == 1)
        return queueCurrent + 1 < n ? [queueItems subarrayWithRange:NSMakeRange(queueCurrent + 1, n - queueCurrent - 1)]
                                    : [NSArray array];
    {
        NSMutableArray *back = [NSMutableArray array];
        for (i = (queueCurrent < n ? queueCurrent : n) - 1; i >= 0; i--)
            [back addObject:[queueItems objectAtIndex:i]];
        return back;
    }
}

- (CGImageRef)starsFor:(int)r
{
    if (r < 0 || r > 10)
        r = 0;
    if (!rowStars[r]) {
        NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(64, 12)] autorelease];
        int i;
        [img lockFocus];
        for (i = 0; i < 5; i++) {
            NSBezierPath *p = [NSBezierPath bezierPath];
            starPath(p, NSMakePoint(6 + i * 13, 5.6f), 5.6f);
            [[NSColor colorWithDeviceWhite:1 alpha:r >= (i + 1) * 2 ? 0.8f : (r == i * 2 + 1 ? 0.55f : 0.22f)] set];
            [p fill];
        }
        [img unlockFocus];
        rowStars[r] = CGImageRetain(SNCGImage(img));
    }
    return rowStars[r];
}

- (void)gotRowArt:(NSImage *)img
{
    if (queueShown)
        [self reloadRows];
}

/* Lays the pool of rows over the tracks in view. */
- (void)reloadRows
{
    NSArray *items = [self rowItems];
    int n = (int)[items count], first, i, need;
    float h = listRect.size.height, w = listRect.size.width, maxScroll = n * ROW_H - h;
    NSDictionary *subAttrs = [NSDictionary dictionaryWithObject:[NSFont systemFontOfSize:13] forKey:NSFontAttributeName];
    if (scroll > maxScroll)
        scroll = maxScroll;
    if (scroll < 0)
        scroll = 0;
    first = (int)(scroll / ROW_H);
    need = (int)(h / ROW_H) + 2;
    if (need > SN_MAXROWS)
        need = SN_MAXROWS;
    [CATransaction begin];
    noAnimations();
    while (nrows < need) {                               /* grow the pool */
        SNRow *r = &rows[nrows++];
        r->box = [CALayer layer];
        [r->box setAnchorPoint:CGPointMake(0, 0)];
        r->thumb = [CALayer layer];
        [r->thumb setAnchorPoint:CGPointMake(0, 0)];
        [r->thumb setContentsGravity:kCAGravityResizeAspectFill];
        [r->thumb setMasksToBounds:YES];
        r->title = textLayer(15, NO, 1);
        r->sub = textLayer(13, NO, 0.6f);
        r->stars = [CALayer layer];
        [r->stars setAnchorPoint:CGPointMake(0, 0)];
        r->dots = buttonLayer(SNGlyph(@"vmore", 24));
        [r->dots setOpacity:0.6f];
        [r->box addSublayer:r->thumb];
        [r->box addSublayer:r->title];
        [r->box addSublayer:r->sub];
        [r->box addSublayer:r->stars];
        [r->box addSublayer:r->dots];
        [listClip addSublayer:r->box];
    }
    for (i = 0; i < nrows; i++) {
        SNRow *r = &rows[i];
        int k = first + i;
        PKTrack *t = k < n ? [items objectAtIndex:k] : nil;
        NSString *thumb, *by;
        NSImage *img;
        float sw;
        r->track = t;
        [r->box setHidden:t == nil];
        if (!t)
            continue;
        [r->box setFrame:CGRectMake(0, h - (k + 1) * ROW_H + scroll, w, ROW_H)];
        [r->thumb setFrame:CGRectMake(0, 7, 48, 48)];
        [r->title setFrame:CGRectMake(62, 31, w - 62 - 36, 20)];
        by = [t grandparentTitle] ? [t grandparentTitle] : ([t parentTitle] ? [t parentTitle] : @"");
        sw = [by sizeWithAttributes:subAttrs].width + 6;
        if (sw > w - 62 - 36 - 76)
            sw = w - 62 - 36 - 76;
        [r->sub setFrame:CGRectMake(62, 11, sw, 18)];
        [r->stars setFrame:CGRectMake(62 + sw + 8, 14, 64, 12)];
        [r->dots setFrame:CGRectMake(w - 28, 19, 24, 24)];
        [r->title setString:[t title] ? [t title] : @""];
        [r->sub setString:by];
        [r->stars setContents:(id)[self starsFor:[t userRating]]];
        [r->stars setHidden:[t userRating] <= 0];
        thumb = [t parentThumb] ? [t parentThumb] : [t thumb];
        img = thumb ? [[SNArt shared] image:thumb size:96 for:self selector:@selector(gotRowArt:)] : nil;
        [r->thumb setContents:img ? (id)SNCGImage(img) : nil];
    }
    /* nothing to list */
    [listNote setHidden:n > 0];
    if (!n) {
        [listNote setFrame:CGRectMake(0, h - 60, w, 22)];
        [listNote setString:tab == 0 ? @"Nothing played yet"
                         : tab == 1 ? @"Nothing up next"
                         : !relatedLoaded ? @"Finding sonically similar tracks\u2026"
                         : @"No sonically similar tracks (this library may not have sonic analysis)"];
    }
    /* the scroll bar, just right of the list */
    [listBar setFrame:CGRectMake(NSMaxX(listRect) + 3, listRect.origin.y, 10, h) total:n * ROW_H visible:h offset:scroll];
    [CATransaction commit];
    SNKick(self);
}

- (void)scrollWheel:(NSEvent *)e
{
    if (!queueShown)
        return;
    scroll -= [e deltaY] * ROW_H / 2.5f;
    [self reloadRows];
}

/* the row under a point in the view, or NULL */
- (SNRow *)rowAt:(CGPoint)cp
{
    int i;
    CGPoint lp;
    if (!queueShown || !NSPointInRect(NSPointFromCGPoint(cp), listRect))
        return NULL;
    lp = CGPointMake(cp.x - listRect.origin.x, cp.y - listRect.origin.y);
    for (i = 0; i < nrows; i++)
        if (rows[i].track && ![rows[i].box isHidden] && CGRectContainsPoint([rows[i].box frame], lp))
            return &rows[i];
    return NULL;
}

- (void)rightMouseDown:(NSEvent *)e
{
    SNRow *r = [self rowAt:NSPointToCGPoint([self convertPoint:[e locationInWindow] fromView:nil])];
    if (r)
        [target queueTrackMenu:r->track tab:tab event:e];
}

- (BOOL)queueMouseDown:(NSEvent *)e at:(CGPoint)cp
{
    SNRow *r;
    int i;
    if (!queueShown)
        return NO;
    for (i = 0; i < 3; i++)
        if (CGRectContainsPoint(CGRectInset([tabs[i] frame], 0, -8), cp)) {
            [self setQueueTab:i];
            return YES;
        }
    if ([listBar hit:cp]) {
        scroll = [listBar mouseDown:cp];
        [self reloadRows];
        return YES;
    }
    if (!(r = [self rowAt:cp]))
        return NSPointInRect(NSPointFromCGPoint(cp), listRect);
    if (cp.x - listRect.origin.x > listRect.size.width - 36 || ([e modifierFlags] & NSControlKeyMask))
        [target queueTrackMenu:r->track tab:tab event:e];
    else if ([e clickCount] == 2)
        [target queueTrackActivated:r->track tab:tab];
    return YES;
}

- (void)setDJ:(NSString *)name line:(NSString *)line
{
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    [djBtn setOpacity:name ? 1.0f : 0.75f];
    [djBtn setBackgroundColor:NULL];
    [djLine setString:name ? ([line length] ? [NSString stringWithFormat:@"%@: %@", name, line]
                                            : [NSString stringWithFormat:@"%@ is spinning", name]) : @""];
    [CATransaction commit];
    SNKick(self);
}

- (void)volumeAt:(CGPoint)cp
{
    float v = (cp.x - [volTrack frame].origin.x) / [volTrack frame].size.width;
    [self setVolume:v];
    [target setVolumeLevel:volume];
}

- (void)mouseDown:(NSEvent *)e
{
    CGPoint cp = NSPointToCGPoint([self convertPoint:[e locationInWindow] fromView:nil]);
    int i;
    draggingVolume = NO;
    if ([self queueMouseDown:e at:cp])
        return;
    if (CGRectContainsPoint([playCircle frame], cp))
        [target playPause:self];
    else if (CGRectContainsPoint(CGRectInset([prevBtn frame], -6, -6), cp))
        [target previous:self];
    else if (CGRectContainsPoint(CGRectInset([nextBtn frame], -6, -6), cp))
        [target next:self];
    else if (CGRectContainsPoint(CGRectInset([shuffleBtn frame], -6, -6), cp))
        [target toggleShuffleButton:self];
    else if (CGRectContainsPoint(CGRectInset([repeatBtn frame], -6, -6), cp))
        [target toggleRepeatButton:self];
    else if (CGRectContainsPoint(CGRectInset([closeBtn frame], -6, -6), cp))
        [target toggleNowPlaying:self];
    else if (skipShown && CGRectContainsPoint(CGRectInset([backBtn frame], -6, -6), cp))
        [target skipBy:-skipBack];
    else if (skipShown && CGRectContainsPoint(CGRectInset([fwdBtn frame], -6, -6), cp))
        [target skipBy:skipFwd];
    else if (CGRectContainsPoint(CGRectInset([queueBtn frame], -6, -6), cp))
        [target toggleQueuePanel:self];
    else if (CGRectContainsPoint(CGRectInset([djBtn frame], -6, -6), cp))
        [target showDJMenu:e];
    else if (CGRectContainsPoint(CGRectInset([moreBtn frame], -6, -6), cp))
        [target showMoreMenu:e];
    else if (!hideVolume && CGRectContainsPoint(CGRectInset([volTrack frame], -10, -10), cp)) {
        draggingVolume = YES;
        [self volumeAt:cp];
    } else if (CGRectContainsPoint(CGRectInset([wave frame], 0, -8), cp))
        [target seekToFraction:(cp.x - [wave frame].origin.x) / [wave frame].size.width];
    else {
        for (i = 0; i < 5 && !hideCodec; i++)
            if (CGRectContainsPoint(CGRectInset([stars[i] frame], -1, -4), cp)) {
                int want = (i + 1) * 2;
                [target rateCurrent:want == rating ? -1 : want];   /* the same star again clears */
                return;
            }
        if (!([[self window] styleMask] & NSTitledWindowMask))   /* an empty spot: move the window */
            SNDragWindow(self, e);
    }
}

- (void)mouseDragged:(NSEvent *)e
{
    CGPoint cp = NSPointToCGPoint([self convertPoint:[e locationInWindow] fromView:nil]);
    if ([listBar dragging]) {
        scroll = [listBar mouseDragged:cp];
        [self reloadRows];
    } else if (draggingVolume)
        [self volumeAt:cp];
}

- (void)mouseUp:(NSEvent *)e
{
    [listBar mouseUp];
}
@end

/* ---- the bar along the bottom ---- */

@implementation SNNowBar

- (id)initWithFrame:(NSRect)f target:(id)t
{
    if ((self = [super initWithFrame:f])) {
        CALayer *root = [CALayer layer];
        CGColorRef dark = CGColorCreateGenericGray(0.08, 1), shadeColor = CGColorCreateGenericGray(0, 0.45);
        target = t;
        playImg = [SNGlyph(@"play", 40) retain];
        pauseImg = [SNGlyph(@"pause", 40) retain];
        [root setBackgroundColor:dark];
        [root setMasksToBounds:YES];
        [self setLayer:root];
        [self setWantsLayer:YES];
        backdrop = [CALayer layer];
        [backdrop setContentsGravity:kCAGravityResizeAspectFill];
        [root addSublayer:backdrop];
        shade = [CALayer layer];
        [shade setBackgroundColor:shadeColor];
        [root addSublayer:shade];
        art = [CALayer layer];
        [art setContentsGravity:kCAGravityResizeAspect];
        [root addSublayer:art];
        title = textLayer(14, YES, 1);
        detail = textLayer(12, NO, 0.7);
        time = textLayer(11, NO, 0.6);
        [time setAlignmentMode:kCAAlignmentRight];
        [root addSublayer:title];
        [root addSublayer:detail];
        [root addSublayer:time];
        line = [SNWaveLayer layer];
        [line setThin:YES];
        [line setNeedsDisplayOnBoundsChange:YES];
        [line setAnchorPoint:CGPointMake(0, 0)];
        [root addSublayer:line];
        prevBtn = buttonLayer(SNGlyph(@"prev", 30));
        playBtn = buttonLayer(playImg);
        nextBtn = buttonLayer(SNGlyph(@"next", 30));
        [root addSublayer:prevBtn];
        [root addSublayer:playBtn];
        [root addSublayer:nextBtn];
        CGColorRelease(dark);
        CGColorRelease(shadeColor);
        [self layoutLayers];
    }
    return self;
}

- (void)dealloc
{
    [artThumb release];
    [playImg release];
    [pauseImg release];
    [super dealloc];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)layoutLayers
{
    CGRect b = NSRectToCGRect([self bounds]);
    float h = b.size.height, cx = b.size.width / 2;
    [CATransaction begin];
    noAnimations();
    [backdrop setFrame:b];
    [shade setFrame:b];
    [art setFrame:CGRectMake(10, 8, h - 16, h - 16)];
    [title setFrame:CGRectMake(h + 6, h / 2 + 2, cx - 120 - h, 20)];
    [detail setFrame:CGRectMake(h + 6, h / 2 - 18, cx - 120 - h, 18)];
    [prevBtn setFrame:CGRectMake(cx - 70, (h - 30) / 2, 30, 30)];
    [playBtn setFrame:CGRectMake(cx - 20, (h - 40) / 2, 40, 40)];
    [nextBtn setFrame:CGRectMake(cx + 40, (h - 30) / 2, 30, 30)];
    [line setFrame:CGRectMake(0, h - 2, b.size.width, 2)];
    [time setFrame:CGRectMake(b.size.width - 130, h / 2 - 8, 116, 16)];
    [CATransaction commit];
}

- (void)setFrameSize:(NSSize)s
{
    [super setFrameSize:s];
    [self layoutLayers];
}

- (void)gotArt:(NSImage *)img
{
    [art setContents:(id)SNCGImage(img)];
    [line setAccent:[SNArt accentColorOf:img]];
    SNKick(self);
}
- (void)gotBackdrop:(NSImage *)img
{
    SNApplyBackdrop(backdrop, img);
    SNKick(self);
}

- (void)refreshArt
{
    NSImage *img;
    if (!artThumb)
        return;
    if ((img = [[SNArt shared] image:artThumb size:120 for:self selector:@selector(gotArt:)]))
        [self gotArt:img];
    if ((img = [[SNArt shared] backdrop:artThumb for:self selector:@selector(gotBackdrop:)]))
        [self gotBackdrop:img];
}

- (void)showTrack:(PKTrack *)t
{
    NSString *thumb = [t parentThumb] ? [t parentThumb] : [t thumb];
    NSImage *img;
    [title setString:[t title] ? [t title] : @""];
    [detail setString:[NSString stringWithFormat:@"%@ \u2014 %@", [t grandparentTitle] ? [t grandparentTitle] : @"",
                       [t parentTitle] ? [t parentTitle] : @""]];
    if (thumb && ![thumb isEqual:artThumb]) {
        [artThumb release];
        artThumb = [thumb copy];
        if ((img = [[SNArt shared] image:thumb size:120 for:self selector:@selector(gotArt:)]))
            [self gotArt:img];
        if ((img = [[SNArt shared] backdrop:thumb for:self selector:@selector(gotBackdrop:)]))
            [self gotBackdrop:img];
    }
    SNKick(self);
}

- (void)showStatus:(const sa_status *)st duration:(double)d
{
    [CATransaction begin];
    noAnimations();
    [line setProgress:d > 0 ? st->position / d : 0];
    [time setString:d > 0 ? [NSString stringWithFormat:@"%@ / %@", mmss(st->position), mmss(d)] : @""];
    [playBtn setContents:(id)SNCGImage(st->state == SA_PLAYING ? pauseImg : playImg)];
    [CATransaction commit];
    SNKick(self);
}

- (void)mouseDown:(NSEvent *)e
{
    CGPoint cp = NSPointToCGPoint([self convertPoint:[e locationInWindow] fromView:nil]);
    if (CGRectContainsPoint([playBtn frame], cp))
        [target playPause:self];
    else if (CGRectContainsPoint([prevBtn frame], cp))
        [target previous:self];
    else if (CGRectContainsPoint([nextBtn frame], cp))
        [target next:self];
    else if (cp.x < [self bounds].size.width / 2 - 80)
        [target toggleNowPlaying:self];
    else if (cp.y > [self bounds].size.height - 8)
        [target seekToFraction:cp.x / [self bounds].size.width];
}
@end
