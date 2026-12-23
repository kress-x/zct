// Same algorithm as checker.bend, one thread. Differences: terms and values are
// shared through pointers, && and early returns skip work, arena reset per definition.
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
typedef enum { Var, App, Lam, Pi, Succ, Zero, Nat, Typ, Rec, Eq, Refl, Ann, Err } Tag;
typedef struct T { Tag t; int i; struct T *a, *b, *c, *d; } T;
typedef struct L L;
typedef struct V { Tag t; int i; struct V *a, *b, *c, *d; L *e; T *body; } V;
struct L { V *h; L *t; };
static char *arena, *top; static size_t peak;
#define CAP (64ul << 20)
static void *al(size_t n) { char *p = top; top += n; if (top > arena + CAP) { puts("OOM"); exit(1); } return p; }
static T *mk(Tag t, int i, T *a, T *b, T *c, T *d) { T *r = al(sizeof *r); *r = (T){t, i, a, b, c, d}; return r; }
static V *mv(Tag t, int i, V *a, V *b, V *c, V *d) { V *r = al(sizeof *r); *r = (V){t, i, a, b, c, d, 0, 0}; return r; }
static V *clo(Tag t, V *a, L *e, T *b) { V *r = mv(t, 0, a, 0, 0, 0); r->e = e; r->body = b; return r; }
static L *cons(V *h, L *t) { L *r = al(sizeof *r); r->h = h; r->t = t; return r; }
static V *v0(Tag t) { return mv(t, 0, 0, 0, 0, 0); }
static V *var(int k) { return mv(Var, k, 0, 0, 0, 0); }
static V *nth(L *l, int i) { for (; l; l = l->t, i--) if (!i) return l->h; return v0(Err); }
static V *eval(T *t, L *e, int fu);
static V *beta(int fu, V *f, V *a) { return fu ? eval(f->body, cons(a, f->e), fu - 1) : v0(Err); }
static int neutral(V *v) { return v->t == Var || v->t == App || v->t == Rec; }
static V *apply(V *f, V *a, int fu) {
  if (f->t == Lam) return beta(fu, f, a);
  return neutral(f) ? mv(App, 0, f, a, 0, 0) : v0(Err);
}
static V *recur(V *n, V *p, V *z, V *s, int fu) {
  if (n->t == Zero) return z;
  if (n->t == Succ) { if (!fu) return v0(Err); fu--; return apply(apply(s, n->a, fu), recur(n->a, p, z, s, fu), fu); }
  return neutral(n) ? mv(Rec, 0, p, z, s, n) : v0(Err);
}
static V *eval(T *t, L *e, int fu) {
  switch (t->t) {
    case Var: return nth(e, t->i);
    case App: { V *f = eval(t->a, e, fu); return apply(f, eval(t->b, e, fu), fu); }
    case Lam: return clo(Lam, 0, e, t->a);
    case Pi: return clo(Pi, eval(t->a, e, fu), e, t->b);
    case Succ: return mv(Succ, 0, eval(t->a, e, fu), 0, 0, 0);
    case Rec: { V *n = eval(t->d, e, fu), *p = eval(t->a, e, fu), *z = eval(t->b, e, fu); return recur(n, p, z, eval(t->c, e, fu), fu); }
    case Eq: { V *x = eval(t->a, e, fu), *y = eval(t->b, e, fu); return mv(Eq, 0, x, y, eval(t->c, e, fu), 0); }
    case Ann: return eval(t->a, e, fu);
    default: return v0(t->t);
  }
}
static int conv(int fu, int k, V *a, V *b) {
  if (!fu) return 0;
  fu--;
  if (a->t == Lam && b->t == Lam) return conv(fu, k + 1, beta(fu, a, var(k)), beta(fu, b, var(k)));
  if (a->t == Lam && neutral(b)) return conv(fu, k + 1, mv(App, 0, b, var(k), 0, 0), beta(fu, a, var(k)));
  if (b->t == Lam && neutral(a)) return conv(fu, k + 1, mv(App, 0, a, var(k), 0, 0), beta(fu, b, var(k)));
  if (a->t != b->t) return 0;
  switch (a->t) {
    case Var: return a->i == b->i;
    case App: return conv(fu, k, a->a, b->a) && conv(fu, k, a->b, b->b);
    case Pi: return conv(fu, k, a->a, b->a) && conv(fu, k + 1, beta(fu, a, var(k)), beta(fu, b, var(k)));
    case Succ: return conv(fu, k, a->a, b->a);
    case Rec: return conv(fu, k, a->a, b->a) && conv(fu, k, a->b, b->b) && conv(fu, k, a->c, b->c) && conv(fu, k, a->d, b->d);
    case Eq: return conv(fu, k, a->a, b->a) && conv(fu, k, a->b, b->b) && conv(fu, k, a->c, b->c);
    case Err: return 0;
    default: return 1;
  }
}
static V *infer(T *t, int k, L *c, L *e, int fu);
static int check(T *t, V *ty, int k, L *c, L *e, int fu) {
  if (t->t == Lam) return ty->t == Pi && check(t->a, beta(fu, ty, var(k)), k + 1, cons(ty->a, c), cons(var(k), e), fu);
  if (t->t == Refl) return ty->t == Eq && conv(fu, k, ty->b, ty->c);
  V *v = infer(t, k, c, e, fu);
  return v && conv(fu, k, v, ty);
}
static T *stepTy;
static V *infer(T *t, int k, L *c, L *e, int fu) {
  switch (t->t) {
    case Var: return nth(c, t->i);
    case App: { V *f = infer(t->a, k, c, e, fu); if (!f || f->t != Pi || !check(t->b, f->a, k, c, e, fu)) return 0; return beta(fu, f, eval(t->b, e, fu)); }
    case Pi: if (!check(t->a, v0(Typ), k, c, e, fu)) return 0;
      return check(t->b, v0(Typ), k + 1, cons(eval(t->a, e, fu), c), cons(var(k), e), fu) ? v0(Typ) : 0;
    case Succ: return check(t->a, v0(Nat), k, c, e, fu) ? v0(Nat) : 0;
    case Zero: return v0(Nat);
    case Nat: case Typ: return v0(Typ);
    case Rec: {
      if (!check(t->a, clo(Pi, v0(Nat), 0, mk(Typ, 0, 0, 0, 0, 0)), k, c, e, fu)) return 0;
      V *p = eval(t->a, e, fu);
      if (!check(t->d, v0(Nat), k, c, e, fu) || !check(t->b, apply(p, v0(Zero), fu), k, c, e, fu)
          || !check(t->c, clo(Pi, v0(Nat), cons(p, 0), stepTy), k, c, e, fu)) return 0;
      return apply(p, eval(t->d, e, fu), fu); }
    case Eq: { if (!check(t->a, v0(Typ), k, c, e, fu)) return 0; V *v = eval(t->a, e, fu);
      return check(t->b, v, k, c, e, fu) && check(t->c, v, k, c, e, fu) ? v0(Typ) : 0; }
    case Ann: { if (!check(t->b, v0(Typ), k, c, e, fu)) return 0; V *v = eval(t->b, e, fu); return check(t->a, v, k, c, e, fu) ? v : 0; }
    default: return 0;
  }
}
#define v(n) mk(Var, n, 0, 0, 0, 0)
#define app(f, x) mk(App, 0, f, x, 0, 0)
#define lam(b) mk(Lam, 0, b, 0, 0, 0)
#define pi(a, b) mk(Pi, 0, a, b, 0, 0)
#define succ(n) mk(Succ, 0, n, 0, 0, 0)
#define k0(t) mk(t, 0, 0, 0, 0, 0)
#define ann(t, u) mk(Ann, 0, t, u, 0, 0)
#define eqn(a, b) mk(Eq, 0, k0(Nat), a, b, 0)
#define rec(p, z, s, n) mk(Rec, 0, p, z, s, n)
static T *wrap(int n, T *x) { while (n--) x = succ(x); return x; }
static T *num(int n) { return wrap(n, k0(Zero)); }
static T *add(T *a, T *b) { return rec(lam(k0(Nat)), b, lam(lam(succ(v(0)))), a); }
static T *idTy(void) { return pi(k0(Typ), pi(v(0), v(1))); }
static T *nn(void) { return pi(k0(Nat), k0(Nat)); }
static T *two(void) { return ann(lam(lam(lam(app(v(1), app(v(1), v(0)))))), pi(k0(Typ), pi(pi(v(0), v(1)), pi(v(1), v(2))))); }
static T *twotwo(int q) { return app(app(app(app(two(), nn()), app(two(), k0(Nat))), lam(succ(v(0)))), num(q)); }
static T *def(int kind, int q) {
  switch (kind) {
    case 0: return ann(lam(lam(v(0))), idTy());
    case 1: return ann(lam(lam(v(1))), idTy());
    case 2: return ann(k0(Refl), eqn(add(num(q), num(2)), num(q + 2)));
    case 3: return ann(k0(Refl), eqn(add(num(q), num(2)), num(q + 3)));
    case 4: return ann(k0(Refl), eqn(twotwo(q), num(q + 4)));
    case 5: return ann(k0(Refl), eqn(twotwo(q), num(q + 5)));
    case 6: return ann(lam(app(app(v(0), idTy()), v(0))), pi(idTy(), idTy()));
    case 7: return ann(lam(app(v(0), v(0))), nn());
    case 8: return ann(lam(k0(Refl)), pi(nn(), mk(Eq, 0, nn(), v(0), lam(app(v(1), v(0))), 0)));
    case 9: return ann(lam(k0(Refl)), pi(k0(Nat), eqn(add(v(0), k0(Zero)), v(0))));
    case 10: return ann(lam(k0(Refl)), pi(k0(Nat), eqn(add(num(q), v(0)), wrap(q, v(0)))));
    default: return ann(num(q), rec(lam(k0(Typ)), k0(Nat), lam(lam(k0(Typ))), k0(Zero)));
  }
}
static int verdict(int i) {
  top = arena;
  stepTy = pi(app(v(1), v(0)), app(v(2), succ(v(1))));
  int r = infer(def(i % 12, 2 + i / 12 % 4), 0, 0, 0, 100) != 0;
  if ((size_t)(top - arena) > peak) peak = top - arena;
  return r;
}
int main(int argc, char **argv) {
  arena = malloc(CAP);
  int n = argc > 1 ? atoi(argv[1]) : 0, ok = 0;
  if (!n) { for (int i = 0; i < 48; i++) printf("%d%s", verdict(i), i % 12 == 11 ? "\n" : ""); return 0; }
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  for (int i = 0; i < n; i++) ok += verdict(i);
  clock_gettime(CLOCK_MONOTONIC, &b);
  printf("%d %.6f s, arena peak %zu bytes per definition\n", ok, (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e9, peak);
}
