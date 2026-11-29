///|
test "fr42 sharpness hints separate checker from gradient" {
  let checker = Image::blank(32, 32)
  let smooth = Image::blank(32, 32)
  for y in 0..<32 {
    for x in 0..<32 {
      let v = if (x + y) % 2 == 0 { 235 } else { 20 }
      checker.set_rgb(x, y, v, v, v)
      let g = x * 255 / 31
      smooth.set_rgb(x, y, g, g, g)
    }
  }
  let checker_score = sharpness_score(checker)
  let smooth_score = sharpness_score(smooth)
  inspect(checker_score > smooth_score, content="true")
  inspect(sharpness_hint(checker_score), content="high")
  inspect(sharpness_hint(smooth_score), content="low")
}

///|
test "fr42 blockiness hints separate block pattern from gradient" {
  let blocky = Image::blank(32, 32)
  let smooth = Image::blank(32, 32)
  for y in 0..<32 {
    for x in 0..<32 {
      let base = x * 255 / 31
      let v = if x % 8 == 0 {
        let bumped = base + 40
        if bumped > 255 { 255 } else { bumped }
      } else {
        base
      }
      blocky.set_rgb(x, y, v, v, v)
      smooth.set_rgb(x, y, base, base, base)
    }
  }
  let blocky_score = blockiness_score(blocky)
  let smooth_score = blockiness_score(smooth)
  inspect(blocky_score > smooth_score, content="true")
  inspect(blockiness_hint(blocky_score), content="high")
  inspect(blockiness_hint(smooth_score), content="low")
}

///|
test "fr42 hint summary is descriptive, not a verdict" {
  let summary = hint_summary(100.0, 1.0)
  inspect(summary.contains("sharp detail"), content="true")
  inspect(summary.contains("no obvious compression artifacts"), content="true")
  let soft = hint_summary(0.0, 3.0)
  inspect(soft.contains("soft/blurred detail"), content="true")
  inspect(soft.contains("visible block/compression artifacts"), content="true")
}

///|
test "fr42 quality_scores matches the single-metric helpers" {
  let img = Image::blank(24, 20)
  for y in 0..<20 {
    for x in 0..<24 {
      img.set_rgb(x, y, x * 9 % 256, y * 11 % 256, (x * y) % 256)
    }
  }
  let (sharp, block) = quality_scores(img)
  inspect(sharp == sharpness_score(img), content="true")
  inspect(block == blockiness_score(img), content="true")
  // images below the hint minimums keep their documented defaults
  let tiny = Image::blank(10, 10)
  let (tiny_sharp, tiny_block) = quality_scores(tiny)
  inspect(tiny_sharp == 0.0, content="true")
  inspect(tiny_block == 1.0, content="true")
}
