/* The card with every one-time code, and bringing codes in from pictures. */
#import "VTMainPrivate.h"

/* More rows than anyone reads would only make each second slow. */
static const NSUInteger mostRows = 200;

/* What's left of a code's time, as a piece of a circle. */
@implementation VTClock

- (void) setLeft: (double)left
{
  if (left == _left)
    return;
  _left = left;
  [self setNeedsDisplay: YES];
}

- (void) drawRect: (NSRect)dirty
{
  NSRect r = NSInsetRect([self bounds], 1.5, 1.5);
  CGFloat side = MIN(NSWidth(r), NSHeight(r));
  NSPoint mid = NSMakePoint(NSMidX(r), NSMidY(r));
  NSBezierPath *p = [NSBezierPath bezierPath];
  /* The last seconds stand out. The circle also gets smaller, so colour isn't
   * the only sign. */
  NSColor *c = _left > 0.2 ? [NSColor colorWithCalibratedRed: 0.10 green: 0.36 blue: 0.42 alpha: 1]
    : [NSColor colorWithCalibratedRed: 0.65 green: 0.15 blue: 0.09 alpha: 1];

  (void)dirty;
  /* A code that counts has no time. */
  if (_left <= 0)
    return;
  [c set];
  [p moveToPoint: mid];
  [p appendBezierPathWithArcWithCenter: mid radius: side / 2 startAngle: 90
    endAngle: 90 - 359.9 * MIN(1, _left) clockwise: YES];
  [p closePath];
  [p fill];
  p = [NSBezierPath bezierPathWithOvalInRect:
    NSMakeRect(mid.x - side / 2, mid.y - side / 2, side, side)];
  [p setLineWidth: 1];
  [p stroke];
}

@end

NSString *
VTHalves(NSString *code)
{
  NSUInteger half = [code length] / 2;

  return [NSString stringWithFormat: @"%@ %@", [code substringToIndex: half], [code substringFromIndex: half]];
}

/* The points of a picture as greys, for the QR codes in it. */
static NSString *
textIn(NSData *file)
{
  NSBitmapImageRep *b = nil;
  NSInteger wide, high, each, line, samples;
  const unsigned char *from;
  NSMutableData *grey;
  unsigned char *to;

  NS_DURING
    b = [NSBitmapImageRep imageRepWithData: file];
  NS_HANDLER
    b = nil;
  NS_ENDHANDLER
  if (![b isKindOfClass: [NSBitmapImageRep class]])
    return nil;
  wide = [b pixelsWide];
  high = [b pixelsHigh];
  samples = [b samplesPerPixel];
  each = [b bitsPerPixel] / 8;
  line = [b bytesPerRow];
  from = [b bitmapData];
  if (wide <= 0 || high <= 0 || wide > 100000000 / high)
    return nil;
  grey = [NSMutableData dataWithLength: (NSUInteger)(wide * high)];
  to = [grey mutableBytes];
  if (from == NULL || [b isPlanar] || [b bitsPerSample] != 8 || each < samples || line < wide * each)
    {
      /* A picture of few colours, or a rare kind. Slower. */
      for (NSInteger y = 0; y < high; y++)
        @autoreleasepool
          {
            for (NSInteger x = 0; x < wide; x++)
              {
                NSColor *c = [[b colorAtX: x y: y] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
                CGFloat a = [c alphaComponent], g = [c redComponent] * 0.3 + [c greenComponent] * 0.6
                  + [c blueComponent] * 0.1;

                *to++ = c == nil ? 255 : (unsigned char)(255 * (g * a + 1 - a));
              }
          }
      return [VKVault textInPicture: grey width: wide];
    }
  for (NSInteger y = 0; y < high; y++)
    for (NSInteger x = 0; x < wide; x++)
      {
        const unsigned char *p = from + y * line + x * each;
        NSInteger colours = samples >= 3 ? 3 : 1;
        int g = colours == 3 ? (p[0] * 3 + p[1] * 6 + p[2]) / 10 : p[0];

        /* See-through points show the white behind them. */
        if ([b hasAlpha] && samples > colours)
          g = g * p[colours] / 255 + 255 - p[colours];
        *to++ = (unsigned char)MIN(g, 255);
      }
  return [VKVault textInPicture: grey width: wide];
}

BOOL
VTIsPicture(NSString *path)
{
  return [@[@"png", @"jpg", @"jpeg", @"tif", @"tiff", @"gif"] containsObject: [[path pathExtension] lowercaseString]];
}

@implementation VTMain (Codes)

- (IBAction) showCodes: (id)sender { [self showPanel: @"codes"]; }

- (void) buildCodes
{
  NSView *card = [self cardTitled: @"One-time codes" kind: VKKindLogin], *f;
  TRBoxView *lines = VTFind(card, @"lines");
  NSArray *rows = [_vault rowsWithCodes];
  BOOL searching = [[_vault search] length] > 0;

  _codeRows = [NSMutableArray array];
  if ([rows count] == 0 && searching)
    [lines addSubview: [self sentence: [NSString stringWithFormat: @"No code matches “%@”.", [_vault search]]]];
  else if ([rows count] == 0)
    {
      [lines addSubview: [self sentence: @"Codes from your logins show up here. Vault makes them itself, like"
        @" Google Authenticator."]];
      [lines addSubview: [self sentence: @"Take a screenshot of the QR code a site shows and paste it here. Or bring"
        @" in your codes: in Google Authenticator, choose Transfer accounts and photograph each QR code; in GNOME"
        @" Authenticator, choose Backup."]];
    }
  for (VKRow *r in [rows count] > mostRows ? [rows subarrayWithRange: NSMakeRange(0, mostRows)] : rows)
    [lines addSubview: [self lineForCode: r]];
  if ([rows count] > mostRows)
    [lines addSubview: [self sentence: [NSString stringWithFormat: @"%lu more. Search to find them.",
      (unsigned long)([rows count] - mostRows)]]];
  f = [self footOf: card made: @"codes-foot"];
  VTAim(f, self, 0);
  if ([rows count] == 0)
    [VTFind(f, @"help") setStringValue: @""];
  [self refreshCodes];
}

- (NSView *) lineForCode: (VKRow *)r
{
  NSView *l = [self make: @"code-row"];
  NSString *key = r.key, *under = [_vault subtitleOf: r];
  __weak VTMain *me = self;
  NSButton *open = VTFind(l, @"openEntry");

  [VTFind(l, @"name") setStringValue: r.title];
  [VTFind(l, @"under") setStringValue: under];
  VTHide(l, @"under", [under length] == 0);
  [l tr_setAccessibilityLabel: [NSString stringWithFormat: @"Copy the code for %@", r.title]];
  [l setToolTip: @"Click to copy the code"];
  [(TRBoxView *)l tr_setClickTarget: nil handler: ^{ [me copyCodeOf: key]; }];
  [open setTarget: self];
  [open setAction: @selector(openCode:)];
  [open setTag: (NSInteger)[_codeRows count]];
  [open tr_setAccessibilityLabel: [@"Open " stringByAppendingString: r.title]];
  [_codeRows addObject: [@{ @"key": key, @"line": l } mutableCopy]];
  return l;
}

/* Each code is only worked out once for its half minute. */
- (void) refreshCodes
{
  NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

  if (![_panel isEqual: @"codes"])
    return;
  for (NSMutableDictionary *d in _codeRows)
    {
      NSView *l = d[@"line"];
      NSTextField *code = VTFind(l, @"code"), *seconds = VTFind(l, @"seconds");
      VTClock *clock = VTFind(l, @"clock");
      double until = [d[@"until"] doubleValue], left;

      if (d[@"until"] == nil || (until > 0 && now >= until))
        {
          NSInteger n = 0, all = 0;
          NSString *c = [_vault codeForKey: d[@"key"] left: &n lasts: &all];

          if (c == nil)
            [code setStringValue: @"Not a kind Vault knows"];
          else
            [code setStringValue: [c length] == 0 ? @"New code" : VTHalves(c)];
          until = n > 0 ? floor(now) + (double)n : 0;
          d[@"until"] = @(until);
          d[@"period"] = @(all);
        }
      left = until > 0 ? until - floor(now) : 0;
      [clock setLeft: left / MAX(1, [d[@"period"] doubleValue])];
      [seconds setStringValue: until == 0 ? @"" : [NSString stringWithFormat: @"%.0f s", left]];
    }
}

- (void) copyCodeOf: (NSString *)key
{
  NSError *error = nil;

  (void)[self check: [_vault copyField: VKFieldOneTimeCode ofKey: key error: &error] error: error];
  /* One that counts has another code now. */
  for (NSMutableDictionary *d in _codeRows)
    if ([d[@"key"] isEqual: key] && [d[@"until"] doubleValue] == 0)
      [d removeObjectForKey: @"until"];
  [self refreshCodes];
}

- (void) copyFirstCode
{
  if ([_codeRows count] > 0)
    [self copyCodeOf: _codeRows[0][@"key"]];
}

- (IBAction) openCode: (id)sender
{
  NSUInteger i = (NSUInteger)[sender tag];

  if (i < [_codeRows count])
    [self selectKey: _codeRows[i][@"key"]];
}

- (void) importText: (NSString *)text
{
  if (text == nil)
    {
      [_vault say: @"Copy a picture of a QR code first. There’s none on the clipboard."];
      return;
    }
  [_vault importCodes: text done: ^(VKReport *report, NSError *error) {
    [self broughtIn: report error: error from: nil];
  }];
}

- (void) bringInPicture: (NSString *)path
{
  NSString *text = textIn([NSData dataWithContentsOfFile: path]);

  if (text == nil)
    [_vault say: @"There’s no QR code for a one-time code in that picture."];
  else
    [_vault importCodes: text done: ^(VKReport *report, NSError *error) {
      [self broughtIn: report error: error from: path];
    }];
}

- (IBAction) pasteCode: (id)sender { [self next: @selector(pasteCodeNow)]; }

- (void) pasteCodeNow
{
  [self importText: [VKVault copiedCodesWithDecoder: ^(NSData *png) { return textIn(png); }]];
}

- (IBAction) bringInCodes: (id)sender { [self next: @selector(bringInCodesNow)]; }

- (void) bringInCodesNow
{
  NSString *path = VTChooseFile(@"Bring in one-time codes", @[@"png", @"jpg", @"jpeg", @"txt"]);

  if (path != nil)
    [self bringInFile: path];
}

@end
