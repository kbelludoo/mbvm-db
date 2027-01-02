## MBVM-DB HDC (Hyperdimensional Computing / 8K 1-bit) Vector Engine
## 8,192 bits = 1,024 bytes = 128 x uint64.
## Uses native CPU popcount for sub-microsecond Hamming distance.

import std/bitops

const
  HdcDimension* = 8192
  HdcWords* = HdcDimension div 64 # 128 x 64-bit words = 1,024 bytes

type
  Hypervector* = array[HdcWords, uint64]
  BundleAccumulator* = object
    ## Each signed vote total is in [-count, count].
    counts*: array[HdcDimension, int32]
    count*: int32

proc hammingDistance*(a, b: Hypervector): int {.inline.} =
  var dist = 0
  for i in 0 ..< HdcWords:
    dist += popcount(a[i] xor b[i])
  return dist

proc cosineSimilarityEquivalent*(a, b: Hypervector): float64 {.inline.} =
  let dist = hammingDistance(a, b)
  return 1.0 - (2.0 * dist.float64 / HdcDimension.float64)

proc bindVectors*(a, b: Hypervector): Hypervector {.inline.} =
  ## Associative binding via bitwise XOR (self-inverse).
  for i in 0 ..< HdcWords:
    result[i] = a[i] xor b[i]

proc bindInPlace*(acc: var Hypervector, other: Hypervector) {.inline.} =
  ## In-place associative binding via bitwise XOR.
  for i in 0 ..< HdcWords:
    acc[i] = acc[i] xor other[i]

proc unbindVectors*(a, b: Hypervector): Hypervector {.inline.} =
  ## Unbinding for binary XOR HDC (identical to binding).
  bindVectors(a, b)

proc reset*(acc: var BundleAccumulator) {.inline.} =
  ## Zeroes the accumulator for reuse without heap allocation.
  zeroMem(addr acc.counts[0], sizeof(acc.counts))
  acc.count = 0

proc add*(acc: var BundleAccumulator, v: Hypervector) {.inline.} =
  ## Accumulates bipolar votes (+1 for bit 1, -1 for bit 0).
  ## Reject a full bundle before touching any coordinate, even with checks off.
  if acc.count == high(int32):
    raise newException(ValueError, "HDC bundle exceeds high(int32) vectors")
  for w in 0 ..< HdcWords:
    var word = v[w]
    let base = w shl 6
    for b in 0 ..< 64:
      if (word and 1'u64) != 0'u64:
        inc acc.counts[base + b]
      else:
        dec acc.counts[base + b]
      word = word shr 1
  inc acc.count

proc finalize*(acc: BundleAccumulator): Hypervector {.inline.} =
  ## Majority vote binarization: bit is 1 when count > 0, else 0.
  for w in 0 ..< HdcWords:
    var word = 0'u64
    let base = w shl 6
    for b in 0 ..< 64:
      if acc.counts[base + b] > 0:
        word = word or (1'u64 shl b)
    result[w] = word

proc finalize*(acc: BundleAccumulator, tieBreaker: Hypervector): Hypervector {.inline.} =
  ## Majority vote binarization using tieBreaker bits when count == 0.
  for w in 0 ..< HdcWords:
    var word = 0'u64
    let base = w shl 6
    let tb = tieBreaker[w]
    for b in 0 ..< 64:
      let c = acc.counts[base + b]
      if c > 0 or (c == 0 and ((tb shr b) and 1'u64) != 0'u64):
        word = word or (1'u64 shl b)
    result[w] = word

proc bundle*(vectors: openArray[Hypervector]): Hypervector =
  ## Ties and the empty bundle produce zero bits. For a custom tie breaker
  ## use BundleAccumulator.finalize(tieBreaker).
  if vectors.len > high(int32).int:
    raise newException(ValueError, "HDC bundle exceeds high(int32) vectors")
  var acc: BundleAccumulator
  for i in 0 ..< vectors.len:
    acc.add(vectors[i])
  return acc.finalize()

proc superpose*(acc: var Hypervector, other: Hypervector) {.inline,
    deprecated: "Use bindInPlace (XOR) ou BundleAccumulator/bundle (majority vote)".} =
  bindInPlace(acc, other)
