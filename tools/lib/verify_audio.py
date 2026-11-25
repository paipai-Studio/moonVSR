#!/usr/bin/env python3
"""FR-04 校验器：音轨透传、选择与音画同步。

usage: verify_audio.py <source> <output> <selection>

selection: all | none | 0,1 | 2,0 ...（源音轨索引，按输出顺序）

校验项：
  1. 输出音轨数量与选择一致
  2. 每条输出音轨与源对应轨完全透传（codec/sample_rate/channels/packets）
  3. 语言、标题元数据保持
  4. 音画同步：输出每条音轨的 start_time/duration 与输出视频对齐

结果：打印 PASS/FAIL 一行，退出码 0/1。
"""
import json
import subprocess
import sys


def probe(path):
    raw = subprocess.check_output(
        [
            "ffprobe", "-v", "error",
            "-print_format", "json",
            "-show_streams", "-show_format",
            "-count_packets",
            path,
        ]
    )
    return json.loads(raw)


def pick(streams, codec_type):
    return [s for s in streams if s.get("codec_type") == codec_type]


def as_float(value, fallback=0.0):
    try:
        return float(value)
    except (TypeError, ValueError):
        return fallback


def main():
    if len(sys.argv) != 4:
        print("usage: verify_audio.py <source> <output> <selection>")
        return 2
    src, out, selection = sys.argv[1], sys.argv[2], sys.argv[3]

    ps, po = probe(src), probe(out)
    src_audio = pick(ps["streams"], "audio")
    out_audio = pick(po["streams"], "audio")
    out_video = pick(po["streams"], "video")
    if not out_video:
        print("FAIL output has no video stream")
        return 1
    video = out_video[0]

    if selection == "all":
        indices = list(range(len(src_audio)))
    elif selection == "none":
        indices = []
    else:
        try:
            indices = [int(x) for x in selection.split(",")]
        except ValueError:
            print(f"FAIL invalid selection: {selection}")
            return 1

    if len(out_audio) != len(indices):
        print(f"FAIL tracks={len(out_audio)} expected={len(indices)}")
        return 1

    fps_num, fps_den = (video.get("r_frame_rate") or "25/1").split("/")
    fps = float(fps_num) / float(fps_den or 1)
    tol = max(0.05, 1.5 / fps)
    video_start = as_float(video.get("start_time"))
    video_dur = as_float(video.get("duration"))

    langs = []
    for k, src_index in enumerate(indices):
        if src_index >= len(src_audio):
            print(f"FAIL source has no audio track {src_index}")
            return 1
        exp, got = src_audio[src_index], out_audio[k]
        for field in ("codec_name", "sample_rate", "channels", "nb_read_packets"):
            if exp.get(field) != got.get(field):
                print(f"FAIL track {k}: {field} {got.get(field)} != src {exp.get(field)}")
                return 1
        for tag in ("language", "title"):
            ev = (exp.get("tags") or {}).get(tag)
            gv = (got.get("tags") or {}).get(tag)
            if ev != gv:
                print(f"FAIL track {k}: tag {tag} {gv!r} != src {ev!r}")
                return 1
        langs.append(got.get("tags", {}).get("language", "-"))

        start = as_float(got.get("start_time"))
        dur = as_float(got.get("duration"), video_dur)
        if abs(start - video_start) > tol:
            print(f"FAIL track {k}: start {start:.3f}s vs video {video_start:.3f}s (tol {tol:.3f})")
            return 1
        if abs(dur - video_dur) > tol:
            print(f"FAIL track {k}: duration {dur:.3f}s vs video {video_dur:.3f}s (tol {tol:.3f})")
            return 1

    print(
        f"PASS tracks={len(indices)} langs={','.join(langs) if langs else '-'} "
        f"passthrough=exact sync=ok"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())