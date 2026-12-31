#define __STDC_WANT_LIB_EXT1__ 1
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#import "VKVault+Phone.h"

typedef void (^Told)(NSString *);

static VKDone
telling(Told done)
{
  return ^(NSError *e) { done(e == nil ? @"" : [e localizedDescription] ?: @"That didn’t work."); };
}

@implementation VKBunch
- (instancetype) initWithName: (NSString *)name key: (NSString *)key kind: (VKKind)kind isKind: (BOOL)isKind
                         rows: (NSArray *)rows most: (NSInteger)most
{
  if ((self = [super init]) != nil)
    {
      _name = [name copy];
      _key = [key copy];
      _kind = kind;
      _isKind = isKind;
      _count = (NSInteger)[rows count];
      _rows = most < _count ? [rows subarrayWithRange: NSMakeRange(0, (NSUInteger)most)] : [rows copy];
    }
  return self;
}
@end

@implementation VKVault (Phone)

- (NSArray *) phBunches: (NSInteger)most
{
  const VKKind kinds[] = { VKKindLogin, VKKindWiFi, VKKindCard, VKKindNote };
  NSMutableArray *names = [NSMutableArray array], *parts = [NSMutableArray array], *all = [NSMutableArray array];
  BOOL byKind = !self.hasCategories;

  if (byKind)
    for (int i = 0; i < 4; i++)
      [parts addObject: [NSMutableArray array]];
  for (VKRow *r in self.rows)
    {
      if (r.isDraft)
        continue;
      if (byKind)
        {
          for (int i = 0; i < 4; i++)
            if (r.kind == kinds[i])
              [parts[(NSUInteger)i] addObject: r];
          continue;
        }
      /* Begins where the category changes. */
      if ([names count] == 0 || ![[names lastObject] isEqual: r.category])
        {
          [names addObject: r.category];
          [parts addObject: [NSMutableArray array]];
        }
      [[parts lastObject] addObject: r];
    }
  for (NSUInteger i = 0; i < [parts count] && most > 0; i++)
    if ([parts[i] count] > 0)
      {
        NSString *name = byKind ? @"" : names[i];
        NSUInteger before = byKind ? i : [[names subarrayWithRange: NSMakeRange(0, i)] indexesOfObjectsPassingTest:
          ^(NSString *n, NSUInteger j, BOOL *stop) { (void)j; (void)stop; return [n isEqual: name]; }].count;
        VKBunch *b = [[VKBunch alloc] initWithName: name key: [NSString stringWithFormat: @"%lu %@", (unsigned long)before, name]
                                              kind: kinds[byKind ? i : 0] isKind: byKind rows: parts[i] most: most];

        [all addObject: b];
        most -= (NSInteger)[b.rows count];
      }
  return all;
}

+ (instancetype) phoneVault: (NSString *)path name: (NSString *)name copier: (BOOL (^)(NSString *))copier
{
  VKVault *v = [[self alloc] initWithPath: path vaultTool: @""];

  [v setDeviceName: name];
  [v setCopier: copier];
  return v;
}

/* YES, or say why not. */
- (BOOL) phOK: (BOOL)ok error: (NSError *)e
{
  if (!ok)
    [self say: [e localizedDescription] ?: @"That didn’t work."];
  return ok;
}

- (void) phCreate: (NSString *)p done: (Told)done { [self createWithPassphrase: p done: telling(done)]; }
- (void) phUnlock: (NSString *)p done: (Told)done { [self unlockWithPassphrase: p done: telling(done)]; }

- (void) phRestore: (NSString *)path code: (NSString *)code passphrase: (NSString *)p done: (Told)done
{
  [self restoreCopy: path recoveryCode: code passphrase: p done: telling(done)];
}

- (void) phRecoverHere: (NSString *)code passphrase: (NSString *)p done: (Told)done
{
  [self recoverWithCode: code newPassphrase: p done: telling(done)];
}

- (void) phPair: (NSString *)address passphrase: (NSString *)p show: (Told)show done: (Told)done
{
  [self pairWithServer: address passphrase: p showCode: show done: telling(done)];
}

- (void) phMeet: (NSString *)address done: (void (^)(NSString *, NSString *))done
{
  [self meetServer: address done: ^(NSString *print, NSError *e) {
    done(print, [e localizedDescription] ?: @"");
  }];
}

- (void) phRecover: (NSString *)address print: (NSString *)print code: (NSString *)code
        passphrase: (NSString *)p page: (Told)page done: (Told)done
{
  [self recoverFromServer: address fingerprint: print recoveryCode: code passphrase: p open: page
                     done: telling(done)];
}

- (VKServer *) phServerOf: (NSString *)key { return [self serverOfKey: key]; }
- (NSArray *) phToSend: (VKServer *)s search: (NSString *)search { return [self rowsToSendThrough: s matching: search]; }
- (NSString *) phGuest: (NSString *)key { return [self guestCodeOfKey: key]; }

- (void) phPage: (NSString *)code done: (void (^)(VKServer *, VKWaitingPage *, NSString *))done
{
  [self findPageWithCode: code done: ^(VKServer *s, VKWaitingPage *p, NSError *e) {
    done(s, p, [e localizedDescription] ?: @"");
  }];
}

- (VKRow *) phRow: (NSString *)key { return [self rowForKey: key]; }
- (VKEntry *) phEntry: (NSString *)key { return [self entryForKey: key]; }
- (NSString *) phUnder: (VKRow *)row { return [self subtitleOf: row]; }

- (NSString *) phAdvice: (NSString *)password typed: (BOOL)typed except: (NSString *)key
{
  NSMutableArray *a = [NSMutableArray array];
  NSArray *also;

  if ([password length] == 0)
    return @"";
  if (typed)
    [a addObject: [[VKVault strengthText: password] stringByAppendingString: @"."]];
  also = [self titlesUsingPassword: password except: key];
  if ([also count] > 0)
    [a addObject: [NSString stringWithFormat: @"Also used for %@.", [also componentsJoinedByString: @", "]]];
  return [a componentsJoinedByString: @" "];
}

- (BOOL) phCopy: (VKField)field of: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self copyField: field ofKey: key error: &e] error: e];
}

- (BOOL) phCopyText: (NSString *)text name: (NSString *)name
{
  NSError *e = nil;

  return [self phOK: [self copyText: text named: name error: &e] error: e];
}

- (BOOL) phSet: (NSString *)text field: (VKField)field of: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self setText: text forField: field ofKey: key error: &e] error: e];
}

- (BOOL) phDelete: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self deleteKey: key error: &e] error: e];
}

- (BOOL) phPutBack: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self restoreKey: key error: &e] error: e];
}

- (BOOL) phPurge: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self purgeKey: key error: &e] error: e];
}

- (NSString *) phUndo
{
  NSError *e = nil;
  NSString *key = [self undo: &e];

  (void)[self phOK: key != nil error: e];
  return key;
}

- (void) phDraftKind: (VKKind)kind
{
  (void)[self startDraft];
  [self setDraftKind: kind];
}

- (NSString *) phSaveDraft
{
  NSError *e = nil;
  NSString *key = [self saveDraft: &e];

  (void)[self phOK: key != nil error: e];
  return key;
}

- (NSString *) phNewPassword { return [self generatePassword]; }
- (void) phSay: (NSString *)words { [self say: words]; }

- (void) phHealth: (void (^)(NSArray<VKRisk *> *))done
{
  [self checkHealth: ^(NSArray *all, NSError *e) {
    if ([self phOK: all != nil error: e])
      done(all);
  }];
}

- (void) phLockAfter: (NSTimeInterval)seconds
{
  NSError *e = nil;

  (void)[self phOK: [self rememberLockAfter: seconds error: &e] error: e];
}

- (BOOL) phSaveCopy: (NSString *)path
{
  NSError *e = nil;

  return [self phOK: [self writeCopyTo: path error: &e] error: e];
}

+ (BOOL) phNeedsPassword: (NSString *)path { return [self fileNeedsPassword: path]; }

static NSString *
told(VKReport *r, NSError *e)
{
  if (r == nil)
    return [e localizedDescription] ?: @"That didn’t work.";
  return [[r.summary arrayByAddingObjectsFromArray: r.lines] componentsJoinedByString: @"\n"];
}

- (void) phBringIn: (NSString *)path password: (NSString *)password done: (Told)done
{
  [self importFile: path password: password done: ^(VKReport *r, NSError *e) {
    done(told(r, e));
  }];
}

- (NSArray *) phCodes: (NSString *)words { return [self codesMatching: words]; }

- (BOOL) phCopyCode: (VKCode *)code
{
  NSError *e = nil;

  return [self phOK: [self copyCode: code error: &e] error: e];
}

- (void) phBringInCodes: (NSString *)text done: (Told)done
{
  [self importCodes: text done: ^(VKReport *r, NSError *e) { done(told(r, e)); }];
}

- (void) phChangePassphrase: (NSString *)old to: (NSString *)p done: (Told)done
{
  [self changePassphrase: old to: p done: telling(done)];
}

- (void) phHold: (NSString *)p done: (void (^)(NSMutableData *, NSString *))done
{
  [self holdKeyWithPassphrase: p done: ^(NSMutableData *key, NSError *e) {
    done(key, key != nil ? @"" : [e localizedDescription] ?: @"That didn’t work.");
  }];
}

- (void) phOpenHeld: (NSMutableData *)key done: (Told)done { [self unlockWithHeldKey: key done: telling(done)]; }
- (void) phFill: (NSMutableData *)key done: (Told)done { [self openToFillWithHeldKey: key done: telling(done)]; }

/* ---- Vaults and people ---- */

- (NSString *) phNewVault: (NSString *)name on: (VKServer *)server
{
  NSError *e = nil;
  NSString *key = [self makeVault: name on: server error: &e];

  (void)[self phOK: key != nil error: e];
  return key;
}

- (NSString *) phMove: (NSString *)key to: (NSString *)vault
{
  NSError *e = nil;
  NSString *new = [self moveKey: key toVault: vault error: &e];

  (void)[self phOK: new != nil error: e];
  return new;
}

- (BOOL) phCallPerson: (NSString *)code name: (NSString *)name
{
  NSError *e = nil;

  return [self phOK: [self callPerson: code name: name error: &e] error: e];
}

- (BOOL) phKnowWhy: (NSString *)vault
{
  NSError *e = nil;

  return [self phOK: [self knowWhyRecoveryWasUsedIn: vault error: &e] error: e];
}

- (void) phLet: (NSString *)code name: (NSString *)name owner: (BOOL)owner vault: (NSString *)vault done: (Told)done
{
  [self letPerson: code named: name as: owner ? VKRoleOwner : VKRoleMember intoVault: vault done: telling(done)];
}

- (void) phAllow: (NSString *)code vault: (NSString *)vault done: (Told)done
{
  [self letPerson: code named: @"Company" as: VKRoleRecovery intoVault: vault done: telling(done)];
}

- (void) phShutOut: (NSString *)code vault: (NSString *)vault done: (void (^)(NSArray<NSString *> *, NSString *))done
{
  [self removePerson: code fromVault: vault done: ^(NSArray *rows, NSError *e) {
    done([rows valueForKey: @"key"], rows != nil ? @"" : [e localizedDescription] ?: @"That didn’t work.");
  }];
}

- (void) phRenameVault: (NSString *)vault to: (NSString *)name done: (Told)done
{
  [self renameVault: vault to: name done: telling(done)];
}

/* ---- More servers ---- */

- (BOOL) phCallServer: (NSString *)key name: (NSString *)name
{
  NSError *e = nil;

  return [self phOK: [self callServer: key name: name error: &e] error: e];
}

- (BOOL) phDropServer: (NSString *)key
{
  NSError *e = nil;

  return [self phOK: [self removeServer: key error: &e] error: e];
}

- (BOOL) phBring: (BOOL)bring
{
  NSError *e = nil;

  return [self phOK: [self bringServers: bring error: &e] error: e];
}

- (void) phJoin: (NSString *)i as: (NSString *)name done: (Told)done
{
  [self joinWithInvitation: i as: name done: telling(done)];
}

- (void) phSignIn: (NSString *)address print: (NSString *)print as: (NSString *)name page: (Told)page done: (Told)done
{
  [self signInTo: address fingerprint: print as: name open: page done: telling(done)];
}

- (void) phPair: (NSString *)address as: (NSString *)name show: (Told)show done: (Told)done
{
  [self pairWithServer: address as: name showCode: show done: telling(done)];
}

- (void) phRecover: (NSString *)address print: (NSString *)print code: (NSString *)code as: (NSString *)name
              page: (Told)page done: (Told)done
{
  [self recoverFromServer: address fingerprint: print recoveryCode: code as: name open: page done: telling(done)];
}

@end

@implementation VKEntry (Phone)
- (BOOL) phHas: (VKField)field { return [self hasField: field]; }
- (NSString *) phText: (VKField)field { return [self textForField: field]; }
- (NSArray *) phChoices: (VKField)field { return [self choicesForField: field]; }
- (NSString *) phEarlier: (NSInteger)index { return [self earlierPassword: index]; }
- (NSString *) phCode
{
  NSInteger left = 0;
  NSString *c = [self codeNow: &left];

  if (c == nil)
    return @"Vault doesn’t know this kind of code";
  if (left == 0)
    return @"Copy gives a new code each time";
  return [NSString stringWithFormat: @"%@ %@   %ld s", [c substringToIndex: [c length] / 2],
    [c substringFromIndex: [c length] / 2], (long)left];
}
@end

@implementation VKDraft (Phone)
- (NSString *) phText: (VKField)field { return [self textForField: field]; }
- (void) phSet: (NSString *)text field: (VKField)field { [self setText: text forField: field]; }
@end

@implementation VKServer (Phone)

- (void) phPage: (void (^)(NSString *, NSString *))done
{
  [self findPage: ^(NSString *at, NSError *e) { done(at, [e localizedDescription] ?: @""); }];
}

- (void) phSend: (NSString *)key to: (VKWaitingPage *)page done: (Told)done
{
  [self send: key toPage: page done: telling(done)];
}

- (void) phNewCode: (void (^)(NSString *, NSString *))done
{
  [self addRecoveryCode: ^(NSString *code, NSError *e) {
    done(code, code != nil ? @"" : [e localizedDescription] ?: @"That didn’t work.");
  }];
}

- (void) phJoin: (NSString *)i done: (Told)done { [self joinWithInvitation: i done: telling(done)]; }

- (void) phFind: (NSString *)code done: (void (^)(VKAsking *, NSString *))done
{
  [self findComputerWithCode: code done: ^(VKAsking *who, NSError *e) {
    done(who, who != nil ? @"" : [e localizedDescription] ?: @"That didn’t work.");
  }];
}

- (void) phTrust: (NSString *)print done: (Told)done { [self trust: print done: telling(done)]; }
- (void) phTrustPublic: (Told)done { [self trustPublic: telling(done)]; }
- (void) phLetIn: (VKAsking *)who done: (Told)done { [self letIn: who done: telling(done)]; }
- (void) phRemove: (NSString *)device done: (Told)done { [self removeDevice: device done: telling(done)]; }

- (void) phReconnect: (NSString *)address print: (NSString *)print code: (NSString *)code done: (Told)done
{
  [self reconnectTo: address fingerprint: print recoveryCode: code done: telling(done)];
}

- (void) phSignIn: (NSString *)address print: (NSString *)print page: (Told)page done: (Told)done
{
  [self signInTo: address fingerprint: print open: page done: telling(done)];
}

@end

NSInteger
PHStrength(NSString *password)
{
  return [VKVault strengthOf: password];
}

/* The system keeps blocks apart by their size and by what they're for, so all
 * of these are asked for. The last ones are how Foundation asks. */
#if __has_builtin(__builtin_tmo_get_type_descriptor)
#define KIND(n) struct kind##n { void *p[n]; long l; id o; };
KIND(1) KIND(2) KIND(3) KIND(4) KIND(5) KIND(6) KIND(7) KIND(8) KIND(9) KIND(10)
KIND(11) KIND(12) KIND(13) KIND(14)
#undef KIND
struct mixed { id o; long l; char *p; double d; };
struct plain { long l; double d; };
#define ID(T) __builtin_tmo_get_type_descriptor(T)
static const unsigned long long typed[] = {
  ID(unichar), ID(void *), ID(struct mixed), ID(struct plain),
  ID(struct kind1), ID(struct kind2), ID(struct kind3), ID(struct kind4),
  ID(struct kind5), ID(struct kind6), ID(struct kind7), ID(struct kind8),
  ID(struct kind9), ID(struct kind10), ID(struct kind11), ID(struct kind12),
  ID(struct kind13), ID(struct kind14), ID(unichar)
};
#undef ID
enum { typedKinds = sizeof typed / sizeof *typed };
static void *askTyped(size_t size, size_t kind) { return malloc_type_malloc(size, typed[kind]); }
#else
enum { typedKinds = 0 };
static void *askTyped(size_t size, size_t kind) { (void)kind; return malloc(size); }
#endif
enum { allKinds = typedKinds + 3 };

static void *
ask(size_t size, size_t kind)
{
  if (kind < typedKinds)
    return askTyped(size, kind);
  switch (kind - typedKinds)
    {
      case 0: return malloc(size);
      case 1: return CFAllocatorAllocate(kCFAllocatorDefault, (CFIndex)size, 0);
      default: return calloc(1, size);
    }
}

static BOOL
used(const void *block, size_t size)
{
  const unsigned long *w = block;

  for (size_t i = 2; i < size / sizeof *w; i++)
    if (w[i] != 0)
      return YES;
  return NO;
}

/* One thread's share of one size: until what comes has nothing in it. */
static void **
take(void **last, size_t size, size_t kind)
{
  size_t clean = 0, enough = size > 32768 ? 3 : 24;

  for (size_t got = 0; clean < enough && got < (size_t)2 << 20; got += size)
    {
      void **b = ask(size, kind);

      if (b == NULL)
        break;
      /* What calloc gives is empty already, so that says nothing. */
      clean = kind != allKinds - 1 && used(b, size) ? 0 : clean + 1;
      memset_s(b, size, 0, size);
      *b = last;
      last = b;
    }
  return last;
}

#if DEBUG
/* What the system counts as this app's memory, in bytes. */
static size_t
footprint(void)
{
  task_vm_info_data_t i;
  mach_msg_type_number_t n = TASK_VM_INFO_COUNT;

  return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS ? (size_t)i.phys_footprint : 0;
}
#endif

/* Each processor has a list of its own of what was given back, so several
 * threads ask at once. A few sizes at a time, so that it never holds much. */
void
VKWipeFreed(void)
{
  static const size_t steps[] = {
    262144, 229376, 196608, 163840, 131072, 114688, 98304, 81920, 65536, 57344,
    49152, 40960, 32768, 28672, 24576, 20480, 16384, 14336, 12288, 10240, 8192,
    7168, 6144, 5120, 4096, 3584, 3072, 2560, 2048, 1792, 1536, 1280, 1024, 896,
    768, 640, 512, 448, 384, 320, 256, 192, 128, 96, 64
  };
  static const size_t ends[] = { 3, 6, 12, 15, 19, 25, sizeof steps / sizeof *steps };
  size_t threads = (size_t)MAX(2, [NSProcessInfo processInfo].activeProcessorCount) * 2;
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  void ***held = calloc(threads, sizeof *held);

  if (held == NULL)
    return;
#if DEBUG
  CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
  size_t before = footprint(), most = before;
#endif
  for (size_t kind = 0; kind < allKinds; kind++)
    for (size_t g = 0; g < sizeof ends / sizeof *ends; g++)
      {
        size_t from = g > 0 ? ends[g - 1] : 0, to = ends[g];

        dispatch_apply(threads, q, ^(size_t t) {
          for (size_t i = from; i < to; i++)
            held[t] = take(held[t], steps[i], kind);
        });
#if DEBUG
        most = MAX(most, footprint());
#endif
        dispatch_apply(threads, q, ^(size_t t) {
          while (held[t] != NULL)
            {
              void **b = held[t];

              held[t] = *b;
              *b = NULL;
              free(b);
            }
        });
      }
  free(held);
#if DEBUG
  /* For apple/Memory/alone.sh. */
  const char *told = getenv("VAULT_ALONE");
  FILE *f = told != NULL ? fopen([[@(told) stringByAppendingString: @".wiped"] fileSystemRepresentation], "a") : NULL;

  if (f != NULL)
    {
      fprintf(f, "%.0f ms, %zu MB more at most, %zu MB before, %zu MB after\n",
        (CFAbsoluteTimeGetCurrent() - began) * 1000, (most - before) >> 20, before >> 20, footprint() >> 20);
      fclose(f);
    }
#endif
}

#if DEBUG
void
VKPlantFreed(NSString *text)
{
  void *blocks[200];
  unichar letters[64];
  NSUInteger n = MIN([text length], (NSUInteger)64);

  [text getCharacters: letters range: NSMakeRange(0, n)];
  for (size_t i = 0; i < 200; i++)
    if ((blocks[i] = calloc(1, 1200 + i * 150)) != NULL)
      memcpy((char *)blocks[i] + 256, letters, n * sizeof *letters);
  for (size_t i = 0; i < 200; i++)
    free(blocks[i]);
  memset_s(letters, sizeof letters, 0, sizeof letters);
}
#endif
