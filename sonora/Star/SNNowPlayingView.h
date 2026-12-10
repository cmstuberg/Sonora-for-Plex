/* SNNowPlayingView: the full Now Playing screen (Star build, Core Animation).
 *
 * Sonora's horizontal layout with Plexamp's controls: art (with a soft reflection) on
 * the left; on the right artist, title, album (year), a line with codec / rating stars /
 * rate, the waveform seek bar (played part in the album's accent colour, times either
 * side), shuffle / previous / play (in a tinted circle) / next / repeat, volume, and a
 * row with More, Queue and the collapse chevron. The blurred backdrop crossfades when
 * the album changes. Nothing here touches the audio thread: a busy GPU drops frames,
 * never samples.
 *
 * The Queue button folds the player into a column on the left (art, waveform, text,
 * controls, as Plexamp does) and lists the queue on the backdrop to the right, in three
 * tabs: Back To (played, most recent first), Up Next, and Related (sonically similar
 * tracks). The list is layers too, a small pool of rows reused as it scrolls.
 *
 * SNNowBar is the slim bar along the bottom of the window, tinted from the same
 * backdrop. Clicking its art or title opens the full screen; it's hidden while the full
 * screen is up.
 */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "SNPlayer.h"

@protocol SNTransportTarget
- (void)playPause:(id)sender;
- (void)next:(id)sender;
- (void)previous:(id)sender;
- (void)seekToFraction:(double)f;
- (void)toggleNowPlaying:(id)sender;
- (void)toggleShuffleButton:(id)sender;
- (void)toggleRepeatButton:(id)sender;
- (void)rateCurrent:(int)rating;              /* 0-10, -1 clears */
- (void)setVolumeLevel:(float)v;              /* 0..1 */
- (void)toggleQueuePanel:(id)sender;
- (void)showMoreMenu:(NSEvent *)e;
- (void)showDJMenu:(NSEvent *)e;
- (void)skipBy:(double)seconds;                 /* the skip buttons (Quick Skip, long tracks) */
/* the queue list: tab 0 Back To, 1 Up Next, 2 Related */
- (void)queueTrackActivated:(PKTrack *)t tab:(int)tab;           /* double-click */
- (void)queueTrackMenu:(PKTrack *)t tab:(int)tab event:(NSEvent *)e;
- (void)relatedWanted;                                           /* Related shown, none loaded */
@end

#define SN_MAXROWS 40
typedef struct {
    CALayer     *box, *thumb, *stars, *dots;
    CATextLayer *title, *sub;
    PKTrack     *track;                 /* not retained: the list's arrays hold it */
} SNRow;

/* A scroll bar in layers, for a one-button mouse with no wheel: drag the knob, or click
 * the track to move a page. Vertical (offset 0 at the top) or horizontal (0 at the left).
 * Coordinates are the parent layer's. */
@interface SNScroller : NSObject {
    CALayer *track, *knob;
    BOOL     vertical, dragging;
    CGRect   frame;
    float    total, visible, offset, grab;
}
- (id)initVertical:(BOOL)v in:(CALayer *)parent;
- (void)setFrame:(CGRect)f total:(float)t visible:(float)v offset:(float)o;
- (BOOL)active;                           /* shown: more than fits */
- (BOOL)hit:(CGPoint)p;                   /* on the bar (with some slop) */
- (float)mouseDown:(CGPoint)p;            /* the new offset: a page further, or the same on the knob */
- (float)mouseDragged:(CGPoint)p;         /* the new offset while the knob is dragged */
- (BOOL)dragging;
- (void)mouseUp;
@end

/* the knob's rectangle in a bar's frame (shared with bars drawn in other layers) */
CGRect SNKnobRect(CGRect frame, BOOL vertical, float total, float visible, float offset);

@interface SNWaveLayer : CALayer {
    float    levels[256];
    int      nlevels;
    double   progress;              /* 0..1 */
    BOOL     thin;                  /* the bar's one-line version */
    BOOL     plain;                 /* Seekbar Style: Plain (a bar, not the waveform) */
    CGColorRef accent;
}
- (void)setLevels:(NSArray *)dbValues;
- (void)setProgress:(double)p;
- (void)setThin:(BOOL)yn;
- (void)setPlain:(BOOL)yn;
- (void)setAccent:(NSColor *)c;
@end

@interface SNNowPlayingView : NSView {
    id          target;
    CALayer    *backdrop, *shade, *art, *reflection, *artShadow;
    CATextLayer *artist, *title, *album, *codec, *rate, *elapsed, *total;
    CALayer    *stars[5];
    SNWaveLayer *wave;
    CALayer    *shuffleBtn, *prevBtn, *playCircle, *playBtn, *nextBtn, *repeatBtn;
    CALayer    *speaker, *volTrack, *volFill, *volKnob;
    CALayer    *moreBtn, *queueBtn, *closeBtn, *djBtn;
    CALayer    *backBtn, *fwdBtn;       /* skip back / forward (shown when wanted) */
    BOOL        hideCodec, hideVolume, hideYear, skipShown, queueAlone;   /* queueAlone: Side by Side off */
    int         skipBack, skipFwd;
    CATextLayer *djLine;                /* the guest DJ, and what it says */
    NSString   *artThumb;
    NSImage    *playImg, *pauseImg, *starOn, *starOff, *starHalf;
    BOOL        playing, shuffleOn, repeatOn, draggingVolume;
    int         rating;
    float       volume;
    NSColor    *accent;
    /* the queue */
    BOOL        queueShown, relatedLoaded;
    int         tab, nrows;
    float       scroll;
    NSArray    *queueItems, *related;
    int         queueCurrent;
    CALayer    *queueHilite, *listClip, *tabLine, *tabRule;
    CATextLayer *tabs[3], *listNote;
    SNRow       rows[SN_MAXROWS];
    CGImageRef  rowStars[11];
    NSRect      listRect;
    SNScroller *listBar;
}
- (id)initWithFrame:(NSRect)f target:(id)t;
- (void)showTrack:(PKTrack *)t;
- (void)showStatus:(const sa_status *)st duration:(double)d;
- (void)setLevels:(NSArray *)levels;
- (void)setShuffle:(BOOL)s repeat:(BOOL)r;
- (void)setRating:(int)r;
- (void)setVolume:(float)v;
- (void)setQueue:(NSArray *)items current:(int)index;   /* the player's items */
- (void)setRelated:(NSArray *)tracks;                   /* nil: not loaded yet */
- (void)setQueueShown:(BOOL)yn;                         /* animated */
- (BOOL)queueShown;
- (void)setQueueTab:(int)t;
- (void)setDJ:(NSString *)name line:(NSString *)line;   /* nil name: no DJ */
- (void)refreshArt;
/* Settings > Experience > Player: codecRating, volume, year, plainSeek (NSNumber BOOLs);
 * skip (BOOL: show the skip buttons), back, forward (seconds) */
- (void)setOptions:(NSDictionary *)o;
- (int)artPixelWidth;                  /* tests: the cover as shown */                                     /* after the screen saver or sleep */
- (int)queueTab;
@end

@interface SNNowBar : NSView {
    id           target;
    CALayer     *backdrop, *shade, *art;
    CATextLayer *title, *detail, *time;
    SNWaveLayer *line;
    CALayer     *prevBtn, *playBtn, *nextBtn;
    NSString    *artThumb;
    NSImage     *playImg, *pauseImg;
}
- (id)initWithFrame:(NSRect)f target:(id)t;
- (void)showTrack:(PKTrack *)t;
- (void)showStatus:(const sa_status *)st duration:(double)d;
- (void)refreshArt;
@end

/* On 10.5 a window of layer-hosting views only shows layer changes when AppKit redraws
 * something in it: after changing layers, ask for the area to be redrawn (the parent is
 * an ordinary layer-backed view; redrawing it flushes the layers above it). */
void SNKick(NSView *v);

/* Settings > Experience > Appearance: what's behind the pages and the player */
enum { SNBackdropBlur, SNBackdropPlain, SNBackdropBlack };
void SNSetBackdropMode(int mode);
/* the colour when nothing's playing (and always, when preferred); NULL: none */
void SNSetBackdropColor(NSColor *c, BOOL always);
/* the backdrop layer for a cover's backdrop image, as the mode says */
void SNApplyBackdrop(CALayer *l, NSImage *img);

/* A window without a title bar: dragging an empty spot moves it. Call from mouseDown:;
 * returns YES if it moved (NO: it was a click; the event's been used up either way). */
BOOL SNDragWindow(NSView *v, NSEvent *e);

/* drawn glyphs, white on transparent */
NSImage *SNGlyph(NSString *name, float size);
CGImageRef SNCGImage(NSImage *img);
