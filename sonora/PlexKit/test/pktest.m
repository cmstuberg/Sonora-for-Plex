/* pktest: PlexKit against test/fake-pms.py (made-up data).
 *
 *   pktest <python2.7> <fake-pms.py>
 */
#import <Foundation/Foundation.h>
#import "PlexKit.h"

#include <stdio.h>
#include <unistd.h>
#include <math.h>

static int failures;

static void expect(BOOL ok, NSString *what)
{
    printf("  %-52s %s\n", [what UTF8String], ok ? "ok" : "FAIL");
    if (!ok)
        failures++;
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *portFile = [NSString stringWithFormat:@"/tmp/pktest-port-%d", (int)getpid()];
    NSTask *fake = [[[NSTask alloc] init] autorelease];
    NSString *port = nil;
    PKClient *c;
    NSArray *a;
    int i, total = 0;

    if (argc < 3) {
        fprintf(stderr, "usage: pktest <python2.7> <fake-pms.py>\n");
        return 2;
    }
    unlink([portFile fileSystemRepresentation]);
    [fake setLaunchPath:[NSString stringWithUTF8String:argv[1]]];
    [fake setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:argv[2]], portFile, nil]];
    [fake launch];
    for (i = 0; i < 100 && !port; i++) {
        usleep(100000);
        port = [NSString stringWithContentsOfFile:portFile];
    }
    if (!port) {
        fprintf(stderr, "fake server didn't start\n");
        [fake terminate];
        return 1;
    }
    printf("pktest (%s slice)\n", PPC_SLICE);

    c = [[[PKClient alloc] initWithClientIdentifier:@"pktest-0000" product:@"Sonora" version:@"0.1"
                                         deviceName:@"Test Mac"] autorelease];
    [c setBaseURL:[NSString stringWithFormat:@"http://127.0.0.1:%@/", port]];

    printf("server\n");
    expect([c fetchIdentity], @"/identity without a token");
    expect([[c machineIdentifier] isEqual:@"f00dfeedf00dfeedf00dfeedf00dfeedf00dfeed"], @"machine identifier");
    expect([[c serverVersion] hasPrefix:@"1.43.5"], @"server version");
    expect([c musicSections] == nil && [c lastStatus] == 401, @"no token: 401");
    [c setToken:@"test-token"];

    printf("browsing\n");
    a = [c musicSections];
    expect([a count] == 1 && [[[a objectAtIndex:0] title] isEqual:@"Music"], @"music sections (after a 503 retry)");
    a = [c itemsInSection:@"5" type:PKTypeArtist start:100 count:50 total:&total];
    expect([a count] == 50 && total == 250, @"artists page 100-149 of 250");
    expect([[[a objectAtIndex:0] title] isEqual:@"Example Artist 100"], @"page starts at the right artist");
    expect([[a objectAtIndex:0] itemType] == PKTypeArtist, @"item type");
    a = [c children:@"900"];
    expect([a count] == 3 && [[a objectAtIndex:0] isKindOfClass:[PKTrack class]], @"album children are tracks");
    {
        PKTrack *t = [a objectAtIndex:1];
        expect([t index] == 2 && [[t grandparentTitle] isEqual:@"Example Artist"], @"track fields");
        expect(fabs([t duration] - 4.085) < 1e-9, @"duration in seconds");
        expect([[t partKey] isEqual:@"/library/parts/6002/1700000000/file.flac"], @"part key");
        expect([t partSize] == 52448 && [t sampleRate] == 44100 && [t bitDepth] == 16, @"size, rate, bits");
        expect([[c fileURLForTrack:t] hasSuffix:@"/library/parts/6002/1700000000/file.flac"] &&
              [[c fileURLForTrack:t] rangeOfString:@"Token"].location == NSNotFound, @"file URL, no token in it");
    }
    {
        PKTrack *t = (PKTrack *)[c metadata:@"1001"];
        expect([t hasLoudness] && [t gain] == -6.5 && [t albumGain] == -7.25 && [t peak] == 0.98,
              @"loudness fields");
    }
    a = [c audioPlaylists];
    expect([a count] == 1 && [[a objectAtIndex:0] itemType] == PKTypePlaylist, @"audio playlists");
    a = [c search:@"example" section:@"5"];
    expect([a count] == 2, @"search: hubs flattened");
    expect([[c artPath:@"/library/metadata/900/thumb/1" width:300 height:300]
           isEqual:@"/photo/:/transcode?height=300&minSize=1&upscale=1&url=%2Flibrary%2Fmetadata%2F900%2Fthumb%2F1&width=300"],
          @"art path escapes the image URL");

    printf("play queue and reporting\n");
    {
        NSString *uri = [c libraryURIForKey:@"/library/metadata/900"];
        NSDictionary *pq = [c createPlayQueue:uri shuffle:NO startAt:nil];
        PKTrack *t = [[c children:@"900"] objectAtIndex:0];
        expect([[pq objectForKey:@"playQueueID"] intValue] == 77 && [[pq objectForKey:@"Metadata"] count] == 3,
              @"create play queue from an album");
        expect([[[c addToPlayQueue:@"77" uri:uri next:YES] objectForKey:@"Metadata"] count] == 4, @"add to queue");
        expect([[[c removeFromPlayQueue:@"77" item:@"2"] objectForKey:@"Metadata"] count] == 2, @"remove from queue");
        expect([c reportTimeline:t state:@"playing" time:1.5 queueID:@"77" queueVersion:1 itemID:@"1"], @"timeline (GET)");
        expect([c rate:@"1001" rating:8] && [c rate:@"1001" rating:-1], @"rate, then remove the rating");
        expect([c clearPlayQueue:@"77"] != nil, @"clear queue");
        expect([c scrobble:@"1001"], @"scrobble");
    }

    printf("keychain\n");
    if (getenv("PKTEST_KEYCHAIN")) {   /* needs an unlocked login keychain (GUI session) */
        NSString *svc = @"org.example.pktest", *acct = @"plex-token";
        expect([PKKeychain setSecret:@"abc" forService:svc account:acct], @"store");
        expect([[PKKeychain secretForService:svc account:acct] isEqual:@"abc"], @"read back");
        expect([PKKeychain setSecret:@"def" forService:svc account:acct] &&
              [[PKKeychain secretForService:svc account:acct] isEqual:@"def"], @"replace");
        expect([PKKeychain removeSecretForService:svc account:acct] &&
              ![PKKeychain secretForService:svc account:acct], @"remove");
    } else {
        printf("  (skipped: set PKTEST_KEYCHAIN=1 in a logged-in session)\n");
    }

    [fake terminate];
    unlink([portFile fileSystemRepresentation]);
    printf(failures ? "\n%d FAILED\n" : "\nall passed\n", failures);
    [pool release];
    return failures ? 1 : 0;
}
