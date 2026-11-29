///|
/// FR-54: small, dependency-light SDK for embedding moonVSR's inference core
/// in another MoonBit program. A `Session` owns one loaded model and can
/// super-resolve frames in memory or whole PPM directories, without going
/// through the CLI, subprocesses or the HTTP API.

///|
/// One loaded model plus the adapter-specific binding needed to run it.
/// `release()` is idempotent so callers can use it from error paths.
pub struct Session {
  adapter : &@infer.InferenceAdapter
  handle : @infer.ModelHandle
  input_name : String
  nchw : Bool
  precision : @infer.Precision
  model_path : String
  detail : String
  released : @ref.Ref[Bool]
}

///|
/// Opens a model file. `.onnx` uses the ONNX adapter (NCHW, version and IO
/// shapes validated at load); anything else uses the sample JSON adapter
/// (NHWC). `precision` selects fp32/fp16/int8 from load through execution.
pub fn Session::open(
  model_path : String,
  precision : @infer.Precision,
) -> Session raise {
  if model_path.has_suffix(".onnx") {
    let concrete = @onnx.OnnxAdapter::create_with_precision(precision)
    let adapter : &@infer.InferenceAdapter = concrete
    let handle = adapter.load_model(model_path)
    let summary = try! concrete.model_summary(handle)
    let io = try! concrete.io_summary(handle)
    let input_name = try! concrete.primary_input_name(handle)
    {
      adapter,
      handle,
      input_name,
      nchw: true,
      precision,
      model_path,
      detail: "\{summary} | \{io}",
      released: @ref.Ref(false),
    }
  } else {
    let concrete = @infer.SampleAdapter::create_with_precision(precision)
    let adapter : &@infer.InferenceAdapter = concrete
    let handle = adapter.load_model(model_path)
    {
      adapter,
      handle,
      input_name: @infer.SAMPLE_INPUT_NAME,
      nchw: false,
      precision,
      model_path,
      detail: "\{handle.name} (moonvsr-sample-model)",
      released: @ref.Ref(false),
    }
  }
}

///|
/// Convenience constructor for the default fp32 path.
pub fn Session::open_fp32(model_path : String) -> Session raise {
  Session::open(model_path, @infer.Precision::fp32())
}

///|
/// Runs one frame through the loaded model and returns the super-resolved
/// image. The session may be reused for any number of frames.
pub fn Session::upscale(
  self : Session,
  image : @core.Image,
) -> @core.Image raise {
  if self.released.val {
    raise Failure::Failure("SDK session for \{self.model_path} is already released")
  }
  let input = if self.nchw {
    @onnx.image_to_tensor_nchw(image)
  } else {
    @infer.image_to_tensor(image)
  }
  self.adapter.set_input(self.handle, self.input_name, input)
  let outputs = self.adapter.run(self.handle)
  if outputs.length() == 0 {
    raise Failure::Failure("SDK session for \{self.model_path} returned no output tensor")
  }
  if self.nchw {
    @onnx.tensor_to_image_nchw(outputs[0])
  } else {
    @infer.tensor_to_image(outputs[0])
  }
}

///|
/// Same as `upscale`, but checks that the model produced `input.width *
/// scale` by `input.height * scale` and fails with both sizes otherwise.
pub fn Session::upscale_checked(
  self : Session,
  image : @core.Image,
  scale : Int32,
) -> @core.Image raise {
  let result = self.upscale(image)
  let expect_w = image.width * scale
  let expect_h = image.height * scale
  if result.width != expect_w || result.height != expect_h {
    raise Failure::Failure(
      "SDK model output \{result.width}x\{result.height} does not match scale x\{scale} of the \{image.width}x\{image.height} input",
    )
  }
  result
}

///|
/// Human-readable backend/model summary (adapter + model + precision).
pub fn Session::describe(self : Session) -> String {
  "\{self.adapter.describe()} | \{self.detail} | \{self.precision.describe()} | from \{self.model_path}"
}

///|
/// Releases the model and the adapter. Safe to call more than once.
pub fn Session::release(self : Session) -> Unit raise {
  if self.released.val {
    return
  }
  self.released.val = true
  let first = try {
    self.adapter.release_model(self.handle)
    None
  } catch {
    e => Some("\{e}")
  }
  self.adapter.release()
  match first {
    Some(msg) => raise Failure::Failure(msg)
    None => ()
  }
}

///|
/// One-shot helper: open a model, upscale a single frame, release everything.
pub fn upscale_frame(
  model_path : String,
  image : @core.Image,
  precision : @infer.Precision,
) -> @core.Image raise {
  let session = Session::open(model_path, precision)
  errdefer session.release()
  let result = session.upscale(image)
  session.release()
  result
}

///|
/// File-level helper for PPM frames: read `in_path`, upscale it, write
/// `out_path` as PPM and return the resulting image.
pub fn upscale_ppm(
  model_path : String,
  in_path : String,
  out_path : String,
  precision : @infer.Precision,
) -> @core.Image raise {
  let image = @core.parse_ppm(@fs.read_file(in_path))
  let session = Session::open(model_path, precision)
  errdefer session.release()
  let result = session.upscale(image)
  session.release()
  let ppm = @core.encode_ppm(result)
  @fs.write_bytes_to_file(out_path, Bytes::from_array(ppm[:]))
  result
}

///|
/// Directory helper: super-resolve every `.ppm` under `in_dir` (sorted by
/// name) into `out_dir` with the same file names. Returns the frame count.
pub fn upscale_dir(
  model_path : String,
  in_dir : String,
  out_dir : String,
  precision : @infer.Precision,
) -> Int32 raise {
  let names : Array[String] = []
  for name in @fs.read_dir(in_dir) {
    if name.has_suffix(".ppm") {
      names.push(name)
    }
  }
  names.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  if names.length() == 0 {
    raise Failure::Failure("SDK input directory \{in_dir} contains no .ppm frames")
  }
  if !@fs.path_exists(out_dir) {
    @fs.create_dir(out_dir)
  }
  let session = Session::open(model_path, precision)
  errdefer session.release()
  let mut done = 0
  for name in names {
    let image = @core.parse_ppm(@fs.read_file(in_dir + "/" + name))
    let result = session.upscale(image)
    let ppm = @core.encode_ppm(result)
    @fs.write_bytes_to_file(out_dir + "/" + name, Bytes::from_array(ppm[:]))
    done = done + 1
  }
  session.release()
  done
}