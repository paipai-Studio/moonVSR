///|
/// FR-23: SHA-256 (FIPS 180-4) implemented on plain MoonBit integer types,
/// used by the model registry for file integrity. Produces the lowercase
/// 64-hex digest of the input bytes.

///|
let sha256_k : Array[UInt32] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU,
  0x59f111f1U, 0x923f82a4U, 0xab1c5ed5U, 0xd807aa98U, 0x12835b01U,
  0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU, 0x9bdc06a7U,
  0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU,
  0x2de92c6fU, 0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U,
  0xa831c66dU, 0xb00327c8U, 0xbf597fc7U, 0xc6e00bf3U, 0xd5a79147U,
  0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
  0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U,
  0xa2bfe8a1U, 0xa81a664bU, 0xc24b8b70U, 0xc76c51a3U, 0xd192e819U,
  0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U, 0x1e376c08U,
  0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU,
  0x682e6ff3U, 0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U,
  0x90befffaU, 0xa4506cebU, 0xbef9a3f7U, 0xc67178f2U,
]

///|
fn sha256_rotr(x : UInt32, n : Int) -> UInt32 {
  (x >> n) | (x << (32 - n))
}

///|
fn sha256_byte(buf : Array[Byte], i : Int) -> UInt32 {
  buf[i].to_int().reinterpret_as_uint()
}

///|
let sha256_hex_table : Array[String] = [
  "0", "1", "2", "3", "4", "5", "6", "7",
  "8", "9", "a", "b", "c", "d", "e", "f",
]

///|
fn sha256_hex_word(v : UInt32) -> String {
  let mut s = ""
  for i in 0..<8 {
    let nibble = ((v >> ((7 - i) * 4)) & 0xFU).reinterpret_as_int()
    s = s + sha256_hex_table[nibble]
  }
  s
}

///|
/// Computes the SHA-256 digest of `data` as lowercase hex.
pub fn sha256_digest(data : Bytes) -> String {
  let len = data.length()
  // message padding: data + 0x80 + zeros + 64-bit big-endian bit length
  let with_len = len + 9
  let padded = ((with_len + 63) / 64) * 64
  let msg : Array[Byte] = Array::make(padded, b'\x00')
  for i in 0..<len {
    msg[i] = data[i]
  }
  msg[len] = b'\x80'
  // MoonBit Int is 32-bit: shift counts wrap modulo 32, so the 64-bit
  // length field must be written through Int64 arithmetic.
  let bits64 = len.to_int64() * 8L
  for i in 0..<8 {
    let shift = 56 - i * 8
    msg[padded - 8 + i] = ((bits64 >> shift) & 0xFFL).to_int().to_byte()
  }
  let mut h0 = 0x6a09e667U
  let mut h1 = 0xbb67ae85U
  let mut h2 = 0x3c6ef372U
  let mut h3 = 0xa54ff53aU
  let mut h4 = 0x510e527fU
  let mut h5 = 0x9b05688cU
  let mut h6 = 0x1f83d9abU
  let mut h7 = 0x5be0cd19U
  let w : Array[UInt32] = Array::make(64, 0U)
  let blocks = padded / 64
  for block in 0..<blocks {
    let base = block * 64
    for t in 0..<16 {
      let i = base + t * 4
      w[t] = (sha256_byte(msg, i) << 24) |
        (sha256_byte(msg, i + 1) << 16) |
        (sha256_byte(msg, i + 2) << 8) |
        sha256_byte(msg, i + 3)
    }
    for t in 16..<64 {
      let s0 = sha256_rotr(w[t - 15], 7) ^ sha256_rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)
      let s1 = sha256_rotr(w[t - 2], 17) ^ sha256_rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)
      w[t] = w[t - 16] + s0 + w[t - 7] + s1
    }
    let mut a = h0
    let mut b = h1
    let mut c = h2
    let mut d = h3
    let mut e = h4
    let mut f = h5
    let mut g = h6
    let mut hh = h7
    for t in 0..<64 {
      let s1 = sha256_rotr(e, 6) ^ sha256_rotr(e, 11) ^ sha256_rotr(e, 25)
      let ch = (e & f) ^ ((e ^ 0xFFFFFFFFU) & g)
      let temp1 = hh + s1 + ch + sha256_k[t] + w[t]
      let s0 = sha256_rotr(a, 2) ^ sha256_rotr(a, 13) ^ sha256_rotr(a, 22)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let temp2 = s0 + maj
      hh = g
      g = f
      f = e
      e = d + temp1
      d = c
      c = b
      b = a
      a = temp1 + temp2
    }
    h0 = h0 + a
    h1 = h1 + b
    h2 = h2 + c
    h3 = h3 + d
    h4 = h4 + e
    h5 = h5 + f
    h6 = h6 + g
    h7 = h7 + hh
  }
  sha256_hex_word(h0) +
  sha256_hex_word(h1) +
  sha256_hex_word(h2) +
  sha256_hex_word(h3) +
  sha256_hex_word(h4) +
  sha256_hex_word(h5) +
  sha256_hex_word(h6) +
  sha256_hex_word(h7)
}

///|
/// True when `hex` is a 64-character lowercase sha256 digest string.
pub fn is_sha256_hex(hex : String) -> Bool {
  if hex.length() != 64 {
    return false
  }
  let mut ok = true
  for i in 0..<64 {
    let c = hex.unsafe_get(i)
    let is_digit = c >= '0' && c <= '9'
    let is_lower = c >= 'a' && c <= 'f'
    if !(is_digit || is_lower) {
      ok = false
    }
  }
  ok
}
