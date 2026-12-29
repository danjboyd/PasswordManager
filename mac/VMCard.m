#import "VMCard.h"
#import "VMLook.h"

NSString *const VMDraftKey = @"draft";

/* So that the card starts at the top. */
@interface VMFlipped : NSView
@end
@implementation VMFlipped
- (BOOL) isFlipped { return YES; }
@end

/* A value that a click turns into a field. */
@interface VMValue : NSTextField
@property (copy, nullable) void (^clicked)(void);
@end
@implementation VMValue
- (void) mouseDown: (NSEvent *)e
{
  if (_clicked != nil)
    _clicked();
  else
    [super mouseDown: e];
}
- (BOOL) accessibilityPerformPress
{
  if (_clicked == nil)
    return NO;
  _clicked();
  return YES;
}
- (void) resetCursorRects
{
  if (_clicked != nil)
    [self addCursorRect: [self bounds] cursor: [NSCursor IBeamCursor]];
}
@end

@implementation VMCard
{
  VKVault *_vault;
  NSScrollView *_scroll;
  NSStackView *_lines;
  NSView *_plane;
  VKField _editing;              /* 0 when nothing is */
  NSString *_refused;            /* what couldn't be kept in that field */
  NSControl *_field;             /* what's being typed in */
  NSTextView *_area;             /* or this, for notes */
  NSString *_generated;          /* the new password offered for an old one */
  NSTextField *_advice, *_code;
  NSMutableSet *_shown;          /* hidden fields that were asked for */
  NSMutableSet *_asked;          /* optional fields opened while adding */
  BOOL _showsEarlier;
}

- (instancetype) initWithVault: (VKVault *)vault
{
  if ((self = [super initWithNibName: nil bundle: nil]) != nil)
    {
      _vault = vault;
      _shown = [NSMutableSet set];
      _asked = [NSMutableSet set];
    }
  return self;
}

- (void) loadView
{
  VMFlipped *page = [VMFlipped new];

  _scroll = [[NSScrollView alloc] initWithFrame: NSMakeRect(0, 0, 560, 480)];
  [_scroll setHasVerticalScroller: YES];
  [_scroll setDrawsBackground: NO];
  _lines = [NSStackView new];
  [_lines setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [_lines setAlignment: NSLayoutAttributeLeading];
  [_lines setSpacing: 0];
  [_lines setEdgeInsets: NSEdgeInsetsMake(20, 24, 24, 24)];
  [page setTranslatesAutoresizingMaskIntoConstraints: NO];
  [_lines setTranslatesAutoresizingMaskIntoConstraints: NO];
  [page addSubview: _lines];
  [_scroll setDocumentView: page];
  [NSLayoutConstraint activateConstraints: @[
    [[page widthAnchor] constraintEqualToAnchor: [[_scroll contentView] widthAnchor]],
    [[page topAnchor] constraintEqualToAnchor: [[_scroll contentView] topAnchor]],
    [[page leadingAnchor] constraintEqualToAnchor: [[_scroll contentView] leadingAnchor]],
    [[_lines topAnchor] constraintEqualToAnchor: [page topAnchor]],
    [[_lines leadingAnchor] constraintEqualToAnchor: [page leadingAnchor]],
    [[_lines trailingAnchor] constraintEqualToAnchor: [page trailingAnchor]],
    [[_lines bottomAnchor] constraintEqualToAnchor: [page bottomAnchor]],
  ]];
  [self setView: _scroll];
}

- (void) setKey: (NSString *)key
{
  if (_key == key || [_key isEqual: key])
    {
      [self refresh];
      return;
    }
  /* Leaving a new password that was typed or copied doesn't lose it. */
  if (_generated != nil && [_vault waitingPasswordForKey: _key] != nil && [_vault rowForKey: _key] != nil)
    [_vault say: [NSString stringWithFormat: @"The new password for %@ is kept, but not in use yet.",
                           [_vault rowForKey: _key].title]];
  [self commit];
  _refused = nil;
  _key = [key copy];
  [_shown removeAllObjects];
  [_asked removeAllObjects];
  _generated = key == nil || [_vault showsDeleted] ? nil : [_vault waitingPasswordForKey: key];
  _showsEarlier = NO;
  [self build];
}

- (void) refresh
{
  if (_editing != 0 || _generated != nil || [_key isEqual: VMDraftKey])
    return;
  _generated = _key == nil || [_vault showsDeleted] ? nil : [_vault waitingPasswordForKey: _key];
  [self build];
}

- (BOOL) check: (BOOL)ok error: (NSError *)error
{
  if (!ok)
    [_vault say: [error localizedDescription] ?: @"That didn’t work."];
  return ok;
}

/* ---- Building ---- */

- (void) add: (NSView *)v
{
  [_lines addArrangedSubview: v];
  [[[v widthAnchor] constraintEqualToAnchor: [_lines widthAnchor] constant: -48] setActive: YES];
}

- (void) build
{
  _field = nil;
  _area = nil;
  _advice = _code = nil;
  (void)[self view];
  for (NSView *v in [[_lines arrangedSubviews] copy])
    [v removeFromSuperview];
  if (![_vault isUnlocked] || _key == nil)
    {
      if ([_vault isUnlocked])
        [self add: VMWords([_vault count] == 0 ? @"Nothing here yet. Press Add for your first password."
          : @"Choose a password from the list.")];
    }
  else if ([_key isEqual: VMDraftKey])
    [self buildDraft: [_vault startDraft]];
  else
    {
      VKEntry *e = [_vault entryForKey: _key];

      if (e != nil)
        [self buildEntry: e];
    }
}

- (void) head: (NSString *)title kind: (VKKind)kind click: (void (^)(void))click where: (NSString *)where
{
  VMPlane *p = [[VMPlane alloc] initWithFrame: NSZeroRect];
  NSTextField *w = VMLabel(where, [NSFont systemFontOfSize: 13], [NSColor secondaryLabelColor]);
  NSStackView *row;
  NSView *gap = [NSView new];

  [p setKind: kind];
  [p setTitle: title];
  [p setClicked: click];
  [p setContentHuggingPriority: 750 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  row = [NSStackView stackViewWithViews: @[p, gap, w]];
  [self add: row];
  [_lines setCustomSpacing: 10 afterView: row];
  _plane = p;
}

- (void) rule
{
  NSBox *b = [NSBox new];

  [b setBoxType: NSBoxSeparator];
  [self add: b];
}

/* A line: its word, its value, and its buttons at the end. */
- (void) line: (NSString *)word value: (NSView *)value buttons: (NSArray<NSView *> *)buttons
{
  NSTextField *k = VMLabel(word, [NSFont systemFontOfSize: 13], [NSColor secondaryLabelColor]);
  NSStackView *row = [NSStackView stackViewWithViews: @[k, value]];

  [row setSpacing: 8];
  [row setAlignment: NSLayoutAttributeCenterY];
  [[[k widthAnchor] constraintEqualToConstant: 112] setActive: YES];
  [value setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [value setContentCompressionResistancePriority: 200
                                  forOrientation: NSLayoutConstraintOrientationHorizontal];
  for (NSView *b in buttons)
    [row addArrangedSubview: b];
  [[[row heightAnchor] constraintGreaterThanOrEqualToConstant: 44] setActive: YES];
  [self add: row];
  [self rule];
}

- (VMValue *) value: (NSString *)text field: (VKField)field
{
  VMValue *v = [VMValue labelWithString: text];
  __weak VMCard *me = self;

  [v setFont: VMFont(17, NSFontWeightRegular)];
  [v setLineBreakMode: NSLineBreakByTruncatingTail];
  if (field == VKFieldNotes || field == VKFieldText)
    {
      [v setLineBreakMode: NSLineBreakByWordWrapping];
      [v setMaximumNumberOfLines: 0];
    }
  if (![_vault showsDeleted])
    {
      [v setClicked: ^{ [me editField: field]; }];
      [v setAccessibilityLabel: VKFieldLabel(field)];
      [v setAccessibilityHelp: @"Click to change it"];
    }
  return v;
}

- (void) buildEntry: (VKEntry *)e
{
  NSArray *main = VKMainFieldsOfKind(e.kind);
  NSMutableArray *missing = [NSMutableArray array];
  VKVaultInfo *in = [_vault vaultForKey: [_vault rowForKey: e.key].vaultKey ?: @""];
  BOOL deleted = [_vault showsDeleted];
  __weak VMCard *me = self;
  NSString *where = [e hasField: VKFieldCategory] ? [e textForField: VKFieldCategory] : @"";

  if (in != nil && [[_vault rowForKey: e.key].vaultName length] > 0)
    where = in.name;
  [self head: e.title kind: e.kind
       click: deleted ? nil : ^{ [me editField: VKFieldTitle]; } where: where];
  if (_editing == VKFieldTitle)
    [self input: VKFieldTitle text: _refused ?: e.title];
  for (NSNumber *n in VKFieldsOfKind(e.kind))
    {
      VKField f = [n integerValue];
      NSArray *choices = [e choicesForField: f];

      if (f == _editing)
        [self input: f text: _refused ?: [e textForField: f]];
      else if ([choices count] > 1 && !deleted)
        [self choices: choices of: f];
      else if (![e hasField: f] && ![main containsObject: n])
        [missing addObject: n];
      else
        [self entryLine: f of: e];
      if (f == VKFieldPassword && _generated != nil)
        [self replacement];
    }
  if (_showsEarlier)
    for (VKEarlier *old in e.earlier)
      [self earlier: old of: e];
  if ([missing count] > 0 && !deleted && _editing == 0 && _generated == nil)
    [self offer: missing];
  if (_generated == nil)
    [self footOf: e];
}

- (void) entryLine: (VKField)f of: (VKEntry *)e
{
  BOOL has = [e hasField: f], hidden = VKFieldIsHidden(f), shown = [_shown containsObject: @(f)];
  BOOL replacing = f == VKFieldPassword && _generated != nil;
  NSMutableArray *b = [NSMutableArray array];
  NSString *text = !has ? @"" : hidden && !shown ? @"••••••••••" : [e textForField: f];
  VMValue *v = [self value: text field: f];

  if (f == VKFieldOneTimeCode && has)
    {
      _code = v;
      [v setStringValue: @""];
      [v setFont: [NSFont monospacedDigitSystemFontOfSize: 17 weight: NSFontWeightRegular]];
    }
  else if (hidden && has)
    [b addObject: VMSymbolButton(shown ? @"eye.slash" : @"eye", shown ? @"Hide" : @"Show", self,
                                 @selector(toggleShown:), f)];
  if (has && f != VKFieldCategory && (!hidden || replacing || f == VKFieldOneTimeCode || f == VKFieldCardCode))
    [b addObject: VMSymbolButton(@"doc.on.doc", [@"Copy " stringByAppendingString:
      [VKFieldLabel(f) lowercaseString]], self, @selector(copyOne:), f)];
  if (has && f == VKFieldSite && [self siteOf: e] != nil)
    [b addObject: VMSymbolButton(@"arrow.up.right.square", @"Open in your browser", self,
                                 @selector(openSite:), f)];
  if (replacing)
    [v setClicked: nil];
  [self line: replacing ? @"Old password" : VKFieldLabel(f) value: v buttons: b];
  if (f == VKFieldOneTimeCode)
    [self refreshCode];
}

- (void) refreshCode
{
  NSInteger left = 0;
  NSString *c;

  if (_code == nil || _key == nil)
    return;
  c = [_vault codeForKey: _key left: &left lasts: NULL];
  [_code setStringValue: c == nil ? @"Vault doesn’t know this kind of code"
    : left == 0 ? ([c length] > 0 ? c : @"Copy gives a new code each time")
    : [NSString stringWithFormat: @"%@ %@   %ld s", [c substringToIndex: [c length] / 2],
        [c substringFromIndex: [c length] / 2], (long)left]];
}

- (void) choices: (NSArray *)choices of: (VKField)f
{
  NSInteger i = 0;

  [self add: VMWords([NSString stringWithFormat: @"%@ was changed in two places. Try both, then keep"
    @" the one that works.", VKFieldLabel(f)])];
  for (NSString *c in choices)
    {
      VMValue *v = [self value: c field: f];
      NSButton *keep = VMButton(@"Keep", self, @selector(keepChoice:));

      [v setClicked: nil];
      [keep setTag: f * 100 + i];
      [self line: i == 0 ? VKFieldLabel(f) : @"" value: v buttons: @[
        VMSymbolButton(@"doc.on.doc", @"Copy", self, @selector(copyChoice:), f * 100 + i), keep]];
      i++;
    }
}

- (void) earlier: (VKEarlier *)old of: (VKEntry *)e
{
  NSNumber *id = @(-1 - old.index);
  BOOL shown = [_shown containsObject: id];
  VMValue *v = [self value: shown ? [e earlierPassword: old.index] : @"••••••••••" field: VKFieldPassword];
  NSButton *restore = VMButton(@"Restore", self, @selector(restoreEarlier:));

  [v setClicked: nil];
  [restore setTag: old.index];
  [self line: [old.when capitalizedString] value: v buttons: @[
    VMSymbolButton(shown ? @"eye.slash" : @"eye", shown ? @"Hide" : @"Show", self,
                   @selector(toggleShown:), [id integerValue]),
    VMSymbolButton(@"doc.on.doc", @"Copy", self, @selector(copyEarlier:), old.index), restore]];
}

/* What isn't filled in, as one joined button. */
- (void) offer: (NSArray *)fields
{
  NSSegmentedControl *s = [[NSSegmentedControl alloc] initWithFrame: NSZeroRect];

  [s setSegmentCount: (NSInteger)[fields count]];
  [s setTrackingMode: NSSegmentSwitchTrackingMomentary];
  for (NSUInteger i = 0; i < [fields count]; i++)
    {
      [s setLabel: [@"+ " stringByAppendingString: VKFieldLabel([fields[i] integerValue])]
       forSegment: (NSInteger)i];
      [s setTag: [fields[i] integerValue] forSegment: (NSInteger)i];
    }
  [s setTarget: self];
  [s setAction: @selector(addField:)];
  [_lines addArrangedSubview: s];
  [_lines setCustomSpacing: 14 afterView: [_lines arrangedSubviews][[[_lines arrangedSubviews] count] - 2]];
}

- (void) footOf: (VKEntry *)e
{
  NSView *gap = [NSView new];
  NSStackView *foot;
  NSButton *first;
  NSView *changed;

  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  if ([_vault showsDeleted])
    {
      first = VMButton(@"Delete forever…", self, @selector(purge:));
      [first setHasDestructiveAction: YES];
      foot = [NSStackView stackViewWithViews: @[first, gap, VMButton(@"Put back", self, @selector(putBack:))]];
    }
  else
    {
      VKField f = VKMainSecretOfKind(e.kind);

      first = VMButton(@"Delete", self, @selector(deleteEntry));
      VMFill(first, VMSaffron(), [NSColor blackColor]);
      /* A button only if there's something earlier to show. */
      if ([e.earlier count] > 0)
        {
          NSButton *b = VMButton(e.changedText, self, @selector(toggleEarlier:));

          [b setBezelStyle: NSBezelStyleAccessoryBarAction];
          changed = b;
        }
      else
        changed = VMLabel(e.changedText, [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor]);
      foot = [NSStackView stackViewWithViews: @[first, changed, gap]];
      /* A click on the password does the same, but nobody has to guess that. */
      if ([e hasField: VKFieldPassword])
        {
          NSButton *b = VMButton(@"Change…", self, @selector(changePassword:));

          [b setAccessibilityLabel: @"Change the password"];
          [foot insertArrangedSubview: b atIndex: 2];
        }
      if ([[[_vault vaults] filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"hasLeft == NO"]] count] > 1)
        [foot insertArrangedSubview: VMButton(@"Move…", nil, @selector(moveEntry:)) atIndex: 1];
      if ([e hasField: f] && [[e choicesForField: f] count] < 2)
        {
          NSButton *copy = VMButton(e.kind == VKKindCard ? @"Copy number" : e.kind == VKKindNote
            ? @"Copy note" : @"Copy password", self, @selector(copyMain));

          VMFill(copy, VMPetrol(), [NSColor whiteColor]);
          [copy setControlSize: NSControlSizeLarge];
          [foot addArrangedSubview: copy];
        }
    }
  [first setControlSize: NSControlSizeLarge];
  [_lines setCustomSpacing: 18 afterView: [[_lines arrangedSubviews] lastObject]];
  [self add: foot];
}

/* ---- Typing in place ---- */

- (void) input: (VKField)f text: (NSString *)text
{
  if (f == VKFieldNotes || f == VKFieldText)
    {
      NSScrollView *s = [NSTextView scrollableTextView];
      NSButton *keep = VMButton(@"Keep", self, @selector(commit));

      _area = [s documentView];
      VMOlderText(_area);
      [_area setString: text];
      [_area setRichText: NO];
      [_area setFont: VMFont(16, NSFontWeightRegular)];
      [_area setAutomaticQuoteSubstitutionEnabled: NO];
      [_area setAutomaticDashSubstitutionEnabled: NO];
      [_area setAutomaticSpellingCorrectionEnabled: NO];
      [_area setContinuousSpellCheckingEnabled: NO];
      [_area setDelegate: self];
      [_area setAccessibilityLabel: VKFieldLabel(f)];
      [s setBorderType: NSBezelBorder];
      [[[s heightAnchor] constraintEqualToConstant: 130] setActive: YES];
      [self line: VKFieldLabel(f) value: s buttons: [_key isEqual: VMDraftKey] ? @[] : @[keep]];
      return;
    }
  NSTextField *t = [self typing: text label: VKFieldLabel(f) tag: f];

  _field = t;
  [self line: VKFieldLabel(f) value: t buttons: @[]];
}

- (NSTextField *) typing: (NSString *)text label: (NSString *)label tag: (NSInteger)tag
{
  NSTextField *t = [NSTextField textFieldWithString: text];

  [t setFont: VMFont(16, NSFontWeightRegular)];
  [t setTag: tag];
  [t setDelegate: self];
  [t setAccessibilityLabel: label];
  /* The system would keep what's typed here to complete it elsewhere. */
  [t setAutomaticTextCompletionEnabled: NO];
  [t setContentType: nil];
  return t;
}

- (void) changePassword: (id)sender { (void)sender; [self editField: VKFieldPassword]; }

- (void) editField: (VKField)f
{
  if (_key == nil || [_vault showsDeleted] || [_key isEqual: VMDraftKey])
    return;
  [self commit];
  if (f == VKFieldPassword && [[_vault entryForKey: _key] hasField: f])
    _generated = [_vault generatePassword];
  else
    _editing = f;
  _refused = nil;
  [self build];
  if (_area != nil)
    [[_area window] makeFirstResponder: _area];
  else
    [[_field window] makeFirstResponder: _field];
}

/* The new password under the old one, because sites ask for both. */
- (void) replacement
{
  NSTextField *t = [self typing: _generated label: @"New password" tag: VKFieldPassword];
  NSButton *keep = VMButton(@"Replace password", self, @selector(replace:));

  _field = t;
  [self line: @"New password" value: t buttons: @[
    VMSymbolButton(@"doc.on.doc", @"Copy new password", self, @selector(copyNew:), 0)]];
  _advice = VMWords(@"");
  [self add: _advice];
  [self adviseOn: _generated typed: NO except: _key fallback: @"Change it on the site first."];
  [keep setKeyEquivalent: @"\r"];
  NSStackView *foot = [NSStackView stackViewWithViews: @[VMButton(@"Cancel", self, @selector(cancelOperation:)), keep]];

  [_lines setCustomSpacing: 14 afterView: _advice];
  [self add: foot];
}

- (void) adviseOn: (NSString *)p typed: (BOOL)typed except: (NSString *)key fallback: (NSString *)other
{
  NSArray *also = [p length] > 0 ? [_vault titlesUsingPassword: p except: key] : @[];
  NSMutableArray *a = [NSMutableArray array];

  if (typed && [p length] > 0)
    [a addObject: [[VKVault strengthText: p] stringByAppendingString: @"."]];
  if ([also count] > 0)
    [a addObject: [NSString stringWithFormat: @"Also used for %@.", [also componentsJoinedByString: @", "]]];
  [_advice setStringValue: [a count] > 0 ? [a componentsJoinedByString: @" "] : other];
}

- (void) replace: (id)sender
{
  NSString *new = [_field stringValue];
  NSError *error = nil;

  (void)sender;
  if (_generated == nil)
    return;
  if (![self check: [_vault setText: new forField: VKFieldPassword ofKey: _key error: &error] error: error])
    return;
  _generated = nil;
  [self build];
}

- (void) commit
{
  VKField f = _editing;
  NSString *text = _area != nil ? [[_area string] copy] : [_field stringValue];
  NSError *error = nil;

  _generated = nil;
  _refused = nil;
  if (f == 0)
    return;
  /* First: taking the field away calls back here. */
  _editing = 0;
  if (text != nil && ![text isEqual: [[_vault entryForKey: _key] textForField: f]]
      && ![self check: [_vault setText: text forField: f ofKey: _key error: &error] error: error])
    _refused = text;
  [self performSelector: @selector(build) withObject: nil afterDelay: 0];
}

/* What's refused stays there to be put right. The reason is said below. */
- (void) commitHere
{
  VKField f = _editing;

  [self commit];
  if (_refused != nil)
    _editing = f;
}

- (void) cancelOperation: (id)sender
{
  (void)sender;
  if (_editing == 0 && _generated == nil)
    return;
  if (_generated != nil)
    [_vault keepWaitingPassword: nil forKey: _key];
  _editing = 0;
  _refused = nil;
  _generated = nil;
  [self performSelector: @selector(build) withObject: nil afterDelay: 0];
}

- (BOOL) control: (NSControl *)c textView: (NSTextView *)t doCommandBySelector: (SEL)a
{
  (void)c; (void)t;
  if (a == @selector(cancelOperation:) && ![_key isEqual: VMDraftKey])
    {
      [self cancelOperation: nil];
      return YES;
    }
  return NO;
}

- (BOOL) textView: (NSTextView *)t doCommandBySelector: (SEL)a
{
  (void)t;
  if (a != @selector(cancelOperation:) || [_key isEqual: VMDraftKey])
    return NO;
  [self cancelOperation: nil];
  return YES;
}

- (void) controlTextDidChange: (NSNotification *)n
{
  NSTextField *f = [n object];

  if ([_key isEqual: VMDraftKey])
    {
      [[_vault draft] setText: [f stringValue] forField: [f tag]];
      if ([f tag] == VKFieldPassword)
        [self adviseOn: [f stringValue] typed: ![_vault draft].hasMadePassword except: nil fallback: @""];
      if ([f tag] == VKFieldTitle && [_plane isKindOfClass: [VMPlane class]])
        [(VMPlane *)_plane setTitle: [[f stringValue] length] > 0 ? [f stringValue] : @"New password"];
    }
  else if (_generated != nil)
    {
      [_vault keepWaitingPassword: [f stringValue] forKey: _key];
      [self adviseOn: [f stringValue] typed: ![[f stringValue] isEqual: _generated] except: _key
            fallback: @"Change it on the site first."];
    }
}

- (void) textDidChange: (NSNotification *)n
{
  if ([_key isEqual: VMDraftKey] && [n object] == _area)
    [[_vault draft] setText: [_area string]
                   forField: [_vault draft].kind == VKKindNote ? VKFieldText : VKFieldNotes];
}

/* Return and clicking away both keep it. */
- (void) controlTextDidEndEditing: (NSNotification *)n
{
  if ([n object] == _field && _editing != 0)
    [self commitHere];
}

- (void) textDidEndEditing: (NSNotification *)n
{
  if ([n object] == _area && _editing != 0)
    [self commitHere];
}

/* ---- Adding ---- */

- (void) buildDraft: (VKDraft *)d
{
  NSSegmentedControl *kinds = [NSSegmentedControl segmentedControlWithLabels:
    @[VKKindName(VKKindLogin), VKKindName(VKKindWiFi), VKKindName(VKKindCard), VKKindName(VKKindNote)]
    trackingMode: NSSegmentSwitchTrackingSelectOne target: self action: @selector(pickKind:)];
  NSMutableArray *fields = [NSMutableArray arrayWithObject: @(VKFieldTitle)], *missing = [NSMutableArray array];
  NSArray *main = VKMainFieldsOfKind(d.kind);
  NSString *title = [d textForField: VKFieldTitle];
  NSTextField *first = nil;

  [self head: [title length] > 0 ? title : @"New password" kind: d.kind click: nil where: @""];
  [kinds setSelectedSegment: d.kind - 1];
  [kinds setAccessibilityLabel: @"Kind"];
  [_lines addArrangedSubview: kinds];
  for (NSNumber *n in VKFieldsOfKind(d.kind))
    [[main containsObject: n] || [_asked containsObject: n] || [[d textForField: [n integerValue]] length] > 0
      ? fields : missing addObject: n];
  for (NSNumber *n in fields)
    {
      VKField f = [n integerValue];
      NSString *text = [d textForField: f];

      if (f == VKFieldNotes || f == VKFieldText)
        {
          [self input: f text: text];
          continue;
        }
      NSTextField *t = [self typing: text label: f == VKFieldTitle ? @"Name" : VKFieldLabel(f) tag: f];

      [self line: f == VKFieldTitle ? @"Name" : VKFieldLabel(f) value: t buttons: @[]];
      if (first == nil)
        first = t;
      if (f == VKFieldPassword)
        {
          _advice = VMWords(@"");
          [self add: _advice];
          [self adviseOn: text typed: !d.hasMadePassword except: nil fallback: @""];
        }
    }
  if ([[_vault vaults] count] > 1)
    [self line: @"Vault" value: [self vaultPicker: d.vaultKey] buttons: @[]];
  if ([missing count] > 0)
    [self offer: missing];
  NSView *gap = [NSView new];
  NSButton *save = VMButton(@"Save", self, @selector(saveDraft:));

  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [save setKeyEquivalent: @"\r"];
  [save setControlSize: NSControlSizeLarge];
  [_lines setCustomSpacing: 18 afterView: [[_lines arrangedSubviews] lastObject]];
  [self add: [NSStackView stackViewWithViews: @[VMButton(@"Discard", self, @selector(discardDraft:)), gap, save]]];
  if ([title length] == 0)
    [[_scroll window] makeFirstResponder: first];
}

- (NSPopUpButton *) vaultPicker: (NSString *)key
{
  NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame: NSZeroRect pullsDown: NO];

  for (VKVaultInfo *v in [_vault vaults])
    {
      NSMenuItem *i = [[NSMenuItem alloc] initWithTitle: v.name action: NULL keyEquivalent: @""];

      if (v.hasLeft)
        continue;
      [i setRepresentedObject: v.key];
      [[p menu] addItem: i];
      if ([v.key isEqual: key])
        [p selectItem: i];
    }
  [p setTarget: self];
  [p setAction: @selector(pickVault:)];
  return p;
}

- (void) pickVault: (NSPopUpButton *)p
{
  [_vault draft].vaultKey = [p indexOfSelectedItem] == 0 ? nil : [[p selectedItem] representedObject];
}

- (void) pickKind: (NSSegmentedControl *)s
{
  [_vault setDraftKind: [s selectedSegment] + 1];
  [_asked removeAllObjects];
  [self build];
}

- (void) saveDraft: (id)sender
{
  NSError *error = nil;
  NSString *key;

  (void)sender;
  [[_scroll window] makeFirstResponder: nil];
  key = [_vault saveDraft: &error];
  if ([self check: key != nil error: error] && _moved != nil)
    _moved(key);
}

- (void) discardDraft: (id)sender
{
  (void)sender;
  [_vault discardDraft];
  if (_moved != nil)
    _moved(nil);
}

/* ---- Buttons ---- */

- (void) addField: (NSSegmentedControl *)s
{
  VKField f = [s tagForSegment: [s selectedSegment]];

  if (![_key isEqual: VMDraftKey])
    {
      [self editField: f];
      return;
    }
  [_asked addObject: @(f)];
  [self build];
}

- (void) toggleShown: (NSButton *)b
{
  NSNumber *f = @([b tag]);

  if ([_shown containsObject: f])
    [_shown removeObject: f];
  else
    [_shown addObject: f];
  [self build];
}

- (void) toggleEarlier: (id)sender
{
  (void)sender;
  _showsEarlier = !_showsEarlier;
  [self build];
}

- (void) copyOne: (NSButton *)b
{
  NSError *error = nil;

  (void)[self check: [_vault copyField: [b tag] ofKey: _key error: &error] error: error];
}

- (void) copyMain
{
  VKRow *r = _key != nil ? [_vault rowForKey: _key] : nil;
  NSError *error = nil;

  if (r != nil && !r.isDraft)
    (void)[self check: [_vault copyField: VKMainSecretOfKind(r.kind) ofKey: _key error: &error] error: error];
}

- (void) copyNew: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if (![self check: [_vault copyText: [_field stringValue] named: @"New password" error: &error] error: error])
    return;
  /* The site may have it from now on. */
  [_vault keepWaitingPassword: [_field stringValue] forKey: _key];
  [_vault keepUnfinished];
}

- (void) copyChoice: (NSButton *)b
{
  NSError *error = nil;

  (void)[self check: [_vault copyChoice: (NSUInteger)([b tag] % 100) field: [b tag] / 100 ofKey: _key
                                  error: &error] error: error];
}

- (void) keepChoice: (NSButton *)b
{
  VKField f = [b tag] / 100;
  NSArray *c = [[_vault entryForKey: _key] choicesForField: f];
  NSError *error = nil;

  if ((NSUInteger)([b tag] % 100) < [c count])
    (void)[self check: [_vault setText: c[(NSUInteger)([b tag] % 100)] forField: f ofKey: _key error: &error]
                error: error];
  [self build];
}

- (void) copyEarlier: (NSButton *)b
{
  NSError *error = nil;

  (void)[self check: [_vault copyEarlier: [b tag] ofKey: _key error: &error] error: error];
}

- (void) restoreEarlier: (NSButton *)b
{
  NSString *old = [[_vault entryForKey: _key] earlierPassword: [b tag]];
  NSError *error = nil;

  _showsEarlier = NO;
  (void)[self check: [_vault setText: old forField: VKFieldPassword ofKey: _key error: &error] error: error];
  [self build];
}

/* Only an address that a browser opens. */
- (NSURL *) siteOf: (VKEntry *)e
{
  NSString *s = [e textForField: VKFieldSite];
  NSURL *u;

  if ([s length] == 0)
    return nil;
  if ([s rangeOfString: @"://"].location == NSNotFound)
    s = [@"https://" stringByAppendingString: s];
  u = [NSURL URLWithString: s];
  return [@[@"http", @"https"] containsObject: [[u scheme] lowercaseString] ?: @""]
    && [[u host] length] > 0 ? u : nil;
}

- (void) openSite: (id)sender
{
  NSURL *u = [self siteOf: [_vault entryForKey: _key]];

  (void)sender;
  if (u != nil && ![[NSWorkspace sharedWorkspace] openURL: u])
    [_vault say: @"No browser could be opened."];
}

- (void) deleteEntry
{
  NSError *error = nil;

  if (_key == nil || [_key isEqual: VMDraftKey] || [_vault showsDeleted])
    return;
  _editing = 0;
  if ([self check: [_vault deleteKey: _key error: &error] error: error] && _moved != nil)
    _moved(nil);
}

- (void) putBack: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if ([self check: [_vault restoreKey: _key error: &error] error: error] && _moved != nil)
    _moved(nil);
}

- (void) purge: (id)sender
{
  NSAlert *a = [NSAlert new];
  NSString *key = _key;

  (void)sender;
  [a setMessageText: @"Delete it forever?"];
  [a setInformativeText: @"It can’t be brought back, except from a saved copy made before."];
  [[a addButtonWithTitle: @"Delete forever"] setHasDestructiveAction: YES];
  [a addButtonWithTitle: @"Cancel"];
  [a beginSheetModalForWindow: [[self view] window] completionHandler: ^(NSModalResponse r) {
    NSError *error = nil;

    if (r == NSAlertFirstButtonReturn && [self->_vault isUnlocked]
        && [self check: [self->_vault purgeKey: key error: &error] error: error] && self->_moved != nil)
      self->_moved(nil);
  }];
}

@end
