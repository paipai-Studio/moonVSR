#!/usr/bin/env python3
"""FR-06 校验器：HDR 元数据保留（色彩标签 / mastering display / light level / 10bit）。

usage: verify_hdr.py <source> <output>

检查：
  - color_transfer / color_primaries / color_space 与源一致
  - 输出 pix_fmt 为 10bit（*10le）
  - 源的 mastering display / light level side data 在输出中逐值保留
    （源与输出各扫描前 5 帧 side data）

结果：打印 PASS/FAIL 一行，退出码 0/1。
"""
import json
import subprocess
import sys


def rational(v):
    if isinstance(v, (int, float)):
        return float(v)
    s = str(v)
    if "/" in s:
        a, b = s.split("/")
        return float(a) / float(b) if float(b) != 0 else 0.0
    return float(s)


def probe(path):
    st = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries",
        "stream=color_transfer,color_primaries,color_space,pix_fmt,codec_tag_string",
        "-of", "json", path,
    ]).decode())["streams"][0]
    frames = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-read_intervals", "%+#5",
        "-show_entries", "frame_side_data_list",
        "-of", "json", path,
    ]).decode()).get("frames", [])
    sd = {}
    for f in frames:
        for d in f.get("side_data_list") or []:
            t = d.get("side_data_type", "")
            if t not in sd:
                sd[t] = d
    return st, sd


def md_key(d):
    return tuple(round(rational(d[k]), 4) for k in (
        "red_x", "red_y", "green_x", "green_y", "blue_x", "blue_y",
        "white_point_x", "white_point_y", "min_luminance", "max_luminance"))


def cll_key(d):
    return (int(d["max_content"]), int(d["max_average"]))


def main():
    if len(sys.argv) != 3:
        print("usage: verify_hdr.py <source> <output>")
        return 2
    src_st, src_sd = probe(sys.argv[1])
    out_st, out_sd = probe(sys.argv[2])
    errs = []
    for k in ("color_transfer", "color_primaries", "color_space"):
        if src_st.get(k) != out_st.get(k):
            errs.append(f"{k}: {out_st.get(k)} != source {src_st.get(k)}")
    if not str(out_st.get("pix_fmt", "")).endswith("10le"):
        errs.append(f"pix_fmt {out_st.get('pix_fmt')} is not 10-bit")
    for t, keyfn, label in (
        ("Mastering display metadata", md_key, "mastering display"),
        ("Content light level metadata", cll_key, "light level"),
    ):
        if t in src_sd:
            if t not in out_sd:
                errs.append(f"{label}: missing in output")
            elif keyfn(src_sd[t]) != keyfn(out_sd[t]):
                errs.append(f"{label}: {keyfn(out_sd[t])} != source {keyfn(src_sd[t])}")
    if errs:
        print("FAIL " + "; ".join(errs))
        return 1
    kept = []
    if "Mastering display metadata" in src_sd:
        kept.append("mastering display")
    if "Content light level metadata" in src_sd:
        kept.append("light level")
    print(f"PASS color tags + {'+'.join(kept) if kept else 'tags only'} "
          f"preserved ({out_st.get('pix_fmt')}, trc={src_st.get('color_transfer')})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
