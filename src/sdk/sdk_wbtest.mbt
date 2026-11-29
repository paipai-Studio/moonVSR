///|
fn sdk_test_dir() -> String {
  "/tmp/moonvsr_sdk_wbtest"
}

///|
fn sdk_write_model(dir : String, scale : Int32) -> String raise {
  let path = dir + "/identity_x\{scale}.json"
  let json =
    "{\"format\":\"moonvsr-sample-model/1\",\"name\":\"identity\",\"scale\":\{scale},\"kernel\":[[0,0,0],[0,1,0],[0,0,0]],\"mix\":0}"
  @fs.write_string_to_file(path, json)
  path
}

///|
fn sdk_make_image(w : Int32, h : Int32) -> @core.Image {
  let img = @core.Image::blank(w, h)
  for y in 0..<h {
    for x in 0..<w {
      img.set_rgb(x, y, (x * 20) % 256, (y * 30) % 256, 90)
    }
  }
  img
}

///|
fn sdk_prepare_dir() -> Unit raise {
  let dir = sdk_test_dir()
  if !@fs.path_exists(dir) {
    @fs.create_dir(dir)
  }
}

///|
test "sdk session loads model and upscales frames (FR-54)" {
  sdk_prepare_dir()
  let model = sdk_write_model(sdk_test_dir(), 2)
  let session = Session::open_fp32(model)
  inspect(session.describe().contains("sample"), content="true")
  inspect(session.describe().contains("fp32"), content="true")
  let img = sdk_make_image(6, 4)
  let out = session.upscale(img)
  inspect(out.width, content="12")
  inspect(out.height, content="8")
  let checked = session.upscale_checked(img, 2)
  inspect(checked.width, content="12")
  let mismatched = try {
    ignore(session.upscale_checked(img, 3))
    false
  } catch {
    msg => "\{msg}".contains("does not match scale")
  }
  inspect(mismatched, content="true")
  session.release()
  // release is idempotent
  let again = try {
    session.release()
    true
  } catch {
    _ => false
  }
  inspect(again, content="true")
  let after = try {
    ignore(session.upscale(img))
    false
  } catch {
    msg => "\{msg}".contains("already released")
  }
  inspect(after, content="true")
}

///|
test "sdk one-shot and file helpers (FR-54)" {
  sdk_prepare_dir()
  let dir = sdk_test_dir()
  let model = sdk_write_model(dir, 2)
  let img = sdk_make_image(6, 4)
  let one = upscale_frame(model, img, @infer.Precision::fp32())
  inspect(one.width, content="12")

  let in_path = dir + "/in.ppm"
  let out_path = dir + "/out.ppm"
  let ppm = @core.encode_ppm(img)
  @fs.write_bytes_to_file(in_path, Bytes::from_array(ppm[:]))
  let written = upscale_ppm(model, in_path, out_path, @infer.Precision::fp32())
  inspect(written.width, content="12")
  inspect(@fs.path_exists(out_path), content="true")
  let reloaded = @core.parse_ppm(@fs.read_file(out_path))
  inspect(reloaded.width, content="12")
  inspect(reloaded.height, content="8")

  let in_dir = dir + "/frames"
  let out_dir = dir + "/frames_out"
  let names = ["f_000.ppm", "f_001.ppm"]
  if !@fs.path_exists(in_dir) {
    @fs.create_dir(in_dir)
  }
  for i in 0..<2 {
    let frame = sdk_make_image(6, 4)
    let bytes = @core.encode_ppm(frame)
    @fs.write_bytes_to_file(in_dir + "/" + names[i], Bytes::from_array(bytes[:]))
  }
  let count = upscale_dir(model, in_dir, out_dir, @infer.Precision::fp32())
  inspect(count, content="2")
  let produced = @core.parse_ppm(@fs.read_file(out_dir + "/" + names[1]))
  inspect(produced.width, content="12")
  inspect(produced.height, content="8")

  let empty_in = dir + "/empty"
  if !@fs.path_exists(empty_in) {
    @fs.create_dir(empty_in)
  }
  let no_frames = try {
    ignore(upscale_dir(model, empty_in, dir + "/empty_out", @infer.Precision::fp32()))
    false
  } catch {
    msg => "\{msg}".contains("no .ppm frames")
  }
  inspect(no_frames, content="true")
}

///|
test "sdk rejects a missing model (FR-54)" {
  let failed = try {
    ignore(Session::open_fp32("/tmp/moonvsr_sdk_wbtest/does_not_exist.json"))
    false
  } catch {
    _ => true
  }
  inspect(failed, content="true")
}