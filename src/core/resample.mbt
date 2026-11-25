///|
fn lanczos_weights(center : Double) -> Array[Double] {
  let base = center.floor().to_int()
  let weights : Array[Double] = Array::make(LANCZOS_TAPS, 0.0)
  for i in 0..<LANCZOS_TAPS {
    weights[i] = lanczos3((base - 3 + i).to_double() - center)
  }
  weights
}

///|
fn write_pixel_3(
  img : Image,
  x : Int32,
  y : Int32,
  r : Double,
  g : Double,
  b : Double,
) -> Unit {
  let i = img.pixel_offset(x, y)
  img.pixels[i] = to_byte_from_double(r)
  img.pixels[i + 1] = to_byte_from_double(g)
  img.pixels[i + 2] = to_byte_from_double(b)
  img.pixels[i + 3] = b'\xFF'
}

///|
/// Horizontal-only Lanczos3 resampling pass.
pub fn upscale_horizontal(src : Image, dst_width : Int32) -> Image {
  let dst = Image::blank(dst_width, src.height)
  let scale = dst_width.to_double() / src.width.to_double()
  for y in 0..<src.height {
    for x in 0..<dst_width {
      let center = source_center(x, scale)
      let base = center.floor().to_int()
      let weights = lanczos_weights(center)
      let mut sum_w = 0.0
      let mut r = 0.0
      let mut g = 0.0
      let mut b = 0.0
      for i in 0..<LANCZOS_TAPS {
        let (sr, sg, sb) = src.sample_clamped(base - 3 + i, y)
        let w = weights[i]
        r = r + w * sr
        g = g + w * sg
        b = b + w * sb
        sum_w = sum_w + w
      }
      if sum_w.abs() > 1.0e-12 {
        r = r / sum_w
        g = g / sum_w
        b = b / sum_w
      }
      write_pixel_3(dst, x, y, r, g, b)
    }
  }
  dst
}

///|
/// Vertical-only Lanczos3 resampling pass.
pub fn upscale_vertical(src : Image, dst_height : Int32) -> Image {
  let dst = Image::blank(src.width, dst_height)
  let scale = dst_height.to_double() / src.height.to_double()
  for y in 0..<dst_height {
    let center = source_center(y, scale)
    let base = center.floor().to_int()
    let weights = lanczos_weights(center)
    for x in 0..<src.width {
      let mut sum_w = 0.0
      let mut r = 0.0
      let mut g = 0.0
      let mut b = 0.0
      for i in 0..<LANCZOS_TAPS {
        let (sr, sg, sb) = src.sample_clamped(x, base - 3 + i)
        let w = weights[i]
        r = r + w * sr
        g = g + w * sg
        b = b + w * sb
        sum_w = sum_w + w
      }
      if sum_w.abs() > 1.0e-12 {
        r = r / sum_w
        g = g / sum_w
        b = b / sum_w
      }
      write_pixel_3(dst, x, y, r, g, b)
    }
  }
  dst
}

///|
/// Separable Lanczos3 up-sampling by an integer factor (CPU reference path).
pub fn upscale_lanczos(src : Image, scale : Int32) -> Image {
  let horizontal = upscale_horizontal(src, src.width * scale)
  upscale_vertical(horizontal, src.height * scale)
}

///|
/// 3x3 gaussian blur with the separable [1, 2, 1] / 4 kernel.
pub fn gaussian_blur_3(src : Image) -> Image {
  let tmp = Image::blank(src.width, src.height)
  for y in 0..<src.height {
    for x in 0..<src.width {
      let (l0, l1, l2) = src.sample_clamped(x - 1, y)
      let (c0, c1, c2) = src.sample_clamped(x, y)
      let (r0, r1, r2) = src.sample_clamped(x + 1, y)
      write_pixel_3(
        tmp,
        x,
        y,
        (l0 + 2.0 * c0 + r0) * 0.25,
        (l1 + 2.0 * c1 + r1) * 0.25,
        (l2 + 2.0 * c2 + r2) * 0.25,
      )
    }
  }
  let dst = Image::blank(src.width, src.height)
  for y in 0..<src.height {
    for x in 0..<src.width {
      let (t0, t1, t2) = tmp.sample_clamped(x, y - 1)
      let (c0, c1, c2) = tmp.sample_clamped(x, y)
      let (b0, b1, b2) = tmp.sample_clamped(x, y + 1)
      write_pixel_3(
        dst,
        x,
        y,
        (t0 + 2.0 * c0 + b0) * 0.25,
        (t1 + 2.0 * c1 + b1) * 0.25,
        (t2 + 2.0 * c2 + b2) * 0.25,
      )
    }
  }
  dst
}

///|
fn gradient_magnitude(img : Image, x : Int32, y : Int32) -> Double {
  let (l0, l1, l2) = img.sample_clamped(x - 1, y)
  let (r0, r1, r2) = img.sample_clamped(x + 1, y)
  let (t0, t1, t2) = img.sample_clamped(x, y - 1)
  let (b0, b1, b2) = img.sample_clamped(x, y + 1)
  (
    (l0 - r0).abs() +
    (l1 - r1).abs() +
    (l2 - r2).abs() +
    (t0 - b0).abs() +
    (t1 - b1).abs() +
    (t2 - b2).abs()
  ) /
  6.0
}

///|
/// Edge-aware unsharp masking. Flat regions are left untouched, edges get the
/// requested `amount` of high-frequency restoration.
pub fn sharpen_edge_aware(src : Image, amount : Double) -> Image {
  if amount <= 0.0 {
    return copy_image(src)
  }
  let blurred = gaussian_blur_3(src)
  let dst = Image::blank(src.width, src.height)
  for y in 0..<src.height {
    for x in 0..<src.width {
      let (cr, cg, cb) = src.sample_clamped(x, y)
      let (br, bg, bb) = blurred.sample_clamped(x, y)
      let edge = clamp_double(gradient_magnitude(src, x, y) / 12.0, 0.0, 1.0)
      let k = amount * edge
      write_pixel_3(
        dst,
        x,
        y,
        cr + k * (cr - br),
        cg + k * (cg - bg),
        cb + k * (cb - bb),
      )
    }
  }
  dst
}

///|
pub fn copy_image(src : Image) -> Image {
  let dst = Image::blank(src.width, src.height)
  for i in 0..<(src.width * src.height * 4) {
    dst.pixels[i] = src.pixels[i]
  }
  dst
}

///|
fn min3(a : Double, b : Double, c : Double) -> Double {
  let m = if a < b { a } else { b }
  if c < m {
    c
  } else {
    m
  }
}

///|
fn max3(a : Double, b : Double, c : Double) -> Double {
  let m = if a > b { a } else { b }
  if c > m {
    c
  } else {
    m
  }
}

///|
/// Temporal accumulation with neighbourhood clamping (TAA-style anti-ghosting).
/// `weight` is the share of the previous frame kept in the result.
pub fn temporal_blend(cur : Image, prev : Image, weight : Double) -> Image {
  if weight <= 0.0 || prev.width != cur.width || prev.height != cur.height {
    return copy_image(cur)
  }
  let w = clamp_double(weight, 0.0, 0.95)
  let dst = Image::blank(cur.width, cur.height)
  for y in 0..<cur.height {
    for x in 0..<cur.width {
      let (cr, cg, cb) = cur.sample_clamped(x, y)
      let (pr, pg, pb) = prev.sample_clamped(x, y)
      let (l0, l1, l2) = cur.sample_clamped(x - 1, y)
      let (r0, r1, r2) = cur.sample_clamped(x + 1, y)
      let (t0, t1, t2) = cur.sample_clamped(x, y - 1)
      let (b0, b1, b2) = cur.sample_clamped(x, y + 1)
      let nr = clamp_double(pr, min3(l0, cr, r0), max3(l0, cr, r0))
      let ng = clamp_double(pg, min3(l1, cg, r1), max3(l1, cg, r1))
      let nb = clamp_double(pb, min3(l2, cb, r2), max3(l2, cb, r2))
      let cr2 = clamp_double(nr, min(t0, b0), max(t0, b0))
      let cg2 = clamp_double(ng, min(t1, b1), max(t1, b1))
      let cb2 = clamp_double(nb, min(t2, b2), max(t2, b2))
      write_pixel_3(
        dst,
        x,
        y,
        cr + w * (cr2 - cr),
        cg + w * (cg2 - cg),
        cb + w * (cb2 - cb),
      )
    }
  }
  dst
}

///|
fn min(a : Double, b : Double) -> Double {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max(a : Double, b : Double) -> Double {
  if a > b {
    a
  } else {
    b
  }
}
