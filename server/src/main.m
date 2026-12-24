/* vaultserver: the server, and the command that looks after it. */
#import "VSController.h"
#include <stdio.h>
#include <openssl/pem.h>
#include <openssl/x509.h>

static ALNPg *
database(NSError **error)
{
  NSString *where = [[NSProcessInfo processInfo] environment][@"ARLEN_DATABASE_URL"];

  if ([where length] == 0)
    where = @"dbname=vaultserver";
  return [[ALNPg alloc] initWithConnectionString: where maxConnections: 8 error: error];
}

static int
fail(NSString *what, NSError *error)
{
  fprintf(stderr, "vaultserver: %s%s%s\n", [what UTF8String], error == nil ? "" : ": ",
          error == nil ? "" : [[error localizedDescription] UTF8String]);
  return 1;
}

static NSString *
migrations(void)
{
  NSString *root = [[NSProcessInfo processInfo] environment][@"ARLEN_APP_ROOT"];

  return [(root ?: @".") stringByAppendingPathComponent: @"db/migrations"];
}

/// SHA-256 of the first certificate in a PEM file.
static NSData *
fingerprint(NSString *path)
{
  FILE *f = fopen([path fileSystemRepresentation], "r");
  X509 *x = f == NULL ? NULL : PEM_read_X509(f, NULL, NULL, NULL);
  unsigned char hash[EVP_MAX_MD_SIZE];
  unsigned length = 0;
  BOOL ok = x != NULL && X509_digest(x, EVP_sha256(), hash, &length) == 1;

  X509_free(x);
  if (f != NULL)
    fclose(f);
  return ok ? [NSData dataWithBytes: hash length: length] : nil;
}

/// The value after an option, if it's there.
static NSString *
option(NSString *name, NSString *otherwise)
{
  NSArray *all = [[NSProcessInfo processInfo] arguments];
  NSUInteger at = [all indexOfObject: name];

  return at == NSNotFound || at + 1 >= [all count] ? otherwise : all[at + 1];
}

static int
setUp(ALNPg *db)
{
  NSError *e = nil;
  NSString *address = option(@"--address", nil), *file = option(@"--certificate", nil);
  NSData *pin = file == nil ? [NSData data] : fingerprint(file);

  if (![address hasPrefix: @"https://"] || [address rangeOfString: @"#"].length > 0)
    return fail(@"use --address https://NAME, the address people's computers will use", nil);
  if (pin == nil)
    return fail(@"that isn't a certificate in PEM form", nil);
  while ([address hasSuffix: @"/"])
    address = [address substringToIndex: [address length] - 1];
  if (![ALNMigrationRunner applyMigrationsAtPath: migrations() database: db dryRun: NO
                                    appliedFiles: NULL error: &e])
    return fail(@"the database couldn't be prepared", e);
  if (![[[VSStore alloc] initWithDatabase: db] setUpWithName: option(@"--name", @"Home")
                                                     address: address pin: pin error: &e])
    return fail(@"the server couldn't be set up", e);
  return 0;
}

static int
invite(ALNPg *db)
{
  NSError *e = nil;
  NSString *code = [[[VSStore alloc] initWithDatabase: db] inviteForDays: 7 error: &e];

  if (code == nil)
    return fail(@"no invitation could be made", e);
  printf("%s\n", [code UTF8String]);
  return 0;
}

static void
addRoutes(ALNApplication *app)
{
  [VSController addRoutesTo: app];
}

int
main(int argc, const char *argv[])
{
  @autoreleasepool
    {
      NSString *command = argc > 1 ? @(argv[1]) : @"";
      NSError *e = nil;
      ALNPg *db = database(&e);

      if (db == nil)
        return fail(@"the database can't be reached", e);
      if ([command isEqual: @"setup"])
        return setUp(db);
      if ([command isEqual: @"invite"])
        return invite(db);
      [VSController setStore: [[VSStore alloc] initWithDatabase: db]];
      return ALNRunAppMain(argc, argv, &addRoutes);
    }
}
