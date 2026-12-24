/* vaultserver: the server, and the command that looks after it. */
#import "VSAdmin.h"
#import "VSController.h"
#import "VSNotices.h"
#include <stdio.h>

static ALNPg *database;

static void
addRoutes(ALNApplication *app)
{
  VSNotices *notices = [[VSNotices alloc] initWithDatabase: database];

  [app setEventStreamStore: notices];
  [app setEventStreamBroker: notices];
  [app setEventStreamAuthorizationHook: notices];
  [VSController addRoutesTo: app];
}

int
main(int argc, const char *argv[])
{
  @autoreleasepool
    {
      NSString *command = argc > 1 ? @(argv[1]) : @"serve";
      NSString *where = [[NSProcessInfo processInfo] environment][@"ARLEN_DATABASE_URL"];
      NSError *e = nil;

      if ([@[ @"help", @"--help", @"-h" ] containsObject: command])
        {
          fputs(VSAdminHelp, stdout);
          return 0;
        }
      database = [[ALNPg alloc] initWithConnectionString: [where length] > 0 ? where : @"dbname=vaultserver"
                                          maxConnections: 12 error: &e];
      if (database == nil)
        {
          fprintf(stderr, "vaultserver: the database can't be reached: %s\n",
                  [[e localizedDescription] UTF8String]);
          return 1;
        }
      if (![command isEqual: @"serve"] && ![command hasPrefix: @"--"])
        {
          int status = VSAdminRun(command, database);

          if (status < 0)
            fprintf(stderr, "vaultserver: there is no command called %s. See vaultserver help\n", argv[1]);
          return status < 0 ? 2 : status;
        }
      VSStore *store = [[VSStore alloc] initWithDatabase: database];

      [VSController setStore: store];
      [NSThread detachNewThreadSelector: @selector(sweep) toTarget: store withObject: nil];
      /* Arlen reads its own options, such as --port, after the program's name. */
      if (argc > 1 && [command isEqual: @"serve"])
        {
          argv[1] = argv[0];
          argc--, argv++;
        }
      /* Otherwise Arlen shows its own state to anyone who asks. */
      setenv("ARLEN_ENV", "production", 0);
      return ALNRunAppMain(argc, argv, &addRoutes);
    }
}
