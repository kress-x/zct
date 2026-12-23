// CUDA driver API timings: process start, empty launch, and N head reductions vs one CPU core.
// Modes: noop | startup | spawn | bench
#define NOMINMAX
#include <windows.h>
#include <cuda.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <random>
#include <string>
#include <vector>
#include "head.h"

#define CK(x) do { CUresult rc = (x); if (rc != CUDA_SUCCESS) { const char* s = "?"; cuGetErrorString(rc, &s); \
    fprintf(stderr, "line %d: %s -> %s\n", __LINE__, #x, s); exit(1); } } while (0)

static double now_us() {
    static LARGE_INTEGER f;
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return c.QuadPart * 1e6 / f.QuadPart;
}

static std::vector<char> slurp(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", path); exit(1); }
    std::vector<char> b;
    char tmp[65536];
    size_t n;
    while ((n = fread(tmp, 1, sizeof tmp, f)) > 0) b.insert(b.end(), tmp, tmp + n);
    fclose(f);
    b.push_back(0);
    return b;
}

struct Stat { double mn, med, p95; };
static Stat stat_of(std::vector<double> v) {
    std::sort(v.begin(), v.end());
    size_t n = v.size();
    double med = n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2;
    return { v[0], med, v[(size_t)(0.95 * (n - 1) + 0.5)] };
}

static int startup() {
    std::vector<char> cub = slurp("kernel.cubin");
    double t0 = now_us();
    CK(cuInit(0));
    double t1 = now_us();
    CUdevice d; CK(cuDeviceGet(&d, 0));
    CUcontext c; CK(cuDevicePrimaryCtxRetain(&c, d)); CK(cuCtxSetCurrent(c));
    double t2 = now_us();
    CUmodule m; CK(cuModuleLoadData(&m, cub.data()));
    CUfunction f; CK(cuModuleGetFunction(&f, m, "empty_kernel"));
    double t3 = now_us();
    CK(cuLaunchKernel(f, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0)); CK(cuStreamSynchronize(0));
    double t4 = now_us();
    FILE* out = fopen("startup.csv", "a");
    fprintf(out, "%f %f %f %f\n", (t1 - t0) / 1e3, (t2 - t1) / 1e3, (t3 - t2) / 1e3, (t4 - t3) / 1e3);
    fclose(out);
    return 0;
}

static double run_child(const char* arg) {
    char exe[MAX_PATH];
    GetModuleFileNameA(0, exe, MAX_PATH);
    std::string cmd = std::string("\"") + exe + "\" " + arg;
    std::vector<char> buf(cmd.begin(), cmd.end());
    buf.push_back(0);
    STARTUPINFOA si = { sizeof si };
    PROCESS_INFORMATION pi;
    double t0 = now_us();
    if (!CreateProcessA(0, buf.data(), 0, 0, TRUE, 0, 0, 0, &si, &pi)) { fprintf(stderr, "spawn failed\n"); exit(1); }
    WaitForSingleObject(pi.hProcess, INFINITE);
    double t1 = now_us();
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    if (code) { fprintf(stderr, "child %s failed: %lu\n", arg, code); exit(1); }
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return (t1 - t0) / 1e3;
}

static int spawn() {
    const int reps = 10;
    remove("startup.csv");
    std::vector<double> noop, full;
    for (int i = 0; i < reps; i++) { noop.push_back(run_child("noop")); full.push_back(run_child("startup")); }
    std::vector<double> col[4];
    FILE* f = fopen("startup.csv", "r");
    double a, b, c, d;
    while (fscanf(f, "%lf %lf %lf %lf", &a, &b, &c, &d) == 4) {
        col[0].push_back(a); col[1].push_back(b); col[2].push_back(c); col[3].push_back(d);
    }
    fclose(f);
    const char* names[4] = { "cuInit", "context", "module_load", "first_launch+sync" };
    printf("process start, %d runs, ms (min / median)\n", reps);
    for (int k = 0; k < 4; k++) { Stat s = stat_of(col[k]); printf("  %-20s %8.2f %8.2f\n", names[k], s.mn, s.med); }
    Stat n = stat_of(noop), u = stat_of(full);
    printf("  %-20s %8.2f %8.2f\n", "whole_proc_no_cuda", n.mn, n.med);
    printf("  %-20s %8.2f %8.2f\n", "whole_proc_cuda", u.mn, u.med);
    return 0;
}

// ---- workload ----
struct Gen {
    std::vector<Node>& ns;
    std::mt19937 rng{ 12345 };
    uint32_t r(uint32_t n) { return rng() % n; }
    uint32_t mk(uint32_t tag, uint32_t a, uint32_t b = 0) { ns.push_back({ tag | (a << 2), b }); return (uint32_t)ns.size() - 1; }
    uint32_t arg(int budget, int depth) {
        if (budget <= 1) return depth && r(2) ? mk(T_VAR, r(depth)) : mk(T_CON, r(64));
        if (budget == 2 || r(3) == 0) { uint32_t body = arg(budget - 1, depth + 1); return mk(T_LAM, body); }
        int left = 1 + r(budget - 2);
        uint32_t f = arg(left, depth), x = arg(budget - 1 - left, depth);
        return mk(T_APP, f, x);
    }
    // term with k redexes written on its head path
    uint32_t head(int k, int depth) {
        if (k == 0) {
            switch (r(3)) {
            case 0: { uint32_t f = mk(T_CON, r(64)); uint32_t x = arg(1 + r(5), depth); return mk(T_APP, f, x); }
            case 1: { uint32_t f = depth ? mk(T_VAR, r(depth)) : mk(T_CON, r(64)); uint32_t x = arg(1 + r(5), depth); return mk(T_APP, f, x); }
            default: { uint32_t body = arg(1 + r(5), depth + 1); return mk(T_LAM, body); }
            }
        }
        uint32_t c = r(3);
        if (c == 1 && k >= 2) {
            uint32_t body = head(k - 2, depth + 2);
            uint32_t l1 = mk(T_LAM, body), l2 = mk(T_LAM, l1);
            uint32_t a1 = arg(1 + r(2), depth), inner = mk(T_APP, l2, a1);
            uint32_t a2 = arg(1 + r(2), depth);
            return mk(T_APP, inner, a2);
        }
        if (c == 2) {
            uint32_t v = mk(T_VAR, 0), id = mk(T_LAM, v), inner = head(k - 1, depth);
            return mk(T_APP, id, inner);
        }
        uint32_t body = head(k - 1, depth + 1);
        uint32_t l = mk(T_LAM, body), a = arg(1 + r(2), depth);
        return mk(T_APP, l, a);
    }
};

static int bench() {
    std::vector<char> cub = slurp("kernel.cubin");
    CK(cuInit(0));
    CUdevice dev; CK(cuDeviceGet(&dev, 0));
    CUcontext ctx; CK(cuDevicePrimaryCtxRetain(&ctx, dev)); CK(cuCtxSetCurrent(ctx));
    CUmodule mod; CK(cuModuleLoadData(&mod, cub.data()));
    CUfunction fe, fh;
    CK(cuModuleGetFunction(&fe, mod, "empty_kernel"));
    CK(cuModuleGetFunction(&fh, mod, "heads_kernel"));
    auto empty_trip = [&]() {
        double t0 = now_us();
        CK(cuLaunchKernel(fe, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0));
        CK(cuStreamSynchronize(0));
        return now_us() - t0;
    };
    for (int i = 0; i < 100; i++) empty_trip();
    for (int run = 0; run < 5; run++) {
        std::vector<double> v;
        for (int i = 0; i < 1000; i++) v.push_back(empty_trip());
        Stat s = stat_of(v);
        printf("empty launch+sync run %d, 1000x, us: min %.1f median %.1f p95 %.1f\n", run, s.mn, s.med, s.p95);
    }

    const uint32_t POOL = 1000000;
    std::vector<Node> nodes;
    nodes.reserve(14 * (size_t)POOL);
    std::vector<uint32_t> roots(POOL), start(POOL + 1);
    Gen g{ nodes };
    for (uint32_t i = 0; i < POOL; i++) {
        start[i] = (uint32_t)nodes.size();
        roots[i] = g.head(g.r(4), 0);
    }
    start[POOL] = (uint32_t)nodes.size();
    size_t nn = nodes.size();
    {
        size_t hist[4] = { 0 }, over = 0;
        for (uint32_t i = 0; i < POOL; i++) {
            uint64_t res = head_whnf(nodes.data(), roots[i]);
            hist[(res >> 40) & 0xff]++;
            over += (res >> 48) != 0;
        }
        printf("pool %u items, %.2f nodes/item, beta steps 0/1/2/3 = %zu/%zu/%zu/%zu, stack overflows %zu\n",
               POOL, (double)nn / POOL, hist[0], hist[1], hist[2], hist[3], over);
    }

    Node* pNodes; uint32_t* pRoots; uint64_t* pOut;
    CK(cuMemHostAlloc((void**)&pNodes, nn * sizeof(Node), 0));
    CK(cuMemHostAlloc((void**)&pRoots, POOL * 4, 0));
    CK(cuMemHostAlloc((void**)&pOut, POOL * 8, 0));
    memcpy(pNodes, nodes.data(), nn * sizeof(Node));
    memcpy(pRoots, roots.data(), POOL * 4);
    CUdeviceptr dNodes, dRoots, dOut;
    CK(cuMemAlloc(&dNodes, nn * sizeof(Node)));
    CK(cuMemAlloc(&dRoots, POOL * 4));
    CK(cuMemAlloc(&dOut, POOL * 8));
    std::vector<uint64_t> cpu(POOL), gpuPage(POOL);

    uint32_t n32 = 0;
    void* params[] = { &dNodes, &dRoots, &dOut, &n32 };
    auto launch = [&](uint32_t n) {
        n32 = n;
        CK(cuLaunchKernel(fh, (n + 255) / 256, 1, 1, 256, 1, 1, 0, 0, params, 0));
    };
    auto trip_pinned = [&](uint32_t off, uint32_t n) {
        size_t s = start[off], c = start[off + n] - s;
        double t0 = now_us();
        CK(cuMemcpyHtoDAsync(dNodes + s * sizeof(Node), pNodes + s, c * sizeof(Node), 0));
        CK(cuMemcpyHtoDAsync(dRoots, pRoots + off, (size_t)n * 4, 0));
        launch(n);
        CK(cuMemcpyDtoHAsync(pOut, dOut, (size_t)n * 8, 0));
        CK(cuStreamSynchronize(0));
        return now_us() - t0;
    };
    auto trip_pageable = [&](uint32_t off, uint32_t n) {
        size_t s = start[off], c = start[off + n] - s;
        double t0 = now_us();
        CK(cuMemcpyHtoD(dNodes + s * sizeof(Node), nodes.data() + s, c * sizeof(Node)));
        CK(cuMemcpyHtoD(dRoots, roots.data() + off, (size_t)n * 4));
        launch(n);
        CK(cuStreamSynchronize(0));
        CK(cuMemcpyDtoH(gpuPage.data(), dOut, (size_t)n * 8));
        return now_us() - t0;
    };

    const uint32_t sizes[] = { 100, 200, 500, 1000, 2000, 3000, 4000, 5000, 10000, 20000, 50000, 146000, 1000000 };
    const int R = 11;
    volatile uint64_t sink = 0;
    size_t total_bad = 0, total_checked = 0;
    printf("\n%d reps, us, min/median\n", R);
    printf("%8s %21s %21s %21s %21s %s\n", "N", "cpu_1core", "gpu_kernel", "gpu_copies_pinned", "gpu_copies_pageable", "mismatch");
    for (uint32_t n : sizes) {
        std::vector<double> tc, tk, tp, tg;
        size_t bad = 0;
        for (int rep = 0; rep < R; rep++) {
            // a different slice each rep, so the CPU branch predictor cannot memorise the items
            uint32_t off = (uint32_t)(((uint64_t)rep * n) % (POOL - n + 1));
            uint64_t warm = 0;
            for (size_t j = start[off]; j < start[off + n]; j++) warm += nodes[j].w;
            for (uint32_t i = 0; i < n; i++) warm += roots[off + i] + cpu[i];
            sink = sink + warm;
            double t0 = now_us();
            for (uint32_t i = 0; i < n; i++) cpu[i] = head_whnf(nodes.data(), roots[off + i]);
            tc.push_back(now_us() - t0);

            empty_trip();  // GPU awake; idle cost is measured apart
            tp.push_back(trip_pinned(off, n));
            for (uint32_t i = 0; i < n; i++) bad += pOut[i] != cpu[i];
            {
                double k0 = now_us();
                launch(n);
                CK(cuStreamSynchronize(0));
                tk.push_back(now_us() - k0);
            }
            CK(cuMemsetD8(dOut, 0, (size_t)n * 8));
            tg.push_back(trip_pageable(off, n));
            for (uint32_t i = 0; i < n; i++) bad += gpuPage[i] != cpu[i];
            total_checked += 2 * (size_t)n;
        }
        Stat c = stat_of(tc), k = stat_of(tk), p = stat_of(tp), q = stat_of(tg);
        printf("%8u %10.1f/%10.1f %10.1f/%10.1f %10.1f/%10.1f %10.1f/%10.1f %zu\n",
               n, c.mn, c.med, k.mn, k.med, p.mn, p.med, q.mn, q.med, bad);
        total_bad += bad;
    }
    printf("answers compared %zu, mismatches %zu\n", total_checked, total_bad);

    printf("\nafter 2 s idle, us, min/median of 7\n");
    {
        std::vector<double> v;
        for (int i = 0; i < 7; i++) { Sleep(2000); v.push_back(empty_trip()); }
        Stat s = stat_of(v);
        printf("  empty launch+sync %10.1f/%10.1f\n", s.mn, s.med);
    }
    for (uint32_t n : { 1000u, 10000u, 50000u, 146000u, 1000000u }) {
        std::vector<double> tc, tg;
        size_t bad = 0;
        for (int i = 0; i < 7; i++) {
            uint32_t off = (uint32_t)(((uint64_t)i * n) % (POOL - n + 1));
            Sleep(2000);
            uint64_t warm = 0;
            for (size_t j = start[off]; j < start[off + n]; j++) warm += nodes[j].w;
            sink = sink + warm;
            double t0 = now_us();
            for (uint32_t j = 0; j < n; j++) cpu[j] = head_whnf(nodes.data(), roots[off + j]);
            tc.push_back(now_us() - t0);
            tg.push_back(trip_pinned(off, n));
            for (uint32_t j = 0; j < n; j++) bad += pOut[j] != cpu[j];
        }
        Stat c = stat_of(tc), g = stat_of(tg);
        printf("  N=%-7u cpu %10.1f/%10.1f  gpu_copies_pinned %10.1f/%10.1f  mismatch %zu\n", n, c.mn, c.med, g.mn, g.med, bad);
    }
    return 0;
}

int main(int argc, char** argv) {
    setvbuf(stdout, 0, _IONBF, 0);
    const char* m = argc > 1 ? argv[1] : "bench";
    if (!strcmp(m, "noop")) return 0;
    if (!strcmp(m, "startup")) return startup();
    if (!strcmp(m, "spawn")) return spawn();
    return bench();
}
