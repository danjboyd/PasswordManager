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
  NSString *chosen = [[[NSProcessInfo processInfo] environment] objectForKey: @"VAULT_FILE"];
  NSURL *shared;

  if ([chosen length] > 0)
    return chosen;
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

+ (void) take: (NSString *)why done: (void (^)(NSData *))done
{
  NSMutableDictionary *q = [self item];
  LAContext *c = [LAContext new];

  [c setLocalizedReason: why];
  [c setLocalizedFallbackTitle: @""];    /* the passphrase is on our own screen */
  q[(id)kSecUseAuthenticationContext] = c;
  q[(id)kSecReturnData] = @YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CFTypeRef found = NULL;
    NSData *key = SecItemCopyMatching((__bridge CFDictionaryRef)q, &found) == errSecSuccess
      ? CFBridgingRelease(found) : nil;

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
  NSMutableArray *now = [NSMutableArray array], *all = [NSMutableArray array];

  /* It stays when the vault locks. */
  if (![self isSigned] || ![vault isUnlocked] || [vault showsDeleted] || [[vault search] length] > 0)
    return;
  if ([self suggests] && [vault isHeld])
    for (VKRow *r in [vault rows])
      if (r.kind == VKKindLogin && !r.isDraft && [r.site length] > 0 && [r.username length] > 0)
        {
          BOOL url = [r.site containsString: @"/"];

          [now addObject: @[r.key, r.site, r.username]];
          [all addObject: [[ASPasswordCredentialIdentity alloc] initWithServiceIdentifier:
            [[ASCredentialServiceIdentifier alloc] initWithIdentifier: r.site type: url
              ? ASCredentialServiceIdentifierTypeURL : ASCredentialServiceIdentifierTypeDomain]
            user: r.username recordIdentifier: r.key]];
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
