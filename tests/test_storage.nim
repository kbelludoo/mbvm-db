## Storage and Binary Container Unit Tests (MBVM8K2)
import std/[unittest, os]
import ../src/csr, ../src/mbvm8k2

suite "MBVM8K2 Binary Container Tests":
  let testDbPath = "test_temp_container.mbvm8k2"

  teardown:
    if fileExists(testDbPath):
      removeFile(testDbPath)

  test "Save and Load MBVM8K2 Container with CSR parity":
    # 1. Setup mock symbols
    var symbols = @[
      SymbolEntry(
        id: 0,
        name: "EngineCore",
        pkg: "core",
        kind: "type",
        signature: "type EngineCore* = object",
        fields: @["graph: CSRGraph", "status: int32"]
      ),
      SymbolEntry(
        id: 1,
        name: "runTraversal",
        pkg: "traversal",
        kind: "proc",
        signature: "proc runTraversal*(core: EngineCore): int",
        fields: @[]
      ),
      SymbolEntry(
        id: 2,
        name: "shutdown",
        pkg: "core",
        kind: "proc",
        signature: "proc shutdown*(core: EngineCore)",
        fields: @[]
      )
    ]

    # 2. Setup mock graph: 0 -> 1 (RelCall), 1 -> 2 (RelDependency)
    var adj = newSeq[seq[GraphEdge]](3)
    adj[0] = @[GraphEdge(target: 1, rel: RelCall)]
    adj[1] = @[GraphEdge(target: 2, rel: RelDependency)]
    adj[2] = @[]
    let originalGraph = initCSRGraph(3, adj)

    # 3. Save to binary container
    saveMbvm8k2(testDbPath, symbols, originalGraph)
    check fileExists(testDbPath)
    check getFileSize(testDbPath) > HeaderSize

    # 4. Load from binary container
    let (loadedSymbols, loadedGraph) = loadMbvm8k2(testDbPath)

    # 5. Verify symbols parity
    check loadedSymbols.len == 3
    check loadedSymbols[0].name == "EngineCore"
    check loadedSymbols[0].pkg == "core"
    check loadedSymbols[0].fields.len == 2
    check loadedSymbols[0].fields[0] == "graph: CSRGraph"
    check loadedSymbols[1].name == "runTraversal"
    check loadedSymbols[1].kind == "proc"
    check loadedSymbols[2].name == "shutdown"

    # 6. Verify CSR Graph parity
    check loadedGraph.nodeCount == 3
    check loadedGraph.edgeCount == 2
    check loadedGraph.rowOffsets == originalGraph.rowOffsets
    check loadedGraph.colIndices == originalGraph.colIndices
    check loadedGraph.relTypes == originalGraph.relTypes

    # 7. Verify BFS Traversal parity
    var scratch = initScratch(3)
    let path = loadedGraph.traverseBFS(0, scratch, maxDepth = 2)
    check path == @[0'i32, 1'i32, 2'i32]

  test "CRC32C deterministic verification":
    let data = [byte(1), 2, 3, 4, 5, 6, 7, 8]
    let crc1 = crc32c(data)
    let crc2 = crc32c(data)
    check crc1 == crc2
    check crc1 != 0
