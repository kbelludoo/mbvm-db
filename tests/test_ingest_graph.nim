## Issue ai-coordination#18: call graph + slicing regression tests.
import std/[unittest, os, strutils, tempfiles]
import ../src/ingest_nim, ../src/slice

suite "ingest graph issue18":
  test "directory ingest: edges, slice, budget ceiling, coverage, source":
    let dir = createTempDir("mbvm18_", "")
    defer: removeDir(dir)
    writeFile(dir / "a.nim",
      "proc leaf(): int = 7\nproc root(): int =\n  leaf()\n")
    writeFile(dir / "b.nim",
      "proc helper(): int = 1\nproc useB(): int = a.leaf() + missing()\n")
    let eng = ingestNimDirectory(dir)
    check eng.symbols.len == 4
    check eng.coverage.edges >= 2
    check eng.coverage.unknown >= 1
    let res = eng.sliceResult("root", maxDepth = 2)
    check res.symbols.len == 2
    check res.sources[0].filePath.endsWith("a.nim")
    check res.sources[0].lineStart == 2
    let formatted = formatSlice(res)
    check "coverage=lexical" in formatted
    check "a.nim:2-" in formatted
    # budget 1: root signature does not fit, nothing returned, truncated
    let tiny = eng.sliceResult("root", maxDepth = 2, tokenBudget = 1)
    check tiny.symbols.len == 0
    check tiny.truncated
    check tiny.estimatedTokens <= 1
    check eng.sliceBudget("root", tokenBudget = 1).len == 0
    # generous budget respects ceiling
    let big = eng.sliceResult("root", maxDepth = 2, tokenBudget = 400)
    check big.estimatedTokens <= 400
    check not big.truncated
    # exact lookup only, no fuzzy root
    check eng.findSymbolId("roo") == -1
    check eng.findSymbolId("a.root") >= 0
    check eng.findSymbolId("Root") == -1


  test "save/load: coverage and source unknown, never zero or invented":
    let dir = createTempDir("mbvm18c_", "")
    defer: removeDir(dir)
    writeFile(dir / "a.nim",
      "proc leaf(): int = 7\nproc root(): int =\n  leaf()\n")
    let eng = ingestNimDirectory(dir)
    let live = eng.sliceResult("root", maxDepth = 2)
    check live.coverageKnown
    check live.sourcesKnown
    check live.coverage.resolved == 1
    check live.sources.len == 2
    let dbPath = dir / "codebase.mbvm8k2"
    saveMbvm8k2(dbPath, eng.symbols, eng.graph)
    let loadedEng = buildEngineFromLoaded(loadMbvm8k2(dbPath))
    let loaded = loadedEng.sliceResult("root", maxDepth = 2)
    check loaded.symbols.len == live.symbols.len
    check not loaded.coverageKnown
    check not loaded.sourcesKnown
    let formatted = formatSlice(loaded)
    check "coverage=unknown" in formatted
    check "source=unknown" in formatted
    check "resolved=0" notin formatted
    check "a.nim" notin formatted
    # fuzzy candidates explicit on loaded engine too, no root chosen
    check loadedEng.sliceResult("roo").symbols.len == 0
    check loadedEng.findFuzzyCandidates("roo").len == 1
    check loadedEng.findFuzzyCandidates("roo")[0].name == "root"

  test "ambiguous root and root-over-budget with smaller child":
    let dir = createTempDir("mbvm18b_", "")
    defer: removeDir(dir)
    writeFile(dir / "a.nim",
      "proc helper(x: int): int = x\n" &
      "proc helper(x: string): int = x.len\n" &
      "proc leaf(): int = 7\n" &
      "proc rootWithLongSignature(argumentOne: int, argumentTwo: int, argumentThree: int): int =\n  leaf()\n")
    let eng = ingestNimDirectory(dir)
    check eng.findSymbolId("helper") == -1
    check eng.findSymbolId("a.helper") == -1
    check eng.sliceResult("helper").symbols.len == 0
    check eng.sliceResult("a.helper").symbols.len == 0
    let rootId = eng.findSymbolId("rootWithLongSignature")
    check rootId >= 0
    let rootCost = estimateTokens(eng.symbols[rootId])
    let leafId = eng.findSymbolId("leaf")
    let leafCost = estimateTokens(eng.symbols[leafId])
    check rootCost > leafCost
    let res = eng.sliceResult("rootWithLongSignature", maxDepth = 2,
      tokenBudget = leafCost)
    check res.symbols.len == 0
    check res.truncated
    check res.estimatedTokens == 0
