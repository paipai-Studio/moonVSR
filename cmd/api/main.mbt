///|
fn usage() -> String {
  let text =
    #|moonbit-vsr-api - optional local HTTP API for moonbit-vsr
    #|
    #|usage:
    #|  moonbit-vsr-api [--host 127.0.0.1] [--port 8080] [--work-dir .moonvsr-api]
    #|                  [--max-jobs 4] [--vsr-bin <moonbit-vsr>]
    #|
    #|options:
    #|  --host <ip>        bind address (default 127.0.0.1, local only)
    #|  --port <n>         TCP port (default 8080; 0 picks an ephemeral port)
    #|  --work-dir <dir>   job state/output root (default .moonvsr-api)
    #|  --max-jobs <n>     concurrent child processes (default 4)
    #|  --vsr-bin <path>   moonbit-vsr entry used for jobs (default ./moonbit-vsr)
    #|  -h, --help         print this help and exit
    #|
    #|endpoints: GET /health, POST /v1/jobs, GET /v1/jobs[/{id}[/result|output|outputs|log]],
    #|           GET /openapi.json
  text
}

///|
fn flag_value(args : Array[String], name : String) -> String? {
  let mut i = 1
  while i + 1 < args.length() {
    if args[i] == name {
      return Some(args[i + 1])
    }
    i = i + 1
  }
  None
}

///|
fn has_flag(args : Array[String], name : String) -> Bool {
  for i in 1..<args.length() {
    if args[i] == name {
      return true
    }
  }
  false
}

///|
fn parse_int_flag(args : Array[String], name : String, fallback : Int32) -> Int32 raise {
  match flag_value(args, name) {
    Some(v) => {
      let bytes = v.length()
      if bytes == 0 {
        raise Failure::Failure("\{name} requires an integer")
      }
      let mut n = 0
      for i in 0..<bytes {
        let c = v.unsafe_get(i).to_int()
        if c < 48 || c > 57 {
          raise Failure::Failure("\{name} requires a non-negative integer")
        }
        n = n * 10 + (c - 48)
      }
      n
    }
    None => fallback
  }
}

///|
fn default_vsr_bin() -> String {
  let candidates = [
    "./moonbit-vsr",
    "_build/native/release/build/cmd/main/main.exe",
    "_build/native/debug/build/cmd/main/main.exe",
  ]
  for path in candidates {
    if @fs.path_exists(path) {
      return path
    }
  }
  "moonbit-vsr"
}

///|
async fn main {
  let args = @env.args()
  if has_flag(args, "-h") || has_flag(args, "--help") {
    println(usage())
    return
  }
  try {
    let host = match flag_value(args, "--host") {
      Some(v) => v
      None => "127.0.0.1"
    }
    let port = parse_int_flag(args, "--port", 8080)
    if port < 0 || port > 65535 {
      raise Failure::Failure("--port must be within 0..65535")
    }
    let work_dir = match flag_value(args, "--work-dir") {
      Some(v) => v
      None => ".moonvsr-api"
    }
    let max_jobs = parse_int_flag(args, "--max-jobs", 4)
    if max_jobs < 1 {
      raise Failure::Failure("--max-jobs must be >= 1")
    }
    let vsr_bin = match flag_value(args, "--vsr-bin") {
      Some(v) => v
      None => default_vsr_bin()
    }
    @vsrapi.serve(@vsrapi.ApiConfig::new(
      host,
      port,
      work_dir,
      max_jobs,
      vsr_bin,
    ))
  } catch {
    e => {
      println("error: " + "\{e}")
      @env.exit(1)
    }
  }
}
