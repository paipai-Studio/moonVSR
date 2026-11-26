///|
/// FR-24: pure CPU reference backend for the upscale pipeline. Implements the
/// same semantics as the CUDA / WebGPU backends with the core reference
/// functions: Lanczos3 resample, edge-aware sharpening, causal temporal
/// window fusion (FR-11) and the FR-14 ROI complement filled with bilinear
/// content. Always available - it is the final step of the backend fallback
/// chain (cuda -> webgpu -> cpu).

///|
fn cpu_min_i32(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn cpu_milli(v : Double, hi : Double) -> Int32 {
  (clamp_double(v, 0.0, hi) * 1000.0).to_int()
}

///|
/// Standard bilinear resample of `src` to `dst_w` x `dst_h`. Used by the CPU
/// backend to fill the FR-14 ROI complement with untouched picture content.
fn bilinear_resize(src : Image, dst_w : Int32, dst_h : Int32) -> Image {
  let dst = Image::blank(dst_w, dst_h)
  let sx = src.width.to_double() / dst_w.to_double()
  let sy = src.height.to_double() / dst_h.to_double()
  let max_x = (src.width - 1).to_double()
  let max_y = (src.height - 1).to_double()
  for y in 0..<dst_h {
    let fy = clamp_double((y.to_double() + 0.5) * sy - 0.5, 0.0, max_y)
    let y0 = fy.to_int()
    let y1 = cpu_min_i32(y0 + 1, src.height - 1)
    let ty = fy - y0.to_double()
    for x in 0..<dst_w {
      let fx = clamp_double((x.to_double() + 0.5) * sx - 0.5, 0.0, max_x)
      let x0 = fx.to_int()
      let x1 = cpu_min_i32(x0 + 1, src.width - 1)
      let tx = fx - x0.to_double()
      let (a_r, a_g, a_b) = src.sample_clamped(x0, y0)
      let (b_r, b_g, b_b) = src.sample_clamped(x1, y0)
      let (c_r, c_g, c_b) = src.sample_clamped(x0, y1)
      let (d_r, d_g, d_b) = src.sample_clamped(x1, y1)
      let top_r = a_r * (1.0 - tx) + b_r * tx
      let top_g = a_g * (1.0 - tx) + b_g * tx
      let top_b = a_b * (1.0 - tx) + b_b * tx
      let bot_r = c_r * (1.0 - tx) + d_r * tx
      let bot_g = c_g * (1.0 - tx) + d_g * tx
      let bot_b = c_b * (1.0 - tx) + d_b * tx
      dst.set_rgb(
        x,
        y,
        (top_r * (1.0 - ty) + bot_r * ty + 0.5).to_int(),
        (top_g * (1.0 - ty) + bot_g * ty + 0.5).to_int(),
        (top_b * (1.0 - ty) + bot_b * ty + 0.5).to_int(),
      )
    }
  }
  dst
}

///|
pub struct CpuUpscaler {
  history : Ref[Array[Image]]
}

///|
/// The CPU backend has no device to probe: it is always available.
pub fn CpuUpscaler::create() -> CpuUpscaler {
  let hist : Array[Image] = []
  { history: Ref(hist) }
}

///|
pub fn CpuUpscaler::describe(self : CpuUpscaler) -> String {
  let _ = self
  "cpu / moonvsr cpu reference (lanczos3)"
}

///|
pub fn CpuUpscaler::process(
  self : CpuUpscaler,
  frame : Image,
  scale : Int32,
  sharpen : Double,
  temporal : Double,
  window : Int32,
  tile : Int32,
  roi : (Int32, Int32, Int32, Int32)?,
) -> Image raise {
  // FR-12: the CPU reference processes the whole area in a single pass;
  // tiled execution is mathematically identical (the GPU/CUDA backends
  // assert tiled == untiled pixel equality), so `tile` is validated only.
  if tile != 0 && (tile < 32 || tile > 2048) {
    raise Failure::Failure("tile must be 0 (off) or within 32..2048")
  }
  if scale < 1 || scale > 4 {
    raise Failure::Failure("scale must be within 1..4")
  }
  if sharpen < 0.0 || sharpen > 1.5 {
    raise Failure::Failure("sharpen must be within 0.0..1.5")
  }
  if temporal < 0.0 || temporal > 0.9 {
    raise Failure::Failure("temporal weight must be within 0.0..0.9")
  }
  if window != 1 && window != 3 && window != 5 && window != 7 {
    raise Failure::Failure("window must be one of 1/3/5/7")
  }
  let (roi_x, roi_y, roi_w, roi_h) = match roi {
    Some((rx, ry, rw, rh)) => {
      if rx < 0 || ry < 0 || rw <= 0 || rh <= 0 {
        raise Failure::Failure("roi must be x,y,w,h with x,y >= 0 and w,h > 0")
      }
      if rx + rw > frame.width || ry + rh > frame.height {
        raise Failure::Failure(
          "roi must be within the input frame (\{frame.width}x\{frame.height})",
        )
      }
      (rx, ry, rw, rh)
    }
    None => (0, 0, 0, 0)
  }
  let dst_w = frame.width * scale
  let dst_h = frame.height * scale
  // Temporal window (FR-11): causal window over previous outputs at the
  // same resolution; a resolution change invalidates the history.
  if self.history.val.length() > 0 {
    let last = self.history.val[self.history.val.length() - 1]
    if last.width != dst_w || last.height != dst_h {
      self.history.val = []
    }
  }
  let half = (window - 1) / 2
  let hist = self.history.val
  let usable : Array[Image] = []
  let mut idx = hist.length()
  while idx > 0 && usable.length() < half {
    idx = idx - 1
    usable.push(hist[idx])
  }
  let count = usable.length()
  // newest history frame carries the largest weight (matches the GPU/CUDA
  // weight schedule temporal * (count - i) / denom)
  let weights : Array[Int32] = []
  if count > 0 && temporal > 0.0 {
    let denom = (count * (count + 1)).to_double() / 2.0
    for i in 0..<count {
      weights.push(cpu_milli(temporal * (count - i).to_double() / denom, 0.9))
    }
  }
  // 1. Lanczos3 upsample of the whole frame (CPU reference path)
  let upsampled = upscale_lanczos(frame, scale)
  // 2. edge-aware sharpening
  let enhanced = if sharpen > 0.0 {
    sharpen_edge_aware(upsampled, sharpen)
  } else {
    upsampled
  }
  // 3. temporal fusion against the previous outputs
  let fused = if weights.length() > 0 {
    temporal_blend_window(enhanced, usable, weights)
  } else {
    enhanced
  }
  // 4. FR-14 ROI: outside the ROI rectangle the untouched bilinear content
  // stands in; inside it the full pipeline result is kept.
  let result = if roi_w > 0 {
    let merged = bilinear_resize(frame, dst_w, dst_h)
    let x0 = roi_x * scale
    let y0 = roi_y * scale
    let x1 = (roi_x + roi_w) * scale
    let y1 = (roi_y + roi_h) * scale
    for y in y0..<y1 {
      for x in x0..<x1 {
        let si = fused.pixel_offset(x, y)
        let di = merged.pixel_offset(x, y)
        merged.pixels[di] = fused.pixels[si]
        merged.pixels[di + 1] = fused.pixels[si + 1]
        merged.pixels[di + 2] = fused.pixels[si + 2]
        merged.pixels[di + 3] = fused.pixels[si + 3]
      }
    }
    merged
  } else {
    fused
  }
  // history bookkeeping (aligns with the GPU/CUDA backends)
  self.history.val.push(result)
  let hist_cap = if half < 1 { 1 } else { half }
  if self.history.val.length() > hist_cap {
    let old = self.history.val
    let trimmed : Array[Image] = []
    let start = old.length() - hist_cap
    for i in start..<old.length() {
      trimmed.push(old[i])
    }
    self.history.val = trimmed
  }
  result
}

///|
pub fn CpuUpscaler::reset_temporal(self : CpuUpscaler) -> Unit {
  self.history.val = []
}

///|
/// Nothing to release for the CPU backend; kept for Processor symmetry.
pub fn CpuUpscaler::release(self : CpuUpscaler) -> Unit {
  let _ = self
}
