/* PKClient: talks to one Plex Media Server. Synchronous: call from a worker thread.
 *
 * Every request carries the X-Plex-* identity headers and the token as a header
 * (never in a URL, so tokens stay out of logs). Requests ask for JSON. While the
 * server is starting up it answers 503 with Retry-After; that's retried here.
 *
 * Endpoints and the PMS version each was checked on: sonora/ENDPOINTS.md.
 */
#import <Foundation/Foundation.h>
#import "PKHTTP.h"
#import "PKItem.h"

@interface PKClient : NSObject {
    NSString *clientIdentifier, *product, *version, *deviceName, *platformVersion;
    NSString *baseURL;              /* http://192.168.7.10:32400, no trailing slash */
    NSString *token;
    NSString *machineIdentifier;    /* from /identity, needed for play-queue URIs */
    NSString *serverVersion;
    int       lastStatus;
    NSString *lastError;
    BOOL      insecure;             /* plain IP over HTTPS: certificate is for plex.direct */
}

- (id)initWithClientIdentifier:(NSString *)cid product:(NSString *)prod version:(NSString *)ver
                    deviceName:(NSString *)dev;

- (void)setBaseURL:(NSString *)url;
- (NSString *)baseURL;
- (void)setToken:(NSString *)t;
- (NSString *)token;
- (void)setInsecure:(BOOL)yn;
- (void)setDeviceName:(NSString *)name;  /* X-Plex-Device-Name: what the server shows */
- (NSString *)machineIdentifier;
- (NSString *)serverVersion;
- (NSString *)clientIdentifier;
- (int)lastStatus;                  /* HTTP status of the last request (0: no response) */
- (NSString *)lastError;            /* nil after a success */

/* The X-Plex-* headers (plus the token if set). */
- (NSDictionary *)headers;

/* GET/PUT/POST/DELETE path with query; returns the MediaContainer (or the whole JSON
 * object if there isn't one), nil on failure (see lastStatus/lastError). */
- (NSDictionary *)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query;
/* Same with paging: X-Plex-Container-Start/Size. *total gets the full count. */
- (NSDictionary *)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query
                    start:(int)start size:(int)size total:(int *)total;

/* ---- server ---- */
- (BOOL)fetchIdentity;              /* /identity: no token needed; sets machineIdentifier */

/* ---- browsing ---- */
- (NSArray *)musicSections;                                         /* PKItems (type artist) */
- (NSArray *)itemsInSection:(NSString *)sectionKey type:(PKType)type
                      start:(int)start count:(int)count total:(int *)total;
- (NSArray *)children:(NSString *)ratingKey;                        /* albums of artist, tracks of album */
- (PKItem *)metadata:(NSString *)ratingKey;                         /* full item, with streams */
- (NSArray *)audioPlaylists;
- (NSArray *)audioPlaylistsInSection:(NSString *)sectionKey;        /* nil: every library's */
- (NSArray *)playlistItems:(NSString *)ratingKey;
- (NSArray *)search:(NSString *)text section:(NSString *)sectionKey; /* hubs flattened to items */

/* Relative URLs (fetch with -headers): art scaled by the server, and the original file. */
- (NSString *)artPath:(NSString *)thumb width:(int)w height:(int)h;
- (NSString *)fileURLForTrack:(PKTrack *)t;                         /* absolute */
/* The server converting a track (codec "opus" | "aac" | "mp3", kbps): url (start), decision
 * (to GET first, in the same session), headers (to send with both), ext. Measured on PMS
 * 1.43: the converter needs X-Plex-Platform Generic, location=lan, the codec named in two
 * profile lines, and the decision before the start; Opus comes as Ogg, AAC as ADTS. */
- (NSDictionary *)conversionForTrack:(PKTrack *)t codec:(NSString *)codec kbps:(int)kbps;

/* ---- play queues ---- */
/* "server://<machine>/com.plexapp.plugins.library/library/metadata/<id>" */
- (NSString *)libraryURIForKey:(NSString *)metadataKey;
- (NSDictionary *)createPlayQueue:(NSString *)uri shuffle:(BOOL)shuffle startAt:(NSString *)ratingKey;
- (NSDictionary *)playQueue:(NSString *)queueID;
- (NSDictionary *)addToPlayQueue:(NSString *)queueID uri:(NSString *)uri next:(BOOL)next;
- (NSDictionary *)removeFromPlayQueue:(NSString *)queueID item:(NSString *)itemID;
- (NSDictionary *)movePlayQueueItem:(NSString *)queueID item:(NSString *)itemID after:(NSString *)afterItemID;
- (NSDictionary *)shufflePlayQueue:(NSString *)queueID shuffle:(BOOL)yn;

- (NSDictionary *)clearPlayQueue:(NSString *)queueID;

/* ---- reporting ---- */
/* Now playing. state: "buffering", "playing", "paused", "stopped". Times in seconds.
 * The server counts the play from these reports (Plexamp never calls /:/scrobble). */
- (BOOL)reportTimeline:(PKTrack *)t state:(NSString *)state time:(double)pos
                queueID:(NSString *)queueID queueVersion:(int)version itemID:(NSString *)itemID;
/* Rating 0-10 (stars x 2); -1 removes it (checked on PMS 1.43.5). */
- (BOOL)rate:(NSString *)ratingKey rating:(int)rating;
/* Marks played without playing. Plexamp doesn't use it during playback. */
- (BOOL)scrobble:(NSString *)ratingKey;
@end
