# rules_fuzz.py <zct> <seed> <files>: random functions over structs with rules. Lines with an error are taken out until zct has none; what is
# left must never trap, and every value must meet its rule wherever other code sees it, for any input that meets them.
import random,subprocess,sys,re,os,tempfile
z,seed,files=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
z=os.path.abspath(z); D=tempfile.mkdtemp(prefix=f'rules{seed}_')
LIB='''//@ check
const std = @import("std");
const assert = std.debug.assert;
const E = error{No};
const max = std.math.maxInt(usize);
//@ invariant |s| s.a <= s.b
//@ invariant |s| s.b <= s.buf.len
const R = struct {
    a: usize,
    b: usize,
    buf: []const u8,
    c: usize = 0,
    const none: R = .{ .a = 0, .b = 0, .buf = &.{} };
    fn look(self: *const R) usize { return self.buf[self.a..self.b].len; }
    fn shrink(self: *R) void { self.b = self.a; }
    fn clear(self: *R) void { self.a = 0; self.b = 0; }
    //@ ensures self.a == 0
    fn front(self: *R) void { self.a = 0; }
    fn full(self: *R) void { self.b = self.buf.len; }
    fn next(self: *R) ?u8 { if (self.a == self.b) return null; self.a += 1; return self.buf[self.a - 1]; }
    fn init(buf: []const u8) R { return .{ .a = 0, .b = buf.len, .buf = buf }; }
    fn fail(self: *R, c: bool) E!void { self.a = self.b; if (c) return error.No; self.a = 0; }
};
//@ invariant |s| s.lo <= s.hi and s.hi <= s.r.b
const P = struct {
    r: R,
    lo: usize = 0,
    hi: usize = 0,
    o: ?R = null,
    q: *R,
    fn look(self: *const P) usize { _ = self.r.look(); _ = self.q.look(); return self.r.buf[self.lo..self.hi].len; }
    //@ ensures self.lo == 0
    //@ ensures self.hi == 0
    fn zero(self: *P) void { self.lo = 0; self.hi = 0; }
    fn drop(self: *P) void { self.zero(); self.r.clear(); }
    fn max(self: *P) void { self.hi = self.r.b; }
};
//@ invariant |s| s.v <= s.w
const N = struct {
    v: usize,
    w: usize,
    next: *N,
    fn look(self: *const N) usize { assert(self.v <= 99999); return self.w - self.v; }
};
var state: R = .none;
fn nil(n: *usize) void { n.* = 0; }
//@ ensures n.* == 0
fn nilE(n: *usize) void { n.* = 0; }
//@ ensures n.* == v
fn put(n: *usize, v: usize) void { n.* = v; }
//@ ensures |_| n.* == v
fn putTry(n: *usize, v: usize, c: bool) E!void { n.* = 9; if (c) return error.No; n.* = v; }
//@ trusted
//@ ensures a.* == 0
//@ ensures b.* == 0
fn nil2(a: *usize, b: *usize) void { a.* = 0; b.* = 0; }
//@ trusted
//@ ensures a.* == 1
//@ ensures b.* == 2
fn set2(a: *usize, b: *usize) void { a.* = 1; b.* = 2; }
fn any2(a: *usize, b: *usize) void { a.* = 5; b.* = 3; }
fn two(x: *R, y: *R) void { x.a = x.b; y.a = 0; }
fn swap(x: *R, y: *R) void { const t = x.*; x.* = y.*; y.* = t; }
'''
L0=LIB.count('\n')
def gen(r,i):
    n=[0]
    rs=['r','s','xs[0]','xs[i]','p.r','q.r','t','arr[0]','arr[i]','p.q','u','r.*']
    ps=['p','q','w']
    def X(): return r.choice(rs)
    def Q(): return r.choice(ps)
    def B(): return r.choice(['c','d','!c'])
    def adr(x): return x if x in('r','p.q') else '&'+x if x!='r.*' else 'r'
    def val(x):
        y=X()
        return r.choice(['0','1','2','k',f'{x}.a',f'{x}.b',f'{x}.buf.len',f'{y}.a',f'{y}.b',f'{y}.buf.len',f'@min({x}.a, {y}.b)',f'@min({x}.buf.len, k)',f'@min({x}.b, k)',f'({x}.buf.len / 2)',f'{Q()}.hi',f'{Q()}.lo',f'{x}.look()',f'{y}.look()'])
    def buf(x): return r.choice(['m',f'{x}.buf','"ab"','&.{}',f'{X()}.buf',f'{x}.buf[0..{x}.b]',f'{x}.buf[{x}.a..]',f'm[0..0]'])
    def fld(x):
        k=r.randrange(8)
        if k<3: return f'{x}.a = {val(x)};'
        if k<6: return f'{x}.b = {val(x)};'
        if k<7: return f'{x}.buf = {buf(x)};'
        return f'{x}.c = {r.choice(["0","k",x+".a","@intFromBool(k > 1)","@intFromBool(k > 1)"])};'
    def look():
        x=X(); return r.choice([f'_ = {x}.look();',f'_ = {x}.look();',f'_ = {x}.buf[{x}.a..{x}.b].len;',f'_ = {Q()}.look();',f'_ = {x}.buf[{x}.b..].len;'])
    def lit(x): return f'{r.choice([".","R"])}{{ .a = {val(x)}, .b = {val(x)}, .buf = {buf(x)} }}'
    def stmt(d):
        k=r.randrange(44); x=X(); p=Q(); n[0]+=1; v=n[0]
        if k<3: return fld(x)
        if k<7: return fld(x)+'\n'+fld(x)
        if k==7: return fld(x)+'\n'+fld(x)+'\n'+fld(x)
        if k==8: return f'{x}.{r.choice("ab")} {r.choice(["+=","-="])} {r.choice(["1","2","k"])};'
        if k==9: return f'if ({x}.a < {x}.b) {x}.a += 1;'
        if k==10: return f'if ({x}.b < {x}.buf.len) {x}.b += {r.choice("112")};'
        if k==11: return f'if ({x}.b > {x}.a) {x}.b -= 1;'
        if k==12: return f'{x}.{r.choice(["shrink","clear","front","full"])}();'
        if k==13: return f'try {x}.fail({B()});'
        if k==14: return f'if ({x}.next()) |ch| {{\n_ = .{{ch}};\n{stmt(d+1)}\n}}' if d<2 else f'_ = {x}.next();'
        if k==15: return f'{r.choice(["nil","nilE"])}(&{x}.{r.choice("aabc")});'
        if k==16 and r.random()<.4: return f'{r.choice(["nil2","set2","any2"])}({", ".join(r.sample([f"&{x}.a",f"&{x}.b"],2))});'
        if k==16: return f'put(&{x}.{r.choice("ab")}, {val(x)});'
        if k==17: return f'try putTry(&{x}.{r.choice("ab")}, {val(x)}, {B()});'
        if k==18: return f'two({adr(x)}, {adr(X())});'
        if k==19: return f'swap({adr(x)}, {adr(X())});'
        if k==20: return f'if ({B()}) {{\n{stmt(d+1)}\n}} else {{\n{stmt(d+1)}\n}}' if d<2 else fld(x)
        if k==21: return f'for (0..2) |_| {{\n{stmt(d+1)}\n{look()}\n}}' if d<2 else fld(x)
        if k==22: return f'{x} = {X()};' if x not in('r','p.q') else f'{x}.* = {r.choice(["s","t","xs[0]"])};'
        if k==23: y=x if x not in('r','p.q') else x+'.*'; return f'{y} = {lit(x)};'
        if k==24: return f'{p}.{r.choice(["lo","hi"])} = {r.choice([val(p+".r"),p+".hi",p+".lo",p+".r.b"])};'
        if k==25: return f'{p}.lo = {r.choice(["0",p+".hi",p+".r.a",p+".r.b"])};\n{p}.hi = {r.choice(["0",p+".lo",p+".r.b"])};'
        if k==26: return f'{p}.hi = 0;\n{p}.lo = 0;\n{p}.r.{r.choice("ab")} = {val(p+".r")};'
        if k==27: return f'{p}.{r.choice(["zero","drop","max"])}();'
        if k==28: return f'{p}.o = {r.choice(["null",X(),lit(p+".r")])};' if x not in('r','p.q') else f'{p}.o = null;'
        if k==29: return f'if ({p}.o) |*o{v}| {{\n{fld(f"o{v}")}\n{look()}\n_ = o{v}.look();\n}}'
        if k==30: return f'{x}.a, {x}.b = .{{ {val(x)}, {val(x)} }};'
        if k==31: return f'{{\nvar z{v}: R = undefined;\nz{v}.c = 0;\nz{v}.a = {val("s")};\n{look() if r.random()<.5 else fld("s")}\nz{v}.b = {val("s") if r.random()<.7 else f"z{v}.look()"};\nz{v}.buf = {buf("s")};\n{r.choice([f"_ = z{v}.look();",f"r.* = z{v};",f"{p}.r = z{v};",f"z{v}.front();",f"swap(&z{v}, r);",f"_ = &z{v};"])}\n_ = z{v}.look();\n}}'
        if k==32: return f'defer {{\n{fld(x)}\n{fld(x)}\n}}' if d<2 else fld(x)
        if k==33: return f'if ({B()}) return;'
        if k==34: return f'if ({B()}) return error.No;'
        if k==35: return f'for (xs) |*e{v}| {{\n_ = e{v}.look();\n{fld(f"e{v}")}\n{fld(f"e{v}")}\n{look()}\n}}'
        if k==36: return f'{{\nvar y{v}: P = undefined;\ny{v}.o = null;\ny{v}.q = r;\ny{v}.r = {lit("s")};\n{fld(f"y{v}.r")}\ny{v}.lo = {val("s")};\ny{v}.hi = {r.choice([val("s"),f"y{v}.r.b",f"y{v}.lo"])};\n_ = y{v}.look();\n}}'
        if k==37:
            y=r.choice(['l','l.next','l.next.next']); f=[f'{y}.v = {r.choice(["0","9","l.v"])};',f'{y}.next = {r.choice(["j","j","j","l","l.next.next"])};',f'{y}.w = {r.choice(["max","9"])};']
            if r.random()<.3: r.shuffle(f)
            return '\n'.join(f)
        if k in(38,39): return '\n'.join(r.choice([f'{y}.v = {r.choice(["0","1","9","k","l.w","l.next.v",y+".w"])};',f'{y}.w = {r.choice(["0","9","max","max","k","l.v","l.next.w",y+".v","l.look()"])};',f'{y}.next = {r.choice(["l","l.next","l.next.next"])};']) for y in [r.choice(['l','l.next','l.next.next'])]*r.randrange(2,5))
        if k==40: return f'_ = {r.choice(["l","l.next","l.next.next"])}.look();'
        if k==41: return f'state.{r.choice("aabbc")} = {r.choice(["0","1","k","state.a","state.b","state.buf.len"])};\n_ = state.look();'
        if k==42: return f'{{\nconst h{v} = &{x}.{r.choice("aabc")};\nh{v}.* = {val(x)};\n{look()}\n}}'
        if k==43: return f'{x}.{r.choice("ab")} {r.choice(["+=","-="])} 1;\n{fld(x)}'
        return f'{x}.{r.choice("ab")} = {val(x)};\n{r.choice([f"try no({B()});",look(),f"if ({B()}) return;","{}",f"const gg{v} = {val(x)}; _ = &gg{v};"])}\n{x}.{r.choice("ab")} = {val(x)};'
    out=[]
    for _ in range(r.randrange(3,9)): out+=[stmt(0),look()]
    return f'''fn g{i}(p: *P, q: *P, r: *R, xs: []R, m: []const u8, t_: R, k: usize, i: usize, c: bool, d: bool, l: *N, j: *N) !void {{
    assert(xs.len == 2); assert(i < 2);
    var s: R = .init(m);
    var u: R = .none;
    var t = t_;
    var arr: [2]R = .{{ t, .none }};
    var w: P = .{{ .r = t, .q = r }};
    s.c = 0; t.c = 0; u.c = 0; w.o = null; arr[0].c = 0; _ = .{{ p, q, k, c, d, l, j }};
    '''+'\n    '.join(out)+'\n} //\nfn no(c: bool) E!void { if (c) return error.No; }\n'.replace('fn no(c: bool) E!void { if (c) return error.No; }\n','')
LIB+='fn no(c: bool) E!void { if (c) return error.No; }\n'; L0=LIB.count('\n')
R=random.Random(seed); N=40; tot=0; bad=[]; kept=gone=0; stub=0
main='''
fn ok(x: R) bool { return x.a <= x.b and x.b <= x.buf.len; }
fn okP(x: P) bool { return ok(x.r) and x.lo <= x.hi and x.hi <= x.r.b and ok(x.q.*) and (x.o == null or ok(x.o.?)); }
pub fn main(init: std.process.Init) !void {
    var it = init.minimal.args.iterate();
    _ = it.next();
    const i = try std.fmt.parseInt(usize, it.next().?, 10);
    var prng: std.Random.DefaultPrng = .init(i);
    const rnd = prng.random();
    const text = "hello";
    const G = struct { fn r(x: std.Random) R {
        const n = x.uintAtMost(usize, 4); const b = x.uintAtMost(usize, n);
        return .{ .buf = text[0..n], .b = b, .a = x.uintAtMost(usize, b) };
    } };
    for (0..400) |_| {
        var xs = [_]R{ G.r(rnd), G.r(rnd) };
        var one = G.r(rnd); var two_ = G.r(rnd);
        const rs = [_]*R{ &xs[0], &xs[1], &one, &two_ };
        var ps: [2]P = undefined;
        for (&ps) |*x| {
            const v = G.r(rnd); const hi = rnd.uintAtMost(usize, v.b);
            x.* = .{ .r = v, .hi = hi, .lo = rnd.uintAtMost(usize, hi), .q = rs[rnd.uintLessThan(usize, 4)], .o = if (rnd.boolean()) G.r(rnd) else null };
        }
        var ns: [3]N = undefined;
        for (&ns) |*x| { const w = rnd.uintAtMost(usize, 5); x.* = .{ .w = w, .v = rnd.uintAtMost(usize, w), .next = &ns[rnd.uintLessThan(usize, 3)] }; }
        const n = rnd.uintAtMost(usize, 4);
        all[i](&ps[0], &ps[rnd.uintLessThan(usize, 2)], rs[rnd.uintLessThan(usize, 4)], &xs, text[0..n], G.r(rnd), rnd.uintAtMost(usize, 3), rnd.uintLessThan(usize, 2), rnd.boolean(), rnd.boolean(), &ns[0], &ns[rnd.uintLessThan(usize, 3)]) catch {};
        for (ns) |x| if (x.v > x.w) @panic("rule of N");
        if (!ok(state)) @panic("rule of state");
        for (rs) |x| if (!ok(x.*)) @panic("rule of R");
        for (ps) |x| if (!okP(x)) @panic("rule of P");
    }
}
'''
T='const all = [_]*const fn (*P, *P, *R, []R, []const u8, R, usize, usize, bool, bool, *N, *N) anyerror!void{ '+', '.join(f'g{i}' for i in range(N))+' };'+main
for k in range(files):
    lines=(LIB+''.join(gen(R,i) for i in range(N))).split('\n'); path=f'{D}/a{k}.zig'; n0=sum(bool(l.strip()) for l in lines); rounds=0
    while True:
        rounds+=1; open(path,'w').write('\n'.join(lines))
        e=subprocess.run([z,'check','--borrows','warning',path],capture_output=True,text=True)
        if e.returncode not in(0,1): break
        hit={int(m[1]) for m in re.finditer(r'\.zig:(\d+):\d+: error: ',e.stderr)}
        if os.environ.get('IGN'): hit={h for h in hit if h>L0}
        if not hit: break
        if rounds>400: print('STUCK',path); sys.exit(1)
        for h in sorted(hit):
            if h<=L0: print('LIB',e.stderr[:600]); sys.exit(1)
            if lines[h-1].startswith('}') or lines[h-1].rstrip().endswith('{'):
                i=h-1
                while not lines[i].startswith('fn'): i-=1
                j=h-1
                while lines[j]!='} //': j+=1
                lines[i+1:j]=['_ = .{ p, q, r, xs, m, t_, k, i, c, d, l, j }; try no(c);']+['']*(j-i-2); stub+=1; continue
            lines[h-1]=''
    if e.returncode not in(0,1): print('CRASH',path,e.stderr[-300:]); continue
    n1=sum(bool(l.strip()) for l in lines); kept+=n1; gone+=n0-n1
    src='\n'.join(lines); fs=re.split(r'(?=^fn g\d+\()',src[len(LIB):],flags=re.M)[1:]
    while True:
        open(f'{D}/m{k}.zig','w').write('\n'.join(lines)+T)
        b=subprocess.run(['zig','build-exe','-ODebug',f'm{k}.zig','--name',f'm{k}'],cwd=D,capture_output=True,text=True)
        if not b.returncode: break
        ms=[(int(m[1]),m[2]) for m in re.finditer(r'm\d+\.zig:(\d+):\d+: error: (.*)',b.stderr)]
        ms=[(h,t) for h,t in ms if L0<h<=len(lines)]
        if not ms: print('BUILD',b.stderr[:1500]); sys.exit(1)
        for h,t in ms:
            i=h-1
            while not lines[i].startswith('fn'): i-=1
            j=h-1
            while lines[j]!='} //': j+=1
            if os.environ.get('V'): print(t,'|',lines[h-1])
            lines[i+1:j]=['_ = .{ p, q, r, xs, m, t_, k, i, c, d, l, j }; try no(c);']+['']*(j-i-2); stub+=1
    for i in range(N):
        tot+=1
        r=subprocess.run([f'{D}/m{k}',str(i)],capture_output=True,text=True)
        if r.returncode:
            bad.append((k,i)); print('FALSE',path,i,re.sub(r'\n.*','',r.stderr[r.stderr.find('panic'):][:200]))
            if len(bad)<4: print(fs[i]); print(r.stderr[:1500])
    os.remove(f'{D}/m{k}')
print(tot,'functions,',stub,'emptied,',len(bad),'fail when run;',kept,'lines kept,',gone,'taken out')
