#!/usr/bin/python3
"""Put the drawings on one page for review: page.py LIGHT DARK OUT.html"""
import base64
import html
import os
import subprocess
import sys

light, dark, out = sys.argv[1:]

PARTS = [
    ("Using a shared vault", "Private passwords stay as they are. A shared vault adds its name in the list and on the card.", [
        ("01-shared-entry", "A shared password", "The line at the top right says which vault it’s in and how many people see it."),
        ("02-vaults", "Your vaults", "From the Vault menu. Private can’t be shared."),
        ("08-move", "Moving a password", "The dialog says who will see it before it moves."),
    ]),
    ("Adding and removing people", "Codes are read aloud, so nobody can slip in by sending an email.", [
        ("04-your-code", "Your code", "The other person reads this out."),
        ("05-add-someone", "Adding someone", "You type their code and the name you know them by. The app remembers both."),
        ("03-people", "Who’s in the vault", "Company recovery has its own row here, never hidden in a setting."),
        ("06-remove", "Removing someone", "It says plainly that they may still know today’s passwords."),
        ("07-change-these", "What to change afterwards", "The list ticks itself off, and waits under Health."),
    ]),
    ("When the company uses recovery", "Everyone in the vault sees it. The new person has no name until you give them one.", [
        ("09-recovery-used", "After recovery", "The strip stays until you click I know why."),
        ("dark/09-recovery-used", "The same, dark", ""),
    ]),
    ("Signing in with a work account", "It connects this computer to the server. It never opens the vault.", [
        ("10-connect", "Connecting", "Three ways in, each with where it comes from."),
        ("11-signing-in", "In the browser", "The company’s own page opens. Vault waits here."),
        ("12-sign-in-again", "After 30 days", "Syncing stops until you sign in. Every password still opens."),
    ]),
]

QUESTIONS = [
    ("How to show several vaults", "I drew one alphabetical list with a vault chooser above it. The other way is one list with a heading for each vault: you see the vaults at once, but scan several short lists."),
    ("What to call the two roles", "“Use and change passwords” and “Also manage people”. In the list they read “Can use and change passwords” and “Owner”."),
    ("Where administrators use recovery", "I’d keep it in the command, not the app. Two administrators must each bring their piece, and it should be rare."),
]


def picture(name):
    folder, base = (dark, name[5:]) if name.startswith("dark/") else (light, name)
    small = subprocess.run(["convert", os.path.join(folder, base + ".png"), "-crop", "900x700+1+0", "+repage",
                            "-strip", "-colors", "255", "png8:-"], check=True, capture_output=True).stdout
    return "data:image/png;base64," + base64.b64encode(small).decode()


def figure(name, title, words):
    note = f"<p>{html.escape(words)}</p>" if words else ""
    return (f'<figure><img src="{picture(name)}" width="900" height="700" alt="{html.escape(title)}">'
            f"<figcaption><h3>{html.escape(title)}</h3>{note}</figcaption></figure>")


parts = "".join(
    f"<section><header><h2>{html.escape(t)}</h2><p>{html.escape(w)}</p></header>"
    f'<div class="shots">{"".join(figure(*f) for f in figs)}</div></section>' for t, w, figs in PARTS)
questions = "".join(f"<li><h3>{html.escape(q)}</h3><p>{html.escape(w)}</p></li>" for q, w in QUESTIONS)

page = f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<title>Vault: shared vaults and work sign-in</title>
<meta name="claude:search" content="Proposed screens for a desktop password manager: shared vaults, adding and removing people, company recovery and signing in with a work account. Pictures drawn by the app's own layout, with three questions to answer.">
<meta name="viewport" content="width=device-width">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Alegreya+Sans:wght@400;500&display=swap">
<style>
:root{{color-scheme:light dark;--bg:light-dark(#dde4db,#1a2221);--ink:light-dark(#172c30,#eef0ea);--soft:light-dark(#47585a,#aab6b3);--rule:light-dark(#b9c5bb,#3a4644)}}
:root[data-theme=light]{{color-scheme:light}}:root[data-theme=dark]{{color-scheme:dark}}
*{{box-sizing:border-box;min-width:0}}
body{{margin:0;background:var(--bg);color:var(--ink);font:18px/1.45 "Alegreya Sans",sans-serif}}
h1,h2,h3{{font-weight:500;line-height:1.1;margin:0;text-wrap:balance}}p{{margin:0;max-width:62ch}}
.top{{background:#4b2f47;color:#fffdf6;padding:44px max(20px,calc(50vw - 620px)) 40px}}
h1{{font-size:clamp(32px,5vw,48px);margin-bottom:14px}}
main{{padding:0 max(20px,calc(50vw - 620px)) 64px}}
ol{{list-style:none;margin:0;padding:36px 0 8px;display:grid;gap:28px;grid-template-columns:repeat(auto-fit,minmax(260px,1fr))}}
ol h3{{font-size:22px;margin-bottom:8px}}
section{{border-top:1px solid var(--rule);margin-top:40px;padding-top:32px}}
section header{{margin-bottom:24px}}h2{{font-size:32px;margin-bottom:8px}}header p,figcaption p{{color:var(--soft)}}
.top p{{color:#fffdf6}}
.shots{{display:grid;gap:36px 28px;grid-template-columns:repeat(auto-fit,minmax(min(100%,520px),1fr))}}
figure{{margin:0;max-width:900px}}img{{display:block;width:100%;height:auto;border-radius:3px}}
figcaption{{padding-top:12px}}figcaption h3{{font-size:21px;margin-bottom:4px}}
</style></head><body>
<div class="top"><h1>Shared vaults and work sign-in</h1>
<p>Proposed screens for the desktop app. The app’s own layout and theme drew them, so this is how they would look. Nothing here is built yet, and every name is invented.</p></div>
<main><ol>{questions}</ol>{parts}</main></body></html>
"""
open(out, "w").write(page)
