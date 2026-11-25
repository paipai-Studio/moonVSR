///|
/// Mean squared error over the RGB channels.
pub fn mse(a : Image, b : Image) -> Double raise {
  if a.width != b.width || a.height != b.height {
    raise Failure::Failure("mse: image size mismatch")
  }
  let n = a.width * a.height * 3
  let mut acc = 0.0
  let mut i = 0
  for _ in 0..<(a.width * a.height) {
    let d0 = a.pixels[i].to_double() - b.pixels[i].to_double()
    let d1 = a.pixels[i + 1].to_double() - b.pixels[i + 1].to_double()
    let d2 = a.pixels[i + 2].to_double() - b.pixels[i + 2].to_double()
    acc = acc + d0 * d0 + d1 * d1 + d2 * d2
    i = i + 4
  }
  acc / n.to_double()
}

///|
/// Peak signal-to-noise ratio in dB, clamped at 99 dB for identical images.
pub fn psnr(a : Image, b : Image) -> Double raise {
  let err = mse(a, b)
  if err <= 0.0 {
    99.0
  } else {
    10.0 * @math.log10(255.0 * 255.0 / err)
  }
}

///|
/// Maximum absolute channel difference, useful for GPU/CPU parity checks.
pub fn max_abs_diff(a : Image, b : Image) -> Int32 raise {
  if a.width != b.width || a.height != b.height {
    raise Failure::Failure("max_abs_diff: image size mismatch")
  }
  let mut worst = 0
  let mut i = 0
  for _ in 0..<(a.width * a.height) {
    for c in 0..<3 {
      let d = (a.pixels[i + c].to_int() - b.pixels[i + c].to_int()).abs()
      if d > worst {
        worst = d
      }
    }
    i = i + 4
  }
  worst
}
