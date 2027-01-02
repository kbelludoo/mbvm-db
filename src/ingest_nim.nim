## Pure Nim code ingestor for MBVM-DB (issue ai-coordination#18).
## Two passes: collect declarations from every file first, then resolve call
## sites against the complete table (forward calls included). Ambiguous
## homonyms create no edge. The message queue is NOT part of this module and
## is not replaced by it.

import std/[os, strutils, tables]
import csr, slice, mbvm8k2, callgraph
export callgraph

type
  NimSymbolKind* = enum
    SymProc, SymFunc, SymType, SymTemplate, SymMacro, SymConst

  RawNimSymbol* = object
    kind*: NimSymbolKind
    name*: string
    pkg*: string
    filePath*: string
    signature*: string
    fields*: seq[string]
    outgoingCalls*: seq[string]
    lineStart*: int
    lineEnd*: int

proc kindOf(s: string): NimSymbolKind =
  case s
  of "func": SymFunc
  of "template": SymTemplate
  of "macro": SymMacro
  of "type": SymType
  else: SymProc

proc parseNimSource*(filePath: string, content: string): seq[RawNimSymbol] =
  ## Single-file view kept for compatibility. Call names are unresolved here;
  ## use ingestNimDirectory / resolveEdges for the real graph.
  let pkg = splitFile(filePath).name
  for s in parseNimFile(filePath, pkg, content):
    var calls: seq[string] = @[]
    for c in s.calls: calls.add(c.name)
    result.add(RawNimSymbol(kind: kindOf(s.kind), name: s.name, pkg: s.pkg,
      filePath: s.filePath, signature: s.signature, fields: s.fields,
      outgoingCalls: calls, lineStart: s.lineStart, lineEnd: s.lineEnd))

proc ingestNimDirectory*(rootDir: string): SlicerEngine =
  var parsed: seq[ParsedSymbol] = @[]
  for file in walkDirRec(rootDir):
    if file.endsWith(".nim") and not file.contains("nimcache") and
       not file.contains(".git"):
      try:
        let pkg = splitFile(file).name
        parsed.add(parseNimFile(file, pkg, readFile(file)))
      except CatchableError:
        discard
  let (adjIds, stats) = resolveEdges(parsed)
  result = initSlicerEngine(parsed.len)
  result.coverage = stats
  result.coverageKnown = true
  result.sourcesKnown = true
  var adj = newSeq[seq[GraphEdge]](parsed.len)
  for i, s in parsed:
    result.addSymbol(SymbolEntry(id: int32(i), name: s.name, pkg: s.pkg,
      kind: s.kind, signature: s.signature, fields: s.fields))
    result.sources.add(SourceRef(filePath: s.filePath,
      lineStart: s.lineStart, lineEnd: s.lineEnd))
    for t in adjIds[i]:
      adj[i].add(GraphEdge(target: t, rel: RelCall))
    # type composition from field types, unambiguous only
    if s.kind == "type":
      var byKey = initTable[string, seq[int]]()
      for j, o in parsed:
        byKey.mgetOrPut(normalizeNimName(o.name), @[]).add(j)
      for f in s.fields:
        for word in f.split({' ', ':', ',', '[', ']', '(', ')', '*'}):
          let cands = byKey.getOrDefault(normalizeNimName(word.strip()))
          if cands.len == 1 and cands[0] != i:
            adj[i].add(GraphEdge(target: int32(cands[0]), rel: RelComposition))
  result.graph = initCSRGraph(parsed.len, adj)
