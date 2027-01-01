import std/[unittest, strutils]
import ../src/callgraph

proc edgesOf(files: seq[(string, string, string)]): (seq[ParsedSymbol], seq[seq[int32]], ResolveStats) =
  var syms: seq[ParsedSymbol] = @[]
  for (path, pkg, content) in files:
    syms.add(parseNimFile(path, pkg, content))
  let (adj, stats) = resolveEdges(syms)
  (syms, adj, stats)

suite "callgraph issue18":
  test "fixture leaf/root: 1 edge, forward and backward":
    let (syms, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc leaf(): int = 7\nproc root(): int =\n  leaf()\n")])
    check syms.len == 2
    check stats.edges == 1
    check adj[1] == @[0'i32]
    let (s2, adj2, _) = edgesOf(@[("a.nim", "a",
      "proc root(): int =\n  leaf()\nproc leaf(): int = 7\n")])
    check s2.len == 2
    check adj2[0] == @[1'i32]

  test "multiline signature and same-line body":
    let (syms, adj, _) = edgesOf(@[("a.nim", "a",
      "proc leaf(x: int): int = x\nproc root(\n    a: int,\n    b: int): int =\n  leaf(a + b)\n")])
    check syms.len == 2
    check "root(" in syms[1].signature
    check adj[1] == @[0'i32]
    check syms[1].lineStart == 2

  test "nim name normalization: first char case-sensitive":
    check normalizeNimName("leaf") == normalizeNimName("le_af")
    check normalizeNimName("leaf") == normalizeNimName("leAf")
    check normalizeNimName("Leaf") != normalizeNimName("leaf")
    let (_, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc myLeaf(): int = 1\nproc root(): int = my_leaf() + MyLeaf()\n")])
    check adj[1] == @[0'i32]
    check stats.unknown == 1

  test "comments and strings are not calls":
    let (_, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc leaf(): int = 1\nproc root(): int =\n  # leaf()\n  let s = \"leaf()\"\n  let t = \"\"\"leaf()\"\"\"\n  #[ leaf() ]#\n  2\n")])
    check stats.callSites == 0
    check adj[1].len == 0

  test "ambiguous homonyms invent no edge; qualified and same-module win":
    let files = @[
      ("a.nim", "a", "proc helper(): int = 1\nproc useA(): int = helper()\n"),
      ("b.nim", "b", "proc helper(): int = 2\n"),
      ("c.nim", "c", "proc useC(): int = helper()\nproc useQ(): int = b.helper()\n")]
    let (syms, adj, stats) = edgesOf(files)
    # syms: a.helper0 useA1 b.helper2 useC3 useQ4
    check adj[1] == @[0'i32]
    check adj[3].len == 0
    check stats.ambiguous == 1
    check adj[4] == @[2'i32]

  test "self recursion kept, duplicates deduped":
    let (_, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc f(n: int): int =\n  if n > 0: f(n - 1) + f(n - 2) else: 0\n")])
    check adj[0] == @[0'i32]
    check stats.edges == 1
    check stats.resolved == 2
