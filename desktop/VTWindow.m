#import "VTWindow.h"

@implementation VTWindow

- (void) sendEvent: (NSEvent *)e
{
  NSEventType t = [e type];

  if (t == NSKeyDown || t == NSLeftMouseDown || t == NSRightMouseDown
      || t == NSOtherMouseDown || t == NSScrollWheel)
    [_vault userIsHere];
  if (t == NSKeyDown && [_screenOwner screenKeyDown: e])
    return;
  [super sendEvent: e];
}

- (TRMarkupDocument *) showScreen: (NSString *)name owner: (id<VTScreen>)owner
{
  NSString *path = [[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: @"Screens"]
    stringByAppendingPathComponent: [name stringByAppendingPathExtension: @"trellis"]];
  NSError *error = nil;
  TRMarkupDocument *doc;
  TRBoxView *box = nil;
  static BOOL ready;

  /* Trellis learns the theme's colours when it first loads a page, which is
     after that page was read: without this the first one has none of them. */
  if (!ready)
    [TRLoader loadDocument: [TRMarkupDocument documentWithString: @"<box/>" name: @"first" error: NULL]
                     owner: nil error: NULL];
  ready = YES;
  doc = [TRMarkupDocument documentWithContentsOfFile: path error: &error];
  if (doc != nil)
    box = [TRLoader loadDocument: doc owner: owner error: &error];
  if (box == nil)
    {
      /* Only a broken installation gets here. */
      NSLog(@"The screen %@ didn’t load: %@", name, [error localizedDescription]);
      return nil;
    }
  if (_screenOwner != owner)
    [_screenOwner screenWillGo];
  [self makeFirstResponder: nil];
  _screenOwner = owner;
  [self setDelegate: (id<NSWindowDelegate>)owner];
  [self setContentView: box];
  [owner screenDidAppear];
  return doc;
}

@end

id
VTFind(NSView *root, NSString *name)
{
  return [TRLoader viewWithIdentifier: name inView: root];
}

void
VTAim(NSView *root, id target, NSInteger tag)
{
  for (NSView *v in [root subviews])
    {
      if ([v isKindOfClass: [NSButton class]] || [v isKindOfClass: [NSTextField class]])
        {
          [(NSControl *)v setTag: tag];
          if ([(NSControl *)v action] != NULL)
            [(NSControl *)v setTarget: target];
        }
      VTAim(v, target, tag);
    }
}

NSString *
VTGrouped(NSString *s)
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSUInteger i = 0; i < [s length]; i += 4)
    [a addObject: [s substringWithRange: NSMakeRange(i, MIN(4, [s length] - i))]];
  return [a componentsJoinedByString: @" "];
}

NSString *
VTChooseFile(NSArray<NSString *> *types)
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  [p setAllowsMultipleSelection: NO];
  [p setCanChooseDirectories: NO];
  [p setAllowedFileTypes: types];
  if ([p runModal] != NSOKButton)
    return nil;
  return [[p filenames] lastObject];
}

NSString *
VTChooseNewFile(NSString *name, NSString *type)
{
  NSSavePanel *p = [NSSavePanel savePanel];

  [p setAllowedFileTypes: @[type]];
  return [p runModalForDirectory: nil file: name] == NSOKButton ? [p filename] : nil;
}
