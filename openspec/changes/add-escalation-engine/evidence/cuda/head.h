// Head reduction of one small lambda term. Same source for CPU (cl /O2) and GPU (nvcc).
#pragma once
#include <stdint.h>
#ifdef __CUDACC__
#define HD __host__ __device__
#else
#define HD
#endif

enum { T_VAR = 0, T_LAM = 1, T_APP = 2, T_CON = 3 };
// w = tag | (a << 2). VAR: a = de Bruijn index. LAM: a = body. APP: a = function, b = argument. CON: a = id.
struct Node { uint32_t w; uint32_t b; };

#define MAX_BETA 3
#define MAX_STACK 24

// Result: head node index | pending args << 32 | beta steps << 40 | stack overflow << 48.
HD inline uint64_t head_whnf(const Node* nodes, uint32_t root) {
    uint32_t env_term[MAX_BETA];
    int env_env[MAX_BETA], env_next[MAX_BETA];
    uint32_t st_term[MAX_STACK];
    int st_env[MAX_STACK];
    uint32_t t = root;
    int env = -1, sp = 0, ne = 0, betas = 0;
    uint64_t overflow = 0;
    for (;;) {
        Node n = nodes[t];
        uint32_t tag = n.w & 3, a = n.w >> 2;
        if (tag == T_APP) {
            if (sp == MAX_STACK) { overflow = 1; break; }
            st_term[sp] = n.b; st_env[sp] = env; sp++;
            t = a;
        } else if (tag == T_LAM) {
            if (sp == 0 || betas == MAX_BETA) break;
            sp--;
            env_term[ne] = st_term[sp]; env_env[ne] = st_env[sp]; env_next[ne] = env;
            env = ne++; betas++;
            t = a;
        } else if (tag == T_VAR) {
            int e = env;
            uint32_t i = a;
            while (e >= 0 && i) { e = env_next[e]; i--; }
            if (e < 0) break;
            t = env_term[e]; env = env_env[e];
        } else {
            break;
        }
    }
    return (uint64_t)t | ((uint64_t)sp << 32) | ((uint64_t)betas << 40) | (overflow << 48);
}
