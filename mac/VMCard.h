/* The right half of the window: one entry, or the one being added. */
#import <AppKit/AppKit.h>
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

@interface VMCard : NSViewController <NSTextFieldDelegate, NSTextViewDelegate>
- (instancetype) initWithVault: (VKVault *)vault;
/* The entry it shows, "draft" for the new one, or nil for none. */
@property (copy, nonatomic, nullable) NSString *key;
/* Another entry should be shown: after saving, or nil after deleting. */
@property (copy, nonatomic, nullable) void (^moved)(NSString *_Nullable key);
/* Keep what's being typed. */
- (void) commit;
/* Show what changed elsewhere, unless something is being typed. */
- (void) refresh;
- (void) refreshCode;
- (void) copyMain;
- (void) deleteEntry;
- (void) editField: (VKField)field;
@end

extern NSString *const VMDraftKey;

NS_ASSUME_NONNULL_END
