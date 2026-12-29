/* look PID WORD...: how often each word is in the memory that another program
 * can write to, as UTF-8 or UTF-16. An app in the iPhone simulator is an
 * ordinary program on the Mac, so this looks at it from outside and leaves
 * nothing in it. It needs root. look.py runs it. */
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { piece = 1 << 20, longest = 512 };

/* Apple's test library runs inside the app too. It writes what's on the screen
 * as lines like: Button, 0x1182cda40, label: 'Mail' <AX element pid: 758, elementOrHash.elementID: 44.7>.
 * or, in a longer list, like: Button, identifier: 'field-5', label: 'Site', value: mail.example,
 * Such a line around a word means that the test left it, and not the app. Often
 * only a part of the line is left, so what counts is what's right beside the
 * word, with nothing but readable characters in between.
 *
 * It also has the app send it everything on the screen as an archive. Those have
 * names like AXSNSNumber5002 all through them, which nothing of Vault's has.
 * alone.sh looks at the app without that library, to show that this lets off
 * nothing of Vault's own. */
static int
has(const unsigned char *b, size_t from, size_t to, const char *mark)
{
  size_t len = strlen(mark);

  for (; from + len <= to; from++)
    if (memcmp(b + from, mark, len) == 0)
      return 1;
  return 0;
}

static int
readable(unsigned char c)
{
  return c >= 32 && c < 127;
}

/* The word is at at..end in b, which has got bytes. */
static int
from_the_test(const unsigned char *b, size_t at, size_t end, size_t got)
{
  size_t from = at, to = end;

  if (has(b, at > 200 ? at - 200 : 0, at + 300 < got ? at + 300 : got, "<AX element pid: ")
      || has(b, at > 200 ? at - 200 : 0, at + 300 < got ? at + 300 : got, "SNSNumber"))
    return 1;
  while (from > 0 && at - from < 200 && readable(b[from - 1]))
    from--;
  while (to < got && to - end < 200 && readable(b[to]))
    to++;
  return has(b, from, at, "label: '") || has(b, from, at, "value: ")
         || has(b, from, at, "identifier: '") || has(b, end, to, "' <AX ");
}

int
main(int argc, char **argv)
{
  static unsigned char buffer[piece];
  mach_vm_address_t a = 0;
  mach_vm_size_t size;
  unsigned long total = 0, unread = 0;
  int found[64] = { 0 }, tests = 0;
  task_t task;
  kern_return_t e;

  if (argc < 3 || argc > 64)
    return 2;
  if ((e = task_for_pid(mach_task_self(), atoi(argv[1]), &task)) != KERN_SUCCESS)
    {
      fprintf(stderr, "can't look at %s: %s\n", argv[1], mach_error_string(e));
      return 1;
    }
  task_suspend(task);
  for (;; a += size)
    {
      vm_region_submap_info_data_64_t info;
      mach_msg_type_number_t n = VM_REGION_SUBMAP_INFO_COUNT_64;
      natural_t depth = 99;

      if (mach_vm_region_recurse(task, &a, &size, &depth, (vm_region_recurse_info_t)&info, &n) != KERN_SUCCESS)
        break;
      if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) != (VM_PROT_READ | VM_PROT_WRITE))
        continue;
      /* Pieces overlap by the longest word, so none is cut in two. */
      for (mach_vm_address_t p = a; p < a + size; p += piece - longest)
        {
          mach_vm_size_t want = a + size - p < piece ? a + size - p : piece, got = 0;
          int last = a + size - p <= piece;

          if (mach_vm_read_overwrite(task, p, want, (mach_vm_address_t)buffer, &got) != KERN_SUCCESS)
            {
              unread += want;
              if (last)
                break;
              continue;
            }
          total += got;
          for (size_t j = 0; j < (last ? got : piece - longest); j++)
            for (int i = 2; i < argc; i++)
              {
                size_t len;

                if (buffer[j] != (unsigned char)argv[i][0])
                  continue;
                len = strlen(argv[i]);
                for (size_t wide = 1; wide <= 2; wide++)
                  {
                    size_t k = 0;

                    if (j + len * wide > got)
                      continue;
                    while (k < len && buffer[j + k * wide] == (unsigned char)argv[i][k]
                           && (wide == 1 || buffer[j + k * 2 + 1] == 0))
                      k++;
                    if (k < len)
                      continue;
                    if (wide == 1 && from_the_test(buffer, j, j + len, got))
                      {
                        tests++;
                        continue;
                      }
                    found[i]++;
                    printf("AT 0x%llx word %d %s region kind %u: ", (unsigned long long)(p + j), i - 2,
                           wide == 2 ? "16 bits" : "8 bits", info.user_tag);
                    /* What's around it tells whose it is. */
                    for (size_t c = j > 200 ? j - 200 : 0; c < j + 300 && c < got; c++)
                      putchar(buffer[c] >= 32 && buffer[c] < 127 ? buffer[c] : '.');
                    putchar('\n');
                  }
              }
          if (last)
            break;
        }
    }
  task_resume(task);
  for (int i = 2; i < argc; i++)
    printf("COUNT %d %d\n", i - 2, found[i]);
  printf("READ %lu MB, not readable %lu MB, %d more in what the test wrote\n", total >> 20, unread >> 20, tests);
  return 0;
}
