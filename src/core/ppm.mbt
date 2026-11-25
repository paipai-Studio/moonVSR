///|
fn is_whitespace(b : Byte) -> Bool {
  b == b' ' || b == b'\n' || b == b'\r' || b == b'\t'
}

///|
fn is_digit(b : Byte) -> Bool {
  b >= b'0' && b <= b'9'
}

///|
fn skip_whitespace_and_comments(data : Bytes, start : Int32) -> Int32 {
  let n = data.length()
  let mut p = start
  while p < n {
    let b = data[p]
    if is_whitespace(b) {
      p = p + 1
    } else if b == b'#' {
      while p < n && data[p] != b'\n' {
        p = p + 1
      }
    } else {
      break
    }
  }
  p
}

///|
fn read_uint(data : Bytes, start : Int32) -> (Int32, Int32) {
  let n = data.length()
  let mut p = skip_whitespace_and_comments(data, start)
  let mut value = 0
  while p < n && is_digit(data[p]) {
    value = value * 10 + (data[p].to_int() - 48)
    p = p + 1
  }
  (value, p)
}

///|
/// Parses a binary PPM (`P6`) image with 8-bit per channel samples.
pub fn parse_ppm(data : Bytes) -> Image raise {
  let n = data.length()
  if n < 2 || data[0] != b'P' || data[1] != b'6' {
    raise Failure::Failure("not a binary PPM (P6) image")
  }
  let (width, p1) = read_uint(data, 2)
  let (height, p2) = read_uint(data, p1)
  let (max_value, p3) = read_uint(data, p2)
  if width <= 0 || height <= 0 {
    raise Failure::Failure("invalid PPM dimensions")
  }
  if max_value != 255 {
    raise Failure::Failure("only 8-bit PPM (maxval 255) is supported")
  }
  let mut p = p3
  if p < n && is_whitespace(data[p]) {
    p = p + 1
  }
  let expected = width * height * 3
  if n - p < expected {
    raise Failure::Failure("truncated PPM pixel payload")
  }
  let img = Image::blank(width, height)
  let mut src = p
  for y in 0..<height {
    for x in 0..<width {
      let r = data[src].to_int()
      let g = data[src + 1].to_int()
      let b = data[src + 2].to_int()
      img.set_rgb(x, y, r, g, b)
      src = src + 3
    }
  }
  img
}

///|
/// Serialises an image as a binary PPM (`P6`) byte stream.
pub fn encode_ppm(img : Image) -> Array[Byte] {
  let header = "P6\n" +
    img.width.to_string() +
    " " +
    img.height.to_string() +
    "\n255\n"
  let header_bytes = @utf8.encode(header)
  let header_len = header_bytes.length()
  let payload = img.width * img.height * 3
  let out : Array[Byte] = Array::make(header_len + payload, b'\x00')
  for i in 0..<header_len {
    out[i] = header_bytes[i]
  }
  let mut dst = header_len
  for y in 0..<img.height {
    for x in 0..<img.width {
      let i = img.pixel_offset(x, y)
      out[dst] = img.pixels[i]
      out[dst + 1] = img.pixels[i + 1]
      out[dst + 2] = img.pixels[i + 2]
      dst = dst + 3
    }
  }
  out
}

///|
/// Serialises an image as a binary PPM with a leading comment line in the
/// header. FR-22 uses this to tag the numeric precision of the producer,
/// e.g. tag = "precision=fp16". PPM readers (including parse_ppm and the
/// verification tooling) skip `#` comments per the Netpbm spec.
pub fn encode_ppm_with_tag(img : Image, tag : String) -> Array[Byte] {
  if tag == "" {
    return encode_ppm(img)
  }
  let header = "P6\n# \{tag}\n" +
    img.width.to_string() +
    " " +
    img.height.to_string() +
    "\n255\n"
  let header_bytes = @utf8.encode(header)
  let header_len = header_bytes.length()
  let payload = img.width * img.height * 3
  let out : Array[Byte] = Array::make(header_len + payload, b'\x00')
  for i in 0..<header_len {
    out[i] = header_bytes[i]
  }
  let mut dst = header_len
  for y in 0..<img.height {
    for x in 0..<img.width {
      let i = img.pixel_offset(x, y)
      out[dst] = img.pixels[i]
      out[dst + 1] = img.pixels[i + 1]
      out[dst + 2] = img.pixels[i + 2]
      dst = dst + 3
    }
  }
  out
}
