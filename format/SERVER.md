# The Vault server, version 1

How a device and a server talk. The server stores and numbers what devices sign,
and checks it with the same code they use (`core/verify`), but it can open none
of it. [FORMAT.md](FORMAT.md) defines the items, statements and hashes named here.

## 1. Requests

- HTTPS, under `/v1`. Bodies both ways are CBOR maps in the strict form of FORMAT.md
  section 2, with type `application/cbor`. IDs in paths are lowercase hexadecimal.
- A device trusts either the usual certificate authorities, or, when the invitation
  names one, the single certificate with that SHA-256 fingerprint and no other. A
  pinned certificate's name and dates don't matter.
- Redirects aren't followed.
- Every reply that isn't status 200 holds `1` a code and `2` a request ID.

| Status | Codes |
| --- | --- |
| 400 | `malformed` |
| 401 | `auth`: no session, or it ended, or the device was removed. `sign-in`: it's time to sign in to the work account again |
| 403 | `code`: the invitation or sign-in code is wrong, used or expired |
| 404 | `not-found` |
| 409 | `forged` `not-allowed` `chain` `log-hash` `key-number` `linked`: the work account goes with another person, or this person with another account |
| 413 | `too-large` |
| 429 | `busy` |
| 507 | `full`: this person has stored as much as the administrator allows |
| 503 | `unavailable` `not-set-up` |

A device that isn't a member gets the same reply for a vault as for one that
doesn't exist.

## 2. Joining and signing in

`GET /server` gives `1` protocol version, 1; `2` the server's ID, 16 random bytes;
`3` its name; `4` how often it was restored; `5` 1 if the request came with the address of
whoever asked, or 0; `6` 1 if work accounts can sign in, or 0; and, if the page of section 6 has an address
of its own, `7` that address.

**An invitation** is `https://address#CODE`, or `https://address#CODE.FINGERPRINT` for
a server with its own certificate. The code is 20 letters of Crockford's base 32,
100 bits, read as 13 bytes whose last 4 bits are zero. It works once. The server
keeps only `H("vault/invitation/v1" || code)`.

`POST /join`: `1` the code, `2` all of the person's statements as
`[[statement, signature], …]`, `3` a device's ID, `4` its signature with label
`vault/join/v1` over
`server ID || user ID || device ID || H("vault/invitation/v1" || code)`.

**A work account.** The administrator names one OpenID Connect provider, such as the
company's tenant at Microsoft Entra. The server needs a certificate that browsers trust.

1. The app listens on a port of `127.0.0.1` and makes a secret, 32 random bytes in
   hexadecimal, and a state, 16 random bytes. It opens
   `https://address/v1/sign-in?challenge=C&state=S&port=P` in the person's browser. `C` is the
   SHA-256 of the 64 letters of the secret. This is PKCE between app and server.
2. The server sends the browser to the provider, with a cookie, and keeps what it needs to
   finish for 5 minutes. Between server and provider there is a second PKCE, a state and a
   nonce.
3. The provider sends the browser to `/v1/sign-in/return`. If the state and the cookie
   match, the server fetches the provider's token itself and checks its signature, issuer,
   audience, nonce, dates, and the tenant or domains the administrator allowed.
4. It sends the browser to `http://127.0.0.1:P/?state=S&code=CODE`, or `error=` and a
   reason. The app ignores anything with another state. The code is like an invitation's,
   works once and lasts 2 minutes.
5. The app joins as with an invitation, adding `5`, the secret.

An account goes with one person on the server and a person with one account. After 30 days,
or as the administrator chose, `POST /session` answers `sign-in` until one of the person's
devices adds `4` a new code and `5` its secret to that request.

**A session** lasts 15 minutes.

1. `POST /session/challenge` with `1` a device ID gives `1` 32 random bytes, good
   once and for 2 minutes. An unknown device gets one too.
2. `POST /session` with `1` the device ID, `2` the challenge and `3` a signature with
   label `vault/session/v1` over `server ID || challenge || device ID` gives `1` a
   32-byte token, `2` its life in seconds and `3` the person's user ID.

Later requests carry `Authorization: Bearer` and the token in hexadecimal. The
server keeps only its hash. Because signatures name the server, one server can't
use a challenge from another.

**A recovery code** is a device like any other, so it can sign in. That's how a
vault opened with one connects again without an invitation: signed in as the
code, it fetches the person's statements, adds itself after them, and then signs in
as itself.

A new computer can start with nothing but the server's address and the code. It learns
the user ID from the session and fetches the statements. It goes on only if the code has
signed in them (FORMAT.md section 6). It can't tell whether the server is holding back the
newest changes, because no other device is there to say.

## 3. Logs

`GET /users/{user}/log?after=n&limit=k` gives `1` statements after number `n`, `2` how
many there are, and `3` the hash of statement `n`, left out if there is none.
It gives at most 1,000 at a time, so ask again from the last one until there are none left.

`POST /users/{user}/log` takes `1` new statements and `2` `[[vault ID, item], …]`: the
new vault keys that removing a device needs. The server stores all of it or none.

This works for the person's own list, and for anyone who was ever in a vault they are in.

`GET /people/{first 13 bytes of a user ID}/log` is the same for anyone on the server, by
their code. The last 4 bits are zero.

`GET /vaults` gives `1` the IDs of the vaults the person is in, `2` `[[user ID, number of
statements], …]` for everyone else who was ever in one of them, and `3` the IDs of vaults
they were removed from.

`GET /vaults/{vault}/log?after=n&limit=k` gives `1` `[[log hash, item], …]` in order,
`2` the last number, and `3` the log hash at `n`, left out if there is none. A page
holds at most 100 items and stops after about 8 MB. Company recovery gets revisions
without their contents.

`POST /vaults/{vault}/log` takes `1` items in order and gives `1` `[[number, log hash], …]`
for those stored and, if it stopped before the end, `2` the code for the first one it
refused. An item the server already has keeps its number, so sending twice is safe.
The first item of a new vault must be its create statement.

The server locks the vault, checks, numbers, stores and commits in one transaction.
For each revision it checks the header, the signature, that the author's device
belongs to a member, the author's chain and count, the parents, the key number and
the log hash the author last saw. A revision may come without its contents only if a
later one in the same request replaces it.

**What a device does.** It fetches and checks everything after its last number before
it sends. All of one fetch is checked before any of it is kept. If the log hash at
its last number differs, or the server has fewer items than before:

- if the next item from where the logs still agree is a **restored** statement naming
  exactly that place, the device accepts new numbers from there and sends again what
  the server lost;
- if the server simply has less, it asks an owner, who may sign that statement;
- otherwise it stops syncing. The vault on the device keeps working.

## 4. Pairing

The new device makes a code like an invitation's and shows it. The person types it
into a device that has the vault. Every key here is `KDF(code, label, length)`.

1. The new device sends `POST /pairings/{ID}`: `1` an offer, `2`
   `HMAC-SHA-512(key, offer)`. The ID is `KDF(code, "vault/pairing-id/v1", 16)`; the
   HMAC key has label `vault/pairing-offer/v1` and 64 bytes.
2. The other device fetches it with `GET`, checks the HMAC, shows the name and asks.
   Then it adds the device to the person's list, and sends `PUT` with `1` an answer and
   `2` its HMAC, with label `vault/pairing-answer/v1`.
3. The new device polls `GET`, which now also holds `3` the answer and `4` its HMAC. It
   signs in, fetches the person's statements and checks them against the answer. Its
   first sync must find every vault in key `8`, with that log hash at that number.

| Offer | | Answer | |
| --- | --- | --- | --- |
| `1` | Version, 1 | `1` | Version, 1 |
| `2` | Public signing key | `2` | User ID |
| `3` | Public opening key | `3` | `H(offer)` |
| `4` | Name, sealed with `KDF(code, "vault/pairing-name/v1", 32)` and the device ID | `4` | Server ID |
| `5` | Server ID | `5` | Certificate fingerprint, or empty |
| | | `6` `7` | Number and hash of the person's last statement |
| | | `8` | For each vault, `[vault ID, last log number, log hash]` |

A pairing expires in 10 minutes and takes one answer. The server never sees the
code. A new device may connect to a server whose certificate it can't check, because
the answer names the right one: if they differ, pairing fails and nothing was given
away but the sealed offer.

## 5. Notices

`GET /notices` stays open and sends server-sent events. One comes whenever a change to
any of the person's vaults, or to their list of devices, has been committed. A comment
comes every 15 seconds. The data is JSON whose `payload` may hold `vault` and
`number`, but a device needn't read it: it syncs, and believes only what it checks.

Notices aren't kept. A device syncs once after connecting, and tries again if it hears
nothing for 40 seconds. One person can have 32 of these connections. The token is checked on connecting. After that, the server
looks every 15 seconds whether the device still belongs, and hangs up if not.

## 6. Send to computer

Shows one password in a browser on a computer that isn't the person's. The page there
isn't a device and can't sign in.

1. The page makes a one-time X-Wing key and sends `POST /sends` with `1` the public key. It
   gets `1` an ID of 16 bytes and `2` a secret of 32.
2. It shows a link whose part after `#` is `address/ID.HASH`: the server's address without
   `https://`, the ID, and `H("vault/send-key/v1" || key)`, both in hexadecimal. It also
   shows two words: with the hash's bytes as numbers, word `(b0·256 + b1) mod 2048` of
   `core/store/src/words.txt`, counted from 0, and `(b2·256 + b3) mod 90 + 10`.
3. The person's device refuses a link from any server but its own, by the address it uses
   or by the page's address that its server gives. It fetches the key with
   `GET /sends/{ID}`, checks its hash, shows the words and asks.
4. It sends `PUT /sends/{ID}` with `1` the username and password, sealed to that key as in
   FORMAT.md, with the context `"vault/send/v1" || ID || HASH`. The plaintext is the
   username's length in two bytes, big-endian, the username, the password, and padding as
   for entries. The two together are at most 2,048 bytes.
5. The page asks with `POST /sends/{ID}` and `1` its secret. It gets an empty map while
   nothing is there, and then `1` the sealed message, which the server deletes.

The page needs only `GET /get`, `GET /get/*`, `POST /v1/sends` and `POST /v1/sends/*`. So
the internet can be let in to those alone, at an address of their own, with everything else
behind a VPN.

Only people with a device on the server can do steps 3 and 4. A send takes one message and
ends 2 minutes after step 1. After that, or with a wrong secret, everything is `not-found`.
The server could replace the page itself and read what's sent through it, but nothing else.

## 7. Limits

A request may hold at most 20,000 CBOR values, and a device reads at most 4,000,000 in
one reply. Asking to join, sign in or use a work account, and opening a page that waits for a password, are limited by address, taking an IPv6 /64 as one.
So the TLS proxy must set `X-Forwarded-For`.

## 8. What the server keeps

- Invitations, challenges and tokens only as hashes.
- A sealed password on its way to a page, for 2 minutes, or half a minute more if nobody
  collects it. Backups leave out this and everything else that's meant to be short-lived.
- For rate limits, a hash of the address, the kind of request and the time slot, until
  that slot ends.
- For the administrator: who joined and whose devices changed, by ID, and any name
  the administrator gave with the invitation. For a work account, the provider's ID for
  the person, their address or name as the provider gives it, and when they last signed in.
- Its log holds no bodies, tokens, codes or addresses.
