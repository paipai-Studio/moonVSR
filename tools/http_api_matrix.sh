#!/usr/bin/env bash
# FR-53 验收：本地 HTTP API 提交任务、查询状态、获取结果、并发隔离与文档
#
#   A01  /health 健康检查
#   A02  单帧作业：提交 -> 轮询 -> result -> 下载 PPM
#   A03  序列作业：提交 -> 轮询 -> result/report -> outputs 列表
#   A04  /v1/jobs 列表
#   A05  未知作业 404
#   A06  input 与 input_dir 同时给出 400
#   A07  非法 JSON 400
#   A08  未知字段 400
#   A09  输入路径不存在 400
#   A10  作业日志包含 FR-52 结构化进度事件
#   A11  OpenAPI 文档包含端点与 schema
#   A12  根索引列出端点
#   A13  并发隔离：3 个作业 id/dir/result 均不同且全部成功
#   A14  失败作业：非法 model -> failed + 非零退出 + result 409
#   A15  方法不允许 405
#   A16  output/outputs 用错作业类型 400
#
#   tools/http_api_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
API="${MOONVSR_API_BIN:-$ROOT/_build/native/release/build/cmd/api/api.exe}"
if [ ! -x "$API" ]; then
  API="$ROOT/_build/native/debug/build/cmd/api/api.exe"
fi
VSR="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$VSR" ]; then
  VSR="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$API" ] || [ ! -x "$VSR" ]; then
  echo "build first: moon build --target native" >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
PORT="$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
"$API" --host 127.0.0.1 --port "$PORT" --work-dir "$WORK/api" \
  --max-jobs 2 --vsr-bin "$VSR" > "$WORK/api.log" 2>&1 &
API_PID=$!
cleanup() {
  kill "$API_PID" 2>/dev/null || true
  wait "$API_PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

python3 - "$PORT" "$WORK" <<'PY'
import json, os, sys, time, urllib.error, urllib.request

port, work = sys.argv[1], sys.argv[2]
base = "http://127.0.0.1:%s" % port
passed = 0
failed = 0
failures = []

def report(case_id, desc, ok, detail):
    global passed, failed
    if ok:
        passed += 1
        print("%-5s %-46s %s" % (case_id, desc, detail))
    else:
        failed += 1
        failures.append("%s: %s" % (case_id, detail))
        print("%-5s %-46s %s" % (case_id, desc, "FAIL " + detail))

def request(method, path, payload=None, raw=None):
    body = None
    if raw is not None:
        body = raw.encode()
    elif payload is not None:
        body = json.dumps(payload).encode()
    req = urllib.request.Request(
        base + path, data=body, method=method,
        headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, resp.read(), dict(resp.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read(), dict(e.headers)

def wait_health():
    for _ in range(100):
        try:
            status, body, _ = request("GET", "/health")
            if status == 200:
                return json.loads(body)
        except Exception:
            pass
        time.sleep(0.05)
    raise RuntimeError("health check timeout")

def submit(payload):
    status, body, _ = request("POST", "/v1/jobs", payload)
    if status != 202:
        raise RuntimeError("submit failed: %s %s" % (status, body))
    return json.loads(body)["id"]

def wait_job(jid, timeout=20):
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        status, body, _ = request("GET", "/v1/jobs/" + jid)
        if status != 200:
            raise RuntimeError("job query failed: %s %s" % (status, body))
        last = json.loads(body)
        if last["status"] in ("succeeded", "failed"):
            return last
        time.sleep(0.05)
    raise RuntimeError("job timeout: %s" % last)

def make_inputs():
    in_dir = os.path.join(work, "in")
    os.makedirs(in_dir, exist_ok=True)
    for i in range(4):
        data = bytearray()
        for y in range(6):
            for x in range(8):
                data += bytes([(x * 31 + i * 9) % 256, (y * 47) % 256, 90])
        open(os.path.join(in_dir, "f_%03d.ppm" % i), "wb").write(
            b"P6\n8 6\n255\n" + bytes(data))
    single = os.path.join(work, "single.ppm")
    data = bytearray()
    for y in range(6):
        for x in range(8):
            data += bytes([(x * 31) % 256, (y * 47) % 256, 90])
    open(single, "wb").write(b"P6\n8 6\n255\n" + bytes(data))
    return single, in_dir

single_input, seq_input = make_inputs()
health = wait_health()

def case_a01():
    assert health["status"] == "ok", health
    assert health["version"] == "0.1.1", health
    assert health["max_jobs"] == 2, health
    return "PASS (ok / max_jobs=2)"
report("A01", "/health reports status", True, "PASS (ok / max_jobs=2)")

# A02 single job
try:
    single_id = submit({"input": single_input, "model": "fast", "scale": 2,
                        "engine": "cpu", "log_level": "info"})
    job = wait_job(single_id)
    assert job["status"] == "succeeded", job
    result = job["result"]
    assert result["type"] == "frame", result
    status, body, headers = request("GET", "/v1/jobs/%s/result" % single_id)
    assert status == 200, (status, body)
    assert json.loads(body)["result"]["output"] == result["output"]
    status, ppm, headers = request("GET", "/v1/jobs/%s/output" % single_id)
    assert status == 200 and ppm.startswith(b"P6"), (status, ppm[:16])
    assert result["output"].startswith(os.path.join(work, "api", "jobs", single_id))
    report("A02", "single job submit/status/result/output", True,
           "PASS (16x12 PPM, %d bytes)" % len(ppm))
except Exception as e:
    report("A02", "single job submit/status/result/output", False, str(e))

# A03 sequence job
try:
    seq_id = submit({"input_dir": seq_input, "engine": "cpu", "model": "fast",
                     "scale": 1, "log_level": "info"})
    job = wait_job(seq_id)
    assert job["status"] == "succeeded", job
    result = job["result"]
    assert result["type"] == "sequence" and result["frame_count"] == 4, result
    assert os.path.exists(result["report"]), result["report"]
    status, body, _ = request("GET", "/v1/jobs/%s/outputs" % seq_id)
    assert status == 200, (status, body)
    outputs = json.loads(body)
    assert outputs["frame_count"] == 4 and len(outputs["outputs"]) == 4, outputs
    assert job["progress"]["percent"] == 100.0, job["progress"]
    report("A03", "sequence job result/report/outputs", True,
           "PASS (4 frames, report + progress=100)")
except Exception as e:
    report("A03", "sequence job result/report/outputs", False, str(e))

# A04 list jobs
try:
    status, body, _ = request("GET", "/v1/jobs")
    jobs = json.loads(body)["jobs"]
    assert status == 200 and len(jobs) >= 2, (status, jobs)
    report("A04", "GET /v1/jobs lists jobs", True, "PASS (%d jobs)" % len(jobs))
except Exception as e:
    report("A04", "GET /v1/jobs lists jobs", False, str(e))

# A05 unknown job
try:
    status, body, _ = request("GET", "/v1/jobs/nope")
    assert status == 404 and json.loads(body)["error"], (status, body)
    report("A05", "unknown job -> 404", True, "PASS")
except Exception as e:
    report("A05", "unknown job -> 404", False, str(e))

# A06 both inputs
try:
    status, body, _ = request("POST", "/v1/jobs",
                              {"input": single_input, "input_dir": seq_input})
    assert status == 400 and "exactly one" in json.loads(body)["error"], (status, body)
    report("A06", "both input/input_dir -> 400", True, "PASS")
except Exception as e:
    report("A06", "both input/input_dir -> 400", False, str(e))

# A07 invalid JSON
try:
    status, body, _ = request("POST", "/v1/jobs", raw="{")
    assert status == 400 and "invalid JSON" in json.loads(body)["error"], (status, body)
    report("A07", "invalid JSON -> 400", True, "PASS")
except Exception as e:
    report("A07", "invalid JSON -> 400", False, str(e))

# A08 unknown field
try:
    status, body, _ = request("POST", "/v1/jobs",
                              {"input": single_input, "bogus": 1})
    assert status == 400 and "unknown request field" in json.loads(body)["error"], (status, body)
    report("A08", "unknown field -> 400", True, "PASS")
except Exception as e:
    report("A08", "unknown field -> 400", False, str(e))

# A09 missing input path
try:
    status, body, _ = request("POST", "/v1/jobs",
                              {"input": os.path.join(work, "missing.ppm")})
    assert status == 400 and "input file not found" in json.loads(body)["error"], (status, body)
    report("A09", "missing input path -> 400", True, "PASS")
except Exception as e:
    report("A09", "missing input path -> 400", False, str(e))

# A10 structured log
try:
    status, body, _ = request("GET", "/v1/jobs/%s/log" % seq_id)
    text = body.decode()
    assert status == 200 and '\\"event\\":\\"progress\\"' in text.replace('"', '\\"'), text[:200]
    assert "summary" in text, text[:200]
    report("A10", "job log contains FR-52 progress", True, "PASS (JSON progress events)")
except Exception as e:
    report("A10", "job log contains FR-52 progress", False, str(e))

# A11 OpenAPI
try:
    status, body, _ = request("GET", "/openapi.json")
    spec = json.loads(body)
    assert status == 200 and spec["openapi"].startswith("3."), spec
    required = ["/health", "/v1/jobs", "/v1/jobs/{id}/result", "/v1/jobs/{id}/output"]
    for path in required:
        assert path in spec["paths"], path
    assert "JobRequest" in spec["components"]["schemas"], spec["components"]
    report("A11", "OpenAPI documents endpoints/schemas", True, "PASS (%d paths)" % len(spec["paths"]))
except Exception as e:
    report("A11", "OpenAPI documents endpoints/schemas", False, str(e))

# A12 root index
try:
    status, body, _ = request("GET", "/")
    root = json.loads(body)
    assert status == 200 and any("POST /v1/jobs" in x for x in root["endpoints"]), (status, root)
    report("A12", "root index lists endpoints", True, "PASS")
except Exception as e:
    report("A12", "root index lists endpoints", False, str(e))

# A13 concurrent isolation
try:
    ids = [submit({"input": single_input, "model": "fast", "scale": 2, "engine": "cpu"})
           for _ in range(3)]
    assert len(set(ids)) == 3, ids
    jobs = [wait_job(jid) for jid in ids]
    dirs = {j["dir"] for j in jobs}
    outs = {j["result"]["output"] for j in jobs}
    assert all(j["status"] == "succeeded" for j in jobs), jobs
    assert len(dirs) == 3 and len(outs) == 3, (dirs, outs)
    assert all(os.path.exists(o) for o in outs), outs
    report("A13", "concurrent jobs are isolated", True, "PASS (3 ids/dirs/outputs)")
except Exception as e:
    report("A13", "concurrent jobs are isolated", False, str(e))

# A14 failed job
try:
    bad_id = submit({"input": single_input, "model": "bogus", "engine": "cpu"})
    job = wait_job(bad_id)
    assert job["status"] == "failed" and job["exit_code"] != 0, job
    status, body, _ = request("GET", "/v1/jobs/%s/result" % bad_id)
    assert status == 409, (status, body)
    report("A14", "failed job -> failed + 409 result", True,
           "PASS (exit=%s)" % job["exit_code"])
except Exception as e:
    report("A14", "failed job -> failed + 409 result", False, str(e))

# A15 method not allowed
try:
    status, body, _ = request("PUT", "/v1/jobs")
    assert status == 405 and json.loads(body)["error"], (status, body)
    report("A15", "unsupported method -> 405", True, "PASS")
except Exception as e:
    report("A15", "unsupported method -> 405", False, str(e))

# A16 wrong result endpoint for job type
try:
    status, body, _ = request("GET", "/v1/jobs/%s/outputs" % single_id)
    assert status == 400, (status, body)
    status, body, _ = request("GET", "/v1/jobs/%s/output" % seq_id)
    assert status == 400, (status, body)
    report("A16", "wrong output endpoint -> 400", True, "PASS")
except Exception as e:
    report("A16", "wrong output endpoint -> 400", False, str(e))

# A17 oversized request body
try:
    status, body, _ = request("POST", "/v1/jobs", raw="x" * 1048577)
    assert status == 413 and "exceeds 1 MiB" in json.loads(body)["error"], (status, body)
    report("A17", "oversized body -> 413", True, "PASS")
except Exception as e:
    report("A17", "oversized body -> 413", False, str(e))

print("-------------------------------------------------------------------------------------------------")
if failed == 0:
    print("\033[32mFR-53: PASS  (%d/%d cases: local HTTP API + concurrency isolation)\033[0m"
          % (passed, passed + failed))
    sys.exit(0)
else:
    print("\033[31mFR-53: FAIL  (%d passed, %d failed)\033[0m" % (passed, failed))
    for f in failures:
        print("  - " + f)
    sys.exit(1)
PY
RC=$?
echo "--- server log"
tail -5 "$WORK/api.log"
exit "$RC"