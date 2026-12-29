# An evening with real Macs and iPhones

Vault's Apple apps have run only on GitHub's Macs and in Apple's simulator. This is what
a real Mac and a real iPhone should show, in the order that finds the worst faults first.
Use invented passwords only.

## Before the evening

- **An account in Apple's paid developer program.** Without one, neither app can fill in
  passwords: Apple's lists for [iOS](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)
  and [macOS](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)
  leave "AutoFill credential provider" out for free accounts. A free account is enough for
  the rest, but its iPhone builds stop after 7 days, and the filling has to be taken out of
  the project first.
- **One Mac with macOS 26 and Xcode 26,** signed in to that account under Xcode, Settings,
  Accounts. Rust comes from [rustup.rs](https://rustup.rs).
- **An iPhone with iOS 26,** a cable, and Developer Mode on (Settings, Privacy & Security).
- A small Vault server that both can reach, if syncing is to be tried too.

## Putting the apps on (about 20 minutes, mostly waiting)

```sh
git clone -b shared-vaults https://github.com/danjboyd/PasswordManager.git
cd PasswordManager
security find-identity -v -p codesigning          # shows the name for the next line
make -C mac SIGN="Apple Development: …"
open mac/build/Vault.app
open apple/Phone.xcodeproj                        # choose the team for both targets, then Run
```

If macOS closes the Mac app at once, its filling part probably lacks a provisioning
profile. That hasn't been tried, so expect to spend time on it.

## The Mac

| Do | It should |
| --- | --- |
| Start a vault, add three logins, lock, open with Touch ID | Ask for the finger, then open |
| Add a finger in System Settings, then open Vault | Ask for the passphrase once more |
| Turn on filling in System Settings, sign in on a test page in Safari | Offer the login and fill it |
| Close the lid, open it again | Be locked |
| Lock the screen, switch to another user | Be locked |
| Copy a password, wait 30 seconds, paste | Paste nothing |
| Go through an entry with VoiceOver | Name every button and field |

## The iPhone

| Do | It should |
| --- | --- |
| Start a vault, turn on Face ID, lock, open | Open with a look |
| Change Face ID in iOS Settings, then open Vault | Ask for the passphrase once more |
| Restart the phone, open Vault | Open as Settings says it will |
| Turn on filling, sign in on a test page in Safari | Fill in name, password and code |
| The same with 5,000 invented entries | Not close, which would mean too much memory |
| Scan a one-time code from another screen with the camera | Show the same digits as another authenticator |
| Swipe back, swipe a row, tap a tab twice, pull the largest letters | Feel like any iPhone app |
| Switch to another app and look at the app switcher | Show no passwords |
| Go through an entry with VoiceOver | Name every button and field |

## Both together

Put them on one server and change an entry on each. Pair the phone with its code. Then
switch the phone to flight mode, change the same entry on both, and go online again: both
versions must still be there.

## Writing down what happens

One line for each row: worked, didn't, or felt wrong. For anything that closed by itself,
keep the report from Console (Mac) or Settings, Privacy & Security, Analytics (iPhone).
