/* The toolkit keeps text in ordinary memory and leaves it there when it's done
 * with it. So this program wipes all memory that it gives back: names, sites and
 * passwords that were on the screen aren't in it once the vault is locked.
 *
 * glibc lets a program bring its own `free` and `realloc`, and keeps its own
 * under other names. Everything loaded into the program then uses these. */
#define _GNU_SOURCE
void VTWipeEverywhere(void);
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

void
VTWipeEverywhere(void)
{
}

#elif defined(_WIN32)
/* On Windows each library calls the C library's and the system's functions
 * through a table of its own, so a program can't bring its own for all of them.
 * Instead, this puts ours into the tables of what comes with the app. Windows'
 * own libraries stay as they are. */
#include <windows.h>
#include <psapi.h>
#include <malloc.h>
#include <string.h>

typedef void (*Free)(void *);
typedef void *(*Realloc)(void *, size_t);
typedef BOOL (WINAPI *Drop)(HANDLE, DWORD, void *);
typedef void *(WINAPI *Resize)(HANDLE, DWORD, void *, SIZE_T);
static Free theirFree, theirAlignedFree;
static Realloc theirRealloc;
static Drop theirDrop;
static Resize theirResize;

static void
ourFree(void *p)
{
  if (p != NULL)
    SecureZeroMemory(p, _msize(p));
  theirFree(p);
}

/* The Objective-C runtime gives back every object this way. The C library keeps
 * the piece that it really took just before the aligned one. */
static void
ourAlignedFree(void *p)
{
  if (p != NULL)
    {
      char *whole = ((void **)((size_t)p & ~(sizeof(void *) - 1)))[-1];
      size_t n = _msize(whole), before = (size_t)((char *)p - whole);

      if (n != (size_t)-1 && n > before)
        SecureZeroMemory(p, n - before);
    }
  theirAlignedFree(p);
}

static void *
ourRealloc(void *p, size_t n)
{
  size_t had;
  void *q;

  if (p == NULL || n == 0)
    {
      if (p != NULL)
        SecureZeroMemory(p, _msize(p));
      return theirRealloc(p, n);
    }
  had = _msize(p);
  if (n <= had && n >= had / 2)
    return p;
  q = theirRealloc(NULL, n);
  if (q == NULL)
    return NULL;
  memcpy(q, p, had < n ? had : n);
  ourFree(p);
  return q;
}

/* Rust's memory comes from the system's heap, without the C library. */
static BOOL WINAPI
ourDrop(HANDLE heap, DWORD flags, void *p)
{
  if (p != NULL)
    {
      SIZE_T n = HeapSize(heap, flags & HEAP_NO_SERIALIZE, p);

      if (n != (SIZE_T)-1)
        SecureZeroMemory(p, n);
    }
  return theirDrop(heap, flags, p);
}

static void * WINAPI
ourResize(HANDLE heap, DWORD flags, void *p, SIZE_T n)
{
  SIZE_T had;
  void *q;

  if (p == NULL || (flags & ~(DWORD)(HEAP_ZERO_MEMORY | HEAP_NO_SERIALIZE)) != 0)
    return theirResize(heap, flags, p, n);
  had = HeapSize(heap, flags & HEAP_NO_SERIALIZE, p);
  if (had == (SIZE_T)-1)
    return theirResize(heap, flags, p, n);
  q = HeapAlloc(heap, flags, n);
  if (q == NULL)
    return NULL;
  memcpy(q, p, had < n ? had : n);
  ourDrop(heap, flags & HEAP_NO_SERIALIZE, p);
  return q;
}

static void
change(void **slot)
{
  void *ours = *slot == (void *)theirFree ? (void *)ourFree : *slot == (void *)theirRealloc ? (void *)ourRealloc
    : *slot == (void *)theirAlignedFree ? (void *)ourAlignedFree
    : *slot == (void *)theirDrop ? (void *)ourDrop : *slot == (void *)theirResize ? (void *)ourResize : NULL;
  DWORD was;

  if (ours == NULL || !VirtualProtect(slot, sizeof *slot, PAGE_READWRITE, &was))
    return;
  InterlockedExchangePointer(slot, ours);
  VirtualProtect(slot, sizeof *slot, was, &was);
}

/* Again after a library was loaded: those done already have none left to change. */
void
VTWipeEverywhere(void)
{
  HMODULE all[1024], c = GetModuleHandleW(L"ucrtbase.dll"), k = GetModuleHandleW(L"kernel32.dll");
  wchar_t windows[MAX_PATH], path[MAX_PATH];
  DWORD size = 0;
  UINT n = GetWindowsDirectoryW(windows, MAX_PATH);

  if (c == NULL || k == NULL || n == 0 || n >= MAX_PATH)
    return;
  if (theirFree == NULL)
    {
      theirAlignedFree = (Free)(void *)GetProcAddress(c, "_aligned_free");
      theirRealloc = (Realloc)(void *)GetProcAddress(c, "realloc");
      theirDrop = (Drop)(void *)GetProcAddress(k, "HeapFree");
      theirResize = (Resize)(void *)GetProcAddress(k, "HeapReAlloc");
      theirFree = (Free)(void *)GetProcAddress(c, "free");
    }
  if (theirFree == NULL || theirAlignedFree == NULL || theirRealloc == NULL || theirDrop == NULL || theirResize == NULL
      || !EnumProcessModules(GetCurrentProcess(), all, sizeof all, &size))
    return;
  for (DWORD i = 0; i < size / sizeof *all && i < 1024; i++)
    {
      char *base = (char *)all[i];
      IMAGE_NT_HEADERS *head = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
      IMAGE_DATA_DIRECTORY d = head->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
      DWORD len = GetModuleFileNameW(all[i], path, MAX_PATH);

      if (d.VirtualAddress == 0 || len == 0 || len >= MAX_PATH || _wcsnicmp(path, windows, n) == 0)
        continue;
      for (IMAGE_IMPORT_DESCRIPTOR *from = (IMAGE_IMPORT_DESCRIPTOR *)(base + d.VirtualAddress); from->Name != 0; from++)
        for (void **slot = (void **)(base + from->FirstThunk); *slot != NULL; slot++)
          change(slot);
    }
}

#else
void
VTWipeEverywhere(void)
{
}
#endif
