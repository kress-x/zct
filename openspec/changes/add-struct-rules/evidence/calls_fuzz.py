# fuzz.py <zct> <seed> <files>: random callers of methods with contracts. A caller that zct has no error for must not panic for any input.
import random,subprocess,sys,re,os
z,seed,files=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
D=f'/tmp/zct_fuzz_{seed}_'+z.replace('/','_'); os.makedirs(D,exist_ok=True)
LIB='''//@ check
const std = @import("std");
const assert = std.debug.assert;
const E = error{No};
const S = struct {
    n: u8,
    m: u8 = 0,
    //@ ensures self.n == 1
    fn one(self: *S) void { self.n = 1; }
    //@ ensures self.n == v
    fn set(self: *S, v: u8) void { self.n = v; }
    //@ ensures |_| self.n == 2
    fn two(self: *S, c: bool) E!void { if (c) return error.No; self.n = 2; }
    //@ ensures |_| self.n == 3
    fn dirty(self: *S, c: bool) E!void { self.n = 0; if (c) return error.No; self.n = 3; }
    //@ ensures self.n <= 1
    fn low(self: *S, c: bool) ?u8 { self.n = 0; if (c) return null; self.n = 1; return 1; }
    //@ ensures |r| self.n == r
    fn get(self: *S, c: bool) ?u8 { if (c) return null; self.m = 1; return self.n; }
    //@ ensures |r| self.n == r
    //@ ensures self.m == 2
    fn both(self: *S, c: bool, d: bool) E!?u8 { if (d) return error.No; self.m = 2; if (c) return null; return self.n; }
    //@ ensures self.n == 1
    fn flip(self: *S) void { assert(self.n == 0); self.n = 1; }
    //@ ensures self.n >= 1
    fn inc(self: *S) void { assert(self.n < 9); self.n += 1; }
    fn need(self: *const S) u8 { assert(self.n == 1); return self.n; }
    //@ ensures |r| r == self.n
    fn read(self: *const S) u8 { return self.n; }
    fn wreck(self: *S) void { self.n = 7; self.m = 7; }
};
//@ ensures a.n == 1
fn pair(a: *S, b: *S) void { b.n = 5; a.n = 1; }
//@ ensures |r| b.n == r
fn copy(a: *const S, b: *S) u8 { const v = a.n; b.n = v; return v; }
const P = struct {
    s: S,
    k: u8 = 0,
    q: *S,
    //@ ensures self.s.n == 1
    fn deep(self: *P) void { self.s.one(); }
    fn far(self: *P) void { self.k = 4; self.q.one(); }
    //@ ensures |_| self.s.n == 2
    fn deepTry(self: *P, c: bool) E!void { try self.s.two(c); self.k = 1; }
};
'''
def gen(r,i):
    ss=['s','t','p.s','q.s','p.q','w','(&s)','q.q','arr[1]']; out=[]
    def S(): return r.choice(ss)
    def B(): return r.choice(['c','d','!c','false','true'])
    def adr(x): return x if x in('p.q','w','q.q','(&s)') else '&'+x
    def val(): return r.choice(['0','1','2','a',S()+'.n',S()+'.m','p.k','7'])
    def few(): return '\n'.join(r.sample(claims(),6))
    def stmt(d):
        k=r.randrange(24); x=S(); ind='    '
        if k==0: return f'{x}.one();'
        if k==1: return f'{x}.set({val()});'
        if k==2: return f'try {x}.two({B()});'
        if k==3: return f'{x}.dirty({B()}) catch {{\n{few()}\n{stmt(d+1)}\n{few()}\n}};' if d<2 else f'try {x}.dirty({B()});'
        if k==4: return f'_ = {x}.low({B()});'
        if k==5: return f'if ({x}.get({B()})) |r{d}| {{\n_ = .{{r{d}}};\n{few()}\n{stmt(d+1)}\nassert({S()}.n == r{d});\n}} else {{\n{few()}\n}}' if d<2 else f'_ = {x}.get({B()});'
        if k==6: return f'if (try {x}.both({B()}, {B()})) |r{d}| {{\n_ = .{{r{d}}};\nassert({x}.n == r{d});\n{few()}\n}} else {{\n{few()}\n{stmt(d+1)}\n}}' if d<2 else f'_ = try {x}.both({B()}, {B()});'
        if k==7: return f'if ({x}.n == 0) {x}.flip();'
        if k==8: return f'if ({x}.n < 9) {x}.inc();'
        if k==9: return f'if ({x}.n == 1) {{\n{stmt(d+1)}\n_ = {x}.need();\n}}' if d<2 else f'{x}.one();'
        if k==10: return f'pair({adr(S())}, {adr(S())});'
        if k==11: return f'_ = copy({adr(S())}, {adr(S())});'
        if k==12: return f'{r.choice(["p","q"])}.{r.choice(["deep","far"])}();'
        if k==13: return f'try {r.choice(["p","q"])}.deepTry({B()});'
        if k==14: return f'{x}.{r.choice("nm")} = {val()};'
        if k==15: return f'{x}.wreck();'
        if k==16: return f'{{\nconst z{d} = {x}.two({B()}); _ = &z{d};\n{stmt(d+1)}\ntry z{d};\n}}' if d<2 else f'{x}.one();'
        if k==17: return f'w = {adr(r.choice(["s","t","p.s","arr[0]"]) if r.random()<.3 else "u")};'
        if k==18: return f'if ({B()}) {{\n{stmt(d+1)}\n}} else {{\n{stmt(d+1)}\n}}' if d<2 else f'{x}.one();'
        if k==19: return f'for (0..2) |_| {{\n{stmt(d+1)}\n}}' if d<2 else f'{x}.set(1);'
        if k==20: return f'p.s = {r.choice(["s","t",".{ .n = 1 }"])};'
        if k==21: return f'{{\nconst z{d} = {x}.get({B()}); _ = &z{d};\n{stmt(d+1)}\nif (z{d}) |v{d}| assert({x}.n == v{d});\n}}' if d<2 else f'{x}.one();'
        if k==22: return f'defer {x}.{r.choice(["one","wreck"])}();'
        return f'assert({x}.n == {x}.read());'
    def claims():
        o=[]
        for y in ['s','t','p.s','p.q','w','arr[1]','q.s']:
            for v in r.sample(['0','1','2','3','7','a','s.n','t.n','p.s.n'],3): o.append(f'assert({y}.n == {v});')
            o.append(f'assert({y}.m == {r.choice("0127")});'); o.append(f'assert({y}.n {r.choice(["<=","!=",">="])} {r.choice("0123")});')
        o.append(f'assert(p.k == {r.choice("0147")});'); return o
    out=[]
    for _ in range(r.randrange(1,6)): out+=[stmt(0)]+r.sample(claims(),14)
    y=S(); last=r.choice([f'assert({y}.n == {val()});',f'assert({y}.n <= {r.choice("0123")});',f'_ = {y}.need();',f'if ({y}.n == 0) {y}.flip();\n    assert({y}.n >= 1);',f'assert({y}.m == {r.choice("0127")});',f'assert(p.k == {r.choice("0147")});'])
    esc=r.random()<.4
    return f'''fn g{i}(a: u8, c: bool, d: bool) !void {{
    var s: S = .{{ .n = 0 }};
    var t: S = .{{ .n = a }};
    var arr: [2]S = .{{ .{{ .n = 1 }}, .{{ .n = 0 }} }};
    var u: S = .{{ .n = 3 }};
    var w: *S = &{'t' if esc else 'u'};
    var p: P = .{{ .s = .{{ .n = 0 }}, .q = &{r.choice(["s","t","arr[0]"]) if esc else "u"} }};
    const q: *P = &p;
    s.m = 0; t.m = 0; u.m = 0; arr[0].m = 0; w = w; _ = .{{ q, a, c, d }};
    '''+'\n    '.join(out)+'\n} //\n'
R=random.Random(seed); N=40; claims_=0; tot=clean=reached=0; bad=[]
for k in range(files):
    fs=[gen(R,i) for i in range(N)]
    src=LIB+''.join(fs)
    path=f'{D}/a{k}.zig'
    main='const all = [_]*const fn (u8, bool, bool) anyerror!void{ '+', '.join(f'g{i}' for i in range(N))+' };\npub fn main(init: std.process.Init) !void {\n    var it = init.minimal.args.iterate();\n    _ = it.next();\n    const i = try std.fmt.parseInt(usize, it.next().?, 10);\n    for ([_]u8{ 0, 1, 2, 7, 255 }) |a| for ([_]bool{ false, true }) |c| for ([_]bool{ false, true }) |d| {\n        all[i](a, c, d) catch continue;\n    };\n}\n'
    lines=src.split('\n'); L0=LIB.count('\n'); rounds=0
    while True:
        rounds+=1; open(path,'w').write('\n'.join(lines))
        e=subprocess.run([z,'check','--borrows','warning','--no-notes',path] if 0 else [z,'check','--borrows','warning',path],capture_output=True,text=True)
        if e.returncode not in(0,1): break
        hit={int(m[1]) for m in re.finditer(r'\.zig:(\d+):\d+: error: ',e.stderr)}
        if os.environ.get('IGN'): hit={h for h in hit if h>L0}
        if not hit: break
        if rounds>300: print('STUCK',path); sys.exit(1)
        for h in sorted(hit):
            assert h>L0,('LIB',e.stderr[:500])
            if lines[h-1].startswith('}') or lines[h-1].rstrip().endswith('{'):
                i=h-1
                while not lines[i].startswith('fn'): i-=1
                j=h-1
                while lines[j]!='} //': j+=1
                lines[i+1:j]=['_ = .{ a, c, d };']+['']*(j-i-2); continue
            lines[h-1]=''
    src='\n'.join(lines); err=set(); kept=sum('assert(' in l for l in lines[L0:]); claims_+=kept; fs=re.split(r'(?=^fn g\d+\()',src[len(LIB):],flags=re.M)[1:]
    if e.returncode not in(0,1): print('CRASH',path,e.stderr[-300:]); continue
    open(f'{D}/m{k}.zig','w').write(src+main)
    b=subprocess.run(['zig','build-exe','-ODebug',f'm{k}.zig','--name',f'm{k}'],cwd=D,capture_output=True,text=True)
    if b.returncode: print('BUILD',b.stderr[:1500]); sys.exit(1)
    for i in range(N):
        tot+=1
        if i in err: continue
        clean+=1
        r=subprocess.run([f'{D}/m{k}',str(i)],capture_output=True,text=True)
        if r.returncode: bad.append((k,i)); print('FALSE',path,i); print(fs[i])
    os.remove(f'{D}/m{k}')
print(tot,'callers,',clean,'without an error,',len(bad),'of those fail when run;',claims_,'lines with an assert left')
