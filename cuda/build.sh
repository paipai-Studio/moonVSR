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

ARCH="${VSR_CUDA_ARCH:-86}"
# compute_cap 查询需要 450+ 后期的驱动；老驱动（如 450.80.02）不支持该字段，
# 探测失败时回退到 VSR_CUDA_ARCH（如 T4 = 75），避免 set -e 中断构建。
if command -v nvidia-smi >/dev/null 2>&1; then
  CAP="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '. ')" || true
  if [[ "${CAP:-}" =~ ^[0-9]+$ ]]; then
    ARCH="$CAP"
  fi
fi

mkdir -p "$ROOT/cuda/build"
echo "building libvsr_cuda.so (sm_$ARCH) ..."
# nvcc 10.1 及更早不支持 --std=c++17（10.2 起支持），探测后回退 c++14；
# 高版本 host 编译器（gcc 9+ 配老 nvcc）可用 NVCC_EXTRA_FLAGS 传
# --allow-unsupported-compiler。
NVCC_EXTRA_FLAGS="${NVCC_EXTRA_FLAGS:-}"
STD="c++17"
if ! echo | "$NVCC" -std=c++17 -x cu -E - -o /dev/null >/dev/null 2>&1; then
  echo "nvcc does not support --std=c++17; falling back to c++14"
  STD="c++14"
fi
"$NVCC" -O3 -std="$STD" -shared -Xcompiler -fPIC -arch="sm_$ARCH" \
  $NVCC_EXTRA_FLAGS \
  -o "$ROOT/cuda/build/libvsr_cuda.so" "$ROOT/cuda/vsr_cuda.cu" \
  -L"$CUDA_HOME/lib64" -lcudart \
  -Xlinker -rpath -Xlinker "$CUDA_HOME/lib64"

echo "done: $ROOT/cuda/build/libvsr_cuda.so"