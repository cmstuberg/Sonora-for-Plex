/* SNDownloads: albums, playlists, artists and tracks kept on this Mac for good, as
 * Plexamp's Downloads. Files go in <dir>/Files (never trimmed, unlike the cache); the list
 * is <dir>/Downloads.plist: one entry per thing downloaded (its kind, ratingKey, title,
 * subtitle, picture) with its tracks (title, artist, album, ratingKey, partKey, file, size,
 * done). One worker downloads a track at a time, oldest request first. The cache is told
 * which files are here, so playing them doesn't touch the network for the audio. */
#import <Foundation/Foundation.h>
#import "PlexKit.h"

@interface SNDownloads : NSObject {
    NSString        *dir;
    NSMutableArray  *items;          /* NSMutableDictionaries (main thread only) */
    PKClient        *client;
    NSString        *section;
    id               delegate;       /* -downloadsChanged */
    NSConditionLock *work;           /* HAVE_WORK when something waits */
    NSMutableArray  *pending;        /* keys of items still to fetch (under work) */
    NSMutableSet    *removed;        /* keys removed since asked for (under work) */
    NSString        *active;         /* the item being fetched now */
}
- (id)initWithDirectory:(NSString *)d delegate:(id)dl;
- (void)setClient:(PKClient *)c section:(NSString *)sectionKey;
- (NSArray *)items;
+ (NSString *)keyFor:(PKItem *)it;                 /* "album:123" ... nil if it can't be downloaded */
- (NSMutableDictionary *)itemForKey:(NSString *)k;
- (void)download:(PKItem *)it;
- (void)remove:(NSString *)k;
- (NSDictionary *)localFiles;                      /* partKey -> path, finished files */
- (long long)bytes;
- (NSString *)statusOf:(NSDictionary *)item;       /* "12 tracks, 98 MB" / "Downloading 3 of 12" */
@end
