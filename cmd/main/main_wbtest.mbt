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
