///|
pub struct UpscaleOptions {
  scale : Int32
  sharpen : Double
  temporal : Double
  window : Int32
  tile : Int32
  roi : (Int32, Int32, Int32, Int32)?
}

///|
pub fn UpscaleOptions::new(
  scale~ : Int32 = 2,
  sharpen~ : Double = 0.6,
  temporal~ : Double = 0.0,
  window~ : Int32 = 3,
  tile~ : Int32 = 0,
  roi~ : (Int32, Int32, Int32, Int32)? = None,
) -> UpscaleOptions {
  { scale, sharpen, temporal, window, tile, roi, }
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
  if self.tile != 0 && (self.tile < 32 || self.tile > 2048) {
    raise Failure::Failure("tile must be 0 (off) or within 32..2048")
  }
  match self.roi {
    Some((rx, ry, rw, rh)) => {
      if rx < 0 || ry < 0 || rw <= 0 || rh <= 0 {
        raise Failure::Failure("roi must be x,y,w,h with x,y >= 0 and w,h > 0")
      }
    }
    None => ()
  }
}

///|
pub struct GpuUpscaler {
  ctx : GpuContext
  pipeline_h : @wgpu.ComputePipeline
  pipeline_v : @wgpu.ComputePipeline
  pipeline_finish : @wgpu.ComputePipeline
  pipeline_bilinear : @wgpu.ComputePipeline
  layout_h : @wgpu.BindGroupLayout
  layout_v : @wgpu.BindGroupLayout
  layout_finish : @wgpu.BindGroupLayout
  layout_bilinear : @wgpu.BindGroupLayout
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
  let (pipeline_bilinear, layout_bilinear) = make_compute_pipeline(
    ctx.device,
    wgsl_bilinear(),
    storage_layout(),
  )
  {
    ctx,
    pipeline_h,
    pipeline_v,
    pipeline_finish,
    pipeline_bilinear,
    layout_h,
    layout_v,
    layout_finish,
    layout_bilinear,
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
/// FR-12 tile plan for one output rectangle [finish_x, finish_x+finish_w) x
/// [finish_y, finish_y+finish_h). aux_* is the finish input extent (1px halo
/// on the current frame), mid_* the vertical-pass input rows (+/-3 halo in
/// source coordinates). All sampling happens in full-frame coordinates, so a
/// tiled run is pixel-exact with the untiled one.
pub struct TilePlan {
  finish_x : Int32
  finish_y : Int32
  finish_w : Int32
  finish_h : Int32
  aux_x : Int32
  aux_y : Int32
  aux_w : Int32
  aux_h : Int32
  mid_y : Int32
  mid_h : Int32
}

///|
fn min_i32(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max_i32(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn TilePlan::build(
  cx0 : Int32,
  cy0 : Int32,
  cx1 : Int32,
  cy1 : Int32,
  dst_w : Int32,
  dst_h : Int32,
  src_h : Int32,
  scale : Int32,
) -> TilePlan {
  let aux_x = max_i32(cx0 - 1, 0)
  let aux_y = max_i32(cy0 - 1, 0)
  let aux_x1 = min_i32(cx1 + 1, dst_w)
  let aux_y1 = min_i32(cy1 + 1, dst_h)
  let scale_f = scale.to_double()
  let mut mid_y = ((aux_y.to_double() + 0.5) / scale_f - 0.5).floor().to_int() - 3
  if mid_y < 0 {
    mid_y = 0
  }
  let mut mid_y1 = ((aux_y1.to_double() - 0.5) / scale_f - 0.5).floor().to_int() + 4
  if mid_y1 > src_h {
    mid_y1 = src_h
  }
  if mid_y1 <= mid_y {
    mid_y1 = mid_y + 1
  }
  {
    finish_x: cx0,
    finish_y: cy0,
    finish_w: cx1 - cx0,
    finish_h: cy1 - cy0,
    aux_x,
    aux_y,
    aux_w: aux_x1 - aux_x,
    aux_h: aux_y1 - aux_y,
    mid_y,
    mid_h: mid_y1 - mid_y,
  }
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
  reg_x : Int32,
  reg_y : Int32,
  reg_w : Int32,
  reg_h : Int32,
  in_off_x : Int32,
  in_off_y : Int32,
  in_w : Int32,
  in_h : Int32,
  weights : Array[Int32],
) -> Bytes {
  let bytes : Array[Byte] = Array::make(96, b'\x00')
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
  push_u32_le(bytes, 60, reg_x)
  push_u32_le(bytes, 64, reg_y)
  push_u32_le(bytes, 68, reg_w)
  push_u32_le(bytes, 72, reg_h)
  push_u32_le(bytes, 76, in_off_x)
  push_u32_le(bytes, 80, in_off_y)
  push_u32_le(bytes, 84, in_w)
  push_u32_le(bytes, 88, in_h)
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
  // FR-14 region of interest: the pipeline runs only on the ROI rectangle
  // while sampling still sees the full frame (Lanczos taps cross the ROI
  // edge, so the boundary stays content-aligned and natural); the complement
  // is filled with smooth bilinear content that keeps the untouched picture.
  let (area_x0, area_y0, area_x1, area_y1) = match options.roi {
    Some((rx, ry, rw, rh)) => {
      if rx + rw > frame.width || ry + rh > frame.height {
        raise Failure::Failure(
          "roi must be within the input frame (\{frame.width}x\{frame.height})",
        )
      }
      (
        rx * options.scale,
        ry * options.scale,
        (rx + rw) * options.scale,
        (ry + rh) * options.scale,
      )
    }
    None => (0, 0, dst_w, dst_h)
  }
  let storage = @wgpu.BufferUsage::from_u64(@wgpu.BUFFER_USAGE_STORAGE)

  let src_buf = device.create_buffer_init(usage=storage, frame.to_rgba_bytes())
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

  // FR-12 tile execution: tile = 0 means a single region covering the whole
  // processing area (identical math); otherwise the area is processed tile by
  // tile. With FR-14 ROI the processing area is the ROI rectangle.
  let area_w = area_x1 - area_x0
  let area_h = area_y1 - area_y0
  let tile_w = if options.tile <= 0 {
    area_w
  } else {
    min_i32(options.tile, area_w)
  }
  let tile_h = if options.tile <= 0 {
    area_h
  } else {
    min_i32(options.tile, area_h)
  }

  let encoder = device.create_command_encoder()
  let pass = encoder.begin_compute_pass()
  let temporaries : Array[@wgpu.Buffer] = []
  let temp_binds : Array[@wgpu.BindGroup] = []
  let mut cy0 = area_y0
  while cy0 < area_y1 {
    let cy1 = min_i32(cy0 + tile_h, area_y1)
    let mut cx0 = area_x0
    while cx0 < area_x1 {
      let cx1 = min_i32(cx0 + tile_w, area_x1)
      let plan = TilePlan::build(
        cx0, cy0, cx1, cy1, dst_w, dst_h, frame.height, options.scale,
      )
      let mid_buf = device.create_buffer(
        size=(plan.aux_w * plan.mid_h * 4).to_uint64(),
        usage=storage,
      )
      let cur_buf = device.create_buffer(
        size=(plan.aux_w * plan.aux_h * 4).to_uint64(),
        usage=storage,
      )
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
          plan.aux_x,
          plan.mid_y,
          plan.aux_w,
          plan.mid_h,
          0,
          0,
          0,
          0,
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
          plan.aux_x,
          plan.aux_y,
          plan.aux_w,
          plan.aux_h,
          0,
          plan.mid_y,
          plan.aux_w,
          plan.mid_h,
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
          plan.finish_x,
          plan.finish_y,
          plan.finish_w,
          plan.finish_h,
          plan.aux_x,
          plan.aux_y,
          plan.aux_w,
          plan.aux_h,
          weights,
        ),
      )
      let builder_h = @wgpu.BindGroupBuilder::new(max_entries=3UL)
      check_bind(builder_h.add_buffer(0U, params_h), "h/params")
      check_bind(builder_h.add_buffer(1U, src_buf), "h/src")
      check_bind(builder_h.add_buffer(2U, mid_buf), "h/dst")
      let bind_h = builder_h.finish(device, self.layout_h)
      let builder_v = @wgpu.BindGroupBuilder::new(max_entries=3UL)
      check_bind(builder_v.add_buffer(0U, params_v), "v/params")
      check_bind(builder_v.add_buffer(1U, mid_buf), "v/src")
      check_bind(builder_v.add_buffer(2U, cur_buf), "v/dst")
      let bind_v = builder_v.finish(device, self.layout_v)
      let builder_f = @wgpu.BindGroupBuilder::new(max_entries=9UL)
      check_bind(builder_f.add_buffer(0U, params_f), "f/params")
      check_bind(builder_f.add_buffer(1U, cur_buf), "f/cur")
      for i in 0..<6 {
        check_bind(
          builder_f.add_buffer((2 + i).reinterpret_as_uint(), hist_bufs[i]),
          "f/hist\{i}",
        )
      }
      check_bind(builder_f.add_buffer(8U, out_buf), "f/out")
      let bind_f = builder_f.finish(device, self.layout_finish)

      pass.set_pipeline(self.pipeline_h)
      pass.set_bind_group0(bind_h)
      pass.dispatch_workgroups(
        workgroup_count(plan.aux_w),
        workgroup_count(plan.mid_h),
        1U,
      )
      pass.set_pipeline(self.pipeline_v)
      pass.set_bind_group0(bind_v)
      pass.dispatch_workgroups(
        workgroup_count(plan.aux_w),
        workgroup_count(plan.aux_h),
        1U,
      )
      pass.set_pipeline(self.pipeline_finish)
      pass.set_bind_group0(bind_f)
      pass.dispatch_workgroups(
        workgroup_count(plan.finish_w),
        workgroup_count(plan.finish_h),
        1U,
      )

      temporaries.push(mid_buf)
      temporaries.push(cur_buf)
      temporaries.push(params_h)
      temporaries.push(params_v)
      temporaries.push(params_f)
      temp_binds.push(bind_h)
      temp_binds.push(bind_v)
      temp_binds.push(bind_f)
      cx0 = cx0 + tile_w
    }
    cy0 = cy0 + tile_h
  }
  // FR-14: fill the ROI complement with bilinear content (smooth, un-enhanced
  // resampling of the untouched picture; 4 rectangles around the ROI).
  match options.roi {
    Some(_) => {
      let rects : Array[(Int32, Int32, Int32, Int32)] = []
      if area_y0 > 0 {
        rects.push((0, 0, dst_w, area_y0))
      }
      if area_y1 < dst_h {
        rects.push((0, area_y1, dst_w, dst_h - area_y1))
      }
      if area_x0 > 0 {
        rects.push((0, area_y0, area_x0, area_h))
      }
      if area_x1 < dst_w {
        rects.push((area_x1, area_y0, dst_w - area_x1, area_h))
      }
      for rect in rects {
        let (bx, by, bw, bh) = rect
        let params_b = device.create_buffer_init(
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
            bx,
            by,
            bw,
            bh,
            0,
            0,
            0,
            0,
            weights,
          ),
        )
        let builder_b = @wgpu.BindGroupBuilder::new(max_entries=3UL)
        check_bind(builder_b.add_buffer(0U, params_b), "b/params")
        check_bind(builder_b.add_buffer(1U, src_buf), "b/src")
        check_bind(builder_b.add_buffer(2U, out_buf), "b/out")
        let bind_b = builder_b.finish(device, self.layout_bilinear)
        pass.set_pipeline(self.pipeline_bilinear)
        pass.set_bind_group0(bind_b)
        pass.dispatch_workgroups(
          workgroup_count(bw),
          workgroup_count(bh),
          1U,
        )
        temporaries.push(params_b)
        temp_binds.push(bind_b)
      }
    }
    None => ()
  }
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
  for bind in temp_binds {
    bind.release()
  }
  for buf in temporaries {
    buf.release()
  }
  src_buf.release()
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
  // FR-13: only max(half, 1) history slots stay alive so huge frames do not
  // pin 6 full-frame copies when the temporal window is small or off.
  let hist_cap = max_i32(half, 1)
  if self.history.val.length() > hist_cap {
    let old = self.history.val
    let trimmed : Array[@core.Image] = []
    let start = old.length() - hist_cap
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
  self.pipeline_bilinear.release()
  self.layout_h.release()
  self.layout_v.release()
  self.layout_finish.release()
  self.layout_bilinear.release()
  self.ctx.release()
}
