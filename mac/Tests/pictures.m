/* Drives the real app with an invented vault, checks what should happen, and
 * leaves pictures of its screens.
 *   pictures-test VAULT-COMMAND FONTS-FOLDER PICTURES-FOLDER */
#import <CoreImage/CoreImage.h>
#import "VTSquares.h"
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#include <unistd.h>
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

/* Says what VoiceOver would have no words for: buttons, fields, menus and
 * pictures without a name. */
static void
names(NSView *v, NSString *screen)
{
  if ([v isHidden])
    return;
  if ([v isKindOfClass: [NSButton class]] || [v isKindOfClass: [NSImageView class]] || [v isKindOfClass: [NSTableView class]]
      || ([v isKindOfClass: [NSTextField class]] && [(NSTextField *)v isEditable])
      || ([v isKindOfClass: [NSTextView class]] && [(NSTextView *)v isEditable] && ![(NSTextView *)v isFieldEditor]))
    {
      id e = [v isKindOfClass: [NSControl class]] ? (id)[(NSControl *)v cell] ?: (id)v : (id)v;
      BOOL named = [[v accessibilityLabel] length] > 0 || [[v accessibilityTitle] length] > 0
        || [v accessibilityTitleUIElement] != nil || [[e accessibilityLabel] length] > 0 || [[e accessibilityTitle] length] > 0
        || ([v isKindOfClass: [NSTextField class]] && [[(NSTextField *)v placeholderString] length] > 0);

      if (!named && ([v isAccessibilityElement] || [e isAccessibilityElement]))
        check(NO, [NSString stringWithFormat: @"%@: %@ in %@ has a name for VoiceOver", screen, [v className],
                                              [[v superview] className]]);
    }
  for (NSView *s in [v subviews])
    names(s, screen);
}

static void
picture(NSWindow *w, NSString *name)
{
  NSString *file = [folder stringByAppendingPathComponent: [name stringByAppendingString: @".png"]];
  NSTask *t = [NSTask new];
  NSView *v;
  NSBitmapImageRep *r;

  rest(0.6);
  names([w contentView], name);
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

/* Ask a small server (core/sync/examples/small-server.rs) to do something. */
static NSString *
lab(int port, NSString *what)
{
  NSTask *t = [NSTask new];
  NSPipe *p = [NSPipe pipe];
  NSData *d;

  [t setExecutableURL: [NSURL fileURLWithPath: @"/usr/bin/curl"]];
  [t setArguments: @[@"-sf", [NSString stringWithFormat: @"http://127.0.0.1:%d/lab/%@", port, what]]];
  [t setStandardOutput: p];
  check([t launchAndReturnError: NULL], [@"the small server is asked for " stringByAppendingString: what]);
  d = [[p fileHandleForReading] readDataToEndOfFile];
  [t waitUntilExit];
  check([t terminationStatus] == 0, [@"it did: " stringByAppendingString: what]);
  return [[NSString alloc] initWithData: d encoding: NSUTF8StringEncoding];
}

/* Fill in the question over a window, and press one of its buttons. */
static void
answer(NSWindow *w, NSArray *texts, NSString *go)
{
  __block NSWindow *s = nil;
  NSArray *f;

  if (!until(^{ s = [w attachedSheet]; return (BOOL)(s != nil && button(s, go) != nil); }))
    {
      check(NO, [NSString stringWithFormat: @"something asks for “%@”", go]);
      return;
    }
  f = [all([s contentView], [NSTextField class]) filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"isEditable == YES"]];
  for (NSUInteger i = 0; i < [texts count]; i++)
    [f[i] setStringValue: texts[i]];
  press(s, go);
}

/* A QR code on the clipboard, as a copied screenshot. */
static void
copySquares(NSString *text)
{
  CIFilter *f = [CIFilter filterWithName: @"CIQRCodeGenerator"];
  CIImage *i;
  NSCIImageRep *r;
  NSImage *n;

  [f setValue: [text dataUsingEncoding: NSUTF8StringEncoding] forKey: @"inputMessage"];
  i = [[f outputImage] imageByApplyingTransform: CGAffineTransformMakeScale(8, 8)];
  r = [NSCIImageRep imageRepWithCIImage: i];
  n = [[NSImage alloc] initWithSize: NSMakeSize([r size].width + 80, [r size].height + 80)];
  [n lockFocus];
  [[NSColor whiteColor] set];
  NSRectFill(NSMakeRect(0, 0, [n size].width, [n size].height));
  [r drawInRect: NSMakeRect(40, 40, [r size].width, [r size].height)];
  [n unlockFocus];
  [[NSPasteboard generalPasteboard] clearContents];
  [[NSPasteboard generalPasteboard] writeObjects: @[n]];
}

/* The window with the one-time codes. */
static void
codes(VMApp *app)
{
  NSPasteboard *p = [NSPasteboard generalPasteboard];
  NSWindow *w;
  VMCodes *c;
  NSInteger before;

  [app showCodes: nil];
  c = app.codes;
  before = [c.list numberOfRows];
  w = [c window];
  picture(w, @"16-codes-none");
  copySquares(@"otpauth://totp/Invented%20Books:anna?secret=MFRGGZDFMZTWQ2LK&issuer=Invented%20Books");
  press(w, @"Paste QR Code");
  check(until(^{ return (BOOL)([c.list numberOfRows] == before + 1); }), @"a copied QR code becomes a code");
  [p clearContents];
  [p setString: @"otpauth://hotp/Old%20Token:7?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1" forType: NSPasteboardTypeString];
  press(w, @"Paste QR Code");
  check(until(^{ return (BOOL)([c.list numberOfRows] == before + 2); }), @"and so does a copied address");
  picture(w, @"17-codes");
  /* Names are there in full if there's room for them. */
  [c.list enumerateAvailableRowViewsUsingBlock: ^(NSTableRowView *v, NSInteger row) {
    NSTextField *f = [[v viewAtColumn: 0] textField];

    check(NSWidth([f frame]) + 1 >= [f intrinsicContentSize].width, [NSString stringWithFormat: @"row %ld shows its whole name", (long)row]);
  }];
  [w makeFirstResponder: c.searchField];
  [[w fieldEditor: NO forObject: nil] insertText: @"token"];
  rest(0.3);
  check([c.list numberOfRows] == 1, @"typing searches the codes");
  for (NSString *code in @[@"287082", @"359152"])
    {
      [c copyChosen: nil];
      check(until(^{ return [[p stringForType: NSPasteboardTypeString] isEqual: code]; }), @"one that counts gives its next code");
    }
  check(says(w, @"359 152"), @"and shows it");
  {
    NSView *r = [c.list viewAtColumn: 0 row: 0 makeIfNecessary: YES];

    check([r isAccessibilityElement] && [[r accessibilityLabel] hasPrefix: @"Old Token"]
      && [[r accessibilityValue] isEqual: @"3 5 9 1 5 2"], @"VoiceOver says its name and each digit");
    check([r accessibilityPerformPress] && until(^{ return [[p stringForType: NSPasteboardTypeString] isEqual: @"969429"]; }),
      @"and its press copies");
    [w selectKeyViewFollowingView: c.searchField];
    check([w firstResponder] == c.list, @"Tab goes from the search to the codes");
  }
  check([[w contentView] fittingSize].width <= NSWidth([[w contentView] frame]) + 1, @"what it says fits beside the buttons");
  picture(w, @"18-codes-found");
  [w orderOut: nil];
}

/* A server whose own certificate changes: nothing is sent until someone says that
 * it's still the same server. */
static void
anotherCertificate(NSWindow *s)
{
  NSString *new;

  press(s, @"Back");
  press(s, @"Add… another server");
  answer(s, @[@"Cabin"], @"Go on");
  press(s, @"Use it…");
  answer(s, @[lab(17772, @"secure")], @"Connect");
  check(until(^{ return (BOOL)(button(s, @"Open Cabin") != nil); }), @"a server with a certificate of its own is added");
  press(s, @"Open Cabin");
  check(until(^{ return says(s, @"Synced"); }), @"and syncs");
  new = lab(17772, @"new-certificate");
  press(s, @"Sync now");
  check(until(^{ return says(s, @"has another certificate than your server had"); }), @"it says that the certificate changed");
  picture(s, @"33-another-certificate");
  press(s, @"Sync now");
  rest(3);
  check(!says(s, @"Synced"), @"and doesn't sync");
  press(s, @"Compare… the certificate");
  check(until(^{ return (BOOL)([s attachedSheet] != nil && button([s attachedSheet], @"They match") != nil); }),
        @"there's a certificate to compare");
  {
    NSMutableString *shown = [NSMutableString string];

    for (NSTextField *f in all([[s attachedSheet] contentView], [NSTextField class]))
      [shown appendString: [[[f stringValue] stringByReplacingOccurrencesOfString: @" " withString: @""] lowercaseString]];
    check([new length] == 64 && [shown containsString: [new lowercaseString]], @"it's the one that the server has now");
  }
  picture([s attachedSheet] ?: s, @"34-compare");
  press([s attachedSheet], @"Cancel");
  rest(3);
  check(!says(s, @"Synced") && button(s, @"Compare… the certificate") != nil, @"Cancel doesn't take it");
  press(s, @"Compare… the certificate");
  answer(s, @[], @"They match");
  check(until(^{ return says(s, @"Synced"); }), @"a person who compared it goes on with it");
  check(button(s, @"Compare… the certificate") == nil, @"and isn't asked again");
}

/* Servers, shared vaults and a work account, with people who really answer. */
static void
people(VMApp *app, NSString *entry)
{
  VMMain *m = app.main;
  VKVault *v = app.vault;
  VMSettings *settings;
  NSWindow *w = [m window], *s;
  NSString *code;

  VMOpenPage = ^BOOL(NSURL *url) {
    /* A browser that signs in at once. */
    return [NSTask launchedTaskWithExecutableURL: [NSURL fileURLWithPath: @"/usr/bin/curl"]
      arguments: @[@"-sL", @"-o", @"/dev/null", [url absoluteString]] error: NULL terminationHandler: nil] != nil;
  };
  [app showSettings: nil];
  settings = app.settings;
  s = [settings window];
  [settings showTab: 2];
  picture(s, @"20-not-connected");
  press(s, @"Use it…");
  answer(s, @[lab(17771, @"invitation")], @"Connect");
  check(until(^{ return says(s, @"Synced"); }), @"an invitation connects it");
  press(s, [@"Open " stringByAppendingString: [v mainServer].title]);
  picture(s, @"21-server");
  code = [v personCode];

  (void)lab(17771, [@"family?" stringByAppendingString: code]);
  [settings showTab: 3];
  check(until(^{ return says(s, @"Family"); }), @"a vault that someone shares appears");
  picture(s, @"22-vaults");
  press(s, @"Show… your sharing code");
  check(says([s attachedSheet], code), @"it shows this person's code");
  {
    /* What a phone would see, read by the system. */
    NSView *q = [all([[s attachedSheet] contentView], [VTSquares class]) firstObject];
    NSBitmapImageRep *r = [q bitmapImageRepForCachingDisplayInRect: [q bounds]];
    CIDetector *d = [CIDetector detectorOfType: CIDetectorTypeQRCode context: nil options: nil];
    NSArray *found;

    [q cacheDisplayInRect: [q bounds] toBitmapImageRep: r];
    found = [d featuresInImage: [[CIImage alloc] initWithBitmapImageRep: r]];
    check([[(CIQRCodeFeature *)[found firstObject] messageString] isEqual: code], @"and a camera can read it");
  }
  picture([s attachedSheet] ?: s, @"22b-your-code");
  press([s attachedSheet], @"Done");
  press(s, @"People Family");
  (void)lab(17771, @"rescue");
  check(until(^{ return says(w, @"Recovery was used on Family"); }), @"the main window says that recovery was used");
  check(until(^{ return says(s, @"Your company can recover this vault"); }), @"and the vault says that it can be");
  picture(s, @"23-recovery");
  [m showWindow: nil];
  picture(w, @"24-notice");
  press(w, @"See who");
  press(s, @"I know why");
  check(until(^{ return (BOOL)!says(w, @"Recovery was used"); }), @"it's said until this person knows why");
  press(s, @"Back");
  press(s, @"New vault…");
  answer(s, @[@"Holiday"], @"Make it");
  check(until(^{ return says(s, @"Owner"); }), @"a new vault has its owner in it");
  press(s, @"Add someone…");
  answer(s, @[@"AAAA-AAAA-AAAA-AAAA-AAAA", @"Bo"], @"Add");
  check(until(^{ return (BOOL)([s attachedSheet] != nil && button([s attachedSheet], @"Add") != nil); }),
        @"a wrong code comes back to be corrected");
  picture([s attachedSheet] ?: s, @"25-wrong-code");
  answer(s, @[lab(17771, @"person"), @"Bo"], @"Add");
  check(until(^{ return says(s, @"Bo"); }), @"the right one lets him in");
  picture(s, @"26-people");
  press(s, @"Allow… company recovery");
  answer(s, @[@"AAAA-AAAA-AAAA-AAAA-AAAA"], @"Allow it");
  check(until(^{ return (BOOL)([s attachedSheet] != nil && button([s attachedSheet], @"Allow it") != nil); }),
        @"a wrong company code comes back too");
  picture([s attachedSheet] ?: s, @"26b-company");
  answer(s, @[lab(17771, @"company")], @"Allow it");
  check(until(^{ return says(s, @"Your company can recover this vault"); }), @"an owner can allow company recovery");
  press(s, @"Stop… company recovery");
  press([s attachedSheet], @"Stop it");
  check(until(^{ return (BOOL)(button(s, @"Allow… company recovery") != nil); }), @"and stop it again");

  [m showWindow: nil];
  [m selectKey: entry];
  press(w, @"Move…");
  {
    NSWindow *q = [w attachedSheet];
    NSPopUpButton *p = [all([q contentView], [NSPopUpButton class]) firstObject];

    for (NSString *t in [p itemTitles])
      if ([t hasPrefix: @"Holiday"])
        [p selectItemWithTitle: t];
    picture(q ?: w, @"27-move");
    press(q, @"Move");
  }
  check(until(^{ return [lab(17771, @"sees") containsString: @"Mail"]; }), @"what moves there, he can see");
  picture(w, @"28-shared-entry");

  [m showWindow: nil];
  [settings showWindow: nil];
  press(s, @"Remove… Bo");
  picture([s attachedSheet] ?: s, @"29-remove");
  answer(s, @[], @"Remove Bo");
  check(until(^{ return says(s, @"Change these"); }) && says(s, @"Mail"), @"what he saw is listed when he's removed");
  picture(s, @"30-change-these");

  [settings showTab: 2];
  press(s, @"Back");
  press(s, @"Add… another server");
  answer(s, @[@"Work"], @"Go on");
  press(s, @"Sign in… with a work account");
  answer(s, @[@"http://localhost:17772"], @"Go on");
  check(until(^{ return (BOOL)(says(s, @"Bring my servers with me") && [s attachedSheet] == nil); }),
        @"a work account connects another server");
  picture(s, @"31-two-servers");
  press(s, @"Open Work");
  (void)lab(17772, @"expire");
  /* Vault may have noticed by itself already. */
  if (button(s, @"Sync now") != nil)
    press(s, @"Sync now");
  check(until(^{ return says(w, @"Sign in to Work again"); }), @"the main window says when to sign in again");
  picture(s, @"32-sign-in-again");
  press(w, @"Sign in…");
  check(until(^{ return (BOOL)!says(w, @"Sign in to Work again"); }), @"and that's done with one button");
  check(until(^{ return says(s, @"Synced"); }), @"then it syncs again");
  anotherCertificate(s);
  [s orderOut: nil];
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
  /* It's another field now: the old one went with what was typed. */
  f = all([w contentView], [NSSecureTextField class]);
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
  codes(app);
  people(app, mail);
  mail = nil;
  for (VKRow *r in [v rows])
    if ([r.title isEqual: @"Mail"])
      mail = r.key;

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
      /* Stop where it goes wrong, and not when GitHub ends the job without a log. */
      alarm(900);
      [[NSUserDefaults standardUserDefaults] registerDefaults: @{@"NSApplicationCrashOnExceptions": @YES}];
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
