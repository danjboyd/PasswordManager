#import "VMChoose.h"
#import "VMLook.h"

@implementation VMChoose
{
  VKVault *_vault;
  NSArray<NSString *> *_pages;
  VKField _field;
  void (^_done)(VKEntry *);
  NSArray *_items;               /* VKRow, or NSString for a heading */
  NSScrollView *_scroll;
  NSTextField *_words;
  NSButton *_go;
}

- (instancetype) initWithVault: (VKVault *)vault pages: (NSArray *)pages field: (VKField)field
                          done: (void (^)(VKEntry *))done
{
  if ((self = [super initWithNibName: nil bundle: nil]) != nil)
    {
      _vault = vault;
      _pages = [pages copy];
      _field = field;
      _done = [done copy];
      _items = @[];
    }
  return self;
}

- (void) loadView
{
  NSView *v = [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 440, 420)];
  NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier: @"entry"];
  NSButton *cancel = VMButton(@"Cancel", self, @selector(cancel:));
  NSStackView *all, *foot;

  _searchField = [NSSearchField new];
  [_searchField setPlaceholderString: @"Search all logins"];
  [_searchField setDelegate: self];
  _list = [NSTableView new];
  [_list addTableColumn: c];
  [_list setHeaderView: nil];
  [_list setDataSource: self];
  [_list setDelegate: self];
  [_list setTarget: self];
  [_list setDoubleAction: @selector(fill:)];
  [_list setAccessibilityLabel: @"Logins"];
  _scroll = [NSScrollView new];
  [_scroll setDocumentView: _list];
  [_scroll setHasVerticalScroller: YES];
  _words = VMWords(@"");
  [cancel setKeyEquivalent: @"\e"];
  _go = VMButton(@"Fill in", self, @selector(fill:));
  [_go setKeyEquivalent: @"\r"];
  foot = [NSStackView stackViewWithViews: @[]];
  [foot addView: cancel inGravity: NSStackViewGravityTrailing];
  [foot addView: _go inGravity: NSStackViewGravityTrailing];
  all = [NSStackView stackViewWithViews: @[_searchField, _words, _scroll, foot]];
  [all setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [all setAlignment: NSLayoutAttributeLeading];
  [all setEdgeInsets: NSEdgeInsetsMake(16, 16, 16, 16)];
  [all setSpacing: 12];
  for (NSView *s in @[_searchField, _words, _scroll, foot])
    [[[s widthAnchor] constraintEqualToAnchor: [all widthAnchor] constant: -32] setActive: YES];
  [_scroll setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationVertical];
  [v addSubview: all];
  [NSLayoutConstraint activateConstraints: @[
    [[all leadingAnchor] constraintEqualToAnchor: [v leadingAnchor]],
    [[all trailingAnchor] constraintEqualToAnchor: [v trailingAnchor]],
    [[all topAnchor] constraintEqualToAnchor: [v topAnchor]],
    [[all bottomAnchor] constraintEqualToAnchor: [v bottomAnchor]]]];
  [self setView: v];
  [self setPreferredContentSize: NSMakeSize(440, 420)];
  [self say: @""];
}

- (void) say: (NSString *)words
{
  (void)[self view];
  [_words setStringValue: words];
  [_words setHidden: [words length] == 0];
  [_searchField setHidden: ![_vault isUnlocked]];
  [_go setHidden: ![_vault isUnlocked]];
}

/* A code can only come from an entry that has one. */
- (BOOL) has: (VKRow *)r
{
  return _field != VKFieldOneTimeCode
    || [[_vault entryForKey: r.key]  hasField: VKFieldOneTimeCode];
}

- (void) show
{
  NSMutableArray *best = [NSMutableArray array], *rest = [NSMutableArray array], *seen = [NSMutableArray array];
  BOOL searches;

  (void)[self view];
  searches = [[_searchField stringValue] length] > 0;
  [_vault setSearch: [_searchField stringValue]];
  if (!searches)
    for (NSString *p in _pages)
      for (VKRow *r in [_vault rowsForPage: p])
        if (![seen containsObject: r.key] && [self has: r])
          {
            [seen addObject: r.key];
            [best addObject: r];
          }
  for (VKRow *r in [_vault rows])
    if (r.kind == VKKindLogin)
      [rest addObject: r];
  if ([best count] > 0)
    [best insertObject: @"For this site" atIndex: 0];
  _items = searches ? rest : best;
  [_list reloadData];
  [self say: searches || [best count] > 0 ? @""
    : @"Nothing is saved for this site. Search if you know what you want."];
  for (NSUInteger i = 0; i < [_items count]; i++)
    if ([_items[i] isKindOfClass: [VKRow class]])
      {
        [_list selectRowIndexes: [NSIndexSet indexSetWithIndex: i] byExtendingSelection: NO];
        break;
      }
  [_go setEnabled: [_list selectedRow] >= 0];
}

- (void) controlTextDidChange: (NSNotification *)n
{
  (void)n;
  [_vault userIsHere];
  [self show];
}

- (void) vaultLocked
{
  _items = @[];
  [_list reloadData];
  [self say: @"Vault locked itself."];
}

- (NSInteger) numberOfRowsInTableView: (NSTableView *)t { (void)t; return (NSInteger)[_items count]; }

- (BOOL) isHeading: (NSInteger)row { return [_items[(NSUInteger)row] isKindOfClass: [NSString class]]; }

- (BOOL) tableView: (NSTableView *)t shouldSelectRow: (NSInteger)row { (void)t; return ![self isHeading: row]; }

- (CGFloat) tableView: (NSTableView *)t heightOfRow: (NSInteger)row
{
  (void)t;
  return [self isHeading: row] ? 24 : 40;
}

- (NSView *) tableView: (NSTableView *)t viewForTableColumn: (NSTableColumn *)c row: (NSInteger)row
{
  id item = _items[(NSUInteger)row];

  VMRowView *v;

  (void)t; (void)c;
  if ([item isKindOfClass: [NSString class]])
    return VMLabel(item, [NSFont systemFontOfSize: 11 weight: NSFontWeightSemibold], [NSColor secondaryLabelColor]);
  v = [VMRowView new];
  [v showTitle: [item title] under: [_vault subtitleOf: item] kind: [(VKRow *)item kind]];
  return v;
}

- (void) tableViewSelectionDidChange: (NSNotification *)n
{
  (void)n;
  [_go setEnabled: [_list selectedRow] >= 0];
}

- (void) fill: (id)sender
{
  NSInteger row = [_list selectedRow];
  VKEntry *e;

  (void)sender;
  if (row < 0 || [self isHeading: row])
    return;
  e = [_vault entryForKey: [_items[(NSUInteger)row] key]];
  if (e == nil)
    [self say: @"That entry isn’t there any more."];
  else if (_field == VKFieldOneTimeCode && ![e hasField: VKFieldOneTimeCode])
    [self say: [NSString stringWithFormat: @"%@ has no one-time code.", e.title]];
  else
    _done(e);
}

- (void) cancel: (id)sender { (void)sender; _done(nil); }

@end
