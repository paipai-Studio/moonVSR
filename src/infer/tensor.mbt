///|
/// FR-20 unified inference adapter interface - dense tensor.
///
/// A `Tensor` is the common data currency between the pipeline and any
/// inference backend: row-major, element count = product(dims). Video frames
/// are carried as CHW-free HWC layout `[1, height, width, channels]` with
/// channel count 3 (RGB) or 4 (RGBA) and values in the 0..255 range.
pub struct Tensor {
  dims : Array[Int32]
  data : Array[Double]
}

///|
pub fn Tensor::make(dims : Array[Int32], data : Array[Double]) -> Tensor raise {
  if dims.length() == 0 {
    raise Failure::Failure("tensor dims must not be empty")
  }
  let mut size : Int64 = 1L
  for d in dims {
    if d <= 0 {
      raise Failure::Failure("tensor dim must be positive, got \{d}")
    }
    size = size * d.to_int64()
    if size > 2147483647L {
      raise Failure::Failure("tensor is too large (\{size} elements)")
    }
  }
  if data.length() != size.to_int() {
    raise Failure::Failure(
      "tensor data mismatch: dims imply \{size} elements, got \{data.length()}",
    )
  }
  { dims, data, }
}

///|
/// Row-major element offset for a full-rank coordinate set.
pub fn Tensor::index(self : Tensor, coords : Array[Int32]) -> Int32 raise {
  if coords.length() != self.dims.length() {
    raise Failure::Failure(
      "tensor rank mismatch: \{self.dims.length()} dims, \{coords.length()} coords",
    )
  }
  let mut off = 0
  for i in 0..<self.dims.length() {
    let c = coords[i]
    if c < 0 || c >= self.dims[i] {
      raise Failure::Failure(
        "tensor coord \{i}=\{c} out of range 0..<\{self.dims[i]}",
      )
    }
    off = off * self.dims[i] + c
  }
  off
}

///|
/// Human-readable shape, e.g. "[1,16,12,3]"; used in run summaries.
pub fn Tensor::shape(self : Tensor) -> String {
  let mut s = "["
  for i in 0..<self.dims.length() {
    if i > 0 {
      s = s + ","
    }
    s = s + self.dims[i].to_string()
  }
  s + "]"
}

///|
pub fn Tensor::elements(self : Tensor) -> Int32 {
  self.data.length()
}

///|
/// For an HWC frame tensor `[1, height, width, channels]`, returns
/// (height, width, channels) and validates the leading batch dim of 1.
pub fn Tensor::hwc(self : Tensor) -> (Int32, Int32, Int32) raise {
  if self.dims.length() != 4 || self.dims[0] != 1 {
    raise Failure::Failure(
      "frame tensor must be [1,H,W,C], got \{self.shape()}",
    )
  }
  (self.dims[1], self.dims[2], self.dims[3])
}
