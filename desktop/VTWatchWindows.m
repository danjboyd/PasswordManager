/* The same as VTWatch.m, asking Windows. */
#import "VTWatch.h"
#import <GNUstepBase/NSThread+GNUstepBase.h>
#include <stdatomic.h>
#include <windows.h>
#include <powrprof.h>
#include <wtsapi32.h>

/* From Microsoft's powrprof.h and winuser.h. MinGW's lack them. */
#ifndef DEVICE_NOTIFY_CALLBACK
#define DEVICE_NOTIFY_CALLBACK 2
typedef ULONG CALLBACK DEVICE_NOTIFY_CALLBACK_ROUTINE(PVOID, ULONG, PVOID);
typedef struct {
  DEVICE_NOTIFY_CALLBACK_ROUTINE *Callback;
  PVOID Context;
} DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS;
#endif

@implementation VTWatch
{
  void (^_away)(void);
  NSArray *_modes;
  BOOL _sleep, _lock;
}

- (instancetype) initWithAway: (void (^)(void))away
{
  if ((self = [super init]) != nil)
    {
      _away = [away copy];
      theOne = self;
      /* It must lock while a menu or a panel is open, too. */
      _modes = @[NSDefaultRunLoopMode, @"NSModalPanelRunLoopMode", @"NSEventTrackingRunLoopMode"];
      [NSThread detachNewThreadSelector: @selector(watch) toTarget: self withObject: nil];
    }
  return self;
}

- (NSArray *) notices
{
  NSMutableArray *a = [NSMutableArray array];

  @synchronized (self)
    {
      if (_sleep)
        [a addObject: @"the computer sleeps"];
      if (_lock)
        [a addObject: @"the screen locks"];
    }
  return a;
}

static atomic_bool waits, busy;
static __weak VTWatch *theOne;

/* Once for each time, whoever gets to it first. */
- (void) callAway
{
  if (atomic_exchange(&waits, false))
    {
      _away();
      atomic_store(&busy, false);
    }
}

void
VTWatchCatchUp(void)
{
  [theOne callAway];
}

- (void) goneAway
{
  atomic_store(&busy, true);
  atomic_store(&waits, true);
  [self performSelectorOnMainThread: @selector(callAway) withObject: nil waitUntilDone: NO
                              modes: _modes];
  /* Windows should go on only when the vault is locked. But never wait for good:
     while Windows' own file window is open, the timer there does it, and what's
     asked for here comes only after that window. */
  for (int i = 0; i < 400 && atomic_load(&busy); i++)
    Sleep(5);
}

/* Windows waits about two seconds for this before it sleeps. */
static ULONG CALLBACK
power(PVOID me, ULONG what, PVOID more)
{
  (void)more;
  if (what == PBT_APMSUSPEND)
    {
      BOOL ours = GSRegisterCurrentThread();

      @autoreleasepool
        {
          [(__bridge VTWatch *)me goneAway];
        }
      if (ours)
        GSUnregisterCurrentThread();
    }
  return 0;
}

/* A screen lock, or someone else taking the screen. */
static LRESULT CALLBACK
hears(HWND w, UINT message, WPARAM what, LPARAM more)
{
  if (message == WM_WTSSESSION_CHANGE
      && (what == WTS_SESSION_LOCK || what == WTS_CONSOLE_DISCONNECT || what == WTS_REMOTE_DISCONNECT))
    @autoreleasepool
      {
        [(__bridge VTWatch *)(void *)GetWindowLongPtrW(w, GWLP_USERDATA) goneAway];
      }
  return DefWindowProcW(w, message, what, more);
}

- (void) watch
{
  @autoreleasepool
    {
      WNDCLASSW kind = { .lpfnWndProc = hears, .hInstance = GetModuleHandleW(NULL),
                         .lpszClassName = L"VaultWatch" };
      DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS calls = { power, (__bridge PVOID)self };
      HPOWERNOTIFY handle = NULL;
      HWND w;
      MSG m;

      RegisterClassW(&kind);
      w = CreateWindowExW(0, kind.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL,
                          kind.hInstance, NULL);
      if (w != NULL)
        SetWindowLongPtrW(w, GWLP_USERDATA, (LONG_PTR)(__bridge void *)self);
      @synchronized (self)
        {
          _sleep = PowerRegisterSuspendResumeNotification(DEVICE_NOTIFY_CALLBACK, &calls, &handle) == 0;
          _lock = w != NULL && WTSRegisterSessionNotification(w, NOTIFY_FOR_THIS_SESSION);
        }
      /* For as long as the app runs, so `calls` and the window stay. */
      while (GetMessageW(&m, NULL, 0, 0) > 0)
        DispatchMessageW(&m);
    }
}

@end
