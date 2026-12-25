# plant.py <zct> <per kind> <seed> <out>: plants one bug at a time in the six projects, and says whether zct names it
import re,sys,os,random,subprocess,shutil,json,concurrent.futures as cf
O,Z,N,SEED,OUT=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4]),sys.argv[5]
P=['http.zig','websocket.zig','libvaxis','zigimg','ghostty','zls']
def run(d,p):
    r=subprocess.run([Z,'check','--doubts','note',*open(f'{O}/chk/{p}.list').read().split()],cwd=d,capture_output=True,text=True,errors='replace',timeout=300)
    e,n=set(),set()
    for l in (r.stdout+r.stderr).split('\n'):
        m=re.match(r'(\S+?):(\d+):\d+: (error|note): (.*)',l)
        if not m or 'cannot prove' in l: continue
        if m[3]=='error': e.add((m[1],int(m[2]),m[4]))
        elif re.search(r' may |possible ',m[4]) and 'known facts' not in l: n.add((m[1],int(m[2]),m[4]))
    return e,n
base={p:run(f'{O}/chk/{p}',p) for p in P}
cands={'leak':[],'leak on error':[],'freed twice':[],'used after free':[]}
for p in P:
    for f in open(f'{O}/chk/{p}.list').read().split():
        if re.search(r'(^|/)(tests?|test_\w+|testing)(/|\.zig|_)',f): continue
        L=open(f'{O}/chk/{p}/{f}',errors='replace').read().split('\n')
        for i,l in enumerate(L):
            m=re.match(r'( *)(defer|errdefer) ([\w.]+)\.(deinit|free|destroy)\((.*)\);$',l)
            if not m or not m[1]: continue
            j=i
            while j>=0 and not (re.match(r' *(pub |export |inline |noinline )*(fn |test\b)',L[j]) and len(L[j])-len(L[j].lstrip())<len(m[1])): j-=1
            if j<0 or 'test' in L[j].split('(')[0].split('"')[0].split(): continue
            ind=re.match(' *',L[j])[0]
            # zct does not check a function that another or a test declares.
            q=j
            while q>=0 and not (re.match(r' *(pub |export |inline )*(fn |test\b)',L[q]) and len(L[q])-len(L[q].lstrip())<len(ind) and 'extern' not in L[q]): q-=1
            if q>=0:
                qi=re.match(' *',L[q])[0]; e=q
                while e<len(L) and L[e]!=qi+'}': e+=1
                if e>j and not re.search(r'\) type \{',L[q]): continue
            k=j
            while k<len(L) and L[k]!=ind+'}': k+=1
            unread=any(e[0]==f and j<e[1]-1<=k and 'unsupported' in e[2] for e in base[p][0])
            stmt=f'{m[3]}.{m[4]}({m[5]});'
            rec=dict(p=p,f=f,line=i+1,fn=L[j].strip()[:80],unread=unread,old=l,at=(j,k))
            if m[2]=='defer':
                cands['leak'].append({**rec,'new':m[1]+'{}'})
                cands['freed twice'].append({**rec,'new':f'{m[1]}defer {{ {stmt} {stmt} }}'})
                cands['used after free'].append({**rec,'new':m[1]+stmt})
            else: cands['leak on error'].append({**rec,'new':m[1]+'{}'})
print({k:(len(v),sum(x['unread'] for x in v)) for k,v in cands.items()})
rng=random.Random(SEED); jobs=[]
for k,v in cands.items():
    # A function that zct cannot read is reported as such.
    v=[x for x in v if not x['unread']]
    jobs+=[{**x,'kind':k} for x in rng.sample(v,min(N,len(v)))]
def one(a):
    i,x=a
    d=f'{OUT}.d/{i}'; shutil.rmtree(d,ignore_errors=True); os.makedirs(os.path.dirname(d),exist_ok=True)
    subprocess.run(['cp','-cR',f'{O}/chk/{x["p"]}',d],check=True)
    L=open(f'{d}/{x["f"]}').read().split('\n'); assert L[x['line']-1]==x['old']; L[x['line']-1]=x['new']; open(f'{d}/{x["f"]}','w').write('\n'.join(L))
    e,n=run(d,x['p']); shutil.rmtree(d)
    be,bn=base[x['p']]
    x['errors']=sorted(e-be); x['doubts']=sorted(n-bn)
    x['found']='error' if any(' unsupported' not in q[2] for q in x['errors']) else 'doubt' if x['doubts'] else 'missed'
    return x
with cf.ThreadPoolExecutor(4) as ex: res=list(ex.map(one,enumerate(jobs)))
json.dump(res,open(OUT,'w'),indent=1)
from collections import Counter
for (k,f),c in sorted(Counter((x['kind'],x['found']) for x in res).items()): print(k,f,c)
