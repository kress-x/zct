# ins.py bins...: instructions and cycles, one run each per round, order alternates
import sys,subprocess,re,os,statistics as st,hashlib
os.chdir(os.path.dirname(os.path.abspath(__file__))+'/target'); R={}
for i in range(int(sys.argv[1])):
    for b in sys.argv[2:]:
        r=subprocess.run(['/usr/bin/time','-l',f'../{b}/zig-out/bin/zct','check','src'],capture_output=True); o=(r.stdout+r.stderr).decode(errors='replace')
        g=lambda w:int(re.search(r'(\d+)\s+'+w,o)[1])
        k=re.search(r'\n\s+[\d.]+ real',o).start()
        R.setdefault(b,[]).append((g('instructions'),g('cycles'),g('peak memory'),hashlib.md5(o[:k].encode()).hexdigest()[:8]))
for b,r in R.items(): print(f'{b:6} {st.median(x[0] for x in r)/1e9:.2f} Ginstr  min {min(x[1] for x in r)/1e9:.2f} Gcyc  {r[0][2]/1e9:.2f} GB {r[0][3]}')
