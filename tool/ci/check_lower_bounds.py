#!/usr/bin/env python3
"""Proves that each published package works with the lowest versions it allows.

Every package is copied out of the workspace, which would otherwise hide a
constraint that is too low, and stripped of its dev dependencies, which an app
that depends on it never resolves. Then every direct dependency is pinned to the
lowest version its constraint names, `dart analyze` checks lib/ and bin/, and a
compile of every public library catches an old dependency that no longer builds.
`pub downgrade` alone would not do: it can stop above a bound that does resolve,
and pass without ever testing it. A bound that no resolution can reach (the SDK
or another dependency asks for more) is named in the output, and that dependency
is taken as low as it goes.

Only the constraints in our own pubspecs are judged. Transitive dependencies
stay as new as those allow: a too-low bound in somebody else's pubspec is not
one we can repair without adding dependencies we do not use.

Our own packages come from the copies next to it (--workspace local), so only
third-party bounds are judged: inside one pull request the code of two packages
changes together, and their versions do not. --workspace published, for the
release pull request, takes them from pub.dev at their lowest allowed version,
except where that version is not published yet.

    check_lower_bounds.py --workspace local|published [--package NAME ...]
    check_lower_bounds.py needed BASE    (writes needed=true|false)
"""

import argparse
import concurrent.futures
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

import yaml

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
# Compiled for the web: their libraries do not build for the VM.
WEB = {"oidc_web", "oidc_web_core"}
PROBE = "lower_bounds_probe.dart"


def published_packages(root):
    """{name: (directory, pubspec)} of every package that goes to pub.dev."""
    found = {}
    for path in sorted(glob.glob(os.path.join(root, "packages", "*", "pubspec.yaml"))):
        with open(path, encoding="utf-8") as f:
            spec = yaml.safe_load(f)
        if spec.get("publish_to") != "none":
            found[spec["name"]] = (os.path.dirname(path), spec)
    return found


def affects(changed, directories):
    """Whether these paths can change what a lower bound is checked against."""
    watched = [f"packages/{d}/{what}" for d in directories
               for what in ("pubspec.yaml", "lib/", "bin/")]
    own = ("tool/ci/check_lower_bounds.py", "tool/ci/test_check_lower_bounds.py")
    return any(path in own
               or any(path == w or (w.endswith("/") and path.startswith(w))
                      for w in watched)
               for path in changed)


def lower_bound(constraint):
    match = re.match(r"\s*(?:\^|>=)?\s*(\d+\.\d+\.\d+[0-9A-Za-z.+-]*)", str(constraint))
    return match.group(1) if match else None


def published_versions(name):
    try:
        with urllib.request.urlopen(f"https://pub.dev/api/packages/{name}", timeout=30) as r:
            return {v["version"] for v in json.load(r)["versions"]}
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return set()
        raise


def local_dependencies(name, packages, workspace, versions):
    """Our packages that [name] must take from the copies instead of pub.dev."""
    local, seen, queue = set(), {name}, [name]
    while queue:
        spec = packages[queue.pop()][1]
        for dep, constraint in (spec.get("dependencies") or {}).items():
            if dep not in packages:
                continue
            bound = lower_bound(constraint)
            if workspace == "local" or bound not in versions(dep):
                have = packages[dep][1]["version"]
                if workspace == "published" and bound != have:
                    raise ValueError(f"{spec['name']} needs {dep} {bound}, which is neither "
                                     f"on pub.dev nor the version here ({have})")
                local.add(dep)
                if dep not in seen:
                    seen.add(dep)
                    queue.append(dep)
    return local


def standalone(spec, overrides):
    """[spec] as a package on its own, outside the workspace."""
    out = {k: v for k, v in spec.items()
           if k not in ("resolution", "dev_dependencies", "dependency_overrides")}
    if overrides:
        out["dependency_overrides"] = {n: {"path": p} for n, p in sorted(overrides.items())}
    return out


def direct_bounds(spec, local):
    """{name: lowest version} of the hosted direct dependencies not from a copy."""
    bounds = {n: lower_bound(c) for n, c in (spec.get("dependencies") or {}).items()
              if n not in local and not isinstance(c, dict)}
    return {n: b for n, b in sorted(bounds.items()) if b}


def reachable(bounds, resolves):
    """The largest set of [bounds] that resolves together, taken all at once or
    else one by one. `resolves(pins)` says whether these exact versions do."""
    if resolves(bounds):
        return dict(bounds)
    pins = {}
    for name, version in bounds.items():
        if resolves({**pins, name: version}):
            pins[name] = version
    return pins


def pin_sets(bounds, resolves):
    """(sets of pins to test, names of the bounds in none of them). A bound that
    lost to another in one set goes first in the next, so each one that resolves
    at all gets tested."""
    sets, rest = [], list(bounds)
    while True:
        order = rest + [n for n in bounds if n not in rest]
        pins = reachable({n: bounds[n] for n in order}, resolves)
        won = [n for n in rest if n in pins]
        if won or not sets:
            sets.append(pins)
        rest = [n for n in rest if n not in pins]
        if not won or not rest:
            return sets, sorted(rest)


def pin(path, spec, pins):
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump(dict(spec, dependencies={**(spec.get("dependencies") or {}), **pins}),
                       f, sort_keys=False)


def copy_package(source, target, overrides):
    shutil.copytree(source, target, ignore=shutil.ignore_patterns(
        ".dart_tool", "build", "example", "test", "pubspec.lock",
        "pubspec_overrides.yaml", "analysis_options.yaml"))
    path = os.path.join(target, "pubspec.yaml")
    with open(path, encoding="utf-8") as f:
        spec = yaml.safe_load(f)
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump(standalone(spec, overrides), f, sort_keys=False)


def run(args, cwd):
    program = shutil.which(args[0]) or args[0]
    return subprocess.run([program, *args[1:]], cwd=cwd, capture_output=True,
                          encoding="utf-8", errors="replace", timeout=900)


def analyzer_errors(output):
    """The errors in `dart analyze --format=json` output."""
    start = output.index('{"version"')
    report = json.JSONDecoder().raw_decode(output[start:])[0]
    return [f"{d['location']['file']}:{d['location']['range']['start']['line']}: "
            f"{d['problemMessage']}"
            for d in report["diagnostics"] if d["severity"] == "ERROR"]


def public_libraries(lib):
    """Every library under [lib] that an app may import: not src/, no parts."""
    found = []
    for path in glob.glob("**/*.dart", root_dir=lib, recursive=True):
        path = path.replace(os.sep, "/")
        with open(os.path.join(lib, path), encoding="utf-8") as f:
            part = re.search(r"(?m)^part of\b", f.read())
        if not path.startswith("src/") and path != PROBE and not part:
            found.append(path)
    return sorted(found)


def build_commands(name, flutter, directory):
    """The probe's source and the commands that compile it and the binaries."""
    libs = public_libraries(os.path.join(directory, "lib"))
    source = "".join(f"// ignore: unused_import\nimport 'package:{name}/{f}' as l{i};\n"
                     for i, f in enumerate(libs)) + "\nvoid main() {}\n"
    entry = f"lib/{PROBE}"
    if flutter and name in WEB:
        commands = [["flutter", "build", "web", "--no-pub", "-t", entry]]
    elif flutter:
        commands = [["flutter", "build", "bundle", "--no-pub", "-t", entry]]
    elif name in WEB:
        commands = [["dart", "compile", "js", "-o", "probe.js", entry]]
    else:
        bins = sorted(glob.glob("bin/*.dart", root_dir=directory))
        commands = [["dart", "compile", "kernel", "-o", f"probe{i}.dill", f]
                    for i, f in enumerate([entry, *bins])]
    return source, commands


def check(name, packages, shared, work, local):
    """One package's result: {"package", "ok", "step", "detail"}."""
    source, spec = packages[name]
    directory = os.path.join(work, name)
    copy_package(source, directory, {d: os.path.join(shared, d) for d in local})
    flutter = "flutter" in (spec.get("dependencies") or {})
    tool = "flutter" if flutter else "dart"

    def failed(step, detail):
        return {"package": name, "ok": False, "step": step, "detail": detail[-4000:]}

    pubspec = os.path.join(directory, "pubspec.yaml")
    with open(pubspec, encoding="utf-8") as f:
        copy = yaml.safe_load(f)
    bounds = direct_bounds(spec, local)

    def resolves(pins):
        pin(pubspec, copy, pins)
        return run([tool, "pub", "get"], directory).returncode == 0

    sets, rest = pin_sets(bounds, resolves)
    unreachable = [f"{n} {bounds[n]}" for n in rest]
    probe = os.path.join(directory, "lib", PROBE)
    for pins in sets:
        pin(pubspec, copy, pins)
        r = run([tool, "pub", "get"], directory)
        others = [n for n in bounds if n not in pins]
        if not r.returncode and others:
            r = run([tool, "pub", "downgrade", *others], directory)
        if r.returncode:
            return failed("resolve", r.stdout + r.stderr)
        targets = [d for d in ("lib", "bin") if os.path.isdir(os.path.join(directory, d))]
        r = run(["dart", "analyze", "--no-fatal-warnings", "--format=json", *targets], directory)
        if r.returncode:
            try:
                errors = analyzer_errors(r.stdout)
            except (ValueError, KeyError):
                errors = []
            return failed("analyze", "\n".join(errors) or r.stdout + r.stderr)
        text, commands = build_commands(name, flutter, directory)
        with open(probe, "w", encoding="utf-8") as f:
            f.write(text)
        if flutter and name in WEB:
            os.makedirs(os.path.join(directory, "web"), exist_ok=True)
            with open(os.path.join(directory, "web", "index.html"), "w", encoding="utf-8") as f:
                f.write('<!DOCTYPE html><html><head></head><body>'
                        '<script src="flutter_bootstrap.js" async></script></body></html>\n')
        for command in commands:
            r = run(command, directory)
            if r.returncode:
                return failed("build", r.stdout + r.stderr)
        os.remove(probe)
    return {"package": name, "ok": True, "unreachable": unreachable}


def main(argv):
    if argv[:1] == ["needed"]:
        packages = published_packages(ROOT)
        if not packages:
            print("::error::no published package found under packages/")
            return 1
        changed = subprocess.run(
            ["git", "diff", "--name-only", "--no-renames", f"{argv[1]}...HEAD"],
            cwd=ROOT, check=True, capture_output=True, encoding="utf-8").stdout.splitlines()
        answer = affects(changed, [os.path.basename(d) for d, _ in packages.values()])
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"needed={'true' if answer else 'false'}\n")
        print(f"needed={answer}")
        return 0

    parser = argparse.ArgumentParser()
    parser.add_argument("--workspace", choices=["local", "published"], required=True)
    parser.add_argument("--package", action="append")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args(argv)
    packages = published_packages(ROOT)
    names = args.package or list(packages)
    cache = {}

    def versions(name):
        if name not in cache:
            cache[name] = published_versions(name)
        return cache[name]

    results, plans = [], {}
    for name in names:
        try:
            plans[name] = local_dependencies(name, packages, args.workspace, versions)
        except ValueError as e:
            results.append({"package": name, "ok": False, "step": "constraints",
                            "detail": str(e)})
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        shared, work = os.path.join(tmp, "shared"), os.path.join(tmp, "work")
        for name, (source, _) in packages.items():
            copy_package(source, os.path.join(shared, name), {})
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            futures = [pool.submit(check, n, packages, shared, work, local)
                       for n, local in plans.items()]
            for future in concurrent.futures.as_completed(futures):
                result = future.result()
                print(f"{result['package']}: {'ok' if result['ok'] else 'FAILED'}", flush=True)
                results.append(result)
    for r in sorted(results, key=lambda r: r["package"]):
        if r.get("unreachable"):
            print(f"{r['package']}: nothing resolves these bounds, so they were not "
                  f"tested: {', '.join(r['unreachable'])}")
    bad = sorted((r for r in results if not r["ok"]), key=lambda r: r["package"])
    for r in bad:
        print(f"::error title=Lowest versions::{r['package']} does not {r['step']}")
        print(r["detail"])
    print(json.dumps({"workspace": args.workspace, "checked": len(results),
                      "failed": [r["package"] for r in bad]}))
    return 1 if bad or not results else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
