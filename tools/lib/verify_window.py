#!/usr/bin/env python3
"""FR-11 校验器：两份 PPM 帧序列逐像素比对（窗口配置 / 边界策略断言用）。

usage:
  verify_window.py <dir_a> <dir_b> [--from N] [--to N] [--expect-diff]

帧选择 [from..to]（1-based 闭区间，缺省为全部帧）。
默认要求所选帧逐帧 maxdiff == 0（证明两序列在对应帧完全一致）；
--expect-diff 要求所选帧之间存在像素差异（maxdiff > 0，证明窗口配置真实生效）。

结果：打印 PASS/FAIL 一行，退出码 0/1。
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from verify_range import read_ppm


def load_dir(path):
    if not os.path.isdir(path):
        raise FileNotFoundError(path)
    files = sorted(f for f in os.listdir(path) if f.endswith(".ppm"))
    if not files:
        raise ValueError(f"no PPM frames in {path}")
    frames = []
    for name in files:
        w, h, px = read_ppm(os.path.join(path, name))
        frames.append((name, w, h, px))
    return frames


def main():
    args = sys.argv[1:]
    if len(args) < 2:
        print("usage: verify_window.py <dir_a> <dir_b> [--from N] [--to N] [--expect-diff]")
        return 2
    a_dir, b_dir = args[0], args[1]
    start, end = 1, None
    expect_diff = False
    i = 2
    while i < len(args):
        if args[i] == "--from" and i + 1 < len(args):
            start = int(args[i + 1])
            i += 2
        elif args[i] == "--to" and i + 1 < len(args):
            end = int(args[i + 1])
            i += 2
        elif args[i] == "--expect-diff":
            expect_diff = True
            i += 1
        else:
            print(f"unknown argument: {args[i]}")
            return 2
    try:
        fa = load_dir(a_dir)
        fb = load_dir(b_dir)
    except Exception as e:
        print(f"FAIL cannot read inputs: {e}")
        return 2
    if len(fa) != len(fb):
        print(f"FAIL frame count {len(fa)} != {len(fb)}")
        return 1
    lo = max(start - 1, 0)
    hi = len(fa) if end is None else min(end, len(fa))
    if lo >= hi:
        print(f"FAIL empty selection [{start}..{end}] over {len(fa)} frames")
        return 1
    sel = list(range(lo, hi))
    max_diff = 0
    for idx in sel:
        na, wa, ha, pa = fa[idx]
        nb, wb, hb, pb = fb[idx]
        if (wa, ha) != (wb, hb):
            print(f"FAIL {na}: size {wa}x{ha} != {wb}x{hb}")
            return 1
        d = max(abs(x - y) for x, y in zip(pa, pb))
        max_diff = max(max_diff, d)
    label = f"frames {lo + 1}..{hi} of {len(fa)}"
    if expect_diff:
        if max_diff == 0:
            print(f"FAIL {label} identical, expected differences")
            return 1
        print(f"PASS {label} differ (maxdiff={max_diff})")
    else:
        if max_diff != 0:
            print(f"FAIL {label} maxdiff={max_diff} (expected identical)")
            return 1
        print(f"PASS {label} identical (maxdiff=0)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
