#include <stdio.h>
#include <stdlib.h>
#import "SNPlayer.h"
#include <CoreAudio/CoreAudio.h>
#include "SADSP.h"
#import "SNCache.h"

#include <math.h>

#define WINDOW        @"400"      /* queue items fetched around the playing one */
#define REPORT_EVERY  10.0        /* seconds between now-playing reports */

static NSString *itemID(PKItem *t) { return [t string:@"playQueueItemID"]; }

/* a song's place in a queue, which a refreshed copy of the queue keeps (a song played from
 * downloads has none: its ratingKey and its place in that list) */
static NSString *songID(PKTrack *t)
{
    NSString *q = itemID(t);
    return q ? q : [NSString stringWithFormat:@"%@#%p", [t ratingKey], t];
}

@interface SNPlayer (Private)
- (void)tick:(NSTimer *)t;
- (void)adoptAndPlay:(NSDictionary *)mc;
- (void)adoptEdited:(NSDictionary *)mc;
@end

@implementation SNPlayer

- (id)initWithClient:(PKClient *)c cache:(SNCache *)k delegate:(id)d
{
    if ((self = [super init])) {
        char err[256];
        client = [c retain];
        cache = [k retain];
        delegate = d;
        engineItems = [[NSMutableArray alloc] init];
        items = [[NSArray alloc] init];
        current = -1;
        leveling = YES;
        engine = sa_engine_create(0, 0, err, sizeof err);
        if (!engine)
            NSLog(@"Sonora: audio engine: %s", err);
        timer = [[NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(tick:)
                                                userInfo:nil repeats:YES] retain];
        [[NSRunLoop currentRunLoop] addTimer:timer forMode:@"NSEventTrackingRunLoopMode"];   /* AppKit's names; Foundation-only here */
        [[NSRunLoop currentRunLoop] addTimer:timer forMode:@"NSModalPanelRunLoopMode"];
    }
    return self;
}

- (void)dealloc
{
    [timer invalidate];
    [timer release];
    sa_engine_destroy(engine);
    [client release];
    [cache release];
    [engineItems release];
    [items release];
    [queueID release];
    [lastState release];
    [super dealloc];
}

- (void)setClient:(PKClient *)c { [client autorelease]; client = [c retain]; }
- (NSArray *)items { return items; }
- (const sa_status *)status { return &status; }
- (BOOL)isPlaying { return status.state == SA_PLAYING; }
- (BOOL)leveling { return leveling; }
- (BOOL)shuffled { return shuffled; }
- (BOOL)repeatAll { return repeatAll; }
- (void)setRepeatAll:(BOOL)yn { repeatAll = yn; }

- (PKTrack *)currentTrack
{
    return current >= 0 && current < (int)[engineItems count] ? [engineItems objectAtIndex:current] : nil;
}

- (int)currentItemIndex
{
    NSString *want = itemID([self currentTrack]);
    int i;
    for (i = 0; want && i < (int)[items count]; i++)
        if ([want isEqual:itemID([items objectAtIndex:i])])
            return i;
    return -1;
}

/* ---- server calls on worker threads ---- */

- (void)inBackground:(SEL)sel with:(id)arg
{
    [NSThread detachNewThreadSelector:sel toTarget:self withObject:arg];
}

- (void)reportError:(NSString *)msg
{
    [delegate player:self error:msg];
}

/* GET the whole queue around `center` and hand it to the main thread. */
- (void)fetchQueue:(NSString *)qid center:(NSString *)center restart:(BOOL)restart
{
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                              @"1", @"includeLoudnessRamps", WINDOW, @"window", nil];
    NSDictionary *mc;
    if (center)
        [q setObject:center forKey:@"center"];
    mc = [client request:@"GET" path:[NSString stringWithFormat:@"/playQueues/%@", qid] query:q];
    if (!mc) {
        [self performSelectorOnMainThread:@selector(reportError:)
                               withObject:[NSString stringWithFormat:@"Couldn't load the queue: %@", [client lastError]]
                            waitUntilDone:NO];
        return;
    }
    [self performSelectorOnMainThread:restart ? @selector(adoptAndPlay:) : @selector(adoptEdited:)
                           withObject:mc waitUntilDone:NO];
}

- (void)createThread:(NSDictionary *)args
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *start = [args objectForKey:@"start"];
    NSDictionary *pq = [client createPlayQueue:[args objectForKey:@"uri"]
                                       shuffle:[[args objectForKey:@"shuffle"] boolValue]
                                       startAt:start];
    id qid = [pq objectForKey:@"playQueueID"];
    if (!qid)
        [self performSelectorOnMainThread:@selector(reportError:)
                               withObject:[NSString stringWithFormat:@"Couldn't start playback: %@", [client lastError]]
                            waitUntilDone:NO];
    else
        [self fetchQueue:[qid description] center:[[pq objectForKey:@"playQueueSelectedItemID"] description] restart:YES];
    [pool release];
}

/* args: method, path, query -> then refetch the queue (keeping what's playing) */
- (void)editThread:(NSDictionary *)args
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *mc = [client request:[args objectForKey:@"method"] path:[args objectForKey:@"path"]
                                 query:[args objectForKey:@"query"]];
    if (!mc)
        [self performSelectorOnMainThread:@selector(reportError:)
                               withObject:[NSString stringWithFormat:@"The queue change didn't work: %@", [client lastError]]
                            waitUntilDone:NO];
    else
        [self fetchQueue:[args objectForKey:@"queue"] center:[args objectForKey:@"center"] restart:NO];
    [pool release];
}

- (void)edit:(NSString *)method path:(NSString *)path query:(NSDictionary *)q
{
    if (!queueID)
        return;
    [self inBackground:@selector(editThread:) with:[NSDictionary dictionaryWithObjectsAndKeys:
        method, @"method", path, @"path", q ? q : [NSDictionary dictionary], @"query",
        queueID, @"queue", itemID([self currentTrack]) ? itemID([self currentTrack]) : @"", @"center", nil]];
}

- (void)reportThread:(NSDictionary *)args
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [client reportTimeline:[args objectForKey:@"track"] state:[args objectForKey:@"state"]
                      time:[[args objectForKey:@"time"] doubleValue] queueID:[args objectForKey:@"queue"]
              queueVersion:[[args objectForKey:@"version"] intValue] itemID:itemID([args objectForKey:@"track"])];
    [pool release];
}

- (void)report:(NSString *)state track:(PKTrack *)t time:(double)pos
{
    if (!t || !queueID)
        return;
    lastReport = [NSDate timeIntervalSinceReferenceDate];
    [lastState autorelease];
    lastState = [state copy];
    [self inBackground:@selector(reportThread:) with:[NSDictionary dictionaryWithObjectsAndKeys:
        t, @"track", state, @"state", [NSNumber numberWithDouble:pos], @"time", queueID, @"queue",
        [NSNumber numberWithInt:queueVersion], @"version", nil]];
}

/* ---- the engine side (main thread) ---- */

static BOOL sameAlbum(PKItem *a, PKItem *b)
{
    NSString *x = [a string:@"parentRatingKey"], *y = [b string:@"parentRatingKey"];
    return x && y && [x isEqual:y];
}

/* How long a ramp stays quiet: the latest time at which it's still at or below the
 * threshold ("dB seconds;" pairs, rising). */
static double quietFor(NSString *ramp, double thresholdDb)
{
    NSEnumerator *e = [[ramp componentsSeparatedByString:@";"] objectEnumerator];
    NSString *pair;
    double t = 0;
    while ((pair = [e nextObject])) {
        double db, sec;
        if (sscanf([pair UTF8String], "%lf %lf", &db, &sec) == 2 && db <= thresholdDb && sec > t)
            t = sec;
    }
    return t;
}

/* Sweet fade: overlap the outgoing song's own fade-out and the next one's quiet start,
 * at least a second, at most the crossfade length. Without ramps: the whole length. */
static double sweetFade(PKTrack *from, PKTrack *to, double maxSecs)
{
    double t;
    if (![from endRamp] && ![to startRamp])
        return 0;
    t = quietFor([from endRamp], -10) + quietFor([to startRamp], -10);
    return t < 1 ? 1 : (t > maxSecs ? maxSecs : t);
}

/* Append items[from..] to the engine, with leveling gains and downloads. */
- (void)appendFrom:(int)from
{
    int i, n = (int)[items count];
    for (i = from; i < n; i++) {
        PKTrack *t = [items objectAtIndex:i];
        SNDownload *d;
        sa_track st;
        BOOL album;
        if (![t isKindOfClass:[PKTrack class]] || !(d = [cache downloadForTrack:t]))
            continue;
        album = (i > 0 && sameAlbum(t, [items objectAtIndex:i - 1])) ||
                (i + 1 < n && sameAlbum(t, [items objectAtIndex:i + 1]));
        memset(&st, 0, sizeof st);
        st.path = [[d path] fileSystemRepresentation];
        st.source = [d source];
        st.id = (long)[engineItems count];
        st.gain_db = [t hasLoudness] ? (album ? [t albumGain] : [t gain]) : SA_NO_GAIN;
        st.peak = [t hasLoudness] ? (album ? [t albumPeak] : [t peak]) : 0;
        /* crossfade into it, unless it follows a track of its own album (albums stay gapless) */
        st.fade_in = [engineItems count] && !sameAlbum(t, [engineItems lastObject]);
        if (st.fade_in && sweetFades && crossfade > 0)
            st.fade_seconds = sweetFade([engineItems lastObject], t, crossfade);
        sa_engine_append(engine, &st);
        [engineItems addObject:t];
    }
}

- (void)prioritizeDownloads
{
    NSMutableArray *want = [NSMutableArray array];
    int i;
    for (i = current < 0 ? 0 : current; i < (int)[engineItems count] && [want count] < 3; i++) {
        SNDownload *d = [cache downloadForTrack:[engineItems objectAtIndex:i]];
        if (d)
            [want addObject:d];
    }
    [cache prioritize:want];
}

- (void)takeQueue:(NSDictionary *)mc
{
    [items release];
    items = [[PKItem itemsFromContainer:mc] retain];
    [queueID release];
    queueID = [[[mc objectForKey:@"playQueueID"] description] copy];
    queueVersion = [[mc objectForKey:@"playQueueVersion"] intValue];
    shuffled = [[mc objectForKey:@"playQueueShuffled"] intValue] != 0;
}

- (void)adoptAndPlay:(NSDictionary *)mc
{
    NSString *sel = [[mc objectForKey:@"playQueueSelectedItemID"] description];
    int i, start = 0;
    [self takeQueue:mc];
    sa_engine_clear(engine);
    [engineItems removeAllObjects];
    [self appendFrom:0];
    for (i = 0; sel && i < (int)[engineItems count]; i++)
        if ([sel isEqual:itemID([engineItems objectAtIndex:i])])
            start = i;
    current = start;
    [self prioritizeDownloads];
    sa_engine_play_index(engine, start, 0);
    [delegate playerQueueChanged:self];
}

/* After an edit: keep the playing track, replace everything after it. */
- (void)adoptEdited:(NSDictionary *)mc
{
    NSString *cur = itemID([self currentTrack]);
    int i, pos = -1;
    [self takeQueue:mc];
    for (i = 0; cur && i < (int)[items count]; i++)
        if ([cur isEqual:itemID([items objectAtIndex:i])])
            pos = i;
    if (current >= 0) {
        sa_engine_truncate(engine, current);
        if ((int)[engineItems count] > current + 1)
            [engineItems removeObjectsInRange:NSMakeRange(current + 1, [engineItems count] - current - 1)];
    }
    /* the playing track was removed from the queue: carry on after where it was */
    [self appendFrom:pos >= 0 ? pos + 1 : (current >= 0 ? current : 0)];
    [self prioritizeDownloads];
    [delegate playerQueueChanged:self];
}

/* ---- public ---- */

- (void)playURI:(NSString *)uri shuffle:(BOOL)shuffle startAt:(PKTrack *)track
{
    NSMutableDictionary *a = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                              uri, @"uri", [NSNumber numberWithBool:shuffle], @"shuffle", nil];
    PKTrack *was = [self currentTrack];
    if (was && status.state == SA_PLAYING)
        [self report:@"stopped" track:was time:status.position];
    if ([track ratingKey])
        [a setObject:[track ratingKey] forKey:@"start"];
    [self inBackground:@selector(createThread:) with:a];
}

- (void)playLocalTracks:(NSArray *)tracks shuffle:(BOOL)shuffle startAt:(int)index
{
    NSMutableArray *its = [NSMutableArray arrayWithArray:tracks];
    int i, n = (int)[its count];
    if (!n)
        return;
    if (shuffle)
        for (i = n - 1; i > 0; i--)
            [its exchangeObjectAtIndex:i withObjectAtIndex:random() % (i + 1)];
    [items release];
    items = [its retain];
    [queueID release];
    queueID = nil;
    shuffled = shuffle;
    sa_engine_clear(engine);
    [engineItems removeAllObjects];
    [self appendFrom:0];
    current = shuffle || index < 0 || index >= (int)[engineItems count] ? 0 : index;
    [self prioritizeDownloads];
    sa_engine_play_index(engine, current, 0);
    [delegate playerQueueChanged:self];
}

- (BOOL)isLocal { return !queueID && [items count] > 0; }

- (void)playNextURI:(NSString *)uri
{
    NSString *cur = itemID([self currentTrack]);
    if (!queueID) {
        [self playURI:uri shuffle:NO startAt:nil];
        return;
    }
    [self edit:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@", queueID]
         query:cur ? [NSDictionary dictionaryWithObjectsAndKeys:uri, @"uri", cur, @"after", nil]
                   : [NSDictionary dictionaryWithObjectsAndKeys:uri, @"uri", @"1", @"next", nil]];
}

- (void)addUpNextURI:(NSString *)uri
{
    if (!queueID) {
        [self playURI:uri shuffle:NO startAt:nil];
        return;
    }
    [self edit:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@", queueID]
         query:[NSDictionary dictionaryWithObjectsAndKeys:uri, @"uri", @"1", @"next", nil]];
}

- (void)addURI:(NSString *)uri
{
    if (!queueID) {
        [self playURI:uri shuffle:NO startAt:nil];
        return;
    }
    [self edit:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@", queueID]
         query:[NSDictionary dictionaryWithObject:uri forKey:@"uri"]];
}

- (void)removeItemAtIndex:(int)i
{
    if (i < 0 || i >= (int)[items count])
        return;
    [self edit:@"DELETE" path:[NSString stringWithFormat:@"/playQueues/%@/items/%@", queueID,
                               itemID([items objectAtIndex:i])] query:nil];
}

- (void)moveItemAtIndex:(int)from toIndex:(int)to
{
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    if (from < 0 || from >= (int)[items count] || to == from)
        return;
    /* the server wants "after which item"; none = to the top */
    if (to > 0) {
        int after = to > from ? to : to - 1;
        if (after >= (int)[items count])
            after = (int)[items count] - 1;
        if (after >= 0)
            [q setObject:itemID([items objectAtIndex:after]) forKey:@"after"];
    }
    [self edit:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@/items/%@/move", queueID,
                            itemID([items objectAtIndex:from])] query:q];
}

- (void)playItemAtIndex:(int)i
{
    NSString *want;
    int k;
    if (i < 0 || i >= (int)[items count])
        return;
    want = itemID([items objectAtIndex:i]);
    for (k = 0; k < (int)[engineItems count]; k++)
        if ([want isEqual:itemID([engineItems objectAtIndex:k])]) {
            [self report:@"stopped" track:[self currentTrack] time:status.position];
            current = k;
            [self prioritizeDownloads];
            sa_engine_play_index(engine, k, 0);
            return;
        }
    /* not in the engine's order (earlier than an edit): rebuild from the queue */
    {
        sa_engine_clear(engine);
        [engineItems removeAllObjects];
        [self appendFrom:0];
        current = i;
        [self prioritizeDownloads];
        sa_engine_play_index(engine, i, 0);
    }
}

- (void)setShuffle:(BOOL)yn
{
    [self edit:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@/%@", queueID, yn ? @"shuffle" : @"unshuffle"]
         query:nil];
}

- (void)playPause
{
    if (status.state == SA_PLAYING) {
        sa_engine_pause(engine);
        [self report:@"paused" track:[self currentTrack] time:status.position];
    } else if (status.state == SA_PAUSED) {
        sa_engine_resume(engine);
        [self report:@"playing" track:[self currentTrack] time:status.position];
    } else if ([engineItems count]) {
        sa_engine_play_index(engine, current >= 0 && status.state != SA_ENDED ? current : 0, 0);
    }
    [self tick:nil];
}

- (void)next
{
    [self report:@"stopped" track:[self currentTrack] time:status.position];
    if (current + 1 < (int)[engineItems count])
        sa_engine_next(engine);
}

- (void)previous
{
    sa_engine_previous(engine);
}

- (void)stop
{
    [self report:@"stopped" track:[self currentTrack] time:status.position];
    sa_engine_stop(engine);
    [self tick:nil];
}

- (void)seekTo:(double)seconds
{
    sa_engine_seek(engine, seconds);
    [self report:status.state == SA_PAUSED ? @"paused" : @"playing" track:[self currentTrack] time:seconds];
}

- (void)setSweetFades:(BOOL)on { sweetFades = on; }

- (void)setCrossfade:(double)seconds
{
    crossfade = seconds;
    if (engine)
        sa_engine_set_crossfade(engine, seconds);
}

- (void)setVolume:(float)v
{
    if (engine)
        sa_engine_set_volume(engine, v);
}

- (void)setEqualizer:(BOOL)on gains:(NSArray *)db preamp:(float)pre
{
    float g[SA_EQ_BANDS];
    int i;
    for (i = 0; i < SA_EQ_BANDS; i++)
        g[i] = i < (int)[db count] ? [[db objectAtIndex:i] floatValue] : 0;
    if (engine)
        sa_engine_set_eq(engine, on, g, pre);
}

static NSString *deviceString(AudioDeviceID d, AudioDevicePropertyID prop)
{
    CFStringRef s = NULL;
    UInt32 sz = sizeof s;
    if (AudioDeviceGetProperty(d, 0, false, prop, &sz, &s) || !s)
        return nil;
    return [(NSString *)s autorelease];
}

+ (NSArray *)outputDevices
{
    NSMutableArray *out = [NSMutableArray array];
    UInt32 sz = 0;
    AudioDeviceID *ids;
    int i, n;
    if (AudioHardwareGetPropertyInfo(kAudioHardwarePropertyDevices, &sz, NULL) || !sz)
        return out;
    ids = malloc(sz);
    n = (int)(sz / sizeof(AudioDeviceID));
    if (!AudioHardwareGetProperty(kAudioHardwarePropertyDevices, &sz, ids))
        for (i = 0; i < n; i++) {
            UInt32 ssz = 0;
            NSString *name, *uid;
            /* outputs only: it has output streams */
            if (AudioDeviceGetPropertyInfo(ids[i], 0, false, kAudioDevicePropertyStreams, &ssz, NULL) || !ssz)
                continue;
            name = deviceString(ids[i], kAudioDevicePropertyDeviceNameCFString);
            uid = deviceString(ids[i], kAudioDevicePropertyDeviceUID);
            if (name && uid)
                [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"name", uid, @"uid", nil]];
        }
    free(ids);
    return out;
}

- (BOOL)setOutputDeviceUID:(NSString *)uid
{
    AudioDeviceID dev = 0;
    char err[128];
    if (!engine)
        return NO;
    if ([uid length]) {
        AudioValueTranslation t;
        CFStringRef u = (CFStringRef)uid;
        UInt32 sz = sizeof t;
        t.mInputData = &u;
        t.mInputDataSize = sizeof u;
        t.mOutputData = &dev;
        t.mOutputDataSize = sizeof dev;
        if (AudioHardwareGetProperty(kAudioHardwarePropertyDeviceForUID, &sz, &t) || !dev)
            dev = 0;
        if (!dev) {
            sa_engine_set_output_device(engine, 0, NULL, 0);
            return NO;
        }
    }
    return sa_engine_set_output_device(engine, dev, err, sizeof err) == 0;
}

- (void)setLimiter:(BOOL)on
{
    if (!engine)
        return;
    sa_engine_set_limiter(engine, on);
    /* the leveling gains depend on it: open the playing song again where it is */
    if ((status.state == SA_PLAYING || status.state == SA_PAUSED) && [self currentTrack])
        sa_engine_seek(engine, status.position);
}

- (void)setSpeed:(double)s
{
    if (!engine || s == speed)
        return;
    speed = s;
    sa_engine_set_speed(engine, s);
    if ((status.state == SA_PLAYING || status.state == SA_PAUSED) && [self currentTrack])
        sa_engine_seek(engine, status.position);
}

- (double)speed { return speed > 0 ? speed : 1; }

- (void)preview:(PKTrack *)t
{
    SNDownload *d;
    sa_track st;
    char err[160];
    double dur = [t duration];
    [self stopPreview];
    if (!t || !(d = [cache downloadForTrack:t]) || !(previewEngine = sa_engine_create(0, 0, err, sizeof err)))
        return;
    previewTrack = [t retain];
    previewResume = status.state == SA_PLAYING;
    if (previewResume && engine)
        sa_engine_pause(engine);
    memset(&st, 0, sizeof st);
    st.path = [[d path] fileSystemRepresentation];
    st.source = [d source];
    st.gain_db = [t hasLoudness] ? [t gain] : SA_NO_GAIN;
    st.peak = [t hasLoudness] ? [t peak] : 0;
    sa_engine_set_leveling(previewEngine, leveling, preamp);
    sa_engine_append(previewEngine, &st);
    [cache prioritize:[NSArray arrayWithObject:d]];
    sa_engine_play_index(previewEngine, 0, dur > 60 ? dur / 2 - 15 : 0);
    [self performSelector:@selector(stopPreview) withObject:nil afterDelay:30];
}

- (void)stopPreview
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(stopPreview) object:nil];
    if (!previewEngine)
        return;
    sa_engine_destroy(previewEngine);
    previewEngine = NULL;
    [previewTrack release];
    previewTrack = nil;
    [self prioritizeDownloads];
    if (previewResume && engine)
        sa_engine_resume(engine);
    previewResume = NO;
}

- (PKTrack *)previewing { return previewTrack; }

- (void)skipBy:(double)seconds
{
    double to = status.position + seconds, d = [[self currentTrack] duration] > 0 ? [[self currentTrack] duration] : status.duration;
    if (to < 0)
        to = 0;
    if (d > 0 && to > d - 1)
        to = d - 1;
    [self seekTo:to];
}

- (void)setLeveling:(BOOL)on preamp:(double)db
{
    BOOL changed = on != leveling || db != preamp;
    leveling = on;
    preamp = db;
    sa_engine_set_leveling(engine, on, db);
    /* a song's gain is set as it's opened (and decoding runs 4 s ahead): open the
     * playing one again where it is, so the change is heard now, not at the next song */
    if (changed && engine && (status.state == SA_PLAYING || status.state == SA_PAUSED) && [self currentTrack])
        sa_engine_seek(engine, status.position);
}

/* ---- the 4 Hz tick: track changes, reports, end of queue ---- */

- (void)tick:(NSTimer *)t
{
    int was = current;
    sa_state before = status.state;
    PKTrack *prev = [self currentTrack];
    double prevDur = [prev duration];

    if (!engine)
        return;
    sa_engine_get_status(engine, &status);
    if (status.index >= 0 && status.index < (int)[engineItems count])
        current = status.index;

    /* a new song: by the song itself, not its place in the queue (a jump in Up Next, or a
     * new queue starting at the same place, sets `current` before this sees it) */
    if (status.state == SA_PLAYING && [self currentTrack] && ![songID([self currentTrack]) isEqual:announced]) {
        /* the last track played to its end: report that, so the server counts the play */
        if (prev && was >= 0 && current == was + 1)
            [self report:@"stopped" track:prev time:prevDur];
        [announced release];
        announced = [songID([self currentTrack]) copy];
        [self report:@"playing" track:[self currentTrack] time:status.position];
        [self prioritizeDownloads];
        [delegate playerTrackChanged:self];
    }
    if (status.state == SA_ENDED && before != SA_ENDED) {
        [self report:@"stopped" track:[self currentTrack] time:[[self currentTrack] duration]];
        if (repeatAll && [engineItems count]) {
            current = 0;
            [self prioritizeDownloads];
            sa_engine_play_index(engine, 0, 0);
        }
    }
    if (status.state == SA_PLAYING && [NSDate timeIntervalSinceReferenceDate] - lastReport >= REPORT_EVERY)
        [self report:@"playing" track:[self currentTrack] time:status.position];
    [delegate playerStateChanged:self];
}
@end
