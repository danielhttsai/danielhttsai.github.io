"""Compare two Study Lock-in result sets table by table (SAS vs R, NHIRD vs OMOP).
python diff_results.py a.json b.json"""
import json, sys

a, b = (json.load(open(f, encoding="utf-8")) for f in sys.argv[1:3])
worst = {}
for tb in ["attrition", "estimates", "outcomes", "baseline", "km", "ps_hist"]:
    ra, rb = a[tb], b[tb]
    if len(ra) != len(rb):
        print(f"{tb}: {len(ra)} rows vs {len(rb)} rows")
        continue
    w = 0.0
    for x, y in zip(ra, rb):
        for k, v in x.items():
            u = y.get(k)
            if isinstance(v, (int, float)) and isinstance(u, (int, float)):
                w = max(w, abs(v - u) / max(1.0, abs(v)))
            elif v != u and not (v is None and u is None):
                if k != "label":
                    w = float("inf")
                    print(f"  {tb}.{k}: {v!r} vs {u!r}")
    worst[tb] = w
for k in ["n", "n1", "n0"]:
    if a["counts"][k] != b["counts"][k]:
        print("counts differ", k)
sa, sb = a["summary"], b["summary"]
for k, v in sa.items():
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        worst["summary." + k] = abs(v - sb[k]) / max(1.0, abs(v))
print(json.dumps({k: float(f"{v:.2e}") for k, v in worst.items()}, indent=1))
print("suppressed cells:", a["suppressed_cells"], b["suppressed_cells"])
