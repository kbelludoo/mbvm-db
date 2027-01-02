## Storage and Binary Container Unit Tests (MBVM8K2)
import std/[unittest, os, tables]
import ../src/csr, ../src/mbvm8k2, ../src/hdc, ../src/ternary_encoder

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

    # 6. Verify CSR Graph parity (forward and reverse)
    check loadedGraph.nodeCount == 3
    check loadedGraph.edgeCount == 2
    check loadedGraph.rowOffsets == originalGraph.rowOffsets
    check loadedGraph.colIndices == originalGraph.colIndices
    check loadedGraph.relTypes == originalGraph.relTypes
    check loadedGraph.inRowOffsets == originalGraph.inRowOffsets
    check loadedGraph.inColIndices == originalGraph.inColIndices
    check loadedGraph.inRelTypes == originalGraph.inRelTypes

    # 7. Verify BFS & Reverse BFS Traversal parity
    var scratch = initScratch(3)
    let path = loadedGraph.traverseBFS(0, scratch, maxDepth = 2)
    check path == @[0'i32, 1'i32, 2'i32]

    var callerBuf: seq[int32]
    loadedGraph.callers(1, callerBuf)
    check callerBuf == @[0'i32]
    let revPath = loadedGraph.traverseReverseBFS(2, scratch, maxDepth = 2)
    check revPath == @[2'i32, 1'i32, 0'i32]

    # Verify SecInOffsets (5) and SecInEdgeIds (6) persisted in directory
    var f = openMbvm8k2(testDbPath)
    defer: f.close()
    check f.sections.hasKey(SecInOffsets.uint32)
    check f.sections.hasKey(SecInEdgeIds.uint32)

  test "CRC32C deterministic verification":
    let data = [byte(1), 2, 3, 4, 5, 6, 7, 8]
    let crc1 = crc32c(data)
    let crc2 = crc32c(data)
    check crc1 == crc2
    check crc1 != 0

  test "Save and Load Hybrid Associative MBVM8K2 sections":
    let symbols = @[
      SymbolEntry(id: 0, name: "HandleRequest", pkg: "srv", kind: "proc", signature: "proc HandleRequest()", fields: @[]),
      SymbolEntry(id: 1, name: "ValidateAuth", pkg: "auth", kind: "proc", signature: "proc ValidateAuth()", fields: @[])
    ]
    var adj = newSeq[seq[GraphEdge]](2)
    adj[0] = @[GraphEdge(target: 1, rel: RelCall)]
    adj[1] = @[]
    let g = initCSRGraph(2, adj)
    let enc = initSharedTernaryEncoder()
    let e0 = enc.encodeAll("HandleRequest auth")
    let e1 = enc.encodeAll("ValidateAuth token")
    let ivf = buildBinaryIvf(@[e0.bin, e1.bin], clusterCount = 2)
    var h0, h1: Hypervector
    h0[0] = 0x1234'u64
    h1[0] = 0x5678'u64
    let assoc = AssociativeData(
      hdcVectors: @[h0, h1],
      binFilters: @[e0.bin, e1.bin],
      int8Embeddings: @[e0.i8, e1.i8],
      ternaryWeights: serializeWeights(enc),
      ivfCentroids: ivf.centroids,
      ivfOffsets: ivf.offsets,
      ivfPostings: ivf.postings
    )
    saveMbvm8k2Associative(testDbPath, symbols, g, assoc)
    let loaded = loadMbvm8k2Associative(testDbPath)
    check loaded.symbols.len == 2
    check loaded.assoc.hdcVectors.len == 2
    check loaded.assoc.hdcVectors[0][0] == 0x1234'u64
    check loaded.assoc.hdcVectors[1][0] == 0x5678'u64
    check loaded.assoc.binFilters == assoc.binFilters
    check loaded.assoc.int8Embeddings == assoc.int8Embeddings
    check loaded.assoc.ternaryWeights == assoc.ternaryWeights
    check loaded.assoc.ivfCentroids == assoc.ivfCentroids
    check loaded.assoc.ivfOffsets == assoc.ivfOffsets
    check loaded.assoc.ivfPostings == assoc.ivfPostings
    var callersBuf: seq[int32]
    loaded.graph.callers(1, callersBuf)
    check callersBuf == @[0'i32]

    var f = openMbvm8k2(testDbPath)
    defer: f.close()
    check f.sections.hasKey(SecHDC.uint32)
    check f.sections.hasKey(SecEmbeddings.uint32)
    check f.sections.hasKey(SecTernary.uint32)
    check f.sections.hasKey(SecIVF.uint32)

  test "Directory rejects truncated, duplicate and inconsistent sections":
    let symbols = @[SymbolEntry(id: 0, name: "root", pkg: "fixture",
                                kind: "proc", signature: "proc root()")]
    let graph = initCSRGraph(1, newSeq[seq[GraphEdge]](1))
    saveMbvm8k2(testDbPath, symbols, graph)
    let original = readFile(testDbPath)
    var header: Mbvm8k2Header
    copyMem(addr header, unsafeAddr original[0], sizeof(header))
    let dirOffset = header.directoryOffset.int

    proc rejected(data: string) =
      writeFile(testDbPath, data)
      expect ValueError:
        var opened = openMbvm8k2(testDbPath)
        opened.close()

    var truncated = original
    truncated.setLen(truncated.len - 1)
    rejected(truncated)

    var first, second: SectionEntry
    copyMem(addr first, unsafeAddr original[dirOffset], sizeof(first))
    copyMem(addr second, unsafeAddr original[dirOffset + sizeof(first)], sizeof(second))
    var duplicate = original
    second.id = first.id
    copyMem(addr duplicate[dirOffset + sizeof(first)], addr second, sizeof(second))
    rejected(duplicate)

    var overlap = original
    var overlapping = second
    overlapping.id = SecSymbols.uint32
    overlapping.offset = first.offset
    overlapping.length = first.length
    copyMem(addr overlap[dirOffset + sizeof(first)], addr overlapping, sizeof(overlapping))
    rejected(overlap)

    var badDirectory = original
    var invalidHeader = header
    invalidHeader.sectionCount = high(uint32)
    copyMem(addr badDirectory[0], addr invalidHeader, sizeof(invalidHeader))
    rejected(badDirectory)

    var outOfRange = original
    var bad = first
    bad.length = header.fileLength
    copyMem(addr outOfRange[dirOffset], addr bad, sizeof(bad))
    rejected(outOfRange)

    var wrongCount = original
    # Writer emits SecOutOffsets as the third entry, length=8, count=2.
    let fixedPos = dirOffset + 2 * sizeof(SectionEntry)
    copyMem(addr bad, unsafeAddr original[fixedPos], sizeof(bad))
    check bad.id == SecOutOffsets.uint32
    inc bad.itemCount
    copyMem(addr wrongCount[fixedPos], addr bad, sizeof(bad))
    rejected(wrongCount)

    writeFile(testDbPath, original)
    var valid = openMbvm8k2(testDbPath)
    defer: valid.close()
    check valid.sections.hasKey(SecOutOffsets.uint32)
