/* What VTMain's files share. */
#import "VTMain.h"
#import "TRVirtualBox.h"
#import "TRWindowHeader.h"
#import "TRDialog.h"

NS_ASSUME_NONNULL_BEGIN

@interface VTMain () <TRVirtualDataSource, NSTextFieldDelegate, NSTextViewDelegate>
{
  VTWindow *_window;
  VKVault *_vault;
  TRMarkupDocument *_doc;
  NSArray *_items;            /* VKRow, or NSString for a category's heading */
  NSArray *_shownRows;        /* the rows _items came from */
  NSString *_selected;        /* a key, "draft", or nil */
  NSMutableSet *_revealed;    /* fields, and -1-n for earlier passwords */
  VKField _editing;           /* 0 when nothing is being edited */
  NSView *_input;             /* its field or text area */
  NSString *_offered;         /* that one, as we made it */
  NSString *_generated;       /* the new password offered while replacing */
  NSTextField *_codeLabel;    /* shows the running one-time code */
  NSMutableSet *_asked;       /* optional fields opened while adding */
  NSArray *_reportLines;
  NSString *_reportTitle;
  BOOL _showsEarlier;
  BOOL _narrow, _cardInFront; /* when narrow, list and card take turns */
  BOOL _building;
  NSString *_panel;           /* "server", "locking", "health", or nil */
  NSArray *_risks;            /* what Health found, or nil while it looks */
}
@property (nonatomic, strong) TRWindowHeader *header;
@property (nonatomic, strong) NSTextField *searchField, *messageLabel, *reminderLabel, *nothing;
@property (nonatomic, strong) NSButton *addButton, *undoButton, *listButton, *whyButton, *printButton;
@property (nonatomic, strong) TRBoxView *body, *side, *cardHolder;
@property (nonatomic, strong) NSScrollView *cardScroll;
@property (nonatomic, strong) TRVirtualBox *list;
@property (nonatomic, strong) TRDialog *filePassword, *exportPassword, *plainExport, *purge, *codeDialog;
@property (nonatomic, strong) TRDialog *invitation, *reconnect, *fingerprint, *letIn, *letInAsk, *removeComputer, *passphrase, *putBack;
@property (nonatomic, strong) NSTextField *invitationField, *addressField, *recoveryField, *letInField;
@property (nonatomic, strong) NSTextField *currentField, *changedField, *changedAgainField, *changedAdvice;
@property (nonatomic, strong) NSTextField *filePasswordField, *exportPasswordField, *exportAgainField;
@property (nonatomic, strong) NSTextField *codeText;
- (IBAction) showList: (nullable id)sender;
- (IBAction) cancelEdit: (nullable id)sender;
- (IBAction) replacePassword: (nullable id)sender;
- (IBAction) addField: (nullable id)sender;
- (IBAction) pickKind: (nullable id)sender;
- (IBAction) discardDraft: (nullable id)sender;
- (IBAction) saveDraft: (nullable id)sender;
- (IBAction) showField: (nullable id)sender;
- (IBAction) showEarlier: (nullable id)sender;
- (IBAction) toggleEarlier: (nullable id)sender;
- (IBAction) copyField: (nullable id)sender;
- (IBAction) copyEarlier: (nullable id)sender;
- (IBAction) restoreEarlier: (nullable id)sender;
- (IBAction) keepChoice: (nullable id)sender;
- (IBAction) copyChoice: (nullable id)sender;
- (IBAction) openSite: (nullable id)sender;
- (IBAction) restoreEntry: (nullable id)sender;
- (IBAction) purgeEntry: (nullable id)sender;
- (IBAction) noop: (nullable id)sender;

- (NSView *) make: (NSString *)template;
- (NSView *) cardTitled: (NSString *)title kind: (VKKind)kind;
- (void) buildCard;
- (void) openPage: (nullable NSURL *)page failed: (void (^)(void))failed;
- (void) rebuildLater;
- (void) commitEdit;
- (void) refreshList;
- (void) selectionMoved;
- (void) selectKey: (nullable NSString *)key;
- (void) fitWidth;
- (void) clearPanelFields;
- (BOOL) check: (BOOL)ok error: (nullable NSError *)error;
- (void) ask: (TRDialog *)d then: (void (^)(void))act;
@end

/* The cards that aren't about one entry. */
@interface VTMain (Panels)
- (void) buildPanel;
- (void) typedInPanel: (NSTextField *)field text: (NSString *)text;
- (IBAction) useInvitation: (nullable id)sender;
- (IBAction) connectAgain: (nullable id)sender;
- (IBAction) syncNow: (nullable id)sender;
- (IBAction) sendBack: (nullable id)sender;
- (IBAction) signInAtWork: (nullable id)sender;
- (IBAction) letInComputer: (nullable id)sender;
- (IBAction) removeComputer: (nullable id)sender;
- (IBAction) pickLockAfter: (nullable id)sender;
- (IBAction) changePassphrase: (nullable id)sender;
@end

/* Hide or show the view with this ID, inside its box. */
void VTHide(NSView *root, NSString *name, BOOL hidden);


NS_ASSUME_NONNULL_END
