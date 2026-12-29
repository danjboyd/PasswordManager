/* VaultKit: what every app shares. Foundation only, so it builds under
 * GNUstep and on Apple's systems. It holds the wording, search, undo,
 * drafts and lock timing, over the core's C interface (vault.h).
 *
 * Secrets: an NSString can't be wiped, so secrets stay in the core until
 * they're shown. -textForField: and the like make a string; ask for one only
 * to put it on the screen. Copying goes straight from the core.
 *
 * Everything here is for the main thread. */
#import <Foundation/Foundation.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
/* What the thing it runs on is called, for sentences such as "On this Mac only". */
#if defined(__APPLE__) && TARGET_OS_IPHONE
#define VK_HERE @"iPhone"
#elif defined(__APPLE__)
#define VK_HERE @"Mac"
#else
#define VK_HERE @"computer"
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VKKind) {
  VKKindLogin = 1, VKKindWiFi, VKKindCard, VKKindNote
};

/* The numbers in format/FORMAT.md. VKFieldSite is ours: sites are a list. */
typedef NS_ENUM(NSInteger, VKField) {
  VKFieldTitle = 1, VKFieldCategory = 3, VKFieldUsername = 4, VKFieldSite = 5,
  VKFieldNetwork = 6, VKFieldPassword = 20, VKFieldOneTimeCode = 21,
  VKFieldNotes = 22, VKFieldSecurity = 23, VKFieldCardName = 24,
  VKFieldCardNumber = 25, VKFieldCardExpiry = 26, VKFieldCardCode = 27,
  VKFieldText = 29
};

/* The word beside a value, such as "Sign-in name". */
NSString *VKFieldLabel(VKField field);
/* Hidden until asked for. */
BOOL VKFieldIsHidden(VKField field);
/* The fields of a kind in the order they're shown, as NSNumbers. */
NSArray<NSNumber *> *VKFieldsOfKind(VKKind kind);
/* Those shown even when they're empty. The others are offered by a button. */
NSArray<NSNumber *> *VKMainFieldsOfKind(VKKind kind);
/* What Return and the main button copy: the password, the card number... */
VKField VKMainSecretOfKind(VKKind kind);
NSString *VKKindName(VKKind kind);

extern NSString *const VKErrorDomain;   /* codes are VaultStatus, in vault.h */

/* The vault locked, by hand or by itself. The object is the VKVault. */
extern NSString *const VKVaultDidLockNotification;
/* Entries, the message or the lock countdown changed. */
extern NSString *const VKVaultDidChangeNotification;

/* ---- A row of the list ------------------------------------------------- */

@interface VKRow : NSObject
@property (readonly) NSString *key;          /* its ID, as 32 hex digits */
@property (readonly) VKKind kind;
@property (readonly) NSString *title;
@property (readonly) NSString *subtitle;     /* the sign-in name, or nothing */
@property (readonly) NSString *username, *category, *network, *site;
@property (readonly) NSString *vaultKey;     /* which vault it's in */
@property (readonly) NSString *vaultName;    /* empty for the main private one */
@property (readonly) BOOL needsChoice;
@property (readonly) BOOL hasCode;           /* there's a one-time code */
@property (readonly) BOOL hasPassword;       /* there was ever one. Only in loginsToSuggest */
@property (readonly) BOOL isDraft;           /* the unsaved "New password" */
@end

/* ---- An opened entry --------------------------------------------------- */

@interface VKEarlier : NSObject
@property (readonly) NSInteger index;
@property (readonly) NSString *when;         /* "12 days ago" */
@end

@interface VKEntry : NSObject
@property (readonly) NSString *key;
@property (readonly) VKKind kind;
@property (readonly) NSString *title;
- (BOOL) hasField: (VKField)field;
- (NSString *) textForField: (VKField)field;
- (NSUInteger) lengthOfField: (VKField)field;
/* The one-time code for this moment and the seconds it has left. nil without
 * one, or for a kind that isn't known. Empty if it counts. */
- (nullable NSString *) codeNow: (nullable NSInteger *)left;
/* Whether there's a new code for each use, instead of each half minute. */
@property (readonly) BOOL codeCounts;
/* "Changed 12 days ago" */
@property (readonly) NSString *changedText;
/* Earlier passwords, newest first. */
@property (readonly) NSArray<VKEarlier *> *earlier;
- (NSString *) earlierPassword: (NSInteger)index;
/* Values two devices set apart, when there's something to choose. */
- (NSArray<NSString *> *) choicesForField: (VKField)field;
@end

/* ---- An entry being added ---------------------------------------------- */

@interface VKDraft : NSObject
@property (nonatomic) VKKind kind;
/* Where it will go. nil is the private vault, whatever the list shows. */
@property (copy, nonatomic, nullable) NSString *vaultKey;
- (NSString *) textForField: (VKField)field;
- (void) setText: (nullable NSString *)text forField: (VKField)field;
/* Whether the user typed anything, so leaving should keep it. */
@property (readonly) BOOL isTouched;
/* The password is still the one we made, so there's no advice to give. */
@property (readonly) BOOL hasMadePassword;
@end

/* ---- What an import did ------------------------------------------------ */

@interface VKReport : NSObject
@property (readonly) NSInteger added, already;
/* What was counted: one-time codes, and not entries. */
@property (readonly) BOOL isCodes;
/* "3 codes were added." and "1 was here already, so it was left alone." */
@property (readonly) NSArray<NSString *> *summary;
@property (readonly) NSArray<NSString *> *lines;
@end

/* What a code beside its password is good for, in plain words. */
extern NSString *const VKCodeAdvice;

/* A line of the one-time codes. */
@interface VKCode : NSObject
@property (readonly) VKRow *row;
/* "287 082", or for one that counts what to do. */
@property (readonly) NSString *text;
/* Seconds, and which part of its time that is, from 1 to 0. 0 if it counts. */
@property (readonly) NSInteger left;
@property (readonly) double part;
/* What's true now, each second. The entry is only opened for a new code. */
- (void) refresh;
@end

/* ---- Health ------------------------------------------------------------ */

@interface VKRisk : NSObject
@property (readonly) VKRow *row;
@property (readonly) BOOL reused, weak, old;
/* Someone who was removed from its vault could still know it. */
@property (readonly) BOOL seen;
/* The names of the other entries with the same password. */
@property (readonly) NSArray<NSString *> *sharers;
/* "Also used for Mail and Shop.", or nil */
@property (readonly, nullable) NSString *sharedText;
/* All of it, in sentences. */
@property (readonly) NSString *why;
@end

/* ---- Computers --------------------------------------------------------- */

@interface VKDevice : NSObject
@property (readonly) NSString *key, *name;
@property (readonly) BOOL isThis, isRecoveryCode;
/* The names of those that it let in, itself or through others. */
@property (readonly) NSArray<NSString *> *letIn;
@end

/* A new computer that shows a code, before it's let in. */
@interface VKAsking : NSObject
@property (readonly) NSString *name;
@end

/* ---- Send to computer -------------------------------------------------- */

/* A page on somebody's computer that waits for one password. */
@interface VKWaitingPage : NSObject
@property (readonly) NSString *words;       /* "Maple 47": the page shows them too */
@property (readonly) NSString *address;     /* "passwords.example/get" */
@end

/* ---- Vaults and the people in them ------------------------------------- */

typedef NS_ENUM(NSInteger, VKRole) {
  VKRoleMember = 1, VKRoleOwner, VKRoleRecovery
};

@interface VKPerson : NSObject
@property (readonly) NSString *code;         /* 20 letters; it isn't secret */
@property (readonly) NSString *name;         /* "You", or "Someone you haven’t named" */
@property (readonly) VKRole role;
@property (readonly) BOOL isMe;
@property (readonly) BOOL hasName;
@property (readonly) BOOL wasRecovered;      /* the company let them in */
/* For a line under the name. Whoever has no name yet is told by their code. */
@property (readonly) NSString *about;
/* For a sentence: the name, or "the person with code ABCD-…". */
@property (readonly) NSString *who;
@end

@interface VKVaultInfo : NSObject
@property (readonly) NSString *key;
@property (readonly) NSString *serverKey;
/* "Private" for that one. With several servers, the others' names start with
 * their server's, as in "Work · Team", or are only that. */
@property (readonly) NSString *name;
@property (readonly) NSString *ownName;      /* without the server */
@property (readonly) BOOL isPrivate;
@property (readonly) BOOL isOwner;           /* may change who's in it */
@property (readonly) BOOL hasLeft;           /* this person was removed */
@property (readonly) NSInteger count;        /* its entries */
/* People who can read it: this person first, then by name. */
@property (readonly) NSArray<VKPerson *> *people;
/* The company's recovery, if the vault allows that. */
@property (readonly, nullable) VKPerson *recovery;
/* Recovery let someone in, and this person hasn't said that they know why. */
@property (readonly) BOOL recoveryWasUsed;
/* What stopped it from syncing, in a sentence, or empty. */
@property (readonly) NSString *problem;
@end

/* A QR code of something that isn't secret: rows of equal length from the top, a
 * byte for each square, '1' for dark. nil if it's too long for one. */
NSData *_Nullable VKSquares(NSString *text);

/* Company recovery with its whole key. Let go of it soon, and when the vault
 * locks. */
@interface VKCompany : NSObject
@property (readonly) NSString *code;         /* for vaults to allow it with; not secret */
@property (readonly) NSInteger pieceCount;   /* 0 unless it was just made */
- (NSString *) pieceAtIndex: (NSInteger)i;
/* Everyone in the vaults that allow it, by code. Nobody has a name here. */
@property (readonly) NSArray<VKPerson *> *people;
- (NSArray<VKVaultInfo *> *) vaultsOf: (VKPerson *)person;
/* Whether a piece was typed whole and without a mistake. */
+ (BOOL) isPiece: (NSString *)text;
@end

typedef NS_ENUM(NSInteger, VKSyncState) {
  VKSyncNone,          /* no server: the vault is on this computer only */
  VKSyncStarting,      /* not heard from it since unlocking */
  VKSyncDone,
  VKSyncWaiting,       /* can't be reached; changes wait here */
  VKSyncStopped,       /* it needs a person: see syncProblem */
  VKSyncRestored,      /* it lost changes: ask, then -confirmRestoredServer */
  VKSyncSignIn         /* time to sign in to the work account again */
};

typedef NS_ENUM(NSInteger, VKLoss) {
  VKLossNone, VKLossUnsent, VKLossAlone, VKLossClosed
};

typedef void (^VKDone)(NSError *_Nullable error);

/* ---- A server ----------------------------------------------------------
 * A vault can use several, such as one at home and one at work. The first is
 * the main one, which may not be connected at all. What can take a while calls
 * back on the main thread. Once a server is connected, syncing goes on by
 * itself while the vault is open. */

@interface VKServer : NSObject
@property (readonly) NSString *key;
@property (readonly) BOOL isMain;
/* Only on this person's other computers so far. All it has is a name, an
 * address and what's under "On every computer". */
@property (readonly) BOOL isElsewhere;
/* What to call it: its name, or its address, or "This computer". */
@property (readonly) NSString *title;
@property (readonly) BOOL hasName;
@property (readonly, nullable) NSString *address;
@property (readonly) VKSyncState state;
/* The state in a few words, such as "Synced" or "Offline, 2 changes waiting". */
@property (readonly) NSString *stateText;
/* What stopped it and what to do, in sentences. Empty unless it's stopped. */
@property (readonly) NSString *problem;
/* What answers at its address has another certificate than before, so nothing is
 * sent. It can be a new machine in place of the old one, or another network's.
 * Show -strangeText and offer to look: -[VKVault meetServer:done:] gives the
 * fingerprint, a person compares it, and -trust:done: goes on with it. */
@property (readonly) BOOL isStrange;
@property (readonly) NSString *strangeText;
- (void) trust: (NSString *)fingerprint done: (VKDone)done;
/* If the fingerprint is empty, there's nothing to compare. The server had its
 * own certificate and now has one that anybody's could be, so ask -publicText
 * first and then use this. -trust:done: refuses it. */
@property (readonly) NSString *publicText;
- (void) trustPublic: (VKDone)done;
- (void) syncNow;
/* An owner said that the server was put back from a backup. */
- (void) confirmRestored;
- (void) joinWithInvitation: (NSString *)invitation done: (VKDone)done;
/* For a vault that was brought back with its recovery code. The fingerprint is
 * empty if there's nothing to compare. See -[VKVault meetServer:done:]. */
- (void) reconnectTo: (NSString *)address fingerprint: (NSString *)fingerprint
        recoveryCode: (NSString *)code done: (VKDone)done;
/* `open` gets the page of a work account to open in a browser. The rest waits
 * for that, for 5 minutes at most; see -[VKVault stopSignIn]. An address
 * connects to that server. nil is for signing in again to the one it has. */
- (void) signInTo: (nullable NSString *)address fingerprint: (NSString *)fingerprint
             open: (void (^)(NSString *url))open done: (VKDone)done;
/* This computer first, then by name, then recovery codes. */
@property (readonly) NSArray<VKDevice *> *devices;
- (void) removeDevice: (NSString *)key done: (VKDone)done;
- (void) findComputerWithCode: (NSString *)code
                         done: (void (^)(VKAsking *_Nullable, NSError *_Nullable))done;
- (void) letIn: (VKAsking *)computer done: (VKDone)done;
/* Send to computer: what to open there, such as "passwords.example/get". */
- (void) findPage: (void (^)(NSString *_Nullable address, NSError *_Nullable error))done;
/* What the code there leads to. Nothing is sent yet: a person must see the same
 * words on that computer. */
- (void) findPageWithCode: (NSString *)code
                     done: (void (^)(VKWaitingPage *_Nullable, NSError *_Nullable))done;
/* One entry's username and password. It must be on this server. */
- (void) send: (NSString *)key toPage: (VKWaitingPage *)page done: (VKDone)done;
@property (readonly) BOOL hasRecoveryCode;
/* If it's connected it has to be told, so this can take a moment. */
- (void) addRecoveryCode: (void (^)(NSString *_Nullable code, NSError *_Nullable error))done;
/* What others on it need to let this person in. They must get it from this
 * person. */
@property (readonly) NSString *personCode;
/* What removing it from this computer would lose. */
@property (readonly) VKLoss loss;
/* Company recovery, for administrators. The first makes the pieces of its key,
 * from 2 to 16, and the second puts it together from two. */
- (void) startCompanyWithInvitation: (NSString *)invitation pieces: (NSInteger)n
                               done: (void (^)(VKCompany *_Nullable, NSError *_Nullable))done;
- (void) openCompanyWithCode: (NSString *)code piece: (NSString *)first piece: (NSString *)second
                        done: (void (^)(VKCompany *_Nullable, NSError *_Nullable))done;
/* Let someone into those vaults, as an owner. */
- (void) company: (VKCompany *)company letPerson: (NSString *)code
      intoVaults: (NSArray<VKVaultInfo *> *)vaults done: (VKDone)done;
@end

/* ---- The vault --------------------------------------------------------- */

@interface VKVault : NSObject

/* `vaultTool` is the path of the `vault` command, which holds copied secrets. */
- (instancetype) initWithPath: (NSString *)path vaultTool: (NSString *)tool;
/* Where a vault is kept unless the user says otherwise. */
+ (NSString *) defaultPath;
/* What this one is called on others. The computer's own name at first. */
@property (copy, nonatomic) NSString *deviceName;
/* For a system where no `vault` command can hold what's copied, as on a phone:
 * this copies it instead, and sees to it that it goes away in 30 seconds. */
@property (copy, nonatomic, nullable) BOOL (^copier)(NSString *secret);

@property (readonly) NSString *path;
@property (readonly) BOOL exists;            /* there's a file to unlock */
@property (readonly) BOOL isUnlocked;
@property (readonly) BOOL isBusy;            /* creating or unlocking */
/* YES while VKVaultDidChange tells of something that a server sent. A screen may
 * then wait with drawing itself again until nobody types. */
@property (readonly) BOOL isArriving;

/* These work in the background and call back on the main thread. The strings
 * are the user's typing; the core's copies are wiped. */
- (void) createWithPassphrase: (NSString *)passphrase done: (VKDone)done;
- (void) unlockWithPassphrase: (NSString *)passphrase done: (VKDone)done;
/* Whether a PIN opens it now. After a restart, or too many wrong ones, only
 * the passphrase does, and that brings the PIN back. */
@property (readonly) BOOL takesPIN;
- (void) unlockWithPIN: (NSString *)pin done: (VKDone)done;
/* Whether this computer has a security chip that can check one. */
@property (readonly) BOOL canHavePIN;
@property (readonly) BOOL hasPIN;
- (void) choosePIN: (NSString *)pin passphrase: (NSString *)passphrase done: (VKDone)done;
- (BOOL) removePIN: (NSError **)error;

/* A key that this device's secure hardware holds, for a face or a finger. Give
 * it to the hardware and keep no copy. */
@property (readonly) BOOL takesHeldKey;
@property (readonly) BOOL isHeld;
- (void) holdKeyWithPassphrase: (NSString *)passphrase
                          done: (void (^)(NSMutableData *_Nullable key, NSError *_Nullable error))done;
- (BOOL) letGoOfKey: (NSError **)error;
/* Windows Hello. It keeps no key for us, so it works once the passphrase was
 * typed since the app started, and `keep…` is called after each such time. Each
 * of these asks the person. */
@property (readonly) BOOL canUseHello;       /* looked up in the background: NO until it's known */
@property (readonly) BOOL takesHello;        /* it can unlock now */
- (void) keepForHelloWithPassphrase: (NSString *)passphrase done: (VKDone)done;
- (void) unlockWithHello: (VKDone)done;
- (BOOL) stopUsingHello: (NSError **)error;
/* These wipe the key when they're done with it. */
- (void) unlockWithHeldKey: (NSMutableData *)key done: (VKDone)done;
/* Only to read, though the app may have the vault open: for filling passwords in.
 * It doesn't sync. */
- (void) openToFillWithHeldKey: (NSMutableData *)key done: (VKDone)done;
/* The logins that belong to a web page's owner, the page's own host first. */
- (NSArray<VKRow *> *) rowsForPage: (NSString *)page;
/* The entries that have a one-time code: those the list shows, or with `words`
 * all that have them in their name, sign-in name or site. */
- (NSArray<VKCode *> *) codesMatching: (nullable NSString *)words;
- (BOOL) copyCode: (VKCode *)code error: (NSError **)error;
/* An entry's code for this moment, as [VKEntry codeNow:], while the entry stays closed.
 * For one that counts, the last one given since unlocking, or nothing yet. */
- (nullable NSString *) codeForKey: (NSString *)key left: (nullable NSInteger *)left
                             lasts: (nullable NSInteger *)lasts;
/* What QR codes in a picture say, one on each line, or nil without any. A byte
 * for each point, 0 black and 255 white, row by row from the top. */
+ (nullable NSString *) textInPicture: (NSData *)grey width: (NSInteger)width;
/* The same for whatever was copied: a picture or an address. nil if it has none. */
+ (nullable NSString *) copiedCodesWithDecoder: (NSString *_Nullable (^)(NSData *png))decode;
/* Bring in codes from such text. */
- (void) importCodes: (NSString *)text done: (void (^)(VKReport *_Nullable, NSError *_Nullable))done;
/* Every login with a site and a sign-in name, whatever the list shows now. Only
 * those two, the key, hasCode and hasPassword are filled in. */
- (NSArray<VKRow *> *) loginsToSuggest;
/* Another number whenever the list was read anew. A search doesn't change it. */
@property (readonly) NSUInteger listNumber;
- (void) restoreCopy: (NSString *)copyPath recoveryCode: (NSString *)code
          passphrase: (NSString *)passphrase done: (VKDone)done;
/* This vault itself, when its passphrase is forgotten. A server has to be
 * connected again afterwards, with the same code. */
- (void) recoverWithCode: (NSString *)code newPassphrase: (NSString *)passphrase done: (VKDone)done;
/* From the server with the recovery code alone, when every computer is lost.
 * `fingerprint` comes from -meetServer:done:, and a person has compared it.
 * `open` is only called if a work account must sign in first. See -stopSignIn. */
- (void) recoverFromServer: (NSString *)address fingerprint: (NSString *)fingerprint
              recoveryCode: (NSString *)code passphrase: (NSString *)passphrase
                      open: (void (^)(NSString *url))open done: (VKDone)done;
/* Make this computer's vault from another computer's, through their server.
 * `showCode` gets the code to type there. Then it waits, for 10 minutes at most. */
- (void) pairWithServer: (NSString *)address passphrase: (NSString *)passphrase
               showCode: (void (^)(NSString *code))showCode done: (VKDone)done;
/* Stop waiting. `done` is called with an error. */
- (void) stopPairing;
/* Wipes every key and opened entry. A draft is kept, encrypted. */
- (void) lock;

/* ---- Reading ---- */

/* The list for the current search, sorted; the draft, if any, comes first. */
@property (readonly) NSArray<VKRow *> *rows;
@property (copy, nonatomic) NSString *search;
@property (nonatomic) BOOL showsDeleted;
@property (copy, nonatomic, nullable) NSString *shownVault;   /* or nil for all */
@property (readonly) NSInteger count;        /* all of them, whatever the search */
@property (readonly) BOOL hasCategories;     /* the list groups by them */
- (nullable VKRow *) rowForKey: (NSString *)key;
- (nullable VKEntry *) entryForKey: (NSString *)key;
/* What goes under a row's title: with the vault, unless only that is shown. */
- (NSString *) subtitleOf: (VKRow *)row;
/* Other entries with this password, by title. For "Also used for Mail". */
- (NSArray<NSString *> *) titlesUsingPassword: (NSString *)password
                                       except: (nullable NSString *)key;

/* ---- Changing. Each says what it did in `message`, with Undo. ---- */

@property (readonly, nullable) VKDraft *draft;
- (VKDraft *) startDraft;
/* Another password that Vault made. */
- (void) remakeDraftPassword;                    /* or the one there is */
/* Change what the draft is. What was typed stays. */
- (void) setDraftKind: (VKKind)kind;
- (void) discardDraft;
/* Returns the new entry's key. */
- (nullable NSString *) saveDraft: (NSError **)error;
- (BOOL) setText: (NSString *)text forField: (VKField)field
           ofKey: (NSString *)key error: (NSError **)error;
/* A new password that was typed or copied but doesn't replace the old one yet.
 * It's kept like the draft, also while Vault is locked, until it replaces the
 * old one or nil takes its place. -keepUnfinished writes it down at once, for one
 * that was copied: the site may have it already. */
- (nullable NSString *) waitingPasswordForKey: (NSString *)key;
- (void) keepWaitingPassword: (nullable NSString *)password forKey: (NSString *)key;
- (void) keepUnfinished;
- (BOOL) deleteKey: (NSString *)key error: (NSError **)error;
- (BOOL) restoreKey: (NSString *)key error: (NSError **)error;
- (BOOL) purgeKey: (NSString *)key error: (NSError **)error;
- (BOOL) canUndo;
/* The message is about the change that Undo takes back, so offer it there. */
- (BOOL) messageHasUndo;
/* Returns the key of the entry it changed. */
- (nullable NSString *) undo: (NSError **)error;
- (NSString *) generatePassword;

/* ---- Copying ---- */

- (BOOL) copyField: (VKField)field ofKey: (NSString *)key error: (NSError **)error;
/// One of the values that two devices set apart.
- (BOOL) copyChoice: (NSUInteger)index field: (VKField)field ofKey: (NSString *)key
              error: (NSError **)error;
- (BOOL) copyEarlier: (NSInteger)index ofKey: (NSString *)key error: (NSError **)error;
- (BOOL) copyText: (NSString *)text named: (NSString *)name error: (NSError **)error;

/* Whether OpenVault's vaultctl is set up on this computer. */
@property (readonly) BOOL hasOpenVault;
/* Copy an entry's main secret to OpenVault, under a name of OpenVault's. */
- (void) sendKey: (NSString *)key toOpenVaultAs: (NSString *)name
            done: (void (^)(NSError *_Nullable error))done;

/* ---- Safety and files ---- */

@property (readonly) BOOL hasRecoveryCode;
@property (readonly) BOOL hasSavedCopy;
/* "Saved yesterday", or "None yet". */
- (NSString *) savedCopyText;
/* The main server's. The others' are apart: see VKServer. */
- (void) addRecoveryCode: (void (^)(NSString *_Nullable code, NSError *_Nullable error))done;
/* One file for each server: the others' names go after the file's own. */
- (BOOL) writeCopyTo: (NSString *)path error: (NSError **)error;
- (BOOL) exportKeePassTo: (NSString *)path password: (NSString *)password
                   error: (NSError **)error;
- (BOOL) exportCSVTo: (NSString *)path error: (NSError **)error;
+ (BOOL) fileNeedsPassword: (NSString *)path;
- (void) importFile: (NSString *)path password: (NSString *)password
               done: (void (^)(VKReport *_Nullable, NSError *_Nullable))done;

/* ---- Advice ---- */

/* From 0 to 4; below 3 is weak. For what someone is typing, and nothing else. */
+ (NSInteger) strengthOf: (NSString *)password;
/* "Easy to guess" and so on. Empty for no password. */
+ (NSString *) strengthText: (NSString *)password;
/* Looks at every password in the background. Rows of the current vault. */
- (void) checkHealth: (void (^)(NSArray<VKRisk *> *_Nullable, NSError *_Nullable))done;
- (void) changePassphrase: (NSString *)current to: (NSString *)passphrase done: (VKDone)done;

/* ---- Servers ---- */

/* The main one first, then the others by name, then those elsewhere. */
@property (readonly) NSArray<VKServer *> *servers;
@property (readonly) VKServer *mainServer;
- (nullable VKServer *) serverForKey: (NSString *)key;
/* Those that need a person, or can't be reached, for one line that says so. */
@property (readonly, nullable) VKServer *troubledServer;
/* Something that was asked of a server isn't finished. */
@property (readonly) BOOL isWorking;
/* The fingerprint is empty if there's nothing to compare. */
- (void) meetServer: (NSString *)address
               done: (void (^)(NSString *_Nullable fingerprint, NSError *_Nullable error))done;
/* Use one more, by any name. If it doesn't work out, nothing is left of it.
 * The first two are for a new account there. The others bring the vault that
 * this person has there already. */
- (void) joinWithInvitation: (NSString *)invitation as: (NSString *)name done: (VKDone)done;
- (void) signInTo: (NSString *)address fingerprint: (NSString *)fingerprint as: (NSString *)name
             open: (void (^)(NSString *url))open done: (VKDone)done;
- (void) pairWithServer: (NSString *)address as: (NSString *)name
               showCode: (void (^)(NSString *code))showCode done: (VKDone)done;
- (void) recoverFromServer: (NSString *)address fingerprint: (NSString *)fingerprint
              recoveryCode: (NSString *)code as: (NSString *)name
                      open: (void (^)(NSString *url))open done: (VKDone)done;
- (BOOL) callServer: (NSString *)key name: (NSString *)name error: (NSError **)error;
/* Take one off this computer, whatever that loses, or one that's elsewhere off
 * the list on every computer. */
- (BOOL) removeServer: (NSString *)key error: (NSError **)error;
/* Whether this person's other computers hear about servers. */
@property (readonly) BOOL bringsServers;
- (BOOL) bringServers: (BOOL)bring error: (NSError **)error;

/* The main server's, for short. */
@property (readonly, nullable) NSString *serverAddress;
@property (readonly) VKSyncState syncState;
@property (readonly) NSString *syncText, *syncProblem, *personCode;
@property (readonly) NSArray<VKDevice *> *devices;
- (void) joinWithInvitation: (NSString *)invitation done: (VKDone)done;

/* The same for a code that could be from any of this person's servers. */
- (void) findPageWithCode: (NSString *)code
                     done: (void (^)(VKServer *_Nullable, VKWaitingPage *_Nullable, NSError *_Nullable))done;
/* The server that an entry is on, or nil if it's on this computer only. */
- (nullable VKServer *) serverOfKey: (NSString *)key;
/* The logins and Wi-Fi networks that are on a server, whatever the list shows. */
- (NSArray<VKRow *> *) rowsToSendThrough: (VKServer *)server matching: (NSString *)search;
/* What a picture for a guest's phone says, so that it can join a Wi-Fi network.
 * nil if it isn't one, or devices disagree about its password. */
- (nullable NSString *) guestCodeOfKey: (NSString *)key;

/* ---- Vaults and people ----
 * The private vault comes first, then the others by name. */

@property (readonly) NSArray<VKVaultInfo *> *vaults;
- (nullable VKVaultInfo *) vaultForKey: (NSString *)key;
/* Returns the new vault's key. */
- (nullable NSString *) makeVault: (NSString *)name on: (VKServer *)server
                            error: (NSError **)error;
/* Returns the entry's new key. The vault may be on another server. */
- (nullable NSString *) moveKey: (NSString *)key toVault: (NSString *)vault
                          error: (NSError **)error;
- (BOOL) callPerson: (NSString *)code name: (NSString *)name error: (NSError **)error;
- (BOOL) knowWhyRecoveryWasUsedIn: (NSString *)vault error: (NSError **)error;
/* These are for owners, and need the server. */
- (void) letPerson: (NSString *)code named: (NSString *)name as: (VKRole)role
         intoVault: (NSString *)vault done: (VKDone)done;
/* Gives what they could read, as rows whose passwords should be changed. */
- (void) removePerson: (NSString *)code fromVault: (NSString *)vault
                 done: (void (^)(NSArray<VKRow *> *_Nullable, NSError *_Nullable))done;
- (void) renameVault: (NSString *)vault to: (NSString *)name done: (VKDone)done;
/* All that someone who was removed could still know. Also in -checkHealth:. */
- (void) findSeen: (void (^)(NSArray<VKRow *> *_Nullable, NSError *_Nullable))done;
/* Stop listing one, though its password is the same. */
- (BOOL) forgetSeen: (NSString *)key error: (NSError **)error;

/* ---- Work accounts ---- */

/* Stop waiting for the browser. `done` is called with an error. */
- (void) stopSignIn;
@property (readonly) BOOL isSigningIn;

/* ---- The status bar ---- */

/* What just happened, in one sentence. Empty when there's nothing to say. */
@property (readonly) NSString *message;
- (void) say: (NSString *)message;
/* Something quiet that stays: no recovery code yet, or the lock countdown. */
@property (readonly) NSString *reminder;

/* ---- Locking by itself ---- */

@property (nonatomic) NSTimeInterval lockAfter;   /* 300 */
/* The same, remembered in the vault. */
- (BOOL) rememberLockAfter: (NSTimeInterval)seconds error: (NSError **)error;
/* Call on every key press and mouse press. */
- (void) userIsHere;
/* Lock if it's time, and update the countdown. The app calls it each second. */
- (void) tick;

@end

/* "today", "yesterday", "12 days ago", "3 years ago" */
NSString *VKAgo(NSTimeInterval seconds, NSDate *now);

/* Keep other programs out of this one's memory. Call it first in main(). */
void VKProtectProcess(void);

NS_ASSUME_NONNULL_END
