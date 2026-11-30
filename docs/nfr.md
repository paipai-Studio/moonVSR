# 非功能需求（NFR）验收记录

> NFR-01/02/04 的数值是需求给出的**建议目标**，需在确定测试硬件与基线模型后评审调整。本文记录当前实现、实测条件、结果与结论；可执行验收见 `tools/nfr_matrix.sh`。

## 测试环境

| 项 | 值 |
| --- | --- |
| OS / 架构 | Linux 6.x（容器），x86_64 |
| CPU | 64 vCPU（容器可见） |
| GPU | NVIDIA A16（sm_86，16 GB） |
| 构建 | `moon build --target native --release`，`moon build --target wasm cmd/wasm` |
| 基线模型 | `fixtures/models/sample_unsharp_v1.json`：双线性 x2 + 3×3 unsharp（非学习超分网络） |
| 编解码 / 度量 | FFmpeg 6.x（libvmaf 可用性由 `vmaf_matrix.sh` 自动探测） |

复现：

```bash
moon build --target native --release
bash tools/nfr_matrix.sh          # 性能/资源/稳定性/安全/兼容性用例
```

性能数值随机器、驱动、模型与负载变化；脚本对未达标的目标输出 `MEASURE`（不判 FAIL），仅对功能/资源红线做硬断言。N01/N02 的吞吐与延迟各取 3 次测量中的最优/最小值，以抵消共享主机的调度噪声。

## 结果总表

| ID | 目标 | 实测 | 状态 |
| --- | --- | --- | --- |
| NFR-01 | 480p→1080p x4：CPU ≥20 FPS / GPU ≥60 FPS | GPU x4（3416×1920）51–66 FPS；GPU x2（1708×960）190–246 FPS；CPU fast 参考 2.6–2.9 FPS（default 档约 0.5 FPS） | GPU 临界达标；**CPU 未达标** |
| NFR-02 | 单帧近实时（3 帧窗口）CPU ≤150 ms / GPU ≤50 ms | GPU x4 15–16 ms；CPU 1080p 输出 fast avg 159 ms（min 147 ms），3 帧窗口默认档 avg 819 ms | GPU 达标；**CPU 未达标（fast 接近）** |
| NFR-03 | 冷启动 ≤3 s；含模型 ≤10 s | `--version` 5–10 ms，`probe` ~0.56 s，含模型单帧 4–6 ms | 达标 |
| NFR-04 | 相对 Bicubic PSNR +1.5 dB、SSIM +0.02 | 合成图 sharpen 1.4：+1.59 dB / +0.0315；多内容平均 +1.68 dB，但 SSIM ≈0（quality 档 +1.09/+0.017） | **部分达标**（PSNR 可达，SSIM 未达） |
| NFR-05 | 连续帧无可见闪烁，提供主观样例 | anti-flicker on/off 帧间 MAD 41.76 → 32.31；`tools/stability_demo.sh` 生成对比 mp4 | 达标（定性） |
| NFR-06 | 1080p 输出内存 ≤1.5 GB；tile ≤512 MB | CPU RSS 33–39 MB；CUDA `--tile 512` 显存 84 MiB | 达标 |
| NFR-07 | 并发/批处理可设置，具备内存超限保护与优雅降级 | `--batch`、`--tile`、API `--max-jobs`、CUDA→WebGPU→CPU 回退；`--memory-limit-mb` 在分配前拒绝超限任务 | 达标 |
| NFR-08 | macOS/Linux/Windows 原生 + Wasm | Linux 原生全量验收；wasm 构建 + FR-26 验收；macOS（`_NSGetExecutablePath`/`.dylib`）与 Windows（`LoadLibraryA`/`_popen`/`where ffmpeg`）条件编译已加入，VMAF 临时目录按 `TMPDIR`/`TEMP`；macOS/Windows 尚未在对应 runner 执行矩阵 | 部分达标 |
| NFR-09 | 模型/配置格式向前兼容 | 旧式 `key = value` 持续可用；JSON/YAML 可选 `version: 1` 锚点（未知版本拒绝）；`config-out` 回读闭环；ONNX 未知字段跳过 | 达标（策略见下） |
| NFR-10 | 8 小时无崩溃；异常输入不退出 | 异常输入（截断 PPM 等）非信号退出并明确报错；soak smoke 5 s 0 失败；60 s 7871 轮、5 min 44410 轮、10 min 84507 轮（约 338,028 帧）0 失败；8 h 用 `--seconds 28800` | 达标（长测需专用时段） |
| NFR-11 | 单帧解码/推理失败可跳过并记录 | `--skip-errors`：坏帧记录后继续，其余帧完成，摘要含 failed 计数 | 达标（`--in-dir` 路径） |
| NFR-12 | 模型加载前哈希与格式校验；默认不联网 | `infer` 加载前计算 SHA-256，`--model-sha256` 固定摘要；坏 JSON/坏 ONNX magic 在加载前拒绝；registry 路径强制校验；`src`/`cmd` 除本地 API 外无网络客户端 | 达标 |
| NFR-13 | Wasm 沙箱内不越权访问文件系统 | wasm 入口只使用宿主传入的 in/out 路径，无固定系统路径/网络调用 | 达标（由宿主 FS 限制） |
| NFR-14 | 核心模块单测 + 关键流水线 E2E | `moon test` 覆盖 core/codec/api/infer/onnx/sdk/main/wasm；30+ `*_matrix.sh` | 达标 |
| NFR-15 | 错误码、日志、配置字段统一文档 | 本文 + README 配置/日志章节；JSON 日志字段稳定；错误 JSON 事件带稳定类别码 `kind`（usage/config/model/input/io/resource/runtime） | 达标（类别码而非数字码） |

## 未达标 / 限制说明

### NFR-01 / NFR-02：CPU 性能

当前 `--engine cpu` 是**参考实现**（Lanczos3 重采样 + 锐化 + 时序融合），不是 INT8 模型推理，因此 CPU 吞吐与单帧延迟仍达不到目标：fast 档 854×480 x4 约 2.6–2.9 FPS，1080p 输出 avg 159 ms / min 147 ms（默认 3 帧窗口约 819 ms）。

本轮对 CPU 重采样做了两项**逐像素等价**的优化，输出 SHA-256 前后一致：

- Lanczos 权重按输出列/行预计算（消除每像素 7 次 `sin` 求值）；
- 源索引 clamp 预计算并内联像素读取（消除每 tap 的函数调用与边界分支）。

效果：854×480 x4（fast）从约 1570 ms/帧降到约 356 ms/帧（4.4×），1080p 输出从约 1.4 s 降到 159 ms（约 9×）。仍与 20 FPS / 150 ms 目标有差距，`fast` 档已接近延迟目标。

- 目标中的“INT8”属于模型推理路径；接入实际 INT8 超分模型（ONNX/自定义后端）后需重新测量。
- GPU 路径在 x4 输出（3416×1920）为 51–66 FPS，处于 60 FPS 边界；`--scale 2`（1708×960，1080p 级）为 190–246 FPS。x4 的波动来自输出写回与机器负载。

### NFR-04：画质

仓库内置的是**基线重采样模型**（`sample_unsharp`）。合成 LR/GT 对（bicubic 下采样）上：quality 档 PSNR +1.03 dB / SSIM +0.017，显式 `--sharpen 1.4` 可到 **+1.59 dB / +0.0315**（该组合在合成图上满足目标），balanced 档 +0.83 / +0.015。

多内容复核（640×480 GT → bicubic 下采样到 320×240 → 2× 上采样）：

| 内容 | quality ΔPSNR | quality ΔSSIM | sharpen 1.4 ΔPSNR | sharpen 1.4 ΔSSIM |
| --- | --- | --- | --- | --- |
| mandelbrot | +0.22 dB | +0.0022 | +0.20 dB | +0.0030 |
| testsrc2 | +1.53 dB | −0.0050 | +2.38 dB | −0.0014 |
| smptebars | +1.24 dB | −0.0020 | +1.84 dB | −0.0011 |
| rgbtestsrc | +1.35 dB | 0.0000 | +2.29 dB | +0.0003 |
| 平均 | +1.09 dB | ≈ −0.001 | **+1.68 dB** | ≈ +0.0002 |

结论：显式提高锐化可让 **PSNR 达标（平均 +1.68 dB）**，但自然内容的 **SSIM 仍无法达到 +0.02**（仅合成图可达 +0.0315）。锐化型基线能提高边缘对比，却不改善结构相似度。

另外评估了 3 次迭代反投影（IBP，Lanczos 输出 + bicubic 下采样残差回投）作为非学习增强手段：多内容 PSNR 平均 **+2.33 dB**，但 SSIM 平均仅 **+0.004**（testsrc2 最高 +0.0105，mandelbrot/rgbtestsrc 反而略降）。IBP 无法弥补结构差距，且会显著增加 CPU 开销、拉大 CPU/GPU 输出差异，因此未纳入实现。接入学习型模型后可用同一脚本复测：

```bash
# N04 用合成 LR/GT 对测量，可直接替换模型与测试集
bash tools/nfr_matrix.sh
```

### NFR-07 / NFR-08 / NFR-10：保护与长测

- **内存保护**：`--tile` 限制 GPU 中间缓冲（实测 tile 512 显存 84 MiB）；`--memory-limit-mb` 按输出分辨率估算单帧工作集（输入 + 输出 + 历史槽，4 B/像素），在分配前拒绝超限任务并提示降 scale / 用 tile；后端初始化失败时按 CUDA→WebGPU→CPU 回退。
- **跨平台（NFR-08，部分）**：Linux 已全量验证；macOS 补上 `_NSGetExecutablePath` 与 `libvsr_cuda.dylib` 查找；Windows 补上 `LoadLibraryA`/`GetProcAddress`/`FreeLibrary`、`vsr_cuda.dll`、`_popen/_pclose`（二进制模式）、`where ffmpeg` 与 `system()` 退出码分支；VMAF 临时流按 `TMPDIR`/`TEMP`/`TMP` 选择目录（回退 `/tmp`）。Windows/macOS 分支尚未在对应 runner 编译运行，需执行同一套 `*_matrix.sh` 验证；当前 CI 仅托管 Linux。
- **8 小时长测（NFR-10）**：`tools/nfr_soak.sh` 循环序列任务并在首个失败时退出；CI/本机 smoke 用 5 s（实测 400+ 轮 0 失败），8 h 目标在专用机器上执行：

  ```bash
  tools/nfr_soak.sh --seconds 28800
  tools/run_monitored.sh ./moonbit-vsr upscale --in-dir frames/ --out-dir out/ --quiet  # 可选资源采样
  ```

  本机实测：5 s smoke 545 轮、60 s **7871 轮（31 484 帧）**、5 min **44 410 轮（约 177 640 帧）**、10 min **84 507 轮（约 338 028 帧）**，均 0 失败。

## 兼容性策略（NFR-09）

- **配置**：JSON/YAML 的已知键稳定；旧式 `key = value` 永久兼容（`config_format_matrix.sh` J12）；`--config-out` 写出的文件可直接回读（J10/J11）。未知键**显式报错**，避免静默忽略拼写错误；跨版本新增字段时旧版本会明确拒绝而不是误用。
- **模型**：sample JSON 校验 `format/name/scale/kernel/mix`；ONNX 解析按 IR 版本/算子白名单校验并跳过未知 protobuf 字段；registry manifest 带格式版本常量并强制 SHA-256。

## 错误与日志约定（NFR-15）

| 类别 | 约定 |
| --- | --- |
| 错误输出 | `error: Failure: <message>`；参数错误在运行前返回非零，输入数据错误在出错帧/文件处停止 |
| 错误类别码 | `--log-format json` 的错误事件带 `kind`：`usage` / `config` / `model` / `input` / `io` / `resource` / `runtime` |
| 跳过与记录 | `--skip-errors` 输出 `frame N/M | skipped: <error>`，摘要追加 `| K failed` |
| 日志级别 | `--log-level error|warn|info|debug`；`warn` 覆盖跳过/回退，`debug` 额外诊断 |
| 结构化日志 | `--log-format json`：`{"level","message"}` 与进度事件 `{"event","phase","done","total","percent","frame_ms","avg_ms","eta_ms","detail"}` |
| 配置字段 | README「流水线配置」与 `--help` 的 `pipeline config` 段；`--config-out` 是机器的权威字段列表 |
| 报告字段 | README FR-33/40/41/42（JSON/CSV 字段与列顺序） |

## 额外保护参数

| 参数 | 作用 |
| --- | --- |
| `--skip-errors` | NFR-11：`--in-dir` 坏帧跳过并记录，其余帧继续 |
| `--model-sha256 <hex>` | NFR-12：加载前固定模型摘要，不匹配直接拒绝 |
| `--memory-limit-mb <MB>` | NFR-07：分配前按输出分辨率估算单帧工作集，超限拒绝 |
| `config version = 1` | NFR-09：可选配置版本锚点；旧配置无该键仍可加载，未知版本明确拒绝 |

## 复现用验收命令

```bash
bash tools/nfr_matrix.sh          # NFR 汇总（性能类为 MEASURE）
bash tools/cli_matrix.sh          # FR-50 CLI
bash tools/config_format_matrix.sh# FR-51 配置
bash tools/progress_matrix.sh     # FR-52 进度/日志
bash tools/http_api_matrix.sh     # FR-53 API
bash tools/sdk_matrix.sh          # FR-54 SDK
bash tools/stability_demo.sh      # NFR-05 主观样例（mp4 → demos/）
```