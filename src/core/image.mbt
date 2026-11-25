///|
/// A packed 8-bit RGBA image. Pixel data is stored row-major with 4 bytes per pixel.
pub struct Image {
  width : Int32
  height : Int32
  pixels : Array[Byte]
}

///|
pub fn Image::blank(width : Int32, height : Int32) -> Image {
  { width, height, pixels: Array::make(width * height * 4, b'\x00'), }
}

///|
pub fn Image::pixel_offset(img : Image, x : Int32, y : Int32) -> Int32 {
  (y * img.width + x) * 4
}

///|
pub fn Image::set_rgb(
  img : Image,
  x : Int32,
  y : Int32,
  r : Int32,
  g : Int32,
  b : Int32,
) -> Unit {
  let i = img.pixel_offset(x, y)
  img.pixels[i] = clamp_byte(r)
  img.pixels[i + 1] = clamp_byte(g)
  img.pixels[i + 2] = clamp_byte(b)
  img.pixels[i + 3] = b'\xFF'
}

///|
pub fn clamp_byte(v : Int32) -> Byte {
  if v < 0 {
    b'\x00'
  } else if v > 255 {
    b'\xFF'
  } else {
    v.to_byte()
  }
}

///|
pub fn clamp_double(v : Double, lo : Double, hi : Double) -> Double {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
pub fn to_byte_from_double(v : Double) -> Byte {
  clamp_byte((v + 0.5).to_int())
}

///|
pub fn Image::sample_clamped(
  img : Image,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let cx = if x < 0 { 0 } else if x >= img.width { img.width - 1 } else { x }
  let cy = if y < 0 { 0 } else if y >= img.height { img.height - 1 } else { y }
  let i = img.pixel_offset(cx, cy)
  (
    img.pixels[i].to_double(),
    img.pixels[i + 1].to_double(),
    img.pixels[i + 2].to_double(),
  )
}

///|
/// Copies the RGBA payload out as an immutable byte buffer (GPU transfer friendly).
pub fn Image::to_rgba_bytes(img : Image) -> Bytes {
  Bytes::from_array(img.pixels[:])
}

///|
/// Builds an image from an RGBA byte payload without re-packing pixels.
pub fn Image::from_rgba_bytes(
  width : Int32,
  height : Int32,
  data : Bytes,
) -> Image {
  { width, height, pixels: data.to_array(), }
}
