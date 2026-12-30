/* Uses the real app as a person would, locks it, and looks for names, sites
 * and passwords in all of this program's memory. leftovers.sh runs it.
 *   leftovers-test FONTS-FOLDER WORDS
 * The words come turned (each byte xor 0x55, in hex), so that looking for them
 * doesn't plant them: password, title, user name, site, note, passphrase, a
 * password to type, and the names of a shared vault and of someone in it, a
 * passphrase with a slip, and how to make a one-time code. They're typed letter by letter. */
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <malloc/malloc.h>
#include <sys/mman.h>
#include <unistd.h>
#import "VMApp.h"

enum { most = 12, most_blocks = 3000000, piece = 1 << 20 };
static unsigned char words[most][128];
static size_t lengths[most];
static int count, failures;

static void
check(BOOL ok, const char *what)
{
  printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
  if (!ok)
    failures++;
}

static void
rest(NSTimeInterval s)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: s];

  while ([end timeIntervalSinceNow] > 0)
    @autoreleasepool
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
key(NSWindow *w, NSString *c, unsigned short code, NSEventModifierFlags flags)
{
  @autoreleasepool
    {
      for (NSNumber *t in @[@(NSEventTypeKeyDown), @(NSEventTypeKeyUp)])
        [NSApp postEvent: [NSEvent keyEventWithType: [t unsignedIntegerValue] location: NSZeroPoint
          modifierFlags: flags timestamp: [[NSProcessInfo processInfo] systemUptime] windowNumber: [w windowNumber]
          context: nil characters: c charactersIgnoringModifiers: c isARepeat: NO keyCode: code] atStart: NO];
    }
  rest(0.03);
}

static void
type(NSWindow *w, int word)
{
  for (size_t i = 0; i < lengths[word]; i++)
    key(w, [NSString stringWithFormat: @"%c", words[word][i] ^ 0x55], 0, 0);
  rest(0.2);
}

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

static void
press(NSWindow *w, NSString *title)
{
  @autoreleasepool
    {
      NSButton *found = nil;

      for (NSButton *b in all([w contentView], [NSButton class]))
        if (([[b title] isEqual: title] || [[b accessibilityLabel] hasPrefix: title]) && ![b isHiddenOrHasHiddenAncestor])
          found = b;
      if (found == nil)
        check(NO, [[NSString stringWithFormat: @"the button “%@” is there", title] UTF8String]);
      [found performClick: nil];
    }
  rest(0.4);
}

/* ---- Looking ---- */

typedef struct { uintptr_t at; size_t size; } block;
static block *blocks;
static unsigned nblocks;
static unsigned char *buffer;
static Class *classes;
static unsigned nclasses;

static kern_return_t
reader(task_t t, vm_address_t a, vm_size_t n, void **here)
{
  (void)t; (void)n;
  *here = (void *)a;
  return KERN_SUCCESS;
}

static void
record(task_t t, void *x, unsigned kind, vm_range_t *r, unsigned n)
{
  (void)t; (void)x; (void)kind;
  for (unsigned i = 0; i < n && nblocks < most_blocks; i++)
    blocks[nblocks++] = (block){ r[i].address, r[i].size };
}

static int
order(const void *a, const void *b)
{
  uintptr_t x = ((const block *)a)->at, y = ((const block *)b)->at;

  return x < y ? -1 : x > y;
}

/* The piece of memory in use that this address is in, or NULL. */
static block *
holding(uintptr_t a)
{
  unsigned lo = 0, hi = nblocks;

  while (lo < hi)
    {
      unsigned mid = (lo + hi) / 2;

      if (blocks[mid].at <= a)
        lo = mid + 1;
      else
        hi = mid;
    }
  return lo > 0 && a < blocks[lo - 1].at + blocks[lo - 1].size ? &blocks[lo - 1] : NULL;
}

static const char *
kind(block *b)
{
  uintptr_t isa = b->size >= 8 ? *(uintptr_t *)b->at & 0x00007ffffffffff8ULL : 0;

  for (unsigned i = 0; i < nclasses; i++)
    if ((uintptr_t)(__bridge void *)classes[i] == isa)
      return class_getName(classes[i]);
  return "plain";
}

static void
holders(uintptr_t of, int depth)
{
  int shown = 0;

  for (unsigned i = 0; i < nblocks && shown < 4; i++)
    for (size_t j = 0; j + 8 <= blocks[i].size && j < 1 << 16; j += 8)
      if ((*(uintptr_t *)(blocks[i].at + j) & 0x00007fffffffffffULL) == of && blocks[i].at != (uintptr_t)blocks)
        {
          printf("%*s<- %s+%zu of %zu\n", 6 + depth * 3, "", kind(&blocks[i]), j, blocks[i].size);
          shown++;
          if (depth < 6 && strcmp(kind(&blocks[i]), "NSCache") == 0)
            {
              NSCache *c = (__bridge NSCache *)(void *)blocks[i].at;

              printf("%*s   called “%s”, holds at most %lu (cost %lu)\n", 6 + depth * 3, "", [[c name] UTF8String],
                     (unsigned long)[c countLimit], (unsigned long)[c totalCostLimit]);
            }
          if (depth < 4)
            holders(blocks[i].at, depth + 1);
          break;
        }
}

static void
listBlocks(void)
{
  vm_address_t *zones;
  unsigned n;

  nblocks = 0;
  if (malloc_get_all_zones(mach_task_self(), reader, &zones, &n) != KERN_SUCCESS)
    return;
  for (unsigned i = 0; i < n; i++)
    {
      malloc_zone_t *z = (malloc_zone_t *)zones[i];

      if (z->introspect != NULL && z->introspect->enumerator != NULL)
        z->introspect->enumerator(mach_task_self(), NULL, MALLOC_PTR_IN_USE_RANGE_TYPE, zones[i], reader, record);
    }
  qsort(blocks, nblocks, sizeof *blocks, order);
}

/* How often each word is found, in one line, with what holds it below. */
static int
look(const char *when, int only)
{
  mach_vm_address_t a = 0;
  mach_vm_size_t size;
  unsigned long total = 0;
  int found[most] = { 0 }, freed[most] = { 0 }, sum = 0, told = 0;

  listBlocks();
  for (;; a += size)
    {
      vm_region_submap_info_data_64_t info;
      mach_msg_type_number_t n = VM_REGION_SUBMAP_INFO_COUNT_64;
      natural_t depth = 99;

      if (mach_vm_region_recurse(mach_task_self(), &a, &size, &depth, (vm_region_recurse_info_t)&info, &n)
          != KERN_SUCCESS)
        break;
      if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) != (VM_PROT_READ | VM_PROT_WRITE)
          || (a <= (uintptr_t)buffer && (uintptr_t)buffer < a + size)
          || (a <= (uintptr_t)blocks && (uintptr_t)blocks < a + size))
        continue;
      for (mach_vm_address_t p = a; p < a + size; p += piece - 512)
        {
          mach_vm_size_t want = MIN(a + size - p, (mach_vm_size_t)piece), got = 0;

          if (mach_vm_read_overwrite(mach_task_self(), p, want, (mach_vm_address_t)buffer, &got) != KERN_SUCCESS)
            continue;
          total += got;
          for (size_t j = 0; j < got; j++)
            /* Without the last three letters: what keeps text letter by letter
             * may lack them. */
            for (int i = 0; i < count; i++)
              for (size_t wide = 1; wide <= 2; wide++)
                {
                  size_t k = 0;
                  block *b;

                  if ((buffer[j] ^ 0x55) != words[i][0] || j + (lengths[i] - 3) * wide > got)
                    continue;
                  while (k < lengths[i] - 3 && (buffer[j + k * wide] ^ 0x55) == words[i][k]
                         && (wide == 1 || buffer[j + k * 2 + 1] == 0))
                    k++;
                  if (k < lengths[i] - 3 || (j >= piece - 512 && got == piece))
                    continue;
                  sum += only < 0 || only == i;
                  b = holding(p + j);
                  found[i]++;
                  freed[i] += b == NULL;
                  if (only < 0 && told++ < 25)
                    {
                      printf("      word %d%s, %s", i, wide == 2 ? " in 16 bits" : "",
                             b != NULL ? "in use: " : "not in use");
                      if (b != NULL)
                        printf("%s+%lu of %zu", kind(b), (unsigned long)(p + j - b->at), b->size);
                      printf(" (region kind %u)\n", info.user_tag);
                      if (b != NULL)
                        holders(b->at, 0);
                    }
                }
          if (a + size - p <= piece)
            break;
        }
    }
  printf("      %s, %lu MB:", when, total >> 20);
  for (int i = 0; i < count; i++)
    printf(" %d(%d)", found[i], freed[i]);
  printf("  found (and not in use)\n");
  return sum;
}

/* ---- The visit ---- */

static void
visit(VMApp *app)
{
  VMMain *m = app.main;
  VKVault *v = app.vault;
  NSWindow *w = [m window];
  const char *crash = getenv("LEFTOVERS_CRASH");
  NSUInteger before;

  until(^{ return [w isVisible]; });
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [NSApp activateIgnoringOtherApps: YES];
#pragma clang diagnostic pop
  [w makeKeyAndOrderFront: nil];
  rest(1);
  type(w, 5);
  key(w, @"\r", 36, 0);
  check(until(^{ return [v isUnlocked]; }), "the typed passphrase opens it");
  rest(1);
  press(w, @"Show");
  check(look("while it's shown", 0) > 0, "the password is found while it's shown");
  /* For leftovers.sh, which reads the crash report that this makes. */
  if (crash != NULL)
    {
      press(w, @"Copy password");
      printf("      stopping with a crash: %s\n", crash);
      if (strcmp(crash, "exception") == 0)
        [NSApp performSelector: @selector(reportException:) withObject:
          [NSException exceptionWithName: NSRangeException reason: @"made for a test" userInfo: @{@"rows": [v rows]}]];
      *(volatile int *)(uintptr_t)getpagesize() = 1;
    }
  press(w, @"Hide");
  press(w, @"Copy password");
  /* The small server may have an entry from the time before. */
  before = [[v rows] count];
  [m.card editField: VKFieldUsername];
  rest(0.4);
  key(w, @"\e", 53, 0);
  key(w, @"n", 45, NSEventModifierFlagCommand);
  rest(0.5);
  type(w, 1);
  key(w, @"\t", 48, 0);
  type(w, 2);
  key(w, @"\t", 48, 0);
  key(w, @"a", 0, NSEventModifierFlagCommand);
  type(w, 6);
  press(w, @"Save");
  check([[v rows] count] == before + 1 && [v draft] == nil, "a typed entry is saved");
  key(w, @"f", 3, NSEventModifierFlagCommand);
  rest(0.3);
  type(w, 2);
  rest(0.5);
  [app showCodes: nil];
  rest(1.5);
  check([app.codes.list numberOfRows] == 1, "the codes are shown");
  key([app.codes window], @"\r", 36, 0);
  rest(0.5);
  [app showSettings: nil];
  for (int i = 0; i < 4; i++)
    {
      [app.settings showTab: i];
      rest(0.3);
    }
  check(until(^{ return (BOOL)([[v vaults] count] == 2); }), "a shared vault is there");
  press([app.settings window], @"People ");
  rest(0.5);
}

static void
again(VMApp *app)
{
  VKVault *v = app.vault;
  NSWindow *w = [app.main window];

  [w makeKeyAndOrderFront: nil];
  rest(0.5);
  type(w, 5);
  key(w, @"\r", 36, 0);
  check(until(^{ return [v isUnlocked]; }), "it opens again");
  rest(1);
}

/* Everything in its own pool, as each event has in the real app. */
static void
run(VMApp *app)
{
  @autoreleasepool { visit(app); }
  for (int i = 0; i < 2; i++)
    {
      @autoreleasepool { [app.vault lock]; }
      @autoreleasepool { rest(2); }
      if (i == 0 && getenv("LEFTOVERS_CLASSES") != NULL)
        for (unsigned j = 0; j < nclasses; j++)
          if (strstr(class_getName(classes[j]), "StringMeasurement") != NULL)
            for (int meta = 0; meta < 2; meta++)
              {
                unsigned n = 0;
                Method *m = class_copyMethodList(meta ? object_getClass(classes[j]) : classes[j], &n);

                for (unsigned k = 0; k < n; k++)
                  printf("      %c[%s %s]\n", meta ? '+' : '-', class_getName(classes[j]), sel_getName(method_getName(m[k])));
                free(m);
              }
      check(look("locked", -1) == 0, i == 0 ? "nothing is left after locking" : "nor after locking again");
      if (i == 0)
        @autoreleasepool { again(app); }
    }
  @autoreleasepool
    {
      NSWindow *w = [app.main window];

      [w makeKeyAndOrderFront: nil];
      rest(0.5);
      type(w, 9);
      check(look("typed", 9) > 0, "a wrong passphrase is found while it's there");
      key(w, @"\r", 36, 0);
      rest(1);
      check(until(^{ return (BOOL)![app.vault isBusy]; }) && ![app.vault isUnlocked], "it's refused");
    }
  @autoreleasepool { rest(2); }
  check(look("refused", -1) == 0, "a wrong passphrase is gone");
  printf("%d failure(s)\n", failures);
  exit(failures > 0);
}

int
main(int argc, const char **argv)
{
  @autoreleasepool
    {
      static VMApp *app;

      if (argc != 3)
        return 2;
      setvbuf(stdout, NULL, _IOLBF, 0);
      /* Stop where it goes wrong, and not when GitHub ends the job without a log. */
      alarm(900);
      [[NSUserDefaults standardUserDefaults] registerDefaults: @{@"NSApplicationCrashOnExceptions": @YES}];
      printf("      caches %s be told that memory is low\n",
        dlsym(RTLD_DEFAULT, "cache_simulate_memory_warning_event") != NULL ? "can" : "can't");
      for (const char *p = argv[2]; *p != 0 && count < most; p += *p == ',')
        {
          for (unsigned int b; *p != 0 && *p != ',' && sscanf(p, "%2x", &b) == 1; p += 2)
            words[count][lengths[count]++] = (unsigned char)b;
          count++;
        }
      blocks = mmap(NULL, most_blocks * sizeof *blocks, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
      buffer = mmap(NULL, piece, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
      classes = objc_copyClassList(&nclasses);
      for (NSString *n in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: @(argv[1]) error: NULL])
        if ([[n pathExtension] isEqual: @"ttf"])
          CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:
            [@(argv[1]) stringByAppendingPathComponent: n]], kCTFontManagerScopeProcess, NULL);
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy: NSApplicationActivationPolicyRegular];
      app = [VMApp new];
      [NSApp setDelegate: app];
      [NSTimer scheduledTimerWithTimeInterval: 1 repeats: NO block: ^(NSTimer *t) { (void)t; run(app); }];
      [NSApp run];
    }
  return 1;
}
