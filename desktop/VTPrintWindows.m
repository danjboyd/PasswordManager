/* Printing on Windows: plain lines of text, to the printer that Windows would
 * use by itself. No file of ours ever holds them. */
#import "VTWindow.h"
#include <windows.h>
#include <winspool.h>

static NSString *
printer(void)
{
  WCHAR name[1024];
  DWORD n = 1024;

  if (!GetDefaultPrinterW(name, &n) || n < 2)
    return nil;
  return [NSString stringWithCharacters: (const unichar *)name length: n - 1];
}

BOOL
VTCanPrint(void)
{
  return printer() != nil;
}

/* Whether all of it was taken. Any step can fail, or be called off: a printer
 * that makes files asks for a name first. */
static BOOL
print(NSString *text, NSString *where)
{
  NSData *name = [[where stringByAppendingFormat: @"%C", (unichar)0] dataUsingEncoding: NSUTF16LittleEndianStringEncoding];
  HDC paper = CreateDCW(L"WINSPOOL", [name bytes], NULL, NULL);
  DOCINFOW about = { .cbSize = sizeof about, .lpszDocName = L"Vault" };
  HFONT font, before;
  TEXTMETRICW size;
  int dpi, most, y = 0;
  BOOL ok;

  if (paper == NULL)
    return NO;
  dpi = GetDeviceCaps(paper, LOGPIXELSY);
  font = CreateFontW(-MulDiv(11, dpi, 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                     CLIP_DEFAULT_PRECIS, DEFAULT_QUALITY, FIXED_PITCH | FF_MODERN, L"Courier New");
  if (font == NULL)
    {
      DeleteDC(paper);
      return NO;
    }
  most = GetDeviceCaps(paper, VERTRES);
  ok = StartDocW(paper, &about) > 0;
  if (ok)
    {
      ok = StartPage(paper) > 0;
      /* A page starts with nothing chosen. */
      before = SelectObject(paper, font);
      ok = ok && GetTextMetricsW(paper, &size);
      for (NSString *line in [text componentsSeparatedByString: @"\n"])
        {
          int high = ok ? size.tmHeight + size.tmExternalLeading : 0;
          NSData *d = [line dataUsingEncoding: NSUTF16LittleEndianStringEncoding];

          if (ok && y + high > most)
            {
              ok = EndPage(paper) > 0 && StartPage(paper) > 0 && SelectObject(paper, font) != NULL;
              y = 0;
            }
          if (ok && [d length] > 0)
            ok = TextOutW(paper, 0, y, [d bytes], (int)([d length] / 2));
          y += high;
        }
      ok = ok && EndPage(paper) > 0;
      if (ok)
        ok = EndDoc(paper) > 0;
      else
        AbortDoc(paper);
      SelectObject(paper, before);
    }
  DeleteObject(font);
  DeleteDC(paper);
  return ok;
}

/* Beside the app: a printer on a network can take its time to answer. */
void
VTPrintText(NSString *text, void (^done)(BOOL))
{
  NSString *where = printer();

  if (where == nil)
    {
      done(NO);
      return;
    }
  [NSThread detachNewThreadWithBlock: ^{
    @autoreleasepool
      {
        BOOL ok = print(text, where);

        [[NSBlockOperation blockOperationWithBlock: ^{ done(ok); }]
          performSelectorOnMainThread: @selector(start) withObject: nil waitUntilDone: NO];
      }
  }];
}
