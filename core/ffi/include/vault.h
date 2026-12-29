/* The core's C interface. VaultKit is the only intended caller.
 *
 * Rules, the same everywhere:
 *
 * - A function that can fail returns a VaultStatus. On failure it leaves its
 *   out parameters NULL or zero. Nothing here aborts, exits or prints.
 * - What a function hands out through a `**out` belongs to the caller, who
 *   frees it with the matching `_free` function. Freeing NULL does nothing.
 * - A VaultBytes is borrowed: it belongs to the object it came from and dies
 *   with it. It's UTF-8 without a closing zero. A missing value has a NULL
 *   pointer and length 0.
 * - Secrets go in and come out as bytes, never as C strings. The core keeps
 *   them in locked memory and wipes them. Copies the caller makes are the
 *   caller's to wipe.
 * - Any thread may use a session. If another has it, the call waits, so an
 *   app's main thread stays quick by leaving what waits for a network to a
 *   VaultServer. Lists, entries and texts don't change once made.
 * - A NULL where an object is needed returns VAULT_BAD_ARGUMENT.
 */
#ifndef VAULT_H
#define VAULT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum VaultStatus {
  VAULT_OK = 0,
  VAULT_WRONG_KEY = 1,     /* wrong passphrase, recovery code or file password */
  VAULT_NOT_FOUND = 2,
  VAULT_EXISTS = 3,
  VAULT_READ_ONLY = 4,
  VAULT_IN_USE = 5,        /* another program has this vault open */
  VAULT_NOT_A_VAULT = 6,   /* or a newer version made it */
  VAULT_DAMAGED = 7,       /* something doesn't open or its signature is wrong */
  VAULT_TOO_LARGE = 8,     /* an entry over 64 KiB */
  VAULT_STORAGE = 9,       /* the disk, or a file that can't be read or written */
  VAULT_CRYPTO = 10,       /* no locked memory left, for instance */
  VAULT_BAD_ARGUMENT = 11,
  VAULT_UNREADABLE = 12,   /* a file to import that isn't what it should be */
  VAULT_NO_CLIPBOARD = 13,
  VAULT_BUG = 14,          /* the core panicked; close the session */
  VAULT_OFFLINE = 15,      /* the server cannot be reached; try later */
  VAULT_BAD_SERVER = 16,   /* it sent something wrong; nothing was kept */
  VAULT_REFUSED = 17,      /* it said no */
  VAULT_RESTORED = 18,     /* it has less than before; an owner must confirm */
  VAULT_REMOVED = 19,      /* this device was removed from the list */
  VAULT_NO_SERVER = 20,    /* this needs a reachable server */
  VAULT_LOCKED = 22,       /* the session was freed meanwhile */
  VAULT_DIVERGED = 21,     /* a device was removed here while the server's list
                              changed too, so the two can't be joined */
  VAULT_NEW_DEVICES = 23,  /* the list grew just before a removal, so nothing
                              was removed; look at it again */
  VAULT_PIN_OVER = 26,     /* only the passphrase will do this time */
  VAULT_TOO_SHORT = 27,    /* a PIN has at least 6 characters */
  VAULT_NO_CHIP = 28,      /* no security chip that this program may use */
  VAULT_NO_HELLO = 29,     /* Windows Hello isn't set up, or lost its key */
  VAULT_SAID_NO = 30,      /* the person closed its question */
  VAULT_SIGN_IN = 25,      /* a work account must sign in first */
  VAULT_UNVOUCHED = 24     /* the recovery code never signed whose this is */
} VaultStatus;

typedef struct VaultBytes {
  const uint8_t *data;
  size_t length;
} VaultBytes;

typedef struct VaultID {
  uint8_t bytes[16];
} VaultID;

/* Field numbers, as in format/FORMAT.md. */
enum {
  VAULT_TITLE = 1,
  VAULT_CATEGORY = 3,
  VAULT_USERNAME = 4,
  VAULT_NETWORK = 6,
  VAULT_PASSWORD = 20,
  VAULT_ONE_TIME_CODE = 21,
  VAULT_NOTES = 22,
  VAULT_WIFI_SECURITY = 23,
  VAULT_CARD_NAME = 24,
  VAULT_CARD_NUMBER = 25,
  VAULT_CARD_EXPIRY = 26,
  VAULT_CARD_CODE = 27,
  VAULT_TEXT = 29
};

typedef enum VaultKind {
  VAULT_LOGIN = 1,
  VAULT_WIFI = 2,
  VAULT_CARD = 3,
  VAULT_NOTE = 4
} VaultKind;

/* ---- Text the core made: a password, a code ---------------------------- */

typedef struct VaultText VaultText;
VaultBytes vault_text_bytes(const VaultText *text);
void vault_text_free(VaultText *text);

/* Four words and a number, at least 50 bits. */
VaultStatus vault_generate(VaultText **out);

/* ---- Sessions ---------------------------------------------------------- */

typedef struct VaultSession VaultSession;

/* Make a vault. Takes a second or more: Argon2id is set to this computer. */
VaultStatus vault_create(const char *path, VaultBytes passphrase,
                         const char *device_name, VaultSession **out);
/* Open and unlock. Takes about a second. */
VaultStatus vault_unlock(const char *path, VaultBytes passphrase,
                         VaultSession **out);
/* ---- A PIN that this computer's security chip checks ----
 * The chip forgets it when the computer restarts, and after too many wrong
 * ones. Then it takes the passphrase, which also sets the PIN again. */
/* Whether a PIN can open this file now. */
bool vault_takes_pin(const char *path);
/* VAULT_WRONG_KEY, or VAULT_PIN_OVER to ask for the passphrase. */
VaultStatus vault_unlock_pin(const char *path, VaultBytes pin, VaultSession **out);
/* Whether this computer has a chip for it. */
bool vault_has_chip(void);
bool vault_has_pin(const VaultSession *session);
VaultStatus vault_drop_pin(VaultSession *session);
/* ---- A key that this device's secure hardware holds, for a face or a finger ----
 * The app gives the key to the hardware and keeps no copy. */
/* Whether a held key may open this file. */
bool vault_takes_held(const char *path);
/* VAULT_WRONG_KEY for an old one: ask for the passphrase. */
VaultStatus vault_unlock_held(const char *path, VaultBytes key, VaultSession **out);
/* The same, only to read, though the app may have the file open. It needs little
 * memory, so that a filling extension can do it. VAULT_IN_USE: try once more. */
VaultStatus vault_open_to_fill(const char *path, VaultBytes key, VaultSession **out);
/* vault_server_hold makes one. */
bool vault_is_held(const VaultSession *session);
VaultStatus vault_let_go(VaultSession *session);
/* ---- Windows Hello ----
 * It holds no key: it signs. So the held key stays in this program's memory,
 * encrypted under Windows Hello's signature, until the program ends. These ask
 * the person and wait for the answer, so none is for the main thread. */
typedef struct VaultHello VaultHello;
bool vault_has_hello(void);
/* Asks, and keeps the key. */
VaultStatus vault_hello_keep(VaultBytes key, VaultHello **out);
/* Asks, and unlocks. VAULT_SAID_NO: they may try again. VAULT_NO_HELLO or
 * VAULT_WRONG_KEY: only the passphrase helps. */
VaultStatus vault_unlock_hello(const char *path, const VaultHello *hello, VaultSession **out);
void vault_hello_free(VaultHello *hello);
/* Have Windows forget its key too. */
void vault_hello_forget(void);
/* Make a vault from a saved copy and its recovery code. */
VaultStatus vault_restore_copy(const char *path, const char *copy,
                               VaultBytes recovery_code, VaultBytes passphrase,
                               const char *device_name, VaultSession **out);
/* Or open the file that's here with it, when the passphrase is forgotten. It
 * gets a new passphrase, and connects to its server again afterwards. */
VaultStatus vault_recover_here(const char *path, VaultBytes recovery_code,
                               VaultBytes passphrase, const char *device_name,
                               VaultSession **out);
/* Lock: wipe every key and close the file. It never waits: if another thread
 * is in the middle of something, that happens as soon as it's done. */
void vault_session_free(VaultSession *session);
/* The same, keeping one setting on the way out. It doesn't wait either, so
 * nobody hears whether that worked. */
void vault_session_free_keeping(VaultSession *session, const char *name,
                                VaultBytes value);

VaultStatus vault_set_passphrase(VaultSession *session, VaultBytes passphrase);
VaultStatus vault_is_passphrase(const VaultSession *session,
                                VaultBytes passphrase, bool *out);
bool vault_has_recovery_code(const VaultSession *session,
                             const VaultID *place);

/* Settings, kept encrypted. A setting that isn't there is VAULT_NOT_FOUND.
 * Setting an empty value removes it. */
VaultStatus vault_setting(const VaultSession *session, const char *name,
                          VaultText **out);
VaultStatus vault_set_setting(VaultSession *session, const char *name,
                              VaultBytes value);

/* ---- The list ---------------------------------------------------------- */

typedef struct VaultList VaultList;
typedef struct VaultRow {
  VaultID id;
  VaultID vault;            /* which vault it's in */
  VaultKind kind;
  bool needs_choice;        /* two devices set a value apart */
  uint64_t changed;         /* seconds since 1970, or 0 */
  VaultBytes title, username, category, network, site;
  bool has_code;            /* there's a one-time code */
  bool has_password;        /* it was ever set */
} VaultRow;

/* Every entry, sorted by title, or every deleted one. */
VaultStatus vault_list(const VaultSession *session, bool deleted,
                       VaultList **out);
/* The logins that belong to a web page's owner, the page's own host first. The
 * page is an address or a host. */
VaultStatus vault_list_for_page(const VaultSession *session, VaultBytes page,
                                VaultList **out);
size_t vault_list_count(const VaultList *list);
VaultStatus vault_list_row(const VaultList *list, size_t index, VaultRow *out);
void vault_list_free(VaultList *list);

/* ---- One entry --------------------------------------------------------- */

typedef struct VaultEntry VaultEntry;
VaultStatus vault_entry(const VaultSession *session, const VaultID *id,
                        VaultEntry **out);
VaultKind vault_entry_kind(const VaultEntry *entry);
uint64_t vault_entry_changed(const VaultEntry *entry);
/* When its password last changed, or 0. */
uint64_t vault_entry_password_changed(const VaultEntry *entry);
VaultBytes vault_entry_text(const VaultEntry *entry, uint64_t field);
size_t vault_entry_site_count(const VaultEntry *entry);
VaultBytes vault_entry_site(const VaultEntry *entry, size_t index);
/* The one-time code for this moment (seconds since 1970) and how many seconds
 * it still works. VAULT_NOT_FOUND without one, VAULT_UNREADABLE for a kind
 * this version can't work out. */
VaultStatus vault_entry_code(const VaultEntry *entry, uint64_t now,
                             VaultText **out, uint32_t *left);
/* Which codes these are: 0 none, 1 with the time, 2 counting, so there's a new
 * one for each use, 3 of a kind this version can't work out. */
int32_t vault_entry_code_kind(const VaultEntry *entry);
/* As vault_entry_code, for an entry that isn't open and stays that way. Each
 * code works for `lasts` seconds. For one that counts, `out` is empty and
 * `left` 0, here and there. */
VaultStatus vault_code_now(const VaultSession *session, const VaultID *id,
                           uint64_t now, VaultText **out, uint32_t *left, uint32_t *lasts);
/* The next code of an entry whose codes count. It's stored as used first, so
 * no code is given twice. It can't be undone. */
VaultStatus vault_next_code(VaultSession *session, const VaultID *id,
                            VaultText **out);
/* Values two devices set apart. 0 when there's nothing to choose. */
size_t vault_entry_choice_count(const VaultEntry *entry, uint64_t field);
VaultBytes vault_entry_choice(const VaultEntry *entry, uint64_t field,
                              size_t index, uint64_t *time);
/* Earlier values, newest first. */
size_t vault_entry_earlier_count(const VaultEntry *entry, uint64_t field);
VaultBytes vault_entry_earlier(const VaultEntry *entry, uint64_t field,
                               size_t index, uint64_t *time);
void vault_entry_free(VaultEntry *entry);

/* ---- Changes ----------------------------------------------------------- */

typedef struct VaultEdit VaultEdit;
VaultEdit *vault_edit_new(void);
VaultStatus vault_edit_kind(VaultEdit *edit, VaultKind kind);
/* An empty value removes the field. */
VaultStatus vault_edit_text(VaultEdit *edit, uint64_t field, VaultBytes value);
/* Replaces the sites. */
VaultStatus vault_edit_sites(VaultEdit *edit, const VaultBytes *sites,
                             size_t count);
void vault_edit_free(VaultEdit *edit);

typedef struct VaultUndo {
  VaultID entry;
  VaultID revision;
} VaultUndo;

/* `edit` stays the caller's, and may be used again. */
VaultStatus vault_add(VaultSession *session, const VaultEdit *edit,
                      VaultUndo *out);
/* `changed` is false, and nothing is written, if the values were the same. */
VaultStatus vault_change(VaultSession *session, const VaultID *id,
                         const VaultEdit *edit, bool *changed, VaultUndo *out);
/* It can be brought back for 30 days. */
VaultStatus vault_delete(VaultSession *session, const VaultID *id,
                         VaultUndo *out);
VaultStatus vault_restore(VaultSession *session, const VaultID *id,
                          VaultUndo *out);
/* Delete forever. */
VaultStatus vault_purge(VaultSession *session, const VaultID *id);
/* Undo that change, and only that one. `out` undoes the undo. */
VaultStatus vault_undo(VaultSession *session, const VaultUndo *undo,
                       VaultUndo *out);

/* ---- Files ------------------------------------------------------------- */

/* What an import or check found, as lines for people. */
typedef struct VaultReport VaultReport;
size_t vault_report_added(const VaultReport *report);
size_t vault_report_already(const VaultReport *report);
size_t vault_report_line_count(const VaultReport *report);
VaultBytes vault_report_line(const VaultReport *report, size_t index);
void vault_report_free(VaultReport *report);

/* Whether a file is a KeePass file, which needs a password. */
bool vault_is_keepass(const char *path);
/* Bring in a KeePass or CSV file, or one of GNOME Authenticator's with an
 * address for each one-time code. `key_file` may be NULL. */
VaultStatus vault_import(VaultSession *session, const char *path,
                         VaultBytes password, const char *key_file,
                         VaultReport **out);
/* Bring in one-time codes from what QR codes say: a site's, or those Google
 * Authenticator shows to export. One on each line. */
VaultStatus vault_import_codes(VaultSession *session, VaultBytes text,
                               VaultReport **out);
/* What the QR codes in a picture say, one on each line. A byte for each point,
 * 0 black and 255 white, row by row from the top. VAULT_NOT_FOUND without any. */
VaultStatus vault_read_squares(const uint8_t *grey, size_t width, size_t height,
                               VaultText **out);
/* These never write over a file. */
/* Of one server's vault; see vault_places. */
VaultStatus vault_write_copy(const VaultSession *session, const VaultID *place,
                             const char *path);
VaultStatus vault_export_keepass(const VaultSession *session, const char *path,
                                 VaultBytes password);
VaultStatus vault_export_csv(const VaultSession *session, const char *path);
/* Check every signature and hash. No lines means all is well. */
VaultStatus vault_check(const VaultSession *session, VaultReport **out);

/* ---- Servers ------------------------------------------------------------ */

/* A vault can use several servers, such as one at home and one at work. Each
 * has a file of its own beside the main one, which opens with it, and none can
 * tell that the others exist. Entries, vaults and everything about them come
 * from all of them together. Where something is about one server, `place` says
 * which: an `id` from here, or NULL for the main one. */
typedef struct VaultPlaces VaultPlaces;
typedef struct VaultPlace {
  VaultID id;
  bool is_main;
  bool is_elsewhere;        /* only on this person's other computers so far */
  VaultBytes name;          /* empty for a main one that wasn't named */
  VaultBytes address;       /* empty if it isn't connected */
  VaultBytes problem;       /* why its file doesn't open, or empty */
} VaultPlace;
VaultStatus vault_places(const VaultSession *session, VaultPlaces **out);
size_t vault_places_count(const VaultPlaces *places);
VaultStatus vault_places_row(const VaultPlaces *places, size_t index,
                             VaultPlace *out);
void vault_places_free(VaultPlaces *places);

/* Start an empty vault for another server, then join with it as usual. If that
 * fails, forget it. VAULT_EXISTS if one has that name, VAULT_BAD_ARGUMENT if
 * it isn't a name. */
VaultStatus vault_place_start(VaultSession *session, VaultBytes name,
                              const char *device_name, VaultID *out);
/* Or only set a place aside, for vault_pairing_fill or vault_recover_fill. */
VaultStatus vault_place_reserve(VaultSession *session, VaultBytes name,
                                VaultID *out);
VaultStatus vault_place_rename(VaultSession *session, const VaultID *place,
                               VaultBytes name);
typedef enum VaultLoss {
  VAULT_NO_LOSS = 0,
  VAULT_UNSENT = 1,         /* changes the server doesn't have yet */
  VAULT_ALONE = 2,          /* no other computer or recovery code opens it */
  VAULT_CLOSED = 3          /* it doesn't open, but might be mended */
} VaultLoss;
/* What forgetting it would lose. */
VaultStatus vault_place_loss(const VaultSession *session, const VaultID *place,
                             VaultLoss *out);
/* Take it off this computer for good, whatever that loses. One that's only
 * elsewhere is taken off the list on every computer. */
VaultStatus vault_place_forget(VaultSession *session, const VaultID *place);
/* Whether this person's other computers hear about servers. They do at first. */
bool vault_brings_places(const VaultSession *session);
VaultStatus vault_bring_places(VaultSession *session, bool bring);

/* ---- A server ----------------------------------------------------------- */

/* The address, or VAULT_NOT_FOUND without a server. */
VaultStatus vault_server_address(const VaultSession *session,
                                 const VaultID *place, VaultText **out);
/* Changes that wait to be sent. */
VaultStatus vault_unsent(const VaultSession *session, const VaultID *place,
                         size_t *out);

/* A second handle on a session, for the thread that talks to the server. It
 * doesn't keep the session open: once that's freed, calls return VAULT_LOCKED.
 * What follows can take minutes when a network is bad, but gives up with
 * VAULT_OFFLINE when it has the session and another thread needs it. Only one thread may use
 * each VaultServer. */
typedef struct VaultServer VaultServer;
VaultStatus vault_server_new(const VaultSession *session, const VaultID *place,
                             VaultServer **out);
void vault_server_free(VaultServer *server);
/* More about the last VAULT_REFUSED or VAULT_OFFLINE: a code from
 * format/SERVER.md, or a sentence for a log. */
VaultStatus vault_server_reason(const VaultServer *server, VaultText **out);

typedef struct VaultSynced {
  size_t sent, fetched;
  uint64_t missing;         /* with VAULT_RESTORED: how much the server lost */
} VaultSynced;
/* Fetch and send. The session is held only for moments, except when there's a
 * lot to fetch. `was_restored` says that an owner confirmed it. */
VaultStatus vault_server_sync(const VaultServer *server, bool was_restored,
                              VaultSynced *out);
/* Use an invitation. VAULT_BAD_ARGUMENT if it isn't one. The session is held
 * until it's done, here and in what follows. */
VaultStatus vault_server_join(const VaultServer *server, VaultBytes invitation);

/* Reach a server for the first time. The fingerprint is empty if its
 * certificate is one this computer trusts. Otherwise a person must compare it. */
VaultStatus vault_meet(const char *address, VaultText **fingerprint);
/* The server has another certificate, since it's on a new machine: go on with it
 * once a person has compared vault_meet's fingerprint. VAULT_REFUSED with
 * "another-server" if it isn't the one this vault uses. An empty one means
 * that this computer trusts the certificate. A network in between can have such
 * a one, so after a certificate of its own that's refused with
 * "own-certificate", unless `public_agreed` says that a person was asked. */
VaultStatus vault_server_moved(const VaultServer *server, const char *fingerprint,
                               bool public_agreed);
/* Connect a vault again that was brought back with its recovery code. */
VaultStatus vault_server_reconnect(const VaultServer *server,
                                   const char *address, const char *fingerprint,
                                   VaultBytes recovery_code, bool was_restored,
                                   VaultSynced *out);

/* Notices that something changed. Sync first, then listen, then sync once more
 * and again after each notice. */
typedef struct VaultListener VaultListener;
VaultStatus vault_server_listen(const VaultServer *server, VaultListener **out);
/* Returns at least every 15 seconds. After any error, free it and start over. */
VaultStatus vault_listener_wait(VaultListener *listener, bool *changed);
void vault_listener_free(VaultListener *listener);

/* ---- Computers --------------------------------------------------------- */

typedef struct VaultDevices VaultDevices;
typedef struct VaultDevice {
  VaultID id;
  bool is_this;
  bool is_recovery_code;
  VaultBytes name;
} VaultDevice;
VaultStatus vault_devices(const VaultSession *session, const VaultID *place,
                          VaultDevices **out);
size_t vault_devices_count(const VaultDevices *devices);
VaultStatus vault_devices_row(const VaultDevices *devices, size_t index,
                              VaultDevice *out);
/* Whether the one at `by` let in the one at `index`, itself or through others.
 * Someone who removes a stolen computer should look at those too. */
bool vault_devices_let_in(const VaultDevices *devices, size_t by, size_t index);
void vault_devices_free(VaultDevices *devices);

/* These two work without a server too, but if there is one it must answer. */
VaultStatus vault_server_remove_device(const VaultServer *server,
                                       const VaultID *id);
VaultStatus vault_server_add_recovery_code(const VaultServer *server,
                                           VaultText **out);

/* Let in the computer that shows this code. Show its name and ask first. */
typedef struct VaultAsking VaultAsking;
VaultStatus vault_server_asking(const VaultServer *server, VaultBytes code,
                                VaultAsking **out);
VaultBytes vault_asking_name(const VaultAsking *asking);
VaultStatus vault_server_accept(const VaultServer *server,
                                const VaultAsking *asking);
void vault_asking_free(VaultAsking *asking);

/* ---- Send to computer --------------------------------------------------- */

/* Shows one password in a browser on a computer that isn't this person's. The
 * page is at /get on the address given here, which the person opens there. */
VaultStatus vault_server_send_page(const VaultServer *server, VaultText **out);
/* What the code on that page leads to: a link, or the part after its #. Nothing
 * is sent yet. VAULT_BAD_ARGUMENT if it isn't one. VAULT_REFUSED with the
 * reason send-elsewhere if it's another server's, send-key if this one gave a
 * false key, or not-found if it was used or is over 2 minutes old. */
typedef struct VaultSend VaultSend;
VaultStatus vault_server_send_look(const VaultServer *server, VaultBytes code,
                                   VaultSend **out);
/* Two words that the page shows too, and the server's address. */
VaultBytes vault_send_words(const VaultSend *send);
VaultBytes vault_send_address(const VaultSend *send);
/* Send an entry's username and password there, and nothing else of it. The entry
 * must be on the same server. VAULT_NOT_FOUND if it has no password, and
 * VAULT_REFUSED with send-choice if two computers disagree about it. */
VaultStatus vault_server_send(const VaultServer *server, const VaultSend *send,
                              const VaultID *entry);
void vault_send_free(VaultSend *send);

/* Be that computer: show the code, then ask every few seconds whether it was
 * typed. VAULT_OK with a NULL session means not yet. */
typedef struct VaultPairing VaultPairing;
VaultStatus vault_pairing_start(const char *address, const char *device_name,
                                VaultPairing **out);
VaultBytes vault_pairing_code(const VaultPairing *pairing);
VaultStatus vault_pairing_finish(const VaultPairing *pairing, const char *path,
                                 VaultBytes passphrase, VaultSession **out);
/* The same for a reserved place, whose handle `server` is. `done` is false
 * while nobody has typed it. */
VaultStatus vault_pairing_fill(const VaultPairing *pairing,
                               const VaultServer *server, bool *done);
void vault_pairing_free(VaultPairing *pairing);

/* Or start from the server with the recovery code alone, when every computer
 * is lost. The lost ones can still open everything until they're removed.
 * `fingerprint` is as in vault_server_reconnect. VAULT_WRONG_KEY if it isn't a
 * code that server knows. VAULT_SIGN_IN if a work account must sign in first:
 * then start that with vault_sign_in_start, open its page and call this again
 * with it, which waits for the browser. VAULT_NOT_FOUND if nobody signed in.
 * `work` is NULL otherwise. */
typedef struct VaultSignIn VaultSignIn;
VaultStatus vault_recover_from_server(const char *address,
                                      const char *fingerprint,
                                      VaultBytes recovery_code,
                                      const VaultSignIn *work,
                                      const char *device_name, const char *path,
                                      VaultBytes passphrase,
                                      VaultSession **out);
/* The same for a reserved place. */
VaultStatus vault_recover_fill(const char *address, const char *fingerprint,
                               VaultBytes recovery_code,
                               const VaultSignIn *work,
                               const char *device_name,
                               const VaultServer *server);

/* ---- Vaults with several people ---------------------------------------- */

/* Every vault this person is in, the private one first. A person is known by a
 * code of 20 letters, which isn't secret. What they're called is this person's
 * own choice, kept on this device; without one, `name` is missing. */
typedef enum VaultRole {
  VAULT_MEMBER = 1,         /* can read and change everything in it */
  VAULT_OWNER = 2,          /* and can let people in and shut them out */
  VAULT_RECOVERY = 3        /* the company's: can only let someone in */
} VaultRole;
typedef struct VaultVaults VaultVaults;
typedef struct VaultInfo {
  VaultID id;
  VaultID place;            /* its server */
  bool is_private;          /* it has no name and nobody else in it */
  bool is_owner;            /* this person is one of its owners */
  bool has_left;            /* this person was removed: it's as it was then */
  size_t members, entries;
  VaultBytes name;
  VaultBytes stopped;       /* why it isn't syncing, for a log, or missing */
} VaultInfo;
typedef struct VaultMember {
  VaultRole role;
  bool is_this;             /* this person */
  bool was_recovered;       /* let in by the company's recovery */
  VaultBytes code, name;
} VaultMember;
VaultStatus vault_vaults(const VaultSession *session, VaultVaults **out);
size_t vault_vaults_count(const VaultVaults *vaults);
VaultStatus vault_vaults_row(const VaultVaults *vaults, size_t index,
                             VaultInfo *out);
VaultStatus vault_vaults_member(const VaultVaults *vaults, size_t index,
                                size_t member, VaultMember *out);
void vault_vaults_free(VaultVaults *vaults);

/* This person's code, for others to let them in with. */
VaultStatus vault_person_code(const VaultSession *session, const VaultID *place,
                              VaultText **out);
/* Something that isn't secret as a QR code: `n` rows of `n` squares from the top,
 * each `1` for dark or `0`. It needs a light edge 4 squares wide. */
VaultStatus vault_qr(VaultBytes text, VaultText **out);
/* Who last changed an entry, if that was somebody else: what this person calls
 * them, or nothing. VAULT_NOT_FOUND if it was this person. Free the text. */
VaultStatus vault_changed_by(const VaultSession *session, const VaultID *id,
                             VaultText **out);
/* Call someone who's in a vault something else. */
VaultStatus vault_name_person(VaultSession *session, VaultBytes code,
                              VaultBytes name);
/* VAULT_EXISTS if there's one with that name, VAULT_BAD_ARGUMENT if it isn't a
 * name: empty, over 80 letters, or with control characters. */
VaultStatus vault_new_vault(VaultSession *session, const VaultID *place,
                            VaultBytes name,
                            VaultID *out);
/* As vault_add, which always adds to the private vault. */
VaultStatus vault_add_to(VaultSession *session, const VaultID *vault,
                         const VaultEdit *edit, VaultUndo *out);
/* The entry gets a new ID, `added.entry`. Its earlier passwords stay behind.
 * The vault may be on another server. VAULT_REFUSED if two values wait for a
 * choice, VAULT_EXISTS if it's there already. */
typedef struct VaultMoved {
  VaultUndo added, deleted;
} VaultMoved;
VaultStatus vault_move(VaultSession *session, const VaultID *id,
                       const VaultID *vault, VaultMoved *out);
/* Undo that. It has its old ID again. */
VaultStatus vault_move_back(VaultSession *session, const VaultMoved *moved);

/* These need a server, and VAULT_READ_ONLY if this person isn't an owner. */
/* Let someone in, or change what they may do. VAULT_EXISTS if it's this person.
 * VAULT_REFUSED with "code" if that isn't a code, "not-found" if nobody has it,
 * or "role" if it's the company's recovery and `role` isn't, or the reverse. */
VaultStatus vault_server_share(const VaultServer *server, const VaultID *vault,
                               VaultBytes code, VaultRole role,
                               VaultBytes name);
/* Shut someone out. What they could read is in vault_server_seen after that. */
VaultStatus vault_server_unshare(const VaultServer *server,
                                 const VaultID *vault, VaultBytes code);
/* As vault_new_vault. */
VaultStatus vault_server_rename_vault(const VaultServer *server,
                                      const VaultID *vault, VaultBytes name);

/* ---- Company recovery, for administrators ------------------------------- */

/* A person with no computer, whose key is in pieces of which any two make it
 * whole. In a vault that allows it, they can do one thing: let someone in, as
 * everyone there can see. This holds the whole key, so free it soon. */
typedef struct VaultCompany VaultCompany;
/* Make one, from 2 to 16 pieces, with an invitation to this vault's server.
 * VAULT_BAD_ARGUMENT if it isn't one, VAULT_REFUSED with "other-server",
 * "pieces" or "code": the last if it was used or has expired. */
VaultStatus vault_company_start(const VaultServer *server,
                                VaultBytes invitation, uint32_t pieces,
                                VaultCompany **out);
/* Whether a piece was typed whole and without a mistake. */
bool vault_company_is_piece(VaultBytes text);
/* Put the key together from two pieces and the code that's with each of them.
 * VAULT_WRONG_KEY if they don't belong together. */
VaultStatus vault_company_open(const VaultServer *server, VaultBytes code,
                               VaultBytes first, VaultBytes second,
                               VaultCompany **out);
/* The code, which isn't secret: owners need it for vault_server_share. */
VaultStatus vault_company_code(const VaultCompany *company, VaultText **out);
/* A piece, only after vault_company_start. VAULT_NOT_FOUND after the last. */
VaultStatus vault_company_piece(const VaultCompany *company, size_t index,
                                VaultText **out);
/* The vaults that allow it. */
VaultStatus vault_company_vaults(const VaultCompany *company,
                                 VaultVaults **out);
/* Let someone into one, as an owner. Everyone in it sees that. Two pieces and
 * a copy of the server's data are enough to read it without this call, which
 * nobody sees. And a server can show a vault as it was before someone was
 * removed: show who is in it, and ask. VAULT_EXISTS if they're in it. Refusals
 * are as for vault_server_share. */
VaultStatus vault_company_let_in(const VaultServer *server,
                                 const VaultCompany *company,
                                 const VaultID *vault, VaultBytes code);
void vault_company_free(VaultCompany *company);

/* ---- Work accounts ----------------------------------------------------- */

/* Sign in to a work account in a browser. With an address, that connects this
 * vault to a server (see vault_meet for the fingerprint). Without one, it's for
 * a server this vault has, once it answers VAULT_REFUSED with "sign-in".
 * `server` is NULL for vault_recover_from_server. */
VaultStatus vault_sign_in_start(const VaultServer *server, const char *address,
                                const char *fingerprint, VaultSignIn **out);
/* The page to open in a browser on this computer. */
VaultBytes vault_sign_in_url(const VaultSignIn *sign_in);
/* Wait for the browser, 5 minutes at most, and then do it. The session is free
 * meanwhile, and locking it ends the wait. It works once. VAULT_REFUSED with
 * "sign-in-" and a reason, or with "linked" for the wrong account. */
VaultStatus vault_sign_in_finish(const VaultServer *server,
                                 const VaultSignIn *sign_in);
/* End that wait, from another thread. */
void vault_sign_in_stop(const VaultSignIn *sign_in);
void vault_sign_in_free(VaultSignIn *sign_in);

/* ---- Advice ------------------------------------------------------------- */

/* How hard a password is to guess, from 0 (at once) to 4 (not in a lifetime).
 * Below 3 is weak. */
uint32_t vault_strength(VaultBytes password);
/* Whether one-time codes can be made from this. */
bool vault_makes_codes(VaultBytes text);

/* Entries whose passwords are reused, weak or unchanged for three years, or
 * could still be known to someone who was removed from their vault.
 * It can take seconds, but leaves the session free for others between entries. */
typedef struct VaultHealth VaultHealth;
typedef struct VaultRisk {
  VaultID id;
  bool reused, weak, old, seen;
  uint32_t same;  /* one number for all that share a password; 0 if it's alone */
} VaultRisk;
VaultStatus vault_server_health(const VaultServer *server, uint64_t now,
                                VaultHealth **out);
/* Only the last of those, which is quick. */
VaultStatus vault_server_seen(const VaultServer *server, VaultHealth **out);
/* Stop listing one as seen, though its password is the same. */
VaultStatus vault_forget_seen(VaultSession *session, const VaultID *id);
size_t vault_health_count(const VaultHealth *health);
VaultStatus vault_health_row(const VaultHealth *health, size_t index,
                             VaultRisk *out);
void vault_health_free(VaultHealth *health);

/* VAULT_WRONG_KEY if `current` isn't the passphrase. Takes seconds. */
VaultStatus vault_server_change_passphrase(const VaultServer *server,
                                           VaultBytes current, VaultBytes new_one);

/* Set a PIN, or another one. Asks for the passphrase, as someone at an
 * unlocked computer could otherwise let themselves in later. */
VaultStatus vault_server_set_pin(const VaultServer *server, VaultBytes passphrase,
                                 VaultBytes pin);
/* Make a new key for the hardware to hold, in place of any other. Asks for the
 * passphrase for the same reason. */
VaultStatus vault_server_hold(const VaultServer *server, VaultBytes passphrase,
                              VaultText **out);

/* ---- This computer ----------------------------------------------------- */

/* Copy a secret for 30 seconds, marked private. `vault` is the path of the
 * `vault` command, which holds the clipboard and outlives a crash. */
VaultStatus vault_copy(const char *vault, VaultBytes secret);
/* The text on the clipboard. With `selected`, on Linux, what's selected in some
 * window, for the middle button. VAULT_NO_CLIPBOARD if there's none. */
VaultStatus vault_pasted(bool selected, VaultText **out);
/* From now on, have the `vault` command at this path fetch what vault_pasted
 * gives. For Windows. */
VaultStatus vault_paste_through(const char *vault);
/* The picture on the clipboard: a PNG file on Linux, a BMP file on Windows.
 * VAULT_NOT_FOUND without one, and always on Apple's systems. */
VaultStatus vault_pasted_picture(VaultText **out);
/* As vault_read_squares, from a BMP file. VAULT_UNREADABLE for one that isn't
 * plain points. */
VaultStatus vault_read_bitmap(VaultBytes file, VaultText **out);
/* Copy a secret to OpenVault through its `vaultctl`, on a computer where that
 * is set up. Nothing is read back. VAULT_BAD_ARGUMENT if OpenVault doesn't take
 * such a name, VAULT_TOO_LARGE for a secret of no bytes or over 64 KB, and
 * VAULT_NOT_FOUND if vaultctl can't be started. */
typedef struct VaultSending VaultSending;
bool vault_openvault_ready(void);
VaultStatus vault_openvault_start(const char *name, VaultBytes secret,
                                  VaultSending **out);
/* Wait for it, on any thread, and free it. VAULT_REFUSED if OpenVault didn't
 * take it; `why` is then what it said. */
VaultStatus vault_openvault_finish(VaultSending *sending, VaultText **why);
/* Keep other programs of this user from reading this program's memory, and
 * keep it out of crash dumps. Call it first. */
VaultStatus vault_protect_process(void);

#ifdef __cplusplus
}
#endif
#endif
