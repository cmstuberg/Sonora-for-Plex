#import "PKJSON.h"

#include <json.h>

static id from_json(json_object *o)
{
    switch (json_object_get_type(o)) {
    case json_type_null:
        return [NSNull null];
    case json_type_boolean:
        return [NSNumber numberWithBool:json_object_get_boolean(o) ? YES : NO];
    case json_type_double:
        return [NSNumber numberWithDouble:json_object_get_double(o)];
    case json_type_int:
        return [NSNumber numberWithLongLong:json_object_get_int64(o)];
    case json_type_string:
        return [[[NSString alloc] initWithBytes:json_object_get_string(o)
                                         length:json_object_get_string_len(o)
                                       encoding:NSUTF8StringEncoding] autorelease];
    case json_type_array: {
        size_t i, n = json_object_array_length(o);
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:n];
        for (i = 0; i < n; i++) {
            id v = from_json(json_object_array_get_idx(o, i));
            [a addObject:v ? v : [NSNull null]];
        }
        return a;
    }
    case json_type_object: {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        json_object_object_foreach(o, key, val) {
            id v = from_json(val);
            NSString *k = [NSString stringWithUTF8String:key];
            if (k)
                [d setObject:v ? v : [NSNull null] forKey:k];
        }
        return d;
    }
    }
    return nil;
}

id PKObjectFromJSONData(NSData *data)
{
    json_tokener *tok;
    json_object *o;
    id r = nil;
    if (![data length])
        return nil;
    tok = json_tokener_new();
    o = json_tokener_parse_ex(tok, [data bytes], (int)[data length]);
    if (o && json_tokener_get_error(tok) == json_tokener_success)
        r = from_json(o);
    if (o)
        json_object_put(o);
    json_tokener_free(tok);
    return r;
}

static json_object *to_json(id obj)
{
    if (!obj || obj == [NSNull null])
        return NULL;
    if ([obj isKindOfClass:[NSString class]])
        return json_object_new_string([obj UTF8String]);
    if ([obj isKindOfClass:[NSNumber class]]) {
        const char *t = [obj objCType];
        if (obj == (id)kCFBooleanTrue || obj == (id)kCFBooleanFalse)
            return json_object_new_boolean([obj boolValue]);
        if (*t == 'f' || *t == 'd')
            return json_object_new_double([obj doubleValue]);
        return json_object_new_int64([obj longLongValue]);
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        json_object *a = json_object_new_array();
        NSEnumerator *e = [obj objectEnumerator];
        id v;
        while ((v = [e nextObject]))
            json_object_array_add(a, to_json(v));
        return a;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        json_object *d = json_object_new_object();
        NSEnumerator *e = [[[obj allKeys] sortedArrayUsingSelector:@selector(compare:)] objectEnumerator];
        NSString *k;
        while ((k = [e nextObject]))
            json_object_object_add(d, [[k description] UTF8String], to_json([obj objectForKey:k]));
        return d;
    }
    return json_object_new_string([[obj description] UTF8String]);
}

NSData *PKJSONDataFromObject(id obj)
{
    json_object *o = to_json(obj);
    const char *s = json_object_to_json_string_ext(o, JSON_C_TO_STRING_PLAIN | JSON_C_TO_STRING_NOSLASHESCAPE);
    NSData *d = [NSData dataWithBytes:s length:strlen(s)];
    json_object_put(o);
    return d;
}
