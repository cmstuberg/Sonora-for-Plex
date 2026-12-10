/* SNAppController: the Star app. One window: the library (SNBrowserView: sidebar and
 * pages) over the now-playing bar, with Now Playing rising over both. Builds the pages
 * from the server on worker threads, keeps a back stack per sidebar tab, and runs
 * sign-in, the splash, the Dock menu and media keys. The controllers underneath
 * (SNSession, SNPlayer, SNCache, SNArt) are shared with Classic. */
#import <Cocoa/Cocoa.h>
#import "PlexKit.h"
#import "SNSession.h"
#import "SNPlayer.h"
#import "SNCache.h"
#import "SNNowPlayingView.h"
#import "SNBrowserView.h"
#import "SNDownloads.h"

@interface SNAppController : NSObject <SNSessionDelegate, SNPlayerDelegate, SNTransportTarget, SNBrowserTarget> {
    SNSession     *session;
    SNPlayer      *player;
    SNCache       *cache;

    NSWindow      *window;
    NSView        *root;              /* the window's content; moves to a new window when the title bar is shown or hidden */
    NSView        *grip;              /* no title bar: the resize corner */
    BOOL           titleBar;
    BOOL           stoppedByUser;     /* Stop: nothing is playing, so no bar */
    SNPage        *filterPage;        /* the list whose filter is being edited */
    int            pendingField;      /* the rule being added: its field */
    int            mixType;           /* the mix builder: artists or albums, the picks, the search */
    NSMutableArray *mixPicks;
    NSString      *mixQuery;
    SNDownloads   *downloads;
    NSString      *djName, *djLastKey;  /* the guest DJ (nil: none), the track it last counted */
    int            djCount, djRound;
    BOOL           djBusy;
    BOOL           offline;           /* downloads play from this Mac, with no server */
    NSArray       *builtPath;         /* Sonic Adventure's / Sonic Sage's tracks (ratingKeys) to play */
    NSString      *sagePrompt, *pendingKeyAccount;
    NSString      *widgetArt, *widgetKey; /* the Dashboard widget: the art file written, for which track */
    int            widgetState;
    double         widgetPos, widgetAt;
    NSArray       *playlists;         /* for Add to Playlist: the ones that can take tracks */
    NSArray       *libraries;         /* Settings > Source: every music library reachable (nil: not asked) */
    BOOL           librariesBusy, accountAsked, queueEnded;
    int            serversLeft;       /* Source: servers still being asked */
    SNBrowserView *browser;
    NSSearchField *searchField;
    SNNowBar      *nowBar;
    SNNowPlayingView *nowView;
    BOOL           nowShown, leveling;
    NSString      *levelsFor;
    NSString      *relatedFor;        /* ratingKey Related was loaded (or is loading) for */
    BOOL           skipOnQueueChange; /* Play Now of a track not queued: skip once it's next */
    NSMutableDictionary *ratings;     /* ratingKey -> rating set this session */
    double         splashShown;

    NSPanel       *pinPanel, *splash;
    NSTextField   *pinCode, *pinURL;

    NSArray       *sections;          /* the music libraries */
    int            sectionIndex;
    NSMutableArray *stacks[SNTabCount];   /* each tab's pages, its root first */
    int            tab;
}
- (void)mediaKey:(int)key;          /* NX_KEYTYPE_PLAY / NEXT / PREVIOUS ... */
@end

/* SNSettings.m: the Settings tab */
@interface SNAppController (Settings)
- (BOOL)settingsLoad:(SNPage *)p;                       /* YES: a settings page, filled */
- (BOOL)settingsAction:(NSString *)a item:(NSDictionary *)it;   /* YES: a settings click */
- (BOOL)settingsShown;
- (void)reloadSettings;
- (void)applySettingsAtLaunch;                          /* equalizer, output, leveling, the browser's options */
- (void)applyLeveling;
- (void)applyLocalFiles;                                /* downloads to the cache, as Prefer Downloaded Media says */
- (void)queueEnded;                                     /* Autoplay */
- (void)applyNowPlayingOptions;                         /* Player settings to Now Playing */
- (void)applyQuality;                                   /* Quality: converted or original files */
- (void)forgetKeyState;                                 /* the Sage key changed: check it again */
- (void)settingsEQ:(SNSection *)s done:(BOOL)done;      /* an equalizer knob moved */
@end
