/* What an administrator can do. Nothing here can show what's in a vault,
 * because the server can't open one. */
#import "VSStore.h"

/// Run one of the administrator's commands. Returns the exit status, or -1 if
/// there is no such command.
int VSAdminRun(NSString *command, ALNPg *database);

/// The help text.
extern const char *const VSAdminHelp;

/// SHA-256 of the first certificate in a PEM file.
NSData *VSFingerprint(NSString *path);
