#import "SNDownloads.h"
#include <sys/stat.h>
#include <unistd.h>

#define IDLE      0
#define HAVE_WORK 1

@interface SNDownloads (Private)
- (void)save;
- (void)changed;
@end

@implementation SNDownloads

- (id)initWithDirectory:(NSString *)d delegate:(id)dl
{
    if ((self = [super init])) {
        NSArray *saved;
        NSEnumerator *e;
        NSDictionary *it;
        dir = [d copy];
        delegate = dl;
        [[NSFileManager defaultManager] createDirectoryAtPath:[dir stringByDeletingLastPathComponent] attributes:nil];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];
        [[NSFileManager defaultManager] createDirectoryAtPath:[dir stringByAppendingPathComponent:@"Files"] attributes:nil];
        items = [[NSMutableArray alloc] init];
        saved = [NSArray arrayWithContentsOfFile:[dir stringByAppendingPathComponent:@"Downloads.plist"]];
        e = [saved objectEnumerator];
        while ((it = [e nextObject])) {
            NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:it];
            NSMutableArray *tracks = [NSMutableArray array];
            NSEnumerator *te = [[it objectForKey:@"tracks"] objectEnumerator];
            NSDictionary *t;
            while ((t = [te nextObject]))
                [tracks addObject:[NSMutableDictionary dictionaryWithDictionary:t]];
            [m setObject:tracks forKey:@"tracks"];
            [items addObject:m];
        }
        pending = [[NSMutableArray alloc] init];
        removed = [[NSMutableSet alloc] init];
        work = [[NSConditionLock alloc] initWithCondition:IDLE];
        [NSThread detachNewThreadSelector:@selector(workLoop) toTarget:self withObject:nil];
    }
    return self;
}

- (void)setClient:(PKClient *)c section:(NSString *)sectionKey
{
    NSEnumerator *e = [items objectEnumerator];
    NSDictionary *it;
    BOOL any = NO;
    [work lock];
    [client release];
    client = [c retain];
    [section release];
    section = [sectionKey copy];
    /* anything unfinished from last time: carry on (Complete Downloads); once a launch,
     * finished ones too, for tracks added to them since (Refresh Downloads: the worker
     * skips the files it has) */
    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        static BOOL refreshed;
        BOOL complete = [ud objectForKey:@"CompleteDownloads"] ? [ud boolForKey:@"CompleteDownloads"] : YES;
        BOOL refresh = !refreshed && c && ([ud objectForKey:@"RefreshDownloads"] ? [ud boolForKey:@"RefreshDownloads"] : YES);
        if (c)
            refreshed = YES;
        while ((it = [e nextObject])) {
            BOOL done = [[it objectForKey:@"finished"] boolValue];
            if (((!done && complete) || (done && refresh)) && ![pending containsObject:[it objectForKey:@"key"]]) {
                [pending addObject:[it objectForKey:@"key"]];
                any = YES;
            }
        }
    }
    [work unlockWithCondition:[pending count] ? HAVE_WORK : IDLE];
    (void)any;
}

- (NSArray *)items { return items; }

+ (NSString *)keyFor:(PKItem *)it
{
    NSString *kind = [it itemType] == PKTypeAlbum ? @"album" : [it itemType] == PKTypeArtist ? @"artist" :
                     [it itemType] == PKTypeTrack ? @"track" :
                     ([[it typeName] isEqual:@"playlist"] && ![[it key] hasPrefix:@"/library/sections/"] &&
                      ![it string:@"radio"]) ? @"playlist" : nil;
    return kind && [it ratingKey] ? [NSString stringWithFormat:@"%@:%@", kind, [it ratingKey]] : nil;
}

- (NSMutableDictionary *)itemForKey:(NSString *)k
{
    NSEnumerator *e = [items objectEnumerator];
    NSMutableDictionary *it;
    while ((it = [e nextObject]))
        if ([[it objectForKey:@"key"] isEqual:k])
            return it;
    return nil;
}

- (void)download:(PKItem *)it
{
    NSString *k = [SNDownloads keyFor:it], *sub;
    NSMutableDictionary *m;
    if (!k || [self itemForKey:k])
        return;
    [work lock];
    [removed removeObject:k];                       /* downloaded again after a removal */
    [work unlockWithCondition:[work condition]];
    sub = [it itemType] == PKTypeAlbum ? [it parentTitle] : [it itemType] == PKTypeTrack ? [it grandparentTitle] :
          [it itemType] == PKTypeArtist ? @"Artist" : @"Playlist";
    m = [NSMutableDictionary dictionaryWithObjectsAndKeys:k, @"key", [k substringToIndex:[k rangeOfString:@":"].location], @"kind",
         [it ratingKey], @"ratingKey", [it title] ? [it title] : @"", @"title", sub ? sub : @"", @"sub",
         [NSMutableArray array], @"tracks", [NSDate date], @"added", nil];
    if ([it thumb] || [it string:@"composite"] || [it parentThumb])
        [m setObject:[it thumb] ? [it thumb] : ([it string:@"composite"] ? [it string:@"composite"] : [it parentThumb]) forKey:@"thumb"];
    if ([it string:@"parentRatingKey"])
        [m setObject:[it string:@"parentRatingKey"] forKey:@"parentRatingKey"];
    [items insertObject:m atIndex:0];
    [self save];
    [work lock];
    [pending addObject:k];
    [work unlockWithCondition:HAVE_WORK];
    [self changed];
}

/* a file still used by another download stays */
- (BOOL)fileUsedElsewhere:(NSString *)file than:(NSDictionary *)item
{
    NSEnumerator *e = [items objectEnumerator], *te;
    NSDictionary *it, *t;
    while ((it = [e nextObject]))
        if (it != item) {
            te = [[it objectForKey:@"tracks"] objectEnumerator];
            while ((t = [te nextObject]))
                if ([[t objectForKey:@"file"] isEqual:file])
                    return YES;
        }
    return NO;
}

- (void)remove:(NSString *)k
{
    NSMutableDictionary *it = [self itemForKey:k];
    NSEnumerator *e;
    NSDictionary *t;
    if (!it)
        return;
    [work lock];
    [pending removeObject:k];
    [removed addObject:k];
    [work unlockWithCondition:[pending count] ? HAVE_WORK : IDLE];
    e = [[it objectForKey:@"tracks"] objectEnumerator];
    while ((t = [e nextObject])) {
        NSString *f = [t objectForKey:@"file"];
        if (f && ![self fileUsedElsewhere:f than:it]) {
            unlink([f fileSystemRepresentation]);
            unlink([[f stringByAppendingString:@".ok"] fileSystemRepresentation]);
        }
    }
    [it setObject:[NSNumber numberWithBool:YES] forKey:@"removed"];   /* the worker stops on it */
    [items removeObject:it];
    [self save];
    [self changed];
}

- (NSDictionary *)localFiles
{
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    NSEnumerator *e = [items objectEnumerator], *te;
    NSDictionary *it, *t;
    while ((it = [e nextObject])) {
        te = [[it objectForKey:@"tracks"] objectEnumerator];
        while ((t = [te nextObject]))
            if ([[t objectForKey:@"done"] boolValue] && [t objectForKey:@"partKey"] && [t objectForKey:@"file"])
                [m setObject:[t objectForKey:@"file"] forKey:[t objectForKey:@"partKey"]];
    }
    return m;
}

- (long long)bytes
{
    long long total = 0;
    NSEnumerator *e = [items objectEnumerator], *te;
    NSDictionary *it, *t;
    NSMutableSet *seen = [NSMutableSet set];
    while ((it = [e nextObject])) {
        te = [[it objectForKey:@"tracks"] objectEnumerator];
        while ((t = [te nextObject]))
            if ([[t objectForKey:@"done"] boolValue] && ![seen containsObject:[t objectForKey:@"file"]]) {
                [seen addObject:[t objectForKey:@"file"]];
                total += [[t objectForKey:@"size"] longLongValue];
            }
    }
    return total;
}

static NSString *megabytes(long long b)
{
    return b >= 1000000000LL ? [NSString stringWithFormat:@"%.1f GB", b / 1e9] : [NSString stringWithFormat:@"%.0f MB", b / 1e6];
}

- (NSString *)statusOf:(NSDictionary *)item
{
    NSArray *tracks = [item objectForKey:@"tracks"];
    NSEnumerator *e = [tracks objectEnumerator];
    NSDictionary *t;
    int done = 0;
    long long b = 0;
    while ((t = [e nextObject]))
        if ([[t objectForKey:@"done"] boolValue]) {
            done++;
            b += [[t objectForKey:@"size"] longLongValue];
        }
    if ([[item objectForKey:@"failed"] length])
        return [NSString stringWithFormat:@"Stopped: %@ (%d of %d downloaded)", [item objectForKey:@"failed"], done, (int)[tracks count]];
    if (![tracks count])
        return [[item objectForKey:@"key"] isEqual:active] ? @"Getting the track list\u2026" : @"Waiting to download";
    if (done < (int)[tracks count])
        return [NSString stringWithFormat:@"Downloading %d of %d (%@ so far)", done + 1, (int)[tracks count], megabytes(b)];
    return [NSString stringWithFormat:@"%d track%@, %@", (int)[tracks count], [tracks count] == 1 ? @"" : @"s", megabytes(b)];
}

- (void)save
{
    [items writeToFile:[dir stringByAppendingPathComponent:@"Downloads.plist"] atomically:YES];
}

- (void)changed
{
    if ([delegate respondsToSelector:@selector(downloadsChanged)])
        [delegate performSelector:@selector(downloadsChanged)];
}

/* ---- the worker ---- */

- (void)gotTracks:(NSArray *)a                       /* key, track dictionaries */
{
    NSMutableDictionary *it = [self itemForKey:[a objectAtIndex:0]];
    NSEnumerator *e;
    NSDictionary *t;
    NSMutableArray *tracks = [NSMutableArray array];
    if (!it)
        return;
    e = [[a objectAtIndex:1] objectEnumerator];
    while ((t = [e nextObject])) {
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:t];
        struct stat st;
        [m removeObjectForKey:@"headers"];                  /* (they hold the server token: never on disk) */
        /* already here (a refresh): still playable while the rest are checked */
        if (stat([[[t objectForKey:@"file"] stringByAppendingString:@".ok"] fileSystemRepresentation], &st) == 0)
            [m setObject:[NSNumber numberWithBool:YES] forKey:@"done"];
        [tracks addObject:m];
    }
    [it setObject:tracks forKey:@"tracks"];
    [it removeObjectForKey:@"failed"];
    [self save];
    [self changed];
}

- (void)trackDone:(NSArray *)a                       /* key, index */
{
    NSMutableDictionary *it = [self itemForKey:[a objectAtIndex:0]];
    int i = [[a objectAtIndex:1] intValue];
    NSArray *tracks = [it objectForKey:@"tracks"];
    if (!it || i >= (int)[tracks count])
        return;
    [[tracks objectAtIndex:i] setObject:[NSNumber numberWithBool:YES] forKey:@"done"];
    if (i == (int)[tracks count] - 1)
        [it setObject:[NSNumber numberWithBool:YES] forKey:@"finished"];
    [self save];
    [self changed];
}

- (void)itemFailed:(NSArray *)a                      /* key, why */
{
    NSMutableDictionary *it = [self itemForKey:[a objectAtIndex:0]];
    [it setObject:[a objectAtIndex:1] forKey:@"failed"];
    [self save];
    [self changed];
}

- (void)setActive:(NSString *)k
{
    [active release];
    active = [k copy];
    [self changed];
}

/* the tracks of one item (worker thread) */
- (NSArray *)fetchTracks:(NSString *)k
{
    NSString *kind = [k substringToIndex:[k rangeOfString:@":"].location], *rk = [k substringFromIndex:[kind length] + 1];
    NSDictionary *mc;
    int total = 0;
    if ([kind isEqual:@"album"])
        return [client children:rk];
    if ([kind isEqual:@"playlist"])
        return [client playlistItems:rk];
    if ([kind isEqual:@"artist"]) {
        mc = [client request:@"GET" path:[NSString stringWithFormat:@"/library/sections/%@/all?type=10&artist.id=%@&sort=album.titleSort,index",
                                          section, rk] query:nil start:0 size:3000 total:&total];
        return mc ? [PKItem itemsFromContainer:mc] : nil;
    }
    mc = [client request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@", rk] query:nil];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (void)workLoop
{
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSString *k;
        NSArray *list;
        NSMutableArray *plan = [NSMutableArray array];
        NSDictionary *headers;
        int i;
        [work lockWhenCondition:HAVE_WORK];
        k = [[[pending objectAtIndex:0] retain] autorelease];
        [pending removeObjectAtIndex:0];
        headers = [[[client headers] retain] autorelease];
        [work unlockWithCondition:[pending count] ? HAVE_WORK : IDLE];
        [self performSelectorOnMainThread:@selector(setActive:) withObject:k waitUntilDone:YES];

        list = [self fetchTracks:k];
        if (![list count]) {
            [self performSelectorOnMainThread:@selector(itemFailed:)
                                   withObject:[NSArray arrayWithObjects:k, [client lastError] ? [client lastError] : @"no tracks", nil]
                                waitUntilDone:YES];
        } else {
            NSEnumerator *e = [list objectEnumerator];
            PKTrack *t;
            NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
            BOOL convert = [[ud stringForKey:@"DownloadConvert"] isEqual:@"convert"];
            NSString *codec = [ud stringForKey:@"ConvertCodec"] ? [ud stringForKey:@"ConvertCodec"] : @"opus";
            int kbps = [ud integerForKey:@"ConvertKbps"] > 0 ? [ud integerForKey:@"ConvertKbps"] : 256;
            while ((t = [e nextObject]))
                if ([t itemType] == PKTypeTrack && [t partKey]) {
                    NSDictionary *conv = convert ? [client conversionForTrack:t codec:codec kbps:kbps] : nil;
                    NSString *ext = conv ? [conv objectForKey:@"ext"] : ([t container] ? [t container] : @"audio");
                    [plan addObject:[NSDictionary dictionaryWithObjectsAndKeys:[t ratingKey], @"ratingKey",
                                     [t title] ? [t title] : @"", @"title",
                                     [t grandparentTitle] ? [t grandparentTitle] : @"", @"artist",
                                     [t parentTitle] ? [t parentTitle] : @"", @"album", [t partKey], @"partKey",
                                     [[dir stringByAppendingPathComponent:@"Files"] stringByAppendingPathComponent:
                                      [NSString stringWithFormat:@"t%@.%@", [t ratingKey], ext]], @"file",
                                     [NSNumber numberWithLongLong:[t partSize]], @"size",
                                     [NSNumber numberWithLongLong:(long long)([t duration] * 1000)], @"duration",
                                     [t parentThumb] ? [t parentThumb] : ([t thumb] ? [t thumb] : @""), @"thumb",
                                     conv ? [conv objectForKey:@"url"] : [client fileURLForTrack:t], @"url",
                                     [NSNumber numberWithBool:NO], @"done", nil]];
                    if (conv) {                          /* Download Quality: Converted */
                        NSMutableDictionary *last = [NSMutableDictionary dictionaryWithDictionary:[plan lastObject]];
                        [last setObject:[conv objectForKey:@"decision"] forKey:@"decision"];
                        [last setObject:[conv objectForKey:@"headers"] forKey:@"headers"];
                        [last setObject:[NSNumber numberWithLongLong:0] forKey:@"size"];
                        [plan replaceObjectAtIndex:[plan count] - 1 withObject:last];
                    }
                }
            [self performSelectorOnMainThread:@selector(gotTracks:) withObject:[NSArray arrayWithObjects:k, plan, nil]
                                waitUntilDone:YES];
            for (i = 0; i < (int)[plan count]; i++) {
                NSAutoreleasePool *p2 = [[NSAutoreleasePool alloc] init];
                NSDictionary *t = [plan objectAtIndex:i];
                NSString *f = [t objectForKey:@"file"], *part = [f stringByAppendingString:@".part"];
                struct stat st;
                BOOL ok = stat([[f stringByAppendingString:@".ok"] fileSystemRepresentation], &st) == 0;
                int attempt;
                for (attempt = 0; !ok && attempt < 3; attempt++) {
                    PKHTTPOptions opt;
                    PKHTTPResponse *r;
                    memset(&opt, 0, sizeof opt);
                    opt.timeout = 1800;
                    opt.writeToFile = [part fileSystemRepresentation];
                    unlink([part fileSystemRepresentation]);
                    if ([t objectForKey:@"decision"]) {     /* converted: the decision first, its own headers */
                        PKHTTPOptions dopt;
                        memset(&dopt, 0, sizeof dopt);
                        dopt.timeout = 30;
                        PKHTTPPerform(@"GET", [t objectForKey:@"decision"], [t objectForKey:@"headers"], nil, &dopt);
                    }
                    r = PKHTTPPerform(@"GET", [t objectForKey:@"url"], [t objectForKey:@"headers"] ? [t objectForKey:@"headers"] : headers,
                                      nil, &opt);
                    if ([r ok] && rename([part fileSystemRepresentation], [f fileSystemRepresentation]) == 0) {
                        [[NSData data] writeToFile:[f stringByAppendingString:@".ok"] atomically:NO];
                        ok = YES;
                    } else {
                        NSLog(@"Sonora: download of %@ failed (HTTP %d, %@), attempt %d", [t objectForKey:@"title"], [r status],
                              [r error], attempt + 1);
                        sleep(3);
                    }
                }
                if (!ok) {
                    [self performSelectorOnMainThread:@selector(itemFailed:)
                                           withObject:[NSArray arrayWithObjects:k, @"a track wouldn't download", nil] waitUntilDone:YES];
                    [p2 release];
                    break;
                }
                [work lock];
                {
                    BOOL gone = [removed containsObject:k];
                    [work unlockWithCondition:[work condition]];
                    if (gone)
                        ok = NO;
                }
                if (!ok) {                           /* removed while it downloaded */
                    unlink([f fileSystemRepresentation]);
                    unlink([[f stringByAppendingString:@".ok"] fileSystemRepresentation]);
                    [p2 release];
                    break;
                }
                [self performSelectorOnMainThread:@selector(trackDone:)
                                       withObject:[NSArray arrayWithObjects:k, [NSNumber numberWithInt:i], nil] waitUntilDone:YES];
                [p2 release];
            }
        }
        [self performSelectorOnMainThread:@selector(setActive:) withObject:nil waitUntilDone:YES];
        [pool release];
    }
}
@end
