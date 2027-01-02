import std/[os, strutils, times, monotimes, bitops]

# ==========================================
# 1. HDC 8K HYPERVECTOR BENCHMARK
# ==========================================

const HdcWords = 128
type Hypervector = array[HdcWords, uint64]

proc hammingDistance(a, b: Hypervector): int {.inline.} =
  var dist = 0
  for i in 0 ..< HdcWords:
    dist += countSetBits(a[i] xor b[i])
  return dist

proc runHdcBenchmark() =
  echo "=== [1. BENCHMARK HDC 8K HAMMING DISTANCE (NIM)] ==="
  var v1, v2: Hypervector
  for i in 0 ..< HdcWords:
    v1[i] = 0xAAAAAAAAAAAAAAAA'u64
    v2[i] = 0x5555555555555555'u64

  const HdcIters = 1_000_000
  let t0 = getMonoTime()
  var totalDist: uint64 = 0
  for i in 0 ..< HdcIters:
    v1[i and 127] = v1[i and 127] xor 1'u64
    totalDist += uint64(hammingDistance(v1, v2))
  let t1 = getMonoTime()
  let elapsedNs = (t1 - t0).inNanoseconds
  let perOp = elapsedNs.float64 / HdcIters.float64

  echo "  • Iterações: ", HdcIters
  echo "  • Checksum total: ", totalDist
  echo "  • Tempo total: ", (t1 - t0).inMilliseconds, " ms"
  echo "  • Latência por comparação HDC: ", perOp.formatFloat(ffDecimal, 2), " ns/op"
  echo "  • Throughput: ", (1_000_000_000.0 / elapsedNs.float64 * HdcIters.float64 / 1_000_000.0).formatFloat(ffDecimal, 2), " M op/s\n"

# ==========================================
# 2. CSR GRAPH vs ADJACENCY LIST BENCHMARK
# ==========================================

type
  GraphEdge = object
    target: int32
    rel: uint8

  GraphVisit = object
    node: int32
    depth: uint8

  MathCSR = object
    rowOffsets: seq[int32]
    colIndices: seq[int32]
    relTypes: seq[uint8]
    nodes: int
    edges: int

  Fixture = object
    csr: MathCSR
    adj: seq[seq[GraphEdge]]
    nodes: int
    edges: int

proc newFixture(nodes, degree: int): Fixture =
  let edges = nodes * degree
  result.nodes = nodes
  result.edges = edges
  result.csr.nodes = nodes
  result.csr.edges = edges
  result.csr.rowOffsets = newSeq[int32](nodes + 1)
  result.csr.colIndices = newSeq[int32](edges)
  result.csr.relTypes = newSeq[uint8](edges)
  result.adj = newSeq[seq[GraphEdge]](nodes)

  for i in 0 ..< nodes:
    result.csr.rowOffsets[i] = int32(i * degree)
    result.adj[i] = newSeq[GraphEdge](degree)
    for j in 0 ..< degree:
      let at = i * degree + j
      let tgt = int32((i * 131 + j * 977 + (i shr 2)) mod nodes)
      let rel = uint8((j mod 3) + 1)
      let e = GraphEdge(target: tgt, rel: rel)
      result.adj[i][j] = e
      result.csr.colIndices[at] = tgt
      result.csr.relTypes[at] = rel
  result.csr.rowOffsets[nodes] = int32(edges)

proc walkCSR(g: MathCSR, root: int32, stamp: uint32, seen: var seq[uint32], queue: var seq[GraphVisit]): uint64 {.inline.} =
  queue.setLen(0)
  queue.add(GraphVisit(node: root, depth: 0))
  seen[root] = stamp
  var sum: uint64 = 0
  var head = 0
  while head < queue.len:
    let curr = queue[head]
    inc head
    if curr.depth >= 2:
      continue
    let startIdx = g.rowOffsets[curr.node]
    let endIdx = g.rowOffsets[curr.node + 1]
    for e in startIdx ..< endIdx:
      let target = g.colIndices[e]
      let rel = g.relTypes[e]
      sum += uint64(target) * 7 + uint64(rel)
      if seen[target] != stamp:
        seen[target] = stamp
        queue.add(GraphVisit(node: target, depth: curr.depth + 1))
  return sum

proc walkAdj(adj: seq[seq[GraphEdge]], root: int32, stamp: uint32, seen: var seq[uint32], queue: var seq[GraphVisit]): uint64 {.inline.} =
  queue.setLen(0)
  queue.add(GraphVisit(node: root, depth: 0))
  seen[root] = stamp
  var sum: uint64 = 0
  var head = 0
  while head < queue.len:
    let curr = queue[head]
    inc head
    if curr.depth >= 2:
      continue
    for edge in adj[curr.node]:
      let target = edge.target
      let rel = edge.rel
      sum += uint64(target) * 7 + uint64(rel)
      if seen[target] != stamp:
        seen[target] = stamp
        queue.add(GraphVisit(node: target, depth: curr.depth + 1))
  return sum

proc runGraphBenchmark() =
  echo "=== [2. BENCHMARK DE TRAVESSIA DE GRAFO: CSR vs LISTA DE ADJACÊNCIA (NIM)] ==="
  for (nodes, degree) in [(10_000, 10), (50_000, 20)]:
    let f = newFixture(nodes, degree)
    var roots = newSeq[int32](1024)
    for i in 0 ..< 1024:
      roots[i] = int32((i * 7919) mod nodes)

    var seen = newSeq[uint32](nodes)
    var queue = newSeqOfCap[GraphVisit](nodes)

    const iters = 100_000

    # 1. CSR Raw Arrays
    let t0 = getMonoTime()
    var sumCSR: uint64 = 0
    for i in 0 ..< iters:
      sumCSR += walkCSR(f.csr, roots[i and 1023], uint32(i + 1), seen, queue)
    let t1 = getMonoTime()
    let elapsedCsrNs = (t1 - t0).inNanoseconds
    let csrPerOp = elapsedCsrNs.float64 / iters.float64

    # 2. Lista de Adjacência
    let t2 = getMonoTime()
    var sumAdj: uint64 = 0
    for i in 0 ..< iters:
      sumAdj += walkAdj(f.adj, roots[i and 1023], uint32(i + 1), seen, queue)
    let t3 = getMonoTime()
    let elapsedAdjNs = (t3 - t2).inNanoseconds
    let adjPerOp = elapsedAdjNs.float64 / iters.float64

    echo "\nConfiguração: nós=", nodes, ", arestas=", nodes * degree
    echo "  • CSR Raw Arrays:   ", csrPerOp.formatFloat(ffDecimal, 2), " ns/op (checksum=", sumCSR, ")"
    echo "  • Lista Adjacência: ", adjPerOp.formatFloat(ffDecimal, 2), " ns/op (checksum=", sumAdj, ")"
    if sumCSR != sumAdj:
      echo "  ⚠️ DIVERGÊNCIA: ", sumCSR, " != ", sumAdj
    else:
      echo "  ✓ Paridade de soma exata confirmada!"

when isMainModule:
  runHdcBenchmark()
  runGraphBenchmark()
