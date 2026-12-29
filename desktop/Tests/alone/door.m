// Another program of the same person, which tries to get at Vault's objects.
//   door knock NAME    calls the app that registered as NAME, and walks to its entries
//   door vend NAME     hands out an object, like an app without VTStayAlone
//   door alone NAME    the same after VTStayAlone: calls must fail
//   door call NAME     calls that object
//   door window x      is an ordinary app for a moment
#import <AppKit/AppKit.h>
#import "VTAlone.h"

@protocol Anything
- (id) delegate;
- (id) rows;
- (id) title;
- (id) objectAtIndex: (NSUInteger)i;
- (NSUInteger) count;
@end

@interface Thing : NSObject
@end

@implementation Thing
- (NSUInteger) count { return 4711; }
@end

int
main(int argc, char **argv)
{
  @autoreleasepool
    {
      NSString *how = argc > 2 ? [NSString stringWithUTF8String: argv[1]] : @"", *name = argc > 2 ? [NSString stringWithUTF8String: argv[2]] : @"";
      NSConnection *c;
      id<Anything> there;

      if ([how isEqual: @"window"])
        {
          [NSApplication sharedApplication];
          return 0;
        }
      if ([how isEqual: @"alone"] && [NSApplication class] != Nil)     /* so that AppKit is there */
        VTStayAlone();
      if ([how isEqual: @"vend"] || [how isEqual: @"alone"])
        {
          Thing *t = [[Thing alloc] init];

          c = [[NSConnection alloc] init];
          [c setRootObject: t];
          if (![c registerName: name])
            return 3;
          [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 10]];
          return 0;
        }
      c = [NSConnection connectionWithRegisteredName: name host: nil];
      if (c == nil)
        {
          printf("nobody\n");
          return 2;
        }
      [c setReplyTimeout: 5];
      [c setRequestTimeout: 5];
      @try
        {
          there = (id<Anything>)[c rootProxy];
          if (there == nil)
            {
              printf("refused\n");
              return 1;
            }
          if ([how isEqual: @"call"])
            printf("called %lu\n", (unsigned long)[there count]);
          else
            {
              id<Anything> rows = [[(id)[there delegate] valueForKey: @"vault"] rows];

              for (NSUInteger i = 0; i < [rows count]; i++)
                printf("read %s\n", [[[rows objectAtIndex: i] title] UTF8String]);
            }
        }
      @catch (NSException *e)
        {
          printf("refused\n");
          return 1;
        }
    }
  return 0;
}
