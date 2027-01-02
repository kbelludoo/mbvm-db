import std/[unittest, math]
import ../src/vector_quant
import ../src/ternary_encoder

suite "Shared Ternary Neural Encoder Tests":
  test "Bitplane ternary matmul matches explicit dense {-1,0,+1} matmul":
    let enc = initSharedTernaryEncoder()
    var x: array[InputDim, float32]
    extractFeatures("hammingDistance vector query", x)

    var fastOut: array[EmbDim, float32]
    projectTernary(enc, x, fastOut)

    # Reference dense multiplication with {-1, 0, +1}
    var refOut: array[EmbDim, float32]
    var normSq = 0.0'f64
    for o in 0 ..< EmbDim:
      var acc = 0.0'f32
      for i in 0 ..< InputDim:
        let w = i shr 6
        let b = i and 63
        let mask = 1'u64 shl b
        let coeff =
          if (enc.rows[o].pos[w] and mask) != 0'u64: 1.0'f32
          elif (enc.rows[o].neg[w] and mask) != 0'u64: -1.0'f32
          else: 0.0'f32
        acc += coeff * x[i]
      refOut[o] = acc
      normSq += acc.float64 * acc.float64
    let inv = (1.0 / sqrt(normSq)).float32
    for o in 0 ..< EmbDim:
      refOut[o] *= inv
      check abs(fastOut[o] - refOut[o]) < 1e-5'f32

  test "Semantic similarity orders related symbol names ahead of unrelated ones":
    let enc = initSharedTernaryEncoder()
    let q = enc.encodeFloat("handle auth request")
    let related = enc.encodeFloat("proc HandleRequest(req: AuthRequest)")
    let unrelated = enc.encodeFloat("crc32c checksum byte table")

    let simRel = cosineFloat(q, related)
    let simUnrel = cosineFloat(q, unrelated)
    check simRel > simUnrel

    # Also check camelCase vs snake_case alignment
    let c1 = enc.encodeFloat("traverseReverseBFS")
    let c2 = enc.encodeFloat("traverse_reverse_bfs")
    check cosineFloat(c1, c2) > 0.99

  test "Weight serialization round-trip preserves exact outputs":
    let enc = initSharedTernaryEncoder()
    let raw = serializeWeights(enc)
    let loaded = deserializeWeights(raw)
    let a = enc.encodeAll("validate auth token")
    let b = loaded.encodeAll("validate auth token")
    check a.bin == b.bin
    check a.tern.pos == b.tern.pos
    check a.tern.neg == b.tern.neg
    check a.i8 == b.i8
