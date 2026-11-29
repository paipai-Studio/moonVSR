# moonbit-vsr 本地 HTTP API（FR-53）

可选的本地 HTTP 服务，用于提交 `moonbit-vsr upscale` 任务、查询状态/进度、获取结果。服务默认只绑定 `127.0.0.1`；每个任务在独立的作业目录和独立子进程中运行，提交的任务之间不会共享输出路径或状态。

## 启动

```bash
moon build --target native
./moonbit-vsr-api --host 127.0.0.1 --port 8080 --work-dir .moonvsr-api --max-jobs 4
```

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `--host` | `127.0.0.1` | 绑定地址；建议保持本机回环地址 |
| `--port` | `8080` | TCP 端口；`0` 表示由系统分配（启动日志会打印实际地址） |
| `--work-dir` | `.moonvsr-api` | 作业状态与输出根目录 |
| `--max-jobs` | `4` | 同时运行的最大子进程数；超出的任务状态为 `queued` |
| `--vsr-bin` | `./moonbit-vsr` | 执行任务用的 CLI 入口（可指向 `main.exe`） |
| `-h`, `--help` | — | 打印帮助 |

启动后：

```text
api     : listening on http://127.0.0.1:8080 (work-dir=.moonvsr-api, max-jobs=4)
```

## 作业隔离

- 每个作业创建 `<work-dir>/jobs/<job-id>/`，包含 `request.json`、`job.json`、`log.txt`、`out.ppm`（单帧）或 `out/ + report.json`（序列）。
- 输出路径由服务器分配，客户端不能指定输出路径，因此并发提交不会互相覆盖。
- 每个作业由独立子进程执行；`--max-jobs` 用信号量限制并发数。
- 作业状态在服务器内存中维护，并同步写入 `job.json` 便于排查。
- 进程退出码、日志、结果路径和进度（来自 FR-52 JSON 日志）通过状态接口返回。

## 作业状态

`queued` → `running` → `succeeded` / `failed`

| 状态 | 含义 |
| --- | --- |
| `queued` | 已接受，等待并发槽位 |
| `running` | 子进程已启动 |
| `succeeded` | 退出码 0 且输出存在 |
| `failed` | 启动失败、非零退出或输出缺失 |

## 接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/health` | 健康检查、作业数、最大并发、工作目录 |
| GET | `/` | API 索引与端点列表 |
| GET | `/openapi.json` | OpenAPI 3.0 文档 |
| GET | `/v1/jobs` | 列出所有作业 |
| POST | `/v1/jobs` | 提交作业（`202 Accepted`） |
| GET | `/v1/jobs/{id}` | 状态、进度、结果元数据、请求回显 |
| GET | `/v1/jobs/{id}/result` | 结构化结果（仅成功作业） |
| GET | `/v1/jobs/{id}/output` | 单帧结果 PPM 原始字节 |
| GET | `/v1/jobs/{id}/outputs` | 序列结果帧文件名列表 |
| GET | `/v1/jobs/{id}/log` | 作业日志（含 FR-52 JSON 进度事件） |

错误统一返回：

```json
{"error":"...","status":400}
```

常见状态码：`400` 请求/路径非法，`404` 未知作业或路由，`405` 方法不允许，`409` 作业尚未成功完成，`413` 请求体超过 1 MiB。

### POST /v1/jobs

请求体字段（`input` 与 `input_dir` 必须二选一）：

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `input` | string | 二选一 | 单个 PPM 帧路径（服务器本地路径） |
| `input_dir` | string | 二选一 | PPM 序列目录（服务器本地路径） |
| `model` | string | 否 | `default` / `fast` / 模型文件路径 |
| `scale` | integer | 否 | 放大倍率，`>= 1` |
| `engine` | string | 否 | `auto` / `cuda` / `webgpu` / `cpu` |
| `config` | string | 否 | JSON/YAML/legacy 配置文件路径 |
| `log_level` | string | 否 | `error` / `warn` / `info` / `debug`，默认 `info` |

示例（单帧）：

```bash
curl -sS -X POST http://127.0.0.1:8080/v1/jobs \
  -H 'Content-Type: application/json' \
  -d '{"input":"/data/frames/f_000.ppm","model":"fast","scale":2,"engine":"cpu"}'
```

响应 `202`：

```json
{
  "id":"job-1795944765525-0",
  "status":"queued",
  "status_url":"/v1/jobs/job-1795944765525-0",
  "result_url":"/v1/jobs/job-1795944765525-0/result",
  "log_url":"/v1/jobs/job-1795944765525-0/log"
}
```

示例（序列）：

```bash
curl -sS -X POST http://127.0.0.1:8080/v1/jobs \
  -H 'Content-Type: application/json' \
  -d '{"input_dir":"/data/frames","engine":"cpu","scale":2,"config":"/data/pipeline.yaml"}'
```

### GET /v1/jobs/{id}

```json
{
  "id":"job-1795944765525-0",
  "status":"succeeded",
  "created_at":1795944765525,
  "started_at":1795944765525,
  "finished_at":1795944765528,
  "exit_code":0,
  "error":null,
  "request":{"input":"/data/frames/f_000.ppm","model":"fast","scale":2,"engine":"cpu"},
  "progress":{"done":1,"total":1,"percent":100,"eta_ms":0},
  "result":{"type":"frame","output":"/.../job-.../out.ppm","output_url":"/v1/jobs/job-.../output"},
  "dir":"/.../jobs/job-...",
  "status_url":"/v1/jobs/job-...",
  "result_url":"/v1/jobs/job-.../result",
  "log_url":"/v1/jobs/job-.../log"
}
```

序列成功时 `result` 为：

```json
{
  "type":"sequence",
  "output_dir":"/.../jobs/job-.../out",
  "frame_count":4,
  "report":"/.../jobs/job-.../report.json",
  "outputs_url":"/v1/jobs/job-.../outputs"
}
```

`progress` 来自作业日志中最后一条 FR-52 `progress` 事件；运行中可轮询该字段。

### GET /v1/jobs/{id}/result

成功时返回：

```json
{"id":"job-...","status":"succeeded","result":{"type":"frame","output":"...","output_url":"..."}}
```

未完成时返回 `409`：

```json
{"error":"job is running; result is available only after success","status":409}
```

### GET /v1/jobs/{id}/output

单帧作业成功后返回 `image/x-portable-pixmap` 原始 PPM：

```bash
curl -sS http://127.0.0.1:8080/v1/jobs/<id>/output -o result.ppm
```

序列作业请使用 `/outputs`。

### GET /v1/jobs/{id}/outputs

```json
{"id":"job-...","frame_count":4,"outputs":["f_000.ppm","f_001.ppm","f_002.ppm","f_003.ppm"]}
```

### GET /v1/jobs/{id}/log

返回文本日志，每行包含 FR-52 结构化日志（`--log-format json`），例如：

```json
{"event":"progress","phase":"dir","done":2,"total":4,"percent":50,"frame_ms":4,"avg_ms":4,"eta_ms":8,"detail":""}
```

### GET /health

```json
{"status":"ok","version":"0.1.0","jobs":3,"max_jobs":4,"work_dir":".moonvsr-api"}
```

## 失败与结果

- 模型/参数错误由 CLI 拒绝，作业进入 `failed`，`exit_code` 非 0，`error` 给出提示；`/log` 保留完整日志。
- 输入文件/目录/配置文件在提交时校验，缺失直接 `400`。
- 作业成功但输出缺失（异常情况）也会标记为 `failed`。
- 只读取服务器作业目录中的结果，不接受客户端输出路径。

## 安全边界

- 默认绑定 `127.0.0.1`；不要直接暴露到公网。
- 请求中的输入路径是**服务器本地路径**，不是上传内容；适合本机/内网受控环境。
- 没有鉴权；如需远程访问，请置于反向代理和访问控制之后。
- 作业输出由服务器分配目录，避免并发覆盖；输入路径仍由调用方提供，请只允许可信客户端访问。

## 并发示例

```bash
for i in 1 2 3; do
  curl -sS -X POST http://127.0.0.1:8080/v1/jobs \
    -H 'Content-Type: application/json' \
    -d "{\"input\":\"/data/f_000.ppm\",\"model\":\"fast\",\"scale\":2,\"engine\":\"cpu\"}" &
done
wait
curl -sS http://127.0.0.1:8080/v1/jobs
```

每个响应中的 `dir` 与 `result` 路径互不相同；`--max-jobs` 控制同时执行数。

## OpenAPI

`GET /openapi.json` 返回 OpenAPI 3.0 文档，包含上述路径、请求/响应 schema 与状态描述，可直接导入支持 OpenAPI 的工具。验证脚本：`tools/http_api_matrix.sh`。YAML 形式配置见 FR-51；VMAF/质量提示可通过 `config` 文件或后续扩展请求字段加入。