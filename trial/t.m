/* Which way of asking for freed memory reaches all of it? One way per run. */
#define __STDC_WANT_LIB_EXT1__ 1
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <string.h>
#include <pthread.h>
#include <sys/resource.h>
#if __has_builtin(__builtin_tmo_get_type_descriptor)
#define ID(T) __builtin_tmo_get_type_descriptor(T)
#define TYPED 1
#else
#define ID(T) 0ULL
#define TYPED 0
#endif
struct mixed { id o; long n; char *p; double d; };
struct plain { long n; double d; };
struct more0 { void *p[1]; long n; id o; };
struct more1 { void *p[2]; long n; id o; };
struct more2 { void *p[3]; long n; id o; };
struct more3 { void *p[4]; long n; id o; };
struct more4 { void *p[5]; long n; id o; };
struct more5 { void *p[6]; long n; id o; };
struct more6 { void *p[7]; long n; id o; };
struct more7 { void *p[8]; long n; id o; };
struct more8 { void *p[9]; long n; id o; };
struct more9 { void *p[10]; long n; id o; };
struct more10 { void *p[11]; long n; id o; };
struct more11 { void *p[12]; long n; id o; };
struct more12 { void *p[13]; long n; id o; };
struct more13 { void *p[14]; long n; id o; };
static unsigned long long kinds[] = { 0, ID(unichar), ID(void *), ID(struct mixed), ID(struct plain), 0, 0, ID(struct more0), ID(struct more1), ID(struct more2), ID(struct more3), ID(struct more4), ID(struct more5), ID(struct more6), ID(struct more7), ID(struct more8), ID(struct more9), ID(struct more10), ID(struct more11), ID(struct more12), ID(struct more13), 0, 0, 0 };
/* 5 and 6: as Foundation's data and text ask for theirs. */
static void *ask(size_t size, size_t kind) {
  if (kind == 21) kind = 1; else if (kind > 21) kind -= 17;
  if (kind == 5) return CFAllocatorAllocate(kCFAllocatorDefault, (CFIndex)size, 0);
  if (kind == 6) return calloc(1, size);
  return kind == 0 ? malloc(size) : malloc_type_malloc(size, kinds[kind]);
}
/* The mark is never whole in this program's own memory. */
enum { mark = 12, places = 2 };
static unichar key(int kind, int i) { return (unichar)(0x5a00 + kind * 16 + i) ^ 0x3333; }
static void put(unichar *t, int kind) { for (int i = 0; i < mark; i++) t[i] = key(kind + (pthread_main_np() ? 0 : 8), i) ^ 0x3333; }
enum { plants = 8 };
static const char *const names[plants] = { "calloc", "data", "pointers", "mixed", "NSData", "NSString", "small", "long" };
static void plant(int kind) {
  if (kind == 6) {   /* 64 bytes to 1 kB */
    void *b[240];
    for (size_t i = 0; i < 240; i++) { b[i] = ask(64 + i * 4, 1 + i % 4); put((unichar *)((char *)b[i] + 24), kind); }
    for (size_t i = 0; i < 240; i++) free(b[i]);
    return;
  }
  if (kind == 7) {   /* 33 to 250 kB */
    void *b[60];
    for (size_t i = 0; i < 60; i++) { b[i] = ask(33000 + i * 3700, 1 + i % 4); for (size_t at = 256; at + 64 < 33000; at += 8192) put((unichar *)((char *)b[i] + at), kind); }
    for (size_t i = 0; i < 60; i++) free(b[i]);
    return;
  }
  void *b[300];
  for (size_t i = 0; i < 300; i++) {
    size_t size = 1100 + i * 107;
    if (kind < 4) {
      static const size_t which[] = { 0, 1, 2, 3 };
      b[i] = kind == 0 ? calloc(1, size) : ask(size, which[kind]);
      put((unichar *)((char *)b[i] + 256), kind);
    } else {
      NSMutableData *d = [NSMutableData dataWithLength: size];
      put((unichar *)((char *)[d mutableBytes] + 256), kind);
      if (kind == 5) {
        NSMutableString *s = [NSMutableString string];
        [s appendString: [[NSString alloc] initWithCharacters: [d bytes] length: size / 2]];
        memset_s([d mutableBytes], size, 0, size);
        b[i] = (void *)CFBridgingRetain(s);
      } else b[i] = (void *)CFBridgingRetain(d);
    }
  }
  for (size_t i = 0; i < 300; i++) { if (kind < 4) free(b[i]); else CFRelease(b[i]); }
}
static unsigned char window[1 << 20];
static void count(const char *when) {
  int left[plants * places] = { 0 }, tags[256] = { 0 };
  mach_vm_address_t a = 0; mach_vm_size_t n = 0; natural_t depth = 0; long read = 0;
  for (;; a += n) {
    vm_region_submap_info_data_64_t i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), (vm_address_t *)&a, (vm_size_t *)&n, &depth, (vm_region_recurse_info_t)&i, &c)) break;
    if (i.is_submap) { depth++; n = 0; continue; }
    if (!(i.protection & VM_PROT_READ) || !(i.protection & VM_PROT_WRITE)) continue;
    for (mach_vm_size_t o = 0; o < n; o += sizeof window - 64) {
      vm_size_t got = 0; vm_size_t want = MIN((mach_vm_size_t)sizeof window, n - o);
      if (a + o < (uintptr_t)window + sizeof window && a + o + want > (uintptr_t)window) continue;
      if (vm_read_overwrite(mach_task_self(), a + o, want, (vm_address_t)window, &got)) continue;
      read += got;
      for (size_t j = 0; j + mark * 2 <= got && j < sizeof window - 64; j += 2)
        for (int k = 0; k < plants * places; k++) {
          int m = 0; while (m < mark && *(unichar *)(void *)(window + j + 2 * m) == (key(k, m) ^ 0x3333)) m++;
          if (m == mark) { left[k]++; tags[i.user_tag & 255]++; }
        }
    }
  }
  memset(window, 0, sizeof window);
  printf("  %-7s", when); int all = 0;
  for (int k = 0; k < plants; k++) { printf(" %s %d+%d", names[k], left[k], left[k + plants]); all += left[k] + left[k + plants]; }
  for (int k = 0; k < 256; k++) if (tags[k]) printf(" [tag %d: %d]", k, tags[k]);
  printf(" | all %d, read %ld MB\n", all, read >> 20); fflush(stdout);
}
static BOOL dirty(const void *b, size_t n) {
  const unsigned long *w = b; for (size_t i = 2; i < n / sizeof *w; i++) if (w[i]) return YES; return NO;
}
static BOOL dirty(const void *b, size_t n);
/* way 4: every kind, to 32 kB. 6: to 256 kB. 7: that, given back after each size. 8: 7 twice. 9: 7 with fewer kinds. */
static void wipe(int way) {
  static const size_t steps[] = { 262144, 229376, 196608, 163840, 131072, 114688, 98304, 81920, 65536, 57344, 49152, 40960,
    32768, 28672, 24576, 20480, 16384, 14336, 12288, 10240, 8192, 7168, 6144, 5120, 4096,
    3584, 3072, 2560, 2048, 1792, 1536, 1280, 1024, 896, 768, 640, 512, 448, 384, 320, 256, 192, 128, 96, 64 };
  size_t ns = sizeof steps / sizeof *steps, nk = way == 6 ? 5 : way > 17 ? 24 : 7;
  size_t threads = (size_t)MAX(2, [NSProcessInfo processInfo].activeProcessorCount) * (way == 17 || way == 18 || way == 20 ? 1 : way == 22 ? 3 : 2);
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  void ***held = calloc(threads, sizeof *held);
  void (^one)(size_t, size_t, size_t) = ^(size_t t, size_t kind, size_t i) {
    size_t clean = 0, got = 0, enough = way == 22 ? (steps[i] > 32768 ? 2 : 12) : way < 14 || way > 15 ? (steps[i] > 32768 ? 3 : 24) : steps[i] > 32768 ? 1 : steps[i] > 4096 ? 6 : 16;
    while (clean < enough && got < ((size_t)2 << 20)) {
      void **b = ask(steps[i], kind); if (b == NULL) break;
      clean = kind != 6 && kind != 23 && dirty(b, steps[i]) ? 0 : clean + 1; got += steps[i];
      memset_s(b, steps[i], 0, steps[i]); *b = held[t]; held[t] = b;
    }
  };
  void (^back)(size_t) = ^(size_t t) { while (held[t]) { void **n = *held[t]; *held[t] = NULL; free(held[t]); held[t] = n; } };
  if (way == 6 || way == 10) {
    dispatch_apply(threads, q, ^(size_t t) { for (size_t k = 0; k < nk; k++) for (size_t i = 0; i < ns; i++) one(t, k, i); });
    dispatch_apply(threads, q, back);
  } else if (way == 21 || way == 22) for (size_t k = 0; k < nk; k++) {
    static const size_t ends[] = { 3, 6, 12, 15, 19, 25, 45 };
    for (size_t g = 0, from = 0; g < 7; from = ends[g++]) {
      size_t a = from, z = ends[g];
      dispatch_apply(threads, q, ^(size_t t) { for (size_t i = a; i < z; i++) one(t, k, i); });
      dispatch_apply(threads, q, back);
    }
  } else if (way >= 16 && way < 19) for (size_t k = 0; k < nk; k++) {
    /* From the largest: 12 sizes above 32 kB together, 4 and 4 below, then the rest. */
    static const size_t ends[] = { 12, 16, 20, 25, 45 };
    for (size_t g = 0, from = 0; g < 5; from = ends[g++]) {
      size_t a = from, z = MIN(ends[g], ns);
      dispatch_apply(threads, q, ^(size_t t) { for (size_t i = a; i < z; i++) one(t, k, i); });
      dispatch_apply(threads, q, back);
    }
  } else if (way >= 13) for (int again = 0; again < (way == 15 ? 2 : 1); again++) for (size_t k = 0; k < nk; k++) {
    dispatch_apply(threads, q, ^(size_t t) { for (size_t i = 0; i < ns; i++) one(t, k, i); });
    dispatch_apply(threads, q, back);
  } else for (int again = 0; again < (way == 12 ? 2 : 1); again++)
    for (size_t k = 0; k < nk; k++) for (size_t i = 0; i < ns; i++) {
      dispatch_apply(threads, q, ^(size_t t) { one(t, k, i); });
      dispatch_apply(threads, q, back);
    }
  free(held);
}
int main(int argc, char **argv) {
  int way = argc > 1 ? atoi(argv[1]) : 0;
  @autoreleasepool {
    dispatch_apply(3, dispatch_get_global_queue(0, 0), ^(size_t t) { (void)t; @autoreleasepool { for (int k = 0; k < plants; k++) plant(k); } });
    for (int k = 0; k < plants; k++) @autoreleasepool { plant(k); }
  }
  printf("way %d, typed %d\n", way, (int)[NSProcessInfo processInfo].activeProcessorCount); count("before");
  struct rusage u; getrusage(RUSAGE_SELF, &u); long was = u.ru_maxrss;
  CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
  if (way == 5) malloc_zone_pressure_relief(NULL, 0); else if (way) wipe(way);
  t = CFAbsoluteTimeGetCurrent() - t; getrusage(RUSAGE_SELF, &u);
  count("after"); printf("  %.0f ms, %ld MB more\n", t * 1000, (u.ru_maxrss - was) >> 20);
  return 0;
}
