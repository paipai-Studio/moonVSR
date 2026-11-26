///|
/// FR-26: Wasm entry for the trimmed super-resolution pipeline. Runs under
/// a Wasm runtime (moonrun / Node + WASI shims) with the pure-MoonBit
/// packages only (core + infer): the moonvsr-sample-model is loaded through
/// the unified inference adapter (FR-20/22) and a short PPM frame sequence
/// (a short-video clip) is super-resolved frame by frame. No CUDA, no
/// WebGPU, no ONNX - the native-only packages stay out of the Wasm build.

///|
fn usage() -> String {
  let text =
    #|moonVSR wasm - trimmed pipeline under a Wasm runtime (FR-26)
    #|
    #|usage:
    #|  <wasm> <model.json> --in-dir <dir> --out-dir <dir> [--precision fp32|fp16|int8]
    #|
    #|  Reads every *.ppm frame from --in-dir (sorted), super-resolves it
    #|  with the moonvsr-sample-model through the unified inference adapter
    #|  and writes same-named PPM frames (with a precision tag header) to
    #|  --out-dir.
  "" + text
}

///|
fn flag_value(args : Array[String], name : String) -> String? {
  let n = args.length()
  let m = name.length()
  let mut i = 0
  while i < n - 1 {
    if args[i] == name {
      return Some(args[i + 1])
    }
    i = i + 1
  }
  let _ = m
  None
}

///|
fn required_flag(args : Array[String], name : String) -> String raise {
  match flag_value(args, name) {
    Some(v) => v
    None => raise Failure::Failure("\{name} is required")
  }
}

///|
fn main {
  let args = @env.args()
  try {
    run_pipeline(args)
  } catch {
    e => {
      println("error: \{e}")
      @env.exit(1)
    }
  }
}

///|
fn run_pipeline(args : Array[String]) -> Unit raise {
  if args.length() < 2 {
    println(usage())
    return
  }
  let model_path = args[1]
  let in_dir = required_flag(args, "--in-dir")
  let out_dir = required_flag(args, "--out-dir")
  let precision = @infer.Precision::parse(
    match flag_value(args, "--precision") {
      Some(v) => v
      None => "fp32"
    },
  )
  let adapter : &@infer.InferenceAdapter = @infer.SampleAdapter::create_with_precision(
    precision,
  )
  let handle = adapter.load_model(model_path)
  if !@fs.path_exists(out_dir) {
    @fs.create_dir(out_dir)
  }
  let files : Array[String] = []
  for name in @fs.read_dir(in_dir) {
    if name.has_suffix(".ppm") {
      files.push(name)
    }
  }
  files.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  let total = files.length()
  println("wasm    : moonvsr trimmed pipeline (FR-26)")
  println("model   : \{handle.name} (moonvsr-sample-model)")
  println("precision: \{precision.describe()}")
  println("frames  : \{total} PPM files from \{in_dir}")
  let tag = "precision=\{precision.label()}"
  let started = @env.now()
  for i in 0..<total {
    let name = files[i]
    let frame_started = @env.now()
    let img = @core.parse_ppm(@fs.read_file(in_dir + "/" + name))
    let input = @infer.image_to_tensor(img)
    adapter.set_input(handle, @infer.SAMPLE_INPUT_NAME, input)
    let outputs = adapter.run(handle)
    if outputs.length() == 0 {
      raise Failure::Failure("adapter returned no output tensors")
    }
    let result = @infer.tensor_to_image(outputs[0])
    let ppm = @core.encode_ppm_with_tag(result, tag)
    @fs.write_bytes_to_file(out_dir + "/" + name, Bytes::from_array(ppm[:]))
    let ms = @env.now() - frame_started
    println(
      "frame \{i + 1}/\{total} | \{img.width}x\{img.height} -> \{result.width}x\{result.height} | \{ms} ms",
    )
  }
  let elapsed = @env.now() - started
  println("summary : \{total} frames | total \{elapsed} ms | out \{out_dir}")
}
