/* The interface in format/SERVER.md. Each method reads a request, asks the
 * store, and replies in CBOR. */
#import "VSController.h"
#import "VSCheck.h"
#import "VSSignIn.h"
#import "ALNClientAddressInternal.h"

static VSStore *store;

/// One route.
typedef struct { const char *method, *path, *action; NSUInteger body; } Route;

static const Route routes[] = {
  { "GET", "/v1/server", "server", 0 },
  { "POST", "/v1/join", "join", 4 << 20 },
  { "POST", "/v1/session/challenge", "challenge", 1024 },
  { "POST", "/v1/session", "session", 16384 },
  { "GET", "/v1/sign-in", "signIn", 0 },
  { "GET", "/v1/sign-in/return", "signInReturn", 0 },
  { "GET", "/v1/users/:id/log", "userLog", 0 },
  { "POST", "/v1/users/:id/log", "addUserLog", 4 << 20 },
  { "GET", "/v1/people/:id/log", "person", 0 },
  { "GET", "/v1/vaults", "vaults", 0 },
  { "GET", "/v1/vaults/:id/log", "vaultLog", 0 },
  { "POST", "/v1/vaults/:id/log", "addVaultLog", 24 << 20 },
  { "GET", "/v1/notices", "notices", 0 },
  { "POST", "/v1/pairings/:id", "offer", 16384 },
  { "GET", "/v1/pairings/:id", "pairing", 0 },
  { "PUT", "/v1/pairings/:id", "answer", 16384 },
  { "GET", "/get", "page", 0 },
  { "GET", "/get/:file", "page", 0 },
  { "POST", "/v1/sends", "startSend", 2048 },
  { "GET", "/v1/sends/:id", "sendKey", 0 },
  { "PUT", "/v1/sends/:id", "fillSend", 8192 },
  { "POST", "/v1/sends/:id", "collectSend", 256 },
};

@implementation VSController
{
  VSRefusal *_no;
}

+ (void) setStore: (VSStore *)s
{
  store = s;
}

+ (void) addRoutesTo: (ALNApplication *)app
{
  for (size_t i = 0; i < sizeof routes / sizeof *routes; i++)
    {
      ALNRoute *r = [app registerRouteMethod: @(routes[i].method) path: @(routes[i].path)
                                        name: @(routes[i].action) controllerClass: self
                                      action: @(routes[i].action)];

      if (routes[i].body > 0)
        r.maxBodyBytes = routes[i].body;
    }
}

/* ---- Reading and replying ---- */

- (id) reply: (NSDictionary *)m
{
  if (m == nil)
    {
      NSString *request = VSHex(VSRandom(8));

      m = @{ @1: _no.code ?: @"internal", @2: request };
      [self setStatus: _no.status > 0 ? _no.status : 500];
    }
  [self.context.response setHeader: @"Cache-Control" value: @"no-store"];
  [self renderData: VSEncode(m) contentType: @"application/cbor"];
  return nil;
}

- (id) refuse: (NSString *)code status: (NSInteger)status
{
  _no = [VSRefusal code: code status: status];
  return [self reply: nil];
}

- (NSDictionary *) body
{
  id m = VSDecode(self.context.request.body);

  if ([m isKindOfClass: [NSDictionary class]])
    return m;
  _no = [VSRefusal code: @"malformed" status: 400];
  return nil;
}

- (NSData *) idOfLength: (NSUInteger)length
{
  NSData *d = VSUnhex([self stringParamForName: @"id"], length);

  if (d == nil)
    _no = [VSRefusal code: @"not-found" status: 404];
  return d;
}

- (long long) number: (NSString *)name or: (long long)otherwise most: (long long)most
{
  NSString *s = [self.context.request queryValueForName: name];

  if ([s length] == 0)
    return otherwise;
  return MIN(MAX([s longLongValue], 0), most);
}

- (VSCaller *) caller
{
  NSString *h = [self.context.request headerValueForName: @"authorization"];
  NSData *token = [h hasPrefix: @"Bearer "] ? VSUnhex([h substringFromIndex: 7], 32) : nil;
  VSRefusal *no = nil;
  VSCaller *who = [store callerForToken: token refusal: &no];

  _no = no;
  return who;
}

/// Things anyone may ask are limited by address, which a whole office may share.
- (BOOL) allow: (NSString *)what most: (long long)most
{
  VSRefusal *no = nil;
  NSString *address = self.context.request.effectiveRemoteAddress ?: @"";
  /* A home or a phone has a whole block of IPv6 addresses. */
  BOOL ok = [store allow: what from: ALNClientAddressRateLimitKey(address, 64) ?: address
                    most: most seconds: 600 refusal: &no];

  _no = no;
  return ok;
}

/* ---- Routes ---- */

- (id) server: (ALNContext *)ctx
{
  (void)ctx;
  VSRefusal *no = nil;
  NSDictionary *s = [store server: &no];

  _no = no;
  NSMutableDictionary *m = s == nil ? nil : [@{ @1: @1, @2: s[@"id"], @3: s[@"name"], @4: s[@"restores"],
         /* For the doctor: without it, everyone shares one limit. */
         @5: [[self.context.request headerValueForName: @"x-forwarded-for"] length] > 0 ? @1 : @0,
         @6: [s[@"sign_in"] length] > 0 ? @1 : @0 } mutableCopy];

  if ([s[@"page"] length] > 0)
    m[@7] = s[@"page"];
  return [self reply: m];
}

/* ---- Work accounts. A browser asks for these two, not an app ---- */

static NSString *const cookie = @"__Host-vault-sign-in";

- (id) toBrowser: (NSString *)where refusal: (VSRefusal *)no
{
  [self.context.response setHeader: @"Cache-Control" value: @"no-store"];
  [self.context.response setHeader: @"Referrer-Policy" value: @"no-referrer"];
  if (where != nil)
    {
      [self redirectTo: where status: 303];
      return nil;
    }
  [self setStatus: no.status > 0 ? no.status : 500];
  [self renderText: [no.code isEqual: @"busy"]
    ? @"Too many tries. Wait ten minutes, then start again in Vault."
    : [no.code isEqual: @"not-set-up"] ? @"This server doesn't use work accounts."
    : [no.code isEqual: @"unavailable"]
    ? @"Your company's sign-in can't be reached. Try again later, or tell the server's administrator."
    : @"This sign-in has ended or was started somewhere else. Start again in Vault."];
  return nil;
}

- (id) signIn: (ALNContext *)ctx
{
  (void)ctx;
  ALNRequest *q = self.context.request;
  NSData *challenge = VSUnhex([q queryValueForName: @"challenge"], 32);
  NSData *state = VSUnhex([q queryValueForName: @"state"], 16);
  long long port = [[q queryValueForName: @"port"] longLongValue];

  if (![self allow: @"sign-in" most: 100])
    return [self toBrowser: nil refusal: _no];
  if (challenge == nil || state == nil || port < 1024 || port > 65535)
    return [self toBrowser: nil refusal: [VSRefusal code: @"malformed" status: 400]];
  NSData *browser = VSRandom(32);
  VSRefusal *no = nil;
  NSString *to = [[[VSSignIn alloc] initWithStore: store]
    beginForChallenge: VSHex(challenge) state: VSHex(state) port: (NSInteger)port browser: browser
              refusal: &no];

  if (to != nil)
    [self.context.response setHeader: @"Set-Cookie" value: [NSString stringWithFormat:
      @"%@=%@; Path=/; Max-Age=300; Secure; HttpOnly; SameSite=Lax", cookie, VSHex(browser)]];
  return [self toBrowser: to refusal: no];
}

- (id) signInReturn: (ALNContext *)ctx
{
  if (![self allow: @"sign-in-return" most: 100])
    return [self toBrowser: nil refusal: _no];
  ALNRequest *q = self.context.request;
  VSRefusal *no = nil;
  NSString *to = [[[VSSignIn alloc] initWithStore: store]
    finishWithParameters: q.queryParams browser: VSUnhex(q.cookies[cookie], 32) context: ctx refusal: &no];

  return [self toBrowser: to refusal: no];
}

- (id) join: (ALNContext *)ctx
{
  (void)ctx;
  NSDictionary *m = [self allow: @"join" most: 100] ? [self body] : nil;
  VSRefusal *no = _no;
  BOOL ok = m != nil && [store join: m refusal: &no];

  _no = no;
  return [self reply: ok ? @{} : nil];
}

- (id) challenge: (ALNContext *)ctx
{
  (void)ctx;
  NSDictionary *m = [self allow: @"session" most: 600] ? [self body] : nil;
  NSData *device = VSBytes(m, 1, 16);

  if (m == nil)
    return [self reply: nil];
  if (device == nil)
    return [self refuse: @"malformed" status: 400];
  VSRefusal *no = nil;
  NSData *challenge = [store challengeForDevice: device refusal: &no];

  _no = no;
  return [self reply: challenge == nil ? nil : @{ @1: challenge }];
}

- (id) session: (ALNContext *)ctx
{
  (void)ctx;
  NSDictionary *m = [self body];
  VSRefusal *no = _no;
  NSArray *got = m == nil ? nil : [store openSession: m refusal: &no];

  _no = no;
  return [self reply: got == nil ? nil : @{ @1: got[0], @2: @900, @3: got[1] }];
}

- (id) userLog: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *user = who == nil ? nil : [self idOfLength: 32];

  if (user == nil)
    return [self reply: nil];
  VSRefusal *no = nil;

  if (![user isEqual: who.user] && ![store does: who.user know: user refusal: &no])
    {
      _no = no;
      return [self reply: nil];
    }
  NSDictionary *m = [store statementsOf: user after: [self number: @"after" or: 0 most: INT64_MAX]
                                  limit: [self number: @"limit" or: 1000 most: 1000]
                                refusal: &no];

  _no = no;
  return [self reply: m];
}

- (id) addUserLog: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *user = who == nil ? nil : [self idOfLength: 32];
  NSDictionary *m = user == nil ? nil : [self body];

  if (m == nil)
    return [self reply: nil];
  if (![user isEqual: who.user])
    return [self refuse: @"not-found" status: 404];
  NSArray *statements = VSList(m, 1), *items = VSList(m, 2);

  if (statements == nil || items == nil)
    return [self refuse: @"malformed" status: 400];
  VSRefusal *no = nil;
  BOOL ok = [store addStatements: statements vaultItems: items caller: who refusal: &no];

  _no = no;
  return [self reply: ok ? @{} : nil];
}

- (id) vaults: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  VSRefusal *no = _no;
  NSDictionary *m = who == nil ? nil : [store vaultsOf: who.user refusal: &no];

  _no = no;
  return [self reply: m];
}

/// The list of devices of whoever has this code, for sharing a vault with them.
- (id) person: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *code = who == nil ? nil : [self idOfLength: 13];

  if (code == nil)
    return [self reply: nil];
  VSRefusal *no = nil;
  NSData *user = [store allow: @"person" from: VSHex(who.user) most: 200 seconds: 600 refusal: &no]
    ? [store personWithCode: code refusal: &no] : nil;
  NSDictionary *m = user == nil ? nil
    : [store statementsOf: user after: [self number: @"after" or: 0 most: INT64_MAX]
                    limit: [self number: @"limit" or: 1000 most: 1000] refusal: &no];

  _no = no;
  return [self reply: m];
}

- (id) vaultLog: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *vault = who == nil ? nil : [self idOfLength: 16];
  VSRefusal *no = _no;
  NSDictionary *m = vault == nil ? nil
    : [store logOf: vault after: [self number: @"after" or: 0 most: INT64_MAX]
             limit: [self number: @"limit" or: 100 most: 100] caller: who refusal: &no];

  _no = no;
  return [self reply: m];
}

- (id) addVaultLog: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *vault = who == nil ? nil : [self idOfLength: 16];
  NSDictionary *m = vault == nil ? nil : [self body];

  if (m == nil)
    return [self reply: nil];
  NSArray *items = VSList(m, 1);

  if ([items count] == 0)
    return [self refuse: @"malformed" status: 400];
  VSRefusal *no = nil;
  NSDictionary *done = [store addItems: items toVault: vault caller: who refusal: &no];

  _no = no;
  return [self reply: done];
}

/// Stays open, and says when something has changed.
- (id) notices: (ALNContext *)ctx
{
  VSCaller *who = [self caller];

  if (who == nil)
    return [self reply: nil];
  NSString *user = VSHex(who.user);

  ctx.stash[ALNContextAuthSubjectStashKey]
    = [NSString stringWithFormat: @"%@ %@", user, VSHex(who.device)];
  if (![self renderSSEStream: user afterSequence: @0 limit: 1 replayWindow: 1 error: NULL])
    return [self refuse: @"unavailable" status: 503];
  return nil;
}

- (id) offer: (ALNContext *)ctx
{
  (void)ctx;
  NSData *pairing = [self allow: @"pair" most: 20] ? [self idOfLength: 16] : nil;
  NSDictionary *m = pairing == nil ? nil : [self body];
  VSRefusal *no = _no;
  BOOL ok = m != nil && [store offer: m pairing: pairing refusal: &no];

  _no = no;
  return [self reply: ok ? @{} : nil];
}

- (id) pairing: (ALNContext *)ctx
{
  (void)ctx;
  NSData *pairing = [self allow: @"look" most: 1200] ? [self idOfLength: 16] : nil;
  VSRefusal *no = _no;
  NSDictionary *m = pairing == nil ? nil : [store pairing: pairing refusal: &no];

  _no = no;
  return [self reply: m];
}

- (id) answer: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *pairing = who == nil ? nil : [self idOfLength: 16];
  NSDictionary *m = pairing == nil ? nil : [self body];
  VSRefusal *no = _no;
  BOOL ok = m != nil && [store answer: m pairing: pairing refusal: &no];

  _no = no;
  return [self reply: ok ? @{} : nil];
}

/* ---- Send to computer ---- */

/// The page and its parts, read once. Only these names exist.
static NSDictionary<NSString *, NSArray *> *
pageFiles(void)
{
  static NSDictionary *files;
  static dispatch_once_t once;

  dispatch_once(&once, ^{
    NSString *root = [[NSProcessInfo processInfo] environment][@"ARLEN_APP_ROOT"] ?: @".";
    NSDictionary *types = @{ @"page.html": @"text/html; charset=utf-8", @"page.css": @"text/css; charset=utf-8",
      @"page.js": @"text/javascript; charset=utf-8", @"page.wasm": @"application/wasm",
      @"regular.ttf": @"font/ttf", @"medium.ttf": @"font/ttf" };
    NSMutableDictionary *m = [NSMutableDictionary dictionary];

    for (NSString *name in types)
      {
        NSData *d = [NSData dataWithContentsOfFile:
          [[root stringByAppendingPathComponent: @"get"] stringByAppendingPathComponent: name]];

        if (d != nil)
          m[name] = @[ d, types[name] ];
      }
    /* All of it or none: half a page would only confuse. */
    files = [m count] == [types count] ? m : @{};
  });
  return files;
}

- (id) page: (ALNContext *)ctx
{
  (void)ctx;
  NSString *name = [self stringParamForName: @"file"];
  NSArray *file = pageFiles()[[name length] == 0 ? @"page.html" : name];
  ALNResponse *r = self.context.response;

  if (file == nil)
    return [self refuse: @"not-found" status: 404];
  [r setHeader: @"Cache-Control" value: @"no-store"];
  [r setHeader: @"Referrer-Policy" value: @"no-referrer"];
  [r setHeader: @"X-Content-Type-Options" value: @"nosniff"];
  [r setHeader: @"Cross-Origin-Opener-Policy" value: @"same-origin"];
  [r setHeader: @"Content-Security-Policy" value:
    @"default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; font-src 'self';"
    @" connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"];
  [self renderData: file[0] contentType: file[1]];
  return nil;
}

/* The page isn't anyone's device, so it needs no session. Whoever sends does. */

- (id) startSend: (ALNContext *)ctx
{
  (void)ctx;
  NSDictionary *m = [self allow: @"send" most: 30] ? [self body] : nil;
  VSRefusal *no = _no;
  NSDictionary *made = m == nil ? nil : [store startSend: m refusal: &no];

  _no = no;
  return [self reply: made];
}

- (id) collectSend: (ALNContext *)ctx
{
  (void)ctx;
  NSData *send = [self idOfLength: 16];
  NSDictionary *m = send == nil ? nil : [self body];
  VSRefusal *no = _no;
  NSDictionary *sent = m == nil ? nil : [store collectSend: send with: m refusal: &no];

  _no = no;
  /* A page asks every second, and an office may share an address. So only
   * wrong guesses count. */
  if (sent == nil && [self allow: @"collect" most: 100])
    _no = no;
  return [self reply: sent];
}

- (id) sendKey: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *send = who == nil ? nil : [self idOfLength: 16];
  VSRefusal *no = _no;
  NSDictionary *m = send == nil ? nil : [store keyOfSend: send refusal: &no];

  _no = no;
  return [self reply: m];
}

- (id) fillSend: (ALNContext *)ctx
{
  (void)ctx;
  VSCaller *who = [self caller];
  NSData *send = who == nil ? nil : [self idOfLength: 16];
  NSDictionary *m = send == nil ? nil : [self body];
  VSRefusal *no = _no;
  BOOL ok = m != nil && [store fillSend: send with: m refusal: &no];

  _no = no;
  return [self reply: ok ? @{} : nil];
}

@end
