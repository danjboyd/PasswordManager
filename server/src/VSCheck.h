/* CBOR and the checks in server/check. Values are NSNumber (unsigned), NSData,
 * NSString, NSArray and NSDictionary with NSNumber keys. */
#import <Foundation/Foundation.h>
#include "vault_check.h"

/// CBOR bytes for a value, in the one form the format allows.
NSData *VSEncode(id value);

/// The value in some CBOR, or nil if it isn't strictly well formed.
id VSDecode(NSData *bytes);

/// Run a check. Returns its answer, or nil with the verdict.
NSDictionary *VSCheck(VSCheckKind kind, NSDictionary *request, VSVerdict *verdict);

NSData *VSHash(NSData *bytes);
NSData *VSRandom(NSUInteger length);
NSString *VSHex(NSData *bytes);
NSData *VSUnhex(NSString *text, NSUInteger length);

/// The word for a verdict in a reply.
NSString *VSCode(NSInteger verdict);

/// A field of a request: nil unless it's there and of that kind.
NSData *VSBytes(NSDictionary *m, NSUInteger key, NSUInteger length);
NSArray *VSList(NSDictionary *m, NSUInteger key);
