///|
/// FR-20 sample model: bilinear upsample by `scale`, then a fixed 3x3 kernel
/// convolution, blended as out = mix*conv + (1-mix)*up (clamped to 0..255).
/// Weights live in a JSON model file so loading is a real parse+validate step.
struct SampleModel {
  name : String
  scale : Int32
  kernel : Array[Array[Double]]
  mix : Double
  mut input : Tensor?
}

///|
/// CPU-hosted sample adapter for the FR-20 unified inference interface.
/// Slots hold Option[SampleModel] so an explicit release invalidates the
/// handle while indices of other models stay stable. `precision` selects
/// the numeric path applied to weights and intermediate values (FR-22).
pub struct SampleAdapter {
  released : Ref[Bool]
  slots : Ref[Array[SampleModel?]]
  precision : Precision
}

///|
pub const SAMPLE_INPUT_NAME : String = "frame"

///|
pub const SAMPLE_FORMAT : String = "moonvsr-sample-model/1"

///|
pub fn SampleAdapter::create() -> SampleAdapter {
  SampleAdapter::create_with_precision(Fp32)
}

///|
pub fn SampleAdapter::create_with_precision(precision : Precision) -> SampleAdapter {
  {
    released: Ref(false),
    slots: Ref(([] : Array[SampleModel?])),
    precision,
  }
}

///|
fn SampleAdapter::ensure_alive(self : SampleAdapter) -> Unit raise {
  if self.released.val {
    raise Failure::Failure("sample adapter is released")
  }
}

///|
fn SampleAdapter::slot_model(
  self : SampleAdapter,
  handle : ModelHandle,
) -> SampleModel raise {
  if handle.backend != "sample-cpu" {
    raise Failure::Failure(
      "model handle belongs to \{handle.backend}, not sample-cpu",
    )
  }
  if handle.token < 0 || handle.token >= self.slots.val.length() {
    raise Failure::Failure("unknown model token \{handle.token}")
  }
  match self.slots.val[handle.token] {
    Some(model) => model
    None =>
      raise Failure::Failure(
        "model \{handle.name} was already released from this adapter",
      )
  }
}

///|
fn json_field(obj : Map[String, Json], key : String) -> Json raise {
  match obj.get(key) {
    Some(v) => v
    None => raise Failure::Failure("model field missing: \{key}")
  }
}

///|
fn json_string(obj : Map[String, Json], key : String) -> String raise {
  match json_field(obj, key) {
    String(s) => s
    _ => raise Failure::Failure("model field \{key} must be a string")
  }
}

///|
fn json_number(
  obj : Map[String, Json],
  key : String,
  lo : Double,
  hi : Double,
) -> Double raise {
  let n = match json_field(obj, key) {
    Number(n, ..) => n
    _ => raise Failure::Failure("model field \{key} must be a number")
  }
  if n.is_nan() || n < lo || n > hi {
    raise Failure::Failure(
      "model field \{key} must be within \{lo}..\{hi}, got \{n}",
    )
  }
  n
}

///|
fn json_kernel(obj : Map[String, Json]) -> Array[Array[Double]] raise {
  let arr = match json_field(obj, "kernel") {
    Array(a) => a
    _ => raise Failure::Failure("model field kernel must be an array")
  }
  let rows : Array[Array[Double]] = []
  let mut flat : Array[Double]? = None
  if arr.length() == 9 {
    let mut ok = true
    let row : Array[Double] = []
    for item in arr {
      match item {
        Number(n, ..) => row.push(n)
        _ => ok = false
      }
    }
    if ok {
      flat = Some(row)
    }
  }
  match flat {
    Some(row) => {
      // A flat 9-value kernel is split into 3 rows so the layout stays 3x3.
      let mut i = 0
      while i < 9 {
        rows.push([row[i], row[i + 1], row[i + 2]])
        i = i + 3
      }
    }
    None => {
      if arr.length() != 3 {
        raise Failure::Failure("model kernel must be 3x3 rows or 9 values")
      }
      for item in arr {
        let row_json = match item {
          Array(a) => a
          _ =>
            raise Failure::Failure("model kernel rows must be arrays of 3")
        }
        if row_json.length() != 3 {
          raise Failure::Failure("model kernel rows must hold 3 numbers")
        }
        let row : Array[Double] = []
        for cell in row_json {
          match cell {
            Number(n, ..) => row.push(n)
            _ =>
              raise Failure::Failure("model kernel cells must be numbers")
          }
        }
        rows.push(row)
      }
    }
  }
  for row in rows {
    for cell in row {
      if cell.is_nan() {
        raise Failure::Failure("model kernel cells must be finite numbers")
      }
    }
  }
  rows
}

///|
/// Parses and validates the sample-model JSON document (see
/// fixtures/models/sample_unsharp_v1.json for the schema).
fn parse_sample_model(text : String) -> SampleModel raise {
  let json = try {
    @json.parse(text)
  } catch {
    e => raise Failure::Failure("model file is not valid JSON: \{e}")
  }
  let obj = match json {
    Object(o) => o
    _ => raise Failure::Failure("model file must be a JSON object")
  }
  let format = json_string(obj, "format")
  if format != SAMPLE_FORMAT {
    raise Failure::Failure(
      "unsupported model format \{format} (expected \{SAMPLE_FORMAT})",
    )
  }
  let scale_d = json_number(obj, "scale", 1.0, 4.0)
  let scale = scale_d.to_int()
  if scale_d != scale.to_double() {
    raise Failure::Failure("model scale must be an integer within 1..4")
  }
  {
    name: json_string(obj, "name"),
    scale,
    kernel: json_kernel(obj),
    mix: json_number(obj, "mix", 0.0, 1.0),
    input: None,
  }
}

///|
/// Bilinear sample at fractional source coordinates with clamped edges.
/// `data` is the (possibly precision-quantized) HWC plane array.
fn bilinear_sample(
  data : Array[Double],
  h : Int32,
  w : Int32,
  fx : Double,
  fy : Double,
) -> (Double, Double, Double) {
  let x0d = fx.floor()
  let y0d = fy.floor()
  let x0 = x0d.to_int()
  let y0 = y0d.to_int()
  let ax = fx - x0d
  let ay = fy - y0d
  let x1 = x0 + 1
  let y1 = y0 + 1
  let cx0 = if x0 < 0 { 0 } else if x0 >= w { w - 1 } else { x0 }
  let cx1 = if x1 < 0 { 0 } else if x1 >= w { w - 1 } else { x1 }
  let h_m1 = h - 1
  let cy0 = if y0 < 0 { 0 } else if y0 >= h_m1 { h_m1 } else { y0 }
  let cy1 = if y1 < 0 { 0 } else if y1 >= h_m1 { h_m1 } else { y1 }
  let vals : Array[Double] = []
  for c in 0..<3 {
    let p00 = data[(cy0 * w + cx0) * 3 + c]
    let p10 = data[(cy0 * w + cx1) * 3 + c]
    let p01 = data[(cy1 * w + cx0) * 3 + c]
    let p11 = data[(cy1 * w + cx1) * 3 + c]
    let top = p00 + (p10 - p00) * ax
    let bot = p01 + (p11 - p01) * ax
    vals.push(top + (bot - top) * ay)
  }
  (vals[0], vals[1], vals[2])
}

///|
/// Weight array under the selected precision: fp16 rounds each coefficient
/// to the half-float grid; int8 quantize-dequantizes per tensor on the
/// 127-level grid.
fn kernel_for(
  kernel : Array[Array[Double]],
  precision : Precision,
) -> Array[Array[Double]] {
  match precision {
    Fp32 => kernel
    Fp16 => kernel.map(fn(row) { row.map(fn(c) { quantize_fp16(c) }) })
    Int8 => {
      let flat : Array[Double] = []
      for row in kernel {
        for c in row {
          flat.push(c)
        }
      }
      let s = int8_scale(flat)
      kernel.map(fn(row) { row.map(fn(c) { quantize_int8(c, s) }) })
    }
  }
}

///|
fn mix_for(mix : Double, precision : Precision) -> Double {
  match precision {
    Fp32 => mix
    Fp16 => quantize_fp16(mix)
    Int8 => (mix * 127.0 + 0.5).floor() / 127.0
  }
}

///|
/// Runs the sample model over the bound input tensor under `precision`.
fn sample_run(
  model : SampleModel,
  precision : Precision,
  input : Tensor,
) -> Tensor raise {
  let (h, w, c) = input.hwc()
  if c != 3 {
    raise Failure::Failure(
      "sample model expects 3-channel RGB input, got \{c} channels",
    )
  }
  if h > 4096 || w > 4096 {
    raise Failure::Failure("sample model input is limited to 4096x4096")
  }
  let s = model.scale
  let dh = h * s
  let dw = w * s
  let kernel = kernel_for(model.kernel, precision)
  let mix = mix_for(model.mix, precision)
  // Activation quantization on the input plane (FR-22).
  let input_data : Array[Double] = match precision {
    Fp32 => input.data
    Fp16 => input.data.map(fn(v) { quantize_fp16(v) })
    Int8 => {
      let sa = int8_scale(input.data)
      input.data.map(fn(v) { quantize_int8(v, sa) })
    }
  }
  // Intermediate (bilinear) rounding hook per precision.
  let q_mid = fn(v : Double) -> Double {
    match precision {
      Fp32 => v
      Fp16 => quantize_fp16(v)
      Int8 => quantize_int8(v, int8_scale(input.data))
    }
  }
  let up : Array[Double] = Array::make((dh * dw * 3).to_int(), 0.0)
  for y in 0..<dh {
    let fy = (y.to_double() + 0.5) / s.to_double() - 0.5
    for x in 0..<dw {
      let fx = (x.to_double() + 0.5) / s.to_double() - 0.5
      let (r, g, b) = bilinear_sample(input_data, h, w, fx, fy)
      let o = (y * dw + x) * 3
      up[o] = q_mid(r)
      up[o + 1] = q_mid(g)
      up[o + 2] = q_mid(b)
    }
  }
  // Convolution accumulation rounding hook per precision.
  let q_conv = fn(v : Double) -> Double {
    match precision {
      Fp32 => v
      Fp16 => quantize_fp16(v)
      Int8 => round_away(v)
    }
  }
  let out : Array[Double] = Array::make((dh * dw * 3).to_int(), 0.0)
  for y in 0..<dh {
    for x in 0..<dw {
      for c2 in 0..<3 {
        let mut acc = 0.0
        for ky in 0..<3 {
          let sy2 = clamp_int(y + ky - 1, 0, dh - 1)
          for kx in 0..<3 {
            let sx2 = clamp_int(x + kx - 1, 0, dw - 1)
            acc = acc + kernel[ky][kx] * up[(sy2 * dw + sx2) * 3 + c2]
          }
        }
        let base = up[(y * dw + x) * 3 + c2]
        let v = mix * q_conv(acc) + (1.0 - mix) * base
        let vq = match precision {
          Fp32 => v
          Fp16 => quantize_fp16(v)
          Int8 => round_away(v)
        }
        out[(y * dw + x) * 3 + c2] = clamp_double255(vq)
      }
    }
  }
  Tensor::make([1, dh, dw, 3], out)
}

///|
fn clamp_int(v : Int32, lo : Int32, hi : Int32) -> Int32 {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
fn clamp_double255(v : Double) -> Double {
  if v < 0.0 {
    0.0
  } else if v > 255.0 {
    255.0
  } else {
    v
  }
}

///|
pub impl InferenceAdapter for SampleAdapter with fn load_model(
  self,
  path,
) -> ModelHandle raise {
  self.ensure_alive()
  let data = try {
    @fs.read_file(path)
  } catch {
    e => raise Failure::Failure("cannot read model file \{path}: \{e}")
  }
  let text = @utf8.decode_lossy(data)
  let model = parse_sample_model(text)
  let token = self.slots.val.length()
  self.slots.val.push(Some(model))
  { backend: "sample-cpu", name: model.name, token, }
}

///|
pub impl InferenceAdapter for SampleAdapter with fn set_input(
  self,
  handle,
  name,
  tensor,
) -> Unit raise {
  self.ensure_alive()
  let model = self.slot_model(handle)
  if name != SAMPLE_INPUT_NAME {
    raise Failure::Failure(
      "unknown input name \{name} (sample model accepts \{SAMPLE_INPUT_NAME})",
    )
  }
  let (_, _, c) = tensor.hwc()
  if c != 3 {
    raise Failure::Failure(
      "sample model input must be RGB (3 channels), got \{c}",
    )
  }
  model.input = Some(tensor)
}

///|
pub impl InferenceAdapter for SampleAdapter with fn run(
  self,
  handle,
) -> Array[Tensor] raise {
  self.ensure_alive()
  let model = self.slot_model(handle)
  let input = match model.input {
    Some(t) => t
    None =>
      raise Failure::Failure(
        "no input tensor bound (call set_input before run)",
      )
  }
  [sample_run(model, self.precision, input)]
}

///|
pub impl InferenceAdapter for SampleAdapter with fn release_model(
  self,
  handle,
) -> Unit raise {
  self.ensure_alive()
  ignore(self.slot_model(handle))
  self.slots.val[handle.token] = None
}

///|
pub impl InferenceAdapter for SampleAdapter with fn describe(
  self,
) -> String {
  if self.released.val {
    "sample-cpu (released)"
  } else {
    "sample-cpu / bilinear + 3x3 conv sample model host (FR-20) [\{self.precision.label()}]"
  }
}

///|
pub impl InferenceAdapter for SampleAdapter with fn release(self) -> Unit raise {
  if self.released.val {
    raise Failure::Failure("sample adapter is already released")
  }
  self.released.val = true
  self.slots.val = []
}
