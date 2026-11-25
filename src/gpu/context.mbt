///|
pub struct GpuContext {
  instance : @wgpu.Instance
  adapter : @wgpu.Adapter
  device : @wgpu.Device
  queue : @wgpu.Queue
  adapter_name : String
  backend_name : String
}

///|
fn backend_label(code : UInt32) -> String {
  match code {
    @wgpu.BACKEND_TYPE_VULKAN => "vulkan"
    @wgpu.BACKEND_TYPE_METAL => "metal"
    @wgpu.BACKEND_TYPE_D3_D12 => "d3d12"
    @wgpu.BACKEND_TYPE_D3_D11 => "d3d11"
    @wgpu.BACKEND_TYPE_OPEN_GL => "opengl"
    @wgpu.BACKEND_TYPE_OPEN_GLES => "opengles"
    @wgpu.BACKEND_TYPE_WEB_GPU => "webgpu"
    @wgpu.BACKEND_TYPE_NULL => "null"
    _ => "unknown"
  }
}

///|
pub fn GpuContext::create() -> GpuContext raise {
  let instance = @wgpu.Instance::create()
  let adapter = instance.request_adapter_sync()
  let device = adapter.request_device_sync(instance)
  let queue = device.queue()
  {
    instance,
    adapter,
    device,
    queue,
    adapter_name: adapter.info_device(),
    backend_name: backend_label(adapter.info_backend_type_u32()),
  }
}

///|
pub fn GpuContext::describe(self : GpuContext) -> String {
  "\{self.backend_name} / \{self.adapter_name}"
}

///|
pub fn GpuContext::release(self : GpuContext) -> Unit {
  self.queue.release()
  self.device.release()
  self.adapter.release()
  self.instance.release()
}
