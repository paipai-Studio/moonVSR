#!/usr/bin/env python3
"""FR-05 校验器：输出片段的首末帧号是否与请求的起止帧一致。

usage: verify_range.py <output.mp4> <first_frame> <last_frame>

帧号标记：源视频每帧左上角用 12 个黑白块编码帧号（低位在前，8x8 块 +
2px 间隔，起点 (8,8)，支持帧号 < 4096）。超分 2x 后块中心位于
(2*x0+8, 24)，按灰度 > 127 判定位值；黑白两值在 limited range 往返中
精确保持，编解码量化误差不会翻转判定。

期望：
  - 输出帧数 == last - first + 1
  - 首帧解出的帧号 == first
  - 末帧解出的帧号 == last

结果：打印 PASS/FAIL 一行，退出码 0/1。
"""
import os
import subprocess
import sys
import tempfile

BITS = 12
BLOCK = 8
GAP = 2
X0 = 8
Y0 = 8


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


def frame_id(path):
    width, height, px = read_ppm(path)
    need_w = 2 * (X0 + BITS * (BLOCK + GAP) - GAP) + 4
    need_h = 2 * (Y0 + BLOCK) + 4
    if width < need_w or height < need_h:
        raise ValueError("output too small for frame marker")
    val = 0
    for b in range(BITS):
        cx = 2 * (X0 + b * (BLOCK + GAP)) + BLOCK
        cy = 2 * Y0 + BLOCK
        if px[(cy * width + cx) * 3] > 127:
            val |= 1 << b
    return val


def main():
    if len(sys.argv) != 4:
        print("usage: verify_range.py <output.mp4> <first_frame> <last_frame>")
        return 2
    video = sys.argv[1]
    first, last = int(sys.argv[2]), int(sys.argv[3])
    expected = last - first + 1

    frames = subprocess.check_output(
        [
            "ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames",
            "-show_entries", "stream=nb_read_frames",
            "-of", "default=nw=1:nk=1", video,
        ]
    ).decode().strip()
    if not frames.isdigit():
        print("FAIL cannot read frame count")
        return 1
    if int(frames) != expected:
        print(f"FAIL frames={frames} expected={expected}")
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(
            [
                "ffmpeg", "-v", "error", "-i", video, "-vsync", "0",
                "-f", "image2", "-c:v", "ppm", os.path.join(tmp, "f_%06d.ppm"),
            ],
            check=True,
        )
        files = sorted(f for f in os.listdir(tmp) if f.endswith(".ppm"))
        if len(files) != expected:
            print(f"FAIL extracted={len(files)} expected={expected}")
            return 1
        got_first = frame_id(os.path.join(tmp, files[0]))
        got_last = frame_id(os.path.join(tmp, files[-1]))

    if got_first != first:
        print(f"FAIL first={got_first} expected={first}")
        return 1
    if got_last != last:
        print(f"FAIL last={got_last} expected={last}")
        return 1
    print(f"PASS frames={expected} first={got_first} last={got_last} error=0")
    return 0


if __name__ == "__main__":
    sys.exit(main())
