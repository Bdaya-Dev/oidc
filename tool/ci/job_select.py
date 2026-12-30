#!/usr/bin/env python3
"""Decides which E2E job groups in tests.yaml a change can affect.

The `changes` job runs it and publishes one 'true'/'false' output per group:

    android  android
    apple    ios, macos, darwin-coordinator
    linux    linux
    windows  windows
    web      web

(tool/ci/ci_gate_policy.json maps groups to jobs; ci-gate checks the map.)

Usage:
    job_select.py select <base> <head>   classify base..head, print JSON
    job_select.py decide                 combine the answers into the `changes`
                                         outputs (inputs in the environment)
    job_select.py queue-tested <sha>     did a merge_group run of tests.yaml
                                         pass for <sha>, with no job skipped?
    job_select.py escapes                write the escape log (ci-gate)
    job_select.py check [--report <f>]   every tracked file classifies, every
                                         workspace member and heavy job has a
                                         group

A pull request runs less than that (`pr_groups`): a group only when the diff
touches that platform's own code or its test setup. Two rules differ from the
ones below, for workspace members other than the example:
  - lib/ counts only for the platforms the package belongs to: a federated
    implementation's `flutter.plugin.platforms`, or PLATFORM_PACKAGES. A shared
    package's lib/ belongs to none, so its device tests wait for the queue.
  - a platform package's pubspec.yaml counts for its own platforms only.
Every other path counts on a pull request as it does in the queue. The label
ci:device-tests runs every device job on the pull request.

Every answer fails safe: anything unclear (a missing revision, a failed git
or yq call, a path no rule recognises, an exception) selects every group.

How a path is classified (`classify_path`):
  - *.md and docs/** select nothing (the docs rule #599 already applies).
  - Any pubspec.yaml, pubspec_overrides.yaml or pubspec.lock selects
    everything: the workspace has one shared resolution.
  - .github/workflows/tests.yaml is parsed at base and head (yq) and compared
    job by job. A changed top-level key, a changed `changes` or `ci-gate`
    job, or a job the policy does not know selects everything; a changed
    heavy job selects its group; a changed unit job selects nothing.
  - Another workflow selects the groups of the tests.yaml jobs that `uses:`
    it (macos_integration.yaml -> apple), else nothing.
  - .github/actions/** (composite actions every job uses) selects everything.
  - tool/** and .github/scripts/** select the groups of whatever references
    them, followed through other helpers. A helper nothing references
    selects everything.
  - A path in a workspace member uses the package map derived from the
    pubspecs (`member_groups`) plus the layer rules: test/ selects nothing;
    testing/windows/, tests that only the windows job runs, selects that job;
    lib/ selects the member's groups; a native directory (android, ios,
    macos, darwin, linux, windows, web) selects its platform's group; in
    packages/oidc/example, everything but test/ and the platform
    directories selects everything.
  - Anything else selects everything.

The package map: start at packages/oidc/example with every group and follow
its dependencies and dev dependencies through the workspace members. Entering
a federated implementation (a pubspec with `flutter.plugin.implements`)
narrows the groups to the platforms its `flutter.plugin.platforms` lists,
because Flutter's generated registrant calls its `registerWith()` only on
those platforms. The narrowing is skipped when the depending package imports
the implementation itself: a member's lib/, or for the example the files the
non-macOS harness reaches (lib/ and patrol_test/, followed through their
imports). The macOS harness (integration_test/*_test.dart, run only by the
macOS job) adds the apple group.
"""

import json
import os
import posixpath
import re
import subprocess
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
POLICY_PATH = os.path.join(HERE, "ci_gate_policy.json")

GROUPS = ("android", "apple", "linux", "windows", "web")
ALL = frozenset(GROUPS)
NONE = frozenset()
# Flutter platform (or native source directory) -> job group.
PLATFORM_GROUP = {
    "android": "android",
    "ios": "apple",
    "macos": "apple",
    "darwin": "apple",
    "linux": "linux",
    "windows": "windows",
    "web": "web",
}
# A label that runs every device job on a pull request.
DEVICE_LABEL = "ci:device-tests"
# Platform code that is not a federated implementation, so no pubspec says
# which platforms it belongs to. A package missing here counts as shared, and
# its device tests wait for the merge queue.
PLATFORM_PACKAGES = {
    "oidc_desktop": frozenset({"linux", "windows"}),
    "oidc_loopback_listener": frozenset({"apple", "linux", "windows"}),
    "oidc_web_core": frozenset({"web"}),
}
EXAMPLE = "packages/oidc/example"
EXAMPLE_PLATFORM_DIRS = ("android", "ios", "macos", "linux", "windows", "web")
WORKFLOW = ".github/workflows/tests.yaml"
# Jobs that decide the selection or judge it: a change to them runs everything.
SELECTION_JOBS = ("changes", "apple-runner", "ci-gate")
RESOLUTION_FILES = ("pubspec.yaml", "pubspec.lock", "pubspec_overrides.yaml")
# Files in a non-example member that only analyze or unit tests read.
UNIT_ONLY_MEMBER_FILES = ("analysis_options.yaml", "dart_test.yaml", "LICENSE")
# Repository files no tests.yaml job reads, and who does read them.
NO_JOB_READS = {
    "codecov.yml": "the Codecov service",
    "cspell.json": "the spell checker in editors",
    "mkdocs.yml": "docs.yaml",
    "mkdocs.ps1": "maintainers, to preview the docs",
    "context7.json": "the Context7 index",
    ".gitguardian.yaml": "GitGuardian",
    ".firebaserc": "the Firebase workflows",
    "firebase.json": "the Firebase workflows",
    "logo.png": "the README",
    "logo.svg": "the README",
    "LICENSE": "readers",
    ".github/FUNDING.yml": "GitHub",
    ".github/dependabot.yaml": "Dependabot",
    ".github/ISSUE_TEMPLATE/config.yml": "GitHub's issue form",
}
# Where helpers are looked up when classifying a helper change.
CORPUS_PREFIXES = (".github/", "tool/")
# Also searched: the root pubspec's melos scripts, which jobs run by name.
CORPUS_FILES = ("pubspec.yaml",)


class Unclear(Exception):
    """Raised when an input cannot be read; the caller selects everything."""


def load_policy(path=POLICY_PATH):
    with open(path, encoding="utf-8") as f:
        policy = json.load(f)
    groups = policy.get("groups")
    if not isinstance(groups, dict) or sorted(groups) != sorted(GROUPS):
        raise Unclear(f"{path}: groups must be exactly {sorted(GROUPS)}")
    return policy


def job_group(policy, job):
    for group, jobs in policy["groups"].items():
        if job in jobs:
            return group
    return None


# --------------------------------------------------------------------------
# git and YAML access


_GIT_MEMO = {}


class Repo:
    """git plumbing with a blob cache. `env` lets tests add an object
    directory (GIT_OBJECT_DIRECTORY plus GIT_ALTERNATE_OBJECT_DIRECTORIES)."""

    def __init__(self, path=".", env=None):
        self.path = path
        self.env = env
        self._trees = {}
        self._blobs = {}

    def git(self, *args, stdin=None):
        # Every call this module makes reads immutable objects by id (or
        # HEAD, fixed for the life of a process), so answers are memoised;
        # the mutation check shares the memo across mutants.
        key = (self.path, tuple(args), stdin)
        if key in _GIT_MEMO:
            return _GIT_MEMO[key]
        r = subprocess.run(["git", *args], cwd=self.path, env=self.env, input=stdin,
                           capture_output=True)
        if r.returncode != 0:
            raise Unclear(f"git {' '.join(args[:3])} failed: {r.stderr.decode(errors='replace').strip()}")
        _GIT_MEMO[key] = r.stdout
        return r.stdout

    def commit(self, rev):
        if not rev or set(rev) == {"0"}:
            raise Unclear(f"missing or all-zero revision {rev!r}")
        return self.git("rev-parse", "--verify", "--quiet", "--end-of-options",
                        rev + "^{commit}").decode().strip()

    def tree(self, rev):
        """{path: blob id} for every file at rev."""
        if rev not in self._trees:
            out = self.git("ls-tree", "-r", "-z", "--full-tree", rev)
            files = {}
            for entry in out.split(b"\0"):
                if not entry:
                    continue
                meta, path = entry.split(b"\t", 1)
                mode, kind, sha = meta.split(b" ")
                if kind == b"blob":
                    files[path.decode("utf-8", "surrogateescape")] = sha.decode()
            self._trees[rev] = files
        return self._trees[rev]

    def blobs(self, shas):
        """Reads many blobs with one `git cat-file --batch`."""
        need = [s for s in dict.fromkeys(shas) if s not in self._blobs]
        if need:
            out = self.git("cat-file", "--batch", stdin=("\n".join(need) + "\n").encode())
            pos = 0
            for sha in need:
                nl = out.index(b"\n", pos)
                header = out[pos:nl].split(b" ")
                if len(header) != 3 or header[1] != b"blob":
                    raise Unclear(f"cannot read blob {sha}")
                size = int(header[2])
                self._blobs[sha] = out[nl + 1:nl + 1 + size]
                pos = nl + 1 + size + 1
        return {s: self._blobs[s] for s in shas}

    def read(self, rev, path):
        sha = self.tree(rev).get(path)
        if sha is None:
            return None
        return self.blobs([sha])[sha]

    def diff(self, base, head):
        """[(status, path)] for base..head. -z: paths come out verbatim, never
        quoted. --no-renames: a rename is a delete plus an add, so the old
        path counts too."""
        out = self.git("diff", "--name-status", "-z", "--no-renames", base, head, "--")
        fields = out.split(b"\0")
        if fields and fields[-1] == b"":
            fields.pop()
        if len(fields) % 2:
            raise Unclear("git diff gave an odd number of fields")
        return [(fields[i].decode(), fields[i + 1].decode("utf-8", "surrogateescape"))
                for i in range(0, len(fields), 2)]


_YAML_CACHE = {}


def parse_yaml(data, key=None):
    """YAML -> JSON data with yq, the parser the ci-gate job already uses
    (it keeps `on:` a string key and expands anchors). Cached by `key`
    (a blob id), in memory and, when JOB_SELECT_CACHE names a directory,
    on disk."""
    if key is not None and key in _YAML_CACHE:
        return _YAML_CACHE[key]
    cache_dir = os.environ.get("JOB_SELECT_CACHE")
    cache_file = os.path.join(cache_dir, key + ".json") if cache_dir and key else None
    if cache_file and os.path.exists(cache_file):
        with open(cache_file, encoding="utf-8") as f:
            value = json.load(f)
    else:
        r = subprocess.run(["yq", "-p=yaml", "-o=json", "."], input=data, capture_output=True)
        if r.returncode != 0:
            raise Unclear(f"yq could not parse YAML: {r.stderr.decode(errors='replace').strip()}")
        value = json.loads(r.stdout) if r.stdout.strip() else None
        if cache_file:
            tmp = cache_file + f".{os.getpid()}"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(value, f)
            os.replace(tmp, cache_file)
    if key is not None:
        _YAML_CACHE[key] = value
    return value


def read_yaml(repo, rev, path):
    sha = repo.tree(rev).get(path)
    if sha is None:
        return None
    return parse_yaml(repo.blobs([sha])[sha], key=sha)


# --------------------------------------------------------------------------
# The package map


PACKAGE_REF = re.compile(r"package:([a-z_][a-z0-9_]*)/")
DIRECTIVE = re.compile(r"\b(?:import|export|part)\s+(['\"])(.+?)\1")
CONFIGURED = re.compile(r"\bif\s*\([^)]*\)\s*(['\"])(.+?)\1")


def dart_refs(text):
    """(package names referenced, URIs of import/export/part directives and
    their conditional alternatives). Comments are not stripped: an import
    in a comment counts, which can only select more."""
    packages = set(PACKAGE_REF.findall(text))
    uris = [m[1] for m in DIRECTIVE.findall(text)] + [m[1] for m in CONFIGURED.findall(text)]
    return packages, uris


class Workspace:
    """The workspace at one revision: members, their pubspecs, and the groups
    each member's lib/ can affect."""

    def __init__(self, repo, rev):
        self.repo = repo
        self.rev = rev
        files = repo.tree(rev)
        root = read_yaml(repo, rev, "pubspec.yaml")
        if not isinstance(root, dict) or not isinstance(root.get("workspace"), list):
            raise Unclear("the root pubspec.yaml has no workspace list")
        self.members = {}  # dir -> name
        self.pubspecs = {}  # name -> pubspec data
        for d in root["workspace"]:
            if not isinstance(d, str):
                raise Unclear(f"workspace entry {d!r} is not a path")
            d = posixpath.normpath(d)
            spec = read_yaml(repo, rev, d + "/pubspec.yaml")
            if not isinstance(spec, dict) or not isinstance(spec.get("name"), str):
                raise Unclear(f"{d}/pubspec.yaml has no name")
            self.members[d] = spec["name"]
            self.pubspecs[spec["name"]] = spec
        if self.members.get(EXAMPLE) is None:
            raise Unclear(f"{EXAMPLE} is not a workspace member")
        self.root = self.members[EXAMPLE]
        self.dirs = {name: d for d, name in self.members.items()}
        self._dart = {p: sha for p, sha in files.items() if p.endswith(".dart")}
        self.nonmac, self.mac = self._harness_closures()
        self.groups = self._member_groups()

    def member_of(self, path):
        best = None
        for d in self.members:
            if path.startswith(d + "/") and (best is None or len(d) > len(best)):
                best = d
        return best

    def _texts(self, paths):
        shas = [self._dart[p] for p in paths]
        blobs = self.repo.blobs(shas)
        return {p: blobs[self._dart[p]].decode("utf-8", "replace") for p in paths}

    def _closure(self, entries):
        """Example .dart files reachable from `entries`, and the packages
        they reference."""
        seen, packages = set(), set()
        todo = [p for p in entries if p in self._dart]
        while todo:
            batch = [p for p in dict.fromkeys(todo) if p not in seen]
            todo = []
            seen.update(batch)
            for path, text in self._texts(batch).items():
                refs, uris = dart_refs(text)
                packages |= refs
                for uri in uris:
                    if uri.startswith("dart:"):
                        continue
                    if uri.startswith("package:"):
                        name, _, rest = uri[len("package:"):].partition("/")
                        if name != self.root:
                            continue
                        target = f"{EXAMPLE}/lib/{rest}"
                    elif ":" in uri:
                        continue
                    else:
                        target = posixpath.normpath(posixpath.join(posixpath.dirname(path), uri))
                    if target in self._dart and target not in seen:
                        todo.append(target)
        return seen, packages

    def _harness_closures(self):
        def under(*dirs):
            return [p for p in self._dart if any(p.startswith(f"{EXAMPLE}/{d}/") for d in dirs)]

        nonmac = self._closure(under("lib", "patrol_test"))
        mac_entries = [p for p in under("integration_test") if p.endswith("_test.dart")]
        mac = self._closure(under("lib") + mac_entries)
        return nonmac, mac

    def _lib_packages(self, name):
        d = self.dirs[name]
        paths = [p for p in self._dart if p.startswith(d + "/lib/")]
        refs = set()
        for text in self._texts(paths).values():
            refs |= dart_refs(text)[0]
        return refs

    def platform_groups(self, name):
        """The groups of a federated implementation, or None for any other
        package."""
        plugin = (self.pubspecs[name].get("flutter") or {}).get("plugin") or {}
        if not isinstance(plugin, dict) or not plugin.get("implements"):
            return None
        platforms = plugin.get("platforms")
        if not isinstance(platforms, dict) or not platforms:
            raise Unclear(f"{name} implements a plugin but lists no platforms")
        groups = set()
        for platform in platforms:
            if platform not in PLATFORM_GROUP:
                raise Unclear(f"{name}: unknown plugin platform {platform!r}")
            groups.add(PLATFORM_GROUP[platform])
        return frozenset(groups)

    def _member_groups(self):
        result = {name: set() for name in self.pubspecs}
        lib_refs = {}
        seen = set()
        nonmac_refs = self.nonmac[1]
        mac_refs = self.mac[1]

        def deps(name):
            spec = self.pubspecs[name]
            keys = ["dependencies"] + (["dev_dependencies"] if name == self.root else [])
            out = []
            for k in keys:
                section = spec.get(k) or {}
                if not isinstance(section, dict):
                    raise Unclear(f"{name}: {k} is not a map")
                out += [d for d in section if d in self.pubspecs]
            return out

        # The example's dependencies, plus every member its harness imports
        # by name: an imported package is compiled and can run on each
        # platform that harness runs on, whatever its plugin platforms say.
        todo = [(self.root, ALL)]
        todo += [(name, ALL) for name in sorted(nonmac_refs) if name in self.pubspecs]
        todo += [(name, frozenset({"apple"})) for name in sorted(mac_refs) if name in self.pubspecs]
        lib_refs[self.root] = set()  # covered by the seeds above
        while todo:
            name, label = todo.pop()
            if (name, label) in seen:
                continue
            seen.add((name, label))
            result[name] |= label
            for dep in deps(name):
                narrow = self.platform_groups(dep)
                if narrow is None:
                    todo.append((dep, label))
                    continue
                if name not in lib_refs:
                    lib_refs[name] = self._lib_packages(name)
                if dep in lib_refs[name]:
                    todo.append((dep, label))
                else:
                    todo.append((dep, frozenset(label & narrow)))
        return {name: frozenset(g) for name, g in result.items()}


# --------------------------------------------------------------------------
# Classifying paths


class Context:
    """Everything classify_path needs for one base..head comparison."""

    def __init__(self, repo, base, head, policy):
        self.repo = repo
        self.base = base
        self.head = head
        self.policy = policy
        self._ws = None
        self._helper_cache = {}

    @property
    def workspace(self):
        if self._ws is None:
            self._ws = Workspace(self.repo, self.head)
        return self._ws


def classify_tests_yaml(ctx):
    a = read_yaml(ctx.repo, ctx.base, WORKFLOW)
    b = read_yaml(ctx.repo, ctx.head, WORKFLOW)
    if not isinstance(a, dict) or not isinstance(b, dict):
        return ALL, "tests.yaml is missing or not a map at base or head"
    for key in sorted(set(a) | set(b)):
        if key != "jobs" and a.get(key) != b.get(key):
            return ALL, f"tests.yaml: top-level `{key}` changed"
    ja, jb = a.get("jobs"), b.get("jobs")
    if not isinstance(ja, dict) or not isinstance(jb, dict):
        return ALL, "tests.yaml: `jobs` is not a map"
    changed = sorted(j for j in set(ja) | set(jb) if ja.get(j) != jb.get(j))
    if not changed:
        return NONE, "tests.yaml: no job changed (comments or formatting)"
    groups = set()
    for job in changed:
        if job in SELECTION_JOBS:
            return ALL, f"tests.yaml: the `{job}` job changed"
        group = job_group(ctx.policy, job)
        if group is not None:
            groups.add(group)
        elif job not in ctx.policy["no_group"]:
            return ALL, f"tests.yaml: job `{job}` is in no group of the policy"
    return frozenset(groups), "tests.yaml: changed jobs " + ", ".join(changed)


def workflow_text(data):
    return json.dumps(data, sort_keys=True, ensure_ascii=False)


def name_pattern(name):
    return re.compile(r"(?<![\w.-])" + re.escape(name) + r"(?![\w.-])")


def dir_pattern(d):
    # The directory itself (`cd tool/ci/dart_tokens`, `tool/ci/*`), not a
    # file under it, which the file's own patterns catch.
    return re.compile(r"(?<![\w.-])" + re.escape(d) + r"(?:/\*|/(?![\w.-])|(?![\w./-]))")


def helper_patterns(path):
    pats = [name_pattern(path), name_pattern(posixpath.basename(path))]
    parts = path.split("/")
    top = 2 if path.startswith((".github/", "tool/ci/")) else 1
    for i in range(top + 1, len(parts)):
        d = "/".join(parts[:i])
        pats.append(dir_pattern(d))
        if i == top + 1:
            pats.append(dir_pattern(parts[i - 1]))
    return pats


def workflow_users(ctx, name, tests):
    """Groups of the tests.yaml jobs that `uses:` the reusable workflow."""
    groups = set()
    for job_id, job in (tests.get("jobs") or {}).items():
        if isinstance(job, dict) and job.get("uses") == f"./.github/workflows/{name}":
            g, _ = job_location_groups(ctx, job_id)
            groups |= g
    return frozenset(groups)


def job_location_groups(ctx, job_id):
    if job_id in SELECTION_JOBS:
        return ALL, f"used by the `{job_id}` job"
    group = job_group(ctx.policy, job_id)
    if group is not None:
        return frozenset({group}), f"used by `{job_id}`"
    if job_id in ctx.policy["no_group"]:
        return NONE, f"used by `{job_id}` only"
    return ALL, f"used by `{job_id}`, which is in no group"


def classify_helper(ctx, path, visiting=()):
    """Groups of everything that references the helper at `path`."""
    if path in ctx._helper_cache:
        return ctx._helper_cache[path]
    files = ctx.repo.tree(ctx.head)
    tests = read_yaml(ctx.repo, ctx.head, WORKFLOW)
    if not isinstance(tests, dict):
        return ALL, "tests.yaml is missing at head"
    pats = helper_patterns(path)

    def hit(text):
        return any(p.search(text) for p in pats)

    groups, why = set(), []
    for job_id, job in (tests.get("jobs") or {}).items():
        if hit(workflow_text(job)):
            g, w = job_location_groups(ctx, job_id)
            groups |= g
            why.append(w)
    if hit(workflow_text({k: v for k, v in tests.items() if k != "jobs"})):
        groups |= ALL
        why.append("used at the top level of tests.yaml")
    corpus = [p for p in files if (p.startswith(CORPUS_PREFIXES) or p in CORPUS_FILES) and p != path
              and p != WORKFLOW and not p.endswith(".md")]
    texts = ctx.repo.blobs([files[p] for p in corpus])
    for other in corpus:
        raw = texts[files[other]]
        if other.startswith(".github/workflows/"):
            data = parse_yaml(raw, key=files[other])
            if not hit(workflow_text(data)):
                continue
            g = workflow_users(ctx, posixpath.basename(other), tests)
            groups |= g
            why.append(f"used by {other}" + ("" if g else ", which tests.yaml does not use"))
            continue
        if not hit(raw.decode("utf-8", "replace")):
            continue
        if other.startswith(".github/actions/"):
            groups |= ALL
            why.append(f"used by the composite action {other}")
        elif other.startswith(("tool/", ".github/scripts/")):
            if other in visiting:
                continue
            g, _ = classify_helper(ctx, other, visiting + (path,))
            groups |= g
            why.append(f"used by {other}")
        else:
            groups |= ALL
            why.append(f"used by {other}")
    if not why:
        result = (ALL, "a helper nothing references")
    else:
        result = (frozenset(groups), "; ".join(why))
    ctx._helper_cache[path] = result
    return result


def classify_member_path(ctx, path):
    ws = ctx.workspace
    member = ws.member_of(path)
    if member is None:
        return ALL, "not in a workspace member"
    name = ws.members[member]
    rel = path[len(member) + 1:]
    top = rel.split("/", 1)[0]
    if member == EXAMPLE:
        if path in ws.nonmac[0] or path in ws.mac[0]:
            return ALL, "part of the example app or its E2E harness"
        if top == "test":
            return NONE, "example unit tests"
        if top in EXAMPLE_PLATFORM_DIRS:
            return frozenset({PLATFORM_GROUP[top]}), f"the example's {top} runner"
        return ALL, "the example app or its E2E harness"
    groups = ws.groups[name]
    if rel.startswith("testing/windows/"):
        return frozenset({"windows"}), f"{name} tests that only the windows job runs"
    if top == "test":
        return NONE, f"{name} unit tests"
    if not groups:
        return NONE, f"{name} is not built by any E2E job"
    if top == "lib":
        return groups, f"{name} lib, compiled into " + ", ".join(sorted(groups))
    if top in PLATFORM_GROUP:
        return groups & {PLATFORM_GROUP[top]}, f"{name} {top} native sources"
    if top == "example" and "/" in rel:
        return NONE, f"{name}'s example, which no E2E job builds"
    if rel in UNIT_ONLY_MEMBER_FILES:
        return NONE, f"{name} {rel}, read only by analyze or unit tests"
    return ALL, f"{name}: no rule for {rel}"


def classify_path(ctx, path):
    """(groups, reason) for one changed path."""
    base = posixpath.basename(path)
    if path.endswith(".md") or path.startswith("docs/"):
        return NONE, "docs"
    if base in RESOLUTION_FILES:
        return ALL, "a pubspec or lockfile: one shared workspace resolution"
    if path == WORKFLOW:
        return classify_tests_yaml(ctx)
    if path in NO_JOB_READS:
        return NONE, f"read by {NO_JOB_READS[path]}, not by a tests.yaml job"
    if path.startswith(".github/workflows/"):
        tests = read_yaml(ctx.repo, ctx.head, WORKFLOW)
        if not isinstance(tests, dict):
            return ALL, "tests.yaml is missing at head"
        groups = workflow_users(ctx, base, tests)
        return groups, ("a workflow tests.yaml uses" if groups else "a workflow tests.yaml does not use")
    if path.startswith(".github/actions/"):
        return ALL, "a composite action"
    if path.startswith(("tool/", ".github/scripts/")):
        return classify_helper(ctx, path)
    if path.startswith("packages/"):
        return classify_member_path(ctx, path)
    return ALL, "no rule recognises this path"


def pr_groups(ctx, path, groups):
    """The part of `groups` (what `path` selects in the merge queue) that a
    pull request runs: everything, except where the path reaches a platform
    only through shared Dart code."""
    if not path.startswith("packages/"):
        return groups
    ws = ctx.workspace
    member = ws.member_of(path)
    if member is None or member == EXAMPLE:
        return groups
    name = ws.members[member]
    rel = path[len(member) + 1:]
    own = ws.platform_groups(name) or PLATFORM_PACKAGES.get(name, NONE)
    if rel.startswith("lib/") or (rel == "pubspec.yaml" and own):
        return groups & own
    return groups


def select(repo, base, head, policy=None):
    """The selection for base..head as a dict; every group true when unclear.
    `groups` is what the merge queue runs, `pr_groups` what a pull request
    runs of it."""
    out = {"base": base, "head": head, "groups": {g: True for g in GROUPS},
           "pr_groups": {g: True for g in GROUPS}, "paths": [], "unclear": None}
    try:
        policy = policy or load_policy()
        base_c, head_c = repo.commit(base), repo.commit(head)
        changes = repo.diff(base_c, head_c)
        if not changes:
            raise Unclear("empty diff")
        ctx = Context(repo, base_c, head_c, policy)
        union, pr_union = set(), set()
        for status, path in changes:
            if status not in ("A", "M", "D", "T"):
                groups, why = ALL, f"unexpected git status {status}"
            else:
                groups, why = classify_path(ctx, path)
            union |= groups
            pr_union |= pr_groups(ctx, path, groups)
            out["paths"].append({"status": status, "path": path,
                                 "groups": sorted(groups), "rule": why})
        out["groups"] = {g: g in union for g in GROUPS}
        out["pr_groups"] = {g: g in pr_union for g in GROUPS}
    except Exception as e:  # noqa: BLE001 - every failure selects everything
        out["pr_groups"] = {g: True for g in GROUPS}
        out["groups"] = {g: True for g in GROUPS}
        out["unclear"] = f"{type(e).__name__}: {e}"
    return out


# --------------------------------------------------------------------------
# The `changes` job's decision


def answers_every_group(groups):
    return isinstance(groups, dict) and sorted(groups) == sorted(GROUPS) and \
        all(isinstance(v, bool) for v in groups.values())


def wants_device_tests(labels):
    """True when the pull request has DEVICE_LABEL, or when its labels cannot
    be read."""
    try:
        names = json.loads(labels)
    except ValueError:
        return True
    if not isinstance(names, list) or not all(isinstance(n, str) for n in names):
        return True
    return DEVICE_LABEL in names


# What can break the CocoaPods build of oidc_darwin, or changes the check of
# it. The macos job runs that build when one of these changed, and on every
# full run, the nightly included; not in every apple group, to save Mac time.
COCOAPODS_PATHS = (
    "packages/oidc_darwin/darwin/oidc_darwin.podspec",
    "packages/oidc_darwin/darwin/oidc_darwin/",
    "packages/oidc_darwin/pubspec.yaml",
    "packages/oidc/example/ios/Podfile",
    "packages/oidc/example/macos/Podfile",
    "packages/oidc/example/ios/Runner.xcodeproj/",
    "packages/oidc/example/macos/Runner.xcodeproj/",
    "packages/oidc/example/pubspec.yaml",
    ".github/workflows/macos_integration.yaml",
    "packages/oidc/example/integration_test/registration_test.dart",
    "packages/oidc/example/integration_test/shared_registration.dart",
    "tool/ci/check_app_strings.py",
    "tool/ci/check_podfile_lock.py",
)


def wants_cocoapods(mode, sel):
    """True when this run's macos job also builds with CocoaPods only."""
    if mode not in ("pr", "queue") or sel.get("unclear"):
        return True
    return any(p["path"] == c or (c.endswith("/") and p["path"].startswith(c))
               for p in sel.get("paths", []) for c in COCOAPODS_PATHS)


def decide(env):
    """Returns ({output: value}, summary lines). `env` holds:
    EVENT, ACTION, REF, REF_TYPE   the github context
    CODE, E2E                      the #599 answers for the range ('true'/'false')
    SELECT                         `select` JSON for the range, or empty
    PR_LABELS                      JSON list of the pull request's labels
    QUEUE                          `queue-tested` JSON, or empty (main pushes)
    """
    code, e2e = env.get("CODE", ""), env.get("E2E", "")
    for name, value in (("code", code), ("e2e", e2e)):
        if value not in ("true", "false"):
            raise ValueError(f"{name} answered {value!r}")
    if code == "false" and e2e == "true":
        raise ValueError("e2e=true with code=false")
    event, action = env.get("EVENT", ""), env.get("ACTION", "")
    sel = json.loads(env["SELECT"]) if env.get("SELECT") else None
    if sel is not None:
        if not answers_every_group(sel.get("groups")):
            raise ValueError("SELECT has no boolean answer for every group")
    # What selection would run for this range, when there is one.
    would_run = None
    if sel is not None:
        would_run = {g: e2e == "true" and sel["groups"][g] for g in GROUPS}

    pr_event = event == "pull_request" and action in ("opened", "synchronize", "reopened")
    main_push = event == "push" and env.get("REF_TYPE") == "branch" and env.get("REF") == "refs/heads/main"
    deferred = []
    if pr_event and would_run is not None and wants_device_tests(env.get("PR_LABELS", "")):
        mode = "full"
        reason = f"pull request labelled {DEVICE_LABEL}, or its labels cannot be read: everything runs"
        code = e2e = "true"
        run = {g: True for g in GROUPS}
    elif pr_event and would_run is not None:
        mode, reason = "pr", "pull request: groups whose own code or test setup changed"
        own = sel.get("pr_groups")
        if not answers_every_group(own):
            own = would_run
        run = {g: would_run[g] and own[g] for g in GROUPS}
        deferred = [g for g in GROUPS if would_run[g] and not run[g]]
    elif event == "merge_group" and would_run is not None:
        # The group's combined diff (base_sha..head_sha) is exactly what
        # lands, so the PR rules apply to it. The nightly full run and the
        # escape log back this up.
        mode, reason = "queue", "merge queue: groups selected from the group's combined diff"
        run = dict(would_run)
    elif main_push:
        queue = json.loads(env["QUEUE"]) if env.get("QUEUE") else {}
        if queue.get("tested") is True:
            mode = "tested"
            reason = f"merge_group run {queue.get('run_id')} already passed for this commit"
            code = e2e = "false"
            run = {g: False for g in GROUPS}
        else:
            mode = "full"
            reason = "push to main without a passing merge_group run for it: " + \
                str(queue.get("reason") or "no answer")
            code = e2e = "true"
            run = {g: True for g in GROUPS}
    else:
        mode = "full"
        reason = {
            "merge_group": "merge queue without a selection: everything runs",
            "schedule": "nightly: everything runs",
            "workflow_dispatch": "manual run: everything runs",
        }.get(event, f"{event}/{action}: everything runs")
        if pr_event:
            reason = "pull request without a selection: everything runs"
        code = e2e = "true"
        run = {g: True for g in GROUPS}
    selection = {"mode": mode, "reason": reason, "event": event,
                 "cocoapods": run["apple"] and wants_cocoapods(mode, sel),
                 "base": (sel or {}).get("base"), "head": (sel or {}).get("head"),
                 "would_run": would_run, "deferred": deferred,
                 "unclear": (sel or {}).get("unclear")}
    outputs = {"code": code, "e2e": e2e}
    outputs.update({g: "true" if run[g] else "false" for g in GROUPS})
    outputs["selection"] = json.dumps(selection, sort_keys=True, separators=(",", ":"))
    summary = [f"Job selection: {mode} ({reason})", "", "| output | answer |", "| --- | --- |"]
    summary += [f"| {k} | {outputs[k]} |" for k in ["code", "e2e", *GROUPS]]
    if deferred:
        jobs = load_policy()["groups"]
        summary += ["", "Device tests left to the merge queue:", ""]
        summary += [f"- {g}: " + ", ".join(f"`{j}`" for j in jobs[g]) for g in deferred]
        summary += ["", "This pull request reaches these platforms only through shared Dart code. "
                    "The merge queue runs these jobs before the merge. To run them here, add the "
                    f"`{DEVICE_LABEL}` label."]
    return outputs, summary


# --------------------------------------------------------------------------
# The merge queue's range


def merge_group_base(repo, main, head):
    """The base a merge_group run diffs from: the merge base of `main` (the
    queue's base branch, fetched at run time) and the group's head.

    merge_group.base_sha is the parent of the group's head commit. With
    stacked queue entries that parent is the previous entry's head, not
    main, and under HEADGREEN the head entry's run is the only one that
    gates the entries under it. Diffing from main covers every entry main
    does not have yet; an entry that already landed was gated by its own
    run. Raises Unclear when there is no such range, which runs everything."""
    main_c, head_c = repo.commit(main), repo.commit(head)
    base = repo.git("merge-base", main_c, head_c).decode().strip()
    if not re.fullmatch(r"[0-9a-f]{40}", base):
        raise Unclear(f"no merge base for {main} and {head}")
    if base == head_c:
        raise Unclear(f"{main} already contains {head}: empty range")
    return base


# --------------------------------------------------------------------------
# Main pushes the merge queue already tested


def api_get(url, token):
    req = urllib.request.Request(url, headers={
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def queue_tested(sha, repo_slug, token, api="https://api.github.com", get=api_get):
    """{"tested": bool, ...}: true only for a merge_group run of tests.yaml on
    exactly `sha` that concluded success, whose `ci-gate` job succeeded and
    whose every other job succeeded or skipped. The queue selects groups too,
    and ci-gate is what checked that each skip was allowed. Any error or
    doubt answers false, which runs everything."""
    try:
        if not re.fullmatch(r"[0-9a-f]{40}", sha or ""):
            return {"tested": False, "reason": f"not a commit sha: {sha!r}"}
        if not token:
            return {"tested": False, "reason": "no token"}
        runs = get(f"{api}/repos/{repo_slug}/actions/workflows/tests.yaml/runs"
                   f"?event=merge_group&head_sha={sha}&status=success&per_page=20", token)
        for run in runs.get("workflow_runs", []):
            if run.get("head_sha") != sha or run.get("event") != "merge_group" or \
                    run.get("conclusion") != "success" or \
                    not str(run.get("path", "")).startswith(".github/workflows/tests.yaml"):
                continue
            jobs, page = [], 1
            while True:
                data = get(f"{api}/repos/{repo_slug}/actions/runs/{run['id']}/jobs"
                           f"?filter=latest&per_page=100&page={page}", token)
                batch = data.get("jobs", [])
                jobs += batch
                if len(jobs) >= data.get("total_count", 0) or not batch:
                    break
                page += 1
            if not jobs:
                continue
            gate = [j for j in jobs if j.get("name") == "ci-gate"]
            if len(gate) != 1 or gate[0].get("conclusion") != "success":
                continue
            if any(j.get("conclusion") not in ("success", "skipped") for j in jobs):
                continue
            return {"tested": True, "run_id": run["id"], "jobs": len(jobs),
                    "skipped": sum(1 for j in jobs if j.get("conclusion") == "skipped")}
        return {"tested": False, "reason": "no merge_group run passed with ci-gate green"}
    except Exception as e:  # noqa: BLE001 - any doubt runs everything
        return {"tested": False, "reason": f"{type(e).__name__}: {e}"}


def last_green_nightly(repo_slug, token, api="https://api.github.com", get=api_get, branch="main"):
    """{"sha": ..., "run_id": ...} of the newest scheduled tests.yaml run on
    `branch` that concluded success, or {"sha": None, "reason": ...}. The
    nightly diffs from it, so its escape log can name each failure that no
    change since the last green nightly would have selected. Unknown on any
    error or doubt, which leaves the nightly without a range."""
    try:
        if not token:
            return {"sha": None, "reason": "no token"}
        runs = get(f"{api}/repos/{repo_slug}/actions/workflows/tests.yaml/runs"
                   f"?event=schedule&branch={branch}&status=success&per_page=5", token)
        for run in runs.get("workflow_runs", []):
            if run.get("event") != "schedule" or run.get("conclusion") != "success" or \
                    run.get("head_branch") != branch or \
                    not str(run.get("path", "")).startswith(".github/workflows/tests.yaml") or \
                    not re.fullmatch(r"[0-9a-f]{40}", str(run.get("head_sha", ""))):
                continue
            return {"sha": run["head_sha"], "run_id": run["id"]}
        return {"sha": None, "reason": f"no green scheduled run on {branch}"}
    except Exception as e:  # noqa: BLE001 - unknown, never a wrong range
        return {"sha": None, "reason": f"{type(e).__name__}: {e}"}


# --------------------------------------------------------------------------
# The escape log


def escapes(needs, selection, policy, event, sha):
    """The escape log: on a full run, every failed heavy job whose group the
    selection (the merge queue's, not the narrower pull request one) would
    have skipped for this range."""
    would_run = selection.get("would_run")
    failed = []
    for job, data in sorted(needs.items()):
        group = job_group(policy, job)
        if group is None:
            continue
        result = data.get("result")
        if result in ("failure", "cancelled", "timed_out"):
            failed.append({"job": job, "group": group, "result": result,
                           "pr_selection_would_skip": None if would_run is None
                           else not would_run.get(group, True)})
    full = selection.get("mode") == "full"
    log = {
        "schema": 1,
        "event": event,
        "sha": sha,
        "mode": selection.get("mode"),
        "base": selection.get("base"),
        "head": selection.get("head"),
        "would_run": would_run,
        "failed_heavy_jobs": failed,
        # null when this run cannot say: not a full run, or no range to select on.
        "escapes": [f for f in failed if f["pr_selection_would_skip"] and f["result"] == "failure"]
        if full and would_run is not None else None,
    }
    return log


# --------------------------------------------------------------------------
# Completeness


def check(repo, rev, jobs, policy):
    """Problems (strings) with the selection's coverage at `rev`."""
    problems = []
    ctx = Context(repo, rev, rev, policy)
    ws = ctx.workspace
    counts = {}
    for path in sorted(repo.tree(rev)):
        try:
            groups, why = classify_path(ctx, path)
        except Exception as e:  # noqa: BLE001
            problems.append(f"{path} does not classify: {type(e).__name__}: {e}")
            continue
        counts[tuple(sorted(groups))] = counts.get(tuple(sorted(groups)), 0) + 1
    for name in sorted(set(PLATFORM_PACKAGES) - set(ws.members.values())):
        problems.append(f"PLATFORM_PACKAGES names {name}, which is not a workspace member")
    for d, name in sorted(ws.members.items()):
        if name not in ws.groups:
            problems.append(f"workspace member {d} has no entry in the package map")
    heavy = {j for js in policy["groups"].values() for j in js}
    known = heavy | set(policy["no_group"]) | set(SELECTION_JOBS)
    for job in sorted(jobs):
        if job not in known:
            problems.append(f"job {job} is in no group, no_group or the selection jobs")
    for job in sorted(known - set(jobs)):
        problems.append(f"the policy names job {job}, which tests.yaml lacks")
    for group, members in sorted(policy["groups"].items()):
        for job in members:
            spec = jobs.get(job) or {}
            selected = f"needs.changes.outputs.{group} == 'true'"
            # `x` and `x-queue` split the events between them: the merge queue
            # runs the twin, everything else the job itself.
            if job.endswith("-queue") and job.removesuffix("-queue") in members:
                selected = f"github.event_name == 'merge_group' && {selected}"
            elif f"{job}-queue" in members:
                selected = f"github.event_name != 'merge_group' && {selected}"
            want = f"${{{{ {selected} }}}}"
            if spec.get("if") != want:
                problems.append(f"{job}: if must be {want!r}, is {spec.get('if')!r}")
            needs = spec.get("needs")
            needs = [needs] if isinstance(needs, str) else list(needs or [])
            # The Apple jobs may also wait for the job that picks their runner.
            if group == "apple" and "apple-runner" in needs:
                needs.remove("apple-runner")
            if needs != ["changes"]:
                problems.append(f"{job}: needs must be exactly changes, is {spec.get('needs')!r}")
    # The harness split the package map relies on: only the macOS job runs the
    # integration_test/*_test.dart entrypoints.
    entry = re.compile(r"integration_test/[\w/]*_test\.dart")
    for job, spec in sorted(jobs.items()):
        if job != "macos" and entry.search(workflow_text(spec)):
            problems.append(f"{job} runs an integration_test/ entrypoint; job_select.py "
                            "treats those as macOS-only")
    files = repo.tree(rev)
    for wf in sorted(p for p in files if p.startswith(".github/workflows/") and p != WORKFLOW):
        users = workflow_users(ctx, posixpath.basename(wf), read_yaml(repo, rev, WORKFLOW))
        if wf.endswith("macos_integration.yaml") and users != {"apple"}:
            problems.append(f"{wf} should be used by the macos job only")
        if users and not wf.endswith("macos_integration.yaml"):
            text = workflow_text(read_yaml(repo, rev, wf))
            if entry.search(text):
                problems.append(f"{wf} runs an integration_test/ entrypoint for {sorted(users)}")
    # Helpers are looked up only in .github/ and tool/; nothing outside may use one.
    helpers = [p for p in files if p.startswith(("tool/", ".github/scripts/"))]
    outside = [p for p in files if not p.startswith(CORPUS_PREFIXES) and p not in CORPUS_FILES
               and not p.endswith(".md")
               and not p.startswith("docs/")
               and posixpath.splitext(p)[1] in (".sh", ".py", ".yaml", ".yml", ".ps1", ".json")]
    texts = repo.blobs([files[p] for p in outside])
    for h in helpers:
        pat = name_pattern(h)
        for p in outside:
            if pat.search(texts[files[p]].decode("utf-8", "replace")):
                problems.append(f"{p} uses {h}, outside the helper lookup (.github/, tool/)")
    return problems, counts, {name: sorted(g) for name, g in sorted(ws.groups.items())}


# --------------------------------------------------------------------------


def main(argv):
    usage = ("usage: job_select.py select <base> <head> | merge-group-base <main> <head> | decide | "
             "queue-tested <sha> | last-green-nightly | escapes | check [--report <file>]")
    if len(argv) < 2:
        print(usage, file=sys.stderr)
        return 2
    cmd = argv[1]
    if cmd == "select" and len(argv) == 4:
        result = select(Repo("."), argv[2], argv[3])
        for p in result["paths"]:
            print(f"{p['status']} {p['path']!r}: {','.join(p['groups']) or '-'} ({p['rule']})",
                  file=sys.stderr)
        if result["unclear"]:
            print(f"unclear, selecting everything: {result['unclear']}", file=sys.stderr)
        print(json.dumps(result, sort_keys=True))
        return 0
    if cmd == "merge-group-base" and len(argv) == 4:
        try:
            print(merge_group_base(Repo("."), argv[2], argv[3]))
        except Unclear as e:
            print(f"merge-group-base: {e}", file=sys.stderr)
            return 1
        return 0
    if cmd == "decide" and len(argv) == 2:
        try:
            outputs, summary = decide(os.environ)
        except ValueError as e:
            print(f"::error::changes: {e}")
            return 1
        for k, v in outputs.items():
            print(f"{k}={v}")
        summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary_file:
            with open(summary_file, "a", encoding="utf-8") as f:
                f.write("\n".join(summary) + "\n")
        print("\n".join(summary), file=sys.stderr)
        return 0
    if cmd == "queue-tested" and len(argv) == 3:
        result = queue_tested(argv[2], os.environ.get("GITHUB_REPOSITORY", ""),
                              os.environ.get("GH_TOKEN", ""),
                              os.environ.get("GITHUB_API_URL", "https://api.github.com"))
        print(json.dumps(result, sort_keys=True))
        return 0
    if cmd == "last-green-nightly" and len(argv) == 2:
        result = last_green_nightly(os.environ.get("GITHUB_REPOSITORY", ""), os.environ.get("GH_TOKEN", ""),
                                    os.environ.get("GITHUB_API_URL", "https://api.github.com"))
        print(json.dumps(result, sort_keys=True))
        return 0
    if cmd == "escapes" and len(argv) == 2:
        needs = json.loads(os.environ["NEEDS"])
        selection = json.loads(os.environ["SELECTION"])
        if not isinstance(needs, dict) or not isinstance(selection, dict):
            print("::error::escapes: NEEDS and SELECTION must be JSON objects")
            return 1
        log = escapes(needs, selection, load_policy(), os.environ.get("EVENT", ""),
                      os.environ.get("SHA", ""))
        out = os.environ.get("ESCAPE_LOG", "job-selection-escapes.json")
        with open(out, "w", encoding="utf-8") as f:
            json.dump(log, f, indent=2, sort_keys=True)
            f.write("\n")
        print(json.dumps(log, sort_keys=True))
        for e in log["escapes"] or []:
            print(f"::warning::selection escape: {e['job']} failed on a full run, and the merge "
                  f"queue's selection would have skipped the {e['group']} group for this range")
        return 0
    if cmd == "check" and len(argv) in (2, 4) and (len(argv) == 2 or argv[2] == "--report"):
        policy = load_policy()
        repo = Repo(".")
        jobs = (read_yaml(repo, "HEAD", WORKFLOW) or {}).get("jobs") or {}
        problems, counts, groups = check(repo, "HEAD", jobs, policy)
        report = json.dumps({"problems": problems, "paths_per_group_set":
                             {",".join(k) or "-": v for k, v in sorted(counts.items())},
                             "member_groups": groups}, indent=2, sort_keys=True)
        if len(argv) == 4:
            with open(argv[3], "w", encoding="utf-8") as f:
                f.write(report + "\n")
        else:
            print(report)
        for p in problems:
            print(f"::error::job selection: {p}")
        if not problems:
            print(f"job selection: {sum(counts.values())} tracked files classify; "
                  f"{len(groups)} workspace members and every heavy job have a group")
        return 1 if problems else 0
    print(usage, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
