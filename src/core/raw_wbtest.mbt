///|
test "rgb24 decodes channels in order" {
  let bytes = Bytes::from_array([
    b'\x0A', b'\x14', b'\x1E', b'\xC8', b'\x64', b'\x32',
  ])
  let img = try! decode_raw_frame(Rgb24, bytes, 0, 2, 1, Bt601, Limited)
  let (r0, g0, b0) = img.sample_clamped(0, 0)
  inspect(r0.to_int(), content="10")
  inspect(g0.to_int(), content="20")
  inspect(b0.to_int(), content="30")
  let (r1, g1, b1) = img.sample_clamped(1, 0)
  inspect(r1.to_int(), content="200")
  inspect(g1.to_int(), content="100")
  inspect(b1.to_int(), content="50")
}

///|
test "bgra swaps red and blue" {
  let bytes = Bytes::from_array([b'\x0A', b'\x14', b'\x1E', b'\xFF'])
  let img = try! decode_raw_frame(Bgra8, bytes, 0, 1, 1, Bt601, Limited)
  let (r, g, b) = img.sample_clamped(0, 0)
  inspect(r.to_int(), content="30")
  inspect(g.to_int(), content="20")
  inspect(b.to_int(), content="10")
}

///|
test "yuv420p limited black and white" {
  let black = Bytes::from_array([
    b'\x10', b'\x10', b'\x10', b'\x10', b'\x80', b'\x80',
  ])
  let img = try! decode_raw_frame(Yuv420p, black, 0, 2, 2, Bt601, Limited)
  let (r, g, b) = img.sample_clamped(0, 0)
  inspect(r.to_int(), content="0")
  inspect(g.to_int(), content="0")
  inspect(b.to_int(), content="0")

  let white = Bytes::from_array([
    b'\xEB', b'\xEB', b'\xEB', b'\xEB', b'\x80', b'\x80',
  ])
  let w = try! decode_raw_frame(Yuv420p, white, 0, 2, 2, Bt601, Limited)
  let (wr, wg, wb) = w.sample_clamped(1, 1)
  inspect(wr.to_int(), content="255")
  inspect(wg.to_int(), content="255")
  inspect(wb.to_int(), content="255")
}

///|
test "yuv420p bt601 limited red has no channel swap" {
  // BT.601 limited red: Y=81, U=90, V=240
  let red = Bytes::from_array([
    b'\x51', b'\x51', b'\x51', b'\x51', b'\x5A', b'\xF0',
  ])
  let img = try! decode_raw_frame(Yuv420p, red, 0, 2, 2, Bt601, Limited)
  let (r, g, b) = img.sample_clamped(0, 0)
  if r.to_int() < 250 || g.to_int() > 3 || b.to_int() > 3 {
    fail("expected near-red, got (\{r},\{g},\{b})")
  }
}

///|
test "nv12 matches yuv420p for the same samples" {
  let planar = Bytes::from_array([
    b'\x51', b'\x51', b'\x51', b'\x51', b'\x5A', b'\xF0',
  ])
  let semi = Bytes::from_array([
    b'\x51', b'\x51', b'\x51', b'\x51', b'\x5A', b'\xF0',
  ])
  let a = try! decode_raw_frame(Yuv420p, planar, 0, 2, 2, Bt601, Limited)
  let b = try! decode_raw_frame(Nv12, semi, 0, 2, 2, Bt601, Limited)
  let (ar, ag, ab) = a.sample_clamped(0, 0)
  let (br, bg, bb) = b.sample_clamped(0, 0)
  inspect(ar.to_int(), content="\{br.to_int()}")
  inspect(ag.to_int(), content="\{bg.to_int()}")
  inspect(ab.to_int(), content="\{bb.to_int()}")
}

///|
test "frame size and frame count" {
  inspect(try! Yuv420p.frame_size(320, 180), content="86400")
  inspect(try! Rgb24.frame_size(320, 180), content="172800")
  inspect(try! Nv12.frame_size(320, 180), content="86400")
  inspect(try! Yuv422p.frame_size(320, 180), content="115200")
  let two_frames = Bytes::make(86400 * 2, b'\x00')
  inspect(try! raw_frame_count(Yuv420p, two_frames, 320, 180), content="2")
  let trailing = Bytes::make(86400 * 2 + 1, b'\x00')
  let failed = try {
    ignore(raw_frame_count(Yuv420p, trailing, 320, 180))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}

///|
test "raw decoder rejects truncated frame" {
  let short = Bytes::make(10, b'\x00')
  let failed = try {
    ignore(decode_raw_frame(Rgb24, short, 0, 4, 4, Bt601, Limited))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}

///|
test "odd dimensions rejected for yuv420p" {
  let failed = try {
    ignore(Yuv420p.frame_size(321, 180))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}
