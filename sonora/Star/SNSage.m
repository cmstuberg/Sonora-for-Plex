#import "SNSage.h"
#import "PKHTTP.h"
#import "PKJSON.h"

static NSString *instructions(void)
{
    return @"You are Sonic Sage, the music curator inside Sonora, a player for the listener's own music "
            "library. Given a request (a mood, a moment, an activity, a sound, a genre, an era, a theme), "
            "choose up to 30 songs that fit it well, in a good listening order. Strongly prefer songs by the "
            "artists listed: they are the ones in the listener's library. Add songs by other artists only if "
            "too few of theirs fit. Use each song's title and artist exactly as released, without notes such "
            "as \"(Remastered)\". Also give the mix a short, evocative title.";
}

static NSString *request(NSString *prompt, NSArray *artists)
{
    return [NSString stringWithFormat:@"Artists in my library, most played first:\n%@\n\nRequest: %@",
            [artists componentsJoinedByString:@"; "], prompt];
}

static NSDictionary *schema(void)
{
    NSDictionary *song = [NSDictionary dictionaryWithObjectsAndKeys:@"object", @"type",
        [NSDictionary dictionaryWithObjectsAndKeys:
            [NSDictionary dictionaryWithObject:@"string" forKey:@"type"], @"title",
            [NSDictionary dictionaryWithObject:@"string" forKey:@"type"], @"artist", nil], @"properties",
        [NSArray arrayWithObjects:@"title", @"artist", nil], @"required",
        (id)kCFBooleanFalse, @"additionalProperties", nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:@"object", @"type",
        [NSDictionary dictionaryWithObjectsAndKeys:
            [NSDictionary dictionaryWithObject:@"string" forKey:@"type"], @"title",
            [NSDictionary dictionaryWithObjectsAndKeys:@"array", @"type", song, @"items", nil], @"songs", nil], @"properties",
        [NSArray arrayWithObjects:@"title", @"songs", nil], @"required",
        (id)kCFBooleanFalse, @"additionalProperties", nil];
}

static NSString *apiError(PKHTTPResponse *r, NSString *who)
{
    id body = [r data] ? PKObjectFromJSONData([r data]) : nil;
    id msg = [body isKindOfClass:[NSDictionary class]] ? [[body objectForKey:@"error"] objectForKey:@"message"] : nil;
    if (![r status])
        return [NSString stringWithFormat:@"Couldn't reach %@ (%@)", who, [r error] ? [r error] : @"no answer"];
    if ([r status] == 401 || [r status] == 403)
        return [NSString stringWithFormat:@"%@ didn't accept the API key (HTTP %d)", who, [r status]];
    if ([r status] == 429)
        return [NSString stringWithFormat:@"%@ is busy or the account's limit is reached (HTTP 429); try again shortly", who];
    return [NSString stringWithFormat:@"%@: HTTP %d%@%@", who, [r status], msg ? @", " : @"", msg ? msg : @""];
}

@interface SNSage (Private)
+ (NSDictionary *)ask:(NSString *)instr request:(NSString *)req schema:(NSDictionary *)sc model:(NSString *)model
                  key:(NSString *)key error:(NSString **)err;
@end

@implementation SNSage

+ (BOOL)isClaude:(NSString *)model { return [model hasPrefix:@"claude"]; }

+ (void)pricesFor:(NSString *)model input:(double *)inPer output:(double *)outPer
{
    /* list prices, $ per million tokens (Anthropic's as of late 2026; OpenAI's a guess) */
    if ([model isEqual:@"claude-opus-5-5"]) { *inPer = 4; *outPer = 20; }
    else if ([model isEqual:@"claude-sonnet-5-5"]) { *inPer = 2; *outPer = 10; }
    else if ([model isEqual:@"claude-haiku-5-5"]) { *inPer = 0.10; *outPer = 0.50; }
    else if ([model isEqual:@"gpt-4o"]) { *inPer = 2.50; *outPer = 10; }
    else { *inPer = 0; *outPer = 0; }
}

+ (NSString *)checkKey:(NSString *)key claude:(BOOL)claude
{
    PKHTTPOptions opt;
    PKHTTPResponse *r;
    memset(&opt, 0, sizeof opt);
    opt.timeout = 30;
    if (claude)
        r = PKHTTPPerform(@"GET", @"https://api.anthropic.com/v1/models?limit=1",
                          [NSDictionary dictionaryWithObjectsAndKeys:key, @"x-api-key", @"2026-10-21", @"anthropic-version", nil],
                          nil, &opt);
    else
        r = PKHTTPPerform(@"GET", @"https://api.openai.com/v1/models",
                          [NSDictionary dictionaryWithObject:[@"Bearer " stringByAppendingString:key] forKey:@"authorization"],
                          nil, &opt);
    return [r ok] ? nil : apiError(r, claude ? @"Claude" : @"OpenAI");
}

+ (NSDictionary *)songsFor:(NSString *)prompt artists:(NSArray *)artists model:(NSString *)model
                       key:(NSString *)key error:(NSString **)err
{
    return [self ask:instructions() request:request(prompt, artists) schema:schema() model:model key:key error:err];
}

/* the AI DJ: what to play next after these, and a line to say */
+ (NSDictionary *)djAfter:(NSArray *)recent artists:(NSArray *)artists model:(NSString *)model
                      key:(NSString *)key error:(NSString **)err
{
    NSMutableDictionary *sc = [NSMutableDictionary dictionaryWithDictionary:schema()];
    NSMutableDictionary *props = [NSMutableDictionary dictionaryWithDictionary:[sc objectForKey:@"properties"]];
    [props setObject:[NSDictionary dictionaryWithObject:@"string" forKey:@"type"] forKey:@"line"];
    [props removeObjectForKey:@"title"];
    [sc setObject:props forKey:@"properties"];
    [sc setObject:[NSArray arrayWithObjects:@"line", @"songs", nil] forKey:@"required"];
    return [self ask:@"You are DJ Sage, the guest DJ inside Sonora, a player for the listener's own music library. You get "
                      "the songs just played. Choose the next 2 songs to slip in: they should follow on naturally (a "
                      "related artist, a kindred sound, a nod to the same scene or era), now and then a pleasant "
                      "surprise, never one already listed. Only choose songs by the artists listed: they are in the "
                      "listener's library. Use titles and artists exactly as released. Also write the line you'd say "
                      "on air before them: one or two short, warm sentences (under 150 characters in all) that say why they fit, like a radio DJ "
                      "(no greetings, no emoji, no quotation marks around the titles)."
             request:[NSString stringWithFormat:@"Artists in my library, most played first:\n%@\n\nJust played, most recent last:\n%@",
                      [artists componentsJoinedByString:@"; "], [recent componentsJoinedByString:@"\n"]]
              schema:sc model:model key:key error:err];
}

+ (NSDictionary *)ask:(NSString *)instr request:(NSString *)req schema:(NSDictionary *)sc model:(NSString *)model
                  key:(NSString *)key error:(NSString **)err
{
    PKHTTPOptions opt;
    PKHTTPResponse *r;
    NSMutableDictionary *body, *headers;
    NSString *text = nil;
    id reply;
    int inTokens = 0, outTokens = 0;
    memset(&opt, 0, sizeof opt);
    opt.timeout = 180;
    *err = nil;
    if ([self isClaude:model]) {
        /* The Messages API: structured output for the JSON; low effort (a light task);
         * for Opus and Sonnet, server-side fallback in case a safety classifier declines */
        NSMutableDictionary *outputConfig = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"low", @"effort",
            [NSDictionary dictionaryWithObjectsAndKeys:@"json_schema", @"type", sc, @"schema", nil], @"format", nil];
        BOOL fallbacks = [model hasPrefix:@"claude-opus"] || [model hasPrefix:@"claude-sonnet"];
        body = [NSMutableDictionary dictionaryWithObjectsAndKeys:model, @"model", [NSNumber numberWithInt:8000], @"max_tokens",
                instr, @"system", outputConfig, @"output_config",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"user", @"role",
                                          req, @"content", nil]], @"messages", nil];
        headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:key, @"x-api-key", @"2026-10-21", @"anthropic-version",
                   @"application/json", @"content-type", nil];
        if (fallbacks) {
            [body setObject:@"default" forKey:@"fallbacks"];
            [headers setObject:@"server-side-fallback-2026-07-01" forKey:@"anthropic-beta"];
        }
        r = PKHTTPPerform(@"POST", @"https://api.anthropic.com/v1/messages", headers, PKJSONDataFromObject(body), &opt);
        reply = [r data] ? PKObjectFromJSONData([r data]) : nil;
        if (![r ok] || ![reply isKindOfClass:[NSDictionary class]]) {
            *err = apiError(r, @"Claude");
            return nil;
        }
        inTokens = [[[reply objectForKey:@"usage"] objectForKey:@"input_tokens"] intValue];
        outTokens = [[[reply objectForKey:@"usage"] objectForKey:@"output_tokens"] intValue];
        if ([[reply objectForKey:@"stop_reason"] isEqual:@"refusal"]) {
            *err = @"Claude declined that request; try asking another way";
            return nil;
        }
        {
            NSEnumerator *e = [[reply objectForKey:@"content"] objectEnumerator];
            NSDictionary *b;
            while ((b = [e nextObject]))
                if ([[b objectForKey:@"type"] isEqual:@"text"])
                    text = [b objectForKey:@"text"];
        }
    } else {
        /* OpenAI Chat Completions, asked for a JSON object */
        body = [NSMutableDictionary dictionaryWithObjectsAndKeys:model, @"model",
                [NSDictionary dictionaryWithObject:@"json_object" forKey:@"type"], @"response_format",
                [NSArray arrayWithObjects:
                 [NSDictionary dictionaryWithObjectsAndKeys:@"system", @"role",
                  [instr stringByAppendingFormat:@" Answer with a JSON object matching this JSON schema: %@",
                   [[[NSString alloc] initWithData:PKJSONDataFromObject(sc) encoding:NSUTF8StringEncoding] autorelease]], @"content", nil],
                 [NSDictionary dictionaryWithObjectsAndKeys:@"user", @"role", req, @"content", nil], nil],
                @"messages", nil];
        headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:[@"Bearer " stringByAppendingString:key], @"authorization",
                   @"application/json", @"content-type", nil];
        r = PKHTTPPerform(@"POST", @"https://api.openai.com/v1/chat/completions", headers, PKJSONDataFromObject(body), &opt);
        reply = [r data] ? PKObjectFromJSONData([r data]) : nil;
        if (![r ok] || ![reply isKindOfClass:[NSDictionary class]]) {
            *err = apiError(r, @"OpenAI");
            return nil;
        }
        text = [[[[reply objectForKey:@"choices"] lastObject] objectForKey:@"message"] objectForKey:@"content"];
        inTokens = [[[reply objectForKey:@"usage"] objectForKey:@"prompt_tokens"] intValue];
        outTokens = [[[reply objectForKey:@"usage"] objectForKey:@"completion_tokens"] intValue];
    }
    reply = text ? PKObjectFromJSONData([text dataUsingEncoding:NSUTF8StringEncoding]) : nil;
    if (![reply isKindOfClass:[NSDictionary class]] || ![[reply objectForKey:@"songs"] isKindOfClass:[NSArray class]]) {
        *err = @"The answer didn't have a list of songs; try again";
        return nil;
    }
    reply = [NSMutableDictionary dictionaryWithDictionary:reply];
    [reply setObject:[NSNumber numberWithInt:inTokens] forKey:@"_in"];
    [reply setObject:[NSNumber numberWithInt:outTokens] forKey:@"_out"];
    return reply;
}
@end
