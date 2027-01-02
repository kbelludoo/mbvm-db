## MBVM-DB Lazy Reader (P0: abertura preguiçosa)
##
## Abre o arquivo MBVM8K2 via mmap e consulta direto dos ponteiros,
## sem materializar strings, símbolos ou grafo. Na abertura só varre
## os comprimentos para montar índices de offsets (ints, sem copiar
## texto) e um hash nome->id calculado sobre os bytes mapeados.
## SymbolEntry só é materializado para os nós que a consulta toca.

import std/[tables, strutils]
import csr, mbvm8k2, callgraph

type
  LazyDb* = object
    f: Mbvm8k2File
    base: uint
    strOffsets: seq[int32]   ## offset de cada string no pool (relativo à seção)
    strSecOff: uint
    symOffsets: seq[int32]   ## offset de cada registro de símbolo (relativo à seção)
    symSecOff: uint
    rowOffsets: ptr UncheckedArray[int32]
    colIndices: ptr UncheckedArray[int32]
    nodeCount*: int
    nameHash: Table[uint64, seq[int32]]  ## normalized name -> all ids
    qualHash: Table[uint64, seq[int32]]  ## normalized pkg.name -> all ids
    visitedStamp: seq[int32]
    stamp: int32

proc fnv1a(data: pointer, len: int): uint64 {.inline.} =
  result = 14695981039346656037'u64
  let p = cast[ptr UncheckedArray[byte]](data)
  for i in 0 ..< len:
    result = (result xor p[i].uint64) * 1099511628211'u64

proc fnv1a(s: string): uint64 {.inline.} =
  if s.len == 0: return 14695981039346656037'u64
  fnv1a(unsafeAddr s[0], s.len)

# Nim-normalized hashing/comparison directly over mapped bytes, same
# semantics as the eager engine (callgraph.normalizeNimName): first
# character case-sensitive, the rest ignores case and underscores.
proc fnvNormalized(h: uint64, data: pointer, len: int): uint64 =
  result = h
  let p = cast[ptr UncheckedArray[byte]](data)
  for i in 0 ..< len:
    var b = p[i]
    if i > 0:
      if b == byte('_'): continue
      if b >= byte('A') and b <= byte('Z'): b += 32
    result = (result xor b.uint64) * 1099511628211'u64

proc fnvNormalized(data: pointer, len: int): uint64 =
  fnvNormalized(14695981039346656037'u64, data, len)

proc equalNormalized(data: pointer, len: int, normalized: string): bool =
  ## Compare mapped bytes against an already-normalized query string.
  let p = cast[ptr UncheckedArray[byte]](data)
  var qi = 0
  for i in 0 ..< len:
    var b = p[i]
    if i > 0:
      if b == byte('_'): continue
      if b >= byte('A') and b <= byte('Z'): b += 32
    if qi >= normalized.len or byte(normalized[qi]) != b:
      return false
    inc qi
  qi == normalized.len

proc strView(db: LazyDb, idx: int32): tuple[p: pointer, len: int] {.inline.} =
  let off = db.base + db.strSecOff + db.strOffsets[idx].uint
  let l = cast[ptr uint32](off)[].int
  (cast[pointer](off + 4), l)

proc strCopy(db: LazyDb, idx: int32): string =
  let (p, l) = db.strView(idx)
  result = newString(l)
  if l > 0: copyMem(addr result[0], p, l)

proc openLazy*(path: string): LazyDb =
  result.f = openMbvm8k2(path)
  result.base = cast[uint](result.f.mf.mem)
  let secs = result.f.sections

  # Índice de offsets das strings: varre só os comprimentos.
  let strSec = secs[SecStrings.uint32]
  result.strSecOff = uint(strSec.offset)
  result.strOffsets = newSeqOfCap[int32](strSec.itemCount.int)
  var off = 0'u64
  for _ in 0 ..< strSec.itemCount.int:
    result.strOffsets.add off.int32
    let l = cast[ptr uint32](result.base + result.strSecOff + uint(off))[]
    off += 4 + l.uint64

  # Índice de offsets dos símbolos + hash nome->id sobre bytes mapeados.
  let symSec = secs[SecSymbols.uint32]
  result.symSecOff = uint(symSec.offset)
  result.symOffsets = newSeqOfCap[int32](symSec.itemCount.int)
  result.nameHash = initTable[uint64, seq[int32]](symSec.itemCount.int * 2)
  result.qualHash = initTable[uint64, seq[int32]](symSec.itemCount.int * 2)
  off = 0
  for _ in 0 ..< symSec.itemCount.int:
    result.symOffsets.add off.int32
    let rec = cast[ptr UncheckedArray[uint32]](
      result.base + result.symSecOff + uint(off))
    let id = cast[int32](rec[0])
    let (p, l) = result.strView(rec[1].int32)
    # Every homonym is indexed; none silently overwrites another.
    result.nameHash.mgetOrPut(fnvNormalized(p, l), @[]).add(id)
    let (pp, pl) = result.strView(rec[2].int32)
    if pl > 0:
      var h = fnvNormalized(pp, pl)
      h = (h xor byte('.').uint64) * 1099511628211'u64
      h = fnvNormalized(h, p, l)
      result.qualHash.mgetOrPut(h, @[]).add(id)
    off += (6 + rec[5].int).uint64 * 4

  # CSR direto do mmap, sem cópia.
  let offSec = secs[SecOutOffsets.uint32]
  result.nodeCount = offSec.itemCount.int - 1
  result.rowOffsets = cast[ptr UncheckedArray[int32]](
    result.base + uint(offSec.offset))
  let edgeSec = secs[SecOutEdges.uint32]
  result.colIndices = cast[ptr UncheckedArray[int32]](
    result.base + uint(edgeSec.offset))
  result.visitedStamp = newSeq[int32](result.nodeCount)

proc close*(db: var LazyDb) = db.f.close()

proc findId*(db: LazyDb, name: string): int32 =
  ## Same semantics as the eager findSymbolId: exact Nim-normalized match
  ## (first character case-sensitive, rest case/underscore-insensitive),
  ## optional pkg.name qualifier, and an ambiguous homonym/overload
  ## returns -1 instead of silently picking first or last.
  let parts = name.split('.')
  var ids: seq[int32]
  var wantPkg = ""
  var wantName: string
  if parts.len == 2:
    wantPkg = normalizeNimName(parts[0])
    wantName = normalizeNimName(parts[1])
    var h = fnv1a(wantPkg)
    h = (h xor byte('.').uint64) * 1099511628211'u64
    for c in wantName:
      h = (h xor byte(c).uint64) * 1099511628211'u64
    ids = db.qualHash.getOrDefault(h)
  elif parts.len == 1:
    wantName = normalizeNimName(name)
    ids = db.nameHash.getOrDefault(fnv1a(wantName))
  else:
    return -1
  var found = -1'i32
  var matches = 0
  for id in ids:
    if id < 0 or id.int >= db.symOffsets.len: continue
    let rec = cast[ptr UncheckedArray[uint32]](
      db.base + db.symSecOff + db.symOffsets[id].uint)
    let (p, l) = db.strView(rec[1].int32)
    if not equalNormalized(p, l, wantName): continue
    if wantPkg.len > 0:
      let (pp, pl) = db.strView(rec[2].int32)
      if not equalNormalized(pp, pl, wantPkg): continue
    inc matches
    found = id
  if matches != 1: -1'i32 else: found

proc symbolAt*(db: LazyDb, id: int32): SymbolEntry =
  let rec = cast[ptr UncheckedArray[uint32]](
    db.base + db.symSecOff + db.symOffsets[id].uint)
  result.id = cast[int32](rec[0])
  result.name = db.strCopy(rec[1].int32)
  result.pkg = db.strCopy(rec[2].int32)
  result.kind = db.strCopy(rec[3].int32)
  result.signature = db.strCopy(rec[4].int32)
  let fieldCount = rec[5].int
  result.fields = newSeqOfCap[string](fieldCount)
  for i in 0 ..< fieldCount:
    result.fields.add db.strCopy(rec[6 + i].int32)

proc sliceLazy*(db: var LazyDb, target: string, maxDepth: int = 2): seq[SymbolEntry] =
  let root = db.findId(target)
  if root < 0: return @[]
  inc db.stamp
  var queue = @[root]
  db.visitedStamp[root] = db.stamp
  var head = 0
  var depth = 0
  while head < queue.len and depth < maxDepth:
    let levelSize = queue.len - head
    for _ in 0 ..< levelSize:
      let curr = queue[head]; inc head
      for e in db.rowOffsets[curr] ..< db.rowOffsets[curr + 1]:
        let nb = db.colIndices[e]
        if db.visitedStamp[nb] != db.stamp:
          db.visitedStamp[nb] = db.stamp
          queue.add nb
    inc depth
  result = newSeqOfCap[SymbolEntry](queue.len)
  for id in queue:
    result.add db.symbolAt(id)
