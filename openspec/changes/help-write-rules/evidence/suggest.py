import re,subprocess,os,sys,shutil,collections
from concurrent.futures import ThreadPoolExecutor
S=os.path.dirname(os.path.abspath(__file__)); own=S+'/own/src'; Z=S+'/goal/bin/zct'
def run(d,f): return subprocess.run([Z,'check','--jobs','1',f],cwd=d,capture_output=True,text=True).stderr
E=re.compile(r'^(\S+?):(\d+):(\d+): error: (.*)$')
def errs(o,f): 
    out=[]
    L=o.split('\n')
    for i,l in enumerate(L):
        m=E.match(l)
        if m and m[1]==f:
            g=next((x.split('note: goal: ',1)[1] for x in L[i+1:i+6] if 'note: goal: ' in x),'')
            out.append((int(m[2]),int(m[3]),m[4],g))
    return out
def fnline(L,n):
    ind=len(L[n-1])-len(L[n-1].lstrip())
    for i in range(n-1,-1,-1):
        m=re.match(r'^(\s*)(pub |export |inline )*fn .*\{$',L[i])
        if m and len(m[1])<ind: return i
def loopline(L,n,lo):
    ind=len(L[n-1])-len(L[n-1].lstrip())
    for i in range(n-2,lo,-1):
        m=re.match(r'^(\s*)(\w+: )?(while|for) \(.*\{$',L[i])
        if m and len(m[1])<ind: return i
def cands(claim,goal):
    c=[]
    for g in [claim,goal]:
        if not g or '...' in g or '(earlier)' in g or '?' in g.replace('.?',''): continue
        g=g.replace('.*.','.')
        c.append(g)
        m=re.match(r'^(.*) \+ ([^+]+?) <= (\d+)$',g)
        if m: c.append(f'{m[1]} <= {m[3]} - {m[2]}')
        m=re.match(r'^(.*) - ([^-]+?) >= 0$',g)
        if m: c.append(f'{m[1]} >= {m[2]}')
    return list(dict.fromkeys(c))
files=sorted(os.listdir(own)); base={f:errs(run(S+'/own','src/'+f),'src/'+f) for f in files if os.path.isfile(own+'/'+f)}
jobs=[(f,e) for f in base for e in base[f] if e[2].startswith('cannot prove')]
step=max(1,len(jobs)//400); jobs=jobs[::step]
def one(j):
    f,(ln,col,msg,goal)=j; claim=re.match(r'cannot prove (.*) \(([^()]*)\)$',msg)
    if not claim: return (j,None,None)
    L=open(own+'/'+f).read().split('\n'); k=fnline(L,ln)
    if k is None: return (j,None,None)
    old=collections.Counter(m for (a,b,m,g) in base[f])
    tries=[]
    for c in cands(claim[1],goal):
        tries.append(('assert',k+1,'std.debug.assert('+c+');'))
        lp=loopline(L,ln,k)
        if lp is not None: tries.append(('invariant',lp,'//@ invariant '+c))
    for i,(kind,at,text) in enumerate(tries):
        d=f'{S}/sg/{abs(hash((j,i)))}'; shutil.copytree(S+'/own',d,symlinks=True)
        N=L[:at]+[text]+L[at:]; open(f'{d}/src/{f}','w').write('\n'.join(N))
        new=errs(run(d,'src/'+f),'src/'+f); shutil.rmtree(d)
        # errors by place, in old line numbers
        B={(a,b,m) for (a,b,m,g) in base[f]}; A={(a-1 if a>at+1 else a,b,m) for (a,b,m,g) in new}
        gone=(ln,col,msg) not in A; extra=A-B
        inside=[x for x in extra if 'precondition' not in x[2]]
        if gone and not inside: return (j,kind,(text,len(B-A),len(extra)))
    return (j,'none',len(tries))
os.makedirs(S+'/sg',exist_ok=True)
with ThreadPoolExecutor(10) as ex: R=list(ex.map(one,jobs))
C=collections.Counter(r[1] for r in R); print(len(jobs),'sampled of',sum(len(v) for v in base.values()),C)
K=collections.Counter(); T=collections.Counter()
for r in R:
    k=re.search(r'\(([^()]*)\)$',r[0][1][2]); k=re.sub(r'^[ui]\w+ (overflow|cast|range)',r'int \1',k[1]) if k else '?'; T[k]+=1; K[k]+=r[1] in('assert','invariant')
for k in T: print(k,K[k],'/',T[k])
for r in [r for r in R if r[1] in('assert','invariant')][::12]: print(r[0][0],r[0][1][0],r[1],r[2])
import json; json.dump([str(r) for r in R],open(S+'/suggest.json','w'))
