# Every MUST, and what shows that it holds

The spec's requirements in its own order ([SPEC.md](SPEC.md)), December 28, 2026.
**Test** means a test fails if it's broken. **Seen** means someone looked, once.
**Gap** means nothing shows it yet. Tests are named by their function; `cargo test NAME`
runs one.

## Data and encryption

| MUST | State | Where |
| --- | --- | --- |
| VaultKit uses Foundation only | Test | It builds without AppKit or UIKit on Linux, Windows, macOS and iOS (`VaultKit/GNUmakefile`, `apple.yml`) |
| The apps claim no more than the threat table | Seen | Wording was checked by hand. No test can |
| Changing the kind keeps hidden fields | Test | `changing_kind_keeps_hidden_fields_and_undoing_an_add_deletes_it` |
| Secrets are opened only when shown, copied, edited, filled or checked | Test | `core/store/tests/opened.rs` counts the openings: none for unlocking, lists, syncing or a saved copy; one entry for each use. Three exceptions open only the entry concerned: deleting writes it again, the list looks into one that two devices changed apart, and your own list of servers is kept as entries |
| Unknown fields are kept and written back | Test | `what_a_newer_app_wrote_survives_an_older_one` |
| An outside specialist reviews the protocol | **Gap** | This folder is for that |
| Both signatures verify | Test | `a_header_needs_both_signatures_and_its_label`: either half wrong is refused |
| Every encryption binds its context | Test | `contents_open_only_where_they_belong`; the vectors, which the separate Python reader opens too |
| Every signed message starts with a label | Test | `a_header_needs_both_signatures_and_its_label` for revisions. Labels are in `core/verify/src` |
| Keys and opened secrets are in locked memory and wiped | Test | `nothing_planted_is_in_files_or_in_memory_after_locking`; for the apps, `desktop/Tests/memory`, `mac/Tests/leftovers.sh`, and `testNothingLeftInMemory` and `apple/Memory/alone.sh` in Apple's simulator. **Gap:** a real iPhone |
| The pairing secret works once, lasts 10 minutes, and isn't sent to the server | Test | `a_pairing_code_works_once_and_not_after_ten_minutes`, `pairing_resists_the_server` |
| The server needs no other header fields | Test | FORMAT.md section 5; the server is tested with sealed contents only |
| Merging gives the same in any order, grouping and repetition | Test | `devices_end_identical_and_lose_nothing`: a million histories in every build, over 50 million so far |
| Clocks decide nothing | Test | The simulator gives devices no common clock |
| Dropping old contents keeps headers and current revisions | Test | `random_days_on_three_computers`, `two_computers_and_the_real_server` |
| Nothing readable in files, journal, logs, titles or crash reports | Test | `nothing_planted_is_in_files_or_in_memory_after_locking`; crash reports are turned off where the system lets us (`protect_process`). On a Mac, the report and the system's log after two kinds of crash (`mac/Tests/leftovers.sh`); in the iPhone simulator after one (`testNothingInACrashReport`). **Gap:** a real iPhone |
| Killing the app at any moment leaves a vault that opens | Test | `stopping_at_any_step_leaves_a_vault_that_opens`, 375 steps |

## Unlocking and copying

| MUST | State | Where |
| --- | --- | --- |
| A changed face or finger asks for the passphrase again | **Gap** | The key is made for the present set only (`.biometryCurrentSet`). Needs real devices |
| No usable key in Windows' credential store | By design | `core/hello` stores nothing. **Gap:** Windows Hello hasn't met real hardware |
| Copies are marked private | Test | Windows: the walk lists the formats. Mac: `mac/Tests/pictures.m`. iPhone: set in `VaultApp.swift`, seen in the code only. Linux: `core/clip` through `arboard` |
| First run offers a recovery code and a saved copy | Test | The walks on Windows, Mac and iPhone go through that screen |

## Server

| MUST | State | Where |
| --- | --- | --- |
| Work accounts sign in again every 30 days, changeable | Test | `people_join_with_a_work_account_and_sign_in_again_each_month` |
| A stranger gets the same reply as for a vault that isn't there | Test | `a_removed_computer_and_strangers_are_shut_out` compares status codes and times |
| A revision is added in one transaction under a lock | Test | `computers_that_write_at_the_same_moment_all_end_identical`, `a_server_stopped_at_any_step_leaves_whole_changes` |
| Logs hold no bodies, tokens, codes or whole addresses | Test | `two_computers_and_the_real_server` reads the log for some of these |
| Home installation is one command and under 10 minutes | Seen | On clean Debian 13 and Ubuntu 24.04 (`server/package/machine-test.sh`) |

## Send to computer

| MUST | State | Where |
| --- | --- | --- |
| The phone checks the key against the hash | Test | `nothing_goes_to_another_key_or_opens_elsewhere` |
| The app refuses servers the user hasn't added | Test | The send tests in `core/sync/tests/real_server.rs` (`send-elsewhere`) |
| The page has no outside scripts, a strict policy, no caching, no storage | Done | `the_page_is_served_whole_and_can_reach_nothing_else` in `core/sync/tests/real_server.rs`. Tried by hand in Firefox and Chromium, not in Safari |
| The explanation page asks for no password | Test | `it_only_explains` in `page/tests/open.rs`: no form, no script, nothing from elsewhere. The page isn't online yet |

## The apps

| MUST | State | Where |
| --- | --- | --- |
| First run asks for no address, account or server | Test | The same walks |
| A made password comes from the core and has 50 bits | Test | `four_words_and_a_number_worth_fifty_bits` |
| Choosing another entry while adding loses nothing | Test | Kept encrypted: `a_day_of_use`, VaultKit's drafts. The screens were tried by hand |
| Accessible labels turn dark on saffron | By design | Cromatica's setting. Tried in Vault on Linux on December 28, with a picture |
| Everything works by keyboard, with a visible ring | Test | `desktop/Tests/keys` on Linux, also the screens that need a server; in part on Windows by the walk |
| No administrator rights to run | Test | The AppImage runs as anyone, and the MSI is per person (`windows/try.ps1`) |
| The iPhone's swipes, taps on tabs, large text, dark and so on | Test, in part | `testWhatPhonesDo`, `testLargestLetters`, `testAccessibility` (Apple's own check, and Increase Contrast) in Apple's simulator. **Gap:** VoiceOver itself, Reduce Motion, real phones |
| The filling extension stays within its memory limit with 5,000 entries | **Gap** | The core's part is 28 MB on Linux. The whole extension takes 51 MB on a Mac (`mac/Tests/many.sh`). In Apple's simulator the same screen, run inside the app, takes 90 MB (`testManyEntries`). Apple publishes no limit. Not measured on a real iPhone |
| The command takes no secrets as arguments | By design | There's no option for one (`cli/src/main.rs`) |
| Import ends with a list of what it couldn't bring | Test | `csv_in_and_out`, `keepass_in_and_out_judged_by_keepassxc` |
| Importing twice makes no duplicates | Test | `csv_in_and_out`, `core/convert/tests/codes.rs` |
| A counting code is stored before it's given, and never given twice | Test | `codes_from_an_authenticator_app`, `VaultKit/Tests/test.m` |
| IDs of imported entries depend on a key of the vault | Test | `an_id_tells_nothing_about_what_was_imported` |
| Vault loads only parts of its installation or the system's | Test | `desktop/Tests/alone/alone.sh` on Linux, `desktop/Tests/alone/parts-windows.sh` on Windows |
| How to make a code isn't on the codes screen, and is gone after locking | Test | `desktop/Tests/memory/leftovers.sh`, `mac/Tests/leftovers.sh` |
| The help says what a code beside its password doesn't protect against | Test | `desktop/Tests/keys/keys.py` |
| A Rust panic doesn't cross the C interface | Test, in part | Every call goes through `catch_unwind` (`core/ffi/src/lib.rs`). Fuzzing reaches the readers behind it, not each call |
| Real sizes are measured | Done | DECISIONS.md, "Measurements" |
