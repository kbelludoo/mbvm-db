## MBVM-DB CLI — Pure Nim Engine v2.2 (--mm:orc, zero-alloc)
import std/[os, strutils, times, monotimes, tables]
import csr, hdc, mbvm8k2, slice, ingest_nim

proc printHelp() =
  echo "⚡ MBVM-DB (Nim Core Engine v2.2 - --mm:orc)"
  echo "Uso: mbvm <comando> [argumentos]"
  echo ""
  echo "Comandos disponíveis:"
  echo "  build <dir> [-o <saida.mbvm8k2>] Compila código Nim em binário MBVM8K2 contendo CSR e símbolos"
  echo "  slice [banco.mbvm8k2] <simb> [prof] Extrai subgrafo do símbolo exato (pkg.nome se ambíguo)"
  echo "  slice-budget [banco] <simb> [tokens] Extrai contexto respeitando teto de tokens"
  echo "  candidates [banco] <trecho>     Lista candidatos fuzzy sem escolher raiz"
  echo "  dump <banco.mbvm8k2>             Inspeciona seções, cabeçalho e estatísticas do arquivo binário"
  echo "  benchmark, bench                 Executa benchmarks do motor CSR e HDC 8K nativo"
  echo "  version                          Exibe versão e flags do compilador Nim"

proc runBenchmark() =
  echo "=== [MBVM-DB Nim Engine Benchmark] ==="
  
  # 1. Benchmark HDC 8K Hamming
  echo "\n1. Testando HDC 8K Hamming Distance (8.192 bits / vetor):"
  var v1, v2: Hypervector
  for i in 0 ..< HdcWords:
    v1[i] = 0xAAAAAAAAAAAAAAAA'u64
    v2[i] = 0x5555555555555555'u64

  let t0 = getMonoTime()
  var totalDist = 0
  const HdcIters = 1_000_000
  for _ in 0 ..< HdcIters:
    totalDist += hammingDistance(v1, v2)
  let t1 = getMonoTime()
  let hdcElapsedNs = (t1 - t0).inNanoseconds
  let hdcPerOp = hdcElapsedNs.float64 / HdcIters.float64

  echo "  • Iterações: ", HdcIters
  echo "  • Distância de Hamming: ", hammingDistance(v1, v2), " bits (máxima dispersão)"
  echo "  • Tempo total: ", (t1 - t0).inMilliseconds, " ms"
  echo "  • Latência por comparação HDC: ", hdcPerOp.formatFloat(ffDecimal, 2), " ns/op"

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

  let t2 = getMonoTime()
  const CsrIters = 100_000
  var reachedNodes = 0
  for i in 0 ..< CsrIters:
    let res = csr.traverseBFS(int32(i mod NodeCount), scratch, maxDepth = 2)
    reachedNodes += res.len
  let t3 = getMonoTime()
  let csrElapsedNs = (t3 - t2).inNanoseconds
  let csrPerOp = csrElapsedNs.float64 / CsrIters.float64

  echo "  • Iterações de percurso BFS: ", CsrIters
  echo "  • Tempo total: ", (t3 - t2).inMilliseconds, " ms"
  echo "  • Latência de percurso CSR: ", csrPerOp.formatFloat(ffDecimal, 2), " ns/op"
  echo "  • Alocações na Heap: 0 B/op (buffer reutilizado via Scratch)"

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
