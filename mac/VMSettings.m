#import "VMMain.h"
#import "VMLook.h"
#import "VMKeeper.h"
#import "VMPage.h"

static const NSInteger waits[] = { 60, 300, 900, 3600 };
static NSString *const waitNames[] = { @"1 minute", @"5 minutes", @"15 minutes", @"1 hour" };

@implementation VMSettings
{
  VKVault *_vault;
  NSTabViewController *_tabs;
  NSPopUpButton *_wait;
  NSButton *_finger, *_suggest;
  NSTextField *_about, *_copyAbout;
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
  _servers = [[VMServers alloc] initWithVault: vault];
  _vaults = [[VMVaults alloc] initWithVault: vault];
  [self tab: @"Servers" symbol: @"server.rack" page: _servers];
  [self tab: @"Vaults" symbol: @"person.2" page: _vaults];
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

  [view setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [view setAlignment: NSLayoutAttributeLeading];
  [view setSpacing: 12];
  [view setEdgeInsets: NSEdgeInsetsMake(20, 24, 24, 24)];
  [[[view widthAnchor] constraintEqualToConstant: 520] setActive: YES];
  [c setView: view];
  [self tab: title symbol: symbol page: c];
}

- (void) tab: (NSString *)title symbol: (NSString *)symbol page: (NSViewController *)c
{
  NSTabViewItem *i;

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

/* ---- Showing ---- */

- (void) refresh
{
  BOOL open = [_vault isUnlocked];

  if (!open)
    {
      NSWindow *w = [self window];

      while ([w attachedSheet] != nil)
        [w endSheet: [w attachedSheet] returnCode: NSModalResponseCancel];
      [w orderOut: nil];
      [_servers clear];
      [_vaults clear];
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
  [_servers refresh];
  [_vaults refresh];
}

/* ---- Doing ---- */

- (void) pickWait: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if (![_vault rememberLockAfter: waits[MAX(0, [_wait indexOfSelectedItem])] error: &error])
    [self alert: [error localizedDescription]];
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

@end
