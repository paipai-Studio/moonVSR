// 回归防护（2026-12-31 验收失败复盘）：原生视频路径的关键属性保持行为
// 此前没有任何矩阵覆盖，四类缺陷（分数帧率被截断、音轨丢失、HDR10 无法
// 处理、SAR 未写回）直到人工验收才暴露。本文件把可在 codec 包内固化的
// 约束写成 wbtest，防止后续改动悄悄破坏这些行为。

///|
/// 解码命令不得包含输出侧 `-r`——它会对解码流重采样（dup/drop 帧），破坏
/// 帧数一致性与分数帧率；必须保持 `-vsync 0` 逐帧直通与 `-an`（音轨经
/// 编码器透传输入回填，不走解码管道）。
test "decode command never resamples: no -r, -vsync 0 kept (FR-01)" {
  let cmd = @utf8.decode_lossy(
    build_decode_command("in.mp4", -1.0, 0.0, -1, -1),
  )
  inspect(cmd.contains(" -r "), content="false")
  inspect(cmd.contains("-vsync 0"), content="true")
  inspect(cmd.contains("-an"), content="true")
  inspect(cmd.contains("pix_fmt rgba"), content="true")
  inspect(cmd.contains("'in.mp4'"), content="true")
}

///|
/// 旋转源（手机竖拍）的解码管道必须保持源编码方向：ffmpeg 默认 autorotate
/// 会按 Display Matrix 把帧物理转置（如 320x180 + rotate=90 解码为 180x320），
/// 字节数不变故不报错，但调用方按 probe 的编码分辨率读帧 → 每帧画面错乱。
/// `-noautorotate` 强制帧保持编码方向；显示旋转由编码端按容器 metadata 写回
/// （MP4 rotate= / MKV rotation=，本机 muxer 实测有效），输出与源同构。
test "decode command disables autorotate so rotated frames keep encoded size (FR-01)" {
  let cmd = @utf8.decode_lossy(
    build_decode_command("in.mp4", -1.0, 0.0, -1, -1),
  )
  inspect(cmd.contains("-noautorotate"), content="true")
  inspect(
    cmd.contains("ffmpeg -v error -noautorotate -i 'in.mp4'"),
    content="true",
  )
}

///|
/// 帧范围模式（FR-05）同样不得引入 `-r`，select 表达式与 vsync 直通保留，
/// `-noautorotate` 在帧范围选择下同样必须存在。
test "decode command frame range keeps passthrough (FR-05)" {
  let cmd = @utf8.decode_lossy(
    build_decode_command("in.mp4", -1.0, 0.0, 10, 29),
  )
  inspect(cmd.contains(" -r "), content="false")
  inspect(cmd.contains("select='between(n\\,10\\,29)'"), content="true")
  inspect(cmd.contains("-vsync 0"), content="true")
  inspect(cmd.contains("-noautorotate"), content="true")
}

///|
/// 分数 fps 校验：num/den 原串放行（供 `-r` 原样输出），高帧率分数
/// （239.76fps）不被整数上限误拒。
test "fractional fps validation accepts num/den verbatim (FR-01)" {
  let v = codec_validate_fps("30000/1001", "fps")
  inspect(v > 29.9700299 && v < 29.9700300, content="true")
  inspect(codec_validate_fps("24", "fps") == 24.0, content="true")
  let hi = codec_validate_fps("239760/1001", "fps")
  inspect(hi > 239.5 && hi < 239.6, content="true")
}

///|
test "fractional fps validation rejects invalid values (FR-01)" {
  // 0/0（损坏头）、0fps、超范围、零分母、十进制小数、非数字、空串、负数
  let bad = ["0/0", "0", "500/1", "10/0", "29.97", "abc", "", "-5/1"]
  let mut rejected = 0
  for s in bad {
    let r = try {
      ignore(codec_validate_fps(s, "fps"))
      "accepted"
    } catch {
      _ => "rejected"
    }
    if r == "rejected" {
      rejected = rejected + 1
    }
  }
  inspect(rejected, content="8")
}

///|
/// SAR 校验：真实比例（含显式方形标记 1:1）放行，未指定/畸形值按未指定
/// 处理（不写 setsar）。显式 1:1 必须透传，否则输出流会丢失源的显式 SAR。
test "sar validation accepts ratios and rejects unspecified (FR-01)" {
  inspect(codec_valid_sar("9:8"), content="true")
  inspect(codec_valid_sar("1:1"), content="true")
  inspect(codec_valid_sar("160:107"), content="true")
  inspect(codec_valid_sar("0:1"), content="false")
  inspect(codec_valid_sar("N/A"), content="false")
  inspect(codec_valid_sar(""), content="false")
  inspect(codec_valid_sar("Unknown"), content="false")
  inspect(codec_valid_sar("9"), content="false")
  inspect(codec_valid_sar("9:8x"), content="false")
  inspect(codec_valid_sar("-1:2"), content="false")
}

///|
/// 秒数格式化：ffmpeg 可读、无科学计数法（小秒数用于透传音轨 -ss/-t）。
test "seconds formatting avoids scientific notation (FR-04)" {
  inspect(codec_fmt_seconds(0.0), content="0")
  inspect(codec_fmt_seconds(2.0), content="2")
  inspect(codec_fmt_seconds(1.5), content="1.5")
  inspect(codec_fmt_seconds(0.0333667), content="0.033367")
}

///|
/// 旋转注入命令跨 ffmpeg 世代的分支约束（FR-01）：
/// - 4.x/5.x（无 -display_rotation）：per-stream metadata `-metadata:s:v:0`
///   仅在 `-c copy` 被 muxer 响应，重编码路径静默丢弃——注入必须用 copy；
/// - 6.0+（有 -display_rotation）：muxer 连 copy 路径也忽略 legacy metadata
///   （runner 实测），必须改用 `-display_rotation <deg>` 输入选项（位于
///   -i 之前，把 Display Matrix 写进流 side data 由 copy 透传）；
/// - 两分支都必须显式逐流映射（`-map 0:v:0 -map 0:a?`）：整文件 `-map 0`
///   全选会让 per-stream 选项失效；`?` 兼容纯视频输出；MP4 保持 faststart。
test "rotation inject command branches per ffmpeg generation (FR-01)" {
  let legacy = @utf8.decode_lossy(
    build_rotation_inject_command_mode(false, "out.mp4", "out.rotinj.mp4", 90),
  )
  inspect(legacy.contains(" -i 'out.mp4'"), content="true")
  inspect(legacy.contains("-metadata:s:v:0 rotate=90"), content="true")
  inspect(legacy.contains("-display_rotation"), content="false")
  inspect(legacy.contains("-movflags +faststart"), content="true")
  let modern = @utf8.decode_lossy(
    build_rotation_inject_command_mode(true, "out.mp4", "out.rotinj.mp4", 90),
  )
  inspect(modern.contains("-display_rotation 90 -i 'out.mp4'"), content="true")
  inspect(modern.contains("rotate=90"), content="false")
  inspect(modern.contains("-map 0:v:0"), content="true")
  inspect(modern.contains("-map 0:a?"), content="true")
  inspect(modern.contains(" -map 0 "), content="false")
  let modern_mkv = @utf8.decode_lossy(
    build_rotation_inject_command_mode(true, "out.mkv", "out.rotinj.mkv", 270),
  )
  inspect(modern_mkv.contains("-display_rotation 270"), content="true")
}

///|
/// 注入临时文件保持容器扩展名（muxer 按扩展名选择）；未知容器原样返回，
/// 且不会触发注入（rotation_meta_key 返回 ""）。
test "rotation inject temp path and metadata key per container" {
  inspect(rotation_tmp_path("a/b/out.mp4"), content="a/b/out.rotinj.mp4")
  inspect(rotation_tmp_path("out.mov"), content="out.rotinj.mov")
  inspect(rotation_tmp_path("out.mkv"), content="out.rotinj.mkv")
  inspect(rotation_tmp_path("out.webm"), content="out.rotinj.webm")
  inspect(rotation_tmp_path("out.avi"), content="out.avi")
  inspect(rotation_meta_key("out.mp4"), content="rotate")
  inspect(rotation_meta_key("out.mov"), content="rotate")
  inspect(rotation_meta_key("out.m4v"), content="rotate")
  inspect(rotation_meta_key("out.mkv"), content="rotation")
  inspect(rotation_meta_key("out.webm"), content="rotation")
  inspect(rotation_meta_key("out.avi"), content="")
}
