#import "VSStore.h"
#import "VSCheck.h"
#import "VSNotices.h"
#include <openssl/sha.h>

static const NSUInteger mostBytes = 8 * 1024 * 1024;

@implementation VSRefusal
+ (instancetype) code: (NSString *)code status: (NSInteger)status
{
  VSRefusal *r = [self new];

  r->_code = code;
  r->_status = status;
  return r;
}
@end

@implementation VSCaller
@end

/// Raised inside a transaction to undo it and refuse.
@interface VSStop : NSException
@end
@implementation VSStop
@end

static void
refuse(NSString *code, NSInteger status)
{
  @throw [[VSStop alloc] initWithName: @"VSStop" reason: code
                             userInfo: @{ @"no": [VSRefusal code: code status: status] }];
}

static id
some(id v)
{
  return v == nil || v == [NSNull null] ? nil : v;
}

/// `'\x…'::bytea` for each, to use inside IN (…). They're all our own hex.
static NSString *
literals(NSArray *values)
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSData *d in values)
    [a addObject: [NSString stringWithFormat: @"'\\x%@'::bytea", VSHex(d)]];
  return [a componentsJoinedByString: @","];
}

@interface VSStore ()
@property (readwrite) ALNPg *database;
@end

@implementation VSStore

- (instancetype) initWithDatabase: (ALNPg *)database
{
  if ((self = [super init]))
    {
      _database = database;
      /* Rather than refuse when every connection is in use for a moment. */
      _database.acquireTimeout = 5;
    }
  return self;
}

/* ---- Plumbing ---- */

typedef id (^Work)(ALNPgConnection *c);

/* GNUstep's runtime copies a block that's still on the stack when ARC retains
 * it, and gives back the copy. Clang may go on with the first one, as it does
 * on ARM, and then the copy and all it holds are never freed: here, the whole
 * request. So blocks go to the heap first, and nothing retains one before. */
- (id) transaction: (__unsafe_unretained Work)unsafe refusal: (VSRefusal **)no
{
  Work work = [unsafe copy];
  __block id result = nil;
  __block VSRefusal *refusal = nil;
  NSError *error = nil;
  BOOL (^all)(ALNPgConnection *, NSError **) = [^BOOL(ALNPgConnection *c, NSError **e) {
    @try
      {
        result = work(c);
        return YES;
      }
    @catch (VSStop *stop)
      {
        refusal = [stop userInfo][@"no"];
        if (e != NULL)
          *e = [NSError errorWithDomain: @"VSStop" code: 1 userInfo: nil];
        return NO;
      }
  } copy];
  BOOL done = [_database withTransaction: all error: &error];

  if (done)
    return result;
  if (refusal == nil)
    {
      /* PostgreSQL's words can quote a row, so only the state is logged. */
      NSLog(@"database: %@", [error userInfo][ALNPgErrorSQLStateKey] ?: @"not reachable");
      refusal = [VSRefusal code: @"unavailable" status: 503];
    }
  if (no != NULL)
    *no = refusal;
  return nil;
}

static NSArray *
rows(ALNPgConnection *c, NSString *sql, NSArray *with)
{
  NSError *e = nil;
  NSArray *r = [c executeQuery: sql parameters: with error: &e];

  if (r == nil)
    {
      NSLog(@"database: %@", [e userInfo][ALNPgErrorSQLStateKey] ?: @"lost");
      refuse(@"unavailable", 503);
    }
  return r;
}

static NSInteger
run(ALNPgConnection *c, NSString *sql, NSArray *with)
{
  NSError *e = nil;
  NSInteger n = [c executeCommand: sql parameters: with error: &e];

  if (n < 0)
    {
      NSString *state = [e userInfo][ALNPgErrorSQLStateKey];

      /* Two requests at once claimed one ID or one place. */
      if ([state isEqual: @"23505"])
        refuse(@"chain", 409);
      NSLog(@"database: %@", state ?: @"lost");
      refuse(@"unavailable", 503);
    }
  return n;
}

static NSDictionary *
checked(VSCheckKind kind, NSDictionary *request)
{
  VSVerdict v = VS_OK;
  NSDictionary *answer = VSCheck(kind, request, &v);

  if (answer == nil)
    refuse(VSCode(v), v == VS_MALFORMED ? 400 : v == VS_INTERNAL ? 500 : 409);
  return answer;
}

static NSData *
need(NSDictionary *m, NSUInteger key, NSUInteger length)
{
  NSData *d = VSBytes(m, key, length);

  if (d == nil)
    refuse(@"malformed", 400);
  return d;
}

static NSArray *
needList(NSDictionary *m, NSUInteger key)
{
  NSArray *a = VSList(m, key);

  if (a == nil)
    refuse(@"malformed", 400);
  return a;
}

static void
note(ALNPgConnection *c, NSString *what, NSData *user, NSData *device)
{
  run(c, @"INSERT INTO events (what, user_id, device) VALUES ($1, $2, $3)",
      @[ what, user ?: (id)[NSNull null], device ?: (id)[NSNull null] ]);
}

/// Goes out when this transaction is committed, and not if it isn't.
static void
announce(ALNPgConnection *c, NSString *what)
{
  rows(c, @"SELECT pg_notify($1, $2)", @[ VSNoticeChannel, what ]);
}

/* ---- The server itself ---- */

- (NSDictionary *) server: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSDictionary *row = [rows(c, @"SELECT id, name, restores, sign_in, page FROM server", @[]) firstObject];

    if (row == nil)
      refuse(@"not-set-up", 503);
    return row;
  } refusal: no];
}

static NSData *
serverID(ALNPgConnection *c)
{
  NSDictionary *row = [rows(c, @"SELECT id FROM server", @[]) firstObject];

  if (row == nil)
    refuse(@"not-set-up", 503);
  return row[@"id"];
}

- (BOOL) setUpWithName: (NSString *)name address: (NSString *)address pin: (NSData *)pin
                  page: (NSString *)page error: (NSError **)error
{
  return [_database executeCommand:
    @"INSERT INTO server (id, name, address, pin, page) VALUES ($1, $2, $3, $4, coalesce($5, ''))"
    @" ON CONFLICT (one) DO UPDATE SET name = $2, address = $3, pin = $4,"
    @" page = coalesce($5, server.page)"
    parameters: @[ VSRandom(16), name, address, pin, page ?: [NSNull null] ] error: error] == 1;
}

static NSData *
invitationHash(NSData *code)
{
  NSMutableData *d = [[@"vault/invitation/v1" dataUsingEncoding: NSUTF8StringEncoding] mutableCopy];

  [d appendData: code];
  return VSHash(d);
}

/// A code, and how it's written.
static NSData *
makeCode(NSMutableString *text)
{
  /* 100 bits, as 20 letters: the last 4 bits of 13 bytes are zero. */
  static const char *letters = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
  NSMutableData *code = [VSRandom(13) mutableCopy];
  uint8_t *b = [code mutableBytes];

  b[12] &= 0xf0;
  for (int i = 0; i < 20; i++)
    {
      int bit = 5 * i;
      unsigned pair = (unsigned)b[bit / 8] << 8 | (bit / 8 + 1 < 13 ? b[bit / 8 + 1] : 0);

      if (i > 0 && i % 4 == 0)
        [text appendString: @"-"];
      [text appendFormat: @"%c", letters[pair >> (11 - bit % 8) & 31]];
    }
  return code;
}

- (NSString *) invite: (NSString *)label days: (NSInteger)days error: (NSError **)error
{
  NSMutableString *text = [NSMutableString string];
  NSData *code = makeCode(text);
  NSInteger n = [_database executeCommand:
    @"INSERT INTO invitations (hash, expires, label)"
    @" VALUES ($1, now() + $2 * interval '1 day', $3)"
    parameters: @[ invitationHash(code), @(days), label ] error: error];

  NSDictionary *own = n != 1 ? nil : [[_database executeQuery:
    @"SELECT address, pin FROM server" parameters: @[] error: error] firstObject];

  if (own == nil)
    return nil;
  return [NSString stringWithFormat: @"%@#%@%@%@", own[@"address"], text,
          [own[@"pin"] length] > 0 ? @"." : @"", VSHex(own[@"pin"])];
}

/* ---- Work accounts ---- */

- (NSDictionary *) signInSettings
{
  return [[_database executeQuery: @"SELECT address, sign_in FROM server" parameters: @[]
                            error: NULL] firstObject];
}

- (BOOL) keepSignIn: (NSString *)flow state: (NSString *)state browser: (NSData *)browser
          challenge: (NSString *)challenge appState: (NSString *)appState port: (NSInteger)port
            refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    run(c, @"INSERT INTO sign_ins (state, browser, challenge, app_state, port, flow, expires)"
           @" VALUES ($1, $2, $3, $4, $5, $6, now() + interval '5 minutes')",
        @[ VSHash([state dataUsingEncoding: NSUTF8StringEncoding]), VSHash(browser), challenge,
           appState, @(port), flow ]);
    return @YES;
  } refusal: no] boolValue];
}

- (NSDictionary *) takeSignInWithState: (NSString *)state browser: (NSData *)browser
                               refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    return [rows(c, @"DELETE FROM sign_ins WHERE state = $1 AND browser = $2 AND expires > now()"
                    @" RETURNING challenge, app_state, port, flow",
                 @[ VSHash([state dataUsingEncoding: NSUTF8StringEncoding]), VSHash(browser) ])
             firstObject];
  } refusal: no];
}

- (NSString *) codeForWork: (NSString *)work label: (NSString *)label
                 challenge: (NSString *)challenge refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSMutableString *text = [NSMutableString string];

    run(c, @"INSERT INTO sign_in_codes (hash, challenge, work, label, expires)"
           @" VALUES ($1, $2, $3, $4, now() + interval '2 minutes')",
        @[ invitationHash(makeCode(text)), challenge, work, label ]);
    return text;
  } refusal: no];
}

/// Use a sign-in's code, which only works with the secret its app kept. This is
/// PKCE: the app gave the SHA-256 of that secret when it began.
static NSDictionary *
useCode(ALNPgConnection *c, NSData *code, NSDictionary *m)
{
  NSData *verifier = VSBytes(m, 5, 64);
  NSMutableData *digest = [NSMutableData dataWithLength: 32];

  if (verifier == nil)
    return nil;
  SHA256([verifier bytes], [verifier length], [digest mutableBytes]);
  return [rows(c, @"DELETE FROM sign_in_codes WHERE hash = $1 AND challenge = $2 AND expires > now()"
                  @" RETURNING work, label", @[ invitationHash(code), VSHex(digest) ]) firstObject];
}

/// This person has just signed in with that account. An account goes with one
/// person here, and a person with one account.
static void
signedIn(ALNPgConnection *c, NSData *user, NSString *work)
{
  if (run(c, @"UPDATE users SET work = $2, signed_in = now() WHERE id = $1"
             @" AND (work IS NULL OR work = $2)"
             @" AND NOT EXISTS (SELECT 1 FROM users WHERE work = $2 AND id <> $1)",
          @[ user, work ]) != 1)
    refuse(@"linked", 409);
  note(c, @"signed-in", user, nil);
}

/* ---- People ---- */

/// `[[statement, signature], …]`, all of a person's.
static NSArray *
statementsOf(ALNPgConnection *c, NSData *user)
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSDictionary *r in rows(c, @"SELECT statement, signature FROM user_statements"
                                  @" WHERE user_id = $1 ORDER BY number", @[ user ]))
    [a addObject: @[ r[@"statement"], r[@"signature"] ]];
  return a;
}

/// Store what a check of all of a person's statements found, from `had` on.
static void
storePerson(ALNPgConnection *c, NSDictionary *person, NSArray *all, NSUInteger had)
{
  NSData *user = person[@1];
  NSArray *hashes = person[@2];

  for (NSUInteger i = had; i < [all count]; i++)
    run(c, @"INSERT INTO user_statements (user_id, number, hash, statement, signature)"
           @" VALUES ($1, $2, $3, $4, $5)",
        @[ user, @(i + 1), hashes[i], all[i][0], all[i][1] ]);
  for (NSArray *d in person[@3])
    if (run(c, @"INSERT INTO devices (id, user_id, signing) VALUES ($1, $2, $3)"
               @" ON CONFLICT (id) DO UPDATE SET id = devices.id"
               @" WHERE devices.user_id = $2", @[ d[0], user, d[1] ]) != 1)
      refuse(@"not-allowed", 409);      /* someone else's device */
  for (NSData *d in person[@4])
    {
      run(c, @"UPDATE devices SET removed = true WHERE id = $1 AND user_id = $2", @[ d, user ]);
      run(c, @"DELETE FROM sessions WHERE device = $1", @[ d ]);
    }
}

- (BOOL) join: (NSDictionary *)m refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    /* The body is only read this far for someone with an invitation. */
    NSData *code = need(m, 1, 13), *device = need(m, 3, 16), *signature = need(m, 4, 0);
    NSArray *all = needList(m, 2);

    NSString *label = [rows(c, @"DELETE FROM invitations WHERE hash = $1 AND expires > now()"
                               @" RETURNING label", @[ invitationHash(code) ]) firstObject][@"label"];
    NSString *work = nil;

    if (label == nil)
      {
        NSDictionary *account = useCode(c, code, m);

        label = account[@"label"];
        work = account[@"work"];
      }

    if (label == nil)
      refuse(@"code", 403);
    NSDictionary *person = checked(VS_PERSON, @{ @1: all });
    NSData *signing = nil;

    for (NSArray *d in person[@3])
      if ([d[0] isEqual: device])
        signing = d[1];
    if (signing == nil)
      refuse(@"not-allowed", 409);
    checked(VS_JOIN, @{ @1: serverID(c), @2: person[@1], @3: device, @4: code,
                        @5: signature, @6: signing });
    /* Someone the server knows but had lost touch with may join again. */
    run(c, @"INSERT INTO users (id, label) VALUES ($1, $2) ON CONFLICT (id) DO UPDATE"
           /* What the administrator calls them stands above what a provider does. */
           @" SET label = CASE WHEN $2 = '' OR ($3 AND users.label <> '') THEN users.label ELSE $2 END",
        @[ person[@1], label, @(work != nil) ]);
    NSArray *had = statementsOf(c, person[@1]);

    if ([had count] > [all count]
        || ![[all subarrayWithRange: NSMakeRange(0, [had count])] isEqual: had])
      refuse(@"chain", 409);
    storePerson(c, person, all, [had count]);
    if (work != nil)
      signedIn(c, person[@1], work);
    note(c, @"joined", person[@1], device);
    return @YES;
  } refusal: no] boolValue];
}

- (NSDictionary *) statementsOf: (NSData *)user after: (long long)after
                          limit: (long long)limit refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSMutableArray *a = [NSMutableArray array];

    for (NSDictionary *r in rows(c, @"SELECT statement, signature FROM user_statements"
           @" WHERE user_id = $1 AND number > $2 ORDER BY number LIMIT $3",
           @[ user, @(after), @(limit) ]))
      [a addObject: @[ r[@"statement"], r[@"signature"] ]];
    NSDictionary *end = [rows(c, @"SELECT count(*) AS n FROM user_statements WHERE user_id = $1",
                              @[ user ]) firstObject];
    NSMutableDictionary *m = [@{ @1: a, @2: end[@"n"] } mutableCopy];
    NSData *hash = after == 0 ? [NSMutableData dataWithLength: 32]
      : [rows(c, @"SELECT hash FROM user_statements WHERE user_id = $1 AND number = $2",
              @[ user, @(after) ]) firstObject][@"hash"];

    if (hash != nil)
      m[@3] = hash;
    return m;
  } refusal: no];
}

- (BOOL) addStatements: (NSArray *)statements vaultItems: (NSArray *)items
                caller: (VSCaller *)caller refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    /* One change to a person at a time. */
    rows(c, @"SELECT id FROM users WHERE id = $1 FOR UPDATE", @[ caller.user ]);
    NSArray *had = statementsOf(c, caller.user);
    NSArray *all = [had arrayByAddingObjectsFromArray: statements];
    NSDictionary *person = checked(VS_PERSON, @{ @1: all });

    if (![person[@1] isEqual: caller.user])
      refuse(@"not-allowed", 409);
    storePerson(c, person, all, [had count]);
    for (NSArray *pair in items)
      {
        if (![pair isKindOfClass: [NSArray class]] || [pair count] != 2
            || ![pair[0] isKindOfClass: [NSData class]])
          refuse(@"malformed", 400);
        NSDictionary *done = [self add: @[ pair[1] ] to: pair[0] caller: caller on: c];

        if (done[@2] != nil)
          refuse(done[@2], 409);
      }
    note(c, @"devices", caller.user, caller.device);
    announce(c, VSHex(caller.user));
    return @YES;
  } refusal: no] boolValue];
}

/* ---- Sessions ---- */

- (NSData *) challengeForDevice: (NSData *)device refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSData *challenge = VSRandom(32);

    /* A device that isn't known gets one too, so that nobody can find out. */
    run(c, @"INSERT INTO challenges (hash, device, expires)"
           @" VALUES ($1, $2, now() + interval '2 minutes')", @[ VSHash(challenge), device ]);
    return challenge;
  } refusal: no];
}

- (NSArray *) openSession: (NSDictionary *)m refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSData *device = need(m, 1, 16), *challenge = need(m, 2, 32), *signature = need(m, 3, 0);
    NSDictionary *d = [rows(c, @"SELECT d.user_id, d.signing FROM devices d"
        @" JOIN users u ON u.id = d.user_id"
        @" WHERE d.id = $1 AND NOT d.removed AND NOT u.disabled", @[ device ]) firstObject];

    /* For a device that isn't known or was removed, the same work is done with
     * somebody's key, so that the time doesn't tell which are known. */
    NSData *signing = d[@"signing"]
      ?: [rows(c, @"SELECT signing FROM devices LIMIT 1", @[]) firstObject][@"signing"];
    BOOL asked = run(c, @"DELETE FROM challenges WHERE hash = $1 AND device = $2 AND expires > now()",
                     @[ VSHash(challenge), device ]) == 1;
    BOOL signs = asked && signing != nil
      && VSCheck(VS_SESSION, @{ @1: serverID(c), @2: challenge, @3: device, @4: signature,
                                @5: signing }, NULL) != nil;

    if (d == nil || !signs)
      refuse(@"auth", 401);
    if (m[@4] != nil)
      {
        NSDictionary *account = useCode(c, need(m, 4, 13), m);

        if (account == nil)
          refuse(@"code", 403);
        signedIn(c, d[@"user_id"], account[@"work"]);
      }
    /* Only its own device learns this. */
    if ([rows(c, @"SELECT 1 FROM users u WHERE u.id = $1 AND " VSSignedIn, @[ d[@"user_id"] ]) count] == 0)
      refuse(@"sign-in", 401);
    NSData *token = VSRandom(32);

    run(c, @"INSERT INTO sessions (hash, device, expires)"
           @" VALUES ($1, $2, now() + interval '15 minutes')", @[ VSHash(token), device ]);
    run(c, @"UPDATE devices SET last_seen = now() WHERE id = $1", @[ device ]);
    return @[ token, d[@"user_id"] ];
  } refusal: no];
}

- (VSCaller *) callerForToken: (NSData *)token refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSDictionary *r = token == nil ? nil : [rows(c,
        @"SELECT s.device, d.user_id FROM sessions s JOIN devices d ON d.id = s.device"
        @" JOIN users u ON u.id = d.user_id"
        @" WHERE s.hash = $1 AND s.expires > now() AND NOT d.removed AND NOT u.disabled"
        @" AND " VSSignedIn,
        @[ VSHash(token) ]) firstObject];

    if (r == nil)
      refuse(@"auth", 401);
    VSCaller *who = [VSCaller new];

    who.device = r[@"device"];
    who.user = r[@"user_id"];
    return who;
  } refusal: no];
}

/* ---- Vaults ---- */

- (BOOL) does: (NSData *)user know: (NSData *)other refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    if ([rows(c, @"SELECT 1 FROM memberships m JOIN vault_people p ON p.vault = m.vault"
                 @" WHERE m.user_id = $1 AND p.user_id = $2 LIMIT 1", @[ user, other ]) count] == 0)
      refuse(@"not-found", 404);
    return @YES;
  } refusal: no] boolValue];
}

- (NSData *) personWithCode: (NSData *)code refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSArray *a = rows(c, @"SELECT id FROM users WHERE id >= $1 AND NOT disabled"
      @" AND substring(id FROM 1 FOR 12) = substring($1::bytea FROM 1 FOR 12)"
      @" AND get_byte(id, 12) & 240 = get_byte($1::bytea, 12)", @[ code ]);

    if ([a count] != 1)
      refuse(@"not-found", 404);
    return a[0][@"id"];
  } refusal: no];
}

static NSArray *
column(NSArray *found, NSString *name)
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSDictionary *r in found)
    [a addObject: r[name]];
  return a;
}

/// 1 the vaults someone is in, 2 the people met there and how long their lists
/// of devices are, 3 the vaults they were removed from.
- (NSDictionary *) vaultsOf: (NSData *)user refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSMutableArray *people = [NSMutableArray array];

    for (NSDictionary *r in rows(c, @"SELECT s.user_id, max(s.number) AS n FROM user_statements s"
           @" WHERE s.user_id IN (SELECT p.user_id FROM vault_people p JOIN memberships m"
           @" ON m.vault = p.vault WHERE m.user_id = $1 AND p.user_id <> $1)"
           @" GROUP BY s.user_id ORDER BY s.user_id", @[ user ]))
      [people addObject: @[ r[@"user_id"], r[@"n"] ]];
    return @{
      @1: column(rows(c, @"SELECT vault FROM memberships WHERE user_id = $1 ORDER BY vault",
                      @[ user ]), @"vault"),
      @2: people,
      @3: column(rows(c, @"SELECT p.vault FROM vault_people p WHERE p.user_id = $1 AND NOT EXISTS"
                         @" (SELECT 1 FROM memberships m WHERE m.vault = p.vault AND m.user_id = $1)"
                         @" ORDER BY p.vault", @[ user ]), @"vault"),
    };
  } refusal: no];
}

- (NSDictionary *) logOf: (NSData *)vault after: (long long)after limit: (long long)limit
                  caller: (VSCaller *)caller refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSDictionary *v = [rows(c, @"SELECT v.number, m.recovery FROM vaults v JOIN memberships m"
        @" ON m.vault = v.id WHERE v.id = $1 AND m.user_id = $2",
        @[ vault, caller.user ]) firstObject];

    /* The same answer whether it's someone else's or nobody's. */
    if (v == nil)
      refuse(@"not-found", 404);
    NSMutableArray *a = [NSMutableArray array];
    NSUInteger bytes = 0;

    for (NSDictionary *r in rows(c, @"SELECT log_hash, revision, body, signature, summary,"
           @" secrets FROM items WHERE vault = $1 AND number > $2 AND number <= $3"
           @" ORDER BY number LIMIT $4", @[ vault, @(after), v[@"number"], @(limit) ]))
      {
        NSMutableDictionary *item = [@{ @2: r[@"signature"] } mutableCopy];

        item[some(r[@"revision"]) == nil ? @5 : @1] = r[@"body"];
        /* Company recovery sees who did what, but not even sealed contents. */
        if (some(r[@"summary"]) != nil && ![v[@"recovery"] boolValue])
          {
            item[@3] = r[@"summary"];
            item[@4] = r[@"secrets"];
            bytes += [r[@"summary"] length] + [r[@"secrets"] length];
          }
        [a addObject: @[ r[@"log_hash"], item ]];
        if (bytes > mostBytes)
          break;
      }
    NSMutableDictionary *m = [@{ @1: a, @2: v[@"number"] } mutableCopy];
    NSData *hash = after == 0 ? [NSMutableData dataWithLength: 32]
      : [rows(c, @"SELECT log_hash FROM items WHERE vault = $1 AND number = $2",
              @[ vault, @(after) ]) firstObject][@"log_hash"];

    if (hash != nil)
      m[@3] = hash;
    return m;
  } refusal: no];
}

- (NSDictionary *) addItems: (NSArray *)items toVault: (NSData *)vault
                     caller: (VSCaller *)caller refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    return [self add: items to: vault caller: caller on: c];
  } refusal: no];
}

/// Check, number and store items, with the vault's row locked throughout.
- (NSDictionary *) add: (NSArray *)items to: (NSData *)vault caller: (VSCaller *)caller
                    on: (ALNPgConnection *)c
{
  NSDictionary *inspected = checked(VS_INSPECT, @{ @1: items });
  NSArray *look = inspected[@1];
  NSData *zero = [NSMutableData dataWithLength: 32];

  for (NSArray *i in look)
    if (![i[0] isEqual: vault])
      refuse(@"malformed", 400);
  /* Someone who isn't in the vault is told so after the same work whether there
   * is one or not, so that the time doesn't tell either. */
  if ([rows(c, @"SELECT 1 FROM memberships WHERE vault = $1 AND user_id = $2",
            @[ vault, caller.user ]) count] == 0 && inspected[@2] == nil)
    refuse(@"not-found", 404);
  BOOL new = run(c, @"INSERT INTO vaults (id, hash) VALUES ($1, $2) ON CONFLICT DO NOTHING",
                 @[ vault, zero ]) == 1;
  NSDictionary *v = [rows(c, @"SELECT number, hash FROM vaults WHERE id = $1 FOR UPDATE",
                          @[ vault ]) firstObject];
  NSMutableArray *members = [column(rows(c, @"SELECT user_id FROM memberships WHERE vault = $1",
                                         @[ vault ]), @"user_id") mutableCopy];
  NSMutableArray *ever = [column(rows(c, @"SELECT user_id FROM vault_people WHERE vault = $1",
                                      @[ vault ]), @"user_id") mutableCopy];

  if (new)
    {
      [members addObject: caller.user];
      [ever addObject: caller.user];
    }
  if (![members containsObject: caller.user])
    refuse(@"not-found", 404);

  /* Sending again is safe: what's already here keeps its number. */
  NSMutableDictionary *known = [NSMutableDictionary dictionary];
  NSMutableArray *hashes = [NSMutableArray array];
  NSMutableSet *numbers = [NSMutableSet set], *parents = [NSMutableSet set];

  for (NSArray *i in look)
    {
      [hashes addObject: i[1]];
      if ([i count] > 2)
        {
          [numbers addObject: i[6]];
          [parents addObjectsFromArray: i[7]];
        }
    }
  if ([hashes count] > 0)
    for (NSDictionary *r in rows(c, [NSString stringWithFormat: @"SELECT hash, number, log_hash"
           @" FROM items WHERE vault = $1 AND hash IN (%@)", literals(hashes)], @[ vault ]))
      known[r[@"hash"]] = @[ r[@"number"], r[@"log_hash"] ];
  NSMutableArray *fresh = [NSMutableArray array], *freshLook = [NSMutableArray array];

  for (NSUInteger i = 0; i < [items count]; i++)
    if (known[look[i][1]] == nil)
      {
        [fresh addObject: items[i]];
        [freshLook addObject: look[i]];
      }

  NSMutableArray *people = [NSMutableArray array], *own = [NSMutableArray array];
  NSMutableArray *chains = [NSMutableArray array], *seen = [NSMutableArray array];
  NSMutableArray *entries = [NSMutableArray array];

  for (NSData *user in ever)
    [people addObject: statementsOf(c, user)];
  for (NSDictionary *r in rows(c, @"SELECT number, body, signature FROM items WHERE vault = $1"
                                  @" AND revision IS NULL ORDER BY number", @[ vault ]))
    [own addObject: @[ r[@"number"], r[@"body"], r[@"signature"] ]];
  for (NSDictionary *r in rows(c, @"SELECT DISTINCT ON (author) author, count, hash, seen FROM items"
         @" WHERE vault = $1 AND revision IS NOT NULL ORDER BY author, count DESC", @[ vault ]))
    [chains addObject: @[ r[@"author"], r[@"count"], r[@"hash"], r[@"seen"] ]];
  for (NSNumber *n in numbers)
    for (NSDictionary *r in rows(c, @"SELECT log_hash FROM items WHERE vault = $1"
                                    @" AND number = $2", @[ vault, n ]))
      [seen addObject: @[ n, r[@"log_hash"] ]];
  if ([parents count] > 0)
    for (NSDictionary *r in rows(c, [NSString stringWithFormat: @"SELECT revision, entry"
           @" FROM items WHERE vault = $1 AND revision IN (%@)",
           literals([parents allObjects])], @[ vault ]))
      [entries addObject: @[ r[@"revision"], r[@"entry"] ]];

  NSDictionary *done = checked(VS_APPEND, @{ @1: vault, @2: people, @3: own, @4: chains,
    @5: v[@"number"], @6: v[@"hash"], @7: fresh, @8: seen, @9: entries });
  NSArray *places = done[@1];
  long long bytes = 0;

  for (NSUInteger i = 0; i < [places count]; i++)
    {
      NSDictionary *item = fresh[i];
      NSArray *l = freshLook[i], *place = places[i];
      id none = [NSNull null];
      BOOL revision = [l count] > 2;

      run(c, @"INSERT INTO items (vault, number, log_hash, hash, revision, entry, author, count,"
             @" body, signature, summary, secrets, seen)"
             @" VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)",
          @[ vault, place[0], place[1], l[1], revision ? l[2] : none, revision ? l[3] : none,
             revision ? l[4] : none, revision ? l[5] : none, item[revision ? @1 : @5], item[@2],
             item[@3] ?: none, item[@4] ?: none, place[2] ]);
      bytes += 500;
      for (NSNumber *k in @[ @1, @2, @3, @4, @5 ])
        bytes += (long long)[(NSData *)item[k] length];
      if (revision && [l[7] count] > 0)
        run(c, [NSString stringWithFormat: @"UPDATE items SET replaced = now() WHERE vault = $1"
                @" AND replaced IS NULL AND revision IN (%@)", literals(l[7])], @[ vault ]);
      known[l[1]] = @[ place[0], place[1] ];
    }
  if ([places count] > 0)
    {
      NSNumber *most = [rows(c, @"SELECT value FROM policy WHERE name = 'person-megabytes'", @[])
                         firstObject][@"value"] ?: @1024;

      if (run(c, @"UPDATE users SET stored = stored + $2 WHERE id = $1 AND stored + $2 <= $3",
              @[ caller.user, @(bytes), @([most longLongValue] * 1000000) ]) != 1)
        refuse(@"full", 507);
      run(c, @"UPDATE vaults SET number = $2, hash = $3 WHERE id = $1",
          @[ vault, [places lastObject][0], [places lastObject][1] ]);
      run(c, @"DELETE FROM memberships WHERE vault = $1", @[ vault ]);
      for (NSArray *member in done[@3])
        {
          NSData *user = member[0];

          run(c, @"INSERT INTO memberships (vault, user_id, recovery) VALUES ($1, $2, $3)",
              @[ vault, user, @([member[1] integerValue] == 1) ]);
          run(c, @"INSERT INTO vault_people (vault, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING",
              @[ vault, user ]);
          [members removeObject: user];
          announce(c, [NSString stringWithFormat: @"%@ %@ %@", VSHex(user), VSHex(vault),
                                [places lastObject][0]]);
        }
      /* Whoever is no longer in it should hear that too. */
      for (NSData *user in members)
        announce(c, VSHex(user));
    }
  else if (new)
    {
      /* Not a word on whether there is such a vault. */
      refuse(@"not-found", 404);
    }
  NSMutableArray *out = [NSMutableArray array];

  for (NSArray *l in look)
    {
      if (known[l[1]] == nil)
        break;
      [out addObject: known[l[1]]];
    }
  if (done[@2] == nil)
    return @{ @1: out };
  return @{ @1: out, @2: VSCode([done[@2] integerValue]) };
}

/* ---- Pairing ---- */

- (BOOL) offer: (NSDictionary *)m pairing: (NSData *)pairing refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    NSData *offer = need(m, 1, 0), *mac = need(m, 2, 64);

    if ([offer length] > 8192)
      refuse(@"too-large", 413);
    run(c, @"INSERT INTO pairings (id, offer, offer_mac, expires)"
           @" VALUES ($1, $2, $3, now() + interval '10 minutes')", @[ pairing, offer, mac ]);
    return @YES;
  } refusal: no] boolValue];
}

- (NSDictionary *) pairing: (NSData *)pairing refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSDictionary *r = [rows(c, @"SELECT offer, offer_mac, answer, answer_mac FROM pairings"
                               @" WHERE id = $1 AND expires > now()", @[ pairing ]) firstObject];

    if (r == nil)
      refuse(@"not-found", 404);
    NSMutableDictionary *m = [@{ @1: r[@"offer"], @2: r[@"offer_mac"] } mutableCopy];

    if (some(r[@"answer"]) != nil)
      {
        m[@3] = r[@"answer"];
        m[@4] = r[@"answer_mac"];
      }
    return m;
  } refusal: no];
}

- (BOOL) answer: (NSDictionary *)m pairing: (NSData *)pairing refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    NSData *answer = need(m, 1, 0), *mac = need(m, 2, 64);

    if ([answer length] > 8192)
      refuse(@"too-large", 413);
    if (run(c, @"UPDATE pairings SET answer = $2, answer_mac = $3"
               @" WHERE id = $1 AND answer IS NULL AND expires > now()",
            @[ pairing, answer, mac ]) != 1)
      refuse(@"not-found", 404);
    return @YES;
  } refusal: no] boolValue];
}

/* ---- Send to computer ---- */

- (NSDictionary *) startSend: (NSDictionary *)m refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    /* An X-Wing public key. Whoever sends checks it against the page's code. */
    NSData *key = need(m, 1, 1216), *send = VSRandom(16), *secret = VSRandom(32);

    run(c, @"INSERT INTO sends (id, key, page, expires)"
           @" VALUES ($1, $2, $3, now() + interval '2 minutes')", @[ send, key, VSHash(secret) ]);
    return @{ @1: send, @2: secret };
  } refusal: no];
}

- (NSDictionary *) keyOfSend: (NSData *)send refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSData *key = [rows(c, @"SELECT key FROM sends WHERE id = $1 AND expires > now()"
                           @" AND sealed IS NULL", @[ send ]) firstObject][@"key"];

    if (key == nil)
      refuse(@"not-found", 404);
    return @{ @1: key };
  } refusal: no];
}

- (BOOL) fillSend: (NSData *)send with: (NSDictionary *)m refusal: (VSRefusal **)no
{
  return [[self transaction: ^id(ALNPgConnection *c) {
    if (run(c, @"UPDATE sends SET sealed = $2 WHERE id = $1 AND expires > now() AND sealed IS NULL",
            @[ send, need(m, 1, 0) ]) != 1)
      refuse(@"not-found", 404);
    return @YES;
  } refusal: no] boolValue];
}

- (NSDictionary *) collectSend: (NSData *)send with: (NSDictionary *)m refusal: (VSRefusal **)no
{
  return [self transaction: ^id(ALNPgConnection *c) {
    NSArray *which = @[ send, VSHash(need(m, 1, 32)) ];
    NSData *sealed = some([rows(c, @"DELETE FROM sends WHERE id = $1 AND page = $2 AND expires > now()"
                                   @" AND sealed IS NOT NULL RETURNING sealed", which) firstObject][@"sealed"]);

    if (sealed != nil)
      return @{ @1: sealed };
    if ([rows(c, @"SELECT 1 FROM sends WHERE id = $1 AND page = $2 AND expires > now()", which) count] == 0)
      refuse(@"not-found", 404);
    return @{};
  } refusal: no];
}

/* ---- Limits ---- */

/// What's meant to last minutes goes when its time is up, even on a quiet
/// server. Every use checks the time as well.
- (void) sweep
{
  for (;;)
    @autoreleasepool
      {
        for (NSString *t in VSShortLived)
          [_database executeCommand: [NSString stringWithFormat: @"DELETE FROM %@ WHERE %@", t,
                                       [t isEqual: @"limits"] ? @"slot < extract(epoch FROM now())"
                                                              : @"expires < now()"]
                         parameters: @[] error: NULL];
        [NSThread sleepForTimeInterval: 30];
      }
}

- (BOOL) allow: (NSString *)what from: (NSString *)who most: (long long)most
       seconds: (long long)seconds refusal: (VSRefusal **)no
{
  long long slot = (long long)[[NSDate date] timeIntervalSince1970] / seconds;
  /* Only a hash of the address is kept, and only for this stretch of time. */
  NSString *key = [NSString stringWithFormat: @"%@ %lld %@", what, slot, who];

  return [[self transaction: ^id(ALNPgConnection *c) {
    NSData *hash = VSHash([key dataUsingEncoding: NSUTF8StringEncoding]);
    NSDictionary *r = [rows(c, @"INSERT INTO limits (key, slot, count) VALUES ($1, $2, 1)"
        @" ON CONFLICT (key, slot) DO UPDATE SET count = limits.count + 1 RETURNING count",
        @[ hash, @((slot + 1) * seconds) ]) firstObject];

    /* `slot` holds the time after which the row says nothing. */
    if ([r[@"count"] longLongValue] == 1)
      run(c, @"DELETE FROM limits WHERE slot < $1",
          @[ @((long long)[[NSDate date] timeIntervalSince1970]) ]);
    return @([r[@"count"] longLongValue]);
  } refusal: no] longLongValue] <= most ? YES : ({
    if (no != NULL)
      *no = [VSRefusal code: @"busy" status: 429];
    NO;
  });
}

@end
