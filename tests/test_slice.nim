## Slice and Query Engine Unit Tests
import std/[unittest, strutils]
import ../src/csr, ../src/slice, ../src/mbvm8k2

suite "MBVM Slice Engine Tests":
  test "Direct and fuzzy symbol slice":
    var eng = initSlicerEngine(3)
    eng.addSymbol(SymbolEntry(
      id: 0,
      name: "initServer",
      pkg: "net",
      kind: "proc",
      signature: "proc initServer*(port: int): Server",
      fields: @[]
    ))
    eng.addSymbol(SymbolEntry(
      id: 1,
      name: "handleRequest",
      pkg: "net",
      kind: "proc",
      signature: "proc handleRequest*(req: Request)",
      fields: @[]
    ))
    eng.addSymbol(SymbolEntry(
      id: 2,
      name: "Server",
      pkg: "net",
      kind: "type",
      signature: "type Server* = object",
      fields: @["port: int", "active: bool"]
    ))

    var adj = newSeq[seq[GraphEdge]](3)
    adj[0] = @[GraphEdge(target: 2, rel: RelComposition), GraphEdge(target: 1, rel: RelCall)]
    adj[1] = @[]
    adj[2] = @[]
    eng.graph = initCSRGraph(3, adj)

    # 1. Exact match
    let resExact = eng.slice("initServer", maxDepth = 1)
    check resExact.len == 3 # root + 2 neighbors

    # 2. Package qualified match
    let resPkg = eng.slice("net.handleRequest", maxDepth = 1)
    check resPkg.len == 1
    check resPkg[0].name == "handleRequest"

    # 3. Fuzzy match
    let resFuzzy = eng.slice("server", maxDepth = 1)
    check resFuzzy.len >= 1

    # 4. Budget slice
    let resBudget = eng.sliceBudget("initServer", tokenBudget = 30)
    check resBudget.len >= 1
    check resBudget.len <= 3

    # 5. Format check
    let formatted = formatSlice(resExact)
    check "@MBVM:slice:target" in formatted
    check "initServer" in formatted
    check "Server struct" in formatted
