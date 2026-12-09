/* SNSession: the Plex account and the server Sonora plays from.
 *
 * Secrets live in the login Keychain (service = the app's bundle id): the Ed25519
 * device key, the plex.tv token (7 days, refreshed with the key) and the server's own
 * access token (PMS rejects the plex.tv token itself). The server's address and name
 * are in the user defaults.
 *
 * All the network work happens on worker threads; the delegate hears back on the main
 * thread. 10.4-safe.
 */
#import <Foundation/Foundation.h>
#import "PlexKit.h"

@class SNSession;

@protocol SNSessionDelegate
- (void)session:(SNSession *)s showPin:(NSString *)code url:(NSString *)url;
- (void)sessionReady:(SNSession *)s;                       /* signed in, server answers */
- (void)session:(SNSession *)s failed:(NSString *)why needsSignIn:(BOOL)needsSignIn;
@end

@interface SNSession : NSObject {
    id               delegate;
    NSString        *service, *clientID, *version;
    PKAuth          *auth;
    PKClient        *client;
    NSString        *serverName;
    volatile int     cancelPin;
    BOOL             busy;
}
- (id)initWithService:(NSString *)bundleID version:(NSString *)v delegate:(id)d;
- (PKClient *)client;                 /* the server connection (valid after sessionReady) */
- (NSString *)serverName;
- (BOOL)hasAccount;

/* Check the saved account and server; refresh the token, rediscover the server if its
 * address or token changed. sessionReady or failed:needsSignIn:. */
- (void)connect;
/* Start the PIN sign-in: showPin, then (after approval) sessionReady. */
- (void)signIn;
- (void)cancelSignIn;
- (void)signOut;
/* The player's name (X-Plex-Device-Name): the PlayerName default, or "Sonora on <Mac>". */
- (NSString *)deviceName;
- (void)setPlayerName:(NSString *)name;          /* nil or empty: the default */

/* Worker threads only (they wait on the network): */
/* the plex.tv account: username, title, thumb (also kept in the defaults: PlexAccount) */
- (NSDictionary *)fetchAccount;
/* the servers the account can reach (plex.tv resources; its own first), then one's
 * music libraries: NSDictionaries server, title, key (the section), url, token, owned */
- (NSArray *)fetchServers;
- (NSArray *)librariesOn:(NSDictionary *)server;
/* Main thread: play from this library (one of librariesOn:'s); the app then
 * reloads as after sessionReady. */
- (void)useLibrary:(NSDictionary *)lib;

/* other secrets in the same place (Sonic Sage's API keys: claude-api-key, openai-api-key) */
- (NSString *)secret:(NSString *)account;
- (void)setSecret:(NSString *)value account:(NSString *)account;
- (void)removeSecret:(NSString *)account;
@end
