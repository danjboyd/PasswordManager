/* Touch ID: the key that opens the vault, in the Mac's Secure Enclave, and the
 * folder that the app shares with its filling extension. Both need a build
 * signed by a registered Apple developer. Without one, the app has neither. */
#import <Foundation/Foundation.h>
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

@interface VMKeeper : NSObject
/* Where the vault is: in the shared folder if this build may use it. */
+ (NSString *) path;
/* This Mac has Touch ID, it's set up, and this build may keep a key. */
+ (BOOL) canAsk;
/* The system still has the key. It drops it when a finger is added or removed. */
+ (BOOL) has;
/* Wipes `key` in any case. */
+ (BOOL) keep: (NSMutableData *)key;
+ (void) drop;
/* Shows the system's question. `done` gets nil if it wasn't answered. */
+ (void) take: (NSString *)why done: (void (^)(NSMutableData *_Nullable key))done;
/* Sites and sign-in names in Apple's list, for suggestions in fields. */
+ (BOOL) suggests;
+ (void) setSuggests: (BOOL)on;
+ (void) suggestFrom: (VKVault *)vault;
@end

NS_ASSUME_NONNULL_END
