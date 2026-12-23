// Cost of one heavy definition against the mean of the plain ones, in checker.c.
#include "orig.c"
static double ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e9 + t.tv_nsec; }
int main(void) {
  orig_init(); int s = 0; double a = ns(); for (int i = 0; i < 100000; i++) s += orig_verdict(0, i); double p = (ns() - a) / 1e5;
  for (int l = 1; l < 3; l++) { orig_peak(); a = ns(); for (int r = 0; r < 200; r++) s += orig_verdict(l, 50 + 1000 * (r % 2)); double h = (ns() - a) / 200; printf("load %d heavy %.0f ns = %.0f x plain %.0f ns, verdicts %d %d, peak %zu\n", l, h, h / p, p, orig_verdict(l, 50), orig_verdict(l, 1050), orig_peak()); }
}
