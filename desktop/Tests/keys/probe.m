/* Preloaded into the app by keys.py: when FILE.go appears, write what a person
 * could use on the screen now, and what has the keyboard, to FILE.out as JSON. */
#import <AppKit/AppKit.h>
#import "TRBoxView.h"
#import "TRDialog.h"
#include <pthread.h>
#include <stdlib.h>
#include <unistd.h>

static NSString *file;

@interface NSView (Probe)
- (BOOL) tr_isActionRow;
- (BOOL) identityFocused;                /* Cromatica's: the corner with the menu */
@end

static NSDictionary *
about(NSView *v)
{
  NSRect f = [v convertRect: [v bounds] toView: nil], w = [[v window] frame];
  NSString *name = [v tr_accessibilityLabel];

  if ([name length] == 0 && [v isKindOfClass: [NSButton class]])
    name = [(NSButton *)v title];
  /* From the top left of the screen, like a screenshot. */
  return @{@"id": [NSString stringWithFormat: @"%p", v], @"kind": NSStringFromClass([v class]),
    @"name": name ?: @"",
    @"value": [v isKindOfClass: [NSPopUpButton class]] ? [(NSPopUpButton *)v titleOfSelectedItem] ?: @"" : @"",
    @"action": [v isKindOfClass: [NSControl class]] && [(NSControl *)v action] != NULL
      ? NSStringFromSelector([(NSControl *)v action]) : @"",
    @"at": @[@(w.origin.x + f.origin.x),
      @([[NSScreen mainScreen] frame].size.height - w.origin.y - NSMaxY(f)), @(f.size.width), @(f.size.height)]};
}

static BOOL
usable(NSView *v)
{
  if ([v isKindOfClass: [NSTextField class]])
    return [(NSTextField *)v isEditable] && [(NSTextField *)v isEnabled];
  if ([v isKindOfClass: [NSTextView class]])
    return [(NSTextView *)v isEditable] && ![(NSTextView *)v isFieldEditor];
  if ([v isKindOfClass: [NSButton class]] || [v isKindOfClass: [NSSegmentedControl class]])
    return [(NSControl *)v isEnabled];
  return [v respondsToSelector: @selector(tr_isActionRow)] && [v tr_isActionRow];
}

static void
collect(NSView *v, NSMutableArray *all)
{
  for (NSView *s in [v subviews])
    {
      if ([s isHidden] || NSIsEmptyRect([s bounds]))
        continue;
      if (usable(s))
        [all addObject: about(s)];
      /* The list's rows are for the arrow keys. */
      if (![[s tr_accessibilityLabel] isEqual: @"Passwords"])
        collect(s, all);
    }
}

static void
words(NSView *v, NSMutableArray *all)
{
  for (NSView *s in [v subviews])
    {
      if ([s isHidden])
        continue;
      if ([s isKindOfClass: [NSTextField class]] && ![s isKindOfClass: [NSSecureTextField class]]
          && [[(NSTextField *)s stringValue] length] > 0)
        [all addObject: [(NSTextField *)s stringValue]];
      words(s, all);
    }
}

/* Fields and buttons that stick out of what they're in, where they're cut off. */
static void
cut(NSView *v, NSMutableArray *all)
{
  CGFloat bit = 0.1 / [[v window] userSpaceScaleFactor];

  for (NSView *s in [v subviews])
    {
      NSRect f = [s frame], b = [v bounds];

      /* GNUstep's toolbar button is a part of a pixel too high at some scales,
         but draws well inside its frame. */
      if ([s isHidden] || [NSStringFromClass([s class]) isEqual: @"GSToolbarButton"])
        continue;
      if (([s isKindOfClass: [NSButton class]] || ([s isKindOfClass: [NSTextField class]] && [(NSTextField *)s isBezeled]))
          && !NSIsEmptyRect(f) && !NSContainsRect(NSInsetRect(b, -bit, -bit), f))
        [all addObject: [NSString stringWithFormat: @"%@ “%@” %@ in %@", NSStringFromClass([s class]),
          [s tr_accessibilityLabel] ?: @"", NSStringFromRect(f), NSStringFromRect(b)]];
      cut(s, all);
    }
}

@interface Probe : NSObject
@end
@implementation Probe
+ (void) look: (id)unused
{
  NSWindow *w = nil;
  NSMutableArray *use = [NSMutableArray array], *say = [NSMutableArray array], *menus = [NSMutableArray array];
  TRDialog *dialog = nil;
  id r;
  NSMutableDictionary *d = [NSMutableDictionary dictionary];

  for (NSWindow *x in [NSApp windows])
    if ([NSStringFromClass([x class]) isEqual: @"VTWindow"])
      w = x;
  dialog = [NSClassFromString(@"TRDialog") shownDialogForWindow: w];
  for (NSWindow *x in [NSApp windows])
    if (dialog != nil && [x isVisible] && [x parentWindow] == w)
      w = x;
  collect([[w contentView] superview] ?: [w contentView], use);
  words([[w contentView] superview] ?: [w contentView], say);
  r = [w firstResponder];
  if ([r isKindOfClass: [NSText class]] && [r isFieldEditor])
    r = [r delegate];
  d[@"dialog"] = @(dialog != nil);
  d[@"title"] = [w title] ?: @"";
  d[@"use"] = use;
  d[@"words"] = say;
  d[@"cut"] = [NSMutableArray array];
  cut([[w contentView] superview] ?: [w contentView], d[@"cut"]);
  d[@"holder"] = NSStringFromClass([r class]) ?: @"nobody";
  if (r == w && [[[w contentView] superview] respondsToSelector: @selector(identityFocused)]
      && [[[w contentView] superview] identityFocused])
    {
      NSRect f = [w frame];

      d[@"focus"] = @{@"id": @"menu", @"kind": @"corner", @"name": @"the menu", @"action": @"", @"at": @[@(f.origin.x),
        @([[NSScreen mainScreen] frame].size.height - NSMaxY(f)), @120, @50]};
      d[@"gone"] = @NO;
    }
  else if ([r isKindOfClass: [NSView class]])
    {
      d[@"focus"] = about(r);
      d[@"gone"] = @([r window] != w || [r isHiddenOrHasHiddenAncestor]);
    }
  for (NSMenuItem *top in [[NSApp mainMenu] itemArray])
    {
      NSMutableArray *a = [NSMutableArray array];

      [[top submenu] update];
      for (NSMenuItem *i in [[top submenu] itemArray])
        if (![i isSeparatorItem])
          [a addObject: @[[i title], @([i isEnabled])]];
      [menus addObject: @[[top title], a]];
    }
  d[@"menus"] = menus;
  [[NSJSONSerialization dataWithJSONObject: d options: 0 error: NULL]
    writeToFile: [file stringByAppendingString: @".part"] atomically: NO];
  rename([[file stringByAppendingString: @".part"] UTF8String], [[file stringByAppendingString: @".out"] UTF8String]);
}
@end

static void *
wait_for(void *unused)
{
  char go[500];

  snprintf(go, sizeof go, "%s.go", getenv("PROBE_FILE"));
  for (;; usleep(10000))
    if (access(go, F_OK) == 0 && unlink(go) == 0)
      @autoreleasepool
        {
          file = @(getenv("PROBE_FILE"));
          [Probe performSelectorOnMainThread: @selector(look:) withObject: nil waitUntilDone: YES];
        }
  return NULL;
}

__attribute__((constructor)) static void
start(void)
{
  unsetenv("LD_PRELOAD");       /* not into the programs Vault starts */
  pthread_t t;
  char exe[1000] = "";

  /* Not in the programs that the app starts, which would answer too. */
  ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);

  if (getenv("PROBE_FILE") != NULL && n > 6 && strcmp(exe + n - 6, "/Vault") == 0)
    pthread_create(&t, NULL, wait_for, NULL);
}
