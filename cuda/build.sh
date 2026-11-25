#!/usr/bin/env bash
# 编译 CUDA 后端共享库：cuda/build/libvsr_cuda.so
# 需要 CUDA toolkit（nvcc）与可见的 NVIDIA GPU（用于探测算力）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
NVCC="${NVCC:-$CUDA_HOME/bin/nvcc}"

if [ ! -x "$NVCC" ]; then
  echo "nvcc not found at $NVCC (set NVCC=...)" >&2
  exit 1
fi

ARCH="86"
if command -v nvidia-smi >/dev/null 2>&1; then
  CAP="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '. ')"
  [ -n "$CAP" ] && ARCH="$CAP"
fi

mkdir -p "$ROOT/cuda/build"
echo "building libvsr_cuda.so (sm_$ARCH) ..."
"$NVCC" -O3 -std=c++17 -shared -Xcompiler -fPIC -arch="sm_$ARCH" \
  -o "$ROOT/cuda/build/libvsr_cuda.so" "$ROOT/cuda/vsr_cuda.cu" \
  -L"$CUDA_HOME/lib64" -lcudart \
  -Xlinker -rpath -Xlinker "$CUDA_HOME/lib64"

echo "done: $ROOT/cuda/build/libvsr_cuda.so"