/* GNUstep's own file window, for where the system has none to offer. */
#import "VTWindow.h"

NSString *
VTKindOfFile(NSString *type)
{
  NSDictionary *names = @{@"kdbx": @"KeePass file", @"csv": @"CSV file", @"vaultcopy": @"Saved copy"};

  return names[type] ?: type;
}

NSString *
VTStockFile(NSString *title, NSArray<NSString *> *types, NSString *name)
{
  NSOpenPanel *o = name == nil ? [NSOpenPanel openPanel] : nil;
  NSSavePanel *p = o ?: [NSSavePanel savePanel];

  [o setAllowsMultipleSelection: NO];
  [o setCanChooseDirectories: NO];
  [p setAllowedFileTypes: types ?: @[[name pathExtension]]];
  [p setTitle: title];
  if (NSWidth([p frame]) < 640)
    [p setContentSize: NSMakeSize(640, 460)];
  /* GNUstep leaves the keyboard with our window, so that a file could only be
     chosen with the mouse. The panel can take it once it's running. */
  [p performSelector: @selector(makeKeyWindow) withObject: nil afterDelay: 0
             inModes: @[NSModalPanelRunLoopMode]];
  if ((o != nil ? [o runModal] : [p runModalForDirectory: nil file: name]) != NSOKButton)
    return nil;
  return o != nil ? [[o filenames] lastObject] : [p filename];
}
