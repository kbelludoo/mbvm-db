## Mini Banco de Dados Persistente e Ultrarrápido em Nim Puro
import std/[os, strutils, tables, times, monotimes, streams]

type
  DbRecord = object
    key: string
    value: string
    updatedAt: int64

  NimDatabase = object
    store: Table[string, DbRecord]
    filePath: string

proc newDatabase(filePath: string = "meubanco.db"): NimDatabase =
  result.store = initTable[string, DbRecord]()
  result.filePath = filePath

# --- Operações CRUD em Memória (Nanossegundos) ---

proc set(db: var NimDatabase, key, value: string) =
  db.store[key] = DbRecord(
    key: key,
    value: value,
    updatedAt: getTime().toUnix()
  )

proc get(db: NimDatabase, key: string): (bool, string) =
  if db.store.hasKey(key):
    return (true, db.store[key].value)
  return (false, "")

proc delete(db: var NimDatabase, key: string): bool =
  if db.store.hasKey(key):
    db.store.del(key)
    return true
  return false

proc count(db: NimDatabase): int =
  db.store.len

# --- Persistência em Disco (Binário Direto) ---

proc saveToFile(db: NimDatabase, targetFile: string = "") =
  let path = if targetFile.len > 0: targetFile else: db.filePath
  var fs = newFileStream(path, fmWrite)
  if fs == nil:
    echo "❌ Erro ao abrir arquivo para salvar: ", path
    return

  # Cabeçalho binário simples (Magic "NIMDB" + total de itens)
  fs.write("NIMDB\x01")
  fs.write(uint32(db.store.len))

  for key, rec in db.store:
    fs.write(uint32(rec.key.len))
    fs.write(rec.key)
    fs.write(uint32(rec.value.len))
    fs.write(rec.value)
    fs.write(rec.updatedAt)

  fs.close()
  let size = getFileSize(path)
  echo "💾 Banco salvo com sucesso em '", path, "' (", size, " bytes, ", db.store.len, " registros)!"

proc loadFromFile(db: var NimDatabase, sourceFile: string = "") =
  let path = if sourceFile.len > 0: sourceFile else: db.filePath
  if not fileExists(path):
    echo "⚠️ Arquivo '", path, "' não encontrado. Iniciando banco vazio."
    return

  var fs = newFileStream(path, fmRead)
  if fs == nil:
    echo "❌ Erro ao ler arquivo: ", path
    return

  defer: fs.close()

  if fs.readStr(6) != "NIMDB\x01":
    echo "❌ Arquivo inválido ou incompatível."
    return

  var totalRecords: uint32 = 0
  fs.read(totalRecords)

  db.store.clear()
  for _ in 0 ..< totalRecords:
    var kLen, vLen: uint32
    fs.read(kLen)
    let key = fs.readStr(kLen.int)
    fs.read(vLen)
    let val = fs.readStr(vLen.int)
    var ts: int64
    fs.read(ts)

    db.store[key] = DbRecord(key: key, value: val, updatedAt: ts)

  echo "📂 Carregados ", db.store.len, " registros de '", path, "'!"

# --- Benchmark de Performance ---

proc runBenchmark(db: var NimDatabase) =
  echo "\n⚡ Executando Benchmark: 100.000 Inserções e Leituras no Nim..."
  const Total = 100_000

  # 1. Inserção
  let t0 = getMonoTime()
  for i in 1 .. Total:
    db.set("usuario:" & $i, "{\"nome\": \"Usuario " & $i & "\", \"idade\": " & $(20 + (i mod 50)) & "}")
  let t1 = getMonoTime()
  let insertMs = float((t1 - t0).inNanoseconds) / 1_000_000.0
  let insertPerOp = float((t1 - t0).inNanoseconds) / float(Total)

  # 2. Busca aleatória
  let t2 = getMonoTime()
  var achados = 0
  for i in 1 .. Total:
    let (ok, _) = db.get("usuario:" & $i)
    if ok: inc achados
  let t3 = getMonoTime()
  let readMs = float((t3 - t2).inNanoseconds) / 1_000_000.0
  let readPerOp = float((t3 - t2).inNanoseconds) / float(Total)

  echo "  • Total de registros gravados: ", Total
  echo "  • Tempo de inserção (100k):    ", insertMs.formatFloat(ffDecimal, 2), " ms (", insertPerOp.formatFloat(ffDecimal, 1), " ns/op)"
  echo "  • Tempo de leitura (100k):     ", readMs.formatFloat(ffDecimal, 2), " ms (", readPerOp.formatFloat(ffDecimal, 1), " ns/op)"
  echo "  • Registros validados:         ", achados

  # 3. Salvar em disco
  let t4 = getMonoTime()
  db.saveToFile("bench_teste.db")
  let t5 = getMonoTime()
  let saveMs = float((t5 - t4).inNanoseconds) / 1_000_000.0
  echo "  • Tempo de gravação no disco:  ", saveMs.formatFloat(ffDecimal, 2), " ms\n"

# --- Modo Interativo (Terminal) ---

proc printHelp() =
  echo """
Comandos do Banco de Dados:
  set <chave> <valor>   - Salva uma informação
  get <chave>           - Busca uma informação pela chave
  del <chave>           - Remove um registro
  list                  - Mostra as chaves guardadas
  count                 - Quantidade de registros
  save [arquivo]        - Grava os dados no disco
  load [arquivo]        - Carrega os dados do disco
  bench                 - Roda teste de 100.000 operações
  help                  - Mostra esta ajuda
  sair / exit           - Fecha o banco
"""

proc startRepl(db: var NimDatabase) =
  echo "═════════════════════════════════════════════════════"
  echo "🐘 NIM-DATABASE v1.0 (In-Memory + Persistência em Disco)"
  echo "Digite 'help' para comandos ou 'sair' para encerrar."
  echo "═════════════════════════════════════════════════════"

  # Tenta carregar banco padrão se existir
  if fileExists(db.filePath):
    db.loadFromFile()

  while true:
    stdout.write("nimdb> ")
    stdout.flushFile()
    var line = ""
    try:
      line = stdin.readLine().strip()
    except EOFError:
      break

    if line.len == 0:
      continue

    let parts = line.split(" ", 2)
    let cmd = parts[0].toLowerAscii()

    case cmd
    of "sair", "exit", "quit":
      echo "Encerrando. Até logo!"
      break
    of "help":
      printHelp()
    of "count":
      echo "Total de registros: ", db.count()
    of "bench":
      db.runBenchmark()
    of "set":
      if parts.len < 3:
        echo "Uso: set <chave> <valor>"
      else:
        let k = parts[1]
        let v = parts[2]
        db.set(k, v)
        echo "✓ OK [", k, "] salvo!"
    of "get":
      if parts.len < 2:
        echo "Uso: get <chave>"
      else:
        let (found, val) = db.get(parts[1])
        if found:
          echo "Valor: ", val
        else:
          echo "❌ Chave '", parts[1], "' não encontrada."
    of "del":
      if parts.len < 2:
        echo "Uso: del <chave>"
      else:
        if db.delete(parts[1]):
          echo "✓ Removido com sucesso!"
        else:
          echo "❌ Chave não encontrada."
    of "list":
      if db.count() == 0:
        echo "(banco vazio)"
      else:
        echo "Chaves cadastradas (" & $db.count() & "):"
        var c = 0
        for k, v in db.store:
          echo "  • ", k, " => ", v.value
          inc c
          if c >= 20 and db.count() > 20:
            echo "  ... e mais ", (db.count() - 20), " registros."
            break
    of "save":
      let path = if parts.len >= 2: parts[1] else: ""
      db.saveToFile(path)
    of "load":
      let path = if parts.len >= 2: parts[1] else: ""
      db.loadFromFile(path)
    else:
      echo "Comando desconhecido. Digite 'help' para ajuda."

when isMainModule:
  var db = newDatabase("meubanco.db")
  let params = commandLineParams()
  if params.len > 0 and params[0] == "bench":
    db.runBenchmark()
  else:
    startRepl(db)
