import pickle, sys
from collections import defaultdict
sys.path.insert(0, "/root/swiftify/experiments/session-2026-12-14/gate")
import numpy as np
import gate_sim as gs
meta, rust = pickle.load(open("/tmp/gatecheck/res.pkl", "rb"))
ex = pickle.load(open("/tmp/gatecheck/ex.pkl", "rb"))
def final(m, r, side, app_by=False):
    if side == "py":
        return m["py_out"]
    if r.get("path") is None: return None
    out = np.floor(np.minimum(np.array(r["starts"], float), m["dur"]))
    by = r["by"] if (app_by or r["path"] == "global") else 0.0
    return out if gs.any_better(out, m["O"], by) else None
def metrics(model, side, app_by=False):
    rows = defaultdict(lambda: dict(acc=0, n=0, harm=0, fin=[]))
    for m, r in zip(meta, rust):
        if m["model"] != model: continue
        name, _, _, group = gs.SCENARIOS[m["si"]]
        out = final(m, r, side, app_by)
        G, O = m["G"], m["O"]; eO = np.abs(O - G)
        R = rows[(name, group)]; R["n"] += 1
        if out is None: R["fin"].append(eO); continue
        R["acc"] += 1; e = np.abs(out - G); R["fin"].append(e)
        if (e > eO + 100).mean() > 0.10 or np.median(e) > np.median(eO) + 20: R["harm"] += 1
    g = lambda grp, f: np.mean([f(R) for (n, gg), R in rows.items() if gg == grp])
    return dict(fix_accept=g("fix", lambda R: R["acc"]/R["n"]),
                fix_final_mean=g("fix", lambda R: np.concatenate(R["fin"]).mean()),
                keep_harm20=g("keep", lambda R: R["harm"]/R["n"]),
                protect_accept=g("protect", lambda R: R["acc"]/R["n"]),
                per={n: R["acc"]/R["n"] for (n, gg), R in rows.items()})
for model in ("base", "stress"):
    py = metrics(model, "py"); rs = metrics(model, "rs"); ra = metrics(model, "rs", True)
    for k in ("fix_accept", "fix_final_mean", "keep_harm20", "protect_accept"):
        print(model, k, round(py[k], 4), round(rs[k], 4), round(ra[k], 4))
    for n in py["per"]:
        if abs(py["per"][n] - rs["per"][n]) > 1e-9 or abs(py["per"][n] - ra["per"][n]) > 1e-9:
            print("  ", n, py["per"][n], rs["per"][n], ra["per"][n])
# final accept/reject agreement incl. isAnyBetter
agree = sum((m["py_out"] is None) == (final(m, r, "rs") is None) for m, r in zip(meta, rust))
print("final agreement", agree, len(meta))
skip = set(ex["startdiff"]) - {4889, 14244}
d = []
for i, (m, r) in enumerate(zip(meta, rust)):
    if r.get("path") and m["py_gate_out"] is not None and i not in (4889, 14244):
        d.append(np.abs(np.array(r["starts"]) - m["py_gate_out"]).max())
print("max start diff excl sweep-order", max(d), "n both", len(d)+2)
