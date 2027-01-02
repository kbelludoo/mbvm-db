## MBVM-DB CLI — Pure Nim Engine v2.2 (--mm:orc, zero-alloc)
import std/[algorithm, os, strutils, times, monotimes, tables]
import csr, hdc, mbvm8k2, slice, ingest_nim, vector_quant, ternary_encoder

proc printHelp() =
  echo "⚡ MBVM-DB (Nim Core Engine v2.2 - --mm:orc)"
  echo "Uso: mbvm <comando> [argumentos]"
  echo ""
  echo "Comandos disponíveis:"
  echo "  build <dir> [-o <saida.mbvm8k2>] Compila código Nim em binário MBVM8K2 contendo CSR e símbolos"
  echo "  build-hybrid <dir> [-o <saida>]  Compila MBVM8K2 completo (CSR fwd/rev + HDC + INT8 + Ternary + IVF)"
  echo "  query [banco] <texto> [prof] [k] Busca associativa híbrida (Ternary -> 96B -> INT8 -> CSR)"
  echo "  slice [banco.mbvm8k2] <simb> [prof] Extrai subgrafo do símbolo exato (pkg.nome se ambíguo)"
  echo "  slice-budget [banco] <simb> [tokens] Extrai contexto respeitando teto de tokens"
  echo "  candidates [banco] <trecho>     Lista candidatos fuzzy sem escolher raiz"
  echo "  dump <banco.mbvm8k2>             Inspeciona seções, cabeçalho e estatísticas do arquivo binário"
  echo "  benchmark, bench                 Executa benchmarks do motor CSR e HDC 8K nativo"
  echo "  bench-quant [dir]                Compara 1-bit 8K, 1-bit 768D, ternário, INT4, INT8 e híbrido"
  echo "  version                          Exibe versão e flags do compilador Nim"

proc splitMix64(state: var uint64): uint64 {.inline.} =
  state += 0x9E3779B97F4A7C15'u64
  var z = state
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  return z xor (z shr 31)

proc fillRandomHypervector(v: var Hypervector, state: var uint64) =
  for i in 0 ..< HdcWords:
    v[i] = splitMix64(state)

proc nearestHdc(corpus: openArray[Hypervector], q: Hypervector): tuple[idx, dist: int] {.noinline.} =
  ## Keep the full scan inside the measured call. The first minimum wins.
  result = (-1, HdcDimension + 1)
  for i in 0 ..< corpus.len:
    let d = hammingDistance(q, corpus[i])
    if d < result.dist:
      result = (i, d)

proc runBenchmark() =
  echo "=== [MBVM-DB Nim Engine Benchmark] ==="
  
  # 1. Benchmark HDC 8K Hamming (varredura linear realista de vizinho mais próximo)
  echo "\n1. Testando HDC 8K Hamming Distance (varredura linear, 8.192 bits / vetor):"
  const CorpusSize = 10_000
  const WarmupRounds = 8
  const ScanRounds = 64
  var rngState = 0x123456789ABCDEF0'u64
  var corpus = newSeq[Hypervector](CorpusSize)
  for i in 0 ..< CorpusSize:
    fillRandomHypervector(corpus[i], rngState)

  var queries = newSeq[Hypervector](ScanRounds)
  for r in 0 ..< ScanRounds:
    fillRandomHypervector(queries[r], rngState)

  # Known matches validate the scan and warm the corpus without advancing the RNG.
  for r in 0 ..< WarmupRounds:
    let idx = r * (CorpusSize - 1) div (WarmupRounds - 1)
    let hit = nearestHdc(corpus, corpus[idx])
    doAssert hit.idx == idx and hit.dist == 0

  var checksum = 0'u64
  var scanNs: array[ScanRounds, int64]
  var hdcElapsedNs = 0'i64
  when defined(nimAllocStats):
    let beforeHdc = getAllocStats()
  for r in 0 ..< ScanRounds:
    let start = getMonoTime()
    let hit = nearestHdc(corpus, queries[r])
    scanNs[r] = (getMonoTime() - start).inNanoseconds
    hdcElapsedNs += scanNs[r]
    checksum += uint64(hit.dist xor hit.idx)
  when defined(nimAllocStats):
    let hdcStats = getAllocStats() - beforeHdc

  scanNs.sort()
  let medianMs = (scanNs[(ScanRounds - 1) div 2] + scanNs[ScanRounds div 2]).float64 / 2_000_000.0
  const P95Index = (95 * ScanRounds + 99) div 100 - 1  # Nearest rank
  let p95Ms = scanNs[P95Index].float64 / 1_000_000.0
  let totalComps = CorpusSize * ScanRounds
  let hdcPerOpNs = hdcElapsedNs.float64 / totalComps.float64
  let hdcPerScanMs = (hdcElapsedNs.float64 / 1_000_000.0) / ScanRounds.float64
  let corpusMiB = (CorpusSize * sizeof(Hypervector)).float64 / (1024.0 * 1024.0)

  echo "  • Corpus: ", CorpusSize, " vetores (", corpusMiB.formatFloat(ffDecimal, 2), " MiB)"
  echo "  • Aquecimento fora da medição: ", WarmupRounds, " varreduras"
  echo "  • Rodadas de varredura completa: ", ScanRounds, " (", totalComps, " comparações)"
  echo "  • Tempo total: ", (hdcElapsedNs.float64 / 1_000_000.0).formatFloat(ffDecimal, 3), " ms"
  echo "  • Média por varredura completa: ", hdcPerScanMs.formatFloat(ffDecimal, 3), " ms"
  echo "  • Mediana por varredura: ", medianMs.formatFloat(ffDecimal, 3), " ms"
  echo "  • P95 por varredura: ", p95Ms.formatFloat(ffDecimal, 3), " ms"
  echo "  • Custo médio por vetor na varredura HDC: ", hdcPerOpNs.formatFloat(ffDecimal, 2), " ns/op"
  echo "  • Checksum (anti-DCE): ", checksum
  when defined(nimAllocStats):
    echo "  • Alocações Nim nas varreduras: ", hdcStats

  # 2. Benchmark CSR BFS Traversal
  echo "\n2. Testando Grafo CSR BFS Traversal (10.000 nós, 100.000 arestas):"
  const NodeCount = 10_000
  const Degree = 10
  var adj = newSeq[seq[GraphEdge]](NodeCount)
  for i in 0 ..< NodeCount:
    adj[i] = newSeq[GraphEdge](Degree)
    for d in 0 ..< Degree:
      adj[i][d] = GraphEdge(target: int32((i * 7 + d * 13) mod NodeCount), rel: RelCall)

  let csr = initCSRGraph(NodeCount, adj)
  var scratch = initScratch(NodeCount)

  when defined(nimAllocStats):
    let beforeCsr = getAllocStats()
  let t2 = getMonoTime()
  const CsrIters = 100_000
  var reachedNodes = 0
  for i in 0 ..< CsrIters:
    reachedNodes += csr.traverseBFS(int32(i mod NodeCount), scratch, maxDepth = 2).len
  let t3 = getMonoTime()
  when defined(nimAllocStats):
    let csrStats = getAllocStats() - beforeCsr
  let csrElapsedNs = (t3 - t2).inNanoseconds
  let csrPerOp = csrElapsedNs.float64 / CsrIters.float64

  echo "  • Iterações de percurso BFS: ", CsrIters
  echo "  • Nós alcançados (anti-DCE): ", reachedNodes
  echo "  • Tempo total: ", (t3 - t2).inMilliseconds, " ms"
  echo "  • Latência de percurso CSR: ", csrPerOp.formatFloat(ffDecimal, 2), " ns/op"
  when defined(nimAllocStats):
    echo "  • Alocações Nim nos percursos: ", csrStats
  else:
    echo "  • Para medir alocações de HDC e CSR, compile com -d:nimAllocStats."

proc dumpDatabase(filePath: string) =
  if not fileExists(filePath):
    echo "Erro: arquivo não encontrado: ", filePath
    quit(1)

  var f = openMbvm8k2(filePath)
  defer: f.close()

  echo "⚡ MBVM8K2 Container Dump: ", filePath
  echo "  • Versão do formato: ", f.header.major, ".", f.header.minor
  echo "  • Tamanho do arquivo: ", f.header.fileLength, " bytes"
  echo "  • Total de símbolos: ", f.header.symbolCount
  echo "  • Total de seções: ", f.header.sectionCount
  echo "  • Offset do diretório: ", f.header.directoryOffset
  
  var prod = ""
  for b in f.header.producerFingerprint:
    if b == 0: break
    prod.add(chr(b))
  echo "  • Fingerprint do produtor: ", prod
  echo ""
  echo "Seções catalogadas:"
  for id, sec in f.sections:
    let name = case id
               of SecStrings.uint32: "SecStrings (Dicionário de Strings)"
               of SecSymbols.uint32: "SecSymbols (Registros de Símbolos)"
               of SecOutOffsets.uint32: "SecOutOffsets (Linhas CSR)"
               of SecOutEdges.uint32: "SecOutEdges (Arestas CSR)"
               of SecInOffsets.uint32: "SecInOffsets (Linhas CSR Reverso)"
               of SecInEdgeIds.uint32: "SecInEdgeIds (Arestas CSR Reverso)"
               of SecBytecode.uint32: "SecBytecode (Bytecode)"
               of SecHDC.uint32: "SecHDC (Assinaturas Estruturais 1-bit 8K)"
               of SecEmbeddings.uint32: "SecEmbeddings (Filtro 96B + INT8 768D)"
               of SecTernary.uint32: "SecTernary (Pesos Encoder Ternário)"
               of SecIVF.uint32: "SecIVF (Índice IVF Binário)"
               else: "SecOutra (" & $id & ")"
    echo "  [ID ", id, "] ", name
    echo "    Offset: ", sec.offset, " | Tamanho: ", sec.length, " bytes | Itens: ", sec.itemCount, " | CRC32C: 0x", sec.crc32c.toHex(8)

proc parseIntOrQuit(value, what: string): int =
  ## Clear CLI error, no stack trace, for a non-numeric argument.
  try:
    parseInt(value)
  except ValueError:
    echo "Erro: ", what, " inválido: '", value, "' (esperado número inteiro)"
    quit(1)

proc loadEngine(dbPath: string, explicitDb: bool): SlicerEngine =
  ## An explicitly requested database that does not exist is a hard
  ## error: never fall back to ingesting local sources or a local DB,
  ## which would answer from a different corpus than requested.
  if explicitDb:
    if not fileExists(dbPath):
      echo "Erro: banco solicitado não encontrado: ", dbPath
      quit(1)
    buildEngineFromLoaded(loadMbvm8k2(dbPath))
  elif dbPath.len > 0 and fileExists(dbPath):
    buildEngineFromLoaded(loadMbvm8k2(dbPath))
  else:
    ingestNimDirectory(if dirExists("src"): "src" else: ".")

proc printCandidates(engine: SlicerEngine, query: string) =
  ## Fuzzy is explicit and never chooses a root: list candidates so the
  ## caller re-runs slice with an exact (qualified) name.
  let cands = engine.findFuzzyCandidates(query)
  if cands.len > 0:
    echo "  Raiz exata não encontrada/ambígua. Candidatos fuzzy (nenhum escolhido):"
    for c in cands:
      echo "    ", (if c.pkg.len > 0: c.pkg & "." else: ""), c.name,
        "  ", c.signature

proc symbolToText(sym: SymbolEntry): string =
  result = sym.pkg & " " & sym.name & " " & sym.kind & " " & sym.signature
  for f in sym.fields:
    result.add(" ")
    result.add(f)

proc encodeHdc8kText(text: string): Hypervector =
  ## Deterministic structural HDC 8K vector aggregated via BundleAccumulator (majority vote).
  var acc: BundleAccumulator
  var token = ""
  for ch in text:
    if ch.isAlphaNumeric or ch == '_':
      token.add(ch.toLowerAscii)
    elif token.len > 0:
      var st = 0xCBF29CE484222325'u64
      for tc in token:
        st = (st xor uint64(byte(tc))) * 0x100000001B3'u64
      var v: Hypervector
      fillRandomHypervector(v, st)
      acc.add(v)
      token.setLen(0)
  if token.len > 0:
    var st = 0xCBF29CE484222325'u64
    for tc in token:
      st = (st xor uint64(byte(tc))) * 0x100000001B3'u64
    var v: Hypervector
    fillRandomHypervector(v, st)
    acc.add(v)
  result = acc.finalize()

proc buildAssociativeData(symbols: openArray[SymbolEntry]): AssociativeData =
  let enc = initSharedTernaryEncoder()
  result.hdcVectors = newSeq[Hypervector](symbols.len)
  result.binFilters = newSeq[Binary768](symbols.len)
  result.int8Embeddings = newSeq[Int8Vec768](symbols.len)
  for i, sym in symbols:
    let txt = symbolToText(sym)
    result.hdcVectors[i] = encodeHdc8kText(txt)
    let encoded = enc.encodeAll(txt)
    result.binFilters[i] = encoded.bin
    result.int8Embeddings[i] = encoded.i8
  result.ternaryWeights = serializeWeights(enc)
  let clusterCount = max(1, min(16, max(1, symbols.len div 8)))
  let ivf = buildBinaryIvf(result.binFilters, clusterCount = clusterCount)
  result.ivfCentroids = ivf.centroids
  result.ivfOffsets = ivf.offsets
  result.ivfPostings = ivf.postings

proc searchWithIvf(assoc: AssociativeData, qBin: Binary768, qI8: Int8Vec768,
                   topK: int, nprobe: int = 4, shortlistSize: int = 100): seq[SearchHit] =
  let n = min(assoc.binFilters.len, assoc.int8Embeddings.len)
  if n == 0 or topK <= 0: return @[]
  if assoc.ivfCentroids.len == 0:
    return searchBinaryFilterInt8Rerank(assoc.binFilters, assoc.int8Embeddings, qBin, qI8, topK, shortlistSize)

  var centOrder = newSeq[tuple[dist: int, cid: int]](assoc.ivfCentroids.len)
  for c in 0 ..< assoc.ivfCentroids.len:
    centOrder[c] = (hamming768(qBin, assoc.ivfCentroids[c]), c)
  centOrder.sort(proc(a, b: tuple[dist: int, cid: int]): int = cmp(a.dist, b.dist))

  let probeCount = min(max(1, nprobe), centOrder.len)
  var candIdx: seq[int] = @[]
  for p in 0 ..< probeCount:
    let cid = centOrder[p].cid
    if cid + 1 < assoc.ivfOffsets.len:
      let s = assoc.ivfOffsets[cid]
      let e = assoc.ivfOffsets[cid + 1]
      for pos in s ..< e:
        let id = assoc.ivfPostings[pos].int
        if id >= 0 and id < n:
          candIdx.add(id)

  if candIdx.len == 0:
    return searchBinaryFilterInt8Rerank(assoc.binFilters, assoc.int8Embeddings, qBin, qI8, topK, shortlistSize)

  var stage1 = newSeq[tuple[dist: int, idx: int]](candIdx.len)
  for i, idx in candIdx:
    stage1[i] = (hamming768(qBin, assoc.binFilters[idx]), idx)
  stage1.sort(proc(a, b: tuple[dist: int, idx: int]): int =
    result = cmp(a.dist, b.dist)
    if result == 0: result = cmp(a.idx, b.idx)
  )

  let sl = max(min(topK, stage1.len), min(shortlistSize, stage1.len))
  var stage2 = newSeq[SearchHit](sl)
  for i in 0 ..< sl:
    let idx = stage1[i].idx
    stage2[i] = makeInt8Hit(qI8, assoc.int8Embeddings[idx], idx, stage1[i].dist)
  stage2.sort(compareSearchHits)
  result = stage2[0 ..< min(topK, stage2.len)]

proc runQuantBenchmark(targetDir: string) =
  echo "=== [MBVM-DB Quantization Benchmark on Real Repo Symbols] ==="
  let engine = ingestNimDirectory(targetDir)
  let n = engine.symbols.len
  if n == 0:
    echo "Nenhum símbolo encontrado em: ", targetDir
    quit(1)

  let enc = initSharedTernaryEncoder()
  var texts = newSeq[string](n)
  var rawF = newSeq[array[EmbDim, float32]](n)
  var hdc8k = newSeq[Hypervector](n)
  var bin768 = newSeq[Binary768](n)
  var tern768 = newSeq[Ternary768](n)
  var i4_768 = newSeq[Int4Vec768](n)
  var i8_768 = newSeq[Int8Vec768](n)

  for i, sym in engine.symbols:
    texts[i] = symbolToText(sym)
    rawF[i] = enc.encodeFloat(texts[i])
    hdc8k[i] = encodeHdc8kText(texts[i])
    bin768[i] = quantizeBinary768(rawF[i])
    tern768[i] = quantizeTernary768(rawF[i])
    i4_768[i] = quantizeInt4(rawF[i])
    i8_768[i] = quantizeInt8(rawF[i])

  let k = min(10, n)
  let qCount = min(n, 64)
  # Ground truth: exact float32 cosine Top-K
  var truth = newSeq[seq[int]](qCount)
  for qi in 0 ..< qCount:
    var scored = newSeq[tuple[s: float64, idx: int]](n)
    for j in 0 ..< n:
      scored[j] = (cosineFloat(rawF[qi], rawF[j]), j)
    scored.sort(proc(a, b: tuple[s: float64, idx: int]): int =
      result = cmp(b.s, a.s)
      if result == 0: result = cmp(a.idx, b.idx)
    )
    truth[qi] = newSeq[int](k)
    for r in 0 ..< k: truth[qi][r] = scored[r].idx

  proc calcRecall(hits: openArray[int], refTop: openArray[int]): float64 =
    var found = 0
    for h in hits:
      if h in refTop: inc found
    found.float64 / refTop.len.float64

  proc report(name: string, bytesPerVec: int, totalRecall: float64, timesUs: var seq[float64]) =
    timesUs.sort()
    let med = timesUs[timesUs.len div 2]
    let p95Idx = min(timesUs.len - 1, (95 * timesUs.len + 99) div 100 - 1)
    let p95 = timesUs[p95Idx]
    let memKiB = (n * bytesPerVec).float64 / 1024.0
    echo "  ", name.alignLeft(26),
      " | ", ($bytesPerVec & " B").alignLeft(7),
      " | ", (memKiB.formatFloat(ffDecimal, 1) & " KiB").alignLeft(10),
      " | Recall@", k, ": ", ((totalRecall / qCount.float64) * 100.0).formatFloat(ffDecimal, 1), "%",
      " | med: ", med.formatFloat(ffDecimal, 1), " µs",
      " | p95: ", p95.formatFloat(ffDecimal, 1), " µs"

  echo "  Corpus real: ", n, " símbolos de '", targetDir, "' (", qCount, " consultas, Recall@", k, " vs FP32 cosine)"

  # 1. HDC 8K 1-bit
  var r1 = 0.0; var t1 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    var arr = newSeq[tuple[d: int, idx: int]](n)
    for j in 0 ..< n: arr[j] = (hammingDistance(hdc8k[qi], hdc8k[j]), j)
    arr.sort(proc(a, b: tuple[d: int, idx: int]): int = cmp(a.d, b.d))
    t1[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](k)
    for r in 0 ..< k: top[r] = arr[r].idx
    r1 += calcRecall(top, truth[qi])
  report("1-bit HDC 8192D", sizeof(Hypervector), r1, t1)

  # 2. Binary 768D 1-bit
  var r2 = 0.0; var t2 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    var arr = newSeq[tuple[d: int, idx: int]](n)
    for j in 0 ..< n: arr[j] = (hamming768(bin768[qi], bin768[j]), j)
    arr.sort(proc(a, b: tuple[d: int, idx: int]): int = cmp(a.d, b.d))
    t2[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](k)
    for r in 0 ..< k: top[r] = arr[r].idx
    r2 += calcRecall(top, truth[qi])
  report("1-bit Binary 768D", sizeof(Binary768), r2, t2)

  # 3. Ternary 768D (2 bitplanes)
  var r3 = 0.0; var t3 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    var arr = newSeq[tuple[s: int, idx: int]](n)
    for j in 0 ..< n: arr[j] = (ternaryDot768(tern768[qi], tern768[j]), j)
    arr.sort(proc(a, b: tuple[s: int, idx: int]): int = cmp(b.s, a.s))
    t3[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](k)
    for r in 0 ..< k: top[r] = arr[r].idx
    r3 += calcRecall(top, truth[qi])
  report("1.58-bit Ternary 768D", sizeof(Ternary768), r3, t3)

  # 4. INT4 768D
  var r4 = 0.0; var t4 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    var arr = newSeq[tuple[s: int, idx: int]](n)
    for j in 0 ..< n: arr[j] = (dotInt4(i4_768[qi], i4_768[j]), j)
    arr.sort(proc(a, b: tuple[s: int, idx: int]): int = cmp(b.s, a.s))
    t4[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](k)
    for r in 0 ..< k: top[r] = arr[r].idx
    r4 += calcRecall(top, truth[qi])
  report("INT4 packed 768D", sizeof(Int4Vec768), r4, t4)

  # 5. INT8 768D
  var r5 = 0.0; var t5 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    var arr = newSeq[tuple[s: float64, idx: int]](n)
    for j in 0 ..< n: arr[j] = (cosineInt8(i8_768[qi], i8_768[j]), j)
    arr.sort(proc(a, b: tuple[s: float64, idx: int]): int =
      result = cmp(b.s, a.s)
      if result == 0: result = cmp(a.idx, b.idx)
    )
    t5[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](k)
    for r in 0 ..< k: top[r] = arr[r].idx
    r5 += calcRecall(top, truth[qi])
  report("INT8 cosine 768D", sizeof(Int8Vec768), r5, t5)

  # 6. Hybrid Binary 96B -> top-100 rerank INT8 768B
  var r6 = 0.0; var t6 = newSeq[float64](qCount)
  for qi in 0 ..< qCount:
    let st = getMonoTime()
    let hits = searchBinaryFilterInt8Rerank(bin768, i8_768, bin768[qi], i8_768[qi], k, shortlistSize = 100)
    t6[qi] = (getMonoTime() - st).inNanoseconds.float64 / 1000.0
    var top = newSeq[int](hits.len)
    for r, h in hits: top[r] = h.idx
    r6 += calcRecall(top, truth[qi])
  report("Hybrid 1b->INT8 (SL=100)", sizeof(Binary768) + sizeof(Int8Vec768), r6, t6)

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    printHelp()
    quit(0)

  case args[0]
  of "help", "-h", "--help":
    printHelp()
  of "version", "-v", "--version":
    echo "MBVM-DB Nim Core Engine v2.2 (ORC, Zero-Alloc CSR, 8K HDC)"
    echo "Compilado com Nim sob --mm:orc e otimização LTO"
  of "benchmark", "bench":
    runBenchmark()
  of "bench-quant":
    let targetDir = if args.len >= 2: args[1] else: (if dirExists("src"): "src" else: ".")
    runQuantBenchmark(targetDir)
  of "build-hybrid":
    var targetDir = "."
    var outFile = "codebase_hybrid.mbvm8k2"
    var i = 1
    while i < args.len:
      if args[i] == "-o" and i + 1 < args.len:
        outFile = args[i + 1]
        i += 2
      else:
        targetDir = args[i]
        inc i

    let t0 = getMonoTime()
    let engine = ingestNimDirectory(targetDir)
    let assoc = buildAssociativeData(engine.symbols)
    saveMbvm8k2Associative(outFile, engine.symbols, engine.graph, assoc)
    let elapsedMs = float((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    echo "⚡ [MBVM-HYBRID] Banco associativo compilado com sucesso!"
    echo "  • Diretório fonte: ", targetDir
    echo "  • Arquivo binário gerado: ", outFile, " (", getFileSize(outFile), " bytes)"
    echo "  • Símbolos indexados: ", engine.symbols.len
    echo "  • Nós / Arestas CSR (fwd+rev): ", engine.graph.nodeCount, " / ", engine.graph.edgeCount
    echo "  • Centroides IVF: ", assoc.ivfCentroids.len
    echo "  • Tempo total: ", formatFloat(elapsedMs, ffDecimal, 2), " ms"
  of "query":
    if args.len < 2:
      echo "Uso: mbvm query [banco.mbvm8k2] <consulta> [profundidade] [topK]"
      quit(1)
    var dbPath = ""
    var explicitDb = false
    var queryText = ""
    var depth = 2
    var topK = 3
    if args.len >= 3 and (args[1].endsWith(".mbvm8k2") or args[1].endsWith(".mbvmdb")):
      dbPath = args[1]
      explicitDb = true
      queryText = args[2]
      if args.len >= 4: depth = parseIntOrQuit(args[3], "profundidade")
      if args.len >= 5: topK = parseIntOrQuit(args[4], "topK")
    else:
      queryText = args[1]
      if args.len >= 3: depth = parseIntOrQuit(args[2], "profundidade")
      if args.len >= 4: topK = parseIntOrQuit(args[3], "topK")
      if fileExists("codebase_hybrid.mbvm8k2"):
        dbPath = "codebase_hybrid.mbvm8k2"
      elif fileExists("codebase.mbvm8k2"):
        dbPath = "codebase.mbvm8k2"

    if explicitDb and not fileExists(dbPath):
      echo "Erro: banco solicitado não encontrado: ", dbPath
      quit(1)

    let t0 = getMonoTime()
    var symbols: seq[SymbolEntry]
    var graph: CSRGraph
    var assoc: AssociativeData
    if dbPath.len > 0 and fileExists(dbPath):
      let loaded = loadMbvm8k2Associative(dbPath)
      symbols = loaded.symbols
      graph = loaded.graph
      assoc = loaded.assoc
      if assoc.binFilters.len == 0 or assoc.int8Embeddings.len == 0:
        assoc = buildAssociativeData(symbols)
    else:
      let eng = ingestNimDirectory(if dirExists("src"): "src" else: ".")
      symbols = eng.symbols
      graph = eng.graph
      assoc = buildAssociativeData(symbols)

    let enc = if assoc.ternaryWeights.len > 0: deserializeWeights(assoc.ternaryWeights)
              else: initSharedTernaryEncoder()
    let qEnc = enc.encodeAll(queryText)
    let hits = searchWithIvf(assoc, qEnc.bin, qEnc.i8, topK = topK, nprobe = 4, shortlistSize = 100)
    let elapsedMs = float((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    echo "⚡ [MBVM-QUERY] '", queryText, "' em ", formatFloat(elapsedMs, ffDecimal, 3),
      " ms (", hits.len, " hits, prof=", depth, ")"

    var scratch = initScratch(graph.nodeCount)
    var callerBuf: seq[int32]
    var calleeBuf: seq[int32]
    for rank, hit in hits:
      if hit.idx < 0 or hit.idx >= symbols.len: continue
      let sym = symbols[hit.idx]
      let nodeId = hit.idx.int32
      echo "  #", rank + 1, " [id=", sym.id, " cosine_i8=", formatFloat(hit.similarity, ffDecimal, 6),
        " score_i8=", hit.score, " ham96=", hit.hamming, "] ",
        (if sym.pkg.len > 0: sym.pkg & "." else: ""), sym.name, " — ", sym.signature

      graph.callers(nodeId, callerBuf)
      if callerBuf.len > 0:
        var names: seq[string] = @[]
        for c in callerBuf:
          if c >= 0 and c < symbols.len: names.add(symbols[c].name)
        echo "      callers: ", names.join(", ")

      graph.neighbors(nodeId, calleeBuf)
      if calleeBuf.len > 0:
        var names: seq[string] = @[]
        for c in calleeBuf:
          if c >= 0 and c < symbols.len: names.add(symbols[c].name)
        echo "      out: ", names.join(", ")

      let exp {.cursor.} = graph.traverseBFS(nodeId, scratch, maxDepth = max(0, depth))
      if exp.len > 1:
        var expNames: seq[string] = @[]
        for eid in exp:
          if eid != nodeId and eid >= 0 and eid < symbols.len:
            expNames.add(symbols[eid].name)
        echo "      expanded(d=", depth, "): ", expNames.join(", ")
  of "dump":
    if args.len < 2:
      echo "Uso: mbvm dump <arquivo.mbvm8k2>"
      quit(1)
    dumpDatabase(args[1])
  of "build":
    var targetDir = "."
    var outFile = "codebase.mbvm8k2"
    var i = 1
    while i < args.len:
      if args[i] == "-o" and i + 1 < args.len:
        outFile = args[i + 1]
        i += 2
      else:
        targetDir = args[i]
        inc i

    let t0 = getMonoTime()
    let engine = ingestNimDirectory(targetDir)
    saveMbvm8k2(outFile, engine.symbols, engine.graph)
    let elapsedMs = float((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    let fSize = getFileSize(outFile)

    echo "⚡ [MBVM-NIM] Código compilado e persistido com sucesso!"
    echo "  • Diretório fonte: ", targetDir
    echo "  • Arquivo binário gerado: ", outFile, " (", fSize, " bytes)"
    echo "  • Símbolos Totais Indexados: ", engine.symbols.len
    echo "  • Nós no Grafo CSR: ", engine.graph.nodeCount
    echo "  • Arestas no Grafo CSR: ", engine.graph.edgeCount
    echo "  • Tempo de compilação: ", formatFloat(elapsedMs, ffDecimal, 2), " ms"
  of "slice":
    if args.len < 2:
      echo "Uso: mbvm slice [banco.mbvm8k2] <simbolo> [profundidade]"
      quit(1)

    var dbPath = ""
    var explicitDb = false
    var symName = ""
    var depth = 2

    if args.len >= 3 and (args[1].endsWith(".mbvm8k2") or args[1].endsWith(".mbvmdb")):
      dbPath = args[1]
      explicitDb = true
      symName = args[2]
      if args.len >= 4: depth = parseIntOrQuit(args[3], "profundidade")
    else:
      symName = args[1]
      if args.len >= 3: depth = parseIntOrQuit(args[2], "profundidade")
      if fileExists("codebase.mbvm8k2"):
        dbPath = "codebase.mbvm8k2"

    let t0 = getMonoTime()
    let engine = loadEngine(dbPath, explicitDb)
    let res = engine.sliceResult(symName, maxDepth = depth)
    let elapsedMs = float((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    echo "⚡ [MBVM-NIM] Símbolo '", symName, "' fatiado em ", formatFloat(elapsedMs, ffDecimal, 4), " ms (", res.symbols.len, " símbolos encontrados)"
    echo formatSlice(res)
    if engine.findSymbolId(symName) == -1:
      printCandidates(engine, symName)
  of "slice-budget":
    if args.len < 2:
      echo "Uso: mbvm slice-budget [banco.mbvm8k2] <simbolo> [tokens]"
      quit(1)

    var dbPath = ""
    var explicitDb = false
    var symName = ""
    var budget = 400

    if args.len >= 3 and (args[1].endsWith(".mbvm8k2") or args[1].endsWith(".mbvmdb")):
      dbPath = args[1]
      explicitDb = true
      symName = args[2]
      if args.len >= 4: budget = parseIntOrQuit(args[3], "orçamento de tokens")
    else:
      symName = args[1]
      if args.len >= 3: budget = parseIntOrQuit(args[2], "orçamento de tokens")
      if fileExists("codebase.mbvm8k2"):
        dbPath = "codebase.mbvm8k2"

    if budget <= 0:
      # Explicit budget <= 0 is an error, never unbounded. Unbounded
      # slicing is the separate `slice` command.
      echo "Erro: orçamento de tokens deve ser positivo (recebido ", budget,
        "); para fatia sem teto use o comando slice"
      quit(1)

    let t0 = getMonoTime()
    let engine = loadEngine(dbPath, explicitDb)
    let res = engine.sliceBudgetResult(symName, budget)
    let elapsedMs = float((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    echo "⚡ [MBVM-NIM] Símbolo '", symName, "' fatiado por orçamento (", budget, " tokens) em ", formatFloat(elapsedMs, ffDecimal, 4), " ms (", res.symbols.len, " símbolos)"
    echo formatSlice(res)
    if engine.findSymbolId(symName) == -1:
      # No unbudgeted candidate signatures inside a budgeted command:
      # listing candidates is its own explicit, separately run command.
      echo "  Raiz exata não encontrada/ambígua. Rode separadamente: ",
        "mbvm candidates ",
        (if explicitDb: dbPath & " " else: ""), symName
  of "candidates":
    if args.len < 2:
      echo "Uso: mbvm candidates [banco.mbvm8k2] <trecho>"
      quit(1)
    var dbPath = ""
    var explicitDb = false
    var query = args[1]
    if args.len >= 3 and (args[1].endsWith(".mbvm8k2") or args[1].endsWith(".mbvmdb")):
      dbPath = args[1]
      explicitDb = true
      query = args[2]
    elif fileExists("codebase.mbvm8k2"):
      dbPath = "codebase.mbvm8k2"
    let engine = loadEngine(dbPath, explicitDb)
    let cands = engine.findFuzzyCandidates(query)
    echo "Candidatos fuzzy para '", query, "' (", cands.len,
      ", nenhum escolhido; use slice com nome exato/qualificado):"
    for c in cands:
      echo "  ", (if c.pkg.len > 0: c.pkg & "." else: ""), c.name,
        "  ", c.signature
  else:
    echo "Comando desconhecido: ", args[0]
    printHelp()
    quit(1)
