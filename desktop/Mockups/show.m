/* Show one Trellis file in a window like the app's: MOCKUP=FILE Mockup. Nothing in it
 * does anything. */
#import <AppKit/AppKit.h>
#import "TRLoader.h"
#import "TRDialog.h"

@interface Shown : NSObject <NSApplicationDelegate>
{
  NSWindow *_window;
  TRMarkupDocument *_doc;
  IBOutlet TRDialog *dialog;
  IBOutlet NSTextField *searchField;
}
@end

@implementation Shown

- (IBAction) noop: (id)sender
{
}

- (void) applicationWillFinishLaunching: (NSNotification *)n
{
  /* Cromatica puts the program's name and this menu in the title. */
  NSMenu *menu = [[NSMenu alloc] initWithTitle: @"Vault"];

  for (NSString *s in @[ @"Show", @"Passwords", @"Edit", @"Settings" ])
    {
      NSMenuItem *i = (NSMenuItem *)[menu addItemWithTitle: s action: NULL keyEquivalent: @""];

      [menu setSubmenu: [[NSMenu alloc] initWithTitle: s] forItem: i];
    }
  [NSApp setMainMenu: menu];
}

- (void) applicationDidFinishLaunching: (NSNotification *)n
{
  NSError *e = nil;
  NSString *file = [[[NSProcessInfo processInfo] environment] objectForKey: @"MOCKUP"];
  TRBoxView *box = nil;

  _window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 900, 640)
                                        styleMask: NSTitledWindowMask | NSClosableWindowMask
             | NSMiniaturizableWindowMask | NSResizableWindowMask
                                          backing: NSBackingStoreBuffered defer: NO];
  /* Trellis learns the theme's colours when it first loads a page, which is
     after that page was read: without this the first one has none of them. */
  [TRLoader loadDocument: [TRMarkupDocument documentWithString: @"<box/>" name: @"first" error: NULL]
                   owner: nil error: NULL];
  _doc = [TRMarkupDocument documentWithContentsOfFile: file error: &e];
  if (_doc != nil)
    box = [TRLoader loadDocument: _doc owner: self error: &e];
  if (box == nil)
    {
      NSLog(@"%@: %@", file, [e localizedDescription]);
      exit(1);
    }
  [_window setContentView: box];
  [_window setFrameTopLeftPoint: NSMakePoint(0, NSMaxY([[NSScreen mainScreen] frame]))];
  [_window makeKeyAndOrderFront: nil];
  [_window makeFirstResponder: nil];
  if (dialog != nil)
    [dialog beginForWindow: _window completion: ^(NSButton *b) { }];
}

@end

int
main(int argc, const char **argv)
{
  @autoreleasepool
    {
      static Shown *shown;

      [NSApplication sharedApplication];
      shown = [Shown new];
      [NSApp setDelegate: shown];
      return NSApplicationMain(argc, argv);
    }
}
