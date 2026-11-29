///|
/// FR-51: JSON / YAML config file support. JSON uses the flat key set from
/// FR-12; an optional `pipeline` / `config` object may hold the same keys and
/// overrides same-named top-level keys. YAML supports a flat `key: value`
/// subset plus the same one-level `pipeline:` / `config:` section. Legacy
/// `key = value` files keep working unchanged.

///|
fn config_number_text(n : Double) -> String {
  let i = n.to_int()
  if n == i.to_double() {
    i.to_string()
  } else {
    n.to_string()
  }
}

///|
fn json_config_scalar(
  key : String,
  value : Json,
  source : String,
) -> String raise {
  match value {
    String(s) => s
    Number(n, ..) => config_number_text(n)
    True => "on"
    False => "off"
    _ =>
      raise Failure::Failure(
        "\{source}: config key \"\{key}\" must be a string, number or boolean",
      )
  }
}

///|
fn json_config_entries(
  obj : Map[String, Json],
  source : String,
) -> Array[(String, String)] raise {
  let top : Array[(String, String)] = []
  let nested : Array[(String, String)] = []
  for entry in obj.to_array() {
    let (key, value) = entry
    match value {
      Object(sub) =>
        if key == "pipeline" || key == "config" {
          for nested_entry in sub.to_array() {
            let (nkey, nvalue) = nested_entry
            nested.push((nkey, json_config_scalar(nkey, nvalue, source)))
          }
        } else {
          raise Failure::Failure(
            "\{source}: config key \"\{key}\" must be a scalar (nested objects are only supported under \"pipeline\" / \"config\")",
          )
        }
      _ => top.push((key, json_config_scalar(key, value, source)))
    }
  }
  for entry in nested {
    top.push(entry)
  }
  top
}

///|
pub fn parse_json_config(
  text : String,
  source : String,
) -> Array[(String, String)] raise {
  let value = try {
    @json.parse(text)
  } catch {
    e =>
      raise Failure::Failure(
        "\{source}: invalid JSON config: \{e}",
      )
  }
  match value {
    Object(obj) => json_config_entries(obj, source)
    _ =>
      raise Failure::Failure(
        "\{source}: JSON config must be a top-level object",
      )
  }
}

///|
fn yaml_indent(line : String) -> Int {
  let bytes = ascii_bytes(line)
  let mut i = 0
  while i < bytes.length() &&
    (bytes[i].to_int() == 32 || bytes[i].to_int() == 9) {
    i = i + 1
  }
  i
}

///|
fn yaml_strip_comment(line : String) -> String {
  let bytes = ascii_bytes(line)
  let mut end = bytes.length()
  let mut quote = 0
  for i in 0..<bytes.length() {
    let c = bytes[i].to_int()
    if quote != 0 {
      if c == quote {
        quote = 0
      }
    } else if c == 34 || c == 39 {
      quote = c
    } else if c == 35 &&
      (i == 0 || bytes[i - 1].to_int() == 32 || bytes[i - 1].to_int() == 9) {
      end = i
      break
    }
  }
  @utf8.decode_lossy(bytes[:end])
}

///|
fn yaml_unquote(value : String) -> String {
  let n = value.length()
  if n >= 2 {
    let first = value.unsafe_get(0).to_int()
    let last = value.unsafe_get(n - 1).to_int()
    if (first == 34 && last == 34) || (first == 39 && last == 39) {
      return value[1:n - 1].to_owned()
    }
  }
  value
}

///|
fn yaml_split_kv(
  line : String,
  source : String,
  lineno : Int,
) -> (String, String) raise {
  let bytes = ascii_bytes(line)
  let mut colon = -1
  let mut quote = 0
  for i in 0..<bytes.length() {
    let c = bytes[i].to_int()
    if quote != 0 {
      if c == quote {
        quote = 0
      }
    } else if c == 34 || c == 39 {
      quote = c
    } else if c == 58 {
      colon = i
      break
    }
  }
  if colon < 0 {
    raise Failure::Failure(
      "\{source}:\{lineno}: invalid YAML config line (expected key: value)",
    )
  }
  let key = @utf8.decode_lossy(bytes[:colon]).trim_space().to_owned()
  let value = @utf8.decode_lossy(bytes[colon + 1:]).trim_space().to_owned()
  if key == "" {
    raise Failure::Failure("\{source}:\{lineno}: empty YAML config key")
  }
  (key, value)
}

///|
pub fn parse_yaml_config(
  text : String,
  source : String,
) -> Array[(String, String)] raise {
  let pairs : Array[(String, String)] = []
  let mut in_section = false
  let mut lineno = 0
  for raw_line in text.split("\n") {
    lineno = lineno + 1
    let line = yaml_strip_comment(raw_line.to_owned())
    let trimmed = line.trim_space().to_owned()
    if trimmed == "" {
      continue
    }
    let indent = yaml_indent(line)
    if trimmed.has_suffix(":") {
      let section = trimmed[:trimmed.length() - 1].trim_space().to_owned()
      if section == "pipeline" || section == "config" {
        in_section = true
        continue
      }
      raise Failure::Failure(
        "\{source}:\{lineno}: unsupported YAML section \"\{section}\" (only pipeline/config)",
      )
    }
    let (key, value) = yaml_split_kv(trimmed, source, lineno)
    if indent > 0 {
      if !in_section {
        raise Failure::Failure(
          "\{source}:\{lineno}: indented entry requires a pipeline/config section",
        )
      }
    } else {
      in_section = false
    }
    pairs.push((key, yaml_unquote(value)))
  }
  pairs
}

///|
fn load_config_pairs(
  path : String,
  data : Bytes,
) -> Array[(String, String)] raise {
  let lower = path.to_lower()
  if lower.has_suffix(".json") {
    parse_json_config(@utf8.decode_lossy(data), path)
  } else if lower.has_suffix(".yaml") || lower.has_suffix(".yml") {
    parse_yaml_config(@utf8.decode_lossy(data), path)
  } else {
    parse_config_bytes(data)
  }
}

///|
fn config_key_is_number(key : String) -> Bool {
  key == "scale" ||
  key == "sharpen" ||
  key == "temporal" ||
  key == "window" ||
  key == "tile" ||
  key == "batch"
}

///|
fn config_pairs(cfg : PipelineConfig) -> Array[(String, String)] {
  let roi_txt = match cfg.roi {
    Some((rx, ry, rw, rh)) => "\{rx},\{ry},\{rw},\{rh}"
    None => "off"
  }
  [
    ("quality", cfg.quality),
    ("model", cfg.model),
    ("engine", cfg.engine),
    ("scale", cfg.scale.to_string()),
    ("sharpen", cfg.sharpen.to_string()),
    ("temporal", cfg.temporal.to_string()),
    ("antiflicker", cfg.antiflicker),
    ("window", cfg.window.to_string()),
    ("tile", cfg.tile.to_string()),
    ("batch", cfg.batch.to_string()),
    ("roi", roi_txt),
  ]
}

///|
fn config_file_text(cfg : PipelineConfig, path : String) -> String raise {
  let pairs = config_pairs(cfg)
  let lower = path.to_lower()
  if lower.has_suffix(".json") {
    let entries : Array[(String, Json)] = []
    for pair in pairs {
      let (key, value) = pair
      if config_key_is_number(key) {
        entries.push((key, Json::number(parse_double(value))))
      } else {
        entries.push((key, Json::string(value)))
      }
    }
    Json::object(Map::from_array(entries)).stringify() + "\n"
  } else if lower.has_suffix(".yaml") || lower.has_suffix(".yml") {
    let mut text = "# moonVSR pipeline config (FR-51 YAML)\n"
    for pair in pairs {
      let (key, value) = pair
      if config_key_is_number(key) {
        text = text + "\{key}: \{value}\n"
      } else {
        text = text + "\{key}: \"\{value}\"\n"
      }
    }
    text
  } else {
    let mut text = "# moonVSR pipeline config (FR-12)\n"
    for pair in pairs {
      let (key, value) = pair
      text = text + "\{key} = \{value}\n"
    }
    text
  }
}