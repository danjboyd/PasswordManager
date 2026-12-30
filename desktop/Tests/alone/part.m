// Part of a program, for alone.sh: it leaves a mark if something loads it.
// Two of them in one program need two names: the second of a name is ignored.
#import <Foundation/Foundation.h>
#include <stdio.h>
#ifndef PART
#define PART VaultTestPart
#endif

@interface PART : NSObject
@end

@implementation PART
+ (void) load
{
  FILE *f = fopen(MARK, "a");

  if (f != NULL)
    fclose(f);
}
@end
