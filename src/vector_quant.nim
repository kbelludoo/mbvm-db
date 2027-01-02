## MBVM-DB Multi-Precision Vector Quantization Engine (Pure Nim, --mm:orc)
## Supports 1-bit Binary (96 B), 1.58-bit Ternary bitplanes (192 B),
## INT4 packed (384 B) and INT8 (768 B) for 768D dense semantic vectors.
## Includes 2-stage Binary Filter -> INT8 Rerank search.

import std/[algorithm, bitops, math]

const
  EmbDim* = 768
  EmbWords* = EmbDim div 64   # 12 x uint64 = 96 bytes
  Int4Bytes* = EmbDim div 2   # 384 bytes (2 signed values in [-7, 7] per byte)

type
  Binary768* = array[EmbWords, uint64]

  Ternary768* = object
    pos*: array[EmbWords, uint64]
    neg*: array[EmbWords, uint64]

  Int4Vec768* = array[Int4Bytes, uint8]
  Int8Vec768* = array[EmbDim, int8]

  SearchHit* = object
    idx*: int
    score*: int       ## Raw INT8 dot product (diagnostic, not ranking metric).
    hamming*: int
    similarity*: float64 ## Cosine of the quantized vectors.

proc quantizeBinary768*(v: openArray[float32]): Binary768 =
  ## Sign quantization: bit is 1 when v[i] >= 0, else 0.
  let lim = min(v.len, EmbDim)
  for i in 0 ..< lim:
    if v[i] >= 0.0'f32:
      let w = i shr 6
      let b = i and 63
      result[w] = result[w] or (1'u64 shl b)

proc hamming768*(a, b: Binary768): int {.inline.} =
  var dist = 0
  for i in 0 ..< EmbWords:
    dist += popcount(a[i] xor b[i])
  result = dist

proc quantizeTernary768*(v: openArray[float32], threshold: float32 = 0.02'f32): Ternary768 =
  ## Ternary quantization {-1, 0, +1} into two 1-bit planes (pos, neg).
  let lim = min(v.len, EmbDim)
  for i in 0 ..< lim:
    let val = v[i]
    let w = i shr 6
    let b = i and 63
    let mask = 1'u64 shl b
    if val > threshold:
      result.pos[w] = result.pos[w] or mask
    elif val < -threshold:
      result.neg[w] = result.neg[w] or mask

proc ternaryDot768*(a, b: Ternary768): int {.inline.} =
  ## Exact ternary dot product using 2-bitplane bitwise logic + popcount.
  var matches = 0
  var mismatches = 0
  for i in 0 ..< EmbWords:
    matches += popcount((a.pos[i] and b.pos[i]) or (a.neg[i] and b.neg[i]))
    mismatches += popcount((a.pos[i] and b.neg[i]) or (a.neg[i] and b.pos[i]))
  result = matches - mismatches

proc packInt4(val: int): uint8 {.inline.} =
  let clamped = max(-7, min(7, val))
  uint8(clamped + 8)

proc unpackInt4(nibble: uint8): int {.inline.} =
  int(nibble and 0x0F'u8) - 8

proc quantizeInt4*(v: openArray[float32]): Int4Vec768 =
  ## Symmetric per-vector quantization into signed [-7, 7] packed 2 values/byte.
  let lim = min(v.len, EmbDim)
  var maxAbs = 0.0'f32
  for i in 0 ..< lim:
    let a = abs(v[i])
    if a > maxAbs: maxAbs = a
  let invScale = if maxAbs > 1e-12'f32: 7.0'f32 / maxAbs else: 0.0'f32

  for pair in 0 ..< Int4Bytes:
    let i0 = pair shl 1
    let i1 = i0 + 1
    let q0 = if i0 < lim: int(round(v[i0] * invScale)) else: 0
    let q1 = if i1 < lim: int(round(v[i1] * invScale)) else: 0
    result[pair] = packInt4(q0) or (packInt4(q1) shl 4)

proc dotInt4*(a, b: Int4Vec768): int {.inline.} =
  var sum = 0
  for i in 0 ..< Int4Bytes:
    let a0 = unpackInt4(a[i])
    let a1 = unpackInt4(a[i] shr 4)
    let b0 = unpackInt4(b[i])
    let b1 = unpackInt4(b[i] shr 4)
    sum += a0 * b0 + a1 * b1
  result = sum

proc quantizeInt8*(v: openArray[float32]): Int8Vec768 =
  ## Symmetric per-vector quantization into signed [-127, 127].
  let lim = min(v.len, EmbDim)
  var maxAbs = 0.0'f32
  for i in 0 ..< lim:
    let a = abs(v[i])
    if a > maxAbs: maxAbs = a
  let invScale = if maxAbs > 1e-12'f32: 127.0'f32 / maxAbs else: 0.0'f32

  for i in 0 ..< lim:
    let q = max(-127, min(127, int(round(v[i] * invScale))))
    result[i] = int8(q)

proc dotInt8*(a, b: Int8Vec768): int {.inline.} =
  var sum = 0
  for i in 0 ..< EmbDim:
    sum += int(a[i]) * int(b[i])
  result = sum

proc int8Metrics(a, b: Int8Vec768): tuple[raw: int, similarity: float64] =
  ## Per-vector max-abs quantization changes scale independently. Cosine
  ## cancels these scales; raw dot products cannot rank candidates reliably.
  var dot, na, nb: int
  for i in 0 ..< EmbDim:
    let x = int(a[i])
    let y = int(b[i])
    dot += x * y
    na += x * x
    nb += y * y
  result.raw = dot
  if na > 0 and nb > 0:
    result.similarity = float64(dot) / (sqrt(float64(na)) * sqrt(float64(nb)))

proc cosineInt8*(a, b: Int8Vec768): float64 =
  ## Returns zero for a zero vector, in line with cosineFloat.
  int8Metrics(a, b).similarity

proc makeInt8Hit*(q, candidate: Int8Vec768, idx, hamming: int): SearchHit =
  let metrics = int8Metrics(q, candidate)
  SearchHit(idx: idx, score: metrics.raw, hamming: hamming,
            similarity: metrics.similarity)

proc compareSearchHits*(a, b: SearchHit): int =
  ## Consistent order in both flat and IVF reranking.
  result = cmp(b.similarity, a.similarity)
  if result == 0: result = cmp(a.hamming, b.hamming)
  if result == 0: result = cmp(a.idx, b.idx)

proc cosineFloat*(a, b: openArray[float32]): float64 =
  let lim = min(a.len, b.len)
  var dot = 0.0
  var na = 0.0
  var nb = 0.0
  for i in 0 ..< lim:
    let fa = a[i].float64
    let fb = b[i].float64
    dot += fa * fb
    na += fa * fa
    nb += fb * fb
  let denom = sqrt(na * nb)
  if denom <= 1e-12: return 0.0
  dot / denom

proc searchBinaryFilterInt8Rerank*(
  binCorpus: openArray[Binary768],
  i8Corpus: openArray[Int8Vec768],
  qBin: Binary768,
  qI8: Int8Vec768,
  topK: int,
  shortlistSize: int = 100
): seq[SearchHit] =
  ## Stage 1: scan 96-byte binary filters to pick top `shortlistSize` candidates.
  ## Stage 2: rerank by cosine similarity of the INT8 vectors.
  let n = min(binCorpus.len, i8Corpus.len)
  if n == 0 or topK <= 0:
    return @[]

  let k = min(topK, n)
  let sl = max(k, min(shortlistSize, n))

  var cands = newSeq[tuple[dist: int, idx: int]](n)
  for i in 0 ..< n:
    cands[i] = (hamming768(qBin, binCorpus[i]), i)

  cands.sort(proc(a, b: tuple[dist: int, idx: int]): int =
    result = cmp(a.dist, b.dist)
    if result == 0:
      result = cmp(a.idx, b.idx)
  )

  var ranked = newSeq[SearchHit](sl)
  for i in 0 ..< sl:
    let idx = cands[i].idx
    ranked[i] = makeInt8Hit(qI8, i8Corpus[idx], idx, cands[i].dist)

  ranked.sort(compareSearchHits)

  result = ranked[0 ..< k]
