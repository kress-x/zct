import re,sys
exec(open(sys.argv[1]).read().split('\nfor d,cs in C.items')[0].replace('__file__','sys.argv[1]'))
miss='''http.zig:c0134f9 a7f4ee5 cfc9987
websocket.zig:5afb9a3 e1f0ab4
libvaxis:cf6e419 35252a3 a367b89 8d842c8 3a382ea
zigimg:9cab251 a3793d8 d54b946
ghostty:966318548 078c188f0 5e7714e71 0aa2f7caf 2d1f9cf10 0d4418ac2 1a93d5395 65ff54c67 6f3a4fade b029a3aa2 f6a8f0b71 a41248013 2d28705f5
zls:80b8dd1 d7b2f8e ef89483 2d56313 fd043da 572a4c4 48c1075 a6f7e80 290ed6e'''
for l in miss.split('\n'):
    d,cs=l.split(':')
    for c in cs.split():
        files=[f for f in git(d,'show','--format=','--name-only',c).split() if f.endswith('.zig') and 'example' not in f and f!='build.zig']
        a=check(d,c+'~',files)
        print(f'\n##### {d} {git(d,"log","-1","--format=%h %s",c).strip()}')
        dif=git(d,'show','--format=','-U0',c,'--','*.zig'); cur=None; seen=set()
        pe=[(f,n,m) for f,n,m in a if not m.startswith(('cannot prove','unsupported','leak','use ','double',"'"))]
        for x in pe[:3]: print('  PARSE?',x)
        for q in dif.split('\n'):
            if q.startswith('--- a/'): cur=q[6:]
            m=re.match(r'@@ -(\d+)(?:,(\d+))? \S+ @@ ?(.*)',q)
            if not(m and cur): continue
            src=open(f'{SP}/hist/{cur}',errors='replace').read().split('\n') if os.path.exists(f'{SP}/hist/{cur}') else []
            n=int(m[1]);
            i=min(n,len(src)-1)
            while i>0 and not re.match(r'\s*(pub |export |inline )*fn |\s*test ',src[i]): i-=1
            if (cur,i) in seen or not src or 'test ' in src[i][:12]: continue
            seen.add((cur,i)); ind=len(src[i])-len(src[i].lstrip())
            j=i+1
            while j<len(src) and not (src[j].startswith(' '*ind+'}')): j+=1
            inside=[(q2,m2[:110]) for f,q2,m2 in a if f==cur and i<=q2<=j]
            print(f'  {cur}:{n} in {src[i].strip()[:90]}  -> {len(inside)} errors', [x for x in inside if 'unsupported' in x[1]][:2])
            if len(seen)>5: break
