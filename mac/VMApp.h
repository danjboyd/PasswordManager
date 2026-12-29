#import <AppKit/AppKit.h>
#import "VMMain.h"

NS_ASSUME_NONNULL_BEGIN
@interface VMApp : NSObject <NSApplicationDelegate, NSMenuItemValidation>
@property (readonly) VKVault *vault;
@property (readonly) VMMain *main;
@property (readonly) VMSettings *settings;
- (IBAction) showSettings: (nullable id)sender;
@property (readonly, nullable) VMCodes *codes;
- (IBAction) showCodes: (nullable id)sender;
/* Clears what AppKit remembers of the texts it showed. Only while it's locked. */
- (void) forgetTyped;
@end
NS_ASSUME_NONNULL_END
