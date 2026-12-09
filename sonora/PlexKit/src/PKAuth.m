#import "PKAuth.h"
#import "PKHTTP.h"
#import "PKJSON.h"

#include <time.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/bio.h>
#include <openssl/sha.h>

#define PLEX_CLIENTS @"https://clients.plex.tv/api/v2"
#define PLEX_TV      @"https://plex.tv/api/v2"

static NSString *b64url(const unsigned char *p, size_t n)
{
    static const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    NSMutableString *s = [NSMutableString stringWithCapacity:(n + 2) / 3 * 4];
    size_t i;
    for (i = 0; i + 2 < n; i += 3) {
        unsigned v = (p[i] << 16) | (p[i + 1] << 8) | p[i + 2];
        [s appendFormat:@"%c%c%c%c", t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63], t[v & 63]];
    }
    if (n - i == 1) {
        unsigned v = p[i] << 16;
        [s appendFormat:@"%c%c", t[v >> 18], t[(v >> 12) & 63]];
    } else if (n - i == 2) {
        unsigned v = (p[i] << 16) | (p[i + 1] << 8);
        [s appendFormat:@"%c%c%c", t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63]];
    }
    return s;
}

static NSString *b64urlData(NSData *d) { return b64url([d bytes], [d length]); }

@implementation PKAuth

- (id)initWithClientIdentifier:(NSString *)cid product:(NSString *)prod version:(NSString *)ver
{
    if ((self = [super init])) {
        clientIdentifier = [cid copy];
        product = [prod copy];
        version = [ver copy];
    }
    return self;
}

- (void)dealloc
{
    if (pkey)
        EVP_PKEY_free(pkey);
    [clientIdentifier release];
    [product release];
    [version release];
    [kid release];
    [lastError release];
    [super dealloc];
}

- (void)setError:(NSString *)e { [lastError autorelease]; lastError = [e copy]; }
- (NSString *)lastError { return lastError; }
- (BOOL)usedLegacy { return legacy; }
- (BOOL)hasKey { return pkey != NULL; }

- (void)deriveKid
{
    unsigned char pub[32], h[SHA256_DIGEST_LENGTH];
    size_t n = sizeof pub;
    EVP_PKEY_get_raw_public_key(pkey, pub, &n);
    SHA256(pub, n, h);
    [kid release];
    kid = [b64url(h, 16) retain];
}

- (NSString *)generateKey
{
    EVP_PKEY *k = EVP_PKEY_Q_keygen(NULL, NULL, "ED25519");
    BIO *b;
    char *mem;
    long len;
    NSString *pem;
    if (!k) {
        [self setError:@"key generation failed"];
        return nil;
    }
    if (pkey)
        EVP_PKEY_free(pkey);
    pkey = k;
    [self deriveKid];
    b = BIO_new(BIO_s_mem());
    PEM_write_bio_PrivateKey(b, k, NULL, NULL, 0, NULL, NULL);
    len = BIO_get_mem_data(b, &mem);
    pem = [[[NSString alloc] initWithBytes:mem length:len encoding:NSASCIIStringEncoding] autorelease];
    BIO_free(b);
    return pem;
}

- (BOOL)setPrivateKeyPEM:(NSString *)pem
{
    const char *s = [pem UTF8String];
    BIO *b = BIO_new_mem_buf((void *)s, (int)strlen(s));
    EVP_PKEY *k = PEM_read_bio_PrivateKey(b, NULL, NULL, NULL);
    BIO_free(b);
    if (!k || EVP_PKEY_get_id(k) != EVP_PKEY_ED25519) {
        if (k)
            EVP_PKEY_free(k);
        [self setError:@"not an Ed25519 private key"];
        return NO;
    }
    if (pkey)
        EVP_PKEY_free(pkey);
    pkey = k;
    [self deriveKid];
    return YES;
}

- (NSDictionary *)jwk
{
    unsigned char pub[32];
    size_t n = sizeof pub;
    EVP_PKEY_get_raw_public_key(pkey, pub, &n);
    return [NSDictionary dictionaryWithObjectsAndKeys:
            @"OKP", @"kty", @"Ed25519", @"crv", b64url(pub, n), @"x",
            kid, @"kid", @"EdDSA", @"alg", @"sig", @"use", nil];
}

/* A device JWT: header {kid, alg, typ}, payload {aud, iss, iat, exp [, nonce, scope]}. */
- (NSString *)deviceJWTWithNonce:(NSString *)nonce
{
    long now = (long)time(NULL);
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"plex.tv", @"aud", clientIdentifier, @"iss",
        [NSNumber numberWithLong:now], @"iat", [NSNumber numberWithLong:now + 300], @"exp", nil];
    NSDictionary *header = [NSDictionary dictionaryWithObjectsAndKeys:kid, @"kid", @"EdDSA", @"alg", @"JWT", @"typ", nil];
    NSString *signing;
    unsigned char sig[64];
    size_t siglen = sizeof sig;
    EVP_MD_CTX *ctx;
    if (nonce) {
        [payload setObject:nonce forKey:@"nonce"];
        [payload setObject:@"username,email,friendly_name" forKey:@"scope"];
    }
    signing = [NSString stringWithFormat:@"%@.%@", b64urlData(PKJSONDataFromObject(header)),
               b64urlData(PKJSONDataFromObject(payload))];
    ctx = EVP_MD_CTX_new();
    if (EVP_DigestSignInit(ctx, NULL, NULL, NULL, pkey) != 1 ||
        EVP_DigestSign(ctx, sig, &siglen, (const unsigned char *)[signing UTF8String], strlen([signing UTF8String])) != 1) {
        EVP_MD_CTX_free(ctx);
        [self setError:@"signing failed"];
        return nil;
    }
    EVP_MD_CTX_free(ctx);
    return [NSString stringWithFormat:@"%@.%@", signing, b64url(sig, siglen)];
}

- (NSDictionary *)headersWithToken:(NSString *)token
{
    NSMutableDictionary *h = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"application/json", @"Accept",
        clientIdentifier, @"X-Plex-Client-Identifier",
        product, @"X-Plex-Product",
        version, @"X-Plex-Version",
        @"Mac OS X", @"X-Plex-Platform",
        nil];
    if (token)
        [h setObject:token forKey:@"X-Plex-Token"];
    return h;
}

- (id)call:(NSString *)method url:(NSString *)url json:(id)body token:(NSString *)token status:(int *)status
{
    NSMutableDictionary *h = [NSMutableDictionary dictionaryWithDictionary:[self headersWithToken:token]];
    PKHTTPResponse *r;
    NSData *d = nil;
    if (body) {
        d = PKJSONDataFromObject(body);
        [h setObject:@"application/json" forKey:@"Content-Type"];
    }
    r = PKHTTPPerform(method, url, h, d, NULL);
    if (status)
        *status = [r status];
    if ([r error]) {
        [self setError:[r error]];
        return nil;
    }
    if (![r ok]) {
        NSString *msg = [[[NSString alloc] initWithData:[r data] encoding:NSUTF8StringEncoding] autorelease];
        [self setError:[NSString stringWithFormat:@"%@ %@: HTTP %d %@", method, url, [r status],
                        [msg length] > 200 ? [msg substringToIndex:200] : msg]];
        return nil;
    }
    return PKObjectFromJSONData([r data]);
}

- (NSString *)authURLForCode:(NSString *)code
{
    return [NSString stringWithFormat:@"https://app.plex.tv/auth#?clientID=%@&code=%@&context%%5Bdevice%%5D%%5Bproduct%%5D=%@",
            PKEscape(clientIdentifier), PKEscape(code), PKEscape(product)];
}

- (NSDictionary *)startPin
{
    NSDictionary *r = nil;
    if (pkey) {
        r = [self call:@"POST" url:PLEX_CLIENTS @"/pins"
                  json:[NSDictionary dictionaryWithObjectsAndKeys:[self jwk], @"jwk",
                        [NSNumber numberWithBool:YES], @"strong", nil]
                 token:nil status:NULL];
        legacy = NO;
    }
    if (![r objectForKey:@"id"]) {                       /* no key, or JWT PINs refused */
        r = [self call:@"POST" url:PLEX_TV @"/pins?strong=true" json:nil token:nil status:NULL];
        legacy = YES;
    }
    if (![r objectForKey:@"id"] || ![r objectForKey:@"code"])
        return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
            [[r objectForKey:@"id"] description], @"id",
            [r objectForKey:@"code"], @"code",
            [self authURLForCode:[r objectForKey:@"code"]], @"url",
            [NSNumber numberWithBool:legacy], @"legacy", nil];
}

- (NSString *)pollPin:(NSDictionary *)pin
{
    NSString *url;
    NSDictionary *r;
    id tok;
    if ([[pin objectForKey:@"legacy"] intValue]) {
        url = [NSString stringWithFormat:PLEX_TV @"/pins/%@", [pin objectForKey:@"id"]];
    } else {
        NSString *jwt = [self deviceJWTWithNonce:nil];
        if (!jwt)
            return nil;
        url = [NSString stringWithFormat:PLEX_CLIENTS @"/pins/%@?deviceJWT=%@", [pin objectForKey:@"id"], jwt];
    }
    [self setError:nil];
    r = [self call:@"GET" url:url json:nil token:nil status:NULL];
    tok = [r objectForKey:@"authToken"];
    return [tok isKindOfClass:[NSString class]] && [tok length] ? tok : nil;
}

- (NSString *)refreshToken
{
    NSDictionary *r;
    NSString *nonce, *jwt;
    id tok;
    if (!pkey) {
        [self setError:@"no device key"];
        return nil;
    }
    r = [self call:@"GET" url:PLEX_CLIENTS @"/auth/nonce" json:nil token:nil status:NULL];
    nonce = [r objectForKey:@"nonce"];
    if (![nonce isKindOfClass:[NSString class]])
        return nil;
    jwt = [self deviceJWTWithNonce:nonce];
    if (!jwt)
        return nil;
    r = [self call:@"POST" url:PLEX_CLIENTS @"/auth/token"
              json:[NSDictionary dictionaryWithObject:jwt forKey:@"jwt"] token:nil status:NULL];
    tok = [r objectForKey:@"auth_token"];
    if (!tok)
        tok = [r objectForKey:@"authToken"];
    return [tok isKindOfClass:[NSString class]] ? tok : nil;
}

- (BOOL)tokenIsValid:(NSString *)token
{
    int status = 0;
    [self call:@"GET" url:PLEX_TV @"/user" json:nil token:token status:&status];
    return status == 200;
}
@end
