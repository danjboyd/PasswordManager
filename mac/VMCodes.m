/* The window with every one-time code. Letters search, Return and a click copy. */
#import "VMMain.h"
#import "VMLook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/* The QR codes in a picture, as text. */
static NSString *
textIn(NSImage *picture)
{
  CGImageRef i = [picture CGImageForProposedRect: NULL context: nil hints: nil];
  size_t wide = i == NULL ? 0 : CGImageGetWidth(i), high = i == NULL ? 0 : CGImageGetHeight(i);
  NSMutableData *grey;
  CGColorSpaceRef space;
  CGContextRef c;
  CGRect all = CGRectMake(0, 0, wide, high);

  if (wide == 0 || high == 0 || wide > 100000000 / high)
    return nil;
  grey = [NSMutableData dataWithLength: wide * high];
  space = CGColorSpaceCreateDeviceGray();
  c = CGBitmapContextCreate([grey mutableBytes], wide, high, 8, wide, space, (CGBitmapInfo)kCGImageAlphaNone);
  CGColorSpaceRelease(space);
  if (c == NULL)
    return nil;
  /* See-through points show the white behind them. */
  CGContextSetGrayFillColor(c, 1, 1);
  CGContextFillRect(c, all);
  CGContextDrawImage(c, all, i);
  CGContextRelease(c);
  return [VKVault textInPicture: grey width: (NSInteger)wide];
}

NSString *
VMCodesIn(NSURL *file)
{
  UTType *t = [UTType typeWithFilenameExtension: [file pathExtension]];
  NSImage *i = [t conformsToType: UTTypeImage] ? [[NSImage alloc] initWithContentsOfURL: file] : nil;

  return i == nil ? nil : textIn(i);
}

void
VMShowReport(NSWindow *w, VKReport *r, BOOL inFile)
{
  NSArray *more = r.isCodes && inFile ? @[@"Anyone with that file can make your codes. Delete it once you’ve checked them."] : @[];
  NSAlert *a = [NSAlert new];

  more = [[[r.summary subarrayWithRange: NSMakeRange(1, [r.summary count] - 1)]
    arrayByAddingObjectsFromArray: r.lines] arrayByAddingObjectsFromArray: more];
  if ([more count] == 0)
    return;
  [a setMessageText: r.summary[0]];
  [a setInformativeText: [more componentsJoinedByString: @"\n"]];
  [a beginSheetModalForWindow: w completionHandler: nil];
}

/* What's left of a code's time, as a piece of a circle. */
@interface VMClock : NSView
@property (nonatomic) double part;
@end

@implementation VMClock

- (void) setPart: (double)part
{
  _part = part;
  [self setNeedsDisplay: YES];
}

- (NSSize) intrinsicContentSize { return NSMakeSize(16, 16); }

- (void) drawRect: (NSRect)dirty
{
  NSRect r = NSInsetRect([self bounds], 1, 1);
  NSPoint mid = NSMakePoint(NSMidX(r), NSMidY(r));
  NSBezierPath *p = [NSBezierPath bezierPath];

  (void)dirty;
  if (_part <= 0)
    return;
  [_part > 0.2 ? VMPetrol() : [NSColor systemRedColor] set];
  [p moveToPoint: mid];
  [p appendBezierPathWithArcWithCenter: mid radius: NSWidth(r) / 2 startAngle: 90
    endAngle: 90 - 359.9 * MIN(1, _part) clockwise: YES];
  [p closePath];
  [p fill];
  [[NSBezierPath bezierPathWithOvalInRect: r] stroke];
}

@end

@interface VMCodeRow : NSTableCellView
@property (nonatomic) VKCode *code;
@property (weak) VMCodes *codes;
- (void) refresh;
@end

@implementation VMCodeRow
{
  NSTextField *_under, *_digits, *_seconds;
  VMClock *_clock;
}

- (instancetype) initWithFrame: (NSRect)frame
{
  NSStackView *words, *row;

  if ((self = [super initWithFrame: frame]) == nil)
    return nil;
  [self setTextField: VMLabel(@"", [NSFont systemFontOfSize: 13], [NSColor labelColor])];
  _under = VMLabel(@"", [NSFont systemFontOfSize: 11], [NSColor secondaryLabelColor]);
  _digits = VMLabel(@"", [NSFont monospacedDigitSystemFontOfSize: 20 weight: NSFontWeightMedium], [NSColor labelColor]);
  _seconds = VMLabel(@"", [NSFont monospacedDigitSystemFontOfSize: 11 weight: NSFontWeightRegular], [NSColor secondaryLabelColor]);
  [_seconds setAlignment: NSTextAlignmentRight];
  _clock = [VMClock new];
  words = [NSStackView stackViewWithViews: @[[self textField], _under]];
  [words setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [words setAlignment: NSLayoutAttributeLeading];
  [words setSpacing: 1];
  for (NSTextField *f in @[[self textField], _under])
    {
      [f setLineBreakMode: NSLineBreakByTruncatingTail];
      [f setContentCompressionResistancePriority: 200 forOrientation: NSLayoutConstraintOrientationHorizontal];
    }
  /* The names get all that the code leaves. */
  [words setHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  row = [NSStackView stackViewWithViews: @[words, _digits, _clock, _seconds]];
  [row setDistribution: NSStackViewDistributionFill];
  [row setTranslatesAutoresizingMaskIntoConstraints: NO];
  [self addSubview: row];
  [NSLayoutConstraint activateConstraints: @[
    [[row leadingAnchor] constraintEqualToAnchor: [self leadingAnchor] constant: 6],
    [[row trailingAnchor] constraintEqualToAnchor: [self trailingAnchor] constant: -6],
    [[row centerYAnchor] constraintEqualToAnchor: [self centerYAnchor]],
    [[_clock widthAnchor] constraintEqualToConstant: 16],
    [[_clock heightAnchor] constraintEqualToConstant: 16],
    [[_seconds widthAnchor] constraintEqualToConstant: 30],
  ]];
  return self;
}

- (void) show: (VKCode *)code under: (NSString *)under
{
  _code = code;
  [[self textField] setStringValue: code.row.title];
  [_under setStringValue: under];
  [_under setHidden: [under length] == 0];
  [self refresh];
}

- (void) refresh
{
  [_code refresh];
  if (![[_digits stringValue] isEqual: _code.text])
    [_digits setStringValue: _code.text ?: @""];
  [_seconds setStringValue: _code.left == 0 ? @"" : [NSString stringWithFormat: @"%ld s", (long)_code.left]];
  [_clock setPart: _code.part];
}

/* For VoiceOver a row is one button. The digits one by one, or it says "287
 * thousand", and not the seconds, which it would read again and again. */
- (BOOL) isAccessibilityElement { return YES; }
- (NSAccessibilityRole) accessibilityRole { return NSAccessibilityButtonRole; }
- (NSArray *) accessibilityChildren { return @[]; }
- (NSString *) accessibilityHelp { return @"Copies the code"; }

- (NSString *) accessibilityLabel
{
  return [_under isHidden] ? [[self textField] stringValue]
    : [NSString stringWithFormat: @"%@, %@", [[self textField] stringValue], [_under stringValue]];
}

- (id) accessibilityValue
{
  NSString *s = [_code.text stringByReplacingOccurrencesOfString: @" " withString: @""];
  NSMutableArray *a = [NSMutableArray array];

  if ([s length] == 0 || ![[NSCharacterSet decimalDigitCharacterSet] characterIsMember: [s characterAtIndex: 0]])
    return _code.text;
  for (NSUInteger i = 0; i < [s length]; i++)
    [a addObject: [s substringWithRange: NSMakeRange(i, 1)]];
  return [a componentsJoinedByString: @" "];
}

- (BOOL) accessibilityPerformPress
{
  NSInteger row = [_codes.list rowForView: self];

  if (row < 0)
    return NO;
  [_codes.list selectRowIndexes: [NSIndexSet indexSetWithIndex: (NSUInteger)row] byExtendingSelection: NO];
  [_codes copyChosen: self];
  return YES;
}

@end

/* Letters search, and Return copies. */
@interface VMCodeList : NSTableView
@property (weak) VMCodes *codes;
@end

@implementation VMCodeList

- (void) keyDown: (NSEvent *)e
{
  NSString *s = [e charactersIgnoringModifiers];
  unichar c = [s length] > 0 ? [s characterAtIndex: 0] : 0;

  if (c == '\r' || c == 3)
    [_codes copyChosen: nil];
  else if (([e modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) == 0
           && [[NSCharacterSet alphanumericCharacterSet] characterIsMember: c])
    {
      [[self window] makeFirstResponder: _codes.searchField];
      [[_codes.searchField currentEditor] insertText: s];
    }
  else
    [super keyDown: e];
}

@end

@implementation VMCodes
{
  VKVault *_vault;
  NSArray *_codes;            /* VKCode */
  NSTextField *_nothing, *_message;
  NSString *_state;
}

- (instancetype) initWithVault: (VKVault *)vault
{
  NSWindow *w = [[VMWindow alloc] initWithContentRect: NSMakeRect(0, 0, 440, 460)
    styleMask: NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
    backing: NSBackingStoreBuffered defer: YES];
  NSScrollView *scroll = [NSScrollView new];
  VMCodeList *list = [VMCodeList new];
  NSButton *add = VMButton(@"Bring In…", self, @selector(bringIn:)), *paste = VMButton(@"Paste QR Code", self, @selector(pasteCode:));
  NSStackView *foot;
  NSView *all = [w contentView], *gap = [NSView new];

  if ((self = [super initWithWindow: w]) == nil)
    return nil;
  [add setTarget: self];
  [paste setTarget: self];
  _vault = vault;
  [w setTitle: @"One-Time Codes"];
  [w setMinSize: NSMakeSize(360, 300)];
  [w setReleasedWhenClosed: NO];
#ifndef VAULT_TESTS
  [w setSharingType: NSWindowSharingNone];
#endif
  _searchField = [NSSearchField new];
  [_searchField setPlaceholderString: @"Search codes"];
  [_searchField setDelegate: self];
  [list addTableColumn: [[NSTableColumn alloc] initWithIdentifier: @"code"]];
  [list setHeaderView: nil];
  [list setStyle: NSTableViewStyleInset];
  [list setRowSizeStyle: NSTableViewRowSizeStyleCustom];
  [list setRowHeight: 48];
  [list setDataSource: self];
  [list setDelegate: self];
  [list setCodes: self];
  [list setTarget: self];
  [list setAction: @selector(copyClicked:)];
  [list setAccessibilityLabel: @"One-time codes"];
  _list = list;
  [scroll setDocumentView: list];
  [scroll setHasVerticalScroller: YES];
  _nothing = VMWords(@"");
  _message = VMLabel(@"", [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor]);
  [_message setContentCompressionResistancePriority: 200 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  [_message setLineBreakMode: NSLineBreakByWordWrapping];
  [_message setMaximumNumberOfLines: 2];
  [_message setPreferredMaxLayoutWidth: 185];
  foot = [NSStackView stackViewWithViews: @[_message, gap, add, paste]];
  for (NSView *v in @[_searchField, scroll, _nothing, foot])
    {
      [v setTranslatesAutoresizingMaskIntoConstraints: NO];
      [all addSubview: v];
      [[[v leadingAnchor] constraintEqualToAnchor: [all leadingAnchor] constant: v == scroll ? 0 : v == _nothing ? 24 : 14] setActive: YES];
      [[[v trailingAnchor] constraintEqualToAnchor: [all trailingAnchor] constant: v == scroll ? 0 : v == _nothing ? -24 : -14] setActive: YES];
    }
  [NSLayoutConstraint activateConstraints: @[
    [[_searchField topAnchor] constraintEqualToAnchor: [all topAnchor] constant: 12],
    [[scroll topAnchor] constraintEqualToAnchor: [_searchField bottomAnchor] constant: 10],
    [[scroll bottomAnchor] constraintEqualToAnchor: [foot topAnchor] constant: -10],
    [[_nothing topAnchor] constraintEqualToAnchor: [scroll topAnchor] constant: 20],
    [[foot bottomAnchor] constraintEqualToAnchor: [all bottomAnchor] constant: -12],
  ]];
  /* Tab goes through these, and round again. */
  [_searchField setNextKeyView: list];
  [list setNextKeyView: add];
  [add setNextKeyView: paste];
  [paste setNextKeyView: _searchField];
  [w setInitialFirstResponder: _searchField];
  [w center];
  [w setFrameAutosaveName: @"Codes"];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(refresh)
                                               name: VKVaultDidChangeNotification object: vault];
  [self refresh];
  return self;
}

- (void) refresh
{
  NSArray *codes = [_vault isUnlocked] ? [_vault codesMatching: [_searchField stringValue]] : @[];
  NSMutableArray *state = [NSMutableArray array];

  for (VKCode *c in codes)
    [state addObjectsFromArray: @[c.row.key, c.row.title, [_vault subtitleOf: c.row] ?: @""]];
  [_message setStringValue: [_vault isUnlocked] ? [_vault message] : @""];
  if ([_state isEqual: [state componentsJoinedByString: @"\n"]])
    {
      [self tick];
      return;
    }
  _state = [state componentsJoinedByString: @"\n"];
  _codes = codes;
  [_list reloadData];
  if ([codes count] > 0)
    [_list selectRowIndexes: [NSIndexSet indexSetWithIndex: 0] byExtendingSelection: NO];
  [_nothing setHidden: [codes count] > 0];
  [_nothing setStringValue: [[_searchField stringValue] length] > 0 ? @"No code matches."
    : [NSString stringWithFormat: @"Codes from your logins show up here. Vault makes them itself, like Google Authenticator.\n\n"
      @"Copy a picture of the QR code a site shows and paste it here. Or bring in your codes: in Google"
      @" Authenticator, choose Transfer accounts and photograph each QR code; in GNOME Authenticator, choose Backup.\n\n%@", VKCodeAdvice]];
}

/* Each second. */
- (void) tick
{
  if (![[self window] isVisible])
    return;
  [_list enumerateAvailableRowViewsUsingBlock: ^(NSTableRowView *v, NSInteger row) {
    (void)row;
    if ([v numberOfColumns] > 0)
      [(VMCodeRow *)[v viewAtColumn: 0] refresh];
  }];
}

- (void) clear
{
  NSWindow *w = [self window];

  if ([w attachedSheet] != nil)
    [w endSheet: [w attachedSheet] returnCode: NSModalResponseCancel];
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  [w orderOut: nil];
  _codes = @[];
  _state = nil;
  [_list reloadData];
  [_searchField setStringValue: @""];
  [_message setStringValue: @""];
}

- (NSInteger) numberOfRowsInTableView: (NSTableView *)t
{
  (void)t;
  return (NSInteger)[_codes count];
}

- (NSView *) tableView: (NSTableView *)t viewForTableColumn: (NSTableColumn *)c row: (NSInteger)row
{
  VMCodeRow *v = [t makeViewWithIdentifier: @"code" owner: self];
  VKCode *code = _codes[(NSUInteger)row];

  (void)c;
  if (v == nil)
    {
      v = [VMCodeRow new];
      [v setIdentifier: @"code"];
      [v setCodes: self];
    }
  [v show: code under: [_vault subtitleOf: code.row]];
  return v;
}

- (void) controlTextDidChange: (NSNotification *)n
{
  (void)n;
  [_vault userIsHere];
  [self refresh];
}

/* The arrows and Return work from the search field too. */
- (BOOL) control: (NSControl *)c textView: (NSTextView *)t doCommandBySelector: (SEL)a
{
  NSInteger to = [_list selectedRow] + (a == @selector(moveUp:) ? -1 : 1);

  (void)c; (void)t;
  if (a == @selector(insertNewline:))
    {
      [self copyChosen: nil];
      return YES;
    }
  if (a != @selector(moveUp:) && a != @selector(moveDown:))
    return NO;
  if (to >= 0 && to < (NSInteger)[_codes count])
    {
      [_list selectRowIndexes: [NSIndexSet indexSetWithIndex: (NSUInteger)to] byExtendingSelection: NO];
      [_list scrollRowToVisible: to];
    }
  return YES;
}

- (void) copyRow: (NSInteger)row
{
  NSError *error = nil;

  if (row < 0 || row >= (NSInteger)[_codes count])
    return;
  if (![_vault copyCode: _codes[(NSUInteger)row] error: &error])
    [_vault say: [error localizedDescription] ?: @"That didn’t work."];
  [self tick];
}

- (IBAction) copyChosen: (id)sender { (void)sender; [self copyRow: [_list selectedRow]]; }
- (IBAction) copyClicked: (id)sender { (void)sender; [self copyRow: [_list clickedRow]]; }

- (void) take: (NSString *)text fromFile: (BOOL)file
{
  if (text == nil)
    {
      [_vault say: file ? @"There’s no QR code for a one-time code in that picture."
        : @"Copy a picture of a QR code first."];
      return;
    }
  [_vault importCodes: text done: ^(VKReport *r, NSError *error) {
    if (r == nil)
      [self->_vault say: [error localizedDescription] ?: @"That didn’t work."];
    else
      VMShowReport([self window], r, file);
  }];
}

- (IBAction) pasteCode: (id)sender
{
  NSPasteboard *p = [NSPasteboard generalPasteboard];
  NSImage *i = [[NSImage alloc] initWithPasteboard: p];
  NSString *s = i != nil ? textIn(i) : [p stringForType: NSPasteboardTypeString];

  (void)sender;
  if ([s rangeOfString: @"otpauth" options: NSCaseInsensitiveSearch].location == NSNotFound)
    s = nil;
  [self take: s fromFile: NO];
}

- (IBAction) bringIn: (id)sender
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  (void)sender;
  [p setMessage: @"A picture of a QR code, or GNOME Authenticator’s backup"];
  [p setAllowedContentTypes: @[UTTypeImage, UTTypePlainText]];
  [p beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
    NSURL *u = [p URL];

    if (r != NSModalResponseOK || ![self->_vault isUnlocked])
      return;
    if ([[UTType typeWithFilenameExtension: [u pathExtension]] conformsToType: UTTypeImage])
      [self take: VMCodesIn(u) fromFile: YES];
    else
      [self->_vault importFile: [u path] password: @"" done: ^(VKReport *report, NSError *error) {
        if (report == nil)
          [self->_vault say: [error localizedDescription] ?: @"That didn’t work."];
        else
          VMShowReport([self window], report, YES);
      }];
  }];
}

@end
