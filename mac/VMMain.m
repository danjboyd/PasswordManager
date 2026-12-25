#import "VMMain.h"
#import "VMLook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/* The list: letters start a search, and Return copies. */
@interface VMList : NSTableView
@property (weak) VMMain *main;
@end
@implementation VMList
- (void) keyDown: (NSEvent *)e
{
  NSString *c = [e characters];
  unichar k = [c length] > 0 ? [c characterAtIndex: 0] : 0;

  if (k == '\r' || k == 3)
    [_main copyMain: nil];
  else if (k == NSDeleteCharacter || k == NSBackspaceCharacter || k == NSDeleteFunctionKey)
    [_main deleteEntry: nil];
  else if (([e modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) == 0
           && [[NSCharacterSet alphanumericCharacterSet] characterIsMember: k])
    {
      [_main focusSearch: nil];
      [[_main.searchField currentEditor] insertText: c];
    }
  else
    [super keyDown: e];
}
@end

@implementation VMMain
{
  VKVault *_vault;
  NSArray *_items;               /* VKRow, or NSString for a category */
  NSString *_selected;
  NSSplitViewController *_split;
  NSLayoutConstraint *_listUnderMenu, *_listAtTop;
  NSViewController *_body;
  VMFirst *_first;
  NSTextField *_message, *_reminder;
  NSButton *_undo, *_answer;
  NSPopUpButton *_vaults;
  NSSearchToolbarItem *_search;
  BOOL _filling, _cardWaits;
}

- (instancetype) initWithVault: (VKVault *)vault
{
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 900, 600)
    styleMask: NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
      | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
    backing: NSBackingStoreBuffered defer: YES];

  if ((self = [super initWithWindow: w]) == nil)
    return nil;
  _vault = vault;
  _items = @[];
  [w setTitle: @"Vault"];
  [w setMinSize: NSMakeSize(720, 440)];
  [w setDelegate: self];
  [w setReleasedWhenClosed: NO];
  /* What's in it isn't for screen sharing or recording. */
#ifndef VAULT_TESTS
  [w setSharingType: NSWindowSharingNone];
#endif
  [self makeBody];
  __weak VMMain *me = self;
  _first = [[VMFirst alloc] initWithVault: vault opened: ^{ [me switchScreens]; }];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(changed:)
                                               name: VKVaultDidChangeNotification object: vault];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(locked:)
                                               name: VKVaultDidLockNotification object: vault];
  [self switchScreens];
  [w center];
  [w setFrameAutosaveName: @"Main"];
  return self;
}

/* ---- Laying out ---- */

- (void) makeBody
{
  NSViewController *side = [NSViewController new];
  NSScrollView *scroll = [NSScrollView new];
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier: @"entry"];
  VMList *list = [VMList new];
  NSStackView *bar;
  NSView *left = [NSView new], *all = [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 900, 600)];
  NSView *gap = [NSView new];
  __weak VMMain *me = self;

  [list addTableColumn: column];
  [list setHeaderView: nil];
  [list setStyle: NSTableViewStyleSourceList];
  [list setRowSizeStyle: NSTableViewRowSizeStyleCustom];
  [list setFloatsGroupRows: NO];
  [list setDataSource: self];
  [list setDelegate: self];
  [list setMain: self];
  [list setAccessibilityLabel: @"Passwords"];
  _list = list;
  [scroll setDocumentView: list];
  [scroll setHasVerticalScroller: YES];
  [scroll setDrawsBackground: NO];
  _vaults = [[NSPopUpButton alloc] initWithFrame: NSZeroRect pullsDown: NO];
  [_vaults setTarget: self];
  [_vaults setAction: @selector(pickVault:)];
  [_vaults setAccessibilityLabel: @"Vault"];
  for (NSView *v in @[_vaults, scroll])
    {
      [v setTranslatesAutoresizingMaskIntoConstraints: NO];
      [left addSubview: v];
    }
  /* With one vault there's no menu, and the list takes its place. */
  _listUnderMenu = [[scroll topAnchor] constraintEqualToAnchor: [_vaults bottomAnchor] constant: 6];
  _listAtTop = [[scroll topAnchor] constraintEqualToAnchor: [[left safeAreaLayoutGuide] topAnchor]];
  [NSLayoutConstraint activateConstraints: @[
    [[_vaults topAnchor] constraintEqualToAnchor: [[left safeAreaLayoutGuide] topAnchor] constant: 4],
    [[_vaults leadingAnchor] constraintEqualToAnchor: [left leadingAnchor] constant: 12],
    [[_vaults trailingAnchor] constraintEqualToAnchor: [left trailingAnchor] constant: -12],
    [[scroll leadingAnchor] constraintEqualToAnchor: [left leadingAnchor]],
    [[scroll trailingAnchor] constraintEqualToAnchor: [left trailingAnchor]],
    [[scroll bottomAnchor] constraintEqualToAnchor: [left bottomAnchor]],
    _listAtTop,
  ]];
  [side setView: left];

  _card = [[VMCard alloc] initWithVault: _vault];
  [_card setMoved: ^(NSString *key) { [me selectAfter: key]; }];
  _split = [NSSplitViewController new];
  {
    NSSplitViewItem *a = [NSSplitViewItem sidebarWithViewController: side];

    [a setMinimumThickness: 240];
    [a setMaximumThickness: 400];
    [a setCanCollapse: NO];
    [_split addSplitViewItem: a];
    a = [NSSplitViewItem splitViewItemWithViewController: _card];
    [a setMinimumThickness: 420];
    [_split addSplitViewItem: a];
  }

  _message = VMLabel(@"", [NSFont systemFontOfSize: 12], [NSColor labelColor]);
  [_message setLineBreakMode: NSLineBreakByTruncatingTail];
  [_message setContentCompressionResistancePriority: 200
                                     forOrientation: NSLayoutConstraintOrientationHorizontal];
  _reminder = VMLabel(@"", [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor]);
  _undo = VMButton(@"Undo", self, @selector(undo:));
  [_undo setControlSize: NSControlSizeSmall];
  [gap setContentHuggingPriority: 1 forOrientation: NSLayoutConstraintOrientationHorizontal];
  _answer = VMButton(@"", self, @selector(answer:));
  [_answer setControlSize: NSControlSizeSmall];
  bar = [NSStackView stackViewWithViews: @[_message, _undo, _answer, gap, _reminder]];
  [bar setEdgeInsets: NSEdgeInsetsMake(0, 14, 0, 14)];
  for (NSView *v in @[[_split view], bar])
    {
      [v setTranslatesAutoresizingMaskIntoConstraints: NO];
      [all addSubview: v];
      [NSLayoutConstraint activateConstraints: @[
        [[v leadingAnchor] constraintEqualToAnchor: [all leadingAnchor]],
        [[v trailingAnchor] constraintEqualToAnchor: [all trailingAnchor]],
      ]];
    }
  [NSLayoutConstraint activateConstraints: @[
    [[[_split view] topAnchor] constraintEqualToAnchor: [all topAnchor]],
    [[[_split view] bottomAnchor] constraintEqualToAnchor: [bar topAnchor]],
    [[bar bottomAnchor] constraintEqualToAnchor: [all bottomAnchor]],
    [[bar heightAnchor] constraintEqualToConstant: 28],
  ]];
  _body = [NSViewController new];
  [_body addChildViewController: _split];
  [_body setView: all];
}

- (void) makeToolbar
{
  NSToolbar *t = [[NSToolbar alloc] initWithIdentifier: @"Main"];

  [t setDelegate: self];
  [t setDisplayMode: NSToolbarDisplayModeIconOnly];
  [[self window] setToolbar: t];
  [[self window] setToolbarStyle: NSWindowToolbarStyleUnified];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)t
{
  (void)t;
  return @[NSToolbarSidebarTrackingSeparatorItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier,
           @"search", @"add", @"lock"];
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)t
{
  return [self toolbarDefaultItemIdentifiers: t];
}

- (NSToolbarItem *) toolbar: (NSToolbar *)t itemForItemIdentifier: (NSToolbarItemIdentifier)name
  willBeInsertedIntoToolbar: (BOOL)will
{
  NSToolbarItem *i;

  (void)t; (void)will;
  if ([name isEqual: @"search"])
    {
      _search = [[NSSearchToolbarItem alloc] initWithItemIdentifier: name];
      [[_search searchField] setDelegate: self];
      [[_search searchField] setPlaceholderString: @"Search"];
      [[_search searchField] setStringValue: [_vault search] ?: @""];
      return _search;
    }
  i = [[NSToolbarItem alloc] initWithItemIdentifier: name];
  if ([name isEqual: @"add"])
    {
      [i setLabel: @"Add"];
      [i setTitle: @"Add"];
      [i setToolTip: @"Add a password"];
      [i setImage: [NSImage imageWithSystemSymbolName: @"plus" accessibilityDescription: @"Add"]];
      [i setAction: @selector(addEntry:)];
    }
  else
    {
      [i setLabel: @"Lock"];
      [i setToolTip: @"Lock the vault"];
      [i setImage: [NSImage imageWithSystemSymbolName: @"lock" accessibilityDescription: @"Lock"]];
      [i setAction: @selector(lock:)];
    }
  [i setTarget: self];
  return i;
}

- (NSSearchField *) searchField { return [_search searchField]; }

- (void) switchScreens
{
  NSWindow *w = [self window];
  NSRect f = [w frame];

  if ([_vault isUnlocked])
    {
      [w setContentViewController: _body];
      [self makeToolbar];
      _selected = nil;
      [self refresh];
      [self selectKey: [self firstKey]];
      [w makeFirstResponder: _list];
    }
  else
    {
      NSText *typing = [w fieldEditor: NO forObject: nil];

      [_card setKey: nil];
      _selected = nil;
      _items = @[];
      [_list reloadData];
      _search = nil;
      [w setToolbar: nil];
      [w setContentViewController: _first];
      [typing setString: @""];
      [[w undoManager] removeAllActions];
      /* The old list and card still have names and sites in them. */
      [self makeBody];
      [_first show];
    }
  [w setFrame: f display: YES];
}

- (void) locked: (NSNotification *)n
{
  (void)n;
  if ([[self window] attachedSheet] != nil)
    [[self window] endSheet: [[self window] attachedSheet] returnCode: NSModalResponseCancel];
  [self switchScreens];
}

/* ---- The list ---- */

- (void) changed: (NSNotification *)n
{
  (void)n;
  if (![_vault isUnlocked] || [[self window] contentViewController] != _body)
    return;
  [self refresh];
}

- (void) refresh
{
  NSArray *rows = [_vault rows];
  NSMutableArray *items = [NSMutableArray array];
  NSString *last = nil;

  for (VKRow *r in rows)
    {
      if ([_vault hasCategories] && !r.isDraft && ![r.category isEqual: last])
        {
          last = r.category;
          [items addObject: [last length] > 0 ? last : @"Others"];
        }
      [items addObject: r];
    }
  if (![self is: items like: _items])
    {
      _items = items;
      _filling = YES;
      [_list reloadData];
      [self mark];
      _filling = NO;
      if (!_cardWaits)
        [_card refresh];
    }
  {
    NSString *title = nil, *notice = [self noticeWithButton: &title];

    /* What just happened comes first, while it can be taken back. */
    if ([_vault messageHasUndo])
      notice = nil;
    [_message setStringValue: notice ?: [_vault message]];
    [_undo setHidden: ![_vault messageHasUndo]];
    [_answer setHidden: notice == nil];
    if (notice != nil)
      [_answer setTitle: title];
  }
  [_reminder setStringValue: [_vault reminder]];
  [_card refreshCode];
  [self refreshVaults];
  [[self window] setSubtitle: [_vault showsDeleted] ? @"Recently deleted"
    : [_vault mainServer].address != nil ? [_vault mainServer].title : @"This " VK_HERE];
}

/* Something that needs this person, with a button that starts it. */
- (NSString *) noticeWithButton: (NSString **)title
{
  for (VKVaultInfo *v in [_vault vaults])
    if (v.recoveryWasUsed)
      {
        *title = @"See who";
        return [NSString stringWithFormat: @"Recovery was used on %@.", v.name];
      }
  if (![_vault isSigningIn])
    for (VKServer *v in [_vault servers])
      if (v.state == VKSyncSignIn)
        {
          *title = @"Sign in…";
          return [[_vault servers] count] < 2
            ? @"Sign in at work again to keep syncing. Everything here still opens."
            : [NSString stringWithFormat: @"Sign in to %@ again to keep syncing. Everything here still opens.", v.title];
        }
  return nil;
}

- (void) answer: (id)sender
{
  VMSettings *s = _settings != nil ? _settings() : nil;

  (void)sender;
  for (VKVaultInfo *v in [_vault vaults])
    if (v.recoveryWasUsed)
      {
        [s.vaults showPeopleOf: v.key];
        [s showTab: 3];
        return;
      }
  for (VKServer *v in [_vault servers])
    if (v.state == VKSyncSignIn)
      {
        [s showTab: 2];
        [s.servers signInAgain: v];
        return;
      }
}

/* The vaults an entry could go to from the one it's in. */
- (NSArray *) othersThan: (NSString *)vault
{
  return [[_vault vaults] filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat: @"hasLeft == NO AND key != %@", vault ?: @""]];
}

- (IBAction) moveEntry: (id)sender
{
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;
  VKVaultInfo *from = [_vault vaultForKey: r.vaultKey ?: @""];
  NSArray *to = [self othersThan: r.vaultKey];
  NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame: NSZeroRect pullsDown: NO];
  NSAlert *a = [NSAlert new];
  NSString *seen = @"Everyone in that vault will be able to see and change it.", *key = r.key;
  NSUInteger alone = 0;

  (void)sender;
  if (r == nil || r.isDraft || [to count] == 0)
    return;
  [_card commit];
  for (VKVaultInfo *v in to)
    {
      alone += v.isPrivate ? 1 : 0;
      [[p menu] addItemWithTitle: v.isPrivate ? v.name : [NSString stringWithFormat: @"%@ (%lu %@)", v.name,
        (unsigned long)[v.people count], [v.people count] == 1 ? @"person" : @"people"] action: NULL keyEquivalent: @""];
    }
  if (alone > 0)
    seen = alone == [to count] ? @"Only you will see it there."
      : @"Everyone in that vault will be able to see and change it, if it’s a shared one.";
  [p setAccessibilityLabel: @"Vault"];
  [p sizeToFit];
  [a setMessageText: [NSString stringWithFormat: @"Move %@ to another vault", r.title]];
  [a setInformativeText: from.isPrivate ? seen
    : [seen stringByAppendingFormat: @" People in %@ may still know it.", from.name]];
  [a setAccessoryView: p];
  [a addButtonWithTitle: @"Move"];
  [a addButtonWithTitle: @"Cancel"];
  [a beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse answer) {
    NSInteger i = [p indexOfSelectedItem];
    NSError *error = nil;
    NSString *new;

    if (answer != NSAlertFirstButtonReturn || i < 0 || ![self->_vault isUnlocked])
      return;
    new = [self->_vault moveKey: key toVault: [to[(NSUInteger)i] key] error: &error];
    if (![self check: new != nil error: error])
      return;
    [self refresh];
    [self selectKey: [self indexOf: new] >= 0 ? new : [self firstKey]];
  }];
}

/* Rows are made anew only when something in the vault changed. */
- (BOOL) is: (NSArray *)a like: (NSArray *)b
{
  if ([a count] != [b count])
    return NO;
  for (NSUInteger i = 0; i < [a count]; i++)
    if (a[i] != b[i] && !([a[i] isKindOfClass: [NSString class]] && [a[i] isEqual: b[i]]))
      return NO;
  return YES;
}

- (void) refreshVaults
{
  NSArray *all = [_vault vaults];
  NSMutableArray *names = [NSMutableArray arrayWithObject: @"All vaults"];

  [names addObjectsFromArray: [all valueForKey: @"name"]];
  [_vaults setHidden: [all count] < 2];
  [[_vaults isHidden] ? _listUnderMenu : _listAtTop setActive: NO];
  [[_vaults isHidden] ? _listAtTop : _listUnderMenu setActive: YES];
  if ([[_vaults itemTitles] isEqual: names])
    return;
  [_vaults removeAllItems];
  for (NSString *n in names)
    [[_vaults menu] addItemWithTitle: n action: NULL keyEquivalent: @""];
  for (NSUInteger i = 0; i < [all count]; i++)
    if ([[all[i] key] isEqual: [_vault shownVault]])
      [_vaults selectItemAtIndex: (NSInteger)i + 1];
}

- (void) pickVault: (id)sender
{
  NSInteger i = [_vaults indexOfSelectedItem];
  NSArray *all = [_vault vaults];

  (void)sender;
  [_card commit];
  [_vault setShownVault: i > 0 && i <= (NSInteger)[all count] ? [all[(NSUInteger)i - 1] key] : nil];
  [self refresh];
  [self selectKey: [self firstKey]];
}

- (NSString *) firstKey
{
  for (id i in _items)
    if ([i isKindOfClass: [VKRow class]])
      return [i isDraft] ? VMDraftKey : [i key];
  return nil;
}

- (NSInteger) indexOf: (NSString *)key
{
  for (NSUInteger i = 0; i < [_items count]; i++)
    if ([_items[i] isKindOfClass: [VKRow class]]
        && ([_items[i] isDraft] ? [key isEqual: VMDraftKey] : [[_items[i] key] isEqual: key]))
      return (NSInteger)i;
  return -1;
}

- (void) mark
{
  NSInteger i = [self indexOf: _selected];

  if (i >= 0)
    [_list selectRowIndexes: [NSIndexSet indexSetWithIndex: (NSUInteger)i] byExtendingSelection: NO];
  else
    [_list deselectAll: nil];
}

/* Making the card takes longer than searching, so it waits for a pause in the
 * typing. Whatever acts on it calls this first. */
- (void) showCard
{
  [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(showCard) object: nil];
  _cardWaits = NO;
  [_card setKey: _selected];
}

- (void) selectKey: (NSString *)key
{
  [self markKey: key];
  [self showCard];
}

- (void) markKey: (NSString *)key
{
  _selected = [key copy];
  _filling = YES;
  [self mark];
  _filling = NO;
  if ([_list selectedRow] >= 0)
    [_list scrollRowToVisible: [_list selectedRow]];
}

/* The card says what to show next: nil is the one now in the old one's place. */
- (void) selectAfter: (NSString *)key
{
  NSInteger i = [self indexOf: _selected];

  [self refresh];
  if (key == nil)
    {
      for (i = MAX(i, 0); i < (NSInteger)[_items count]; i++)
        if ([_items[(NSUInteger)i] isKindOfClass: [VKRow class]])
          break;
      key = i < (NSInteger)[_items count] ? [_items[(NSUInteger)i] key] : [self firstKey];
    }
  _selected = nil;
  [_card setKey: nil];
  [self selectKey: key];
  [[self window] makeFirstResponder: _list];
}

- (NSInteger) numberOfRowsInTableView: (NSTableView *)t
{
  (void)t;
  return (NSInteger)[_items count];
}

- (BOOL) tableView: (NSTableView *)t isGroupRow: (NSInteger)row
{
  (void)t;
  return [_items[(NSUInteger)row] isKindOfClass: [NSString class]];
}

- (BOOL) tableView: (NSTableView *)t shouldSelectRow: (NSInteger)row
{
  return ![self tableView: t isGroupRow: row];
}

- (CGFloat) tableView: (NSTableView *)t heightOfRow: (NSInteger)row
{
  return [self tableView: t isGroupRow: row] ? 26 : 46;
}

- (NSView *) tableView: (NSTableView *)t viewForTableColumn: (NSTableColumn *)c row: (NSInteger)row
{
  VKRow *r = _items[(NSUInteger)row];
  VMRowView *v;

  (void)c;
  if ([r isKindOfClass: [NSString class]])
    {
      NSTableCellView *g = [NSTableCellView new];
      NSTextField *l = VMLabel((NSString *)r, [NSFont systemFontOfSize: 11 weight: NSFontWeightSemibold],
                               [NSColor secondaryLabelColor]);

      [l setFrame: NSMakeRect(4, 4, 300, 16)];
      [l setAutoresizingMask: NSViewWidthSizable];
      [g addSubview: l];
      [g setTextField: l];
      return g;
    }
  v = [t makeViewWithIdentifier: @"entry" owner: self];
  if (v == nil)
    {
      v = [VMRowView new];
      [v setIdentifier: @"entry"];
    }
  [v showTitle: r.isDraft && [r.title length] == 0 ? @"New password" : r.title
         under: [_vault subtitleOf: r] kind: r.kind];
  return v;
}

- (void) tableViewSelectionDidChange: (NSNotification *)n
{
  NSInteger i = [_list selectedRow];
  VKRow *r = i >= 0 && i < (NSInteger)[_items count] ? _items[(NSUInteger)i] : nil;

  (void)n;
  if (_filling || r == nil)
    return;
  _selected = r.isDraft ? VMDraftKey : r.key;
  [self showCard];
}

/* ---- Searching ---- */

- (void) controlTextDidChange: (NSNotification *)n
{
  if ([n object] != [self searchField])
    return;
  [_card commit];
  _cardWaits = YES;
  /* This tells -changed:, which shows it. */
  [_vault setSearch: [[self searchField] stringValue]];
  [self markKey: [self firstKey]];
  [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(showCard) object: nil];
  [self performSelector: @selector(showCard) withObject: nil afterDelay: 0.12];
}

- (BOOL) control: (NSControl *)c textView: (NSTextView *)t doCommandBySelector: (SEL)a
{
  (void)t;
  if (c != [self searchField])
    return NO;
  if (a == @selector(insertNewline:))
    [self copyMain: nil];
  else if (a == @selector(moveDown:) || a == @selector(moveUp:))
    {
      NSInteger step = a == @selector(moveDown:) ? 1 : -1, i = [_list selectedRow] + step;

      while (i >= 0 && i < (NSInteger)[_items count] && ![_items[(NSUInteger)i] isKindOfClass: [VKRow class]])
        i += step;
      if (i >= 0 && i < (NSInteger)[_items count])
        [_list selectRowIndexes: [NSIndexSet indexSetWithIndex: (NSUInteger)i] byExtendingSelection: NO];
    }
  else
    return NO;
  return YES;
}

/* ---- Commands ---- */

- (BOOL) check: (BOOL)ok error: (NSError *)error
{
  if (!ok)
    [_vault say: [error localizedDescription] ?: @"That didn’t work."];
  return ok;
}

- (IBAction) addEntry: (id)sender
{
  (void)sender;
  if (![_vault isUnlocked])
    return;
  [_card commit];
  [_vault setShowsDeleted: NO];
  [_vault setSearch: @""];
  [[self searchField] setStringValue: @""];
  (void)[_vault startDraft];
  [self refresh];
  [self selectKey: VMDraftKey];
}

- (IBAction) lock: (id)sender
{
  (void)sender;
  [_card commit];
  [_vault lock];
}

- (IBAction) undo: (id)sender
{
  NSResponder *r = [[self window] firstResponder];
  NSError *error = nil;
  NSString *key;

  /* While typing, it's the typing that's undone. */
  if (sender != _undo && [r isKindOfClass: [NSTextView class]] && [[(NSTextView *)r undoManager] canUndo])
    {
      [[(NSTextView *)r undoManager] undo];
      return;
    }
  key = [_vault undo: &error];
  if ([self check: key != nil error: error])
    {
      [self refresh];
      [self selectKey: [self indexOf: key] >= 0 ? key : [self firstKey]];
    }
}

- (IBAction) deleteEntry: (id)sender { (void)sender; [self showCard]; [_card deleteEntry]; }
- (IBAction) copyMain: (id)sender { (void)sender; [self showCard]; [_card copyMain]; }

- (IBAction) copyUsername: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if (_selected != nil)
    (void)[self check: [_vault copyField: VKFieldUsername ofKey: _selected error: &error] error: error];
}

- (IBAction) copyCode: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if (_selected != nil)
    (void)[self check: [_vault copyField: VKFieldOneTimeCode ofKey: _selected error: &error] error: error];
}

- (IBAction) focusSearch: (id)sender
{
  (void)sender;
  [_search beginSearchInteraction];
}

- (IBAction) toggleDeleted: (id)sender
{
  (void)sender;
  [_card commit];
  [_vault setShowsDeleted: ![_vault showsDeleted]];
  [self refresh];
  [self selectKey: [self firstKey]];
}

/* Reused, weak and old passwords, each a line that leads to its entry. */
- (IBAction) showHealth: (id)sender
{
  (void)sender;
  [_vault checkHealth: ^(NSArray *all, NSError *error) {
    NSMenu *m = [[NSMenu alloc] initWithTitle: @"Health"];

    if (![self check: all != nil error: error])
      return;
    if ([all count] == 0)
      {
        [self->_vault say: @"Nothing to fix. No password is reused, easy to guess or older than three years."];
        return;
      }
    for (VKRisk *r in all)
      {
        NSMutableArray *why = [NSMutableArray array];
        NSMenuItem *i = [NSMenuItem new];

        if (r.reused) [why addObject: @"reused"];
        if (r.weak) [why addObject: @"weak"];
        if (r.seen) [why addObject: @"seen by someone who left"];
        if (r.old) [why addObject: @"old"];
        [i setTitle: r.row.title];
        [i setSubtitle: [[why componentsJoinedByString: @", "] capitalizedString]];
        [i setRepresentedObject: r.row.key];
        [i setTarget: self];
        [i setAction: @selector(goTo:)];
        [m addItem: i];
      }
    [m popUpMenuPositioningItem: nil atLocation: NSMakePoint(20, 20) inView: [self->_card view]];
  }];
}

- (void) goTo: (NSMenuItem *)i
{
  [_vault setSearch: @""];
  [self refresh];
  [self selectKey: [i representedObject]];
}

/* ---- Files ---- */

- (IBAction) bringIn: (id)sender
{
  NSOpenPanel *p = [NSOpenPanel openPanel];

  (void)sender;
  [p setMessage: @"A KeePass file, or a CSV file from another password manager"];
  [p setAllowedContentTypes: @[[UTType typeWithFilenameExtension: @"kdbx"], UTTypeCommaSeparatedText]];
  [p beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
    NSString *path = [[p URL] path];

    if (r != NSModalResponseOK || ![self->_vault isUnlocked])
      return;
    if (![VKVault fileNeedsPassword: path])
      {
        [self bringIn: path password: @""];
        return;
      }
    [p orderOut: nil];
    VMAsk([self window], @"This file’s password", [path lastPathComponent], @[@"Password"], YES,
          @"Bring in", ^(NSArray *v) { [self bringIn: path password: v[0]]; });
  }];
}

- (void) bringIn: (NSString *)path password: (NSString *)password
{
  [_vault importFile: path password: password done: ^(VKReport *report, NSError *error) {
    if (![self check: report != nil error: error] || [report.lines count] == 0)
      return;
    NSAlert *a = [NSAlert new];

    [a setMessageText: [NSString stringWithFormat: @"%ld added, %ld already here", (long)report.added,
      (long)report.already]];
    [a setInformativeText: [report.lines componentsJoinedByString: @"\n"]];
    [a beginSheetModalForWindow: [self window] completionHandler: nil];
  }];
}

/* The core writes a file beside the one that was chosen and then swaps them.
 * The sandbox allows only the chosen one, so it's made in our own folder. */
- (void) save: (NSString *)name then: (BOOL (^)(NSString *path))then
{
  NSSavePanel *p = [NSSavePanel savePanel];

  [p setNameFieldStringValue: name];
  [p setExtensionHidden: NO];
  [p beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
    NSString *path = [folder stringByAppendingPathComponent: [[p URL] lastPathComponent] ?: name];
    NSError *error = nil;
    NSData *d;

    if (r != NSModalResponseOK || ![self->_vault isUnlocked]
        || ![self check: [files createDirectoryAtPath: folder withIntermediateDirectories: YES
                                           attributes: @{ NSFilePosixPermissions: @0700 } error: &error]
                  error: error])
      return;
    if (then(path))
      {
        d = [NSData dataWithContentsOfFile: path options: 0 error: &error];
        (void)[self check: d != nil && [d writeToURL: [p URL] options: 0 error: &error] error: error];
      }
    [files removeItemAtPath: folder error: NULL];
  }];
}

- (IBAction) exportKeePass: (id)sender
{
  (void)sender;
  VMAsk([self window], @"Choose a password for the KeePass file", @"Whoever has it can open the file.",
        @[@"Password", @"The same again"], YES, @"Go on", ^(NSArray *v) {
    if ([v[0] length] == 0 || ![v[0] isEqual: v[1]])
      {
        [self->_vault say: @"The two passwords don’t match. Nothing was exported."];
        return;
      }
    [self save: @"Passwords.kdbx" then: ^BOOL(NSString *path) {
      NSError *error = nil;

      return [self check: [self->_vault exportKeePassTo: path password: v[0] error: &error] error: error];
    }];
  });
}

- (IBAction) exportCSV: (id)sender
{
  NSAlert *a = [NSAlert new];

  (void)sender;
  [a setMessageText: @"Anyone can read a CSV file"];
  [a setInformativeText: @"It holds every password as plain text. Delete it once you’ve used it."];
  [a addButtonWithTitle: @"Export"];
  [a addButtonWithTitle: @"Cancel"];
  [a beginSheetModalForWindow: [self window] completionHandler: ^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn)
      return;
    [self save: @"Passwords.csv" then: ^BOOL(NSString *path) {
      NSError *error = nil;

      return [self check: [self->_vault exportCSVTo: path error: &error] error: error];
    }];
  }];
}

- (IBAction) saveCopy: (id)sender
{
  (void)sender;
  VMSaveCopy([self window], _vault, ^(NSString *words) { [self->_vault say: words]; });
}

- (BOOL) validateMenuItem: (NSMenuItem *)item
{
  SEL a = [item action];
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;
  BOOL entry = r != nil && !r.isDraft;

  if (![_vault isUnlocked] || [[self window] attachedSheet] != nil)
    return NO;
  if (a == @selector(toggleDeleted:))
    [item setState: [_vault showsDeleted] ? NSControlStateValueOn : NSControlStateValueOff];
  if (a == @selector(undo:))
    {
      NSResponder *f = [[self window] firstResponder];

      return [_vault canUndo] || ([f isKindOfClass: [NSTextView class]] && [[(NSTextView *)f undoManager] canUndo]);
    }
  if (a == @selector(moveEntry:))
    return entry && ![_vault showsDeleted] && [[self othersThan: r.vaultKey] count] > 0;
  if (a == @selector(deleteEntry:))
    return entry && ![_vault showsDeleted];
  if (a == @selector(copyMain:))
    return entry;
  if (a == @selector(copyUsername:))
    return entry && [r.username length] > 0;
  if (a == @selector(copyCode:))
    return entry && [[_vault entryForKey: _selected] hasField: VKFieldOneTimeCode];
  return YES;
}

@end

void
VMAsk(NSWindow *window, NSString *title, NSString *text, NSArray *labels, BOOL secret, NSString *go,
      void (^done)(NSArray *))
{
  NSAlert *a = [NSAlert new];
  NSStackView *s = [NSStackView new];
  NSMutableArray *fields = [NSMutableArray array];

  [s setOrientation: NSUserInterfaceLayoutOrientationVertical];
  [s setAlignment: NSLayoutAttributeLeading];
  [s setSpacing: 4];
  for (NSString *l in labels)
    {
      NSTextField *f = secret ? [NSSecureTextField new] : [NSTextField new];

      [f setAccessibilityLabel: l];
      [[[f widthAnchor] constraintEqualToConstant: 280] setActive: YES];
      [s addArrangedSubview: VMLabel(l, [NSFont systemFontOfSize: 12], [NSColor secondaryLabelColor])];
      [s addArrangedSubview: f];
      [s setCustomSpacing: 10 afterView: f];
      [fields addObject: f];
    }
  [s setFrameSize: [s fittingSize]];
  [a setMessageText: title];
  [a setInformativeText: text];
  [a setAccessoryView: s];
  [a addButtonWithTitle: go];
  [a addButtonWithTitle: @"Cancel"];
  [a layout];
  [[a window] setInitialFirstResponder: [fields firstObject]];
  [a beginSheetModalForWindow: window completionHandler: ^(NSModalResponse r) {
    NSArray *values = [fields valueForKey: @"stringValue"];

    for (NSTextField *f in fields)
      [f setStringValue: @""];
    if (r == NSAlertFirstButtonReturn)
      done(values);
  }];
}
