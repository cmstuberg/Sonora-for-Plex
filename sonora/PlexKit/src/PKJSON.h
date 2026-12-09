/* PKJSON: JSON <-> Foundation through json-c (NSDictionary, NSArray, NSString,
 * NSNumber, NSNull). */
#import <Foundation/Foundation.h>

id        PKObjectFromJSONData(NSData *data);     /* nil if not valid JSON */
NSData   *PKJSONDataFromObject(id obj);           /* compact UTF-8 */
