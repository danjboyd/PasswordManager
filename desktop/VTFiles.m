/* On Linux, the file window comes from the desktop, through its portal: GNOME
 * and KDE show their own, with the folders this person knows. Without a portal
 * it's GNUstep's. */
#import "VTWindow.h"
#import "VTBus.h"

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

/* The answer to this request, if it has come. */
static DBusMessage *
answer(DBusConnection *c, NSString *path)
{
  DBusMessage *m;

  while ((m = bus->connection_pop_message(c)) != NULL)
    {
      const char *p = bus->message_get_path(m);

      if (bus->message_is_signal(m, request, "Response") && p != NULL && [@(p) isEqual: path])
        return m;
      bus->message_unref(m);
    }
  return NULL;
}

/* YES if the desktop showed its window. */
static BOOL
ask(NSString *title, NSArray<NSString *> *types, NSString *name, NSString **file)
{
  DBusConnection *c;
  DBusMessage *m, *r;
  DBusMessageIter i, options;
  NSWindow *window = [NSApp mainWindow] ?: [NSApp keyWindow];
  const char *parent, *text = [title UTF8String], *handle = NULL;
  NSString *path = nil;

  if ((bus = VTLoadBus()) == NULL || (c = VTConnect(SessionBus)) == NULL)
    return NO;
  bus->bus_add_match(c, "type='signal',interface='org.freedesktop.portal.Request',member='Response'", NULL);
  m = bus->message_new_method_call(portal, "/org/freedesktop/portal/desktop",
    "org.freedesktop.portal.FileChooser", name == nil ? "OpenFile" : "SaveFile");
  parent = window == nil ? "" : [[NSString stringWithFormat: @"x11:%lx", (unsigned long)[window windowRef]] UTF8String];
  bus->message_iter_init_append(m, &i);
  bus->message_iter_append_basic(&i, 's', &parent);
  bus->message_iter_append_basic(&i, 's', &text);
  bus->message_iter_open_container(&i, 'a', "{sv}", &options);
  if (name == nil)
    addKinds(&options, types);
  else
    {
      addText(&options, "current_name", name);
      addKinds(&options, @[[name pathExtension]]);
    }
  bus->message_iter_close_container(&i, &options);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r != NULL && bus->message_get_args(r, NULL, 'o', &handle, 0) && handle != NULL)
    path = @(handle);
  if (r != NULL)
    bus->message_unref(r);
  m = NULL;
  /* The app goes on meanwhile: it draws, and it locks when it's time. Only
     clicks and keys in our window have to wait. */
  while (path != nil && m == NULL && bus->connection_read_write(c, 0))
    @autoreleasepool
      {
        NSEvent *e;

        m = answer(c, path);
        if (m != NULL)
          break;
        e = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]
                                  inMode: NSModalPanelRunLoopMode dequeue: YES];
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
  if (m != NULL)
    {
      *file = chosen(m);
      bus->message_unref(m);
    }
  bus->connection_close(c);
  bus->connection_unref(c);
  return path != nil;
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

  if (!ask(title, nil, name, &file))
    return VTStockFile(title, nil, name);
  /* The ending we need, unless that's another file they weren't asked about. */
  whole = [file stringByAppendingPathExtension: [name pathExtension]];
  if (file != nil && [[file pathExtension] caseInsensitiveCompare: [name pathExtension]] != NSOrderedSame
      && ![[NSFileManager defaultManager] fileExistsAtPath: whole])
    return whole;
  return file;
}
