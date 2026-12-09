#import "PKKeychain.h"

#include <Security/Security.h>

@implementation PKKeychain

+ (NSString *)secretForService:(NSString *)service account:(NSString *)account
{
    const char *s = [service UTF8String], *a = [account UTF8String];
    UInt32 len = 0;
    void *data = NULL;
    NSString *out = nil;
    if (SecKeychainFindGenericPassword(NULL, strlen(s), s, strlen(a), a, &len, &data, NULL) == noErr) {
        out = [[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding] autorelease];
        SecKeychainItemFreeContent(NULL, data);
    }
    return out;
}

+ (BOOL)setSecret:(NSString *)secret forService:(NSString *)service account:(NSString *)account
{
    const char *s = [service UTF8String], *a = [account UTF8String], *p = [secret UTF8String];
    SecKeychainItemRef item = NULL;
    OSStatus st = SecKeychainFindGenericPassword(NULL, strlen(s), s, strlen(a), a, NULL, NULL, &item);
    if (st == noErr && item) {
        st = SecKeychainItemModifyAttributesAndData(item, NULL, strlen(p), p);
        CFRelease(item);
        return st == noErr;
    }
    return SecKeychainAddGenericPassword(NULL, strlen(s), s, strlen(a), a, strlen(p), p, NULL) == noErr;
}

+ (BOOL)removeSecretForService:(NSString *)service account:(NSString *)account
{
    const char *s = [service UTF8String], *a = [account UTF8String];
    SecKeychainItemRef item = NULL;
    OSStatus st = SecKeychainFindGenericPassword(NULL, strlen(s), s, strlen(a), a, NULL, NULL, &item);
    if (st != noErr || !item)
        return st == errSecItemNotFound;
    st = SecKeychainItemDelete(item);
    CFRelease(item);
    return st == noErr;
}
@end
