///|
/// Size of the Lanczos window used for the separable up-sampling kernel.
pub const LANCZOS_A : Double = 3.0

///|
fn sinc(x : Double) -> Double {
  let ax = x.abs()
  if ax < 1.0e-9 {
    1.0
  } else {
    @math.sin(@math.PI * x) / (@math.PI * x)
  }
}

///|
/// The 3-lobe Lanczos kernel `sinc(x) * sinc(x / 3)`.
pub fn lanczos3(d : Double) -> Double {
  if d.abs() >= LANCZOS_A {
    0.0
  } else {
    sinc(d) * sinc(d / LANCZOS_A)
  }
}

///|
/// Number of source taps used by a single output sample.
pub const LANCZOS_TAPS : Int32 = 7

///|
/// Maps an output sample centre to the source coordinate space
/// (`dst` pixel centres land on `src` pixel centres when `scale == 1`).
pub fn source_center(d : Int32, scale : Double) -> Double {
  (d.to_double() + 0.5) / scale - 0.5
}
