#import "VKSync.h"

/* Without a notice, look this often. The spec asks for it while the app is open. */
static const NSTimeInterval often = 60;

static NSString *
reasonOf(VaultServer *server)
{
  VaultText *t = NULL;
  NSString *s = @"";

  if (vault_server_reason(server, &t) == VAULT_OK)
    {
      VaultBytes b = vault_text_bytes(t);

      s = [[NSString alloc] initWithBytes: b.data length: b.length
                                 encoding: NSUTF8StringEncoding] ?: @"";
    }
  vault_text_free(t);
  return s;
}

@interface VKSynced ()
@property (readwrite) VaultStatus status;
@property (readwrite) NSString *reason;
@property (readwrite) NSUInteger sent, fetched, unsent;
@property (readwrite) uint64_t missing;
@end
@implementation VKSynced
@end

@implementation VKSync
{
  NSCondition *_state;             /* guards everything below */
  NSMutableArray *_jobs;           /* @[job, done] */
  BOOL _awake, _confirmed, _stopped;
  BOOL _reached;                   /* the last sync worked, so listening may too */
  void (^_report)(VKSynced *);     /* main thread only */
}

- (instancetype) initWithSession: (VaultSession *)session place: (VaultID)place
                          report: (void (^)(VKSynced *))report
{
  VaultServer *one = NULL, *two = NULL;

  if ((self = [super init]) == nil)
    return nil;
  _state = [NSCondition new];
  _jobs = [NSMutableArray array];
  _report = [report copy];
  _awake = YES;
  if (vault_server_new(session, &place, &one) != VAULT_OK 
      || vault_server_new(session, &place, &two) != VAULT_OK)
    {
      vault_server_free(one);
      return nil;
    }
  /* Each thread frees its handle when it ends. */
  [NSThread detachNewThreadSelector: @selector(work:) toTarget: self
                         withObject: [NSValue valueWithPointer: one]];
  [NSThread detachNewThreadSelector: @selector(listen:) toTarget: self
                         withObject: [NSValue valueWithPointer: two]];
  return self;
}

- (void) change: (void (^)(void))what
{
  [_state lock];
  what();
  [_state broadcast];
  [_state unlock];
}

- (void) wake
{
  [self change: ^{ self->_awake = YES; }];
}

- (void) wakeConfirmed
{
  [self change: ^{ self->_awake = self->_confirmed = YES; }];
}

- (void) run: (VKJob)job done: (void (^)(VaultStatus, NSString *))done
{
  [self change: ^{ [self->_jobs addObject: @[[job copy], [done copy]]]; }];
}

- (void) stop
{
  _report = nil;
  [self change: ^{
    self->_stopped = YES;
    [self->_jobs removeAllObjects];
  }];
}

/* On the main thread. */
- (void) tell: (void (^)(void))what
{
  if (_report != nil)
    what();
}

- (void) later: (void (^)(void))what
{
  [self performSelectorOnMainThread: @selector(tell:) withObject: [what copy] waitUntilDone: NO];
}

/* ---- Sending and fetching ---- */

- (void) work: (NSValue *)handle
{
  VaultServer *server = [handle pointerValue];
  NSTimeInterval wait = 5;

  for (;;)
    @autoreleasepool
      {
        NSArray *job = nil;
        BOOL confirmed;

        [_state lock];
        if (!_stopped && !_awake && [_jobs count] == 0)
          {
            NSDate *end = [NSDate dateWithTimeIntervalSinceNow: _reached ? often : wait];

            while (!_stopped && !_awake && [_jobs count] == 0 && [_state waitUntilDate: end])
              ;
          }
        if (_stopped)
          {
            [_state unlock];
            break;
          }
        job = [_jobs firstObject];
        if (job != nil)
          [_jobs removeObjectAtIndex: 0];
        confirmed = _confirmed;
        _awake = _confirmed = NO;
        [_state unlock];

        if (job != nil)
          {
            VaultStatus s = ((VKJob)job[0])(server);
            NSString *why = reasonOf(server);

            [self later: ^{ ((void (^)(VaultStatus, NSString *))job[1])(s, why); }];
          }
        VKSynced *r = [VKSynced new];
        VaultSynced done;

        r.status = vault_server_sync(server, confirmed, &done);
        r.reason = reasonOf(server);
        r.sent = done.sent;
        r.fetched = done.fetched;
        r.missing = done.missing;
        /* Try sooner at first, then settle down. */
        wait = r.status == VAULT_OK ? 5 : MIN(wait * 2, often);
        [self change: ^{ self->_reached = r.status == VAULT_OK; }];
        if (r.status == VAULT_LOCKED)
          break;
        [self later: ^{ self->_report(r); }];
      }
  vault_server_free(server);
}

/* ---- Listening ---- */

- (void) listen: (NSValue *)handle
{
  VaultServer *server = [handle pointerValue];
  NSTimeInterval wait = 1;

  for (;;)
    @autoreleasepool
      {
        VaultListener *l = NULL;
        VaultStatus s;
        BOOL stopped;

        /* A sync that worked has signed in, so there's a token to listen with. */
        [_state lock];
        while (!_stopped && !_reached)
          [_state wait];
        stopped = _stopped;
        [_state unlock];
        if (stopped)
          break;
        s = vault_server_listen(server, &l);
        if (s == VAULT_OK)
          {
            bool changed = true;           /* whatever came before we listened */

            wait = 1;
            while (s == VAULT_OK && !stopped)
              {
                if (changed)
                  [self wake];
                s = vault_listener_wait(l, &changed);
                [_state lock];
                stopped = _stopped;
                [_state unlock];
              }
            vault_listener_free(l);
          }
        /* The token ran out, or the connection is gone. Syncing finds out which. */
        [_state lock];
        _reached = NO;
        _awake = YES;
        [_state broadcast];
        if (!_stopped)
          (void)[_state waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: wait]];
        [_state unlock];
        wait = MIN(wait * 2, often);
      }
  vault_server_free(server);
}

@end
