#import "VTSquares.h"
#import "VKVault.h"

@implementation VTSquares
{
  NSData *_squares;
}

- (void) setText: (NSString *)text
{
  _text = [text copy];
  _squares = [text length] > 0 ? VKSquares(text) : nil;
  [self setNeedsDisplay: YES];
}

/* Always dark on white, since many cameras can't read the reverse, with the
 * white edge that they need. */
- (void) drawRect: (NSRect)dirty
{
  const char *b = [_squares bytes];
  NSInteger n = (NSInteger)lround(sqrt((double)[_squares length]));
  NSRect r = [self bounds];
  CGFloat side = floor(MIN(NSWidth(r), NSHeight(r)) / (CGFloat)(n + 8));
  CGFloat x = floor(NSMidX(r) - side * (CGFloat)n / 2), top = floor(NSMidY(r) + side * (CGFloat)n / 2);

  (void)dirty;
  if (n == 0)
    return;
  [[NSColor whiteColor] set];
  NSRectFill(r);
  [[NSColor blackColor] set];
  for (NSInteger row = 0; row < n; row++)
    for (NSInteger at = 0; at < n; at++)
      {
        NSInteger run = at;

        /* Neighbours together, so that no line shows between them. */
        while (run < n && b[row * n + run] == '1')
          run++;
        if (run > at)
          NSRectFill(NSMakeRect(x + side * (CGFloat)at, top - side * (CGFloat)(row + 1),
                                side * (CGFloat)(run - at), side));
        at = run;
      }
}

@end
