/* On Linux, both come over D-Bus: sleep and sessions from systemd-logind, and
   the screen lock from the desktop. libdbus is loaded when it's there, so the
   app runs without it too. Anyone who can forge these signals can only lock
   the vault. */
#import "VTWatch.h"
#import "VTBus.h"
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { WAIT = 5000 };

static const VTBus *bus;

static const char *const logind = "org.freedesktop.login1";
static const char *const manager = "org.freedesktop.login1.Manager";
static const char *const session = "org.freedesktop.login1.Session";
static const char *const managerPath = "/org/freedesktop/login1";

/* What the desktops call their screen lock. They all send the same signal. */
static const char *const savers[] = {
  "org.freedesktop.ScreenSaver", "org.gnome.ScreenSaver", "org.cinnamon.ScreenSaver",
  "org.mate.ScreenSaver", "org.xfce.ScreenSaver"
};

static BOOL
isRunning(DBusConnection *c, const char *name)
{
  DBusMessage *m = bus->message_new_method_call("org.freedesktop.DBus", "/org/freedesktop/DBus",
    "org.freedesktop.DBus", "NameHasOwner"), *r;
  uint32_t yes = 0;

  if (m == NULL)
    return NO;
  bus->message_append_args(m, 's', &name, 0);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r == NULL)
    return NO;
  if (!bus->message_get_args(r, NULL, 'b', &yes, 0))
    yes = 0;
  bus->message_unref(r);
  return yes != 0;
}

/* The path of our session, or nil. */
static NSString *
pathFrom(DBusConnection *c, const char *method, int type, const void *arg)
{
  DBusMessage *m = bus->message_new_method_call(logind, managerPath, manager, method), *r;
  const char *p = NULL;
  NSString *path = nil;

  if (m == NULL)
    return nil;
  bus->message_append_args(m, type, arg, 0);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r == NULL)
    return nil;
  if (bus->message_get_args(r, NULL, 'o', &p, 0) && p != NULL)
    path = @(p);
  bus->message_unref(r);
  return path;
}

/* An app started by the desktop may be outside its session, so ask for the
   user's screen last. */
static NSString *
display(DBusConnection *c)
{
  DBusMessage *m = bus->message_new_method_call(logind, "/org/freedesktop/login1/user/self",
    "org.freedesktop.DBus.Properties", "Get"), *r;
  const char *i = "org.freedesktop.login1.User", *p = "Display", *path = NULL;
  DBusMessageIter a, b, d;
  NSString *s = nil;

  if (m == NULL)
    return nil;
  bus->message_append_args(m, 's', &i, 's', &p, 0);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r == NULL)
    return nil;
  if (bus->message_iter_init(r, &a) && bus->message_iter_get_arg_type(&a) == 'v')
    {
      bus->message_iter_recurse(&a, &b);
      if (bus->message_iter_get_arg_type(&b) == 'r')
        {
          bus->message_iter_recurse(&b, &d);
          if (bus->message_iter_next(&d) && bus->message_iter_get_arg_type(&d) == 'o')
            bus->message_iter_get_basic(&d, &path);
        }
    }
  if (path != NULL && path[0] == '/' && path[1] != '\0')
    s = @(path);
  bus->message_unref(r);
  return s;
}

static NSString *
sessionPath(DBusConnection *c)
{
  const char *id = getenv("XDG_SESSION_ID");
  uint32_t pid = (uint32_t)getpid();
  NSString *s = nil;

  if (id != NULL)
    s = pathFrom(c, "GetSession", 's', &id);
  return s ?: pathFrom(c, "GetSessionByPID", 'u', &pid) ?: display(c);
}

/* Sleep waits for us, for a few seconds, while this is open. */
static int
holdSleep(DBusConnection *c)
{
  DBusMessage *m = bus->message_new_method_call(logind, managerPath, manager, "Inhibit"), *r;
  const char *what = "sleep", *who = "Vault", *why = "Locks your passwords first", *mode = "delay";
  int fd = -1;

  if (m == NULL)
    return -1;
  bus->message_append_args(m, 's', &what, 's', &who, 's', &why, 's', &mode, 0);
  r = bus->connection_send_with_reply_and_block(c, m, WAIT, NULL);
  bus->message_unref(m);
  if (r != NULL)
    {
      if (!bus->message_get_args(r, NULL, 'h', &fd, 0))
        fd = -1;
      bus->message_unref(r);
    }
  return fd;
}

/* PropertiesChanged: is the session off the screen, or locked? */
static BOOL
saysAway(DBusMessage *m)
{
  DBusMessageIter a, list, pair, value;

  if (!bus->message_iter_init(m, &a) || !bus->message_iter_next(&a)
      || bus->message_iter_get_arg_type(&a) != 'a')
    return NO;
  for (bus->message_iter_recurse(&a, &list); bus->message_iter_get_arg_type(&list) == 'e';
       bus->message_iter_next(&list))
    {
      const char *name = "";
      uint32_t on = 0;

      bus->message_iter_recurse(&list, &pair);
      if (bus->message_iter_get_arg_type(&pair) != 's')
        continue;
      bus->message_iter_get_basic(&pair, &name);
      if (!bus->message_iter_next(&pair) || bus->message_iter_get_arg_type(&pair) != 'v')
        continue;
      bus->message_iter_recurse(&pair, &value);
      if (bus->message_iter_get_arg_type(&value) != 'b')
        continue;
      bus->message_iter_get_basic(&value, &on);
      if ((strcmp(name, "Active") == 0 && !on) || (strcmp(name, "LockedHint") == 0 && on))
        return YES;
    }
  return NO;
}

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
      /* It must lock while a menu or a panel is open, too. */
      _modes = @[NSDefaultRunLoopMode, @"NSModalPanelRunLoopMode", @"NSEventTrackingRunLoopMode"];
      if ((bus = VTLoadBus()) != NULL)
        {
          [NSThread detachNewThreadSelector: @selector(watchSystem) toTarget: self withObject: nil];
          [NSThread detachNewThreadSelector: @selector(watchDesktop) toTarget: self withObject: nil];
        }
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

- (void) hears: (BOOL *)what now: (BOOL)yes
{
  @synchronized (self)
    {
      *what = yes;
    }
}

- (void) callAway { _away(); }

- (void) goneAway
{
  [self performSelectorOnMainThread: @selector(callAway) withObject: nil waitUntilDone: YES
                              modes: _modes];
}

- (void) watchSystem
{
  @autoreleasepool
    {
      DBusConnection *c = VTConnect(SystemBus);
      NSString *mine;
      int hold;

      if (c == NULL)
        return;
      mine = sessionPath(c);
      bus->bus_add_match(c, "type='signal',sender='org.freedesktop.login1',"
        "interface='org.freedesktop.login1.Manager',member='PrepareForSleep'", NULL);
      if (mine != nil)
        {
          bus->bus_add_match(c, [[NSString stringWithFormat: @"type='signal',"
            @"sender='org.freedesktop.login1',path='%@',interface='%s',member='Lock'",
            mine, session] UTF8String], NULL);
          bus->bus_add_match(c, [[NSString stringWithFormat: @"type='signal',"
            @"sender='org.freedesktop.login1',path='%@',"
            @"interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
            mine] UTF8String], NULL);
        }
      bus->connection_flush(c);
      hold = holdSleep(c);
      [self hears: &_sleep now: hold >= 0];
      while (bus->connection_read_write(c, -1))
        @autoreleasepool
          {
            DBusMessage *m;

            while ((m = bus->connection_pop_message(c)) != NULL)
              {
                uint32_t on = 0;

                if (bus->message_is_signal(m, manager, "PrepareForSleep")
                    && bus->message_get_args(m, NULL, 'b', &on, 0))
                  {
                    if (on)
                      [self goneAway];
                    if (hold >= 0)
                      close(hold);
                    hold = on ? -1 : holdSleep(c);
                    if (!on)
                      [self hears: &_sleep now: hold >= 0];
                  }
                else if (bus->message_is_signal(m, session, "Lock")
                         || (bus->message_is_signal(m, "org.freedesktop.DBus.Properties",
                                                    "PropertiesChanged") && saysAway(m)))
                  [self goneAway];
                bus->message_unref(m);
              }
          }
      [self hears: &_sleep now: NO];
    }
}

- (void) watchDesktop
{
  @autoreleasepool
    {
      DBusConnection *c = VTConnect(SessionBus);

      if (c == NULL)
        return;
      for (size_t i = 0; i < sizeof savers / sizeof *savers; i++)
        bus->bus_add_match(c, [[NSString stringWithFormat:
          @"type='signal',interface='%s',member='ActiveChanged'", savers[i]] UTF8String], NULL);
      bus->connection_flush(c);
      /* Not every desktop has one of these, and only they always say so. */
      for (size_t i = 0; i < sizeof savers / sizeof *savers; i++)
        if (isRunning(c, savers[i]))
          [self hears: &_lock now: YES];
      while (bus->connection_read_write(c, -1))
        @autoreleasepool
          {
            DBusMessage *m;

            while ((m = bus->connection_pop_message(c)) != NULL)
              {
                const char *member = bus->message_get_member(m);
                uint32_t on = 0;

                if (member != NULL && strcmp(member, "ActiveChanged") == 0
                    && bus->message_get_args(m, NULL, 'b', &on, 0) && on)
                  [self goneAway];
                bus->message_unref(m);
              }
          }
      [self hears: &_lock now: NO];
    }
}

@end
