/* Preloaded into a program: when FILE.go appears, look for planted words in all
 * of this program's memory and write what was found to FILE.out. The words come
 * turned (each byte xor 0x55, in hex), so that looking doesn’t plant them.
 * Words that are only known later are read from FILE.words, in place of them. With
 * SCAN_WHO=1 it also says which objects hold what was found. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/uio.h>
#define MOST 16
static unsigned char w[MOST][128]; static size_t len[MOST]; static int n;
static char base[400];
static unsigned char *buf;
#define PIECE (1<<20)
#include <dlfcn.h>
#include <malloc.h>
static void **classes; static unsigned nclasses; static const char *(*cname)(void*);
static int cmp(const void *a, const void *b){ uintptr_t x=*(uintptr_t*)a,y=*(uintptr_t*)b; return x<y?-1:x>y; }
static unsigned long hits[64]; static int nhits;
/* The object that this address is in: the nearest class pointer before it. */
static unsigned long object(unsigned long a, const char **name)
{
  for (unsigned long p = a & ~7ul, i = 0; i < 1500; i++, p -= 8) {
    void *v; struct iovec l = { &v, 8 }, r = { (void *)p, 8 };
    if (process_vm_readv(getpid(), &l, 1, &r, 1, 0) != 8) break;
    if (v && bsearch(&v, classes, nclasses, 8, cmp)) { *name = cname(v); return p; }
  }
  *name = "?"; return 0;
}
static void who(FILE *out, unsigned long a, int depth, int span)
{
  char line[600]; FILE *m;
  if (depth > (getenv("SCAN_DEPTH") ? atoi(getenv("SCAN_DEPTH")) : 3)) return;
  m = fopen("/proc/self/maps", "r"); int shown = 0;
  while (fgets(line, sizeof line, m) && shown < 6) {
    unsigned long x, y; char perm[8]; sscanf(line, "%lx-%lx %7s", &x, &y, perm);
    if (perm[0] != 'r' || perm[1] != 'w' || ((uintptr_t)buf >= x && (uintptr_t)buf < y)) continue;
    unsigned long *b = malloc(65536);
    for (unsigned long p = x; p < y && shown < 6; p += 65536) {
      struct iovec l = { b, y - p < 65536 ? y - p : 65536 }, r = { (void *)p, l.iov_len };
      ssize_t got = process_vm_readv(getpid(), &l, 1, &r, 1, 0);
      for (ssize_t i = 0; i < got / 8 && shown < 6; i++) if (b[i] <= a && b[i] + span >= a && b[i] && p + i*8 != (unsigned long)b) {
        const char *n; unsigned long at = p + i * 8, o = object(at, &n);
        if (at >= (unsigned long)b && at < (unsigned long)b + 65536) continue;
        fprintf(out, "%*s<- %s+%ld (%lx)\n", depth * 3, "", n, at - o, o); shown++;
        if (o) who(out, o, depth + 1, 0);
      }
    }
    free(b);
  }
  fclose(m);
}
static void look(FILE *out)
{
  FILE *m = fopen("/proc/self/maps", "r"); char line[600]; unsigned long total = 0;
  if (!m) { fprintf(out, "no maps\n"); return; }
  while (fgets(line, sizeof line, m)) {
    unsigned long a, b; char perm[8], name[400] = "";
    sscanf(line, "%lx-%lx %7s %*s %*s %*s %399[^\n]", &a, &b, perm, name);
    if (perm[0] != 'r' || strstr(name, "[v")) continue;
    if ((uintptr_t)buf >= a && (uintptr_t)buf < b) continue;
    for (unsigned long p = a; p < b; p += PIECE - 512) {
      struct iovec l = { buf, b - p < PIECE ? b - p : PIECE }, r = { (void *)p, l.iov_len };
      ssize_t got = process_vm_readv(getpid(), &l, 1, &r, 1, 0);
      if (got <= 0) break;
      total += got;
      for (int i = 0; i < n; i++) for (int wide = 1; wide <= 2; wide++) {
        size_t L = len[i] * wide;
        for (ssize_t j = 0; j + (ssize_t)L <= got; j++) {
          size_t k = 0;
          if ((buf[j] ^ 0x55) != w[i][0]) continue;
          while (k < len[i] && (buf[j + k*wide] ^ 0x55) == w[i][k] && (wide == 1 || buf[j+k*2+1] == 0)) k++;
          if (k == len[i] && (j < PIECE-512 || got < PIECE)) {
            fprintf(out, "word %d %s at %lx in %s:", i, wide == 2 ? "utf16" : "utf8", p + j, name[0] ? name : "anon");
            if (nhits < 64) hits[nhits++] = p + j;
            for (long q = j - 24; q < j; q++) fprintf(out, " %02x", q >= 0 ? buf[q] : 0);
            fputc('\n', out);
          }
        }
      }
      if (b - p <= PIECE) break;
    }
  }
  if (getenv("SCAN_WHO")) {
    void **(*list)(unsigned *) = dlsym(RTLD_DEFAULT, "objc_copyClassList"); cname = dlsym(RTLD_DEFAULT, "class_getName");
    classes = list(&nclasses); qsort(classes, nclasses, 8, cmp);
    for (int i = 0; i < nhits; i++) { const char *c; unsigned long o = object(hits[i], &c); char t[60] = ""; strncpy(t, (char *)hits[i], 40); 
      fprintf(out, "%lx “%s” %s+%ld\n", hits[i], t, c, hits[i] - o); who(out, hits[i] - o < 40 ? o : hits[i], 1, hits[i] - o < 40 ? 0 : 16); }
  }
  nhits = 0;
  fprintf(out, "looked at %lu MB:\n", total >> 20); fclose(m);
}
static void words(const char *e)
{
  for (n = 0; *e > ' ' && n < MOST; n++) {
    for (len[n] = 0; *e > ' ' && *e != ',' && len[n] < sizeof w[n]; e += 2) sscanf(e, "%2hhx", &w[n][len[n]++]);
    if (*e == ',') e++;
  }
}
static void *run(void *x)
{
  char go[420], o[420], t[420]; snprintf(go, sizeof go, "%s.go", base); snprintf(o, sizeof o, "%s.out", base); snprintf(t, sizeof t, "%s.tmp", base);
  for (;;) { usleep(200000); if (access(go, F_OK) == 0) { unlink(go); snprintf(go, sizeof go, "%s.words", base); FILE *l = fopen(go, "r"); static char line[8192];
    if (l) { if (fgets(line, sizeof line, l)) words(line); fclose(l); } snprintf(go, sizeof go, "%s.go", base); FILE *f = fopen(t, "w"); look(f); fprintf(f, "end\n"); fclose(f); rename(t, o);} }
}
__attribute__((constructor)) static void start(void)
{
  const char *e = getenv("SCAN_WORDS"), *f = getenv("SCAN_FILE"); pthread_t th; char exe[300] = "";
  if (!e || !f) return;
  readlink("/proc/self/exe", exe, sizeof exe - 1);
  if (!strstr(exe, getenv("SCAN_EXE") ?: "Vault")) return;
  snprintf(base, sizeof base, "%s", f);
  words(e);
  buf = aligned_alloc(4096, PIECE);
  pthread_create(&th, NULL, run, NULL);
}
