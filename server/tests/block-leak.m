/* Which ways of passing a block leak on ARM; DECISIONS.md, "A leak on ARM", has
   the results. Build it with ARC and -O2 and run it there: each line should say 0.
   On x86 all of them do. */
#include <stdio.h>
#include <stdlib.h>
#include <malloc.h>
#import <Foundation/Foundation.h>

static void use(id x) { __asm__ volatile("" : : "r"(x) : "memory"); }

/* 1: the callee only calls it. */
__attribute__((noinline)) static int calls(int (^b)(void)) { return b(); }
/* 2: the callee calls it in @try, as a transaction does. */
__attribute__((noinline)) static int tries(int (^b)(void))
{
  int r = 0;
  @try { r = b(); } @catch (NSException *e) { r = -1; }
  return r;
}
/* 3: the callee keeps it in a local over other calls. */
__attribute__((noinline)) static int holds(int (^b)(void))
{
  int (^c)(void) = b;
  use(c);
  b = nil;
  use(b);
  return c();
}
/* 4: the callee's own inner block takes it. */
__attribute__((noinline)) static int wraps(int (^b)(void))
{
  int (^c)(void) = ^{ return b() + 1; };
  return calls(c);
}
@interface T : NSObject
- (int) take: (int (^)(void))b;
- (int) sort: (NSArray *)a;
@end
@implementation T
- (int) take: (int (^)(void))b { int r = b(); use(self); return r + b(); }
- (int) sort: (NSArray *)a
{
  __block int n = 0;
  [a enumerateObjectsUsingBlock: ^(id o, NSUInteger i, BOOL *stop) { n += (int)i; use(o); }];
  return n;
}
@end

int main(void)
{
  @autoreleasepool {
    T *t = [T new];
    NSArray *a = @[@"a", @"b"];
    const char *names[] = { "calls", "tries", "holds", "wraps", "method", "foundation", "copied first" };
    for (int way = 0; way < 7; way++)
      {
        size_t before = 0;
        for (int i = 0; i < 20100; i++)
          @autoreleasepool {
            if (i == 100)
              before = mallinfo2().uordblks;
            NSMutableData *d = [NSMutableData dataWithLength: 1000];
            int (^b)(void);
            switch (way)
              {
                case 0: { calls(^{ return (int)[d length]; }); break; }
                case 1: { tries(^{ return (int)[d length]; }); break; }
                case 2: { holds(^{ return (int)[d length]; }); break; }
                case 3: { wraps(^{ return (int)[d length]; }); break; }
                case 4: { [t take: ^{ return (int)[d length]; }]; break; }
                case 5: { [t sort: a]; break; }
                case 6: { b = [^{ return (int)[d length]; } copy]; tries(b); break; }
              }
          }
        printf("%-14s %8.0f bytes kept each time\n", names[way],
               (double)((long)mallinfo2().uordblks - (long)before) / 20000);
      }
  }
  return 0;
}
