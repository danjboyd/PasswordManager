/* The toolkit keeps text in ordinary memory and leaves it there when it's done
 * with it. So this program wipes all memory that it gives back: names, sites and
 * passwords that were on the screen aren't in it once the vault is locked.
 *
 * glibc lets a program bring its own `free` and `realloc`, and keeps its own
 * under other names. Everything loaded into the program then uses these. */
#define _GNU_SOURCE
#include <stdlib.h>   /* says whether this is glibc */
#if defined(__GLIBC__)
#include <dlfcn.h>
#include <malloc.h>
#include <string.h>

void *__libc_malloc(size_t);
void __libc_free(void *);
void *__libc_realloc(void *, size_t);

/* Someone may have put another allocator in place of glibc's, for the whole
 * computer or with LD_PRELOAD. Its memory is its own business. */
static int
isTheirs(void)
{
  void *(*volatile used)(size_t) = malloc;

  return used != __libc_malloc;
}

static void *
their(const char *name)
{
  static __thread int asking;
  void *f;

  /* Finding it may need memory too. */
  if (asking)
    return NULL;
  asking = 1;
  f = dlsym(RTLD_NEXT, name);
  asking = 0;
  return f;
}

void
free(void *p)
{
  if (p == NULL)
    return;
  if (isTheirs())
    {
      static void (*f)(void *);

      if (f == NULL)
        f = (void (*)(void *))their("free");
      if (f != NULL)
        f(p);
      return;
    }
  /* A piece with this bit goes back to the system whole. */
  if ((((size_t *)p)[-1] & 2) == 0)
    explicit_bzero(p, malloc_usable_size(p));
  __libc_free(p);
}

void *
realloc(void *p, size_t n)
{
  size_t had;
  void *q;

  if (isTheirs())
    {
      static void *(*f)(void *, size_t);

      if (f == NULL)
        f = (void *(*)(void *, size_t))their("realloc");
      return f != NULL ? f(p, n) : NULL;
    }
  if (p == NULL)
    return malloc(n);
  if (n == 0)
    {
      free(p);
      return NULL;
    }
  if ((((size_t *)p)[-1] & 2) != 0)
    return __libc_realloc(p, n);
  had = malloc_usable_size(p);
  /* As glibc does, give back what's far too much. */
  if (n <= had && n >= had / 2)
    return p;
  q = malloc(n);
  if (q == NULL)
    return NULL;
  memcpy(q, p, had < n ? had : n);
  free(p);
  return q;
}
#endif
