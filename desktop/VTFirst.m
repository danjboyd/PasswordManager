#import "VTFirst.h"

@interface VTFirst ()
@property (nonatomic, strong) NSButton *startButton, *backButton, *goButton, *saveButton, *doneButton, *codeButton;
@property (nonatomic, strong) NSTextField *codeField, *passphraseField, *againField;
@property (nonatomic, strong) NSTextField *advice, *problem, *codeLabel;
@property (nonatomic, strong) TRBoxView *codeBox, *paper;
- (IBAction) start: (id)sender;
- (IBAction) bringIn: (id)sender;
- (IBAction) useCopy: (id)sender;
- (IBAction) back: (id)sender;
- (IBAction) makeVault: (id)sender;
- (IBAction) makeCode: (id)sender;
- (IBAction) saveCopy: (id)sender;
- (IBAction) finish: (id)sender;
- (IBAction) unlock: (id)sender;
@end

@implementation VTFirst
{
  VTWindow *_window;
  VKVault *_vault;
  NSString *_file;        /* to bring in once there's a vault */
  NSString *_savedCopy;   /* to restore from */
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
}

/* ---- VTScreen ---- */

- (void) screenDidAppear
{
  NSView *first = _startButton;

  if ([_codeField window] != nil && ![[_codeBox superview] isHidden] && _savedCopy != nil)
    first = _codeField;
  else if ([_passphraseField window] != nil)
    first = _passphraseField;
  else if ([_doneButton window] != nil)
    first = _codeButton;
  [_window makeFirstResponder: first];
}

- (void) screenWillGo
{
  for (NSTextField *f in [self fields])
    [f setStringValue: @""];
  [_codeLabel setStringValue: @""];
}

- (NSArray *) fields
{
  NSMutableArray *a = [NSMutableArray array];

  if (_codeField != nil && _savedCopy != nil)
    [a addObject: _codeField];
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
  [self askForPassphrase];
}

- (IBAction) bringIn: (id)sender
{
  NSString *f = VTChooseFile(@[@"kdbx", @"csv"]);

  if (f == nil)
    return;
  _file = f;
  _savedCopy = nil;
  [self askForPassphrase];
}

- (IBAction) useCopy: (id)sender
{
  NSString *f = VTChooseFile(@[@"vaultcopy"]);

  if (f == nil)
    return;
  _savedCopy = f;
  _file = nil;
  [self askForPassphrase];
}

- (void) askForPassphrase
{
  if ([_window showScreen: @"Passphrase" owner: self] == nil || _savedCopy == nil)
    return;
  [(TRBoxView *)[_codeBox superview] setHidden: NO forSubview: _codeBox];
  [_advice setStringValue: @"Type the recovery code you wrote down, then choose the passphrase"
    @" this computer’s vault will open with."];
  [_goButton setTitle: @"Restore"];
  [_window makeFirstResponder: _codeField];
}

- (IBAction) back: (id)sender
{
  if (![_vault isBusy])
    [self show];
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
    [self open];
}

- (IBAction) makeCode: (id)sender
{
  TRBoxView *column = (TRBoxView *)[_paper superview];
  NSError *error = nil;
  NSString *code = [_vault addRecoveryCode: &error];

  [_problem setStringValue: code != nil ? @"" : [error localizedDescription]];
  if (code == nil)
    return;
  [_codeLabel setStringValue: code];
  [column setHidden: NO forSubview: _paper];
  [column setHidden: YES forSubview: _codeButton];
  [column layoutTrellisIfNeeded];
  [_window makeFirstResponder: _saveButton];
}

- (IBAction) saveCopy: (id)sender
{
  NSString *path = VTChooseNewFile(@"Passwords.vaultcopy", @"vaultcopy");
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

/* ---- Unlocking ---- */

- (IBAction) unlock: (id)sender
{
  NSString *p;

  [_window makeFirstResponder: nil];
  p = [_passphraseField stringValue];
  if ([p length] == 0)
    {
      [self say: @"Type your passphrase." at: _passphraseField];
      return;
    }
  [self busy: YES saying: @"Unlocking…"];
  [_vault unlockWithPassphrase: p done: ^(NSError *error) {
    if (error != nil)
      {
        [self->_passphraseField setStringValue: @""];
        [self say: [error localizedDescription] at: self->_passphraseField];
      }
    else
      [self open];
  }];
}

- (void) open
{
  NSString *f = _file;

  _file = _savedCopy = nil;
  if (_whenOpen != nil)
    _whenOpen(f);
}

- (BOOL) windowShouldClose: (id)sender
{
  [NSApp terminate: nil];
  return NO;
}

@end
