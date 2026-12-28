// No other program gets to talk to Vault's objects.
//
// GNUstep apps announce themselves under their name, and any program of the
// same person may then call their methods: from the app to its delegate, and
// from there to an open vault. They also share a helper for notifications
// (gdnc). If that hangs, so does every app that asks it something. Vault needs
// neither, so it has neither.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "VTAlone.h"

static void
nothing(id self, SEL s)
{
}

static NSString *const CLIPBOARD = @"GNUstepGSPasteboardServer";

static BOOL
hasClipboard(void)
{
  return [[NSPortNameServer systemDefaultPortNameServer] portForName: CLIPBOARD] != nil;
}

/* GNUstep waits up to 5 seconds until its clipboard helper (gpbs) says through
 * gdnc that it's there. Vault looks for itself. */
static void
observe(id self, SEL s, id who, SEL what, NSString *name, id object)
{
  __block int left = 250;

  if (![name isEqual: @"GSStartup-GPBS"])
    return;
  [NSTimer scheduledTimerWithTimeInterval: 0.02 repeats: YES block: ^(NSTimer *t) {
    BOOL there = hasClipboard();

    if (there)
      [who performSelectorOnMainThread: what withObject: nil waitUntilDone: YES];
    if (there || --left == 0)
      [t invalidate];
  }];
}

/* Someone at the other end of a connection wants to call one of our objects.
 * The clipboard's helper never has to: what Vault hands over is complete. */
static void
hangUp(id self, SEL s, id __attribute__((ns_consumed)) call)
{
  [(NSConnection *)self invalidate];
}

IMP
VTReplace(NSString *name, SEL s, IMP with)
{
  Class c = NSClassFromString(name);
  Method m = class_getInstanceMethod(c, s);

  if (m == NULL)
    {
      /* A GNUstep we don't know. Better no Vault than an open one. */
      fprintf(stderr, "Vault can't close itself to other programs here (%s)\n", sel_getName(s));
      exit(1);
    }
  IMP old = method_getImplementation(m);

  class_replaceMethod(c, s, with, method_getTypeEncoding(m));
  return old;
}

void
VTStayAlone(void)
{
  VTReplace(@"GSServicesManager", @selector(registerAsServiceProvider), (IMP)(void *)nothing);
  VTReplace(@"NSDistributedNotificationCenter", NSSelectorFromString(@"_connect"), (IMP)(void *)nothing);
  VTReplace(@"NSDistributedNotificationCenter", @selector(addObserver:selector:name:object:), (IMP)(void *)observe);
  for (NSString *call in @[@"_service_forwardForProxy:", @"_service_typeForSelector:", @"_service_rootObject:"])
    VTReplace(@"NSConnection", NSSelectorFromString(call), (IMP)(void *)hangUp);
}
