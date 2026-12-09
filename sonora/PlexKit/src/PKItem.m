#import "PKItem.h"

static id first(id a)
{
    return [a isKindOfClass:[NSArray class]] && [a count] ? [a objectAtIndex:0] : nil;
}

@implementation PKItem

+ (id)itemWithDictionary:(NSDictionary *)d
{
    Class c = [[d objectForKey:@"type"] isEqual:@"track"] ? [PKTrack class] : [PKItem class];
    return [[[c alloc] initWithDictionary:d] autorelease];
}

+ (NSArray *)itemsFromContainer:(NSDictionary *)mc
{
    NSMutableArray *out = [NSMutableArray array];
    NSString *keys[] = { @"Metadata", @"Directory" };
    int k;
    for (k = 0; k < 2; k++) {
        NSArray *a = [mc objectForKey:keys[k]];
        NSEnumerator *e;
        NSDictionary *d;
        if (![a isKindOfClass:[NSArray class]])
            continue;
        e = [a objectEnumerator];
        while ((d = [e nextObject]))
            if ([d isKindOfClass:[NSDictionary class]])
                [out addObject:[PKItem itemWithDictionary:d]];
    }
    return out;
}

- (id)initWithDictionary:(NSDictionary *)d
{
    if ((self = [super init]))
        dict = [d retain];
    return self;
}

- (void)dealloc
{
    [dict release];
    [super dealloc];
}

- (NSDictionary *)dictionary { return dict; }

- (NSString *)string:(NSString *)key
{
    id v = [dict objectForKey:key];
    if ([v isKindOfClass:[NSString class]])
        return v;
    if ([v isKindOfClass:[NSNumber class]])
        return [v stringValue];
    return nil;
}

- (long long)integer:(NSString *)key
{
    id v = [dict objectForKey:key];
    /* NSString -longLongValue is 10.5+: parse strings ourselves */
    if ([v isKindOfClass:[NSString class]])
        return strtoll([v UTF8String], NULL, 10);
    return [v isKindOfClass:[NSNumber class]] ? [v longLongValue] : 0;
}

- (double)number:(NSString *)key
{
    id v = [dict objectForKey:key];
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]])
        return [v doubleValue];
    return 0;
}

- (NSString *)ratingKey { return [self string:@"ratingKey"]; }
- (NSString *)key { return [self string:@"key"]; }
- (NSString *)title { return [self string:@"title"]; }
- (NSString *)typeName { return [self string:@"type"]; }
- (PKType)itemType
{
    NSString *t = [self typeName];
    if ([t isEqual:@"artist"]) return PKTypeArtist;
    if ([t isEqual:@"album"]) return PKTypeAlbum;
    if ([t isEqual:@"track"]) return PKTypeTrack;
    if ([t isEqual:@"playlist"]) return PKTypePlaylist;
    return PKTypeUnknown;
}
- (NSString *)parentTitle { return [self string:@"parentTitle"]; }
- (NSString *)grandparentTitle { return [self string:@"grandparentTitle"]; }
- (NSString *)thumb { return [self string:@"thumb"]; }
- (NSString *)parentThumb { return [self string:@"parentThumb"]; }
- (int)index { return (int)[self integer:@"index"]; }
- (int)parentIndex { return (int)[self integer:@"parentIndex"]; }
- (int)year { return (int)[self integer:@"year"]; }
- (double)duration { return [self integer:@"duration"] / 1000.0; }
- (int)userRating { return (int)[self number:@"userRating"]; }
- (int)viewCount { return (int)[self integer:@"viewCount"]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@ %@ %@>", [self typeName], [self ratingKey], [self title]]; }
@end

@implementation PKTrack

- (NSDictionary *)media { return first([dict objectForKey:@"Media"]); }
- (NSDictionary *)part { return first([[self media] objectForKey:@"Part"]); }

- (NSDictionary *)audioStream
{
    NSArray *streams = [[self part] objectForKey:@"Stream"];
    NSEnumerator *e;
    NSDictionary *s;
    if (![streams isKindOfClass:[NSArray class]])
        return nil;
    e = [streams objectEnumerator];
    while ((s = [e nextObject]))
        if ([[s objectForKey:@"streamType"] intValue] == 2)
            return s;
    return nil;
}

- (NSString *)partKey { id v = [[self part] objectForKey:@"key"]; return [v isKindOfClass:[NSString class]] ? v : nil; }
- (NSString *)container
{
    id v = [[self part] objectForKey:@"container"];
    if (!v)
        v = [[self media] objectForKey:@"container"];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
- (NSString *)codec
{
    id v = [[self media] objectForKey:@"audioCodec"];
    if (!v)
        v = [[self audioStream] objectForKey:@"codec"];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
- (long long)partSize
{
    id v = [[self part] objectForKey:@"size"];      /* NSString -longLongValue is 10.5+ */
    if ([v isKindOfClass:[NSString class]])
        return strtoll([v UTF8String], NULL, 10);
    return [v isKindOfClass:[NSNumber class]] ? [v longLongValue] : 0;
}
- (int)sampleRate { return [[[self audioStream] objectForKey:@"samplingRate"] intValue]; }
- (int)bitDepth { return [[[self audioStream] objectForKey:@"bitDepth"] intValue]; }

/* Names checked on PMS 1.43.5 (ENDPOINTS.md); the server sends them as strings. */
- (id)loudnessValue:(NSString *)name
{
    NSDictionary *s = [self audioStream];
    id v = [s objectForKey:name];
    return [v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]] ? v : nil;
}
- (BOOL)hasLoudness { return [self loudnessValue:@"gain"] != nil; }
- (double)gain { return [[self loudnessValue:@"gain"] doubleValue]; }
- (double)albumGain
{
    id v = [self loudnessValue:@"albumGain"];
    return v ? [v doubleValue] : [self gain];
}
- (double)peak { return [[self loudnessValue:@"peak"] doubleValue]; }
- (double)albumPeak
{
    id v = [self loudnessValue:@"albumPeak"];
    return v ? [v doubleValue] : [self peak];
}
- (NSString *)startRamp { return [[self audioStream] objectForKey:@"startRamp"]; }
- (NSString *)endRamp { return [[self audioStream] objectForKey:@"endRamp"]; }
@end
