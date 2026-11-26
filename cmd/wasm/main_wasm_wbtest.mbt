///|
test "flag_value parses wasm cli flags (FR-26)" {
  let args = [
    "wasm.wasm", "model.json", "--in-dir", "frames", "--out-dir", "out",
    "--precision", "int8",
  ]
  inspect(flag_value(args, "--in-dir"), content="Some(frames)")
  inspect(flag_value(args, "--out-dir"), content="Some(out)")
  inspect(flag_value(args, "--precision"), content="Some(int8)")
  inspect(flag_value(args, "--missing"), content="None")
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
