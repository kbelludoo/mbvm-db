# Rule: MBVM-DB Smart Context Default (Nim Core First)

## Mandato Estrito de Redução de Tokens em Nim Puro
1. **Regra de Ouro**: O agente NUNCA deve chamar `read_file` em arquivos inteiros de código fonte para entender assinaturas, chamadas ou arquitetura.
2. **Execução Padrão em Nim Puro**:
   - Sempre consulte primeiro o executável compilado em Nim:
     `./src/mbvm.exe slice <simbolo> 2`
   - O comando em Nim executa em **0.0014 milissegundos**, com **0 B/op de alocação de heap** e consome menos de **5 MB de RAM**.
3. **Garantia de Não-Perda (Fase 2 - Leitura Cirúrgica Opcional)**:
   - Se e SOMENTE se a tarefa exigir alterar ou depurar linhas específicas de código dentro do corpo de uma função, o agente deve usar `read_file` **com `StartLine` e `EndLine` estritos**, lendo apenas as 20 a 50 linhas exatas daquela função específica.
   - NUNCA ler o arquivo inteiro do início ao fim sem range de linhas.
4. **Compilação do Core Nim**:
   `nim c -d:release src/mbvm.nim`
