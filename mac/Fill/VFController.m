/* The filling extension. It opens the app's vault only to read it. */
#import <AuthenticationServices/AuthenticationServices.h>
#import "VMChoose.h"
#import "VMKeeper.h"

@interface VFController : ASCredentialProviderViewController
@end

@implementation VFController
{
  VKVault *_vault;
  VMChoose *_choose;
}

- (void) loadView
{
  [self setView: [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 440, 420)]];
}

- (void) showFor: (NSArray<ASCredentialServiceIdentifier *> *)sites field: (VKField)field wanted: (NSString *)wanted
{
  NSMutableArray *pages = [NSMutableArray array];

  for (ASCredentialServiceIdentifier *s in sites)
    [pages addObject: [s identifier]];
  _vault = [[VKVault alloc] initWithPath: [VMKeeper path] vaultTool: @""];
  _choose = [[VMChoose alloc] initWithVault: _vault pages: pages field: field done: ^(VKEntry *e) {
    [self give: e field: field];
  }];
  [self addChildViewController: _choose];
  [[_choose view] setFrame: [[self view] bounds]];
  [[_choose view] setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
  [[self view] addSubview: [_choose view]];
  [self setPreferredContentSize: [_choose preferredContentSize]];
  if (![VMKeeper canAsk] || ![_vault takesHeldKey])
    {
      [_choose say: @"To fill passwords in, open Vault and turn on Touch ID in its settings."];
      return;
    }
  [VMKeeper take: @"fill in a password" done: ^(NSData *key) {
    if (key == nil)
      {
        [self->_choose say: @"That didn’t work. If you added a fingerprint, open Vault and type your passphrase once."];
        return;
      }
    [self->_vault openToFillWithHeldKey: key done: ^(NSError *error) {
      VKEntry *e = error == nil && wanted != nil ? [self->_vault entryForKey: wanted]  : nil;

      if (error != nil)
        [self->_choose say: [[error localizedDescription]
          stringByAppendingString: @" Open Vault once, then come back."]];
      else if (e != nil)
        [self give: e field: field];
      else
        [self->_choose show];
    }];
  }];
}

- (void) give: (VKEntry *)e field: (VKField)field
{
  NSString *code = field == VKFieldOneTimeCode ? [e codeNow: NULL] : nil;

  if (e == nil || (field == VKFieldOneTimeCode && code == nil))
    [self stop: ASExtensionErrorCodeUserCanceled];
  else if (code != nil)
    [[self extensionContext] completeOneTimeCodeRequestWithSelectedCredential:
      [ASOneTimeCodeCredential credentialWithCode: [code stringByReplacingOccurrencesOfString: @" " withString: @""]]
                                                           completionHandler: nil];
  else
    [[self extensionContext] completeRequestWithSelectedCredential:
      [ASPasswordCredential credentialWithUser: [e textForField: VKFieldUsername]
                                      password: [e textForField: VKFieldPassword]] completionHandler: nil];
  [_vault lock];
}

- (void) stop: (ASExtensionErrorCode)why
{
  [_vault lock];
  [[self extensionContext] cancelRequestWithError: [NSError errorWithDomain: ASExtensionErrorDomain
                                                                       code: why userInfo: nil]];
}

- (void) prepareCredentialListForServiceIdentifiers: (NSArray<ASCredentialServiceIdentifier *> *)sites
{
  [self showFor: sites field: VKFieldPassword wanted: nil];
}

- (void) prepareOneTimeCodeCredentialListForServiceIdentifiers: (NSArray<ASCredentialServiceIdentifier *> *)sites
{
  [self showFor: sites field: VKFieldOneTimeCode wanted: nil];
}

/* There's always a finger to check first. */
- (void) provideCredentialWithoutUserInteractionForRequest: (id<ASCredentialRequest>)request
{
  (void)request;
  [self stop: ASExtensionErrorCodeUserInteractionRequired];
}

- (void) prepareInterfaceToProvideCredentialForRequest: (id<ASCredentialRequest>)request
{
  id<ASCredentialIdentity> who = [request credentialIdentity];

  [self showFor: @[[who serviceIdentifier]] field: [request type] == ASCredentialRequestTypeOneTimeCode
    ? VKFieldOneTimeCode : VKFieldPassword wanted: [who recordIdentifier]];
}

- (void) viewDidDisappear
{
  [super viewDidDisappear];
  [_vault lock];
}

@end
