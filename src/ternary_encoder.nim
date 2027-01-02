## MBVM-DB Shared Ternary Neural Encoder (Pure Nim, --mm:orc)
## Deterministic, multiplication-free projection layer with ternary weights W in {-1, 0, +1}
## stored as 2 bitplanes (pos, neg) over signed hashed token + char-3gram features.
## Shared weights can be persisted directly inside SecTernary of .mbvm8k2 files.

import std/[bitops, math, strutils]
import vector_quant

const
  InputDim* = 256
  InputWords* = InputDim div 64 # 4 x uint64
  TernaryMagic* = ['M', 'B', 'V', 'M', 'T', 'E', 'R', '1']
  TernaryHeaderSize* = 20 # 8 magic + 4 version + 4 inputDim + 4 embDim
  DefaultTernarySeed* = 0x4D42564D_5445524E'u64

type
  TernaryWeightRow* = object
    pos*: array[InputWords, uint64]
    neg*: array[InputWords, uint64]

  TernaryEncoder* = object
    rows*: array[EmbDim, TernaryWeightRow]

proc splitMix64(state: var uint64): uint64 {.inline.} =
  state += 0x9E3779B97F4A7C15'u64
  var z = state
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  z xor (z shr 31)

proc fnv1a(s: string): uint64 {.inline.} =
  var h = 14695981039346656037'u64
  for c in s:
    h = (h xor uint64(byte(c))) * 1099511628211'u64
  h

proc initSharedTernaryEncoder*(seed: uint64 = DefaultTernarySeed): TernaryEncoder =
  ## Builds a deterministic sparse ternary projection matrix (approx 1/3 -1, 1/3 0, 1/3 +1).
  var st = seed
  for o in 0 ..< EmbDim:
    for w in 0 ..< InputWords:
      var posMask = 0'u64
      var negMask = 0'u64
      for b in 0 ..< 64:
        let r = splitMix64(st) mod 3'u64
        let bit = 1'u64 shl b
        if r == 1'u64:
          posMask = posMask or bit
        elif r == 2'u64:
          negMask = negMask or bit
      result.rows[o].pos[w] = posMask
      result.rows[o].neg[w] = negMask

proc extractFeatures*(text: string, features: var array[InputDim, float32]) =
  ## Splits camelCase / snake_case / punctuation into lowercase tokens and char 3-grams,
  ## hashing them with signed Weinberger buckets into InputDim.
  for i in 0 ..< InputDim:
    features[i] = 0.0'f32

  var tokens: seq[string] = @[]
  var cur = ""
  var prevLower = false
  for ch in text:
    if ch.isAlphaNumeric:
      if ch.isUpperAscii and prevLower and cur.len > 0:
        tokens.add(cur)
        cur = ""
      cur.add(ch.toLowerAscii)
      prevLower = ch.isLowerAscii or ch.isDigit
    else:
      if cur.len > 0:
        tokens.add(cur)
        cur = ""
      prevLower = false
  if cur.len > 0:
    tokens.add(cur)

  template addFeat(key: string, weight: float32) =
    let h = fnv1a(key)
    let bucket = int(h and uint64(InputDim - 1))
    let sign = if ((h shr 32) and 1'u64) == 0'u64: 1.0'f32 else: -1.0'f32
    features[bucket] += sign * weight

  for tok in tokens:
    if tok.len == 0: continue
    addFeat("t:" & tok, 2.0'f32)
    if tok.len >= 3:
      for i in 0 .. (tok.len - 3):
        addFeat("g:" & tok[i ..< i + 3], 0.5'f32)
    else:
      addFeat("g:" & tok, 0.5'f32)

  # L2 normalize input features
  var normSq = 0.0'f64
  for i in 0 ..< InputDim:
    let f = features[i].float64
    normSq += f * f
  if normSq > 1e-12:
    let inv = (1.0 / sqrt(normSq)).float32
    for i in 0 ..< InputDim:
      features[i] *= inv

proc projectTernary*(enc: TernaryEncoder, x: array[InputDim, float32], y: var array[EmbDim, float32]) =
  ## Multiplication-free ternary matrix-vector product (adds and subtracts only).
  for o in 0 ..< EmbDim:
    var sum = 0.0'f32
    for w in 0 ..< InputWords:
      let base = w shl 6
      var bits = enc.rows[o].pos[w]
      while bits != 0'u64:
        let b = countTrailingZeroBits(bits)
        sum += x[base + b]
        bits = bits and (bits - 1'u64)
      bits = enc.rows[o].neg[w]
      while bits != 0'u64:
        let b = countTrailingZeroBits(bits)
        sum -= x[base + b]
        bits = bits and (bits - 1'u64)
    y[o] = sum

  var normSq = 0.0'f64
  for o in 0 ..< EmbDim:
    let f = y[o].float64
    normSq += f * f
  if normSq > 1e-12:
    let inv = (1.0 / sqrt(normSq)).float32
    for o in 0 ..< EmbDim:
      y[o] *= inv

proc encodeFloat*(enc: TernaryEncoder, text: string): array[EmbDim, float32] =
  var x: array[InputDim, float32]
  extractFeatures(text, x)
  projectTernary(enc, x, result)

proc encodeAll*(enc: TernaryEncoder, text: string): tuple[bin: Binary768, tern: Ternary768, i8: Int8Vec768] =
  let f = encodeFloat(enc, text)
  result.bin = quantizeBinary768(f)
  result.tern = quantizeTernary768(f)
  result.i8 = quantizeInt8(f)

proc serializeWeights*(enc: TernaryEncoder): seq[byte] =
  let bodySize = sizeof(enc.rows)
  result = newSeq[byte](TernaryHeaderSize + bodySize)
  for i in 0 ..< 8:
    result[i] = byte(TernaryMagic[i])
  let ver = 1'u32
  let idim = InputDim.uint32
  let edim = EmbDim.uint32
  copyMem(addr result[8], unsafeAddr ver, 4)
  copyMem(addr result[12], unsafeAddr idim, 4)
  copyMem(addr result[16], unsafeAddr edim, 4)
  copyMem(addr result[TernaryHeaderSize], unsafeAddr enc.rows[0], bodySize)

proc deserializeWeights*(data: openArray[byte]): TernaryEncoder =
  let expectedSize = TernaryHeaderSize + sizeof(result.rows)
  if data.len != expectedSize:
    raise newException(ValueError, "Tamanho inválido de pesos ternários: " & $data.len)
  for i in 0 ..< 8:
    if data[i] != byte(TernaryMagic[i]):
      raise newException(ValueError, "Magic inválido em SecTernary")
  var ver, idim, edim: uint32
  copyMem(addr ver, unsafeAddr data[8], 4)
  copyMem(addr idim, unsafeAddr data[12], 4)
  copyMem(addr edim, unsafeAddr data[16], 4)
  if ver != 1'u32 or idim != InputDim.uint32 or edim != EmbDim.uint32:
    raise newException(ValueError, "Dimensões/versão incompatíveis em SecTernary")
  copyMem(addr result.rows[0], unsafeAddr data[TernaryHeaderSize], sizeof(result.rows))
