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
