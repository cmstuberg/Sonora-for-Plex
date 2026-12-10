#import "SNAppController.h"
#import <Sparkle/Sparkle.h>
#import "SNSheetView.h"
#import "SNSage.h"
#import "SNDownloads.h"
#import "SNArt.h"

#define VERSION   [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"]
#define BUNDLE_ID @"io.github.cmstuberg.Sonora"

enum { KEY_PLAY = 16, KEY_NEXT = 17, KEY_PREVIOUS = 18, KEY_FAST = 19, KEY_REWIND = 20 };

static double testStart;           /* > 0 during a scripted test run */

static NSString *mmss(double s)
{
    int t = s > 0 ? (int)(s + 0.5) : 0;
    return [NSString stringWithFormat:@"%d:%02d", t / 60, t % 60];
}

/* ---- the splash: the art scaled down or cropped to fill the window, centred ---- */

@interface SNFillImageView : NSView {
    NSImage *image;
}
- (void)setImage:(NSImage *)i;
@end

@implementation SNFillImageView
- (void)setImage:(NSImage *)i { [image autorelease]; image = [i retain]; [self setNeedsDisplay:YES]; }
- (void)dealloc { [image release]; [super dealloc]; }
- (void)drawRect:(NSRect)r
{
    NSRect b = [self bounds], src;
    NSSize is = [image size];
    double scale;
    [[NSColor blackColor] set];
    NSRectFill(b);
    if (!image || is.width <= 0 || is.height <= 0)
        return;
    /* aspect fill: scale so both sides cover the view, crop the overflow evenly */
    scale = MAX(b.size.width / is.width, b.size.height / is.height);
    src.size = NSMakeSize(b.size.width / scale, b.size.height / scale);
    src.origin = NSMakePoint((is.width - src.size.width) / 2, (is.height - src.size.height) / 2);
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [image drawInRect:b fromRect:src operation:NSCompositeSourceOver fraction:1.0];
}
@end

/* ---- the window without a title bar (Plexamp's look): it can still be key, minimised,
 * zoomed and closed from the menus; the sidebar draws the buttons and the top drags it ---- */

@interface SNWindow : NSWindow {
    NSRect unzoomed;
}
@end

@implementation SNWindow
- (BOOL)bare { return !([self styleMask] & NSTitledWindowMask); }
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (void)performClose:(id)sender
{
    if ([self bare])
        [self close];
    else
        [super performClose:sender];
}
- (void)performMiniaturize:(id)sender
{
    if ([self bare])
        [self miniaturize:sender];
    else
        [super performMiniaturize:sender];
}
- (void)performZoom:(id)sender
{
    NSRect vf = [[self screen] visibleFrame];
    if (![self bare]) {
        [super performZoom:sender];
        return;
    }
    if (NSEqualRects([self frame], vf) && !NSIsEmptyRect(unzoomed))
        [self setFrame:unzoomed display:YES animate:YES];
    else {
        unzoomed = [self frame];
        [self setFrame:vf display:YES animate:YES];
    }
}
- (BOOL)validateMenuItem:(NSMenuItem *)mi
{
    if ([mi action] == @selector(performClose:) || [mi action] == @selector(performMiniaturize:) ||
        [mi action] == @selector(performZoom:))
        return YES;
    return [super validateMenuItem:mi];
}
@end

/* the bottom-right corner: drag to resize a window that has no title bar */
@interface SNGrip : NSView
@end

@implementation SNGrip
- (void)drawRect:(NSRect)r
{
    NSBezierPath *p = [NSBezierPath bezierPath];
    float i, w = [self bounds].size.width;
    for (i = 4; i < w; i += 4) {
        [p moveToPoint:NSMakePoint(w - i, 2)];
        [p lineToPoint:NSMakePoint(w - 2, i)];
    }
    [[NSColor colorWithDeviceWhite:1 alpha:0.35f] set];
    [p setLineWidth:1];
    [p stroke];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e
{
    NSWindow *w = [self window];
    NSPoint start = [NSEvent mouseLocation];
    NSRect wf = [w frame];
    NSSize min = [w minSize];
    for (;;) {
        NSEvent *ev = [w nextEventMatchingMask:NSLeftMouseDraggedMask | NSLeftMouseUpMask];
        NSPoint now = [NSEvent mouseLocation];
        float nw, nh;
        if ([ev type] == NSLeftMouseUp)
            break;
        nw = MAX(min.width, wf.size.width + now.x - start.x);
        nh = MAX(min.height, wf.size.height - (now.y - start.y));
        [w setFrame:NSMakeRect(wf.origin.x, NSMaxY(wf) - nh, nw, nh) display:YES];
    }
}
@end

@interface SNAppController (Private)
- (void)playerTrackChanged:(SNPlayer *)p;
- (void)testLog:(NSString *)what;
- (void)startTestIfAsked;
- (void)hideSplash;
- (void)load:(SNPage *)p;
- (void)push:(SNPage *)p;
- (void)showTab:(int)t;
- (SNPage *)pageFor:(id)item;
- (void)buildHome:(NSMutableArray *)secs section:(NSString *)sec;
- (void)buildLibrary:(NSMutableArray *)secs section:(NSString *)sec;
- (void)buildAll:(NSMutableArray *)secs section:(NSString *)sec albums:(BOOL)albums;
- (void)buildPlaylists:(NSMutableArray *)secs;
- (void)buildArtist:(NSString *)key into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra;
- (void)buildAlbum:(NSString *)key into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra;
- (void)buildPlaylist:(NSString *)key page:(SNPage *)p into:(NSMutableArray *)secs;
- (void)buildSearch:(NSString *)text section:(NSString *)sec into:(NSMutableArray *)secs;
- (void)buildHub:(NSString *)spec into:(NSMutableArray *)secs;
- (void)buildStations:(NSString *)key into:(NSMutableArray *)secs;
- (void)layoutMain;
- (void)placeSearchField;
- (void)keepOnScreen;
- (void)popMenu:(NSMenu *)m;
- (void)listSettings:(SNPage *)p;
- (NSString *)sortedPath:(SNPage *)p;
- (NSArray *)libraryRows:(NSString *)sec counts:(NSDictionary *)counts;
- (void)buildList:(SNPage *)p path:(NSString *)path into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra;
- (void)buildTags:(NSString *)spec section:(NSString *)sec into:(NSMutableArray *)secs;
- (void)buildCollections:(NSString *)sec into:(NSMutableArray *)secs;
- (void)buildFolder:(NSString *)key into:(NSMutableArray *)secs;
- (void)loadRules:(SNPage *)p;
- (void)saveRules:(SNPage *)p;
- (NSString *)widgetDir;
- (void)filterField:(id)sender;
- (NSString *)ruleQuery:(SNPage *)p forType:(int)type;
- (void)buildFilterEditor:(SNPage *)ed;
- (void)filterAction:(NSString *)a item:(NSDictionary *)it;
- (void)addRule:(NSArray *)opValueLabel;
- (void)crossfadeMenu;
- (void)openMixBuilder:(int)type;
- (void)fillSearchRoot:(SNPage *)p;
- (BOOL)explorationAction:(NSString *)a item:(NSDictionary *)item;
- (void)buildAdventure:(NSArray *)picks query:(NSString *)q section:(NSString *)sec into:(NSMutableArray *)secs
                 extra:(NSMutableDictionary *)extra;
- (void)buildSage:(NSString *)prompt section:(NSString *)sec into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra;
- (NSString *)sageModel;
- (NSString *)sageModelName:(NSString *)m;
- (void)askForKey:(NSString *)account;
- (void)sageModelMenu;
- (NSMutableArray *)matchSongs:(NSArray *)songs section:(NSString *)sec missing:(NSMutableArray *)missing;
- (void)djTrackChanged:(PKTrack *)t;
- (void)fillDownloads:(SNPage *)p;
- (void)downloadMenu:(NSDictionary *)d;
- (void)setOffline:(BOOL)yn;
- (void)play:(PKItem *)it shuffle:(BOOL)shuffle;
- (void)downloadsChanged;
- (PKItem *)itemFromDownload:(NSDictionary *)d;
- (NSString *)apiKey:(NSString *)account source:(NSString **)src;
- (void)fillAISettings:(SNPage *)p;
- (BOOL)aiAction:(NSString *)a;
- (NSString *)sageKeyAccount;
- (void)noteSageCost:(NSDictionary *)answer model:(NSString *)model;
- (void)setStatusFromThread:(NSString *)s;
- (BOOL)mixClick:(id)item;
- (void)playMix;
- (void)buildMix:(SNPage *)p picks:(NSArray *)picks query:(NSString *)q section:(NSString *)sec into:(NSMutableArray *)secs;
- (void)updateWidget:(BOOL)trackChanged;
- (void)writeWidgetState;
- (void)toggleLevelingMenu:(id)sender;
- (void)signOut:(id)sender;
- (void)miGoAlbum:(id)sender;
- (void)miGoArtist:(id)sender;
- (void)toggleNowPlaying:(id)sender;
- (void)resetPlaylists;
- (void)rememberPlayed:(id)item;
- (NSArray *)recentlyPlayedWith:(NSArray *)server section:(NSString *)sec;
- (void)woke:(NSNotification *)n;
- (NSArray *)homeHubsInOrder:(NSArray *)hubs section:(NSString *)sec;
- (NSArray *)serverRecentAlbums:(NSString *)sec;
- (void)shelfAction:(id)sender;
- (NSString *)nearRadioPath:(PKItem *)it;
@end

@implementation SNAppController

/* ---- building the UI ---- */

- (NSButton *)button:(NSString *)title frame:(NSRect)f action:(SEL)a in:(NSView *)v
{
    NSButton *b = [[[NSButton alloc] initWithFrame:f] autorelease];
    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setTarget:self];
    [b setAction:a];
    [v addSubview:b];
    return b;
}

- (NSTextField *)label:(NSRect)f size:(float)size in:(NSView *)v
{
    NSTextField *t = [[[NSTextField alloc] initWithFrame:f] autorelease];
    [t setBezeled:NO];
    [t setDrawsBackground:NO];
    [t setEditable:NO];
    [t setSelectable:NO];
    [t setFont:[NSFont systemFontOfSize:size]];
    [[t cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [v addSubview:t];
    return t;
}

- (void)buildMenus
{
    NSMenu *bar = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenu *m;
    NSMenuItem *it;

    m = [[[NSMenu alloc] initWithTitle:@"Sonora"] autorelease];
    [m addItemWithTitle:@"About Sonora" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [[m addItemWithTitle:@"Check for Updates\u2026" action:@selector(checkForUpdates:) keyEquivalent:@""] setTarget:self];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Sign Out of Plex" action:@selector(signOut:) keyEquivalent:@""] setTarget:self];
    [m addItem:[NSMenuItem separatorItem]];
    [m addItemWithTitle:@"Hide Sonora" action:@selector(hide:) keyEquivalent:@"h"];
    [m addItemWithTitle:@"Quit Sonora" action:@selector(terminate:) keyEquivalent:@"q"];
    it = [[[NSMenuItem alloc] initWithTitle:@"Sonora" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];
    [NSApp performSelector:@selector(setAppleMenu:) withObject:m];

    m = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [m addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [m addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [m addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [m addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Find" action:@selector(focusSearch:) keyEquivalent:@"f"] setTarget:self];
    it = [[[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];

    m = [[[NSMenu alloc] initWithTitle:@"Go"] autorelease];
    [[m addItemWithTitle:@"Back" action:@selector(goBack:) keyEquivalent:@"["] setTarget:self];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Home" action:@selector(goTab:) keyEquivalent:@"1"] setTarget:self];
    [[m addItemWithTitle:@"Library" action:@selector(goTab:) keyEquivalent:@"2"] setTarget:self];
    [[m addItemWithTitle:@"Search" action:@selector(goTab:) keyEquivalent:@"3"] setTarget:self];
    [[m addItemWithTitle:@"Downloads" action:@selector(goTab:) keyEquivalent:@"4"] setTarget:self];
    [[m addItemWithTitle:@"Settings" action:@selector(goTab:) keyEquivalent:@"5"] setTarget:self];
    it = [[[NSMenuItem alloc] initWithTitle:@"Go" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];

    m = [[[NSMenu alloc] initWithTitle:@"Controls"] autorelease];
    [[m addItemWithTitle:@"Play/Pause" action:@selector(playPause:) keyEquivalent:@"p"] setTarget:self];
    it = [m addItemWithTitle:@"Next" action:@selector(next:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey]];
    [it setTarget:self];
    it = [m addItemWithTitle:@"Previous" action:@selector(previous:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey]];
    [it setTarget:self];
    [[m addItemWithTitle:@"Stop" action:@selector(stop:) keyEquivalent:@"."] setTarget:self];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Now Playing" action:@selector(toggleNowPlaying:) keyEquivalent:@"n"] setTarget:self];
    it = [[[NSMenuItem alloc] initWithTitle:@"Controls" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];

    m = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    it = [m addItemWithTitle:@"Show Title Bar" action:@selector(toggleTitleBar:) keyEquivalent:@"t"];
    [it setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    [it setTarget:self];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Bigger Pictures" action:@selector(zoomIn:) keyEquivalent:@"="] setTarget:self];
    [[m addItemWithTitle:@"Smaller Pictures" action:@selector(zoomOut:) keyEquivalent:@"-"] setTarget:self];
    it = [[[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];

    m = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [m addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    [m addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [m addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Sonora" action:@selector(showWindow:) keyEquivalent:@"0"] setTarget:self];
    it = [[[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""] autorelease];
    [it setSubmenu:m];
    [bar addItem:it];
    [NSApp setWindowsMenu:m];
    [NSApp setMainMenu:bar];
}

/* The content is built once; the window around it is made again when the title bar is
 * shown or hidden (a window's style can't change). Each style keeps its own frame. */
- (void)makeWindow
{
    NSString *name = titleBar ? @"SonoraMain" : @"SonoraMainBare";
    NSRect content = window ? [window contentRectForFrameRect:[window frame]] : NSMakeRect(0, 0, 1000, 640);
    unsigned mask = titleBar ? NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
                             : NSBorderlessWindowMask;
    BOOL had = window != nil, visible = [window isVisible];
    NSWindow *w = [[SNWindow alloc] initWithContentRect:content styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    [w setTitle:[window title] ? [window title] : @"Sonora"];
    [w setMinSize:NSMakeSize(760, 420)];
    [w setReleasedWhenClosed:NO];
    [w setBackgroundColor:[NSColor colorWithDeviceWhite:0.10 alpha:1]];
    [w setHasShadow:YES];
    [w setMovableByWindowBackground:NO];
    if (window) {
        [window setFrameAutosaveName:@""];
        [window orderOut:nil];
        [window setContentView:[[[NSView alloc] initWithFrame:NSZeroRect] autorelease]];
        [window autorelease];
    }
    window = w;
    [window setContentView:root];
    [grip setHidden:titleBar];
    [browser setWindowControls:!titleBar];
    /* at launch: where this style was last time; on a switch: the same content area */
    if (!had && ![window setFrameUsingName:name])
        [window center];
    [window setFrameAutosaveName:name];         /* (this puts the saved frame back too) */
    if (!had && !titleBar) {                    /* ...but only the place for a borderless window: its size by hand */
        NSArray *n = [[[NSUserDefaults standardUserDefaults] stringForKey:[@"NSWindow Frame " stringByAppendingString:name]]
                      componentsSeparatedByString:@" "];
        if ([n count] >= 4 && [[n objectAtIndex:2] floatValue] >= 760 && [[n objectAtIndex:3] floatValue] >= 420)
            [window setFrame:NSMakeRect([[n objectAtIndex:0] floatValue], [[n objectAtIndex:1] floatValue],
                                        [[n objectAtIndex:2] floatValue], [[n objectAtIndex:3] floatValue]) display:NO];
    }
    [self keepOnScreen];
    [window makeFirstResponder:browser];
    if (visible)
        [window makeKeyAndOrderFront:nil];
}

/* The whole window on the screen it's on (or the main one), shrunk if it must be: a
 * window without a title bar isn't kept there by AppKit, and one whose top is off the
 * screen can't be moved. */
- (void)keepOnScreen
{
    NSScreen *sc = [window screen] ? [window screen] : [NSScreen mainScreen];
    NSRect vf = [sc visibleFrame], f = [window frame];
    NSSize min = [window minSize];
    if (f.size.width > vf.size.width)
        f.size.width = MAX(min.width, vf.size.width);
    if (f.size.height > vf.size.height)
        f.size.height = MAX(min.height, vf.size.height);
    if (NSMaxY(f) > NSMaxY(vf))
        f.origin.y = NSMaxY(vf) - f.size.height;
    if (f.origin.y < NSMinY(vf))
        f.origin.y = NSMinY(vf);
    if (NSMaxX(f) > NSMaxX(vf))
        f.origin.x = NSMaxX(vf) - f.size.width;
    if (f.origin.x < NSMinX(vf))
        f.origin.x = NSMinX(vf);
    if (!NSEqualRects(f, [window frame]))
        [window setFrame:f display:YES];
}

- (void)screensChanged:(NSNotification *)n { [self keepOnScreen]; }

- (void)toggleTitleBar:(id)sender
{
    titleBar = !titleBar;
    [[NSUserDefaults standardUserDefaults] setBool:titleBar forKey:@"ShowTitleBar"];
    [self makeWindow];
}

- (BOOL)validateMenuItem:(NSMenuItem *)mi
{
    if ([mi action] == @selector(toggleTitleBar:))
        [mi setTitle:titleBar ? @"Hide Title Bar" : @"Show Title Bar"];
    if ([mi action] == @selector(zoomIn:) || [mi action] == @selector(zoomOut:))
        return [browser page] && [browser page]->zoom > 0 && ![browser page]->listView;
    return YES;
}

/* menus: drawn in the window (SNSheetView), over everything */
- (void)popMenu:(NSMenu *)m
{
    [SNSheetView showMenu:m in:root];
}

- (void)browserWindowButton:(int)which
{
    if (which == 0)
        [window performClose:nil];
    else if (which == 1)
        [window performMiniaturize:nil];
    else
        [window performZoom:nil];
}

/* The bar along the bottom is there only while something is playing (and Now Playing
 * isn't up); the pages get the whole height otherwise. */
- (BOOL)barWanted { return [player currentTrack] != nil && !stoppedByUser; }

/* the search field: in the Search page's header, or at the right of the mix builder's */
- (void)placeSearchField
{
    SNPage *p = [browser page];
    NSRect r = [browser headerFieldRect];
    BOOL sage = p && [p->ident isEqual:@"sage"];
    BOOL mix = p && ([p->ident hasPrefix:@"mix:"] || [p->ident isEqual:@"adventure"] || sage);
    if ([searchField isHidden])
        return;
    if (mix) {
        float w = sage ? MIN(460, NSWidth([browser frame]) - 160 - 240) : 300;
        r.origin.x = NSMaxX([browser frame]) - w - 40;
        r.size.width = w;
    }
    [searchField setAutoresizingMask:NSViewMinYMargin | (mix ? NSViewMinXMargin : 0)];
    [searchField setFrame:NSOffsetRect(r, 0, NSMinY([browser frame]))];
}

- (void)layoutMain
{
    NSRect b = [root bounds];
    BOOL playing = [self barWanted];
    float bh = playing ? 64 : 0;
    [browser setFrame:NSMakeRect(0, bh, b.size.width, b.size.height - bh)];
    [nowBar setFrame:NSMakeRect(0, 0, b.size.width, 64)];
    [nowBar setHidden:!playing || nowShown];
    [browser setQueueActive:playing];
    [self placeSearchField];
}

- (void)buildWindow
{
    NSRect frame = NSMakeRect(0, 0, 1000, 640);
    root = [[NSView alloc] initWithFrame:frame];
    [root setAutoresizesSubviews:YES];
    /* layer-backed throughout: on 10.5 a layer-hosting view in a plain window only
     * shows its changes when AppKit happens to redraw it */
    [root setWantsLayer:YES];

    browser = [[[SNBrowserView alloc] initWithFrame:frame target:self] autorelease];
    [browser setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [root addSubview:browser];
    /* the search field sits in the page header (a layer-hosting view can't hold it) */
    searchField = [[[NSSearchField alloc] initWithFrame:NSZeroRect] autorelease];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchChanged:)];
    [[searchField cell] setSendsWholeSearchString:YES];
    [searchField setAutoresizingMask:NSViewMinYMargin];
    [searchField setHidden:YES];
    [root addSubview:searchField];

    nowBar = [[[SNNowBar alloc] initWithFrame:NSMakeRect(0, 0, 1000, 64) target:self] autorelease];
    [nowBar setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [nowBar setHidden:YES];
    [root addSubview:nowBar];
    nowView = [[[SNNowPlayingView alloc] initWithFrame:NSMakeRect(0, -640, 1000, 640) target:self] autorelease];
    [nowView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [nowView setHidden:YES];
    [root addSubview:nowView];
    grip = [[[SNGrip alloc] initWithFrame:NSMakeRect(1000 - 15, 0, 15, 15)] autorelease];
    [grip setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [root addSubview:grip];

    titleBar = [[NSUserDefaults standardUserDefaults] boolForKey:@"ShowTitleBar"];
    [self makeWindow];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(screensChanged:)
                                                 name:NSApplicationDidChangeScreenParametersNotification object:nil];
}

/* ---- splash and sign-in ---- */

- (void)showSplash
{
    NSImage *img = [[[NSImage alloc] initWithContentsOfFile:
                     [[NSBundle mainBundle] pathForResource:@"splash" ofType:@"jpg"]] autorelease];
    NSRect scr = [[NSScreen mainScreen] visibleFrame];
    /* a high-resolution master: scaled down (or cropped) to fit this screen */
    double w = MIN(704.0, scr.size.width * 0.8), h = w * 384.0 / 704.0;
    SNFillImageView *iv;
    if (h > scr.size.height * 0.8) {
        h = scr.size.height * 0.8;
        w = MIN(w, h * 704.0 / 384.0);
    }
    splash = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h) styleMask:NSBorderlessWindowMask
                                          backing:NSBackingStoreBuffered defer:NO];
    iv = [[[SNFillImageView alloc] initWithFrame:NSMakeRect(0, 0, w, h)] autorelease];
    [iv setImage:img];
    [splash setContentView:iv];
    [splash setHasShadow:YES];
    [splash center];
    [splash setLevel:NSFloatingWindowLevel];       /* above the window until it goes */
    [splash orderFront:nil];
    splashShown = [NSDate timeIntervalSinceReferenceDate];
}

- (void)hideSplash
{
    double shown = [NSDate timeIntervalSinceReferenceDate] - splashShown;
    if (splash && shown < 2.5) {                      /* show it for at least 2.5 s */
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideSplash) object:nil];
        [self performSelector:@selector(hideSplash) withObject:nil afterDelay:2.5 - shown];
        return;
    }
    [splash orderOut:nil];
    [splash release];
    splash = nil;
}

- (void)buildPinPanel
{
    NSView *v;
    NSTextField *t;
    pinPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 460, 230)
                                          styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    v = [pinPanel contentView];
    t = [self label:NSMakeRect(20, 180, 420, 34) size:13 in:v];
    [t setStringValue:@"Sign in to Plex: on any phone or computer, open the link below and allow \"Sonora\"."];
    [[t cell] setWraps:YES];
    pinCode = [self label:NSMakeRect(20, 130, 420, 40) size:26 in:v];
    [pinCode setAlignment:NSCenterTextAlignment];
    [pinCode setSelectable:YES];
    pinURL = [self label:NSMakeRect(20, 60, 420, 64) size:11 in:v];
    [pinURL setSelectable:YES];
    [[pinURL cell] setWraps:YES];
    [self button:@"Open Link" frame:NSMakeRect(240, 14, 110, 32) action:@selector(openPinLink:) in:v];
    [self button:@"Cancel" frame:NSMakeRect(350, 14, 96, 32) action:@selector(cancelSignIn:) in:v];
}

- (void)session:(SNSession *)s showPin:(NSString *)code url:(NSString *)url
{
    [self hideSplash];
    [pinCode setStringValue:code];
    [pinURL setStringValue:url];
    [window makeKeyAndOrderFront:nil];
    [NSApp beginSheet:pinPanel modalForWindow:window modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
}

- (void)openPinLink:(id)sender
{
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:[pinURL stringValue]]];
}

- (void)endPinSheet
{
    if ([pinPanel isVisible]) {
        [NSApp endSheet:pinPanel];
        [pinPanel orderOut:nil];
    }
}

- (void)cancelSignIn:(id)sender
{
    [session cancelSignIn];
    [self endPinSheet];
}

- (void)session:(SNSession *)s failed:(NSString *)why needsSignIn:(BOOL)needsSignIn
{
    NSAlert *a;
    [self hideSplash];
    [self endPinSheet];
    [window makeKeyAndOrderFront:nil];
    [browser setStatus:why];
    if (!needsSignIn && [[downloads items] count]) {   /* no server: the downloads still play */
        [self setOffline:YES];
        [self browserTab:SNTabDownloads];
    }
    a = [NSAlert alertWithMessageText:needsSignIn ? @"Sign in to Plex" : @"Can't reach your Plex Media Server"
                        defaultButton:needsSignIn ? @"Sign In" : @"Try Again"
                      alternateButton:needsSignIn || ![[downloads items] count] ? @"Not Now" : @"Play Downloads"
                          otherButton:nil informativeTextWithFormat:@"%@%@", why,
          !needsSignIn && [[downloads items] count] ? @"\n\nYour downloads play without it: they're in Downloads." : @""];
    if ([a runModal] == NSAlertDefaultReturn) {
        if (needsSignIn)
            [session signIn];
        else
            [session connect];
    }
}

- (void)checkForUpdates:(id)sender
{
    [NSApp activateIgnoringOtherApps:YES];
    [[SUUpdater sharedUpdater] checkForUpdates:sender];
}

- (void)signOut:(id)sender
{
    [player stop];
    [session signOut];
    [browser setStatus:@"Signed out."];
    [session signIn];
}

/* ---- the libraries ---- */

- (void)loadSectionsThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *s = [[session client] musicSections];
    [self performSelectorOnMainThread:@selector(gotSections:) withObject:s waitUntilDone:NO];
    [pool release];
}

- (PKItem *)section
{
    return sectionIndex >= 0 && sectionIndex < (int)[sections count] ? [sections objectAtIndex:sectionIndex] : nil;
}

- (void)resetPages
{
    int i;
    for (i = 0; i < SNTabCount; i++)
        [stacks[i] removeAllObjects];
    [self showTab:tab];
}

- (void)gotSections:(NSArray *)s
{
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"MusicSection"];
    int i;
    [sections release];
    sections = [s retain];
    sectionIndex = 0;
    for (i = 0; i < (int)[sections count]; i++)
        if ([[[sections objectAtIndex:i] key] isEqual:saved])
            sectionIndex = i;
    [browser setLibrary:[[self section] title] server:[session serverName]];
    [self resetPages];
    [downloads setClient:[session client] section:[[self section] key]];
    [NSThread detachNewThreadSelector:@selector(playlistsThread) toTarget:self withObject:nil];
}

- (void)sectionChosen:(id)sender
{
    sectionIndex = (int)[sender tag];
    [[NSUserDefaults standardUserDefaults] setObject:[[self section] key] forKey:@"MusicSection"];
    [browser setLibrary:[[self section] title] server:[session serverName]];
    [self resetPages];
}

- (void)browserLibraryMenu:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    int i;
    [[m addItemWithTitle:@"Libraries" action:nil keyEquivalent:@""] setEnabled:NO];
    for (i = 0; i < (int)[sections count]; i++) {
        NSMenuItem *it = [m addItemWithTitle:[[sections objectAtIndex:i] title] action:@selector(sectionChosen:) keyEquivalent:@""];
        [it setTarget:self];
        [it setTag:i];
        [it setState:i == sectionIndex ? NSOnState : NSOffState];
    }
    [self popMenu:m];
}

/* ---- navigation: a stack of pages per sidebar tab ---- */

- (SNPage *)rootFor:(int)t
{
    switch (t) {
    case SNTabHome:      return [SNPage page:@"home" title:@"Home" tab:t];
    case SNTabLibrary:   return [SNPage page:@"library" title:@"Library" tab:t];
    case SNTabSearch:    return [SNPage page:@"search:" title:@"Search" tab:t];
    case SNTabDownloads: return [SNPage page:@"downloads" title:@"Downloads" tab:t];
    default:             return [SNPage page:@"settings" title:@"Settings" tab:t];
    }
}

- (void)showCurrent:(int)dir
{
    SNPage *p = [stacks[tab] lastObject];
    [browser setTab:tab];
    [browser setCanGoBack:[stacks[tab] count] > 1];
    [browser showPage:p direction:dir];
    [searchField setHidden:!((tab == SNTabSearch && [stacks[tab] count] == 1) || [p->ident hasPrefix:@"mix:"] ||
                             [p->ident isEqual:@"adventure"] || [p->ident isEqual:@"sage"])];
    if ([p->ident hasPrefix:@"mix:"]) {
        [[searchField cell] setPlaceholderString:mixType == PKTypeArtist ? @"Search for artists" : @"Search for albums"];
        [searchField setStringValue:mixQuery ? mixQuery : @""];
    } else if ([p->ident isEqual:@"adventure"]) {
        [[searchField cell] setPlaceholderString:@"Add tracks"];
        [searchField setStringValue:mixQuery ? mixQuery : @""];
    } else if ([p->ident isEqual:@"sage"]) {
        [[searchField cell] setPlaceholderString:@"What would you like to hear?"];
        [searchField setStringValue:sagePrompt ? sagePrompt : @""];
    } else if ([p->ident hasPrefix:@"search:"]) {
        [[searchField cell] setPlaceholderString:@"Search"];
        [searchField setStringValue:[p->ident substringFromIndex:7]];
    }
    [self placeSearchField];
}

- (void)showTab:(int)t
{
    if (!stacks[t])
        stacks[t] = [[NSMutableArray alloc] init];
    tab = t;
    if (![stacks[t] count]) {
        SNPage *top = [self rootFor:t];
        [stacks[t] addObject:top];
        [self load:top];
    }
    [self showCurrent:0];
    if (t == SNTabSearch && [stacks[t] count] == 1)
        [window makeFirstResponder:searchField];
}

- (void)browserTab:(int)t
{
    if (t == tab && [stacks[t] count] > 1) {         /* the tab again: back to its top */
        [stacks[t] removeObjectsInRange:NSMakeRange(1, [stacks[t] count] - 1)];
        [self showCurrent:-1];
        return;
    }
    [self showTab:t];
}

- (void)goTab:(id)sender
{
    NSString *t = [sender title];
    int i = [t isEqual:@"Home"] ? 0 : [t isEqual:@"Library"] ? 1 : [t isEqual:@"Search"] ? 2 : [t isEqual:@"Downloads"] ? 3 : 4;
    if (nowShown)
        [self toggleNowPlaying:nil];
    [self browserTab:i];
}

- (void)push:(SNPage *)p
{
    if (nowShown)
        [self toggleNowPlaying:nil];
    [stacks[tab] addObject:p];
    [self load:p];
    [self showCurrent:1];
}

- (void)browserBack
{
    if ([stacks[tab] count] < 2)
        return;
    [stacks[tab] removeLastObject];
    [self showCurrent:-1];
}

- (void)goBack:(id)sender { [self browserBack]; }

- (void)browserKey:(NSEvent *)e
{
    if ([[e characters] isEqual:@" "])
        [self playPause:nil];
}

- (void)focusSearch:(id)sender
{
    if (nowShown)
        [self toggleNowPlaying:nil];
    [self showTab:SNTabSearch];
    if ([stacks[SNTabSearch] count] > 1)
        [self browserTab:SNTabSearch];
    [window makeFirstResponder:searchField];
}

- (void)searchChanged:(id)sender
{
    NSString *q = [searchField stringValue];
    SNPage *top = [stacks[tab] lastObject];
    if ([top->ident isEqual:@"sage"]) {                  /* a question for Sonic Sage */
        [sagePrompt release];
        sagePrompt = [q length] ? [q copy] : nil;
        if ([q length])
            [top note:@"Sonic Sage is choosing\u2026"];
        [browser pageChanged:top];
        [self load:top];
        return;
    }
    if ([top->ident hasPrefix:@"mix:"] || [top->ident isEqual:@"adventure"]) {   /* the builder's search */
        [mixQuery release];
        mixQuery = [q length] ? [q copy] : nil;
        top->scroll = 0;
        [self load:top];
        return;
    }
    SNPage *p = [stacks[SNTabSearch] objectAtIndex:0];
    [p->ident release];
    p->ident = [[NSString stringWithFormat:@"search:%@", q] copy];
    [self load:p];
}

/* the page an item opens */
- (SNPage *)pageFor:(id)item
{
    PKItem *it = item;
    SNPage *p = nil;
    if ([it itemType] == PKTypeArtist)
        p = [SNPage page:[@"artist:" stringByAppendingString:[it ratingKey]] title:[it title] tab:tab];
    else if ([it itemType] == PKTypeAlbum)
        p = [SNPage page:[@"album:" stringByAppendingString:[it ratingKey]] title:[it title] tab:tab];
    else if ([[it typeName] isEqual:@"playlist"] && [it ratingKey])
        p = [SNPage page:[@"playlist:" stringByAppendingString:[it ratingKey]] title:[it title] tab:tab];
    else if ([[it typeName] isEqual:@"collection"] && [it key])        /* its albums, as a list */
        return [SNPage page:[NSString stringWithFormat:@"list:%d|%@", [[it string:@"subtype"] isEqual:@"artist"] ?
                             PKTypeArtist : PKTypeAlbum, [it key]] title:[it title] tab:tab];
    else if ([[it typeName] isEqual:@"directory"] && [it key])         /* Style Radio, Mood Radio ... */
        return [SNPage page:[@"stations:" stringByAppendingString:[it key]] title:[it title] tab:tab];
    if (p) {
        p->item = [it retain];
        p->backdrop = [SNItemThumb(it) copy];
    }
    return p;
}

/* ---- loading pages: a worker thread builds the sections, the main thread shows them ---- */

- (void)load:(SNPage *)p
{
    NSString *sec = [[self section] key];
    if ([p->ident isEqual:@"downloads"]) {
        [self fillDownloads:p];
        [browser pageChanged:p];
        return;
    }
    if ([self settingsLoad:p]) {
        [browser pageChanged:p];
        return;
    }
    if ([p->ident isEqual:@"aisettings"]) {
        [self fillAISettings:p];
        [browser pageChanged:p];
        return;
    }
    if ([p->ident isEqual:@"filteredit"]) {
        if (filterPage)
            [self buildFilterEditor:p];
        [browser pageChanged:p];
        return;
    }
    if ([p->ident isEqual:@"search:"]) {
        if ([self section])
            [self fillSearchRoot:p];
        else
            [p note:@"Connecting\u2026"];
        [browser pageChanged:p];
        return;
    }
    if (!sec) {
        [p note:@"Connecting\u2026"];
        return;
    }
    p->loading = YES;
    if ([p->ident isEqual:@"library"] && ![p->sections count]) {   /* the list now, the counts when they come */
        SNSection *s = [SNSection kind:SNSecList title:nil items:[self libraryRows:sec counts:nil]];
        s->chevron = YES;
        [p add:s];
    }
    if ([p->ident hasPrefix:@"list:"] && !p->sortKey)
        [self listSettings:p];
    if (![p->sections count])
        [p note:@"Loading\u2026"];
    p->loadGen++;
    [NSThread detachNewThreadSelector:@selector(pageThread:) toTarget:self
                           withObject:[NSArray arrayWithObjects:p, sec,
                                       [p->ident hasPrefix:@"list:"] ? [self sortedPath:p] : @"",
                                       mixPicks ? [[mixPicks copy] autorelease] : [NSArray array],
                                       [p->ident isEqual:@"sage"] ? (sagePrompt ? sagePrompt : @"") : (mixQuery ? mixQuery : @""),
                                       [NSNumber numberWithUnsignedInt:p->loadGen], nil]];
}

- (void)pageThread:(NSArray *)a
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    SNPage *p = [a objectAtIndex:0];
    NSString *sec = [a objectAtIndex:1], *ident = [[p->ident copy] autorelease];
    NSMutableArray *secs = [NSMutableArray array];
    NSMutableDictionary *extra = [NSMutableDictionary dictionary];
    if ([ident isEqual:@"home"])
        [self buildHome:secs section:sec];
    else if ([ident isEqual:@"library"])
        [self buildLibrary:secs section:sec];
    else if ([ident isEqual:@"artists"] || [ident isEqual:@"albums"])
        [self buildAll:secs section:sec albums:[ident isEqual:@"albums"]];
    else if ([ident isEqual:@"playlists"])
        [self buildPlaylists:secs];
    else if ([ident hasPrefix:@"artist:"])
        [self buildArtist:[ident substringFromIndex:7] into:secs extra:extra];
    else if ([ident hasPrefix:@"album:"])
        [self buildAlbum:[ident substringFromIndex:6] into:secs extra:extra];
    else if ([ident hasPrefix:@"playlist:"])
        [self buildPlaylist:[ident substringFromIndex:9] page:p into:secs];
    else if ([ident hasPrefix:@"search:"])
        [self buildSearch:[ident substringFromIndex:7] section:sec into:secs];
    else if ([ident hasPrefix:@"hub:"])
        [self buildHub:[ident substringFromIndex:4] into:secs];
    else if ([ident hasPrefix:@"list:"])
        [self buildList:p path:[a objectAtIndex:2] into:secs extra:extra];
    else if ([ident hasPrefix:@"mix:"])
        [self buildMix:p picks:[a objectAtIndex:3] query:[a objectAtIndex:4] section:sec into:secs];
    else if ([ident isEqual:@"adventure"])
        [self buildAdventure:[a objectAtIndex:3] query:[a objectAtIndex:4] section:sec into:secs extra:extra];
    else if ([ident isEqual:@"sage"])
        [self buildSage:[a objectAtIndex:4] section:sec into:secs extra:extra];
    else if ([ident hasPrefix:@"tags:"])
        [self buildTags:[ident substringFromIndex:5] section:sec into:secs];
    else if ([ident isEqual:@"collections"])
        [self buildCollections:sec into:secs];
    else if ([ident hasPrefix:@"folder:"])
        [self buildFolder:[ident substringFromIndex:7] into:secs];
    else if ([ident hasPrefix:@"stations:"])
        [self buildStations:[ident substringFromIndex:9] into:secs];
    [self performSelectorOnMainThread:@selector(pageLoaded:)
                           withObject:[NSArray arrayWithObjects:p, ident, secs, extra, [a objectAtIndex:5], nil] waitUntilDone:NO];
    [pool release];
}

- (void)pageLoaded:(NSArray *)a
{
    SNPage *p = [a objectAtIndex:0];
    NSDictionary *extra = [a objectAtIndex:3];
    if (![p->ident isEqual:[a objectAtIndex:1]] || [[a objectAtIndex:4] unsignedIntValue] != p->loadGen)
        return;                                     /* asked for something else since */
    p->loading = NO;
    [p->sections setArray:[a objectAtIndex:2]];
    [p->letters release];
    p->letters = [[extra objectForKey:@"letters"] retain];
    if ([p->ident isEqual:@"adventure"] || [p->ident isEqual:@"sage"]) {
        [builtPath release];
        builtPath = [[extra objectForKey:@"path"] retain];
    }
    p->alphaSec = [extra objectForKey:@"alphaSec"];
    if (![p->sections count])
        [p note:[session client] && [[session client] lastError] ? [[session client] lastError] : @"Nothing here."];
    if ([extra objectForKey:@"item"]) {
        [p->item release];
        p->item = [[extra objectForKey:@"item"] retain];
    }
    if (p->item && [p->ident rangeOfString:@":"].location != NSNotFound && ![p->ident hasPrefix:@"search:"]) {
        if (!p->backdrop && SNItemThumb(p->item))   /* opened without its picture or name */
            p->backdrop = [SNItemThumb(p->item) copy];
        if ([p->item title]) {
            [p->title release];
            p->title = [[p->item title] copy];
        }
    }
    [browser pageChanged:p];
    if (testStart > 0)
        NSLog(@"TEST page %@: %d sections", p->ident, (int)[p->sections count]);
}

static SNSection *header(NSString *title, NSString *detail)
{
    SNSection *s = [SNSection kind:SNSecHeader title:title items:nil];
    s->detail = [detail copy];
    return s;
}

static SNSection *grid(NSArray *items, BOOL round, int maxRows)
{
    SNSection *s = [SNSection kind:SNSecGrid title:nil items:items];
    s->round = round;
    s->maxRows = maxRows;
    return s;
}

static NSArray *tagsOf(PKItem *it, NSString *key)
{
    NSMutableArray *secs = [NSMutableArray array];
    NSEnumerator *e = [[[it dictionary] objectForKey:key] objectEnumerator];
    NSDictionary *d;
    while ((d = [e nextObject]))
        if ([d objectForKey:@"tag"])
            [secs addObject:[d objectForKey:@"tag"]];
    return secs;
}

static NSString *minutes(NSArray *tracks)
{
    double total = 0;
    NSEnumerator *e = [tracks objectEnumerator];
    PKItem *t;
    while ((t = [e nextObject]))
        total += [t duration];
    return [NSString stringWithFormat:@"%d tracks \u2013 %d minutes", (int)[tracks count], (int)(total / 60 + 0.5)];
}

/* Home: the server's hubs, as Plexamp lists them. Each has a header (with a ">" to the
 * whole list when there is one) over a row of tiles that scrolls sideways; tracks are a
 * short list. Stations include the Style, Mood and Decade pickers. */
/* The server's rotating shelves change their titles on every load ("Most Played in July",
 * then "...in September"): the editor names them as Plexamp does */
static NSString *shelfName(NSString *ident, NSString *title)
{
    NSString *names[][2] = {
        { @"music.recent.artist.", @"More by \u2026 (artist)" }, { @"music.top.period.", @"Top Albums from \u2026 (period)" },
        { @"music.recent.genre.", @"More in \u2026 (genre)" },   { @"music.popular.", @"Most Played in \u2026 (month)" },
        { @"music.vault.", @"Haven't Played in \u2026 (a while)" }, { @"music.recent.label.", @"More from \u2026 (record label)" },
        { @"music.touring.", @"Artists on Tour" } };
    int i;
    for (i = 0; i < (int)(sizeof names / sizeof names[0]); i++)
        if ([ident isEqual:names[i][0]])
            return names[i][1];
    return title;
}

/* Settings > Experience > Home Screen: the shelves this library has (remembered for the
 * settings page), in the order chosen, less the hidden ones (worker thread) */
- (NSArray *)homeHubsInOrder:(NSArray *)hubs section:(NSString *)sec
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *layout = [[ud dictionaryForKey:@"HomeLayout"] objectForKey:sec];
    NSArray *order = [layout objectForKey:@"order"], *hidden = [layout objectForKey:@"hidden"];
    NSMutableArray *seen = [NSMutableArray array], *out = [NSMutableArray array];
    NSMutableDictionary *byId = [NSMutableDictionary dictionary], *allSeen;
    NSEnumerator *e = [hubs objectEnumerator];
    NSDictionary *h;
    NSString *ident;
    while ((h = [e nextObject])) {
        ident = [h objectForKey:@"hubIdentifier"];
        if (![ident isKindOfClass:[NSString class]] || ![[h objectForKey:@"title"] isKindOfClass:[NSString class]])
            continue;
        ident = [ident stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]];   /* "music.mixes.6" -> "music.mixes." */
        [byId setObject:h forKey:ident];
        [seen addObject:[NSDictionary dictionaryWithObjectsAndKeys:ident, @"id", shelfName(ident, [h objectForKey:@"title"]), @"title", nil]];
    }
    allSeen = [NSMutableDictionary dictionaryWithDictionary:[ud dictionaryForKey:@"HomeHubsSeen"]];
    [allSeen setObject:seen forKey:sec];
    [ud setObject:allSeen forKey:@"HomeHubsSeen"];
    e = [order objectEnumerator];                       /* the chosen order first */
    while ((ident = [e nextObject]))
        if ([byId objectForKey:ident] && ![hidden containsObject:ident]) {
            [out addObject:[byId objectForKey:ident]];
            [byId removeObjectForKey:ident];
        }
    e = [seen objectEnumerator];                        /* then any new ones, as the server has them */
    while ((h = [e nextObject])) {
        ident = [h objectForKey:@"id"];
        if ([byId objectForKey:ident] && ![hidden containsObject:ident])
            [out addObject:[byId objectForKey:ident]];
    }
    return out;
}

- (void)buildHome:(NSMutableArray *)secs section:(NSString *)sec
{
    NSDictionary *q = [NSDictionary dictionaryWithObjectsAndKeys:@"16", @"count", @"1", @"includeStations",
                       @"1", @"includeStationDirectories", @"1", @"includeMyMixes", @"1", @"includeLibraryPlaylists",
                       @"Similar,Mood", @"excludeElements", nil];
    NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/hubs/sections/%@", sec] query:q];
    NSArray *hubs = [self homeHubsInOrder:[mc objectForKey:@"Hub"] section:sec];
    NSEnumerator *e = [hubs objectEnumerator];
    NSDictionary *hub;
    while ((hub = [e nextObject])) {
        NSArray *items = [PKItem itemsFromContainer:hub];
        NSString *type = [hub objectForKey:@"type"], *key = [hub objectForKey:@"key"];
        SNSection *h;
        if (![items count] || [type isEqual:@"clip"])
            continue;
        h = header([hub objectForKey:@"title"], nil);
        if ([key length] && ![type isEqual:@"station"] &&
            ![[hub objectForKey:@"hubIdentifier"] hasPrefix:@"music.recent.played"])   /* (the server's full list is artists only) */
            h->moreKey = [[NSString stringWithFormat:@"%@|%@", type, key] copy];
        [secs addObject:h];
        if ([[hub objectForKey:@"hubIdentifier"] hasPrefix:@"music.recent.played"]) {   /* everything played, not just artists */
            SNSection *row = [SNSection kind:SNSecShelf title:nil items:[self recentlyPlayedWith:items section:sec]];
            row->roundByType = YES;
            [secs addObject:row];
            continue;
        }
        if ([type isEqual:@"track"]) {
            if ([items count] > 5)
                items = [items subarrayWithRange:NSMakeRange(0, 5)];
            [secs addObject:[SNSection kind:SNSecTracks title:nil items:items]];
        } else {
            SNSection *row;
            if ([type isEqual:@"station"])                /* Plexamp's mix builders lead the stations */
                items = [[NSArray arrayWithObjects:
                          [NSDictionary dictionaryWithObjectsAndKeys:@"Artist Mix Builder", @"title", @"Pick artists, get a mix", @"sub",
                           @"mixbuilder:8", @"action", @"person", @"glyph", nil],
                          [NSDictionary dictionaryWithObjectsAndKeys:@"Album Mix Builder", @"title", @"Pick albums, get a mix", @"sub",
                           @"mixbuilder:9", @"action", @"disc", @"glyph", nil], nil] arrayByAddingObjectsFromArray:items];
            row = [SNSection kind:SNSecShelf title:nil items:items];
            row->round = [type isEqual:@"artist"];
            [secs addObject:row];
        }
    }
}

/* a hub's whole list ("type|key") */
- (void)buildHub:(NSString *)spec into:(NSMutableArray *)secs
{
    NSRange bar = [spec rangeOfString:@"|"];
    NSString *type = bar.location != NSNotFound ? [spec substringToIndex:bar.location] : @"";
    NSString *key = bar.location != NSNotFound ? [spec substringFromIndex:NSMaxRange(bar)] : spec;
    int total = 0;
    int size = 400;
    NSDictionary *mc;
    if ([key rangeOfString:@"sort=viewCount:desc"].location != NSNotFound && [key rangeOfString:@"viewCount>=1"].location != NSNotFound) {
        int top = [[NSUserDefaults standardUserDefaults] integerForKey:@"TopPlaysSize"];   /* Settings: Top Plays List Size */
        size = top > 0 ? top : 25;
    }
    mc = [[session client] request:@"GET" path:key query:nil start:0 size:size total:&total];
    NSArray *items = mc ? [PKItem itemsFromContainer:mc] : nil;
    if (![items count] && [[mc objectForKey:@"Hub"] count])      /* some answer with a hub */
        items = [PKItem itemsFromContainer:[[mc objectForKey:@"Hub"] objectAtIndex:0]];
    if (![items count])
        return;
    if ([type isEqual:@"track"])
        [secs addObject:[SNSection kind:SNSecTracks title:nil items:items]];
    else
        [secs addObject:grid(items, [type isEqual:@"artist"], 0)];
}

/* Style, Mood or Decade Radio: the stations to pick from */
- (void)buildStations:(NSString *)key into:(NSMutableArray *)secs
{
    NSDictionary *mc = [[session client] request:@"GET" path:key query:nil];
    NSArray *items = mc ? [PKItem itemsFromContainer:mc] : nil;
    if ([items count])
        [secs addObject:grid(items, NO, 0)];
}

- (int)countOf:(NSString *)sec type:(int)type
{
    int total = 0;
    NSDictionary *q = [NSDictionary dictionaryWithObject:[NSString stringWithFormat:@"%d", type] forKey:@"type"];
    [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all", sec] query:q
                        start:0 size:0 total:&total];
    return total;
}

static NSString *withQuery(NSString *path, NSString *q)
{
    return [path stringByAppendingFormat:@"%@%@", [path rangeOfString:@"?"].location == NSNotFound ? @"?" : @"&", q];
}

/* The Library list, as Plexamp has it: each row opens a page (its ident is the row's
 * action); the counts come in once they're counted. */
- (NSArray *)libraryRows:(NSString *)sec counts:(NSDictionary *)counts
{
    NSString *all = [NSString stringWithFormat:@"/library/sections/%@/all?type=", sec];
    NSString *rows[13][3] = {
        { @"Artists", [NSString stringWithFormat:@"list:8|%@8", all], @"artists" },
        { @"Albums", [NSString stringWithFormat:@"list:9|%@9", all], @"albums" },
        { @"Compilations", [NSString stringWithFormat:@"list:9|%@9&subformat=Compilation", all], @"compilations" },
        { @"Soundtracks", [NSString stringWithFormat:@"list:9|%@9&subformat=Soundtrack", all], @"soundtracks" },
        { @"Tracks", [NSString stringWithFormat:@"list:10|%@10", all], @"tracks" },
        { @"Playlists", @"playlists", @"playlists" },
        { @"Album Collections", @"collections", @"collections" },
        { @"Artist Genres", @"tags:genre|8", @"genres" },
        { @"Album Genres", @"tags:genre|9", @"genres" },
        { @"Styles", @"tags:style|9", @"styles" },
        { @"Moods", @"tags:mood|9", @"moods" },
        { @"Record Labels", @"tags:studio|9", @"labels" },
        { @"Folders", [NSString stringWithFormat:@"folder:/library/sections/%@/folder?parent=-1", sec], @"folders" } };
    NSNumberFormatter *nf = [[[NSNumberFormatter alloc] init] autorelease];
    NSMutableArray *out = [NSMutableArray array];
    int i;
    [nf setFormatterBehavior:NSNumberFormatterBehavior10_4];
    [nf setNumberStyle:NSNumberFormatterDecimalStyle];
    for (i = 0; i < 13; i++) {
        NSNumber *n = [counts objectForKey:rows[i][1]];
        NSString *sub = n ? [NSString stringWithFormat:@"%@ %@", [nf stringFromNumber:n],
                             [n intValue] == 1 ? [rows[i][2] substringToIndex:[rows[i][2] length] - 1] : rows[i][2]] : @"";
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:rows[i][0], @"title", sub, @"sub", rows[i][1], @"action", nil]];
    }
    return out;
}

- (void)buildLibrary:(NSMutableArray *)secs section:(NSString *)sec
{
    PKClient *c = [session client];
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    NSEnumerator *e = [[self libraryRows:sec counts:nil] objectEnumerator];
    NSDictionary *row;
    SNSection *s;
    while ((row = [e nextObject])) {
        NSString *a = [row objectForKey:@"action"];
        int n = -1, total = 0;
        if ([a hasPrefix:@"list:"]) {
            if ([c request:@"GET" path:[a substringFromIndex:[a rangeOfString:@"|"].location + 1] query:nil
                     start:0 size:0 total:&total])
                n = total;
        } else if ([a isEqual:@"playlists"])
            n = (int)[[c audioPlaylistsInSection:[[NSUserDefaults standardUserDefaults] boolForKey:@"AllPlaylists"] ? nil : sec] count];
        else if ([a isEqual:@"collections"]) {
            NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/collections", sec] query:nil];
            n = mc ? (int)[[mc objectForKey:@"Metadata"] count] : -1;
        } else if ([a hasPrefix:@"tags:"]) {
            NSArray *bits = [[a substringFromIndex:5] componentsSeparatedByString:@"|"];
            NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/%@?type=%@", sec,
                                                       [bits objectAtIndex:0], [bits objectAtIndex:1]] query:nil];
            n = mc ? (int)[[mc objectForKey:@"Directory"] count] : -1;
        } else if ([a hasPrefix:@"folder:"]) {
            NSDictionary *mc = [c request:@"GET" path:[a substringFromIndex:7] query:nil];
            n = mc ? (int)[[PKItem itemsFromContainer:mc] count] : -1;
        }
        if (n >= 0)
            [counts setObject:[NSNumber numberWithInt:n] forKey:a];
    }
    s = [SNSection kind:SNSecList title:nil items:[self libraryRows:sec counts:counts]];
    s->chevron = YES;
    [secs addObject:s];
}

/* ---- Library lists: artists, albums, tracks (and any filter of them) ----
 * "list:<type>|<path>". The first 100 come with the page, the rest as they scroll into
 * view (browserNeed). Grid or list, sort and zoom are kept per type. */

- (void)listSettings:(SNPage *)p
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    int type = [[p->ident substringFromIndex:5] intValue];
    NSString *k = [NSString stringWithFormat:@"%d", type];
    NSString *sort = [ud stringForKey:[@"ListSort." stringByAppendingString:k]];
    [p->sortKey release];
    p->sortKey = [(sort ? sort : @"titleSort") copy];
    p->sortDesc = [ud boolForKey:[@"ListDesc." stringByAppendingString:k]];
    p->listView = type == PKTypeTrack || [ud boolForKey:[@"ListView." stringByAppendingString:k]];
    p->zoom = [ud floatForKey:[@"ListZoom." stringByAppendingString:k]];
    if (p->zoom < 80)
        p->zoom = 120 * [browser gridScale];            /* five or six across (Grid Size: Normal) */
    [self loadRules:p];
}

- (void)saveListSettings:(SNPage *)p
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *k;
    if (![p->ident hasPrefix:@"list:"])
        return;
    k = [NSString stringWithFormat:@"%d", [[p->ident substringFromIndex:5] intValue]];
    [ud setObject:p->sortKey forKey:[@"ListSort." stringByAppendingString:k]];
    [ud setBool:p->sortDesc forKey:[@"ListDesc." stringByAppendingString:k]];
    [ud setBool:p->listView forKey:[@"ListView." stringByAppendingString:k]];
    [ud setFloat:p->zoom forKey:[@"ListZoom." stringByAppendingString:k]];
}

- (NSString *)sortedPath:(SNPage *)p
{
    NSString *path = [p->ident substringFromIndex:[p->ident rangeOfString:@"|"].location + 1];
    NSString *rq = [self ruleQuery:p forType:[[p->ident substringFromIndex:5] intValue]];
    if (rq)
        path = withQuery(path, rq);
    if (![path hasPrefix:@"/library/sections/"])
        return path;                                    /* a collection: its own order */
    if ([p->sortKey isEqual:@"random"])
        return withQuery(path, @"sort=random");
    return withQuery(path, [NSString stringWithFormat:@"sort=%@%@", p->sortKey, p->sortDesc ? @":desc" : @""]);
}

- (void)buildList:(SNPage *)p path:(NSString *)path into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra
{
    PKClient *c = [session client];
    int type = [[p->ident substringFromIndex:5] intValue], total = 0;
    NSDictionary *mc = [c request:@"GET" path:path query:nil start:0 size:100 total:&total];
    NSArray *first = mc ? [PKItem itemsFromContainer:mc] : nil;
    NSMutableArray *items;
    SNSection *s;
    if (!mc)
        return;
    items = [NSMutableArray arrayWithArray:first];
    while ((int)[items count] < total)
        [items addObject:[NSNull null]];
    [secs addObject:[SNSection kind:SNSecToolbar title:nil items:nil]];
    if (type == PKTypeTrack)
        s = [SNSection kind:SNSecTracks title:nil items:items];
    else if (p->listView) {
        s = [SNSection kind:SNSecList title:nil items:items];
        s->round = type == PKTypeArtist;
    } else
        s = grid(items, type == PKTypeArtist, 0);
    s->payload = [path copy];                           /* where the rest come from */
    s->asked = [[NSMutableIndexSet alloc] initWithIndex:0];
    if (type == PKTypeTrack)
        s->playKey = [path copy];                       /* a track plays on through the list */
    [secs addObject:s];
    /* by name: the A-Z rail */
    if ([p->sortKey isEqual:@"titleSort"] && !p->sortDesc && [path rangeOfString:@"/all?"].location != NSNotFound) {
        NSMutableString *fc = [NSMutableString stringWithString:path];
        NSMutableArray *letters = [NSMutableArray array];
        NSEnumerator *e;
        NSDictionary *d;
        int at = 0;
        [fc replaceOccurrencesOfString:@"/all?" withString:@"/firstCharacter?" options:0 range:NSMakeRange(0, [fc length])];
        e = [[[c request:@"GET" path:fc query:nil] objectForKey:@"Directory"] objectEnumerator];
        while ((d = [e nextObject])) {
            NSString *l = [[d objectForKey:@"title"] description];
            unichar ch = [l length] == 1 ? [l characterAtIndex:0] : 0;
            if (ch == '#' || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9'))   /* not the emoji ones */
                [letters addObject:[NSDictionary dictionaryWithObjectsAndKeys:l, @"title",
                                    [NSNumber numberWithInt:at], @"index", nil]];
            at += [[d objectForKey:@"size"] intValue];
        }
        if ([letters count] > 1) {
            [extra setObject:letters forKey:@"letters"];
            [extra setObject:s forKey:@"alphaSec"];
        }
    }
}

/* more of a list, as it scrolls into view */
- (void)browserNeed:(SNSection *)s from:(int)index
{
    if ([s->payload isKindOfClass:[NSString class]])
        [NSThread detachNewThreadSelector:@selector(needThread:) toTarget:self
                               withObject:[NSArray arrayWithObjects:s, s->payload, [NSNumber numberWithInt:index], nil]];
}

- (void)needThread:(NSArray *)a
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int total = 0;
    NSDictionary *mc = [[session client] request:@"GET" path:[a objectAtIndex:1] query:nil
                                           start:[[a objectAtIndex:2] intValue] size:100 total:&total];
    NSArray *items = mc ? [PKItem itemsFromContainer:mc] : [NSArray array];
    [self performSelectorOnMainThread:@selector(gotItems:)
                           withObject:[NSArray arrayWithObjects:[a objectAtIndex:0], [a objectAtIndex:2], items, nil]
                        waitUntilDone:NO];
    [pool release];
}

- (void)gotItems:(NSArray *)a
{
    SNSection *s = [a objectAtIndex:0];
    NSMutableArray *its = (NSMutableArray *)s->items;
    NSArray *got = [a objectAtIndex:2];
    int from = [[a objectAtIndex:1] intValue], i;
    if (![got count] && s->asked)                       /* failed: ask again when it's seen */
        [s->asked removeIndex:from / 100];
    for (i = 0; i < (int)[got count] && from + i < (int)[its count]; i++)
        if ([its objectAtIndex:from + i] == (id)[NSNull null])
            [its replaceObjectAtIndex:from + i withObject:[got objectAtIndex:i]];
    [browser sectionUpdated:s];
}

/* Styles, moods, labels, genres: tiles that open the albums (or artists) with that tag */
- (void)buildTags:(NSString *)spec section:(NSString *)sec into:(NSMutableArray *)secs
{
    NSArray *bits = [spec componentsSeparatedByString:@"|"];
    NSString *tag = [bits objectAtIndex:0], *type = [bits lastObject];
    NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/%@?type=%@",
                                                              sec, tag, type] query:nil];
    NSMutableArray *items = [NSMutableArray array];
    NSEnumerator *e = [[mc objectForKey:@"Directory"] objectEnumerator];
    NSDictionary *d;
    while ((d = [e nextObject])) {
        NSString *key = [[[d objectForKey:@"key"] description] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        if (![d objectForKey:@"title"] || !key)
            continue;
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:[d objectForKey:@"title"], @"title",
                          [NSString stringWithFormat:@"list:%@|/library/sections/%@/all?type=%@&%@=%@", type, sec, type, tag, key],
                          @"action", nil]];
    }
    if ([items count])
        [secs addObject:[SNSection kind:SNSecTags title:nil items:items]];
}

- (void)buildCollections:(NSString *)sec into:(NSMutableArray *)secs
{
    NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/collections", sec]
                                           query:nil];
    NSArray *items = mc ? [PKItem itemsFromContainer:mc] : nil;
    if ([items count])
        [secs addObject:grid(items, NO, 0)];
}

/* a folder: its folders, then its tracks */
- (void)buildFolder:(NSString *)key into:(NSMutableArray *)secs
{
    NSDictionary *mc = [[session client] request:@"GET" path:key query:nil];
    NSMutableArray *dirs = [NSMutableArray array], *tracks = [NSMutableArray array];
    NSEnumerator *e = [[PKItem itemsFromContainer:mc] objectEnumerator];
    PKItem *it;
    while ((it = [e nextObject]))
        if ([it itemType] == PKTypeTrack)
            [tracks addObject:it];
        else if ([it key] && [it title])
            [dirs addObject:[NSDictionary dictionaryWithObjectsAndKeys:[it title], @"title", @"", @"sub", @"folder", @"glyph",
                             [@"folder:" stringByAppendingString:[it key]], @"action", nil]];
    if ([dirs count]) {
        SNSection *s = [SNSection kind:SNSecList title:nil items:dirs];
        s->chevron = YES;
        [secs addObject:s];
    }
    if ([tracks count])
        [secs addObject:[SNSection kind:SNSecTracks title:nil items:tracks]];
}

/* the toolbar over a list: what Play plays (the tracks of what's listed) */
- (NSString *)tracksPathForList:(SNPage *)p
{
    int type = [[p->ident substringFromIndex:5] intValue];
    NSString *path = [p->ident substringFromIndex:[p->ident rangeOfString:@"|"].location + 1];
    NSRange q = [path rangeOfString:@"?"];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:@"type=10"];
    NSEnumerator *e;
    NSString *kv;
    if (type == PKTypeTrack)
        return [self sortedPath:p];
    if (q.location == NSNotFound || [path rangeOfString:@"/all?"].location == NSNotFound)
        return path;                                    /* a collection: the server plays its albums */
    e = [[[path substringFromIndex:NSMaxRange(q)] componentsSeparatedByString:@"&"] objectEnumerator];
    while ((kv = [e nextObject]))                       /* the albums' (artists') filters, for their tracks */
        if (![kv hasPrefix:@"type="] && [kv length])
            [parts addObject:[NSString stringWithFormat:@"%@.%@", type == PKTypeAlbum ? @"album" : @"artist", kv]];
    if ([self ruleQuery:p forType:PKTypeTrack])
        [parts addObject:[self ruleQuery:p forType:PKTypeTrack]];
    return [NSString stringWithFormat:@"%@?%@", [path substringToIndex:q.location], [parts componentsJoinedByString:@"&"]];
}

- (void)viewList:(id)sender
{
    SNPage *p = [browser page];
    p->listView = YES;
    [self saveListSettings:p];
    [self load:p];
}

- (void)viewGrid:(id)sender
{
    SNPage *p = [browser page];
    p->listView = NO;
    [self saveListSettings:p];
    [self load:p];
}

- (void)sortBy:(id)sender
{
    SNPage *p = [browser page];
    NSString *k = [sender representedObject];
    if ([k isEqual:p->sortKey])                         /* the same again: the other way */
        p->sortDesc = !p->sortDesc;
    else {
        [p->sortKey release];
        p->sortKey = [k copy];
        p->sortDesc = ![k isEqual:@"titleSort"];        /* newest, most played ... first */
    }
    p->scroll = 0;
    [self saveListSettings:p];
    [self load:p];
}

- (void)browserToolbar:(NSString *)a page:(SNPage *)p
{
    if ([a isEqual:@"filter"]) {
        SNPage *ed = [SNPage page:@"filteredit" title:[NSString stringWithFormat:@"Edit %@ Filter", p->title] tab:tab];
        [filterPage release];
        filterPage = [p retain];
        [self push:ed];
        return;
    }
    if ([a isEqual:@"sort"]) {
        NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        NSString *sorts[6][2] = { { @"Title", @"titleSort" }, { @"Rating", @"userRating" }, { @"Date Added", @"addedAt" },
                                  { @"Date Played", @"lastViewedAt" }, { @"Plays", @"viewCount" }, { @"Random", @"random" } };
        NSMenuItem *mi;
        int i;
        [[m addItemWithTitle:p->title action:nil keyEquivalent:@""] setEnabled:NO];
        if (![p->ident hasPrefix:@"list:10|"]) {
            mi = [m addItemWithTitle:@"List" action:@selector(viewList:) keyEquivalent:@""];
            [mi setState:p->listView ? NSOnState : NSOffState];
            [mi setTarget:self];
            mi = [m addItemWithTitle:@"Grid" action:@selector(viewGrid:) keyEquivalent:@""];
            [mi setState:p->listView ? NSOffState : NSOnState];
            [mi setTarget:self];
            [m addItem:[NSMenuItem separatorItem]];
        }
        for (i = 0; i < 6; i++) {
            mi = [m addItemWithTitle:sorts[i][0] action:@selector(sortBy:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setRepresentedObject:sorts[i][1]];
            if ([sorts[i][1] isEqual:p->sortKey]) {
                [mi setState:NSOnState];
                if (i < 5)
                    [mi setToolTip:p->sortDesc ? @"Descending (choose again for ascending)"
                                               : @"Ascending (choose again for descending)"];
            }
        }
        [self popMenu:m];
        return;
    }
    if (![p->ident hasPrefix:@"list:"])
        return;
    if (p->picked && ([a isEqual:@"play"] || [a isEqual:@"shuffle"] || [a isEqual:@"addqueue"])) {   /* the mix */
        int type = [[p->ident substringFromIndex:5] intValue];
        NSString *path;
        if (![p->picked count]) {
            [browser setStatus:@"Pick a few first: click their pictures"];
            return;
        }
        path = [NSString stringWithFormat:@"/library/sections/%@/all?type=10&%@.id=%@", [[self section] key],
                type == PKTypeArtist ? @"artist" : @"album", [p->picked componentsJoinedByString:@","]];
        if ([a isEqual:@"addqueue"])
            [player addURI:[[session client] libraryURIForKey:path]];
        else
            [player playURI:[[session client] libraryURIForKey:path] shuffle:YES startAt:nil];
        return;
    }
    {
        NSString *uri = [[session client] libraryURIForKey:[self tracksPathForList:p]];
        if ([a isEqual:@"play"] || [a isEqual:@"shuffle"])
            [player playURI:uri shuffle:[a isEqual:@"shuffle"] startAt:nil];
        else if ([a isEqual:@"addqueue"])
            [player addURI:uri];
    }
}

/* ---- filters (Plexamp's filter editor) ----
 * A list's rules: NSDictionaries group (artist album track), field, op, value (ready for
 * a URL), label. They're added to the list's query, prefixed for the list's type
 * (album.genre= on a track list, plain genre= on an album list), joined by & (match
 * all) or wrapped in push/or/pop (match any). Kept per list in defaults (ListRules). */

enum { FText, FTag, FRating, FNumber, FDate, FDecade };
typedef struct { NSString *group, *title, *field; int kind; } SNField;
static SNField filterFields[] = {
    { @"artist", @"Name", @"title", FText }, { @"artist", @"Genre", @"genre", FTag },
    { @"artist", @"Style", @"style", FTag }, { @"artist", @"Mood", @"mood", FTag },
    { @"artist", @"Country", @"country", FTag }, { @"artist", @"Added", @"addedAt", FDate },
    { @"artist", @"Last Played", @"lastViewedAt", FDate }, { @"artist", @"Plays", @"viewCount", FNumber },
    { @"album", @"Name", @"title", FText }, { @"album", @"Genre", @"genre", FTag },
    { @"album", @"Style", @"style", FTag }, { @"album", @"Mood", @"mood", FTag },
    { @"album", @"Record Label", @"studio", FTag }, { @"album", @"Decade", @"decade", FDecade },
    { @"album", @"Added", @"addedAt", FDate }, { @"album", @"Last Played", @"lastViewedAt", FDate },
    { @"album", @"Plays", @"viewCount", FNumber },
    { @"track", @"Name", @"title", FText }, { @"track", @"Rating", @"userRating", FRating },
    { @"track", @"Plays", @"viewCount", FNumber }, { @"track", @"Skips", @"skipCount", FNumber },
    { @"track", @"Added", @"addedAt", FDate }, { @"track", @"Last Played", @"lastViewedAt", FDate } };
#define NFIELDS ((int)(sizeof filterFields / sizeof filterFields[0]))

static int groupType(NSString *g)
{
    return [g isEqual:@"artist"] ? PKTypeArtist : ([g isEqual:@"album"] ? PKTypeAlbum : PKTypeTrack);
}

static NSString *urlEscape(NSString *v)
{
    return [(NSString *)CFURLCreateStringByAddingPercentEscapes(NULL, (CFStringRef)v, NULL,
                                                               CFSTR("!*'();:@&=+$,/?%#[]<> "),
                                                               kCFStringEncodingUTF8) autorelease];
}

/* the rules as query parameters for a list of `type` (nil: none) */
- (NSString *)ruleQuery:(SNPage *)p forType:(int)type
{
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [p->rules objectEnumerator];
    NSDictionary *r;
    while ((r = [e nextObject])) {
        NSString *g = [r objectForKey:@"group"];
        [parts addObject:[NSString stringWithFormat:@"%@%@%@%@", groupType(g) == type ? @"" : [g stringByAppendingString:@"."],
                          [r objectForKey:@"field"], [r objectForKey:@"op"], [r objectForKey:@"value"]]];
    }
    if (![parts count])
        return nil;
    if (p->matchAny && [parts count] > 1)
        return [NSString stringWithFormat:@"push=1&%@&pop=1", [parts componentsJoinedByString:@"&or=1&"]];
    return [parts componentsJoinedByString:@"&"];
}

- (void)loadRules:(SNPage *)p
{
    NSDictionary *d = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"ListRules"] objectForKey:p->ident];
    [p->rules release];
    p->rules = [[NSMutableArray alloc] initWithArray:[d objectForKey:@"rules"]];
    p->matchAny = [[d objectForKey:@"any"] boolValue];
}

- (void)saveRules:(SNPage *)p
{
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:
                                [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"ListRules"]];
    if ([p->rules count])
        [all setObject:[NSDictionary dictionaryWithObjectsAndKeys:p->rules, @"rules",
                        [NSNumber numberWithBool:p->matchAny], @"any", nil] forKey:p->ident];
    else
        [all removeObjectForKey:p->ident];
    [[NSUserDefaults standardUserDefaults] setObject:all forKey:@"ListRules"];
}

/* the editor page's rows */
- (void)buildFilterEditor:(SNPage *)ed
{
    SNPage *p = filterPage;
    NSMutableArray *rows = [NSMutableArray array];
    NSEnumerator *e = [p->rules objectEnumerator];
    NSDictionary *r;
    SNSection *s;
    int i = 0;
    [ed->sections removeAllObjects];
    [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:p->matchAny ? @"Match Any" : @"Match All", @"title",
                     p->matchAny ? @"Shows what matches any one rule (click for all of them)"
                                 : @"Shows what matches every rule (click for any one)", @"sub",
                     @"f-match", @"action", @"sort", @"glyph", nil]];
    while ((r = [e nextObject]))
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[r objectForKey:@"label"], @"title",
                         [NSString stringWithFormat:@"%@ rule: click to change or remove", [[r objectForKey:@"group"] capitalizedString]],
                         @"sub", @"f-rule", @"action", @"filter", @"glyph", [NSNumber numberWithInt:i++], @"index", nil]];
    [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Add Rule", @"title", @"", @"sub", @"f-add", @"action",
                     @"plus", @"glyph", nil]];
    if ([p->rules count])
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Clear All Rules", @"title", @"", @"sub",
                         @"f-clear", @"action", @"x", @"glyph", nil]];
    [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Show Results", @"title",
                     [p->rules count] ? [NSString stringWithFormat:@"%@, %d rule%@", p->title, (int)[p->rules count],
                                         [p->rules count] == 1 ? @"" : @"s"] : @"Everything (no rules)", @"sub",
                     @"f-done", @"action", @"play", @"glyph", nil]];
    s = [SNSection kind:SNSecList title:nil items:rows];
    s->chevron = YES;
    [ed add:s];
    if (![p->rules count])
        [ed add:[SNSection kind:SNSecNote title:@"No rules yet: Add Rule to narrow this list by genre, style, mood, label, decade, rating, plays or dates."
                          items:nil]];
}

- (void)filtersChanged
{
    SNPage *top = [stacks[tab] lastObject];
    [self saveRules:filterPage];
    filterPage->scroll = 0;
    [self load:filterPage];                         /* behind the editor: ready when it's back */
    if ([top->ident isEqual:@"filteredit"]) {
        [self buildFilterEditor:top];
        [browser pageChanged:top];
    }
}

- (void)filterAction:(NSString *)a item:(NSDictionary *)it
{
    if ([a isEqual:@"f-match"]) {
        filterPage->matchAny = !filterPage->matchAny;
        [self filtersChanged];
    } else if ([a isEqual:@"f-clear"]) {
        [filterPage->rules removeAllObjects];
        [self filtersChanged];
    } else if ([a isEqual:@"f-done"])
        [self browserBack];
    else if ([a isEqual:@"f-rule"]) {
        NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        NSDictionary *r = [filterPage->rules objectAtIndex:[[it objectForKey:@"index"] intValue]];
        NSString *op = [r objectForKey:@"op"];
        NSMenuItem *mi;
        [[m addItemWithTitle:[r objectForKey:@"label"] action:nil keyEquivalent:@""] setEnabled:NO];
        if ([op isEqual:@"="] || [op isEqual:@"!="]) {
            mi = [m addItemWithTitle:[op isEqual:@"="] ? @"Change to \u201Cis not\u201D" : @"Change to \u201Cis\u201D"
                              action:@selector(filterFlip:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setRepresentedObject:r];
        }
        mi = [m addItemWithTitle:@"Remove Rule" action:@selector(filterRemove:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:r];
        [self popMenu:m];
    } else if ([a isEqual:@"f-add"]) {
        NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        NSString *last = nil;
        int i;
        [[m addItemWithTitle:@"Add Rule" action:nil keyEquivalent:@""] setEnabled:NO];
        for (i = 0; i < NFIELDS; i++) {
            NSMenuItem *mi;
            if (![filterFields[i].group isEqual:last]) {
                if (last)
                    [m addItem:[NSMenuItem separatorItem]];
                [[m addItemWithTitle:[filterFields[i].group uppercaseString] action:nil keyEquivalent:@""] setEnabled:NO];
                last = filterFields[i].group;
            }
            mi = [m addItemWithTitle:filterFields[i].title action:@selector(filterField:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setTag:i];
        }
        [self popMenu:m];
    }
}

- (void)filterFlip:(id)sender
{
    NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:[sender representedObject]];
    unsigned i = [filterPage->rules indexOfObjectIdenticalTo:[sender representedObject]];
    BOOL is = [[r objectForKey:@"op"] isEqual:@"="];
    NSMutableString *label = [NSMutableString stringWithString:[r objectForKey:@"label"]];
    [label replaceOccurrencesOfString:is ? @" is " : @" is not " withString:is ? @" is not " : @" is "
                              options:0 range:NSMakeRange(0, [label length])];
    [r setObject:is ? @"!=" : @"=" forKey:@"op"];
    [r setObject:label forKey:@"label"];
    if (i != NSNotFound)
        [filterPage->rules replaceObjectAtIndex:i withObject:r];
    [self filtersChanged];
}

- (void)filterRemove:(id)sender
{
    [filterPage->rules removeObjectIdenticalTo:[sender representedObject]];
    [self filtersChanged];
}

/* a value for the field being added: a sheet of choices (or a line to type) */
- (void)filterField:(id)sender
{
    SNField *f = &filterFields[[sender tag]];
    NSString *what = [NSString stringWithFormat:@"%@ %@", [f->group capitalizedString], [f->title lowercaseString]];
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    pendingField = (int)[sender tag];
    if (f->kind == FText) {
        [SNSheetView askText:[what stringByAppendingString:@" contains\u2026"] in:root target:self action:@selector(filterText:)];
        return;
    }
    if (f->kind == FTag) {                         /* the tags come from the server */
        [browser setStatus:@"Loading\u2026"];
        [NSThread detachNewThreadSelector:@selector(filterTagsThread:) toTarget:self
                               withObject:[NSArray arrayWithObjects:f->field, [NSString stringWithFormat:@"%d", groupType(f->group)],
                                           [[self section] key], nil]];
        return;
    }
    [[m addItemWithTitle:[what stringByAppendingString:@"\u2026"] action:nil keyEquivalent:@""] setEnabled:NO];
#define CHOICE(t, o, v) { NSMenuItem *mi = [m addItemWithTitle:(t) action:@selector(filterValue:) keyEquivalent:@""]; \
        [mi setTarget:self]; [mi setRepresentedObject:[NSArray arrayWithObjects:(o), (v), [NSString stringWithFormat:@"%@ %@", what, [(t) lowercaseString]], nil]]; }
    if (f->kind == FRating) {
        CHOICE(@"Is 5 stars", @">=", @"10");
        CHOICE(@"Is 4 stars or more", @">=", @"8");
        CHOICE(@"Is 3 stars or more", @">=", @"6");
        CHOICE(@"Is 2 stars or more", @">=", @"4");
        CHOICE(@"Is rated", @">=", @"1");
    } else if (f->kind == FNumber) {
        CHOICE(@"Is none", @"=", @"0");
        CHOICE(@"Is at least 1", @">=", @"1");
        CHOICE(@"Is at least 5", @">=", @"5");
        CHOICE(@"Is at least 10", @">=", @"10");
        CHOICE(@"Is at least 25", @">=", @"25");
        CHOICE(@"Is at least 50", @">=", @"50");
        CHOICE(@"Is at least 100", @">=", @"100");
        CHOICE(@"Is fewer than 5", @"<=", @"4");
        CHOICE(@"Is fewer than 10", @"<=", @"9");
    } else if (f->kind == FDate) {
        CHOICE(@"In the last 7 days", @">=", @"-7d");
        CHOICE(@"In the last 30 days", @">=", @"-30d");
        CHOICE(@"In the last 3 months", @">=", @"-3mon");
        CHOICE(@"In the last 6 months", @">=", @"-6mon");
        CHOICE(@"In the last year", @">=", @"-1y");
        [m addItem:[NSMenuItem separatorItem]];
        CHOICE(@"Not in the last 30 days", @"<=", @"-30d");
        CHOICE(@"Not in the last 6 months", @"<=", @"-6mon");
        CHOICE(@"Not in the last year", @"<=", @"-1y");
        CHOICE(@"Not in the last 2 years", @"<=", @"-2y");
    } else if (f->kind == FDecade) {
        int y;
        for (y = 2020; y >= 1940; y -= 10)
            CHOICE(([NSString stringWithFormat:@"Is the %ds", y]), @"=", ([NSString stringWithFormat:@"%d", y]));
    }
#undef CHOICE
    [self popMenu:m];
}

- (void)filterTagsThread:(NSArray *)a
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/%@?type=%@",
                                                              [a objectAtIndex:2], [a objectAtIndex:0], [a objectAtIndex:1]] query:nil];
    [self performSelectorOnMainThread:@selector(gotFilterTags:) withObject:mc ? [mc objectForKey:@"Directory"] : [NSArray array]
                        waitUntilDone:NO];
    [pool release];
}

- (void)gotFilterTags:(NSArray *)tags
{
    SNField *f = &filterFields[pendingField];
    NSString *what = [NSString stringWithFormat:@"%@ %@", [f->group capitalizedString], [f->title lowercaseString]];
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSEnumerator *e = [tags objectEnumerator];
    NSDictionary *d;
    [browser setStatus:@""];
    if (![tags count]) {
        [browser setStatus:[NSString stringWithFormat:@"No %@ in this library", [f->title lowercaseString]]];
        return;
    }
    [[m addItemWithTitle:[what stringByAppendingString:@" is\u2026"] action:nil keyEquivalent:@""] setEnabled:NO];
    while ((d = [e nextObject])) {
        NSString *key = [[[d objectForKey:@"key"] description] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        NSMenuItem *mi;
        if (!key || ![d objectForKey:@"title"])
            continue;
        mi = [m addItemWithTitle:[d objectForKey:@"title"] action:@selector(filterValue:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:[NSArray arrayWithObjects:@"=", key,
                                  [NSString stringWithFormat:@"%@ is %@", what, [d objectForKey:@"title"]], nil]];
    }
    [self popMenu:m];
}

- (void)filterText:(NSString *)text
{
    SNField *f = &filterFields[pendingField];
    [self addRule:[NSArray arrayWithObjects:@"=", urlEscape(text),
                   [NSString stringWithFormat:@"%@ %@ contains \u201C%@\u201D", [f->group capitalizedString],
                    [f->title lowercaseString], text], nil]];
}

- (void)filterValue:(id)sender { [self addRule:[sender representedObject]]; }

- (void)addRule:(NSArray *)opValueLabel
{
    SNField *f = &filterFields[pendingField];
    if (!filterPage)
        return;
    [filterPage->rules addObject:[NSDictionary dictionaryWithObjectsAndKeys:f->group, @"group", f->field, @"field",
                                  [opValueLabel objectAtIndex:0], @"op", [opValueLabel objectAtIndex:1], @"value",
                                  [opValueLabel objectAtIndex:2], @"label", nil]];
    [self filtersChanged];
}

/* ---- the mix builders (Plexamp's): "mix:<type>" ----
 * A search field in the header; the picks across the top (click one to take it out);
 * Play Mix; then what to pick next: search results, or artists/albums like the picks
 * (Plex's similar and the sonically nearest), or to begin with the most played. Play
 * Mix plays the picks' tracks shuffled. */

- (void)openMixBuilder:(int)type
{
    mixType = type;
    [mixPicks release];
    mixPicks = [[NSMutableArray alloc] init];
    [mixQuery release];
    mixQuery = nil;
    [searchField setStringValue:@""];
    {
        SNPage *p = [SNPage page:[NSString stringWithFormat:@"mix:%d", type]
                           title:type == PKTypeArtist ? @"Artist Mix Builder" : @"Album Mix Builder" tab:tab];
        p->zoom = 105;                                  /* smaller tiles: more to pick from */
        [self push:p];
    }
}

- (void)addCandidates:(NSArray *)items to:(NSMutableArray *)list seen:(NSMutableSet *)seen type:(int)type
{
    NSEnumerator *e = [items objectEnumerator];
    PKItem *it;
    while ((it = [e nextObject]))
        if ((int)[it itemType] == type && [it ratingKey] && ![seen containsObject:[it ratingKey]]) {
            [seen addObject:[it ratingKey]];
            [list addObject:it];
        }
}

/* worker thread: the page for these picks and this search */
- (void)buildMix:(SNPage *)p picks:(NSArray *)picks query:(NSString *)q section:(NSString *)sec into:(NSMutableArray *)secs
{
    PKClient *c = [session client];
    int type = [[p->ident substringFromIndex:4] intValue], total = 0, i;
    BOOL artists = type == PKTypeArtist;
    NSString *noun = artists ? @"artists" : @"albums";
    NSMutableArray *cands = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *head;
    SNSection *s;
    for (i = 0; i < (int)[picks count]; i++)
        [seen addObject:[[picks objectAtIndex:i] ratingKey]];
    if ([picks count]) {
        NSMutableArray *names = [NSMutableArray array];
        s = [SNSection kind:SNSecShelf title:nil items:picks];
        s->round = artists;
        [secs addObject:s];
        for (i = 0; i < (int)[picks count]; i++)
            [names addObject:[[picks objectAtIndex:i] title] ? [[picks objectAtIndex:i] title] : @""];
        s = [SNSection kind:SNSecList title:nil items:[NSArray arrayWithObject:
               [NSDictionary dictionaryWithObjectsAndKeys:@"Play Mix", @"title", [names componentsJoinedByString:@", "], @"sub",
                @"mix-play", @"action", @"play", @"glyph", @"1", @"big", nil]]];
        s->chevron = YES;
        [secs addObject:s];
    } else {
        s = [SNSection kind:SNSecList title:nil items:[NSArray arrayWithObject:
               [NSDictionary dictionaryWithObjectsAndKeys:@"Build your mix!", @"title",
                [NSString stringWithFormat:@"Click %@ below (or search for them above) to add them to your mix", noun], @"sub",
                @"mix-none", @"action", artists ? @"person" : @"disc", @"glyph", nil]]];
        s->chevron = YES;
        [secs addObject:s];
    }
    if ([q length]) {
        NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=%d&title=%@&sort=titleSort",
                                                   sec, type, urlEscape(q)] query:nil start:0 size:80 total:&total];
        [self addCandidates:[PKItem itemsFromContainer:mc] to:cands seen:seen type:type];
        head = [NSString stringWithFormat:@"Results for \u201C%@\u201D", q];
    } else {
        /* like the last few picks: Plex's similar (artists), then the sonically nearest */
        for (i = (int)[picks count] - 1; i >= 0 && i >= (int)[picks count] - 3; i--) {
            NSString *rk = [[picks objectAtIndex:i] ratingKey];
            if (artists)
                [self addCandidates:[PKItem itemsFromContainer:[c request:@"GET"
                    path:[NSString stringWithFormat:@"/library/metadata/%@/similar?limit=20", rk] query:nil]]
                                 to:cands seen:seen type:type];
            [self addCandidates:[PKItem itemsFromContainer:[c request:@"GET"
                path:[NSString stringWithFormat:@"/library/metadata/%@/nearest?limit=30&maxDistance=0.4", rk] query:nil]]
                             to:cands seen:seen type:type];
        }
        head = [cands count] ? [NSString stringWithFormat:@"Similar %@", noun] : [NSString stringWithFormat:@"Your most played %@", noun];
        if ([cands count] < 24) {                      /* then the most played */
            NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=%d&sort=viewCount:desc",
                                                       sec, type] query:nil start:0 size:60 total:&total];
            if ([cands count]) {                       /* the similar ones get their own heading */
                [secs addObject:header(head, nil)];
                [secs addObject:grid([[cands copy] autorelease], artists, 0)];
                [cands removeAllObjects];
                head = [NSString stringWithFormat:@"Your most played %@", noun];
            }
            [self addCandidates:[PKItem itemsFromContainer:mc] to:cands seen:seen type:type];
        }
    }
    [secs addObject:header(head, nil)];
    if ([cands count])
        [secs addObject:grid(cands, artists, 0)];
    else
        [secs addObject:[SNSection kind:SNSecNote title:[q length] ? @"Nothing by that name" : @"Nothing yet" items:nil]];
}

/* a click on the builder's page: pick it, or take it back out */
- (BOOL)mixClick:(id)item
{
    SNPage *p = [browser page];
    unsigned i;
    if (!([p->ident hasPrefix:@"mix:"] || [p->ident isEqual:@"adventure"]) || ![item isKindOfClass:[PKItem class]] ||
        ![item ratingKey])
        return NO;
    for (i = 0; i < [mixPicks count]; i++)
        if ([[[mixPicks objectAtIndex:i] ratingKey] isEqual:[item ratingKey]]) {
            [mixPicks removeObjectAtIndex:i];
            [self load:p];
            return YES;
        }
    [mixPicks addObject:item];
    [mixQuery release];                                /* picked from a search: back to suggestions */
    mixQuery = nil;
    [searchField setStringValue:@""];
    p->scroll = 0;
    [self load:p];
    return YES;
}

- (void)playMix
{
    NSMutableArray *ids = [NSMutableArray array];
    NSEnumerator *e = [mixPicks objectEnumerator];
    PKItem *it;
    while ((it = [e nextObject]))
        [ids addObject:[it ratingKey]];
    if (![ids count])
        return;
    {
        NSString *path = [NSString stringWithFormat:@"/library/sections/%@/all?type=10&%@.id=%@", [[self section] key],
                          mixType == PKTypeArtist ? @"artist" : @"album", [ids componentsJoinedByString:@","]];
        PKItem *first = [mixPicks objectAtIndex:0];
        [self rememberPlayed:[NSDictionary dictionaryWithObjectsAndKeys:@"playlist", @"type", path, @"key",
                              [NSString stringWithFormat:[mixPicks count] > 1 ? @"%@ & More Mix" : @"%@ Mix", [first title]], @"title",
                              @"Mix", @"parentTitle", SNItemThumb(first) ? SNItemThumb(first) : @"", @"thumb", nil]];
        [player playURI:[[session client] libraryURIForKey:path] shuffle:YES startAt:nil];
    }
}

/* ---- the Search tab's explorations ----
 * Aural Fixations: Top Artists / Albums / Tracks (most played), Best Of (a year's most
 * played tracks). Sonic Explorations: Sonic Adventure (a sonic path through the tracks
 * picked, /computePath between each pair) and Sonic Sage (a language model picks songs
 * for what you ask; they're matched to the library). */

- (void)fillSearchRoot:(SNPage *)p
{
    NSString *all = [NSString stringWithFormat:@"/library/sections/%@/all?type=", [[self section] key]];
    SNSection *s;
    [p->sections removeAllObjects];
    s = [SNSection kind:SNSecHeader title:@"Aural Fixations" items:nil];
    [p add:s];
    s = [SNSection kind:SNSecList title:nil items:[NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@"Top Artists", @"title", @"", @"sub", @"person", @"glyph",
         [NSString stringWithFormat:@"hub:artist|%@8&viewCount>=1&sort=viewCount:desc", all], @"action", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"Top Albums", @"title", @"", @"sub", @"disc", @"glyph",
         [NSString stringWithFormat:@"hub:album|%@9&viewCount>=1&sort=viewCount:desc", all], @"action", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"Top Tracks", @"title", @"", @"sub", @"note", @"glyph",
         [NSString stringWithFormat:@"hub:track|%@10&viewCount>=1&sort=viewCount:desc", all], @"action", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"Best Of\u2026", @"title", @"", @"sub", @"flame", @"glyph",
         @"bestof", @"action", nil], nil]];
    s->chevron = YES;
    [p add:s];
    s = [SNSection kind:SNSecHeader title:@"Sonic Explorations" items:nil];
    [p add:s];
    s = [SNSection kind:SNSecList title:nil items:[NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@"Sonic Adventure", @"title",
         @"Pick tracks; Sonora finds a sonic path between them", @"sub", @"radio", @"glyph", @"adventure", @"action", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"Sonic Sage", @"title",
         @"Ask for music in your own words", @"sub", @"search", @"glyph", @"sage", @"action", nil], nil]];
    s->chevron = YES;
    [p add:s];
}

/* Best Of: which year */
- (void)bestOfThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/year?type=9",
                                                              [[self section] key]] query:nil];
    [self performSelectorOnMainThread:@selector(gotYears:) withObject:mc ? [mc objectForKey:@"Directory"] : [NSArray array]
                        waitUntilDone:NO];
    [pool release];
}

- (void)gotYears:(NSArray *)years
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSEnumerator *e = [years objectEnumerator];
    NSDictionary *d;
    [[m addItemWithTitle:@"Best of\u2026" action:nil keyEquivalent:@""] setEnabled:NO];
    while ((d = [e nextObject])) {
        NSMenuItem *mi = [m addItemWithTitle:[[d objectForKey:@"title"] description] action:@selector(bestOfYear:) keyEquivalent:@""];
        [mi setTarget:self];
    }
    [self popMenu:m];
}

- (void)bestOfYear:(id)sender
{
    NSString *y = [sender title];
    [self push:[SNPage page:[NSString stringWithFormat:@"hub:track|/library/sections/%@/all?type=10&album.year=%@&viewCount>=1&sort=viewCount:desc",
                             [[self section] key], y]
                      title:[@"Best of " stringByAppendingString:y] tab:tab]];
}

/* ---- Sonic Adventure ("adventure") ---- */

- (void)openAdventure
{
    mixType = PKTypeTrack;
    [mixPicks release];
    mixPicks = [[NSMutableArray alloc] init];
    [mixQuery release];
    mixQuery = nil;
    [self push:[SNPage page:@"adventure" title:@"Sonic Adventure" tab:tab]];
}

static SNSection *rows(NSArray *items)
{
    SNSection *s = [SNSection kind:SNSecList title:nil items:items];
    return s;
}

- (void)buildAdventure:(NSArray *)picks query:(NSString *)q section:(NSString *)sec into:(NSMutableArray *)secs
                 extra:(NSMutableDictionary *)extra
{
    PKClient *c = [session client];
    int total = 0, i;
    SNSection *s;
    if ([picks count] >= 2) {                       /* the path: start to the next stop, and on */
        NSMutableArray *path = [NSMutableArray array], *ids = [NSMutableArray array];
        for (i = 0; i + 1 < (int)[picks count]; i++) {
            NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/computePath?startID=%@&endID=%@",
                                                       sec, [[picks objectAtIndex:i] ratingKey], [[picks objectAtIndex:i + 1] ratingKey]]
                                    query:nil];
            NSArray *leg = [PKItem itemsFromContainer:mc];
            if (![leg count])
                leg = [NSArray arrayWithObjects:[picks objectAtIndex:i], [picks objectAtIndex:i + 1], nil];
            if ([path count] && [[[leg objectAtIndex:0] ratingKey] isEqual:[[path lastObject] ratingKey]])
                leg = [leg subarrayWithRange:NSMakeRange(1, [leg count] - 1)];    /* the shared stop once */
            [path addObjectsFromArray:leg];
        }
        for (i = 0; i < (int)[path count]; i++)
            [ids addObject:[[path objectAtIndex:i] ratingKey]];
        [extra setObject:ids forKey:@"path"];
        [extra setObject:path forKey:@"pathItems"];
        s = rows([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Play Adventure", @"title",
                    [NSString stringWithFormat:@"%d tracks from %@ to %@", (int)[path count], [[picks objectAtIndex:0] title],
                     [[picks lastObject] title]], @"sub", @"adv-play", @"action", @"play", @"glyph", @"1", @"big", nil]]);
        s->chevron = YES;
        [secs addObject:s];
    }
    if ([picks count]) {
        [secs addObject:header(@"Your stops", @"click one to take it out")];
        [secs addObject:rows(picks)];
        if ([picks count] >= 2 && [[extra objectForKey:@"pathItems"] count]) {
            [secs addObject:header(@"The path", nil)];
            [secs addObject:[SNSection kind:SNSecTracks title:nil items:[extra objectForKey:@"pathItems"]]];
            [extra removeObjectForKey:@"pathItems"];
        }
    } else
        [secs addObject:[SNSection kind:SNSecNote title:@"Add at least two tracks to start your adventure: Sonora builds a sonic path between them."
                                      items:nil]];
    if ([picks count] == 1)
        [secs addObject:[SNSection kind:SNSecNote title:@"One more track, and the path appears." items:nil]];
    if ([q length]) {
        NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&title=%@&sort=titleSort",
                                                   sec, urlEscape(q)] query:nil start:0 size:60 total:&total];
        NSArray *found = mc ? [PKItem itemsFromContainer:mc] : nil;
        [secs addObject:header([NSString stringWithFormat:@"Tracks named \u201C%@\u201D", q], @"click to add")];
        [secs addObject:[found count] ? rows(found) : [SNSection kind:SNSecNote title:@"No tracks by that name" items:nil]];
    } else if (![picks count])
        [secs addObject:[SNSection kind:SNSecNote title:@"Search for tracks with the field above." items:nil]];
}

- (void)playBuiltPath
{
    if (![builtPath count])
        return;
    [player playURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@",
                                                        [builtPath componentsJoinedByString:@","]]]
            shuffle:NO startAt:nil];
}

/* ---- Sonic Sage ("sage") ---- */

- (NSString *)sageModel
{
    NSString *m = [[NSUserDefaults standardUserDefaults] stringForKey:@"SageModel"];
    return [m length] ? m : @"claude-opus-5-5";
}

- (NSString *)sageModelName:(NSString *)m
{
    if ([m isEqual:@"claude-opus-5-5"]) return @"Claude Opus 5.5";
    if ([m isEqual:@"claude-sonnet-5-5"]) return @"Claude Sonnet 5.5";
    if ([m isEqual:@"claude-haiku-5-5"]) return @"Claude Haiku 5.5";
    return [NSString stringWithFormat:@"OpenAI %@", m];
}

- (NSString *)sageKeyAccount { return [SNSage isClaude:[self sageModel]] ? @"claude-api-key" : @"openai-api-key"; }

- (void)openSage
{
    [sagePrompt release];
    sagePrompt = nil;
    [self push:[SNPage page:@"sage" title:@"Sonic Sage" tab:tab]];
}

- (void)buildSage:(NSString *)prompt section:(NSString *)sec into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra
{
    PKClient *c = [session client];
    NSString *model = [self sageModel], *key = [self apiKey:[self sageKeyAccount] source:NULL], *err = nil;
    NSMutableArray *artists = [NSMutableArray array], *found = [NSMutableArray array], *missing = [NSMutableArray array];
    NSMutableArray *ids = [NSMutableArray array];
    NSDictionary *answer, *mc;
    NSEnumerator *e;
    PKItem *it;
    int total = 0;
    BOOL claude = [SNSage isClaude:model];
    if (![key length]) {
        SNSection *s = rows([NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:claude ? @"Enter Your Claude API Key\u2026" : @"Enter Your OpenAI API Key\u2026", @"title",
             claude ? @"Create one at console.anthropic.com (on any computer), then type or paste it here"
                    : @"Create one at platform.openai.com (on any computer), then type or paste it here", @"sub",
             claude ? @"sage-key-claude" : @"sage-key-openai", @"action", @"settings", @"glyph", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:@"Models, Prices and Key Files\u2026", @"title",
             [NSString stringWithFormat:@"Now: %@; or put the key in a file", [self sageModelName:model]], @"sub",
             @"aisettings", @"action", @"settings", @"glyph", nil], nil]);
        s->chevron = YES;
        [secs addObject:[SNSection kind:SNSecNote title:[NSString stringWithFormat:@"Sonic Sage needs an API key for %@.",
                                                         claude ? @"Claude" : @"OpenAI"] items:nil]];
        [secs addObject:s];
        return;
    }
    if (![prompt length]) {
        SNSection *s;
        [secs addObject:[SNSection kind:SNSecNote title:@"Ask for music in your own words in the field above, then press Return." items:nil]];
        [secs addObject:header(@"For example", nil)];
        s = rows([NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:@"Rainy Sunday morning with coffee", @"title", @"", @"sub", @"sage-ask", @"action", @"search", @"glyph", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:@"Pop-punk for a summer road trip", @"title", @"", @"sub", @"sage-ask", @"action", @"search", @"glyph", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:@"Quiet songs to fall asleep to", @"title", @"", @"sub", @"sage-ask", @"action", @"search", @"glyph", nil], nil]);
        s->chevron = YES;
        [secs addObject:s];
        [secs addObject:[SNSection kind:SNSecFooter title:[NSString stringWithFormat:@"Using %@", [self sageModelName:model]] items:nil]];
        return;
    }
    /* the library's artists, most played first, to steer the picks */
    mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=8&sort=viewCount:desc", sec]
              query:nil start:0 size:400 total:&total];
    e = [[PKItem itemsFromContainer:mc] objectEnumerator];
    while ((it = [e nextObject]))
        if ([it title])
            [artists addObject:[it title]];
    answer = [SNSage songsFor:prompt artists:artists model:model key:key error:&err];
    if (!answer) {
        [secs addObject:[SNSection kind:SNSecNote title:err items:nil]];
        return;
    }
    [self noteSageCost:answer model:model];
    found = [self matchSongs:[answer objectForKey:@"songs"] section:sec missing:missing];
    e = [found objectEnumerator];
    while ((it = [e nextObject]))
        [ids addObject:[it ratingKey]];
    [extra setObject:ids forKey:@"path"];
    if ([found count]) {
        SNSection *s = rows([NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"Play \u201C%@\u201D", [answer objectForKey:@"title"] ? [answer objectForKey:@"title"] : prompt], @"title",
            [NSString stringWithFormat:@"%d of the %d songs Sonic Sage chose are in your library", (int)[found count],
             (int)([found count] + [missing count])], @"sub", @"sage-play", @"action", @"play", @"glyph", @"1", @"big", nil]]);
        s->chevron = YES;
        [secs addObject:s];
        [secs addObject:header(@"Sonic Sage's picks", [self sageModelName:model])];
        [secs addObject:[SNSection kind:SNSecTracks title:nil items:found]];
    } else
        [secs addObject:[SNSection kind:SNSecNote title:@"None of Sonic Sage's picks are in this library; try asking another way." items:nil]];
    if ([missing count]) {
        [secs addObject:header(@"Not in your library", nil)];
        [secs addObject:rows(missing)];
    }
    if ([[NSUserDefaults standardUserDefaults] stringForKey:@"SageLastCost"])
        [secs addObject:[SNSection kind:SNSecFooter title:[[NSUserDefaults standardUserDefaults] stringForKey:@"SageLastCost"] items:nil]];
}

- (void)sageKeyEntered:(NSString *)key
{
    key = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![key length])
        return;
    [session setSecret:key account:pendingKeyAccount];
    [self forgetKeyState];
    [browser setStatus:@"API key saved in your keychain"];
    if ([[browser page]->ident isEqual:@"sage"] || [[browser page]->ident isEqual:@"settings"] ||
        [[browser page]->ident isEqual:@"aisettings"])
        [self load:[browser page]];
}

- (void)askForKey:(NSString *)account
{
    [pendingKeyAccount release];
    pendingKeyAccount = [account copy];
    [SNSheetView askText:[account isEqual:@"claude-api-key"] ? @"Your Claude API key (from console.anthropic.com)"
                                                             : @"Your OpenAI API key (from platform.openai.com)"
                      in:root target:self action:@selector(sageKeyEntered:) secure:YES];
}

- (void)sageModelMenu
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSString *models[4][2] = { { @"claude-opus-5-5", @"Best picks (the default)" }, { @"claude-sonnet-5-5", @"Quicker, a little lighter" },
                               { @"claude-haiku-5-5", @"Fastest and cheapest" }, { @"gpt-4o", @"Needs an OpenAI key" } };
    int i;
    [[m addItemWithTitle:@"Sonic Sage Model" action:nil keyEquivalent:@""] setEnabled:NO];
    for (i = 0; i < 4; i++) {
        NSMenuItem *mi = [m addItemWithTitle:[self sageModelName:models[i][0]] action:@selector(setSageModelFrom:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:models[i][0]];
        [mi setToolTip:models[i][1]];
        [mi setState:[models[i][0] isEqual:[self sageModel]] ? NSOnState : NSOffState];
    }
    [self popMenu:m];
}

- (void)setSageModelFrom:(id)sender
{
    [[NSUserDefaults standardUserDefaults] setObject:[sender representedObject] forKey:@"SageModel"];
    if ([[browser page]->ident isEqual:@"sage"] || [[browser page]->ident isEqual:@"settings"])
        [self load:[browser page]];
}

/* the explorations' clicks (YES: it was one of theirs) */
- (BOOL)explorationAction:(NSString *)a item:(NSDictionary *)item
{
    if ([a hasPrefix:@"hub:"])
        [self push:[SNPage page:a title:[item objectForKey:@"title"] tab:tab]];
    else if ([a isEqual:@"bestof"])
        [NSThread detachNewThreadSelector:@selector(bestOfThread) toTarget:self withObject:nil];
    else if ([a isEqual:@"adventure"])
        [self openAdventure];
    else if ([a isEqual:@"sage"])
        [self openSage];
    else if ([a isEqual:@"adv-play"] || [a isEqual:@"sage-play"])
        [self playBuiltPath];
    else if ([a isEqual:@"sage-key-claude"])
        [self askForKey:@"claude-api-key"];
    else if ([a isEqual:@"sage-key-openai"])
        [self askForKey:@"openai-api-key"];
    else if ([a isEqual:@"sage-model"])
        [self sageModelMenu];
    else if ([a isEqual:@"sage-ask"]) {
        [searchField setStringValue:[item objectForKey:@"title"]];
        [self searchChanged:nil];
    } else
        return NO;
    return YES;
}

/* ---- AI settings: models, prices, keys ("aisettings") ----
 * A key comes from the login keychain (typed or pasted in Sonora), or from a text file
 * holding just the key: ~/Library/Application Support/Sonora/claude-api-key.txt (or
 * openai-api-key.txt), or the same name in /Users/Shared/Sonora for every account. A
 * file is handy on a PowerPC Mac, where a long key is easiest to bring over as a file. */

static NSString *keyFileName(NSString *account) { return [account stringByAppendingString:@".txt"]; }

- (NSArray *)keyFilePaths:(NSString *)account
{
    NSString *support = [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                         stringByAppendingPathComponent:@"Sonora"];
    return [NSArray arrayWithObjects:[support stringByAppendingPathComponent:keyFileName(account)],
            [@"/Users/Shared/Sonora" stringByAppendingPathComponent:keyFileName(account)], nil];
}

/* the key, and where it came from ("keychain" or the file's path) */
- (NSString *)apiKey:(NSString *)account source:(NSString **)src
{
    NSString *k = [session secret:account];
    NSEnumerator *e;
    NSString *f;
    if ([k length]) {
        if (src)
            *src = @"keychain";
        return k;
    }
    e = [[self keyFilePaths:account] objectEnumerator];
    while ((f = [e nextObject])) {
        NSString *s = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:NULL];
        s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([s length]) {
            if (src)
                *src = f;
            return s;
        }
    }
    if (src)
        *src = nil;
    return nil;
}

/* about what one question costs: ~3,500 tokens in (the library's artists), ~1,800 out */
- (NSString *)costGuess:(NSString *)model
{
    double inP, outP, c;
    [SNSage pricesFor:model input:&inP output:&outP];
    c = (3500 * inP + 1800 * outP) / 1e6;
    if (c <= 0)
        return @"price unknown";
    if (c < 0.01)
        return [NSString stringWithFormat:@"about %.2f\u00A2 a question", c * 100];
    return [NSString stringWithFormat:@"about %.0f\u00A2 a question", c * 100];
}

- (void)noteSageCost:(NSDictionary *)answer model:(NSString *)model
{
    double inP, outP, c;
    int nIn = [[answer objectForKey:@"_in"] intValue], nOut = [[answer objectForKey:@"_out"] intValue];
    NSNumberFormatter *nf = [[[NSNumberFormatter alloc] init] autorelease];
    if (!nIn && !nOut)
        return;
    [nf setFormatterBehavior:NSNumberFormatterBehavior10_4];
    [nf setNumberStyle:NSNumberFormatterDecimalStyle];
    [SNSage pricesFor:model input:&inP output:&outP];
    c = (nIn * inP + nOut * outP) / 1e6;
    [[NSUserDefaults standardUserDefaults] setObject:
     [NSString stringWithFormat:c < 0.01 ? @"Last question: %@ tokens in, %@ out, about $%.4f with %@"
                                          : @"Last question: %@ tokens in, %@ out, about $%.3f with %@",
      [nf stringFromNumber:[NSNumber numberWithInt:nIn]], [nf stringFromNumber:[NSNumber numberWithInt:nOut]], c,
      [self sageModelName:model]] forKey:@"SageLastCost"];
}

- (void)keyRows:(NSString *)account name:(NSString *)name site:(NSString *)site into:(SNPage *)p
{
    NSString *src = nil, *k = [self apiKey:account source:&src], *home = NSHomeDirectory();
    NSMutableArray *r = [NSMutableArray array];
    NSString *where = !k ? @"Not set" : ([src isEqual:@"keychain"] ? @"Saved in your keychain" :
                      [NSString stringWithFormat:@"Read from %@", [src hasPrefix:home] ?
                       [@"~" stringByAppendingString:[src substringFromIndex:[home length]]] : src]);
    SNSection *s;
    [p add:header([NSString stringWithFormat:@"%@ API Key", name], where)];
    [r addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Enter or Paste a Key\u2026", @"title",
                  [NSString stringWithFormat:@"Kept in your login keychain; create one at %@", site], @"sub",
                  [@"key-enter:" stringByAppendingString:account], @"action", @"settings", @"glyph", nil]];
    if (k)
        [r addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Test the Key", @"title", @"Asks for the list of models (free)", @"sub",
                      [@"key-test:" stringByAppendingString:account], @"action", @"check", @"glyph", nil]];
    if ([src isEqual:@"keychain"])
        [r addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Remove the Key", @"title", @"From your keychain", @"sub",
                      [@"key-remove:" stringByAppendingString:account], @"action", @"x", @"glyph", nil]];
    s = [SNSection kind:SNSecList title:nil items:r];
    s->chevron = YES;
    [p add:s];
}

- (void)fillAISettings:(SNPage *)p
{
    NSString *models[4][2] = { { @"claude-opus-5-5", @"The best picks" }, { @"claude-sonnet-5-5", @"Quicker, nearly as good" },
                               { @"claude-haiku-5-5", @"Fastest and cheapest" }, { @"gpt-4o", @"OpenAI (needs an OpenAI key)" } };
    NSMutableArray *r = [NSMutableArray array];
    NSString *now = [self sageModel], *last = [[NSUserDefaults standardUserDefaults] stringForKey:@"SageLastCost"];
    SNSection *s;
    int i;
    [p->sections removeAllObjects];
    [p add:header(@"Model", @"for Sonic Sage and the AI DJ")];
    for (i = 0; i < 4; i++)
        [r addObject:[NSDictionary dictionaryWithObjectsAndKeys:[self sageModelName:models[i][0]], @"title",
                      [NSString stringWithFormat:@"%@: %@", models[i][1], [self costGuess:models[i][0]]], @"sub",
                      [@"sage-model:" stringByAppendingString:models[i][0]], @"action",
                      [models[i][0] isEqual:now] ? @"check" : @"blank", @"glyph", nil]];
    s = [SNSection kind:SNSecList title:nil items:r];
    s->chevron = YES;
    [p add:s];
    if (last)
        [p add:[SNSection kind:SNSecFooter title:last items:nil]];
    [self keyRows:@"claude-api-key" name:@"Claude" site:@"console.anthropic.com" into:p];
    [self keyRows:@"openai-api-key" name:@"OpenAI" site:@"platform.openai.com" into:p];
    [p add:header(@"Where keys come from", nil)];
    s = [SNSection kind:SNSecText title:nil items:nil];
    s->expanded = YES;
    s->payload = [[NSString stringWithFormat:
        @"A Claude key comes from the Claude Console (console.anthropic.com > API Keys), with an account that has credit; "
         "a claude.ai subscription doesn't cover it. An OpenAI key comes from platform.openai.com.\n\n"
         "Type or paste it with Enter or Paste a Key. Or, since a long key is easiest to bring to an older Mac as a file, "
         "put it alone in a plain text file:\n"
         "    ~/Library/Application Support/Sonora/claude-api-key.txt   (just for you)\n"
         "    /Users/Shared/Sonora/claude-api-key.txt   (for every account on this Mac)\n"
         "(openai-api-key.txt for OpenAI). A key in the keychain is used first.\n\n"
         "Each question sends your request and the names of your most played artists (not your files, not your account "
         "details), and costs a few tokens at the prices above, billed by Anthropic or OpenAI to the key's account."] retain];
    [p add:s];
}

- (void)keyTestThread:(NSArray *)a                    /* key, claude? */
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *why = [SNSage checkKey:[a objectAtIndex:0] claude:[[a objectAtIndex:1] boolValue]];
    [self performSelectorOnMainThread:@selector(setStatusFromThread:)
                           withObject:why ? why : @"The key works" waitUntilDone:NO];
    [pool release];
}

/* the settings page's clicks (YES: it was one of them) */
- (BOOL)aiAction:(NSString *)a
{
    SNPage *p = [browser page];
    if ([a isEqual:@"aisettings"])
        [self push:[SNPage page:@"aisettings" title:@"Sonic Sage & AI DJ" tab:tab]];
    else if ([a hasPrefix:@"sage-model:"]) {
        [self forgetKeyState];
        [[NSUserDefaults standardUserDefaults] setObject:[a substringFromIndex:11] forKey:@"SageModel"];
        [self load:p];
    } else if ([a hasPrefix:@"key-enter:"])
        [self askForKey:[a substringFromIndex:10]];
    else if ([a hasPrefix:@"key-test:"]) {
        NSString *acct = [a substringFromIndex:9], *k = [self apiKey:acct source:NULL];
        [browser setStatus:@"Testing the key\u2026"];
        if (k)
            [NSThread detachNewThreadSelector:@selector(keyTestThread:) toTarget:self
                                   withObject:[NSArray arrayWithObjects:k, [NSNumber numberWithBool:[acct isEqual:@"claude-api-key"]], nil]];
    } else if ([a hasPrefix:@"key-remove:"]) {
        [self forgetKeyState];
        [session removeSecret:[a substringFromIndex:11]];
        [browser setStatus:@"Key removed from your keychain"];
        [self load:p];
    } else
        return NO;
    return YES;
}

/* ---- Downloads ---- */

- (void)downloadsChanged
{
    SNPage *p = [browser page];
    [self applyLocalFiles];
    if (p && [p->ident isEqual:@"downloads"]) {
        float keep = p->scroll;
        [self fillDownloads:p];
        p->scroll = keep;
        [browser pageChanged:p];
    }
}

static NSString *sizeText(long long b)
{
    return b >= 1000000000LL ? [NSString stringWithFormat:@"%.1f GB", b / 1e9] : [NSString stringWithFormat:@"%.0f MB", b / 1e6];
}

- (void)setOffline:(BOOL)yn
{
    offline = yn;
    [browser setStatus:yn ? @"Offline: downloads play from this Mac" :
                            [NSString stringWithFormat:@"Connected to %@", [session serverName] ? [session serverName] : @"Plex"]];
    if ([[browser page]->ident isEqual:@"downloads"])
        [self downloadsChanged];
}

/* a download's tracks, as tracks the player can take with no server */
- (NSArray *)localTracksOf:(NSDictionary *)d
{
    NSMutableArray *out = [NSMutableArray array];
    NSEnumerator *e = [[d objectForKey:@"tracks"] objectEnumerator];
    NSDictionary *t;
    while ((t = [e nextObject])) {
        NSMutableDictionary *m;
        if (![[t objectForKey:@"done"] boolValue] || ![t objectForKey:@"partKey"])
            continue;
        m = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"track", @"type", [t objectForKey:@"ratingKey"], @"ratingKey",
             [t objectForKey:@"title"], @"title", [t objectForKey:@"artist"], @"grandparentTitle",
             [t objectForKey:@"album"], @"parentTitle",
             [NSArray arrayWithObject:[NSDictionary dictionaryWithObject:
                 [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[t objectForKey:@"partKey"], @"key",
                                           [t objectForKey:@"size"], @"size", nil]] forKey:@"Part"]], @"Media", nil];
        if ([t objectForKey:@"duration"])
            [m setObject:[t objectForKey:@"duration"] forKey:@"duration"];
        if ([[t objectForKey:@"thumb"] length] || [[d objectForKey:@"thumb"] length])
            [m setObject:[[t objectForKey:@"thumb"] length] ? [t objectForKey:@"thumb"] : [d objectForKey:@"thumb"] forKey:@"parentThumb"];
        [out addObject:[PKItem itemWithDictionary:m]];
    }
    return out;
}

- (void)playDownload:(NSString *)key shuffle:(BOOL)shuffle
{
    NSDictionary *d = [downloads itemForKey:key];
    NSArray *tracks = d ? [self localTracksOf:d] : nil;
    stoppedByUser = NO;
    if (![tracks count]) {
        [browser setStatus:@"Nothing of it has finished downloading yet"];
        return;
    }
    if (offline)
        [player playLocalTracks:tracks shuffle:shuffle startAt:0];
    else
        [self play:[self itemFromDownload:d] shuffle:shuffle];
}

- (void)miPlayDownload:(id)sender { [self playDownload:[sender representedObject] shuffle:NO]; }
- (void)miShuffleDownload:(id)sender { [self playDownload:[sender representedObject] shuffle:YES]; }

/* everything downloaded, shuffled, offline or not */
- (void)shuffleAllDownloads
{
    NSMutableArray *all = [NSMutableArray array];
    NSEnumerator *e = [[downloads items] objectEnumerator];
    NSDictionary *d;
    while ((d = [e nextObject]))
        [all addObjectsFromArray:[self localTracksOf:d]];
    stoppedByUser = NO;
    if ([all count])
        [player playLocalTracks:all shuffle:YES startAt:0];
}

- (void)fillDownloads:(SNPage *)p
{
    NSArray *its = [downloads items];
    NSMutableArray *r = [NSMutableArray array];
    NSEnumerator *e = [its objectEnumerator];
    NSDictionary *it, *fs;
    SNSection *s;
    [p->sections removeAllObjects];
    if (![its count]) {
        [p note:@"Nothing downloaded yet. Choose Download from the \u22EE menu of an album, a playlist, an artist or a track: it stays on this Mac, ready to play."];
        return;
    }
    while ((it = [e nextObject])) {
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObjectsAndKeys:[it objectForKey:@"title"], @"title",
                                    [NSString stringWithFormat:@"%@ \u2013 %@", [[it objectForKey:@"kind"] capitalizedString],
                                     [downloads statusOf:it]], @"sub",
                                    [@"dl:" stringByAppendingString:[it objectForKey:@"key"]], @"action", @"download", @"glyph", nil];
        if ([it objectForKey:@"thumb"])
            [row setObject:[it objectForKey:@"thumb"] forKey:@"thumb"];
        [r addObject:row];
    }
    {   /* offline mode, and everything shuffled */
        SNSection *top = [SNSection kind:SNSecList title:nil items:[NSArray arrayWithObjects:
            [NSDictionary dictionaryWithObjectsAndKeys:offline ? @"Offline Mode: On" : @"Offline Mode: Off", @"title",
             offline ? @"Playing from this Mac only, no server (click to go back online)"
                     : @"Click to play only what's downloaded, with no network", @"sub",
             @"dl-offline", @"action", offline ? @"check" : @"download", @"glyph", nil],
            [NSDictionary dictionaryWithObjectsAndKeys:@"Shuffle All Downloads", @"title", @"From this Mac", @"sub",
             @"dl-shuffle", @"action", @"shuffle", @"glyph", nil], nil]];
        top->chevron = YES;
        [p add:top];
    }
    fs = [[NSFileManager defaultManager] fileSystemAttributesAtPath:NSHomeDirectory()];
    [p add:header([NSString stringWithFormat:@"%d downloaded", (int)[its count]],
                  [NSString stringWithFormat:@"%@ used, %@ free on this disk", sizeText([downloads bytes]),
                   sizeText([[fs objectForKey:NSFileSystemFreeSize] longLongValue])])];
    s = [SNSection kind:SNSecList title:nil items:r];
    s->chevron = YES;
    [p add:s];
}

/* a downloaded thing as an item to play or open */
- (PKItem *)itemFromDownload:(NSDictionary *)d
{
    NSString *kind = [d objectForKey:@"kind"];
    NSMutableDictionary *m = [NSMutableDictionary dictionaryWithObjectsAndKeys:kind, @"type", [d objectForKey:@"ratingKey"], @"ratingKey",
                              [d objectForKey:@"title"], @"title", nil];
    if ([d objectForKey:@"thumb"])
        [m setObject:[d objectForKey:@"thumb"] forKey:@"thumb"];
    if ([kind isEqual:@"playlist"])
        [m setObject:[NSString stringWithFormat:@"/playlists/%@/items", [d objectForKey:@"ratingKey"]] forKey:@"key"];
    if ([d objectForKey:@"parentRatingKey"])
        [m setObject:[d objectForKey:@"parentRatingKey"] forKey:@"parentRatingKey"];
    return [PKItem itemWithDictionary:m];
}

- (void)downloadMenu:(NSDictionary *)d
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    PKItem *it = [self itemFromDownload:d];
    NSMenuItem *mi;
    [[m addItemWithTitle:[d objectForKey:@"title"] action:nil keyEquivalent:@""] setEnabled:NO];
    mi = [m addItemWithTitle:@"Play" action:@selector(miPlayDownload:) keyEquivalent:@""];
    [mi setTarget:self];
    [mi setRepresentedObject:[d objectForKey:@"key"]];
    if (![[d objectForKey:@"kind"] isEqual:@"track"]) {
        mi = [m addItemWithTitle:@"Shuffle" action:@selector(miShuffleDownload:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:[d objectForKey:@"key"]];
        if (!offline) {
            mi = [m addItemWithTitle:[NSString stringWithFormat:@"Go to %@", [[d objectForKey:@"kind"] capitalizedString]]
                              action:@selector(miOpen:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setRepresentedObject:it];
        }
    }
    [m addItem:[NSMenuItem separatorItem]];
    mi = [m addItemWithTitle:@"Remove Download" action:@selector(miRemoveDownload:) keyEquivalent:@""];
    [mi setTarget:self];
    [mi setRepresentedObject:[d objectForKey:@"key"]];
    [mi setToolTip:@"Deletes its files from this Mac (it stays in your library)"];
    [self popMenu:m];
}

- (void)miOpen:(id)sender
{
    SNPage *p = [self pageFor:[sender representedObject]];
    if (p)
        [self push:p];
}

- (void)miDownload:(id)sender
{
    [downloads download:[sender representedObject]];
    [browser setStatus:[NSString stringWithFormat:@"Downloading \u201C%@\u201D (see Downloads)", [[sender representedObject] title]]];
}

- (void)miRemoveDownload:(id)sender
{
    [downloads remove:[sender representedObject]];
}

/* songs ({title, artist}) to the library's tracks: by title and artist, then by title
 * with a loose artist match; the ones not found go in missing (title, sub) */
- (NSMutableArray *)matchSongs:(NSArray *)songs section:(NSString *)sec missing:(NSMutableArray *)missing
{
    PKClient *c = [session client];
    NSMutableArray *found = [NSMutableArray array], *ids = [NSMutableArray array];
    NSEnumerator *e = [songs objectEnumerator];
    NSDictionary *song, *mc;
    int total = 0;
    while ((song = [e nextObject])) {
        NSString *t = [song objectForKey:@"title"], *a = [song objectForKey:@"artist"];
        PKItem *hit = nil;
        if (![t isKindOfClass:[NSString class]] || ![a isKindOfClass:[NSString class]])
            continue;
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&title=%@&artist.title=%@",
                                     sec, urlEscape(t), urlEscape(a)] query:nil start:0 size:5 total:&total];
        hit = [[PKItem itemsFromContainer:mc] count] ? [[PKItem itemsFromContainer:mc] objectAtIndex:0] : nil;
        if (!hit) {
            NSEnumerator *te;
            PKItem *x;
            mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&title=%@", sec, urlEscape(t)]
                      query:nil start:0 size:20 total:&total];
            te = [[PKItem itemsFromContainer:mc] objectEnumerator];
            while (!hit && (x = [te nextObject]))
                if ([x grandparentTitle] && ([[x grandparentTitle] rangeOfString:a options:NSCaseInsensitiveSearch].location != NSNotFound ||
                                             [a rangeOfString:[x grandparentTitle] options:NSCaseInsensitiveSearch].location != NSNotFound))
                    hit = x;
        }
        if (hit && ![ids containsObject:[hit ratingKey]]) {
            [found addObject:hit];
            [ids addObject:[hit ratingKey]];
        } else if (!hit)
            [missing addObject:[NSDictionary dictionaryWithObjectsAndKeys:t, @"title", a, @"sub", nil]];
    }
    return found;
}

/* ---- Guest DJs ----
 * While music plays, a DJ slips its picks in after the playing track every few songs
 * (Play Next into the play queue), as Plexamp's guest DJs did. The algorithmic ones use
 * the server's sonic analysis and play history; DJ Sage asks the language model and says
 * a line about its picks on Now Playing. */

typedef struct { NSString *ident, *name, *about; int every, picks; } SNDJ;
static SNDJ djs[] = {
    { @"stretch", @"DJ Stretch", @"Sonically similar songs that wander a little further each time", 3, 2 },
    { @"gemini", @"DJ Gemini", @"Follows a song with its closest sonic twin", 2, 1 },
    { @"groupie", @"DJ Groupie", @"Another favourite by the artist you're hearing", 3, 1 },
    { @"freeze", @"DJ Freeze", @"An artist like this one that you haven't played in months", 4, 1 },
    { @"contempo", @"DJ Contempo", @"Something that sounds like this, from the same few years", 3, 2 },
    { @"sage", @"DJ Sage", @"An AI DJ: picks what comes next from what you've heard, and tells you why (uses your API key)", 3, 2 } };
#define NDJS ((int)(sizeof djs / sizeof djs[0]))

static SNDJ *djFor(NSString *ident)
{
    int i;
    for (i = 0; ident && i < NDJS; i++)
        if ([djs[i].ident isEqual:ident])
            return &djs[i];
    return NULL;
}

- (void)showDJMenu:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *mi;
    int i;
    [[m addItemWithTitle:@"Guest DJ" action:nil keyEquivalent:@""] setEnabled:NO];
    mi = [m addItemWithTitle:@"No DJ" action:@selector(setDJFrom:) keyEquivalent:@""];
    [mi setTarget:self];
    [mi setState:djName ? NSOffState : NSOnState];
    [m addItem:[NSMenuItem separatorItem]];
    for (i = 0; i < NDJS; i++) {
        mi = [m addItemWithTitle:djs[i].name action:@selector(setDJFrom:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:djs[i].ident];
        [mi setToolTip:djs[i].about];
        [mi setState:[djs[i].ident isEqual:djName] ? NSOnState : NSOffState];
    }
    [self popMenu:m];
}

- (void)setDJFrom:(id)sender
{
    SNDJ *dj = djFor([sender representedObject]);
    [djName release];
    djName = [dj ? dj->ident : nil copy];
    [[NSUserDefaults standardUserDefaults] setObject:djName forKey:@"GuestDJ"];
    djCount = dj ? dj->every - 1 : 0;                  /* the first picks come after this song */
    djRound = 0;
    [nowView setDJ:dj ? dj->name : nil line:nil];
    if (dj && [dj->ident isEqual:@"sage"] && ![self apiKey:[self sageKeyAccount] source:NULL])
        [browser setStatus:@"DJ Sage needs an API key: Settings > Sonic Sage & AI DJ"];
}

/* a track changed: the DJ's turn? */
- (void)djTrackChanged:(PKTrack *)t
{
    SNDJ *dj = djFor(djName);
    NSMutableArray *recent = [NSMutableArray array], *queued = [NSMutableArray array];
    NSArray *its = [player items];
    int cur = [player currentItemIndex], i;
    if (!dj || !t || offline || [player isLocal] || [[t ratingKey] isEqual:djLastKey])
        return;                                         /* (DJs need the server) */
    [djLastKey release];
    djLastKey = [[t ratingKey] copy];
    if (++djCount < dj->every || djBusy)
        return;
    djBusy = YES;
    for (i = MAX(0, cur - 5); i <= cur && i < (int)[its count]; i++) {
        PKTrack *x = [its objectAtIndex:i];
        [recent addObject:[NSString stringWithFormat:@"%@ - %@", [x title] ? [x title] : @"", [x grandparentTitle] ? [x grandparentTitle] : @""]];
    }
    for (i = 0; i < (int)[its count]; i++)
        if ([[its objectAtIndex:i] ratingKey])
            [queued addObject:[[its objectAtIndex:i] ratingKey]];
    [NSThread detachNewThreadSelector:@selector(djThread:) toTarget:self
                           withObject:[NSArray arrayWithObjects:djName, t, recent, queued, [[self section] key],
                                       [NSNumber numberWithInt:djRound++], nil]];
}

static NSArray *pickSome(NSArray *from, int n, NSArray *skip, NSString *artistToo)
{
    NSMutableArray *ok = [NSMutableArray array], *out = [NSMutableArray array];
    NSEnumerator *e = [from objectEnumerator];
    PKItem *it;
    while ((it = [e nextObject]))
        if ([it itemType] == PKTypeTrack && [it ratingKey] && ![skip containsObject:[it ratingKey]])
            [ok addObject:it];
    while ((int)[out count] < n && [ok count]) {
        int i = (int)(random() % [ok count]), k;
        PKItem *pick = [ok objectAtIndex:i];
        [ok removeObjectAtIndex:i];
        for (k = 0; k < (int)[out count]; k++)          /* not two by one artist */
            if ([[[out objectAtIndex:k] grandparentTitle] isEqual:[pick grandparentTitle]])
                break;
        if (k == (int)[out count])
            [out addObject:pick];
    }
    return out;
}

- (void)djThread:(NSArray *)a          /* dj, track, recent, queued rating keys, section, round */
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *ident = [a objectAtIndex:0], *sec = [a objectAtIndex:4], *line = nil;
    PKTrack *t = [a objectAtIndex:1];
    NSArray *skip = [a objectAtIndex:3], *picks = nil;
    PKClient *c = [session client];
    SNDJ *dj = djFor(ident);
    NSString *rk = [t ratingKey], *artist = [t string:@"grandparentRatingKey"];
    int round = [[a objectAtIndex:5] intValue], total = 0;
    NSDictionary *mc;
    if ([ident isEqual:@"stretch"]) {                   /* a little further from here each time */
        double d = 0.2 + 0.05 * MIN(round, 6);
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/nearest?limit=30&maxDistance=%.2f&excludeGrandparentID=%@",
                                     rk, d, artist ? artist : @""] query:nil];
        picks = pickSome([PKItem itemsFromContainer:mc], dj->picks, skip, nil);
    } else if ([ident isEqual:@"gemini"]) {
        NSArray *near;
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/nearest?limit=8&maxDistance=0.2", rk] query:nil];
        near = pickSome([PKItem itemsFromContainer:mc], 8, skip, nil);
        picks = [near count] ? [NSArray arrayWithObject:[near objectAtIndex:0]] : nil;
    } else if ([ident isEqual:@"groupie"] && artist) {
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&artist.id=%@&sort=ratingCount:desc",
                                     sec, artist] query:nil start:0 size:15 total:&total];
        picks = pickSome([PKItem itemsFromContainer:mc], dj->picks, skip, nil);
    } else if ([ident isEqual:@"freeze"] && artist) {   /* a similar artist, not played in six months */
        NSEnumerator *e;
        PKItem *ar;
        double cutoff = [[NSDate date] timeIntervalSince1970] - 180 * 86400.0;
        NSMutableArray *cold = [NSMutableArray array];
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/similar?limit=30", artist] query:nil];
        e = [[PKItem itemsFromContainer:mc] objectEnumerator];
        while ((ar = [e nextObject]))
            if ([ar itemType] == PKTypeArtist && [ar integer:@"lastViewedAt"] < cutoff)
                [cold addObject:ar];
        if ([cold count]) {
            ar = [cold objectAtIndex:random() % [cold count]];
            mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&artist.id=%@&sort=ratingCount:desc",
                                         sec, [ar ratingKey]] query:nil start:0 size:10 total:&total];
            picks = pickSome([PKItem itemsFromContainer:mc], dj->picks, skip, nil);
        }
    } else if ([ident isEqual:@"contempo"]) {           /* near in sound, near in years */
        long long year = [t integer:@"parentYear"];
        NSMutableArray *same = [NSMutableArray array];
        NSEnumerator *e;
        PKItem *x;
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/nearest?limit=60&maxDistance=0.45", rk] query:nil];
        e = [[PKItem itemsFromContainer:mc] objectEnumerator];
        while ((x = [e nextObject]))
            if (!year || ([x integer:@"parentYear"] && llabs([x integer:@"parentYear"] - year) <= 3))
                [same addObject:x];
        picks = pickSome(same, dj->picks, skip, nil);
    } else if ([ident isEqual:@"sage"]) {
        NSString *key = [self apiKey:[self sageKeyAccount] source:NULL], *err = nil;
        NSMutableArray *artists = [NSMutableArray array];
        NSEnumerator *e;
        PKItem *x;
        NSDictionary *answer = nil;
        if (key) {
            mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=8&sort=viewCount:desc", sec]
                      query:nil start:0 size:400 total:&total];
            e = [[PKItem itemsFromContainer:mc] objectEnumerator];
            while ((x = [e nextObject]))
                if ([x title])
                    [artists addObject:[x title]];
            answer = [SNSage djAfter:[a objectAtIndex:2] artists:artists model:[self sageModel] key:key error:&err];
        } else
            err = @"DJ Sage needs an API key";
        if (answer) {
            NSMutableArray *found = [self matchSongs:[answer objectForKey:@"songs"] section:sec missing:nil];
            [self noteSageCost:answer model:[self sageModel]];
            picks = pickSome(found, dj->picks, skip, nil);
            line = [answer objectForKey:@"line"];
        } else
            line = err;
    }
    if (!picks && ![ident isEqual:@"sage"]) {           /* nothing fitting: a sonic neighbour instead */
        mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/nearest?limit=20&maxDistance=0.3", rk] query:nil];
        picks = pickSome([PKItem itemsFromContainer:mc], dj->picks, skip, nil);
    }
    [self performSelectorOnMainThread:@selector(djPicked:)
                           withObject:[NSArray arrayWithObjects:ident, picks ? picks : [NSArray array], line ? line : @"", nil]
                        waitUntilDone:NO];
    [pool release];
}

- (void)djPicked:(NSArray *)a
{
    NSArray *picks = [a objectAtIndex:1];
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    NSEnumerator *e = [picks objectEnumerator];
    PKItem *it;
    SNDJ *dj = djFor([a objectAtIndex:0]);
    djBusy = NO;
    if (!dj || ![[a objectAtIndex:0] isEqual:djName])
        return;                                         /* switched off or to another meanwhile */
    while ((it = [e nextObject])) {
        [ids addObject:[it ratingKey]];
        [names addObject:[NSString stringWithFormat:@"%@ by %@", [it title], [it grandparentTitle] ? [it grandparentTitle] : @"?"]];
    }
    if ([ids count]) {
        djCount = 0;
        [player playNextURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@",
                                                                [ids componentsJoinedByString:@","]]]];
    }
    [nowView setDJ:dj->name line:[[a objectAtIndex:2] length] ? [a objectAtIndex:2] :
                                 ([names count] ? [@"next, " stringByAppendingString:[names componentsJoinedByString:@", then "]] : nil)];
    if (testStart > 0)
        NSLog(@"TEST dj %@ picked %d: %@ | %@", dj->name, (int)[ids count], [names componentsJoinedByString:@"; "], [a objectAtIndex:2]);
}

- (void)browserZoomed:(SNPage *)p
{
    [self saveListSettings:p];
}

- (void)zoomIn:(id)sender { [browser setZoom:([browser page]->zoom > 0 ? [browser page]->zoom : 120) + 30]; }
- (void)zoomOut:(id)sender { [browser setZoom:([browser page]->zoom > 0 ? [browser page]->zoom : 120) - 30]; }

- (void)buildAll:(NSMutableArray *)secs section:(NSString *)sec albums:(BOOL)albums
{
    NSMutableArray *all = [NSMutableArray array];
    int start = 0, total = 0;
    for (;;) {
        NSArray *pg = [[session client] itemsInSection:sec type:albums ? PKTypeAlbum : PKTypeArtist
                                                 start:start count:500 total:&total];
        [all addObjectsFromArray:pg];
        start += (int)[pg count];
        if (![pg count] || total < 0 || start >= total)
            break;
    }
    [secs addObject:grid(all, !albums, 0)];
}

- (NSString *)playlistSection
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"AllPlaylists"] ? nil : [[self section] key];
}

- (void)buildPlaylists:(NSMutableArray *)secs
{
    NSArray *pl = [[session client] audioPlaylistsInSection:[self playlistSection]];
    if ([pl count])
        [secs addObject:[SNSection kind:SNSecList title:nil items:pl]];
}

- (void)buildArtist:(NSString *)key into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra
{
    PKClient *c = [session client];
    NSDictionary *q = [NSDictionary dictionaryWithObjectsAndKeys:@"1", @"includeRelated", @"25", @"includeRelatedCount",
                       @"1", @"includePopularLeaves", @"1", @"includeStations", @"1", @"includeExternalMetadata", nil];
    NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@", key] query:q];
    NSDictionary *md = [[mc objectForKey:@"Metadata"] count] ? [[mc objectForKey:@"Metadata"] objectAtIndex:0] : nil;
    PKItem *artist = md ? [PKItem itemWithDictionary:md] : nil;
    NSArray *albums = [c children:key], *pop, *styles;
    NSEnumerator *e;
    NSDictionary *hub;
    SNSection *s;
    int lo = 9999, hi = 0;
    PKItem *al;
    if (!artist)
        return;
    [extra setObject:artist forKey:@"item"];
    s = [SNSection kind:SNSecHero title:nil items:nil];
    s->payload = [artist retain];
    s->round = YES;
    s->detail = [[[[[md objectForKey:@"Stations"] objectForKey:@"Metadata"] lastObject] objectForKey:@"key"] copy];
    [secs addObject:s];
    e = [albums objectEnumerator];
    while ((al = [e nextObject]))
        if ([al year]) {
            lo = MIN(lo, [al year]);
            hi = MAX(hi, [al year]);
        }
    if ([albums count]) {
        [secs addObject:header(@"Albums", hi ? (lo == hi ? [NSString stringWithFormat:@"%d", lo]
                                                        : [NSString stringWithFormat:@"%d \u2013 %d", lo, hi]) : nil)];
        s = grid(albums, NO, 0);
        s->subYear = YES;
        [secs addObject:s];
    }
    pop = [PKItem itemsFromContainer:[md objectForKey:@"PopularLeaves"]];
    if ([pop count]) {
        [secs addObject:header(@"Popular Tracks", nil)];
        s = [SNSection kind:SNSecTracks title:nil items:pop];
        s->playKey = [[[md objectForKey:@"PopularLeaves"] objectForKey:@"key"] copy];
        s->albumArtist = [[artist title] copy];
        [secs addObject:s];
    }
    e = [[[md objectForKey:@"Related"] objectForKey:@"Hub"] objectEnumerator];
    while ((hub = [e nextObject])) {
        NSArray *items = [PKItem itemsFromContainer:hub];
        if (![items count])
            continue;
        [secs addObject:header([hub objectForKey:@"title"], nil)];
        s = grid(items, [[hub objectForKey:@"type"] isEqual:@"artist"], 1);
        s->subYear = [[hub objectForKey:@"type"] isEqual:@"album"];
        [secs addObject:s];
    }
    if ([[artist string:@"summary"] length]) {
        [secs addObject:header(@"Artist Bio", nil)];
        s = [SNSection kind:SNSecText title:nil items:nil];
        s->payload = [[artist string:@"summary"] copy];
        [secs addObject:s];
    }
    styles = tagsOf(artist, @"Style");
    if ([styles count]) {
        [secs addObject:header(@"Artist Styles", nil)];
        [secs addObject:[SNSection kind:SNSecFooter title:[styles componentsJoinedByString:@"  \u00B7  "] items:nil]];
    }
}

- (void)buildAlbum:(NSString *)key into:(NSMutableArray *)secs extra:(NSMutableDictionary *)extra
{
    PKClient *c = [session client];
    NSDictionary *q = [NSDictionary dictionaryWithObjectsAndKeys:@"1", @"includeRelated", @"1", @"includeStations",
                       @"1", @"includeExternalMetadata", nil];
    NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@", key] query:q];
    NSDictionary *md = [[mc objectForKey:@"Metadata"] count] ? [[mc objectForKey:@"Metadata"] objectAtIndex:0] : nil;
    PKItem *album = md ? [PKItem itemWithDictionary:md] : nil;
    NSArray *tracks = [c children:key], *styles, *more;
    NSMutableArray *disc = [NSMutableArray array];
    NSMutableSet *popular = [NSMutableSet set];
    NSEnumerator *e;
    NSDictionary *hub;
    PKTrack *t;
    SNSection *s;
    int curDisc = -1, discs = 0;
    if (!album)
        return;
    [extra setObject:album forKey:@"item"];
    s = [SNSection kind:SNSecHero title:nil items:nil];
    s->payload = [album retain];
    s->detail = [[[[[md objectForKey:@"Stations"] objectForKey:@"Metadata"] lastObject] objectForKey:@"key"] copy];
    [secs addObject:s];
    [secs addObject:header(nil, minutes(tracks))];

    /* the popular ones: the top quarter by plays across Plex (ratingCount), if known */
    {
        NSMutableArray *counts = [NSMutableArray array];
        e = [tracks objectEnumerator];
        while ((t = [e nextObject]))
            if ([t integer:@"ratingCount"] > 0)
                [counts addObject:[NSNumber numberWithLongLong:[t integer:@"ratingCount"]]];
        if ([counts count] >= 4) {
            long long cut;
            [counts sortUsingSelector:@selector(compare:)];
            cut = [[counts objectAtIndex:[counts count] - MAX(1, (int)[counts count] / 4)] longLongValue];
            e = [tracks objectEnumerator];
            while ((t = [e nextObject]))
                if ([t integer:@"ratingCount"] >= cut)
                    [popular addObject:[t ratingKey]];
        }
    }
    /* by disc, when there's more than one */
    e = [tracks objectEnumerator];
    while ((t = [e nextObject]))
        if ([t parentIndex] != curDisc) {
            curDisc = [t parentIndex];
            discs++;
        }
    curDisc = -1;
    e = [tracks objectEnumerator];
    while (1) {
        t = [e nextObject];
        if ((!t || [t parentIndex] != curDisc) && [disc count]) {
            if (discs > 1)
                [secs addObject:header([NSString stringWithFormat:@"Disc %d", curDisc], nil)];
            s = [SNSection kind:SNSecTracks title:nil items:[[disc copy] autorelease]];
            s->numbered = YES;
            s->playKey = [[NSString stringWithFormat:@"/library/metadata/%@/children", key] copy];
            s->albumArtist = [[album parentTitle] copy];
            if (![[NSUserDefaults standardUserDefaults] objectForKey:@"ShowPopularTracks"] ||
                [[NSUserDefaults standardUserDefaults] boolForKey:@"ShowPopularTracks"])
                s->popular = [popular copy];
            [secs addObject:s];
            [disc removeAllObjects];
        }
        if (!t)
            break;
        curDisc = [t parentIndex];
        [disc addObject:t];
    }
    /* label, date, format */
    {
        NSMutableArray *bits = [NSMutableArray array];
        NSString *date = [album string:@"originallyAvailableAt"], *badge = nil;
        PKTrack *first = [tracks count] ? [tracks objectAtIndex:0] : nil;
        if ([album string:@"studio"])
            [bits addObject:[album string:@"studio"]];
        if ([date length] == 10) {
            NSCalendarDate *d = [NSCalendarDate dateWithString:date calendarFormat:@"%Y-%m-%d"];
            [bits addObject:d ? [d descriptionWithCalendarFormat:@"%b %e, %Y"] : date];
        }
        if (first && [first codec])
            badge = [first sampleRate] ? [NSString stringWithFormat:@"%@ %g%@", [[first codec] uppercaseString], [first sampleRate] / 1000.0,
                                          [first bitDepth] ? [NSString stringWithFormat:@" / %d", [first bitDepth]] : @""]
                                       : [[first codec] uppercaseString];
        s = [SNSection kind:SNSecFooter title:[bits componentsJoinedByString:@" \u2013 "] items:nil];
        if (![[NSUserDefaults standardUserDefaults] objectForKey:@"CodecBadges"] ||
            [[NSUserDefaults standardUserDefaults] boolForKey:@"CodecBadges"])
            s->detail = [badge copy];
        [secs addObject:s];
    }
    if ([[album string:@"summary"] length]) {
        double r = [album number:@"rating"];
        [secs addObject:header(@"Album Review", r > 0 ? [NSString stringWithFormat:@"\u2606 %d%%", (int)(r * 10 + 0.5)] : nil)];
        s = [SNSection kind:SNSecText title:nil items:nil];
        s->payload = [[album string:@"summary"] copy];
        [secs addObject:s];
    }
    e = [[[md objectForKey:@"Related"] objectForKey:@"Hub"] objectEnumerator];
    while ((hub = [e nextObject])) {
        NSArray *items = [PKItem itemsFromContainer:hub];
        if (![items count])
            continue;
        [secs addObject:header([hub objectForKey:@"title"], nil)];
        [secs addObject:grid(items, [[hub objectForKey:@"type"] isEqual:@"artist"], 1)];
    }
    if ([album string:@"parentRatingKey"]) {
        NSMutableArray *others = [NSMutableArray array];
        PKItem *o;
        e = [[c children:[album string:@"parentRatingKey"]] objectEnumerator];
        while ((o = [e nextObject]))
            if (![[o ratingKey] isEqual:key])
                [others addObject:o];
        more = others;
        if ([more count]) {
            [secs addObject:header([NSString stringWithFormat:@"More by %@", [album parentTitle]], nil)];
            s = grid(more, NO, 1);
            s->subYear = YES;
            [secs addObject:s];
        }
    }
    styles = tagsOf(album, @"Style");
    if ([styles count]) {
        [secs addObject:header(@"Album Styles", nil)];
        [secs addObject:[SNSection kind:SNSecFooter title:[styles componentsJoinedByString:@"  \u00B7  "] items:nil]];
    }
}

- (void)buildPlaylist:(NSString *)key page:(SNPage *)p into:(NSMutableArray *)secs
{
    NSArray *items = [[session client] playlistItems:key];
    SNSection *s;
    if (p->item) {
        s = [SNSection kind:SNSecHero title:nil items:nil];
        s->payload = [p->item retain];
        [secs addObject:s];
    }
    [secs addObject:header(nil, minutes(items))];
    s = [SNSection kind:SNSecTracks title:nil items:items];
    s->playKey = [[NSString stringWithFormat:@"/playlists/%@/items", key] copy];
    [secs addObject:s];
}

- (void)buildSearch:(NSString *)text section:(NSString *)sec into:(NSMutableArray *)secs
{
    NSArray *r = [[session client] search:text section:[[NSUserDefaults standardUserDefaults] boolForKey:@"SearchAllLibraries"] ? nil : sec];
    NSMutableArray *ar = [NSMutableArray array], *al = [NSMutableArray array], *tr = [NSMutableArray array],
                   *pl = [NSMutableArray array];
    NSEnumerator *e = [r objectEnumerator];
    PKItem *it;
    SNSection *s;
    while ((it = [e nextObject])) {
        if ([it itemType] == PKTypeArtist) [ar addObject:it];
        else if ([it itemType] == PKTypeAlbum) [al addObject:it];
        else if ([it itemType] == PKTypeTrack) [tr addObject:it];
        else if ([[it typeName] isEqual:@"playlist"]) [pl addObject:it];
    }
    if ([ar count]) {
        [secs addObject:header(@"Artists", nil)];
        [secs addObject:grid(ar, YES, 1)];
    }
    if ([al count]) {
        [secs addObject:header(@"Albums", nil)];
        [secs addObject:grid(al, NO, 2)];
    }
    if ([tr count]) {
        [secs addObject:header(@"Tracks", nil)];
        s = [SNSection kind:SNSecTracks title:nil items:tr];
        [secs addObject:s];
    }
    if ([pl count]) {
        [secs addObject:header(@"Playlists", nil)];
        [secs addObject:[SNSection kind:SNSecList title:nil items:pl]];
    }
    if (![secs count])
        [secs addObject:[SNSection kind:SNSecNote title:[NSString stringWithFormat:@"Nothing found for \u201C%@\u201D", text] items:nil]];
}

/* ---- what clicks do ---- */

- (NSString *)uriFor:(PKItem *)it
{
    PKClient *c = [session client];
    if ([it itemType] == PKTypeTrack)
        return [c libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@", [it ratingKey]]];
    if ([it itemType] == PKTypeArtist)        /* all of an artist's tracks (Plexamp's form) */
        return [NSString stringWithFormat:@"server://%@/com.plexapp.plugins.library/library/sections/%@/all?artist.id=%@&type=10",
                [c machineIdentifier], [[self section] key], [it ratingKey]];
    if ([[it typeName] isEqual:@"playlist"])
        return [c libraryURIForKey:[it key] ? [it key] : [NSString stringWithFormat:@"/playlists/%@/items", [it ratingKey]]];
    if ([[it typeName] isEqual:@"collection"] && [it key])
        return [c libraryURIForKey:[it key]];
    return [c libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", [it ratingKey]]];
}

- (BOOL)playsDirectly:(PKItem *)it        /* stations and mixes: played, not opened */
{
    NSString *k = [it key];
    return [[it typeName] isEqual:@"playlist"] && ([k rangeOfString:@"station"].location != NSNotFound ||
                                                   [k hasPrefix:@"/library/sections/"] || [it string:@"radio"]);
}

/* ---- Recently Played: what was started (albums, artists, playlists, mixes, stations),
 * newest first, per library: the server's own list has only artists ---- */

- (void)rememberPlayed:(id)item
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud boolForKey:@"ShowFullPlayer"] && !nowShown)        /* Settings > Player > Show Full Player */
        [self performSelector:@selector(toggleNowPlaying:) withObject:nil afterDelay:0.3];
    NSString *sec = [[self section] key], *type, *key, *thumb;
    NSMutableDictionary *all, *d;
    NSMutableArray *list;
    int i;
    if (!sec || offline || !item)
        return;
    if ([item isKindOfClass:[PKItem class]]) {
        PKItem *it = item;
        if ([it itemType] == PKTypeTrack) {             /* a song: its album */
            if (![it string:@"parentRatingKey"])
                return;
            d = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"album", @"type", [it string:@"parentRatingKey"], @"ratingKey",
                 [NSString stringWithFormat:@"/library/metadata/%@/children", [it string:@"parentRatingKey"]], @"key",
                 [it parentTitle] ? [it parentTitle] : @"", @"title", nil];
            if ([it grandparentTitle])
                [d setObject:[it grandparentTitle] forKey:@"parentTitle"];
            if ([it parentThumb])
                [d setObject:[it parentThumb] forKey:@"thumb"];
        } else {
            NSArray *keep = [NSArray arrayWithObjects:@"type", @"ratingKey", @"key", @"title", @"parentTitle", @"year",
                             @"playlistType", @"radio", @"smart", @"leafCount", nil];
            NSEnumerator *e = [keep objectEnumerator];
            NSString *k;
            d = [NSMutableDictionary dictionary];
            while ((k = [e nextObject]))
                if ([[[it dictionary] objectForKey:k] isKindOfClass:[NSString class]] ||
                    [[[it dictionary] objectForKey:k] isKindOfClass:[NSNumber class]])
                    [d setObject:[[it dictionary] objectForKey:k] forKey:k];
            if ((thumb = SNItemThumb(it)))
                [d setObject:thumb forKey:@"thumb"];
        }
    } else if ([item isKindOfClass:[NSDictionary class]])
        d = [NSMutableDictionary dictionaryWithDictionary:item];
    else
        return;
    if (![[d objectForKey:@"thumb"] length])
        [d removeObjectForKey:@"thumb"];
    type = [d objectForKey:@"type"];
    key = [d objectForKey:@"key"];
    if (![type isKindOfClass:[NSString class]] || ![key isKindOfClass:[NSString class]] || [type isEqual:@"track"])
        return;
    all = [NSMutableDictionary dictionaryWithDictionary:[ud dictionaryForKey:@"RecentPlays"]];
    list = [NSMutableArray arrayWithArray:[all objectForKey:sec]];
    for (i = (int)[list count] - 1; i >= 0; i--)
        if ([[[list objectAtIndex:i] objectForKey:@"key"] isEqual:key])
            [list removeObjectAtIndex:i];
    [d setObject:[NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]] forKey:@"at"];
    [list insertObject:d atIndex:0];
    while ([list count] > 30)
        [list removeLastObject];
    [all setObject:list forKey:sec];
    [ud setObject:all forKey:@"RecentPlays"];
}

/* Home's Recently Played: what this Mac played, then the server's artists (worker thread) */
static int newestFirst(id a, id b, void *ctx)
{
    double x = [[a objectForKey:@"at"] doubleValue], y = [[b objectForKey:@"at"] doubleValue];
    return x > y ? NSOrderedAscending : (x < y ? NSOrderedDescending : NSOrderedSame);
}

/* Sync Recent Plays: the albums the server saw you play on any player (its play history,
 * your account only), as RecentPlays entries with their time (worker thread) */
- (NSArray *)serverRecentAlbums:(NSString *)sec
{
    NSDictionary *mc = [[session client] request:@"GET" path:@"/status/sessions/history/all"
                                           query:[NSDictionary dictionaryWithObjectsAndKeys:@"viewedAt:desc", @"sort", sec, @"librarySectionID",
                                                  @"1", @"accountID", @"0", @"X-Plex-Container-Start", @"300", @"X-Plex-Container-Size", nil]];
    NSArray *plays = [mc objectForKey:@"Metadata"];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    int i = 0, n = (int)[plays count];
    /* an album counts only when it was played as an album: three or more of its songs in a
     * row (a mix's or a radio's songs come one album at a time, so they don't) */
    while (i < n && [out count] < 30) {
        NSDictionary *m = [plays objectAtIndex:i];
        NSString *pk = [m objectForKey:@"parentKey"];
        int run = 1;
        while (i + run < n && [pk isKindOfClass:[NSString class]] &&
               [[[plays objectAtIndex:i + run] objectForKey:@"parentKey"] isEqual:pk])
            run++;
        if ([pk isKindOfClass:[NSString class]] && run >= 3 && ![seen containsObject:pk]) {
            NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"album", @"type", [pk lastPathComponent], @"ratingKey",
                                      [pk stringByAppendingString:@"/children"], @"key", nil];
            [seen addObject:pk];
            if ([[m objectForKey:@"parentTitle"] isKindOfClass:[NSString class]])
                [d setObject:[m objectForKey:@"parentTitle"] forKey:@"title"];
            if ([[m objectForKey:@"grandparentTitle"] isKindOfClass:[NSString class]])
                [d setObject:[m objectForKey:@"grandparentTitle"] forKey:@"parentTitle"];
            if ([[m objectForKey:@"parentThumb"] isKindOfClass:[NSString class]])
                [d setObject:[m objectForKey:@"parentThumb"] forKey:@"thumb"];
            if ([m objectForKey:@"viewedAt"])
                [d setObject:[NSNumber numberWithDouble:[[m objectForKey:@"viewedAt"] doubleValue]] forKey:@"at"];
            [out addObject:d];
        }
        i += run;
    }
    return out;
}

- (NSArray *)recentlyPlayedWith:(NSArray *)server section:(NSString *)sec
{
    NSArray *mine = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"RecentPlays"] objectForKey:sec];
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"SyncRecentPlays"] && !offline) {   /* and other players' */
        NSMutableArray *both = [NSMutableArray array], *keep = [NSMutableArray array];
        NSMutableSet *keys = [NSMutableSet set];
        NSEnumerator *me = [mine objectEnumerator];
        NSDictionary *x;
        double now = [[NSDate date] timeIntervalSince1970];
        int i = 0;
        while ((x = [me nextObject])) {                 /* entries from before times were kept: recent, in their order */
            NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:x];
            if (![d objectForKey:@"at"])
                [d setObject:[NSNumber numberWithDouble:now - 600 * (i + 1)] forKey:@"at"];
            [both addObject:d];
            i++;
        }
        {   /* the server's history: albums only, so at most half the shelf; what this Mac started
             * (mixes, stations, playlists) keeps its place among them */
            NSArray *srv = [self serverRecentAlbums:sec];
            [both addObjectsFromArray:[srv count] > 12 ? [srv subarrayWithRange:NSMakeRange(0, 12)] : srv];
        }
        [both sortUsingFunction:newestFirst context:NULL];
        me = [both objectEnumerator];
        while ((x = [me nextObject]))
            if (![keys containsObject:[x objectForKey:@"key"] ? [x objectForKey:@"key"] : @""]) {
                [keys addObject:[x objectForKey:@"key"] ? [x objectForKey:@"key"] : @""];
                [keep addObject:x];
            }
        mine = keep;
    }
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSEnumerator *e = [mine objectEnumerator];
    NSDictionary *d;
    PKItem *it;
    while ((d = [e nextObject]) && [out count] < 24) {
        it = [PKItem itemWithDictionary:d];
        [out addObject:it];
        if ([it ratingKey])
            [seen addObject:[it ratingKey]];
        if ([d objectForKey:@"key"])
            [seen addObject:[d objectForKey:@"key"]];
    }
    if (![out count]) {                                 /* nothing of ours yet (a new install): the server's */
        e = [server objectEnumerator];
        while ((it = [e nextObject]) && [out count] < 24)
            [out addObject:it];
    }
    return out;
}

- (void)play:(PKItem *)it shuffle:(BOOL)shuffle
{
    if (!it)
        return;
    if ([[it typeName] isEqual:@"playlist"] && [[it key] hasPrefix:@"/library/sections/"] && ![it string:@"radio"])
        shuffle = YES;                                  /* a mix is always shuffled */
    [self rememberPlayed:it];
    if ([it itemType] == PKTypeTrack && [it string:@"parentRatingKey"]) {
        /* a track: play its album from there, like Plexamp */
        NSString *uri = [[session client] libraryURIForKey:
                         [NSString stringWithFormat:@"/library/metadata/%@/children", [it string:@"parentRatingKey"]]];
        [player playURI:uri shuffle:shuffle startAt:(PKTrack *)it];
    } else {
        [player playURI:[self uriFor:it] shuffle:shuffle startAt:nil];
    }
}

- (void)browserOpen:(id)item section:(SNSection *)s
{
    SNPage *p;
    if ([item isKindOfClass:[NSDictionary class]]) {
        NSString *a = [item objectForKey:@"action"];
        if ([self settingsAction:a item:item])
            return;
        if ([a isEqual:@"artists"] || [a isEqual:@"albums"] || [a isEqual:@"playlists"] || [a isEqual:@"collections"] ||
            [a hasPrefix:@"list:"] || [a hasPrefix:@"tags:"] || [a hasPrefix:@"folder:"])
            [self push:[SNPage page:a title:[item objectForKey:@"title"] tab:tab]];
        else if ([a isEqual:@"leveling"])
            [self toggleLevelingMenu:nil];
        else if ([a isEqual:@"crossfade"])
            [self crossfadeMenu];
        else if ([a isEqual:@"sweetfades"]) {
            BOOL on = ![[NSUserDefaults standardUserDefaults] boolForKey:@"SweetFades"];
            [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"SweetFades"];
            [player setSweetFades:on];
            [self load:[browser page]];
        }
        else if ([a hasPrefix:@"f-"])
            [self filterAction:a item:item];
        else if ([self aiAction:a] || [self explorationAction:a item:item])
            ;
        else if ([a isEqual:@"dl-offline"]) {
            [[NSUserDefaults standardUserDefaults] setBool:!offline forKey:@"OfflineMode"];
            [self setOffline:!offline];
        } else if ([a isEqual:@"dl-shuffle"])
            [self shuffleAllDownloads];
        else if ([a hasPrefix:@"dl:"]) {
            if ([downloads itemForKey:[a substringFromIndex:3]])
                [self downloadMenu:[downloads itemForKey:[a substringFromIndex:3]]];
        }
        else if ([a hasPrefix:@"mixbuilder:"])
            [self openMixBuilder:[[a substringFromIndex:11] intValue]];
        else if ([a isEqual:@"mix-play"])
            [self playMix];
        else if ([a isEqual:@"signout"])
            [self signOut:nil];
        return;
    }
    if ([self mixClick:item])
        return;
    if ([browser page]->picked && [item ratingKey] &&
        ([item itemType] == PKTypeArtist || [item itemType] == PKTypeAlbum)) {   /* the mix builder: pick */
        SNPage *p = [browser page];
        NSString *base = [p->title rangeOfString:@":"].location != NSNotFound ?
                         [p->title substringToIndex:[p->title rangeOfString:@":"].location] : p->title;
        if ([p->picked containsObject:[item ratingKey]])
            [p->picked removeObject:[item ratingKey]];
        else
            [p->picked addObject:[item ratingKey]];
        [p->title release];
        p->title = [([p->picked count] ? [NSString stringWithFormat:@"%@: %d picked", base, (int)[p->picked count]] : base) copy];
        [browser pageChanged:p];
        return;
    }
    if ([self playsDirectly:item]) {
        /* a mix (a library query) plays shuffled, as it's meant to; a station picks its own order */
        BOOL mix = [[item key] hasPrefix:@"/library/sections/"] && ![item string:@"radio"];
        [self rememberPlayed:item];
        [player playURI:[[session client] libraryURIForKey:[item key]] shuffle:mix startAt:nil];
        return;
    }
    if ([item itemType] == PKTypeTrack) {
        [self browserPlayTrack:item section:s];
        return;
    }
    if ((p = [self pageFor:item]))
        [self push:p];
}

- (void)browserMore:(SNSection *)h
{
    if (h->moreKey)
        [self push:[SNPage page:[@"hub:" stringByAppendingString:h->moreKey] title:h->title tab:tab]];
}

- (void)browserPlayTrack:(PKTrack *)t section:(SNSection *)s
{
    if (s->playKey) {
        PKItem *from = [browser page]->item;           /* the album or playlist it's in */
        [self rememberPlayed:from && [from itemType] != PKTypeArtist ? (id)from : (id)t];
        [player playURI:[[session client] libraryURIForKey:s->playKey] shuffle:NO startAt:t];
    }
    else
        [self play:t shuffle:NO];
}

- (void)browserHero:(NSString *)action page:(SNPage *)p event:(NSEvent *)e
{
    SNSection *hero = [p->sections count] ? [p->sections objectAtIndex:0] : nil;
    PKItem *it = hero ? hero->payload : p->item;
    if ([action isEqual:@"play"] || [action isEqual:@"shuffle"])
        [self play:it shuffle:[action isEqual:@"shuffle"]];
    else if ([action isEqual:@"radio"] && it && ([[[NSUserDefaults standardUserDefaults] stringForKey:@"RadioDegrees"] isEqual:@"0"] ||
                                                 [[[NSUserDefaults standardUserDefaults] stringForKey:@"RadioDegrees"] isEqual:@"1"])) {
        [browser setStatus:@"Radio, as close as Settings > Radio says"];
        [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self withObject:it];
    } else if ([action isEqual:@"radio"]) {
        if (hero->detail) {
            [self rememberPlayed:[NSDictionary dictionaryWithObjectsAndKeys:@"playlist", @"type", hero->detail, @"key",
                                  [NSString stringWithFormat:@"%@ Radio", [it title] ? [it title] : @""], @"title",
                                  @"1", @"radio", SNItemThumb(it) ? SNItemThumb(it) : @"", @"thumb", nil]];
            [player playURI:[[session client] libraryURIForKey:hero->detail] shuffle:NO startAt:nil];
        }
        else
            [browser setStatus:@"No radio station for this one."];
    } else if ([action isEqual:@"more"])
        [self browserMenu:it section:nil event:e];
}

/* the row menus (the dots, or a right-click) */
- (void)miPlay:(id)sender { [self play:[sender representedObject] shuffle:NO]; }
- (void)miShuffle:(id)sender { [self play:[sender representedObject] shuffle:YES]; }
- (void)miPlayNext:(id)sender { [player playNextURI:[self uriFor:[sender representedObject]]]; }
- (void)miAdd:(id)sender { [player addURI:[self uriFor:[sender representedObject]]]; }
- (void)miGoAlbum:(id)sender
{
    PKItem *it = [sender representedObject];
    PKItem *al = [PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"album", @"type",
                                              [it string:@"parentRatingKey"], @"ratingKey", [it parentTitle], @"title",
                                              [it parentThumb], @"thumb", nil]];
    [self push:[self pageFor:al]];
}
- (void)miGoArtist:(id)sender
{
    PKItem *it = [sender representedObject];
    NSString *k = [it itemType] == PKTypeTrack ? [it string:@"grandparentRatingKey"] : [it string:@"parentRatingKey"];
    NSString *name = [it itemType] == PKTypeTrack ? [it grandparentTitle] : [it parentTitle];
    NSString *thumb = [it itemType] == PKTypeTrack ? [it string:@"grandparentThumb"] : [it string:@"parentThumb"];
    PKItem *ar = [PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"artist", @"type", k, @"ratingKey",
                                              name ? name : @"", @"title", thumb, @"thumb", nil]];
    if (k)
        [self push:[self pageFor:ar]];
}

/* Radio from an artist, album or track: the station the server lists for it */
/* Settings > Playback > Radio > Degrees of Separation, for an artist's (or a song's or
 * album's artist's) radio: "0" the artist alone, "1" with the artists like it; nil: the
 * server's own station (worker thread) */
- (NSString *)nearRadioPath:(PKItem *)it
{
    NSString *deg = [[NSUserDefaults standardUserDefaults] stringForKey:@"RadioDegrees"], *artist, *sec = [[self section] key];
    NSMutableArray *ids;
    if (![deg isEqual:@"0"] && ![deg isEqual:@"1"])
        return nil;
    artist = [it itemType] == PKTypeArtist ? [it ratingKey] :
             ([it itemType] == PKTypeTrack ? [it string:@"grandparentRatingKey"] : [it string:@"parentRatingKey"]);
    if (!artist || !sec)
        return nil;
    ids = [NSMutableArray arrayWithObject:artist];
    if ([deg isEqual:@"1"]) {
        NSDictionary *mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/similar?limit=12", artist]
                                               query:nil];
        NSEnumerator *e = [[PKItem itemsFromContainer:mc] objectEnumerator];
        PKItem *a;
        while ((a = [e nextObject]))
            if ([a itemType] == PKTypeArtist && [a ratingKey])
                [ids addObject:[a ratingKey]];
    }
    return [NSString stringWithFormat:@"/library/sections/%@/all?type=10&artist.id=%@", sec, [ids componentsJoinedByString:@","]];
}

- (void)radioThread:(PKItem *)it
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *near = [self nearRadioPath:it];
    NSDictionary *mc;
    if (near) {
        [self performSelectorOnMainThread:@selector(gotRadio:) withObject:[@"shuffle:" stringByAppendingString:near] waitUntilDone:NO];
        [pool release];
        return;
    }
    mc = [[session client] request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@", [it ratingKey]]
                             query:[NSDictionary dictionaryWithObject:@"1" forKey:@"includeStations"]];
    NSDictionary *md = [[mc objectForKey:@"Metadata"] lastObject];
    NSString *key = [[[[md objectForKey:@"Stations"] objectForKey:@"Metadata"] lastObject] objectForKey:@"key"];
    if (!key && [[md objectForKey:@"Stations"] isKindOfClass:[NSArray class]])
        key = [[[md objectForKey:@"Stations"] lastObject] objectForKey:@"key"];
    [self performSelectorOnMainThread:@selector(gotRadio:) withObject:key ? key : (id)[NSNull null] waitUntilDone:NO];
    [pool release];
}

- (void)gotRadio:(id)key
{
    if ([key isKindOfClass:[NSString class]] && [key hasPrefix:@"shuffle:"])    /* the artist (and like ones), shuffled */
        [player playURI:[[session client] libraryURIForKey:[key substringFromIndex:8]] shuffle:YES startAt:nil];
    else if ([key isKindOfClass:[NSString class]])
        [player playURI:[[session client] libraryURIForKey:key] shuffle:NO startAt:nil];
    else
        [browser setStatus:@"No radio station for this one."];
}

/* the playlists tracks can be added to (not smart ones) */
- (void)playlistsThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *all = [[session client] audioPlaylistsInSection:[self playlistSection]];
    NSMutableArray *ok = [NSMutableArray array];
    NSEnumerator *e = [all objectEnumerator];
    PKItem *pl;
    while ((pl = [e nextObject]))
        if (![[pl string:@"smart"] boolValue] && ![[[pl dictionary] objectForKey:@"smart"] boolValue])
            [ok addObject:pl];
    if (all)
        [self performSelectorOnMainThread:@selector(gotPlaylists:) withObject:ok waitUntilDone:NO];
    [pool release];
}

- (void)browserEQ:(SNSection *)s done:(BOOL)done { [self settingsEQ:s done:done]; }

- (void)browserPreview:(PKTrack *)t
{
    if ([[[player previewing] ratingKey] isEqual:[t ratingKey]]) {     /* the same one again: stop */
        [player stopPreview];
        [browser setStatus:@"Preview stopped"];
        return;
    }
    [player preview:t];
    [browser setStatus:[NSString stringWithFormat:@"Previewing \u201C%@\u201D for 30 s (click again to stop)", [t title]]];
}

- (void)resetPlaylists
{
    int i;
    [NSThread detachNewThreadSelector:@selector(playlistsThread) toTarget:self withObject:nil];
    for (i = 0; i < SNTabCount; i++)                    /* lists of them load again when opened */
        if (i != tab)
            [stacks[i] removeAllObjects];
}

- (void)gotPlaylists:(NSArray *)a
{
    [playlists release];
    playlists = [a retain];
}

- (void)addToPlaylistThread:(NSArray *)a      /* uri, playlist ratingKey or nil, new title or nil */
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *uri = [a objectAtIndex:0], *rk = [a objectAtIndex:1], *name = [a objectAtIndex:2];
    NSDictionary *r;
    if ([rk length])
        r = [[session client] request:@"PUT" path:[NSString stringWithFormat:@"/playlists/%@/items", rk]
                                query:[NSDictionary dictionaryWithObject:uri forKey:@"uri"]];
    else
        r = [[session client] request:@"POST" path:@"/playlists"
                                query:[NSDictionary dictionaryWithObjectsAndKeys:@"audio", @"type", name, @"title",
                                       @"0", @"smart", uri, @"uri", nil]];
    [self performSelectorOnMainThread:@selector(setStatusFromThread:)
                           withObject:r ? [NSString stringWithFormat:@"Added to %@", name]
                                        : [NSString stringWithFormat:@"Couldn't add to %@", name]
                        waitUntilDone:NO];
    [self playlistsThread];
    [pool release];
}

- (void)setStatusFromThread:(NSString *)s { [browser setStatus:s]; }

- (void)miRadio:(id)sender
{
    [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self withObject:[sender representedObject]];
}
- (void)miUpNext:(id)sender { [player addUpNextURI:[self uriFor:[sender representedObject]]]; }
- (void)miAddToPlaylist:(id)sender
{
    PKItem *it = [[sender representedObject] objectAtIndex:0], *pl = [[sender representedObject] objectAtIndex:1];
    [NSThread detachNewThreadSelector:@selector(addToPlaylistThread:) toTarget:self
                           withObject:[NSArray arrayWithObjects:[self uriFor:it], [pl ratingKey], [pl title] ? [pl title] : @"", nil]];
}
- (void)miNewPlaylist:(id)sender
{
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    NSTextField *f = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 22)] autorelease];
    PKItem *it = [sender representedObject];
    [a setMessageText:@"New Playlist"];
    [a setInformativeText:[NSString stringWithFormat:@"A playlist starting with \u201C%@\u201D. Its name:", [it title] ? [it title] : @""]];
    [a addButtonWithTitle:@"Create"];
    [a addButtonWithTitle:@"Cancel"];
    [a setAccessoryView:f];
    [[a window] setInitialFirstResponder:f];
    if ([a runModal] != NSAlertFirstButtonReturn || ![[f stringValue] length])
        return;
    [NSThread detachNewThreadSelector:@selector(addToPlaylistThread:) toTarget:self
                           withObject:[NSArray arrayWithObjects:[self uriFor:it], @"", [f stringValue], nil]];
}

/* The item menu (the dots, a Control-click or a right-click), as Plexamp has it. */
- (void)browserMenu:(id)item section:(SNSection *)s event:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease], *pm;
    PKItem *it = item;
    NSMenuItem *mi;
    NSEnumerator *en;
    BOOL direct, track, album, artist;
    if ([item isKindOfClass:[NSDictionary class]] || !item)
        return;
    direct = [self playsDirectly:it];
    track = [it itemType] == PKTypeTrack;
    album = [it itemType] == PKTypeAlbum;
    artist = [it itemType] == PKTypeArtist;
    [m setAutoenablesItems:NO];
    mi = [m addItemWithTitle:[it title] ? [it title] : @"" action:nil keyEquivalent:@""];
    [mi setEnabled:NO];
    [m addItem:[NSMenuItem separatorItem]];
    [m addItemWithTitle:@"Play" action:@selector(miPlay:) keyEquivalent:@""];
    if (!track && !(direct && [it string:@"radio"]))
        [m addItemWithTitle:@"Shuffle" action:@selector(miShuffle:) keyEquivalent:@""];
    if (track || album || artist)
        [m addItemWithTitle:[NSString stringWithFormat:@"Play %@ Radio", track ? @"Track" : (album ? @"Album" : @"Artist")]
                     action:@selector(miRadio:) keyEquivalent:@""];
    if (!direct) {
        [m addItem:[NSMenuItem separatorItem]];
        [m addItemWithTitle:@"Play Next" action:@selector(miPlayNext:) keyEquivalent:@""];
        [m addItemWithTitle:@"Add to Up Next" action:@selector(miUpNext:) keyEquivalent:@""];
        [m addItemWithTitle:@"Add to Queue" action:@selector(miAdd:) keyEquivalent:@""];
    }
    if (track || album || artist)
        [m addItem:[NSMenuItem separatorItem]];
    if (track && [it string:@"parentRatingKey"])
        [[m addItemWithTitle:@"Go to Album" action:@selector(miGoAlbum:) keyEquivalent:@""] setToolTip:[it parentTitle]];
    if ((track && [it string:@"grandparentRatingKey"]) || (album && [it string:@"parentRatingKey"]))
        [[m addItemWithTitle:@"Go to Artist" action:@selector(miGoArtist:) keyEquivalent:@""]
            setToolTip:track ? [it grandparentTitle] : [it parentTitle]];
    en = [[m itemArray] objectEnumerator];
    while ((mi = [en nextObject]))
        if ([mi action]) {
            [mi setTarget:self];
            [mi setRepresentedObject:it];
        }
    {   /* Download, or Remove Download */
        NSString *k = [SNDownloads keyFor:it];
        if (k) {
            BOOL have = [downloads itemForKey:k] != nil;
            [m addItem:[NSMenuItem separatorItem]];
            mi = [m addItemWithTitle:have ? @"Remove Download" : @"Download"
                              action:have ? @selector(miRemoveDownload:) : @selector(miDownload:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setRepresentedObject:have ? (id)k : (id)it];
            [mi setToolTip:have ? [downloads statusOf:[downloads itemForKey:k]] : @"Keep it on this Mac"];
        }
    }
    if (!direct) {                                     /* Add to Playlist: a submenu */
        NSEnumerator *pe = [playlists objectEnumerator];
        PKItem *pl;
        int at = (int)[m indexOfItemWithTitle:@"Add to Queue"] + 1;
        pm = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        [pm setAutoenablesItems:NO];
        mi = [pm addItemWithTitle:@"New Playlist\u2026" action:@selector(miNewPlaylist:) keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:it];
        if ([playlists count])
            [pm addItem:[NSMenuItem separatorItem]];
        while ((pl = [pe nextObject])) {
            mi = [pm addItemWithTitle:[pl title] ? [pl title] : @"" action:@selector(miAddToPlaylist:) keyEquivalent:@""];
            [mi setTarget:self];
            [mi setRepresentedObject:[NSArray arrayWithObjects:it, pl, nil]];
        }
        mi = [[[NSMenuItem alloc] initWithTitle:@"Add to Playlist" action:nil keyEquivalent:@""] autorelease];
        [mi setSubmenu:pm];
        [m insertItem:mi atIndex:at];
    }
    if (e)
        [self popMenu:m];
}

/* ---- transport ---- */

- (void)playPause:(id)sender
{
    stoppedByUser = NO;
    [player playPause];
}
- (void)next:(id)sender { [player next]; }
- (void)previous:(id)sender { [player previous]; }
- (void)stop:(id)sender
{
    stoppedByUser = YES;
    [player stop];
    [self layoutMain];
}
- (void)showWindow:(id)sender { [window makeKeyAndOrderFront:nil]; }

- (void)seekToFraction:(double)f
{
    PKTrack *t = [player currentTrack];
    double d = [t duration] > 0 ? [t duration] : [player status]->duration;
    if (d > 0)
        [player seekTo:MAX(0, MIN(1, f)) * d];
}

/* The Now Playing screen rises from the bottom over the whole window, and sinks back
 * down. The bar is hidden while it's up (the same thing twice otherwise). */
- (void)nowPlayingSettled
{
    /* where it should be now, whatever the slide did (on the Cube it can stop short when
     * something holds the app up mid-way, leaving the player partly off the bottom) */
    NSRect content = [[window contentView] bounds];
    NSRect want = nowShown ? content : NSMakeRect(0, -content.size.height, content.size.width, content.size.height);
    if (!NSEqualRects([nowView frame], want)) {
        NSLog(@"Sonora: Now Playing stopped at %@ on its way %@: put in place", NSStringFromRect([nowView frame]),
              nowShown ? @"up" : @"down");
        [nowView setFrame:want];
    }
    if (nowShown)
        [nowBar setHidden:YES];
    else {
        [nowView setHidden:YES];
        [nowView setQueueShown:NO];
    }
}

- (void)toggleNowPlaying:(id)sender
{
    NSRect content = [[window contentView] bounds];
    NSRect up = content;
    NSRect down = NSMakeRect(0, -content.size.height, content.size.width, content.size.height);
    nowShown = !nowShown;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(nowPlayingSettled) object:nil];
    if (nowShown) {
        if ([nowView isHidden]) {
            [nowView setFrame:down];
            [nowView setHidden:NO];
        }
        [nowView showTrack:[player currentTrack]];
        [nowView showStatus:[player status] duration:[[player currentTrack] duration]];
        [nowView setQueue:[player items] current:[player currentItemIndex]];
    } else {
        [nowBar setHidden:![self barWanted]];          /* under the screen as it goes */
    }
    [NSAnimationContext beginGrouping];
    [[NSAnimationContext currentContext] setDuration:0.35];
    [[nowView animator] setFrame:nowShown ? up : down];
    [NSAnimationContext endGrouping];
    NSLog(@"Sonora: Now Playing %@ (view %@, hidden %d, window %@)", nowShown ? @"up" : @"down",
          NSStringFromRect([nowView frame]), [nowView isHidden], NSStringFromRect(content));
    [self performSelector:@selector(nowPlayingSettled) withObject:nil afterDelay:0.4];
}

- (void)skipBy:(double)seconds { [player skipBy:seconds]; }

- (void)toggleShuffleButton:(id)sender
{
    [player setShuffle:![player shuffled]];          /* the server reshuffles; the queue comes back */
}

- (void)toggleRepeatButton:(id)sender
{
    [player setRepeatAll:![player repeatAll]];
    [nowView setShuffle:[player shuffled] repeat:[player repeatAll]];
}

- (void)rateThread:(NSArray *)a
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (![[session client] rate:[a objectAtIndex:0] rating:[[a objectAtIndex:1] intValue]])
        [browser performSelectorOnMainThread:@selector(setStatus:)
                                  withObject:@"The rating didn't reach the server." waitUntilDone:NO];
    [pool release];
}

- (void)rateCurrent:(int)r
{
    PKTrack *t = [player currentTrack];
    if (![t ratingKey])
        return;
    if (!ratings)
        ratings = [[NSMutableDictionary alloc] init];
    [ratings setObject:[NSNumber numberWithInt:r < 0 ? 0 : r] forKey:[t ratingKey]];
    [nowView setRating:r < 0 ? 0 : r];
    [NSThread detachNewThreadSelector:@selector(rateThread:) toTarget:self
                           withObject:[NSArray arrayWithObjects:[t ratingKey], [NSNumber numberWithInt:r], nil]];
}

- (void)setVolumeLevel:(float)v
{
    [player setVolume:v];
    [[NSUserDefaults standardUserDefaults] setFloat:v forKey:@"Volume"];
}

/* The queue on Now Playing: the player folds into a column, the list fills the rest. */
- (void)toggleQueuePanel:(id)sender
{
    if (!nowShown)
        return;
    [nowView setQueue:[player items] current:[player currentItemIndex]];
    [nowView setQueueShown:![nowView queueShown]];
}

/* Related: the server's sonically similar tracks for the one playing, other artists
 * only, nearest first (Plexamp's call). Needs the library's sonic analysis. */
- (void)relatedThread:(NSArray *)a                    /* ratingKey, artist ratingKey */
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                              @"50", @"limit", @"0.25", @"maxDistance", @"distance", @"sort", nil];
    NSDictionary *mc;
    NSArray *found;
    if ([a count] > 1)
        [q setObject:[a objectAtIndex:1] forKey:@"excludeGrandparentID"];
    mc = [[session client] request:@"GET"
                              path:[NSString stringWithFormat:@"/library/metadata/%@/nearest", [a objectAtIndex:0]]
                             query:q];
    found = mc ? [PKItem itemsFromContainer:mc] : [NSArray array];
    [self performSelectorOnMainThread:@selector(gotRelated:)
                           withObject:[NSArray arrayWithObjects:[a objectAtIndex:0], found, nil] waitUntilDone:NO];
    [pool release];
}

- (void)gotRelated:(NSArray *)a
{
    if ([[a objectAtIndex:0] isEqual:relatedFor])
        [nowView setRelated:[a objectAtIndex:1]];
}

- (void)relatedWanted
{
    PKTrack *t = [player currentTrack];
    NSString *artistKey = [t string:@"grandparentRatingKey"];
    if (![t ratingKey] || [[t ratingKey] isEqual:relatedFor])
        return;
    [relatedFor release];
    relatedFor = [[t ratingKey] copy];
    [nowView setRelated:nil];
    [NSThread detachNewThreadSelector:@selector(relatedThread:) toTarget:self
                           withObject:artistKey ? [NSArray arrayWithObjects:relatedFor, artistKey, nil]
                                                : [NSArray arrayWithObject:relatedFor]];
}

- (NSString *)uriForTrack:(PKTrack *)t
{
    return [[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@", [t ratingKey]]];
}

- (void)playTrackNow:(PKTrack *)t
{
    unsigned i = [[player items] indexOfObjectIdenticalTo:t];
    if (i != NSNotFound) {
        [player playItemAtIndex:(int)i];
    } else {                                           /* not in the queue: put it next, skip to it */
        skipOnQueueChange = YES;
        [player playNextURI:[self uriForTrack:t]];
    }
}

- (void)queueTrackActivated:(PKTrack *)t tab:(int)tab { [self playTrackNow:t]; }

- (void)qmPlay:(id)sender { [self playTrackNow:[sender representedObject]]; }
- (void)qmPlayNext:(id)sender { [player playNextURI:[self uriForTrack:[sender representedObject]]]; }
- (void)qmAdd:(id)sender { [player addURI:[self uriForTrack:[sender representedObject]]]; }
- (void)qmRemove:(id)sender
{
    unsigned i = [[player items] indexOfObjectIdenticalTo:[sender representedObject]];
    if (i != NSNotFound)
        [player removeItemAtIndex:(int)i];
}

- (void)queueTrackMenu:(PKTrack *)t tab:(int)tab event:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *it;
    it = [m addItemWithTitle:[t title] ? [t title] : @"" action:nil keyEquivalent:@""];
    [it setEnabled:NO];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Play Now" action:@selector(qmPlay:) keyEquivalent:@""] setRepresentedObject:t];
    if (tab != 1)
        [[m addItemWithTitle:@"Play Next" action:@selector(qmPlayNext:) keyEquivalent:@""] setRepresentedObject:t];
    if (tab == 2)
        [[m addItemWithTitle:@"Add to Queue" action:@selector(qmAdd:) keyEquivalent:@""] setRepresentedObject:t];
    if (tab == 1)
        [[m addItemWithTitle:@"Remove from Queue" action:@selector(qmRemove:) keyEquivalent:@""] setRepresentedObject:t];
    {
        NSEnumerator *en = [[m itemArray] objectEnumerator];
        while ((it = [en nextObject]))
            if ([it action])
                [it setTarget:self];
    }
    [self popMenu:m];
}

- (void)goToAlbum:(id)sender
{
    NSMenuItem *mi = [[[NSMenuItem alloc] init] autorelease];
    if (![[player currentTrack] string:@"parentRatingKey"])
        return;
    [mi setRepresentedObject:[player currentTrack]];
    [self miGoAlbum:mi];
}

- (void)goToArtist:(id)sender
{
    NSMenuItem *mi = [[[NSMenuItem alloc] init] autorelease];
    [mi setRepresentedObject:[player currentTrack]];
    [self miGoArtist:mi];
}

/* crossfade length, in a sheet */
- (void)crossfadeMenu
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    int now = [[NSUserDefaults standardUserDefaults] integerForKey:@"Crossfade"], v[6] = { 0, 2, 4, 6, 8, 10 }, i;
    [[m addItemWithTitle:@"Crossfade" action:nil keyEquivalent:@""] setEnabled:NO];
    for (i = 0; i < 6; i++) {
        NSMenuItem *it = [m addItemWithTitle:v[i] ? [NSString stringWithFormat:@"%d seconds", v[i]] : @"Off"
                                      action:@selector(setCrossfadeFrom:) keyEquivalent:@""];
        [it setTarget:self];
        [it setTag:v[i]];
        [it setState:v[i] == now ? NSOnState : NSOffState];
    }
    [self popMenu:m];
}

- (void)setCrossfadeFrom:(id)sender
{
    [[NSUserDefaults standardUserDefaults] setInteger:[sender tag] forKey:@"Crossfade"];
    [player setCrossfade:[sender tag]];
    [self reloadSettings];
}

- (void)toggleLevelingMenu:(id)sender
{
    leveling = !leveling;
    [[NSUserDefaults standardUserDefaults] setBool:leveling forKey:@"LoudnessLeveling"];
    [self applyLeveling];
    [self reloadSettings];
}

- (void)showMoreMenu:(NSEvent *)e
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *it;
    PKTrack *t = [player currentTrack];
    it = [m addItemWithTitle:[t title] ? [t title] : @"Now Playing" action:nil keyEquivalent:@""];
    [it setEnabled:NO];
    it = [m addItemWithTitle:@"Go to Album" action:@selector(goToAlbum:) keyEquivalent:@""];
    [it setTarget:self];
    [it setToolTip:[t parentTitle]];
    it = [m addItemWithTitle:@"Go to Artist" action:@selector(goToArtist:) keyEquivalent:@""];
    [it setTarget:self];
    [it setToolTip:[t grandparentTitle]];
    [m addItem:[NSMenuItem separatorItem]];
    it = [m addItemWithTitle:@"Loudness Leveling" action:@selector(toggleLevelingMenu:) keyEquivalent:@""];
    [it setTarget:self];
    [it setState:leveling ? NSOnState : NSOffState];
    [self popMenu:m];
}

- (void)mediaKey:(int)key
{
    if (key == KEY_PLAY)
        [self playPause:nil];
    else if (key == KEY_NEXT || key == KEY_FAST)
        [player next];
    else if (key == KEY_PREVIOUS || key == KEY_REWIND)
        [player previous];
}

- (NSMenu *)applicationDockMenu:(NSApplication *)app
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    PKTrack *t = [player currentTrack];
    if (t) {
        NSMenuItem *it = [m addItemWithTitle:[NSString stringWithFormat:@"%@ \u2014 %@", [t title], [t grandparentTitle]]
                                      action:nil keyEquivalent:@""];
        [it setEnabled:NO];
        [m addItem:[NSMenuItem separatorItem]];
    }
    [[m addItemWithTitle:[player isPlaying] ? @"Pause" : @"Play" action:@selector(playPause:) keyEquivalent:@""] setTarget:self];
    [[m addItemWithTitle:@"Next" action:@selector(next:) keyEquivalent:@""] setTarget:self];
    [[m addItemWithTitle:@"Previous" action:@selector(previous:) keyEquivalent:@""] setTarget:self];
    return m;
}

/* ---- player callbacks ---- */

- (void)levelsThread:(NSString *)streamID
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *mc = [[session client] request:@"GET"
                                            path:[NSString stringWithFormat:@"/library/streams/%@/levels", streamID]
                                           query:[NSDictionary dictionaryWithObject:@"128" forKey:@"subsample"]];
    NSMutableArray *db = [NSMutableArray array];
    NSEnumerator *e = [[mc objectForKey:@"Level"] objectEnumerator];
    NSDictionary *l;
    while ((l = [e nextObject]))
        [db addObject:[l objectForKey:@"v"] ? [l objectForKey:@"v"] : [NSNumber numberWithInt:-60]];
    if ([db count])
        [nowView performSelectorOnMainThread:@selector(setLevels:) withObject:db waitUntilDone:NO];
    [pool release];
}

- (void)playerTrackChanged:(SNPlayer *)p
{
    PKTrack *t = [p currentTrack];
    NSString *sid = [[[t audioStream] objectForKey:@"id"] description];
    if (testStart > 0)
        [self testLog:@"TRACK CHANGED"];
    if ([self barWanted] != (NSMinY([browser frame]) > 0))
        [self layoutMain];
    [self updateWidget:YES];
    if (!t)
        return;
    [self djTrackChanged:t];
    [nowBar showTrack:t];
    [nowView showTrack:t];
    [self applyNowPlayingOptions];                     /* the skip buttons follow the track's length */
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"LongForm"] && [t duration] > 20 * 60) {
        double at = [[[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"LongFormPositions"] objectForKey:[t ratingKey]] doubleValue];
        if (at > 30 && at < [t duration] - 60) {        /* where you left it */
            [player seekTo:at];
            [browser setStatus:[NSString stringWithFormat:@"Carrying on from %d:%02d", (int)at / 60, (int)at % 60]];
        }
    }
    if ([ratings objectForKey:[t ratingKey]])
        [nowView setRating:[[ratings objectForKey:[t ratingKey]] intValue]];
    [nowView setQueue:[p items] current:[p currentItemIndex]];
    if (![[t ratingKey] isEqual:relatedFor]) {
        if ([nowView queueShown] && [nowView queueTab] == 2)
            [self relatedWanted];                      /* showing: load the new track's now */
        else if (relatedFor) {
            [relatedFor release];                      /* otherwise when the tab is opened */
            relatedFor = nil;
            [nowView setRelated:nil];
        }
    }
    [window setTitle:[t title] ? [NSString stringWithFormat:@"%@ \u2014 Sonora", [t title]] : @"Sonora"];
    [browser setDefaultBackdrop:[t parentThumb] ? [t parentThumb] : [t thumb]];
    [browser setPlayingKey:[t ratingKey]];
    if (sid && ![sid isEqual:levelsFor]) {
        [levelsFor release];
        levelsFor = [sid copy];
        [NSThread detachNewThreadSelector:@selector(levelsThread:) toTarget:self withObject:sid];
    }
}

/* ---- the Dashboard widget ----
 * Sonora keeps ~/Library/Application Support/Sonora/Widget/state.js up to date (what's
 * playing, where, since when: the widget moves the bar itself between writes) with the
 * cover beside it, and takes the widget's buttons as distributed notifications
 * ("io.github.cmstuberg.Sonora.control": playpause next previous show). */

- (NSString *)widgetDir
{
    NSString *d = [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                   stringByAppendingPathComponent:@"Sonora/Widget"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[d stringByDeletingLastPathComponent] attributes:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:d attributes:nil];
    return d;
}

static NSString *jsString(NSString *s)
{
    NSMutableString *m = [NSMutableString stringWithString:s ? s : @""];
    [m replaceOccurrencesOfString:@"\\" withString:@"\\\\" options:0 range:NSMakeRange(0, [m length])];
    [m replaceOccurrencesOfString:@"\"" withString:@"\\\"" options:0 range:NSMakeRange(0, [m length])];
    [m replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, [m length])];
    {   /* plain ASCII, whatever the widget reads it as */
        NSMutableString *a = [NSMutableString string];
        unsigned i;
        for (i = 0; i < [m length]; i++) {
            unichar c = [m characterAtIndex:i];
            if (c < 128)
                [a appendFormat:@"%C", c];
            else
                [a appendFormat:@"\\u%04x", c];
        }
        m = a;
    }
    return [NSString stringWithFormat:@"\"%@\"", m];
}

- (void)writeWidgetState
{
    PKTrack *t = [player currentTrack];
    const sa_status *st = [player status];
    NSString *state = !t || stoppedByUser ? @"stopped" : (st->state == SA_PLAYING ? @"playing" :
                      (st->state == SA_PAUSED ? @"paused" : @"stopped"));
    NSString *js;
    double now = [[NSDate date] timeIntervalSince1970];
    js = [NSString stringWithFormat:@"{\"title\":%@,\"artist\":%@,\"album\":%@,\"state\":\"%@\",\"position\":%.1f,"
          "\"duration\":%.1f,\"at\":%.1f,\"art\":%@}\n",
          jsString([t title]), jsString([t grandparentTitle] ? [t grandparentTitle] : [t string:@"originalTitle"]),
          jsString([t parentTitle]), state, st->position, [t duration] > 0 ? [t duration] : st->duration, now,
          jsString(widgetArt && [[widgetArt lastPathComponent] hasPrefix:@"art-"] ? [widgetArt lastPathComponent] : @"")];
    [js writeToFile:[[self widgetDir] stringByAppendingPathComponent:@"state.js"] atomically:YES
           encoding:NSUTF8StringEncoding error:NULL];
    widgetState = st->state;
    widgetPos = st->position;
    widgetAt = now;
}

- (void)widgetArtArrived:(NSImage *)img
{
    PKTrack *t = [player currentTrack];
    NSString *thumb = [t parentThumb] ? [t parentThumb] : [t thumb];
    NSImage *got = thumb ? [[SNArt shared] image:thumb size:240 for:nil selector:NULL] : nil;
    NSBitmapImageRep *rep;
    NSData *jpg;
    NSString *f;
    if (!got)
        return;
    rep = [NSBitmapImageRep imageRepWithData:[got TIFFRepresentation]];
    jpg = [rep representationUsingType:NSJPEGFileType
                            properties:[NSDictionary dictionaryWithObject:[NSNumber numberWithFloat:0.85f]
                                                                   forKey:NSImageCompressionFactor]];
    f = [[self widgetDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"art-%@.jpg", [t ratingKey]]];
    if (widgetArt && ![widgetArt isEqual:f])
        [[NSFileManager defaultManager] removeFileAtPath:widgetArt handler:nil];
    [jpg writeToFile:f atomically:YES];
    [widgetArt release];
    widgetArt = [f copy];
    [self writeWidgetState];
}

/* after a track change or a state change (and now and then while playing) */
- (void)updateWidget:(BOOL)trackChanged
{
    PKTrack *t = [player currentTrack];
    const sa_status *st = [player status];
    double now = [[NSDate date] timeIntervalSince1970];
    if (trackChanged && t && ![[t ratingKey] isEqual:widgetKey]) {
        NSString *thumb = [t parentThumb] ? [t parentThumb] : [t thumb];
        [widgetKey release];
        widgetKey = [[t ratingKey] copy];
        if (widgetArt)
            [[NSFileManager defaultManager] removeFileAtPath:widgetArt handler:nil];
        [widgetArt release];
        widgetArt = nil;
        if (thumb && [[SNArt shared] image:thumb size:240 for:self selector:@selector(widgetArtArrived:)])
            [self widgetArtArrived:nil];
        [self writeWidgetState];
        return;
    }
    /* rewrite when it changes state, or drifts from where the widget thinks it is (a seek) */
    if ((int)st->state != widgetState || (st->state == SA_PLAYING && fabs(widgetPos + (now - widgetAt) - st->position) > 2))
        [self writeWidgetState];
}

/* back from the screen saver or sleep: the pictures again, once the screen has settled
 * (on the Cube's card the art came back blurry otherwise) */
/* Off the screen while the screen saver runs or the Mac sleeps: the window too, not just
 * its views. A window of layer-backed views keeps an OpenGL surface even with nothing to
 * draw, and on the Cube's GeForce the screen saver froze beside it (Sonora idle, its views
 * already hidden). Music plays on; the window comes back as it was. */
static BOOL windowRested;

- (void)rest:(NSNotification *)n
{
    NSLog(@"Sonora: %@: off the screen until it's over", [n name]);
    [root setHidden:YES];
    if ([window isVisible] && !windowRested) {
        windowRested = YES;
        [window orderOut:nil];
    }
}

- (void)wokeIfResting:(NSNotification *)n
{
    if ([root isHidden] || windowRested)
        [self woke:n];
}

- (void)woke:(NSNotification *)n
{
    if (windowRested) {
        windowRested = NO;
        if ([NSApp isActive])
            [window makeKeyAndOrderFront:nil];
        else
            [window orderFront:nil];
    }
    if ([root isHidden]) {
        NSLog(@"Sonora: %@: back on the screen", [n name]);
        [root setHidden:NO];
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshArtNow) object:nil];
    [self performSelector:@selector(refreshArtNow) withObject:nil afterDelay:1.0];
}

- (void)refreshArtNow
{
    [nowView refreshArt];
    [nowBar refreshArt];
    [browser refreshArt];
    if (testStart > 0)
        NSLog(@"TEST art refreshed after waking");
}

- (void)widgetControl:(NSNotification *)n
{
    NSString *c = [n object];
    if ([c isEqual:@"playpause"])
        [self playPause:nil];
    else if ([c isEqual:@"next"])
        [player next];
    else if ([c isEqual:@"previous"])
        [player previous];
    else if ([c isEqual:@"show"]) {
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
    }
}

- (void)playerQueueChanged:(SNPlayer *)p
{
    stoppedByUser = NO;                                /* something new to play */
    [nowView setShuffle:[p shuffled] repeat:[p repeatAll]];
    if (skipOnQueueChange) {                           /* Play Now from Related: it's next now */
        skipOnQueueChange = NO;
        [p next];
    }
    [self playerTrackChanged:p];
}

- (void)playerStateChanged:(SNPlayer *)p
{
    const sa_status *st = [p status];
    PKTrack *t = [p currentTrack];
    double dur = [t duration] > 0 ? [t duration] : st->duration;
    if ([self barWanted] != (NSMinY([browser frame]) > 0))
        [self layoutMain];
    [self updateWidget:NO];
    {   /* redraw only when what's shown changes (the second, the state, the track): every
         * redraw goes through the graphics driver, which waits on the card (gldFinish) */
        static int lastSecond = -1, lastState = -1, lastIndex = -2;
        static BOOL lastNow;
        int sec = (int)st->position;
        if (sec != lastSecond || (int)st->state != lastState || st->index != lastIndex || nowShown != lastNow) {
            lastSecond = sec;
            lastState = (int)st->state;
            lastIndex = st->index;
            lastNow = nowShown;
            [nowBar showStatus:st duration:dur];
            if (nowShown)
                [nowView showStatus:st duration:dur];
        }
    }
    if (st->state == SA_PLAYING && t && st->underruns)
        [browser setStatus:[NSString stringWithFormat:@"%u underruns", st->underruns]];
    if (st->state == SA_PLAYING && t && [t duration] > 20 * 60 && [[NSUserDefaults standardUserDefaults] boolForKey:@"LongForm"]) {
        static double saved;                            /* Long-form: where it is, every 10 s */
        double now = [NSDate timeIntervalSinceReferenceDate];
        if (now - saved > 10) {
            NSMutableDictionary *pos = [NSMutableDictionary dictionaryWithDictionary:
                                        [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"LongFormPositions"]];
            saved = now;
            if (st->position > [t duration] - 60)
                [pos removeObjectForKey:[t ratingKey]];
            else
                [pos setObject:[NSNumber numberWithDouble:st->position] forKey:[t ratingKey]];
            [[NSUserDefaults standardUserDefaults] setObject:pos forKey:@"LongFormPositions"];
        }
    }
    if (st->state == SA_ENDED && !queueEnded) {
        queueEnded = YES;
        [self queueEnded];
    } else if (st->state != SA_ENDED)
        queueEnded = NO;
}

- (void)player:(SNPlayer *)p error:(NSString *)message
{
    [browser setStatus:message];
    NSLog(@"Sonora: %@", message);
}



/* ---- scripted test runs (only with a test default set) ----
 * SonoraTestAlbum <id>: playback, Now Playing and the queue (shots by the script).
 * SonoraTestNav <artist id>: the pages, with screenshots the app takes itself into
 * SonoraTestShots (a folder). */

- (void)testLog:(NSString *)what
{
    const sa_status *st = [player status];
    PKTrack *t = [player currentTrack];
    NSLog(@"TEST %5.1fs %@ | state %d item %d/%d \"%@\" pos %.1f/%.1f %s %d Hz %d-bit gain %+.2f dB underruns %u err \"%s\"",
          [NSDate timeIntervalSinceReferenceDate] - testStart, what, st->state, [player currentItemIndex],
          (int)[[player items] count], [t title], st->position, [t duration], st->codec, st->src_rate, st->bits,
          st->applied_gain_db, st->underruns, st->error);
}

- (void)testTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    NSString *album = [[NSUserDefaults standardUserDefaults] stringForKey:@"SonoraTestAlbum"];
    static int step = 0;
    if (step == 0 && t >= 2) {
        step++;
        [player playURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", album]]
                shuffle:NO startAt:nil];
        [self testLog:@"play album"];
    } else if (step == 1 && t >= 6) {
        step++;
        [self toggleNowPlaying:nil];
        [self testLog:@"Now Playing shown"];
        [self performSelector:@selector(toggleQueuePanel:) withObject:nil afterDelay:4.0];   /* shot at ~14 s */
        [self performSelector:@selector(logQueuePanel) withObject:nil afterDelay:5.0];
        [self performSelector:@selector(showRelatedTab) withObject:nil afterDelay:6.0];      /* shot at ~18 s */
        [self performSelector:@selector(logQueuePanel) withObject:nil afterDelay:8.5];
        [self performSelector:@selector(toggleQueuePanel:) withObject:nil afterDelay:11.0];
    } else if (step == 2 && t >= 14) {
        step++;
        [player seekTo:[[player currentTrack] duration] - 6];
        [self testLog:@"seek to 6 s before the end"];
    } else if (step == 3 && t >= 26) {
        step++;
        [self testLog:@"after the boundary"];
        [player playNextURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", album]]];
    } else if (step == 4 && t >= 32) {
        step++;
        [self testLog:@"queue after Play Next of the same album"];
        [player next];
    } else if (step == 5 && t >= 38) {
        step++;
        [self testLog:@"after next"];
        [player playPause];
    } else if (step == 6 && t >= 42) {
        step++;
        [self testLog:@"paused"];
        [player playPause];
    } else if (step == 7 && t >= 48) {
        step++;
        [self testLog:@"resumed"];
        [self toggleNowPlaying:nil];                   /* down again: the bar comes back */
        [player stop];
    } else if (step == 8 && t >= 52) {
        step++;
        [self testLog:@"stopped; quitting"];
        [NSApp terminate:nil];
    } else if ((int)(t * 4) % 12 == 0) {
        [self testLog:@"tick"];
    }
}

- (void)shot:(NSString *)name
{
    NSString *dir = [[NSUserDefaults standardUserDefaults] stringForKey:@"SonoraTestShots"];
    if (!dir)
        return;
    [[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture"
                              arguments:[NSArray arrayWithObjects:@"-x", [dir stringByAppendingPathComponent:
                                         [name stringByAppendingString:@".png"]], nil]] waitUntilExit];
    NSLog(@"TEST shot %@ (page %@)", name, [browser page] ? [browser page]->ident : @"-");
}

/* the first section of a kind on the page (and its header before it) */
- (SNSection *)testSection:(SNSecKind)k after:(int)skip
{
    NSEnumerator *e = [[browser page]->sections objectEnumerator];
    SNSection *s;
    while ((s = [e nextObject]))
        if (s->kind == k && skip-- <= 0)
            return s;
    return nil;
}


/* the first row (dictionary item) of the page whose title is t */
- (void)testOpenRow:(NSString *)t
{
    NSEnumerator *e = [[browser page]->sections objectEnumerator];
    SNSection *s;
    while ((s = [e nextObject])) {
        NSEnumerator *ie = [s->items objectEnumerator];
        id it;
        while ((it = [ie nextObject]))
            if ([it isKindOfClass:[NSDictionary class]] && [[it objectForKey:@"title"] isEqual:t]) {
                [self browserOpen:it section:s];
                return;
            }
    }
    NSLog(@"TEST no row %@", t);
}

- (int)testLetter:(NSString *)l
{
    int i;
    SNPage *p = [browser page];
    for (i = 0; i < (int)[p->letters count]; i++)
        if ([[[p->letters objectAtIndex:i] objectForKey:@"title"] isEqual:l])
            return i;
    return -1;
}

- (void)testWidget:(NSString *)label
{
    NSString *f = [[self widgetDir] stringByAppendingPathComponent:@"state.js"];
    NSLog(@"TEST widget %@: %@", label, [[NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:NULL]
                                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]);
}

- (void)navTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    SNPage *p = [browser page];
    NSMenuItem *mi = [[[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""] autorelease];
    PKItem *track = [PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"track", @"type",
                                                @"216994", @"ratingKey", @"Cannonball", @"title", nil]];
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:                                             /* Settings, every page */
        [[NSUserDefaults standardUserDefaults] setObject:@"claude-haiku-5-5" forKey:@"SageModel"];   /* tests: Haiku only */
        [self browserTab:SNTabSettings];
        step = 100;
        at = t + 3;
        break;
#define SET(a, ttl) [self settingsAction:a item:[NSDictionary dictionaryWithObject:ttl forKey:@"title"]]
    case 100:
        [self shot:@"s-01-settings"];
        SET(@"set:account", @"Account");
        at = t + 2;
        break;
    case 101:
        NSLog(@"TEST account: %@", [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"PlexAccount"]);
        [self shot:@"s-02-account"];
        [self browserBack];
        SET(@"set:source", @"Source");
        at = t + 2;
        break;
    case 102:
        if ((!libraries || librariesBusy) && t < 75) {
            step--;
            at = t + 1;
            break;
        }
        {
            NSMutableArray *names = [NSMutableArray array];
            NSEnumerator *e = [libraries objectEnumerator];
            NSDictionary *l;
            while ((l = [e nextObject]))
                [names addObject:[NSString stringWithFormat:@"%@ on %@%@", [l objectForKey:@"title"], [l objectForKey:@"server"],
                                  [[l objectForKey:@"owned"] boolValue] ? @"" : @" (shared)"]];
            NSLog(@"TEST libraries at %.0fs: %@", t, [names componentsJoinedByString:@"; "]);
        }
        [self shot:@"s-03-source"];
        [self browserBack];
        SET(@"set:experience", @"Experience");
        at = t + 2;
        break;
    case 103:
        [self shot:@"s-04-experience"];
        SET(@"set-pick:GridSize=small", @"Small");
        NSLog(@"TEST grid small: scale %.2f", [browser gridScale]);
        SET(@"set-pick:GridSize=normal", @"Normal");
        [self browserBack];
        SET(@"set:playback", @"Playback");
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        at = t + 3;
        break;
    case 104:
        [self shot:@"s-05-playback"];
        SET(@"set:output", @"Audio Output");
        at = t + 2;
        break;
    case 105: {
        NSArray *devs = [SNPlayer outputDevices];
        NSLog(@"TEST outputs: %@", [[devs valueForKey:@"name"] componentsJoinedByString:@", "]);
        [self shot:@"s-06-output"];
        if ([devs count])
            SET([@"set-out:" stringByAppendingString:[[devs objectAtIndex:0] objectForKey:@"uid"]], [[devs objectAtIndex:0] objectForKey:@"name"]);
        NSLog(@"TEST output chosen: %@", [[browser valueForKey:@"status"] valueForKey:@"string"]);
        at = t + 3;
        break;
    }
    case 106:
        [self testLog:@"playing through the chosen output"];
        SET(@"set-out:", @"Follows System Output");
        [self browserBack];
        SET(@"set:eq", @"Equalizer");
        SET(@"set-preset:11", @"Small Speakers");
        at = t + 3;
        break;
    case 107: {
        SNSection *eq = nil;
        NSEnumerator *e = [[browser page]->sections objectEnumerator];
        SNSection *x;
        [self testLog:@"back to the system's output, Small Speakers"];
        [self shot:@"s-07-equalizer"];
        while ((x = [e nextObject]))
            if (x->kind == SNSecEQ)
                eq = x;
        if (eq) {                                       /* a knob dragged: 1 kHz to -6 */
            [eq->payload replaceObjectAtIndex:5 withObject:[NSNumber numberWithFloat:-6]];
            [self settingsEQ:eq done:YES];
        }
        NSLog(@"TEST eq: on %d, gains %@", [[NSUserDefaults standardUserDefaults] boolForKey:@"EQOn"],
              [[[NSUserDefaults standardUserDefaults] arrayForKey:@"EQGains"] componentsJoinedByString:@" "]);
        at = t + 2;
        break;
    }
    case 108:
        [self testLog:@"custom equalizer"];
        [self shot:@"s-08-equalizer-custom"];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"EQOn"];
        [player setEqualizer:NO gains:nil preamp:0];
        [self browserBack];
        SET(@"set:leveling", @"Loudness Leveling");
        at = t + 2;
        break;
    case 109:
        [self shot:@"s-09-leveling"];
        [self browserBack];
        [self browserBack];
        SET(@"set:downloads", @"Downloads");
        at = t + 2;
        break;
    case 110:
        [self shot:@"s-10-downloads"];
        [self browserBack];
        SET(@"set:debug", @"Debugging");
        at = t + 2;
        break;
    case 111:
        [self shot:@"s-11-debugging"];
        [self browserBack];
        SET(@"set:about", @"About");
        at = t + 2;
        break;
    case 112:
        [self shot:@"s-12-about"];
        SET(@"set:licenses", @"Licenses");
        at = t + 2;
        break;
    case 113:
        [self shot:@"s-13-licenses"];
        [player stop];
        [self browserBack];
        [self browserBack];
        SET(@"set:experience", @"Experience");
        SET(@"set:desktop", @"Desktop Integration");
        at = t + 2;
        break;
    case 114:
        NSLog(@"TEST widget: bundled %d, installed %@",
              [[NSFileManager defaultManager] fileExistsAtPath:[[[NSBundle mainBundle] resourcePath]
                                                                stringByAppendingPathComponent:@"Sonora.wdgt/sonora-control"]],
              [[NSFileManager defaultManager] fileExistsAtPath:[NSHomeDirectory() stringByAppendingPathComponent:
                                                                @"Library/Widgets/Sonora.wdgt"]] ? @"yes" : @"no");
        [self shot:@"s-14-desktop"];
        step = 3;
        at = t + 1;
        break;
#undef SET
    case 1001:
        [[NSUserDefaults standardUserDefaults] setObject:@"claude-haiku-5-5" forKey:@"SageModel"];   /* tests: Haiku only */
        [self browserTab:SNTabSettings];
        [self aiAction:@"aisettings"];
        at = t + 2;
        break;
    case 2:
        [self shot:@"a-01-ai-settings"];
        [self aiAction:@"key-test:claude-api-key"];
        at = t + 5;
        break;
    case 3:
        NSLog(@"TEST key check said: %@", [[browser valueForKey:@"status"] valueForKey:@"string"]);
        [mi setRepresentedObject:track];
        [self miDownload:mi];
        [self browserTab:SNTabDownloads];
        at = t + 2;
        break;
    case 4:
        [self shot:@"a-02-downloading"];
        at = t + 1;
        break;
    case 5: {
        NSDictionary *d = [downloads itemForKey:@"track:216994"];
        if (![[d objectForKey:@"finished"] boolValue] && ![[d objectForKey:@"failed"] length] && t < 90) {
            step--;
            at = t + 1;
            break;
        }
        NSLog(@"TEST download: %@ | local files %d", [downloads statusOf:d], (int)[[downloads localFiles] count]);
        [self shot:@"a-03-downloaded"];
        [self miPlay:[[[NSMenuItem alloc] init] autorelease]];
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216994"] shuffle:NO startAt:nil];
        at = t + 5;
        break;
    }
    case 6: {
        PKTrack *cur = [player currentTrack];
        NSLog(@"TEST playing from %@", cur ? [[cache downloadForTrack:cur] path] : @"-");
        [self testLog:@"the downloaded track"];
        [self setOffline:YES];                          /* offline: the download, from this Mac */
        [self playDownload:@"track:216994" shuffle:NO];
        step = 60;
        at = t + 5;
        break;
    }
    case 60: {
        PKTrack *cur = [player currentTrack];
        NSLog(@"TEST offline: local %d, playing %@ from %@", [player isLocal], [cur title],
              cur ? [[cache downloadForTrack:cur] path] : @"-");
        [self testLog:@"offline"];
        [self shot:@"a-05-offline"];
        [self setOffline:NO];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"OfflineMode"];
        step = 61;
        at = t + 1;
        break;
    }
    case 61: {
        [downloads remove:@"track:216994"];
        NSLog(@"TEST after removing: %d downloads, local files %d", (int)[[downloads items] count], (int)[[downloads localFiles] count]);
        /* DJ Stretch over an album */
        [mi setRepresentedObject:@"stretch"];
        [self setDJFrom:mi];
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        step = 7;
        at = t + 5;
        break;
    }
    case 7:
        [player next];
        at = t + 6;
        break;
    case 8:
        [self testLog:@"after DJ Stretch's turn"];
        [mi setRepresentedObject:@"sage"];
        [self setDJFrom:mi];
        [player next];
        at = t + 4;
        break;
    case 9:
        if (djBusy && t < 150) {
            step--;
            at = t + 2;
            break;
        }
        [self testLog:@"after DJ Sage's turn"];
        [self toggleNowPlaying:nil];
        at = t + 2;
        break;
    case 10:
        [self shot:@"a-04-dj"];
        [self toggleNowPlaying:nil];
        [mi setRepresentedObject:nil];
        [self setDJFrom:mi];
        [self stop:nil];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"SageModel"];
        [self testLog:@"nav done"];
        at = t + 2;
        break;
    case 11:
        [NSApp terminate:nil];
        break;
    }
    (void)p;
}

/* SonoraTestSaver: Now Playing, the screen saver for a while, then a look at the art */
- (void)saverTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static NSTask *saver;
    if (step == 0 && t >= 5) {
        step++;
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [self toggleNowPlaying:nil];
    } else if (step == 1 && t >= 12) {
        step++;
        [self shot:@"v-01-before"];
        saver = [[NSTask launchedTaskWithLaunchPath:
                  @"/System/Library/Frameworks/ScreenSaver.framework/Resources/ScreenSaverEngine.app/Contents/MacOS/ScreenSaverEngine"
                                          arguments:[NSArray array]] retain];
    } else if (step == 2 && t >= 22) {
        step++;
        NSLog(@"TEST during the saver: Sonora's views hidden %d, window on screen %d", [root isHidden], [window isVisible]);
    } else if (step == 3 && t >= 40) {
        step++;
        [saver terminate];
        [NSApp activateIgnoringOtherApps:YES];
        [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"com.apple.screensaver.didstop" object:nil
                                                                     userInfo:nil deliverImmediately:YES];
    } else if (step == 4 && t >= 46) {
        step++;
        [self shot:@"v-02-after"];
        NSLog(@"TEST after the saver: views hidden %d, window on screen %d, cover %d px wide", [root isHidden], [window isVisible],
              [nowView artPixelWidth]);
        [self testLog:@"after the screen saver"];
        [self stop:nil];
    } else if (step == 5 && t >= 48) {
        step++;
        [NSApp terminate:nil];
    }
}

- (void)showRelatedTab { [nowView setQueueTab:2]; }

- (void)logQueuePanel
{
    NSLog(@"TEST queue: shown %d tab %d, items %d current %d, related for %@, now %@ bar hidden %d",
          [nowView queueShown], [nowView queueTab], (int)[[player items] count], [player currentItemIndex],
          relatedFor, NSStringFromRect([nowView frame]), [nowBar isHidden]);
}

/* Up Next: a double-click shows the new song in Now Playing; so does a new album's first */
- (void)jumpTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [self toggleNowPlaying:nil];
        at = t + 6;
        break;
    case 2:
        [nowView setQueueShown:YES];
        [nowView setQueueTab:1];
        NSLog(@"TEST before: playing %@, Now Playing shows %@", [[player currentTrack] title],
              [[nowView valueForKey:@"title"] valueForKey:@"string"]);
        NSLog(@"TEST double-clicking %@ (item 3 of %d; current %d)", [[[player items] objectAtIndex:3] title],
              (int)[[player items] count], [player currentItemIndex]);
        [self queueTrackActivated:[[player items] objectAtIndex:3] tab:1];      /* a double-click in Up Next */
        at = t + 4;
        break;
    case 3:
        NSLog(@"TEST after the double-click: playing %@, Now Playing shows %@", [[player currentTrack] title],
              [[nowView valueForKey:@"title"] valueForKey:@"string"]);
        [self shot:@"j-1-after"];
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216980/children"] shuffle:NO startAt:nil];
        at = t + 6;
        break;
    case 4:
        NSLog(@"TEST another album from its start: playing %@, Now Playing shows %@", [[player currentTrack] title],
              [[nowView valueForKey:@"title"] valueForKey:@"string"]);
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* the in-window menu opened and closed many times (one reused view, no context churn) */
- (void)menusTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0, n = 0;
    static double at = 0;
    static SNSection *mixes;
    if (t < at)
        return;
    switch (step) {
    case 0: at = 8; step++; break;
    case 1: {
        NSEnumerator *e = [[browser page]->sections objectEnumerator];
        SNSection *x;
        BOOL next = NO;
        while ((x = [e nextObject])) {
            if (x->kind == SNSecHeader)
                next = [[x->title lowercaseString] hasPrefix:@"mixes"];
            else if (next && [x->items count]) {
                mixes = x;
                break;
            }
        }
        step++;
        break;
    }
    case 2:                                             /* open */
        [self browserMenu:[mixes->items objectAtIndex:n % [mixes->items count]] section:mixes
                    event:[NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(400, 400) modifierFlags:0 timestamp:0
                                         windowNumber:[window windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1]];
        at = t + 0.4;
        step = 3;
        break;
    case 3:                                             /* close */
        if (n == 0 || n == 20)
            [self shot:n ? @"u-1-menu-21st" : @"u-0-menu-1st"];
        [[SNSheetView current] dismiss];
        at = t + 0.4;
        step = ++n < 40 ? 2 : 4;
        break;
    case 4:
        NSLog(@"TEST menus: %d opened and closed; first responder now %@; subviews of the window's view %d", n,
              [[[window firstResponder] class] description], (int)[[root subviews] count]);
        [self shot:@"u-2-after"];
        step++;
        at = t + 1;
        break;
    case 5:
        [NSApp terminate:nil];
        break;
    }
}

/* Quality (the server converting), Radio's degrees, Autoplay's album direction */
- (void)qualityTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [ud setObject:@"always" forKey:@"StreamConvert"];
        [ud setObject:@"opus" forKey:@"ConvertCodec"];
        [ud setObject:@"128" forKey:@"ConvertKbps"];
        [self applyQuality];
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        at = t + 10;
        break;
    case 2:
        [self testLog:@"converted to Opus 128"];
        [player seekTo:60];
        at = t + 4;
        break;
    case 3:
        [self testLog:@"seeked to 60 s in the conversion"];
        [ud setObject:@"never" forKey:@"StreamConvert"];
        [self applyQuality];
        [ud setObject:@"0" forKey:@"RadioDegrees"];
        [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self
                               withObject:[PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"artist", @"type",
                                           @"216979", @"ratingKey", nil]]];
        at = t + 8;
        break;
    case 4:
        NSLog(@"TEST radio, this artist only: %@", [[[[player items] valueForKey:@"grandparentTitle"]
                                                   subarrayWithRange:NSMakeRange(0, MIN(8u, [[player items] count]))] componentsJoinedByString:@", "]);
        [ud setObject:@"1" forKey:@"RadioDegrees"];
        [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self
                               withObject:[PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"artist", @"type",
                                           @"216979", @"ratingKey", nil]]];
        at = t + 8;
        break;
    case 5:
        NSLog(@"TEST radio, one step: %@", [[[NSSet setWithArray:[[player items] valueForKey:@"grandparentTitle"]] allObjects]
                                            componentsJoinedByString:@", "]);
        [ud removeObjectForKey:@"RadioDegrees"];
        [ud setBool:YES forKey:@"Autoplay"];
        [ud setObject:@"next" forKey:@"AutoplayAlbum"];
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        at = t + 6;
        break;
    case 6: {
        int n = (int)[[player items] count];
        [player playItemAtIndex:n - 1];                 /* the album's last song, near its end */
        at = t + 4;
        break;
    }
    case 7:
        [player seekTo:[[player currentTrack] duration] - 4];
        at = t + 14;
        break;
    case 8:
        NSLog(@"TEST autoplay after the album: now %@ from %@ (%d in the queue)", [[player currentTrack] title],
              [[player currentTrack] parentTitle], (int)[[player items] count]);
        { NSString *k[] = { @"StreamConvert", @"ConvertCodec", @"ConvertKbps", @"Autoplay", @"AutoplayAlbum" };
          int i; for (i = 0; i < 5; i++) [ud removeObjectForKey:k[i]]; }
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* Appearance, Font Size, the Home Screen editor, previews, Sync Recent Plays */
- (void)lookTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [ud setObject:@"black" forKey:@"Theme"];
        [ud setObject:@"large" forKey:@"FontSize"];
        [self settingsAction:@"set-pick:Theme=black" item:[NSDictionary dictionaryWithObject:@"Black" forKey:@"title"]];
        [self browserTab:SNTabHome];
        at = t + 8;
        break;
    case 2: {
        NSEnumerator *e = [[browser page]->sections objectEnumerator];
        SNSection *x;
        NSMutableArray *titles = [NSMutableArray array];
        while ((x = [e nextObject]))
            if (x->kind == SNSecHeader && x->title)
                [titles addObject:x->title];
        NSLog(@"TEST home before: %@", [titles componentsJoinedByString:@" | "]);
        [self shot:@"l-1-black-large"];
        {   /* the editor: hide the 2nd shelf, move the 4th up */
            NSMenuItem *mi = [[[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""] autorelease];
            [mi setTag:1 * 10];
            [self performSelector:@selector(shelfAction:) withObject:mi];
            [mi setTag:3 * 10 + 1];
            [self performSelector:@selector(shelfAction:) withObject:mi];
        }
        [self browserTab:SNTabSettings];
        [self settingsAction:@"set:experience" item:[NSDictionary dictionaryWithObject:@"Experience" forKey:@"title"]];
        [self settingsAction:@"set:home" item:[NSDictionary dictionaryWithObject:@"Home Screen" forKey:@"title"]];
        at = t + 2;
        break;
    }
    case 3:
        [self shot:@"l-2-home-editor"];
        [ud setObject:@"dark" forKey:@"Theme"];
        [ud setObject:@"plain" forKey:@"BackgroundStyle"];
        [ud setObject:@"normal" forKey:@"FontSize"];
        [self settingsAction:@"set-pick:FontSize=normal" item:[NSDictionary dictionaryWithObject:@"Normal" forKey:@"title"]];
        [self browserTab:SNTabHome];
        at = t + 8;
        break;
    case 4: {
        NSEnumerator *e = [[browser page]->sections objectEnumerator];
        SNSection *x;
        NSMutableArray *titles = [NSMutableArray array];
        while ((x = [e nextObject]))
            if (x->kind == SNSecHeader && x->title)
                [titles addObject:x->title];
        NSLog(@"TEST home after: %@", [titles componentsJoinedByString:@" | "]);
        NSLog(@"TEST recently played: %@", [[[self recentlyPlayedWith:[NSArray array] section:[[self section] key]]
                                              valueForKey:@"title"] componentsJoinedByString:@"; "]);
        [self shot:@"l-3-plain"];
        [ud setBool:YES forKey:@"PreviewButtons"];
        [self settingsAction:@"set-toggle:PreviewButtons" item:[NSDictionary dictionaryWithObjectsAndKeys:@"x", @"title",
                                                                 [NSNumber numberWithBool:NO], @"toggle", nil]];
        [self push:[self pageFor:[PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"album", @"type",
                     @"216993", @"ratingKey", @"/library/metadata/216993/children", @"key", nil]]]];
        at = t + 6;
        break;
    }
    case 5: {
        SNSection *tr = [self testSection:SNSecTracks after:0];
        [self testLog:@"before the preview"];
        if ([tr->items count] > 3)
            [self browserPreview:[tr->items objectAtIndex:3]];
        at = t + 4;
        break;
    }
    case 6:
        [self shot:@"l-4-preview"];
        NSLog(@"TEST previewing %@, main state %d", [[player previewing] title], [player status]->state);
        [self browserPreview:[player previewing]];
        at = t + 2;
        break;
    case 7:
        [self testLog:@"after the preview"];
        { NSString *k[] = { @"Theme", @"BackgroundStyle", @"FontSize", @"PreviewButtons", @"HomeLayout" };
          int i; for (i = 0; i < 5; i++) [ud removeObjectForKey:k[i]]; }
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* Settings > Player: the options, skipping, speed, the limiter, Side by Side */
- (void)playerTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0, pos0, t0;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [self toggleNowPlaying:nil];
        at = t + 6;
        break;
    case 2:
        [self testLog:@"limiter on (the default)"];
        [self shot:@"p-1-default"];
        [ud setBool:YES forKey:@"QuickSkip"];
        [ud setBool:NO forKey:@"NPVolume"];
        [ud setBool:NO forKey:@"NPCodecRating"];
        [ud setObject:@"plain" forKey:@"SeekbarStyle"];
        [self applyNowPlayingOptions];
        at = t + 2;
        break;
    case 3:
        [self shot:@"p-2-options"];
        [self testLog:@"before +30"];
        [player skipBy:30];
        at = t + 2;
        break;
    case 4:
        [self testLog:@"after +30"];
        [ud setBool:YES forKey:@"SpeedOn"];
        [ud setObject:@"1.25" forKey:@"PlaybackSpeed"];
        [player setSpeed:1.25];
        at = t + 2;
        break;
    case 5:
        pos0 = [player status]->position;
        t0 = t;
        at = t + 6;
        break;
    case 6:
        NSLog(@"TEST speed 1.25: %.2f s of song in %.2f s", [player status]->position - pos0, t - t0);
        [player setSpeed:1];
        [player setLimiter:NO];
        at = t + 2;
        break;
    case 7:
        [self testLog:@"limiter off"];
        [player setLimiter:YES];
        [ud setBool:NO forKey:@"SideBySide"];
        [self applyNowPlayingOptions];
        [nowView setQueueShown:YES];
        at = t + 3;
        break;
    case 8:
        [self shot:@"p-3-queue-alone"];
        [nowView setQueueShown:NO];
        { NSString *k[] = { @"QuickSkip", @"NPVolume", @"NPCodecRating", @"SeekbarStyle", @"SpeedOn", @"PlaybackSpeed", @"SideBySide" };
          int i; for (i = 0; i < 7; i++) [ud removeObjectForKey:k[i]]; }
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* the Leveling Preamp heard at once, mid-song */
- (void)levelTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    NSString *picks[3] = { @"0", @"12", @"6" };
    if (t < at)
        return;
    if (step == 0) {
        at = 6;
        step++;
        return;
    }
    if (step == 1) {
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [self browserTab:SNTabSettings];
        [self settingsAction:@"set:playback" item:[NSDictionary dictionaryWithObject:@"Playback" forKey:@"title"]];
        [self settingsAction:@"set:leveling" item:[NSDictionary dictionaryWithObject:@"Loudness Leveling" forKey:@"title"]];
        at = t + 6;
        step++;
        return;
    }
    if (step <= 4) {
        NSString *v = picks[step - 2];
        [self testLog:[NSString stringWithFormat:@"before preamp %@", v]];
        [self settingsAction:[@"set-pick:LevelingPreamp=" stringByAppendingString:v] item:[NSDictionary dictionaryWithObject:v forKey:@"title"]];
        [self performSelector:@selector(testLog:) withObject:[NSString stringWithFormat:@"1.5 s after preamp %@", v] afterDelay:1.5];
        at = t + 3;
        step++;
        return;
    }
    if (step == 5) {
        [self load:[browser page]];
        at = t + 1.5;
        step++;
        return;
    }
    if (step == 6) {
        [self shot:@"l-1-leveling"];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LevelingPreamp"];
        [player stop];
        [NSApp terminate:nil];
        step++;
    }
}

/* Now Playing's layout at two window sizes, with and without the queue */
- (void)npTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    NSRect f = [window frame];
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [player playURI:[[session client] libraryURIForKey:@"/library/metadata/216993/children"] shuffle:NO startAt:nil];
        [self toggleNowPlaying:nil];
        at = t + 6;
        break;
    case 2:
        [self shot:@"n-1-big"];
        [nowView setQueueShown:YES];
        at = t + 3;
        break;
    case 3:
        [self shot:@"n-2-big-queue"];
        [nowView setQueueShown:NO];
        [window setFrame:NSMakeRect(f.origin.x, NSMaxY(f) - 640, 1000, 640) display:YES];
        at = t + 3;
        break;
    case 4:
        [self shot:@"n-3-small"];
        [nowView setQueueShown:YES];
        at = t + 3;
        break;
    case 5:
        [self shot:@"n-4-small-queue"];
        [window setFrame:f display:YES];
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* Home's first mix played, then a walk around (the 0.13 freeze on the Cube) */
- (void)mixTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 8; break;
    case 1: {
        NSEnumerator *e = [[browser page]->sections objectEnumerator];
        SNSection *x, *mixes = nil;
        BOOL next = NO;
        while ((x = [e nextObject])) {
            if (x->kind == SNSecHeader)
                next = [[x->title lowercaseString] hasPrefix:@"mixes"];
            else if (next && [x->items count]) {
                mixes = x;
                break;
            }
        }
        NSLog(@"TEST mix: %@ (%@, key %@)", [[mixes->items objectAtIndex:0] title], [[mixes->items objectAtIndex:0] typeName],
              [[mixes->items objectAtIndex:0] key]);
        [self browserOpen:[mixes->items objectAtIndex:0] section:mixes];
        at = t + 6;
        break;
    }
    case 2:
        [self testLog:@"mix playing"];
        NSLog(@"TEST mix shuffled: %d", [player shuffled]);
        [self shot:@"m-1-after-click"];
        [self browserTab:SNTabLibrary];
        at = t + 3;
        break;
    case 3:
        [self shot:@"m-2-library"];
        [self toggleNowPlaying:nil];
        at = t + 3;
        break;
    case 4:
        [self testLog:@"now playing"];
        [self shot:@"m-3-nowplaying"];
        [self toggleNowPlaying:nil];
        [self browserTab:SNTabSettings];
        at = t + 3;
        break;
    case 5:
        [self shot:@"m-4-settings"];
        [self browserTab:SNTabHome];
        [self load:[browser page]];
        at = t + 7;
        break;
    case 6:
        NSLog(@"TEST recent plays: %@", [[[[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"RecentPlays"]
                                           objectForKey:[[self section] key]] valueForKey:@"title"] componentsJoinedByString:@"; "]);
        [browser scrollBy:300];
        [self shot:@"m-5-home-recent"];
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

/* README pictures: a few pages with an album playing (SonoraTestGallery = artist,album ratingKeys) */
- (void)galleryTick:(NSTimer *)timer
{
    double t = [NSDate timeIntervalSinceReferenceDate] - testStart;
    static int step = 0;
    static double at = 0;
    NSArray *keys = [[[NSUserDefaults standardUserDefaults] stringForKey:@"SonoraTestGallery"] componentsSeparatedByString:@","];
    NSString *artist = [keys objectAtIndex:0], *album = [keys count] > 1 ? [keys objectAtIndex:1] : nil;
    if (t < at)
        return;
    switch (step++) {
    case 0: at = 6; break;
    case 1:
        [[NSUserDefaults standardUserDefaults] setObject:@"claude-haiku-5-5" forKey:@"SageModel"];   /* tests: Haiku only */
        [player playURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", album]]
                shuffle:NO startAt:nil];
        [self browserTab:SNTabHome];
        at = t + 8;
        break;
    case 2:
        [self shot:@"g-1-home"];
        [self push:[self pageFor:[PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"artist", @"type",
                                   artist, @"ratingKey", [NSString stringWithFormat:@"/library/metadata/%@/children", artist], @"key", nil]]]];
        at = t + 7;
        break;
    case 3:
        [self shot:@"g-2-artist"];
        [self push:[self pageFor:[PKItem itemWithDictionary:[NSDictionary dictionaryWithObjectsAndKeys:@"album", @"type",
                                   album, @"ratingKey", [NSString stringWithFormat:@"/library/metadata/%@/children", album], @"key", nil]]]];
        at = t + 6;
        break;
    case 4:
        [self shot:@"g-3-album"];
        [self browserTab:SNTabLibrary];
        [self push:[SNPage page:@"albums" title:@"Albums" tab:tab]];
        at = t + 8;
        break;
    case 5:
        [self shot:@"g-4-library"];
        [self browserTab:SNTabHome];
        [self openMixBuilder:PKTypeArtist];
        at = t + 8;
        break;
    case 6:
        [self shot:@"g-5-mixbuilder"];
        [self toggleNowPlaying:nil];
        at = t + 5;
        break;
    case 7:
        [self shot:@"g-6-nowplaying"];
        [self toggleNowPlaying:nil];
        [self browserTab:SNTabSettings];
        [self settingsAction:@"set:playback" item:[NSDictionary dictionaryWithObject:@"Playback" forKey:@"title"]];
        [self settingsAction:@"set:eq" item:[NSDictionary dictionaryWithObject:@"Equalizer" forKey:@"title"]];
        [self settingsAction:@"set-preset:7" item:[NSDictionary dictionaryWithObject:@"Rock" forKey:@"title"]];
        at = t + 3;
        break;
    case 8:
        [self shot:@"g-7-equalizer"];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"EQOn"];
        [player setEqualizer:NO gains:nil preamp:0];
        [self browserTab:SNTabSearch];
        [self openSage];
        [searchField setStringValue:@"upbeat pop punk for a summer road trip"];
        [self searchChanged:nil];
        at = t + 3;
        break;
    case 9:
        if ([browser page]->loading && t < 100) {
            step--;
            at = t + 1;
            break;
        }
        at = t + 3;
        break;
    case 10:
        [self shot:@"g-8-sage"];
        [player stop];
        [NSApp terminate:nil];
        break;
    }
}

- (void)startTestIfAsked
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    SEL tick = [ud stringForKey:@"SonoraTestJump"] ? @selector(jumpTick:) :
               [ud stringForKey:@"SonoraTestMenus"] ? @selector(menusTick:) :
               [ud stringForKey:@"SonoraTestQuality"] ? @selector(qualityTick:) :
               [ud stringForKey:@"SonoraTestLook"] ? @selector(lookTick:) :
               [ud stringForKey:@"SonoraTestPlayer"] ? @selector(playerTick:) :
               [ud stringForKey:@"SonoraTestLevel"] ? @selector(levelTick:) :
               [ud stringForKey:@"SonoraTestNP"] ? @selector(npTick:) :
               [ud stringForKey:@"SonoraTestMix"] ? @selector(mixTick:) :
               [ud stringForKey:@"SonoraTestGallery"] ? @selector(galleryTick:) :
               [ud stringForKey:@"SonoraTestSaver"] ? @selector(saverTick:) :
               [ud stringForKey:@"SonoraTestNav"] ? @selector(navTick:) :
               [ud stringForKey:@"SonoraTestAlbum"] ? @selector(testTick:) : NULL;
    if (!tick)
        return;
    testStart = [NSDate timeIntervalSinceReferenceDate];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:tick userInfo:nil repeats:YES];
}

/* ---- session ---- */

- (void)sessionReady:(SNSession *)s
{
    if (offline && ![[NSUserDefaults standardUserDefaults] boolForKey:@"OfflineMode"])
        [self setOffline:NO];                           /* the server's back */
    [self endPinSheet];
    [self hideSplash];
    [cache setClient:[s client]];
    [self applyQuality];                                /* home or away may have changed */
    [player setClient:[s client]];
    [[SNArt shared] setClient:[s client]];
    [window makeKeyAndOrderFront:nil];
    [browser setStatus:[NSString stringWithFormat:@"Connected to %@", [s serverName]]];
    [NSThread detachNewThreadSelector:@selector(loadSectionsThread) toTarget:self withObject:nil];
    [self startTestIfAsked];
}

/* ---- app ---- */

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    NSString *caches = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                        stringByAppendingPathComponent:BUNDLE_ID];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
                          [NSNumber numberWithBool:YES], @"LoudnessLeveling",
                          [NSNumber numberWithInt:5], @"Crossfade",
                          [NSNumber numberWithBool:YES], @"SweetFades",
                          [NSNumber numberWithBool:YES], @"SyncRecentPlays",
                          [NSNumber numberWithBool:YES], @"CodecBadges",
                          [NSNumber numberWithBool:YES], @"Limiter",
                          [NSNumber numberWithBool:YES], @"AllPlaylists",
                          [NSNumber numberWithBool:YES], @"ShowPopularTracks",
                          [NSNumber numberWithBool:YES], @"RefreshDownloads",
                          [NSNumber numberWithBool:YES], @"CompleteDownloads",
                          [NSNumber numberWithBool:YES], @"Watchdog",
                          [NSNumber numberWithLongLong:2LL << 30], @"CacheBytes", nil]];
    [[SNArt shared] setDirectory:[caches stringByAppendingPathComponent:@"Art"]];
    [self buildMenus];
    [self buildWindow];
    [self buildPinPanel];
    [self showSplash];

    session = [[SNSession alloc] initWithService:BUNDLE_ID version:VERSION delegate:self];
    cache = [[SNCache alloc] initWithDirectory:[caches stringByAppendingPathComponent:@"Audio"]
                                      capBytes:[[ud objectForKey:@"CacheBytes"] longLongValue]
                                        client:[session client]];
    player = [[SNPlayer alloc] initWithClient:[session client] cache:cache delegate:self];
    leveling = [ud boolForKey:@"LoudnessLeveling"];
    [self applySettingsAtLaunch];
    {   /* Sparkle: scheduled update checks (it asks once whether to); not in test runs */
        NSEnumerator *e = [[[ud dictionaryRepresentation] allKeys] objectEnumerator];
        NSString *k;
        BOOL testing = NO;
        while ((k = [e nextObject]))
            if ([k hasPrefix:@"SonoraTest"])
                testing = YES;
        if (!testing)
            [SUUpdater sharedUpdater];
    }
    [player setCrossfade:[ud integerForKey:@"Crossfade"]];
    [player setSweetFades:[ud boolForKey:@"SweetFades"]];
    [player setVolume:[ud objectForKey:@"Volume"] ? [ud floatForKey:@"Volume"] : 1.0f];
    [nowView setVolume:[ud objectForKey:@"Volume"] ? [ud floatForKey:@"Volume"] : 1.0f];
    srandom((unsigned)time(NULL));
    offline = [ud boolForKey:@"OfflineMode"];
    djName = [[ud stringForKey:@"GuestDJ"] copy];
    if (djName && !djFor(djName)) {
        [djName release];
        djName = nil;
    }
    [nowView setDJ:djName ? djFor(djName)->name : nil line:nil];
    downloads = [[SNDownloads alloc] initWithDirectory:
                 [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                  stringByAppendingPathComponent:@"Sonora/Downloads"] delegate:self];
    [self applyLocalFiles];
    [self layoutMain];
    [self showTab:SNTabHome];
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(woke:)
                                                            name:@"com.apple.screensaver.didstop" object:nil];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(woke:)
                                                               name:NSWorkspaceDidWakeNotification object:nil];
    /* while the screen saver runs or the Mac sleeps, nothing of Sonora is seen: stop
     * drawing (the saver's OpenGL and ours on one graphics card can hang it) */
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(rest:)
                                                            name:@"com.apple.screensaver.didstart" object:nil];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(rest:)
                                                               name:NSWorkspaceWillSleepNotification object:nil];
    /* (and if "it's over" never comes: coming back to Sonora draws again) */
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(wokeIfResting:)
                                                 name:NSApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(wokeIfResting:)
                                                 name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(widgetControl:)
                                                            name:@"io.github.cmstuberg.Sonora.control" object:nil];
    {   /* covers left from the last run */
        NSEnumerator *e = [[[NSFileManager defaultManager] directoryContentsAtPath:[self widgetDir]] objectEnumerator];
        NSString *f;
        while ((f = [e nextObject]))
            if ([f hasPrefix:@"art-"])
                [[NSFileManager defaultManager] removeFileAtPath:[[self widgetDir] stringByAppendingPathComponent:f] handler:nil];
    }
    [self writeWidgetState];

    if ([session hasAccount])
        [session connect];
    else
        [session signIn];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible
{
    [window makeKeyAndOrderFront:nil];
    return NO;
}

- (void)applicationWillTerminate:(NSNotification *)n
{
    [player stop];
    stoppedByUser = YES;
    [self writeWidgetState];                            /* the widget: nothing playing */
}
@end
