# Times every variant in turn, REPS rounds, each run after the machine is idle enough.
import subprocess as sp, re, sys, time, statistics as st, json
REPS, IDLE, MAXWAIT = 5, 80, 25
def idle():
    return int(sp.run("iostat -n0 -c2 -w1 | tail -1", shell=True, capture_output=True, text=True).stdout.split()[2])
def wait():
    t = time.time()
    while (i := idle()) < IDLE and time.time() - t < MAXWAIT: pass
    return i
jobs = []
for n in map(int, sys.argv[2:]):
    jobs += [(n, "baseline C", ["./checker-c", str(n)]),
             (n, "run-c t1", ["bin/hvm-t1", "run-c", f"n{n}.hvm"]), (n, "run-c t8", ["bin/hvm-t8", "run-c", f"n{n}.hvm"]),
             (n, "compiled t1", [f"./c{n}-t1"]), (n, "compiled t8", [f"./c{n}-t8"])]
    if n == 10000: jobs += [(n, "compiled t2", ["./c10000-t2"]), (n, "compiled t4", ["./c10000-t4"])]
rows = {}
for r in range(REPS):
    for n, name, cmd in jobs:
        i = wait(); t = time.time()
        try: p = sp.run(["/usr/bin/time", "-l"] + cmd, capture_output=True, text=True, timeout=60)
        except sp.TimeoutExpired: rows.setdefault((n, name), []).append(dict(res="TIMEOUT", idle=i)); continue
        w = time.time() - t; o = p.stdout
        m = re.search(r"TIME: ([\d.]+)|^\d+ ([\d.]+) s", o, re.M); it = re.search(r"ITRS: (\d+)", o)
        res = re.search(r"Result: (.*)|^(\d+) ", o, re.M)
        rows.setdefault((n, name), []).append(dict(res=(res[1] or res[2]) if res else o[:60], oom=o.count("OOM"), t=float(m[1] or m[2]) if m else None,
            wall=w, itrs=int(it[1]) if it else None, rss=int(re.search(r"(\d+)\s+maximum resident", p.stderr)[1]), idle=i))
json.dump([[*k, v] for k, v in rows.items()], open(sys.argv[1], "w"), indent=1)
for (n, name), v in rows.items():
    ts = [x["t"] for x in v if x.get("t") is not None]
    print(n, name, "| results", sorted({x["res"] for x in v}), "oom", sum(x.get("oom", 0) for x in v), "| ms min %.2f med %.2f max %.2f" % (min(ts)*1e3, st.median(ts)*1e3, max(ts)*1e3) if ts else "",
          "| wall med ms %.0f" % (st.median(x.get("wall", 0) for x in v)*1e3), "| itrs", sorted({x.get("itrs") for x in v}, key=str), "| rss MB max %.0f" % (max(x.get("rss", 0) for x in v)/1e6), "| idle", [x["idle"] for x in v], flush=True)
