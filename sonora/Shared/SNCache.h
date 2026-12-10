/* SNCache: audio files from the server, downloaded into a size-capped disk cache.
 *
 * One download thread fetches the original files in priority order (the playing track
 * first, then the next ones). The engine starts decoding a file while it's still
 * arriving (SNDownload's sa_source). Finished files are kept until the cache is over its
 * cap; the least recently used go first, never one that's queued.
 *
 * 10.4-safe (Sonora and Sonora Classic).
 */
#import <Foundation/Foundation.h>
#import "PlexKit.h"
#import "SADecoder.h"

@interface SNDownload : NSObject {
    NSString     *path, *url;
    NSString     *decision;          /* a conversion: GET this first (same session) */
    NSDictionary *headers;           /* a conversion's own headers (else the client's) */
    long long     size;              /* expected bytes (0 if unknown) */
    volatile int  complete, failed;
    int           attempts;
    sa_source     source;
}
- (NSString *)path;
- (BOOL)isComplete;
- (BOOL)failed;
- (long long)available;              /* bytes on disk */
- (const sa_source *)source;         /* for SAEngine; retains self while the engine holds it */
- (BOOL)isConversion;
@end

@interface SNCache : NSObject {
    NSString       *dir;
    long long       cap;
    PKClient       *client;
    NSMutableArray *wanted;          /* SNDownloads, most urgent first */
    NSArray        *pinned;          /* everything last prioritized, done or not: never trimmed */
    NSDictionary   *localFiles;      /* downloads (partKey -> path) */
    NSMutableDictionary *byKey;
    NSConditionLock *work;
    BOOL            running;
    NSString       *convertCodec;    /* Quality: the server converts to this (nil: the original files) */
    int             convertKbps;
}
- (id)initWithDirectory:(NSString *)d capBytes:(long long)bytes client:(PKClient *)c;
- (void)setClient:(PKClient *)c;
/* The download for a track (made if needed; queued until -prioritize: asks for it). */
- (SNDownload *)downloadForTrack:(PKTrack *)t;
/* Fetch these, in this order; anything else waits. Also marks them as in use. */
- (void)prioritize:(NSArray *)downloads;
- (long long)bytesUsed;
- (void)setCapBytes:(long long)bytes;
/* Downloads kept for good (partKey -> finished file): played from there, never trimmed. */
- (void)setLocalFiles:(NSDictionary *)partKeyToPath;
/* Settings > Playback > Quality: from now on, fetch tracks converted by the server (codec
 * "opus" "aac" "mp3", kbps), or the originals (nil). Downloads kept for good still win. */
- (void)setConversion:(NSString *)codec kbps:(int)kbps;
@end
