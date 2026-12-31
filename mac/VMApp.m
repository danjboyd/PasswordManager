#include <dlfcn.h>
#import "VMApp.h"
#import "VMKeeper.h"

@implementation VMApp
{
  NSTimer *_timer;
  id _watch;
}

static NSMenuItem *
add(NSMenu *m, NSString *title, SEL action, NSString *key, id target)
{
  NSMenuItem *i = [m addItemWithTitle: title action: action keyEquivalent: key];

  [i setTarget: target];
  return i;
}

static NSMenu *
group(NSMenu *bar, NSString *title)
{
  NSMenu *m = [[NSMenu alloc] initWithTitle: title];

  [[bar addItemWithTitle: title action: NULL keyEquivalent: @""] setSubmenu: m];
  return m;
}

- (void) makeMenu
{
  NSMenu *bar = [NSMenu new], *m = group(bar, @"Vault");
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift;

  add(m, @"About Vault", @selector(orderFrontStandardAboutPanel:), @"", NSApp);
  add(m, @"Licences", @selector(showLicences:), @"", self);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Settings…", @selector(showSettings:), @",", self);
  add(m, @"Lock Vault", @selector(lock:), @"l", _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Hide Vault", @selector(hide:), @"h", NSApp);
  [add(m, @"Hide Others", @selector(hideOtherApplications:), @"h", NSApp)
    setKeyEquivalentModifierMask: cmd | NSEventModifierFlagOption];
  add(m, @"Show All", @selector(unhideAllApplications:), @"", NSApp);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Quit Vault", @selector(terminate:), @"q", NSApp);

  m = group(bar, @"File");
  add(m, @"New Password", @selector(addEntry:), @"n", _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Bring In a File…", @selector(bringIn:), @"o", _main);
  add(m, @"Export to KeePass…", @selector(exportKeePass:), @"e", _main);
  add(m, @"Export to CSV…", @selector(exportCSV:), @"E", _main);
  add(m, @"Save an Encrypted Copy…", @selector(saveCopy:), @"S", _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Close", @selector(performClose:), @"w", nil);

  m = group(bar, @"Edit");
  add(m, @"Undo", @selector(undo:), @"z", _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Cut", @selector(cutText:), @"x", self);
  add(m, @"Copy", @selector(copyText:), @"c", self);
  add(m, @"Paste", @selector(paste:), @"v", nil);
  add(m, @"Select All", @selector(selectAll:), @"a", nil);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Copy Sign-in Name", @selector(copyUsername:), @"b", _main);
  add(m, @"Copy One-Time Code", @selector(copyCode:), @"t", _main);
  add(m, @"Move to Another Vault…", @selector(moveEntry:), @"", _main);
  [add(m, @"Delete Password", @selector(deleteEntry:), @"\b", _main) setKeyEquivalentModifierMask: cmd];
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Find", @selector(focusSearch:), @"f", _main);

  m = group(bar, @"View");
  [add(m, @"Recently Deleted", @selector(toggleDeleted:), @"d", _main)
    setKeyEquivalentModifierMask: cmd | shift];
  [add(m, @"Password Health", @selector(showHealth:), @"h", _main) setKeyEquivalentModifierMask: cmd | shift];
  add(m, @"One-Time Codes", @selector(showCodes:), @"T", self);
  [m addItem: [NSMenuItem separatorItem]];
  [add(m, @"Enter Full Screen", @selector(toggleFullScreen:), @"f", nil)
    setKeyEquivalentModifierMask: cmd | NSEventModifierFlagControl];

  m = group(bar, @"Window");
  add(m, @"Minimize", @selector(performMiniaturize:), @"m", nil);
  add(m, @"Zoom", @selector(performZoom:), @"", nil);
  [NSApp setWindowsMenu: m];
  [NSApp setMainMenu: bar];
}

- (void) applicationWillFinishLaunching: (NSNotification *)n
{
  NSString *tool = [[[[NSBundle mainBundle] bundlePath]
    stringByAppendingPathComponent: @"Contents/Helpers/vault"] copy];
  NSUserDefaults *d = [NSUserDefaults standardUserDefaults];

  (void)n;
  /* What's typed here isn't for the system's own helpers. */
  [d registerDefaults: @{ @"NSQuitAlwaysKeepsWindows": @NO }];
  [NSWindow setAllowsAutomaticWindowTabbing: NO];
#ifdef VAULT_TESTS
  tool = @(getenv("VAULT_TOOL"));
#endif
  _vault = [[VKVault alloc] initWithPath: [VMKeeper path]
                               vaultTool: tool];
  _main = [[VMMain alloc] initWithVault: _vault];
  __weak VMApp *me = self;
  [_main setSettings: ^VMSettings *{ [me showSettings: nil]; return me.settings; }];
  [self makeMenu];
}

- (void) applicationDidFinishLaunching: (NSNotification *)n
{
  NSNotificationCenter *w = [[NSWorkspace sharedWorkspace] notificationCenter];
  VKVault *vault = _vault;
  __weak VMApp *me = self;

  (void)n;
  [_main showWindow: nil];
  [NSApp activate];
  _timer = [NSTimer timerWithTimeInterval: 1 repeats: YES block: ^(NSTimer *t) {
    (void)t;
    [vault tick];
    [me.codes tick];
  }];
  [[NSRunLoop currentRunLoop] addTimer: _timer forMode: NSRunLoopCommonModes];
  _watch = [NSEvent addLocalMonitorForEventsMatchingMask: NSEventMaskKeyDown | NSEventMaskLeftMouseDown
              | NSEventMaskRightMouseDown | NSEventMaskScrollWheel handler: ^NSEvent *(NSEvent *e) {
    [vault userIsHere];
    return e;
  }];
  [[NSNotificationCenter defaultCenter] addObserverForName: VKVaultDidChangeNotification object: vault
    queue: nil usingBlock: ^(NSNotification *c) { (void)c; [VMKeeper suggestFrom: vault]; }];
  /* It's made anew when it's wanted, so nothing of the vault stays in it. */
  [[NSNotificationCenter defaultCenter] addObserverForName: VKVaultDidLockNotification object: vault
    queue: nil usingBlock: ^(NSNotification *c) {
      (void)c;
      [me forgetSettings];
      [me forgetCodes];
      [me forgetTyped];
    }];
  for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification,
                           NSWorkspaceSessionDidResignActiveNotification])
    [w addObserver: self selector: @selector(away:) name: name object: nil];
  /* Anyone who can send this can only lock the vault. */
  [[NSDistributedNotificationCenter defaultCenter] addObserver: self selector: @selector(away:)
    name: @"com.apple.screenIsLocked" object: nil
    suspensionBehavior: NSNotificationSuspensionBehaviorDeliverImmediately];
}

- (void) forgetTyped
{
  __weak VMApp *me = self;

  /* After the main window has changed too. */
  dispatch_async(dispatch_get_main_queue(), ^{ [me forgetMeasuredText]; });
  /* And once more for what was still being drawn. */
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(),
    ^{ [me forgetMeasuredText]; });
}

- (IBAction) showCodes: (id)sender
{
  if (![_vault isUnlocked])
    return;
  if (_codes == nil)
    _codes = [[VMCodes alloc] initWithVault: _vault];
  [_codes refresh];
  [_codes showWindow: sender];
}

- (void) forgetCodes
{
  [_codes clear];
  _codes = nil;
}

- (void) forgetSettings
{
  NSWindow *w = [_settings window];

  if ([w attachedSheet] != nil)
    [w endSheet: [w attachedSheet] returnCode: NSModalResponseCancel];
  [w orderOut: nil];
  /* Their buttons hold the pages, so these wouldn't go by themselves. */
  [_settings.servers clear];
  [_settings.vaults clear];
  _settings = nil;
}

/* AppKit keeps the texts it measured last, and has no call to forget them. Most
 * are in an NSCache, which empties itself when memory runs low: the system's
 * cache library can be told that it does. That call isn't documented, so do
 * without if it's gone. The rest goes when AppKit gets other texts. */
- (void) forgetMeasuredText
{
  NSTextField *one = [NSTextField labelWithString: @""], *more = [NSTextField wrappingLabelWithString: @""];

  if ([_vault isUnlocked])
    return;
  {
    void (*low)(uint64_t) = (void (*)(uint64_t))dlsym(RTLD_DEFAULT, "cache_simulate_memory_warning_event");

    for (uint64_t level = 1; low != NULL && level <= 4; level *= 2)
      low(level);
  }
  /* The older text system has one typesetter for all, and that keeps the last
   * lines it laid out. */
  @autoreleasepool
    {
      NSTextStorage *text = [[NSTextStorage alloc] initWithString:
        [@"" stringByPaddingToLength: 6400 withString: @"0123456789 0123456789 0123456789 0123456789 0123456789 01234567\n"
                     startingAtIndex: 0]];
      NSLayoutManager *layout = [NSLayoutManager new];
      NSTextContainer *room = [[NSTextContainer alloc] initWithSize: NSMakeSize(300, 1e6)];

      [layout addTextContainer: room];
      [text addLayoutManager: layout];
      [layout ensureLayoutForTextContainer: room];
    }
  for (int i = 0; i < 40; i++)
    @autoreleasepool
      {
        for (int j = 0; j < 50; j++)
          {
            NSString *s = [NSString stringWithFormat: @"%d", i * 50 + j];

            for (NSTextField *f in @[one, more])
              {
                [f setStringValue: s];
                (void)[f intrinsicContentSize];
                (void)[[f cell] cellSizeForBounds: NSMakeRect(0, 0, 100, 100)];
              }
          }
      }
}

- (void) away: (NSNotification *)n
{
  (void)n;
  if ([_vault isUnlocked])
    [_main lock: nil];
}

/* In whatever the person reads texts with. */
- (IBAction) showLicences: (id)sender
{
  NSURL *u = [[NSBundle mainBundle] URLForResource: @"Licences" withExtension: @"txt"];

  (void)sender;
  if (u == nil || ![[NSWorkspace sharedWorkspace] openURL: u])
    NSBeep();
}

- (IBAction) showSettings: (id)sender
{
  (void)sender;
  if (![_vault isUnlocked])
    return;
  if (_settings == nil)
    {
      __weak VMMain *main = _main;

      _settings = [[VMSettings alloc] initWithVault: _vault];
      [_settings.vaults setOpen: ^(NSString *key) {
        [main selectKey: key];
        [main showWindow: nil];
      }];
    }
  [_settings refresh];
  [_settings showWindow: nil];
}

/* Text copied from a field can be a password, so it leaves the clipboard as
 * one does. With nothing selected, Copy means the entry's password. */
- (NSTextView *) typing
{
  NSResponder *r = [[NSApp keyWindow] firstResponder];

  return [r isKindOfClass: [NSTextView class]] && [(NSTextView *)r selectedRange].length > 0
    && ![[(NSTextView *)r delegate] isKindOfClass: [NSSecureTextField class]] ? (NSTextView *)r : nil;
}

- (IBAction) copyText: (id)sender
{
  NSTextView *t = [self typing];
  NSError *error = nil;

  if (t == nil)
    [_main copyMain: sender];
  else if (![_vault copyText: [[t string] substringWithRange: [t selectedRange]] named: @"Text" error: &error])
    [_vault say: [error localizedDescription]];
}

- (IBAction) cutText: (id)sender
{
  NSTextView *t = [self typing];
  NSError *error = nil;

  if (t == nil || ![t isEditable])
    return;
  if ([_vault copyText: [[t string] substringWithRange: [t selectedRange]] named: @"Text" error: &error])
    [t delete: sender];
  else
    [_vault say: [error localizedDescription]];
}

- (BOOL) validateMenuItem: (NSMenuItem *)item
{
  SEL a = [item action];

  if (![_vault isUnlocked])
    return NO;
  return a != @selector(cutText:) || [self typing] != nil;
}

- (BOOL) applicationShouldTerminateAfterLastWindowClosed: (NSApplication *)a
{
  (void)a;
  return YES;
}

- (BOOL) applicationSupportsSecureRestorableState: (NSApplication *)a
{
  (void)a;
  return YES;
}

- (void) applicationWillTerminate: (NSNotification *)n
{
  (void)n;
  [_timer invalidate];
  [[_main card] commit];
  [_vault lock];
}

@end
