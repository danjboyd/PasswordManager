/* Choosing what to fill in: the logins for the page first, and a search for
 * the rest. The filling extension shows it, and so do the tests. */
#import <AppKit/AppKit.h>
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

@interface VMChoose : NSViewController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
- (instancetype) initWithVault: (VKVault *)vault pages: (NSArray<NSString *> *)pages field: (VKField)field
                          done: (void (^)(VKEntry *_Nullable entry))done;
@property (readonly) NSTableView *list;
@property (readonly) NSSearchField *searchField;
/* What the person sees in place of a list. */
- (void) say: (NSString *)words;
/* The vault opened. */
- (void) show;
- (void) vaultLocked;
- (IBAction) fill: (nullable id)sender;
@end

NS_ASSUME_NONNULL_END
