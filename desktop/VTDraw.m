/* Text is drawn once.
 *
 * After drawing, GNUstep's NSView checks that what had to be drawn again is
 * covered, and compares almost exactly. On a screen at 125%, places converted
 * from one view to another differ by a rounding error. Some views then counted
 * as unfinished and were drawn a second time without what is behind them: letters
 * got bolder with each second, and a changed number stood on the old one.
 * Here a hundredth of a point is no difference. GNUstep's gui 0.33 has this right:
 * this file can go when we build with that. */
#import <AppKit/AppKit.h>
#import "VTAlone.h"

typedef void (*Draw)(NSView *, SEL, NSRect, NSGraphicsContext *);

static Draw drawAsBefore;

@interface NSView (VTDraw)
- (void) vt_forgetIfWithin: (NSRect)r;
@end

@implementation NSView (VTDraw)

- (void) vt_forgetIfWithin: (NSRect)r
{
  NSRect need;

  if (NSIsEmptyRect(_invalidRect))
    return;
  need = NSIntersectionRect(_invalidRect, [self visibleRect]);
  if (NSIsEmptyRect(need) || NSContainsRect(NSInsetRect(r, -0.01, -0.01), need))
    _invalidRect = NSZeroRect;
}

@end

static void
draw(NSView *v, SEL how, NSRect r, NSGraphicsContext *c)
{
  /* The same rounding makes strips of no width, where a view only touches what
     is drawn again beside it. Its background was drawn for that in full, over
     the text in it, which wasn't drawn again. */
  if (NSWidth(r) < 0.01 || NSHeight(r) < 0.01)
    r = NSZeroRect;
  /* Not when it's drawn for a printer or into a picture. */
  if ([v canDraw] && (c == nil || c == [[v window] graphicsContext]))
    [v vt_forgetIfWithin: r];
  drawAsBefore(v, how, r, c);
}

void
VTDrawOnce(void)
{
  Method m = class_getInstanceMethod([NSView class], @selector(displayRectIgnoringOpacity:inContext:));

  if (m != NULL)
    drawAsBefore = (Draw)(void *)method_setImplementation(m, (IMP)(void *)draw);
}
