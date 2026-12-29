import json, os, sys
print("build | keyring password | sign-in stored in | rounds | lost at once | lost 2.5 s later | read after (ms, max)")
fixed_lost = 0
for build in ("unfixed", "fixed"):
    for keyring in ("without", "with"):
        with open(os.path.join(sys.argv[1], f"{build}-{keyring}.jsonl"), encoding="utf-8") as file:
            rows = [json.loads(line) for line in file]
        for timing in ("later second", "same second"):
            r = [row for row in rows if row["timing"] == timing]
            soon = sum(bool(x["missing_soon"]) for x in r)
            later = sum(bool(x["missing_later"]) for x in r)
            keys = sorted({k for x in r for k in x["missing_soon"]})
            print(build, keyring, timing, len(r), soon, later, max(x["read_after_ms"] for x in r), keys, sep=" | ")
            if build == "fixed" or keyring == "with":
                fixed_lost += soon + later
            assert len(r) == 8
sys.exit(1 if fixed_lost else 0)
