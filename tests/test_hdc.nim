import std/unittest
import ../src/hdc

suite "HDC 8K Engine Tests":
  test "Deterministic zero vector identity":
    var a: Hypervector
    var b: Hypervector
    check hammingDistance(a, b) == 0
    check cosineSimilarityEquivalent(a, b) == 1.0

  test "Hamming distance calculation":
    var a: Hypervector
    var b: Hypervector

    # Flip 1 bit in word 0
    a[0] = 0b01
    b[0] = 0b10
    # Distance in word 0 is 2, rest is 0
    check hammingDistance(a, b) == 2

  test "Cosine similarity equivalent":
    var a: Hypervector
    var b: Hypervector

    check cosineSimilarityEquivalent(a, a) == 1.0

    # Flip exactly 4096 bits (orthogonal in 8K)
    for i in 0 ..< 64:
      b[i] = high(uint64)
    for i in 64 ..< 128:
      b[i] = 0

    check hammingDistance(a, b) == 4096
    # 1.0 - (2.0 * 4096 / 8192) == 0.0
    check cosineSimilarityEquivalent(a, b) == 0.0

  test "Bind and unbind XOR operations":
    var a: Hypervector
    var b: Hypervector
    a[0] = 0xAA'u64
    b[0] = 0x55'u64
    a[127] = 0xF0F0F0F0_0F0F0F0F'u64
    b[127] = 0x0FF00FF0_F00FF00F'u64

    let bound = bindVectors(a, b)
    check bound[0] == 0xFF'u64
    check unbindVectors(bound, b) == a

    var acc = a
    bindInPlace(acc, b)
    check acc[0] == 0xFF'u64
    check acc == bound

  test "Bundle preserves identical bits (unlike XOR)":
    var v: Hypervector
    for i in 0 ..< HdcWords:
      v[i] = 0xAAAAAAAAAAAAAAAA'u64

    let bundled = bundle([v, v])
    check bundled == v

  test "Bundle majority vote 2 vs 1":
    var a: Hypervector
    var b: Hypervector
    for i in 0 ..< HdcWords:
      a[i] = 0x0F0F0F0F_0F0F0F0F'u64
      b[i] = 0xF0F0F0F0_F0F0F0F0'u64

    check bundle([a, a, b]) == a
    check bundle([b, b, a]) == b

  test "BundleAccumulator tie-breaker and reset":
    var a: Hypervector
    var b: Hypervector
    var tb: Hypervector
    a[0] = 0b1010'u64
    b[0] = 0b0101'u64
    tb[0] = 0b1100'u64

    var acc: BundleAccumulator
    acc.add(a)
    acc.add(b)
    check acc.count == 2
    check acc.counts[0] == 0'i16
    check acc.counts[1] == 0'i16
    check acc.finalize()[0] == 0'u64
    check acc.finalize(tb)[0] == tb[0]

    acc.reset()
    check acc.count == 0
    check acc.counts[0] == 0'i16
    acc.add(a)
    check acc.count == 1
    check acc.finalize()[0] == a[0]

  test "Bipolar votes cross both int16 limits and reset":
    var acc: BundleAccumulator
    var v: Hypervector
    for w in 0 ..< HdcWords:
      v[w] = 0xAAAAAAAAAAAAAAAA'u64
    for _ in 0 ..< 32_769:
      acc.add(v)
    check acc.count == 32_769
    check acc.counts[0] == -32_769
    check acc.counts[HdcDimension - 1] == 32_769
    check acc.finalize() == v
    acc.reset()
    check acc.count == 0
    check acc.counts[HdcDimension - 1] == 0
    check acc.finalize() == default(Hypervector)

  test "Full accumulator refuses another vote without partial writes":
    var acc: BundleAccumulator
    # Simulate an equal split followed by one vote for the last bit.
    acc.count = high(int32) - 1
    var v: Hypervector
    v[HdcWords - 1] = 1'u64 shl 63
    acc.add(v)
    check acc.count == high(int32)
    check acc.finalize() == v
    let before = acc
    expect ValueError:
      acc.add(v)
    check acc == before

  test "Tie breaker changes only tied bits across word boundaries":
    var a, b, tb: Hypervector
    a[0] = 1'u64 shl 63
    b[0] = a[0]
    a[1] = 1
    tb[1] = 3
    var acc: BundleAccumulator
    acc.add(a)
    acc.add(b)
    check acc.finalize() == b
    check acc.finalize(tb) == a
    check bundle([]) == default(Hypervector)
