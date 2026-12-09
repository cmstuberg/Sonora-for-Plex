/* plexcli: PlexKit from Terminal, for development.
 *
 *   plexcli login              link this device: prints a code + link, waits for approval
 *   plexcli refresh            new token from the device key (JWT sign-in only)
 *   plexcli whoami             is the token valid?
 *   plexcli servers            servers on the account; remembers the first owned one
 *   plexcli use <url>          talk to the server at this address instead
 *   plexcli get <path>         GET a server path, print the JSON
 *   plexcli queue <album id>   make a play queue of an album, print its first track's streams
 *   plexcli rate <id> <0-10|-1> rate an item (-1 clears the rating)
 *
 * State lives in ~/.config/ppc/sonora/ (0700): client-id, device-key.pem, token, server
 * (all 0600). An app keeps these in the Keychain instead; over SSH the login keychain is
 * locked, so this tool uses files.
 */
#import <Foundation/Foundation.h>
#import "PlexKit.h"
#import "PKAuth.h"

#include <stdio.h>
#include <unistd.h>
#include <sys/stat.h>

#define VERSION @"0.1"

static NSString *dir;

static NSString *path(NSString *name) { return [dir stringByAppendingPathComponent:name]; }

static NSString *readFile(NSString *name)
{
    NSData *d = [NSData dataWithContentsOfFile:path(name)];
    NSString *s = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil;
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void writeFile(NSString *name, NSString *s)
{
    NSString *p = path(name);
    [[s dataUsingEncoding:NSUTF8StringEncoding] writeToFile:p atomically:YES];
    chmod([p fileSystemRepresentation], 0600);
}

static NSString *clientID(void)
{
    NSString *c = readFile(@"client-id");
    if (!c) {
        CFUUIDRef u = CFUUIDCreate(NULL);
        c = [(NSString *)CFUUIDCreateString(NULL, u) autorelease];
        CFRelease(u);
        c = [@"sonora-" stringByAppendingString:[c lowercaseString]];
        writeFile(@"client-id", c);
    }
    return c;
}

static PKAuth *auth(void)
{
    PKAuth *a = [[[PKAuth alloc] initWithClientIdentifier:clientID() product:@"Sonora" version:VERSION] autorelease];
    NSString *pem = readFile(@"device-key.pem");
    if (pem)
        [a setPrivateKeyPEM:pem];
    return a;
}

static PKClient *client(void)
{
    PKClient *c = [[[PKClient alloc] initWithClientIdentifier:clientID() product:@"Sonora" version:VERSION
                                                   deviceName:@"Sonora (plexcli)"] autorelease];
    NSString *server = readFile(@"server");
    NSString *st = readFile(@"server-token");      /* the server's own access token */
    [c setToken:st ? st : readFile(@"token")];
    if (server)
        [c setBaseURL:server];
    return c;
}

static void printJSON(id obj)
{
    NSData *d = PKJSONDataFromObject(obj);
    fwrite([d bytes], 1, [d length], stdout);
    printf("\n");
}

static int cmd_login(void)
{
    PKAuth *a = auth();
    NSDictionary *pin;
    int i;
    if (![a hasKey]) {
        NSString *pem = [a generateKey];
        if (!pem) {
            fprintf(stderr, "plexcli: %s\n", [[a lastError] UTF8String]);
            return 1;
        }
        writeFile(@"device-key.pem", pem);
    }
    pin = [a startPin];
    if (!pin) {
        fprintf(stderr, "plexcli: couldn't get a PIN: %s\n", [[a lastError] UTF8String]);
        return 1;
    }
    printf("Sign-in method: %s\n", [a usedLegacy] ? "legacy PIN (long-lived token)" : "device key (JWT, 7-day tokens)");
    printf("Code: %s\nOpen this link and approve \"Sonora\":\n%s\n\nWaiting (up to 15 minutes)...\n",
           [[pin objectForKey:@"code"] UTF8String], [[pin objectForKey:@"url"] UTF8String]);
    fflush(stdout);
    for (i = 0; i < 180; i++) {      /* every 5 s for 15 minutes; plex.tv rate-limits faster polling */
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSString *tok = [a pollPin:pin];
        BOOL limited = [a lastError] && [[a lastError] rangeOfString:@"HTTP 429"].location != NSNotFound;
        if (tok) {
            writeFile(@"token", tok);
            printf("Approved. Token saved (%s).\n", [a usedLegacy] ? "legacy" : "JWT");
            [pool release];
            return 0;
        }
        if ([a lastError] && !limited && i % 6 == 0)
            fprintf(stderr, "  (%s)\n", [[a lastError] UTF8String]);
        [pool release];
        sleep(limited ? 30 : 5);    /* back off when plex.tv says slow down */
    }
    fprintf(stderr, "plexcli: not approved in time\n");
    return 1;
}

static int cmd_refresh(void)
{
    PKAuth *a = auth();
    NSString *tok = [a refreshToken];
    if (!tok) {
        fprintf(stderr, "plexcli: refresh failed: %s\n", [[a lastError] UTF8String]);
        return 1;
    }
    writeFile(@"token", tok);
    printf("New token saved.\n");
    return 0;
}

static int cmd_whoami(void)
{
    BOOL ok = [auth() tokenIsValid:readFile(@"token")];
    printf("token %s\n", ok ? "valid" : "NOT valid");
    return ok ? 0 : 1;
}

static int cmd_servers(void)
{
    PKAuth *a = auth();
    PKHTTPResponse *r = PKHTTPPerform(@"GET", @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1",
                                      [a headersWithToken:readFile(@"token")], nil, NULL);
    NSArray *list = PKObjectFromJSONData([r data]);
    NSEnumerator *e;
    NSDictionary *res;
    NSString *chosen = nil, *chosenToken = nil;
    if (![r ok] || ![list isKindOfClass:[NSArray class]]) {
        fprintf(stderr, "plexcli: resources: HTTP %d %s\n", [r status], [[r error] UTF8String] ?: "");
        return 1;
    }
    e = [list objectEnumerator];
    while ((res = [e nextObject])) {
        NSEnumerator *ce;
        NSDictionary *conn;
        if ([[res objectForKey:@"provides"] rangeOfString:@"server"].location == NSNotFound)
            continue;
        printf("%s  (%s %s, owned %s)\n", [[res objectForKey:@"name"] UTF8String],
               [[res objectForKey:@"product"] UTF8String], [[res objectForKey:@"productVersion"] UTF8String],
               [[res objectForKey:@"owned"] intValue] ? "yes" : "no");
        ce = [[res objectForKey:@"connections"] objectEnumerator];
        while ((conn = [ce nextObject])) {
            printf("   %s%s%s\n", [[conn objectForKey:@"uri"] UTF8String],
                   [[conn objectForKey:@"local"] intValue] ? "  local" : "",
                   [[conn objectForKey:@"relay"] intValue] ? "  relay" : "");
            /* on the LAN, plain http to the address is simplest (the plex.direct name
             * needs DNS that resolves private addresses) */
            if (!chosen && [[res objectForKey:@"owned"] intValue] && [[conn objectForKey:@"local"] intValue] &&
                ![[conn objectForKey:@"relay"] intValue])
            {
                chosen = [NSString stringWithFormat:@"http://%@:%@", [conn objectForKey:@"address"], [conn objectForKey:@"port"]];
                chosenToken = [res objectForKey:@"accessToken"];
            }
        }
    }
    if (chosen) {
        PKClient *c = client();
        [c setBaseURL:chosen];
        if ([c fetchIdentity]) {
            writeFile(@"server", chosen);
            if ([chosenToken isKindOfClass:[NSString class]])
                writeFile(@"server-token", chosenToken);
            printf("\nUsing %s (PMS %s)\n", [chosen UTF8String], [[c serverVersion] UTF8String]);
        } else {
            printf("\n%s didn't answer: %s\n", [chosen UTF8String], [[c lastError] UTF8String]);
        }
    }
    return 0;
}

static int cmd_get(NSString *p)
{
    PKClient *c = client();
    NSDictionary *mc = [c request:@"GET" path:p query:nil];
    if (!mc) {
        fprintf(stderr, "plexcli: %s\n", [[c lastError] UTF8String]);
        return 1;
    }
    printJSON(mc);
    return 0;
}

static int cmd_queue(NSString *album)
{
    PKClient *c = client();
    NSDictionary *pq;
    NSArray *items;
    if (![c fetchIdentity]) {
        fprintf(stderr, "plexcli: %s\n", [[c lastError] UTF8String]);
        return 1;
    }
    pq = [c createPlayQueue:[c libraryURIForKey:[NSString stringWithFormat:@"/library/metadata/%@/children", album]]
                    shuffle:NO startAt:nil];
    items = [PKItem itemsFromContainer:pq];
    if (![items count]) {
        fprintf(stderr, "plexcli: no queue: %s\n", [[c lastError] UTF8String]);
        return 1;
    }
    printf("queue %s, %d items\nfirst track's Part streams:\n", [[[pq objectForKey:@"playQueueID"] description] UTF8String],
           (int)[items count]);
    printJSON([[[items objectAtIndex:0] part] objectForKey:@"Stream"]);
    return 0;
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *cmd = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"";
    NSString *arg = argc > 2 ? [NSString stringWithUTF8String:argv[2]] : nil;
    int rc = 2;

    dir = [[NSHomeDirectory() stringByAppendingPathComponent:@".config/ppc/sonora"] retain];
    mkdir([[NSHomeDirectory() stringByAppendingPathComponent:@".config"] fileSystemRepresentation], 0700);
    mkdir([[NSHomeDirectory() stringByAppendingPathComponent:@".config/ppc"] fileSystemRepresentation], 0700);
    mkdir([dir fileSystemRepresentation], 0700);

    if ([cmd isEqual:@"login"]) rc = cmd_login();
    else if ([cmd isEqual:@"refresh"]) rc = cmd_refresh();
    else if ([cmd isEqual:@"whoami"]) rc = cmd_whoami();
    else if ([cmd isEqual:@"servers"]) rc = cmd_servers();
    else if ([cmd isEqual:@"use"] && arg) { writeFile(@"server", arg); rc = 0; }
    else if ([cmd isEqual:@"get"] && arg) rc = cmd_get(arg);
    else if ([cmd isEqual:@"queue"] && arg) rc = cmd_queue(arg);
    else if ([cmd isEqual:@"rate"] && arg && argc > 3) {
        PKClient *c = client();
        rc = [c rate:arg rating:atoi(argv[3])] ? 0 : 1;
        if (rc)
            fprintf(stderr, "plexcli: %s\n", [[c lastError] UTF8String]);
    }
    else fprintf(stderr, "usage: plexcli login|refresh|whoami|servers|use <url>|get <path>|queue <album id>|rate <id> <n>\n");
    [pool release];
    return rc;
}
