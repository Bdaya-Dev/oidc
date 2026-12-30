#!/usr/bin/env python3
"""Redacts and then guards against OIDC_CONFORMANCE_TOKEN in files about to be
uploaded as CI artifacts.

Artifacts are readable by anyone who can read the repository, and runner log
masking does not apply to them. The conformance token reaches log files in
three ways: verbatim in a `--dart-define=OIDC_CONFORMANCE_TOKEN=<value>`
argument, base64-encoded inside Gradle's `-Pdart-defines=<b64>,<b64>` (each
entry is base64 of `NAME=VALUE`), and echoed by whatever prints the command.

Usage:
  scrub_artifacts.py [--check-only] [--allow-empty] PATH...

A path list that matches no file fails unless --allow-empty is given (for steps
whose upload tolerates missing files).

PATH may be a file, a directory (walked recursively, hidden files included) or
a glob. The token is read from the OIDC_CONFORMANCE_TOKEN environment variable
and is NEVER printed; output is counts and file names only.

Redaction (rewrites files in place; gzip data is decompressed and recompressed;
zip files and embedded blobs are checked but not rewritten):
  * `-Pdart-defines=<anything>`                  -> `-Pdart-defines=[REDACTED]`
  * `OIDC_CONFORMANCE_TOKEN=<value>`             -> `OIDC_CONFORMANCE_TOKEN=[REDACTED]`
  * base64 of `OIDC_CONFORMANCE_TOKEN=` (any alignment) and what follows it
  * the raw token and every base64 / url-safe base64 / percent-encoded form

Guard (always runs, exit 1 on any finding):
  * the raw token, or any of its encodings, is still present;
  * the literal `OIDC_CONFORMANCE_TOKEN=` is followed by anything other than
    the mask;
  * the base64 of `OIDC_CONFORMANCE_TOKEN=` is present.
Links: in text files (LINK_SUFFIXES, gzipped or not) the query and fragment of
every link are masked when they hold a parameter, and so are sign-in
parameters outside a link (code, state, the tokens), JWTs and Bearer values.
The guard fails on any that are left. Zip files and HTML reports are not
covered by this.

The guard looks inside gzip data, zip entries (also nested) and long base64
blobs in text files, up to MAX_DEPTH levels. A blob it cannot redact (a zip
embedded in an HTML report) fails the guard instead, and so does anything it
cannot read: a corrupt, encrypted or unsupported archive ("unreadable-archive")
or containers still nested below MAX_DEPTH ("depth-limit-exceeded").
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
import zlib

NAME = b"OIDC_CONFORMANCE_TOKEN"
MASK = b"[REDACTED]"
B64_CHARS = rb"[A-Za-z0-9+/_\-]"

# Text files whose links and sign-in parameters are masked. Not HTML or zip
# reports: rewriting their scripts and embedded blobs would break them.
LINK_SUFFIXES = (".log", ".txt", ".json", ".jsonl", ".xml", ".after-reset")

_KEPT = rb"(?!\[REDACTED\])"
_PARAMS = (
    rb"(?:code|state|nonce|session_state|sid|token|assertion|client_assertion|"
    rb"id_token|id_token_hint|access_token|refresh_token|logout_token|"
    rb"client_secret|code_verifier|code_challenge)"
)
_SECRET_NAMES = (
    rb"(?:access_token|refresh_token|id_token|id_token_hint|logout_token|"
    rb"client_secret|code_verifier)"
)
# Each pattern keeps group 1 and masks the rest of the match.
LINK_PATTERNS = [
    # scheme:/path?query or #fragment, also a custom redirect scheme.
    re.compile(
        rb"(?<![A-Za-z0-9+.\-])"
        rb"([A-Za-z][A-Za-z0-9+.\-]*:/{1,3}[^\s\"'<>?#\\]*[?#])" + _KEPT
        + rb"[^\s\"'<>\\]*=[^\s\"'<>\\]*"
    ),
    # A parameter after a separator: a relative link, a form body, or a link
    # written with JSON escapes.
    re.compile(
        rb"((?:[?&#]|\\u0026)" + _PARAMS + rb"(?:=|\\u003[dD]))" + _KEPT
        + rb"[^&#\s\"'<>\\]+"
    ),
    # The same inside a percent-encoded link.
    re.compile(
        rb"((?:%3[Ff]|%26|%23)" + _PARAMS + rb"%3[Dd])" + _KEPT
        + rb"(?:(?!%26|%23)[^&#\s\"'<>\\])+"
    ),
    # The first parameter of a form body, which no separator precedes.
    re.compile(rb"(\b(?:code|state)=)" + _KEPT + rb"[^&\s\"'<>\\]+(?=&)"),
    # A sign-in parameter that no separator precedes and no `&` follows, such as
    # the last word of a log line. The value must look opaque (12 characters or
    # more, with a digit or a capital), so that a diagnostic like
    # `state=running-active` stays.
    re.compile(
        rb"(\b(?:code|state|nonce|session_state|sid|token|assertion|"
        rb"client_assertion|code_challenge)(?:=|\\u003[dD]))" + _KEPT
        + rb"(?=[a-z._~+/%\-]*[A-Z0-9])[A-Za-z0-9._~+/%\-]{12,}=*"
    ),
    # A token or secret by name, as JSON, a map or an assignment.
    re.compile(
        rb"(\b" + _SECRET_NAMES + rb"[\"']?[ \t]*[=:][ \t]*[\"']?)" + _KEPT
        + rb"[A-Za-z0-9._~+/\-]{8,}=*"
    ),
    re.compile(rb"(\bBearer[ \t]+)" + _KEPT + rb"[A-Za-z0-9._~+/\-]{16,}=*"),
    # A JWT anywhere.
    re.compile(
        rb"()eyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*"
    ),
]


def has_links(path: str) -> bool:
    name = path.lower()
    if name.endswith(".gz"):
        name = name[:-3]
    return name.endswith(LINK_SUFFIXES)


def redact_links(data: bytes) -> bytes:
    for pattern in LINK_PATTERNS:
        data = pattern.sub(lambda m: m.group(1) + MASK, data)
    return data


def links_left(data: bytes) -> int:
    return sum(len(p.findall(data)) for p in LINK_PATTERNS)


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
    text = token.decode("utf-8", "ignore")
    quoted = urllib.parse.quote(text, safe="").encode()
    if quoted != token:
        needles.append(quoted)
        needles.append(re.sub(rb"%[0-9A-F]{2}", lambda m: m.group().lower(), quoted))
    if b"/" in token:
        needles.append(token.replace(b"/", bytes([92, 47])))  # JSON-escaped slash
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


GZIP_MAGIC = bytes([0x1F, 0x8B])
ZIP_MAGIC = b"PK" + bytes([3, 4])
MAX_DEPTH = 5
# Findings that mean "could not look", not "found a secret".
UNSCANNABLE = {"unreadable-archive", "depth-limit-exceeded"}
# A long run of base64 inside a text file (e.g. Playwright's HTML report embeds
# `data:application/zip;base64,...`). Decoded and scanned like any other file.
B64_BLOB = re.compile(rb"[A-Za-z0-9+/]{120,}={0,2}")


def children_of(data: bytes, found: dict[str, int]) -> list[bytes]:
    """Payloads hidden inside `data`: gzip, zip entries and base64 blobs.

    A gzip or zip that cannot be read is recorded in `found` as
    "unreadable-archive" instead of being skipped: a scanner that ignores what
    it cannot open lets a token through inside a corrupt, encrypted or
    unsupported archive.
    """
    out: list[bytes] = []
    if data.startswith(GZIP_MAGIC):
        try:
            out.append(gzip.decompress(data))
        except (OSError, EOFError, zlib.error):
            found["unreadable-archive"] = found.get("unreadable-archive", 0) + 1
    if data.startswith(ZIP_MAGIC):
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                out.extend(z.read(i) for i in z.infolist())
        except (zipfile.BadZipFile, NotImplementedError, RuntimeError, zlib.error, EOFError):
            found["unreadable-archive"] = found.get("unreadable-archive", 0) + 1
    if bytes([0]) not in data[:4096]:  # looks like text: look for embedded base64
        for m in B64_BLOB.finditer(data):
            blob = m.group()
            try:
                decoded = base64.b64decode(blob + b"=" * (-len(blob) % 4))
            except ValueError:
                continue
            if len(decoded) >= 64:
                out.append(decoded)
    return out


def scan_data(data: bytes, needles: list[bytes], depth: int = 0) -> dict[str, int]:
    found = findings_in(data, needles)
    children = children_of(data, found)
    if depth >= MAX_DEPTH:
        # Containers still nested below the depth cap are unscanned: fail
        # instead of passing what was not looked at.
        if children:
            found["depth-limit-exceeded"] = found.get("depth-limit-exceeded", 0) + len(children)
        return found
    for child in children:
        for k, v in scan_data(child, needles, depth + 1).items():
            found[k] = found.get(k, 0) + v
    return found


def scan_file(path: str, needles: list[bytes]) -> dict[str, int]:
    raw = read(path)
    found = scan_data(raw, needles)
    if has_links(path):
        if raw.startswith(GZIP_MAGIC):
            try:
                raw = gzip.decompress(raw)
            except (OSError, EOFError, zlib.error):
                return found  # already reported as unreadable
        n = links_left(raw)
        if n:
            found["link-or-sign-in-parameter"] = n
    return found


def redact_file(path: str, needles: list[bytes]) -> bool:
    def redact(data: bytes) -> bytes:
        data = redact_bytes(data, needles)
        return redact_links(data) if has_links(path) else data

    raw = read(path)
    if raw.startswith(ZIP_MAGIC):
        return False
    if raw.startswith(GZIP_MAGIC):
        try:
            inner = gzip.decompress(raw)
        except (OSError, EOFError):
            return False
        new_inner = redact(inner)
        if new_inner == inner:
            return False
        with open(path, "wb") as f:
            f.write(gzip.compress(new_inner, 9))
        return True
    new = redact(raw)
    if new == raw:
        return False
    with open(path, "wb") as f:
        f.write(new)
    return True


def main(argv: list[str]) -> int:
    check_only = "--check-only" in argv
    allow_empty = "--allow-empty" in argv
    paths = [a for a in argv if a not in ("--check-only", "--allow-empty")]
    if not paths:
        print("usage: scrub_artifacts.py [--check-only] [--allow-empty] PATH...", file=sys.stderr)
        return 2
    token = os.environ.get("OIDC_CONFORMANCE_TOKEN", "").encode()
    needles = token_needles(token) if token else []
    if not token:
        print("scrub: OIDC_CONFORMANCE_TOKEN not set; only name-based checks apply")

    files = expand(paths)
    if not files and not allow_empty:
        # Fail closed: a path list that matches nothing usually means the file
        # moved, and the upload next to it would then ship what was never
        # scrubbed. Steps whose upload tolerates missing files pass --allow-empty.
        print(f"::error::scrub: no files matched {paths}")
        return 1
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
            secret = {k: v for k, v in found.items() if k not in UNSCANNABLE}
            if secret:
                print(f"::error::scrub: {f} still contains secret material: {secret}")
            unscannable = {k: v for k, v in found.items() if k in UNSCANNABLE}
            if unscannable:
                print(f"::error::scrub: {f} could not be fully scanned: {unscannable}")
    print(f"scrub: scanned {len(files)} file(s), redacted {redacted}, "
          f"{bad} with findings, token checked: {'yes' if token else 'no'}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
