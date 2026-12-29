#import "VKPrivate.h"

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
      case VKFieldNetwork: return @"Network name";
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

#pragma mark -

@interface VKRow ()
@property (readwrite) NSString *key, *title, *username, *category, *network, *site;
@property (readwrite) VKKind kind;
@property (readwrite) BOOL needsChoice, isDraft, hasCode, hasPassword;
@property (readwrite) NSString *vaultKey, *vaultName;
@property NSString *foldedTitle;
@end

/* What a search looks through is in memory of our own, so that it can be wiped. */
@implementation VKRow
{
  char *_folded;
  size_t _size;
}

/* -UTF8String would leave a copy that nobody can wipe. */
- (void) fold: (NSArray<NSString *> *)parts
{
  NSMutableArray<NSString *> *all = [NSMutableArray array];
  char *at;

  /* Folding can make it longer, so it's measured afterwards. */
  _size = 1;
  for (NSString *p in parts)
    {
      NSString *f = VKFolded(p);

      [all addObject: f];
      _size += [f lengthOfBytesUsingEncoding: NSUTF8StringEncoding] + 1;
    }
  _folded = at = calloc(1, _size);
  for (NSString *f in all)
    {
      size_t left = _size - (size_t)(at - _folded);

      if (at == NULL || left < 2)
        return;
      if ([f length] > 0 && [f getCString: at maxLength: left - 1 encoding: NSUTF8StringEncoding])
        at += strlen(at);
      *at++ = '\n';
    }
}

- (BOOL) has: (const char *)word
{
  return _folded != NULL && word != NULL && strstr(_folded, word) != NULL;
}

- (void) dealloc
{
  volatile char *p = _folded;

  for (size_t i = 0; p != NULL && i < _size; i++)
    p[i] = 0;
  free(_folded);
}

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
@property (readwrite) BOOL isCodes;
@property (readwrite) NSArray *lines;
@end
@implementation VKReport

- (NSArray *) summary
{
  NSString *what = _isCodes ? (_added == 1 ? @"code was" : @"codes were") : _added == 1 ? @"entry was" : @"entries were";
  NSMutableArray *a = [NSMutableArray array];

  [a addObject: _added == 0 ? @"Nothing new was added."
    : [NSString stringWithFormat: @"%ld %@ added.", (long)_added, what]];
  if (_already > 0)
    [a addObject: [NSString stringWithFormat: _already == 1 ? @"%ld was here already, so it was left alone."
      : @"%ld were here already, so they were left alone.", (long)_already]];
  return a;
}

@end

NSString *const VKCodeAdvice = @"A code in the same vault as its password still helps if a site loses your password."
  @" It doesn’t help against someone who can open your vault. If you want the two apart, keep your codes in another app.";

@interface VKCode ()
- (instancetype) initWithRow: (VKRow *)row vault: (VKVault *)vault;
/* One that counts has another code now. */
- (void) forget;
@end

@implementation VKCode
{
  __weak VKVault *_vault;
  NSTimeInterval _until;      /* when to look again: 0 for one that counts, -1 for now */
  NSInteger _lasts;
}
@synthesize text = _text, left = _left, part = _part;

- (instancetype) initWithRow: (VKRow *)row vault: (VKVault *)vault
{
  if ((self = [super init]) == nil)
    return nil;
  _row = row;
  _vault = vault;
  _text = @"";
  [self forget];
  return self;
}

- (void) forget
{
  _until = -1;
}

/* A search can find a thousand. Only those that are shown are worked out. */
- (void) ready
{
  if (_until < 0)
    [self refresh];
}

- (NSString *) text { [self ready]; return _text; }
- (NSInteger) left { [self ready]; return _left; }
- (double) part { [self ready]; return _part; }

- (void) refresh
{
  NSTimeInterval now = floor([[NSDate date] timeIntervalSince1970]);

  if (_until != 0 && now >= _until)
    {
      NSString *c = [_vault codeForKey: _row.key left: &_left lasts: &_lasts];

      _until = c != nil && _left > 0 ? now + (double)_left : 0;
      _text = c == nil ? @"Not a kind Vault knows" : [c length] == 0 ? @"New code"
        : [NSString stringWithFormat: @"%@ %@", [c substringToIndex: [c length] / 2],
            [c substringFromIndex: [c length] / 2]];
    }
  _left = _until > 0 ? (NSInteger)(_until - now) : 0;
  _part = _lasts > 0 ? (double)_left / (double)_lasts : 0;
}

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
        [all addObject: VKText(vault_entry_site(_entry, i))];
      return [all componentsJoinedByString: @", "];
    }
  return VKText([self bytesForField: f]);
}

- (NSString *) codeNow: (NSInteger *)left
{
  VaultText *t = NULL;
  uint32_t n = 0;
  NSString *s;

  if (vault_entry_code(_entry, (uint64_t)time(NULL), &t, &n) != VAULT_OK)
    return nil;
  s = VKText(vault_text_bytes(t));
  vault_text_free(t);
  if (left != NULL)
    *left = (NSInteger)n;
  return s;
}

- (BOOL) codeCounts { return vault_entry_code_kind(_entry) == 2; }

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

static BOOL
same(VaultBytes a, VaultBytes b)
{
  return a.length == b.length && (a.length == 0 || memcmp(a.data, b.data, a.length) == 0);
}

/* "Until 12 Dec". A label has no room for more. */
static NSString *
until(NSTimeInterval seconds, NSDate *now)
{
  NSArray *months = @[@"Jan", @"Feb", @"Mar", @"Apr", @"May", @"Jun", @"Jul", @"Aug", @"Sep", @"Oct", @"Nov", @"Dec"];
  NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay;
  NSDateComponents *a, *b;
  NSString *month;

  if (seconds <= 0)
    return @"Earlier";
  a = [[NSCalendar currentCalendar] components: units fromDate: [NSDate dateWithTimeIntervalSince1970: seconds]];
  b = [[NSCalendar currentCalendar] components: units fromDate: now];
  month = [a month] >= 1 && [a month] <= 12 ? months[(NSUInteger)[a month] - 1] : @"";
  if ([a year] == [b year] && [a month] == [b month] && [a day] == [b day])
    return @"Until today";
  if ([now timeIntervalSince1970] - seconds < 300 * 86400.0)
    return [NSString stringWithFormat: @"Until %ld %@", (long)[a day], month];
  return [NSString stringWithFormat: @"Until %@ %ld", month, (long)[a year]];
}

- (NSArray *) earlier
{
  NSMutableArray *all = [NSMutableArray array];
  NSDate *now = [NSDate date];
  VaultBytes current = vault_entry_text(_entry, VAULT_PASSWORD);

  for (size_t i = 0; i < vault_entry_earlier_count(_entry, VAULT_PASSWORD); i++)
    {
      VKEarlier *e;
      uint64_t t = 0;
      VaultBytes b = vault_entry_earlier(_entry, VAULT_PASSWORD, i, &t);
      BOOL again = same(b, current);

      /* Undo and Restore bring one back, and it's still in the history. */
      for (size_t j = 0; j < i && !again; j++)
        again = same(b, vault_entry_earlier(_entry, VAULT_PASSWORD, j, NULL));
      if (again)
        continue;
      e = [VKEarlier new];
      e.index = (NSInteger)i;
      /* A value carries the time it was set. It lasted until the next one was. */
      t = vault_entry_password_changed(_entry);
      if (i > 0)
        (void)vault_entry_earlier(_entry, VAULT_PASSWORD, i - 1, &t);
      e.when = until((NSTimeInterval)t, now);
      [all addObject: e];
    }
  return all;
}

- (NSString *) earlierPassword: (NSInteger)i
{
  return VKText(vault_entry_earlier(_entry, VAULT_PASSWORD, (size_t)i, NULL));
}

- (NSArray *) choicesForField: (VKField)f
{
  NSMutableArray *all = [NSMutableArray array];

  for (size_t i = 0; i < vault_entry_choice_count(_entry, f); i++)
    [all addObject: VKText(vault_entry_choice(_entry, f, i, NULL))];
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

/* Someone else's network already has its password. */
- (void) turnInto: (VKKind)kind
{
  if (kind != VKKindLogin && [self hasMadePassword])
    [self setText: @"" forField: VKFieldPassword];
  else if (kind == VKKindLogin && _text[@(VKFieldPassword)] == nil)
    [self setText: _made forField: VKFieldPassword];
  _kind = kind;
}

- (BOOL) hasMadePassword
{
  return _made != nil && [_text[@(VKFieldPassword)] isEqual: _made];
}

/* For the encrypted setting that keeps it through a lock. */
- (NSDictionary *) archived
{
  NSMutableDictionary *d = [NSMutableDictionary dictionary];

  for (NSNumber *f in _text)
    d[[f stringValue]] = _text[f];
  d[@"kind"] = @(_kind);
  if (_vaultKey != nil)
    d[@"vault"] = _vaultKey;
  if (_made != nil)
    d[@"made"] = _made;
  return d;
}

static NSDictionary *
readJSON(VaultBytes b)
{
  NSData *json = [NSData dataWithBytesNoCopy: (void *)(uintptr_t)b.data length: b.length
                                freeWhenDone: NO];
  NSDictionary *d = [NSJSONSerialization JSONObjectWithData: json options: 0 error: NULL];

  return [d isKindOfClass: [NSDictionary class]] ? d : nil;
}

static NSMutableDictionary *
waitingIn(VaultBytes b)
{
  NSDictionary *all = readJSON(b)[@"waiting"];
  NSMutableDictionary *d = [NSMutableDictionary dictionary];

  if ([all isKindOfClass: [NSDictionary class]])
    for (NSString *k in all)
      if ([all[k] isKindOfClass: [NSString class]])
        d[k] = all[k];
  return d;
}

+ (instancetype) fromArchived: (VaultBytes)b
{
  NSDictionary *d = readJSON(b);
  VKDraft *draft;

  /* New passwords can be waiting without a draft. */
  if (d[@"kind"] == nil)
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
@property (readwrite) NSArray *sharers;
@property uint32_t same;
@end
@implementation VKRisk

- (NSString *) sharedText
{
  NSUInteger n = [_sharers count];
  NSArray *first = n > 3 ? [_sharers subarrayWithRange: NSMakeRange(0, 2)] : _sharers;
  NSString *last = n > 3 ? [NSString stringWithFormat: @"%lu others", (unsigned long)(n - 2)] : [_sharers lastObject];

  if (n == 0)
    return nil;
  if (n <= 3)
    first = [first subarrayWithRange: NSMakeRange(0, n - 1)];
  return n == 1 ? [NSString stringWithFormat: @"Also used for %@.", last]
    : [NSString stringWithFormat: @"Also used for %@ and %@.", [first componentsJoinedByString: @", "], last];
}

- (NSString *) why
{
  NSMutableArray *a = [NSMutableArray array];

  if (_weak)
    [a addObject: @"Easy to guess."];
  if ([self sharedText] != nil)
    [a addObject: [self sharedText]];
  if (_seen)
    [a addObject: @"Someone who left its vault could still know it."];
  if (_old)
    [a addObject: @"Unchanged for three years."];
  return [a componentsJoinedByString: @" "];
}

@end

@implementation VKDevice
@end

@interface VKPerson ()
@property (readwrite) NSString *code, *name;
@property (readwrite) VKRole role;
@property (readwrite) BOOL isMe, hasName, wasRecovered;
@end
@implementation VKPerson

- (NSString *) about
{
  NSString *role = _role == VKRoleOwner ? @"Owner" : @"Can use and change passwords";

  if (_wasRecovered)
    role = [role stringByAppendingString: @", let in by recovery"];
  return _hasName || _isMe ? role : [NSString stringWithFormat: @"%@\nCode %@", role, _code];
}

- (NSString *) who
{
  return _hasName || _isMe ? _name : [@"the person with code " stringByAppendingString: _code];
}

@end

@interface VKVaultInfo ()
@property (readwrite) NSString *key, *serverKey, *name, *ownName, *problem;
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

NSData *
VKSquares(NSString *text)
{
  __block NSData *d = nil;

  (void)VKWithBytes(text, ^(VaultBytes b) {
    VaultText *t = NULL;
    VaultStatus s = vault_qr(b, &t);

    if (s == VAULT_OK)
      {
        VaultBytes q = vault_text_bytes(t);

        d = [NSData dataWithBytes: q.data length: q.length];
      }
    vault_text_free(t);
    return s;
  });
  return d;
}

@implementation VKCompany
{
  VaultCompany *_company;
  NSArray<VKVaultInfo *> *_vaults;
}

- (instancetype) initWithCompany: (VaultCompany *)c
{
  VaultVaults *all = NULL;
  NSMutableArray *found = [NSMutableArray array];

  if ((self = [super init]) == nil)
    return nil;
  _company = c;
  if (vault_company_vaults(c, &all) != VAULT_OK)
    all = NULL;
  for (size_t i = 0; all != NULL && i < vault_vaults_count(all); i++)
    {
      VaultInfo r;
      VKVaultInfo *v = [VKVaultInfo new];
      NSMutableArray *people = [NSMutableArray array];

      if (vault_vaults_row(all, i, &r) != VAULT_OK || r.is_private || r.has_left)
        continue;
      v.key = VKKeyOf(r.id);
      v.ownName = VKText(r.name);
      if ([v.ownName length] == 0)
        v.ownName = @"Without a name";
      v.name = v.ownName;
      for (size_t j = 0; j < r.members; j++)
        {
          VaultMember m;
          VKPerson *p = [VKPerson new];

          if (vault_vaults_member(all, i, j, &m) != VAULT_OK || m.role == VAULT_RECOVERY)
            continue;
          p.code = p.name = VKText(m.code);
          p.role = (VKRole)m.role;
          p.wasRecovered = m.was_recovered;
          [people addObject: p];
        }
      v.people = people;
      [found addObject: v];
    }
  vault_vaults_free(all);
  _vaults = [found sortedArrayUsingComparator: ^NSComparisonResult(VKVaultInfo *x, VKVaultInfo *y) {
    return [VKFolded(x.name) compare: VKFolded(y.name)];
  }];
  return self;
}

- (void) dealloc { vault_company_free(_company); }
- (VaultCompany *) company { return _company; }

- (NSString *) code
{
  VaultText *t = NULL;
  NSString *s = vault_company_code(_company, &t) == VAULT_OK ? VKText(vault_text_bytes(t)) : @"";

  vault_text_free(t);
  return s;
}

- (NSString *) pieceAtIndex: (NSInteger)i
{
  VaultText *t = NULL;
  NSString *s = i >= 0 && vault_company_piece(_company, (size_t)i, &t) == VAULT_OK
    ? VKText(vault_text_bytes(t)) : @"";

  vault_text_free(t);
  return s;
}

- (NSInteger) pieceCount
{
  NSInteger n = 0;
  VaultText *t = NULL;

  while (vault_company_piece(_company, (size_t)n, &t) == VAULT_OK)
    {
      vault_text_free(t);
      n++;
    }
  return n;
}

- (NSArray *) people
{
  NSMutableDictionary *all = [NSMutableDictionary dictionary];

  for (VKVaultInfo *v in _vaults)
    for (VKPerson *p in v.people)
      if (all[p.code] == nil)
        all[p.code] = p;
  return [[all allValues] sortedArrayUsingComparator: ^NSComparisonResult(VKPerson *x, VKPerson *y) {
    return [x.code compare: y.code];
  }];
}

- (NSArray *) vaultsOf: (VKPerson *)person
{
  NSMutableArray *found = [NSMutableArray array];

  for (VKVaultInfo *v in _vaults)
    if ([[v.people valueForKey: @"code"] containsObject: person.code])
      [found addObject: v];
  return found;
}

+ (BOOL) isPiece: (NSString *)text
{
  __block BOOL is = NO;

  (void)VKWithBytes(text, ^(VaultBytes b) {
    is = vault_company_is_piece(b);
    return VAULT_OK;
  });
  return is;
}

@end

@implementation VKWaitingPage
{
  VaultSend *_send;
}

- (instancetype) initWithSend: (VaultSend *)s
{
  if ((self = [super init]) != nil)
    _send = s;
  return self;
}

- (void) dealloc { vault_send_free(_send); }
- (VaultSend *) send { return _send; }
- (NSString *) words { return VKText(vault_send_words(_send)); }
- (NSString *) address { return VKPageAddress(VKText(vault_send_address(_send))); }

@end

NSString *
VKPageAddress(NSString *address)
{
  /* http is only for a server on this computer, in tests. */
  return [([address hasPrefix: @"https://"] ? [address substringFromIndex: 8] : address)
    stringByAppendingString: @"/get"];
}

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

- (VaultAsking *) asking
{
  return _asking;
}

- (NSString *) name
{
  return VKText(vault_asking_name(_asking));
}
@end

static NSString *const draftKey = @"draft";
static NSString *const waitingKey = @"waiting";        /* in the draft's setting */
static NSString *const knownKey = @"recovery-known";   /* codes, by vault */
static const NSUInteger undoMost = 50;

/* Something that Undo takes back. */
@interface VKUndo : NSObject
@property VaultUndo change;
@property VaultMoved move;
@property BOOL isMove;
@end
@implementation VKUndo
@end

@implementation VKVault
{
  BOOL _onlyReads;               /* for filling in */
  VaultSession *_session;
  VaultHello *_hello;         /* the held key, until the app ends */
  BOOL _hasHello;
  NSString *_tool;
  NSMutableDictionary *_waiting;  /* new passwords, by entry */
  BOOL _undoes;               /* _message is about the newest undo */
  NSArray *_all;              /* VKRow, sorted, for _showsDeleted */
  NSArray *_shown;            /* after the search, with the draft */
  NSInteger _live;            /* entries that aren't deleted */
  NSMutableDictionary *_given;  /* the last code of those that count, by key */
  NSMutableArray *_undo;      /* VKUndo */
  NSString *_message;
  NSDate *_saidAt;
  NSDate *_lastSeen;
  NSInteger _secondsLeft;     /* shown when under a minute */
  BOOL _locksNext;            /* asked to lock while it was being opened */
  NSUInteger _working;        /* things asked of a server */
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
  for (VKServer *v in _servers)
    [v stop];
  vault_session_free(_session);
  vault_hello_free(_hello);
}

- (void) forget
{
  _given = nil;
  _servers = @[];
  _working = 0;
  _all = @[];
  _shown = @[];
  _live = 0;
  _undo = [NSMutableArray array];
  _message = @"";
  _undoes = NO;
  _search = @"";
  _showsDeleted = NO;
  _draft = nil;
  _waiting = [NSMutableDictionary dictionary];
  _secondsLeft = 0;
  _vaults = @[];
  _shownVault = nil;
}

+ (NSString *) defaultPath
{
#ifdef __APPLE__
  NSString *data = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
    NSUserDomainMask, YES) firstObject];
#elif defined(_WIN32)
  /* This computer's own folder, which Windows doesn't copy to others. */
  NSString *data = [[[NSProcessInfo processInfo] environment] objectForKey: @"LOCALAPPDATA"];
#else
  NSString *data = [[[NSProcessInfo processInfo] environment] objectForKey: @"XDG_DATA_HOME"];

  if (![data isAbsolutePath])
    data = [NSHomeDirectory() stringByAppendingPathComponent: @".local/share"];
#endif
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

- (void) arrived
{
  _isArriving = YES;
  [self changed];
  _isArriving = NO;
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
  _onlyReads = NO;
  if (!_hasHello)
    [NSThread detachNewThreadSelector: @selector(lookForHello) toTarget: self withObject: nil];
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
  if (VKCheck(s, &error))
    {
      VaultText *kept = NULL;

      _session = [result[1] pointerValue];
      if (vault_setting(_session, [draftKey UTF8String], &kept) == VAULT_OK)
        {
          _draft = [VKDraft fromArchived: vault_text_bytes(kept)];
          _waiting = waitingIn(vault_text_bytes(kept));
        }
      vault_text_free(kept);
      kept = NULL;
      _lockAfter = 300;
      if (vault_setting(_session, "lock-after", &kept) == VAULT_OK)
        _lockAfter = MIN(MAX([VKText(vault_text_bytes(kept)) integerValue], 60), 3600);
      vault_text_free(kept);
      [self userIsHere];
      [self readServers];
      [self reload];
      for (NSString *k in _waiting)
        if ([[self titleOf: k] length] > 0)
          [self say: [NSString stringWithFormat: @"The new password for %@ isn’t in use yet.", [self titleOf: k]]];
    }
  ((VKDone)result[2])(error);
  [self changed];
  if (s == VAULT_LOCKED)
    [[NSNotificationCenter defaultCenter] postNotificationName: VKVaultDidLockNotification
                                                        object: self];
}

- (NSString *) deviceName
{
  return _deviceName ?: [[NSProcessInfo processInfo] hostName] ?: @"";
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
    return VKWithBytes(p, ^(VaultBytes b) {
      return vault_create(VKPath(path), b, [name UTF8String], out);
    });
  } done: done];
}

- (void) unlockWithPassphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path;

  [self openWith: ^(VaultSession **out) {
    return VKWithBytes(p, ^(VaultBytes b) {
      return vault_unlock(VKPath(path), b, out);
    });
  } done: done];
}

- (BOOL) takesPIN
{
  return _session == NULL && !_isBusy && vault_takes_pin(VKPath(_path));
}

- (void) unlockWithPIN: (NSString *)pin done: (VKDone)done
{
  NSString *path = _path;

  [self openWith: ^(VaultSession **out) {
    return VKWithBytes(pin, ^(VaultBytes b) {
      return vault_unlock_pin(VKPath(path), b, out);
    });
  } done: ^(NSError *error) {
    done([error code] == VAULT_WRONG_KEY ? VKSaying(VAULT_WRONG_KEY, @"That isn’t the right PIN.") : error);
  }];
}

- (BOOL) takesHeldKey { return _session == NULL && !_isBusy && vault_takes_held(VKPath(_path)); }
- (BOOL) isHeld { return _session != NULL && vault_is_held(_session); }

- (void) holdKeyWithPassphrase: (NSString *)passphrase done: (void (^)(NSMutableData *, NSError *))done
{
  NSString *now = [passphrase copy];
  __block VaultText *t = NULL;

  [self aside: ^(VaultServer *server) {
    return VKWithBytes(now, ^(VaultBytes b) { return vault_server_hold(server, b, &t); });
  } at: nil done: ^(VaultStatus s) {
    NSError *error = nil;
    BOOL ok = VKCheck(s, &error);

    done(ok ? [NSMutableData dataWithBytes: vault_text_bytes(t).data length: vault_text_bytes(t).length]
            : nil, error);
    vault_text_free(t);
  }];
}

- (BOOL) letGoOfKey: (NSError **)error { return VKCheck(vault_let_go(_session), error); }

/* ---- Windows Hello ---- */

- (BOOL) canUseHello { return _hasHello; }
- (BOOL) takesHello { return _hasHello && _hello != NULL && [self takesHeldKey]; }

- (void) lookForHello
{
  @autoreleasepool
    {
      if (vault_has_hello())
        [self performSelectorOnMainThread: @selector(foundHello) withObject: nil waitUntilDone: NO];
    }
}

- (void) foundHello
{
  _hasHello = YES;
  [self changed];
}

- (void) keepForHelloWithPassphrase: (NSString *)passphrase done: (VKDone)done
{
  NSString *now = [passphrase copy];
  __block VaultHello *hello = NULL;

  [self aside: ^(VaultServer *server) {
    __block VaultText *t = NULL;
    VaultStatus s = VKWithBytes(now, ^(VaultBytes b) { return vault_server_hold(server, b, &t); });

    if (s == VAULT_OK)
      s = vault_hello_keep(vault_text_bytes(t), &hello);
    vault_text_free(t);
    return s;
  } at: nil done: ^(VaultStatus s) {
    NSError *error = nil;

    if (s == VAULT_OK && (self->_session == NULL || self->_isBusy))
      {
        /* It locked meanwhile, and the one from before may be in use. */
        vault_hello_free(hello);
        s = VAULT_LOCKED;
      }
    if (VKCheck(s, &error))
      {
        vault_hello_free(self->_hello);
        self->_hello = hello;
      }
    done(error);
  }];
}

- (void) unlockWithHello: (VKDone)done
{
  NSString *path = _path;
  VaultHello *hello = _hello;

  if (hello == NULL || _session != NULL || _isBusy)
    return;
  /* It's freed only while the vault is open and idle, or with us. */
  [self openWith: ^(VaultSession **out) {
    return vault_unlock_hello(VKPath(path), hello, out);
  } done: ^(NSError *error) {
    done([error code] == VAULT_WRONG_KEY
      ? VKSaying(VAULT_WRONG_KEY, @"Type your passphrase this time.") : error);
  }];
}

- (BOOL) stopUsingHello: (NSError **)error
{
  if (![self letGoOfKey: error])
    return NO;
  vault_hello_free(_hello);
  _hello = NULL;
  [NSThread detachNewThreadSelector: @selector(forgetHello) toTarget: self withObject: nil];
  return YES;
}

- (void) forgetHello { vault_hello_forget(); }

- (void) openWithHeldKey: (NSMutableData *)key by: (VaultStatus (*)(const char *, VaultBytes, VaultSession **))way
                    done: (VKDone)done
{
  NSString *path = _path;

  [self openWith: ^(VaultSession **out) {
    VaultBytes b = { [key bytes], [key length] };
    VaultStatus s = way(VKPath(path), b, out);

    /* Something was being written. That takes a moment. */
    return s == VAULT_IN_USE ? way(VKPath(path), b, out) : s;
  } done: ^(NSError *error) {
    if ([key length] > 0)          /* GNUstep refuses to wipe nothing */
      [key resetBytesInRange: NSMakeRange(0, [key length])];
    done([error code] == VAULT_WRONG_KEY
      ? VKSaying(VAULT_WRONG_KEY, @"Type your passphrase this time.") : error);
  }];
}

- (void) unlockWithHeldKey: (NSMutableData *)key done: (VKDone)done
{
  [self openWithHeldKey: key by: vault_unlock_held done: done];
}

- (void) openToFillWithHeldKey: (NSMutableData *)key done: (VKDone)done
{
  if (_session != NULL || _isBusy)
    return;
  [self openWithHeldKey: key by: vault_open_to_fill done: done];
  _onlyReads = YES;              /* before it's open: that ends on this thread */
}

- (NSArray *) codesMatching: (NSString *)words
{
  NSMutableArray *a = [NSMutableArray array];
  NSArray *want = [[VKFolded(words ?: @"") componentsSeparatedByCharactersInSet:
    [NSCharacterSet whitespaceCharacterSet]]
    filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"length > 0"]];

  for (VKRow *r in words == nil ? [self rows] : _all)
    {
      BOOL all = r.hasCode;

      for (NSString *w in want)
        all = all && [r has: [w UTF8String]];
      if (all)
        [a addObject: [[VKCode alloc] initWithRow: r vault: self]];
    }
  return a;
}

- (BOOL) copyCode: (VKCode *)code error: (NSError **)error
{
  BOOL ok = [self copyField: VKFieldOneTimeCode ofKey: code.row.key error: error];

  [code forget];
  return ok;
}

- (NSString *) codeForKey: (NSString *)key left: (NSInteger *)left lasts: (NSInteger *)lasts
{
  VaultID i = VKIDOf(key);
  VaultText *t = NULL;
  uint32_t n = 0, all = 0;
  NSString *s;

  if (_session == NULL || vault_code_now(_session, &i, (uint64_t)time(NULL), &t, &n, &all) != VAULT_OK)
    return nil;
  s = VKText(vault_text_bytes(t));
  vault_text_free(t);
  if (left != NULL)
    *left = (NSInteger)n;
  if (lasts != NULL)
    *lasts = (NSInteger)all;
  return [s length] > 0 ? s : _given[key] ?: @"";
}

static NSString *
taken(VaultText *t)
{
  NSString *s = t == NULL ? nil : VKText(vault_text_bytes(t));

  vault_text_free(t);
  return s;
}

+ (NSString *) textInPicture: (NSData *)grey width: (NSInteger)width
{
  VaultText *t = NULL;

  if (width <= 0)
    return nil;
  (void)vault_read_squares([grey bytes], (size_t)width, [grey length] / (size_t)width, &t);
  return taken(t);
}

+ (NSString *) copiedCodesWithDecoder: (NSString *(^)(NSData *))decode
{
  VaultText *t = NULL, *codes = NULL;
  NSString *s;

  if (vault_pasted_picture(&t) == VAULT_OK)
    {
      VaultBytes b = vault_text_bytes(t);

      if (vault_read_bitmap(b, &codes) == VAULT_UNREADABLE)
        s = decode([NSData dataWithBytesNoCopy: (void *)b.data length: b.length freeWhenDone: NO]);
      else
        s = taken(codes);
      vault_text_free(t);
      return s;
    }
  if (vault_pasted(false, &t) != VAULT_OK)
    return nil;
  s = taken(t);
  return [s rangeOfString: @"otpauth" options: NSCaseInsensitiveSearch].location == NSNotFound ? nil : s;
}

- (NSArray *) loginsToSuggest
{
  VaultList *list = NULL;
  NSMutableArray *rows = [NSMutableArray array];

  if (_session != NULL && vault_list(_session, false, &list) == VAULT_OK)
    for (size_t i = 0; i < vault_list_count(list); i++)
      {
        VaultRow r;
        VKRow *row = [VKRow new];

        if (vault_list_row(list, i, &r) != VAULT_OK || r.kind != VAULT_LOGIN
            || r.site.length == 0 || r.username.length == 0)
          continue;
        row.key = VKKeyOf(r.id);
        row.kind = VKKindLogin;
        row.site = VKText(r.site);
        row.username = VKText(r.username);
        row.hasCode = r.has_code;
        row.hasPassword = r.has_password;
        [rows addObject: row];
      }
  vault_list_free(list);
  return rows;
}

- (NSArray *) rowsForPage: (NSString *)page
{
  VaultList *list = NULL;
  NSMutableArray *rows = [NSMutableArray array];
  const char *text = [page UTF8String] ?: "";
  VaultBytes b = { (const uint8_t *)text, strlen(text) };

  if (vault_list_for_page(_session, b, &list) == VAULT_OK)
    for (size_t i = 0; i < vault_list_count(list); i++)
      {
        VaultRow r;
        VKRow *row = vault_list_row(list, i, &r) == VAULT_OK ? [self rowForKey: VKKeyOf(r.id)] : nil;

        if (row != nil)
          [rows addObject: row];
      }
  vault_list_free(list);
  return rows;
}

- (BOOL) canHavePIN { return vault_has_chip(); }
- (BOOL) hasPIN { return _session != NULL && vault_has_pin(_session); }

- (void) choosePIN: (NSString *)pin passphrase: (NSString *)passphrase done: (VKDone)done
{
  NSString *new = [pin copy], *now = [passphrase copy];

  [self aside: ^(VaultServer *server) {
    return VKWithBytes(now, ^(VaultBytes a) {
      return VKWithBytes(new, ^(VaultBytes b) {
        return vault_server_set_pin(server, a, b);
      });
    });
  } at: nil done: ^(VaultStatus s) {
    NSError *error = nil;

    (void)VKCheck(s, &error);
    done(error);
  }];
}

- (BOOL) removePIN: (NSError **)error
{
  return VKCheck(_session != NULL ? vault_drop_pin(_session) : VAULT_LOCKED, error);
}

- (void) restoreCopy: (NSString *)copy recoveryCode: (NSString *)code
          passphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName];

  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    return VKWithBytes(code, ^(VaultBytes c) {
      return VKWithBytes(p, ^(VaultBytes b) {
        return vault_restore_copy(VKPath(path),
                                  VKPath(copy), c, b,
                                  [name UTF8String], out);
      });
    });
  } done: done];
}

- (void) recoverWithCode: (NSString *)code newPassphrase: (NSString *)p done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName];

  [self openWith: ^(VaultSession **out) {
    return VKWithBytes(code, ^(VaultBytes c) {
      return VKWithBytes(p, ^(VaultBytes b) {
        return vault_recover_here(VKPath(path), c, b, [name UTF8String], out);
      });
    });
  } done: ^(NSError *error) {
    done([error code] == VAULT_WRONG_KEY
      ? VKSaying(VAULT_WRONG_KEY, @"That isn’t this vault’s recovery code.") : error);
  }];
}

- (void) recoverFromServer: (NSString *)address fingerprint: (NSString *)print
              recoveryCode: (NSString *)code passphrase: (NSString *)p
                      open: (void (^)(NSString *))open done: (VKDone)done
{
  NSString *path = _path, *name = [self deviceName], *at = [address copy], *pin = [print copy];
  VaultSignIn *work = _signIn;

  [self makeFolder];
  [self openWith: ^(VaultSession **out) {
    return VKWithBytes(code, ^(VaultBytes c) {
      return VKWithBytes(p, ^(VaultBytes b) {
        return vault_recover_from_server([at UTF8String], [pin UTF8String], c, work, [name UTF8String],
                                         VKPath(path), b, out);
      });
    });
  } done: ^(NSError *error) {
    [self recovered: (VaultStatus)[error code] at: at pin: pin again: ^{
      [self recoverFromServer: at fingerprint: pin recoveryCode: code passphrase: p
                         open: open done: done];
    } open: open done: done];
  }];
}

/* It worked, or it needs a sign-in at work and then goes again, or it didn't. */
- (void) recovered: (VaultStatus)s at: (NSString *)at pin: (NSString *)pin
             again: (void (^)(void))again open: (void (^)(NSString *))open done: (VKDone)done
{
  VaultSignIn *work = _signIn;
  NSError *error = nil;
  BOOL stopped = work != NULL && s == VAULT_NOT_FOUND;

  _signIn = NULL;
  vault_sign_in_free(work);
  if (s == VAULT_SIGN_IN && work == NULL)
    {
      VaultSignIn *flow = NULL;

      s = vault_sign_in_start(NULL, [at UTF8String], [pin UTF8String], &flow);
      if (s == VAULT_OK)
        {
          _signIn = flow;
          open(VKText(vault_sign_in_url(flow)));
          again();
          return;
        }
    }
  (void)VKCheck(s, &error);
  if (stopped)
    error = VKSaying(VAULT_REFUSED, @"Nobody signed in in time. Nothing was changed.");
  else if (s == VAULT_WRONG_KEY)
    error = VKSaying(VAULT_WRONG_KEY, @"The server doesn’t know that recovery code. Check it, and"
      @" the address.");
  else if (s == VAULT_REFUSED)
    error = VKSaying(VAULT_REFUSED, work == NULL ? @"The server said no. Ask its administrator."
      : @"That sign-in doesn’t go with this vault. Use the work account you had before.");
  else if (s == VAULT_BAD_ARGUMENT)
    error = VKNotAnAddress();
  else if (s == VAULT_OFFLINE)
    error = VKServerError(VAULT_OFFLINE, @"");
  done(error);
}

- (void) lock
{
  /* It's being opened, and locks as soon as it is. */
  if (_isBusy)
    _locksNext = YES;
  if (_session == NULL)
    return;
  for (VKServer *v in _servers)
    [v stop];
  /* Never wait here: something else may have the vault. */
  (void)VKWithBytes([self unfinished], ^(VaultBytes b) {
    vault_session_free_keeping(self->_session, [draftKey UTF8String], b);
    return VAULT_OK;
  });
  _session = NULL;
  [self forget];
  [[NSNotificationCenter defaultCenter] postNotificationName: VKVaultDidLockNotification
                                                      object: self];
}

/* The draft and the new passwords that wait. Nothing, if there's neither: an
 * empty value removes the setting. */
- (NSString *) unfinished
{
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  NSData *json;

  if ([_draft isTouched])
    [d addEntriesFromDictionary: [_draft archived]];
  if ([_waiting count] > 0)
    d[waitingKey] = _waiting;
  if ([d count] == 0)
    return @"";
  json = [NSJSONSerialization dataWithJSONObject: d options: 0 error: NULL];
  return [[NSString alloc] initWithData: json encoding: NSUTF8StringEncoding];
}

- (void) keepUnfinished
{
  (void)VKWithBytes([self unfinished], ^(VaultBytes b) {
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
  VaultStatus s = VKWithBytes([NSString stringWithFormat: @"%.0f", seconds], ^(VaultBytes b) {
    return vault_set_setting(self->_session, "lock-after", b);
  });

  if (!VKCheck(s, error))
    return NO;
  _lockAfter = seconds;
  [self userIsHere];
  return YES;
}

- (void) tick
{
  NSTimeInterval left;

  if (_session == NULL)
    return;
  /* What's said about a copy is no longer true once it has left the clipboard,
     and the rest is old news by then. */
  if ([_message length] > 0 && fabs([_saidAt timeIntervalSinceNow]) >= 30)
    [self say: @""];
  if (_lockAfter <= 0)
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

  _listNumber++;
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
          row.key = VKKeyOf(r.id);
          row.kind = (VKKind)r.kind;
          row.vaultKey = VKKeyOf(r.vault);
          row.vaultName = @"";
          for (VKVaultInfo *v in _vaults)
            if ([v.key isEqual: row.vaultKey] && ![v isEqual: [self privateVault]])
              row.vaultName = v.name;
          row.title = VKText(r.title);
          row.username = VKText(r.username);
          row.category = VKText(r.category);
          row.network = VKText(r.network);
          row.site = VKText(r.site);
          row.needsChoice = r.needs_choice;
          row.hasCode = r.has_code;
          row.foldedTitle = VKFolded(row.title);
          [row fold: @[row.title, row.username, row.site, row.category, row.network]];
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
  NSArray *want = [[VKFolded(_search) componentsSeparatedByCharactersInSet:
    [NSCharacterSet whitespaceCharacterSet]]
    filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"length > 0"]];
  NSString *start = [VKFolded(_search) stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceCharacterSet]];

  for (VKRow *r in _all)
    {
      BOOL all = _shownVault == nil || [r.vaultKey isEqual: _shownVault];

      for (NSString *w in want)
        if (![r has: [w UTF8String]])
          {
            all = NO;
            break;
          }
      if (!all)
        continue;
      if ([want count] > 0 && [start length] > 0
          && [r.foldedTitle rangeOfString: start options: NSLiteralSearch | NSAnchoredSearch].location != NSNotFound)
        [first addObject: r];
      else
        [rest addObject: r];
    }
  if ([want count] == 0 && _hasCategories)
    /* Uncategorised entries come first, without a heading. Stable, so each
     * group stays sorted by name. */
    [rest sortWithOptions: NSSortStable usingComparator: ^(VKRow *a, VKRow *b) {
      return [VKFolded(a.category) compare: VKFolded(b.category)];
    }];
  [first addObjectsFromArray: rest];
  if ([want count] > 0 && _hasCategories)
    [self gather: first];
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

/* What a search found, with each category in one place. The best match stays
 * first, so its category does too. */
- (void) gather: (NSMutableArray *)rows
{
  NSMutableDictionary *parts = [NSMutableDictionary dictionary];
  NSMutableArray *order = [NSMutableArray array];

  for (VKRow *r in rows)
    {
      NSString *c = r.category ?: @"";

      if (parts[c] == nil)
        {
          parts[c] = [NSMutableArray array];
          [order addObject: c];
        }
      [parts[c] addObject: r];
    }
  [rows removeAllObjects];
  for (NSString *c in order)
    [rows addObjectsFromArray: parts[c]];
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
  VaultID i = VKIDOf(key);
  VaultEntry *e = NULL;

  if (_session == NULL || vault_entry(_session, &i, &e) != VAULT_OK)
    return nil;
  VKEntry *entry = [[VKEntry alloc] initWithEntry: e key: key];
  VaultText *by = NULL;

  /* Only in shared vaults, which there may be none of. */
  if ([_vaults count] > 1 && vault_changed_by(_session, &i, &by) == VAULT_OK)
    entry.changedBy = vault_text_bytes(by).length > 0 ? VKText(vault_text_bytes(by)) : @"someone";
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
  (void)VKWithBytes(password, ^(VaultBytes want) {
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
  _saidAt = [NSDate date];
  _undoes = NO;
  [self changed];
}

- (void) did: (NSString *)m undo: (VaultUndo)u
{
  VKUndo *one = [VKUndo new];

  one.change = u;
  [self did: m undoing: one];
}

- (void) did: (NSString *)m undoing: (VKUndo *)u
{
  [_undo addObject: u];
  if ([_undo count] > undoMost)
    [_undo removeObjectAtIndex: 0];
  _message = m;
  _saidAt = [NSDate date];
  _undoes = YES;
  [self reload];
  [self wakeAll];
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

- (void) remakeDraftPassword
{
  _draft->_made = [self generatePassword];
  [_draft setText: _draft->_made forField: VKFieldPassword];
}

- (void) setDraftKind: (VKKind)kind
{
  if (_draft == nil || _draft.kind == kind)
    return;
  [_draft turnInto: kind];
  [self filter];
  [self changed];
}

- (void) discardDraft
{
  _draft = nil;
  if (_session != NULL)
    [self keepUnfinished];
  [self filter];
  [self changed];
}

static BOOL
makesCodes(NSString *text, NSError **error)
{
  __block BOOL ok = NO;

  (void)VKWithBytes(text, ^(VaultBytes b) { ok = vault_makes_codes(b); return VAULT_OK; });
  /* Ten letters are 50 bits. No site shows fewer, and a word isn't a key. */
  ok = ok && ([text hasPrefix: @"otpauth:"] || [text length] >= 10);
  if (!ok && error != NULL)
    *error = VKSaying(VAULT_BAD_ARGUMENT, @"That can’t make one-time codes. Use the setup key the site"
      @" shows beside its QR code, not a six-digit code.");
  return ok;
}

/* Digits, a mark between them, and digits is a date, and then it has to be one.
 * Anything else is the user's own way of writing it. A card can be out of date. */
static BOOL
isExpiry(NSString *text, NSError **error)
{
  NSScanner *s = [NSScanner scannerWithString: text];
  NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString: @"0123456789"];
  NSString *a = nil, *b = nil;

  if (![s scanCharactersFromSet: digits intoString: &a]
      || ![s scanCharactersFromSet: [NSCharacterSet characterSetWithCharactersInString: @"/-. "] intoString: NULL]
      || ![s scanCharactersFromSet: digits intoString: &b] || ![s isAtEnd])
    return YES;
  /* 2029-09 as well as 09/29. */
  if ([a length] == 4 && [b length] <= 2)
    a = b;
  if ([a length] <= 2 && [a integerValue] >= 1 && [a integerValue] <= 12)
    return YES;
  if (error != NULL)
    *error = VKSaying(VAULT_BAD_ARGUMENT, @"That isn’t a month. Type it as on the card, such as 09/29.");
  return NO;
}

static VaultStatus
setField(VaultEdit *edit, VKField f, NSString *text)
{
  NSMutableArray *sites = [NSMutableArray array];
  NSMutableData *all;
  NSUInteger n = 0;

  if (f != VKFieldSite)
    return VKWithBytes(text, ^(VaultBytes b) { return vault_edit_text(edit, f, b); });
  for (NSString *s in [text componentsSeparatedByString: @","])
    if ([VKTidySite(s) length] > 0)
      [sites addObject: [VKTidySite(s) dataUsingEncoding: NSUTF8StringEncoding]];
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
      VKCheck(VAULT_NOT_FOUND, error);
      return nil;
    }
  title = [[d textForField: VKFieldTitle] stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if ([title length] == 0)
    title = VKTidySite([d textForField: VKFieldSite]);
  if ([title length] == 0)
    title = [d textForField: VKFieldNetwork];
  if ([title length] == 0)
    {
      if (error != NULL)
        *error = [NSError errorWithDomain: VKErrorDomain code: VAULT_BAD_ARGUMENT
          userInfo: @{NSLocalizedDescriptionKey: @"Give it a name, so you can find it again."}];
      return nil;
    }
  if (d.kind == VKKindLogin && [[d textForField: VKFieldOneTimeCode] length] > 0
      && !makesCodes([d textForField: VKFieldOneTimeCode], error))
    return nil;
  if (d.kind == VKKindCard && !isExpiry([d textForField: VKFieldCardExpiry] ?: @"", error))
    return nil;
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
      VaultID to = VKIDOf(d.vaultKey);

      s = d.vaultKey == nil ? vault_add(_session, edit, &undo)
        : vault_add_to(_session, &to, edit, &undo);
    }
  vault_edit_free(edit);
  if (!VKCheck(s, error))
    return nil;
  [self discardDraft];
  [self did: [NSString stringWithFormat: @"Added %@.", title] undo: undo];
  return VKKeyOf(undo.entry);
}

- (BOOL) setText: (NSString *)text forField: (VKField)f ofKey: (NSString *)key
           error: (NSError **)error
{
  VaultID i = VKIDOf(key);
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
  if (f == VKFieldOneTimeCode && [text length] > 0 && !makesCodes(text, error))
    return NO;
  if (f == VKFieldCardExpiry && !isExpiry(text, error))
    return NO;
  edit = vault_edit_new();
  s = setField(edit, f, text);
  if (s == VAULT_OK)
    s = vault_change(_session, &i, edit, &changed, &undo);
  vault_edit_free(edit);
  if (!VKCheck(s, error))
    return NO;
  if (f == VKFieldPassword)
    [self keepWaitingPassword: nil forKey: key];
  if (changed)
    {
      /* Clicking elsewhere keeps a change too, so say whose it was. */
      NSString *label = VKFieldLabel(f), *what;

      if (![label hasPrefix: @"Wi-Fi"])
        label = [[[label substringToIndex: 1] lowercaseString] stringByAppendingString: [label substringFromIndex: 1]];
      what = [NSString stringWithFormat: f == VKFieldPassword && [text length] > 0 ? @"%@: %@ replaced."
        : [text length] > 0 ? @"%@: %@ changed." : @"%@: %@ removed.", [self titleOf: key], label];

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
  VaultID i = VKIDOf(key);
  VaultUndo undo;
  NSString *title = [self titleOf: key];

  if (!VKCheck(vault_delete(_session, &i, &undo), error))
    return NO;
  [self keepWaitingPassword: nil forKey: key];
  [self did: [NSString stringWithFormat: @"Deleted %@. It can be brought back for 30 days.", title]
       undo: undo];
  return YES;
}

- (BOOL) restoreKey: (NSString *)key error: (NSError **)error
{
  VaultID i = VKIDOf(key);
  VaultUndo undo;
  NSString *title = [self titleOf: key];

  if (!VKCheck(vault_restore(_session, &i, &undo), error))
    return NO;
  [self did: [NSString stringWithFormat: @"%@ is back.", title] undo: undo];
  return YES;
}

- (BOOL) purgeKey: (NSString *)key error: (NSError **)error
{
  VaultID i = VKIDOf(key);
  NSString *title = [self titleOf: key];

  if (!VKCheck(vault_purge(_session, &i), error))
    return NO;
  /* Nothing before this about the entry can be undone any more. */
  [_undo filterUsingPredicate: [NSPredicate predicateWithBlock: ^BOOL(VKUndo *u, NSDictionary *b) {
    VaultUndo one = u.change;
    VaultMoved two = u.move;

    (void)b;
    if (u.isMove)
      return memcmp(two.added.entry.bytes, i.bytes, 16) != 0
        && memcmp(two.deleted.entry.bytes, i.bytes, 16) != 0;
    return memcmp(one.entry.bytes, i.bytes, 16) != 0;
  }]];
  _message = [NSString stringWithFormat: @"Deleted %@ forever.", title];
  _saidAt = [NSDate date];
  _undoes = NO;
  [self reload];
  [self wakeAll];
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
  VKUndo *last = [_undo lastObject];
  VaultUndo u, again;
  VaultMoved m;

  if (last == nil || _session == NULL)
    return nil;
  u = last.change;
  m = last.move;
  if (last.isMove)
    u = m.deleted;
  if (!VKCheck(last.isMove ? vault_move_back(_session, &m) : vault_undo(_session, &u, &again), error))
    return nil;
  [_undo removeLastObject];
  _message = @"Undone.";
  _saidAt = [NSDate date];
  _undoes = NO;
  [self reload];
  [self wakeAll];
  [self changed];
  return VKKeyOf(u.entry);
}

- (NSString *) generatePassword
{
  VaultText *t = NULL;
  NSString *s;

  if (vault_generate(&t) != VAULT_OK)
    return @"";
  s = VKText(vault_text_bytes(t));
  vault_text_free(t);
  return s;
}

#pragma mark Copying

- (BOOL) copyBytes: (VaultBytes)b named: (NSString *)name error: (NSError **)error
{
  if (b.length == 0)
    return VKCheck(VAULT_NOT_FOUND, error);
  if (!VKCheck(_copier != nil ? (_copier(VKText(b)) ? VAULT_OK : VAULT_NO_CLIPBOARD)
              : vault_copy(VKPath(_tool), b), error))
    return NO;
  [self say: [NSString stringWithFormat:
    @"%@ copied. It leaves the clipboard in 30 seconds.", name]];
  return YES;
}

- (VKServer *) serverOfRow: (VKRow *)r
{
  VKServer *s = [self serverForKey: [self vaultForKey: r.vaultKey ?: @""].serverKey ?: @""];

  return s.address != nil && !s.isElsewhere ? s : nil;
}

- (VKServer *) serverOfKey: (NSString *)key
{
  for (VKRow *r in _all)
    if ([r.key isEqual: key])
      return [self serverOfRow: r];
  return nil;
}

- (NSArray *) rowsToSendThrough: (VKServer *)server matching: (NSString *)search
{
  NSString *want = VKFolded(search);
  NSMutableArray *a = [NSMutableArray array];

  for (VKRow *r in _all)
    if ((r.kind == VKKindLogin || r.kind == VKKindWiFi) && [[self serverOfRow: r].key isEqual: server.key]
        && ([want length] == 0 || [r has: [want UTF8String]]))
      [a addObject: r];
  return a;
}

- (void) findPageWithCode: (NSString *)code
                     done: (void (^)(VKServer *, VKWaitingPage *, NSError *))done
{
  NSMutableArray *left = [NSMutableArray array];

  for (VKServer *s in [self servers])
    if (s.address != nil && !s.isElsewhere)
      [left addObject: s];
  if ([left count] == 0)
    {
      done(nil, nil, VKSaying(VAULT_NO_SERVER, @"Sending needs a server, and this vault has none."));
      return;
    }
  [self findPageWithCode: [code copy] at: left after: nil done: done];
}

/* Each server knows its own addresses, so ask one after the other until one says
 * that it's its own. One that can't be reached or is out of order may be the one,
 * so that's what's told if no other is. */
- (void) findPageWithCode: (NSString *)code at: (NSMutableArray *)left after: (NSError *)before
                     done: (void (^)(VKServer *, VKWaitingPage *, NSError *))done
{
  VKServer *s = [left firstObject];

  [left removeObjectAtIndex: 0];
  [s findPageWithCode: code done: ^(VKWaitingPage *page, NSError *error) {
    BOOL elsewhere = [error userInfo][VKElsewhere] != nil;
    NSError *worst = before == nil || (!elsewhere && [error code] != VAULT_OFFLINE) ? error : before;

    /* Whatever is wrong with this one, the page may be on another. */
    if (page == nil && [left count] > 0 && [self isUnlocked])
      [self findPageWithCode: code at: left after: worst done: done];
    else
      done(page != nil ? s : nil, page, page != nil ? nil : worst);
  }];
}

/* The form that phones' cameras know: WIFI:T:WPA;S:name;P:password;; */
- (NSString *) guestCodeOfKey: (NSString *)key
{
  VKEntry *e = [self entryForKey: key];
  NSMutableArray *parts = [NSMutableArray array];
  NSString *kind;

  if (e.kind != VKKindWiFi || ![e hasField: VKFieldNetwork]
      || [[e choicesForField: VKFieldPassword] count] > 1)
    return nil;
  for (NSNumber *f in @[@(VKFieldNetwork), @(VKFieldPassword)])
    {
      NSMutableString *t = [[e textForField: [f integerValue]] mutableCopy];

      for (NSString *c in @[@"\\", @";", @",", @":", @"\""])
        [t replaceOccurrencesOfString: c withString: [@"\\" stringByAppendingString: c]
                              options: NSLiteralSearch range: NSMakeRange(0, [t length])];
      [parts addObject: t];
    }
  kind = [[[e textForField: VKFieldSecurity] uppercaseString] rangeOfString: @"WEP"].location != NSNotFound
    ? @"WEP" : @"WPA";
  return [parts[1] length] == 0 ? [NSString stringWithFormat: @"WIFI:T:nopass;S:%@;;", parts[0]]
    : [NSString stringWithFormat: @"WIFI:T:%@;S:%@;P:%@;;", kind, parts[0], parts[1]];
}

- (BOOL) copyField: (VKField)f ofKey: (NSString *)key error: (NSError **)error
{
  VKEntry *e = [self entryForKey: key];

  if (e == nil)
    return VKCheck(VAULT_NOT_FOUND, error);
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
      VaultID i = VKIDOf(key);
      BOOL counts = [e codeCounts], ok = NO;
      VaultStatus s = counts ? vault_next_code(_session, &i, &t)
        : vault_entry_code(e->_entry, (uint64_t)time(NULL), &t, NULL);

      if (s == VAULT_OK && counts)
        {
          if (_given == nil)
            _given = [NSMutableDictionary dictionary];
          _given[key] = VKText(vault_text_bytes(t));
          [self reload];
          [self wakeAll];
        }
      if (s == VAULT_OK)
        ok = [self copyBytes: vault_text_bytes(t) named: VKFieldLabel(f) error: error];
      else if (counts)
        (void)VKCheck(s, error);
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
    return VKCheck(VAULT_NOT_FOUND, error);
  return [self copyBytes: vault_entry_choice(e->_entry, field, index, NULL)
                   named: VKFieldLabel(field) error: error];
}

- (BOOL) copyEarlier: (NSInteger)index ofKey: (NSString *)key error: (NSError **)error
{
  VKEntry *e = [self entryForKey: key];

  if (e == nil)
    return VKCheck(VAULT_NOT_FOUND, error);
  return [self copyBytes: vault_entry_earlier(e->_entry, VAULT_PASSWORD, (size_t)index, NULL)
                   named: @"Earlier password" error: error];
}

- (BOOL) copyText: (NSString *)text named: (NSString *)name error: (NSError **)error
{
  __block BOOL ok = NO;
  __block NSError *why = nil;

  (void)VKWithBytes(text, ^(VaultBytes b) {
    NSError *e = nil;

    ok = [self copyBytes: b named: name error: &e];
    why = e;
    return VAULT_OK;
  });
  if (!ok && error != NULL)
    *error = why;
  return ok;
}

- (BOOL) hasOpenVault { return vault_openvault_ready(); }

- (void) sendKey: (NSString *)key toOpenVaultAs: (NSString *)name done: (VKDone)done
{
  VKEntry *e = [self entryForKey: key];
  VKField f = e.kind == VKKindNote ? VKFieldText : e.kind == VKKindCard ? VKFieldCardNumber : VKFieldPassword;
  VaultSending *sending = NULL;
  NSString *no = nil;

  if (e == nil)
    no = @"That entry isn’t here any more.";
  else if (vault_entry_choice_count(e->_entry, f) > 1)
    no = @"Two devices changed this. Choose which to keep first.";
  else if (![e hasField: f])
    no = [NSString stringWithFormat: @"%@ has no %@ to copy.", e.title, [VKFieldLabel(f) lowercaseString]];
  else
    switch (vault_openvault_start([name UTF8String], [e bytesForField: f], &sending))
      {
        case VAULT_OK: break;
        case VAULT_BAD_ARGUMENT:
          no = @"OpenVault’s names have small letters, digits and . _ / - only, such as web/database.";
          break;
        case VAULT_TOO_LARGE:
          no = @"That’s too long for OpenVault, which takes up to 64 KB.";
          break;
        default: no = @"OpenVault’s vaultctl couldn’t be started.";
      }
  if (no != nil)
    done([NSError errorWithDomain: VKErrorDomain code: VAULT_REFUSED
                         userInfo: @{NSLocalizedDescriptionKey: no}]);
  else
    [NSThread detachNewThreadSelector: @selector(sendInBackground:) toTarget: self
      withObject: @[[NSValue valueWithPointer: sending], e.title, [name copy], [done copy]]];
}

- (void) sendInBackground: (NSArray *)work
{
  @autoreleasepool
    {
      VaultText *why = NULL;
      VaultStatus s = vault_openvault_finish([work[0] pointerValue], &why);
      NSString *said = why != NULL ? VKText(vault_text_bytes(why)) : @"OpenVault didn’t take it.";
      NSError *e = s == VAULT_OK ? nil : [NSError errorWithDomain: VKErrorDomain code: s
        userInfo: @{NSLocalizedDescriptionKey: said}];

      vault_text_free(why);
      [self performSelectorOnMainThread: @selector(call:) withObject: ^{
        if (e == nil && [self isUnlocked])
          [self say: [NSString stringWithFormat: @"OpenVault has a copy of %@ as %@.", work[1], work[2]]];
        ((VKDone)work[3])(e);
      } waitUntilDone: NO];
    }
}

#pragma mark Safety and files

- (BOOL) hasSavedCopy
{
  VaultText *t = NULL;
  BOOL has = _session != NULL && vault_setting(_session, "saved-copy", &t) == VAULT_OK;

  vault_text_free(t);
  return has;
}

- (NSString *) savedCopyText
{
  VaultText *t = NULL;
  NSString *when = @"";

  if (_session != NULL && vault_setting(_session, "saved-copy", &t) == VAULT_OK)
    when = VKAgo([VKText(vault_text_bytes(t)) doubleValue], [NSDate date]);
  vault_text_free(t);
  return [when length] > 0 ? [@"Saved " stringByAppendingString: when] : @"None yet";
}

- (BOOL) writeCopyTo: (NSString *)path error: (NSError **)error
{
  NSString *now = [NSString stringWithFormat: @"%.0f", [[NSDate date] timeIntervalSince1970]];

  NSString *base = [path stringByDeletingPathExtension], *ext = [path pathExtension];
  BOOL several = NO;

  for (VKServer *v in _servers)
    {
      VaultID place = [v place];
      NSString *file = path;

      if (v.isElsewhere || (!v.isMain && v.state == VKSyncStopped && [v.devices count] == 0))
        continue;
      if (!v.isMain)
        {
          file = [NSString stringWithFormat: @"%@ %@.%@", base,
            [v.title stringByReplacingOccurrencesOfString: @"/" withString: @"-"], ext];
          several = YES;
        }
      if (!VKCheck(vault_write_copy(_session, &place, VKPath(file)), error))
        return NO;
    }
  /* A copy of an empty vault brings nothing back, so the reminder stays. */
  if ([_all count] > 0)
    (void)VKWithBytes(now, ^(VaultBytes b) {
      return vault_set_setting(self->_session, "saved-copy", b);
    });
  [self say: [NSString stringWithFormat: several ? @"Saved copies as %@ and one for each other"
    @" server beside it." : @"Saved a copy as %@.", [path lastPathComponent]]];
  return YES;
}

- (BOOL) exportKeePassTo: (NSString *)path password: (NSString *)p error: (NSError **)error
{
  VaultStatus s = VKWithBytes(p, ^(VaultBytes b) {
    return vault_export_keepass(self->_session, VKPath(path), b);
  });

  if (!VKCheck(s, error))
    return NO;
  [self say: [NSString stringWithFormat: @"Wrote %@.", [path lastPathComponent]]];
  return YES;
}

- (BOOL) exportCSVTo: (NSString *)path error: (NSError **)error
{
  if (!VKCheck(vault_export_csv(_session, VKPath(path)), error))
    return NO;
  [self say: [NSString stringWithFormat:
    @"Wrote %@. Anyone who opens it can read every password.", [path lastPathComponent]]];
  return YES;
}

+ (BOOL) fileNeedsPassword: (NSString *)path
{
  return vault_is_keepass(VKPath(path));
}

- (VKReport *) broughtIn: (const VaultReport *)r codes: (BOOL)codes
{
  VKReport *report = [VKReport new];
  NSMutableArray *lines = [NSMutableArray array];

  for (size_t i = 0; i < vault_report_line_count(r); i++)
    [lines addObject: VKText(vault_report_line(r, i))];
  report.added = (NSInteger)vault_report_added(r);
  report.already = (NSInteger)vault_report_already(r);
  report.lines = lines;
  report.isCodes = codes;
  [self reload];
  [self wakeAll];
  [self say: report.added == 0 ? @"Nothing new was added."
    : [NSString stringWithFormat: @"Brought in %ld %@.", (long)report.added,
        codes ? (report.added == 1 ? @"code" : @"codes") : report.added == 1 ? @"entry" : @"entries"]];
  return report;
}

- (void) importCodes: (NSString *)text done: (void (^)(VKReport *, NSError *))done
{
  __block VaultReport *r = NULL;
  VKReport *report = nil;
  NSError *error = nil;
  VaultStatus s = VKWithBytes(text, ^(VaultBytes b) {
    return vault_import_codes(self->_session, b, &r);
  });

  if (s == VAULT_UNREADABLE)
    error = VKSaying(s, @"There’s no one-time code in that.");
  else if (VKCheck(s, &error))
    report = [self broughtIn: r codes: YES];
  vault_report_free(r);
  done(report, error);
}

- (void) importFile: (NSString *)path password: (NSString *)p
               done: (void (^)(VKReport *, NSError *))done
{
  __block VaultReport *r = NULL;
  VKReport *report = nil;
  NSError *error = nil;
  VaultStatus s = VKWithBytes(p, ^(VaultBytes b) {
    return vault_import(self->_session, VKPath(path), b, NULL, &r);
  });

  if (s == VAULT_WRONG_KEY)
    error = [NSError errorWithDomain: VKErrorDomain code: s userInfo:
      @{NSLocalizedDescriptionKey: @"That password doesn’t open this file."}];
  else if (VKCheck(s, &error))
    report = [self broughtIn: r codes: ![@[@"csv", @"kdbx"] containsObject: [[path pathExtension] lowercaseString]]];
  vault_report_free(r);
  done(report, error);
}

#pragma mark Advice

+ (NSInteger) strengthOf: (NSString *)password
{
  __block NSInteger n = 0;

  (void)VKWithBytes(password, ^(VaultBytes b) {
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
- (void) aside: (VKJob)job at: (NSString *)key done: (void (^)(VaultStatus))done
{
  VaultServer *handle = NULL;
  VaultID place = VKIDOf(key);
  VaultStatus s = _session != NULL ? vault_server_new(_session, &place, &handle) : VAULT_LOCKED;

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
  } at: nil done: ^(VaultStatus s) {
    NSMutableArray *all = [NSMutableArray array];
    NSError *error = nil;

    /* It may have locked, or changed, meanwhile. */
    for (size_t i = 0; self->_session != NULL && i < vault_health_count(h); i++)
      {
        VaultRisk r;
        VKRisk *k = [VKRisk new];

        if (vault_health_row(h, i, &r) != VAULT_OK)
          continue;
        k.row = [self rowForKey: VKKeyOf(r.id)];
        k.reused = r.reused;
        k.weak = r.weak;
        k.old = r.old;
        k.seen = r.seen;
        k.same = r.same;
        if (k.row != nil)
          [all addObject: k];
      }
    vault_health_free(h);
    [all sortUsingComparator: ^NSComparisonResult(VKRisk *x, VKRisk *y) {
      return [x.row.title caseInsensitiveCompare: y.row.title];
    }];
    {
      NSMutableDictionary *groups = [NSMutableDictionary dictionary];

      for (VKRisk *k in all)
        if (k.same != 0)
          {
            if (groups[@(k.same)] == nil)
              groups[@(k.same)] = [NSMutableArray array];
            [groups[@(k.same)] addObject: k];
          }
      for (VKRisk *k in all)
        {
          NSMutableArray *others = [NSMutableArray array];

          for (VKRisk *o in groups[@(k.same)])
            if (o != k)
              [others addObject: o.row.title ?: @""];
          k.sharers = others;
        }
    }
    if (VKCheck(s, &error))
      done(all, nil);
    else
      done(nil, error);
  }];
}

- (void) changePassphrase: (NSString *)current to: (NSString *)p done: (VKDone)done
{
  NSString *old = [current copy], *new = [p copy];

  [self aside: ^(VaultServer *server) {
    return VKWithBytes(old, ^(VaultBytes a) {
      return VKWithBytes(new, ^(VaultBytes b) {
        return vault_server_change_passphrase(server, a, b);
      });
    });
  } at: nil done: ^(VaultStatus s) {
    NSError *error = nil;

    (void)VKCheck(s, &error);
    done(error);
  }];
}

#pragma mark A server

- (VaultSession *) session
{
  return _session;
}

/* What the core has now, keeping the ones there are: each knows its state. */
- (void) readServers
{
  VaultPlaces *all = NULL;
  NSMutableArray *now = [NSMutableArray array], *here, *away = [NSMutableArray array];
  VKServer *main = nil;

  if (_session == NULL || vault_places(_session, &all) != VAULT_OK)
    return;
  for (size_t i = 0; i < vault_places_count(all); i++)
    {
      VaultPlace p;

      if (vault_places_row(all, i, &p) != VAULT_OK)
        continue;
      VKServer *v = [self serverForKey: VKKeyOf(p.id)];

      if (v == nil)
        v = [[VKServer alloc] initWithVault: self place: p];
      else
        (void)[v read: p];
      [now addObject: v];
    }
  vault_places_free(all);
  for (VKServer *v in _servers)
    if (![now containsObject: v])
      [v stop];
  here = [NSMutableArray array];
  for (VKServer *v in now)
    if (v.isMain)
      main = v;
    else
      [v.isElsewhere ? away : here addObject: v];
  NSComparator byName = ^NSComparisonResult(VKServer *x, VKServer *y) {
    return [VKFolded(x.title) compare: VKFolded(y.title)];
  };
  [here sortUsingComparator: byName];
  [away sortUsingComparator: byName];
  if (main != nil)
    [here insertObject: main atIndex: 0];
  _servers = [here arrayByAddingObjectsFromArray: away];
  if (!_onlyReads)
    for (VKServer *v in here)
      [v start];
}

- (VKServer *) mainServer
{
  return [_servers firstObject];
}

- (VKServer *) serverForKey: (NSString *)key
{
  for (VKServer *v in _servers)
    if ([v.key isEqual: key])
      return v;
  return nil;
}

- (VKServer *) troubledServer
{
  for (VKServer *v in _servers)
    if (!v.isElsewhere && [v.problem length] > 0)
      return v;
  for (VKServer *v in _servers)
    if (!v.isElsewhere && v.state == VKSyncWaiting)
      return v;
  return nil;
}

- (NSString *) serverAddress { return [self mainServer].address; }
- (VKSyncState) syncState { return [self mainServer].state; }
- (NSString *) syncText { return [self mainServer].stateText ?: @""; }
- (NSString *) syncProblem { return [self mainServer].problem ?: @""; }
- (NSString *) personCode { return [self mainServer].personCode ?: @""; }
- (NSArray *) devices { return [self mainServer].devices ?: @[]; }
- (BOOL) hasRecoveryCode { return [self mainServer].hasRecoveryCode; }

- (void) joinWithInvitation: (NSString *)invitation done: (VKDone)done
{
  [[self mainServer] joinWithInvitation: invitation done: done];
}

- (void) addRecoveryCode: (void (^)(NSString *, NSError *))done
{
  [[self mainServer] addRecoveryCode: done];
}

- (NSString *) waitingPasswordForKey: (NSString *)key
{
  return key != nil ? _waiting[key] : nil;
}

- (void) keepWaitingPassword: (NSString *)password forKey: (NSString *)key
{
  if (_session == NULL || key == nil)
    return;
  if ([password length] > 0)
    _waiting[key] = [password copy];
  else if (_waiting[key] != nil)
    {
      [_waiting removeObjectForKey: key];
      [self keepUnfinished];
    }
}

- (void) wakeAll
{
  for (VKServer *v in _servers)
    [v wake];
}

- (BOOL) isWorking
{
  return _working > 0;
}

- (void) began
{
  if (_working++ == 0)
    [self keepUnfinished];
}

- (void) ended
{
  if (_working > 0)
    _working--;
}

/* ---- One more ---- */

static NSError *
nameError(VaultStatus s, NSError *otherwise)
{
  if (s == VAULT_EXISTS)
    return VKSaying(s, @"You call another server that. Give it a different name.");
  if (s == VAULT_BAD_ARGUMENT)
    return VKSaying(s, @"Give it a name of up to 80 letters, such as Work.");
  if (s == VAULT_TOO_LARGE)
    return VKSaying(s, @"That’s more servers than one vault can have.");
  return otherwise;
}

/* Make room for one, do something with it, and tidy up if that fails. */
- (void) roomFor: (NSString *)name empty: (BOOL)empty
         try: (void (^)(NSString *key, VKDone))try done: (VKDone)done
{
  __block VaultID made;
  NSString *device = [self deviceName];
  NSError *error = nil;
  VaultStatus s = _session == NULL ? VAULT_LOCKED : VKWithBytes(name, ^(VaultBytes b) {
    return empty ? vault_place_start(self->_session, b, [device UTF8String], &made)
                 : vault_place_reserve(self->_session, b, &made);
  });

  if (!VKCheck(s, &error))
    {
      done(nameError(s, error));
      return;
    }
  NSString *key = VKKeyOf(made);

  if (empty)
    [self readServers];
  try(key, ^(NSError *why) {
    if (why != nil && self->_session != NULL)
      {
        VaultID i = VKIDOf(key);

        [[self serverForKey: key] stop];
        (void)vault_place_forget(self->_session, &i);
      }
    [self readServers];
    if (self->_session != NULL)
      [self reload];
    done(why);
    [self changed];
  });
}

- (void) joinWithInvitation: (NSString *)invitation as: (NSString *)name done: (VKDone)done
{
  [self roomFor: name empty: YES try: ^(NSString *key, VKDone then) {
    [[self serverForKey: key] joinWithInvitation: invitation done: then];
  } done: done];
}

- (void) signInTo: (NSString *)address fingerprint: (NSString *)print as: (NSString *)name
             open: (void (^)(NSString *))open done: (VKDone)done
{
  [self roomFor: name empty: YES try: ^(NSString *key, VKDone then) {
    [[self serverForKey: key] signInTo: address fingerprint: print open: open done: then];
  } done: done];
}

- (void) pairWithServer: (NSString *)address as: (NSString *)name
               showCode: (void (^)(NSString *))showCode done: (VKDone)done
{
  NSString *at = [address copy], *device = [self deviceName];
  void (^show)(NSString *) = [showCode copy];

  [_pairing lock];
  _stopsPairing = NO;
  [_pairing unlock];
  [self roomFor: name empty: NO try: ^(NSString *key, VKDone then) {
    [self aside: ^(VaultServer *server) {
      return [self pairAt: at name: device show: show finish: ^(VaultPairing *p, BOOL *made) {
        bool finished = false;
        VaultStatus s = vault_pairing_fill(p, server, &finished);

        *made = finished;
        return s;
      }];
    } at: key done: ^(VaultStatus s) { then([self pairingError: s]); }];
  } done: done];
}

- (void) recoverFromServer: (NSString *)address fingerprint: (NSString *)print
              recoveryCode: (NSString *)code as: (NSString *)name
                      open: (void (^)(NSString *))open done: (VKDone)done
{
  [self roomFor: name empty: NO try: ^(NSString *key, VKDone then) {
    [self recover: [address copy] pin: [print copy] code: [code copy] at: key open: open done: then];
  } done: done];
}

- (void) recover: (NSString *)at pin: (NSString *)pin code: (NSString *)code at: (NSString *)key
            open: (void (^)(NSString *))open done: (VKDone)done
{
  NSString *device = [self deviceName];
  VaultSignIn *work = _signIn;

  [self aside: ^(VaultServer *server) {
    return VKWithBytes(code, ^(VaultBytes c) {
      return vault_recover_fill([at UTF8String], [pin UTF8String], c, work, [device UTF8String],
                                server);
    });
  } at: key done: ^(VaultStatus s) {
    [self recovered: s at: at pin: pin again: ^{
      [self recover: at pin: pin code: code at: key open: open done: done];
    } open: open done: done];
  }];
}

- (BOOL) callServer: (NSString *)key name: (NSString *)name error: (NSError **)error
{
  VaultID i = VKIDOf(key);
  VaultStatus s = _session == NULL ? VAULT_LOCKED : VKWithBytes(name, ^(VaultBytes b) {
    return vault_place_rename(self->_session, &i, b);
  });

  if (!VKCheck(s, error))
    {
      if (error != NULL)
        *error = nameError(s, *error);
      return NO;
    }
  [self readServers];
  [self reload];
  [self wakeAll];
  [self changed];
  return YES;
}

- (BOOL) removeServer: (NSString *)key error: (NSError **)error
{
  VaultID i = VKIDOf(key);
  VKServer *v = [self serverForKey: key];
  NSString *title = v.title;

  if (_session == NULL || v == nil || v.isMain)
    return VKCheck(VAULT_NOT_FOUND, error);
  [v stop];
  if (!VKCheck(vault_place_forget(_session, &i), error))
    {
      [v start];
      return NO;
    }
  /* What was done there can't be undone any more. */
  [_undo removeAllObjects];
  [self readServers];
  if (_shownVault != nil)
    _shownVault = nil;
  [self reload];
  [self wakeAll];
  [self say: [NSString stringWithFormat: v.isElsewhere ? @"“%@” is off your list."
    : @"“%@” is off this " VK_HERE @".", title]];
  return YES;
}

- (BOOL) bringsServers
{
  return _session != NULL && vault_brings_places(_session);
}

- (BOOL) bringServers: (BOOL)bring error: (NSError **)error
{
  if (!VKCheck(_session == NULL ? VAULT_LOCKED : vault_bring_places(_session, bring), error))
    return NO;
  [self readServers];
  [self wakeAll];
  [self changed];
  return YES;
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
    NSString *print = error == nil ? VKText(vault_text_bytes(t)) : nil;

    vault_text_free(t);
    if ([error code] == VAULT_BAD_ARGUMENT)
      error = VKNotAnAddress();
    done(print, error);
  };

  if (_session != NULL)
    [[self mainServer] ask: meet done: met];
  else
    [NSThread detachNewThreadSelector: @selector(asideInBackground:) toTarget: self
      withObject: @[[NSValue valueWithPointer: NULL], [meet copy],
                    ^(VaultStatus s) { met(s == VAULT_OK ? nil : VKServerError(s, @"")); }]];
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

/* On another thread: show a code, and wait until it's typed. */
- (VaultStatus) pairAt: (NSString *)at name: (NSString *)name show: (void (^)(NSString *))show
                finish: (VaultStatus (^)(VaultPairing *, BOOL *made))finish
{
  VaultPairing *pairing = NULL;
  VaultStatus s = vault_pairing_start([at UTF8String], [name UTF8String], &pairing);
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: 600];
  BOOL made = NO;

  if (s != VAULT_OK)
    return s;
  NSString *code = VKText(vault_pairing_code(pairing));

  [self performSelectorOnMainThread: @selector(call:) withObject: ^{ show(code); }
                      waitUntilDone: NO];
  for (;;)
    {
      s = finish(pairing, &made);
      if ((s != VAULT_OK && s != VAULT_OFFLINE) || made)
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
}

- (NSError *) pairingError: (VaultStatus)s
{
  NSError *error = nil;

  (void)VKCheck(s, &error);
  if (s == VAULT_NOT_FOUND || s == VAULT_REFUSED)
    error = VKSaying(s, @"Nobody typed the code in time. Start again for a new one.");
  else if (s == VAULT_BAD_ARGUMENT)
    error = VKNotAnAddress();
  else if (s == VAULT_OFFLINE)
    error = VKServerError(VAULT_OFFLINE, @"");
  return error;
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
    return [self pairAt: at name: name show: show finish: ^(VaultPairing *pairing, BOOL *made) {
      VaultStatus s = VKWithBytes(p, ^(VaultBytes b) {
        return vault_pairing_finish(pairing, VKPath(path), b, out);
      });

      *made = *out != NULL;
      return s;
    }];
  } done: ^(NSError *error) { done(error == nil ? nil : [self pairingError: (VaultStatus)[error code]]); }];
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
    ? VKText(vault_text_bytes(t)) : @"";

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
      v.key = VKKeyOf(r.id);
      VKServer *server = [self serverForKey: VKKeyOf(r.place)];

      v.isPrivate = r.is_private;
      v.serverKey = VKKeyOf(r.place);
      v.ownName = r.is_private ? @"Private" : VKText(r.name);
      if ([v.ownName length] == 0)
        v.ownName = @"Without a name";
      v.name = v.ownName;
      if (server != nil && !server.isMain)
        v.name = r.is_private ? server.title
          : [NSString stringWithFormat: @"%@ · %@", server.title, v.ownName];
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
          p.code = VKText(m.code);
          p.role = (VKRole)m.role;
          p.isMe = m.is_this;
          p.hasName = m.name.length > 0;
          p.name = p.isMe ? @"You" : p.hasName ? VKText(m.name) : @"Someone you haven’t named";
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
        NSComparisonResult c = [VKFolded(x.name) compare: VKFolded(y.name)];
        return c != NSOrderedSame ? c : [x.code compare: y.code];
      }];
      v.people = people;
      [found addObject: v];
    }
  vault_vaults_free(all);
  NSString *main = [self mainServer].key;

  [found sortUsingComparator: ^NSComparisonResult(VKVaultInfo *x, VKVaultInfo *y) {
    BOOL first = x.isPrivate && [x.serverKey isEqual: main], second = y.isPrivate
      && [y.serverKey isEqual: main];

    if (first != second)
      return first ? NSOrderedAscending : NSOrderedDescending;
    NSComparisonResult c = [VKFolded(x.name) compare: VKFolded(y.name)];
    return c != NSOrderedSame ? c : [x.key compare: y.key];
  }];
  _vaults = found;
}

- (NSArray *) vaults
{
  return _vaults;
}

- (NSString *) peopleShown
{
  return [_vaults description];
}

/* The main one, where new entries go unasked. */
- (VKVaultInfo *) privateVault
{
  VKVaultInfo *v = [_vaults firstObject];

  return v.isPrivate && [v.serverKey isEqual: [self mainServer].key] ? v : nil;
}

- (VKVaultInfo *) vaultForKey: (NSString *)key
{
  for (VKVaultInfo *v in _vaults)
    if ([v.key isEqual: key])
      return v;
  return nil;
}

/* What went wrong with a vault, or nil if this has no better words for it. */
static NSError *
vaultError(VaultStatus s)
{
  if (s == VAULT_EXISTS)
    return VKSaying(s, @"There’s already a vault with that name.");
  if (s == VAULT_BAD_ARGUMENT)
    return VKSaying(s, @"Give it a name of up to 80 letters.");
  if (s == VAULT_READ_ONLY)
    return VKSaying(s, @"Only an owner of the vault can do that.");
  return nil;
}

- (NSString *) makeVault: (NSString *)name on: (VKServer *)server error: (NSError **)error
{
  __block VaultID made;
  VaultID place = [server place];
  VaultStatus s = _session == NULL ? VAULT_LOCKED : VKWithBytes(name, ^(VaultBytes b) {
    return vault_new_vault(self->_session, &place, b, &made);
  });

  if (!VKCheck(s, error))
    {
      if (error != NULL && s != VAULT_READ_ONLY)
        *error = vaultError(s) ?: *error;
      return nil;
    }
  [self reload];
  [self wakeAll];
  [self say: [NSString stringWithFormat: @"Made %@.", [self vaultForKey: VKKeyOf(made)].name]];
  return VKKeyOf(made);
}

- (NSString *) moveKey: (NSString *)key toVault: (NSString *)vault error: (NSError **)error
{
  VaultID i = VKIDOf(key), to = VKIDOf(vault);
  VaultMoved moved;
  VKUndo *undo = [VKUndo new];
  NSString *title = @"";
  VaultStatus s = _session == NULL ? VAULT_LOCKED : vault_move(_session, &i, &to, &moved);

  for (VKRow *r in _all)
    if ([r.key isEqual: key])
      title = r.title;
  if (!VKCheck(s, error))
    {
      if (error != NULL && s == VAULT_REFUSED)
        *error = VKSaying(s, @"It has two values for something. Choose one first.");
      return nil;
    }
  undo.isMove = YES;
  undo.move = moved;
  /* It keeps waiting under the new key. */
  if (_waiting[key] != nil)
    {
      _waiting[VKKeyOf(moved.added.entry)] = _waiting[key];
      [self keepWaitingPassword: nil forKey: key];
    }
  [self did: [NSString stringWithFormat: @"Moved %@ to %@.", title, [self vaultForKey: vault].name]
    undoing: undo];
  return VKKeyOf(moved.added.entry);
}

- (BOOL) callPerson: (NSString *)code name: (NSString *)name error: (NSError **)error
{
  VaultStatus s;

  name = [name stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  s = _session == NULL ? VAULT_LOCKED : VKWithBytes(code, ^(VaultBytes c) {
    return VKWithBytes(name, ^(VaultBytes n) { return vault_name_person(self->_session, c, n); });
  });
  if (!VKCheck(s, error))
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
    return VKCheck(VAULT_LOCKED, error);
  known = [[self knownRecovered] mutableCopy];
  for (VKPerson *p in [self vaultForKey: vault].people)
    if (p.wasRecovered)
      [known addObject: knownAs(vault, p.code)];
  /* Someone who's let in this way again later is news again. */
  for (VKVaultInfo *v in _vaults)
    for (VKPerson *p in v.people)
      if (p.wasRecovered && [known containsObject: knownAs(v.key, p.code)])
        [kept addObject: knownAs(v.key, p.code)];
  s = VKWithBytes([kept componentsJoinedByString: @" "], ^(VaultBytes b) {
    return vault_set_setting(self->_session, [knownKey UTF8String], b);
  });
  if (!VKCheck(s, error))
    return NO;
  [self readVaults];
  [self changed];
  return YES;
}

/* As -ask:done:, for what changes a vault or who's in it. */
- (void) askAboutVault: (NSString *)vault job: (VKJob)job done: (VKDone)done
{
  __block NSString *why = @"";
  VKServer *server = [self serverForKey: [self vaultForKey: vault].serverKey];

  if (server == nil)
    {
      done(VKServerError(_session == NULL ? VAULT_LOCKED : VAULT_NOT_FOUND, @""));
      return;
    }
  [server ask: ^(VaultServer *server) {
    VaultStatus s = job(server);
    VaultText *t = NULL;

    if (s == VAULT_REFUSED && vault_server_reason(server, &t) == VAULT_OK)
      why = VKText(vault_text_bytes(t));
    vault_text_free(t);
    return s;
  } done: ^(NSError *error) {
    VaultStatus s = (VaultStatus)[error code];

    if (error != nil && [why isEqual: @"code"])
      error = VKSaying(s, @"That isn’t a whole code. It has 20 letters and numbers.");
    else if (error != nil && [why isEqual: @"not-found"])
      error = VKSaying(s, @"Nobody on this server has that code. Check it with them.");
    else if (error != nil && [why isEqual: @"role"])
      error = VKSaying(s, @"The company’s recovery code goes with recovery, and nobody else’s does.");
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
  VaultID to = VKIDOf(vault);
  NSString *typed = [code copy], *called = [name stringByTrimmingCharactersInSet:
    [NSCharacterSet whitespaceAndNewlineCharacterSet]];

  if ([called length] == 0)
    {
      done(VKSaying(VAULT_BAD_ARGUMENT, @"Say what you call them, so you’ll know who it is."));
      return;
    }
  [self askAboutVault: vault job: ^(VaultServer *server) {
    return VKWithBytes(typed, ^(VaultBytes c) {
      return VKWithBytes(called, ^(VaultBytes n) {
        return vault_server_share(server, &to, c, (VaultRole)role, n);
      });
    });
  } done: ^(NSError *error) {
    if ([error code] == VAULT_EXISTS)
      error = VKSaying(VAULT_EXISTS, @"That’s your own code. Ask them for theirs.");
    else if (role == VKRoleRecovery && [error code] == VAULT_REFUSED
             && [[error localizedDescription] hasPrefix: @"Nobody on this server"])
      error = VKSaying(VAULT_REFUSED, @"That isn’t your company’s recovery code. Check it with your administrator.");
    done(error);
  }];
}

- (void) removePerson: (NSString *)code fromVault: (NSString *)vault
                 done: (void (^)(NSArray<VKRow *> *, NSError *))done
{
  VaultID from = VKIDOf(vault);
  NSString *who = [code copy], *key = [vault copy];

  [self askAboutVault: vault job: ^(VaultServer *server) {
    return VKWithBytes(who, ^(VaultBytes c) { return vault_server_unshare(server, &from, c); });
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
  VaultID i = VKIDOf(vault);
  NSString *new = [name copy];

  [self askAboutVault: vault job: ^(VaultServer *server) {
    return VKWithBytes(new, ^(VaultBytes b) { return vault_server_rename_vault(server, &i, b); });
  } done: done];
}

- (void) findSeen: (void (^)(NSArray<VKRow *> *, NSError *))done
{
  __block VaultHealth *h = NULL;

  [self aside: ^(VaultServer *server) {
    return vault_server_seen(server, &h);
  } at: nil done: ^(VaultStatus s) {
    NSMutableSet *keys = [NSMutableSet set];
    NSMutableArray *rows = [NSMutableArray array];
    NSError *error = nil;

    for (size_t i = 0; i < vault_health_count(h); i++)
      {
        VaultRisk r;

        if (vault_health_row(h, i, &r) == VAULT_OK)
          [keys addObject: VKKeyOf(r.id)];
      }
    vault_health_free(h);
    for (VKRow *r in self->_all)
      if ([keys containsObject: r.key])
        [rows addObject: r];
    if (VKCheck(s, &error))
      done(rows, nil);
    else
      done(nil, error);
  }];
}

- (BOOL) forgetSeen: (NSString *)key error: (NSError **)error
{
  VaultID i = VKIDOf(key);

  return VKCheck(_session == NULL ? VAULT_LOCKED : vault_forget_seen(_session, &i), error);
}

#pragma mark Work accounts

- (BOOL) isSigningIn
{
  return _signIn != NULL;
}

- (BOOL) startSignIn: (VaultSignIn *)flow
{
  if (_signIn != NULL)
    return NO;
  _signIn = flow;
  return YES;
}

- (void) endSignIn
{
  vault_sign_in_free(_signIn);
  _signIn = NULL;
}

- (void) stopSignIn
{
  if (_signIn != NULL)
    vault_sign_in_stop(_signIn);
}

#pragma mark The status bar

- (NSString *) message
{
  return _message;
}

/* With its name, if there are more. */
- (NSString *) stateOf: (VKServer *)v
{
  if ([_servers count] < 2 || [_servers[1] isElsewhere])
    return v.stateText;
  return [NSString stringWithFormat: @"%@: %@", v.title, v.stateText];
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
  VKServer *ill = [self troubledServer];

  if ([ill.problem length] > 0)
    return [self stateOf: ill];
  if (![self hasRecoveryCode])
    return @"No recovery code yet";
  if (ill != nil)
    return [self stateOf: ill];
  /* It says that it's synced once all are. */
  for (NSNumber *state in @[@(VKSyncStarting), @(VKSyncDone)])
    for (VKServer *v in _servers)
      if (!v.isElsewhere && v.state == [state integerValue])
        return v.stateText;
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
