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
  let gpu = try! upscaler.process(frame, 2, 0.0, 0.0, 1, 0)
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
  let first = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0)
  let second = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0)
  inspect(second.width, content="24")
  let diff = try! @core.max_abs_diff(first, second)
  inspect(diff <= 1, content="true")
  upscaler.reset_temporal()
  let third = try! upscaler.process(frame, 2, 0.6, 0.4, 3, 0)
  let diff2 = try! @core.max_abs_diff(first, third)
  inspect(diff2, content="0")
  upscaler.release()
}

///|
test "cuda upscale scale factors" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(8, 8)
  for scale in [1, 2, 3, 4] {
    let out = try! upscaler.process(frame, scale, 0.0, 0.0, 1, 0)
    inspect(out.width, content="\{8 * scale}")
    inspect(out.height, content="\{8 * scale}")
  }
  upscaler.release()
}

///|
test "cuda rejects invalid window and tile" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(8, 8)
  for window in [0, 2, 4, 6, 8, -1] {
    let failed = try {
      ignore(upscaler.process(frame, 2, 0.0, 0.0, window, 0))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
  for tile in [1, 16, 31, 2049, 4096, -1] {
    let failed = try {
      ignore(upscaler.process(frame, 2, 0.0, 0.0, 1, tile))
      false
    } catch {
      _ => true
    }
    inspect(failed, content="true")
  }
  upscaler.release()
}

///|
test "cuda sequence head shrinks window to match window 1" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let head7 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0)
  upscaler.reset_temporal()
  let head1 = try! upscaler.process(frame, 2, 0.5, 0.4, 1, 0)
  let diff = try! @core.max_abs_diff(head7, head1)
  inspect(diff, content="0")
  upscaler.release()
}

///|
test "cuda temporal window accumulates history" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let a1 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0)
  let a2 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0)
  let a3 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0)
  let a4 = try! upscaler.process(frame, 2, 0.5, 0.4, 7, 0)
  inspect(a1.width, content="32")
  upscaler.reset_temporal()
  let plain = try! upscaler.process(frame, 2, 0.5, 0.0, 1, 0)
  let head_diff = try! @core.max_abs_diff(a1, plain)
  inspect(head_diff, content="0")
  let blended_diff = try! @core.max_abs_diff(a4, plain)
  inspect(blended_diff > 0, content="true")
  ignore(a2)
  ignore(a3)
  upscaler.release()
}

///|
test "cuda temporal window matches cpu reference" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(16, 12)
  upscaler.reset_temporal()
  let first = try! upscaler.process(frame, 2, 0.5, 0.4, 3, 0)
  let second = try! upscaler.process(frame, 2, 0.5, 0.4, 3, 0)
  let cpu_cur = @core.sharpen_edge_aware(@core.upscale_lanczos(frame, 2), 0.5)
  let cpu = @core.temporal_blend_window(cpu_cur, [first], [400])
  let diff = try! @core.max_abs_diff(second, cpu)
  inspect(diff <= 4, content="true")
  upscaler.release()
}

///|
/// FR-12: tiled execution must be pixel-exact with the untiled path, window
/// fusion included (two frames so the finish pass reads tile-local cur with
/// its 1px halo and full-frame history).
test "cuda tiled run matches untiled run" {
  let upscaler = try! CudaUpscaler::create()
  let frame = cuda_test_frame(17, 13)
  let outputs_whole : Array[@core.Image] = []
  upscaler.reset_temporal()
  for _ in 0..<3 {
    outputs_whole.push(try! upscaler.process(frame, 2, 0.5, 0.4, 5, 0))
  }
  upscaler.reset_temporal()
  for tile in [32, 48] {
    upscaler.reset_temporal()
    for i in 0..<3 {
      let tiled = try! upscaler.process(frame, 2, 0.5, 0.4, 5, tile)
      let diff = try! @core.max_abs_diff(tiled, outputs_whole[i])
      inspect(diff, content="0")
    }
  }
  upscaler.release()
}
