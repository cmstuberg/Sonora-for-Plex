#import "SNSheetView.h"
#import "SNNowPlayingView.h"       /* SNGlyph, SNCGImage, SNKick, SNScroller */

#define ROW_H     44.0f
#define SUB_H     58.0f
#define SEP_H     13.0f
#define TOP_H     50.0f
#define CLOSE_H   50.0f

static SNSheetView *shown;

static CGImageRef sheetGlyph(NSString *name)
{
    static NSMutableDictionary *cache;
    id img;
    if (!name)
        return NULL;
    if (!cache)
        cache = [[NSMutableDictionary alloc] init];
    if (!(img = [cache objectForKey:name])) {
        img = (id)SNCGImage(SNGlyph(name, 24));
        if (img)
            [cache setObject:img forKey:name];
    }
    return (CGImageRef)img;
}

static CATextLayer *label(float size, BOOL bold, float alpha)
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

static CALayer *plainLayer(void)
{
    CALayer *l = [CALayer layer];
    [l setAnchorPoint:CGPointMake(0, 0)];
    return l;
}

/* an icon for a menu item, by what it does */
static NSString *glyphFor(NSMenuItem *it)
{
    static NSDictionary *map;
    NSString *a = [it action] ? NSStringFromSelector([it action]) : nil;
    if (!map)
        map = [[NSDictionary alloc] initWithObjectsAndKeys:
               @"play", @"miPlay:", @"play", @"qmPlay:", @"shuffle", @"miShuffle:", @"radio", @"miRadio:",
               @"playnext", @"miPlayNext:", @"playnext", @"qmPlayNext:", @"upnext", @"miUpNext:",
               @"addqueue", @"miAdd:", @"addqueue", @"qmAdd:", @"disc", @"miGoAlbum:", @"person", @"miGoArtist:",
               @"disc", @"goToAlbum:", @"person", @"goToArtist:", @"plus", @"miNewPlaylist:",
               @"library", @"miAddToPlaylist:", @"x", @"qmRemove:", @"library", @"sectionChosen:",
               @"speaker", @"toggleLevelingMenu:", @"grid", @"viewGrid:", @"list", @"viewList:",
               @"tag", @"filterField:", @"x", @"filterRemove:", @"filter", @"filterFlip:",
               @"download", @"miDownload:", @"x", @"miRemoveDownload:", @"disc", @"miOpen:",
               @"play", @"miPlayDownload:", @"shuffle", @"miShuffleDownload:", nil];
    if ([it hasSubmenu])
        return @"playlistadd";
    return a ? [map objectForKey:a] : nil;
}

@interface SNSheetView (Private)
- (void)render:(int)dir;
- (void)place;
@end

@implementation SNSheetView

+ (SNSheetView *)current { return shown; }

/* One sheet for the whole session, hidden between menus. A new layer-hosting view per
 * menu meant a new OpenGL context made and destroyed each time; on the Cube's GeForce
 * (10.5's driver) that churn is what wedged the driver (CAViewDraw -> gldFinish ->
 * io_connect_map_memory) seconds after a menu or two. */
static SNSheetView *spare;

+ (SNSheetView *)showMenu:(NSMenu *)m in:(NSView *)root
{
    SNSheetView *v;
    [shown dismiss];
    if (!spare) {
        spare = [[SNSheetView alloc] initWithFrame:[root bounds]];
        [spare setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    }
    v = spare;
    [NSObject cancelPreviousPerformRequestsWithTarget:v selector:@selector(hideNow) object:nil];
    if ([v superview] != root) {                 /* first time, or the window was made again (title bar) */
        [v removeFromSuperview];
        [root addSubview:v];                     /* on top of everything */
    }
    [v setFrame:[root bounds]];
    [v->menus removeAllObjects];
    v->closing = NO;
    v->hover = -1;
    [v->hilite setHidden:YES];
    v->scroll = 0;
    v->docH = 0;
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    [v->dim setOpacity:1];
    [CATransaction commit];
    [v setHidden:NO];
    if ([[root window] firstResponder] != v) {          /* (reopened while open: keep the one from before) */
        [v->previous release];
        v->previous = [[[root window] firstResponder] retain];
    }
    [v->menus addObject:m];
    [v render:0];
    [[v window] makeFirstResponder:v];
    shown = v;
    NSLog(@"Sonora: in-window menu \u201C%@\u201D opened", [[m itemArray] count] ? [[[m itemArray] objectAtIndex:0] title] : @"");
    {   /* in: the dim fades, the panel rises */
        CABasicAnimation *f = [CABasicAnimation animationWithKeyPath:@"opacity"];
        CABasicAnimation *u = [CABasicAnimation animationWithKeyPath:@"position"];
        CGPoint at = [v->panel position];
        [f setFromValue:[NSNumber numberWithFloat:0]];
        [f setToValue:[NSNumber numberWithFloat:1]];
        [f setDuration:0.2];
        [u setFromValue:[NSValue valueWithPoint:NSMakePoint(at.x, at.y - v->panelH)]];
        [u setToValue:[NSValue valueWithPoint:NSPointFromCGPoint(at)]];
        [u setDuration:0.22];
        [u setTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        [v->dim addAnimation:f forKey:@"in"];
        [v->panel addAnimation:u forKey:@"in"];
    }
    SNKick(v);
    return v;
}

+ (SNSheetView *)askText:(NSString *)title in:(NSView *)root target:(id)t action:(SEL)a
{
    return [self askText:title in:root target:t action:a secure:NO];
}

+ (SNSheetView *)askText:(NSString *)title in:(NSView *)root target:(id)t action:(SEL)a secure:(BOOL)secure
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    SNSheetView *v;
    NSRect b = [root bounds];
    [[m addItemWithTitle:title action:nil keyEquivalent:@""] setEnabled:NO];
    v = [self showMenu:m in:root];
    v->docH = 64;                                    /* room for the field */
    [v place];
    v->fieldTarget = t;
    v->fieldAction = a;
    v->field = [[(secure ? [NSSecureTextField class] : [NSTextField class]) alloc] initWithFrame:NSMakeRect(floorf((b.size.width - v->panelW) / 2) + 24,
                                                             CLOSE_H + 18, v->panelW - 48, 26)];
    [v->field setFont:[NSFont systemFontOfSize:15]];
    [[v->field cell] setScrollable:YES];
    [v->field setTarget:v];
    [v->field setAction:@selector(fieldDone:)];
    [v->field setAutoresizingMask:NSViewMinXMargin | NSViewMaxXMargin];
    [root addSubview:v->field];                      /* above the sheet: a layer-hosting view can't hold it */
    [[v window] makeFirstResponder:v->field];
    return v;
}

- (void)fieldDone:(id)sender
{
    NSString *text = [[[field stringValue] copy] autorelease];
    id t = fieldTarget;
    SEL a = fieldAction;
    [self dismiss];
    if ([text length] && t)
        [t performSelector:a withObject:text];
}

- (id)initWithFrame:(NSRect)f
{
    if ((self = [super initWithFrame:f])) {
        CALayer *root = [CALayer layer];
        CGColorRef d = CGColorCreateGenericGray(0, 0.55f), pc = CGColorCreateGenericGray(0.13f, 0.97f);
        CGColorRef hl = CGColorCreateGenericGray(1, 0.10f), rc = CGColorCreateGenericGray(1, 0.12f);
        menus = [[NSMutableArray alloc] init];
        rows = [[NSMutableArray alloc] init];
        hover = -1;
        [self setLayer:root];
        [self setWantsLayer:YES];
        dim = plainLayer();
        [dim setBackgroundColor:d];
        [root addSublayer:dim];
        panel = plainLayer();
        [panel setBackgroundColor:pc];
        [panel setCornerRadius:12];
        /* (no shadow: Core Animation would draw it through an offscreen buffer) */
        [root addSublayer:panel];
        title = label(15, NO, 0.95f);
        [title setAlignmentMode:kCAAlignmentCenter];
        [panel addSublayer:title];
        backBtn = plainLayer();
        [backBtn setContents:(id)SNCGImage(SNGlyph(@"back", 22))];
        [panel addSublayer:backBtn];
        rule = plainLayer();
        [rule setBackgroundColor:rc];
        [panel addSublayer:rule];
        clip = plainLayer();
        [clip setMasksToBounds:YES];
        [panel addSublayer:clip];
        content = plainLayer();
        [clip addSublayer:content];
        hilite = plainLayer();
        [hilite setBackgroundColor:hl];
        [hilite setCornerRadius:6];
        [hilite setHidden:YES];
        [content addSublayer:hilite];
        closeLabel = label(15, NO, 0.95f);
        [closeLabel setAlignmentMode:kCAAlignmentCenter];
        [closeLabel setString:@"Close"];
        [panel addSublayer:closeLabel];
        bar = [[SNScroller alloc] initVertical:YES in:panel];
        CGColorRelease(d);
        CGColorRelease(pc);
        CGColorRelease(hl);
        CGColorRelease(rc);
        {
            NSTrackingArea *ta = [[[NSTrackingArea alloc] initWithRect:NSZeroRect
                options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                  owner:self userInfo:nil] autorelease];
            [self addTrackingArea:ta];
        }
    }
    return self;
}

- (void)dealloc
{
    [menus release];
    [rows release];
    [bar release];
    free(rowY);
    free(rowH);
    [super dealloc];
}

- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (NSMenu *)menu { return [menus lastObject]; }

/* the rows of the menu now shown, its title, and the panel's size */
- (void)render:(int)dir
{
    NSMenu *m = [self menu];
    NSArray *items = [m itemArray];
    NSString *head = nil;
    int i, first = 0;
    float y = 6;
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    {
        NSArray *old = [[[content sublayers] copy] autorelease];
        NSEnumerator *e = [old objectEnumerator];
        CALayer *l;
        while ((l = [e nextObject]))
            if (l != hilite)
                [l removeFromSuperlayer];
    }
    [rows removeAllObjects];
    if ([items count] && ![[items objectAtIndex:0] isEnabled] && ![[items objectAtIndex:0] action] &&
        ![[items objectAtIndex:0] isSeparatorItem]) {
        head = [[items objectAtIndex:0] title];
        first = 1;
        while (first < (int)[items count] && [[items objectAtIndex:first] isSeparatorItem])
            first++;
    }
    if (!head && [menus count] > 1)
        head = [m title];
    [title setString:head ? head : @""];
    for (i = first; i < (int)[items count]; i++) {
        NSMenuItem *it = [items objectAtIndex:i];
        if ([it isHidden] || ([it isSeparatorItem] && (![rows count] || [[rows lastObject] isSeparatorItem])))
            continue;
        [rows addObject:it];
    }
    while ([rows count] && [[rows lastObject] isSeparatorItem])
        [rows removeLastObject];
    nrows = (int)[rows count];
    rowY = realloc(rowY, (nrows + 1) * sizeof(float));
    rowH = realloc(rowH, (nrows + 1) * sizeof(float));
    for (i = 0; i < nrows; i++) {
        NSMenuItem *it = [rows objectAtIndex:i];
        rowY[i] = y;
        rowH[i] = [it isSeparatorItem] ? SEP_H : ([[it toolTip] length] ? SUB_H : ROW_H);
        y += rowH[i];
    }
    docH = y + 6;
    scroll = 0;
    hover = -1;
    [CATransaction commit];
    [self place];
    if (dir) {
        CABasicAnimation *s = [CABasicAnimation animationWithKeyPath:@"transform"];
        [s setFromValue:[NSValue valueWithCATransform3D:CATransform3DMakeTranslation(dir * 60, 0, 0)]];
        [s setToValue:[NSValue valueWithCATransform3D:CATransform3DIdentity]];
        [s setDuration:0.2];
        [content addAnimation:s forKey:@"slide"];
    }
}

/* lays the panel and rows out for the window's size and the scroll */
- (void)place
{
    NSRect b = [self bounds];
    float W = b.size.width, H = b.size.height, px;
    int k;
    CGColorRef rc = CGColorCreateGenericGray(1, 0.12f);
    panelW = MIN(W - 24, 640);
    panelH = MIN(H - 40, TOP_H + docH + CLOSE_H);
    listH = panelH - TOP_H - CLOSE_H;
    if (scroll > docH - listH)
        scroll = docH - listH;
    if (scroll < 0)
        scroll = 0;
    px = floorf((W - panelW) / 2);
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    [dim setFrame:NSRectToCGRect(b)];
    [panel setFrame:CGRectMake(px, -12, panelW, panelH + 12)];       /* bottom corners off the edge */
    [title setFrame:CGRectMake(50, 12 + panelH - TOP_H + 14, panelW - 100, 22)];
    [backBtn setFrame:CGRectMake(14, 12 + panelH - TOP_H + 13, 22, 22)];
    [backBtn setHidden:[menus count] < 2];
    [rule setFrame:CGRectMake(0, 12 + CLOSE_H, panelW, 1)];
    [closeLabel setFrame:CGRectMake(0, 12 + 15, panelW, 22)];
    [clip setFrame:CGRectMake(0, 12 + CLOSE_H + 1, panelW, listH - 1)];
    [content setFrame:CGRectMake(0, listH - 1 - docH + scroll, panelW, docH)];
    /* the rows (drawn once per render; frames from the top of the document) */
    if ([[content sublayers] count] <= 1) {
        for (k = 0; k < nrows; k++) {
            NSMenuItem *it = [rows objectAtIndex:k];
            float top = docH - rowY[k], h = rowH[k];
            if ([it isSeparatorItem]) {
                CALayer *r = plainLayer();
                [r setBackgroundColor:rc];
                [r setFrame:CGRectMake(16, top - h / 2, panelW - 32, 1)];
                [content addSublayer:r];
                continue;
            }
            {
                NSString *g = glyphFor(it);
                CATextLayer *t = label(15, NO, [it isEnabled] ? 1.0f : 0.4f), *sub;
                float tx = g ? 58 : 24;
                if (g) {
                    CALayer *gl = plainLayer();
                    [gl setContents:(id)sheetGlyph(g)];
                    [gl setFrame:CGRectMake(20, top - h / 2 - 12, 24, 24)];
                    [gl setOpacity:[it isEnabled] ? 0.85f : 0.35f];
                    [content addSublayer:gl];
                }
                [t setString:[it title]];
                if ([[it toolTip] length]) {
                    [t setFrame:CGRectMake(tx, top - 28, panelW - tx - 60, 20)];
                    sub = label(12, NO, 0.55f);
                    [sub setString:[it toolTip]];
                    [sub setFrame:CGRectMake(tx, top - 46, panelW - tx - 60, 16)];
                    [content addSublayer:sub];
                } else
                    [t setFrame:CGRectMake(tx, top - h / 2 - 10, panelW - tx - 60, 20)];
                [content addSublayer:t];
                if ([it hasSubmenu] || [it state] == NSOnState) {
                    CALayer *c = plainLayer();
                    [c setContents:(id)SNCGImage(SNGlyph([it hasSubmenu] ? @"chevron" : @"check", 18))];
                    [c setFrame:CGRectMake(panelW - 40, top - h / 2 - 9, 18, 18)];
                    [c setOpacity:0.8f];
                    [content addSublayer:c];
                }
            }
        }
    }
    [hilite setHidden:hover < 0];
    if (hover >= 0)
        [hilite setFrame:CGRectMake(8, docH - rowY[hover] - rowH[hover], panelW - 16, rowH[hover])];
    [bar setFrame:CGRectMake(panelW - 13, 12 + CLOSE_H + 4, 9, listH - 8) total:docH visible:listH offset:scroll];
    [CATransaction commit];
    CGColorRelease(rc);
    SNKick(self);
}

- (void)setFrameSize:(NSSize)s
{
    [super setFrameSize:s];
    [self place];
}

/* the row under a point (in the view), or -1 */
- (int)rowAt:(NSPoint)p
{
    NSRect b = [self bounds];
    float px = floorf((b.size.width - panelW) / 2), ly, dy;
    int i;
    if (p.x < px || p.x > px + panelW)
        return -1;
    ly = p.y - (CLOSE_H + 1);                   /* up from the bottom of the list */
    if (ly < 0 || ly > listH - 1)
        return -1;
    dy = (listH - 1 - ly) + scroll;             /* down from the top of the document */
    for (i = 0; i < nrows; i++)
        if (dy >= rowY[i] && dy < rowY[i] + rowH[i])
            return [[rows objectAtIndex:i] isSeparatorItem] || ![[rows objectAtIndex:i] isEnabled] ? -1 : i;
    return -1;
}

- (void)dismiss
{
    if (closing)
        return;
    closing = YES;
    if (shown == self)
        shown = nil;
    [field removeFromSuperview];
    [field release];
    field = nil;
    [CATransaction begin];
    [CATransaction setValue:[NSNumber numberWithFloat:0.18f] forKey:kCATransactionAnimationDuration];
    [dim setOpacity:0];
    [panel setPosition:CGPointMake([panel position].x, [panel position].y - panelH - 20)];
    [CATransaction commit];
    SNKick(self);
    [self performSelector:@selector(hideNow) withObject:nil afterDelay:0.2
                  inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                           NSEventTrackingRunLoopMode, nil]];
    NSLog(@"Sonora: in-window menu closed");
}

/* closed: hidden (kept for the next menu), the keys back where they were */
- (void)hideNow
{
    /* the keys back first: hiding a view that has them hands them to the window */
    if ([[self window] firstResponder] == self || [[self window] firstResponder] == [self window]) {
        id p = previous;
        if (![p isKindOfClass:[NSView class]] || p == self || [p window] != [self window])
            p = nil;
        [[self window] makeFirstResponder:p];
    }
    [self setHidden:YES];
    [previous release];
    previous = nil;
}

/* closing: clicks go straight through to what's underneath (never a dead window) */
- (NSView *)hitTest:(NSPoint)p { return closing ? nil : [super hitTest:p]; }

- (void)choose:(int)i
{
    NSMenuItem *it = [rows objectAtIndex:i];
    if ([it hasSubmenu]) {
        [menus addObject:[it submenu]];
        [[it submenu] setTitle:[it title]];
        [self render:1];
        return;
    }
    [self dismiss];
    if ([it action])
        [NSApp sendAction:[it action] to:[it target] from:it];
}

- (void)back
{
    if ([menus count] > 1) {
        [menus removeLastObject];
        [self render:-1];
    }
}

- (void)mouseDown:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    NSRect b = [self bounds];
    float px = floorf((b.size.width - panelW) / 2);
    int i;
    if (p.x < px || p.x > px + panelW || p.y > panelH) {     /* outside: close */
        [self dismiss];
        return;
    }
    if ([bar hit:NSPointToCGPoint(NSMakePoint(p.x - px, p.y + 12))]) {
        scroll = [bar mouseDown:NSPointToCGPoint(NSMakePoint(p.x - px, p.y + 12))];
        [self place];
        return;
    }
    if (p.y < CLOSE_H) {
        [self dismiss];
        return;
    }
    if (p.y > panelH - TOP_H) {
        if ([menus count] > 1 && p.x < px + 60)
            [self back];
        return;
    }
    if ((i = [self rowAt:p]) >= 0)
        [self choose:i];
}

- (void)mouseDragged:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    float px = floorf(([self bounds].size.width - panelW) / 2);
    if ([bar dragging]) {
        scroll = [bar mouseDragged:NSPointToCGPoint(NSMakePoint(p.x - px, p.y + 12))];
        [self place];
    }
}

- (void)mouseUp:(NSEvent *)e { [bar mouseUp]; }

- (void)mouseMoved:(NSEvent *)e
{
    int i = [self rowAt:[self convertPoint:[e locationInWindow] fromView:nil]];
    if (i != hover) {
        hover = i;
        [self place];
    }
}

- (void)rightMouseDown:(NSEvent *)e { [self dismiss]; }

- (void)scrollWheel:(NSEvent *)e
{
    scroll -= [e deltaY] * 24;
    [self place];
}

- (void)keyDown:(NSEvent *)e
{
    NSString *ch = [e charactersIgnoringModifiers];
    unichar c = [ch length] ? [ch characterAtIndex:0] : 0;
    int i, step = 0;
    if (c == 27) {
        if ([menus count] > 1)
            [self back];
        else
            [self dismiss];
        return;
    }
    if (c == NSLeftArrowFunctionKey || c == NSDeleteCharacter) {
        [self back];
        return;
    }
    if ((c == '\r' || c == 3 || c == NSRightArrowFunctionKey) && hover >= 0) {
        [self choose:hover];
        return;
    }
    if (c == NSDownArrowFunctionKey)
        step = 1;
    else if (c == NSUpArrowFunctionKey)
        step = -1;
    if (!step)
        return;
    for (i = hover + step; i >= 0 && i < nrows; i += step)
        if (![[rows objectAtIndex:i] isSeparatorItem] && [[rows objectAtIndex:i] isEnabled])
            break;
    if (i < 0 || i >= nrows)
        return;
    hover = i;
    if (rowY[i] < scroll)                       /* keep it in view */
        scroll = rowY[i];
    else if (rowY[i] + rowH[i] > scroll + listH - 2)
        scroll = rowY[i] + rowH[i] - listH + 2;
    [self place];
}
@end
