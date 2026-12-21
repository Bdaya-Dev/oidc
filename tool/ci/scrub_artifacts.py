#!/usr/bin/env python3
"""Redacts and then guards against OIDC_CONFORMANCE_TOKEN in files about to be
uploaded as CI artifacts.

Artifacts are readable by anyone who can read the repository, and runner log
masking does not apply to them. The conformance token reaches log files in
three ways: verbatim in a `--dart-define=OIDC_CONFORMANCE_TOKEN=<value>`
argument, base64-encoded inside Gradle's `-Pdart-defines=<b64>,<b64>` (each
entry is base64 of `NAME=VALUE`), and echoed by whatever prints the command.

Usage:
  scrub_artifacts.py [--check-only] PATH...

PATH may be a file, a directory (walked recursively, hidden files included) or
a glob. The token is read from the OIDC_CONFORMANCE_TOKEN environment variable
and is NEVER printed; output is counts and file names only.

Redaction (rewrites files in place; .gz files are decompressed and recompressed;
.zip files are checked but not rewritten):
  * `-Pdart-defines=<anything>`                  -> `-Pdart-defines=[REDACTED]`
  * `OIDC_CONFORMANCE_TOKEN=<value>`             -> `OIDC_CONFORMANCE_TOKEN=[REDACTED]`
  * base64 of `OIDC_CONFORMANCE_TOKEN=` (any alignment) and what follows it
  * the raw token and every base64 / url-safe base64 / percent-encoded form

Guard (always runs, exit 1 on any finding):
  * the raw token, or any of its encodings, is still present;
  * the literal `OIDC_CONFORMANCE_TOKEN=` is followed by anything other than
    the mask;
  * the base64 of `OIDC_CONFORMANCE_TOKEN=` is present.
"""

from __future__ import annotations

import base64
import glob
import gzip
import io
import os
import re
import sys
import urllib.parse
import zipfile

NAME = b"OIDC_CONFORMANCE_TOKEN"
MASK = b"[REDACTED]"
B64_CHARS = rb"[A-Za-z0-9+/_\-]"


def b64_stable_middles(data: bytes) -> list[bytes]:
    """Substrings of base64(data) that do not depend on the bytes around it.

    Base64 maps 3 bytes to 4 characters, so `data` can sit at three different
    alignments inside a longer encoded string. For each alignment, only the
    characters whose 6 bits come entirely from `data` are stable.
    """
    out: list[bytes] = []
    for k in range(3):
        enc = base64.b64encode(b"\0" * k + data).rstrip(b"=")
        start = -(-(8 * k) // 6)  # ceil(8k / 6)
        end = (8 * (k + len(data))) // 6
        middle = enc[start:end]
        if len(middle) >= 8:
            out.append(middle)
            out.append(middle.replace(b"+", b"-").replace(b"/", b"_"))
    return list(dict.fromkeys(out))


def token_needles(token: bytes) -> list[bytes]:
    needles = [token]
    for data in (token, NAME + b"=" + token):
        needles.extend(b64_stable_middles(data))
    quoted = urllib.parse.quote(token.decode("utf-8", "ignore"), safe="").encode()
    if quoted != token:
        needles.append(quoted)
    return [n for n in dict.fromkeys(needles) if n]


# The base64 forms of the variable NAME with its `=` (the value that follows is
# the secret). Any alignment.
NAME_B64 = b64_stable_middles(NAME + b"=")

LITERAL_BAD = re.compile(re.escape(NAME) + rb"=(?!\[REDACTED\])")
DEFINES = re.compile(rb"-Pdart-defines=[^\s'\"]*")
LITERAL_VALUE = re.compile(re.escape(NAME) + rb"=[^\s'\"\\]*")
NAME_B64_VALUE = re.compile(
    b"(?:" + b"|".join(re.escape(n) for n in NAME_B64) + b")" + B64_CHARS + b"*=*"
)


def redact_bytes(data: bytes, needles: list[bytes]) -> bytes:
    data = DEFINES.sub(b"-Pdart-defines=" + MASK, data)
    data = LITERAL_VALUE.sub(NAME + b"=" + MASK, data)
    data = NAME_B64_VALUE.sub(MASK, data)
    for needle in needles:
        data = data.replace(needle, MASK)
    return data


def findings_in(data: bytes, needles: list[bytes]) -> dict[str, int]:
    found: dict[str, int] = {}
    n = sum(data.count(needle) for needle in needles)
    if n:
        found["token-or-encoded-token"] = n
    n = len(LITERAL_BAD.findall(data))
    if n:
        found["name-followed-by-non-mask"] = n
    n = sum(data.count(b) for b in NAME_B64)
    if n:
        found["base64-of-name"] = n
    return found


def expand(paths: list[str]) -> list[str]:
    files: list[str] = []
    for raw in paths:
        matches = glob.glob(raw, recursive=True) or ([raw] if os.path.exists(raw) else [])
        for m in matches:
            if os.path.isdir(m):
                for root, _dirs, names in os.walk(m):
                    files.extend(os.path.join(root, n) for n in names)
            elif os.path.isfile(m):
                files.append(m)
    return sorted(dict.fromkeys(files))


def read(path: str) -> bytes:
    with open(path, "rb") as f:
        return f.read()


def scan_file(path: str, needles: list[bytes]) -> dict[str, int]:
    raw = read(path)
    found = findings_in(raw, needles)
    if path.endswith(".gz"):
        try:
            for k, v in findings_in(gzip.decompress(raw), needles).items():
                found[k] = found.get(k, 0) + v
        except (OSError, EOFError):
            pass
    if path.endswith(".zip") or raw[:2] == b"PK":
        try:
            with zipfile.ZipFile(io.BytesIO(raw)) as z:
                for info in z.infolist():
                    for k, v in findings_in(z.read(info), needles).items():
                        found[k] = found.get(k, 0) + v
        except (zipfile.BadZipFile, NotImplementedError, RuntimeError):
            pass
    return found


def redact_file(path: str, needles: list[bytes]) -> bool:
    raw = read(path)
    if path.endswith(".zip"):
        return False
    if path.endswith(".gz"):
        try:
            inner = gzip.decompress(raw)
        except (OSError, EOFError):
            return False
        new_inner = redact_bytes(inner, needles)
        if new_inner == inner:
            return False
        with open(path, "wb") as f:
            f.write(gzip.compress(new_inner, 9))
        return True
    new = redact_bytes(raw, needles)
    if new == raw:
        return False
    with open(path, "wb") as f:
        f.write(new)
    return True


def main(argv: list[str]) -> int:
    check_only = "--check-only" in argv
    paths = [a for a in argv if a != "--check-only"]
    if not paths:
        print("usage: scrub_artifacts.py [--check-only] PATH...", file=sys.stderr)
        return 2
    token = os.environ.get("OIDC_CONFORMANCE_TOKEN", "").encode()
    needles = token_needles(token) if token else []
    if not token:
        print("scrub: OIDC_CONFORMANCE_TOKEN not set; only name-based checks apply")

    files = expand(paths)
    redacted = 0
    if not check_only:
        for f in files:
            if redact_file(f, needles):
                redacted += 1
    bad = 0
    for f in files:
        found = scan_file(f, needles)
        if found:
            bad += 1
            print(f"::error::scrub: {f} still contains secret material: {found}")
    print(f"scrub: scanned {len(files)} file(s), redacted {redacted}, "
          f"{bad} with findings, token checked: {'yes' if token else 'no'}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
