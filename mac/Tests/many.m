/* The app with thousands of entries: how long unlocking and each letter of a
 * search take, and how much memory filling a password in needs. many.sh runs it.
 *   many-test app KEY-FILE     times the app, and leaves a held key there
 *   many-test fill KEY-FILE    does what the filling extension does
 * The key opens an invented vault that's deleted right after. */
#import <AppKit/AppKit.h>
#include <mach/mach.h>
#import "VMApp.h"
#import "VMChoose.h"

static int failures;

static void
check(BOOL ok, NSString *what)
{
  printf("%s  %s\n", ok ? "ok  " : "FAIL", [what UTF8String]);
  failures += !ok;
}

static BOOL
until(BOOL (^ready)(void))
{
  for (int i = 0; i < 6000 && !ready(); i++)
    @autoreleasepool
      {
        NSEvent *e = [NSApp nextEventMatchingMask: NSEventMaskAny
          untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.005] inMode: NSDefaultRunLoopMode dequeue: YES];

        if (e != nil)
          [NSApp sendEvent: e];
      }
  return ready();
}

/* What the system counts against a program's limit. */
static double
megabytes(void)
{
  task_vm_info_data_t i;
  mach_msg_type_number_t n = TASK_VM_INFO_COUNT;

  return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS
    ? (double)i.phys_footprint / 1048576 : 0;
}

static double
peak(void)
{
  task_vm_info_data_t i;
  mach_msg_type_number_t n = TASK_VM_INFO_COUNT;

  return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS
    ? (double)i.ledger_phys_footprint_peak / 1048576 : 0;
}

/* Type this into a search field, a letter at a time. The slowest letter counts. */
static BOOL again;

static void
typeInto(NSSearchField *f, id<NSControlTextEditingDelegate> d, NSWindow *w, NSString *text, NSString *who)
{
  double worst = 0, sum = 0, drawing = 0;
  NSUInteger n = [text length];

  for (NSUInteger i = 1; i <= n; i++)
    @autoreleasepool
      {
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();

        [f setStringValue: [text substringToIndex: i]];
        [d controlTextDidChange: [NSNotification notificationWithName: NSControlTextDidChangeNotification object: f]];
        drawing -= CFAbsoluteTimeGetCurrent();
        [w displayIfNeeded];
        drawing += CFAbsoluteTimeGetCurrent();
        t = CFAbsoluteTimeGetCurrent() - t;
        worst = MAX(worst, t);
        sum += t;
      }
  if (again)
    return;
  check(worst < 0.05, [NSString stringWithFormat: @"%@, a letter of a search: %.0f ms, at most %.0f ms", who,
    sum / n * 1000, worst * 1000]);
  printf("      %.0f ms of it drawing\n", drawing / n * 1000);
  if (worst < 0.03 || again)
    return;
  /* Slow: what is it doing? */
  again = YES;
  {
    NSTask *s = [NSTask new];

    [s setLaunchPath: @"/usr/bin/sample"];
    [s setArguments: @[[NSString stringWithFormat: @"%d", getpid()], @"3", @"-mayDie", @"-file", @"/dev/stdout"]];
    [s launch];
    while ([s isRunning])
      typeInto(f, d, w, text, who);
  }
  again = NO;
}

static void
timeApp(VMApp *app, NSString *keyFile)
{
  VKVault *v = app.vault;
  NSWindow *w = [app.main window];
  __block NSMutableData *key = nil;
  __block BOOL failed = NO;
  CFAbsoluteTime t;

  [w makeKeyAndOrderFront: nil];
  t = CFAbsoluteTimeGetCurrent();
  [v unlockWithPassphrase: @"invented passphrase" done: ^(NSError *e) { failed = e != nil; }];
  check(until(^{ return (BOOL)([v isUnlocked] || failed); }) && !failed, @"it opens");
  printf("      with the passphrase: %.2f s, most of it on purpose\n", CFAbsoluteTimeGetCurrent() - t);
  [app.main switchScreens];
  [v holdKeyWithPassphrase: @"invented passphrase" done: ^(NSMutableData *k, NSError *e) { (void)e; key = k; }];
  check(until(^{ return (BOOL)(key != nil); }), @"a key is held");
  check([key writeToFile: keyFile atomically: NO], @"and handed to the other test");
  [v lock];
  t = CFAbsoluteTimeGetCurrent();
  [v unlockWithHeldKey: key done: ^(NSError *e) { failed = e != nil; }];
  check(until(^{ return (BOOL)([v isUnlocked] || failed); }) && !failed, @"it opens with the held key");
  [app.main switchScreens];
  [w displayIfNeeded];
  t = CFAbsoluteTimeGetCurrent() - t;
  check(t < 1, [NSString stringWithFormat: @"after Touch ID, the list is there in %.2f s", t]);
  check([[v rows] count] == 5000, @"with 5,000 entries");
  typeInto(app.main.searchField, (id<NSControlTextEditingDelegate>)app.main, w, @"place 1234", @"the app");
  {
    /* Return right after a letter copies from the entry that's chosen now, not
     * from the one that the card still shows. */
    VKRow *r = nil;

    [app.main.searchField setStringValue: @"place 12"];
    [(id<NSControlTextEditingDelegate>)app.main controlTextDidChange:
      [NSNotification notificationWithName: NSControlTextDidChangeNotification object: app.main.searchField]];
    r = [app.main.list selectedRow] >= 0 ? [v rows][(NSUInteger)[app.main.list selectedRow]] : nil;
    check(r != nil && ![app.main.card.key isEqual: r.key], @"the card waits for a pause in the typing");
    [app.main copyMain: nil];
    check([app.main.card.key isEqual: r.key], @"but a command acts on what's chosen now");
  }
  printf("      the app uses %.0f MB, and %.0f at most\n", megabytes(), peak());
}

static void
fill(NSString *path, NSString *keyFile)
{
  double before = megabytes();
  NSMutableData *key = [NSMutableData dataWithContentsOfFile: keyFile];
  VKVault *v = [[VKVault alloc] initWithPath: path vaultTool: @""];
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 440, 420)
    styleMask: NSWindowStyleMaskTitled backing: NSBackingStoreBuffered defer: NO];
  __block VKEntry *given = nil;
  __block BOOL done = NO;
  __block NSError *fault = nil;
  CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
  VMChoose *c = [[VMChoose alloc] initWithVault: v pages: @[@"https://login.place1234.example/in"]
    field: VKFieldPassword done: ^(VKEntry *e) { given = e; }];

  [w setReleasedWhenClosed: NO];
  [w setContentViewController: c];
  [w makeKeyAndOrderFront: nil];
  [v openToFillWithHeldKey: key done: ^(NSError *e) {
    fault = e;
    done = YES;
    [c show];
  }];
  check(until(^{ return done; }) && fault == nil, @"filling opens the vault");
  [w displayIfNeeded];
  t = CFAbsoluteTimeGetCurrent() - t;
  check(t < 1, [NSString stringWithFormat: @"and has the page's login in %.2f s", t]);
  check([c.list numberOfRows] == 2, [NSString stringWithFormat: @"only that one is offered (%ld rows: %@)",
    (long)[c.list numberOfRows], [[[[v rowsForPage: @"https://login.place1234.example/in"] valueForKey: @"title"]
      subarrayWithRange: NSMakeRange(0, MIN([[v rowsForPage: @"https://login.place1234.example/in"] count], 5u))]
      componentsJoinedByString: @", "]]);
  typeInto(c.searchField, c, w, @"place 4321", @"filling");
  [c fill: nil];
  check([[given textForField: VKFieldPassword] isEqual: @"invented-4321"], @"and it gives the right password");
  check(peak() - before < 60, [NSString stringWithFormat:
    @"it uses %.0f MB, at most %.0f, and %.0f of that was there before it began", megabytes(), peak(), before]);
}

int
main(int argc, const char **argv)
{
  @autoreleasepool
    {
      static VMApp *app;
      BOOL fills = argc == 3 && strcmp(argv[1], "fill") == 0;
      NSString *file;

      if (argc != 3)
        return 2;
      setvbuf(stdout, NULL, _IOLBF, 0);
      file = @(argv[2]);
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy: NSApplicationActivationPolicyRegular];
      if (!fills)
        {
          app = [VMApp new];
          [NSApp setDelegate: app];
        }
      [NSTimer scheduledTimerWithTimeInterval: 1 repeats: NO block: ^(NSTimer *t) {
        (void)t;
        if (fills)
          fill(@(getenv("VAULT_FILE")), file);
        else
          timeApp(app, file);
        printf("%d failure(s)\n", failures);
        exit(failures > 0);
      }];
      [NSApp run];
    }
  return 1;
}
