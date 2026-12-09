/* SNArt: album and artist art from the server, scaled by the server to the size asked
 * for, kept in memory (small LRU) and on disk. Loads on a small pool of worker threads;
 * the callback comes on the main thread. 10.4-safe (Classic uses it too).
 *
 *   [art image:[item thumb] size:300 for:self selector:@selector(art:)]   // art: (NSImage *)
 *   [art backdrop:[track parentThumb] for:self selector:@selector(backdrop:)]
 *
 * A backdrop is the art's colours spread across the screen: the art shrunk to 48 px,
 * blurred heavily and darkened a little, so text on it stays readable. It's computed
 * once per album and cached on disk (PNG), then scaled up by the GPU when drawn. The
 * blur runs on the CPU: tiny image, cheap even on a G3, and identical on every Mac.
 */
#import <Cocoa/Cocoa.h>
#import "PlexKit.h"

@interface SNArt : NSObject {
    PKClient            *client;
    NSString            *dir;
    NSMutableDictionary *memory;      /* key -> NSImage */
    NSMutableArray      *order;       /* LRU keys, newest last */
    NSMutableArray      *jobs;        /* pending: dictionaries */
    NSMutableSet        *inFlight;
    NSConditionLock     *lock;
}
+ (SNArt *)shared;
- (void)setClient:(PKClient *)c;
- (void)setDirectory:(NSString *)d;

/* Cached image now, or nil (and a load is started; the callback gets it later). */
- (NSImage *)image:(NSString *)thumb size:(int)px for:(id)target selector:(SEL)sel;
- (NSImage *)backdrop:(NSString *)thumb for:(id)target selector:(SEL)sel;
/* The art's average colour (for Classic's flat tint and the bar), from the backdrop. */
+ (NSColor *)averageColorOf:(NSImage *)img;
/* A colour to tint controls with (Plexamp-style accent): the art's most vivid colour,
 * made bright enough to read on the dark backdrop. A soft warm grey for grey art. */
+ (NSColor *)accentColorOf:(NSImage *)img;
@end
