/* SNBrowserView: the library side of the Star window (Core Animation).
 *
 * A sidebar on the left (the library and server at the top; Home, Library, Search,
 * Downloads, Settings) and a page on the right, drawn on the blurred colours of the
 * page's artist or album (the playing album's when it has none). A page is a list of
 * sections: a hero (picture, name, Play / Shuffle / Radio / More), section headers,
 * rows, tiles, numbered tracks, paragraphs, small print. Plexamp's pages, laid out for
 * a wide window.
 *
 * Only what's on screen has layers: cells are laid out as rectangles, and a small pool
 * of layers per kind is moved onto the ones in view as the page scrolls (the whole page
 * moves as one layer, so scrolling costs the GPU, not the CPU). Art comes from SNArt;
 * round artist pictures are cut on the CPU once (layer masks aren't dependable on 10.5).
 *
 * The controller builds pages (SNPage, SNSection) and answers clicks (SNBrowserTarget).
 */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "PlexKit.h"
#import "SNNowPlayingView.h"      /* SNScroller */

typedef enum {
    SNSecHero,      /* picture, name, buttons; payload: the PKItem */
    SNSecHeader,    /* a section title, detail on the right */
    SNSecList,      /* rows: art, title, subtitle, then a chevron or a menu */
    SNSecGrid,      /* tiles: art over title and subtitle */
    SNSecTracks,    /* track rows: number (or art), title, artist, stars, time, menu */
    SNSecText,      /* a paragraph (bio, review); click to see all of it */
    SNSecFooter,    /* small print on the left, a badge on the right */
    SNSecNote,      /* a note in the middle: loading, nothing found */
    SNSecShelf,     /* one row of tiles that scrolls sideways (cells are SNSecGrid tiles) */
    SNSecHBar,      /* a shelf's scroll bar (made by the view, not the controller) */
    SNSecToolbar,   /* a list's buttons: view and sort, play, shuffle, add; zoom for grids */
    SNSecTags,      /* tag tiles (styles, moods, labels): a colour wash with the name */
    SNSecBanner,    /* About: a picture (payload: NSImage), a name (title), lines (detail) */
    SNSecEQ,        /* the equalizer's sliders; payload: an NSMutableArray of 10 dB NSNumbers */
    SNSecKinds
} SNSecKind;

@interface SNSection : NSObject {
@public
    SNSecKind kind;
    NSString *title, *detail;   /* header: title, right-hand detail. footer: text, badge */
    NSArray  *items;            /* PKItems, or NSDictionaries: title, sub, thumb, glyph, action;
                                 * settings rows also: value (text on the right), toggle (on/off
                                 * switch), checked, avatar (a round picture on the right), button
                                 * (a pill in the middle), dim (not yet: greyed, no chevron) */
    BOOL      round;            /* round pictures (artists) */
    BOOL      roundByType;      /* round only the artists among them (a mixed shelf) */
    BOOL      numbered;         /* tracks: the track number (else the album's art) */
    BOOL      subYear;          /* albums: the year under the title (else the artist) */
    BOOL      chevron;          /* rows lead somewhere (no menu) */
    BOOL      expanded;         /* text: all of it */
    int       maxRows;          /* grid: at most this many rows (0: all) */
    NSString *playKey;          /* tracks: the container to queue (nil: the track's album) */
    NSString *albumArtist;      /* tracks: don't repeat this artist under each title */
    NSSet    *popular;          /* tracks: ratingKeys marked as popular */
    id        payload;          /* hero: the PKItem; text: the NSString */
    NSString *moreKey;          /* header: a ">" opens the whole list (the hub's key) */
    float     hscroll, contentW;/* shelf: how far it's scrolled, how wide its tiles are */
    NSMutableIndexSet *asked;   /* items not here yet (NSNull): the pages of 100 asked for */
}
+ (SNSection *)kind:(SNSecKind)k title:(NSString *)t items:(NSArray *)items;
@end

@interface SNPage : NSObject {
@public
    NSString       *ident;      /* "home", "artist:123" ... */
    NSString       *title;
    NSString       *backdrop;   /* thumb whose colours tint the page; nil: the playing album */
    PKItem         *item;
    NSMutableArray *sections;
    float           scroll;
    int             tab;        /* the sidebar entry it belongs to */
    BOOL            loading;
    unsigned        loadGen;    /* bumped per load: an older load's answer is dropped */
    /* lists (Library): how they're shown and sorted, kept per kind of list */
    NSString       *sortKey;    /* "titleSort", "addedAt" ... */
    BOOL            sortDesc, listView;
    float           zoom;       /* grid tiles at least this wide (0: the default) */
    NSArray        *letters;    /* A-Z rail: NSDictionaries title, index (into alphaSec) */
    NSMutableArray *rules;      /* filter rules (the controller's NSDictionaries) */
    NSMutableArray *picked;     /* mix builder: ratingKeys picked (non-nil: clicks pick) */
    BOOL            matchAny;
    SNSection      *alphaSec;
}
+ (SNPage *)page:(NSString *)ident title:(NSString *)t tab:(int)tab;
- (void)add:(SNSection *)s;
- (void)note:(NSString *)text;  /* replaces the sections with a note */
@end

enum { SNTabHome, SNTabLibrary, SNTabSearch, SNTabDownloads, SNTabSettings, SNTabCount };

@protocol SNBrowserTarget
- (void)browserOpen:(id)item section:(SNSection *)s;                 /* click a tile or row */
- (void)browserPlayTrack:(PKTrack *)t section:(SNSection *)s;        /* double-click a track */
- (void)browserMenu:(id)item section:(SNSection *)s event:(NSEvent *)e;
- (void)browserHero:(NSString *)action page:(SNPage *)p event:(NSEvent *)e;   /* play shuffle radio more */
- (void)browserBack;
- (void)browserTab:(int)tab;
- (void)browserLibraryMenu:(NSEvent *)e;
- (void)browserKey:(NSEvent *)e;                                     /* keys it doesn't use */
- (void)browserMore:(SNSection *)header;                             /* a header's ">" */
- (void)browserWindowButton:(int)which;                              /* no title bar: 0 close 1 minimise 2 zoom */
- (void)browserNeed:(SNSection *)s from:(int)index;                  /* load items index.. (NSNull now) */
- (void)browserToolbar:(NSString *)action page:(SNPage *)p;          /* sort play shuffle add */
- (void)browserZoomed:(SNPage *)p;                                   /* p->zoom changed: keep it */
- (void)browserEQ:(SNSection *)s done:(BOOL)done;
- (void)browserPreview:(PKTrack *)t;                                 /* a track's preview button */                    /* a slider moved (done: let go) */
@end

typedef struct {
    SNSecKind  kind;
    SNSection *sec;               /* not retained: the page holds it */
    int        index;             /* item index within the section */
    CGRect     frame;             /* page coordinates: y from the top */
    float      bx;                /* shelf tiles: x before the shelf is scrolled */
} SNCell;

@interface SNBrowserView : NSView {
    id                   target;
    CALayer             *backdrop, *shade, *sidebar, *sideHilite, *clip, *content, *headerBg, *backBtn;
    CALayer             *lights[3];       /* close, minimise, zoom when there's no title bar */
    SNScroller          *vbar;
    CATextLayer         *libTitle, *libSub, *status, *headerTitle;
    CALayer             *sideIcons[SNTabCount];
    CATextLayer         *sideLabels[SNTabCount];
    int                  tab;
    BOOL                 canGoBack, windowControls, lightsHover, lightsKey;
    NSTrackingArea      *lightsArea;
    float                docH, hgrab;
    int                  hdragCell;       /* the shelf bar being dragged, or -1 */
    int                  zoomCell;        /* the toolbar whose zoom knob is dragged, or -1 */
    int                  eqCell, eqBand;
    BOOL                 oneClick, noRatings, previewButtons;   /* settings: a click plays a track; no stars */
    float                gridScale;       /* settings: Grid Size (1: normal) */  /* the equalizer being dragged (or -1), its band */
    BOOL                 railDrag, queueActive;
    CATextLayer         *rail[40];        /* the A-Z letters */
    SNPage              *page;
    NSString            *defaultBackdrop, *shownBackdrop, *playingKey;
    NSColor             *accent;
    SNCell              *cells;
    int                  ncells, capCells, selected;
    NSMutableDictionary *live;            /* cell index -> layer */
    NSMutableArray      *pools[SNSecKinds];   /* per kind: unused layers */
    NSMutableDictionary *roundCache;      /* "thumb@px" -> CGImage */
}
- (id)initWithFrame:(NSRect)f target:(id)t;
- (void)showPage:(SNPage *)p direction:(int)dir;  /* 1: forward, -1: back, 0: in place */
- (void)pageChanged:(SNPage *)p;                  /* its sections changed */
- (SNPage *)page;
- (void)setTab:(int)i;
- (void)setCanGoBack:(BOOL)yn;
- (void)setLibrary:(NSString *)name server:(NSString *)server;
- (void)setStatus:(NSString *)s;
- (void)setDefaultBackdrop:(NSString *)thumb;     /* the playing album's */
- (void)setPlayingKey:(NSString *)ratingKey;      /* marked in track lists */
- (void)scrollBy:(float)dy;
- (NSRect)headerFieldRect;                        /* for the search field, view coordinates */
- (void)setWindowControls:(BOOL)yn;               /* no title bar: draw the buttons, drag to move */
- (void)shelf:(SNSection *)s scrollTo:(float)x;   /* a shelf's sideways scroll */
- (void)sectionUpdated:(SNSection *)s;            /* items arrived for its placeholders */
- (void)jumpToLetter:(int)i;                      /* the A-Z rail's i-th letter */
- (void)setZoom:(float)z;                         /* grid tiles at least z wide (80-260) */
- (void)setQueueActive:(BOOL)yn;
- (void)setOneClickPlay:(BOOL)yn;
- (void)setPreviewButtons:(BOOL)yn;
- (void)setFontScale:(float)f;                    /* 0.9 small, 1, 1.15 large */
- (void)setShowRatings:(BOOL)yn;
- (void)setGridScale:(float)f;                    /* tiles' default size: 0.8 small, 1, 1.25 large */
- (float)gridScale;
- (void)refreshArt;                               /* after the screen saver or sleep: new textures */                  /* something to add to: Add to Queue works */
@end

/* PKItem helpers the controller shares */
NSString *SNItemThumb(id item);
NSString *SNGenreOf(PKItem *it);
