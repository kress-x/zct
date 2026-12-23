#pragma once
#include <stdint.h>
#include <stddef.h>
#ifndef LOOP_N
#define LOOP_N 15
#endif
#ifndef DUP_K
#define DUP_K 16
#endif
typedef struct { uint8_t t, i; uint16_t ch[4]; } Node; // ch: child's distance from this node; 10 bytes
