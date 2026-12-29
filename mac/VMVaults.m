/* The vaults, who's in one, and what to change after someone left it. */
#import "VMMain.h"
#import "VMPage.h"

static NSString *
counted(NSUInteger n, NSString *one, NSString *many)
{
  return [NSString stringWithFormat: @"%lu %@", (unsigned long)n, n == 1 ? one : many];
}

static NSString *passwords(NSInteger n) { return counted((NSUInteger)n, @"password", @"passwords"); }

@implementation VMVaults
{
  NSString *_shown;              /* one vault's key, or nil for all */
  NSArray *_seen;                /* the keys of what to change */
  NSString *_seenBy;
}

- (NSString *) state
{
  NSMutableString *s = [NSMutableString stringWithFormat: @"%@|%@\n", _shown, _seenBy];

  for (VKServer *v in [self.vault servers])
    [s appendFormat: @"%@|%@|%ld\n", v.key, v.title, (long)v.state];
  for (VKVaultInfo *v in [self.vault vaults])
    {
      [s appendFormat: @"%@|%@|%ld|%d|%d|%d|%@|%@\n", v.key, v.name, (long)v.count, v.isOwner, v.hasLeft,
        v.recoveryWasUsed, v.recovery.code, v.problem];
      for (VKPerson *p in v.people)
        [s appendFormat: @"  %@|%@|%ld\n", p.code, p.name, (long)p.role];
    }
  for (NSString *k in _seen)
    [s appendFormat: @"%@|%@\n", k, [self.vault rowForKey: k].title];
  return s;
}

- (void) show: (NSString *)key
{
  _shown = [key copy];
  _seen = nil;
  _seenBy = nil;
  [self refresh];
}

- (void) showPeopleOf: (NSString *)vault { [self show: vault]; }

- (void) clear
{
  [super clear];
  if (![self.vault isUnlocked])
    _shown = nil, _seen = nil, _seenBy = nil;
}

- (void) draw
{
  VKVaultInfo *v = _shown != nil ? [self.vault vaultForKey: _shown] : nil;

  if (_seen != nil)
    [self drawSeen];
  else if (v != nil && !v.isPrivate)
    [self drawPeople: v];
  else
    [self drawVaults];
}

/* ---- The vaults ---- */

- (NSArray *) connected
{
  return [[self.vault servers] filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"isElsewhere == NO AND address != nil"]];
}

- (void) drawVaults
{
  NSArray *on = [self connected];

  [self heading: @"Vaults" back: nil];
  for (VKVaultInfo *v in [self.vault vaults])
    {
      NSString *key = v.key, *under = passwords(v.count);

      if (v.isPrivate)
        under = [under stringByAppendingString: @". Only you, always"];
      else if (v.hasLeft)
        under = [under stringByAppendingString: @". You were removed from it"];
      else
        under = [NSString stringWithFormat: @"%@, %@%@", under, counted([v.people count], @"person", @"people"),
          v.isOwner ? @". You’re an owner" : @""];
      [self line: v.name under: under buttons: v.isPrivate ? @[]
        : @[[self button: @"People" about: v.name act: ^{ [self show: key]; }]]];
    }
  if ([on count] == 0)
    {
      [self words: @"To share some passwords with others, connect to a server first."];
      return;
    }
  for (VKServer *s in on)
    [self line: [on count] > 1 ? [@"Your sharing code on " stringByAppendingString: s.title] : @"Your sharing code" under: s.personCode
       buttons: @[[self button: @"Show…" about: @"your sharing code" act: ^{
      VMShowPersonCode([[self view] window], s);
    }], [self button: @"Copy" about: @"your sharing code" act: ^{
      [self.vault copyText: s.personCode named: @"Your sharing code" error: NULL];
    }]]];
  [self words: @"Someone who wants to let you into a vault asks you for it. Show it or read it to them yourself. It isn’t secret."];
  [self buttons: @[[self button: @"New vault…" about: nil act: ^{ [self make: on]; }]]];
}

- (void) make: (NSArray *)on
{
  [self ask: @"New shared vault" text: [on count] > 1 ? @"Everyone in it sees its name. Which server should it be on?"
    : @"Everyone in it sees its name." labels: @[@"Name"] values: nil
     either: [on count] > 1 ? [on valueForKey: @"title"] : nil go: @"Make it" then: ^(NSArray *t, NSInteger i) {
    NSError *e = nil;
    NSString *key = [self.vault makeVault: t[0] on: on[(NSUInteger)i] error: &e];

    if (key != nil)
      [self show: key];
    else
      [self told: e else: @""];
  }];
}

/* ---- Who's in one ---- */

- (void) drawPeople: (VKVaultInfo *)v
{
  BOOL works = [self.vault serverForKey: v.serverKey].state == VKSyncDone;
  NSArray *order = v.people;
  NSButton *b;

  [self heading: v.name back: ^{ [self show: nil]; }];
  if (v.recoveryWasUsed)
    {
      [self words: @"Company recovery let someone into this vault. If you don’t know why, ask your company."];
      [self buttons: @[[self button: @"I know why" about: nil act: ^{
        NSError *e = nil;

        if (![self.vault knowWhyRecoveryWasUsedIn: v.key error: &e])
          [self told: e else: @""];
        [self refresh];
      }]]];
      /* Whoever it let in comes first, until this person knows why. */
      order = [[order filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"wasRecovered == YES"]]
        arrayByAddingObjectsFromArray:
          [order filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"wasRecovered == NO"]]];
    }
  if (v.hasLeft)
    [self words: @"You were removed from this vault. What you had is still here, but you get no changes and can’t"
      @" make any."];
  if ([v.problem length] > 0)
    [self words: v.problem];
  for (VKPerson *p in order)
    {
      NSMutableArray *buttons = [NSMutableArray array];

      if (!p.isMe && !p.hasName)
        [buttons addObject: [self button: @"Name…" about: p.code act: ^{ [self name: p]; }]];
      if (!p.isMe && v.isOwner)
        {
          b = [self button: @"Remove…" about: p.who act: ^{ [self remove: p from: v]; }];
          [b setEnabled: works];
          [buttons addObject: b];
        }
      [self line: p.name under: p.about buttons: buttons];
    }
  if (v.recovery != nil)
    {
      VKPerson *company = v.recovery;

      b = [self button: @"Stop…" about: @"company recovery" act: ^{ [self remove: company from: v]; }];
      [b setEnabled: works];
      [self line: @"Your company can recover this vault" under: @"Two of its administrators together can let someone in"
         buttons: v.isOwner ? @[b] : @[]];
    }
  else if (v.isOwner && !v.isPrivate)
    {
      b = [self button: @"Allow…" about: @"company recovery" act: ^{ [self allowCompany: v words: nil typed: nil]; }];
      [b setEnabled: works];
      [self line: @"Company recovery" under: @"For when everyone here has left or lost their devices" buttons: @[b]];
    }
  if (!v.isOwner)
    return;
  if (!works)
    [self words: @"To change who’s in it, this Mac must reach the server."];
  {
    NSButton *add = [self button: @"Add someone…" about: nil act: ^{ [self add: v words: nil typed: nil]; }];

    b = [self button: @"Rename…" about: v.name act: ^{ [self rename: v]; }];
    [add setEnabled: works];
    [b setEnabled: works];
    [self buttons: @[add, b]];
  }
}

- (void) add: (VKVaultInfo *)v words: (NSString *)words typed: (NSArray *)typed
{
  [self ask: [NSString stringWithFormat: @"Add someone to %@", v.name]
       text: [words ?: @"" stringByAppendingString: @"Ask them for their sharing code. In their Vault it’s under Vaults, and"
         @" on an iPhone in Settings, under Vaults and people. Have them read it to you. Never take it from an email,"
         @" because whoever sent it could be someone else. And never ask for a one-time code or a recovery code: those"
         @" are secret."]
     labels: @[@"Their sharing code", @"Their name"] values: typed either: @[@"Can use and change passwords", @"Owner"]
         go: @"Add" then: ^(NSArray *t, NSInteger i) {
    [self.vault letPerson: t[0] named: t[1] as: i == 1 ? VKRoleOwner : VKRoleMember intoVault: v.key
                     done: ^(NSError *e) {
      if (![self.vault isUnlocked])
        return;
      /* What was typed stays, with what's wrong with it. */
      if (e != nil)
        [self add: v words: [[e localizedDescription] stringByAppendingString: @"\n\n"] typed: t];
      else
        [self told: nil else: [NSString stringWithFormat: @"%@ can now use %@.", t[1], v.name]];
    }];
  }];
}

/* Its pieces are made and used in Vault for Linux or Windows. */
- (void) allowCompany: (VKVaultInfo *)v words: (NSString *)words typed: (NSArray *)typed
{
  [self ask: [NSString stringWithFormat: @"Let your company recover %@", v.name]
       text: [words ?: @"" stringByAppendingString: @"Your company split its recovery key into pieces, and gave them to"
         @" its administrators. Any two of them can then let someone in, who can read everything in the vault. Everyone"
         @" in it sees that. Two who also have the server’s data could read it without anyone seeing."]
     labels: @[@"The code on the pieces"] values: typed either: nil go: @"Allow it" then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self.vault letPerson: t[0] named: @"Company" as: VKRoleRecovery intoVault: v.key done: ^(NSError *e) {
      if (![self.vault isUnlocked])
        return;
      if (e != nil)
        [self allowCompany: v words: [[e localizedDescription] stringByAppendingString: @"\n\n"] typed: t];
      else
        [self told: nil else: [NSString stringWithFormat: @"Your company can recover %@ now.", v.name]];
    }];
  }];
}

- (void) name: (VKPerson *)p
{
  [self ask: @"Name this person" text: [NSString stringWithFormat: @"Only you see it. Their sharing code is %@.", p.code]
     labels: @[@"Name"] values: nil either: nil go: @"Keep" then: ^(NSArray *t, NSInteger i) {
    NSError *e = nil;

    (void)i;
    if (![self.vault callPerson: p.code name: t[0] error: &e])
      [self told: e else: @""];
    [self refresh];
  }];
}

- (void) rename: (VKVaultInfo *)v
{
  [self ask: @"Rename the vault" text: @"Everyone in it sees its name." labels: @[@"Name"] values: @[v.ownName]
     either: nil go: @"Rename" then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self.vault renameVault: v.key to: t[0] done: ^(NSError *e) { [self told: e else: @"Renamed, for everyone in it."]; }];
  }];
}

- (void) remove: (VKPerson *)p from: (VKVaultInfo *)v
{
  BOOL company = p.role == VKRoleRecovery;
  NSString *start = p.hasName ? p.name : @"This person", *title, *text;

  title = company ? @"Stop company recovery?"
    : [NSString stringWithFormat: @"Remove %@ from %@?", p.who, v.name];
  text = company ? [NSString stringWithFormat: @"If everyone in %@ loses access, nobody can get it back.", v.name]
    : v.count == 0 ? [start stringByAppendingString: @" gets nothing new from now on."]
    : [NSString stringWithFormat: @"%@ gets nothing new from now on. They may still know the %@ here today, so you’ll"
        @" get a list of what to change.", start, passwords(v.count)];
  [self ask: title text: text go: company ? @"Stop it" : [@"Remove " stringByAppendingString: p.hasName ? p.name : @"them"]
   destroys: YES then: ^{
    [self.vault removePerson: p.code fromVault: v.key done: ^(NSArray *rows, NSError *e) {
      if (rows != nil && !company && [rows count] > 0 && [self.vault isUnlocked])
        {
          self->_seen = [rows valueForKey: @"key"];
          self->_seenBy = start;
        }
      [self told: e else: company ? [NSString stringWithFormat: @"Your company can’t recover %@ any more.", v.name]
        : [NSString stringWithFormat: @"%@ was removed from %@.", start, v.name]];
    }];
  }];
}

/* ---- What they could see ---- */

- (void) drawSeen
{
  NSString *back = _shown;

  [self heading: @"Change these" back: ^{ [self show: back]; }];
  [self words: [NSString stringWithFormat: @"%@ could see them. Change each one on its site, and then here. Health"
    @" lists those you leave for later.", _seenBy]];
  for (NSString *key in _seen)
    {
      VKRow *r = [self.vault rowForKey: key];

      if (r != nil)
        [self line: r.title under: r.subtitle buttons: @[[self button: @"Open" about: r.title act: ^{
          if (self.open != nil)
            self.open(key);
        }]]];
    }
}

@end
