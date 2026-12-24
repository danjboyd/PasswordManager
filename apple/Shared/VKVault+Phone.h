/* VaultKit for Swift: the same calls under names that read well there. What
 * goes wrong becomes the vault's message, which every screen shows. */
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

@interface VKVault (Phone)
+ (instancetype) phoneVault: (NSString *)path name: (NSString *)name
                     copier: (BOOL (^)(NSString *))copier NS_SWIFT_NAME(phone(path:name:copier:));
- (void) phCreate: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(make(passphrase:done:));
- (void) phUnlock: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(open(passphrase:done:));
- (void) phRestore: (NSString *)path code: (NSString *)code passphrase: (NSString *)passphrase
              done: (void (^)(NSString *problem))done NS_SWIFT_NAME(restore(copy:code:passphrase:done:));
- (void) phPair: (NSString *)address passphrase: (NSString *)passphrase show: (void (^)(NSString *))show
           done: (void (^)(NSString *problem))done NS_SWIFT_NAME(pair(address:passphrase:show:done:));
/* The fingerprint is nil after a problem, and empty with nothing to compare. */
- (void) phMeet: (NSString *)address done: (void (^)(NSString *_Nullable print, NSString *problem))done
  NS_SWIFT_NAME(meet(address:done:));
- (void) phRecover: (NSString *)address print: (NSString *)print code: (NSString *)code
        passphrase: (NSString *)passphrase page: (void (^)(NSString *))page
              done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(recover(address:print:code:passphrase:page:done:));

- (nullable VKRow *) phRow: (NSString *)key NS_SWIFT_NAME(row(_:));
- (nullable VKEntry *) phEntry: (NSString *)key NS_SWIFT_NAME(entry(_:));
- (NSString *) phUnder: (VKRow *)row NS_SWIFT_NAME(under(_:));
/* "Easy to guess. Also used for Mail." */
- (NSString *) phAdvice: (NSString *)password typed: (BOOL)typed except: (nullable NSString *)key
  NS_SWIFT_NAME(advice(on:typed:except:));
- (BOOL) phCopy: (VKField)field of: (NSString *)key NS_SWIFT_NAME(copy(field:of:));
- (BOOL) phCopyText: (NSString *)text name: (NSString *)name NS_SWIFT_NAME(copy(text:name:));
- (BOOL) phSet: (NSString *)text field: (VKField)field of: (NSString *)key
  NS_SWIFT_NAME(set(text:field:of:));
- (BOOL) phDelete: (NSString *)key NS_SWIFT_NAME(remove(_:));
- (BOOL) phPutBack: (NSString *)key NS_SWIFT_NAME(putBack(_:));
- (BOOL) phPurge: (NSString *)key NS_SWIFT_NAME(purge(_:));
- (nullable NSString *) phUndo NS_SWIFT_NAME(takeBack());
- (void) phDraftKind: (VKKind)kind NS_SWIFT_NAME(makeDraft(_:));
- (nullable NSString *) phSaveDraft NS_SWIFT_NAME(keepDraft());
- (NSString *) phNewPassword NS_SWIFT_NAME(newPassword());
- (void) phHealth: (void (^)(NSArray<VKRisk *> *))done NS_SWIFT_NAME(health(done:));
- (void) phSay: (NSString *)words NS_SWIFT_NAME(tell(_:));
- (void) phLockAfter: (NSTimeInterval)seconds NS_SWIFT_NAME(setLock(after:));
- (BOOL) phSaveCopy: (NSString *)path NS_SWIFT_NAME(saveCopy(to:));
+ (BOOL) phNeedsPassword: (NSString *)path NS_SWIFT_NAME(needsPassword(_:));
- (void) phBringIn: (NSString *)path password: (NSString *)password done: (void (^)(NSString *report))done
  NS_SWIFT_NAME(bringIn(path:password:done:));
- (void) phChangePassphrase: (NSString *)old to: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(changePassphrase(from:to:done:));
/* The key is nil after a problem. */
- (void) phHold: (NSString *)passphrase done: (void (^)(NSMutableData *_Nullable key, NSString *problem))done
  NS_SWIFT_NAME(hold(passphrase:done:));
/* Both wipe the key. */
- (void) phOpenHeld: (NSMutableData *)key done: (void (^)(NSString *problem))done NS_SWIFT_NAME(open(key:done:));
- (void) phFill: (NSMutableData *)key done: (void (^)(NSString *problem))done NS_SWIFT_NAME(openToFill(key:done:));
@end

@interface VKEntry (Phone)
- (BOOL) phHas: (VKField)field NS_SWIFT_NAME(has(_:));
- (NSString *) phText: (VKField)field NS_SWIFT_NAME(text(_:));
- (NSArray<NSString *> *) phChoices: (VKField)field NS_SWIFT_NAME(choices(_:));
- (NSString *) phEarlier: (NSInteger)index NS_SWIFT_NAME(earlier(_:));
/* "123 456   20 s" */
- (NSString *) phCode NS_SWIFT_NAME(codeText());
@end

@interface VKDraft (Phone)
- (NSString *) phText: (VKField)field NS_SWIFT_NAME(text(_:));
- (void) phSet: (NSString *)text field: (VKField)field NS_SWIFT_NAME(set(text:field:));
@end

@interface VKServer (Phone)
- (void) phNewCode: (void (^)(NSString *_Nullable code, NSString *problem))done NS_SWIFT_NAME(newCode(done:));
- (void) phJoin: (NSString *)invitation done: (void (^)(NSString *problem))done NS_SWIFT_NAME(join(invitation:done:));
- (void) phFind: (NSString *)code done: (void (^)(VKAsking *_Nullable who, NSString *problem))done
  NS_SWIFT_NAME(find(code:done:));
- (void) phLetIn: (VKAsking *)who done: (void (^)(NSString *problem))done NS_SWIFT_NAME(letIn(_:done:));
- (void) phRemove: (NSString *)device done: (void (^)(NSString *problem))done NS_SWIFT_NAME(remove(device:done:));
@end

/* How hard it is to guess, from 0 to 4. */
NSInteger PHStrength(NSString *password);

NS_ASSUME_NONNULL_END
