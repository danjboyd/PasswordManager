/* The window: the list at the left, a card at the right, and under them what
 * just happened. When the vault is locked, the first screens instead. */
#import <AppKit/AppKit.h>
#import "VKVault.h"
#import "VMCard.h"
#import "VMPage.h"

NS_ASSUME_NONNULL_BEGIN

@class VMSettings;

@interface VMMain : NSWindowController <NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate, NSMenuItemValidation, NSWindowDelegate>
- (instancetype) initWithVault: (VKVault *)vault;
@property (readonly) VMCard *card;
@property (readonly) NSTableView *list;
@property (readonly) NSSearchField *searchField;
- (void) selectKey: (nullable NSString *)key;
/* The vault opened, or locked. */
- (void) switchScreens;
- (IBAction) addEntry: (nullable id)sender;
- (IBAction) lock: (nullable id)sender;
- (IBAction) undo: (nullable id)sender;
- (IBAction) deleteEntry: (nullable id)sender;
- (IBAction) copyMain: (nullable id)sender;
- (IBAction) copyUsername: (nullable id)sender;
- (IBAction) copyCode: (nullable id)sender;
- (IBAction) focusSearch: (nullable id)sender;
- (IBAction) toggleDeleted: (nullable id)sender;
- (IBAction) showHealth: (nullable id)sender;
- (IBAction) bringIn: (nullable id)sender;
- (IBAction) exportKeePass: (nullable id)sender;
- (IBAction) exportCSV: (nullable id)sender;
- (IBAction) saveCopy: (nullable id)sender;
- (IBAction) moveEntry: (nullable id)sender;
/* The Settings window, for what needs this person. */
@property (copy, nonatomic, nullable) VMSettings *(^settings)(void);
@end

/* Unlocking, and the first time. */
@interface VMFirst : NSViewController <NSTextFieldDelegate>
- (instancetype) initWithVault: (VKVault *)vault opened: (void (^)(void))opened;
- (void) show;
@end

/* The Settings window: locking, recovery, and servers. */
@interface VMSettings : NSWindowController
- (instancetype) initWithVault: (VKVault *)vault;
- (void) refresh;
- (void) showTab: (NSInteger)tab;
@property (readonly) VMServers *servers;
@property (readonly) VMVaults *vaults;
@end

/* The window with the one-time codes. */
@interface VMCodes : NSWindowController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
- (instancetype) initWithVault: (VKVault *)vault;
@property (readonly) NSTableView *list;
@property (readonly) NSSearchField *searchField;
- (void) refresh;
- (void) tick;
- (void) clear;
- (IBAction) copyChosen: (nullable id)sender;
- (IBAction) pasteCode: (nullable id)sender;
- (IBAction) bringIn: (nullable id)sender;
@end

/* What the QR codes in a picture say. nil without any, or if it's no picture. */
NSString *_Nullable VMCodesIn(NSURL *file);
/* What was brought in, if there's more to say than how much. */
void VMShowReport(NSWindow *window, VKReport *report, BOOL inFile);

/* Make a recovery code and show it once, with a button that prints it.
 * `problem` is empty when it worked. */
/* This person's code, to scan or to read out. */
void VMShowPersonCode(NSWindow *window, VKServer *server);
void VMShowNewCode(NSWindow *window, VKServer *server, void (^done)(NSString *problem));
void VMPrintCode(NSString *code);
/* Ask for a folder and save the encrypted copy there. */
void VMSaveCopy(NSWindow *window, VKVault *vault, void (^done)(NSString *words));

/* Ask for some lines of text in a sheet. `done` isn't called for Cancel. */
void VMAsk(NSWindow *window, NSString *title, NSString *text, NSArray<NSString *> *labels,
           BOOL secret, NSString *go, void (^done)(NSArray<NSString *> *values));

NS_ASSUME_NONNULL_END
