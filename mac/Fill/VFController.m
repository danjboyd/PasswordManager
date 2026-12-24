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
  NSTimer *_timer;
  BOOL _isOver;                  /* a question may still be open then */
}

- (void) loadView
{
  [self setView: [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 440, 420)]];
}

- (void) showFor: (NSArray<ASCredentialServiceIdentifier *> *)sites field: (VKField)field wanted: (NSString *)wanted
{
  NSMutableArray *pages = [NSMutableArray array];

  /* Sites only: an app's own name could be mistaken for one. */
  for (ASCredentialServiceIdentifier *s in sites)
    if ([s type] == ASCredentialServiceIdentifierTypeDomain || [s type] == ASCredentialServiceIdentifierTypeURL)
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
  [self watch];
  if (![VMKeeper canAsk] || ![_vault takesHeldKey])
    {
      [_choose say: @"To fill passwords in, open Vault and turn on Touch ID in its settings."];
      return;
    }
  [VMKeeper take: @"fill in a password" done: ^(NSMutableData *key) {
    if (self->_isOver)
      {
        [key resetBytesInRange: NSMakeRange(0, [key length])];
        return;
      }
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

/* It locks as the app does: when unused, asleep, or with the screen locked. */
- (void) watch
{
  NSNotificationCenter *w = [[NSWorkspace sharedWorkspace] notificationCenter];
  __weak VFController *me = self;

  _timer = [NSTimer scheduledTimerWithTimeInterval: 1 repeats: YES block: ^(NSTimer *t) {
    VFController *c = me;

    if (c == nil)
      [t invalidate];
    else
      [c->_vault tick];
  }];
  for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification,
                           NSWorkspaceSessionDidResignActiveNotification])
    [w addObserver: self selector: @selector(away:) name: name object: nil];
  [[NSDistributedNotificationCenter defaultCenter] addObserver: self selector: @selector(away:)
    name: @"com.apple.screenIsLocked" object: nil
    suspensionBehavior: NSNotificationSuspensionBehaviorDeliverImmediately];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(locked:)
                                               name: VKVaultDidLockNotification object: _vault];
}

- (void) away: (NSNotification *)n { (void)n; [_vault lock]; }
- (void) locked: (NSNotification *)n { (void)n; [_choose vaultLocked]; }

- (void) finish
{
  _isOver = YES;
  [_timer invalidate];
  [_vault lock];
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
  [self finish];
}

- (void) stop: (ASExtensionErrorCode)why
{
  [self finish];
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
  [self finish];
}

@end
