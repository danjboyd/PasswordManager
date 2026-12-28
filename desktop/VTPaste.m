// The clipboard, without GNUstep's helper in between.
#import <AppKit/AppKit.h>
#import "VTAlone.h"
#include "vault.h"

/* GNUstep would let its helper fetch this, which keeps it, and which misses
 * what was copied while it ran. */
static void
insert(NSTextView *t, bool selected)
{
  VaultText *text = NULL;

  if (![t isEditable] || vault_pasted(selected, &text) != VAULT_OK)
    return;
  @autoreleasepool
    {
      VaultBytes b = vault_text_bytes(text);
      NSString *s = [[NSString alloc] initWithBytes: b.data length: b.length encoding: NSUTF8StringEncoding];

      /* A field is one line. Often the end of a line was copied along. */
      if ([t isFieldEditor])
        s = [[s componentsSeparatedByCharactersInSet: [NSCharacterSet newlineCharacterSet]] componentsJoinedByString: @""];
      if ([s length] > 0)
        [t insertText: s];
    }
  vault_text_free(text);
}

static void
paste(id self, SEL s, id sender)
{
  insert(self, false);
}

static void
pasteSelected(id self, SEL s)
{
  insert(self, true);
}

static void
nothing(id self, SEL s)
{
}

static BOOL
never(id self, SEL s, NSEvent *e, NSSize offset, BOOL slideBack)
{
  return NO;
}

/* The menu under the right button has its own Copy and Cut, which would leave
 * a password on the clipboard for good. */
static void
copy(id self, SEL s, id sender)
{
  [NSApp sendAction: @selector(copyText:) to: [NSApp delegate] from: self];
}

static void
cut(id self, SEL s, id sender)
{
  [NSApp sendAction: @selector(cutText:) to: [NSApp delegate] from: self];
}

/* GNUstep greys out Paste when its helper knows of nothing to paste. */
static BOOL (*theirs)(id, SEL, id);

static BOOL
canDo(id self, SEL s, id <NSValidatedUserInterfaceItem> item)
{
  if (sel_isEqual([item action], @selector(paste:)))
    return [self isEditable];
  return theirs(self, s, item);
}

/* A right click would send the word under it, perhaps a password, to a program
 * that checks spelling, and wait for that. */
static id
nobody(id self, SEL s)
{
  return nil;
}

void
VTOwnClipboard(void)
{
  NSString *text = @"NSTextView";

  for (NSString *name in @[@"paste:", @"pasteAsPlainText:", @"pasteAsRichText:"])
    VTReplace(text, NSSelectorFromString(name), (IMP)(void *)paste);
  VTReplace(text, @selector(copy:), (IMP)(void *)copy);
  VTReplace(text, @selector(cut:), (IMP)(void *)cut);
  theirs = (BOOL (*)(id, SEL, id))(void *)
    VTReplace(text, @selector(validateUserInterfaceItem:), (IMP)(void *)canDo);
  class_replaceMethod(object_getClass([NSSpellChecker class]), @selector(sharedSpellChecker),
                      (IMP)(void *)nobody, "@@:");
  /* GNUstep copies whatever is selected, for the middle button. That could be a
   * password, and nothing would take it away again. The same goes for dragging. */
  VTReplace(text, NSSelectorFromString(@"copySelection"), (IMP)(void *)nothing);
  VTReplace(text, NSSelectorFromString(@"pasteSelection"), (IMP)(void *)pasteSelected);
  VTReplace(text, @selector(dragSelectionWithEvent:offset:slideBack:), (IMP)(void *)never);
}
