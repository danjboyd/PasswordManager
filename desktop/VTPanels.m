/* The cards for the server and computers, for locking, and for Health. */
#import "VTMainPrivate.h"
#include "vault.h"

/* What's in a field, which is then emptied. */
static NSString *
take(NSTextField *f)
{
  NSString *s = [[f stringValue] stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];

  [f setStringValue: @""];
  return s;
}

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
  else if ([_panel isEqual: @"servers"])
    [self buildServers];
  else if ([_panel isEqual: @"add-server"])
    [self buildAddServer];
  else if ([_panel isEqual: @"locking"])
    [self buildLocking];
  else if ([_panel isEqual: @"update"])
    [self buildUpdate];
  else if ([_panel isEqual: @"vaults"])
    [self buildVaults];
  else if ([_panel isEqual: @"people"])
    [self buildPeople];
  else if ([_panel isEqual: @"company"])
    [self buildCompany];
  else if ([_panel isEqual: @"seen"])
    [self buildSeen];
  else if ([_panel isEqual: @"codes"])
    [self buildCodes];
  else
    [self buildHealth];
}

/* ---- The server and the computers ---- */

/* The one that the card is about. */
- (VKServer *) server
{
  VKServer *v = [_vault serverForKey: _panelServer ?: @""];

  return v ?: [_vault mainServer];
}

- (void) showServerWithKey: (NSString *)key
{
  _panelServer = [key copy];
  [self showPanel: @"server"];
}

- (IBAction) allServers: (id)sender
{
  _panelServer = nil;
  [self showPanel: [[_vault servers] count] > 1 ? @"servers" : @"server"];
}

/* The one a line's button is about, on the card with all of them. */
- (VKServer *) serverOf: (id)sender
{
  NSArray *all = [_vault servers];
  NSUInteger i = (NSUInteger)[sender tag];

  return i < [all count] ? all[i] : nil;
}

- (IBAction) openServer: (id)sender
{
  VKServer *v = [self serverOf: sender];

  if (v == nil)
    return;
  if (!v.isElsewhere)
    {
      [self showServerWithKey: v.key];
      return;
    }
  _newName = v.title;
  _newAddress = v.address;
  [self showPanel: @"add-server"];
}

/* All of them, for someone with several. */
- (void) buildServers
{
  NSView *card, *foot, *l;
  TRBoxView *lines;
  NSArray *all = [_vault servers];
  BOOL brings = [_vault bringsServers];
  NSInteger n = 0;

  if ([all count] < 2)
    {
      _panel = @"server";
      _panelServer = nil;
      [self buildServer];
      return;
    }
  card = [self cardTitled: @"Servers" kind: VKKindLogin];
  lines = VTFind(card, @"lines");
  for (VKServer *v in all)
    {
      NSString *host = [[NSURL URLWithString: v.address ?: @""] host] ?: @"";
      NSString *state = v.isElsewhere ? @"Only on your other computers" : v.stateText;

      l = [self person: v.title under: [host length] == 0 || [host isEqual: v.title] ? state
        : [NSString stringWithFormat: @"%@. %@", state, host]];
      [self on: l button: @"first" title: v.isElsewhere ? @"Connect…" : @"Open"
        action: @selector(openServer:) tag: n];
      if (v.isElsewhere)
        [self on: l button: @"second" title: @"Remove…" action: @selector(removeServer:) tag: n];
      [lines addSubview: l];
      n++;
    }
  l = [self person: @"Bring my servers with me" under: brings
    ? @"On. Your other computers know this list" : @"Off. Only this computer knows this list"];
  [self on: l button: @"first" title: brings ? @"Turn off" : @"Turn on"
    action: @selector(bringServers:) tag: brings ? 0 : 1];
  [lines addSubview: l];
  foot = [self make: @"servers-foot"];
  VTAim(foot, self, 0);
  [VTFind(card, @"foot") addSubview: foot];
}

- (IBAction) bringServers: (id)sender
{
  NSError *error = nil;

  (void)[self check: [_vault bringServers: [sender tag] == 1 error: &error] error: error];
  [self rebuildLater];
}

- (void) buildServer
{
  VKServer *server = [self server];
  BOOL several = [[_vault servers] count] > 1;
  NSView *card = [self cardTitled: several ? server.title : @"Server" kind: VKKindLogin], *foot;
  TRBoxView *lines = VTFind(card, @"lines");
  NSString *address = server.address;
  NSArray *all = server.devices;
  BOOL restored = server.state == VKSyncRestored;
  BOOL work = server.state == VKSyncSignIn;
  /* The server has to hear of a removal. Without one, nobody has to. */
  BOOL works = address == nil || server.state == VKSyncDone;
  NSInteger n = 0;

  if (address == nil && [server.problem length] == 0)
    {
      NSView *l;

      [VTFind(card, @"where") setStringValue: @"Not connected"];
      [lines addSubview: [self sentence: @"With a server, your passwords are on all your computers,"
        @" and you can share some of them. The server can’t read them."]];
      [self addWaysTo: lines];
      l = [self person: @"I had this vault on a server before" under: @"With your recovery code"];
      [self on: l button: @"first" title: @"Connect again…" action: @selector(connectAgain:) tag: 0];
      [lines addSubview: l];
    }
  else
    {
      if (several)
        [lines addSubview: [self fact: @"Name" value: server.title button: @"Rename…"
                               action: @selector(renameServer:) tag: 0]];
      if (address != nil)
        [lines addSubview: [self fact: @"Address" value: address button: nil action: NULL tag: 0]];
      [lines addSubview: [self fact: @"State" value: server.stateText button: nil action: NULL tag: 0]];
      if ([server.problem length] > 0)
        [lines addSubview: [self sentence: server.problem]];
      if (server.isStrange)
        {
          [lines addSubview: [self sentence: server.strangeText]];
          [lines addSubview: [self fact: @"Certificate" value: @"Not the one from before"
                                 button: @"Compare…" action: @selector(compareCertificate:) tag: 0]];
        }
    }
  if (several && address != nil)
    {
      [lines addSubview: [self fact: @"Your code" value: @"For others here to add you"
                             button: @"Show…" action: @selector(serverCode:) tag: 0]];
      [lines addSubview: [self fact: @"Recovery code" value: server.hasRecoveryCode ? @"You have one"
                             : @"None yet" button: @"New code…" action: @selector(makeRecoveryCode:) tag: 0]];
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
  if (address != nil && !several)
    {
      NSView *l = [self person: @"Another server" under: @"Such as one at work beside one at home"];

      [self on: l button: @"first" title: @"Add…" action: @selector(addServer:) tag: 0];
      [lines addSubview: l];
    }
  if (address != nil)
    [self addCompanyTo: lines works: server.state == VKSyncDone];
  if (several && !server.isMain)
    [lines addSubview: [self fact: @"This server" value: @"Take it off this computer" button: @"Remove…"
                           action: @selector(removeServer:)
                              tag: (NSInteger)[[_vault servers] indexOfObject: server]]];
  foot = [self make: address == nil ? @"alone-foot" : @"server-foot"];
  VTAim(foot, self, 0);
  if (address != nil)
    {
      VTHide(foot, @"allButton", !several);
      VTHide(foot, @"letInButton", restored || work);
      VTHide(foot, @"sendBackButton", !restored);
      VTHide(foot, @"workButton", !work);
      [(NSButton *)VTFind(foot, @"workButton") setEnabled: ![_vault isSigningIn]];
      [(NSButton *)VTFind(foot, @"letInButton") setEnabled: works];
    }
  [VTFind(card, @"foot") addSubview: foot];
}

- (void) addWaysTo: (TRBoxView *)lines
{
  NSView *l = [self person: @"I have an invitation" under: @"A link from whoever runs the server"];

  [self on: l button: @"first" title: @"Use it…" action: @selector(useInvitation:) tag: 0];
  [lines addSubview: l];
  l = [self person: @"I have a work account" under: @"Your company’s own sign-in, in your browser"];
  [[self on: l button: @"first" title: @"Sign in…" action: @selector(connectWork:) tag: 0]
    setEnabled: ![_vault isSigningIn]];
  [lines addSubview: l];
}

/* ---- One more server ---- */

- (IBAction) addServer: (id)sender
{
  [self.serverNameField setStringValue: @""];
  [[self.serverName.buttons lastObject] setTitle: @"Go on"];
  [self.serverName setTitle: @"Add another server"];
  [self.serverName setText: @"What do you call it? The name is shown under the passwords that are"
    @" there."];
  [self ask: self.serverName first: self.serverNameField then: ^{
    NSString *name = take(self.serverNameField);

    for (VKServer *v in [self->_vault servers])
      if ([v.title caseInsensitiveCompare: name] == NSOrderedSame)
        {
          [self->_vault say: @"You call another server that. Give it a different name."];
          return;
        }
    if ([name length] == 0)
      {
        [self->_vault say: @"Give it a name of up to 80 letters, such as Work."];
        return;
      }
    self->_newName = name;
    self->_newAddress = nil;
    [self showPanel: @"add-server"];
  }];
}

- (void) buildAddServer
{
  NSView *card = [self cardTitled: _newName ?: @"" kind: VKKindLogin], *foot, *l;
  TRBoxView *lines = VTFind(card, @"lines");

  [VTFind(card, @"where") setStringValue: @"Not connected"];
  if (_newAddress == nil)
    {
      [lines addSubview: [self sentence: @"Your passwords stay where they are. You can move some to"
        @" this server afterwards."]];
      [self addWaysTo: lines];
    }
  else
    [lines addSubview: [self sentence: [NSString stringWithFormat: @"Your other computers use it, at %@.",
      _newAddress]]];
  l = [self person: @"Another computer of mine uses it" under: @"You type a code there"];
  [self on: l button: @"first" title: @"Get a code…" action: @selector(pairNew:) tag: 0];
  [lines addSubview: l];
  l = [self person: @"I have its recovery code" under: @"If you have no such computer any more"];
  [self on: l button: @"first" title: @"Use it…" action: @selector(recoverNew:) tag: 0];
  [lines addSubview: l];
  foot = [self make: @"add-server-foot"];
  VTAim(foot, self, 0);
  [VTFind(card, @"foot") addSubview: foot];
}

/* Whether what's asked is about a server that isn't there yet. */
- (BOOL) isAdding
{
  return [_panel isEqual: @"add-server"] && _newName != nil;
}

/* It's there, or it isn't. */
- (void) added: (NSString *)name error: (NSError *)error
{
  if (![_vault isUnlocked] || [_window screenOwner] != self)
    return;
  if (![self check: error == nil error: error])
    {
      [self rebuildLater];
      return;
    }
  [_vault say: [NSString stringWithFormat: @"Connected to %@.", name]];
  _newName = _newAddress = nil;
  if ([_panel isEqual: @"add-server"])
    for (VKServer *v in [_vault servers])
      if ([v.title isEqual: name])
        {
          [self showServerWithKey: v.key];
          return;
        }
  [self rebuildLater];
}

- (IBAction) pairNew: (id)sender
{
  NSString *name = _newName;

  [self askAddress: @"Get a code" text: @"The server’s address. It’s on your other computer, under"
    @" Server and computers." then: ^(NSString *address) {
    __block BOOL stopped = NO;

    [self->_vault pairWithServer: address as: name showCode: ^(NSString *code) {
      if (![self->_vault isUnlocked] || [self->_window screenOwner] != self)
        return;
      [self.pairCodeText setStringValue: code];
      [self.pairCode beginForWindow: self->_window completion: ^(NSButton *pressed) {
        stopped = pressed != nil;
        [self.pairCodeText setStringValue: @""];
        if (stopped)
          [self->_vault stopPairing];
      }];
    } done: ^(NSError *error) {
      if ([self.pairCode isShown])
        [self.pairCode end];
      if (stopped && error != nil)
        {
          [self->_vault say: @"Nothing was changed."];
          [self rebuildLater];
        }
      else
        [self added: name error: error];
    }];
  }];
}

- (IBAction) recoverNew: (id)sender
{
  NSString *name = _newName;

  [self askRecoveryAt: _newAddress title: @"Use its recovery code"
                 text: @"The one you made for this server, not another’s."
                 then: ^(NSString *address, NSString *print, NSString *code) {
    [self->_vault say: @"Fetching your passwords…"];
    [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
      [self->_vault recoverFromServer: address fingerprint: print recoveryCode: code as: name
                                 open: open done: done];
    } done: ^(NSError *error) { [self added: name error: error]; }];
  }];
}

- (IBAction) renameServer: (id)sender
{
  VKServer *v = [self server];

  [self.serverNameField setStringValue: v.hasName ? v.title : @""];
  [[self.serverName.buttons lastObject] setTitle: @"Rename"];
  [self.serverName setTitle: @"Rename the server"];
  [self.serverName setText: @"Only you see it, on all your computers."];
  [self ask: self.serverName first: self.serverNameField then: ^{
    NSError *error = nil;

    (void)[self check: [self->_vault callServer: v.key name: take(self.serverNameField) error: &error]
                error: error];
    [self rebuildLater];
  }];
}

- (IBAction) removeServer: (id)sender
{
  VKServer *v = [self serverOf: sender];
  NSString *text;

  if (v == nil || v.isMain)
    return;
  if (v.isElsewhere)
    text = @"It goes off the list on all your computers. Those that use it go on doing so.";
  else
    switch (v.loss)
      {
      case VKLossUnsent:
        text = @"Some changes haven’t been sent there yet. They would be lost.";
        break;
      case VKLossAlone:
        text = @"No other computer of yours uses it and there’s no recovery code for it. You could"
          @" never open the passwords there again.";
        break;
      case VKLossClosed:
        text = @"Its file on this computer doesn’t open, so nobody can tell whether something in it"
          @" hasn’t been sent.";
        break;
      default:
        text = @"Its passwords leave this computer. They stay on the server and on your other"
          @" computers. To come back you need one of those, or its recovery code.";
        break;
      }
  [self.removeServerDialog setTitle: [NSString stringWithFormat: @"Remove “%@”?", v.title]];
  [self.removeServerDialog setText: text];
  [self ask: self.removeServerDialog then: ^{
    NSError *error = nil;

    if ([self check: [self->_vault removeServer: v.key error: &error] error: error])
      [self allServers: nil];
  }];
}

- (IBAction) serverCode: (id)sender { [self showCodeOn: [self server]]; }

/* ---- Questions ---- */

- (void) ask: (TRDialog *)d first: (NSView *)field then: (void (^)(void))act
{
  [self ask: d then: act];
  [[field window] makeFirstResponder: field];
}

- (IBAction) useInvitation: (id)sender
{
  NSString *name = [self isAdding] ? _newName : nil;
  VKServer *server = [self server];

  [self.invitationField setStringValue: @""];
  [self ask: self.invitation first: self.invitationField then: ^{
    if (name != nil)
      {
        [self->_vault joinWithInvitation: take(self.invitationField) as: name
                                    done: ^(NSError *error) { [self added: name error: error]; }];
        return;
      }
    [server joinWithInvitation: take(self.invitationField) done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Connected. Your passwords are being sent, encrypted."];
      [self rebuildLater];
    }];
  }];
}

/* Look at a server first. Someone compares its certificate if it's its own. */
- (void) meet: (NSString *)address words: (NSString *)words then: (void (^)(NSString *print))then
{
  [_vault meetServer: address done: ^(NSString *print, NSError *error) {
    if (![self check: print != nil error: error])
      return;
    if ([print length] == 0)
      {
        then(print);
        return;
      }
    [self.fingerprint setText: [NSString stringWithFormat: @"Its certificate is its own, so"
      @" compare it. %@:\n\n%@", words, VTGrouped(print)]];
    [[self.fingerprint.buttons lastObject] setTitle: @"It matches"];
    [self ask: self.fingerprint then: ^{ then(print); }];
  }];
}

- (void) askAddress: (NSString *)title text: (NSString *)text then: (void (^)(NSString *address))then
{
  [self.workAddress setTitle: title];
  [self.workAddress setText: text];
  [self.workAddressField setStringValue: _newAddress ?: @""];
  [self ask: self.workAddress first: self.workAddressField then: ^{
    then([self.workAddressField stringValue]);
  }];
}

- (void) askRecoveryAt: (NSString *)address title: (NSString *)title text: (NSString *)text
                  then: (void (^)(NSString *address, NSString *print, NSString *code))then
{
  [self.reconnect setTitle: title];
  [self.reconnect setText: text];
  [self.recoveryField setStringValue: @""];
  if (address != nil)
    [self.addressField setStringValue: address];
  [self ask: self.reconnect first: address != nil ? self.recoveryField : self.addressField then: ^{
    NSString *at = [self.addressField stringValue], *code = take(self.recoveryField);

    [self meet: at words: @"An invitation from its administrator ends with this"
          then: ^(NSString *print) { then(at, print, code); }];
  }];
}

- (IBAction) connectAgain: (id)sender
{
  VKServer *server = [self server];

  [self askRecoveryAt: nil title: @"Connect again" text: @"For passwords you brought back with a"
    @" recovery code. The server knows them by that code."
                 then: ^(NSString *address, NSString *print, NSString *code) {
    [server reconnectTo: address fingerprint: print recoveryCode: code done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Connected again."];
      [self rebuildLater];
    }];
  }];
}

- (IBAction) compareCertificate: (id)sender
{
  VKServer *server = [self server];

  [self meet: server.address words: @"A new invitation from whoever runs it ends with this"
        then: ^(NSString *print) {
    VKDone done = ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"Your server is trusted again."];
      [self rebuildLater];
    };

    if ([print length] > 0)
      {
        [server trust: print done: done];
        return;
      }
    [self.fingerprint setText: server.publicText];
    [[self.fingerprint.buttons lastObject] setTitle: @"They told me"];
    [self ask: self.fingerprint then: ^{ [server trustPublic: done]; }];
  }];
}

- (IBAction) syncNow: (id)sender
{
  [[self server] syncNow];
}

- (IBAction) sendBack: (id)sender
{
  VKServer *server = [self server];

  [self ask: self.putBack then: ^{ [server confirmRestored]; }];
}

/* The one that wants it: the card's, or whichever does. */
- (IBAction) signInAtWork: (id)sender
{
  VKServer *server = [self server];

  if (server.state != VKSyncSignIn)
    for (VKServer *v in [_vault servers])
      if (v.state == VKSyncSignIn)
        server = v;
  [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
    [server signInTo: nil fingerprint: @"" open: open done: done];
  } done: ^(NSError *error) {
    if ([self check: error == nil error: error])
      [self->_vault say: @"Signed in."];
    [self rebuildLater];
  }];
}

/* Connect to a server with a work account. */
- (IBAction) connectWork: (id)sender
{
  NSString *name = [self isAdding] ? _newName : nil;
  VKServer *server = [self server];

  [self askAddress: @"Sign in at work" text: @"Your company’s own page opens in your browser. Ask your"
    @" administrator for the server’s address." then: ^(NSString *address) {
    [self meet: address words: @"Your administrator can read you this" then: ^(NSString *print) {
      [self inBrowser: ^(void (^open)(NSString *), VKDone done) {
        if (name != nil)
          [self->_vault signInTo: address fingerprint: print as: name open: open done: done];
        else
          [server signInTo: address fingerprint: print open: open done: done];
      } done: ^(NSError *error) {
        if (name != nil)
          {
            [self added: name error: error];
            return;
          }
        if ([self check: error == nil error: error])
          [self->_vault say: @"Connected. Your passwords are being sent, encrypted."];
        [self rebuildLater];
      }];
    }];
  }];
}

- (IBAction) openPageAgain: (id)sender
{
  [[TRDialog dialogForButton: sender] keepOpen];
  VTOpenPage(_page != nil ? [NSURL URLWithString: _page] : nil, ^{
    [self->_vault say: @"No browser could be opened to sign in with."];
  });
}

/* Do what may need a sign-in at work, with a dialog while that's awaited.
 * `done` isn't called once the vault is locked. */
- (void) inBrowser: (void (^)(void (^open)(NSString *url), VKDone done))act done: (VKDone)done
{
  __block BOOL opened = YES, stopped = NO;

  act(^(NSString *url) {
    self->_page = url;
    [self.browserDialog beginForWindow: self->_window completion: ^(NSButton *pressed) {
      /* It also ends when the sign-in does, with no button. */
      stopped = pressed != nil;
      if (stopped)
        [self->_vault stopSignIn];
    }];
    VTOpenPage([NSURL URLWithString: url], ^{
      opened = NO;
      [self->_vault stopSignIn];
    });
  }, ^(NSError *error) {
    self->_page = nil;
    if ([self.browserDialog isShown])
      [self.browserDialog end];
    if (![self->_vault isUnlocked] || [self->_window screenOwner] != self)
      return;
    if (error == nil || (opened && !stopped))
      {
        done(error);
        return;
      }
    [self->_vault say: stopped ? @"The sign-in was stopped. Nothing was changed."
      : @"No browser could be opened to sign in with."];
    [self rebuildLater];
  });
}

- (IBAction) letInComputer: (id)sender
{
  VKServer *server = [self server];

  [self.letInField setStringValue: @""];
  [self ask: self.letIn first: self.letInField then: ^{
    [server findComputerWithCode: take(self.letInField) done: ^(VKAsking *c, NSError *error) {
      if (![self check: c != nil error: error])
        return;
      [self.letInAsk setTitle: [NSString stringWithFormat: @"Let “%@” in?", c.name]];
      [self ask: self.letInAsk then: ^{
        [server letIn: c done: ^(NSError *why) {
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
  VKServer *server = [self server];
  NSArray *all = server.devices;
  NSUInteger i = (NSUInteger)[sender tag];
  VKDevice *d = i < [all count] ? all[i] : nil;

  if (d == nil || d.isThis)
    return;
  [self.removeComputer setTitle: [NSString stringWithFormat: @"Remove “%@”?", d.name]];
  [self.removeComputer setText: d.isRecoveryCode
    ? @"The code on paper stops working. Make a new one if you have no other."
    : @"It gets nothing new from now on. It may still hold what it had, so if it’s lost,"
      @" change the passwords that matter."];
  if (!d.isRecoveryCode && [d.name hasPrefix: [[_vault deviceName] stringByAppendingString: @" +"]])
    [self.removeComputer setText: @"It has the same name as this one. If you ever used “Forgot your passphrase?” here,"
      @" it’s this computer from before that, and you don’t need it any more."];
  if ([d.letIn count] > 0)
    [self.removeComputer setText: [[self.removeComputer text] stringByAppendingFormat:
      @" It let in “%@”. If you don’t know that one, remove it too.",
      [d.letIn componentsJoinedByString: @"” and “"]]];
  [self ask: self.removeComputer then: ^{
    [server removeDevice: d.key done: ^(NSError *error) {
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
  [lines addSubview: [self fact: @"Passphrase" value: @"Opens the vault on this computer" button: @"Change…"
                         action: @selector(changePassphrase:) tag: 0]];
  if ([_vault hasPIN])
    [lines addSubview: [self fact: @"PIN" value: @"Checked by the security chip" button: @"Remove"
                           action: @selector(removePIN:) tag: 0]];
  else if ([_vault canHavePIN])
    [lines addSubview: [self fact: @"PIN" value: @"None" button: @"Set a PIN…"
                           action: @selector(setPIN:) tag: 0]];
  if ([_vault canUseHello])
    [lines addSubview: [self fact: @"Windows Hello" value: [_vault isHeld] ? @"Unlocks Vault" : @"Off"
                           button: [_vault isHeld] ? @"Turn off" : @"Turn on…"
                           action: [_vault isHeld] ? @selector(stopHello:) : @selector(setHello:) tag: 0]];
  [lines addSubview: [self fact: @"Recovery code" value: [_vault hasRecoveryCode] ? @"You have one"
                         : @"None yet" button: @"New code…" action: @selector(makeRecoveryCode:) tag: 0]];
  [lines addSubview: [self fact: @"Saved copy" value: [_vault savedCopyText]
                         button: @"Save a copy…" action: @selector(saveCopy:) tag: 0]];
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
  if (field == self.changedField)
    [self.changedAdvice setStringValue: [VKVault strengthText: text]];
  else
    [[self.addSomeone.buttons lastObject] setTitle: [text length] == 0 || [text length] > 24 ? @"Add"
      : [@"Add " stringByAppendingString: text]];
}

- (IBAction) changePassphrase: (id)sender
{
  [self clearPanelFields];
  _easy = NO;
  [self changePassphraseSaying: @"Only this computer uses it. Your other computers keep their own." to: nil];
}

/* `new` was typed before, when only the current one was wrong. */
- (void) changePassphraseSaying: (NSString *)why to: (NSString *)typed
{
  [self.passphrase setText: why];
  [self.changedField setStringValue: typed ?: @""];
  [self.changedAgainField setStringValue: typed ?: @""];
  [self.changedField setDelegate: self];
  [self ask: self.passphrase first: self.currentField then: ^{
    /* Not trimmed: a space may be part of it. */
    NSString *now = [self.currentField stringValue], *new = [self.changedField stringValue];
    BOOL same = [new isEqual: [self.changedAgainField stringValue]];

    [self clearPanelFields];
    if (same && [new length] > 0 && [VKVault strengthOf: new] < 2 && !self->_easy)
      {
        self->_easy = YES;
        [self changePassphraseSaying: @"That’s easy to guess, and whoever guesses it has everything. Choose a longer"
          @" one, or type your current one and go on with this." to: new];
        return;
      }
    if ([new length] == 0 || !same)
      {
        [self changePassphraseSaying: same ? @"Type a new passphrase too."
          : @"The two new ones didn’t match. Type them again." to: nil];
        return;
      }
    [self->_vault say: @"Changing it…"];
    [self->_vault changePassphrase: now to: new done: ^(NSError *error) {
      if ([error code] == VAULT_WRONG_KEY && [self->_vault isUnlocked] && [self->_window screenOwner] == self)
        {
          [self->_vault say: @""];
          [self changePassphraseSaying: @"That wasn’t your current passphrase. Nothing was changed yet." to: new];
          return;
        }
      if ([self check: error == nil error: error])
        [self->_vault say: @"Your passphrase is changed."];
    }];
  }];
}

- (IBAction) setPIN: (id)sender
{
  [self clearPanelFields];
  [self ask: self.pinDialog first: self.pinPassField then: ^{
    NSString *pass = [self.pinPassField stringValue], *pin = [self.pinField stringValue];
    BOOL same = [pin isEqual: [self.pinAgainField stringValue]];

    [self clearPanelFields];
    if (!same)
      {
        [self->_vault say: @"The two PINs don’t match. Nothing was changed."];
        return;
      }
    [self->_vault say: @"Setting it…"];
    [self->_vault choosePIN: pin passphrase: pass done: ^(NSError *error) {
      if ([self check: error == nil error: error])
        [self->_vault say: @"The PIN is set. After a restart, Vault asks for the passphrase once."];
      [self rebuildLater];
    }];
  }];
}

- (IBAction) removePIN: (id)sender
{
  NSError *error = nil;

  if ([self check: [_vault removePIN: &error] error: error])
    [_vault say: @"The PIN is gone. Only the passphrase opens the vault now."];
  [self rebuildLater];
}

- (IBAction) setHello: (id)sender
{
  [self clearPanelFields];
  [self ask: self.helloDialog first: self.helloPassField then: ^{
    NSString *pass = [self.helloPassField stringValue];

    [self clearPanelFields];
    [self->_vault say: @"Windows Hello is asking you…"];
    [self->_vault keepForHelloWithPassphrase: pass done: ^(NSError *error) {
      /* It didn't become the way in, so it isn't on. */
      if (error != nil && [error code] != VAULT_WRONG_KEY && [self->_vault isUnlocked])
        (void)[self->_vault stopUsingHello: NULL];
      if ([self check: error == nil error: error])
        [self->_vault say: @"Windows Hello unlocks Vault now."];
      [self rebuildLater];
    }];
  }];
}

- (IBAction) stopHello: (id)sender
{
  NSError *error = nil;

  if ([self check: [_vault stopUsingHello: &error] error: error])
    [_vault say: @"Windows Hello is off. Only the passphrase opens the vault now."];
  [self rebuildLater];
}

/* ---- New versions ---- */

- (void) buildUpdate
{
  VTUpdate *u = self.update;
  NSView *card = [self cardTitled: @"New versions" kind: VKKindLogin], *foot;
  TRBoxView *lines = VTFind(card, @"lines");
  NSString *words = nil, *button = @"Look now";
  NSButton *act;

  u.unread = NO;
  [lines addSubview: [self fact: @"This version" value: u.version button: nil action: NULL tag: 0]];
  [lines addSubview: [self fact: @"Looks by itself" value: u.looksDaily ? @"Once a day" : @"No"
                         button: u.looksDaily ? @"Turn off" : @"Turn on" action: @selector(lookDaily:) tag: 0]];
  switch (u.state)
    {
    case VTUpdateLooking:
      words = @"Looking…";
      break;
    case VTUpdateNewest:
      words = @"This is the newest version.";
      break;
    case VTUpdateDone:
      words = [NSString stringWithFormat: @"Vault was updated. This is %@ now.", u.version];
      break;
    case VTUpdateFound:
      words = [NSString stringWithFormat: @"Vault %@ is available. Before it’s put in place, Vault checks"
        @" that it’s from the people who make it.", u.found];
      button = @"Get it";
      break;
    case VTUpdateGetting:
      words = [NSString stringWithFormat: @"Getting Vault %@. You can go on working.", u.found];
      button = @"Get it";
      break;
    case VTUpdateReady:
      words = [NSString stringWithFormat: @"Vault %@ is here and checked. Vault locks, closes and opens"
        @" again to put it in place. Your passwords stay as they are.", u.found];
      button = @"Restart Vault";
      break;
    case VTUpdateFailed:
      words = u.problem;
      button = @"Look again";
      break;
    case VTUpdateNothing:
      words = @"Looking asks the project’s page on GitHub. It sees your internet address, and nothing about"
        @" your passwords.";
      break;
    }
  [lines addSubview: [self sentence: words]];
  foot = [self footOf: card made: @"update-foot"];
  VTHide(foot, @"notesButton", [u notes] == nil);
  act = VTFind(foot, @"updateButton");
  [act setTitle: button];
  [act setEnabled: u.state != VTUpdateLooking && u.state != VTUpdateGetting];
}

- (IBAction) lookForUpdate: (id)sender
{
  switch (self.update.state)
    {
    case VTUpdateFound:
      [self.update get];
      break;
    case VTUpdateReady:
      if ([self.update putInPlace])
        [NSApp terminate: self];
      break;
    default:
      [self.update look];
    }
}

- (IBAction) lookDaily: (id)sender { self.update.looksDaily = !self.update.looksDaily; }

- (IBAction) showNotes: (id)sender
{
  VTOpenPage([self.update notes], ^{ [self->_vault say: @"The page couldn’t be opened."]; });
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
  if ([[_risks filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"seen == YES"]] count] > 0)
    [lines addSubview: [self sentence: @"“Seen” means that someone who’s no longer in its vault"
      @" could still know it."]];
  /* The ones that are only old can wait. */
  for (int late = 0; late < 2; late++)
    for (VKRisk *r in _risks)
      if ((r.reused || r.weak || r.seen) != (late == 1))
        [lines addSubview: [self lineFor: r]];
}

- (NSView *) lineFor: (VKRisk *)r
{
  NSView *l = [self make: @"risk"];
  NSString *key = r.row.key;
  __weak VTMain *me = self;

  [VTFind(l, @"name") setStringValue: r.row.title];
  /* Of those that share one, the names say more than who signs in. */
  [VTFind(l, @"under") setStringValue: r.sharedText ?: [_vault subtitleOf: r.row]];
  VTHide(l, @"under", r.sharedText == nil && [r.row.subtitle length] == 0);
  VTHide(l, @"reused", !r.reused);
  VTHide(l, @"weak", !r.weak);
  VTHide(l, @"seen", !r.seen);
  VTHide(l, @"old", !r.old);
  [l tr_setAccessibilityLabel: r.row.title];
  [(TRBoxView *)l tr_setClickTarget: nil handler: ^{ [me openRisk: r key: key]; }];
  return l;
}

- (void) openRisk: (VKRisk *)r key: (NSString *)key
{
  [self selectKey: key];
  _risk = r;
  _riskEarlier = [[_vault entryForKey: key].earlier count];
  [self buildCard];
}

@end
