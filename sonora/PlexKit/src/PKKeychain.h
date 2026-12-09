/* PKKeychain: the Plex token (and later the JWT key) as generic passwords in the
 * user's login keychain. Works on 10.4 and 10.5. */
#import <Foundation/Foundation.h>

@interface PKKeychain : NSObject
/* service: e.g. the app's bundle id. nil if not found. */
+ (NSString *)secretForService:(NSString *)service account:(NSString *)account;
+ (BOOL)setSecret:(NSString *)secret forService:(NSString *)service account:(NSString *)account;
+ (BOOL)removeSecretForService:(NSString *)service account:(NSString *)account;
@end
