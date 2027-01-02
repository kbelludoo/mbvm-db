## MBVM8K2 Binary Container Codec in pure Nim
## Follows wire rules: 128-byte header, CRC32C, Little-Endian, 8-byte aligned sections.
## Supports zero-copy memory-mapped reading and zero-allocation traversal.

import std/[memfiles, streams, tables]
import csr, hdc, vector_quant

const
  MagicMBVM8K2* = ['M', 'B', 'V', 'M', '8', 'K', '2', '\0']
  HeaderSize* = 128

type
  Mbvm8k2Header* {.packed.} = object
    magic*: array[8, char]
    major*: uint16
    minor*: uint16
    headerSize*: uint32
    flags*: uint32
    sectionCount*: uint32
    directoryOffset*: uint64
    fileLength*: uint64
    symbolCount*: uint64
    fileSha256*: array[32, uint8]
    producerFingerprint*: array[32, uint8]
    reserved*: array[16, uint8]

  SectionType* = enum
    SecStrings = 1
    SecSymbols = 2
    SecOutOffsets = 3
    SecOutEdges = 4
    SecInOffsets = 5
    SecInEdgeIds = 6
    SecBytecode = 7
    SecHDC = 8
    SecEmbeddings = 9
    SecTernary = 10
    SecIVF = 11

  SectionEntry* {.packed.} = object
    id*: uint32
    flags*: uint32
    offset*: uint64
    length*: uint64
    itemCount*: uint64
    itemWidth*: uint32
    reservedA*: uint32
    crc32c*: uint32
    reservedB*: uint32

  SymbolEntry* = object
    id*: int32
    name*: string
    pkg*: string
    kind*: string
    signature*: string
    fields*: seq[string]

  AssociativeData* = object
    hdcVectors*: seq[Hypervector]
    binFilters*: seq[Binary768]
    int8Embeddings*: seq[Int8Vec768]
    ternaryWeights*: seq[byte]
    ivfCentroids*: seq[Binary768]
    ivfOffsets*: seq[int32]
    ivfPostings*: seq[int32]

  Mbvm8k2File* = object
    mf*: MemFile
    header*: ptr Mbvm8k2Header
    sections*: Table[uint32, SectionEntry]

# --- CRC32C (Castagnoli 0x82F63B78) ---

proc crc32c*(data: openArray[byte], initial: uint32 = 0): uint32 =
  var c = initial xor 0xFFFF_FFFF'u32
  for b in data:
    c = c xor b.uint32
    for _ in 0 ..< 8:
      if (c and 1'u32) != 0:
        c = (c shr 1) xor 0x82F6_3B78'u32
      else:
        c = c shr 1
  return c xor 0xFFFF_FFFF'u32

# --- File Reading / MMAP ---

proc validateSectionShape(entry: SectionEntry) =
  ## Check lengths used by later allocations/copyMem before converting counts
  ## to native integers. Variable-size records need their own parser checks.
  var fixedWidth = 0'u64
  var minWidth = 0'u64
  if entry.id == SecStrings.uint32:
    minWidth = 4
  elif entry.id == SecSymbols.uint32:
    minWidth = 24
  elif entry.id == SecOutOffsets.uint32 or entry.id == SecInOffsets.uint32:
    fixedWidth = 4
  elif entry.id == SecOutEdges.uint32 or entry.id == SecInEdgeIds.uint32:
    fixedWidth = 5
  elif entry.id == SecHDC.uint32:
    fixedWidth = sizeof(Hypervector).uint64
  elif entry.id == SecEmbeddings.uint32:
    fixedWidth = (sizeof(Binary768) + sizeof(Int8Vec768)).uint64
  elif entry.id == SecIVF.uint32 and entry.length < 8:
    raise newException(ValueError, "Seção IVF menor que o cabeçalho")
  if fixedWidth > 0:
    if entry.itemWidth.uint64 != fixedWidth or
        entry.length mod fixedWidth != 0 or
        entry.itemCount != entry.length div fixedWidth:
      raise newException(ValueError, "Tamanho de seção fixa MBVM8K2 inválido")
  if minWidth > 0 and entry.itemCount > entry.length div minWidth:
    raise newException(ValueError, "Contagem de registros MBVM8K2 inválida")

proc openMbvm8k2*(filePath: string): Mbvm8k2File =
  result.mf = memfiles.open(filePath, mode = fmRead)
  try:
    if result.mf.size < HeaderSize:
      raise newException(IOError, "Arquivo menor que o cabeçalho MBVM8K2")

    result.header = cast[ptr Mbvm8k2Header](result.mf.mem)
    if result.header.magic != MagicMBVM8K2:
      raise newException(ValueError, "Magic inválido no arquivo MBVM8K2")
    if result.header.major != 2:
      raise newException(ValueError, "Versão maior incompatível (esperado 2)")
    let fileLen = result.mf.size.uint64
    if result.header.headerSize != HeaderSize.uint32 or
        result.header.fileLength != fileLen:
      raise newException(ValueError, "Tamanho de cabeçalho/arquivo MBVM8K2 inválido")

    let dirOffset = result.header.directoryOffset
    let secCount = result.header.sectionCount.uint64
    let entrySize = sizeof(SectionEntry).uint64
    if dirOffset < HeaderSize.uint64 or dirOffset > fileLen or
        dirOffset mod 8'u64 != 0 or
        secCount > (fileLen - dirOffset) div entrySize:
      raise newException(ValueError, "Diretório MBVM8K2 fora dos limites")
    # v2.0/v2.1 currently have at most 11 known sections. Allow extensions,
    # but bound the directory before allocation and pairwise overlap checks.
    if secCount > 256'u64:
      raise newException(ValueError, "Quantidade de seções MBVM8K2 excede o limite")

    result.sections = initTable[uint32, SectionEntry]()
    for i in 0 ..< secCount.int:
      let pos = dirOffset + i.uint64 * entrySize
      let entry = cast[ptr SectionEntry](cast[uint](result.mf.mem) + uint(pos))[]
      if entry.offset < HeaderSize.uint64 or entry.offset > dirOffset or
          entry.offset mod 8'u64 != 0 or entry.length > dirOffset - entry.offset:
        raise newException(ValueError, "Seção MBVM8K2 fora dos limites")
      if result.sections.hasKey(entry.id):
        raise newException(ValueError, "Identificador de seção MBVM8K2 duplicado")
      if entry.length > 0:
        for prior in result.sections.values:
          if prior.length > 0 and entry.offset < prior.offset + prior.length and
              prior.offset < entry.offset + entry.length:
            raise newException(ValueError, "Seções MBVM8K2 sobrepostas")
      validateSectionShape(entry)
      result.sections[entry.id] = entry
  except CatchableError:
    result.mf.close()
    raise

proc close*(f: var Mbvm8k2File) =
  if f.mf.mem != nil:
    f.mf.close()
    f.mf.mem = nil

# --- Deserialization ---

proc loadMbvm8k2*(filePath: string): tuple[symbols: seq[SymbolEntry], graph: CSRGraph] =
  var f = openMbvm8k2(filePath)
  defer: f.close()

  let baseAddr = cast[uint](f.mf.mem)

  # 1. Read Strings Table
  var stringPool: seq[string] = @[]
  if f.sections.hasKey(SecStrings.uint32):
    let sec = f.sections[SecStrings.uint32]
    var offset = baseAddr + uint(sec.offset)
    let endOffset = offset + uint(sec.length)
    if sec.itemCount > 0:
      stringPool = newSeqOfCap[string](sec.itemCount.int)
      while offset < endOffset and stringPool.len < sec.itemCount.int:
        let strLen = cast[ptr uint32](offset)[]
        offset += 4
        var s = newString(strLen.int)
        if strLen > 0:
          copyMem(addr s[0], cast[pointer](offset), strLen.int)
          offset += strLen
        stringPool.add(s)

  # 2. Read Symbols
  var symbols: seq[SymbolEntry] = @[]
  if f.sections.hasKey(SecSymbols.uint32):
    let sec = f.sections[SecSymbols.uint32]
    var offset = baseAddr + uint(sec.offset)
    let endOffset = offset + uint(sec.length)
    symbols = newSeqOfCap[SymbolEntry](sec.itemCount.int)
    while offset < endOffset and symbols.len < sec.itemCount.int:
      let symId = cast[ptr int32](offset)[]
      offset += 4
      let nameIdx = cast[ptr uint32](offset)[].int
      offset += 4
      let pkgIdx = cast[ptr uint32](offset)[].int
      offset += 4
      let kindIdx = cast[ptr uint32](offset)[].int
      offset += 4
      let sigIdx = cast[ptr uint32](offset)[].int
      offset += 4
      let fieldCount = cast[ptr uint32](offset)[].int
      offset += 4
      var fields: seq[string] = @[]
      for _ in 0 ..< fieldCount:
        let fIdx = cast[ptr uint32](offset)[].int
        offset += 4
        if fIdx >= 0 and fIdx < stringPool.len:
          fields.add(stringPool[fIdx])
        else:
          fields.add("")

      let name = if nameIdx >= 0 and nameIdx < stringPool.len: stringPool[nameIdx] else: ""
      let pkg = if pkgIdx >= 0 and pkgIdx < stringPool.len: stringPool[pkgIdx] else: ""
      let kind = if kindIdx >= 0 and kindIdx < stringPool.len: stringPool[kindIdx] else: ""
      let sig = if sigIdx >= 0 and sigIdx < stringPool.len: stringPool[sigIdx] else: ""

      symbols.add(SymbolEntry(
        id: symId,
        name: name,
        pkg: pkg,
        kind: kind,
        signature: sig,
        fields: fields
      ))

  # 3. Read CSR rowOffsets
  var rowOffsets: seq[int32] = @[]
  var nodeCount = 0
  if f.sections.hasKey(SecOutOffsets.uint32):
    let sec = f.sections[SecOutOffsets.uint32]
    let count = sec.itemCount.int
    rowOffsets = newSeq[int32](count)
    if count > 0:
      copyMem(addr rowOffsets[0], cast[pointer](baseAddr + uint(sec.offset)), count * sizeof(int32))
      nodeCount = count - 1

  # 4. Read CSR colIndices & relTypes
  var colIndices: seq[int32] = @[]
  var relTypes: seq[RelationType] = @[]
  var edgeCount = 0
  if f.sections.hasKey(SecOutEdges.uint32):
    let sec = f.sections[SecOutEdges.uint32]
    edgeCount = sec.itemCount.int
    colIndices = newSeq[int32](edgeCount)
    relTypes = newSeq[RelationType](edgeCount)
    let edgeBase = baseAddr + uint(sec.offset)
    if edgeCount > 0:
      copyMem(addr colIndices[0], cast[pointer](edgeBase), edgeCount * sizeof(int32))
      let relOffset = edgeBase + uint(edgeCount * sizeof(int32))
      copyMem(addr relTypes[0], cast[pointer](relOffset), edgeCount * sizeof(uint8))

  var graph = CSRGraph(
    rowOffsets: rowOffsets,
    colIndices: colIndices,
    relTypes: relTypes,
    nodeCount: nodeCount,
    edgeCount: edgeCount
  )

  # 5. Read Reverse CSR (SecInOffsets / SecInEdgeIds) if present, else rebuild
  if f.sections.hasKey(SecInOffsets.uint32) and f.sections.hasKey(SecInEdgeIds.uint32):
    let inOffSec = f.sections[SecInOffsets.uint32]
    let inCount = inOffSec.itemCount.int
    var inRowOffsets = newSeq[int32](inCount)
    if inCount > 0:
      copyMem(addr inRowOffsets[0], cast[pointer](baseAddr + uint(inOffSec.offset)), inCount * sizeof(int32))
    let inEdgeSec = f.sections[SecInEdgeIds.uint32]
    let inEdgeCount = inEdgeSec.itemCount.int
    var inColIndices = newSeq[int32](inEdgeCount)
    var inRelTypes = newSeq[RelationType](inEdgeCount)
    let inEdgeBase = baseAddr + uint(inEdgeSec.offset)
    if inEdgeCount > 0:
      copyMem(addr inColIndices[0], cast[pointer](inEdgeBase), inEdgeCount * sizeof(int32))
      let inRelOffset = inEdgeBase + uint(inEdgeCount * sizeof(int32))
      copyMem(addr inRelTypes[0], cast[pointer](inRelOffset), inEdgeCount * sizeof(uint8))
    graph.inRowOffsets = inRowOffsets
    graph.inColIndices = inColIndices
    graph.inRelTypes = inRelTypes
  else:
    buildReverseCSR(graph)

  return (symbols, graph)

# --- Serialization ---

proc saveMbvm8k2*(filePath: string, symbols: openArray[SymbolEntry], graph: CSRGraph) =
  var fs = newFileStream(filePath, fmWrite)
  if fs == nil:
    raise newException(IOError, "Não foi possível abrir o arquivo para escrita: " & filePath)
  defer: fs.close()

  # 1. Deduplicate & Intern Strings
  var stringTable = initTable[string, uint32]()
  var stringPool: seq[string] = @[]

  proc intern(s: string): uint32 =
    if stringTable.hasKey(s):
      return stringTable[s]
    let idx = stringPool.len.uint32
    stringTable[s] = idx
    stringPool.add(s)
    return idx

  # Pre-intern symbols
  var symbolData: seq[uint32] = @[] # Packed representation
  for sym in symbols:
    let nIdx = intern(sym.name)
    let pIdx = intern(sym.pkg)
    let kIdx = intern(sym.kind)
    let sIdx = intern(sym.signature)
    var fieldIndices: seq[uint32] = @[]
    for f in sym.fields:
      fieldIndices.add(intern(f))

    symbolData.add(cast[uint32](sym.id))
    symbolData.add(nIdx)
    symbolData.add(pIdx)
    symbolData.add(kIdx)
    symbolData.add(sIdx)
    symbolData.add(fieldIndices.len.uint32)
    for fi in fieldIndices:
      symbolData.add(fi)

  # Placeholder Header
  var header = Mbvm8k2Header()
  header.magic = MagicMBVM8K2
  header.major = 2
  header.minor = 0
  header.headerSize = HeaderSize
  header.symbolCount = symbols.len.uint64
  let fp = "MBVM-DB Nim Core v2.2 (ORC)"
  for i in 0 ..< min(32, fp.len):
    header.producerFingerprint[i] = uint8(fp[i])

  fs.writeData(addr header, HeaderSize)

  var sections: seq[SectionEntry] = @[]

  proc writePaddedSection(secId: SectionType, data: openArray[byte], itemCount: int, itemWidth: int) =
    let pos = fs.getPosition().uint64
    var crc = crc32c(data)
    if data.len > 0:
      fs.writeData(unsafeAddr data[0], data.len)

    # 8-byte alignment padding
    let pad = (8 - (data.len mod 8)) mod 8
    if pad > 0:
      var zeros: array[8, byte]
      fs.writeData(addr zeros[0], pad)

    sections.add(SectionEntry(
      id: secId.uint32,
      flags: 0,
      offset: pos,
      length: data.len.uint64,
      itemCount: itemCount.uint64,
      itemWidth: itemWidth.uint32,
      reservedA: 0,
      crc32c: crc,
      reservedB: 0
    ))

  # Section 1: Strings
  var strBytes: seq[byte] = @[]
  for s in stringPool:
    let l = s.len.uint32
    let lBytes = cast[array[4, byte]](l)
    for b in lBytes: strBytes.add(b)
    for c in s: strBytes.add(byte(c))
  writePaddedSection(SecStrings, strBytes, stringPool.len, 0)

  # Section 2: Symbols
  var symBytes = newSeq[byte](symbolData.len * 4)
  if symbolData.len > 0:
    copyMem(addr symBytes[0], addr symbolData[0], symBytes.len)
  writePaddedSection(SecSymbols, symBytes, symbols.len, 0)

  # Section 3: CSR OutOffsets
  var offsetBytes = newSeq[byte](graph.rowOffsets.len * 4)
  if graph.rowOffsets.len > 0:
    copyMem(addr offsetBytes[0], unsafeAddr graph.rowOffsets[0], offsetBytes.len)
  writePaddedSection(SecOutOffsets, offsetBytes, graph.rowOffsets.len, 4)

  # Section 4: CSR OutEdges (colIndices + relTypes)
  var edgeBytes = newSeq[byte](graph.colIndices.len * 4 + graph.relTypes.len)
  if graph.colIndices.len > 0:
    copyMem(addr edgeBytes[0], unsafeAddr graph.colIndices[0], graph.colIndices.len * 4)
    copyMem(addr edgeBytes[graph.colIndices.len * 4], unsafeAddr graph.relTypes[0], graph.relTypes.len)
  writePaddedSection(SecOutEdges, edgeBytes, graph.edgeCount, 5)

  # Sections 5 & 6: Reverse CSR (inRowOffsets + inColIndices + inRelTypes)
  var revGraph: CSRGraph
  let hasRev = graph.inRowOffsets.len == graph.nodeCount + 1 and graph.inColIndices.len == graph.inRelTypes.len
  if not hasRev and graph.nodeCount > 0:
    revGraph = graph
    buildReverseCSR(revGraph)
  proc writeRev(rg: CSRGraph) =
    var inOffsetBytes = newSeq[byte](rg.inRowOffsets.len * 4)
    if rg.inRowOffsets.len > 0:
      copyMem(addr inOffsetBytes[0], unsafeAddr rg.inRowOffsets[0], inOffsetBytes.len)
    writePaddedSection(SecInOffsets, inOffsetBytes, rg.inRowOffsets.len, 4)

    var inEdgeBytes = newSeq[byte](rg.inColIndices.len * 4 + rg.inRelTypes.len)
    if rg.inColIndices.len > 0:
      copyMem(addr inEdgeBytes[0], unsafeAddr rg.inColIndices[0], rg.inColIndices.len * 4)
      copyMem(addr inEdgeBytes[rg.inColIndices.len * 4], unsafeAddr rg.inRelTypes[0], rg.inRelTypes.len)
    writePaddedSection(SecInEdgeIds, inEdgeBytes, rg.inColIndices.len, 5)
  if hasRev:
    writeRev(graph)
  else:
    writeRev(revGraph)

  # Write Section Directory
  let dirOffset = fs.getPosition().uint64
  for sec in sections:
    var s = sec
    fs.writeData(addr s, sizeof(s))

  let totalLen = fs.getPosition().uint64

  # Update Header
  header.sectionCount = sections.len.uint32
  header.directoryOffset = dirOffset
  header.fileLength = totalLen
  fs.setPosition(0)
  fs.writeData(addr header, HeaderSize)

# --- Associative / Hybrid Serialization (SecHDC, SecEmbeddings, SecTernary, SecIVF) ---

proc buildBinaryIvf*(vectors: openArray[Binary768], clusterCount: int = 8):
    tuple[centroids: seq[Binary768], offsets: seq[int32], postings: seq[int32]] =
  ## Deterministic Hamming IVF builder: picks evenly spaced medoid seeds and
  ## assigns each binary vector to its nearest centroid.
  let n = vectors.len
  if n == 0:
    return (@[], @[0'i32], @[])
  let k = max(1, min(clusterCount, n))
  var centroids = newSeq[Binary768](k)
  for c in 0 ..< k:
    let srcIdx = (c * n) div k
    centroids[c] = vectors[srcIdx]

  var buckets = newSeq[seq[int32]](k)
  for i in 0 ..< n:
    var bestC = 0
    var bestD = EmbDim + 1
    for c in 0 ..< k:
      let d = hamming768(vectors[i], centroids[c])
      if d < bestD:
        bestD = d
        bestC = c
    buckets[bestC].add(i.int32)

  var offsets = newSeq[int32](k + 1)
  var postings = newSeqOfCap[int32](n)
  for c in 0 ..< k:
    offsets[c] = postings.len.int32
    for idx in buckets[c]:
      postings.add(idx)
  offsets[k] = postings.len.int32
  result = (centroids, offsets, postings)

proc saveMbvm8k2Associative*(
  filePath: string,
  symbols: openArray[SymbolEntry],
  graph: CSRGraph,
  assoc: AssociativeData
) =
  ## Saves full hybrid MBVM8K2 file including CSR forward+reverse and associative sections.
  var fs = newFileStream(filePath, fmWrite)
  if fs == nil:
    raise newException(IOError, "Não foi possível abrir o arquivo para escrita: " & filePath)
  defer: fs.close()

  var stringTable = initTable[string, uint32]()
  var stringPool: seq[string] = @[]
  proc intern(s: string): uint32 =
    if stringTable.hasKey(s): return stringTable[s]
    let idx = stringPool.len.uint32
    stringTable[s] = idx
    stringPool.add(s)
    idx

  var symbolData: seq[uint32] = @[]
  for sym in symbols:
    let nIdx = intern(sym.name)
    let pIdx = intern(sym.pkg)
    let kIdx = intern(sym.kind)
    let sIdx = intern(sym.signature)
    var fieldIndices: seq[uint32] = @[]
    for f in sym.fields: fieldIndices.add(intern(f))
    symbolData.add(cast[uint32](sym.id))
    symbolData.add(nIdx)
    symbolData.add(pIdx)
    symbolData.add(kIdx)
    symbolData.add(sIdx)
    symbolData.add(fieldIndices.len.uint32)
    for fi in fieldIndices: symbolData.add(fi)

  var header = Mbvm8k2Header()
  header.magic = MagicMBVM8K2
  header.major = 2
  header.minor = 1
  header.headerSize = HeaderSize
  header.symbolCount = symbols.len.uint64
  let fp = "MBVM-DB Hybrid v2.1 (ORC)"
  for i in 0 ..< min(32, fp.len):
    header.producerFingerprint[i] = uint8(fp[i])
  fs.writeData(addr header, HeaderSize)

  var sections: seq[SectionEntry] = @[]
  proc writePaddedSection(secId: SectionType, data: openArray[byte], itemCount: int, itemWidth: int) =
    let pos = fs.getPosition().uint64
    let crc = crc32c(data)
    if data.len > 0:
      fs.writeData(unsafeAddr data[0], data.len)
    let pad = (8 - (data.len mod 8)) mod 8
    if pad > 0:
      var zeros: array[8, byte]
      fs.writeData(addr zeros[0], pad)
    sections.add(SectionEntry(
      id: secId.uint32, flags: 0, offset: pos, length: data.len.uint64,
      itemCount: itemCount.uint64, itemWidth: itemWidth.uint32,
      reservedA: 0, crc32c: crc, reservedB: 0
    ))

  # 1: Strings
  var strBytes: seq[byte] = @[]
  for s in stringPool:
    let l = s.len.uint32
    let lBytes = cast[array[4, byte]](l)
    for b in lBytes: strBytes.add(b)
    for c in s: strBytes.add(byte(c))
  writePaddedSection(SecStrings, strBytes, stringPool.len, 0)

  # 2: Symbols
  var symBytes = newSeq[byte](symbolData.len * 4)
  if symbolData.len > 0:
    copyMem(addr symBytes[0], addr symbolData[0], symBytes.len)
  writePaddedSection(SecSymbols, symBytes, symbols.len, 0)

  # 3: OutOffsets
  var offsetBytes = newSeq[byte](graph.rowOffsets.len * 4)
  if graph.rowOffsets.len > 0:
    copyMem(addr offsetBytes[0], unsafeAddr graph.rowOffsets[0], offsetBytes.len)
  writePaddedSection(SecOutOffsets, offsetBytes, graph.rowOffsets.len, 4)

  # 4: OutEdges
  var edgeBytes = newSeq[byte](graph.colIndices.len * 4 + graph.relTypes.len)
  if graph.colIndices.len > 0:
    copyMem(addr edgeBytes[0], unsafeAddr graph.colIndices[0], graph.colIndices.len * 4)
    copyMem(addr edgeBytes[graph.colIndices.len * 4], unsafeAddr graph.relTypes[0], graph.relTypes.len)
  writePaddedSection(SecOutEdges, edgeBytes, graph.edgeCount, 5)

  # 5 & 6: Reverse CSR
  var revGraph: CSRGraph
  let hasRev = graph.inRowOffsets.len == graph.nodeCount + 1 and graph.inColIndices.len == graph.inRelTypes.len
  if not hasRev and graph.nodeCount > 0:
    revGraph = graph
    buildReverseCSR(revGraph)
  proc writeRev(rg: CSRGraph) =
    var inOffsetBytes = newSeq[byte](rg.inRowOffsets.len * 4)
    if rg.inRowOffsets.len > 0:
      copyMem(addr inOffsetBytes[0], unsafeAddr rg.inRowOffsets[0], inOffsetBytes.len)
    writePaddedSection(SecInOffsets, inOffsetBytes, rg.inRowOffsets.len, 4)
    var inEdgeBytes = newSeq[byte](rg.inColIndices.len * 4 + rg.inRelTypes.len)
    if rg.inColIndices.len > 0:
      copyMem(addr inEdgeBytes[0], unsafeAddr rg.inColIndices[0], rg.inColIndices.len * 4)
      copyMem(addr inEdgeBytes[rg.inColIndices.len * 4], unsafeAddr rg.inRelTypes[0], rg.inRelTypes.len)
    writePaddedSection(SecInEdgeIds, inEdgeBytes, rg.inColIndices.len, 5)
  if hasRev:
    writeRev(graph)
  else:
    writeRev(revGraph)

  # 8: SecHDC (Hypervector 1024 B each)
  if assoc.hdcVectors.len > 0:
    var hdcBytes = newSeq[byte](assoc.hdcVectors.len * sizeof(Hypervector))
    copyMem(addr hdcBytes[0], unsafeAddr assoc.hdcVectors[0], hdcBytes.len)
    writePaddedSection(SecHDC, hdcBytes, assoc.hdcVectors.len, sizeof(Hypervector))

  # 9: SecEmbeddings (Binary768 96 B + Int8Vec768 768 B per symbol = 864 B stride)
  let embCount = min(assoc.binFilters.len, assoc.int8Embeddings.len)
  if embCount > 0:
    let binBytes = embCount * sizeof(Binary768)
    let i8Bytes = embCount * sizeof(Int8Vec768)
    var embBytes = newSeq[byte](binBytes + i8Bytes)
    copyMem(addr embBytes[0], unsafeAddr assoc.binFilters[0], binBytes)
    copyMem(addr embBytes[binBytes], unsafeAddr assoc.int8Embeddings[0], i8Bytes)
    writePaddedSection(SecEmbeddings, embBytes, embCount, sizeof(Binary768) + sizeof(Int8Vec768))

  # 10: SecTernary (serialized shared encoder weights)
  if assoc.ternaryWeights.len > 0:
    writePaddedSection(SecTernary, assoc.ternaryWeights, 1, assoc.ternaryWeights.len)

  # 11: SecIVF (clusterCount uint32, postingCount uint32, centroids, offsets, postings)
  if assoc.ivfCentroids.len > 0:
    let cCount = assoc.ivfCentroids.len.uint32
    let pCount = assoc.ivfPostings.len.uint32
    let centBytes = assoc.ivfCentroids.len * sizeof(Binary768)
    let offBytes = assoc.ivfOffsets.len * sizeof(int32)
    let postBytes = assoc.ivfPostings.len * sizeof(int32)
    var ivfBytes = newSeq[byte](8 + centBytes + offBytes + postBytes)
    copyMem(addr ivfBytes[0], unsafeAddr cCount, 4)
    copyMem(addr ivfBytes[4], unsafeAddr pCount, 4)
    var cursor = 8
    copyMem(addr ivfBytes[cursor], unsafeAddr assoc.ivfCentroids[0], centBytes)
    cursor += centBytes
    if offBytes > 0:
      copyMem(addr ivfBytes[cursor], unsafeAddr assoc.ivfOffsets[0], offBytes)
      cursor += offBytes
    if postBytes > 0:
      copyMem(addr ivfBytes[cursor], unsafeAddr assoc.ivfPostings[0], postBytes)
    writePaddedSection(SecIVF, ivfBytes, assoc.ivfCentroids.len, sizeof(Binary768))

  let dirOffset = fs.getPosition().uint64
  for sec in sections:
    var s = sec
    fs.writeData(addr s, sizeof(s))
  let totalLen = fs.getPosition().uint64
  header.sectionCount = sections.len.uint32
  header.directoryOffset = dirOffset
  header.fileLength = totalLen
  fs.setPosition(0)
  fs.writeData(addr header, HeaderSize)

proc loadMbvm8k2Associative*(filePath: string):
    tuple[symbols: seq[SymbolEntry], graph: CSRGraph, assoc: AssociativeData] =
  let base = loadMbvm8k2(filePath)
  result.symbols = base.symbols
  result.graph = base.graph

  var f = openMbvm8k2(filePath)
  defer: f.close()
  let baseAddr = cast[uint](f.mf.mem)

  if f.sections.hasKey(SecHDC.uint32):
    let sec = f.sections[SecHDC.uint32]
    let cnt = sec.itemCount.int
    result.assoc.hdcVectors = newSeq[Hypervector](cnt)
    if cnt > 0:
      copyMem(addr result.assoc.hdcVectors[0], cast[pointer](baseAddr + uint(sec.offset)), cnt * sizeof(Hypervector))

  if f.sections.hasKey(SecEmbeddings.uint32):
    let sec = f.sections[SecEmbeddings.uint32]
    let cnt = sec.itemCount.int
    result.assoc.binFilters = newSeq[Binary768](cnt)
    result.assoc.int8Embeddings = newSeq[Int8Vec768](cnt)
    if cnt > 0:
      let p = baseAddr + uint(sec.offset)
      let binBytes = cnt * sizeof(Binary768)
      copyMem(addr result.assoc.binFilters[0], cast[pointer](p), binBytes)
      copyMem(addr result.assoc.int8Embeddings[0], cast[pointer](p + uint(binBytes)), cnt * sizeof(Int8Vec768))

  if f.sections.hasKey(SecTernary.uint32):
    let sec = f.sections[SecTernary.uint32]
    let sz = sec.length.int
    result.assoc.ternaryWeights = newSeq[byte](sz)
    if sz > 0:
      copyMem(addr result.assoc.ternaryWeights[0], cast[pointer](baseAddr + uint(sec.offset)), sz)

  if f.sections.hasKey(SecIVF.uint32):
    let sec = f.sections[SecIVF.uint32]
    if sec.length >= 8:
      let p = baseAddr + uint(sec.offset)
      var cCount, pCount: uint32
      copyMem(addr cCount, cast[pointer](p), 4)
      copyMem(addr pCount, cast[pointer](p + 4), 4)
      var cur = p + 8
      result.assoc.ivfCentroids = newSeq[Binary768](cCount.int)
      let centBytes = cCount.int * sizeof(Binary768)
      if centBytes > 0:
        copyMem(addr result.assoc.ivfCentroids[0], cast[pointer](cur), centBytes)
        cur += uint(centBytes)
      result.assoc.ivfOffsets = newSeq[int32](cCount.int + 1)
      let offBytes = (cCount.int + 1) * sizeof(int32)
      if offBytes > 0:
        copyMem(addr result.assoc.ivfOffsets[0], cast[pointer](cur), offBytes)
        cur += uint(offBytes)
      result.assoc.ivfPostings = newSeq[int32](pCount.int)
      let postBytes = pCount.int * sizeof(int32)
      if postBytes > 0:
        copyMem(addr result.assoc.ivfPostings[0], cast[pointer](cur), postBytes)
