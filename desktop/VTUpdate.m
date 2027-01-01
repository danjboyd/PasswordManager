#import "VTUpdate.h"

#ifndef VT_UPDATES

/* Built without gnustep-packager: this copy never updates itself. */
@implementation VTUpdate
- (instancetype) init { return nil; }
- (void) look {}
- (void) get {}
- (BOOL) putInPlace { return NO; }
@end

#else
#import "GPUpdater.h"
#import "GPUpdaterApplyOutcome.h"
#include <sys/stat.h>

@interface VTUpdate () <GPUpdaterDelegate>
@property (nonatomic, readwrite) VTUpdateState state;
@property (nonatomic, readwrite, copy) NSString *found, *problem;
@end

@implementation VTUpdate
{
  GPUpdater *_updater;
  GPUpdateCheckResult *_offer;
  NSTask *_helper;
  NSTimer *_daily, *_poll;
  BOOL _asked;      /* a person asked, so a failure is said */
}

/* It's called "release", which ARC keeps for itself. */
static GPUpdateRelease *
releaseOf(GPUpdateCheckResult *r)
{
  return [r valueForKey: @"release"];
}

static NSString *
text(id o)
{
  return [o isKindOfClass: [NSString class]] ? o : nil;
}

/* The feed itself isn't signed, only what it offers. So nothing from it is
 * shown or opened that hasn't the right form. */
static BOOL
isVersion(NSString *s)
{
  NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:
    @"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-+"] invertedSet];

  return [s length] > 0 && [s length] <= 32 && [s rangeOfCharacterFromSet: other].location == NSNotFound;
}

/* From the internet only encrypted. Tests have a feed of their own. */
static BOOL
mayFetch(NSURL *u)
{
  return [[u scheme] isEqual: @"https"] || getenv("GP_UPDATER_FEED_URL") != NULL;
}

/* Only this user may write here: what's in it is run. */
static NSString *
folder(void)
{
  NSDictionary *env = [[NSProcessInfo processInfo] environment];
#ifdef _WIN32
  NSString *base = env[@"LOCALAPPDATA"], *dir = [base stringByAppendingPathComponent: @"VaultUpdate"];
#else
  NSString *base = [env[@"XDG_CACHE_HOME"] isAbsolutePath] ? env[@"XDG_CACHE_HOME"]
    : [NSHomeDirectory() stringByAppendingPathComponent: @".cache"];
  NSString *dir = [base stringByAppendingPathComponent: @"vault-update"];
#endif

  if ([base length] == 0
      || ![[NSFileManager defaultManager] createDirectoryAtPath: dir withIntermediateDirectories: YES
                                                     attributes: nil error: NULL])
    return nil;
#ifndef _WIN32
  if (chmod([dir fileSystemRepresentation], 0700) != 0)
    return nil;
#endif
  return dir;
}

static NSString *
statePath(void)
{
  return [folder() stringByAppendingPathComponent: @"update-state.json"];
}

static NSDictionary *
readState(void)
{
  NSData *d = [NSData dataWithContentsOfFile: statePath() ?: @""];
  id o = d != nil ? [NSJSONSerialization JSONObjectWithData: d options: 0 error: NULL] : nil;

  return [o isKindOfClass: [NSDictionary class]] ? o : nil;
}

- (instancetype) init
{
  GPUpdaterConfiguration *c = [GPUpdaterConfiguration packagedConfigurationWithError: NULL];
  GPUpdaterApplyOutcome *last;
  NSString *chosen;

  if (c == nil || [[c publicEDKey] length] == 0 || folder() == nil)
    return nil;
  if ((self = [super init]) == nil)
    return nil;
  _version = [[c currentVersion] copy];
  _updater = [[GPUpdater alloc] initWithConfiguration: c];
  [_updater setDelegate: self];
  /* It tells the server that serves the feed that this computer has Vault. */
  chosen = [NSString stringWithFormat: @"GPUpdater.%@.automaticChecksConfigured", [c packageIdentifier]];
  if (![[NSUserDefaults standardUserDefaults] boolForKey: chosen])
    [_updater setAutomaticallyChecksForUpdates: NO];

  last = [GPUpdaterApplyOutcome outcomeInDirectory: folder()];
  if ([last failed])
    {
      _state = VTUpdateFailed;
      _problem = [NSString stringWithFormat: @"The new version wasn’t put in place, and this is still %@. (%@)",
                  _version, [last failureReason]];
    }
  else if (last != nil && [[last version] isEqual: _version])
    _state = VTUpdateDone;
  _unread = _state != VTUpdateNothing;
  if (last != nil)
    [GPUpdaterApplyOutcome clearDirectory: folder()];
  /* One that was got but not put in place is got again, if it's still offered. */
  if (last != nil || readState()[@"status"] != nil)
    [self forget];

  _daily = [NSTimer scheduledTimerWithTimeInterval: 3600 target: self selector: @selector(perhapsLook)
                                          userInfo: nil repeats: YES];
  [self performSelector: @selector(perhapsLook) withObject: nil afterDelay: [c startupDelay]];
  return self;
}

- (void) forget
{
  NSFileManager *m = [NSFileManager defaultManager];

  /* The program that puts it in place may be running still. */
  if ([readState()[@"status"] isEqual: @"applying"])
    return;
  for (NSString *name in @[@"downloads", @"update-state.json", @"update-plan.json"])
    [m removeItemAtPath: [folder() stringByAppendingPathComponent: name] error: NULL];
}

- (void) become: (VTUpdateState)state problem: (NSString *)problem
{
  _state = state;
  self.problem = problem;
  _unread = state == VTUpdateFound || state == VTUpdateReady || state == VTUpdateFailed;
  if (_changed != nil)
    _changed();
}

- (NSURL *) notes
{
  /* Not from a feed whose offer was refused. */
  NSURL *u = _state == VTUpdateFound || _state == VTUpdateReady ? [releaseOf(_offer) releaseNotesURL] : nil;

  /* The feed isn't signed, so it may only point to our own. */
  return [[u absoluteString] hasPrefix: @"https://github.com/danjboyd/PasswordManager/releases/"]
    && [[u absoluteString] rangeOfString: @".."].location == NSNotFound ? u : nil;
}

- (BOOL) looksDaily { return [_updater automaticallyChecksForUpdates]; }

- (void) setLooksDaily: (BOOL)yes
{
  [_updater setAutomaticallyChecksForUpdates: yes];
  [self perhapsLook];
  if (_changed != nil)
    _changed();
}

- (void) perhapsLook
{
  if (![_updater shouldCheckNow] || _state == VTUpdateLooking || _state == VTUpdateFound
      || _state == VTUpdateGetting || _state == VTUpdateReady)
    return;
  _asked = NO;
  [_updater checkForUpdates];
}

- (void) look
{
  if (_state == VTUpdateLooking || _state == VTUpdateGetting)
    return;
  _asked = YES;
  [self become: VTUpdateLooking problem: nil];
  [_updater checkForUpdates];
}

- (void) updater: (GPUpdater *)u didFinishUpdateCheck: (GPUpdateCheckResult *)r
{
  if (_state == VTUpdateGetting || _state == VTUpdateReady)
    return;
  if (releaseOf(r) == nil)
    {
      /* "It's in place" stays until someone asks. */
      if (_asked || _state != VTUpdateDone)
        [self become: VTUpdateNewest problem: nil];
      return;
    }
  if (!isVersion([r latestVersion]) || !mayFetch([[r asset] URL]))
    {
      [self updater: u didFailUpdateCheckWithError: [NSError errorWithDomain: @"Vault" code: 0 userInfo: nil]];
      return;
    }
  _offer = r;
  self.found = [r latestVersion];
  [self become: VTUpdateFound problem: nil];
}

- (void) updater: (GPUpdater *)u didFailUpdateCheckWithError: (NSError *)e
{
  /* Nobody asked, and tomorrow is another day. */
  if (!_asked)
    return;
  /* 5 is one that isn't there for this kind of computer. */
  [self become: VTUpdateFailed problem: [e code] == 5
    ? @"There’s a new version, but not for this kind of computer yet."
    : @"Couldn’t look for a new version. Check the connection and try again."];
}

/* ---- Getting it ---- */

- (NSString *) helper
{
  NSString *me = [[NSBundle mainBundle] executablePath];
  NSString *h = [[me stringByDeletingLastPathComponent] stringByAppendingPathComponent: @"gp-update-helper"];

#ifdef _WIN32
  h = [h stringByAppendingPathExtension: @"exe"];
#endif
  return h;
}

static void
put(NSMutableDictionary *d, NSString *key, id value)
{
  if (value != nil)
    d[key] = value;
}

- (BOOL) writePlan
{
  GPUpdaterConfiguration *c = [_updater configuration];
  GPUpdateAsset *a = [_offer asset];
  NSString *me = [[NSBundle mainBundle] executablePath];
  NSString *image = [[[NSProcessInfo processInfo] environment] objectForKey: @"APPIMAGE"];
  NSMutableDictionary *package = [NSMutableDictionary dictionary], *asset = [NSMutableDictionary dictionary];
  NSMutableDictionary *run = [NSMutableDictionary dictionary];

  put(package, @"id", [c packageIdentifier]);
  put(package, @"name", [c packageName]);
  put(package, @"displayName", [c displayName]);
  put(package, @"currentVersion", [c currentVersion]);
  put(package, @"backend", [c backend]);
  put(package, @"channel", [c channel]);
  put(package, @"publicEDKey", [c publicEDKey]);
  put(asset, @"backend", [c backend]);
  put(asset, @"kind", [a kind]);
  /* Always a name of ours. */
  asset[@"name"] = [[c backend] isEqual: @"msi"] ? @"Vault.msi" : @"Vault.AppImage";
  put(asset, @"url", [[a URL] absoluteString]);
  put(asset, @"sizeBytes", @([a sizeBytes]));
  put(asset, @"platform", [a platform]);
  put(asset, @"sha256", [a SHA256]);
  put(asset, @"edSignature", [a edSignature]);
  put(asset, @"versionSignature", [a versionSignature]);
  put(run, @"stateFile", statePath());
  put(run, @"workingRoot", folder());
  put(run, @"relaunchExecutablePath", [c relaunchExecutablePath] ?: me);
  if ([image length] > 0)
    run[@"linux"] = @{@"currentAppImagePath": image};
  return [GPUpdaterApplyOutcome writePlan: @{@"formatVersion": @1, @"package": package,
    @"release": @{@"version": self.found}, @"asset": asset, @"execution": run,
    @"currentExecutablePath": me ?: @""} inDirectory: folder() error: NULL];
}

- (NSTask *) run: (NSString *)program with: (NSArray *)arguments
{
  NSTask *t = [[NSTask alloc] init];

  [t setLaunchPath: program];
  [t setArguments: arguments];
  @try
    {
      [t launch];
    }
  @catch (NSException *e)
    {
      return nil;
    }
  return t;
}

- (void) get
{
  NSString *plan = [folder() stringByAppendingPathComponent: @"update-plan.json"];

  if (_state == VTUpdateGetting || _state == VTUpdateReady || _offer == nil)
    return;
  [self forget];
  if ([self writePlan])
    _helper = [self run: [self helper] with: @[@"--mode", @"prepare", @"--plan", plan,
                                               @"--state-file", statePath()]];
  if (_helper == nil)
    {
      [self become: VTUpdateFailed problem: @"The new version couldn’t be fetched. This copy of Vault is incomplete."];
      return;
    }
  [self become: VTUpdateGetting problem: nil];
  _poll = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self selector: @selector(poll:)
                                         userInfo: nil repeats: YES];
}

- (void) poll: (NSTimer *)t
{
  /* Asked first: what it wrote last is there once it has ended. */
  BOOL running = [_helper isRunning];
  NSString *status, *words;

  if (running)
    return;
  [_poll invalidate];
  _poll = nil;
  _helper = nil;
  status = text(readState()[@"status"]);
  words = text(readState()[@"message"]) ?: @"";
  if ([status isEqual: @"readyToApply"])
    [self become: VTUpdateReady problem: nil];
  else if ([status isEqual: @"manualActionRequired"])
    [self become: VTUpdateFailed problem: [NSString stringWithFormat:
      @"Vault may not change files in its own folder. The new version is checked and lies in %@.",
      [[folder() stringByAppendingPathComponent: @"downloads"] stringByAbbreviatingWithTildeInPath]]];
  else if ([words rangeOfString: @"verif"].location != NSNotFound)
    [self become: VTUpdateFailed problem: @"What was offered isn’t signed by the makers of Vault, or isn’t"
      @" newer. Nothing was changed. Don’t install it by hand either."];
  else
    [self become: VTUpdateFailed problem: @"The new version couldn’t be fetched. Nothing was changed. Try again later."];
}

- (BOOL) putInPlace
{
  NSString *pid = [NSString stringWithFormat: @"%d", [[NSProcessInfo processInfo] processIdentifier]];
  NSString *script = nil;
  NSTask *t = nil;

  if (_state != VTUpdateReady)
    return NO;
  if (![GPUpdaterApplyOutcome claimInstallInDirectory: folder() version: self.found
                                              backend: [[_updater configuration] backend]
                                          downloadURL: [[_offer asset] URL] script: &script error: NULL])
    {
      [self become: VTUpdateFailed problem: @"The new version isn’t there any more. Nothing was changed. Look for it again."];
      return NO;
    }
#ifdef _WIN32
  t = [self run: [self helper] with: @[@"--mode", @"apply", @"--plan",
    [folder() stringByAppendingPathComponent: @"update-plan.json"], @"--state-file", statePath(), @"--wait-pid", pid]];
#else
  /* The helper is inside the AppImage, which goes away when we quit. So it
     left a script for the system's shell. */
  if (script != nil)
    t = [self run: @"/bin/sh" with: @[script, pid]];
#endif
  if (t != nil)
    return YES;
  [GPUpdaterApplyOutcome removeRequestInDirectory: folder()];
  [self become: VTUpdateFailed problem: @"The new version couldn’t be put in place. Nothing was changed."];
  return NO;
}

- (void) dealloc
{
  [_updater setDelegate: nil];
}

@end
#endif
