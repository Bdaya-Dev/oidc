"""Proves test_scrub_artifacts.py is load-bearing.

Breaks scrub_artifacts.py on purpose, one behavior at a time, in a temporary
copy, and requires the test suite to go red for every mutant. A mutant that
leaves the suite green means a test that cannot fail (D3 in the #529 review).

Run: python3 tool/ci/mutation_check_scrub.py
"""

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

# (label, exact text in scrub_artifacts.py, replacement)
MUTANTS = [
    ("only one base64 alignment", "for k in range(3):", "for k in range(1):"),
    ("zip entries are not scanned",
     "    if data.startswith(ZIP_MAGIC):\n        try:\n            with zipfile",
     "    if False:\n        try:\n            with zipfile"),
    ("gzip data is not scanned",
     "    if data.startswith(GZIP_MAGIC):\n        try:\n            out.append",
     "    if False:\n        try:\n            out.append"),
    ("embedded base64 blobs are not decoded",
     "    if bytes([0]) not in data[:4096]:", "    if False:"),
    ("nested containers are not followed", "for k, v in scan_data(child, needles, depth + 1).items():", "for k, v in {}.items():"),
    ("blobs shorter than the real ones are skipped", "{120,}", "{100000,}"),
    ("lowercase percent-encoding is not searched",
     "        needles.append(re.sub(", "        pass  # needles.append(re.sub("),
    ("JSON-escaped slashes are not searched",
     "        needles.append(token.replace(b\"/\", bytes([92, 47])))",
     "        pass"),
    ("base64 of the variable name is not flagged",
     "n = sum(data.count(b) for b in NAME_B64)", "n = 0"),
    ("NAME=<non-mask> is not flagged",
     "n = len(LITERAL_BAD.findall(data))", "n = 0"),
    ("-Pdart-defines is not redacted",
     "data = DEFINES.sub(b\"-Pdart-defines=\" + MASK, data)", "pass"),
    ("the raw token is not replaced",
     "    for needle in needles:\n        data = data.replace(needle, MASK)",
     "    for needle in []:\n        data = data.replace(needle, MASK)"),
    ("a corrupt gzip is skipped, not reported",
     'except (OSError, EOFError, zlib.error):\n            found["unreadable-archive"] = found.get("unreadable-archive", 0) + 1',
     'except (OSError, EOFError, zlib.error):\n            pass'),
    ("a corrupt or unsupported zip is skipped, not reported",
     'zlib.error, EOFError):\n            found["unreadable-archive"] = found.get("unreadable-archive", 0) + 1',
     'zlib.error, EOFError):\n            pass'),
    ("containers below the depth cap are ignored",
     'found["depth-limit-exceeded"] = found.get("depth-limit-exceeded", 0) + len(children)',
     'pass'),
    ("the depth cap allows one level too many",
     "if depth >= MAX_DEPTH:", "if depth > MAX_DEPTH:"),
    ("the depth cap allows one level too few",
     "if depth >= MAX_DEPTH:", "if depth >= MAX_DEPTH - 1:"),
    ("a truncated gzip is not reported (EOFError dropped)",
     "except (OSError, EOFError, zlib.error):\n            found[",
     "except (OSError, zlib.error):\n            found["),
    ("a path list matching nothing passes",
     "if not files and not allow_empty:", "if False:"),
    ("--allow-empty is ignored",
     'allow_empty = "--allow-empty" in argv', "allow_empty = True"),
    ("unscannable findings are called secret material",
     "secret = {k: v for k, v in found.items() if k not in UNSCANNABLE}",
     "secret = dict(found)"),
    ("links keep their parameters",
     "        data = pattern.sub(lambda m: m.group(1) + MASK, data)", "        pass"),
    ("a link left behind is not flagged",
     "return sum(len(p.findall(data)) for p in LINK_PATTERNS)", "return 0"),
    ("gzipped text is not treated as text",
     "name = name[:-3]", "pass"),
    ("an earlier mask is masked again",
     '_KEPT = rb"(?!\\[REDACTED\\])"', '_KEPT = rb""'),
    ("Bearer values are kept",
     're.compile(rb"(\\bBearer', 're.compile(rb"(\\bNever'),
    ("JWTs are kept", 'rb"()eyJ', 'rb"()neverJ'),
    ("a form body's first parameter is kept",
     'rb"(\\b(?:code|state)=)"', 'rb"(\\b(?:never)=)"'),
    ("a trailing sign-in parameter is kept",
     'rb"(\\b(?:code|state|nonce|', 'rb"(\\b(?:never|'),
    ("gzip is not recompressed after redaction",
     "    if raw.startswith(GZIP_MAGIC):\n        try:\n            inner",
     "    if False:\n        try:\n            inner"),
]


def run_tests(workdir):
    return subprocess.run(
        [sys.executable, "-m", "unittest", "test_scrub_artifacts.py"],
        cwd=workdir, capture_output=True, text=True,
    ).returncode


def main():
    source = open(os.path.join(HERE, "scrub_artifacts.py"), encoding="utf-8").read()
    survivors = []
    with tempfile.TemporaryDirectory() as tmp:
        shutil.copy(os.path.join(HERE, "test_scrub_artifacts.py"), tmp)
        script = os.path.join(tmp, "scrub_artifacts.py")

        with open(script, "w", encoding="utf-8", newline="") as f:
            f.write(source)
        if run_tests(tmp) != 0:
            print("the unmutated suite is not green; fix that first")
            return 2

        for label, old, new in MUTANTS:
            if source.count(old) < 1:
                print(f"STALE   {label}: the text to mutate is gone")
                survivors.append(label)
                continue
            with open(script, "w", encoding="utf-8", newline="") as f:
                f.write(source.replace(old, new, 1))
            if run_tests(tmp) == 0:
                print(f"SURVIVED {label}")
                survivors.append(label)
            else:
                print(f"killed   {label}")
    if survivors:
        print(f"{len(survivors)} mutant(s) survived or went stale")
        return 1
    print(f"all {len(MUTANTS)} mutants killed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
