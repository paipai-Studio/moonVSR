///|
/// FR-30: MP4/MKV output with H.264/H.265 encoding. Frames are streamed into
/// an ffmpeg subprocess (native-stub popen bridge) as rawvideo rgb24; ffmpeg
/// performs the actual encoding (libx264 / libx265) and muxing into the
/// container selected by the output extension (.mp4 / .mkv).

///|
extern "C" fn vsr_ffmpeg_available() -> Int32 = "vsr_ffmpeg_available"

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
/// True when the output path selects a muxable video container (.mp4/.mkv).
pub fn is_video_output(path : String) -> Bool {
  path.has_suffix(".mp4") || path.has_suffix(".mkv")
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
}

///|
/// Starts ffmpeg with a rawvideo rgb24 reader on stdin and the requested
/// codec/container on the output path. The container follows the extension
/// (.mp4 gets +faststart so players can start playback before the file is
/// fully downloaded); yuv420p keeps the pixel format widely decodable.
pub fn FfmpegEncoder::start(
  output : String,
  codec : Codec,
  fps : Int32,
  width : Int32,
  height : Int32,
) -> FfmpegEncoder raise {
  if width < 1 || height < 1 {
    raise Failure::Failure("video dimensions must be positive")
  }
  if fps < 1 || fps > 240 {
    raise Failure::Failure("fps must be within 1..240")
  }
  if !FfmpegEncoder::available() {
    raise Failure::Failure(
      "ffmpeg was not found on PATH; it is required for MP4/MKV output (FR-30)",
    )
  }
  let movflags = if output.has_suffix(".mp4") {
    " -movflags +faststart"
  } else {
    ""
  }
  let cmd =
    "ffmpeg -y -loglevel error -f rawvideo -pix_fmt rgb24 -s \{width}x\{height} -r \{fps} -i pipe:0 -c:v \{codec.ffmpeg_encoder()} -pix_fmt yuv420p\{movflags} \"\{output}\""
  let cmd_bytes = @utf8.encode(cmd)
  let handle = vsr_ffmpeg_open(cmd_bytes, cmd_bytes.length())
  if handle == 0L {
    raise Failure::Failure("failed to start ffmpeg: " + codec_error_string())
  }
  { handle, width, height, frames: Ref(0), output, codec }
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
pub fn FfmpegEncoder::finish(self : FfmpegEncoder) -> Int32 raise {
  let rc = vsr_ffmpeg_finish(self.handle)
  if rc != 0 {
    raise Failure::Failure(
      "ffmpeg encoding failed for \{self.output}: " + codec_error_string(),
    )
  }
  self.frames.val
}

///|
pub fn FfmpegEncoder::describe(self : FfmpegEncoder) -> String {
  "\{self.codec.label()} \{self.output} (\{self.width}x\{self.height})"
}
