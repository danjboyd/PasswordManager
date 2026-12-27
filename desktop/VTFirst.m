#import "VTFirst.h"
#import "TRDialog.h"
#include "vault.h"

@interface VTFirst () <NSTextFieldDelegate>
@property (nonatomic, strong) NSButton *startButton, *backButton, *goButton, *saveButton, *doneButton, *codeButton, *printButton, *keepassButton, *peekButton;
@property (nonatomic, strong) NSTextField *codeField, *serverField, *passphraseField, *againField, *passphrasePlain, *againPlain;
@property (nonatomic, strong) NSTextField *advice, *problem, *codeLabel, *strength, *heading, *unlockLabel;
@property (nonatomic, strong) TRDialog *fingerprint, *browserDialog;
@property (nonatomic, strong) TRBoxView *codeBox, *serverBox, *paper, *otherWay, *helloWay;
- (IBAction) start: (id)sender;
- (IBAction) bringIn: (id)sender;
- (IBAction) useCopy: (id)sender;
- (IBAction) joinOther: (id)sender;
- (IBAction) recover: (id)sender;
- (IBAction) noop: (id)sender;
- (IBAction) back: (id)sender;
- (IBAction) makeVault: (id)sender;
- (IBAction) makeCode: (id)sender;
- (IBAction) saveCopy: (id)sender;
- (IBAction) finish: (id)sender;
- (IBAction) finishWithFile: (id)sender;
- (IBAction) unlock: (id)sender;
- (IBAction) usePassphrase: (id)sender;
- (IBAction) useHello: (id)sender;
- (IBAction) peek: (id)sender;
- (IBAction) forgot: (id)sender;
@end

@implementation VTFirst
{
  VTWindow *_window;
  VKVault *_vault;
  NSString *_file;        /* to bring in once there's a vault */
  NSString *_savedCopy;   /* to restore from */
  BOOL _joins;            /* gets its passwords from another computer */
  BOOL _recovers;         /* gets them from the server, with the recovery code */
  BOOL _forgot;           /* opens this vault with the recovery code */
  BOOL _waits;            /* for the code to be typed there */
  BOOL _stops;            /* because they pressed Stop */
  BOOL _easy;             /* they know that their passphrase is easy to guess */
  BOOL _pin;              /* the lock screen asks for the PIN */
  NSString *_page;        /* where to sign in at work, while that's awaited */
}

- (instancetype) initWithWindow: (VTWindow *)w vault: (VKVault *)v
{
  if ((self = [super init]) != nil)
    {
      _window = w;
      _vault = v;
    }
  return self;
}

- (void) show
{
  [self screenWillGo];
  (void)[_window showScreen: [_vault exists] ? @"Unlock" : @"Start" owner: self];
  _pin = _forgot = NO;
  if ([_vault takesPIN])
    [self askPIN: YES];
  if ([_vault takesHello])
    [(TRBoxView *)[_helloWay superview] setHidden: NO forSubview: _helloWay];
}

/* ---- VTScreen ---- */

- (void) screenDidAppear
{
  NSView *first = _startButton;

  if ([_codeField window] != nil && ![[_codeBox superview] isHidden] && (_savedCopy != nil || _recovers || _forgot))
    first = _codeField;
  else if (_joins && [_serverField window] != nil)
    first = _serverField;
  else if ([_passphraseField window] != nil)
    first = _passphraseField;
  else if ([_doneButton window] != nil)
    first = _codeButton;
  [_window makeFirstResponder: first];
}

- (void) screenWillGo
{
  /* Whatever they were for: a recovery code opens the vault. The next screen
     has its own. */
  for (NSTextField *f in @[_codeField ?: (id)@"", _serverField ?: (id)@"", _passphraseField ?: (id)@"",
                           _againField ?: (id)@"", _passphrasePlain ?: (id)@"", _againPlain ?: (id)@"", _codeLabel ?: (id)@"", _strength ?: (id)@""])
    if ([f isKindOfClass: [NSTextField class]])
      [f setStringValue: @""];
  _codeField = _serverField = _passphraseField = _againField = _codeLabel = _strength = nil;
  _passphrasePlain = _againPlain = nil;
}

/* Trade a field for its other half: one shows dots, one shows what's typed. */
static void
trade(NSTextField *__strong *shown, NSTextField *__strong *hidden)
{
  NSTextField *was = *shown, *now = *hidden;
  TRBoxView *box = (TRBoxView *)[was superview];

  if (was == nil || now == nil)
    return;
  [now setStringValue: [was stringValue]];
  [was setStringValue: @""];
  [now setDelegate: [was delegate]];
  [now tr_setAccessibilityLabel: [was tr_accessibilityLabel]];
  [box setHidden: YES forSubview: was];
  [box setHidden: NO forSubview: now];
  *shown = now;
  *hidden = was;
}

- (IBAction) peek: (id)sender
{
  /* What's being typed isn't in the field until it loses the keyboard. */
  [_window makeFirstResponder: nil];
  trade(&_passphraseField, &_passphrasePlain);
  trade(&_againField, &_againPlain);
  [(TRBoxView *)[_passphraseField superview] layoutTrellisIfNeeded];
  [sender tr_setAccessibilityLabel: [_passphraseField isKindOfClass: [NSSecureTextField class]]
    ? @"Show what you type" : @"Hide what you type"];
  [_window makeFirstResponder: _passphraseField];
  /* They go on typing, and don't start over. */
  [[_passphraseField currentEditor] setSelectedRange: NSMakeRange([[_passphraseField stringValue] length], 0)];
}

/* While choosing a passphrase, how hard it is to guess. */
- (void) controlTextDidChange: (NSNotification *)n
{
  NSText *editor = [[n userInfo] objectForKey: @"NSFieldEditor"];

  if ([n object] == _passphraseField && [_strength window] != nil)
    [_strength setStringValue: [VKVault strengthText: [editor string] ?: @""]];
  /* They're putting it right. */
  if ([[_problem stringValue] length] > 0 && ![_vault isBusy])
    [_problem setStringValue: @""];
}

- (NSArray *) fields
{
  NSMutableArray *a = [NSMutableArray array];

  if (_codeField != nil && (_savedCopy != nil || _recovers || _forgot))
    [a addObject: _codeField];
  if (_serverField != nil && (_joins || _recovers))
    [a addObject: _serverField];
  if (_passphraseField != nil)
    [a addObject: _passphraseField];
  if (_againField != nil && [_againField window] != nil)
    [a addObject: _againField];
  return a;
}

/* Return goes to the next empty field, then presses the button. */
- (BOOL) screenKeyDown: (NSEvent *)e
{
  NSString *c = [e charactersIgnoringModifiers];
  id r = [_window firstResponder];

  if ([c length] == 0)
    return NO;
  if ([c characterAtIndex: 0] == 27 && [_backButton window] != nil)
    {
      [self back: nil];
      return YES;
    }
  if ([c characterAtIndex: 0] != '\r' && [c characterAtIndex: 0] != 3)
    return NO;
  if ([r isKindOfClass: [NSButton class]])
    {
      [r performClick: nil];
      return YES;
    }
  if ([_passphraseField window] == nil)
    return NO;
  [_window makeFirstResponder: nil];     /* the field takes what was typed */
  if ([[_passphraseField stringValue] length] == 0 && [_vault takesHello])
    {
      [self useHello: nil];
      return YES;
    }
  for (NSTextField *f in [self fields])
    if ([[f stringValue] length] == 0)
      {
        [_window makeFirstResponder: f];
        return YES;
      }
  [_goButton performClick: nil];
  return YES;
}

/* ---- Starting ---- */

- (IBAction) start: (id)sender
{
  _file = _savedCopy = nil;
  _joins = _recovers = NO;
  [self askForPassphrase];
}

- (IBAction) joinOther: (id)sender
{
  _file = _savedCopy = nil;
  _joins = YES;
  _recovers = NO;
  [self askForPassphrase];
}

- (IBAction) bringIn: (id)sender
{
  NSString *f = VTChooseFile(@"Bring in passwords", @[@"kdbx", @"csv"]);

  if (f == nil)
    return;
  _file = f;
  _savedCopy = nil;
  _joins = _recovers = NO;
  [self askForPassphrase];
}

- (IBAction) useCopy: (id)sender
{
  NSString *f = VTChooseFile(@"Use a saved copy", @[@"vaultcopy"]);

  if (f == nil)
    return;
  _savedCopy = f;
  _file = nil;
  _joins = _recovers = NO;
  [self askForPassphrase];
}

- (IBAction) recover: (id)sender
{
  _file = _savedCopy = nil;
  _joins = NO;
  _recovers = YES;
  [self askForPassphrase];
}

- (IBAction) noop: (id)sender
{
}

- (void) askForPassphrase
{
  if ([_window showScreen: @"Passphrase" owner: self] == nil)
    return;
  [_passphraseField setDelegate: self];
  if (_joins)
    {
      [(TRBoxView *)[_serverBox superview] setHidden: NO forSubview: _serverBox];
      [_heading setStringValue: @"Join your other computer"];
      [_advice setStringValue: @"Your other computer shows the server’s address under Settings,"
        @" Server and computers. The passphrase is for this computer only."];
      [_goButton setTitle: @"Show the code"];
      [_window makeFirstResponder: _serverField];
    }
  if (_recovers)
    {
      [(TRBoxView *)[_serverBox superview] setHidden: NO forSubview: _serverBox];
      [(TRBoxView *)[_codeBox superview] setHidden: NO forSubview: _codeBox];
      [_heading setStringValue: @"Get everything back"];
      [_advice setStringValue: @"Type your server’s address and the recovery code you wrote"
        @" down. Then choose a passphrase for this computer."];
      [_goButton setTitle: @"Get it back"];
      [_window makeFirstResponder: _codeField];
    }
  if (_forgot)
    {
      [(TRBoxView *)[_codeBox superview] setHidden: NO forSubview: _codeBox];
      [_heading setStringValue: @"Use your recovery code"];
      [_advice setStringValue: @"It’s the long code you were shown once, to write on paper."
        @" With it you can choose a new passphrase, and everything is still there. Without either,"
        @" nobody can open this vault."];
      [_goButton setTitle: @"Open"];
      [_window makeFirstResponder: _codeField];
    }
  if (_savedCopy == nil)
    return;
  [(TRBoxView *)[_codeBox superview] setHidden: NO forSubview: _codeBox];
  [_advice setStringValue: @"Type the recovery code you wrote down, then choose the passphrase"
    @" this computer’s vault will open with."];
  [_goButton setTitle: @"Restore"];
  [_window makeFirstResponder: _codeField];
}

- (IBAction) back: (id)sender
{
  if (_waits)
    {
      [_backButton setEnabled: NO];
      [_problem setStringValue: @"Stopping…"];
      _stops = YES;
      [_vault stopPairing];
    }
  else if (![_vault isBusy])
    [self show];
}

/* Get the vault from another computer. */
- (void) joinWith: (NSString *)passphrase
{
  NSString *address = [_serverField stringValue];

  [_vault pairWithServer: address passphrase: passphrase showCode: ^(NSString *code) {
    self->_waits = YES;
    self->_stops = NO;
    if ([self->_window showScreen: @"Pair" owner: self] != nil)
      [self->_codeLabel setStringValue: code];
  } done: ^(NSError *error) {
    BOOL waited = self->_waits;

    self->_waits = NO;
    if (error == nil)
      [self open];
    else
      {
        if (waited)
          {
            [self askForPassphrase];
            [self->_serverField setStringValue: address];
          }
        [self say: waited && self->_stops ? @"" : [error localizedDescription]
              at: self->_serverField];
      }
  }];
}

- (void) recoverWith: (NSString *)passphrase
{
  NSString *address = [_serverField stringValue], *code = [_codeField stringValue];
  void (^go)(NSString *) = ^(NSString *print) {
    [self busy: YES saying: @"Fetching your passwords…"];
    [self->_vault recoverFromServer: address fingerprint: print recoveryCode: code
                         passphrase: passphrase open: ^(NSString *url) {
      self->_page = url;
      [self busy: YES saying: @"Waiting for you to sign in…"];
      [self->_browserDialog beginForWindow: self->_window completion: ^(NSButton *pressed) {
        if (pressed != nil)
          [self->_vault stopSignIn];
      }];
      [self openPageAgain: nil];
    } done: ^(NSError *error) {
      self->_page = nil;
      if ([self->_browserDialog isShown])
        [self->_browserDialog end];
      if (error != nil)
        {
          [self say: [error localizedDescription] at: self->_codeField];
          return;
        }
      [self open];
      /* Where the lost ones are shut out. */
      [NSApp sendAction: @selector(showServer:) to: [self->_window screenOwner] from: nil];
      [self->_vault say: @"Everything is back. Now remove the computers you lost."];
    }];
  };

  [_vault meetServer: address done: ^(NSString *print, NSError *error) {
    if (print == nil)
      [self say: [error localizedDescription] at: self->_serverField];
    else if ([print length] == 0)
      go(print);
    else
      {
        [self->_fingerprint setText: [NSString stringWithFormat: @"Its certificate is its own, so"
          @" compare it. An invitation from its administrator ends with this:\n\n%@",
          VTGrouped(print)]];
        [self->_fingerprint beginForWindow: self->_window completion: ^(NSButton *pressed) {
          if (pressed != nil && ![[pressed title] isEqual: @"Cancel"])
            go(print);
          else
            [self busy: NO saying: @""];
        }];
      }
  }];
}

/* The company's sign-in page, when the server wants that first. */
- (IBAction) openPageAgain: (id)sender
{
  if (sender != nil)
    [[TRDialog dialogForButton: sender] keepOpen];
  VTOpenPage(_page != nil ? [NSURL URLWithString: _page] : nil, ^{
    [self->_vault stopSignIn];
  });
}

- (void) busy: (BOOL)busy saying: (NSString *)words
{
  [_problem setStringValue: words];
  for (NSControl *c in [self fields])
    [c setEnabled: !busy];
  [_goButton setEnabled: !busy];
  [_backButton setEnabled: !busy];
}

- (void) say: (NSString *)words at: (NSTextField *)field
{
  [self busy: NO saying: words];
  [_window makeFirstResponder: field];
  [_window update];
}

- (IBAction) makeVault: (id)sender
{
  NSString *p, *again;

  [_window makeFirstResponder: nil];
  p = [_passphraseField stringValue];
  again = [_againField stringValue];
  if ([p length] == 0)
    {
      [self say: @"Type a passphrase first." at: _passphraseField];
      return;
    }
  if (![p isEqualToString: again])
    {
      [self say: @"The two don’t match. Type it again." at: _againField];
      [_againField setStringValue: @""];
      return;
    }
  if ([VKVault strengthOf: p] < 2 && !_easy)
    {
      _easy = YES;
      [self say: @"That’s easy to guess, and whoever guesses it has everything. Choose a longer one, or go on with this."
             at: _passphraseField];
      return;
    }
  if (_joins)
    {
      [self busy: YES saying: @"Reaching the server…"];
      [self joinWith: p];
      return;
    }
  if (_recovers)
    {
      [self busy: YES saying: @"Reaching the server…"];
      [self recoverWith: p];
      return;
    }
  if (_forgot)
    {
      [self busy: YES saying: @"Opening your vault…"];
      [_vault recoverWithCode: [_codeField stringValue] newPassphrase: p done: ^(NSError *error) {
        if (error != nil)
          {
            [self say: [error localizedDescription] at: self->_codeField];
            return;
          }
        [self open];
        [self->_vault say: @"Your new passphrase is set. If you used a server, connect it again in Settings."];
      }];
      return;
    }
  [self busy: YES saying: _savedCopy == nil ? @"Making your vault…" : @"Restoring your passwords…"];
  if (_savedCopy != nil)
    [_vault restoreCopy: _savedCopy recoveryCode: [_codeField stringValue] passphrase: p
                   done: ^(NSError *error) {
      if (error != nil)
        [self say: [error localizedDescription] at: self->_codeField];
      else
        [self open];
    }];
  else
    [_vault createWithPassphrase: p done: ^(NSError *error) {
      if (error != nil)
        [self say: [error localizedDescription] at: self->_passphraseField];
      else
        [self offerWaysBack];
    }];
}

/* The recovery code and the saved copy, right after starting. Both can wait:
 * the status bar keeps a reminder. */
- (void) offerWaysBack
{
  [self screenWillGo];
  if ([_window showScreen: @"Safety" owner: self] == nil)
    {
      [self open];
      return;
    }
  /* Someone who chose Start may still have passwords elsewhere. */
  [(TRBoxView *)[_keepassButton superview] setHidden: _file != nil || [[_vault rows] count] > 0
                                         forSubview: _keepassButton];
  [(TRBoxView *)[_keepassButton superview] layoutTrellisIfNeeded];
  /* The focus ring only follows after a key or a click, and this is neither. */
  [_window update];
}

- (IBAction) makeCode: (id)sender
{
  __weak VTFirst *weak = self;

  [_codeButton setEnabled: NO];
  [_vault addRecoveryCode: ^(NSString *code, NSError *error) {
    VTFirst *me = weak;
    TRBoxView *column;

    if (me == nil || [me->_window screenOwner] != me || [me->_doneButton window] == nil)
      return;
    column = (TRBoxView *)[me->_paper superview];
    [me->_codeButton setEnabled: YES];
    [me->_problem setStringValue: code == nil ? [error localizedDescription]
      : VTCanPrint() ? @"" : @"There’s no printer set up here, so write the code down."];
    if (code == nil)
      return;
    [me->_codeLabel setStringValue: code];
    [column setHidden: NO forSubview: me->_paper];
    [(TRBoxView *)[me->_codeButton superview] setHidden: YES forSubview: me->_codeButton];
    [(TRBoxView *)[me->_printButton superview] setHidden: !VTCanPrint() forSubview: me->_printButton];
    [column layoutTrellisIfNeeded];
    [me->_window makeFirstResponder: VTCanPrint() ? me->_printButton : me->_saveButton];
    /* The focus ring only follows after a key or a click, and this is neither. */
    [me->_window update];
  }];
}

- (IBAction) printCode: (id)sender
{
  [_problem setStringValue: @"Printing…"];
  VTPrintCode([_codeLabel stringValue], ^(BOOL ok) {
    [self->_problem setStringValue: ok ? @"Sent to your printer. Check that you can read it."
      : @"It couldn’t be printed. Write the code down instead."];
  });
}

- (IBAction) saveCopy: (id)sender
{
  NSString *path = VTChooseNewFile(@"Save a copy", @"Passwords.vaultcopy");
  NSError *error = nil;

  if (path == nil)
    return;
  if ([_vault writeCopyTo: path error: &error])
    [_problem setStringValue: [NSString stringWithFormat: @"Saved %@.", [path lastPathComponent]]];
  else
    [_problem setStringValue: [error localizedDescription]];
}

- (IBAction) finish: (id)sender
{
  [self open];
}

- (IBAction) finishWithFile: (id)sender
{
  NSString *f = VTChooseFile(@"Bring in passwords", @[@"kdbx", @"csv"]);

  if (f == nil)
    return;
  _file = f;
  /* It may have locked while they chose. Then it's brought in once they're back. */
  if ([_vault isUnlocked])
    [self open];
}

/* ---- Unlocking ---- */

/* The field takes the PIN, or the passphrase. */
- (void) askPIN: (BOOL)pin
{
  _pin = pin;
  [_unlockLabel setStringValue: pin ? @"PIN" : @"Passphrase"];
  [_passphraseField tr_setAccessibilityLabel: pin ? @"PIN" : @"Passphrase"];
  [(TRBoxView *)[_otherWay superview] setHidden: !pin forSubview: _otherWay];
}

- (IBAction) usePassphrase: (id)sender
{
  if ([_vault isBusy])
    return;
  [self askPIN: NO];
  [_passphraseField setStringValue: @""];
  [self say: @"" at: _passphraseField];
}

- (IBAction) useHello: (id)sender
{
  if ([_vault isBusy] || ![_vault takesHello])
    return;
  [_passphraseField setStringValue: @""];
  [self busy: YES saying: @"Windows Hello is asking you…"];
  [_vault unlockWithHello: ^(NSError *error) {
    if (error == nil)
      {
        [self open];
        return;
      }
    if ([error code] != VAULT_SAID_NO)
      [(TRBoxView *)[self->_helloWay superview] setHidden: YES forSubview: self->_helloWay];
    [self say: [error localizedDescription] at: self->_passphraseField];
  }];
}

- (IBAction) forgot: (id)sender
{
  if ([_vault isBusy])
    return;
  _file = _savedCopy = nil;
  _joins = _recovers = NO;
  _forgot = YES;
  [self askForPassphrase];
}

/* What they typed is often the right passphrase with a slip in it, or another
 * one of theirs. The old screen goes, with all that kept a copy of it. */
- (void) refuse: (NSError *)error
{
  BOOL pin = _pin, shown = ![_passphraseField isKindOfClass: [NSSecureTextField class]];

  [self show];
  if (pin != _pin)
    [self askPIN: pin];
  if (shown)
    [self peek: _peekButton];
  if (_whenRefused != nil)
    _whenRefused();
  [self say: [error localizedDescription] at: _passphraseField];
}

- (IBAction) unlock: (id)sender
{
  NSString *p;
  BOOL had;

  [_window makeFirstResponder: nil];
  p = [_passphraseField stringValue];
  if ([p length] == 0 && [_vault takesHello])
    {
      [self useHello: sender];
      return;
    }
  if ([p length] == 0)
    {
      [self say: _pin ? @"Type your PIN." : @"Type your passphrase." at: _passphraseField];
      return;
    }
  [self busy: YES saying: @"Unlocking…"];
  if (_pin)
    {
      [_vault unlockWithPIN: p done: ^(NSError *error) {
        if (error == nil)
          {
            [self open];
            return;
          }
        self->_pin = [error code] == VAULT_WRONG_KEY;
        [self refuse: error];
      }];
      return;
    }
  had = [_vault takesHello];
  [_vault unlockWithPassphrase: p done: ^(NSError *error) {
    if (error != nil)
      {
        [self refuse: error];
        return;
      }
    [self open];
    /* The first time since the app started: Windows Hello has nothing yet. */
    if (!had && [self->_vault isHeld] && [self->_vault canUseHello])
      [self->_vault keepForHelloWithPassphrase: p done: ^(NSError *e) {
        if (e != nil && [self->_vault isUnlocked])
          [self->_vault say: @"Windows Hello isn’t ready, so your passphrase unlocks Vault until you start it again."];
      }];
  }];
}

- (void) open
{
  NSString *f = _file;

  _file = _savedCopy = nil;
  _joins = _recovers = _forgot = _easy = NO;
  if (_whenOpen != nil)
    _whenOpen(f);
}

- (BOOL) windowShouldClose: (id)sender
{
  [NSApp terminate: nil];
  return NO;
}

@end
