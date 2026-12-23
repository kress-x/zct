// checker.c's algorithm for CPU and GPU. Terms: flat nodes. Values: 24 bytes, 32-bit indices into an arena.
#pragma once
#include "node.h"
#ifdef __CUDACC__
#define HD __host__ __device__
#else
#define HD
#endif
enum { Var, App, Lam, Pi, Succ, Zero, Nat, Typ, Rec, Eq, Refl, Ann, Err };
typedef uint32_t R; // value or list: index in 8-byte units. 0 = none, also an Err node, so reading it is harmless
struct V { uint32_t t, i; R a, b, c, d; }; // Lam and Pi keep their environment in b and their body in c
struct L { R h, t; };
constexpr R ERR = 3; constexpr uint32_t FIRST = 6, TYPT = 0, STEPT = 1;
struct Ctx {
  char *base; uint32_t top, cap; bool gave; const Node *nodes;
#ifdef __CUDACC__
  char *stk0; uint32_t stkLim, stkMax;
#endif
};
HD inline V &val(Ctx &c, R r) { return *(V *)(c.base + (size_t)r * 8); }
HD inline L &lst(Ctx &c, R r) { return *(L *)(c.base + (size_t)r * 8); }
HD inline bool out(Ctx &c) { // gave up, or on the GPU: stack nearly used up
#ifdef __CUDA_ARCH__
  volatile char probe; uint32_t used = (uint32_t)(c.stk0 - (char *)&probe);
  if (used > c.stkMax) c.stkMax = used;
  if (used > c.stkLim) c.gave = true;
#endif
  return c.gave;
}
HD inline R al(Ctx &c, uint32_t n) { if (c.top + n > c.cap) { c.gave = true; return 0; } R r = c.top; c.top += n; return r; }
HD inline R mv(Ctx &c, uint32_t t, uint32_t i = 0, R a = 0, R b = 0, R d = 0, R e = 0) { R r = al(c, 3); if (!r) return ERR; val(c, r) = V{t, i, a, b, d, e}; return r; }
HD inline R cons(Ctx &c, R h, R t) { R r = al(c, 1); if (r) lst(c, r) = L{h, t}; return r; }
HD inline R var(Ctx &c, int k) { return mv(c, Var, k); }
HD inline R nth(Ctx &c, R l, int i) { for (; l; l = lst(c, l).t, i--) if (!i) return lst(c, l).h; return mv(c, Err); }
HD inline uint32_t kid(Ctx &c, uint32_t t, int k) { return t + c.nodes[t].ch[k]; }
HD R eval(Ctx &c, uint32_t t, R e, int fu);
HD inline R beta(Ctx &c, int fu, R f, R a) { if (!fu) return mv(c, Err); V v = val(c, f); return eval(c, v.c, cons(c, a, v.b), fu - 1); }
HD inline bool neutral(uint32_t t) { return t == Var || t == App || t == Rec; }
HD inline R apply(Ctx &c, R f, R a, int fu) {
  uint32_t t = val(c, f).t;
  if (t == Lam) return beta(c, fu, f, a);
  return neutral(t) ? mv(c, App, 0, f, a) : mv(c, Err);
}
HD R recur(Ctx &c, R n, R p, R z, R s, int fu) {
  if (out(c)) return ERR;
  V v = val(c, n);
  if (v.t == Zero) return z;
  if (v.t == Succ) { if (!fu) return mv(c, Err); fu--; R f = apply(c, s, v.a, fu); return apply(c, f, recur(c, v.a, p, z, s, fu), fu); }
  return neutral(v.t) ? mv(c, Rec, 0, p, z, s, n) : mv(c, Err);
}
HD R eval(Ctx &c, uint32_t t, R e, int fu) {
  if (out(c)) return ERR;
  const uint32_t tag = c.nodes[t].t;
  switch (tag) {
    case Var: return nth(c, e, c.nodes[t].i);
    case App: { R f = eval(c, kid(c, t, 0), e, fu); return apply(c, f, eval(c, kid(c, t, 1), e, fu), fu); }
    case Lam: return mv(c, Lam, 0, 0, e, kid(c, t, 0));
    case Pi: { R a = eval(c, kid(c, t, 0), e, fu); return mv(c, Pi, 0, a, e, kid(c, t, 1)); }
    case Succ: { R a = eval(c, kid(c, t, 0), e, fu); return mv(c, Succ, 0, a); }
    case Rec: { R n = eval(c, kid(c, t, 3), e, fu), p = eval(c, kid(c, t, 0), e, fu), z = eval(c, kid(c, t, 1), e, fu); return recur(c, n, p, z, eval(c, kid(c, t, 2), e, fu), fu); }
    case Eq: { R x = eval(c, kid(c, t, 0), e, fu), y = eval(c, kid(c, t, 1), e, fu); R w = eval(c, kid(c, t, 2), e, fu); return mv(c, Eq, 0, x, y, w); }
    case Ann: return eval(c, kid(c, t, 0), e, fu);
    default: return mv(c, tag);
  }
}
HD bool conv(Ctx &c, int fu, int k, R x, R y) {
  if (!fu || out(c)) return false;
  fu--;
  V a = val(c, x), b = val(c, y);
  if (a.t == Lam && b.t == Lam) { R l = beta(c, fu, x, var(c, k)); return conv(c, fu, k + 1, l, beta(c, fu, y, var(c, k))); }
  if (a.t == Lam && neutral(b.t)) { R l = mv(c, App, 0, y, var(c, k)); return conv(c, fu, k + 1, l, beta(c, fu, x, var(c, k))); }
  if (b.t == Lam && neutral(a.t)) { R l = mv(c, App, 0, x, var(c, k)); return conv(c, fu, k + 1, l, beta(c, fu, y, var(c, k))); }
  if (a.t != b.t) return false;
  switch (a.t) {
    case Var: return a.i == b.i;
    case App: return conv(c, fu, k, a.a, b.a) && conv(c, fu, k, a.b, b.b);
    case Pi: { if (!conv(c, fu, k, a.a, b.a)) return false; R l = beta(c, fu, x, var(c, k)); return conv(c, fu, k + 1, l, beta(c, fu, y, var(c, k))); }
    case Succ: return conv(c, fu, k, a.a, b.a);
    case Rec: return conv(c, fu, k, a.a, b.a) && conv(c, fu, k, a.b, b.b) && conv(c, fu, k, a.c, b.c) && conv(c, fu, k, a.d, b.d);
    case Eq: return conv(c, fu, k, a.a, b.a) && conv(c, fu, k, a.b, b.b) && conv(c, fu, k, a.c, b.c);
    case Err: return false;
    default: return true;
  }
}
HD R infer(Ctx &c, uint32_t t, int k, R g, R e, int fu);
HD bool check(Ctx &c, uint32_t t, R ty, int k, R g, R e, int fu) {
  if (out(c)) return false;
  const uint32_t tag = c.nodes[t].t;
  V y = val(c, ty);
  if (tag == Lam) {
    if (y.t != Pi) return false;
    R b = beta(c, fu, ty, var(c, k)), g2 = cons(c, y.a, g);
    return check(c, kid(c, t, 0), b, k + 1, g2, cons(c, var(c, k), e), fu);
  }
  if (tag == Refl) return y.t == Eq && conv(c, fu, k, y.b, y.c);
  R v = infer(c, t, k, g, e, fu);
  return v && conv(c, fu, k, v, ty);
}
HD R infer(Ctx &c, uint32_t t, int k, R g, R e, int fu) {
  if (out(c)) return 0;
  switch (c.nodes[t].t) {
    case Var: return nth(c, g, c.nodes[t].i);
    case App: { R f = infer(c, kid(c, t, 0), k, g, e, fu); if (!f || val(c, f).t != Pi || !check(c, kid(c, t, 1), val(c, f).a, k, g, e, fu)) return 0; return beta(c, fu, f, eval(c, kid(c, t, 1), e, fu)); }
    case Pi: { if (!check(c, kid(c, t, 0), mv(c, Typ), k, g, e, fu)) return 0;
      R g2 = cons(c, eval(c, kid(c, t, 0), e, fu), g), e2 = cons(c, var(c, k), e);
      return check(c, kid(c, t, 1), mv(c, Typ), k + 1, g2, e2, fu) ? mv(c, Typ) : 0; }
    case Succ: return check(c, kid(c, t, 0), mv(c, Nat), k, g, e, fu) ? mv(c, Nat) : 0;
    case Zero: return mv(c, Nat);
    case Nat: case Typ: return mv(c, Typ);
    case Rec: {
      R nat = mv(c, Nat);
      if (!check(c, kid(c, t, 0), mv(c, Pi, 0, nat, 0, TYPT), k, g, e, fu)) return 0;
      R p = eval(c, kid(c, t, 0), e, fu);
      if (!check(c, kid(c, t, 3), mv(c, Nat), k, g, e, fu) || !check(c, kid(c, t, 1), apply(c, p, mv(c, Zero), fu), k, g, e, fu)) return 0;
      nat = mv(c, Nat);
      if (!check(c, kid(c, t, 2), mv(c, Pi, 0, nat, cons(c, p, 0), STEPT), k, g, e, fu)) return 0;
      return apply(c, p, eval(c, kid(c, t, 3), e, fu), fu); }
    case Eq: { if (!check(c, kid(c, t, 0), mv(c, Typ), k, g, e, fu)) return 0; R v = eval(c, kid(c, t, 0), e, fu);
      return check(c, kid(c, t, 1), v, k, g, e, fu) && check(c, kid(c, t, 2), v, k, g, e, fu) ? mv(c, Typ) : 0; }
    case Ann: { if (!check(c, kid(c, t, 1), mv(c, Typ), k, g, e, fu)) return 0; R v = eval(c, kid(c, t, 1), e, fu); return check(c, kid(c, t, 0), v, k, g, e, fu) ? v : 0; }
    default: return 0;
  }
}
enum { FAILS, PASSES, GAVE_UP };
HD inline void ctx_init(Ctx &c, const Node *nodes, char *arena, size_t bytes) {
  c.base = arena; c.cap = (uint32_t)(bytes / 8); c.nodes = nodes; c.gave = false; c.top = FIRST;
  val(c, 0) = V{Err, 0, 0, 0, 0, 0}; val(c, ERR) = V{Err, 0, 0, 0, 0, 0};
}
HD inline uint8_t verdict(Ctx &c, uint32_t root) {
  c.top = FIRST; c.gave = false;
  R r = infer(c, root, 0, 0, 0, 100);
  return c.gave ? GAVE_UP : r ? PASSES : FAILS;
}
