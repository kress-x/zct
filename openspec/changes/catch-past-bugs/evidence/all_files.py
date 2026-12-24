# allf.py <zct> project:commit... : like near.py, but every .zig file of the project is checked, before and after the fix; prints what goes away in the touched files
import subprocess,os,re,shutil,sys
SP=os.path.dirname(os.path.abspath(__file__))
def git(d,*a): return subprocess.run(['git','-C',f'{SP}/oss/{d}',*a],capture_output=True,text=True,errors='replace').stdout
def run(d,rev,touched):
    w=f'{SP}/hist3'; shutil.rmtree(w,ignore_errors=True); os.makedirs(w)
    t=subprocess.Popen(['git','-C',f'{SP}/oss/{d}','archive',rev],stdout=subprocess.PIPE); subprocess.run(['tar','-x','-C',w],stdin=t.stdout); t.wait()
    fs=[]
    for f in git(d,'ls-tree','-r','--name-only',rev).split('\n'):
        p=f'{w}/{f}'
        if not f.endswith('.zig') or not os.path.isfile(p) or os.path.islink(p): continue
        s=open(p,errors='replace').read(); s=re.sub(r'\[_\](\w+)\{([^{}]*)\} \*\* ([^;,)]+)',r'@as([\3]\1, @splat(\2))',s)
        open(p,'w').write('//@ check\n'+s); fs.append(f)
    r=subprocess.run([Z,'check',*fs],cwd=w,capture_output=True,text=True,errors='replace',timeout=300)
    return [(m[1],int(m[2])-1,m[3]) for m in re.finditer(r'^(\S+?):(\d+):\d+: error: (.*)$',r.stderr,re.M)],r.returncode
for q in sys.argv[2:]:
    d,c=q.split(':'); T=[f for f in git(d,'show','--format=','--name-only',c).split() if f.endswith('.zig')]
    a,ra=run(d,c+'~',T); b,rb=run(d,c,T)
    kb={(f,m) for f,_,m in b}; ka={(f,m) for f,_,m in a}
    print(f'\n#### {d} {git(d,"log","-1","--format=%h %s",c).strip()[:90]} [{ra},{rb}] {len(a)}->{len(b)}')
    for f,n,m in a:
        if (f,m) not in kb: print('  GONE',f,n,m[:150])
    for f,n,m in b:
        if (f,m) not in ka and 'usize overflow' not in m: print('  new ',f,n,m[:120])
