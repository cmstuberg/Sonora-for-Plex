#include <stdlib.h>
#import "SNCache.h"

#include <sys/stat.h>
#include <unistd.h>
#include <utime.h>

enum { IDLE = 0, HAVE_WORK = 1 };

/* called on the engine's decode thread, which has no autorelease pool of its own */
static long long src_available(void *ctx)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    long long n = [(SNDownload *)ctx available];
    [pool release];
    return n;
}
static int src_complete(void *ctx)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    SNDownload *d = ctx;
    int done = [d isComplete] || [d failed];
    [pool release];
    return done;
}
static void src_retain(void *ctx) { [(id)ctx retain]; }
static void src_release(void *ctx) { [(id)ctx release]; }

@implementation SNDownload

- (id)initWithPath:(NSString *)p url:(NSString *)u size:(long long)s
{
    if ((self = [super init])) {
        struct stat st;
        path = [p copy];
        url = [u copy];
        size = s;
        /* finished earlier: a marker file says so (the size alone could be a partial) */
        if (stat([[path stringByAppendingString:@".ok"] fileSystemRepresentation], &st) == 0 &&
            stat([path fileSystemRepresentation], &st) == 0)
            complete = 1;
        source.ctx = self;
        source.available = src_available;
        source.complete = src_complete;
        source.size = s;
        source.retain = src_retain;
        source.release = src_release;
    }
    return self;
}

- (void)setDecision:(NSString *)u headers:(NSDictionary *)h
{
    [decision autorelease];
    decision = [u copy];
    [headers autorelease];
    headers = [h retain];
}
- (NSString *)decision { return decision; }
- (NSDictionary *)headers { return headers; }
- (BOOL)isConversion { return decision != nil; }

- (void)dealloc
{
    [path release];
    [url release];
    [decision release];
    [headers release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (NSString *)url { return url; }
- (long long)size { return size; }
- (BOOL)isComplete { return complete != 0; }
- (BOOL)failed { return failed != 0; }
- (void)setComplete { complete = 1; }
- (void)setFailed { failed = 1; }
- (int)attempts { return attempts; }
- (void)addAttempt { attempts++; }
- (const sa_source *)source { return &source; }

- (long long)available
{
    struct stat st;
    return stat([path fileSystemRepresentation], &st) == 0 ? (long long)st.st_size : 0;
}

- (void)touch
{
    utime([path fileSystemRepresentation], NULL);
}
@end

@implementation SNCache

- (id)initWithDirectory:(NSString *)d capBytes:(long long)bytes client:(PKClient *)c
{
    if ((self = [super init])) {
        dir = [d copy];
        cap = bytes;
        client = [c retain];
        wanted = [[NSMutableArray alloc] init];
        byKey = [[NSMutableDictionary alloc] init];
        work = [[NSConditionLock alloc] initWithCondition:IDLE];
        {   /* mkdir -p (createDirectoryAtPath:withIntermediateDirectories: is 10.5+) */
            NSString *p = @"/";
            NSEnumerator *e = [[dir pathComponents] objectEnumerator];
            NSString *c;
            while ((c = [e nextObject])) {
                p = [p stringByAppendingPathComponent:c];
                mkdir([p fileSystemRepresentation], 0755);
            }
        }
        running = YES;
        [NSThread detachNewThreadSelector:@selector(downloadLoop) toTarget:self withObject:nil];
    }
    return self;
}

- (void)setClient:(PKClient *)c
{
    [work lock];
    [client autorelease];
    client = [c retain];
    [work unlockWithCondition:[work condition]];
}

- (void)setCapBytes:(long long)bytes { cap = bytes; }

- (void)setConversion:(NSString *)codec kbps:(int)kbps
{
    [work lock];
    [convertCodec autorelease];
    convertCodec = [codec copy];
    convertKbps = kbps;
    [work unlockWithCondition:[work condition]];
}

/* /library/parts/123/1700000000/file.flac -> p123-1700000000.flac */
- (NSString *)fileForPartKey:(NSString *)key
{
    NSArray *c = [key pathComponents];
    NSString *ext = [[key pathExtension] length] ? [key pathExtension] : @"audio";
    if ([c count] >= 5)
        return [dir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"p%@-%@.%@", [c objectAtIndex:3], [c objectAtIndex:4], ext]];
    return [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"k%u.%@", (unsigned)[key hash], ext]];
}

- (SNDownload *)downloadForTrack:(PKTrack *)t
{
    NSString *key = [t partKey];
    SNDownload *d;
    if (!key)
        return nil;
    [work lock];
    d = [byKey objectForKey:key];
    if ((!d || ![d isComplete]) && [localFiles objectForKey:key]) {     /* downloaded: play that file */
        d = [[[SNDownload alloc] initWithPath:[localFiles objectForKey:key]
                                          url:[client fileURLForTrack:t] size:[t partSize]] autorelease];
        if ([d isComplete])
            [byKey setObject:d forKey:key];
        else
            d = [byKey objectForKey:key];
    }
    if ((!d || ![d isComplete]) && convertCodec && ![localFiles objectForKey:key]) {   /* Quality: converted */
        NSString *ck = [NSString stringWithFormat:@"%@@%@%d", key, convertCodec, convertKbps];
        d = [byKey objectForKey:ck];
        if (!d) {
            NSDictionary *c = [client conversionForTrack:t codec:convertCodec kbps:convertKbps];
            NSString *f = [[[self fileForPartKey:key] stringByDeletingPathExtension]
                           stringByAppendingFormat:@"-%@%d.%@", convertCodec, convertKbps, [c objectForKey:@"ext"]];
            if (c) {
                d = [[[SNDownload alloc] initWithPath:f url:[c objectForKey:@"url"] size:0] autorelease];
                [d setDecision:[c objectForKey:@"decision"] headers:[c objectForKey:@"headers"]];
                [byKey setObject:d forKey:ck];
            }
        }
    }
    if (!d) {
        d = [[[SNDownload alloc] initWithPath:[self fileForPartKey:key]
                                          url:[client fileURLForTrack:t] size:[t partSize]] autorelease];
        [byKey setObject:d forKey:key];
    }
    [d retain];
    [work unlockWithCondition:[work condition]];
    return [d autorelease];
}

- (void)setLocalFiles:(NSDictionary *)m
{
    NSEnumerator *e;
    NSString *k;
    [work lock];
    /* a download removed: forget its file, so the track streams into the cache again */
    e = [[byKey allKeys] objectEnumerator];
    while ((k = [e nextObject]))
        if ([[localFiles objectForKey:k] isEqual:[[byKey objectForKey:k] path]] && ![m objectForKey:k])
            [byKey removeObjectForKey:k];
    [localFiles release];
    localFiles = [m copy];
    [work unlockWithCondition:[work condition]];
}

- (void)prioritize:(NSArray *)downloads
{
    NSEnumerator *e = [downloads objectEnumerator];
    SNDownload *d;
    BOOL any = NO;
    [work lock];
    [pinned release];
    pinned = [downloads copy];                   /* the playing and next tracks, downloaded or not */
    [wanted removeAllObjects];
    while ((d = [e nextObject])) {
        [d touch];
        if (![d isComplete] && ![d failed]) {
            [wanted addObject:d];
            any = YES;
        }
    }
    [work unlockWithCondition:any ? HAVE_WORK : IDLE];
}

- (long long)bytesUsed
{
    NSDirectoryEnumerator *e = [[NSFileManager defaultManager] enumeratorAtPath:dir];
    NSString *f;
    long long total = 0;
    while ((f = [e nextObject]))
        total += [[[e fileAttributes] objectForKey:NSFileSize] longLongValue];
    return total;
}

/* Over the cap: delete the least recently used finished files that nobody wants now. */
/* rows are (mtime, name, size): by mtime. (NSArray has no compare: of its own: sorting
 * the rows with compare: threw as soon as the cache passed its cap.) */
static int olderFirst(id a, id b, void *ctx)
{
    return [[a objectAtIndex:0] compare:[b objectAtIndex:0]];
}

- (void)trimKeeping:(NSArray *)keep
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *files = [NSMutableArray array];
    NSMutableSet *busy = [NSMutableSet set];
    NSEnumerator *e;
    NSString *f;
    long long total = 0;
    SNDownload *d;

    e = [keep objectEnumerator];
    while ((d = [e nextObject]))
        [busy addObject:[[d path] lastPathComponent]];
    e = [[fm directoryContentsAtPath:dir] objectEnumerator];
    while ((f = [e nextObject])) {
        NSString *p = [dir stringByAppendingPathComponent:f];
        struct stat st;
        if ([f hasSuffix:@".ok"] || stat([p fileSystemRepresentation], &st) != 0)
            continue;
        total += st.st_size;
        [files addObject:[NSArray arrayWithObjects:[NSNumber numberWithLong:(long)st.st_mtime], f,
                          [NSNumber numberWithLongLong:(long long)st.st_size], nil]];
    }
    if (total <= cap)
        return;
    [files sortUsingFunction:olderFirst context:NULL];   /* oldest first */
    e = [files objectEnumerator];
    {
        NSArray *row;
        while (total > cap && (row = [e nextObject])) {
            NSString *name = [row objectAtIndex:1];
            if ([busy containsObject:name])
                continue;
            unlink([[dir stringByAppendingPathComponent:name] fileSystemRepresentation]);
            unlink([[[dir stringByAppendingPathComponent:name] stringByAppendingString:@".ok"] fileSystemRepresentation]);
            total -= [[row objectAtIndex:2] longLongValue];
        }
    }
}

/* the response's Content-Length (strtoll: NSString's longLongValue is 10.5 and up) */
static long long contentLength(PKHTTPResponse *r)
{
    NSString *v = [r header:@"content-length"];
    return v ? strtoll([v UTF8String], NULL, 10) : -1;
}

- (void)downloadLoop
{
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        SNDownload *d = nil;
        NSDictionary *headers;
        NSArray *keep;
        PKHTTPResponse *r;
        PKHTTPOptions opt;
        long long have;

        [work lockWhenCondition:HAVE_WORK];
        while ([wanted count] && ([[wanted objectAtIndex:0] isComplete] || [[wanted objectAtIndex:0] failed]))
            [wanted removeObjectAtIndex:0];
        if (![wanted count]) {
            [work unlockWithCondition:IDLE];
            [pool release];
            continue;
        }
        d = [[wanted objectAtIndex:0] retain];
        keep = [wanted arrayByAddingObjectsFromArray:pinned ? pinned : [NSArray array]];
        headers = [[([d headers] ? [d headers] : [client headers]) retain] autorelease];
        [work unlockWithCondition:HAVE_WORK];

        if ([d isConversion]) {                  /* the server converts it: ask first; a conversion can't resume */
            PKHTTPOptions dopt;
            memset(&dopt, 0, sizeof dopt);
            dopt.timeout = 30;
            if (![PKHTTPPerform(@"GET", [d decision], headers, nil, &dopt) ok])
                NSLog(@"Sonora: the server's conversion decision failed for %@", [[d path] lastPathComponent]);
            unlink([[d path] fileSystemRepresentation]);
        }
        /* resume a partial file */
        have = [d available];
        memset(&opt, 0, sizeof opt);
        opt.timeout = 600;
        opt.writeToFile = [[d path] fileSystemRepresentation];
        opt.resumeFrom = have;
        [d addAttempt];
        r = PKHTTPPerform(@"GET", [d url], headers, nil, &opt);
        if ([r status] == 200 && have > 0) {
            /* asked to resume but got the whole file appended: start over */
            unlink([[d path] fileSystemRepresentation]);
        } else if (([r status] == 200 || [r status] == 206) &&
                   ([d size] <= 0 || [d available] >= [d size] ||
                    /* all the server said it would send (the library's size can be stale) */
                    ([r status] == 200 && contentLength(r) > 0 && [d available] >= contentLength(r)))) {
            [[NSData data] writeToFile:[[d path] stringByAppendingString:@".ok"] atomically:NO];
            [d setComplete];
            NS_DURING                            /* housekeeping must never take the app down */
                [self trimKeeping:keep];
            NS_HANDLER
                NSLog(@"Sonora: cache trim failed: %@", localException);
            NS_ENDHANDLER
        } else if ([r status] == 416 && [d available] > 0) {
            /* nothing past what we have: the file is whole (the library's size for it can be
             * a little off when the file changed after it was scanned) */
            [[NSData data] writeToFile:[[d path] stringByAppendingString:@".ok"] atomically:NO];
            [d setComplete];
        } else {
            NSLog(@"Sonora: download failed (HTTP %d, %@), attempt %d", [r status], [r error], [d attempts]);
            if ([d attempts] >= 3)
                [d setFailed];
            else
                sleep(2);
        }
        [d release];
        [pool release];
    }
}
@end
