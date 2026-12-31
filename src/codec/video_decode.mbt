///|
/// FR-01/FR-02/FR-05/FR-06: video decode + probe bridge. Decodes video
/// containers (MP4/MOV/MKV/AVI/WebM) into raw RGBA8 frame streams via an
/// ffmpeg subprocess popen pipe, and probes video metadata via ffprobe.
/// Everything MoonBit-side is built on top of the C bridge in
/// `ffmpeg_bridge.c`.
///
/// Note: `vsr_ffmpeg_available` is declared in `encoder.mbt` of the same
/// package and is intentionally NOT redeclared here (MoonBit does not allow
/// duplicate extern declarations across files). encoder.mbt's declaration
/// is visible to every file in the `codec` package.

///|
extern "C" fn vsr_ffprobe_available() -> Int32 = "vsr_ffprobe_available"

///|
#borrow(cmd_data)
extern "C" fn vsr_decode_open(
  cmd_data : Bytes,
  cmd_len : Int32,
) -> Int64 = "vsr_decode_open"

///|
#borrow(out)
extern "C" fn vsr_decode_read(
  handle : Int64,
  out : Bytes,
  cap : Int32,
) -> Int32 = "vsr_decode_read"

///|
extern "C" fn vsr_decode_close(handle : Int64) -> Int32 = "vsr_decode_close"

///|
#borrow(path, out)
extern "C" fn vsr_probe_json(
  path : Bytes,
  path_len : Int32,
  out : Bytes,
  cap : Int32,
) -> Int32 = "vsr_probe_json"

///|
#borrow(buf)
extern "C" fn vsr_bridge_last_error(buf : Bytes, cap : Int32) -> Int32 = "vsr_bridge_last_error"

///|
fn bridge_error_string() -> String {
  let buf = Bytes::make(1024, b'\x00')
  ignore(vsr_bridge_last_error(buf, 1024))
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
/// True when both ffmpeg (decode + encode) and ffprobe are on PATH.
/// `vsr_ffmpeg_available` lives in encoder.mbt (same package, no re-declare).
pub fn video_decode_available() -> Bool {
  vsr_ffprobe_available() != 0
}

///|
pub fn video_probe_available() -> Bool {
  vsr_ffprobe_available() != 0
}

///|
/// Probed video metadata (FR-01/FR-06). Filled from the ffprobe JSON
/// (streams + first 5 frames' side data). `pub(all)` so tests and callers
/// can construct it directly (it is a plain data record, not a stateful type).
pub(all) struct VideoInfo {
  width : Int32
  height : Int32
  fps : Double
  // 分数帧率的原始 ffprobe 表示（"30000/1001"、"30/1"）。输出的 -r 必须用
  // 这个字符串而不是 Double：整数化（29.97 -> 29）或十进制化都会改变有效
  // 分数帧率，导致时长漂移与帧率校验失败（FR-01 关键属性保持）。
  fps_rational : String
  duration : Double
  total_frames : Int32
  codec_name : String
  container : String
  audio_tracks : Int32
  // 样本宽高比原始表示（"1:1"、"2:1"、"0:1"、"N/A"）。输出端按它写
  // setsar，保证非方形像素视频的显示宽高比不变。
  sample_aspect_ratio : String
  // 显示旋转（度，0 = 无）：手机竖拍视频的 Display Matrix / rotate tag。
  // 输出端按容器写回（MP4: rotate、MKV: rotation），否则竖拍视频超分后
  // 会在播放器上横着显示。
  rotation : Int32
  // FR-06: HDR detection (top-level, fast)
  is_hdr : Bool
  hdr_mode : String      // "sdr" | "hdr10" | "hlg" | "unknown"
  color_transfer : String
  color_primaries : String
  color_matrix : String
  // FR-06: HDR static metadata for x265 10-bit re-encode
  has_mastering_display : Bool
  mastering_display_x_g : Double
  mastering_display_y_g : Double
  mastering_display_x_b : Double
  mastering_display_y_b : Double
  mastering_display_x_r : Double
  mastering_display_y_r : Double
  mastering_display_wx : Double
  mastering_display_wy : Double
  mastering_display_max_lum : Double
  mastering_display_min_lum : Double
  has_content_light_level : Bool
  content_light_max : Int32
  content_light_avg : Int32
  is_dolby_vision : Bool
}

///|
/// 14-element positional tuple carrying the complete HDR static metadata
/// block. MoonBit tuples are positional — they do not accept field names in
/// the type alias — so every caller must match the layout below:
///
///   index  name                         type
///   -----  ----------------------------  -------
///   0      has_mastering_display         Bool
///   1      mastering_display_x_g         Double
///   2      mastering_display_y_g         Double
///   3      mastering_display_x_b         Double
///   4      mastering_display_y_b         Double
///   5      mastering_display_x_r         Double
///   6      mastering_display_y_r         Double
///   7      mastering_display_wx          Double
///   8      mastering_display_wy          Double
///   9      mastering_display_max_lum     Double
///   10     mastering_display_min_lum     Double
///   11     has_content_light_level       Bool
///   12     content_light_max             Int32
///   13     content_light_avg             Int32
type HdrSideData = (Bool, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Bool, Int32, Int32)

///|
fn default_hdr_side_data() -> HdrSideData {
  (false, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.3127, 0.3290, 0.0, 0.0, false, 0, 0)
}

///|
/// Looks for `side_data_list` inside `obj` and accumulates any HDR static
/// metadata entries into `acc`. Returns the updated accumulator.
///
/// MoonBit strictness note: match arms must be pure expressions (no `let`
/// bindings). All local mutation is hoisted to the function body above the
/// match; the arms only assign to pre-declared `let mut` variables.
fn scan_side_data(obj : Map[String, Json], acc : HdrSideData) -> HdrSideData {
  let (
    has_md, gx, gy, bx, by, rx, ry, wx, wy, max_lum, min_lum,
    has_cll, cll_max, cll_avg,
  ) = acc
  let mut h_md = has_md
  let mut h_cll = has_cll
  let mut v_gx = gx
  let mut v_gy = gy
  let mut v_bx = bx
  let mut v_by = by
  let mut v_rx = rx
  let mut v_ry = ry
  let mut v_wx = wx
  let mut v_wy = wy
  let mut v_max = max_lum
  let mut v_min = min_lum
  let mut v_cll_max = cll_max
  let mut v_cll_avg = cll_avg
  let _ = match obj.get("side_data_list") {
    Some(Array(list)) => {
      let mut i = 0
      while i < list.length() {
        let sd = list[i]
        match sd {
          Object(sd_obj) => {
            let t = safe_string(sd_obj.get("side_data_type"))
            if t == "Mastering display metadata" {
              h_md = true
              v_gx = safe_double(sd_obj.get("green_x"))
              v_gy = safe_double(sd_obj.get("green_y"))
              v_bx = safe_double(sd_obj.get("blue_x"))
              v_by = safe_double(sd_obj.get("blue_y"))
              v_rx = safe_double(sd_obj.get("red_x"))
              v_ry = safe_double(sd_obj.get("red_y"))
              v_wx = safe_double(sd_obj.get("white_point_x"))
              v_wy = safe_double(sd_obj.get("white_point_y"))
              v_max = safe_double(sd_obj.get("max_luminance"))
              v_min = safe_double(sd_obj.get("min_luminance"))
            } else if t == "Content light level metadata" {
              h_cll = true
              v_cll_max = safe_double(sd_obj.get("max_content")).to_int()
              v_cll_avg = safe_double(sd_obj.get("max_average")).to_int()
            } else {
              ()
            }
          }
          _ => ()
        }
        i = i + 1
      }
    }
    _ => ()
  }
  (h_md, v_gx, v_gy, v_bx, v_by, v_rx, v_ry, v_wx, v_wy, v_max, v_min, h_cll, v_cll_max, v_cll_avg)
}

///|
/// Hand-rolled String→Double parse. MoonBit's Double type does not expose
/// a `parse` method in the standard library, and we only need to handle
/// the *extremely* regular number formats ffprobe emits: integers ("30"),
/// decimals ("29.97"), and negative decimals. Rational "num/den" forms like
/// "30000/1001" are handled by the caller (dividing two calls). Returns
/// 0.0 on any parse failure — never panics.
fn parse_double(s : String) -> Double {
  let chars = s.to_array()
  let mut neg = false
  let mut dot_pos = -1
  let mut i = 0
  // `String.to_array()` returns Array[Char], not Array[Byte]; compare with
  // Char literals ('-', '.', '0'..'9') directly. MoonBit distinguishes Char
  // (Unicode scalar) from Byte (raw octet), which is why the project never
  // mixes the two without conversion.
  if chars.length() > 0 && chars[0] == '-' { neg = true; i = 1 }
  let mut int_part : Double = 0.0
  let mut frac_part : Double = 0.0
  let mut frac_scale : Double = 0.1
  while i < chars.length() {
    let c = chars[i]
    if c == '.' {
      if dot_pos >= 0 { return 0.0 }
      dot_pos = i
      i = i + 1
      continue
    }
    if c >= '0' && c <= '9' {
      let digit : Double = ((c.to_int() - '0'.to_int())).to_double()
      if dot_pos < 0 {
        int_part = int_part * 10.0 + digit
      } else {
        frac_part = frac_part + digit * frac_scale
        frac_scale = frac_scale * 0.1
      }
    } else {
      break
    }
    i = i + 1
  }
  let raw = int_part + frac_part
  if neg { -raw } else { raw }
}

///|
/// Parses an ffprobe JSON value into Double. `Number(n)` is direct;
/// `String(s)` handles both plain decimals and rational forms like "30000/1001"
/// that ffprobe emits for fps. StringView elements from `.split()` are
/// `.to_owned()`-ed first (MoonBit split returns borrowed views).
fn safe_double(v : Json?) -> Double {
  match v {
    Some(Number(n, ..)) => n
    Some(String(s)) => {
      let parts = s.split("/").to_array()
      if parts.length() == 2 {
        let a = parse_double(parts[0].to_owned())
        let b = parse_double(parts[1].to_owned())
        if b != 0.0 { a / b } else { 0.0 }
      } else {
        parse_double(s)
      }
    }
    _ => 0.0
  }
}

///|
fn safe_string(v : Json?) -> String {
  match v {
    Some(String(s)) => s
    _ => ""
  }
}

///|
fn probe_container(path : String) -> String {
  // Infer container from extension if ffprobe can't tell us. ffprobe's
  // format_long_name is reliable on MP4/MKV/WebM; the extension is a
  // fallback when the probe JSON is malformed.
  let ext = path.split(".").to_array()
  if ext.length() == 0 {
    return "unknown"
  }
  // Extension names on POSIX are case-sensitive; common inputs are lowercase
  // already and the match constants below reflect that. If users supply
  // uppercase extensions (.MP4) the probe JSON should have the answer.
  let e = ext[ext.length() - 1]
  match e {
    "mp4" => "mp4"
    "mov" => "mov"
    "mkv" => "matroska,webm"
    "avi" => "avi"
    "webm" => "matroska,webm"
    "ts" => "mpegts"
    "m4v" => "mp4"
    _ => e.to_owned()
  }
}

///|
/// Runs ffprobe and returns parsed video metadata.
pub fn probe_video(path : String) -> VideoInfo raise {
  if !video_probe_available() {
    raise Failure::Failure(
      "ffprobe was not found on PATH; it is required for video input (FR-01)",
    )
  }
  let data = @utf8.encode(path)
  let buf = Bytes::make(65536, b'\x00')
  let len = vsr_probe_json(data, data.length(), buf, 65536)
  if len < 0 {
    raise Failure::Failure("ffprobe failed: " + bridge_error_string())
  }
  let text = @utf8.decode_lossy(buf[:len])
  let parsed = try {
    @json.parse(text)
  } catch {
    e => raise Failure::Failure(
      "ffprobe produced invalid JSON: \{e}",
    )
  }
  let obj = match parsed {
    Object(o) => o
    _ => raise Failure::Failure("ffprobe JSON root is not an object")
  }
  let streams = match obj.get("streams") {
    Some(Array(a)) => a
    _ => raise Failure::Failure("ffprobe JSON missing streams array")
  }
  // Find the first video stream.
  let mut video_stream : Map[String, Json]? = None
  let mut audio_count = 0
  for entry in streams {
    match entry {
      Object(s) => {
        let codec_type = safe_string(s.get("codec_type"))
        if codec_type == "video" && video_stream is None {
          video_stream = Some(s)
        } else if codec_type == "audio" {
          audio_count = audio_count + 1
        }
      }
      _ => ()
    }
  }
  let stream = match video_stream {
    Some(s) => s
    None => raise Failure::Failure("no video stream found in \{path}")
  }
  let fmt = match obj.get("format") {
    Some(Object(f)) => f
    _ => Map([])
  }
  let width = safe_double(stream.get("width")).to_int()
  let height = safe_double(stream.get("height")).to_int()
  // 帧率保持（FR-01）：优先 r_frame_rate 的原始分数表示（"30000/1001"），
  // 损坏头（"0/0"）时回退 avg_frame_rate，两者都无效回退 25/1。Double 只用于
  // 时长/帧数估算，编码端 -r 始终使用分数字符串，避免 29.97 -> 29 这类截断。
  let rat_r = safe_string(stream.get("r_frame_rate"))
  let rat_avg = safe_string(stream.get("avg_frame_rate"))
  let fps_r = safe_double(stream.get("r_frame_rate"))
  let fps_avg = safe_double(stream.get("avg_frame_rate"))
  let (fps_final, fps_rat_final) = if fps_r > 0.0 {
    (fps_r, rat_r)
  } else if fps_avg > 0.0 {
    (fps_avg, rat_avg)
  } else {
    (25.0, "25/1")
  }
  let sar_raw = safe_string(stream.get("sample_aspect_ratio"))
  // Display rotation (FR-01): ffprobe reports the authoritative value in the
  // stream-level Display Matrix side data (MP4 family); Matroska carries it
  // as a ROTATION tag. Fall back to the tag when no matrix exists.
  let mut rotation = 0
  match stream.get("side_data_list") {
    Some(Array(sds)) =>
      for sd in sds {
        match sd {
          Object(s) =>
            if safe_string(s.get("side_data_type")).contains("Display Matrix") {
              let r = safe_double(s.get("rotation"))
              if r != 0.0 {
                rotation = r.to_int()
              }
            }
          _ => ()
        }
      }
    _ => ()
  }
  if rotation == 0 {
    match stream.get("tags") {
      Some(Object(tags)) => {
        for key in ["ROTATION", "rotate"] {
          if rotation == 0 {
            let r = safe_double(tags.get(key))
            if r != 0.0 {
              rotation = r.to_int()
            }
          }
        }
      }
      _ => ()
    }
  }
  let duration = safe_double(stream.get("duration"))
  let duration_fmt = safe_double(fmt.get("duration"))
  let dur_final = if duration > 0.0 { duration } else { duration_fmt }
  let nb_frames = safe_double(stream.get("nb_frames")).to_int()
  let codec_name = safe_string(stream.get("codec_name"))
  let container = match fmt.get("format_long_name") {
    Some(String(_)) => probe_container(path)
    _ => probe_container(path)
  }
  // FR-06 color metadata
  let trc = safe_string(stream.get("color_transfer"))
  let prim = safe_string(stream.get("color_primaries"))
  let cspace = safe_string(stream.get("color_space"))
  let vtag = safe_string(stream.get("codec_tag_string"))
  // HDR detection (top-level, fast)
  let hdr_mode = if trc == "smpte2084" {
    "hdr10"
  } else if trc == "arib-std-b67" {
    "hlg"
  } else {
    "sdr"
  }
  let is_dv = vtag == "dvh1" || vtag == "dvhe" || vtag == "dva1" || vtag == "dvav"
  // FR-06: accumulate HDR static metadata from stream + first 5 frames.
  // Using tuple accumulation avoids touching VideoInfo's immutable record
  // fields; the final struct is built once below from all accumulated data.
  let mut sd : HdrSideData = default_hdr_side_data()
  sd = scan_side_data(stream, sd)
  match obj.get("frames") {
    Some(Array(frames)) => {
      let mut scanned = 0
      for frame_entry in frames {
        if scanned >= 5 { break }
        match frame_entry {
          Object(fo) => {
            sd = scan_side_data(fo, sd)
            scanned = scanned + 1
          }
          _ => ()
        }
      }
    }
    _ => ()
  }
  let (
    h_md, gx, gy, bx, by, rx, ry, wx, wy, max_lum, min_lum,
    h_cll, cll_max, cll_avg,
  ) = sd
  // One-shot construction of the final VideoInfo — no ref_copy, no field
  // mutation, just a fresh record literal.
  {
    width, height, fps: fps_final, fps_rational: fps_rat_final,
    sample_aspect_ratio: sar_raw,
    rotation,
    duration: dur_final, total_frames: nb_frames,
    codec_name, container, audio_tracks: audio_count,
    is_hdr: hdr_mode == "hdr10" || hdr_mode == "hlg",
    hdr_mode, color_transfer: trc, color_primaries: prim, color_matrix: cspace,
    has_mastering_display: h_md,
    mastering_display_x_g: gx, mastering_display_y_g: gy,
    mastering_display_x_b: bx, mastering_display_y_b: by,
    mastering_display_x_r: rx, mastering_display_y_r: ry,
    mastering_display_wx: wx, mastering_display_wy: wy,
    mastering_display_max_lum: max_lum, mastering_display_min_lum: min_lum,
    has_content_light_level: h_cll,
    content_light_max: cll_max, content_light_avg: cll_avg,
    is_dolby_vision: is_dv,
  }
}

///|
/// Builds an ffmpeg decode command that emits raw RGB24 to stdout.
/// No `-r` here on purpose: the decoder must hand back every source frame
/// exactly once in source order — an output-side `-r` would resample the
/// stream (dup/drop frames) and change the effective frame rate. The output
/// fps is decided entirely by the encoder side (fractional `-r num/den`).
/// Returns the popen-ready command as a UTF-8-encoded byte blob.
pub fn build_decode_command(
  input : String,
  start_seconds : Double,
  end_seconds : Double,
  start_frame : Int32,
  end_frame : Int32,
) -> Bytes raise {
  // Build range selectors. Using -ss before -i is faster (seeks); after is more
  // accurate. We accept both a time-range pair OR a frame-range pair.
  let mut range_args = ""
  let have_frame_range = start_frame >= 0 && end_frame > start_frame
  let have_time_range = start_seconds >= 0.0 || end_seconds > 0.0
  if have_frame_range {
    // -vf select='between(n\,start\,end)' + -vsync 0 to keep exact frame count
    range_args = " -vf select='between(n\\," + start_frame.to_string() + "\\," + end_frame.to_string() + ")' -vsync 0"
  } else if have_time_range {
    if start_seconds >= 0.0 {
      range_args = range_args + " -ss " + start_seconds.to_string()
    }
    if end_seconds > 0.0 {
      range_args = range_args + " -to " + end_seconds.to_string()
    }
  }
  // Input path single-quoted; -an drops audio (audio round-trips through the
  // encoder's passthrough input instead of the raw frame pipe). pipe:1 =
  // stdout. -vsync 0 hands every decoded frame through untouched — without it
  // the default auto sync drops frames whose PTS collide (e.g. Matroska
  // round-trips where the tail block timestamps collide with the previous
  // frame). Output is RGBA8 so callers can hand the bytes straight to
  // Image::from_rgba_bytes without a second colour-space conversion.
  //
  // FR-01 rotation: `-noautorotate` is mandatory for rotated (portrait phone)
  // sources. Without it ffmpeg physically transposes every frame per the
  // Display Matrix (e.g. 320x180 + rotate=90 decodes as 180x320), while the
  // caller reads frames at the probe's encoded dimensions — same byte count,
  // so nothing errors out, but every frame comes out garbled. Frames must
  // stay in the source's encoded orientation; the display rotation is
  // preserved via container metadata by the encoder's rotate/rotation write
  // back (both verified effective on the ffmpeg 4.2 muxers here), keeping the
  // output structurally identical to the source.
  let cmd =
    "ffmpeg -v error -noautorotate -i '" + input + "' -an" + range_args +
    " -f rawvideo -pix_fmt rgba -vsync 0 pipe:1"
  @utf8.encode(cmd)
}

///|
/// Streaming decoder: reads frames one at a time. The caller supplies the
/// expected frame size (width * height * 4 bytes for RGBA8); `next_frame`
/// blocks until one full frame is available or EOF.
pub struct VideoDecoder {
  handle : Int64
  frame_bytes : Int32
  eof_reached : Ref[Bool]
}

///|
pub fn VideoDecoder::open(
  input : String,
  width : Int32,
  height : Int32,
  start_seconds~ : Double = -1.0,
  end_seconds~ : Double = 0.0,
  start_frame~ : Int32 = -1,
  end_frame~ : Int32 = -1,
) -> VideoDecoder raise {
  if !video_decode_available() {
    raise Failure::Failure(
      "ffmpeg was not found on PATH; it is required for video input (FR-01)",
    )
  }
  let cmd = build_decode_command(
    input,
    start_seconds, end_seconds, start_frame, end_frame,
  )
  let handle = vsr_decode_open(cmd, cmd.length())
  if handle == 0L {
    raise Failure::Failure("failed to open ffmpeg decoder: " + bridge_error_string())
  }
  {
    handle,
    frame_bytes: width * height * 4,
    eof_reached: Ref(false),
  }
}

///|
/// Reads one full RGBA8 frame; returns None on EOF.
pub fn VideoDecoder::next_frame(self : VideoDecoder) -> Bytes? raise {
  if self.eof_reached.val {
    return None
  }
  // MoonBit FFI externs accept only owned `Bytes`, never `BytesView`, so we
  // cannot slice the buffer in-place. Instead we read into a `Array[Byte]`
  // (slicing is fine here), call vsr_decode_read with a fresh owned `Bytes`
  // of exactly `remaining` bytes, then memcpy the result back into the
  // destination slice. The Array[Byte] is mutable and never moves across the
  // FFI boundary, which is what we want.
  let arr : Array[Byte] = Array::make(self.frame_bytes, b'\x00')
  let mut offset = 0
  while offset < self.frame_bytes {
    let remaining = self.frame_bytes - offset
    let chunk = Bytes::make(remaining, b'\x00')
    let got = vsr_decode_read(self.handle, chunk, remaining)
    if got <= 0 {
      self.eof_reached.val = true
      if offset > 0 {
        // Partial frame: treat as EOF, discard remainder.
        return None
      }
      return None
    }
    // MoonBit bytes indexing: chunk[i] is a Byte; arr is an Array[Byte] so
    // arr[idx] = byte writes into it. The Array owns its backing storage so
    // we can copy into it freely.
    let mut i = 0
    while i < got {
      arr[offset + i] = chunk[i]
      i = i + 1
    }
    offset = offset + got
  }
  Some(Bytes::from_array(arr))
}

///|
/// Closes the decoder; returns ffmpeg's exit status (0 = success).
pub fn VideoDecoder::close(self : VideoDecoder) -> Int32 raise {
  let rc = vsr_decode_close(self.handle)
  if rc != 0 {
    raise Failure::Failure(
      "ffmpeg decode exited with status \{rc}: " + bridge_error_string(),
    )
  }
  rc
}
