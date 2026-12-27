#import "VMLook.h"

static NSColor *
rgb(uint32_t v)
{
  return [NSColor colorWithSRGBRed: ((v >> 16) & 255) / 255.0 green: ((v >> 8) & 255) / 255.0
                              blue: (v & 255) / 255.0 alpha: 1];
}

/* Top, middle and bottom of a plane, from the kit's tokens. */
static const uint32_t planes[][3] = {
  { 0x1F7182, 0x195D6C, 0x164E5B },   /* login: petrol */
  { 0x4E7A36, 0x3E6528, 0x345522 },   /* Wi-Fi: olive */
  { 0xDD9904, 0xCD8502, 0xB57302 },   /* card: saffron */
  { 0x6C4566, 0x623E5B, 0x54354E },   /* note: aubergine */
};

static const uint32_t *
planeOf(VKKind k)
{
  return planes[k >= VKKindLogin && k <= VKKindNote ? k - 1 : 3];
}

NSColor *
VMKindColor(VKKind kind)
{
  return rgb(planeOf(kind)[1]);
}

NSColor *VMPetrol(void) { return rgb(0x195D6C); }
NSColor *VMSaffron(void) { return rgb(0xCD8502); }

NSFont *
VMFont(CGFloat size, NSFontWeight weight)
{
  NSString *name = weight >= NSFontWeightBold ? @"CromaticaSans-Bold"
    : weight >= NSFontWeightMedium ? @"CromaticaSans-Medium" : @"CromaticaSans-Regular";

  return [NSFont fontWithName: name size: size] ?: [NSFont systemFontOfSize: size weight: weight];
}

static NSGradient *
satin(VKKind k)
{
  const uint32_t *p = planeOf(k);

  return [[NSGradient alloc] initWithColors: @[rgb(p[2]), rgb(p[1]), rgb(p[0])]
                                atLocations: (CGFloat[]){ 0, 0.55, 1 } colorSpace: [NSColorSpace sRGBColorSpace]];
}

@implementation VMTile

- (void) setKind: (VKKind)kind
{
  _kind = kind;
  [self setNeedsDisplay: YES];
}

- (NSSize) intrinsicContentSize { return NSMakeSize(28, 28); }

- (void) drawRect: (NSRect)dirty
{
  NSString *name = _kind == VKKindWiFi ? @"wifi" : _kind == VKKindCard ? @"creditcard.fill"
    : _kind == VKKindNote ? @"note.text" : @"key.fill";
  NSImageSymbolConfiguration *c = [[NSImageSymbolConfiguration configurationWithPointSize: 13
    weight: NSFontWeightMedium] configurationByApplyingConfiguration:
      [NSImageSymbolConfiguration configurationWithPaletteColors: @[rgb(0xFFFDF6)]]];
  NSImage *i = [[NSImage imageWithSystemSymbolName: name accessibilityDescription: nil]
    imageWithSymbolConfiguration: c];
  NSRect b = [self bounds];
  NSSize s = [i size];

  (void)dirty;
  [satin(_kind) drawInBezierPath: [NSBezierPath bezierPathWithRoundedRect: b xRadius: 6 yRadius: 6]
                           angle: 90];
  [i drawInRect: NSMakeRect(NSMidX(b) - s.width / 2, NSMidY(b) - s.height / 2, s.width, s.height)];
}

- (BOOL) isAccessibilityElement { return NO; }

@end

@implementation VMPlane
{
  NSTextField *_label;
}

- (instancetype) initWithFrame: (NSRect)f
{
  if ((self = [super initWithFrame: f]) != nil)
    {
      _label = VMLabel(@"", VMFont(22, NSFontWeightMedium), rgb(0xFFFDF6));
      [_label setLineBreakMode: NSLineBreakByTruncatingTail];
      [_label setContentCompressionResistancePriority: 200
                                       forOrientation: NSLayoutConstraintOrientationHorizontal];
      [_label setTranslatesAutoresizingMaskIntoConstraints: NO];
      [self addSubview: _label];
      [NSLayoutConstraint activateConstraints: @[
        [[_label leadingAnchor] constraintEqualToAnchor: [self leadingAnchor] constant: 20],
        [[_label trailingAnchor] constraintEqualToAnchor: [self trailingAnchor] constant: -34],
        [[_label centerYAnchor] constraintEqualToAnchor: [self centerYAnchor]],
        [[self heightAnchor] constraintEqualToConstant: 52],
        [[self widthAnchor] constraintGreaterThanOrEqualToConstant: 130],
      ]];
      [self setAccessibilityElement: YES];
      [self setAccessibilityRole: NSAccessibilityButtonRole];
    }
  return self;
}

- (void) setKind: (VKKind)kind
{
  _kind = kind;
  [self setNeedsDisplay: YES];
}

- (NSString *) title { return [_label stringValue]; }

- (void) setTitle: (NSString *)title
{
  [_label setStringValue: title];
  [self setAccessibilityLabel: title];
  [self setAccessibilityHelp: @"Change the name"];
}

/* Straight, but for the corner where it meets the card: the kit's curve. */
- (void) drawRect: (NSRect)dirty
{
  CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
  CGFloat rx = MIN(0.50 * h, 0.30 * w), ry = MIN(0.48 * h, 0.45 * w);
  NSBezierPath *p = [NSBezierPath bezierPath];

  (void)dirty;
  [p moveToPoint: NSMakePoint(0, 0)];
  [p lineToPoint: NSMakePoint(w - rx, 0)];
  [p curveToPoint: NSMakePoint(w, ry) controlPoint1: NSMakePoint(w - rx * 0.45, 0)
    controlPoint2: NSMakePoint(w, ry * 0.45)];
  [p lineToPoint: NSMakePoint(w, h)];
  [p lineToPoint: NSMakePoint(0, h)];
  [p closePath];
  [satin(_kind) drawInBezierPath: p angle: 90];
}

- (void) mouseDown: (NSEvent *)e
{
  (void)e;
  if (_clicked != nil)
    _clicked();
}

- (BOOL) accessibilityPerformPress
{
  if (_clicked == nil)
    return NO;
  _clicked();
  return YES;
}

@end

NSTextField *
VMLabel(NSString *text, NSFont *font, NSColor *color)
{
  NSTextField *l = [NSTextField labelWithString: text];

  [l setFont: font];
  [l setTextColor: color];
  return l;
}

NSTextField *
VMWords(NSString *text)
{
  NSTextField *l = [NSTextField wrappingLabelWithString: text];

  [l setTextColor: [NSColor secondaryLabelColor]];
  [l setSelectable: NO];
  [l setContentCompressionResistancePriority: 200
                              forOrientation: NSLayoutConstraintOrientationHorizontal];
  return l;
}

NSButton *
VMSymbolButton(NSString *symbol, NSString *says, id target, SEL action, NSInteger tag)
{
  NSImage *i = [NSImage imageWithSystemSymbolName: symbol accessibilityDescription: says];
  NSButton *b = [NSButton buttonWithImage: i target: target action: action];

  [b setTag: tag];
  [b setToolTip: says];
  [b setAccessibilityLabel: says];
  [b setBezelStyle: NSBezelStyleAccessoryBarAction];
  return b;
}

NSButton *
VMButton(NSString *title, id target, SEL action)
{
  return [NSButton buttonWithTitle: title target: target action: action];
}

void
VMFill(NSButton *b, NSColor *fill, NSColor *ink)
{
  NSMutableParagraphStyle *middle = [NSMutableParagraphStyle new];

  [middle setAlignment: NSTextAlignmentCenter];
  [b setBezelColor: fill];
  [b setAttributedTitle: [[NSAttributedString alloc] initWithString: [b title] attributes: @{
    NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: middle,
    NSFontAttributeName: [NSFont systemFontOfSize: 13 weight: NSFontWeightMedium]}]];
}

@implementation VMRowView
{
  VMTile *_tile;
  NSTextField *_under;
}

- (instancetype) initWithFrame: (NSRect)frame
{
  NSStackView *words;

  if ((self = [super initWithFrame: frame]) == nil)
    return nil;
  _tile = [VMTile new];
  [self setTextField: VMLabel(@"", [NSFont systemFontOfSize: 13], [NSColor labelColor])];
  _under = VMLabel(@"", [NSFont systemFontOfSize: 11], [NSColor secondaryLabelColor]);
  words = [NSStackView stackViewWithViews: @[[self textField], _under]];
  [words setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [words setAlignment: NSLayoutAttributeLeading];
  [words setSpacing: 1];
  for (NSTextField *f in @[[self textField], _under])
    {
      [f setLineBreakMode: NSLineBreakByTruncatingTail];
      [f setContentCompressionResistancePriority: 200 forOrientation: NSLayoutConstraintOrientationHorizontal];
    }
  for (NSView *s in @[_tile, words])
    {
      [s setTranslatesAutoresizingMaskIntoConstraints: NO];
      [self addSubview: s];
      [[[s centerYAnchor] constraintEqualToAnchor: [self centerYAnchor]] setActive: YES];
    }
  [NSLayoutConstraint activateConstraints: @[
    [[_tile leadingAnchor] constraintEqualToAnchor: [self leadingAnchor] constant: 2],
    [[_tile widthAnchor] constraintEqualToConstant: 28],
    [[_tile heightAnchor] constraintEqualToConstant: 28],
    [[words leadingAnchor] constraintEqualToAnchor: [_tile trailingAnchor] constant: 10],
    [[words trailingAnchor] constraintEqualToAnchor: [self trailingAnchor] constant: -4],
  ]];
  return self;
}

- (void) showTitle: (NSString *)title under: (NSString *)under kind: (VKKind)kind
{
  _tile.kind = kind;
  [[self textField] setStringValue: title];
  [_under setStringValue: under];
  [_under setHidden: [under length] == 0];
}

@end

void
VMOlderText(NSTextView *t)
{
  (void)[t layoutManager];
}

@implementation VMWindow

- (NSText *) fieldEditor: (BOOL)make forObject: (id)object
{
  NSText *t = [super fieldEditor: make forObject: object];

  if ([t isKindOfClass: [NSTextView class]] && ![object isKindOfClass: [NSSecureTextField class]])
    VMOlderText((NSTextView *)t);
  return t;
}

@end
