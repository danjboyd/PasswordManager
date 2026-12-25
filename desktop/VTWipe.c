/* The toolkit keeps text in ordinary memory and leaves it there when it's done
 * with it. So this program wipes all memory that it gives back: names, sites and
 * passwords that were on the screen aren't in it once the vault is locked.
 *
 * glibc lets a program bring its own `free` and `realloc`, and keeps its own
 * under other names. Everything loaded into the program then uses these. */
#include <stdlib.h>   /* says whether this is glibc */
#if defined(__GLIBC__)
#include <malloc.h>
#include <string.h>

void __libc_free(void *);
void *__libc_realloc(void *, size_t);

void
free(void *p)
{
  /* A piece with this bit goes back to the system whole. */
  if (p != NULL && (((size_t *)p)[-1] & 2) == 0)
    explicit_bzero(p, malloc_usable_size(p));
  __libc_free(p);
}

void *
realloc(void *p, size_t n)
{
  size_t had;
  void *q;

  if (p == NULL || n == 0 || (((size_t *)p)[-1] & 2) != 0)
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
