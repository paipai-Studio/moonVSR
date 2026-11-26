///|
extern "C" fn mbt_vsr_cuda_available() -> Int32 = "mbt_vsr_cuda_available"

///|
#borrow(buf)
extern "C" fn mbt_vsr_cuda_device_name(buf : Bytes, cap : Int32) -> Int32 = "mbt_vsr_cuda_device_name"

///|
extern "C" fn mbt_vsr_cuda_device_memory_mb() -> Int32 = "mbt_vsr_cuda_device_memory_mb"

///|
#borrow(src, dst)
extern "C" fn mbt_vsr_cuda_process(
  src : Bytes,
  src_width : Int32,
  src_height : Int32,
  dst : Bytes,
  scale : Int32,
  sharpen_milli : Int32,
  temporal_milli : Int32,
  window : Int32,
  tile : Int32,
  roi_x : Int32,
  roi_y : Int32,
  roi_w : Int32,
  roi_h : Int32,
  use_prev : Int32,
) -> Int32 = "mbt_vsr_cuda_process"

///|
#borrow(src)
extern "C" fn mbt_vsr_cuda_batch_upload(
  src : Bytes,
  z : Int32,
) -> Int32 = "mbt_vsr_cuda_batch_upload"

///|
extern "C" fn mbt_vsr_cuda_batch_begin(
  batch : Int32,
  src_width : Int32,
  src_height : Int32,
  scale : Int32,
  window : Int32,
) -> Int32 = "mbt_vsr_cuda_batch_begin"

///|
extern "C" fn mbt_vsr_cuda_batch_run(
  sharpen_milli : Int32,
  temporal_milli : Int32,
  use_prev : Int32,
) -> Int32 = "mbt_vsr_cuda_batch_run"

///|
#borrow(dst)
extern "C" fn mbt_vsr_cuda_batch_download(
  dst : Bytes,
  z : Int32,
) -> Int32 = "mbt_vsr_cuda_batch_download"

///|
extern "C" fn mbt_vsr_cuda_batch_available() -> Int32 = "mbt_vsr_cuda_batch_available"

///|
extern "C" fn mbt_vsr_cuda_reset() -> Unit = "mbt_vsr_cuda_reset"

///|
extern "C" fn mbt_vsr_cuda_shutdown() -> Unit = "mbt_vsr_cuda_shutdown"

///|
#borrow(buf)
extern "C" fn mbt_vsr_cuda_error(buf : Bytes, cap : Int32) -> Int32 = "mbt_vsr_cuda_error"

///|
fn c_buffer_to_string(buf : Bytes) -> String {
  let length = buf.length()
  let mut n = 0
  while n < length && buf[n] != b'\x00' {
    n = n + 1
  }
  if n == 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
fn cuda_error_string() -> String {
  let buf = Bytes::make(512, b'\x00')
  ignore(mbt_vsr_cuda_error(buf, 512))
  c_buffer_to_string(buf)
}

///|
fn to_milli(value : Double, hi : Int32) -> Int32 {
  let v = (value * 1000.0 + 0.5).to_int()
  if v < 0 {
    0
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
/// CUDA-backed super-resolution engine. GPU buffers live inside the native
/// library and are reused across frames; temporal history is also kept there.
pub struct CudaUpscaler {
  device_name : String
  vram_mb : Int32
}

///|
pub fn CudaUpscaler::available() -> Bool {
  mbt_vsr_cuda_available() != 0
}

///|
pub fn CudaUpscaler::last_error() -> String {
  cuda_error_string()
}

///|
pub fn CudaUpscaler::create() -> CudaUpscaler raise {
  if !CudaUpscaler::available() {
    raise Failure::Failure(
      "CUDA device is not available: " + cuda_error_string(),
    )
  }
  let buf = Bytes::make(256, b'\x00')
  let rc = mbt_vsr_cuda_device_name(buf, 256)
  let name = if rc == 0 {
    c_buffer_to_string(buf)
  } else {
    "unknown CUDA device"
  }
  let vram = mbt_vsr_cuda_device_memory_mb()
  { device_name: name, vram_mb: if vram > 0 { vram } else { 0 }, }
}

///|
pub fn CudaUpscaler::describe(self : CudaUpscaler) -> String {
  "cuda / \{self.device_name} (\{self.vram_mb} MiB)"
}

///|
pub fn CudaUpscaler::process(
  self : CudaUpscaler,
  frame : @core.Image,
  scale : Int32,
  sharpen : Double,
  temporal : Double,
  window : Int32,
  tile : Int32,
  roi : (Int32, Int32, Int32, Int32)?,
) -> @core.Image raise {
  let _ = self
  if scale < 1 || scale > 4 {
    raise Failure::Failure("scale must be within 1..4")
  }
  if window != 1 && window != 3 && window != 5 && window != 7 {
    raise Failure::Failure("window must be one of 1/3/5/7")
  }
  if tile != 0 && (tile < 32 || tile > 2048) {
    raise Failure::Failure("tile must be 0 (off) or within 32..2048")
  }
  let (roi_x, roi_y, roi_w, roi_h) = match roi {
    Some((rx, ry, rw, rh)) => {
      if rx < 0 || ry < 0 || rw <= 0 || rh <= 0 {
        raise Failure::Failure("roi must be x,y,w,h with x,y >= 0 and w,h > 0")
      }
      if rx + rw > frame.width || ry + rh > frame.height {
        raise Failure::Failure(
          "roi must be within the input frame (\{frame.width}x\{frame.height})",
        )
      }
      (rx, ry, rw, rh)
    }
    None => (0, 0, 0, 0)
  }
  let dst_w = frame.width * scale
  let dst_h = frame.height * scale
  let src = frame.to_rgba_bytes()
  let out = Bytes::make(dst_w * dst_h * 4, b'\x00')
  let rc = mbt_vsr_cuda_process(
    src,
    frame.width,
    frame.height,
    out,
    scale,
    to_milli(sharpen, 1500),
    to_milli(temporal, 900),
    window,
    tile,
    roi_x,
    roi_y,
    roi_w,
    roi_h,
    1,
  )
  if rc != 0 {
    raise Failure::Failure("CUDA process failed: " + cuda_error_string())
  }
  @core.Image::from_rgba_bytes(dst_w, dst_h, out)
}

///|
pub fn CudaUpscaler::reset_temporal(_self : CudaUpscaler) -> Unit {
  mbt_vsr_cuda_reset()
}

///|
/// FR-25: true when the loaded libvsr_cuda.so exports the batch entry
/// (older builds do not; the pipeline then falls back to per-frame calls).
pub fn CudaUpscaler::batch_available(self : CudaUpscaler) -> Bool {
  let _ = self
  mbt_vsr_cuda_batch_available() != 0
}

///|
/// FR-25: batched multi-frame inference on the CUDA path. Frames are packed
/// into one contiguous host buffer so the batch takes a single H2D transfer,
/// batched Lanczos launches (grid.z = batch) and a single D2H transfer; the
/// temporal finish pass runs in batch order, keeping the outputs
/// pixel-identical to per-frame execution. tile/roi are not part of the
/// batch path (the pipeline orchestration falls back to per-frame calls for
/// those options).
pub fn CudaUpscaler::process_batch(
  self : CudaUpscaler,
  frames : Array[@core.Image],
  scale : Int32,
  sharpen : Double,
  temporal : Double,
  window : Int32,
) -> Array[@core.Image] raise {
  let _ = self
  let batch = frames.length()
  if batch < 1 || batch > 8 {
    raise Failure::Failure("batch size must be within 1..8")
  }
  if scale < 1 || scale > 4 {
    raise Failure::Failure("scale must be within 1..4")
  }
  if window != 1 && window != 3 && window != 5 && window != 7 {
    raise Failure::Failure("window must be one of 1/3/5/7")
  }
  let w = frames[0].width
  let h = frames[0].height
  // session-style batch: frames go up/down one at a time through plain
  // per-frame H2D/D2H transfers (no host-side packing), while the GPU side
  // runs the Lanczos passes batched (grid.z = batch).
  if mbt_vsr_cuda_batch_begin(batch, w, h, scale, window) != 0 {
    raise Failure::Failure("CUDA batch begin failed: " + cuda_error_string())
  }
  for i in 0..<batch {
    if frames[i].width != w || frames[i].height != h {
      raise Failure::Failure(
        "batch frames must share one resolution (frame \{i} is \{frames[i].width}x\{frames[i].height}, expected \{w}x\{h})",
      )
    }
    if mbt_vsr_cuda_batch_upload(frames[i].to_rgba_bytes(), i) != 0 {
      raise Failure::Failure(
        "CUDA batch upload failed: " + cuda_error_string(),
      )
    }
  }
  let rc = mbt_vsr_cuda_batch_run(
    to_milli(sharpen, 1500),
    to_milli(temporal, 900),
    1,
  )
  if rc != 0 {
    raise Failure::Failure("CUDA batch process failed: " + cuda_error_string())
  }
  let dst_w = w * scale
  let dst_h = h * scale
  let dst_px = dst_w * dst_h * 4
  let results : Array[@core.Image] = []
  for i in 0..<batch {
    let out = Bytes::make(dst_px, b'\x00')
    if mbt_vsr_cuda_batch_download(out, i) != 0 {
      raise Failure::Failure(
        "CUDA batch download failed: " + cuda_error_string(),
      )
    }
    results.push(@core.Image::from_rgba_bytes(dst_w, dst_h, out))
  }
  results
}

///|
pub fn CudaUpscaler::release(_self : CudaUpscaler) -> Unit {
  mbt_vsr_cuda_shutdown()
}
