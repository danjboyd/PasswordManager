/* The screens before the list: starting, restoring and unlocking. */
#import "VTWindow.h"

NS_ASSUME_NONNULL_BEGIN

@interface VTFirst : NSObject <VTScreen>
- (instancetype) initWithWindow: (VTWindow *)window vault: (VKVault *)vault;
/* Start or Unlock, whichever fits. */
- (void) show;
/* Called with the vault open, and a file to bring in if one was picked. */
@property (nonatomic, copy, nullable) void (^whenOpen)(NSString *_Nullable fileToBringIn);
/* Called when a passphrase was refused, to clear what the toolkit remembers of it. */
@property (nonatomic, copy, nullable) void (^whenRefused)(void);
@end

NS_ASSUME_NONNULL_END
