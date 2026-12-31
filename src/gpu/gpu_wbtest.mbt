///|
fn gpu_test_frame(width : Int32, height : Int32) -> @core.Image {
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
test "gpu upscale matches cpu reference" {
  // 无可用 WebGPU adapter/device 的环境（托管 CI runner）显式跳过：
  // 有设备时执行完整断言；无设备时 pass with note，保证全量 moon test 可绿。
  let ctx = try {
    GpuContext::create()
  } catch {
    e => {
      println("skip: no usable WebGPU adapter/device (\{e})")
      return
    }
  }
  let upscaler = GpuUpscaler::create(ctx)
  let frame = gpu_test_frame(16, 12)
  let gpu = try! upscaler.process(
    frame,
    UpscaleOptions::new(scale=2, sharpen=0.0, temporal=0.0),
  )
  inspect(gpu.width, content="32")
  inspect(gpu.height, content="24")
  let cpu = @core.upscale_lanczos(frame, 2)
  let diff = try! @core.max_abs_diff(gpu, cpu)
  inspect(diff <= 2, content="true")
  upscaler.release()
}

///|
test "gpu sharpen and temporal run" {
  let ctx = try {
    GpuContext::create()
  } catch {
    e => {
      println("skip: no usable WebGPU adapter/device (\{e})")
      return
    }
  }
  let upscaler = GpuUpscaler::create(ctx)
  let frame = gpu_test_frame(12, 12)
  let options = UpscaleOptions::new(scale=2, sharpen=0.6, temporal=0.4)
  let first = try! upscaler.process(frame, options)
  let second = try! upscaler.process(frame, options)
  inspect(second.width, content="24")
  inspect(second.height, content="24")
  let diff = try! @core.max_abs_diff(first, second)
  inspect(diff <= 1, content="true")
  upscaler.reset_temporal()
  let third = try! upscaler.process(frame, options)
  let diff2 = try! @core.max_abs_diff(first, third)
  inspect(diff2, content="0")
  upscaler.release()
}

///|
test "gpu upscale scale factors" {
  let ctx = try {
    GpuContext::create()
  } catch {
    e => {
      println("skip: no usable WebGPU adapter/device (\{e})")
      return
    }
  }
  let upscaler = GpuUpscaler::create(ctx)
  let frame = gpu_test_frame(8, 8)
  for scale in [1, 2, 3, 4] {
    let out = try! upscaler.process(
      frame,
      UpscaleOptions::new(scale~, sharpen=0.0, temporal=0.0),
    )
    inspect(out.width, content="\{8 * scale}")
    inspect(out.height, content="\{8 * scale}")
  }
  upscaler.release()
}

///|
test "upscale options validate window choices" {
  for window in [1, 3, 5, 7] {
    let options = UpscaleOptions::new(window~)
    let ok = try {
      options.validate()
      true
    } catch {
      _ => false
    }
    inspect(ok, content="true")
  }
  for window in [0, 2, 4, 6, 8, -1] {
    let options = UpscaleOptions::new(window~)
    let rejected = try {
      options.validate()
      false
    } catch {
      _ => true
    }
    inspect(rejected, content="true")
  }
}

///|
test "upscale options validate tile choices" {
  for tile in [0, 32, 64, 720, 2048] {
    let options = UpscaleOptions::new(tile~)
    let ok = try {
      options.validate()
      true
    } catch {
      _ => false
    }
    inspect(ok, content="true")
  }
  for tile in [1, 16, 31, 2049, 4096, -1] {
    let options = UpscaleOptions::new(tile~)
    let rejected = try {
      options.validate()
      false
    } catch {
      _ => true
    }
    inspect(rejected, content="true")
  }
}

///|
test "upscale options validate roi choices" {
  for roi in [Some((0, 0, 1, 1)), Some((5, 7, 64, 48))] {
    let options = UpscaleOptions::new(roi~)
    let ok = try {
      options.validate()
      true
    } catch {
      _ => false
    }
    inspect(ok, content="true")
  }
  for roi in [
    Some((0, 0, 0, 8)),
    Some((0, 0, 8, 0)),
    Some((-1, 0, 8, 8)),
    Some((0, -1, 8, 8)),
  ] {
    let options = UpscaleOptions::new(roi~)
    let rejected = try {
      options.validate()
      false
    } catch {
      _ => true
    }
    inspect(rejected, content="true")
  }
}
