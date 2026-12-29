#import "VMMain.h"
#import "VMApp.h"
#import "VMLook.h"
#import "VMKeeper.h"
#import "VTSquares.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, VMWay) { VMStart, VMJoin, VMCopy, VMRecover, VMForgot };

static void showNewCode(NSWindow *window, VKServer *server, void (^done)(NSString *problem));

@implementation VMFirst
{
  VKVault *_vault;
  void (^_opened)(void);
  NSStackView *_column;
  NSTextField *_pass, *_again, *_server, *_code, *_problem, *_strength;
  NSButton *_go, *_back;
  VMWay _way;
  NSString *_copy;
  NSURL *_page;
  BOOL _waits, _stops;
  BOOL _easy;      /* they know that their passphrase is easy to guess */
}

- (instancetype) initWithVault: (VKVault *)vault opened: (void (^)(void))opened
{
  if ((self = [super initWithNibName: nil bundle: nil]) != nil)
    {
      _vault = vault;
      _opened = [opened copy];
    }
  return self;
}

- (void) loadView
{
  NSView *v = [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 900, 600)];

  _column = [NSStackView new];
  [_column setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [_column setAlignment: NSLayoutAttributeLeading];
  [_column setSpacing: 8];
  [_column setTranslatesAutoresizingMaskIntoConstraints: NO];
  [v addSubview: _column];
  [NSLayoutConstraint activateConstraints: @[
    [[_column centerXAnchor] constraintEqualToAnchor: [v centerXAnchor]],
    [[_column centerYAnchor] constraintEqualToAnchor: [v centerYAnchor]],
    [[_column widthAnchor] constraintEqualToConstant: 380],
  ]];
  [self setView: v];
}

/* ---- Pieces ---- */

- (void) clear: (NSString *)title text: (NSString *)text
{
  (void)[self view];
  for (NSTextField *f in [self fields])
    [f setStringValue: @""];
  _pass = _again = _server = _code = _strength = nil;
  _go = _back = nil;
  for (NSView *v in [[_column arrangedSubviews] copy])
    [v removeFromSuperview];
  [self add: VMLabel(title, VMFont(26, NSFontWeightMedium), [NSColor labelColor]) after: 6];
  if ([text length] > 0)
    [self add: VMWords(text) after: 18];
  _problem = VMWords(@"");
}

- (void) add: (NSView *)v after: (CGFloat)gap
{
  [_column addArrangedSubview: v];
  [[[v widthAnchor] constraintLessThanOrEqualToConstant: 380] setActive: YES];
  [_column setCustomSpacing: gap afterView: v];
}

- (NSTextField *) field: (NSString *)label secret: (BOOL)secret
{
  NSTextField *f = secret ? [NSSecureTextField new] : [NSTextField new];

  [f setAccessibilityLabel: label];
  [f setControlSize: NSControlSizeLarge];
  [f setDelegate: self];
  [self add: VMLabel(label, [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor]) after: 4];
  [self add: f after: 12];
  [[[f widthAnchor] constraintEqualToConstant: 380] setActive: YES];
  return f;
}

- (NSArray<NSTextField *> *) fields
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSTextField *f in @[_code ?: [NSNull null], _server ?: [NSNull null], _pass ?: [NSNull null],
                           _again ?: [NSNull null]])
    if ((id)f != [NSNull null])
      [a addObject: f];
  return a;
}

- (void) go: (NSString *)title action: (SEL)action back: (BOOL)back
{
  NSStackView *row = [NSStackView new];

  _go = VMButton(title, self, action);
  [_go setControlSize: NSControlSizeLarge];
  [_go setKeyEquivalent: @"\r"];
  if (back)
    {
      _back = VMButton(@"Back", self, @selector(back:));
      [_back setControlSize: NSControlSizeLarge];
      [_back setKeyEquivalent: @"\e"];
      [row addArrangedSubview: _back];
    }
  [row addArrangedSubview: _go];
  [self add: _problem after: 10];
  [self add: row after: 0];
}

- (void) busy: (BOOL)busy saying: (NSString *)words
{
  [_problem setStringValue: words];
  for (NSControl *c in [self fields])
    [c setEnabled: !busy];
  [_go setEnabled: !busy];
  [_back setEnabled: !busy];
}

- (void) say: (NSString *)words at: (NSTextField *)field
{
  [self busy: NO saying: words];
  [[[self view] window] makeFirstResponder: field];
  if ([words length] > 0)
    NSAccessibilityPostNotificationWithUserInfo([[self view] window],
      NSAccessibilityAnnouncementRequestedNotification,
      @{ NSAccessibilityAnnouncementKey: words,
         NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
}

/* ---- Screens ---- */

- (void) show
{
  if ([_vault exists])
    {
      [self clear: @"Vault is locked" text: @""];
      _pass = [self field: @"Passphrase" secret: YES];
      [self go: @"Unlock" action: @selector(unlock:) back: NO];
      if ([self hasFinger])
        {
          [_column setCustomSpacing: 10 afterView: [[_column arrangedSubviews] lastObject]];
          [self add: VMButton(@"Use Touch ID", self, @selector(useFinger:)) after: 0];
        }
      [_column setCustomSpacing: 10 afterView: [[_column arrangedSubviews] lastObject]];
      [self add: VMButton(@"Forgot your passphrase?", self, @selector(forgot:)) after: 0];
      [[[self view] window] makeFirstResponder: _pass];
      return;
    }
  [self clear: @"Welcome to Vault"
         text: @"Your passwords stay on this Mac, encrypted. No account and no server are needed."];
  [self way: @"Start" action: @selector(start:) main: YES];
  [self way: @"Join another device of yours…" action: @selector(join:) main: NO];
  [self way: @"Restore a saved copy…" action: @selector(useCopy:) main: NO];
  [self way: @"I lost my devices…" action: @selector(recover:) main: NO];
}

- (void) way: (NSString *)title action: (SEL)action main: (BOOL)main
{
  NSButton *b = VMButton(title, self, action);

  [b setControlSize: NSControlSizeLarge];
  if (main)
    [b setKeyEquivalent: @"\r"];
  [self add: b after: main ? 18 : 8];
}

- (void) start: (id)sender { (void)sender; [self askFor: VMStart]; }
- (void) join: (id)sender { (void)sender; [self askFor: VMJoin]; }
- (void) forgot: (id)sender { (void)sender; if (![_vault isBusy]) [self askFor: VMForgot]; }
- (void) recover: (id)sender { (void)sender; [self askFor: VMRecover]; }

- (void) useCopy: (id)sender
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  (void)sender;
  [p setAllowedContentTypes: @[[UTType typeWithFilenameExtension: @"vaultcopy"]]];
  [p beginSheetModalForWindow: [[self view] window] completionHandler: ^(NSModalResponse r) {
    if (r != NSModalResponseOK)
      return;
    self->_copy = [[p URL] path];
    [self askFor: VMCopy];
  }];
}

- (void) askFor: (VMWay)way
{
  static NSString *const titles[] = { @"Choose a passphrase", @"Join your other device",
    @"Restore a saved copy", @"Get everything back", @"Use your recovery code" };
  static NSString *const texts[] = {
    @"It opens the vault on this Mac. Four or more unrelated words are easy to remember and hard to guess.",
    @"Your other device shows the server’s address in its settings. The passphrase is for this Mac only.",
    @"Type the recovery code you wrote down, then choose the passphrase this Mac’s vault will open with.",
    @"Type your server’s address and the recovery code you wrote down. Then choose a passphrase for this Mac.",
    @"It’s the long code you were shown once, to write on paper. With it you can choose a new passphrase,"
    @" and everything is still there. Without either, nobody can open this vault." };
  static NSString *const goes[] = { @"Make the vault", @"Show the code", @"Restore", @"Get it back", @"Open" };

  _way = way;
  [self clear: titles[way] text: texts[way]];
  if (way == VMCopy || way == VMRecover || way == VMForgot)
    _code = [self field: @"Recovery code" secret: NO];
  if (way == VMJoin || way == VMRecover)
    _server = [self field: @"Server’s address" secret: NO];
  _pass = [self field: @"Passphrase" secret: YES];
  _strength = VMWords(@"");
  [_column setCustomSpacing: 4 afterView: _pass];
  [self add: _strength after: 8];
  _again = [self field: @"The same again" secret: YES];
  [self go: goes[way] action: @selector(make:) back: YES];
  [[[self view] window] makeFirstResponder: [[self fields] firstObject]];
}

- (void) controlTextDidChange: (NSNotification *)n
{
  if ([n object] == _pass)
    [_strength setStringValue: [VKVault strengthText: [_pass stringValue]]];
}

/* Return goes on to the next empty field before it presses the button. */
- (BOOL) control: (NSControl *)c textView: (NSTextView *)t doCommandBySelector: (SEL)a
{
  (void)c; (void)t;
  if (a != @selector(insertNewline:))
    return NO;
  for (NSTextField *f in [self fields])
    if (f != c && [[f stringValue] length] == 0)
      {
        [[[self view] window] makeFirstResponder: f];
        return YES;
      }
  [_go performClick: nil];
  return YES;
}

- (void) back: (id)sender
{
  (void)sender;
  if (_waits)
    {
      _stops = YES;
      [_back setEnabled: NO];
      [_problem setStringValue: @"Stopping…"];
      [_vault stopPairing];
    }
  else if (![_vault isBusy])
    [self show];
}

/* ---- Opening ---- */

- (void) open
{
  for (NSTextField *f in [self fields])
    [f setStringValue: @""];
  _opened();
}

- (BOOL) hasFinger { return [_vault takesHeldKey] && [VMKeeper canAsk] && [VMKeeper has]; }

- (void) useFinger: (id)sender
{
  (void)sender;
  if ([_vault isBusy] || ![_go isEnabled])
    return;
  [self busy: YES saying: @""];
  [VMKeeper take: @"unlock your passwords" done: ^(NSMutableData *key) {
    if (key == nil)
      {
        [self say: @"" at: self->_pass];
        return;
      }
    [self->_vault unlockWithHeldKey: key done: ^(NSError *error) {
      if (error != nil)
        [self say: [error localizedDescription] at: self->_pass];
      else
        [self open];
    }];
  }];
}

- (void) unlock: (id)sender
{
  NSString *typed = [_pass stringValue];

  (void)sender;
  if ([[_pass stringValue] length] == 0 || [_vault isBusy])
    return;
  [self busy: YES saying: @"Unlocking…"];
  [_vault unlockWithPassphrase: [_pass stringValue] done: ^(NSError *error) {
    if (error == nil)
      {
        /* A finger was added or removed, and the system dropped the key. With
         * the passphrase typed, it may have another. */
        if ([self->_vault isHeld] && [VMKeeper canAsk] && ![VMKeeper has])
          [self->_vault holdKeyWithPassphrase: typed done: ^(NSMutableData *key, NSError *e) {
            (void)e;
            if (key != nil)
              [VMKeeper keep: key];
          }];
        [self open];
        return;
      }
    /* What they typed is often the right one with a slip in it, or another one
     * of theirs. The old field goes, with what AppKit remembers of it. */
    [self busy: NO saying: @""];
    [self show];
    [self say: [error localizedDescription] at: self->_pass];
    [(VMApp *)[NSApp delegate] forgetTyped];
  }];
}

- (void) make: (id)sender
{
  NSString *p = [_pass stringValue];
  VKDone done = ^(NSError *error) {
    if (error != nil)
      [self say: [error localizedDescription] at: self->_code ?: self->_pass];
    else
      [self open];
  };

  (void)sender;
  if ([_vault isBusy])
    return;
  if ([p length] == 0)
    {
      [self say: @"Type a passphrase first." at: _pass];
      return;
    }
  if (![p isEqualToString: [_again stringValue]])
    {
      [_again setStringValue: @""];
      [self say: @"The two don’t match. Type it again." at: _again];
      return;
    }
  if ([VKVault strengthOf: p] < 2 && !_easy)
    {
      _easy = YES;
      [self say: @"That’s easy to guess, and whoever guesses it has everything. Choose a longer one, or go on with this."
             at: _pass];
      return;
    }
  if (_way == VMStart)
    {
      [self busy: YES saying: @"Making your vault…"];
      [_vault createWithPassphrase: p done: ^(NSError *error) {
        if (error != nil)
          done(error);
        else
          [self offerWaysBack];
      }];
    }
  else if (_way == VMCopy)
    {
      [self busy: YES saying: @"Restoring your passwords…"];
      [_vault restoreCopy: _copy recoveryCode: [_code stringValue] passphrase: p done: done];
    }
  else if (_way == VMForgot)
    {
      [self busy: YES saying: @"Opening your vault…"];
      [_vault recoverWithCode: [_code stringValue] newPassphrase: p done: done];
    }
  else
    {
      [self busy: YES saying: @"Reaching the server…"];
      if (_way == VMJoin)
        [self joinWith: p];
      else
        [self recoverWith: p];
    }
}

- (void) joinWith: (NSString *)p
{
  NSString *address = [_server stringValue];

  [_vault pairWithServer: address passphrase: p showCode: ^(NSString *code) {
    NSTextField *l;

    self->_waits = YES;
    self->_stops = NO;
    [self clear: @"Type this on your other device"
           text: @"In its settings, choose Let a device in. The code works once, for 10 minutes."];
    l = VMLabel(code, [NSFont monospacedSystemFontOfSize: 20 weight: NSFontWeightMedium], [NSColor labelColor]);
    [l setLineBreakMode: NSLineBreakByWordWrapping];
    [l setMaximumNumberOfLines: 0];
    [l setAccessibilityLabel: @"Code"];
    [self add: l after: 18];
    [self go: @"Waiting…" action: NULL back: YES];
    [self->_go setHidden: YES];
    [self->_back setTitle: @"Stop"];
  } done: ^(NSError *error) {
    BOOL waited = self->_waits;

    self->_waits = NO;
    if (error == nil)
      {
        [self open];
        return;
      }
    if (waited)
      {
        [self askFor: VMJoin];
        [self->_server setStringValue: address];
      }
    [self say: waited && self->_stops ? @"" : [error localizedDescription] at: self->_server];
  }];
}

- (void) recoverWith: (NSString *)p
{
  NSString *address = [_server stringValue], *code = [_code stringValue];
  void (^go)(NSString *) = ^(NSString *print) {
    [self busy: YES saying: @"Fetching your passwords…"];
    [self->_vault recoverFromServer: address fingerprint: print recoveryCode: code passphrase: p
                               open: ^(NSString *url) {
      NSURL *u = [NSURL URLWithString: url];

      [self busy: YES saying: @"Waiting for you to sign in, in your browser…"];
      if (u == nil || ![[NSWorkspace sharedWorkspace] openURL: u])
        [self->_vault stopSignIn];
    } done: ^(NSError *error) {
      if (error != nil)
        {
          [self say: [error localizedDescription] at: self->_code];
          return;
        }
      [self open];
      [self->_vault say: @"Everything is back. Now remove the devices you lost, in Settings."];
    }];
  };

  [_vault meetServer: address done: ^(NSString *print, NSError *error) {
    NSAlert *a;

    if (print == nil)
      {
        [self say: [error localizedDescription] at: self->_server];
        return;
      }
    if ([print length] == 0)
      {
        go(print);
        return;
      }
    a = [NSAlert new];
    [a setMessageText: @"Is this your server?"];
    [a setInformativeText: [@"Its certificate is its own, so compare it. An invitation from its"
      @" administrator ends with this:\n\n" stringByAppendingString: print]];
    [a addButtonWithTitle: @"They match"];
    [a addButtonWithTitle: @"Cancel"];
    [a beginSheetModalForWindow: [[self view] window] completionHandler: ^(NSModalResponse r) {
      if (r == NSAlertFirstButtonReturn)
        go(print);
      else
        [self busy: NO saying: @""];
    }];
  }];
}

/* Right after starting. Both can wait: the window's foot keeps a reminder. */
- (void) offerWaysBack
{
  [self clear: @"If you forget the passphrase"
         text: @"Nobody can reset it. A recovery code on paper opens this vault without it. If this Mac"
    @" is lost, you also need a saved copy or a server. Both are in Settings too, under Recovery."];
  [self way: @"Make a recovery code" action: @selector(makeCode:) main: YES];
  [self way: @"Save a copy in a folder…" action: @selector(saveCopy:) main: NO];
  /* Someone who chose Start may still have passwords elsewhere. */
  if ([[_vault rows] count] == 0)
    [self way: @"Bring in a KeePass file…" action: @selector(finishWithFile:) main: NO];
  [self go: @"Go to my passwords" action: @selector(finish:) back: NO];
  /* Only one button is the blue one, and first it's the code's. */
  [_go setKeyEquivalent: @""];
}

- (void) finish: (id)sender { (void)sender; [self open]; }

- (void) finishWithFile: (id)sender
{
  [self open];
  /* The list has taken over the window, and brings in files itself. */
  [NSApp sendAction: @selector(bringIn:) to: nil from: sender];
}

- (void) makeCode: (NSButton *)b
{
  [b setEnabled: NO];
  showNewCode([[self view] window], [_vault mainServer], ^(NSString *problem) {
    BOOL made = [problem length] == 0;

    [b setEnabled: !made];
    [b setKeyEquivalent: made ? @"" : @"\r"];
    [self->_go setKeyEquivalent: made ? @"\r" : @""];
    [self->_problem setStringValue: problem];
  });
}

- (void) saveCopy: (id)sender
{
  (void)sender;
  VMSaveCopy([[self view] window], _vault, ^(NSString *words) {
    [self->_problem setStringValue: words];
  });
}

@end

/* ---- Shared with Settings ---- */

void
VMShowNewCode(NSWindow *window, VKServer *server, void (^done)(NSString *problem))
{
  NSAlert *ask = [NSAlert new];

  [ask setMessageText: @"Make a recovery code?"];
  [ask setInformativeText: [server hasRecoveryCode]
    ? @"You’ll see it once, so have pen and paper ready. The code you have goes on working, until you remove it."
    : @"It opens your vault if you forget the passphrase. You’ll see it once, so have pen and paper ready."];
  [ask addButtonWithTitle: @"Make a code"];
  [ask addButtonWithTitle: @"Cancel"];
  [ask beginSheetModalForWindow: window completionHandler: ^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn)
      dispatch_async(dispatch_get_main_queue(), ^{ showNewCode(window, server, done); });
    else
      done(@"");
  }];
}

static void
showNewCode(NSWindow *window, VKServer *server, void (^done)(NSString *problem))
{
  [server addRecoveryCode: ^(NSString *code, NSError *error) {
    NSAlert *a = [NSAlert new];
    NSTextField *l;

    if (code == nil)
      {
        done([error localizedDescription] ?: @"That didn’t work.");
        return;
      }
    l = VMLabel(code, [NSFont monospacedSystemFontOfSize: 15 weight: NSFontWeightMedium], [NSColor labelColor]);
    [l setLineBreakMode: NSLineBreakByWordWrapping];
    [l setMaximumNumberOfLines: 0];
    [l setPreferredMaxLayoutWidth: 300];
    [l setAccessibilityLabel: @"Recovery code"];
    [l setFrameSize: [l fittingSize]];
    [a setMessageText: @"Your recovery code"];
    [a setInformativeText: @"Write it down or print it, and keep it away from this Mac. Whoever has it"
      @" and your server or a saved copy can read everything. It isn’t shown again."];
    [a setAccessoryView: l];
    [a addButtonWithTitle: @"I wrote it down"];
    [a addButtonWithTitle: @"Print…"];
    [a beginSheetModalForWindow: window completionHandler: ^(NSModalResponse r) {
      if (r == NSAlertSecondButtonReturn)
        VMPrintCode(code);
      [l setStringValue: @""];
      done(@"");
    }];
  }];
}

void
VMShowPersonCode(NSWindow *window, VKServer *server)
{
  NSAlert *a = [NSAlert new];
  NSString *code = server.personCode;
  VTSquares *q = [[VTSquares alloc] initWithFrame: NSMakeRect(0, 34, 232, 232)];
  NSTextField *l = VMLabel(code, [NSFont monospacedSystemFontOfSize: 13 weight: NSFontWeightMedium], [NSColor labelColor]);
  NSView *both = [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 232, 266)];

  q.text = code;
  [q setAccessibilityElement: YES];
  [q setAccessibilityRole: NSAccessibilityImageRole];
  [q setAccessibilityLabel: @"Your sharing code as a QR code"];
  [l setSelectable: YES];
  [l setAlignment: NSTextAlignmentCenter];
  [l setFrame: NSMakeRect(0, 4, 232, 20)];
  [both addSubview: q];
  [both addSubview: l];
  [a setMessageText: @"Your sharing code"];
  [a setInformativeText: @"Someone who wants to share with you scans it with the iPhone app, or you read it out"
    @" to them. It isn’t secret."];
  [a setAccessoryView: both];
  [a addButtonWithTitle: @"Done"];
  [a beginSheetModalForWindow: window completionHandler: nil];
}

void
VMPrintCode(NSString *code)
{
  NSTextView *t = [[NSTextView alloc] initWithFrame: NSMakeRect(0, 0, 450, 600)];

  [t setString: [NSString stringWithFormat: @"Vault recovery code\n\n%@\n\nKeep this paper safe. It opens"
    @" your vault together with your server or a saved copy.", code]];
  [t setFont: [NSFont monospacedSystemFontOfSize: 14 weight: NSFontWeightRegular]];
  /* The job's title is seen by others in the printer's queue. */
  {
    NSPrintOperation *op = [NSPrintOperation printOperationWithView: t];

    [op setJobTitle: @"Vault"];
    [op runOperation];
  }
}

void
VMSaveCopy(NSWindow *window, VKVault *vault, void (^done)(NSString *words))
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  [p setCanChooseFiles: NO];
  [p setCanChooseDirectories: YES];
  [p setCanCreateDirectories: YES];
  [p setPrompt: @"Save here"];
  [p setMessage: @"The copy is encrypted. Your recovery code opens it."];
  [p beginSheetModalForWindow: window completionHandler: ^(NSModalResponse r) {
    NSError *error = nil;

    if (r != NSModalResponseOK || ![vault isUnlocked])
      return;
    if ([vault writeCopyTo: [[[p URL] path] stringByAppendingPathComponent: @"Passwords.vaultcopy"]
                     error: &error])
      done([vault message]);
    else
      done([error localizedDescription] ?: @"That didn’t work.");
  }];
}
