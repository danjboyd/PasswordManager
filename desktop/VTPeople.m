/* The cards for the vaults, for who's in one, and for what to change after
 * someone left it. */
#import "VTMainPrivate.h"

static NSString *
counted(NSInteger n, NSString *one, NSString *many)
{
  return [NSString stringWithFormat: @"%ld %@", (long)n, n == 1 ? one : many];
}

static NSString *
passwords(NSInteger n)
{
  return counted(n, @"password", @"passwords");
}

static NSString *
people(VKVaultInfo *v)
{
  return counted((NSInteger)[v.people count], @"person", @"people");
}

@implementation VTMain (People)

/* ---- The chooser over the list ---- */

- (void) refreshChooser
{
  NSArray *all = [_vault vaults];
  NSMutableArray *names = [NSMutableArray arrayWithObject: @"All vaults"];
  NSInteger at = 0;

  for (VKVaultInfo *v in all)
    {
      [names addObject: v.name];
      if ([v.key isEqual: [_vault shownVault]])
        at = (NSInteger)[names count] - 1;
    }
  if (at == 0 && [_vault shownVault] != nil)
    [_vault setShownVault: nil];
  [VTChooser adopt: self.vaultChooser];
  [self.side setHidden: [all count] < 2 forSubview: self.chooserRow];
  if (![[self.vaultChooser itemTitles] isEqual: names])
    {
      [self.vaultChooser removeAllItems];
      /* Two vaults may have the same name, which -addItemWithTitle: won't have. */
      for (NSString *n in names)
        [[self.vaultChooser menu] addItemWithTitle: n action: NULL keyEquivalent: @""];
    }
  if ([self.vaultChooser indexOfSelectedItem] != at)
    [self.vaultChooser selectItemAtIndex: at];
}

- (void) showVault: (NSString *)key
{
  if (_editing != 0)
    [self commitEdit];
  [_vault setShownVault: key];
  [self refreshChooser];
  [self refreshList];
}

- (IBAction) pickVault: (id)sender
{
  NSInteger i = [self.vaultChooser indexOfSelectedItem];
  NSArray *all = [_vault vaults];

  [self showVault: i > 0 && i <= (NSInteger)[all count] ? [all[(NSUInteger)i - 1] key] : nil];
  if (![_selected isEqual: @"draft"] && [_vault rowForKey: _selected ?: @""] != nil
      && ![[_vault rows] containsObject: [_vault rowForKey: _selected]])
    [self selectKey: [self firstKey]];
  else
    [self selectionMoved];
}

/* ---- Lines ---- */

- (NSView *) person: (NSString *)name under: (NSString *)under
{
  NSView *l = [self make: @"person"];

  [VTFind(l, @"name") setStringValue: name];
  [VTFind(l, @"under") setStringValue: under];
  VTHide(l, @"under", [under length] == 0);
  VTHide(l, @"first", YES);
  VTHide(l, @"second", YES);
  VTHide(l, @"done", YES);
  return l;
}

/* Put a button on such a line: its first or its second. */
- (NSButton *) on: (NSView *)line button: (NSString *)which title: (NSString *)title
           action: (SEL)action tag: (NSInteger)tag
{
  NSButton *b = VTFind(line, which);

  VTHide(line, which, NO);
  [b setTitle: title];
  [b setTarget: self];
  [b setAction: action];
  [b setTag: tag];
  [b tr_setAccessibilityLabel: [NSString stringWithFormat: @"%@ %@", title,
    [(NSTextField *)VTFind(line, @"name") stringValue]]];
  return b;
}

- (NSView *) footOf: (NSView *)card made: (NSString *)template
{
  NSView *f = [self make: template];

  VTAim(f, self, 0);
  [VTFind(card, @"foot") addSubview: f];
  return f;
}

/* ---- The vaults ---- */

- (void) buildVaults
{
  NSView *card = [self cardTitled: @"Vaults" kind: VKKindLogin], *foot;
  TRBoxView *lines = VTFind(card, @"lines");
  BOOL server = NO;
  NSInteger n = 0;

  for (VKServer *v in [_vault servers])
    if (v.address != nil && !v.isElsewhere)
      server = YES;
  _shownVaults = [_vault vaults];
  for (VKVaultInfo *v in _shownVaults)
    {
      NSString *under;
      NSView *l;

      if (v.isPrivate)
        under = [passwords(v.count) stringByAppendingString: @". Only you, always"];
      else if (v.hasLeft)
        under = [passwords(v.count) stringByAppendingString: @". You were removed from it"];
      else
        under = [NSString stringWithFormat: @"%@, %@%@", passwords(v.count), people(v),
          v.isOwner ? @". You’re an owner" : @""];
      l = [self person: v.name under: under];
      if (!v.isPrivate)
        [self on: l button: @"first" title: @"People" action: @selector(showPeople:) tag: n];
      [lines addSubview: l];
      n++;
    }
  if (!server)
    [lines addSubview: [self sentence: @"To share some passwords with others, connect to a"
      @" server first."]];
  foot = [self footOf: card made: @"vaults-foot"];
  VTHide(foot, @"codeButton", !server);
  VTHide(foot, @"newVaultButton", !server);
  VTHide(foot, @"connectButton", server);
}

- (void) showPeopleOf: (NSString *)key
{
  _panelVault = [key copy];
  [self showVault: key];
  [self showPanel: @"people"];
}

- (IBAction) showPeople: (id)sender
{
  NSUInteger i = (NSUInteger)[sender tag];

  if (i < [_shownVaults count])
    [self showPeopleOf: [_shownVaults[i] key]];
}

- (IBAction) makeVault: (id)sender
{
  /* The servers it could be on, starting with that of the vault that's shown. */
  NSArray *all = [[_vault servers] filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"isElsewhere == NO AND address != nil"]];
  NSUInteger at = [all indexOfObject: [_vault serverForKey:
    [_vault vaultForKey: [_vault shownVault] ?: @""].serverKey ?: @""]];

  [self fill: self.vaultServerChooser titles: [all valueForKey: @"title"]];
  if (at != NSNotFound)
    [self.vaultServerChooser selectItemAtIndex: (NSInteger)at];
  [(TRBoxView *)[self.vaultServerRow superview] setHidden: [all count] < 2 forSubview: self.vaultServerRow];
  [self.vaultNameField setStringValue: @""];
  [self ask: self.makeVaultDialog first: self.vaultNameField then: ^{
    NSError *error = nil;
    NSInteger i = [self.vaultServerChooser indexOfSelectedItem];
    VKServer *on = i > 0 && i < (NSInteger)[all count] ? all[(NSUInteger)i] : [all firstObject];
    NSString *key = [self->_vault makeVault: [self.vaultNameField stringValue]
                                         on: on ?: [self->_vault mainServer] error: &error];

    [self.vaultNameField setStringValue: @""];
    if ([self check: key != nil error: error])
      [self showPeopleOf: key];
  }];
}

- (IBAction) showMyCode: (id)sender
{
  if ([[_vault servers] count] < 2)
    {
      [self showCodeOn: [_vault mainServer]];
      return;
    }
  [_vault say: @"You have a code on each server. Open the one that both of you use."];
  [self allServers: nil];
}

- (void) showCodeOn: (VKServer *)server
{
  [self showCode: server.personCode titled: @"Your sharing code" text: @"Someone who wants to share with you scans it with"
    @" the iPhone app, or you read it out to them. It isn’t secret."];
}

- (void) showCode: (NSString *)code titled: (NSString *)title text: (NSString *)text
{
  [self.myCode setTitle: title];
  [self.myCode setText: text];
  [self.myCodeText setStringValue: code];
  self.myCodeSquares.text = code;
  [self.myCode beginForWindow: _window completion: nil];
  /* Escape would press this one, for want of a Cancel. */
  [self.myCodeCopier setKeyEquivalent: @""];
  [[self.myCode.buttons lastObject] setKeyEquivalent: @"\e"];
}

- (IBAction) copyMyCode: (id)sender
{
  [[TRDialog dialogForButton: sender] keepOpen];
  (void)[self copyWords: [self.myCodeText stringValue]];
}

/* ---- Who's in one ---- */

- (void) buildPeople
{
  VKVaultInfo *v = [_vault vaultForKey: _panelVault ?: @""];
  BOOL server = [_vault serverForKey: v.serverKey ?: @""].state == VKSyncDone;
  NSView *card, *foot, *l;
  TRBoxView *lines;
  NSMutableArray *shown;
  NSArray *order;

  if (v == nil || v.isPrivate)
    {
      _panel = @"vaults";
      [self buildVaults];
      return;
    }
  card = [self cardTitled: v.name kind: VKKindLogin];
  lines = VTFind(card, @"lines");
  [VTFind(card, @"where") setStringValue:
    [NSString stringWithFormat: @"%@ · %@", passwords(v.count), people(v)]];
  if (v.recoveryWasUsed)
    {
      NSView *n = [self make: @"notice"];

      VTAim(n, self, 0);
      [lines addSubview: n];
    }
  if (v.hasLeft)
    [lines addSubview: [self sentence: @"You were removed from this vault. What you had is"
      @" still here, but you get no changes and can’t make any."]];
  if ([v.problem length] > 0)
    [lines addSubview: [self sentence: v.problem]];
  /* Whoever recovery let in comes first, until this person knows why. */
  order = v.people;
  if (v.recoveryWasUsed)
    order = [[order filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"wasRecovered == YES"]]
      arrayByAddingObjectsFromArray:
        [order filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"wasRecovered == NO"]]];
  shown = [NSMutableArray array];
  for (VKPerson *p in order)
    {
      NSInteger n = (NSInteger)[shown count];

      l = [self person: p.name under: p.about];
      if (!p.isMe && !p.hasName)
        [self on: l button: @"first" title: @"Name…" action: @selector(namePerson:) tag: n];
      if (!p.isMe && v.isOwner)
        [[self on: l button: @"second" title: @"Remove…" action: @selector(removePerson:) tag: n]
          setEnabled: server];
      [lines addSubview: l];
      [shown addObject: p];
    }
  if (v.recovery != nil)
    {
      l = [self person: @"Your company can recover this vault"
                 under: @"Two of its administrators together can let someone in"];
      if (v.isOwner)
        [[self on: l button: @"second" title: @"Stop…" action: @selector(removePerson:)
               tag: (NSInteger)[shown count]] setEnabled: server];
      [lines addSubview: l];
      [shown addObject: v.recovery];
    }
  _shownPeople = shown;
  if (!v.isOwner)
    {
      [(TRBoxView *)card setHidden: YES forSubview: VTFind(card, @"foot")];
      return;
    }
  foot = [self footOf: card made: @"people-foot"];
  [(NSButton *)VTFind(foot, @"renameButton") setEnabled: server];
  [(NSButton *)VTFind(foot, @"addSomeoneButton") setEnabled: server];
  if (!server)
    [lines addSubview: [self sentence: @"To change who’s in it, this computer must reach the server."]];
}

- (IBAction) knowWhy: (id)sender
{
  NSError *error = nil;

  (void)[self check: [_vault knowWhyRecoveryWasUsedIn: _panelVault error: &error] error: error];
  [self refreshStatus];
  [self rebuildLater];
}

- (VKPerson *) personOf: (id)sender
{
  NSUInteger i = (NSUInteger)[sender tag];

  return i < [_shownPeople count] ? _shownPeople[i] : nil;
}

- (IBAction) namePerson: (id)sender
{
  VKPerson *p = [self personOf: sender];

  if (p == nil)
    return;
  [self.personNameField setStringValue: p.hasName ? p.name : @""];
  [self.namePersonDialog setText: [NSString stringWithFormat: @"Only you see it. Their sharing code is %@.",
    p.code]];
  [self ask: self.namePersonDialog first: self.personNameField then: ^{
    NSError *error = nil;

    (void)[self check: [self->_vault callPerson: p.code name: [self.personNameField stringValue]
                                          error: &error] error: error];
    [self rebuildLater];
  }];
}

/* A form that isn't filled in stays up. */
- (BOOL) trellisDialog: (TRDialog *)d shouldEndWithButton: (NSButton *)b
{
  NSTextField *empty = nil;

  if (d != self.addSomeone || b == [self cancelOf: d])
    return YES;
  for (NSTextField *f in @[self.theirNameField, self.theirCodeField])
    if ([[[f stringValue] stringByTrimmingCharactersInSet:
          [NSCharacterSet whitespaceAndNewlineCharacterSet]] length] == 0)
      empty = f;
  if (empty == nil)
    return YES;
  [[empty window] makeFirstResponder: empty];
  return NO;
}

static NSString *const askForCode = @"Ask them for their sharing code. In their Vault it’s under Vaults, and on"
  @" an iPhone in Settings, under Vaults and people. Have them read it to you. Never take it from an email, because"
  @" whoever sent it could be someone else. And never ask for a one-time code or a recovery code: those are secret.";

- (IBAction) letSomeoneIn: (id)sender
{
  [self.theirCodeField setStringValue: @""];
  [self.theirNameField setStringValue: @""];
  [self.theirRole setSelectedSegment: 0];
  [self askForSomeone: askForCode];
}

- (void) askForSomeone: (NSString *)words
{
  VKVaultInfo *v = [_vault vaultForKey: _panelVault ?: @""];

  if (v == nil)
    return;
  [self.addSomeone setTitle: [NSString stringWithFormat: @"Add someone to %@", v.name]];
  [self.addSomeone setText: words];
  [self.theirNameField setDelegate: self];
  [self typedInPanel: self.theirNameField text: [self.theirNameField stringValue]];
  [self ask: self.addSomeone first: self.theirCodeField then: ^{
    NSString *name = [self.theirNameField stringValue];

    [self->_vault letPerson: [self.theirCodeField stringValue] named: name
                         as: [self.theirRole selectedSegment] == 1 ? VKRoleOwner : VKRoleMember
                  intoVault: v.key done: ^(NSError *error) {
      if (![self->_vault isUnlocked] || [self->_window screenOwner] != self)
        return;
      if (error == nil)
        [self->_vault say: [NSString stringWithFormat: @"%@ can now use %@.", name, v.name]];
      /* What was typed stays, with what's wrong with it. */
      else if ([TRDialog shownDialogForWindow: self->_window] == nil
               && [self->_panel isEqual: @"people"] && [self->_panelVault isEqual: v.key])
        [self askForSomeone: [NSString stringWithFormat: @"%@\n\n%@", [error localizedDescription], askForCode]];
      else
        (void)[self check: NO error: error];
      [self rebuildLater];
    }];
  }];
}

- (IBAction) renameVault: (id)sender
{
  VKVaultInfo *v = [_vault vaultForKey: _panelVault ?: @""];

  if (v == nil)
    return;
  [self.renameField setStringValue: v.name];
  [self ask: self.renameDialog first: self.renameField then: ^{
    [self->_vault renameVault: v.key to: [self.renameField stringValue] done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Renamed, for everyone in it."];
      [self rebuildLater];
    }];
  }];
  [self.renameField selectText: nil];
}

- (IBAction) removePerson: (id)sender
{
  VKPerson *p = [self personOf: sender];
  VKVaultInfo *v = [_vault vaultForKey: _panelVault ?: @""];
  BOOL company = p.role == VKRoleRecovery;
  NSString *who = p.who, *start = p.hasName ? p.name : @"This person";

  if (p == nil || v == nil || p.isMe)
    return;
  if (company)
    {
      [self.removeDialog setTitle: @"Stop company recovery?"];
      [self.removeDialog setText: [NSString stringWithFormat: @"If everyone in %@ loses access, nobody"
        @" can get it back.", v.name]];
    }
  else
    {
      [self.removeDialog setTitle: [NSString stringWithFormat: @"Remove %@ from %@?", who, v.name]];
      [self.removeDialog setText: v.count == 0
        ? [start stringByAppendingString: @" gets nothing new from now on."]
        : [NSString stringWithFormat: @"%@ gets nothing new from now on. They may still know the %@"
            @" here today, so you’ll get a list of what to change.", start, passwords(v.count)]];
    }
  [[self.removeDialog.buttons lastObject] setTitle: company ? @"Stop it"
    : [@"Remove " stringByAppendingString: p.hasName ? p.name : @"them"]];
  [self ask: self.removeDialog then: ^{
    [self->_vault removePerson: p.code fromVault: v.key done: ^(NSArray *rows, NSError *error) {
      if (![self->_vault isUnlocked] || [self->_window screenOwner] != self)
        return;
      if (![self check: rows != nil error: error])
        {
          [self rebuildLater];
          return;
        }
      [self->_vault say: company ? [NSString stringWithFormat: @"Your company can’t recover %@ any more.", v.name]
        : [NSString stringWithFormat: @"%@ was removed from %@.", start, v.name]];
      if (company || [rows count] == 0)
        {
          [self rebuildLater];
          return;
        }
      self->_seen = [rows valueForKey: @"key"];
      self->_replaced = [NSMutableSet set];
      self->_seenBy = start;
      [self showPanel: @"seen"];
    }];
  }];
}

/* ---- What they could see ---- */

- (void) buildSeen
{
  NSView *card = [self cardTitled: @"Change these" kind: VKKindLogin];
  TRBoxView *lines = VTFind(card, @"lines");
  NSInteger n = 0;

  [VTFind(card, @"where") setStringValue: [_seenBy stringByAppendingString: @" could see them"]];
  for (NSString *key in _seen)
    {
      VKRow *r = [_vault rowForKey: key];
      NSView *l = r != nil ? [self person: r.title under: r.subtitle] : nil;
      BOOL login = r.kind == VKKindLogin || r.kind == VKKindWiFi;

      if (r != nil)
        {
          if ([_replaced containsObject: key])
            VTHide(l, @"done", NO);
          else
            [self on: l button: @"first" title: login ? @"Replace password…" : @"Open"
              action: @selector(replaceSeen:) tag: n];
          [lines addSubview: l];
        }
      n++;
    }
  [self footOf: card made: @"seen-foot"];
}

- (IBAction) replaceSeen: (id)sender
{
  NSUInteger i = (NSUInteger)[sender tag];
  VKRow *r = i < [_seen count] ? [_vault rowForKey: _seen[i]] : nil;

  if (r == nil)
    return;
  [self selectKey: r.key];
  if (r.kind != VKKindLogin && r.kind != VKKindWiFi)
    return;
  _fromSeen = YES;
  [self edit: VKFieldPassword];
}

/* Back to the rest of them. */
- (BOOL) backToSeen: (BOOL)changed
{
  if (!_fromSeen)
    return NO;
  _fromSeen = NO;
  if (changed && _selected != nil)
    [_replaced addObject: _selected];
  [self performSelector: @selector(showPanel:) withObject: @"seen" afterDelay: 0];
  return YES;
}

- (IBAction) leaveSeen: (id)sender
{
  [self selectKey: [self firstKey]];
}

/* ---- Moving one ---- */

/* The vaults this person can put something in. */
- (NSArray *) openVaults
{
  return [[_vault vaults] filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"hasLeft == NO"]];
}

- (void) fill: (NSPopUpButton *)p with: (NSArray *)vaults
{
  NSMutableArray *titles = [NSMutableArray array];

  for (VKVaultInfo *v in vaults)
    [titles addObject: v.isPrivate ? v.name
      : [NSString stringWithFormat: @"%@ (%@)", v.name, people(v)]];
  [self fill: p titles: titles];
}

- (void) fill: (NSPopUpButton *)p titles: (NSArray *)titles
{
  [VTChooser adopt: p];
  [p removeAllItems];
  /* Two may be the same, which -addItemWithTitle: won't have. */
  for (NSString *t in titles)
    [[p menu] addItemWithTitle: t action: NULL keyEquivalent: @""];
  if ([titles count] > 0)
    [p selectItemAtIndex: 0];
}

- (void) moveEntryNow
{
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;
  VKVaultInfo *from = [_vault vaultForKey: r.vaultKey ?: @""];
  NSArray *to = [[self openVaults] filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"key != %@", r.vaultKey ?: @""]];

  if (r == nil || r.isDraft || [to count] == 0)
    return;
  if (_editing != 0)
    [self commitEdit];
  /* Another server's private vault may be among them. */
  BOOL alone = NO;
  NSString *seen = @"Everyone in that vault will be able to see and change it.";

  for (VKVaultInfo *v in to)
    alone = alone || v.isPrivate;
  if (alone)
    seen = [to count] == 1 ? @"Only you will see it there."
      : @"Everyone in that vault will be able to see and change it, if it’s a shared one.";
  [self.moveDialog setTitle: [NSString stringWithFormat: from.isPrivate && !alone
    ? @"Move %@ to a shared vault" : @"Move %@ to another vault", r.title]];
  [self.moveDialog setText: from.isPrivate ? seen
    : [seen stringByAppendingFormat: @" People in %@ may still know it.", from.name]];
  [self fill: self.moveChooser with: to];
  [self ask: self.moveDialog first: (id)self.moveChooser then: ^{
    NSInteger i = [self.moveChooser indexOfSelectedItem];
    NSError *error = nil;
    NSString *key;

    if (i < 0 || i >= (NSInteger)[to count])
      return;
    key = [self->_vault moveKey: r.key toVault: [to[(NSUInteger)i] key] error: &error];
    if (![self check: key != nil error: error])
      return;
    [self refreshList];
    [self selectKey: [self indexOfKey: key] != NSNotFound ? key : [self firstKey]];
  }];
}

- (void) openVaultNow
{
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;
  __weak VTMain *weak = self;

  if (r == nil || r.isDraft)
    return;
  if (_editing != 0)
    [self commitEdit];
  [self.openVaultDialog setTitle: [NSString stringWithFormat: @"Copy %@ to OpenVault", r.title]];
  [self.openVaultField setStringValue: @""];
  [self ask: self.openVaultDialog first: self.openVaultField then: ^{
    NSString *name = [[self.openVaultField stringValue]
      stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    [self->_vault sendKey: r.key toOpenVaultAs: name done: ^(NSError *error) {
      (void)[weak check: error == nil error: error];
    }];
  }];
}

/* A new entry goes where the list is, unless they say otherwise. */
- (NSView *) lineForDraftVault
{
  NSArray *open = [self openVaults];
  VKDraft *d = [_vault draft];
  NSPopUpButton *p;
  NSView *l;

  if ([open count] < 2)
    {
      d.vaultKey = nil;
      return nil;
    }
  l = [self make: @"draft-vault"];
  p = VTFind(l, @"draftVault");
  [self fill: p with: open];
  [p setTarget: self];
  _draftVaults = open;
  for (NSUInteger i = 0; i < [open count]; i++)
    if ([[open[i] key] isEqual: d.vaultKey])
      [p selectItemAtIndex: (NSInteger)i];
  if ([p indexOfSelectedItem] == 0)
    d.vaultKey = nil;
  return l;
}

- (IBAction) pickDraftVault: (id)sender
{
  NSInteger i = [(NSPopUpButton *)sender indexOfSelectedItem];

  if (i >= 0 && i < (NSInteger)[_draftVaults count])
    [_vault draft].vaultKey = i == 0 ? nil : [_draftVaults[(NSUInteger)i] key];
}

/* ---- The status bar ---- */

/* Something that needs this person, with a button that starts it. */
- (NSString *) noticeWithButton: (NSString **)title
{
  for (VKVaultInfo *v in [_vault vaults])
    if (v.recoveryWasUsed)
      {
        *title = @"See who";
        return [NSString stringWithFormat: @"Recovery was used on %@.", v.name];
      }
  if (![_vault isSigningIn])
    for (VKServer *v in [_vault servers])
      if (v.state == VKSyncSignIn)
        {
          *title = @"Sign in…";
          return [[_vault servers] count] < 2
            ? @"Sign in at work again to keep syncing. Everything here still opens."
            : [NSString stringWithFormat: @"Sign in to %@ again to keep syncing. Everything here"
                @" still opens.", v.title];
        }
  if (self.update.unread)
    {
      *title = self.update.state == VTUpdateFailed ? @"See why" : @"See it";
      if (self.update.state == VTUpdateFailed)
        return @"Vault wasn’t updated.";
      return self.update.state == VTUpdateDone
        ? [NSString stringWithFormat: @"Vault was updated to %@.", self.update.version]
        : [NSString stringWithFormat: @"Vault %@ is %@.", self.update.found,
           self.update.state == VTUpdateReady ? @"ready" : @"available"];
    }
  return nil;
}

- (IBAction) answerNotice: (id)sender
{
  for (VKVaultInfo *v in [_vault vaults])
    if (v.recoveryWasUsed)
      {
        [self showPeopleOf: v.key];
        return;
      }
  for (VKServer *v in [_vault servers])
    if (v.state == VKSyncSignIn)
      {
        _panelServer = v.key;
        [self signInAtWork: nil];
        return;
      }
  if (self.update.unread)
    [self showUpdate: nil];
}

@end
