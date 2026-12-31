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
static BOOL late;        /* only filling took too long; many.sh says what that means */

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
/* The most that was used before the recorder below looked in, which adds its own. */
static double mostBefore;

static void
typeInto(NSSearchField *f, id<NSControlTextEditingDelegate> d, NSWindow *w, NSString *text, NSString *who)
{
  double worst = 0, sum = 0, drawing = 0;
  NSUInteger n = [text length];
  int tries = 0;

  /* The test machine does other work too, which can only make a letter slower.
     One that's slow because of Vault is slow each time. */
 measure:
  worst = sum = drawing = 0;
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
  if (worst >= 0.05 && ++tries < 3)
    {
      printf("      a letter took %.0f ms: measured again\n", worst * 1000);
      goto measure;
    }
  check(worst < 0.05, [NSString stringWithFormat: @"%@, a letter of a search: %.0f ms, at most %.0f ms", who,
    sum / n * 1000, worst * 1000]);
  printf("      %.0f ms of it drawing\n", drawing / n * 1000);
  if (worst < 0.03 || again)
    return;
  /* Slow: what is it doing? */
  if (mostBefore == 0)
    mostBefore = peak();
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

/* Whether searching leaves something behind each time. Nothing records here. */
static void
searchOften(NSSearchField *f, id<NSControlTextEditingDelegate> d, NSWindow *w, NSString *text, NSString *who)
{
  double m[4];

  again = YES;
  for (int i = 0; i < 4; i++)
    {
      __block int turns = 100;          /* half a second for what the system puts off */

      for (int k = 0; k < (i == 0 ? 1 : 33); k++)
        typeInto(f, d, w, text, who);
      until(^{ return (BOOL)(--turns < 0); });
      m[i] = megabytes();
    }
  again = NO;
  check(m[3] - m[1] < 8, [NSString stringWithFormat: @"%@, after 1, 34, 67 and 100 searches: %.1f, %.1f, %.1f, %.1f MB",
    who, m[0], m[1], m[2], m[3]]);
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
  {
    VMCodes *codes = [[VMCodes alloc] initWithVault: v];

    [[codes window] orderFront: nil];
    check([codes.list numberOfRows] == 1000, @"1,000 of them have a one-time code");
    typeInto(codes.searchField, (id<NSControlTextEditingDelegate>)codes, [codes window], @"place 1235", @"the codes");
    check([codes.list numberOfRows] == 1, @"and the search finds one");
    [codes clear];
  }
  printf("      the app uses %.0f MB, and %.0f at most%s\n", megabytes(), peak(),
         mostBefore > 0 ? ", with a recording" : "");
  searchOften(app.main.searchField, (id<NSControlTextEditingDelegate>)app.main, w, @"place 1234", @"the app");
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
  CFAbsoluteTime t = CFAbsoluteTimeGetCurrent(), shown, opened;
  VMChoose *c = [[VMChoose alloc] initWithVault: v pages: @[@"https://place1234.example/in"]
    field: VKFieldPassword done: ^(VKEntry *e) { given = e; }];

  [w setReleasedWhenClosed: NO];
  [w setContentViewController: c];
  [w makeKeyAndOrderFront: nil];
  shown = CFAbsoluteTimeGetCurrent() - t;
  [v openToFillWithHeldKey: key done: ^(NSError *e) {
    fault = e;
    done = YES;
    [c show];
  }];
  check(until(^{ return done; }) && fault == nil, @"filling opens the vault");
  opened = CFAbsoluteTimeGetCurrent() - t - shown;
  [w displayIfNeeded];
  t = CFAbsoluteTimeGetCurrent() - t;
  late = t >= 1;
  printf("%s  it has the page's login in %.2f s: %.2f for the window, %.2f to open the vault\n",
         late ? "slow" : "ok  ", t, shown, opened);
  check([c.list numberOfRows] == 2, @"only that one is offered");
  typeInto(c.searchField, c, w, @"place 4321", @"filling");
  [c fill: nil];
  check([[given textForField: VKFieldPassword] isEqual: @"invented-4321"], @"and it gives the right password");
  /* The iPhone allows its extensions little; the Mac has no such limit, and
   * a window of AppKit's is most of this. */
  {
    double most = mostBefore > 0 ? mostBefore : peak();

    check(most - before < 90, [NSString stringWithFormat:
      @"it uses at most %.0f MB, and %.0f of that was there before it began", most, before]);
  }
  searchOften(c.searchField, c, w, @"place 4321", @"filling");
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
        exit(failures > 0 ? 1 : late ? 3 : 0);
      }];
      [NSApp run];
    }
  return 1;
}
