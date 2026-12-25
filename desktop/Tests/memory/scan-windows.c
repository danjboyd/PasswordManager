/* Look for planted words in another program's memory, on Windows.
 *   scan-windows PROCESS-ID WORDS
 * The words come turned (each byte xor 0x55, in hex), as in scan.c. It prints a
 * line for each find, and which objects hold it. It ends with 1 if there are any. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { most = 16, piece = 1 << 20, keep = 40 };
static unsigned char w[most][128];
static size_t len[most];
static int n;
static HANDLE it;
static unsigned long long hits[keep];
static int nhits;

static int
get(unsigned long long a, void *to, size_t size)
{
  SIZE_T got = 0;

  return ReadProcessMemory(it, (void *)a, to, size, &got) && got == size;
}

/* If an object of a known kind starts here, its class's name. */
static int
class_at(unsigned long long isa, char *name)
{
  unsigned long long at;
  size_t i = 0;

  if (isa < 65536 || (isa & 7) != 0 || !get(isa + 16, &at, 8) || at < 65536 || !get(at, name, 48))
    return 0;
  while (i < 47 && ((name[i] >= 'A' && name[i] <= 'Z') || (name[i] >= 'a' && name[i] <= 'z') || name[i] == '_'
                    || (i > 0 && name[i] >= '0' && name[i] <= '9')))
    i++;
  return name[i] == 0 && i > 3;
}

static unsigned long long
object(unsigned long long a, char *name)
{
  for (unsigned long long p = a & ~7ull, i = 0, v; i < 400 && get(p, &v, 8); i++, p -= 8)
    if (class_at(v, name))
      return p;
  strcpy(name, "?");
  return 0;
}

static unsigned char *buf;

static void
each(void (*see)(unsigned long long at, size_t got, const char *kind, void *x), void *x)
{
  MEMORY_BASIC_INFORMATION m;

  for (unsigned long long a = 0; VirtualQueryEx(it, (void *)a, &m, sizeof m) == sizeof m;
       a = (unsigned long long)m.BaseAddress + m.RegionSize)
    if (m.State == MEM_COMMIT && (m.Protect & (PAGE_GUARD | PAGE_NOACCESS)) == 0)
      for (unsigned long long p = (unsigned long long)m.BaseAddress, end = p + m.RegionSize; p < end; p += piece - 512)
        {
          SIZE_T want = end - p < piece ? end - p : piece, got = 0;

          if (ReadProcessMemory(it, (void *)p, buf, want, &got) && got > 0)
            see(p, got, m.Type == MEM_PRIVATE ? "private" : m.Type == MEM_IMAGE ? "image" : "mapped", x);
          if (end - p <= piece)
            break;
        }
}

static unsigned long long total;

static void
words(unsigned long long at, size_t got, const char *kind, void *x)
{
  (void)x;
  total += got;
  for (int i = 0; i < n; i++)
    for (size_t wide = 1; wide <= 2; wide++)
      for (size_t j = 0; j + len[i] * wide <= got; j++)
        {
          size_t k = 0;

          if ((buf[j] ^ 0x55) != w[i][0])
            continue;
          while (k < len[i] && (buf[j + k * wide] ^ 0x55) == w[i][k] && (wide == 1 || buf[j + k * 2 + 1] == 0))
            k++;
          if (k < len[i] || (j >= piece - 512 && got == piece))
            continue;
          printf("word %d%s, %s, %llx, after", i, wide == 2 ? " in 16 bits" : "", kind, at + j);
          for (size_t b = j < 16 ? 0 : j - 16; b < j; b++)
            printf(" %02x", buf[b]);
          printf("\n");
          if (nhits < keep)
            hits[nhits++] = at + j;
        }
}

struct want { unsigned long long at; int shown, depth; unsigned long long next[4]; };

static void
pointers(unsigned long long at, size_t got, const char *kind, void *x)
{
  struct want *q = x;

  (void)kind;
  for (size_t j = 0; j + 8 <= got && q->shown < 4; j += 8)
    if (*(unsigned long long *)(buf + j) <= q->at && *(unsigned long long *)(buf + j) + 16 >= q->at)
      {
        char name[48];
        unsigned long long o = object(at + j, name);

        printf("%*s<- %s+%llu\n", q->depth * 3, "", name, o != 0 ? at + j - o : 0);
        q->next[q->shown++] = o;
      }
}

static void
holders(unsigned long long at, int depth)
{
  struct want q = { at, 0, depth, { 0 } };

  if (depth > 3 || at == 0)
    return;
  each(pointers, &q);
  for (int i = 0; i < q.shown && i < 2; i++)
    holders(q.next[i], depth + 1);
}

int
main(int argc, char **argv)
{
  if (argc != 3)
    return 2;
  for (const char *p = argv[2]; *p != 0 && n < most; p += *p == ',')
    {
      for (unsigned b; *p != 0 && *p != ',' && len[n] < 128 && sscanf(p, "%2x", &b) == 1; p += 2)
        w[n][len[n]++] = (unsigned char)b;
      n++;
    }
  it = OpenProcess(PROCESS_VM_READ | PROCESS_QUERY_INFORMATION, FALSE, (DWORD)atoi(argv[1]));
  buf = malloc(piece);
  if (it == NULL || buf == NULL)
    {
      printf("can't look at %s: %lu\n", argv[1], GetLastError());
      return 2;
    }
  each(words, NULL);
  printf("looked at %llu MB, found %d\n", total >> 20, nhits);
  for (int i = 0; i < nhits && i < 12; i++)
    {
      char name[48];
      unsigned long long o = object(hits[i], name);

      printf("%llx is in %s+%llu\n", hits[i], name, o != 0 ? hits[i] - o : 0);
      holders(o != 0 && hits[i] - o < 40 ? o : hits[i], 1);
    }
  return nhits > 0;
}
