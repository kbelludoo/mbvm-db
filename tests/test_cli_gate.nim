## CLI/API budget gate tests (issue ai-coordination#18, Dot review
## 8294581302): explicit budget <= 0 is never unbounded, invalid budget
## is a clear error, budgeted slice prints no unbudgeted candidate
## signatures, and an explicitly requested missing database fails
## without falling back to local sources/DB. slice() stays unbounded.
import std/[unittest, os, osproc, strutils, tempfiles]
import ../src/csr, ../src/slice, ../src/mbvm8k2

proc gateEngine(): SlicerEngine =
  result = initSlicerEngine(3)
  result.addSymbol(SymbolEntry(id: 0, name: "root", pkg: "a", kind: "proc",
    signature: "proc root*(): int", fields: @[]))
  result.addSymbol(SymbolEntry(id: 1, name: "helper", pkg: "a", kind: "proc",
    signature: "proc helper*(x: int): int", fields: @[]))
  result.addSymbol(SymbolEntry(id: 2, name: "helper", pkg: "b", kind: "proc",
    signature: "proc helper*(y: string): int", fields: @[]))
  var adj = newSeq[seq[GraphEdge]](3)
  adj[0] = @[GraphEdge(target: 1, rel: RelCall)]
  result.graph = initCSRGraph(3, adj)

suite "MBVM budget gate API":
  test "explicit budget <= 0 empty truncated, slice unbounded":
    let eng = gateEngine()
    check eng.slice("root").len == 2
    check eng.sliceResult("root", tokenBudget = 0).symbols.len == 2
    for b in [0, -1, -400]:
      let r = eng.sliceBudgetResult("root", b)
      check r.symbols.len == 0
      check r.truncated
      check r.budget == b
      check eng.sliceBudget("root", tokenBudget = b).len == 0
    let neg = eng.sliceResult("root", tokenBudget = -1)
    check neg.symbols.len == 0
    check neg.truncated
    let ok = eng.sliceBudgetResult("root", 400)
    check ok.symbols.len == 2
    check ok.estimatedTokens <= 400

suite "MBVM budget gate CLI":
  test "synthetic db positives and negatives":
    let root = createTempDir("mbvm_cli_gate_", "")
    defer: removeDir(root)
    createDir(root / "fixture")
    writeFile(root / "fixture" / "a.nim",
      "proc helper*(x: int): int =\n  x + 1\n\n" &
      "proc root*(): int =\n  helper(1)\n")
    writeFile(root / "fixture" / "b.nim",
      "proc helper*(y: string): int =\n  y.len\n")
    var bin = getEnv("MBVM_BIN")
    if bin.len == 0:
      bin = root / "mbvm"
      let src = currentSourcePath().parentDir.parentDir / "src" / "mbvm.nim"
      let (outp, code) = execCmdEx("nim c --hints:off --warnings:off -o:" &
        quoteShell(bin) & " " & quoteShell(src))
      check code == 0
      if code != 0: echo outp
    let db = root / "local.mbvm8k2"
    proc run(args: string): tuple[outp: string, code: int] =
      let r = execCmdEx(quoteShell(bin) & " " & args, workingDir = root)
      (r.output, r.exitCode)
    # positive: build + unbounded slice + budgeted slice + candidates
    var r = run("build fixture -o local.mbvm8k2")
    check r.code == 0
    check fileExists(db)
    r = run("slice local.mbvm8k2 root 2")
    check r.code == 0
    check "root" in r.outp
    r = run("slice-budget local.mbvm8k2 root 400")
    check r.code == 0
    check "budget=400" in r.outp
    r = run("candidates local.mbvm8k2 helper")
    check r.code == 0
    check "helper" in r.outp
    # negative: explicit budget 0 / -1 / abc
    for b in ["0", "-1"]:
      r = run("slice-budget local.mbvm8k2 root " & b)
      check r.code != 0
      check "positivo" in r.outp
      check "est_tokens" notin r.outp
    r = run("slice-budget local.mbvm8k2 root abc")
    check r.code != 0
    check "inválido" in r.outp
    check "stack" notin r.outp.toLowerAscii
    check "Traceback" notin r.outp
    # negative: ambiguous root with budget 1 prints no signatures,
    # only the separate candidates instruction
    r = run("slice-budget local.mbvm8k2 helper 1")
    check r.code == 0
    check "candidates" in r.outp
    check "proc helper" notin r.outp
    # An implicit default database is present and works; explicitly naming
    # a missing DB must fail, never silently use this other corpus.
    copyFile(db, root / "codebase.mbvm8k2")
    r = run("slice root 2")
    check r.code == 0
    check "proc root" in r.outp
    # Negative: explicitly requested missing db, no local fallback.
    for cmd in ["slice missing.mbvm8k2 root 2",
                "slice-budget missing.mbvm8k2 root 400",
                "candidates missing.mbvm8k2 root"]:
      r = run(cmd)
      check r.code != 0
      check "não encontrado" in r.outp
      check "proc root" notin r.outp
