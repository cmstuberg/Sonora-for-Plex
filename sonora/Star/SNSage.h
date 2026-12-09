/* SNSage: Sonic Sage's question to a language model: "songs for this request", answered
 * as JSON {title, songs: [{title, artist}]}. Claude (the Messages API, structured output)
 * or OpenAI (Chat Completions, a JSON object), with the user's own key. One synchronous
 * call: run it on a worker thread. The library's artists go with the request, so the
 * picks lean towards what's there to play. The key is only ever put in a header. */
#import <Foundation/Foundation.h>

@interface SNSage : NSObject
/* model: a Claude model id ("claude-...") or an OpenAI one. nil on failure (*err says why). */
+ (NSDictionary *)songsFor:(NSString *)prompt artists:(NSArray *)artistNames model:(NSString *)model
                       key:(NSString *)key error:(NSString **)err;
/* The AI DJ: {line, songs: [{title, artist}]} to follow the recent ones ("Title - Artist"). */
+ (NSDictionary *)djAfter:(NSArray *)recent artists:(NSArray *)artistNames model:(NSString *)model
                      key:(NSString *)key error:(NSString **)err;
+ (BOOL)isClaude:(NSString *)model;
/* Does the key work? (lists the models: costs nothing) nil if it does, else why not. */
+ (NSString *)checkKey:(NSString *)key claude:(BOOL)claude;
/* the price of a request, $ per million tokens in and out (0 if unknown) */
+ (void)pricesFor:(NSString *)model input:(double *)inPer output:(double *)outPer;
/* songsFor's answer carries "_in" and "_out": the tokens it used (when the API says) */
@end
