/* VaultKit's tests. Invented data only. Usage: vaultkit-test VAULT-COMMAND */
#import "../VKVault.h"

static int failures;

#define CHECK(ok) do { if (!(ok)) { failures++; \
  fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #ok); } } while (0)
#define SAME(a, b) do { NSString *x = (a), *y = (b); if (![x isEqual: y]) { failures++; \
  fprintf(stderr, "%s:%d: \"%s\" isn't \"%s\"\n", __FILE__, __LINE__, \
          [x UTF8String], [y UTF8String]); } } while (0)

/* Run a background call to its end. */
static NSError *
await(void (^start)(VKDone))
{
  __block BOOL done = NO;
  __block NSError *error = nil;

  start(^(NSError *e) { error = e; done = YES; });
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
  SAME(a.syncText, @"On this computer only");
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
    [a findComputerWithCode: @"AAAAA-BBBBB" done: ^(VKAsking *w, NSError *why) { CHECK(w == nil); k(why); }]; });
  CHECK(e != nil);
  CHECK(await(^(VKDone k) {
    [a findComputerWithCode: code done: ^(VKAsking *w, NSError *why) { asking = w; k(why); }]; }) == nil);
  SAME(asking.name, [[NSProcessInfo processInfo] hostName]);
  CHECK(await(^(VKDone k) { [a letIn: asking done: k]; }) == nil);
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
  fprintf(stderr, "the other computer showed it after %.0f ms\n", -[start timeIntervalSinceNow] * 1000);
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
  [a syncNow];
  [b syncNow];
  CHECK(until(^{ return [passwordOf(b, @"Offline") isEqual: @"Fourth-4"]; }));

  /* A recovery code, and the vault brought back from a copy with it. */
  CHECK(await(^(VKDone k) {
    [a addRecoveryCode: ^(NSString *s, NSError *why) { paper = s; k(why); }]; }) == nil);
  CHECK([a writeCopyTo: copy error: NULL]);
  CHECK(await(^(VKDone k) {
    [c restoreCopy: copy recoveryCode: paper passphrase: @"three" done: k]; }) == nil);
  SAME(c.syncText, @"On this computer only");
  CHECK(await(^(VKDone k) {
    [c meetServer: address done: ^(NSString *p, NSError *why) { print = p; k(why); }]; }) == nil);
  SAME(print, @"");
  e = await(^(VKDone k) {
    [c reconnectTo: address fingerprint: print recoveryCode: code done: k]; });
  CHECK(e != nil);
  CHECK(await(^(VKDone k) {
    [c reconnectTo: address fingerprint: print recoveryCode: paper done: k]; }) == nil);
  CHECK(until(^{ return (BOOL)([a.devices count] == 4); }));

  /* The server is put back to before a change. Nobody accepts it unasked. */
  CHECK(run(@"backup") == 0);
  CHECK([a setText: @"Fifth-5" forField: VKFieldPassword ofKey: [a.rows[0] key] error: NULL]);
  CHECK(until(^{ return [passwordOf(b, [a.rows[0] title]) isEqual: @"Fifth-5"]; }));
  CHECK(run(@"restore") == 0);
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncRestored); }));
  CHECK([a.syncProblem hasPrefix: @"The server has 1 fewer changes than before."]);
  [a confirmRestoredServer];
  CHECK(until(^{ return (BOOL)(a.syncState == VKSyncDone); }));
  CHECK(until(^{ return (BOOL)(b.syncState == VKSyncDone); }));
  SAME(passwordOf(b, [a.rows[0] title]), @"Fifth-5");

  /* A removed computer hears so. */
  for (VKDevice *d in a.devices)
    if (!d.isRecoveryCode && ![d.key isEqual: [a.devices[0] key]])
      {
        e = await(^(VKDone k) { [a removeDevice: d.key done: k]; });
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
  team = [ann makeVault: @" Team " error: &e];
  CHECK(team != nil && [ann.vaults count] == 2);
  SAME([ann vaultForKey: team].name, @"Team");
  CHECK([ann makeVault: @"TEAM" error: &e] == nil);
  SAME([e localizedDescription], @"There’s already a vault with that name.");
  CHECK([ann makeVault: @" " error: &e] == nil);
  SAME([e localizedDescription], @"Give it a name of up to 80 letters.");
  tomCode = tom.personCode;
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
  SAME([v.people[1] name], @"Not named yet");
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

  /* A sign-in that nobody finishes, stopped by hand and by locking. */
  [tom lock];
  [[NSFileManager defaultManager] removeItemAtPath: tom.path error: NULL];
  CHECK(await(^(VKDone k) { [tom createWithPassphrase: @"p" done: k]; }) == nil);
  for (int locks = 0; locks < 2; locks++)
    {
      ended = NO;
      [tom signInTo: env[@"VAULT_TEST_ADDRESS"] fingerprint: @""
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
    [tom syncNow];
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

      /* Editing, history and undo. */
      made = [[v entryForKey: mail] textForField: VKFieldPassword];
      CHECK([v setText: @"typed" forField: VKFieldPassword ofKey: mail error: NULL]);
      SAME(v.message, @"Password replaced.");
      SAME([[v entryForKey: mail] earlierPassword: 0], made);
      CHECK([[v entryForKey: mail].earlier count] == 1);
      SAME([v undo: NULL], mail);
      SAME([[v entryForKey: mail] textForField: VKFieldPassword], made);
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

        CHECK(await(^(VKDone k) {
          [v checkHealth: ^(NSArray *r, NSError *why) { all = r; k(why); }]; }) == nil);
        CHECK([[[all valueForKey: @"row"] valueForKey: @"key"] containsObject: once]);
        for (VKRisk *r in all)
          if ([r.row.key isEqual: once])
            CHECK(r.weak && !r.reused && !r.old);
      }
      e = await(^(VKDone k) { [v changePassphrase: @"no" to: @"new one" done: k]; });
      SAME([e localizedDescription], @"That isn’t the right passphrase.");
      CHECK(await(^(VKDone k) { [v changePassphrase: pass to: @"new one" done: k]; }) == nil);
      CHECK([v rememberLockAfter: 900 error: NULL]);
      [v lock];
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: pass done: k]; }) != nil);
      CHECK(await(^(VKDone k) { [v unlockWithPassphrase: @"new one" done: k]; }) == nil);
      CHECK(v.lockAfter == 900);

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

      if (getenv("VAULT_TEST_ADDRESS") != NULL)
        {
          withServer(dir, tool);
          withPeople(dir, tool);
        }
      [[NSFileManager defaultManager] removeItemAtPath: dir error: NULL];
      fprintf(stderr, failures ? "VaultKit: %d checks failed\n" : "VaultKit: all checks passed\n",
              failures);
    }
  return failures != 0;
}
