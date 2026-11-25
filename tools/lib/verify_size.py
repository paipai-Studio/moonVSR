#!/usr/bin/env python3
"""FR-10 校验器：PPM（单帧或目录内全部帧）尺寸 == 期望的 W×H。

usage: verify_size.py <ppm|dir> <expected_w> <expected_h>

结果：打印 PASS/FAIL 一行，退出码 0/1。
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from verify_range import read_ppm


def main():
    if len(sys.argv) != 4:
        print("usage: verify_size.py <ppm|dir> <expected_w> <expected_h>")
        return 2
    path = sys.argv[1]
    w, h = int(sys.argv[2]), int(sys.argv[3])
    if os.path.isfile(path):
        files = [path]
    elif os.path.isdir(path):
        files = sorted(
            os.path.join(path, f) for f in os.listdir(path) if f.endswith(".ppm")
        )
    else:
        print(f"FAIL not found: {path}")
        return 2
    if not files:
        print("FAIL no PPM found")
        return 1
    bad = 0
    for f in files:
        try:
            iw, ih, _ = read_ppm(f)
        except Exception as e:
            print(f"FAIL cannot read {os.path.basename(f)}: {e}")
            return 1
        if (iw, ih) != (w, h):
            bad += 1
            if bad <= 5:
                print(f"FAIL {os.path.basename(f)}: {iw}x{ih} != {w}x{h}")
    if bad:
        print(f"FAIL {bad}/{len(files)} frames wrong size")
        return 1
    print(f"PASS {len(files)} frames all {w}x{h}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
