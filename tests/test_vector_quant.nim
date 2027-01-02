import std/[unittest, math]
import ../src/vector_quant

suite "Multi-Precision Vector Quantization Tests":
  proc makeTestVec(seed: int): array[EmbDim, float32] =
    var s = uint64(seed + 1) * 0x9E3779B97F4A7C15'u64
    var normSq = 0.0'f64
    for i in 0 ..< EmbDim:
      s = s xor (s shl 13)
      s = s xor (s shr 7)
      s = s xor (s shl 17)
      let v = (float64(s and 0xFFFF'u64) / 32767.5) - 1.0
      result[i] = v.float32
      normSq += v * v
    let inv = 1.0 / sqrt(normSq)
    for i in 0 ..< EmbDim:
      result[i] = (result[i].float64 * inv).float32

  test "Sizes match wire budget":
    check sizeof(Binary768) == 96
    check sizeof(Ternary768) == 192
    check sizeof(Int4Vec768) == 384
    check sizeof(Int8Vec768) == 768

  test "Binary768 identity and opposite":
    let v = makeTestVec(1)
    var neg: array[EmbDim, float32]
    for i in 0 ..< EmbDim: neg[i] = -v[i]
    let b = quantizeBinary768(v)
    let bn = quantizeBinary768(neg)
    check hamming768(b, b) == 0
    check hamming768(b, bn) == EmbDim

  test "Ternary768 symmetry, sparsity and opposite sign":
    let v = makeTestVec(2)
    var neg: array[EmbDim, float32]
    for i in 0 ..< EmbDim: neg[i] = -v[i]
    let t = quantizeTernary768(v, threshold = 0.02'f32)
    let tn = quantizeTernary768(neg, threshold = 0.02'f32)
    # pos and neg planes must be strictly disjoint
    for w in 0 ..< EmbWords:
      check (t.pos[w] and t.neg[w]) == 0'u64
    let selfDot = ternaryDot768(t, t)
    check selfDot > 0
    check ternaryDot768(t, tn) == -selfDot

  test "Int4 and Int8 quantization accuracy and symmetry":
    let a = makeTestVec(10)
    var b = a
    for i in 0 ..< 100: b[i] = -b[i] # slight perturbation
    let c = makeTestVec(99)

    let qa4 = quantizeInt4(a)
    let qb4 = quantizeInt4(b)
    let qc4 = quantizeInt4(c)
    check dotInt4(qa4, qa4) > dotInt4(qa4, qb4)
    check dotInt4(qa4, qb4) > dotInt4(qa4, qc4)

    let qa8 = quantizeInt8(a)
    let qb8 = quantizeInt8(b)
    let qc8 = quantizeInt8(c)
    check dotInt8(qa8, qa8) > dotInt8(qa8, qb8)
    check dotInt8(qa8, qb8) > dotInt8(qa8, qc8)

  test "Two-stage binary filter + INT8 rerank finds exact match first":
    const N = 64
    var bins = newSeq[Binary768](N)
    var i8s = newSeq[Int8Vec768](N)
    var raw = newSeq[array[EmbDim, float32]](N)
    for i in 0 ..< N:
      raw[i] = makeTestVec(i + 100)
      bins[i] = quantizeBinary768(raw[i])
      i8s[i] = quantizeInt8(raw[i])

    let target = 37
    let hits = searchBinaryFilterInt8Rerank(bins, i8s, bins[target], i8s[target], topK = 5, shortlistSize = 16)
    check hits.len == 5
    check hits[0].idx == target
    check hits[0].hamming == 0

  test "INT8 rerank corrects independent per-vector scale":
    var q, a, b: array[EmbDim, float32]
    q[0] = 1.0
    a[0] = 0.6
    a[1] = sqrt(0.32'f32)
    a[2] = a[1]
    b[0] = 0.69
    b[1] = sqrt(1.0'f32 - b[0] * b[0])
    let qi = quantizeInt8(q)
    let ai = quantizeInt8(a)
    let bi = quantizeInt8(b)
    check cosineFloat(q, b) > cosineFloat(q, a)
    check dotInt8(qi, ai) > dotInt8(qi, bi)
    check cosineInt8(qi, bi) > cosineInt8(qi, ai)
    let hits = searchBinaryFilterInt8Rerank(
      @[quantizeBinary768(a), quantizeBinary768(b)], @[ai, bi],
      quantizeBinary768(q), qi, topK = 2, shortlistSize = 2)
    check hits.len == 2
    check hits[0].idx == 1
    check hits[0].similarity > hits[1].similarity
    check hits[0].score == dotInt8(qi, bi)

  test "INT8 cosine zero and signed vectors":
    var z, p, n: Int8Vec768
    p[0] = 127
    n[0] = -127
    check cosineInt8(z, p) == 0.0
    check cosineInt8(p, z) == 0.0
    check abs(cosineInt8(p, p) - 1.0) < 1e-12
    check abs(cosineInt8(p, n) + 1.0) < 1e-12
    let first = makeInt8Hit(p, p, 2, 0)
    let second = makeInt8Hit(p, p, 1, 0)
    check compareSearchHits(first, second) > 0
