#!/usr/bin/env python3
"""For trying an update with a made-up key, and nothing else.
   update-test.py manifest SOURCE TO KEY STAGE VERSION   a manifest with updates on
   update-test.py feed FEED TO BASE-URL                  a feed whose files are there"""
import json, sys
what, source, to, *rest = sys.argv[1:]
m = json.load(open(source, encoding="utf-8-sig"))
if what == "manifest":
    key, stage, version = rest
    m["package"]["version"] = version
    m["payload"]["stageRoot"] = m["pipeline"]["stage"]["outputRoot"] = stage
    m["updates"] = {"enabled": True, "provider": "github-release-feed", "channel": "stable", "publicEDKey": key,
        "minimumCheckIntervalHours": 24, "startupDelaySeconds": 5, "github": {"owner": "example", "repo": "example",
        "tagPattern": "v{version}", "releaseNotesUrlPattern": "https://github.com/{owner}/{repo}/releases/tag/{tag}"}}
    for name in "appimage", "msi":
        if m["backends"].get(name, {}).get("enabled"):
            m["backends"][name]["updates"] = {"feedUrl": "https://updates.example.invalid/stable.json"}
    m["outputs"] = {k: "dist/update-test" + v for k, v in {"root": "", "packageRoot": "/packages", "logRoot": "/logs",
        "tempRoot": "/tmp", "validationRoot": "/validation"}.items()}
else:
    for release in m["releases"]:
        for asset in release["assets"]:
            asset["url"] = rest[0] + "/" + asset["name"]
json.dump(m, open(to, "w"), indent=2)
