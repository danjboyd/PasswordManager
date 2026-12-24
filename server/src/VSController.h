#import "VSStore.h"

@interface VSController : ALNController
+ (void) setStore: (VSStore *)store;
+ (void) addRoutesTo: (ALNApplication *)app;
@end
