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
@property (readonly) BOOL needsChoice;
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
 * one, or for a kind that isn't known. */
- (nullable NSString *) codeNow: (nullable NSInteger *)left;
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
- (NSString *) textForField: (VKField)field;
- (void) setText: (nullable NSString *)text forField: (VKField)field;
/* Whether the user typed anything, so leaving should keep it. */
@property (readonly) BOOL isTouched;
@end

/* ---- What an import did ------------------------------------------------ */

@interface VKReport : NSObject
@property (readonly) NSInteger added, already;
@property (readonly) NSArray<NSString *> *lines;
@end

/* ---- The vault --------------------------------------------------------- */

typedef void (^VKDone)(NSError *_Nullable error);

@interface VKVault : NSObject

/* `vaultTool` is the path of the `vault` command, which holds copied secrets. */
- (instancetype) initWithPath: (NSString *)path vaultTool: (NSString *)tool;
/* Where a vault is kept unless the user says otherwise. */
+ (NSString *) defaultPath;

@property (readonly) NSString *path;
@property (readonly) BOOL exists;            /* there's a file to unlock */
@property (readonly) BOOL isUnlocked;
@property (readonly) BOOL isBusy;            /* creating or unlocking */

/* These work in the background and call back on the main thread. The strings
 * are the user's typing; the core's copies are wiped. */
- (void) createWithPassphrase: (NSString *)passphrase done: (VKDone)done;
- (void) unlockWithPassphrase: (NSString *)passphrase done: (VKDone)done;
- (void) restoreCopy: (NSString *)copyPath recoveryCode: (NSString *)code
          passphrase: (NSString *)passphrase done: (VKDone)done;
/* Wipes every key and opened entry. A draft is kept, encrypted. */
- (void) lock;

/* ---- Reading ---- */

/* The list for the current search, sorted; the draft, if any, comes first. */
@property (readonly) NSArray<VKRow *> *rows;
@property (copy, nonatomic) NSString *search;
@property (nonatomic) BOOL showsDeleted;
@property (readonly) NSInteger count;        /* all of them, whatever the search */
@property (readonly) BOOL hasCategories;     /* the list groups by them */
- (nullable VKRow *) rowForKey: (NSString *)key;
- (nullable VKEntry *) entryForKey: (NSString *)key;
/* Other entries with this password, by title. For "Also used for Mail". */
- (NSArray<NSString *> *) titlesUsingPassword: (NSString *)password
                                       except: (nullable NSString *)key;

/* ---- Changing. Each says what it did in `message`, with Undo. ---- */

@property (readonly, nullable) VKDraft *draft;
- (VKDraft *) startDraft;                    /* or the one there is */
/* Change what the draft is. What was typed stays. */
- (void) setDraftKind: (VKKind)kind;
- (void) discardDraft;
/* Returns the new entry's key. */
- (nullable NSString *) saveDraft: (NSError **)error;
- (BOOL) setText: (NSString *)text forField: (VKField)field
           ofKey: (NSString *)key error: (NSError **)error;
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

/* ---- Safety and files ---- */

@property (readonly) BOOL hasRecoveryCode;
@property (readonly) BOOL hasSavedCopy;
- (nullable NSString *) addRecoveryCode: (NSError **)error;
- (BOOL) writeCopyTo: (NSString *)path error: (NSError **)error;
- (BOOL) exportKeePassTo: (NSString *)path password: (NSString *)password
                   error: (NSError **)error;
- (BOOL) exportCSVTo: (NSString *)path error: (NSError **)error;
+ (BOOL) fileNeedsPassword: (NSString *)path;
- (void) importFile: (NSString *)path password: (NSString *)password
               done: (void (^)(VKReport *_Nullable, NSError *_Nullable))done;

/* ---- The status bar ---- */

/* What just happened, in one sentence. Empty when there's nothing to say. */
@property (readonly) NSString *message;
- (void) say: (NSString *)message;
/* Something quiet that stays: no recovery code yet, or the lock countdown. */
@property (readonly) NSString *reminder;

/* ---- Locking by itself ---- */

@property (nonatomic) NSTimeInterval lockAfter;   /* 300 */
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
