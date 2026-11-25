///|
/// Minimal protobuf wire-format reader, sufficient for the ONNX ModelProto
/// subset this loader consumes. Supported wire types: 0 varint, 1 fixed64,
/// 2 length-delimited, 5 fixed32; deprecated groups (3/4) are rejected.
/// A sub-reader shares the parent bytes but cannot read past its message.
pub struct PbReader {
  data : Bytes
  mut pos : Int
  limit : Int
}

///|
pub const PB_WT_VARINT : Int32 = 0

///|
pub const PB_WT_FIXED64 : Int32 = 1

///|
pub const PB_WT_LEN : Int32 = 2

///|
pub const PB_WT_FIXED32 : Int32 = 5

///|
pub fn PbReader::make(data : Bytes) -> PbReader {
  { data, pos: 0, limit: data.length() }
}

///|
fn PbReader::fail(self : PbReader, what : String) -> Failure {
  Failure::Failure("invalid ONNX protobuf: \{what} (byte \{self.pos})")
}

///|
pub fn PbReader::at_end(self : PbReader) -> Bool {
  self.pos >= self.limit
}

///|
fn PbReader::read_byte(self : PbReader) -> Int32 raise {
  if self.pos >= self.limit {
    raise self.fail("unexpected end of input")
  }
  let b = self.data[self.pos].to_int()
  self.pos = self.pos + 1
  b
}

///|
pub fn PbReader::read_varint(self : PbReader) -> Int64 raise {
  let mut result : Int64 = 0L
  let mut shift = 0
  let mut complete = false
  while !complete {
    let b = self.read_byte()
    result = result | ((b & 0x7F).to_int64() << shift)
    if (b & 0x80) == 0 {
      complete = true
    } else {
      shift = shift + 7
      if shift >= 64 {
        raise self.fail("varint too long")
      }
    }
  }
  result
}

///|
/// Reads a field key as (field_number, wire_type).
pub fn PbReader::read_field_key(self : PbReader) -> (Int32, Int32) raise {
  let key = self.read_varint()
  let field = (key >> 3).to_int()
  let wt = (key & 7L).to_int()
  if field <= 0 {
    raise self.fail("invalid field number \{field}")
  }
  (field, wt)
}

///|
/// Consumes a length-delimited payload as a bounded sub-reader.
pub fn PbReader::read_sub(self : PbReader) -> PbReader raise {
  let len = self.read_varint()
  if len < 0L {
    raise self.fail("negative payload length")
  }
  let n = len.to_int()
  let end = self.pos + n
  if end > self.limit {
    raise self.fail("payload length \{n} exceeds input")
  }
  let sub = { data: self.data, pos: self.pos, limit: end }
  self.pos = end
  sub
}

///|
/// Consumes a length-delimited payload as raw bytes.
pub fn PbReader::read_bytes(self : PbReader) -> BytesView raise {
  let len = self.read_varint()
  if len < 0L {
    raise self.fail("negative payload length")
  }
  let n = len.to_int()
  let end = self.pos + n
  if end > self.limit {
    raise self.fail("payload length \{n} exceeds input")
  }
  let start = self.pos
  self.pos = end
  self.data[start:end]
}

///|
pub fn PbReader::read_string(self : PbReader) -> String raise {
  @utf8.decode_lossy(self.read_bytes())
}

///|
/// Reads a little-endian fixed64 (wire type 1).
pub fn PbReader::read_fixed64(self : PbReader) -> Int64 raise {
  let mut result : Int64 = 0L
  for i in 0..<8 {
    result = result | ((self.read_byte() & 0xFF).to_int64() << (i * 8))
  }
  result
}

///|
pub fn PbReader::skip_field(self : PbReader, wt : Int32) -> Unit raise {
  if wt == PB_WT_VARINT {
    ignore(self.read_varint())
  } else if wt == PB_WT_FIXED64 {
    ignore(self.read_fixed64())
  } else if wt == PB_WT_LEN {
    ignore(self.read_bytes())
  } else if wt == PB_WT_FIXED32 {
    let end = self.pos + 4
    if end > self.limit {
      raise self.fail("fixed32 exceeds input")
    }
    self.pos = end
  } else {
    raise self.fail("unsupported wire type \{wt}")
  }
}

///|
/// Simple deterministic protobuf writer, used by tests to assemble small
/// ONNX messages without a schema compiler.
pub struct PbWriter {
  mut buf : Bytes
}

///|
pub fn PbWriter::make() -> PbWriter {
  { buf: Bytes::make(0, b'\x00') }
}

///|
fn pb_varint_bytes(v : Int64) -> Bytes {
  let arr : Array[Byte] = []
  let mut value = v
  let mut more = true
  while more {
    let b = (value & 0x7FL).to_int()
    // Arithmetic shift + mask: mimics a logical shift so negative values
    // (e.g. a crafted negative model_version) encode as the 10-byte form.
    value = (value >> 7) & 0x01FFFFFFFFFFFFFFFL
    if value != 0L {
      arr.push((b | 0x80).to_byte())
    } else {
      arr.push(b.to_byte())
      more = false
    }
  }
  Bytes::from_array(arr)
}

///|
fn pb_length_prefix(n : Int) -> Bytes {
  pb_varint_bytes(n.to_int64())
}

///|
fn pb_concat(parts : Array[Bytes]) -> Bytes {
  let arr : Array[Byte] = []
  for p in parts {
    for i in 0..<p.length() {
      arr.push(p[i])
    }
  }
  Bytes::from_array(arr)
}

///|
pub fn PbWriter::write_varint_field(
  self : PbWriter,
  field : Int32,
  v : Int64,
) -> Unit {
  let key = pb_varint_bytes(((field << 3) | PB_WT_VARINT).to_int64())
  self.buf = pb_concat([self.buf, key, pb_varint_bytes(v)])
}

///|
pub fn PbWriter::write_bytes_field(
  self : PbWriter,
  field : Int32,
  payload : Bytes,
) -> Unit {
  let key = pb_varint_bytes(((field << 3) | PB_WT_LEN).to_int64())
  let arr : Array[Byte] = []
  for i in 0..<payload.length() {
    arr.push(payload[i])
  }
  let copy = Bytes::from_array(arr)
  self.buf = pb_concat([self.buf, key, pb_length_prefix(payload.length()), copy])
}

///|
pub fn PbWriter::write_string_field(
  self : PbWriter,
  field : Int32,
  s : String,
) -> Unit {
  let arr : Array[Byte] = []
  for i in 0..<s.length() {
    arr.push((s.unsafe_get(i).to_int() & 0xFF).to_byte())
  }
  self.write_bytes_field(field, Bytes::from_array(arr))
}

///|
pub fn PbWriter::finish(self : PbWriter) -> Bytes {
  self.buf
}
