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
        NSString *code = [v addRecoveryCode: &e];
        VKVault *w = [[VKVault alloc] initWithPath:
          [dir stringByAppendingPathComponent: @"w.db"] vaultTool: tool];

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

      [[NSFileManager defaultManager] removeItemAtPath: dir error: NULL];
      fprintf(stderr, failures ? "VaultKit: %d checks failed\n" : "VaultKit: all checks passed\n",
              failures);
    }
  return failures != 0;
}
