// Part of a program, for alone.sh: it leaves a mark if something loads it.
#import <Foundation/Foundation.h>
#include <stdio.h>

@interface VaultTestPart : NSObject
@end

@implementation VaultTestPart
+ (void) load
{
  FILE *f = fopen(MARK, "a");

  if (f != NULL)
    fclose(f);
}
@end
