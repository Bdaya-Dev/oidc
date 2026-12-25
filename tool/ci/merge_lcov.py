#!/usr/bin/env python3
"""Merges lcov files into one with a single block per source path, for the
final-coverage artifact: the per-flag files name the same sources.

Usage: merge_lcov.py OUT FILE...

Line, function and branch hits are summed and the found/hit totals recomputed.
A record it does not know, or a malformed one, exits 1 and writes nothing.
"""

import sys


class Source:
    def __init__(self):
        self.lines = {}      # line -> hits
        self.checksums = {}  # line -> checksum, when the producer writes one
        self.starts = {}     # function -> FN value before the name
        self.calls = {}      # function -> hits
        self.branches = {}   # (line, block, branch) -> hits, None for "-"

    def add(self, key, value):
        if key == "DA":
            line, hits, *checksum = value.split(",", 2)
            self.lines[int(line)] = self.lines.get(int(line), 0) + int(hits)
            if checksum:
                self.checksums[int(line)] = checksum[0]
        elif key == "FN":
            start, name = value.split(",", 1)
            # FN:<line>[,<end line>],<name>
            end, sep, rest = name.partition(",")
            if sep and end.isdigit():
                start, name = f"{start},{end}", rest
            self.starts.setdefault(name, start)
        elif key == "FNDA":
            hits, name = value.split(",", 1)
            self.calls[name] = self.calls.get(name, 0) + int(hits)
        elif key == "BRDA":
            line, rest = value.split(",", 1)
            rest, taken = rest.rsplit(",", 1)
            block, branch = rest.split(",", 1)
            at = (int(line), block, branch)
            old = self.branches.get(at)
            self.branches[at] = old if taken == "-" else (old or 0) + int(taken)
        # Totals are recomputed.
        elif key not in ("LF", "LH", "FNF", "FNH", "BRF", "BRH"):
            raise ValueError(f"unknown record {key}")

    def records(self):
        if self.starts or self.calls:
            for name, start in self.starts.items():
                yield f"FN:{start},{name}"
            for name, hits in self.calls.items():
                yield f"FNDA:{hits},{name}"
            yield f"FNF:{len(self.starts)}"
            yield f"FNH:{sum(h > 0 for h in self.calls.values())}"
        for line, hits in sorted(self.lines.items()):
            checksum = f",{self.checksums[line]}" if line in self.checksums else ""
            yield f"DA:{line},{hits}{checksum}"
        yield f"LF:{len(self.lines)}"
        yield f"LH:{sum(h > 0 for h in self.lines.values())}"
        if self.branches:
            # Block and branch are usually numbers: order them as numbers.
            order = lambda at: (at[0], len(at[1]), at[1], len(at[2]), at[2])  # noqa: E731
            for at in sorted(self.branches, key=order):
                hits = self.branches[at]
                yield f"BRDA:{at[0]},{at[1]},{at[2]},{'-' if hits is None else hits}"
            yield f"BRF:{len(self.branches)}"
            yield f"BRH:{sum(bool(h) for h in self.branches.values())}"


def read(lines, sources):
    """Adds one file's blocks to `sources`; returns how many it held."""
    current, blocks = None, 0
    for number, line in enumerate(lines, 1):
        line = line.rstrip("\r\n")
        if not line or line.startswith("TN:"):
            continue
        key, _, value = line.partition(":")
        try:
            if key == "SF" and current is None:
                current = sources.setdefault(value, Source())
            elif line == "end_of_record" and current is not None:
                current, blocks = None, blocks + 1
            elif current is not None and key != "SF":
                current.add(key, value)
            else:
                raise ValueError("out of place")
        except ValueError as e:
            raise ValueError(f"line {number}: {line}: {e}") from None
    if current is not None:
        raise ValueError("the last block has no end_of_record")
    return blocks


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    out, files = argv[0], argv[1:]
    sources, blocks = {}, 0
    for path in files:
        try:
            with open(path, encoding="utf-8") as f:
                blocks += read(f, sources)
        except (OSError, ValueError) as e:
            print(f"::error::merge_lcov: {path}: {e}")
            return 1
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        for name in sorted(sources):
            f.write("".join(f"{r}\n" for r in [f"SF:{name}", *sources[name].records(), "end_of_record"]))
    print(f"merge_lcov: {blocks} block(s) from {len(files)} file(s) -> {len(sources)} source(s) in {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
