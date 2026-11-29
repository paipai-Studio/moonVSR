///|
fn config_pair_value(
  pairs : Array[(String, String)],
  key : String,
) -> String? {
  let mut found : String? = None
  for pair in pairs {
    let (k, v) = pair
    if k == key {
      found = Some(v)
    }
  }
  found
}

///|
test "json config parses scalars and nested overrides (FR-51)" {
  let text =
    "{\"scale\":2,\"sharpen\":0.4,\"antiflicker\":false,\"pipeline\":{\"scale\":3,\"engine\":\"cpu\"}}"
  let pairs = parse_json_config(text, "pipeline.json")
  inspect(config_pair_value(pairs, "scale") == Some("3"), content="true")
  inspect(config_pair_value(pairs, "sharpen") == Some("0.4"), content="true")
  inspect(config_pair_value(pairs, "antiflicker") == Some("off"), content="true")
  inspect(config_pair_value(pairs, "engine") == Some("cpu"), content="true")
}

///|
test "json config rejects non-object and non-scalar entries (FR-51)" {
  let bad_root = try {
    ignore(parse_json_config("[]", "pipeline.json"))
    false
  } catch {
    msg => "\{msg}".contains("top-level object")
  }
  inspect(bad_root, content="true")
  let bad_value = try {
    ignore(parse_json_config("{\"scale\":[2]}", "pipeline.json"))
    false
  } catch {
    msg => "\{msg}".contains("string, number or boolean")
  }
  inspect(bad_value, content="true")
  let bad_json = try {
    ignore(parse_json_config("{", "pipeline.json"))
    false
  } catch {
    msg => "\{msg}".contains("invalid JSON config")
  }
  inspect(bad_json, content="true")
}

///|
test "yaml config supports comments, quotes and a nested section (FR-51)" {
  let text =
    "# FR-51 config\nengine: cpu\nscale: 2\nantiflicker: \"off\"  # inline\npipeline:\n  scale: 3\n  sharpen: 0.25\nroi: 'off'\n"
  let pairs = parse_yaml_config(text, "pipeline.yaml")
  inspect(config_pair_value(pairs, "engine") == Some("cpu"), content="true")
  inspect(config_pair_value(pairs, "scale") == Some("3"), content="true")
  inspect(config_pair_value(pairs, "sharpen") == Some("0.25"), content="true")
  inspect(config_pair_value(pairs, "antiflicker") == Some("off"), content="true")
  inspect(config_pair_value(pairs, "roi") == Some("off"), content="true")
}

///|
test "yaml config reports indentation and line errors (FR-51)" {
  let indented = try {
    ignore(parse_yaml_config("  scale: 2\n", "pipeline.yaml"))
    false
  } catch {
    msg => "\{msg}".contains("indented entry requires")
  }
  inspect(indented, content="true")
  let section = try {
    ignore(parse_yaml_config("other:\n  scale: 2\n", "pipeline.yaml"))
    false
  } catch {
    msg => "\{msg}".contains("unsupported YAML section")
  }
  inspect(section, content="true")
  let malformed = try {
    ignore(parse_yaml_config("pipeline:\n  - scale\n", "pipeline.yaml"))
    false
  } catch {
    msg =>
      "\{msg}".contains("pipeline.yaml:2") &&
      "\{msg}".contains("expected key: value")
  }
  inspect(malformed, content="true")
}

///|
test "config file overrides preset but CLI flag wins (FR-51)" {
  let id = @env.now()
  let path = "/tmp/moonvsr_fr51_priority_\{id}.json"
  @fs.write_bytes_to_file(
    path,
    @utf8.encode(
      "{\"quality\":\"speed\",\"engine\":\"cpu\",\"scale\":3,\"sharpen\":0.5}",
    ),
  )
  let cfg = resolve_config(
    ["moonvsr", "upscale", "--config", path, "--scale", "2"],
    0.0,
  )
  inspect(cfg.quality, content="speed")
  inspect(cfg.engine, content="cpu")
  inspect(cfg.scale, content="2")
  inspect(cfg.sharpen, content="0.5")
}

///|
test "config-out json and yaml reload to the same settings (FR-51)" {
  let id = @env.now()
  let cfg = resolve_config(
    ["moonvsr", "upscale", "--engine", "cpu", "--scale", "2", "--sharpen", "0.4"],
    0.0,
  )
  let json_path = "/tmp/moonvsr_fr51_out_\{id}.json"
  save_config_file(cfg, json_path)
  let json_cfg = resolve_config(
    ["moonvsr", "upscale", "--config", json_path],
    0.0,
  )
  inspect(json_cfg.engine, content="cpu")
  inspect(json_cfg.scale, content="2")
  inspect(json_cfg.sharpen, content="0.4")
  let yaml_path = "/tmp/moonvsr_fr51_out_\{id}.yaml"
  save_config_file(cfg, yaml_path)
  let yaml_cfg = resolve_config(
    ["moonvsr", "upscale", "--config", yaml_path],
    0.0,
  )
  inspect(yaml_cfg.engine, content="cpu")
  inspect(yaml_cfg.scale, content="2")
  inspect(yaml_cfg.sharpen, content="0.4")
  let legacy_path = "/tmp/moonvsr_fr51_out_\{id}.cfg"
  save_config_file(cfg, legacy_path)
  let legacy_cfg = resolve_config(
    ["moonvsr", "upscale", "--config", legacy_path],
    0.0,
  )
  inspect(legacy_cfg.scale, content="2")
  inspect(legacy_cfg.sharpen, content="0.4")
}

///|
test "config extension matching is case-insensitive (FR-51)" {
  let id = @env.now()
  let path = "/tmp/moonvsr_fr51_case_\{id}.JSON"
  @fs.write_bytes_to_file(
    path,
    @utf8.encode("{\"engine\":\"cpu\",\"scale\":2}"),
  )
  let cfg = resolve_config(["moonvsr", "upscale", "--config", path], 0.0)
  inspect(cfg.engine, content="cpu")
  inspect(cfg.scale, content="2")
}
