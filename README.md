# MBVM-DB (Micro-Bytecode Virtual Machine Database Engine)

Motor embutido em **Nim** para indexação de código, grafos de chamadas CSR e recuperação de contexto para agentes de IA.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A implementação principal é Nim. O código histórico Go/Rust e os experimentos anteriores permanecem acessíveis na branch [legacy/go](https://github.com/kbelludoo/mbvm-db/tree/legacy/go), preservada com seu histórico.

## O que o motor oferece

- Grafo CSR com buffers reutilizáveis para travessias.
- Indexação de declarações e chamadas Nim em duas passagens, sem executar o código indexado. É uma análise conservadora, não a AST semântica completa do compilador.
- Fatiamento por símbolo exato ou qualificado, com geração de candidatos fuzzy separada e orçamento estimado de tokens.
- Contêiner binário MBVM8K2 com seções e CRC32C gravado pelo escritor; leitor materializado e biblioteca de leitura via mmap.
- Hipervetores HDC de 8192 bits; os experimentos HDC ficam em `tests/experiments/`.

O orçamento de tokens é uma estimativa, não uma contagem de tokenizer. A cobertura de chamadas e localização de código não são inventadas quando desconhecidas. Consulte [evidências e limites](docs/EVIDENCIAS_E_LIMITES.md). O motor não é um substituto para filas de mensagens concorrentes ou bancos transacionais.

## Compilar e usar

Use Nim 2.4.4, versão validada nesta migração. Em Windows, use o executável `mbvm.exe`.

```sh
nim c -d:release -o:mbvm src/mbvm.nim
./mbvm build sample_project -o sample_project.mbvm8k2
./mbvm dump sample_project.mbvm8k2

# Indexe o código que realmente quer consultar, antes de fatiar:
./mbvm build src -o codebase.mbvm8k2
./mbvm slice codebase.mbvm8k2 traverseBFS 2
./mbvm slice-budget codebase.mbvm8k2 traverseBFS 200
./mbvm candidates codebase.mbvm8k2 traverse
```

Os índices `.mbvm8k2` são artefatos locais gerados, não arquivos de fonte ou dados oficiais. Regenere-os após alterar o corpus; o CLI pode usar `codebase.mbvm8k2` quando o banco é omitido. Use somente contêineres confiáveis gerados localmente, pois a leitura atual não valida integralmente offsets e CRC32C de entradas externas.

## Testes

As oito suítes `tests/test_*.nim` cobrem CSR, HDC, armazenamento, slicing, ingestão, grafo de chamadas, consulta lazy e o CLI. Em Linux:

```sh
mkdir -p build
nim c -d:release -o:build/mbvm src/mbvm.nim
export MBVM_BIN="$PWD/build/mbvm"
for f in tests/test_*.nim; do
  nim c -r -d:release "$f"
done
```

Os benchmarks antigos não são garantia de desempenho em outro hardware ou versão. Para uma medição local, execute `./mbvm bench` (microbenchmark, não validação de redução de tokens de uma IA real).

Distribuído sob a licença MIT.
