#!/usr/bin/env bash
# Compile + run the bit-exactness fuzzer on the host GPUs (3090/3080 Ti, sm_86).
set -e
cd "$(dirname "$0")"
./gen_tables.sh
./extract_ref.sh
nvcc -O3 -std=c++17 -arch=native -w -c fuzz.cu -o fuzz_kernel.o
gcc -O2 -std=c17 -w -c ref_vca_dct.c -o ref_vca_dct.o
nvcc -o fuzz fuzz_kernel.o ref_vca_dct.o
./fuzz
