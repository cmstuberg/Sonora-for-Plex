/* SNPlayer: Plex play queue + SonoraAudio engine + download cache + reporting.
 *
 * The queue lives on the server (POST /playQueues), as Plexamp's does, so radios and
 * mixes can feed it later. The engine mirrors it: everything from the playing track on
 * is appended, gaplessly; queue edits truncate the engine after the playing track and
 * append the server's new order. Loudness leveling uses album gain while neighbouring
 * tracks come from the same album, track gain otherwise.
 *
 * Main thread only (server calls go to worker threads). 10.4-safe.
 */
#import <Foundation/Foundation.h>
#import "PlexKit.h"
#import "SAEngine.h"

@class SNCache, SNPlayer;

@protocol SNPlayerDelegate
- (void)playerQueueChanged:(SNPlayer *)p;            /* items, current index */
- (void)playerTrackChanged:(SNPlayer *)p;            /* a new track started */
- (void)playerStateChanged:(SNPlayer *)p;            /* play/pause/stop, position tick */
- (void)player:(SNPlayer *)p error:(NSString *)message;
@end

@interface SNPlayer : NSObject {
    id              delegate;
    PKClient       *client;
    SNCache        *cache;
    sa_engine      *engine;
    NSString       *queueID;
    int             queueVersion;
    NSArray        *items;           /* PKTracks of the server queue, in order */
    NSMutableArray *engineItems;     /* PKTrack for each engine queue index */
    int             current;         /* index into engineItems now playing, -1 none */
    sa_status       status;
    double          speed;
    NSString       *announced;       /* the song the delegate was last told about (songID) */
    sa_engine      *previewEngine;   /* Preview Buttons: 30 s of another song */
    PKTrack        *previewTrack;
    BOOL            previewResume;
    NSTimer        *timer;
    double          lastReport;
    NSString        *lastState;
    BOOL            leveling, shuffled, repeatAll, sweetFades;
    double          crossfade;
    double          preamp;
}
- (id)initWithClient:(PKClient *)c cache:(SNCache *)k delegate:(id)d;
- (void)setClient:(PKClient *)c;

/* Start playing: uri like libraryURIForKey:@"/library/metadata/<album>/children". */
- (void)playURI:(NSString *)uri shuffle:(BOOL)shuffle startAt:(PKTrack *)track;
/* Offline: play these tracks from files the cache already has (downloads), with no play
 * queue on a server: nothing is reported, and edits (Play Next...) aren't possible. */
- (void)playLocalTracks:(NSArray *)tracks shuffle:(BOOL)shuffle startAt:(int)index;
- (BOOL)isLocal;
- (void)playNextURI:(NSString *)uri;      /* right after the playing track */
- (void)addUpNextURI:(NSString *)uri;     /* after what's already been added to Up Next */
- (void)addURI:(NSString *)uri;           /* at the end */
- (void)removeItemAtIndex:(int)i;                    /* index into -items */
- (void)moveItemAtIndex:(int)from toIndex:(int)to;
- (void)playItemAtIndex:(int)i;
- (void)setShuffle:(BOOL)yn;
- (BOOL)shuffled;
- (void)setRepeatAll:(BOOL)yn;
- (BOOL)repeatAll;

- (void)playPause;
- (void)next;
- (void)previous;
- (void)stop;
- (void)seekTo:(double)seconds;

- (void)setLeveling:(BOOL)on preamp:(double)db;
- (void)setCrossfade:(double)seconds;     /* 0: off; tracks of the same album never fade */
- (void)setSweetFades:(BOOL)on;           /* each fade as long as the songs' own fade-out and quiet start */
- (void)setVolume:(float)v;                         /* 0..1 */
- (BOOL)leveling;
- (void)setEqualizer:(BOOL)on gains:(NSArray *)db preamp:(float)pre;
- (void)setLimiter:(BOOL)on;                        /* heard at once */
- (void)setSpeed:(double)speed;                     /* 0.5-2, pitch kept; heard at once */
- (double)speed;
- (void)skipBy:(double)seconds;                     /* within the playing track */
/* 30 s from the middle of t, the queue paused meanwhile (and carrying on after) */
- (void)preview:(PKTrack *)t;
- (void)stopPreview;
- (PKTrack *)previewing;   /* SA_EQ_BANDS NSNumbers */
/* Core Audio outputs: NSDictionaries name, uid. Choose one by uid (nil: the system's,
 * following it). NO if it won't open (then the system's plays). */
+ (NSArray *)outputDevices;
- (BOOL)setOutputDeviceUID:(NSString *)uid;

- (NSArray *)items;
- (int)currentItemIndex;                             /* index into -items, -1 */
- (PKTrack *)currentTrack;
- (const sa_status *)status;
- (BOOL)isPlaying;
@end
