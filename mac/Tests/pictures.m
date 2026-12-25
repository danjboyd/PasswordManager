/* Drives the real app with an invented vault, checks what should happen, and
 * leaves pictures of its screens.
 *   pictures-test VAULT-COMMAND FONTS-FOLDER PICTURES-FOLDER */
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "VMApp.h"
#import "VMChoose.h"

static NSString *folder;
static int failures;

static void
check(BOOL ok, NSString *what)
{
  printf("%s  %s\n", ok ? "ok  " : "FAIL", [what UTF8String]);
  if (!ok)
    failures++;
}

/* Let the app's own loop run. */
static void
rest(NSTimeInterval s)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: s];

  while ([end timeIntervalSinceNow] > 0)
    {
      NSEvent *e = [NSApp nextEventMatchingMask: NSEventMaskAny untilDate: end
                                         inMode: NSDefaultRunLoopMode dequeue: YES];

      if (e != nil)
        [NSApp sendEvent: e];
      [NSApp updateWindows];
    }
}

static BOOL
until(BOOL (^ready)(void))
{
  for (int i = 0; i < 300 && !ready(); i++)
    rest(0.1);
  return ready();
}

static void
picture(NSWindow *w, NSString *name)
{
  NSString *file = [folder stringByAppendingPathComponent: [name stringByAppendingString: @".png"]];
  NSTask *t = [NSTask new];
  NSView *v;
  NSBitmapImageRep *r;

  rest(0.6);
  [t setExecutableURL: [NSURL fileURLWithPath: @"/usr/sbin/screencapture"]];
  [t setArguments: @[@"-x", @"-o", [NSString stringWithFormat: @"-l%ld", (long)[w windowNumber]], file]];
  if ([t launchAndReturnError: NULL])
    [t waitUntilExit];
  if ([[NSFileManager defaultManager] fileExistsAtPath: file])
    return;
  /* Not allowed to look at the screen: let the window draw itself. */
  printf("      (%s is drawn by the window itself)\n", [name UTF8String]);
  v = [[w contentView] superview];
  r = [v bitmapImageRepForCachingDisplayInRect: [v bounds]];
  [v cacheDisplayInRect: [v bounds] toBitmapImageRep: r];
  [[r representationUsingType: NSBitmapImageFileTypePNG properties: @{}] writeToFile: file atomically: YES];
}

/* Every view of a class under this one. */
static NSArray *
all(NSView *v, Class c)
{
  NSMutableArray *a = [NSMutableArray array];

  if ([v isKindOfClass: c])
    [a addObject: v];
  for (NSView *s in [v subviews])
    [a addObjectsFromArray: all(s, c)];
  return a;
}

static NSButton *
button(NSWindow *w, NSString *title)
{
  for (NSButton *b in all([w contentView], [NSButton class]))
    if (([[b title] isEqual: title] || [[b accessibilityLabel] isEqual: title]) && ![b isHiddenOrHasHiddenAncestor])
      return b;
  return nil;
}

static BOOL
press(NSWindow *w, NSString *title)
{
  NSButton *b = button(w, title);

  check(b != nil && [b isEnabled], [NSString stringWithFormat: @"the button “%@” is there", title]);
  [b performClick: nil];
  rest(0.3);
  return b != nil;
}

static BOOL
says(NSWindow *w, NSString *text)
{
  for (NSTextField *f in all([w contentView], [NSTextField class]))
    if (![f isHiddenOrHasHiddenAncestor] && [[f stringValue] containsString: text])
      return YES;
  return NO;
}

static void
key(NSWindow *w, NSString *c, unsigned short code, NSEventModifierFlags flags)
{
  for (NSNumber *t in @[@(NSEventTypeKeyDown), @(NSEventTypeKeyUp)])
    [NSApp postEvent: [NSEvent keyEventWithType: [t unsignedIntegerValue] location: NSZeroPoint
      modifierFlags: flags timestamp: [[NSProcessInfo processInfo] systemUptime] windowNumber: [w windowNumber]
      context: nil characters: c charactersIgnoringModifiers: c isARepeat: NO keyCode: code] atStart: NO];
  rest(0.4);
}

static NSString *
put(VKVault *v, VKKind kind, NSDictionary *fields)
{
  VKDraft *d = [v startDraft];
  NSError *e = nil;
  NSString *k;

  [v setDraftKind: kind];
  d = [v draft];
  for (NSNumber *f in fields)
    [d setText: fields[f] forField: [f integerValue]];
  k = [v saveDraft: &e];
  check(k != nil, [@"an entry is saved: " stringByAppendingString: fields[@(VKFieldTitle)]]);
  return k;
}

/* What the filling extension does, in this program: a second VKVault reads the
 * file while the app has it open. Only Touch ID's part is left out. */
static void
fillFrom(VKVault *app)
{
  NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey: @"VAULT_FILE"];
  VKVault *v = [[VKVault alloc] initWithPath: path vaultTool: @""];
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 440, 420)
    styleMask: NSWindowStyleMaskTitled backing: NSBackingStoreBuffered defer: NO];
  __block NSMutableData *key = nil;
  __block VKEntry *given = nil;
  __block BOOL answered = NO, opened = NO;
  VMChoose *c = [[VMChoose alloc] initWithVault: v pages: @[@"https://mail.example/login"]
    field: VKFieldPassword done: ^(VKEntry *e) { given = e; }];

  [app holdKeyWithPassphrase: @"wrong" done: ^(NSMutableData *k, NSError *e) {
    (void)e;
    key = k;
    answered = YES;
  }];
  check(until(^{ return answered; }) && key == nil && ![app isHeld], @"Touch ID isn't set up without the passphrase");
  [app holdKeyWithPassphrase: @"invented passphrase" done: ^(NSMutableData *k, NSError *e) { (void)e; key = k; }];
  check(until(^{ return (BOOL)(key != nil); }) && [app isHeld], @"the passphrase sets it up");
  [w setReleasedWhenClosed: NO];
  [w setContentViewController: c];
  [w center];
  [w makeKeyAndOrderFront: nil];
  [v openToFillWithHeldKey: key done: ^(NSError *e) {
    if (e != nil)
      printf("      %s\n", [[e localizedDescription] UTF8String]);
    opened = e == nil;
    [c show];
  }];
  check(until(^{ return opened; }), @"the extension reads the vault while the app has it open");
  check(until(^{ return says(w, @"For this site"); }) && [c.list selectedRow] == 1 && [c.list numberOfRows] == 2,
    @"the page's login is offered first");
  check(NSMaxX([c.searchField convertRect: [c.searchField bounds] toView: nil]) <= 440 - 15, @"the window has room on both sides");
  picture(w, @"15-fill");
  [c fill: nil];
  check([[given textForField: VKFieldPassword] isEqual: @"tundra-Kettle-90-oak"], @"and fills in its password");
  [c.searchField setStringValue: @"bank"];
  [c show];
  check([c.list numberOfRows] == 1, @"a search finds the others");
  [v lock];
  [w orderOut: nil];
  check([app letGoOfKey: NULL] && ![app isHeld], @"it can be turned off");
}

static void
run(VMApp *app)
{
  VMMain *m = app.main;
  VKVault *v = app.vault;
  NSWindow *w = [m window];
  NSArray *f;
  NSString *mail, *before;
  NSString *const secret = @"invented passphrase";

  until(^{ return [w isVisible]; });
  /* A test isn't a program that someone just opened, so it must insist. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [NSApp activateIgnoringOtherApps: YES];
#pragma clang diagnostic pop
  [w makeKeyAndOrderFront: nil];
  check([[w contentViewController] isKindOfClass: [VMFirst class]], @"a new vault starts with the first screen");
  picture(w, @"1-welcome");
  press(w, @"Start");
  f = all([w contentView], [NSSecureTextField class]);
  check([f count] == 2, @"it asks for the passphrase twice");
  [f[0] setStringValue: secret];
  [f[1] setStringValue: @"something else"];
  press(w, @"Make the vault");
  check(says(w, @"don’t match"), @"two different ones are refused");
  [f[1] setStringValue: secret];
  picture(w, @"2-passphrase");
  press(w, @"Make the vault");
  check(until(^{ return (BOOL)(button(w, @"Go to my passwords") != nil); }), @"it offers the recovery code");
  picture(w, @"3-ways-back");
  press(w, @"Go to my passwords");
  check([v isUnlocked] && [[w contentViewController] isKindOfClass: [VMFirst class]] == NO, @"the vault is open");

  put(v, VKKindLogin, @{ @(VKFieldTitle): @"Bank", @(VKFieldUsername): @"anna.berg",
    @(VKFieldPassword): @"harbor-violin-42-Moss", @(VKFieldSite): @"https://bank.example", @(VKFieldCategory): @"Money" });
  mail = put(v, VKKindLogin, @{ @(VKFieldTitle): @"Mail", @(VKFieldUsername): @"anna@mail.example",
    @(VKFieldPassword): @"tundra-Kettle-90-oak", @(VKFieldSite): @"mail.example",
    @(VKFieldOneTimeCode): @"JBSWY3DPEHPK3PXP", @(VKFieldNotes): @"The recovery address is the old one." });
  put(v, VKKindWiFi, @{ @(VKFieldTitle): @"Home Wi-Fi", @(VKFieldNetwork): @"Lindenweg 4",
    @(VKFieldPassword): @"seven-geese-flying", @(VKFieldCategory): @"Home" });
  put(v, VKKindCard, @{ @(VKFieldTitle): @"Travel card", @(VKFieldCardName): @"Anna Berg",
    @(VKFieldCardNumber): @"4000 0000 0000 0002", @(VKFieldCardExpiry): @"09/29", @(VKFieldCardCode): @"123",
    @(VKFieldCategory): @"Money" });
  put(v, VKKindNote, @{ @(VKFieldTitle): @"Alarm", @(VKFieldText): @"Press 4, then the year.\nThe box is in the hall.",
    @(VKFieldCategory): @"Home" });
  rest(0.3);
  [m selectKey: mail];
  check([m.list numberOfRows] == 8, @"five entries and three headings are listed");
  {
    NSRect all = [[w contentView] bounds], list = [[m.list enclosingScrollView] frame];
    NSRect card = [[m.card view] frame];

    printf("      window %s, list %s, card %s\n", [NSStringFromRect(all) UTF8String],
           [NSStringFromRect(list) UTF8String], [NSStringFromRect(card) UTF8String]);
    check(NSHeight(list) > NSHeight(all) - 120 && NSWidth(list) >= 230, @"the list fills its side");
    check(NSHeight(card) > NSHeight(all) - 60 && NSWidth(card) >= 420, @"the card has the rest");
  }
  picture(w, @"4-login");

  press(w, @"Show");
  check(says(w, @"tundra-Kettle-90-oak"), @"Show shows the password");
  press(w, @"Hide");
  check(!says(w, @"tundra-Kettle-90-oak"), @"Hide hides it");
  press(w, @"Copy password");
  check([[[NSPasteboard generalPasteboard] stringForType: NSPasteboardTypeString] isEqual: @"tundra-Kettle-90-oak"],
        @"Copy password copies it");
  check([[[NSPasteboard generalPasteboard] types] containsObject: @"org.nspasteboard.ConcealedType"],
        @"it's marked for clipboard histories to leave out");

  [m.card editField: VKFieldUsername];
  rest(0.3);
  {
    NSText *e = [w fieldEditor: NO forObject: nil];

    check(e != nil && [[e string] isEqual: @"anna@mail.example"], @"a value turns into a field with the keyboard in it");
    [e setString: @"anna.berg@mail.example"];
    key(w, @"\r", 36, 0);
  }
  check([[[v entryForKey: mail] textForField: VKFieldUsername] isEqual: @"anna.berg@mail.example"], @"Return keeps the change");
  key(w, @"z", 6, NSEventModifierFlagCommand);
  check([[[v entryForKey: mail] textForField: VKFieldUsername] isEqual: @"anna@mail.example"], @"Command-Z takes it back");
  [m.card editField: VKFieldUsername];
  [[w fieldEditor: NO forObject: nil] setString: @"nobody"];
  key(w, @"\e", 53, 0);
  check([[[v entryForKey: mail] textForField: VKFieldUsername] isEqual: @"anna@mail.example"], @"Escape leaves it as it was");
  [m.card editField: VKFieldPassword];
  picture(w, @"5-replace");
  key(w, @"\e", 53, 0);

  for (id r in [v rows])
    if ([[r title] isEqual: @"Travel card"])
      [m selectKey: [r key]];
  picture(w, @"6-card");
  for (id r in [v rows])
    if ([[r title] isEqual: @"Home Wi-Fi"])
      [m selectKey: [r key]];
  picture(w, @"7-wifi");

  key(w, @"n", 45, NSEventModifierFlagCommand);
  check([v draft] != nil, @"Command-N starts a new password");
  [[v draft] setText: @"Library" forField: VKFieldTitle];
  rest(0.2);
  picture(w, @"8-new");
  check([[m.card key] isEqual: VMDraftKey], @"its card is shown");
  [v lock];
  rest(0.3);
  check([[w contentViewController] isKindOfClass: [VMFirst class]], @"locking shows the lock screen");
  check(!says(w, @"Library") && [[v rows] count] == 0, @"nothing of the vault is left on it");
  picture(w, @"9-locked");
  f = all([w contentView], [NSSecureTextField class]);
  [f[0] setStringValue: @"wrong"];
  press(w, @"Unlock");
  check(until(^{ return (BOOL)![v isBusy]; }) && ![v isUnlocked], @"a wrong passphrase doesn't open it");
  [f[0] setStringValue: secret];
  press(w, @"Unlock");
  check(until(^{ return [v isUnlocked]; }), @"the right one does");
  rest(0.3);
  check([[[v draft] textForField: VKFieldTitle] isEqual: @"Library"], @"the unfinished one is still there");
  [m addEntry: nil];
  press(w, @"Discard");
  check([v draft] == nil, @"Discard drops it");

  key(w, @"f", 3, NSEventModifierFlagCommand);
  [[w fieldEditor: NO forObject: nil] insertText: @"ban"];
  rest(0.4);
  check([[v rows] count] == 1, @"Command-F and typing search");
  picture(w, @"10-search");
  [m.searchField setStringValue: @""];
  [v setSearch: @""];
  [m addEntry: nil];
  [v discardDraft];
  rest(0.2);
  [m selectKey: mail];
  before = [m.card key];
  [m deleteEntry: nil];
  check([v rowForKey: before] == nil || ![[m.card key] isEqual: before], @"Delete takes it off the list");
  [m undo: nil];
  check([[m.card key] isEqual: mail], @"Undo brings it back and shows it");

  [app showSettings: nil];
  picture([app.settings window], @"11-settings-locking");
  [app.settings showTab: 1];
  picture([app.settings window], @"12-settings-recovery");
  [app.settings showTab: 2];
  picture([app.settings window], @"13-settings-servers");
  [[app.settings window] orderOut: nil];

  fillFrom(v);

  [NSApp setAppearance: [NSAppearance appearanceNamed: NSAppearanceNameDarkAqua]];
  [m selectKey: mail];
  picture(w, @"14-dark");
  printf("%d failure(s)\n", failures);
  exit(failures > 0);
}

int
main(int argc, const char **argv)
{
  @autoreleasepool
    {
      static VMApp *app;
      NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];

      if (argc != 4)
        return 2;
      setvbuf(stdout, NULL, _IOLBF, 0);
      folder = @(argv[3]);
      setenv("VAULT_FILE", [[home stringByAppendingPathComponent: @"Vault.db"] UTF8String], 1);
      setenv("VAULT_TOOL", argv[1], 1);
      for (NSString *n in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: @(argv[2]) error: NULL])
        if ([[n pathExtension] isEqual: @"ttf"])
          CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:
            [@(argv[2]) stringByAppendingPathComponent: n]], kCTFontManagerScopeProcess, NULL);
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy: NSApplicationActivationPolicyRegular];
      app = [VMApp new];
      [NSApp setDelegate: app];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ 
        [app performSelector: @selector(self)];
        [NSTimer scheduledTimerWithTimeInterval: 0.1 repeats: NO block: ^(NSTimer *t) { (void)t; run(app); }];
      });
      [NSApp run];
    }
  return 1;
}
