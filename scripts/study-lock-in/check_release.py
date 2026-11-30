"""Audit release folders: no count between 1 and min_cell-1 anywhere, no
row-level fields, and a failure report never sits next to a result set.
python check_release.py <folder> [<folder> ...]   (searched recursively)"""
import json, sys, pathlib

COUNTS = {"n", "excluded", "n1", "n0", "arm_n1", "arm_n0", "events", "events1", "events0", "n_risk",
          "cum_events", "match_n1", "match_n0", "match_unmatched1", "n_checked", "n_fail"}
ROWLEVEL = {"pid", "id", "person_id", "index_date", "birth_year", "death_date"}
bad, seen = [], 0
for root in sys.argv[1:]:
    for d in sorted({p.parent for p in pathlib.Path(root).rglob("*.json")}):
        names = {p.name for p in d.glob("*.json")}
        if "failure_report.json" in names and "result_set.json" in names:
            bad.append(f"{d}: failure report next to a result set")
        for p in d.glob("*.json"):
            doc = json.loads(p.read_text(encoding="utf-8"))
            k = doc.get("min_cell") or 3
            seen += 1
            def walk(x, path):
                if isinstance(x, dict):
                    for kk, v in x.items():
                        if kk.lower() in ROWLEVEL:
                            bad.append(f"{p}: row-level field {path}.{kk}")
                        if kk in COUNTS and isinstance(v, (int, float)) and 0 < v < k:
                            bad.append(f"{p}: {path}.{kk} = {v} (< {k})")
                        walk(v, f"{path}.{kk}")
                elif isinstance(x, list):
                    for i, v in enumerate(x):
                        walk(v, f"{path}[{i}]")
            if p.name != "execution_log.json":
                walk(doc, p.stem)
print(f"{seen} files audited")
print("\n".join(bad) if bad else "OK: no count below min_cell, no row-level field, no results beside a failure")
sys.exit(1 if bad else 0)
