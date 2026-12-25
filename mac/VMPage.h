/* Pages of lines in the Settings window that are made anew when something in
 * the vault changed: the servers, and the vaults with the people in them. */
#import <AppKit/AppKit.h>
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

@interface VMPage : NSViewController
- (instancetype) initWithVault: (VKVault *)vault;
@property (readonly) VKVault *vault;
/* Show what's true now. It stays as it is if nothing changed. */
- (void) refresh;
/* Forget everything that's shown. */
- (void) clear;

/* For the pages themselves. */
/* All that a page shows, in words: it's drawn again when this differs. */
- (NSString *) state;
- (void) draw;
- (void) heading: (NSString *)text back: (nullable void (^)(void))back;
- (void) words: (NSString *)text;
- (void) line: (NSString *)title under: (NSString *)under buttons: (NSArray<NSButton *> *)buttons;
- (void) buttons: (NSArray<NSButton *> *)buttons;
- (NSButton *) button: (NSString *)title about: (nullable NSString *)what act: (void (^)(void))act;
/* What came of something: a sheet for a fault, the main window's line if not. */
- (void) told: (nullable NSError *)error else: (NSString *)words;
- (void) ask: (NSString *)title text: (NSString *)text go: (NSString *)go destroys: (BOOL)destroys then: (void (^)(void))then;
- (void) ask: (NSString *)title text: (NSString *)text labels: (NSArray<NSString *> *)labels
      values: (nullable NSArray<NSString *> *)values either: (nullable NSArray<NSString *> *)either
          go: (NSString *)go then: (void (^)(NSArray<NSString *> *texts, NSInteger choice))then;
/* Look at a server. Someone compares its certificate if it's its own. */
- (void) meet: (NSString *)address words: (NSString *)words then: (void (^)(NSString *print))then;
/* Do what may need a sign-in in the browser. */
- (void) inBrowser: (void (^)(void (^open)(NSString *url), VKDone done))act done: (VKDone)done;
@end

@interface VMServers : VMPage
- (void) signInAgain: (VKServer *)server;
@end

@interface VMVaults : VMPage
- (void) showPeopleOf: (NSString *)vault;
/* An entry should be shown in the main window. */
@property (copy, nonatomic, nullable) void (^open)(NSString *key);
@end

/* Opens a page in the browser. The tests put their own in its place. */
extern BOOL (^VMOpenPage)(NSURL *url);

NS_ASSUME_NONNULL_END
