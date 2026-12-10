#import "PKClient.h"
#include <time.h>
#import "PKJSON.h"

#include <unistd.h>
#include <sys/utsname.h>

@implementation PKClient

- (id)initWithClientIdentifier:(NSString *)cid product:(NSString *)prod version:(NSString *)ver
                    deviceName:(NSString *)dev
{
    if ((self = [super init])) {
        struct utsname u;
        clientIdentifier = [cid copy];
        product = [prod copy];
        version = [ver copy];
        deviceName = [dev copy];
        uname(&u);
        platformVersion = [[NSString alloc] initWithUTF8String:u.release];  /* Darwin 8.x/9.x */
    }
    return self;
}

- (void)dealloc
{
    [clientIdentifier release];
    [product release];
    [version release];
    [deviceName release];
    [platformVersion release];
    [baseURL release];
    [token release];
    [machineIdentifier release];
    [serverVersion release];
    [lastError release];
    [super dealloc];
}

- (void)setBaseURL:(NSString *)url
{
    while ([url hasSuffix:@"/"])
        url = [url substringToIndex:[url length] - 1];
    [baseURL autorelease];
    baseURL = [url copy];
}
- (void)setDeviceName:(NSString *)name
{
    [deviceName autorelease];
    deviceName = [name copy];
}

- (NSString *)baseURL { return baseURL; }
- (void)setToken:(NSString *)t { [token autorelease]; token = [t copy]; }
- (NSString *)token { return token; }
- (void)setInsecure:(BOOL)yn { insecure = yn; }
- (NSString *)machineIdentifier { return machineIdentifier; }
- (NSString *)serverVersion { return serverVersion; }
- (NSString *)clientIdentifier { return clientIdentifier; }
- (int)lastStatus { return lastStatus; }
- (NSString *)lastError { return lastError; }

- (void)setError:(NSString *)e
{
    [lastError autorelease];
    lastError = [e copy];
}

- (NSDictionary *)headers
{
    NSMutableDictionary *h = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"application/json", @"Accept",
        clientIdentifier, @"X-Plex-Client-Identifier",
        product, @"X-Plex-Product",
        version, @"X-Plex-Version",
        @"Mac OS X", @"X-Plex-Platform",
        platformVersion, @"X-Plex-Platform-Version",
        deviceName, @"X-Plex-Device-Name",
        @"Macintosh", @"X-Plex-Device",
        @"Macintosh", @"X-Plex-Model",
        @"timeline,playback,playqueues", @"X-Plex-Provides",
        nil];
    if (token)
        [h setObject:token forKey:@"X-Plex-Token"];
    return h;
}

- (NSDictionary *)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query
                    start:(int)start size:(int)size total:(int *)total
{
    NSMutableDictionary *h = [NSMutableDictionary dictionaryWithDictionary:[self headers]];
    NSString *url;
    PKHTTPOptions opt;
    int attempt;

    if (!baseURL) {
        lastStatus = 0;
        [self setError:@"no server address"];
        return nil;
    }
    url = [baseURL stringByAppendingString:path];
    if ([query count])
        url = [url stringByAppendingFormat:@"%@%@", ([path rangeOfString:@"?"].location == NSNotFound ? @"?" : @"&"),
               PKQueryString(query)];
    if (size > 0) {
        [h setObject:[NSString stringWithFormat:@"%d", start] forKey:@"X-Plex-Container-Start"];
        [h setObject:[NSString stringWithFormat:@"%d", size] forKey:@"X-Plex-Container-Size"];
    }
    memset(&opt, 0, sizeof opt);
    opt.insecure = insecure;

    for (attempt = 0; attempt < 4; attempt++) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        PKHTTPResponse *r = PKHTTPPerform(method, url, h, nil, &opt);
        id json;
        lastStatus = [r status];
        if ([r status] == 503 && attempt < 3) {          /* server starting or migrating */
            int wait = [[r header:@"retry-after"] intValue];
            [pool release];
            sleep(wait > 0 && wait < 10 ? wait : 2);
            continue;
        }
        if (![r ok]) {
            [self setError:[r error] ? [r error]
                                     : [NSString stringWithFormat:@"%@ %@: HTTP %d", method, path, [r status]]];
            [pool release];
            return nil;
        }
        if (total)
            *total = [r header:@"x-plex-container-total-size"] ? [[r header:@"x-plex-container-total-size"] intValue] : -1;
        json = PKObjectFromJSONData([r data]);
        [json retain];
        [pool release];
        [json autorelease];
        [self setError:nil];
        if (!json)
            return [NSDictionary dictionary];            /* PUT/POST with an empty body */
        if (![json isKindOfClass:[NSDictionary class]]) {
            [self setError:@"unexpected reply"];
            return nil;
        }
        if ([[json objectForKey:@"MediaContainer"] isKindOfClass:[NSDictionary class]])
            return [json objectForKey:@"MediaContainer"];
        return json;
    }
    return nil;
}

- (NSDictionary *)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query
{
    return [self request:method path:path query:query start:0 size:0 total:NULL];
}

/* ---- server ---- */

- (BOOL)fetchIdentity
{
    NSDictionary *mc = [self request:@"GET" path:@"/identity" query:nil];
    id mid = [mc objectForKey:@"machineIdentifier"];
    if (![mid isKindOfClass:[NSString class]])
        return NO;
    [machineIdentifier autorelease];
    machineIdentifier = [mid copy];
    [serverVersion autorelease];
    serverVersion = [[mc objectForKey:@"version"] copy];
    return YES;
}

/* ---- browsing ---- */

- (NSArray *)musicSections
{
    NSDictionary *mc = [self request:@"GET" path:@"/library/sections" query:nil];
    NSMutableArray *out = [NSMutableArray array];
    NSEnumerator *e = [[PKItem itemsFromContainer:mc] objectEnumerator];
    PKItem *it;
    while ((it = [e nextObject]))
        if ([[it typeName] isEqual:@"artist"])
            [out addObject:it];
    return mc ? out : nil;
}

- (NSArray *)itemsInSection:(NSString *)sectionKey type:(PKType)type
                      start:(int)start count:(int)count total:(int *)total
{
    NSString *path = [NSString stringWithFormat:@"/library/sections/%@/all", sectionKey];
    NSDictionary *q = [NSDictionary dictionaryWithObjectsAndKeys:
                       [NSString stringWithFormat:@"%d", (int)type], @"type",
                       @"titleSort", @"sort", nil];
    NSDictionary *mc = [self request:@"GET" path:path query:q start:start size:count total:total];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (NSArray *)children:(NSString *)ratingKey
{
    NSDictionary *mc = [self request:@"GET"
                                path:[NSString stringWithFormat:@"/library/metadata/%@/children", ratingKey]
                               query:nil];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (PKItem *)metadata:(NSString *)ratingKey
{
    NSDictionary *mc = [self request:@"GET"
                                path:[NSString stringWithFormat:@"/library/metadata/%@", ratingKey]
                               query:nil];
    NSArray *a = [PKItem itemsFromContainer:mc];
    return [a count] ? [a objectAtIndex:0] : nil;
}

- (NSArray *)audioPlaylists
{
    NSDictionary *mc = [self request:@"GET" path:@"/playlists"
                               query:[NSDictionary dictionaryWithObject:@"audio" forKey:@"playlistType"]];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (NSArray *)audioPlaylistsInSection:(NSString *)sectionKey
{
    NSDictionary *mc;
    if (!sectionKey)
        return [self audioPlaylists];
    mc = [self request:@"GET" path:@"/playlists"
                 query:[NSDictionary dictionaryWithObjectsAndKeys:@"audio", @"playlistType", sectionKey, @"sectionID", nil]];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (NSArray *)playlistItems:(NSString *)ratingKey
{
    NSDictionary *mc = [self request:@"GET"
                                path:[NSString stringWithFormat:@"/playlists/%@/items", ratingKey]
                               query:nil];
    return mc ? [PKItem itemsFromContainer:mc] : nil;
}

- (NSArray *)search:(NSString *)text section:(NSString *)sectionKey
{
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:text, @"query", @"10", @"limit", nil];
    NSDictionary *mc;
    NSMutableArray *out = [NSMutableArray array];
    NSEnumerator *e;
    NSDictionary *hub;
    if (sectionKey)
        [q setObject:sectionKey forKey:@"sectionId"];
    mc = [self request:@"GET" path:@"/hubs/search" query:q];
    if (!mc)
        return nil;
    e = [[mc objectForKey:@"Hub"] objectEnumerator];
    while ((hub = [e nextObject])) {
        NSString *t = [hub objectForKey:@"type"];
        if ([t isEqual:@"artist"] || [t isEqual:@"album"] || [t isEqual:@"track"] || [t isEqual:@"playlist"])
            [out addObjectsFromArray:[PKItem itemsFromContainer:hub]];
    }
    return out;
}

- (NSString *)artPath:(NSString *)thumb width:(int)w height:(int)h
{
    if (!thumb)
        return nil;
    return [NSString stringWithFormat:@"/photo/:/transcode?%@",
            PKQueryString([NSDictionary dictionaryWithObjectsAndKeys:
                           thumb, @"url",
                           [NSString stringWithFormat:@"%d", w], @"width",
                           [NSString stringWithFormat:@"%d", h], @"height",
                           @"1", @"minSize", @"1", @"upscale", nil])];
}

- (NSString *)fileURLForTrack:(PKTrack *)t
{
    NSString *k = [t partKey];
    return k && baseURL ? [baseURL stringByAppendingString:k] : nil;
}

- (NSDictionary *)conversionForTrack:(PKTrack *)t codec:(NSString *)codec kbps:(int)kbps
{
    static unsigned serial;
    NSString *container = [codec isEqual:@"opus"] ? @"ogg" : ([codec isEqual:@"aac"] ? @"adts" : @"mp3");
    NSString *ext = [codec isEqual:@"opus"] ? @"ogg" : ([codec isEqual:@"aac"] ? @"aac" : @"mp3");
    NSString *path = [t key] ? [t key] : [NSString stringWithFormat:@"/library/metadata/%@", [t ratingKey]];
    NSMutableDictionary *h = [NSMutableDictionary dictionaryWithDictionary:[self headers]];
    NSMutableString *ep = [NSMutableString stringWithString:path];
    NSString *q;
    if (!baseURL || ![t ratingKey])
        return nil;
    [ep replaceOccurrencesOfString:@"/" withString:@"%2F" options:0 range:NSMakeRange(0, [ep length])];   /* (10.4-safe) */
    [h setObject:@"Generic" forKey:@"X-Plex-Platform"];
    [h setObject:[NSString stringWithFormat:
                  @"add-transcode-target(type=musicProfile&context=streaming&protocol=http&container=%@&audioCodec=%@)"
                   "+add-transcode-target-audio-codec(type=musicProfile&context=streaming&protocol=http&audioCodec=%@)",
                  container, codec, codec] forKey:@"X-Plex-Client-Profile-Extra"];
    [h removeObjectForKey:@"Accept"];
    q = [NSString stringWithFormat:@"path=%@&mediaIndex=0&partIndex=0&protocol=http&directPlay=0&directStream=0"
         "&musicBitrate=%d&session=sonora-%@-%u-%u&hasMDE=1&location=lan",
         ep, kbps, [t ratingKey], (unsigned)time(NULL), ++serial];
    return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"%@/music/:/transcode/universal/start.%@?%@", baseURL, ext, q], @"url",
            [NSString stringWithFormat:@"%@/music/:/transcode/universal/decision?%@", baseURL, q], @"decision",
            h, @"headers", ext, @"ext", nil];
}

/* ---- play queues ---- */

- (NSString *)libraryURIForKey:(NSString *)metadataKey
{
    return [NSString stringWithFormat:@"server://%@/com.plexapp.plugins.library%@", machineIdentifier, metadataKey];
}

- (NSDictionary *)createPlayQueue:(NSString *)uri shuffle:(BOOL)shuffle startAt:(NSString *)ratingKey
{
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                              uri, @"uri", @"audio", @"type",
                              shuffle ? @"1" : @"0", @"shuffle",
                              @"1", @"includeLoudnessRamps", nil];    /* as Plexamp: loudness per item */
    if (ratingKey)
        [q setObject:[NSString stringWithFormat:@"/library/metadata/%@", ratingKey] forKey:@"key"];
    {
        /* a playlist is queued by its ID, not a library URI */
        NSRange r = [uri rangeOfString:@"/playlists/"];
        if (r.location != NSNotFound) {
            NSString *pid = [[[uri substringFromIndex:NSMaxRange(r)] componentsSeparatedByString:@"/"] objectAtIndex:0];
            [q removeObjectForKey:@"uri"];
            [q setObject:pid forKey:@"playlistID"];
        }
    }
    return [self request:@"POST" path:@"/playQueues" query:q];
}

- (NSDictionary *)playQueue:(NSString *)queueID
{
    return [self request:@"GET" path:[NSString stringWithFormat:@"/playQueues/%@", queueID]
                   query:[NSDictionary dictionaryWithObjectsAndKeys:@"1", @"includeLoudnessRamps", nil]];
}

- (NSDictionary *)addToPlayQueue:(NSString *)queueID uri:(NSString *)uri next:(BOOL)next
{
    return [self request:@"PUT" path:[NSString stringWithFormat:@"/playQueues/%@", queueID]
                   query:[NSDictionary dictionaryWithObjectsAndKeys:uri, @"uri", next ? @"1" : @"0", @"next", nil]];
}

- (NSDictionary *)removeFromPlayQueue:(NSString *)queueID item:(NSString *)itemID
{
    return [self request:@"DELETE"
                    path:[NSString stringWithFormat:@"/playQueues/%@/items/%@", queueID, itemID] query:nil];
}

- (NSDictionary *)movePlayQueueItem:(NSString *)queueID item:(NSString *)itemID after:(NSString *)afterItemID
{
    return [self request:@"PUT"
                    path:[NSString stringWithFormat:@"/playQueues/%@/items/%@/move", queueID, itemID]
                   query:afterItemID ? [NSDictionary dictionaryWithObject:afterItemID forKey:@"after"] : nil];
}

- (NSDictionary *)shufflePlayQueue:(NSString *)queueID shuffle:(BOOL)yn
{
    return [self request:@"PUT"
                    path:[NSString stringWithFormat:@"/playQueues/%@/%@", queueID, yn ? @"shuffle" : @"unshuffle"]
                   query:nil];
}

/* ---- reporting ---- */

- (BOOL)reportTimeline:(PKTrack *)t state:(NSString *)state time:(double)pos
                queueID:(NSString *)queueID queueVersion:(int)queueVersion itemID:(NSString *)itemID
{
    /* GET, like Plexamp (PMS 1.43.5). The server counts the play itself when a track is
     * reported near its end, so there's no separate scrobble. */
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [t ratingKey], @"ratingKey",
        [NSString stringWithFormat:@"/library/metadata/%@", [t ratingKey]], @"key",
        state, @"state",
        [NSString stringWithFormat:@"%lld", (long long)(pos * 1000)], @"time",
        [NSString stringWithFormat:@"%lld", (long long)([t duration] * 1000)], @"duration",
        @"1", @"hasMDE",
        nil];
    if (itemID)
        [q setObject:itemID forKey:@"playQueueItemID"];
    if (queueID) {
        [q setObject:queueID forKey:@"playQueueID"];
        [q setObject:[NSString stringWithFormat:@"%d", queueVersion] forKey:@"playQueueVersion"];
        [q setObject:[NSString stringWithFormat:@"/playQueues/%@", queueID] forKey:@"containerKey"];
    }
    return [self request:@"GET" path:@"/:/timeline" query:q] != nil;
}

- (BOOL)rate:(NSString *)ratingKey rating:(int)rating
{
    /* 0-10 (stars x 2); -1 removes the rating */
    return [self request:@"PUT" path:@"/:/rate"
                   query:[NSDictionary dictionaryWithObjectsAndKeys:
                          @"com.plexapp.plugins.library", @"identifier", ratingKey, @"key",
                          [NSString stringWithFormat:@"%d", rating], @"rating", nil]] != nil;
}

- (NSDictionary *)clearPlayQueue:(NSString *)queueID
{
    return [self request:@"DELETE" path:[NSString stringWithFormat:@"/playQueues/%@/items", queueID] query:nil];
}

- (BOOL)scrobble:(NSString *)ratingKey
{
    return [self request:@"PUT" path:@"/:/scrobble"
                   query:[NSDictionary dictionaryWithObjectsAndKeys:
                          @"com.plexapp.plugins.library", @"identifier", ratingKey, @"key", nil]] != nil;
}
@end
