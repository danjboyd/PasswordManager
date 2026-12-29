#!/usr/bin/python3
"""Write one Trellis file for each proposed screen: screens.py FOLDER.

The styles are the app's own, from Screens/Main.trellis. All names are invented.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MAIN = open(os.path.join(HERE, "../Screens/Main.trellis")).read()
STYLE = re.search(r"<style>(.*)</style>", MAIN, re.S).group(1) + """
  .side-top { flex: none; padding: 10px 14px 4px 14px; }
  .chooser { height: 30px; flex: 1; }
  .person { min-height: 54px; }
  .code { font-size: 24px; font-weight: 500; text-align: center; color: var(--tr-cro-ink, CanvasText); margin: 22px 0 6px 0; }
  .center { text-align: center; }
  .say { font-size: 16px; color: var(--tr-cro-muted, GrayText); margin: 12px 0; }
  .notice { margin: 0 -20px; padding: 10px 20px; gap: 12px; align-items: center; background-color: var(--tr-cro-saffron-tint, var(--tr-surface)); border-bottom: 1px solid var(--tr-cro-rule, var(--tr-border)); }
  .notice-words { flex: 1; min-width: 0; font-size: 16px; color: var(--tr-cro-ink, CanvasText); }
  .form { font-size: 15px; margin-top: 10px; margin-bottom: 4px; }
"""


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;")


def entry(name, under, chosen=False, icon="vault-key"):
    c, t, o = (" chosen", " tile-chosen", " on") if chosen else ("", "", "")
    return (f'<row class="entry{c}"><box class="tile{t}"><label class="glyph" icon="{icon}"/></box>'
            f'<column class="names"><label class="name{o}">{esc(name)}</label>'
            f'<label class="under{o}">{esc(under)}</label></column></row>')


def group(name):
    return f'<column class="group-row"><label class="group">{esc(name)}</label></column>'


ENTRIES = [
    ("Bank", "ada@example.com"),
    ("Build server", "deploy · Engineering"),
    ("Domain names", "ops@example.com · Engineering"),
    ("Electric company", "ada@example.com · Family"),
    ("Library", "ada.l"),
    ("Office Wi-Fi", "Studio 4 · Engineering"),
    ("Payroll", "ada@example.com"),
    ("Streaming", "family@example.com · Family"),
]


def side(vault="All vaults", chosen=None, only=None, alone=False):
    if alone:
        rows = [entry(n, u) for n, u in ENTRIES if " · " not in u]
        return f'<column class="side"><column class="list">{"".join(rows)}</column></column>'
    rows = [entry(n, u.split(" · ")[0] if only else u, n == chosen, "vault-wifi" if "Wi-Fi" in n else "vault-key")
            for n, u in ENTRIES if only is None or u.endswith(only)]
    chooser = (f'<row class="side-top"><popup class="chooser" items="{vault}, Private, Engineering, Family" '
               f'selected="{vault}" a11y-label="Vault"/></row>')
    return f'<column class="side">{chooser}<column class="list">{"".join(rows)}</column></column>'


def line(key, value, *buttons, wide=False):
    return (f'<row class="line"><label class="k{" wide" if wide else ""}">{esc(key)}</label>'
            f'<label class="v" wraps="yes">{esc(value)}</label>{"".join(buttons)}</row>')


def small(words, kind=""):
    return f'<button class="small"{kind}>{esc(words)}</button>'


def big(words, kind=""):
    k = f' kind="{kind}"' if kind else ""
    return f'<button class="big-button"{k}>{esc(words)}</button>'


def icon(name, words):
    return f'<button class="icon" bordered="no" icon="{name}" a11y-label="{words}"/>'


def person(name, under, *buttons):
    return (f'<row class="line person"><column class="names"><label class="name">{esc(name)}</label>'
            f'<label class="under">{esc(under)}</label></column>{"".join(buttons)}</row>')


def notice(words, *buttons):
    return f'<row class="notice"><text class="notice-words">{esc(words)}</text>{"".join(buttons)}</row>'


def card(title, where, lines, *foot):
    return (f'<column class="card"><row class="head"><row class="plane"><label class="title" wraps="no">{esc(title)}</label></row>'
            f'<label class="where" wraps="no">{esc(where)}</label></row><column class="lines">{"".join(lines)}</column>'
            f'<row class="foot"><row class="foot-row">{"".join(foot)}</row></row></column>')


def screen(left, right, status="", button="", dialog="", reminder="", title="passwords.example"):
    b = f'<button class="small">{esc(button)}</button>' if button else ""
    return f"""<!-- owner: Shown -->
<column class="screen">
  <window-header title="{title}">
    <field id="searchField" kind="search" placeholder="Search" a11y-label="Search"/>
    <button kind="primary">Add</button>
  </window-header>
  <row class="body">{left}
    <scroll scrollbar="auto" class="card-side"><column class="holder">{right}</column></scroll></row>
  <row class="status"><label class="message" wraps="no">{esc(status)}</label>{b}<spacer/>
    <label class="reminder" wraps="no">{esc(reminder)}</label></row>
  {dialog}
</column>
<style>{STYLE}</style>
"""


SPACE = "<spacer/>"
EYE, COPY, OPEN = icon("vault-eye", "Show"), icon("vault-copy", "Copy"), icon("vault-open", "Open")
SOLO = '<action-bar class="solo"><button action="noop:" tone="{1}">{0}</button></action-bar>'

DOMAIN = card("Domain names", "Engineering · 4 people", [
    line("Sign-in name", "ops@example.com", COPY),
    '<row class="line"><label class="k">Password</label><row class="value"><label class="dots">••••••••••</label></row>' + EYE + "</row>",
    line("Site", "names.example", OPEN),
], SOLO.format("Delete", "warning"), '<label class="quiet">Changed Dec 20 by Tom</label>', SPACE, SOLO.format("Copy password", "info"))

ENGINEERING_LINES = [
    person("You", "Owner"),
    person("Mia", "Owner", small("Remove…")),
    person("Tom", "Can use and change passwords", small("Remove…")),
    person("Ravi", "Can use and change passwords", small("Remove…")),
    person("Your company can recover this vault", "Two of its administrators together can let someone in", small("Stop…")),
]
ENGINEERING = card("Engineering", "3 passwords · 4 people", ENGINEERING_LINES,
                   big("Rename…"), SPACE, big("Add someone…", "primary"))

VAULTS = card("Vaults", "", [
    person("Private", "3 passwords. Only you, always"),
    person("Engineering", "3 passwords, 4 people. You’re an owner", small("People")),
    person("Family", "2 passwords, 2 people. You’re an owner", small("People")),
], big("Your code"), SPACE, big("New shared vault…", "primary"))

SCREENS = {
    "01-shared-entry": screen(side(chosen="Domain names"), DOMAIN),
    "02-vaults": screen(side(), VAULTS),
    "03-people": screen(side("Engineering", only="Engineering"), ENGINEERING),
    "04-your-code": screen(side(), VAULTS, dialog="""
  <dialog id="dialog" title="Your code" text="Read it out to someone who wants to share with you, on the phone or face to face. It isn’t secret.">
    <row><label selectable="yes" style="width: 440px; font-size: 24px; font-weight: 500; text-align: center">K7QM-2XRT-9FBE-H4WC-TN6P</label></row>
    <button kind="secondary">Copy</button>
    <button kind="primary" action="noop:">Done</button>
  </dialog>"""),
    "05-add-someone": screen(side("Engineering", only="Engineering"), ENGINEERING, dialog="""
  <dialog id="dialog" title="Add someone to Engineering" text="Ask them to choose Vaults, then Your code, and to read it to you. Don’t take it from an email: whoever sent it could be someone else.">
    <column><label class="form">Their code</label>
    <field a11y-label="Their code" value="R3HV-8MKD-1ZYA-7QGS-E5XN" style="width: 420px; height: 36px"/>
    <label class="form">What you call them</label>
    <field a11y-label="What you call them" value="Lena" style="width: 420px; height: 36px"/>
    <label class="form">They can</label>
    <segmented items="Use and change passwords, Also manage people" selected="Use and change passwords" a11y-label="They can" style="height: 30px"/></column>
    <button kind="secondary">Cancel</button>
    <button kind="primary" action="noop:">Add Lena</button>
  </dialog>"""),
    "06-remove": screen(side("Engineering", only="Engineering"), ENGINEERING, dialog="""
  <dialog id="dialog" title="Remove Tom from Engineering?" text="He gets nothing new from now on. He may still know the 3 passwords that are here today, so you’ll get a list of them to change.">
    <button kind="secondary">Cancel</button>
    <button kind="destructive" action="noop:">Remove Tom</button>
  </dialog>""".replace("He gets", "Tom gets").replace("He may", "Tom may")),
    "07-change-these": screen(side("Engineering", only="Engineering"), card("Change these", "Tom could see them", [
        person("Build server", "deploy", small("Replace password…")),
        person("Domain names", "ops@example.com", small("Replace password…")),
        person("Office Wi-Fi", "Studio 4", '<label class="quiet">Changed just now</label>'),
    ], '<label class="quiet grow" wraps="yes">This list stays under Health until it’s done.</label>', big("Later")),
        status="Tom was removed from Engineering."),
    "08-move": screen(side(chosen="Payroll"), card("Payroll", "Private", [
        line("Sign-in name", "ada@example.com", COPY),
        '<row class="line"><label class="k">Password</label><row class="value"><label class="dots">••••••••••</label></row>' + EYE + "</row>",
        line("Site", "payroll.example", OPEN),
    ], SOLO.format("Delete", "warning"), SPACE, SOLO.format("Copy password", "info")), dialog="""
  <dialog id="dialog" title="Move Payroll to a shared vault" text="Everyone in that vault will be able to see and change it.">
    <column><popup items="Engineering (4 people), Family (2 people)" selected="Engineering (4 people)" a11y-label="Vault" style="width: 320px; height: 32px"/></column>
    <button kind="secondary">Cancel</button>
    <button kind="primary" action="noop:">Move it</button>
  </dialog>"""),
    "09-recovery-used": screen(side("Engineering", only="Engineering"), card("Engineering", "3 passwords · 5 people", [
        notice("Your company used recovery today to let someone into this vault. If you don’t know why, ask your administrator.", small("I know why")),
        person("Someone you haven’t named", "Owner, let in by recovery today", small("Name…"), small("Remove…")),
    ] + ENGINEERING_LINES[:5], big("Rename…"), SPACE, big("Add someone…", "primary")),
        status="Recovery was used on Engineering.", button="See who"),
    "10-connect": screen(side(alone=True), card("Server", "Not connected", [
        '<text class="say">With a server, your passwords are on all your computers, and you can share some of them. It can’t read any.</text>',
        person("I have an invitation", "A link from whoever runs the server", small("Use it…")),
        person("I have a work account", "Your company’s own sign-in, in your browser", small("Sign in…")),
        person("I had this vault on a server before", "With your recovery code", small("Connect again…")),
    ], '<label class="quiet grow" wraps="yes">Nothing leaves this computer until you choose one.</label>'), title="This computer"),
    "11-signing-in": screen(side(alone=True), card("Server", "Not connected", [
        person("I have an invitation", "A link from whoever runs the server", small("Use it…")),
        person("I have a work account", "Your company’s own sign-in, in your browser", small("Sign in…")),
    ], ""), dialog="""
  <dialog id="dialog" title="Finish in your browser" text="Your company’s sign-in page is open there. Vault goes on by itself when you’re done. Your company never learns your passphrase, and signing in doesn’t open your vault.">
    <button kind="secondary">Cancel</button>
    <button kind="primary" action="noop:">Open it again</button>
  </dialog>""", title="This computer"),
    "12-sign-in-again": screen(side(chosen="Domain names"), DOMAIN,
                               status="Sign in at work again to keep syncing. Everything here still opens.", button="Sign in…"),
}

if __name__ == "__main__":
    os.makedirs(sys.argv[1], exist_ok=True)
    for name, text in SCREENS.items():
        with open(os.path.join(sys.argv[1], name + ".trellis"), "w") as f:
            f.write(text)
