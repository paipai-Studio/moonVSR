///|
/// FR-33: quality report file (JSON/CSV). One report covers one sequence
/// run: the pipeline configuration, the measured timing, and - when a
/// reference-frame directory is provided - the PSNR metrics computed against
/// those references. The format follows the report file extension
/// (.json -> object, .csv -> single flattened row).

///|
/// Aggregated wall-clock timing of one sequence run.
pub struct ReportTiming {
  total_ms : UInt64
  frames : Int32
  avg_ms : UInt64
  min_ms : UInt64
  max_ms : UInt64
  fps : Double
}

///|
/// FR-41: VMAF score computed by the selected backend; absent (None) unless
/// `--vmaf` was requested and at least one frame pair was scored.
pub struct ReportVmaf {
  avg : Double
  min : Double
  max : Double
  frames : Int32
}

///|
/// FR-42: no-reference qualitative hints. Advisory only - these are not hard
/// metrics and must not be treated as pass/fail thresholds.
pub struct ReportHints {
  sharpness : String
  compression_artifacts : String
  summary : String
}

///|
/// PSNR metrics computed against a reference-frame directory; absent (None)
/// when no reference was provided ("metrics, if computed"). FR-41 adds the
/// optional VMAF score to the same metrics object; FR-40 adds the SSIM
/// average plus its min/max spread across compared frames.
pub struct ReportMetrics {
  psnr_avg : Double
  psnr_min : Double
  psnr_max : Double
  ssim_avg : Double
  ssim_min : Double
  ssim_max : Double
  frames_compared : Int32
  vmaf : ReportVmaf?
}

///|
/// FR-33: one run's quality report payload. FR-41 adds the VMAF configuration
/// (backend + model) so a report can be reproduced; FR-42 adds optional
/// no-reference hints.
pub struct QualityReport {
  cfg : PipelineConfig
  codec : String
  video_fps : Int32
  is_video : Bool
  vmaf_backend : String
  vmaf_model : String
  timing : ReportTiming
  metrics : ReportMetrics?
  hints : ReportHints?
}

///|
fn roi_config_text(roi : (Int32, Int32, Int32, Int32)?) -> String {
  match roi {
    Some((rx, ry, rw, rh)) => "\{rx},\{ry},\{rw},\{rh}"
    None => "off"
  }
}

///|
fn QualityReport::config_json(self : QualityReport) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("model", Json::string(self.cfg.model)),
    ("engine", Json::string(self.cfg.engine)),
    ("scale", Json::number(self.cfg.scale.to_double())),
    ("sharpen", Json::number(self.cfg.sharpen)),
    ("temporal", Json::number(self.cfg.temporal)),
    ("antiflicker", Json::string(self.cfg.antiflicker)),
    ("window", Json::number(self.cfg.window.to_double())),
    ("tile", Json::number(self.cfg.tile.to_double())),
    ("batch", Json::number(self.cfg.batch.to_double())),
    ("roi", Json::string(roi_config_text(self.cfg.roi))),
    ("quality", Json::string(self.cfg.quality)),
    ("fps", Json::number(self.video_fps.to_double())),
    ("codec", Json::string(self.codec)),
    ("vmaf", Json::string(self.vmaf_backend)),
    ("vmaf_model", Json::string(self.vmaf_model)),
  ])
  Json::object(m)
}

///|
fn QualityReport::timing_json(self : QualityReport) -> Json {
  let t = self.timing
  let m : Map[String, Json] = Map::from_array([
    ("total_ms", Json::number(t.total_ms.to_double())),
    ("frames", Json::number(t.frames.to_double())),
    ("avg_ms", Json::number(t.avg_ms.to_double())),
    ("min_ms", Json::number(t.min_ms.to_double())),
    ("max_ms", Json::number(t.max_ms.to_double())),
    ("fps", Json::number(t.fps)),
  ])
  Json::object(m)
}

///|
fn QualityReport::metrics_json(self : QualityReport) -> Json {
  match self.metrics {
    Some(m) => {
      let vmaf = match m.vmaf {
        Some(v) => {
          let vo : Map[String, Json] = Map::from_array([
            ("avg", Json::number(v.avg)),
            ("min", Json::number(v.min)),
            ("max", Json::number(v.max)),
            ("frames", Json::number(v.frames.to_double())),
          ])
          Json::object(vo)
        }
        None => Json::null()
      }
      let o : Map[String, Json] = Map::from_array([
        ("psnr_avg_db", Json::number(m.psnr_avg)),
        ("psnr_min_db", Json::number(m.psnr_min)),
        ("psnr_max_db", Json::number(m.psnr_max)),
        ("ssim_avg", Json::number(m.ssim_avg)),
        ("ssim_min", Json::number(m.ssim_min)),
        ("ssim_max", Json::number(m.ssim_max)),
        ("frames_compared", Json::number(m.frames_compared.to_double())),
        ("vmaf", vmaf),
      ])
      Json::object(o)
    }
    None => Json::null()
  }
}

///|
/// FR-42: serializes the advisory no-reference hints.
fn ReportHints::to_json(self : ReportHints) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("sharpness", Json::string(self.sharpness)),
    ("compression_artifacts", Json::string(self.compression_artifacts)),
    ("summary", Json::string(self.summary)),
    (
      "method",
      Json::string(
        "advisory: laplacian sharpness + 8x8 block-boundary ratio (no ground truth)",
      ),
    ),
  ])
  Json::object(m)
}

///|
pub fn QualityReport::to_json(self : QualityReport) -> Json {
  let m : Map[String, Json] = match self.hints {
    Some(h) =>
      Map::from_array([
        ("config", self.config_json()),
        ("timing", self.timing_json()),
        ("metrics", self.metrics_json()),
        ("hints", h.to_json()),
      ])
    None =>
      Map::from_array([
        ("config", self.config_json()),
        ("timing", self.timing_json()),
        ("metrics", self.metrics_json()),
      ])
  }
  Json::object(m)
}

///|
fn QualityReport::csv_config_row(self : QualityReport) -> String {
  "\{self.cfg.model},\{self.cfg.engine},\{self.cfg.scale},\{self.cfg.sharpen},\{self.cfg.temporal},\{self.cfg.antiflicker},\{self.cfg.window},\{self.cfg.tile},\{self.cfg.batch},\{roi_config_text(self.cfg.roi)},\{self.cfg.quality},\{self.video_fps},\{self.codec},\{self.vmaf_backend},\{self.vmaf_model}"
}

///|
fn QualityReport::csv_timing_row(self : QualityReport) -> String {
  "\{self.timing.total_ms},\{self.timing.frames},\{self.timing.avg_ms},\{self.timing.min_ms},\{self.timing.max_ms},\{self.timing.fps}"
}

///|
fn QualityReport::csv_vmaf_row(self : QualityReport) -> String {
  match self.metrics {
    Some(m) =>
      match m.vmaf {
        Some(v) => "\{v.avg},\{v.min},\{v.max},\{v.frames}"
        None => ",,,"
      }
    None => ",,,"
  }
}

///|
fn QualityReport::csv_metrics_row(self : QualityReport) -> String {
  match self.metrics {
    Some(m) =>
      "\{m.psnr_avg},\{m.psnr_min},\{m.psnr_max},\{m.ssim_avg},\{m.ssim_min},\{m.ssim_max},\{m.frames_compared}"
    None => ",,,,,,"
  }
}

///|
fn QualityReport::csv_hints_row(self : QualityReport) -> String {
  match self.hints {
    Some(h) => "\{h.sharpness},\{h.compression_artifacts}"
    None => ","
  }
}

///|
fn report_csv_header(has_hints : Bool) -> String {
  let base =
    "model,engine,scale,sharpen,temporal,antiflicker,window,tile,batch,roi,quality,fps,codec,vmaf_backend,vmaf_model,total_ms,frames,avg_ms,min_ms,max_ms,fps,vmaf_avg,vmaf_min,vmaf_max,vmaf_frames,psnr_avg_db,psnr_min_db,psnr_max_db,ssim_avg,ssim_min,ssim_max,frames_compared"
  if has_hints {
    base + ",sharpness_hint,compression_artifacts_hint"
  } else {
    base
  }
}

///|
pub fn QualityReport::to_csv(self : QualityReport) -> String {
  let base_row =
    self.csv_config_row() +
    "," +
    self.csv_timing_row() +
    "," +
    self.csv_vmaf_row() +
    "," +
    self.csv_metrics_row()
  let extra = match self.hints {
    Some(_) => "," + self.csv_hints_row()
    None => ""
  }
  report_csv_header(self.hints is Some(_)) + "\n" + base_row + extra + "\n"
}

///|
/// FR-33: writes the report to `path`; the format follows the extension
/// (.json / .csv, anything else is rejected explicitly).
pub fn write_report(path : String, report : QualityReport) -> Unit raise {
  let content : Bytes = if path.has_suffix(".json") {
    @utf8.encode(report.to_json().stringify())
  } else if path.has_suffix(".csv") {
    ascii_bytes(report.to_csv())
  } else {
    raise Failure::Failure(
      "report format must be .json or .csv (from the file extension), got \{path}",
    )
  }
  @fs.write_bytes_to_file(path, content)
}

///|
/// FR-33: per-run PSNR accumulator. Frames are compared one by one as the
/// pipeline produces them; metrics() collapses the samples into a report.
pub struct MetricsCollector {
  samples : Ref[Array[Double]]
  ssim_samples : Ref[Array[Double]]
}

///|
pub fn MetricsCollector::create() -> MetricsCollector {
  let samples : Array[Double] = []
  let ssim_samples : Array[Double] = []
  { samples: Ref(samples), ssim_samples: Ref(ssim_samples) }
}

///|
/// Compares one output frame against its reference; raises with a clear
/// message when the reference size does not match the output size.
pub fn MetricsCollector::compare(
  self : MetricsCollector,
  output : @core.Image,
  reference : @core.Image,
  frame_name : String,
) -> Unit raise {
  if output.width != reference.width || output.height != reference.height {
    raise Failure::Failure(
      "reference frame \{frame_name} is \{reference.width}x\{reference.height} but the output is \{output.width}x\{output.height}; the reference directory must contain frames at the output resolution",
    )
  }
  let mut p = @core.psnr(output, reference)
  // psnr() caps identical frames at 99 dB already; clamp anything above the
  // conventional reporting ceiling so JSON stays a plain finite number
  if p > 99.0 {
    p = 99.0
  }
  self.samples.val.push(p)
  self.ssim_samples.val.push(@core.ssim(output, reference))
}

///|
pub fn MetricsCollector::metrics(self : MetricsCollector) -> ReportMetrics? {
  let s = self.samples.val
  let sv = self.ssim_samples.val
  if s.length() == 0 {
    return None
  }
  let mut sum = 0.0
  let mut min_v = s[0]
  let mut max_v = s[0]
  for i in 0..<s.length() {
    sum = sum + s[i]
    if s[i] < min_v {
      min_v = s[i]
    }
    if s[i] > max_v {
      max_v = s[i]
    }
  }
  let mut ssim_sum = 0.0
  let mut ssim_min_v = sv[0]
  let mut ssim_max_v = sv[0]
  for i in 0..<sv.length() {
    ssim_sum = ssim_sum + sv[i]
    if sv[i] < ssim_min_v {
      ssim_min_v = sv[i]
    }
    if sv[i] > ssim_max_v {
      ssim_max_v = sv[i]
    }
  }
  Some({
    psnr_avg: sum / s.length().to_double(),
    psnr_min: min_v,
    psnr_max: max_v,
    ssim_avg: ssim_sum / sv.length().to_double(),
    ssim_min: ssim_min_v,
    ssim_max: ssim_max_v,
    frames_compared: s.length(),
    vmaf: None,
  })
}

///|
pub fn MetricsCollector::describe(self : MetricsCollector) -> String {
  match self.metrics() {
    Some(m) =>
      "psnr \{m.psnr_avg} dB / ssim \{m.ssim_avg} avg (\{m.ssim_min}..\{m.ssim_max}) over \{m.frames_compared} frames"
    None => "no metrics computed"
  }
}

///|
/// FR-42: per-run no-reference hint accumulator. Each produced frame
/// contributes one sharpness/blockiness sample; hints() turns the averages
/// into qualitative levels.
pub struct HintCollector {
  sharpness_sum : Ref[Double]
  blockiness_sum : Ref[Double]
  frames : Ref[Int32]
}

///|
pub fn HintCollector::create() -> HintCollector {
  { sharpness_sum: Ref(0.0), blockiness_sum: Ref(0.0), frames: Ref(0) }
}

///|
pub fn HintCollector::add(
  self : HintCollector,
  img : @core.Image,
) -> Unit {
  let (sharp, block) = @core.quality_scores(img)
  self.sharpness_sum.val = self.sharpness_sum.val + sharp
  self.blockiness_sum.val = self.blockiness_sum.val + block
  self.frames.val = self.frames.val + 1
}

///|
pub fn HintCollector::hints(self : HintCollector) -> ReportHints? {
  let n = self.frames.val
  if n == 0 {
    return None
  }
  let sharp = self.sharpness_sum.val / n.to_double()
  let block = self.blockiness_sum.val / n.to_double()
  Some({
    sharpness: @core.sharpness_hint(sharp),
    compression_artifacts: @core.blockiness_hint(block),
    summary: @core.hint_summary(sharp, block),
  })
}

///|
pub fn HintCollector::describe(self : HintCollector) -> String {
  match self.hints() {
    Some(h) =>
      "sharpness \{h.sharpness}, compression artifacts \{h.compression_artifacts}"
    None => "no hints computed"
  }
}
