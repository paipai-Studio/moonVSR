///|
/// FR-50: CLI log level. Controls runtime progress/diagnostic output, not the
/// result output of query commands (probe / quality / models / infer).
pub enum LogLevel {
  Error
  Warn
  Info
  Debug
}

///|
/// FR-52: runtime log format. Text keeps the human-readable lines; JSON emits
/// one structured object per runtime log event (progress events carry fields).
pub enum LogFormat {
  Text
  Json
}

///|
let log_level_rank : Ref[Int32] = Ref(2)

///|
let log_format_kind : Ref[Int32] = Ref(0)

///|
pub fn LogLevel::rank(self : LogLevel) -> Int32 {
  match self {
    Error => 0
    Warn => 1
    Info => 2
    Debug => 3
  }
}

///|
pub fn LogLevel::label(self : LogLevel) -> String {
  match self {
    Error => "error"
    Warn => "warn"
    Info => "info"
    Debug => "debug"
  }
}

///|
pub fn LogFormat::label(self : LogFormat) -> String {
  match self {
    Text => "text"
    Json => "json"
  }
}

///|
pub fn parse_log_level(name : String) -> LogLevel raise {
  match name {
    "error" => Error
    "warn" | "warning" => Warn
    "info" => Info
    "debug" | "verbose" => Debug
    _ =>
      raise Failure::Failure(
        "invalid --log-level: \"\{name}\" (error|warn|info|debug)",
      )
  }
}

///|
pub fn parse_log_format(name : String) -> LogFormat raise {
  match name {
    "text" | "plain" => Text
    "json" | "jsonl" => Json
    _ =>
      raise Failure::Failure(
        "invalid --log-format: \"\{name}\" (text|json)",
      )
  }
}

///|
pub fn init_log_level(args : Array[String]) -> Unit raise {
  if has_flag(args, "--log-level") {
    match flag_value(args, "--log-level") {
      Some(v) => log_level_rank.val = parse_log_level(v).rank()
      None =>
        raise Failure::Failure(
          "--log-level requires a value (error|warn|info|debug)",
        )
    }
  } else {
    log_level_rank.val = 2
  }
}

///|
pub fn init_log_format(args : Array[String]) -> Unit raise {
  if has_flag(args, "--log-format") {
    match flag_value(args, "--log-format") {
      Some(v) =>
        log_format_kind.val = match parse_log_format(v) {
          Text => 0
          Json => 1
        }
      None =>
        raise Failure::Failure(
          "--log-format requires a value (text|json)",
        )
    }
  } else {
    log_format_kind.val = 0
  }
}

///|
pub fn current_log_level() -> LogLevel {
  if log_level_rank.val >= 3 {
    Debug
  } else if log_level_rank.val >= 2 {
    Info
  } else if log_level_rank.val >= 1 {
    Warn
  } else {
    Error
  }
}

///|
pub fn current_log_format() -> LogFormat {
  if log_format_kind.val == 1 {
    Json
  } else {
    Text
  }
}

///|
pub fn info_enabled() -> Bool {
  log_level_rank.val >= 2
}

///|
pub fn debug_enabled() -> Bool {
  log_level_rank.val >= 3
}

///|
///|
/// NFR-15: stable error categories so tooling can react to JSON error events
/// without parsing human text. Categories are derived from the message
/// (usage / config / model / input / io / resource / runtime).
pub fn classify_error(msg : String) -> String {
  let lower = msg.to_lower()
  if lower.contains("unknown command") || lower.contains("requires a value") ||
    lower.contains("invalid --") || lower.contains("--help") ||
    lower.contains("missing --") {
    "usage"
  } else if lower.contains("config") {
    "config"
  } else if lower.contains("model") || lower.contains("sha256") ||
    lower.contains("onnx") {
    "model"
  } else if lower.contains("no such file") || lower.contains("read") ||
    lower.contains("write") || lower.contains("open ") ||
    lower.contains("directory") || lower.contains("path") {
    "io"
  } else if lower.contains("ppm") || lower.contains("frame") ||
    lower.contains("raw") || lower.contains("truncated") {
    "input"
  } else if lower.contains("memory") || lower.contains("exceeds --memory") {
    "resource"
  } else {
    "runtime"
  }
}

///|
fn emit_log(level : String, msg : String) -> Unit {
  if log_format_kind.val == 1 {
    let fields : Array[(String, Json)] = [
      ("level", Json::string(level)),
      ("message", Json::string(msg)),
    ]
    if level == "error" {
      fields.push(("kind", Json::string(classify_error(msg))))
    }
    let obj : Map[String, Json] = Map::from_array(fields)
    println(Json::object(obj).stringify())
  } else {
    println(msg)
  }
}

///|
pub fn log_info(msg : String) -> Unit {
  if info_enabled() {
    emit_log("info", msg)
  }
}

///|
pub fn log_warn(msg : String) -> Unit {
  if log_level_rank.val >= 1 {
    emit_log("warn", msg)
  }
}

///|
pub fn log_debug(msg : String) -> Unit {
  if debug_enabled() {
    emit_log("debug", msg)
  }
}

///|
pub fn log_error(msg : String) -> Unit {
  emit_log("error", msg)
}

///|
/// FR-52: completion percentage in 0..100 (0 when total is unknown).
pub fn progress_percent(done : Int32, total : Int32) -> Double {
  if total <= 0 {
    0.0
  } else {
    done.to_double() * 100.0 / total.to_double()
  }
}

///|
/// FR-52: short human-readable duration for remaining-time estimates.
pub fn format_duration_ms(ms : UInt64) -> String {
  if ms >= 1000UL {
    let sec = ms / 1000UL
    let tenth = (ms % 1000UL) / 100UL
    "\{sec}.\{tenth} s"
  } else if ms > 0UL {
    "\{ms} ms"
  } else {
    "0 s"
  }
}

///|
/// FR-52: progress event with percentage and ETA. Text mode prints the classic
/// frame line; JSON mode emits a structured object with numeric fields.
pub fn log_progress(
  phase : String,
  done : Int32,
  total : Int32,
  frame_ms : UInt64,
  avg_ms : UInt64,
  eta_ms : UInt64,
  detail : String,
) -> Unit {
  if !info_enabled() {
    return
  }
  let percent = progress_percent(done, total)
  if log_format_kind.val == 1 {
    let obj : Map[String, Json] = Map::from_array([
      ("event", Json::string("progress")),
      ("phase", Json::string(phase)),
      ("done", Json::number(done.to_double())),
      ("total", Json::number(total.to_double())),
      ("percent", Json::number(percent)),
      ("frame_ms", Json::number(frame_ms.to_double())),
      ("avg_ms", Json::number(avg_ms.to_double())),
      ("eta_ms", Json::number(eta_ms.to_double())),
      ("detail", Json::string(detail)),
    ])
    println(Json::object(obj).stringify())
  } else {
    let suffix = if detail == "" {
      ""
    } else {
      " | " + detail
    }
    println(
      "frame \{done}/\{total} (\{percent.to_int()}%) | \{frame_ms} ms | avg \{avg_ms} ms | eta \{format_duration_ms(eta_ms)}\{suffix}",
    )
  }
}
