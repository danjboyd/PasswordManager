#import "VSAdmin.h"
#import "VSCheck.h"
#import "VSNotices.h"
#import "VSSignIn.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <signal.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

const char *const VSAdminHelp =
  "vaultserver: the server that Vault's apps sync through. It can't open what it stores.\n\n"
  "  vaultserver setup --address https://NAME [--name NAME] [--certificate FILE]\n"
  "        [--page-address https://NAME]\n"
  "                             Prepare the database, or change the address. Give the\n"
  "                             certificate if it's the server's own. The page for\n"
  "                             Send to computer can have an address of its own,\n"
  "                             for when the rest is behind a VPN. \"none\" ends that\n"
  "  vaultserver invite [WHO]   Make an invitation that works once. WHO is a name\n"
  "                             for your own list\n"
  "  vaultserver users          List people, with sizes and dates\n"
  "  vaultserver devices [ID]   List devices, or one person's\n"
  "  vaultserver disable ID     Stop someone syncing. They keep what they have\n"
  "  vaultserver enable ID      Let them sync again\n"
  "  vaultserver sign-in entra TENANT CLIENT\n"
  "  vaultserver sign-in https://PROVIDER CLIENT [DOMAIN...]\n"
  "                             Let people join with their work account. If the\n"
  "                             provider gives a secret, put it in the server's\n"
  "                             environment as VAULTSERVER_SIGN_IN_SECRET\n"
  "  vaultserver sign-in off    Stop that\n"
  "  vaultserver unlink ID      Forget someone's work account and stop them syncing,\n"
  "                             so that they can start over with a new vault\n"
  "  vaultserver policy [NAME NUMBER]\n"
  "                             Show or change the rules\n"
  "  vaultserver backup [FOLDER]\n"
  "                             Write one file with everything, still encrypted\n"
  "  vaultserver restore FILE [--yes]\n"
  "                             Put a backup back. Devices send again what it lacks\n"
  "  vaultserver nightly        Back up, and clear out what's no longer needed\n"
  "  vaultserver upgrade        After installing a new version: back up, then update\n"
  "                             the database\n"
  "  vaultserver doctor         Look for faults and say how to fix them\n"
  "  vaultserver serve [--port N]\n"
  "                             Run the server\n\n"
  "ARLEN_DATABASE_URL names the database. VAULTSERVER_BACKUPS is the folder for backups,\n"
  "usually /var/lib/vaultserver/backups.\n";

/* ---- Saying things ---- */

static int
fail(NSString *what)
{
  fprintf(stderr, "vaultserver: %s\n", [what UTF8String]);
  return 1;
}

static int
failed(NSString *what, NSError *e)
{
  return fail([NSString stringWithFormat: @"%@: %@", what, [e localizedDescription] ?: @"unknown"]);
}

static void
say(NSString *format, ...)
{
  va_list a;

  va_start(a, format);
  puts([[[NSString alloc] initWithFormat: format arguments: a] UTF8String]);
  fflush(stdout);
  va_end(a);
}

/// What follows the command, without options.
static NSArray<NSString *> *
words(void)
{
  NSArray *all = [[NSProcessInfo processInfo] arguments];
  NSMutableArray *a = [NSMutableArray array];

  for (NSUInteger i = 2; i < [all count]; i++)
    if (![all[i] hasPrefix: @"--"])
      [a addObject: all[i]];
  return a;
}

static BOOL
flag(NSString *name)
{
  return [[[NSProcessInfo processInfo] arguments] containsObject: name];
}

static NSString *
size(long long n)
{
  if (n < 1024 * 1024)
    return [NSString stringWithFormat: @"%lld KB", (n + 1023) / 1024];
  return [NSString stringWithFormat: @"%.1f MB", n / 1048576.0];
}

/* ---- People ---- */

/// Dates come back as text, to the minute.
#define WHEN(column) @"to_char(" column @", 'YYYY-MM-DD HH24:MI')"

/// The one person whose ID or name this is.
static NSDictionary *
person(ALNPg *db, NSString *which)
{
  NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString: @"0123456789abcdef"]
                            invertedSet];
  NSString *hex = [which lowercaseString];
  BOOL isID = [hex length] >= 4 && [hex rangeOfCharacterFromSet: other].length == 0;
  NSString *query = @"SELECT id, label, disabled FROM users WHERE ($1 <> '' AND label = $1)"
    @" OR ($2 <> '' AND encode(id, 'hex') LIKE $2 || '%')";
  /* Some people choose their own names. A whole ID is never taken for one. */
  NSArray *a = [db executeQuery: query parameters: @[ isID && [hex length] == 64 ? @"" : which,
                                                      isID ? hex : @"" ] error: NULL];

  if ([a count] == 1)
    return a[0];
  if (a == nil)
    fail(@"the database can't be read. Try vaultserver doctor");
  else if ([a count] == 0)
    fail([NSString stringWithFormat: @"nobody here is called %@. See vaultserver users", which]);
  else
    fail([NSString stringWithFormat: @"%@ fits %lu people. Give more of the ID", which,
                   (unsigned long)[a count]]);
  return nil;
}

static NSString *
title(NSDictionary *u)
{
  NSString *id = [VSHex(u[@"id"]) substringToIndex: 8];

  return [u[@"label"] length] > 0 ? [NSString stringWithFormat: @"%@  %@", id, u[@"label"]] : id;
}

static int
users(ALNPg *db)
{
  NSError *e = nil;
  NSArray *a = [db executeQuery: @"SELECT u.id, u.label, u.disabled, u.work, " VSSignedIn @" AS fresh, "
    WHEN(@"u.signed_in") @" AS signed_in, " WHEN(@"u.joined") @" AS joined,"
    @" (SELECT count(*) FROM devices d WHERE d.user_id = u.id AND NOT removed) AS devices,"
    @" (SELECT " WHEN(@"max(last_seen)") @" FROM devices d WHERE d.user_id = u.id) AS seen,"
    @" (SELECT count(*) FROM items i JOIN memberships m ON m.vault = i.vault"
    @"   WHERE m.user_id = u.id) AS changes,"
    @" (SELECT coalesce(sum(length(body) + length(signature) + coalesce(length(summary), 0)"
    @"   + coalesce(length(secrets), 0)), 0)::bigint FROM items i JOIN memberships m"
    @"   ON m.vault = i.vault WHERE m.user_id = u.id) AS bytes"
    @" FROM users u ORDER BY u.joined" parameters: @[] error: &e];

  if (a == nil)
    return failed(@"the list couldn't be read", e);
  if ([a count] == 0)
    say(@"Nobody has joined yet. Make an invitation with: vaultserver invite");
  for (NSDictionary *u in a)
    {
      say(@"%@%@\n  joined %@, last seen %@, %@ devices, %@ changes, %@", title(u),
        [u[@"disabled"] boolValue] ? @"  (disabled)" : @"", u[@"joined"],
        u[@"seen"] == [NSNull null] ? @"never" : u[@"seen"], u[@"devices"], u[@"changes"],
        size([u[@"bytes"] longLongValue]));
      if (u[@"signed_in"] != [NSNull null])
        say(@"  %@%@", u[@"work"] == [NSNull null] ? @"work account unlinked"
              : [@"work account, last used " stringByAppendingString: u[@"signed_in"]],
            [u[@"fresh"] boolValue] ? @"" : @"  (must sign in again)");
    }
  return 0;
}

static int
devices(ALNPg *db)
{
  NSString *which = [words() firstObject];
  NSDictionary *u = which == nil ? nil : person(db, which);
  NSError *e = nil;

  if (which != nil && u == nil)
    return 1;
  NSArray *a = [db executeQuery: @"SELECT d.id, d.removed, u.id AS user_id, u.label, "
    WHEN(@"d.last_seen") @" AS seen FROM devices d JOIN users u ON u.id = d.user_id"
    @" WHERE $1 = '' OR u.id = decode($1, 'hex') ORDER BY u.joined, d.last_seen DESC NULLS LAST"
    parameters: @[ u == nil ? @"" : VSHex(u[@"id"]) ] error: &e];

  if (a == nil)
    return failed(@"the list couldn't be read", e);
  NSData *last = nil;

  for (NSDictionary *d in a)
    {
      if (![d[@"user_id"] isEqual: last])
        say(@"%@", title(@{ @"id": d[@"user_id"], @"label": d[@"label"] }));
      last = d[@"user_id"];
      say(@"  %@  last seen %@%@", [VSHex(d[@"id"]) substringToIndex: 8],
          d[@"seen"] == [NSNull null] ? @"never" : d[@"seen"],
          [d[@"removed"] boolValue] ? @"  (removed)" : @"");
    }
  return 0;
}

static int
setDisabled(ALNPg *db, BOOL disabled, BOOL unlink)
{
  NSString *which = [words() firstObject];
  NSDictionary *u = which == nil ? nil : person(db, which);
  NSError *e = nil;

  if (which == nil)
    return fail(@"who? Give an ID from vaultserver users");
  if (u == nil)
    return 1;
  BOOL done = [db withTransaction: ^BOOL(ALNPgConnection *c, NSError **error) {
    return [c executeCommand: @"UPDATE users SET disabled = $2,"
                            @" work = CASE WHEN $3 THEN NULL ELSE work END WHERE id = $1"
                  parameters: @[ u[@"id"], @(disabled), @(unlink) ] error: error] == 1
      && [c executeCommand: @"DELETE FROM sessions WHERE device IN"
                            @" (SELECT id FROM devices WHERE user_id = $1)"
                parameters: @[ u[@"id"] ] error: error] >= 0
      && [c executeCommand: @"INSERT INTO events (what, user_id) VALUES ($2, $1)"
                parameters: @[ u[@"id"], unlink ? @"unlinked" : disabled ? @"disabled" : @"enabled" ] error: error] == 1;
  } error: &e];

  if (!done)
    return failed(@"nothing was changed", e);
  if (unlink)
    say(@"%@ can't sync any more, and their work account can be used for a new vault.", title(u));
  else if (disabled)
    say(@"%@ can't sync any more. That doesn't erase the copies on their devices.", title(u));
  else
    say(@"%@ can sync again.", title(u));
  return 0;
}

/* ---- Rules ---- */

typedef struct { const char *name; long long usual, least, most; const char *what; } Rule;

static const Rule rules[] = {
  { "invitation-days", 7, 1, 90, "how long an invitation can wait to be used" },
  { "backup-days", 30, 1, 3650, "how long nightly backups are kept" },
  { "replaced-days", 90, 90, 36500, "how long the contents of replaced changes are kept" },
  { "sign-in-days", 30, 1, 3650, "how long a work account can go without signing in again" },
  { "person-megabytes", 1024, 10, 10000000, "how much one person can store, in MB" },
};

static long long
rule(ALNPg *db, NSString *name)
{
  NSNumber *n = [[db executeQuery: @"SELECT value FROM policy WHERE name = $1" parameters: @[ name ]
                            error: NULL] firstObject][@"value"];

  for (size_t i = 0; i < sizeof rules / sizeof *rules; i++)
    if ([name isEqual: @(rules[i].name)])
      return n == nil ? rules[i].usual : [n longLongValue];
  return 0;
}

static int
policy(ALNPg *db)
{
  NSArray *a = words();

  if ([a count] == 0)
    {
      for (size_t i = 0; i < sizeof rules / sizeof *rules; i++)
        say(@"%-16s %5lld  %s", rules[i].name, rule(db, @(rules[i].name)), rules[i].what);
      return 0;
    }
  for (size_t i = 0; i < sizeof rules / sizeof *rules; i++)
    if ([a[0] isEqual: @(rules[i].name)])
      {
        NSError *e = nil;
        NSScanner *s = [NSScanner scannerWithString: [a count] > 1 ? a[1] : @""];
        long long n = 0;

        if (![s scanLongLong: &n] || ![s isAtEnd] || n < rules[i].least || n > rules[i].most)
          return fail([NSString stringWithFormat: @"%@ takes a number from %lld to %lld",
                                a[0], rules[i].least, rules[i].most]);
        if ([db executeCommand: @"INSERT INTO policy (name, value) VALUES ($1, $2)"
              @" ON CONFLICT (name) DO UPDATE SET value = $2" parameters: @[ a[0], @(n) ]
              error: &e] != 1)
          return failed(@"nothing was changed", e);
        say(@"%@ is now %lld.", a[0], n);
        return 0;
      }
  return fail([NSString stringWithFormat: @"there is no rule called %@. See vaultserver policy", a[0]]);
}

static int
signIn(ALNPg *db)
{
  NSArray *a = words();
  NSString *what = [a firstObject], *settings = nil, *problem = nil;
  NSError *e = nil;
  NSDictionary *own = [[db executeQuery: @"SELECT address, sign_in FROM server" parameters: @[]
                                  error: &e] firstObject];

  if (own == nil)
    return failed(@"run vaultserver setup first", e);
  if (what == nil)
    {
      NSData *d = [own[@"sign_in"] dataUsingEncoding: NSUTF8StringEncoding];
      NSDictionary *m = [d length] == 0 ? nil : [NSJSONSerialization JSONObjectWithData: d options: 0 error: NULL];

      if (m == nil)
        say(@"People join by invitation only.");
      else
        say(@"People can join with an account at %@.%@", m[@"issuer"],
            m[@"admission"] == nil ? @"" : [@" Only from: " stringByAppendingString:
              [m[@"admission"][@"allowedDomains"] componentsJoinedByString: @", "]]);
      return 0;
    }
  if ([what isEqual: @"off"])
    settings = @"";
  else if ([a count] < 2 || ([what isEqual: @"entra"] && [a count] != 3))
    return fail(@"give the provider and the client ID. See vaultserver help");
  else if ([what isEqual: @"entra"])
    settings = [VSSignIn settingsForTenant: a[1] client: a[2] problem: &problem];
  else
    settings = [VSSignIn settingsForIssuer: what client: a[1]
      domains: [a subarrayWithRange: NSMakeRange(2, [a count] - 2)] problem: &problem];
  if (settings == nil)
    return fail(problem);
  if ([db executeCommand: @"UPDATE server SET sign_in = $1" parameters: @[ settings ] error: &e] != 1)
    return failed(@"nothing was changed", e);
  if ([settings length] == 0)
    {
      say(@"People join by invitation only. Those with work accounts can't sign in again,"
          @" so they stop syncing when their time is up.");
      return 0;
    }
  say(@"Give the provider this address to send people back to:\n  %@",
      [VSSignIn returnAddress: own[@"address"]]);
  if (![what isEqual: @"entra"] && [a count] == 2)
    say(@"Everyone with an account at %@ can join. Name domains after the client ID to limit that.", what);
  say(@"Then run vaultserver doctor.");
  return 0;
}

static int
invite(ALNPg *db)
{
  NSError *e = nil;
  NSString *who = [words() componentsJoinedByString: @" "];
  NSString *code = [[[VSStore alloc] initWithDatabase: db]
    invite: who days: (NSInteger)rule(db, @"invitation-days") error: &e];

  if (code == nil)
    return failed(@"no invitation could be made. Has vaultserver setup been run?", e);
  /* To a person. A script gets the link alone. */
  if (isatty(STDOUT_FILENO))
    {
      NSString *drawn = VSCheck(VS_QR, @{ @1: code }, NULL)[@1];

      if (drawn != nil)
        say(@"\n%@", drawn);
      say(@"In Vault, choose \"Use an invitation\" and paste this link. It works once, for\n"
          @"%lld days. Send it only to the person it's for.\n",
          rule(db, @"invitation-days"));
    }
  say(@"%@", code);
  return 0;
}

/* ---- Backups ---- */

/// libpq's own parser, so that a password reaches PostgreSQL's programs in
/// their environment and never in an argument, which others can read.
typedef struct {
  char *keyword, *envvar, *compiled, *val, *label, *dispchar;
  int dispsize;
} Option;

static NSMutableDictionary *
environment(ALNPg *db, NSString **name)
{
  NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
  void *lib = dlopen("libpq.so.5", RTLD_NOW);
  Option *(*parse)(const char *, char **) = NULL;
  void (*release)(Option *) = NULL;

  if (lib != NULL)
    {
      *(void **)&parse = dlsym(lib, "PQconninfoParse");
      *(void **)&release = dlsym(lib, "PQconninfoFree");
    }
  Option *all = parse == NULL ? NULL : parse([db.connectionString UTF8String], NULL);

  if (all == NULL)
    return nil;
  *name = env[@"PGDATABASE"] ?: NSUserName();
  for (Option *o = all; o->keyword != NULL; o++)
    if (o->val != NULL && o->envvar != NULL)
      {
        env[@(o->envvar)] = @(o->val);
        if (strcmp(o->keyword, "dbname") == 0)
          *name = @(o->val);
      }
  if (release != NULL)
    release(all);
  /* The rest of the environment has no use for it. */
  [env removeObjectForKey: @"ARLEN_DATABASE_URL"];
  return env;
}

static BOOL
runProgram(NSString *program, NSArray *arguments, NSDictionary *env)
{
  NSString *path = nil;

  for (NSString *dir in [env[@"PATH"] ?: @"/usr/bin" componentsSeparatedByString: @":"])
    {
      path = [dir stringByAppendingPathComponent: program];
      if ([[NSFileManager defaultManager] isExecutableFileAtPath: path])
        break;
      path = nil;
    }
  if (path == nil)
    {
      fail([NSString stringWithFormat: @"%@ isn't installed. It comes with PostgreSQL's client", program]);
      return NO;
    }
  NSTask *t = [NSTask new];

  t.launchPath = path;
  t.arguments = arguments;
  t.environment = env;
  t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  [t launch];
  [t waitUntilExit];
  return t.terminationStatus == 0;
}

static NSString *
backupFolder(void)
{
  return [[NSProcessInfo processInfo] environment][@"VAULTSERVER_BACKUPS"]
    ?: @"/var/lib/vaultserver/backups";
}

/// Write a backup, and only then give it its name, so that a file with that
/// name is always whole. Returns its path.
static NSString *
writeBackup(ALNPg *db, NSString *folder, NSString *prefix)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSDateFormatter *f = [NSDateFormatter new];
  NSString *name = nil;
  NSDictionary *env = environment(db, &name);
  NSError *e = nil;

  if (env == nil)
    {
      fail(@"ARLEN_DATABASE_URL can't be understood");
      return nil;
    }
  if (![files createDirectoryAtPath: folder withIntermediateDirectories: YES
                         attributes: @{ NSFilePosixPermissions: @0700 } error: &e])
    {
      failed([@"can't make the folder " stringByAppendingString: folder], e);
      return nil;
    }
  f.dateFormat = @"yyyyMMdd-HHmmss";
  f.locale = [[NSLocale alloc] initWithLocaleIdentifier: @"en_US_POSIX"];
  NSString *base = [folder stringByAppendingPathComponent:
    [NSString stringWithFormat: @"%@-%@", prefix, [f stringFromDate: [NSDate date]]]];
  NSString *path = [base stringByAppendingString: @".vaultbackup"];
  NSString *part = [path stringByAppendingString: @".part"];
  int fd = open([part fileSystemRepresentation], O_CREAT | O_EXCL | O_WRONLY, 0600);

  if (fd < 0)
    {
      fail([@"can't write to " stringByAppendingString: folder]);
      return nil;
    }
  close(fd);
  NSMutableArray *a = [@[ @"--format=custom", @"--no-owner", @"--no-privileges",
                          [@"--file=" stringByAppendingString: part] ] mutableCopy];

  for (NSString *t in VSShortLived)
    [a addObject: [@"--exclude-table-data=" stringByAppendingString: t]];
  BOOL ok = runProgram(@"pg_dump", a, env);

  if (ok && (fd = open([part fileSystemRepresentation], O_RDONLY)) >= 0)
    {
      ok = fsync(fd) == 0;
      close(fd);
    }
  /* Unlike a rename, a link never replaces a backup from the same second. */
  for (int n = 2; ok && link([part fileSystemRepresentation], [path fileSystemRepresentation]) != 0; n++)
    {
      ok = errno == EEXIST && n < 100;
      path = [base stringByAppendingFormat: @"-%d.vaultbackup", n];
    }
  unlink([part fileSystemRepresentation]);
  if (!ok)
    {
      fail(@"the backup failed, and nothing was kept of it");
      return nil;
    }
  if ((fd = open([folder fileSystemRepresentation], O_RDONLY)) >= 0)
    {
      fsync(fd);
      close(fd);
    }
  [db executeCommand: @"INSERT INTO events (what) VALUES ('backup')" parameters: @[] error: NULL];
  return path;
}

static int
backup(ALNPg *db)
{
  NSString *path = writeBackup(db, [words() firstObject] ?: backupFolder(), @"vault");

  if (path == nil)
    return 1;
  say(@"Wrote %@, %@.", path,
      size((long long)[[[NSFileManager defaultManager] attributesOfItemAtPath: path error: NULL] fileSize]));
  return 0;
}

static int
nightly(ALNPg *db)
{
  NSString *folder = backupFolder(), *path = writeBackup(db, folder, @"nightly");
  NSFileManager *files = [NSFileManager defaultManager];
  NSDate *oldest = [NSDate dateWithTimeIntervalSinceNow: -86400.0 * rule(db, @"backup-days")];
  NSError *e = nil;

  /* Nothing old goes until there is something new. */
  if (path == nil)
    return 1;
  for (NSString *name in [files contentsOfDirectoryAtPath: folder error: NULL])
    {
      NSString *old = [folder stringByAppendingPathComponent: name];
      NSDate *made = [[files attributesOfItemAtPath: old error: NULL] fileModificationDate];

      if ([name hasPrefix: @"nightly-"] && [name hasSuffix: @".vaultbackup"]
          && made != nil && [made compare: oldest] == NSOrderedAscending)
        [files removeItemAtPath: old error: NULL];
    }
  NSInteger dropped = [db executeCommand:
    @"UPDATE items SET summary = NULL, secrets = NULL"
    @" WHERE summary IS NOT NULL AND replaced < now() - $1 * interval '1 day'"
    parameters: @[ @(rule(db, @"replaced-days")) ] error: &e];

  if (dropped < 0
      || [db executeCommand: @"DELETE FROM invitations WHERE expires < now()" parameters: @[] error: &e] < 0
      || [db executeCommand: @"DELETE FROM events WHERE time < now() - interval '1 year'"
                 parameters: @[] error: &e] < 0)
    return failed(@"the backup is safe, but clearing out failed", e);
  if ([db executeCommand: @"UPDATE users u SET stored = coalesce((SELECT sum(500 + length(i.body)"
        @" + length(i.signature) + coalesce(length(i.summary), 0) + coalesce(length(i.secrets), 0))"
        @" FROM items i JOIN devices d ON d.id = i.author WHERE d.user_id = u.id), 0)"
        parameters: @[] error: &e] < 0)
    return failed(@"what each person stores couldn't be counted", e);
  say(@"Wrote %@. Cleared the contents of %ld replaced changes.", path, (long)dropped);
  return 0;
}

static NSString *
literal(NSData *d)
{
  return [NSString stringWithFormat: @"'\\x%@'::bytea", VSHex(d)];
}

static NSString *
quoted(NSString *s)
{
  return [NSString stringWithFormat: @"'%@'", [s stringByReplacingOccurrencesOfString: @"'"
                                                                           withString: @"''"]];
}

static int migrate(ALNPg *db);

static int
restore(ALNPg *db)
{
  NSString *file = [words() firstObject], *name = nil;
  NSDictionary *env = environment(db, &name);
  NSError *e = nil;

  if (file == nil)
    return fail(@"which backup? Give its file name");
  if (env == nil)
    return fail(@"ARLEN_DATABASE_URL can't be understood");
  if (![[NSFileManager defaultManager] isReadableFileAtPath: file])
    return fail([file stringByAppendingString: @" can't be read"]);
  NSArray *has = [db executeQuery: @"SELECT to_regclass('server') IS NOT NULL AS yes" parameters: @[]
                            error: &e];

  if (has == nil)
    return failed(@"the database can't be reached", e);
  NSDictionary *now = [[has firstObject][@"yes"] boolValue]
    ? [[db executeQuery: @"SELECT id, name, address, pin, restores FROM server" parameters: @[]
                  error: NULL] firstObject] : nil;
  /* Not there before an upgrade. */
  NSString *signInNow = now == nil ? nil : [[db executeQuery: @"SELECT sign_in FROM server"
    parameters: @[] error: NULL] firstObject][@"sign_in"];
  NSString *pageNow = now == nil ? nil : [[db executeQuery: @"SELECT page FROM server"
    parameters: @[] error: NULL] firstObject][@"page"];

  /* A new machine in place of one that's gone: nobody has joined it, so it
   * becomes the server in the backup, at its own address. */
  BOOL fresh = now != nil && [[[db executeQuery: @"SELECT count(*) AS n FROM users" parameters: @[]
    error: NULL] firstObject][@"n"] integerValue] == 0;

  if (now != nil && !fresh && !flag(@"--yes"))
    {
      char answer[8] = "";

      if (!isatty(STDIN_FILENO))
        return fail(@"this replaces everything on the server. Add --yes to go ahead");
      fprintf(stderr, "This replaces everything on the server with %s.\n"
              "What's there now is backed up first, and devices send again what the backup\n"
              "lacks. Go ahead? [y/N] ", [[file lastPathComponent] UTF8String]);
      if (fgets(answer, sizeof answer, stdin) == NULL || (answer[0] != 'y' && answer[0] != 'Y'))
        return fail(@"nothing was changed");
    }

  /* The whole script is written out first: half of one must never be run. */
  NSString *temporary = [NSTemporaryDirectory() stringByAppendingPathComponent: @"vaultserver.XXXXXX"];
  char *dir = strdup([temporary fileSystemRepresentation]);

  if (mkdtemp(dir) == NULL)
    {
      free(dir);
      return fail(@"there is no temporary folder to work in");
    }
  NSString *folder = @(dir), *script = [folder stringByAppendingPathComponent: @"restore.sql"];
  int status = 1;

  free(dir);
  @try
    {
      if (!runProgram(@"pg_restore", @[ @"--no-owner", @"--no-privileges",
                                        [@"--file=" stringByAppendingString: script], file ], env))
        return fail(@"that isn't a whole backup, so nothing was changed");
      NSString *text = [[NSString alloc] initWithData: [NSData dataWithContentsOfFile: script
                          options: NSDataReadingMappedIfSafe error: NULL] encoding: NSUTF8StringEncoding];

      if ([text rangeOfString: @"CREATE TABLE public.user_statements"].length == 0)
        return fail(@"that file isn't a backup of this server's kind, so nothing was changed");
      text = nil;
      if (now != nil && writeBackup(db, backupFolder(), @"before-restore") == nil)
        return fail(@"what's there now couldn't be backed up, so nothing was changed");

      NSMutableString *before = [@"DROP SCHEMA public CASCADE;\nCREATE SCHEMA public;\n" mutableCopy];
      NSMutableString *after = [@"SET search_path = public;\n"
        @"DELETE FROM sessions; DELETE FROM challenges; DELETE FROM pairings;"
        @" DELETE FROM invitations;\n" mutableCopy];

      if (now != nil)
        {
          /* Devices accept a log that got shorter. They never accept another
           * version of what they've seen, which is what a backup from before an
           * earlier restore would be. */
          [before insertString:
            @"SET client_min_messages = warning;"
            @"CREATE TEMP TABLE was AS SELECT vault AS id, number, log_hash AS hash FROM public.items"
            @" UNION ALL SELECT user_id, number, hash FROM public.user_statements;\n" atIndex: 0];
          [after appendString: @"DO $$ BEGIN IF EXISTS (SELECT 1 FROM (SELECT id, number, hash FROM vaults"
            @" UNION ALL SELECT user_id, number, hash FROM user_statements) b"
            @" JOIN pg_temp.was w ON w.id = b.id AND w.number = b.number WHERE w.hash <> b.hash) THEN"
            @" RAISE EXCEPTION 'this backup is from before an earlier restore, and devices have moved on"
            @" since. They have already sent back what they had. Use a newer backup'; END IF; END $$;\n"];
          /* It must stay the server its people know, at its address today. */
          if (!fresh)
            [after appendFormat: @"DO $$ BEGIN IF (SELECT id FROM server) <> %@ THEN"
              @" RAISE EXCEPTION 'this backup is from another server'; END IF; END $$;\n"
              @"UPDATE server SET name = %@;\n", literal(now[@"id"]), quoted(now[@"name"])];
          [after appendFormat: @"UPDATE server SET address = %@, pin = %@,"
            @" restores = greatest(restores, %@);\n", quoted(now[@"address"]),
            literal(now[@"pin"]), now[@"restores"]];
          /* Someone shut out since the backup stays out. */
          for (NSDictionary *u in [db executeQuery: @"SELECT id FROM users WHERE disabled"
                                        parameters: @[] error: NULL])
            [after appendFormat: @"UPDATE users SET disabled = true WHERE id = %@;\n", literal(u[@"id"])];
          for (NSDictionary *d in [db executeQuery: @"SELECT id FROM devices WHERE removed"
                                        parameters: @[] error: NULL])
            [after appendFormat: @"UPDATE devices SET removed = true WHERE id = %@;\n", literal(d[@"id"])];
        }
      [after appendString: @"UPDATE server SET restores = restores + 1;\n"
        @"INSERT INTO events (what) VALUES ('restored');\nNOTIFY vault_notices, '*';\n"];
      NSString *first = [folder stringByAppendingPathComponent: @"before.sql"];
      NSString *last = [folder stringByAppendingPathComponent: @"after.sql"];

      if (![before writeToFile: first atomically: NO encoding: NSUTF8StringEncoding error: &e]
          || ![after writeToFile: last atomically: NO encoding: NSUTF8StringEncoding error: &e])
        return failed(@"nothing was changed", e);
      if (!runProgram(@"psql", @[ @"-X", @"-q", @"-v", @"ON_ERROR_STOP=1", @"-1", @"-d", name,
                                  @"-f", first, @"-f", script, @"-f", last ], env))
        return fail(@"the backup couldn't be put back, so nothing was changed");
      if ((status = migrate(db)) != 0)
        return status;
      /* Who may come in is as it was a moment ago, not as it was then. */
      if (signInNow != nil && !fresh)
        [db executeCommand: @"UPDATE server SET sign_in = $1" parameters: @[ signInNow ] error: NULL];
      if (pageNow != nil)
        [db executeCommand: @"UPDATE server SET page = $1" parameters: @[ pageNow ] error: NULL];
      say(@"Put back %@.\nEach device now asks its owner to confirm, and sends again what the"
          @" backup lacks.\nInvitations made before don't work any more.", [file lastPathComponent]);
      if (fresh)
        say(@"Anyone disabled since that backup was made can come in again, since this machine can't know"
            @" of it.\nLook at vaultserver users, and disable them again.");
      if (fresh && [now[@"pin"] length] > 0)
        say(@"This server has another certificate than the old one. Each device asks its owner"
            @" to compare it\nwith the end of a new invitation: make one with vaultserver invite.");
      return 0;
    }
  @finally
    {
      [[NSFileManager defaultManager] removeItemAtPath: folder error: NULL];
    }
}

/* ---- Setting up and upgrading ---- */

static NSString *
migrations(void)
{
  NSString *root = [[NSProcessInfo processInfo] environment][@"ARLEN_APP_ROOT"];

  return [(root ?: @".") stringByAppendingPathComponent: @"db/migrations"];
}

/// How many steps the database is behind, or -1.
static NSInteger
pending(ALNPg *db, NSError **e)
{
  NSArray *files = nil;

  return [ALNMigrationRunner applyMigrationsAtPath: migrations() database: db dryRun: YES
                                      appliedFiles: &files error: e] ? (NSInteger)[files count] : -1;
}

static int
migrate(ALNPg *db)
{
  NSError *e = nil;

  if ([ALNMigrationRunner applyMigrationsAtPath: migrations() database: db dryRun: NO
                                   appliedFiles: NULL error: &e])
    return 0;
  return failed(@"the database couldn't be brought up to date", e);
}

NSData *
VSFingerprint(NSString *path)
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

/// Without encryption, only on this very computer, for trying things out.
static BOOL
isAddress(NSString *s)
{
  return ([s hasPrefix: @"https://"] || [s hasPrefix: @"http://localhost:"])
    && [s rangeOfString: @"#"].length == 0;
}

static NSString *
noSlash(NSString *s)
{
  while ([s hasSuffix: @"/"])
    s = [s substringToIndex: [s length] - 1];
  return s;
}

static int
setUp(ALNPg *db)
{
  NSError *e = nil;
  NSString *address = option(@"--address", nil), *file = option(@"--certificate", nil);
  NSData *pin = file == nil ? [NSData data] : VSFingerprint(file);

  NSString *page = option(@"--page-address", nil);

  if (!isAddress(address))
    return fail(@"use --address https://NAME, the address people's computers will use");
  if (pin == nil)
    return fail(@"that isn't a certificate in PEM form");
  address = noSlash(address);
  if ([page isEqual: @"none"])
    page = @"";
  else if (page != nil)
    {
      page = noSlash(page);
      if (!isAddress(page) || [page isEqual: address])
        return fail(@"--page-address needs another https:// address than the server's own");
    }
  if (migrate(db) != 0)
    return 1;
  if (![[[VSStore alloc] initWithDatabase: db] setUpWithName: option(@"--name", @"Home")
                                                     address: address pin: pin page: page error: &e])
    return failed(@"the server couldn't be set up", e);
  return 0;
}

/// For the installed command, which sets up the TLS proxy with it.
static int
pageAddress(ALNPg *db)
{
  say(@"%@", [[db executeQuery: @"SELECT page FROM server" parameters: @[] error: NULL]
    firstObject][@"page"] ?: @"");
  return 0;
}

static int
upgrade(ALNPg *db)
{
  NSError *e = nil;
  NSInteger n = pending(db, &e);

  if (n < 0)
    return failed(@"the database can't be read", e);
  if (n == 0)
    {
      say(@"The database is up to date.");
      return 0;
    }
  NSString *path = writeBackup(db, backupFolder(), @"before-upgrade");

  if (path == nil)
    return fail(@"nothing was changed, because there is no backup");
  if (migrate(db) != 0)
    return fail([NSString stringWithFormat: @"the backup made first is %@", path]);
  say(@"Up to date. The backup made first is %@.", path);
  return 0;
}

/* ---- Doctor ---- */

static int faults;

static void
fault(NSString *what, NSString *fix)
{
  faults++;
  say(@"FAULT  %@\n       %@", what, fix);
}

static void
fine(NSString *what)
{
  say(@"ok     %@", what);
}

static void
tooSlow(int signal)
{
  static const char said[] = "FAULT  The address gives no answer for 30 seconds.\n"
    "       Check the TLS proxy, and any firewall in front of it.\n";

  (void)signal;
  (void)!write(STDOUT_FILENO, said, sizeof said - 1);
  _exit(1);
}

/// Reach the server the way a device does.
static BOOL
isNumber(NSString *host)
{
  ASN1_OCTET_STRING *a = a2i_IPADDRESS([host UTF8String]);

  ASN1_OCTET_STRING_free(a);
  return a != NULL;
}

static void
checkAddress(NSDictionary *server)
{
  NSURL *url = [NSURL URLWithString: server[@"address"]];
  NSString *host = [url host], *at = server[@"address"];
  int port = [url port] == nil ? 443 : [[url port] intValue];
  NSString *where = [NSString stringWithFormat: @"%@:%d", host, port];
  NSData *pin = server[@"pin"];
  SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
  BIO *b = NULL;
  SSL *ssl = NULL;
  X509 *x = NULL;

  SSL_CTX_set_default_verify_paths(ctx);
  b = BIO_new_ssl_connect(ctx);
  BIO_get_ssl(b, &ssl);
  /* As devices do, which don't send a number as a name. */
  if (!isNumber(host))
    SSL_set_tlsext_host_name(ssl, [host UTF8String]);
  BIO_set_conn_hostname(b, [where UTF8String]);
  /* Whatever is at that address, this ends. */
  signal(SIGALRM, tooSlow);
  alarm(30);
  if (BIO_do_connect(b) <= 0)
    fault([NSString stringWithFormat: @"%@ doesn't answer from here.", at],
          @"Check that the TLS proxy runs, and that the name leads to this computer."
          @" If it's only wrong from inside your network, try from a phone.");
  else if (BIO_do_handshake(b) <= 0 || (x = SSL_get1_peer_certificate(ssl)) == NULL)
    fault([NSString stringWithFormat: @"%@ answers, but not with HTTPS.", at],
          @"Point the TLS proxy at that port.");
  else
    {
      unsigned char hash[EVP_MAX_MD_SIZE];
      unsigned length = 0;
      int days = 0, seconds = 0;

      X509_digest(x, EVP_sha256(), hash, &length);
      ASN1_TIME_diff(&days, &seconds, NULL, X509_get0_notAfter(x));
      if ([pin length] > 0)
        {
          if ([pin isEqual: [NSData dataWithBytes: hash length: length]])
            fine(@"The certificate is the one devices trust.");
          else
            fault(@"The certificate isn't the one devices were told to trust, so none can connect.",
                  @"Put the old certificate back. If it's lost, run vaultserver setup with the new"
                  @" one, and connect every device again.");
        }
      else if (SSL_get_verify_result(ssl) != X509_V_OK || X509_check_host(x, [host UTF8String], 0, 0, NULL) != 1)
        fault([NSString stringWithFormat: @"The certificate isn't valid for %@.", host],
              @"Get one from a public authority, or give the server's own to vaultserver setup"
              @" --certificate.");
      else if (days < 14)
        fault([NSString stringWithFormat: @"The certificate runs out in %d days.", days],
              @"Check that the TLS proxy renews it.");
      else
        fine([NSString stringWithFormat: @"The certificate is good for %d more days.", days]);

      NSString *ask = [NSString stringWithFormat: @"GET /v1/server HTTP/1.1\r\nHost: %@\r\n"
                                @"Accept: application/cbor\r\nConnection: close\r\n\r\n", host];
      NSMutableData *all = [NSMutableData data];
      char buffer[4096];
      int n;

      BIO_puts(b, [ask UTF8String]);
      /* The ID is in the reply, whatever the proxy did to its framing. */
      BOOL found = NO, forwards = NO, ended = NO;

      while (!ended && [all length] < 65536 && (n = BIO_read(b, buffer, sizeof buffer)) > 0)
        {
          NSRange r;

          [all appendBytes: buffer length: (NSUInteger)n];
          r = [all rangeOfData: server[@"id"] options: 0 range: NSMakeRange(0, [all length])];
          if (r.length == 0)
            continue;
          found = YES;
          /* Key 5, the last: whether the proxy said who was asking. */
          r = NSMakeRange(NSMaxRange(r), [all length] - NSMaxRange(r));
          forwards = [all rangeOfData: [NSData dataWithBytes: "\x05\x01" length: 2]
                              options: 0 range: r].length > 0;
          ended = forwards || [all rangeOfData: [NSData dataWithBytes: "\x05\x00" length: 2]
                                       options: 0 range: r].length > 0;
        }
      if (!found)
        fault([NSString stringWithFormat: @"%@ reaches something else, or the server isn't running.", at],
              @"Start the server, and point the TLS proxy at 127.0.0.1:7443.");
      else if (!forwards)
        fault(@"The TLS proxy doesn't say who is asking, so everyone shares one limit on tries.",
              @"Make it set the X-Forwarded-For header to the caller's address.");
      else
        fine([NSString stringWithFormat: @"%@ reaches this server.", at]);
    }
  alarm(0);
  X509_free(x);
  BIO_free_all(b);
  SSL_CTX_free(ctx);
  ERR_clear_error();
}

/// Ask one address one thing, as a stranger's browser would. nil if it can't.
static NSData *
asStranger(NSURL *url, NSString *request, const void *body, size_t size, BOOL *trusted)
{
  NSMutableData *all = nil;
  SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
  BIO *b = NULL;
  SSL *ssl = NULL;
  NSString *where = [NSString stringWithFormat: @"%@:%d", [url host],
    [url port] == nil ? 443 : [[url port] intValue]];
  char buffer[4096];
  int n;

  SSL_CTX_set_default_verify_paths(ctx);
  b = BIO_new_ssl_connect(ctx);
  BIO_get_ssl(b, &ssl);
  SSL_set_tlsext_host_name(ssl, [[url host] UTF8String]);
  SSL_set1_host(ssl, [[url host] UTF8String]);
  BIO_set_conn_hostname(b, [where UTF8String]);
  if (BIO_do_connect(b) > 0 && BIO_do_handshake(b) > 0)
    {
      *trusted = SSL_get_verify_result(ssl) == X509_V_OK;
      all = [NSMutableData data];
      BIO_puts(b, [[NSString stringWithFormat: @"%@ HTTP/1.1\r\nHost: %@\r\nConnection: close\r\n"
        @"Content-Type: application/cbor\r\nContent-Length: %zu\r\n\r\n", request, [url host], size]
        UTF8String]);
      if (size > 0)
        BIO_write(b, body, (int)size);
      while ([all length] < 65536 && (n = BIO_read(b, buffer, sizeof buffer)) > 0)
        [all appendBytes: buffer length: (NSUInteger)n];
    }
  BIO_free_all(b);
  SSL_CTX_free(ctx);
  ERR_clear_error();
  return all;
}

/// The page's own address must lead to the page and to nothing else.
static void
checkPage(NSString *page, NSData *serverID)
{
  NSURL *url = [NSURL URLWithString: page];
  BOOL trusted = NO;
  NSData *all, *refusal = [@"malformed" dataUsingEncoding: NSUTF8StringEncoding];

  signal(SIGALRM, tooSlow);
  alarm(30);
  all = asStranger(url, @"GET /v1/server", NULL, 0, &trusted);
  if (all == nil)
    /* Many home routers don't lead back in, so this may be no fault. */
    say(@"note   %@ can't be reached from here. Try %@/get from a phone that isn't on your network.",
        page, page);
  else if ([all rangeOfData: serverID options: 0 range: NSMakeRange(0, [all length])].length > 0)
    fault([NSString stringWithFormat: @"%@ reaches the whole server, not only the page.", page],
          @"Run vaultserver setup again, or let the TLS proxy pass on only GET /get and /get/*,"
          @" and POST /v1/sends and /v1/sends/*.");
  else if (!trusted)
    fault([NSString stringWithFormat: @"Browsers don't trust the certificate of %@.", page],
          @"Check that the TLS proxy could get one. It needs ports 80 and 443 open to the internet.");
  else
    {
      /* Nothing is made by this: the server refuses it as malformed. */
      all = asStranger(url, @"POST /v1/sends", "\xff", 1, &trusted);
      if ([all rangeOfData: refusal options: 0 range: NSMakeRange(0, [all length])].length > 0)
        fine([NSString stringWithFormat: @"%@ reaches the page for Send to computer, and nothing else.", page]);
      else
        fault([NSString stringWithFormat: @"%@ doesn't reach this server.", page],
              @"Point the TLS proxy at 127.0.0.1:7443 for GET /get and /get/*, and POST /v1/sends"
              @" and /v1/sends/*.");
    }
  alarm(0);
}

static int
doctor(ALNPg *db)
{
  NSError *e = nil;
  NSInteger behind = pending(db, &e);

  if (behind < 0)
    {
      fault([NSString stringWithFormat: @"The database can't be used: %@", [e localizedDescription]],
            @"Check that PostgreSQL runs, and that ARLEN_DATABASE_URL and ARLEN_APP_ROOT are right.");
      return 1;
    }
  if (behind > 0)
    {
      fault(@"The database is older than this program, or was never set up.",
            @"Run vaultserver upgrade, or vaultserver setup on a new server.");
      return 1;
    }
  fine(@"The database is up to date.");
  NSDictionary *server = [[db executeQuery: @"SELECT id, address, pin, sign_in, page FROM server"
                                parameters: @[] error: NULL] firstObject];

  if (server == nil)
    {
      fault(@"The server has no address yet.", @"Run vaultserver setup.");
      return 1;
    }
  checkAddress(server);
  if ([server[@"page"] length] > 0)
    checkPage(server[@"page"], server[@"id"]);
  if ([server[@"sign_in"] length] > 0)
    {
      NSString *problem = [[[VSSignIn alloc] initWithStore: [[VSStore alloc] initWithDatabase: db]] problem];

      if (problem != nil)
        fault([NSString stringWithFormat: @"Nobody can sign in with a work account: %@.", problem],
              @"Check vaultserver sign-in, and that this computer can reach the provider.");
      else
        fine(@"The provider of work accounts answers.");
      if ([server[@"pin"] length] > 0)
        fault(@"Browsers don't trust the server's own certificate, so work accounts can't be used.",
              @"Get a certificate from a public authority, and run vaultserver setup without --certificate.");
    }

  /* What the log says of itself. Devices check everything else. */
  NSArray *broken = [db executeQuery: @"SELECT v.id FROM vaults v LEFT JOIN"
    @" (SELECT vault, count(*) AS n, max(number) AS last FROM items GROUP BY vault) i ON i.vault = v.id"
    @" LEFT JOIN items e ON e.vault = v.id AND e.number = v.number"
    @" WHERE coalesce(i.n, 0) <> v.number OR coalesce(i.last, 0) <> v.number"
    @" OR (v.number > 0 AND e.log_hash IS DISTINCT FROM v.hash)" parameters: @[] error: NULL];

  if (broken == nil || [broken count] > 0)
    fault([NSString stringWithFormat: @"%lu vaults have gaps in what's stored.", (unsigned long)[broken count]],
          @"Put back the latest backup with vaultserver restore. Devices send again what it lacks.");
  else
    fine(@"Every vault's log is whole.");

  NSNumber *hours = [[db executeQuery: @"SELECT (extract(epoch FROM now() - max(time)) / 3600)::bigint"
    @" AS hours FROM events WHERE what = 'backup'" parameters: @[] error: NULL] firstObject][@"hours"];

  if (hours == nil || hours == (id)[NSNull null])
    fault(@"There has never been a backup.",
          @"Run vaultserver backup now, and vaultserver nightly every night.");
  else if ([hours longLongValue] > 48)
    fault([NSString stringWithFormat: @"The last backup is %lld days old.", [hours longLongValue] / 24],
          @"Check the nightly job. It runs vaultserver nightly.");
  else
    fine(@"There is a backup from the last two days. Keep a copy on another computer.");

  struct statvfs v;

  if (statvfs([backupFolder() fileSystemRepresentation], &v) == 0)
    {
      double gb = (double)v.f_bavail * (double)v.f_frsize / 1073741824.0;

      if (gb < 1)
        fault([NSString stringWithFormat: @"Only %.1f GB is free for backups.", gb],
              @"Make room, or lower backup-days with vaultserver policy.");
      else
        fine([NSString stringWithFormat: @"%.0f GB is free for backups.", gb]);
    }
  if (faults > 0)
    return 1;
  say(@"\nNo faults found.");
  return 0;
}

int
VSAdminRun(NSString *command, ALNPg *db)
{
  static const struct { const char *name; int (*run)(ALNPg *); } all[] = {
    { "setup", setUp }, { "invite", invite }, { "users", users }, { "devices", devices },
    { "policy", policy }, { "backup", backup }, { "nightly", nightly }, { "restore", restore },
    { "upgrade", upgrade }, { "doctor", doctor }, { "sign-in", signIn },
    { "page-address", pageAddress },
  };

  umask(077);
  if ([command isEqual: @"disable"] || [command isEqual: @"enable"])
    return setDisabled(db, [command isEqual: @"disable"], NO);
  if ([command isEqual: @"unlink"])
    return setDisabled(db, YES, YES);
  for (size_t i = 0; i < sizeof all / sizeof *all; i++)
    if ([command isEqual: @(all[i].name)])
      return all[i].run(db);
  return -1;
}
