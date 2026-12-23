# dyn.py: runs zct (built from its own source with each suggestion as a report instead of an assert) and says which are false for some call
import subprocess,re,os,shutil,sys
SP=os.path.dirname(os.path.abspath(__file__)); zct=sys.argv[1]
t=subprocess.run([zct,'suggest','src'],cwd=f'{SP}/corp/own',capture_output=True).stderr.decode()
sug=[(m[1],int(m[2]),int(m[3]),m[4]) for m in re.finditer(r'^(\S+?):(\d+):(\d+): suggestion: (?:std\.debug\.)?assert\((.*)\);$',t,re.M)]
cl=f'{SP}/cl'; shutil.rmtree(cl+'/src'); shutil.copytree(f'{SP}/corp/own/src',cl+'/src')
for n,(f,l,c,x) in sorted(enumerate(sug),key=lambda s:(s[1][0],-s[1][1],-s[1][2],-s[0])):
    p=f'{cl}/{f}'; b=open(p,'rb').read().split(b'\n'); b[l-1]=b[l-1][:c-1]+f'@import("std").debug.probe({x}, {n}); '.encode()+b[l-1][c-1:]; open(p,'wb').write(b'\n'.join(b))
r=subprocess.run("grep -rl 'debug.probe' src | xargs sed -i '' 's/@import(\"std\").debug.probe(/@import(\"root_probe.zig\").probe(/g'",shell=True,cwd=cl)
pr='const std = @import("std");\npub var bad: [512]std.atomic.Value(bool) = @splat(.init(false));\npub var hit: [512]std.atomic.Value(bool) = @splat(.init(false));\npub fn probe(ok: bool, n: usize) void {\n    if (@inComptime()) return;\n    if (!hit[n].swap(true, .monotonic)) std.debug.print("HIT {d}\\n", .{n});\n    if (!ok and !bad[n].swap(true, .monotonic)) std.debug.print("BAD {d}\\n", .{n});\n}\n'
open(cl+'/src/root_probe.zig','w').write(pr); 
if os.path.isdir(cl+'/src/inet'): open(cl+'/src/inet/root_probe.zig','w').write('pub const probe = @import("../root_probe.zig").probe;\n')
b=subprocess.run(['mise','exec','--','zig','build','--release=safe'],cwd=cl,capture_output=True); print(b.stderr.decode()[:1500])
hit=set();bad=set()
import glob
runs=[['check','src'],['laws','src']]+[['check',c] for c in glob.glob(f'{SP}/../scratchpad/cl/tests/cases/*.zig')+glob.glob(f'{cl}/tests/cases/*.invalid')+glob.glob(f'{cl}/examples/**/*.zig',recursive=True)]+[['check',f] for f in glob.glob(f'{SP}/corp/lib/std/*.zig')[:12]]
for a in runs:
    e=subprocess.run([cl+'/zig-out/bin/zct']+a,cwd=f'{SP}/corp/own',capture_output=True).stderr.decode('utf8','replace')
    hit|={int(x) for x in re.findall(r'HIT (\d+)',e)}; bad|={int(x) for x in re.findall(r'BAD (\d+)',e)}
print(len(sug),'suggestions, reached',len(hit),'false for some call',len(bad))
for n in sorted(bad): print(sug[n])
