/* One server of a vault: syncing with it, and this person's computers there. */
#import "VKPrivate.h"

@implementation VKServer
{
  __weak VKVault *_vault;
  VaultID _place;
  NSString *_name;
  VKSync *_sync;
  NSUInteger _unsent;
  BOOL _confirming;           /* sending back what a restored server lost */
}

- (instancetype) initWithVault: (VKVault *)vault place: (VaultPlace)p
{
  if ((self = [super init]) != nil)
    {
      _vault = vault;
      _place = p.id;
      _key = VKKeyOf(p.id);
      _isMain = p.is_main;
      _isElsewhere = p.is_elsewhere;
      (void)[self read: p];
      _state = _address != nil ? VKSyncStarting : VKSyncNone;
    }
  return self;
}

- (BOOL) read: (VaultPlace)p
{
  NSString *before = [NSString stringWithFormat: @"%@ %@ %@", _name, _address, _problem];

  _name = VKText(p.name);
  _address = p.address.length > 0 ? VKText(p.address) : nil;
  if (p.problem.length > 0)
    {
      _state = VKSyncStopped;
      _problem = [NSString stringWithFormat: @"The file for “%@” on this " VK_HERE @" doesn’t open."
        @" Put it back from a backup of this " VK_HERE @", or remove it here and connect again.",
        _name];
    }
  else if (_problem == nil)
    _problem = @"";
  return ![before isEqual: [NSString stringWithFormat: @"%@ %@ %@", _name, _address, _problem]];
}

- (VaultID) place
{
  return _place;
}

- (BOOL) hasName
{
  return [_name length] > 0;
}

- (NSString *) title
{
  if ([self hasName])
    return _name;
  return _address == nil ? @"This " VK_HERE : [[NSURL URLWithString: _address] host] ?: _address;
}

- (void) start
{
  __weak VKServer *me = self;

  if (_sync == nil && !_isElsewhere)
    _sync = [[VKSync alloc] initWithSession: [_vault session] place: _place
                                     report: ^(VKSynced *r) { [me synced: r]; }];
}

- (void) stop
{
  [_sync stop];
  _sync = nil;
}

- (void) dealloc
{
  [_sync stop];
}

- (void) wake
{
  [_sync wake];
}

- (void) connected
{
  [self readAddress];
  _state = VKSyncStarting;
}

- (void) synced: (VKSynced *)r
{
  VKSyncState before = _state;
  NSString *problem = @"";
  size_t unsent = 0, waited = _unsent;
  VKVault *vault = _vault;
  NSString *people = [vault peopleShown];
  BOOL strange = r.status == VAULT_OFFLINE && [r.reason rangeOfString: @"another certificate"].length > 0;
  BOOL turned = strange != _isStrange;

  _isStrange = strange;
  switch (r.status)
    {
      case VAULT_OK:
        _state = VKSyncDone;
        break;
      case VAULT_NO_SERVER:
        _state = VKSyncNone;
        break;
      case VAULT_OFFLINE:
        _state = VKSyncWaiting;
        break;
      case VAULT_RESTORED:
        _state = VKSyncRestored;
        problem = [NSString stringWithFormat: @"The server has %llu fewer changes than before."
          @" That’s right if its administrator put back a backup. Ask them. Then send back"
          @" what it lost from here. If nobody did that, don’t: something is wrong with"
          @" the server.", (unsigned long long)r.missing];
        break;
      case VAULT_REFUSED:
        _state = [r.reason isEqual: @"auth"] ? VKSyncStopped
          : [r.reason isEqual: @"sign-in"] ? VKSyncSignIn : VKSyncWaiting;
        if (_state == VKSyncSignIn)
          problem = @"Sign in at work again to keep syncing. Your passwords here still open.";
        if (_state == VKSyncStopped)
          problem = @"The server no longer lets this " VK_HERE @" in. Either it was removed from"
            @" your list of computers, or the server’s administrator turned your account"
            @" off. Your passwords are still here.";
        break;
      case VAULT_REMOVED:
        _state = VKSyncStopped;
        problem = @"This " VK_HERE @" was removed from your list of computers, so it gets no more"
          @" changes. What it already has is still here.";
        break;
      case VAULT_BAD_SERVER:
        _state = VKSyncStopped;
        problem = @"The server sent something that doesn’t check out, so nothing from it was"
          @" kept. Tell its administrator. Your passwords here are fine.";
        break;
      default:
        _state = VKSyncStopped;
        problem = VKWords(r.status);
        break;
    }
  if ([vault session] != NULL && vault_unsent([vault session], &_place, &unsent) == VAULT_OK)
    _unsent = unsent;
  if (r.fetched > 0)
    [vault reload];
  else
    {
      [vault readVaults];
      /* A vault's name is in its rows too. */
      if (![people isEqual: [vault peopleShown]])
        [vault reload];
    }
  if (_confirming && r.status == VAULT_OK)
    {
      _confirming = NO;
      [vault say: [NSString stringWithFormat: r.sent == 1
        ? @"The server was put back. %lu change was sent again."
        : @"The server was put back. %lu changes were sent again.", (unsigned long)r.sent]];
    }
  if (r.fetched > 0 || r.sent > 0 || before != _state || turned || waited != _unsent
      || ![people isEqual: [vault peopleShown]]
      || ![problem isEqual: _problem])
    {
      _problem = problem;
      [vault changed];
    }
}

- (void) readAddress
{
  VaultText *t = NULL;

  _address = vault_server_address([_vault session], &_place, &t) == VAULT_OK ? VKText(vault_text_bytes(t)) : nil;
  vault_text_free(t);
}

- (NSString *) stateText
{
  switch (_state)
    {
      case VKSyncNone: return @"On this " VK_HERE @" only";
      case VKSyncStarting: return @"Connecting…";
      case VKSyncDone: return @"Synced";
      case VKSyncWaiting:
        if (_unsent == 0)
          return @"Offline";
        return [NSString stringWithFormat: _unsent == 1 ? @"Offline, %lu change waiting"
          : @"Offline, %lu changes waiting", (unsigned long)_unsent];
      case VKSyncStopped: return @"Syncing has stopped";
      case VKSyncRestored: return @"The server was put back";
      case VKSyncSignIn: return @"Sign in at work again";
    }
  return @"";
}

- (NSString *) strangeText
{
  return @"What answers at this address has another certificate than your server had, so nothing"
    @" is sent. On someone else’s network that’s no surprise. If your server is on a new machine"
    @" now, compare the certificate to go on.";
}

- (NSString *) publicText
{
  return @"Your server had a certificate of its own. What answers now has a public one. That’s fine if"
    @" whoever runs the server told you so. If not, someone may be in between, such as the network"
    @" you’re on: don’t go on, and ask them.";
}

- (void) trust: (NSString *)fingerprint done: (VKDone)done
{
  [self trust: fingerprint public: NO done: done];
}

- (void) trustPublic: (VKDone)done
{
  [self trust: @"" public: YES done: done];
}

- (void) trust: (NSString *)fingerprint public: (BOOL)agreed done: (VKDone)done
{
  NSString *pin = [fingerprint copy];

  [self ask: ^(VaultServer *server) {
    return vault_server_moved(server, [pin UTF8String], agreed);
  } done: ^(NSError *error) {
    if (error == nil)
      [self connected];
    done(error);
  }];
}

- (void) syncNow
{
  [_sync wake];
}

- (void) confirmRestored
{
  if (_state != VKSyncRestored)
    return;
  _confirming = YES;
  [_sync wakeConfirmed];
}

- (void) ask: (VKJob)job done: (VKDone)done
{
  if ([_vault session] == NULL || _sync == nil)
    {
      done(VKServerError(VAULT_LOCKED, @""));
      return;
    }
  [_vault began];
  [_sync run: job done: ^(VaultStatus s, NSString *reason) {
    [self->_vault ended];
    done(VKServerError(s, reason));
    [self->_vault changed];
  }];
  [_vault changed];
}

- (void) joinWithInvitation: (NSString *)invitation done: (VKDone)done
{
  NSString *typed = [invitation copy];

  [self ask: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) { return vault_server_join(server, b); });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_BAD_ARGUMENT)
      error = [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT userInfo:
        @{NSLocalizedDescriptionKey: @"That isn’t an invitation. Paste all of it: it starts"
          @" with https:// and has a # in it."}];
    if (error == nil)
      {
        [self connected];
      }
    done(error);
  }];
}

- (void) reconnectTo: (NSString *)address fingerprint: (NSString *)print
        recoveryCode: (NSString *)code done: (VKDone)done
{
  NSString *at = [address copy], *pin = [print copy], *typed = [code copy];

  [self ask: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) {
      VaultSynced s;

      return vault_server_reconnect(server, [at UTF8String], [pin UTF8String], b, false, &s);
    });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_WRONG_KEY)
      error = [NSError errorWithDomain: VKErrorDomain code: VAULT_WRONG_KEY userInfo:
        @{NSLocalizedDescriptionKey: @"That isn’t this vault’s recovery code."}];
    if (error == nil)
      {
        [self connected];
      }
    done(error);
  }];
}

/* ---- Company recovery ---- */

/* As -ask:done:, with the words for a refusal that go with this. */
- (void) askCompany: (VKJob)job badCode: (NSString *)badCode done: (VKDone)done
{
  __block NSString *why = @"";

  [self ask: ^(VaultServer *server) {
    VaultStatus s = job(server);
    VaultText *t = NULL;

    if (s == VAULT_REFUSED && vault_server_reason(server, &t) == VAULT_OK)
      why = VKText(vault_text_bytes(t));
    vault_text_free(t);
    return s;
  } done: ^(NSError *error) {
    if (error != nil && [why isEqual: @"other-server"])
      error = VKSaying(VAULT_REFUSED, @"That invitation is for another server.");
    else if (error != nil && [why isEqual: @"pieces"])
      error = VKSaying(VAULT_REFUSED, @"There can be from 2 to 16 pieces.");
    else if (error != nil && [why isEqual: @"not-found"])
      error = VKSaying(VAULT_REFUSED, @"Nobody on this server has that code. Check it with them.");
    else if (error != nil && [why isEqual: @"code"])
      error = VKSaying(VAULT_REFUSED, badCode);
    else if (error != nil && [why isEqual: @"role"])
      error = VKSaying(VAULT_REFUSED, @"That’s the code on the pieces. Ask the person for their own.");
    done(error);
  }];
}

- (void) startCompanyWithInvitation: (NSString *)invitation pieces: (NSInteger)n
                               done: (void (^)(VKCompany *, NSError *))done
{
  NSString *typed = [invitation copy];
  /* The job makes the object that owns it, so that it's wiped even if the vault
   * locks and nobody comes for it. */
  __block VKCompany *made = nil;

  [self askCompany: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) {
      VaultCompany *c = NULL;
      VaultStatus s = vault_company_start(server, b, (uint32_t)MAX(n, 0), &c);

      if (c != NULL)
        made = [[VKCompany alloc] initWithCompany: c];
      return s;
    });
  } badCode: @"That invitation has been used or has expired. Ask for a new one." done: ^(NSError *error) {
    if ([error code] == VAULT_BAD_ARGUMENT)
      error = VKSaying(VAULT_BAD_ARGUMENT, @"That isn’t an invitation. Paste all of it: it starts"
        @" with https:// and has a # in it.");
    done(error == nil ? made : nil, error);
  }];
}

- (void) openCompanyWithCode: (NSString *)code piece: (NSString *)first piece: (NSString *)second
                        done: (void (^)(VKCompany *, NSError *))done
{
  NSString *typed = [code copy], *one = [first copy], *two = [second copy];
  /* The job makes the object that owns it, so that it's wiped even if the vault
   * locks and nobody comes for it. */
  __block VKCompany *made = nil;

  for (NSString *p in @[one, two])
    if (![VKCompany isPiece: p])
      {
        done(nil, VKSaying(VAULT_BAD_ARGUMENT, p == one
          ? @"The first piece isn’t whole. Check it for a mistake."
          : @"The second piece isn’t whole. Check it for a mistake."));
        return;
      }
  [self askCompany: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes c) {
      return VKWithBytes(one, ^(VaultBytes a) {
        return VKWithBytes(two, ^(VaultBytes b) {
          VaultCompany *whole = NULL;
          VaultStatus s = vault_company_open(server, c, a, b, &whole);

          if (whole != NULL)
            made = [[VKCompany alloc] initWithCompany: whole];
          return s;
        });
      });
    });
  } badCode: @"The code on the pieces isn’t whole. It has 20 letters and numbers." done: ^(NSError *error) {
    if ([error code] == VAULT_WRONG_KEY)
      error = VKSaying(VAULT_WRONG_KEY, @"Those pieces don’t belong together, or to that code."
        @" It takes two different ones.");
    done(error == nil ? made : nil, error);
  }];
}

- (void) company: (VKCompany *)company letPerson: (NSString *)code
      intoVaults: (NSArray *)vaults done: (VKDone)done
{
  NSString *typed = [code copy];
  NSArray *keys = [vaults valueForKey: @"key"];

  [self askCompany: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) {
      for (NSString *k in keys)
        {
          VaultID to = VKIDOf(k);
          VaultStatus s = vault_company_let_in(server, [company company], &to, b);

          /* Being in one already is no reason to be kept out of the next. */
          if (s != VAULT_OK && s != VAULT_EXISTS)
            return s;
        }
      return VAULT_OK;
    });
  } badCode: @"That isn’t a whole code. It has 20 letters and numbers." done: done];
}

- (NSArray *) devices
{
  VaultDevices *all = NULL;
  NSMutableArray *a = [NSMutableArray array];

  if ([_vault session] == NULL || [_vault isWorking]
      || vault_devices([_vault session], &_place, &all) != VAULT_OK)
    return a;
  for (size_t i = 0; i < vault_devices_count(all); i++)
    {
      VaultDevice d;
      VKDevice *k = [VKDevice new];

      if (vault_devices_row(all, i, &d) != VAULT_OK)
        continue;
      k.key = VKKeyOf(d.id);
      k.name = VKText(d.name);
      k.isThis = d.is_this;
      k.isRecoveryCode = d.is_recovery_code;
      NSMutableArray *names = [NSMutableArray array];

      for (size_t j = 0; j < vault_devices_count(all); j++)
        {
          VaultDevice o;

          if (vault_devices_let_in(all, i, j) && vault_devices_row(all, j, &o) == VAULT_OK)
            [names addObject: VKText(o.name)];
        }
      k.letIn = names;
      [a addObject: k];
    }
  vault_devices_free(all);
  [a sortUsingComparator: ^NSComparisonResult(VKDevice *x, VKDevice *y) {
    if (x.isThis != y.isThis)
      return x.isThis ? NSOrderedAscending : NSOrderedDescending;
    if (x.isRecoveryCode != y.isRecoveryCode)
      return y.isRecoveryCode ? NSOrderedAscending : NSOrderedDescending;
    NSComparisonResult r = [x.name caseInsensitiveCompare: y.name];
    return r != NSOrderedSame ? r : [x.key compare: y.key];
  }];
  return a;
}

- (void) removeDevice: (NSString *)key done: (VKDone)done
{
  VaultID i = VKIDOf(key);

  [self ask: ^(VaultServer *server) {
    return vault_server_remove_device(server, &i);
  } done: done];
}

- (void) findComputerWithCode: (NSString *)code done: (void (^)(VKAsking *, NSError *))done
{
  NSString *typed = [code copy];
  __block VaultAsking *a = NULL;

  [self ask: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) { return vault_server_asking(server, b, &a); });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_WRONG_KEY || [error code] == VAULT_BAD_ARGUMENT)
      error = [NSError errorWithDomain: VKErrorDomain code: [error code] userInfo:
        @{NSLocalizedDescriptionKey: @"That isn’t a whole code. Check it on the other computer."}];
    done(error == nil ? [[VKAsking alloc] initWithAsking: a] : nil, error);
  }];
}

- (void) letIn: (VKAsking *)computer done: (VKDone)done
{
  [self ask: ^(VaultServer *server) {
    return vault_server_accept(server, [computer asking]);
  } done: done];
}

/* ---- Send to computer ---- */

- (void) findPage: (void (^)(NSString *, NSError *))done
{
  __block VaultText *t = NULL;

  [self ask: ^(VaultServer *server) { return vault_server_send_page(server, &t); } done: ^(NSError *error) {
    NSString *at = error == nil ? VKPageAddress(VKText(vault_text_bytes(t))) : nil;

    vault_text_free(t);
    done(at, error);
  }];
}

NSString *const VKElsewhere = @"VKElsewhere";

/* A refusal says something else here than elsewhere. */
- (void) sending: (VKJob)job done: (VKDone)done
{
  __block NSString *why = @"";

  [self ask: ^(VaultServer *server) {
    VaultStatus s = job(server);
    VaultText *t = NULL;

    if (s == VAULT_REFUSED && vault_server_reason(server, &t) == VAULT_OK)
      why = VKText(vault_text_bytes(t));
    vault_text_free(t);
    return s;
  } done: ^(NSError *error) {
    NSInteger s = [error code];
    NSString *say = nil;

    if (s == VAULT_BAD_ARGUMENT)
      say = @"That isn’t the code of a page that waits for a password.";
    else if (s == VAULT_NOT_FOUND)
      say = @"There’s no password in it to send.";
    else if (s == VAULT_TOO_LARGE)
      say = @"That password is too long to send.";
    else if ([why isEqual: @"not-found"])
      say = @"That code has been used or is over 2 minutes old. Load the page again there.";
    else if ([why isEqual: @"send-elsewhere"])
      say = @"That page isn’t on a server of yours, so nothing was sent. Someone may be trying to get a password"
        @" from you.";
    else if ([why isEqual: @"send-key"])
      say = @"The server answered for another computer than the one with this code, so nothing was sent."
        @" Don’t use it to send passwords until you know why.";
    else if ([why isEqual: @"send-choice"])
      say = @"That password was changed in two places. Choose which one to keep first.";
    if ([why isEqual: @"send-elsewhere"])
      error = [NSError errorWithDomain: VKErrorDomain code: s
                              userInfo: @{NSLocalizedDescriptionKey: say, VKElsewhere: @YES}];
    else if (say != nil)
      error = VKSaying((VaultStatus)s, say);
    done(error);
  }];
}

- (void) findPageWithCode: (NSString *)code done: (void (^)(VKWaitingPage *, NSError *))done
{
  NSString *typed = [code copy];
  __block VaultSend *a = NULL;

  [self sending: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes b) { return vault_server_send_look(server, b, &a); });
  } done: ^(NSError *error) {
    done(error == nil ? [[VKWaitingPage alloc] initWithSend: a] : nil, error);
  }];
}

- (void) send: (NSString *)key toPage: (VKWaitingPage *)page done: (VKDone)done
{
  VaultID i = VKIDOf(key);

  [self sending: ^(VaultServer *server) { return vault_server_send(server, [page send], &i); } done: done];
}

- (BOOL) hasRecoveryCode
{
  return [_vault session] != NULL && vault_has_recovery_code([_vault session], &_place);
}

- (void) addRecoveryCode: (void (^)(NSString *, NSError *))done
{
  __block VaultText *t = NULL;

  [self ask: ^(VaultServer *server) {
    return vault_server_add_recovery_code(server, &t);
  } done: ^(NSError *error) {
    NSString *code = error == nil ? VKText(vault_text_bytes(t)) : nil;

    vault_text_free(t);
    /* Copies made before now don't know the code. */
    if (code != nil)
      (void)vault_set_setting([self->_vault session], "saved-copy", (VaultBytes){ NULL, 0 });
    done(code, error);
    [self->_vault changed];
  }];
}

- (NSString *) personCode
{
  VaultText *t = NULL;
  NSString *code = [_vault session] != NULL
    && vault_person_code([_vault session], &_place, &t) == VAULT_OK
    ? VKText(vault_text_bytes(t)) : @"";

  vault_text_free(t);
  return code;
}

- (VKLoss) loss
{
  VaultLoss l = VAULT_NO_LOSS;

  if (_isElsewhere || [_vault session] == NULL
      || vault_place_loss([_vault session], &_place, &l) != VAULT_OK)
    return VKLossNone;
  return (VKLoss)l;
}

#pragma mark Work accounts

- (void) signInTo: (NSString *)address fingerprint: (NSString *)print
             open: (void (^)(NSString *))open done: (VKDone)done
{
  VaultServer *handle = NULL;
  VaultSignIn *flow = NULL;
  VKVault *vault = _vault;
  VaultStatus s = [vault session] == NULL ? VAULT_LOCKED
    : [vault isSigningIn] ? VAULT_IN_USE : vault_server_new([vault session], &_place, &handle);
  __block NSString *why = @"";

  if (s == VAULT_OK)
    s = vault_sign_in_start(handle, [address UTF8String], [print UTF8String], &flow);
  vault_server_free(handle);
  if (s != VAULT_OK)
    {
      done(s == VAULT_BAD_ARGUMENT ? VKNotAnAddress()
        : s == VAULT_IN_USE ? VKSaying(s, @"You’re signing in already, in your browser.")
        : VKSignInError(s, @""));
      return;
    }
  (void)[vault startSignIn: flow];
  open(VKText(vault_sign_in_url(flow)));
  /* Not on the thread that syncs: it would stand still until it's done. */
  [vault aside: ^(VaultServer *server) {
    VaultStatus r = vault_sign_in_finish(server, flow);
    VaultText *t = NULL;

    if (r != VAULT_OK && vault_server_reason(server, &t) == VAULT_OK)
      why = VKText(vault_text_bytes(t));
    vault_text_free(t);
    return r;
  } at: _key done: ^(VaultStatus r) {
    [vault endSignIn];
    if (r == VAULT_OK && [vault session] != NULL)
      {
        [self connected];
        self->_problem = @"";
        [self->_sync wake];
      }
    done(VKSignInError(r, why));
    [vault changed];
  }];
  [vault changed];
}

@end
