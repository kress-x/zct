#!/bin/sh
cd "$(dirname "$0")" && clang -O3 -c orig.c -o orig.o && clang++ -O3 -std=c++20 -x c++ bench.cu -x none orig.o -o bench-mac
