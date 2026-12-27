/* Windows' own file window. */
#import "VTWindow.h"
#import "VTWatch.h"
#include <windows.h>
#include <commdlg.h>

/* "KeePass file\0*.kdbx\0\0", with all kinds together first. */
static NSData *
kinds(NSArray<NSString *> *types)
{
  NSMutableString *s = [NSMutableString string];
  NSMutableArray *all = [NSMutableArray array];

  for (NSString *t in types)
    [all addObject: [@"*." stringByAppendingString: t]];
  if ([types count] > 1)
    [s appendFormat: @"Password files%C%@%C", (unichar)0, [all componentsJoinedByString: @";"], (unichar)0];
  for (NSString *t in types)
    [s appendFormat: @"%@%C*.%@%C", VTKindOfFile(t), (unichar)0, t, (unichar)0];
  [s appendFormat: @"%C", (unichar)0];
  return [s dataUsingEncoding: NSUTF16LittleEndianStringEncoding];
}

/* Windows' window takes over, and our timers stop. The vault still has to lock. */
static void CALLBACK
tick(HWND w, UINT message, UINT_PTR which, DWORD now)
{
  @autoreleasepool
    {
      id app = [NSApp delegate];

      VTWatchCatchUp();
      if ([app respondsToSelector: @selector(tick:)])
        [app performSelector: @selector(tick:) withObject: nil];
    }
}

static NSString *
ask(NSString *title, NSArray<NSString *> *types, NSString *name)
{
  NSWindow *window = [NSApp mainWindow] ?: [NSApp keyWindow];
  NSData *filter = kinds(types);
  NSData *caption = [[title stringByAppendingFormat: @"%C", (unichar)0] dataUsingEncoding: NSUTF16LittleEndianStringEncoding];
  NSData *ending = [[types[0] stringByAppendingFormat: @"%C", (unichar)0] dataUsingEncoding: NSUTF16LittleEndianStringEncoding];
  WCHAR path[4096] = {0};
  OPENFILENAMEW o = {0};
  UINT_PTR timer;
  BOOL ok;

  if (name != nil && [name length] < 4096)
    [name getCharacters: (unichar *)path range: NSMakeRange(0, [name length])];
  o.lStructSize = sizeof o;
  o.hwndOwner = window != nil ? (HWND)[window windowRef] : NULL;
  o.lpstrFilter = [filter bytes];
  o.lpstrTitle = [caption bytes];
  o.lpstrDefExt = [ending bytes];
  o.lpstrFile = path;
  o.nMaxFile = 4096;
  /* It would leave the app in the folder that was chosen, which then couldn't
     be removed. */
  o.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_HIDEREADONLY | OFN_PATHMUSTEXIST
    | (name == nil ? OFN_FILEMUSTEXIST : OFN_OVERWRITEPROMPT);
  timer = SetTimer(NULL, 0, 250, tick);
  ok = name == nil ? GetOpenFileNameW(&o) : GetSaveFileNameW(&o);
  KillTimer(NULL, timer);
  if (!ok)
    return CommDlgExtendedError() != 0 ? VTStockFile(title, name == nil ? types : nil, name) : nil;
  return [NSString stringWithCharacters: (const unichar *)path length: wcslen(path)];
}

void
VTBelongs(NSWindow *dialog, NSWindow *window)
{
  if ([dialog windowRef] != NULL && [window windowRef] != NULL)
    SetWindowLongPtrW((HWND)[dialog windowRef], GWLP_HWNDPARENT, (LONG_PTR)[window windowRef]);
}

NSString *
VTChooseFile(NSString *title, NSArray<NSString *> *types)
{
  return ask(title, types, nil);
}

NSString *
VTChooseNewFile(NSString *title, NSString *name)
{
  return ask(title, @[[name pathExtension]], name);
}
