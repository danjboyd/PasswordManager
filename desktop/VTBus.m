#import "VTBus.h"
#include <dlfcn.h>
#include <stdlib.h>

static VTBus dbus;

static BOOL
load(void)
{
  static const struct { void **to; const char *name; } all[] = {
#define F(n) { (void **)&dbus.n, "dbus_" #n }
    F(threads_init_default), F(bus_get_private), F(bus_add_match),
    F(connection_set_exit_on_disconnect), F(connection_read_write), F(connection_pop_message),
    F(connection_send_with_reply_and_block), F(connection_flush), F(message_new_method_call),
    F(message_append_args), F(message_get_args), F(message_is_signal), F(message_get_member),
    F(message_unref), F(message_iter_init), F(message_iter_next),
    F(message_iter_get_arg_type), F(message_iter_get_basic), F(message_iter_recurse),
    F(bus_get_unique_name), F(message_get_path), F(message_get_sender), F(connection_send), F(connection_close),
    F(connection_unref), F(message_iter_init_append), F(message_iter_append_basic),
    F(message_iter_open_container), F(message_iter_close_container)
#undef F
  };
  void *lib = dlopen("libdbus-1.so.3", RTLD_NOW | RTLD_LOCAL);

  if (lib == NULL)
    return NO;
  for (size_t i = 0; i < sizeof all / sizeof *all; i++)
    if ((*all[i].to = dlsym(lib, all[i].name)) == NULL)
      return NO;
  return dbus.threads_init_default() != 0;
}

const VTBus *
VTLoadBus(void)
{
  static dispatch_once_t once;
  static BOOL there;

  dispatch_once(&once, ^{ there = load(); });
  return there ? &dbus : NULL;
}

DBusConnection *
VTConnect(int bus)
{
  DBusConnection *c;

  if (VTLoadBus() == NULL)
    return NULL;
  /* It would start a new bus of its own, which nobody uses. */
  if (bus == SessionBus && getenv("DBUS_SESSION_BUS_ADDRESS") == NULL)
    return NULL;
  c = dbus.bus_get_private(bus, NULL);
  if (c != NULL)
    dbus.connection_set_exit_on_disconnect(c, 0);
  return c;
}
