/* On Linux, the file window comes from the desktop, through its portal: GNOME
 * and KDE show their own, with the folders this person knows. Without a portal
 * it's GNUstep's.
 *
 * The portal only serves a program it can look into, and we don't let others
 * look into ours. So the app starts itself a second time, to ask for the window
 * and nothing else: that one never opens a vault. */
#import "VTWindow.h"
#import "VTBus.h"
#include <signal.h>
#include <sys/prctl.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>

static const char *const portal = "org.freedesktop.portal.Desktop";
static const char *const request = "org.freedesktop.portal.Request";
/* The desktop may have to start the portal first. */
enum { WAIT = 10000 };

static const VTBus *bus;

static void
add(DBusMessageIter *options, const char *key, const char *signature, void (^value)(DBusMessageIter *))
{
  DBusMessageIter entry, variant;

  bus->message_iter_open_container(options, 'e', NULL, &entry);
  bus->message_iter_append_basic(&entry, 's', &key);
  bus->message_iter_open_container(&entry, 'v', signature, &variant);
  value(&variant);
  bus->message_iter_close_container(&entry, &variant);
  bus->message_iter_close_container(options, &entry);
}

static void
addText(DBusMessageIter *options, const char *key, NSString *text)
{
  add(options, key, "s", ^(DBusMessageIter *v) {
    const char *s = [text UTF8String];

    bus->message_iter_append_basic(v, 's', &s);
  });
}

/* One line for each kind, and all of them together first. Endings can be in
 * capitals, and a pattern sees the difference. */
static void
addKinds(DBusMessageIter *options, NSArray<NSString *> *types)
{
  NSMutableArray *kinds = [NSMutableArray array];

  if ([types count] > 1)
    [kinds addObject: types];
  for (NSString *t in types)
    [kinds addObject: @[t]];
  add(options, "filters", "a(sa(us))", ^(DBusMessageIter *v) {
    DBusMessageIter all;

    bus->message_iter_open_container(v, 'a', "(sa(us))", &all);
    for (NSArray<NSString *> *kind in kinds)
      {
        const char *name = [kind count] > 1 ? "Password files" : [VTKindOfFile(kind[0]) UTF8String];
        DBusMessageIter one, patterns;

        bus->message_iter_open_container(&all, 'r', NULL, &one);
        bus->message_iter_append_basic(&one, 's', &name);
        bus->message_iter_open_container(&one, 'a', "(us)", &patterns);
        for (NSString *t in kind)
          {
            NSMutableString *g = [NSMutableString stringWithString: @"*."];
            const char *glob;
            uint32_t isGlob = 0;
            DBusMessageIter p;

            for (NSUInteger i = 0; i < [t length]; i++)
              {
                NSString *c = [t substringWithRange: NSMakeRange(i, 1)];

                [g appendFormat: @"[%@%@]", c, [c uppercaseString]];
              }
            glob = [g UTF8String];
            bus->message_iter_open_container(&patterns, 'r', NULL, &p);
            bus->message_iter_append_basic(&p, 'u', &isGlob);
            bus->message_iter_append_basic(&p, 's', &glob);
            bus->message_iter_close_container(&patterns, &p);
          }
        bus->message_iter_close_container(&one, &patterns);
        bus->message_iter_close_container(&all, &one);
      }
    bus->message_iter_close_container(v, &all);
  });
}

/* The path of the first file in the answer, or nil. */
static NSString *
chosen(DBusMessage *m)
{
  DBusMessageIter i, options, entry, value, uris;
  uint32_t result = 2;

  if (!bus->message_iter_init(m, &i) || bus->message_iter_get_arg_type(&i) != 'u')
    return nil;
  bus->message_iter_get_basic(&i, &result);
  if (result != 0 || !bus->message_iter_next(&i) || bus->message_iter_get_arg_type(&i) != 'a')
    return nil;
  bus->message_iter_recurse(&i, &options);
  for (; bus->message_iter_get_arg_type(&options) == 'e'; bus->message_iter_next(&options))
    {
      const char *key = "", *uri = NULL;
      NSURL *u;

      bus->message_iter_recurse(&options, &entry);
      if (bus->message_iter_get_arg_type(&entry) != 's')
        continue;
      bus->message_iter_get_basic(&entry, &key);
      if (strcmp(key, "uris") != 0 || !bus->message_iter_next(&entry)
          || bus->message_iter_get_arg_type(&entry) != 'v')
        continue;
      bus->message_iter_recurse(&entry, &value);
      if (bus->message_iter_get_arg_type(&value) != 'a')
        continue;
      bus->message_iter_recurse(&value, &uris);
      if (bus->message_iter_get_arg_type(&uris) != 's')
        continue;
      bus->message_iter_get_basic(&uris, &uri);
      u = [NSURL URLWithString: @(uri)];
      return [u isFileURL] ? [u path] : nil;
    }
  return nil;
}

enum { Chosen = 0, Changed = 1, NoWindow = 2 };

/* The second program: --file-window PARENT TITLE NAME KIND..., where an empty
 * name means a file that's there already. It writes the path. */
int
VTFileWindow(NSArray<NSString *> *a)
{
  DBusConnection *c;
  DBusMessage *m, *r;
  DBusMessageIter i, options;
  NSString *name, *file = nil;
  NSArray *types;
  const char *parent, *title, *sender, *handle = NULL;
  char path[512], from[256];

  if ([a count] < 6 || (bus = VTLoadBus()) == NULL || (c = VTConnect(SessionBus)) == NULL)
    return NoWindow;
  /* It goes when the app does, and the desktop then takes the window away. */
  signal(SIGPIPE, SIG_DFL);
  prctl(PR_SET_PDEATHSIG, SIGTERM);
  parent = [a[2] UTF8String];
  title = [a[3] UTF8String];
  name = a[4];
  types = [a subarrayWithRange: NSMakeRange(5, [a count] - 5)];
  bus->bus_add_match(c, "type='signal',sender='org.freedesktop.portal.Desktop',interface='org.freedesktop.portal.Request',member='Response'", NULL);
  m = bus->message_new_method_call(portal, "/org/freedesktop/portal/desktop",
    "org.freedesktop.portal.FileChooser", [name length] == 0 ? "OpenFile" : "SaveFile");
  bus->message_iter_init_append(m, &i);
  bus->message_iter_append_basic(&i, 's', &parent);
  bus->message_iter_append_basic(&i, 's', &title);
  bus->message_iter_open_container(&i, 'a', "{sv}", &options);
  if ([name length] > 0)
    addText(&options, "current_name", name);
  addKinds(&options, types);
  bus->message_iter_close_container(&i, &options);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r == NULL || !bus->message_get_args(r, NULL, 'o', &handle, 0) || handle == NULL
      || strlen(handle) >= sizeof path)
    return NoWindow;
  /* Only from whoever took the question: others can send the same signal. */
  sender = bus->message_get_sender(r);
  if (sender == NULL || strlen(sender) >= sizeof from)
    return NoWindow;
  strcpy(from, sender);
  strcpy(path, handle);
  bus->message_unref(r);
  for (;;)
    {
      while ((m = bus->connection_pop_message(c)) != NULL)
        {
          const char *p = bus->message_get_path(m);

          sender = bus->message_get_sender(m);
          if (sender != NULL && strcmp(sender, from) == 0 && bus->message_is_signal(m, request, "Response") && p != NULL && strcmp(p, path) == 0)
            {
              file = chosen(m);
              if (file == nil)
                return Changed;
              return printf("%s", [file UTF8String]) > 0 && fflush(stdout) == 0 ? Chosen : Changed;
            }
          bus->message_unref(m);
        }
      if (!bus->connection_read_write(c, -1))
        return Changed;
    }
}

void
VTBelongs(NSWindow *dialog, NSWindow *window)
{
  Display *d = XOpenDisplay(NULL);

  if (d == NULL)
    return;
  if ([dialog windowRef] != NULL && [window windowRef] != NULL)
    XSetTransientForHint(d, (Window)[dialog windowRef], (Window)[window windowRef]);
  XCloseDisplay(d);
}

static int
nothing(Display *d, XErrorEvent *e)
{
  return 0;
}

/* The file window belongs to another program, so the window manager may show it
 * without the keyboard: it doesn't know that somebody here asked for it. We do.
 * YES once it's done. */
static BOOL
handOver(Display *d, Window ours)
{
  Atom clients = XInternAtom(d, "_NET_CLIENT_LIST", False), type;
  int format;
  unsigned long n = 0, left;
  unsigned char *data = NULL;
  Window found = None, of;

  if (XGetWindowProperty(d, DefaultRootWindow(d), clients, 0, 4096, False, XA_WINDOW, &type,
                         &format, &n, &left, &data) != Success || data == NULL)
    return NO;
  for (unsigned long i = 0; i < n && format == 32; i++)
    if (XGetTransientForHint(d, ((Window *)data)[i], &of) && of == ours)
      found = ((Window *)data)[i];
  XFree(data);
  if (found == None)
    return NO;
  XEvent e = {.xclient = {.type = ClientMessage, .window = found, .format = 32,
    .message_type = XInternAtom(d, "_NET_ACTIVE_WINDOW", False), .data.l = {2, CurrentTime, (long)ours}}};
  XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, &e);
  XFlush(d);
  return YES;
}

/* YES if the desktop showed its window. */
static BOOL
ask(NSString *title, NSArray<NSString *> *types, NSString *name, NSString **file)
{
  NSWindow *window = [NSApp mainWindow] ?: [NSApp keyWindow];
  NSString *parent = window == nil ? @""
    : [NSString stringWithFormat: @"x11:%lx", (unsigned long)[window windowRef]];
  NSTask *t = [[NSTask alloc] init];
  NSPipe *out = [NSPipe pipe];
  NSData *d;
  Display *x;
  int (*before)(Display *, XErrorEvent *);

  if (getenv("DBUS_SESSION_BUS_ADDRESS") == NULL)
    return NO;
  [t setLaunchPath: [[NSBundle mainBundle] executablePath]];
  [t setArguments: [@[@"--file-window", parent, title, name ?: @""] arrayByAddingObjectsFromArray: types]];
  [t setStandardInput: [NSFileHandle fileHandleWithNullDevice]];
  [t setStandardOutput: out];
  [t setStandardError: [NSFileHandle fileHandleWithNullDevice]];
  @try { [t launch]; } @catch (NSException *e) { return NO; }
  x = window != nil ? XOpenDisplay(NULL) : NULL;
  /* A window can go while we look at it. */
  before = XSetErrorHandler(nothing);
  /* The app goes on meanwhile: it draws, and it locks when it's time. Only
     clicks and keys in our window have to wait. */
  while ([t isRunning])
    @autoreleasepool
      {
        NSEvent *e = [NSApp nextEventMatchingMask: NSAnyEventMask
                                        untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]
                                           inMode: NSModalPanelRunLoopMode dequeue: YES];

        if (x != NULL && handOver(x, (Window)[window windowRef]))
          {
            XCloseDisplay(x);
            x = NULL;
          }
        switch (e != nil ? [e type] : NSPeriodic)
          {
          case NSLeftMouseDown: case NSLeftMouseUp: case NSRightMouseDown: case NSRightMouseUp:
          case NSOtherMouseDown: case NSOtherMouseUp: case NSScrollWheel:
          case NSKeyDown: case NSKeyUp: case NSPeriodic:
            break;
          default:
            [NSApp sendEvent: e];
          }
      }
  if (x != NULL)
    XCloseDisplay(x);
  XSetErrorHandler(before);
  if ([t terminationStatus] == Chosen)
    {
      d = [[out fileHandleForReading] readDataToEndOfFile];
      *file = [[NSString alloc] initWithData: d encoding: NSUTF8StringEncoding];
      if ([*file length] == 0)
        *file = nil;
    }
  return [t terminationStatus] == Chosen || [t terminationStatus] == Changed;
}

NSString *
VTChooseFile(NSString *title, NSArray<NSString *> *types)
{
  NSString *file = nil;

  return ask(title, types, nil, &file) ? file : VTStockFile(title, types, nil);
}

NSString *
VTChooseNewFile(NSString *title, NSString *name)
{
  NSString *file = nil, *whole;

  if (!ask(title, @[[name pathExtension]], name, &file))
    return VTStockFile(title, nil, name);
  /* The ending we need, unless that's another file they weren't asked about. */
  whole = [file stringByAppendingPathExtension: [name pathExtension]];
  if (file != nil && [[file pathExtension] caseInsensitiveCompare: [name pathExtension]] != NSOrderedSame
      && ![[NSFileManager defaultManager] fileExistsAtPath: whole])
    return whole;
  return file;
}
