#!/usr/bin/env python3
"""FR-16 校验器：PPM 帧序列的帧间闪烁度量（相邻帧平均绝对差 MAD）。

usage:
  verify_flicker.py <dir>                    report mode: print per-transition MAD + mean
  verify_flicker.py <dir_stable> <dir_ref>   assert mode: mean MAD(dir_stable) < mean MAD(dir_ref)

时域稳定性（FR-16 anti-flicker on）通过时序融合平滑帧间抖动：同一闪烁输入下，
开启开关的输出序列帧间 MAD 应显著低于关闭开关的输出。运动贡献在两组输出中
相同，MAD 差值即闪烁抑制效果。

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


def transition_mads(frames):
    mads = []
    for prev, cur in zip(frames, frames[1:]):
        wp, hp, pp = prev[1], prev[2], prev[3]
        wc, hc, pc = cur[1], cur[2], cur[3]
        if (wp, hp) != (wc, hc):
            raise ValueError(f"size mismatch {wp}x{hp} vs {wc}x{hc}")
        total = sum(abs(x - y) for x, y in zip(pp, pc))
        mads.append(total / len(pp))
    return mads


def main():
    args = sys.argv[1:]
    if len(args) not in (1, 2):
        print("usage: verify_flicker.py <dir> | verify_flicker.py <dir_stable> <dir_ref>")
        return 2
    try:
        frames_a = load_dir(args[0])
        mads_a = transition_mads(frames_a)
    except Exception as e:
        print(f"FAIL cannot read {args[0]}: {e}")
        return 2
    mean_a = sum(mads_a) / len(mads_a) if mads_a else 0.0

    if len(args) == 1:
        detail = " ".join(f"{m:.2f}" for m in mads_a)
        print(
            f"flicker {args[0]}: frames {len(frames_a)}, "
            f"transitions {len(mads_a)}, mean MAD = {mean_a:.3f} [{detail}]"
        )
        return 0

    try:
        frames_b = load_dir(args[1])
        mads_b = transition_mads(frames_b)
    except Exception as e:
        print(f"FAIL cannot read {args[1]}: {e}")
        return 2
    mean_b = sum(mads_b) / len(mads_b) if mads_b else 0.0
    if len(frames_a) != len(frames_b):
        print(f"FAIL frame count {len(frames_a)} != {len(frames_b)}")
        return 1
    if mean_a < mean_b:
        print(
            f"PASS stability: mean MAD {mean_a:.3f} < {mean_b:.3f} "
            f"(frames {len(frames_a)}, transitions {len(mads_a)})"
        )
        return 0
    print(
        f"FAIL stability: mean MAD {mean_a:.3f} >= {mean_b:.3f} "
        f"(frames {len(frames_a)}, transitions {len(mads_a)})"
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
