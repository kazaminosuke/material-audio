import pickle, sys
from collections import Counter, defaultdict
sys.path.insert(0, "/root/swiftify/experiments/session-2026-12-14/gate")
import numpy as np
import gate_sim as gs
meta, rust = pickle.load(open("/tmp/gatecheck/res.pkl", "rb"))
PATHS = {"anchor": "global", "local": "local", "resync": "resync"}
agree = 0; per = defaultdict(Counter); maxd = 0; maxcase = None; dcount = 0
kinds = Counter(); examples = defaultdict(list)
for i, (m, r) in enumerate(zip(meta, rust)):
    py = PATHS.get(m["py_gate"]); ru = r.get("path")
    name = gs.SCENARIOS[m["si"]][0]
    if (py is None) == (ru is None): agree += 1
    else:
        k = f"py={m['py_gate']} rust={ru or r['refused']}"
        kinds[k] += 1; examples[k].append(i); per[(m["model"], name)][k] += 1
    if py and ru:
        if py != ru:
            kinds[f"path py={py} rust={ru}"] += 1; examples[f"path py={py} rust={ru}"].append(i)
        d = np.abs(np.array(r["starts"]) - m["py_gate_out"]).max()
        if d > 1: dcount += 1; examples["startdiff"].append(i)
        if d > maxd: maxd, maxcase = d, i
print("gate-level accept/reject agreement", agree, len(rust), agree / len(rust))
print("max start diff", maxd, "case", maxcase, "cases >1ms", dcount)
for k, v in kinds.most_common(): print(v, k, examples[k][:5])
for k, v in sorted(per.items()): print(k, dict(v))
pickle.dump(examples, open("/tmp/gatecheck/ex.pkl", "wb"))
