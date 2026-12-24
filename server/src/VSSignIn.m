#import "VSSignIn.h"
#import "VSCheck.h"
#import "ALNAuthModuleOIDC.h"

NSString *const VSSignInSecret = @"VAULTSERVER_SIGN_IN_SECRET";

@interface VSSignIn () <ALNAuthProviderSessionResolver>
@end

@implementation VSSignIn
{
  VSStore *_store;
}

- (instancetype) initWithStore: (VSStore *)store
{
  if ((self = [super init]))
    _store = store;
  return self;
}

/* ---- Settings ---- */

static NSString *
json(NSDictionary *m)
{
  NSData *d = [NSJSONSerialization dataWithJSONObject: m options: 0 error: NULL];

  return d == nil ? nil : [[NSString alloc] initWithData: d encoding: NSUTF8StringEncoding];
}

static NSDictionary *
unjson(NSString *s)
{
  NSData *d = [s dataUsingEncoding: NSUTF8StringEncoding];
  id m = [d length] == 0 ? nil : [NSJSONSerialization JSONObjectWithData: d options: 0 error: NULL];

  return [m isKindOfClass: [NSDictionary class]] ? m : nil;
}

+ (NSString *) returnAddress: (NSString *)address
{
  return [address stringByAppendingString: @"/v1/sign-in/return"];
}

/// A provider made from settings, or nil and why not.
static ALNAuthModuleOIDC *
provider(NSDictionary *settings, NSString *address, id<ALNAuthProviderSessionResolver> resolver, NSError **e)
{
  NSMutableDictionary *m = [settings mutableCopy];
  BOOL secret = [[[NSProcessInfo processInfo] environment][VSSignInSecret] length] > 0;

  m[@"redirectURI"] = [VSSignIn returnAddress: address];
  m[@"tokenEndpointAuthMethod"] = secret ? @"client_secret_post" : @"none";
  if (secret)
    m[@"clientSecretEnvironmentKey"] = VSSignInSecret;
  return [[ALNAuthModuleOIDC alloc] initWithIdentifier: @"work" configuration: m
                                              resolver: resolver transport: nil error: e];
}

static NSString *
settings(NSMutableDictionary *m, NSString **problem)
{
  NSError *e = nil;

  m[@"discoveryURL"] = [m[@"issuer"] stringByAppendingString: @"/.well-known/openid-configuration"];
  if (provider(m, @"https://vault.example", [VSSignIn new], &e) == nil)
    {
      *problem = [e localizedDescription] ?: @"those settings can't be used";
      return nil;
    }
  return json(m);
}

+ (NSString *) settingsForIssuer: (NSString *)issuer client: (NSString *)client
                         domains: (NSArray<NSString *> *)domains problem: (NSString **)problem
{
  NSMutableDictionary *m = [@{ @"issuer": issuer, @"clientID": client } mutableCopy];
  NSString *host = [[[NSURL URLWithString: issuer] host] lowercaseString];

  if ([domains count] > 0)
    m[@"admission"] = @{ @"allowedDomains": domains, @"requireVerifiedEmail": @YES };
  if ([host isEqual: @"accounts.google.com"])
    {
      /* Anyone in the world can have an account there. */
      if ([domains count] == 0)
        {
          *problem = @"give your company's domain too, or anyone with a Google account could join";
          return nil;
        }
      m[@"admission"] = @{ @"allowedDomains": domains, @"requireVerifiedEmail": @YES,
                           @"requireHostedDomain": @YES };
      m[@"endpointAllowedHosts"] = @[ host, @"oauth2.googleapis.com" ];
      m[@"jwksAllowedHosts"] = @[ @"www.googleapis.com" ];
    }
  else if ([host hasSuffix: @"microsoftonline.com"])
    {
      *problem = @"for Microsoft, use: vaultserver sign-in entra TENANT CLIENT";
      return nil;
    }
  return settings(m, problem);
}

+ (NSString *) settingsForTenant: (NSString *)tenant client: (NSString *)client
                         problem: (NSString **)problem
{
  /* Not `common` or a name: only this can be compared with what comes back. */
  if ([[NSUUID alloc] initWithUUIDString: tenant] == nil)
    {
      *problem = @"the tenant is an ID such as 01234567-89ab-cdef-0123-456789abcdef";
      return nil;
    }
  tenant = [tenant lowercaseString];
  return settings([@{
    @"issuer": [NSString stringWithFormat: @"https://login.microsoftonline.com/%@/v2.0", tenant],
    @"clientID": client, @"subjectClaim": @"oid", @"tenantClaim": @"tid",
    @"allowedTenants": @[ tenant ] } mutableCopy], problem);
}

- (ALNAuthModuleOIDC *) provider: (NSError **)e
{
  NSDictionary *own = [_store signInSettings];
  NSDictionary *m = unjson(own[@"sign_in"]);

  return m == nil ? nil : provider(m, own[@"address"], self, e);
}

- (NSString *) problem
{
  NSError *e = nil;
  ALNAuthModuleOIDC *p = [self provider: &e];

  if (p != nil && [p beginLoginWithError: &e] != nil)
    return nil;
  return [e localizedDescription] ?: @"it isn't set up";
}

/* ---- Signing in ---- */

/// Only what makes this one attempt work is kept, for as long as it may take.
- (NSString *) beginForChallenge: (NSString *)challenge state: (NSString *)state
                            port: (NSInteger)port browser: (NSData *)browser
                         refusal: (VSRefusal **)no
{
  NSError *e = nil;
  ALNAuthModuleOIDC *p = [self provider: &e];

  if (p == nil)
    {
      if (e != nil)
        NSLog(@"sign-in: the settings can't be used");
      *no = [VSRefusal code: @"not-set-up" status: 503];
      return nil;
    }
  NSMutableDictionary *flow = [[p beginLoginWithError: &e] mutableCopy];
  NSString *to = flow[@"authorizationURL"];

  if ([to length] == 0)
    {
      NSLog(@"sign-in: the provider can't be reached");
      *no = [VSRefusal code: @"unavailable" status: 503];
      return nil;
    }
  NSMutableDictionary *kept = [NSMutableDictionary dictionary];

  for (NSString *k in @[ @"state", @"nonce", @"codeVerifier", @"redirectURI", @"provider", @"issuedAt" ])
    kept[k] = flow[k];
  if (![_store keepSignIn: json(kept) state: flow[@"state"] browser: browser challenge: challenge
                 appState: state port: port refusal: no])
    return nil;
  return to;
}

/// What the administrator sees in a terminal. The person may have chosen it, so
/// it's one line with nothing in it that a terminal would obey, and an address
/// only counts if the provider checked it.
static NSString *
labelFrom(NSDictionary *claims)
{
  id verified = claims[@"email_verified"];
  BOOL sure = [verified respondsToSelector: @selector(boolValue)] && [verified boolValue];
  id label = (sure ? claims[@"email"] : nil) ?: claims[@"preferred_username"] ?: claims[@"name"];

  if (![label isKindOfClass: [NSString class]] || [label length] > 200)
    return @"";
  /* This set has invisible characters too, such as those that turn text around. */
  label = [[label componentsSeparatedByCharactersInSet: [NSCharacterSet controlCharacterSet]]
            componentsJoinedByString: @""];
  label = [[label componentsSeparatedByCharactersInSet: [NSCharacterSet newlineCharacterSet]]
            componentsJoinedByString: @" "];
  return [label stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceCharacterSet]];
}

- (NSString *) finishWithParameters: (NSDictionary *)parameters browser: (NSData *)browser
                            context: (ALNContext *)context refusal: (VSRefusal **)no
{
  id state = parameters[@"state"];
  NSDictionary *row = ![state isKindOfClass: [NSString class]] || browser == nil ? nil
    : [_store takeSignInWithState: state browser: browser refusal: no];

  if (row == nil)
    {
      if (*no == nil)
        *no = [VSRefusal code: @"not-found" status: 404];
      return nil;
    }
  NSString *back = [NSString stringWithFormat: @"http://127.0.0.1:%@/?state=%@&", row[@"port"],
                             row[@"app_state"]];
  NSError *e = nil;
  NSDictionary *done = [[self provider: &e] completeLoginWithParameters: parameters
                          callbackState: unjson(row[@"flow"]) context: context error: &e];
  NSDictionary *who = done[@"normalizedIdentity"];
  NSString *subject = who[@"provider_subject"];

  if ([subject length] == 0)
    {
      NSString *why = [e userInfo][ALNAuthModuleOIDCFailureCodeKey] ?: @"rejected";

      /* A code of Arlen's own, never what the provider wrote. */
      NSLog(@"sign-in: %@", why);
      return [back stringByAppendingFormat: @"error=%@", why];
    }
  NSDictionary *claims = who[@"claims"];
  NSString *code = [_store codeForWork: [NSString stringWithFormat: @"%@ %@", claims[@"iss"], subject]
    label: labelFrom(claims)
    challenge: row[@"challenge"] refusal: no];

  return code == nil ? nil : [back stringByAppendingFormat: @"code=%@", code];
}

/// Who may come in was decided by the settings. Whose vault it is, the device
/// says when it joins. Nothing here is a session in a browser.
- (NSDictionary *) resolveSessionDescriptorForNormalizedIdentity: (NSDictionary *)identity
                                           providerConfiguration: (NSDictionary *)configuration
                                                           error: (NSError **)error
{
  (void)configuration, (void)error;
  return @{ @"subject": identity[@"provider_subject"] };
}

@end
