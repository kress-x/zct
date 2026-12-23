// The untouched checker.c, plus two heavy kinds built from its own term makers, plus a flattener.
#ifdef _MSC_VER
#include <time.h>
#define CLOCK_MONOTONIC 0
static int clock_gettime(int c, struct timespec *t) { return !timespec_get(t, TIME_UTC); }
#endif
#define main orig_main
#include "checker.c"
#undef main
#include "node.h"
static T *loop(int k, int n) { return rec(lam(k0(Nat)), k0(Zero), lam(lam(k ? loop(k - 1, n) : v(0))), num(n)); }
static T *dup(int k) { T *x = v(0); while (k--) x = app(ann(lam(app(app(v(2), v(0)), v(0))), nn()), x); return x; }
// load 0: checker.c's mix. 1: one in 1,000 is a four times nested loop, allocates a lot. 2: one in 1,000 compares
// a value whose parts are shared, so it walks 2^k parts and allocates little.
static T *pick(int load, int i) {
  if (load && i % 1000 == 50) {
    if (load == 1) return ann(k0(Refl), eqn(loop(3, LOOP_N), num(i / 1000 % 2)));
    return ann(lam(lam(k0(Refl))), pi(pi(k0(Nat), nn()), pi(k0(Nat), eqn(dup(DUP_K), dup(DUP_K)))));
  }
  return def(i % 12, 2 + i / 12 % 4);
}
void orig_init(void) { if (!arena) arena = malloc(CAP); }
int orig_verdict(int load, int i) {
  top = arena;
  stepTy = pi(app(v(1), v(0)), app(v(2), succ(v(1))));
  int r = infer(pick(load, i), 0, 0, 0, 100) != 0;
  if ((size_t)(top - arena) > peak) peak = top - arena;
  return r;
}
size_t orig_peak(void) { size_t p = peak; peak = 0; return p; }
static uint32_t put(T *t, Node *o, uint32_t at) {
  uint32_t end = at + 1; T *k[4] = {t->a, t->b, t->c, t->d};
  Node *n = o + at; n->t = t->t; n->i = t->i;
  for (int j = 0; j < 4; j++) { n->ch[j] = 0; if (k[j]) { n->ch[j] = end - at; end = put(k[j], o, end); } }
  return end;
}
uint32_t flat_const(Node *o) { top = arena; put(k0(Typ), o, 0); return put(pi(app(v(1), v(0)), app(v(2), succ(v(1)))), o, 1); }
uint32_t flat_def(int load, int i, Node *o, uint32_t at) { top = arena; return put(pick(load, i), o, at); }
