#include <objc/runtime.h>
#import "VTMainPrivate.h"
#import <GNUstepGUI/GSTheme.h>
#import "vault.h"

/* The card can ask for the name too, which isn't one of a kind's fields. */
static NSString *const draftKey = @"draft";

/* GNUstep's own, without a public way to ask. */
@protocol VTBar <NSObject>
- (id<VTBar>) _toolbarView;
- (void) _reload;
@end

@implementation VTMain

- (instancetype) initWithWindow: (VTWindow *)w vault: (VKVault *)v
{
  if ((self = [super init]) != nil)
    {
      _window = w;
      _vault = v;
      _revealed = [NSMutableSet set];
      _asked = [NSMutableSet set];
      [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(vaultChanged:)
                                                   name: VKVaultDidChangeNotification object: v];
    }
  return self;
}

- (void) dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
}

- (void) show
{
  _doc = [_window showScreen: @"Main" owner: self];
}

/* ---- VTScreen ---- */

- (void) screenDidAppear
{
  /* Trellis forgets that they have no background of their own. */
  [_list setDrawsBackground: NO];
  [_cardScroll setDrawsBackground: NO];
  [_list setDataSource: self];
  [_list setAutohidesScrollers: YES];
  [_list setHasHorizontalScroller: NO];
  [_searchField setDelegate: self];
  /* Its × says so only this way. */
  [_searchField setTarget: self];
  [_searchField setAction: @selector(searchPressed:)];
  _shownRows = nil;
  [self fitWidth];
  [self refreshChooser];
  [self refreshList];
  if (_selected == nil && [_vault draft] == nil)
    _selected = [self firstKey];
  else if ([_vault draft] != nil)
    _selected = draftKey;
  [self selectionMoved];
  [self refreshStatus];
  /* The templates come with the document, which -show hasn't got yet. */
  [self performSelector: @selector(appeared) withObject: nil afterDelay: 0];
}

- (void) appeared
{
  [self buildCard];
  [_window makeFirstResponder: _searchField];
}

- (void) screenWillGo
{
  _editing = 0;
  _wrongField = 0;
  _refused = _whyNot = nil;
  _input = nil;
  _codeLabel = nil;
  _generated = _offered = nil;
  _selected = nil;
  _reportLines = nil;
  _panel = _panelVault = _panelServer = _seenBy = _page = _newName = _newAddress = nil;
  _shownVaults = _shownPeople = _draftVaults = _seen = nil;
  _replaced = nil;
  _fromSeen = NO;
  _risks = nil;
  _risk = nil;
  [_revealed removeAllObjects];
  [_asked removeAllObjects];
  [_searchField setStringValue: @""];
  [_filePasswordField setStringValue: @""];
  [_exportPasswordField setStringValue: @""];
  [_exportAgainField setStringValue: @""];
  [_codeText setStringValue: @""];
  [self clearPanelFields];
  [[TRDialog shownDialogForWindow: _window] end];
  [self clear: _cardHolder];
  _items = nil;
  _shownRows = nil;
  [_list setDataSource: nil];
  [NSObject cancelPreviousPerformRequestsWithTarget: self];
  [self letGo];
}

/* The screen is made anew when it's shown again. Until then nothing may keep
 * the old one: its labels still have names and sites in them. */
- (void) letGo
{
  unsigned int n = 0;
  objc_property_t *all = class_copyPropertyList([VTMain class], &n);

  for (unsigned int i = 0; i < n; i++)
    {
      NSString *name = [NSString stringWithUTF8String: property_getName(all[i])];
      id v = [self valueForKey: name];

      /* The toolkit may keep one of them a little longer. */
      if ([v isKindOfClass: [NSTextField class]])
        [v setStringValue: @""];
      if ([v isKindOfClass: [NSView class]] || [v isKindOfClass: [TRDialog class]])
        [self setValue: nil forKey: name];
    }
  free(all);
  _doc = nil;
}

- (NSArray *) secretFields
{
  NSMutableArray *a = [NSMutableArray array];

  for (NSString *name in @[@"companyInPiece", @"helloPassField", @"pinPassField", @"pinField", @"pinAgainField",
                           @"recoveryField", @"currentField", @"changedField", @"changedAgainField",
                           @"filePasswordField", @"exportPasswordField", @"exportAgainField"])
    {
      id f = [self valueForKey: name];

      if (f != nil)
        [a addObject: f];
    }
  return a;
}

- (void) clearPanelFields
{
  for (NSTextField *f in @[_vaultNameField, _myCodeText, _theirCodeField, _theirNameField,
                           _renameField, _personNameField, _workAddressField, _openVaultField, _serverNameField,
                           _pairCodeText, _companyInvitation, _companyCodeText, _companyPieceText,
                           _companyAllowField, _companyInCode, _companyInPiece, _companyNewField, _helloPassField, _pinPassField, _pinField, _pinAgainField])
    [f setStringValue: @""];
  [_invitationField setStringValue: @""];
  [_recoveryField setStringValue: @""];
  [_letInField setStringValue: @""];
  [_currentField setStringValue: @""];
  [_changedField setStringValue: @""];
  [_changedAgainField setStringValue: @""];
  [_changedAdvice setStringValue: @""];
}

static BOOL
isTyping(id responder)
{
  return [responder isKindOfClass: [NSText class]] && [responder isEditable];
}

/* The list's keys work wherever the keyboard is, except in a field that has
 * its own use for them. */
- (BOOL) screenKeyDown: (NSEvent *)e
{
  NSString *s = [e charactersIgnoringModifiers];
  NSUInteger mods = [e modifierFlags]
    & (NSControlKeyMask | NSAlternateKeyMask | NSCommandKeyMask);
  id r = [_window firstResponder];
  BOOL searching = [r isKindOfClass: [NSText class]] && [r delegate] == (id)_searchField;
  BOOL typing = isTyping(r) && !searching;
  BOOL area = typing && ![r isFieldEditor];
  unichar c;

  if ([s length] == 0 || [TRDialog shownDialogForWindow: _window] != nil)
    return NO;
  c = [s characterAtIndex: 0];
  if (c == 27)
    {
      [self escape];
      return YES;
    }
  /* In a narrow window the card waits behind the list. Tab goes on to it. */
  if (c == '\t' && mods == 0 && searching && _narrow && !_cardInFront && _selected != nil)
    {
      _cardInFront = YES;
      [self fitWidth];
      /* What has no place yet can't take the keyboard. */
      [(TRBoxView *)[_window contentView] layoutTrellisIfNeeded];
      [self focusCard];
      return YES;
    }
  if ((c == '\t' || c == NSBackTabCharacter) && mods == 0 && ![r isKindOfClass: [NSView class]])
    {
      [_window makeFirstResponder: _searchField];        /* nothing has the keyboard */
      return YES;
    }
  if ([VTChooser isOne: r] && mods == 0 && c != '\t' && c != NSBackTabCharacter
      && c != NSF10FunctionKey)       /* the menu, from anywhere */
    {
      [r keyDown: e];
      return YES;
    }
  if (c == '\r' || c == 3 || c == '\n')
    {
      if (area && !(mods & NSControlKeyMask))
        return NO;
      if ([r isKindOfClass: [NSSegmentedControl class]])
        {
          /* A bar only answers to the space bar. */
          [r keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0
            timestamp: [e timestamp] windowNumber: [_window windowNumber] context: nil
            characters: @" " charactersIgnoringModifiers: @" " isARepeat: NO keyCode: 0]];
          return YES;
        }
      if ([r isKindOfClass: [NSButton class]])
        {
          [r performClick: nil];
          return YES;
        }
      if ([r isKindOfClass: [TRBoxView class]])
        return NO;                       /* a value: Return starts the edit */
      if ([_selected isEqual: draftKey] && (typing || !searching))
        [self saveDraft: nil];
      else if (_generated != nil && !searching)
        [self replacePassword: nil];
      else if (typing)
        {
          _backTo = _editing;
          [self keepEdit];
        }
      else
        [self copyMain: nil];
      return YES;
    }
  /* The keyboard is in the search field nearly always, so Delete alone would
     be a slip. */
  if (c == NSDeleteFunctionKey && mods == NSControlKeyMask && !typing
      && !(searching && [[r string] length] > 0))
    {
      [self deleteEntry: nil];
      return YES;
    }
  if (typing || mods != 0)
    return NO;
  switch (c)
    {
      case NSUpArrowFunctionKey: [self move: -1]; return YES;
      case NSDownArrowFunctionKey: [self move: 1]; return YES;
      case NSPageUpFunctionKey: [self move: -10]; return YES;
      case NSPageDownFunctionKey: [self move: 10]; return YES;
    }
  /* Typing anywhere searches. */
  if (!searching && c > ' ' && c != 127 && c < 0xf700)
    [self focusSearch: nil];
  return NO;
}

- (void) escape
{
  id r = [_window firstResponder];
  BOOL searching = r == _searchField || ([r isKindOfClass: [NSText class]] && [(NSText *)r delegate] == (id)_searchField);

  /* In the search field it's about the search. A new password that was copied
     can be on its way to the site. */
  if (_editing != 0 || (_generated != nil && !(searching && [_vault waitingPasswordForKey: _selected] != nil)))
    {
      _backTo = _editing != 0 ? _editing : VKFieldPassword;
      [self cancelEdit: nil];
    }
  else if ([_selected isEqual: draftKey] && ![[_vault draft] isTouched])
    [self discardDraft: nil];
  else if ([[_searchField stringValue] length] > 0)
    {
      [_searchField setStringValue: @""];
      [_vault setSearch: @""];
      [self refreshList];
      [self selectionMoved];
      [self focusSearch: nil];
    }
  else if (_reportLines != nil || _panel != nil)
    {
      [self selectKey: [self firstKey]];
      [self focusSearch: nil];
    }
  else if (_narrow && _cardInFront)
    [self showList: nil];
  else
    [self focusSearch: nil];
}

/* ---- The window's width ---- */

- (void) windowDidResize: (NSNotification *)n
{
  [self fitWidth];
  /* The bar was laid out anew, and what had the keyboard in it lost it. */
  if ([_window firstResponder] == _window && [_vault isUnlocked])
    [_window makeFirstResponder: _searchField];
}

/* Search and Add both stay in the bar: what doesn't fit goes into a menu that
 * the keyboard can't reach. Trellis gives each item a fixed width. In a small
 * window the search gives way, and in a very small one Add is a plus. */
- (void) fitBar
{
  BOOL tiny = NSWidth([[_window contentView] bounds]) < 610, changed = NO;
  id<VTBar> bar = (id)[_window toolbar];

  for (NSToolbarItem *i in [[_window toolbar] items])
    if ([_searchField isDescendantOf: [i view]] && [i minSize].width != (tiny ? 56 : 108))
      {
        if ([[_searchField superview] isKindOfClass: [TRBoxView class]])
          [(TRBoxView *)[_searchField superview] setStyleDeclarations: @"min-width: 0; flex: 1 1 auto" forSubview: _searchField];
        [i setMinSize: NSMakeSize(tiny ? 56 : 108, [i minSize].height)];
        changed = YES;
      }
    else if ([_addButton isDescendantOf: [i view]])
      {
        if (_addWidth == 0)
          _addWidth = [i minSize].width;
        if ([[_addButton title] isEqualToString: tiny ? @"+" : @"Add"])
          continue;
        CGFloat wide = tiny ? 44 : _addWidth;

        [_addButton setTitle: tiny ? @"+" : @"Add"];
        [[i view] setFrameSize: NSMakeSize(wide, NSHeight([[i view] frame]))];
        if ([[_addButton superview] isKindOfClass: [TRBoxView class]])
          [(TRBoxView *)[_addButton superview] setStyleDeclarations: [NSString stringWithFormat: @"width: %gpx; min-width: 0", wide]
                                                         forSubview: _addButton];
        [i setMinSize: NSMakeSize(wide, [i minSize].height)];
        [i setMaxSize: NSMakeSize(wide + 1 / MAX(1, [_window userSpaceScaleFactor]), [i maxSize].height)];
        changed = YES;
      }
  /* Nothing else lays it out again: on Windows for either, elsewhere for Add. */
  if (changed && [bar respondsToSelector: @selector(_toolbarView)]
      && [[bar _toolbarView] respondsToSelector: @selector(_reload)])
    [[bar _toolbarView] _reload];
}

- (void) fitWidth
{
  _narrow = NSWidth([[_window contentView] bounds]) < 860;
  [self fitBar];
  [_body setHidden: _narrow && _cardInFront forSubview: _side];
  [_body setHidden: _narrow && !_cardInFront forSubview: _cardScroll];
  [_body setStyleDeclarations: _narrow ? @"flex: 1 1 auto; border-right-width: 0"
                                       : @"flex: 0 0 37%; border-right-width: 1px"
                   forSubview: _side];
  [(TRBoxView *)[_listButton superview] setHidden: !(_narrow && _cardInFront) && ![_vault showsDeleted]
                                       forSubview: _listButton];
}

/* Back to the passwords, from the card in a narrow window or from what was
 * deleted. */
- (IBAction) showList: (id)sender
{
  if ([_vault showsDeleted])
    [self showDeletedNow: NO];
  _cardInFront = NO;
  [self fitWidth];
  [_window makeFirstResponder: _searchField];
}

/* ---- The list ---- */

- (NSString *) firstKey
{
  for (id i in _items)
    if ([i isKindOfClass: [VKRow class]] && ![i isDraft])
      return [i key];
  return nil;
}

- (NSInteger) indexOfKey: (NSString *)key
{
  return key == nil ? NSNotFound
    : (NSInteger)[_items indexOfObjectPassingTest: ^BOOL(id i, NSUInteger n, BOOL *stop) {
        (void)n; (void)stop;
        return [i isKindOfClass: [VKRow class]] && [[i key] isEqual: key];
      }];
}

- (void) refreshList
{
  if ([self takeRows])
    [_list reloadData];
}

/* NO if they're the ones that are there already. */
- (BOOL) takeRows
{
  NSArray *rows = [_vault rows];
  NSMutableArray *a;
  NSString *last = nil;

  if (rows == _shownRows)
    return NO;
  _shownRows = rows;
  a = [NSMutableArray arrayWithCapacity: [rows count]];
  for (VKRow *r in rows)
    {
      if ([_vault hasCategories] && ![r isDraft])
        {
          NSString *g = r.category;

          /* Those without one come first, with no heading, unless something
             else matches a search better. */
          if (![g isEqual: last] && ([g length] > 0 || last != nil))
            [a addObject: [g length] > 0 ? g : @"Others"];
          last = g;
        }
      [a addObject: r];
    }
  _items = a;
  /* First, so that the list has its size when it fills. Only when it comes
     or goes: a layout asks the list for its rows, and until it's told of the
     new ones it asks for those that are gone. */
  if ([self refreshNothing])
    [_side layoutTrellisIfNeeded];
  return YES;
}

/* NO if it says what it said. */
- (BOOL) refreshNothing
{
  NSString *words = @"", *next = nil, *search = [_vault search];

  if ([_items count] == 0 && [_vault isUnlocked])
    {
      if ([search length] > 0)
        {
          words = [NSString stringWithFormat: @"Nothing matches “%@”.", search];
          next = [_vault showsDeleted] ? nil : [_vault shownVault] != nil ? @"Look in all vaults"
            : [search length] > 20 ? @"Add it" : [NSString stringWithFormat: @"Add “%@”", search];
        }
      else
        words = [_vault showsDeleted] ? @"Nothing was deleted in the last 30 days."
          : [_vault shownVault] != nil ? @"Nothing in this vault yet."
          : @"Nothing here yet.";
    }
  if ([[_nothing stringValue] isEqual: words] && [_side nodeForSubview: _list].hidden == ([words length] > 0)
      && [_side nodeForSubview: _nextButton].hidden == (next == nil) && (next == nil || [[_nextButton title] isEqual: next]))
    return NO;
  [_nothing setStringValue: words];
  if (next != nil)
    [_nextButton setTitle: next];
  [_side setHidden: next == nil forSubview: _nextButton];
  [_side setHidden: [words length] == 0 forSubview: _nothing];
  [_side setHidden: [words length] > 0 forSubview: _list];
  return YES;
}

/* What someone most likely wants when a search finds nothing. */
- (IBAction) doNext: (id)sender
{
  NSString *search = [_vault search];
  BOOL fresh = [_vault draft] == nil;

  if ([_vault shownVault] != nil)
    {
      [self showVault: nil];
      return;
    }
  if (fresh)
    [[_vault startDraft] setText: search forField: VKFieldTitle];
  [self addEntry: sender];
}

- (NSInteger) numberOfItemsInVirtualBox: (TRVirtualBox *)box
{
  return (NSInteger)[_items count];
}

- (id) virtualBox: (TRVirtualBox *)box keyForItemAtIndex: (NSInteger)i
{
  id item = _items[(NSUInteger)i];

  if (![item isKindOfClass: [VKRow class]])
    return [@"group " stringByAppendingString: item];
  /* The selected row is another template, so it's another item. */
  return [[item key] isEqual: _selected] ? [@"chosen " stringByAppendingString: [item key]]
    : [item key];
}

- (NSString *) virtualBox: (TRVirtualBox *)box templateForItemAtIndex: (NSInteger)i
{
  id item = _items[(NSUInteger)i];

  if (![item isKindOfClass: [VKRow class]])
    return @"group";
  return [[item key] isEqual: _selected] ? @"chosen" : @"entry";
}

static NSString *
familyOfKind(VKKind kind)
{
  switch (kind)
    {
      case VKKindLogin: return @"petrol";
      case VKKindWiFi: return @"olive";
      case VKKindCard: return @"saffron";
      case VKKindNote: return @"aubergine";
    }
  return @"petrol";
}

static NSString *
iconOfKind(VKKind kind)
{
  switch (kind)
    {
      case VKKindLogin: return @"vault-key";
      case VKKindWiFi: return @"vault-wifi";
      case VKKindCard: return @"vault-card";
      case VKKindNote: return @"vault-note";
    }
  return @"vault-key";
}

static NSString *
planeOfKind(VKKind kind)
{
  NSString *f = familyOfKind(kind);

  return [NSString stringWithFormat: @"-tr-theme-style: CromaticaPlaneShaped-%@;"
    @" background-color: var(--tr-cro-%@-face)", f, f];
}

/* Letters on such a plane: light, but dark on saffron in high contrast. */
static NSString *
lettersOnKind(VKKind kind)
{
  return [NSString stringWithFormat: @"color: var(--tr-cro-on-%@, #fffdf6)", familyOfKind(kind)];
}

- (void) virtualBox: (TRVirtualBox *)box configureView: (NSView *)view atIndex: (NSInteger)i
{
  id item = _items[(NSUInteger)i];
  VKRow *r = item;
  TRBoxView *row = VTFind(view, @"rowBox") ?: view;
  NSString *under;

  if (![item isKindOfClass: [VKRow class]])
    {
      NSTextField *name = [view isKindOfClass: [NSTextField class]] ? (id)view
        : VTFind(view, @"name");

      [name setStringValue: item];
      return;
    }
  for (NSString *label in @[@"name", @"under"])
    [[VTFind(view, label) cell] setLineBreakMode: NSLineBreakByTruncatingTail];
  [VTFind(view, @"name") setStringValue: r.title];
  under = r.needsChoice ? @"Changed in two places" : [_vault subtitleOf: r];
  [VTFind(view, @"under") setStringValue: under];
  [(TRBoxView *)[VTFind(view, @"under") superview] setHidden: [under length] == 0
                                                  forSubview: VTFind(view, @"under")];
  /* A reused row may have had one line where this one has two. */
  if ([row isKindOfClass: [TRBoxView class]])
    {
      TRBoxView *names = (TRBoxView *)[VTFind(view, @"under") superview];

      [names invalidateSubview: VTFind(view, @"name")];
      [names invalidateSubview: VTFind(view, @"under")];
      [row invalidateSubview: names];
    }
  {
    TRIconImageView *glyph = VTFind(view, @"glyph");

    /* A new name alone doesn't redraw it (Trellis 0.13.3). */
    [glyph setIconName: iconOfKind(r.kind)];
    [glyph setImage: TRIconImage(iconOfKind(r.kind), 16, NO)];
  }
  if (![r.key isEqual: _selected])
    [(TRBoxView *)VTFind(view, @"tile") setStyleDeclarations: planeOfKind(r.kind)];
  if ([row isKindOfClass: [TRBoxView class]])
    {
      NSString *key = r.key;
      __weak VTMain *me = self;

      [row tr_setAccessibilityLabel: r.title];
      [row tr_setTabIndex: -1];          /* the arrow keys move through rows */
      [row tr_setClickTarget: nil handler: ^{
        VTMain *s = me;

        [s selectKey: key];
        if (s != nil && s->_narrow)
          {
            s->_cardInFront = YES;
            [s fitWidth];
          }
      }];
    }
}

- (void) move: (NSInteger)by
{
  NSInteger n = (NSInteger)[_items count], at = [self indexOfKey: _selected];
  NSInteger step = by < 0 ? -1 : 1, to;

  if (n == 0)
    return;
  to = at == NSNotFound ? (by < 0 ? n - 1 : 0) : at + by;
  to = MAX(0, MIN(n - 1, to));
  while (to >= 0 && to < n && ![_items[(NSUInteger)to] isKindOfClass: [VKRow class]])
    to += step;
  if (to >= 0 && to < n && to != at)
    {
      _passing = [self isArrowWaiting];
      [self selectKey: [_items[(NSUInteger)to] key]];
      _passing = NO;
    }
}

/* With an arrow held down, rows go by faster than their cards can be drawn. */
- (BOOL) isArrowWaiting
{
  NSEvent *e = [NSApp nextEventMatchingMask: NSKeyDownMask untilDate: [NSDate distantPast]
                                     inMode: NSDefaultRunLoopMode dequeue: NO];
  NSString *c = [e charactersIgnoringModifiers];

  return [c length] == 1 && ([c characterAtIndex: 0] == NSUpArrowFunctionKey
                             || [c characterAtIndex: 0] == NSDownArrowFunctionKey);
}

/* Leaving a new password that was typed or copied doesn't lose it. */
- (void) sayWaiting
{
  if (_generated != nil && [_vault waitingPasswordForKey: _selected] != nil && [_vault rowForKey: _selected] != nil)
    [_vault say: [NSString stringWithFormat: @"The new password for %@ is kept, but not in use yet.",
                           [_vault rowForKey: _selected].title]];
}

/* Selecting something else keeps an edit and leaves a draft where it is. */
- (void) selectKey: (NSString *)key
{
  if (_editing != 0)
    [self commitEdit];
  if (![_selected isEqual: key])
    [self sayWaiting];
  _input = nil;
  _refused = nil;
  _fromSeen = NO;
  _risk = nil;
  _selected = [key copy];
  _offered = nil;
  _generated = [_vault showsDeleted] ? nil : [_vault waitingPasswordForKey: _selected];
  _reportLines = nil;
  _panel = nil;
  _showsEarlier = NO;
  [_revealed removeAllObjects];
  [self selectionMoved];
  if (_passing)
    [self rebuildLater];
  else
    [self buildCard];
}

- (void) selectionMoved
{
  NSInteger i = [self indexOfKey: _selected];

  [_list reloadData];
  if (i != NSNotFound)
    [_list scrollToItemAtIndex: i position: TRVirtualScrollPositionNearest];
}

- (void) vaultChanged: (NSNotification *)n
{
  NSArray *before = _shownRows;

  if (![_vault isUnlocked] || [_window screenOwner] != self || _typing)
    return;
  [self refreshChooser];
  [self refreshList];
  [self refreshStatus];
  if (![_vault isWorking])
    [self refreshCode];
  /* Another computer may have changed what's on the card, or deleted it. */
  if ((_shownRows != before || [@[@"server", @"servers", @"vaults", @"people"] containsObject: _panel ?: @""]) && ![_vault isWorking])
    {
      [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(catchUp) object: nil];
      [self performSelector: @selector(catchUp) withObject: nil afterDelay: 0];
    }
}

- (void) catchUp
{
  if (![_vault isUnlocked] || [_window screenOwner] != self
      || [_selected isEqual: draftKey] || _reportLines != nil)
    return;
  _risks = nil;
  if (_panel == nil && [self indexOfKey: _selected] == NSNotFound)
    [self selectKey: [self firstKey]];
  else
    [self rebuild];
}

- (void) refreshStatus
{
  TRBoxView *bar = (TRBoxView *)[_undoButton superview];
  NSString *title, *button = @"", *notice = nil;
  VKServer *ill = [_vault troubledServer];
  NSArray *servers = [_vault servers];

  if ([[_vault message] length] == 0)
    notice = [self noticeWithButton: &button];
  [_messageLabel setStringValue: notice ?: [_vault message]];
  [bar setHidden: notice == nil forSubview: _noticeButton];
  if (notice != nil && ![[_noticeButton title] isEqual: button])
    {
      [_noticeButton setTitle: button];
      [bar invalidateSubview: _noticeButton];
    }
  [_reminderLabel setStringValue: notice != nil && ill.state == VKSyncSignIn && ![_vault isWorking] ? @"" : [_vault reminder]];
  /* A label that grows isn't always measured again by itself. */
  [bar invalidateSubview: _messageLabel];
  [bar invalidateSubview: _reminderLabel];
  [bar setHidden: ![[_reminderLabel stringValue] isEqual: @"No recovery code yet"] forSubview: _makeCodeButton];
  [bar setHidden: ![_vault messageHasUndo] forSubview: _undoButton];
  [bar setHidden: ![_vault isUnlocked] || [ill.problem length] == 0
       || notice != nil forSubview: _whyButton];
  servers = [servers filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"isElsewhere == NO"]];
  if ([servers count] < 2)
    title = [[NSURL URLWithString: [_vault serverAddress] ?: @""] host];
  else if ([servers count] == 2)
    title = [[servers valueForKey: @"title"] componentsJoinedByString: @" and "];
  else
    title = [NSString stringWithFormat: @"%lu servers", (unsigned long)[servers count]];
  if ([_vault showsDeleted])
    title = @"Recently deleted";
  else if ([title length] == 0)
    title = @"This computer";
  if (![title isEqual: [_header title]])
    [_header setTitle: title];
}

/* Say what went wrong, if something did. */
- (BOOL) check: (BOOL)ok error: (NSError *)error
{
  if (!ok)
    [_vault say: [error localizedDescription] ?: @"That didn’t work."];
  return ok;
}

/* ---- The card ---- */

- (NSView *) make: (NSString *)template
{
  NSError *error = nil;
  NSView *v = [TRLoader instantiateTemplate: template ofDocument: _doc owner: self error: &error];

  if (v == nil)
    NSLog(@"The template %@ didn’t load: %@", template, [error localizedDescription]);
  return v ?: [TRBoxView boxWithStyle: nil];
}

- (void) clear: (NSView *)box
{
  for (NSView *v in [[box subviews] copy])
    [v removeFromSuperview];
}

/* What on the card can have the keyboard, in order. */
static void
collectStops(NSView *box, NSMutableArray *found)
{
  for (NSView *v in [box subviews])
    {
      if ([v isHidden])
        continue;
      if ([v canBecomeKeyView])
        [found addObject: v];
      if (![v isKindOfClass: [NSControl class]])
        collectStops(v, found);
    }
}

- (void) focusCard
{
  NSMutableArray *stops = [NSMutableArray array];

  collectStops(_cardHolder, stops);
  if ([stops count] > 0)
    [_window makeFirstResponder: stops[0]];
}

static BOOL
sameStop(NSView *a, NSView *b)
{
  if ([a class] != [b class] || [a tag] != [b tag])
    return NO;
  return ![a isKindOfClass: [NSControl class]]
    || sel_isEqual([(NSControl *)a action], [(NSControl *)b action]);
}

/* The card is made anew after every change, so the keyboard goes back to what
 * is now in the same place: the second "Copy", say. */
- (void) buildCard
{
  NSView *had = (NSView *)[_window firstResponder], *stop = nil;
  NSMutableArray *stops = [NSMutableArray array];
  NSUInteger n = 0;

  if (_building || _doc == nil || ![_vault isUnlocked])
    return;
  if (![had isKindOfClass: [NSView class]] || [had isKindOfClass: [NSText class]]
      || ![had isDescendantOf: _cardHolder])
    {
      [self makeCard];
      return;
    }
  collectStops(_cardHolder, stops);
  for (NSView *v in stops)
    {
      if (v == had)
        break;
      n += sameStop(v, had) ? 1 : 0;
    }
  [self makeCard];
  [stops removeAllObjects];
  collectStops(_cardHolder, stops);
  for (NSView *v in stops)
    if (sameStop(v, had) && n-- == 0)
      {
        stop = v;
        break;
      }
  [_window makeFirstResponder: stop ?: _searchField];
  [_window update];
}

- (void) makeCard
{
  VKEntry *e = nil;

  _building = YES;
  _input = nil;
  _codeLabel = nil;
  [self clear: _cardHolder];
  if (_panel != nil)
    [self buildPanel];
  else if (_reportLines != nil)
    [self buildReport];
  else if ([_selected isEqual: draftKey] && [_vault draft] != nil)
    [self buildDraft];
  else if (_selected != nil && (e = [_vault entryForKey: _selected]) != nil)
    [self buildEntry: e];
  else
    [self buildEmpty];
  [_cardHolder layoutTrellisIfNeeded];
  _building = NO;
  /* The focus ring only follows after a key or a click. */
  [_window update];
}

- (void) buildEmpty
{
  NSView *v;

  if ([_vault count] > 0 || [_vault showsDeleted])
    return;
  v = [self make: @"empty"];
  [_cardHolder addSubview: v];
}

- (NSView *) cardTitled: (NSString *)title kind: (VKKind)kind
{
  NSView *card = [self make: @"card"];

  [VTFind(card, @"title") setStringValue: title];
  [[VTFind(card, @"title") cell] setLineBreakMode: NSLineBreakByTruncatingTail];
  [(TRBoxView *)VTFind(card, @"plane") setStyleDeclarations: planeOfKind(kind)];
  [(TRBoxView *)VTFind(card, @"plane") setStyleDeclarations: lettersOnKind(kind)
                                                 forSubview: VTFind(card, @"title")];
  [_cardHolder addSubview: card];
  return card;
}

- (void) buildReport
{
  NSView *card = [self cardTitled: _reportTitle kind: VKKindLogin];
  TRBoxView *lines = VTFind(card, @"lines");

  for (NSString *s in _reportLines)
    {
      NSView *l = [self make: @"report-line"];

      [VTFind(l, @"words") setStringValue: s];
      [lines addSubview: l];
    }
  [VTFind(card, @"foot") addSubview: [self make: @"report-foot"]];
}

- (IBAction) doneReading: (id)sender
{
  if (_reportsCodes)
    {
      _reportLines = nil;
      _reportsCodes = NO;
      [self showCodes: nil];
      return;
    }
  [self selectKey: [self firstKey]];
}

- (void) onClick: (NSView *)box do: (void (^)(void))what label: (NSString *)label
{
  [(TRBoxView *)box tr_setClickTarget: nil handler: what];
  [box tr_setAccessibilityLabel: label];
}

- (void) buildEntry: (VKEntry *)e
{
  NSView *card = [self cardTitled: e.title kind: e.kind];
  TRBoxView *lines = VTFind(card, @"lines"), *foot = VTFind(card, @"foot");
  NSArray *main = VKMainFieldsOfKind(e.kind);
  NSMutableArray *missing = [NSMutableArray array];
  BOOL deleted = [_vault showsDeleted];
  VKVaultInfo *in = [_vault vaultForKey: [_vault rowForKey: e.key].vaultKey ?: @""];
  __weak VTMain *me = self;
  NSView *f;

  if ([e hasField: VKFieldCategory])
    [VTFind(card, @"where") setStringValue: [e textForField: VKFieldCategory]];
  if (in != nil && !in.isPrivate)
    [VTFind(card, @"where") setStringValue: [NSString stringWithFormat: @"%@ · %lu %@", in.name,
      (unsigned long)[in.people count], [in.people count] == 1 ? @"person" : @"people"]];
  if (!deleted)
    {
      [self onClick: VTFind(card, @"plane") do: ^{ [me edit: VKFieldTitle]; } label: @"Change the name"];
      [(NSView *)VTFind(card, @"plane") setToolTip: @"Click to change the name"];
    }
  if (_editing == VKFieldTitle)
    [self addInputFor: VKFieldTitle text: e.title to: lines];
  for (NSNumber *n in VKFieldsOfKind(e.kind))
    {
      VKField field = [n integerValue];
      BOOL has = [e hasField: field];
      NSArray *choices = [e choicesForField: field];

      if (field == _editing)
        [self addInputFor: field text: [e textForField: field] to: lines];
      else if ([choices count] > 1 && !deleted)
        [self addChoices: choices field: field to: lines];
      else if (!has && field == VKFieldPassword && _generated != nil)
        ;
      else if (!has && ![main containsObject: n])
        [missing addObject: n];
      else
        [self addLine: field of: e to: lines];
      /* What Health said about it, until it's replaced. */
      if (field == VKFieldPassword && _generated == nil && !deleted && _editing == 0
          && [_risk.row.key isEqual: e.key] && [e.earlier count] == _riskEarlier)
        [lines addSubview: [self riskLine]];
      if (field == VKFieldPassword && _generated != nil)
        [self addReplacementTo: lines];
    }
  if (_showsEarlier)
    [self addEarlier: e to: lines];
  if ([missing count] > 0 && !deleted && _editing == 0 && _generated == nil)
    [lines addSubview: [self barFor: missing]];

  if (_generated != nil)
    {
      /* Only its margin is left. */
      [(TRBoxView *)card setStyleDeclarations: @"padding: 7px" forSubview: foot];
      return;
    }
  f = [self make: deleted ? @"deleted-foot" : @"view-foot"];
  VTAim(f, self, 0);
  if (!deleted)
    {
      NSButton *b = VTFind(f, @"changed");
      NSSegmentedControl *copy = VTFind(f, @"copyBar");
      BOOL more = [e.earlier count] > 0;

      [b setTitle: [NSString stringWithFormat: @"%@, %lu earlier", e.changedText, (unsigned long)[e.earlier count]]];
      [b setToolTip: @"Shows the earlier passwords"];
      [VTFind(f, @"unchanged") setStringValue: e.changedText];
      VTHide(f, @"changed", !more);
      VTHide(f, @"unchanged", more);
      /* With two values waiting, each has its own button. */
      VTHide(f, @"copyBar", ![e hasField: VKMainSecretOfKind(e.kind)]
           || [[e choicesForField: VKMainSecretOfKind(e.kind)] count] > 1);
      if (e.kind != VKKindLogin && e.kind != VKKindWiFi)
        {
          [copy setLabel: e.kind == VKKindCard ? @"Copy number" : @"Copy note" forSegment: 0];
          [copy tr_setAccessibilityLabel: [copy labelForSegment: 0]];
        }
    }
  [foot addSubview: f];
}

/* As it's printed on the card. */
static NSString *
inFours(NSString *number)
{
  NSMutableString *s = [NSMutableString string];

  if ([number length] < 12 || [number rangeOfCharacterFromSet:
      [[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound)
    return number;
  for (NSUInteger i = 0; i < [number length]; i++)
    [s appendFormat: @"%@%C", i > 0 && i % 4 == 0 ? @" " : @"", [number characterAtIndex: i]];
  return s;
}

- (void) addLine: (VKField)field of: (VKEntry *)e to: (TRBoxView *)lines
{
  BOOL has = [e hasField: field], hidden = VKFieldIsHidden(field);
  BOOL shown = [_revealed containsObject: @(field)], deleted = [_vault showsDeleted];
  /* A site asks for the old password beside the new one. */
  BOOL replacing = field == VKFieldPassword && _generated != nil;
  NSView *l = [self make: deleted || replacing ? @"still-line" : @"line"];
  NSTextField *value = VTFind(l, @"value");
  NSString *text = @"";
  __weak VTMain *me = self;

  if (has && (!hidden || shown))
    text = field == VKFieldCardNumber ? inFours([e textForField: field]) : [e textForField: field];
  VTHide(l, @"dots", !(has && hidden && !shown) || field == VKFieldOneTimeCode);
  VTHide(l, @"value", has && hidden && !shown && field != VKFieldOneTimeCode);
  [VTFind(l, @"key") setStringValue: replacing ? @"Old password" : VKFieldLabel(field)];
  if (field == VKFieldOneTimeCode)
    {
      _codeLabel = value;
      text = @"";
    }
  [value setStringValue: text];
  VTAim(l, self, field);
  if (field == _backTo)
    _backBox = VTFind(l, @"valueBox");
  VTHide(l, @"show", !(has && hidden) || field == VKFieldOneTimeCode);
  VTHide(l, @"copy", !has || (hidden && field != VKFieldOneTimeCode && field != VKFieldCardCode && !replacing)
       || field == VKFieldSite || field == VKFieldCategory);
  VTHide(l, @"open", !(has && field == VKFieldSite) || [self siteOf: e] == nil);
  if (!deleted && !replacing)
    {
      [self onClick: VTFind(l, @"valueBox") do: ^{ [me edit: field]; }
              label: [@"Change " stringByAppendingString: [VKFieldLabel(field) lowercaseString]]];
      [(NSView *)VTFind(l, @"valueBox") setToolTip: has ? @"Click to change it" : @"Click to add it"];
      if (!has)
        {
          VTHide(l, @"value", YES);
          VTHide(l, @"none", NO);
        }
    }
  [lines addSubview: l];
  if (field == VKFieldOneTimeCode)
    [self refreshCode];
}

/* Also while something else on the card is being changed. */
- (void) secondPassed
{
  if ([_window screenOwner] == self && [_vault isUnlocked] && ![_vault isWorking] && [_window isVisible])
    {
      [self refreshCode];
      [self refreshCodes];
    }
}

/* The running code, in two halves, with the seconds it has left. */
- (void) refreshCode
{
  NSInteger left = 0;
  NSString *c, *text;

  if (_codeLabel == nil || _selected == nil)
    return;
  c = [_vault codeForKey: _selected left: &left lasts: NULL];
  if (c == nil)
    text = @"Vault doesn’t know this kind of code";
  else if (left == 0)
    text = [c length] > 0 ? c : @"Copy gives a new code each time";
  else
    text = [NSString stringWithFormat: @"%@ %@   %ld s", [c substringToIndex: [c length] / 2],
      [c substringFromIndex: [c length] / 2], (long)left];
  if (![text isEqual: [_codeLabel stringValue]])
    [_codeLabel setStringValue: text];
}

- (void) addChoices: (NSArray *)choices field: (VKField)field to: (TRBoxView *)lines
{
  NSView *h = [self make: @"report-line"];
  NSUInteger i = 0;

  [VTFind(h, @"words") setStringValue: [NSString stringWithFormat:
    @"%@ was changed in two places. Try both, then keep the one that works.", VKFieldLabel(field)]];
  [lines addSubview: h];
  for (NSString *c in choices)
    {
      NSView *l = [self make: @"choice"];

      [VTFind(l, @"key") setStringValue: i == 0 ? VKFieldLabel(field) : @""];
      [VTFind(l, @"value") setStringValue: c];
      VTAim(l, self, field * 100 + (NSInteger)i++);
      [lines addSubview: l];
    }
}

- (void) addReplacementTo: (TRBoxView *)lines
{
  NSView *l = [self make: @"new-line"], *f = [self make: @"replace-foot"];
  NSTextField *input = VTFind(l, @"input");

  [input setStringValue: _generated];
  [input setDelegate: self];
  VTAim(l, self, 0);
  _input = input;
  if (![[_vault entryForKey: _selected] hasField: VKFieldPassword])
    [VTFind(f, @"replaceButton") setTitle: @"Keep password"];
  VTAim(f, self, 0);
  [lines addSubview: l];
  [lines addSubview: f];
  [self hintReuse: _generated under: f except: _selected];
}

- (NSView *) riskLine
{
  NSView *l = [self make: @"risk-why"];

  [VTFind(l, @"words") setStringValue: _risk.why];
  VTAim(l, self, 0);
  return l;
}

/* "Easy to guess. Also used for Mail." */
- (NSString *) adviceOn: (NSString *)password typed: (BOOL)typed except: (NSString *)key
{
  NSArray *t = [password length] > 0 ? [_vault titlesUsingPassword: password except: key] : @[];
  NSMutableArray *a = [NSMutableArray array];

  if (typed && [password length] > 0)
    [a addObject: [[VKVault strengthText: password] stringByAppendingString: @"."]];
  if ([t count] > 0)
    [a addObject: [NSString stringWithFormat: @"Also used for %@.", [t componentsJoinedByString: @", "]]];
  return [a componentsJoinedByString: @" "];
}

- (void) hintReuse: (NSString *)password under: (NSView *)foot except: (NSString *)key
{
  NSString *s = [self adviceOn: password typed: ![password isEqual: _offered] except: key];

  [VTFind(foot, @"words") setStringValue: [s length] == 0 ? @"Change it on the site first." : s];
}

- (void) addEarlier: (VKEntry *)e to: (TRBoxView *)lines
{
  for (VKEarlier *old in e.earlier)
    {
      NSView *l = [self make: @"earlier"];
      BOOL shown = [_revealed containsObject: @(-1 - old.index)];
      NSString *when = old.when;

      if ([when length] > 0)
        when = [[[when substringToIndex: 1] uppercaseString]
          stringByAppendingString: [when substringFromIndex: 1]];
      [VTFind(l, @"key") setStringValue: when];
      [VTFind(l, @"value") setStringValue: shown ? [e earlierPassword: old.index] : @""];
      VTHide(l, @"dots", shown);
      VTHide(l, @"value", !shown);
      VTAim(l, self, old.index);
      [lines addSubview: l];
    }
}

/* + Category / + Notes: one joined button for what isn't filled in. */
- (NSView *) barFor: (NSArray *)fields
{
  NSMutableString *m = [NSMutableString stringWithString: @"<column style=\"align-items: flex-start;"
    @" padding: 14px 0 0 0\"><action-bar id=\"bar\" no-outlet=\"yes\""
    @" a11y-label=\"Add more\" style=\"height: 30px\">"];
  NSError *error = nil;
  TRMarkupDocument *d;
  TRBoxView *b;

  for (NSNumber *n in fields)
    [m appendFormat: @"<button action=\"addField:\" arg=\"%@\">+ %@</button>", n,
      VKFieldLabel([n integerValue])];
  [m appendString: @"</action-bar></column>"];
  d = [TRMarkupDocument documentWithString: m name: @"more" error: &error];
  b = d != nil ? [TRLoader loadDocument: d owner: self error: &error] : nil;
  if (b == nil)
    NSLog(@"The joined button didn’t load: %@", [error localizedDescription]);
  return b ?: [TRBoxView boxWithStyle: nil];
}

/* ---- Editing in place ---- */

/* What the theme rings its fields with. */
static NSString *
ringColour(void)
{
  NSColor *c = [[[GSTheme theme] colors] colorWithKey: @"croFocus"] ?: [NSColor keyboardFocusIndicatorColor];

  c = [c colorUsingColorSpaceName: NSCalibratedRGBColorSpace] ?: [NSColor blackColor];
  return [NSString stringWithFormat: @"rgb(%d, %d, %d)", (int)([c redComponent] * 255 + 0.5),
    (int)([c greenComponent] * 255 + 0.5), (int)([c blueComponent] * 255 + 0.5)];
}

- (NSView *) inputFor: (VKField)field text: (NSString *)text
{
  BOOL area = field == VKFieldNotes || field == VKFieldText;
  NSView *l = [self make: area ? @"long-line" : @"edit-line"];
  id input = VTFind(l, @"input");

  [VTFind(l, @"key") setStringValue: VKFieldLabel(field)];
  if (area)
    for (NSView *b in [l subviews])
      if ([b isKindOfClass: [TRBoxView class]])
        [(TRBoxView *)b addConditionalStyle: [NSString stringWithFormat: @"border: 2px solid %@; padding: 5px 7px", ringColour()]
                                       when: @"(-tr-state: typing)" error: NULL];
  if (area)
    [input setString: text];
  else
    {
      [input setStringValue: text];
      [input setTag: field];
    }
  [input setDelegate: self];
  [input tr_setAccessibilityLabel: VKFieldLabel(field)];
  if (_editing == field)
    _input = input;
  return l;
}

- (void) addInputFor: (VKField)field text: (NSString *)text to: (TRBoxView *)lines
{
  NSView *f = [self make: @"edit-foot"];

  VTAim(f, self, 0);
  [lines addSubview: [self inputFor: field text: _refused ?: text]];
  if (_refused != nil)
    [lines addSubview: [self whyNot]];
  else if (field == VKFieldOneTimeCode)
    [lines addSubview: [self aboutKey]];
  [lines addSubview: f];
}

- (IBAction) saveEdit: (id)sender
{
  [self keepEdit];
}

/* What's refused stays there to be put right, with the reason under it. */
- (BOOL) commitRefused
{
  VKField field = _editing;

  [self commitEdit];
  if (_refused == nil || field == 0)
    return NO;
  [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(rebuild) object: nil];
  _editing = field;
  [_vault say: @""];
  return YES;
}

- (void) keepEdit
{
  if (![self commitRefused])
    return;
  [self buildCard];
  [self focusInput];
}

/* The keyboard is going somewhere else, and the field is busy with that. */
- (void) keepLeaving
{
  if ([self commitRefused])
    [self performSelector: @selector(buildCard) withObject: nil afterDelay: 0];
}

- (IBAction) changePassword: (id)sender
{
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;

  if (r != nil && ![r isDraft] && _generated == nil && (r.kind == VKKindLogin || r.kind == VKKindWiFi))
    [self edit: VKFieldPassword];
}

- (NSView *) whyNot
{
  NSView *l = [self make: @"why-not"];

  [VTFind(l, @"words") setStringValue: _whyNot];
  return l;
}

/* The cursor hides a field's own grey words. */
- (NSView *) aboutKey
{
  NSView *l = [self make: @"why-not"];

  [VTFind(l, @"words") setStringValue: @"The setup key, which the site shows beside its QR code."];
  return l;
}

- (void) edit: (VKField)field
{
  if (_selected == nil || [_vault showsDeleted])
    return;
  if (_editing != 0)
    [self commitEdit];
  if (field == VKFieldPassword && ([[_vault entryForKey: _selected] hasField: field]
                                   || [[_vault entryForKey: _selected] kind] == VKKindLogin))
    _generated = _offered = [_vault generatePassword];
  else
    _editing = field;
  _refused = nil;
  [self buildCard];
  [self focusInput];
}

- (void) focusInput
{
  if (_input == nil)
    return;
  [_window makeFirstResponder: _input];
  if ([_input isKindOfClass: [NSTextField class]])
    [(NSTextField *)_input selectText: nil];
}

static NSString *
textIn(id input)
{
  return [input isKindOfClass: [NSText class]] ? [[input string] copy] : [input stringValue];
}

- (void) commitEdit
{
  VKField field = _editing;
  NSString *text, *key = _selected;
  NSError *error = nil;

  _refused = nil;
  if (field == 0 || _input == nil)
    return;
  /* Leave _editing at 0 first: taking the keyboard away calls back here. */
  _editing = 0;
  if ([_input isKindOfClass: [NSTextField class]])
    [(NSTextField *)_input validateEditing];
  text = textIn(_input);
  _input = nil;
  if (![text isEqual: [[_vault entryForKey: key] textForField: field]]
      && ![self check: [_vault setText: text forField: field ofKey: key error: &error] error: error])
    {
      _refused = text;
      _whyNot = [error localizedDescription] ?: @"That didn’t work.";
    }
  [self rebuildLater];
}

/* Never take a field away while it's still handling its own event. */
- (void) rebuildLater
{
  [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(rebuild) object: nil];
  [self performSelector: @selector(rebuild) withObject: nil afterDelay: 0];
}

- (void) rebuild
{
  if ([_window screenOwner] != self)
    return;
  if (_editing != 0 || (_generated != nil && _input != nil))
    return;
  _backBox = nil;
  [self buildCard];
  /* After Return or Escape in a field, the keyboard is on what it changed. */
  if (_backBox != nil && [_backBox canBecomeKeyView] && !isTyping([_window firstResponder]))
    [_window makeFirstResponder: _backBox];
  _backTo = 0;
  _backBox = nil;
  /* What had the keyboard may have gone with the old card. */
  if (![[_window firstResponder] isKindOfClass: [NSView class]])
    [_window makeFirstResponder: _searchField];
}

- (IBAction) cancelEdit: (id)sender
{
  if (_generated != nil)
    [_vault keepWaitingPassword: nil forKey: _selected];
  _editing = 0;
  _generated = _offered = nil;
  _input = nil;
  _refused = nil;
  if ([self backToSeen: NO])
    return;
  [self rebuildLater];
}

- (IBAction) replacePassword: (id)sender
{
  NSString *text;
  NSError *error = nil;

  if (_generated == nil || _input == nil)
    return;
  [(NSTextField *)_input validateEditing];
  text = textIn(_input);
  if ([text length] == 0)
    {
      [_vault say: @"Type the new password first."];
      return;
    }
  if (![self check: [_vault setText: text forField: VKFieldPassword ofKey: _selected error: &error]
             error: error])
    return;
  if ([self backToSeen: YES])
    {
      _generated = _offered = nil;
      _input = nil;
      return;
    }
  [self cancelEdit: nil];
}

- (void) controlTextDidChange: (NSNotification *)n
{
  NSTextField *f = [n object];
  NSText *editor = [[n userInfo] objectForKey: @"NSFieldEditor"];
  NSString *text = [(editor != nil ? [editor string] : [f stringValue]) copy];

  if (f == _searchField)
    {
      _typing = YES;
      [_vault setSearch: text];
      _typing = NO;
      [self searchChanged];
    }
  else if (f == _changedField || f == _theirNameField)
    [self typedInPanel: f text: text];
  else if (_generated != nil && f == _input)
    {
      _generated = text;
      [_vault keepWaitingPassword: text forKey: _selected];
      [self hintReuse: text under: _cardHolder except: _selected];
    }
  else if ([_selected isEqual: draftKey])
    {
      [[_vault draft] setText: text forField: [f tag]];
      /* It's being put right. The row stays, so that nothing moves. */
      if (_wrongField == [f tag])
        {
          _wrongField = 0;
          [VTFind(_cardHolder, @"words") setStringValue: @""];
        }
      if ([f tag] == VKFieldPassword)
        [self hintDraft];
    }
}

- (IBAction) searchPressed: (id)sender
{
  if ([_vault isUnlocked] && ![[_searchField stringValue] isEqual: [_vault search] ?: @""])
    {
      [_vault setSearch: [_searchField stringValue]];
      [self searchChanged];
    }
}

/* The first click into a password that Vault made takes all of it, so that
 * typing replaces it. */
- (void) screenClicked
{
  NSText *t = (id)[_window firstResponder];
  NSTextField *f = [t isKindOfClass: [NSText class]] && [t isFieldEditor] ? (id)[t delegate] : nil;

  if (f == nil || f == _searchField || [t selectedRange].length > 0)
    return;
  if (([_selected isEqual: draftKey] && [f tag] == VKFieldPassword && [[_vault draft] hasMadePassword])
      || (_generated != nil && f == _input && [_generated isEqual: _offered]))
    [t selectAll: nil];
}

- (IBAction) makeAnother: (id)sender
{
  NSTextField *f = nil;

  if (_generated != nil)
    {
      f = (NSTextField *)_input;
      [_vault keepWaitingPassword: nil forKey: _selected];
      _generated = _offered = [_vault generatePassword];
      [f setStringValue: _generated];
      [self hintReuse: _generated under: _cardHolder except: _selected];
    }
  else if ([_selected isEqual: draftKey])
    {
      [_vault remakeDraftPassword];
      f = (id)[self draftInput: VKFieldPassword];
      [f setStringValue: [[_vault draft] textForField: VKFieldPassword]];
      [self hintDraft];
    }
  [_window makeFirstResponder: f];
  [f selectText: nil];
}

/* The best match is selected, so Return copies its password. */
- (void) searchChanged
{
  NSString *key = _selected;

  [self takeRows];
  [self refreshStatus];
  /* The codes are searched where they are. */
  if ([_panel isEqual: @"codes"])
    {
      [_list reloadData];
      if (![self refillCodes])
        [self buildCard];
      return;
    }
  if (_narrow && _cardInFront)
    {
      _cardInFront = NO;
      [self fitWidth];
    }
  if ([[_vault search] length] > 0 || [self indexOfKey: _selected] == NSNotFound)
    key = [self firstKey];
  /* A card that stays the same isn't built again for every letter. */
  if (key != nil && [key isEqual: _selected] && _panel == nil && _reportLines == nil && _editing == 0
      && _generated == nil)
    [self selectionMoved];
  else if (key == nil || ![key isEqual: _selected] || [[_vault search] length] > 0)
    [self selectKey: key];
  else
    [_list reloadData];
}

/* Keeping it reads the list anew, and the row that's being clicked would be
 * gone before the button is let go. Choosing a row keeps it too. */
- (void) commitSoon
{
  if ([[NSApp currentEvent] type] == NSLeftMouseDown)
    [self performSelector: @selector(keepLeaving) withObject: nil afterDelay: 0.2];
  else
    [self keepLeaving];
}

- (void) controlTextDidEndEditing: (NSNotification *)n
{
  if ([n object] != _input || _editing == 0)
    return;
  [self commitSoon];
}

- (void) textDidChange: (NSNotification *)n
{
  NSTextView *t = [n object];

  if ([_selected isEqual: draftKey])
    [[_vault draft] setText: [[t string] copy] forField: [self fieldOfArea: t]];
}

- (void) textDidEndEditing: (NSNotification *)n
{
  if ([n object] == _input && _editing != 0)
    [self commitSoon];
}

/* A draft shows at most one of these. */
- (VKField) fieldOfArea: (NSTextView *)t
{
  return [[_vault draft] kind] == VKKindNote ? VKFieldText : VKFieldNotes;
}

- (IBAction) addField: (id)sender
{
  VKField field = [[sender tr_actionArgument] integerValue];

  if ([_selected isEqual: draftKey])
    {
      [_asked addObject: @(field)];
      [self buildCard];
      [_window makeFirstResponder: [self draftInput: field]];
    }
  else
    [self edit: field];
}

/* ---- Adding ---- */

- (void) buildDraft
{
  VKDraft *d = [_vault draft];
  NSView *card = [self cardTitled: [_vault rowForKey: draftKey].title ?: @"New password" kind: d.kind], *k = [self make: @"kinds"], *f, *h;
  TRBoxView *lines = VTFind(card, @"lines");
  NSMutableArray *missing = [NSMutableArray array];
  NSArray *main = VKMainFieldsOfKind(d.kind);
  NSSegmentedControl *kinds = VTFind(k, @"kindChooser");

  [kinds setSelectedSegment: d.kind - 1];
  [kinds setTarget: self];
  [lines addSubview: k];
  if ((h = [self lineForDraftVault]) != nil)
    [lines addSubview: h];
  [lines addSubview: [self inputFor: VKFieldTitle text: [d textForField: VKFieldTitle]]];
  if (_wrongField == VKFieldTitle)
    [lines addSubview: [self whyNot]];
  for (NSNumber *n in VKFieldsOfKind(d.kind))
    {
      NSString *text = [d textForField: [n integerValue]];

      if (![main containsObject: n] && ![_asked containsObject: n] && [text length] == 0)
        {
          [missing addObject: n];
          continue;
        }
      [lines addSubview: [self inputFor: [n integerValue] text: text]];
      if (_wrongField == [n integerValue])
        [lines addSubview: [self whyNot]];
      else if ([n integerValue] == VKFieldOneTimeCode)
        [lines addSubview: [self aboutKey]];
      if ([n integerValue] == VKFieldPassword && d.kind == VKKindLogin)
        {
          h = [self make: @"hint"];
          [lines addSubview: h];
        }
    }
  if ([missing count] > 0)
    [lines addSubview: [self barFor: missing]];
  f = [self make: @"add-foot"];
  VTAim(f, self, 0);
  [VTFind(card, @"foot") addSubview: f];
  [self hintDraft];
}

- (void) hintDraft
{
  NSTextField *h = VTFind(_cardHolder, @"reuse");
  VKDraft *d = [_vault draft];
  NSString *s = [self adviceOn: [d textForField: VKFieldPassword] typed: ![d hasMadePassword]
                        except: nil];

  if (h == nil)
    return;
  if ([d hasMadePassword])
    s = @"Made for you, or type your own.";
  /* Always one line, so that the form doesn't move while someone types. */
  [h setStringValue: [s length] > 0 ? s : @"Leave it empty if there isn’t one."];
}

- (NSView *) draftInput: (VKField)field
{
  NSMutableArray *todo = [NSMutableArray arrayWithObject: _cardHolder];

  while ([todo count] > 0)
    {
      NSView *v = [todo lastObject];

      [todo removeLastObject];
      if ([v isKindOfClass: [NSTextView class]] && (field == VKFieldNotes || field == VKFieldText))
        return v;
      if ([v isKindOfClass: [NSTextField class]] && [(NSTextField *)v isEditable] && [v tag] == field)
        return v;
      [todo addObjectsFromArray: [v subviews]];
    }
  return nil;
}

- (IBAction) addEntry: (id)sender
{
  if (![_vault isUnlocked])
    return;
  if (_editing != 0)
    [self commitEdit];
  if ([_vault showsDeleted])
    [self showPasswords: nil];
  if ([_vault draft] == nil)
    {
      [_asked removeAllObjects];
      [_vault startDraft].vaultKey = [_vault shownVault];
    }
  [self refreshList];
  _cardInFront = YES;
  [self fitWidth];
  [self selectKey: draftKey];
  [_window makeFirstResponder: [self draftInput: VKFieldTitle]];
}

- (IBAction) pickKind: (id)sender
{
  [_vault setDraftKind: [(NSSegmentedControl *)sender selectedSegment] + 1];
  [self refreshList];
  [self buildCard];
  [_window makeFirstResponder: [self draftInput: VKFieldTitle]];
}

- (IBAction) discardDraft: (id)sender
{
  [_vault discardDraft];
  _wrongField = 0;
  [_asked removeAllObjects];
  [self refreshList];
  _cardInFront = NO;
  [self fitWidth];
  [self selectKey: [self firstKey]];
  [_window makeFirstResponder: _searchField];
}

- (IBAction) saveDraft: (id)sender
{
  NSError *error = nil;
  NSString *key;
  id at = [_window firstResponder];

  if ([_vault draft] == nil)
    return;
  if ([at isKindOfClass: [NSText class]] && [at isFieldEditor])
    at = [at delegate];
  [_window makeFirstResponder: nil];
  key = [_vault saveDraft: &error];
  _wrongField = 0;
  if (key == nil && [error code] == VAULT_BAD_ARGUMENT)
    {
      VKDraft *d = [_vault draft];

      _wrongField = [[d textForField: VKFieldTitle] length] == 0 ? VKFieldTitle
        : d.kind == VKKindCard ? VKFieldCardExpiry
        : [[d textForField: VKFieldOneTimeCode] length] > 0 ? VKFieldOneTimeCode : VKFieldTitle;
      _whyNot = [error localizedDescription];
      [self buildCard];
      [self focusDraft: _wrongField];
      return;
    }
  if (![self check: key != nil error: error])
    {
      /* A full disk, say. Return tries again. */
      if ([at isKindOfClass: [NSView class]] && [at window] == _window)
        [_window makeFirstResponder: at];
      return;
    }
  [_asked removeAllObjects];
  [self refreshList];
  /* What was just added has to be seen. */
  if ([self indexOfKey: key] == NSNotFound && [[_vault search] length] > 0)
    {
      [_searchField setStringValue: @""];
      [_vault setSearch: @""];
      [self refreshList];
    }
  [self selectKey: key];
  [_window makeFirstResponder: _searchField];
}

- (void) focusDraft: (VKField)field
{
  id input = [self draftInput: field];

  [_window makeFirstResponder: input];
  if ([input isKindOfClass: [NSTextField class]])
    [input selectText: nil];
}

/* ---- What the card's buttons do ---- */

- (void) toggle: (NSInteger)what
{
  if ([_revealed containsObject: @(what)])
    [_revealed removeObject: @(what)];
  else
    [_revealed addObject: @(what)];
  [self buildCard];
}

- (IBAction) showField: (id)sender { [self toggle: [sender tag]]; }
- (IBAction) showEarlier: (id)sender { [self toggle: -1 - [sender tag]]; }

- (IBAction) toggleEarlier: (id)sender
{
  _showsEarlier = !_showsEarlier;
  [self buildCard];
}

- (void) copyFieldNumber: (VKField)f
{
  NSError *error = nil;

  if (_selected == nil || [_selected isEqual: draftKey])
    return;
  (void)[self check: [_vault copyField: f ofKey: _selected error: &error] error: error];
}

- (IBAction) copyField: (id)sender { [self copyFieldNumber: [sender tag]]; }
- (IBAction) copyUsername: (id)sender { [self copyFieldNumber: VKFieldUsername]; }
- (IBAction) copyCode: (id)sender { [self copyFieldNumber: VKFieldOneTimeCode]; }

- (BOOL) copyWords: (NSString *)words
{
  NSError *error = nil;

  return [self check: [_vault copyText: words named: @"Text" error: &error] error: error];
}

- (IBAction) copyNew: (id)sender
{
  NSError *error = nil;

  (void)sender;
  if ([_generated length] == 0
      || ![self check: [_vault copyText: _generated named: @"New password" error: &error] error: error])
    return;
  /* The site may have it from now on. */
  [_vault keepWaitingPassword: _generated forKey: _selected];
  [_vault keepUnfinished];
}

- (IBAction) copyMain: (id)sender
{
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;

  if ([_panel isEqual: @"codes"])
    [self copyFirstCode];
  if (r == nil || [r isDraft])
    return;
  if ([[[_vault entryForKey: _selected] choicesForField: VKMainSecretOfKind(r.kind)] count] > 1)
    NSBeep();
  else
    [self copyFieldNumber: VKMainSecretOfKind(r.kind)];
}

- (IBAction) copyEarlier: (id)sender
{
  NSError *error = nil;

  (void)[self check: [_vault copyEarlier: [sender tag] ofKey: _selected error: &error] error: error];
}

- (IBAction) restoreEarlier: (id)sender
{
  NSString *old = [[_vault entryForKey: _selected] earlierPassword: [sender tag]];
  NSError *error = nil;

  if ([self check: [_vault setText: old forField: VKFieldPassword ofKey: _selected error: &error]
            error: error])
    {
      _showsEarlier = NO;
      [self rebuildLater];
    }
}

- (IBAction) copyChoice: (id)sender
{
  NSError *error = nil;

  (void)[self check: [_vault copyChoice: (NSUInteger)([sender tag] % 100)
                                  field: [sender tag] / 100 ofKey: _selected error: &error]
              error: error];
}

- (IBAction) keepChoice: (id)sender
{
  VKField field = [sender tag] / 100;
  NSUInteger i = (NSUInteger)([sender tag] % 100);
  NSArray *c = [[_vault entryForKey: _selected] choicesForField: field];
  NSError *error = nil;

  if (i < [c count]
      && [self check: [_vault setText: c[i] forField: field ofKey: _selected error: &error]
               error: error])
    [self rebuildLater];
}

/* Only web addresses. A brought-in file could name anything. */
- (NSURL *) siteOf: (VKEntry *)e
{
  NSString *s = [[[e textForField: VKFieldSite] componentsSeparatedByString: @", "] firstObject];
  NSURL *u;

  if ([s length] == 0)
    return nil;
  if ([s rangeOfString: @"://"].location == NSNotFound)
    s = [@"https://" stringByAppendingString: s];
  u = [NSURL URLWithString: s];
  if ([[u host] length] == 0 || ![@[@"https", @"http"] containsObject: [[u scheme] lowercaseString]])
    return nil;
  return u;
}

- (IBAction) openSite: (id)sender
{
  NSURL *u = [self siteOf: [_vault entryForKey: _selected]];

  VTOpenPage(u, ^{ [self->_vault say: @"The site couldn’t be opened."]; });
}

/* After the selected entry leaves the list, select the one that took its
 * place. */
- (void) afterRemovingAt: (NSInteger)i
{
  NSInteger n;

  [self refreshList];
  n = (NSInteger)[_items count];
  i = MIN(i, n - 1);
  while (i >= 0 && ![_items[(NSUInteger)i] isKindOfClass: [VKRow class]])
    i--;
  [self selectKey: i >= 0 ? [_items[(NSUInteger)i] key] : [self firstKey]];
  /* The next entry has the same button there, for the space bar too. */
  [_window makeFirstResponder: _searchField];
  if (_narrow && _cardInFront)
    [self showList: nil];
}

/* The next entry comes under the same button, and a double click would take
 * that one too. */
- (BOOL) isSecondClick
{
  NSEvent *e = [NSApp currentEvent];

  return ([e type] == NSLeftMouseUp || [e type] == NSLeftMouseDown) && [e clickCount] > 1;
}

- (IBAction) deleteEntry: (id)sender
{
  NSError *error = nil;
  NSInteger i = [self indexOfKey: _selected];

  if (i == NSNotFound || [_selected isEqual: draftKey] || [_vault showsDeleted] || [self isSecondClick])
    return;
  if ([self check: [_vault deleteKey: _selected error: &error] error: error])
    [self afterRemovingAt: i];
}

- (IBAction) restoreEntry: (id)sender
{
  NSError *error = nil;
  NSInteger i = [self indexOfKey: _selected];

  NSString *key = _selected;

  if (i == NSNotFound || [self isSecondClick] || ![self check: [_vault restoreKey: key error: &error] error: error])
    return;
  [self afterRemovingAt: i];
  if ([[_vault rows] count] == 0)
    {
      /* That was the last one. */
      [self showDeletedNow: NO];
      if ([self indexOfKey: key] != NSNotFound)
        [self selectKey: key];
    }
}

- (IBAction) purgeEntry: (id)sender
{
  NSInteger i = [self indexOfKey: _selected];
  NSString *key = _selected;

  if (i == NSNotFound)
    return;
  [_purge setTitle: [NSString stringWithFormat: @"Delete %@ forever?", [_vault rowForKey: key].title]];
  [self ask: _purge then: ^{
    NSError *error = nil;

    if ([self check: [self->_vault purgeKey: key error: &error] error: error])
      [self afterRemovingAt: i];
  }];
}

- (IBAction) undo: (id)sender
{
  NSError *error = nil;
  NSString *key;

  if (_editing != 0 || _generated != nil || ![_vault canUndo])
    return;
  key = [_vault undo: &error];
  if (![self check: key != nil error: error])
    return;
  [self refreshList];
  [self selectKey: [self indexOfKey: key] != NSNotFound ? key : [self firstKey]];
}

/* ---- The app menu ---- */

- (IBAction) noop: (id)sender {}

- (void) showDeletedNow: (BOOL)deleted
{
  if (_editing != 0)
    [self commitEdit];
  [_searchField setStringValue: @""];
  [_vault setSearch: @""];
  [_vault setShowsDeleted: deleted];
  [self refreshList];
  [self refreshStatus];
  _cardInFront = NO;
  [self fitWidth];
  [self selectKey: [self firstKey]];
}

- (void) showPanel: (NSString *)name
{
  if (![_vault isUnlocked])
    return;
  if (_editing != 0)
    [self commitEdit];
  if ([_vault showsDeleted])
    [self showDeletedNow: NO];
  [self sayWaiting];
  _generated = _offered = nil;
  _selected = nil;
  _reportLines = nil;
  _panel = name;
  _risks = nil;
  [self selectionMoved];
  _cardInFront = YES;
  [self fitWidth];
  [self buildCard];
}

/* "See why" leads to the one that's ill. */
- (IBAction) showServer: (id)sender
{
  if (sender == _whyButton && [_vault troubledServer] != nil)
    [self showServerWithKey: [_vault troubledServer].key];
  else
    [self allServers: sender];
}

- (IBAction) showVaults: (id)sender { [self showPanel: @"vaults"]; }
- (IBAction) moveEntry: (id)sender { [self next: @selector(moveEntryNow)]; }
- (IBAction) copyToOpenVault: (id)sender { [self next: @selector(openVaultNow)]; }
- (IBAction) showLocking: (id)sender { [self showPanel: @"locking"]; }
- (IBAction) showUpdate: (id)sender { [self showPanel: @"update"]; }

- (void) setUpdate: (VTUpdate *)update
{
  VTMain *__weak me = self;

  _update = update;
  [_update setChanged: ^{ [me updateChanged]; }];
}

- (void) updateChanged
{
  if (![_vault isUnlocked] || [_window screenOwner] != self)
    return;
  if ([_panel isEqual: @"update"])
    {
      _update.unread = NO;
      [self rebuildLater];
    }
  [self refreshStatus];
}
- (IBAction) showHealth: (id)sender { [self showPanel: @"health"]; }
- (IBAction) showPasswords: (id)sender { [self showDeletedNow: NO]; }
- (IBAction) showDeleted: (id)sender { [self showDeletedNow: YES]; }

- (IBAction) focusSearch: (id)sender
{
  if (_editing != 0)
    [self commitEdit];
  if ([_window firstResponder] != [_searchField currentEditor] || [_searchField currentEditor] == nil)
    [_window makeFirstResponder: _searchField];
}

/* The app menu is still open while its command runs, and a panel can't take
 * over until it has closed. So these wait for the next turn. */
- (void) next: (SEL)what
{
  if ([_vault isUnlocked])
    [self performSelector: what withObject: nil afterDelay: 0];
}

/* Show a question, and act if it isn't cancelled. */
/* The dialogs' secret fields, trading places with their other halves: all that
 * are in the window w, or all that show what was typed. */
- (void) tradeFieldsIn: (NSWindow *)w
{
  for (NSString *name in @[@"filePassword", @"exportPassword", @"exportAgain", @"current", @"changed", @"changedAgain",
                           @"helloPass", @"pinPass", @"pin", @"pinAgain"])
    {
      NSString *field = [name stringByAppendingString: @"Field"], *plain = [name stringByAppendingString: @"Plain"];
      NSTextField *shown = [self valueForKey: field], *hidden = [self valueForKey: plain];
      BOOL dots = [shown isKindOfClass: [NSSecureTextField class]];

      if (shown == nil || (w != nil ? [shown window] != w : dots))
        continue;
      VTTrade(&shown, &hidden);
      [self setValue: shown forKey: field];
      [self setValue: hidden forKey: plain];
      for (NSButton *b in [[shown superview] subviews])
        if ([b isKindOfClass: [NSButton class]])
          [b tr_setAccessibilityLabel: dots ? @"Hide what you type" : @"Show what you type"];
      [(TRBoxView *)[shown superview] layoutTrellisIfNeeded];
    }
}

- (IBAction) peek: (id)sender
{
  NSWindow *w = [sender window];
  NSString *typing = nil;
  NSTextField *f;

  for (NSString *name in @[@"filePasswordField", @"exportPasswordField", @"exportAgainField", @"currentField",
                           @"changedField", @"changedAgainField", @"helloPassField", @"pinPassField", @"pinField",
                           @"pinAgainField"])
    {
      f = [self valueForKey: name];
      if ([f window] == w && ([f currentEditor] != nil || typing == nil))
        typing = name;
    }
  /* What's being typed isn't in the field until it loses the keyboard. */
  [w makeFirstResponder: nil];
  [self tradeFieldsIn: w];
  if (typing == nil)
    return;
  /* They go on typing, and don't start over. */
  f = [self valueForKey: typing];
  [w makeFirstResponder: f];
  [[f currentEditor] setSelectedRange: NSMakeRange([[f stringValue] length], 0)];
}

- (void) ask: (TRDialog *)d then: (void (^)(void))act
{
  [d beginForWindow: _window completion: ^(NSButton *pressed) {
    [self tradeFieldsIn: nil];
    /* The vault may have locked itself meanwhile. */
    if (pressed != nil && pressed != [self cancelOf: d])
      [self soon: act];
    else
      /* Nobody needs these any more, and a page may still have other fields. */
      for (NSTextField *f in [self secretFields])
        [f setStringValue: @""];
  }];
}

/* Once the button isn't pressed any more. If the same dialog is shown again
 * before that, its button stays pressed for good. */
- (void) soon: (void (^)(void))act
{
  [self performSelector: @selector(now:) withObject: [act copy] afterDelay: 0
                inModes: @[NSDefaultRunLoopMode, NSModalPanelRunLoopMode]];
}

- (void) now: (void (^)(void))act
{
  if ([_vault isUnlocked])
    act();
}

- (NSButton *) cancelOf: (TRDialog *)d
{
  for (NSButton *b in d.buttons)
    if ([[b title] isEqual: @"Cancel"])
      return b;
  return nil;
}

- (IBAction) bringIn: (id)sender { [self next: @selector(bringInNow)]; }

/* Here and below: it may have locked while they chose. */
- (void) bringInNow
{
  NSString *path = VTChooseFile(@"Bring in passwords", @[@"kdbx", @"csv", @"txt", @"png", @"jpg", @"jpeg"]);

  if (path != nil && [_vault isUnlocked])
    [self bringInFile: path];
}

- (void) bringInFile: (NSString *)path
{
  if (VTIsPicture(path))
    {
      [self bringInPicture: path];
      return;
    }
  if (![VKVault fileNeedsPassword: path])
    {
      [self bringIn: path password: @""];
      return;
    }
  [_filePasswordField setStringValue: @""];
  [self ask: _filePassword then: ^{
    NSString *p = [self->_filePasswordField stringValue];

    [self->_filePasswordField setStringValue: @""];
    [self bringIn: path password: p];
  }];
  [[_filePasswordField window] makeFirstResponder: _filePasswordField];
}

- (NSArray *) linesFor: (VKReport *)r from: (NSString *)path
{
  NSMutableArray *a = [r.summary mutableCopy];

  for (NSString *l in r.lines)
    if ([l length] > 0)
      [a addObject: l];
  if ([[[path pathExtension] lowercaseString] isEqual: @"csv"])
    [a addObject: @"The CSV file isn’t encrypted. Delete it once you’ve checked the entries."];
  else if (path != nil && r.isCodes)
    [a addObject: @"Anyone with that file can make your codes. Delete it once you’ve checked them."];
  return a;
}

- (void) bringIn: (NSString *)path password: (NSString *)password
{
  [_vault importFile: path password: password done: ^(VKReport *report, NSError *error) {
    [self broughtIn: report error: error from: path];
  }];
}

- (void) broughtIn: (VKReport *)report error: (NSError *)error from: (NSString *)path
{
  if (![self check: report != nil error: error])
    return;
  /* Among the codes, new ones are seen at once. */
  if ([_panel isEqual: @"codes"] && [report.lines count] == 0 && report.added > 0)
    {
      [self refreshList];
      [self buildCard];
      return;
    }
  _reportTitle = @"Brought in";
  _reportsCodes = report.isCodes;
  _selected = nil;
  _panel = nil;
  _reportLines = [self linesFor: report from: path];
  [self refreshList];
  [self selectionMoved];
  _cardInFront = YES;
  [self fitWidth];
  [self buildCard];
}

- (IBAction) exportKeePass: (id)sender { [self next: @selector(exportKeePassNow)]; }

- (void) exportKeePassNow
{
  [_exportPasswordField setStringValue: @""];
  [_exportAgainField setStringValue: @""];
  [self ask: _exportPassword then: ^{
    NSString *p = [self->_exportPasswordField stringValue], *path;
    BOOL same = [p isEqual: [self->_exportAgainField stringValue]];
    NSError *error = nil;

    [self->_exportPasswordField setStringValue: @""];
    [self->_exportAgainField setStringValue: @""];
    if ([p length] == 0 || !same)
      {
        [self->_vault say: [p length] == 0 ? @"The file needs a password. Nothing was exported."
          : @"The two passwords don’t match. Nothing was exported."];
        return;
      }
    path = VTChooseNewFile(@"Export to KeePass", @"Passwords.kdbx");
    if (path != nil && [self->_vault isUnlocked])
      (void)[self check: [self->_vault exportKeePassTo: path password: p error: &error] error: error];
  }];
  [[_exportPasswordField window] makeFirstResponder: _exportPasswordField];
}

- (IBAction) exportCSV: (id)sender { [self next: @selector(exportCSVNow)]; }

- (void) exportCSVNow
{
  [self ask: _plainExport then: ^{
    NSString *path = VTChooseNewFile(@"Export to CSV", @"Passwords.csv");
    NSError *error = nil;

    if (path != nil && [self->_vault isUnlocked])
      (void)[self check: [self->_vault exportCSVTo: path error: &error] error: error];
  }];
}

- (IBAction) saveCopy: (id)sender { [self next: @selector(saveCopyNow)]; }

- (void) saveCopyNow
{
  NSString *path = VTChooseNewFile(@"Save a copy", @"Passwords.vaultcopy");
  NSError *error = nil;

  if (![_vault isUnlocked])
    return;
  if (path != nil)
    (void)[self check: [_vault writeCopyTo: path error: &error] error: error];
  [self rebuildLater];
}

- (IBAction) makeRecoveryCode: (id)sender { [self next: @selector(makeRecoveryCodeNow)]; }

- (void) makeRecoveryCodeNow
{
  VKServer *server = [_panel isEqual: @"server"] ? [_vault serverForKey: _panelServer ?: @""] : nil;

  server = server ?: [_vault mainServer];
  [_askCode setText: [server hasRecoveryCode]
    ? @"You’ll see it once, so have pen and paper ready. The code you have goes on working, until you remove it"
      @" under Server."
    : @"It opens your vault if you forget the passphrase. You’ll see it once, so have pen and paper ready."];
  [self ask: _askCode then: ^{
    __weak VTMain *weak = self;

    [server addRecoveryCode: ^(NSString *code, NSError *error) {
      [weak showCode: code error: error];
    }];
  }];
}

- (void) showCodeDialog: (NSString *)code saying: (NSString *)words
{
  [_codeDialog setText: words];
  [_codeText setStringValue: code];
  if (!VTCanPrint())
    [_codeDialog setText: [words stringByAppendingString: @" There’s no printer set up here, so write it down."]];
  [_codeDialog beginForWindow: _window completion: ^(NSButton *b) {
    [self->_codeText setStringValue: @""];
    if (b == nil || b != self->_printButton || ![self->_vault isUnlocked])
      return;
    /* It stays up until it's known to be on paper. */
    VTPrintCode(code, ^(BOOL ok) {
      if (![self->_vault isUnlocked] || [self->_window screenOwner] != self)
        return;
      [self showCodeDialog: code saying: ok ? @"It’s sent to your printer. Check that you can read it before you go on."
        : @"It couldn’t be printed. Write it down instead: it’s only shown once."];
    });
  }];
  /* It's only shown once, so Escape does nothing here, and doesn't print. */
  [_printButton setKeyEquivalent: @""];
  /* Opening it shows every button. */
  [_printButton setHidden: !VTCanPrint()];
}

- (void) showCode: (NSString *)code error: (NSError *)error
{
  if (![_vault isUnlocked] || ![self check: code != nil error: error])
    return;
  [self showCodeDialog: code saying: @"Write it on paper and keep it somewhere safe. It opens your vault without"
    @" the passphrase, and it’s only shown once."];
  [self rebuildLater];
}

- (BOOL) validateMenuItem: (NSMenuItem *)item
{
  SEL a = [item action];
  VKRow *r = _selected != nil ? [_vault rowForKey: _selected] : nil;
  BOOL entry = r != nil && ![r isDraft];

  if (![_vault isUnlocked] || [_window screenOwner] != self)
    return NO;
  if (a == @selector(undo:))
    return _editing == 0 && _generated == nil && [_vault canUndo];
  if (a == @selector(moveEntry:))
    return entry && ![_vault showsDeleted] && [[_vault vaults] count] > 1;
  if (a == @selector(copyToOpenVault:))
    return entry && ![_vault showsDeleted];
  if (a == @selector(deleteEntry:))
    return entry && ![_vault showsDeleted];
  if (a == @selector(copyMain:))
    return entry;
  if (a == @selector(changePassword:))
    return entry && ![_vault showsDeleted] && _generated == nil && (r.kind == VKKindLogin || r.kind == VKKindWiFi);
  if (a == @selector(copyUsername:))
    return entry && [r.username length] > 0;
  if (a == @selector(copyCode:))
    return entry && [[_vault entryForKey: _selected] hasField: VKFieldOneTimeCode];
  return YES;
}

- (BOOL) windowShouldClose: (id)sender
{
  [NSApp terminate: nil];
  return NO;
}

@end

void
VTHide(NSView *root, NSString *name, BOOL hidden)
{
  NSView *v = VTFind(root, name);

  [(TRBoxView *)[v superview] setHidden: hidden forSubview: v];
}
