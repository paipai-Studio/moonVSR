///|
/// FR-41: VMAF CLI wiring. `--vmaf` turns on the metric, `--vmaf-backend`
/// selects the implementation (ffmpeg/libvmaf today) and `--vmaf-model`
/// selects the libvmaf model. Reference/output frame pairs are appended to
/// two temporary RGB24 streams while the pipeline runs; one backend call
/// scores the whole sequence at the end.

///|
/// NFR-08: temporary directory for VMAF streams. Honors TMPDIR/TEMP/TMP when
/// set to an existing directory, otherwise falls back to /tmp.
fn vmaf_temp_dir() -> String {
  for name in ["TMPDIR", "TEMP", "TMP"] {
    match @env.get_env_var(name) {
      Some(dir) =>
        if dir != "" && @fs.path_exists(dir) {
          return dir
        }
      None => ()
    }
  }
  "/tmp"
}

///|
/// One prepared VMAF run: backend settings, temporary stream paths and the
/// number of frame pairs recorded so far.
pub struct VmafRun {
  backend : String
  model : String
  ref_rgb : String
  dist_rgb : String
  log_path : String
  frames : Ref[Int32]
}

///|
/// libvmaf model names are passed to the filter graph, so restrict them to
/// letters, digits, '_', '.' and '-' (e.g. vmaf_v0.6.1).
fn validate_vmaf_model(name : String) -> String raise {
  if name.length() == 0 || name.length() > 64 {
    raise Failure::Failure(
      "invalid VMAF model name: \"\{name}\" (1..64 chars)",
    )
  }
  for i in 0..<name.length() {
    let c = name.unsafe_get(i).to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c == 46 ||
      c == 45
    if !ok {
      raise Failure::Failure(
        "invalid VMAF model name: \"\{name}\" (letters, digits, '_', '.', '-' only)",
      )
    }
  }
  name
}

///|
/// Parses the FR-41 flags once per sequence run. Returns None when `--vmaf`
/// is absent; validates that the metric has a report to land in, a reference
/// directory to compare against, and a usable backend.
pub fn resolve_vmaf_run(
  args : Array[String],
  report_path : String,
  ref_dir : String?,
) -> VmafRun? raise {
  let enabled = has_flag(args, "--vmaf")
  let backend_flag = flag_value(args, "--vmaf-backend")
  let model_flag = flag_value(args, "--vmaf-model")
  if !enabled {
    if (backend_flag is Some(_)) || (model_flag is Some(_)) {
      raise Failure::Failure(
        "--vmaf-backend/--vmaf-model require --vmaf (FR-41)",
      )
    }
    return None
  }
  if report_path == "" {
    raise Failure::Failure("--vmaf requires --report (FR-41)")
  }
  if ref_dir is None {
    raise Failure::Failure(
      "--vmaf requires --ref-dir (FR-41): VMAF compares output frames with reference frames",
    )
  }
  let backend = match backend_flag {
    Some(v) =>
      match v {
        "ffmpeg" => v
        other =>
          raise Failure::Failure(
            "unknown VMAF backend: \{other} (available: ffmpeg)",
          )
      }
    None => "ffmpeg"
  }
  let model = match model_flag {
    Some(v) => validate_vmaf_model(v)
    None => "vmaf_v0.6.1"
  }
  if !@codec.vmaf_ffmpeg_available() {
    raise Failure::Failure(
      "VMAF backend ffmpeg was not found on PATH; install ffmpeg built with --enable-libvmaf (FR-41)",
    )
  }
  let id = @env.now()
  // NFR-08: honor the platform temporary directory; /tmp is only the last
  // fallback so macOS/Linux keep their usual location.
  let dir = vmaf_temp_dir()
  let ref_rgb = dir + "/moonvsr_vmaf_\{id}_ref.rgb"
  let dist_rgb = dir + "/moonvsr_vmaf_\{id}_dist.rgb"
  let log_path = dir + "/moonvsr_vmaf_\{id}.json"
  @codec.vmaf_temp_reset(ref_rgb)
  @codec.vmaf_temp_reset(dist_rgb)
  Some({
    backend,
    model,
    ref_rgb,
    dist_rgb,
    log_path,
    frames: Ref(0),
  })
}

///|
/// Records one output/reference pair in the two temporary streams.
pub fn VmafRun::record(
  self : VmafRun,
  output : @core.Image,
  reference : @core.Image,
) -> Unit raise {
  @codec.vmaf_temp_append(self.ref_rgb, reference)
  @codec.vmaf_temp_append(self.dist_rgb, output)
  self.frames.val = self.frames.val + 1
}

///|
/// Drops the temporary streams without invoking the backend (used when a run
/// produced no new frame pairs, e.g. a fully resumed sequence).
pub fn VmafRun::discard(self : VmafRun) -> Unit {
  @codec.vmaf_temp_remove(self.ref_rgb)
  @codec.vmaf_temp_remove(self.dist_rgb)
  @codec.vmaf_temp_remove(self.log_path)
}

///|
/// Scores all recorded frame pairs. Returns None when nothing was recorded.
pub fn VmafRun::finish(
  self : VmafRun,
  width : Int32,
  height : Int32,
  fps : Int32,
) -> @codec.VmafScore? raise {
  let frames = self.frames.val
  if frames == 0 {
    self.discard()
    return None
  }
  let score = @codec.run_vmaf_ffmpeg(
    self.backend,
    self.model,
    self.ref_rgb,
    self.dist_rgb,
    width,
    height,
    fps,
    frames,
    self.log_path,
  )
  if score.frames != frames {
    raise Failure::Failure(
      "VMAF backend (\{self.backend}) scored \{score.frames} frames but \{frames} output/reference pairs were recorded",
    )
  }
  Some(score)
}
