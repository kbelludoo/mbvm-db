## Two-pass Nim call-graph extraction (issue ai-coordination#18).
## Pass 1 collects declarations from every file; pass 2 resolves call sites
## against the complete symbol table, so forward calls work. Comments and
## string/char literals are blanked before scanning and never become calls.
## Ambiguous unqualified homonyms produce NO edge (inconclusive), never a
## guessed one. This is a lexical index, not semantic equivalence: coverage
## is reported so callers can label slices honestly.

import std/[strutils, tables, sets]

type
  CallSite* = object
    name*: string        ## callee as written
    qualifier*: string   ## module qualifier as written, "" if none
    line*: int

  ParsedSymbol* = object
    kind*: string        ## proc/func/template/macro/method/iterator/converter/type
    name*: string
    pkg*: string
    filePath*: string
    signature*: string
    fields*: seq[string]
    lineStart*: int
    lineEnd*: int
    calls*: seq[CallSite]

  ResolveStats* = object
    callSites*: int
    resolved*: int
    ambiguous*: int      ## homonyms with no qualifier/same-module winner
    unknown*: int        ## not in the ingested corpus (stdlib, locals, ...)
    edges*: int

proc normalizeNimName*(name: string): string =
  ## Nim style-insensitivity: first character is case-sensitive, the rest
  ## ignores case and underscores. `leaf`, `leAf`, `le_af` match; `Leaf` not.
  if name.len == 0: return ""
  result = $name[0]
  for i in 1 ..< name.len:
    if name[i] != '_':
      result.add(name[i].toLowerAscii)

proc blankNonCode*(content: string): string =
  ## Replace comments and literals with spaces, preserving length/newlines.
  result = content
  var i = 0
  let n = content.len
  proc blank(r: var string, a, b: int) =
    for k in a ..< min(b, r.len):
      if r[k] != '\n': r[k] = ' '
  while i < n:
    let c = content[i]
    if c == '#' and i + 1 < n and content[i + 1] == '[':
      var depth = 1; var j = i + 2
      while j < n and depth > 0:
        if content[j] == '#' and j + 1 < n and content[j + 1] == '[':
          inc depth; j += 2
        elif content[j] == ']' and j + 1 < n and content[j + 1] == '#':
          dec depth; j += 2
        else: inc j
      blank(result, i, j); i = j
    elif c == '#':
      var j = i
      while j < n and content[j] != '\n': inc j
      blank(result, i, j); i = j
    elif c == '"' and i + 2 < n and content[i + 1] == '"' and content[i + 2] == '"':
      var j = i + 3
      while j + 2 < n and not (content[j] == '"' and content[j + 1] == '"' and content[j + 2] == '"'):
        inc j
      j = min(n, j + 3)
      blank(result, i, j); i = j
    elif c == '"':
      var j = i + 1
      while j < n and content[j] != '"' and content[j] != '\n':
        if content[j] == '\\': inc j
        inc j
      j = min(n, j + 1)
      blank(result, i, j); i = j
    elif c == '\'':
      # char literal only when short and closed on the same line
      var j = i + 1
      if j < n and content[j] == '\\': j += 2
      elif j < n: inc j
      if j < n and content[j] == '\'':
        blank(result, i, j + 1); i = j + 1
      else:
        inc i
    else:
      inc i

proc indentOf(line: string): int =
  while result < line.len and line[result] == ' ': inc result
  if result < line.len and line[result] == '\t': result += 2

proc isIdentStart(c: char): bool = c.isAlphaAscii or c == '_'
proc isIdentChar(c: char): bool = c.isAlphaNumeric or c == '_'

proc readIdent(s: string, start: int): (string, int) =
  var i = start
  while i < s.len and s[i] in {' ', '\t'}: inc i
  if i < s.len and s[i] == '`':
    let close = s.find('`', i + 1)
    if close > i: return (s[i + 1 ..< close], close + 1)
  let a = i
  while i < s.len and isIdentChar(s[i]): inc i
  (s[a ..< i], i)

const declKinds = ["proc", "func", "template", "macro", "method", "iterator", "converter"]
const keywords = ["if", "elif", "else", "while", "for", "case", "when", "return",
  "result", "var", "let", "const", "type", "object", "enum", "ref", "ptr",
  "seq", "string", "int", "bool", "float", "char", "and", "or", "not", "in",
  "of", "is", "div", "mod", "shl", "shr", "xor", "nil", "true", "false",
  "echo", "len", "add", "new", "addr", "cast", "sizeof", "typeof", "defined",
  "assert", "doAssert", "raise", "try", "except", "finally", "discard",
  "break", "continue", "block", "defer", "yield", "import", "export",
  "include", "from", "as", "distinct", "tuple", "array", "openArray",
  "varargs", "auto", "void", "untyped", "typed", "static", "sink", "lent"]

proc extractCalls(text: string, lineNo: int, into: var seq[CallSite]) =
  var i = 0
  var prevIdent = ""
  var prevEnd = -1
  while i < text.len:
    if isIdentStart(text[i]) or text[i] == '`':
      let (tok, after) = readIdent(text, i)
      if tok.len == 0:
        i = after + 1; continue
      var j = after
      while j < text.len and text[j] in {' ', '\t'}: inc j
      if j < text.len and text[j] == '(' and tok notin keywords:
        var qual = ""
        # qualifier: prevIdent immediately before a dot before this token
        var k = i - 1
        while k >= 0 and text[k] in {' ', '\t'}: dec k
        if k >= 0 and text[k] == '.' and prevEnd == k:
          qual = prevIdent
        into.add(CallSite(name: tok, qualifier: qual, line: lineNo))
      prevIdent = tok; prevEnd = after; i = after
    else:
      inc i

proc parseNimFile*(filePath, pkg, content: string): seq[ParsedSymbol] =
  let code = blankNonCode(content)
  let lines = code.splitLines()
  var i = 0
  while i < lines.len:
    let line = lines[i]
    let stripped = line.strip()
    let ind = indentOf(line)
    var matched = ""
    for k in declKinds:
      if stripped.startsWith(k & " ") or stripped.startsWith(k & "\t"):
        matched = k; break
    if matched.len > 0:
      let (name, _) = readIdent(stripped, matched.len)
      if name.len == 0:
        inc i; continue
      # Accumulate a multiline signature until '=' at paren depth 0.
      # A bodyless forward declaration ends before the next top-level
      # statement/declaration (let/var/const/import/when/type/proc/...):
      # that line is never appended to the signature, its '=' is never
      # consumed, and calls in it are never attributed to the forward.
      var sigLines = @[stripped]
      var depth = 0
      var eqLine = -1
      var eqCol = -1
      var j = i
      var lastSigLine = i
      var stoppedAtDecl = false
      while j < lines.len:
        let l = lines[j]
        if j > i:
          let ls = l.strip()
          if ls.len == 0:
            if depth == 0:
              stoppedAtDecl = true
              break
          elif indentOf(l) <= ind and depth == 0:
            # Signature continuations at this indent start with a
            # punctuation/pragma token, never with a bare identifier:
            # `): int =`, `: int =`, `{.inline.} =`, `= body`.
            # Effect annotations are the identifier exception.
            let (firstWord, _) = readIdent(ls, 0)
            const sigKeywords = ["raises", "tags", "forbids"]
            if ls[0] notin {')', ']', '}', ',', ':', '{', '='} and
               firstWord notin sigKeywords:
              stoppedAtDecl = true
              break
          sigLines.add(ls)
          lastSigLine = j
        var c = 0
        while c < l.len:
          case l[c]
          of '(', '[': inc depth
          of ')', ']': dec depth
          of '=':
            if depth == 0 and eqLine < 0 and
               not (c + 1 < l.len and l[c + 1] == '=') and
               not (c > 0 and l[c - 1] in {'=', '<', '>', '!'}):
              eqLine = j; eqCol = c
          else: discard
          inc c
        if eqLine >= 0: break
        inc j
        if j - i > 40: break
      var sym = ParsedSymbol(kind: matched, name: name, pkg: pkg,
        filePath: filePath, lineStart: i + 1, lineEnd: i + 1)
      if eqLine >= 0:
        # Signature is exactly the lines up to the '=' column; a default
        # value '=' inside the parameters cannot truncate it either.
        var parts: seq[string] = @[]
        for k in i ..< eqLine:
          parts.add(lines[k].strip())
        parts.add(lines[eqLine][0 ..< eqCol].strip())
        sym.signature = parts.join(" ").strip()
        sym.lineEnd = eqLine + 1
        # same-line body after '='
        let rest = lines[eqLine][eqCol + 1 .. ^1]
        if rest.strip().len > 0:
          extractCalls(rest, eqLine + 1, sym.calls)
        var b = eqLine + 1
        while b < lines.len:
          let bl = lines[b]
          if bl.strip().len == 0:
            inc b; continue
          if indentOf(bl) <= ind: break
          extractCalls(bl, b + 1, sym.calls)
          sym.lineEnd = b + 1
          inc b
        result.add(sym)
        i = max(b, i + 1)
        continue
      else:
        # Forward declaration without body: still a symbol. Its signature
        # and lineEnd cover only its own lines, never the next statement.
        sym.signature = sigLines.join(" ")
        sym.lineEnd = lastSigLine + 1
        result.add(sym)
        i = if stoppedAtDecl: j else: max(j, i + 1)
        continue
    if stripped == "type" or stripped.startsWith("type "):
      # type block: indented `Name* = object/enum/ref object/distinct`
      var b = i + 1
      var cur = ParsedSymbol()
      var has = false
      while b < lines.len:
        let bl = lines[b]
        if bl.strip().len == 0:
          inc b; continue
        if indentOf(bl) <= ind: break
        let bs = bl.strip()
        if bs.contains("= object") or bs.contains("= ref object") or
           bs.contains("= enum") or bs.contains("= distinct") or
           bs.contains("= tuple"):
          if has: result.add(cur)
          let (tname, _) = readIdent(bs, 0)
          cur = ParsedSymbol(kind: "type", name: tname, pkg: pkg,
            filePath: filePath, signature: bs, lineStart: b + 1, lineEnd: b + 1)
          has = tname.len > 0
        elif has and bs.contains(":"):
          cur.fields.add(bs)
          cur.lineEnd = b + 1
        inc b
      if has: result.add(cur)
      i = max(b, i + 1)
      continue
    inc i

proc resolveEdges*(symbols: seq[ParsedSymbol]):
    tuple[adj: seq[seq[int32]], stats: ResolveStats] =
  ## Pass 2. Edge = caller -> callee, deduplicated, self-recursion kept.
  var byKey = initTable[string, seq[int]]()
  for idx, s in symbols:
    byKey.mgetOrPut(normalizeNimName(s.name), @[]).add(idx)
  result.adj = newSeq[seq[int32]](symbols.len)
  for idx, s in symbols:
    var seen = initHashSet[int32]()
    for call in s.calls:
      inc result.stats.callSites
      let cands = byKey.getOrDefault(normalizeNimName(call.name))
      if cands.len == 0:
        inc result.stats.unknown
        continue
      # Conservative: without semantic overload resolution, only an
      # unequivocal single candidate may become an edge. Multiple
      # overloads/homonyms in the qualified or same module are ambiguous.
      var chosen: seq[int] = @[]
      if call.qualifier.len > 0:
        let q = normalizeNimName(call.qualifier)
        for c in cands:
          if normalizeNimName(symbols[c].pkg) == q: chosen.add(c)
        if chosen.len == 0:
          inc result.stats.unknown
          continue
      else:
        for c in cands:
          if symbols[c].pkg == s.pkg: chosen.add(c)
        if chosen.len == 0 and cands.len == 1:
          chosen = cands
      if chosen.len != 1:
        inc result.stats.ambiguous
        continue
      inc result.stats.resolved
      let c = chosen[0]
      if int32(c) notin seen:
        seen.incl(int32(c))
        result.adj[idx].add(int32(c))
        inc result.stats.edges

