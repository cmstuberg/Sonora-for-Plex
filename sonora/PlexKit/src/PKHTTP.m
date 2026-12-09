#import "PKHTTP.h"

#include <stdio.h>
#include "ppctls.h"

@interface PKHTTPResponse (Private)
- (id)initWithStatus:(int)s data:(NSData *)d headers:(NSDictionary *)h error:(NSString *)e;
@end

@implementation PKHTTPResponse
- (id)initWithStatus:(int)s data:(NSData *)d headers:(NSDictionary *)h error:(NSString *)e
{
    if ((self = [super init])) {
        status = s;
        data = [d retain];
        headers = [h retain];
        error = [e copy];
    }
    return self;
}
- (void)dealloc
{
    [data release];
    [headers release];
    [error release];
    [super dealloc];
}
- (int)status { return status; }
- (NSData *)data { return data; }
- (NSDictionary *)headers { return headers; }
- (NSString *)header:(NSString *)name { return [headers objectForKey:[name lowercaseString]]; }
- (NSString *)error { return error; }
- (BOOL)ok { return status >= 200 && status < 300; }
@end

typedef struct {
    NSMutableData       *body;
    FILE                *file;
    NSMutableDictionary *headers;
    volatile int        *cancel;
} sink;

static size_t on_body(char *p, size_t size, size_t n, void *ctx)
{
    sink *s = ctx;
    size_t len = size * n;
    if (s->file)
        return fwrite(p, 1, len, s->file);
    [s->body appendBytes:p length:len];
    return len;
}

static size_t on_header(char *p, size_t size, size_t n, void *ctx)
{
    sink *s = ctx;
    size_t len = size * n;
    NSString *line = [[[NSString alloc] initWithBytes:p length:len encoding:NSISOLatin1StringEncoding] autorelease];
    NSRange colon = [line rangeOfString:@":"];
    if ([line hasPrefix:@"HTTP/"])
        [s->headers removeAllObjects];            /* a new response (after a redirect) */
    else if (colon.location != NSNotFound) {
        NSString *k = [[line substringToIndex:colon.location] lowercaseString];
        NSString *v = [[line substringFromIndex:colon.location + 1]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [s->headers setObject:v forKey:k];
    }
    return len;
}

static int on_progress(void *ctx, curl_off_t a, curl_off_t b, curl_off_t c, curl_off_t d)
{
    sink *s = ctx;
    return s->cancel && *s->cancel ? 1 : 0;
}

PKHTTPResponse *PKHTTPPerform(NSString *method, NSString *url, NSDictionary *headers,
                              NSData *body, PKHTTPOptions *opt)
{
    PKHTTPOptions o;
    CURL *h;
    CURLcode rc;
    struct curl_slist *hl = NULL;
    sink s;
    long code = 0;
    NSEnumerator *e;
    NSString *k, *err = nil;
    PKHTTPResponse *r;

    memset(&o, 0, sizeof o);
    if (opt)
        o = *opt;
    memset(&s, 0, sizeof s);
    s.body = [NSMutableData data];
    s.headers = [NSMutableDictionary dictionary];
    s.cancel = o.cancel;

    ppctls_global_init();
    if (!(h = curl_easy_init()))
        return [[[PKHTTPResponse alloc] initWithStatus:0 data:nil headers:nil error:@"curl init failed"] autorelease];
    ppctls_curl_setup(h);
    curl_easy_setopt(h, CURLOPT_URL, [url UTF8String]);
    curl_easy_setopt(h, CURLOPT_TIMEOUT_MS, (long)((o.timeout > 0 ? o.timeout : 30) * 1000));
    curl_easy_setopt(h, CURLOPT_CONNECTTIMEOUT_MS, (long)((o.connectTimeout > 0 ? o.connectTimeout : 8) * 1000));
    curl_easy_setopt(h, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(h, CURLOPT_ACCEPT_ENCODING, "");    /* gzip if the server offers */
    curl_easy_setopt(h, CURLOPT_WRITEFUNCTION, on_body);
    curl_easy_setopt(h, CURLOPT_WRITEDATA, &s);
    curl_easy_setopt(h, CURLOPT_HEADERFUNCTION, on_header);
    curl_easy_setopt(h, CURLOPT_HEADERDATA, &s);
    curl_easy_setopt(h, CURLOPT_NOPROGRESS, 0L);
    curl_easy_setopt(h, CURLOPT_XFERINFOFUNCTION, on_progress);
    curl_easy_setopt(h, CURLOPT_XFERINFODATA, &s);
    if (o.insecure) {
        curl_easy_setopt(h, CURLOPT_SSL_VERIFYPEER, 0L);
        curl_easy_setopt(h, CURLOPT_SSL_VERIFYHOST, 0L);
    }

    if ([method isEqualToString:@"GET"]) {
        curl_easy_setopt(h, CURLOPT_HTTPGET, 1L);
    } else {
        curl_easy_setopt(h, CURLOPT_CUSTOMREQUEST, [method UTF8String]);
        if (body || [method isEqualToString:@"POST"]) {
            curl_easy_setopt(h, CURLOPT_POSTFIELDS, body ? [body bytes] : "");
            curl_easy_setopt(h, CURLOPT_POSTFIELDSIZE, (long)(body ? [body length] : 0));
        }
    }

    e = [headers keyEnumerator];
    while ((k = [e nextObject]))
        hl = curl_slist_append(hl, [[NSString stringWithFormat:@"%@: %@", k, [headers objectForKey:k]] UTF8String]);
    hl = curl_slist_append(hl, "Expect:");
    curl_easy_setopt(h, CURLOPT_HTTPHEADER, hl);

    if (o.writeToFile) {
        s.file = fopen(o.writeToFile, o.resumeFrom > 0 ? "ab" : "wb");
        if (!s.file) {
            curl_slist_free_all(hl);
            curl_easy_cleanup(h);
            return [[[PKHTTPResponse alloc] initWithStatus:0 data:nil headers:nil
                                                     error:@"can't write the download file"] autorelease];
        }
    }
    if (o.resumeFrom > 0)
        curl_easy_setopt(h, CURLOPT_RESUME_FROM_LARGE, (curl_off_t)o.resumeFrom);

    rc = curl_easy_perform(h);
    curl_easy_getinfo(h, CURLINFO_RESPONSE_CODE, &code);
    if (rc != CURLE_OK)
        err = (rc == CURLE_ABORTED_BY_CALLBACK) ? @"cancelled" : [NSString stringWithUTF8String:curl_easy_strerror(rc)];
    if (s.file)
        fclose(s.file);
    curl_slist_free_all(hl);
    curl_easy_cleanup(h);

    r = [[PKHTTPResponse alloc] initWithStatus:(rc == CURLE_OK ? (int)code : 0)
                                          data:s.body headers:s.headers error:err];
    return [r autorelease];
}

NSString *PKEscape(NSString *s)
{
    CFStringRef out = CFURLCreateStringByAddingPercentEscapes(NULL, (CFStringRef)s, NULL,
                                                              CFSTR("!*'();:@&=+$,/?#[]%\" <>"),
                                                              kCFStringEncodingUTF8);
    return [(NSString *)out autorelease];
}

NSString *PKQueryString(NSDictionary *query)
{
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [[[query allKeys] sortedArrayUsingSelector:@selector(compare:)] objectEnumerator];
    NSString *k;
    while ((k = [e nextObject]))
        [parts addObject:[NSString stringWithFormat:@"%@=%@", PKEscape(k),
                          PKEscape([[query objectForKey:k] description])]];
    return [parts componentsJoinedByString:@"&"];
}
