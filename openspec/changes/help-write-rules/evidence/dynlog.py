"""Compiles what compile logs say into zct's own source and runs it: dynlog.py <zct> [seed]. Uses the copy that logs.py left."""
import subprocess,re,os,shutil,sys,collections,glob
SP=os.path.dirname(os.path.abspath(__file__)); zct=sys.argv[1]
r=subprocess.run([zct,'check','src'],cwd=SP+'/logged',capture_output=True,text=True).stderr
probes=collections.OrderedDict(); cur=None
for l in r.split('\n'):
    m=re.match(r'^(\S+?\.zig):(\d+):(\d+): (\w+): (.*)$',l)
    if not m: continue
    if m[4]=='error': cur=(m[1],int(m[2])) if m[5]=='found compile log statement' else None; continue
    if not cur: continue
    t=m[5]; k=(cur,int(m[3]))
    if t=='no run reaches this': probes[k]=['false']; continue
    x=re.match(r"^'(.*?)' is (\S+?)(?:, known facts: (.*))?$",t)
    if x: fs=[f'{x[1]} == {x[2]}']+(x[3].split(', ') if x[3] else [])
    else:
        y=re.match(r"^known facts about '(.*?)': (.*)$",t)
        fs=y[2].split(', ') if y else None
        if fs is None:
            if t.startswith('no known'): probes.setdefault(k,[]).append('true')
            continue
    fs=[f for f in fs if not re.search(r'\w\(|\.\.\.|\?|earlier| - |&|"|\bat\b| or |^\(',f)]
    probes.setdefault(k,[]).append('('+' and '.join(f'({f})' for f in fs)+')' if fs else 'true')
probes={k:v for k,v in probes.items() if 'true' not in v}
keys=list(probes); print(len(keys),'claims to run')
cl=SP+'/cl'; dead=set()
def build():
    shutil.rmtree(cl+'/src'); shutil.copytree(SP+'/logged/src',cl+'/src'); where={}
    by=collections.defaultdict(list)
    for n,k in enumerate(keys):
        if n not in dead: by[k[0]].append(n)
    files=collections.defaultdict(dict)
    for (f,l),ns in by.items(): files[f][l]=ns
    for f,m in files.items():
        p=f'{cl}/{f}'; ls=open(p).read().split('\n')
        out=[]
        for i,l in enumerate(ls,1):
            if i in m:
                for n in m[i]: out.append(f'@import("root_probe.zig").probe({" or ".join(dict.fromkeys(probes[keys[n]]))}, {n});'); where[(f,len(out))]=n
            else: out.append(l)
        open(p,'w').write('\n'.join(out))
    N=len(keys)+1
    open(cl+'/src/root_probe.zig','w').write('const std = @import("std");\npub var bad: [%d]std.atomic.Value(bool) = @splat(.init(false));\npub var hit: [%d]std.atomic.Value(bool) = @splat(.init(false));\npub inline fn probe(ok: bool, n: usize) void {\n    if (@inComptime()) return;\n    see(ok, n);\n}\nfn see(ok: bool, n: usize) void {\n    if (!hit[n].swap(true, .monotonic)) std.debug.print("HIT {d}\\n", .{n});\n    if (!ok and !bad[n].swap(true, .monotonic)) std.debug.print("BAD {d}\\n", .{n});\n}\n'%(N,N))
    e=subprocess.run(['mise','exec','--','zig','build','--release=safe'],cwd=cl,capture_output=True,text=True).stderr
    new=set()
    for m in re.finditer(r'(src/\S+?\.zig):(\d+):\d+: (?:error|note)',e):
        n=where.get((m[1],int(m[2])))
        if n is not None: new.add(n)
    return e,new
for _ in range(60):
    e,new=build()
    if 'error' not in e: break
    if not new-dead: print(e[:2500]); sys.exit(1)
    dead|=new
print('compiled',len(keys)-len(dead))
hit=set();bad=set()
runs=[['check','src'],['suggest','src'],['laws','src']]+[['check',c] for c in glob.glob(f'{cl}/tests/cases/*.zig')+glob.glob(f'{cl}/tests/cases/*.invalid')+glob.glob(f'{cl}/examples/**/*.zig',recursive=True)]+[['check',f] for f in glob.glob(f'{SP}/corp/lib/std/*.zig')[:25]]
for a in runs:
    e=subprocess.run([cl+'/zig-out/bin/zct']+a,cwd=f'{SP}/corp/own',capture_output=True).stderr.decode('utf8','replace')
    hit|={int(x) for x in re.findall(r'HIT (\d+)',e)}; bad|={int(x) for x in re.findall(r'BAD (\d+)',e)}
nr=[n for n,k in enumerate(keys) if probes[k]==['false']]
print('reached',len(hit),'false',len(bad),'| said unreachable',len(nr),'reached anyway',len(set(nr)&hit))
for n in sorted(bad)[:20]: print(keys[n],probes[keys[n]])
