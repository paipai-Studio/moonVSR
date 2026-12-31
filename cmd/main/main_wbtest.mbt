///|
test "config parser handles comments blank lines and spacing" {
  let pairs = try! parse_config_bytes(
    ascii_bytes("# header\r\n\nmodel = fast  # inline\n tile =64\n"),
  )
  inspect(pairs.length(), content="2")
  inspect(pairs[0].0, content="model")
  inspect(pairs[0].1, content="fast")
  inspect(pairs[1].0, content="tile")
  inspect(pairs[1].1, content="64")
}

///|
test "config parser rejects missing equals" {
  let failed = try {
    ignore(parse_config_bytes(ascii_bytes("scale 2\n")))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}

///|
test "resolve config binds fast preset" {
  let args = [
    "upscale", "--in", "a.ppm", "--out", "b.ppm", "--model", "fast",
  ]
  let cfg = try! resolve_config(args, 0.0)
  inspect(cfg.model, content="fast")
  inspect(cfg.sharpen, content="0")
  inspect(cfg.temporal, content="0")
  inspect(cfg.window, content="3")
  inspect(cfg.tile, content="0")
}

///|
test "resolve config explicit flags win over preset and file" {
  let path = "/tmp/vsr_moonvsr_cfg_test.cfg"
  @fs.write_bytes_to_file(
    path,
    ascii_bytes("scale = 3\nsharpen = 0.1\nmodel = fast\n"),
  )
  let cfg = try! resolve_config(
    ["moonvsr", "upscale", "--config", path],
    0.0,
  )
  inspect(cfg.scale, content="3")
  inspect(cfg.model, content="fast")
  inspect(cfg.sharpen, content="0.1")
  let args = [
    "moonvsr", "upscale", "--config", path, "--scale", "4", "--sharpen", "0.8",
  ]
  let cfg2 = try! resolve_config(args, 0.0)
  inspect(cfg2.scale, content="4")
  inspect(cfg2.sharpen, content="0.8")
}

///|
test "resolve config rejects unknown key model engine" {
  let path = "/tmp/vsr_moonvsr_cfg_bad.cfg"
  @fs.write_bytes_to_file(path, ascii_bytes("bogus = 1\n"))
  let failed = try {
    ignore(resolve_config(["moonvsr", "upscale", "--config", path], 0.0))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
  let failed_model = try {
    ignore(resolve_config(["moonvsr", "upscale", "--model", "bogus"], 0.0))
    false
  } catch {
    _ => true
  }
  inspect(failed_model, content="true")
  let failed_engine = try {
    ignore(resolve_config(["moonvsr", "upscale", "--engine", "vulkan"], 0.2))
    false
  } catch {
    _ => true
  }
  inspect(failed_engine, content="true")
}

///|
test "quality presets match documented templates" {
  let (sm, ss, st, sw) = try! quality_preset("speed", 0.2)
  inspect(sm, content="fast")
  inspect(ss, content="0")
  inspect(st, content="0")
  inspect(sw, content="1")
  let (bm, bs, bt, bw) = try! quality_preset("balanced", 0.25)
  inspect(bm, content="default")
  inspect(bs, content="0.6")
  inspect(bt, content="0.25")
  inspect(bw, content="3")
  let (qm, qs, qt, qw) = try! quality_preset("quality", 0.2)
  inspect(qm, content="default")
  inspect(qs, content="0.8")
  inspect(qt, content="0.35")
  inspect(qw, content="5")
}

///|
test "resolve config binds quality presets" {
  let speed = try! resolve_config(
    ["moonvsr", "upscale", "--quality", "speed"],
    0.2,
  )
  inspect(speed.quality, content="speed")
  inspect(speed.model, content="fast")
  inspect(speed.sharpen, content="0")
  inspect(speed.temporal, content="0")
  inspect(speed.window, content="1")
  let qual = try! resolve_config(
    ["moonvsr", "upscale", "--quality", "quality"],
    0.2,
  )
  inspect(qual.quality, content="quality")
  inspect(qual.sharpen, content="0.8")
  inspect(qual.temporal, content="0.35")
  inspect(qual.window, content="5")
}

///|
test "resolve config explicit flags override quality preset" {
  let cfg = try! resolve_config(
    ["moonvsr", "upscale", "--quality", "speed", "--sharpen", "0.6"],
    0.2,
  )
  inspect(cfg.quality, content="speed")
  inspect(cfg.model, content="fast")
  inspect(cfg.sharpen, content="0.6")
  inspect(cfg.temporal, content="0")
  inspect(cfg.window, content="1")
}

///|
test "resolve config quality key overrides preset" {
  let path = "/tmp/vsr_moonvsr_qcfg.cfg"
  @fs.write_bytes_to_file(path, ascii_bytes("quality = speed\nsharpen = 0.5\n"))
  let cfg = try! resolve_config(["moonvsr", "upscale", "--config", path], 0.2)
  inspect(cfg.quality, content="speed")
  inspect(cfg.sharpen, content="0.5")
  inspect(cfg.model, content="fast")
  inspect(cfg.temporal, content="0")
  inspect(cfg.window, content="1")
}

///|
test "resolve config rejects unknown quality preset" {
  let failed = try {
    ignore(resolve_config(["moonvsr", "upscale", "--quality", "bogus"], 0.2))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
  let path = "/tmp/vsr_moonvsr_qbad.cfg"
  @fs.write_bytes_to_file(path, ascii_bytes("quality = bogus\n"))
  let failed_cfg = try {
    ignore(resolve_config(["moonvsr", "upscale", "--config", path], 0.2))
    false
  } catch {
    _ => true
  }
  inspect(failed_cfg, content="true")
}

///|
test "anti-flicker off zeroes preset temporal, keeps other fields" {
  let cfg = try! resolve_config(["moonvsr", "upscale", "--anti-flicker", "off"], 0.2)
  inspect(cfg.antiflicker, content="off")
  inspect(cfg.temporal, content="0")
  inspect(cfg.model, content="default")
  inspect(cfg.sharpen, content="0.6")
  inspect(cfg.window, content="3")
}

///|
test "anti-flicker off zeroes config temporal" {
  let path = "/tmp/vsr_moonvsr_afcfg.cfg"
  @fs.write_bytes_to_file(path, ascii_bytes("temporal = 0.5\nantiflicker = off\n"))
  let cfg = try! resolve_config(["moonvsr", "upscale", "--config", path], 0.2)
  inspect(cfg.antiflicker, content="off")
  inspect(cfg.temporal, content="0")
}

///|
test "anti-flicker off respects explicit --temporal" {
  let cfg = try! resolve_config(
    ["moonvsr", "upscale", "--anti-flicker", "off", "--temporal", "0.4"],
    0.2,
  )
  inspect(cfg.antiflicker, content="off")
  inspect(cfg.temporal, content="0.4")
}

///|
test "anti-flicker off keeps quality preset template except temporal" {
  let cfg = try! resolve_config(
    ["moonvsr", "upscale", "--quality", "quality", "--anti-flicker", "off"],
    0.2,
  )
  inspect(cfg.antiflicker, content="off")
  inspect(cfg.sharpen, content="0.8")
  inspect(cfg.temporal, content="0")
  inspect(cfg.window, content="5")
}

///|
test "anti-flicker on equals default behaviour" {
  let on = try! resolve_config(["moonvsr", "upscale", "--anti-flicker", "on"], 0.2)
  let def = try! resolve_config(["moonvsr", "upscale"], 0.2)
  inspect(on.antiflicker, content="on")
  inspect(def.antiflicker, content="on")
  inspect(on.temporal, content="0.2")
  inspect(def.temporal, content="0.2")
}

///|
test "summary line and config-out round-trip antiflicker" {
  let cfg = try! resolve_config(["moonvsr", "upscale", "--anti-flicker", "off"], 0.2)
  inspect(cfg.summary().contains("antiflicker=off"), content="true")
  save_config_file(cfg, "/tmp/vsr_moonvsr_af_out.cfg")
  let round = try! resolve_config(
    ["moonvsr", "upscale", "--config", "/tmp/vsr_moonvsr_af_out.cfg"],
    0.2,
  )
  inspect(round.antiflicker, content="off")
  inspect(round.temporal, content="0")
}

///|
test "resolve config rejects unknown anti-flicker value" {
  let failed = try {
    ignore(resolve_config(["moonvsr", "upscale", "--anti-flicker", "bogus"], 0.2))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
  let path = "/tmp/vsr_moonvsr_afbad.cfg"
  @fs.write_bytes_to_file(path, ascii_bytes("antiflicker = bogus\n"))
  let failed_cfg = try {
    ignore(resolve_config(["moonvsr", "upscale", "--config", path], 0.2))
    false
  } catch {
    _ => true
  }
  inspect(failed_cfg, content="true")
}

///|
test "has_flag detects valueless flags" {
  inspect(has_flag(["moonvsr", "upscale", "--resume"], "--resume"), content="true")
  inspect(
    has_flag(["moonvsr", "upscale", "--quiet", "on"], "--resume"),
    content="false",
  )
  inspect(has_flag(["moonvsr", "upscale"], "--resume"), content="false")
}

///|
test "ppm_plausible accepts intact output, rejects truncated/corrupt/size-mismatch" {
  let img = @core.Image::blank(4, 2)
  let data = Bytes::from_array(@core.encode_ppm(img)[:])
  inspect(ppm_plausible(data, 4, 2), content="true")
  inspect(ppm_plausible(data, 8, 4), content="false")
  inspect(ppm_plausible(Bytes::from_array(@core.encode_ppm(img)[:10]), 4, 2), content="false")
  inspect(ppm_plausible(ascii_bytes("bogus"), 4, 2), content="false")
  inspect(ppm_plausible(ascii_bytes(""), 4, 2), content="false")
}

///|
test "resume_plan skips intact frames only" {
  let dir = "/tmp/vsr_moonvsr_resume_plan"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let img = @core.Image::blank(4, 2)
  let intact = Bytes::from_array(@core.encode_ppm(img)[:])
  @fs.write_bytes_to_file(dir + "/frame_000000.ppm", intact)
  @fs.write_bytes_to_file(dir + "/frame_000001.ppm", intact)
  @fs.write_bytes_to_file(dir + "/frame_000002.ppm", Bytes::from_array(@core.encode_ppm(img)[:10]))
  let plan = resume_plan(dir, ["frame_000000.ppm", "frame_000001.ppm", "frame_000002.ppm", "frame_000003.ppm"], 4, 2)
  inspect(plan[0], content="true")
  inspect(plan[1], content="true")
  inspect(plan[2], content="false")
  inspect(plan[3], content="false")
}

///|
fn infer_test_ppm(w : Int32, h : Int32) -> Bytes {
  let img = @core.Image::blank(w, h)
  for y in 0..<h {
    for x in 0..<w {
      img.set_rgb(x, y, x * 40, y * 60, 128)
    }
  }
  Bytes::from_array(@core.encode_ppm(img)[:])
}

///|
fn infer_identity_json(scale : Int32) -> Bytes {
  ascii_bytes(
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"identity\",\"scale\":\{scale},\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}",
  )
}

///|
test "run infer end-to-end writes expected output ppm (FR-20)" {
  let dir = "/tmp/vsr_moonvsr_infer_e2e"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in.ppm"
  let outp = dir + "/out.ppm"
  let modelp = dir + "/model.json"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  @fs.write_bytes_to_file(modelp, infer_identity_json(2))
  run_infer(["moonvsr", "infer", "--in", inp, "--out", outp, "--model", modelp])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(ppm_plausible(payload, 12, 8), content="true")
}

///|
test "run infer honors model scale 4 (FR-20)" {
  let dir = "/tmp/vsr_moonvsr_infer_e2e"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in4.ppm"
  let outp = dir + "/out4.ppm"
  let modelp = dir + "/model4.json"
  @fs.write_bytes_to_file(inp, infer_test_ppm(5, 3))
  @fs.write_bytes_to_file(modelp, infer_identity_json(4))
  run_infer(["moonvsr", "infer", "--in", inp, "--out", outp, "--model", modelp, "--scale", "4"])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(ppm_plausible(payload, 20, 12), content="true")
}

///|
test "run infer rejects scale mismatch (FR-20)" {
  let dir = "/tmp/vsr_moonvsr_infer_e2e"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in_m.ppm"
  let modelp = dir + "/model2.json"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  @fs.write_bytes_to_file(modelp, infer_identity_json(2))
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/never.ppm",
        "--model", modelp, "--scale", "3",
      ]),
    )
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}

///|
test "run infer rejects missing model and bad json (FR-20)" {
  let dir = "/tmp/vsr_moonvsr_infer_e2e"
  let inp = dir + "/in_b.ppm"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  let missing = try {
    ignore(run_infer(["moonvsr", "infer", "--in", inp, "--out", dir + "/n.ppm", "--model", dir + "/nope.json"]))
    false
  } catch {
    _ => true
  }
  inspect(missing, content="true")
  let badp = dir + "/bad.json"
  @fs.write_bytes_to_file(badp, ascii_bytes("{not json"))
  let bad = try {
    ignore(run_infer(["moonvsr", "infer", "--in", inp, "--out", dir + "/n.ppm", "--model", badp]))
    false
  } catch {
    _ => true
  }
  inspect(bad, content="true")
}

///|
fn mw_dim_value(v : Int64) -> Bytes {
  let w = @onnx.PbWriter::make()
  w.write_varint_field(1, v)
  w.finish()
}

///|
fn mw_dim_param(p : String) -> Bytes {
  let w = @onnx.PbWriter::make()
  w.write_string_field(2, p)
  w.finish()
}

///|
fn mw_value_info(name : String, elem : Int64, dims : Array[Bytes]) -> Bytes {
  let tensor = @onnx.PbWriter::make()
  tensor.write_varint_field(1, elem)
  let shape = @onnx.PbWriter::make()
  for d in dims {
    shape.write_bytes_field(1, d)
  }
  tensor.write_bytes_field(2, shape.finish())
  let tp = @onnx.PbWriter::make()
  tp.write_bytes_field(1, tensor.finish())
  let vi = @onnx.PbWriter::make()
  vi.write_string_field(1, name)
  vi.write_bytes_field(2, tp.finish())
  vi.finish()
}

///|
/// Identity-graph ONNX model with NCHW [1,C,H,W] float IO; H/W dynamic
/// unless static_out picks fixed [1,C,4,3] output dims.
fn mw_identity_model(
  ir : Int64,
  elem : Int64,
  in_c : Int64,
  static_out : Bool,
) -> Bytes {
  let in_dims = [
    mw_dim_value(1L),
    mw_dim_value(in_c),
    mw_dim_param("H"),
    mw_dim_param("W"),
  ]
  let out_dims = if static_out {
    [mw_dim_value(1L), mw_dim_value(in_c), mw_dim_value(4L), mw_dim_value(3L)]
  } else {
    in_dims
  }
  let node = @onnx.PbWriter::make()
  node.write_string_field(1, "frame")
  node.write_string_field(2, "upscaled")
  node.write_string_field(4, "Identity")
  let graph = @onnx.PbWriter::make()
  graph.write_bytes_field(1, node.finish())
  graph.write_string_field(2, "identity_vsr_test")
  graph.write_bytes_field(11, mw_value_info("frame", elem, in_dims))
  graph.write_bytes_field(12, mw_value_info("upscaled", elem, out_dims))
  let w = @onnx.PbWriter::make()
  w.write_varint_field(1, ir)
  w.write_string_field(2, "moonvsr-cli-test")
  w.write_varint_field(5, 1L)
  w.write_bytes_field(7, graph.finish())
  w.finish()
}

///|
test "run infer via onnx identity model end-to-end (FR-21)" {
  let dir = "/tmp/vsr_moonvsr_onnx_e2e"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in.ppm"
  let outp = dir + "/out.ppm"
  let modelp = dir + "/m.onnx"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  @fs.write_bytes_to_file(modelp, mw_identity_model(8L, 1L, 3L, false))
  run_infer(["moonvsr", "infer", "--in", inp, "--out", outp, "--model", modelp])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(ppm_plausible(payload, 6, 4), content="true")
}

///|
test "run infer rejects onnx ir_version overflow (FR-21)" {
  let dir = "/tmp/vsr_moonvsr_onnx_e2e"
  let inp = dir + "/in_v.ppm"
  let modelp = dir + "/newer.onnx"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  @fs.write_bytes_to_file(modelp, mw_identity_model(12L, 1L, 3L, false))
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/n.ppm",
        "--model", modelp,
      ]),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("ir_version 12 is newer than supported")
    }
  }
  inspect(failed, content="true")
}

///|
test "run infer rejects onnx input channel mismatch (FR-21)" {
  let dir = "/tmp/vsr_moonvsr_onnx_e2e"
  let inp = dir + "/in_c.ppm"
  let modelp = dir + "/rgba.onnx"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  @fs.write_bytes_to_file(modelp, mw_identity_model(8L, 1L, 4L, false))
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/n2.ppm",
        "--model", modelp,
      ]),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("dim 1 declared 4, got 3")
    }
  }
  inspect(failed, content="true")
}

///|
test "run infer rejects onnx static output mismatch (FR-21)" {
  let dir = "/tmp/vsr_moonvsr_onnx_e2e"
  let inp = dir + "/in_o.ppm"
  let modelp = dir + "/static.onnx"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  @fs.write_bytes_to_file(modelp, mw_identity_model(8L, 1L, 3L, true))
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/n3.ppm",
        "--model", modelp,
      ]),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("output \"upscaled\" dim 3 declared 3, got 6")
    }
  }
  inspect(failed, content="true")
}

///|
fn bytes_starts_with(data : Bytes, needle : String) -> Bool {
  let n = needle.length()
  if data.length() < n {
    return false
  }
  let mut ok = true
  for i in 0..<n {
    if data[i] != (needle.unsafe_get(i).to_int() & 0xFF).to_byte() {
      ok = false
    }
  }
  ok
}

///|
test "run infer stamps precision into output ppm header (FR-22)" {
  let dir = "/tmp/vsr_moonvsr_p22"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in.ppm"
  let outp = dir + "/out16.ppm"
  let modelp = dir + "/m.json"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  @fs.write_bytes_to_file(modelp, infer_identity_json(2))
  run_infer([
    "moonvsr", "infer", "--in", inp, "--out", outp, "--model", modelp,
    "--precision", "fp16",
  ])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(bytes_starts_with(payload, "P6\n# precision=fp16\n"), content="true")
  // the tagged header still parses (dimensions intact)
  inspect(ppm_plausible(payload, 12, 8), content="true")
}

///|
test "run infer rejects invalid precision (FR-22)" {
  let dir = "/tmp/vsr_moonvsr_p22"
  let inp = dir + "/in_bad.ppm"
  let modelp = dir + "/m2.json"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  @fs.write_bytes_to_file(modelp, infer_identity_json(2))
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/bad.ppm",
        "--model", modelp, "--precision", "fp8",
      ]),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("invalid precision \"fp8\"")
    }
  }
  inspect(failed, content="true")
}

///|
test "precision switching changes output bytes (FR-22)" {
  let dir = "/tmp/vsr_moonvsr_p22"
  let modelp = dir + "/m3.json"
  @fs.write_bytes_to_file(modelp, infer_identity_json(2))
  let inp = dir + "/in_p.ppm"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  run_infer([
    "moonvsr", "infer", "--in", inp, "--out", dir + "/o32.ppm",
    "--model", modelp, "--precision", "fp32",
  ])
  run_infer([
    "moonvsr", "infer", "--in", inp, "--out", dir + "/o8.ppm",
    "--model", modelp, "--precision", "int8",
  ])
  let p32 = match read_output_bytes(dir + "/o32.ppm") {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  let p8 = match read_output_bytes(dir + "/o8.ppm") {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  // different precision tags in headers
  inspect(bytes_starts_with(p32, "P6\n# precision=fp32\n"), content="true")
  inspect(bytes_starts_with(p8, "P6\n# precision=int8\n"), content="true")
  // different payloads: precision switch took effect
  let mut diff_bytes = 0
  for i in 0..<p32.length() {
    if i < p8.length() && p32[i] != p8[i] {
      diff_bytes = diff_bytes + 1
    }
  }
  inspect(diff_bytes > 0, content="true")
}

///|
test "models register/list and infer via registry reference (FR-23)" {
  let dir = "/tmp/vsr_fr23_cli"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let src = dir + "/src.json"
  let regdir = dir + "/reg"
  let inp = dir + "/in.ppm"
  let outp = dir + "/out.ppm"
  @fs.write_bytes_to_file(src, infer_identity_json(2))
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  run_models([
    "moonvsr", "models", "register", "--model", src, "--name", "idreg",
    "--version", "1", "--registry", regdir,
  ])
  run_models(["moonvsr", "models", "list", "--registry", regdir])
  run_infer([
    "moonvsr", "infer", "--in", inp, "--out", outp, "--model", "idreg@1",
    "--registry", regdir,
  ])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(ppm_plausible(payload, 12, 8), content="true")
}

///|
test "infer via registry detects tampered model file (FR-23)" {
  let dir = "/tmp/vsr_fr23_cli"
  let regdir = dir + "/reg"
  let inp = dir + "/in_t.ppm"
  @fs.write_bytes_to_file(inp, infer_test_ppm(4, 4))
  // tamper with the registered copy (single byte flip)
  let reg_file = regdir + "/idreg@1.json"
  let orig = match read_output_bytes(reg_file) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  if orig.length() > 4 {
    let arr : Array[Byte] = []
    for i in 0..<orig.length() {
      arr.push(orig[i])
    }
    arr[2] = ((arr[2].to_int() + 3) % 256).to_byte()
    @fs.write_bytes_to_file(reg_file, Bytes::from_array(arr))
  }
  let failed = try {
    ignore(
      run_infer([
        "moonvsr", "infer", "--in", inp, "--out", dir + "/tampered.ppm",
        "--model", "idreg@1", "--registry", regdir,
      ]),
    )
    false
  } catch {
    msg => {
      let text = "\{msg}"
      text.contains("model integrity check failed") && text.contains("tampered")
    }
  }
  inspect(failed, content="true")
}

///|
test "upscale --engine cpu end to end (FR-24)" {
  let dir = "/tmp/vsr_moonvsr_fr24"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let inp = dir + "/in.ppm"
  let outp = dir + "/out.ppm"
  @fs.write_bytes_to_file(inp, infer_test_ppm(6, 4))
  run_upscale([
    "moonvsr", "upscale", "--in", inp, "--out", outp, "--engine", "cpu",
    "--sharpen", "0.4",
  ])
  let payload = match read_output_bytes(outp) {
    Some(b) => b
    None => Bytes::make(0, b'\x00')
  }
  inspect(ppm_plausible(payload, 12, 8), content="true")
}

///|
test "create_processor(cpu) returns the cpu backend (FR-24)" {
  let p = create_processor("cpu")
  match p {
    Cpu(_) => println("")
    _ => fail("create_processor(cpu) did not return the cpu backend")
  }
  p.reset_temporal()
  p.release()
}

///|
test "engine name parsing accepts cpu and rejects others (FR-24)" {
  inspect(parse_engine_name("cpu"), content="cpu")
  inspect(parse_engine_name("auto"), content="auto")
  let rejected = try {
    ignore(parse_engine_name("gpu"))
    false
  } catch {
    msg => "\{msg}".contains("unknown engine: gpu")
  }
  inspect(rejected, content="true")
}

///|
test "resolve_config parses batch flag and config key (FR-25)" {
  let dir = "/tmp/vsr_fr25_cfg"
  let _ = try {
    @fs.create_dir(dir)
    true
  } catch {
    _ => true
  }
  let cfgpath = dir + "/b.cfg"
  @fs.write_bytes_to_file(cfgpath, ascii_bytes("engine = cuda\nbatch = 3\ntemporal = 0.2\n"))
  let cfg = resolve_config(["moonvsr", "upscale", "--config", cfgpath], 0.0)
  inspect(cfg.batch, content="3")
  let cli = resolve_config(
    ["moonvsr", "upscale", "--batch", "4"],
    0.0,
  )
  inspect(cli.batch, content="4")
  // default keeps batching off
  let off = resolve_config(["moonvsr", "upscale"], 0.0)
  inspect(off.batch, content="1")
  let rejected = try {
    ignore(resolve_config(["moonvsr", "upscale", "--batch", "99"], 0.0))
    false
  } catch {
    msg => "\{msg}".contains("batch must be within 1..8")
  }
  inspect(rejected, content="true")
}

///|
test "process_frames on cpu engine matches per-frame loop (FR-25)" {
  let frames : Array[@core.Image] = []
  for i in 0..<3 {
    let img = @core.Image::blank(10, 8)
    for y in 0..<8 {
      for x in 0..<10 {
        img.set_rgb(x, y, (x * 25 + i * 40) % 256, (y * 30) % 256, 90)
      }
    }
    frames.push(img)
  }
  let processor = create_processor("cpu")
  let options = @gpu.UpscaleOptions::new(
    scale=2,
    sharpen=0.4,
    temporal=0.0,
    window=1,
    tile=0,
    roi=None,
  )
  // the cpu engine has no batch path: process_frames falls back to the
  // per-frame loop, so results must equal a manual loop
  let batched = processor.process_frames(frames, options, 4)
  let manual : Array[@core.Image] = []
  for i in 0..<frames.length() {
    manual.push(processor.process(frames[i], options))
  }
  inspect(batched.length(), content="3")
  for i in 0..<3 {
    inspect(try! @core.max_abs_diff(batched[i], manual[i]), content="0")
  }
  // batch off goes through the same fallback
  let single = processor.process_frames(frames, options, 1)
  for i in 0..<3 {
    inspect(try! @core.max_abs_diff(single[i], manual[i]), content="0")
  }
  processor.release()
}

///|
test "codec parse accepts h264/h265 and rejects others (FR-30)" {
  inspect(@codec.Codec::parse("h264").label(), content="h264")
  inspect(@codec.Codec::parse("h265").label(), content="h265")
  inspect(@codec.Codec::parse("hevc").label(), content="h265")
  let rejected = try {
    ignore(@codec.Codec::parse("h266"))
    false
  } catch {
    msg => "\{msg}".contains("unknown codec: h266")
  }
  inspect(rejected, content="true")
}

///|
test "video output detection by extension (FR-30)" {
  inspect(@codec.is_video_output("out.mp4"), content="true")
  inspect(@codec.is_video_output("out.mkv"), content="true")
  inspect(@codec.is_video_output("out.ppm"), content="false")
  inspect(@codec.is_video_output("out.mp4.tmp"), content="false")
}

///|
test "ffmpeg encode roundtrip produces a decodable file (FR-30)" {
  if @codec.FfmpegEncoder::available() {
    let img = @core.Image::blank(16, 12)
    for y in 0..<12 {
      for x in 0..<16 {
        img.set_rgb(x, y, x * 16, y * 21, 90)
      }
    }
    let out = "/tmp/vsr30_wbtest.mp4"
    let e = @codec.FfmpegEncoder::start(
      out,
      @codec.Codec::parse("h264"),
      "24",
      16,
      12,
      @codec.VideoQuality::default_quality(),
    )
    e.write_frame(img)
    let frames = e.finish()
    inspect(frames, content="1")
    let data = @fs.read_file(out)
    // a minimal valid mp4 container is at least a few dozen bytes
    inspect(data.length() > 100, content="true")
  } else {
    // ffmpeg is required for the FR-30 encode path; the matrix script
    // covers the full encode assertions on machines that have it
    inspect(true, content="true")
  }
}

///|
test "rate control parsing: crf/bitrate/default and mutual exclusion (FR-31)" {
  inspect(
    @codec.RateControl::from_flags(Some("18"), None).describe(),
    content="crf 18",
  )
  inspect(
    @codec.RateControl::from_flags(None, Some("4M")).describe(),
    content="bitrate 4M",
  )
  inspect(
    @codec.RateControl::from_flags(None, Some("4000")).describe(),
    content="bitrate 4000k",
  )
  inspect(
    @codec.RateControl::from_flags(None, None).describe(),
    content="encoder default quality",
  )
  let both = try {
    ignore(@codec.RateControl::from_flags(Some("18"), Some("4M")))
    false
  } catch {
    msg => "\{msg}".contains("mutually exclusive")
  }
  inspect(both, content="true")
  let bad_crf = try {
    ignore(@codec.RateControl::from_flags(Some("99"), None))
    false
  } catch {
    msg => "\{msg}".contains("crf must be within 0..51")
  }
  inspect(bad_crf, content="true")
  let bad_br = try {
    ignore(@codec.RateControl::from_flags(None, Some("abc")))
    false
  } catch {
    msg => "\{msg}".contains("invalid bitrate")
  }
  inspect(bad_br, content="true")
}

///|
test "pixel format whitelist (FR-31)" {
  let q = @codec.VideoQuality::from_flags(None, None, Some("yuv444p"))
  inspect(q.describe(), content="encoder default quality yuv444p")
  let rejected = try {
    ignore(@codec.VideoQuality::from_flags(None, None, Some("nv12")))
    false
  } catch {
    msg => "\{msg}".contains("unknown pixel format: nv12")
  }
  inspect(rejected, content="true")
  inspect(
    @codec.VideoQuality::default_quality().describe(),
    content="encoder default quality yuv420p",
  )
}

///|
test "audio track describe video-only vs muxed (FR-32)" {
  let img = @core.Image::blank(16, 12)
  if @codec.FfmpegEncoder::available() {
    let out = "/tmp/vsr32_wbtest.mp4"
    let e = @codec.FfmpegEncoder::start(
      out,
      @codec.Codec::parse("h264"),
      "24",
      16,
      12,
      @codec.VideoQuality::default_quality(),
    )
    inspect(e.audio_describe(), content="no audio")
    e.write_frame(img)
    inspect(e.finish(), content="1")
  } else {
    inspect(true, content="true")
  }
}

///|
test "quality report json shape with and without metrics (FR-33)" {
  let cfg = resolve_config(["moonvsr", "upscale", "--engine", "cuda"], 0.2)
  let timing = ReportTiming::{
    total_ms: 42UL,
    frames: 6,
    avg_ms: 7UL,
    min_ms: 5UL,
    max_ms: 12UL,
    fps: 142.8,
  }
  let metrics = Some(ReportMetrics::{
    psnr_avg: 42.5,
    psnr_min: 40.1,
    psnr_max: 44.9,
    ssim_avg: 0.912,
    ssim_min: 0.905,
    ssim_max: 0.921,
    frames_compared: 6,
    vmaf: None,
  })
  let report = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: true,
    vmaf_backend: "off",
    vmaf_model: "",
    timing,
    metrics,
    hints: None,
  }
  let text = report.to_json().stringify()
  inspect(text.contains("\"config\":{\"model\":\""), content="true")
  inspect(text.contains("\"psnr_avg_db\":42.5"), content="true")
  inspect(text.contains("\"ssim_avg\":0.912"), content="true")
  inspect(text.contains("\"ssim_min\":0.905"), content="true")
  inspect(text.contains("\"ssim_max\":0.921"), content="true")
  inspect(text.contains("\"frames_compared\":6"), content="true")
  // no metrics -> JSON null
  let bare = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: false,
    vmaf_backend: "off",
    vmaf_model: "",
    timing,
    metrics: None,
    hints: None,
  }
  inspect(bare.to_json().stringify().contains("\"metrics\":null"), content="true")
}

///|
test "quality report csv row flattens config/timing/metrics (FR-33)" {
  let cfg = resolve_config(["moonvsr", "upscale"], 0.2)
  let report = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: true,
    vmaf_backend: "off",
    vmaf_model: "",
    timing: ReportTiming::{
      total_ms: 42UL,
      frames: 6,
      avg_ms: 7UL,
      min_ms: 5UL,
      max_ms: 12UL,
      fps: 142.8,
    },
    metrics: None,
    hints: None,
  }
  let csv = report.to_csv()
  let lines = csv.split("\n").to_array()
  inspect(lines[0].has_prefix("model,engine,scale,"), content="true")
  inspect(lines[0].contains("psnr_avg_db"), content="true")
  // no metrics -> the psnr columns stay empty
  inspect(lines[1].contains(",,,") , content="true")
  inspect(lines[1].contains(",h264,"), content="true")
}

///|
test "metrics collector accumulates and clamps psnr (FR-33)" {
  let c = MetricsCollector::create()
  inspect(c.metrics() is None, content="true")
  let a = @core.Image::blank(16, 8)
  let b = @core.Image::blank(16, 8)
  for y in 0..<8 {
    for x in 0..<16 {
      a.set_rgb(x, y, x * 30, y * 40, 90)
      b.set_rgb(x, y, x * 30, y * 40, 90)
    }
  }
  c.compare(a, b, "f_000.ppm")
  // same frame -> psnr caps at the 99 dB reporting ceiling
  let m = c.metrics()
  inspect(m is None, content="false")
  let mm = match m {
    Some(v) => v
    None => fail("metrics should not be empty")
  }
  inspect(mm.frames_compared, content="1")
  inspect(mm.psnr_avg, content="99")
  inspect(mm.ssim_avg > 0.999999, content="true")
  inspect(mm.ssim_min > 0.999999, content="true")
  inspect(mm.ssim_max > 0.999999, content="true")
  // mismatched size raises with a clear message
  let big = @core.Image::blank(16, 12)
  let failed = try {
    ignore(c.compare(big, b, "f_001.ppm"))
    false
  } catch {
    msg => "\{msg}".contains("reference frame f_001.ppm")
  }
  inspect(failed, content="true")
}

///|
test "vmaf report parser averages frame scores (FR-41)" {
  let text =
    "{\"frames\":[{\"frameNum\":0,\"metrics\":{\"vmaf\":90.0}},{\"frameNum\":1,\"metrics\":{\"vmaf\":80.0}}],\"pooled_metrics\":{\"vmaf\":{\"min\":80.0,\"max\":90.0,\"mean\":85.0}}}"
  let score = @codec.parse_vmaf_report(text)
  inspect(score.frames, content="2")
  inspect(score.avg, content="85")
  inspect(score.min, content="80")
  inspect(score.max, content="90")
  // a frame without the vmaf metric is rejected with frame context
  let failed = try {
    ignore(@codec.parse_vmaf_report("{\"frames\":[{\"metrics\":{}}]}"))
    false
  } catch {
    msg => "\{msg}".contains("frame #0")
  }
  inspect(failed, content="true")
}

///|
test "quality report includes vmaf score and config (FR-41)" {
  let cfg = resolve_config(["moonvsr", "upscale"], 0.2)
  let report = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: true,
    vmaf_backend: "ffmpeg",
    vmaf_model: "vmaf_v0.6.1",
    timing: ReportTiming::{
      total_ms: 42UL,
      frames: 4,
      avg_ms: 10UL,
      min_ms: 8UL,
      max_ms: 12UL,
      fps: 100.0,
    },
    metrics: Some(ReportMetrics::{
      psnr_avg: 42.5,
      psnr_min: 40.1,
      psnr_max: 44.9,
      ssim_avg: 0.912,
      ssim_min: 0.905,
      ssim_max: 0.921,
      frames_compared: 4,
      vmaf: Some(ReportVmaf::{
        avg: 88.5,
        min: 87.0,
        max: 90.0,
        frames: 4,
      }),
    }),
    hints: None,
  }
  let text = report.to_json().stringify()
  inspect(text.contains("\"vmaf\":\"ffmpeg\""), content="true")
  inspect(text.contains("\"vmaf_model\":\"vmaf_v0.6.1\""), content="true")
  inspect(text.contains("\"vmaf\":{\"avg\":88.5"), content="true")
  let csv = report.to_csv()
  let lines = csv.split("\n").to_array()
  inspect(
    lines[0].contains("vmaf_avg,vmaf_min,vmaf_max,vmaf_frames"),
    content="true",
  )
  inspect(lines[0].split(",").count(), content="32")
  inspect(lines[1].split(",").count(), content="32")
  inspect(lines[1].contains("vmaf_v0.6.1"), content="true")
  inspect(lines[1].contains("88.5"), content="true")
}

///|
test "vmaf model validation rejects filter metacharacters (FR-41)" {
  inspect(validate_vmaf_model("vmaf_v0.6.1"), content="vmaf_v0.6.1")
  let failed = try {
    ignore(validate_vmaf_model("vmaf:model"))
    false
  } catch {
    msg => "\{msg}".contains("invalid VMAF model")
  }
  inspect(failed, content="true")
}

///|
test "vmaf temp stream append writes rgb24 payload (FR-41)" {
  let path = "/tmp/moonvsr_vmaf_test_\{@env.now()}.rgb"
  @codec.vmaf_temp_reset(path)
  let duplicate = try {
    @codec.vmaf_temp_reset(path)
    false
  } catch {
    _ => true
  }
  inspect(duplicate, content="true")
  let img = @core.Image::blank(2, 2)
  for y in 0..<2 {
    for x in 0..<2 {
      img.set_rgb(x, y, x * 40, y * 50, 90)
    }
  }
  @codec.vmaf_temp_append(path, img)
  inspect(@fs.read_file(path).length(), content="12")
  @codec.vmaf_temp_remove(path)
}

///|
test "hint collector produces advisory levels (FR-42)" {
  let c = HintCollector::create()
  inspect(c.hints() is None, content="true")
  let checker = @core.Image::blank(32, 32)
  for y in 0..<32 {
    for x in 0..<32 {
      let v = if (x + y) % 2 == 0 { 235 } else { 20 }
      checker.set_rgb(x, y, v, v, v)
    }
  }
  c.add(checker)
  let h = match c.hints() {
    Some(v) => v
    None => fail("hints should not be empty")
  }
  inspect(h.sharpness, content="high")
  inspect(h.compression_artifacts, content="low")
  inspect(h.summary.contains("sharp detail"), content="true")
}

///|
test "quality report serializes hints only when enabled (FR-42)" {
  let cfg = resolve_config(["moonvsr", "upscale"], 0.2)
  let timing = ReportTiming::{
    total_ms: 42UL,
    frames: 4,
    avg_ms: 10UL,
    min_ms: 8UL,
    max_ms: 12UL,
    fps: 100.0,
  }
  let base = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: false,
    vmaf_backend: "off",
    vmaf_model: "",
    timing,
    metrics: None,
    hints: None,
  }
  inspect(base.to_json().stringify().contains("\"hints\""), content="false")
  inspect(
    base.to_csv().split("\n").to_array()[0].split(",").count(),
    content="32",
  )
  let hinted = QualityReport::{
    cfg,
    codec: "h264",
    video_fps: 24,
    is_video: false,
    vmaf_backend: "off",
    vmaf_model: "",
    timing,
    metrics: None,
    hints: Some(ReportHints::{
      sharpness: "high",
      compression_artifacts: "low",
      summary: "sharp detail; no obvious compression artifacts",
    }),
  }
  let text = hinted.to_json().stringify()
  inspect(text.contains("\"hints\":{"), content="true")
  inspect(text.contains("\"method\":\"advisory:"), content="true")
  inspect(text.contains("\"sharpness\":\"high\""), content="true")
  inspect(text.contains("\"compression_artifacts\":\"low\""), content="true")
  let lines = hinted.to_csv().split("\n").to_array()
  inspect(
    lines[0].contains("sharpness_hint,compression_artifacts_hint"),
    content="true",
  )
  inspect(lines[0].split(",").count(), content="34")
  inspect(lines[1].split(",").count(), content="34")
  inspect(lines[1].contains("high,low"), content="true")
}

///|
test "quality hints flag requires report (FR-42)" {
  inspect(
    resolve_quality_hints(
      ["moonvsr", "upscale", "--quality-hints", "--report", "r.json"],
      "r.json",
    ),
    content="true",
  )
  inspect(resolve_quality_hints(["moonvsr", "upscale"], ""), content="false")
  let failed = try {
    ignore(resolve_quality_hints(["moonvsr", "upscale", "--quality-hints"], ""))
    false
  } catch {
    msg => "\{msg}".contains("--quality-hints requires --report (FR-42)")
  }
  inspect(failed, content="true")
}

///|
test "log level parsing and help coverage (FR-50)" {
  inspect(parse_log_level("error").label(), content="error")
  inspect(parse_log_level("warn").label(), content="warn")
  inspect(parse_log_level("info").label(), content="info")
  inspect(parse_log_level("debug").label(), content="debug")
  let failed = try {
    ignore(parse_log_level("loud"))
    false
  } catch {
    msg => "\{msg}".contains("invalid --log-level")
  }
  inspect(failed, content="true")
  let text = usage()
  inspect(text.contains("moonbit-vsr"), content="true")
  inspect(text.contains("--in <frame.ppm>"), content="true")
  inspect(text.contains("--out <out.ppm"), content="true")
  inspect(text.contains("--model default|fast"), content="true")
  inspect(text.contains("--scale <N>"), content="true")
  inspect(text.contains("--config <file>"), content="true")
  inspect(text.contains("--log-level error|warn|info|debug"), content="true")
  inspect(text.contains("-h, --help"), content="true")
  inspect(text.contains("--version"), content="true")
}

///|
test "init log level changes runtime verbosity (FR-50)" {
  init_log_level(["moonvsr", "upscale", "--log-level", "debug"])
  inspect(current_log_level().label(), content="debug")
  inspect(debug_enabled(), content="true")
  init_log_level(["moonvsr", "upscale", "--log-level", "error"])
  inspect(current_log_level().label(), content="error")
  inspect(info_enabled(), content="false")
  init_log_level(["moonvsr", "upscale"])
  inspect(current_log_level().label(), content="info")
  let failed = try {
    ignore(init_log_level(["moonvsr", "upscale", "--log-level"]))
    false
  } catch {
    msg => "\{msg}".contains("--log-level requires a value")
  }
  inspect(failed, content="true")
  init_log_level(["moonvsr", "upscale"])
}

///|
test "log format parsing and runtime selection (FR-52)" {
  inspect(parse_log_format("text").label(), content="text")
  inspect(parse_log_format("json").label(), content="json")
  let failed = try {
    ignore(parse_log_format("xml"))
    false
  } catch {
    msg => "\{msg}".contains("invalid --log-format")
  }
  inspect(failed, content="true")
  init_log_format(["moonvsr", "upscale", "--log-format", "json"])
  inspect(current_log_format().label(), content="json")
  init_log_format(["moonvsr", "upscale"])
  inspect(current_log_format().label(), content="text")
  let missing = try {
    ignore(init_log_format(["moonvsr", "upscale", "--log-format"]))
    false
  } catch {
    msg => "\{msg}".contains("--log-format requires a value")
  }
  inspect(missing, content="true")
  init_log_format(["moonvsr", "upscale"])
}

///|
test "progress percent and duration formatting (FR-52)" {
  inspect(progress_percent(0, 10), content="0")
  inspect(progress_percent(3, 10), content="30")
  inspect(progress_percent(10, 10), content="100")
  inspect(progress_percent(1, 0), content="0")
  inspect(format_duration_ms(0UL), content="0 s")
  inspect(format_duration_ms(345UL), content="345 ms")
  inspect(format_duration_ms(1250UL), content="1.2 s")
  inspect(format_duration_ms(1000UL), content="1.0 s")
}

///|
test "usage documents log format (FR-52)" {
  inspect(usage().contains("--log-format text|json"), content="true")
}

///|
/// 回归防护（2026-12-31 验收失败复盘）：构造一份 ffprobe 归一化后的典型
/// HDR10 VideoInfo（xy 分母 50000、lum 分母 10000），用于固化 HDR 编码参数
/// 的合法性与数值换算。
fn hdr_probe_info(
  is_hdr~ : Bool = true,
  hlg~ : Bool = false,
) -> @codec.VideoInfo {
  {
    width: 320, height: 180, fps: 30.0, fps_rational: "30/1",
    sample_aspect_ratio: "1:1",
    rotation: 0,
    duration: 2.0, total_frames: 60,
    codec_name: "hevc", container: "mp4", audio_tracks: 0,
    is_hdr,
    hdr_mode: if hlg { "hlg" } else { "hdr10" },
    color_transfer: if hlg { "arib-std-b67" } else { "smpte2084" },
    color_primaries: "bt2020", color_matrix: "bt2020nc",
    has_mastering_display: !hlg,
    mastering_display_x_g: 0.265, mastering_display_y_g: 0.69,
    mastering_display_x_b: 0.32, mastering_display_y_b: 1.08,
    mastering_display_x_r: 0.68, mastering_display_y_r: 0.32,
    mastering_display_wx: 0.3127, mastering_display_wy: 0.329,
    mastering_display_max_lum: 1000.0, mastering_display_min_lum: 0.0001,
    has_content_light_level: true, content_light_max: 1000,
    content_light_avg: 400,
    is_dolby_vision: false,
  }
}

///|
/// HDR 编码参数必须是 ffmpeg 合法形式：master-display / max-cll 只能作为
/// `-x265-params` 的键（裸 `-master-display` 选项会让 ffmpeg 直接退出），
/// 数值换算回 x265 整数域（xy×50000、lum×10000）。
test "hdr encode args are legal x265-params keys (FR-06)" {
  let args = build_hdr_encode_args(hdr_probe_info(is_hdr=true), "h265")
  inspect(args.contains("-x265-params '"), content="true")
  inspect(
    args.contains(
      "master-display=G(13250,34500)B(16000,54000)R(34000,16000)WP(15635,16450)L(10000000,1)",
    ),
    content="true",
  )
  inspect(args.contains("max-cll=1000,400"), content="true")
  inspect(args.contains("repeat-headers=1"), content="true")
  inspect(args.contains("-color_trc smpte2084"), content="true")
  inspect(args.contains("-color_primaries bt2020"), content="true")
  inspect(args.contains("-colorspace bt2020nc"), content="true")
  inspect(args.contains("-master-display "), content="false")
  inspect(args.contains("-max-cll "), content="false")
}

///|
test "hdr encode args hlg carries cll without mastering display (FR-06)" {
  let args = build_hdr_encode_args(hdr_probe_info(is_hdr=true, hlg=true), "h265")
  inspect(args.contains("-color_trc arib-std-b67"), content="true")
  inspect(args.contains("max-cll=1000,400"), content="true")
  inspect(args.contains("master-display="), content="false")
}

///|
test "hdr encode args h264 keeps color tags only (FR-06)" {
  let args = build_hdr_encode_args(hdr_probe_info(is_hdr=true), "h264")
  inspect(args.contains("-color_trc smpte2084"), content="true")
  inspect(args.contains("x265-params"), content="false")
  inspect(args.contains("master-display"), content="false")
}

///|
test "hdr encode args empty for sdr input (FR-06)" {
  inspect(build_hdr_encode_args(hdr_probe_info(is_hdr=false), "h265"), content="")
  inspect(build_hdr_encode_args(hdr_probe_info(is_hdr=false), "h264"), content="")
}
