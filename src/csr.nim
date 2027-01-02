## MBVM-DB CSR (Compressed Sparse Row) Core Engine in Nim
## Designed for 0 B/op and nanosecond BFS traversals under --mm:orc.

type
  RelationType* = enum
    RelDependency = 1
    RelGeneralizes = 2
    RelComposition = 3
    RelCall = 4

  GraphEdge* = object
    target*: int32
    rel*: RelationType

  CSRGraph* = object
    rowOffsets*: seq[int32]
    colIndices*: seq[int32]
    relTypes*: seq[RelationType]
    inRowOffsets*: seq[int32]
    inColIndices*: seq[int32]
    inRelTypes*: seq[RelationType]
    nodeCount*: int
    edgeCount*: int

  ScratchBuffer* = object
    visited*: seq[bool]
    queue*: seq[int32]

proc initScratch*(nodeCount: int): ScratchBuffer =
  result.visited = newSeq[bool](nodeCount)
  result.queue = newSeqOfCap[int32](nodeCount)

proc reset*(s: var ScratchBuffer) {.inline.} =
  if s.visited.len > 0:
    zeroMem(addr s.visited[0], s.visited.len * sizeof(bool))
  s.queue.setLen(0)

proc buildReverseCSR*(g: var CSRGraph) =
  ## Builds reverse adjacency arrays (inRowOffsets, inColIndices, inRelTypes)
  ## deterministically from the forward CSR arrays.
  let n = g.nodeCount
  g.inRowOffsets = newSeq[int32](n + 1)
  if n <= 0 or g.edgeCount <= 0:
    g.inColIndices = @[]
    g.inRelTypes = @[]
    return

  for i in 0 ..< g.edgeCount:
    let dst = g.colIndices[i]
    if dst >= 0 and dst < n.int32:
      g.inRowOffsets[dst + 1] += 1

  for v in 0 ..< n:
    g.inRowOffsets[v + 1] += g.inRowOffsets[v]

  let totalIn = g.inRowOffsets[n].int
  g.inColIndices = newSeq[int32](totalIn)
  g.inRelTypes = newSeq[RelationType](totalIn)

  var cursor = newSeq[int32](n)
  for v in 0 ..< n:
    cursor[v] = g.inRowOffsets[v]

  for src in 0 ..< n:
    let startIdx = g.rowOffsets[src]
    let endIdx = g.rowOffsets[src + 1]
    for e in startIdx ..< endIdx:
      let dst = g.colIndices[e]
      if dst >= 0 and dst < n.int32:
        let pos = cursor[dst]
        g.inColIndices[pos] = src.int32
        g.inRelTypes[pos] = g.relTypes[e]
        cursor[dst] = pos + 1

proc initCSRGraph*(nodeCount: int, adj: openArray[seq[GraphEdge]]): CSRGraph =
  result.nodeCount = nodeCount
  result.rowOffsets = newSeq[int32](nodeCount + 1)
  
  var totalEdges = 0
  for edges in adj:
    totalEdges += edges.len
  result.edgeCount = totalEdges
  result.colIndices = newSeq[int32](totalEdges)
  result.relTypes = newSeq[RelationType](totalEdges)

  var edgeIdx = 0
  for i in 0 ..< nodeCount:
    result.rowOffsets[i] = int32(edgeIdx)
    for edge in adj[i]:
      result.colIndices[edgeIdx] = edge.target
      result.relTypes[edgeIdx] = edge.rel
      inc edgeIdx
  result.rowOffsets[nodeCount] = int32(edgeIdx)
  buildReverseCSR(result)

proc neighbors*(g: CSRGraph, node: int32, buffer: var seq[int32]) {.inline.} =
  buffer.setLen(0)
  if node < 0 or node >= g.nodeCount.int32:
    return
  let startIdx = g.rowOffsets[node]
  let endIdx = g.rowOffsets[node + 1]
  for i in startIdx ..< endIdx:
    buffer.add(g.colIndices[i])

proc inNeighbors*(g: CSRGraph, node: int32, buffer: var seq[int32]) {.inline.} =
  buffer.setLen(0)
  if node < 0 or node >= g.nodeCount.int32 or g.inRowOffsets.len <= node + 1:
    return
  let startIdx = g.inRowOffsets[node]
  let endIdx = g.inRowOffsets[node + 1]
  for i in startIdx ..< endIdx:
    buffer.add(g.inColIndices[i])

proc callers*(g: CSRGraph, node: int32, buffer: var seq[int32]) {.inline.} =
  buffer.setLen(0)
  if node < 0 or node >= g.nodeCount.int32 or g.inRowOffsets.len <= node + 1:
    return
  let startIdx = g.inRowOffsets[node]
  let endIdx = g.inRowOffsets[node + 1]
  for i in startIdx ..< endIdx:
    if g.inRelTypes[i] == RelCall:
      buffer.add(g.inColIndices[i])

proc bfsNodes(scratch: var ScratchBuffer, g: CSRGraph, startNode: int32,
              maxDepth: int): lent seq[int32] =
  # Nim borrows the result from the first argument. Keep scratch first here.
  scratch.reset()
  if startNode < 0 or startNode >= g.nodeCount.int32:
    return scratch.queue

  scratch.visited[startNode] = true
  scratch.queue.add(startNode)

  var head = 0
  var currentDepth = 0

  while head < scratch.queue.len and currentDepth < maxDepth:
    let levelSize = scratch.queue.len - head
    for _ in 0 ..< levelSize:
      let curr = scratch.queue[head]
      inc head
      
      let startIdx = g.rowOffsets[curr]
      let endIdx = g.rowOffsets[curr + 1]
      for e in startIdx ..< endIdx:
        let neighbor = g.colIndices[e]
        if not scratch.visited[neighbor]:
          scratch.visited[neighbor] = true
          scratch.queue.add(neighbor)
    inc currentDepth

  result = scratch.queue

proc bfsReverseNodes(scratch: var ScratchBuffer, g: CSRGraph, startNode: int32,
                     maxDepth: int): lent seq[int32] =
  # Nim borrows the result from the first argument. Keep scratch first here.
  scratch.reset()
  if startNode < 0 or startNode >= g.nodeCount.int32 or g.inRowOffsets.len < g.nodeCount + 1:
    return scratch.queue

  scratch.visited[startNode] = true
  scratch.queue.add(startNode)

  var head = 0
  var currentDepth = 0

  while head < scratch.queue.len and currentDepth < maxDepth:
    let levelSize = scratch.queue.len - head
    for _ in 0 ..< levelSize:
      let curr = scratch.queue[head]
      inc head

      let startIdx = g.inRowOffsets[curr]
      let endIdx = g.inRowOffsets[curr + 1]
      for e in startIdx ..< endIdx:
        let neighbor = g.inColIndices[e]
        if neighbor >= 0 and neighbor < g.nodeCount.int32 and not scratch.visited[neighbor]:
          scratch.visited[neighbor] = true
          scratch.queue.add(neighbor)
    inc currentDepth

  result = scratch.queue

template traverseBFS*(g: CSRGraph, startNode: int32, scratch: var ScratchBuffer,
                      maxDepth: int = 3): untyped =
  ## Borrows scratch.queue until scratch is reset or reused. Initialize scratch
  ## with initScratch(g.nodeCount). Read .len directly or bind a local with
  ## {.cursor.} for zero-copy iteration. Assign to a seq for a lasting snapshot.
  bfsNodes(scratch, g, startNode, maxDepth)

template traverseReverseBFS*(g: CSRGraph, startNode: int32, scratch: var ScratchBuffer,
                             maxDepth: int = 3): untyped =
  ## Reverse BFS over incoming edges (callers / dependents). Borrows scratch.queue
  ## until scratch is reset or reused, identical to traverseBFS.
  bfsReverseNodes(scratch, g, startNode, maxDepth)
