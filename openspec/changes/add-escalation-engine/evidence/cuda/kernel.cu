#include "head.h"

extern "C" __global__ void empty_kernel() {}

extern "C" __global__ void heads_kernel(const Node* nodes, const uint32_t* roots, uint64_t* out, uint32_t n) {
    uint32_t i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) out[i] = head_whnf(nodes, roots[i]);
}
