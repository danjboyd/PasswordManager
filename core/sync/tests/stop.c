/* Ends the server just before its Nth message, to the database or a client,
 * counting from when it gets SIGUSR2. Loaded with LD_PRELOAD. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

static atomic_int armed;
static atomic_long left;

static void arm(int s) { (void)s; atomic_store(&armed, 1); }

__attribute__((constructor)) static void start(void)
{
  const char *n = getenv("STOP_AT");

  atomic_store(&left, n ? atol(n) : 0);
  signal(SIGUSR2, arm);
}

ssize_t send(int fd, const void *b, size_t n, int flags)
{
  static ssize_t (*real)(int, const void *, size_t, int);

  if (real == NULL)
    *(void **)&real = dlsym(RTLD_NEXT, "send");
  if (atomic_load(&armed) && atomic_fetch_sub(&left, 1) == 1)
    _exit(99);
  return real(fd, b, n, flags);
}
