/* PKHTTP: one synchronous HTTP(S) request through the bundled curl + OpenSSL 3.
 * Call from a worker thread, never the main thread. */
#import <Foundation/Foundation.h>

@interface PKHTTPResponse : NSObject {
    int           status;          /* HTTP status, 0 if no response */
    NSData       *data;
    NSDictionary *headers;         /* lower-cased names */
    NSString     *error;           /* transport error, nil if a response came back */
}
- (int)status;
- (NSData *)data;
- (NSDictionary *)headers;
- (NSString *)header:(NSString *)name;
- (NSString *)error;
- (BOOL)ok;                        /* 2xx */
@end

/* Options; zero means the default. */
typedef struct PKHTTPOptions {
    double        timeout;         /* whole request, seconds (default 30) */
    double        connectTimeout;  /* seconds (default 8) */
    volatile int *cancel;          /* non-zero aborts */
    const char   *writeToFile;     /* stream the body to this path instead of memory */
    long long     resumeFrom;      /* Range: bytes=N- (with writeToFile: append) */
    BOOL          insecure;        /* skip certificate checks (never for plex.tv) */
} PKHTTPOptions;

PKHTTPResponse *PKHTTPPerform(NSString *method, NSString *url, NSDictionary *headers,
                              NSData *body, PKHTTPOptions *opt);

/* Percent-escape a query value (everything but unreserved characters). */
NSString *PKEscape(NSString *s);
/* "a=1&b=2", keys sorted, values escaped. */
NSString *PKQueryString(NSDictionary *query);
