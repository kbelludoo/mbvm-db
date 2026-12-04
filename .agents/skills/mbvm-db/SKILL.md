---
name: mbvm-db
description: >-
  Query, inspect, and slice Nim codebases, AST, and protocol definitions using MBVM-DB to achieve 90%+ token reduction.
  Use this skill whenever the user mentions mbvm-db, slicing code, inspecting codebase architecture, or finding procs/types
  instead of searching the web or reading raw files.
---

# MBVM-DB Context Engine Skill (Pure Nim Engine)

MBVM-DB (Micro-Bytecode Virtual Machine Database) is the high-performance context engine for codebases and protocol schemas.
It indexes Nim AST into compressed binary databases (`codebase.mbvm8k2`) to allow ultra-fast subgraph slicing (sub-millisecond) with 90-99% token reduction compared to reading entire source files.

> [!IMPORTANT]
> **NEVER search the web** when `mbvm-db` is mentioned. `mbvm` is the local binary CLI tool (`mbvm.exe`) in this project.
> Always use `mbvm slice` rather than reading raw heavy files or packages.

---

## Available Commands & Usage

Run these commands using the terminal (`run_command`):

### 1. Context Slicing (Primary AI Workflow)
Extracts a minimal sub-graph of symbols, types, and dependencies around a target symbol:
```powershell
.\mbvm.exe slice codebase.mbvm8k2 <symbol_or_proc> [depth]
```
* **depth**: Default is `2` (traverses callers/callees/types 2 hops away).
* If `codebase.mbvm8k2` does not exist yet, pass `src` as the target or run without DB path to auto-index:
  ```powershell
  .\mbvm.exe slice <symbol_or_proc> [depth]
  ```

### 2. Token-Budgeted Slicing
Extracts a subgraph constrained strictly under a token ceiling to eliminate noise:
```powershell
.\mbvm.exe slice-budget codebase.mbvm8k2 <symbol> [token_budget]
```
* Example: `.\mbvm.exe slice-budget codebase.mbvm8k2 traverseBFS 200`

### 3. Build / Index AST to Binary
Compiles the current workspace AST into a fresh indexed binary database:
```powershell
.\mbvm.exe build src -o codebase.mbvm8k2
```

### 4. Container Dump & Integrity
Inspeciona o cabeçalho, seções, contagem de símbolos e CRC32C de um container `.mbvm8k2`:
```powershell
.\mbvm.exe dump codebase.mbvm8k2
```

### 5. Engine Benchmarks
Executa o benchmark nativo de CSR BFS e HDC 8K Hamming:
```powershell
.\mbvm.exe bench
```

---

## Workflow Rules
1. **Query First**: Always run `.\mbvm.exe slice codebase.mbvm8k2 <symbol>` first before opening source files.
2. **Deterministic Context**: Use the output of `slice` as the primary context for code reasoning, refactoring, and additions.
3. **No Web Fallback**: If a symbol is not found in the slice, try with depth `3` or run `.\mbvm.exe dump` to check indexed items.
