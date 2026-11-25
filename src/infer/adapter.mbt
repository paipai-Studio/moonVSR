///|
/// FR-20: opaque handle to a model loaded through an `InferenceAdapter`.
/// The handle is adapter-specific (backend label + internal slot token) and
/// must only be passed back to the adapter that produced it.
pub struct ModelHandle {
  backend : String
  name : String
  token : Int32
}

///|
/// Public constructor so adapter packages (onnx, future runtimes) can mint
/// handles for their own loaded models.
pub fn ModelHandle::make(backend : String, name : String, token : Int32) -> ModelHandle {
  { backend, name, token }
}

///|
/// FR-20 unified inference adapter interface.
///
/// Every inference backend (CUDA, WebGPU, CPU sample model, future ONNX/NNAPI
/// runtimes) plugs into the pipeline through this trait, so callers never
/// touch backend-specific APIs. Lifecycle: `load_model` -> `set_input` (one
/// or more named tensors) -> `run` -> `release_model`; `release` tears the
/// whole adapter down. Any method after `release` must fail explicitly.
pub(open) trait InferenceAdapter {
  /// Load a model from `path` (backend-defined format) and return a handle.
  fn load_model(Self, String) -> ModelHandle raise
  /// Bind one named input tensor to the loaded model for the next run.
  fn set_input(Self, ModelHandle, String, Tensor) -> Unit raise
  /// Execute inference with the bound inputs and return output tensors.
  fn run(Self, ModelHandle) -> Array[Tensor] raise
  /// Free one loaded model; the handle becomes invalid afterwards.
  fn release_model(Self, ModelHandle) -> Unit raise
  /// Short human-readable description (backend + model capabilities).
  fn describe(Self) -> String
  /// Tear down the adapter itself; all handles become invalid.
  fn release(Self) -> Unit raise
}
