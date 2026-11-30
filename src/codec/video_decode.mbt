///|
/// FR-01/FR-02/FR-05/FR-06: video decode + probe bridge. Decodes video
/// containers (MP4/MOV/MKV/AVI/WebM) into raw RGB24 frame streams via an
/// ffmpeg subprocess popen pipe, and probes video metadata via ffprobe.
/// Everything MoonBit-side is built on top of the C bridge in
/// `ffmpeg_bridge.c`.

///|
extern "C" fn vsr_ffmpeg_available() -> Int32 = "vsr_ffmpeg_available"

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
pub fn video_decode_available() -> Bool {
  vsr_ffmpeg_available() != 0
}

///|
pub fn video_probe_available() -> Bool {
  vsr_ffprobe_available() != 0
}

///|
/// Probed video metadata (FR-01/FR-06). Filled from the ffprobe JSON
/// (streams + first 5 frames' side data).
pub struct VideoInfo {
  width : Int32
  height : Int32
  fps : Double
  duration : Double
  total_frames : Int32
  codec_name : String
  container : String
  audio_tracks : Int32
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
/// Collects side_data_list items from an ffprobe JSON object. Recognises the
/// two HDR static metadata types and fills the struct's fields.
fn scan_hdr_side_data(
  obj : Map[String, Json],
  v : VideoInfo,
) -> VideoInfo {
  let out = v.ref_copy()
  match obj.get("side_data_list") {
    Some(Array(list)) => {
      for sd in list {
        match sd {
          Object(sd_obj) => {
            let t = safe_string(sd_obj.get("side_data_type"))
            if t == "Mastering display metadata" {
              out.has_mastering_display = true
              out.mastering_display_x_g = safe_double(sd_obj.get("green_x"))
              out.mastering_display_y_g = safe_double(sd_obj.get("green_y"))
              out.mastering_display_x_b = safe_double(sd_obj.get("blue_x"))
              out.mastering_display_y_b = safe_double(sd_obj.get("blue_y"))
              out.mastering_display_x_r = safe_double(sd_obj.get("red_x"))
              out.mastering_display_y_r = safe_double(sd_obj.get("red_y"))
              out.mastering_display_wx = safe_double(sd_obj.get("white_point_x"))
              out.mastering_display_wy = safe_double(sd_obj.get("white_point_y"))
              out.mastering_display_max_lum = safe_double(sd_obj.get("max_luminance"))
              out.mastering_display_min_lum = safe_double(sd_obj.get("min_luminance"))
            } else if t == "Content light level metadata" {
              out.has_content_light_level = true
              out.content_light_max = safe_double(sd_obj.get("max_content")).to_int()
              out.content_light_avg = safe_double(sd_obj.get("max_average")).to_int()
            } else {
              ()
            }
          }
          _ => ()
        }
      }
    }
    _ => ()
  }
  out
}

///|
fn safe_double(v : Json?) -> Double {
  match v {
    Some(Number(n, ..)) => n
    Some(String(s)) => {
      // ffprobe sometimes returns fps as "30000/1001"
      let parts = s.split("/").to_array()
      if parts.length() == 2 {
        let a = try {
          parts[0].to_double()
        } catch {
          _ => 0.0
        }
        let b = try {
          parts[1].to_double()
        } catch {
          _ => 0.0
        }
        if b != 0.0 {
          a / b
        } else {
          0.0
        }
      } else {
        try { s.to_double() } catch { _ => 0.0 }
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
  // Infer container from extension if ffprobe can't tell us.
  let ext = path.split(".").to_array()
  if ext.length() == 0 {
    return "unknown"
  }
  let e = ext[ext.length() - 1].to_lowercase()
  match e {
    "mp4" => "mp4"
    "mov" => "mov"
    "mkv" => "matroska,webm"
    "avi" => "avi"
    "webm" => "matroska,webm"
    "ts" => "mpegts"
    "m4v" => "mp4"
    _ => e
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
  let fps = safe_double(stream.get("r_frame_rate"))
  let avg_fps = safe_double(stream.get("avg_frame_rate"))
  let fps_final = if fps > 0.0 { fps } else if avg_fps > 0.0 { avg_fps } else { 25.0 }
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
  // FR-06: build base struct, then layer HDR side data.
  let mut info : VideoInfo = {
    width, height, fps: fps_final,
    duration: dur_final, total_frames: nb_frames,
    codec_name, container, audio_tracks: audio_count,
    is_hdr: hdr_mode == "hdr10" || hdr_mode == "hlg",
    hdr_mode, color_transfer: trc, color_primaries: prim, color_matrix: cspace,
    has_mastering_display: false, mastering_display_x_g: 0.0, mastering_display_y_g: 0.0,
    mastering_display_x_b: 0.0, mastering_display_y_b: 0.0,
    mastering_display_x_r: 0.0, mastering_display_y_r: 0.0,
    mastering_display_wx: 0.3127, mastering_display_wy: 0.3290,
    mastering_display_max_lum: 0.0, mastering_display_min_lum: 0.0,
    has_content_light_level: false, content_light_max: 0, content_light_avg: 0,
    is_dolby_vision: is_dv,
  }
  // Stream-level side data (Matroska/WebM/MP4 carry HDR static metadata here).
  info = scan_hdr_side_data(stream, info)
  // Frame-level side data (some MOV/MP4 variants only put metadata on NALUs;
  // probe was asked for the first 5 frames).
  match obj.get("frames") {
    Some(Array(frames)) => {
      let mut scanned = 0
      for frame_entry in frames {
        if scanned >= 5 { break }
        match frame_entry {
          Object(fo) => {
            info = scan_hdr_side_data(fo, info)
            scanned = scanned + 1
          }
          _ => ()
        }
      }
    }
    _ => ()
  }
  info
}

///|
/// Builds an ffmpeg decode command that emits raw RGB24 to stdout.
/// `fps` overrides the native stream rate (used to match up with the output
/// pipeline). Returns the popen-ready command as a UTF-8-encoded byte blob.
pub fn build_decode_command(
  input : String,
  width : Int32,
  height : Int32,
  fps : Double,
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
  let fps_s = fps.to_string()
  // Input path single-quoted; -an drops audio (we handle audio separately if
  // needed via a second ffmpeg pass). pipe:1 = stdout. Output is RGBA8 so
  // callers can hand the bytes straight to Image::from_rgba_bytes without a
  // second colour-space conversion.
  let cmd =
    "ffmpeg -v error -i '" + input + "' -an" + range_args +
    " -f rawvideo -pix_fmt rgba -r " + fps_s + " pipe:1"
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
  fps : Double,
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
    input, width, height, fps,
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
  let buf = Bytes::make(self.frame_bytes, b'\x00')
  let mut total = 0
  while total < self.frame_bytes {
    let cap = self.frame_bytes - total
    let got = vsr_decode_read(self.handle, buf[total:], cap)
    if got <= 0 {
      self.eof_reached.val = true
      if total > 0 {
        // Partial frame: treat as EOF, discard remainder.
        return None
      }
      return None
    }
    total = total + got
  }
  Some(buf)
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
