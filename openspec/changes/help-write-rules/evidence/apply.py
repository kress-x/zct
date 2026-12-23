# apply.py <zct> <dir with src> : applies each suggestion alone, and all together, in copies, and checks what the command says
import subprocess,sys,re,os,shutil,concurrent.futures as cf
zct,d=sys.argv[1:3]; SP=os.path.dirname(os.path.abspath(__file__))
def run(cmd,cwd): return subprocess.run([zct,cmd,'src'],cwd=cwd,capture_output=True).stderr.decode()
def errs(t):
    out={}
    for l in t.split('\n'):
        m=re.match(r'(\S+?):(\d+):\d+: error: (.*)',l)
        if m: k=(m[1],int(m[2]),m[3]); out[k]=out.get(k,0)+1
    return out
base=errs(run('check',d)); sug=[]
text=run('suggest',d)
for l in text.split('\n'):
    m=re.match(r"(\S+?):(\d+):(\d+): (suggestion|note): (.*)",l)
    if not m: continue
    f,ln,co,k,t=m[1],int(m[2]),int(m[3]),m[4],m[5]
    if k=='suggestion': sug.append(dict(f=f,l=ln,c=co,t=t,rm=[],new=[],more=0))
    elif t.startswith("it removes the error '"): sug[-1]['rm'].append((f,ln,t[len("it removes the error '"):-1]))
    elif t.startswith('but this call'): sug[-1]['new'].append((f,ln,t.split('fail: ')[1]))
    elif t.startswith('a call that returns'): pass
    else: sug[-1]['more']=int(re.match(r'and (\d+)',t)[1])
print(text.split('\n')[-2])
def apply(ss,name):
    o=f'{SP}/ap/{name}'; shutil.rmtree(o,ignore_errors=True); shutil.copytree(d,o)
    for s in sorted(enumerate(ss),key=lambda x:(x[1]['f'],-x[1]['l'],-x[1]['c'],-x[0])):
        s=s[1]; p=f"{o}/{s['f']}"; b=open(p,'rb').read().split(b'\n'); i=s['l']-1
        b[i]=b[i][:s['c']-1]+s['t'].encode()+b' '+b[i][s['c']-1:]; open(p,'wb').write(b'\n'.join(b))
    return o
def one(i):
    s=sug[i]; o=apply([s],str(i)); e=errs(run('check',o)); shutil.rmtree(o)
    bad=[k for k in s['rm'] if k in e]
    new=[k for k in e if k not in base]
    ns=set((a,b) for a,b,_ in new)
    exp=set((a,b) for a,b,_ in s['new'])
    r=[]
    if bad: r.append(('not removed',bad))
    if not exp<=ns or len(new)>len(s['new'])+s['more']: r.append(('calls differ',new,s['new'],s['more']))
    return s,r
ok=0
with cf.ThreadPoolExecutor(5) as ex:
    for s,r in ex.map(one,range(len(sug))):
        if r: print(s['f'],s['l'],s['t'],r)
        else: ok+=1
print('alone right',ok,'of',len(sug))
o=apply(sug,'all'); e=errs(run('check',o))
print('together: left',[k for s in sug for k in s['rm'] if k in e],'errors',sum(base.values()),'->',sum(e.values()),'distinct new',len([k for k in e if k not in base]))
