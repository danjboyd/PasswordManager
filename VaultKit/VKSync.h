/* The threads that talk to a server, for VKVault only. One sends and fetches,
 * and does what the user asks that needs the server. The other listens for
 * notices. Neither keeps the vault open once it locks. */
#import <Foundation/Foundation.h>
#include "vault.h"

NS_ASSUME_NONNULL_BEGIN

/* What the last try to sync did. */
@interface VKSynced : NSObject
@property (readonly) VaultStatus status;
@property (readonly) NSString *reason;       /* see vault_server_reason */
@property (readonly) NSUInteger sent, fetched, unsent;
@property (readonly) uint64_t missing;
@end

typedef VaultStatus (^VKJob)(VaultServer *server);

@interface VKSync : NSObject
/* `report` is called on the main thread after each try. */
- (instancetype) initWithSession: (VaultSession *)session place: (VaultID)place
                          report: (void (^)(VKSynced *))report;
/* Something changed here: sync soon. */
- (void) wake;
/* Sync once as after an owner said that the server was restored. */
- (void) wakeConfirmed;
/* Do this between two syncs, then sync. `done` is called on the main thread
 * with the job's status and reason, unless the vault locked meanwhile. */
- (void) run: (VKJob)job done: (void (^)(VaultStatus, NSString *))done;
/* The vault is locking. Returns at once; nothing is reported after it. */
- (void) stop;
@end

NS_ASSUME_NONNULL_END
