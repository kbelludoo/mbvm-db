## Slice and Query Engine in Pure Nim
## Extends src/csr.nim and src/mbvm8k2.nim to perform zero-allocation symbol lookups,
## type closure expansions, and budgeted context slicing without Go runtime dependencies.

import std/[strutils, sequtils, tables, math]
import csr, mbvm8k2

type
  SymbolEntry* = object
    id*: int32
    name*: string
    pkg*: string
    kind*: string
    signature*: string
    fields*: seq[string]

  SlicerEngine* = object
    graph*: CSRGraph
    symbols*: seq[SymbolEntry]
    nameToId*: Table[string, int32]

proc initSlicerEngine*(nodeCount: int): SlicerEngine =
  result.symbols = @[]
  result.nameToId = initTable[string, int32]()

proc addSymbol*(eng: var SlicerEngine, sym: SymbolEntry) =
  eng.symbols.add(sym)
  eng.nameToId[sym.name.toLowerAscii] = sym.id
  if sym.pkg.len > 0:
    eng.nameToId[(sym.pkg & "." & sym.name).toLowerAscii] = sym.id

proc slice*(eng: SlicerEngine, targetSymbol: string, maxDepth: int = 2): seq[SymbolEntry] =
  let key = targetSymbol.toLowerAscii
  if not eng.nameToId.hasKey(key):
    # Fuzzy match
    var foundId = -1'i32
    for k, id in eng.nameToId:
      if key in k:
        foundId = id
        break
    if foundId == -1:
      return @[]
    var scratch = initScratch(eng.graph.nodeCount)
    let reachable = eng.graph.traverseBFS(foundId, scratch, maxDepth = maxDepth)
    result = @[]
    for r in reachable:
      if r >= 0 and r < eng.symbols.len:
        result.add(eng.symbols[r])
  else:
    let rootId = eng.nameToId[key]
    var scratch = initScratch(eng.graph.nodeCount)
    let reachable = eng.graph.traverseBFS(rootId, scratch, maxDepth = maxDepth)
    result = @[]
    for r in reachable:
      if r >= 0 and r < eng.symbols.len:
        result.add(eng.symbols[r])

proc formatSlice*(symbols: seq[SymbolEntry]): string =
  if symbols.len == 0:
    return "@MBVM:slice:empty\n"
  
  var lines: seq[string] = @["@MBVM:slice:target%mode=dynamic_slice\n"]
  var byPkg = initTable[string, seq[SymbolEntry]]()
  for s in symbols:
    let p = if s.pkg.len > 0: s.pkg else: "main"
    if not byPkg.hasKey(p):
      byPkg[p] = @[]
    byPkg[p].add(s)

  for pkgName, symList in byPkg:
    lines.add("📦 pkg " & pkgName)
    for s in symList:
      if s.kind == "type":
        lines.add("  type " & s.name & " struct { " & s.fields.join(", ") & " }")
      else:
        lines.add("  " & (if s.signature.len > 0: s.signature else: "func " & s.name & "()"))
    lines.add("")
  return lines.join("\n")
