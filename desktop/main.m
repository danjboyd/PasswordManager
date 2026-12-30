/* Vault for the desktop. VaultKit does the work; this puts it on screen. */
#import <AppKit/AppKit.h>
#import "VTAlone.h"
#include "vault.h"
#import "VTFirst.h"
#import "VTMain.h"
#import "VTWatch.h"
#include <signal.h>
#ifdef _WIN32
#define EXE @"exe"
#include <windows.h>
#else
#define EXE @""
#include <X11/Xlib.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

/* From GNUstepGUI/GSDisplayServer.h, which our warnings don't let us include. */
@protocol VTClicks <NSObject>
- (void) initializeMouse;
@end
extern id<VTClicks> GSCurrentServer(void);
#endif

/* VTWipe.c */
void VTWipeEverywhere(void);

@interface VTApp : NSObject <NSApplicationDelegate>
@end

#ifndef _WIN32
/* GNUstep's screen part quits inside its signal handler. If the signal comes at
 * a bad moment, the app then waits for itself and stays, with the vault's file.
 * So this one only passes it on, and the app quits as it does from its menu. */
static int endings[2];

static void
toldToEnd(int which)
{
  int before = errno;

  (void)which;
  (void)!write(endings[1], "x", 1);
  errno = before;
}
#endif

@implementation VTApp
{
  VTWindow *_window;
  VKVault *_vault;
  VTFirst *_first;
  VTMain *_main;
  NSTimer *_timer;
  VTWatch *_watch;
}

static void
add(NSMenu *menu, NSString *title, SEL action, NSString *key, NSUInteger mask, id target)
{
  NSMenuItem *i = (NSMenuItem *)[menu addItemWithTitle: title action: action keyEquivalent: key];

  [i setKeyEquivalentModifierMask: mask];
  [i setTarget: target];
}

static NSMenu *
group(NSMenu *menu, NSString *title)
{
  NSMenu *sub = [[NSMenu alloc] initWithTitle: title];
  NSMenuItem *i = (NSMenuItem *)[menu addItemWithTitle: title action: NULL keyEquivalent: @""];

  [menu setSubmenu: sub forItem: i];
  return sub;
}

/* Cromatica draws this as the app menu under the window's title. */
- (void) makeMenu
{
  NSMenu *menu = [[NSMenu alloc] initWithTitle: @"Vault"], *m;

  /* GNUstep turns a plain "Show" into "Hide", so this one has a hard space. */
  m = group(menu, @"Show\u00a0");
  add(m, @"All passwords", @selector(showPasswords:), @"", 0, _main);
  add(m, @"Recently deleted", @selector(showDeleted:), @"", 0, _main);
  add(m, @"One-time codes", @selector(showCodes:), @"T", NSControlKeyMask | NSShiftKeyMask, _main);
  add(m, @"Vaults", @selector(showVaults:), @"", 0, _main);
  add(m, @"Health", @selector(showHealth:), @"", 0, _main);
  add(m, @"Search", @selector(focusSearch:), @"f", NSControlKeyMask, _main);
  m = group(menu, @"Passwords");
  add(m, @"Add", @selector(addEntry:), @"n", NSControlKeyMask, _main);
  /* Also Control-C while no text is selected. */
  add(m, @"Copy password", @selector(copyMain:), @"C", NSControlKeyMask | NSShiftKeyMask, _main);
  add(m, @"Copy sign-in name", @selector(copyUsername:), @"b", NSControlKeyMask, _main);
  add(m, @"Change password", @selector(changePassword:), @"", 0, _main);
  add(m, @"Copy one-time code", @selector(copyCode:), @"t", NSControlKeyMask, _main);
  add(m, @"Move to another vault…", @selector(moveEntry:), @"", 0, _main);
  /* Only where there's an OpenVault to copy to. */
  if ([_vault hasOpenVault])
    add(m, @"Copy to OpenVault…", @selector(copyToOpenVault:), @"", 0, _main);
  add(m, @"Delete", @selector(deleteEntry:), [NSString stringWithFormat: @"%C", (unichar)NSDeleteFunctionKey], NSControlKeyMask, _main);
  add(m, @"Undo", @selector(undo:), @"z", NSControlKeyMask, _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Bring in a file…", @selector(bringIn:), @"", 0, _main);
  add(m, @"Add a copied one-time code", @selector(pasteCode:), @"", 0, _main);
  add(m, @"Export to KeePass…", @selector(exportKeePass:), @"", 0, _main);
  add(m, @"Export to CSV…", @selector(exportCSV:), @"", 0, _main);
  /* Without this menu, none of these keys work in a text field. */
  m = group(menu, @"Edit");
  add(m, @"Cut", @selector(cutText:), @"x", NSControlKeyMask, self);
  add(m, @"Copy", @selector(copyText:), @"c", NSControlKeyMask, self);
  add(m, @"Paste", @selector(pasteText:), @"v", NSControlKeyMask, self);
  /* The menu under the right button would name keys that Vault doesn't have. */
  for (NSMenuItem *i in [[NSTextView defaultMenu] itemArray])
    [i setKeyEquivalent: @""];
  add(m, @"Select all", @selector(selectAll:), @"a", NSControlKeyMask, nil);
  m = group(menu, @"Settings");
  add(m, @"Server and devices", @selector(showServer:), @"", 0, _main);
  add(m, @"Locking and passphrase", @selector(showLocking:), @"", 0, _main);
  if (_main.update != nil)
    add(m, @"New versions", @selector(showUpdate:), @"", 0, _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"New recovery code…", @selector(makeRecoveryCode:), @"", 0, _main);
  add(m, @"Save a copy…", @selector(saveCopy:), @"", 0, _main);
  [m addItem: [NSMenuItem separatorItem]];
  add(m, @"Lock", @selector(lock:), @"l", NSControlKeyMask, self);
  add(m, @"Quit", @selector(terminate:), @"q", NSControlKeyMask, NSApp);
  [NSApp setMainMenu: menu];
}

- (void) applicationWillFinishLaunching: (NSNotification *)n
{
  NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey: @"VAULT_FILE"];
  NSString *tool = [[NSBundle mainBundle] pathForResource: @"vault" ofType: EXE];
  VTApp *__weak me = self;

  _vault = [[VKVault alloc] initWithPath: [path length] > 0 ? path : [VKVault defaultPath]
                               vaultTool: tool ?: @""];
#ifdef _WIN32
  if (tool != nil)
    (void)vault_paste_through([tool UTF8String]);
#endif
  _window = [[VTWindow alloc] initWithContentRect: NSMakeRect(120, 120, 900, 640)
                                        styleMask: NSTitledWindowMask | NSClosableWindowMask
             | NSMiniaturizableWindowMask | NSResizableWindowMask
                                          backing: NSBackingStoreBuffered defer: NO];
  [_window setReleasedWhenClosed: NO];
  [_window setMinSize: NSMakeSize(720, 480)];
  [_window setVault: _vault];
  _first = [[VTFirst alloc] initWithWindow: _window vault: _vault];
  _main = [[VTMain alloc] initWithWindow: _window vault: _vault];
  {
    VKVault *vault = _vault;

    _watch = [[VTWatch alloc] initWithAway: ^{ [vault lock]; }];
    [_main setWatch: _watch];
    [_main setUpdate: [[VTUpdate alloc] init]];
  }
  [_first setWhenOpen: ^(NSString *file) { [me openedWith: file]; }];
  [_first setWhenRefused: ^{ [me forgetTyped]; }];
  [self makeMenu];
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(vaultLocked:)
                                               name: VKVaultDidLockNotification object: _vault];
}

- (void) applicationDidFinishLaunching: (NSNotification *)n
{
  NSRect screen = VTFreePart([_window screen] ?: [NSScreen mainScreen]), f = [_window frame];

  /* The theme and what draws were loaded after the start, and others may be. */
  VTWipeEverywhere();
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(bundleLoaded:)
                                               name: NSBundleDidLoadNotification object: nil];
#ifndef _WIN32
  [self hearEndings];
#endif
  [_first show];
  /* On a small screen, no part of it is under the taskbar. */
  if (NSWidth(screen) > 0 && (NSHeight(f) > NSHeight(screen) || NSWidth(f) > NSWidth(screen)))
    [_window setFrame: NSMakeRect(NSMinX(screen), NSMinY(screen), MIN(NSWidth(f), NSWidth(screen)),
                                  MIN(NSHeight(f), NSHeight(screen))) display: NO];
  [_window center];
  f = [_window frame];
  if (NSWidth(screen) > 0 && (NSMinY(f) < NSMinY(screen) || NSMaxY(f) > NSMaxY(screen)))
    [_window setFrameOrigin: NSMakePoint(NSMinX(f), NSMaxY(screen) - NSHeight(f))];
  [_window makeKeyAndOrderFront: nil];
#ifdef _WIN32
  /* For the taskbar and Alt+Tab. */
  for (int size = ICON_SMALL; size <= ICON_BIG; size++)
    SendMessageW((HWND)[_window windowRef], WM_SETICON, size, (LPARAM)LoadImageW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(1),
      IMAGE_ICON, GetSystemMetrics(size == ICON_BIG ? SM_CXICON : SM_CXSMICON),
      GetSystemMetrics(size == ICON_BIG ? SM_CYICON : SM_CYSMICON), 0));
#endif
  [_first screenDidAppear];
  _timer = [NSTimer scheduledTimerWithTimeInterval: 1 target: self selector: @selector(tick:)
                                          userInfo: nil repeats: YES];
  /* An open panel or menu mustn't keep the vault from locking. */
  for (NSString *mode in @[NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode])
    [[NSRunLoop currentRunLoop] addTimer: _timer forMode: mode];
  [self readyForClicks];
}

/* GNUstep's X11 part does this at the first click. It handles events while it
   waits for an answer, so a quick click's release goes in front of its press.
   A field then waits for a release that has gone, and nothing typed shows. */
- (void) readyForClicks
{
#ifndef _WIN32
  id<VTClicks> server = GSCurrentServer();

  if ([server respondsToSelector: @selector(initializeMouse)])
    [server initializeMouse];
#endif
}

- (void) openedWith: (NSString *)file
{
  if (![_vault isUnlocked])
    return;
  [_main show];
  if (file != nil)
    [_main performSelector: @selector(bringInFile:) withObject: file afterDelay: 0.1];
}

- (void) tick: (NSTimer *)t
{
  [_vault tick];
  [_main secondPassed];
}

/* Text that is copied from a field can be a password, so it goes the same way
 * as one and leaves the clipboard after 30 seconds. With no text selected,
 * Copy means the entry's password. */
- (IBAction) copyText: (id)sender
{
  NSText *t = (NSText *)[_window firstResponder];

  if (![_vault isUnlocked])
    return;
  if ([t isKindOfClass: [NSText class]] && [t selectedRange].length > 0)
    [_main copyWords: [[t string] substringWithRange: [t selectedRange]]];
  else
    [_main copyMain: sender];
}

- (IBAction) pasteText: (id)sender
{
  if (![_main pastesCode])
    [NSApp sendAction: @selector(paste:) to: nil from: sender];
}

- (IBAction) cutText: (id)sender
{
  NSText *t = (NSText *)[_window firstResponder];

  if (![_vault isUnlocked] || ![t isKindOfClass: [NSText class]] || ![t isEditable]
      || [t selectedRange].length == 0)
    return;
  if ([_main copyWords: [[t string] substringWithRange: [t selectedRange]]])
    [t delete: sender];
}

- (IBAction) lock: (id)sender
{
  [_main commitEdit];
  [_vault lock];
}

/* GNUstep keeps the last 16 pieces of text that it drew. Each new one takes the
 * place of one that's rarely used, and makes all others count for less. So after
 * this many new ones, the chance that an old one is left is about nothing. */
static void
forgetDrawnText(void)
{
  NSDictionary *look = @{NSFontAttributeName: [NSFont systemFontOfSize: 12]};

  for (int i = 0; i < 2000; i++)
    @autoreleasepool
      {
        /* Long, and not only in ASCII: a short one leaves the end of what was
           there before it. */
        (void)[[NSString stringWithFormat: i % 2 ? @"%0100d" : @"%0100d…", i] sizeWithAttributes: look];
      }
}

- (void) bundleLoaded: (NSNotification *)n
{
  VTWipeEverywhere();
}

- (void) vaultLocked: (NSNotification *)n
{
  VTWipeEverywhere();
  [_first show];
  [self forgetTyped];
}

- (void) forgetTyped
{
  forgetDrawnText();
  /* What the toolkit put aside to release goes with the next event, and nobody
     may touch a locked computer for hours. */
  [self nextEvent];
  for (NSNumber *n in @[@0.3, @1, @2])
    [self performSelector: @selector(nextEvent) withObject: nil afterDelay: [n doubleValue]];
}

- (void) nextEvent
{
  [NSApp postEvent: [NSEvent otherEventWithType: NSApplicationDefined location: NSZeroPoint modifierFlags: 0
                                      timestamp: 0 windowNumber: 0 context: nil subtype: 0 data1: 0 data2: 0]
           atStart: NO];
}

- (BOOL) validateMenuItem: (NSMenuItem *)item
{
  SEL a = [item action];

  return (a != @selector(lock:) && a != @selector(copyText:) && a != @selector(cutText:))
    || [_vault isUnlocked];
}

#ifndef _WIN32
/* Only after GNUstep has put its own there. */
- (void) hearEndings
{
  struct sigaction a = { .sa_handler = toldToEnd, .sa_flags = SA_RESTART };

  if (pipe(endings) != 0)
    return;
  /* Not for the programs that we start. */
  fcntl(endings[0], F_SETFD, FD_CLOEXEC);
  fcntl(endings[1], F_SETFD, FD_CLOEXEC);
  [NSThread detachNewThreadSelector: @selector(waitForEnding) toTarget: self withObject: nil];
  sigaction(SIGTERM, &a, NULL);
  sigaction(SIGINT, &a, NULL);
}

- (void) waitForEnding
{
  char c;

  while (read(endings[0], &c, 1) < 0 && errno == EINTR)
    ;
  @autoreleasepool
    {
      [NSApp performSelectorOnMainThread: @selector(terminate:) withObject: nil waitUntilDone: NO
                                   modes: @[NSDefaultRunLoopMode, @"NSModalPanelRunLoopMode", @"NSEventTrackingRunLoopMode"]];
    }
  /* What's written is written whole, so ending like this loses nothing more
     than being killed would. */
  sleep(10);
  _exit(1);
}
#endif

- (BOOL) applicationShouldTerminateAfterLastWindowClosed: (NSApplication *)a
{
  return YES;
}

- (void) applicationWillTerminate: (NSNotification *)n
{
  [_timer invalidate];
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  [_vault lock];
}

@end

/* How large the desktop wants everything: its display scale and its text size.
 * Desktops put both in this X setting, for 96 dots per inch at normal size. */
static double
desktopScale(void)
{
#ifdef _WIN32
  HDC screen;
  double scale;

  /* Or Windows enlarges a picture of our window, and it's blurred. */
  SetProcessDPIAware();
  screen = GetDC(NULL);
  scale = GetDeviceCaps(screen, LOGPIXELSX) / 96.0;
  ReleaseDC(NULL, screen);
  return scale >= 1 && scale <= 4 ? scale : 1;
#else
  Display *d = XOpenDisplay(NULL);
  const char *dpi = d ? XGetDefault(d, "Xft", "dpi") : NULL;
  double scale = dpi ? atof(dpi) / 96 : 1;

  if (d)
    XCloseDisplay(d);
  return scale >= 1 && scale <= 4 ? scale : 1;
#endif
}

/* Whether the desktop is set to high contrast. Cromatica reads its own setting
 * once, so a change shows at Vault's next start. */
static BOOL
highContrast(void)
{
#ifdef _WIN32
  HIGHCONTRASTW h = { .cbSize = sizeof h };

  return SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof h, &h, 0) && (h.dwFlags & HCF_HIGHCONTRASTON) != 0;
#else
  /* Not with the libraries in our AppImage, which aren't for other programs.
   * And only the system's own gsettings: PATH can name the current folder. */
  FILE *f = popen("unset LD_LIBRARY_PATH LD_PRELOAD; PATH=/usr/local/bin:/usr/bin:/bin exec gsettings get"
                  " org.gnome.desktop.a11y.interface high-contrast 2>/dev/null", "r");
  char said[16] = "";

  if (f == NULL)
    return NO;
  if (fgets(said, sizeof said, f) == NULL)
    said[0] = 0;
  pclose(f);
  return strncmp(said, "true", 4) == 0;
#endif
}

int
main(int argc, const char **argv)
{
  /* A program we write to may be gone already. That is an error, not our end. */
#ifndef _WIN32
  if (argc > 1 && strcmp(argv[1], "--file-window") == 0)
    @autoreleasepool { VTOnlyOurParts(); return VTFileWindow([[NSProcessInfo processInfo] arguments]); }
  signal(SIGPIPE, SIG_IGN);
#endif
  VKProtectProcess();
  VTWipeEverywhere();
  @autoreleasepool
    {
      VTStayAlone();
      VTOnlyOurParts();
      VTOwnClipboard();
      VTDrawOnce();
      static VTApp *app;

      /* Unless someone chose another theme for all their apps. */
      [[NSUserDefaults standardUserDefaults] registerDefaults: @{
#ifdef _WIN32
        /* A menu bar in the window. GNUstep's own is a panel beside it. */
        @"NSMenuInterfaceStyle": @"NSWindows95InterfaceStyle",
        /* GNUstep takes the left Ctrl for a Mac's Command there. */
        @"GSFirstControlKey": @"Control_L",
#endif
        @"GSTheme": @"Cromatica", @"CromaticaContrast": highContrast() ? @"high" : @"normal",
        @"GSScaleFactor": [NSString stringWithFormat: @"%g", desktopScale()]
      }];
      [NSApplication sharedApplication];
      app = [[VTApp alloc] init];
      [NSApp setDelegate: app];
      return NSApplicationMain(argc, argv);
    }
}
