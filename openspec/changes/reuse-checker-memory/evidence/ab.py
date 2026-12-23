# ab.py N bin1 bin2 ...: alternates, checks output equality, reports medians
import sys,subprocess,re,statistics as st,hashlib,os
n=int(sys.argv[1]); bins=sys.argv[2:]; R={b:[] for b in bins}; H={}
os.chdir(os.path.dirname(os.path.abspath(__file__))+'/target')
T=os.environ.get('T','src').split()
for i in range(n):
    for b in bins:
        r=subprocess.run(['/usr/bin/time','-l',f'../{b}/zig-out/bin/zct','check',*T],capture_output=True)
        o=(r.stdout+r.stderr).decode(errors='replace')
        k=re.search(r'\n\s+([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys',o)
        body=o[:k.start()]; m=int(re.search(r'(\d+)\s+peak memory',o)[1])
        h=hashlib.md5(body.encode()).hexdigest()[:8]
        if b not in H: open(f'../{b}.txt','w').write(body)
        H.setdefault(b,set()).add(h)
        R[b].append((float(k[1]),float(k[2])+float(k[3]),m,int(re.search(r'(\d+)\s+instructions',o)[1]),int(re.search(r'(\d+)\s+cycles',o)[1])))
b0=st.median(x[1] for x in R[bins[0]]); i0=st.median(x[3] for x in R[bins[0]]); c0=min(x[4] for x in R[bins[0]])
for b in bins:
    r=R[b]; c=[x[1] for x in r]
    print(f'{b:10} real {st.median(x[0] for x in r):.2f}  cpu {st.median(c):.2f} [{min(c):.2f}-{max(c):.2f}]  x{b0/st.median(c):.2f}  Ginstr {st.median(x[3] for x in r)/1e9:.1f} x{i0/st.median(x[3] for x in r):.2f}  Gcyc(min) {min(x[4] for x in r)/1e9:.2f} x{c0/min(x[4] for x in r):.2f}  peak {st.median(x[2] for x in r)/1e9:.2f} GB  out {",".join(H[b])} {"SAME" if H[b]==H[bins[0]] else "DIFF"}')
