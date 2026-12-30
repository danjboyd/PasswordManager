/* The card with every one-time code, and bringing codes in from pictures. */
#import "VTMainPrivate.h"

/* More rows than anyone reads would only make each second slow, and with a
 * search each letter, for which every row is made anew. */
static const NSUInteger mostOfAll = 200, mostFound = 25;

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
  NSArray *rows = [_vault codesMatching: nil];
  BOOL searching = [[_vault search] length] > 0;
  NSUInteger mostRows = searching ? mostFound : mostOfAll;

  _codeRows = [NSMutableArray array];
  _codeSpare = nil;
  _codeMore = nil;
  if ([rows count] == 0 && searching)
    [lines addSubview: [self sentence: [NSString stringWithFormat: @"No code matches “%@”.", [_vault search]]]];
  else if ([rows count] == 0)
    {
      [lines addSubview: [self sentence: @"Codes from your logins show up here. Vault makes them itself, like"
        @" Google Authenticator."]];
      [lines addSubview: [self sentence: @"Take a screenshot of the QR code a site shows and paste it here. Or bring"
        @" in your codes: in Google Authenticator, choose Transfer accounts and photograph each QR code; in GNOME"
        @" Authenticator, choose Backup."]];
      [lines addSubview: [self sentence: VKCodeAdvice]];
    }
  for (VKCode *c in [rows count] > mostRows ? [rows subarrayWithRange: NSMakeRange(0, mostRows)] : rows)
    [lines addSubview: [self lineForCode: c]];
  _codeMore = [self sentence: [self moreThan: mostRows of: [rows count]]];
  [lines addSubview: _codeMore];
  [lines setHidden: [rows count] <= mostRows forSubview: _codeMore];
  if (searching && [rows count] > 0)
    _codeSpare = [NSMutableArray array];
  f = [self footOf: card made: @"codes-foot"];
  VTAim(f, self, 0);
  if ([rows count] == 0)
    [VTFind(f, @"help") setStringValue: @""];
  [self refreshCodes];
}

- (NSString *) moreThan: (NSUInteger)shown of: (NSUInteger)all
{
  if (all <= shown)
    return @"";
  return [NSString stringWithFormat: shown == mostFound ? @"%lu more. Type more to find them." : @"%lu more. Search to find them.",
    (unsigned long)(all - shown)];
}

/* The next letter of a search. The lines are there already, and making them
 * anew took most of the time. */
- (BOOL) refillCodes
{
  NSArray *rows;
  NSUInteger show, had = [_codeRows count];
  TRBoxView *lines = (TRBoxView *)[_codeMore superview];
  NSMutableArray *views = [NSMutableArray array];

  if (_codeSpare == nil || lines == nil || ![_panel isEqual: @"codes"] || [[_vault search] length] == 0)
    return NO;
  rows = [_vault codesMatching: nil];
  show = MIN([rows count], mostFound);
  if (show == 0)
    return NO;
  for (NSArray *pair in _codeRows)
    [views addObject: pair[1]];
  [views addObjectsFromArray: _codeSpare];
  [_codeRows removeAllObjects];
  [_codeSpare removeAllObjects];
  for (NSUInteger i = 0; i < show; i++)
    {
      NSView *l = i < [views count] ? views[i] : [self make: @"code-row"];

      [self fillLine: l with: rows[i]];
      if (i >= [views count])
        [lines addSubview: l positioned: NSWindowBelow relativeTo: _codeMore];
      else if (i >= had)
        [lines setHidden: NO forSubview: l];
    }
  for (NSUInteger i = show; i < [views count]; i++)
    {
      /* A line that waits holds no names. */
      for (NSString *part in @[@"name", @"under", @"code", @"seconds"])
        [VTFind(views[i], part) setStringValue: @""];
      [views[i] tr_setAccessibilityLabel: @""];
      [VTFind(views[i], @"openEntry") tr_setAccessibilityLabel: @""];
      [(TRBoxView *)views[i] tr_setClickTarget: nil handler: nil];
      [lines setHidden: YES forSubview: views[i]];
      [_codeSpare addObject: views[i]];
    }
  [VTFind(_codeMore, @"words") setStringValue: [self moreThan: show of: [rows count]]];
  [lines setHidden: [rows count] <= show forSubview: _codeMore];
  [self refreshCodes];
  return YES;
}

- (NSView *) lineForCode: (VKCode *)c
{
  NSView *l = [self make: @"code-row"];

  [self fillLine: l with: c];
  return l;
}

- (void) fillLine: (NSView *)l with: (VKCode *)c
{
  NSString *under = [_vault subtitleOf: c.row];
  __weak VTMain *me = self;
  NSButton *open = VTFind(l, @"openEntry");

  [VTFind(l, @"name") setStringValue: c.row.title];
  [VTFind(l, @"under") setStringValue: under];
  VTHide(l, @"under", [under length] == 0);
  [l tr_setAccessibilityLabel: [NSString stringWithFormat: @"Copy the code for %@", c.row.title]];
  [l setToolTip: @"Click to copy the code"];
  [(TRBoxView *)l tr_setClickTarget: nil handler: ^{ [me giveCode: c]; }];
  [open setTarget: self];
  [open setAction: @selector(openCode:)];
  [open setTag: (NSInteger)[_codeRows count]];
  [open tr_setAccessibilityLabel: [@"Open " stringByAppendingString: c.row.title]];
  [_codeRows addObject: @[c, l]];
}

- (void) refreshCodes
{
  if (![_panel isEqual: @"codes"])
    return;
  for (NSArray *pair in _codeRows)
    {
      VKCode *c = pair[0];
      NSTextField *code = VTFind(pair[1], @"code");

      [c refresh];
      if (![[code stringValue] isEqual: c.text])
        [code setStringValue: c.text];
      [(VTClock *)VTFind(pair[1], @"clock") setLeft: c.part];
      [VTFind(pair[1], @"seconds") setStringValue: c.left == 0 ? @"" : [NSString stringWithFormat: @"%ld s", (long)c.left]];
    }
}

- (void) giveCode: (VKCode *)c
{
  NSError *error = nil;

  (void)[self check: [_vault copyCode: c error: &error] error: error];
  [self refreshCodes];
}

- (void) copyFirstCode
{
  if ([_codeRows count] > 0)
    [self giveCode: _codeRows[0][0]];
}

- (IBAction) openCode: (id)sender
{
  NSUInteger i = (NSUInteger)[sender tag];

  if (i < [_codeRows count])
    [self selectKey: ((VKCode *)_codeRows[i][0]).row.key];
}

- (void) importText: (NSString *)text
{
  if (text == nil)
    {
      [_vault say: @"There’s no QR code on the clipboard. If you have a setup key, open its login and choose"
        @" + One-time code."];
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

/* Control-V does the same on this screen, if there's a code to paste. */
- (BOOL) pastesCode
{
  NSText *t = (id)[_window firstResponder];
  NSString *text;

  if (![_vault isUnlocked] || ![_panel isEqual: @"codes"] || [TRDialog shownDialogForWindow: _window] != nil
      || ([t isKindOfClass: [NSText class]] && [[t string] length] > 0))
    return NO;
  text = [VKVault copiedCodesWithDecoder: ^(NSData *png) { return textIn(png); }];

  if (text == nil)
    return NO;
  [self importText: text];
  return YES;
}

- (IBAction) bringInCodes: (id)sender { [self next: @selector(bringInCodesNow)]; }

- (void) bringInCodesNow
{
  NSString *path = VTChooseFile(@"Bring in one-time codes", @[@"png", @"jpg", @"jpeg", @"txt"]);

  if (path != nil && [_vault isUnlocked])
    [self bringInFile: path];
}

@end
