#include "core.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <string>
#include <thread>
#include <vector>
extern "C" { void orig_init(void); int orig_verdict(int, int); size_t orig_peak(void); uint32_t flat_const(Node *); uint32_t flat_def(int, int, Node *, uint32_t); }
static double now() { return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
static const int RUNS = 5;
struct Times { double v[RUNS]; void show(const char *name, int load, int n, const char *extra = "") {
  std::sort(v, v + RUNS); printf("load%d N=%-8d %-26s min %9.3f  median %9.3f  max %9.3f ms  %s\n", load, n, name, v[0], v[RUNS / 2], v[RUNS - 1], extra); fflush(stdout); } };
static const size_t CPU_ARENA = 64u << 20;
static std::vector<char *> arenas;
static uint32_t cpuPeak;
// Worker threads that already run and sleep between jobs, so that starting them is not timed.
struct Pool {
  std::vector<std::thread> t; std::function<void(int)> job; std::atomic<uint32_t> epoch{0}, left{0}; int used = 0;
  void start(int n) { for (int w = 1; w < n; w++) t.emplace_back([this, w] { uint32_t seen = 0; for (;;) { epoch.wait(seen); seen = epoch; if (w < used) job(w); if (left.fetch_sub(1) == 1) left.notify_all(); } }); for (auto &x : t) x.detach(); }
  void run(int n, std::function<void(int)> f) { job = std::move(f); used = n; left = (uint32_t)t.size(); epoch++; epoch.notify_all(); job(0); for (uint32_t l; (l = left);) left.wait(l); }
};
static Pool pool_;
// checks n definitions (all, or those in idx) on nt CPU threads
static void cpu(const Node *nodes, const uint32_t *offs, const uint32_t *idx, uint32_t n, uint8_t *res, int nt) {
  std::atomic<uint32_t> next{0}, peak{0}; const uint32_t step = idx ? 1 : 64;
  auto work = [&](int w) {
    Ctx c; ctx_init(c, nodes, arenas[w], CPU_ARENA); uint32_t pk = 0;
    for (;;) { uint32_t s = next.fetch_add(step); if (s >= n) break;
      for (uint32_t j = s; j < std::min(n, s + step); j++) { uint32_t i = idx ? idx[j] : j; res[i] = verdict(c, offs[i]); pk = std::max(pk, c.top); } }
    uint32_t o = peak; while (o < pk && !peak.compare_exchange_weak(o, pk)) {}
  };
  if (nt == 1) work(0); else pool_.run(nt, work);
  cpuPeak = peak * 8;
}
#ifdef __CUDACC__
#include <cuda_runtime.h>
#define CK(x) do { cudaError_t e_ = (x); if (e_ != cudaSuccess) { printf("CUDA error line %d: %s\n", __LINE__, cudaGetErrorString(e_)); exit(1); } } while (0)
struct Stat { uint32_t next, arena, stack; };
// queue: each thread takes the next definition when it is done. Otherwise one definition per thread and launch.
__global__ void kern(const Node *nodes, const uint32_t *offs, const uint32_t *idx, uint32_t from, uint32_t n, uint8_t *res, char *pool, size_t A, uint32_t stkLim, Stat *st, bool queue, uint32_t stride) {
  uint32_t tid = blockIdx.x * blockDim.x + threadIdx.x;
  if (tid % stride) return; // stride 32: one working thread per warp, so that heavy definitions do not wait for each other
  tid /= stride;
  volatile char here; Ctx c; c.stk0 = (char *)&here; c.stkLim = stkLim; c.stkMax = 0;
  uint32_t pk = 0;
  uint32_t j = queue ? atomicAdd(&st->next, 1) : from + tid;
  if (j < n) ctx_init(c, nodes, pool + tid * A, A);
  while (j < n) {
    uint32_t i = idx ? idx[j] : j;
    res[i] = verdict(c, offs[i]);
    if (c.top > pk) pk = c.top;
    if (!queue) break;
    j = atomicAdd(&st->next, 1);
  }
  if (pk) { atomicMax(&st->arena, pk * 8); atomicMax(&st->stack, c.stkMax); }
}
#endif
int main(int argc, char **argv) {
  auto opt = [&](const char *k, long d) { size_t l = strlen(k); for (int i = 1; i < argc; i++) if (!strncmp(argv[i], k, l) && argv[i][l] == '=') return atol(argv[i] + l + 1); return d; };
  const int load = opt("load", 0), nmax = opt("nmax", 1000000), nmin = opt("nmin", 100), doCpu = opt("cpu", 1), step = opt("step", 10);
  const int hw = std::thread::hardware_concurrency();
  for (int i = 0; i < hw; i++) arenas.push_back((char *)malloc(CPU_ARENA));
  orig_init(); pool_.start(hw);
#ifdef __CUDACC__
  const size_t A = opt("arena", 4096), A2 = opt("arena2", 0), poolB = (size_t)opt("pool", 1024) << 20;
  const uint32_t T = opt("threads", 114688), BD = opt("block", 128), stack = opt("stack", 16384);
  const bool queue = opt("queue", 1), sorted = opt("sort", 0), rescue = opt("rescue", 0); const uint32_t spread = opt("spread", 1);
  if (T * A > poolB) { puts("pool too small"); return 1; }
  double t0 = now(); size_t fr0, fr1, tot;
  CK(cudaMemGetInfo(&fr0, &tot));
  CK(cudaDeviceSetLimit(cudaLimitStackSize, stack)); size_t got; CK(cudaDeviceGetLimit(&got, cudaLimitStackSize));
  const uint32_t margin = opt("margin", 1024);
  char *pool; Stat *dst; CK(cudaMalloc(&pool, poolB)); CK(cudaMalloc(&dst, sizeof(Stat)));
  printf("CUDA start %.0f ms, stack %zu bytes, arena %zu, threads %u, block %u, queue %d, sort %d, arena2 %zu, rescue %d\n", now() - t0, got, A, T, BD, queue, sorted, A2, rescue);
#endif
  for (int n = nmin; n <= nmax; n *= step) {
    // host buffers, pinned under CUDA
    size_t cap = 64 + (size_t)n * 40 + 4000 * ((size_t)n / 1000 + 1); // checked below
    Node *nodes; uint32_t *offs, *idx; uint8_t *res;
#ifdef __CUDACC__
    CK(cudaMallocHost(&nodes, cap * sizeof(Node))); CK(cudaMallocHost(&offs, n * 4)); CK(cudaMallocHost(&idx, n * 4)); CK(cudaMallocHost(&res, n));
#else
    nodes = (Node *)malloc(cap * sizeof(Node)); offs = (uint32_t *)malloc(n * 4); idx = (uint32_t *)malloc(n * 4); res = (uint8_t *)malloc(n);
#endif
    uint32_t at = flat_const(nodes);
    for (int i = 0; i < n; i++) { offs[i] = at; at = flat_def(load, i, nodes, at); if (at + 2000 > cap) { puts("node buffer too small"); return 1; } }
    std::vector<uint8_t> want(n); Times t;
    auto diff = [&](char *b) { int bad = 0, gave = 0, ok = 0; for (int i = 0; i < n; i++) { gave += res[i] == GAVE_UP; bad += res[i] != GAVE_UP && res[i] != want[i]; ok += res[i] == PASSES; } sprintf(b, "pass %d gave up %d wrong %d", ok, gave, bad); };
    char msg[200];
    // checker.c itself gives the verdicts everything is compared with
    for (int r = 0; r < (doCpu ? RUNS : 1); r++) { double a = now(); for (int i = 0; i < n; i++) want[i] = orig_verdict(load, i); t.v[r] = now() - a; }
    size_t opk = orig_peak();
    if (doCpu) {
      sprintf(msg, "peak %zu bytes, input %.1f bytes/def", opk, (at * 10.0) / n + 4); t.show("checker.c, builds terms", load, n, msg);
      for (int nt : {1, 8, hw}) {
        for (int r = 0; r < RUNS; r++) { memset(res, 9, n); double a = now(); cpu(nodes, offs, nullptr, n, res, nt); t.v[r] = now() - a; }
        diff(msg); sprintf(msg + strlen(msg), " peak %u bytes", cpuPeak); t.show(("CPU threads " + std::to_string(nt)).c_str(), load, n, msg);
      }
    }
#ifdef __CUDACC__
    Node *dn; uint32_t *dof, *di; uint8_t *dr;
    CK(cudaMalloc(&dn, at * sizeof(Node))); CK(cudaMalloc(&dof, n * 4)); CK(cudaMalloc(&di, n * 4)); CK(cudaMalloc(&dr, n));
    Times all, ker; int gave1 = 0; Stat s1{}, s2{}; double rest = 0;
    for (int r = -1; r < RUNS; r++) { // r = -1 warms up
      memset(res, 9, n); double k = 0; double a = now();
      uint32_t *use = nullptr;
      if (sorted) { // group definitions by size
        static uint32_t cnt[4097]; memset(cnt, 0, sizeof cnt);
        auto size = [&](int i) { return std::min<uint32_t>(4095, (i + 1 < n ? offs[i + 1] : at) - offs[i]); };
        for (int i = 0; i < n; i++) cnt[size(i) + 1]++;
        for (int i = 0; i < 4096; i++) cnt[i + 1] += cnt[i];
        for (int i = 0; i < n; i++) idx[cnt[size(i)]++] = i;
        CK(cudaMemcpy(di, idx, n * 4, cudaMemcpyHostToDevice)); use = di;
      }
      CK(cudaMemcpy(dn, nodes, at * sizeof(Node), cudaMemcpyHostToDevice)); CK(cudaMemcpy(dof, offs, n * 4, cudaMemcpyHostToDevice));
      auto launch = [&](const uint32_t *ix, uint32_t m, uint32_t th, size_t ar, Stat &s, uint32_t stride) {
        CK(cudaMemset(dst, 0, sizeof(Stat))); CK(cudaDeviceSynchronize()); double b = now();
        for (uint32_t f = 0; f < m; f += queue ? m : th / stride) kern<<<(std::min(th, (m - f) * stride) + BD - 1) / BD, BD>>>(dn, dof, ix, f, m, dr, pool, ar, (uint32_t)got - margin, dst, queue, stride);
        CK(cudaDeviceSynchronize()); k += now() - b; CK(cudaMemcpy(&s, dst, sizeof s, cudaMemcpyDeviceToHost));
      };
      launch(use, n, T, A, s1, 1);
      CK(cudaMemcpy(res, dr, n, cudaMemcpyDeviceToHost));
      double z = now();
      if (A2 || rescue) {
        uint32_t m = 0; for (int i = 0; i < n; i++) if (res[i] == GAVE_UP) idx[m++] = i;
        gave1 = m;
        if (m && A2) { CK(cudaMemcpy(di, idx, m * 4, cudaMemcpyHostToDevice)); launch(di, m, std::min<uint32_t>(std::min<size_t>(poolB / A2 / BD * BD * spread, 114688), 114688), A2, s2, spread); CK(cudaMemcpy(res, dr, n, cudaMemcpyDeviceToHost)); }
        else if (m) cpu(nodes, offs, idx, m, res, std::min<int>(hw, m));
      }
      double e = now(); if (r >= 0) { all.v[r] = e - a; ker.v[r] = k; rest = e - z; }
    }
    CK(cudaMemGetInfo(&fr1, &tot));
    diff(msg); ker.show("CUDA kernel", load, n, msg);
    sprintf(msg, "1st pass gave up %d, arena %u stack %u; 2nd arena %u stack %u, 2nd pass %.2f ms; GPU memory %zu MiB", gave1, s1.arena, s1.stack, s2.arena, s2.stack, rest, (fr0 - fr1) >> 20);
    all.show("CUDA with copies", load, n, msg);
    cudaFree(dn); cudaFree(dof); cudaFree(di); cudaFree(dr); cudaFreeHost(nodes); cudaFreeHost(offs); cudaFreeHost(idx); cudaFreeHost(res);
#else
    free(nodes); free(offs); free(idx); free(res);
#endif
  }
  fflush(stdout); _Exit(0);
}
