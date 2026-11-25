#!/usr/bin/env python3
"""FR-03 校验器：检查 raw 输入超分输出的帧序与颜色。

usage: verify_raw_frames.py <outdir> <format> <frames>

输出一行结果并以 0/1 退出：
  PASS order=ok max_delta=0 tol=3
  FAIL order: frame 3 marker=99 expected=68
  FAIL color: max_delta=255 tol=3
"""
import os
import sys

# 与生成脚本保持一致的图案布局（输入 320x180，输出 2x -> 640x360）
BX = [50, 140, 230]
BY = [10, 70, 130]
S = 40
GRID = [
    [(255, 0, 0), (0, 255, 0), (0, 0, 255)],
    [(0, 255, 255), (255, 0, 255), (255, 255, 0)],
    [(255, 255, 255), (128, 128, 128), (0, 0, 0)],
]
EXPECT_W = 640
EXPECT_H = 360
ORDER_TOL = 4


def read_ppm(path):
    data = open(path, "rb").read()
    if data[:2] != b"P6":
        raise ValueError("not a P6 PPM")
    pos = 2
    vals = []
    while len(vals) < 3:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            while data[pos:pos + 1] not in (b"", b"\n"):
                pos += 1
            continue
        start = pos
        while not data[pos:pos + 1].isspace():
            pos += 1
        vals.append(data[start:pos])
    pos += 1
    width, height = int(vals[0]), int(vals[1])
    return width, height, data[pos:pos + width * height * 3]


def main():
    if len(sys.argv) != 4:
        print("usage: verify_raw_frames.py <outdir> <format> <frames>")
        return 2
    outdir, fmt, frames = sys.argv[1], sys.argv[2], int(sys.argv[3])
    files = sorted(f for f in os.listdir(outdir) if f.endswith(".ppm"))
    if len(files) != frames:
        print(f"FAIL frames={len(files)} expected={frames}")
        return 1

    tol = 3 if fmt in ("rgb24", "bgr24", "rgba", "bgra") else 6
    max_delta = 0
    order_bad = None

    for i, name in enumerate(files):
        width, height, px = read_ppm(os.path.join(outdir, name))
        if (width, height) != (EXPECT_W, EXPECT_H):
            print(f"FAIL size={width}x{height} expected={EXPECT_W}x{EXPECT_H}")
            return 1

        def at(x, y):
            idx = (y * width + x) * 3
            return px[idx], px[idx + 1], px[idx + 2]

        marker = at(36, 36)[0]
        expected = 20 + i * 16
        if abs(marker - expected) > ORDER_TOL:
            order_bad = (i, marker, expected)

        for r in range(3):
            for c in range(3):
                got = at((BX[c] + S // 2) * 2, (BY[r] + S // 2) * 2)
                for k in range(3):
                    max_delta = max(max_delta, abs(got[k] - GRID[r][c][k]))

    if order_bad:
        print(f"FAIL order: frame {order_bad[0]} marker={order_bad[1]} expected={order_bad[2]}")
        return 1
    if max_delta > tol:
        print(f"FAIL color: max_delta={max_delta} tol={tol}")
        return 1
    print(f"PASS order=ok max_delta={max_delta} tol={tol}")
    return 0


if __name__ == "__main__":
    sys.exit(main())