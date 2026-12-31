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
/// 帧范围模式（FR-05）同样不得引入 `-r`，select 表达式与 vsync 直通保留。
test "decode command frame range keeps passthrough (FR-05)" {
  let cmd = @utf8.decode_lossy(
    build_decode_command("in.mp4", -1.0, 0.0, 10, 29),
  )
  inspect(cmd.contains(" -r "), content="false")
  inspect(cmd.contains("select='between(n\\,10\\,29)'"), content="true")
  inspect(cmd.contains("-vsync 0"), content="true")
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
