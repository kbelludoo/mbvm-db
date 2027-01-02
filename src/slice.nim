## Slice and query engine in pure Nim (issue ai-coordination#18).
## Slices are a lexical index view, NOT semantic equivalence: every result
## carries coverage (resolved/ambiguous/unknown call sites) and source
## path+lines so callers can fetch authorized excerpts and label honestly.
## sliceBudget never exceeds its estimated-token ceiling: if even the root
## does not fit, the result is empty and truncated=true.

import std/[strutils, tables]
import csr, mbvm8k2, callgraph
export mbvm8k2, callgraph

type
  SourceRef* = object
    filePath*: string
    lineStart*: int
    lineEnd*: int

  SlicerEngine* = object
    graph*: CSRGraph
    symbols*: seq[SymbolEntry]
    sources*: seq[SourceRef]      ## parallel to symbols; may be shorter when loaded from disk
    nameToId*: Table[string, int32]
    nameCounts*: Table[string, int]
    coverage*: ResolveStats
    coverageKnown*: bool   ## false when loaded from the persisted format,
                           ## which stores no coverage: unknown is not zero
    sourcesKnown*: bool    ## false when loaded: wire format has no paths

  SliceResult* = object
    symbols*: seq[SymbolEntry]
    sources*: seq[SourceRef]
    estimatedTokens*: int
    budget*: int                  ## 0 = unbounded slice()
    truncated*: bool
    coverage*: ResolveStats
    coverageKnown*: bool
    sourcesKnown*: bool

proc initSlicerEngine*(nodeCount: int): SlicerEngine =
  result.symbols = @[]
  result.sources = @[]
  result.nameToId = initTable[string, int32]()
  result.nameCounts = initTable[string, int]()

proc addSymbol*(eng: var SlicerEngine, sym: SymbolEntry) =
  eng.symbols.add(sym)
  let key = normalizeNimName(sym.name)
  eng.nameCounts[key] = eng.nameCounts.getOrDefault(key) + 1
  if key notin eng.nameToId:
    eng.nameToId[key] = sym.id
  if sym.pkg.len > 0:
    let qkey = normalizeNimName(sym.pkg) & "." & key
    eng.nameCounts[qkey] = eng.nameCounts.getOrDefault(qkey) + 1
    if qkey notin eng.nameToId:
      eng.nameToId[qkey] = sym.id

proc buildEngineFromLoaded*(loaded: tuple[symbols: seq[SymbolEntry], graph: CSRGraph]): SlicerEngine =
  ## The persisted MBVM8K2 format (unchanged) stores symbols and graph
  ## only: coverage and source paths are unknown after load, never zero
  ## or invented. coverageKnown/sourcesKnown stay false.
  result = initSlicerEngine(loaded.symbols.len)
  result.graph = loaded.graph
  for sym in loaded.symbols:
    result.addSymbol(sym)

proc findSymbolId*(eng: SlicerEngine, targetSymbol: string): int32 =
  ## Exact Nim-normalized match only. No fuzzy substring guessing: a wrong
  ## root silently poisons the whole slice.
  let parts = targetSymbol.split('.')
  var key: string
  if parts.len == 2:
    key = normalizeNimName(parts[0]) & "." & normalizeNimName(parts[1])
  elif parts.len == 1:
    key = normalizeNimName(targetSymbol)
  else:
    return -1'i32
  # Ambiguous root (overloads/homonyms) never picks first or last.
  if eng.nameCounts.getOrDefault(key) != 1:
    return -1'i32
  eng.nameToId.getOrDefault(key, -1'i32)

proc findFuzzyCandidates*(eng: SlicerEngine, query: string): seq[SymbolEntry] =
  ## Explicit fuzzy search, kept from the pre-exact-lookup behaviour as a
  ## candidate list only: substring match (case/underscore-insensitive)
  ## over name and pkg.name. It never chooses a root; the caller picks an
  ## exact (possibly qualified) name from the candidates and slices that.
  ## Ambiguous homonyms all appear, in stored order.
  var q = ""
  for c in query:
    if c != '_': q.add(c.toLowerAscii)
  if q.len == 0: return
  for sym in eng.symbols:
    var hay = ""
    for c in sym.pkg & "." & sym.name:
      if c != '_': hay.add(c.toLowerAscii)
    if q in hay:
      result.add(sym)

proc estimateTokens*(sym: SymbolEntry): int =
  var chars = sym.name.len + sym.signature.len + sym.pkg.len + 20
  for f in sym.fields:
    chars += f.len + 4
  max(5, chars div 4)

proc sliceResult*(eng: SlicerEngine, targetSymbol: string,
                  maxDepth: int = 2, tokenBudget: int = 0): SliceResult =
  result.budget = tokenBudget
  result.coverage = eng.coverage
  result.coverageKnown = eng.coverageKnown
  result.sourcesKnown = eng.sourcesKnown
  if tokenBudget < 0:
    # A negative explicit budget is never unbounded: empty, truncated.
    # tokenBudget == 0 stays the internal unbounded slice() sentinel.
    result.truncated = true
    return
  let rootId = eng.findSymbolId(targetSymbol)
  if rootId == -1:
    result.truncated = tokenBudget > 0
    return
  if tokenBudget > 0 and rootId >= 0 and rootId < eng.symbols.len and
     estimateTokens(eng.symbols[rootId]) > tokenBudget:
    # Root does not fit: empty even if a smaller descendant would.
    result.truncated = true
    return
  var scratch = initScratch(eng.graph.nodeCount)
  let reachable {.cursor.} = eng.graph.traverseBFS(rootId, scratch, maxDepth = maxDepth)
  for r in reachable:
    if r < 0 or r >= eng.symbols.len: continue
    let sym = eng.symbols[r]
    let cost = estimateTokens(sym)
    if tokenBudget > 0 and result.estimatedTokens + cost > tokenBudget:
      result.truncated = true
      continue
    result.symbols.add(sym)
    result.sources.add(
      if r < eng.sources.len: eng.sources[r] else: SourceRef())
    result.estimatedTokens += cost

proc slice*(eng: SlicerEngine, targetSymbol: string, maxDepth: int = 2): seq[SymbolEntry] =
  eng.sliceResult(targetSymbol, maxDepth).symbols

proc sliceBudgetResult*(eng: SlicerEngine, targetSymbol: string,
                        tokenBudget: int): SliceResult =
  ## Explicit-budget entry point: budget <= 0 is rejected as an empty,
  ## truncated result, never silently unbounded. Unbounded slicing is
  ## only slice()/sliceResult(tokenBudget = 0).
  if tokenBudget <= 0:
    result.budget = tokenBudget
    result.coverage = eng.coverage
    result.coverageKnown = eng.coverageKnown
    result.sourcesKnown = eng.sourcesKnown
    result.truncated = true
    return
  eng.sliceResult(targetSymbol, maxDepth = 3, tokenBudget = tokenBudget)

proc sliceBudget*(eng: SlicerEngine, targetSymbol: string, tokenBudget: int = 400): seq[SymbolEntry] =
  eng.sliceBudgetResult(targetSymbol, tokenBudget).symbols

proc coverageLabel(res: SliceResult): string =
  if res.coverageKnown:
    "coverage=lexical resolved=" & $res.coverage.resolved &
      " ambiguous=" & $res.coverage.ambiguous &
      " unknown=" & $res.coverage.unknown
  else:
    # Persisted format carries no coverage: unknown, not resolved=0.
    "coverage=unknown"

proc sourceLabel(res: SliceResult): string =
  if res.sourcesKnown: "source=known" else: "source=unknown"

proc formatSlice*(res: SliceResult): string =
  if res.symbols.len == 0:
    return "@MBVM:slice:empty " & coverageLabel(res) &
      " " & sourceLabel(res) &
      " budget=" & $res.budget &
      " truncated=" & $res.truncated & "\n"
  var lines = @["@MBVM:slice:target%mode=dynamic_slice " &
    coverageLabel(res) &
    " " & sourceLabel(res) &
    " est_tokens=" & $res.estimatedTokens &
    " budget=" & $res.budget &
    " truncated=" & $res.truncated]
  for i, s in res.symbols:
    let src = if i < res.sources.len and res.sources[i].filePath.len > 0:
                " @" & res.sources[i].filePath & ":" &
                  $res.sources[i].lineStart & "-" & $res.sources[i].lineEnd
              else: ""
    if s.kind == "type":
      lines.add("  type " & s.name & " struct { " & s.fields.join(", ") & " }" & src)
    else:
      lines.add("  " & (if s.signature.len > 0: s.signature
                          else: "proc " & s.name & "()") & src)
  lines.join("\n") & "\n"

proc formatSlice*(symbols: seq[SymbolEntry]): string =
  formatSlice(SliceResult(symbols: symbols))

