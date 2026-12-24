#import "VMMain.h"
#import "VMLook.h"
#import "VMKeeper.h"

static const NSInteger waits[] = { 60, 300, 900, 3600 };
static NSString *const waitNames[] = { @"1 minute", @"5 minutes", @"15 minutes", @"1 hour" };

@implementation VMSettings
{
  VKVault *_vault;
  NSTabViewController *_tabs;
  NSPopUpButton *_wait;
  NSButton *_finger, *_suggest;
  NSTextField *_about, *_copyAbout, *_words;
  NSStackView *_servers;
  NSString *_drawn;              /* what the servers' tab shows now */
}

- (instancetype) initWithVault: (VKVault *)vault
{
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 520, 360)
    styleMask: NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing: NSBackingStoreBuffered defer: YES];

  if ((self = [super initWithWindow: w]) == nil)
    return nil;
  _vault = vault;
  [w setReleasedWhenClosed: NO];
  [w setToolbarStyle: NSWindowToolbarStylePreference];
  _tabs = [NSTabViewController new];
  [_tabs setTabStyle: NSTabViewControllerTabStyleToolbar];
  [self tab: @"Locking" symbol: @"lock" view: [self locking]];
  [self tab: @"Recovery" symbol: @"lifepreserver" view: [self recovery]];
  [self tab: @"Servers" symbol: @"server.rack" view: [self serverTab]];
  [w setContentViewController: _tabs];
  [w center];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(refresh)
                                               name: VKVaultDidChangeNotification object: vault];
  [self refresh];
  return self;
}

- (void) tab: (NSString *)title symbol: (NSString *)symbol view: (NSStackView *)view
{
  NSViewController *c = [NSViewController new];
  NSTabViewItem *i;

  [view setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [view setAlignment: NSLayoutAttributeLeading];
  [view setSpacing: 12];
  [view setEdgeInsets: NSEdgeInsetsMake(20, 24, 24, 24)];
  [[[view widthAnchor] constraintEqualToConstant: 520] setActive: YES];
  [c setView: view];
  [c setTitle: title];
  i = [NSTabViewItem tabViewItemWithViewController: c];
  [i setLabel: title];
  [i setImage: [NSImage imageWithSystemSymbolName: symbol accessibilityDescription: title]];
  [_tabs addTabViewItem: i];
}

- (void) showTab: (NSInteger)tab { [_tabs setSelectedTabViewItemIndex: tab]; }

- (NSTextField *) heading: (NSString *)text
{
  return VMLabel(text, [NSFont systemFontOfSize: 13 weight: NSFontWeightSemibold], [NSColor labelColor]);
}

- (NSTextField *) words: (NSString *)text
{
  NSTextField *l = VMWords(text);

  [l setPreferredMaxLayoutWidth: 470];
  return l;
}

- (NSStackView *) locking
{
  _wait = [[NSPopUpButton alloc] initWithFrame: NSZeroRect pullsDown: NO];
  for (int i = 0; i < 4; i++)
    [_wait addItemWithTitle: waitNames[i]];
  [_wait setTarget: self];
  [_wait setAction: @selector(pickWait:)];
  [_wait setAccessibilityLabel: @"Lock after"];
  _finger = [NSButton checkboxWithTitle: @"Unlock and fill passwords in with Touch ID" target: self
                                 action: @selector(pickFinger:)];
  _suggest = [NSButton checkboxWithTitle: @"Suggest logins in fields. Apple’s list on this Mac then has your"
    @" sites and sign-in names, never passwords" target: self action: @selector(pickSuggest:)];
  [[_suggest cell] setWraps: YES];
  [[[_suggest widthAnchor] constraintLessThanOrEqualToConstant: 470] setActive: YES];
  return [NSStackView stackViewWithViews: @[
    _finger, _suggest,
    [NSStackView stackViewWithViews: @[VMLabel(@"Lock when unused for", [NSFont systemFontOfSize: 13],
      [NSColor labelColor]), _wait]],
    [self words: @"Vault also locks when the Mac sleeps, when its screen locks, and when you switch users."],
    VMButton(@"Change passphrase…", self, @selector(changePassphrase:))]];
}

- (NSStackView *) recovery
{
  _about = [self words: @""];
  _copyAbout = [self words: @""];
  return [NSStackView stackViewWithViews: @[
    [self heading: @"Recovery code"], _about,
    VMButton(@"New recovery code…", self, @selector(newCode:)),
    [self heading: @"Saved copy"], _copyAbout,
    VMButton(@"Save a copy…", self, @selector(saveCopy:))]];
}

- (NSStackView *) serverTab
{
  _servers = [NSStackView new];
  [_servers setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [_servers setAlignment: NSLayoutAttributeLeading];
  [_servers setSpacing: 6];
  [[[_servers widthAnchor] constraintEqualToConstant: 472] setActive: YES];
  _words = [self words: @""];
  return [NSStackView stackViewWithViews: @[_servers, _words]];
}

/* ---- Showing ---- */

- (void) refresh
{
  NSMutableString *now = [NSMutableString string];
  BOOL open = [_vault isUnlocked];

  if (!open)
    {
      [[self window] orderOut: nil];
      _drawn = nil;
      for (NSView *v in [[_servers arrangedSubviews] copy])
        [v removeFromSuperview];
      return;
    }
  [_finger setHidden: ![VMKeeper canAsk]];
  [_finger setState: [_vault isHeld] ? NSControlStateValueOn : NSControlStateValueOff];
  [_suggest setHidden: [_finger isHidden] || ![_vault isHeld]];
  [_suggest setState: [VMKeeper suggests] ? NSControlStateValueOn : NSControlStateValueOff];
  for (int i = 0; i < 4; i++)
    if ((NSInteger)[_vault lockAfter] == waits[i])
      [_wait selectItemAtIndex: i];
  [_about setStringValue: [_vault hasRecoveryCode]
    ? @"You have one. A new one can be added; the old one keeps working until you remove it."
    : @"You have none. If you forget the passphrase, nobody can help without it."];
  [_copyAbout setStringValue: [_vault hasSavedCopy]
    ? @"You saved one. Save another now and then, so that it holds your newer passwords."
    : @"An encrypted file with everything in it. Your recovery code opens it, without any server."];
  for (VKServer *s in [_vault servers])
    {
      [now appendFormat: @"%@|%@|%@|%@\n", s.key, s.title, s.stateText, s.problem];
      for (VKDevice *d in s.devices)
        [now appendFormat: @"  %@|%@\n", d.key, d.name];
    }
  if ([now isEqual: _drawn])
    return;
  _drawn = now;
  for (NSView *v in [[_servers arrangedSubviews] copy])
    [v removeFromSuperview];
  for (VKServer *s in [_vault servers])
    [self drawServer: s];
}

- (NSButton *) button: (NSString *)title action: (SEL)action server: (VKServer *)s item: (NSString *)item
{
  NSButton *b = VMButton(title, self, action);

  [b setControlSize: NSControlSizeSmall];
  [[b cell] setRepresentedObject: item != nil ? @[s.key, item] : @[s.key]];
  return b;
}

- (VKServer *) serverOf: (NSButton *)b { return [_vault serverForKey: [[b cell] representedObject][0]]; }

- (void) drawServer: (VKServer *)s
{
  if (s.address == nil)
    {
      [_servers addArrangedSubview: [self heading: @"Not connected"]];
      [_servers addArrangedSubview: [self words: @"Your passwords are on this Mac only. A server brings them"
        @" to your other computers. It never sees what’s in them."]];
      [_servers addArrangedSubview: [self button: @"Connect with an invitation…" action: @selector(connect:)
                                          server: s item: nil]];
      return;
    }
  [_servers addArrangedSubview: [self heading: s.title]];
  [_servers addArrangedSubview: [self words: [s.problem length] > 0 ? s.problem
    : [NSString stringWithFormat: @"%@ · %@", s.stateText, s.address]]];
  for (VKDevice *d in s.devices)
    {
      NSTextField *l = VMLabel(d.isThis ? [d.name stringByAppendingString: @" (this Mac)"] : d.name,
                               [NSFont systemFontOfSize: 13], [NSColor labelColor]);
      NSButton *b = [self button: @"Remove…" action: @selector(removeDevice:) server: s item: d.key];

      [b setHidden: d.isThis];
      [b setAccessibilityLabel: [@"Remove " stringByAppendingString: d.name]];
      [_servers addArrangedSubview: [NSStackView stackViewWithViews: @[l, b]]];
    }
  if (!s.isElsewhere)
    {
      NSStackView *row = [NSStackView stackViewWithViews: @[
        [self button: @"Let a computer in…" action: @selector(letIn:) server: s item: nil],
        [self button: @"Sync now" action: @selector(syncNow:) server: s item: nil]]];

      [_servers addArrangedSubview: row];
      [_servers setCustomSpacing: 18 afterView: row];
    }
}

/* ---- Doing ---- */

- (void) tell: (NSString *)words
{
  [_words setStringValue: words];
  if ([words length] > 0)
    [_vault say: words];
}

- (void) pickWait: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if (![_vault rememberLockAfter: waits[MAX(0, [_wait indexOfSelectedItem])] error: &error])
    [self tell: [error localizedDescription]];
}

- (void) pickFinger: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if ([_vault isHeld])
    {
      if ([_vault letGoOfKey: &error])
        [VMKeeper drop];
      else
        [self alert: [error localizedDescription]];
      [self refresh];
      return;
    }
  [_finger setState: NSControlStateValueOff];
  VMAsk([self window], @"Use Touch ID", @"Type your passphrase once more. You’ll still need it after adding"
        @" or removing a finger.", @[@"Passphrase"], YES, @"Turn on", ^(NSArray *v) {
    [self->_vault holdKeyWithPassphrase: v[0] done: ^(NSMutableData *key, NSError *e) {
      if (key == nil)
        [self alert: [e localizedDescription]];
      else if (![VMKeeper keep: key])
        {
          [self->_vault letGoOfKey: NULL];
          [self alert: @"This Mac didn’t keep the key."];
        }
      [self refresh];
    }];
  });
}

- (void) pickSuggest: (id)sender
{
  (void)sender;
  [VMKeeper setSuggests: [_suggest state] == NSControlStateValueOn];
  [VMKeeper suggestFrom: _vault];
}

- (void) changePassphrase: (id)sender
{
  (void)sender;
  VMAsk([self window], @"Change the passphrase", @"It opens the vault on this Mac.",
        @[@"Now", @"New", @"The same again"], YES, @"Change", ^(NSArray *v) {
    if ([v[1] length] == 0 || ![v[1] isEqual: v[2]])
      {
        [self alert: @"The two new ones don’t match. Nothing was changed."];
        return;
      }
    [self->_vault changePassphrase: v[0] to: v[1] done: ^(NSError *error) {
      [self alert: error != nil ? [error localizedDescription] : @"The passphrase was changed."];
    }];
  });
}

- (void) alert: (NSString *)words
{
  NSAlert *a = [NSAlert new];

  if (![_vault isUnlocked])
    return;
  [a setMessageText: words];
  [a beginSheetModalForWindow: [self window] completionHandler: nil];
}

- (void) newCode: (NSButton *)b
{
  [b setEnabled: NO];
  VMShowNewCode([self window], [_vault mainServer], ^(NSString *problem) {
    [b setEnabled: YES];
    if ([problem length] > 0)
      [self alert: problem];
  });
}

- (void) saveCopy: (id)sender
{
  (void)sender;
  VMSaveCopy([self window], _vault, ^(NSString *words) { [self alert: words]; });
}

- (void) connect: (NSButton *)b
{
  VKServer *s = [self serverOf: b];

  VMAsk([self window], @"Connect a server", @"Paste the invitation its administrator gave you.",
        @[@"Invitation"], NO, @"Connect", ^(NSArray *v) {
    [self tell: @"Connecting…"];
    [s joinWithInvitation: v[0] done: ^(NSError *error) {
      [self tell: error != nil ? [error localizedDescription] : @"Connected."];
    }];
  });
}

- (void) syncNow: (NSButton *)b { [[self serverOf: b] syncNow]; }

- (void) letIn: (NSButton *)b
{
  VKServer *s = [self serverOf: b];

  VMAsk([self window], @"Let a computer in", @"Type the code that your other computer shows.",
        @[@"Code"], NO, @"Go on", ^(NSArray *v) {
    [self tell: @"Looking for it…"];
    [s findComputerWithCode: v[0] done: ^(VKAsking *who, NSError *error) {
      NSAlert *a = [NSAlert new];

      [self tell: who == nil ? [error localizedDescription] : @""];
      if (who == nil || ![self->_vault isUnlocked])
        return;
      [a setMessageText: [NSString stringWithFormat: @"Let “%@” in?", who.name]];
      [a setInformativeText: @"It will be able to read all your passwords."];
      [a addButtonWithTitle: @"Let it in"];
      [a addButtonWithTitle: @"Cancel"];
      [a beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn)
          [s letIn: who done: ^(NSError *e) {
            [self tell: e != nil ? [e localizedDescription] : @"It’s in."];
          }];
      }];
    }];
  });
}

- (void) removeDevice: (NSButton *)b
{
  VKServer *s = [self serverOf: b];
  NSString *key = [[b cell] representedObject][1];
  NSAlert *a = [NSAlert new];

  for (VKDevice *d in s.devices)
    if ([d.key isEqual: key])
      {
        [a setMessageText: [NSString stringWithFormat: @"Remove “%@”?", d.name]];
        [a setInformativeText: [d.letIn count] == 0
          ? @"It gets nothing new from now on. What it already has stays on it, so change important passwords."
          : [NSString stringWithFormat: @"It gets nothing new from now on, and neither do those it let in: %@."
              @" What they already have stays on them.", [d.letIn componentsJoinedByString: @", "]]];
      }
  [[a addButtonWithTitle: @"Remove"] setHasDestructiveAction: YES];
  [a addButtonWithTitle: @"Cancel"];
  [a beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn)
      [s removeDevice: key done: ^(NSError *e) {
        [self tell: e != nil ? [e localizedDescription] : @"Removed."];
      }];
  }];
}

@end
