/* What VTMain's files share. */
#import "VTMain.h"
#import "TRVirtualBox.h"
#import "TRWindowHeader.h"
#import "TRDialog.h"
#import "VTSquares.h"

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
  VKField _backTo;            /* the keyboard goes back there once the card is made anew */
  NSView *_backBox;
  NSView *_input;             /* its field or text area */
  NSString *_offered;         /* that one, as we made it */
  NSString *_refused;         /* what couldn't be kept in that field, and why */
  NSString *_whyNot;
  VKField _wrongField;        /* the draft's, for _whyNot */
  NSString *_generated;       /* the new password offered while replacing */
  NSTextField *_codeLabel;    /* shows the running one-time code */
  NSMutableSet *_asked;       /* optional fields opened while adding */
  NSArray *_reportLines;
  NSString *_reportTitle;
  BOOL _showsEarlier;
  BOOL _narrow, _cardInFront; /* when narrow, list and card take turns */
  CGFloat _addWidth;          /* of "Add", which is a plus when there is no room */
  BOOL _building;
  BOOL _passing;              /* rows go by, and only the last one's card is wanted */
  BOOL _typing;               /* in the search field: it brings the list along itself */
  /* "server", "servers", "add-server", "locking", "update", "health", "vaults", "people",
   * "seen", "company", "codes", or nil */
  NSString *_panel;
  NSString *_panelVault;      /* whose people "people" shows */
  NSString *_panelServer;     /* which one "server" shows; nil is the main one */
  NSString *_newName, *_newAddress;   /* the server that "add-server" adds */
  NSArray *_shownVaults, *_shownPeople, *_draftVaults;   /* what the buttons' tags count */
  NSArray *_seen;             /* keys of what someone who left could see */
  NSString *_seenBy;
  NSMutableSet *_replaced;    /* those that were changed since */
  BOOL _fromSeen;             /* go back there after this one */
  NSString *_page;            /* the sign-in page that's open in the browser */
  BOOL _reportsCodes;         /* Done leads to the codes */
  NSMutableArray *_codeRows;  /* what "codes" shows: each VKCode and its line */
  NSMutableArray *_codeSpare; /* in a search: hidden lines for the next letter */
  NSView *_codeMore;          /* below them: how many more there are */
  NSArray *_risks;            /* what Health found, or nil while it looks */
  BOOL _easy;                 /* they know that the new passphrase is easy to guess */
  VKRisk *_risk;              /* of the entry that was opened from there */
  NSUInteger _riskEarlier;    /* how many old passwords that one had */
}
@property (nonatomic, strong) TRWindowHeader *header;
@property (nonatomic, strong) NSTextField *searchField, *messageLabel, *reminderLabel, *nothing;
@property (nonatomic, strong) NSButton *nextButton;
@property (nonatomic, strong) NSButton *addButton, *undoButton, *listButton, *whyButton, *printButton, *myCodeCopier;
@property (nonatomic, strong) TRBoxView *body, *side, *cardHolder;
@property (nonatomic, strong) NSScrollView *cardScroll;
@property (nonatomic, strong) TRVirtualBox *list;
@property (nonatomic, strong) TRDialog *filePassword, *exportPassword, *plainExport, *purge, *codeDialog;
@property (nonatomic, strong) TRDialog *invitation, *reconnect, *fingerprint, *letIn, *letInAsk, *removeComputer, *passphrase, *putBack;
@property (nonatomic, strong) NSTextField *invitationField, *addressField, *recoveryField, *letInField;
@property (nonatomic, strong) TRDialog *askCode;
@property (nonatomic, strong) NSButton *makeCodeButton;
@property (nonatomic, strong) NSTextField *currentField, *changedField, *changedAgainField, *changedAdvice;
@property (nonatomic, strong) NSTextField *filePasswordField, *exportPasswordField, *exportAgainField;
@property (nonatomic, strong) NSTextField *codeText;
@property (nonatomic, strong) TRBoxView *chooserRow;
@property (nonatomic, strong) NSPopUpButton *vaultChooser, *moveChooser, *vaultServerChooser;
@property (nonatomic, strong) TRBoxView *vaultServerRow;
@property (nonatomic, strong) NSButton *noticeButton;
@property (nonatomic, strong) TRDialog *makeVaultDialog, *myCode, *addSomeone, *renameDialog, *namePersonDialog;
@property (nonatomic, strong) TRDialog *removeDialog, *moveDialog, *openVaultDialog, *workAddress, *browserDialog, *serverName, *pairCode, *removeServerDialog, *pinDialog, *helloDialog;
@property (nonatomic, strong) NSTextField *helloPassField, *pinPassField, *pinField, *pinAgainField;
/* Their other halves, for the eye beside them: whichever is hidden. */
@property (nonatomic, strong) NSTextField *filePasswordPlain, *exportPasswordPlain, *exportAgainPlain;
@property (nonatomic, strong) NSTextField *currentPlain, *changedPlain, *changedAgainPlain;
@property (nonatomic, strong) NSTextField *helloPassPlain, *pinPassPlain, *pinPlain, *pinAgainPlain;
@property (nonatomic, strong) NSTextField *vaultNameField, *myCodeText, *theirCodeField, *theirNameField;
@property (nonatomic, strong) NSTextField *renameField, *personNameField, *workAddressField, *openVaultField, *serverNameField, *pairCodeText;
@property (nonatomic, strong) NSSegmentedControl *theirRole;
@property (nonatomic, strong) TRDialog *companyStart, *companyPiece, *companyAllow, *companyIn, *companyWho, *companySure;
@property (nonatomic, strong) NSTextField *companyInvitation, *companyCodeText, *companyPieceText;
@property (nonatomic, strong) NSTextField *companyAllowField, *companyInCode, *companyInPiece, *companyNewField;
@property (nonatomic, strong) NSSegmentedControl *companyPieces;
@property (nonatomic, strong) NSButton *companyPrint;
@property (nonatomic, strong) NSPopUpButton *companyVault, *companyLost;
@property (nonatomic, strong) TRBoxView *companyInCodeRow;
@property (nonatomic, strong) VTSquares *myCodeSquares;
- (IBAction) showList: (nullable id)sender;
- (IBAction) cancelEdit: (nullable id)sender;
- (IBAction) saveEdit: (nullable id)sender;
- (IBAction) replacePassword: (nullable id)sender;
- (IBAction) makeAnother: (nullable id)sender;
- (IBAction) searchPressed: (nullable id)sender;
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
- (void) rebuildLater;
- (void) commitEdit;
- (void) keepEdit;
- (void) focusCard;
- (void) focusDraft: (VKField)field;
- (NSView *) whyNot;
- (void) refreshList;
- (void) selectionMoved;
- (void) selectKey: (nullable NSString *)key;
- (void) fitWidth;
- (void) clearPanelFields;
- (void) refreshStatus;
- (void) bringInFile: (NSString *)path;
- (void) broughtIn: (nullable VKReport *)report error: (nullable NSError *)error from: (nullable NSString *)path;
- (void) showPanel: (NSString *)name;
- (void) edit: (VKField)field;
- (void) next: (SEL)what;
- (nullable NSString *) firstKey;
- (NSInteger) indexOfKey: (nullable NSString *)key;
- (NSButton *) cancelOf: (TRDialog *)d;
- (BOOL) check: (BOOL)ok error: (nullable NSError *)error;
- (void) ask: (TRDialog *)d then: (void (^)(void))act;
- (void) soon: (void (^)(void))act;
@end

/* The cards that aren't about one entry. */
@interface VTMain (Panels)
- (void) buildPanel;
- (void) typedInPanel: (NSTextField *)field text: (NSString *)text;
- (IBAction) useInvitation: (nullable id)sender;
- (IBAction) connectAgain: (nullable id)sender;
- (IBAction) syncNow: (nullable id)sender;
- (IBAction) openServer: (nullable id)sender;
- (IBAction) addServer: (nullable id)sender;
- (IBAction) removeServer: (nullable id)sender;
- (IBAction) renameServer: (nullable id)sender;
- (IBAction) bringServers: (nullable id)sender;
- (IBAction) pairNew: (nullable id)sender;
- (IBAction) recoverNew: (nullable id)sender;
- (IBAction) serverCode: (nullable id)sender;
- (IBAction) allServers: (nullable id)sender;
- (void) showServerWithKey: (nullable NSString *)key;
- (VKServer *) server;
- (IBAction) sendBack: (nullable id)sender;
- (IBAction) signInAtWork: (nullable id)sender;
- (IBAction) letInComputer: (nullable id)sender;
- (IBAction) removeComputer: (nullable id)sender;
- (IBAction) pickLockAfter: (nullable id)sender;
- (IBAction) lookForUpdate: (nullable id)sender;
- (IBAction) lookDaily: (nullable id)sender;
- (IBAction) showNotes: (nullable id)sender;
- (IBAction) changePassphrase: (nullable id)sender;
- (IBAction) connectWork: (nullable id)sender;
- (IBAction) openPageAgain: (nullable id)sender;
- (NSView *) sentence: (NSString *)words;
- (NSView *) fact: (NSString *)key value: (NSString *)value button: (nullable NSString *)title
           action: (nullable SEL)action tag: (NSInteger)tag;
/* A question with a field, and the keyboard in the field. */
- (void) ask: (TRDialog *)d first: (NSView *)field then: (void (^)(void))act;
@end

/* Vaults, who's in them, and what to do after someone left. */
@interface VTMain (People)
- (void) refreshChooser;
- (void) showVault: (nullable NSString *)key;   /* nil is all of them */
- (void) buildVaults;
- (void) buildPeople;
- (void) buildSeen;
- (void) moveEntryNow;
- (void) openVaultNow;
- (BOOL) backToSeen: (BOOL)changed;
- (NSView *) person: (NSString *)name under: (NSString *)under;
- (NSButton *) on: (NSView *)line button: (NSString *)which title: (NSString *)title
           action: (SEL)action tag: (NSInteger)tag;
- (nullable NSView *) lineForDraftVault;
- (nullable NSString *) noticeWithButton: (NSString *_Nullable *_Nonnull)title;
- (IBAction) pickVault: (nullable id)sender;
- (IBAction) pickDraftVault: (nullable id)sender;
- (IBAction) showPeople: (nullable id)sender;
- (IBAction) makeVault: (nullable id)sender;
- (IBAction) showMyCode: (nullable id)sender;
- (IBAction) copyMyCode: (nullable id)sender;
- (void) showCodeOn: (VKServer *)server;
- (void) showCode: (NSString *)code titled: (NSString *)title text: (NSString *)text;
- (NSView *) footOf: (NSView *)card made: (NSString *)template;
- (void) fill: (NSPopUpButton *)p titles: (NSArray<NSString *> *)titles;
- (IBAction) knowWhy: (nullable id)sender;
- (IBAction) namePerson: (nullable id)sender;
- (IBAction) letSomeoneIn: (nullable id)sender;
- (IBAction) renameVault: (nullable id)sender;
- (IBAction) removePerson: (nullable id)sender;
- (IBAction) replaceSeen: (nullable id)sender;
- (IBAction) leaveSeen: (nullable id)sender;
- (IBAction) answerNotice: (nullable id)sender;
@end

@interface VTMain (Company)
- (void) buildCompany;
- (void) addCompanyTo: (TRBoxView *)lines works: (BOOL)works;
@end

@interface VTMain (Codes)
- (IBAction) showCodes: (nullable id)sender;
- (void) buildCodes;
- (void) refreshCodes;
- (BOOL) refillCodes;
- (void) copyFirstCode;
- (void) bringInPicture: (NSString *)path;
- (IBAction) pasteCode: (nullable id)sender;
- (IBAction) bringInCodes: (nullable id)sender;
@end

@interface VTClock : NSView
@property (nonatomic) double left;      /* from 1 to 0 */
@end

BOOL VTIsPicture(NSString *path);

/* Hide or show the view with this ID, inside its box. */
void VTHide(NSView *root, NSString *name, BOOL hidden);


NS_ASSUME_NONNULL_END
