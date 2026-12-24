/* Notices: "something changed", sent to a person's connected devices the
 * moment a change is committed. They say which vault and how far its log goes,
 * and nothing else. A device fetches whenever it connects, so one that's missed
 * costs nothing. */
#import "ArlenServer.h"

/// The PostgreSQL channel. A payload is `USER VAULT NUMBER`, `USER` alone for a
/// change to the person's devices, or `*` for everyone.
extern NSString *const VSNoticeChannel;

/// Every process listens to PostgreSQL, so it doesn't matter which one took
/// the change. PostgreSQL sends only what was committed, in that order.
@interface VSNotices : NSObject <ALNEventStreamStore, ALNEventStreamBroker, ALNEventStreamAuthorizationHook>
- (instancetype) initWithDatabase: (ALNPg *)database;
@end
