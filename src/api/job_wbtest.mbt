///|
test "parse single-frame job request (FR-53)" {
  let request = parse_job_request(
    "{\"input\":\"/tmp/in.ppm\",\"model\":\"fast\",\"scale\":2,\"engine\":\"cpu\",\"log_level\":\"debug\"}",
  )
  inspect(request.input == Some("/tmp/in.ppm"), content="true")
  inspect(request.input_dir is None, content="true")
  inspect(request.model == Some("fast"), content="true")
  inspect(request.scale == Some(2), content="true")
  inspect(request.engine == Some("cpu"), content="true")
  inspect(request.log_level == Some("debug"), content="true")
}

///|
test "parse sequence request and reject invalid combinations (FR-53)" {
  let request = parse_job_request("{\"input_dir\":\"/tmp/frames\"}")
  inspect(request.input_dir == Some("/tmp/frames"), content="true")
  let both = try {
    ignore(
      parse_job_request("{\"input\":\"/tmp/in.ppm\",\"input_dir\":\"/tmp/frames\"}"),
    )
    false
  } catch {
    msg => "\{msg}".contains("exactly one")
  }
  inspect(both, content="true")
  let neither = try {
    ignore(parse_job_request("{}"))
    false
  } catch {
    msg => "\{msg}".contains("exactly one")
  }
  inspect(neither, content="true")
  let unknown = try {
    ignore(parse_job_request("{\"input\":\"/tmp/in.ppm\",\"bogus\":1}"))
    false
  } catch {
    msg => "\{msg}".contains("unknown request field: bogus")
  }
  inspect(unknown, content="true")
  let bad_scale = try {
    ignore(parse_job_request("{\"input\":\"/tmp/in.ppm\",\"scale\":1.5}"))
    false
  } catch {
    msg => "\{msg}".contains("integer")
  }
  inspect(bad_scale, content="true")
  let bad_level = try {
    ignore(parse_job_request("{\"input\":\"/tmp/in.ppm\",\"log_level\":\"loud\"}"))
    false
  } catch {
    msg => "\{msg}".contains("log_level")
  }
  inspect(bad_level, content="true")
}

///|
test "job cli args isolate outputs under job dir (FR-53)" {
  let single = parse_job_request(
    "{\"input\":\"/tmp/in.ppm\",\"model\":\"fast\",\"scale\":2,\"engine\":\"cpu\",\"config\":\"/tmp/cfg.json\"}",
  )
  let args = single.cli_args("/tmp/jobs/one")
  inspect(args[0], content="upscale")
  inspect(args.contains("/tmp/jobs/one/out.ppm"), content="true")
  inspect(args.contains("--report"), content="false")
  inspect(args.contains("--config"), content="true")
  inspect(args.contains("--log-format"), content="true")
  inspect(args.contains("json"), content="true")
  let seq = parse_job_request("{\"input_dir\":\"/tmp/seq\"}")
  let seq_args = seq.cli_args("/tmp/jobs/two")
  inspect(seq_args.contains("--in-dir"), content="true")
  inspect(seq_args.contains("/tmp/jobs/two/out"), content="true")
  inspect(seq_args.contains("--report"), content="true")
  inspect(seq_args.contains("/tmp/jobs/two/report.json"), content="true")
}

///|
test "job progress picks the last structured event (FR-53)" {
  let text =
    "{\"level\":\"info\",\"message\":\"config  : ...\"}\n{\"event\":\"progress\",\"done\":1,\"total\":4,\"percent\":25.0,\"eta_ms\":30}\n{\"event\":\"progress\",\"done\":2,\"total\":4,\"percent\":50.0,\"eta_ms\":20}\n"
  let progress = match parse_last_progress(text) {
    Some(p) => p
    None => fail("progress should parse")
  }
  inspect(progress.done, content="2")
  inspect(progress.total, content="4")
  inspect(progress.percent, content="50")
  inspect(progress.eta_ms, content="20")
  inspect(parse_last_progress("plain text") is None, content="true")
}

///|
test "job request json and id are stable (FR-53)" {
  let request = parse_job_request("{\"input\":\"/tmp/in.ppm\"}")
  let text = request.to_json().stringify()
  inspect(text.contains("\"input\":\"/tmp/in.ppm\""), content="true")
  inspect(job_id(123UL, 0), content="job-123-0")
  inspect(job_id(123UL, 1), content="job-123-1")
  inspect(job_id(124UL, 0) == job_id(123UL, 0), content="false")
}
