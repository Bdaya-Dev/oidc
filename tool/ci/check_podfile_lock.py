#!/usr/bin/env python3
"""Fails unless each named Flutter plugin was installed through CocoaPods.

Usage: check_podfile_lock.py PODFILE_LOCK PLUGINS_DIR PLUGIN [PLUGIN ...]

Reads the Podfile.lock that `pod install` wrote for a Flutter app. A plugin
counts as installed through CocoaPods when it is listed under PODS and its
EXTERNAL SOURCES entry is a `:path:` that starts with `PLUGINS_DIR/<PLUGIN>/`,
the podhelper's link to the plugin's own podspec. PLUGINS_DIR is relative to
the lock file and differs by platform (Flutter's podhelper.rb):
`.symlinks/plugins` on iOS, `Flutter/ephemeral/.symlinks/plugins` on macOS. With Swift Package Manager on,
Flutter builds SwiftPM-capable plugins through SwiftPM and they are absent from
the lock file, so this tells a CocoaPods build from a SwiftPM one.

Only the two sections this needs are parsed, by their fixed CocoaPods layout
(two-space list items under PODS; a two-space key then a four-space `:path:`
under EXTERNAL SOURCES). Anything else is ignored.

Exit status:
  0  every plugin is installed from its podspec
  1  at least one is missing or comes from somewhere else (each is listed)
  2  bad usage, an unreadable file, or a file with no PODS section
"""

from __future__ import annotations

import re
import sys

SECTION = re.compile(r"^(\S[^:]*):\s*$")
POD_ITEM = re.compile(r'^  - "?([^\s"(/]+)')
SOURCE_KEY = re.compile(r'^  "?([^\s":]+)"?:\s*$')
SOURCE_PATH = re.compile(r'^    :path:\s*"?([^"]*)"?\s*$')


def parse(text: str) -> tuple[set[str], dict[str, str]]:
    """Returns (pod names under PODS, {pod: path} under EXTERNAL SOURCES)."""
    pods: set[str] = set()
    paths: dict[str, str] = {}
    section = None
    source_key = None
    saw_pods = False
    for line in text.splitlines():
        m = SECTION.match(line)
        if m:
            section = m.group(1)
            saw_pods = saw_pods or section == "PODS"
            source_key = None
            continue
        if section == "PODS":
            m = POD_ITEM.match(line)
            if m:
                pods.add(m.group(1))
        elif section == "EXTERNAL SOURCES":
            m = SOURCE_KEY.match(line)
            if m:
                source_key = m.group(1)
                continue
            m = SOURCE_PATH.match(line)
            if m and source_key:
                paths[source_key] = m.group(1)
    if not saw_pods:
        raise ValueError("no PODS section")
    return pods, paths


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print("usage: check_podfile_lock.py PODFILE_LOCK PLUGINS_DIR PLUGIN [PLUGIN ...]", file=sys.stderr)
        return 2
    lock, plugins_dir, plugins = argv[0], argv[1], argv[2:]
    if not plugins_dir or plugins_dir.startswith("/") or plugins_dir.endswith("/"):
        print(f"check_podfile_lock: PLUGINS_DIR must be relative with no trailing slash: {plugins_dir!r}", file=sys.stderr)
        return 2
    try:
        with open(lock, encoding="utf-8") as f:
            pods, paths = parse(f.read())
    except (OSError, UnicodeDecodeError, ValueError) as e:
        print(f"check_podfile_lock: {lock}: {type(e).__name__}: {e}", file=sys.stderr)
        return 2
    problems = []
    for plugin in plugins:
        path = paths.get(plugin)
        if plugin not in pods:
            problems.append(f"{plugin} is not under PODS (built through SwiftPM, or not at all)")
        elif path is None:
            problems.append(f"{plugin} has no EXTERNAL SOURCES :path: entry")
        elif not path.startswith(f"{plugins_dir}/{plugin}/"):
            problems.append(f"{plugin} comes from {path!r}, not its plugin podspec")
    for p in problems:
        print(f"::error::{lock}: {p}")
    if problems:
        return 1
    print(f"check_podfile_lock: {lock}: {', '.join(plugins)} installed from their podspecs")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
