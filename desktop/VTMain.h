/* The list, the card and the status bar. */
#import "VTWindow.h"
#import "VTWatch.h"
#import "VTUpdate.h"

NS_ASSUME_NONNULL_BEGIN

@interface VTMain : NSObject <VTScreen>
- (instancetype) initWithWindow: (VTWindow *)window vault: (VKVault *)vault;
- (void) show;
/* To say what else locks the vault. */
@property (nonatomic, strong) VTWatch *watch;
/* nil if this copy doesn't update itself. */
@property (nonatomic, strong, nullable) VTUpdate *update;
- (void) bringInFile: (NSString *)path;
/* The app's clock, once a second. */
- (void) secondPassed;

/* The app menu's commands. */
/* Keep what's being typed on the card. */
- (void) commitEdit;
- (IBAction) showPasswords: (nullable id)sender;
- (IBAction) showDeleted: (nullable id)sender;
- (IBAction) showHealth: (nullable id)sender;
- (IBAction) showServer: (nullable id)sender;
- (IBAction) showVaults: (nullable id)sender;
- (IBAction) moveEntry: (nullable id)sender;
- (IBAction) copyToOpenVault: (nullable id)sender;
- (IBAction) showLocking: (nullable id)sender;
- (IBAction) showUpdate: (nullable id)sender;
- (IBAction) focusSearch: (nullable id)sender;
- (IBAction) addEntry: (nullable id)sender;
/// Copy some of the text in a field. It leaves the clipboard like a password.
- (BOOL) copyWords: (NSString *)words;
- (IBAction) changePassword: (nullable id)sender;
- (IBAction) copyMain: (nullable id)sender;
- (IBAction) copyUsername: (nullable id)sender;
- (IBAction) copyCode: (nullable id)sender;
- (IBAction) deleteEntry: (nullable id)sender;
- (IBAction) undo: (nullable id)sender;
- (IBAction) bringIn: (nullable id)sender;
- (IBAction) exportKeePass: (nullable id)sender;
- (IBAction) exportCSV: (nullable id)sender;
- (IBAction) saveCopy: (nullable id)sender;
- (IBAction) makeRecoveryCode: (nullable id)sender;
@end

@interface VTMain (InCodes)       /* VTCodes.m has it */
/// A code that was copied, on the screen with the codes. NO if there's none.
- (BOOL) pastesCode;
@end

NS_ASSUME_NONNULL_END
