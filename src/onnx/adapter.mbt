///|
/// ONNX models use NCHW layout, so this adapter validates and executes
/// [1,C,H,W] frame tensors; the bridge converts to/from the pipeline's
/// packed RGBA images. `precision` selects the numeric path applied to
/// outputs (FR-22): fp32 passthrough, fp16/int8 quantize-dequantize.
pub struct OnnxAdapter {
  released : Ref[Bool]
  slots : Ref[Array[LoadedOnnx?]]
  precision : @infer.Precision
}

///|
struct LoadedOnnx {
  model : OnnxModel
  mut input : @infer.Tensor?
}

///|
/// Operator subset executed by the built-in graph runner. Full graphs need
/// an ONNX runtime adapter; FR-21 ships load + validation and identity
/// execution so validated models can round-trip end to end.
pub const ONNX_SUPPORTED_OPS : String = "Identity"

///|
pub fn OnnxAdapter::create() -> OnnxAdapter {
  OnnxAdapter::create_with_precision(@infer.Precision::fp32())
}

///|
pub fn OnnxAdapter::create_with_precision(precision : @infer.Precision) -> OnnxAdapter {
  {
    released: Ref(false),
    slots: Ref(([] : Array[LoadedOnnx?])),
    precision,
  }
}

///|
fn OnnxAdapter::ensure_alive(self : OnnxAdapter) -> Unit raise {
  if self.released.val {
    raise Failure::Failure("onnx adapter is released")
  }
}

///|
fn OnnxAdapter::slot_model(
  self : OnnxAdapter,
  handle : @infer.ModelHandle,
) -> LoadedOnnx raise {
  if handle.backend != "onnx" {
    raise Failure::Failure(
      "model handle belongs to \{handle.backend}, not onnx",
    )
  }
  if handle.token < 0 || handle.token >= self.slots.val.length() {
    raise Failure::Failure("unknown model token \{handle.token}")
  }
  match self.slots.val[handle.token] {
    Some(m) => m
    None =>
      raise Failure::Failure(
        "model \{handle.name} was already released from this adapter",
      )
  }
}

///|
/// Automatic input shape validation (FR-21): the tensor name must match a
/// declared graph input, ranks must agree and every declared static
/// dimension must equal the tensor's; dynamic dims (dim_param) accept any
/// positive extent.
fn validate_input_shape(
  declared : OnnxValueInfo,
  tensor : @infer.Tensor,
) -> Unit raise {
  let rank = declared.shape.length()
  if tensor.dims.length() != rank {
    raise Failure::Failure(
      "ONNX shape check failed: input \"\{declared.name}\" expects rank \{rank} \{declared.shape_str()}, got rank \{tensor.dims.length()} \{tensor.shape()}",
    )
  }
  for i in 0..<rank {
    let d = declared.shape[i]
    let actual = tensor.dims[i].to_int64()
    if !d.is_dynamic() && d.value != actual {
      raise Failure::Failure(
        "ONNX shape check failed: input \"\{declared.name}\" dim \{i} declared \{d.value}, got \{actual} (\{declared.shape_str()} vs \{tensor.shape()})",
      )
    }
  }
}

///|
/// Automatic output shape validation (FR-21): the executed output dims
/// must agree with every declared static dimension.
fn validate_output_shape(
  declared : OnnxValueInfo,
  dims : Array[Int32],
) -> Unit raise {
  let rank = declared.shape.length()
  if dims.length() != rank {
    raise Failure::Failure(
      "ONNX shape check failed: output \"\{declared.name}\" expects rank \{rank} \{declared.shape_str()}, got rank \{dims.length()}",
    )
  }
  for i in 0..<rank {
    let d = declared.shape[i]
    let actual = dims[i].to_int64()
    if !d.is_dynamic() && d.value != actual {
      raise Failure::Failure(
        "ONNX shape check failed: output \"\{declared.name}\" dim \{i} declared \{d.value}, got \{actual} (\{declared.shape_str()})",
      )
    }
  }
}

///|
/// Runs the graph with the built-in operator subset: empty graphs or
/// Identity-only graphs pass the bound input through to every declared
/// output; anything else is rejected with a runtime-backend hint.
fn execute_graph(
  model : OnnxModel,
  input : @infer.Tensor,
  precision : @infer.Precision,
) -> Array[@infer.Tensor] raise {
  for i in 0..<model.graph.nodes.length() {
    let node = model.graph.nodes[i]
    if node.op_type != "Identity" {
      raise Failure::Failure(
        "ONNX graph execution failed: op \"\{node.op_type}\" is not supported by the built-in executor (supported ops: \{ONNX_SUPPORTED_OPS}); plug in an ONNX runtime adapter for full graph execution",
      )
    }
  }
  // FR-22: quantize-dequantize the passthrough payload under the selected
  // precision so identity execution still reflects the numeric mode.
  let out_data = @infer.apply_precision(input.data, precision)
  let outputs : Array[@infer.Tensor] = []
  for i in 0..<model.graph.outputs.length() {
    validate_output_shape(model.graph.outputs[i], input.dims)
    let copy = try! @infer.Tensor::make(input.dims, out_data)
    outputs.push(copy)
  }
  outputs
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn load_model(
  self,
  path,
) -> @infer.ModelHandle raise {
  self.ensure_alive()
  let data = try {
    @fs.read_file(path)
  } catch {
    e => raise Failure::Failure("cannot read ONNX model \{path}: \{e}")
  }
  let model = parse_onnx(data)
  let token = self.slots.val.length()
  self.slots.val.push(Some({ model, input: None }))
  @infer.ModelHandle::make("onnx", model.graph.name, token)
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn set_input(
  self,
  handle,
  name,
  tensor,
) -> Unit raise {
  self.ensure_alive()
  let loaded = self.slot_model(handle)
  let declared = match declared_input(loaded.model, name) {
    Some(vi) => vi
    None => {
      let names = declared_names(loaded.model, true)
      raise Failure::Failure(
        "ONNX shape check failed: unknown input \"\{name}\" (declared inputs: \{names})",
      )
    }
  }
  validate_input_shape(declared, tensor)
  loaded.input = Some(tensor)
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn run(
  self,
  handle,
) -> Array[@infer.Tensor] raise {
  self.ensure_alive()
  let loaded = self.slot_model(handle)
  let input = match loaded.input {
    Some(t) => t
    None =>
      raise Failure::Failure(
        "no input tensor bound (call set_input before run)",
      )
  }
  execute_graph(loaded.model, input, self.precision)
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn release_model(
  self,
  handle,
) -> Unit raise {
  self.ensure_alive()
  ignore(self.slot_model(handle))
  self.slots.val[handle.token] = None
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn describe(self) -> String {
  if self.released.val {
    "onnx (released)"
  } else {
    "onnx loader (IR<=\{ONNX_MAX_IR_VERSION}, version + shape auto-validated, ops: \{ONNX_SUPPORTED_OPS}) (FR-21) [\{self.precision.label()}]"
  }
}

///|
pub impl @infer.InferenceAdapter for OnnxAdapter with fn release(self) -> Unit raise {
  if self.released.val {
    raise Failure::Failure("onnx adapter is already released")
  }
  self.released.val = true
  self.slots.val = []
}

///|
fn declared_input(model : OnnxModel, name : String) -> OnnxValueInfo? {
  let mut found : OnnxValueInfo? = None
  for i in 0..<model.graph.inputs.length() {
    if model.graph.inputs[i].name == name {
      found = Some(model.graph.inputs[i])
    }
  }
  found
}

///|
fn declared_names(model : OnnxModel, is_input : Bool) -> String {
  let list = if is_input {
    model.graph.inputs
  } else {
    model.graph.outputs
  }
  let mut s = ""
  for i in 0..<list.length() {
    if i > 0 {
      s = s + ", "
    }
    s = s + "\"\{list[i].name}\""
  }
  if s == "" {
    "-"
  } else {
    s
  }
}

///|
/// CLI helpers exposing the validated metadata of a loaded model.
pub fn OnnxAdapter::model_summary(
  self : OnnxAdapter,
  handle : @infer.ModelHandle,
) -> String raise {
  self.slot_model(handle).model.summary()
}

///|
pub fn OnnxAdapter::io_summary(
  self : OnnxAdapter,
  handle : @infer.ModelHandle,
) -> String raise {
  self.slot_model(handle).model.io_str()
}

///|
pub fn OnnxAdapter::primary_input_name(
  self : OnnxAdapter,
  handle : @infer.ModelHandle,
) -> String raise {
  self.slot_model(handle).model.graph.inputs[0].name
}

///|
/// Packs an image into an NCHW RGB tensor [1,3,H,W] (ONNX convention).
pub fn image_to_tensor_nchw(img : @core.Image) -> @infer.Tensor {
  let w = img.width
  let h = img.height
  let plane = (h * w).to_int()
  let data : Array[Double] = Array::make(plane * 3, 0.0)
  for y in 0..<h {
    for x in 0..<w {
      let i = img.pixel_offset(x, y)
      let p = y * w + x
      data[p] = img.pixels[i].to_double()
      data[plane + p] = img.pixels[i + 1].to_double()
      data[plane * 2 + p] = img.pixels[i + 2].to_double()
    }
  }
  try! @infer.Tensor::make([1, 3, h, w], data)
}

///|
/// Rebuilds an image from an NCHW tensor [1,C,H,W] with C in 3..4 (alpha
/// is ignored when present).
pub fn tensor_to_image_nchw(t : @infer.Tensor) -> @core.Image raise {
  if t.dims.length() != 4 || t.dims[0] != 1 {
    raise Failure::Failure(
      "NCHW frame tensor must be [1,C,H,W], got \{t.shape()}",
    )
  }
  let c = t.dims[1]
  let h = t.dims[2]
  let w = t.dims[3]
  if c != 3 && c != 4 {
    raise Failure::Failure(
      "NCHW output tensor must have 3 or 4 channels, got \{c}",
    )
  }
  let plane = (h * w).to_int()
  let img = @core.Image::blank(w, h)
  for y in 0..<h {
    for x in 0..<w {
      let p = y * w + x
      img.set_rgb(
        x,
        y,
        (t.data[p] + 0.5).to_int(),
        (t.data[plane + p] + 0.5).to_int(),
        (t.data[plane * 2 + p] + 0.5).to_int(),
      )
    }
  }
  img
}
