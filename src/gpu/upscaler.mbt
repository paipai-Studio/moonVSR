///|
pub struct UpscaleOptions {
  scale : Int32
  sharpen : Double
  temporal : Double
  window : Int32
}

///|
pub fn UpscaleOptions::new(
  scale~ : Int32 = 2,
  sharpen~ : Double = 0.6,
  temporal~ : Double = 0.0,
  window~ : Int32 = 3,
) -> UpscaleOptions {
  { scale, sharpen, temporal, window, }
}

///|
pub fn UpscaleOptions::validate(self : UpscaleOptions) -> Unit raise {
  if self.scale < 1 || self.scale > 4 {
    raise Failure::Failure("scale must be within 1..4")
  }
  if self.sharpen < 0.0 || self.sharpen > 1.5 {
    raise Failure::Failure("sharpen must be within 0.0..1.5")
  }
  if self.temporal < 0.0 || self.temporal > 0.9 {
    raise Failure::Failure("temporal weight must be within 0.0..0.9")
  }
  if self.window != 1 && self.window != 3 && self.window != 5 && self.window != 7 {
    raise Failure::Failure("window must be one of 1/3/5/7")
  }
}

///|
pub struct GpuUpscaler {
  ctx : GpuContext
  pipeline_h : @wgpu.ComputePipeline
  pipeline_v : @wgpu.ComputePipeline
  pipeline_finish : @wgpu.ComputePipeline
  layout_h : @wgpu.BindGroupLayout
  layout_v : @wgpu.BindGroupLayout
  layout_finish : @wgpu.BindGroupLayout
  history : Ref[Array[@core.Image]]
}

///|
fn check_bind(ok : Bool, label : String) -> Unit raise {
  if !ok {
    raise Failure::Failure("bind group entry rejected: " + label)
  }
}

///|
fn make_compute_pipeline(
  device : @wgpu.Device,
  source : String,
  binding_types : Array[UInt32],
) -> (@wgpu.ComputePipeline, @wgpu.BindGroupLayout) raise {
  let stage = @wgpu.ShaderStage::from_u64(@wgpu.SHADER_STAGE_COMPUTE)
  let builder = @wgpu.BindGroupLayoutBuilder::new(
    max_entries=binding_types.length().to_uint64(),
  )
  for i in 0..<binding_types.length() {
    if !builder.add_buffer(i.reinterpret_as_uint(), stage, binding_types[i]) {
      raise Failure::Failure(
        "BindGroupLayoutBuilder::add_buffer failed at index \{i}",
      )
    }
  }
  let layout = builder.finish(device)
  let pipeline_layout = device.create_pipeline_layout_1(layout)
  let shader = device.create_shader_module_wgsl(source)
  let pipeline = device.create_compute_pipeline_with_layout(
    pipeline_layout, shader,
  )
  shader.release()
  pipeline_layout.release()
  (pipeline, layout)
}

///|
fn storage_layout() -> Array[UInt32] {
  [
    @wgpu.BUFFER_BINDING_TYPE_UNIFORM,
    @wgpu.BUFFER_BINDING_TYPE_READ_ONLY_STORAGE,
    @wgpu.BUFFER_BINDING_TYPE_STORAGE,
  ]
}

///|
fn finish_layout() -> Array[UInt32] {
  let types : Array[UInt32] = [
    @wgpu.BUFFER_BINDING_TYPE_UNIFORM,
    @wgpu.BUFFER_BINDING_TYPE_READ_ONLY_STORAGE,
  ]
  for _i in 0..<6 {
    types.push(@wgpu.BUFFER_BINDING_TYPE_READ_ONLY_STORAGE)
  }
  types.push(@wgpu.BUFFER_BINDING_TYPE_STORAGE)
  types
}

///|
pub fn GpuUpscaler::create(ctx : GpuContext) -> GpuUpscaler raise {
  let (pipeline_h, layout_h) = make_compute_pipeline(
    ctx.device,
    wgsl_lanczos_h(),
    storage_layout(),
  )
  let (pipeline_v, layout_v) = make_compute_pipeline(
    ctx.device,
    wgsl_lanczos_v(),
    storage_layout(),
  )
  let (pipeline_finish, layout_finish) = make_compute_pipeline(
    ctx.device,
    wgsl_finish(),
    finish_layout(),
  )
  {
    ctx,
    pipeline_h,
    pipeline_v,
    pipeline_finish,
    layout_h,
    layout_v,
    layout_finish,
    history: Ref(([] : Array[@core.Image])),
  }
}

///|
fn push_u32_le(bytes : Array[Byte], offset : Int32, value : Int32) -> Unit {
  bytes[offset] = (value & 0xFF).to_byte()
  bytes[offset + 1] = ((value >> 8) & 0xFF).to_byte()
  bytes[offset + 2] = ((value >> 16) & 0xFF).to_byte()
  bytes[offset + 3] = ((value >> 24) & 0xFF).to_byte()
}

///|
fn pack_params(
  src_w : Int32,
  src_h : Int32,
  dst_w : Int32,
  dst_h : Int32,
  scale : Int32,
  sharpen_milli : Int32,
  temporal_milli : Int32,
  hist_count : Int32,
  weights : Array[Int32],
) -> Bytes {
  let bytes : Array[Byte] = Array::make(64, b'\x00')
  push_u32_le(bytes, 0, src_w)
  push_u32_le(bytes, 4, src_h)
  push_u32_le(bytes, 8, dst_w)
  push_u32_le(bytes, 12, dst_h)
  push_u32_le(bytes, 16, scale)
  push_u32_le(bytes, 20, 1)
  push_u32_le(bytes, 24, sharpen_milli)
  push_u32_le(bytes, 28, temporal_milli)
  push_u32_le(bytes, 32, hist_count)
  for i in 0..<6 {
    push_u32_le(bytes, 36 + i * 4, weights[i])
  }
  Bytes::from_array(bytes)
}

///|
fn milli(value : Double, lo : Int32, hi : Int32) -> Int32 {
  let v = (value * 1000.0 + 0.5).to_int()
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
fn workgroup_count(pixels : Int32) -> UInt32 {
  ((pixels + 7) / 8).reinterpret_as_uint()
}

///|
pub fn GpuUpscaler::process(
  self : GpuUpscaler,
  frame : @core.Image,
  options : UpscaleOptions,
) -> @core.Image raise {
  options.validate()
  let device = self.ctx.device
  let dst_w = frame.width * options.scale
  let dst_h = frame.height * options.scale
  let out_size = dst_w * dst_h * 4
  let mid_size = dst_w * frame.height * 4
  let storage = @wgpu.BufferUsage::from_u64(@wgpu.BUFFER_USAGE_STORAGE)

  let src_buf = device.create_buffer_init(usage=storage, frame.to_rgba_bytes())
  let tmp_h = device.create_buffer(size=mid_size.to_uint64(), usage=storage)
  let tmp_v = device.create_buffer(size=out_size.to_uint64(), usage=storage)
  let out_buf = device.create_buffer(
    size=out_size.to_uint64(),
    usage=@wgpu.BufferUsage::from_u64(
      @wgpu.BUFFER_USAGE_STORAGE | @wgpu.BUFFER_USAGE_COPY_SRC,
    ),
  )
  let staging = device.create_buffer(
    size=out_size.to_uint64(),
    usage=@wgpu.BufferUsage::from_u64(
      @wgpu.BUFFER_USAGE_MAP_READ | @wgpu.BUFFER_USAGE_COPY_DST,
    ),
  )

  // Temporal window (FR-11): causal window of the current frame plus the
  // previous (window-1)/2 outputs. A resolution change invalidates history;
  // sequence heads with less history fall back to a smaller window (the
  // weights are re-normalized over the available frames, no padding).
  let half = (options.window - 1) / 2
  let hist = self.history.val
  if hist.length() > 0 {
    let last = hist[hist.length() - 1]
    if last.width != dst_w || last.height != dst_h {
      self.history.val = []
    }
  }
  let hist = self.history.val
  let usable : Array[@core.Image] = []
  let mut idx = hist.length()
  while idx > 0 && usable.length() < half {
    idx = idx - 1
    usable.push(hist[idx])
  }
  let count = usable.length()
  let weights : Array[Int32] = [0, 0, 0, 0, 0, 0]
  if count > 0 && options.temporal > 0.0 {
    let denom = (count * (count + 1)).to_double() / 2.0
    for i in 0..<count {
      weights[i] = milli(
        options.temporal * (count - i).to_double() / denom,
        0, 900,
      )
    }
  }

  let hist_bufs : Array[@wgpu.Buffer] = []
  for i in 0..<6 {
    let img : @core.Image = if i < count { usable[i] } else { frame }
    hist_bufs.push(device.create_buffer_init(usage=storage, img.to_rgba_bytes()))
  }

  let sharpen_milli = milli(options.sharpen, 0, 1500)
  let temporal_milli = milli(options.temporal, 0, 900)
  let params_h = device.create_buffer_init(
    usage=@wgpu.BufferUsage::from_u64(@wgpu.BUFFER_USAGE_UNIFORM),
    pack_params(
      frame.width,
      frame.height,
      dst_w,
      dst_h,
      options.scale,
      sharpen_milli,
      temporal_milli,
      count,
      weights,
    ),
  )
  let params_v = device.create_buffer_init(
    usage=@wgpu.BufferUsage::from_u64(@wgpu.BUFFER_USAGE_UNIFORM),
    pack_params(
      frame.width,
      frame.height,
      dst_w,
      dst_h,
      options.scale,
      sharpen_milli,
      temporal_milli,
      count,
      weights,
    ),
  )
  let params_f = device.create_buffer_init(
    usage=@wgpu.BufferUsage::from_u64(@wgpu.BUFFER_USAGE_UNIFORM),
    pack_params(
      frame.width,
      frame.height,
      dst_w,
      dst_h,
      options.scale,
      sharpen_milli,
      temporal_milli,
      count,
      weights,
    ),
  )

  let builder_h = @wgpu.BindGroupBuilder::new(max_entries=3UL)
  check_bind(builder_h.add_buffer(0U, params_h), "h/params")
  check_bind(builder_h.add_buffer(1U, src_buf), "h/src")
  check_bind(builder_h.add_buffer(2U, tmp_h), "h/dst")
  let bind_h = builder_h.finish(device, self.layout_h)

  let builder_v = @wgpu.BindGroupBuilder::new(max_entries=3UL)
  check_bind(builder_v.add_buffer(0U, params_v), "v/params")
  check_bind(builder_v.add_buffer(1U, tmp_h), "v/src")
  check_bind(builder_v.add_buffer(2U, tmp_v), "v/dst")
  let bind_v = builder_v.finish(device, self.layout_v)

  let builder_f = @wgpu.BindGroupBuilder::new(max_entries=9UL)
  check_bind(builder_f.add_buffer(0U, params_f), "f/params")
  check_bind(builder_f.add_buffer(1U, tmp_v), "f/cur")
  for i in 0..<6 {
    check_bind(
      builder_f.add_buffer((2 + i).reinterpret_as_uint(), hist_bufs[i]),
      "f/hist\{i}",
    )
  }
  check_bind(builder_f.add_buffer(8U, out_buf), "f/out")
  let bind_f = builder_f.finish(device, self.layout_finish)

  let encoder = device.create_command_encoder()
  let pass = encoder.begin_compute_pass()
  pass.set_pipeline(self.pipeline_h)
  pass.set_bind_group0(bind_h)
  pass.dispatch_workgroups(
    workgroup_count(dst_w),
    workgroup_count(frame.height),
    1U,
  )
  pass.set_pipeline(self.pipeline_v)
  pass.set_bind_group0(bind_v)
  pass.dispatch_workgroups(workgroup_count(dst_w), workgroup_count(dst_h), 1U)
  pass.set_pipeline(self.pipeline_finish)
  pass.set_bind_group0(bind_f)
  pass.dispatch_workgroups(workgroup_count(dst_w), workgroup_count(dst_h), 1U)
  pass.end()
  pass.release()
  encoder.copy_buffer_to_buffer(
    out_buf,
    0UL,
    staging,
    0UL,
    out_size.to_uint64(),
  )
  let cmd = encoder.finish()
  self.ctx.queue.submit([cmd])
  ignore(device.poll(wait=true))

  let data = staging.readback(self.ctx.instance, 0UL, out_size.to_uint64())
  cmd.release()
  encoder.release()
  bind_h.release()
  bind_v.release()
  bind_f.release()
  params_h.release()
  params_v.release()
  params_f.release()
  src_buf.release()
  tmp_h.release()
  tmp_v.release()
  for i in 0..<6 {
    hist_bufs[i].release()
  }
  out_buf.release()
  staging.release()
  if data.length() != out_size {
    raise Failure::Failure(
      "GPU readback failed (expected \{out_size} bytes, got \{data.length()})",
    )
  }
  let result = @core.Image::from_rgba_bytes(dst_w, dst_h, data)
  self.history.val.push(result)
  if self.history.val.length() > 6 {
    let old = self.history.val
    let trimmed : Array[@core.Image] = []
    let start = old.length() - 6
    for i in start..<old.length() {
      trimmed.push(old[i])
    }
    self.history.val = trimmed
  }
  result
}

///|
pub fn GpuUpscaler::reset_temporal(self : GpuUpscaler) -> Unit {
  self.history.val = []
}

///|
pub fn GpuUpscaler::release(self : GpuUpscaler) -> Unit {
  self.pipeline_h.release()
  self.pipeline_v.release()
  self.pipeline_finish.release()
  self.layout_h.release()
  self.layout_v.release()
  self.layout_finish.release()
  self.ctx.release()
}
