import subprocess, time, random, statistics as st, os
exe = os.path.join(os.path.dirname(os.path.abspath(__file__)), "bench")
def run(args):
    t = time.perf_counter()
    out = subprocess.run([exe] + args, capture_output=True, text=True, check=True).stdout.strip()
    return (time.perf_counter() - t) * 1000, out
res = {"noop": [], "cold": [], "warm": []}
run(["noop"])
for i in range(7):
    salt = str(random.randrange(2_000_000_000, 4_000_000_000))
    res["noop"].append(run(["noop"]))
    res["cold"].append(run(["startup", salt]))
    res["warm"].append(run(["startup", salt]))
for k, v in res.items():
    walls = [w for w, _ in v]
    print(f"{k}: process wall ms min {min(walls):.1f} med {st.median(walls):.1f} (runs {len(v)})")
    if k != "noop":
        parts = {}
        for _, o in v:
            toks = o.replace(" (ms)", "").split()
            for n, x in zip(toks[::2], toks[1::2]):
                parts.setdefault(n, []).append(float(x))
        print("   " + " | ".join(f"{n} {min(x):.2f}/{st.median(x):.2f}" for n, x in parts.items()))
