///|
fn cuda_test_frame(width : Int32, height : Int32) -> @core.Image {
  let img = @core.Image::blank(width, height)
  for y in 0..<height {
    for x in 0..<width {
      let checker = (x / 2 + y / 2) % 2 == 0
      img.set_rgb(
        x,
        y,
        x * 255 / width,
        y * 255 / height,
        if checker {
          230
        } else {
          20
        },
      )
    }
  }
  img
}

///|
test "cuda device is available" {
  if !CudaUpscaler::available() {
    fail("CUDA device unavailable: \{CudaUpscaler::last_error()}")
  }
  let upscaler = try! CudaUpscaler::create()
  inspect(upscaler.device_name.length() > 0, content="true")
  inspect(upscaler.vram_mb > 0, content="true")
}

///|
test "cuda upscale matches cpu reference" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  let gpu = try! upscaler.process(frame, 2, 0.0, 0.0)
  inspect(gpu.width, content="32")
  inspect(gpu.height, content="24")
  let cpu = @core.upscale_lanczos(frame, 2)
  let diff = try! @core.max_abs_diff(gpu, cpu)
  inspect(diff <= 3, content="true")
  upscaler.release()
}

///|
test "cuda sharpen and temporal run" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(12, 12)
  let first = try! upscaler.process(frame, 2, 0.6, 0.4)
  let second = try! upscaler.process(frame, 2, 0.6, 0.4)
  inspect(second.width, content="24")
  let diff = try! @core.max_abs_diff(first, second)
  inspect(diff <= 1, content="true")
  upscaler.reset_temporal()
  let third = try! upscaler.process(frame, 2, 0.6, 0.4)
  let diff2 = try! @core.max_abs_diff(first, third)
  inspect(diff2, content="0")
  upscaler.release()
}

///|
test "cuda upscale scale factors" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(8, 8)
  for scale in [1, 2, 3, 4] {
    let out = try! upscaler.process(frame, scale, 0.0, 0.0)
    inspect(out.width, content="\{8 * scale}")
    inspect(out.height, content="\{8 * scale}")
  }
  upscaler.release()
}
