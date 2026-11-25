///|
/// Shared parameter block for every pass. All values are integers on purpose:
/// it keeps the CPU-side packing endianness-exact and avoids float bit games.
///
/// layout: src_w, src_h, dst_w, dst_h, scale_num, scale_den, sharpen_milli,
/// temporal_milli, hist_count, w0..w5 (temporal window weights, milli),
/// then the FR-12 tile region:
///   reg_x/reg_y/reg_w/reg_h : output region of this pass in full-frame
///                             coordinates (dispatch size = reg_w x reg_h)
///   in_off_x/in_off_y       : full-frame origin of the pass input buffer
///                             (finish: cur; V: mid rows; H: unused)
///   in_w/in_h               : input buffer size (finish: cur; V: mid; H: unused)
///   reserved0               : zero padding to 96 bytes (24 x u32)
///
/// The no-tile path is the degenerate region (0, 0, dst_w, frame rows), so
/// both paths run the exact same shader with the same sampling coordinates.
pub const WGSL_PARAMS_STRUCT : String =
  #|struct Params {
  #|  src_w : u32,
  #|  src_h : u32,
  #|  dst_w : u32,
  #|  dst_h : u32,
  #|  scale_num : u32,
  #|  scale_den : u32,
  #|  sharpen_milli : u32,
  #|  temporal_milli : u32,
  #|  hist_count : u32,
  #|  w0 : u32,
  #|  w1 : u32,
  #|  w2 : u32,
  #|  w3 : u32,
  #|  w4 : u32,
  #|  w5 : u32,
  #|  reg_x : u32,
  #|  reg_y : u32,
  #|  reg_w : u32,
  #|  reg_h : u32,
  #|  in_off_x : u32,
  #|  in_off_y : u32,
  #|  in_w : u32,
  #|  in_h : u32,
  #|  reserved0 : u32,
  #|};
  #|

///|
pub const WGSL_COMMON_FNS : String =
  #|fn unpack(c : u32) -> vec3<f32> {
  #|  return vec3<f32>(
  #|    f32(c & 0xFFu),
  #|    f32((c >> 8u) & 0xFFu),
  #|    f32((c >> 16u) & 0xFFu),
  #|  );
  #|}
  #|
  #|fn pack(v : vec3<f32>) -> u32 {
  #|  let r = u32(clamp(v.x + 0.5, 0.0, 255.0));
  #|  let g = u32(clamp(v.y + 0.5, 0.0, 255.0));
  #|  let b = u32(clamp(v.z + 0.5, 0.0, 255.0));
  #|  return r | (g << 8u) | (b << 16u) | 0xFF000000u;
  #|}
  #|
  #|fn sinc(x : f32) -> f32 {
  #|  if (abs(x) < 1e-6) {
  #|    return 1.0;
  #|  }
  #|  let px = 3.141592653589793 * x;
  #|  return sin(px) / px;
  #|}
  #|
  #|fn lanczos3(d : f32) -> f32 {
  #|  if (abs(d) >= 3.0) {
  #|    return 0.0;
  #|  }
  #|  return sinc(d) * sinc(d / 3.0);
  #|}
  #|

///|
/// Horizontal Lanczos3 pass. Input: full-frame source. Output region: columns
/// [reg_x, reg_x+reg_w) of the resampled intermediate, rows [reg_y, reg_y+reg_h)
/// (source rows, no vertical halo needed - rows are independent).
pub fn wgsl_lanczos_h() -> String {
  let body =
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> src : array<u32>;
    #|@group(0) @binding(2) var<storage, read_write> dst : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  if (gid.x >= params.reg_w || gid.y >= params.reg_h) {
    #|    return;
    #|  }
    #|  let x = params.reg_x + gid.x;
    #|  let y = params.reg_y + gid.y;
    #|  let w = params.src_w;
    #|  let scale = f32(params.scale_num) / f32(params.scale_den);
    #|  let cx = (f32(x) + 0.5) / scale - 0.5;
    #|  let base = i32(floor(cx));
    #|  var acc = vec3<f32>(0.0, 0.0, 0.0);
    #|  var wsum = 0.0;
    #|  for (var i = 0; i < 7; i = i + 1) {
    #|    let tap = base - 3 + i;
    #|    let weight = lanczos3(f32(tap) - cx);
    #|    let sx = u32(min(max(tap, 0), i32(w) - 1));
    #|    let s = unpack(src[u32(y) * w + sx]);
    #|    acc = acc + s * weight;
    #|    wsum = wsum + weight;
    #|  }
    #|  if (abs(wsum) > 1e-6) {
    #|    acc = acc / wsum;
    #|  }
    #|  dst[(y - params.reg_y) * params.reg_w + (x - params.reg_x)] = pack(acc);
    #|}
    #|

  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}

///|
/// Vertical Lanczos3 pass. Input: mid buffer holding rows
/// [in_off_y, in_off_y+in_h) of the intermediate (full-frame columns
/// [reg_x, reg_x+reg_w)). Output region: rows [reg_y, reg_y+reg_h) of the
/// upscaled frame. Row taps clamp to the mid buffer extent, which carries a
/// +/-3 halo so the clamped sampling matches the full-frame path exactly.
pub fn wgsl_lanczos_v() -> String {
  let body =
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> src : array<u32>;
    #|@group(0) @binding(2) var<storage, read_write> dst : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  if (gid.x >= params.reg_w || gid.y >= params.reg_h) {
    #|    return;
    #|  }
    #|  let x = params.reg_x + gid.x;
    #|  let y = params.reg_y + gid.y;
    #|  let scale = f32(params.scale_num) / f32(params.scale_den);
    #|  let cy = (f32(y) + 0.5) / scale - 0.5;
    #|  let base = i32(floor(cy));
    #|  let lo = i32(params.in_off_y);
    #|  let hi = lo + i32(params.in_h) - 1;
    #|  var acc = vec3<f32>(0.0, 0.0, 0.0);
    #|  var wsum = 0.0;
    #|  for (var i = 0; i < 7; i = i + 1) {
    #|    let tap = base - 3 + i;
    #|    let weight = lanczos3(f32(tap) - cy);
    #|    let sy = u32(min(max(tap, lo), hi) - lo);
    #|    let s = unpack(src[sy * params.reg_w + (x - params.reg_x)]);
    #|    acc = acc + s * weight;
    #|    wsum = wsum + weight;
    #|  }
    #|  if (abs(wsum) > 1e-6) {
    #|    acc = acc / wsum;
    #|  }
    #|  dst[(y - params.reg_y) * params.reg_w + (x - params.reg_x)] = pack(acc);
    #|}
    #|

  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}

///|
/// Bilinear upscale for the ROI complement (FR-14): pixels outside the
/// region of interest keep their un-enhanced content, smoothly resampled so
/// the transition to the Lanczos/sharpened ROI stays natural (no blocky
/// seam). Uses the same Params layout and bind layout as the H/V passes
/// (uniform + src + dst); sampling stays in full-frame coordinates.
pub fn wgsl_bilinear() -> String {
  let body =
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> src : array<u32>;
    #|@group(0) @binding(2) var<storage, read_write> dst : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  if (gid.x >= params.reg_w || gid.y >= params.reg_h) {
    #|    return;
    #|  }
    #|  let x = params.reg_x + gid.x;
    #|  let y = params.reg_y + gid.y;
    #|  let w = params.src_w;
    #|  let h = params.src_h;
    #|  let scale = f32(params.scale_num) / f32(params.scale_den);
    #|  let cx = (f32(x) + 0.5) / scale - 0.5;
    #|  let cy = (f32(y) + 0.5) / scale - 0.5;
    #|  let x0 = i32(floor(cx));
    #|  let y0 = i32(floor(cy));
    #|  let fx = cx - f32(x0);
    #|  let fy = cy - f32(y0);
    #|  let x0c = u32(min(max(x0, 0), i32(w) - 1));
    #|  let x1c = u32(min(max(x0 + 1, 0), i32(w) - 1));
    #|  let y0c = u32(min(max(y0, 0), i32(h) - 1));
    #|  let y1c = u32(min(max(y0 + 1, 0), i32(h) - 1));
    #|  let p00 = unpack(src[y0c * w + x0c]);
    #|  let p10 = unpack(src[y0c * w + x1c]);
    #|  let p01 = unpack(src[y1c * w + x0c]);
    #|  let p11 = unpack(src[y1c * w + x1c]);
  #|  let v = p00 * ((1.0 - fx) * (1.0 - fy))
  #|         + p10 * (fx * (1.0 - fy))
  #|         + p01 * ((1.0 - fx) * fy)
  #|         + p11 * (fx * fy);
  #|  dst[u32(y) * params.dst_w + x] = pack(v);
  #|}
    #|

  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}

///|
/// Final pass: edge-aware unsharp masking followed by temporal accumulation
/// over a configurable causal window (1/3/5/7 frames). Works on the output
/// region [reg_x, reg_x+reg_w) x [reg_y, reg_y+reg_h); the cur buffer holds
/// the same area plus a 1px halo (origin in_off_x/in_off_y, size in_w/in_h),
/// so the 3x3 clamped sampling matches the full-frame path exactly. History
/// and out buffers are full-frame (indexed by dst_w).
pub fn wgsl_finish() -> String {
  let mut hist_body = ""
  for i in 0..<6 {
    hist_body = hist_body +
      "    if (params.hist_count > \{i}u && params.w\{i} > 0u) {\n" +
      "      let p\{i} = unpack(hist\{i}[idx]);\n" +
      "      let pc\{i} = clamp(p\{i}, mn, mx);\n" +
      "      acc = acc + pc\{i} * (f32(params.w\{i}) / 1000.0);\n" +
      "      wsum = wsum + f32(params.w\{i}) / 1000.0;\n" +
      "    }\n"
  }
  let body_head =
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> cur : array<u32>;
    #|@group(0) @binding(2) var<storage, read> hist0 : array<u32>;
    #|@group(0) @binding(3) var<storage, read> hist1 : array<u32>;
    #|@group(0) @binding(4) var<storage, read> hist2 : array<u32>;
    #|@group(0) @binding(5) var<storage, read> hist3 : array<u32>;
    #|@group(0) @binding(6) var<storage, read> hist4 : array<u32>;
    #|@group(0) @binding(7) var<storage, read> hist5 : array<u32>;
    #|@group(0) @binding(8) var<storage, read_write> out : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  if (gid.x >= params.reg_w || gid.y >= params.reg_h) {
    #|    return;
    #|  }
    #|  let x = params.reg_x + gid.x;
    #|  let y = params.reg_y + gid.y;
    #|  let w = params.dst_w;
    #|  let idx = y * w + x;
    #|  let cw = i32(params.in_w);
    #|  let ch = i32(params.in_h);
    #|  let lx = i32(x) - i32(params.in_off_x);
    #|  let ly = i32(y) - i32(params.in_off_y);
    #|  let xm = u32(min(max(lx - 1, 0), cw - 1));
    #|  let xp = u32(min(max(lx + 1, 0), cw - 1));
    #|  let ym = u32(min(max(ly - 1, 0), ch - 1));
    #|  let yp = u32(min(max(ly + 1, 0), ch - 1));
    #|  let xc = u32(lx);
    #|  let yc = u32(ly);
    #|  let l = unpack(cur[yc * params.in_w + xm]);
    #|  let r = unpack(cur[yc * params.in_w + xp]);
    #|  let t = unpack(cur[ym * params.in_w + xc]);
    #|  let b = unpack(cur[yp * params.in_w + xc]);
    #|  let tl = unpack(cur[ym * params.in_w + xm]);
    #|  let tr = unpack(cur[ym * params.in_w + xp]);
    #|  let bl = unpack(cur[yp * params.in_w + xm]);
    #|  let br = unpack(cur[yp * params.in_w + xp]);
    #|  let c = unpack(cur[yc * params.in_w + xc]);
    #|
    #|  let blur = (tl + t * 2.0 + tr + l * 2.0 + c * 4.0 + r * 2.0 + bl + b * 2.0 + br) / 16.0;
    #|  let grad = (abs(l.x - r.x) + abs(l.y - r.y) + abs(l.z - r.z)
    #|            + abs(t.x - b.x) + abs(t.y - b.y) + abs(t.z - b.z)) / 6.0;
    #|  let edge = clamp(grad / 12.0, 0.0, 1.0);
    #|  let sharpen = f32(params.sharpen_milli) / 1000.0;
    #|
    #|  var outc = c;
    #|  if (sharpen > 0.0) {
    #|    outc = c + sharpen * edge * (c - blur);
    #|  }
    #|  if (params.hist_count > 0u) {
    #|    let mn = min(min(min(l, r), min(t, b)), c);
    #|    let mx = max(max(max(l, r), max(t, b)), c);
    #|    var acc = vec3<f32>(0.0, 0.0, 0.0);
    #|    var wsum = 0.0;
    #|
  let body_tail =
    #|    outc = outc * (1.0 - wsum) + acc;
    #|  }
    #|  out[idx] = pack(outc);
    #|}
    #|

  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body_head + hist_body + body_tail
}
