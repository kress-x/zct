"""Puts compile logs in copies of the files of <dir> and compares the other messages: logs.py <zct> <dir> [seed] [step]"""
import sys,os,re,random,shutil,subprocess,collections
zct,src=sys.argv[1:3]; seed=int(sys.argv[3]) if len(sys.argv)>3 else 1; step=float(sys.argv[4]) if len(sys.argv)>4 else .15
random.seed(seed)
tmp=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logged'); 
START=re.compile(r'^( +)(const |var |if \(|return\b|for \(|while \(|switch \(|try |[a-z_][\w.\[\]]* [-+*]?= )')
files=[os.path.relpath(os.path.join(d,f),src) for d,_,fs in os.walk(src) for f in fs if f.endswith('.zig')]
text={f:open(os.path.join(src,f)).read().split('\n') for f in files}
ins={f:{} for f in files}
for f,ls in text.items():
    names=[]
    for i,l in enumerate(ls):
        m=re.match(r'^( *)(?:pub |inline )*fn \w+\((.*)\)',l)
        if m:
            names=[(len(m[1])+4,n) for n in re.findall(r'(\w+): (?!type|anytype)',m[2])]
        ind=len(l)-len(l.lstrip())
        if l.strip(): names=[(a,n) for a,n in names if a<=ind or l.strip()[0] in '})']
        s=START.match(l)
        prev=ls[i-1].rstrip() if i else ''
        if s and names and prev.endswith((';','{')) and '=> ' not in prev and not prev.lstrip().startswith('//') and random.random()<step:
            k=random.sample(names,min(len(names),random.choice([1,1,2,3])))
            ins[f][i]=s[1]+'//@ @compileLog('+', '.join(n for _,n in k)+');'
        d=re.match(r'^( +)(?:const|var) (\w+)(?::[^=]*)? = ',l)
        if d and l.rstrip().endswith(';') and not re.search(r'= (struct|enum|union|@import)',l): names.append((len(d[1]),d[2]))
def write(with_logs):
    shutil.rmtree(tmp,ignore_errors=True); m={}
    for f,ls in text.items():
        out=[];mm={}
        for i,l in enumerate(ls):
            if with_logs and i in ins[f]: out.append(ins[f][i]); mm[len(out)]=('log',i)
            out.append(l); mm[len(out)]=i+1
        p=os.path.join(tmp,f); os.makedirs(os.path.dirname(p),exist_ok=True); open(p,'w').write('\n'.join(out)); m[f]=mm
    return m
def run(m):
    r=subprocess.run([zct,'check',tmp],capture_output=True,text=True)
    res=[];logs=[];bad=[];cur=None
    for l in r.stderr.split('\n'):
        x=re.match(r'^(.*?\.zig):(\d+):(\d+): (\w+): (.*)$',l)
        if not x:
            if l.strip(): res.append(re.sub(r'laws digest \w+','',l))
            continue
        f=os.path.relpath(x[1],tmp) if x[1].startswith('/') else x[1]; at=m[f][int(x[2])]
        if x[4]!='note': cur=(f,at,x[5])
        if isinstance(at,tuple):
            if x[4]!='note' and x[5]!='found compile log statement': bad.append((f,at[1],x[5]))
            else: logs.append((x[4],x[5]))
            continue
        res.append((f,at,x[3],x[4],x[5]))
    return res,logs,bad,r.returncode
base,_,_,code0=run(write(False)); total=sum(map(len,ins.values()))
for _ in range(5):
    res,logs,bad,code=run(write(True))
    if not bad: break
    print('dropped',len(bad),collections.Counter(re.sub(r"'.*?'","'_'",b[2]) for b in bad).most_common(6))
    for f,i,_ in bad: ins[f].pop(i,None)
print('logs',sum(map(len,ins.values())),'of',total,'exit',code0,code)
print(collections.Counter(re.sub(r"'.*?'","'_'",t).split(':')[0] if k=='note' else t for k,t in logs).most_common(12))
a,b=collections.Counter(base),collections.Counter(res)
print('base',len(base),'gone',sum((a-b).values()),'new',sum((b-a).values()))
for x in list((a-b))[:12]: print(' -',x)
for x in list((b-a))[:12]: print(' +',x)
# With DD set, finds the fewest logs that change a message.
if os.environ.get('DD'):
    allins={(f,i):v for f in ins for i,v in ins[f].items()}
    def bad_(keys):
        for f in ins: ins[f].clear()
        for k in keys: ins[k[0]][k[1]]=allins[k]
        r,_,_,_=run(write(True)); return collections.Counter(r)!=a
    keys=[k for k in allins if k[0].endswith('annotations.zig')]
    assert bad_(keys)
    n=2
    while len(keys)>1:
        sz=max(1,len(keys)//n); hit=False
        for s in range(0,len(keys),sz):
            c=keys[:s]+keys[s+sz:]
            if bad_(c): keys=c; n=max(2,n-1); hit=True; break
        if not hit:
            if sz==1: break
            n=min(len(keys),n*2)
    for k in keys: print(k[1]+1,allins[k])
