# Moving Vault's own controls to Trellis

What the Linux and Windows app still does itself, and which shared Trellis
feature could take its place. Written on December 31, 2026, and gone through
again on January 1, 2027, with Trellis 0.14.8. Numbers with # are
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
| Buttons and rows shown or hidden from code | `VTHide` and `setHidden:` in many places | `<if>`, #10; `bind-state=`, #5; conditions in bindings, #66 | Not in 0.14.8, which has `bind-hidden=` only | Keep them. `bind-hidden=` wants a property for each button, which is more code than the line it replaces |
| Dots or letters in a password field, made of two fields | `VTTrade`, `tradeFieldsIn:`, `peek:` | `reveal="yes"`, #81 | Open, in review | Keep the pair of fields |
| Growing the window to fit its content | None yet | `size-window="height"`, #73 | Open | Not needed now |

None of the features above is in 0.14.8 yet. The entry card is the biggest gain
once they are: most of `buildCard` and `rebuild` exists to put the keyboard back.

## What has moved

| Vault's own | Since | Trellis |
|---|---|---|
| `fitBar`, which made the window header narrower | 0.14.5 | A search field with a `min-width` gives way first, and Tab reaches the "…" menu |
| `startDialog:`, which gave a dialog's button the keyboard | 0.14.8 | A dialog with nothing to type in starts on a button |
| `VTChooser`, the arrows on a closed pop-up | 0.14.8 | Up and Down open its menu |
| A space sent to a segmented bar for Return | 0.14.8 | The bar takes Return |

## What Trellis lacks

These would help any app, so they belong in Trellis if its maintainers agree.

| Gap | What Vault does now |
|---|---|
| While a dialog shows, clicks on the page are stopped, but not those on search and Add where the theme puts them in the title bar | `sendEvent:` stops them, and brings the dialog to the front |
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
