/* Cromatica inside the content: its colours, its letters, the tile before an
 * entry and the plane behind its title. The rest is the Mac's own. */
#import <AppKit/AppKit.h>
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

/* The colour of a kind of entry. */
NSColor *VMKindColor(VKKind kind);
NSColor *VMPetrol(void);
NSColor *VMSaffron(void);
/* Cromatica Sans in this size, or the system's if the app lacks it. */
NSFont *VMFont(CGFloat size, NSFontWeight weight);

/* A small tile in the kind's colour with its sign. */
@interface VMTile : NSView
@property (nonatomic) VKKind kind;
@end

/* The entry's name on its kind's colour, with the kit's one curve. */
@interface VMPlane : NSView
@property (nonatomic) VKKind kind;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) void (^clicked)(void);
@end

/* A row of a list: the tile, a title, and a line under it if there's one. */
@interface VMRowView : NSTableCellView
- (void) showTitle: (NSString *)title under: (NSString *)under kind: (VKKind)kind;
@end

/* Text that isn't edited. */
NSTextField *VMLabel(NSString *text, NSFont *font, NSColor *color);
/* The same, on as many lines as it needs. */
NSTextField *VMWords(NSString *text);
/* A round button with one of the system's symbols. */
NSButton *VMSymbolButton(NSString *symbol, NSString *says, id target, SEL action, NSInteger tag);
/* Fill a button with one of our colours, with its title in another. */
void VMFill(NSButton *button, NSColor *fill, NSColor *ink);
NSButton *VMButton(NSString *title, id _Nullable target, SEL _Nullable action);

/* AppKit's newer text system keeps some of what was typed for good: a line of
 * text and a block hold each other. A view that was asked for its layout manager
 * uses the older one, which lets go. */
void VMOlderText(NSTextView *t);

/* A window whose fields are typed in that way. */
@interface VMWindow : NSWindow
@end

NS_ASSUME_NONNULL_END
