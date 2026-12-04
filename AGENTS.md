# AGENTS.md — Pure Nim Solo Agent Standard (MBVM-DB)

Universal configuration following the open `agents.md` specification.
Canonical specification: `AGENTS.mbvm`.

## Overview
- **Primary Runtime Language**: **Nim (v2.2+)**. Primary core engine for zero-allocation CSR traversal, HDC 8K vectors, binary container persistence (`.mbvm8k2`), and minimal RSS (< 5 MB).
- **Mode**: Solo autonomous agent execution (single AI, direct action, zero external orchestrators).
- **Context Engine**: MBVM-DB Smart Slicing (99% token reduction over raw files).
- **Single-Ingestion Law**: Heavy assets (AST, catalogs, neural vectors, graph data) are ingested ONCE into `.mbvm8k2` binary databases. The AI NEVER reads raw 50k+ token files. Always query `mbvm slice <db> <term/symbol> [depth]` (60–200 tokens, 1-3ms).

## Commands (Nim Ecosystem)
- **Build Release CLI**: `nim c -d:release -o:mbvm.exe src/mbvm.nim`
- **Unit Test Suite**:
  - `nim c -r tests/test_csr.nim`
  - `nim c -r tests/test_hdc.nim`
  - `nim c -r tests/test_storage.nim`
  - `nim c -r tests/test_slice.nim`
- **Static Syntax Check**: `nim check src/mbvm.nim`
- **Benchmark Run**: `.\mbvm.exe bench`
- **Compile & Save Codebase**: `.\mbvm.exe build src -o codebase.mbvm8k2`
- **Slice Subgraph**: `.\mbvm.exe slice codebase.mbvm8k2 <symbol> [depth]`
- **Budget Slicing**: `.\mbvm.exe slice-budget codebase.mbvm8k2 <symbol> [token_budget]`
- **Container Dump**: `.\mbvm.exe dump codebase.mbvm8k2`

## Architecture & Code Conventions
### Nim Conventions (Core Engine)
- **Memory Model**: MUST strictly use `--mm:orc` (or `--mm:arc`) to guarantee deterministic memory reclamation without background tracing GC pause.
- **Zero-Allocation Traversals**: Traversals and hot loops must accept reusable `var seq[T]` / `ScratchBuffer` instances; 0 B/op in BFS and HDC vector math.
- **Binary Codecs**: Use `std/memfiles` for zero-copy memory-mapped file access.
- **Wire Rules**: 128-byte header, CRC32C (Castagnoli), Little-Endian, 8-byte aligned sections.
- **Exceptions**: Use typed exceptions and clean assertions via `std/unittest`.

## Universal Never-Do List (Guardrails)
- Never read raw heavy catalogs, syntax trees, or whole packages when a `.mbvm8k2` exists.
- Never use a tracing GC model in Nim; strictly use `--mm:orc` / `--mm:arc`.
- Never use sleep for concurrency synchronization in tests.
- Never commit secrets, API keys, or `.env` files.
- Never commit with `--no-verify`.
