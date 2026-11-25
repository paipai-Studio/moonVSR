///|
/// FR-22: numeric precision modes for inference adapters.
/// - Fp32 is the full-precision reference path.
/// - Fp16 simulates half-float storage: weights and intermediate values are
///   rounded to a 10-bit mantissa grid.
/// - Int8 simulates symmetric per-tensor quantization: weights and
///   activations are quantize-dequantized on a 127-level grid and conv
///   outputs are rounded to integers.
pub enum Precision {
  Fp32
  Fp16
  Int8
}

///|
pub fn Precision::parse(s : String) -> Precision raise {
  if s == "fp32" {
    Fp32
  } else if s == "fp16" {
    Fp16
  } else if s == "int8" {
    Int8
  } else {
    raise Failure::Failure(
      "invalid precision \"\{s}\" (available: fp32, fp16, int8)",
    )
  }
}

///|
pub fn Precision::label(self : Precision) -> String {
  match self {
    Fp32 => "fp32"
    Fp16 => "fp16"
    Int8 => "int8"
  }
}

///|
pub fn Precision::describe(self : Precision) -> String {
  match self {
    Fp32 => "fp32 (full-precision reference)"
    Fp16 => "fp16 (half-float weight/activation simulation)"
    Int8 => "int8 (symmetric per-tensor quantization)"
  }
}

///|
/// Simulates IEEE-754 half precision by rounding the mantissa to 10 bits:
/// normalize v = m * 2^e with m in [1,2), round m onto the 1/1024 grid and
/// rescale. Zero and already-representable values (e.g. small integers)
/// are unchanged, non-grid values take a relative error of at most 2^-11.
pub fn quantize_fp16(v : Double) -> Double {
  if v == 0.0 {
    return 0.0
  }
  let sign = if v < 0.0 { -1.0 } else { 1.0 }
  let mut a = v * sign
  let mut e = 0
  while a >= 2.0 {
    a = a / 2.0
    e = e + 1
  }
  while a < 1.0 {
    a = a * 2.0
    e = e - 1
  }
  let m = (a * 1024.0 + 0.5).floor() / 1024.0
  let mut out = m
  let mut k = e
  while k > 0 {
    out = out * 2.0
    k = k - 1
  }
  while k < 0 {
    out = out / 2.0
    k = k + 1
  }
  sign * out
}

///|
/// Symmetric per-tensor quantization scale for 127 levels; zero-valued
/// tensors keep an identity scale of 1.0.
pub fn int8_scale(values : Array[Double]) -> Double {
  let mut max_abs = 0.0
  for v in values {
    let a = if v < 0.0 { -v } else { v }
    if a > max_abs {
      max_abs = a
    }
  }
  if max_abs == 0.0 {
    1.0
  } else {
    max_abs / 127.0
  }
}

///|
/// Quantize-dequantize one value on the int8 grid defined by `scale`
/// (round to nearest, clamped to the [-127, 127] code range).
pub fn quantize_int8(v : Double, scale : Double) -> Double {
  let q = if v >= 0.0 {
    (v / scale + 0.5).floor()
  } else {
    -((-v / scale + 0.5).floor())
  }
  let clamped = if q > 127.0 {
    127.0
  } else if q < -127.0 {
    -127.0
  } else {
    q
  }
  clamped * scale
}

///|
/// Round to nearest integer, away from zero (int8 accumulation output).
pub fn round_away(v : Double) -> Double {
  if v >= 0.0 {
    (v + 0.5).floor()
  } else {
    -((-v + 0.5).floor())
  }
}

///|
/// Public constructors so adapter packages can select precision modes
/// without matching on the (package-private) enum constructors directly.
pub fn Precision::fp32() -> Precision {
  Fp32
}

///|
pub fn Precision::fp16() -> Precision {
  Fp16
}

///|
pub fn Precision::int8() -> Precision {
  Int8
}

///|
/// Applies the precision's quantize-dequantize to a payload array (FR-22);
/// fp32 returns the array unchanged, fp16 rounds each value onto the
/// half-float grid and int8 quantize-dequantizes per tensor.
pub fn apply_precision(data : Array[Double], precision : Precision) -> Array[Double] {
  match precision {
    Fp32 => data
    Fp16 => data.map(fn(v) { quantize_fp16(v) })
    Int8 => {
      let s = int8_scale(data)
      data.map(fn(v) { quantize_int8(v, s) })
    }
  }
}
