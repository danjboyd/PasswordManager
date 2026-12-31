/* VaultKit for Swift: the same calls under names that read well there. What
 * goes wrong becomes the vault's message, which every screen shows. */
#import "VKVault.h"

NS_ASSUME_NONNULL_BEGIN

/* A part of the list under one heading: a category, or a kind if there are none. */
@interface VKBunch : NSObject
@property (nonatomic, copy, readonly) NSString *name;    /* the category */
@property (nonatomic, copy, readonly) NSString *key;     /* its own, also when a search shows a category twice */
@property (nonatomic, readonly) BOOL isKind;
@property (nonatomic, readonly) VKKind kind;
@property (nonatomic, copy, readonly) NSArray<VKRow *> *rows;   /* the first of them */
@property (nonatomic, readonly) NSInteger count;                /* all of them */
@end

@interface VKVault (Phone)
/* The list in its parts, with this many rows in all. Here and not in Swift, which
 * takes much longer to look at thousands of rows. */
- (NSArray<VKBunch *> *) phBunches: (NSInteger)most NS_SWIFT_NAME(bunches(most:));
+ (instancetype) phoneVault: (NSString *)path name: (NSString *)name
                     copier: (BOOL (^)(NSString *))copier NS_SWIFT_NAME(phone(path:name:copier:));
- (void) phCreate: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(make(passphrase:done:));
- (void) phUnlock: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(open(passphrase:done:));
- (void) phRestore: (NSString *)path code: (NSString *)code passphrase: (NSString *)passphrase
              done: (void (^)(NSString *problem))done NS_SWIFT_NAME(restore(copy:code:passphrase:done:));
- (void) phRecoverHere: (NSString *)code passphrase: (NSString *)passphrase
                  done: (void (^)(NSString *problem))done NS_SWIFT_NAME(recoverHere(code:passphrase:done:));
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
- (NSArray<VKCode *> *) phCodes: (NSString *)words NS_SWIFT_NAME(codes(matching:));
- (BOOL) phCopyCode: (VKCode *)code NS_SWIFT_NAME(copy(code:));
/* What QR codes say, one on each line. */
- (void) phBringInCodes: (NSString *)text done: (void (^)(NSString *report))done NS_SWIFT_NAME(bringIn(codes:done:));
- (void) phChangePassphrase: (NSString *)old to: (NSString *)passphrase done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(changePassphrase(from:to:done:));
/* The key is nil after a problem. */
- (void) phHold: (NSString *)passphrase done: (void (^)(NSMutableData *_Nullable key, NSString *problem))done
  NS_SWIFT_NAME(hold(passphrase:done:));
/* Both wipe the key. */
- (void) phOpenHeld: (NSMutableData *)key done: (void (^)(NSString *problem))done NS_SWIFT_NAME(open(key:done:));
- (void) phFill: (NSMutableData *)key done: (void (^)(NSString *problem))done NS_SWIFT_NAME(openToFill(key:done:));

/* Vaults and people. What returns nil or NO has said why in the message. */
- (nullable NSString *) phNewVault: (NSString *)name on: (VKServer *)server NS_SWIFT_NAME(newVault(named:on:));
- (nullable NSString *) phMove: (NSString *)key to: (NSString *)vault NS_SWIFT_NAME(move(entry:to:));
- (BOOL) phCallPerson: (NSString *)code name: (NSString *)name NS_SWIFT_NAME(call(person:name:));
- (BOOL) phKnowWhy: (NSString *)vault NS_SWIFT_NAME(knowWhy(in:));
- (void) phLet: (NSString *)code name: (NSString *)name owner: (BOOL)owner vault: (NSString *)vault
          done: (void (^)(NSString *problem))done NS_SWIFT_NAME(letIn(person:name:owner:vault:done:));
- (void) phAllow: (NSString *)code vault: (NSString *)vault
            done: (void (^)(NSString *problem))done NS_SWIFT_NAME(allowCompany(code:vault:done:));
/* The keys of what they could read, which should be changed. */
- (void) phShutOut: (NSString *)code vault: (NSString *)vault
              done: (void (^)(NSArray<NSString *> *_Nullable keys, NSString *problem))done
  NS_SWIFT_NAME(shutOut(person:vault:done:));
- (void) phRenameVault: (NSString *)vault to: (NSString *)name done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(rename(vault:to:done:));

/* Send to computer. */
- (nullable VKServer *) phServerOf: (NSString *)key NS_SWIFT_NAME(server(of:));
- (void) phPage: (NSString *)code
           done: (void (^)(VKServer *_Nullable on, VKWaitingPage *_Nullable page, NSString *problem))done
  NS_SWIFT_NAME(page(code:done:));
- (NSArray<VKRow *> *) phToSend: (VKServer *)server search: (NSString *)search NS_SWIFT_NAME(toSend(on:search:));
- (nullable NSString *) phGuest: (NSString *)key NS_SWIFT_NAME(guestCode(_:));

/* More servers. */
- (BOOL) phCallServer: (NSString *)key name: (NSString *)name NS_SWIFT_NAME(call(server:name:));
- (BOOL) phDropServer: (NSString *)key NS_SWIFT_NAME(drop(server:));
- (BOOL) phBring: (BOOL)bring NS_SWIFT_NAME(bring(servers:));
- (void) phJoin: (NSString *)invitation as: (NSString *)name done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(join(invitation:as:done:));
- (void) phSignIn: (NSString *)address print: (NSString *)print as: (NSString *)name
             page: (void (^)(NSString *))page done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(signIn(address:print:as:page:done:));
- (void) phPair: (NSString *)address as: (NSString *)name show: (void (^)(NSString *))show
           done: (void (^)(NSString *problem))done NS_SWIFT_NAME(pair(address:as:show:done:));
- (void) phRecover: (NSString *)address print: (NSString *)print code: (NSString *)code as: (NSString *)name
              page: (void (^)(NSString *))page done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(recover(address:print:code:as:page:done:));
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
- (void) phPage: (void (^)(NSString *_Nullable address, NSString *problem))done NS_SWIFT_NAME(page(done:));
- (void) phSend: (NSString *)key to: (VKWaitingPage *)page done: (void (^)(NSString *problem))done
  NS_SWIFT_NAME(send(_:to:done:));
- (void) phNewCode: (void (^)(NSString *_Nullable code, NSString *problem))done NS_SWIFT_NAME(newCode(done:));
- (void) phJoin: (NSString *)invitation done: (void (^)(NSString *problem))done NS_SWIFT_NAME(join(invitation:done:));
- (void) phFind: (NSString *)code done: (void (^)(VKAsking *_Nullable who, NSString *problem))done
  NS_SWIFT_NAME(find(code:done:));
- (void) phTrust: (NSString *)print done: (void (^)(NSString *problem))done NS_SWIFT_NAME(trust(_:done:));
- (void) phTrustPublic: (void (^)(NSString *problem))done NS_SWIFT_NAME(trustPublic(done:));
- (void) phLetIn: (VKAsking *)who done: (void (^)(NSString *problem))done NS_SWIFT_NAME(letIn(_:done:));
- (void) phRemove: (NSString *)device done: (void (^)(NSString *problem))done NS_SWIFT_NAME(remove(device:done:));
- (void) phReconnect: (NSString *)address print: (NSString *)print code: (NSString *)code
                done: (void (^)(NSString *problem))done NS_SWIFT_NAME(reconnect(address:print:code:done:));
/* Without an address, again to the one it has. */
- (void) phSignIn: (nullable NSString *)address print: (NSString *)print page: (void (^)(NSString *))page
             done: (void (^)(NSString *problem))done NS_SWIFT_NAME(signIn(address:print:page:done:));
@end

/* How hard it is to guess, from 0 to 4. */
NSInteger PHStrength(NSString *password);

/* Writes zeros over memory that was given back: iOS leaves in it what was there,
 * for blocks above 1 kB. Takes about 100 MB for a second, so not in the filling
 * extension. From any thread. */
void VKWipeFreed(void);
#if DEBUG
/* Leaves this text in such memory, for a test. */
void VKPlantFreed(NSString *text);
#endif

NS_ASSUME_NONNULL_END
