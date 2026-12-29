// See VTAlone.m and VTPaste.m. Both before the app exists.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

/* No other program may call our objects. */
void VTStayAlone(void);
/* Pasting reads the clipboard itself, what's selected isn't copied, and no text
 * goes to a spell checker. */
void VTOwnClipboard(void);
/* Replace a method of GNUstep's, and give the old one. Ends the program if
 * there's no such method. */
IMP VTReplace(NSString *name, SEL s, IMP with);
/* Only parts of this installation are loaded. */
void VTOnlyOurParts(void);
/* On a scaled screen nothing is drawn over itself. See VTDraw.m. */
void VTDrawOnce(void);
