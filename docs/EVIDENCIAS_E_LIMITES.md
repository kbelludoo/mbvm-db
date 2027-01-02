# Evidências e limites do MBVM-DB

## Escopo atual

A implementação principal é Nim. O histórico anterior Go/Rust está preservado em [legacy/go](https://github.com/kbelludoo/mbvm-db/tree/legacy/go).

- CSR e HDC: estruturas contíguas, scratch buffers reutilizáveis e vetores de 8192 bits.
- Indexação: duas passagens conservadoras de declarações e chamadas, não interpretação semântica completa do Nim.
- Slicing: raiz exata/qualificada, candidatos fuzzy explícitos e orçamento estimado positivo; a contagem não inclui necessariamente toda a apresentação do CLI.
- Persistência: MBVM8K2 escreve CRC32C por seção e suporta memória mapeada. A leitura ainda não valida integralmente CRC e limites de seções; use exclusivamente arquivos confiáveis gerados localmente. A suíte de armazenamento verifica roundtrip e determinismo de CRC, não rejeição abrangente de arquivos corrompidos.
- Consultas: a API de leitura lazy tem testes de paridade e ambiguidade. O CLI atual carrega o grafo materializado; não atribua a ele os números de latência da API lazy.
- Banco de código, não fila de mensagens: não há garantia comprovada de transações ACID ou concorrência durável.

## Testes reproduzíveis

O workflow compila o CLI e executa as oito suítes principais em debug e release com Nim 2.4.4: `test_callgraph`, `test_cli_gate`, `test_csr`, `test_hdc`, `test_ingest_graph`, `test_lazy`, `test_slice` e `test_storage`.

As medições históricas de desempenho não são evidência automática para a versão atual. O benchmark interno é um microbenchmark sintético; economia real de tokens, uso de RAM e latência de uma aplicação precisam de corpus, hardware e metodologia identificados.
