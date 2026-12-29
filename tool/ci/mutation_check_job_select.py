"""Proves the job selection fixture is load-bearing.

Breaks tool/ci/job_select.py on purpose, one rule at a time: drops a rule,
narrows it, or swaps where it points, for every path rule and every edge the
package map prunes. Each mutant runs the fixture in tool/ci/test_job_select.py
(the 40 replayed pull requests and the adversarial cases) and must answer at
least one case wrong. A mutant that gets every case right means a rule the
fixture does not pin down.

Run: python3 tool/ci/mutation_check_job_select.py [--report <file.json>]
Exit 0 when every mutant is killed, 1 otherwise. The report lists each mutant
and the cases it got wrong.

The rules that narrow a pull request are broken the same way, against the
pull request cases (`pr_groups`).
"""

import json
import os
import sys
import time
import types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import job_select  # noqa: E402
import test_job_select  # noqa: E402

# (label, exact text in job_select.py, replacement)
MUTANTS = [
    # Platform -> group map (the pruned edges point somewhere else).
    ("android maps to web", '    "android": "android",\n    "ios"', '    "android": "web",\n    "ios"'),
    ("ios maps to android", '    "ios": "apple",', '    "ios": "android",'),
    ("macos maps to linux", '    "macos": "apple",', '    "macos": "linux",'),
    ("darwin sources map to android", '    "darwin": "apple",', '    "darwin": "android",'),
    ("linux and windows swapped", '    "linux": "linux",\n    "windows": "windows",',
     '    "linux": "windows",\n    "windows": "linux",'),
    ("web maps to android", '    "web": "web",\n}', '    "web": "android",\n}'),
    # The package map.
    ("federated implementations are not pruned",
     "                    todo.append((dep, frozenset(label & narrow)))",
     "                    todo.append((dep, label))"),
    ("a member importing an implementation still prunes it",
     "                if dep in lib_refs[name]:", "                if False:"),
    ("packages the non-macOS harness imports are not seeded",
     "        todo += [(name, ALL) for name in sorted(nonmac_refs) if name in self.pubspecs]",
     "        pass"),
    ("packages the macOS harness imports are not seeded",
     '        todo += [(name, frozenset({"apple"})) for name in sorted(mac_refs) if name in self.pubspecs]',
     "        pass"),
    ("no package is a federated implementation",
     '        if not isinstance(plugin, dict) or not plugin.get("implements"):\n            return None',
     "        if True:\n            return None"),
    ("the example's dev dependencies are not followed",
     '(["dev_dependencies"] if name == self.root else [])', "[]"),
    ("the harness closure does not follow relative imports",
     "                    if target in self._dart and target not in seen:\n                        todo.append(target)",
     "                    if target in self._dart and target not in seen:\n                        pass"),
    ("patrol_test is not a non-macOS entrypoint", 'nonmac = self._closure(under("lib", "patrol_test"))',
     'nonmac = self._closure(under("lib"))'),
    ("conditional imports are ignored", " + [m[1] for m in CONFIGURED.findall(text)]", ""),
    ("package references are ignored", "    packages = set(PACKAGE_REF.findall(text))", "    packages = set()"),
    # Layer rules in a member.
    ("a member's test/ selects its groups",
     '    if top == "test":\n        return NONE, f"{name} unit tests"',
     '    if top == "test":\n        return groups, f"{name} unit tests"'),
    ("a member's testing/windows/ is not known", '    if rel.startswith("testing/windows/"):', "    if False:"),
    ("example unit tests select everything", 'return NONE, "example unit tests"',
     'return ALL, "example unit tests"'),
    ("example platform runners select everything",
     "            return frozenset({PLATFORM_GROUP[top]}), f\"the example's {top} runner\"",
     "            return ALL, f\"the example's {top} runner\""),
    ("example files the harness imports are not special",
     "        if path in ws.nonmac[0] or path in ws.mac[0]:", "        if False:"),
    ("native sources select everything", "    if top in PLATFORM_GROUP:\n        return groups &",
     "    if False:\n        return groups &"),
    ("native sources select the member's groups",
     "        return groups & {PLATFORM_GROUP[top]}, f\"{name} {top} native sources\"",
     "        return groups, f\"{name} {top} native sources\""),
    ("a member's lib selects everything",
     '        return groups, f"{name} lib, compiled into "', '        return ALL, f"{name} lib, compiled into "'),
    ("a member's lib selects nothing",
     '        return groups, f"{name} lib, compiled into "', '        return NONE, f"{name} lib, compiled into "'),
    ("a member no E2E job builds selects everything",
     '        return NONE, f"{name} is not built by any E2E job"',
     '        return ALL, f"{name} is not built by any E2E job"'),
    ("unit-only member files select everything",
     '        return NONE, f"{name} {rel}, read only by analyze or unit tests"',
     '        return ALL, f"{name} {rel}, read only by analyze or unit tests"'),
    ("an unrecognised member file selects nothing",
     '    return ALL, f"{name}: no rule for {rel}"', '    return NONE, f"{name}: no rule for {rel}"'),
    ("a path outside every member selects nothing",
     '        return ALL, "not in a workspace member"', '        return NONE, "not in a workspace member"'),
    # Path rules.
    ("pubspecs and lockfiles are not special", "    if base in RESOLUTION_FILES:", "    if False:"),
    ("lockfiles are not special", '"pubspec.yaml", "pubspec.lock", "pubspec_overrides.yaml"',
     '"pubspec.yaml", "pubspec_overrides.yaml"'),
    ("pubspec_overrides.yaml is not special", '"pubspec.yaml", "pubspec.lock", "pubspec_overrides.yaml"',
     '"pubspec.yaml", "pubspec.lock"'),
    ("docs/ is not docs", '    if path.endswith(".md") or path.startswith("docs/"):\n        return NONE, "docs"',
     '    if path.endswith(".md"):\n        return NONE, "docs"'),
    ("Markdown is not docs", '    if path.endswith(".md") or path.startswith("docs/"):\n        return NONE, "docs"',
     '    if path.startswith("docs/"):\n        return NONE, "docs"'),
    ("an unrecognised path selects nothing", '    return ALL, "no rule recognises this path"',
     '    return NONE, "no rule recognises this path"'),
    ("codecov.yml is unrecognised", '    "codecov.yml": "the Codecov service",\n', ""),
    # tests.yaml.
    ("top-level keys are not compared", '        if key != "jobs" and a.get(key) != b.get(key):',
     "        if False:"),
    ("the changes and ci-gate jobs are not special",
     "        if job in SELECTION_JOBS:\n            return ALL", "        if False:\n            return ALL"),
    ("a job the policy does not know selects nothing",
     '            return ALL, f"tests.yaml: job `{job}` is in no group of the policy"',
     '            return NONE, f"tests.yaml: job `{job}` is in no group of the policy"'),
    ("a changed heavy job selects nothing", "            groups.add(group)", "            pass"),
    ("a comment-only tests.yaml change selects everything",
     '        return NONE, "tests.yaml: no job changed (comments or formatting)"',
     '        return ALL, "tests.yaml: no job changed (comments or formatting)"'),
    # Workflows, actions and helpers.
    ("a composite action selects nothing", '        return ALL, "a composite action"',
     '        return NONE, "a composite action"'),
    ("a reusable workflow selects nothing", "        groups = workflow_users(ctx, base, tests)\n",
     "        groups = NONE\n"),
    ("an unreferenced helper selects nothing", '        result = (ALL, "a helper nothing references")',
     '        result = (NONE, "a helper nothing references")'),
    ("a helper a composite action uses is not special",
     '            groups |= ALL\n            why.append(f"used by the composite action {other}")',
     '            why.append(f"used by the composite action {other}")'),
    ("a helper's job users are dropped", "            groups |= g\n            why.append(w)",
     "            why.append(w)"),
    ("a helper used by another helper selects nothing",
     "            g, _ = classify_helper(ctx, other, visiting + (path,))",
     "            g = NONE"),
    ("a helper used by the selection jobs selects only their group",
     '        return ALL, f"used by the `{job_id}` job"', '        return NONE, f"used by the `{job_id}` job"'),
    ("helpers are not found by their directory", "        pats.append(dir_pattern(d))\n", "        pass\n"),
    ("the top level of tests.yaml is not special",
     '        groups |= ALL\n        why.append("used at the top level of tests.yaml")',
     '        why.append("used at the top level of tests.yaml")'),
    ("a helper used by a unit job selects everything",
     '        return NONE, f"used by `{job_id}` only"', '        return ALL, f"used by `{job_id}` only"'),
    # git and the fail-safe answers.
    ("renames are detected", '"--name-status", "-z", "--no-renames"', '"--name-status", "-z"'),
    ("paths are newline-separated", '"--name-status", "-z", "--no-renames"', '"--name-status", "--no-renames"'),
    ("an empty diff selects nothing", '            raise Unclear("empty diff")', "            pass"),
    ("an error selects nothing", '        out["groups"] = {g: True for g in GROUPS}\n        out["unclear"]',
     '        out["groups"] = {g: False for g in GROUPS}\n        out["unclear"]'),
]


# The narrowing a pull request gets on top (judged on `pr_groups`).
PR_MUTANTS = [
    ("a pull request runs what the queue runs",
     "        return groups & own\n    return groups", "        return groups\n    return groups"),
    ("federated platforms do not count on a pull request",
     "    own = ws.platform_groups(name) or PLATFORM_PACKAGES.get(name, NONE)",
     "    own = PLATFORM_PACKAGES.get(name, NONE)"),
    ("PLATFORM_PACKAGES is ignored",
     "    own = ws.platform_groups(name) or PLATFORM_PACKAGES.get(name, NONE)",
     "    own = ws.platform_groups(name) or NONE"),
    ("a platform package's pubspec is not narrowed", ' or (rel == "pubspec.yaml" and own)', ""),
    ("a shared pubspec runs nothing on a pull request", '(rel == "pubspec.yaml" and own)',
     'rel == "pubspec.yaml"'),
    ("every member file is narrowed", '    if rel.startswith("lib/") or (rel == "pubspec.yaml" and own):',
     "    if True:"),
    ("an error runs nothing on a pull request",
     '        out["pr_groups"] = {g: True for g in GROUPS}\n        out["groups"]',
     '        out["pr_groups"] = {g: False for g in GROUPS}\n        out["groups"]'),
]


def load_mutant(source, label):
    module = types.ModuleType("job_select_mutant")
    module.__file__ = job_select.__file__
    exec(compile(source, f"job_select.py [{label}]", "exec"), module.__dict__)
    # Share the git and YAML memo with the real module: both key on the
    # exact command and blob, so a mutant that changes a git call still runs it.
    module._GIT_MEMO = job_select._GIT_MEMO
    module._YAML_CACHE = job_select._YAML_CACHE
    return module


def main(argv):
    report_path = None
    if len(argv) == 3 and argv[1] == "--report":
        report_path = argv[2]
    elif len(argv) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    with open(job_select.__file__, encoding="utf-8") as f:
        source = f.read()
    scratch = test_job_select.Scratch()
    report = {"mutants": [], "baseline_wrong": None}
    try:
        cases = test_job_select.replayed_cases()
        adversarial = test_job_select.adversarial_cases(scratch)
        all_cases = [(f"replayed {c[0]}",) + c[1:] for c in cases] + \
                    [(f"adversarial {c[0]}",) + c[1:] for c in adversarial]
        pr_cases = test_job_select.pr_cases(scratch)

        def judge(module, mutant_of_pr):
            if mutant_of_pr:
                return test_job_select.run_fixture(module, pr_cases, scratch.env, key="pr_groups")
            return test_job_select.run_fixture(module, all_cases, scratch.env)

        base = judge(job_select, False) + judge(job_select, True)
        report["baseline_wrong"] = base
        report["cases"] = len(all_cases) + len(pr_cases)
        if base:
            print(f"FAIL: the unmutated job_select.py gets {len(base)} case(s) wrong: {base[:3]}")
            return 1
        survivors = []
        mutants = [(m, False) for m in MUTANTS] + [(m, True) for m in PR_MUTANTS]
        for (label, old, new), of_pr in mutants:
            count = source.count(old)
            if count != 1:
                print(f"FAIL: mutant '{label}': expected the text once, found it {count} times")
                survivors.append(label)
                report["mutants"].append({"label": label, "killed": False, "error": f"text found {count} times"})
                continue
            start = time.time()
            module = load_mutant(source.replace(old, new), label)
            wrong = judge(module, of_pr)
            killed = bool(wrong)
            report["mutants"].append({"label": label, "killed": killed, "wrong_cases": len(wrong),
                                      "first_wrong": wrong[:3], "seconds": round(time.time() - start, 2)})
            print(f"{'killed' if killed else 'SURVIVED'}: {label} ({len(wrong)} case(s) wrong)")
            if not killed:
                survivors.append(label)
        report["survivors"] = survivors
        print(f"{len(mutants) - len(survivors)}/{len(mutants)} mutants killed by {report['cases']} cases")
        return 1 if survivors else 0
    finally:
        scratch.cleanup()
        if report_path:
            with open(report_path, "w", encoding="utf-8") as f:
                json.dump(report, f, indent=2)
                f.write("\n")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
