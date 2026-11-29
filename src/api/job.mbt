///|
/// FR-53: local HTTP API job request. The API is a thin, isolated wrapper
/// around the `moonbit-vsr upscale` CLI: each job gets its own work directory
/// and child process, so concurrent submissions never share output paths.
///
/// Request fields (exactly one input source):
///   input      : single PPM file
///   input_dir  : numbered PPM sequence directory
///   model      : optional `default|fast|<model path>`
///   scale      : optional output magnification (>= 1)
///   engine     : optional `auto|cuda|webgpu|cpu`
///   config     : optional JSON/YAML/legacy config file
///   log_level  : optional `error|warn|info|debug` (default info)

///|
pub struct JobRequest {
  input : String?
  input_dir : String?
  model : String?
  scale : Int32?
  engine : String?
  config : String?
  log_level : String?
}

///|
fn json_string_field(key : String, value : Json) -> String raise {
  match value {
    String(s) => s
    _ => raise Failure::Failure("field \"\{key}\" must be a string")
  }
}

///|
fn json_scale_field(value : Json) -> Int32 raise {
  match value {
    Number(n, ..) => {
      let i = n.to_int()
      if n != i.to_double() || i < 1 {
        raise Failure::Failure("field \"scale\" must be an integer >= 1")
      }
      i
    }
    _ => raise Failure::Failure("field \"scale\" must be a number")
  }
}

///|
fn validate_optional_text(key : String, value : String) -> String raise {
  if value == "" {
    raise Failure::Failure("field \"\{key}\" must not be empty")
  }
  value
}

///|
pub fn parse_job_request(body : String) -> JobRequest raise {
  let parsed = try {
    @json.parse(body)
  } catch {
    e => raise Failure::Failure("invalid JSON request body: \{e}")
  }
  let obj = match parsed {
    Object(o) => o
    _ => raise Failure::Failure("request body must be a JSON object")
  }
  let mut input : String? = None
  let mut input_dir : String? = None
  let mut model : String? = None
  let mut scale : Int32? = None
  let mut engine : String? = None
  let mut config : String? = None
  let mut log_level : String? = None
  for entry in obj.to_array() {
    let (key, value) = entry
    match key {
      "input" => input = Some(validate_optional_text(key, json_string_field(key, value)))
      "input_dir" =>
        input_dir = Some(validate_optional_text(key, json_string_field(key, value)))
      "model" => model = Some(validate_optional_text(key, json_string_field(key, value)))
      "scale" => scale = Some(json_scale_field(value))
      "engine" => engine = Some(validate_optional_text(key, json_string_field(key, value)))
      "config" => config = Some(validate_optional_text(key, json_string_field(key, value)))
      "log_level" => {
        let level = validate_optional_text(key, json_string_field(key, value))
        match level {
          "error" | "warn" | "info" | "debug" => ()
          _ =>
            raise Failure::Failure(
              "field \"log_level\" must be error|warn|info|debug",
            )
        }
        log_level = Some(level)
      }
      other => raise Failure::Failure("unknown request field: \{other}")
    }
  }
  match (input, input_dir) {
    (Some(_), Some(_)) =>
      raise Failure::Failure(
        "exactly one of \"input\" or \"input_dir\" is required",
      )
    (None, None) =>
      raise Failure::Failure(
        "exactly one of \"input\" or \"input_dir\" is required",
      )
    _ => ()
  }
  { input, input_dir, model, scale, engine, config, log_level }
}

///|
fn push_opt(entries : Array[(String, Json)], key : String, value : String?) -> Unit {
  match value {
    Some(v) => entries.push((key, Json::string(v)))
    None => ()
  }
}

///|
pub fn JobRequest::to_json(self : JobRequest) -> Json {
  let entries : Array[(String, Json)] = []
  push_opt(entries, "input", self.input)
  push_opt(entries, "input_dir", self.input_dir)
  push_opt(entries, "model", self.model)
  match self.scale {
    Some(v) => entries.push(("scale", Json::number(v.to_double())))
    None => ()
  }
  push_opt(entries, "engine", self.engine)
  push_opt(entries, "config", self.config)
  push_opt(entries, "log_level", self.log_level)
  Json::object(Map::from_array(entries))
}

///|
/// Builds the isolated CLI invocation for a job. Outputs always live under the
/// server-allocated `job_dir`; sequence jobs also write `report.json` there.
pub fn JobRequest::cli_args(self : JobRequest, job_dir : String) -> Array[String] {
  let args : Array[String] = ["upscale"]
  match self.input {
    Some(path) => {
      args.push("--in")
      args.push(path)
      args.push("--out")
      args.push(job_dir + "/out.ppm")
    }
    None =>
      match self.input_dir {
        Some(path) => {
          args.push("--in-dir")
          args.push(path)
          args.push("--out-dir")
          args.push(job_dir + "/out")
          args.push("--report")
          args.push(job_dir + "/report.json")
        }
        None => ()
      }
  }
  match self.model {
    Some(v) => {
      args.push("--model")
      args.push(v)
    }
    None => ()
  }
  match self.scale {
    Some(v) => {
      args.push("--scale")
      args.push(v.to_string())
    }
    None => ()
  }
  match self.engine {
    Some(v) => {
      args.push("--engine")
      args.push(v)
    }
    None => ()
  }
  match self.config {
    Some(v) => {
      args.push("--config")
      args.push(v)
    }
    None => ()
  }
  args.push("--log-format")
  args.push("json")
  args.push("--log-level")
  args.push(self.log_level.unwrap_or("info"))
  args
}

///|
/// Last structured progress event parsed from the job log (FR-52 JSON logs).
pub struct JobProgress {
  done : Int32
  total : Int32
  percent : Double
  eta_ms : Double
}

///|
pub fn JobProgress::to_json(self : JobProgress) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("done", Json::number(self.done.to_double())),
    ("total", Json::number(self.total.to_double())),
    ("percent", Json::number(self.percent)),
    ("eta_ms", Json::number(self.eta_ms)),
  ])
  Json::object(m)
}

///|
fn progress_int(obj : Map[String, Json], key : String) -> Int32 raise {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => raise Failure::Failure("progress field \"\{key}\" missing")
  }
}

///|
fn progress_double(obj : Map[String, Json], key : String) -> Double raise {
  match obj.get(key) {
    Some(Number(n, ..)) => n
    _ => raise Failure::Failure("progress field \"\{key}\" missing")
  }
}

///|
pub fn parse_last_progress(text : String) -> JobProgress? {
  let lines = text.split("\n").to_array()
  let mut i = lines.length()
  while i > 0 {
    i = i - 1
    let line = lines[i].trim_space().to_owned()
    if !line.has_prefix("{") {
      continue
    }
    let parsed = try {
      @json.parse(line)
    } catch {
      _ => continue
    }
    let obj = match parsed {
      Object(o) => o
      _ => continue
    }
    let is_progress = match obj.get("event") {
      Some(String(v)) => v == "progress"
      _ => false
    }
    if !is_progress {
      continue
    }
    let progress = try {
      Some(
        {
          done: progress_int(obj, "done"),
          total: progress_int(obj, "total"),
          percent: progress_double(obj, "percent"),
          eta_ms: progress_double(obj, "eta_ms"),
        },
      )
    } catch {
      _ => None
    }
    match progress {
      Some(p) => return Some(p)
      None => ()
    }
  }
  None
}

///|
pub fn job_id(now : UInt64, sequence : Int32) -> String {
  "job-\{now}-\{sequence}"
}