#import <AppKit/AppKit.h>
#import "VMMain.h"

NS_ASSUME_NONNULL_BEGIN
@interface VMApp : NSObject <NSApplicationDelegate, NSMenuItemValidation>
@property (readonly) VKVault *vault;
@property (readonly) VMMain *main;
@property (readonly) VMSettings *settings;
- (IBAction) showSettings: (nullable id)sender;
@end
NS_ASSUME_NONNULL_END
