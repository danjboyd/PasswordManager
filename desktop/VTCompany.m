/* Company recovery, for its administrators, and for owners who allow it. */
#import "VTMainPrivate.h"

/* A piece is long. Five groups to a line always fit, whatever the letters. */
static NSString *
inLines(NSString *piece)
{
  NSMutableString *s = [NSMutableString string];
  NSInteger n = 0;

  for (NSString *group in [piece componentsSeparatedByString: @"-"])
    {
      if (n > 0)
        [s appendString: n % 5 == 0 ? @"\n" : @"-"];
      [s appendString: group];
      n++;
    }
  return s;
}

@implementation VTMain (Company)

/* This person's vaults on that server that could still allow it. */
- (NSArray<VKVaultInfo *> *) vaultsWithoutCompany: (VKServer *)server
{
  NSMutableArray *found = [NSMutableArray array];

  for (VKVaultInfo *v in [_vault vaults])
    if (v.isOwner && !v.isPrivate && v.recovery == nil && [v.serverKey isEqual: server.key])
      [found addObject: v];
  return found;
}

- (void) addCompanyTo: (TRBoxView *)lines works: (BOOL)works
{
  NSView *l = [self person: @"Company recovery" under: @"For a company’s administrators"];

  [[self on: l button: @"first" title: @"Open…" action: @selector(showCompany:) tag: 0] setEnabled: works];
  [lines addSubview: l];
}

- (IBAction) showCompany: (id)sender
{
  [self showPanel: @"company"];
}

- (IBAction) leaveCompany: (id)sender
{
  [self showServerWithKey: _panelServer];
}

- (void) buildCompany
{
  NSView *card = [self cardTitled: @"Company recovery" kind: VKKindLogin], *l;
  TRBoxView *lines = VTFind(card, @"lines");
  BOOL any = [[self vaultsWithoutCompany: [self server]] count] > 0;

  [lines addSubview: [self sentence: @"For when everyone in a vault has left or lost their devices."
    @" Two administrators together can let someone in, if the vault allows it. Everyone in the vault"
    @" sees that."]];
  l = [self person: @"Set it up" under: @"Makes a key in pieces, one for each administrator"];
  [self on: l button: @"first" title: @"Set up…" action: @selector(startCompany:) tag: 0];
  [lines addSubview: l];
  l = [self person: @"Allow it for a vault" under: any ? @"With the code that’s on every piece"
    : @"You own no shared vault that doesn’t allow it yet"];
  [[self on: l button: @"first" title: @"Allow…" action: @selector(allowCompany:) tag: 0] setEnabled: any];
  [lines addSubview: l];
  l = [self person: @"Let someone in" under: @"Two administrators type their pieces here"];
  [self on: l button: @"first" title: @"Start…" action: @selector(useCompany:) tag: 0];
  [lines addSubview: l];
  (void)[self footOf: card made: @"company-foot"];
}

/* Whether this is still the time and place to go on. */
- (BOOL) isHere
{
  return [_vault isUnlocked] && [_window screenOwner] == self;
}

/* ---- Setting it up ---- */

static NSString *const aboutPiece = @"For one administrator to write down with its code, while nobody else"
  @" looks. It’s only shown once, and any two pieces work.";

- (IBAction) startCompany: (id)sender
{
  VKServer *server = [self server];

  [self.companyInvitation setStringValue: @""];
  [self ask: self.companyStart first: self.companyInvitation then: ^{
    NSString *invitation = [self.companyInvitation stringValue];
    NSInteger n = [[self.companyPieces labelForSegment: [self.companyPieces selectedSegment]] integerValue];

    [self.companyInvitation setStringValue: @""];
    [server startCompanyWithInvitation: invitation pieces: n done: ^(VKCompany *c, NSError *error) {
      if ([self isHere] && [self check: c != nil error: error])
        [self showPiece: 0 of: c];
    }];
  }];
}

- (void) showPiece: (NSInteger)i of: (VKCompany *)c { [self showPiece: i of: c saying: aboutPiece]; }

- (void) showPiece: (NSInteger)i of: (VKCompany *)c saying: (NSString *)words
{
  NSString *title = [NSString stringWithFormat: @"Piece %ld of %ld", (long)i + 1, (long)c.pieceCount];

  if (i >= c.pieceCount)
    {
      [self.companyPieceText setStringValue: @""];
      [_vault say: @"Company recovery is set up."];
      [self showCode: c.code titled: @"The code on every piece" text: @"Whoever owns a vault needs it to"
        @" allow this. It isn’t secret."];
      return;
    }
  [self.companyPiece setTitle: title];
  [self.companyPiece setText: words];
  [self.companyCodeText setStringValue: c.code];
  [self.companyPieceText setStringValue: inLines([c pieceAtIndex: i])];
  [self.companyPiece beginForWindow: _window completion: ^(NSButton *b) {
    [self.companyPieceText setStringValue: @""];
    if (b == nil || ![self->_vault isUnlocked])
      return;
    if (b != self.companyPrint)
      {
        [self soon: ^{ [self showPiece: i + 1 of: c]; }];
        return;
      }
    /* It stays up until it's known to be on paper. */
    VTPrintText([NSString stringWithFormat: @"\n\n\n    Vault company recovery, piece %ld of %ld\n\n"
      @"    Code\n    %@\n\n    Piece\n    %@\n\n    Any two pieces can let someone into the vaults that allow it.\n"
      @"    Keep this paper somewhere safe, and show it to nobody.\n",
      (long)i + 1, (long)c.pieceCount, c.code,
      [inLines([c pieceAtIndex: i]) stringByReplacingOccurrencesOfString: @"\n" withString: @"\n    "]],
      ^(BOOL ok) {
      if (![self isHere])
        return;
      [self showPiece: i of: c saying: ok ? @"It’s sent to your printer. Check that you can read it before you go on."
        : @"It couldn’t be printed. Write it down instead: it’s only shown once."];
    });
  }];
  /* It's only shown once, so Escape does nothing here, and doesn't print. */
  [self.companyPrint setKeyEquivalent: @""];
  /* Opening it shows every button. */
  [self.companyPrint setHidden: !VTCanPrint()];
}

/* ---- Allowing it ---- */

static NSString *const aboutCompany = @"Your company split its recovery key into pieces, and gave them to its"
  @" administrators. Any two of them can then let someone in, who can read everything in the vault. Everyone in it"
  @" sees that. Two who also have the server’s data could read it without anyone seeing.";

- (IBAction) allowCompany: (id)sender
{
  [self.companyAllowField setStringValue: @""];
  [self fill: self.companyVault titles:
    [[self vaultsWithoutCompany: [self server]] valueForKey: @"name"]];
  [self allowCompanySaying: aboutCompany];
}

- (void) allowCompanySaying: (NSString *)words
{
  NSArray *all = [self vaultsWithoutCompany: [self server]];

  [self.companyAllow setText: words];
  [self ask: self.companyAllow first: self.companyAllowField then: ^{
    NSInteger i = [self.companyVault indexOfSelectedItem];
    VKVaultInfo *v = i >= 0 && i < (NSInteger)[all count] ? all[(NSUInteger)i] : nil;

    if (v == nil)
      return;
    [self->_vault letPerson: [self.companyAllowField stringValue] named: @"Company" as: VKRoleRecovery
                  intoVault: v.key done: ^(NSError *error) {
      if (![self isHere])
        return;
      if (error == nil)
        [self->_vault say: [NSString stringWithFormat: @"Your company can recover %@ now.", v.name]];
      else if ([TRDialog shownDialogForWindow: self->_window] == nil && [self->_panel isEqual: @"company"])
        [self allowCompanySaying: [NSString stringWithFormat: @"%@\n\n%@", [error localizedDescription], aboutCompany]];
      else
        (void)[self check: NO error: error];
      [self rebuildLater];
    }];
  }];
}

/* ---- Letting someone in ---- */

- (IBAction) useCompany: (id)sender
{
  [self.companyInPiece setStringValue: @""];
  [self.companyInCode setStringValue: @""];
  [self askPiece: nil saying: @"Type your piece while nobody else looks, and the code that’s with it."];
}

/* The first administrator's, and then the second's. */
- (void) askPiece: (NSString *)first saying: (NSString *)words
{
  VKServer *server = [self server];

  [self.companyIn setTitle: first == nil ? @"The first administrator" : @"The second administrator"];
  [self.companyIn setText: words];
  [(TRBoxView *)[self.companyInCodeRow superview] setHidden: first != nil forSubview: self.companyInCodeRow];
  [self ask: self.companyIn first: first == nil && [[self.companyInCode stringValue] length] == 0
    ? self.companyInCode : self.companyInPiece then: ^{
    NSString *piece = [self.companyInPiece stringValue];

    if (![VKCompany isPiece: piece])
      {
        /* What was typed stays, to be put right. */
        [self askPiece: first saying: @"That isn’t a whole piece. Check it for a mistake."];
        return;
      }
    [self.companyInPiece setStringValue: @""];
    if (first == nil)
      {
        [self askPiece: piece saying: @"Now yours. Type it while nobody else looks."];
        return;
      }
    [server openCompanyWithCode: [self.companyInCode stringValue] piece: first piece: piece
                           done: ^(VKCompany *c, NSError *error) {
      if (![self isHere] || ![self check: c != nil error: error])
        return;
      if ([c.people count] == 0)
        [self->_vault say: @"Those pieces are right, but no vault allows it yet."];
      else
        [self askWhoFrom: c typed: @"" saying: @"Choose whose vaults, and who gets into them."];
    }];
  }];
}

- (void) askWhoFrom: (VKCompany *)c typed: (NSString *)typed saying: (NSString *)words
{
  NSArray<VKPerson *> *all = c.people;
  NSMutableArray *titles = [NSMutableArray array];
  VKServer *server = [self server];

  for (VKPerson *p in all)
    [titles addObject: [NSString stringWithFormat: @"%@: %@", p.code,
      [[[c vaultsOf: p] valueForKey: @"name"] componentsJoinedByString: @", "]]];
  [self fill: self.companyLost titles: titles];
  [self.companyWho setText: words];
  [self.companyNewField setStringValue: typed];
  [self ask: self.companyWho first: self.companyNewField then: ^{
    NSInteger i = [self.companyLost indexOfSelectedItem];
    NSString *code = [self.companyNewField stringValue];
    NSArray *vaults = i >= 0 && i < (NSInteger)[all count] ? [c vaultsOf: all[(NSUInteger)i]] : @[];
    NSString *names = [[vaults valueForKey: @"name"] componentsJoinedByString: @", "];

    NSMutableOrderedSet *others = [NSMutableOrderedSet orderedSet];
    NSMutableString *text;

    text = [NSMutableString stringWithFormat: @"%@ will be an owner of: %@. They can read"
      @" everything there, and everyone in those vaults will see it.", code, names];
    /* The pieces can't tell whether the server shows the vaults as they were
       before someone was removed. People can. */
    for (VKVaultInfo *v in vaults)
      [others addObjectsFromArray: [v.people valueForKey: @"code"]];
    [others removeObject: c.code];
    [text appendFormat: @"\n\nIn them now: %@. If one of these has left, stop and ask who runs the server.",
      [[others array] componentsJoinedByString: @", "]];
    [self.companySure setText: text];
    [self ask: self.companySure then: ^{
      [server company: c letPerson: code intoVaults: vaults done: ^(NSError *error) {
        if (![self isHere])
          return;
        if (error == nil)
          [self->_vault say: @"They’re in. Their app shows it the next time it syncs."];
        else if ([TRDialog shownDialogForWindow: self->_window] == nil)
          [self askWhoFrom: c typed: code saying: [error localizedDescription]];
        else
          (void)[self check: NO error: error];
      }];
    }];
  }];
}

@end
