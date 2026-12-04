# ⚡ MBVM-DB (Micro-Bytecode Virtual Machine Database Engine)

> **Motor de Banco de Dados de Grafo de Código & AST Orientado à Máquina em Nim Puro (v2.2+)**  
> *Zero-Alloc CSR • ARC/ORC Determinístico • Containers Binários MBVM8K2 com CRC32C • Slicing Sub-Milisegundo • HDC 8K Hipervetores*

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Nim: 2.2+](https://img.shields.io/badge/Nim-2.2%2B-orange.svg)](https://nim-lang.org)

---

## 🏛️ O Que é o MBVM-DB?

O **MBVM-DB** é um motor de banco de dados embutido especializado em grafos de código, AST (*Abstract Syntax Tree*) e vetores hiperdimensionais para alimentar agentes autônomos de IA com redução drástica de tokens (90% a 99%).

Ao contrário de abordagens que despejam arquivos brutos ou ASTs volumosas na janela de contexto dos modelos, o MBVM-DB compila a estrutura do repositório em um **banco de dados binário em disco com grafo de chamadas bidirecional em formato CSR** (*Compressed Sparse Row*):

1. **Zero-Allocation Traversals (CSR BFS):** Nós, procs, templates e types são estruturados em arrays contíguos de inteiros. Travessias BFS utilizam buffers reaproveitáveis (`ScratchBuffer`), garantindo **0 B/op de alocação na heap** e latências na faixa de nanossegundos.
2. **Sub-graph Slicing Dinâmico:** Ao consultar `mbvm slice codebase.mbvm8k2 <simbolo> [profundidade]`, o motor executa uma busca em largura ultrarrápida extraindo apenas o subgrafo relevante do símbolo.
3. **Slicing por Orçamento (`slice-budget`):** Extrai o subgrafo contextual limitando o resultado a um teto estimado de tokens, eliminando ruído desnecessário.
4. **Persistência Binária MBVM8K2 com CRC32C:** Salva o banco compilado em arquivo único `.mbvm8k2` com cabeçalho de 128 bytes, seções alinhadas a 8 bytes, verificação de integridade CRC32C (Castagnoli) e leitura instantânea via **Memory-Mapping (`std/memfiles`)**.
5. **HDC 8K Hypervectors:** Mecanismo de computação hiperdimensional com vetores binários de 8.192 bits (128 x uint64), utilizando instruções de hardware `POPCNT` com comparações de distância de Hamming a **~87 ns/op**.

---

## 📊 Medições de Desempenho (Nim Nativo)

Testado em Windows/amd64 sob `Nim 2.2.12` com `--mm:orc`, `-d:release`, `-O3` e `-flto`:

| Componente | Métrica | Resultado |
|---|---|---|
| **HDC 8K Hamming Distance** | Latência por comparação (8.192 bits) | **~87.46 ns/op** |
| **CSR BFS Traversal (10k nós, 100k arestas)** | Latência média por percurso BFS | **~4.24 µs/op** |
| **Alocação de Heap em Travessia** | Bytes alocados por consulta | **0 B/op** |
| **Consumo de Memória Base (RSS)** | Memória residente do processo | **< 5 MB** |
| **Tamanho do Executável Release** | Binário CLI independente | **~214 KB** |
| **Tempo de Abertura / Leitura MMAP** | Inicialização do banco binário | **< 0.20 ms** |

---

## 🛡️ Suíte de Testes Automatizados

O MBVM-DB possui suíte de testes unitários automatizados em Nim puro:

```bash
# Teste de Grafo CSR e travessias zero-alloc
nim c -r tests/test_csr.nim

# Teste de Hipervetores HDC 8K e Hamming Distance
nim c -r tests/test_hdc.nim

# Teste de Persistência Binária MBVM8K2 (Save, Load via MMAP, CRC32C)
nim c -r tests/test_storage.nim

# Teste de Slicing e Consulta por Orçamento
nim c -r tests/test_slice.nim
```

---

## 💻 Como Usar o CLI (`mbvm.exe`)

### 1. Compilar o Binário CLI
```bash
nim c -d:release -o:mbvm.exe src/mbvm.nim
```

### 2. Indexar Código-Fonte e Gerar Banco Binário Persistente
```bash
# Compila e persiste o repositório em arquivo binário .mbvm8k2 com CRC32C
.\mbvm.exe build src -o codebase.mbvm8k2
```

### 3. Extrair Fatia de Contexto (Subgrafo BFS)
```bash
# Consulta direto do banco binário em microssegundos
.\mbvm.exe slice codebase.mbvm8k2 traverseBFS 2
```

### 4. Extrair Fatia com Orçamento de Tokens (`slice-budget`)
```bash
# Extrai contexto com teto estimado (ex: 200 tokens)
.\mbvm.exe slice-budget codebase.mbvm8k2 traverseBFS 200
```

### 5. Inspecionar Cabeçalho e Seções do Banco Binário
```bash
.\mbvm.exe dump codebase.mbvm8k2
```

### 6. Executar Benchmarks Internos
```bash
.\mbvm.exe bench
```

---

## 📄 Licença
Distribuído sob a licença MIT.
