# Moving Vault's own controls to Trellis

What the Linux and Windows app still does itself, and which shared Trellis
feature could take its place. A plan only: nothing here has been moved yet.
Written on December 31, 2026, when Vault used Trellis 0.14.1. Numbers with # are
pull requests in [gnustep-trellis](https://github.com/danjboyd/gnustep-trellis/pulls).

## Rules for each step

- Only from a tagged Trellis release. "Merged" below means merged by that date,
  not released.
- One step at a time, each with a commit of its own, so that it can be undone.
- The old code goes only after these pass on Linux at 100%, 150% and 200%:
  `desktop/Tests/keys/keys.py`, `desktop/Tests/memory/leftovers.sh` and the
  picture tests. Then the Windows run, with its pictures looked at.
- Fields that hold secrets move last. The memory test has to pass with the new
  field first.

## What can move

| Vault's own | Where | Trellis | State | Fallback |
|---|---|---|---|---|
| A value that a click or Return edits | `onClick:do:label:` in `VTMain.m` | `action=` on any element, #58 | Open | Keep `tr_setClickTarget:` |
| The ring round a long text with the keyboard | `ring:on:` in `VTWindow.m` | `:focus-within`, #35 | Open | Keep the "typing" state |
| Finding the control that had the keyboard after the card is made anew | `buildCard`, `sameStop` in `VTMain.m` | `<if>` and `<each key=>`, #10, with `bind-focus=`, #35 | #10 merged, #35 open | Keep building the card in code |
| Buttons and rows shown or hidden from code | `VTHide` and `setHidden:` in many places | `<if>`, #10; `bind-state=`, #5; conditions in bindings, #66 | #5 and #10 merged, #66 open | Move one screen at a time, starting with the status bar |
| Dots or letters in a password field, made of two fields | `VTTrade`, `tradeFieldsIn:`, `peek:` | `reveal="yes"`, #81 | Open, in review | Keep the pair of fields |
| Growing the window to fit its content | None yet | `size-window="height"`, #73 | Open | Not needed now |

The first to move are the status bar's buttons, because they hold no secrets and
the pull requests they need are merged. The entry card is the biggest gain: most
of `buildCard` and `rebuild` exists to put the keyboard back.

## What Trellis lacks

These would help any app, so they belong in Trellis if its maintainers agree.

| Gap | What Vault does now |
|---|---|
| A window header's items can't get narrower. Without room they go into a "…" menu that Tab doesn't reach. | `fitBar` sets the widths from code, and asks the toolbar to lay itself out through a method that isn't public |
| Up and Down don't change a closed pop-up button on GNUstep | `VTChooser` replaces the button's `keyDown:` |
| Return does nothing on a segmented bar | `screenKeyDown:` sends it a space |
| A dialog with nothing to type in opens with the keyboard nowhere | `startDialog:` gives it to the last button |
| A dialog that another window covers doesn't come back when its own window is clicked | `sendEvent:` brings it to the front |
| A dialog that's shown again from its own completion keeps its button pressed | `soon:` waits one turn |
| One button that shows several password fields at once (#81 has a button for each field) | `peek:` |
| Theme colours are missing from the first page that's loaded | `showScreen:owner:` loads an empty page first |

## What stays in Vault

- **`VTSquares`, the QR code,** and **`VTClock`, the time a code has left.** They
  draw something only Vault needs, and both already sit in Trellis as views.
- **Menu bar shortcuts.** They're menu items, so `key=` on a button (#32) has
  nothing to replace.
- **The clipboard** (`VTPaste.m`): clearing it after 30 seconds and marking copies
  as private is Vault's own promise.
- **Escape, and the arrow keys from the search field to the list:** what they do
  depends on whether something is being edited.
- **Corrections to GNUstep** (`VTDraw.m`, `zoom:`): they belong in GNUstep, not
  in Trellis. `VTDraw.m` can go with GNUstep's gui 0.33.
- **Files, printing and pages in the browser:** the system's own.
