import json, os, subprocess, sys
from collections import Counter, defaultdict
SIM = "/root/swiftify/experiments/session-2026-12-14/gate"
sys.path.insert(0, SIM)
import numpy as np
import gate_sim as gs

SEEDS = int(sys.argv[1]) if len(sys.argv) > 1 else 400
MODELS = sys.argv[2].split(",") if len(sys.argv) > 2 else ["base"]
P = dict(gs.DEFAULT)
C3 = gs.GATES[gs.RECOMMENDED]
real_any_better = gs.any_better

cases, meta = [], []
for model in MODELS:
    for si, sc in enumerate(gs.SCENARIOS):
        for seed in range(SEEDS):
            G, dur, F, c, O = gs.trial(si, seed, model)
            h = gs.helper(F, c, O, dur)
            out, why = C3(h, F, c, O, dur, P, {})
            gs.any_better = lambda *a: True
            out2, why2 = C3(h, F, c, O, dur, P, {})   # decision before isAnyBetter
            gs.any_better = real_any_better
            cases.append({"free": [None if np.isnan(x) else float(x) for x in F],
                          "sure": [float(x) for x in c], "known": [int(x) for x in O], "length": dur})
            meta.append(dict(model=model, si=si, seed=seed, G=G, O=O, F=F, c=c, dur=dur, h=h,
                             py_out=out, py_why=why, py_gate=why2, py_gate_out=out2))
json.dump(cases, open("/tmp/gatecheck/cases.json", "w"))
env = dict(os.environ, NO_PROXY="127.0.0.1",
           LINDERA_BUILD_DICTIONARY_PUBLISHED_BASE_URL="http://127.0.0.1:18765",
           GATE_CASES="/tmp/gatecheck/cases.json", GATE_OUT="/tmp/gatecheck/out.json")
r = subprocess.run(["cargo", "test", "--locked", "--", "--ignored", "gate_cases", "--nocapture"],
                   cwd="/root/swiftify/ai", env=env, capture_output=True, text=True)
if r.returncode:
    print(r.stdout[-3000:], r.stderr[-3000:]); sys.exit(1)
rust = json.load(open("/tmp/gatecheck/out.json"))
import pickle; pickle.dump((meta, rust), open("/tmp/gatecheck/res.pkl", "wb"))
print("cases", len(rust))
