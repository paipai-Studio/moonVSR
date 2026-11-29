///|
/// FR-42: no-reference quality hints. These metrics look only at the produced
/// frames (no ground truth): a Laplacian-based sharpness score and an 8x8
/// block-boundary ratio as a coarse compression-artifact estimate. They are
/// advisory and intentionally reported as qualitative levels, not hard
/// measurements.

///|
/// Qualitative level used for FR-42 hints.
pub enum QualityLevel {
  Low
  Medium
  High
}

///|
pub fn QualityLevel::label(self : QualityLevel) -> String {
  match self {
    Low => "low"
    Medium => "medium"
    High => "high"
  }
}

///|
fn luma_at(img : Image, x : Int32, y : Int32) -> Double {
  let i = img.pixel_offset(x, y)
  0.299 * img.pixels[i].to_double() +
  0.587 * img.pixels[i + 1].to_double() +
  0.114 * img.pixels[i + 2].to_double()
}

///|
/// Mean absolute Laplacian response on the luma channel. Smooth/blurred frames
/// score near zero; detailed or sharp frames score higher.
pub fn sharpness_score(img : Image) -> Double {
  if img.width < 3 || img.height < 3 {
    return 0.0
  }
  let mut acc = 0.0
  for y in 1..<(img.height - 1) {
    for x in 1..<(img.width - 1) {
      let c = luma_at(img, x, y)
      let lap = 4.0 * c -
        luma_at(img, x - 1, y) -
        luma_at(img, x + 1, y) -
        luma_at(img, x, y - 1) -
        luma_at(img, x, y + 1)
      acc = acc + (if lap < 0.0 { -lap } else { lap })
    }
  }
  acc / ((img.width - 2) * (img.height - 2)).to_double()
}

///|
/// Coarse blockiness estimate: mean luma step across 8x8 block boundaries
/// divided by the mean step inside blocks. A value around 1 means no obvious
/// block grid; larger values suggest block/compression artifacts.
pub fn blockiness_score(img : Image) -> Double {
  if img.width < 16 || img.height < 16 {
    return 1.0
  }
  let mut boundary_acc = 0.0
  let mut boundary_cnt = 0
  let mut inner_acc = 0.0
  let mut inner_cnt = 0
  for y in 0..<img.height {
    for x in 1..<img.width {
      let d = luma_at(img, x, y) - luma_at(img, x - 1, y)
      let step = if d < 0.0 { -d } else { d }
      if x % 8 == 0 {
        boundary_acc = boundary_acc + step
        boundary_cnt = boundary_cnt + 1
      } else {
        inner_acc = inner_acc + step
        inner_cnt = inner_cnt + 1
      }
    }
  }
  for x in 0..<img.width {
    for y in 1..<img.height {
      let d = luma_at(img, x, y) - luma_at(img, x, y - 1)
      let step = if d < 0.0 { -d } else { d }
      if y % 8 == 0 {
        boundary_acc = boundary_acc + step
        boundary_cnt = boundary_cnt + 1
      } else {
        inner_acc = inner_acc + step
        inner_cnt = inner_cnt + 1
      }
    }
  }
  let boundary_mean = if boundary_cnt > 0 {
    boundary_acc / boundary_cnt.to_double()
  } else {
    0.0
  }
  let inner_mean = if inner_cnt > 0 {
    inner_acc / inner_cnt.to_double()
  } else {
    0.0
  }
  boundary_mean / (inner_mean + 0.5)
}

///|
/// Sharpness buckets: advisory thresholds for the qualitative hint.
pub fn sharpness_level(score : Double) -> QualityLevel {
  if score < 8.0 {
    Low
  } else if score < 40.0 {
    Medium
  } else {
    High
  }
}

///|
/// Blockiness buckets: advisory thresholds for the qualitative hint.
pub fn blockiness_level(score : Double) -> QualityLevel {
  if score < 1.3 {
    Low
  } else if score < 1.8 {
    Medium
  } else {
    High
  }
}

///|
/// FR-42: qualitative sharpness hint ("low"/"medium"/"high").
pub fn sharpness_hint(score : Double) -> String {
  sharpness_level(score).label()
}

///|
/// FR-42: qualitative compression-artifact hint ("low"/"medium"/"high").
pub fn blockiness_hint(score : Double) -> String {
  blockiness_level(score).label()
}

///|
/// FR-42: one-line advisory summary derived from both hints. Purely
/// descriptive - callers must not treat it as a pass/fail metric.
pub fn hint_summary(sharpness : Double, blockiness : Double) -> String {
  let detail = match sharpness_level(sharpness) {
    High => "sharp detail"
    Medium => "moderate detail"
    Low => "soft/blurred detail"
  }
  let artifacts = match blockiness_level(blockiness) {
    High => "visible block/compression artifacts"
    Medium => "some compression artifacts"
    Low => "no obvious compression artifacts"
  }
  "\{detail}; \{artifacts}"
}
