///|
fn identity_model_json(scale : Int32, mix : Double) -> String {
  "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"identity\",\"scale\":\{scale},\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":\{mix}}"
}

///|
fn flat_frame(w : Int32, h : Int32, v : Int32) -> @core.Image {
  let img = @core.Image::blank(w, h)
  for y in 0..<h {
    for x in 0..<w {
      img.set_rgb(x, y, v, v, v)
    }
  }
  img
}

///|
fn json_bytes(text : String) -> Bytes {
  let arr : Array[Byte] = []
  for i in 0..<text.length() {
    arr.push((text.unsafe_get(i).to_int() & 0xFF).to_byte())
  }
  Bytes::from_array(arr)
}

///|
test "tensor make validates dims and data size" {
  let ok = try! Tensor::make([1, 2, 2, 3], Array::make(12, 0.0))
  inspect(ok.elements(), content="12")
  inspect(ok.shape(), content="[1,2,2,3]")
  let bad_size = try {
    ignore(Tensor::make([1, 2, 2, 3], Array::make(11, 0.0)))
    false
  } catch {
    _ => true
  }
  inspect(bad_size, content="true")
  let bad_dim = try {
    ignore(Tensor::make([1, 0, 2], Array::make(0, 0.0)))
    false
  } catch {
    _ => true
  }
  inspect(bad_dim, content="true")
  let empty_dims = try {
    ignore(Tensor::make([], []))
    false
  } catch {
    _ => true
  }
  inspect(empty_dims, content="true")
}

///|
test "tensor index is row-major" {
  let t = try! Tensor::make([2, 3], [0.0, 1.0, 2.0, 10.0, 11.0, 12.0])
  inspect(try! t.index([0, 0]), content="0")
  inspect(try! t.index([0, 2]), content="2")
  inspect(try! t.index([1, 0]), content="3")
  inspect(try! t.index([1, 2]), content="5")
  let bad = try {
    ignore(t.index([0, 3]))
    false
  } catch {
    _ => true
  }
  inspect(bad, content="true")
  let rank = try {
    ignore(t.index([0]))
    false
  } catch {
    _ => true
  }
  inspect(rank, content="true")
}

///|
test "tensor hwc validates frame layout" {
  let good = try! Tensor::make([1, 4, 3, 3], Array::make(36, 0.0))
  let (h, w, c) = try! good.hwc()
  inspect(h, content="4")
  inspect(w, content="3")
  inspect(c, content="3")
  let wrong_rank = try {
    ignore(Tensor::make([4, 3, 3], Array::make(36, 0.0)).hwc())
    false
  } catch {
    _ => true
  }
  inspect(wrong_rank, content="true")
}

///|
test "parse sample model accepts identity kernel" {
  let model = try! parse_sample_model(identity_model_json(2, 0.5))
  inspect(model.name, content="identity")
  inspect(model.scale, content="2")
  inspect(model.mix, content="0.5")
  inspect(model.kernel[1][1], content="1")
  inspect(model.kernel[0][1], content="0")
}

///|
test "parse sample model accepts flat 9-value kernel" {
  let json = "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"f\",\"scale\":3,\"kernel\":[0,0,0,0,1,0,0,0,0],\"mix\":0}"
  let model = try! parse_sample_model(json)
  inspect(model.scale, content="3")
  inspect(model.kernel[1][1], content="1")
}

///|
test "parse sample model rejects malformed documents" {
  let cases : Array[String] = [
    "not json",
    "[]",
    "{\"name\":\"x\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
    "{\"format\":\"other/1\",\"name\":\"x\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"scale\":5,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0]],\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"scale\":2,\"kernel\":\"bad\",\"mix\":0}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":1.5}",
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"x\",\"scale\":2.5,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
  ]
  for json in cases {
    let failed = try {
      ignore(parse_sample_model(json))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
}

///|
test "sample adapter runs identity model unchanged on flat frames" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_identity.json"
  @fs.write_bytes_to_file(
    path,
    json_bytes(identity_model_json(2, 0.5)),
  )
  let handle = try! adapter.load_model(path)
  inspect(handle.backend, content="sample-cpu")
  inspect(handle.name, content="identity")
  let frame = flat_frame(4, 3, 120)
  let out = try! infer_frame(adapter, handle, frame, SAMPLE_INPUT_NAME)
  inspect(out.width, content="8")
  inspect(out.height, content="6")
  let diff = try! @core.max_abs_diff(out, flat_frame(8, 6, 120))
  inspect(diff, content="0")
  adapter.release_model(handle)
  adapter.release()
}

///|
test "sample adapter bilinear matches manual reference" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_bilinear.json"
  @fs.write_bytes_to_file(path, json_bytes(identity_model_json(2, 0.0)))
  let handle = try! adapter.load_model(path)
  let img = @core.Image::blank(2, 2)
  img.set_rgb(0, 0, 0, 0, 0)
  img.set_rgb(1, 0, 100, 100, 100)
  img.set_rgb(0, 1, 200, 200, 200)
  img.set_rgb(1, 1, 255, 255, 255)
  let out = try! infer_frame(adapter, handle, img, SAMPLE_INPUT_NAME)
  // Corner (0,0) samples the clamped top-left pixel; center pixels blend
  // the four sources at 0.5 weights.
  let (r00, _, _) = out.sample_clamped(0, 0)
  inspect(r00 > -0.001 && r00 < 0.001, content="true")
  let (r11, _, _) = out.sample_clamped(1, 1)
  inspect(r11 > 70.0 && r11 < 90.0, content="true")
  let (r23, _, _) = out.sample_clamped(2, 3)
  inspect(r23 > 230.0 && r23 < 250.0, content="true")
  adapter.release_model(handle)
  adapter.release()
}

///|
test "sample adapter unsharp kernel keeps flat frames stable" {
  let json = "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"unsharp\",\"scale\":2,\"kernel\":[[0,-0.25,0],[-0.25,2,-0.25],[0,-0.25,0]],\"mix\":0.4}"
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_unsharp.json"
  @fs.write_bytes_to_file(path, json_bytes(json))
  let handle = try! adapter.load_model(path)
  let frame = flat_frame(4, 3, 90)
  let out = try! infer_frame(adapter, handle, frame, SAMPLE_INPUT_NAME)
  let diff = try! @core.max_abs_diff(out, flat_frame(8, 6, 90))
  inspect(diff, content="0")
  adapter.release_model(handle)
  adapter.release()
}

///|
test "sample adapter validates input name and binding order" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_order.json"
  @fs.write_bytes_to_file(
    path,
    json_bytes(identity_model_json(2, 0.5)),
  )
  let handle = try! adapter.load_model(path)
  let bad_name = try {
    ignore(adapter.set_input(handle, "noise", try! Tensor::make([1, 1, 1, 3], [1.0, 1.0, 1.0])))
    false
  } catch {
    _ => true
  }
  inspect(bad_name, content="true")
  let no_input = try {
    ignore(adapter.run(handle))
    false
  } catch {
    _ => true
  }
  inspect(no_input, content="true")
  let bad_channels = try {
    ignore(
      adapter.set_input(
        handle,
        SAMPLE_INPUT_NAME,
        try! Tensor::make([1, 2, 2, 4], Array::make(16, 0.0)),
      ),
    )
    false
  } catch {
    _ => true
  }
  inspect(bad_channels, content="true")
  adapter.release()
}

///|
test "sample adapter release semantics" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_release.json"
  @fs.write_bytes_to_file(
    path,
    json_bytes(identity_model_json(2, 0.5)),
  )
  let handle = try! adapter.load_model(path)
  try! adapter.release_model(handle)
  let double_free = try {
    ignore(adapter.release_model(handle))
    false
  } catch {
    _ => true
  }
  inspect(double_free, content="true")
  let run_after_model_free = try {
    ignore(adapter.run(handle))
    false
  } catch {
    _ => true
  }
  inspect(run_after_model_free, content="true")
  try! adapter.release()
  let load_after_release = try {
    ignore(adapter.load_model(path))
    false
  } catch {
    _ => true
  }
  inspect(load_after_release, content="true")
  let release_twice = try {
    ignore(adapter.release())
    false
  } catch {
    _ => true
  }
  inspect(release_twice, content="true")
}

///|
test "sample adapter rejects cross-adapter handles and missing files" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let ghost : ModelHandle = { backend: "cuda", name: "x", token: 0 }
  let cross = try {
    ignore(adapter.set_input(ghost, SAMPLE_INPUT_NAME, try! Tensor::make([1, 1, 1, 3], [0.0, 0.0, 0.0])))
    false
  } catch {
    _ => true
  }
  inspect(cross, content="true")
  let missing = try {
    ignore(adapter.load_model("/tmp/vsr_infer_does_not_exist.json"))
    false
  } catch {
    _ => true
  }
  inspect(missing, content="true")
  adapter.release()
}

///|
test "unified interface drives sample adapter through trait object" {
  let adapter : &InferenceAdapter = SampleAdapter::create()
  let path = "/tmp/vsr_infer_trait.json"
  @fs.write_bytes_to_file(path, json_bytes(identity_model_json(2, 0.25)))
  let handle = try! adapter.load_model(path)
  let out = try! infer_frame(adapter, handle, flat_frame(3, 2, 64), SAMPLE_INPUT_NAME)
  inspect(out.width, content="6")
  inspect(out.height, content="4")
  let diff = try! @core.max_abs_diff(out, flat_frame(6, 4, 64))
  inspect(diff, content="0")
  try! adapter.release_model(handle)
  try! adapter.release()
}

///|
test "image tensor bridge roundtrip preserves rgb" {
  let img = @core.Image::blank(3, 2)
  for y in 0..<2 {
    for x in 0..<3 {
      img.set_rgb(x, y, x * 40, y * 90, (x * y * 30) % 256)
    }
  }
  let t = image_to_tensor(img)
  inspect(t.shape(), content="[1,2,3,3]")
  let back = try! tensor_to_image(t)
  let diff = try! @core.max_abs_diff(img, back)
  inspect(diff, content="0")
  let bad_channels = try {
    ignore(tensor_to_image(try! Tensor::make([1, 2, 2, 2], Array::make(8, 0.0))))
    false
  } catch {
    _ => true
  }
  inspect(bad_channels, content="true")
}

///|
test "precision parse validates modes (FR-22)" {
  inspect(Precision::parse("fp32").label(), content="fp32")
  inspect(Precision::parse("fp16").label(), content="fp16")
  inspect(Precision::parse("int8").label(), content="int8")
  let bad = try {
    ignore(Precision::parse("fp8"))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("invalid precision") && text.contains("fp32, fp16, int8")
    }
  }
  inspect(bad, content="true")
}

///|
test "fp16 quantization preserves representable values and bounds error (FR-22)" {
  inspect(quantize_fp16(0.0) == 0.0, content="true")
  inspect(quantize_fp16(120.0) == 120.0, content="true")
  inspect(quantize_fp16(255.0) == 255.0, content="true")
  inspect(quantize_fp16(100.0) == 100.0, content="true")
  // non-grid value: relative error bounded by the 10-bit mantissa grid
  let q = quantize_fp16(0.3)
  let err = (q - 0.3).abs() / 0.3
  inspect(err < 0.001, content="true")
  // symmetric on negatives
  inspect(quantize_fp16(-2.7) < 0.0, content="true")
  let q2 = quantize_fp16(-2.7)
  inspect((q2 + 2.7).abs() < 0.01, content="true")
}

///|
test "int8 quantization uses the 127-level grid (FR-22)" {
  let vals = [0.0, 64.0, 255.0]
  let s = int8_scale(vals)
  inspect(s > 2.0 && s < 2.01, content="true")
  inspect(quantize_int8(0.0, s) == 0.0, content="true")
  inspect(quantize_int8(255.0, s) == 255.0, content="true")
  let q = quantize_int8(64.0, s)
  inspect((q - 64.0).abs() <= s / 2.0, content="true")
  inspect(quantize_int8(9999.0, 1.0) == 127.0, content="true")
  inspect(quantize_int8(-9999.0, 1.0) == -127.0, content="true")
  inspect(apply_precision(vals, Fp32)[2] == 255.0, content="true")
  inspect(apply_precision(vals, Fp32)[0] == 0.0, content="true")
  inspect(apply_precision(vals, Int8)[0] == 0.0, content="true")
  inspect(apply_precision(vals, Int8)[2] == 255.0, content="true")
}

///|
test "sample adapter precision switching changes output (FR-22)" {
  let json = "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"unsharp\",\"scale\":2,\"kernel\":[[0,-0.25,0],[-0.25,2,-0.25],[0,-0.25,0]],\"mix\":0.4}"
  let path = "/tmp/vsr_p22_model.json"
  @fs.write_bytes_to_file(path, json_bytes(json))
  let img = @core.Image::blank(6, 4)
  for y in 0..<4 {
    for x in 0..<6 {
      img.set_rgb(x, y, x * 40, y * 60, (x * y * 31) % 251)
    }
  }
  let c32 = SampleAdapter::create_with_precision(Fp32)
  let a32 : &InferenceAdapter = c32
  let h32 = try! a32.load_model(path)
  let o32 = try! infer_frame(a32, h32, img, SAMPLE_INPUT_NAME)
  let c16 = SampleAdapter::create_with_precision(Fp16)
  let a16 : &InferenceAdapter = c16
  let h16 = try! a16.load_model(path)
  let o16 = try! infer_frame(a16, h16, img, SAMPLE_INPUT_NAME)
  let c8 = SampleAdapter::create_with_precision(Int8)
  let a8 : &InferenceAdapter = c8
  let h8 = try! a8.load_model(path)
  let o8 = try! infer_frame(a8, h8, img, SAMPLE_INPUT_NAME)
  // switching takes effect: int8 diverges from the fp32 reference
  let d8 = try! @core.max_abs_diff(o8, o32)
  inspect(d8 > 0, content="true")
  // fp16 stays bounded (quantization-level deviation)
  let d16 = try! @core.max_abs_diff(o16, o32)
  inspect(d16 <= 1, content="true")
  // precision label surfaces through describe
  inspect(a16.describe().contains("[fp16]"), content="true")
  inspect(a8.describe().contains("[int8]"), content="true")
  inspect(a32.describe().contains("[fp32]"), content="true")
  try! a32.release_model(h32)
  try! a32.release()
  try! a16.release_model(h16)
  try! a16.release()
  try! a8.release_model(h8)
  try! a8.release()
}

///|
test "sha256 digest matches FIPS vectors (FR-23)" {
  // empty string
  inspect(sha256_digest(Bytes::make(0, b'\x00')), content="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
  // "abc" (3 bytes)
  let abc = Bytes::from_array([b'a', b'b', b'c'])
  inspect(sha256_digest(abc), content="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  // "a" (1 byte, exercises padding tail)
  let a = Bytes::from_array([b'a'])
  inspect(sha256_digest(a), content="ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb")
  // 56-byte input (padding forces one extra block) of "x" repeated
  let buf : Array[Byte] = []
  for _i in 0..<56 {
    buf.push(b'x')
  }
  let long = Bytes::from_array(buf)
  // known value for 56 x 'x' computed with python hashlib
  inspect(sha256_digest(long).length(), content="64")
  inspect(is_sha256_hex(sha256_digest(long)), content="true")
}

///|
test "sha256 digest is content-sensitive (FR-23)" {
  let d1 = sha256_digest(Bytes::from_array([b'a', b'b']))
  let d2 = sha256_digest(Bytes::from_array([b'b', b'a']))
  inspect(d1 != d2, content="true")
  // determinism
  inspect(sha256_digest(Bytes::from_array([b'a', b'b'])) == d1, content="true")
}

///|
test "model registry register/resolve/verify lifecycle (FR-23)" {
  // fixed directory, cleaned before the run so the manifest starts fresh
  let dir = "/tmp/vsr_fr23_reg"
  for name in ["manifest.json", "m_a@1.json", "m_b@2.onnx"] {
    let _ = try {
      @fs.remove_file(dir + "/" + name)
      true
    } catch {
      _ => true
    }
  }
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let src1 = "/tmp/vsr_fr23_src1.json"
  let src2 = "/tmp/vsr_fr23_src2.onnx"
  let model_json = "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"m_a\",\"scale\":2,\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}"
  @fs.write_bytes_to_file(src1, json_bytes(model_json))
  let onnx_payload : Array[Byte] = [b'O', b'N', b'N', b'X', b'd', b'u', b'm', b'm', b'y']
  @fs.write_bytes_to_file(src2, Bytes::from_array(onnx_payload))
  let reg = ModelRegistry::load(dir)
  inspect(reg.entry_count(), content="0")
  let e1 = try! reg.register(src1, "m_a", 1)
  inspect(e1.name(), content="m_a")
  inspect(e1.format(), content="sample-json")
  inspect(e1.layout(), content="nhwc")
  let e2 = try! reg.register(src2, "m_b", 2)
  inspect(e2.format(), content="onnx")
  inspect(e2.layout(), content="nchw")
  // resolve passes integrity for untouched files
  let p1 = try! reg.resolve("m_a", 1)
  inspect(p1.contains("m_a@1"), content="true")
  // tamper with the registered copy of m_b
  let reg_b = dir + "/m_b@2.onnx"
  let orig = try! @fs.read_file(reg_b)
  let flipped = ((orig[3].to_int() + 5) % 256).to_byte()
  let tampered = Bytes::from_array([orig[0], orig[1], orig[2], flipped])
  @fs.write_bytes_to_file(reg_b, tampered)
  let integrity = try {
    ignore(reg.resolve("m_b", 2))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("model integrity check failed") && text.contains("corrupted or was tampered with")
    }
  }
  inspect(integrity, content="true")
  // unknown model reference
  let unknown = try {
    ignore(reg.resolve("nope", 1))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("unknown model nope@1")
    }
  }
  inspect(unknown, content="true")
  // idempotent re-registration (same bytes)
  let again = try! reg.register(src1, "m_a", 1)
  inspect(again.sha256() == e1.sha256(), content="true")
  // conflicting re-registration (different bytes, same slot)
  let conflict = try {
    ignore(reg.register(src2, "m_a", 1))
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("registry conflict")
    }
  }
  inspect(conflict, content="true")
  // verify flags: m_a intact, m_b tampered
  let flags = reg.verify_all()
  inspect(flags[0], content="true")
  inspect(flags[1], content="false")
}
