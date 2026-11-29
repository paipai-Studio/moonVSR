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

///|
/// Window start offsets that cover `size` pixels with `win`-sized windows.
/// Full windows are aligned on the grid; when the size is not a multiple of
/// the window the final window is shifted back to cover the tail, so no
/// pixel is dropped (for sizes divisible by 8 this is exactly the plain grid,
/// keeping the ffmpeg cross-check unchanged).
fn window_starts(size : Int32, win : Int32) -> Array[Int32] {
  let starts : Array[Int32] = []
  if size <= win {
    starts.push(0)
    return starts
  }
  let mut s = 0
  while s + win <= size {
    starts.push(s)
    s = s + win
  }
  if s < size {
    starts.push(size - win)
  }
  starts
}

///|
/// Structural similarity (FR-40): 8x8 windows (or the whole image when a
/// dimension is smaller than 8) on an aligned grid that covers the tail with
/// a shifted final window, per RGB channel with the standard
/// C1=(0.01*L)^2 / C2=(0.03*L)^2 stabilisers. Every window of every channel
/// contributes one sample to a single mean, matching ffmpeg's ssim filter on
/// planar RGB so scores stay cross-comparable with mainstream tools.
pub fn ssim(a : Image, b : Image) -> Double raise {
  if a.width != b.width || a.height != b.height {
    raise Failure::Failure("ssim: image size mismatch")
  }
  if a.width == 0 || a.height == 0 {
    raise Failure::Failure("ssim: image has an empty size")
  }
  let win_w = if a.width < 8 { a.width } else { 8 }
  let win_h = if a.height < 8 { a.height } else { 8 }
  let xs = window_starts(a.width, win_w)
  let ys = window_starts(a.height, win_h)
  let c1 = 6.5025
  let c2 = 58.5225
  let n = (win_w * win_h).to_double()
  let mut acc = 0.0
  let mut count = 0
  for y0 in ys {
    for x0 in xs {
      for c in 0..<3 {
        let mut sa = 0.0
        let mut sb = 0.0
        let mut saa = 0.0
        let mut sbb = 0.0
        let mut sab = 0.0
        for y in 0..<win_h {
          for x in 0..<win_w {
            let i = ((y0 + y) * a.width + x0 + x) * 4 + c
            let va = a.pixels[i].to_double()
            let vb = b.pixels[i].to_double()
            sa = sa + va
            sb = sb + vb
            saa = saa + va * va
            sbb = sbb + vb * vb
            sab = sab + va * vb
          }
        }
        let ua = sa / n
        let ub = sb / n
        let var_a = saa / n - ua * ua
        let var_b = sbb / n - ub * ub
        let cov = sab / n - ua * ub
        acc = acc + ((2.0 * ua * ub + c1) * (2.0 * cov + c2)) /
          ((ua * ua + ub * ub + c1) * (var_a + var_b + c2))
        count = count + 1
      }
    }
  }
  acc / count.to_double()
}
