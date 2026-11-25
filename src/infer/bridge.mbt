///|
/// FR-20 pipeline bridge: converts between the pipeline image domain
/// (@core.Image, packed RGBA bytes) and the adapter tensor domain
/// ([1,H,W,C] double tensors), and drives the unified adapter lifecycle
/// (load -> set_input -> run -> release) for one frame.

///|
/// Packs an image into an RGB frame tensor [1,H,W,3] with 0..255 values.
pub fn image_to_tensor(img : @core.Image) -> Tensor {
  let w = img.width
  let h = img.height
  let data : Array[Double] = Array::make((h * w * 3).to_int(), 0.0)
  for y in 0..<h {
    for x in 0..<w {
      let i = img.pixel_offset(x, y)
      let o = (y * w + x) * 3
      data[o] = img.pixels[i].to_double()
      data[o + 1] = img.pixels[i + 1].to_double()
      data[o + 2] = img.pixels[i + 2].to_double()
    }
  }
  try! Tensor::make([1, h, w, 3], data)
}

///|
/// Rebuilds an image from a [1,H,W,3] or [1,H,W,4] tensor (values are
/// rounded to bytes; alpha is ignored when present).
pub fn tensor_to_image(t : Tensor) -> @core.Image raise {
  let (h, w, c) = t.hwc()
  if c != 3 && c != 4 {
    raise Failure::Failure(
      "output tensor must have 3 or 4 channels, got \{c}",
    )
  }
  let img = @core.Image::blank(w, h)
  for y in 0..<h {
    for x in 0..<w {
      let o = (y * w + x) * c
      img.set_rgb(
        x,
        y,
        (t.data[o] + 0.5).to_int(),
        (t.data[o + 1] + 0.5).to_int(),
        (t.data[o + 2] + 0.5).to_int(),
      )
    }
  }
  img
}

///|
/// FR-20 single-frame end-to-end pass through any adapter implementation:
/// tensor input binding, inference, and tensor output conversion. This is
/// the seam the pipeline uses so engine-specific code stays inside adapters.
pub fn infer_frame(
  adapter : &InferenceAdapter,
  handle : ModelHandle,
  frame : @core.Image,
  input_name : String,
) -> @core.Image raise {
  let input = image_to_tensor(frame)
  adapter.set_input(handle, input_name, input)
  let outputs = adapter.run(handle)
  if outputs.length() == 0 {
    raise Failure::Failure("adapter returned no output tensors")
  }
  tensor_to_image(outputs[0])
}
