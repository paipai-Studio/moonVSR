///|
/// Shared parameter block for every pass. All values are integers on purpose:
/// it keeps the CPU-side packing endianness-exact and avoids float bit games.
///
/// layout: src_w, src_h, dst_w, dst_h, scale_num, scale_den, sharpen_milli,
/// temporal_milli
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
/// Horizontal Lanczos3 pass: (src_w, src_h) -> (dst_w, src_h).
pub fn wgsl_lanczos_h() -> String {
  let body =
    #|
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> src : array<u32>;
    #|@group(0) @binding(2) var<storage, read_write> dst : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  let x = gid.x;
    #|  let y = gid.y;
    #|  if (x >= params.dst_w || y >= params.src_h) {
    #|    return;
    #|  }
    #|  let scale = f32(params.scale_num) / f32(params.scale_den);
    #|  let cx = (f32(x) + 0.5) / scale - 0.5;
    #|  let base = i32(floor(cx));
    #|  var acc = vec3<f32>(0.0);
    #|  var wsum = 0.0;
    #|  for (var i = 0; i < 7; i = i + 1) {
    #|    let tap = base - 3 + i;
    #|    let w = lanczos3(f32(tap) - cx);
    #|    let sx = u32(clamp(tap, 0, i32(params.src_w) - 1));
    #|    acc = acc + unpack(src[y * params.src_w + sx]) * w;
    #|    wsum = wsum + w;
    #|  }
    #|  if (abs(wsum) > 1e-6) {
    #|    acc = acc / wsum;
    #|  }
    #|  dst[y * params.dst_w + x] = pack(acc);
    #|}
    #|
  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}

///|
/// Vertical Lanczos3 pass: (dst_w, src_h) -> (dst_w, dst_h).
pub fn wgsl_lanczos_v() -> String {
  let body =
    #|
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> src : array<u32>;
    #|@group(0) @binding(2) var<storage, read_write> dst : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  let x = gid.x;
    #|  let y = gid.y;
    #|  if (x >= params.dst_w || y >= params.dst_h) {
    #|    return;
    #|  }
    #|  let scale = f32(params.scale_num) / f32(params.scale_den);
    #|  let cy = (f32(y) + 0.5) / scale - 0.5;
    #|  let base = i32(floor(cy));
    #|  var acc = vec3<f32>(0.0);
    #|  var wsum = 0.0;
    #|  for (var i = 0; i < 7; i = i + 1) {
    #|    let tap = base - 3 + i;
    #|    let w = lanczos3(f32(tap) - cy);
    #|    let sy = u32(clamp(tap, 0, i32(params.src_h) - 1));
    #|    acc = acc + unpack(src[sy * params.dst_w + x]) * w;
    #|    wsum = wsum + w;
    #|  }
    #|  if (abs(wsum) > 1e-6) {
    #|    acc = acc / wsum;
    #|  }
    #|  dst[y * params.dst_w + x] = pack(acc);
    #|}
    #|
  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}

///|
/// Final pass: edge-aware unsharp masking followed by temporal accumulation.
/// The previous frame is clamped to the local 3x3 range to suppress ghosting.
pub fn wgsl_finish() -> String {
  let body =
    #|
    #|@group(0) @binding(0) var<uniform> params : Params;
    #|@group(0) @binding(1) var<storage, read> cur : array<u32>;
    #|@group(0) @binding(2) var<storage, read> prev : array<u32>;
    #|@group(0) @binding(3) var<storage, read_write> out : array<u32>;
    #|
    #|@compute @workgroup_size(8, 8)
    #|fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
    #|  let x = gid.x;
    #|  let y = gid.y;
    #|  let w = params.dst_w;
    #|  let h = params.dst_h;
    #|  if (x >= w || y >= h) {
    #|    return;
    #|  }
    #|  let idx = y * w + x;
    #|  let xm = u32(max(i32(x) - 1, 0));
    #|  let xp = u32(min(i32(x) + 1, i32(w) - 1));
    #|  let ym = u32(max(i32(y) - 1, 0));
    #|  let yp = u32(min(i32(y) + 1, i32(h) - 1));
    #|  let l = unpack(cur[y * w + xm]);
    #|  let r = unpack(cur[y * w + xp]);
    #|  let t = unpack(cur[ym * w + x]);
    #|  let b = unpack(cur[yp * w + x]);
    #|  let tl = unpack(cur[ym * w + xm]);
    #|  let tr = unpack(cur[ym * w + xp]);
    #|  let bl = unpack(cur[yp * w + xm]);
    #|  let br = unpack(cur[yp * w + xp]);
    #|  let c = unpack(cur[idx]);
    #|
    #|  let blur = (tl + t * 2.0 + tr + l * 2.0 + c * 4.0 + r * 2.0 + bl + b * 2.0 + br) / 16.0;
    #|  let grad = (abs(l.x - r.x) + abs(l.y - r.y) + abs(l.z - r.z)
    #|            + abs(t.x - b.x) + abs(t.y - b.y) + abs(t.z - b.z)) / 6.0;
    #|  let edge = clamp(grad / 12.0, 0.0, 1.0);
    #|  let sharpen = f32(params.sharpen_milli) / 1000.0;
    #|  let temporal = f32(params.temporal_milli) / 1000.0;
    #|
    #|  var outc = c;
    #|  if (sharpen > 0.0) {
    #|    outc = c + sharpen * edge * (c - blur);
    #|  }
    #|  if (temporal > 0.0) {
    #|    let p = unpack(prev[idx]);
    #|    let mn = min(min(min(l, r), min(t, b)), c);
    #|    let mx = max(max(max(l, r), max(t, b)), c);
    #|    let pc = clamp(p, mn, mx);
    #|    outc = mix(outc, pc, temporal);
    #|  }
    #|  out[idx] = pack(outc);
    #|}
    #|
  WGSL_PARAMS_STRUCT + WGSL_COMMON_FNS + body
}
