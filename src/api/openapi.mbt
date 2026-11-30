///|
/// FR-53: OpenAPI 3.0 description served at `GET /openapi.json`. Kept as a
/// static document so the HTTP surface and its schemas stay discoverable.
let openapi_cache : Ref[Json?] = Ref(None)

///|
pub fn openapi_json() -> Json {
  match openapi_cache.val {
    Some(v) => v
    None => {
      let parsed = parse_openapi_json()
      openapi_cache.val = Some(parsed)
      parsed
    }
  }
}

///|
fn parse_openapi_json() -> Json {
  let text =
    #|{
    #|  "openapi": "3.0.3",
    #|  "info": {
    #|    "title": "moonbit-vsr local API",
    #|    "version": "0.1.1",
    #|    "description": "Optional local HTTP API for submitting moonbit-vsr upscale jobs, polling status, and fetching results. Every job runs in an isolated work directory and child process."
    #|  },
    #|  "paths": {
    #|    "/health": {
    #|      "get": {
    #|        "summary": "Health and job counters",
    #|        "responses": {
    #|          "200": { "description": "OK", "content": { "application/json": { "schema": { "type": "object" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs": {
    #|      "get": {
    #|        "summary": "List jobs",
    #|        "responses": {
    #|          "200": { "description": "OK", "content": { "application/json": { "schema": { "type": "object", "properties": { "jobs": { "type": "array", "items": { "$ref": "#/components/schemas/Job" } }, "count": { "type": "integer" } } } } } }
    #|        }
    #|      },
    #|      "post": {
    #|        "summary": "Submit an upscale job",
    #|        "requestBody": {
    #|          "required": true,
    #|          "content": { "application/json": { "schema": { "$ref": "#/components/schemas/JobRequest" } } }
    #|        },
    #|        "responses": {
    #|          "202": { "description": "Accepted", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/JobAccepted" } } } },
    #|          "400": { "description": "Invalid request", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs/{id}": {
    #|      "get": {
    #|        "summary": "Query job status, progress and result metadata",
    #|        "parameters": [ { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } } ],
    #|        "responses": {
    #|          "200": { "description": "Job record", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Job" } } } },
    #|          "404": { "description": "Unknown job", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs/{id}/result": {
    #|      "get": {
    #|        "summary": "Fetch structured result metadata",
    #|        "parameters": [ { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } } ],
    #|        "responses": {
    #|          "200": { "description": "Result", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/JobResultEnvelope" } } } },
    #|          "409": { "description": "Job is not finished successfully", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs/{id}/output": {
    #|      "get": {
    #|        "summary": "Download the single-frame PPM output",
    #|        "parameters": [ { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } } ],
    #|        "responses": {
    #|          "200": { "description": "PPM bytes", "content": { "image/x-portable-pixmap": { "schema": { "type": "string", "format": "binary" } } } },
    #|          "409": { "description": "Job is not finished successfully", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs/{id}/outputs": {
    #|      "get": {
    #|        "summary": "List sequence output frames",
    #|        "parameters": [ { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } } ],
    #|        "responses": {
    #|          "200": { "description": "Frame names", "content": { "application/json": { "schema": { "type": "object", "properties": { "id": { "type": "string" }, "frame_count": { "type": "integer" }, "outputs": { "type": "array", "items": { "type": "string" } } } } } } },
    #|          "409": { "description": "Job is not finished successfully", "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/v1/jobs/{id}/log": {
    #|      "get": {
    #|        "summary": "Fetch the job log (FR-52 JSON progress events included)",
    #|        "parameters": [ { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } } ],
    #|        "responses": {
    #|          "200": { "description": "Text log", "content": { "text/plain": { "schema": { "type": "string" } } } }
    #|        }
    #|      }
    #|    },
    #|    "/openapi.json": {
    #|      "get": { "summary": "This document", "responses": { "200": { "description": "OpenAPI JSON" } } }
    #|    }
    #|  },
    #|  "components": {
    #|    "schemas": {
    #|      "JobRequest": {
    #|        "type": "object",
    #|        "description": "Exactly one of input/input_dir is required. Outputs are always written inside the server-allocated job directory.",
    #|        "properties": {
    #|          "input": { "type": "string", "description": "Path to one PPM frame" },
    #|          "input_dir": { "type": "string", "description": "Path to a numbered PPM sequence" },
    #|          "model": { "type": "string", "description": "default | fast | model file path" },
    #|          "scale": { "type": "integer", "minimum": 1 },
    #|          "engine": { "type": "string", "enum": [ "auto", "cuda", "webgpu", "cpu" ] },
    #|          "config": { "type": "string", "description": "JSON/YAML/legacy config path" },
    #|          "log_level": { "type": "string", "enum": [ "error", "warn", "info", "debug" ], "default": "info" }
    #|        }
    #|      },
    #|      "JobAccepted": {
    #|        "type": "object",
    #|        "properties": {
    #|          "id": { "type": "string" },
    #|          "status": { "type": "string", "enum": [ "queued" ] },
    #|          "status_url": { "type": "string" },
    #|          "result_url": { "type": "string" },
    #|          "log_url": { "type": "string" }
    #|        }
    #|      },
    #|      "JobProgress": {
    #|        "type": "object",
    #|        "properties": {
    #|          "done": { "type": "integer" },
    #|          "total": { "type": "integer" },
    #|          "percent": { "type": "number" },
    #|          "eta_ms": { "type": "number" }
    #|        }
    #|      },
    #|      "Job": {
    #|        "type": "object",
    #|        "properties": {
    #|          "id": { "type": "string" },
    #|          "status": { "type": "string", "enum": [ "queued", "running", "succeeded", "failed" ] },
    #|          "created_at": { "type": "integer" },
    #|          "started_at": { "type": "integer", "nullable": true },
    #|          "finished_at": { "type": "integer", "nullable": true },
    #|          "exit_code": { "type": "integer", "nullable": true },
    #|          "error": { "type": "string", "nullable": true },
    #|          "request": { "$ref": "#/components/schemas/JobRequest" },
    #|          "progress": { "$ref": "#/components/schemas/JobProgress" },
    #|          "result": { "$ref": "#/components/schemas/JobResult" },
    #|          "dir": { "type": "string" },
    #|          "status_url": { "type": "string" },
    #|          "result_url": { "type": "string" },
    #|          "log_url": { "type": "string" }
    #|        }
    #|      },
    #|      "JobResult": {
    #|        "type": "object",
    #|        "properties": {
    #|          "type": { "type": "string", "enum": [ "frame", "sequence" ] },
    #|          "output": { "type": "string" },
    #|          "output_url": { "type": "string" },
    #|          "output_dir": { "type": "string" },
    #|          "frame_count": { "type": "integer" },
    #|          "report": { "type": "string", "nullable": true },
    #|          "outputs_url": { "type": "string" }
    #|        }
    #|      },
    #|      "JobResultEnvelope": {
    #|        "type": "object",
    #|        "properties": {
    #|          "id": { "type": "string" },
    #|          "status": { "type": "string" },
    #|          "result": { "$ref": "#/components/schemas/JobResult" }
    #|        }
    #|      },
    #|      "Error": {
    #|        "type": "object",
    #|        "properties": {
    #|          "error": { "type": "string" },
    #|          "status": { "type": "integer" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  try {
    @json.parse(text)
  } catch {
    _ => {
      let empty : Map[String, Json] = Map([])
      Json::object(empty)
    }
  }
}
