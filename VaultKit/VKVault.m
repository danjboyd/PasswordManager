#import "VKVault.h"
#import "VKSync.h"
#include "vault.h"

NSString *const VKErrorDomain = @"VaultKit";
NSString *const VKVaultDidLockNotification = @"VKVaultDidLock";
NSString *const VKVaultDidChangeNotification = @"VKVaultDidChange";

#pragma mark Words

NSString *
VKFieldLabel(VKField field)
{
  switch (field)
    {
      case VKFieldTitle: return @"Name";
      case VKFieldCategory: return @"Category";
      case VKFieldUsername: return @"Sign-in name";
      case VKFieldSite: return @"Site";
      case VKFieldNetwork: return @"Network";
      case VKFieldPassword: return @"Password";
      case VKFieldOneTimeCode: return @"One-time code";
      case VKFieldNotes: return @"Notes";
      case VKFieldSecurity: return @"Security";
      case VKFieldCardName: return @"Name on card";
      case VKFieldCardNumber: return @"Card number";
      case VKFieldCardExpiry: return @"Expires";
      case VKFieldCardCode: return @"Security code";
      case VKFieldText: return @"Note";
    }
  return @"";
}

BOOL
VKFieldIsHidden(VKField field)
{
  return field == VKFieldPassword || field == VKFieldCardNumber
    || field == VKFieldCardCode || field == VKFieldOneTimeCode;
}

NSArray *
VKMainFieldsOfKind(VKKind kind)
{
  switch (kind)
    {
      case VKKindLogin:
        return @[@(VKFieldUsername), @(VKFieldPassword), @(VKFieldSite)];
      case VKKindWiFi:
        return @[@(VKFieldNetwork), @(VKFieldPassword)];
      case VKKindCard:
        return @[@(VKFieldCardNumber), @(VKFieldCardExpiry), @(VKFieldCardCode),
                 @(VKFieldCardName)];
      case VKKindNote:
        return @[@(VKFieldText)];
    }
  return @[];
}

NSArray *
VKFieldsOfKind(VKKind kind)
{
  NSArray *more = @[@(VKFieldCategory), @(VKFieldNotes)];

  if (kind == VKKindLogin)
    more = @[@(VKFieldOneTimeCode), @(VKFieldCategory), @(VKFieldNotes)];
  else if (kind == VKKindWiFi)
    more = @[@(VKFieldSecurity), @(VKFieldCategory), @(VKFieldNotes)];
  else if (kind == VKKindNote)
    more = @[@(VKFieldCategory)];
  return [VKMainFieldsOfKind(kind) arrayByAddingObjectsFromArray: more];
}

VKField
VKMainSecretOfKind(VKKind kind)
{
  if (kind == VKKindCard)
    return VKFieldCardNumber;
  return kind == VKKindNote ? VKFieldText : VKFieldPassword;
}

NSString *
VKKindName(VKKind kind)
{
  switch (kind)
    {
      case VKKindLogin: return @"Login";
      case VKKindWiFi: return @"Wi-Fi";
      case VKKindCard: return @"Card";
      case VKKindNote: return @"Note";
    }
  return @"";
}

NSString *
VKAgo(NSTimeInterval seconds, NSDate *now)
{
  NSCalendar *cal = [NSCalendar currentCalendar];
  NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay;
  NSDateComponents *a, *b;
  NSInteger days, years;

  if (seconds <= 0)
    return @"";
  /* Midnight to midnight, so last night is yesterday. */
  a = [cal components: units fromDate: [NSDate dateWithTimeIntervalSince1970: seconds]];
  b = [cal components: units fromDate: now];
  days = lround([[cal dateFromComponents: b]
    timeIntervalSinceDate: [cal dateFromComponents: a]] / 86400.0);
  if (days <= 0)
    return @"today";
  if (days == 1)
    return @"yesterday";
  if (days < 730)
    return [NSString stringWithFormat: @"%ld days ago", (long)days];
  years = (NSInteger)(days / 365.25);
  return [NSString stringWithFormat: @"%ld years ago", (long)years];
}

static NSString *
words(VaultStatus s)
{
  switch (s)
    {
      case VAULT_OK: return @"";
      case VAULT_WRONG_KEY: return @"That isn’t the right passphrase.";
      case VAULT_NOT_FOUND: return @"It isn’t there any more.";
      case VAULT_EXISTS: return @"There is already a file with that name.";
      case VAULT_READ_ONLY: return @"This copy can be read but not changed.";
      case VAULT_IN_USE: return @"This vault is open in another program. Close it there first.";
      case VAULT_NOT_A_VAULT: return @"This file isn’t a vault, or a newer version made it.";
      case VAULT_DAMAGED: return @"Something in this vault was damaged or changed from outside. Nothing was overwritten.";
      case VAULT_TOO_LARGE: return @"That’s too long. An entry holds up to 64 KB.";
      case VAULT_STORAGE: return @"The file couldn’t be read or written. Check that the disk isn’t full.";
      case VAULT_CRYPTO: return @"This computer wouldn’t lock any more memory for secrets. Close something and try again.";
      case VAULT_BAD_ARGUMENT: return @"That can’t be used here.";
      case VAULT_UNREADABLE: return @"This file can’t be read. It may be damaged, or of a kind Vault doesn’t know.";
      case VAULT_NO_CLIPBOARD: return @"Nothing could be copied, because the clipboard isn’t available.";
      case VAULT_OFFLINE: return @"The server can’t be reached. Your changes are safe here and will be sent later.";
      case VAULT_BAD_SERVER: return @"The server sent something that doesn’t check out. Nothing it sent was kept.";
      case VAULT_REFUSED: return @"The server refused.";
      case VAULT_RESTORED: return @"The server has lost some changes, as after a restored backup.";
      case VAULT_REMOVED: return @"This computer was removed from the vault’s list of devices.";
      case VAULT_NO_SERVER: return @"This needs a server that can be reached.";
      case VAULT_DIVERGED: return @"A computer was removed here while the list on the server also changed, so they can’t be joined. Export this vault, pair this computer as a new one, and import the file there.";
      case VAULT_NEW_DEVICES: return @"Your list of computers has just grown, so nothing was"
        @" removed. Look at it again: a lost computer may have let others in.";
      case VAULT_UNVOUCHED: return @"This recovery code can’t show that what the server has is"
        @" yours, so nothing was fetched. If you have a saved copy, use that. If not, ask the"
        @" server’s administrator: something may be wrong with it.";
      case VAULT_SIGN_IN: return @"Sign in to your work account first.";
      case VAULT_LOCKED: return @"The vault was locked before that was done.";
      case VAULT_BUG: return @"Something went wrong inside Vault. Lock it and unlock it again.";
    }
  return @"";
}

static BOOL
check(VaultStatus s, NSError **error)
{
  if (s == VAULT_OK)
    return YES;
  if (error != NULL)
    *error = [NSError errorWithDomain: VKErrorDomain code: s
                             userInfo: @{NSLocalizedDescriptionKey: words(s)}];
  return NO;
}

#pragma mark Bytes and IDs

static NSString *
string(VaultBytes b)
{
  if (b.data == NULL || b.length == 0)
    return @"";
  return [[NSString alloc] initWithBytes: b.data length: b.length
                                encoding: NSUTF8StringEncoding] ?: @"";
}

/* Lend a string's bytes, and wipe them afterwards. */
static VaultStatus
withBytes(NSString *s, VaultStatus (^use)(VaultBytes))
{
  NSUInteger most = [s maximumLengthOfBytesUsingEncoding: NSUTF8StringEncoding];
  NSMutableData *d = [NSMutableData dataWithLength: most + 1];
  NSUInteger used = 0;
  VaultStatus r;

  if ([s length] > 0
      && ![s getCString: [d mutableBytes] maxLength: most + 1 encoding: NSUTF8StringEncoding])
    return VAULT_BAD_ARGUMENT;
  used = strlen([d bytes]);
  if (used != [s lengthOfBytesUsingEncoding: NSUTF8StringEncoding])
    return VAULT_BAD_ARGUMENT;           /* a zero inside it */
  r = use((VaultBytes){ [d bytes], used });
  {
    volatile uint8_t *p = [d mutableBytes];

    for (NSUInteger i = 0; i < used; i++)
      p[i] = 0;
  }
  return r;
}

static NSString *
keyOf(VaultID i)
{
  char hex[33];

  for (int n = 0; n < 16; n++)
    snprintf(hex + 2 * n, 3, "%02x", i.bytes[n]);
  return [NSString stringWithUTF8String: hex];
}

static VaultID
idOf(NSString *key)
{
  VaultID i = { { 0 } };
  const char *s = [key UTF8String];

  if ([key length] == 32)
    for (int n = 0; n < 16; n++)
      {
        unsigned v = 0;

        sscanf(s + 2 * n, "%2x", &v);
        i.bytes[n] = (uint8_t)v;
      }
  return i;
}

static NSString *
folded(NSString *s)
{
  /* GNUstep has no -stringByFoldingWithOptions:. Take letters apart from
   * their accents, and leave the accents out. */
  NSString *apart = [[s lowercaseString] decomposedStringWithCanonicalMapping];
  NSCharacterSet *accents = [NSCharacterSet characterSetWithRange: NSMakeRange(0x300, 0x70)];

  if ([apart rangeOfCharacterFromSet: accents].location == NSNotFound)
    return apart;
  return [[apart componentsSeparatedByCharactersInSet: accents] componentsJoinedByString: @""];
}

/* The site without what every address has. */
static NSString *
tidySite(NSString *s)
{
  s = [s stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  for (NSString *p in @[@"https://", @"http://"])
    if ([[s lowercaseString] hasPrefix: p])
      s = [s substringFromIndex: [p length]];
  return [s hasSuffix: @"/"] ? [s substringToIndex: [s length] - 1] : s;
}

#pragma mark -

@interface VKRow ()
@property (readwrite) NSString *key, *title, *username, *category, *network, *site;
@property (readwrite) VKKind kind;
@property (readwrite) BOOL needsChoice, isDraft;
@property (readwrite) NSString *vaultKey, *vaultName;
@property NSString *foldedTitle, *foldedAll;
@end

@implementation VKRow
- (NSString *) subtitle
{
  return _username ?: @"";
}
@end

@interface VKEarlier ()
@property (readwrite) NSInteger index;
@property (readwrite) NSString *when;
@end
@implementation VKEarlier
@end

@interface VKReport ()
@property (readwrite) NSInteger added, already;
@property (readwrite) NSArray *lines;
@end
@implementation VKReport
@end

@interface VKEntry ()
@property (copy) NSString *changedBy;
@end

@implementation VKEntry
{
  @package
  VaultEntry *_entry;
}

- (instancetype) initWithEntry: (VaultEntry *)e key: (NSString *)key
{
  if ((self = [super init]) != nil)
    {
      _entry = e;
      _key = key;
    }
  return self;
}

- (void) dealloc
{
  vault_entry_free(_entry);
}

- (VKKind) kind
{
  return (VKKind)vault_entry_kind(_entry);
}

- (VaultBytes) bytesForField: (VKField)f
{
  return f == VKFieldSite ? vault_entry_site(_entry, 0) : vault_entry_text(_entry, f);
}

- (NSString *) title
{
  return [self textForField: VKFieldTitle];
}

- (BOOL) hasField: (VKField)f
{
  return [self bytesForField: f].length > 0;
}

- (NSString *) textForField: (VKField)f
{
  if (f == VKFieldSite)
    {
      NSMutableArray *all = [NSMutableArray array];

      for (size_t i = 0; i < vault_entry_site_count(_entry); i++)
        [all addObject: string(vault_entry_site(_entry, i))];
      return [all componentsJoinedByString: @", "];
    }
  return string([self bytesForField: f]);
}

- (NSString *) codeNow: (NSInteger *)left
{
  VaultText *t = NULL;
  uint32_t n = 0;
  NSString *s;

  if (vault_entry_code(_entry, (uint64_t)time(NULL), &t, &n) != VAULT_OK)
    return nil;
  s = string(vault_text_bytes(t));
  vault_text_free(t);
  if (left != NULL)
    *left = (NSInteger)n;
  return s;
}

- (NSUInteger) lengthOfField: (VKField)f
{
  return [self bytesForField: f].length;
}

- (NSString *) changedText
{
  uint64_t t = [self hasField: VKFieldPassword] ? vault_entry_password_changed(_entry) : 0;

  if (t == 0)
    t = vault_entry_changed(_entry);
  if (t == 0)
    return @"";
  return [NSString stringWithFormat: @"Changed %@%@", VKAgo((NSTimeInterval)t, [NSDate date]),
    _changedBy == nil ? @"" : [@" by " stringByAppendingString: _changedBy]];
}

- (NSArray *) earlier
{
  NSMutableArray *all = [NSMutableArray array];
  NSDate *now = [NSDate date];

  for (size_t i = 0; i < vault_entry_earlier_count(_entry, VAULT_PASSWORD); i++)
    {
      VKEarlier *e = [VKEarlier new];
      uint64_t t = 0;

      (void)vault_entry_earlier(_entry, VAULT_PASSWORD, i, &t);
      e.index = (NSInteger)i;
      e.when = VKAgo((NSTimeInterval)t, now);
      [all addObject: e];
    }
  return all;
}

- (NSString *) earlierPassword: (NSInteger)i
{
  return string(vault_entry_earlier(_entry, VAULT_PASSWORD, (size_t)i, NULL));
}

- (NSArray *) choicesForField: (VKField)f
{
  NSMutableArray *all = [NSMutableArray array];

  for (size_t i = 0; i < vault_entry_choice_count(_entry, f); i++)
    [all addObject: string(vault_entry_choice(_entry, f, i, NULL))];
  return all;
}
@end

#pragma mark -

@implementation VKDraft
{
  @package
  NSMutableDictionary *_text;     /* NSNumber field -> NSString */
  NSString *_made;                /* the password we made, not typed */
}

- (instancetype) init
{
  if ((self = [super init]) != nil)
    {
      _kind = VKKindLogin;
      _text = [NSMutableDictionary dictionary];
    }
  return self;
}

- (NSString *) textForField: (VKField)f
{
  return _text[@(f)] ?: @"";
}

- (void) setText: (NSString *)t forField: (VKField)f
{
  if ([t length] > 0)
    _text[@(f)] = [t copy];
  else
    [_text removeObjectForKey: @(f)];
}

- (BOOL) isTouched
{
  for (NSNumber *f in _text)
    if (!([f integerValue] == VKFieldPassword && [_text[f] isEqual: _made]))
      return YES;
  return NO;
}

- (BOOL) hasMadePassword
{
  return _made != nil && [_text[@(VKFieldPassword)] isEqual: _made];
}

/* For the encrypted setting that keeps it through a lock. */
- (NSString *) archived
{
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  NSData *json;

  for (NSNumber *f in _text)
    d[[f stringValue]] = _text[f];
  d[@"kind"] = @(_kind);
  if (_vaultKey != nil)
    d[@"vault"] = _vaultKey;
  if (_made != nil)
    d[@"made"] = _made;
  json = [NSJSONSerialization dataWithJSONObject: d options: 0 error: NULL];
  return [[NSString alloc] initWithData: json encoding: NSUTF8StringEncoding];
}

+ (instancetype) fromArchived: (VaultBytes)b
{
  NSData *json = [NSData dataWithBytesNoCopy: (void *)(uintptr_t)b.data length: b.length
                                freeWhenDone: NO];
  NSDictionary *d = [NSJSONSerialization JSONObjectWithData: json options: 0 error: NULL];
  VKDraft *draft;

  if (![d isKindOfClass: [NSDictionary class]])
    return nil;
  draft = [self new];
  for (NSString *k in d)
    if ([k integerValue] > 0 && [d[k] isKindOfClass: [NSString class]])
      draft->_text[@([k integerValue])] = d[k];
  if ([d[@"kind"] integerValue] >= VKKindLogin && [d[@"kind"] integerValue] <= VKKindNote)
    draft->_kind = [d[@"kind"] integerValue];
  draft->_made = d[@"made"];
  draft->_vaultKey = d[@"vault"];
  return draft;
}
@end

#pragma mark -

@interface VKRisk ()
@property (readwrite) VKRow *row;
@property (readwrite) BOOL reused, weak, old, seen;
@end
@implementation VKRisk
@end

@interface VKDevice ()
@property (readwrite) NSString *key, *name;
@property (readwrite) BOOL isThis, isRecoveryCode;
@property (readwrite, copy) NSArray<NSString *> *letIn;
@end
@implementation VKDevice
@end

@interface VKPerson ()
@property (readwrite) NSString *code, *name;
@property (readwrite) VKRole role;
@property (readwrite) BOOL isMe, hasName, wasRecovered;
@end
@implementation VKPerson
@end

@interface VKVaultInfo ()
@property (readwrite) NSString *key, *name, *problem;
@property (readwrite) BOOL isPrivate, isOwner, hasLeft, recoveryWasUsed;
@property (readwrite) NSInteger count;
@property (readwrite, copy) NSArray<VKPerson *> *people;
@property (readwrite) VKPerson *recovery;
@end
@implementation VKVaultInfo
/* All that's shown of it, to tell whether anything changed. */
- (NSString *) description
{
  NSMutableString *s = [NSMutableString stringWithFormat: @"%@ %@ %d%d%d%d %ld %@ %@",
    _key, _name, _isPrivate, _isOwner, _hasLeft, _recoveryWasUsed, (long)_count, _problem,
    _recovery.code];

  for (VKPerson *p in _people)
    [s appendFormat: @" %@ %@ %ld%d", p.code, p.name, (long)p.role, p.wasRecovered];
  return s;
}
@end

@interface VKAsking ()
- (instancetype) initWithAsking: (VaultAsking *)a;
@end
@implementation VKAsking
{
  @package
  VaultAsking *_asking;
}

- (instancetype) initWithAsking: (VaultAsking *)a
{
  if ((self = [super init]) != nil)
    _asking = a;
  return self;
}

- (void) dealloc
{
  vault_asking_free(_asking);
}

- (NSString *) name
{
  return string(vault_asking_name(_asking));
}
@end

static NSString *const draftKey = @"draft";
static NSString *const knownKey = @"recovery-known";   /* codes, by vault */
static const NSUInteger undoMost = 50;

@implementation VKVault
{
  VaultSession *_session;
  NSString *_tool;
  BOOL _undoes;               /* _message is about the newest undo */
  NSArray *_all;              /* VKRow, sorted, for _showsDeleted */
  NSArray *_shown;            /* after the search, with the draft */
  NSInteger _live;            /* entries that aren't deleted */
  NSMutableArray *_undo;      /* NSValue of VaultUndo */
  NSString *_message;
  NSDate *_lastSeen;
  NSInteger _secondsLeft;     /* shown when under a minute */
  VKSync *_sync;
  BOOL _locksNext;            /* asked to lock while it was being opened */
  NSUInteger _working;        /* things asked of the server */
  NSUInteger _unsent;
  NSString *_address;         /* the server's, or nil */
  BOOL _confirming;           /* sending back what a restored server lost */
  NSLock *_pairing;           /* guards _stopsPairing */
  BOOL _stopsPairing;
  NSArray *_vaults;           /* VKVaultInfo */
  VaultSignIn *_signIn;       /* while a browser is asked */
}

- (instancetype) initWithPath: (NSString *)path vaultTool: (NSString *)tool
{
  if ((self = [super init]) != nil)
    {
      _path = [path copy];
      _tool = [tool copy];
      _lockAfter = 300;
      _pairing = [NSLock new];
      [self forget];
    }
  return self;
}

- (void) dealloc
{
  [_sync stop];
  vault_session_free(_session);
}

- (void) forget
{
  _syncState = VKSyncNone;
  _syncProblem = @"";
  _working = _unsent = 0;
  _address = nil;
  _confirming = NO;
  _all = @[];
  _shown = @[];
  _live = 0;
  _undo = [NSMutableArray array];
  _message = @"";
  _undoes = NO;
  _search = @"";
  _showsDeleted = NO;
  _draft = nil;
  _secondsLeft = 0;
  _vaults = @[];
  _shownVault = nil;
}

+ (NSString *) defaultPath
{
  NSString *data = [[[NSProcessInfo processInfo] environment] objectForKey: @"XDG_DATA_HOME"];

  if (![data isAbsolutePath])
    data = [NSHomeDirectory() stringByAppendingPathComponent: @".local/share"];
  return [data stringByAppendingPathComponent: @"Vault/Vault.db"];
}

- (BOOL) exists
{
  /* A file left by a start that was cut short is empty, and isn't a vault. */
  NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath: _path error: NULL];

  return [a fileSize] > 0;
}

- (BOOL) isUnlocked
{
  return _session != NULL;
}

- (void) changed
{
  [[NSNotificationCenter defaultCenter] postNotificationName: VKVaultDidChangeNotification
                                                      object: self];
}

#pragma mark Opening and locking

- (void) openWith: (VaultStatus (^)(VaultSession **))open done: (VKDone)done
{
  if (_session != NULL || _isBusy)
    return;
  _isBusy = YES;
  [self changed];
  [NSThread detachNewThreadSelector: @selector(openInBackground:) toTarget: self
                         withObject: @[[open copy], [done copy]]];
}

- (void) openInBackground: (NSArray *)work
{
  @autoreleasepool
    {
      VaultSession *session = NULL;
      VaultStatus s = ((VaultStatus (^)(VaultSession **))work[0])(&session);

      [self performSelectorOnMainThread: @selector(opened:)
                             withObject: @[@(s), [NSValue valueWithPointer: session], work[1]]
                          waitUntilDone: NO];
    }
}

- (void) opened: (NSArray *)result
{
  NSError *error = nil;
  VaultStatus s = (VaultStatus)[result[0] intValue];
  BOOL locks = _locksNext;

  _isBusy = _locksNext = NO;
  if (s == VAULT_OK && locks)
    {
      vault_session_free([result[1] pointerValue]);
      s = VAULT_LOCKED;
    }
  if (check(s, &error))
    {
      VaultText *kept = NULL;

      _session = [result[1] pointerValue];
      if (vault_setting(_session, [draftKey UTF8String], &kept) == VAULT_OK)
        _draft = [VKDraft fromArchived: vault_text_bytes(kept)];
      vault_text_free(kept);
      kept = NULL;
      _lockAfter = 300;
      if (vault_setting(_session, "lock-after", &kept) == VAULT_OK)
        _lockAfter = MIN(MAX([string(vault_text_bytes(kept)) integerValue], 60), 3600);
      vault_text_free(kept);
      [self userIsHere];
      [self reload];
      [self startSyncing];
    }
  ((VKDone)result[2])(error);
  [self changed];
  if (s == VAULT_LOCKED)
    [[NSNotificationCenter defaultCenter] postNotificationName: VKVaultDidLockNotification
                                                        object: self];
}

- (NSString *) deviceName
{
  return [[NSProcessInfo processInfo] hostName] ?: @"";
}

- (BOOL) makeFolder
{
  return [[NSFileManager defaultManager]
    createDirectoryAtPath: [_path stringByDeletingLastPathComponent]
    withIntermediateDirectories: YES attributes: @{NSFilePosixPermissions: @0700} error: NULL];
}

- (void) createWithPassphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName];

  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    return withBytes(p, ^(VaultBytes b) {
      return vault_create([path fileSystemRepresentation], b, [name UTF8String], out);
    });
  } done: done];
}

- (void) unlockWithPassphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path;

  [self openWith: ^(VaultSession **out) {
    return withBytes(p, ^(VaultBytes b) {
      return vault_unlock([path fileSystemRepresentation], b, out);
    });
  } done: done];
}

- (void) restoreCopy: (NSString *)copy recoveryCode: (NSString *)code
          passphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName];

  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    return withBytes(code, ^(VaultBytes c) {
      return withBytes(p, ^(VaultBytes b) {
        return vault_restore_copy([path fileSystemRepresentation],
                                  [copy fileSystemRepresentation], c, b,
                                  [name UTF8String], out);
      });
    });
  } done: done];
}

- (void) recoverFromServer: (NSString *)address fingerprint: (NSString *)print
              recoveryCode: (NSString *)code passphrase: (NSString *)p
                      open: (void (^)(NSString *))open done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName], *at = [address copy], *pin = [print copy];
  VaultSignIn *work = _signIn;

  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    return withBytes(code, ^(VaultBytes c) {
      return withBytes(p, ^(VaultBytes b) {
        return vault_recover_from_server([at UTF8String], [pin UTF8String], c, work, [name UTF8String],
                                         [path fileSystemRepresentation], b, out);
      });
    });
  } done: ^(NSError *error) {
    NSInteger s = [error code];
    BOOL stopped = work != NULL && s == VAULT_NOT_FOUND;

    self->_signIn = NULL;
    vault_sign_in_free(work);
    if (s == VAULT_SIGN_IN && work == NULL)
      {
        VaultSignIn *flow = NULL;

        s = vault_sign_in_start(NULL, [at UTF8String], [pin UTF8String], &flow);
        if (s == VAULT_OK)
          {
            self->_signIn = flow;
            open(string(vault_sign_in_url(flow)));
            [self recoverFromServer: at fingerprint: pin recoveryCode: code passphrase: p
                               open: open done: done];
            return;
          }
      }
    if (stopped)
      error = saying(VAULT_REFUSED, @"Nobody signed in in time. Nothing was changed.");
    else if (s == VAULT_WRONG_KEY)
      error = saying(VAULT_WRONG_KEY, @"The server doesn’t know that recovery code. Check it, and"
        @" the address.");
    else if (s == VAULT_REFUSED)
      error = saying(VAULT_REFUSED, work == NULL ? @"The server said no. Ask its administrator."
        : @"That sign-in doesn’t go with this vault. Use the work account you had before.");
    else if (s == VAULT_BAD_ARGUMENT)
      error = [self notAnAddress];
    else if (s == VAULT_OFFLINE)
      error = serverError(VAULT_OFFLINE, @"");
    done(error);
  }];
}

- (void) lock
{
  /* It's being opened, and locks as soon as it is. */
  if (_isBusy)
    _locksNext = YES;
  if (_session == NULL)
    return;
  [_sync stop];
  _sync = nil;
  /* Never wait here: something else may have the vault. */
  (void)withBytes([_draft isTouched] ? [_draft archived] : @"", ^(VaultBytes b) {
    vault_session_free_keeping(self->_session, [draftKey UTF8String], b);
    return VAULT_OK;
  });
  _session = NULL;
  [self forget];
  [[NSNotificationCenter defaultCenter] postNotificationName: VKVaultDidLockNotification
                                                      object: self];
}

- (void) keepDraft
{
  /* An empty value removes it. */
  (void)withBytes([_draft isTouched] ? [_draft archived] : @"", ^(VaultBytes b) {
    return vault_set_setting(self->_session, [draftKey UTF8String], b);
  });
}

- (void) userIsHere
{
  _lastSeen = [NSDate date];
  if (_secondsLeft != 0)
    {
      _secondsLeft = 0;
      [self changed];
    }
}

- (BOOL) rememberLockAfter: (NSTimeInterval)seconds error: (NSError **)error
{
  VaultStatus s = withBytes([NSString stringWithFormat: @"%.0f", seconds], ^(VaultBytes b) {
    return vault_set_setting(self->_session, "lock-after", b);
  });

  if (!check(s, error))
    return NO;
  _lockAfter = seconds;
  [self userIsHere];
  return YES;
}

- (void) tick
{
  NSTimeInterval left;

  if (_session == NULL || _lockAfter <= 0)
    return;
  /* The wall clock keeps running through sleep, so waking late locks too. */
  left = _lockAfter + [_lastSeen timeIntervalSinceNow];
  if (left <= 0 || left > _lockAfter + 60)
    [self lock];
  else if (left < 60)
    {
      _secondsLeft = (NSInteger)ceil(left);
      [self changed];
    }
}

#pragma mark Reading

- (void) reload
{
  VaultList *list = NULL;
  NSMutableArray *all = [NSMutableArray array];

  [self readVaults];
  _hasCategories = NO;
  if (vault_list(_session, _showsDeleted, &list) == VAULT_OK)
    {
      size_t n = vault_list_count(list);

      for (size_t i = 0; i < n; i++)
        {
          VaultRow r;
          VKRow *row = [VKRow new];

          if (vault_list_row(list, i, &r) != VAULT_OK)
            continue;
          row.key = keyOf(r.id);
          row.kind = (VKKind)r.kind;
          row.vaultKey = keyOf(r.vault);
          row.vaultName = @"";
          for (VKVaultInfo *v in _vaults)
            if (!v.isPrivate && [v.key isEqual: row.vaultKey])
              row.vaultName = v.name;
          row.title = string(r.title);
          row.username = string(r.username);
          row.category = string(r.category);
          row.network = string(r.network);
          row.site = string(r.site);
          row.needsChoice = r.needs_choice;
          row.foldedTitle = folded(row.title);
          row.foldedAll = folded([@[row.title, row.username, row.site, row.category, row.network]
            componentsJoinedByString: @"\n"]);
          if ([row.category length] > 0)
            _hasCategories = YES;
          [all addObject: row];
        }
    }
  vault_list_free(list);
  /* The core sorts by letters alone; people expect é beside e. */
  _all = [all sortedArrayUsingComparator: ^(VKRow *a, VKRow *b) {
    NSComparisonResult r = [a.foldedTitle compare: b.foldedTitle];

    return r != NSOrderedSame ? r : [a.key compare: b.key];
  }];
  if (_showsDeleted)
    {
      VaultList *live = NULL;

      if (vault_list(_session, false, &live) == VAULT_OK)
        _live = (NSInteger)vault_list_count(live);
      vault_list_free(live);
    }
  else
    _live = (NSInteger)[_all count];
  [self filter];
}

- (void) filter
{
  NSMutableArray *first = [NSMutableArray array], *rest = [NSMutableArray array];
  NSArray *want = [[folded(_search) componentsSeparatedByCharactersInSet:
    [NSCharacterSet whitespaceCharacterSet]]
    filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"length > 0"]];
  NSString *start = [folded(_search) stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceCharacterSet]];

  for (VKRow *r in _all)
    {
      BOOL all = _shownVault == nil || [r.vaultKey isEqual: _shownVault];

      for (NSString *w in want)
        if ([r.foldedAll rangeOfString: w].location == NSNotFound)
          {
            all = NO;
            break;
          }
      if (!all)
        continue;
      if ([want count] > 0 && [r.foldedTitle hasPrefix: start])
        [first addObject: r];
      else
        [rest addObject: r];
    }
  if ([want count] == 0 && _hasCategories)
    /* Uncategorised entries come first, without a heading. Stable, so each
     * group stays sorted by name. */
    [rest sortWithOptions: NSSortStable usingComparator: ^(VKRow *a, VKRow *b) {
      return [folded(a.category) compare: folded(b.category)];
    }];
  [first addObjectsFromArray: rest];
  if (_draft != nil && !_showsDeleted)
    {
      VKRow *d = [VKRow new];

      d.key = draftKey;
      d.kind = _draft.kind;
      d.title = _draft.kind == VKKindLogin ? @"New password"
        : [NSString stringWithFormat: @"New %@", _draft.kind == VKKindWiFi ? @"Wi-Fi"
                                                  : [VKKindName(_draft.kind) lowercaseString]];
      d.username = d.category = d.network = d.site = @"";
      d.vaultKey = d.vaultName = @"";
      d.isDraft = YES;
      [first insertObject: d atIndex: 0];
    }
  _shown = first;
}

- (NSArray *) rows
{
  return _shown;
}

- (NSInteger) count
{
  return _live;
}

- (void) setSearch: (NSString *)s
{
  _search = [s copy] ?: @"";
  [self filter];
  [self changed];
}

- (void) setShowsDeleted: (BOOL)f
{
  _showsDeleted = f;
  [self reload];
  [self changed];
}

- (void) setShownVault: (NSString *)key
{
  _shownVault = [key copy];
  [self filter];
  [self changed];
}

- (VKRow *) rowForKey: (NSString *)key
{
  for (VKRow *r in _shown)
    if ([r.key isEqual: key])
      return r;
  return nil;
}

- (VKEntry *) entryForKey: (NSString *)key
{
  VaultID i = idOf(key);
  VaultEntry *e = NULL;

  if (_session == NULL || vault_entry(_session, &i, &e) != VAULT_OK)
    return nil;
  VKEntry *entry = [[VKEntry alloc] initWithEntry: e key: key];
  VaultText *by = NULL;

  /* Only in shared vaults, which there may be none of. */
  if ([_vaults count] > 1 && vault_changed_by(_session, &i, &by) == VAULT_OK)
    entry.changedBy = vault_text_bytes(by).length > 0 ? string(vault_text_bytes(by)) : @"someone";
  vault_text_free(by);
  return entry;
}

- (NSString *) subtitleOf: (VKRow *)r
{
  if (_shownVault != nil || [r.vaultName length] == 0)
    return r.subtitle;
  return [r.subtitle length] == 0 ? r.vaultName
    : [NSString stringWithFormat: @"%@ · %@", r.subtitle, r.vaultName];
}

- (NSArray *) titlesUsingPassword: (NSString *)password except: (NSString *)key
{
  NSMutableArray *titles = [NSMutableArray array];

  if ([password length] == 0)
    return titles;
  (void)withBytes(password, ^(VaultBytes want) {
    for (VKRow *r in self->_all)
      {
        VKEntry *e = [r.key isEqual: key] ? nil : [self entryForKey: r.key];
        VaultBytes have = e != nil ? vault_entry_text(e->_entry, VAULT_PASSWORD)
                                   : (VaultBytes){ NULL, 0 };

        if (have.length == want.length && have.length > 0
            && memcmp(have.data, want.data, have.length) == 0)
          [titles addObject: r.title];
      }
    return VAULT_OK;
  });
  return titles;
}

#pragma mark Changing

- (void) say: (NSString *)m
{
  _message = [m copy] ?: @"";
  _undoes = NO;
  [self changed];
}

- (void) did: (NSString *)m undo: (VaultUndo)u
{
  [_undo addObject: [NSValue valueWithBytes: &u objCType: @encode(VaultUndo)]];
  if ([_undo count] > undoMost)
    [_undo removeObjectAtIndex: 0];
  _message = m;
  _undoes = YES;
  [self reload];
  [_sync wake];
  [self changed];
}

- (VKDraft *) startDraft
{
  if (_draft == nil)
    {
      _draft = [VKDraft new];
      _draft->_made = [self generatePassword];
      [_draft setText: _draft->_made forField: VKFieldPassword];
      [self filter];
      [self changed];
    }
  return _draft;
}

- (void) setDraftKind: (VKKind)kind
{
  if (_draft == nil || _draft.kind == kind)
    return;
  _draft.kind = kind;
  [self filter];
  [self changed];
}

- (void) discardDraft
{
  _draft = nil;
  if (_session != NULL)
    (void)vault_set_setting(_session, [draftKey UTF8String], (VaultBytes){ NULL, 0 });
  [self filter];
  [self changed];
}

static VaultStatus
setField(VaultEdit *edit, VKField f, NSString *text)
{
  NSMutableArray *sites = [NSMutableArray array];
  NSMutableData *all;
  NSUInteger n = 0;

  if (f != VKFieldSite)
    return withBytes(text, ^(VaultBytes b) { return vault_edit_text(edit, f, b); });
  for (NSString *s in [text componentsSeparatedByString: @","])
    if ([tidySite(s) length] > 0)
      [sites addObject: [tidySite(s) dataUsingEncoding: NSUTF8StringEncoding]];
  all = [NSMutableData dataWithLength: MAX([sites count], 1) * sizeof(VaultBytes)];
  for (NSData *d in sites)
    ((VaultBytes *)[all mutableBytes])[n++] = (VaultBytes){ [d bytes], [d length] };
  return vault_edit_sites(edit, [all bytes], [sites count]);
}

- (NSString *) saveDraft: (NSError **)error
{
  VKDraft *d = _draft;
  VaultEdit *edit;
  VaultUndo undo;
  VaultStatus s;
  NSString *title;

  if (d == nil || _session == NULL)
    {
      check(VAULT_NOT_FOUND, error);
      return nil;
    }
  title = [[d textForField: VKFieldTitle] stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if ([title length] == 0)
    title = tidySite([d textForField: VKFieldSite]);
  if ([title length] == 0)
    title = [d textForField: VKFieldNetwork];
  if ([title length] == 0)
    {
      if (error != NULL)
        *error = [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT
          userInfo: @{NSLocalizedDescriptionKey: @"Give it a name, so you can find it again."}];
      return nil;
    }
  edit = vault_edit_new();
  s = vault_edit_kind(edit, (VaultKind)d.kind);
  if (s == VAULT_OK)
    s = setField(edit, VKFieldTitle, title);
  /* What was typed for another kind before the user changed their mind
   * doesn't come along. */
  for (NSNumber *f in VKFieldsOfKind(d.kind))
    if (s == VAULT_OK && [[d textForField: [f integerValue]] length] > 0)
      s = setField(edit, [f integerValue], [d textForField: [f integerValue]]);
  if (s == VAULT_OK)
    {
      VaultID to = idOf(d.vaultKey);

      s = d.vaultKey == nil ? vault_add(_session, edit, &undo)
        : vault_add_to(_session, &to, edit, &undo);
    }
  vault_edit_free(edit);
  if (!check(s, error))
    return nil;
  [self discardDraft];
  [self did: [NSString stringWithFormat: @"Added %@.", title] undo: undo];
  return keyOf(undo.entry);
}

- (BOOL) setText: (NSString *)text forField: (VKField)f ofKey: (NSString *)key
           error: (NSError **)error
{
  VaultID i = idOf(key);
  VaultEdit *edit;
  VaultUndo undo;
  bool changed = false;
  VaultStatus s;

  if (f != VKFieldText && f != VKFieldNotes && f != VKFieldPassword)
    text = [text stringByTrimmingCharactersInSet:
      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (f == VKFieldTitle && [text length] == 0)
    {
      if (error != NULL)
        *error = [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT
          userInfo: @{NSLocalizedDescriptionKey: @"An entry needs a name."}];
      return NO;
    }
  edit = vault_edit_new();
  s = setField(edit, f, text);
  if (s == VAULT_OK)
    s = vault_change(_session, &i, edit, &changed, &undo);
  vault_edit_free(edit);
  if (!check(s, error))
    return NO;
  if (changed)
    {
      NSString *what = f == VKFieldPassword ? @"Password replaced."
        : [NSString stringWithFormat: [text length] > 0 ? @"%@ changed." : @"%@ removed.",
                    VKFieldLabel(f)];

      [self did: what undo: undo];
    }
  return YES;
}

- (NSString *) titleOf: (NSString *)key
{
  return [self entryForKey: key].title ?: @"";
}

- (BOOL) deleteKey: (NSString *)key error: (NSError **)error
{
  VaultID i = idOf(key);
  VaultUndo undo;
  NSString *title = [self titleOf: key];

  if (!check(vault_delete(_session, &i, &undo), error))
    return NO;
  [self did: [NSString stringWithFormat: @"Deleted %@. It can be brought back for 30 days.", title]
       undo: undo];
  return YES;
}

- (BOOL) restoreKey: (NSString *)key error: (NSError **)error
{
  VaultID i = idOf(key);
  VaultUndo undo;
  NSString *title = [self titleOf: key];

  if (!check(vault_restore(_session, &i, &undo), error))
    return NO;
  [self did: [NSString stringWithFormat: @"%@ is back.", title] undo: undo];
  return YES;
}

- (BOOL) purgeKey: (NSString *)key error: (NSError **)error
{
  VaultID i = idOf(key);
  NSString *title = [self titleOf: key];

  if (!check(vault_purge(_session, &i), error))
    return NO;
  /* Nothing before this about the entry can be undone any more. */
  [_undo filterUsingPredicate: [NSPredicate predicateWithBlock: ^BOOL(NSValue *v, NSDictionary *b) {
    VaultUndo u;

    (void)b;
    [v getValue: &u];
    return memcmp(u.entry.bytes, i.bytes, 16) != 0;
  }]];
  _message = [NSString stringWithFormat: @"Deleted %@ forever.", title];
  _undoes = NO;
  [self reload];
  [_sync wake];
  [self changed];
  return YES;
}

- (BOOL) messageHasUndo
{
  return _undoes && [self canUndo];
}

- (BOOL) canUndo
{
  return [_undo count] > 0;
}

- (NSString *) undo: (NSError **)error
{
  VaultUndo u, again;

  if (![self canUndo])
    return nil;
  [[_undo lastObject] getValue: &u];
  if (!check(vault_undo(_session, &u, &again), error))
    return nil;
  [_undo removeLastObject];
  _message = @"Undone.";
  _undoes = NO;
  [self reload];
  [_sync wake];
  [self changed];
  return keyOf(u.entry);
}

- (NSString *) generatePassword
{
  VaultText *t = NULL;
  NSString *s;

  if (vault_generate(&t) != VAULT_OK)
    return @"";
  s = string(vault_text_bytes(t));
  vault_text_free(t);
  return s;
}

#pragma mark Copying

- (BOOL) copyBytes: (VaultBytes)b named: (NSString *)name error: (NSError **)error
{
  if (b.length == 0)
    return check(VAULT_NOT_FOUND, error);
  if (!check(vault_copy([_tool fileSystemRepresentation], b), error))
    return NO;
  [self say: [NSString stringWithFormat:
    @"%@ copied. It leaves the clipboard in 30 seconds.", name]];
  return YES;
}

- (BOOL) copyField: (VKField)f ofKey: (NSString *)key error: (NSError **)error
{
  VKEntry *e = [self entryForKey: key];

  if (e == nil)
    return check(VAULT_NOT_FOUND, error);
  if (![e hasField: f])
    {
      if (error != NULL)
        *error = [NSError errorWithDomain: VKErrorDomain code: VAULT_NOT_FOUND userInfo:
          @{NSLocalizedDescriptionKey: [NSString stringWithFormat: @"%@ has no %@ to copy.",
            e.title, [VKFieldLabel(f) lowercaseString]]}];
      return NO;
    }
  if (f == VKFieldOneTimeCode)
    {
      /* The code, and never the secret it comes from. */
      VaultText *t = NULL;
      VaultStatus s = vault_entry_code(e->_entry, (uint64_t)time(NULL), &t, NULL);
      BOOL ok = NO;

      if (s == VAULT_OK)
        ok = [self copyBytes: vault_text_bytes(t) named: VKFieldLabel(f) error: error];
      else if (error != NULL)
        *error = [NSError errorWithDomain: VKErrorDomain code: s userInfo:
          @{NSLocalizedDescriptionKey: @"Vault doesn’t know this kind of one-time code."}];
      vault_text_free(t);
      return ok;
    }
  return [self copyBytes: [e bytesForField: f] named: VKFieldLabel(f) error: error];
}

- (BOOL) copyChoice: (NSUInteger)index field: (VKField)field ofKey: (NSString *)key
              error: (NSError **)error
{
  VKEntry *e = [self entryForKey: key];

  if (e == nil || index >= vault_entry_choice_count(e->_entry, field))
    return check(VAULT_NOT_FOUND, error);
  return [self copyBytes: vault_entry_choice(e->_entry, field, index, NULL)
                   named: VKFieldLabel(field) error: error];
}

- (BOOL) copyEarlier: (NSInteger)index ofKey: (NSString *)key error: (NSError **)error
{
  VKEntry *e = [self entryForKey: key];

  if (e == nil)
    return check(VAULT_NOT_FOUND, error);
  return [self copyBytes: vault_entry_earlier(e->_entry, VAULT_PASSWORD, (size_t)index, NULL)
                   named: @"Earlier password" error: error];
}

- (BOOL) copyText: (NSString *)text named: (NSString *)name error: (NSError **)error
{
  __block BOOL ok = NO;
  __block NSError *why = nil;

  (void)withBytes(text, ^(VaultBytes b) {
    NSError *e = nil;

    ok = [self copyBytes: b named: name error: &e];
    why = e;
    return VAULT_OK;
  });
  if (!ok && error != NULL)
    *error = why;
  return ok;
}

#pragma mark Safety and files

- (BOOL) hasRecoveryCode
{
  return vault_has_recovery_code(_session);
}

- (BOOL) hasSavedCopy
{
  VaultText *t = NULL;
  BOOL has = _session != NULL && vault_setting(_session, "saved-copy", &t) == VAULT_OK;

  vault_text_free(t);
  return has;
}

- (void) addRecoveryCode: (void (^)(NSString *, NSError *))done
{
  __block VaultText *t = NULL;

  [self ask: ^(VaultServer *server) {
    return vault_server_add_recovery_code(server, &t);
  } done: ^(NSError *error) {
    NSString *code = error == nil ? string(vault_text_bytes(t)) : nil;

    vault_text_free(t);
    /* Copies made before now don't know the code. */
    if (code != nil)
      (void)vault_set_setting(self->_session, "saved-copy", (VaultBytes){ NULL, 0 });
    done(code, error);
    [self changed];
  }];
}

- (BOOL) writeCopyTo: (NSString *)path error: (NSError **)error
{
  NSString *now = [NSString stringWithFormat: @"%.0f", [[NSDate date] timeIntervalSince1970]];

  if (!check(vault_write_copy(_session, [path fileSystemRepresentation]), error))
    return NO;
  (void)withBytes(now, ^(VaultBytes b) {
    return vault_set_setting(self->_session, "saved-copy", b);
  });
  [self say: [NSString stringWithFormat: @"Saved a copy as %@.", [path lastPathComponent]]];
  return YES;
}

- (BOOL) exportKeePassTo: (NSString *)path password: (NSString *)p error: (NSError **)error
{
  VaultStatus s = withBytes(p, ^(VaultBytes b) {
    return vault_export_keepass(self->_session, [path fileSystemRepresentation], b);
  });

  if (!check(s, error))
    return NO;
  [self say: [NSString stringWithFormat: @"Wrote %@.", [path lastPathComponent]]];
  return YES;
}

- (BOOL) exportCSVTo: (NSString *)path error: (NSError **)error
{
  if (!check(vault_export_csv(_session, [path fileSystemRepresentation]), error))
    return NO;
  [self say: [NSString stringWithFormat:
    @"Wrote %@. Anyone who opens it can read every password.", [path lastPathComponent]]];
  return YES;
}

+ (BOOL) fileNeedsPassword: (NSString *)path
{
  return vault_is_keepass([path fileSystemRepresentation]);
}

- (void) importFile: (NSString *)path password: (NSString *)p
               done: (void (^)(VKReport *, NSError *))done
{
  __block VaultReport *r = NULL;
  VKReport *report = nil;
  NSError *error = nil;
  VaultStatus s = withBytes(p, ^(VaultBytes b) {
    return vault_import(self->_session, [path fileSystemRepresentation], b, NULL, &r);
  });

  if (s == VAULT_WRONG_KEY)
    error = [NSError errorWithDomain: VKErrorDomain code: s userInfo:
      @{NSLocalizedDescriptionKey: @"That password doesn’t open this file."}];
  else if (check(s, &error))
    {
      NSMutableArray *lines = [NSMutableArray array];

      for (size_t i = 0; i < vault_report_line_count(r); i++)
        [lines addObject: string(vault_report_line(r, i))];
      report = [VKReport new];
      report.added = (NSInteger)vault_report_added(r);
      report.already = (NSInteger)vault_report_already(r);
      report.lines = lines;
      [self reload];
      [_sync wake];
      [self say: report.added == 1 ? @"Brought in 1 entry."
        : [NSString stringWithFormat: @"Brought in %ld entries.", (long)report.added]];
    }
  vault_report_free(r);
  done(report, error);
}

#pragma mark Advice

+ (NSInteger) strengthOf: (NSString *)password
{
  __block NSInteger n = 0;

  (void)withBytes(password, ^(VaultBytes b) {
    n = (NSInteger)vault_strength(b);
    return VAULT_OK;
  });
  return n;
}

+ (NSString *) strengthText: (NSString *)password
{
  if ([password length] == 0)
    return @"";
  switch ([self strengthOf: password])
    {
      case 0:
      case 1: return @"Easy to guess";
      case 2: return @"Could be guessed";
      case 3: return @"Hard to guess";
    }
  return @"Very hard to guess";
}

/* Something slow that needs no server, so it doesn't wait for one either. */
- (void) aside: (VKJob)job done: (void (^)(VaultStatus))done
{
  VaultServer *handle = NULL;
  VaultStatus s = _session != NULL ? vault_server_new(_session, &handle) : VAULT_LOCKED;

  if (s != VAULT_OK)
    done(s);
  else
    [NSThread detachNewThreadSelector: @selector(asideInBackground:) toTarget: self
      withObject: @[[NSValue valueWithPointer: handle], [job copy], [done copy]]];
}

- (void) asideInBackground: (NSArray *)work
{
  @autoreleasepool
    {
      VaultServer *handle = [work[0] pointerValue];
      VaultStatus s = ((VKJob)work[1])(handle);

      vault_server_free(handle);
      [self performSelectorOnMainThread: @selector(call:)
                             withObject: ^{ ((void (^)(VaultStatus))work[2])(s); }
                          waitUntilDone: NO];
    }
}

- (void) checkHealth: (void (^)(NSArray<VKRisk *> *, NSError *))done
{
  __block VaultHealth *h = NULL;

  [self aside: ^(VaultServer *server) {
    return vault_server_health(server, (uint64_t)time(NULL), &h);
  } done: ^(VaultStatus s) {
    NSMutableArray *all = [NSMutableArray array];
    NSError *error = nil;

    /* It may have locked, or changed, meanwhile. */
    for (size_t i = 0; self->_session != NULL && i < vault_health_count(h); i++)
      {
        VaultRisk r;
        VKRisk *k = [VKRisk new];

        if (vault_health_row(h, i, &r) != VAULT_OK)
          continue;
        k.row = [self rowForKey: keyOf(r.id)];
        k.reused = r.reused;
        k.weak = r.weak;
        k.old = r.old;
        k.seen = r.seen;
        if (k.row != nil)
          [all addObject: k];
      }
    vault_health_free(h);
    [all sortUsingComparator: ^NSComparisonResult(VKRisk *x, VKRisk *y) {
      return [x.row.title caseInsensitiveCompare: y.row.title];
    }];
    if (check(s, &error))
      done(all, nil);
    else
      done(nil, error);
  }];
}

- (void) changePassphrase: (NSString *)current to: (NSString *)p done: (VKDone)done
{
  NSString *old = [current copy], *new = [p copy];

  [self aside: ^(VaultServer *server) {
    return withBytes(old, ^(VaultBytes a) {
      return withBytes(new, ^(VaultBytes b) {
        return vault_server_change_passphrase(server, a, b);
      });
    });
  } done: ^(VaultStatus s) {
    NSError *error = nil;

    (void)check(s, &error);
    done(error);
  }];
}

#pragma mark A server

- (void) startSyncing
{
  __weak VKVault *me = self;

  [self readAddress];
  _syncState = _address != nil ? VKSyncStarting : VKSyncNone;
  _sync = [[VKSync alloc] initWithSession: _session report: ^(VKSynced *r) { [me synced: r]; }];
}

- (void) synced: (VKSynced *)r
{
  VKSyncState before = _syncState;
  NSString *problem = @"";
  size_t unsent = 0, waited = _unsent;
  NSString *people = [_vaults description];

  switch (r.status)
    {
      case VAULT_OK:
        _syncState = VKSyncDone;
        break;
      case VAULT_NO_SERVER:
        _syncState = VKSyncNone;
        break;
      case VAULT_OFFLINE:
        _syncState = VKSyncWaiting;
        break;
      case VAULT_RESTORED:
        _syncState = VKSyncRestored;
        problem = [NSString stringWithFormat: @"The server has %llu fewer changes than before."
          @" That’s right if its administrator put back a backup. Ask them. Then send back"
          @" what it lost from here. If nobody did that, don’t: something is wrong with"
          @" the server.", (unsigned long long)r.missing];
        break;
      case VAULT_REFUSED:
        _syncState = [r.reason isEqual: @"auth"] ? VKSyncStopped
          : [r.reason isEqual: @"sign-in"] ? VKSyncSignIn : VKSyncWaiting;
        if (_syncState == VKSyncSignIn)
          problem = @"Sign in at work again to keep syncing. Your passwords here still open.";
        if (_syncState == VKSyncStopped)
          problem = @"The server no longer lets this computer in. Either it was removed from"
            @" your list of computers, or the server’s administrator turned your account"
            @" off. Your passwords are still here.";
        break;
      case VAULT_REMOVED:
        _syncState = VKSyncStopped;
        problem = @"This computer was removed from your list of computers, so it gets no more"
          @" changes. What it already has is still here.";
        break;
      case VAULT_BAD_SERVER:
        _syncState = VKSyncStopped;
        problem = @"The server sent something that doesn’t check out, so nothing from it was"
          @" kept. Tell its administrator. Your passwords here are fine.";
        break;
      default:
        _syncState = VKSyncStopped;
        problem = words(r.status);
        break;
    }
  if (vault_unsent(_session, &unsent) == VAULT_OK)
    _unsent = unsent;
  if (r.fetched > 0)
    [self reload];
  else
    {
      [self readVaults];
      /* A vault's name is in its rows too. */
      if (![people isEqual: [_vaults description]])
        [self reload];
    }
  if (_confirming && r.status == VAULT_OK)
    {
      _confirming = NO;
      [self say: [NSString stringWithFormat: r.sent == 1
        ? @"The server was put back. %lu change was sent again."
        : @"The server was put back. %lu changes were sent again.", (unsigned long)r.sent]];
    }
  if (r.fetched > 0 || r.sent > 0 || before != _syncState || waited != _unsent
      || ![people isEqual: [_vaults description]]
      || ![problem isEqual: _syncProblem])
    {
      _syncProblem = problem;
      [self changed];
    }
}

- (void) readAddress
{
  VaultText *t = NULL;

  _address = vault_server_address(_session, &t) == VAULT_OK ? string(vault_text_bytes(t)) : nil;
  vault_text_free(t);
}

- (NSString *) serverAddress
{
  return _address;
}

- (NSString *) syncText
{
  switch (_syncState)
    {
      case VKSyncNone: return @"On this computer only";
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

- (BOOL) isWorking
{
  return _working > 0;
}

- (void) syncNow
{
  [_sync wake];
}

- (void) confirmRestoredServer
{
  if (_syncState != VKSyncRestored)
    return;
  _confirming = YES;
  [_sync wakeConfirmed];
}

/* What a refusal means depends on what was asked. */
static NSError *
serverError(VaultStatus s, NSString *reason)
{
  NSString *say = words(s);

  if (s == VAULT_OK)
    return nil;
  if (s == VAULT_REFUSED && [reason isEqual: @"code"])
    say = @"That invitation has been used or has expired. Ask for a new one.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"not-found"])
    say = @"No computer is waiting with that code. Check it, or start again there.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"auth"])
    say = @"The server doesn’t let this computer in.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"busy"])
    say = @"The server has had too many tries. Wait a minute and try again.";
  else if (s == VAULT_OFFLINE)
    say = [reason rangeOfString: @"certificate"].location != NSNotFound
      ? @"The server’s certificate isn’t the one this vault trusts, so nothing was sent."
      : @"The server can’t be reached. Check the address and this computer’s connection.";
  else if (s == VAULT_EXISTS)
    say = @"This vault has a server already.";
  return [NSError errorWithDomain: VKErrorDomain code: s
                         userInfo: @{NSLocalizedDescriptionKey: say}];
}

/* Do something with the server in the background. */
- (void) ask: (VKJob)job done: (VKDone)done
{
  if (_session == NULL)
    {
      done(serverError(VAULT_LOCKED, @""));
      return;
    }
  if (_working++ == 0)
    [self keepDraft];
  [_sync run: job done: ^(VaultStatus s, NSString *reason) {
    self->_working--;
    done(serverError(s, reason));
    [self changed];
  }];
  [self changed];
}

- (void) joinWithInvitation: (NSString *)invitation done: (VKDone)done
{
  NSString *typed = [invitation copy];

  [self ask: ^(VaultServer *server) {
    return withBytes(typed, ^(VaultBytes b) { return vault_server_join(server, b); });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_BAD_ARGUMENT)
      error = [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT userInfo:
        @{NSLocalizedDescriptionKey: @"That isn’t an invitation. Paste all of it: it starts"
          @" with https:// and has a # in it."}];
    if (error == nil)
      {
        [self readAddress];
        self->_syncState = VKSyncStarting;
      }
    done(error);
  }];
}

- (void) meetServer: (NSString *)address done: (void (^)(NSString *, NSError *))done
{
  NSString *at = [address copy];
  __block VaultText *t = NULL;

  VKJob meet = ^(VaultServer *server) {
    (void)server;
    return vault_meet([at UTF8String], &t);
  };
  VKDone met = ^(NSError *error) {
    NSString *print = error == nil ? string(vault_text_bytes(t)) : nil;

    vault_text_free(t);
    if ([error code] == VAULT_BAD_ARGUMENT)
      error = [self notAnAddress];
    done(print, error);
  };

  if (_session != NULL)
    [self ask: meet done: met];
  else
    [NSThread detachNewThreadSelector: @selector(asideInBackground:) toTarget: self
      withObject: @[[NSValue valueWithPointer: NULL], [meet copy],
                    ^(VaultStatus s) { met(s == VAULT_OK ? nil : serverError(s, @"")); }]];
}

- (NSError *) notAnAddress
{
  return [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT userInfo:
    @{NSLocalizedDescriptionKey: @"That isn’t a server’s address, such as"
      @" https://passwords.example."}];
}

- (void) reconnectTo: (NSString *)address fingerprint: (NSString *)print
        recoveryCode: (NSString *)code done: (VKDone)done
{
  NSString *at = [address copy], *pin = [print copy], *typed = [code copy];

  [self ask: ^(VaultServer *server) {
    return withBytes(typed, ^(VaultBytes b) {
      VaultSynced s;

      return vault_server_reconnect(server, [at UTF8String], [pin UTF8String], b, false, &s);
    });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_WRONG_KEY)
      error = [NSError errorWithDomain: VKErrorDomain code: VAULT_WRONG_KEY userInfo:
        @{NSLocalizedDescriptionKey: @"That isn’t this vault’s recovery code."}];
    if (error == nil)
      {
        [self readAddress];
        self->_syncState = VKSyncStarting;
      }
    done(error);
  }];
}

- (NSArray *) devices
{
  VaultDevices *all = NULL;
  NSMutableArray *a = [NSMutableArray array];

  if (_session == NULL || _working > 0 || vault_devices(_session, &all) != VAULT_OK)
    return a;
  for (size_t i = 0; i < vault_devices_count(all); i++)
    {
      VaultDevice d;
      VKDevice *k = [VKDevice new];

      if (vault_devices_row(all, i, &d) != VAULT_OK)
        continue;
      k.key = keyOf(d.id);
      k.name = string(d.name);
      k.isThis = d.is_this;
      k.isRecoveryCode = d.is_recovery_code;
      NSMutableArray *names = [NSMutableArray array];

      for (size_t j = 0; j < vault_devices_count(all); j++)
        {
          VaultDevice o;

          if (vault_devices_let_in(all, i, j) && vault_devices_row(all, j, &o) == VAULT_OK)
            [names addObject: string(o.name)];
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
  VaultID i = idOf(key);

  [self ask: ^(VaultServer *server) {
    return vault_server_remove_device(server, &i);
  } done: done];
}

- (void) findComputerWithCode: (NSString *)code done: (void (^)(VKAsking *, NSError *))done
{
  NSString *typed = [code copy];
  __block VaultAsking *a = NULL;

  [self ask: ^(VaultServer *server) {
    return withBytes(typed, ^(VaultBytes b) { return vault_server_asking(server, b, &a); });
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
    return vault_server_accept(server, computer->_asking);
  } done: done];
}

/* ---- Being the new computer ---- */

- (BOOL) shouldStopPairing
{
  BOOL stop;

  [_pairing lock];
  stop = _stopsPairing;
  [_pairing unlock];
  return stop;
}

- (void) stopPairing
{
  [_pairing lock];
  _stopsPairing = YES;
  [_pairing unlock];
}

- (void) pairWithServer: (NSString *)address passphrase: (NSString *)p
               showCode: (void (^)(NSString *))showCode done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName], *at = [address copy];
  void (^show)(NSString *) = [showCode copy];

  [_pairing lock];
  _stopsPairing = NO;
  [_pairing unlock];
  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    VaultPairing *pairing = NULL;
    VaultStatus s = vault_pairing_start([at UTF8String], [name UTF8String], &pairing);
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow: 600];

    if (s != VAULT_OK)
      return s;
    NSString *code = string(vault_pairing_code(pairing));

    [self performSelectorOnMainThread: @selector(call:) withObject: ^{ show(code); }
                        waitUntilDone: NO];
    for (;;)
      {
        s = withBytes(p, ^(VaultBytes b) {
          return vault_pairing_finish(pairing, [path fileSystemRepresentation], b, out);
        });
        if ((s != VAULT_OK && s != VAULT_OFFLINE) || *out != NULL)
          break;
        if ([self shouldStopPairing] || [end timeIntervalSinceNow] < 0)
          {
            s = VAULT_NOT_FOUND;
            break;
          }
        [NSThread sleepForTimeInterval: 1];
      }
    vault_pairing_free(pairing);
    return s;
  } done: ^(NSError *error) {
    if ([error code] == VAULT_NOT_FOUND || [error code] == VAULT_REFUSED)
      error = [NSError errorWithDomain: VKErrorDomain code: [error code] userInfo:
        @{NSLocalizedDescriptionKey: @"Nobody typed the code in time. Start again for a new one."}];
    else if ([error code] == VAULT_BAD_ARGUMENT)
      error = [self notAnAddress];
    else if ([error code] == VAULT_OFFLINE)
      error = serverError(VAULT_OFFLINE, @"");
    done(error);
  }];
}

- (void) call: (void (^)(void))what
{
  what();
}

#pragma mark Vaults and people

/* Which people recovery let in that this person knows about. */
- (NSSet *) knownRecovered
{
  VaultText *t = NULL;
  NSString *all = vault_setting(_session, [knownKey UTF8String], &t) == VAULT_OK
    ? string(vault_text_bytes(t)) : @"";

  vault_text_free(t);
  return [NSSet setWithArray: [all componentsSeparatedByString: @" "]];
}

static NSString *
knownAs(NSString *vault, NSString *person)
{
  return [NSString stringWithFormat: @"%@/%@", vault, person];
}

- (void) readVaults
{
  VaultVaults *all = NULL;
  NSMutableArray *found = [NSMutableArray array];
  NSSet *known;

  if (_session == NULL || vault_vaults(_session, &all) != VAULT_OK)
    return;
  known = [self knownRecovered];
  for (size_t i = 0; i < vault_vaults_count(all); i++)
    {
      VaultInfo r;
      VKVaultInfo *v = [VKVaultInfo new];
      NSMutableArray *people = [NSMutableArray array];

      if (vault_vaults_row(all, i, &r) != VAULT_OK)
        continue;
      v.key = keyOf(r.id);
      v.isPrivate = r.is_private;
      v.name = r.is_private ? @"Private" : string(r.name);
      if ([v.name length] == 0)
        v.name = @"Without a name";
      v.isOwner = r.is_owner && !r.has_left;
      v.hasLeft = r.has_left;
      v.count = (NSInteger)r.entries;
      v.problem = r.stopped.data == NULL ? @"" : [NSString stringWithFormat:
        @"“%@” isn’t syncing, because something in it on the server doesn’t check out."
        @" What’s here is kept. Tell the server’s administrator.", v.name];
      for (size_t j = 0; j < r.members; j++)
        {
          VaultMember m;
          VKPerson *p = [VKPerson new];

          if (vault_vaults_member(all, i, j, &m) != VAULT_OK)
            continue;
          p.code = string(m.code);
          p.role = (VKRole)m.role;
          p.isMe = m.is_this;
          p.hasName = m.name.length > 0;
          p.name = p.isMe ? @"You" : p.hasName ? string(m.name) : @"Not named yet";
          p.wasRecovered = m.was_recovered;
          if (p.role == VKRoleRecovery)
            {
              v.recovery = p;
              continue;
            }
          [people addObject: p];
          if (p.wasRecovered && !p.isMe && ![known containsObject: knownAs(v.key, p.code)])
            v.recoveryWasUsed = YES;
        }
      [people sortUsingComparator: ^NSComparisonResult(VKPerson *x, VKPerson *y) {
        if (x.isMe != y.isMe)
          return x.isMe ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult c = [folded(x.name) compare: folded(y.name)];
        return c != NSOrderedSame ? c : [x.code compare: y.code];
      }];
      v.people = people;
      [found addObject: v];
    }
  vault_vaults_free(all);
  [found sortUsingComparator: ^NSComparisonResult(VKVaultInfo *x, VKVaultInfo *y) {
    if (x.isPrivate != y.isPrivate)
      return x.isPrivate ? NSOrderedAscending : NSOrderedDescending;
    NSComparisonResult c = [folded(x.name) compare: folded(y.name)];
    return c != NSOrderedSame ? c : [x.key compare: y.key];
  }];
  _vaults = found;
}

- (NSArray *) vaults
{
  return _vaults;
}

- (VKVaultInfo *) vaultForKey: (NSString *)key
{
  for (VKVaultInfo *v in _vaults)
    if ([v.key isEqual: key])
      return v;
  return nil;
}

- (NSString *) personCode
{
  VaultText *t = NULL;
  NSString *code = _session != NULL && vault_person_code(_session, &t) == VAULT_OK
    ? string(vault_text_bytes(t)) : @"";

  vault_text_free(t);
  return code;
}

static NSError *
saying(VaultStatus s, NSString *what)
{
  return [NSError errorWithDomain: VKErrorDomain code: s
                         userInfo: @{NSLocalizedDescriptionKey: what}];
}

/* What went wrong with a vault, or nil if this has no better words for it. */
static NSError *
vaultError(VaultStatus s)
{
  if (s == VAULT_EXISTS)
    return saying(s, @"There’s already a vault with that name.");
  if (s == VAULT_BAD_ARGUMENT)
    return saying(s, @"Give it a name of up to 80 letters.");
  if (s == VAULT_READ_ONLY)
    return saying(s, @"Only an owner of the vault can do that.");
  return nil;
}

- (NSString *) makeVault: (NSString *)name error: (NSError **)error
{
  __block VaultID made;
  VaultStatus s = _session == NULL ? VAULT_LOCKED : withBytes(name, ^(VaultBytes b) {
    return vault_new_vault(self->_session, b, &made);
  });

  if (!check(s, error))
    {
      if (error != NULL && s != VAULT_READ_ONLY)
        *error = vaultError(s) ?: *error;
      return nil;
    }
  [self reload];
  [_sync wake];
  [self say: [NSString stringWithFormat: @"Made %@.", [self vaultForKey: keyOf(made)].name]];
  return keyOf(made);
}

- (NSString *) moveKey: (NSString *)key toVault: (NSString *)vault error: (NSError **)error
{
  VaultID i = idOf(key), to = idOf(vault), new;
  NSString *title = @"";
  VaultStatus s = _session == NULL ? VAULT_LOCKED : vault_move(_session, &i, &to, &new);

  for (VKRow *r in _all)
    if ([r.key isEqual: key])
      title = r.title;
  if (!check(s, error))
    {
      if (error != NULL && s == VAULT_REFUSED)
        *error = saying(s, @"It has two values for something. Choose one first.");
      return nil;
    }
  [self reload];
  [_sync wake];
  [self say: [NSString stringWithFormat: @"Moved %@ to %@.", title,
    [self vaultForKey: vault].name]];
  return keyOf(new);
}

- (BOOL) callPerson: (NSString *)code name: (NSString *)name error: (NSError **)error
{
  VaultStatus s;

  name = [name stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  s = _session == NULL ? VAULT_LOCKED : withBytes(code, ^(VaultBytes c) {
    return withBytes(name, ^(VaultBytes n) { return vault_name_person(self->_session, c, n); });
  });
  if (!check(s, error))
    return NO;
  [self readVaults];
  [self changed];
  return YES;
}

- (BOOL) knowWhyRecoveryWasUsedIn: (NSString *)vault error: (NSError **)error
{
  NSMutableSet *known;
  NSMutableArray *kept = [NSMutableArray array];
  VaultStatus s;

  if (_session == NULL)
    return check(VAULT_LOCKED, error);
  known = [[self knownRecovered] mutableCopy];
  for (VKPerson *p in [self vaultForKey: vault].people)
    if (p.wasRecovered)
      [known addObject: knownAs(vault, p.code)];
  /* Someone who's let in this way again later is news again. */
  for (VKVaultInfo *v in _vaults)
    for (VKPerson *p in v.people)
      if (p.wasRecovered && [known containsObject: knownAs(v.key, p.code)])
        [kept addObject: knownAs(v.key, p.code)];
  s = withBytes([kept componentsJoinedByString: @" "], ^(VaultBytes b) {
    return vault_set_setting(self->_session, [knownKey UTF8String], b);
  });
  if (!check(s, error))
    return NO;
  [self readVaults];
  [self changed];
  return YES;
}

/* As -ask:done:, for what changes a vault or who's in it. */
- (void) askAboutVault: (VKJob)job done: (VKDone)done
{
  __block NSString *why = @"";

  [self ask: ^(VaultServer *server) {
    VaultStatus s = job(server);
    VaultText *t = NULL;

    if (s == VAULT_REFUSED && vault_server_reason(server, &t) == VAULT_OK)
      why = string(vault_text_bytes(t));
    vault_text_free(t);
    return s;
  } done: ^(NSError *error) {
    VaultStatus s = (VaultStatus)[error code];

    if (error != nil && [why isEqual: @"code"])
      error = saying(s, @"That isn’t a whole code. It has 20 letters and numbers.");
    else if (error != nil && [why isEqual: @"not-found"])
      error = saying(s, @"Nobody on this server has that code. Check it with them.");
    else if (error != nil && [why isEqual: @"role"])
      error = saying(s, @"The company’s recovery code goes with recovery, and nobody else’s does.");
    else if (error != nil)
      error = vaultError(s) ?: error;
    /* It may be half done, for example if the server went away at the end. */
    if (self->_session != NULL)
      [self reload];
    done(error);
  }];
}

- (void) letPerson: (NSString *)code named: (NSString *)name as: (VKRole)role
         intoVault: (NSString *)vault done: (VKDone)done
{
  VaultID to = idOf(vault);
  NSString *typed = [code copy], *called = [name stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];

  if ([called length] == 0)
    {
      done(saying(VAULT_BAD_ARGUMENT, @"Say what you call them, so you’ll know who it is."));
      return;
    }
  [self askAboutVault: ^(VaultServer *server) {
    return withBytes(typed, ^(VaultBytes c) {
      return withBytes(called, ^(VaultBytes n) {
        return vault_server_share(server, &to, c, (VaultRole)role, n);
      });
    });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_EXISTS)
      error = saying(VAULT_EXISTS, @"That’s your own code. Ask them for theirs.");
    done(error);
  }];
}

- (void) removePerson: (NSString *)code fromVault: (NSString *)vault
                 done: (void (^)(NSArray<VKRow *> *, NSError *))done
{
  VaultID from = idOf(vault);
  NSString *who = [code copy], *key = [vault copy];

  [self askAboutVault: ^(VaultServer *server) {
    return withBytes(who, ^(VaultBytes c) { return vault_server_unshare(server, &from, c); });
  } done: ^(NSError *error) {
    if (error != nil)
      {
        done(nil, error);
        return;
      }
    [self findSeen: ^(NSArray *all, NSError *why) {
      done([all filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat: @"vaultKey == %@", key]], why);
    }];
  }];
}

- (void) renameVault: (NSString *)vault to: (NSString *)name done: (VKDone)done
{
  VaultID i = idOf(vault);
  NSString *new = [name copy];

  [self askAboutVault: ^(VaultServer *server) {
    return withBytes(new, ^(VaultBytes b) { return vault_server_rename_vault(server, &i, b); });
  } done: done];
}

- (void) findSeen: (void (^)(NSArray<VKRow *> *, NSError *))done
{
  __block VaultHealth *h = NULL;

  [self aside: ^(VaultServer *server) {
    return vault_server_seen(server, &h);
  } done: ^(VaultStatus s) {
    NSMutableSet *keys = [NSMutableSet set];
    NSMutableArray *rows = [NSMutableArray array];
    NSError *error = nil;

    for (size_t i = 0; i < vault_health_count(h); i++)
      {
        VaultRisk r;

        if (vault_health_row(h, i, &r) == VAULT_OK)
          [keys addObject: keyOf(r.id)];
      }
    vault_health_free(h);
    for (VKRow *r in self->_all)
      if ([keys containsObject: r.key])
        [rows addObject: r];
    if (check(s, &error))
      done(rows, nil);
    else
      done(nil, error);
  }];
}

- (BOOL) forgetSeen: (NSString *)key error: (NSError **)error
{
  VaultID i = idOf(key);

  return check(_session == NULL ? VAULT_LOCKED : vault_forget_seen(_session, &i), error);
}

#pragma mark Work accounts

static NSError *
signInError(VaultStatus s, NSString *why)
{
  if (s == VAULT_REFUSED && [why isEqual: @"sign-in-stopped"])
    return saying(s, @"Nobody signed in in time. Nothing was changed.");
  if (s == VAULT_REFUSED && [why isEqual: @"sign-in-admission-denied"])
    return saying(s, @"That account may not use this server. Its administrator decides"
      @" who may.");
  if (s == VAULT_REFUSED && [why isEqual: @"linked"])
    return saying(s, @"That account goes with another vault on this server. Sign in with the"
      @" one you used before.");
  if (s == VAULT_REFUSED && [why hasPrefix: @"sign-in-"])
    return saying(s, @"The sign-in didn’t work. Try again, or ask the server’s administrator.");
  if (s == VAULT_REFUSED && [why isEqual: @"code"])
    return saying(s, @"The sign-in took too long to come back. Try again.");
  return serverError(s, why);
}

- (BOOL) isSigningIn
{
  return _signIn != NULL;
}

- (void) stopSignIn
{
  if (_signIn != NULL)
    vault_sign_in_stop(_signIn);
}

- (void) signInTo: (NSString *)address fingerprint: (NSString *)print
             open: (void (^)(NSString *))open done: (VKDone)done
{
  VaultServer *handle = NULL;
  VaultSignIn *flow = NULL;
  VaultStatus s = _session == NULL ? VAULT_LOCKED
    : _signIn != NULL ? VAULT_IN_USE : vault_server_new(_session, &handle);
  __block NSString *why = @"";

  if (s == VAULT_OK)
    s = vault_sign_in_start(handle, [address UTF8String], [print UTF8String], &flow);
  vault_server_free(handle);
  if (s != VAULT_OK)
    {
      done(s == VAULT_BAD_ARGUMENT ? [self notAnAddress]
        : s == VAULT_IN_USE ? saying(s, @"You’re signing in already, in your browser.")
        : signInError(s, @""));
      return;
    }
  _signIn = flow;
  open(string(vault_sign_in_url(flow)));
  /* Not on the thread that syncs: it would stand still until it's done. */
  [self aside: ^(VaultServer *server) {
    VaultStatus r = vault_sign_in_finish(server, flow);
    VaultText *t = NULL;

    if (r != VAULT_OK && vault_server_reason(server, &t) == VAULT_OK)
      why = string(vault_text_bytes(t));
    vault_text_free(t);
    return r;
  } done: ^(VaultStatus r) {
    self->_signIn = NULL;
    vault_sign_in_free(flow);
    if (r == VAULT_OK && self->_session != NULL)
      {
        [self readAddress];
        self->_syncState = VKSyncStarting;
        self->_syncProblem = @"";
        [self->_sync wake];
      }
    done(signInError(r, why));
    [self changed];
  }];
  [self changed];
}

#pragma mark The status bar

- (NSString *) message
{
  return _message;
}

- (NSString *) reminder
{
  if (_session == NULL)
    return @"";
  /* Whatever is being asked has the vault, so don't wait for it here. */
  if (_working > 0)
    return @"Asking the server…";
  if (_secondsLeft > 0)
    return [NSString stringWithFormat: @"Locks in %ld seconds", (long)_secondsLeft];
  if (_syncState == VKSyncStopped || _syncState == VKSyncRestored
      || _syncState == VKSyncSignIn)
    return [self syncText];
  if (![self hasRecoveryCode])
    return @"No recovery code yet";
  if (_syncState != VKSyncNone)
    return [self syncText];
  if (![self hasSavedCopy])
    return @"No saved copy yet";
  return @"";
}

@end

void
VKProtectProcess(void)
{
  (void)vault_protect_process();
}
