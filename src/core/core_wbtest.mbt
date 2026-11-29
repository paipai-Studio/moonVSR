///|
test "ppm roundtrip keeps pixels" {
  let img = Image::blank(4, 3)
  img.set_rgb(0, 0, 10, 20, 30)
  img.set_rgb(3, 2, 200, 100, 50)
  let bytes = Bytes::from_array(encode_ppm(img)[:])
  let parsed = try! parse_ppm(bytes)
  inspect(parsed.width, content="4")
  inspect(parsed.height, content="3")
  let (r0, g0, b0) = parsed.sample_clamped(0, 0)
  inspect(r0.to_int(), content="10")
  inspect(g0.to_int(), content="20")
  inspect(b0.to_int(), content="30")
  let (r1, g1, b1) = parsed.sample_clamped(3, 2)
  inspect(r1.to_int(), content="200")
  inspect(g1.to_int(), content="100")
  inspect(b1.to_int(), content="50")
}

///|
test "ppm rejects non P6 payload" {
  let bad = Bytes::from_array([b'P', b'3', b'\n'])
  let failed = try {
    ignore(parse_ppm(bad))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}

///|
test "lanczos upsample dimensions" {
  let img = Image::blank(7, 5)
  let up = upscale_lanczos(img, 3)
  inspect(up.width, content="21")
  inspect(up.height, content="15")
}

///|
test "lanczos preserves flat color" {
  let img = Image::blank(8, 8)
  for y in 0..<8 {
    for x in 0..<8 {
      img.set_rgb(x, y, 40, 80, 120)
    }
  }
  let up = upscale_lanczos(img, 2)
  for y in 0..<up.height {
    for x in 0..<up.width {
      let (r, g, b) = up.sample_clamped(x, y)
      if r.to_int() != 40 || g.to_int() != 80 || b.to_int() != 120 {
        fail("flat color drifted at (\{x},\{y})")
      }
    }
  }
}

///|
test "unit scale is near identity" {
  let img = Image::blank(9, 7)
  for y in 0..<7 {
    for x in 0..<9 {
      img.set_rgb(x, y, x * 20, y * 30, 255 - x * 10)
    }
  }
  let up = upscale_lanczos(img, 1)
  inspect(up.width, content="9")
  inspect(max_abs_diff(img, up) <= 1, content="true")
}

///|
test "temporal weight zero keeps current frame" {
  let cur = Image::blank(4, 4)
  let prev = Image::blank(4, 4)
  cur.set_rgb(1, 1, 200, 10, 10)
  prev.set_rgb(1, 1, 10, 200, 200)
  let blended = temporal_blend(cur, prev, 0.0)
  let (r, g, b) = blended.sample_clamped(1, 1)
  inspect(r.to_int(), content="200")
  inspect(g.to_int(), content="10")
  inspect(b.to_int(), content="10")
}

///|
test "temporal neighbourhood clamp suppresses ghosting" {
  let cur = Image::blank(4, 4)
  let prev = Image::blank(4, 4)
  for y in 0..<4 {
    for x in 0..<4 {
      cur.set_rgb(x, y, 100, 100, 100)
      prev.set_rgb(x, y, 104, 104, 104)
    }
  }
  let blended = temporal_blend(cur, prev, 0.9)
  let (r, g, b) = blended.sample_clamped(2, 2)
  inspect(r.to_int(), content="100")
  inspect(g.to_int(), content="100")
  inspect(b.to_int(), content="100")
}

///|
test "psnr identical images is high" {
  let img = Image::blank(4, 4)
  img.set_rgb(2, 2, 12, 34, 56)
  inspect(try! (psnr(img, img) > 90.0), content="true")
}

///|
test "ssim identical images is exactly one" {
  let img = Image::blank(16, 16)
  img.set_rgb(3, 5, 12, 34, 56)
  inspect(try! (ssim(img, img) > 0.999999), content="true")
}

///|
test "ssim of different images stays below one" {
  let a = Image::blank(16, 16)
  let b = Image::blank(16, 16)
  for y in 0..<16 {
    for x in 0..<16 {
      a.set_rgb(x, y, (x * 16) % 256, (y * 16) % 256, 96)
      b.set_rgb(x, y, (y * 16) % 256, (x * 16) % 256, 160)
    }
  }
  inspect(try! (ssim(a, b) < 1.0), content="true")
  inspect(try! (ssim(a, b) > 0.0), content="true")
}

///|
test "ssim rejects size mismatch" {
  let a = Image::blank(16, 16)
  let b = Image::blank(8, 16)
  let failed_size = try {
    ignore(ssim(a, b))
    false
  } catch {
    _ => true
  }
  inspect(failed_size, content="true")
}

///|
test "ssim handles images smaller than one window" {
  let tiny = Image::blank(4, 4)
  tiny.set_rgb(1, 1, 80, 40, 20)
  inspect(try! (ssim(tiny, tiny) > 0.999999), content="true")
  let tiny_b = Image::blank(4, 4)
  tiny_b.set_rgb(1, 1, 200, 200, 200)
  inspect(try! (ssim(tiny, tiny_b) < 1.0), content="true")
  inspect(try! (ssim(tiny, tiny_b) > 0.0), content="true")
}

///|
test "ssim covers non-multiple tail rows and columns" {
  let a = Image::blank(13, 11)
  let b = Image::blank(13, 11)
  // the change lives in the tail region a plain 8x8 grid would drop
  b.set_rgb(12, 10, 255, 255, 255)
  inspect(try! (ssim(a, a) > 0.999999), content="true")
  inspect(try! (ssim(a, b) < 1.0), content="true")
}

///|
test "sharpen amount zero is identity" {
  let img = Image::blank(5, 5)
  img.set_rgb(2, 2, 255, 255, 255)
  let out = sharpen_edge_aware(img, 0.0)
  inspect(max_abs_diff(img, out), content="0")
}

///|
test "temporal blend window without history is identity" {
  let cur = Image::blank(3, 3)
  cur.set_rgb(1, 1, 7, 8, 9)
  let out = temporal_blend_window(cur, [], [])
  inspect(max_abs_diff(cur, out), content="0")
}

///|
test "temporal blend window blends one history frame" {
  let cur = Image::blank(4, 4)
  let hist = Image::blank(4, 4)
  cur.set_rgb(1, 1, 200, 10, 10)
  hist.set_rgb(1, 1, 10, 200, 200)
  let blended = temporal_blend_window(cur, [hist], [400])
  let (r, g, b) = blended.sample_clamped(1, 1)
  inspect(r.to_int(), content="124")
  inspect(g.to_int(), content="10")
  inspect(b.to_int(), content="10")
}

///|
test "temporal blend window weights newest history most" {
  let cur = Image::blank(4, 4)
  let newest = Image::blank(4, 4)
  let oldest = Image::blank(4, 4)
  cur.set_rgb(1, 1, 200, 10, 10)
  newest.set_rgb(1, 1, 100, 10, 10)
  oldest.set_rgb(1, 1, 20, 10, 10)
  let blended = temporal_blend_window(cur, [newest, oldest], [600, 300])
  let (r, _, _) = blended.sample_clamped(1, 1)
  inspect(r.to_int(), content="86")
}

///|
test "temporal blend window clamps history to neighbourhood" {
  let cur = Image::blank(4, 4)
  let hist = Image::blank(4, 4)
  for y in 0..<4 {
    for x in 0..<4 {
      cur.set_rgb(x, y, 100, 100, 100)
      hist.set_rgb(x, y, 104, 104, 104)
    }
  }
  let blended = temporal_blend_window(cur, [hist], [900])
  let (r, g, b) = blended.sample_clamped(2, 2)
  inspect(r.to_int(), content="100")
  inspect(g.to_int(), content="100")
  inspect(b.to_int(), content="100")
}

///|
test "cpu backend matches the reference pipeline (FR-24)" {
  let frame = Image::blank(10, 7)
  for y in 0..<7 {
    for x in 0..<10 {
      frame.set_rgb(x, y, x * 25 % 256, y * 36 % 256, (x * 7 + y * 11) % 256)
    }
  }
  let cpu = CpuUpscaler::create()
  let out = try! cpu.process(frame, 2, 0.6, 0.0, 1, 0, None)
  inspect(out.width, content="20")
  inspect(out.height, content="14")
  let expected = sharpen_edge_aware(upscale_lanczos(frame, 2), 0.6)
  inspect(try! max_abs_diff(out, expected), content="0")
  cpu.release()
}

///|
test "cpu backend roi keeps full frame size and matches inside (FR-24)" {
  let frame = Image::blank(12, 9)
  for y in 0..<9 {
    for x in 0..<12 {
      frame.set_rgb(x, y, x * 21 % 256, y * 28 % 256, 99)
    }
  }
  let cpu = CpuUpscaler::create()
  let whole = try! cpu.process(frame, 2, 0.6, 0.0, 1, 0, None)
  cpu.reset_temporal()
  let roied = try! cpu.process(frame, 2, 0.6, 0.0, 1, 0, Some((3, 2, 6, 4)))
  inspect(roied.width, content="24")
  inspect(roied.height, content="18")
  // inside the ROI the output equals the whole-frame pipeline run
  let inside = roi_region_diff(roied, whole, 3, 2, 6, 4, 2)
  inspect(inside, content="0")
  // outside the ROI the content stays untouched bilinear -> differs
  inspect(try! max_abs_diff(roied, whole) > 0, content="true")
  cpu.release()
}

///|
test "cpu backend temporal window fuses and resets (FR-24)" {
  let frame = Image::blank(8, 6)
  for y in 0..<6 {
    for x in 0..<8 {
      frame.set_rgb(x, y, x * 30 % 256, y * 40 % 256, 5)
    }
  }
  let cpu = CpuUpscaler::create()
  let first = try! cpu.process(frame, 2, 0.0, 0.4, 3, 0, None)
  let second = try! cpu.process(frame, 2, 0.0, 0.4, 3, 0, None)
  // identical input frames: fusion output equals the no-history first run
  inspect(try! max_abs_diff(first, second), content="0")
  // a moving input changes the fused result
  let moved = Image::blank(8, 6)
  for y in 0..<6 {
    for x in 0..<8 {
      moved.set_rgb(x, y, (x + 3) * 30 % 256, y * 40 % 256, 5)
    }
  }
  let third = try! cpu.process(moved, 2, 0.0, 0.4, 3, 0, None)
  let plain = sharpen_edge_aware(upscale_lanczos(moved, 2), 0.0)
  inspect(try! max_abs_diff(third, plain) > 0, content="true")
  // after reset the output matches the very first (history-free) run
  cpu.reset_temporal()
  let after_reset = try! cpu.process(moved, 2, 0.0, 0.4, 3, 0, None)
  inspect(try! max_abs_diff(after_reset, plain), content="0")
  cpu.release()
}

///|
test "cpu backend rejects invalid parameters (FR-24)" {
  let frame = Image::blank(8, 6)
  let cpu = CpuUpscaler::create()
  let bad_scale = try {
    ignore(cpu.process(frame, 5, 0.0, 0.0, 1, 0, None))
    false
  } catch {
    msg => "\{msg}".contains("scale must be within 1..4")
  }
  inspect(bad_scale, content="true")
  let bad_window = try {
    ignore(cpu.process(frame, 2, 0.0, 0.0, 2, 0, None))
    false
  } catch {
    msg => "\{msg}".contains("window must be one of 1/3/5/7")
  }
  inspect(bad_window, content="true")
  let bad_tile = try {
    ignore(cpu.process(frame, 2, 0.0, 0.0, 1, 16, None))
    false
  } catch {
    msg => "\{msg}".contains("tile must be 0 (off) or within 32..2048")
  }
  inspect(bad_tile, content="true")
  let bad_roi = try {
    ignore(cpu.process(frame, 2, 0.0, 0.0, 1, 0, Some((6, 0, 8, 8))))
    false
  } catch {
    msg => "\{msg}".contains("roi must be within the input frame")
  }
  inspect(bad_roi, content="true")
  cpu.release()
}

///|
test "cpu backend resolution change resets history (FR-24)" {
  let frame = Image::blank(8, 6)
  for y in 0..<6 {
    for x in 0..<8 {
      frame.set_rgb(x, y, x * 30 % 256, y * 40 % 256, 5)
    }
  }
  let cpu = CpuUpscaler::create()
  let _warm = try! cpu.process(frame, 2, 0.0, 0.4, 3, 0, None)
  // scale 3 invalidates the scale-2 history; output must equal a fresh run
  let changed = try! cpu.process(frame, 3, 0.0, 0.4, 3, 0, None)
  let fresh = CpuUpscaler::create()
  let reference = try! fresh.process(frame, 3, 0.0, 0.4, 3, 0, None)
  inspect(try! max_abs_diff(changed, reference), content="0")
  inspect(changed.width, content="24")
  inspect(changed.height, content="18")
  cpu.release()
  fresh.release()
}

///|
test "cpu backend describe identifies the reference device (FR-24)" {
  let cpu = CpuUpscaler::create()
  inspect(cpu.describe(), content="cpu / moonvsr cpu reference (lanczos3)")
  cpu.release()
}

///|
/// Max channel difference inside an ROI rectangle (FR-24 test helper).
/// Coordinates are source pixels; the comparison area is the scaled region.
fn roi_region_diff(
  a : Image,
  b : Image,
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
