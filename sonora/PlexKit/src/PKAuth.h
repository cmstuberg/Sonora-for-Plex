/* PKAuth: signing in to Plex with a PIN, the way Plex recommends (2025+): the device
 * holds an Ed25519 key, registers its public half with the PIN, and proves itself with
 * short signed JWTs. Tokens last 7 days and are refreshed with the key, no password.
 * If plex.tv refuses that, the older PIN flow (long-lived token) is used instead.
 *
 * Synchronous; call from a worker thread. Key and token storage is the caller's.
 *
 *   PKAuth *a = [[PKAuth alloc] initWithClientIdentifier:cid product:@"Sonora" version:v];
 *   [a setPrivateKeyPEM:pem];  or  pem = [a generateKey];          // keep it secret
 *   NSDictionary *pin = [a startPin];      // code, url (open it, approve on plex.tv)
 *   NSString *token = [a pollPin:pin];     // nil until approved
 *   ... later: token = [a refreshToken];   // before the 7 days run out
 */
#import <Foundation/Foundation.h>

@interface PKAuth : NSObject {
    NSString *clientIdentifier, *product, *version;
    void     *pkey;                 /* EVP_PKEY * (Ed25519) */
    NSString *kid;
    NSString *lastError;
    BOOL      legacy;               /* the last PIN was a legacy one */
}
- (id)initWithClientIdentifier:(NSString *)cid product:(NSString *)prod version:(NSString *)ver;

/* New Ed25519 key; returns it as PEM (store it like a password). */
- (NSString *)generateKey;
- (BOOL)setPrivateKeyPEM:(NSString *)pem;
- (BOOL)hasKey;

/* PIN: returns { id, code, url, legacy } or nil (see lastError). */
- (NSDictionary *)startPin;
/* The token once the PIN is approved, nil while waiting (or on error: lastError set). */
- (NSString *)pollPin:(NSDictionary *)pin;
/* New token from the device key (JWT flow only). */
- (NSString *)refreshToken;
/* Is this token still good? (GET plex.tv/api/v2/user: 200 yes, 401 no) */
- (BOOL)tokenIsValid:(NSString *)token;

- (BOOL)usedLegacy;
- (NSString *)lastError;

/* The plex.tv headers (identity; token if given). */
- (NSDictionary *)headersWithToken:(NSString *)token;
@end
