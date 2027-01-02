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


  test "true forward declaration does not consume next proc":
    let (syms, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc leaf(x: int): int\nproc root(): int = leaf(7)\nproc leaf(x: int): int = x + 1\n")])
    check syms.len == 3
    check syms[0].name == "leaf"
    check syms[0].calls.len == 0
    check syms[1].name == "root"
    check syms[1].lineStart == 2
    check syms[2].name == "leaf"
    # root calls leaf, but forward+definition are two candidates: ambiguous
    check adj[1].len == 0
    check stats.ambiguous == 1
    check stats.resolved == 0

  test "forward before top-level let: signature and lineEnd stay clean":
    # Dot oracle fixture: executes leaf(top) == 10 in real Nim.
    let (syms, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc leaf(x: int): int\nlet top = 9\n" &
      "proc root(): int = leaf(top)\nproc leaf(x: int): int = x + 1\n")])
    check syms.len == 4 - 1  # leaf fwd, root, leaf def; let is no symbol
    check syms[0].signature == "proc leaf(x: int): int"
    check "let" notin syms[0].signature
    check syms[0].lineStart == 1
    check syms[0].lineEnd == 1
    check syms[0].calls.len == 0
    check syms[1].name == "root"
    check syms[1].lineStart == 3
    # root -> leaf is ambiguous (forward + definition): no invented edge
    check adj[1].len == 0
    check stats.ambiguous == 1

  test "forward signature never contains next proc or its body":
    let (syms, _, _) = edgesOf(@[("a.nim", "a",
      "proc leaf(x: int): int\nproc root(): int = leaf(7)\n")])
    check syms.len == 2
    check syms[0].signature == "proc leaf(x: int): int"
    check "root" notin syms[0].signature
    check syms[0].lineEnd == 1
    check syms[1].lineStart == 2

  test "global call after forward is not attributed to the forward":
    let (syms, adj, stats) = edgesOf(@[("a.nim", "a",
      "proc leaf(x: int): int\nlet top = leaf(9)\n" &
      "proc leaf(x: int): int = x + 1\n")])
    check syms.len == 2
    check syms[0].signature == "proc leaf(x: int): int"
    check syms[0].lineEnd == 1
    check syms[0].calls.len == 0
    check stats.callSites == 0
    check adj[0].len == 0

  test "forward stops at var/const/import/when/type top-level lines":
    for stopLine in ["var top = 9", "const top = 9", "import std/os",
                     "when true: discard", "type Top = int"]:
      let (syms, _, _) = edgesOf(@[("a.nim", "a",
        "proc leaf(x: int): int\n" & stopLine & "\n" &
        "proc root(): int = 1\n")])
      check syms[0].signature == "proc leaf(x: int): int"
      check syms[0].lineEnd == 1
      check syms[0].calls.len == 0

  test "multiline forward signature keeps only its own lines":
    let (syms, _, _) = edgesOf(@[("a.nim", "a",
      "proc leaf(\n    x: int): int\nlet top = 9\n" &
      "proc root(): int = 1\n")])
    check syms[0].signature == "proc leaf( x: int): int"
    check syms[0].lineStart == 1
    check syms[0].lineEnd == 2
    check syms[1].name == "root"
    check syms[1].lineStart == 4

  test "same-module and qualified overloads are ambiguous, no edge":
    let files = @[
      ("a.nim", "a", "proc helper(x: int): int = x\nproc helper(x: string): int = x.len\nproc useA(): int = helper(1)\n"),
      ("c.nim", "c", "proc useQ(): int = a.helper(1)\nproc useU(): int = helper(1)\n")]
    let (syms, adj, stats) = edgesOf(files)
    check syms.len == 5
    check adj[2].len == 0
    check adj[3].len == 0
    check adj[4].len == 0
    check stats.ambiguous == 3
    check stats.resolved == 0
    check stats.edges == 0
