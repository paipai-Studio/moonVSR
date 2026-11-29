///|
/// FR-53: optional local HTTP API. Every submitted job runs as an isolated
/// `moonbit-vsr upscale` child process in its own work directory, so concurrent
/// jobs cannot overwrite each other's outputs or state.
///
/// Endpoints:
///   GET  /health
///   GET  /v1/jobs
///   POST /v1/jobs
///   GET  /v1/jobs/{id}
///   GET  /v1/jobs/{id}/result
///   GET  /v1/jobs/{id}/output        (single-frame raw PPM)
///   GET  /v1/jobs/{id}/outputs       (sequence frame list)
///   GET  /v1/jobs/{id}/log
///   GET  /openapi.json

///|
/// Server configuration supplied by `cmd/api`.
pub struct ApiConfig {
  host : String
  port : Int32
  work_dir : String
  max_jobs : Int32
  vsr_bin : String
}

///|
pub fn ApiConfig::new(
  host : String,
  port : Int32,
  work_dir : String,
  max_jobs : Int32,
  vsr_bin : String,
) -> ApiConfig {
  { host, port, work_dir, max_jobs, vsr_bin }
}

///|
struct JobState {
  id : String
  request : JobRequest
  dir : String
  mut status : String
  created_at : UInt64
  mut started_at : UInt64?
  mut finished_at : UInt64?
  mut exit_code : Int32?
  mut error : String?
}

///|
struct JobManager {
  config : ApiConfig
  group : @async.TaskGroup
  sem : @semaphore.Semaphore
  jobs : Map[String, JobState]
  mut counter : Int32
}

///|
fn ensure_dir(path : String) -> Unit raise {
  if !@fs.path_exists(path) {
    @fs.create_dir(path)
  }
}

///|
fn file_is_regular(path : String) -> Bool {
  if !@fs.path_exists(path) {
    return false
  }
  try {
    @fs.is_file(path)
  } catch {
    _ => false
  }
}

///|
fn dir_is_directory(path : String) -> Bool {
  if !@fs.path_exists(path) {
    return false
  }
  try {
    @fs.is_dir(path)
  } catch {
    _ => false
  }
}

///|
fn validate_request_paths(request : JobRequest) -> Unit raise {
  match request.input {
    Some(path) =>
      if !file_is_regular(path) {
        raise Failure::Failure("input file not found: \{path}")
      }
    None => ()
  }
  match request.input_dir {
    Some(path) =>
      if !dir_is_directory(path) {
        raise Failure::Failure("input_dir not found: \{path}")
      }
    None => ()
  }
  match request.config {
    Some(path) =>
      if !file_is_regular(path) {
        raise Failure::Failure("config file not found: \{path}")
      }
    None => ()
  }
}

///|
fn opt_time_json(value : UInt64?) -> Json {
  match value {
    Some(v) => Json::number(v.to_double())
    None => Json::null()
  }
}

///|
fn opt_int_json(value : Int32?) -> Json {
  match value {
    Some(v) => Json::number(v.to_double())
    None => Json::null()
  }
}

///|
fn opt_string_json(value : String?) -> Json {
  match value {
    Some(v) => Json::string(v)
    None => Json::null()
  }
}

///|
fn count_ppm_frames(dir : String) -> Int32 {
  if !@fs.path_exists(dir) {
    return 0
  }
  let names = try {
    @fs.read_dir(dir).to_owned()
  } catch {
    _ => return 0
  }
  let mut count = 0
  for name in names {
    if name.has_suffix(".ppm") {
      count = count + 1
    }
  }
  count
}

///|
fn output_names(dir : String) -> Array[String] {
  let names = try {
    @fs.read_dir(dir).to_owned()
  } catch {
    _ => []
  }
  let ppm : Array[String] = []
  for name in names {
    if name.has_suffix(".ppm") {
      ppm.push(name)
    }
  }
  ppm.sort()
  ppm
}

///|
/// Reads only the tail of a log file so polling a long-running job does not
/// re-read and re-decode the whole log on every request.
fn read_file_tail(path : String, max_bytes : Int64) -> String {
  let file = try {
    @fs.open(path, mode=@fs.ReadOnly)
  } catch {
    _ => return ""
  }
  defer file.close()
  let size = try {
    file.size()
  } catch {
    _ => return ""
  }
  let start = if size > max_bytes { size - max_bytes } else { 0L }
  let n = (size - start).to_int()
  if n <= 0 {
    return ""
  }
  let buf : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  let got = try {
    file.read_into_at(buf.mut_view(), position=start)
  } catch {
    _ => return ""
  }
  let used = if got > n { n } else { got }
  if used <= 0 {
    return ""
  }
  @utf8.decode_lossy(Bytes::from_array(buf.clamped_view(end=used)))
}

///|
fn progress_of(state : JobState) -> JobProgress? {
  let log_path = state.dir + "/log.txt"
  if !@fs.path_exists(log_path) {
    return None
  }
  let text = read_file_tail(log_path, 65536L)
  if text == "" {
    return None
  }
  parse_last_progress(text)
}

///|
fn result_of(state : JobState) -> Json? {
  if state.status != "succeeded" {
    return None
  }
  match state.request.input {
    Some(_) => {
      let path = state.dir + "/out.ppm"
      if !@fs.path_exists(path) {
        return None
      }
      let m : Map[String, Json] = Map::from_array([
        ("type", Json::string("frame")),
        ("output", Json::string(path)),
        ("output_url", Json::string("/v1/jobs/\{state.id}/output")),
      ])
      Some(Json::object(m))
    }
    None => {
      let dir = state.dir + "/out"
      if !@fs.path_exists(dir) {
        return None
      }
      let report_path = state.dir + "/report.json"
      let m : Map[String, Json] = Map::from_array([
        ("type", Json::string("sequence")),
        ("output_dir", Json::string(dir)),
        ("frame_count", Json::number(count_ppm_frames(dir).to_double())),
        (
          "report",
          if @fs.path_exists(report_path) {
            Json::string(report_path)
          } else {
            Json::null()
          },
        ),
        ("outputs_url", Json::string("/v1/jobs/\{state.id}/outputs")),
      ])
      Some(Json::object(m))
    }
  }
}

///|
fn job_json(manager : JobManager, state : JobState) -> Json {
  let result = result_of(state)
  let progress = match progress_of(state) {
    Some(p) => p.to_json()
    None => Json::null()
  }
  let m : Map[String, Json] = Map::from_array([
    ("id", Json::string(state.id)),
    ("status", Json::string(state.status)),
    ("created_at", Json::number(state.created_at.to_double())),
    ("started_at", opt_time_json(state.started_at)),
    ("finished_at", opt_time_json(state.finished_at)),
    ("exit_code", opt_int_json(state.exit_code)),
    ("error", opt_string_json(state.error)),
    ("request", state.request.to_json()),
    ("progress", progress),
    ("result", match result {
      Some(v) => v
      None => Json::null()
    }),
    ("dir", Json::string(state.dir)),
    ("status_url", Json::string("/v1/jobs/\{state.id}")),
    ("result_url", Json::string("/v1/jobs/\{state.id}/result")),
    ("log_url", Json::string("/v1/jobs/\{state.id}/log")),
    ("max_jobs", Json::number(manager.config.max_jobs.to_double())),
  ])
  Json::object(m)
}

///|
fn persist_job(manager : JobManager, state : JobState) -> Unit {
  let text = job_json(manager, state).stringify() + "\n"
  try {
    @fs.write_string_to_file(state.dir + "/job.json", text)
  } catch {
    _ => ()
  }
}

///|
async fn run_job(manager : JobManager, id : String) -> Unit {
  let state = match manager.jobs.get(id) {
    Some(s) => s
    None => return
  }
  manager.sem.acquire()
  defer manager.sem.release()
  state.status = "running"
  state.started_at = Some(@env.now())
  persist_job(manager, state)
  let log_path = state.dir + "/log.txt"
  let args = state.request.cli_args(state.dir)
  let result = try {
    @process.run(
      manager.config.vsr_bin,
      args,
      stdin=@process.Empty,
      stdout=@process.ToFile(log_path),
      stderr=@process.DuplicateStdout,
      inherit_env=true,
    )
  } catch {
    e => {
      state.status = "failed"
      state.error = Some("failed to start moonbit-vsr: " + error_text(e))
      state.finished_at = Some(@env.now())
      persist_job(manager, state)
      return
    }
  }
  state.exit_code = Some(result.exit_code)
  state.finished_at = Some(@env.now())
  if result.exit_code == 0 {
    state.status = "succeeded"
    match result_of(state) {
      Some(_) => {
        state.error = None
      }
      None => {
        state.status = "failed"
        state.error = Some("pipeline finished but the output file is missing")
      }
    }
  } else {
    state.status = "failed"
    state.error = Some(
      "moonbit-vsr exited with status \{result.exit_code}; see /v1/jobs/\{state.id}/log",
    )
  }
  persist_job(manager, state)
}

///|
pub fn JobManager::new(group : @async.TaskGroup, config : ApiConfig) -> JobManager raise {
  ensure_dir(config.work_dir)
  ensure_dir(config.work_dir + "/jobs")
  {
    config,
    group,
    sem: @semaphore.Semaphore(config.max_jobs),
    jobs: Map([]),
    counter: 0,
  }
}

///|
pub fn JobManager::submit(self : JobManager, request : JobRequest) -> String raise {
  validate_request_paths(request)
  let now = @env.now()
  let mut id = job_id(now, self.counter)
  let mut dir = self.config.work_dir + "/jobs/" + id
  while @fs.path_exists(dir) {
    self.counter = self.counter + 1
    id = job_id(now, self.counter)
    dir = self.config.work_dir + "/jobs/" + id
  }
  self.counter = self.counter + 1
  ensure_dir(dir)
  let state : JobState = {
    id,
    request,
    dir,
    status: "queued",
    created_at: now,
    started_at: None,
    finished_at: None,
    exit_code: None,
    error: None,
  }
  self.jobs.set(id, state)
  try {
    @fs.write_string_to_file(
      dir + "/request.json",
      request.to_json().stringify() + "\n",
    )
  } catch {
    _ => ()
  }
  persist_job(self, state)
  self.group.spawn_bg() <| () => {
    run_job(self, id)
  }
  id
}

///|
pub fn JobManager::get(self : JobManager, id : String) -> JobState? {
  self.jobs.get(id)
}

///|
pub fn JobManager::job_json(self : JobManager, id : String) -> Json? {
  match self.jobs.get(id) {
    Some(state) => Some(job_json(self, state))
    None => None
  }
}

///|
pub fn JobManager::list_json(self : JobManager) -> Json {
  let items : Array[Json] = []
  for entry in self.jobs.to_array() {
    items.push(job_json(self, entry.1))
  }
  let m : Map[String, Json] = Map::from_array([
    ("jobs", Json::array(items)),
    ("count", Json::number(items.length().to_double())),
  ])
  Json::object(m)
}

///|
pub fn JobManager::health_json(self : JobManager) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("status", Json::string("ok")),
    ("version", Json::string("0.1.0")),
    ("jobs", Json::number(self.jobs.length().to_double())),
    ("max_jobs", Json::number(self.config.max_jobs.to_double())),
    ("work_dir", Json::string(self.config.work_dir)),
  ])
  Json::object(m)
}

///|
async fn send_json(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  value : Json,
) -> Unit {
  let body = value.stringify()
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": body.length().to_string(),
  }
  conn.send_response(code, reason, extra_headers=headers)
  conn.text.write(body)
}

///|
async fn send_text(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  body : String,
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "text/plain; charset=utf-8",
    "Content-Length": body.length().to_string(),
  }
  conn.send_response(code, reason, extra_headers=headers)
  conn.text.write(body)
}

///|
fn error_text(error : Error) -> String {
  let text = "\{error}"
  if text.has_prefix("Failure: ") {
    text[9:].to_owned()
  } else {
    text
  }
}

///|
async fn send_error(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  message : String,
) -> Unit {
  let m : Map[String, Json] = Map::from_array([
    ("error", Json::string(message)),
    ("status", Json::number(code.to_double())),
  ])
  send_json(conn, code, reason, Json::object(m))
}

///|
fn split_path(path : String) -> String {
  path.split("?").to_array()[0].to_owned()
}

///|
async fn handle_job_route(
  manager : JobManager,
  conn : @http.ServerConnection,
  verb : String,
  id : String,
  sub : String,
) -> Unit {
  let state = match manager.get(id) {
    Some(s) => s
    None => {
      send_error(conn, 404, "NotFound", "unknown job: \{id}")
      return
    }
  }
  if sub == "" {
    if verb == "GET" {
      send_json(conn, 200, "OK", job_json(manager, state))
    } else {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
    }
    return
  }
  if sub == "result" {
    if verb != "GET" {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
      return
    }
    match result_of(state) {
      Some(result) => {
        let m : Map[String, Json] = Map::from_array([
          ("id", Json::string(state.id)),
          ("status", Json::string(state.status)),
          ("result", result),
        ])
        send_json(conn, 200, "OK", Json::object(m))
      }
      None =>
        send_error(
          conn,
          409,
          "Conflict",
          "job is \{state.status}; result is available only after success",
        )
    }
    return
  }
  if sub == "output" {
    if verb != "GET" {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
      return
    }
    match state.request.input {
      Some(_) => {
        let path = state.dir + "/out.ppm"
        if state.status != "succeeded" || !@fs.path_exists(path) {
          send_error(conn, 409, "Conflict", "job is \{state.status}")
          return
        }
        let bytes = try {
          @fs.read_file(path)
        } catch {
          e => {
            send_error(conn, 500, "InternalServerError", "cannot read output: \{e}")
            return
          }
        }
        let headers : Map[@http.CaseInsensitiveString, String] = {
          "Content-Type": "image/x-portable-pixmap",
          "Content-Length": bytes.length().to_string(),
        }
        conn.send_response(200, "OK", extra_headers=headers)
        conn.write(bytes)
      }
      None =>
        send_error(
          conn,
          400,
          "BadRequest",
          "this sequence job has multiple frames; use /outputs",
        )
    }
    return
  }
  if sub == "outputs" {
    if verb != "GET" {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
      return
    }
    match state.request.input {
      Some(_) =>
        send_error(conn, 400, "BadRequest", "single-frame job; use /output")
      None => {
        if state.status != "succeeded" {
          send_error(conn, 409, "Conflict", "job is \{state.status}")
          return
        }
        let names = output_names(state.dir + "/out")
        let arr : Array[Json] = []
        for name in names {
          arr.push(Json::string(name))
        }
        let m : Map[String, Json] = Map::from_array([
          ("id", Json::string(state.id)),
          ("frame_count", Json::number(arr.length().to_double())),
          ("outputs", Json::array(arr)),
        ])
        send_json(conn, 200, "OK", Json::object(m))
      }
    }
    return
  }
  if sub == "log" {
    if verb != "GET" {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
      return
    }
    let path = state.dir + "/log.txt"
    let text = if @fs.path_exists(path) {
      try {
        @fs.read_file_to_string(path)
      } catch {
        _ => "cannot read log"
      }
    } else {
      ""
    }
    send_text(conn, 200, "OK", text)
    return
  }
  send_error(conn, 404, "NotFound", "unknown job subresource: \{sub}")
}

///|
async fn handle_request(
  manager : JobManager,
  request : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Unit {
  let verb = request.meth.to_string()
  let path = split_path(request.path)
  if path == "/health" {
    if verb == "GET" {
      send_json(conn, 200, "OK", manager.health_json())
    } else {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
    }
    return
  }
  if path == "/" {
    if verb == "GET" {
      let m : Map[String, Json] = Map::from_array([
        ("name", Json::string("moonbit-vsr local API")),
        ("version", Json::string("0.1.0")),
        ("docs", Json::string("/openapi.json")),
        ("endpoints", Json::array([
          Json::string("GET /health"),
          Json::string("POST /v1/jobs"),
          Json::string("GET /v1/jobs"),
          Json::string("GET /v1/jobs/{id}"),
          Json::string("GET /v1/jobs/{id}/result"),
          Json::string("GET /v1/jobs/{id}/output"),
          Json::string("GET /v1/jobs/{id}/outputs"),
          Json::string("GET /v1/jobs/{id}/log"),
          Json::string("GET /openapi.json"),
        ])),
      ])
      send_json(conn, 200, "OK", Json::object(m))
    } else {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
    }
    return
  }
  if path == "/openapi.json" {
    if verb == "GET" {
      send_json(conn, 200, "OK", openapi_json())
    } else {
      send_error(conn, 405, "MethodNotAllowed", "use GET")
    }
    return
  }
  if path == "/v1/jobs" {
    if verb == "GET" {
      send_json(conn, 200, "OK", manager.list_json())
    } else if verb == "POST" {
      let body = conn.text.read_all()
      if body.length() > 1048576 {
        send_error(
          conn,
          413,
          "PayloadTooLarge",
          "request body exceeds 1 MiB",
        )
        return
      }
      let job_request = try {
        parse_job_request(body)
      } catch {
        e => {
          send_error(conn, 400, "BadRequest", error_text(e))
          return
        }
      }
      let id = try {
        manager.submit(job_request)
      } catch {
        e => {
          send_error(conn, 400, "BadRequest", error_text(e))
          return
        }
      }
      let m : Map[String, Json] = Map::from_array([
        ("id", Json::string(id)),
        ("status", Json::string("queued")),
        ("status_url", Json::string("/v1/jobs/\{id}")),
        ("result_url", Json::string("/v1/jobs/\{id}/result")),
        ("log_url", Json::string("/v1/jobs/\{id}/log")),
      ])
      send_json(conn, 202, "Accepted", Json::object(m))
    } else {
      send_error(conn, 405, "MethodNotAllowed", "use GET or POST")
    }
    return
  }
  if path.has_prefix("/v1/jobs/") {
    let rest = path[9:].to_owned()
    let parts = rest.split("/").to_array()
    let id = if parts.length() > 0 { parts[0].to_owned() } else { "" }
    if id == "" {
      send_error(conn, 404, "NotFound", "job id is required")
      return
    }
    let sub = if parts.length() > 1 { parts[1].to_owned() } else { "" }
    handle_job_route(manager, conn, verb, id, sub)
    return
  }
  send_error(conn, 404, "NotFound", "unknown route: \{verb} \{path}")
}

///|
pub async fn serve(config : ApiConfig) -> Unit raise {
  ensure_dir(config.work_dir)
  ensure_dir(config.work_dir + "/jobs")
  let addr = @socket.Addr::parse("\{config.host}:\{config.port}")
  let server = @http.Server(addr)
  let bound = server.local_addr()
  println(
    "api     : listening on http://\{bound} (work-dir=\{config.work_dir}, max-jobs=\{config.max_jobs})",
  )
  @async.with_task_group() <| group => {
    let manager = JobManager::new(group, config)
    server.run_forever((request, conn) => handle_request(manager, request, conn))
  }
}
