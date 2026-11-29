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
let log_level_rank : Ref[Int32] = Ref(2)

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
pub fn info_enabled() -> Bool {
  log_level_rank.val >= 2
}

///|
pub fn debug_enabled() -> Bool {
  log_level_rank.val >= 3
}

///|
pub fn log_info(msg : String) -> Unit {
  if info_enabled() {
    println(msg)
  }
}

///|
pub fn log_warn(msg : String) -> Unit {
  if log_level_rank.val >= 1 {
    println(msg)
  }
}

///|
pub fn log_debug(msg : String) -> Unit {
  if debug_enabled() {
    println(msg)
  }
}

///|
pub fn log_error(msg : String) -> Unit {
  println(msg)
}