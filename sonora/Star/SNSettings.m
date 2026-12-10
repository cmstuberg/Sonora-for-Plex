/* SNSettings: the Settings tab (a category of SNAppController).
 *
 * Plexamp's settings, laid out the same way: a list of areas (Account, Source, Language,
 * Experience, Playback, Downloads, Sonic Sage & AI, Debugging, About), each a page of
 * rows. A row is an NSDictionary (see SNBrowserView.h): a switch flips a default, a
 * choice opens a page of options with a tick, a chevron opens a page. Rows for what
 * isn't built yet are shown greyed with "Coming later", so nothing quietly goes missing.
 *
 * Page idents: "settings", then "set:<area>"; choices are "set-choice:<default>".
 */
#import "SNAppController.h"
#import "SNSheetView.h"
#import "SNSage.h"
#import "SNArt.h"
#include "SADSP.h"
#include <string.h>

#define VERSION   [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"]
#define BUILD     [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"]

/* the controller's own methods used here */
@interface SNAppController (SettingsUses)
- (void)push:(SNPage *)p;
- (void)load:(SNPage *)p;
- (void)crossfadeMenu;
- (void)toggleTitleBar:(id)sender;
- (void)radioThread:(PKItem *)it;
- (PKItem *)section;
- (void)resetPages;
- (NSString *)sageModelName:(NSString *)m;
- (NSString *)sageModel;
- (NSString *)apiKey:(NSString *)account source:(NSString **)src;
- (NSString *)sageKeyAccount;
- (void)resetPlaylists;
- (void)popMenu:(NSMenu *)m;
- (void)rememberPlayed:(id)item;
@end

@interface SNAppController (SettingsPrivate)
- (void)levelingReadout:(SNPage *)p;
- (void)applyAppearance;
- (BOOL)converting;
- (void)applyQuality;
@end

/* ---- rows ---- */

static NSMutableDictionary *row(NSString *t, NSString *sub, NSString *action, NSString *glyph)
{
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:t, @"title", sub ? sub : @"", @"sub", nil];
    if (action)
        [d setObject:action forKey:@"action"];
    if (glyph)
        [d setObject:glyph forKey:@"glyph"];
    return d;
}

static NSMutableDictionary *withValue(NSMutableDictionary *d, NSString *v)
{
    if (v)
        [d setObject:v forKey:@"value"];
    return d;
}

static BOOL pref(NSString *key, BOOL dflt)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    return [ud objectForKey:key] ? [ud boolForKey:key] : dflt;
}

/* a switch: clicking flips the default named */
static NSMutableDictionary *toggleRow(NSString *t, NSString *sub, NSString *key, BOOL dflt)
{
    NSMutableDictionary *d = row(t, sub, [@"set-toggle:" stringByAppendingString:key], nil);
    [d setObject:[NSNumber numberWithBool:pref(key, dflt)] forKey:@"toggle"];
    return d;
}

/* not built yet: shown, greyed */
static NSMutableDictionary *later(NSString *t, NSString *sub)
{
    NSMutableDictionary *d = row(t, sub, @"set-later", nil);
    [d setObject:[NSNumber numberWithBool:YES] forKey:@"dim"];
    [d setObject:@"Coming later" forKey:@"value"];
    return d;
}

static SNSection *rows(NSArray *r)
{
    SNSection *s = [SNSection kind:SNSecList title:nil items:r];
    s->chevron = YES;
    return s;
}

static SNSection *sheader(NSString *title, NSString *detail)
{
    SNSection *s = [SNSection kind:SNSecHeader title:title items:nil];
    s->detail = [detail copy];
    return s;
}

static SNSection *paragraph(NSString *text)
{
    SNSection *s = [SNSection kind:SNSecText title:nil items:nil];
    s->expanded = YES;
    s->payload = [text copy];
    return s;
}

static NSString *bytesText(long long b)
{
    if (b >= 1000000000LL)
        return [NSString stringWithFormat:@"%.*f GB", b % 1000000000LL ? 1 : 0, b / 1e9];
    return [NSString stringWithFormat:@"%.0f MB", b / 1e6];
}

/* ---- choices: a default and its options (shown, stored) ---- */

typedef struct { NSString *key, *title, *sub, *dflt; NSString *opts[8][2]; } SNChoice;

static const SNChoice *choiceFor(NSString *key)
{
    static SNChoice list[] = {
        { @"GridSize", @"Grid Size", @"How big pictures are in grids (Smaller and Bigger Pictures still work per list)",
          @"normal", { { @"Small", @"small" }, { @"Normal", @"normal" }, { @"Large", @"large" } } },
        { @"RatingSystem", @"Rating System", @"Stars on tracks, or none",
          @"stars", { { @"Five Stars", @"stars" }, { @"None", @"off" } } },
        { @"PreferDownloads", @"Prefer Downloaded Media", @"When a song you've downloaded plays from this Mac's copy",
          @"always", { { @"Always", @"always" }, { @"Only When Offline", @"offline" } } },
        { @"Language", @"Language", @"Sonora speaks English for now; translations are on the list for later",
          @"system", { { @"System Default", @"system" }, { @"English", @"en" } } },
        { @"LevelingPreamp", @"Leveling Preamp",
          @"Leveling brings every song to the same quiet reference loudness; the preamp raises that level. "
           "No song's peaks ever go past -1 dBFS, so a higher setting is louder without distorting; "
           "only songs whose peaks are already near the top stay where they are.",
          @"6", { { @"0 dB (the reference level, quiet)", @"0" }, { @"+3 dB", @"3" }, { @"+6 dB (Sonora's)", @"6" },
                  { @"+9 dB", @"9" }, { @"+12 dB (as loud as it gets)", @"12" } } },
        { @"SeekbarStyle", @"Seekbar Style", @"The song's waveform, or a plain bar",
          @"wave", { { @"Waveform", @"wave" }, { @"Plain", @"plain" } } },
        { @"PlaybackSpeed", @"Speed", @"Faster or slower, at the same pitch",
          @"1", { { @"0.75\u00D7", @"0.75" }, { @"0.9\u00D7", @"0.9" }, { @"1\u00D7 (as recorded)", @"1" },
                  { @"1.1\u00D7", @"1.1" }, { @"1.25\u00D7", @"1.25" }, { @"1.5\u00D7", @"1.5" }, { @"2\u00D7", @"2" } } },
        { @"QuickSkipTimes", @"Quick Skip Times", @"Back and forward, in seconds",
          @"10/30", { { @"Back 10, forward 30", @"10/30" }, { @"Back 15, forward 30", @"15/30" },
                      { @"Back 30, forward 30", @"30/30" }, { @"Back 15, forward 60", @"15/60" } } },
        { @"Theme", @"Theme", @"Dark: the cover's colours behind everything. Black: true black, the colours only in the accents",
          @"dark", { { @"Dark", @"dark" }, { @"Black", @"black" } } },
        { @"BackgroundStyle", @"Background Style", @"A blur of the cover, or a plain colour taken from it (lighter on a G4)",
          @"blur", { { @"Blurred Cover", @"blur" }, { @"Plain Colour", @"plain" } } },
        { @"BackgroundColor", @"Background Colors", @"The colour behind everything when nothing's playing",
          @"none", { { @"None (dark grey)", @"none" }, { @"Charcoal", @"charcoal" }, { @"Midnight Blue", @"midnight" },
                     { @"Deep Red", @"red" }, { @"Forest Green", @"forest" }, { @"Aubergine", @"aubergine" } } },
        { @"FontSize", @"Font Size", @"The words on the pages, and the rows that hold them",
          @"normal", { { @"Small", @"small" }, { @"Normal", @"normal" }, { @"Large", @"large" } } },
        { @"TopPlaysSize", @"Top Plays List Size", @"How many the Top Artists, Albums and Tracks lists show",
          @"25", { { @"10", @"10" }, { @"25", @"25" }, { @"50", @"50" }, { @"100", @"100" } } },
        { @"StreamConvert", @"Convert Music", @"Have the server convert songs to a smaller format as they play",
          @"never", { { @"Never (the original files)", @"never" }, { @"Away From Home", @"away" }, { @"Always", @"always" } } },
        { @"ConvertCodec", @"Conversion Format", @"Opus sounds best for its size; MP3 is lightest on the Mac",
          @"opus", { { @"Opus", @"opus" }, { @"AAC", @"aac" }, { @"MP3", @"mp3" } } },
        { @"ConvertKbps", @"Conversion Bitrate", @"Higher sounds better and takes more data",
          @"256", { { @"96 kbps", @"96" }, { @"128 kbps", @"128" }, { @"160 kbps", @"160" }, { @"192 kbps", @"192" },
                    { @"256 kbps", @"256" }, { @"320 kbps", @"320" } } },
        { @"DownloadConvert", @"Download Quality", @"Downloads as the original files, or converted (the format and bitrate set in Playback > Quality)",
          @"original", { { @"Original Files", @"original" }, { @"Converted", @"convert" } } },
        { @"RadioDegrees", @"Degrees of Separation", @"How far an artist's (or a song's) radio wanders from that artist",
          @"any", { { @"This Artist Only", @"0" }, { @"One Step (artists like it)", @"1" }, { @"Unlimited (the server's radio)", @"any" } } },
        { @"AutoplayAlbum", @"Album Direction", @"What plays after an album ends",
          @"radio", { { @"A Radio of the Last Song", @"radio" }, { @"The Artist's Next Album", @"next" }, { @"A Similar Album", @"similar" } } },
        { @"CacheBytes", @"Caching", @"Songs are kept on this Mac as they play, up to this much; the oldest go first",
          @"2147483648", { { @"500 MB", @"500000000" }, { @"1 GB", @"1073741824" }, { @"2 GB", @"2147483648" },
                           { @"5 GB", @"5368709120" }, { @"10 GB", @"10737418240" } } },
    };
    int i;
    for (i = 0; i < (int)(sizeof list / sizeof list[0]); i++)
        if ([list[i].key isEqual:key])
            return &list[i];
    return NULL;
}

static NSString *choiceValue(const SNChoice *c)
{
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:c->key];
    return v ? [v description] : c->dflt;
}

static NSString *choiceName(const SNChoice *c)
{
    NSString *v = choiceValue(c);
    int i;
    for (i = 0; i < 8 && c->opts[i][0]; i++)
        if ([c->opts[i][1] isEqual:v])
            return c->opts[i][0];
    return v;
}

static NSMutableDictionary *choiceRow(NSString *key)
{
    const SNChoice *c = choiceFor(key);
    return withValue(row(c->title, c->sub, [@"set-choice:" stringByAppendingString:key], nil), choiceName(c));
}

/* ---- the equalizer's presets (dB, 31 Hz .. 16 kHz) ---- */

typedef struct { NSString *name; float g[SA_EQ_BANDS]; } SNPreset;
static const SNPreset presets[] = {
    { @"Flat",           {  0,  0,  0,  0,  0,  0,  0,  0,  0,  0 } },
    { @"Bass Boost",     {  6,  5,  4,  2,  0,  0,  0,  0,  0,  0 } },
    { @"Bass Cut",       { -6, -5, -3, -1,  0,  0,  0,  0,  0,  0 } },
    { @"Treble Boost",   {  0,  0,  0,  0,  0,  1,  2,  4,  5,  6 } },
    { @"Treble Cut",     {  0,  0,  0,  0,  0, -1, -2, -4, -5, -6 } },
    { @"Vocal",          { -2, -2, -1,  1,  3,  4,  3,  1,  0, -1 } },
    { @"Loudness",       {  5,  4,  2,  0, -1,  0,  0,  1,  3,  4 } },
    { @"Rock",           {  4,  3,  2,  0, -1, -1,  1,  2,  3,  4 } },
    { @"Electronic",     {  4,  4,  1,  0, -2,  1,  0,  1,  3,  4 } },
    { @"Classical",      {  3,  2,  1,  1,  0,  0,  0,  1,  2,  3 } },
    { @"Acoustic",       {  3,  3,  2,  1,  1,  1,  2,  2,  2,  1 } },
    { @"Small Speakers", {  6,  5,  4,  2,  0,  0,  0,  1,  2,  2 } },
};
#define NPRESETS ((int)(sizeof presets / sizeof presets[0]))

static NSMutableArray *eqGains(void)
{
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"EQGains"];
    NSMutableArray *g = [NSMutableArray array];
    int i;
    for (i = 0; i < SA_EQ_BANDS; i++)
        [g addObject:i < (int)[saved count] ? [saved objectAtIndex:i] : [NSNumber numberWithFloat:0]];
    return g;
}

static NSString *presetName(NSArray *g)
{
    int i, b;
    for (i = 0; i < NPRESETS; i++) {
        for (b = 0; b < SA_EQ_BANDS; b++)
            if (fabsf([[g objectAtIndex:b] floatValue] - presets[i].g[b]) > 0.01f)
                break;
        if (b == SA_EQ_BANDS)
            return presets[i].name;
    }
    return @"Custom";
}

@implementation SNAppController (Settings)

- (BOOL)settingsShown
{
    NSString *i = [browser page]->ident;
    return [i isEqual:@"settings"] || [i hasPrefix:@"set:"] || [i hasPrefix:@"set-choice:"];
}

- (void)reloadSettings
{
    SNPage *p = [browser page];
    if (p && [self settingsShown]) {
        float keep = p->scroll;
        [self load:p];
        p->scroll = keep;
    }
}

/* ---- applying ---- */

- (void)applyEqualizer
{
    [player setEqualizer:pref(@"EQOn", NO) gains:eqGains() preamp:0];
}

- (void)applyLeveling
{
    [player setLeveling:leveling preamp:[choiceValue(choiceFor(@"LevelingPreamp")) doubleValue]];
}

- (void)applyLocalFiles
{
    BOOL use = offline || ![choiceValue(choiceFor(@"PreferDownloads")) isEqual:@"offline"];
    [cache setLocalFiles:use ? [downloads localFiles] : [NSDictionary dictionary]];
}

- (void)applyBrowserSettings
{
    NSString *g = choiceValue(choiceFor(@"GridSize"));
    [browser setOneClickPlay:pref(@"OneClickPlay", NO)];
    [browser setPreviewButtons:pref(@"PreviewButtons", NO)];
    [browser setShowRatings:![choiceValue(choiceFor(@"RatingSystem")) isEqual:@"off"]];
    [browser setGridScale:[g isEqual:@"small"] ? 0.78f : ([g isEqual:@"large"] ? 1.3f : 1)];
}

- (void)applyNowPlayingOptions
{
    NSArray *times = [choiceValue(choiceFor(@"QuickSkipTimes")) componentsSeparatedByString:@"/"];
    PKTrack *t = [player currentTrack];
    BOOL longTrack = t && [t duration] > 20 * 60;
    BOOL skip = pref(@"QuickSkip", NO) || (pref(@"LongForm", NO) && longTrack);
    [nowView setOptions:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:pref(@"NPCodecRating", YES)], @"codecRating",
        [NSNumber numberWithBool:pref(@"NPVolume", YES)], @"volume",
        [NSNumber numberWithBool:pref(@"NPYear", YES)], @"year",
        [NSNumber numberWithBool:pref(@"SideBySide", YES)], @"sideBySide",
        [NSNumber numberWithBool:[choiceValue(choiceFor(@"SeekbarStyle")) isEqual:@"plain"]], @"plainSeek",
        [NSNumber numberWithBool:skip], @"skip",
        [NSNumber numberWithInt:[times count] == 2 ? [[times objectAtIndex:0] intValue] : 10], @"back",
        [NSNumber numberWithInt:[times count] == 2 ? [[times objectAtIndex:1] intValue] : 30], @"forward", nil]];
    if (t)
        [nowView showTrack:t];                          /* the year, as set */
}

- (void)applySpeed
{
    [player setSpeed:pref(@"SpeedOn", NO) ? [choiceValue(choiceFor(@"PlaybackSpeed")) doubleValue] : 1];
}

- (void)applySettingsAtLaunch
{
    [player setLimiter:pref(@"Limiter", YES)];
    [self applySpeed];
    [self applyAppearance];
    [self applyQuality];
    [self applyNowPlayingOptions];
    NSString *uid = [[NSUserDefaults standardUserDefaults] stringForKey:@"OutputDevice"];
    [self applyEqualizer];
    [self applyLeveling];
    [self applyBrowserSettings];
    if ([uid length] && ![player setOutputDeviceUID:uid])
        NSLog(@"Sonora: the chosen output (%@) isn't here; playing through the system's output", uid);
}

/* the queue ran out: keep going with the last song's radio (Autoplay) */
- (void)queueEnded
{
    PKTrack *t = [player currentTrack];
    if (!pref(@"Autoplay", NO) || stoppedByUser || offline || [player isLocal] || [player repeatAll] || !t)
        return;
    {   /* an album played through: Album Direction */
        NSString *dir = choiceValue(choiceFor(@"AutoplayAlbum")), *album = [t string:@"parentRatingKey"];
        NSEnumerator *e = [[player items] objectEnumerator];
        PKTrack *x;
        BOOL oneAlbum = album != nil && [[player items] count] > 1;
        while (oneAlbum && (x = [e nextObject]))
            if (![[x string:@"parentRatingKey"] isEqual:album])
                oneAlbum = NO;
        if (oneAlbum && ![dir isEqual:@"radio"]) {
            [browser setStatus:[dir isEqual:@"next"] ? @"Autoplay: the artist's next album" : @"Autoplay: a similar album"];
            [NSThread detachNewThreadSelector:@selector(autoplayAlbumThread:) toTarget:self
                                   withObject:[NSArray arrayWithObjects:t, dir, nil]];
            return;
        }
    }
    [browser setStatus:@"Autoplay: playing a radio of the last song"];
    [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self withObject:t];
}

static int byYear(id a, id b, void *ctx)             /* oldest first */
{
    int x = [a year], y = [b year];
    return x < y ? NSOrderedAscending : (x > y ? NSOrderedDescending : NSOrderedSame);
}

/* the artist's next album (by year, round to the first), or the most similar one */
- (void)autoplayAlbumThread:(NSArray *)a                /* last track, "next" | "similar" */
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    PKTrack *t = [a objectAtIndex:0];
    NSString *album = [t string:@"parentRatingKey"], *pick = nil;
    PKClient *c = [session client];
    if ([[a objectAtIndex:1] isEqual:@"next"] && [t string:@"grandparentRatingKey"]) {
        NSArray *albums = [[c children:[t string:@"grandparentRatingKey"]] sortedArrayUsingFunction:byYear context:NULL];
        int i, n = (int)[albums count];
        for (i = 0; i < n; i++)
            if ([[[albums objectAtIndex:i] ratingKey] isEqual:album]) {
                pick = [[albums objectAtIndex:(i + 1) % n] ratingKey];
                break;
            }
        if (n < 2)
            pick = nil;
    } else {
        NSDictionary *mc = [c request:@"GET" path:[NSString stringWithFormat:@"/library/metadata/%@/similar?limit=5", album] query:nil];
        NSEnumerator *e = [[PKItem itemsFromContainer:mc] objectEnumerator];
        PKItem *x;
        while (!pick && (x = [e nextObject]))
            if ([x itemType] == PKTypeAlbum && ![[x ratingKey] isEqual:album])
                pick = [x ratingKey];
    }
    {
        PKItem *meta = pick ? [c metadata:pick] : nil;        /* for Recently Played: its name and cover */
        [self performSelectorOnMainThread:@selector(gotAutoplayAlbum:)
                               withObject:meta ? [NSArray arrayWithObjects:meta, t, nil] : [NSArray arrayWithObject:t] waitUntilDone:NO];
    }
    [pool release];
}

- (void)gotAutoplayAlbum:(NSArray *)a                   /* the album (or none), last track */
{
    if ([a count] < 2) {                                /* none: a radio, after all */
        [NSThread detachNewThreadSelector:@selector(radioThread:) toTarget:self withObject:[a lastObject]];
        return;
    }
    PKItem *album = [a objectAtIndex:0];
    if (pref(@"AutoplayRecents", YES))
        [self rememberPlayed:album];
    [player playURI:[[session client] libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", [album ratingKey]]]
            shuffle:NO startAt:nil];
}

/* ---- the account, the libraries (worker threads) ---- */

- (void)accountThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *a = [session fetchAccount];
    [self performSelectorOnMainThread:@selector(gotAccount:) withObject:a ? a : (id)[NSNull null] waitUntilDone:NO];
    [pool release];
}

- (void)gotAccount:(id)a
{
    if ([[browser page]->ident isEqual:@"settings"] || [[browser page]->ident isEqual:@"set:account"])
        [self reloadSettings];
}

/* every server at once, each shown as it answers (one that doesn't costs a few seconds) */
- (void)librariesThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *servers = [session fetchServers];
    NSEnumerator *e = [servers objectEnumerator];
    NSDictionary *res;
    [self performSelectorOnMainThread:@selector(serversToAsk:) withObject:[NSNumber numberWithInt:(int)[servers count]]
                        waitUntilDone:YES];
    while ((res = [e nextObject]))
        [NSThread detachNewThreadSelector:@selector(serverThread:) toTarget:self withObject:res];
    [pool release];
}

- (void)serverThread:(NSDictionary *)res
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSTimeInterval t0 = [NSDate timeIntervalSinceReferenceDate];
    NSArray *libs = [session librariesOn:res];
    NSLog(@"Sonora: Source: %@ (%d addresses) %@ in %.1fs", [res objectForKey:@"name"],
          (int)[[res objectForKey:@"connections"] count], libs ? [NSString stringWithFormat:@"%d music libraries", (int)[libs count]]
          : @"didn't answer", [NSDate timeIntervalSinceReferenceDate] - t0);
    [self performSelectorOnMainThread:@selector(gotLibraries:) withObject:libs ? libs : [NSArray array] waitUntilDone:NO];
    [pool release];
}

- (void)serversToAsk:(NSNumber *)n
{
    serversLeft = [n intValue];
    [libraries release];
    libraries = [[NSArray alloc] init];
    librariesBusy = serversLeft > 0;
    if ([[browser page]->ident isEqual:@"set:source"])
        [self reloadSettings];
}

static int byServer(id a, id b, void *ctx)
{
    BOOL oa = [[a objectForKey:@"owned"] boolValue], ob = [[b objectForKey:@"owned"] boolValue];
    if (oa != ob)
        return oa ? NSOrderedAscending : NSOrderedDescending;
    return [[a objectForKey:@"server"] caseInsensitiveCompare:[b objectForKey:@"server"]];
}

- (void)gotLibraries:(NSArray *)libs                  /* one server's */
{
    NSMutableArray *all = [NSMutableArray arrayWithArray:libraries ? libraries : [NSArray array]];
    [all addObjectsFromArray:libs];
    [all sortUsingFunction:byServer context:NULL];
    [libraries release];
    libraries = [all copy];
    librariesBusy = --serversLeft > 0;
    if ([[browser page]->ident isEqual:@"set:source"])
        [self reloadSettings];
}

/* ---- pages ---- */

static int keyState;          /* the Sage key: 0 not checked, 1 checking, 2 none, 3 set */

- (void)forgetKeyState { keyState = 0; }

- (void)keyStateThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    BOOL have = [self apiKey:[self sageKeyAccount] source:NULL] != nil;
    [self performSelectorOnMainThread:@selector(gotKeyState:) withObject:[NSNumber numberWithBool:have] waitUntilDone:NO];
    [pool release];
}

- (void)gotKeyState:(NSNumber *)have
{
    keyState = [have boolValue] ? 3 : 2;
    if ([[browser page]->ident isEqual:@"settings"])
        [self reloadSettings];
}

- (void)fillSettingsRoot:(SNPage *)p
{
    NSDictionary *acct = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"PlexAccount"];
    NSString *who = [acct objectForKey:@"username"] ? [acct objectForKey:@"username"] : [acct objectForKey:@"title"];
    NSString *src = [self section] ? [NSString stringWithFormat:@"%@ (%@)", [[self section] title], [session serverName]]
                                   : ([session serverName] ? [session serverName] : @"Not connected");
    NSMutableDictionary *a = row(@"Account", who ? who : ([session hasAccount] ? @"Signed in to Plex" : @"Not signed in"),
                                 @"set:account", @"person");
    NSMutableArray *r = [NSMutableArray array];
    if ([acct objectForKey:@"thumb"])
        [a setObject:[acct objectForKey:@"thumb"] forKey:@"avatar"];
    if (!accountAsked && [session hasAccount] && !offline) {
        accountAsked = YES;
        [NSThread detachNewThreadSelector:@selector(accountThread) toTarget:self withObject:nil];
    }
    [r addObject:a];
    [r addObject:row(@"Source", offline ? @"Offline: your downloads" : src, @"set:source", @"library")];
    [r addObject:row(@"Language", choiceName(choiceFor(@"Language")), @"set:language", @"globe")];
    [r addObject:row(@"Experience", @"How Sonora looks and behaves", @"set:experience", @"sliders")];
    [r addObject:row(@"Playback", @"Output, equalizer, leveling, fades, caching", @"set:playback", @"speaker")];
    [r addObject:row(@"Downloads", @"When this Mac's copies are used", @"set:downloads", @"download")];
    if (keyState == 0) {                               /* the keychain can stop to ask: never on this thread */
        keyState = 1;
        [NSThread detachNewThreadSelector:@selector(keyStateThread) toTarget:self withObject:nil];
    }
    [r addObject:row(@"Sonic Sage & AI DJ", [NSString stringWithFormat:@"%@; %@", [self sageModelName:[self sageModel]],
                                              keyState == 3 ? @"key set" : (keyState == 2 ? @"no API key yet" : @"checking the key\u2026")],
                     @"aisettings", @"sparkle")];
    [r addObject:row(@"Debugging", @"Logs and the engine's numbers", @"set:debug", @"bug")];
    [r addObject:row(@"About", [NSString stringWithFormat:@"Sonora %@", VERSION], @"set:about", @"info")];
    [p add:rows(r)];
}

- (void)fillAccount:(SNPage *)p
{
    NSDictionary *acct = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"PlexAccount"];
    NSString *who = [acct objectForKey:@"username"] ? [acct objectForKey:@"username"] : [acct objectForKey:@"title"];
    NSMutableDictionary *me = row(who ? who : @"Your Plex account",
                                  [session hasAccount] ? @"Signed in to Plex on this Mac" : @"Not signed in", nil, @"person");
    NSMutableDictionary *out = row(@"Sign Out", nil, @"signout", nil);
    SNSection *s;
    if ([acct objectForKey:@"thumb"])
        [me setObject:[acct objectForKey:@"thumb"] forKey:@"thumb"];
    [me setObject:[NSNumber numberWithBool:YES] forKey:@"nochev"];
    s = rows([NSArray arrayWithObject:me]);
    s->round = YES;
    [p add:s];
    [out setObject:[NSNumber numberWithBool:YES] forKey:@"button"];
    [p add:rows([NSArray arrayWithObject:out])];
    [p add:paragraph(@"Signing out forgets this Mac's sign-in and server. Your downloads and settings stay.")];
}

- (void)fillSource:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    NSString *url = [[session client] baseURL], *key = [[self section] key];
    int i;
    if ([libraries count] && !(librariesBusy && [libraries count] < [sections count])) {
        for (i = 0; i < (int)[libraries count]; i++) {
            NSDictionary *l = [libraries objectAtIndex:i];
            NSMutableDictionary *d = row([l objectForKey:@"title"],
                                         [[l objectForKey:@"owned"] boolValue] ? [l objectForKey:@"server"]
                                         : [NSString stringWithFormat:@"%@ (shared with you)", [l objectForKey:@"server"]],
                                         [NSString stringWithFormat:@"set-lib:%d", i], nil);
            BOOL here = [[l objectForKey:@"url"] isEqual:url] && [[l objectForKey:@"key"] isEqual:key];
            [d setObject:[NSNumber numberWithBool:here] forKey:@"checked"];
            [r addObject:d];
        }
    } else {                                           /* this server's, until the rest come */
        for (i = 0; i < (int)[sections count]; i++) {
            NSMutableDictionary *d = row([[sections objectAtIndex:i] title], [session serverName],
                                         [NSString stringWithFormat:@"set-sec:%d", i], nil);
            [d setObject:[NSNumber numberWithBool:i == sectionIndex] forKey:@"checked"];
            [r addObject:d];
        }
    }
    [p add:rows(r)];
    if ((!libraries || librariesBusy) && !offline) {
        [p add:[SNSection kind:SNSecFooter title:@"Looking for the other servers you can reach\u2026" items:nil]];
        if (!libraries && !librariesBusy) {
            librariesBusy = YES;
            [NSThread detachNewThreadSelector:@selector(librariesThread) toTarget:self withObject:nil];
        }
    } else if (offline)
        [p add:[SNSection kind:SNSecFooter title:@"Offline: the server's libraries come back when it answers." items:nil]];
}

- (void)fillChoice:(SNPage *)p key:(NSString *)key
{
    const SNChoice *c = choiceFor(key);
    NSMutableArray *r = [NSMutableArray array];
    NSString *v = choiceValue(c);
    int i;
    for (i = 0; i < 8 && c->opts[i][0]; i++) {
        NSMutableDictionary *d = row(c->opts[i][0], nil, [NSString stringWithFormat:@"set-pick:%@=%@", key, c->opts[i][1]], nil);
        [d setObject:[NSNumber numberWithBool:[c->opts[i][1] isEqual:v]] forKey:@"checked"];
        [r addObject:d];
    }
    [p add:rows(r)];
    if ([key isEqual:@"LevelingPreamp"])
        [self levelingReadout:p];
    if ([key isEqual:@"CacheBytes"])
        [p add:[SNSection kind:SNSecFooter title:[NSString stringWithFormat:@"In use now: %@. Downloads don't count; they're kept apart.",
                                                  bytesText([cache bytesUsed])] items:nil]];
    if (c->sub)
        [p add:paragraph(c->sub)];
}

- (void)fillExperience:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    [r addObject:row(@"Appearance", @"The window and its title bar", @"set:appearance", nil)];
    [r addObject:row(@"Player", @"How Now Playing looks", @"set:player", nil)];
    [r addObject:row(@"Home Screen", @"Which shelves Home shows, and in what order", @"set:home", nil)];
    [r addObject:choiceRow(@"GridSize")];
    [r addObject:choiceRow(@"FontSize")];
    [r addObject:choiceRow(@"RatingSystem")];
    [r addObject:toggleRow(@"Show Album Codec Badges", @"FLAC 44.1 / 16 and the like, on an album's page", @"CodecBadges", YES)];
    [r addObject:toggleRow(@"Show Popular Tracks", @"Mark an album's most played tracks", @"ShowPopularTracks", YES)];
    [r addObject:choiceRow(@"TopPlaysSize")];
    [r addObject:toggleRow(@"Show Preview Buttons", @"A button on each song: 30 seconds from its middle, the queue paused meanwhile",
                           @"PreviewButtons", NO)];
    [r addObject:toggleRow(@"Search All Libraries", @"Search every music library on the server, not just this one",
                           @"SearchAllLibraries", NO)];
    [r addObject:toggleRow(@"Show Playlists from All Libraries", @"Else only the playlists of this library",
                           @"AllPlaylists", YES)];
    [r addObject:toggleRow(@"1-Click Playback", @"One click on a song plays it (else a double-click)", @"OneClickPlay", NO)];
    [r addObject:toggleRow(@"Sync Recent Plays", @"Recently Played on Home also shows albums you played on other players "
                           "(from your server's play history)", @"SyncRecentPlays", YES)];
    [r addObject:row(@"Desktop Integration", @"The Dashboard widget", @"set:desktop", nil)];
    [r addObject:withValue(row(@"Player Name", @"What your server and other players call this Mac", @"set-name", nil),
                           [session deviceName])];
    [p add:rows(r)];
}

/* ---- the Dashboard widget: inside the app, installed by Dashboard itself ---- */

- (NSString *)bundledWidget { return [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"Sonora.wdgt"]; }

- (NSString *)installedWidget
{
    NSString *w = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Widgets/Sonora.wdgt"];
    return [[NSFileManager defaultManager] fileExistsAtPath:w] ? w : nil;
}

static int widgetVersion(NSString *w)
{
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[w stringByAppendingPathComponent:@"Info.plist"]];
    return [[d objectForKey:@"CFBundleVersion"] intValue];
}

- (void)fillDesktop:(SNPage *)p
{
    NSString *have = [self installedWidget], *mine = [self bundledWidget];
    BOOL newer = have && widgetVersion(mine) > widgetVersion(have);
    NSMutableArray *r = [NSMutableArray array];
    NSMutableDictionary *d;
    if (!have)
        d = withValue(row(@"Install the Dashboard Widget", @"Play, pause, skip and the cover, in Dashboard",
                          @"set-widget", nil), @"Not installed");
    else if (newer)
        d = withValue(row(@"Update the Dashboard Widget", @"This Sonora has a newer one", @"set-widget", nil), @"Older");
    else
        d = withValue(row(@"Show the Widget in Dashboard", @"Adds another one if it's already there", @"set-widget-show", nil),
                      @"Installed");
    [r addObject:d];
    if (have)
        [r addObject:row(@"Remove the Widget", @"Moves it to the Trash", @"set-widget-remove", nil)];
    [p add:rows(r)];
    [p add:paragraph(@"Dashboard asks first, then puts the widget in your Widgets folder and on the Dashboard. "
                      "It shows what's playing and its cover, and plays, pauses and skips without bringing "
                      "Sonora forward. Sonora needs to be open for it to work.")];
}

/* the shelves, in Home's order: chosen ones first, then the rest as the server lists them */
- (NSArray *)homeShelves
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *sec = [[self section] key];
    NSArray *seen = [[ud dictionaryForKey:@"HomeHubsSeen"] objectForKey:sec ? sec : @""];
    NSArray *order = [[[ud dictionaryForKey:@"HomeLayout"] objectForKey:sec ? sec : @""] objectForKey:@"order"];
    NSMutableArray *out = [NSMutableArray array];
    NSEnumerator *e = [order objectEnumerator];
    NSString *ident;
    NSDictionary *h;
    while ((ident = [e nextObject])) {
        NSEnumerator *se = [seen objectEnumerator];
        while ((h = [se nextObject]))
            if ([[h objectForKey:@"id"] isEqual:ident])
                [out addObject:h];
    }
    e = [seen objectEnumerator];
    while ((h = [e nextObject]))
        if (![out containsObject:h])
            [out addObject:h];
    return out;
}

- (void)fillHomeScreen:(SNPage *)p
{
    NSString *sec = [[self section] key];
    NSArray *hidden = [[[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"HomeLayout"] objectForKey:sec ? sec : @""]
                       objectForKey:@"hidden"];
    NSArray *shelves = [self homeShelves];
    NSMutableArray *r = [NSMutableArray array];
    int i;
    [p add:sheader([NSString stringWithFormat:@"Editing %@ (on %@)", [[self section] title] ? [[self section] title] : @"",
                    [session serverName] ? [session serverName] : @""], @"Each library has its own")];
    for (i = 0; i < (int)[shelves count]; i++) {
        NSDictionary *h = [shelves objectAtIndex:i];
        BOOL off = [hidden containsObject:[h objectForKey:@"id"]];
        NSMutableDictionary *d = withValue(row([h objectForKey:@"title"], off ? @"Hidden from Home" : nil,
                                               [NSString stringWithFormat:@"set-shelf:%d", i], nil), off ? @"Hidden" : @"Shown");
        [r addObject:d];
    }
    if (![shelves count])
        [p note:@"Open Home once, then come back: its shelves are listed here"];
    else
        [p add:rows(r)];
    [p add:paragraph(@"Click a shelf to show or hide it, or move it up or down.")];
}

- (void)shelfMenu:(int)i
{
    NSArray *shelves = [self homeShelves];
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSString *sec = [[self section] key];
    NSArray *hidden = [[[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"HomeLayout"] objectForKey:sec] objectForKey:@"hidden"];
    NSDictionary *h;
    NSMenuItem *it;
    if (i < 0 || i >= (int)[shelves count])
        return;
    h = [shelves objectAtIndex:i];
    [[m addItemWithTitle:[h objectForKey:@"title"] action:nil keyEquivalent:@""] setEnabled:NO];
    it = [m addItemWithTitle:[hidden containsObject:[h objectForKey:@"id"]] ? @"Show on Home" : @"Hide from Home"
                      action:@selector(shelfAction:) keyEquivalent:@""];
    [it setTarget:self];
    [it setTag:i * 10];
    if (i > 0) {
        it = [m addItemWithTitle:@"Move Up" action:@selector(shelfAction:) keyEquivalent:@""];
        [it setTarget:self];
        [it setTag:i * 10 + 1];
    }
    if (i + 1 < (int)[shelves count]) {
        it = [m addItemWithTitle:@"Move Down" action:@selector(shelfAction:) keyEquivalent:@""];
        [it setTarget:self];
        [it setTag:i * 10 + 2];
    }
    [self popMenu:m];
}

- (void)shelfAction:(id)sender
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *sec = [[self section] key];
    NSMutableArray *ids = [NSMutableArray arrayWithArray:[[self homeShelves] valueForKey:@"id"]];
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[ud dictionaryForKey:@"HomeLayout"]];
    NSMutableDictionary *mine = [NSMutableDictionary dictionaryWithDictionary:[all objectForKey:sec]];
    NSMutableArray *hidden = [NSMutableArray arrayWithArray:[mine objectForKey:@"hidden"]];
    int i = (int)[sender tag] / 10, what = (int)[sender tag] % 10;
    NSString *ident;
    if (!sec || i >= (int)[ids count])
        return;
    ident = [ids objectAtIndex:i];
    if (what == 0) {
        if ([hidden containsObject:ident])
            [hidden removeObject:ident];
        else
            [hidden addObject:ident];
    } else {
        int j = what == 1 ? i - 1 : i + 1;
        [ids exchangeObjectAtIndex:i withObjectAtIndex:j];
    }
    [mine setObject:ids forKey:@"order"];
    [mine setObject:hidden forKey:@"hidden"];
    [all setObject:mine forKey:sec];
    [ud setObject:all forKey:@"HomeLayout"];
    [stacks[SNTabHome] removeAllObjects];               /* Home is built again when shown */
    [self reloadSettings];
}

- (void)fillRadio:(SNPage *)p
{
    [p add:rows([NSArray arrayWithObjects:choiceRow(@"RadioDegrees"),
                 later(@"Include External Media", @"Songs from servers shared with you, alongside your own"), nil])];
}

- (void)fillAutoplay:(SNPage *)p
{
    [p add:rows([NSArray arrayWithObjects:
                 toggleRow(@"Enabled", @"When the queue runs out, keep the music going", @"Autoplay", NO),
                 choiceRow(@"AutoplayAlbum"),
                 toggleRow(@"Add to Recent Plays", @"What Autoplay starts shows in Home's Recently Played", @"AutoplayRecents", YES), nil])];
}

- (void)fillQuality:(SNPage *)p
{
    [p add:rows([NSArray arrayWithObjects:choiceRow(@"StreamConvert"), choiceRow(@"ConvertCodec"), choiceRow(@"ConvertKbps"), nil])];
    [p add:paragraph([NSString stringWithFormat:@"Away from home means Sonora reaches your server over the internet (now: %@). "
                      "Converted songs take a moment longer to start; downloads you've kept always play as they are.",
                      [self converting] ? @"converting" : @"original files"])];
}

/* the server converts as Quality says: now? (at home: a plain http address on the LAN) */
- (BOOL)converting
{
    NSString *mode = choiceValue(choiceFor(@"StreamConvert"));
    BOOL away = ![[[session client] baseURL] hasPrefix:@"http://"];
    return [mode isEqual:@"always"] || ([mode isEqual:@"away"] && away);
}

- (void)applyQuality
{
    if ([self converting])
        [cache setConversion:choiceValue(choiceFor(@"ConvertCodec")) kbps:[choiceValue(choiceFor(@"ConvertKbps")) intValue]];
    else
        [cache setConversion:nil kbps:0];
}

- (void)fillPlayer:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    [r addObject:toggleRow(@"Show Codec and Rating", @"The file's format and your stars, under the title", @"NPCodecRating", YES)];
    [r addObject:toggleRow(@"Show Volume Control", @"Sonora's own volume slider", @"NPVolume", YES)];
    [r addObject:choiceRow(@"SeekbarStyle")];
    [r addObject:toggleRow(@"Side by Side Layout", @"The queue beside the player (else the queue takes the whole window)",
                           @"SideBySide", YES)];
    [r addObject:toggleRow(@"Show Album Year", @"After the album's name", @"NPYear", YES)];
    [r addObject:toggleRow(@"Show Full Player", @"Open Now Playing when you start playing something", @"ShowFullPlayer", NO)];
    [r addObject:toggleRow(@"Music Playback Speed", @"Lets you play faster or slower, at the same pitch", @"SpeedOn", NO)];
    if (pref(@"SpeedOn", NO))
        [r addObject:choiceRow(@"PlaybackSpeed")];
    [r addObject:toggleRow(@"Use Long-form Controls", @"For tracks over 20 minutes: skip buttons, and they start where you left off",
                           @"LongForm", NO)];
    [r addObject:toggleRow(@"Music Quick Skip", @"Skip back and forward within a song", @"QuickSkip", NO)];
    [r addObject:choiceRow(@"QuickSkipTimes")];
    [p add:rows(r)];
}

static NSColor *backgroundColorFor(NSString *k)
{
    if ([k isEqual:@"charcoal"])  return [NSColor colorWithDeviceRed:0.16 green:0.16 blue:0.17 alpha:1];
    if ([k isEqual:@"midnight"])  return [NSColor colorWithDeviceRed:0.07 green:0.10 blue:0.22 alpha:1];
    if ([k isEqual:@"red"])       return [NSColor colorWithDeviceRed:0.28 green:0.05 blue:0.06 alpha:1];
    if ([k isEqual:@"forest"])    return [NSColor colorWithDeviceRed:0.06 green:0.18 blue:0.10 alpha:1];
    if ([k isEqual:@"aubergine"]) return [NSColor colorWithDeviceRed:0.20 green:0.07 blue:0.20 alpha:1];
    return nil;
}

- (void)applyAppearance
{
    NSString *f = choiceValue(choiceFor(@"FontSize"));
    SNSetBackdropMode([choiceValue(choiceFor(@"Theme")) isEqual:@"black"] ? SNBackdropBlack :
                      ([choiceValue(choiceFor(@"BackgroundStyle")) isEqual:@"plain"] ? SNBackdropPlain : SNBackdropBlur));
    SNSetBackdropColor(backgroundColorFor(choiceValue(choiceFor(@"BackgroundColor"))), pref(@"PreferCustomBackground", NO));
    [browser setFontScale:[f isEqual:@"small"] ? 0.9f : ([f isEqual:@"large"] ? 1.15f : 1)];
    [nowView refreshArt];
    [nowBar refreshArt];
    [browser refreshArt];
}

- (void)fillAppearance:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    [r addObject:choiceRow(@"Theme")];
    [r addObject:choiceRow(@"BackgroundStyle")];
    [r addObject:choiceRow(@"BackgroundColor")];
    [r addObject:toggleRow(@"Prefer Custom Backgrounds", @"Use the Background Color even while something's playing",
                           @"PreferCustomBackground", NO)];
    [p add:rows(r)];
    NSMutableDictionary *t = row(@"Show Title Bar", @"Else Sonora draws its own window buttons, and the top drags it",
                                 @"set-titlebar", nil);
    [t setObject:[NSNumber numberWithBool:titleBar] forKey:@"toggle"];
    [p add:rows([NSArray arrayWithObject:t])];
}

- (NSString *)outputName
{
    NSString *uid = [[NSUserDefaults standardUserDefaults] stringForKey:@"OutputDevice"];
    NSEnumerator *e = [[SNPlayer outputDevices] objectEnumerator];
    NSDictionary *d;
    if (![uid length])
        return @"Follows the system's output";
    while ((d = [e nextObject]))
        if ([[d objectForKey:@"uid"] isEqual:uid])
            return [d objectForKey:@"name"];
    return @"Not connected: playing through the system's output";
}

- (void)fillPlayback:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    int xf = [[NSUserDefaults standardUserDefaults] integerForKey:@"Crossfade"];
    NSMutableDictionary *d;
    [r addObject:row(@"Audio Output", [self outputName], @"set:output", nil)];
    [r addObject:withValue(row(@"Quality", @"Have the server convert songs, at home or away", @"set:quality", nil),
                           choiceName(choiceFor(@"StreamConvert")))];
    [r addObject:withValue(row(@"Loudness Leveling", @"Every song at the same loudness, by your server's analysis",
                               @"set:leveling", nil), leveling ? @"On" : @"Off")];
    [r addObject:withValue(row(@"Crossfade", @"Between songs (never within an album)", @"crossfade", nil),
                           xf > 0 ? [NSString stringWithFormat:@"%d seconds", xf] : @"Off")];
    [r addObject:toggleRow(@"Sweet Fades", @"Each fade follows the song's own ending, up to the crossfade length",
                           @"SweetFades", YES)];
    d = withValue(row(@"Downmix to Stereo", @"Files with more than two channels are mixed down to two", nil, nil), @"Always");
    [d setObject:[NSNumber numberWithBool:YES] forKey:@"nochev"];
    [r addObject:d];
    [r addObject:withValue(row(@"Equalizer", @"Ten bands, with presets", @"set:eq", nil),
                           pref(@"EQOn", NO) ? presetName(eqGains()) : @"Off")];
    [r addObject:later(@"Remote Control", @"Control other players, and let them control this one")];
    [r addObject:withValue(row(@"Radio", @"How far stations wander", @"set:radio", nil), choiceName(choiceFor(@"RadioDegrees")))];
    [r addObject:withValue(row(@"Autoplay", @"Keep the music going when the queue runs out", @"set:autoplay", nil),
                           pref(@"Autoplay", NO) ? @"On" : @"Off")];
    [r addObject:withValue(choiceRow(@"CacheBytes"), bytesText([choiceValue(choiceFor(@"CacheBytes")) longLongValue]))];
    [p add:rows(r)];
}

- (void)fillOutput:(SNPage *)p
{
    NSString *uid = [[NSUserDefaults standardUserDefaults] stringForKey:@"OutputDevice"];
    NSMutableArray *r = [NSMutableArray array];
    NSEnumerator *e = [[SNPlayer outputDevices] objectEnumerator];
    NSDictionary *dev;
    NSMutableDictionary *d = row(@"Follows System Output", @"Whatever Sound preferences has chosen, even when it changes",
                                 @"set-out:", nil);
    [d setObject:[NSNumber numberWithBool:![uid length]] forKey:@"checked"];
    [r addObject:d];
    while ((dev = [e nextObject])) {
        d = row([dev objectForKey:@"name"], nil, [@"set-out:" stringByAppendingString:[dev objectForKey:@"uid"]], nil);
        [d setObject:[NSNumber numberWithBool:[[dev objectForKey:@"uid"] isEqual:uid]] forKey:@"checked"];
        [r addObject:d];
    }
    [p add:rows(r)];
}

/* what leveling is doing to the playing song (the Leveling and Preamp pages) */
- (void)levelingReadout:(SNPage *)p
{
    PKTrack *now = [player currentTrack];
    const sa_status *st = [player status];
    if (now && st && (st->state == SA_PLAYING || st->state == SA_PAUSED)) {   /* what it's doing to this song */
        NSString *line;
        double want = [now hasLoudness] ? [now gain] + [choiceValue(choiceFor(@"LevelingPreamp")) doubleValue] : 0;
        if (!leveling)
            line = [NSString stringWithFormat:@"\u201C%@\u201D plays as it was mastered (0 dB): leveling is off.", [now title]];
        else if (![now hasLoudness])
            line = [NSString stringWithFormat:@"\u201C%@\u201D hasn't been analysed by your server, so it plays as it was mastered.",
                    [now title]];
        else if (st->applied_gain_db < want - 0.2 && st->applied_gain_db < 0.5)
            line = [NSString stringWithFormat:@"\u201C%@\u201D plays at %+.1f dB: its own peaks stop it going louder "
                    "without distorting (it would be %+.1f dB).", [now title], st->applied_gain_db, want];
        else
            line = [NSString stringWithFormat:@"\u201C%@\u201D plays at %+.1f dB.", [now title], st->applied_gain_db];
        [p add:[SNSection kind:SNSecFooter title:line items:nil]];
    }
}

- (void)fillLeveling:(SNPage *)p
{
    NSMutableDictionary *t = row(@"Loudness Leveling", @"Uses the loudness your server measured for each song and album",
                                 @"set-leveling", nil);
    NSMutableDictionary *pre = choiceRow(@"LevelingPreamp");
    [t setObject:[NSNumber numberWithBool:leveling] forKey:@"toggle"];
    if (!leveling)
        [pre setObject:@"Turn Loudness Leveling on to use it" forKey:@"sub"];
    [p add:rows([NSArray arrayWithObjects:t, pre,
                 toggleRow(@"Limiter", @"Catches peaks instead of turning songs and equalizer boosts down: louder, never clipping",
                           @"Limiter", YES), nil])];
    [self levelingReadout:p];
    [p add:paragraph(@"Neighbouring songs from one album keep the album's own levels, so quiet tracks stay quiet; "
                      "songs from different albums are brought to the same loudness. Songs your server hasn't "
                      "analysed play as they are.")];
}

- (void)fillEqualizer:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    NSMutableArray *g = eqGains();
    NSString *now = presetName(g);
    NSMutableDictionary *t = row(@"Equalizer", @"Drag a knob, or pick a preset", @"set-toggle:EQOn", nil);
    SNSection *s;
    int i;
    [t setObject:[NSNumber numberWithBool:pref(@"EQOn", NO)] forKey:@"toggle"];
    [p add:rows([NSArray arrayWithObject:t])];
    s = [SNSection kind:SNSecEQ title:nil items:nil];
    s->payload = [g retain];
    if (!pref(@"EQOn", NO))
        s->detail = [@"off" copy];
    [p add:s];
    [p add:sheader(@"Presets", now)];
    for (i = 0; i < NPRESETS; i++) {
        NSMutableDictionary *d = row(presets[i].name, nil, [NSString stringWithFormat:@"set-preset:%d", i], nil);
        [d setObject:[NSNumber numberWithBool:[presets[i].name isEqual:now]] forKey:@"checked"];
        [r addObject:d];
    }
    [p add:rows(r)];
    [p add:paragraph(@"Boosts are matched by turning the whole signal down as much as the biggest boost, so "
                      "nothing clips. Small Speakers suits the Cube's and the PowerBook's own speakers.")];
}

- (void)fillDownloadSettings:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    [r addObject:choiceRow(@"DownloadConvert")];
    [r addObject:choiceRow(@"PreferDownloads")];
    [r addObject:toggleRow(@"Refresh Downloads", @"When Sonora starts, fetch songs added to downloaded playlists and albums",
                           @"RefreshDownloads", YES)];
    [r addObject:toggleRow(@"Complete Downloads", @"When Sonora starts, finish downloads that didn't",
                           @"CompleteDownloads", YES)];
    [p add:rows(r)];
}

- (NSString *)logPath
{
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Sonora"] stringByAppendingPathComponent:@"Sonora.log"];
}

- (void)fillDebug:(SNPage *)p
{
    NSMutableArray *r = [NSMutableArray array];
    const sa_status *st = [player status];
    [r addObject:row(@"Open the Log", @"In Console", @"set-log", nil)];
    [r addObject:row(@"Show the Logs in the Finder", @"~/Library/Logs/Sonora", @"set-logs", nil)];
    [r addObject:toggleRow(@"Stall Watchdog", @"If Sonora stops answering for 6 seconds, save a sample of what it was doing to the log",
                           @"Watchdog", YES)];
    [p add:rows(r)];
    [p add:sheader(@"Under the hood", nil)];
    [p add:paragraph([NSString stringWithFormat:
        @"Sound: %@ DSP, output at %d Hz, %u underruns since launch\n"
         "Output: %@\n"
         "Server: %@ (%@)\n"
         "Player name: %@\n"
         "Song cache: %@ of %@\n"
         "Downloads: %@",
        strcmp(sa_dsp_path(), "altivec") ? @"plain" : @"AltiVec", st ? st->out_rate : 0, st ? st->underruns : 0, [self outputName],
        [session serverName] ? [session serverName] : @"none", [[session client] serverVersion] ? [[session client] serverVersion] : @"?",
        [session deviceName], bytesText([cache bytesUsed]), bytesText([choiceValue(choiceFor(@"CacheBytes")) longLongValue]),
        bytesText([downloads bytes])])];
}

- (void)fillAbout:(SNPage *)p
{
    SNSection *b = [SNSection kind:SNSecBanner title:@"Sonora" items:nil];
    b->payload = [[NSApp applicationIconImage] retain];
    b->detail = [[NSString stringWithFormat:@"for Plex\nVersion %@ (%@)\nA music player for PowerPC Macs", VERSION, BUILD] copy];
    [p add:b];
    [p add:rows([NSArray arrayWithObjects:
                 row(@"Thanks", @"Some of what Sonora stands on", @"set:thanks", nil),
                 row(@"Licenses", @"The open source inside", @"set:licenses", nil),
                 row(@"Privacy", @"What Sonora sends, and where", @"set:privacy", nil), nil])];
}

- (void)fillAboutText:(SNPage *)p which:(NSString *)w
{
    if ([w isEqual:@"thanks"])
        [p add:paragraph(@"Plexamp, for showing what a music player can be; Sonora follows its lead.\n\n"
                          "The FFmpeg developers, whose decoders play every song.\n\n"
                          "The curl, OpenSSL and zlib projects, which carry every byte to and from your server.\n\n"
                          "Everyone still keeping PowerPC Macs alive and making music on them.")];
    else if ([w isEqual:@"licenses"])
        [p add:paragraph(@"Sonora: MIT License. Copyright (c) 2026 Chris Stuberg.\n\n"
                          "FFmpeg 6.1.6: GNU Lesser General Public License 2.1 or later. Sonora links it dynamically; "
                          "its source is at ffmpeg.org.\n\n"
                          "curl 8.23.0: the curl license (MIT-style). Copyright (c) Daniel Stenberg and contributors.\n\n"
                          "OpenSSL 3.6.5: Apache License 2.0.\n\n"
                          "zlib 1.4: the zlib license. Copyright (c) Jean-loup Gailly and Mark Adler.\n\n"
                          "json-c: the MIT License. Copyright (c) Eric Haszlakiewicz and contributors.\n\n"
                          "Sparkle 1.5 (updates): the MIT License. Copyright (c) Andy Matuschak and contributors.\n\n"
                          "Plex and Plexamp are trademarks of Plex, Inc. Sonora isn't made or endorsed by Plex.\n\n"
                          "The texts of these licences are in Sonora.app/Contents/Resources/Licenses.")];
    else
        [p add:paragraph(@"Sonora talks to your Plex server (your music, play queues and plays), to plex.tv (signing in, "
                          "finding your servers) and, only when you ask Sonic Sage or a guest DJ, to Anthropic or OpenAI "
                          "with the key you gave it: your request and the names of your most played artists, never your "
                          "files or account details.\n\nNothing else: no analytics, no crash reports sent anywhere. Logs "
                          "stay on this Mac in ~/Library/Logs/Sonora.")];
}

/* YES: it was a settings page, now filled */
- (BOOL)settingsLoad:(SNPage *)p
{
    NSString *i = p->ident;
    if (![i isEqual:@"settings"] && ![i hasPrefix:@"set:"] && ![i hasPrefix:@"set-choice:"])
        return NO;
    [p->sections removeAllObjects];
    if ([i isEqual:@"settings"])           [self fillSettingsRoot:p];
    else if ([i isEqual:@"set:account"])   [self fillAccount:p];
    else if ([i isEqual:@"set:source"])    [self fillSource:p];
    else if ([i isEqual:@"set:language"])  [self fillChoice:p key:@"Language"];
    else if ([i isEqual:@"set:experience"])[self fillExperience:p];
    else if ([i isEqual:@"set:appearance"])[self fillAppearance:p];
    else if ([i isEqual:@"set:playback"])  [self fillPlayback:p];
    else if ([i isEqual:@"set:output"])    [self fillOutput:p];
    else if ([i isEqual:@"set:leveling"])  [self fillLeveling:p];
    else if ([i isEqual:@"set:eq"])        [self fillEqualizer:p];
    else if ([i isEqual:@"set:downloads"]) [self fillDownloadSettings:p];
    else if ([i isEqual:@"set:debug"])     [self fillDebug:p];
    else if ([i isEqual:@"set:about"])     [self fillAbout:p];
    else if ([i isEqual:@"set:desktop"])   [self fillDesktop:p];
    else if ([i isEqual:@"set:player"])    [self fillPlayer:p];
    else if ([i isEqual:@"set:home"])      [self fillHomeScreen:p];
    else if ([i isEqual:@"set:quality"])   [self fillQuality:p];
    else if ([i isEqual:@"set:radio"])     [self fillRadio:p];
    else if ([i isEqual:@"set:autoplay"])  [self fillAutoplay:p];
    else if ([i hasPrefix:@"set:"] && [[NSArray arrayWithObjects:@"set:thanks", @"set:licenses", @"set:privacy", nil] containsObject:i])
        [self fillAboutText:p which:[i substringFromIndex:4]];
    else if ([i hasPrefix:@"set-choice:"]) [self fillChoice:p key:[i substringFromIndex:11]];
    return YES;
}

/* ---- clicks ---- */

- (void)playerNameEntered:(NSString *)name
{
    if (!name)
        return;
    [session setPlayerName:name];
    [browser setStatus:[NSString stringWithFormat:@"This player is now \u201C%@\u201D", [session deviceName]]];
    [self reloadSettings];
}

- (void)useLibrary:(int)i
{
    NSDictionary *l = i >= 0 && i < (int)[libraries count] ? [libraries objectAtIndex:i] : nil;
    int k;
    if (!l)
        return;
    if ([[l objectForKey:@"url"] isEqual:[[session client] baseURL]]) {     /* this server: just the library */
        for (k = 0; k < (int)[sections count]; k++)
            if ([[[sections objectAtIndex:k] key] isEqual:[l objectForKey:@"key"]]) {
                sectionIndex = k;
                [[NSUserDefaults standardUserDefaults] setObject:[l objectForKey:@"key"] forKey:@"MusicSection"];
                [browser setLibrary:[[self section] title] server:[session serverName]];
                [self resetPages];
                [browser setStatus:[NSString stringWithFormat:@"Playing from %@", [l objectForKey:@"title"]]];
                return;
            }
    }
    stoppedByUser = YES;                                /* another server: its own queues */
    [player stop];
    [session useLibrary:l];
    [browser setStatus:[NSString stringWithFormat:@"Connecting to %@\u2026", [l objectForKey:@"server"]]];
    [session connect];
}

/* YES: it was a settings click */
- (BOOL)settingsAction:(NSString *)a item:(NSDictionary *)it
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([a hasPrefix:@"set:"])
        [self push:[SNPage page:a title:[it objectForKey:@"title"] tab:tab]];
    else if ([a hasPrefix:@"set-choice:"])
        [self push:[SNPage page:a title:[it objectForKey:@"title"] tab:tab]];
    else if ([a isEqual:@"set-later"])
        [browser setStatus:[NSString stringWithFormat:@"%@ is coming in a later version", [it objectForKey:@"title"]]];
    else if ([a hasPrefix:@"set-toggle:"]) {
        NSString *key = [a substringFromIndex:11];
        BOOL on = ![[it objectForKey:@"toggle"] boolValue];
        [ud setBool:on forKey:key];
        if ([key isEqual:@"SweetFades"])
            [player setSweetFades:on];
        else if ([key isEqual:@"EQOn"])
            [self applyEqualizer];
        else if ([key isEqual:@"OneClickPlay"] || [key isEqual:@"PreviewButtons"])
            [self applyBrowserSettings];
        else if ([key isEqual:@"AllPlaylists"])
            [self resetPlaylists];
        else if ([key isEqual:@"PreferCustomBackground"])
            [self applyAppearance];
        else if ([key isEqual:@"SyncRecentPlays"] || [key isEqual:@"CodecBadges"])
            [stacks[SNTabHome] removeAllObjects];
        else if ([key isEqual:@"Limiter"])
            [player setLimiter:on];
        else if ([key isEqual:@"SpeedOn"])
            [self applySpeed];
        else if ([key hasPrefix:@"NP"] || [key isEqual:@"QuickSkip"] || [key isEqual:@"LongForm"] || [key isEqual:@"SideBySide"])
            [self applyNowPlayingOptions];
        [self reloadSettings];
    } else if ([a hasPrefix:@"set-pick:"]) {
        NSString *kv = [a substringFromIndex:9];
        NSRange eq = [kv rangeOfString:@"="];
        NSString *key = [kv substringToIndex:eq.location], *v = [kv substringFromIndex:NSMaxRange(eq)];
        if ([key isEqual:@"CacheBytes"]) {
            [ud setObject:[NSNumber numberWithLongLong:[v longLongValue]] forKey:key];
            [cache setCapBytes:[v longLongValue]];
        } else
            [ud setObject:v forKey:key];
        if ([key isEqual:@"GridSize"]) {                /* the per-list sizes start again from it */
            NSEnumerator *e = [[[ud dictionaryRepresentation] allKeys] objectEnumerator];
            NSString *k;
            while ((k = [e nextObject]))
                if ([k hasPrefix:@"ListZoom."])
                    [ud removeObjectForKey:k];
            [self applyBrowserSettings];
        } else if ([key isEqual:@"RatingSystem"])
            [self applyBrowserSettings];
        else if ([key isEqual:@"Theme"] || [key isEqual:@"BackgroundStyle"] || [key isEqual:@"BackgroundColor"] ||
                 [key isEqual:@"FontSize"])
            [self applyAppearance];
        else if ([key isEqual:@"StreamConvert"] || [key isEqual:@"ConvertCodec"] || [key isEqual:@"ConvertKbps"])
            [self applyQuality];
        else if ([key isEqual:@"PlaybackSpeed"])
            [self applySpeed];
        else if ([key isEqual:@"SeekbarStyle"] || [key isEqual:@"QuickSkipTimes"])
            [self applyNowPlayingOptions];
        else if ([key isEqual:@"LevelingPreamp"]) {
            [self applyLeveling];
            [self performSelector:@selector(reloadSettings) withObject:nil afterDelay:1.0];
        }
        else if ([key isEqual:@"PreferDownloads"])
            [self applyLocalFiles];
        [self reloadSettings];
    } else if ([a isEqual:@"set-leveling"]) {
        leveling = !leveling;
        [ud setBool:leveling forKey:@"LoudnessLeveling"];
        [self applyLeveling];
        [self reloadSettings];
    } else if ([a hasPrefix:@"set-out:"]) {
        NSString *uid = [a substringFromIndex:8];
        if ([uid length])
            [ud setObject:uid forKey:@"OutputDevice"];
        else
            [ud removeObjectForKey:@"OutputDevice"];
        if (![player setOutputDeviceUID:uid])
            [browser setStatus:[NSString stringWithFormat:@"%@ wouldn't open; playing through the system's output",
                                [it objectForKey:@"title"]]];
        else
            [browser setStatus:[uid length] ? [NSString stringWithFormat:@"Playing through %@", [it objectForKey:@"title"]]
                                            : @"Playing through the system's output"];
        [self reloadSettings];
    } else if ([a hasPrefix:@"set-preset:"]) {
        int i = [[a substringFromIndex:11] intValue], b;
        NSMutableArray *g = [NSMutableArray array];
        for (b = 0; b < SA_EQ_BANDS; b++)
            [g addObject:[NSNumber numberWithFloat:presets[i].g[b]]];
        [ud setObject:g forKey:@"EQGains"];
        [ud setBool:YES forKey:@"EQOn"];
        [self applyEqualizer];
        [self reloadSettings];
    } else if ([a hasPrefix:@"set-lib:"])
        [self useLibrary:[[a substringFromIndex:8] intValue]];
    else if ([a hasPrefix:@"set-sec:"]) {
        sectionIndex = [[a substringFromIndex:8] intValue];
        [ud setObject:[[self section] key] forKey:@"MusicSection"];
        [browser setLibrary:[[self section] title] server:[session serverName]];
        [self resetPages];
    } else if ([a isEqual:@"set-titlebar"]) {
        [self toggleTitleBar:nil];
        [self reloadSettings];
    } else if ([a isEqual:@"set-name"])
        [SNSheetView askText:@"A name for this player (empty: the Mac's name)" in:root target:self
                      action:@selector(playerNameEntered:) secure:NO];
    else if ([a isEqual:@"set-widget"]) {
        /* Dashboard's own install: it asks, copies into ~/Library/Widgets and shows it */
        if ([self installedWidget] && widgetVersion([self bundledWidget]) > widgetVersion([self installedWidget]))
            [[NSWorkspace sharedWorkspace] performFileOperation:NSWorkspaceRecycleOperation
                                                         source:[[self installedWidget] stringByDeletingLastPathComponent]
                                                    destination:@"" files:[NSArray arrayWithObject:@"Sonora.wdgt"] tag:NULL];
        if (![[NSWorkspace sharedWorkspace] openFile:[self bundledWidget]])
            [browser setStatus:@"Dashboard didn't open the widget"];
        [self performSelector:@selector(reloadSettings) withObject:nil afterDelay:5];
    } else if ([a isEqual:@"set-widget-show"])
        [[NSWorkspace sharedWorkspace] openFile:[self installedWidget]];
    else if ([a isEqual:@"set-widget-remove"]) {
        [[NSWorkspace sharedWorkspace] performFileOperation:NSWorkspaceRecycleOperation
                                                     source:[[self installedWidget] stringByDeletingLastPathComponent]
                                                destination:@"" files:[NSArray arrayWithObject:@"Sonora.wdgt"] tag:NULL];
        [browser setStatus:@"The widget is in the Trash (close it on the Dashboard if it's still there)"];
        [self reloadSettings];
    } else if ([a isEqual:@"set-log"])
        [[NSWorkspace sharedWorkspace] openFile:[self logPath] withApplication:@"Console"];
    else if ([a isEqual:@"set-logs"])
        [[NSWorkspace sharedWorkspace] selectFile:[self logPath] inFileViewerRootedAtPath:@""];
    else
        return NO;
    return YES;
}

/* a knob moved: hear it now; keep it when let go */
- (void)settingsEQ:(SNSection *)s done:(BOOL)done
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud boolForKey:@"EQOn"]) {                    /* dragging turns it on */
        [ud setBool:YES forKey:@"EQOn"];
        [s->detail release];
        s->detail = nil;
    }
    [player setEqualizer:YES gains:s->payload preamp:0];
    if (done) {
        [ud setObject:[NSArray arrayWithArray:s->payload] forKey:@"EQGains"];
        [self reloadSettings];
    }
}

@end
