///|
fn usage() -> String {
  let text =
    #|moonbit-vsr (moonVSR) - GPU video super-resolution powered by MoonBit + WebGPU compute
    #|
    #|commands:
    #|  probe                                   print CUDA / WebGPU / CPU device status
    #|  upscale --in <in.ppm> --out <out.ppm>   super-resolve a single PPM frame
    #|  upscale --in-dir <dir> --out-dir <dir>  process a numbered PPM frame sequence
    #|  upscale --in <video.mp4|video.mkv|video.mov|video.avi|video.webm> --out <video.mp4|video.mkv|...>
    #|          FR-01/FR-02/FR-05/FR-06 direct video container input; ffmpeg probes
    #|          metadata (fps, codec, HDR tags) and decodes into an RGB24 pipe
    #|          every frame flows through the normal upscale pipeline and is
    #|          re-encoded into the output container. HDR10/HLG inputs are
    #|          detected and warned explicitly; DV dynamic metadata is NOT
    #|          preserved (only the base layer + color tags).
    #|          range selectors (FR-05): [--start N] [--end N] in seconds, OR
    #|          [--start-frame N] [--end-frame N] frame-indices inclusive
    #|          audio (FR-04): [--audio-track all|none|0,1,2] (default all)
    #|          keeps the input's own audio tracks via stream copy (-c:a copy);
    #|          "none" drops them; [--audio <file>] muxes an external audio
    #|          file as a second input (AAC re-encode, sequence path)
    #|  upscale --in-raw <frames> --raw-format <fmt> --width W --height H --out-dir <dir>
    #|          <fmt>: rgb24|bgr24|rgba|bgra|yuv420p|yuv422p|yuv444p|nv12
    #|          [--color-matrix bt601|bt709] [--color-range limited|full] [--limit N]
    #|          [--scale 2] [--sharpen 0.6] [--temporal 0.2] [--window 3] [--quiet]
    #|          --out <video.mp4|video.mkv> encodes the sequence instead (FR-30):
    #|          [--codec h264|h265] (default h264) [--fps 24]; yuv420p output,
    #|          MP4 gets +faststart; --resume and --batch stay frame-output-only
    #|          video quality (FR-31): [--crf 0..51] or [--bitrate 4M|2500k|4000]
    #|          (mutually exclusive) [--pix-fmt yuv420p|yuv422p|yuv444p|yuv420p10le]
    #|          audio track (FR-32): [--audio <file>] muxes an audio input
    #|          (re-encoded to AAC, -shortest keeps audio/video in sync)
    #|          quality report (FR-33): [--report report.json|report.csv]
    #|          writes config + timing (+ PSNR metrics with [--ref-dir dir])
    #|          VMAF (FR-41): [--vmaf] [--vmaf-backend ffmpeg]
    #|          [--vmaf-model vmaf_v0.6.1] requires --report + --ref-dir;
    #|          scores output frames against the references via libvmaf
    #|          and writes the score + VMAF config into the report
    #|          no-ref hints (FR-42): [--quality-hints] adds advisory
    #|          sharpness / compression-artifact levels (needs --report)
    #|          [--engine auto|cuda|webgpu|cpu]
    #|          FR-24 backend selection: auto tries cuda -> webgpu -> cpu;
    #|          an unavailable backend falls back with a "fallback:" log
    #|          line, cpu is always available (--window: 1/3/5/7 causal
    #|          temporal window; sequence heads shrink the window when
    #|          history is short)
    #|  upscale --in-raw <frames> --raw-format <fmt> --width W --height H --out-dir <dir>
    #|          <fmt>: rgb24|bgr24|rgba|bgra|yuv420p|yuv422p|yuv444p|nv12
    #|          [--color-matrix bt601|bt709] [--color-range limited|full] [--limit N]
    #|  bench [--width 320] [--height 180] [--scale 2] [--iters 10]
    #|  quality                                 print the FR-15 quality preset table
    #|  infer --in <in.ppm> --out <out.ppm> --model <model.json|model.onnx>
    #|        [--scale N] [--precision fp32|fp16|int8] [--model-sha256 <hex>]
    #|                                          NFR-12 hashes the model before
    #|                                          loading; --model-sha256 pins it
    #|                                          run the unified inference adapter
    #|                                          interface (load -> set_input -> run ->
    #|                                          release); FR-21 adds ONNX model loading
    #|                                          with version + IO shape auto-validation;
    #|                                          FR-22 adds numeric precision modes with
    #|                                          the mode stamped into output + log
    #|  models register --model <path> --name <n> [--version 1] [--registry <dir>]
    #|  models list [--registry <dir>]
    #|  models verify [--registry <dir>]
    #|                                          FR-23 local model registry: sha256
    #|                                          integrity + JSON metadata manifest;
    #|  infer ... --model <name>@<version>      resolve through the registry
    #|
    #|global options (any command):
    #|  -h, --help                          print this help and exit
    #|  --version                           print version and exit
    #|  --log-level error|warn|info|debug   runtime log verbosity (default info)
    #|  --log-format text|json              runtime log format (default text)
    #|
    #|common pipeline parameters (see below for the full list):
    #|  --in <frame.ppm> / --in-dir <dir> / --in-raw <frames>
    #|  --out <out.ppm|video.mp4> / --out-dir <dir>
    #|  --model default|fast|<model.json|model.onnx>
    #|  --scale <N>          output magnification factor
    #|  --config <file>      load JSON/YAML/legacy settings; --config-out <file> saves
    #|
    #|quality presets (FR-15), applies to every upscale/bench command:
    #|  --quality speed|balanced|quality
    #|    speed    : model=fast    sharpen=0.0 temporal=0.0  window=1 — pure resample, fastest
    #|    balanced : model=default sharpen=0.6 temporal=0.2  window=3 — default, general use
    #|    quality  : model=default sharpen=0.8 temporal=0.35 window=5 — archival-grade
    #|  explicit flags and config entries override the preset values.
    #|
    #|temporal stability (FR-16), applies to every upscale/bench command:
    #|  --anti-flicker on|off   off is a hard temporal switch: temporal=0 unless
    #|                          --temporal is given explicitly; on (default) keeps
    #|                          the preset/config/flag values (reduces flicker)
    #|
    #|checkpoint resume (FR-17), applies to --in-dir / --in-raw runs:
    #|  --resume                continue an interrupted run: intact output frames
    #|                          are skipped, truncated/corrupt ones are re-rendered;
    #|                          the causal history is warmed up so the output
    #|                          matches an uninterrupted run pixel-for-pixel
    #|
    #|fault tolerance (NFR-11), applies to --in-dir:
    #|  --skip-errors           skip a frame whose decode/inference fails, log it,
    #|                          and finish the remaining frames (exit 0 when at
    #|                          least one frame succeeded)
    #|
    #|pipeline config (FR-12), applies to every upscale/bench command:
    #|  --model default|fast   operator preset; fast = pure Lanczos3 (sharpen/temporal 0
    #|                         unless given explicitly)
    #|  --tile 0|<32..2048>    tile edge in output pixels; 0 = whole frame (default).
    #|                         Tiled runs are pixel-exact with untiled ones.
    #|  --batch 1|<2..8>       FR-25 batched inference: N frames per inference
    #|                         call (cuda path; tile/roi runs fall back to the
    #|                         per-frame loop). 1 = off (default). Outputs stay
    #|                         pixel-identical to per-frame processing.
    #|  --roi x,y,w,h          region of interest in source pixels (FR-14): only the
    #|                         ROI is super-resolved; the rest keeps its un-enhanced
    #|                         content (bilinear resample), boundary stays natural
    #|  --config <file>        load JSON (.json), YAML (.yaml/.yml) or legacy
    #|                         key = value config; explicit CLI flags win;
    #|                         an optional "version = 1" anchor is accepted
    #|  --memory-limit-mb <MB> NFR-07: reject runs whose estimated per-frame
    #|                         working set exceeds MB (absent = no check)
    #|  --config-out <file>    save the effective pipeline config (format from
    #|                         the .json/.yaml/.yml/.cfg extension)
    #|  every run prints "config : ..." summarizing the effective settings
    #|
    #|video pipeline: tools/ffmpeg_vsr.sh <in.mp4> <out.mp4> <scale>
    #|
    #|sdk (FR-54): embeddable MoonBit API in src/sdk; example: examples/sdk_upscale
    #|
    #|examples:
    #|  moonbit-vsr probe
    #|  moonbit-vsr upscale --in in.ppm --out out.ppm --model default \
    #|      --scale 2 --config pipeline.cfg --log-level info
    #|  moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    #|      --config config.cfg --config-out effective.cfg --log-level debug
    #|
  text
}

///|
fn flag_value(args : Array[String], name : String) -> String? {
  let n = args.length()
  let mut i = 2
  while i + 1 < n {
    if args[i] == name {
      return Some(args[i + 1])
    }
    i = i + 1
  }
  None
}

///|
/// Presence-only flag lookup (FR-17 `--resume` takes no value).
fn has_flag(args : Array[String], name : String) -> Bool {
  let n = args.length()
  let mut i = 2
  while i < n {
    if args[i] == name {
      return true
    }
    i = i + 1
  }
  false
}

///|
/// FR-17 checkpoint resume: a candidate output frame counts as intact only if
/// it parses as an 8-bit P6 PPM, its declared size matches the expected output
/// size, and the payload is complete (a truncated write fails the length
/// check and gets re-rendered).
fn ppm_plausible(data : Bytes, expect_w : Int32, expect_h : Int32) -> Bool {
  let n = data.length()
  if n < 2 || data[0] != b'P' || data[1] != b'6' {
    return false
  }
  let vals : Array[Int32] = []
  let mut pos = 2
  while vals.length() < 3 && pos < n {
    while pos < n &&
      (data[pos] == b'\n' ||
      data[pos] == b' ' ||
      data[pos] == b'\t' ||
      data[pos] == b'\r') {
      pos = pos + 1
    }
    while pos < n && data[pos] == b'#' {
      while pos < n && data[pos] != b'\n' {
        pos = pos + 1
      }
      while pos < n &&
        (data[pos] == b'\n' ||
        data[pos] == b' ' ||
        data[pos] == b'\t' ||
        data[pos] == b'\r') {
        pos = pos + 1
      }
    }
    if pos >= n || data[pos] < b'0' || data[pos] > b'9' {
      return false
    }
    let mut v = 0
    while pos < n && data[pos] >= b'0' && data[pos] <= b'9' {
      v = v * 10 + (data[pos] - b'0').to_int()
      pos = pos + 1
      if v > 1000000 {
        return false
      }
    }
    vals.push(v)
  }
  if vals.length() < 3 || pos >= n || vals[2] != 255 {
    return false
  }
  if vals[0] != expect_w || vals[1] != expect_h {
    return false
  }
  n - (pos + 1) == vals[0] * vals[1] * 3
}

///|
/// Reads an optional file; None when missing or unreadable (resume planning).
fn read_output_bytes(path : String) -> Bytes? {
  let mut found : Bytes? = None
  let ok = try {
    found = Some(@fs.read_file(path))
    true
  } catch {
    _ => false
  }
  if ok {
    found
  } else {
    None
  }
}

///|
/// FR-17: per-frame resume plan - true when the output frame exists and is
/// intact for the expected output size, false when it must be rendered.
fn resume_plan(
  out_dir : String,
  names : Array[String],
  expect_w : Int32,
  expect_h : Int32,
) -> Array[Bool] {
  let plan : Array[Bool] = []
  for name in names {
    match read_output_bytes(out_dir + "/" + name) {
      Some(data) => plan.push(ppm_plausible(data, expect_w, expect_h))
      None => plan.push(false)
    }
  }
  plan
}

///|
fn parse_int(s : String) -> Int32 raise {
  let n = s.length()
  if n == 0 {
    raise Failure::Failure("invalid integer: " + s)
  }
  let mut i = 0
  let mut sign = 1
  if s.unsafe_get(0).to_int() == 45 {
    sign = -1
    i = 1
  }
  if i >= n {
    raise Failure::Failure("invalid integer: " + s)
  }
  let mut value = 0
  while i < n {
    let c = s.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      raise Failure::Failure("invalid integer: " + s)
    }
    value = value * 10 + (c - 48)
    i = i + 1
  }
  value * sign
}

///|
fn parse_double(s : String) -> Double raise {
  let n = s.length()
  if n == 0 {
    raise Failure::Failure("invalid number: " + s)
  }
  let mut i = 0
  let mut sign = 1.0
  if s.unsafe_get(0).to_int() == 45 {
    sign = -1.0
    i = 1
  }
  // Collect all digits into one integer and divide once, so values like
  // 0.3 round to the nearest double instead of accumulating 0.1 steps.
  let mut digits = 0.0
  let mut count = 0
  let mut frac_len = 0
  let mut fractional = false
  while i < n {
    let c = s.unsafe_get(i).to_int()
    if c == 46 {
      fractional = true
    } else if c >= 48 && c <= 57 {
      digits = digits * 10.0 + (c - 48).to_double()
      if fractional {
        frac_len = frac_len + 1
      }
      count = count + 1
    } else {
      raise Failure::Failure("invalid number: " + s)
    }
    i = i + 1
  }
  if count == 0 {
    raise Failure::Failure("invalid number: " + s)
  }
  let mut divisor = 1.0
  for _ in 0..<frac_len {
    divisor = divisor * 10.0
  }
  digits / divisor * sign
}

///|
fn int_flag(
  args : Array[String],
  name : String,
  fallback : Int32,
) -> Int32 raise {
  match flag_value(args, name) {
    Some(v) => parse_int(v)
    None => fallback
  }
}

///|
fn required_flag(args : Array[String], name : String) -> String raise {
  match flag_value(args, name) {
    Some(v) => v
    None => raise Failure::Failure(name + " is required")
  }
}

///|
fn byte_is_space(b : Byte) -> Bool {
  let v = b.to_int()
  v == 32 || v == 9 || v == 13 || v == 10
}

///|
/// Parses "key = value" lines ('#' comments, blank lines ignored). Works on
/// raw bytes so UTF-8 paths/values round-trip through decode_lossy.
fn parse_config_bytes(data : Bytes) -> Array[(String, String)] raise {
  let pairs : Array[(String, String)] = []
  let n = data.length()
  let mut line_start = 0
  let mut i = 0
  while i <= n {
    if i == n || data[i].to_int() == 10 {
      let mut stop = i
      while stop > line_start && data[stop - 1].to_int() == 13 {
        stop = stop - 1
      }
      let mut eff = stop
      for k in line_start..<stop {
        if data[k].to_int() == 35 {
          eff = k
          break
        }
      }
      let mut s = line_start
      let mut e = eff
      while s < e && byte_is_space(data[s]) {
        s = s + 1
      }
      while e > s && byte_is_space(data[e - 1]) {
        e = e - 1
      }
      if s < e {
        let mut eq = -1
        for k in s..<e {
          if data[k].to_int() == 61 {
            eq = k
            break
          }
        }
        if eq < 0 {
          let text = @utf8.decode_lossy(data[s:e])
          raise Failure::Failure(
            "invalid config line (expected key = value): \{text}",
          )
        }
        let ks = s
        let mut ke = eq
        while ks < ke && byte_is_space(data[ke - 1]) {
          ke = ke - 1
        }
        let mut vs = eq + 1
        let mut ve = e
        while vs < ve && byte_is_space(data[vs]) {
          vs = vs + 1
        }
        while ve > vs && byte_is_space(data[ve - 1]) {
          ve = ve - 1
        }
        let key = @utf8.decode_lossy(data[ks:ke])
        let value = @utf8.decode_lossy(data[vs:ve])
        pairs.push((key, value))
      }
      line_start = i + 1
    }
    i = i + 1
  }
  pairs
}

///|
fn parse_model_name(name : String) -> String raise {
  if name == "default" || name == "fast" {
    name
  } else {
    raise Failure::Failure("unknown model: \{name} (available: default, fast)")
  }
}

///|
fn parse_engine_name(name : String) -> String raise {
  if name == "auto" || name == "cuda" || name == "webgpu" || name == "cpu" {
    name
  } else {
    raise Failure::Failure(
      "unknown engine: \{name} (available: auto, cuda, webgpu, cpu)",
    )
  }
}

///|
/// Parses --roi / config "roi" values (FR-14): "x,y,w,h" in source pixels,
/// or "off" to disable. Blank segments and bad counts are rejected.
fn parse_roi(s : String) -> (Int32, Int32, Int32, Int32)? raise {
  if s == "off" {
    return None
  }
  let bytes = ascii_bytes(s)
  let n = bytes.length()
  let segs : Array[String] = []
  let mut start = 0
  let mut i = 0
  while i <= n {
    if i == n || bytes[i].to_int() == 44 {
      let mut st = start
      let mut e = i
      while st < e && bytes[st].to_int() == 32 {
        st = st + 1
      }
      while e > st && bytes[e - 1].to_int() == 32 {
        e = e - 1
      }
      if e <= st {
        raise Failure::Failure("roi must be x,y,w,h (source pixels) or off")
      }
      segs.push(@utf8.decode_lossy(bytes[st:e]))
      start = i + 1
    }
    i = i + 1
  }
  if segs.length() != 4 {
    raise Failure::Failure("roi must be x,y,w,h (source pixels) or off")
  }
  let x = parse_int(segs[0])
  let y = parse_int(segs[1])
  let w = parse_int(segs[2])
  let h = parse_int(segs[3])
  if x < 0 || y < 0 || w <= 0 || h <= 0 {
    raise Failure::Failure("roi must be x,y,w,h with x,y >= 0 and w,h > 0")
  }
  Some((x, y, w, h))
}

/// Effective pipeline configuration (FR-12). Priority: explicit CLI flag >
/// anti-flicker off zeroing (FR-16) > --config file entry > quality preset
/// (FR-15) > builtin default.
pub struct PipelineConfig {
  model : String
  engine : String
  scale : Int32
  sharpen : Double
  temporal : Double
  antiflicker : String
  window : Int32
  tile : Int32
  batch : Int32
  roi : (Int32, Int32, Int32, Int32)?
  quality : String
  // FR-05: video input range selectors (-1 = not set)
  start_seconds : Double
  end_seconds : Double
  start_frame : Int32
  end_frame : Int32
  // FR-04: audio track selection ("all" | "none" | "0,1,2")
  audio_track : String
}

///|
/// Parses --quality / config "quality" values (FR-15).
fn parse_quality_name(name : String) -> String raise {
  if name == "speed" || name == "balanced" || name == "quality" {
    name
  } else {
    raise Failure::Failure(
      "unknown quality preset: \{name} (available: speed, balanced, quality)",
    )
  }
}

///|
/// Parses --anti-flicker / config "antiflicker" values (FR-16). "off" forces
/// temporal=0 unless --temporal is given explicitly; "on" keeps whatever the
/// config/preset/flag layers provide.
fn parse_antiflicker(name : String) -> String raise {
  if name == "on" || name == "true" {
    "on"
  } else if name == "off" || name == "false" {
    "off"
  } else {
    raise Failure::Failure(
      "unknown anti-flicker value: \{name} (available: on, off)",
    )
  }
}

///|
/// FR-15 quality preset template: (model, sharpen, temporal, window).
/// balanced keeps the historical per-path temporal default so the default
/// behaviour is unchanged. `main.exe quality` prints the human summary.
fn quality_preset(
  name : String,
  default_temporal : Double,
) -> (String, Double, Double, Int32) raise {
  match name {
    "speed" => ("fast", 0.0, 0.0, 1)
    "balanced" => ("default", 0.6, default_temporal, 3)
    "quality" => ("default", 0.8, 0.35, 5)
    other =>
      raise Failure::Failure(
        "unknown quality preset: \{other} (available: speed, balanced, quality)",
      )
  }
}

///|
/// NFR-07: optional memory ceiling. Estimates the per-frame working set
/// (input + output + causal history slots at 4 bytes/pixel) from the output
/// resolution and rejects the run *before* allocating when the estimate
/// exceeds `--memory-limit-mb`, instead of dying from an OOM later.
fn enforce_memory_limit(
  args : Array[String],
  out_w : Int32,
  out_h : Int32,
  window : Int32,
) -> Unit raise {
  match flag_value(args, "--memory-limit-mb") {
    Some(v) => {
      let limit_mb = parse_int(v)
      if limit_mb <= 0 {
        raise Failure::Failure("--memory-limit-mb must be a positive integer (MB)")
      }
      let px = out_w.to_uint64() * out_h.to_uint64()
      let slots = 2UL + window.to_uint64()
      let est_mb = px * 4UL * slots / 1048576UL
      if est_mb > limit_mb.to_uint64() {
        raise Failure::Failure(
          "estimated frame working set \{est_mb} MB exceeds --memory-limit-mb \{limit_mb} MB; reduce --scale, use --tile, or raise the limit",
        )
      }
    }
    None => ()
  }
}

///|
fn resolve_config(
  args : Array[String],
  default_temporal : Double,
) -> PipelineConfig raise {
  // FR-15: quality preset layer sits between the builtin defaults and the
  // explicit overrides. Priority: explicit CLI flag > --config entry >
  // quality preset template (default: balanced = historical defaults).
  let mut quality = "balanced"
  let mut antiflicker = "on"
  let mut engine = "auto"
  let mut scale = 2
  let mut tile = 0
  let mut batch = 1
  let mut roi : (Int32, Int32, Int32, Int32)? = None
  let mut cfg_model : String? = None
  let mut cfg_sharpen : Double? = None
  let mut cfg_temporal : Double? = None
  let mut cfg_window : Int32? = None
  match flag_value(args, "--config") {
    Some(path) => {
      let data = @fs.read_file(path)
      for pair in load_config_pairs(path, data) {
        let (key, value) = pair
        match key {
          // NFR-09: optional format version anchor; legacy files without it
          // keep loading, unknown versions are rejected explicitly.
          "version" => {
            let v = parse_int(value)
            if v != 1 {
              raise Failure::Failure(
                "unsupported config version: \{v} (supported: 1)",
              )
            }
          }
          "quality" => quality = parse_quality_name(value)
          "model" => cfg_model = Some(parse_model_name(value))
          "engine" => engine = parse_engine_name(value)
          "scale" => scale = parse_int(value)
          "sharpen" => cfg_sharpen = Some(parse_double(value))
          "temporal" => cfg_temporal = Some(parse_double(value))
          "antiflicker" => antiflicker = parse_antiflicker(value)
          "window" => cfg_window = Some(parse_int(value))
          "tile" => tile = parse_int(value)
          "batch" => batch = parse_int(value)
          "roi" => roi = parse_roi(value)
          other => raise Failure::Failure("unknown config key: \{other}")
        }
      }
    }
    None => ()
  }
  match flag_value(args, "--quality") {
    Some(v) => quality = parse_quality_name(v)
    None => ()
  }
  match flag_value(args, "--anti-flicker") {
    Some(v) => antiflicker = parse_antiflicker(v)
    None => ()
  }
  let (pm, ps, pt, pw) = quality_preset(quality, default_temporal)
  let mut model = pm
  let mut sharpen = ps
  let mut temporal = pt
  let mut window = pw
  let mut sharpen_set = false
  let mut temporal_set = false
  let mut cli_temporal_set = false
  match cfg_model {
    Some(m) => model = m
    None => ()
  }
  match cfg_sharpen {
    Some(v) => {
      sharpen = v
      sharpen_set = true
    }
    None => ()
  }
  match cfg_temporal {
    Some(v) => {
      temporal = v
      temporal_set = true
    }
    None => ()
  }
  match cfg_window {
    Some(v) => window = v
    None => ()
  }
  match flag_value(args, "--model") {
    Some(v) => model = parse_model_name(v)
    None => ()
  }
  match flag_value(args, "--engine") {
    Some(v) => engine = parse_engine_name(v)
    None => ()
  }
  match flag_value(args, "--scale") {
    Some(v) => scale = parse_int(v)
    None => ()
  }
  match flag_value(args, "--sharpen") {
    Some(v) => {
      sharpen = parse_double(v)
      sharpen_set = true
    }
    None => ()
  }
  match flag_value(args, "--temporal") {
    Some(v) => {
      temporal = parse_double(v)
      temporal_set = true
      cli_temporal_set = true
    }
    None => ()
  }
  match flag_value(args, "--window") {
    Some(v) => window = parse_int(v)
    None => ()
  }
  match flag_value(args, "--tile") {
    Some(v) => tile = parse_int(v)
    None => ()
  }
  match flag_value(args, "--batch") {
    Some(v) => batch = parse_int(v)
    None => ()
  }
  match flag_value(args, "--roi") {
    Some(v) => roi = parse_roi(v)
    None => ()
  }
  if model == "fast" {
    if !sharpen_set {
      sharpen = 0.0
    }
    if !temporal_set {
      temporal = 0.0
    }
  }
  // FR-16: anti-flicker off is a hard temporal switch - it zeroes the
  // config/preset temporal but explicit --temporal still wins
  // (cli_temporal_set; config entries are overridden by the switch).
  if antiflicker == "off" {
    if !cli_temporal_set {
      temporal = 0.0
    }
  }
  // FR-04: --audio-track selects which input video audio tracks to keep when
  // the output is also a video container. "all" (default) keeps every track
  // the encoder accepts; "none" drops audio entirely; numeric indices like
  // "0" or "0,2" pick specific tracks.
  let mut audio_track = "all"
  match flag_value(args, "--audio-track") {
    Some(v) => {
      if v != "all" && v != "none" {
        // Validate comma-separated integer indices.
        for part in v.split(",").to_array() {
          let p = part.trim().to_owned()
          ignore(parse_int(p))
        }
      }
      audio_track = v
    }
    None => ()
  }
  // FR-05: time/frame range selectors for video input. The pair (start, end)
  // or (start_frame, end_frame) — whichever is given — is forwarded to the
  // ffmpeg decoder as -ss/-to or -vf select=... respectively.
  let start_seconds = match flag_value(args, "--start") {
    Some(v) => parse_double(v)
    None => -1.0
  }
  let end_seconds = match flag_value(args, "--end") {
    Some(v) => parse_double(v)
    None => 0.0
  }
  let start_frame = match flag_value(args, "--start-frame") {
    Some(v) => parse_int(v)
    None => -1
  }
  let end_frame = match flag_value(args, "--end-frame") {
    Some(v) => parse_int(v)
    None => -1
  }
  // FR-25: batching is off (1) by default; 2..8 frames per inference call.
  if batch < 1 || batch > 8 {
    raise Failure::Failure(
      "batch must be within 1..8 (1 disables batching)",
    )
  }
  {
    model, engine, scale, sharpen, temporal, antiflicker, window, tile, batch, roi, quality,
    start_seconds, end_seconds, start_frame, end_frame, audio_track,
  }
}

///|
fn PipelineConfig::summary(self : PipelineConfig) -> String {
  let roi_txt = match self.roi {
    Some((rx, ry, rw, rh)) => "roi=\{rx},\{ry},\{rw},\{rh}"
    None => "roi=off"
  }
  "config  : quality=\{self.quality} model=\{self.model} scale=\{self.scale} sharpen=\{self.sharpen} temporal=\{self.temporal} antiflicker=\{self.antiflicker} window=\{self.window} tile=\{self.tile} batch=\{self.batch} \{roi_txt}"
}

///|
fn ascii_bytes(text : String) -> Bytes {
  let arr : Array[Byte] = []
  for i in 0..<text.length() {
    arr.push((text.unsafe_get(i).to_int() & 0xFF).to_byte())
  }
  Bytes::from_array(arr)
}

///|
fn save_config_file(cfg : PipelineConfig, path : String) -> Unit raise {
  @fs.write_bytes_to_file(path, ascii_bytes(config_file_text(cfg, path)))
  log_info("config-out: \{path}")
}

///|
enum Processor {
  Cuda(@cuda.CudaUpscaler)
  WebGpu(@gpu.GpuUpscaler)
  Cpu(@core.CpuUpscaler)
}

///|
fn Processor::process(
  self : Processor,
  image : @core.Image,
  options : @gpu.UpscaleOptions,
) -> @core.Image raise {
  match self {
    Cuda(upscaler) =>
      upscaler.process(
        image,
        options.scale,
        options.sharpen,
        options.temporal,
        options.window,
        options.tile,
        options.roi,
      )
    WebGpu(upscaler) => upscaler.process(image, options)
    Cpu(upscaler) =>
      upscaler.process(
        image,
        options.scale,
        options.sharpen,
        options.temporal,
        options.window,
        options.tile,
        options.roi,
      )
  }
}

///|
fn Processor::reset_temporal(self : Processor) -> Unit {
  match self {
    Cuda(upscaler) => upscaler.reset_temporal()
    WebGpu(upscaler) => upscaler.reset_temporal()
    Cpu(upscaler) => upscaler.reset_temporal()
  }
}

///|
fn Processor::release(self : Processor) -> Unit {
  match self {
    Cuda(upscaler) => upscaler.release()
    WebGpu(upscaler) => upscaler.release()
    Cpu(upscaler) => upscaler.release()
  }
}

///|
/// FR-24: backend selection with explicit fallback. The requested engine is
/// tried first; when a backend is unavailable the next one in the chain
/// (cuda -> webgpu -> cpu) takes over and every skipped step is logged with
/// a "fallback:" line so the behavior stays predictable. cpu never fails.
fn create_processor(engine : String) -> Processor raise {
  if engine == "cuda" || engine == "auto" {
    if @cuda.CudaUpscaler::available() {
      let upscaler = @cuda.CudaUpscaler::create()
      log_info("device  : " + upscaler.describe())
      return Cuda(upscaler)
    }
    log_warn(
      "fallback: cuda unavailable (\{@cuda.CudaUpscaler::last_error()}), falling back to webgpu",
    )
  }
  if engine == "webgpu" || engine == "auto" {
    let webgpu : Processor? = try {
      let ctx = @gpu.GpuContext::create()
      let upscaler = @gpu.GpuUpscaler::create(ctx)
      log_info("device  : " + ctx.describe())
      Some(WebGpu(upscaler))
    } catch {
      e => {
        log_warn("fallback: webgpu unavailable (\{e}), falling back to cpu")
        None
      }
    }
    match webgpu {
      Some(p) => return p
      None => ()
    }
  }
  let upscaler = @core.CpuUpscaler::create()
  log_info("device  : " + upscaler.describe())
  Cpu(upscaler)
}

///|
/// FR-25: per-frame fallback used when batching is off or unavailable.
fn Processor::process_all(
  self : Processor,
  frames : Array[@core.Image],
  options : @gpu.UpscaleOptions,
) -> Array[@core.Image] raise {
  let results : Array[@core.Image] = []
  for i in 0..<frames.length() {
    results.push(self.process(frames[i], options))
  }
  results
}

///|
/// FR-25: batched multi-frame inference. Falls back to per-frame processing
/// whenever batching cannot preserve semantics (batch off, single frame,
/// unsupported engine, tile/roi active, batch entry missing), so enabling
/// the option never changes the output.
fn Processor::process_frames(
  self : Processor,
  frames : Array[@core.Image],
  options : @gpu.UpscaleOptions,
  batch : Int32,
) -> Array[@core.Image] raise {
  if batch <= 1 || frames.length() <= 1 {
    return self.process_all(frames, options)
  }
  match self {
    Cuda(upscaler) => {
      let roi_free = match options.roi {
        None => true
        Some(_) => false
      }
      if upscaler.batch_available() && options.tile == 0 && roi_free {
        upscaler.process_batch(
          frames,
          options.scale,
          options.sharpen,
          options.temporal,
          options.window,
        )
      } else {
        self.process_all(frames, options)
      }
    }
    _ => self.process_all(frames, options)
  }
}

///|
/// FR-25: one-line batch status for the run log ("batch   : ...").
fn Processor::batch_status(
  self : Processor,
  options : @gpu.UpscaleOptions,
  batch : Int32,
) -> String {
  if batch <= 1 {
    return "off"
  }
  match self {
    Cuda(upscaler) => {
      let roi_free = match options.roi {
        None => true
        Some(_) => false
      }
      if !upscaler.batch_available() {
        "unavailable (libvsr_cuda.so has no batch entry)"
      } else if options.tile != 0 {
        "disabled (tile active)"
      } else if !roi_free {
        "disabled (roi active)"
      } else {
        "\{batch} frames per inference"
      }
    }
    _ => "disabled (engine does not support batching)"
  }
}

///|
/// FR-15: print the quality preset templates with their rationale. The
/// balanced row shows the sequence-mode temporal default (single-frame and
/// bench paths keep temporal=0.0 unless a preset overrides it).
fn run_quality() -> Unit {
  println("quality presets (FR-15) - apply with --quality <name> on upscale/bench;")
  println("explicit --model/--sharpen/--temporal/--window flags and config entries")
  println("override any preset value. scale/tile/roi/engine stay user-controlled.")
  println("")
  println("speed    : model=fast    sharpen=0.0 temporal=0.0  window=1")
  println("           speed first - pure Lanczos3 resample, no sharpening, no")
  println("           temporal fusion; fastest, best for batch transcodes.")
  println("balanced : model=default sharpen=0.6 temporal=0.2  window=3")
  println("           balanced - moderate edge sharpening + 3-frame temporal")
  println("           fusion; the default preset for general use (single-frame")
  println("           and bench paths keep temporal=0.0).")
  println("quality  : model=default sharpen=0.8 temporal=0.35 window=5")
  println("           quality first - stronger sharpening + 5-frame temporal")
  println("           fusion for flicker/noise suppression; archival-grade.")
  println("")
  println("anti-flicker (FR-16): --anti-flicker off forces temporal=0 unless")
  println("--temporal is explicit; on (default) keeps preset/config/flag values.")
  println("Only frame sequences have history, so the switch matters there.")
}

///|
/// FR-24: reports the status of every backend (cuda / webgpu / cpu);
/// unavailable backends are reported in place instead of aborting the probe.
fn run_probe() -> Unit raise {
  if @cuda.CudaUpscaler::available() {
    let cuda = @cuda.CudaUpscaler::create()
    println("cuda    : " + cuda.describe() + "  [available]")
  } else {
    println("cuda    : unavailable (" + @cuda.CudaUpscaler::last_error() + ")")
  }
  let webgpu : String = try {
    let ctx = @gpu.GpuContext::create()
    let text = ctx.describe() + "  [available]"
    ctx.release()
    text
  } catch {
    e => "unavailable (\{e})"
  }
  println("webgpu  : " + webgpu)
  println(
    "cpu     : " + @core.CpuUpscaler::create().describe() + "  [available]",
  )
}

///|
fn zero_pad(value : Int32, width : Int32) -> String {
  let text = value.to_string()
  let mut out = ""
  let mut i = text.length()
  while i < width {
    out = out + "0"
    i = i + 1
  }
  out + text
}

///|
fn save_config_if_requested(cfg : PipelineConfig, args : Array[String]) -> Unit raise {
  match flag_value(args, "--config-out") {
    Some(path) => save_config_file(cfg, path)
    None => ()
  }
}

///|
fn run_upscale_raw(args : Array[String]) -> Unit raise {
  if has_flag(args, "--skip-errors") {
    raise Failure::Failure(
      "--skip-errors is only supported with --in-dir (NFR-11); raw inputs are not frame-isolated",
    )
  }
  let input = required_flag(args, "--in-raw")
  // FR-30: --out with a recognised video container extension encodes the
  // sequence into a video (mutually exclusive with --out-dir frame output).
  let video_out = match flag_value(args, "--out") {
    Some(v) if @codec.is_video_output(v) => Some(v)
    Some(v) =>
      raise Failure::Failure(
        "sequence --out expects a video container path (.mp4/.mkv/.mov/.avi/.webm, FR-30), got \{v}; use --out-dir for frame output",
      )
    None => None
  }
  let output_dir = match video_out {
    Some(_) => ""
    None => required_flag(args, "--out-dir")
  }
  let raw_name = required_flag(args, "--raw-format")
  let raw = @core.RawFormat::from_name(raw_name)
  let width = int_flag(args, "--width", 0)
  let height = int_flag(args, "--height", 0)
  if width <= 0 || height <= 0 {
    raise Failure::Failure("--width and --height are required for raw input")
  }
  let limit = int_flag(args, "--limit", 0)
  let matrix_name = match flag_value(args, "--color-matrix") {
    Some(v) => v
    None => "bt601"
  }
  let range_name = match flag_value(args, "--color-range") {
    Some(v) => v
    None => "limited"
  }
  let matrix = @core.ColorMatrix::from_name(matrix_name)
  let range = @core.ColorRange::from_name(range_name)
  let cfg = resolve_config(args, 0.0)
  enforce_memory_limit(args, width * cfg.scale, height * cfg.scale, cfg.window)
  let quiet = has_flag(args, "--quiet") || !info_enabled()
  let data = @fs.read_file(input)
  let total = @core.raw_frame_count(raw, data, width, height)
  let frame_size = raw.frame_size(width, height)
  let count = if limit > 0 && limit < total { limit } else { total }
  log_info(
    "input   : \{input} (\{total} raw frames, \{width}x\{height}, scale x\{cfg.scale})",
  )
  log_info("raw     : \{raw_name} / matrix=\{matrix_name} / range=\{range_name}")
  log_info(cfg.summary())
  if video_out is None {
    if !@fs.path_exists(output_dir) {
      @fs.create_dir(output_dir)
    }
  }
  let processor = create_processor(cfg.engine)
  save_config_if_requested(cfg, args)
  let options = @gpu.UpscaleOptions::new(
    scale=cfg.scale,
    sharpen=cfg.sharpen,
    temporal=cfg.temporal,
    window=cfg.window,
    tile=cfg.tile,
    roi=cfg.roi,
  )
  log_info("batch   : " + processor.batch_status(options, cfg.batch))
  // FR-17 checkpoint resume for raw sequences (expected output size is known
  // from --width/--height x scale; output names are out_XXXXXX.ppm).
  let resume_on = match video_out {
    Some(_) =>
      if has_flag(args, "--resume") {
        raise Failure::Failure(
          "--resume is not supported with video output (FR-30); use --out-dir frame output for resumable runs",
        )
      } else {
        false
      }
    None => has_flag(args, "--resume")
  }
  let raw_names : Array[String] = []
  for i in 0..<count {
    raw_names.push("out_" + zero_pad(i, 6) + ".ppm")
  }
  let plan = resume_plan(
    output_dir,
    raw_names,
    width * cfg.scale,
    height * cfg.scale,
  )
  let mut planned_skip = 0
  for ok in plan {
    if ok {
      planned_skip = planned_skip + 1
    }
  }
  if resume_on {
    if count > 0 && planned_skip == count {
      println("resume  : all \{count} frames already done, nothing to do")
    } else if planned_skip > 0 {
      let mut k = 0
      while k < count && plan[k] {
        k = k + 1
      }
      println(
        "resume  : \{planned_skip}/\{count} frames already done, continuing from frame \{k + 1}",
      )
    }
  }
  let need_warmup = resume_on && cfg.temporal > 0.0 && planned_skip > 0
  let codec_flag = match flag_value(args, "--codec") {
    Some(v) => v
    None => "h264"
  }
  let video_fps = int_flag(args, "--fps", 24)
  // FR-31: rate control (crf/bitrate, mutually exclusive) + pixel format
  let quality = match video_out {
    Some(_) =>
      @codec.VideoQuality::from_flags(
        flag_value(args, "--crf"),
        flag_value(args, "--bitrate"),
        flag_value(args, "--pix-fmt"),
      )
    None =>
      if (flag_value(args, "--crf") is Some(_)) ||
        (flag_value(args, "--bitrate") is Some(_)) ||
        (flag_value(args, "--pix-fmt") is Some(_)) {
        raise Failure::Failure(
          "--crf/--bitrate/--pix-fmt apply to video output (--out .mp4/.mkv/.mov/.avi/.webm); use --out-dir for frame output",
        )
      } else {
        @codec.VideoQuality::default_quality()
      }
  }
  // FR-32: optional audio track muxed into the video output; verified to
  // exist up front (any ffmpeg-readable audio format, re-encoded to AAC).
  let audio_path = match video_out {
    Some(_) =>
      match flag_value(args, "--audio") {
        Some(v) => {
          if !@fs.path_exists(v) {
            raise Failure::Failure("audio file not found: \{v}")
          }
          v
        }
        None => ""
      }
    None =>
      if flag_value(args, "--audio") is Some(_) {
        raise Failure::Failure(
          "--audio applies to video output (--out .mp4/.mkv/.mov/.avi/.webm); use --out-dir for frame output",
        )
      } else {
        ""
      }
  }
  let mut encoder : @codec.FfmpegEncoder? = None
  // FR-33: quality report bookkeeping
  let report_path = match flag_value(args, "--report") {
    Some(v) => v
    None => ""
  }
  let ref_dir_opt = match flag_value(args, "--ref-dir") {
    Some(rd) => {
      if report_path == "" {
        raise Failure::Failure("--ref-dir requires --report (FR-33)")
      }
      if !@fs.path_exists(rd) {
        raise Failure::Failure("reference directory not found: \{rd}")
      }
      Some(rd)
    }
    None => None
  }
  // FR-41: VMAF bookkeeping (requires --report + --ref-dir)
  let vmaf_run = resolve_vmaf_run(args, report_path, ref_dir_opt)
  // FR-42: no-reference hints (requires --report)
  let quality_hints = resolve_quality_hints(args, report_path)
  let hint_collector = HintCollector::create()
  let collector = MetricsCollector::create()
  let mut total_ms_acc = 0UL
  let mut min_ms = 0UL
  let mut max_ms = 0UL
  let started = @env.now()
  let mut done = 0
  let mut skipped = 0
  let mut warmed = false
  let mut idx = 0
  while idx < count {
    if resume_on && plan[idx] {
      skipped = skipped + 1
      if !quiet {
        log_info(
          "frame \{idx + 1}/\{count} (\{progress_percent(idx + 1, count).to_int()}%) | skipped (already done)",
        )
      }
      idx = idx + 1
      continue
    }
    if !warmed && need_warmup && idx > 0 {
      // Raw paths rebuild the causal history the same way as --in-dir: replay
      // every previous frame so the history matches an uninterrupted run.
      for widx in 0..<idx {
        let img = @core.decode_raw_frame(
          raw,
          data,
          widx * frame_size,
          width,
          height,
          matrix,
          range,
        )
        ignore(processor.process(img, options))
      }
      warmed = true
    }
    // FR-25: collect the next group of consecutive pending frames for one
    // batched inference call (batch=1 keeps the per-frame path).
    let group : Array[Int32] = []
    let mut g = idx
    while g < count && group.length() < cfg.batch {
      if !(resume_on && plan[g]) {
        group.push(g)
      }
      g = g + 1
    }
    let group_started = @env.now()
    let inputs : Array[@core.Image] = []
    for gi in 0..<group.length() {
      inputs.push(
        @core.decode_raw_frame(
          raw,
          data,
          group[gi] * frame_size,
          width,
          height,
          matrix,
          range,
        ),
      )
    }
    let outputs = processor.process_frames(inputs, options, cfg.batch)
    // FR-42: accumulate no-reference hints from every produced frame
    if quality_hints {
      for oi in 0..<group.length() {
        hint_collector.add(outputs[oi])
      }
    }
    // FR-30: video output streams frames into ffmpeg; frame output keeps PPM
    match video_out {
      Some(v) =>
        for oi in 0..<group.length() {
          match encoder {
            Some(e) => e.write_frame(outputs[oi])
            None => {
              let e = @codec.FfmpegEncoder::start(
                v,
                @codec.Codec::parse(codec_flag),
                video_fps.to_string(),
                outputs[oi].width,
                outputs[oi].height,
                quality,
                audio=audio_path,
              )
              e.write_frame(outputs[oi])
              encoder = Some(e)
            }
          }
        }
      None =>
        for oi in 0..<group.length() {
          let result = outputs[oi]
          let ppm = @core.encode_ppm(result)
          @fs.write_bytes_to_file(
            output_dir + "/out_" + zero_pad(group[oi], 6) + ".ppm",
            Bytes::from_array(ppm[:]),
          )
        }
    }
    // FR-33: compute PSNR against the reference frames when provided
    match ref_dir_opt {
      Some(rd) =>
        for oi in 0..<group.length() {
          let rname = "out_" + zero_pad(group[oi], 6) + ".ppm"
          let ref_img = @core.parse_ppm(@fs.read_file(rd + "/" + rname))
          collector.compare(outputs[oi], ref_img, rname)
          // FR-41: feed the same pair to the VMAF backend
          match vmaf_run {
            Some(vr) => vr.record(outputs[oi], ref_img)
            None => ()
          }
        }
      None => ()
    }
    let frame_ms = @env.now() - group_started
    let per_frame_ms = frame_ms / group.length().to_uint64()
    done = done + group.length()
    total_ms_acc = total_ms_acc + frame_ms
    if done == group.length() || per_frame_ms < min_ms {
      min_ms = per_frame_ms
    }
    if per_frame_ms > max_ms {
      max_ms = per_frame_ms
    }
    let sink_txt = match video_out {
      Some(v) => v
      None => "ppm"
    }
    if !quiet {
      let elapsed = @env.now() - started
      let avg_ms = if done > 0 { elapsed / done.to_uint64() } else { 0UL }
      let eta_ms = if done > 0 && done < count {
        (count - done).to_uint64() * avg_ms
      } else {
        0UL
      }
      log_progress("raw", done, count, frame_ms, avg_ms, eta_ms, "raw -> " + sink_txt)
    }
    idx = g
  }
  let elapsed = @env.now() - started
  match (video_out, encoder) {
    (Some(v), Some(e)) => {
      let frames_done = e.finish()
      let codec_label = @codec.Codec::parse(codec_flag).label()
      log_info(
        "output  : \{v} (\{codec_label}, \{video_fps} fps, \{frames_done} frames, \{e.quality.describe()}, \{e.audio_describe()})",
      )
    }
    _ => ()
  }
  let skip_txt = if skipped > 0 {
    " | \{skipped} skipped"
  } else {
    ""
  }
  let out_txt = match video_out {
    Some(v) => v
    None => output_dir
  }
  log_info(
    "summary : \{count} frames | total \{elapsed} ms | out \{out_txt}\{skip_txt}",
  )
  // FR-33: quality report (JSON/CSV)
  if report_path != "" {
    // FR-41: score the recorded frame pairs and fold VMAF into the report
    let vmaf_score = match vmaf_run {
      Some(vr) => vr.finish(width * cfg.scale, height * cfg.scale, video_fps)
      None => None
    }
    let vmaf_backend = match vmaf_run {
      Some(vr) => vr.backend
      None => "off"
    }
    let vmaf_model = match vmaf_run {
      Some(vr) => vr.model
      None => ""
    }
    let timing = ReportTiming::{
      total_ms: total_ms_acc,
      frames: done,
      avg_ms: if done > 0 { total_ms_acc / done.to_uint64() } else { 0UL },
      min_ms,
      max_ms,
      fps: if elapsed > 0UL {
        done.to_double() * 1000.0 / elapsed.to_double()
      } else {
        0.0
      },
    }
    let metrics = match collector.metrics() {
      Some(m) =>
        Some(ReportMetrics::{
          psnr_avg: m.psnr_avg,
          psnr_min: m.psnr_min,
          psnr_max: m.psnr_max,
          ssim_avg: m.ssim_avg,
          ssim_min: m.ssim_min,
          ssim_max: m.ssim_max,
          frames_compared: m.frames_compared,
          vmaf: match vmaf_score {
            Some(v) =>
              Some(ReportVmaf::{
                avg: v.avg,
                min: v.min,
                max: v.max,
                frames: v.frames,
              })
            None => None
          },
        })
      None => None
    }
    let report = QualityReport::{
      cfg,
      codec: @codec.Codec::parse(codec_flag).label(),
      video_fps,
      is_video: true,
      vmaf_backend,
      vmaf_model,
      timing,
      metrics,
      hints: hint_collector.hints(),
    }
    match vmaf_score {
      Some(v) =>
        log_info(
          "vmaf    : \{v.describe()} (backend=\{vmaf_backend} model=\{vmaf_model})",
        )
      None => ()
    }
    match report.hints {
      Some(h) =>
        log_info(
          "hints   : sharpness=\{h.sharpness}, compression_artifacts=\{h.compression_artifacts} (\{h.summary})",
        )
      None => ()
    }
    write_report(report_path, report)
    let vmaf_txt = match vmaf_score {
      Some(v) => " | vmaf \{v.avg} avg"
      None => ""
    }
    let hints_txt = match report.hints {
      Some(h) => " | hints sharpness=\{h.sharpness} artifacts=\{h.compression_artifacts}"
      None => ""
    }
    log_info(
      "report  : \{report_path} (\{collector.describe()}\{vmaf_txt}\{hints_txt})",
    )
  }
  processor.release()
}

///|
fn run_upscale(args : Array[String]) -> Unit raise {
  let input = required_flag(args, "--in")
  let output = required_flag(args, "--out")
  if (flag_value(args, "--report") is Some(_)) ||
    (flag_value(args, "--ref-dir") is Some(_)) ||
    has_flag(args, "--vmaf") ||
    (flag_value(args, "--vmaf-backend") is Some(_)) ||
    (flag_value(args, "--vmaf-model") is Some(_)) ||
    has_flag(args, "--quality-hints") {
    raise Failure::Failure(
      "--report/--ref-dir apply to sequence runs (--in-dir/--in-raw), and --vmaf/--quality-hints need a sequence run too; single-frame --out writes a PPM image",
    )
  }
  if @codec.is_video_output(output) {
    raise Failure::Failure(
      "video output (\{output}) requires a sequence run (--in-dir or --in-raw); single-frame --out writes a PPM image",
    )
  }
  let cfg = resolve_config(args, 0.0)
  let image = @core.parse_ppm(@fs.read_file(input))
  enforce_memory_limit(args, image.width * cfg.scale, image.height * cfg.scale, cfg.window)
  if cfg.window != 1 {
    log_info(
      "temporal: single-frame input has no history, window \{cfg.window} falls back to 1",
    )
  }
  log_info(
    "input   : " +
    input +
    " (" +
    image.width.to_string() +
    "x" +
    image.height.to_string() +
    ")",
  )
  log_info(cfg.summary())
  let processor = create_processor(cfg.engine)
  save_config_if_requested(cfg, args)
  let started = @env.now()
  let result = processor.process(
    image,
    @gpu.UpscaleOptions::new(
      scale=cfg.scale,
      sharpen=cfg.sharpen,
      temporal=cfg.temporal,
      window=cfg.window,
      tile=cfg.tile,
      roi=cfg.roi,
    ),
  )
  let elapsed = @env.now() - started
  let ppm = @core.encode_ppm(result)
  @fs.write_bytes_to_file(output, Bytes::from_array(ppm[:]))
  log_info(
    "output  : " +
    output +
    " (" +
    result.width.to_string() +
    "x" +
    result.height.to_string() +
    ") in " +
    elapsed.to_string() +
    " ms",
  )
  processor.release()
}

///|
fn run_upscale_dir(args : Array[String]) -> Unit raise {
  let input_dir = required_flag(args, "--in-dir")
  // FR-30: --out with a recognised video container extension encodes the
  // sequence into a video (mutually exclusive with --out-dir frame output).
  let video_out = match flag_value(args, "--out") {
    Some(v) if @codec.is_video_output(v) => Some(v)
    Some(v) =>
      raise Failure::Failure(
        "sequence --out expects a video container path (.mp4/.mkv/.mov/.avi/.webm, FR-30), got \{v}; use --out-dir for frame output",
      )
    None => None
  }
  let output_dir = match video_out {
    Some(_) => ""
    None => required_flag(args, "--out-dir")
  }
  let cfg = resolve_config(args, 0.2)
  let files : Array[String] = []
  for name in @fs.read_dir(input_dir) {
    if name.has_suffix(".ppm") {
      files.push(name)
    }
  }
  files.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  log_info("frames  : \{files.length()} PPM files from \{input_dir}")
  let processor = create_processor(cfg.engine)
  save_config_if_requested(cfg, args)
  if video_out is None {
    if !@fs.path_exists(output_dir) {
      @fs.create_dir(output_dir)
    }
  }
  let options = @gpu.UpscaleOptions::new(
    scale=cfg.scale,
    sharpen=cfg.sharpen,
    temporal=cfg.temporal,
    window=cfg.window,
    tile=cfg.tile,
    roi=cfg.roi,
  )
  log_info("batch   : " + processor.batch_status(options, cfg.batch))
  log_info(cfg.summary())
  let quiet = has_flag(args, "--quiet") || !info_enabled()
  let total = files.length()
  // FR-17 checkpoint resume: the expected output size comes from the first
  // input frame (output = whole frame scaled; ROI keeps full-frame output).
  let resume_on = match video_out {
    Some(_) =>
      if has_flag(args, "--resume") {
        raise Failure::Failure(
          "--resume is not supported with video output (FR-30); use --out-dir frame output for resumable runs",
        )
      } else {
        false
      }
    None => has_flag(args, "--resume")
  }
  let mut expect_w = 0
  let mut expect_h = 0
  if total > 0 {
    let first = @core.parse_ppm(@fs.read_file(input_dir + "/" + files[0]))
    expect_w = first.width * cfg.scale
    expect_h = first.height * cfg.scale
  }
  if total > 0 {
    enforce_memory_limit(args, expect_w, expect_h, cfg.window)
  }
  let plan = resume_plan(output_dir, files, expect_w, expect_h)
  let mut planned_skip = 0
  for ok in plan {
    if ok {
      planned_skip = planned_skip + 1
    }
  }
  if resume_on {
    if total > 0 && planned_skip == total {
      println("resume  : all \{total} frames already done, nothing to do")
    } else if planned_skip > 0 {
      let mut k = 0
      while k < total && plan[k] {
        k = k + 1
      }
      println(
        "resume  : \{planned_skip}/\{total} frames already done, continuing from frame \{k + 1}",
      )
    }
  }
  let need_warmup = resume_on && cfg.temporal > 0.0 && planned_skip > 0
  let codec_flag = match flag_value(args, "--codec") {
    Some(v) => v
    None => "h264"
  }
  let video_fps = int_flag(args, "--fps", 24)
  // FR-31: rate control (crf/bitrate, mutually exclusive) + pixel format
  let quality = match video_out {
    Some(_) =>
      @codec.VideoQuality::from_flags(
        flag_value(args, "--crf"),
        flag_value(args, "--bitrate"),
        flag_value(args, "--pix-fmt"),
      )
    None =>
      if (flag_value(args, "--crf") is Some(_)) ||
        (flag_value(args, "--bitrate") is Some(_)) ||
        (flag_value(args, "--pix-fmt") is Some(_)) {
        raise Failure::Failure(
          "--crf/--bitrate/--pix-fmt apply to video output (--out .mp4/.mkv/.mov/.avi/.webm); use --out-dir for frame output",
        )
      } else {
        @codec.VideoQuality::default_quality()
      }
  }
  // FR-32: optional audio track muxed into the video output; verified to
  // exist up front (any ffmpeg-readable audio format, re-encoded to AAC).
  let audio_path = match video_out {
    Some(_) =>
      match flag_value(args, "--audio") {
        Some(v) => {
          if !@fs.path_exists(v) {
            raise Failure::Failure("audio file not found: \{v}")
          }
          v
        }
        None => ""
      }
    None =>
      if flag_value(args, "--audio") is Some(_) {
        raise Failure::Failure(
          "--audio applies to video output (--out .mp4/.mkv/.mov/.avi/.webm); use --out-dir for frame output",
        )
      } else {
        ""
      }
  }
  let mut encoder : @codec.FfmpegEncoder? = None
  // FR-33: quality report bookkeeping
  let report_path = match flag_value(args, "--report") {
    Some(v) => v
    None => ""
  }
  let ref_dir_opt = match flag_value(args, "--ref-dir") {
    Some(rd) => {
      if report_path == "" {
        raise Failure::Failure("--ref-dir requires --report (FR-33)")
      }
      if !@fs.path_exists(rd) {
        raise Failure::Failure("reference directory not found: \{rd}")
      }
      Some(rd)
    }
    None => None
  }
  // FR-41: VMAF bookkeeping (requires --report + --ref-dir)
  let vmaf_run = resolve_vmaf_run(args, report_path, ref_dir_opt)
  // FR-42: no-reference hints (requires --report)
  let quality_hints = resolve_quality_hints(args, report_path)
  let hint_collector = HintCollector::create()
  let collector = MetricsCollector::create()
  let started = @env.now()
  let mut done = 0
  let mut skipped = 0
  let mut failed = 0
  let mut warmed = false
  let mut total_ms : UInt64 = 0UL
  let mut min_ms : UInt64 = 0UL
  let mut max_ms : UInt64 = 0UL
  let skip_errors = has_flag(args, "--skip-errors")
  let mut idx = 0
  while idx < total {
    if resume_on && plan[idx] {
      skipped = skipped + 1
      if !quiet {
        log_info(
          "frame \{idx + 1}/\{total} (\{progress_percent(idx + 1, total).to_int()}%) | skipped (already done)",
        )
      }
      idx = idx + 1
      continue
    }
    if !warmed && need_warmup && idx > 0 {
      // Re-process every previous frame (dropping their output) so the
      // processor's causal history is rebuilt exactly as an uninterrupted
      // run would have it; the resumed output stays pixel-identical.
      for widx in 0..<idx {
        let img = @core.parse_ppm(@fs.read_file(input_dir + "/" + files[widx]))
        ignore(processor.process(img, options))
      }
      warmed = true
    }
    // FR-25: collect the next group of consecutive pending frames so they go
    // through one batched inference call (batch=1 or a fallback engine keeps
    // the per-frame path via process_frames).
    // NFR-11: --skip-errors processes one frame at a time so a decode or
    // inference failure only drops that frame instead of aborting the run.
    let eff_batch = if skip_errors { 1 } else { cfg.batch }
    let group : Array[Int32] = []
    let mut g = idx
    while g < total && group.length() < eff_batch {
      if !(resume_on && plan[g]) {
        group.push(g)
      }
      g = g + 1
    }
    let group_started = @env.now()
    let inputs : Array[@core.Image] = []
    let names : Array[String] = []
    for gi in 0..<group.length() {
      let gname = files[group[gi]]
      let decoded = try {
        Some(@core.parse_ppm(@fs.read_file(input_dir + "/" + gname)))
      } catch {
        e =>
          if skip_errors {
            failed = failed + 1
            log_warn("frame \{group[gi] + 1}/\{total} | skipped: \{e}")
            None
          } else {
            raise e
          }
      }
      match decoded {
        Some(img) => {
          inputs.push(img)
          names.push(gname)
        }
        None => ()
      }
    }
    if inputs.length() == 0 {
      idx = g
      continue
    }
    let mut outputs : Array[@core.Image] = []
    let mut inference_ok = true
    try {
      outputs = processor.process_frames(inputs, options, eff_batch)
    } catch {
      e =>
        if skip_errors {
          failed = failed + 1
          log_warn("frame \{idx + 1}/\{total} | skipped: \{e}")
          inference_ok = false
        } else {
          raise e
        }
    }
    if !inference_ok {
      idx = g
      continue
    }
    for oi in 0..<names.length() {
      let gname = names[oi]
      let result = outputs[oi]
      // FR-42: accumulate no-reference hints from every produced frame
      if quality_hints {
        hint_collector.add(result)
      }
      // FR-30: video output streams into ffmpeg; frame output keeps PPM
      match video_out {
        Some(v) =>
          match encoder {
            Some(e) => e.write_frame(result)
            None => {
              let e = @codec.FfmpegEncoder::start(
                v,
                @codec.Codec::parse(codec_flag),
                video_fps.to_string(),
                result.width,
                result.height,
                quality,
                audio=audio_path,
              )
              e.write_frame(result)
              encoder = Some(e)
            }
          }
        None => {
          let ppm = @core.encode_ppm(result)
          @fs.write_bytes_to_file(
            output_dir + "/" + gname,
            Bytes::from_array(ppm[:]),
          )
        }
      }
      // FR-33: compute PSNR against the reference frames when provided
      match ref_dir_opt {
        Some(rd) => {
          let rname = rd + "/" + gname
          let ref_img = @core.parse_ppm(@fs.read_file(rname))
          collector.compare(result, ref_img, gname)
          // FR-41: feed the same pair to the VMAF backend
          match vmaf_run {
            Some(vr) => vr.record(result, ref_img)
            None => ()
          }
        }
        None => ()
      }
      let frame_ms = @env.now() - group_started
      done = done + 1
      total_ms = total_ms + frame_ms
      if done == 1 || frame_ms < min_ms {
        min_ms = frame_ms
      }
      if frame_ms > max_ms {
        max_ms = frame_ms
      }
      if !quiet {
        let elapsed = @env.now() - started
        let avg_ms = if done > 0 { elapsed / done.to_uint64() } else { 0UL }
        let eta_ms = if done > 0 && done < total {
          (total - done).to_uint64() * avg_ms
        } else {
          0UL
        }
        log_progress("dir", done, total, frame_ms, avg_ms, eta_ms, "")
      }
    }
    idx = g
  }
  let elapsed = @env.now() - started
  let avg_total = if done > 0 { total_ms / done.to_uint64() } else { 0UL }
  let fps = if elapsed > 0UL {
    done.to_double() * 1000.0 / elapsed.to_double()
  } else {
    0.0
  }
  let skip_txt = if skipped > 0 {
    " | \{skipped} skipped"
  } else {
    ""
  }
  let fail_txt = if failed > 0 { " | \{failed} failed" } else { "" }
  log_info(
    "summary : \{done} frames | total \{elapsed} ms | avg \{avg_total} ms | min \{min_ms} ms | max \{max_ms} ms | \{fps.to_int()} fps | scale x\{cfg.scale}\{skip_txt}\{fail_txt}",
  )
  match (video_out, encoder) {
    (Some(v), Some(e)) => {
      let frames_done = e.finish()
      let codec_label = @codec.Codec::parse(codec_flag).label()
      log_info(
        "output  : \{v} (\{codec_label}, \{video_fps} fps, \{frames_done} frames, \{e.quality.describe()}, \{e.audio_describe()})",
      )
    }
    _ => ()
  }
  // FR-33: quality report (JSON/CSV)
  if report_path != "" {
    // FR-41: score the recorded frame pairs and fold VMAF into the report
    let vmaf_score = match vmaf_run {
      Some(vr) => vr.finish(expect_w, expect_h, video_fps)
      None => None
    }
    let vmaf_backend = match vmaf_run {
      Some(vr) => vr.backend
      None => "off"
    }
    let vmaf_model = match vmaf_run {
      Some(vr) => vr.model
      None => ""
    }
    let timing = ReportTiming::{
      total_ms,
      frames: done,
      avg_ms: avg_total,
      min_ms,
      max_ms,
      fps,
    }
    let metrics = match collector.metrics() {
      Some(m) =>
        Some(ReportMetrics::{
          psnr_avg: m.psnr_avg,
          psnr_min: m.psnr_min,
          psnr_max: m.psnr_max,
          ssim_avg: m.ssim_avg,
          ssim_min: m.ssim_min,
          ssim_max: m.ssim_max,
          frames_compared: m.frames_compared,
          vmaf: match vmaf_score {
            Some(v) =>
              Some(ReportVmaf::{
                avg: v.avg,
                min: v.min,
                max: v.max,
                frames: v.frames,
              })
            None => None
          },
        })
      None => None
    }
    let report = QualityReport::{
      cfg,
      codec: @codec.Codec::parse(codec_flag).label(),
      video_fps,
      is_video: video_out is Some(_),
      vmaf_backend,
      vmaf_model,
      timing,
      metrics,
      hints: hint_collector.hints(),
    }
    match vmaf_score {
      Some(v) =>
        log_info(
          "vmaf    : \{v.describe()} (backend=\{vmaf_backend} model=\{vmaf_model})",
        )
      None => ()
    }
    match report.hints {
      Some(h) =>
        log_info(
          "hints   : sharpness=\{h.sharpness}, compression_artifacts=\{h.compression_artifacts} (\{h.summary})",
        )
      None => ()
    }
    write_report(report_path, report)
    let vmaf_txt = match vmaf_score {
      Some(v) => " | vmaf \{v.avg} avg"
      None => ""
    }
    let hints_txt = match report.hints {
      Some(h) => " | hints sharpness=\{h.sharpness} artifacts=\{h.compression_artifacts}"
      None => ""
    }
    log_info(
      "report  : \{report_path} (\{collector.describe()}\{vmaf_txt}\{hints_txt})",
    )
  }
  processor.release()
}

///|
fn synthetic_frame(width : Int32, height : Int32) -> @core.Image {
  let img = @core.Image::blank(width, height)
  for y in 0..<height {
    for x in 0..<width {
      let checker = (x / 8 + y / 8) % 2 == 0
      let r = x * 255 / width
      let g = y * 255 / height
      let b = if checker { 220 } else { 30 }
      img.set_rgb(x, y, r, g, b)
    }
  }
  img
}

///|
fn run_bench(args : Array[String]) -> Unit raise {
  let width = int_flag(args, "--width", 320)
  let height = int_flag(args, "--height", 180)
  let iters = int_flag(args, "--iters", 10)
  let cfg = resolve_config(args, 0.0)
  let processor = create_processor(cfg.engine)
  save_config_if_requested(cfg, args)
  let options = @gpu.UpscaleOptions::new(
    scale=cfg.scale,
    sharpen=cfg.sharpen,
    temporal=cfg.temporal,
    window=cfg.window,
    tile=cfg.tile,
    roi=cfg.roi,
  )
  // FR-25: bench runs the batched path when --batch > 1; the fps figure
  // always reports per-frame throughput (total frames / wall time).
  let frames_per_iter = if cfg.batch > 1 { cfg.batch } else { 1 }
  let frames : Array[@core.Image] = []
  for _ in 0..<frames_per_iter {
    frames.push(synthetic_frame(width, height))
  }
  log_info("batch   : " + processor.batch_status(options, cfg.batch))
  ignore(processor.process_frames(frames, options, cfg.batch))
  processor.reset_temporal()
  let started = @env.now()
  for _ in 0..<iters {
    ignore(processor.process_frames(frames, options, cfg.batch))
  }
  let elapsed = @env.now() - started
  let total_frames = iters * frames_per_iter
  let per_frame = elapsed.to_double() / total_frames.to_double()
  let fps = if per_frame > 0.0 { 1000.0 / per_frame } else { 0.0 }
  let mode_txt = if cfg.batch > 1 {
    " | batch \{cfg.batch} (FR-25)"
  } else {
    ""
  }
  log_info(
    "\{width}x\{height} -> \{width * cfg.scale}x\{height * cfg.scale} | scale x\{cfg.scale} | \{total_frames} frames in \{elapsed} ms | \{per_frame} ms/frame | \{fps} fps\{mode_txt}",
  )
  processor.release()
}

///|
/// FR-20: run one frame through the unified inference adapter interface
/// (load_model -> set_input -> run -> release_model -> release). FR-21
/// extends this command with ONNX model files: the format is dispatched
/// by extension here so new formats plug in as additional adapters.
pub struct ModelBinding {
  adapter : &@infer.InferenceAdapter
  handle : @infer.ModelHandle
  input_name : String
  nchw : Bool
  detail : String
}

///|
fn path_is_onnx(path : String) -> Bool {
  let n = path.length()
  let suffix = ".onnx"
  let m = suffix.length()
  if n < m {
    return false
  }
  let mut ok = true
  for i in 0..<m {
    if path.unsafe_get(n - m + i) != suffix.unsafe_get(i) {
      ok = false
    }
  }
  ok
}

///|
/// Opens a model file through the matching adapter. ".onnx" goes to the
/// ONNX loader (version + IO shape auto-validated, NCHW); other files use
/// the FR-20 sample JSON model (NHWC). `precision` (FR-22) is handed to
/// the adapter so numeric mode applies from load through execution.
fn open_model_binding(
  path : String,
  precision : @infer.Precision,
) -> ModelBinding raise {
  if path_is_onnx(path) {
    let concrete = @onnx.OnnxAdapter::create_with_precision(precision)
    let adapter : &@infer.InferenceAdapter = concrete
    let handle = adapter.load_model(path)
    let summary = try! concrete.model_summary(handle)
    let io = try! concrete.io_summary(handle)
    let input_name = try! concrete.primary_input_name(handle)
    {
      adapter,
      handle,
      input_name,
      nchw: true,
      detail: "\{summary} | \{io}",
    }
  } else {
    let concrete = @infer.SampleAdapter::create_with_precision(precision)
    let adapter : &@infer.InferenceAdapter = concrete
    let handle = adapter.load_model(path)
    {
      adapter,
      handle,
      input_name: @infer.SAMPLE_INPUT_NAME,
      nchw: false,
      detail: "\{handle.name} (moonvsr-sample-model)",
    }
  }
}

///|
/// FR-20/21/22: infer command driver. --precision fp32|fp16|int8 selects
/// the numeric path (FR-22); the chosen mode is applied inside the adapter
/// and stamped into the output PPM header comment as well as the log.
///|
/// FR-23: resolves the --model argument. A plain filesystem path is
/// returned as-is; `name@version` is resolved through the local model
/// registry with sha256 integrity enforcement.
fn resolve_model_arg(model_ref : String, registry_dir : String) -> String raise {
  if @infer.is_registry_ref(model_ref) {
    let (name, version) = @infer.parse_registry_ref(model_ref)
    let reg = @infer.ModelRegistry::load(registry_dir)
    reg.resolve(name, version)
  } else {
    model_ref
  }
}

///|
/// FR-20/21/22/23: infer command driver. --model accepts either a file
/// path or a `name@version` registry reference; --precision fp32|fp16|int8
/// selects the numeric path (FR-22); the chosen mode is applied inside the
/// adapter and stamped into the output PPM header comment as well as the log.
fn run_infer(args : Array[String]) -> Unit raise {
  let input = required_flag(args, "--in")
  let output = required_flag(args, "--out")
  let model_ref = required_flag(args, "--model")
  let registry_dir = match flag_value(args, "--registry") {
    Some(d) => d
    None => "models"
  }
  let model_path = resolve_model_arg(model_ref, registry_dir)
  // NFR-12: hash the model file before loading it; --model-sha256 pins the
  // expected digest so a swapped/tampered model is rejected before parsing.
  let model_bytes = try {
    @fs.read_file(model_path)
  } catch {
    e => raise Failure::Failure("cannot read model file \{model_path}: \{e}")
  }
  let model_sha = @infer.sha256_digest(model_bytes)
  match flag_value(args, "--model-sha256") {
    Some(expected) => {
      if !@infer.is_sha256_hex(expected) {
        raise Failure::Failure(
          "invalid --model-sha256: \"\{expected}\" (expected 64 lowercase hex chars)",
        )
      }
      if expected != model_sha {
        raise Failure::Failure(
          "model sha256 mismatch for \{model_path}: expected \{expected}, got \{model_sha}",
        )
      }
    }
    None => ()
  }
  let scale_flag = int_flag(args, "--scale", 0)
  let precision_s = match flag_value(args, "--precision") {
    Some(v) => v
    None => "fp32"
  }
  let precision = @infer.Precision::parse(precision_s)
  let image = @core.parse_ppm(@fs.read_file(input))
  let binding = open_model_binding(model_path, precision)
  println("input   : \{input} (\{image.width}x\{image.height})")
  println("adapter : " + binding.adapter.describe())
  println("model   : \{binding.detail} from \{model_path}")
  println("sha256  : \{model_sha}")
  println("precision: \{precision.describe()}")
  let started = @env.now()
  let input_tensor = if binding.nchw {
    @onnx.image_to_tensor_nchw(image)
  } else {
    @infer.image_to_tensor(image)
  }
  binding.adapter.set_input(binding.handle, binding.input_name, input_tensor)
  let outputs = binding.adapter.run(binding.handle)
  let result = if binding.nchw {
    @onnx.tensor_to_image_nchw(outputs[0])
  } else {
    @infer.tensor_to_image(outputs[0])
  }
  let elapsed = @env.now() - started
  if scale_flag > 0 && result.width != image.width * scale_flag {
    let mismatch = "--scale \{scale_flag} does not match the model output (\{image.width}x\{image.height} -> \{result.width}x\{result.height})"
    try {
      binding.adapter.release_model(binding.handle)
    } catch {
      _ => ()
    }
    try {
      binding.adapter.release()
    } catch {
      _ => ()
    }
    raise Failure::Failure(mismatch)
  }
  println(
    "infer   : set_input(\{binding.input_name} \{input_tensor.shape()}) -> run -> \{outputs[0].shape()} in \{elapsed} ms",
  )
  let ppm = @core.encode_ppm_with_tag(result, "precision=\{precision.label()}")
  @fs.write_bytes_to_file(output, Bytes::from_array(ppm[:]))
  println(
    "output  : " +
    output +
    " (" +
    result.width.to_string() +
    "x" +
    result.height.to_string() +
    ", precision=" +
    precision.label() +
    ")",
  )
  binding.adapter.release_model(binding.handle)
  binding.adapter.release()
}

///|
/// FR-23: model registry management (local directory, sha256 integrity,
/// JSON metadata manifest).
///   models register --model <path> --name <n> [--version 1] [--registry <dir>]
///   models list     [--registry <dir>]
///   models verify   [--registry <dir>]
fn run_models(args : Array[String]) -> Unit raise {
  let sub = if args.length() > 2 {
    args[2]
  } else {
    ""
  }
  let dir = match flag_value(args, "--registry") {
    Some(d) => d
    None => "models"
  }
  if sub == "register" {
    let model = required_flag(args, "--model")
    let name = required_flag(args, "--name")
    let version = int_flag(args, "--version", 1)
    let reg = @infer.ModelRegistry::load(dir)
    let entry = reg.register(model, name, version)
    println("registered : \{entry.name()}@\{entry.version()} (\{entry.format()}, \{entry.size()} B)")
    println("sha256     : \{entry.sha256()}")
    println("registry   : \{dir} (\{reg.entry_count()} entries)")
  } else if sub == "list" {
    let reg = @infer.ModelRegistry::load(dir)
    println("registry : \{dir} (\{reg.entry_count()} entries)")
    for e in reg.entries() {
      println("  " + e.summary())
    }
  } else if sub == "verify" {
    let reg = @infer.ModelRegistry::load(dir)
    let flags = reg.verify_all()
    let entries = reg.entries()
    let mut ok = 0
    let mut bad = 0
    for i in 0..<entries.length() {
      if flags[i] {
        println("ok       : " + entries[i].summary())
        ok = ok + 1
      } else {
        println(
          "tampered : \{entries[i].name()}@\{entries[i].version()} sha256 mismatch / file missing (expected \{entries[i].sha256_prefix()}..)",
        )
        bad = bad + 1
      }
    }
    println("result   : \{ok} ok, \{bad} tampered/missing")
    if bad > 0 {
      @env.exit(1)
    }
  } else {
    println(usage())
    @env.exit(1)
  }
}

///|
/// Normalized CIE xy (0..1, ffprobe "num/50000") -> x265 master-display
/// integer domain (0..50000). Values already in the integer domain pass
/// through unchanged (defensive against probes that emit plain numbers).
fn hdr_xy(v : Double) -> Int32 {
  if v > 2.0 {
    v.to_int()
  } else {
    (v * 50000.0 + 0.5).to_int()
  }
}

///|
/// Luminance nit (ffprobe "max_luminance=10000000/10000" -> 1000.0) ->
/// x265 L() domain = nit * 10000. Values already >= 1e5 are assumed to be
/// raw L-domain integers and pass through unchanged.
fn hdr_lum(v : Double) -> Int32 {
  if v > 100000.0 {
    v.to_int()
  } else {
    (v * 10000.0 + 0.5).to_int()
  }
}

///|
/// FR-06: builds the ffmpeg argument string that carries HDR static metadata
/// through the re-encode. Returns "" for SDR inputs. Both codecs always get
/// the color-tag subset (-color_primaries/-color_trc/-colorspace); x265
/// additionally carries mastering display + content light level via
/// `-x265-params master-display=...:max-cll=...` — these are x265 *option
/// keys*, not ffmpeg CLI options, and must never be emitted as bare flags.
fn build_hdr_encode_args(info : @codec.VideoInfo, codec_flag : String) -> String {
  if !info.is_hdr {
    return ""
  }
  let mut out = ""
  if info.color_primaries != "" {
    out = out + " -color_primaries " + info.color_primaries
  }
  if info.color_transfer != "" {
    out = out + " -color_trc " + info.color_transfer
  }
  if info.color_matrix != "" {
    out = out + " -colorspace " + info.color_matrix
  }
  let is_x265 = codec_flag == "h265" || codec_flag == "hevc"
  if is_x265 {
    // repeat-headers keeps the stream independently decodable; mastering
    // display / CLL are prepended so the params string reads naturally.
    let mut params = "repeat-headers=1"
    if info.has_content_light_level {
      params = "max-cll=\{info.content_light_max},\{info.content_light_avg}:" + params
    }
    if info.has_mastering_display {
      params =
        "master-display=G(\{hdr_xy(info.mastering_display_x_g)},\{hdr_xy(info.mastering_display_y_g)})" +
        "B(\{hdr_xy(info.mastering_display_x_b)},\{hdr_xy(info.mastering_display_y_b)})" +
        "R(\{hdr_xy(info.mastering_display_x_r)},\{hdr_xy(info.mastering_display_y_r)})" +
        "WP(\{hdr_xy(info.mastering_display_wx)},\{hdr_xy(info.mastering_display_wy)})" +
        "L(\{hdr_lum(info.mastering_display_max_lum)},\{hdr_lum(info.mastering_display_min_lum)}):" +
        params
    }
    out = out + " -x265-params '" + params + "'"
  }
  out
}

///|
/// True when `path` has a video container extension recognised by FR-01.
fn is_video_container(path : String) -> Bool {
  // POSIX file extensions are almost always lowercase; we compare as-is.
  let containers = ["mp4", "mov", "mkv", "avi", "webm", "ts", "m4v", "m4a", "ts", "mts"]
  for c in containers {
    if path.has_suffix("." + c) {
      return true
    }
  }
  false
}

///|
/// FR-01/FR-02/FR-05/FR-06: video-input path for `moonbit-vsr upscale`.
/// Decodes the source video container into a raw RGB24 stream via ffmpeg,
/// super-resolves every frame with the normal Processor pipeline, and
/// either writes PPM frames to `--out-dir` or re-encodes to a video
/// container at `--out`. All metadata is probed once up front so we can
/// warn the user about HDR inputs (FR-06) and validate codec support.
fn run_upscale_video(args : Array[String]) -> Unit raise {
  let input = required_flag(args, "--in")
  let video_out = match flag_value(args, "--out") {
    Some(v) if @codec.is_video_output(v) => Some(v)
    Some(v) if v.has_suffix(".ppm") || v.has_suffix(".pgm") =>
      raise Failure::Failure(
        "single-frame .ppm output is not supported for video input; use --out-dir or an .mp4/.mkv/.mov/.avi/.webm path",
      )
    Some(v) =>
      raise Failure::Failure(
        "video input --out expects an .mp4/.mkv/.mov/.avi/.webm path (FR-01), got \{v}; use --out-dir for frame output",
      )
    None => None
  }
  let output_dir = match video_out {
    Some(_) => ""
    None => required_flag(args, "--out-dir")
  }
  let cfg = resolve_config(args, 0.2)
  // --- FR-01/FR-02: probe input video ---
  let info = @codec.probe_video(input)
  log_info(
    "input   : \{input} (\{info.width}x\{info.height}, fps=\{info.fps_rational}, codec=\{info.codec_name}, container=\{info.container}, sar=\{info.sample_aspect_ratio}, rot=\{info.rotation})",
  )
  // FR-06 HDR warnings (do not silently downgrade).
  if info.is_hdr {
    let md_present = if info.has_mastering_display { "mastering-display=yes" } else { "mastering-display=no" }
    let cll_present = if info.has_content_light_level { "content-light=yes" } else { "content-light=no" }
    log_warn(
      "[hdr] input is \{info.hdr_mode} (transfer=\{info.color_transfer}, primaries=\{info.color_primaries}, \{md_present}, \{cll_present}); internal upscale is 8-bit, HDR metadata passes through on h265 encode",
    )
    if info.has_mastering_display || info.has_content_light_level {
      log_warn(
        "[hdr] hint: HDR static metadata round-trip requires --codec h265; x264 only keeps color tags (transfer/primaries/colorspace)",
      )
    }
  }
  if info.is_dolby_vision {
    log_warn(
      "[hdr] WARNING: Dolby Vision detected — DV RPU dynamic metadata is NOT preserved through the re-encode (only base layer + color tags); re-encode with x265 if HDR10 fallback is acceptable",
    )
  }
  let dst_w = info.width * cfg.scale
  let dst_h = info.height * cfg.scale
  enforce_memory_limit(args, dst_w, dst_h, cfg.window)
  log_info(cfg.summary())
  // Validate video-range selectors up front.
  if cfg.start_seconds >= 0.0 && cfg.end_seconds > 0.0 &&
    cfg.end_seconds <= cfg.start_seconds {
    raise Failure::Failure(
      "--end must be strictly greater than --start (got \{cfg.start_seconds}..\{cfg.end_seconds})",
    )
  }
  if cfg.start_frame >= 0 && cfg.end_frame >= 0 && cfg.end_frame <= cfg.start_frame {
    raise Failure::Failure(
      "--end-frame must be strictly greater than --start-frame (got \{cfg.start_frame}..\{cfg.end_frame})",
    )
  }
  let fps_value = info.fps
  // FR-01 帧率保持：输出 -r 使用源的分数字符串（"30000/1001"）。整数截断
  // （29.97 -> 29）或十进制化都会改变有效分数帧率，导致时长漂移。
  let fps_out = if info.fps_rational != "" { info.fps_rational } else { "25/1" }
  // --- estimate total frames for progress % ---
  // nb_frames is stream-level and may be missing (Matroska/WebM); fall back
  // to format.duration * fps, clamped to what we actually expect to process
  // after range selectors. Unknown → -1 means percentage shows "--".
  let src_total = if info.total_frames > 0 {
    info.total_frames
  } else if info.duration > 0.0 && fps_value > 0.0 {
    (info.duration * fps_value).to_int()
  } else {
    0
  }
  let total_frames = if cfg.start_frame >= 0 && cfg.end_frame > cfg.start_frame {
    cfg.end_frame - cfg.start_frame + 1
  } else if src_total > 0 {
    // Time-range selectors don't give us an exact frame count up front, but a
    // half-open [start,end) bounds the work. If neither selector applies, we
    // fall back to the full stream total.
    if cfg.start_seconds >= 0.0 || cfg.end_seconds > 0.0 {
      src_total // approximate; ffmpeg handles the exact slice
    } else {
      src_total
    }
  } else {
    -1
  }
  // --- open decoder ---
  let decoder = try {
    @codec.VideoDecoder::open(
      input, info.width, info.height,
      start_seconds=cfg.start_seconds, end_seconds=cfg.end_seconds,
      start_frame=cfg.start_frame, end_frame=cfg.end_frame,
    )
  } catch {
    e => raise Failure::Failure("failed to open ffmpeg decoder: \{e}")
  }
  defer { ignore(decoder.close()) }
  // --- processor + encoder / output directory ---
  let processor = create_processor(cfg.engine)
  save_config_if_requested(cfg, args)
  let options = @gpu.UpscaleOptions::new(
    scale=cfg.scale, sharpen=cfg.sharpen, temporal=cfg.temporal,
    window=cfg.window, tile=cfg.tile, roi=cfg.roi,
  )
  log_info("batch   : " + processor.batch_status(options, cfg.batch))
  let quiet = has_flag(args, "--quiet") || !info_enabled()
  // FR-06 codec selection: HDR static metadata (mastering display / light
  // level) needs x265 — x264 only writes the color-tag subset. HDR input with
  // no explicit --codec defaults to h265; an explicit h264 is honoured with a
  // warning instead of silently dropping the metadata.
  let codec_flag = match flag_value(args, "--codec") {
    Some(v) => {
      if info.is_hdr && (v == "h264") {
        log_warn(
          "[hdr] --codec h264 keeps color tags only (mastering display / light level need --codec h265)",
        )
      }
      v
    }
    None =>
      if info.is_hdr {
        log_info("[hdr] defaulting to h265 (HDR static metadata passthrough)")
        "h265"
      } else {
        "h264"
      }
  }
  // FR-04/FR-05: passthrough audio tracks are trimmed to the processed range
  // (same math as the bash pipeline: frame ranges map via the fractional fps,
  // time ranges pass through verbatim). No range = full-length passthrough.
  let mut audio_start = -1.0
  let mut audio_duration = 0.0
  if cfg.start_frame >= 0 && cfg.end_frame > cfg.start_frame {
    let sf = cfg.start_frame.to_double()
    let count = (cfg.end_frame - cfg.start_frame + 1).to_double()
    audio_start = sf / fps_value
    audio_duration = count / fps_value
  } else if cfg.start_seconds >= 0.0 || cfg.end_seconds > 0.0 {
    audio_start = if cfg.start_seconds > 0.0 { cfg.start_seconds } else { 0.0 }
    if cfg.end_seconds > 0.0 {
      let dur = cfg.end_seconds - audio_start
      if dur <= 0.0 {
        audio_start = -1.0
        audio_duration = 0.0
      } else {
        audio_duration = dur
      }
    }
  }
  let mut encoder : @codec.FfmpegEncoder? = None
  match video_out {
    Some(vout) => {
      // FR-04 audio handling: --audio muxes an external file as a second
      // input (AAC re-encode). Without it, --audio-track (default "all")
      // stream-copies the input video's own audio tracks into the output
      // (-c:a copy keeps codec/samples/language/packets untouched), so a
      // plain upscale round-trips container audio instead of dropping it.
      let audio_path = match flag_value(args, "--audio") {
        Some(v) => {
          if !@fs.path_exists(v) {
            raise Failure::Failure("audio file not found: \{v}")
          }
          log_info("audio   : \{v} (muxed, AAC re-encode, -shortest)")
          v
        }
        None => ""
      }
      let audio_from = if audio_path == "" && cfg.audio_track != "none" {
        input
      } else {
        ""
      }
      if audio_path == "" && audio_from != "" {
        log_info("audio   : passthrough from input (track=\{cfg.audio_track}, stream copy)")
      }
      if audio_path == "" && cfg.audio_track == "none" {
        log_info("audio   : dropped (--audio-track none)")
      }
      // FR-06: HDR + h265 re-encode outputs 10-bit (Main10) unless the user
      // pinned --pix-fmt explicitly; SDR keeps yuv420p as before.
      let pix_flag = flag_value(args, "--pix-fmt")
      let pix_eff = if info.is_hdr &&
        (codec_flag == "h265" || codec_flag == "hevc") &&
        pix_flag is None {
        Some("yuv420p10le")
      } else {
        pix_flag
      }
      let quality = @codec.VideoQuality::from_flags(
        flag_value(args, "--crf"),
        flag_value(args, "--bitrate"),
        pix_eff,
      )
      // FR-06: compose HDR metadata passthrough flags if the source carries
      // HDR static side data. x265 supports -master-display / -max-cll /
      // color tags; x264 only supports the color tag subset. Either way we
      // surface a clear log line so users know metadata went through.
      let hdr_extra_args = build_hdr_encode_args(info, codec_flag)
      let encoder_codec = @codec.Codec::parse(codec_flag)
      try {
        encoder = Some(
          @codec.FfmpegEncoder::start(
            vout,
            encoder_codec,
            fps_out, dst_w, dst_h, quality,
            audio=audio_path,
            extra_args=hdr_extra_args,
            audio_from=audio_from,
            audio_selection=cfg.audio_track,
            audio_start=audio_start,
            audio_duration=audio_duration,
            sar=info.sample_aspect_ratio,
            rotation=info.rotation,
          )
        )
      } catch {
        e => raise Failure::Failure("failed to start ffmpeg encoder: \{e}")
      }
      // encoder is Some here — catch raised before we get here — but
      // MoonBit cannot infer that; match to satisfy the type system.
      match encoder {
        Some(e) => {
          let quality_desc = e.quality.describe()
          log_info(
            "output  : \{vout} (\{encoder_codec.label()}, \{fps_out} fps, \{dst_w}x\{dst_h}, \{quality_desc}, \{e.audio_describe()})",
          )
        }
        None => raise Failure::Failure("ffmpeg encoder is None after start; unreachable")
      }
    }
    None => {
      if !@fs.path_exists(output_dir) {
        @fs.create_dir(output_dir)
      }
      log_info("output  : \{output_dir} (\{dst_w}x\{dst_h}, PPM frames)")
    }
  }
  // FR-33: quality report bookkeeping (same chain as run_upscale_dir/raw).
  let report_path = match flag_value(args, "--report") {
    Some(v) => v
    None => ""
  }
  let ref_dir_opt = match flag_value(args, "--ref-dir") {
    Some(rd) => {
      if report_path == "" {
        raise Failure::Failure("--ref-dir requires --report (FR-33)")
      }
      if !@fs.path_exists(rd) {
        raise Failure::Failure("reference directory not found: \{rd}")
      }
      Some(rd)
    }
    None => None
  }
  // FR-41/FR-42: VMAF bookkeeping + no-reference hints (both require --report).
  let vmaf_run = resolve_vmaf_run(args, report_path, ref_dir_opt)
  let quality_hints = resolve_quality_hints(args, report_path)
  let hint_collector = HintCollector::create()
  let collector = MetricsCollector::create()
  // --- frame loop with full progress + timing + metrics ---
  let mut idx = 0
  let mut done = 0
  let started = @env.now()
  let mut total_ms : UInt64 = 0UL
  let mut min_ms : UInt64 = 0UL
  let mut max_ms : UInt64 = 0UL
  while true {
    let raw = decoder.next_frame()
    match raw {
      Some(bytes) => {
        let group_started = @env.now()
        let img = @core.Image::from_rgba_bytes(info.width, info.height, bytes)
        let result = try {
          processor.process(img, options)
        } catch {
          e => raise Failure::Failure("frame \{idx} failed: \{e}")
        }
        // FR-42: accumulate no-reference hints from every produced frame.
        if quality_hints {
          hint_collector.add(result)
        }
        match encoder {
          Some(enc) => {
            enc.write_frame(result)
          }
          None => {
            let pad = zero_pad(idx, 6)
            let path = output_dir + "/" + pad + ".ppm"
            @fs.write_bytes_to_file(
              path, Bytes::from_array(@core.encode_ppm(result)[:]),
            )
          }
        }
        // FR-40/FR-41: optional GT metrics (PSNR/SSIM + VMAF) from ref-dir.
        match ref_dir_opt {
          Some(rd) => {
            let rname = rd + "/" + zero_pad(idx, 6) + ".ppm"
            if @fs.path_exists(rname) {
              let ref_img = @core.parse_ppm(@fs.read_file(rname))
              collector.compare(result, ref_img, rname)
              match vmaf_run {
                Some(vr) => vr.record(result, ref_img)
                None => ()
              }
            }
          }
          None => ()
        }
        let frame_ms = @env.now() - group_started
        done = done + 1
        idx = idx + 1
        total_ms = total_ms + frame_ms
        if done == 1 || frame_ms < min_ms {
          min_ms = frame_ms
        }
        if frame_ms > max_ms {
          max_ms = frame_ms
        }
        if !quiet {
          let elapsed = @env.now() - started
          let avg_ms = if done > 0 { elapsed / done.to_uint64() } else { 0UL }
          let eta_ms = if total_frames > 0 && done < total_frames {
            (total_frames - done).to_uint64() * avg_ms
          } else {
            0UL
          }
          log_progress(
            "video", done,
            if total_frames > 0 { total_frames } else { done },
            frame_ms, avg_ms, eta_ms, "",
          )
        }
      }
      None => {
        // EOF
        break
      }
    }
  }
  let elapsed = @env.now() - started
  let avg_total = if done > 0 { total_ms / done.to_uint64() } else { 0UL }
  let fps = if elapsed > 0UL {
    done.to_double() * 1000.0 / elapsed.to_double()
  } else {
    0.0
  }
  let scale_x = cfg.scale.to_string()
  log_info(
    "summary : \{done} frames | total \{elapsed} ms | avg \{avg_total} ms | min \{min_ms} ms | max \{max_ms} ms | \{fps.to_int()} fps | scale x\{scale_x}",
  )
  let final_frames = done
  let codec_label = @codec.Codec::parse(codec_flag).label()
  match encoder {
    Some(enc) => {
      let total = try { enc.finish() } catch {
        e => raise Failure::Failure("ffmpeg encoder failed: \{e}")
      }
      log_info(
        "done    : \{total} frames encoded (\{codec_label}, \{fps_out} fps, \{dst_w}x\{dst_h}, \{enc.quality.describe()}, \{enc.audio_describe()})",
      )
      // FR-01 旋转保持（写后校验）：encoder 会把源旋转按容器写回
      // （MP4: rotate、MKV: rotation），但老版 ffmpeg（< 4.3）的 muxer
      // 不响应这两个 metadata 键（-display_rotation 需要 6.0+）。写后
      // 探测输出，未保持时明确警告，杜绝竖拍视频静默变横向。
      if info.rotation != 0 {
        match flag_value(args, "--out") {
          Some(vout_path) => {
            let out_rot = try {
              @codec.probe_video(vout_path).rotation
            } catch {
              _ => 0
            }
            if out_rot != info.rotation {
              log_warn(
                "[rotate] source display rotation \{info.rotation} deg was NOT carried into the output (this ffmpeg's muxer ignores rotate/rotation metadata; -display_rotation needs ffmpeg 6.0+); rotated sources may display sideways",
              )
            }
          }
          None => ()
        }
      }
    }
    None => {
      log_info("done    : \{final_frames} frames written to \{output_dir}")
    }
  }
  // FR-33: quality report (JSON/CSV). Mirrors the run_upscale_dir chain so
  // video-input runs produce the same report shape as sequence runs.
  if report_path != "" {
    let expect_w = dst_w
    let expect_h = dst_h
    let vmaf_score = match vmaf_run {
      Some(vr) => vr.finish(expect_w, expect_h, (fps_value + 0.5).to_int())
      None => None
    }
    let vmaf_backend = match vmaf_run {
      Some(vr) => vr.backend
      None => "off"
    }
    let vmaf_model = match vmaf_run {
      Some(vr) => vr.model
      None => ""
    }
    let timing = ReportTiming::{
      total_ms,
      frames: done,
      avg_ms: avg_total,
      min_ms,
      max_ms,
      fps,
    }
    let metrics = match collector.metrics() {
      Some(m) =>
        Some(ReportMetrics::{
          psnr_avg: m.psnr_avg,
          psnr_min: m.psnr_min,
          psnr_max: m.psnr_max,
          ssim_avg: m.ssim_avg,
          ssim_min: m.ssim_min,
          ssim_max: m.ssim_max,
          frames_compared: m.frames_compared,
          vmaf: match vmaf_score {
            Some(v) =>
              Some(ReportVmaf::{
                avg: v.avg,
                min: v.min,
                max: v.max,
                frames: v.frames,
              })
            None => None
          },
        })
      None => None
    }
    let report = QualityReport::{
      cfg,
      codec: codec_label,
      video_fps: (fps_value + 0.5).to_int(),
      is_video: video_out is Some(_),
      vmaf_backend,
      vmaf_model,
      timing,
      metrics,
      hints: hint_collector.hints(),
    }
    match vmaf_score {
      Some(v) =>
        log_info(
          "vmaf    : \{v.describe()} (backend=\{vmaf_backend} model=\{vmaf_model})",
        )
      None => ()
    }
    match report.hints {
      Some(h) =>
        log_info(
          "hints   : sharpness=\{h.sharpness}, compression_artifacts=\{h.compression_artifacts} (\{h.summary})",
        )
      None => ()
    }
    write_report(report_path, report)
    let vmaf_txt = match vmaf_score {
      Some(v) => " | vmaf \{v.avg} avg"
      None => ""
    }
    let hints_txt = match report.hints {
      Some(h) => " | hints sharpness=\{h.sharpness} artifacts=\{h.compression_artifacts}"
      None => ""
    }
    log_info(
      "report  : \{report_path} (\{collector.describe()}\{vmaf_txt}\{hints_txt})",
    )
  }
  processor.release()
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    println(usage())
    return
  }
  let command = args[1]
  if command == "help" || command == "-h" || command == "--help" {
    println(usage())
    return
  }
  if command == "version" || command == "--version" {
    println("moonbit-vsr 0.1.1")
    return
  }
  if has_flag(args, "--help") || has_flag(args, "-h") {
    println(usage())
    return
  }
  try {
    init_log_level(args)
    init_log_format(args)
    log_debug(
      "debug   : command=\{command} log-level=\{current_log_level().label()}",
    )
    if command == "probe" {
      run_probe()
    } else if command == "quality" {
      run_quality()
    } else if command == "upscale" {
      match flag_value(args, "--in-raw") {
        Some(_) => run_upscale_raw(args)
        None =>
          match flag_value(args, "--in-dir") {
            Some(_) => run_upscale_dir(args)
            None =>
              match flag_value(args, "--in") {
                Some(v) if is_video_container(v) => run_upscale_video(args)
                _ => run_upscale(args)
              }
          }
      }
    } else if command == "bench" {
      run_bench(args)
    } else if command == "infer" {
      run_infer(args)
    } else if command == "models" {
      run_models(args)
    } else {
      log_error("error: unknown command: \{command}")
      println(usage())
      @env.exit(1)
    }
  } catch {
    e => {
      log_error("error: " + "\{e}")
      @env.exit(1)
    }
  }
}
