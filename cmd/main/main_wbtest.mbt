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
    ignore(resolve_config(["moonvsr", "upscale", "--engine", "vulkan"], 0.0))
    false
  } catch {
    _ => true
  }
  inspect(failed_engine, content="true")
}
