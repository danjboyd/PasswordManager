#import "VSNotices.h"
#import "VSStore.h"

NSString *const VSNoticeChannel = @"vault_notices";

@implementation VSNotices
{
  ALNPg *_database;
  NSCondition *_state;
  /* Stream (a person's ID) to its subscriptions. */
  NSMutableDictionary<NSString *, NSMutableArray<ALNEventStreamBrokerSubscription *> *> *_streams;
  NSUInteger _sequence;
  BOOL _started, _listening;
}

- (instancetype) initWithDatabase: (ALNPg *)database
{
  if ((self = [super init]))
    {
      _database = database;
      _state = [NSCondition new];
      _streams = [NSMutableDictionary dictionary];
    }
  return self;
}

- (NSString *) adapterName
{
  return @"vault_notices";
}

/* ---- Listening ---- */

- (void) deliver: (NSString *)payload
{
  NSArray *words = [payload componentsSeparatedByString: @" "];
  NSDictionary *what = [words count] == 3
    ? @{ @"vault": words[1], @"number": @([words[2] longLongValue]) } : @{};

  [_state lock];
  _sequence++;
  NSMutableArray *to = [NSMutableArray array];

  if ([payload isEqual: @"*"])
    for (NSArray *a in [_streams allValues])
      [to addObjectsFromArray: a];
  else
    [to addObjectsFromArray: _streams[words[0]] ?: @[]];
  NSUInteger sequence = _sequence;

  [_state unlock];
  for (ALNEventStreamBrokerSubscription *s in to)
    {
      ALNEventEnvelope *e = [[ALNEventEnvelope alloc]
        initWithStreamID: s.streamID sequence: sequence eventID: [@(sequence) stringValue]
               eventType: @"changed" occurredAt: @"" payload: what
          idempotencyKey: nil actor: nil metadata: nil];

      [s.subscriber receiveCommittedEvent: e onStream: s.streamID];
    }
}

- (void) listen
{
  ALNPgConnection *c = nil;
  NSTimeInterval wait = 0.25;
  BOOL lost = NO;

  for (;;)
    @autoreleasepool
      {
        if (c == nil)
          {
            c = [[ALNPgConnection alloc] initWithConnectionString: _database.connectionString
                                                            error: NULL];
            if (c == nil || [c executeCommand: [@"LISTEN " stringByAppendingString: VSNoticeChannel]
                                   parameters: @[] error: NULL] < 0)
              {
                [c close];
                c = nil;
                [NSThread sleepForTimeInterval: wait];
                wait = MIN(wait * 2, 5);
                continue;
              }
            wait = 0.25;
            [_state lock];
            _listening = YES;
            [_state broadcast];
            [_state unlock];
            /* Something may have changed while nobody was listening. */
            if (lost)
              [self deliver: @"*"];
          }
        NSArray *all = [c waitForNotificationsWithTimeout: 30 error: NULL];

        if (all == nil)
          {
            [_state lock];
            _listening = NO;
            [_state unlock];
            lost = YES;
            [c close];
            c = nil;
          }
        for (NSDictionary *n in all)
          [self deliver: n[@"payload"] ?: @""];
      }
}

/* ---- ALNEventStreamBroker ---- */

- (BOOL) publishCommittedEvent: (ALNEventEnvelope *)event onStream: (NSString *)stream
                         error: (NSError **)error
{
  (void)event, (void)stream, (void)error;
  return NO;                     /* Only PostgreSQL publishes. */
}

- (ALNEventStreamBrokerSubscription *) subscribeToStream: (NSString *)stream
                                              subscriber: (id<ALNEventStreamLiveSubscriber>)subscriber
                                                   error: (NSError **)error
{
  ALNEventStreamBrokerSubscription *s = nil;
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: 5];

  [_state lock];
  if (!_started)
    {
      _started = YES;
      [NSThread detachNewThreadSelector: @selector(listen) toTarget: self withObject: nil];
    }
  while (!_listening && [_state waitUntilDate: end])
    ;
  if (_listening)
    {
      s = [[ALNEventStreamBrokerSubscription alloc] initWithStreamID: stream subscriber: subscriber];
      if (_streams[stream] == nil)
        _streams[stream] = [NSMutableArray array];
      /* Each open app has one. More than this is nobody's computers. */
      if ([_streams[stream] count] >= 32)
        s = nil;
      else
        [_streams[stream] addObject: s];
    }
  [_state unlock];
  if (s == nil && error != NULL)
    *error = [NSError errorWithDomain: @"VSNotices" code: 1 userInfo: nil];
  return s;
}

- (void) unsubscribe: (ALNEventStreamBrokerSubscription *)s
{
  if (s == nil)
    return;
  [_state lock];
  [_streams[s.streamID] removeObjectIdenticalTo: s];
  if ([_streams[s.streamID] count] == 0)
    [_streams removeObjectForKey: s.streamID];
  [_state unlock];
}

/* ---- ALNEventStreamStore: nothing is kept ---- */

- (ALNEventEnvelope *) appendEvent: (NSDictionary *)event toStream: (NSString *)stream
                             error: (NSError **)error
{
  (void)event, (void)stream, (void)error;
  return nil;
}

- (NSArray *) eventsForStream: (NSString *)stream afterSequence: (NSNumber *)n
                        limit: (NSUInteger)limit error: (NSError **)error
{
  (void)stream, (void)n, (void)limit, (void)error;
  return @[];
}

- (ALNEventStreamCursor *) latestCursorForStream: (NSString *)stream error: (NSError **)error
{
  (void)error;
  return [[ALNEventStreamCursor alloc] initWithStreamID: stream sequence: 0];
}

/* ---- ALNEventStreamAuthorizationHook ---- */

- (BOOL) authorizeEventStreamAppendToStream: (NSString *)stream event: (NSDictionary *)event
                             requestContext: (ALNEventStreamRequestContext *)r error: (NSError **)e
{
  (void)stream, (void)event, (void)r, (void)e;
  return NO;
}

- (BOOL) authorizeEventStreamSubscribeToStream: (NSString *)stream
                                requestContext: (ALNEventStreamRequestContext *)r error: (NSError **)e
{
  (void)e;
  /* The controller has put `USER DEVICE` here, after checking the token. */
  return [r.authSubject hasPrefix: [stream stringByAppendingString: @" "]];
}

- (BOOL) authorizeEventStreamReplayOfStream: (NSString *)stream afterSequence: (NSNumber *)n
                             requestContext: (ALNEventStreamRequestContext *)r error: (NSError **)e
{
  (void)n;
  return [self authorizeEventStreamSubscribeToStream: stream requestContext: r error: e];
}

/// A connection outlives its token, so every 15 seconds: is this still a
/// device of someone who may connect? If the database can't say, there are no
/// notices to send either.
- (BOOL) eventStreamSubscriptionStillAuthorizedToStream: (NSString *)stream
                                         requestContext: (ALNEventStreamRequestContext *)r
{
  (void)stream;
  NSString *device = [[r.authSubject componentsSeparatedByString: @" "] lastObject];
  NSArray *a = [_database executeQuery: @"SELECT 1 FROM devices d JOIN users u ON u.id = d.user_id"
    @" WHERE d.id = decode($1, 'hex') AND NOT d.removed AND NOT u.disabled"
    @" AND " VSSignedIn
    parameters: @[ device ?: @"" ] error: NULL];

  return a == nil || [a count] > 0;
}

@end
