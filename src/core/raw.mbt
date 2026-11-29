///|
/// Colour matrix used when converting YUV to RGB.
pub enum ColorMatrix {
  Bt601
  Bt709
}

///|
/// Sample range of the YUV data.
pub enum ColorRange {
  Limited
  Full
}

///|
/// Supported raw (headerless) frame layouts.
pub enum RawFormat {
  Rgb24
  Bgr24
  Rgba8
  Bgra8
  Yuv420p
  Yuv422p
  Yuv444p
  Nv12
}

///|
pub fn RawFormat::from_name(name : String) -> RawFormat raise {
  match name {
    "rgb24" => Rgb24
    "bgr24" => Bgr24
    "rgba" | "rgba8" => Rgba8
    "bgra" | "bgra8" => Bgra8
    "yuv420p" | "i420" => Yuv420p
    "yuv422p" => Yuv422p
    "yuv444p" => Yuv444p
    "nv12" => Nv12
    _ =>
      raise Failure::Failure(
        "unsupported raw format: " +
        name +
        " (rgb24|bgr24|rgba|bgra|yuv420p|yuv422p|yuv444p|nv12)",
      )
  }
}

///|
pub fn ColorMatrix::from_name(name : String) -> ColorMatrix raise {
  match name {
    "bt601" | "601" | "bt470bg" => Bt601
    "bt709" | "709" => Bt709
    _ => raise Failure::Failure("unsupported colour matrix: " + name)
  }
}

///|
pub fn ColorRange::from_name(name : String) -> ColorRange raise {
  match name {
    "limited" | "tv" => Limited
    "full" | "pc" => Full
    _ => raise Failure::Failure("unsupported colour range: " + name)
  }
}

///|
pub fn RawFormat::is_yuv(self : RawFormat) -> Bool {
  match self {
    Rgb24 | Bgr24 | Rgba8 | Bgra8 => false
    Yuv420p | Yuv422p | Yuv444p | Nv12 => true
  }
}

///|
/// Bytes per full frame for this layout.
pub fn RawFormat::frame_size(
  self : RawFormat,
  width : Int,
  height : Int,
) -> Int raise {
  if width <= 0 || height <= 0 {
    raise Failure::Failure("raw frame size requires positive dimensions")
  }
  match self {
    Rgb24 | Bgr24 => width * height * 3
    Rgba8 | Bgra8 => width * height * 4
    Yuv444p => width * height * 3
    Yuv422p => {
      if width % 2 != 0 {
        raise Failure::Failure("yuv422p requires even width")
      }
      width * height + 2 * (width / 2) * height
    }
    Yuv420p | Nv12 => {
      if width % 2 != 0 || height % 2 != 0 {
        raise Failure::Failure("yuv420p/nv12 requires even width and height")
      }
      width * height + 2 * (width / 2) * (height / 2)
    }
  }
}

///|
fn clamp_channel(v : Double) -> Byte {
  if v <= 0.0 {
    b'\x00'
  } else if v >= 255.0 {
    b'\xFF'
  } else {
    (v + 0.5).to_int().to_byte()
  }
}

///|
fn yuv_triplet(
  y : Int,
  u : Int,
  v : Int,
  matrix : ColorMatrix,
  range : ColorRange,
) -> (Double, Double, Double) {
  let yf = y.to_double()
  let uf = u.to_double() - 128.0
  let vf = v.to_double() - 128.0
  match (matrix, range) {
    (Bt601, Limited) => {
      let luma = 1.164 * (yf - 16.0)
      (
        luma + 1.596 * vf,
        luma - 0.391 * uf - 0.813 * vf,
        luma + 2.018 * uf,
      )
    }
    (Bt601, Full) => {
      (
        yf + 1.402 * vf,
        yf - 0.344136 * uf - 0.714136 * vf,
        yf + 1.772 * uf,
      )
    }
    (Bt709, Limited) => {
      let luma = 1.164 * (yf - 16.0)
      (
        luma + 1.793 * vf,
        luma - 0.213 * uf - 0.533 * vf,
        luma + 2.112 * uf,
      )
    }
    (Bt709, Full) => {
      (
        yf + 1.5748 * vf,
        yf - 0.1873 * uf - 0.4681 * vf,
        yf + 1.8556 * uf,
      )
    }
  }
}

///|
fn set_rgb_raw(
  img : Image,
  x : Int,
  y : Int,
  r : Double,
  g : Double,
  b : Double,
) -> Unit {
  let i = img.pixel_offset(x, y)
  img.pixels[i] = clamp_channel(r)
  img.pixels[i + 1] = clamp_channel(g)
  img.pixels[i + 2] = clamp_channel(b)
  img.pixels[i + 3] = b'\xFF'
}

///|
fn decode_rgb(raw : RawFormat, data : Bytes, off : Int, w : Int, h : Int) -> Image {
  let img = Image::blank(w, h)
  let (ri, bi, step) = match raw {
    Rgb24 => (0, 2, 3)
    Bgr24 => (2, 0, 3)
    Rgba8 => (0, 2, 4)
    Bgra8 => (2, 0, 4)
    _ => (0, 2, 3)
  }
  let mut src = off
  for y in 0..<h {
    for x in 0..<w {
      let i = img.pixel_offset(x, y)
      img.pixels[i] = data[src + ri]
      img.pixels[i + 1] = data[src + 1]
      img.pixels[i + 2] = data[src + bi]
      img.pixels[i + 3] = b'\xFF'
      src = src + step
    }
  }
  img
}

///|
fn decode_planar_yuv(
  raw : RawFormat,
  data : Bytes,
  off : Int,
  w : Int,
  h : Int,
  matrix : ColorMatrix,
  range : ColorRange,
) -> Image {
  let img = Image::blank(w, h)
  let y_size = w * h
  let (cw, ch) = match raw {
    Yuv444p => (w, h)
    Yuv422p => (w / 2, h)
    _ => (w / 2, h / 2)
  }
  let u_off = off + y_size
  let v_off = u_off + cw * ch
  let (sx, sy) = match raw {
    Yuv444p => (1, 1)
    Yuv422p => (2, 1)
    _ => (2, 2)
  }
  for y in 0..<h {
    for x in 0..<w {
      let yy = data[off + y * w + x].to_int()
      let uu = data[u_off + (y / sy) * cw + (x / sx)].to_int()
      let vv = data[v_off + (y / sy) * cw + (x / sx)].to_int()
      let (r, g, b) = yuv_triplet(yy, uu, vv, matrix, range)
      set_rgb_raw(img, x, y, r, g, b)
    }
  }
  img
}

///|
fn decode_nv12(
  data : Bytes,
  off : Int,
  w : Int,
  h : Int,
  matrix : ColorMatrix,
  range : ColorRange,
) -> Image {
  let img = Image::blank(w, h)
  let uv_off = off + w * h
  for y in 0..<h {
    for x in 0..<w {
      let yy = data[off + y * w + x].to_int()
      let uv_index = uv_off + (y / 2) * w + (x / 2) * 2
      let uu = data[uv_index].to_int()
      let vv = data[uv_index + 1].to_int()
      let (r, g, b) = yuv_triplet(yy, uu, vv, matrix, range)
      set_rgb_raw(img, x, y, r, g, b)
    }
  }
  img
}

///|
/// Decodes one raw frame starting at `offset` into an RGBA image.
pub fn decode_raw_frame(
  raw : RawFormat,
  data : Bytes,
  offset : Int,
  width : Int,
  height : Int,
  matrix : ColorMatrix,
  range : ColorRange,
) -> Image raise {
  let need = raw.frame_size(width, height)
  if offset < 0 || offset + need > data.length() {
    raise Failure::Failure("raw frame exceeds buffer bounds")
  }
  match raw {
    Rgb24 | Bgr24 | Rgba8 | Bgra8 => decode_rgb(raw, data, offset, width, height)
    Yuv444p | Yuv422p | Yuv420p =>
      decode_planar_yuv(raw, data, offset, width, height, matrix, range)
    Nv12 => decode_nv12(data, offset, width, height, matrix, range)
  }
}

///|
/// Number of complete frames in the buffer; raises when trailing bytes exist.
pub fn raw_frame_count(
  raw : RawFormat,
  data : Bytes,
  width : Int,
  height : Int,
) -> Int raise {
  let need = raw.frame_size(width, height)
  let total = data.length()
  if total % need != 0 {
    raise Failure::Failure(
      "raw buffer size \{total} is not a multiple of frame size \{need}",
    )
  }
  total / need
}
