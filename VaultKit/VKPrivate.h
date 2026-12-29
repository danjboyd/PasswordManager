/* What VaultKit's own files share. */
#import "VKVault.h"
#import "VKSync.h"
#include "vault.h"

NS_ASSUME_NONNULL_BEGIN

NSString *VKWords(VaultStatus s);
BOOL VKCheck(VaultStatus s, NSError *_Nullable *_Nullable error);
NSString *VKText(VaultBytes b);
/* A path as the core takes it. Windows's own form is UTF-16. */
const char *VKPath(NSString *path);
/* Lend a string's bytes, and wipe them afterwards. */
VaultStatus VKWithBytes(NSString *s, VaultStatus (^use)(VaultBytes));
NSString *VKKeyOf(VaultID i);
VaultID VKIDOf(NSString *_Nullable key);
NSString *VKFolded(NSString *s);
NSString *VKTidySite(NSString *s);
NSError *VKSaying(VaultStatus s, NSString *what);
/* What a refusal means depends on what was asked. nil for VAULT_OK. */
NSError *_Nullable VKServerError(VaultStatus s, NSString *reason);
NSError *_Nullable VKSignInError(VaultStatus s, NSString *reason);
NSError *VKNotAnAddress(void);

@interface VKAsking ()
- (instancetype) initWithAsking: (VaultAsking *)a;
- (VaultAsking *) asking;
@end

@interface VKWaitingPage ()
- (instancetype) initWithSend: (VaultSend *)s;
- (VaultSend *) send;
@end

/* In the error of a page that isn't on the server that was asked. */
extern NSString *const VKElsewhere;
/* An address as people type it: without what every one has. */
NSString *VKPageAddress(NSString *address);

@interface VKCompany ()
- (instancetype) initWithCompany: (VaultCompany *)c;
- (VaultCompany *) company;
@end

@interface VKDevice ()
@property (readwrite) NSString *key, *name;
@property (readwrite) BOOL isThis, isRecoveryCode;
@property (readwrite, copy) NSArray<NSString *> *letIn;
@end

@interface VKVault ()
/* NULL while it's locked. */
- (nullable VaultSession *) session;
- (void) changed;
/* The same, but a sync brought it. */
- (void) arrived;
/* Read the entries again, or only the vaults and who's in them. */
- (void) reload;
- (void) readVaults;
/* All that's shown of the vaults, to tell whether anything changed. */
- (NSString *) peopleShown;
/* Something was asked of a server, or answered. */
- (void) began;
- (void) ended;
/* Something slow that needs no server, so it doesn't wait for one either. It
 * gets a handle for one place, or the main one. */
- (void) aside: (VKJob)job at: (nullable NSString *)place done: (void (^)(VaultStatus))done;
/* A browser is asked, and then it isn't. NO if one is already. */
- (BOOL) startSignIn: (VaultSignIn *)flow;
- (void) endSignIn;
@end

@interface VKServer ()
- (instancetype) initWithVault: (VKVault *)vault place: (VaultPlace)p;
/* Its name, address and problem may have changed. Returns whether they did. */
- (BOOL) read: (VaultPlace)p;
- (VaultID) place;
- (void) start;
- (void) stop;
- (void) wake;
/* Do something with the server in the background. */
- (void) ask: (VKJob)job done: (VKDone)done;
@end

NS_ASSUME_NONNULL_END
