#import "VTWindow.h"
#import "TRDialog.h"
#import <objc/runtime.h>
#ifdef _WIN32
#include <windows.h>
#include <shellapi.h>
#endif

/* What the taskbar or panel leaves free. */
NSRect
VTFreePart(NSScreen *screen)
{
#ifdef _WIN32
  /* GNUstep's Windows part gives the whole screen. */
  NSRect whole = [screen frame];
  CGFloat high = GetSystemMetrics(SM_CYSCREEN), k = high > 0 ? NSHeight(whole) / high : 0;
  RECT r;

  if (k > 0 && SystemParametersInfoW(SPI_GETWORKAREA, 0, &r, 0))
    return NSMakeRect(r.left * k, (high - r.bottom) * k, (r.right - r.left) * k, (r.bottom - r.top) * k);
#endif
  return [screen visibleFrame];
}

@implementation VTWindow
{
  NSRect _before, _zoomed;
  NSWindow __weak *_dialog;
}

- (id) initWithContentRect: (NSRect)r styleMask: (NSUInteger)style backing: (NSBackingStoreType)b defer: (BOOL)wait
{
  if ((self = [super initWithContentRect: r styleMask: style backing: b defer: wait]) != nil)
    {
      NSNotificationCenter *c = [NSNotificationCenter defaultCenter];

      [c addObserver: self selector: @selector(dialogWillShow:) name: TRDialogWillShowNotification object: self];
    }
  return self;
}

- (void) dialogWillShow: (NSNotification *)n
{
  _dialog = [[n userInfo] objectForKey: TRDialogPanelKey];
  if (_dialog != nil)
    {
      VTBelongs(_dialog, self);
      /* Once it's there: the keyboard goes to its last button, if to nothing. */
      [self performSelector: @selector(startDialog:) withObject: _dialog afterDelay: 0
                    inModes: @[NSDefaultRunLoopMode, NSModalPanelRunLoopMode]];
    }
}

- (void) startDialog: (NSWindow *)dialog
{
  TRDialog *d = [TRDialog shownDialogForWindow: self];
  id has = [dialog firstResponder];

  if (d == nil || dialog != _dialog || ![dialog isVisible])
    return;
  if (has == nil || has == dialog || has == [dialog contentView])
    [dialog makeFirstResponder: [d.buttons lastObject]];
}

/* The box around a long text shows that it has the keyboard, as a field does. */
- (void) ring: (id)view on: (BOOL)on
{
  NSView *v = [view isKindOfClass: [NSTextView class]] && ![view isFieldEditor] ? [view superview] : nil;

  while (v != nil && ![v isKindOfClass: [TRBoxView class]])
    v = [v superview];
  if (v == nil || [((TRBoxView *)v).node hasTrellisState: @"typing"] == on)
    return;
  [((TRBoxView *)v).node setTrellisState: @"typing" active: on];
  [(TRBoxView *)v setNeedsTrellisLayout];
  [v setNeedsDisplay: YES];
}

- (BOOL) makeFirstResponder: (NSResponder *)r
{
  id before = [self firstResponder];
  BOOL ok = [super makeFirstResponder: r];

  if ([self firstResponder] != before)
    {
      [self ring: before on: NO];
      [self ring: [self firstResponder] on: YES];
    }
  return ok;
}

/* GNUstep's own fills the whole screen, taskbar too, and doesn't come back. On
 * Linux the desktop does it, and this is only for one that doesn't. */
- (void) zoom: (id)sender
{
  NSRect f = [self frame];

  if (NSWidth(_before) > 0 && fabs(NSWidth(f) - NSWidth(_zoomed)) < 2 && fabs(NSHeight(f) - NSHeight(_zoomed)) < 2)
    {
      [self setFrame: _before display: YES];
      _before = NSZeroRect;
      return;
    }
  _before = f;
  [self setFrame: VTFreePart([self screen] ?: [NSScreen mainScreen]) display: YES];
  _zoomed = [self frame];
}

- (void) sendEvent: (NSEvent *)e
{
  NSEventType t = [e type];
  id before;

  if (t == NSKeyDown || t == NSLeftMouseDown || t == NSRightMouseDown
      || t == NSOtherMouseDown || t == NSScrollWheel)
    [_vault userIsHere];
  /* A dialog comes first, and a click here brings it back if it was covered.
     A recovery code is only shown once. */
  if ((t == NSLeftMouseDown || t == NSRightMouseDown) && [_dialog isVisible]
      && [TRDialog shownDialogForWindow: self] != nil)
    {
      [_dialog makeKeyAndOrderFront: nil];
      return;
    }
  if (t == NSKeyDown && [_screenOwner screenKeyDown: e])
    return;
  before = [self fieldWithKeyboard];
  [super sendEvent: e];
  if (t == NSLeftMouseDown && [self fieldWithKeyboard] != before
      && [_screenOwner respondsToSelector: @selector(screenClicked)])
    [_screenOwner screenClicked];
}

- (id) fieldWithKeyboard
{
  id r = [self firstResponder];

  return [r isKindOfClass: [NSText class]] && [r isFieldEditor] ? (id)[r delegate] : r;
}

- (TRMarkupDocument *) showScreen: (NSString *)name owner: (id<VTScreen>)owner
{
  NSString *path = [[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: @"Screens"]
    stringByAppendingPathComponent: [name stringByAppendingPathExtension: @"trellis"]];
  NSError *error = nil;
  TRMarkupDocument *doc;
  TRBoxView *box = nil;
  NSText *editor;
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
  /* All fields share it, and it keeps what was typed last. Emptying it leaves
     the letters where they were, so others go over them first. */
  editor = [self fieldEditor: NO forObject: nil];
  [editor setString: [@"" stringByPaddingToLength: 1000 withString: @" " startingAtIndex: 0]];
  [editor setString: @""];
  _screenOwner = owner;
  [self setDelegate: (id<NSWindowDelegate>)owner];
  /* Tab starts there when nothing has the keyboard, and the window goes on
     knowing the last screen's: Return would then press a button nobody sees.
     Trellis sets this screen's, if there's none. */
  [self setInitialFirstResponder: nil];
  [self setContentView: box];
  [owner screenDidAppear];
  return doc;
}

@end

@implementation VTChooser

static char chooses;
static void (*stockKey)(id, SEL, NSEvent *);

static void
key(NSPopUpButton *b, SEL cmd, NSEvent *e)
{
  NSString *s = [e charactersIgnoringModifiers];
  unichar c = [s length] > 0 ? [s characterAtIndex: 0] : 0;
  NSInteger to = [b indexOfSelectedItem];

  if (![VTChooser isOne: b] || c == '\t' || c == '\r' || c == 27)
    {
      stockKey(b, cmd, e);
      return;
    }
  to += c == NSUpArrowFunctionKey ? -1 : c == NSDownArrowFunctionKey ? 1 : 0;
  if (to < 0 || to >= [b numberOfItems] || to == [b indexOfSelectedItem])
    return;
  [b selectItemAtIndex: to];
  if ([b action] != NULL)
    [b sendAction: [b action] to: [b target]];
}

/* The runtime keeps what's attached to an object in a class of its own that the
 * object then has. Giving a button another class (object_setClass) loses that
 * one with all that's in it: a whole screen's layout, each time it was made. So
 * all pop-up buttons get this, and those that are marked use it. */
+ (void) initialize
{
  SEL cmd = @selector(keyDown:);
  Method m = class_getInstanceMethod([NSPopUpButton class], cmd);

  if (self != [VTChooser class])
    return;
  stockKey = (void (*)(id, SEL, NSEvent *))(void (*)(void))method_getImplementation(m);
  class_replaceMethod([NSPopUpButton class], cmd, (IMP)(void (*)(void))key, method_getTypeEncoding(m));
}

+ (void) adopt: (NSPopUpButton *)b
{
  if (b != nil)
    objc_setAssociatedObject(b, &chooses, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (BOOL) isOne: (id)v
{
  return v != nil && objc_getAssociatedObject(v, &chooses) != nil;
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

/* Straight to the printing system, so that no file of ours ever holds it. */
void
VTPrintCode(NSString *code, void (^done)(BOOL))
{
  NSDateFormatter *f = [[NSDateFormatter alloc] init];

  [f setDateFormat: @"yyyy-MM-dd"];
  VTPrintText([NSString stringWithFormat: @"\n\n\n    Vault recovery code\n\n    %@\n\n"
    @"    It opens your passwords without the passphrase.\n"
    @"    Keep this paper somewhere safe, and show it to nobody.\n\n"
    @"    Made on %@.\n", code, [f stringFromDate: [NSDate date]]], done);
}

/* Windows prints in VTPrintWindows.m. */
#ifndef _WIN32
BOOL
VTCanPrint(void)
{
  return VTTask(@"lp", @[]) != nil;
}

void
VTPrintText(NSString *text, void (^done)(BOOL))
{
  NSTask *t = VTTask(@"lp", @[@"-t", @"Vault"]);

  if (t == nil)
    done(NO);
  else
    VTRun(t, text, done);
}
#endif

/* Trade a field for its other half: one shows dots, one shows what's typed. */
void
VTTrade(NSTextField *__strong *shown, NSTextField *__strong *hidden)
{
  NSTextField *was = *shown, *now = *hidden;
  TRBoxView *box = (TRBoxView *)[was superview];

  if (was == nil || now == nil)
    return;
  [now setStringValue: [was stringValue]];
  [was setStringValue: @""];
  [now setDelegate: [was delegate]];
  [now tr_setAccessibilityLabel: [was tr_accessibilityLabel]];
  [box setHidden: YES forSubview: was];
  [box setHidden: NO forSubview: now];
  *shown = now;
  *hidden = was;
}
