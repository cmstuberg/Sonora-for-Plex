#import "SNArt.h"

#include <sys/stat.h>

#define MEMORY_ITEMS  160      /* images kept in memory */
#define WORKERS       3        /* parallel loads (the server scales art quickly) */
#define BACKDROP_PX   48

enum { NO_JOBS = 0, HAVE_JOBS = 1 };

static SNArt *sharedArt;

/* mkdir -p, 10.4-safe */
static void mkdirs(NSString *dir)
{
    NSString *p = @"/";
    NSEnumerator *e = [[dir pathComponents] objectEnumerator];
    NSString *c;
    while ((c = [e nextObject])) {
        p = [p stringByAppendingPathComponent:c];
        mkdir([p fileSystemRepresentation], 0755);
    }
}

/* ---- the backdrop: shrink, blur, darken (CPU, 48 x 48 px) ---- */

static void boxBlur(unsigned char *px, int w, int h, int r)
{
    unsigned char *tmp = malloc((size_t)w * h * 4);
    int x, y, c, pass;
    for (pass = 0; pass < 3; pass++) {           /* three box passes ~ a Gaussian */
        for (y = 0; y < h; y++)                  /* horizontal, edges clamped */
            for (x = 0; x < w; x++)
                for (c = 0; c < 3; c++) {
                    int k, sum = 0;
                    for (k = -r; k <= r; k++) {
                        int xx = x + k < 0 ? 0 : (x + k >= w ? w - 1 : x + k);
                        sum += px[(y * w + xx) * 4 + c];
                    }
                    tmp[(y * w + x) * 4 + c] = sum / (2 * r + 1);
                }
        for (y = 0; y < h; y++)                  /* vertical */
            for (x = 0; x < w; x++)
                for (c = 0; c < 3; c++) {
                    int k, sum = 0;
                    for (k = -r; k <= r; k++) {
                        int yy = y + k < 0 ? 0 : (y + k >= h ? h - 1 : y + k);
                        sum += tmp[(yy * w + x) * 4 + c];
                    }
                    px[(y * w + x) * 4 + c] = sum / (2 * r + 1);
                }
    }
    free(tmp);
}

static NSImage *makeBackdrop(NSImage *art)
{
    int n = BACKDROP_PX, i;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:n pixelsHigh:n
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:n * 4 bitsPerPixel:32] autorelease];
    unsigned char *px;
    NSImage *out;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [art drawInRect:NSMakeRect(0, 0, n, n) fromRect:NSZeroRect operation:NSCompositeCopy fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
    px = [rep bitmapData];
    boxBlur(px, n, n, 4);
    for (i = 0; i < n * n; i++) {
        /* a little more colour, a little darker: white text has to read on it */
        int r = px[i * 4], g = px[i * 4 + 1], b = px[i * 4 + 2];
        int l = (r * 30 + g * 59 + b * 11) / 100;
        r = l + (r - l) * 13 / 10; g = l + (g - l) * 13 / 10; b = l + (b - l) * 13 / 10;
        r = r * 7 / 10; g = g * 7 / 10; b = b * 7 / 10;
        px[i * 4] = r < 0 ? 0 : (r > 255 ? 255 : r);
        px[i * 4 + 1] = g < 0 ? 0 : (g > 255 ? 255 : g);
        px[i * 4 + 2] = b < 0 ? 0 : (b > 255 ? 255 : b);
        px[i * 4 + 3] = 255;
    }
    out = [[[NSImage alloc] initWithSize:NSMakeSize(n, n)] autorelease];
    [out addRepresentation:rep];
    return out;
}

@implementation SNArt

+ (SNArt *)shared
{
    if (!sharedArt)
        sharedArt = [[SNArt alloc] init];
    return sharedArt;
}

- (id)init
{
    if ((self = [super init])) {
        int i;
        memory = [[NSMutableDictionary alloc] init];
        order = [[NSMutableArray alloc] init];
        jobs = [[NSMutableArray alloc] init];
        inFlight = [[NSMutableSet alloc] init];
        lock = [[NSConditionLock alloc] initWithCondition:NO_JOBS];
        for (i = 0; i < WORKERS; i++)
            [NSThread detachNewThreadSelector:@selector(worker) toTarget:self withObject:nil];
    }
    return self;
}

- (void)setClient:(PKClient *)c
{
    [lock lock];
    [client autorelease];
    client = [c retain];
    [lock unlockWithCondition:[lock condition]];
}

- (void)setDirectory:(NSString *)d
{
    [dir autorelease];
    dir = [d copy];
    mkdirs(dir);
}

- (NSString *)keyFor:(NSString *)thumb size:(int)px
{
    return [NSString stringWithFormat:@"%@@%d", thumb, px];
}

- (NSString *)fileFor:(NSString *)key
{
    return [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%08x%08x.%@", (unsigned)[key hash], (unsigned)[key length] * 2654435761u,
             [key hasSuffix:@"@backdrop"] ? @"png" : @"jpg"]];
}

- (void)remember:(NSImage *)img key:(NSString *)key
{
    /* Drawn small anywhere (the accent colour's 24 px, the reflection, the widget), an
     * image keeps a cached copy at that size among its representations, and whoever
     * turns it into a CGImage later can get the small one: the blocky covers on the Cube.
     * These are kept as their pixels only. */
    [img setCacheMode:NSImageCacheNever];
    [memory setObject:img forKey:key];
    [order removeObject:key];
    [order addObject:key];
    while ([order count] > MEMORY_ITEMS) {
        [memory removeObjectForKey:[order objectAtIndex:0]];
        [order removeObjectAtIndex:0];
    }
}

- (NSImage *)lookup:(NSString *)thumb key:(NSString *)key size:(int)px for:(id)target selector:(SEL)sel
{
    NSImage *img;
    NSString *file;
    if (!thumb)
        return nil;
    if ((img = [memory objectForKey:key])) {
        [order removeObject:key];
        [order addObject:key];
        return img;
    }
    /* on disk: cheap enough to load right here for small images, else in the background */
    file = [self fileFor:key];
    if (px <= 160 || px == 0) {
        struct stat st;
        if (stat([file fileSystemRepresentation], &st) == 0 &&
            (img = [[[NSImage alloc] initWithContentsOfFile:file] autorelease])) {
            [self remember:img key:key];
            return img;
        }
    }
    [lock lock];
    [jobs insertObject:[NSDictionary dictionaryWithObjectsAndKeys:thumb, @"thumb", key, @"key",
                        [NSNumber numberWithInt:px], @"px", target, @"target",
                        NSStringFromSelector(sel), @"sel", nil] atIndex:0];   /* newest first */
    while ([jobs count] > 200)
        [jobs removeLastObject];                                              /* scrolled past */
    [lock unlockWithCondition:HAVE_JOBS];
    return nil;
}

- (NSImage *)image:(NSString *)thumb size:(int)px for:(id)target selector:(SEL)sel
{
    return [self lookup:thumb key:[self keyFor:thumb size:px] size:px for:target selector:sel];
}

- (NSImage *)backdrop:(NSString *)thumb for:(id)target selector:(SEL)sel
{
    return [self lookup:thumb key:[thumb stringByAppendingString:@"@backdrop"] size:0 for:target selector:sel];
}

- (void)deliver:(NSArray *)a        /* main thread: image, job */
{
    NSImage *img = [a objectAtIndex:0];
    NSDictionary *job = [a objectAtIndex:1];
    [self remember:img key:[job objectForKey:@"key"]];
    [inFlight removeObject:[job objectForKey:@"key"]];
    [[job objectForKey:@"target"] performSelector:NSSelectorFromString([job objectForKey:@"sel"]) withObject:img];
}

- (NSData *)fetch:(NSString *)thumb size:(int)px
{
    PKClient *c;
    PKHTTPResponse *r;
    [lock lock];
    c = [[client retain] autorelease];
    [lock unlockWithCondition:[lock condition]];
    if (!c || ![c baseURL])
        return nil;
    r = PKHTTPPerform(@"GET", [[c baseURL] stringByAppendingString:[c artPath:thumb width:px height:px]],
                      [c headers], nil, NULL);
    return [r ok] && [[r data] length] ? [r data] : nil;
}

- (void)worker
{
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSDictionary *job;
        NSString *key, *file;
        NSImage *img = nil;
        NSData *data;
        int px;

        [lock lockWhenCondition:HAVE_JOBS];
        job = [[[jobs objectAtIndex:0] retain] autorelease];
        [jobs removeObjectAtIndex:0];
        [lock unlockWithCondition:[jobs count] ? HAVE_JOBS : NO_JOBS];

        key = [job objectForKey:@"key"];
        file = [self fileFor:key];
        px = [[job objectForKey:@"px"] intValue];
        if ([[NSFileManager defaultManager] fileExistsAtPath:file])
            img = [[[NSImage alloc] initWithContentsOfFile:file] autorelease];
        if (!img && px > 0 && (data = [self fetch:[job objectForKey:@"thumb"] size:px])) {
            img = [[[NSImage alloc] initWithData:data] autorelease];
            if (img)
                [data writeToFile:file atomically:YES];
        }
        if (!img && px == 0 && (data = [self fetch:[job objectForKey:@"thumb"] size:120])) {
            NSImage *art = [[[NSImage alloc] initWithData:data] autorelease];
            if (art && (img = makeBackdrop(art))) {
                NSBitmapImageRep *rep = [[img representations] objectAtIndex:0];
                [[rep representationUsingType:NSPNGFileType properties:nil] writeToFile:file atomically:YES];
            }
        }
        if (img)
            [self performSelectorOnMainThread:@selector(deliver:) withObject:[NSArray arrayWithObjects:img, job, nil]
                                waitUntilDone:NO];
        [pool release];
    }
}

+ (NSColor *)averageColorOf:(NSImage *)img
{
    NSBitmapImageRep *rep = nil;
    NSEnumerator *e = [[img representations] objectEnumerator];
    id r;
    long sum[3] = { 0, 0, 0 };
    int x, y, n = 0;
    while ((r = [e nextObject]))
        if ([r isKindOfClass:[NSBitmapImageRep class]])
            rep = r;
    if (!rep)
        rep = [NSBitmapImageRep imageRepWithData:[img TIFFRepresentation]];
    for (y = 0; y < [rep pixelsHigh]; y += 4)
        for (x = 0; x < [rep pixelsWide]; x += 4) {
            NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
            sum[0] += (long)([c redComponent] * 255);
            sum[1] += (long)([c greenComponent] * 255);
            sum[2] += (long)([c blueComponent] * 255);
            n++;
        }
    if (!n)
        return [NSColor colorWithDeviceWhite:0.1 alpha:1];
    return [NSColor colorWithDeviceRed:sum[0] / (255.0 * n) green:sum[1] / (255.0 * n) blue:sum[2] / (255.0 * n) alpha:1];
}
+ (NSColor *)accentColorOf:(NSImage *)img
{
    int n = 24, x, y, count = 0;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:n pixelsHigh:n
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:n * 4 bitsPerPixel:32] autorelease];
    unsigned char *px;
    double best[64][4];                 /* per hue bucket: weight, r, g, b */
    int b, top = -1;
    float h, sat, val;
    memset(best, 0, sizeof best);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [img drawInRect:NSMakeRect(0, 0, n, n) fromRect:NSZeroRect operation:NSCompositeCopy fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
    px = [rep bitmapData];
    for (y = 0; y < n; y++)
        for (x = 0; x < n; x++) {
            unsigned char *p = px + (y * n + x) * 4;
            NSColor *c = [NSColor colorWithDeviceRed:p[0] / 255.0 green:p[1] / 255.0 blue:p[2] / 255.0 alpha:1];
            double w;
            [c getHue:&h saturation:&sat brightness:&val alpha:NULL];
            if (val < 0.25f || sat < 0.2f)
                continue;
            w = sat * sat * (val > 0.95f ? 0.5 : 1.0);
            b = (int)(h * 63.99f);
            best[b][0] += w;
            best[b][1] += w * p[0];
            best[b][2] += w * p[1];
            best[b][3] += w * p[2];
            count++;
        }
    for (b = 0; b < 64; b++)                      /* the strongest hue (with its neighbours) */
        if (best[b][0] > 0 && (top < 0 || best[b][0] + best[(b + 63) % 64][0] + best[(b + 1) % 64][0] >
                                          best[top][0] + best[(top + 63) % 64][0] + best[(top + 1) % 64][0]))
            top = b;
    if (top < 0 || count < 8)
        return [NSColor colorWithDeviceRed:0.86 green:0.80 blue:0.74 alpha:1];
    {
        NSColor *c = [NSColor colorWithDeviceRed:best[top][1] / best[top][0] / 255.0 green:best[top][2] / best[top][0] / 255.0
                                            blue:best[top][3] / best[top][0] / 255.0 alpha:1];
        [c getHue:&h saturation:&sat brightness:&val alpha:NULL];
        return [NSColor colorWithDeviceHue:h saturation:MIN(0.85f, MAX(0.45f, sat)) brightness:MAX(0.80f, val) alpha:1];
    }
}
@end
