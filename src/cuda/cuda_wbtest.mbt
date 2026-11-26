///|
fn cuda_test_frame(width : Int32, height : Int32) -> @core.Image {
  let img = @core.Image::blank(width, height)
  for y in 0..<height {
    for x in 0..<width {
      let checker = (x / 2 + y / 2) % 2 == 0
      img.set_rgb(
        x,
        y,
        x * 255 / width,
        y * 255 / height,
        if checker {
          230
        } else {
          20
        },
      )
    }
  }
  img
}

///|
/// Max channel difference inside an ROI rectangle (FR-14). Coordinates are
/// source pixels; the comparison area is the scaled output region.
fn roi_region_diff(
  a : @core.Image,
  b : @core.Image,
  rx : Int32,
  ry : Int32,
  rw : Int32,
  rh : Int32,
  scale : Int32,
) -> Int32 {
  let x0 = rx * scale
  let y0 = ry * scale
  let x1 = (rx + rw) * scale
  let y1 = (ry + rh) * scale
  let mut max_diff = 0
  for y in y0..<y1 {
    for x in x0..<x1 {
      let (ar, ag, ab) = a.sample_clamped(x, y)
      let (br, bg, bb) = b.sample_clamped(x, y)
      let dr = if ar - br >= 0.0 { ar - br } else { br - ar }
      let dg = if ag - bg >= 0.0 { ag - bg } else { bg - ag }
      let db = if ab - bb >= 0.0 { ab - bb } else { bb - ab }
      let m1 = if dr > dg { dr } else { dg }
      let m2 = if m1 > db { m1 } else { db }
      let d = m2.to_int()
      if d > max_diff {
        max_diff = d
      }
    }
  }
  max_diff
}

///|
test "cuda device is available" {
  if !CudaUpscaler::available() {
    fail("CUDA device unavailable: \{CudaUpscaler::last_error()}")
  }
  let upscaler = try! CudaUpscaler::create()
  inspect(upscaler.device_name.length() > 0, content="true")
  inspect(upscaler.vram_mb > 0, content="true")
}

///|
test "cuda upscale matches cpu reference" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  let gpu = try! upscaler.process(frame, 2, 0.0, 0.0, 1, 0, None)
  inspect(gpu.width, content="32")
  inspect(gpu.height, content="24")
  let cpu = @core.upscale_lanczos(frame, 2)
  let diff = try! @core.max_abs_diff(gpu, cpu)
  inspect(diff <= 3, content="true")
  upscaler.release()
}

///|
test "cuda sharpen and temporal run" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(12, 12)
  let first = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0, None)
  let second = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0, None)
  inspect(second.width, content="24")
  let diff = try! @core.max_abs_diff(first, second)
  inspect(diff <= 1, content="true")
  upscaler.reset_temporal()
  let third = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0, None)
  let diff2 = try! @core.max_abs_diff(first, third)
  inspect(diff2, content="0")
  upscaler.release()
}

///|
test "cuda upscale scale factors" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(8, 8)
  for scale in [1, 2, 3, 4] {
    let out = try! upscaler.process(frame, scale, 0.0, 0.0, 1, 0, None)
    inspect(out.width, content="\{8 * scale}")
    inspect(out.height, content="\{8 * scale}")
  }
  upscaler.release()
}

///|
test "cuda rejects invalid window and tile" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(8, 8)
  for window in [0, 2, 4, 6, 8, -1] {
    let failed = try {
      ignore(upscaler.process(frame, 2, 0.0, 0.0, window, 0, None))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
  for tile in [1, 16, 31, 2049, 4096, -1] {
    let failed = try {
      ignore(upscaler.process(frame, 2, 0.0, 0.0, 1, tile, None))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
  upscaler.release()
}

///|
test "cuda sequence head shrinks window to match window 1" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let head7 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0, None)
  upscaler.reset_temporal()
  let head1 = try! upscaler.process(frame, 2, 0.5, 0.4, 1, 0, None)
  let diff = try! @core.max_abs_diff(head7, head1)
  inspect(diff, content="0")
  upscaler.release()
}

///|
test "cuda temporal window accumulates history" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let a1 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0, None)
  let a2 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0, None)
  let a3 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0, None)
  let a4 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0, None)
  inspect(a1.width, content="32")
  upscaler.reset_temporal()
  let plain = try! upscaler.process(frame, 2, 0.5, 0.0, 1, 0, None)
  let head_diff = try! @core.max_abs_diff(a1, plain)
  inspect(head_diff, content="0")
  let blended_diff = try! @core.max_abs_diff(a4, plain)
  inspect(blended_diff > 0, content="true")
  ignore(a2)
  ignore(a3)
  upscaler.release()
}

///|
test "cuda temporal window matches cpu reference" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let first = try! upscaler.process(frame, 2, 0.5, 0.4, 3, 0, None)
  let second = try! upscaler.process(frame, 2, 0.5, 0.4, 3, 0, None)
  let cpu_cur = @core.sharpen_edge_aware(@core.upscale_lanczos(frame, 2), 0.5)
  let cpu = @core.temporal_blend_window(cpu_cur, [first], [400])
  let diff = try! @core.max_abs_diff(second, cpu)
  inspect(diff <= 4, content="true")
  upscaler.release()
}

///|
/// FR-12: tiled execution must be pixel-exact with the untiled path, window
/// fusion included (two frames so the finish pass reads tile-local cur with
/// its 1px halo and full-frame history).
test "cuda tiled run matches untiled run" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(17, 13)
  let outputs_whole : Array[@core.Image] = []
  upscaler.reset_temporal()
  for _ in 0..<3 {
    outputs_whole.push(try! upscaler.process(frame, 2, 0.5, 0.4, 5, 0, None))
  }
  upscaler.reset_temporal()
  for tile in [32, 48] {
    upscaler.reset_temporal()
    for i in 0..<3 {
      let tiled = try! upscaler.process(frame, 2, 0.5, 0.4, 5, tile, None)
      let diff = try! @core.max_abs_diff(tiled, outputs_whole[i])
      inspect(diff, content="0")
    }
  }
  upscaler.release()
}

///|
/// FR-14: region-of-interest output inside the ROI must be pixel-identical
/// to a whole-frame run (temporal off), and the frame size must not change.
test "cuda roi matches whole-frame run inside roi" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(24, 18)
  let whole = try! upscaler.process(frame, 2, 0.6, 0.0, 1, 0, None)
  let roied = try! upscaler.process(frame, 2, 0.6, 0.0, 1, 0, Some((6, 4, 12, 9)))
  inspect(roied.width, content="48")
  inspect(roied.height, content="36")
  let roi_diff = roi_region_diff(roied, whole, 6, 4, 12, 9, 2)
  inspect(roi_diff, content="0")
  // Outside the ROI the content is not enhanced: it must differ from the
  // whole-frame run (bilinear resample vs Lanczos + sharpen).
  let outside_diff = try! @core.max_abs_diff(roied, whole)
  inspect(outside_diff > 0, content="true")
  upscaler.release()
}

///|
test "cuda roi with tiles matches untiled roi run" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(48, 36)
  let roied = try! upscaler.process(frame, 2, 0.6, 0.0, 1, 0, Some((8, 6, 32, 24)))
  let tiled = try! upscaler.process(frame, 2, 0.6, 0.0, 1, 32, Some((8, 6, 32, 24)))
  let diff = try! @core.max_abs_diff(tiled, roied)
  inspect(diff, content="0")
  upscaler.release()
}

///|
test "cuda rejects roi outside frame" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  let out_of_bounds = try {
    ignore(upscaler.process(frame, 2, 0.0, 0.0, 1, 0, Some((10, 0, 8, 8))))
    false
  } catch {
    _ => true
  }
  inspect(out_of_bounds, content="true")
  let empty_roi = try {
    ignore(upscaler.process(frame, 2, 0.0, 0.0, 1, 0, Some((0, 0, 0, 8))))
    false
  } catch {
    _ => true
  }
  inspect(empty_roi, content="true")
  upscaler.release()
}

///|
test "cuda batch entry is available (FR-25)" {
  let upscaler = try! CudaUpscaler::create()
  inspect(upscaler.batch_available(), content="true")
  upscaler.release()
}

///|
test "cuda batch matches per-frame output (FR-25)" {
  let upscaler = try! CudaUpscaler::create()
  let frames : Array[@core.Image] = []
  for i in 0..<3 {
    let img = @core.Image::blank(20, 14)
    for y in 0..<14 {
      for x in 0..<20 {
        img.set_rgb(x, y, (x * 12 + i * 50) % 256, (y * 18 + i * 30) % 256, 77)
      }
    }
    frames.push(img)
  }
  let batched = try! upscaler.process_batch(frames, 2, 0.5, 0.0, 1)
  inspect(batched.length(), content="3")
  upscaler.reset_temporal()
  for i in 0..<3 {
    let single = try! upscaler.process(frames[i], 2, 0.5, 0.0, 1, 0, None)
    let diff = try! @core.max_abs_diff(batched[i], single)
    inspect(diff, content="0")
  }
  upscaler.release()
}

///|
test "cuda batch temporal matches per-frame order (FR-25)" {
  let upscaler = try! CudaUpscaler::create()
  let frames : Array[@core.Image] = []
  for i in 0..<4 {
    let img = @core.Image::blank(16, 12)
    for y in 0..<12 {
      for x in 0..<16 {
        img.set_rgb(x, y, (x * 15 + i * 40) % 256, (y * 20 + i * 25) % 256, 130)
      }
    }
    frames.push(img)
  }
  // batched run with temporal fusion: frame z must see the same history as
  // per-frame execution would (batch outputs 0..z-1 first)
  let batched = try! upscaler.process_batch(frames, 2, 0.4, 0.4, 3)
  upscaler.reset_temporal()
  for i in 0..<4 {
    let single = try! upscaler.process(frames[i], 2, 0.4, 0.4, 3, 0, None)
    let diff = try! @core.max_abs_diff(batched[i], single)
    inspect(diff, content="0")
  }
  upscaler.release()
}

///|
test "cuda batch rejects invalid input (FR-25)" {
  let upscaler = try! CudaUpscaler::create()
  let frame = @core.Image::blank(8, 6)
  // empty batch
  let empty : Array[@core.Image] = []
  let bad_empty = try {
    ignore(upscaler.process_batch(empty, 2, 0.0, 0.0, 1))
    false
  } catch {
    msg => "\{msg}".contains("batch size must be within 1..8")
  }
  inspect(bad_empty, content="true")
  // oversized batch
  let many : Array[@core.Image] = []
  for _i in 0..<9 {
    many.push(frame)
  }
  let bad_many = try {
    ignore(upscaler.process_batch(many, 2, 0.0, 0.0, 1))
    false
  } catch {
    msg => "\{msg}".contains("batch size must be within 1..8")
  }
  inspect(bad_many, content="true")
  // mixed resolutions
  let mixed : Array[@core.Image] = [frame, @core.Image::blank(10, 8)]
  let bad_mixed = try {
    ignore(upscaler.process_batch(mixed, 2, 0.0, 0.0, 1))
    false
  } catch {
    msg => "\{msg}".contains("batch frames must share one resolution")
  }
  inspect(bad_mixed, content="true")
  upscaler.release()
}
