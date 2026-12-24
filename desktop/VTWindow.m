#import "VTWindow.h"
#import <objc/runtime.h>
#ifdef _WIN32
#include <windows.h>
#include <shellapi.h>
#endif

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

@implementation VTChooser

+ (void) adopt: (NSPopUpButton *)b
{
  /* It has no variables of its own, so this is safe. */
  if (b != nil && [b class] != self)
    object_setClass(b, self);
}

- (void) keyDown: (NSEvent *)e
{
  NSString *s = [e charactersIgnoringModifiers];
  unichar c = [s length] > 0 ? [s characterAtIndex: 0] : 0;
  NSInteger to = [self indexOfSelectedItem];

  if (c == '\t' || c == '\r' || c == 27)
    {
      [super keyDown: e];
      return;
    }
  to += c == NSUpArrowFunctionKey ? -1 : c == NSDownArrowFunctionKey ? 1 : 0;
  if (to < 0 || to >= [self numberOfItems] || to == [self indexOfSelectedItem])
    return;
  [self selectItemAtIndex: to];
  if ([self action] != NULL)
    [self sendAction: [self action] to: [self target]];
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

/* GNUstep leaves the keyboard with our window, so that a file could only be
 * chosen with the mouse. The panel can take it once it's running. */
static void
giveKeyboard(NSSavePanel *p)
{
  [p performSelector: @selector(makeKeyWindow) withObject: nil afterDelay: 0
             inModes: @[NSModalPanelRunLoopMode]];
}

NSString *
VTChooseFile(NSArray<NSString *> *types)
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  [p setAllowsMultipleSelection: NO];
  [p setCanChooseDirectories: NO];
  [p setAllowedFileTypes: types];
  giveKeyboard(p);
  if ([p runModal] != NSOKButton)
    return nil;
  return [[p filenames] lastObject];
}

NSString *
VTChooseNewFile(NSString *name, NSString *type)
{
  NSSavePanel *p = [NSSavePanel savePanel];

  [p setAllowedFileTypes: @[type]];
  giveKeyboard(p);
  return [p runModalForDirectory: nil file: name] == NSOKButton ? [p filename] : nil;
}

NSTask *
VTTask(NSString *name, NSArray<NSString *> *arguments)
{
  NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
  NSString *inside = env[@"APPDIR"];
  NSMutableArray *libraries = [NSMutableArray array];

  /* The libraries an AppImage brings are for us, not for other programs. */
  for (NSString *l in [env[@"LD_LIBRARY_PATH"] componentsSeparatedByString: @":"])
    if ([l length] > 0 && ([inside length] == 0 || ![l hasPrefix: inside]))
      [libraries addObject: l];
  env[@"LD_LIBRARY_PATH"] = [libraries componentsJoinedByString: @":"];
  if ([libraries count] == 0)
    [env removeObjectForKey: @"LD_LIBRARY_PATH"];
  for (NSString *dir in [env[@"PATH"] componentsSeparatedByString: @":"])
    {
      NSString *tool = [dir stringByAppendingPathComponent: name];
      NSTask *t;

      if (![dir isAbsolutePath] || ![[NSFileManager defaultManager] isExecutableFileAtPath: tool])
        continue;
      t = [[NSTask alloc] init];
      [t setLaunchPath: tool];
      [t setArguments: arguments];
      [t setEnvironment: env];
      [t setStandardOutput: [NSFileHandle fileHandleWithNullDevice]];
      [t setStandardError: [NSFileHandle fileHandleWithNullDevice]];
      return t;
    }
  return nil;
}

void
VTRun(NSTask *task, NSString *input, void (^done)(BOOL))
{
  NSPipe *pipe = input != nil ? [NSPipe pipe] : nil;
  __block id seen = nil;
  void (^end)(BOOL) = ^(BOOL ok) {
    if (seen == nil)
      return;
    [[NSNotificationCenter defaultCenter] removeObserver: seen];
    seen = nil;
    done(ok);
  };

  [task setStandardInput: pipe ?: (id)[NSFileHandle fileHandleWithNullDevice]];
  seen = [[NSNotificationCenter defaultCenter]
    addObserverForName: NSTaskDidTerminateNotification object: task queue: nil
            usingBlock: ^(NSNotification *n) { end([(NSTask *)[n object] terminationStatus] == 0); }];
  @try
    {
      [task launch];
      if (pipe != nil)
        {
          [[pipe fileHandleForWriting] writeData: [input dataUsingEncoding: NSUTF8StringEncoding]];
          [[pipe fileHandleForWriting] closeFile];
        }
    }
  @catch (NSException *e)
    {
      end(NO);
    }
}

/* GNUstep only knows how to ask its own kind of programs, and shows an alert
 * when there are none. */
void
VTOpenPage(NSURL *page, void (^failed)(void))
{
#ifdef _WIN32
  if (page == nil || (INT_PTR)ShellExecuteW(NULL, L"open", (LPCWSTR)[[page absoluteString]
        cStringUsingEncoding: NSUnicodeStringEncoding], NULL, NULL, SW_SHOWNORMAL) <= 32)
    failed();
#else
  NSTask *t = page != nil ? VTTask(@"xdg-open", @[[page absoluteString]]) : nil;

  if (t == nil)
    failed();
  else
    VTRun(t, nil, ^(BOOL ok) { if (!ok) failed(); });
#endif
}

BOOL
VTCanPrint(void)
{
  return VTTask(@"lp", @[]) != nil;
}

/* Straight to the printing system, so that no file of ours ever holds it. */
void
VTPrintCode(NSString *code, void (^done)(BOOL))
{
  NSTask *t = VTTask(@"lp", @[@"-t", @"Vault"]);
  NSDateFormatter *f = [[NSDateFormatter alloc] init];

  if (t == nil)
    {
      done(NO);
      return;
    }
  [f setDateFormat: @"yyyy-MM-dd"];
  VTRun(t, [NSString stringWithFormat: @"\n\n\n    Vault recovery code\n\n    %@\n\n"
    @"    It opens your passwords without the passphrase.\n"
    @"    Keep this paper somewhere safe, and show it to nobody.\n\n"
    @"    Made on %@.\n", code, [f stringFromDate: [NSDate date]]], done);
}
