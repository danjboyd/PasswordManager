/* The servers: all of them, one of them, and one more. */
#import "VMPage.h"
#import "VMMain.h"

@implementation VMServers
{
  NSString *_shown;              /* one server's key, or nil for all */
  NSString *_name, *_address;    /* one that's being added */
}

- (NSString *) state
{
  NSMutableString *s = [NSMutableString stringWithFormat: @"%@|%@|%@|%d|%d\n", _shown, _name, _address,
    [self.vault isSigningIn], [self.vault bringsServers]];

  for (VKServer *v in [self.vault servers])
    {
      [s appendFormat: @"%@|%@|%@|%@%d|%@|%ld|%d\n", v.key, v.title, v.stateText, v.problem, v.isStrange, v.address, (long)v.state,
        v.hasRecoveryCode];
      for (VKDevice *d in v.devices)
        [s appendFormat: @"  %@|%@\n", d.key, d.name];
    }
  return s;
}

- (void) show: (NSString *)key
{
  _shown = [key copy];
  _name = _address = nil;
  [self refresh];
}

- (void) draw
{
  NSArray *all = [self.vault servers];
  VKServer *one = _shown != nil ? [self.vault serverForKey: _shown] : nil;

  if (_name != nil)
    [self drawAdding];
  else if (one != nil && one.address != nil)
    [self drawOne: one];
  else if ([all count] == 1 && [[all firstObject] address] == nil)
    [self drawNone: [all firstObject]];
  else
    [self drawAll: all];
}

/* ---- All of them ---- */

- (void) waysIn: (VKServer *)s
{
  NSButton *work = [self button: @"Sign in…" about: @"with a work account" act: ^{ [self connectWork: s]; }];

  [work setEnabled: ![self.vault isSigningIn]];
  [self line: @"I have an invitation" under: @"A link from whoever runs the server" buttons: @[
    [self button: @"Use it…" about: nil act: ^{ [self invite: s]; }]]];
  [self line: @"I have a work account" under: @"Your company’s own sign-in, in your browser" buttons: @[work]];
}

- (void) drawNone: (VKServer *)s
{
  [self heading: @"Not connected" back: nil];
  [self words: @"Your passwords are on this Mac only. With a server they’re on all your devices, and you can"
    @" share some of them. It can’t read any."];
  if ([s.problem length] > 0)
    [self words: s.problem];
  [self waysIn: s];
  [self line: @"I had this vault on a server before" under: @"With your recovery code" buttons: @[
    [self button: @"Connect again…" about: nil act: ^{ [self again: s]; }]]];
}

- (void) drawAll: (NSArray *)all
{
  BOOL brings = [self.vault bringsServers];

  [self heading: @"Servers" back: nil];
  for (VKServer *v in all)
    {
      NSString *key = v.key;

      if (v.isElsewhere)
        [self line: v.title under: @"Only on your other devices" buttons: @[
          [self button: @"Connect…" about: v.title act: ^{
            self->_name = v.title;
            self->_address = v.address;
            [self refresh];
          }],
          [self button: @"Remove…" about: v.title act: ^{ [self drop: v]; }]]];
      else
        [self line: v.title under: [v.problem length] > 0 ? v.problem : v.stateText buttons: @[
          [self button: @"Open" about: v.title act: ^{ [self show: key]; }]]];
    }
  [self line: @"Another server" under: @"Such as one at work beside one at home" buttons: @[
    [self button: @"Add…" about: @"another server" act: ^{ [self add]; }]]];
  if ([all count] > 1)
    [self line: @"Bring my servers with me" under: brings ? @"On. Your other devices know this list"
      : @"Off. Only this Mac knows this list" buttons: @[
      [self button: brings ? @"Turn off" : @"Turn on" about: @"Bring my servers with me" act: ^{
        NSError *e = nil;

        if (![self.vault bringServers: !brings error: &e])
          [self told: e else: @""];
        [self refresh];
      }]]];
}

- (void) add
{
  [self ask: @"Add another server" text: @"What do you call it? The name is shown under the passwords that are there."
     labels: @[@"Name"] values: nil either: nil go: @"Go on" then: ^(NSArray *t, NSInteger i) {
    (void)i;
    for (VKServer *v in [self.vault servers])
      if ([v.title caseInsensitiveCompare: t[0]] == NSOrderedSame)
        {
          [self.vault say: @"You call another server that. Give it a different name."];
          return;
        }
    if ([t[0] length] > 80)
      {
        [self.vault say: @"Give it a name of up to 80 letters, such as Work."];
        return;
      }
    self->_name = t[0];
    self->_address = nil;
    [self refresh];
  }];
}

/* ---- One more ---- */

- (void) drawAdding
{
  NSString *name = _name;

  [self heading: name back: ^{ [self show: nil]; }];
  if (_address == nil)
    {
      [self words: @"Your passwords stay where they are. You can move some to this server afterwards."];
      [self waysIn: nil];
    }
  else
    [self words: [NSString stringWithFormat: @"Your other devices use it, at %@.", _address]];
  [self line: @"Another device of mine uses it" under: @"You type a code there" buttons: @[
    [self button: @"Get a code…" about: nil act: ^{ [self pair: name]; }]]];
  [self line: @"I have its recovery code" under: @"If you have no such device any more" buttons: @[
    [self button: @"Use it…" about: @"its recovery code" act: ^{ [self recover: name]; }]]];
}

/* It's there, or it isn't. */
- (void) added: (NSString *)name error: (NSError *)error
{
  if (![self.vault isUnlocked])
    return;
  if (error == nil)
    [self show: nil];
  [self told: error else: [NSString stringWithFormat: @"Connected to %@.", name]];
}

- (void) connected: (NSError *)error
{
  [self told: error else: @"Connected. Your passwords are being sent, encrypted."];
}

/* `s` is the one that isn't connected yet, or nil for one more. */
- (void) invite: (VKServer *)s
{
  NSString *name = _name;

  [self ask: @"Connect a server" text: @"Paste the invitation its administrator gave you." labels: @[@"Invitation"]
     values: nil either: nil go: @"Connect" then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self.vault say: @"Connecting…"];
    if (s != nil)
      [s joinWithInvitation: t[0] done: ^(NSError *e) { [self connected: e]; }];
    else
      [self.vault joinWithInvitation: t[0] as: name done: ^(NSError *e) { [self added: name error: e]; }];
  }];
}

- (void) connectWork: (VKServer *)s
{
  NSString *name = _name;

  [self ask: @"Sign in at work" text: @"Your company’s own page opens in your browser. Ask your administrator for"
    @" the server’s address." labels: @[@"Server’s address"] values: nil either: nil go: @"Go on"
       then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self meet: t[0] words: @"Your administrator can read you this" then: ^(NSString *print) {
      [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
        if (s != nil)
          [s signInTo: t[0] fingerprint: print open: open done: done];
        else
          [self.vault signInTo: t[0] fingerprint: print as: name open: open done: done];
      } done: ^(NSError *e) {
        if (s != nil)
          [self connected: e];
        else
          [self added: name error: e];
      }];
    }];
  }];
}

- (void) again: (VKServer *)s
{
  [self ask: @"Connect again" text: @"For passwords you brought back with a recovery code. The server knows them by"
    @" that code." labels: @[@"Server’s address", @"Recovery code"] values: nil either: nil go: @"Connect"
       then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self meet: t[0] words: @"An invitation from its administrator ends with this" then: ^(NSString *print) {
      [s reconnectTo: t[0] fingerprint: print recoveryCode: t[1] done: ^(NSError *e) { [self connected: e]; }];
    }];
  }];
}

- (void) pair: (NSString *)name
{
  [self ask: @"Get a code" text: @"The server’s address. It’s on your other device, in its settings."
     labels: @[@"Server’s address"] values: _address != nil ? @[_address] : nil either: nil go: @"Show the code"
       then: ^(NSArray *t, NSInteger i) {
    NSWindow *w = [[self view] window];
    __block NSAlert *shown = nil;
    __block BOOL stopped = NO;

    (void)i;
    [self.vault pairWithServer: t[0] as: name showCode: ^(NSString *code) {
      NSAlert *a = [NSAlert new];

      [a setMessageText: code];
      [a setInformativeText: @"Type this on your other device, where it says Let a device in. It works once, for"
        @" 10 minutes."];
      [a addButtonWithTitle: @"Stop"];
      shown = a;
      [a beginSheetModalForWindow: w completionHandler: ^(NSModalResponse r) {
        shown = nil;
        if (r != NSAlertFirstButtonReturn)
          return;
        stopped = YES;
        [self.vault stopPairing];
      }];
    } done: ^(NSError *e) {
      if (shown != nil)
        [w endSheet: [shown window] returnCode: NSModalResponseCancel];
      if (stopped && e != nil)
        [self.vault say: @"Nothing was changed."];
      else
        [self added: name error: e];
    }];
  }];
}

- (void) recover: (NSString *)name
{
  [self ask: @"Use its recovery code" text: @"The one you made for this server, not another’s."
     labels: @[@"Server’s address", @"Recovery code"] values: @[_address ?: @""] either: nil go: @"Go on"
       then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [self meet: t[0] words: @"An invitation from its administrator ends with this" then: ^(NSString *print) {
      [self.vault say: @"Fetching your passwords…"];
      [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
        [self.vault recoverFromServer: t[0] fingerprint: print recoveryCode: t[1] as: name open: open done: done];
      } done: ^(NSError *e) { [self added: name error: e]; }];
    }];
  }];
}

/* ---- One of them ---- */

- (void) drawOne: (VKServer *)s
{
  BOOL several = [[self.vault servers] count] > 1, works = s.state == VKSyncDone;
  NSMutableArray *foot = [NSMutableArray array];
  NSButton *b;

  [self heading: s.title back: ^{ [self show: nil]; }];
  if ([s.problem length] > 0)
    [self words: s.problem];
  if (s.isStrange)
    {
      [self words: s.strangeText];
      [self line: @"Certificate" under: @"Not the one from before" buttons: @[
        [self button: @"Compare…" about: @"the certificate" act: ^{ [self compare: s]; }]]];
    }
  [self line: s.stateText under: s.address buttons: @[s.state == VKSyncSignIn
    ? [self button: @"Sign in at work…" about: nil act: ^{ [self signInAgain: s]; }]
    : [self button: @"Sync now" about: nil act: ^{ [s syncNow]; }]]];
  [self line: @"Name" under: s.hasName ? s.title : @"None yet" buttons: @[
    [self button: @"Rename…" about: @"the server" act: ^{ [self rename: s]; }]]];
  [self line: @"Your sharing code" under: s.personCode buttons: @[[self button: @"Show…" about: @"your sharing code" act: ^{
    VMShowPersonCode([[self view] window], s);
  }], [self button: @"Copy" about: @"your sharing code" act: ^{
    [self.vault copyText: s.personCode named: @"Your sharing code" error: NULL];
  }]]];
  if (several)
    [self line: @"Recovery code" under: s.hasRecoveryCode ? @"You have one for this server" : @"None yet for this server"
       buttons: @[[self button: @"New code…" about: nil act: ^{
      VMShowNewCode([[self view] window], s, ^(NSString *problem) {
        if ([problem length] > 0)
          [self.vault say: problem];
        [self refresh];
      });
    }]]];
  for (VKDevice *d in s.devices)
    {
      b = [self button: @"Remove…" about: d.name act: ^{ [self remove: d from: s]; }];
      [b setEnabled: works];
      [self line: d.name under: d.isThis ? @"This Mac" : d.isRecoveryCode ? @"On paper" : @"" buttons: d.isThis ? @[] : @[b]];
    }
  if (s.state == VKSyncRestored)
    [foot addObject: [self button: @"Send my changes again…" about: nil act: ^{
      [self ask: @"Send your changes again?" text: @"Do this only if whoever runs the server says that it was put back"
        @" from a backup." go: @"Send them again" destroys: NO then: ^{ [s confirmRestored]; }];
    }]];
  else if (s.state != VKSyncSignIn)
    {
      b = [self button: @"Let a device in…" about: nil act: ^{ [self letIn: s]; }];
      [b setEnabled: works];
      [foot addObject: b];
    }
  if (!s.isMain)
    [foot addObject: [self button: @"Remove this server…" about: nil act: ^{ [self drop: s]; }]];
  [self buttons: foot];
}

- (void) rename: (VKServer *)s
{
  [self ask: @"Rename the server" text: @"Only you see it, on all your devices." labels: @[@"Name"]
     values: @[s.hasName ? s.title : @""] either: nil go: @"Rename" then: ^(NSArray *t, NSInteger i) {
    NSError *e = nil;

    (void)i;
    if (![self.vault callServer: s.key name: t[0] error: &e])
      [self told: e else: @""];
    [self refresh];
  }];
}

- (void) compare: (VKServer *)s
{
  [self meet: s.address words: @"A new invitation from whoever runs it ends with this" then: ^(NSString *print) {
    VKDone done = ^(NSError *e) { [self told: e else: @"Your server is trusted again."]; };

    if ([print length] > 0)
      [s trust: print done: done];
    else
      [self ask: @"Is this your server?" text: s.publicText go: @"They told me" destroys: NO
           then: ^{ [s trustPublic: done]; }];
  }];
}

- (void) signInAgain: (VKServer *)s
{
  [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
    [s signInTo: nil fingerprint: @"" open: open done: done];
  } done: ^(NSError *e) { [self told: e else: @"Signed in."]; }];
}

- (void) letIn: (VKServer *)s
{
  [self ask: @"Let a device in" text: @"Type the code that your other device shows." labels: @[@"Code"] values: nil
     either: nil go: @"Go on" then: ^(NSArray *t, NSInteger i) {
    (void)i;
    [s findComputerWithCode: t[0] done: ^(VKAsking *who, NSError *error) {
      if (who == nil)
        {
          [self told: error else: @""];
          return;
        }
      [self ask: [NSString stringWithFormat: @"Let “%@” in?", who.name]
           text: @"It will be able to read all your passwords." go: @"Let it in" destroys: NO then: ^{
        [s letIn: who done: ^(NSError *e) {
          [self told: e else: [NSString stringWithFormat: @"“%@” is in.", who.name]];
        }];
      }];
    }];
  }];
}

- (void) remove: (VKDevice *)d from: (VKServer *)s
{
  NSString *text = d.isRecoveryCode ? @"The code on paper stops working. Make a new one if you have no other."
    : @"It gets nothing new from now on. It may still hold what it had, so if it’s lost, change the passwords that matter.";

  if ([d.letIn count] > 0)
    text = [text stringByAppendingFormat: @" It let in “%@”. If you don’t know that one, remove it too.",
      [d.letIn componentsJoinedByString: @"” and “"]];
  [self ask: [NSString stringWithFormat: @"Remove “%@”?", d.name] text: text go: @"Remove" destroys: YES then: ^{
    [s removeDevice: d.key done: ^(NSError *e) {
      [self told: e else: [NSString stringWithFormat: @"Removed “%@”.", d.name]];
    }];
  }];
}

- (void) drop: (VKServer *)s
{
  NSString *text;

  if (s.isElsewhere)
    text = @"It goes off the list on all your devices. Those that use it go on doing so.";
  else
    switch (s.loss)
      {
      case VKLossUnsent:
        text = @"Some changes haven’t been sent there yet. They would be lost.";
        break;
      case VKLossAlone:
        text = @"No other device of yours uses it and there’s no recovery code for it. You could never open the"
          @" passwords there again.";
        break;
      case VKLossClosed:
        text = @"Its file on this Mac doesn’t open, so nobody can tell whether something in it hasn’t been sent.";
        break;
      default:
        text = @"Its passwords leave this Mac. They stay on the server and on your other devices. To come back you"
          @" need one of those, or its recovery code.";
        break;
      }
  [self ask: [NSString stringWithFormat: @"Remove “%@”?", s.title] text: text go: @"Remove" destroys: YES then: ^{
    NSError *e = nil;

    if ([self.vault removeServer: s.key error: &e])
      [self show: nil];
    else
      [self told: e else: @""];
  }];
}

@end
