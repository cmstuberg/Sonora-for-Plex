#import "SNSession.h"

#include <unistd.h>
#include <sys/stat.h>

#define REFRESH_AFTER (4.0 * 24 * 3600)     /* plex.tv tokens last 7 days */

@interface SNSession (Private)
- (NSString *)deviceName;
- (NSString *)secret:(NSString *)account;
- (void)setSecret:(NSString *)value account:(NSString *)account;
- (void)removeSecret:(NSString *)account;
@end

@implementation SNSession

- (id)initWithService:(NSString *)bundleID version:(NSString *)v delegate:(id)d
{
    if ((self = [super init])) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSString *pem;
        delegate = d;
        service = [bundleID copy];
        version = [v copy];
        clientID = [[ud stringForKey:@"PlexClientIdentifier"] copy];
        if (!clientID) {
            CFUUIDRef u = CFUUIDCreate(NULL);
            NSString *s = [(NSString *)CFUUIDCreateString(NULL, u) autorelease];
            CFRelease(u);
            clientID = [[@"sonora-" stringByAppendingString:[s lowercaseString]] copy];
            [ud setObject:clientID forKey:@"PlexClientIdentifier"];
        }
        auth = [[PKAuth alloc] initWithClientIdentifier:clientID product:@"Sonora" version:version];
        pem = [self secret:@"plex-device-key"];
        if (pem)
            [auth setPrivateKeyPEM:pem];
        client = [[PKClient alloc] initWithClientIdentifier:clientID product:@"Sonora" version:version
                                                 deviceName:[self deviceName]];
        serverName = [[ud stringForKey:@"PlexServerName"] copy];
        if ([ud stringForKey:@"PlexServerURL"])
            [client setBaseURL:[ud stringForKey:@"PlexServerURL"]];
        [client setToken:[self secret:@"plex-server-token"]];
    }
    return self;
}

- (void)dealloc
{
    [service release];
    [clientID release];
    [version release];
    [auth release];
    [client release];
    [serverName release];
    [super dealloc];
}


/* ---- secrets: the login Keychain. Developers only: `defaults write <bundle id>
 * SonoraDevSecretsDir <dir>` reads and writes plexcli's 0600 files there instead
 * (device-key.pem, token, server-token), e.g. over SSH where the keychain is locked. ---- */

- (NSString *)devFile:(NSString *)account
{
    NSString *dir = [[NSUserDefaults standardUserDefaults] stringForKey:@"SonoraDevSecretsDir"];
    NSDictionary *names = [NSDictionary dictionaryWithObjectsAndKeys:@"device-key.pem", @"plex-device-key",
                           @"token", @"plex-token", @"server-token", @"plex-server-token",
                           @"claude-api-key", @"claude-api-key", @"openai-api-key", @"openai-api-key", nil];
    return dir && [names objectForKey:account] ? [dir stringByAppendingPathComponent:[names objectForKey:account]] : nil;
}

- (NSString *)secret:(NSString *)account
{
    NSString *f = [self devFile:account];
    if (f) {
        NSData *d = [NSData dataWithContentsOfFile:f];
        NSString *s = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil;
        return [s length] ? [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    }
    return [PKKeychain secretForService:service account:account];
}

- (void)setSecret:(NSString *)value account:(NSString *)account
{
    NSString *f = [self devFile:account];
    if (f) {
        [[value dataUsingEncoding:NSUTF8StringEncoding] writeToFile:f atomically:YES];
        chmod([f fileSystemRepresentation], 0600);
        return;
    }
    [PKKeychain setSecret:value forService:service account:account];
}

- (void)removeSecret:(NSString *)account
{
    NSString *f = [self devFile:account];
    if (f)
        unlink([f fileSystemRepresentation]);
    else
        [PKKeychain removeSecretForService:service account:account];
}

- (NSString *)deviceName
{
    NSString *host = [(NSString *)CSCopyMachineName() autorelease];
    NSString *mine = [[NSUserDefaults standardUserDefaults] stringForKey:@"PlayerName"];
    if ([mine length])
        return mine;
    return host ? [NSString stringWithFormat:@"Sonora on %@", host] : @"Sonora";
}

- (void)setPlayerName:(NSString *)name
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([name length])
        [ud setObject:name forKey:@"PlayerName"];
    else
        [ud removeObjectForKey:@"PlayerName"];
    [client setDeviceName:[self deviceName]];
}

- (NSDictionary *)fetchAccount
{
    NSString *tok = [self secret:@"plex-token"];
    PKHTTPResponse *r;
    NSDictionary *u;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (!tok)
        return nil;
    r = PKHTTPPerform(@"GET", @"https://clients.plex.tv/api/v2/user", [auth headersWithToken:tok], nil, NULL);
    u = PKObjectFromJSONData([r data]);
    if (![r ok] || ![u isKindOfClass:[NSDictionary class]])
        return [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"PlexAccount"];
    if ([[u objectForKey:@"username"] isKindOfClass:[NSString class]])
        [out setObject:[u objectForKey:@"username"] forKey:@"username"];
    if ([[u objectForKey:@"title"] isKindOfClass:[NSString class]])
        [out setObject:[u objectForKey:@"title"] forKey:@"title"];
    if ([[u objectForKey:@"thumb"] isKindOfClass:[NSString class]])
        [out setObject:[u objectForKey:@"thumb"] forKey:@"thumb"];
    [[NSUserDefaults standardUserDefaults] setObject:out forKey:@"PlexAccount"];
    return out;
}

/* the first of a server's addresses that answers (4 s each): LAN http, then https, then relay */
- (NSString *)reach:(NSArray *)conns token:(NSString *)tok
{
    int pass;
    for (pass = 0; pass < 3; pass++) {
        NSEnumerator *ce = [conns objectEnumerator];
        NSDictionary *cn;
        while ((cn = [ce nextObject])) {
            NSString *url;
            NSMutableDictionary *h;
            PKHTTPOptions opt;
            PKHTTPResponse *r;
            BOOL relay = [[cn objectForKey:@"relay"] intValue], local = [[cn objectForKey:@"local"] intValue];
            if ((pass == 0 && (!local || relay)) || (pass == 1 && (relay || local)) || (pass == 2 && !relay))
                continue;
            url = pass == 0 ? [NSString stringWithFormat:@"http://%@:%@", [cn objectForKey:@"address"], [cn objectForKey:@"port"]]
                            : [cn objectForKey:@"uri"];
            if (![url isKindOfClass:[NSString class]])
                continue;
            h = [NSMutableDictionary dictionaryWithDictionary:[client headers]];
            [h setObject:tok forKey:@"X-Plex-Token"];
            memset(&opt, 0, sizeof opt);
            opt.timeout = 4;
            r = PKHTTPPerform(@"GET", [url stringByAppendingString:@"/identity"], h, nil, &opt);
            if ([r ok])
                return url;
        }
    }
    return nil;
}

- (NSArray *)fetchServers
{
    NSString *tok = [self secret:@"plex-token"];
    PKHTTPResponse *r;
    NSArray *list;
    NSMutableArray *out = [NSMutableArray array];
    NSEnumerator *e;
    NSDictionary *res;
    if (!tok)
        return nil;
    r = PKHTTPPerform(@"GET", @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1",
                      [auth headersWithToken:tok], nil, NULL);
    list = PKObjectFromJSONData([r data]);
    if (![r ok] || ![list isKindOfClass:[NSArray class]])
        return nil;
    e = [list objectEnumerator];
    while ((res = [e nextObject]))
        if ([res isKindOfClass:[NSDictionary class]] && [[res objectForKey:@"provides"] isKindOfClass:[NSString class]] &&
            [[res objectForKey:@"provides"] rangeOfString:@"server"].location != NSNotFound &&
            [[res objectForKey:@"accessToken"] isKindOfClass:[NSString class]] &&
            [[res objectForKey:@"name"] isKindOfClass:[NSString class]]) {
            if ([[res objectForKey:@"owned"] intValue])          /* your own first */
                [out insertObject:res atIndex:0];
            else
                [out addObject:res];
        }
    return out;
}

- (NSArray *)librariesOn:(NSDictionary *)res
{
    NSString *stok = [res objectForKey:@"accessToken"], *name = [res objectForKey:@"name"], *url;
    NSMutableArray *out = [NSMutableArray array];
    PKClient *c;
    NSEnumerator *se;
    PKItem *sec;
    if (!(url = [self reach:[res objectForKey:@"connections"] token:stok]))
        return nil;
    c = [[[PKClient alloc] initWithClientIdentifier:clientID product:@"Sonora" version:version
                                         deviceName:[self deviceName]] autorelease];
    [c setBaseURL:url];
    [c setToken:stok];
    se = [[c musicSections] objectEnumerator];
    while ((sec = [se nextObject]))
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"server", [sec title], @"title",
                        [sec key], @"key", url, @"url", stok, @"token",
                        [NSNumber numberWithBool:[[res objectForKey:@"owned"] intValue] != 0], @"owned", nil]];
    return out;
}

- (void)useLibrary:(NSDictionary *)lib
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [client setBaseURL:[lib objectForKey:@"url"]];
    [client setToken:[lib objectForKey:@"token"]];
    [ud setObject:[lib objectForKey:@"url"] forKey:@"PlexServerURL"];
    [ud setObject:[lib objectForKey:@"server"] forKey:@"PlexServerName"];
    [ud setObject:[lib objectForKey:@"key"] forKey:@"MusicSection"];
    [serverName autorelease];
    serverName = [[lib objectForKey:@"server"] copy];
    [self setSecret:[lib objectForKey:@"token"] account:@"plex-server-token"];
}

- (PKClient *)client { return client; }
- (NSString *)serverName { return serverName; }
- (BOOL)hasAccount { return [self secret:@"plex-token"] != nil; }

/* ---- main-thread delegate calls ---- */

- (void)tellPin:(NSArray *)a { [delegate session:self showPin:[a objectAtIndex:0] url:[a objectAtIndex:1]]; }
- (void)tellReady { busy = NO; [delegate sessionReady:self]; }
- (void)tellFailed:(NSArray *)a
{
    busy = NO;
    [delegate session:self failed:[a objectAtIndex:0] needsSignIn:[[a objectAtIndex:1] boolValue]];
}
- (void)fail:(NSString *)why signIn:(BOOL)yn
{
    [self performSelectorOnMainThread:@selector(tellFailed:)
                           withObject:[NSArray arrayWithObjects:why ? why : @"unknown error",
                                       [NSNumber numberWithBool:yn], nil]
                        waitUntilDone:NO];
}

/* ---- worker threads ---- */

/* Pick our own server from the account's resources; LAN address first. */
- (BOOL)discoverWithToken:(NSString *)token
{
    PKHTTPResponse *r = PKHTTPPerform(@"GET", @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1",
                                      [auth headersWithToken:token], nil, NULL);
    NSArray *list = PKObjectFromJSONData([r data]);
    NSEnumerator *e;
    NSDictionary *res;
    if (![r ok] || ![list isKindOfClass:[NSArray class]])
        return NO;
    e = [list objectEnumerator];
    while ((res = [e nextObject])) {
        NSArray *conns = [res objectForKey:@"connections"];
        NSString *tok = [res objectForKey:@"accessToken"];
        int pass;
        if ([[res objectForKey:@"provides"] rangeOfString:@"server"].location == NSNotFound ||
            ![[res objectForKey:@"owned"] intValue] || ![tok isKindOfClass:[NSString class]])
            continue;
        /* pass 0: plain http to LAN addresses; pass 1: the https URIs (remote, PowerGuard) */
        for (pass = 0; pass < 2; pass++) {
            NSEnumerator *ce = [conns objectEnumerator];
            NSDictionary *c;
            while ((c = [ce nextObject])) {
                NSString *url;
                if ([[c objectForKey:@"relay"] intValue])
                    continue;
                if (pass == 0) {
                    if (![[c objectForKey:@"local"] intValue])
                        continue;
                    url = [NSString stringWithFormat:@"http://%@:%@", [c objectForKey:@"address"], [c objectForKey:@"port"]];
                } else {
                    url = [c objectForKey:@"uri"];
                }
                [client setBaseURL:url];
                [client setToken:tok];
                if ([client fetchIdentity] && [client musicSections]) {
                    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
                    [ud setObject:url forKey:@"PlexServerURL"];
                    [ud setObject:[res objectForKey:@"name"] forKey:@"PlexServerName"];
                    [serverName autorelease];
                    serverName = [[res objectForKey:@"name"] copy];
                    [self setSecret:tok account:@"plex-server-token"];
                    return YES;
                }
            }
        }
    }
    return NO;
}

/* A plex.tv token that works: the saved one, refreshed if old or refused. */
- (NSString *)validToken
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *tok = [self secret:@"plex-token"];
    double at = [ud doubleForKey:@"PlexTokenDate"];
    if (!tok)
        return nil;
    if ([auth hasKey] && (at == 0 || [NSDate timeIntervalSinceReferenceDate] - at > REFRESH_AFTER || ![auth tokenIsValid:tok])) {
        NSString *fresh = [auth refreshToken];
        if (fresh) {
            [self setSecret:fresh account:@"plex-token"];
            [ud setDouble:[NSDate timeIntervalSinceReferenceDate] forKey:@"PlexTokenDate"];
            return fresh;
        }
        return [auth tokenIsValid:tok] ? tok : nil;
    }
    return tok;
}

- (void)connectThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *tok;
    /* fast path: the saved server answers with the saved token */
    if ([client baseURL] && [client token] && [client fetchIdentity] && [client musicSections]) {
        [self performSelectorOnMainThread:@selector(tellReady) withObject:nil waitUntilDone:NO];
        /* keep the plex.tv token fresh in the background */
        [self validToken];
        [pool release];
        return;
    }
    tok = [self validToken];
    if (!tok)
        [self fail:@"Please sign in to Plex." signIn:YES];
    else if ([self discoverWithToken:tok])
        [self performSelectorOnMainThread:@selector(tellReady) withObject:nil waitUntilDone:NO];
    else
        [self fail:@"Your Plex Media Server didn't answer. Is it running, and is this Mac on its network (or on PowerGuard)?" signIn:NO];
    [pool release];
}

- (void)connect
{
    if (busy)
        return;
    busy = YES;
    [NSThread detachNewThreadSelector:@selector(connectThread) toTarget:self withObject:nil];
}

- (void)signInThread
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *pin;
    int i;
    if (![auth hasKey]) {
        NSString *pem = [auth generateKey];
        if (pem)
            [self setSecret:pem account:@"plex-device-key"];
    }
    pin = [auth startPin];
    if (!pin) {
        [self fail:[NSString stringWithFormat:@"plex.tv didn't give a sign-in code (%@).", [auth lastError]] signIn:YES];
        [pool release];
        return;
    }
    [self performSelectorOnMainThread:@selector(tellPin:)
                           withObject:[NSArray arrayWithObjects:[pin objectForKey:@"code"], [pin objectForKey:@"url"], nil]
                        waitUntilDone:NO];
    for (i = 0; i < 180 && !cancelPin; i++) {          /* 15 minutes, every 5 s (faster draws 429) */
        NSAutoreleasePool *p2 = [[NSAutoreleasePool alloc] init];
        NSString *tok = [auth pollPin:pin];
        BOOL limited = [auth lastError] && [[auth lastError] rangeOfString:@"HTTP 429"].location != NSNotFound;
        if (tok) {
            [self setSecret:tok account:@"plex-token"];
            [[NSUserDefaults standardUserDefaults] setDouble:[NSDate timeIntervalSinceReferenceDate] forKey:@"PlexTokenDate"];
            if ([self discoverWithToken:tok])
                [self performSelectorOnMainThread:@selector(tellReady) withObject:nil waitUntilDone:NO];
            else
                [self fail:@"Signed in, but none of your Plex Media Servers answered." signIn:NO];
            [p2 release];
            [pool release];
            return;
        }
        [p2 release];
        sleep(limited ? 30 : 5);
    }
    [self fail:cancelPin ? @"Sign-in cancelled." : @"The sign-in code expired. Try again." signIn:YES];
    [pool release];
}

- (void)signIn
{
    if (busy)
        return;
    busy = YES;
    cancelPin = 0;
    [NSThread detachNewThreadSelector:@selector(signInThread) toTarget:self withObject:nil];
}

- (void)cancelSignIn { cancelPin = 1; }

- (void)signOut
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [self removeSecret:@"plex-token"];
    [self removeSecret:@"plex-server-token"];
    [ud removeObjectForKey:@"PlexServerURL"];
    [ud removeObjectForKey:@"PlexServerName"];
    [ud removeObjectForKey:@"PlexTokenDate"];
    [ud removeObjectForKey:@"PlexAccount"];
    [client setToken:nil];
}
@end
