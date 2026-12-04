# Evidências e Limites do MBVM-DB (Nim Core Engine)

Auditoria local em Windows/amd64 com Nim 2.2+.

## 1. Princípios de Execução e Arquitetura

O MBVM-DB opera como um motor de banco de dados e fatiamento contextual em **Nim puro**, utilizando:
- **Gerenciamento de Memória Determinístico:** Compilação sob `--mm:orc` (ou `--mm:arc`), sem paradas de Garbage Collector concorrente.
- **Estruturas Contíguas CSR (*Compressed Sparse Row*):** Grafos direcionados de dependências e chamadas representados por offsets contíguos (`rowOffsets`) e arestas (`colIndices`), permitindo buscas BFS com buffers reutilizáveis (`ScratchBuffer`) com **0 alocações na heap (0 B/op)**.
- **Persistência Binária MBVM8K2:** Arquivos binários estruturados com cabeçalho de 128 bytes, seções alinhadas a 8 bytes e checksums CRC32C (Castagnoli).
- **Leitura via Memory-Mapping:** Utilização de `std/memfiles` para carregar seções de banco de dados sob demanda diretamente do cache do sistema operacional.

## 2. Testes e Verificação

A suíte de testes unitários automatizados é validada diretamente via compilador Nim:
- `tests/test_csr.nim`: Validação de construção de grafos e travessias BFS determinísticas sem alocação.
- `tests/test_hdc.nim`: Verificação de integridade de vetores 8K (8.192 bits), distâncias de Hamming e operações bitwise.
- `tests/test_storage.nim`: Verificação de escrita, leitura por mapeamento de memória, integridade CRC32C e recuperação de estado.
- `tests/test_slice.nim`: Verificação de consultas exatas, por pacote, fuzzy e orçadas por token.

## 3. Limites e Considerações

- O cálculo de tokens no fatiamento por orçamento (`slice-budget`) utiliza uma estimativa rápida baseada na densidade de caracteres do identificador e da assinatura.
- O formato MBVM8K2 garante paridade estrutural e integridade de dados através de CRC32C; alterações manuais nos bytes do container resultam em falha de validação.
