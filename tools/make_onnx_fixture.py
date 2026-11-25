#!/usr/bin/env python3
"""FR-21 fixture generator: builds minimal ONNX models (identity graph,
NCHW float IO) without depending on the `onnx` package. Variants let the
acceptance matrix produce negative cases (bad versions, wrong channels,
static outputs, unsupported ops).

usage: python3 tools/make_onnx_fixture.py <out> [ir_version] [in_c] [static_out] [op]
"""
import sys

def varint(v):
    out = bytearray()
    assert v >= 0
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            out.append(b | 0x80)
        else:
            out.append(b)
            break
    return bytes(out)

def tag(f, wt):
    return varint((f << 3) | wt)

def fv(f, v):
    return tag(f, 0) + varint(v)

def fb(f, payload):
    return tag(f, 2) + varint(len(payload)) + payload

def dim_value(v):
    return fv(1, v)

def dim_param(p):
    return fb(2, p.encode())

def value_info(name, elem, dims):
    # TensorShapeProto.dim is a repeated message: every dim needs its own
    # field-1 LEN wrapper.
    shape = b"".join(fb(1, d) for d in dims)
    tensor_type = fv(1, elem) + fb(2, shape)
    return fb(1, name.encode()) + fb(2, fb(1, tensor_type))

def main():
    out = sys.argv[1]
    ir = int(sys.argv[2]) if len(sys.argv) > 2 else 8
    in_c = int(sys.argv[3]) if len(sys.argv) > 3 else 3
    static_out = sys.argv[4] == "static" if len(sys.argv) > 4 else False
    op = sys.argv[5] if len(sys.argv) > 5 else "Identity"
    elem = 1  # FLOAT
    in_dims = [dim_value(1), dim_value(in_c), dim_param("H"), dim_param("W")]
    out_dims = (
        [dim_value(1), dim_value(in_c), dim_value(4), dim_value(3)]
        if static_out
        else in_dims
    )
    vi_in = value_info("frame", elem, in_dims)
    vi_out = value_info("upscaled", elem, out_dims)
    node = fb(1, b"frame") + fb(2, b"upscaled") + fb(4, op.encode())
    graph = (
        fb(1, node)
        + fb(2, b"identity_vsr_v1")
        + fb(11, vi_in)
        + fb(12, vi_out)
    )
    opset = fb(1, b"ai.onnx") + fv(2, 18)
    model = (
        fv(1, ir)
        + fb(2, b"moonvsr-fixture")
        + fb(3, b"1.0")
        + fv(5, 1)
        + fb(7, graph)
        + fb(8, opset)
    )
    with open(out, "wb") as f:
        f.write(model)
    print(f"written: {out} ({len(model)} bytes)")

if __name__ == "__main__":
    main()
