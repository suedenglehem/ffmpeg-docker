#!/usr/bin/env python3
"""Compare per-block energy dumps: VCA_CPU_DUMP.fN vs VCA_CU_DUMP.fN
Usage: cmp_dumps.py <cpu_prefix> <cu_prefix> [n_blocks]"""
import struct, sys

def load(prefix, n):
    with open(f"{prefix}.f{n}", "rb") as f:
        return struct.unpack(f"<{f}I".replace("fI", "I"), f.read())

cpu_p, cu_p = sys.argv[1], sys.argv[2]
for n in (0, 1):
    a = load(cpu_p, n)
    b = load(cu_p, n)
    print(f"frame {n}: n_cpu={len(a)} n_cu={len(b)}")
    if len(a) != len(b):
        continue
    same = sum(1 for x, y in zip(a, b) if x == y)
    print(f"  equal blocks: {same}/{len(a)}")
    diffs = [(i, x, y) for i, (x, y) in enumerate(zip(a, b)) if x != y]
    if not diffs:
        print("  IDENTICAL; sum_cpu=%d sum_cu=%d" % (sum(a), sum(b)))
    else:
        print(f"  {len(diffs)} differing blocks; first 12:")
        for i, x, y in diffs[:12]:
            print(f"    block {i:4d}: cpu={x:9d} cu={y:9d} d={y-x:+9d} ratio={y/x if x else float('inf'):.4f}")
        print(f"  last: block {diffs[-1][0]}: cpu={diffs[-1][1]} cu={diffs[-1][2]}")
        print(f"  sum_cpu={sum(a)} sum_cu={sum(b)}")
        # where do diffs start/cluster?
        ids = [d[0] for d in diffs]
        print(f"  diff indices range: {min(ids)}..{max(ids)}")
