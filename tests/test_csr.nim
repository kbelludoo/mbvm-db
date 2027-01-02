import std/unittest
import ../src/csr

suite "CSR Graph Tests":
  test "Deterministic graph construction":
    var adj = newSeq[seq[GraphEdge]](4)
    adj[0] = @[GraphEdge(target: 1, rel: RelDependency), GraphEdge(target: 2, rel: RelCall)]
    adj[1] = @[GraphEdge(target: 2, rel: RelComposition)]
    adj[2] = @[GraphEdge(target: 3, rel: RelGeneralizes)]
    adj[3] = @[]

    let g = initCSRGraph(4, adj)
    check g.nodeCount == 4
    check g.edgeCount == 4
    check (g.rowOffsets[1] - g.rowOffsets[0]) == 2
    check (g.rowOffsets[2] - g.rowOffsets[1]) == 1
    check (g.rowOffsets[3] - g.rowOffsets[2]) == 1
    check (g.rowOffsets[4] - g.rowOffsets[3]) == 0

  test "Neighbors retrieval with scratch buffer":
    var adj = newSeq[seq[GraphEdge]](3)
    adj[0] = @[GraphEdge(target: 1, rel: RelDependency), GraphEdge(target: 2, rel: RelCall)]
    adj[1] = @[]
    adj[2] = @[]
    let g = initCSRGraph(3, adj)

    var neighborsBuf: seq[int32]
    g.neighbors(0, neighborsBuf)
    check neighborsBuf.len == 2
    check neighborsBuf[0] == 1
    check neighborsBuf[1] == 2

  test "Zero-alloc BFS traversal":
    var adj = newSeq[seq[GraphEdge]](5)
    adj[0] = @[GraphEdge(target: 1, rel: RelDependency), GraphEdge(target: 2, rel: RelDependency)]
    adj[1] = @[GraphEdge(target: 3, rel: RelDependency)]
    adj[2] = @[GraphEdge(target: 4, rel: RelDependency)]
    adj[3] = @[]
    adj[4] = @[]
    let g = initCSRGraph(5, adj)

    var scratch = initScratch(5)
    let reached {.cursor.} = g.traverseBFS(0, scratch, 2)

    check reached.len == 5 # 0, 1, 2, 3, 4
    check reached[0] == 0
    check 1 in reached
    check 2 in reached
    check 3 in reached
    check 4 in reached

  test "Reuse across cycles, duplicate edges, depth limits and invalid roots":
    var adj = newSeq[seq[GraphEdge]](4)
    adj[0] = @[GraphEdge(target: 2), GraphEdge(target: 1), GraphEdge(target: 2)]
    adj[1] = @[GraphEdge(target: 3)]
    adj[2] = @[GraphEdge(target: 0), GraphEdge(target: 3)]
    let g = initCSRGraph(4, adj)
    var scratch = initScratch(g.nodeCount)
    let saved: seq[int32] = g.traverseBFS(0, scratch)
    check saved == @[0'i32, 2, 1, 3]
    check g.traverseBFS(0, scratch, maxDepth = 1) == @[0'i32, 2, 1]
    check g.traverseBFS(2, scratch, maxDepth = 0) == @[2'i32]
    check g.traverseBFS(-1, scratch).len == 0
    check scratch.queue.len == 0
    check g.traverseBFS(4, scratch).len == 0
    check g.traverseBFS(3, scratch) == @[3'i32]
    check saved == @[0'i32, 2, 1, 3]
    var emptyScratch = initScratch(0)
    check initCSRGraph(0, @[]).traverseBFS(0, emptyScratch).len == 0

  test "Reverse CSR inNeighbors, callers and traverseReverseBFS":
    # 0 -> 1 (RelCall), 0 -> 2 (RelDependency), 1 -> 3 (RelCall), 2 -> 3 (RelDependency)
    var adj = newSeq[seq[GraphEdge]](4)
    adj[0] = @[GraphEdge(target: 1, rel: RelCall), GraphEdge(target: 2, rel: RelDependency)]
    adj[1] = @[GraphEdge(target: 3, rel: RelCall)]
    adj[2] = @[GraphEdge(target: 3, rel: RelDependency)]
    adj[3] = @[]
    let g = initCSRGraph(4, adj)

    var buf: seq[int32]
    g.inNeighbors(1, buf)
    check buf == @[0'i32]
    g.callers(1, buf)
    check buf == @[0'i32]

    g.inNeighbors(2, buf)
    check buf == @[0'i32]
    g.callers(2, buf)
    check buf.len == 0

    g.inNeighbors(3, buf)
    check buf == @[1'i32, 2'i32]
    g.callers(3, buf)
    check buf == @[1'i32]

    var scratch = initScratch(4)
    let rev1 = g.traverseReverseBFS(3, scratch, maxDepth = 1)
    check rev1 == @[3'i32, 1'i32, 2'i32]
    let rev2 = g.traverseReverseBFS(3, scratch, maxDepth = 2)
    check rev2 == @[3'i32, 1'i32, 2'i32, 0'i32]

    check g.traverseReverseBFS(-1, scratch).len == 0
    check g.traverseReverseBFS(4, scratch).len == 0

  when defined(nimAllocStats):
    test "Counting and iterating reuse the preallocated queue without heap traffic":
      const N = 64
      var adj = newSeq[seq[GraphEdge]](N)
      for i in 0 ..< N:
        adj[i] = @[GraphEdge(target: int32((i + 1) mod N))]
      let g = initCSRGraph(N, adj)
      var scratch = initScratch(N)
      var total, sum, revTotal: int
      let before = getAllocStats()
      for i in 0 ..< 1_000:
        let root = int32(i mod N)
        total += g.traverseBFS(root, scratch, maxDepth = N).len
        let nodes {.cursor.} = g.traverseBFS(root, scratch, maxDepth = N)
        for node in nodes:
          sum += node
        revTotal += g.traverseReverseBFS(root, scratch, maxDepth = N).len
      let after = getAllocStats()
      check after == before
      check total == 1_000 * N
      check revTotal == 1_000 * N
      check sum == 1_000 * (N * (N - 1) div 2)
