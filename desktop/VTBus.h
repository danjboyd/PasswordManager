/* libdbus, loaded when it's there, so the app runs without it too. */
#import <Foundation/Foundation.h>

/* From dbus.h, whose interface is frozen. */
typedef struct DBusConnection DBusConnection;
typedef struct DBusMessage DBusMessage;
typedef struct DBusError {
  const char *name, *message;
  unsigned int bits;
  void *padding;
} DBusError;
typedef struct DBusMessageIter {
  void *p1, *p2;
  uint32_t u;
  int i[9];
  void *p3;
  void *spare[2];
} DBusMessageIter;

typedef struct {
  uint32_t (*threads_init_default)(void);
  DBusConnection *(*bus_get_private)(int, DBusError *);
  void (*bus_add_match)(DBusConnection *, const char *, DBusError *);
  void (*connection_set_exit_on_disconnect)(DBusConnection *, uint32_t);
  uint32_t (*connection_read_write)(DBusConnection *, int);
  DBusMessage *(*connection_pop_message)(DBusConnection *);
  DBusMessage *(*connection_send_with_reply_and_block)(DBusConnection *, DBusMessage *, int, DBusError *);
  void (*connection_flush)(DBusConnection *);
  DBusMessage *(*message_new_method_call)(const char *, const char *, const char *, const char *);
  uint32_t (*message_append_args)(DBusMessage *, int, ...);
  uint32_t (*message_get_args)(DBusMessage *, DBusError *, int, ...);
  uint32_t (*message_is_signal)(DBusMessage *, const char *, const char *);
  const char *(*message_get_member)(DBusMessage *);
  void (*message_unref)(DBusMessage *);
  uint32_t (*message_iter_init)(DBusMessage *, DBusMessageIter *);
  uint32_t (*message_iter_next)(DBusMessageIter *);
  int (*message_iter_get_arg_type)(DBusMessageIter *);
  void (*message_iter_get_basic)(DBusMessageIter *, void *);
  void (*message_iter_recurse)(DBusMessageIter *, DBusMessageIter *);
  const char *(*bus_get_unique_name)(DBusConnection *);
  const char *(*message_get_path)(DBusMessage *);
  const char *(*message_get_sender)(DBusMessage *);
  uint32_t (*connection_send)(DBusConnection *, DBusMessage *, uint32_t *);
  void (*connection_close)(DBusConnection *);
  void (*connection_unref)(DBusConnection *);
  void (*message_iter_init_append)(DBusMessage *, DBusMessageIter *);
  uint32_t (*message_iter_append_basic)(DBusMessageIter *, int, const void *);
  uint32_t (*message_iter_open_container)(DBusMessageIter *, int, const char *, DBusMessageIter *);
  uint32_t (*message_iter_close_container)(DBusMessageIter *, DBusMessageIter *);
} VTBus;

enum { SessionBus = 0, SystemBus = 1 };

/* NULL without libdbus. */
const VTBus *VTLoadBus(void);
/* A connection of our own, or NULL. */
DBusConnection *VTConnect(int bus);
