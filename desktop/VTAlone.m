// No other program gets to talk to Vault's objects.
//
// GNUstep apps announce themselves under their name, and any program of the
// same person may then call their methods: from the app to its delegate, and
// from there to an open vault. They also share a helper for notifications
// (gdnc). If that hangs, so does every app that asks it something. Vault needs
// neither, so it has neither.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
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

/* ---- Only parts that belong to the installation ---- */

/* Bundles are loaded only from the installation or the system. */
static NSArray *trusted;
static BOOL (*loadBundle)(id, SEL);

/* Without links, and with / at the end. */
static NSString *
whole(NSString *path)
{
#ifdef _WIN32
  wchar_t *w = _wfullpath(NULL, (const wchar_t *)[path cStringUsingEncoding: NSUnicodeStringEncoding], 0);
  NSString *s = w ? [NSString stringWithCharacters: (const unichar *)w length: wcslen(w)] : nil;

  free(w);
  s = [[s stringByReplacingOccurrencesOfString: @"\\" withString: @"/"] lowercaseString];
#else
  char *c = realpath([path fileSystemRepresentation], NULL);
  NSString *s = c ? [[NSFileManager defaultManager] stringWithFileSystemRepresentation: c length: strlen(c)] : nil;

  free(c);
#endif
  if (s == nil)
    return nil;
  return [s hasSuffix: @"/"] ? s : [s stringByAppendingString: @"/"];
}

static BOOL
isOurs(NSString *path)
{
  NSString *p = whole(path);

  if (p != nil)
    for (NSString *t in trusted)
      if ([p hasPrefix: t])
        return YES;
  return NO;
}

static BOOL
loadOurs(id self, SEL s)
{
  if (isOurs([self bundlePath]))
    return loadBundle(self, s);
  NSLog(@"Vault doesn’t load %@, because it isn’t part of its installation.", [self bundlePath]);
  return NO;
}

/* The theme with this name or path, from where only the installation writes. */
static NSString *
themeAt(NSString *name)
{
  NSFileManager *files = [NSFileManager defaultManager];

  if ([name length] == 0 || [name isEqual: @"GNUstep"])
    return name;                                /* none, or the one it has built in */
  if ([name isAbsolutePath])
    return isOurs(name) ? name : nil;
  if (![[name pathExtension] isEqual: @"theme"])
    name = [name stringByAppendingPathExtension: @"theme"];
  for (NSString *t in trusted)
    for (NSString *in in @[@"Themes", @"Resources/Themes", @"Resources"])
      {
        NSString *path = [[t stringByAppendingPathComponent: in] stringByAppendingPathComponent: name];

        if ([files fileExistsAtPath: path])
          return path;
      }
  return nil;
}

void
VTOnlyOurParts(void)
{
  NSUserDefaults *all = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *said = [([all volatileDomainForName: NSArgumentDomain] ?: @{}) mutableCopy];
  NSMutableArray *a = [NSMutableArray array];
  NSArray *places = [NSSearchPathForDirectoriesInDomains(NSAllLibrariesDirectory, NSSystemDomainMask | NSLocalDomainMask, YES)
    arrayByAddingObject: [[NSBundle mainBundle] bundlePath]];
  NSString *theme = [said objectForKey: @"GSTheme"];

  /* Whoever starts Vault says so on its command line, and could as well start
     something else. The tests do. */
  if ([theme isAbsolutePath])
    places = [places arrayByAddingObject: theme];
  for (NSString *p in places)
    if (whole(p) != nil && ![a containsObject: whole(p)])
      [a addObject: whole(p)];
  trusted = a;
  loadBundle = (BOOL (*)(id, SEL))(void *)VTReplace(@"NSBundle", @selector(load), (IMP)(void *)loadOurs);
  [said setObject: @[] forKey: @"GSAppKitUserBundles"];
  if (theme == nil)
    {
      /* Another one that's chosen for all apps is fine, if the system has it. */
      theme = themeAt([all stringForKey: @"GSTheme"]);
      if ([theme length] == 0)
        theme = themeAt(@"Cromatica");
      if (theme != nil)
        [said setObject: theme forKey: @"GSTheme"];
    }
  [all removeVolatileDomainForName: NSArgumentDomain];
  [all setVolatileDomain: said forName: NSArgumentDomain];
}
