import subprocess,os,re,shutil,sys
SP=os.path.dirname(os.path.abspath(__file__)); Z=SP+'/bin/zct-b2dc7f7'
def git(d,*a): return subprocess.run(['git','-C',f'{SP}/oss/{d}',*a],capture_output=True,text=True,errors='replace').stdout
C=dict(l.split(':') for l in '''http.zig:563afa2 c0134f9 0b716e2 06bdfa1 a7f4ee5 cfc9987
websocket.zig:5afb9a3 e1f0ab4
libvaxis:c9cda4a cf6e419 32ba2b8 038af16 35252a3 ca781b3 a367b89 ba5be67 bef52fd 4e07fb9 5a8112b 8d842c8 72d9663 3a382ea 9cbcc92
zigimg:9cab251 8a6852b 7b98e82 a3793d8 d54b946
ghostty:966318548 078c188f0 5e7714e71 0aa2f7caf 2d1f9cf10 0d4418ac2 1a93d5395 65ff54c67 6f3a4fade 10f6eb460 7e4cc4fae b029a3aa2 f6a8f0b71 a41248013 2d28705f5
zls:80b8dd1 d7b2f8e 1f4560a ef89483 2d56313 fd043da 666f80d 572a4c4 48c1075 a6f7e80 290ed6e'''.split('\n'))
def check(d,rev,files):
    w=f'{SP}/hist'; shutil.rmtree(w,ignore_errors=True); os.makedirs(w)
    t=subprocess.Popen(['git','-C',f'{SP}/oss/{d}','archive',rev],stdout=subprocess.PIPE); subprocess.run(['tar','-x','-C',w],stdin=t.stdout); t.wait()
    fs=[]
    for f in files:
        p=f'{w}/{f}'
        if os.path.exists(p):
            s=open(p,errors='replace').read(); open(p,'w').write('//@ check\n'+s); fs.append(f)
    if not fs: return None
    r=subprocess.run([Z,'check',*fs],cwd=w,capture_output=True,text=True,errors='replace',timeout=120)
    out=[]
    for l in (r.stdout+r.stderr).split('\n'):
        m=re.match(r'(\S+?):(\d+):(\d+): error: (.*)',l)
        if m and m[1] in fs: out.append((m[1],int(m[2])-1,m[4]))
    return out
for d,cs in C.items():
    for c in cs.split():
        files=[f for f in git(d,'show','--format=','--name-only',c).split() if f.endswith('.zig') and 'example' not in f and f!='build.zig']
        a=check(d,c+'~',files); b=check(d,c,files)
        print(f'\n##### {d} {git(d,"log","-1","--format=%h %cs %s",c).strip()}  files={len(files)}')
        if a is None or b is None: print('  no files'); continue
        ka=sorted({(f,m) for f,_,m in a}-{(f,m) for f,_,m in b}); kb={(f,m) for f,_,m in b}-{(f,m) for f,_,m in a}
        # lines the fix touched, in the old file
        old={}
        cur=None
        for l in git(d,'show','--format=','-U0',c).split('\n'):
            if l.startswith('--- a/'): cur=l[6:]
            m=re.match(r'@@ -(\d+)(?:,(\d+))? ',l)
            if m and cur: 
                s,n=int(m[1]),int(m[2] or 1); old.setdefault(cur,set()).update(range(s,s+max(n,1)+(n==0)))
        hit=[(f,n,m) for f,n,m in a if n in old.get(f,())]
        print(f'  errors {len(a)} -> {len(b)}, on touched lines {len(hit)}')
        for f,n,m in hit[:10]: print(f'  L {f}:{n} {m[:130]}', '' if (f,m) in {(x,y) for x,y in ka} else '(still there)')
        for f,m in ka[:10]:
            if (f,m) not in {(x,z) for x,_,z in hit}: print(f'  G {f}:{min(n for g,n,q in a if (g,q)==(f,m))} {m[:130]}')
