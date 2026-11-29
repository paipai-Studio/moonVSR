///|
/// FR-54: minimal runnable example for the moonVSR SDK. It loads one model
/// and super-resolves either a single PPM frame (`--in/--out`) or a PPM
/// directory (`--in-dir/--out-dir`) without invoking the CLI.
///
///   moon run examples/sdk_upscale -- \
///     --model fixtures/models/sample_unsharp_v1.json \
///     --in frame.ppm --out out.ppm
///|
fn usage() -> String {
  "usage: sdk_upscale --model <model.json|model.onnx> (--in <in.ppm> --out <out.ppm> | --in-dir <dir> --out-dir <dir>) [--precision fp32|fp16|int8] [--scale N]"
}

///|
fn flag_value(args : Array[String], name : String) -> String? {
  let mut i = 1
  while i + 1 < args.length() {
    if args[i] == name {
      return Some(args[i + 1])
    }
    i = i + 1
  }
  None
}

///|
fn parse_scale(s : String) -> Int32 raise {
  if s.length() == 0 {
    raise Failure::Failure("invalid --scale: \{s}")
  }
  let mut value = 0
  for i in 0..<s.length() {
    let c = s.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      raise Failure::Failure("invalid --scale: \{s}")
    }
    value = value * 10 + (c - 48)
  }
  if value < 1 {
    raise Failure::Failure("invalid --scale: \{s}")
  }
  value
}

///|
fn required(args : Array[String], name : String) -> String raise {
  match flag_value(args, name) {
    Some(v) => v
    None =>
      raise Failure::Failure(
        "missing \{name}\n\{usage()}",
      )
  }
}

///|
fn main {
  let args = @env.args()
  let result = try {
    let model_path = required(args, "--model")
    let precision = match flag_value(args, "--precision") {
      Some(v) => @infer.Precision::parse(v)
      None => @infer.Precision::fp32()
    }
    match (flag_value(args, "--in"), flag_value(args, "--out")) {
      (Some(input), Some(output)) => {
        let scale = match flag_value(args, "--scale") {
          Some(v) => parse_scale(v)
          None => 0
        }
        println("sdk     : \{model_path} (\{precision.describe()})")
        let image = @core.parse_ppm(@fs.read_file(input))
        let session = @sdk.Session::open(model_path, precision)
        println("adapter : \{session.describe()}")
        let result = if scale > 0 {
          session.upscale_checked(image, scale)
        } else {
          session.upscale(image)
        }
        session.release()
        let ppm = @core.encode_ppm(result)
        @fs.write_bytes_to_file(output, Bytes::from_array(ppm[:]))
        println(
          "frame   : \{input} (\{image.width}x\{image.height}) -> \{output} (\{result.width}x\{result.height})",
        )
        0
      }
      (None, None) => {
        let input_dir = required(args, "--in-dir")
        let output_dir = required(args, "--out-dir")
        let frames = @sdk.upscale_dir(model_path, input_dir, output_dir, precision)
        println("dir     : \{frames} frames \{input_dir} -> \{output_dir}")
        0
      }
      _ => raise Failure::Failure(
        "--in/--out must be given together (or use --in-dir/--out-dir)\n\{usage()}",
      )
    }
  } catch {
    e => {
      println("error: \{e}")
      1
    }
  }
  @env.exit(result)
}