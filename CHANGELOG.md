# Changelog

所有显著变更记录于此。版本遵循 [SemVer](https://semver.org/)，格式参考 [Keep a Changelog](https://keepachangelog.com/)。

## [Unreleased]

### Fixed

- **竖拍视频方向修正**（5183fa4）：解码管道显式 `-noautorotate`，修复旋转源（手机竖拍）按错误尺寸读帧导致的画面错乱；编码路径 muxer 静默丢弃旋转 metadata，finish() 以容器级流复制注入兜底（MP4 rotate= / MKV rotation=）；删除重复 `-map 0:v:0`，修复音轨透传时静默产出第二个无旋转 metadata 的视频轨
- **--audio 音轨静默丢失**（9706809）：显式 `-map` 存在使 ffmpeg 默认流选择失效，外部音频 mux 路径补 `-map 1:a?`；f08a697 引入、首次推送 CI 后由 FR-32 捕捉
- 前后参数一致性审计：显式 SAR 保留写回、旋转 metadata 按容器写回与写后校验（f35ebbb）
- cuda/build.sh 兼容老驱动与老版 nvcc（18a009b）

### Added

- 原生视频路径两层自检体系（f6b145e）：单元 wbtest 固化命令约束 + 端到端矩阵 N01~N15；N14 红蓝方向样本做旋转画面契约校验，N15 帧号编码样本做分数帧率逐帧对号契约校验
- native_matrix.sh 纳入 CI（FR-01 原生视频路径验收步骤），GPU 包单元测试纳入 CI（无设备 skip）
- VMAF 真值验收 workflow（vmaf.yml）：按需/每周编译 libvmaf + 带 libvmaf 的 ffmpeg，以真实 VMAF 分数跑 FR-41 矩阵（主 CI 保持 stub 快路径）
- README 安装章节：mooncakes 库依赖、CLI 源码构建、系统依赖表、安装验证（700ed79）
- gpu wbtest 无可用 WebGPU 设备时显式 skip（pass with note），全量 `moon test` 在无 GPU 环境可绿（184/184）

## [0.1.2] - 2026-11-30

### Added

- **HDR10 / HLG 静态元数据识别与透传**（FR-06，dee37cf）：probe 扫描 stream 色彩标签与前 5 帧 side data（Mastering display / Content light level / Dolby Vision 标记），x265 透传 `-master-display` / `-max-cll` / 色彩标签；DV 明示不保留 RPU
- **视频容器输入输出完整管线**（befd855 / af4857e）：MP4/MOV/MKV/AVI/WebM 扩展名自动路由，分数帧率保持、音轨透传与选择、HDR 明确提示不静默降级

### Changed

- 移除重复的 ffmpeg 可用性检测函数（acfb158），更新视频编解码注释（4509940）

## [0.1.1] - 2026-11-30

### Added

- FR-30/31/32 输出验收纳入 CI；推理层验收（infer/onnx/precision/registry）进 CI
- FR-40 metrics 验收与 FR-40..42 质量检查加固（7b0cc8b）
- FR-54 MoonBit SDK（Session 单帧/文件/目录）与最小可运行示例（60be18a）
- NFR 系列验收：帧跳过与模型哈希防护（d0bc5e6）、内存守卫与 soak（bf9fd59）、malformed-input 覆盖（84f1bcb）、性能采样加固（aa4b773）、错误分类结构化日志（83a64d9）
- 跨平台：macOS 路径 hook 与可移植 VMAF 临时目录（0664a49）、Windows 条件分支（4e304e4）

### Changed

- CPU Lanczos 重采样预计算权重加速（461fe22）

### Fixed

- wasm 矩阵 debug 回退与 CLI 入口文档（535e2e2）；demo 输出迁移至 demos/（c59b965）

## [0.1.0] - 2026-11-30

初始发布。

### Added

- **GPU 视频超分核心**：每帧三 pass（Lanczos3 双向重采样 → 边缘感知 USM 锐化 → TAA 风格时序融合）；CUDA（dlopen 运行时加载）/ WebGPU（WGSL + wgpu-native）/ CPU（纯 MoonBit 参考实现）三后端同数学逐像素一致
- FR-01~17：容器与编码矩阵、原始帧序列输入（YUV/RGB + 色彩矩阵）、音轨透传与选择、时间/帧范围裁剪、HDR 提示、倍率/时序窗口/模型预设/tile 分块/ROI/画质档位/抗闪烁开关/断点续跑
- FR-20~23：统一推理适配接口（InferenceAdapter）、ONNX 加载与版本/shape 校验（最小 protobuf 解析器）、FP32/FP16/INT8 精度模式、本地模型注册表（SHA-256 完整性）
- FR-42：无参考清晰度 / 压缩伪影质量提示
- FR-50~54：CLI 入口与日志分级（d3ece70）、JSON/YAML 配置文件与优先级规则（6453e5c）、进度百分比与 ETA 结构化日志（0c1c8c1）、本地 HTTP API（隔离作业队列 + OpenAPI，ed8bc85）
- ffmpeg 错误桥修复与 API/配置健壮性加固（6a5066a）
- GitHub Actions CI（2e152b9）与 wasm 验收（41fc951）
- ffmpeg 错误链路修复后重构模块名为 IvanAXu/moonvsr 并发布 mooncakes（c4ae727）
