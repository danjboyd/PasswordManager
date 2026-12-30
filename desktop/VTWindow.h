/* What the screens share: one window whose content is swapped between
 * Trellis screens, and the loading of those screens. */
#import <AppKit/AppKit.h>
#import "TRLoader.h"
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

/* A screen sees key presses before the window does. */
@protocol VTScreen <NSObject>
/* YES if the key was handled. */
- (BOOL) screenKeyDown: (NSEvent *)event;
@optional
/* After a click gave the keyboard to something else. */
- (void) screenClicked;
@required
/* The screen is in the window. Put the keyboard where it belongs. */
- (void) screenDidAppear;
/* The screen is going: let go of anything secret. */
- (void) screenWillGo;
@end

@interface VTWindow : NSWindow
@property (nonatomic, weak, nullable) VKVault *vault;
@property (nonatomic, strong, nullable) id<VTScreen> screenOwner;
/* Load Screens/NAME.trellis for the owner and put it in the window. */
- (nullable TRMarkupDocument *) showScreen: (NSString *)name owner: (id<VTScreen>)owner;
@end

/* Tell the system that a dialog belongs to a window, so that it stays in front
 * of it. */
void VTBelongs(NSWindow *dialog, NSWindow *window);

/* What the taskbar or panel leaves free. */
NSRect VTFreePart(NSScreen *screen);

/* A pop-up that changes with the arrows, as its menu can't take the keyboard. */
@interface VTChooser : NSObject
/* Make one that Trellis loaded into this. */
+ (void) adopt: (NSPopUpButton *)button;
+ (BOOL) isOne: (id _Nullable)view;
@end

/* The view with this ID inside a copy of a template. */
id _Nullable VTFind(NSView *root, NSString *name);
/* Put the button, field or action bar inside a template copy to work. */
void VTAim(NSView *root, id target, NSInteger tag);
/* Trade a field for its other half: one shows dots, one shows what's typed. */
void VTTrade(NSTextField *_Nullable __strong *_Nonnull shown, NSTextField *_Nullable __strong *_Nonnull hidden);
/* In fours, to compare by eye. */
NSString *VTGrouped(NSString *s);
/* Ask for a file, in the system's own window where it has one. nil if the user
 * changed their mind. */
NSString *_Nullable VTChooseFile(NSString *title, NSArray<NSString *> *types);
NSString *_Nullable VTChooseNewFile(NSString *title, NSString *name);
/* The same, in GNUstep's window. */
NSString *_Nullable VTStockFile(NSString *title, NSArray<NSString *> *_Nullable types, NSString *_Nullable name);
/* What the app is when it's started only to ask for a file. Its exit status. */
int VTFileWindow(NSArray<NSString *> *arguments);
/* What a kind of file is called. */
NSString *VTKindOfFile(NSString *type);
/* One of the system's own programs, ready to run, or nil if it isn't here. */
NSTask *_Nullable VTTask(NSString *name, NSArray<NSString *> *arguments);
/* Run it, with this to read. Says whether it went well. */
void VTRun(NSTask *task, NSString *_Nullable input, void (^done)(BOOL ok));
/* In the browser this person has chosen. */
void VTOpenPage(NSURL *_Nullable page, void (^failed)(void));
/* Whether this computer can print at all. */
BOOL VTCanPrint(void);
void VTPrintCode(NSString *code, void (^done)(BOOL ok));
void VTPrintText(NSString *text, void (^done)(BOOL ok));

NS_ASSUME_NONNULL_END
