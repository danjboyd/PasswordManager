#import "VMPage.h"
#import "VMLook.h"

BOOL (^VMOpenPage)(NSURL *) = ^BOOL(NSURL *url) { return [[NSWorkspace sharedWorkspace] openURL: url]; };

/* A button that knows what to do. */
@interface VMAct : NSButton
@property (copy) void (^act)(void);
@end
@implementation VMAct
- (void) go: (id)sender { (void)sender; if (_act != nil) _act(); }
@end

@interface VMTop : NSView
@end
@implementation VMTop
- (BOOL) isFlipped { return YES; }
@end

static const CGFloat across = 520, margin = 24;

@implementation VMPage
{
  NSStackView *_lines;
  NSString *_drawn;
}

- (instancetype) initWithVault: (VKVault *)vault
{
  if ((self = [super initWithNibName: nil bundle: nil]) != nil)
    _vault = vault;
  return self;
}

- (void) loadView
{
  NSScrollView *s = [[NSScrollView alloc] initWithFrame: NSMakeRect(0, 0, across, 430)];
  VMTop *top = [VMTop new];

  _lines = [NSStackView new];
  [_lines setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [_lines setAlignment: NSLayoutAttributeLeading];
  [_lines setSpacing: 12];
  [top addSubview: _lines];
  [s setDocumentView: top];
  [s setHasVerticalScroller: YES];
  [s setDrawsBackground: NO];
  for (NSView *v in @[top, _lines])
    [v setTranslatesAutoresizingMaskIntoConstraints: NO];
  [NSLayoutConstraint activateConstraints: @[
    [[s widthAnchor] constraintEqualToConstant: across],
    [[s heightAnchor] constraintEqualToConstant: 430],
    [[top topAnchor] constraintEqualToAnchor: [[s contentView] topAnchor]],
    [[top leadingAnchor] constraintEqualToAnchor: [[s contentView] leadingAnchor]],
    [[top widthAnchor] constraintEqualToAnchor: [[s contentView] widthAnchor]],
    [[_lines topAnchor] constraintEqualToAnchor: [top topAnchor] constant: 20],
    [[_lines leadingAnchor] constraintEqualToAnchor: [top leadingAnchor] constant: margin],
    [[_lines trailingAnchor] constraintEqualToAnchor: [top trailingAnchor] constant: -margin],
    [[_lines bottomAnchor] constraintEqualToAnchor: [top bottomAnchor] constant: -margin],
  ]];
  [self setView: s];
}

- (NSString *) state { return @""; }
- (void) draw { }

- (void) clear
{
  _drawn = nil;
  for (NSView *v in [[_lines arrangedSubviews] copy])
    [v removeFromSuperview];
}

- (void) refresh
{
  NSString *now;

  if (![_vault isUnlocked])
    {
      [self clear];
      return;
    }
  (void)[self view];
  now = [self state];
  if ([now isEqual: _drawn])
    return;
  [self clear];
  _drawn = now;
  [self draw];
}

/* ---- Lines ---- */

- (void) put: (NSView *)v
{
  [_lines addArrangedSubview: v];
  [[[v widthAnchor] constraintEqualToAnchor: [_lines widthAnchor]] setActive: YES];
}

- (void) heading: (NSString *)text back: (void (^)(void))back
{
  NSTextField *l = VMLabel(text, VMFont(20, NSFontWeightMedium), [NSColor labelColor]);

  [l setLineBreakMode: NSLineBreakByTruncatingTail];
  [l setContentCompressionResistancePriority: 200 forOrientation: NSLayoutConstraintOrientationHorizontal];
  if (back != nil)
    {
      NSButton *b = [self button: @"Back" about: nil act: back];
      NSStackView *row = [NSStackView stackViewWithViews: @[b, l]];

      [row setSpacing: 12];
      [self put: row];
    }
  else
    [self put: l];
}

- (void) words: (NSString *)text
{
  NSTextField *l = VMWords(text);

  [l setPreferredMaxLayoutWidth: across - 2 * margin - 16];
  [self put: l];
}

- (void) line: (NSString *)title under: (NSString *)under buttons: (NSArray *)buttons
{
  NSTextField *a = VMLabel(title, [NSFont systemFontOfSize: 13 weight: NSFontWeightMedium], [NSColor labelColor]);
  NSTextField *b = VMWords(under);
  NSStackView *text = [NSStackView stackViewWithViews: [under length] > 0 ? @[a, b] : @[a]], *row;
  NSBox *rule = [NSBox new];

  [a setLineBreakMode: NSLineBreakByTruncatingTail];
  [a setContentCompressionResistancePriority: 200 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [b setFont: [NSFont systemFontOfSize: 11]];
  [text setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [text setAlignment: NSLayoutAttributeLeading];
  [text setSpacing: 2];
  [text setHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  row = [NSStackView stackViewWithViews: [@[text] arrayByAddingObjectsFromArray: buttons]];
  [row setSpacing: 8];
  for (NSButton *x in buttons)
    [x setContentCompressionResistancePriority: 760 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [self put: row];
  [rule setBoxType: NSBoxSeparator];
  [self put: rule];
}

- (void) buttons: (NSArray *)buttons
{
  NSView *gap = [NSView new];
  NSStackView *row = [NSStackView stackViewWithViews: [buttons arrayByAddingObject: gap]];

  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [self put: row];
}

- (NSButton *) button: (NSString *)title about: (NSString *)what act: (void (^)(void))act
{
  VMAct *b = [VMAct buttonWithTitle: title target: nil action: @selector(go:)];

  [b setTarget: b];
  [b setAct: act];
  if (what != nil)
    [b setAccessibilityLabel: [NSString stringWithFormat: @"%@ %@", title, what]];
  return b;
}

/* ---- Asking ---- */

- (void) told: (NSError *)error else: (NSString *)words
{
  NSAlert *a = [NSAlert new];

  if (![_vault isUnlocked])
    return;
  [self refresh];
  if (error == nil)
    {
      [_vault say: words];
      return;
    }
  [a setMessageText: [error localizedDescription] ?: @"That didn’t work."];
  [a beginSheetModalForWindow: [[self view] window] completionHandler: nil];
}

- (void) ask: (NSString *)title text: (NSString *)text go: (NSString *)go destroys: (BOOL)destroys then: (void (^)(void))then
{
  NSAlert *a = [NSAlert new];

  if (![_vault isUnlocked])
    return;
  [a setMessageText: title];
  [a setInformativeText: text];
  [[a addButtonWithTitle: go] setHasDestructiveAction: destroys];
  [a addButtonWithTitle: @"Cancel"];
  [a beginSheetModalForWindow: [[self view] window] completionHandler: ^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn && [self->_vault isUnlocked])
      then();
  }];
}

- (void) ask: (NSString *)title text: (NSString *)text labels: (NSArray *)labels values: (NSArray *)values
      either: (NSArray *)either go: (NSString *)go then: (void (^)(NSArray<NSString *> *, NSInteger))then
{
  NSAlert *a = [NSAlert new];
  NSStackView *s = [NSStackView new];
  NSMutableArray *fields = [NSMutableArray array];
  NSPopUpButton *choice = [[NSPopUpButton alloc] initWithFrame: NSZeroRect pullsDown: NO];

  if (![_vault isUnlocked])
    return;
  [s setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [s setAlignment: NSLayoutAttributeLeading];
  [s setSpacing: 4];
  for (NSUInteger i = 0; i < [labels count]; i++)
    {
      NSTextField *f = [NSTextField new];

      [f setAccessibilityLabel: labels[i]];
      [f setStringValue: i < [values count] ? values[i] : @""];
      [f setAutomaticTextCompletionEnabled: NO];
      [[[f widthAnchor] constraintEqualToConstant: 280] setActive: YES];
      [s addArrangedSubview: VMLabel(labels[i], [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor])];
      [s addArrangedSubview: f];
      [s setCustomSpacing: 10 afterView: f];
      [fields addObject: f];
    }
  for (NSString *e in either)
    [[choice menu] addItemWithTitle: e action: NULL keyEquivalent: @""];
  [choice setAccessibilityLabel: @"Which"];
  if ([either count] > 0)
    [s addArrangedSubview: choice];
  [s setFrameSize: [s fittingSize]];
  [a setMessageText: title];
  [a setInformativeText: text];
  [a setAccessoryView: s];
  [a addButtonWithTitle: go];
  [a addButtonWithTitle: @"Cancel"];
  [a layout];
  [[a window] setInitialFirstResponder: [fields firstObject]];
  [a beginSheetModalForWindow: [[self view] window] completionHandler: ^(NSModalResponse r) {
    NSMutableArray *texts = [NSMutableArray array];
    BOOL whole = YES;

    for (NSTextField *f in fields)
      {
        NSString *t = [[f stringValue] stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];

        whole = whole && [t length] > 0;
        [texts addObject: t];
        [f setStringValue: @""];
      }
    if (r != NSAlertFirstButtonReturn || ![self->_vault isUnlocked])
      return;
    if (whole)
      then(texts, MAX(0, [choice indexOfSelectedItem]));
    else   /* What was typed stays. */
      [self ask: title text: text labels: labels values: texts either: either go: go then: then];
  }];
}

- (void) meet: (NSString *)address words: (NSString *)words then: (void (^)(NSString *))then
{
  [_vault meetServer: address done: ^(NSString *print, NSError *error) {
    NSMutableString *apart = [NSMutableString string];

    if (print == nil)
      {
        [self told: error else: @""];
        return;
      }
    if ([print length] == 0)
      {
        then(print);
        return;
      }
    for (NSUInteger i = 0; i < [print length]; i++)
      [apart appendFormat: i > 0 && i % 4 == 0 ? @" %C" : @"%C", [print characterAtIndex: i]];
    [self ask: @"Is this your server?" text: [NSString stringWithFormat: @"Its certificate is its own, so"
      @" compare it. %@:\n\n%@", words, apart] go: @"They match" destroys: NO then: ^{ then(print); }];
  }];
}

- (void) inBrowser: (void (^)(void (^)(NSString *), VKDone))act done: (VKDone)done
{
  NSWindow *w = [[self view] window];
  __block NSAlert *shown = nil;
  __block BOOL stopped = NO, opened = YES;

  act(^(NSString *url) {
    NSURL *page = [NSURL URLWithString: url];
    __weak __block void (^again)(void);
    void (^wait)(void) = ^{
      NSAlert *a = [NSAlert new];
      void (^more)(void) = again;

      [a setMessageText: @"Sign in, in your browser"];
      [a setInformativeText: @"Your company’s own page is open there. Vault goes on by itself when you’re done."];
      [a addButtonWithTitle: @"Stop"];
      [a addButtonWithTitle: @"Open the page again"];
      shown = a;
      [a beginSheetModalForWindow: w completionHandler: ^(NSModalResponse r) {
        shown = nil;
        if (r == NSAlertFirstButtonReturn)
          {
            stopped = YES;
            [self->_vault stopSignIn];
          }
        else if (r == NSAlertSecondButtonReturn)
          {
            (void)VMOpenPage(page);
            more();
          }
      }];
    };
    again = wait;
    if (page != nil && VMOpenPage(page))
      wait();
    else
      {
        opened = NO;
        [self->_vault stopSignIn];
      }
  }, ^(NSError *error) {
    if (shown != nil)
      [w endSheet: [shown window] returnCode: NSModalResponseCancel];
    if (![self->_vault isUnlocked])
      return;
    if (error == nil || (opened && !stopped))
      done(error);
    else
      [self->_vault say: stopped ? @"The sign-in was stopped. Nothing was changed."
        : @"No browser could be opened to sign in with."];
  });
}

@end
