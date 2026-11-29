///|
/// FR-41: VMAF quality metric. The score is produced by a pluggable backend;
/// the ffmpeg backend feeds the reference/output RGB24 frame pairs into
/// ffmpeg's libvmaf filter and parses the JSON log it emits.

///|
/// Aggregated VMAF scores for one sequence run.
pub struct VmafScore {
  avg : Double
  min : Double
  max : Double
  frames : Int32
}

///|
pub fn VmafScore::describe(self : VmafScore) -> String {
  "\{self.avg} avg / \{self.min} min / \{self.max} max over \{self.frames} frames"
}

///|
#borrow(path_data)
extern "C" fn vsr_vmaf_truncate(
  path_data : Bytes,
  path_len : Int32,
) -> Int32 = "vsr_vmaf_truncate"

///|
#borrow(path_data, data)
extern "C" fn vsr_vmaf_append(
  path_data : Bytes,
  path_len : Int32,
  data : Bytes,
  len : Int32,
) -> Int32 = "vsr_vmaf_append"

///|
#borrow(path_data)
extern "C" fn vsr_vmaf_remove(
  path_data : Bytes,
  path_len : Int32,
) -> Int32 = "vsr_vmaf_remove"

///|
#borrow(cmd_data)
extern "C" fn vsr_vmaf_run_command(
  cmd_data : Bytes,
  cmd_len : Int32,
) -> Int32 = "vsr_vmaf_run_command"

///|
#borrow(buf)
extern "C" fn vsr_vmaf_last_error(buf : Bytes, cap : Int32) -> Int32 = "vsr_vmaf_last_error"

///|
fn vmaf_error_string() -> String {
  let buf = Bytes::make(1024, b'\x00')
  ignore(vsr_vmaf_last_error(buf, 1024))
  let length = buf.length()
  let mut n = 0
  while n < length && buf[n] != b'\x00' {
    n = n + 1
  }
  if n == 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// True when an ffmpeg binary is reachable on PATH; the libvmaf filter itself
/// is verified by the backend run (a missing filter fails with ffmpeg's exit
/// status instead of being silently ignored).
pub fn vmaf_ffmpeg_available() -> Bool {
  FfmpegEncoder::available()
}

///|
/// Creates/truncates the temporary reference stream before a run.
pub fn vmaf_temp_reset(path : String) -> Unit raise {
  let p = @utf8.encode(path)
  if vsr_vmaf_truncate(p, p.length()) != 0 {
    raise Failure::Failure(
      "cannot prepare VMAF temporary stream \{path}: \{vmaf_error_string()}",
    )
  }
}

///|
/// Appends one output/reference frame (RGB24, alpha dropped) to a stream.
pub fn vmaf_temp_append(path : String, img : @core.Image) -> Unit raise {
  let px = img.width * img.height
  let rgb : Array[Byte] = Array::make(px * 3, b'\x00')
  for i in 0..<px {
    let s = i * 4
    let d = i * 3
    rgb[d] = img.pixels[s]
    rgb[d + 1] = img.pixels[s + 1]
    rgb[d + 2] = img.pixels[s + 2]
  }
  let p = @utf8.encode(path)
  if vsr_vmaf_append(p, p.length(), Bytes::from_array(rgb), px * 3) != 0 {
    raise Failure::Failure(
      "cannot append a VMAF frame to \{path}: \{vmaf_error_string()}",
    )
  }
}

///|
/// Best-effort cleanup of a temporary stream.
pub fn vmaf_temp_remove(path : String) -> Unit {
  let p = @utf8.encode(path)
  ignore(vsr_vmaf_remove(p, p.length()))
}

///|
fn vmaf_summarize(scores : Array[Double]) -> VmafScore raise {
  if scores.length() == 0 {
    raise Failure::Failure("VMAF report contains no frame scores")
  }
  let mut sum = 0.0
  let mut min_v = scores[0]
  let mut max_v = scores[0]
  for i in 0..<scores.length() {
    sum = sum + scores[i]
    if scores[i] < min_v {
      min_v = scores[i]
    }
    if scores[i] > max_v {
      max_v = scores[i]
    }
  }
  {
    avg: sum / scores.length().to_double(),
    min: min_v,
    max: max_v,
    frames: scores.length(),
  }
}

///|
/// Parses the libvmaf JSON log. Every frame carries a `metrics.vmaf` score;
/// avg/min/max are recomputed from the frame samples so the report does not
/// depend on the optional pooled_metrics section.
pub fn parse_vmaf_report(text : String) -> VmafScore raise {
  let json = try {
    @json.parse(text)
  } catch {
    e =>
      raise Failure::Failure(
        "VMAF report is not valid JSON: \{e}",
      )
  }
  let root = match json {
    Object(o) => o
    _ => raise Failure::Failure("VMAF report must be a JSON object")
  }
  let frames = match root.get("frames") {
    Some(Array(a)) => a
    _ => raise Failure::Failure("VMAF report is missing the \"frames\" array")
  }
  if frames.length() == 0 {
    raise Failure::Failure("VMAF report contains no frames")
  }
  let scores : Array[Double] = []
  for i in 0..<frames.length() {
    let frame = match frames[i] {
      Object(o) => o
      _ =>
        raise Failure::Failure(
          "VMAF report frame #\{i} must be a JSON object",
        )
    }
    let metrics = match frame.get("metrics") {
      Some(Object(o)) => o
      _ =>
        raise Failure::Failure(
          "VMAF report frame #\{i} is missing the \"metrics\" object",
        )
    }
    let score = match metrics.get("vmaf") {
      Some(Number(n, ..)) => n
      _ =>
        raise Failure::Failure(
          "VMAF report frame #\{i} has no numeric \"vmaf\" metric",
        )
    }
    scores.push(score)
  }
  vmaf_summarize(scores)
}

///|
/// Runs the ffmpeg/libvmaf backend over the two temporary RGB24 streams and
/// returns the parsed score. Temporary raw streams are removed on both the
/// success and failure paths; the JSON log is kept on a parse failure so the
/// diagnostic contains a file to inspect.
pub fn run_vmaf_ffmpeg(
  backend : String,
  model : String,
  ref_rgb : String,
  dist_rgb : String,
  width : Int32,
  height : Int32,
  fps : Int32,
  frames : Int32,
  log_path : String,
) -> VmafScore raise {
  if backend != "ffmpeg" {
    raise Failure::Failure(
      "unsupported VMAF backend: \{backend} (available: ffmpeg)",
    )
  }
  if frames <= 0 {
    raise Failure::Failure("VMAF needs at least one frame pair")
  }
  if width < 1 || height < 1 {
    raise Failure::Failure("VMAF frame dimensions must be positive")
  }
  if fps < 1 || fps > 240 {
    raise Failure::Failure("VMAF fps must be within 1..240")
  }
  if !vmaf_ffmpeg_available() {
    raise Failure::Failure(
      "VMAF backend ffmpeg was not found on PATH; install ffmpeg built with --enable-libvmaf (FR-41)",
    )
  }
  let filter =
    "[0:v][1:v]libvmaf=model=version=\{model}:log_fmt=json:log_path=\{log_path}"
  let cmd =
    "ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgb24 -s \{width}x\{height} -r \{fps} -i \{ref_rgb} -f rawvideo -pix_fmt rgb24 -s \{width}x\{height} -r \{fps} -i \{dist_rgb} -lavfi '\{filter}' -f null -"
  let cmd_bytes = @utf8.encode(cmd)
  let rc = vsr_vmaf_run_command(cmd_bytes, cmd_bytes.length())
  if rc != 0 {
    vmaf_temp_remove(ref_rgb)
    vmaf_temp_remove(dist_rgb)
    raise Failure::Failure(
      "VMAF backend (\{backend}) failed: \{vmaf_error_string()}; ensure ffmpeg is built with --enable-libvmaf",
    )
  }
  if !@fs.path_exists(log_path) {
    vmaf_temp_remove(ref_rgb)
    vmaf_temp_remove(dist_rgb)
    raise Failure::Failure(
      "VMAF backend (\{backend}) produced no JSON log at \{log_path}; check that the libvmaf filter is available",
    )
  }
  let text = @utf8.decode_lossy(@fs.read_file(log_path))
  let score = try {
    parse_vmaf_report(text)
  } catch {
    e => {
      vmaf_temp_remove(ref_rgb)
      vmaf_temp_remove(dist_rgb)
      raise Failure::Failure(
        "cannot parse VMAF report \{log_path}: \{e}",
      )
    }
  }
  vmaf_temp_remove(ref_rgb)
  vmaf_temp_remove(dist_rgb)
  vmaf_temp_remove(log_path)
  score
}
