import std/[os, unittest]
import ../src/[csr, mbvm8k2, slice, lazy]

suite "lazy reader":
  test "slice preguiçoso igual ao slice materializado":
    var symbols: seq[SymbolEntry] = @[]
    var adj = newSeq[seq[GraphEdge]](5)
    for i in 0 ..< 5:
      symbols.add SymbolEntry(id: i.int32, name: "sym" & $i, pkg: "pkg",
        kind: "proc", signature: "proc sym" & $i & "()", fields: @["f" & $i])
    adj[0] = @[GraphEdge(target: 1, rel: RelDependency),
               GraphEdge(target: 2, rel: RelCall)]
    adj[1] = @[GraphEdge(target: 3, rel: RelDependency)]
    adj[2] = @[GraphEdge(target: 3, rel: RelDependency),
               GraphEdge(target: 4, rel: RelCall)]
    let path = getTempDir() / "test_lazy.mbvm8k2"
    saveMbvm8k2(path, symbols, initCSRGraph(5, adj))

    let eng = buildEngineFromLoaded(loadMbvm8k2(path))
    let expected = eng.slice("sym0", maxDepth = 2)

    var db = openLazy(path)
    defer: db.close()
    check db.nodeCount == 5
    check db.findId("sym3") == 3
    check db.findId("inexistente") == -1
    let got = db.sliceLazy("sym0", maxDepth = 2)
    check got.len == expected.len
    for i in 0 ..< got.len:
      check got[i].id == expected[i].id
      check got[i].name == expected[i].name
      check got[i].signature == expected[i].signature
      check got[i].fields == expected[i].fields
    # segunda consulta reutiliza o stamp sem vazar visitados
    check db.sliceLazy("sym4", maxDepth = 2).len == 1
