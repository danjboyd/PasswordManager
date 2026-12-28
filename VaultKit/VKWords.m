/* What the core says, in words, and text to and from it. */
#import "VKPrivate.h"

NSString *
VKWords(VaultStatus s)
{
  switch (s)
    {
      case VAULT_OK: return @"";
      case VAULT_PIN_OVER: return @"Type your passphrase this time. After that, the PIN works again.";
      case VAULT_TOO_SHORT: return @"A PIN has at least 6 numbers or letters.";
      case VAULT_NO_CHIP: return @"This " VK_HERE @" has no security chip that Vault can use.";
      case VAULT_NO_HELLO: return @"Windows Hello can’t unlock Vault now. Type your passphrase this time.";
      case VAULT_SAID_NO: return @"Windows Hello didn’t say yes. Try again, or type your passphrase.";
      case VAULT_WRONG_KEY: return @"That isn’t the right passphrase.";
      case VAULT_NOT_FOUND: return @"It isn’t there any more.";
      case VAULT_EXISTS: return @"There is already a file with that name.";
      case VAULT_READ_ONLY: return @"This copy can be read but not changed.";
      case VAULT_IN_USE: return @"This vault is open in another program. Close it there first.";
      case VAULT_NOT_A_VAULT: return @"This file isn’t a vault, or a newer version made it.";
      case VAULT_DAMAGED: return @"Something in this vault was damaged or changed from outside. Nothing was overwritten.";
      case VAULT_TOO_LARGE: return @"That’s too long. An entry holds up to 64 KB.";
      case VAULT_STORAGE: return @"The file couldn’t be read or written. Check that the disk isn’t full.";
      case VAULT_CRYPTO: return @"This " VK_HERE @" wouldn’t lock any more memory for secrets. Close something and try again.";
      case VAULT_BAD_ARGUMENT: return @"That can’t be used here.";
      case VAULT_UNREADABLE: return @"This file can’t be read. It may be damaged, or of a kind Vault doesn’t know.";
      case VAULT_NO_CLIPBOARD: return @"Nothing could be copied, because the clipboard isn’t available.";
      case VAULT_OFFLINE: return @"The server can’t be reached. Your changes are safe here and will be sent later.";
      case VAULT_BAD_SERVER: return @"The server sent something that doesn’t check out. Nothing it sent was kept.";
      case VAULT_REFUSED: return @"The server refused.";
      case VAULT_RESTORED: return @"The server has lost some changes, as after a restored backup.";
      case VAULT_REMOVED: return @"This " VK_HERE @" was removed from the vault’s list of devices.";
      case VAULT_NO_SERVER: return @"This needs a server that can be reached.";
      case VAULT_DIVERGED: return @"A computer was removed here while the list on the server also changed, so they can’t be joined. Export this vault, pair this " VK_HERE @" as a new one, and import the file there.";
      case VAULT_NEW_DEVICES: return @"Your list of computers has just grown, so nothing was"
        @" removed. Look at it again: a lost computer may have let others in.";
      case VAULT_UNVOUCHED: return @"This recovery code can’t show that this vault is yours, so it"
        @" wasn’t used. Someone may have put another one in its place. Try a saved copy, or another"
        @" of your computers.";
      case VAULT_SIGN_IN: return @"Sign in to your work account first.";
      case VAULT_LOCKED: return @"The vault was locked before that was done.";
      case VAULT_BUG: return @"Something went wrong inside Vault. Lock it and unlock it again.";
    }
  return @"";
}

BOOL
VKCheck(VaultStatus s, NSError **error)
{
  if (s == VAULT_OK)
    return YES;
  if (error != NULL)
    *error = [NSError errorWithDomain: VKErrorDomain code: s
                             userInfo: @{NSLocalizedDescriptionKey: VKWords(s)}];
  return NO;
}

#pragma mark Bytes and IDs

const char *
VKPath(NSString *path)
{
#ifdef _WIN32
  return [path UTF8String];
#else
  return [path fileSystemRepresentation];
#endif
}

NSString *
VKText(VaultBytes b)
{
  if (b.data == NULL || b.length == 0)
    return @"";
  return [[NSString alloc] initWithBytes: b.data length: b.length
                                encoding: NSUTF8StringEncoding] ?: @"";
}

static void
VKClear(void *bytes, size_t length)
{
  volatile uint8_t *p = bytes;

  while (length-- > 0)
    *p++ = 0;
}

/* Foundation turns text into bytes by way of the stack and leaves it there, on a
 * thread that may do nothing else for hours. This covers the same part of it. */
static __attribute__((noinline)) void
VKClearStack(void)
{
  uint8_t room[32 * 1024];

  VKClear(room, sizeof room);
}

/* Lend a string's bytes, and wipe them afterwards. */
VaultStatus
VKWithBytes(NSString *s, VaultStatus (^use)(VaultBytes))
{
  NSUInteger most = [s maximumLengthOfBytesUsingEncoding: NSUTF8StringEncoding];
  NSMutableData *d = [NSMutableData dataWithLength: most + 1];
  BOOL ok = [s length] == 0
    || [s getCString: [d mutableBytes] maxLength: most + 1 encoding: NSUTF8StringEncoding];
  NSUInteger all = [s lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
  VaultStatus r = VAULT_BAD_ARGUMENT;

  /* After the last thing that reads the text. */
  VKClearStack();
  /* Shorter means that there's a zero inside it. */
  if (ok && strlen([d bytes]) == all)
    r = use((VaultBytes){ [d bytes], all });
  VKClear([d mutableBytes], most + 1);
  return r;
}

NSString *
VKKeyOf(VaultID i)
{
  char hex[33];

  for (int n = 0; n < 16; n++)
    snprintf(hex + 2 * n, 3, "%02x", i.bytes[n]);
  return [NSString stringWithUTF8String: hex];
}

VaultID
VKIDOf(NSString *key)
{
  VaultID i = { { 0 } };
  const char *s = [key UTF8String];

  if ([key length] == 32)
    for (int n = 0; n < 16; n++)
      {
        unsigned v = 0;

        sscanf(s + 2 * n, "%2x", &v);
        i.bytes[n] = (uint8_t)v;
      }
  return i;
}

NSString *
VKFolded(NSString *s)
{
  NSString *apart = [s lowercaseString];
  NSCharacterSet *accents;

  /* Most are plain, and there can be thousands. */
  if ([apart canBeConvertedToEncoding: NSASCIIStringEncoding])
    return apart;
  /* GNUstep has no -stringByFoldingWithOptions:. Take letters apart from
   * their accents, and leave the accents out. */
  apart = [apart decomposedStringWithCanonicalMapping];
  accents = [NSCharacterSet characterSetWithRange: NSMakeRange(0x300, 0x70)];
  if ([apart rangeOfCharacterFromSet: accents].location == NSNotFound)
    return apart;
  return [[apart componentsSeparatedByCharactersInSet: accents] componentsJoinedByString: @""];
}

/* The site without what every address has. */
NSString *
VKTidySite(NSString *s)
{
  s = [s stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  for (NSString *p in @[@"https://", @"http://"])
    if ([[s lowercaseString] hasPrefix: p])
      s = [s substringFromIndex: [p length]];
  return [s hasSuffix: @"/"] ? [s substringToIndex: [s length] - 1] : s;
}

#pragma mark Errors

NSError *
VKSaying(VaultStatus s, NSString *what)
{
  return [NSError errorWithDomain: VKErrorDomain code: s
                         userInfo: @{NSLocalizedDescriptionKey: what}];
}

/* What a refusal means depends on what was asked. */
NSError *
VKServerError(VaultStatus s, NSString *reason)
{
  NSString *say = VKWords(s);

  if (s == VAULT_OK)
    return nil;
  if (s == VAULT_REFUSED && [reason isEqual: @"code"])
    say = @"That invitation has been used or has expired. Ask for a new one.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"not-found"])
    say = @"No computer is waiting with that code. Check it, or start again there.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"auth"])
    say = @"The server doesn’t let this " VK_HERE @" in.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"another-server"])
    say = @"That isn’t your server. If it’s a new machine in its place, whoever runs it has to put"
      @" back a backup there first.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"own-certificate"])
    say = @"Your server had a certificate of its own, and what answers now has another kind.";
  else if (s == VAULT_REFUSED && [reason isEqual: @"busy"])
    say = @"The server has had too many tries. Wait a minute and try again.";
  else if (s == VAULT_OFFLINE)
    say = [reason rangeOfString: @"certificate"].location != NSNotFound
      ? @"The server’s certificate isn’t the one this vault trusts, so nothing was sent."
      : @"The server can’t be reached. Check the address and this " VK_HERE @"’s connection.";
  else if (s == VAULT_EXISTS)
    say = @"This vault has a server already.";
  return [NSError errorWithDomain: VKErrorDomain code: s
                         userInfo: @{NSLocalizedDescriptionKey: say}];
}

NSError *
VKSignInError(VaultStatus s, NSString *why)
{
  if (s == VAULT_REFUSED && [why isEqual: @"sign-in-stopped"])
    return VKSaying(s, @"Nobody signed in in time. Nothing was changed.");
  if (s == VAULT_REFUSED && [why isEqual: @"sign-in-admission-denied"])
    return VKSaying(s, @"That account may not use this server. Its administrator decides"
      @" who may.");
  if (s == VAULT_REFUSED && [why isEqual: @"linked"])
    return VKSaying(s, @"That account goes with another vault on this server. Sign in with the"
      @" one you used before.");
  if (s == VAULT_REFUSED && [why hasPrefix: @"sign-in-"])
    return VKSaying(s, @"The sign-in didn’t work. Try again, or ask the server’s administrator.");
  if (s == VAULT_REFUSED && [why isEqual: @"code"])
    return VKSaying(s, @"The sign-in took too long to come back. Try again.");
  return VKServerError(s, why);
}

NSError *
VKNotAnAddress(void)
{
  return VKSaying(VAULT_BAD_ARGUMENT, @"That isn’t a server’s address, such as"
    @" https://passwords.example.");
}
