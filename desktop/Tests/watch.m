/* Prints a line each time VTWatch says the person is away. For watch.py. */
#import "VTWatch.h"
#include <stdio.h>

int
main(void)
{
  @autoreleasepool
    {
      VTWatch *w = [[VTWatch alloc] initWithAway: ^{ puts("away"); }];

      setvbuf(stdout, NULL, _IOLBF, 0);
      [NSTimer scheduledTimerWithTimeInterval: 1000 target: [NSObject class]
                                     selector: @selector(description) userInfo: nil repeats: YES];
      for (int i = 0; i < 50 && [[w notices] count] < 2; i++)
        [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.1]];
      printf("notices %s\n", [[[w notices] componentsJoinedByString: @", "] UTF8String]);
      [[NSRunLoop currentRunLoop] run];
    }
  return 0;
}
