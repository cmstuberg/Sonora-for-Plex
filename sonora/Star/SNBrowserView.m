#import "SNBrowserView.h"
#import "SNNowPlayingView.h"       /* SNGlyph, SNCGImage */
#import "SNArt.h"

#include <math.h>

#define SIDEBAR_W   160.0f
#define HEADER_H     58.0f
#define PAD          26.0f
/* Settings > Experience > Font Size: the page's words (and the rows holding them) scale */
static float fs = 1;
#define F(x)         ((float)(x) * fs)
#define ROW_H        (62.0f * (fs > 1 ? fs : 1))
#define TRACK_H      (52.0f * (fs > 1 ? fs : 1))

/* ---- model ---- */

@implementation SNSection
+ (SNSection *)kind:(SNSecKind)k title:(NSString *)t items:(NSArray *)its
{
    SNSection *s = [[[SNSection alloc] init] autorelease];
    s->kind = k;
    s->title = [t copy];
    s->items = [its retain];
    return s;
}
- (void)dealloc
{
    [title release];
    [detail release];
    [items release];
    [playKey release];
    [albumArtist release];
    [popular release];
    [payload release];
    [moreKey release];
    [asked release];
    [super dealloc];
}
@end

@implementation SNPage
+ (SNPage *)page:(NSString *)i title:(NSString *)t tab:(int)tb
{
    SNPage *p = [[[SNPage alloc] init] autorelease];
    p->ident = [i copy];
    p->title = [t copy];
    p->tab = tb;
    p->sections = [[NSMutableArray alloc] init];
    return p;
}
- (void)add:(SNSection *)s { [sections addObject:s]; }
- (void)note:(NSString *)text
{
    [sections removeAllObjects];
    [self add:[SNSection kind:SNSecNote title:text items:nil]];
}
- (void)dealloc
{
    [ident release];
    [title release];
    [backdrop release];
    [item release];
    [sections release];
    [sortKey release];
    [letters release];
    [rules release];
    [picked release];
    [super dealloc];
}
@end

NSString *SNItemThumb(id it)
{
    if ([it isKindOfClass:[NSDictionary class]])
        return [it objectForKey:@"thumb"];
    if ([it thumb])
        return [it thumb];
    if ([it string:@"composite"])                   /* playlists */
        return [it string:@"composite"];
    if ([it parentThumb])
        return [it parentThumb];
    {   /* a mix: the picture of what it's made from (its seed artist) */
        NSArray *seeds = [[it dictionary] objectForKey:@"Metadata"];
        if ([seeds count] && [[seeds objectAtIndex:0] isKindOfClass:[NSDictionary class]])
            return [[seeds objectAtIndex:0] objectForKey:@"thumb"];
    }
    return nil;
}

NSString *SNGenreOf(PKItem *it)
{
    NSArray *g = [[it dictionary] objectForKey:@"Genre"];
    return [g count] ? [[g objectAtIndex:0] objectForKey:@"tag"] : nil;
}

static NSString *mmss(double s)
{
    int t = s > 0 ? (int)(s + 0.5) : 0;
    return [NSString stringWithFormat:@"%d:%02d", t / 60, t % 60];
}

static void noAnimations(void)
{
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
}

static CATextLayer *text(float size, BOOL bold, float alpha)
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
    return t;
}

static void safeArt(CALayer *a)
{
    id contents = [a contents];
    NSString *g = [a contentsGravity];
    BOOL fills = contents && ([g isEqual:kCAGravityResizeAspectFill] || [g isEqual:kCAGravityResize] ||
                              [g isEqual:kCAGravityResizeAspect]);
    if (fills) {
        if ([a cornerRadius] > 0)
            [a setCornerRadius:0];
        [a setMasksToBounds:YES];                   /* a plain rectangle: a scissor, no buffer */
    } else
        [a setMasksToBounds:NO];
}

static CALayer *plain(void)
{
    CALayer *l = [CALayer layer];
    [l setAnchorPoint:CGPointMake(0, 0)];
    return l;
}

/* glyphs as CGImages, drawn once each */
static CGImageRef glyphImage(NSString *name, float size)
{
    static NSMutableDictionary *cache;
    NSString *k = [NSString stringWithFormat:@"%@@%g", name, size];
    id img;
    if (!cache)
        cache = [[NSMutableDictionary alloc] init];
    if (!(img = [cache objectForKey:k]) && [name hasSuffix:@"+shadow"]) {   /* a dark halo drawn into the picture */
        NSImage *g = SNGlyph([name substringToIndex:[name length] - 7], size);
        NSImage *out = [[[NSImage alloc] initWithSize:[g size]] autorelease];
        NSShadow *sh = [[[NSShadow alloc] init] autorelease];
        [sh setShadowColor:[NSColor colorWithDeviceWhite:0 alpha:0.9f]];
        [sh setShadowBlurRadius:3];
        [sh setShadowOffset:NSZeroSize];
        [out lockFocus];
        [sh set];
        [g drawAtPoint:NSZeroPoint fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
        [g drawAtPoint:NSZeroPoint fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
        [out unlockFocus];
        img = (id)SNCGImage(out);
        if (img)
            [cache setObject:img forKey:k];
    }
    if (!img) {
        img = (id)SNCGImage(SNGlyph(name, size));
        if (img)
            [cache setObject:img forKey:k];
    }
    return (CGImageRef)img;
}

/* a station's tile: a colour wash (one of a few, by its name) with the radio glyph */
static CGImageRef washTile(NSString *name, float size, NSString *glyphName);
static CGImageRef stationTile(NSString *name, float size) { return washTile(name, size, @"radio"); }

/* a colour wash (one of a few, by the name), with the radio glyph for stations */
static CGImageRef washTile(NSString *name, float size, NSString *glyphName)
{
    static NSMutableDictionary *cache;
    static const float hues[6][3] = { {0.42f, 0.62f, 0.18f}, {0.52f, 0.20f, 0.55f}, {0.16f, 0.55f, 0.42f},
                                      {0.18f, 0.38f, 0.66f}, {0.72f, 0.40f, 0.16f}, {0.62f, 0.20f, 0.30f} };
    unsigned h = 0, i;
    NSString *k;
    id img;
    for (i = 0; i < [name length]; i++)
        h = h * 31 + [name characterAtIndex:i];
    h %= 6;
    k = [NSString stringWithFormat:@"%u@%g%@", h, size, glyphName ? glyphName : @""];
    if (!cache)
        cache = [[NSMutableDictionary alloc] init];
    if (!(img = [cache objectForKey:k])) {
        NSImage *im = [[[NSImage alloc] initWithSize:NSMakeSize(size, size)] autorelease];
        NSColor *c = [NSColor colorWithDeviceRed:hues[h][0] green:hues[h][1] blue:hues[h][2] alpha:1];
        NSGradient *gr = [[[NSGradient alloc] initWithStartingColor:[c blendedColorWithFraction:0.35f ofColor:[NSColor whiteColor]]
                                                       endingColor:[c blendedColorWithFraction:0.35f ofColor:[NSColor blackColor]]] autorelease];
        float g = floorf(size * 0.42f);
        [im lockFocus];
        [gr drawInRect:NSMakeRect(0, 0, size, size) angle:-60];
        if (glyphName)
            [SNGlyph(glyphName, g) drawInRect:NSMakeRect((size - g) / 2, (size - g) / 2, g, g) fromRect:NSZeroRect
                                    operation:NSCompositeSourceOver fraction:0.95f];
        [im unlockFocus];
        img = (id)SNCGImage(im);
        if (img)
            [cache setObject:img forKey:k];
    }
    return (CGImageRef)img;
}

/* the window's buttons, for when there's no title bar: mode 0 plain, 1 with the pointer
 * over them (x, -, +), 2 the window isn't in front (grey) */
static CGImageRef lightImage(int which, int mode)
{
    static CGImageRef cache[3][3];
    static const float rgb[3][3] = { {0.93f, 0.33f, 0.31f}, {0.96f, 0.74f, 0.24f}, {0.36f, 0.78f, 0.27f} };
    if (!cache[which][mode]) {
        NSImage *im = [[[NSImage alloc] initWithSize:NSMakeSize(28, 28)] autorelease];
        NSColor *c = mode == 2 ? [NSColor colorWithDeviceWhite:0.45f alpha:1]
                               : [NSColor colorWithDeviceRed:rgb[which][0] green:rgb[which][1] blue:rgb[which][2] alpha:1];
        [im lockFocus];                                 /* drawn at 2x, shown at 14 px */
        [[c blendedColorWithFraction:0.35f ofColor:[NSColor blackColor]] set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(2, 2, 24, 24)] fill];
        [c set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(3.6f, 3.6f, 20.8f, 20.8f)] fill];
        if (mode == 1) {
            NSBezierPath *p = [NSBezierPath bezierPath];
            [p setLineWidth:2.6f];
            [p setLineCapStyle:NSRoundLineCapStyle];
            if (which == 0) {
                [p moveToPoint:NSMakePoint(9.5f, 9.5f)];
                [p lineToPoint:NSMakePoint(18.5f, 18.5f)];
                [p moveToPoint:NSMakePoint(9.5f, 18.5f)];
                [p lineToPoint:NSMakePoint(18.5f, 9.5f)];
            } else {
                [p moveToPoint:NSMakePoint(8.5f, 14)];
                [p lineToPoint:NSMakePoint(19.5f, 14)];
                if (which == 2) {
                    [p moveToPoint:NSMakePoint(14, 8.5f)];
                    [p lineToPoint:NSMakePoint(14, 19.5f)];
                }
            }
            [[NSColor colorWithDeviceWhite:0 alpha:0.55f] set];
            [p stroke];
        }
        [im unlockFocus];
        cache[which][mode] = CGImageRetain(SNCGImage(im));
    }
    return cache[which][mode];
}

static BOOL isStation(id it)
{
    return ![it isKindOfClass:[NSDictionary class]] && ([it string:@"radio"] || [[it string:@"icon"] hasSuffix:@"radio"]);
}

static CALayer *glyph(NSString *name, float size)
{
    CALayer *l = plain();
    [l setContents:(id)glyphImage(name, size)];
    [l setBounds:CGRectMake(0, 0, size, size)];
    return l;
}

/* a text item's title and subtitle */
static NSString *itemTitle(id it)
{
    NSString *t = [it isKindOfClass:[NSDictionary class]] ? [it objectForKey:@"title"] : [it title];
    return t ? t : @"";
}

static NSString *itemSub(id it, SNSection *s)
{
    PKItem *p = it;
    if ([it isKindOfClass:[NSDictionary class]])
        return [it objectForKey:@"sub"] ? [it objectForKey:@"sub"] : @"";
    switch ([p itemType]) {
    case PKTypeArtist:
        return SNGenreOf(p) ? SNGenreOf(p) : @"";
    case PKTypeAlbum:
        if (s->subYear)
            return [p year] ? [NSString stringWithFormat:@"%d", [p year]] : @"";
        return [p parentTitle] ? [p parentTitle] : @"";
    case PKTypeTrack:
        if ([p string:@"originalTitle"])
            return [p string:@"originalTitle"];
        return [p grandparentTitle] ? [p grandparentTitle] : @"";
    default:
        if ([[p typeName] isEqual:@"directory"] && isStation(p))
            return @"Choose a station";
        if ([[p typeName] isEqual:@"playlist"]) {
            if ([p string:@"radio"] || [[p string:@"icon"] hasSuffix:@"radio"])
                return @"Station";
            if ([[p key] hasPrefix:@"/library/sections/"])
                return @"Mix";
            return [p integer:@"leafCount"] ? [NSString stringWithFormat:@"%d tracks", (int)[p integer:@"leafCount"]] : @"Playlist";
        }
        return [p typeName] ? [[p typeName] capitalizedString] : @"";
    }
}

/* ---- a pooled layer: the parts every kind of cell might use ---- */

@interface SNCellLayer : CALayer {
@public
    int          kind;
    CALayer     *art, *dots, *chev, *stars, *mark, *rule, *hilite;
    CATextLayer *title, *sub, *sub2, *right, *num;
    NSString    *artKey;          /* what art it shows, to fill in when it arrives */
    NSArray     *buttons;         /* hero: layers with an "action" value */
    /* waiting for art: where it goes and how */
    BOOL         waiting, waitRound;
    CALayer     *waitLayer;
    NSString    *waitThumb;
    float        waitPx;
}
@end

@implementation SNCellLayer
- (void)dealloc
{
    [artKey release];
    [buttons release];
    [waitThumb release];
    [super dealloc];
}
@end

/* ---- the view ---- */

@interface SNBrowserView (Private)
- (void)layoutChrome;
- (void)rebuild;
- (void)updateVisible:(BOOL)reconfigure;
- (void)placeContent;
- (float)pageScroll;
- (void)configure:(SNCellLayer *)l cell:(SNCell *)c;
- (void)fillCell:(SNCellLayer *)l cell:(SNCell *)c;
- (CGColorRef)accentCG:(float)alpha;
- (CGImageRef)eqImage:(NSArray *)gains size:(CGSize)sz;
- (CGPoint)localPoint:(NSPoint)p cell:(int)i;
- (float)viewH;
@end

@implementation SNBrowserView

static NSString *tabNames[SNTabCount] = { @"Home", @"Library", @"Search", @"Downloads", @"Settings" };
static NSString *tabGlyphs[SNTabCount] = { @"home", @"library", @"search", @"download", @"settings" };

- (id)initWithFrame:(NSRect)f target:(id)t
{
    if ((self = [super initWithFrame:f])) {
        CALayer *root = [CALayer layer];
        CGColorRef black = CGColorCreateGenericGray(0.10, 1), shadeC = CGColorCreateGenericGray(0, 0.30);
        CGColorRef side = CGColorCreateGenericGray(0, 0.30), hl = CGColorCreateGenericGray(1, 0.13);
        CGColorRef head = CGColorCreateGenericGray(0, 0.35);
        int i;
        target = t;
        selected = -1;
        hdragCell = -1;
        zoomCell = -1;
        eqCell = -1;
        gridScale = 1;
        live = [[NSMutableDictionary alloc] init];
        roundCache = [[NSMutableDictionary alloc] init];
        for (i = 0; i < SNSecKinds; i++)
            pools[i] = [[NSMutableArray alloc] init];
        accent = [[NSColor colorWithDeviceRed:0.90 green:0.62 blue:0.30 alpha:1] retain];

        [root setBackgroundColor:black];
        [root setMasksToBounds:YES];
        [self setLayer:root];
        [self setWantsLayer:YES];
        backdrop = plain();
        [backdrop setContentsGravity:kCAGravityResizeAspectFill];
        [root addSublayer:backdrop];
        shade = plain();
        [shade setBackgroundColor:shadeC];
        [root addSublayer:shade];

        clip = plain();                              /* the page area below the header */
        [clip setMasksToBounds:YES];
        [root addSublayer:clip];
        content = plain();                           /* the page: moves as it scrolls */
        [clip addSublayer:content];
        headerBg = plain();
        [headerBg setBackgroundColor:head];
        [headerBg setOpacity:0];
        [root addSublayer:headerBg];
        backBtn = glyph(@"back", 26);
        [root addSublayer:backBtn];
        headerTitle = text(F(21), YES, 1);
        [root addSublayer:headerTitle];
        vbar = [[SNScroller alloc] initVertical:YES in:root];
        for (i = 0; i < 40; i++) {                  /* the A-Z rail */
            rail[i] = text(F(10), YES, 0.75f);
            [rail[i] setAlignmentMode:kCAAlignmentCenter];
            [rail[i] setHidden:YES];
            [root addSublayer:rail[i]];
        }

        sidebar = plain();
        [sidebar setBackgroundColor:side];
        [root addSublayer:sidebar];
        sideHilite = plain();
        [sideHilite setBackgroundColor:hl];
        [sideHilite setCornerRadius:7];
        [sidebar addSublayer:sideHilite];
        libTitle = text(F(20), YES, 1);
        libSub = text(F(12), NO, 0.65f);
        status = text(F(11), NO, 0.5f);
        [status setWrapped:YES];
        [sidebar addSublayer:libTitle];
        [sidebar addSublayer:libSub];
        [sidebar addSublayer:status];
        for (i = 0; i < 3; i++) {
            lights[i] = plain();
            [lights[i] setContents:(id)lightImage(i, 0)];
            [lights[i] setHidden:YES];
            [sidebar addSublayer:lights[i]];
        }
        for (i = 0; i < SNTabCount; i++) {
            sideIcons[i] = glyph(tabGlyphs[i], 22);
            sideLabels[i] = text(F(15), NO, 1);
            [sideLabels[i] setString:tabNames[i]];
            [sidebar addSublayer:sideIcons[i]];
            [sidebar addSublayer:sideLabels[i]];
        }
        [libTitle setString:@"Music"];
        CGColorRelease(black);
        CGColorRelease(shadeC);
        CGColorRelease(side);
        CGColorRelease(hl);
        CGColorRelease(head);
        [self layoutChrome];
    }
    return self;
}

- (void)dealloc
{
    int i;
    [page release];
    [defaultBackdrop release];
    [shownBackdrop release];
    [playingKey release];
    [accent release];
    [live release];
    [roundCache release];
    for (i = 0; i < SNSecKinds; i++)
        [pools[i] release];
    [vbar release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [lightsArea release];
    free(cells);
    [super dealloc];
}

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (SNPage *)page { return page; }

- (float)pageWidth { return [self bounds].size.width - SIDEBAR_W; }
- (float)viewH { return [self bounds].size.height; }

/* ---- the fixed parts: sidebar, header, backdrop ---- */

/* the top of the sidebar's contents: lower when the window's buttons are drawn there */
- (float)sideTop { return [self viewH] - (windowControls ? 24 : 4); }

- (void)layoutChrome
{
    CGRect b = NSRectToCGRect([self bounds]);
    float H = b.size.height, top = [self sideTop], y;
    int i;
    [CATransaction begin];
    noAnimations();
    [backdrop setFrame:b];
    [shade setFrame:b];
    [sidebar setFrame:CGRectMake(0, 0, SIDEBAR_W, H)];
    for (i = 0; i < 3; i++) {
        [lights[i] setFrame:CGRectMake(12 + i * 21, H - 21, 14, 14)];
        [lights[i] setHidden:!windowControls];
        [lights[i] setContents:(id)lightImage(i, lightsHover ? 1 : (lightsKey ? 0 : 2))];
    }
    [libTitle setFrame:CGRectMake(16, top - 46, SIDEBAR_W - 24, 26)];
    [libSub setFrame:CGRectMake(16, top - 66, SIDEBAR_W - 24, 18)];
    y = top - 118;
    for (i = 0; i < SNTabCount; i++, y -= 42) {
        [sideIcons[i] setFrame:CGRectMake(18, y + 6, 22, 22)];
        [sideLabels[i] setFrame:CGRectMake(50, y + 7, SIDEBAR_W - 58, 20)];
        [sideIcons[i] setOpacity:i == tab ? 1.0f : 0.7f];
        [sideLabels[i] setOpacity:i == tab ? 1.0f : 0.7f];
    }
    [sideHilite setFrame:CGRectMake(8, top - 118 - tab * 42, SIDEBAR_W - 16, 34)];
    [status setFrame:CGRectMake(16, 10, SIDEBAR_W - 24, 30)];
    [headerBg setFrame:CGRectMake(SIDEBAR_W, H - HEADER_H, b.size.width - SIDEBAR_W, HEADER_H)];
    [backBtn setFrame:CGRectMake(SIDEBAR_W + 16, H - HEADER_H / 2 - 13, 26, 26)];
    [backBtn setHidden:!canGoBack];
    [headerTitle setFrame:CGRectMake(SIDEBAR_W + (canGoBack ? 54 : PAD), H - HEADER_H / 2 - 13,
                                     b.size.width - SIDEBAR_W - 80, 28)];
    [CATransaction commit];
    SNKick(self);
}

/* the buttons show x - + with the pointer over any of them, and go grey when the
 * window isn't in front, as the real ones do */
- (void)updateTrackingAreas
{
    NSRect b = [self bounds];
    [super updateTrackingAreas];
    if (lightsArea)
        [self removeTrackingArea:lightsArea];
    [lightsArea release];
    lightsArea = [[NSTrackingArea alloc] initWithRect:NSMakeRect(8, b.size.height - 26, 68, 24)
                    options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil];
    [self addTrackingArea:lightsArea];
}

- (void)mouseEntered:(NSEvent *)e
{
    lightsHover = YES;
    [self layoutChrome];
}

- (void)mouseExited:(NSEvent *)e
{
    lightsHover = NO;
    [self layoutChrome];
}

- (void)keyChanged:(NSNotification *)n
{
    lightsKey = [[self window] isKeyWindow] || [[self window] isMainWindow];
    [self layoutChrome];
}

- (void)viewDidMoveToWindow
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc removeObserver:self];
    if ([self window]) {
        [nc addObserver:self selector:@selector(keyChanged:) name:NSWindowDidBecomeMainNotification object:[self window]];
        [nc addObserver:self selector:@selector(keyChanged:) name:NSWindowDidResignMainNotification object:[self window]];
        [self keyChanged:nil];
    }
}

- (void)setWindowControls:(BOOL)yn
{
    windowControls = yn;
    [self layoutChrome];
}

- (void)setTab:(int)i
{
    tab = i;
    [CATransaction begin];
    [sideHilite setFrame:CGRectMake(8, [self sideTop] - 118 - tab * 42, SIDEBAR_W - 16, 34)];   /* slides */
    [CATransaction commit];
    [self layoutChrome];
}

- (void)setCanGoBack:(BOOL)yn
{
    canGoBack = yn;
    [self layoutChrome];
}

- (void)setLibrary:(NSString *)name server:(NSString *)server
{
    [libTitle setString:name ? name : @"Music"];
    [libSub setString:server ? [NSString stringWithFormat:@"on %@ \u25BE", server] : @""];
    SNKick(self);
}

- (void)setStatus:(NSString *)s
{
    [status setString:s ? s : @""];
    SNKick(self);
}

- (NSRect)headerFieldRect
{
    NSRect b = [self bounds];
    return NSMakeRect(SIDEBAR_W + 130, b.size.height - HEADER_H / 2 - 12, MIN(420, b.size.width - SIDEBAR_W - 160), 24);
}

- (void)gotBackdrop:(NSImage *)img
{
    [CATransaction begin];
    [CATransaction setValue:[NSNumber numberWithFloat:0.6f] forKey:kCATransactionAnimationDuration];
    SNApplyBackdrop(backdrop, img);
    [CATransaction commit];
    [accent release];
    accent = [[SNArt accentColorOf:img] retain];
    [self updateVisible:YES];
    SNKick(self);
}

- (void)showBackdrop
{
    NSString *want = page && page->backdrop ? page->backdrop : defaultBackdrop;
    NSImage *img;
    if (!want) {                                        /* nothing playing: the Background Color, if any */
        SNApplyBackdrop(backdrop, nil);
        return;
    }
    if ([want isEqual:shownBackdrop])
        return;
    [shownBackdrop release];
    shownBackdrop = [want copy];
    if ((img = [[SNArt shared] backdrop:want for:self selector:@selector(gotBackdrop:)]))
        [self gotBackdrop:img];
}

- (void)setDefaultBackdrop:(NSString *)thumb
{
    [defaultBackdrop release];
    defaultBackdrop = [thumb copy];
    [self showBackdrop];
}

- (void)setPlayingKey:(NSString *)k
{
    [playingKey release];
    playingKey = [k copy];
    [self updateVisible:YES];
}

/* ---- pages ---- */

- (void)showPage:(SNPage *)p direction:(int)dir
{
    if (page)
        page->scroll = [self pageScroll];
    [page autorelease];
    page = [p retain];
    selected = -1;
    [CATransaction begin];
    noAnimations();
    [headerTitle setString:p->title ? p->title : @""];
    [CATransaction commit];
    [self rebuild];
    [self showBackdrop];
    if (dir) {                                     /* in from the side it came from */
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform"];
        [fade setFromValue:[NSNumber numberWithFloat:0]];
        [fade setToValue:[NSNumber numberWithFloat:1]];
        [fade setDuration:0.25];
        [slide setFromValue:[NSValue valueWithCATransform3D:CATransform3DMakeTranslation(dir * 40, 0, 0)]];
        [slide setToValue:[NSValue valueWithCATransform3D:CATransform3DIdentity]];
        [slide setDuration:0.25];
        [slide setTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        [content addAnimation:fade forKey:@"fade"];
        [content addAnimation:slide forKey:@"slide"];
    }
}

- (void)pageChanged:(SNPage *)p
{
    if (p != page)
        return;
    page->scroll = [self pageScroll];
    [headerTitle setString:p->title ? p->title : @""];
    [self rebuild];
    [self showBackdrop];
}

- (float)pageScroll { return page ? page->scroll : 0; }

/* ---- layout: every cell's rectangle, top down ---- */

- (SNCell *)addCell:(SNSecKind)k sec:(SNSection *)s index:(int)i frame:(CGRect)f
{
    SNCell *c;
    if (ncells == capCells) {
        capCells = capCells ? capCells * 2 : 256;
        cells = realloc(cells, capCells * sizeof(SNCell));
    }
    c = &cells[ncells++];
    c->kind = k;
    c->sec = s;
    c->index = i;
    c->frame = f;
    c->bx = f.origin.x;
    return c;
}

- (float)textHeight:(NSString *)s width:(float)w expanded:(BOOL)all
{
    NSDictionary *a = [NSDictionary dictionaryWithObject:[NSFont systemFontOfSize:F(14)] forKey:NSFontAttributeName];
    float h = [s boundingRectWithSize:NSMakeSize(w, 100000) options:NSStringDrawingUsesLineFragmentOrigin
                           attributes:a].size.height + 4;
    static float line;
    if (!line) {
        NSLayoutManager *lm = [[[NSLayoutManager alloc] init] autorelease];
        line = ceilf([lm defaultLineHeightForFont:[NSFont systemFontOfSize:F(14)]]);
    }
    return all || h < 5 * line ? h : 5 * line;      /* whole lines when it's cut short */
}

- (float)gridGap { return page && page->zoom > 0 && page->zoom < 130 ? 14 : 20; }

- (void)gridSizeFor:(float)w tile:(float *)tile cols:(int *)cols
{
    float gap = [self gridGap];
    float min = page && page->zoom > 0 ? page->zoom : (w > 900 ? 170 : 150) * gridScale;
    int n = (int)((w + gap) / (min + gap));
    if (n < 1)
        n = 1;
    *cols = n;
    *tile = floorf((w - (n - 1) * gap) / n);
}

- (void)rebuild
{
    float W = [self pageWidth], w = W - PAD - (page && [page->letters count] ? 48 : PAD), y = HEADER_H + 6;
    NSEnumerator *e = [page ? page->sections : nil objectEnumerator];
    SNSection *s;
    int i, n;
    ncells = 0;
    while ((s = [e nextObject])) {
        n = (int)[s->items count];
        switch (s->kind) {
        case SNSecHero: {
            float art = s->round ? MIN(170, W * 0.22f) : MIN(220, W * 0.27f);
            [self addCell:SNSecHero sec:s index:0 frame:CGRectMake(PAD, y + 4, w, art + 8)];
            y += art + 30;
            break;
        }
        case SNSecHeader:
            [self addCell:SNSecHeader sec:s index:0 frame:CGRectMake(PAD, y, w, 44)];
            y += 50;
            break;
        case SNSecList:
            for (i = 0; i < n; i++, y += ROW_H)
                [self addCell:SNSecList sec:s index:i frame:CGRectMake(PAD, y, w, ROW_H)];
            y += 14;
            break;
        case SNSecTracks:
            for (i = 0; i < n; i++, y += TRACK_H)
                [self addCell:SNSecTracks sec:s index:i frame:CGRectMake(PAD, y, w, TRACK_H)];
            y += 10;
            break;
        case SNSecToolbar:
            [self addCell:SNSecToolbar sec:s index:0 frame:CGRectMake(PAD, y - 4, w, 44)];
            y += 48;
            break;
        case SNSecTags: {
            float tile, gap = 14;
            int cols;
            [self gridSizeFor:w tile:&tile cols:&cols];
            for (i = 0; i < n; i++)
                [self addCell:SNSecTags sec:s index:i
                        frame:CGRectMake(PAD + (i % cols) * (tile + gap), y + (i / cols) * (70 + gap), tile, 70)];
            y += ((n + cols - 1) / cols) * (70 + gap) + 10;
            break;
        }
        case SNSecGrid: {
            float tile, gap = [self gridGap], th;
            int cols, rows;
            [self gridSizeFor:w tile:&tile cols:&cols];
            rows = (n + cols - 1) / cols;
            if (s->maxRows && rows > s->maxRows)
                rows = s->maxRows;
            if (n > rows * cols)
                n = rows * cols;
            th = tile + 50;
            for (i = 0; i < n; i++)
                [self addCell:SNSecGrid sec:s index:i
                        frame:CGRectMake(PAD + (i % cols) * (tile + gap), y + (i / cols) * (th + 6), tile, th)];
            y += rows * (th + 6) + 14;
            break;
        }
        case SNSecShelf: {                  /* a part-tile at the right says there's more */
            float tile, gap = [self gridGap], th, maxH;
            int cols;
            [self gridSizeFor:w tile:&tile cols:&cols];
            tile = floorf((w + gap) / (cols + 0.4f) - gap);
            th = tile + 50;
            s->contentW = n * (tile + gap) - gap;
            maxH = s->contentW - w;
            if (s->hscroll > maxH)
                s->hscroll = maxH;
            if (s->hscroll < 0)
                s->hscroll = 0;
            for (i = 0; i < n; i++) {
                SNCell *c = [self addCell:SNSecGrid sec:s index:i
                                    frame:CGRectMake(PAD + i * (tile + gap) - s->hscroll, y, tile, th)];
                c->bx = PAD + i * (tile + gap);
            }
            y += th + 4;
            if (s->contentW > w + 1) {
                [self addCell:SNSecHBar sec:s index:0 frame:CGRectMake(PAD, y, w, 12)];
                y += 16;
            }
            y += 14;
            break;
        }
        case SNSecHBar:
            break;
        case SNSecText: {
            float h = [self textHeight:s->payload ? s->payload : @"" width:w expanded:s->expanded];
            [self addCell:SNSecText sec:s index:0 frame:CGRectMake(PAD, y, w, h)];
            y += h + 22;
            break;
        }
        case SNSecFooter:
            [self addCell:SNSecFooter sec:s index:0 frame:CGRectMake(PAD, y, w, 26)];
            y += 40;
            break;
        case SNSecNote:
            [self addCell:SNSecNote sec:s index:0 frame:CGRectMake(PAD, y + 30, w, 30)];
            y += 90;
            break;
        case SNSecBanner:
            [self addCell:SNSecBanner sec:s index:0 frame:CGRectMake(PAD, y, w, 250)];
            y += 262;
            break;
        case SNSecEQ:
            [self addCell:SNSecEQ sec:s index:0 frame:CGRectMake(PAD, y, MIN(w, 760), 250)];
            y += 266;
            break;
        case SNSecKinds:
            break;
        }
    }
    docH = y + 30;
    /* everything back to the pools, then lay out what's in view */
    [CATransaction begin];
    noAnimations();
    {
        NSEnumerator *le = [live keyEnumerator];
        NSNumber *k;
        while ((k = [le nextObject])) {
            SNCellLayer *l = [live objectForKey:k];
            [l setHidden:YES];
            [pools[l->kind] addObject:l];
        }
        [live removeAllObjects];
    }
    [CATransaction commit];
    [self placeContent];
}

- (void)setFrameSize:(NSSize)s
{
    [super setFrameSize:s];
    [self layoutChrome];
    [self rebuild];
}

/* the page layer's position for the scroll, and the knob */
- (void)placeContent
{
    float H = [self viewH], maxS = docH - H, sc = [self pageScroll];
    if (sc > maxS)
        sc = maxS;
    if (sc < 0)
        sc = 0;
    if (page)
        page->scroll = sc;
    [CATransaction begin];
    noAnimations();
    [clip setFrame:CGRectMake(SIDEBAR_W, 0, [self pageWidth], H - HEADER_H)];
    [content setBounds:CGRectMake(0, 0, [self pageWidth], docH)];
    [content setPosition:CGPointMake(0, H - docH + sc)];
    [headerBg setOpacity:sc > 4 ? 1 : 0];
    [vbar setFrame:CGRectMake([self bounds].size.width - 13, 6, 10, H - HEADER_H - 10)
             total:docH visible:H offset:sc];
    {   /* the A-Z rail, left of the scroll bar */
        int n = page ? (int)[page->letters count] : 0, i;
        float top = H - HEADER_H - 8, step = n ? MIN(18, (top - 8) / n) : 0;
        if (n > 40)
            n = 40;
        for (i = 0; i < 40; i++) {
            [rail[i] setHidden:i >= n];
            if (i < n) {
                [rail[i] setString:[[page->letters objectAtIndex:i] objectForKey:@"title"]];
                [rail[i] setFrame:CGRectMake([self bounds].size.width - 36, top - (i + 1) * step + (step - 13) / 2, 18, 13)];
            }
        }
    }
    [CATransaction commit];
    [self updateVisible:NO];
    SNKick(self);
}

- (void)scrollBy:(float)dy
{
    if (!page)
        return;
    page->scroll += dy;
    [self placeContent];
}

/* ---- cells ---- */

/* Art as CGImages, converted once (NSImage -> CGImage costs a TIFF round trip) and
 * cut round once for artists. Keyed by thumb, size asked of the server, and shape. */
/* A picture ready for a layer, its corners (or circle) cut here on the CPU, once: a layer
 * clipping its picture to rounded corners makes Core Animation draw through an offscreen
 * buffer every frame, and the Cube's GeForce driver wedges on that (gldDestroyFramebuffer). */
- (CGImageRef)cgFor:(NSImage *)img key:(NSString *)key round:(BOOL)round
{
    id cached = [roundCache objectForKey:key];
    NSEnumerator *e;
    NSImageRep *r;
    int w = 0, h = 0;
    if (cached)
        return (CGImageRef)cached;
    e = [[img representations] objectEnumerator];          /* its pixels, not its points */
    while ((r = [e nextObject]))
        if ([r pixelsWide] > w) {
            w = (int)[r pixelsWide];
            h = (int)[r pixelsHigh];
        }
    if (w <= 0 || h <= 0) {
        w = (int)[img size].width;
        h = (int)[img size].height;
    }
    if (w > 0 && h > 0) {
        NSBitmapImageRep *bm = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
            bytesPerRow:w * 4 bitsPerPixel:32] autorelease];
        NSImage *out = [[[NSImage alloc] initWithSize:NSMakeSize(w, h)] autorelease];
        NSRect all = NSMakeRect(0, 0, w, h);
        float rad = w / 40.0f;
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:bm]];
        [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
        if (round)
            [[NSBezierPath bezierPathWithOvalInRect:all] addClip];
        else
            [[NSBezierPath bezierPathWithRoundedRect:all xRadius:rad yRadius:rad] addClip];
        [img drawInRect:all fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        [out addRepresentation:bm];
        img = out;
    }
    if ([roundCache count] > 500)
        [roundCache removeAllObjects];
    cached = (id)SNCGImage(img);
    if (cached)
        [roundCache setObject:cached forKey:key];
    return (CGImageRef)cached;
}

/* art for a layer: now if it's at hand, else when it arrives (artArrived:) */
- (void)art:(CALayer *)l cell:(SNCellLayer *)c thumb:(NSString *)thumb size:(float)px round:(BOOL)round
{
    int ask = px <= 60 ? 96 : (px <= 180 ? 240 : 400);      /* a few sizes, shared in the cache */
    NSString *key = thumb ? [NSString stringWithFormat:@"%@@%d%@", thumb, ask, round ? @"r" : @""] : nil;
    id cached = key ? [roundCache objectForKey:key] : nil;
    NSImage *img;
    c->waiting = NO;
    if (cached) {
        [l setContents:cached];
        return;
    }
    img = thumb ? [[SNArt shared] image:thumb size:ask for:self selector:@selector(artArrived:)] : nil;
    if (img) {
        [l setContents:(id)[self cgFor:img key:key round:round]];
        return;
    }
    [l setContents:nil];
    if (thumb) {
        c->waiting = YES;
        c->waitLayer = l;
        c->waitRound = round;
        c->waitPx = px;
        [c->waitThumb release];
        c->waitThumb = [thumb copy];
    }
}

/* one picture came: fill in the cells still waiting (the rest are untouched) */
- (void)artArrived:(NSImage *)img
{
    NSEnumerator *e = [live objectEnumerator];
    SNCellLayer *l;
    [CATransaction begin];
    noAnimations();
    while ((l = [e nextObject]))
        if (l->waiting) {
            CALayer *a = l->waitLayer;
            [self art:a cell:l thumb:[[l->waitThumb retain] autorelease] size:l->waitPx round:l->waitRound];
            safeArt(a);
        }
    [CATransaction commit];
    SNKick(self);
}

/* the cell's layer: from the pool, or new */
- (SNCellLayer *)layerFor:(SNSecKind)k
{
    SNCellLayer *l = [pools[k] lastObject];
    CGColorRef c;
    if (l) {
        [[l retain] autorelease];
        [pools[k] removeLastObject];
        [l setHidden:NO];
        return l;
    }
    l = [SNCellLayer layer];
    l->kind = k;
    [l setAnchorPoint:CGPointMake(0, 0)];
    l->hilite = plain();
    c = CGColorCreateGenericGray(1, 0.09f);
    [l->hilite setBackgroundColor:c];
    CGColorRelease(c);
    [l->hilite setCornerRadius:6];
    [l->hilite setHidden:YES];
    [l addSublayer:l->hilite];
    l->art = plain();
    [l->art setContentsGravity:kCAGravityResizeAspectFill];
    [l->art setMasksToBounds:YES];
    l->title = text(F(k == SNSecHero ? 30 : (k == SNSecHeader ? 15 : (k == SNSecGrid ? 14 : 16))),
                    k == SNSecHero || k == SNSecHeader, 1);
    l->sub = text(F(k == SNSecHero ? 17 : (k == SNSecGrid ? 12 : 13)), NO, k == SNSecHero ? 0.85f : 0.6f);
    l->sub2 = text(F(13), NO, 0.6f);
    l->right = text(F(13), NO, 0.6f);
    l->num = text(F(15), NO, 0.6f);
    [l->num setAlignmentMode:kCAAlignmentRight];
    [l->right setAlignmentMode:kCAAlignmentRight];
    l->dots = glyph(@"vmore", 24);
    [l->dots setOpacity:0.6f];
    l->chev = glyph(@"chevron", 20);
    [l->chev setOpacity:0.7f];
    l->stars = plain();
    l->mark = plain();
    l->rule = plain();
    c = CGColorCreateGenericGray(1, 0.18f);
    [l->rule setBackgroundColor:c];
    CGColorRelease(c);
    {
        CALayer *parts[11] = { l->art, l->title, l->sub, l->sub2, l->right, l->num, l->dots, l->chev, l->stars,
                               l->mark, l->rule };
        int i;
        for (i = 0; i < 11; i++) {
            [parts[i] setHidden:YES];
            [l addSublayer:parts[i]];
        }
    }
    if (k == SNSecToolbar) {                        /* buttons; rule and mark: the zoom slider */
        NSString *acts[7] = { @"filter", @"sort", @"play", @"shuffle", @"addqueue", @"minus", @"plus" };
        NSMutableArray *bs = [NSMutableArray array];
        CGColorRef tc = CGColorCreateGenericGray(1, 0.25f), kc = CGColorCreateGenericGray(1, 0.85f);
        int i;
        for (i = 0; i < 7; i++) {
            CALayer *b = glyph(acts[i], i < 5 ? 24 : 16);
            [b setValue:acts[i] forKey:@"action"];
            [b setOpacity:0.85f];
            [l addSublayer:b];
            [bs addObject:b];
        }
        l->buttons = [bs retain];
        [l->rule setBackgroundColor:tc];
        [l->rule setCornerRadius:1.5f];
        [l->mark setBackgroundColor:kc];
        [l->mark setCornerRadius:7];
        CGColorRelease(tc);
        CGColorRelease(kc);
    }
    if (k == SNSecTags) {
        [l->title setWrapped:YES];
        [l->title setFont:(CFTypeRef)[[NSFont boldSystemFontOfSize:F(14)] fontName]];
        [l->title setFontSize:F(14)];
    }
    if (k == SNSecHBar) {                           /* rule: the track, mark: the knob */
        CGColorRef tc = CGColorCreateGenericGray(1, 0.08f), kc = CGColorCreateGenericGray(1, 0.45f);
        [l->rule setBackgroundColor:tc];
        [l->rule setCornerRadius:5];
        [l->mark setBackgroundColor:kc];
        [l->mark setCornerRadius:3];
        CGColorRelease(tc);
        CGColorRelease(kc);
    }
    if (k == SNSecText) {
        [l->title setWrapped:YES];
        [l->title setFontSize:F(14)];
        [l->title setFont:(CFTypeRef)[[NSFont systemFontOfSize:F(14)] fontName]];
        {
            CGColorRef tc = CGColorCreateGenericRGB(1, 1, 1, 0.78f);
            [l->title setForegroundColor:tc];
            CGColorRelease(tc);
        }
    }
    if (k == SNSecNote)
        [l->title setAlignmentMode:kCAAlignmentCenter];
    if (k == SNSecFooter) {
        CGColorRef bc = CGColorCreateGenericGray(1, 0.4f);
        [l->right setBorderColor:bc];
        [l->right setBorderWidth:1];
        [l->right setCornerRadius:3];
        [l->right setFontSize:F(11)];
        [l->right setAlignmentMode:kCAAlignmentCenter];
        CGColorRelease(bc);
    }
    if (k == SNSecHero) {
        CALayer *circle = plain(), *play = glyph(@"play", 30), *shuf = glyph(@"shuffle", 28),
                *radio = glyph(@"radio", 28), *more = glyph(@"more", 28);
        [circle setCornerRadius:28];
        [circle setValue:@"play" forKey:@"action"];
        [shuf setValue:@"shuffle" forKey:@"action"];
        [radio setValue:@"radio" forKey:@"action"];
        [more setValue:@"more" forKey:@"action"];
        [l addSublayer:circle];
        [l addSublayer:play];
        [l addSublayer:shuf];
        [l addSublayer:radio];
        [l addSublayer:more];
        l->buttons = [[NSArray alloc] initWithObjects:circle, play, shuf, radio, more, nil];
    }
    [content addSublayer:l];
    return l;
}

static void show(CALayer *l, CGRect f)
{
    [l setHidden:NO];
    [l setFrame:f];
}

- (CGImageRef)starsFor:(int)r
{
    static CGImageRef cache[11];
    if (r < 0 || r > 10)
        r = 0;
    if (!cache[r]) {
        NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(64, 12)] autorelease];
        int i;
        [img lockFocus];
        for (i = 0; i < 5; i++) {
            NSBezierPath *p = [NSBezierPath bezierPath];
            int k;
            for (k = 0; k < 10; k++) {
                float a = M_PI / 2 + k * M_PI / 5, rr = (k % 2) ? 2.5f : 5.6f;
                NSPoint q = NSMakePoint(6 + i * 13 + rr * cosf(a), 5.6f + rr * sinf(a));
                if (k == 0) [p moveToPoint:q]; else [p lineToPoint:q];
            }
            [p closePath];
            [[NSColor colorWithDeviceWhite:1 alpha:r >= (i + 1) * 2 ? 0.8f : (r == i * 2 + 1 ? 0.55f : 0.22f)] set];
            [p fill];
        }
        [img unlockFocus];
        cache[r] = CGImageRetain(SNCGImage(img));
    }
    return cache[r];
}

/* the page's accent as a CGColor (caller releases) */
- (CGColorRef)accentCG:(float)alpha
{
    NSColor *a = [(accent ? accent : [NSColor orangeColor]) colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    return CGColorCreateGenericRGB([a redComponent], [a greenComponent], [a blueComponent], alpha);
}

/* ---- the equalizer's sliders: one picture, drawn again as a knob moves ---- */

#define EQ_LEFT   46.0f
#define EQ_BOTTOM 34.0f
#define EQ_TOP    30.0f

static float eqY(float db, float h) { return EQ_BOTTOM + (db + 12) / 24 * (h - EQ_BOTTOM - EQ_TOP); }

- (CGImageRef)eqImage:(NSArray *)gains size:(CGSize)sz
{
    static NSString *names[10] = { @"31", @"62", @"125", @"250", @"500", @"1k", @"2k", @"4k", @"8k", @"16k" };
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(sz.width, sz.height)] autorelease];
    float colW = (sz.width - EQ_LEFT) / 10, h = sz.height;
    NSDictionary *small = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont systemFontOfSize:F(11)], NSFontAttributeName,
                           [NSColor colorWithDeviceWhite:1 alpha:0.6f], NSForegroundColorAttributeName, nil];
    NSColor *ac = [(accent ? accent : [NSColor orangeColor]) colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    int i;
    [img lockFocus];
    [[NSColor colorWithDeviceWhite:1 alpha:0.12f] set];
    NSRectFill(NSMakeRect(EQ_LEFT - 6, roundf(eqY(0, h)), sz.width - EQ_LEFT + 6, 1));
    [@"+12" drawAtPoint:NSMakePoint(4, eqY(12, h) - 7) withAttributes:small];
    [@"0 dB" drawAtPoint:NSMakePoint(4, eqY(0, h) - 7) withAttributes:small];
    [@"\u221212" drawAtPoint:NSMakePoint(4, eqY(-12, h) - 7) withAttributes:small];
    for (i = 0; i < 10; i++) {
        float g = i < (int)[gains count] ? [[gains objectAtIndex:i] floatValue] : 0;
        float cx = EQ_LEFT + (i + 0.5f) * colW, ky = eqY(g, h), zy = eqY(0, h);
        NSSize ns = [names[i] sizeWithAttributes:small];
        [[NSColor colorWithDeviceWhite:1 alpha:0.16f] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 2.5f, EQ_BOTTOM, 5, h - EQ_BOTTOM - EQ_TOP)
                                         xRadius:2.5f yRadius:2.5f] fill];
        [ac set];
        NSRectFill(NSMakeRect(cx - 2.5f, MIN(ky, zy), 5, fabsf(ky - zy)));
        [[NSColor colorWithDeviceWhite:1 alpha:0.95f] set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 10, ky - 10, 20, 20)] fill];
        [names[i] drawAtPoint:NSMakePoint(cx - ns.width / 2, 8) withAttributes:small];
        if (fabsf(g) >= 0.5f) {
            NSString *v = [NSString stringWithFormat:@"%+.0f", g];
            NSSize vs = [v sizeWithAttributes:small];
            [v drawAtPoint:NSMakePoint(cx - vs.width / 2, g > 0 ? ky + 12 : ky - 26) withAttributes:small];
        }
    }
    [img unlockFocus];
    return CGImageRetain(SNCGImage(img));
}

/* a knob dragged to (lp): set that band, redraw, tell the target */
- (void)eqAt:(CGPoint)lp cell:(int)i done:(BOOL)done
{
    SNCell *c = &cells[i];
    NSMutableArray *g = c->sec->payload;
    float w = c->frame.size.width, h = c->frame.size.height, colW = (w - EQ_LEFT) / 10, db;
    int band = (int)floorf((lp.x - EQ_LEFT) / colW);
    SNCellLayer *l = [live objectForKey:[NSNumber numberWithInt:i]];
    if (![g isKindOfClass:[NSMutableArray class]] || [g count] < 10)
        return;
    if (band < 0) band = 0;
    if (band > 9) band = 9;
    db = (lp.y - EQ_BOTTOM) / (h - EQ_BOTTOM - EQ_TOP) * 24 - 12;
    db = roundf(db * 2) / 2;
    if (db > 12) db = 12;
    if (db < -12) db = -12;
    if (fabsf(db) < 0.75f)                             /* it settles on 0 */
        db = 0;
    [g replaceObjectAtIndex:band withObject:[NSNumber numberWithFloat:db]];
    if (l) {
        [CATransaction begin];
        noAnimations();
        [self configure:l cell:c];
        [CATransaction commit];
        SNKick(self);
    }
    [target browserEQ:c->sec done:done];
}

/* Nothing in a cell may make Core Animation draw through an offscreen buffer (the Cube's
 * GeForce driver wedges on making and freeing them): a picture filling its layer is never
 * clipped to rounded corners (they're cut into the picture), and a layer with a rounded
 * colour and no picture, or a small centred glyph, doesn't clip at all. */
- (void)configure:(SNCellLayer *)l cell:(SNCell *)c
{
    [self fillCell:l cell:c];
    safeArt(l->art);
    safeArt(l->stars);                                 /* (the avatar) */
}

/* Fills a layer for its cell. Coordinates inside: y up, from the cell's bottom. */
- (void)fillCell:(SNCellLayer *)l cell:(SNCell *)c
{
    float w = c->frame.size.width, h = c->frame.size.height;
    SNSection *s = c->sec;
    id it = c->index < (int)[s->items count] ? [s->items objectAtIndex:c->index] : nil;
    CALayer *parts[11] = { l->art, l->title, l->sub, l->sub2, l->right, l->num, l->dots, l->chev, l->stars,
                           l->mark, l->rule };
    int i;
    for (i = 0; i < 11; i++)
        [parts[i] setHidden:YES];
    [l->hilite setHidden:c - cells != selected];
    [l->hilite setFrame:CGRectMake(-8, 0, w + 16, h)];
    if (it == (id)[NSNull null]) {                     /* not loaded yet: a faint shape */
        CGColorRef bg = CGColorCreateGenericGray(1, 0.06f);
        if (c->kind == SNSecGrid)
            show(l->art, CGRectMake(0, h - w, w, w));
        else
            show(l->art, CGRectMake(0, c->kind == SNSecTracks ? 6 : 7, c->kind == SNSecTracks ? 40 : 48,
                                    c->kind == SNSecTracks ? 40 : 48));
        [l->art setContents:nil];
        [l->art setOpacity:1];
        [l->art setBackgroundColor:bg];
        [l->art setCornerRadius:s->round ? [l->art bounds].size.width / 2 : 4];
        CGColorRelease(bg);
        l->waiting = NO;
        return;
    }
    switch (c->kind) {
    case SNSecToolbar: {
        BOOL grid = NO;
        NSEnumerator *e = [page ? page->sections : nil objectEnumerator];
        SNSection *x;
        float bx = w / 2 - 2.5f * 52 + 14 - (w > 560 ? 60 : 0);
        while ((x = [e nextObject]))
            if (x->kind == SNSecGrid || x->kind == SNSecTags)
                grid = YES;
        for (i = 0; i < 5; i++)
            [(CALayer *)[l->buttons objectAtIndex:i] setFrame:CGRectMake(bx + i * 52, 10, 24, 24)];
        /* the filter lit while rules apply; Add to Queue dim with nothing to add to */
        [(CALayer *)[l->buttons objectAtIndex:0] setOpacity:[page->rules count] ? 1.0f : 0.85f];
        {
            CALayer *f = [l->buttons objectAtIndex:0];
            CGColorRef ac = CGColorCreateGenericRGB([[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] redComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] greenComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] blueComponent], 0.6f);
            [f setBackgroundColor:[page->rules count] ? ac : NULL];
            [f setCornerRadius:6];
            CGColorRelease(ac);
        }
        [(CALayer *)[l->buttons objectAtIndex:4] setOpacity:queueActive ? 0.85f : 0.3f];
        /* zoom: - ---o--- + */
        for (i = 5; i < 7; i++)
            [(CALayer *)[l->buttons objectAtIndex:i] setHidden:!grid];
        if (grid) {
            float zx = w - 150, zw = 104, z = page->zoom > 0 ? page->zoom : 120;
            [(CALayer *)[l->buttons objectAtIndex:5] setFrame:CGRectMake(zx - 22, 14, 16, 16)];
            [(CALayer *)[l->buttons objectAtIndex:6] setFrame:CGRectMake(zx + zw + 8, 14, 16, 16)];
            show(l->rule, CGRectMake(zx, 20.5f, zw, 3));
            show(l->mark, CGRectMake(zx + (z - 80) / 180 * zw - 7, 15, 14, 14));
        }
        break;
    }
    case SNSecTags: {
        show(l->art, CGRectMake(0, 0, w, h));
        [l->art setContents:(id)washTile(itemTitle(it), 160, nil)];
        [l->art setContentsGravity:kCAGravityResize];
        [l->art setCornerRadius:8];
        [l->art setBackgroundColor:NULL];
        show(l->title, CGRectMake(12, 8, w - 24, h - 16));
        [l->title setString:itemTitle(it)];
        break;
    }
    case SNSecHero: {
        PKItem *p = s->payload;
        BOOL artist = [p itemType] == PKTypeArtist;
        float art = h - 8, tx = art + 30, by;
        NSString *line2, *line3;
        NSMutableArray *bits = [NSMutableArray array];
        show(l->art, CGRectMake(0, 4, art, art));
        [self art:l->art cell:l thumb:SNItemThumb(p) size:art round:s->round];
        [l->art setShadowOpacity:0];                      /* (no shadows: offscreen drawing wedges the Cube's driver) */
        show(l->sub2, CGRectMake(tx, h - 30, w - tx, 18));
        [l->sub2 setString:artist ? @"ARTIST" : ([[p typeName] isEqual:@"playlist"] ? @"PLAYLIST" : @"ALBUM")];
        show(l->title, CGRectMake(tx, h - 72, w - tx, 40));
        [l->title setString:[p title] ? [p title] : @""];
        if (artist) {
            NSArray *g = [[p dictionary] objectForKey:@"Genre"], *cty = [[p dictionary] objectForKey:@"Country"];
            for (i = 0; i < (int)[g count] && i < 3; i++)
                [bits addObject:[[g objectAtIndex:i] objectForKey:@"tag"]];
            if ([cty count])
                [bits addObject:[[cty objectAtIndex:0] objectForKey:@"tag"]];
            line2 = [bits componentsJoinedByString:@" \u00B7 "];
            line3 = @"";
        } else {
            line2 = [p parentTitle] ? [p parentTitle] : ([p string:@"summary"] ? @"" : @"");
            if ([p year])
                [bits addObject:[NSString stringWithFormat:@"%d", [p year]]];
            if (SNGenreOf(p))
                [bits addObject:SNGenreOf(p)];
            line3 = [bits componentsJoinedByString:@" \u00B7 "];
        }
        show(l->sub, CGRectMake(tx, h - 98, w - tx, 22));
        [l->sub setString:line2];
        show(l->right, CGRectMake(tx, h - 120, w - tx, 18));
        [l->right setAlignmentMode:kCAAlignmentLeft];
        [l->right setString:line3];
        /* Play (in the accent), Shuffle, Radio, More */
        by = MIN(h - 190, 12);
        {
            CALayer *circle = [l->buttons objectAtIndex:0], *play = [l->buttons objectAtIndex:1];
            CGColorRef ac = CGColorCreateGenericRGB([[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] redComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] greenComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] blueComponent], 0.55f);
            [circle setBackgroundColor:ac];
            CGColorRelease(ac);
            [circle setFrame:CGRectMake(tx, by + 4, 56, 56)];
            [play setFrame:CGRectMake(tx + 15, by + 17, 30, 30)];
            [(CALayer *)[l->buttons objectAtIndex:2] setFrame:CGRectMake(tx + 80, by + 18, 28, 28)];
            [(CALayer *)[l->buttons objectAtIndex:3] setFrame:CGRectMake(tx + 128, by + 18, 28, 28)];
            [(CALayer *)[l->buttons objectAtIndex:3] setHidden:!artist && [[p typeName] isEqual:@"playlist"]];
            [(CALayer *)[l->buttons objectAtIndex:4] setFrame:CGRectMake(tx + 176, by + 18, 28, 28)];
        }
        break;
    }
    case SNSecHeader:
        show(l->title, CGRectMake(0, 12, w * 0.6f, 22));
        [l->title setString:s->title ? [s->title uppercaseString] : @""];
        show(l->rule, CGRectMake(0, 2, w, 1));
        if (s->moreKey)                                 /* the whole list */
            show(l->chev, CGRectMake(w - 22, 13, 20, 20));
        if (s->detail) {
            show(l->right, CGRectMake(w * 0.4f, 13, w * 0.6f, 18));
            [l->right setAlignmentMode:kCAAlignmentRight];
            [l->right setString:s->detail];
        }
        break;
    case SNSecList: {
        NSString *thumb = SNItemThumb(it), *g = [it isKindOfClass:[NSDictionary class]] ? [it objectForKey:@"glyph"] : nil;
        if ([it isKindOfClass:[NSDictionary class]] && [it objectForKey:@"big"]) {   /* a big button: Play Mix */
            CGColorRef ac = CGColorCreateGenericRGB([[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] redComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] greenComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] blueComponent], 0.9f);
            show(l->art, CGRectMake(0, 3, 56, 56));
            [l->art setContents:(id)glyphImage(@"play", 30)];
            [l->art setContentsGravity:kCAGravityCenter];
            [l->art setBackgroundColor:ac];
            [l->art setCornerRadius:28];
            CGColorRelease(ac);
            show(l->title, CGRectMake(72, 30, w - 122, 24));
            [l->title setFont:(CFTypeRef)[[NSFont boldSystemFontOfSize:F(19)] fontName]];
            [l->title setFontSize:F(19)];
            [l->title setString:itemTitle(it)];
            show(l->sub, CGRectMake(72, 9, w - 122, 18));
            [l->sub setString:itemSub(it, s)];
            break;
        }
        [l->art setCornerRadius:0];                    /* (a big button or a placeholder had it before) */
        [l->art setBackgroundColor:NULL];
        [l->art setContentsGravity:kCAGravityResizeAspectFill];
        [l->title setAlignmentMode:kCAAlignmentLeft];
        [l->title setOpacity:1];
        [l->sub setOpacity:1];
        if ([it isKindOfClass:[NSDictionary class]] && [it objectForKey:@"button"]) {   /* a pill: Sign Out */
            CGColorRef ac = [self accentCG:0.95f];
            show(l->art, CGRectMake(w / 2 - 130, 11, 260, 40));
            [l->art setContents:nil];
            [l->art setBackgroundColor:ac];
            [l->art setCornerRadius:20];
            CGColorRelease(ac);
            show(l->title, CGRectMake(w / 2 - 130, 20, 260, 22));
            [l->title setAlignmentMode:kCAAlignmentCenter];
            [l->title setFont:(CFTypeRef)[[NSFont boldSystemFontOfSize:F(16)] fontName]];
            [l->title setFontSize:F(16)];
            [l->title setString:itemTitle(it)];
            break;
        }
        [l->title setFont:(CFTypeRef)[[NSFont systemFontOfSize:F(16)] fontName]];
        [l->title setFontSize:F(16)];
        float tx = (thumb || g || !s->chevron) ? 64 : 0;
        if (thumb || !s->chevron) {
            show(l->art, CGRectMake(0, 7, 48, 48));
            [self art:l->art cell:l thumb:thumb size:48 round:s->round];
            if (!thumb)
                [l->art setContents:(id)glyphImage(g ? g : @"note", 48)];
        } else if (g) {
            show(l->art, CGRectMake(8, 15, 32, 32));
            [l->art setContents:(id)glyphImage(g, 32)];
        }
        {
            NSDictionary *d = [it isKindOfClass:[NSDictionary class]] ? it : nil;
            NSString *sub = itemSub(it, s), *value = [d objectForKey:@"value"], *avatar = [d objectForKey:@"avatar"];
            BOOL dim = [[d objectForKey:@"dim"] boolValue], toggle = [d objectForKey:@"toggle"] != nil;
            BOOL checked = [[d objectForKey:@"checked"] boolValue];
            BOOL chev = s->chevron && !toggle && !checked && !dim && ![d objectForKey:@"nochev"] && ![d objectForKey:@"checked"];
            float rx = w - (chev || checked ? 34 : (toggle ? 62 : 4)), tw = w - tx - 50;
            if (avatar) {                              /* a round picture by the chevron */
                show(l->stars, CGRectMake(rx - 50, 8, 46, 46));
                [self art:l->stars cell:l thumb:avatar size:46 round:YES];
                rx -= 58;
            }
            if ([value length]) {
                float vw = MIN(w * 0.4f, [value sizeWithAttributes:[NSDictionary dictionaryWithObject:
                                                                    [NSFont systemFontOfSize:F(14)] forKey:NSFontAttributeName]].width + 8);
                show(l->right, CGRectMake(rx - vw, 21, vw, 19));
                [l->right setFontSize:F(14)];
                [l->right setAlignmentMode:kCAAlignmentRight];
                [l->right setString:value];
                rx -= vw + 12;
            }
            if (rx - tx - 8 < tw)
                tw = rx - tx - 8;
            show(l->title, CGRectMake(tx, [sub length] ? 30 : 20, tw, 21));
            [l->title setString:itemTitle(it)];
            show(l->sub, CGRectMake(tx, 11, tw, 18));
            [l->sub setString:sub];
            if (dim) {
                [l->title setOpacity:0.45f];
                [l->sub setOpacity:0.6f];
                [l->art setOpacity:0.45f];
            } else
                [l->art setOpacity:1];
            if (toggle) {                              /* the switch: rule is the track, mark the knob */
                BOOL on = [[d objectForKey:@"toggle"] boolValue];
                CGColorRef tc = on ? [self accentCG:0.95f] : CGColorCreateGenericGray(1, 0.22f), kc = CGColorCreateGenericGray(1, 0.95f);
                show(l->rule, CGRectMake(w - 52, 19, 48, 24));
                [l->rule setBackgroundColor:tc];
                [l->rule setCornerRadius:12];
                show(l->mark, CGRectMake(on ? w - 52 + 26 : w - 52 + 2, 21, 20, 20));
                [l->mark setZPosition:1];                  /* over the track */
                [l->mark setBackgroundColor:kc];
                [l->mark setCornerRadius:10];
                CGColorRelease(tc);
                CGColorRelease(kc);
            } else if (checked) {
                show(l->chev, CGRectMake(w - 28, 19, 24, 24));
                [l->chev setContents:(id)glyphImage(@"check", 24)];
            } else if (chev) {
                show(l->chev, CGRectMake(w - 24, 21, 20, 20));
                [l->chev setContents:(id)glyphImage(@"chevron", 20)];
            } else if (!s->chevron)
                show(l->dots, CGRectMake(w - 26, 19, 24, 24));
        }
        break;
    }
    case SNSecBanner: {
        NSImage *img = s->payload;
        CGImageRef ci = [img isKindOfClass:[NSImage class]] ? SNCGImage(img) : NULL;
        if (ci) {
            show(l->art, CGRectMake(w / 2 - 64, h - 134, 128, 128));
            [l->art setContents:(id)ci];
            [l->art setContentsGravity:kCAGravityResizeAspect];
            [l->art setBackgroundColor:NULL];
            [l->art setCornerRadius:0];
            [l->art setOpacity:1];
        }
        show(l->title, CGRectMake(0, h - 172, w, 30));
        [l->title setAlignmentMode:kCAAlignmentCenter];
        [l->title setFont:(CFTypeRef)[[NSFont boldSystemFontOfSize:F(24)] fontName]];
        [l->title setFontSize:F(24)];
        [l->title setString:s->title ? s->title : @""];
        show(l->sub, CGRectMake(0, 0, w, h - 180));
        [l->sub setWrapped:YES];
        [l->sub setAlignmentMode:kCAAlignmentCenter];
        [l->sub setFontSize:F(14)];
        [l->sub setString:s->detail ? s->detail : @""];
        break;
    }
    case SNSecEQ: {
        CGImageRef ci = [self eqImage:s->payload size:CGSizeMake(w, h)];
        show(l->art, CGRectMake(0, 0, w, h));
        [l->art setContents:(id)ci];
        [l->art setContentsGravity:kCAGravityResize];
        [l->art setBackgroundColor:NULL];
        [l->art setOpacity:s->detail ? 0.45f : 1];       /* detail set: the equalizer is off */
        CGImageRelease(ci);
        break;
    }
    case SNSecTracks: {
        PKTrack *t = it;
        BOOL now = playingKey && [[t ratingKey] isEqual:playingKey];
        NSString *by = itemSub(t, s);
        float tx;
        if (s->numbered) {
            show(l->num, CGRectMake(0, 16, 30, 20));
            [l->num setString:now ? @"" : ([t index] ? [NSString stringWithFormat:@"%d", [t index]] : @"")];
            if (now) {
                show(l->mark, CGRectMake(10, 16, 20, 20));
                [l->mark setContents:(id)glyphImage(@"speaker", 20)];
            } else if ([s->popular containsObject:[t ratingKey]]) {
                show(l->mark, CGRectMake(-14, 19, 14, 14));
                [l->mark setContents:(id)glyphImage(@"flame", 14)];
            }
            tx = 44;
        } else {
            show(l->art, CGRectMake(0, 6, 40, 40));
            [self art:l->art cell:l thumb:[t parentThumb] ? [t parentThumb] : [t thumb] size:40 round:NO];
            tx = 54;
        }
        if (!s->numbered && !(s->albumArtist && [by isEqual:s->albumArtist]))
            by = [t parentTitle] ? [NSString stringWithFormat:@"%@ \u2014 %@", by, [t parentTitle]] : by;
        else if (s->albumArtist && [by isEqual:s->albumArtist])
            by = nil;
        show(l->title, CGRectMake(tx, by ? 26 : 16, w - tx - 190, 21));
        [l->title setString:itemTitle(t)];
        [l->title setFont:(CFTypeRef)[(now ? [NSFont boldSystemFontOfSize:F(15)] : [NSFont systemFontOfSize:F(15)]) fontName]];
        [l->title setFontSize:F(15)];
        if (by) {
            show(l->sub, CGRectMake(tx, 8, w - tx - 190, 18));
            [l->sub setString:by];
        }
        if ([t userRating] > 0 && !noRatings) {
            show(l->stars, CGRectMake(w - 170, 20, 64, 12));
            [l->stars setContents:(id)[self starsFor:[t userRating]]];
        }
        if (previewButtons && [t isKindOfClass:[PKTrack class]]) {   /* Preview Buttons: 30 s of it */
            show(l->chev, CGRectMake(w - 204, 14, 24, 24));
            [l->chev setContents:(id)glyphImage(@"play", 18)];
            [l->chev setContentsGravity:kCAGravityCenter];
        }
        show(l->right, CGRectMake(w - 96, 17, 56, 18));
        [l->right setAlignmentMode:kCAAlignmentRight];
        [l->right setString:[t duration] > 0 ? mmss([t duration]) : @""];
        show(l->dots, CGRectMake(w - 26, 14, 24, 24));
        break;
    }
    case SNSecGrid: {
        float tile = w;
        NSString *thumb = SNItemThumb(it);
        BOOL rnd = s->round || (s->roundByType && [it isKindOfClass:[PKItem class]] && [it itemType] == PKTypeArtist);
        BOOL menu = it && ![it isKindOfClass:[NSDictionary class]] && ![[it typeName] isEqual:@"directory"];
        float tw = menu ? tile - 26 : tile;
        show(l->art, CGRectMake(0, h - tile, tile, tile));
        [self art:l->art cell:l thumb:thumb size:tile round:rnd];
        if (!thumb && [it isKindOfClass:[NSDictionary class]] && [it objectForKey:@"glyph"]) {   /* a builder */
            [l->art setContents:(id)washTile(itemTitle(it), tile > 200 ? 240 : 160, [it objectForKey:@"glyph"])];
            [l->art setContentsGravity:kCAGravityResizeAspectFill];
            [l->art setBackgroundColor:NULL];
        } else if (!thumb && isStation(it)) {          /* a station: a colour wash with the radio glyph */
            [l->art setContents:(id)stationTile(itemTitle(it), tile > 200 ? 240 : 160)];
            [l->art setContentsGravity:kCAGravityResizeAspectFill];
            [l->art setBackgroundColor:NULL];
        } else if (!thumb) {                           /* no picture: a glyph on a tinted tile */
            CGColorRef bg = CGColorCreateGenericGray(1, 0.10f);
            [l->art setContents:(id)glyphImage(rnd ? @"person" : @"library", floorf(tile * 0.36f))];
            [l->art setContentsGravity:kCAGravityCenter];
            [l->art setBackgroundColor:bg];
            CGColorRelease(bg);
            [l->art setCornerRadius:rnd ? tile / 2 : 4];
        } else {
            [l->art setContentsGravity:kCAGravityResizeAspectFill];
            [l->art setBackgroundColor:NULL];
            [l->art setCornerRadius:rnd ? 0 : 4];
        }
        /* names under it, the menu's dots beside them */
        [l->title setAlignmentMode:rnd ? kCAAlignmentCenter : kCAAlignmentLeft];
        [l->sub setAlignmentMode:rnd ? kCAAlignmentCenter : kCAAlignmentLeft];
        if (tile < 130) {                                /* small: names get the width, the dots sit on the picture */
            show(l->title, CGRectMake(0, 22, tile, 20));
            show(l->sub, CGRectMake(0, 4, tile, 17));
            if (menu)
                show(l->dots, CGRectMake(tile - 26, h - tile + 2, 24, 24));
        } else {
            show(l->title, CGRectMake(rnd && menu ? 26 : 0, 22, rnd ? tile - 2 * (tile - tw) : tw, 20));
            show(l->sub, CGRectMake(rnd && menu ? 26 : 0, 4, rnd ? tile - 2 * (tile - tw) : tw, 17));
            if (menu)
                show(l->dots, CGRectMake(tile - 24, 12, 24, 24));
        }
        [l->title setString:itemTitle(it)];
        [l->sub setString:itemSub(it, s)];
        if (page && page->picked && [it respondsToSelector:@selector(ratingKey)] &&
            [page->picked containsObject:[it ratingKey]]) {   /* picked for a mix: a tick */
            CGColorRef ac = CGColorCreateGenericRGB([[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] redComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] greenComponent],
                                                    [[accent colorUsingColorSpaceName:NSDeviceRGBColorSpace] blueComponent], 0.95f);
            show(l->mark, CGRectMake(6, h - 34, 28, 28));
            [l->mark setContents:(id)glyphImage(@"check", 18)];
            [l->mark setContentsGravity:kCAGravityCenter];
            [l->mark setBackgroundColor:ac];
            [l->mark setCornerRadius:14];
            CGColorRelease(ac);
            [l->art setOpacity:0.6f];
        } else {
            [l->mark setBackgroundColor:NULL];
            [l->art setOpacity:1];
        }
        [l->dots setContents:(id)glyphImage(tile < 130 ? @"vmore+shadow" : @"vmore", 24)];   /* on a picture: its shadow drawn in */
        [l->dots setOpacity:tile < 130 ? 0.95f : 0.6f];
        break;
    }
    case SNSecHBar: {
        CGRect track = CGRectMake(0, 1, w, 10);
        show(l->rule, track);
        show(l->mark, SNKnobRect(track, NO, s->contentW, w, s->hscroll));
        break;
    }
    case SNSecText:
        show(l->title, CGRectMake(0, 0, w, h));
        [l->title setString:s->payload ? s->payload : @""];
        break;
    case SNSecFooter:
        show(l->title, CGRectMake(0, 4, w - 140, 18));
        [l->title setFontSize:F(13)];
        [l->title setString:s->title ? s->title : @""];
        if (s->detail) {
            NSDictionary *a = [NSDictionary dictionaryWithObject:[NSFont systemFontOfSize:F(11)] forKey:NSFontAttributeName];
            float bw = [s->detail sizeWithAttributes:a].width + 14;
            show(l->right, CGRectMake(w - bw, 4, bw, 17));
            [l->right setString:s->detail];
        }
        break;
    case SNSecNote:
        show(l->title, CGRectMake(0, 0, w, 24));
        [l->title setFontSize:F(15)];
        [l->title setString:s->title ? s->title : @""];
        break;
    default:
        break;
    }
}

/* Gives the cells in view a layer, takes them from the ones that left. */
- (void)updateVisible:(BOOL)reconfigure
{
    float H = [self viewH], top = [self pageScroll] - 150, bottom = top + H + 300, W = [self pageWidth];
    NSMutableSet *want = [NSMutableSet set];
    NSEnumerator *e;
    NSNumber *k;
    int i;
    [CATransaction begin];
    noAnimations();
    for (i = 0; i < ncells; i++) {
        CGRect f = cells[i].frame;
        if (f.origin.y + f.size.height < top || f.origin.y > bottom ||
            f.origin.x + f.size.width < -60 || f.origin.x > W + 60)        /* shelf tiles out to the side */
            continue;
        [want addObject:[NSNumber numberWithInt:i]];
        {   /* not loaded yet: ask for its page of 100 (once) */
            SNSection *s = cells[i].sec;
            int ix = cells[i].index;
            if (ix < (int)[s->items count] && [s->items objectAtIndex:ix] == (id)[NSNull null]) {
                if (!s->asked)
                    s->asked = [[NSMutableIndexSet alloc] init];
                if (![s->asked containsIndex:ix / 100]) {
                    [s->asked addIndex:ix / 100];
                    [target browserNeed:s from:ix / 100 * 100];
                }
            }
        }
    }
    e = [[live allKeys] objectEnumerator];
    while ((k = [e nextObject]))
        if (![want containsObject:k]) {
            SNCellLayer *l = [live objectForKey:k];
            [l setHidden:YES];
            [pools[l->kind] addObject:l];
            [live removeObjectForKey:k];
        }
    e = [want objectEnumerator];
    while ((k = [e nextObject])) {
        SNCellLayer *l = [live objectForKey:k];
        SNCell *c = &cells[[k intValue]];
        BOOL fresh = l == nil;
        if (fresh) {
            l = [self layerFor:c->kind];
            [live setObject:l forKey:k];
        }
        {
            CGRect f = c->frame;
            [l setFrame:CGRectMake(f.origin.x, docH - f.origin.y - f.size.height, f.size.width, f.size.height)];
        }
        if (fresh || reconfigure || c->kind == SNSecHBar)
            [self configure:l cell:c];
    }
    [CATransaction commit];
    SNKick(self);
}

/* ---- the mouse and the keyboard ---- */

- (int)cellAt:(NSPoint)p local:(CGPoint *)lp      /* lp: y up from the cell's bottom */
{
    float dx = p.x - SIDEBAR_W, dy = [self viewH] - p.y + [self pageScroll];
    int i;
    for (i = 0; i < ncells; i++) {
        CGRect f = cells[i].frame;
        if (dx >= f.origin.x && dx < f.origin.x + f.size.width && dy >= f.origin.y && dy < f.origin.y + f.size.height) {
            if (lp)
                *lp = CGPointMake(dx - f.origin.x, f.origin.y + f.size.height - dy);
            return i;
        }
    }
    return -1;
}

- (void)setFontScale:(float)f
{
    NSEnumerator *e;
    CALayer *l;
    int k;
    if (f == fs)
        return;
    fs = f;
    /* the pooled rows were made at the old sizes: make them again */
    e = [live objectEnumerator];
    while ((l = [e nextObject]))
        [l removeFromSuperlayer];
    [live removeAllObjects];
    for (k = 0; k < SNSecKinds; k++) {
        e = [pools[k] objectEnumerator];
        while ((l = [e nextObject]))
            [l removeFromSuperlayer];
        [pools[k] removeAllObjects];
    }
    if (page)
        [self rebuild];
}

- (void)setOneClickPlay:(BOOL)yn { oneClick = yn; }
- (void)setPreviewButtons:(BOOL)yn { previewButtons = yn; [self updateVisible:YES]; }
- (void)setShowRatings:(BOOL)yn { noRatings = !yn; [self updateVisible:YES]; }
- (void)setGridScale:(float)f { gridScale = f > 0.5f ? f : 1; if (page) [self rebuild]; }
- (float)gridScale { return gridScale; }

/* p in cell i's coordinates (y up from its bottom), wherever p is */
- (CGPoint)localPoint:(NSPoint)p cell:(int)i
{
    float dx = p.x - SIDEBAR_W, dy = [self viewH] - p.y + [self pageScroll];
    CGRect f = cells[i].frame;
    return CGPointMake(dx - f.origin.x, f.origin.y + f.size.height - dy);
}

- (void)select:(int)i
{
    selected = i;
    [self updateVisible:YES];
}

/* No title bar: dragging the top of the window moves it. YES if it moved (else it was a click). */
- (BOOL)dragWindow:(NSEvent *)e { return SNDragWindow(self, e); }

- (void)refreshArt
{
    [roundCache removeAllObjects];                  /* fresh CGImages: fresh textures */
    [shownBackdrop release];
    shownBackdrop = nil;
    [self showBackdrop];
    [self updateVisible:YES];
}

- (void)setQueueActive:(BOOL)yn
{
    if (queueActive != yn) {
        queueActive = yn;
        [self updateVisible:YES];
    }
}

- (void)sectionUpdated:(SNSection *)s
{
    if (page && [page->sections indexOfObjectIdenticalTo:s] != NSNotFound)
        [self updateVisible:YES];
}

/* scrolls so the i-th letter's first item is at the top */
- (void)jumpToLetter:(int)i
{
    int idx, k;
    if (!page || i < 0 || i >= (int)[page->letters count] || !page->alphaSec)
        return;
    idx = [[[page->letters objectAtIndex:i] objectForKey:@"index"] intValue];
    for (k = 0; k < ncells; k++)
        if (cells[k].sec == page->alphaSec && cells[k].index == idx) {
            page->scroll = cells[k].frame.origin.y - HEADER_H - 8;
            [self placeContent];
            return;
        }
}

- (int)letterAt:(NSPoint)p
{
    int n = page ? MIN((int)[page->letters count], 40) : 0;
    float top = [self viewH] - HEADER_H - 8, step = n ? MIN(18, (top - 8) / n) : 0;
    int i = step > 0 ? (int)((top - p.y) / step) : -1;
    return i < 0 ? 0 : (i >= n ? n - 1 : i);
}

/* zoom: tiles at least z wide; keeps the first tile in view at the top */
- (void)setZoom:(float)z
{
    int k, first = -1;
    SNSection *g = nil;
    if (!page)
        return;
    z = z < 80 ? 80 : (z > 260 ? 260 : z);
    if (fabsf(z - page->zoom) < 1)
        return;
    for (k = 0; k < ncells; k++)                    /* the first grid tile on screen */
        if ((cells[k].kind == SNSecGrid || cells[k].kind == SNSecTags) &&
            cells[k].frame.origin.y + cells[k].frame.size.height > [self pageScroll] + HEADER_H) {
            first = cells[k].index;
            g = cells[k].sec;
            break;
        }
    page->zoom = z;
    [self rebuild];
    for (k = 0; g && k < ncells; k++)
        if (cells[k].sec == g && cells[k].index == first) {
            page->scroll = first ? cells[k].frame.origin.y - HEADER_H - 8 : 0;
            [self placeContent];
            break;
        }
    [target browserZoomed:page];
}

/* a shelf scrolled sideways: its tiles move, its bar follows */
- (void)shelf:(SNSection *)s scrollTo:(float)x
{
    int i;
    float maxH = s->contentW - ([self pageWidth] - 2 * PAD);
    s->hscroll = x > maxH ? maxH : (x < 0 ? 0 : x);
    for (i = 0; i < ncells; i++)
        if (cells[i].sec == s && cells[i].kind == SNSecGrid)
            cells[i].frame.origin.x = cells[i].bx - s->hscroll;
    [self updateVisible:NO];
}

- (void)mouseDown:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    float H = [self viewH], top = [self sideTop];
    CGPoint lp;
    int i;
    [[self window] makeFirstResponder:self];
    hdragCell = -1;
    if (windowControls && p.x < 12 + 3 * 21 && p.y > H - 26) {      /* close, minimise, zoom */
        for (i = 0; i < 3; i++)
            if (p.x >= 9 + i * 21 && p.x < 9 + i * 21 + 20)
                [target browserWindowButton:i];
        return;
    }
    if (p.x < SIDEBAR_W) {
        if (p.y > top - 72) {
            if (windowControls && [self dragWindow:e])
                return;
            if (p.y > top - 72 && p.y < top - 16)
                [target browserLibraryMenu:e];
            return;
        }
        for (i = 0; i < SNTabCount; i++)
            if (p.y >= top - 118 - i * 42 && p.y < top - 118 - i * 42 + 36)
                [target browserTab:i];
        return;
    }
    if (p.y > H - HEADER_H) {
        if (windowControls && [self dragWindow:e])
            return;
        if (canGoBack && p.x < SIDEBAR_W + 50)
            [target browserBack];
        return;
    }
    if (page && [page->letters count] && docH > H && p.x > [self bounds].size.width - 38 &&
        p.x < [self bounds].size.width - 15) {
        railDrag = YES;
        [self jumpToLetter:[self letterAt:p]];
        return;
    }
    if ([vbar hit:NSPointToCGPoint(p)]) {
        if (page) {
            page->scroll = [vbar mouseDown:NSPointToCGPoint(p)];
            [self placeContent];
        }
        return;
    }
    if ((i = [self cellAt:p local:&lp]) < 0)
        return;
    {
        SNCell *c = &cells[i];
        id it = c->index < (int)[c->sec->items count] ? [c->sec->items objectAtIndex:c->index] : nil;
        float w = c->frame.size.width;
        if (it == (id)[NSNull null])
            return;
        switch (c->kind) {
        case SNSecToolbar: {
            SNCellLayer *l = [live objectForKey:[NSNumber numberWithInt:i]];
            NSEnumerator *be = [l->buttons objectEnumerator];
            CALayer *b;
            float z = page->zoom > 0 ? page->zoom : 120;
            if (![l->mark isHidden] && CGRectContainsPoint(CGRectInset([l->rule frame], -8, -12), lp)) {
                zoomCell = i;                            /* drag the zoom knob */
                [self mouseDragged:e];
                return;
            }
            while ((b = [be nextObject]))
                if (![b isHidden] && CGRectContainsPoint(CGRectInset([b frame], -8, -8), lp)) {
                    NSString *a = [b valueForKey:@"action"];
                    if ([a isEqual:@"addqueue"] && !queueActive)
                        [self setStatus:@"Nothing is playing: Play starts this list"];
                    else if ([a isEqual:@"minus"])
                        [self setZoom:z - 30];
                    else if ([a isEqual:@"plus"])
                        [self setZoom:z + 30];
                    else
                        [target browserToolbar:a page:page];
                    return;
                }
            break;
        }
        case SNSecTags:
            [target browserOpen:it section:c->sec];
            break;
        case SNSecHero: {
            SNCellLayer *l = [live objectForKey:[NSNumber numberWithInt:i]];
            NSEnumerator *be = [l->buttons objectEnumerator];
            CALayer *b;
            while ((b = [be nextObject]))
                if (![b isHidden] && CGRectContainsPoint(CGRectInset([b frame], -6, -6), lp)) {
                    [target browserHero:[b valueForKey:@"action"] page:page event:e];
                    return;
                }
            break;
        }
        case SNSecHeader:
            if (c->sec->moreKey)
                [target browserMore:c->sec];
            break;
        case SNSecHBar: {
            CGRect track = CGRectMake(0, 1, w, 10), k = SNKnobRect(track, NO, c->sec->contentW, w, c->sec->hscroll);
            if (lp.x >= k.origin.x - 3 && lp.x <= k.origin.x + k.size.width + 3) {
                hdragCell = i;                          /* drag the knob */
                hgrab = lp.x - k.origin.x;
            } else                                      /* a page to that side */
                [self shelf:c->sec scrollTo:c->sec->hscroll + (lp.x < k.origin.x ? -1 : 1) * w * 0.9f];
            break;
        }
        case SNSecList:
            if (!c->sec->chevron && lp.x > w - 34)
                [target browserMenu:it section:c->sec event:e];
            else if ([e modifierFlags] & NSControlKeyMask)
                [target browserMenu:it section:c->sec event:e];
            else
                [target browserOpen:it section:c->sec];
            break;
        case SNSecGrid: {
            float tile = w;
            BOOL menu = it && ![it isKindOfClass:[NSDictionary class]] && ![[it typeName] isEqual:@"directory"];
            BOOL onDots = tile < 130 ? (lp.x > tile - 30 && lp.y > c->frame.size.height - tile && lp.y < c->frame.size.height - tile + 28)
                                     : (lp.x > tile - 30 && lp.y < 44);
            if ((menu && onDots) || ([e modifierFlags] & NSControlKeyMask))
                [target browserMenu:it section:c->sec event:e];
            else
                [target browserOpen:it section:c->sec];
            break;
        }
        case SNSecTracks:
            if (previewButtons && lp.x > w - 208 && lp.x < w - 176 && [it isKindOfClass:[PKTrack class]])
                [target browserPreview:it];
            else if (lp.x > w - 34 || ([e modifierFlags] & NSControlKeyMask))
                [target browserMenu:it section:c->sec event:e];
            else if ([e clickCount] >= 2 || oneClick)
                [target browserPlayTrack:it section:c->sec];
            else
                [self select:i];
            break;
        case SNSecEQ:
            eqCell = i;
            eqBand = (int)floorf((lp.x - EQ_LEFT) / ((w - EQ_LEFT) / 10));
            [self eqAt:lp cell:i done:NO];
            break;
        case SNSecText:
            c->sec->expanded = !c->sec->expanded;
            page->scroll = [self pageScroll];
            [self rebuild];
            break;
        default:
            break;
        }
    }
}

- (void)rightMouseDown:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    int i = p.x > SIDEBAR_W ? [self cellAt:p local:NULL] : -1;
    if (i >= 0 && (cells[i].kind == SNSecList || cells[i].kind == SNSecGrid || cells[i].kind == SNSecTracks)) {
        SNCell *c = &cells[i];
        if (c->index < (int)[c->sec->items count])
            [target browserMenu:[c->sec->items objectAtIndex:c->index] section:c->sec event:e];
    }
}

- (void)mouseDragged:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (railDrag) {
        [self jumpToLetter:[self letterAt:p]];
    } else if (zoomCell >= 0 && zoomCell < ncells && page) {
        SNCellLayer *l = [live objectForKey:[NSNumber numberWithInt:zoomCell]];
        CGRect r = [l->rule frame];
        float lx = p.x - SIDEBAR_W - cells[zoomCell].frame.origin.x;
        if (l)
            [self setZoom:80 + (lx - r.origin.x) / r.size.width * 180];
    } else if (eqCell >= 0 && eqCell < ncells) {        /* the band clicked first, wherever the pointer goes */
        SNCell *c = &cells[eqCell];
        float colW = (c->frame.size.width - EQ_LEFT) / 10;
        CGPoint lp = CGPointMake(EQ_LEFT + (eqBand + 0.5f) * colW, [self localPoint:p cell:eqCell].y);
        [self eqAt:lp cell:eqCell done:NO];
    } else if ([vbar dragging] && page) {
        page->scroll = [vbar mouseDragged:NSPointToCGPoint(p)];
        [self placeContent];
    } else if (hdragCell >= 0 && hdragCell < ncells) {
        SNCell *c = &cells[hdragCell];
        float w = c->frame.size.width, lx = p.x - SIDEBAR_W - c->frame.origin.x;
        CGRect k = SNKnobRect(CGRectMake(0, 1, w, 10), NO, c->sec->contentW, w, c->sec->hscroll);
        float room = w - k.size.width;
        if (room > 0)
            [self shelf:c->sec scrollTo:(lx - hgrab) / room * (c->sec->contentW - w)];
    }
}

- (void)mouseUp:(NSEvent *)e
{
    [vbar mouseUp];
    if (eqCell >= 0 && eqCell < ncells)
        [target browserEQ:cells[eqCell].sec done:YES];
    eqCell = -1;
    hdragCell = -1;
    zoomCell = -1;
    railDrag = NO;
}

- (void)scrollWheel:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (fabs([e deltaX]) > fabs([e deltaY])) {      /* sideways: the shelf under the pointer */
        int i = [self cellAt:p local:NULL];
        if (i >= 0 && cells[i].sec->kind == SNSecShelf)
            [self shelf:cells[i].sec scrollTo:cells[i].sec->hscroll - [e deltaX] * 28];
        return;
    }
    [self scrollBy:-[e deltaY] * 28];
}

- (void)keyDown:(NSEvent *)e
{
    NSString *ch = [e charactersIgnoringModifiers];
    unichar c = [ch length] ? [ch characterAtIndex:0] : 0;
    float H = [self viewH];
    switch (c) {
    case NSUpArrowFunctionKey:    [self scrollBy:-60]; break;
    case NSDownArrowFunctionKey:  [self scrollBy:60]; break;
    case NSPageUpFunctionKey:     [self scrollBy:-(H - 100)]; break;
    case NSPageDownFunctionKey:   [self scrollBy:H - 100]; break;
    case NSHomeFunctionKey:       [self scrollBy:-docH]; break;
    case NSEndFunctionKey:        [self scrollBy:docH]; break;
    case 27:
    case NSDeleteCharacter:
        if (canGoBack)
            [target browserBack];
        break;
    case '\r':
        if (selected >= 0 && selected < ncells && cells[selected].kind == SNSecTracks)
            [target browserPlayTrack:[cells[selected].sec->items objectAtIndex:cells[selected].index]
                             section:cells[selected].sec];
        break;
    default:
        [target browserKey:e];
    }
}
@end
