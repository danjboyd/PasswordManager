/* The cards for the server and computers, for locking, and for Health. */
#import "VTMainPrivate.h"

@implementation VTMain (Panels)

- (NSView *) sentence: (NSString *)words
{
  NSView *l = [self make: @"report-line"];

  [VTFind(l, @"words") setStringValue: words];
  return l;
}

/* A line with a word, a value and perhaps a button. */
- (NSView *) fact: (NSString *)key value: (NSString *)value button: (NSString *)title
           action: (SEL)action tag: (NSInteger)tag
{
  NSView *l = [self make: @"fact"];
  NSButton *b = VTFind(l, @"act");

  [VTFind(l, @"key") setStringValue: key];
  [VTFind(l, @"value") setStringValue: value];
  VTHide(l, @"act", title == nil);
  if (title != nil)
    {
      [b setTitle: title];
      [b setTarget: self];
      [b setAction: action];
      [b setTag: tag];
      [b tr_setAccessibilityLabel: [NSString stringWithFormat: @"%@ %@", title, value]];
    }
  return l;
}

- (void) buildPanel
{
  if ([_panel isEqual: @"server"])
    [self buildServer];
  else if ([_panel isEqual: @"locking"])
    [self buildLocking];
  else
    [self buildHealth];
}

/* ---- The server and the computers ---- */

- (void) buildServer
{
  NSView *card = [self cardTitled: @"Server" kind: VKKindLogin], *foot;
  TRBoxView *lines = VTFind(card, @"lines");
  NSString *address = [_vault serverAddress];
  NSArray *all = [_vault devices];
  BOOL restored = [_vault syncState] == VKSyncRestored;
  BOOL work = [_vault syncState] == VKSyncSignIn;
  /* The server has to hear of a removal. Without one, nobody has to. */
  BOOL works = address == nil || [_vault syncState] == VKSyncDone;
  NSInteger n = 0;

  if (address == nil)
    {
      [lines addSubview: [self sentence: @"Your passwords are on this computer only. A server"
        @" keeps them the same on all your computers. It can’t read them."]];
      [lines addSubview: [self sentence: @"Ask whoever runs one for an invitation."]];
    }
  else
    {
      [lines addSubview: [self fact: @"Address" value: address button: nil action: NULL tag: 0]];
      [lines addSubview: [self fact: @"State" value: [_vault syncText] button: nil action: NULL tag: 0]];
      if ([[_vault syncProblem] length] > 0)
        [lines addSubview: [self sentence: [_vault syncProblem]]];
    }
  for (VKDevice *d in all)
    {
      NSString *key = d.isThis ? @"This computer" : d.isRecoveryCode ? @"On paper" : @"Computer";

      if ([all count] > 1 || address != nil)
        {
          NSView *l = [self fact: key value: d.name button: d.isThis ? nil : @"Remove…"
                          action: @selector(removeComputer:) tag: n];

          [(NSButton *)VTFind(l, @"act") setEnabled: works];
          [lines addSubview: l];
        }
      n++;
    }
  foot = [self make: address == nil ? @"alone-foot" : @"server-foot"];
  VTAim(foot, self, 0);
  if (address != nil)
    {
      VTHide(foot, @"letInButton", restored || work);
      VTHide(foot, @"sendBackButton", !restored);
      VTHide(foot, @"workButton", !work);
      [(NSButton *)VTFind(foot, @"workButton") setEnabled: ![_vault isSigningIn]];
      [(NSButton *)VTFind(foot, @"letInButton") setEnabled: works];
    }
  [VTFind(card, @"foot") addSubview: foot];
}

/* A question with a field, and the keyboard in the field. */
- (void) ask: (TRDialog *)d first: (NSTextField *)field then: (void (^)(void))act
{
  [self ask: d then: act];
  [[field window] makeFirstResponder: field];
}

/* What's in a field, which is then emptied. */
static NSString *
take(NSTextField *f)
{
  NSString *s = [[f stringValue] stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];

  [f setStringValue: @""];
  return s;
}

- (IBAction) useInvitation: (id)sender
{
  [self.invitationField setStringValue: @""];
  [self ask: self.invitation first: self.invitationField then: ^{
    [self->_vault joinWithInvitation: take(self.invitationField) done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Connected. Your passwords are being sent, encrypted."];
      [self rebuildLater];
    }];
  }];
}

- (IBAction) connectAgain: (id)sender
{
  [self.recoveryField setStringValue: @""];
  [self ask: self.reconnect first: self.addressField then: ^{
    NSString *address = [self.addressField stringValue], *code = take(self.recoveryField);

    [self->_vault meetServer: address done: ^(NSString *print, NSError *error) {
      if (![self check: print != nil error: error])
        return;
      if ([print length] == 0)
        {
          [self reconnectTo: address fingerprint: print code: code];
          return;
        }
      [self.fingerprint setText: [NSString stringWithFormat: @"Its certificate is its own, so"
        @" compare it. An invitation from its administrator ends with this:\n\n%@", grouped(print)]];
      [self ask: self.fingerprint then: ^{
        [self reconnectTo: address fingerprint: print code: code];
      }];
    }];
  }];
}

/* In fours, to compare by eye. */
static NSString *
grouped(NSString *s)
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSUInteger i = 0; i < [s length]; i += 4)
    [a addObject: [s substringWithRange: NSMakeRange(i, MIN(4, [s length] - i))]];
  return [a componentsJoinedByString: @" "];
}

- (void) reconnectTo: (NSString *)address fingerprint: (NSString *)print code: (NSString *)code
{
  [_vault reconnectTo: address fingerprint: print recoveryCode: code done: ^(NSError *error) {
    if ([self check: error == nil error: error])
      [self->_vault say: @"Connected again."];
    [self rebuildLater];
  }];
}

- (IBAction) syncNow: (id)sender
{
  [_vault syncNow];
}

- (IBAction) sendBack: (id)sender
{
  [self ask: self.putBack then: ^{ [self->_vault confirmRestoredServer]; }];
}

- (IBAction) signInAtWork: (id)sender
{
  __block BOOL opened = YES;

  [_vault signInTo: nil fingerprint: @"" open: ^(NSString *url) {
    [self->_vault say: @"Sign in on the page that opened in your browser."];
    [self openPage: [NSURL URLWithString: url] failed: ^{
      opened = NO;
      [self->_vault stopSignIn];
    }];
  } done: ^(NSError *error) {
    if (!opened)
      [self->_vault say: @"No browser could be opened to sign in with."];
    else if ([self check: error == nil error: error])
      [self->_vault say: @"Signed in."];
    [self rebuildLater];
  }];
}

- (IBAction) letInComputer: (id)sender
{
  [self.letInField setStringValue: @""];
  [self ask: self.letIn first: self.letInField then: ^{
    [self->_vault findComputerWithCode: take(self.letInField) done: ^(VKAsking *c, NSError *error) {
      if (![self check: c != nil error: error])
        return;
      [self.letInAsk setTitle: [NSString stringWithFormat: @"Let “%@” in?", c.name]];
      [self ask: self.letInAsk then: ^{
        [self->_vault letIn: c done: ^(NSError *why) {
          if ([self check: why == nil error: why])
            [self->_vault say: [NSString stringWithFormat: @"“%@” is in.", c.name]];
          [self rebuildLater];
        }];
      }];
    }];
  }];
}

- (IBAction) removeComputer: (id)sender
{
  NSArray *all = [_vault devices];
  NSUInteger i = (NSUInteger)[sender tag];
  VKDevice *d = i < [all count] ? all[i] : nil;

  if (d == nil || d.isThis)
    return;
  [self.removeComputer setTitle: [NSString stringWithFormat: @"Remove “%@”?", d.name]];
  [self.removeComputer setText: d.isRecoveryCode
    ? @"The code on paper stops working. Make a new one if you have no other."
    : @"It gets nothing new from now on. It may still hold what it had, so if it’s lost,"
      @" change the passwords that matter."];
  if ([d.letIn count] > 0)
    [self.removeComputer setText: [[self.removeComputer text] stringByAppendingFormat:
      @" It let in “%@”. If you don’t know that one, remove it too.",
      [d.letIn componentsJoinedByString: @"” and “"]]];
  [self ask: self.removeComputer then: ^{
    [self->_vault removeDevice: d.key done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: [NSString stringWithFormat: @"Removed “%@”.", d.name]];
      [self rebuildLater];
    }];
  }];
}

/* ---- Locking ---- */

static const NSTimeInterval lockTimes[] = { 60, 300, 900, 3600 };

- (void) buildLocking
{
  NSView *card = [self cardTitled: @"Locking" kind: VKKindLogin], *l = [self make: @"lock-after"];
  TRBoxView *lines = VTFind(card, @"lines");
  NSSegmentedControl *times = VTFind(l, @"lockChooser");
  NSArray *also = [self.watch notices];

  for (NSInteger i = 0; i < 4; i++)
    if (lockTimes[i] <= [_vault lockAfter])
      [times setSelectedSegment: i];
  [times setTarget: self];
  [lines addSubview: l];
  [lines addSubview: [self fact: @"Passphrase" value: @"For this computer only" button: @"Change…"
                         action: @selector(changePassphrase:) tag: 0]];
  [lines addSubview: [self fact: @"Recovery code" value: [_vault hasRecoveryCode] ? @"You have one"
                         : @"None yet" button: @"New code…" action: @selector(makeRecoveryCode:) tag: 0]];
  [lines addSubview: [self fact: @"Saved copy" value: [_vault hasSavedCopy] ? @"You have one"
                         : @"None yet" button: @"Save a copy…" action: @selector(saveCopy:) tag: 0]];
  /* Only what this computer really tells us. */
  if ([also count] > 0)
    [lines addSubview: [self sentence: [NSString stringWithFormat: @"It also locks when %@.",
      [also componentsJoinedByString: @" or "]]]];
}

- (IBAction) pickLockAfter: (id)sender
{
  NSInteger i = [(NSSegmentedControl *)sender selectedSegment];
  NSError *error = nil;

  if (i >= 0 && i < 4)
    (void)[self check: [_vault rememberLockAfter: lockTimes[i] error: &error] error: error];
}

- (void) typedInPanel: (NSTextField *)field text: (NSString *)text
{
  NSString *s = [VKVault strengthText: text];

  [self.changedAdvice setStringValue: s];
}

- (IBAction) changePassphrase: (id)sender
{
  [self clearPanelFields];
  [self.changedField setDelegate: self];
  [self ask: self.passphrase first: self.currentField then: ^{
    /* Not trimmed: a space may be part of it. */
    NSString *now = [self.currentField stringValue], *new = [self.changedField stringValue];
    BOOL same = [new isEqual: [self.changedAgainField stringValue]];

    [self clearPanelFields];
    if ([new length] == 0 || !same)
      {
        [self->_vault say: same ? @"Type a new passphrase. Nothing was changed."
          : @"The two new ones don’t match. Nothing was changed."];
        return;
      }
    [self->_vault say: @"Changing it…"];
    [self->_vault changePassphrase: now to: new done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Your passphrase is changed."];
    }];
  }];
}

/* ---- Health ---- */

- (void) buildHealth
{
  NSView *card = [self cardTitled: @"Health" kind: VKKindLogin];
  TRBoxView *lines = VTFind(card, @"lines");

  if (_risks == nil)
    {
      [lines addSubview: [self sentence: @"Looking at every password…"]];
      [_vault checkHealth: ^(NSArray *all, NSError *error) {
        if (![self->_vault isUnlocked] || ![self->_panel isEqual: @"health"])
          return;
        if (![self check: all != nil error: error])
          return;
        self->_risks = all;
        [self rebuildLater];
      }];
      return;
    }
  if ([_risks count] == 0)
    {
      [lines addSubview: [self sentence: @"Nothing to fix. No password is reused, easy to guess"
        @" or older than three years."]];
      return;
    }
  [lines addSubview: [self sentence: [_risks count] == 1 ? @"One password could be better."
    : [NSString stringWithFormat: @"%lu passwords could be better.", (unsigned long)[_risks count]]]];
  /* The ones that are only old can wait. */
  for (int late = 0; late < 2; late++)
    for (VKRisk *r in _risks)
      if ((r.reused || r.weak) != (late == 1))
        [lines addSubview: [self lineFor: r]];
}

- (NSView *) lineFor: (VKRisk *)r
{
  NSView *l = [self make: @"risk"];
  NSString *key = r.row.key;
  __weak VTMain *me = self;

  [VTFind(l, @"name") setStringValue: r.row.title];
  [VTFind(l, @"under") setStringValue: r.row.subtitle];
  VTHide(l, @"under", [r.row.subtitle length] == 0);
  VTHide(l, @"reused", !r.reused);
  VTHide(l, @"weak", !r.weak);
  VTHide(l, @"old", !r.old);
  [l tr_setAccessibilityLabel: r.row.title];
  [(TRBoxView *)l tr_setClickTarget: nil handler: ^{ [me selectKey: key]; }];
  return l;
}

@end
