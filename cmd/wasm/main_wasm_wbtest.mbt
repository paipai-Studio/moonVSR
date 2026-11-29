///|
test "flag_value parses wasm cli flags (FR-26)" {
  let args = [
    "wasm.wasm", "model.json", "--in-dir", "frames", "--out-dir", "out",
    "--precision", "int8",
  ]
  inspect(flag_value(args, "--in-dir") == Some("frames"), content="true")
  inspect(flag_value(args, "--out-dir") == Some("out"), content="true")
  inspect(flag_value(args, "--precision") == Some("int8"), content="true")
  inspect(flag_value(args, "--missing") is None, content="true")
}

///|
test "required_flag rejects missing values with a clear error (FR-26)" {
  let args = ["wasm.wasm", "model.json"]
  let failed = try {
    ignore(required_flag(args, "--in-dir"))
    false
  } catch {
    msg => "\{msg}".contains("--in-dir is required")
  }
  inspect(failed, content="true")
}

///|
test "usage mentions the trimmed pipeline (FR-26)" {
  let text = usage()
  inspect(text.contains("FR-26"), content="true")
  inspect(text.contains("moonvsr-sample-model"), content="true")
}
