///|
/// ONNX ModelProto metadata parsed from the wire format. Only the fields
/// needed for FR-21 (version numbers, graph input/output shapes, operator
/// inventory) are materialized; everything else is skipped.
pub struct OnnxModel {
  ir_version : Int64
  producer_name : String
  producer_version : String
  model_version : Int64
  opsets : Array[(String, Int64)]
  graph : OnnxGraph
}

///|
pub struct OnnxGraph {
  name : String
  nodes : Array[OnnxNode]
  inputs : Array[OnnxValueInfo]
  outputs : Array[OnnxValueInfo]
}

///|
pub struct OnnxNode {
  op_type : String
  inputs : Array[String]
  outputs : Array[String]
}

///|
pub struct OnnxValueInfo {
  name : String
  elem_type : Int32
  shape : Array[OnnxDim]
}

///|
/// One tensor dimension. `param` is non-empty for dynamic dims (dim_param,
/// or an unset oneof rendered as "?"); static dims carry `value`.
pub struct OnnxDim {
  value : Int64
  param : String
}

///|
pub fn OnnxDim::is_dynamic(self : OnnxDim) -> Bool {
  self.param != ""
}

///|
/// Latest ONNX IR version supported by this loader.
pub const ONNX_MAX_IR_VERSION : Int64 = 11L

///|
fn elem_type_name(t : Int32) -> String {
  if t == 1 {
    "FLOAT"
  } else if t == 2 {
    "UINT8"
  } else if t == 3 {
    "INT8"
  } else if t == 4 {
    "UINT16"
  } else if t == 5 {
    "INT16"
  } else if t == 6 {
    "INT32"
  } else if t == 7 {
    "INT64"
  } else if t == 9 {
    "BOOL"
  } else if t == 10 {
    "FLOAT16"
  } else if t == 11 {
    "DOUBLE"
  } else {
    "UNKNOWN(\{t})"
  }
}

///|
fn elem_type_supported(t : Int32) -> Bool {
  (t >= 1 && t <= 7) || t == 9 || t == 10 || t == 11
}

///|
/// Human-readable shape, e.g. "[1,3,H,W]"; dynamic dims render as their
/// dim_param (or "?").
pub fn OnnxValueInfo::shape_str(self : OnnxValueInfo) -> String {
  let mut s = "["
  for i in 0..<self.shape.length() {
    if i > 0 {
      s = s + ","
    }
    let d = self.shape[i]
    s = s + (if d.is_dynamic() { d.param } else { d.value.to_string() })
  }
  s + "]"
}

///|
/// Parses a Dimension: field 1 dim_value (varint), field 2 dim_param
/// (string); neither present means unknown.
fn parse_dim(r : PbReader) -> OnnxDim raise {
  let mut value : Int64 = 0L
  let mut param = ""
  let mut seen = false
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_VARINT {
      value = r.read_varint()
      seen = true
    } else if field == 2 && wt == PB_WT_LEN {
      param = r.read_string()
      seen = true
    } else {
      r.skip_field(wt)
    }
  }
  if !seen {
    param = "?"
  }
  { value, param }
}

///|
/// Parses a TensorShapeProto: repeated Dimension (field 1).
fn parse_shape(r : PbReader) -> Array[OnnxDim] raise {
  let dims : Array[OnnxDim] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      dims.push(parse_dim(r.read_sub()))
    } else {
      r.skip_field(wt)
    }
  }
  dims
}

///|
/// Parses a TypeProto.Tensor: field 1 elem_type, field 2 shape.
fn parse_tensor_type(r : PbReader) -> (Int32, Array[OnnxDim]) raise {
  let mut elem : Int32 = 0
  let mut shape : Array[OnnxDim] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_VARINT {
      elem = r.read_varint().to_int()
    } else if field == 2 && wt == PB_WT_LEN {
      shape = parse_shape(r.read_sub())
    } else {
      r.skip_field(wt)
    }
  }
  (elem, shape)
}

///|
/// Parses a TypeProto; only tensor_type (field 1) yields shape information.
fn parse_type(r : PbReader) -> (Int32, Array[OnnxDim]) raise {
  let mut elem : Int32 = 0
  let mut shape : Array[OnnxDim] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      let pair = parse_tensor_type(r.read_sub())
      elem = pair.0
      shape = pair.1
    } else {
      r.skip_field(wt)
    }
  }
  (elem, shape)
}

///|
/// Parses a ValueInfoProto: field 1 name, field 2 type.
fn parse_value_info(r : PbReader) -> OnnxValueInfo raise {
  let mut name = ""
  let mut elem : Int32 = 0
  let mut shape : Array[OnnxDim] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      name = r.read_string()
    } else if field == 2 && wt == PB_WT_LEN {
      let pair = parse_type(r.read_sub())
      elem = pair.0
      shape = pair.1
    } else {
      r.skip_field(wt)
    }
  }
  { name, elem_type: elem, shape }
}

///|
/// Parses a NodeProto: field 1 repeated input, 2 repeated output,
/// 4 op_type (name/doc_string/attributes are skipped).
fn parse_node(r : PbReader) -> OnnxNode raise {
  let mut op_type = ""
  let inputs : Array[String] = []
  let outputs : Array[String] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      inputs.push(r.read_string())
    } else if field == 2 && wt == PB_WT_LEN {
      outputs.push(r.read_string())
    } else if field == 4 && wt == PB_WT_LEN {
      op_type = r.read_string()
    } else {
      r.skip_field(wt)
    }
  }
  { op_type, inputs, outputs }
}

///|
/// Parses a GraphProto: field 1 repeated node, 2 name, 11 repeated input,
/// 12 repeated output (initializers/value_info are skipped for now).
fn parse_graph(r : PbReader) -> OnnxGraph raise {
  let mut name = ""
  let nodes : Array[OnnxNode] = []
  let inputs : Array[OnnxValueInfo] = []
  let outputs : Array[OnnxValueInfo] = []
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      nodes.push(parse_node(r.read_sub()))
    } else if field == 2 && wt == PB_WT_LEN {
      name = r.read_string()
    } else if field == 11 && wt == PB_WT_LEN {
      inputs.push(parse_value_info(r.read_sub()))
    } else if field == 12 && wt == PB_WT_LEN {
      outputs.push(parse_value_info(r.read_sub()))
    } else {
      r.skip_field(wt)
    }
  }
  { name, nodes, inputs, outputs }
}

///|
/// Parses an OperatorSetIdProto: field 1 domain, field 2 version.
fn parse_opset(r : PbReader) -> (String, Int64) raise {
  let mut domain = ""
  let mut version : Int64 = 0L
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_LEN {
      domain = r.read_string()
    } else if field == 2 && wt == PB_WT_VARINT {
      version = r.read_varint()
    } else {
      r.skip_field(wt)
    }
  }
  let d = if domain == "" { "ai.onnx" } else { domain }
  (d, version)
}

///|
/// Parses a ModelProto: field 1 ir_version, 2 producer_name, 3
/// producer_version, 5 model_version, 7 graph, 8 opset_import; every other
/// field is skipped so newer producers still load.
fn parse_model(r : PbReader) -> OnnxModel raise {
  let mut ir_version : Int64 = 0L
  let mut producer_name = ""
  let mut producer_version = ""
  let mut model_version : Int64 = 0L
  let opsets : Array[(String, Int64)] = []
  let mut graph : OnnxGraph? = None
  while !r.at_end() {
    let (field, wt) = r.read_field_key()
    if field == 1 && wt == PB_WT_VARINT {
      ir_version = r.read_varint()
    } else if field == 2 && wt == PB_WT_LEN {
      producer_name = r.read_string()
    } else if field == 3 && wt == PB_WT_LEN {
      producer_version = r.read_string()
    } else if field == 5 && wt == PB_WT_VARINT {
      model_version = r.read_varint()
    } else if field == 7 && wt == PB_WT_LEN {
      graph = Some(parse_graph(r.read_sub()))
    } else if field == 8 && wt == PB_WT_LEN {
      opsets.push(parse_opset(r.read_sub()))
    } else {
      r.skip_field(wt)
    }
  }
  let g = match graph {
    Some(g) => g
    None => raise Failure::Failure("invalid ONNX model: no graph field present")
  }
  {
    ir_version,
    producer_name,
    producer_version,
    model_version,
    opsets,
    graph: g,
  }
}

///|
/// Validates the model against FR-21 requirements:
/// - version numbers: ir_version within 1..=11, model_version >= 0
/// - graph declares at least one input and one output, unique names
/// - input/output tensor types are supported, ranks are 1..=8 and every
///   static dimension is positive
fn validate_model(model : OnnxModel) -> Unit raise {
  if model.ir_version < 1L {
    raise Failure::Failure(
      "ONNX version check failed: ir_version \{model.ir_version} is too old (minimum supported 1)",
    )
  }
  if model.ir_version > ONNX_MAX_IR_VERSION {
    raise Failure::Failure(
      "ONNX version check failed: ir_version \{model.ir_version} is newer than supported (maximum \{ONNX_MAX_IR_VERSION})",
    )
  }
  if model.model_version < 0L {
    raise Failure::Failure(
      "ONNX version check failed: model_version \{model.model_version} is negative",
    )
  }
  if model.graph.inputs.length() == 0 {
    raise Failure::Failure(
      "ONNX shape check failed: graph declares no inputs",
    )
  }
  if model.graph.outputs.length() == 0 {
    raise Failure::Failure(
      "ONNX shape check failed: graph declares no outputs",
    )
  }
  let vis = model.graph.inputs
  for i in 0..<vis.length() {
    validate_value_info(vis[i], "input")
  }
  let vos = model.graph.outputs
  for i in 0..<vos.length() {
    validate_value_info(vos[i], "output")
  }
  let ins = model.graph.inputs
  for i in 0..<ins.length() {
    for j in 0..<ins.length() {
      if i != j && ins[i].name == ins[j].name {
        raise Failure::Failure(
          "ONNX shape check failed: duplicate input name \"\{ins[i].name}\"",
        )
      }
    }
  }
  let outs = model.graph.outputs
  for i in 0..<outs.length() {
    for j in 0..<outs.length() {
      if i != j && outs[i].name == outs[j].name {
        raise Failure::Failure(
          "ONNX shape check failed: duplicate output name \"\{outs[i].name}\"",
        )
      }
    }
  }
}

///|
fn validate_value_info(vi : OnnxValueInfo, kind : String) -> Unit raise {
  if vi.name == "" {
    raise Failure::Failure(
      "ONNX shape check failed: \{kind} without a name",
    )
  }
  if !elem_type_supported(vi.elem_type) {
    raise Failure::Failure(
      "ONNX shape check failed: \{kind} \"\{vi.name}\" has unsupported elem_type \{vi.elem_type} (\{elem_type_name(vi.elem_type)})",
    )
  }
  let rank = vi.shape.length()
  if rank < 1 || rank > 8 {
    raise Failure::Failure(
      "ONNX shape check failed: \{kind} \"\{vi.name}\" rank \{rank} outside 1..=8",
    )
  }
  for i in 0..<rank {
    let d = vi.shape[i]
    if !d.is_dynamic() && d.value <= 0L {
      raise Failure::Failure(
        "ONNX shape check failed: \{kind} \"\{vi.name}\" dim \{i} is \{d.value} (static dims must be positive)",
      )
    }
  }
}

///|
/// Parses and validates ONNX model bytes (the FR-21 load path shared by
/// the adapter and the CLI).
pub fn parse_onnx(data : Bytes) -> OnnxModel raise {
  let model = try {
    parse_model(PbReader::make(data))
  } catch {
    Failure::Failure(msg) => raise Failure::Failure(msg)
    e => raise Failure::Failure("invalid ONNX model: \{e}")
  }
  validate_model(model)
  model
}

///|
/// One-line summary of the parsed metadata (versions + IO shapes) for
/// command output and tests.
pub fn OnnxModel::summary(self : OnnxModel) -> String {
  let mut opsets = ""
  for i in 0..<self.opsets.length() {
    let (d, v) = self.opsets[i]
    if i > 0 {
      opsets = opsets + " "
    }
    opsets = opsets + "\{d}:\{v}"
  }
  let opset_str = if opsets == "" { "-" } else { opsets }
  "onnx ir_version \{self.ir_version} model_version \{self.model_version} producer \{self.producer_name}/\{self.producer_version} opset \{opset_str}"
}

///|
/// Renders the declared graph IO as "input name [shape] -> output name [shape]".
pub fn OnnxModel::io_str(self : OnnxModel) -> String {
  let parts : Array[String] = []
  for i in 0..<self.graph.inputs.length() {
    let vi = self.graph.inputs[i]
    parts.push("in \{vi.name} \{vi.shape_str()} (\{elem_type_name(vi.elem_type)})")
  }
  for i in 0..<self.graph.outputs.length() {
    let vi = self.graph.outputs[i]
    parts.push("out \{vi.name} \{vi.shape_str()} (\{elem_type_name(vi.elem_type)})")
  }
  let mut s = ""
  for i in 0..<parts.length() {
    if i > 0 {
      s = s + "; "
    }
    s = s + parts[i]
  }
  s
}
