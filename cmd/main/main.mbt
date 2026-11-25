///|
fn usage() -> String {
  let text =
    #|moonVSR - GPU video super-resolution powered by MoonBit + WebGPU compute
    #|
    #|commands:
    #|  probe                                   print CUDA / WebGPU device status
    #|  upscale --in <in.ppm> --out <out.ppm>   super-resolve a single PPM frame
#|  upscale --in-dir <dir> --out-dir <dir>  process a numbered PPM frame sequence
#|          [--scale 2] [--sharpen 0.6] [--temporal 0.2] [--window 3] [--quiet]
#|          [--engine auto|cuda|webgpu]   --window: 1/3/5/7 (causal temporal window;
#|          sequence heads shrink the window when history is short)
    #|  upscale --in-raw <frames> --raw-format <fmt> --width W --height H --out-dir <dir>
    #|          <fmt>: rgb24|bgr24|rgba|bgra|yuv420p|yuv422p|yuv444p|nv12
    #|          [--color-matrix bt601|bt709] [--color-range limited|full] [--limit N]
    #|  bench [--width 320] [--height 180] [--scale 2] [--iters 10]
    #|
    #|video pipeline: tools/ffmpeg_vsr.sh <in.mp4> <out.mp4> <scale>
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
  let mut value = 0.0
  let mut fractional = false
  let mut scale = 1.0
  let mut digits = 0
  while i < n {
    let c = s.unsafe_get(i).to_int()
    if c == 46 {
      fractional = true
    } else if c >= 48 && c <= 57 {
      let d = (c - 48).to_double()
      if fractional {
        scale = scale * 0.1
        value = value + d * scale
      } else {
        value = value * 10.0 + d
      }
      digits = digits + 1
    } else {
      raise Failure::Failure("invalid number: " + s)
    }
    i = i + 1
  }
  if digits == 0 {
    raise Failure::Failure("invalid number: " + s)
  }
  value * sign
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
fn double_flag(
  args : Array[String],
  name : String,
  fallback : Double,
) -> Double raise {
  match flag_value(args, name) {
    Some(v) => parse_double(v)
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
enum Processor {
  Cuda(@cuda.CudaUpscaler)
  WebGpu(@gpu.GpuUpscaler)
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
      )
    WebGpu(upscaler) => upscaler.process(image, options)
  }
}

///|
fn Processor::reset_temporal(self : Processor) -> Unit {
  match self {
    Cuda(upscaler) => upscaler.reset_temporal()
    WebGpu(upscaler) => upscaler.reset_temporal()
  }
}

///|
fn Processor::release(self : Processor) -> Unit {
  match self {
    Cuda(upscaler) => upscaler.release()
    WebGpu(upscaler) => upscaler.release()
  }
}

///|
fn requested_engine(args : Array[String]) -> String {
  match flag_value(args, "--engine") {
    Some(v) => v
    None => "auto"
  }
}

///|
fn create_processor(args : Array[String]) -> Processor raise {
  let engine = requested_engine(args)
  if engine == "cuda" || engine == "auto" {
    if @cuda.CudaUpscaler::available() {
      let upscaler = @cuda.CudaUpscaler::create()
      println("device  : " + upscaler.describe())
      return Cuda(upscaler)
    } else if engine == "cuda" {
      raise Failure::Failure(
        "CUDA is not usable: " + @cuda.CudaUpscaler::last_error(),
      )
    }
  }
  if engine == "webgpu" || engine == "auto" {
    let ctx = @gpu.GpuContext::create()
    println("device  : " + ctx.describe())
    return WebGpu(@gpu.GpuUpscaler::create(ctx))
  }
  raise Failure::Failure("unknown engine: " + engine)
}

///|
fn run_probe() -> Unit raise {
  if @cuda.CudaUpscaler::available() {
    let cuda = @cuda.CudaUpscaler::create()
    println("cuda    : " + cuda.describe() + "  [available]")
  } else {
    println("cuda    : unavailable (" + @cuda.CudaUpscaler::last_error() + ")")
  }
  let ctx = @gpu.GpuContext::create()
  println("webgpu  : " + ctx.describe())
  ctx.release()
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
fn run_upscale_raw(args : Array[String]) -> Unit raise {
  let input = required_flag(args, "--in-raw")
  let output_dir = required_flag(args, "--out-dir")
  let raw_name = required_flag(args, "--raw-format")
  let raw = @core.RawFormat::from_name(raw_name)
  let width = int_flag(args, "--width", 0)
  let height = int_flag(args, "--height", 0)
  if width <= 0 || height <= 0 {
    raise Failure::Failure("--width and --height are required for raw input")
  }
  let scale = int_flag(args, "--scale", 2)
  let sharpen = double_flag(args, "--sharpen", 0.6)
  let temporal = double_flag(args, "--temporal", 0.0)
  let window = int_flag(args, "--window", 3)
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
  let data = @fs.read_file(input)
  let total = @core.raw_frame_count(raw, data, width, height)
  let frame_size = raw.frame_size(width, height)
  let count = if limit > 0 && limit < total { limit } else { total }
  println(
    "input   : \{input} (\{total} raw frames, \{width}x\{height}, scale x\{scale})",
  )
  println("raw     : \{raw_name} / matrix=\{matrix_name} / range=\{range_name}")
  if temporal > 0.0 && window > 1 {
    println(
      "temporal: window=\{window} (history up to \{(window - 1) / 2} frames, edge policy: shrink window at sequence head)",
    )
  }
  if !@fs.path_exists(output_dir) {
    @fs.create_dir(output_dir)
  }
  let processor = create_processor(args)
  let options = @gpu.UpscaleOptions::new(scale~, sharpen~, temporal~, window~)
  let started = @env.now()
  for i in 0..<count {
    let frame_started = @env.now()
    let frame = @core.decode_raw_frame(
      raw,
      data,
      i * frame_size,
      width,
      height,
      matrix,
      range,
    )
    let result = processor.process(frame, options)
    let ppm = @core.encode_ppm(result)
    @fs.write_bytes_to_file(
      output_dir + "/out_" + zero_pad(i, 6) + ".ppm",
      Bytes::from_array(ppm[:]),
    )
    let frame_ms = @env.now() - frame_started
    println("frame \{i + 1}/\{count} | \{frame_ms} ms | raw -> ppm")
  }
  let elapsed = @env.now() - started
  println(
    "summary : \{count} frames | total \{elapsed} ms | out \{output_dir}",
  )
  processor.release()
}

///|
fn run_upscale(args : Array[String]) -> Unit raise {
  let input = required_flag(args, "--in")
  let output = required_flag(args, "--out")
  let scale = int_flag(args, "--scale", 2)
  let sharpen = double_flag(args, "--sharpen", 0.6)
  let temporal = double_flag(args, "--temporal", 0.0)
  let window = int_flag(args, "--window", 3)
  let image = @core.parse_ppm(@fs.read_file(input))
  if window != 1 {
    println(
      "temporal: single-frame input has no history, window \{window} falls back to 1",
    )
  }
  println(
    "input   : " +
    input +
    " (" +
    image.width.to_string() +
    "x" +
    image.height.to_string() +
    ")",
  )
  let processor = create_processor(args)
  let started = @env.now()
  let result = processor.process(
    image,
    @gpu.UpscaleOptions::new(scale~, sharpen~, temporal~, window~),
  )
  let elapsed = @env.now() - started
  let ppm = @core.encode_ppm(result)
  @fs.write_bytes_to_file(output, Bytes::from_array(ppm[:]))
  println(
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
  let output_dir = required_flag(args, "--out-dir")
  let scale = int_flag(args, "--scale", 2)
  let sharpen = double_flag(args, "--sharpen", 0.6)
  let temporal = double_flag(args, "--temporal", 0.2)
  let window = int_flag(args, "--window", 3)
  let files : Array[String] = []
  for name in @fs.read_dir(input_dir) {
    if name.has_suffix(".ppm") {
      files.push(name)
    }
  }
  files.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  println("frames  : \{files.length()} PPM files from \{input_dir}")
  let processor = create_processor(args)
  if !@fs.path_exists(output_dir) {
    @fs.create_dir(output_dir)
  }
  let options = @gpu.UpscaleOptions::new(scale~, sharpen~, temporal~, window~)
  if temporal > 0.0 && window > 1 {
    println(
      "temporal: window=\{window} (history up to \{(window - 1) / 2} frames, edge policy: shrink window at sequence head)",
    )
  }
  let quiet = match flag_value(args, "--quiet") {
    Some(_) => true
    None => false
  }
  let total = files.length()
  let started = @env.now()
  let mut done = 0
  let mut total_ms : UInt64 = 0UL
  let mut min_ms : UInt64 = 0UL
  let mut max_ms : UInt64 = 0UL
  for name in files {
    let frame_started = @env.now()
    let image = @core.parse_ppm(@fs.read_file(input_dir + "/" + name))
    let result = processor.process(image, options)
    let ppm = @core.encode_ppm(result)
    @fs.write_bytes_to_file(output_dir + "/" + name, Bytes::from_array(ppm[:]))
    let frame_ms = @env.now() - frame_started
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
      let avg_ms = (elapsed.to_double() / done.to_double()).to_int()
      let eta_s = (total - done) * avg_ms / 1000
      println(
        "frame \{done}/\{total} | \{frame_ms} ms | avg \{avg_ms} ms | eta \{eta_s} s",
      )
    }
  }
  let elapsed = @env.now() - started
  let avg_total = if done > 0 { total_ms / done.to_uint64() } else { 0UL }
  let fps = if elapsed > 0UL {
    done.to_double() * 1000.0 / elapsed.to_double()
  } else {
    0.0
  }
  println(
    "summary : \{done} frames | total \{elapsed} ms | avg \{avg_total} ms | min \{min_ms} ms | max \{max_ms} ms | \{fps.to_int()} fps | scale x\{scale}",
  )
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
  let scale = int_flag(args, "--scale", 2)
  let iters = int_flag(args, "--iters", 10)
  let sharpen = double_flag(args, "--sharpen", 0.6)
  let temporal = double_flag(args, "--temporal", 0.0)
  let window = int_flag(args, "--window", 3)
  let frame = synthetic_frame(width, height)
  let processor = create_processor(args)
  let options = @gpu.UpscaleOptions::new(scale~, sharpen~, temporal~, window~)
  ignore(processor.process(frame, options))
  processor.reset_temporal()
  let started = @env.now()
  for _ in 0..<iters {
    ignore(processor.process(frame, options))
  }
  let elapsed = @env.now() - started
  let per_frame = elapsed.to_double() / iters.to_double()
  let fps = if per_frame > 0.0 { 1000.0 / per_frame } else { 0.0 }
  println(
    "\{width}x\{height} -> \{width * scale}x\{height * scale} | scale x\{scale} | \{iters} frames in \{elapsed} ms | \{per_frame} ms/frame | \{fps} fps",
  )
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
  try {
    if command == "probe" {
      run_probe()
    } else if command == "upscale" {
      match flag_value(args, "--in-raw") {
        Some(_) => run_upscale_raw(args)
        None =>
          match flag_value(args, "--in-dir") {
            Some(_) => run_upscale_dir(args)
            None => run_upscale(args)
          }
      }
    } else if command == "bench" {
      run_bench(args)
    } else {
      println(usage())
    }
  } catch {
    e => {
      println("error: " + "\{e}")
      @env.exit(1)
    }
  }
}
