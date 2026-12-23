# Decisions

The build spec is [docs/SPEC.md](docs/SPEC.md). Where this file records an
owner decision that differs from the spec, this file wins.

## Decided by the owner, December 23, 2026

- **Milestone order.** The core may start once the M0 proofs it depends on are
  done. The Windows, Mac and iPhone proofs run as machines become available.
  A milestone still passes only when its own acceptance criteria are met.
- **Repository.** Public from the start, under `danjboyd` on GitHub.
- **Installers.** All three desktop apps are packaged with
  [gnustep-packager](https://github.com/danjboyd/gnustep-packager): an AppImage
  for Linux, an MSI for Windows and a DMG for macOS. The spec also asks for a
  Debian package of the Linux app; that is on hold unless the owner asks for
  it. The server's packages are not affected.
  The Linux and Windows installers bundle gnustep-cli's patched GNUstep
  libraries and the Cromatica theme with its fonts. The Mac app uses neither.
- **Desktop UI.** 100% of the desktop UI is built with
  [Trellis](https://github.com/danjboyd/gnustep-trellis): every window, sheet
  and dialog, including the header, list and entry card. This replaces the
  spec's plan for native list, card and header views. We read "desktop" as the
  Linux, Windows and Mac apps; the iPhone app stays SwiftUI, as the spec says.
- **Fixing UI problems at the right layer.** When Trellis or Cromatica's Trellis
  pack doesn't give the UI we want, we fix the cause where it belongs, and don't
  work around it with hand-built views:

  | Problem | Fix it in |
  | --- | --- |
  | How something is drawn: colours, surfaces, shapes, standard controls | Cromatica theme |
  | How a Trellis role or component looks or is spaced under Cromatica | Cromatica's Trellis pack |
  | Layout, binding, or an element or behaviour Trellis lacks | Trellis |
  | Something only this app needs | This app, as a Trellis component |

  Another project's agent makes the change there. Any temporary workaround here
  is listed in this file with a link to the fix it waits for.
- **Profiling.** The GNUstep app is checked for leaks, hangs and slow paths with
  [Performance Dashboard](https://github.com/danjboyd/gnustep-performance-dashboard),
  using invented data only.

The owner also accepted these five additions to the spec:

1. **Restored servers.** A vault owner signs a "restored" statement that starts
   a new stretch of the log. Devices accept renumbered changes only after that
   statement. A log hash mismatch without one still stops syncing.
2. **Changes made under an old vault key.** If the server refuses a queued
   change because the vault key has moved on, the device re-encrypts and
   re-signs it as a new revision. It keeps the original until the server
   accepts the replacement. The format must say how this affects the author's
   running count and header chain.
3. **Merges.** A device shows a merged result locally. It writes a merged
   revision only when someone next edits the entry or picks a password.
4. **Membership.** Membership statements share the vault's numbered log with
   revisions, and the log hash covers both.
5. **Missing primitives.** Argon2id and HMAC-SHA-512 are added to OpenVault's
   `crypto` crate from established libraries, not written here. So is a second
   provider, if iOS or WebAssembly needs one.

## Pinned tools

| Tool | Version |
| --- | --- |
| GNUstep | gnustep-cli v0.1.16, patched variant |
| Trellis | commit 44ab34e4, the newest one published |
| gnustep-packager | v0.1.20 |
| Performance Dashboard | v0.1.16 |
| Cromatica | To be pinned once its repo is public (LGPL-2.1-or-later) |

Set `GNUSTEP_CONFIG_FILE` to the toolchain's own `GNUstep.conf` when running an
app. Without it, GNUstep can't find its display backend. The AppImage needs the
same care.

## Open

These follow the spec's recommendations behind a clear seam until the owner
decides. The numbers match the spec's Open table.

| # | Decision | Building for now |
| --- | --- | --- |
| 1 | Name and domain | "Vault" as a working name. The `vault` command clashes with HashiCorp's and must change before release. |
| 2 | Entry kinds | Login, Wi-Fi, card and note |
| 3 | macOS approach | Cocoa, with Cromatica in the content only |
| 4 | Phone header and tab bar | Cromatica versions first, Apple's bars as the fallback |
| 5 | Windows unlock | Passphrase after each start, then Windows Hello |
| 6 | Licence | ISC |
| 7 | Browser filling | After version 1 |
| 8 | Passkeys | Field reserved in the format |
| 9 | Oldest iOS and macOS | 26 |

## M0 proofs

None run yet.
