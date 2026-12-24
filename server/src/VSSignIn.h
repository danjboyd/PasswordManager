/* Signing in with a work account, at Entra or another OpenID Connect provider.
 * Arlen's own client does the talking and checks what the provider says. */
#import "VSStore.h"

/// The environment variable with the secret the provider gave, if it gave one.
extern NSString *const VSSignInSecret;

@interface VSSignIn : NSObject

- (instancetype) initWithStore: (VSStore *)store;

/// Make the settings to keep for a provider. Returns nil and says why if they
/// would let strangers in or can't work.
+ (NSString *) settingsForIssuer: (NSString *)issuer client: (NSString *)client
                         domains: (NSArray<NSString *> *)domains problem: (NSString **)problem;
/// The same for a company's tenant at Microsoft Entra.
+ (NSString *) settingsForTenant: (NSString *)tenant client: (NSString *)client
                         problem: (NSString **)problem;
/// Where the provider must send people back to.
+ (NSString *) returnAddress: (NSString *)address;

/// Reach the provider, for the doctor. Returns nil, or what's wrong.
- (NSString *) problem;

/// Start. `browser` is a secret for a cookie, so that only the browser that
/// began can finish. Returns where to send it.
- (NSString *) beginForChallenge: (NSString *)challenge state: (NSString *)state
                            port: (NSInteger)port browser: (NSData *)browser
                         refusal: (VSRefusal **)no;
/// The provider sent the browser back. Returns where to send it: to the app on
/// that computer, with a code or with what went wrong.
- (NSString *) finishWithParameters: (NSDictionary *)parameters browser: (NSData *)browser
                            context: (ALNContext *)context refusal: (VSRefusal **)no;

@end
