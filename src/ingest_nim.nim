## Pure Nim Code Ingestor and AST Analyzer for MBVM-DB
## Parses .nim files, extracts types, procs, funcs, templates, and call relationships,
## and compiles them into a native CSR graph and SlicerEngine without any external dependencies.

import std/[os, strutils, sequtils, tables]
import csr, slice

type
  NimSymbolKind* = enum
    SymProc
    SymFunc
    SymType
    SymTemplate
    SymMacro
    SymConst

  RawNimSymbol* = object
    kind*: NimSymbolKind
    name*: string
    pkg*: string
    filePath*: string
    signature*: string
    fields*: seq[string]
    outgoingCalls*: seq[string]

proc isIdentChar(c: char): bool {.inline.} =
  c.isAlphaNumeric or c == '_'

proc extractIdentAt(line: string, startPos: int): (string, int) =
  var i = startPos
  while i < line.len and line[i] in {' ', '\t', '*', '{', '.', '}'}:
    inc i
  let idStart = i
  while i < line.len and isIdentChar(line[i]):
    inc i
  if i > idStart:
    return (line[idStart ..< i], i)
  return ("", i)

proc extractCallsFromLine(line: string, knownNames: Table[string, int32]): seq[string] =
  result = @[]
  var i = 0
  while i < line.len:
    if line[i].isAlphaAscii or line[i] == '_':
      let idStart = i
      while i < line.len and isIdentChar(line[i]):
        inc i
      let token = line[idStart ..< i]
      # Check if followed by '(' or space (proc call)
      var j = i
      while j < line.len and line[j] in {' ', '\t'}: inc j
      if j < line.len and line[j] == '(':
        let lower = token.toLowerAscii
        if knownNames.hasKey(lower):
          result.add(token)
    else:
      inc i

proc parseNimSource*(filePath: string, content: string): seq[RawNimSymbol] =
  result = @[]
  let lines = content.splitLines()
  let relPkg = splitFile(filePath).name

  var inProc = false
  var curProc = RawNimSymbol()
  var inType = false
  var curType = RawNimSymbol()

  for line in lines:
    let stripped = line.strip()
    if stripped.len == 0 or stripped.startsWith("#"):
      continue

    # 1. Type declaration block
    if stripped == "type" or stripped.startsWith("type "):
      inType = true
      continue

    if inType:
      if line.len > 0 and not line[0].isSpaceAscii and not stripped.startsWith("type"):
        inType = false
      elif stripped.contains("= object") or stripped.contains("= ref object") or stripped.contains("= enum"):
        if curType.name.len > 0:
          result.add(curType)
        let (tName, _) = extractIdentAt(stripped, 0)
        curType = RawNimSymbol(
          kind: SymType,
          name: tName,
          pkg: relPkg,
          filePath: filePath,
          signature: stripped,
          fields: @[],
          outgoingCalls: @[]
        )
      elif curType.name.len > 0 and stripped.contains(":"):
        curType.fields.add(stripped)

    # 2. Proc / Func / Template declaration
    let isProcDecl = stripped.startsWith("proc ") or stripped.startsWith("func ") or 
                     stripped.startsWith("template ") or stripped.startsWith("macro ")
    
    if isProcDecl and stripped.contains("="):
      if inProc and curProc.name.len > 0:
        result.add(curProc)
      
      let k = if stripped.startsWith("func"): SymFunc
              elif stripped.startsWith("template"): SymTemplate
              elif stripped.startsWith("macro"): SymMacro
              else: SymProc
      
      let startOffset = if stripped.startsWith("template"): 8
                        elif stripped.startsWith("macro"): 5
                        elif stripped.startsWith("func"): 4
                        else: 4
      let (pName, _) = extractIdentAt(stripped, startOffset)
      
      # Extract signature
      var sig = stripped
      let eqIdx = stripped.find('=')
      if eqIdx > 0:
        sig = stripped[0 ..< eqIdx].strip()

      curProc = RawNimSymbol(
        kind: k,
        name: pName,
        pkg: relPkg,
        filePath: filePath,
        signature: sig,
        fields: @[],
        outgoingCalls: @[]
      )
      inProc = true
    elif inProc:
      # Check if end of proc (unindented line)
      if line.len > 0 and not line[0].isSpaceAscii and not stripped.startsWith("#"):
        if curProc.name.len > 0:
          result.add(curProc)
        inProc = false
        curProc = RawNimSymbol()
      else:
        # Collect potential calls
        let calls = extractCallsFromLine(stripped, initTable[string, int32]())
        for c in calls:
          if c != curProc.name: curProc.outgoingCalls.add(c)

  if inType and curType.name.len > 0:
    result.add(curType)
  if inProc and curProc.name.len > 0:
    result.add(curProc)

proc ingestNimDirectory*(rootDir: string): SlicerEngine =
  var rawSymbols: seq[RawNimSymbol] = @[]
  var nameToIdx = initTable[string, int32]()

  # 1. Walk directory and extract all Nim definitions
  for file in walkDirRec(rootDir):
    if file.endsWith(".nim") and not file.contains("nimcache") and not file.contains(".git"):
      try:
        let content = readFile(file)
        let syms = parseNimSource(file, content)
        for s in syms:
          if s.name.len > 0:
            let idx = int32(rawSymbols.len)
            rawSymbols.add(s)
            nameToIdx[s.name.toLowerAscii] = idx
      except CatchableError:
        discard

  # 2. Build SlicerEngine and CSR Graph
  result = initSlicerEngine(rawSymbols.len)
  var adj = newSeq[seq[GraphEdge]](rawSymbols.len)

  for i in 0 ..< rawSymbols.len:
    let r = rawSymbols[i]
    let kindStr = case r.kind
                  of SymProc: "proc"
                  of SymFunc: "func"
                  of SymType: "type"
                  of SymTemplate: "template"
                  of SymMacro: "macro"
                  of SymConst: "const"
    
    result.addSymbol(SymbolEntry(
      id: int32(i),
      name: r.name,
      pkg: r.pkg,
      kind: kindStr,
      signature: r.signature,
      fields: r.fields
    ))

    # Connect edges
    adj[i] = @[]
    for callName in r.outgoingCalls:
      let lower = callName.toLowerAscii
      if nameToIdx.hasKey(lower):
        let targetId = nameToIdx[lower]
        if targetId != int32(i):
          adj[i].add(GraphEdge(target: targetId, rel: RelCall))

    # Connect types referenced in fields
    for f in r.fields:
      for word in f.split({' ', ':', ',', '[', ']', '(', ')'}):
        let lower = word.strip().toLowerAscii
        if nameToIdx.hasKey(lower):
          let targetId = nameToIdx[lower]
          if targetId != int32(i):
            adj[i].add(GraphEdge(target: targetId, rel: RelComposition))

  result.graph = initCSRGraph(rawSymbols.len, adj)
