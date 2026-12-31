///|
/// FR-30: MP4/MKV output with H.264/H.265 encoding. Frames are streamed into
/// an ffmpeg subprocess (native-stub popen bridge) as rawvideo rgb24; ffmpeg
/// performs the actual encoding (libx264 / libx265) and muxing into the
/// container selected by the output extension (.mp4 / .mkv).

///|
extern "C" fn vsr_ffmpeg_available() -> Int32 = "vsr_ffmpeg_available"

///|
extern "C" fn vsr_ffmpeg_display_rotation_support() -> Int32 = "vsr_ffmpeg_display_rotation_support"

///|
#borrow(cmd)
extern "C" fn vsr_ffmpeg_open(cmd : Bytes, cmd_len : Int32) -> Int64 = "vsr_ffmpeg_open"

///|
#borrow(data)
extern "C" fn vsr_ffmpeg_write(
  handle : Int64,
  data : Bytes,
  len : Int32,
) -> Int32 = "vsr_ffmpeg_write"

///|
extern "C" fn vsr_ffmpeg_finish(handle : Int64) -> Int32 = "vsr_ffmpeg_finish"

///|
#borrow(buf)
extern "C" fn vsr_ffmpeg_last_error(buf : Bytes, cap : Int32) -> Int32 = "vsr_ffmpeg_last_error"

///|
#borrow(old_data)
#borrow(new_data)
extern "C" fn vsr_ffmpeg_rename(
  old_data : Bytes,
  old_len : Int32,
  new_data : Bytes,
  new_len : Int32,
) -> Int32 = "vsr_ffmpeg_rename"

///|
fn c_buffer_to_string(buf : Bytes) -> String {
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
fn codec_error_string() -> String {
  let buf = Bytes::make(512, b'\x00')
  ignore(vsr_ffmpeg_last_error(buf, 512))
  c_buffer_to_string(buf)
}

///|
/// Quotes one shell argument. ffmpeg runs through popen(), so user-supplied
/// output/audio paths must not be able to close the quoting and inject flags.
fn shell_quote(value : String) -> String {
  "'" + value.replace_all(old="'", new="'\\''") + "'"
}

///|
/// True when an ffmpeg binary is reachable on PATH.
pub fn FfmpegEncoder::available() -> Bool {
  vsr_ffmpeg_available() != 0
}

///|
/// Video codec selector (FR-30).
pub enum Codec {
  H264
  H265
}

///|
/// Parses --codec values; "hevc" is accepted as an alias for "h265".
pub fn Codec::parse(name : String) -> Codec raise {
  match name {
    "h264" => H264
    "h265" | "hevc" => H265
    other =>
      raise Failure::Failure(
        "unknown codec: \{other} (available: h264, h265)",
      )
  }
}

///|
pub fn Codec::label(self : Codec) -> String {
  match self {
    H264 => "h264"
    H265 => "h265"
  }
}

///|
fn Codec::ffmpeg_encoder(self : Codec) -> String {
  match self {
    H264 => "libx264"
    H265 => "libx265"
  }
}

///|
/// True when the output path selects a muxable video container
/// (.mp4/.mkv/.mov/.avi/.webm). WebM inherits MKV's matroska container
/// flags (no mp4 faststart).
pub fn is_video_output(path : String) -> Bool {
  // POSIX file extensions are almost always lowercase; we compare as-is.
  path.has_suffix(".mp4") || path.has_suffix(".mkv") || path.has_suffix(".mov") ||
    path.has_suffix(".avi") || path.has_suffix(".webm")
}

///|
/// Container-specific output flags. MP4 gets +faststart so players can
/// begin playback before the file is fully downloaded; WebM is the same
/// Matroska container as MKV and does not need the MP4 flag; AVI/MOV
/// require no extra flags.
fn container_flags(output : String) -> String {
  if output.has_suffix(".mp4") {
    " -movflags +faststart"
  } else {
    ""
  }
}

///|
/// Rate-control mode (FR-31): encoder default (libx264 crf 23 / libx265
/// crf 28), constant-quality CRF, or target bitrate. CRF and bitrate are
/// mutually exclusive by design - ffmpeg would silently prefer one of them.
pub enum RateControl {
  Default
  Crf(Int32)
  Bitrate(String)
}

///|
/// Parses an integer flag value (digits only); raises on anything else.
fn codec_parse_int(s : String, what : String) -> Int32 raise {
  let n = s.length()
  if n == 0 {
    raise Failure::Failure("invalid \{what}: \{s}")
  }
  let mut value = 0
  for i in 0..<n {
    let c = s.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      raise Failure::Failure("invalid \{what}: \{s}")
    }
    value = value * 10 + (c - 48)
    if value > 100000000 {
      raise Failure::Failure("invalid \{what}: \{s}")
    }
  }
  value
}

///|
/// Validated ffmpeg -b:v value: "<digits>k" when the user passed a plain
/// number (interpreted as kbps), otherwise digits + k/M kept as-is.
fn codec_validate_bitrate(v : String) -> String raise {
  let n = v.length()
  if n == 0 {
    raise Failure::Failure("invalid bitrate: \{v} (expected e.g. 4M, 2500k, 4000)")
  }
  let mut digits_end = n
  let last = v.unsafe_get(n - 1).to_int()
  if last == 107 || last == 75 {
    digits_end = n - 1
  } else if last == 109 || last == 77 {
    digits_end = n - 1
  }
  if digits_end == 0 {
    raise Failure::Failure("invalid bitrate: \{v} (expected e.g. 4M, 2500k, 4000)")
  }
  for i in 0..<digits_end {
    let c = v.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      raise Failure::Failure(
        "invalid bitrate: \{v} (expected e.g. 4M, 2500k, 4000)",
      )
    }
  }
  if digits_end == n {
    "\{v}k"
  } else {
    v
  }
}

///|
pub fn RateControl::from_flags(
  crf : String?,
  bitrate : String?,
) -> RateControl raise {
  match (crf, bitrate) {
    (Some(_), Some(_)) =>
      raise Failure::Failure(
        "--crf and --bitrate are mutually exclusive; pick one rate-control mode",
      )
    (Some(v), None) => {
      let n = codec_parse_int(v, "crf")
      if n < 0 || n > 51 {
        raise Failure::Failure(
          "crf must be within 0..51 (0 = lossless, 51 = worst), got \{v}",
        )
      }
      Crf(n)
    }
    (None, Some(v)) => Bitrate(codec_validate_bitrate(v))
    (None, None) => Default
  }
}

///|
pub fn RateControl::describe(self : RateControl) -> String {
  match self {
    Default => "encoder default quality"
    Crf(n) => "crf \{n}"
    Bitrate(b) => "bitrate \{b}"
  }
}

///|
/// Per-video quality/encoding options (FR-31): rate control + pixel format.
pub struct VideoQuality {
  rate : RateControl
  pix_fmt : String
}

///|
/// Builds the quality options from CLI flag values; unknown pixel formats
/// are rejected against a whitelist of widely-decodable formats. 8-bit
/// yuv420p/yuv422p/yuv444p cover the sequence paths; yuv420p10le is allowed
/// for HDR passthrough re-encodes (FR-06, x265 Main10).
pub fn VideoQuality::from_flags(
  crf : String?,
  bitrate : String?,
  pix_fmt : String?,
) -> VideoQuality raise {
  let pix = match pix_fmt {
    Some(v) =>
      match v {
        "yuv420p" | "yuv422p" | "yuv444p" | "yuv420p10le" => v
        other =>
          raise Failure::Failure(
            "unknown pixel format: \{other} (available: yuv420p, yuv422p, yuv444p, yuv420p10le)",
          )
      }
    None => "yuv420p"
  }
  { rate: RateControl::from_flags(crf, bitrate), pix_fmt: pix }
}

///|
/// Default quality (FR-30 behaviour): yuv420p, encoder default rate control.
pub fn VideoQuality::default_quality() -> VideoQuality {
  { rate: Default, pix_fmt: "yuv420p" }
}

///|
pub fn VideoQuality::describe(self : VideoQuality) -> String {
  "\{self.rate.describe()} \{self.pix_fmt}"
}

///|
/// Streams encoded frames into an ffmpeg subprocess. One encoder instance
/// writes exactly one output file.
pub struct FfmpegEncoder {
  handle : Int64
  width : Int32
  height : Int32
  frames : Ref[Int32]
  output : String
  codec : Codec
  quality : VideoQuality
  audio : String
  // FR-04 passthrough: source container the audio tracks are copied from
  // (empty = no passthrough input) and the track selection ("all"/"0,2").
  audio_from : String
  audio_selection : String
  // FR-01: source display rotation in degrees (0 = none). Injected into the
  // finished output via stream copy in finish() — see rotation_inject.
  rotation : Int32
}

///|
/// Validates a fractional fps string ("30000/1001" or plain "24") and
/// returns its Double value. Fractional representations must reach ffmpeg
/// verbatim — "30000/1001" stays a 1001-based timebase, "29.97" or 29 would
/// change the effective frame rate (FR-01 key-attribute preservation).
fn codec_validate_fps(s : String, what : String) -> Double raise {
  let parts = s.split("/").to_array()
  if parts.length() == 0 || parts.length() > 2 {
    raise Failure::Failure("invalid \{what}: \{s}")
  }
  let num = codec_parse_int(parts[0].to_owned(), what)
  let den = if parts.length() == 2 {
    codec_parse_int(parts[1].to_owned(), what)
  } else {
    1
  }
  if den == 0 {
    raise Failure::Failure("invalid \{what}: \{s} (zero denominator)")
  }
  let v = num.to_double() / den.to_double()
  if v < 1.0 || v > 240.0 {
    raise Failure::Failure(
      "\{what} must be within 1..240 (\{s} = \{v})",
    )
  }
  v
}

///|
/// Double seconds -> ffmpeg-friendly text ("2" or "0.067"). Avoids
/// scientific-notation output for small values.
fn codec_fmt_seconds(v : Double) -> String {
  if v <= 0.0 {
    return "0"
  }
  let whole = v.to_int()
  if whole.to_double() == v {
    return whole.to_string()
  }
  let scaled = (v * 1000000.0 + 0.5).to_int()
  let s = (scaled.to_double() / 1000000.0).to_string()
  // Trim trailing zeros from the fixed 6-decimal representation.
  let chars = s.to_array()
  let mut n = chars.length()
  while n > 0 && chars[n - 1] == '0' {
    n = n - 1
  }
  if n > 0 && chars[n - 1] == '.' {
    n = n - 1
  }
  let mut out = ""
  for i in 0..<n {
    out = out + chars[i].to_string()
  }
  out
}

///|
/// True when `sar` is a well-formed ratio like "2:1" / "160:107" that can be
/// True when `sar` is a well-formed ratio like "1:1" / "2:1" / "160:107" that
/// can be forwarded to setsar verbatim. Unspecified ratios ("0:1"/"N/A") and
/// anything containing non-ratio characters are rejected. "1:1" is a real
/// explicit square-pixel mark from ffprobe and IS forwarded — skipping it
/// would drop the source's explicit SAR tag from the output stream.
fn codec_valid_sar(s : String) -> Bool {
  if s == "" || s == "0:1" || s == "N/A" || s == "Unknown" {
    return false
  }
  let parts = s.split(":").to_array()
  if parts.length() != 2 {
    return false
  }
  for p in [parts[0].to_owned(), parts[1].to_owned()] {
    if codec_parse_int_or(p, -1) < 0 {
      return false
    }
  }
  true
}

///|
/// Lenient integer parse returning `fallback` instead of raising (used by
/// the SAR shape check).
fn codec_parse_int_or(s : String, fallback : Int32) -> Int32 {
  let n = s.length()
  if n == 0 {
    return fallback
  }
  let mut value = 0
  for i in 0..<n {
    let c = s.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      return fallback
    }
    value = value * 10 + (c - 48)
    if value > 1000000 {
      return fallback
    }
  }
  value
}

///|
/// Starts ffmpeg with a rawvideo rgb24 reader on stdin and the requested
/// codec/container on the output path. The container follows the extension
/// (.mp4 gets +faststart so players can start playback before the file is
/// fully downloaded); the pixel format comes from `quality`.
///
/// `fps` is the fractional frame-rate string (e.g. "30000/1001"); it is used
/// verbatim on both the rawvideo input and the encoded output so the output
/// keeps the source's effective frame rate (FR-01).
///
/// FR-04: when `audio` names an existing media file it is added as a second
/// input and muxed into the output as AAC; `-shortest` clips both streams to
/// the shorter one so audio and video stay in sync. Otherwise, when
/// `audio_from` names a source container and `audio_selection` != "none",
/// that container's audio tracks are stream-copied (-c:a copy) into the
/// output — "all" keeps every track, "0,2" picks indices in order.
/// `audio_start`/`audio_duration` (seconds) trim the passthrough input for
/// range runs; negative/zero values mean "no trim".
///
/// `sar` forwards the source sample aspect ratio ("2:1" / explicit "1:1") as
/// setsar so the output stream keeps the source's SAR tag verbatim;
/// "0:1"/"N/A"/"" means unspecified and is skipped.
///
/// `rotation` forwards the source display rotation (degrees, 0 = none) so a
/// rotated source (e.g. a portrait phone recording) keeps its orientation in
/// the output container: MP4/MOV re-emit `rotate`, MKV/WebM re-emit
/// `rotation` (the key each muxer understands); other containers skip it.
///
/// `extra_args` are appended verbatim before the output filename (FR-06 HDR
/// metadata: color tags + -x265-params master-display/max-cll).
pub fn FfmpegEncoder::start(
  output : String,
  codec : Codec,
  fps : String,
  width : Int32,
  height : Int32,
  quality : VideoQuality,
  audio~ : String = "",
  extra_args~ : String = "",
  audio_from~ : String = "",
  audio_selection~ : String = "all",
  audio_start~ : Double = -1.0,
  audio_duration~ : Double = 0.0,
  sar~ : String = "",
  rotation~ : Int32 = 0,
) -> FfmpegEncoder raise {
  if width < 1 || height < 1 {
    raise Failure::Failure("video dimensions must be positive")
  }
  let _ = codec_validate_fps(fps, "fps")
  if !FfmpegEncoder::available() {
    raise Failure::Failure(
      "ffmpeg was not found on PATH; it is required for MP4/MKV output (FR-30)",
    )
  }
  let movflags = container_flags(output)
  let rate_flags = match quality.rate {
    Default => ""
    Crf(n) => " -crf \{n}"
    Bitrate(b) => " -b:v \{b}"
  }
  // FR-32: optional audio mux-in as a second input, re-encoded to AAC (the
  // most widely supported audio codec); -shortest clips both streams to the
  // shorter duration so audio and video start and end in sync. The audio
  // stream must be mapped EXPLICITLY (-map 1:a?): the video stream already
  // has an explicit -map 0:v:0, and any explicit map disables ffmpeg's
  // default stream selection — without -map 1:a? the muxed-in audio track
  // is silently dropped (regression caught by FR-32 in CI).
  let audio_input = if audio != "" {
    " -i " + shell_quote(audio) + " -map 1:a? -c:a aac -shortest"
  } else {
    ""
  }
  // FR-04 passthrough: copy the source container's audio tracks verbatim
  // (-c:a copy keeps codec/samples/channels/packets/language intact). -ss/-t
  // before the second input trim it to the processed video range.
  let audio_passthrough = if audio == "" && audio_from != "" &&
    audio_selection != "none" {
    let trim = if audio_start >= 0.0 && audio_duration > 0.0 {
      " -ss " + codec_fmt_seconds(audio_start) +
      " -t " + codec_fmt_seconds(audio_duration)
    } else {
      ""
    }
    let maps = if audio_selection == "all" || audio_selection == "" {
      " -map 1:a?"
    } else {
      let mut m = ""
      for pick in audio_selection.split(",") {
        let idx = codec_parse_int_or(pick.to_owned(), -1)
        if idx < 0 {
          raise Failure::Failure(
            "invalid audio selection: \{audio_selection} (expected all|none|0,1,2)",
          )
        }
        m = m + " -map 1:a:\{idx}"
      }
      m
    }
    "\{trim} -i " + shell_quote(audio_from) + maps + " -c:a copy"
  } else {
    ""
  }
  // FR-01: carry the source sample aspect ratio into the output. setsar takes
  // "num/den" — ffprobe emits "num:den", and a raw colon would be eaten as the
  // filter-arg separator (e.g. setsar=9:8 -> sar=9, max=8).
  let sar_flag = if codec_valid_sar(sar) {
    " -vf setsar=" + sar.replace_all(old=":", new="/")
  } else {
    ""
  }
  // FR-01 rotation passthrough: each muxer understands its own metadata key
  // (MP4/MOV: rotate; Matroska/WebM: rotation). Unknown containers skip it.
  // Note: on ffmpeg 4.2.x this encode-time write is silently dropped (the
  // muxer only honours it on -c copy) — finish() re-injects via stream copy.
  let rotation_key = if rotation != 0 {
    rotation_meta_key(output)
  } else {
    ""
  }
  let rotation_flag = if rotation_key != "" {
    " -metadata:s:v:0 \{rotation_key}=\{rotation}"
  } else {
    ""
  }
  // Exactly ONE explicit `-map 0:v:0`: the second (audio passthrough) input
  // can never leak a video stream into the output. A previously duplicated
  // map (`-map 0:v:0` twice) made ffmpeg silently emit a second, rotation-
  // metadata-less copy of the video track — bloating files and confusing
  // stream-order-based rotation checks.
  let cmd =
    "ffmpeg -y -loglevel error -f rawvideo -pix_fmt rgb24 -s \{width}x\{height} -r \{fps} -i pipe:0\{audio_input}\{audio_passthrough} -map 0:v:0\{sar_flag}\{rotation_flag} -c:v \{codec.ffmpeg_encoder()} -pix_fmt \{quality.pix_fmt}\{rate_flags}\{extra_args}\{movflags} \{shell_quote(output)}"
  let cmd_bytes = @utf8.encode(cmd)
  let handle = vsr_ffmpeg_open(cmd_bytes, cmd_bytes.length())
  if handle == 0L {
    raise Failure::Failure("failed to start ffmpeg: " + codec_error_string())
  }
  { handle, width, height, frames: Ref(0), output, codec, quality, audio, audio_from, audio_selection, rotation }
}

///|
/// Writes one RGBA frame; the alpha channel is dropped (rgb24 rawvideo).
pub fn FfmpegEncoder::write_frame(
  self : FfmpegEncoder,
  img : @core.Image,
) -> Unit raise {
  if img.width != self.width || img.height != self.height {
    raise Failure::Failure(
      "frame size \{img.width}x\{img.height} does not match the encoder setup \{self.width}x\{self.height}",
    )
  }
  let px = img.width * img.height
  let rgb : Array[Byte] = Array::make(px * 3, b'\x00')
  for i in 0..<px {
    let s = i * 4
    let d = i * 3
    rgb[d] = img.pixels[s]
    rgb[d + 1] = img.pixels[s + 1]
    rgb[d + 2] = img.pixels[s + 2]
  }
  let rc = vsr_ffmpeg_write(self.handle, Bytes::from_array(rgb), px * 3)
  if rc != 0 {
    raise Failure::Failure(
      "writing frame \{self.frames.val + 1} to ffmpeg failed: " + codec_error_string(),
    )
  }
  self.frames.val = self.frames.val + 1
}

///|
/// Closes ffmpeg's stdin and waits for the encoder. Returns the frame count
/// that was streamed. Raises when ffmpeg reports a non-zero exit status.
/// After a successful encode, a non-zero source display rotation is injected
/// into the output via stream copy (see rotation_inject).
pub fn FfmpegEncoder::finish(self : FfmpegEncoder) -> Int32 raise {
  let rc = vsr_ffmpeg_finish(self.handle)
  if rc != 0 {
    raise Failure::Failure(
      "ffmpeg encoding failed for \{self.output}: " + codec_error_string(),
    )
  }
  if self.rotation != 0 {
    ignore(rotation_inject(self.output, self.rotation))
  }
  self.frames.val
}

///|
/// Display-rotation metadata key for the output container: the MP4 family
/// uses `rotate`, Matroska/WebM use `rotation`; unknown containers return ""
/// (no write, no inject).
fn rotation_meta_key(output : String) -> String {
  if output.has_suffix(".mp4") || output.has_suffix(".mov") || output.has_suffix(".m4v") {
    "rotate"
  } else if output.has_suffix(".mkv") || output.has_suffix(".webm") {
    "rotation"
  } else {
    ""
  }
}

///|
/// Rotation-inject temporary path: out.mp4 -> out.rotinj.mp4 (extension kept,
/// the muxer is chosen by extension). Unknown containers return the path
/// unchanged (the caller never injects in that case).
fn rotation_tmp_path(output : String) -> String {
  let ext = if output.has_suffix(".mp4") {
    ".mp4"
  } else if output.has_suffix(".mov") {
    ".mov"
  } else if output.has_suffix(".m4v") {
    ".m4v"
  } else if output.has_suffix(".mkv") {
    ".mkv"
  } else if output.has_suffix(".webm") {
    ".webm"
  } else {
    ""
  }
  if ext == "" {
    output
  } else {
    output.substring(start=0, end=output.length() - ext.length()) + ".rotinj" + ext
  }
}

///|
/// Builds the stream-copy inject command for the detected ffmpeg
/// generation. Kept as a standalone function so wbtest can pin the
/// critical constraints of BOTH branches:
///
/// - ffmpeg 4.x/5.x (`-display_rotation` unsupported): per-stream metadata
///   `-metadata:s:v:0 <key>=<rot>` is honoured by the muxer on `-c copy`
///   and silently dropped everywhere else;
/// - ffmpeg 6.0+ (`-display_rotation` available): the muxer ignores the
///   legacy metadata even on `-c copy` (regression seen on runners), and
///   `-display_rotation <deg>` — an INPUT option, so it sits before `-i` —
///   sets the stream's display-matrix side data that the copy transparently
///   carries into the output;
/// - both branches map streams explicitly (`-map 0:v:0 -map 0:a?`): a
///   whole-file `-map 0` makes per-stream options misbehave, and `?`
///   tolerates video-only outputs; MP4 keeps +faststart.
fn build_rotation_inject_command(
  encoded : String,
  injected : String,
  rotation : Int32,
) -> Bytes {
  build_rotation_inject_command_mode(
    vsr_ffmpeg_display_rotation_support() == 1,
    encoded,
    injected,
    rotation,
  )
}

///|
/// Version-explicit variant of build_rotation_inject_command for wbtest:
/// wbtests cannot assume which ffmpeg generation runs them, so both command
/// shapes are pinned via this function.
fn build_rotation_inject_command_mode(
  use_display_rotation : Bool,
  encoded : String,
  injected : String,
  rotation : Int32,
) -> Bytes {
  let cmd = if use_display_rotation {
    "ffmpeg -y -loglevel error -display_rotation \{rotation} -i " + shell_quote(encoded) +
    " -map 0:v:0 -map 0:a? -c copy" + container_flags(injected) + " " + shell_quote(injected)
  } else {
    let key = rotation_meta_key(encoded)
    "ffmpeg -y -loglevel error -i " + shell_quote(encoded) +
    " -map 0:v:0 -map 0:a? -c copy -metadata:s:v:0 \{key}=\{rotation}" +
    container_flags(injected) + " " + shell_quote(injected)
  }
  @utf8.encode(cmd)
}

///|
/// Injects the display rotation into a finished output: encode result is
/// stream-copied into a temp file with the rotation metadata, then atomically
/// swapped over the output path. Needed because the muxers here (ffmpeg
/// 4.2.x) silently drop `-metadata rotate/rotation` on the re-encode path —
/// portrait phone recordings would come out sideways in players — while the
/// stream-copy path writes the Display Matrix / ROTATION tag properly.
/// Any failure cleans up the temp file and returns false; the untouched
/// encode output stays in place (correct picture, missing rotation metadata)
/// and the caller's post-write check reports the [rotate] warning.
fn rotation_inject(output : String, rotation : Int32) -> Bool {
  if rotation_meta_key(output) == "" {
    return false
  }
  let tmp = rotation_tmp_path(output)
  let cmd_bytes = build_rotation_inject_command(output, tmp, rotation)
  if vsr_vmaf_run_command(cmd_bytes, cmd_bytes.length()) != 0 {
    let cleanup = @utf8.encode(tmp)
    ignore(vsr_vmaf_remove(cleanup, cleanup.length()))
    return false
  }
  let tmp_bytes = @utf8.encode(tmp)
  let out_bytes = @utf8.encode(output)
  let ok = vsr_ffmpeg_rename(
    tmp_bytes,
    tmp_bytes.length(),
    out_bytes,
    out_bytes.length(),
  ) == 0
  if !ok {
    let cleanup = @utf8.encode(tmp)
    ignore(vsr_vmaf_remove(cleanup, cleanup.length()))
  }
  ok
}

///|
/// FR-32/FR-04: "audio aac" when an external audio file was muxed in,
/// "audio copy(...)" when source tracks were stream-copied, "no audio" when
/// the output is video-only.
pub fn FfmpegEncoder::audio_describe(self : FfmpegEncoder) -> String {
  if self.audio != "" {
    "audio aac"
  } else if self.audio_from != "" && self.audio_selection != "none" {
    "audio copy(\{self.audio_selection})"
  } else {
    "no audio"
  }
}

///|
pub fn FfmpegEncoder::describe(self : FfmpegEncoder) -> String {
  "\{self.codec.label()} \{self.output} (\{self.width}x\{self.height})"
}
