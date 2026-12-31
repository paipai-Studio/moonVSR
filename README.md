# moonVSR

[![CI](https://github.com/paipai-Studio/moonVSR/actions/workflows/ci.yml/badge.svg)](https://github.com/paipai-Studio/moonVSR/actions/workflows/ci.yml)

基于 **MoonBit** 的 GPU 视频超分辨率工具。超分算子以 GPU compute 实现，MoonBit 负责管线编排、帧调度、参数打包与视频 IO，提供两个可切换的 GPU 后端：

- **CUDA 后端**（默认优先）：NVIDIA GPU 上实测可用，生产路径；
- **WebGPU 后端**：WGSL compute + `wgpu-native`，跨平台（Vulkan / Metal / D3D12，浏览器端可复用同一套着色器逻辑）。

## 管线

每帧经过三个 GPU compute pass：

| pass | 内容 | 输入 → 输出 |
| --- | --- | --- |
| 1 | 水平 7-tap Lanczos3 重采样 | `W×H` → `sW×H` |
| 2 | 垂直 7-tap Lanczos3 重采样 | `sW×H` → `sW×sH` |
| 3 | 边缘感知 USM 锐化 + 时序融合 | `sW×sH` → `sW×sH` |

- **边缘感知锐化**：3×3 高斯构造高频分量，按局部梯度幅值调制强度，平坦区不放大噪声。
- **时序融合**：TAA 风格邻域钳制（历史帧 clamp 到当前帧 3×3 邻域范围）后指数混合，抑制闪烁与拖影；窗口大小可配置（FR-11，`--window 1/3/5/7`）。
- 两个后端实现了同一套数学，**同一帧输出逐像素完全一致**（实测 maxdiff = 0）。

## 目录结构

```
src/core/       纯 MoonBit 算法库（无 GPU 依赖）
  image.mbt     RGBA8 图像（与 Bytes 零循环互转）
  ppm.mbt       PPM(P6) 读写
  lanczos.mbt   Lanczos3 核
  resample.mbt  CPU 参考实现：上采样 / 锐化 / 时序融合
  metrics.mbt   PSNR / 最大绝对误差
  raw.mbt       原始 YUV/RGB 帧输入与色彩矩阵（FR-03）
  cpu_upscaler.mbt  纯 CPU 后端，后端回退链终点（FR-24）
  quality_hints.mbt  无参考清晰度 / 压缩伪影定性提示（FR-42）
src/cuda/       CUDA 后端
  vsr_cuda_bridge.c  dlopen 运行时加载，缺少 CUDA 不影响启动
  upscaler.mbt       MoonBit FFI 绑定与帧接口
cuda/
  vsr_cuda.cu         三个 CUDA kernel + 设备缓冲复用
  build.sh            按 GPU 算力编译 libvsr_cuda.so
src/gpu/        WebGPU 后端
  shaders.mbt   三个 WGSL 着色器
  context.mbt   Instance / Adapter / Device
  upscaler.mbt  pipeline、bind group、回读
src/infer/      统一推理适配接口（FR-20/22）
  adapter.mbt       InferenceAdapter trait（加载/张量输入/推理/释放）
  tensor.mbt        通用张量（[1,H,W,C] 帧布局）
  precision.mbt     FP32/FP16/INT8 精度模式与量化模拟（FR-22）
  sample_model.mbt  示例 CPU 模型（JSON 权重，双线性 + 3x3 卷积）
  bridge.mbt        Image ↔ Tensor 桥接与单帧端到端驱动
  registry.mbt      本地模型注册表：注册/解析 + manifest 与 SHA-256 完整性校验（FR-23）
  sha256.mbt        SHA-256（FIPS 180-4，注册表文件完整性校验用）
src/onnx/       ONNX 模型加载（FR-21）
  proto.mbt         最小 protobuf wire-format 读写器
  model.mbt         ModelProto 解析 + 版本号/shape 自动校验
  adapter.mbt       OnnxAdapter（统一接口实现）+ NCHW 桥接
src/codec/      视频编码 / 质量后端
  encoder.mbt       ffmpeg 编码、码控与音轨封装；输出容器自动识别（.mp4/.mkv/.mov/.avi/.webm，FR-30）
  ffmpeg_encoder.c  ffmpeg 编码桥：popen 流式喂帧，H.264/H.265 封装（FR-30）
  video_decode.mbt  视频解码 + 元信息探测：VideoDecoder（流式 RGB24）、probe_video（ffprobe JSON → 分辨率/fps/codec/HDR 标签）、时间/帧范围构造（FR-01/02/05/06）
  ffmpeg_bridge.c   ffmpeg/ffprobe popen 桥：解码管道 open/read/close + ffprobe JSON 采集 + 二进制可用性探测
  vmaf.mbt          VMAF 后端编排、libvmaf JSON 解析（FR-41）
  vmaf_bridge.c     临时 RGB24 流写入 / 后端命令执行（FR-41）
src/api/        可选本地 HTTP API（FR-53）
  job.mbt           作业请求解析、CLI 参数隔离、进度解析
  server.mbt        async HTTP 路由、作业队列/子进程/结果查询
  openapi.mbt       OpenAPI 3.0 文档
src/sdk/        MoonBit SDK：Session + 单帧/文件/目录辅助（FR-54）
  sdk.mbt           Session（open/upscale/upscale_checked/release）、upscale_frame/ppm/dir
examples/sdk_upscale/  SDK 最小可运行示例（FR-54）
cmd/api/        本地 HTTP API 可执行入口（moonbit-vsr-api）
cmd/main/       命令行入口（--engine auto|cuda|webgpu；infer 按格式分发到适配器）
cmd/wasm/       Wasm 精简管线入口（FR-26）
docs/http_api.md  本地 HTTP API 接口文档
docs/nfr.md       NFR 验收记录（性能/资源/稳定性/安全/兼容性）
tools/          demo、视频管线、运行监控、各 FR 验收矩阵脚本
fixtures/       测试样本（fixtures/models/ 为 FR-20/21/22 示例模型文件）
```

## 安装

**作为 MoonBit 库依赖**（[mooncakes.io](https://mooncakes.io/docs/IvanAXu/moonvsr)，含 SDK 与超分核心）：

```bash
moon add IvanAXu/moonvsr
```

库内可复用入口：`src/sdk`（Session 单帧/文件/目录超分，FR-54）、`src/core`（纯算法：Lanczos3 / 边缘锐化 / 时序融合 / PSNR，无 GPU 依赖）、`src/codec`（视频解码探测与编码编排）。最小可运行示例：

```bash
moon run examples/sdk_upscale -- \
  --model fixtures/models/sample_unsharp_v1.json \
  --in frame.ppm --out out.ppm
```

**作为命令行工具**：克隆源码构建（需 MoonBit 工具链，安装方式见 [moonbitlang.com](https://www.moonbitlang.com/download/)，步骤见下文[构建](#构建)）：

```bash
git clone https://github.com/paipai-Studio/moonVSR.git
cd moonVSR
moon build --target native --release
```

**系统依赖**：

| 依赖 | 用途 | 缺失时的影响 |
| --- | --- | --- |
| ffmpeg / ffprobe | 视频容器解码、编码与音轨透传（`apt install ffmpeg`） | 仅视频路径不可用；单帧 / 帧序列 / raw / SDK 路径不需要 |
| CUDA toolkit (nvcc) | 编译 CUDA 后端（`cuda/build.sh`） | 自动回退 WebGPU → CPU（FR-24 回退链） |
| Node.js 20 | `moon update` 拉取 wgpu_mbt 预构建产物 | 依赖获取失败 |

构建完成后验证安装：

```bash
./moonbit-vsr probe      # 打印 CUDA / WebGPU / CPU 设备状态与回退链
```

## 构建

```bash
# 1) CUDA 后端（可选，但推荐；需要 nvcc）
cuda/build.sh

# 2) MoonBit 主程序
moon build --target native --release
```

产物：`_build/native/release/build/cmd/main/main.exe`。CUDA 库在运行时按 `$VSR_CUDA_LIB` → `./cuda/build/` → `<项目根>/cuda/build/` 顺序查找；找不到时自动回退 WebGPU。

仓库根目录另提供稳定的 CLI 包装器 `./moonbit-vsr`（优先 release 产物，缺失时回退 debug），可直接作为命令入口使用：

```bash
./moonbit-vsr --help
./moonbit-vsr --version
```

可选本地 HTTP API（FR-53）同样有包装器 `./moonbit-vsr-api`，构建后可直接启动：

```bash
./moonbit-vsr-api --host 127.0.0.1 --port 8080 --max-jobs 4
```

### 持续集成（GitHub Actions）

`.github/workflows/ci.yml` 在 `push`（main）、`pull_request` 与手动触发时运行：

- 安装 MoonBit（优先复用 `~/.moon` 与 `.mooncakes` 缓存）与 Node.js 20（wgpu_mbt 预构建）；
- `moon update` → `moon check --target native --no-mbti` → `moon build --target native`；
- 运行与硬件无关的单元测试：`src/core`、`src/codec`、`src/api`、`src/infer`、`src/onnx`、`src/sdk`、`cmd/main`、`cmd/wasm`；CUDA/WebGPU 真机测试不在托管 runner 上运行；
- 构建 wasm 目标并执行 FR-26 验收（`tools/wasm_matrix.sh`，Node.js + `moonrun`），校验 wasm 产物与 native 输出逐字节一致；
- 执行推理层验收 FR-20/21/22/23（`infer/onnx/precision/registry_matrix.sh`，纯 CPU 示例模型、零 GPU 依赖，合计约 2 秒）；
- 执行 FR-54 SDK 验收（`tools/sdk_matrix.sh`，纯 CPU 示例模型，零 GPU/ffmpeg 依赖）；
- 执行 NFR 汇总验收（`tools/nfr_matrix.sh`；性能类目标在托管 runner 上输出 MEASURE/SKIP，资源/稳定性/安全用例为硬断言）；
- 安装 ffmpeg 后执行 FR-12/30/31/32/33/40/41/42/50/51/52/53 验收脚本（FR-41 在无 libvmaf 时自动使用 stub；FR-30~33 的显式 `--engine cuda` 用例在 runner 上走 FR-24 回退路径，断言的输出属性与引擎无关）；
- 失败时上传 `ci-diagnostics.txt`（git 状态、MoonBit/Node/ffmpeg 版本与 libvmaf 可用性、native/wasm 构建产物列表）。

## 用法

所有示例使用仓库根目录的包装器 `./moonbit-vsr`：它执行 release/debug 中较新的产物（时间相同优先 release），因此**无需**把 `main.exe` 加入 `PATH`，也不要在仓库根直接输入 `main.exe`（会 command not found）。需要指定其他产物时，设置 `MOONVSR_BIN=/path/to/main.exe` 即可。

```bash
./moonbit-vsr probe      # 查看 CUDA / WebGPU 设备状态
```

```bash
# 单帧
./moonbit-vsr upscale --in in.ppm --out out.ppm --scale 2 --sharpen 0.6

# 帧序列（时序融合跨帧生效，窗口可配置）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    --sharpen 0.6 --temporal 0.2 --window 3 --engine auto

# 视频容器直接输入（FR-01/02）：CLI 内部自动 probe + ffmpeg 解码，
# 与 bash 脚本 tools/ffmpeg_vsr.sh 功能等价但无需外部抽帧/编码管道。
# --in 扩展名为视频容器（.mp4/.mov/.mkv/.avi/.webm/.ts/.m4v/.mts）时自动路由。
./moonbit-vsr upscale --in in.mp4 --out out_2x.mp4 --scale 2
./moonbit-vsr upscale --in in.mkv  --out out_4x.mkv  --scale 4 --sharpen 0.6 --temporal 0.2
./moonbit-vsr upscale --in in.mov  --out out.avi     --scale 2 --tile 256
./moonbit-vsr upscale --in in.webm --out-dir frames_out/ --scale 2   # 视频 → PPM 帧

# 视频输入指定片段（FR-05）：时间区间 5~20 秒，或帧范围 100~500（闭区间）
./moonbit-vsr upscale --in in.mp4 --out clip.mp4 --scale 2 --start 5.0 --end 20.0
./moonbit-vsr upscale --in in.mp4 --out clip.mp4 --scale 2 --start-frame 100 --end-frame 500

# 音轨选择（FR-04）：--audio-track all（默认，全部 -c:a copy 流复制透传）/ none / 0,2（索引逗号分隔）
./moonbit-vsr upscale --in in.mp4 --out out.mp4 --scale 2 --audio-track none
./moonbit-vsr upscale --in in.mkv --out out.mkv --scale 2 --audio-track 1

# HDR 输入（FR-06）会自动检测 color_transfer / codec_tag 并显式提示，
# 不静默降级；DV 动态元数据不保留，会单独 WARNING。

# 流水线配置（FR-12）：模型预设 / tile 分块 / 配置文件复现
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    --model fast --tile 256 --config-out effective.cfg   # 保存生效配置
./moonbit-vsr upscale --in-dir frames/ --out-dir out2/ --config effective.cfg  # 复现

# ROI 区域超分（FR-14）：只增强指定区域，其余保持未增强内容
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    --sharpen 0.6 --roi 40,30,240,120

# 画质档位（FR-15）：速度优先 / 均衡 / 画质优先；显式参数覆盖档位内对应项
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --quality quality
./moonbit-vsr quality    # 打印三档参数模板与说明

# 时域稳定性开关（FR-16）：off 硬关闭时序融合（temporal=0），显式 --temporal 仍优先
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --anti-flicker off
tools/stability_demo.sh    # 生成 off/on 并排对比样例 + 帧间闪烁度量

# 断点续跑（FR-17）：中断后从上次进度继续，续跑输出与一次跑完逐像素一致
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --temporal 0.4 --window 5 --resume

# 指定后端 / 基准测试
./moonbit-vsr upscale ... --engine webgpu
./moonbit-vsr bench --width 1280 --height 720 --scale 2 --iters 100 --engine cuda
```

`--engine`：`auto`（默认，CUDA 可用则用 CUDA）、`cuda`、`webgpu`。

### 运行监控

目录模式逐帧打印进度（帧号、单帧耗时、均值、ETA），结束输出 `summary`（avg/min/max/fps）。

```bash
# 运行的同时每秒采样 GPU 利用率/显存/功耗/温度和进程 CPU，结束汇总峰值
tools/run_monitored.sh ./_build/native/release/build/cmd/main/main.exe \
    bench --width 1280 --height 720 --scale 2 --iters 800 --engine cuda

# 只看 GPU
tools/gpu_watch.sh
```

### 输出一致性校验

视频管线编码完成后会自动校验，不通过即以非零码退出（`SKIP_VERIFY=1` 可跳过）。也可单独使用：

```bash
tools/verify_video.sh source.mp4 output_2x.mp4 2
```

校验 8 项基本要素：帧数、帧率、时长（容差 `max(50ms, 1.5 帧)`）、分辨率（源 × scale）、画面宽高比、音轨数量与时长、全片解码错误、像素格式（不一致仅告警）；源为 HDR10/HLG 时自动启用第 9 项——色彩标签逐值一致、输出 10-bit、mastering display / light level 逐值一致（SDR 源跳过，保持 8 项结构）。结果分 PASS / WARN / FAIL，退出码 `0`（通过）/ `1`（不通过）/ `2`（文件损坏或参数错误）。

```
  [PASS] frame count    30 == 30
  [PASS] frame rate     30/1
  [PASS] duration       1.000000s (delta 0.000s <= 0.050s)
  [PASS] resolution     640x360 == 320x180 x2
  [PASS] aspect ratio   ratio 1.777778 (SAR 1:1) ≈ 源 1.777778
  [PASS] audio tracks   1 条，时长 delta <= 1s
  [PASS] decode         全片解码无错误
  [PASS] pix_fmt        yuv420p
result  : PASS  (8 项通过, 0 项告警, 0 项失败)
```

已用异常样本验证可拦截：少 1 帧、分辨率偏差 2px、音轨丢失、文件截断。

### 试运行 / 视频端到端

```bash
# 自动生成测试视频，对比双线性/双三次/moonVSR
tools/demo.sh
tools/demo.sh 4

# 方式一：CLI 原生视频输入（推荐，无需外部抽帧/编码管道）
./moonbit-vsr upscale --in in.mp4 --out out.mp4 --scale 2 --sharpen 0.6 --temporal 0.2

# 方式二：bash 脚本包装（等价于方式一，但提供更多音轨透传与片段选择控制）
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2
```

CLI 原生路径（`run_upscale_video`）的内部流程与 bash 脚本等价：`ffprobe` 探测元信息（分辨率/**分数帧率 r_frame_rate 原串**/SAR/**显示旋转**/codec + **HDR 标签与静态 side data 扫描**：stream 级 color_transfer/primaries/color_matrix + 前 5 帧的 Mastering display / Content light level / Dolby Vision 标记）→ `ffmpeg -f rawvideo -pix_fmt rgba pipe:1` 解码管道（无 `-r`，逐帧原样交出，不重采样）→ MoonBit `VideoDecoder` 逐帧读取 → 复用 `Processor` 管线（三后端自动路由）→ `FfmpegEncoder` 流式喂帧编码，输出 `-r` 使用源分数帧率原串（如 `30000/1001`）、SAR 经 `setsar` 回写（显式 `1:1` 也保留）、**显示旋转按容器写回**（MP4: `rotate`、MKV: `rotation`，写后校验，老版 ffmpeg muxer 不支持时输出明确警告而非静默丢失）；HDR 源经 x265 时通过 `-x265-params` 透传 `master-display` / `max-cll` 并以 10-bit（Main10）重编码。默认 `--audio-track all` 时输入容器音轨以 `-c:a copy` 流复制回输出。bash 脚本保留作为能力等价的替代路径，两者输出逐像素一致。

## 实测数据

**CUDA 后端（NVIDIA A16, sm_86）**

| 分辨率 | 缩放 | 帧耗时 | 帧率 | GPU 利用率 | 显存 | 功耗 |
| --- | --- | --- | --- | --- | --- | --- |
| 320×180 → 640×360 | 2× | 2.65 ms | 377 fps | — | — | — |
| 1280×720 → 2560×1440 | 2× | 9.4 ms | 106 fps | 峰值 70% | 124 MiB | 32 → 41.9 W |

同期 WebGPU 后端只能落到 Mesa `llvmpipe`（软件 Vulkan），720p→1440p 为 396 ms/帧，CUDA 后端约 **42 倍**。

**画质**（`testsrc2` 640×360 原始 → 降采样 320×180 → 2× 重建，30 帧平均）：

| 方法 | PSNR | SSIM |
| --- | --- | --- |
| 双线性 | 28.16 dB | 0.9179 |
| 双三次 | 29.25 dB | 0.9250 |
| 本方案 Lanczos3（sharpen=0） | 29.21 dB | 0.9108 |
| **本方案 Lanczos3 + 边缘锐化** | **30.35 dB** | 0.9142 |

> SSIM 由 ffmpeg 在 YUV 域计算，对锐化敏感；PSNR 提升主要来自锐化与 Lanczos 核。

**数值一致性**：CUDA 输出与独立 CPU 参考实现 PSNR ≈ 55.6 dB（maxdiff 3，f32 舍入级）；CUDA 与 WebGPU 后端输出 maxdiff = 0。

## 测试

```bash
moon test --target native      # 单元测试 159 个：codec 7 + main 70 + core 36 + infer 21 + onnx 14 + api 5 + wasm 3 + sdk 3（gpu/cuda 用例需 GPU 硬件）
tools/test_cases.sh --with-unit   # 完整测试案例集（10 个用例，自动构造正/异常视频）
tools/native_matrix.sh            # FR-01/04/05/06 原生视频路径自检矩阵（分数帧率/音轨/SAR/HDR 端到端）
tools/container_matrix.sh         # FR-01 容器支持矩阵（MP4/MOV/MKV/AVI/WebM）
tools/codec_matrix.sh             # FR-02 编码支持矩阵（H.264/H.265/VP9）
tools/raw_matrix.sh               # FR-03 原始帧序列输入（YUV/RGB）
tools/audio_matrix.sh             # FR-04 音轨透传/选择/音画同步
tools/range_matrix.sh             # FR-05 指定时间区间/帧范围（起止帧误差 0）
tools/hdr_matrix.sh               # FR-06 HDR10/HLG 元数据识别与保留（明确提示）
tools/scale_matrix.sh             # FR-10 x2/x4 超分倍率与输出尺寸关系
tools/window_matrix.sh            # FR-11 时序窗口 1/3/5/7 与边界收缩策略
tools/config_matrix.sh            # FR-12 模型/tile/配置绑定与可复现
tools/tile_matrix.sh              # FR-13 大分辨率 tile 推理不崩溃、拼接无缝
tools/roi_matrix.sh               # FR-14 ROI 区域超分（ROI 外保持原始内容）
tools/quality_matrix.sh           # FR-15 画质档位 speed/balanced/quality 模板与覆盖优先级
tools/stability_matrix.sh         # FR-16 时域稳定性开关 anti-flicker 与主观对比样例
tools/resume_matrix.sh            # FR-17 断点续跑（跳过完好帧/重放历史/输出一致）
tools/infer_matrix.sh             # FR-20 统一推理适配接口接入示例模型端到端
tools/onnx_matrix.sh              # FR-21 ONNX 加载与版本号/shape 自动校验
tools/precision_matrix.sh         # FR-22 FP32/FP16/INT8 精度切换与输出标识
```

所有 `tools/*_matrix.sh` 的 fixtures 样本统一由脚本自动生成并缓存复用：复用前先做全片解码校验，样本损坏或与期望参数不符（FR-02 六项全量比对、FR-05 校验帧数与分辨率）时自动重建，生成失败即清理残留，部分脚本另提供 `--regen/--force` 强制重建。

`tools/test_cases.sh` 用例一览：

| ID | 场景 | 期望 |
| --- | --- | --- |
| V01 | 正常输出（含音轨、SAR 正确） | exit 0 / 8 项 PASS |
| V02 | 少 1 帧 | exit 1 / frame count |
| V03 | 分辨率偏 2px | exit 1 / resolution |
| V04 | 输出未放大（scale 不符） | exit 1 / resolution |
| V05 | 帧率被改成 25 | exit 1 / frame rate（连带帧数、时长） |
| V06 | 音轨丢失 | exit 1 / audio tracks |
| V07 | 文件截断（moov 缺失） | exit 2 / metadata |
| V08 | 不传 scale，自动推断倍率 | exit 0 |
| E01 | 视频管线端到端（含自动校验） | exit 0 / PASS |
| U01 | MoonBit 全部单元测试 | 16/16 |

`--keep` 保留 fixture 与失败日志；失败用例会写 `fail_<ID>.log`。

### 原生视频路径自检矩阵（验收回归防护）

2026-12-31 验收失败的复盘结论：原生路径（`run_upscale_video`）此前没有
任何矩阵覆盖——audio/container/hdr/range 矩阵全部只测 bash 管线或帧序列
路径，四类缺陷（分数帧率被整数截断、`--audio-track` 默认丢音轨、HDR10
元数据以非法 ffmpeg 选项拼接导致编码失败、SAR 未写回）直到人工验收才暴露。

两层自检防此类回归：

1. **单元级**（`moon test src/codec cmd/main`）固化关键约束：解码命令禁止
   输出侧 `-r`（防重采样回归）、分数 fps/SAR 校验边界、HDR 元数据必须是
   `-x265-params` 键值形式（裸 `-master-display` 会让 ffmpeg 直接退出）。
2. **端到端**（`tools/native_matrix.sh`）把验收要点固化为 12 个用例，
   与 `verify_video.sh`/`verify_audio.py`/`verify_hdr.py` 逐条联动：

| ID | 用例 | 校验 |
| --- | --- | --- |
| N01 | 29.97fps + 双音轨 + SAR 9:8 | 帧率精确一致、音轨流复制透传、宽高比保持 |
| N02 | 23.976fps | 分数帧率保持 |
| N03/N04 | HDR10 / HLG | 10-bit 输出 + 元数据逐值一致 |
| N05–N07 | `--audio-track 1 / none / 0,1` | 选择、丢弃、多选与音画同步 |
| N08/N09 | 帧范围 / 秒范围 | 帧数精确 + 透传音轨裁剪对齐 |
| N10 | MKV 往返 | 容器无关的关键属性保持 |
| N11/N12 | 显式 h264+HDR / h265+SDR | 明确警告不静默降级 / 编码器选择生效 |
| N13 | 旋转源（rotate=90） | probe 检测 + 按容器写回 + 写后校验（老版 muxer 不写时必须有明确警告） |

```bash
tools/native_matrix.sh            # 12 用例，样本缓存于 fixtures/native/
tools/native_matrix.sh --regen    # 强制重建样本
KEEP=1 tools/native_matrix.sh     # 保留工作目录排查失败用例
```

### 容器支持矩阵（FR-01）

CLI 原生视频输入（`run_upscale_video`）与 bash 脚本包装两条路径均覆盖 MP4/MOV/MKV/AVI/WebM，内部统一走 `VideoDecoder` + `ffmpeg_bridge.c` popen 解码管道。CLI 路径通过 `--in` 扩展名自动路由，bash 脚本路径使用 `tools/ffmpeg_vsr.sh`：

```bash
# CLI 原生路径：--in 扩展名自动识别视频容器
./moonbit-vsr upscale --in in.mp4  --out out.mp4  --scale 2
./moonbit-vsr upscale --in in.mov  --out out.mov  --scale 2
./moonbit-vsr upscale --in in.mkv  --out out.mkv  --scale 2
./moonbit-vsr upscale --in in.avi  --out out.avi  --scale 2
./moonbit-vsr upscale --in in.webm --out out.webm --scale 2

# bash 脚本路径（验收矩阵使用）
tools/container_matrix.sh                 # 10s 样本 + 解码检查 + 完整超分管线
tools/container_matrix.sh --decode-only   # 只做解码检查（缓存命中时约 3 秒）
tools/container_matrix.sh --seconds 3     # 调试用短样本（文件名 sample_3s.*，不覆盖 10s 样本）
tools/container_matrix.sh --regen         # 忽略缓存，强制重新生成样本
```

为每种容器生成 1 个 10 秒样本（320×180 / 30fps / 含音轨，保存在 `fixtures/containers/`），先做全片解码检查，再走「抽帧 → GPU 超分 → 重编码 → 一致性校验」全链路。样本按秒数命名（`sample_10s.mp4` 等）；复用前会校验（解码无错误 + 时长与 `--seconds` 匹配），校验通过直接复用并在表格行尾标注 `(cached)`，样本缺失、损坏或时长不符时自动重建，`--regen` 强制重建。

| 容器 | 编码 | 帧数 | 解码 | 超分+校验 |
| --- | --- | --- | --- | --- |
| MP4 | H.264 / AAC | 300 | ok | PASS |
| MOV | H.264 / AAC | 300 | ok | PASS |
| MKV | H.264 / AAC | 300 | ok | PASS |
| AVI | MPEG-4 / MP3 | 300 | ok | PASS |
| WebM | VP9 / Opus | 300 | ok | PASS |

实测 **FR-01：5/5 通过**（缓存复用时全链路约 49 秒，`--decode-only` 约 3 秒，`--regen` 全量重建约 53 秒）。样本可随时删除后由脚本重新生成。

### 音轨透传与选择（FR-04）

CLI 原生路径通过 `--audio-track` 参数控制视频输入时的音轨处理：

```bash
# CLI 原生路径：video input 时 --audio-track 选择音轨（默认 all = 全部流复制透传）
./moonbit-vsr upscale --in in.mp4 --out out.mp4 --scale 2          # 透传全部音轨（-c:a copy，默认）
./moonbit-vsr upscale --in in.mp4 --out out.mp4 --scale 2 --audio-track none    # 明确丢弃音轨
./moonbit-vsr upscale --in in.mkv --out out.mkv --scale 2 --audio-track 0,2    # 保留第 1、3 条
./moonbit-vsr upscale --in in.mp4 --out out.mp4 --scale 2 --audio in.wav       # mux 外部音轨文件（AAC 重编码 + -shortest）
```

两条路径的音频处理一致：音轨以流复制（`-c:a copy`）透传，不重编码、不丢轨；范围选择（`--start/--end`、`--start-frame/--end-frame`）会把音轨裁剪到处理区间。

```bash
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2                # 透传全部音轨（默认）
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --audio 1      # 只保留第 2 条
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --audio 0,2    # 保留第 1、3 条
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --audio none   # 移除音轨
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --audio 2,0    # 顺序可控
```

输出校验会按选择核对：音轨数量、逐轨 `codec/sample_rate/channels/packets` 与源对应轨一致（证明真透传）、`language/title` 保留、每条音轨的 `start_time/duration` 与输出视频对齐（容差 `max(50ms, 1.5 帧)`）。

`tools/audio_matrix.sh`（10 秒 3 音轨样本，保存于 `fixtures/audio/`）实测：

| 用例 | 选择 | 输出音轨 | 语言顺序 | 同步 |
| --- | --- | --- | --- | --- |
| A01 | all | 3 | eng,chi,jpn | ok |
| A02 | 1 | 1 | chi | ok |
| A03 | 0,2 | 2 | eng,jpn | ok |
| A04 | none | 0 | - | ok |
| A05 | 2,0 | 2 | jpn,eng | ok |

实测 **FR-04：6/6**（5 个正向 + 1 个负向：越界索引被拒绝）。

### 原始帧序列输入（FR-03）

CLI 原生支持 headerless 原始帧序列（不经过 ffmpeg 解码），直接读入并逐帧超分：

```bash
./moonbit-vsr upscale --in-raw frames.yuv --raw-format yuv420p \
    --width 320 --height 180 --out-dir out --scale 2 \
    [--color-matrix bt601|bt709] [--color-range limited|full] [--limit N]
```

支持格式：`rgb24`、`bgr24`、`rgba`、`bgra`、`yuv420p`、`yuv422p`、`yuv444p`、`nv12`（均为 8bit）。YUV→RGB 按 BT.601/BT.709 + limited/full range 转换（默认 BT.601 limited，与 ffmpeg 默认一致）；4:2:0/4:2:2 的色度按最近邻上采样，纯色区域无影响，高饱和细节边缘可能有轻微色度块状。

验收脚本构造 10 帧已知图案（左上帧号编码块 + 9 个纯色块，含黑/白用于 range 检查），转成 8 种 raw 格式后走原生读取与超分，再校验帧序与颜色：

| 格式 | 帧序 | 最大通道误差 |
| --- | --- | --- |
| rgb24 / bgr24 / rgba / bgra | ok | 0 |
| yuv420p / yuv422p / yuv444p / nv12 | ok | 1 |

实测 **FR-03：9/9**（8 个正向格式 + 1 个负向：把 rgb24 当 bgr24 解码必须被识别为颜色错误）。

```bash
tools/raw_matrix.sh
tools/raw_matrix.sh --limit 3   # 调试
```

### 编码支持矩阵（FR-02）

```bash
tools/codec_matrix.sh                 # 样本缓存复用 + 元数据断言 + 解码 + 超分
tools/codec_matrix.sh --decode-only
tools/codec_matrix.sh --seconds 3     # 调试用（帧数期望变化时样本自动重建）
tools/codec_matrix.sh --regen         # 忽略缓存，强制重新生成样本
```

每种编码生成 1 个 10 秒样本（分辨率/帧率刻意不同，避免「读死值」），断言 `codec / width / height / fps / pix_fmt / frames` 与生成参数完全一致。样本按参数全量校验后才复用（`codec/width/height/fps/pix_fmt/frames` 六项与期望一致），任一不符或损坏即自动重建，`--regen` 强制重建；`--seconds` 改变帧数期望后缓存自动失效。

| 编码 | 样本 | 读取结果（宽高 / 帧率 / 像素格式 / 帧数） | 解码 | 超分+校验 |
| --- | --- | --- | --- | --- |
| H.264 | sample_h264.mp4 | 320×180 / 30-1 / yuv420p / 300 | ok | PASS |
| H.265 / HEVC | sample_hevc.mp4 | 480×270 / 25-1 / yuv420p / 250 | ok | PASS |
| VP9 | sample_vp9.webm | 640×360 / 24-1 / yuv420p / 240 | ok | PASS |
| HEVC 10bit | sample_hevc10.mkv | 320×180 / 30-1 / yuv420p10le / 300 | ok | —（仅读取/解码） |

实测 **FR-02：4/4 通过**（样本缓存复用时约 80 秒，`--decode-only` 约 3 秒；无缓存时 x265 编码 4 个样本约多花 30 秒）。样本位于 `fixtures/codecs/`（约 2.2 MB）。

元数据读取统一走 `tools/probe_video.sh`（`key=value` 或 `--json`），可直接被其他脚本/程序复用：

```bash
$ tools/probe_video.sh fixtures/codecs/sample_hevc.mp4
file=fixtures/codecs/sample_hevc.mp4
codec=hevc
width=480
height=270
fps=25/1
fps_value=25.000
pix_fmt=yuv420p
duration=10.000000
frames=250
audio=1
```

> 10bit 样本只验证「像素格式读取 + 解码」；超分帧缓冲固定 8bit，10bit 输入会被转换为 8bit 输出，因此不纳入输出一致性比对。

该用例同时暴露并修复了三个跨容器兼容问题：

- 重编码阶段的 `-shortest` 会在音频略短时截掉末尾视频帧 → 已移除，保证输出帧数严格等于输入；
- AVI 容器 header 的 `nb_frames` 会虚报（301 vs 实际 300）→ 校验改用实际解码帧数 `nb_read_frames`；
- Matroska/WebM 的视频/音频流没有 `stream duration` → 回退到容器时长比较。

### 指定时间区间 / 帧范围处理（FR-05）

CLI 原生路径与 bash 脚本均支持只处理片段，起止帧误差 0（验收要求 ≤ 1 帧）：

```bash
# CLI 原生路径（时间区间、帧范围两套选择器均可）
./moonbit-vsr upscale --in in.mp4 --out clip.mp4 --scale 2 --start 1.0 --end 2.0
./moonbit-vsr upscale --in in.mp4 --out clip.mp4 --scale 2 --start-frame 30 --end-frame 59
./moonbit-vsr upscale --in in.mp4 --out clip.mp4 --scale 2 --end 0.5

# bash 脚本路径（等价）
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --start 1.0 --end 2.0
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.2 --start-frame 30 --end-frame 59
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 --end 0.5
```

映射规则：`--start` 就近取整 `round(start×fps)`，`--end` 向下取整 `floor(end×fps−0.5)`，保证 `[1.0, 2.0)` @30fps 精确对应帧 30..59；越界自动钳制到有效范围，起止倒置（空区间）报错退出（exit 2）。范围模式下音轨随视频同步截取（`-ss SF/fps -t N/fps`，仍 `-c:a copy`），输出校验改为按期望帧数/时长比对。

验收脚本 `tools/range_matrix.sh` 生成 300 帧样本（缓存于 `fixtures/range/sample_frames.mp4`，复用前校验实际帧数与分辨率，不符或损坏自动重建，`--regen` 强制重建），每帧左上角用 12 个黑白块编码帧号（低位在前，支持 < 4096；黑白是 limited range 往返的精确锚点，量化误差不会翻转位判定——此前用灰度值直接编码帧号，±1~3 的编解码误差导致帧号误读），处理后回读输出片段的首末帧号断言完全一致：

| 用例 | 请求 | 期望帧 | 实测首末 |
| --- | --- | --- | --- |
| R01 | `--start-frame 30 --end-frame 59` | 30 | 30..59 |
| R02 | `--start-frame 0 --end-frame 0` | 1 | 0..0 |
| R03 | `--start 1.0 --end 2.0` | 30 | 30..59 |
| R04 | `--start 2.5 --end 3.0` | 15 | 75..89 |
| R05 | `--start-frame 290 --end-frame 299` | 10 | 290..299 |
| R06 | `--start-frame 250 --end-frame 400`（越界钳制） | 50 | 250..299 |
| R07 | `--end 0.5` | 15 | 0..14 |
| R08 | 起止倒置（负向） | — | 被拒绝 |

实测 **FR-05：8/8 通过**（另验证单边界 `--start-frame 295` → 295..299），首末帧误差 0。样本位于 `fixtures/range/`。

### HDR10 / HLG 元数据识别与保留（FR-06）

CLI 原生路径（`run_upscale_video`）通过 `probe_video()` 驱动的 ffprobe JSON 解析：

1. **流级色彩标签**（`color_transfer`/`color_primaries`/`color_space`/`codec_tag_string`）——快速路径，覆盖 Matroska/WebM/MP4 主容器；
2. **帧级 side data**（`Mastering display metadata`、`Content light level`）——ffprobe 命令额外带 `-show_frames -select_streams v -read_intervals %+#5`，对首个视频流的前 5 帧逐个扫 `side_data_list` 数组，覆盖某些 MOV/MP4 把 HDR 静态元数据只写到 NALU 上的变体。

| 检测逻辑 | 识别结果 |
| --- | --- |
| `color_transfer = smpte2084` | HDR10（PQ） |
| `color_transfer = arib-std-b67` | HLG |
| `codec_tag_string ∈ {dvh1, dvhe, dva1, dvav}` | Dolby Vision（额外 WARNING） |
| `side_data_list.side_data_type = Mastering display metadata` | has_mastering_display=true（10 个数值字段，逐值读入 VideoInfo） |
| `side_data_list.side_data_type = Content light level metadata` | has_content_light_level=true（max_content / max_average） |
| 以上均不满足 | SDR |

两种路径（CLI 原生 + bash 脚本）均在管线开始时显式提示，不静默降级。CLI 原生路径走 MoonBit encoder（内部 8bit pixel buffer），通过 `build_hdr_encode_args()` 把扫描到的 HDR metadata 拼入 ffmpeg 编码参数——两个编码器都写颜色标签子集（transfer/primaries/colorspace），x265 额外通过 `-x265-params` 携带 `master-display` / `max-cll`（x265 选项键，数值换算回 x265 整数域：xy×50000、lum×10000），且 HDR + h265 输出固定 10-bit（`yuv420p10le`，Main10）；HDR 输入未显式指定 `--codec` 时自动切 h265，显式 `--codec h264` 保留选择并警告仅保留色彩标签。bash 脚本路径同样做 10bit 重编码（`-pix_fmt yuv420p10le`），用于 HDR 源的完整像素精度保留。

```
[hdr] input is HDR10 (transfer=smpte2084, primaries=bt2020nc, mastering-display=yes, content-light=yes); internal upscale is 8-bit, HDR metadata passes through on h265 encode
[hdr] hint: HDR static metadata round-trip requires --codec h265; x264 only keeps color tags (transfer/primaries/colorspace)
[hdr] WARNING: Dolby Vision detected (tag=dvh1) — DV RPU 动态元数据无法在重编码中保留，仅保留基础层与色彩标签；re-encode with x265 if HDR10 fallback is acceptable
```

| 输入 | 提示 | CLI 原生路径处理 | bash 脚本路径处理 |
| --- | --- | --- | --- |
| HDR10（smpte2084 + mastering display / CLL） | `[hdr] input is HDR10 ...` | 10bit h265 重编码，`-x265-params` 写入 `master-display / max-cll / color tags`；显式 h264 仅保留 color tags 并警告 | 完整 10bit 重编码，metadata + 像素精度均保留 |
| HLG（arib-std-b67） | `[hdr] input is HLG ...` | 10bit h265 重编码，color tags + CLL（`max-cll`）透传 | 完整 10bit 重编码 |
| Dolby Vision（dvh1/dvhe tag） | `[hdr] WARNING ... DV RPU ...` | 基础层 + color tags 保留，RPU 动态元数据明示不保留 | 同左 |
| SDR | 无 HDR 日志 | 正常 8bit 路径，行为不变 | 同左 |

`tools/hdr_matrix.sh` 驱动验收：`verify_hdr.py` 逐值比对源/输出的 mastering display 10 参数和 content light 2 参数，`verify_video.sh` 对 HDR 源额外跑 side_data flat 校验（第 9 项，SDR 源保持 8 项结构不变）。

限制：超分帧缓冲固定 8bit，10bit 源按 10→8→10bit 往返（曲线与元数据保留，像素精度有限），管线明示该点。

验收脚本 `tools/hdr_matrix.sh`（样本位于 `fixtures/hdr/`；已有样本复用前会做全片解码校验，损坏自动重建，`--force` 强制重建）实测：

| 用例 | 场景 | 结果 |
| --- | --- | --- |
| H01 | HDR10 端到端（提示 + 元数据逐值保留） | PASS |
| H02 | HLG 端到端（trc/CLL 保留） | PASS |
| H03 | DV tag 样本（WARNING 明示，基础层保留） | PASS |
| H04 | SDR 回归（8 项校验不变） | PASS |
| H05 | HDR 输入无 libx265 → 明确拒绝 | PASS |

实测 **FR-06：5/5 通过**。

### 超分倍率与输出尺寸（FR-10）

CLI `--scale` 支持 1..4 整数倍率（x2 / x4 为 P0 档位），输出尺寸按整数倍率计算：`out = in × scale`（宽高独立计算；奇数尺寸输入乘整数倍率后必为偶数，满足 yuv420p 编码要求）。WebGPU 与 CUDA 两个后端分别校验 `scale ∈ [1,4]`（`UpscaleOptions::validate` / `CudaUpscaler::process`），越界明确报错 `scale must be within 1..4`，不静默改倍率。

验收脚本 `tools/scale_matrix.sh`（PPM 序列逐帧断言尺寸，视频走全链路 `verify_video` 分辨率断言，样本位于 `fixtures/scale/`）实测：

| 用例 | 输入 → 期望输出 | 结果 |
| --- | --- | --- |
| S01 | 320×180 x2 → 640×360 | PASS（4/4 帧） |
| S02 | 320×180 x4 → 1280×720 | PASS |
| S03 | 321×179（奇数）x2 → 642×358 | PASS |
| S04 | 323×181（奇数）x4 → 1292×724 | PASS |
| S05 | 1280×720 x4 → 5120×2880 | PASS |
| S06 | 视频端到端 x2 | PASS（resolution 断言） |
| S07 | 视频端到端 x4 | PASS（resolution 断言） |
| S08/S09 | scale=5 / scale=0（负向） | 被明确拒绝 |

实测 **FR-10：9/9 通过**（CUDA 后端真机执行，含逐帧尺寸断言）。

### 时序窗口参数与边界策略（FR-11）

CLI `--window` 支持时序窗口大小 1/3/5/7（P0 档位），两个后端分别校验 `window ∈ {1,3,5,7}`，越界明确报错 `window must be one of 1/3/5/7`，不静默回退。窗口是**因果窗口**：当前帧 + 前 `(window-1)/2` 帧超分输出，逐帧流式融合（不需要预读后续帧）。

```bash
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    --sharpen 0.5 --temporal 0.4 --window 7
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.4 --window 7
```

- **窗口语义**：历史帧逐个 clamp 到当前帧 3×3 邻域后按三角权重融合（越新权重越大），历史总权重 = `--temporal`，当前帧权重 = `1 - temporal`，亮度守恒。
- **边界帧策略（明确收缩，不填充）**：序列头部历史不足时窗口收缩到可用帧数，权重按可用帧重新归一化——第 1 帧无历史，输出即纯空间超分结果；分辨率变化清空历史。权重分配到千分之一精度（milli），WebGPU 与 CUDA 两侧同一公式。
- **窗口 1**：等价关闭时序融合（输出与 `--temporal 0` 逐像素一致）。
- 单帧输入提示 `window falls back to 1`（无历史可用）。

验收脚本 `tools/window_matrix.sh`（运动序列逐像素断言 + 视频全链路，样本位于 `fixtures/window/`）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| W01 | window=1 + temporal>0 与 temporal=0 输出逐帧一致（maxdiff=0） | PASS |
| W02 | window=3 首帧 == window=1 首帧（头部收缩） | PASS |
| W03 | window=5 与 window=3 前 2 帧一致（可用历史相同） | PASS |
| W04 | window=5 与 window=7 前 3 帧一致 | PASS |
| W05 | window=7 自帧 4 起与 window=5 分叉（满 3 帧历史） | PASS |
| W06 | window=7 全序列 != 无时序基准（融合真实生效） | PASS |
| W07/W08 | 负向 window=2 / window=4 被明确拒绝 | PASS |
| W09 | 视频端到端 `--window 7`（帧数/分辨率断言） | PASS |

实测 **FR-11：9/9 通过**（CUDA 后端真机执行，运动序列逐像素比对）。

### 模型选择、流水线配置与可复现（FR-12）

CLI 将「模型预设 + 参数（尺度/窗口/tile）+ 引擎」统一绑定到流水线配置：每个 upscale/bench 命令都会打印生效配置摘要（`config  : model=... scale=... sharpen=... temporal=... window=... tile=...`），支持配置文件加载与保存，同配置复现逐像素一致的输出。

```bash
# 模型预设（--model）：default = Lanczos3 + 边缘锐化 + 时序融合；fast = 纯 Lanczos3
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --model fast
# tile 分块：输出坐标 tile 边长（0 = 整帧，默认）；分块执行与整帧逐像素一致
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --tile 256
# 配置文件（key = value，# 注释）；显式参数 > 配置文件 > 预设默认
./moonbit-vsr upscale ... --config pipeline.cfg --config-out effective.cfg
```

- **模型预设**：`--model default|fast`。`fast` 在用户未显式指定时强制 `sharpen=0`、`temporal=0`（纯重采样档）；显式传入的参数优先级最高。未知模型名明确报错。
- **tile 分块**：`--tile 0|<32..2048>`（输出像素边长）。三个 GPU pass 全部区域化（finish 1px halo、垂直 pass ±3 源行 halo，采样保持全图坐标），中间缓冲按 tile 分配；**tiled 输出与 untiled 逐像素一致**（奇数尺寸/非整除边界同样成立）。tile 大于帧尺寸自动按整帧处理。
- **配置可复现**：`--config <file>` 加载配置（键：`quality/model/engine/scale/sharpen/temporal/antiflicker/window/tile/batch/roi`，未知键报错）；FR-12 的旧式 `key = value` 保持兼容，JSON/YAML 格式见 FR-51；`--config-out <file>` 在设备解析后写出本次生效配置（含 resolved engine），可直接作为下次 `--config` 输入——同配置重跑输出逐像素一致（验收 C05）。
- **配置摘要**：每个 run 打印 `config  :` 摘要行；ffmpeg_vsr.sh 同步透传 `--model/--tile/--config` 并在 `[2/4]` 行显示。

验收脚本 `tools/config_matrix.sh`（运动序列逐像素断言 + 视频全链路，样本位于 `fixtures/config/`）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| C01 | model=fast == 显式 sharpen=0/temporal=0（maxdiff=0） | PASS |
| C02 | --config 文件 == 等效显式参数（maxdiff=0） | PASS |
| C03 | tile=64 == tile=0（maxdiff=0） | PASS |
| C04 | 奇数尺寸 65×37、tile=32 非整除 == tile=0（maxdiff=0） | PASS |
| C05 | config-out 保存 → 重新加载复现（maxdiff=0） | PASS |
| C06 | 摘要行字段齐全 + config-out 含 resolved engine | PASS |
| C07 | 负向：--model unknown / --tile 16 / 配置未知键明确拒绝 | PASS |
| C08 | model=fast != default（模型选择真实生效，maxdiff=21） | PASS |
| C09 | 视频端到端 --model fast --tile 128（帧数/分辨率断言） | PASS |

实测 **FR-12：11/11 通过**（CUDA 后端真机执行）。

FR-12 单元测试覆盖：tile 校验（合法/非法值）、配置解析（注释/空白/CRLF/缺 `=` 报错）、预设绑定（fast 强制零参数）、优先级（显式 > 配置文件 > 预设）、CUDA tiled 与 untiled 三帧序列逐像素一致（window 融合开启，17×13 奇数尺寸）。

### JSON/YAML 配置文件与优先级（FR-51）

`--config <file>` 按扩展名支持 JSON、YAML 与旧式 `key = value`，三种格式共用同一组键；未知键、类型错误、语法错误均明确拒绝。

- `.json`：顶层对象；可选 `pipeline` / `config` 嵌套对象，冲突时**嵌套块覆盖顶层同名键**；支持字符串/数字/布尔（`antiflicker: false` 等价 `off`）；
- `.yaml` / `.yml`：扁平 `key: value` 子集，支持 `#` 注释、单双引号、一层 `pipeline:` / `config:` 缩进块；不支持列表/多行字符串，遇到时给出行号错误；
- 其他扩展名（如 `.cfg`）：FR-12 旧式 `key = value`，保持兼容；
- 键集合：`quality/model/engine/scale/sharpen/temporal/antiflicker/window/tile/batch/roi`。

**优先级（高 → 低）**：

1. 显式 CLI flag（如 `--scale 2`、`--sharpen 0.8`）；
2. `--anti-flicker off` 对 `temporal` 的硬归零（显式 `--temporal` 仍更高）；
3. 配置文件条目（JSON/YAML/legacy；嵌套块 > 顶层同名键）；
4. quality preset 模板（`--quality speed|balanced|quality`）；
5. 内置默认。

即：显式命令行永远覆盖配置文件；配置文件覆盖 quality 预设与内置默认；`--anti-flicker off` 只影响 `temporal`，且显式 `--temporal` 优先。

```json
{"quality":"balanced","engine":"cpu","scale":2,"sharpen":0.4,"temporal":0.2,
 "window":3,"pipeline":{"scale":3}}
```

```yaml
# pipeline.yaml
engine: cpu
scale: 2
sharpen: 0.4
pipeline:
  scale: 3
```

```bash
# JSON：嵌套 pipeline.scale=3 生效
./moonbit-vsr upscale --in in.ppm --out out.ppm --config pipeline.json
# 显式 --scale 覆盖配置中的 scale
./moonbit-vsr upscale --in in.ppm --out out.ppm --config pipeline.yaml --scale 2
# config-out 按扩展名写回；可直接作为下次 --config
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ \
  --config pipeline.json --config-out effective.yaml
```

验收脚本 `tools/config_format_matrix.sh`（无需 ffmpeg）：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| J01 | JSON 扁平配置生效（scale/sharpen/engine/window） | PASS |
| J02 | YAML 注释/引号/嵌套 pipeline 块生效 | PASS |
| J03 | 显式 CLI `--scale` 覆盖 JSON 配置 | PASS |
| J04 | 配置文件覆盖 quality 预设 | PASS |
| J05 | JSON 嵌套 pipeline 块覆盖顶层同名键 | PASS |
| J06 | 非法 JSON 明确拒绝（含来源文件） | PASS |
| J07 | JSON 非标量值明确拒绝 | PASS |
| J08 | YAML 缩进/行格式错误明确拒绝（含行号） | PASS |
| J09 | 未知配置键明确拒绝 | PASS |
| J10 | config-out `.json` 可加载复现 | PASS |
| J11 | config-out `.yaml` 可加载复现 | PASS |
| J12 | 旧式 `key = value`（`.cfg`）保持兼容 | PASS |
| J13 | `--help` 列出 JSON/YAML 配置格式 | PASS |

实测 **FR-51：13/13 通过**。单元测试覆盖：JSON 标量/嵌套覆盖/类型错误、YAML 注释/引号/嵌套/行号错误、配置覆盖预设而 CLI 覆盖配置、`.json`/`.yaml`/`.cfg` config-out 回读闭环。

### 大分辨率分块推理与拼接无缝（FR-13）

tile 推理（FR-12）在超大分辨率输入下防止显存/内存溢出：三个 GPU pass 区域化执行、中间缓冲按 tile 分配，采样保持全图坐标（finish 1px halo、垂直 pass ±3 源行 halo），因此 **tiled 输出与整帧输出逐像素一致——接缝在数学上不存在**，而不只是"视觉不明显"。配合历史槽按窗口收缩（FR-13：活跃槽数 = `max((window-1)/2, 1)`，窗口关闭时不再驻留 6 个整帧历史缓冲），大图时序窗口的显存占用随窗口线性可控。

```bash
# 大分辨率输入（如 4096x2304 x2 → 8192x4608）用 tile 分块，不崩溃且无接缝
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --sharpen 0.5 --tile 512
tools/run_monitored.sh ./moonbit-vsr upscale ... --tile 512   # 运行时采样显存峰值
```

- **显存模型**：输入帧、输出帧与（时序开启时的）历史帧为整帧缓冲；`g_mid/g_cur` 中间缓冲与 WebGPU 侧同构缓冲按 tile 尺寸分配。`--tile 0`（整帧路径）适合中小分辨率；大分辨率用 `--tile 512..1024` 可把中间缓冲峰值降到 tile 尺寸级。输出帧本身必须整帧存在（CLI 接口约束），host 内存随输出分辨率线性增长。
- **无缝保证**：跨 tile 边界的采样与整帧路径共享同一全图坐标与同一量化路径，逐像素一致（md5 级），历史帧读取同样按全图坐标——时序窗口开启时依然无缝。

验收脚本 `tools/tile_matrix.sh`（CUDA A16 真机）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| T01 | 2048×1152 x2 tile=512 跑通，尺寸/帧数正确（run_monitored 采样） | PASS |
| T02 | 4096×2304 x2 → 8192×4608：tile=512 与 tile=0 逐帧 md5 一致 | PASS |
| T03 | 线性渐变 512×512 x2 tile=128：全图相邻像素梯度连续（max diff h=1 v=1 ≤ 8，tile 边界在内） | PASS |
| T04 | 2048×1152 ×3 帧 tile=512 + window=7 + temporal=0.4：跑通且时序生效 | PASS |
| T05 | 时序参数下 tile=512 与 tile=0 逐帧 md5 一致（时序模式同样无缝） | PASS |
| T06 | tile=2048 大 tile 边界（输出 4096 宽 → 2 列分块）跑通 | PASS |

实测 **FR-13：6/6 通过**（超大图 8192×4608 输出，CUDA 后端真机执行）。

### ROI 区域超分（FR-14）

CLI `--roi x,y,w,h`（源坐标像素）只对指定区域执行完整超分管线；ROI 外画面保持原始内容（bilinear 平滑重采样、无锐化无时序），输出仍为整帧放大尺寸。ROI 内的 H/V 重采样以**整帧为采样上下文**（Lanczos 7-tap 跨 ROI 边界取源像素），因此边界内容对齐、过渡自然，不产生人为截断。

```bash
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
    --sharpen 0.6 --roi 40,30,240,120          # 源坐标 x,y,w,h
tools/ffmpeg_vsr.sh in.mp4 out.mp4 2 0.6 0.3 --roi 40,30,240,120
```

- **ROI 内**：完整管线（Lanczos3 + 边缘锐化 + 时序融合），输出与全帧超分（无 ROI）对应区域**逐像素一致**（temporal=0 时，验收 R03）——ROI 模式不改变 ROI 内的结果。
- **ROI 外**：bilinear 重采样（4-tap 连续插值，无块状），与 bilinear 参考实现逐像素吻合（maxdiff=0，验收 R02）——保持未增强画面。
- **边界自然**：内容对齐 + bilinear 连续性，线性渐变图上 ROI 边界在内的全图相邻像素梯度连续（验收 R04）。
- **正交组合**：ROI 区域内部仍可 tile 分块（R06：roi+tile 与 roi 整块 md5 一致）；时序窗口在 ROI 内生效（R07）；`--roi` 进入流水线配置（摘要行 `roi=x,y,w,h`、config 键 `roi`、config-out 回写、ffmpeg_vsr.sh 透传）。
- **校验**：`x,y >= 0`、`w,h > 0`、ROI 必须在源帧内，越界/零宽/格式错误（段数 ≠ 4）均明确报错。

验收脚本 `tools/roi_matrix.sh`（CUDA A16 真机）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| R01 | roi=8,6,24,16 x2 → 全帧 128x72（尺寸不变） | PASS |
| R02 | ROI 外像素 == bilinear 参考（maxdiff=0） | PASS |
| R03 | ROI 内 == 全帧超分对应区域（maxdiff=0） | PASS |
| R04 | 线性渐变 ROI 边界梯度连续（max diff h=2 v=2 ≤ 8） | PASS |
| R05 | 负向：越界 / 零宽 / 3 段格式明确拒绝 | PASS |
| R06 | roi+tile=32 与 roi 整块逐帧 md5 一致 | PASS |
| R07 | ROI 内时序融合真实生效（帧 2 diff=8 > 0） | PASS |
| R08 | 视频端到端 --roi（帧数/分辨率断言） | PASS |
| R09 | config roi 键 + config-out 复现（md5 一致） | PASS |

实测 **FR-14：11/11 通过**（CUDA 后端真机执行）。单元测试覆盖：validate roi 校验（非法值拒绝）、CUDA ROI 内与全帧逐像素一致（maxdiff=0）、ROI+tiles 与整块 ROI 一致（全帧 maxdiff=0）、越界/空 ROI 拒绝。

### 画质档位（FR-15）

`--quality speed|balanced|quality`（默认 balanced）把「模型 + 锐化 + 时序 + 窗口」打包成三档参数模板，`./moonbit-vsr quality` 随时打印档位模板与说明。显式 `--model/--sharpen/--temporal/--window` 与配置文件条目覆盖档位内的对应项；`scale/tile/roi/engine` 不受档位影响。优先级：显式 CLI flag > config 条目 > 档位模板 > 内置默认。

| 档位 | model | sharpen | temporal | window | 说明 |
| --- | --- | --- | --- | --- | --- |
| speed（速度优先） | fast | 0.0 | 0.0 | 1 | 纯 Lanczos3 重采样，无锐化无时序融合，批量转码最快 |
| balanced（均衡，默认） | default | 0.6 | 0.2 | 3 | 中等边缘锐化 + 3 帧时序融合，通用场景 |
| quality（画质优先） | default | 0.8 | 0.35 | 5 | 更强锐化 + 5 帧时序融合抑闪烁/噪声，存档级 |

balanced 的 temporal=0.2 是帧序列路径的默认值（单帧/raw/bench 路径保持 temporal=0.0）；`--quality` 进入流水线配置（摘要行 `quality=`、config 键 `quality`、config-out 回写、ffmpeg_vsr.sh 透传并在视频管线侧同样支持显式覆盖）。

```bash
# 画质档位（FR-15）
./moonbit-vsr quality                                            # 打印三档参数模板与说明
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --quality speed
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --quality quality \
    --sharpen 0.9                                           # 显式值覆盖档位内对应项
tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 --quality speed      # 视频管线省略可选参数时档位生效
```

验收脚本 `tools/quality_matrix.sh`（CUDA A16 真机）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| Q01/Q02 | usage 与 `quality` 子命令列出三档参数模板与说明 | PASS |
| Q03 | speed 档 == 显式 model=fast sharpen=0 temporal=0 window=1（maxdiff=0） | PASS |
| Q04 | balanced 档 == 显式 sharpen=0.6 temporal=0.2 window=3（maxdiff=0） | PASS |
| Q05 | quality 档 == 显式 sharpen=0.8 temporal=0.35 window=5（maxdiff=0） | PASS |
| Q06 | 显式 flag 覆盖档位值（--quality speed + 显式参数 == 显式参数输出） | PASS |
| Q07/Q08 | config `quality` 键生效；CLI --quality 覆盖 config（摘要行 quality=quality） | PASS |
| Q09 | speed != quality（档位真实生效，maxdiff=39） | PASS |
| Q10/Q11 | 负向 --quality bogus / config quality=bogus 明确拒绝 | PASS |
| Q12 | config-out 保存 quality 键，回读复现逐像素一致 | PASS |
| Q13 | 视频端到端 --quality speed（preset 展开进阶段日志 + 帧数/分辨率断言） | PASS |

实测 **FR-15：15/15 通过**（CUDA 后端真机执行）。单元测试覆盖：三档模板取值、显式 flag 覆盖 preset、config quality 键覆盖 preset、CLI 覆盖 config、未知档位拒绝（CLI 与 config 双路径）。

### 时域稳定性开关（FR-16）

`--anti-flicker on|off`（默认 on）提供帧间闪烁的时域稳定性开关：off 为硬关闭，temporal 强制 0（复用 FR-11 时序窗口机制，GPU/CUDA 管线零改动），显式 `--temporal` 仍然优先；on 保持 quality 档位 / config / flag 提供的时序权重。优先级：显式 CLI flag > anti-flicker off > config 条目 > 档位模板 > 内置默认。开关状态进入流水线配置（摘要行 `antiflicker=`、config 键 `antiflicker`、config-out 回写、ffmpeg_vsr.sh 透传）。

主观样例可对比：`tools/stability_demo.sh` 生成含帧间亮度抖动 + 独立噪声闪烁 + 运动的合成序列，分别以开关关闭/开启超分，输出 `demos/release_demo_stability_off.mp4` / `demos/release_demo_stability_on.mp4` / `demos/release_demo_stability_compare.mp4`（左 off 右 on 并排），并附帧间 MAD 闪烁度量（相邻帧平均绝对差，`tools/lib/verify_flicker.py`）——运动贡献两组相同，MAD 差值即闪烁抑制效果。

```bash
# 时域稳定性开关（FR-16）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --anti-flicker off
tools/stability_demo.sh     # 三份对比样例 + 度量（mp4 输出到项目根目录，已 gitignore）
```

验收脚本 `tools/stability_matrix.sh`（CUDA A16 真机）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| S01 | usage 列出 --anti-flicker 开关与 off 语义说明 | PASS |
| S02 | off == 显式 --temporal 0（其余参数相同，maxdiff=0） | PASS |
| S03 | off 只归零档位 temporal（0.35→0），sharpen/window 保留（maxdiff=0） | PASS |
| S04 | off != on（开关真实生效，maxdiff=58） | PASS |
| S05 | 显式 --temporal 0.2 优先于 off（maxdiff=0） | PASS |
| S06 | on == 不传开关（默认行为不变，maxdiff=0） | PASS |
| S07 | config `antiflicker` 键 == --anti-flicker off（maxdiff=0） | PASS |
| S08 | 摘要行 antiflicker=off + config-out 回写 antiflicker 键 | PASS |
| S09 | config-out 往返复现（maxdiff=0） | PASS |
| S10/S11 | 负向 --anti-flicker bogus / config antiflicker=bogus 明确拒绝 | PASS |
| S12 | 视频端到端 --anti-flicker off（阶段行 antiflicker=off temporal=0.0 + 帧数/分辨率断言） | PASS |
| S13 | 主观样例对比：三样例生成 + 闪烁度量 on MAD 33.7 < off MAD 43.8（-23%） | PASS |

实测 **FR-16：13/13 通过**（CUDA 后端真机执行）。单元测试覆盖：off 归零 preset/config temporal、显式 --temporal 优先于 off、on 与默认一致、摘要行与 config-out 往返、非法值拒绝（CLI 与 config 双路径）。

### 断点续跑（FR-17）

`--resume`（无值开关，适用于 `--in-dir` / `--in-raw` 帧序列路径）让中断的任务从上次进度继续：完整的输出帧（P6 头 + 尺寸匹配 + 数据长度完整）被跳过，截断/损坏/尺寸不符的残留文件被检测并重新渲染。默认（无 `--resume`）行为不变：全部重写覆盖。

**续跑正确性**：时序融合开启时，续跑会把已完成帧逐帧重放（丢弃输出）重建因果历史——续跑输出与一次跑完**逐像素一致**（验收 RS02/RS03/RS09 断言 maxdiff=0）；重放成本与已完成帧数成正比（GPU 时间），但跳过全部输出编码与落盘。时序关闭（temporal=0，如 speed 档）时纯跳过，续跑收益最大。摘要行如实显示恢复进度（`resume  : 3/6 frames already done, continuing from frame 4`、`summary : ... | 3 skipped`）。

视频管线 `ffmpeg_vsr.sh --resume` 同样支持：超分帧缓存绑定输出文件（`<out>.frames_cache/`）跨运行保留——中断后续跑跳过已完成帧，完成后重复运行秒级跳过（`all 60 frames already done, nothing to do`）。缓存按输出文件隔离，`--resume` 假定同一输入。

```bash
# 断点续跑（FR-17）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --temporal 0.4 --window 5 --resume
tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 --resume   # 中断后重跑同一命令即续
```

验收脚本 `tools/resume_matrix.sh`（CUDA A16 真机）实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| RS01 | usage 列出 --resume 开关与语义 | PASS |
| RS02 | 尾部中断续跑 == 一次跑完（时序 0.4/窗口 5，maxdiff=0） | PASS |
| RS03 | 链式中断（删最后一帧 ×3 次 resume）== 一次跑完（maxdiff=0） | PASS |
| RS04 | 截断残帧被检测并重写（maxdiff=0） | PASS |
| RS05 | 默认无 --resume 覆盖垃圾帧，行为不变（maxdiff=0） | PASS |
| RS06 | 摘要行 resume 进度 + skipped 计数 | PASS |
| RS07 | 全部完成后再次 --resume：nothing to do，输出不变 | PASS |
| RS08 | 全新目录 --resume == 无 resume 直接跑 | PASS |
| RS09 | raw 路径 --limit 3 中断 → 全量 --resume（maxdiff=0） | PASS |
| RS10 | 视频端到端 --resume：二次运行全跳过 + verify PASS | PASS |

实测 **FR-17：10/10 通过**（CUDA 后端真机执行）。单元测试覆盖：PPM 完整性验证（完整/截断/尺寸不符/垃圾）、resume 计划（完好跳过/残缺重写/缺失重写）、无值开关解析。

FR-11 单元测试覆盖：window 校验（合法/非法值）、无历史恒等、单/多帧权重（最新最重）、邻域钳制、CUDA 序列首帧与 window=1 逐像素一致（maxdiff=0）、多帧历史累积生效、CUDA 窗口融合与 CPU 参考（`temporal_blend_window`）数值一致（maxdiff ≤ 4）。

覆盖 PPM 往返、Lanczos 尺寸/常量色保持、单位缩放、时序钳制、PSNR，以及 CUDA/WebGPU 与 CPU 参考的数值一致性和 1×–4× 缩放。

### 统一推理适配接口（FR-20）

`src/infer` 定义与后端解耦的统一推理适配接口：任何推理引擎（CUDA / WebGPU / CPU 示例模型 / 未来 ONNX 运行时）都通过同一个 trait 接入流水线，调用方不触碰后端专属 API。接口覆盖完整生命周期四要素：

| 接口方法 | 语义 |
| --- | --- |
| `load_model(path)` | 模型加载：解析 + 校验模型文件，返回 `ModelHandle` |
| `set_input(handle, name, tensor)` | 张量输入：按名字绑定 `[1,H,W,C]` 输入张量 |
| `run(handle)` | 推理：执行模型，返回输出张量数组 |
| `release_model(handle)` / `release()` | 释放：句柄失效 / 整个适配器销毁，之后任何调用明确报错 |

`Tensor` 是流水线与后端之间的通用数据载体（row-major，帧张量布局 `[1,height,width,channels]`，值域 0..255）；`src/infer/bridge.mbt` 提供 `@core.Image ↔ Tensor` 桥接与单帧端到端驱动 `infer_frame`（生命周期由 trait 对象驱动，后端代码封死在各自 adapter 内）。

**示例模型**：`SampleAdapter`（`sample-cpu` 后端）实现该 trait，算法为「双线性上采样 scale 倍 + 固定 3×3 卷积 + mix 混合」。权重来自 JSON 模型文件（格式 `moonvsr-sample-model/1`），仓库自带 `fixtures/models/sample_unsharp_v1.json`（x2 unsharp，核归一化，平坦区保持、边缘增强）：

```json
{
  "format": "moonvsr-sample-model/1",
  "name": "sample_unsharp_v1",
  "scale": 2,
  "kernel": [[0.0, -0.25, 0.0], [-0.25, 2.0, -0.25], [0.0, -0.25, 0.0]],
  "mix": 0.4
}
```

CLI `infer` 命令驱动示例模型端到端（打印四阶段日志，`--scale` 可选、与模型输出尺寸不符即拒绝）：

```bash
# 统一推理适配接口（FR-20）：示例模型端到端
./moonbit-vsr infer --in in.ppm --out out.ppm --model fixtures/models/sample_unsharp_v1.json
./moonbit-vsr infer --in in.ppm --out out.ppm --model model.json --scale 2
```

```
input   : in.ppm (16x12)
adapter : sample-cpu / bilinear + 3x3 conv sample model host (FR-20)
model   : sample_unsharp_v1 from fixtures/models/sample_unsharp_v1.json
infer   : set_input(frame [1,12,16,3]) -> run -> [1,24,32,3] in 1 ms
output  : out.ppm (32x24)
```

验收脚本 `tools/infer_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| I01 | identity 模型 x2 → 32x24（尺寸翻倍） | PASS |
| I02 | 仓库 unsharp 模型 x2 → 32x24 | PASS |
| I03 | identity x4 + `--scale 4` → 64x48 | PASS |
| I04 | 一维 9 值 kernel 模型（扁平写法兼容） | PASS |
| I05 | identity 模型平坦帧逐像素保持（byte-exact） | PASS |
| I06 | 负向：`--scale 3` 与模型 x2 不符 → 明确拒绝 | PASS |
| I07 | 负向：模型文件缺失 → 明确拒绝 | PASS |
| I08 | 负向：非法 JSON → 明确拒绝 | PASS |
| I09 | 负向：scale=9 越界 → 明确拒绝 | PASS |
| I10 | 负向：不支持模型格式 → 明确拒绝 | PASS |

实测 **FR-20：10/10 通过**（CUDA 环境真机执行）。单元测试覆盖：Tensor 构造/索引/布局校验、模型 JSON 解析（合法/缺字段/越界 scale/坏 kernel/越界 mix/整数性）、trait 对象多态驱动、双线性参考值断言、恒等核平坦保持、释放语义（双释放 / 释放后调用 / 跨适配器句柄）、Image↔Tensor 往返零误差，以及 CLI 端到端（x2/x4 输出尺寸 + scale 不匹配拒绝）。

### ONNX 模型加载与自动校验（FR-21）

`src/onnx` 在 FR-20 统一推理适配接口上新增 ONNX 格式适配器，不依赖任何外部 protobuf/ONNX 库：`proto.mbt` 实现最小 protobuf wire-format 读写器（varint / fixed64 / length-delimited、边界与截断防护），`model.mbt` 按 ONNX ModelProto 规范解析所需字段（ir_version、producer、model_version、opset_import、graph 的 input/output ValueInfo），未知字段跳过以兼容更新版本的生产方。

**模型版本号自动校验**：`ir_version` 必须落在 1..=11（超出上限提示"newer than supported"，0 提示"too old"），`model_version` 非负；版本元数据在加载后完整展示（含 opset 与 producer）。

**输入/输出 shape 自动校验**（双层）：
- 加载时：每个 ValueInfo 的 elem_type 必须受支持（FLOAT/UINT8/…/DOUBLE，STRING 拒绝）、rank 在 1..=8、静态维度必须为正、输入/输出名字唯一且非空；
- 绑定/执行时：`set_input` 按声明的输入名字匹配（未知名字列出声明集合），rank 必须一致，静态维度精确相等，动态维度（dim_param）接受任意正数；`run` 对每个声明输出再做一次静态维度校验，不符即明确报错（含声明与实际 shape）。

**其他格式通过适配器扩展**：`InferenceAdapter` 以 `pub(open) trait` 声明，跨包实现即新格式适配器；CLI 的 `infer` 命令按模型扩展名分发——`.onnx` 走 `OnnxAdapter`（NCHW 布局），其余走 FR-20 的 sample JSON 模型（NHWC），新格式只需增加一个分发分支。

**图执行范围**：内置执行器支持 Identity 子集（恒等模型可端到端往返），遇到完整算子图时明确拒绝并提示接入 ONNX runtime 适配器——FR-21 的交付边界是加载 + 校验，执行交给专用后端。

CLI（与 FR-20 同一命令，按格式自动分发）：

```bash
# ONNX 模型端到端（版本号/shape 自动校验，NCHW）
./moonbit-vsr infer --in in.ppm --out out.ppm --model fixtures/models/identity_nchw_v1.onnx
```

```
input   : in.ppm (16x12)
adapter : onnx loader (IR<=11, version + shape auto-validated, ops: Identity) (FR-21)
model   : onnx ir_version 8 model_version 1 producer moonvsr-fixture/1.0 opset ai.onnx:18 | in frame [1,3,H,W] (FLOAT); out upscaled [1,3,H,W] (FLOAT) from fixtures/models/identity_nchw_v1.onnx
infer   : set_input(frame [1,3,12,16]) -> run -> [1,3,12,16] in 0 ms
output  : out.ppm (16x12)
```

测试模型 `fixtures/models/identity_nchw_v1.onnx` 由 `tools/make_onnx_fixture.py` 生成（纯手写 protobuf 编码，不依赖 `onnx` 包，支持 ir_version / 通道数 / 静态输出 / 算子 变体供负向用例使用）。

验收脚本 `tools/onnx_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| X01 | 仓库 identity ONNX 端到端，版本号+shape 元数据可见 | PASS |
| X02 | identity 模型输出与输入逐像素一致（byte-exact） | PASS |
| X03 | 版本号校验：ir_version=12 → 拒绝 | PASS |
| X04 | 版本号校验：ir_version=0 → 拒绝 | PASS |
| X05 | 截断的 ONNX 文件 → protobuf 解析拒绝 | PASS |
| X06 | 输入 shape 校验：声明 C=4 vs RGB 输入 → 拒绝 | PASS |
| X07 | 输出 shape 校验：静态输出 [1,C,4,3] vs 16x12 输入 → 拒绝 | PASS |
| X08 | 不支持算子（Conv）→ 提示接入 runtime 适配器 | PASS |
| X09 | 适配器扩展回归：sample JSON 格式不受影响 | PASS |

实测 **FR-21：9/9 通过**（CUDA 环境真机执行）。单元测试覆盖：varint 编解码往返（含 10 字节负数形式）、截断/垃圾字节拒绝、ModelProto 解析与元数据断言、版本号越界/负版本拒绝、加载期 shape 声明校验（负维度/不支持类型/rank 越界/无输入输出）、绑定期输入校验（未知名字/rank/静态维/动态维放行）、执行期输出 shape 校验、不支持算子拒绝、释放语义、NCHW 桥接往返，以及 CLI 端到端（identity 尺寸保持 + 版本溢出拒绝 + 通道不匹配拒绝 + 静态输出不匹配拒绝）。

### 精度配置（FR-22）

`src/infer/precision.mbt` 定义 FP32/FP16/INT8 三档数值精度，所有推理适配器（sample JSON、ONNX）均可配置：

| 模式 | 数值路径 |
| --- | --- |
| `fp32` | 全精度参考路径（默认） |
| `fp16` | 半精度模拟：权重与中间值舍入到 10 位尾数网格（相对误差 ≤ 2^-11） |
| `int8` | 对称逐张量量化模拟：权重与激活量化-反量化到 127 级网格，卷积输出舍入到整数 |

**精度切换生效**：量化应用于权重预处理、输入激活、双线性中间值、卷积累加与输出混合五个环节；恒等模型在 fp32 与 int8 下的输出可观察到字节级差异（验收 P04a-c 断言三档输出互不相同），fp16 相对 fp32 的偏差被约束在量化级以内（≤ 1 个灰度级）。

**输出精度标识**（双通道）：
- 日志行：`precision: fp16 (half-float weight/activation simulation)`；
- 输出 PPM 头注释：`P6\n# precision=fp16\n<W> <H>\n255\n...`（netpbm 规范允许注释；`parse_ppm`、`ppm_plausible` 与全部 verify 工具均兼容带注释 PPM）。

CLI 用法：

```bash
# 精度配置端到端（FR-22）
./moonbit-vsr infer --in in.ppm --out out.ppm --model model.json --precision fp16
./moonbit-vsr infer --in in.ppm --out out.ppm --model model.onnx --precision int8
```

```
input   : in.ppm (16x12)
adapter : sample-cpu / bilinear + 3x3 conv sample model host (FR-20) [fp16]
model   : sample_unsharp_v1 (moonvsr-sample-model) from model.json
precision: fp16 (half-float weight/activation simulation)
infer   : set_input(frame [1,12,16,3]) -> run -> [1,24,32,3] in 1 ms
output  : out.ppm (32x24, precision=fp16)
```

适配器接口层面提供 `Precision::parse/label/describe`、`create_with_precision` 构造变体与 `apply_precision` 量化应用函数；FP16 模拟为纯数值实现（指数归一化 + 尾数舍入），INT8 为对称逐张量 scale（max_abs/127），不依赖硬件指令，作为 CPU 参考语义供真实量化后端对齐。

验收脚本 `tools/precision_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| P01 | fp32 显式端到端，日志+PPM 头标识 | PASS |
| P02 | fp16 端到端，标识正确 | PASS |
| P03 | int8 端到端，标识正确 | PASS |
| P04a | fp16 输出与 fp32 不同（切换生效） | PASS |
| P04b | int8 输出与 fp32 不同 | PASS |
| P04c | int8 输出与 fp16 不同 | PASS |
| P05 | ONNX identity + int8：量化生效且标识正确 | PASS |
| P06 | 省略 --precision 等价 fp32 | PASS |
| P07 | 负向：无效精度 fp8 → 明确拒绝 | PASS |
| P08 | 带注释 PPM 被 verify_size 正确解析 | PASS |
| P09 | 回归：upscale 主流程不受影响 | PASS |

实测 **FR-22：11/11 通过**（CUDA 环境真机执行）。单元测试覆盖：Precision 解析（合法/非法）、FP16 量化性质（网格值不变/相对误差界/负数对称）、INT8 127 级网格与钳制、sample 适配器三档输出差异与 describe 精度标签、ONNX identity 输出精度生效、CLI 标识注入（PPM 头 + 拒绝无效精度 + 切换改变输出字节）。

### 模型注册与版本管理（FR-23）

`src/infer/registry.mbt` 实现本地模型注册表：以一个目录为单位管理注册的模型文件与元数据清单，注册时计算并记录 SHA-256 摘要（`src/infer/sha256.mbt`，FIPS 180-4 纯 MoonBit 实现，通过标准向量测试），解析模型引用时强制完整性校验。

- **本地模型目录**：注册表根目录默认 `models/`（`--registry` 可指定），注册的模型以 `<name>@<version><ext>` 命名存放；
- **元数据清单**：`manifest.json` 记录全部条目的 `name/version/format/path/sha256/size/layout`，带 `format: moonvsr-model-registry/1` 版本标识，加载时逐条校验（名称字符集、版本 ≥ 1、格式/layout 枚举、sha256 十六进制形态）；
- **哈希校验**：`name@version` 引用解析时重算文件 SHA-256 并与清单比对，模型损坏（截断）或被篡改（字节翻转）均以 `model integrity check failed ... corrupted or was tampered with` 明确报错；文件缺失、清单损坏（非法 JSON）、未知引用、同名同版本冲突注册均给出明确错误。

CLI 用法：

```bash
# 注册（幂等：同字节重注册成功并修复损坏副本；异字节冲突拒绝）
./moonbit-vsr models register --model fixtures/models/sample_unsharp_v1.json \
  --name sample_unsharp --version 1 --registry models
# 清单查看（含 sha256 前缀）
./moonbit-vsr models list --registry models
# 全量完整性校验（任何条目失败退出码 1）
./moonbit-vsr models verify --registry models
# 推理时按注册引用解析（--registry 缺省为 models/）
./moonbit-vsr infer --in in.ppm --out out.ppm --model sample_unsharp@1 --registry models
```

验收脚本 `tools/registry_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| G01 | register + list 展示 sha256 元数据 | PASS |
| G02 | verify 完好注册表（2 ok，退出码 0） | PASS |
| G03 | `name@version` 引用推理端到端（32x24） | PASS |
| G04 | 篡改注册文件 → integrity check failed | PASS |
| G05 | verify 检出篡改条目（退出码 1） | PASS |
| G06 | 损坏（截断）→ integrity check failed | PASS |
| G07 | 删除注册文件 → model file missing | PASS |
| G08 | 未知模型引用 → unknown model | PASS |
| G09 | 异字节同名同版本注册 → registry conflict | PASS |
| G10 | 同字节幂等重注册 → 成功 | PASS |
| G11 | 清单损坏（非法 JSON）→ 明确错误 | PASS |
| G12 | 回归：普通路径推理不受影响 | PASS |

实测 **FR-23：12/12 通过**。单元测试覆盖：SHA-256 FIPS 标准向量（空串/"abc"/"a"）、内容敏感性与确定性、注册表注册/解析/校验生命周期（篡改检出、未知引用、幂等重注册、冲突拒绝、verify 标志位）、CLI 端到端（注册/列表/引用推理 + 篡改检出）。

### 后端选择与自动回退（FR-24）

`--engine` 支持 `auto|cuda|webgpu|cpu` 四个后端选项，回退链为 **cuda → webgpu → cpu**（`src/core/cpu_upscaler.mbt` 新增纯 CPU 参考后端，与 CUDA/WebGPU 语义对齐：Lanczos3 放大 → 边缘感知锐化 → 因果时序窗口融合（FR-11）→ ROI 外双线性补底（FR-14），历史帧管理与权重调度同 GPU/CUDA）。

- **回退行为可预期**：请求的后端不可用时按链自动回退；`auto` 逐级尝试整条链，显式指定（如 `--engine webgpu`）只尝试该后端、失败直接落到 cpu（跳过它之前的后端）；显式指定不再硬失败（FR-24 之前 `--engine cuda` 不可用会直接报错退出）。
- **日志有记录**：每次跳过的后端都打印一行 `fallback: <backend> unavailable (<原因>), falling back to <下一后端>`，最终选中的后端由 `device  : ...` 行记录（cpu 后端为 `device  : cpu / moonvsr cpu reference (lanczos3)`）。
- **probe 优雅报告**：`probe` 命令对三个后端各打印一行状态，不可用后端原位报告原因而不是中断探测；cpu 恒可用。
- **结果语义一致**：cpu 参考后端与 CUDA 的输出像素级一致（实测 max_diff=1，同 cuda_wbtest 容差 ≤3），回退不会静默改变结果语义。

CLI 用法：

```bash
# 查看三个后端的可用状态（不可用原位报告原因）
./moonbit-vsr probe
# 显式指定后端；GPU 不可用时自动回退到 cpu 并打印 fallback 日志
./moonbit-vsr upscale --in in.ppm --out out.ppm --engine cuda
./moonbit-vsr upscale --in in.ppm --out out.ppm --engine webgpu
./moonbit-vsr upscale --in in.ppm --out out.ppm --engine cpu
# auto 按链选择（本机：cuda 可用 → 直接选 cuda，无 fallback 行）
./moonbit-vsr upscale --in in.ppm --out out.ppm --engine auto
```

```
fallback: webgpu unavailable (WgpuError.WgpuRequestAdapterFailed), falling back to cpu
device  : cpu / moonvsr cpu reference (lanczos3)
output  : out.ppm (32x24) in 2 ms
```

验收脚本 `tools/backend_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| B01 | probe 报告 cuda/webgpu/cpu 三行状态（不可用优雅报告） | PASS |
| B02 | 显式 cuda：device 行记录 cuda | PASS |
| B03 | 显式 webgpu（本机不可用）→ fallback 日志 + 回退 cpu 成功 | PASS |
| B04 | 显式 cpu：device 行记录 cpu | PASS |
| B05 | auto 本机选 cuda，无 fallback 行 | PASS |
| B06 | 隔离环境 auto：cuda+webgpu 均不可用 → 完整回退链日志 → cpu 成功 | PASS |
| B07 | 隔离环境显式 webgpu → fallback 日志 → cpu 成功 | PASS |
| B08 | cpu 与 cuda 输出像素一致（max_diff=1 ≤ 3） | PASS |
| B09 | 序列模式（temporal on）cpu 后端端到端 | PASS |
| B10 | cpu 后端 ROI 模式尺寸不变（32x24） | PASS |
| B11 | 非法 engine 明确拒绝（available: auto, cuda, webgpu, cpu） | PASS |
| B12 | 回归：默认（无 --engine）运行正常 | PASS |

实测 **FR-24：12/12 通过**。单元测试覆盖：cpu 后端与参考管线一致性、ROI 内与全帧一致 + ROI 外双线性差异、时序窗口融合与 reset、参数校验（scale/window/tile/roi）、分辨率变化重置历史、describe 标识、CLI 端到端（--engine cpu、create_processor(cpu) 分支、engine 名解析）。

### 批处理推理（FR-25）

`--batch N`（1..8，默认 1 = 关闭）开启多帧合并推理：N 帧经一次会话提交给 CUDA 后端——Lanczos 水平/垂直 pass 以 `grid.z = N` 批量 dispatch，时序 finish pass 按批内帧序执行（帧 z 的历史 = 批前历史 + 批内帧 0..z-1 输出，与逐帧执行完全一致），输出**像素级一致**。传输侧使用 pinned staging：每批一次合并 H2D + 一次合并 D2H（替代 2N 次 per-frame PCIe 事务）。

- **配置可关闭**：`--batch 1`（默认）走逐帧路径；config 键 `batch` 同样生效；非法值（0、>8）明确拒绝。
- **自动退化逐帧**（可预期、日志有记录）：batch 行打印实际状态——tile 激活（`disabled (tile active)`）、roi 激活、引擎不支持批处理（cpu/webgpu）、旧版 `libvsr_cuda.so` 无批处理入口，均自动落到逐帧循环，输出不受影响。
- **收益场景**：小帧高吞吐转码（GPU 未饱和、固定开销主导）——实测 16x12/24x18 帧 bench 吞吐 +80%~140%（33333→60000 fps、25000→60000 fps）；大帧场景传输/SM 饱和主导，批处理无净收益，建议保持默认关闭。
- **批间时序衔接**：批结束时把批内最新输出 device-to-device 保留进历史槽（与逐帧旋转语义一致），跨批序列输出仍与逐帧逐字节一致（BT03 实测验证）。

CLI 用法：

```bash
# 序列转码批处理（每 3 帧一次推理提交）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --temporal 0.3 --batch 3
# 显式关闭（默认即为关闭）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --batch 1
# bench 观察批处理吞吐
./moonbit-vsr bench --width 16 --height 12 --iters 100 --batch 3
```

验收脚本 `tools/batch_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| BT01 | 默认（无 --batch）= 关闭（batch : off） | PASS |
| BT02 | --batch 3 序列端到端 + 批状态日志 | PASS |
| BT03 | 批处理输出与逐帧像素一致（temporal on，跨批） | PASS |
| BT04 | 吞吐提升：16x12 bench batch=3 vs 逐帧（33333→60000 fps） | PASS |
| BT05 | raw 序列路径批处理端到端 | PASS |
| BT06 | tile 激活自动退化逐帧（日志记录） | PASS |
| BT07 | roi 激活自动退化逐帧 | PASS |
| BT08 | cpu 引擎自动退化逐帧 | PASS |
| BT09 | --batch 1 显式关闭 | PASS |
| BT10 | 非法 --batch 99 明确拒绝 | PASS |
| BT11 | config 文件 batch 键生效 | PASS |
| BT12 | 回归：单帧 upscale 不受影响 | PASS |
| BT13 | --resume 与 --batch 共存端到端 | PASS |

实测 **FR-25：13/13 通过**。单元测试覆盖：批处理入口可用性、批输出与逐帧像素一致（temporal=0 与 temporal>0 批内帧序语义）、非法参数拒绝（空批/超批/尺寸不齐）、config batch 键与 CLI flag 解析（默认关闭/显式开启/非法拒绝）、cpu 引擎编排退化与逐帧一致性。

### Wasm 精简管线（FR-26）

`cmd/wasm` 提供 Wasm 目标的精简模型入口：只依赖纯 MoonBit 包（`src/core` + `src/infer`），native-only 的 CUDA/WebGPU/ONNX 包不进入 Wasm 构建。精简模型 = `moonvsr-sample-model`（FR-20 统一推理适配器 + FR-22 精度模式），在 Wasm 运行时（moonrun，MoonBit 官方 JS/Wasm 运行时，提供 fs/async/WASI 胶水导入）内逐帧处理一段 PPM 帧序列（短视频片段）。

构建与运行：

```bash
moon build --target wasm cmd/wasm          # 产物 _build/wasm/release/build/cmd/wasm/wasm.wasm
# 处理一段短视频片段（8 帧 32x24 -> 64x48）
moonrun _build/wasm/release/build/cmd/wasm/wasm.wasm \
  fixtures/models/sample_unsharp_v1.json \
  --in-dir frames/ --out-dir out/ [--precision fp32|fp16|int8]
```

- **语义与 native 一致**：走与 native `infer` 命令完全相同的适配器代码路径，输出 PPM 逐字节一致（WM04 实测 BYTE-IDENTICAL），输出头带 `precision=<mode>` 标签（FR-22）；
- **运行时边界**：wasm 产物导出 `memory` + `_start`，fs/async/WASI 运行时导入由 moonrun 绑定（Node 原生 `WebAssembly.instantiate` 需自行提供胶水，或直接用 moonrun）；无文件系统语义依赖的 CPU 参考路径是 Wasm 环境下的精简模型形态；
- **性能**：8 帧 32x24 片段在 moonrun 内 20 ms 完成（native 参考路径，无 GPU）。

验收脚本 `tools/wasm_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| WM01 | wasm 模块在 Node 中编译成功（memory/_start 导出 + 运行时导入） | PASS |
| WM02 | 无参运行打印 usage（exit 0） | PASS |
| WM03 | 短视频片段端到端：8 帧 32x24 → 64x48 + summary | PASS |
| WM04 | wasm 输出与 native infer 命令逐字节一致 | PASS |
| WM05 | --precision int8：头标签 + 量化生效 | PASS |
| WM06 | 非法精度明确拒绝 | PASS |
| WM07 | 缺 --in-dir 明确拒绝 | PASS |
| WM08 | 输出文件名与输入排序一致（8 帧齐全） | PASS |
| WM09 | 处理耗时记录在 summary 行 | PASS |
| WM10 | 回归：native 管线不受 wasm 入口影响 | PASS |

实测 **FR-26：10/10 通过**（单测另含 flag 解析/必选参数/usage 断言 3 项）。单元测试覆盖：wasm CLI flag 解析、必选参数缺失的明确报错、usage 文本内容。

### 视频输出：容器自动识别 + H.264/H.265（FR-30）

序列模式（`--in-dir` / `--in-raw`）与视频输入模式（`--in video.mp4`）均支持 `--out <video>` 直接输出编码视频。超分帧流式送入 ffmpeg 子进程（native-stub popen 桥）编码封装：

- **容器自动识别**：`src/codec.encoder.is_video_output()` 按扩展名路由，当前支持 `.mp4`（+movflags +faststart 边下边播）、`.mkv`、`.mov`、`.avi`、`.webm`（均走 matroska 封装，无 mp4 faststart 标记）；
- **codec 选择**：`--codec h264|h265`（默认 h264；`hevc` 作为 h265 别名），映射 libx264/libx265；非法值明确拒绝；
- **播放器兼容性**：输出固定 `yuv420p`（8bit 4:2:0），最大化常见播放器/浏览器可解码性；实测 ffprobe 断言 codec/分辨率/帧数/像素格式 + 解码往返平均像素误差 6.32/255（有损编码正常质量）；
- **与帧输出互斥**：`--out-dir`（帧目录，支持 FR-17 resume、FR-25 batch）与 `--out`（视频）二选一；视频模式不支持 `--resume`（明确报错）；单帧 `upscale --in x.ppm --out y.mp4` 明确报错引导序列模式；
- **ffmpeg 缺失**：PATH 上找不到 ffmpeg 时明确报错（编码依赖 ffmpeg 的 x264/x265）；`--fps`（默认 24，1..240）设定视频帧率。

CLI 用法：

```bash
# 序列超分 → H.264 MP4（默认 codec）
./moonbit-vsr upscale --in-dir frames/ --out out.mp4 --engine cuda
# H.265 MKV
./moonbit-vsr upscale --in-raw clip.rgb24 --raw-format rgb24 --width 640 --height 360 \
  --out out.mkv --codec h265 --fps 30
# 视频输入 → MOV / AVI / WebM（容器随 --out 扩展名自动选择）
./moonbit-vsr upscale --in in.mp4 --out out.mov --scale 2
./moonbit-vsr upscale --in in.mkv --out out.avi --scale 4
./moonbit-vsr upscale --in in.webm --out out.webm --scale 2
```

验收脚本 `tools/encode_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| E01 | H.264 MP4：ffprobe codec/64x48/6 帧/yuv420p | PASS |
| E02 | H.265 MP4：codec_name=hevc | PASS |
| E03 | H.264 MKV | PASS |
| E04 | H.265 MKV | PASS |
| E03b | MKV 容器为 matroska | PASS |
| E05 | 解码往返质量：平均像素误差 ≤ 8/255（实测 6.32） | PASS |
| E06 | MP4 faststart（moov 在 mdat 之前） | PASS |
| E07 | 非法 codec（h266）明确拒绝 | PASS |
| E08 | ffmpeg 缺失明确报错 | PASS |
| E09 | 回归：--out-dir 帧输出不受影响 | PASS |
| E10 | 输出行记录 codec/fps/帧数 | PASS |

实测 **FR-30：11/11 通过**（环境含 ffmpeg 6.x，libx264/libx265；ffmpeg 需 `apt install ffmpeg`）。单元测试覆盖：codec 解析（h264/h265/hevc 别名/非法拒绝）、视频扩展名检测、ffmpeg 编码往返产物可解码。

### 编码参数配置：帧率、CRF/码率、像素格式（FR-31）

视频输出的编码参数全面可配置（`src/codec` 的 `RateControl`/`VideoQuality`）：

- **帧率**：`--fps`（1..240，默认 24），ffprobe `r_frame_rate` 与指定值一致；
- **CRF**：`--crf 0..51`（0 = 准无损，51 = 最差；不指定用编码器默认 libx264 crf 23 / libx265 crf 28）；
- **码率**：`--bitrate 4M|2500k|4000`（纯数字按 kbps 解析）；**CRF 与码率互斥**（ffmpeg 会静默偏好其一，这里明确报错二选一）；
- **像素格式**：`--pix-fmt yuv420p|yuv422p|yuv444p|yuv420p10le`（默认 yuv420p 白名单校验，422/444 兼容性下降但支持 4:4:4 无色度采样；`yuv420p10le` 供 HDR 源 h265 重编码使用，HDR 输入未显式指定时自动选用）；
- **参数生效实证**：ffprobe 元数据逐项对应（r_frame_rate/pix_fmt/bit_rate）；CRF 0/20/40 输出体积单调递减；解码往返质量随参数变化（crf 0 + yuv444p 误差 5.00/255 vs crf 40 + yuv420p 13.25/255，2.65 倍）；`output` 行记录完整质量参数（`(h264, 24 fps, 6 frames, crf 18 yuv444p)`）；
- 帧目录模式（`--out-dir`）误用质量参数时明确报错引导视频模式。

CLI 用法：

```bash
# 高质量 H.265：crf 18 + 4:4:4 采样
./moonbit-vsr upscale --in-dir frames/ --out out.mkv --codec h265 --crf 18 --pix-fmt yuv444p
# 目标码率模式
./moonbit-vsr upscale --in-dir frames/ --out out.mp4 --bitrate 4M --fps 30
```

验收脚本 `tools/param_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| P01 | fps 生效：12/1 vs 24/1（ffprobe r_frame_rate） | PASS |
| P02 | CRF 生效：crf 0/20/40 体积单调递减 | PASS |
| P03 | 码率生效：bit_rate 字段存在且合理 | PASS |
| P04 | 像素格式生效：yuv422p/yuv444p 对应 | PASS |
| P05 | 质量参数改变解码像素：crf0+444 5.00/255 vs crf40+420 13.25/255 | PASS |
| P06 | CRF/码率互斥明确拒绝 | PASS |
| P07 | crf 范围拒绝（99） | PASS |
| P08 | 码率格式拒绝（abc） | PASS |
| P09 | 像素格式白名单拒绝（nv12） | PASS |
| P10 | 帧模式误用质量参数明确拒绝 | PASS |
| P11 | 默认回归：无参数 → yuv420p/8 帧（FR-30 行为不变） | PASS |
| P12 | 输出行记录质量参数 | PASS |

实测 **FR-31：12/12 通过**。单元测试覆盖：码率控制解析（crf/bitrate/默认/互斥/范围/格式校验）、像素格式白名单、编码往返（含 quality 参数的 start 签名）；encode_matrix 同步适配 output 行新格式（含 quality 描述）。

### 音轨输出：仅视频或带音轨（FR-32）

视频输出默认仅视频（FR-30 行为不变）；`--audio <file>` 可选提供音频输入（任何 ffmpeg 可解格式——wav/mp3/aac/m4a/flac 等），复用混流进输出视频并重编码为 AAC（最广泛支持的音频 codec），`-shortest` 把两条流截断到较短时长保证音画同步。

- **音轨可选**：不带 `--audio` 时输出只有 video 流（FR-30 回归）；帧目录模式（`--out-dir`）给 `--audio` 明确报错引导视频模式；音频文件缺失明确报错；
- **音画同步实证**：等长音频（0.25s）下视频流 0.250s / 音频流 0.232s（差 0.018s）；2s 长音频下 `-shortest` 截断输出时长到 0.250s（= 视频时长）；
- **与 codec/容器正交**：h264/h265 × mp4/mkv × 音轨组合全部可用（hevc + aac 实测）；`output` 行记录音轨状态（`audio aac` / `no audio`）。

CLI 用法：

```bash
# 带音轨视频（音频重编码为 AAC，音画同步）
./moonbit-vsr upscale --in-dir frames/ --out out.mp4 --engine cuda --audio voice.aac
# H.265 + 音轨 + MKV
./moonbit-vsr upscale --in-dir frames/ --out out.mkv --codec h265 --audio bgm.m4a
# 仅视频（默认，省略 --audio）
./moonbit-vsr upscale --in-dir frames/ --out out.mp4 --engine cuda
```

验收脚本 `tools/audio_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| A01 | 仅视频回归：无 --audio → 单 video 流 | PASS |
| A02 | 带音轨端到端：video(h264) + audio(aac) 双流 | PASS |
| A03 | 音画同步：等长音频下流时长差 ≤ 0.2s（实测 0.018s） | PASS |
| A04 | -shortest 截断：长音频 → 输出时长 = 视频时长（0.25s） | PASS |
| A05 | MKV 容器音轨（video + aac） | PASS |
| A06 | 音频文件缺失明确报错 | PASS |
| A07 | 帧模式误用 --audio 明确拒绝 | PASS |
| A08 | 输出行记录音轨状态（audio aac） | PASS |
| A09 | H.265 + 音轨组合（hevc + aac） | PASS |

实测 **FR-32：9/9 通过**。单元测试覆盖：音轨状态描述（audio_describe no audio/audio aac）；encode_matrix/param_matrix 的 output 行断言同步适配音轨后缀。

### 质量报告文件（FR-33）

序列模式支持 `--report <file.json|file.csv>` 输出质量报告（格式跟随扩展名）：**配置**（model/engine/scale/sharpen/temporal/antiflicker/window/tile/batch/roi/quality + 视频模式的 fps/codec）、**耗时**（total_ms/frames/avg_ms/min_ms/max_ms/fps）与**指标（若计算）**——`--ref-dir <dir>` 提供参考帧目录时逐帧计算 PSNR 与 SSIM（`psnr_avg_db/psnr_min_db/psnr_max_db/ssim_avg/ssim_min/ssim_max/frames_compared`），未提供时 JSON 的 `metrics` 为 `null`、CSV 的指标列留空。

- **参数校验**：report 扩展名非 .json/.csv 明确拒绝；`--ref-dir` 必须配合 `--report`（指标只写入报告）；ref 目录缺失、ref 帧尺寸与输出不符（报错含帧名上下文）明确报错；单帧模式给 `--report` 明确报错引导序列模式；
- **PSNR 语义**：相同帧钳制在 99 dB 报告上限（JSON 保持有限数值）；有损参考帧场景 PSNR 落在现实范围（实测 28.1 dB）；
- **JSON/CSV 内容对齐**：同一数据两种序列化——JSON 为 config/timing/metrics 三对象嵌套（metrics 空缺为 null），CSV 为单行扁平化（32 列表头 + 空列）。

CLI 用法：

```bash
# 带指标的质量报告（参考帧目录与输出同分辨率）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --engine cuda \
  --report report.json --ref-dir refs/
# CSV 汇总（无指标）
./moonbit-vsr upscale --in-raw clip.rgb24 --width 640 --height 360 \
  --out-dir out/ --report summary.csv
```

JSON 报告示例（节选）：

```json
{"config":{"model":"default","engine":"cuda","scale":2,...,"codec":"h264"},
 "timing":{"total_ms":3,"frames":4,"avg_ms":0,...,"fps":1333.3},
 "metrics":{"psnr_avg_db":28.1,"psnr_min_db":27.9,"psnr_max_db":28.4,"ssim_avg":0.9639,"ssim_min":0.9581,"ssim_max":0.9698,"frames_compared":4}}
```

验收脚本 `tools/report_matrix.sh` 实测：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| R01 | JSON 报告三对象 + PSNR 指标（实测 28.1 dB） | PASS |
| R02 | 无 --ref-dir → metrics 为 null | PASS |
| R03 | CSV 表头 + 单行扁平化 + 空 psnr/ssim 列 | PASS |
| R04 | config/timing 字段与 CLI 一致（cpu/scale 3） | PASS |
| R05 | report 扩展名非法拒绝（r.txt） | PASS |
| R06 | --ref-dir 无 --report 明确拒绝 | PASS |
| R07 | ref 目录缺失明确报错 | PASS |
| R08 | ref 帧尺寸不符明确报错（含帧名上下文） | PASS |
| R09 | 单帧模式拒绝 --report | PASS |
| R10 | 回归：无 --report 的运行不受影响 | PASS |

实测 **FR-33：10/10 通过**。单元测试覆盖：JSON 结构（含/无 metrics 的 null 语义）、CSV 扁平行（32 列表头 + 空列）、MetricsCollector 累计与 PSNR 上限钳制、ref 尺寸不符的明确报错。

### 有 GT 指标：PSNR 与 SSIM（FR-40）

`--ref-dir` 提供参考帧时，报告逐帧计算 PSNR 与 SSIM（`metrics.psnr_avg_db/psnr_min_db/psnr_max_db/ssim_avg/ssim_min/ssim_max/frames_compared`）：

- **PSNR**：RGB 全像素 MSE → dB，相同帧钳制 99 dB 上限；
- **SSIM**：自实现于 `src/core/metrics.mbt`——8x8 窗口在网格上对齐，尺寸非 8 倍数时用一个回退窗口覆盖尾部（尺寸小于 8 时整图作为单窗口），逐 RGB 通道、标准 C1=(0.01·255)² / C2=(0.03·255)² 稳定因子，全部窗口取均值作为单帧分数；报告同时给出帧间 `ssim_min/ssim_max`；定义与 ffmpeg `ssim` filter 在平面 RGB 上一致；
- **交叉验证**（验收标准：与主流工具误差在可接受范围内）：`tools/metrics_matrix.sh` 对同一组输出/参考帧对用 ffmpeg `psnr`/`ssim` filter 逐帧计算取均值后与报告比对——8 的倍数尺寸实测 PSNR 误差 ~2.5e-07 dB（浮点舍入级）、SSIM 误差 ~0.0039（阈值 0.005）；非 8 倍数尺寸因尾部窗口重叠，SSIM 误差 ~0.011（阈值 0.02），PSNR 仍为浮点级；
- **错误路径**：参考尺寸不符（含帧名与两侧分辨率上下文）、`--ref-dir` 无 `--report` 明确拒绝、无 `--ref-dir` 时 metrics 保持 null。

```bash
tools/metrics_matrix.sh   # FR-40 PSNR/SSIM 计算 + ffmpeg 交叉验证
```

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| M01 | 端到端报告含 psnr_avg_db + ssim_avg（8 帧） | PASS |
| M02 | PSNR vs ffmpeg（8 帧均值，≤0.05 dB） | PASS（diff ~2.5e-07） |
| M03 | SSIM vs ffmpeg（8 帧均值，≤0.005） | PASS（diff ~0.0039） |
| M04 | 指标范围合理（PSNR 10..90 dB、SSIM (0,1]） | PASS |
| M05 | CSV 携带 ssim_avg/ssim_min/ssim_max 列（32 列） | PASS |
| M06 | 参考尺寸不符明确报错 | PASS |
| M07 | 无 --ref-dir → metrics null | PASS |
| M08 | 4x4（小于一个窗口）仍能计算 SSIM | PASS |
| M09 | 37x23 非 8 倍数尺寸尾部纳入 SSIM，PSNR/SSIM 与 ffmpeg 对齐 | PASS（PSNR 浮点级，SSIM diff ~0.011） |

实测 **FR-40：9/9 通过**（约 2 秒）。单元测试：SSIM 相同图=1、不同图 <1、尺寸不符明确报错、小于一个窗口与尾部行列均参与计算。

### VMAF 质量评估（FR-41）

序列模式加 `--vmaf` 时，质量报告在 PSNR 之外输出 **VMAF 分数与计算配置**。VMAF 由可插拔后端计算；当前后端为 `ffmpeg`，即 ffmpeg 的 libvmaf 滤镜（ffmpeg 需以 `--enable-libvmaf` 构建）。

- **参数**：`--vmaf`（开关）、`--vmaf-backend ffmpeg`（默认，当前唯一后端）、`--vmaf-model vmaf_v0.6.1`（默认）；`--vmaf` 必须配合 `--report` 与 `--ref-dir`，单独出现的 `--vmaf-backend/--vmaf-model` 明确拒绝；
- **数据流**：运行中把每对“参考帧/输出帧”以 RGB24 追加到 `/tmp/moonvsr_vmaf_<ts>_*.rgb`，结束后一次调用 `ffmpeg ... -lavfi '[0:v][1:v]libvmaf=model=version=<model>:log_fmt=json:log_path=...'`，解析帧级 JSON 分数后删除临时流；参考帧尺寸沿用 FR-33 的“尺寸不符 + 帧名上下文”校验；
- **报告字段**：JSON `config.vmaf`（`off`/`ffmpeg`）、`config.vmaf_model`，`metrics.vmaf`（`avg`/`min`/`max`/`frames`，未启用为 `null`）；CSV 在配置段追加 `vmaf_backend,vmaf_model`、在指标段追加 `vmaf_avg,vmaf_min,vmaf_max,vmaf_frames`，共 32 列（含 FR-40 的 `ssim_avg/ssim_min/ssim_max`）；
- **控制台**：`vmaf    : 88.5 avg / 87.0 min / 90.0 max over 4 frames (backend=ffmpeg model=vmaf_v0.6.1)`；`report` 行追加 ` | vmaf <avg> avg`；
- **错误路径**：ffmpeg 不在 PATH、非法 backend/model、缺 `--report`/`--ref-dir`、后端非零退出（提示检查 libvmaf）均明确报错。

CLI 用法：

```bash
# VMAF + PSNR 写入同一份报告（参考帧目录与输出同分辨率）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --engine cuda \
  --report report.json --ref-dir refs/ --vmaf
# 显式指定后端与模型
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --engine cpu \
  --report report.csv --ref-dir refs/ \
  --vmaf --vmaf-backend ffmpeg --vmaf-model vmaf_v0.6.1
```

JSON 报告示例（节选）：

```json
{"config":{"model":"default","engine":"cpu","scale":2,...,"vmaf":"ffmpeg","vmaf_model":"vmaf_v0.6.1"},
 "timing":{"total_ms":3,"frames":4,...},
 "metrics":{"psnr_avg_db":28.1,...,"vmaf":{"avg":88.5,"min":87.0,"max":90.0,"frames":4}}}
```

验收脚本 `tools/vmaf_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| V01 | JSON 报告含 VMAF 分数 + 配置，PSNR 同时保留 | PASS |
| V02 | 显式 `--vmaf-model` 写入报告，控制台输出 backend/model | PASS |
| V03 | 未启用 `--vmaf` → `config.vmaf=off`、`metrics.vmaf=null` | PASS |
| V04 | CSV 报告 vmaf 配置列 + 分数列（32 列） | PASS |
| V05 | `--vmaf` 缺 `--report` 明确拒绝 | PASS |
| V06 | `--vmaf` 缺 `--ref-dir` 明确拒绝 | PASS |
| V07 | 非法 VMAF 后端明确拒绝（列出 available） | PASS |
| V08 | 单帧模式拒绝 `--vmaf` | PASS |
| V09 | 后端非零退出明确报错（含 libvmaf 提示） | PASS |
| V10 | ffmpeg 不在 PATH 明确报错 | PASS |
| V11 | `--vmaf-model` 缺 `--vmaf` 明确拒绝 | PASS |
| V12 | 回归：无 `--vmaf/--report` 的序列运行不受影响 | PASS |
| V13 | 后端返回帧数与记录帧对数不一致明确报错（防静默丢帧） | PASS |

实测 **FR-41：13/13 通过**（本机没有带 libvmaf 的 ffmpeg，脚本自动放置一个生成 libvmaf JSON 的 ffmpeg stub，验证帧对收集、分数解析、报告序列化与全部错误路径；真实 libvmaf 分数需在安装相应 ffmpeg 的环境复核）。单元测试覆盖：libvmaf 帧级 JSON 解析（avg/min/max）、VMAF 配置/分数在 JSON 与 CSV 中的序列化、模型名过滤器注入校验、RGB24 临时流追加写入、后端帧数一致性校验。

### 无 GT 质量提示（FR-42）

没有参考帧（无 GT）时，加 `--quality-hints` 让质量报告附带**定性**基础质量提示：清晰度与压缩伪影估计。它们只是提示性结论，不是硬性指标，不参与任何通过/失败判定。

- **参数**：`--quality-hints`（开关），只要求 `--report`，不要求 `--ref-dir`（这正是无 GT 场景）；单帧模式、缺 `--report` 均明确拒绝；
- **算法**：对每个输出帧在 luma 通道上计算（a）平均绝对拉普拉斯响应作为清晰度分数；（b）8×8 块边界平均梯度 / 块内平均梯度作为块效应（压缩伪影）分数；序列内取平均后分档为 `low`/`medium`/`high`；
- **报告**：启用时 JSON 顶层增加 `hints`：`{"sharpness":"low|medium|high","compression_artifacts":"low|medium|high","summary":"...","method":"advisory: ... (no ground truth)"}`（method 说明这是无 GT 的定性估计）；未启用时报告仍是 config/timing/metrics 三对象（FR-33 兼容），无参考时 `metrics` 仍为 `null`；CSV 启用时在末尾追加 `sharpness_hint,compression_artifacts_hint`（34 列），未启用为 32 列；
- **控制台**：`hints   : sharpness=high, compression_artifacts=low (sharp detail; no obvious compression artifacts)`；`report` 行附带 hints 摘要；
- **阈值（仅用于定性分档）**：清晰度 <8 low、<40 medium、其余 high；块效应 <1.3 low、<1.8 medium、其余 high；不同内容/分辨率下可按需调整。

CLI 用法：

```bash
# 无 GT：只提供输出帧，报告里附带定性质量提示
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --engine cpu \
  --report hints.json --quality-hints
# 有 GT 时也可同时给提示与 PSNR
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --engine cpu \
  --report both.json --ref-dir refs/ --quality-hints
```

JSON 报告示例（节选）：

```json
{"config":{...},"timing":{...},"metrics":null,
 "hints":{"sharpness":"high","compression_artifacts":"low","summary":"sharp detail; no obvious compression artifacts","method":"advisory: laplacian sharpness + 8x8 block-boundary ratio (no ground truth)"}}
```

验收脚本 `tools/hints_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| H01 | 无参考目录 + hints：JSON 含 hints，metrics 为 null | PASS |
| H02 | 高清晰度帧序列 → sharpness=high | PASS |
| H03 | 平滑帧序列 → sharpness=low | PASS |
| H04 | 带 8×8 块边界序列 → compression_artifacts=high | PASS |
| H05 | 未启用 hints：JSON 顶层仍是 config/timing/metrics | PASS |
| H06 | CSV 启用 hints：34 列且 hint 列有值 | PASS |
| H07 | `--quality-hints` 缺 `--report` 明确拒绝 | PASS |
| H08 | 单帧模式拒绝 `--quality-hints` | PASS |
| H09 | 与 `--ref-dir` 共存：hints 与 PSNR 同时写入 | PASS |
| H10 | 未启用 hints 的 CSV 为 32 列 | PASS |
| H11 | hints JSON 带 advisory method 说明（无 GT 定性） | PASS |

实测 **FR-42：11/11 通过**（用高清晰棋盘、平滑渐变、8×8 块边界合成帧验证清晰度/压缩伪影分档，以及 JSON/CSV 序列化与错误路径）。单元测试覆盖：清晰度/块效应分数可区分合成帧、分档阈值、hints 序列化（启用/未启用，含 advisory method）、`--quality-hints` 需要 `--report`。

### CLI 工具（FR-50）

统一入口为 `moonbit-vsr`（仓库根 `./moonbit-vsr`，转发到 native 构建产物）。`moonbit-vsr --help` 输出完整命令与参数说明，`--version` 输出版本。

- **入口**：`./moonbit-vsr <command> ...`；包装器执行 release/debug 中较新的产物（避免陈旧 release 遮蔽新 debug），两者都缺失时提示先构建；
- **输入 / 输出**：`--in` / `--in-dir` / `--in-raw`，`--out` / `--out-dir`；
- **模型 / 倍率 / 配置**：`--model`、`--scale`、`--config` / `--config-out`；
- **日志级别 / 格式**：`--log-level error|warn|info|debug`（默认 `info`）；`--log-format text|json`（默认 `text`，见 FR-52）；`--quiet` 仍可只抑制逐帧进度。`error` 抑制 config/summary/进度/设备等运行日志，`debug` 额外打印 `debug   :` 诊断；`probe/quality/models/infer` 的结果输出不受影响；
- **帮助 / 版本**：`-h`、`--help`、`help`、`--version`、`version`；
- 未知命令、非法或缺少取值的 `--log-level` 均非零退出并明确报错。

示例命令（可跑通）：

```bash
./moonbit-vsr --help
./moonbit-vsr --version
./moonbit-vsr upscale --in in.ppm --out out.ppm --model default \
  --scale 2 --config pipeline.cfg --log-level info
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 \
  --config config.cfg --config-out effective.cfg --log-level debug
```

验收脚本 `tools/cli_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| C01 | `--help` 列出命令与输入/输出/模型/倍率/配置/日志级别参数 | PASS |
| C02 | `-h` / `help` 与 `--help` 等价 | PASS |
| C03 | `--version` 输出版本 | PASS |
| C04 | `upscale --help` 打印帮助 | PASS |
| C05 | 未知命令非零退出并提示 | PASS |
| C06 | 非法 `--log-level` 明确拒绝 | PASS |
| C07 | `--log-level` 缺值明确拒绝 | PASS |
| C08 | 示例命令（in/out/model/scale/config/log-level）端到端跑通 | PASS |
| C09 | `--log-level error` 抑制运行摘要与进度 | PASS |
| C10 | `--log-level debug` 输出诊断行 | PASS |
| C11 | `--quiet` 抑制逐帧进度但保留摘要 | PASS |
| C12 | `--config-out` 保存生效配置 | PASS |

实测 **FR-50：12/12 通过**（包装器入口 + 帮助/版本 + 参数校验 + 示例命令 + 日志级别行为）。单元测试覆盖：`--log-level` 解析与运行时切换、帮助文本包含全部必需参数。

### 进度输出与结构化日志（FR-52）

长任务（`--in-dir` / `--in-raw` 序列）逐帧输出完成百分比与剩余时间估计：

```text
frame 1/8 (12%) | 5 ms | avg 5 ms | eta 35 ms
frame 2/8 (25%) | 4 ms | avg 4 ms | eta 24 ms
...
frame 8/8 (100%) | 4 ms | avg 4 ms | eta 0 s
```

- **百分比**：`done/total` 同时给出 `(NN%)`；
- **剩余时间**：`avg = 已用墙钟时间 / 已完成帧数`，`eta = (total - done) * avg`；不足 1 秒显示 `ms`，否则显示 `x.y s`（短任务也会给出估算值）；
- **raw 模式**同步输出百分比/avg/ETA，并保留 `raw -> ppm` 汇信息；
- `--quiet` 抑制逐帧进度但保留 `summary`；`--log-level error` 抑制所有 info/progress（输出文件仍写入）；
- `--log-format text|json`（默认 `text`）：JSON 模式每个运行日志一行结构化 JSON：

```json
{"event":"progress","phase":"dir","done":3,"total":8,"percent":37.5,"frame_ms":4,"avg_ms":4,"eta_ms":20,"detail":""}
{"level":"info","message":"summary : 8 frames | total 34 ms | avg 4 ms | ..."}
{"level":"error","message":"error: unknown command: foo"}
```

查询命令（`probe/quality/infer/models`）的结果仍保持人类可读文本；进度与运行日志（info/warn/debug/error）在 JSON 模式下结构化。非法/缺值 `--log-format` 明确拒绝。

```bash
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --log-format json
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --quiet   # 仅 summary
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 2 --log-level error
```

验收脚本 `tools/progress_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| P01 | dir 文本进度含百分比/avg/ETA，百分比单调到 100% 且摘要存在 | PASS |
| P02 | `--quiet` 抑制逐帧进度但保留摘要 | PASS |
| P03 | raw 文本进度含百分比/ETA/`raw -> ppm` | PASS |
| P04 | JSON 进度事件含 event/phase/done/total/percent/frame_ms/avg_ms/eta_ms | PASS |
| P05 | JSON 运行日志为 level/message 结构（config/summary） | PASS |
| P06 | JSON 模式错误日志为结构化对象 | PASS |
| P07 | 非法 `--log-format` 明确拒绝 | PASS |
| P08 | `--log-format` 缺值明确拒绝 | PASS |
| P09 | `--log-level error` 抑制进度 | PASS |
| P10 | `--help` 列出 `--log-format text|json` | PASS |
| P11 | `--quiet` + JSON：无 progress 事件，但保留 summary 事件 | PASS |
| P12 | raw + JSON：进度事件结构化且到达 100% | PASS |

实测 **FR-52：12/12 通过**。单元测试覆盖：`--log-format` 解析/运行时切换、百分比计算、ETA 时长格式化、帮助文本包含日志格式。

### 本地 HTTP API（FR-53，可选模块）

可选的本地 HTTP 服务 `moonbit-vsr-api`，用于提交 `moonbit-vsr upscale` 作业、轮询状态/进度、获取结果。接口文档见 [`docs/http_api.md`](docs/http_api.md)，并可在运行时访问 `GET /openapi.json`。

```bash
moon build --target native
./moonbit-vsr-api --host 127.0.0.1 --port 8080 --work-dir .moonvsr-api --max-jobs 4
```

- **提交**：`POST /v1/jobs`，JSON 字段 `input`（单帧）或 `input_dir`（序列）二选一，可选 `model/scale/engine/config/log_level`；返回 `202` + job id；
- **查询**：`GET /v1/jobs/{id}` 返回状态/进度/结果元数据；`GET /v1/jobs/{id}/result` 返回结构化结果；
- **取结果**：单帧 `GET /v1/jobs/{id}/output` 返回 PPM 字节；序列 `GET /v1/jobs/{id}/outputs` 返回帧列表；`GET /v1/jobs/{id}/log` 返回日志（含 FR-52 JSON progress 事件）；
- **并发隔离**：每个作业在 `<work-dir>/jobs/<job-id>/` 独立目录、独立子进程中运行；输出路径由服务器分配（客户端不能指定输出路径），`--max-jobs` 用信号量限制并发，状态为 `queued/running/succeeded/failed`；
- **文档**：`docs/http_api.md` 覆盖端点、请求/响应 schema、状态码、并发与安全边界；`GET /openapi.json` 是 OpenAPI 3.0 描述；
- **安全边界**：默认只绑定 `127.0.0.1`，无鉴权；请求中的输入路径是服务器本地路径，适合本机/内网受控环境。

```bash
curl -sS -X POST http://127.0.0.1:8080/v1/jobs \
  -H 'Content-Type: application/json' \
  -d '{"input":"/data/frame.ppm","model":"fast","scale":2,"engine":"cpu"}'
curl -sS http://127.0.0.1:8080/v1/jobs/<id>
curl -sS http://127.0.0.1:8080/v1/jobs/<id>/output -o result.ppm
```

验收脚本 `tools/http_api_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| A01 | `/health` 返回状态/版本/并发上限 | PASS |
| A02 | 单帧作业提交 → 成功 → result → 下载 PPM | PASS |
| A03 | 序列作业 success → report → outputs（4 帧） | PASS |
| A04 | `/v1/jobs` 列出作业 | PASS |
| A05 | 未知作业 404 | PASS |
| A06 | `input` 与 `input_dir` 同时给出 400 | PASS |
| A07 | 非法 JSON 400 | PASS |
| A08 | 未知字段 400 | PASS |
| A09 | 输入路径不存在 400 | PASS |
| A10 | 作业日志包含 FR-52 结构化进度 | PASS |
| A11 | OpenAPI 包含端点与 schema | PASS |
| A12 | 根索引列出端点 | PASS |
| A13 | 3 个并发作业 id/dir/output 全部隔离且成功 | PASS |
| A14 | 非法 model → failed + 非零退出 + result 409 | PASS |
| A15 | 不支持的方法 405 | PASS |
| A16 | 单帧/序列用错 output 端点 400 | PASS |
| A17 | 超过 1 MiB 的请求体 413 | PASS |

实测 **FR-53：17/17 通过**（本地 HTTP 服务、作业隔离、结果获取与 OpenAPI 文档）。单元测试覆盖：作业请求解析/字段校验、CLI 参数与输出目录隔离、FR-52 进度事件解析、job id 唯一性。

### MoonBit SDK（FR-54）

`src/sdk` 把推理核心包装成可直接 `import "IvanAXu/moonvsr/src/sdk"` 的库，便于在 MoonBit 项目里二次开发，而不必经过 CLI 或 HTTP API：

```moonbit
let session = @sdk.Session::open_fp32("models/sample_unsharp_v1.json")
let upscaled = session.upscale(image)          // 同一 session 可连续处理多帧
session.release()
```

- **Session**：`open(model_path, precision)` 按扩展名分发到 sample JSON（NHWC）或 ONNX（NCHW，加载时校验版本与 IO shape）；`upscale`、`upscale_checked(scale)`（输出尺寸与倍率不符时明确报错）、`describe`、幂等 `release`（重复释放安全，释放后调用明确报错）；
- **便捷 API**：`upscale_frame(model, image, precision)`（一次性）、`upscale_ppm(model, in, out, precision)`（文件级）、`upscale_dir(model, in_dir, out_dir, precision)`（目录内 `.ppm` 排序处理，返回帧数，空目录明确报错）；
- **精度**：沿用 FR-22 的 `@infer.Precision`（fp32/fp16/int8），从模型加载到执行生效；
- **最小可运行示例**：`examples/sdk_upscale/`，支持单帧（`--in/--out`）与目录（`--in-dir/--out-dir`）两种模式，纯 PPM、零 GPU 依赖：

```bash
moon build --target native
_build/native/release/build/examples/sdk_upscale/sdk_upscale.exe \
  --model fixtures/models/sample_unsharp_v1.json \
  --in frame.ppm --out out.ppm
```

验收脚本 `tools/sdk_matrix.sh`：

| 用例 | 断言 | 结果 |
| --- | --- | --- |
| S01 | 示例产物构建成功 | PASS |
| S02 | 单帧 6×4 → 12×8，PPM 合法 | PASS |
| S03 | `--scale` 匹配通过、不匹配明确报错 | PASS |
| S04 | 目录 API：3 帧输入 → 3 帧输出（12×8） | PASS |
| S05 | SDK 输出与 CLI `infer` 逐像素一致 | PASS（payload sha256 相同） |
| S06 | ONNX（NCHW identity）经 SDK 可用 | PASS |
| S07 | 非法 `--precision` 明确拒绝 | PASS |
| S08 | 模型不存在明确失败 | PASS |
| S09 | 缺参数打印 usage 并非零退出 | PASS |

实测 **FR-54：9/9 通过**（纯 CPU 示例模型）。单元测试覆盖：Session 加载/推理/尺寸校验/幂等释放与释放后报错、一次性与文件/目录辅助 API、空目录与缺失模型错误路径。

### 非功能验收（NFR）

非功能目标、测试环境、实测数值与未达标项统一记录在 [`docs/nfr.md`](docs/nfr.md)，可执行验收为 `tools/nfr_matrix.sh`（性能类目标按“实测值 + MEASURE”呈现，不把硬件差异当作功能回归）。

```bash
moon build --target native --release
bash tools/nfr_matrix.sh
```

关键结论（本机：Linux + NVIDIA A16 + `sample_unsharp_v1` 基线模型）：

| ID | 状态 | 说明 |
| --- | --- | --- |
| NFR-01/02 | GPU 达标（x4 约 51–66 FPS、单帧 15 ms）；CPU 未达标（fast 2.6–2.9 FPS / 1080p 159 ms） | CPU 后端是 Lanczos3 参考实现；本轮权重/索引预计算使 CPU 重采样提速 4–9×，输出逐像素不变 |
| NFR-03 | 达标 | `--version` 约 5–10 ms；含模型单帧 <10 ms |
| NFR-04 | 部分达标 | 显式 `--sharpen 1.4`：合成图 +1.59 dB / +0.032 SSIM；多内容平均 +1.68 dB 但 SSIM ≈0（无学习模型） |
| NFR-05 | 达标 | anti-flicker 帧间 MAD 41.8 → 32.3；`tools/stability_demo.sh` 提供主观样例 |
| NFR-06 | 达标 | 1080p 输出 CPU RSS ≤39 MB；CUDA `--tile 512` 显存 84 MiB |
| NFR-07/09/10 | 达标 | `--memory-limit-mb` 分配前拒绝超限；配置 `version: 1` 锚点；soak 10 min 84507 轮 0 失败 |
| NFR-08 | 部分达标 | Linux 原生 + wasm 已验收；macOS/Windows 条件编译（dylib/dll、`_popen`、TMPDIR/TEMP）已加入，尚未在对应 runner 验证 |
| NFR-12/13 | 达标 | 加载前 SHA-256（`--model-sha256`）、默认无网络客户端、wasm 只用宿主传入路径 |
| NFR-11 | 达标 | `--skip-errors`（`--in-dir`）：坏帧记录后继续，摘要含 failed 计数 |
| NFR-14/15 | 达标 | 单测 + 30 余个矩阵脚本；错误/日志/配置字段统一文档；JSON 错误带 `kind` 类别码 |

新增的两个容错/安全参数：

```bash
# NFR-11: 单帧解码/推理失败时跳过并记录，其余帧继续（批量在该模式下退化为逐帧）
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --skip-errors
# NFR-12: 加载前固定模型摘要（64 位小写 hex），不匹配直接拒绝
./moonbit-vsr infer --in in.ppm --out out.ppm --model model.json \
  --model-sha256 6b9a59be...6177fc
# NFR-07: 按输出分辨率估算单帧工作集，超出上限时不分配直接拒绝
./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --scale 4 --memory-limit-mb 1024
# NFR-10: 连续处理 soak（默认 60 s；8 h = 28800）
tools/nfr_soak.sh --seconds 28800
```

## 环境说明与限制

- 本机 NVIDIA A16 的 **Vulkan ICD 不可用**（容器未暴露 GPU 给 Vulkan），WebGPU adapter 请求失败（`WgpuRequestAdapterFailed`，无 llvmpipe 软件后端可拿），所以 WebGPU 后端在本机不可用；CUDA 路径可正常访问 GPU，`--engine auto` 默认选中 CUDA。FR-24 起 WebGPU 不可用时自动回退（`fallback:` 日志 + cpu 兜底），`probe` 会原位报告该状态。（2026-11-26 更新：安装 ffmpeg 时顺带升级 mesa 后 llvmpipe Vulkan 可用，WebGPU 后端恢复可用，`probe` 现报告 `[available]`；backend_matrix 已改为动态探测两种环境形态。）
- 输入为 PPM 序列，视频封装/解码由 ffmpeg 承担。
- VMAF（FR-41）要求 PATH 中有以 `--enable-libvmaf` 构建的 ffmpeg；缺失时 `--vmaf` 在启动阶段明确报错，`tools/vmaf_matrix.sh` 在没有真实后端时改用 stub 验证链路。
- FR-42 的清晰度/压缩伪影提示为定性分档，阈值只用于生成提示文本，不作为质量通过标准。
- 时序融合未使用运动估计/光流，依赖邻域钳制抑制拖影。
- 可扩展方向：批量帧/异步流水重叠 H2D-D2H、FP16 计算、把锐化与时序合并进垂直 pass、接入 ESPCN/FSRCNN 权重做 CNN 推理。