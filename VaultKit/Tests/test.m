/* VaultKit's tests. Invented data only. Usage: vaultkit-test VAULT-COMMAND */
#include "vault.h"
#import "../VKVault.h"
#include <stdlib.h>
#include <sys/stat.h>

#ifdef _WIN32
#define setenv(name, value, over) _putenv_s(name, value)
#define unsetenv(name) _putenv_s(name, "")
#endif

static int failures;
static NSError *lastOne;        /* how the last call in the background ended */

#define CHECK(ok) do { if (!(ok)) { failures++; \
  fprintf(stderr, "%s:%d: %s (last error: %ld %s)\n", __FILE__, __LINE__, #ok, \
          (long)[lastOne code], [[lastOne localizedDescription] UTF8String] ?: "none"); } } while (0)
#define SAME(a, b) do { NSString *x = (a), *y = (b); if (![x isEqual: y]) { failures++; \
  fprintf(stderr, "%s:%d: \"%s\" isn't \"%s\"\n", __FILE__, __LINE__, \
          [x UTF8String], [y UTF8String]); } } while (0)

/* Run a background call to its end. */
static NSError *
await(void (^start)(VKDone))
{
  __block BOOL done = NO;
  __block NSError *error = nil;

  start(^(NSError *e) { error = lastOne = e; done = YES; });
  while (!done)
    [[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
                             beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
  return error;
}

static NSString *
titles(VKVault *v)
{
  return [[v.rows valueForKey: @"title"] componentsJoinedByString: @","];
}

static NSString *
add(VKVault *v, NSDictionary *fields)
{
  VKDraft *d = [v startDraft];

  for (NSNumber *f in fields)
    [d setText: fields[f] forField: [f integerValue]];
  return [v saveDraft: NULL];
}

/* Let time pass until it's true, for 10 seconds at most. */
static BOOL
until(BOOL (^ready)(void))
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: 10];

  while (!ready() && [end timeIntervalSinceNow] > 0)
    [[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
                             beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
  return ready();
}

static NSString *
passwordOf(VKVault *v, NSString *title)
{
  for (VKRow *r in v.rows)
    if ([r.title isEqual: title])
      return [[v entryForKey: r.key] textForField: VKFieldPassword];
  return @"";
}

/* Two computers and a real server, which Tests/server.sh starts. */
static void
withServer(NSString *dir, NSString *tool)
{
  NSDictionary *env = [[NSProcessInfo processInfo] environment];
  NSString *admin = env[@"VAULT_TEST_ADMIN"], *address = env[@"VAULT_TEST_ADDRESS"];
  NSString *aPath = [dir stringByAppendingPathComponent: @"sa.db"];
  VKVault *a = [[VKVault alloc] initWithPath: aPath vaultTool: tool];
  VKVault *b = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"sb.db"]
                                   vaultTool: tool];
  VKVault *c = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"sc.db"]
                                   vaultTool: tool];
  NSString *copy = [dir stringByAppendingPathComponent: @"s.vaultcopy"];
  __block NSString *code = nil, *paper = nil, *print = nil;
  __block VKAsking *asking = nil;
  __block BOOL paired = NO;
  NSError *e;
  NSDate *start;
  int (^run)(NSString *) = ^(NSString *what) {
    return system([[NSString stringWithFormat: @"%@ %@ >/dev/null", admin, what] UTF8String]);
  };

  CHECK(await(^(VKDone k) { [a createWithPassphrase: @"one" done: k]; }) == nil);
  add(a, @{@(VKFieldTitle): @"Mail", @(VKFieldPassword): @"First-1"});
  SAME(a.syncText, @"On this " VK_HERE @" only");
  CHECK(a.serverAddress == nil && [a.devices count] == 1);

  /* An invitation works once. */
  e = await(^(VKDone k) { [a joinWithInvitation: @"nonsense" done: k]; });
  CHECK([[e localizedDescription] hasPrefix: @"That isn’t an invitation."]);
  CHECK(await(^(VKDone k) { [a joinWithInvitation: env[@"VAULT_TEST_INVITATION"] done: k]; }) == nil);
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncDone); }));
  SAME(a.syncText, @"Synced");
  SAME(a.serverAddress, address);
  CHECK(await(^(VKDone k) { [c createWithPassphrase: @"three" done: k]; }) == nil);
  e = await(^(VKDone k) { [c joinWithInvitation: env[@"VAULT_TEST_INVITATION"] done: k]; });
  SAME([e localizedDescription], @"That invitation has been used or has expired. Ask for a new one.");
  [c lock];
  [[NSFileManager defaultManager] removeItemAtPath: c.path error: NULL];

  /* Another computer. */
  [b pairWithServer: address passphrase: @"two" showCode: ^(NSString *s) { code = s; }
               done: ^(NSError *why) { CHECK(why == nil); paired = YES; }];
  CHECK(until(^{ return (BOOL)(code != nil); }));
  e = await(^(VKDone k) {
    [a.mainServer findComputerWithCode: @"AAAAA-BBBBB" done: ^(VKAsking *w, NSError *why) { CHECK(w == nil); k(why); }]; });
  CHECK(e != nil);
  CHECK(await(^(VKDone k) {
    [a.mainServer findComputerWithCode: code done: ^(VKAsking *w, NSError *why) { asking = w; k(why); }]; }) == nil);
  SAME(asking.name, [[NSProcessInfo processInfo] hostName]);
  CHECK(await(^(VKDone k) { [a.mainServer letIn: asking done: k]; }) == nil);
  CHECK(until(^{ return paired; }));
  CHECK([a.devices count] == 2 && [a.devices[0] isThis] && ![a.devices[1] isThis]);
  SAME(passwordOf(b, @"Mail"), @"First-1");

  /* A change shows up by itself, both ways. */
  CHECK(until(^{ return (BOOL)(b.syncState == VKSyncDone); }));
  (void)until(^{ return NO; });
  start = [NSDate date];
  CHECK([a setText: @"Second-2" forField: VKFieldPassword ofKey: [a.rows[0] key] error: NULL]);
  CHECK(until(^{ return [passwordOf(b, @"Mail") isEqual: @"Second-2"]; }));
  CHECK([start timeIntervalSinceNow] > -2);
  fprintf(stderr, "the other device showed it after %.0f ms\n", -[start timeIntervalSinceNow] * 1000);
  add(b, @{@(VKFieldTitle): @"Bank", @(VKFieldPassword): @"Third-3"});
  CHECK(until(^{ return [passwordOf(a, @"Bank") isEqual: @"Third-3"]; }));

  /* The server goes away and comes back. Locking doesn't wait for it. */
  CHECK(run(@"stop") == 0);
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncWaiting); }));
  add(a, @{@(VKFieldTitle): @"Offline", @(VKFieldPassword): @"Fourth-4"});
  CHECK(until(^{ return [a.syncText isEqual: @"Offline, 1 change waiting"]; }));
  start = [NSDate date];
  [a lock];
  CHECK([start timeIntervalSinceNow] > -0.5);
  CHECK(await(^(VKDone k) { [a unlockWithPassphrase: @"one" done: k]; }) == nil);
  CHECK(run(@"start") == 0);
  [a.mainServer syncNow];
  [b.mainServer syncNow];
  CHECK(until(^{ return [passwordOf(b, @"Offline") isEqual: @"Fourth-4"]; }));

  /* A recovery code, and the vault brought back from a copy with it. */
  CHECK(await(^(VKDone k) {
    [a addRecoveryCode: ^(NSString *s, NSError *why) { paper = s; k(why); }]; }) == nil);
  CHECK([a writeCopyTo: copy error: NULL]);
  CHECK(await(^(VKDone k) {
    [c restoreCopy: copy recoveryCode: paper passphrase: @"three" done: k]; }) == nil);
  SAME(c.syncText, @"On this " VK_HERE @" only");
  CHECK(await(^(VKDone k) {
    [c meetServer: address done: ^(NSString *p, NSError *why) { print = p; k(why); }]; }) == nil);
  SAME(print, @"");
  e = await(^(VKDone k) {
    [c.mainServer reconnectTo: address fingerprint: print recoveryCode: code done: k]; });
  CHECK(e != nil);
  CHECK(await(^(VKDone k) {
    [c.mainServer reconnectTo: address fingerprint: print recoveryCode: paper done: k]; }) == nil);
  CHECK(until(^{ return (BOOL)([a.devices count] == 4); }));

  /* The passphrase of the third is forgotten. The code opens it where it is. */
  [c lock];
  e = await(^(VKDone k) { [c recoverWithCode: code newPassphrase: @"new" done: k]; });
  SAME([e localizedDescription], @"That isn’t this vault’s recovery code.");
  CHECK(await(^(VKDone k) { [c recoverWithCode: paper newPassphrase: @"new" done: k]; }) == nil);
  SAME(passwordOf(c, @"Offline"), @"Fourth-4");
  CHECK(await(^(VKDone k) {
    [c.mainServer reconnectTo: address fingerprint: print recoveryCode: paper done: k]; }) == nil);
  CHECK(until(^{ return (BOOL)([a.devices count] == 5); }));
  [c lock];
  CHECK(await(^(VKDone k) { [c unlockWithPassphrase: @"three" done: k]; }) != nil);
  CHECK(await(^(VKDone k) { [c unlockWithPassphrase: @"new" done: k]; }) == nil);

  /* The server is put back to before a change. Nobody accepts it unasked. */
  CHECK(run(@"backup") == 0);
  CHECK([a setText: @"Fifth-5" forField: VKFieldPassword ofKey: [a.rows[0] key] error: NULL]);
  CHECK(until(^{ return [passwordOf(b, [a.rows[0] title]) isEqual: @"Fifth-5"]; }));
  CHECK(run(@"restore") == 0);
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncRestored); }));
  CHECK([a.syncProblem hasPrefix: @"The server has 1 fewer changes than before."]);
  [a.mainServer confirmRestored];
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncDone); }));
  CHECK(until(^{ return (BOOL)(b.syncState == VKSyncDone); }));
  SAME(passwordOf(b, [a.rows[0] title]), @"Fifth-5");

  /* A removed computer hears so. */
  for (VKDevice *d in a.devices)
    if (!d.isRecoveryCode && ![d.key isEqual: [a.devices[0] key]])
      {
        e = await(^(VKDone k) { [a.mainServer removeDevice: d.key done: k]; });
        CHECK(e == nil);
      }
  CHECK(until(^{ return (BOOL)(b.syncState == VKSyncStopped && c.syncState == VKSyncStopped); }));
  CHECK([b.syncProblem length] > 0 && [b.rows count] == [a.rows count]);
  SAME(passwordOf(b, @"Mail"), @"Second-2");
  [a lock];
  [b lock];
  [c lock];
  CHECK(until(^{ return (BOOL)!a.isUnlocked; }));
}

static NSString *
said(NSString *command)
{
  FILE *f = popen([command UTF8String], "r");
  NSMutableData *all = [NSMutableData data];
  char some[256];
  size_t n;

  while (f != NULL && (n = fread(some, 1, sizeof some, f)) > 0)
    [all appendBytes: some length: n];
  if (f != NULL)
    pclose(f);
  return [[[NSString alloc] initWithData: all encoding: NSUTF8StringEncoding]
    stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static VKServer *
serverNamed(VKVault *v, NSString *title)
{
  for (VKServer *s in v.servers)
    if ([s.title isEqual: title])
      return s;
  return nil;
}

/* One person with two servers, on two computers. */
static void
withServers(NSString *dir, NSString *tool)
{
  NSDictionary *env = [[NSProcessInfo processInfo] environment];
  NSString *home = [env[@"VAULT_TEST_ADMIN"] stringByAppendingString: @" invite"];
  NSString *work = [env[@"VAULT_TEST_ADMIN2"] stringByAppendingString: @" invite"];
  NSString *path = [dir stringByAppendingPathComponent: @"two.db"];
  VKVault *a = [[VKVault alloc] initWithPath: path vaultTool: tool];
  VKVault *b = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"two-b.db"]
                                   vaultTool: tool];
  __block NSString *homeCode = nil, *workCode = nil, *shown = nil;
  __block VKAsking *asking = nil;
  __block BOOL ended = NO;
  NSString *used, *bank, *mail, *copy = [dir stringByAppendingPathComponent: @"two.vaultcopy"];
  NSError *e = nil;
  VKDraft *d;
  VKServer *w;

  CHECK(await(^(VKDone k) { [a createWithPassphrase: @"invented" done: k]; }) == nil);
  bank = add(a, @{@(VKFieldTitle): @"Bank", @(VKFieldPassword): @"b1"});
  CHECK([a.servers count] == 1 && a.mainServer.isMain);
  SAME(a.mainServer.title, @"This " VK_HERE);
  CHECK(await(^(VKDone k) { [a joinWithInvitation: said(home) done: k]; }) == nil);
  used = said(work);
  e = await(^(VKDone k) { [a joinWithInvitation: used as: @" " done: k]; });
  SAME([e localizedDescription], @"Give it a name of up to 80 letters, such as Work.");
  CHECK(await(^(VKDone k) { [a joinWithInvitation: used as: @"Work" done: k]; }) == nil);
  e = await(^(VKDone k) { [a joinWithInvitation: used as: @"Third" done: k]; });
  CHECK(e != nil && [a.servers count] == 2);
  e = await(^(VKDone k) { [a joinWithInvitation: used as: @"work" done: k]; });
  SAME([e localizedDescription], @"You call another server that. Give it a different name.");
  w = serverNamed(a, @"Work");
  CHECK(w != nil && until(^{ return (BOOL)(w.state == VKSyncDone); }));
  CHECK(![w.personCode isEqual: a.mainServer.personCode]);
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncDone); }));

  /* One list. The server is a word under those that aren't on the main one. */
  d = [a startDraft];
  [d setText: @"Mail" forField: VKFieldTitle];
  [d setText: @"m1" forField: VKFieldPassword];
  for (VKVaultInfo *v in a.vaults)
    if ([v.serverKey isEqual: w.key])
      d.vaultKey = v.key;
  mail = [a saveDraft: NULL];
  SAME(titles(a), @"Bank,Mail");
  SAME([a subtitleOf: [a rowForKey: mail]], @"Work");
  SAME([a subtitleOf: [a rowForKey: bank]], @"");
  SAME([[a.vaults valueForKey: @"name"] componentsJoinedByString: @","], @"Private,Work");
  CHECK([a makeVault: @"Team" on: w error: NULL] != nil);
  SAME([[a.vaults valueForKey: @"name"] componentsJoinedByString: @","], @"Private,Work,Work · Team");

  /* Moving there, and one Undo for both. */
  CHECK((used = [a moveKey: bank toVault: [a.vaults[1] key] error: NULL]) != nil);
  SAME(a.message, @"Moved Bank to Work.");
  CHECK([a messageHasUndo] && ![used isEqual: bank]);
  SAME([a subtitleOf: [a rowForKey: used]], @"Work");
  SAME([a undo: NULL], bank);
  SAME(titles(a), @"Bank,Mail");
  SAME([a subtitleOf: [a rowForKey: bank]], @"");
  SAME(passwordOf(a, @"Bank"), @"b1");

  /* One passphrase, and a saved copy of each. */
  CHECK([a writeCopyTo: copy error: NULL]);
  CHECK([[NSFileManager defaultManager] fileExistsAtPath:
    [dir stringByAppendingPathComponent: @"two Work.vaultcopy"]]);
  CHECK(await(^(VKDone k) {
    [a addRecoveryCode: ^(NSString *c, NSError *why) { homeCode = c; k(why); }]; }) == nil);
  CHECK(await(^(VKDone k) {
    [w addRecoveryCode: ^(NSString *c, NSError *why) { workCode = c; k(why); }]; }) == nil);
  CHECK(until(^{ return (BOOL)(w.state == VKSyncDone && a.syncState == VKSyncDone); }));
  [a lock];
  CHECK([a.servers count] == 0);
  CHECK(await(^(VKDone k) { [a unlockWithPassphrase: @"invented" done: k]; }) == nil);
  SAME(titles(a), @"Bank,Mail");
  w = serverNamed(a, @"Work");
  CHECK(until(^{ return (BOOL)(w.state == VKSyncDone && a.syncState == VKSyncDone); }));
  SAME(a.reminder, @"Synced");

  /* Another computer hears of the second one, and pairs with it too. */
  CHECK(await(^(VKDone k) {
    [b recoverFromServer: env[@"VAULT_TEST_ADDRESS"] fingerprint: @"" recoveryCode: homeCode
              passphrase: @"other" open: ^(NSString *u) { (void)u; } done: k]; }) == nil);
  SAME(titles(b), @"Bank");
  CHECK([b.servers count] == 2 && [b.servers[1] isElsewhere]);
  SAME([b.servers[1] title], @"Work");
  SAME([b.servers[1] address], env[@"VAULT_TEST_ADDRESS2"]);
  [b pairWithServer: [b.servers[1] address] as: @"Work" showCode: ^(NSString *c) { shown = c; }
               done: ^(NSError *why) { CHECK(why == nil); ended = YES; }];
  CHECK(until(^{ return (BOOL)(shown != nil); }));
  CHECK(await(^(VKDone k) {
    [w findComputerWithCode: shown done: ^(VKAsking *c, NSError *why) { asking = c; k(why); }]; }) == nil);
  CHECK(await(^(VKDone k) { [w letIn: asking done: k]; }) == nil);
  CHECK(until(^{ return ended; }));
  SAME(titles(b), @"Bank,Mail");
  CHECK([b.servers count] == 2 && ![b.servers[1] isElsewhere]);
  CHECK([[b.servers[1] devices] count] == 3);

  /* What changes in one place arrives from both. */
  CHECK([a setText: @"m2" forField: VKFieldPassword ofKey: mail error: NULL]);
  CHECK(until(^{ return [passwordOf(b, @"Mail") isEqual: @"m2"]; }));

  /* Leaving it, and coming back with the recovery code. */
  CHECK([serverNamed(b, @"Work") loss] == VKLossNone);
  CHECK([b removeServer: serverNamed(b, @"Work").key error: NULL]);
  SAME(b.message, @"“Work” is off this " VK_HERE @".");
  SAME(titles(b), @"Bank");
  CHECK([b.servers[1] isElsewhere]);
  e = await(^(VKDone k) {
    [b recoverFromServer: env[@"VAULT_TEST_ADDRESS2"] fingerprint: @"" recoveryCode: homeCode
                      as: @"Office" open: ^(NSString *u) { (void)u; } done: k]; });
  CHECK([e code] != 0 && [b.servers count] == 2);
  CHECK(await(^(VKDone k) {
    [b recoverFromServer: env[@"VAULT_TEST_ADDRESS2"] fingerprint: @"" recoveryCode: workCode
                      as: @"Office" open: ^(NSString *u) { (void)u; } done: k]; }) == nil);
  SAME(titles(b), @"Bank,Mail");
  CHECK([b callServer: serverNamed(b, @"Office").key name: @"Work" error: NULL]);
  CHECK(![b callServer: b.mainServer.key name: @"work" error: &e]);
  CHECK([b callServer: b.mainServer.key name: @"Home" error: NULL]);
  SAME([b.servers[0] title], @"Home");

  /* Locking while one is being added leaves nothing half done. */
  ended = NO;
  shown = nil;
  [b pairWithServer: env[@"VAULT_TEST_ADDRESS2"] as: @"Third" showCode: ^(NSString *c) { shown = c; }
               done: ^(NSError *why) { CHECK(why != nil); ended = YES; }];
  CHECK(until(^{ return (BOOL)(shown != nil); }));
  [b lock];
  CHECK(until(^{ return ended; }));
  CHECK(await(^(VKDone k) { [b unlockWithPassphrase: @"other" done: k]; }) == nil);
  CHECK([b.servers count] == 2);
  [a lock];
  [b lock];
}

/* Two people, a vault they share, and one of them removed. */
static void
withPeople(NSString *dir, NSString *tool)
{
  NSDictionary *env = [[NSProcessInfo processInfo] environment];
  NSString *invite = [env[@"VAULT_TEST_ADMIN"] stringByAppendingString: @" invite"];
  VKVault *ann = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"ann.db"]
                                     vaultTool: tool];
  VKVault *tom = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"tom.db"]
                                     vaultTool: tool];
  NSString *team, *bank, *tomCode;
  __block NSString *page = nil;
  __block NSArray *rows = nil;
  __block BOOL ended = NO;
  NSError *e = nil;
  VKDraft *d;
  VKVaultInfo *v;

  for (VKVault *w in @[ann, tom])
    CHECK(await(^(VKDone k) { [w createWithPassphrase: @"p" done: k]; }) == nil);
  CHECK([ann.vaults count] == 1 && [ann.vaults[0] isPrivate] && ![ann.vaults[0] recoveryWasUsed]);
  SAME([ann.vaults[0] name], @"Private");
  bank = add(ann, @{@(VKFieldTitle): @"Bank", @(VKFieldPassword): @"b1"});

  /* A vault to share. Two can't have one name. */
  team = [ann makeVault: @" Team " on: ann.mainServer error: &e];
  CHECK(team != nil && [ann.vaults count] == 2);
  SAME([ann vaultForKey: team].name, @"Team");
  CHECK([ann makeVault: @"TEAM" on: ann.mainServer error: &e] == nil);
  SAME([e localizedDescription], @"There’s already a vault with that name.");
  CHECK([ann makeVault: @" " on: ann.mainServer error: &e] == nil);
  SAME([e localizedDescription], @"Give it a name of up to 80 letters.");
  tomCode = tom.personCode;
  /* Three of its corners are the same: a dark square's edge. */
  {
    NSData *q = VKSquares(tomCode);

    CHECK([q length] == 25 * 25 && memcmp([q bytes], "11111110", 8) == 0);
    CHECK(VKSquares([@"" stringByPaddingToLength: 9000 withString: @"x" startingAtIndex: 0]) == nil);
  }
  CHECK([tomCode length] == 24 && ![tomCode isEqual: ann.personCode]);
  e = await(^(VKDone k) {
    [ann letPerson: tomCode named: @"Tom" as: VKRoleMember intoVault: team done: k]; });
  CHECK([e code] == 20 && [[ann vaultForKey: team].people count] == 1);

  /* Drafts go where they're told, and remember it through a lock. */
  d = [ann startDraft];
  [d setText: @"Build" forField: VKFieldTitle];
  [d setText: @"s1" forField: VKFieldPassword];
  d.vaultKey = team;
  [ann lock];
  CHECK(await(^(VKDone k) { [ann unlockWithPassphrase: @"p" done: k]; }) == nil);
  SAME(ann.draft.vaultKey, team);
  CHECK([ann saveDraft: NULL] != nil);
  SAME(titles(ann), @"Bank,Build");
  SAME([ann.rows[1] vaultName], @"Team");
  SAME([ann.rows[0] vaultName], @"");
  ann.shownVault = team;
  SAME(titles(ann), @"Build");
  CHECK([ann vaultForKey: team].count == 1);
  ann.shownVault = nil;

  for (VKVault *w in @[ann, tom])
    {
      NSString *i = said(invite);

      CHECK(await(^(VKDone k) { [w joinWithInvitation: i done: k]; }) == nil);
      CHECK(until(^{ return (BOOL)(w.syncState == VKSyncDone); }));
    }

  /* Letting someone in. */
  e = await(^(VKDone k) {
    [ann letPerson: @"nonsense" named: @"Tom" as: VKRoleMember intoVault: team done: k]; });
  SAME([e localizedDescription], @"That isn’t a whole code. It has 20 letters and numbers.");
  e = await(^(VKDone k) {
    [ann letPerson: @"0000-0000-0000-0000-0000" named: @"Tom" as: VKRoleMember intoVault: team
              done: k]; });
  SAME([e localizedDescription], @"Nobody on this server has that code. Check it with them.");
  e = await(^(VKDone k) {
    [ann letPerson: ann.personCode named: @"Me" as: VKRoleMember intoVault: team done: k]; });
  SAME([e localizedDescription], @"That’s your own code. Ask them for theirs.");
  e = await(^(VKDone k) {
    [ann letPerson: tomCode named: @" " as: VKRoleMember intoVault: team done: k]; });
  CHECK(e != nil);
  CHECK(await(^(VKDone k) {
    [ann letPerson: tomCode named: @"Tom" as: VKRoleMember intoVault: team done: k]; }) == nil);
  v = [ann vaultForKey: team];
  SAME([[v.people valueForKey: @"name"] componentsJoinedByString: @","], @"You,Tom");
  CHECK(v.isOwner && [v.people[1] role] == VKRoleMember && v.recovery == nil);
  CHECK(until(^{ return [passwordOf(tom, @"Build") isEqual: @"s1"]; }));
  v = [tom vaultForKey: team];
  CHECK(!v.isOwner);
  SAME([v.people[1] name], @"Someone you haven’t named");
  CHECK([tom callPerson: [v.people[1] code] name: @"Ann" error: NULL]);
  SAME([[tom vaultForKey: team].people[1] name], @"Ann");
  e = await(^(VKDone k) { [tom renameVault: team to: @"Mine" done: k]; });
  SAME([e localizedDescription], @"Only an owner of the vault can do that.");
  CHECK(await(^(VKDone k) { [ann renameVault: team to: @"Crew" done: k]; }) == nil);
  CHECK(until(^{ return [[tom vaultForKey: team].name isEqual: @"Crew"]; }));
  SAME([tom.rows[0] vaultName], @"Crew");

  /* Moving something there. */
  bank = [ann moveKey: bank toVault: team error: NULL];
  CHECK(bank != nil && [[ann rowForKey: bank].vaultKey isEqual: team]);
  SAME(ann.message, @"Moved Bank to Crew.");
  CHECK(until(^{ return [passwordOf(tom, @"Bank") isEqual: @"b1"]; }));

  /* Who changed it, by the name they have here. */
  CHECK([tom setText: @"b1x" forField: VKFieldPassword ofKey: [tom.rows[0] key] error: NULL]);
  SAME([tom entryForKey: [tom.rows[0] key]].changedText, @"Changed today");
  CHECK(until(^{ return [passwordOf(ann, @"Bank") isEqual: @"b1x"]; }));
  SAME([ann entryForKey: bank].changedText, @"Changed today by Tom");
  SAME([ann subtitleOf: [ann rowForKey: bank]], @"Crew");
  ann.shownVault = team;
  SAME([ann subtitleOf: [ann rowForKey: bank]], @"");
  ann.shownVault = nil;

  /* Tom goes. What he saw stays listed until it's changed. */
  CHECK(await(^(VKDone k) {
    [ann removePerson: tomCode fromVault: team
                 done: ^(NSArray *r, NSError *why) { rows = r; k(why); }]; }) == nil);
  SAME([[rows valueForKey: @"title"] componentsJoinedByString: @","], @"Bank,Build");
  CHECK([[ann vaultForKey: team].people count] == 1);
  CHECK([ann setText: @"b2" forField: VKFieldPassword ofKey: bank error: NULL]);
  CHECK(await(^(VKDone k) {
    [ann findSeen: ^(NSArray *r, NSError *why) { rows = r; k(why); }]; }) == nil);
  SAME([[rows valueForKey: @"title"] componentsJoinedByString: @","], @"Build");
  CHECK(await(^(VKDone k) {
    [ann checkHealth: ^(NSArray *r, NSError *why) { rows = r; k(why); }]; }) == nil);
  for (VKRisk *r in rows)
    CHECK(r.seen == [r.row.title isEqual: @"Build"]);
  CHECK([ann forgetSeen: [(VKRisk *)rows[1] row].key error: NULL]);
  CHECK(until(^{ return [tom vaultForKey: team].hasLeft; }));
  SAME(passwordOf(tom, @"Bank"), @"b1x");

  /* The company makes pieces of a key, Ann's vault allows it, and two of them
   * let Tom in again. */
  {
    __block VKCompany *c = nil;
    NSString *i = said(invite), *one, *three, *code;
    VKServer *at = ann.mainServer;
    void (^start)(NSString *, NSInteger, VKDone) = ^(NSString *with, NSInteger n, VKDone k) {
      [at startCompanyWithInvitation: with pieces: n
                                done: ^(VKCompany *made, NSError *why) { c = made; k(why); }]; };
    void (^whole)(NSString *, NSString *, NSString *, VKDone) =
      ^(NSString *w, NSString *a, NSString *b, VKDone k) {
      [at openCompanyWithCode: w piece: a piece: b
                         done: ^(VKCompany *made, NSError *why) { c = made; k(why); }]; };

    e = await(^(VKDone k) { start(@"hello", 3, k); });
    CHECK([[e localizedDescription] hasPrefix: @"That isn’t an invitation."] && c == nil);
    e = await(^(VKDone k) { start([i stringByReplacingOccurrencesOfString: @"://localhost"
      withString: @"://127.0.0.1"], 3, k); });
    SAME([e localizedDescription], @"That invitation is for another server.");
    e = await(^(VKDone k) { start(i, 1, k); });
    SAME([e localizedDescription], @"There can be from 2 to 16 pieces.");
    CHECK(await(^(VKDone k) { start(i, 3, k); }) == nil);
    CHECK(c.pieceCount == 3 && [c.people count] == 0 && [c.code length] == 24);
    code = c.code;
    one = [c pieceAtIndex: 0];
    three = [c pieceAtIndex: 2];
    CHECK([VKCompany isPiece: one] && ![one isEqual: three] && ![VKCompany isPiece: code]);
    SAME([c pieceAtIndex: 3], @"");
    e = await(^(VKDone k) { start(i, 3, k); });
    SAME([e localizedDescription], @"That invitation has been used or has expired. Ask for a new one.");

    /* No vault allows it yet. */
    CHECK(await(^(VKDone k) { whole(code, one, three, k); }) == nil);
    CHECK(c.pieceCount == 0 && [c.people count] == 0);
    e = await(^(VKDone k) { whole(code, one, one, k); });
    CHECK([[e localizedDescription] hasPrefix: @"Those pieces don’t belong together"] && c == nil);
    e = await(^(VKDone k) { whole(code, one, [three substringFromIndex: 1], k); });
    SAME([e localizedDescription], @"The second piece isn’t whole. Check it for a mistake.");
    e = await(^(VKDone k) { whole(ann.personCode, one, three, k); });
    CHECK(e != nil && c == nil);

    CHECK(await(^(VKDone k) {
      [ann letPerson: code named: @"Company" as: VKRoleRecovery intoVault: team done: k]; }) == nil);
    CHECK([ann vaultForKey: team].recovery != nil && [[ann vaultForKey: team].people count] == 1);
    CHECK(await(^(VKDone k) { whole(code, one, three, k); }) == nil);
    SAME([[c.people valueForKey: @"code"] componentsJoinedByString: @","], ann.personCode);
    SAME([[c vaultsOf: c.people[0]][0] name], @"Crew");
    e = await(^(VKDone k) {
      [at company: c letPerson: @"no" intoVaults: [c vaultsOf: c.people[0]] done: k]; });
    SAME([e localizedDescription], @"That isn’t a whole code. It has 20 letters and numbers.");
    e = await(^(VKDone k) {
      [at company: c letPerson: code intoVaults: [c vaultsOf: c.people[0]] done: k]; });
    SAME([e localizedDescription], @"That’s the code on the pieces. Ask the person for their own.");
    CHECK(await(^(VKDone k) {
      [at company: c letPerson: tomCode intoVaults: [c vaultsOf: c.people[0]] done: k]; }) == nil);
    c = nil;
    CHECK(until(^{ return (BOOL)(![tom vaultForKey: team].hasLeft && [tom vaultForKey: team].isOwner); }));
    CHECK(until(^{ return [ann vaultForKey: team].recoveryWasUsed; }));
    CHECK([[ann vaultForKey: team].people[1] wasRecovered]);
    CHECK([ann knowWhyRecoveryWasUsedIn: team error: NULL] && ![ann vaultForKey: team].recoveryWasUsed);
  }

  /* A sign-in that nobody finishes, stopped by hand and by locking. */
  [tom lock];
  [[NSFileManager defaultManager] removeItemAtPath: tom.path error: NULL];
  CHECK(await(^(VKDone k) { [tom createWithPassphrase: @"p" done: k]; }) == nil);
  for (int locks = 0; locks < 2; locks++)
    {
      ended = NO;
      [tom.mainServer signInTo: env[@"VAULT_TEST_ADDRESS"] fingerprint: @""
               open: ^(NSString *url) { page = url; }
               done: ^(NSError *why) {
        ended = YES;
        SAME([why localizedDescription], @"Nobody signed in in time. Nothing was changed.");
      }];
      CHECK([page hasPrefix: [env[@"VAULT_TEST_ADDRESS"]
        stringByAppendingString: @"/v1/sign-in?challenge="]]);
      CHECK(tom.isSigningIn && !tom.isWorking);
      if (locks)
        [tom lock];
      else
        [tom stopSignIn];
      CHECK(until(^{ return ended; }));
      CHECK(!tom.isSigningIn && tom.serverAddress == nil);
    }

  /* Tom's computer is gone, and he has only the paper. */
  {
    NSString *i = said(invite), *at = env[@"VAULT_TEST_ADDRESS"];
    __block NSString *paper = nil;
    __block NSString *print = nil;
    VKVault *back = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"back.db"]
                                        vaultTool: tool];

    CHECK(await(^(VKDone k) { [tom unlockWithPassphrase: @"p" done: k]; }) == nil);
    CHECK(await(^(VKDone k) { [tom joinWithInvitation: i done: k]; }) == nil);
    add(tom, @{@(VKFieldTitle): @"Boat", @(VKFieldPassword): @"b9"});
    CHECK(await(^(VKDone k) {
      [tom addRecoveryCode: ^(NSString *c, NSError *why) { paper = c; k(why); }]; }) == nil);
    [tom.mainServer syncNow];
    CHECK(until(^{ return (BOOL)(tom.syncState == VKSyncDone); }));
    [tom lock];
    CHECK(await(^(VKDone k) {
      [back meetServer: at done: ^(NSString *f, NSError *why) { print = f; k(why); }]; }) == nil);
    SAME(print, @"");
    e = await(^(VKDone k) {
      [back recoverFromServer: at fingerprint: print recoveryCode: @"AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA"
                   passphrase: @"q" open: ^(NSString *u) { (void)u; } done: k]; });
    SAME([e localizedDescription],
         @"The server doesn’t know that recovery code. Check it, and the address.");
    CHECK(![back exists]);
    CHECK(await(^(VKDone k) {
      [back recoverFromServer: at fingerprint: print recoveryCode: paper passphrase: @"q"
                         open: ^(NSString *u) { (void)u; } done: k];
    }) == nil);
    SAME(passwordOf(back, @"Boat"), @"b9");
    CHECK([[back devices] count] == 3);
    [back lock];
  }
  [ann lock];
}

/* With a software TPM: VaultKit/Tests/tpm.sh. */
static void
withPIN(NSString *dir, NSString *tool)
{
  NSString *file = [dir stringByAppendingPathComponent: @"pin.db"];
  VKVault *v = [[VKVault alloc] initWithPath: file vaultTool: tool];
  __block NSInteger code = -1;
  VKDone told = ^(NSError *e) { code = [e code]; };

#define WAIT() CHECK(until(^{ return (BOOL)(code != -1); }))
  [v createWithPassphrase: @"invented passphrase" done: told]; WAIT();
  CHECK([v canHavePIN] && ![v hasPIN]);
  code = -1; [v choosePIN: @"275916" passphrase: @"not it" done: told]; WAIT();
  CHECK(code == VAULT_WRONG_KEY && ![v hasPIN]);
  code = -1; [v choosePIN: @"2759" passphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(code == VAULT_TOO_SHORT && ![v hasPIN]);
  code = -1; [v choosePIN: @"275916" passphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(code == 0 && [v hasPIN]);
  [v lock];
  CHECK([v takesPIN]);
  code = -1; [v unlockWithPIN: @"275917" done: told]; WAIT();
  CHECK(code == VAULT_WRONG_KEY && ![v isUnlocked] && [v takesPIN]);
  code = -1; [v unlockWithPIN: @"275916" done: told]; WAIT();
  CHECK(code == 0 && [v isUnlocked] && [v hasPIN]);
  CHECK([v removePIN: NULL] && ![v hasPIN]);
  [v lock];
  CHECK(![v takesPIN]);
  code = -1; [v unlockWithPassphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(code == 0 && ![v hasPIN]);
  [v lock];
#undef WAIT
}

/* With the stand-in for Windows Hello: a core built with
 * `--features vault-ffi/hello-stand-in`. */
static void
withHello(NSString *dir, NSString *tool)
{
  NSString *file = [dir stringByAppendingPathComponent: @"hello.db"];
  VKVault *v = [[VKVault alloc] initWithPath: file vaultTool: tool], *other;
  __block NSInteger code = -1;
  VKDone told = ^(NSError *e) { code = [e code]; };

#define WAIT() CHECK(until(^{ return (BOOL)(code != -1); }))
  [v createWithPassphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(until(^{ return [v canUseHello]; }) && ![v isHeld]);
  code = -1; [v keepForHelloWithPassphrase: @"not it" done: told]; WAIT();
  CHECK(code == VAULT_WRONG_KEY && ![v isHeld]);
  code = -1; [v keepForHelloWithPassphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(code == 0 && [v isHeld] && ![v takesHello]);
  [v lock];
  CHECK([v takesHello]);
  setenv("VAULT_HELLO_SAYS_NO", "1", 1);
  code = -1; [v unlockWithHello: told]; WAIT();
  CHECK(code == VAULT_SAID_NO && ![v isUnlocked] && [v takesHello]);
  unsetenv("VAULT_HELLO_SAYS_NO");
  code = -1; [v unlockWithHello: told]; WAIT();
  CHECK(code == 0 && [v isUnlocked]);
  [v lock];
  /* The app was started again: the setting is still on, but nothing opens it. */
  other = [[VKVault alloc] initWithPath: file vaultTool: tool];
  CHECK(![other takesHello]);
  code = -1; [other unlockWithPassphrase: @"invented passphrase" done: told]; WAIT();
  CHECK(code == 0 && [other isHeld]);
  code = -1; [other keepForHelloWithPassphrase: @"invented passphrase" done: told]; WAIT();
  [other lock];
  /* And what the first one kept is of no use any more. */
  code = -1; [v unlockWithHello: told]; WAIT();
  CHECK(code == VAULT_WRONG_KEY && ![v isUnlocked]);
  code = -1; [other unlockWithHello: told]; WAIT();
  CHECK(code == 0 && [other stopUsingHello: NULL] && ![other isHeld]);
  [other lock];
  CHECK(![other takesHello]);
#undef WAIT
}

/* What a small server (core/sync/examples/small-server.rs) says to this. */
static NSString *
lab(NSString *address, NSString *what)
{
  NSString *cmd = [NSString stringWithFormat: @"curl -sf '%@/lab/%@'", address, what];
  NSMutableData *d = [NSMutableData data];
  char some[512];
  size_t n;
  FILE *f = popen([cmd UTF8String], "r");

  while (f != NULL && (n = fread(some, 1, sizeof some, f)) > 0)
    [d appendBytes: some length: n];
  CHECK(f != NULL && pclose(f) == 0);
  return [[NSString alloc] initWithData: d encoding: NSUTF8StringEncoding];
}

/* One password goes to a page on somebody's computer. */
static void
withPages(NSString *dir, NSString *tool)
{
  NSArray *at = [[[[NSProcessInfo processInfo] environment] objectForKey: @"VAULT_TEST_SMALL"]
    componentsSeparatedByString: @" "];
  VKVault *v = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"send.db"] vaultTool: tool];
  __block VKServer *on = nil;
  __block VKWaitingPage *page = nil;
  __block NSString *address = nil;
  NSString *mail, *note, *work;
  NSArray *shown;
  NSError *e;
  NSError *(^look)(NSString *) = ^(NSString *code) {
    return await(^(VKDone k) {
      [v findPageWithCode: code done: ^(VKServer *s, VKWaitingPage *p, NSError *why) { on = s; page = p; k(why); }]; });
  };

  CHECK(await(^(VKDone k) { [v createWithPassphrase: @"one" done: k]; }) == nil);
  mail = add(v, @{@(VKFieldTitle): @"Mail", @(VKFieldUsername): @"anna", @(VKFieldPassword): @"First-1"});
  note = add(v, @{@(VKFieldTitle): @"Nothing", @(VKFieldPassword): @""});
  CHECK([v serverOfKey: mail] == nil);
  SAME([look(@"x") localizedDescription], @"Sending needs a server, and this vault has none.");
  CHECK(await(^(VKDone k) { [v joinWithInvitation: lab(at[0], @"invitation") done: k]; }) == nil);
  CHECK([v serverOfKey: mail] == v.mainServer);
  CHECK(await(^(VKDone k) {
    [v.mainServer findPage: ^(NSString *s, NSError *why) { address = s; k(why); }]; }) == nil);
  SAME(address, [at[0] stringByAppendingString: @"/get"]);

  CHECK([[look(@"https://example.org/") localizedDescription] hasPrefix: @"That isn’t the code"]);
  shown = [lab(at[0], @"page") componentsSeparatedByString: @"\n"];
  CHECK(look(shown[0]) == nil && on == v.mainServer);
  SAME(page.words, shown[1]);
  SAME(page.address, address);
  e = await(^(VKDone k) { [on send: note toPage: page done: k]; });
  SAME([e localizedDescription], @"There’s no password in it to send.");
  CHECK(await(^(VKDone k) { [on send: mail toPage: page done: k]; }) == nil);
  SAME(lab(at[0], @"shown"), @"anna\nFirst-1");
  CHECK([[look(shown[0]) localizedDescription] hasPrefix: @"That code has been used"]);

  SAME([[[v rowsToSendThrough: v.mainServer matching: @"MAI"] valueForKey: @"title"] componentsJoinedByString: @","], @"Mail");
  CHECK([[v rowsToSendThrough: v.mainServer matching: @""] count] == 2);

  /* The other server isn't this person's yet, and then it is. */
  shown = [lab(at[1], @"page") componentsSeparatedByString: @"\n"];
  CHECK([[look(shown[0]) localizedDescription] hasPrefix: @"That page isn’t on a server of yours"]);
  CHECK(await(^(VKDone k) { [v joinWithInvitation: lab(at[1], @"invitation") as: @"Work" done: k]; }) == nil);
  shown = [lab(at[1], @"page") componentsSeparatedByString: @"\n"];
  CHECK(look(shown[0]) == nil && on != nil && on != v.mainServer);
  /* Nor does it matter that the first one is out of order. */
  (void)lab(at[0], @"sick");
  CHECK(look(shown[0]) == nil && on != nil && on != v.mainServer);
  (void)lab(at[0], @"well");
  /* A password isn't sent through a server that it isn't on. */
  CHECK(await(^(VKDone k) { [on send: mail toPage: page done: k]; }) != nil);
  for (VKVaultInfo *i in v.vaults)
    if ([i.serverKey isEqual: on.key])
      {
        work = [v moveKey: mail toVault: i.key error: NULL];
        CHECK([v serverOfKey: work] == on && [[v rowsToSendThrough: on matching: @""] count] == 1);
        CHECK(await(^(VKDone k) { [on send: work toPage: page done: k]; }) == nil);
        SAME(lab(at[1], @"shown"), @"anna\nFirst-1");
      }
  CHECK(work != nil);
  [v lock];
}

int
main(int argc, char **argv)
{
  @autoreleasepool
    {
      NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [[NSProcessInfo processInfo] globallyUniqueString]];
      NSString *path = [dir stringByAppendingPathComponent: @"new folder/v.db"];
      NSString *tool = argc > 1 ? [NSString stringWithUTF8String: argv[1]] : @"/none";
      NSString *pass = @"invented passphrase", *mail, *cafe, *made;
      VKVault *v = [[VKVault alloc] initWithPath: path vaultTool: tool];
      NSError *e = nil;
      NSDate *now = [NSDate date];
      VKDraft *d;

      SAME(VKAgo([now timeIntervalSince1970], now), @"today");
      SAME(VKAgo([now timeIntervalSince1970] - 86400, now), @"yesterday");
      SAME(VKAgo([now timeIntervalSince1970] - 201 * 86400.0, now), @"201 days ago");
      SAME(VKAgo([now timeIntervalSince1970] - 1500 * 86400.0, now), @"4 years ago");

      CHECK(!v.exists && !v.isUnlocked);
      CHECK(await(^(VKDone k) { [v createWithPassphrase: pass done: k]; }) == nil);
      CHECK(v.exists && v.isUnlocked && v.count == 0);
      SAME(v.reminder, @"No recovery code yet");

      /* A card's month has to be one. */
      d = [v startDraft];
      [v setDraftKind: VKKindCard];
      [d setText: @"Card" forField: VKFieldTitle];
      for (NSString *bad in @[@"13/27", @"00/27", @"2027-13", @"9 / 27 "])
        {
          [d setText: bad forField: VKFieldCardExpiry];
          if (![bad hasPrefix: @"9"])
            CHECK([v saveDraft: &e] == nil && [[e localizedDescription] hasPrefix: @"That isn’t a month."]);
        }
      {
        NSString *card = [v saveDraft: &e];

        CHECK(card != nil);
        CHECK(![v setText: @"31/12" forField: VKFieldCardExpiry ofKey: card error: &e]);
        CHECK([v setText: @"2029-09" forField: VKFieldCardExpiry ofKey: card error: &e]);
        CHECK([v setText: @"never" forField: VKFieldCardExpiry ofKey: card error: &e]);
        CHECK([v setText: @"" forField: VKFieldCardExpiry ofKey: card error: &e]);
        CHECK([v deleteKey: card error: &e]);
        [v purgeKey: card error: &e];
      }

      /* A draft stays until it's saved or discarded. */
      d = [v startDraft];
      made = [d textForField: VKFieldPassword];
      CHECK([[made componentsSeparatedByString: @"-"] count] == 5 && !d.isTouched);
      CHECK([v saveDraft: &e] == nil && e != nil);
      SAME(titles(v), @"New password");
      [d setText: @"half done" forField: VKFieldTitle];
      CHECK(d.isTouched && [v startDraft] == d);
      [v lock];
      CHECK(!v.isUnlocked && [v.rows count] == 0 && v.draft == nil);
      e = await(^(VKDone k) { [v unlockWithPassphrase: @"wrong" done: k]; });
      SAME([e localizedDescription], @"That isn’t the right passphrase.");
      /* The computer locks while it's being unlocked. */
      e = await(^(VKDone k) { [v unlockWithPassphrase: pass done: k]; [v lock]; });
      CHECK(e != nil && !v.isUnlocked);
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: pass done: k]; }) == nil);
      SAME([v.draft textForField: VKFieldTitle], @"half done");
      SAME([v.draft textForField: VKFieldPassword], made);
      [v discardDraft];
      CHECK(v.draft == nil && [v.rows count] == 0);

      /* A new password that was typed or copied waits, with a draft or without. */
      {
        NSString *k = add(v, @{@(VKFieldTitle): @"Waits", @(VKFieldPassword): @"the old one"});

        [v keepWaitingPassword: @"the new one" forKey: k];
        SAME([v waitingPasswordForKey: k], @"the new one");
        SAME([[v entryForKey: k] textForField: VKFieldPassword], @"the old one");
        [v lock];
        CHECK([v waitingPasswordForKey: k] == nil);
        CHECK(await(^(VKDone r) { [v unlockWithPassphrase: pass done: r]; }) == nil);
        CHECK(v.draft == nil);
        SAME([v waitingPasswordForKey: k], @"the new one");
        SAME(v.message, @"The new password for Waits isn’t in use yet.");
        [[v startDraft] setText: @"beside it" forField: VKFieldTitle];
        [v lock];
        CHECK(await(^(VKDone r) { [v unlockWithPassphrase: pass done: r]; }) == nil);
        SAME([v.draft textForField: VKFieldTitle], @"beside it");
        [v discardDraft];
        SAME([v waitingPasswordForKey: k], @"the new one");
        CHECK([v setText: @"the new one" forField: VKFieldPassword ofKey: k error: &e]);
        CHECK([v waitingPasswordForKey: k] == nil);
        [v keepWaitingPassword: @"never mind" forKey: k];
        [v keepWaitingPassword: nil forKey: k];
        [v lock];
        CHECK(await(^(VKDone r) { [v unlockWithPassphrase: pass done: r]; }) == nil);
        CHECK([v waitingPasswordForKey: k] == nil && v.draft == nil);
        CHECK([v deleteKey: k error: &e]);
        CHECK([v purgeKey: k error: &e]);
      }

      /* Searching ignores case and accents, and titles that start with it lead. */
      mail = add(v, @{@(VKFieldTitle): @"Mail", @(VKFieldUsername): @"ada@example.com",
                      @(VKFieldSite): @"https://mail.example/, web.example"});
      cafe = add(v, @{@(VKFieldTitle): @"Café", @(VKFieldPassword): @"shared one"});
      add(v, @{@(VKFieldTitle): @"éclair", @(VKFieldPassword): @"shared one"});
      add(v, @{@(VKFieldTitle): @"A mailbox"});
      SAME(titles(v), @"A mailbox,Café,éclair,Mail");
      SAME(v.message, @"Added A mailbox.");
      v.search = @"MAIL";
      SAME(titles(v), @"Mail,A mailbox");
      v.search = @"cafe";
      SAME(titles(v), @"Café");
      v.search = @"ada web";
      SAME(titles(v), @"");
      v.search = @"ada exam";
      SAME(titles(v), @"Mail");
      v.search = @"";
      SAME([[v entryForKey: mail] textForField: VKFieldSite], @"mail.example, web.example");
      SAME([v entryForKey: mail].changedText, @"Changed today");
      SAME([[v titlesUsingPassword: @"shared one" except: cafe] componentsJoinedByString: @","],
           @"éclair");

#ifndef _WIN32   /* The stand-in is a shell script. */
      /* To OpenVault, through a stand-in for its vaultctl. */
      NSString *bin = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [[NSUUID UUID] UUIDString]], *vaultctl = [bin stringByAppendingPathComponent: @"vaultctl"];

      CHECK(!v.hasOpenVault);
      [[NSFileManager defaultManager] createDirectoryAtPath: bin withIntermediateDirectories: YES
                                                 attributes: nil error: NULL];
      CHECK([@"#!/bin/sh\nread -r x\n[ \"$2\" != no ] || { echo 'vaultctl: denied' >&2; exit 1; }\n"
        @"printf '%s %s' \"$*\" \"$x\" >\"$0.got\"\n" writeToFile: vaultctl atomically: NO
        encoding: NSUTF8StringEncoding error: NULL]);
      chmod([vaultctl fileSystemRepresentation], 0755);
      setenv("PATH", [[NSString stringWithFormat: @"%@:%s", bin, getenv("PATH")] UTF8String], 1);
      for (NSString *k in @[@"ADDR", @"NAME", @"CA", @"CERT", @"KEY"])
        setenv([[@"OPENVAULT_" stringByAppendingString: k] UTF8String], "x", 1);
      CHECK(v.hasOpenVault);
      made = [[v entryForKey: mail] textForField: VKFieldPassword];
      e = await(^(VKDone k) { [v sendKey: mail toOpenVaultAs: @"Bad name" done: k]; });
      CHECK([[e localizedDescription] hasPrefix: @"OpenVault’s names"]);
      e = await(^(VKDone k) { [v sendKey: mail toOpenVaultAs: @"no" done: k]; });
      CHECK([[e localizedDescription] hasSuffix: @": denied"]);
      CHECK(await(^(VKDone k) { [v sendKey: mail toOpenVaultAs: @"web/mail" done: k]; }) == nil);
      SAME(v.message, @"OpenVault has a copy of Mail as web/mail.");
      SAME([NSString stringWithContentsOfFile: [vaultctl stringByAppendingString: @".got"]
                                     encoding: NSUTF8StringEncoding error: NULL],
           [@"put web/mail " stringByAppendingString: made]);
      [[NSFileManager defaultManager] removeItemAtPath: bin error: NULL];
#endif

      /* Editing, history and undo. */
      made = [[v entryForKey: mail] textForField: VKFieldPassword];
      CHECK([v setText: @"typed" forField: VKFieldPassword ofKey: mail error: NULL]);
      SAME(v.message, @"Mail: password replaced.");
      SAME([(VKEarlier *)[v entryForKey: mail].earlier[0] when], @"Until today");
      SAME([[v entryForKey: mail] earlierPassword: 0], made);
      CHECK([[v entryForKey: mail].earlier count] == 1);
      SAME([v undo: NULL], mail);
      SAME([[v entryForKey: mail] textForField: VKFieldPassword], made);
      /* The one that's back isn't listed as an earlier one too. */
      {
        VKEntry *back = [v entryForKey: mail];

        CHECK([back.earlier count] == 1);
        SAME([back earlierPassword: [(VKEarlier *)back.earlier[0] index]], @"typed");
      }
      e = nil;
      CHECK(![v setText: @"  " forField: VKFieldTitle ofKey: mail error: &e] && e != nil);
      CHECK([v setText: @"Post" forField: VKFieldTitle ofKey: mail error: NULL]);
      SAME(titles(v), @"A mailbox,Café,éclair,Post");
      CHECK([v setText: @"Post" forField: VKFieldTitle ofKey: mail error: NULL]);
      SAME([v undo: NULL], mail);
      SAME(titles(v), @"A mailbox,Café,éclair,Mail");

      /* Deleting, bringing back, deleting forever. */
      CHECK([v deleteKey: cafe error: NULL] && v.count == 3);
      v.showsDeleted = YES;
      SAME(titles(v), @"Café");
      v.showsDeleted = NO;
      SAME([v undo: NULL], cafe);
      CHECK(v.count == 4);
      CHECK([v deleteKey: cafe error: NULL] && [v purgeKey: cafe error: NULL]);
      CHECK([v entryForKey: cafe] == nil && v.count == 3);
      while ([v canUndo])
        CHECK([v undo: NULL] != nil);
      CHECK([v entryForKey: cafe] == nil);

      /* Categories group the list once there is one. */
      add(v, @{@(VKFieldTitle): @"Zoo", @(VKFieldCategory): @"Fun"});
      add(v, @{@(VKFieldTitle): @"Bee"});
      CHECK(v.hasCategories);
      SAME([[v.rows lastObject] title], @"Zoo");

      /* Getting back in. */
      {
        NSString *copy = [dir stringByAppendingPathComponent: @"c.vaultcopy"];
        __block NSString *code = nil;
        VKVault *w = [[VKVault alloc] initWithPath:
          [dir stringByAppendingPathComponent: @"w.db"] vaultTool: tool];

        CHECK(await(^(VKDone k) {
          [v addRecoveryCode: ^(NSString *c, NSError *why) { code = c; k(why); }]; }) == nil);
        SAME(v.reminder, @"No saved copy yet");
        CHECK([v writeCopyTo: copy error: NULL] && ![v writeCopyTo: copy error: NULL]);
        SAME(v.reminder, @"");
        CHECK(await(^(VKDone k) {
          [w restoreCopy: copy recoveryCode: code passphrase: @"other" done: k]; }) == nil);
        CHECK(w.count == v.count);
      }

      /* Files. */
      {
        NSString *csv = [dir stringByAppendingPathComponent: @"in.csv"];

        [@"name,password,PIN\nShop,pw,12\n" writeToFile: csv atomically: YES
                                               encoding: NSUTF8StringEncoding error: NULL];
        CHECK(![VKVault fileNeedsPassword: csv]);
        for (int again = 0; again < 2; again++)
          [v importFile: csv password: @"" done: ^(VKReport *r, NSError *why) {
            CHECK(why == nil && r.added == 1 - again && r.already == again);
            CHECK([r.lines count] == 1);
          }];
        csv = [dir stringByAppendingPathComponent: @"out.kdbx"];
        CHECK([v exportKeePassTo: csv password: @"kp" error: NULL]);
        CHECK([VKVault fileNeedsPassword: csv]);
        [v importFile: csv password: @"wrong" done: ^(VKReport *r, NSError *why) {
          CHECK(r == nil);
          SAME([why localizedDescription], @"That password doesn’t open this file.");
        }];
      }

      /* Undo is offered beside its own change and nothing else. */
      CHECK([v setText: @"new notes" forField: VKFieldNotes ofKey: mail error: NULL]);
      CHECK([v messageHasUndo]);
      [v say: @"Something else."];
      CHECK(![v messageHasUndo] && [v canUndo]);
      CHECK([v undo: NULL] != nil && ![v messageHasUndo]);

      /* The clipboard, when there's a screen. */
      if (getenv("DISPLAY") != NULL)
        CHECK([v copyField: VKFieldPassword ofKey: mail error: NULL]);
      CHECK(![v copyField: VKFieldNotes ofKey: mail error: &e]);
      SAME([e localizedDescription], @"Mail has no notes to copy.");

      /* Advice. */
      CHECK([VKVault strengthOf: @"password"] == 0 && [VKVault strengthOf: [v generatePassword]] >= 3);
      {
        __block NSArray *all = nil;
        NSString *once = add(v, @{@(VKFieldTitle): @"Weak", @(VKFieldPassword): @"weak1"});
        NSString *pair = add(v, @{@(VKFieldTitle): @"Pair A", @(VKFieldPassword): @"Tall-Orange-Boat-River-18"});
        NSString *other = add(v, @{@(VKFieldTitle): @"Pair B", @(VKFieldPassword): @"Tall-Orange-Boat-River-18"});

        CHECK(await(^(VKDone k) {
          [v checkHealth: ^(NSArray *r, NSError *why) { all = r; k(why); }]; }) == nil);
        CHECK([[[all valueForKey: @"row"] valueForKey: @"key"] containsObject: once]);
        for (VKRisk *r in all)
          if ([r.row.key isEqual: once])
            {
              CHECK(r.weak && !r.reused && !r.old);
              SAME(r.why, @"Easy to guess.");
            }
          else if ([r.row.key isEqual: pair])
            SAME(r.why, @"Also used for Pair B.");
          else if ([r.row.key isEqual: other])
            SAME(r.why, @"Also used for Pair A.");
        CHECK([[[all valueForKey: @"row"] valueForKey: @"key"] containsObject: pair]);
        CHECK([v deleteKey: pair error: NULL] && [v deleteKey: other error: NULL]);
      }
      e = await(^(VKDone k) { [v changePassphrase: @"no" to: @"new one" done: k]; });
      SAME([e localizedDescription], @"That isn’t the right passphrase.");
      CHECK(await(^(VKDone k) { [v changePassphrase: pass to: @"new one" done: k]; }) == nil);
      CHECK([v rememberLockAfter: 900 error: NULL]);
      [v lock];
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: pass done: k]; }) != nil);
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: @"new one" done: k]; }) == nil);
      CHECK(v.lockAfter == 900);

      /* A key that the hardware holds, and filling passwords in with it. */
      d = [v startDraft];
      [d setText: @"Shop" forField: VKFieldTitle];
      [d setText: @"www.shop.co.uk" forField: VKFieldSite];
      [d setText: @"anna" forField: VKFieldUsername];
      made = [d textForField: VKFieldPassword];
      NSString *shop = [v saveDraft: NULL];
      CHECK(shop != nil && !v.isHeld);
      __block NSMutableData *key = nil;
      e = await(^(VKDone k) {
        [v holdKeyWithPassphrase: pass done: ^(NSMutableData *d, NSError *why) { key = d; k(why); }];
      });
      CHECK(key == nil && !v.isHeld);
      SAME([e localizedDescription], @"That isn’t the right passphrase.");
      CHECK(await(^(VKDone k) {
        [v holdKeyWithPassphrase: @"new one" done: ^(NSMutableData *d, NSError *why) { key = d; k(why); }];
      }) == nil);
      CHECK([key length] == 32 && v.isHeld && !v.takesHeldKey);
      [v lock];
      CHECK(v.takesHeldKey);
      CHECK(await(^(VKDone k) { [v unlockWithHeldKey: [NSMutableData data] done: k]; }) != nil);
      CHECK(await(^(VKDone k) { [v unlockWithHeldKey: [key mutableCopy] done: k]; }) == nil);
      CHECK([[v rowsForPage: @"https://pay.shop.co.uk/basket"] count] == 1);
      [v lock];

      VKVault *f = [[VKVault alloc] initWithPath: path vaultTool: @""];
      CHECK(await(^(VKDone k) { [f openToFillWithHeldKey: [key mutableCopy] done: k]; }) == nil);
      CHECK([[f rowsForPage: @"https://evil.co.uk/shop.co.uk"] count] == 0);
      CHECK([[f rowsForPage: @""] count] == 0);
      NSArray<VKRow *> *offered = [f rowsForPage: @"shop.co.uk"];
      CHECK([offered count] == 1);
      SAME([offered firstObject].key, shop);
      SAME([[f entryForKey: shop] textForField: VKFieldPassword], made);
      CHECK(![f deleteKey: shop error: NULL] && ![f letGoOfKey: NULL]);
      [f lock];
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: @"new one" done: k]; }) == nil);
      CHECK([v entryForKey: shop] != nil && v.isHeld);
      [v setSearch: @"nothing has this"];
      [v setShowsDeleted: YES];
      {
        NSString *two = @"otpauth://totp/Books:anna?secret=GEZDGNBVGY3TQOJQ\n"
          @"otpauth://hotp/Bank:anna?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1";
        NSString *bank = nil, *books = nil;
        __block VKReport *got = nil;
        NSInteger left = 0;

        [v setShowsDeleted: NO];
        [v setSearch: @""];
        CHECK([[v codesMatching: nil] count] == 0);
        [v importCodes: two done: ^(VKReport *r, NSError *why) { CHECK(why == nil); got = r; }];
        CHECK(got.added == 2 && [got.lines count] == 0);
        [v importCodes: two done: ^(VKReport *r, NSError *why) { CHECK(why == nil); got = r; }];
        CHECK(got.added == 0 && got.already == 2);
        [v importCodes: @"nothing" done: ^(VKReport *r, NSError *why) {
          CHECK(r == nil);
          SAME([why localizedDescription], @"There’s no one-time code in that.");
        }];
        CHECK([[v codesMatching: nil] count] == 2);
        for (VKCode *c in [v codesMatching: @"anna"])
          if ([c.row.title isEqual: @"Bank"])
            {
              bank = c.row.key;
              SAME(c.text, @"New code");
              CHECK(c.left == 0 && c.part == 0);
            }
          else
            {
              books = c.row.key;
              CHECK([c.text length] == 7 && c.left > 0 && c.left <= 30 && c.part > 0 && c.part <= 1);
            }
        CHECK([[v codesMatching: @"ann bank"] count] == 1);
        for (VKRow *r in [v loginsToSuggest])
          CHECK(r.hasPassword);
        CHECK([[v codeForKey: books left: &left lasts: NULL] length] == 6 && left > 0 && left <= 30);
        CHECK([[v entryForKey: bank] codeCounts] && ![[v entryForKey: books] codeCounts]);
        /* RFC 4226's own second and third. */
        SAME([v codeForKey: bank left: &left lasts: NULL], @"");
        CHECK(left == 0);
        /* Without a clipboard here, it's still shown. */
        (void)[v copyField: VKFieldOneTimeCode ofKey: bank error: NULL];
        SAME([v codeForKey: bank left: &left lasts: NULL], @"287082");
        (void)[v copyField: VKFieldOneTimeCode ofKey: bank error: NULL];
        SAME([v codeForKey: bank left: &left lasts: NULL], @"359152");
        [v setSearch: @"book"];
        CHECK([[v codesMatching: nil] count] == 1);
        CHECK([v deleteKey: bank error: NULL] && [v deleteKey: books error: NULL]);
        [v setSearch: @"nothing has this"];
        [v setShowsDeleted: YES];
      }
      CHECK([[v loginsToSuggest] count] > 0 && [[[v loginsToSuggest] firstObject].site length] > 0);
      [v setShowsDeleted: NO];
      [v setSearch: @""];
      CHECK([v letGoOfKey: NULL] && !v.isHeld);
      [v lock];
      e = await(^(VKDone k) { [v unlockWithHeldKey: [key mutableCopy] done: k]; });
      SAME([e localizedDescription], @"Type your passphrase this time.");
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: @"new one" done: k]; }) == nil);

      /* Locking by itself. */
      [v startDraft];
      [v.draft setText: @"kept" forField: VKFieldTitle];
      v.lockAfter = 30;
      [v userIsHere];
      [v tick];
      CHECK([v.reminder hasPrefix: @"Locks in "]);
      [v userIsHere];
      CHECK(![v.reminder hasPrefix: @"Locks"]);
      v.lockAfter = 0.01;
      [NSThread sleepForTimeInterval: 0.05];
      [v tick];
      CHECK(!v.isUnlocked);

      /* A guest's phone reads the network's name and password from a picture. */
      {
        VKVault *w = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"wifi.db"] vaultTool: tool];
        NSString *(^guest)(NSString *, NSString *, NSString *) = ^(NSString *name, NSString *password, NSString *how) {
          VKDraft *d = [w startDraft];

          [w setDraftKind: VKKindWiFi];
          d = [w draft];
          [d setText: @"Wi-Fi" forField: VKFieldTitle];
          [d setText: name forField: VKFieldNetwork];
          [d setText: password forField: VKFieldPassword];
          [d setText: how forField: VKFieldSecurity];
          return [w guestCodeOfKey: [w saveDraft: NULL]] ?: @"none";
        };

        CHECK(await(^(VKDone k) { [w createWithPassphrase: @"one" done: k]; }) == nil);
        SAME(guest(@"Lindenweg 4", @"seven-geese", @"WPA2"), @"WIFI:T:WPA;S:Lindenweg 4;P:seven-geese;;");
        SAME(guest(@"a;b\\c", @"x:y,\"z\"", @""), @"WIFI:T:WPA;S:a\\;b\\\\c;P:x\\:y\\,\\\"z\\\";;");
        SAME(guest(@"Café", @"old", @"wep"), @"WIFI:T:WEP;S:Café;P:old;;");
        SAME(guest(@"Open", @"", @""), @"WIFI:T:nopass;S:Open;;");
        SAME(guest(@"", @"x", @""), @"none");
        [w lock];
      }

      /* Korean syllables come apart into three letters each, so what's kept to
         search in is longer than the name. */
      {
        VKVault *w = [[VKVault alloc] initWithPath: [dir stringByAppendingPathComponent: @"korean.db"] vaultTool: tool];
        NSString *many = [@"" stringByPaddingToLength: 203 withString: @"각" startingAtIndex: 0];

        CHECK(await(^(VKDone k) { [w createWithPassphrase: @"one" done: k]; }) == nil);
        add(w, @{ @(VKFieldTitle): @"각각각" });
        add(w, @{ @(VKFieldTitle): many, @(VKFieldUsername): [@"" stringByPaddingToLength: 60 withString: @"u" startingAtIndex: 0],
                  @(VKFieldSite): @"last.example" });
        CHECK([w.rows count] == 2);
        [w setSearch: @"각각각"];
        CHECK([w.rows count] == 2);
        [w setSearch: @"uuuu last.example"];
        CHECK([w.rows count] == 1);
        [w lock];
      }

      if (getenv("VAULT_TEST_ADDRESS") != NULL)
        {
          withServer(dir, tool);
          withServers(dir, tool);
          withPeople(dir, tool);
        }
      if (getenv("VAULT_TEST_SMALL") != NULL)
        withPages(dir, tool);
      if (getenv("VAULT_TPM") != NULL)
        withPIN(dir, tool);
      if (getenv("VAULT_HELLO_TEST") != NULL)
        withHello(dir, tool);
      [[NSFileManager defaultManager] removeItemAtPath: dir error: NULL];
      fprintf(stderr, failures ? "VaultKit: %d checks failed\n" : "VaultKit: all checks passed\n",
              failures);
    }
  return failures != 0;
}
