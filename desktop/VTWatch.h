/* Notices when the computer goes to sleep, the screen locks or someone else
   takes the screen. */
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VTWatch : NSObject
/* `away` is called on the main thread. */
- (instancetype) initWithAway: (void (^)(void))away;
/* What it can notice here: "the computer sleeps", "the screen locks". Empty
   where the system doesn't say. */
- (NSArray<NSString *> *) notices;
@end

/* While Windows' own file window is up, our run loop stands still. Its timer
   calls this, for what happened meanwhile. */
void VTWatchCatchUp(void);

NS_ASSUME_NONNULL_END
