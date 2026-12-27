/* A QR code, for the desktop app and the Mac's. It doesn't scroll or change, so
 * a view that draws its squares is all it takes. */
#import <AppKit/AppKit.h>

@interface VTSquares : NSView
/* What it says. Empty shows nothing. */
@property (nonatomic, copy) NSString *text;
@end
