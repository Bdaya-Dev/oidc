#!/usr/bin/env python3
"""Prints which redirect schemes an Android manifest routes to an activity.

Diagnostics for the Android E2E job: did the merged manifest in the APK that
patrol installed register OidcRedirectActivity, and for which schemes?

Usage:
  android_manifest_redirects.py MANIFEST.xml [--activity-suffix NAME]

MANIFEST.xml is the decoded XML manifest, for example the output of
`apkanalyzer manifest print app.apk`. The output is one JSON object:

  {"activity_suffix": "...", "activities": [
     {"name": "...", "exported": "true", ("alias_of": "..." for an alias)
      "intent_filters": [{"actions": [...], "categories": [...],
                          "data": [{"scheme": "...", "host": "..."}]}]}]}

Exit codes: 0 when at least one matching activity is found, 1 when none is
(or the file is unreadable), 64 for bad arguments. The job reports this as a
diagnostic; it does not decide the job's result.
"""

from __future__ import annotations

import argparse
import json
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"


def _attr(elem: ET.Element, name: str) -> str | None:
    return elem.get(ANDROID + name)


def redirects(manifest_xml: str, activity_suffix: str) -> dict:
    root = ET.fromstring(manifest_xml)
    activities = []
    for act in root.iter():
        if act.tag not in ("activity", "activity-alias"):
            continue
        name = _attr(act, "name") or ""
        # An <activity-alias> routes its intent filters to targetActivity, so
        # it counts when its target is the activity, whatever its own name.
        target = _attr(act, "targetActivity") if act.tag == "activity-alias" else None
        if not name.endswith(activity_suffix) and not (
            target and target.endswith(activity_suffix)
        ):
            continue
        filters = []
        for f in act.findall("intent-filter"):
            filters.append(
                {
                    "actions": [_attr(a, "name") for a in f.findall("action")],
                    "categories": [_attr(c, "name") for c in f.findall("category")],
                    "data": [
                        {
                            k: v
                            for k in ("scheme", "host", "path", "pathPrefix")
                            if (v := _attr(d, k)) is not None
                        }
                        for d in f.findall("data")
                    ],
                }
            )
        entry = {"name": name, "exported": _attr(act, "exported"), "intent_filters": filters}
        if act.tag == "activity-alias":
            entry["alias_of"] = target
        activities.append(entry)
    return {"activity_suffix": activity_suffix, "activities": activities}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("manifest")
    parser.add_argument("--activity-suffix", default="OidcRedirectActivity")
    try:
        args = parser.parse_args(argv)
    except SystemExit as e:
        return 64 if e.code else 0
    try:
        with open(args.manifest, encoding="utf-8") as f:
            result = redirects(f.read(), args.activity_suffix)
    except (OSError, ET.ParseError) as e:
        print(f"{args.manifest}: not a readable manifest ({e})")
        return 1
    print(json.dumps(result, indent=2))
    return 0 if result["activities"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
