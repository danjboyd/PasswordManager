/* Everything the server does to its database. Each method that changes
 * something is one transaction: all of it happens or none of it. */
#import <Foundation/Foundation.h>
#import "ArlenServer.h"

/// A refusal: a code for the reply, and its HTTP status.
@interface VSRefusal : NSObject
@property (readonly) NSString *code;
@property (readonly) NSInteger status;
+ (instancetype) code: (NSString *)code status: (NSInteger)status;
@end

/// Whether someone's work account, if they have one, was used lately enough.
/// For a query with `users u`.
#define VSSignedIn \
  @"(u.signed_in IS NULL OR u.work IS NOT NULL AND u.signed_in > now()" \
  @" - coalesce((SELECT value FROM policy WHERE name = 'sign-in-days'), 30) * interval '1 day')"

/// Tables of things meant to last minutes or days. They're swept when their
/// time is up, and never go into a backup.
#define VSShortLived @[ @"sessions", @"challenges", @"pairings", @"limits", @"invitations", \
  @"sign_ins", @"sign_in_codes", @"sends" ]

/// Who is asking.
@interface VSCaller : NSObject
@property NSData *device;
@property NSData *user;
@end

@interface VSStore : NSObject

- (instancetype) initWithDatabase: (ALNPg *)database;
@property (readonly) ALNPg *database;

/// Never returns. For a thread of its own.
- (void) sweep;

/// The server's row: id, name, restores.
- (NSDictionary *) server: (VSRefusal **)no;

- (BOOL) join: (NSDictionary *)request refusal: (VSRefusal **)no;
/// The server's address and how to reach the provider of work accounts.
- (NSDictionary *) signInSettings;
- (BOOL) keepSignIn: (NSString *)flow state: (NSString *)state browser: (NSData *)browser
          challenge: (NSString *)challenge appState: (NSString *)appState port: (NSInteger)port
            refusal: (VSRefusal **)no;
/// What was kept, which works once.
- (NSDictionary *) takeSignInWithState: (NSString *)state browser: (NSData *)browser
                               refusal: (VSRefusal **)no;
/// A code for the app that has the secret behind `challenge`.
- (NSString *) codeForWork: (NSString *)work label: (NSString *)label
                 challenge: (NSString *)challenge refusal: (VSRefusal **)no;
- (NSData *) challengeForDevice: (NSData *)device refusal: (VSRefusal **)no;
- (NSArray *) openSession: (NSDictionary *)request refusal: (VSRefusal **)no;
- (VSCaller *) callerForToken: (NSData *)token refusal: (VSRefusal **)no;

- (NSDictionary *) statementsOf: (NSData *)user after: (long long)after
                          limit: (long long)limit refusal: (VSRefusal **)no;
/// Add statements to a person, and the vault keys that go with them.
- (BOOL) addStatements: (NSArray *)statements vaultItems: (NSArray *)items
                caller: (VSCaller *)caller refusal: (VSRefusal **)no;

/// Whether they are, or were, in a vault that this person is in.
- (BOOL) does: (NSData *)user know: (NSData *)other refusal: (VSRefusal **)no;
/// Whose ID starts with these 100 bits.
- (NSData *) personWithCode: (NSData *)code refusal: (VSRefusal **)no;
- (NSDictionary *) vaultsOf: (NSData *)user refusal: (VSRefusal **)no;
- (NSDictionary *) logOf: (NSData *)vault after: (long long)after limit: (long long)limit
                  caller: (VSCaller *)caller refusal: (VSRefusal **)no;
/// Returns what the reply holds: 1 the places, 2 a code if it stopped early.
- (NSDictionary *) addItems: (NSArray *)items toVault: (NSData *)vault
                     caller: (VSCaller *)caller refusal: (VSRefusal **)no;

- (BOOL) offer: (NSDictionary *)request pairing: (NSData *)pairing refusal: (VSRefusal **)no;
- (NSDictionary *) pairing: (NSData *)pairing refusal: (VSRefusal **)no;
- (BOOL) answer: (NSDictionary *)request pairing: (NSData *)pairing refusal: (VSRefusal **)no;

/// Send to computer. A page gives its one-time key and gets 1 an ID and 2 a secret.
- (NSDictionary *) startSend: (NSDictionary *)request refusal: (VSRefusal **)no;
- (NSDictionary *) keyOfSend: (NSData *)send refusal: (VSRefusal **)no;
- (BOOL) fillSend: (NSData *)send with: (NSDictionary *)request refusal: (VSRefusal **)no;
/// What was sent, which is deleted, or nothing yet.
- (NSDictionary *) collectSend: (NSData *)send with: (NSDictionary *)request refusal: (VSRefusal **)no;

/// Count one more use of something, and refuse if that's more than `most` in
/// this stretch of `seconds`.
- (BOOL) allow: (NSString *)what from: (NSString *)who most: (long long)most
       seconds: (long long)seconds refusal: (VSRefusal **)no;

/// For the administrator's command.
/// Name the server, or change its address and certificate.
/// `page` is the address of the Send to computer page, or empty, or nil to
/// leave it as it is.
- (BOOL) setUpWithName: (NSString *)name address: (NSString *)address pin: (NSData *)pin
                  page: (NSString *)page
                 error: (NSError **)error;
/// Returns the invitation to give to someone. It works once.
/// `label` is what the administrator calls them.
- (NSString *) invite: (NSString *)label days: (NSInteger)days error: (NSError **)error;

@end
