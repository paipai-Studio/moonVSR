///|
/// Test helpers assembling ONNX protobuf bytes without fixture files, so
/// the loader/parser can be exercised in isolation.

///|
fn tb_dim_value(v : Int64) -> Bytes {
  let w = PbWriter::make()
  w.write_varint_field(1, v)
  w.finish()
}

///|
fn tb_dim_param(p : String) -> Bytes {
  let w = PbWriter::make()
  w.write_string_field(2, p)
  w.finish()
}

///|
fn tb_value_info(
  name : String,
  elem : Int64,
  dims : Array[Bytes],
) -> Bytes {
  // TypeProto.Tensor { elem_type = 1, shape = 2 }
  let tensor = PbWriter::make()
  tensor.write_varint_field(1, elem)
  let shape = PbWriter::make()
  for d in dims {
    shape.write_bytes_field(1, d)
  }
  tensor.write_bytes_field(2, shape.finish())
  // TypeProto { tensor_type = 1 }
  let typeproto = PbWriter::make()
  typeproto.write_bytes_field(1, tensor.finish())
  // ValueInfoProto { name = 1, type = 2 }
  let vi = PbWriter::make()
  vi.write_string_field(1, name)
  vi.write_bytes_field(2, typeproto.finish())
  vi.finish()
}

///|
fn tb_node(op : String, inputs : Array[String], outputs : Array[String]) -> Bytes {
  let w = PbWriter::make()
  for i in inputs {
    w.write_string_field(1, i)
  }
  for o in outputs {
    w.write_string_field(2, o)
  }
  w.write_string_field(4, op)
  w.finish()
}

///|
fn tb_graph(
  name : String,
  nodes : Array[Bytes],
  inputs : Array[Bytes],
  outputs : Array[Bytes],
) -> Bytes {
  let w = PbWriter::make()
  for n in nodes {
    w.write_bytes_field(1, n)
  }
  w.write_string_field(2, name)
  for i in inputs {
    w.write_bytes_field(11, i)
  }
  for o in outputs {
    w.write_bytes_field(12, o)
  }
  w.finish()
}

///|
fn tb_model(ir : Int64, mv : Int64, graph : Bytes) -> Bytes {
  let w = PbWriter::make()
  w.write_varint_field(1, ir)
  w.write_string_field(2, "moonvsr-test")
  w.write_string_field(3, "1.0")
  w.write_varint_field(5, mv)
  w.write_bytes_field(7, graph)
  let opset = PbWriter::make()
  opset.write_string_field(1, "ai.onnx")
  opset.write_varint_field(2, 18L)
  w.write_bytes_field(8, opset.finish())
  w.finish()
}

///|
/// Standard test graph: NCHW float [1,3,H,W] in/out (H/W dynamic).
fn tb_nchw_graph() -> Bytes {
  let dims = [tb_dim_value(1L), tb_dim_value(3L), tb_dim_param("H"), tb_dim_param("W")]
  tb_graph(
    "identity_vsr_v1",
    [tb_node("Identity", ["frame"], ["upscaled"])],
    [tb_value_info("frame", 1L, dims)],
    [tb_value_info("upscaled", 1L, dims)],
  )
}

///|
fn tb_write(path : String, data : Bytes) -> Unit raise {
  @fs.write_bytes_to_file(path, data)
}

///|
fn tb_nchw_tensor(h : Int32, w : Int32) -> @infer.Tensor {
  let plane = (h * w).to_int()
  let data : Array[Double] = Array::make(plane * 3, 0.0)
  for i in 0..<plane {
    data[i] = (i % 256).to_double()
    data[plane + i] = 64.0
    data[plane * 2 + i] = 128.0
  }
  try! @infer.Tensor::make([1, 3, h, w], data)
}

///|
test "varint round-trips through the wire format" {
  let values : Array[Int64] = [
    0L,
    1L,
    127L,
    128L,
    300L,
    2147483647L,
    4294967296L,
    9007199254740992L,
  ]
  for v in values {
    let w = PbWriter::make()
    w.write_varint_field(1, v)
    let r = PbReader::make(w.finish())
    let (field, wt) = try! r.read_field_key()
    inspect(field, content="1")
    inspect(wt, content="0")
    inspect(try! r.read_varint(), content="\{v}")
    inspect(r.at_end(), content="true")
  }
}

///|
test "negative int64 encodes as the 10-byte varint form and decodes back" {
  let w = PbWriter::make()
  w.write_varint_field(5, -1L)
  let data = w.finish()
  inspect(data.length(), content="11")
  let r = PbReader::make(data)
  let (field, wt) = try! r.read_field_key()
  inspect(field, content="5")
  inspect(wt, content="0")
  inspect(try! r.read_varint(), content="-1")
}

///|
test "truncated and corrupt protobuf payloads fail with clear errors" {
  let truncated : Array[Bytes] = [
    Bytes::from_array([b'\x80']),
    Bytes::from_array([b'\x0A', b'\x05', b'\x01']),
    Bytes::from_array([b'\x00']),
    Bytes::from_array([b'\x0F']),
  ]
  for data in truncated {
    let failed = try {
      ignore(parse_onnx(data))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
}

///|
test "onnx identity model loads with validated metadata (FR-21)" {
  let model = try! parse_onnx(tb_model(8L, 1L, tb_nchw_graph()))
  inspect(model.ir_version, content="8")
  inspect(model.model_version, content="1")
  inspect(model.producer_name, content="moonvsr-test")
  inspect(model.graph.name, content="identity_vsr_v1")
  inspect(model.graph.inputs[0].name, content="frame")
  inspect(model.graph.inputs[0].shape_str(), content="[1,3,H,W]")
  inspect(model.graph.outputs[0].shape_str(), content="[1,3,H,W]")
  let s = model.summary()
  inspect(s.contains("ir_version 8"), content="true")
  inspect(s.contains("model_version 1"), content="true")
  let io = model.io_str()
  inspect(io.contains("in frame [1,3,H,W]"), content="true")
  inspect(io.contains("out upscaled [1,3,H,W]"), content="true")
}

///|
test "missing graph field is rejected" {
  let w = PbWriter::make()
  w.write_varint_field(1, 8L)
  let failed = try {
    ignore(parse_onnx(w.finish()))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("no graph field present")
    }
  }
  inspect(failed, content="true")
}

///|
test "version numbers are auto-validated (FR-21)" {
  let cases : Array[(Int64, Int64, String)] = [
    (0L, 1L, "ir_version 0 is too old"),
    (12L, 1L, "ir_version 12 is newer than supported"),
    (8L, -7L, "model_version -7 is negative"),
  ]
  for case in cases {
    let (ir, mv, expect) = case
    let failed = try {
      ignore(parse_onnx(tb_model(ir, mv, tb_nchw_graph())))
      false
    } catch {
      msg => {
        let text = "\{msg}"
        text.contains(expect)
      }
    }
    inspect(failed, content="true")
  }
}

///|
test "shape declarations are validated at load time (FR-21)" {
  // negative static dim
  let bad_dims = [
    tb_dim_value(1L),
    tb_dim_value(3L),
    tb_dim_value(-4L),
    tb_dim_param("W"),
  ]
  let ok_dims = [
    tb_dim_value(1L),
    tb_dim_value(3L),
    tb_dim_param("H"),
    tb_dim_param("W"),
  ]
  let bad_graph = tb_graph(
    "g",
    [],
    [tb_value_info("frame", 1L, bad_dims)],
    [tb_value_info("upscaled", 1L, ok_dims)],
  )
  let failed = try {
    ignore(parse_onnx(tb_model(8L, 1L, bad_graph)))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("static dims must be positive")
    }
  }
  inspect(failed, content="true")
  // unsupported elem type (8 = STRING)
  let str_graph = tb_graph(
    "g",
    [],
    [tb_value_info("frame", 8L, [tb_dim_value(1L)])],
    [tb_value_info("upscaled", 1L, [tb_dim_value(1L)])],
  )
  let bad_elem = try {
    ignore(parse_onnx(tb_model(8L, 1L, str_graph)))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("unsupported elem_type 8")
    }
  }
  inspect(bad_elem, content="true")
  // rank out of range
  let nine_dims : Array[Bytes] = []
  for _i in 0..<9 {
    nine_dims.push(tb_dim_value(1L))
  }
  let rank_graph = tb_graph(
    "g",
    [],
    [tb_value_info("frame", 1L, nine_dims)],
    [tb_value_info("upscaled", 1L, [tb_dim_value(1L)])],
  )
  let bad_rank = try {
    ignore(parse_onnx(tb_model(8L, 1L, rank_graph)))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("rank 9 outside 1..=8")
    }
  }
  inspect(bad_rank, content="true")
  // no inputs / no outputs
  let no_in = tb_graph("g", [], [], [tb_value_info("o", 1L, [tb_dim_value(1L)])])
  let failed_in = try {
    ignore(parse_onnx(tb_model(8L, 1L, no_in)))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("declares no inputs")
    }
  }
  inspect(failed_in, content="true")
}

///|
test "onnx adapter binds and validates NCHW input tensors (FR-21)" {
  let path = "/tmp/vsr_onnx_identity.onnx"
  tb_write(path, tb_model(8L, 1L, tb_nchw_graph()))
  let concrete = OnnxAdapter::create()
  let adapter : &@infer.InferenceAdapter = concrete
  let handle = try! adapter.load_model(path)
  inspect(handle.backend, content="onnx")
  inspect(handle.name, content="identity_vsr_v1")
  inspect(try! OnnxAdapter::primary_input_name(concrete, handle), content="frame")
  // unknown input name is rejected with the declared names
  let bad_name = try {
    ignore(adapter.set_input(handle, "noise", tb_nchw_tensor(4, 3)))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("unknown input \"noise\"") && text.contains("frame")
    }
  }
  inspect(bad_name, content="true")
  // rank mismatch
  let bad_rank = try {
    ignore(
      adapter.set_input(
        handle,
        "frame",
        try! @infer.Tensor::make([1, 3, 4], Array::make(12, 0.0)),
      ),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("expects rank 4") && text.contains("got rank 3")
    }
  }
  inspect(bad_rank, content="true")
  // static dim mismatch: batch must be 1
  let bad_batch = try {
    ignore(
      adapter.set_input(
        handle,
        "frame",
        try! @infer.Tensor::make([2, 3, 4, 3], Array::make(72, 0.0)),
      ),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("dim 0 declared 1, got 2")
    }
  }
  inspect(bad_batch, content="true")
  // dynamic dims accept any positive extent
  try! adapter.set_input(handle, "frame", tb_nchw_tensor(5, 7))
  let outs = try! adapter.run(handle)
  inspect(outs.length(), content="1")
  inspect(outs[0].shape(), content="[1,3,5,7]")
  // identity execution preserves the payload exactly
  let same = try! @core.max_abs_diff(
    try! tensor_to_image_nchw(outs[0]),
    try! tensor_to_image_nchw(tb_nchw_tensor(5, 7)),
  )
  inspect(same, content="0")
  adapter.release_model(handle)
  adapter.release()
}

///|
test "onnx output shape declarations are validated at run time (FR-21)" {
  // declared static output [1,3,8,8] cannot match a [1,3,4,4] input
  let out_dims = [
    tb_dim_value(1L),
    tb_dim_value(3L),
    tb_dim_value(8L),
    tb_dim_value(8L),
  ]
  let in_dims = [
    tb_dim_value(1L),
    tb_dim_value(3L),
    tb_dim_value(4L),
    tb_dim_value(4L),
  ]
  let graph = tb_graph(
    "g",
    [tb_node("Identity", ["frame"], ["upscaled"])],
    [tb_value_info("frame", 1L, in_dims)],
    [tb_value_info("upscaled", 1L, out_dims)],
  )
  let path = "/tmp/vsr_onnx_out_shape.onnx"
  tb_write(path, tb_model(8L, 1L, graph))
  let concrete = OnnxAdapter::create()
  let adapter : &@infer.InferenceAdapter = concrete
  let handle = try! adapter.load_model(path)
  try! adapter.set_input(handle, "frame", tb_nchw_tensor(4, 4))
  let failed = try {
    ignore(adapter.run(handle))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("output \"upscaled\" dim 2 declared 8, got 4")
    }
  }
  inspect(failed, content="true")
  adapter.release()
}

///|
test "unsupported graph ops are rejected at run time with a hint (FR-21)" {
  let dims = [tb_dim_value(1L), tb_dim_value(3L), tb_dim_param("H"), tb_dim_param("W")]
  let graph = tb_graph(
    "g",
    [tb_node("Conv", ["frame"], ["upscaled"])],
    [tb_value_info("frame", 1L, dims)],
    [tb_value_info("upscaled", 1L, dims)],
  )
  let path = "/tmp/vsr_onnx_conv.onnx"
  tb_write(path, tb_model(8L, 1L, graph))
  let adapter : &@infer.InferenceAdapter = OnnxAdapter::create()
  let handle = try! adapter.load_model(path)
  try! adapter.set_input(handle, "frame", tb_nchw_tensor(4, 4))
  let failed = try {
    ignore(adapter.run(handle))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("op \"Conv\" is not supported") && text.contains("Identity")
    }
  }
  inspect(failed, content="true")
  try! adapter.release()
}

///|
test "onnx adapter release semantics mirror the unified interface (FR-21)" {
  let path = "/tmp/vsr_onnx_release.onnx"
  tb_write(path, tb_model(8L, 1L, tb_nchw_graph()))
  let concrete = OnnxAdapter::create()
  let adapter : &@infer.InferenceAdapter = concrete
  let handle = try! adapter.load_model(path)
  try! adapter.release_model(handle)
  let double_free = try {
    ignore(adapter.release_model(handle))
    false
  } catch {
    _ => true
  }
  inspect(double_free, content="true")
  try! adapter.release()
  let load_after = try {
    ignore(adapter.load_model(path))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("onnx adapter is released")
    }
  }
  inspect(load_after, content="true")
  let release_twice = try {
    ignore(adapter.release())
    false
  } catch {
    _ => true
  }
  inspect(release_twice, content="true")
}

///|
test "nchw bridge round-trips rgb without error" {
  let img = @core.Image::blank(4, 3)
  for y in 0..<3 {
    for x in 0..<4 {
      img.set_rgb(x, y, x * 30, y * 80, (x * y * 25) % 256)
    }
  }
  let t = image_to_tensor_nchw(img)
  inspect(t.shape(), content="[1,3,3,4]")
  let back = try! tensor_to_image_nchw(t)
  let diff = try! @core.max_abs_diff(img, back)
  inspect(diff, content="0")
  let bad = try {
    ignore(
      tensor_to_image_nchw(
        try! @infer.Tensor::make([1, 5, 2, 2], Array::make(20, 0.0)),
      ),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("must have 3 or 4 channels")
    }
  }
  inspect(bad, content="true")
}

///|
test "opset imports are surfaced in the summary" {
  let model = try! parse_onnx(tb_model(8L, 3L, tb_nchw_graph()))
  let s = model.summary()
  inspect(s.contains("ai.onnx:18"), content="true")
  inspect(s.contains("model_version 3"), content="true")
}

///|
test "onnx precision switching is reflected in identity outputs (FR-22)" {
  let path = "/tmp/vsr_onnx_p22.onnx"
  tb_write(path, tb_model(8L, 1L, tb_nchw_graph()))
  let dims = [1, 3, 1, 1]
  // payload with non-grid values so quantization visibly changes output
  let data = [1.0, 100.3, 254.0]
  let t_in = try! @infer.Tensor::make(dims, data)
  let c32 = OnnxAdapter::create_with_precision(@infer.Precision::fp32())
  let a32 : &@infer.InferenceAdapter = c32
  let h32 = try! a32.load_model(path)
  try! a32.set_input(h32, "frame", t_in)
  let o32 = try! a32.run(h32)
  inspect(o32[0].data[1] == 100.3, content="true")
  let c8 = OnnxAdapter::create_with_precision(@infer.Precision::int8())
  let a8 : &@infer.InferenceAdapter = c8
  let h8 = try! a8.load_model(path)
  try! a8.set_input(h8, "frame", t_in)
  let o8 = try! a8.run(h8)
  // 1.0 lands on the grid at scale 2.0: round(1.0/2.0)=1 -> 2.0
  inspect(o8[0].data[0] == 2.0, content="true")
  let d8 = (o8[0].data[1] - 100.3).abs()
  inspect(d8 > 0.0, content="true")
  let c16 = OnnxAdapter::create_with_precision(@infer.Precision::fp16())
  let a16 : &@infer.InferenceAdapter = c16
  let h16 = try! a16.load_model(path)
  try! a16.set_input(h16, "frame", t_in)
  let o16 = try! a16.run(h16)
  let d16 = (o16[0].data[1] - 100.3).abs()
  inspect(d16 < 0.1, content="true")
  inspect(a16.describe().contains("[fp16]"), content="true")
  try! a32.release_model(h32)
  try! a32.release()
  try! a8.release_model(h8)
  try! a8.release()
  try! a16.release_model(h16)
  try! a16.release()
}
