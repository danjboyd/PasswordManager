/* Vault for the Mac. VaultKit does the work; this puts it in Apple's window. */
#import <AppKit/AppKit.h>
#import "VMApp.h"
#include <signal.h>

int
main(int argc, const char **argv)
{
  signal(SIGPIPE, SIG_IGN);
  VKProtectProcess();
  @autoreleasepool
    {
      static VMApp *app;

      [NSApplication sharedApplication];
      app = [VMApp new];
      [NSApp setDelegate: app];
      return NSApplicationMain(argc, argv);
    }
}
