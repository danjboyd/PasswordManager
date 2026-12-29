#import "VMKeeper.h"
#import <AuthenticationServices/AuthenticationServices.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <Security/Security.h>

static NSString *const group = @"group.io.github.danjboyd.Vault";
static NSString *const suggestionsOff = @"suggestions-off";

@implementation VMKeeper

+ (BOOL) isSigned
{
  static BOOL yes;
  static dispatch_once_t once;

  dispatch_once(&once, ^{
    SecTaskRef me = SecTaskCreateFromSelf(NULL);
    id groups = me == NULL ? nil : CFBridgingRelease(SecTaskCopyValueForEntitlement(me,
      CFSTR("com.apple.security.application-groups"), NULL));

    yes = [groups isKindOfClass: [NSArray class]] && [groups containsObject: group];
    if (me != NULL)
      CFRelease(me);
  });
  return yes;
}

+ (NSString *) path
{
  NSURL *shared;

#ifdef VAULT_TESTS
  if (getenv("VAULT_FILE") != NULL)
    return @(getenv("VAULT_FILE"));
#endif
  shared = [self isSigned] ? [[NSFileManager defaultManager]
    containerURLForSecurityApplicationGroupIdentifier: group] : nil;
  return shared != nil ? [[shared path] stringByAppendingPathComponent: @"Vault/Vault.db"] : [VKVault defaultPath];
}

+ (BOOL) canAsk
{
  return [self isSigned] && [[LAContext new] canEvaluatePolicy: LAPolicyDeviceOwnerAuthenticationWithBiometrics
                                                         error: NULL];
}

+ (NSMutableDictionary *) item
{
  return [@{ (id)kSecClass: (id)kSecClassGenericPassword,
             (id)kSecAttrService: @"io.github.danjboyd.Vault.held",
             (id)kSecAttrAccessGroup: group,
             (id)kSecUseDataProtectionKeychain: @YES } mutableCopy];
}

+ (BOOL) has
{
  NSMutableDictionary *q = [self item];
  LAContext *c = [LAContext new];

  if (![self isSigned])
    return NO;
  [c setInteractionNotAllowed: YES];
  q[(id)kSecUseAuthenticationContext] = c;
  return SecItemCopyMatching((__bridge CFDictionaryRef)q, NULL) != errSecItemNotFound;
}

+ (BOOL) keep: (NSMutableData *)key
{
  NSMutableDictionary *q = [self item];
  /* Only this Mac has it, and only for the fingers it knows now. */
  SecAccessControlRef only = SecAccessControlCreateWithFlags(NULL,
    kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, kSecAccessControlBiometryCurrentSet, NULL);
  BOOL ok = NO;

  if (only != NULL)
    {
      [self drop];
      q[(id)kSecAttrAccessControl] = CFBridgingRelease(only);
      q[(id)kSecValueData] = key;
      ok = SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess;
    }
  [key resetBytesInRange: NSMakeRange(0, [key length])];
  return ok;
}

+ (void) drop
{
  SecItemDelete((__bridge CFDictionaryRef)[self item]);
}

+ (void) take: (NSString *)why done: (void (^)(NSMutableData *))done
{
  NSMutableDictionary *q = [self item];
  LAContext *c = [LAContext new];

  [c setLocalizedReason: why];
  [c setLocalizedFallbackTitle: @""];    /* the passphrase is on our own screen */
  q[(id)kSecUseAuthenticationContext] = c;
  q[(id)kSecReturnData] = @YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CFTypeRef found = NULL;
    NSMutableData *key = SecItemCopyMatching((__bridge CFDictionaryRef)q, &found) == errSecSuccess
      ? [(NSData *)CFBridgingRelease(found) mutableCopy] : nil;

    dispatch_async(dispatch_get_main_queue(), ^{ done(key); });
  });
}

+ (BOOL) suggests
{
  return ![[NSUserDefaults standardUserDefaults] boolForKey: suggestionsOff];
}

+ (void) setSuggests: (BOOL)on
{
  [[NSUserDefaults standardUserDefaults] setBool: !on forKey: suggestionsOff];
}

+ (void) suggestFrom: (VKVault *)vault
{
  static NSArray *last;
  static NSUInteger list;
  static BOOL gave;
  BOOL gives;
  NSMutableArray *now = [NSMutableArray array], *all = [NSMutableArray array];

  /* It stays when the vault locks. */
  if (![self isSigned] || ![vault isUnlocked])
    return;
  gives = [self suggests] && [vault isHeld];
  if (last != nil && list == [vault listNumber] && gave == gives)
    return;
  list = [vault listNumber];
  gave = gives;
  if (gives)
    for (VKRow *r in [vault loginsToSuggest])
      {
        BOOL url = [r.site containsString: @"/"];

        ASCredentialServiceIdentifier *site = [[ASCredentialServiceIdentifier alloc] initWithIdentifier: r.site
          type: url ? ASCredentialServiceIdentifierTypeURL : ASCredentialServiceIdentifierTypeDomain];

        [now addObject: @[r.key, r.site, r.username, @(r.hasCode), @(r.hasPassword)]];
        if (r.hasPassword)
          [all addObject: [[ASPasswordCredentialIdentity alloc] initWithServiceIdentifier: site
            user: r.username recordIdentifier: r.key]];
        /* macOS offers a code only from an app that said which logins have one. */
        if (r.hasCode)
          [all addObject: [[ASOneTimeCodeCredentialIdentity alloc] initWithServiceIdentifier: site
            label: r.username recordIdentifier: r.key]];
      }
  if ([now isEqual: last])
    return;
  last = now;
  [[ASCredentialIdentityStore sharedStore] getCredentialIdentityStoreStateWithCompletion:
    ^(ASCredentialIdentityStoreState *state) {
    if ([state isEnabled])
      [[ASCredentialIdentityStore sharedStore] replaceCredentialIdentityEntries: all completion: nil];
  }];
}

@end
