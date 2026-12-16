---
layout: default
lang: pt-BR
---

## 3. O armazenamento (store)

`StoreContent/analyitics` é um banco de dados SQLite comum:

```
StoreContent/analyitics: SQLite 3.x database, last written using SQLite version 3043002,
  writer version 2, read version 2, file counter 52, database pages 126, cookie 0x6e,
  schema 4, largest root page 113, UTF-8, vacuum mode 1, version-valid-for 52
```

Ele guarda a **definição do documento**: a consulta (query), suas tabelas e joins, as
seções e elementos do relatório, e o snapshot do esquema do banco de dados. O modelo do Core Data é
`MAD/MAD.xcdatamodel`; todas as suas entidades possuem o prefixo `Rptq` (`RptqDocument`,
`RptqQuery`, `RptqDocumentElement`, `RptqDocumentSection`, …).

As duas primeiras propriedades abaixo descrevem o store histórico do Core Data anterior à migração; os documentos atuais usam o store portável da §3.1 (`docs/project/design/MAD_STORE_MIGRATION.md`).

Duas propriedades desse store são estruturais para a portabilidade:

1. **Ele é gravado em modo WAL.** Os arquivos `-wal` e `-shm` são distribuídos dentro do arquivo compactado
   junto com o banco de dados principal. Um leitor que extraia apenas `analyitics` e ignore
   o WAL lerá um banco de dados defasado em até um checkpoint. No exemplo `Music`, o
   WAL tem **313 KB contra um arquivo principal de 516 KB** — não se trata de um risco apenas teórico.
2. **Nos exemplos legados, é um store do Core Data**, portanto seu esquema pertence ao Core Data, não a nós. Lê-lo
   sem o Core Data significa ler diretamente as tabelas internas do Core Data. Isso é possível — trata-se de
   SQLite, e o mapeamento é estável —, mas era a parte do formato que amarrava um
   leitor ao Core Data, sendo a razão pela qual a migração para fora do Core Data é mais importante aqui
   do que em qualquer outro lugar.

### 3.1 O store portável (desde a migração do store)

Desde a migração do store (`docs/project/design/MAD_STORE_MIGRATION.md`), a definição de um documento vive em
um store SQLite portável projetado por nós. Seu esquema é descrito pelos
descritores `MADStoreSchema` mantidos manualmente (`MAD/Source/rptq/store/`), gerado por
`-createSchemaSQL` e verificado de forma cruzada contra o modelo compilado por `MADStoreTests`.
O store registra a revisão do seu esquema em `PRAGMA user_version`; a escada é:

| Revisão | Significado |
|---|---|
| 1 (ausente ou 0) | o esquema como foi lançado |
| 2 (`MADStoreCurrentVersion`) | adiciona `RptqQuery.sqlSourceText`, o SQL colado pelo usuário mantido na íntegra (`docs/developers/sql-entry.md` §8); relatórios comuns são gravados nesta revisão |
| 3 | adiciona campos de composição (`name`, `rootQuery`, `upstreamQuery`, `outputIndex`/`outputKey`) |
| 4 (`MADStoreCompositionVersion`) | adiciona a propriedade de layout por nó (`RptqDocumentSection.ownerQuery`); documentos compostos são gravados nesta revisão |
| 5 (`MADStoreMADQLVersion`) | adiciona a extensão da definição MADQL estruturada; um documento que contém um programa MADQL moderno é gravado nesta revisão |

`MADStoreMaximumReadableVersion` é 5. `MADStore` lê `PRAGMA user_version` e recusa um
valor acima de 5 com `MADStoreErrorUnsupportedVersion` antes de gravações de modo de journal, criação de esquema,
extração ou migração. As revisões 2–4 abrem exatamente como antes e não possuem tabelas da
revisão 5; abrir, salvar, validar ou atualizar um documento legado deixa inalteradas sua
revisão e a ausência de tabelas de extensão. A revisão 5 é criada apenas pela
migração/gravação MADQL transacional explícita (2→3→4→5 ou 4→5); uma gravação que falha ou uma
conexão somente leitura reverte as tabelas de extensão e o carimbo de versão. Gravações de
composição carimbam explicitamente a revisão 4 e nunca elevam um store legado a 5 nem rebaixam uma
revisão 5 existente. Cada descritor marca a revisão que o introduziu com
`introducedInVersion` em `MAD/Source/rptq/store/MADStoreSchema.m`.

A composição adicionou, na revisão 3:

| Acréscimo | Propósito |
|---|---|
| `RptqQuery.name` | Um nome legível por humanos para um relatório no grafo. |
| `RptqDocument.rootQuery` | O relatório padrão do documento (o Resultado). |
| `RptqQueryTable.upstreamQuery` | Uma tabela cuja origem é outra consulta, não uma tabela de esquema remota. |
| `RptqQueryField.outputIndex`, `RptqQueryField.outputKey` | O nome e a ordem estáveis das colunas de saída de um relatório compositor. |

A revisão 4 adiciona `RptqDocumentSection.ownerQuery`: cada consulta pode ter suas próprias seções
e elementos de layout, de modo que cada relatório de uma composição tenha suas próprias bandas e
vinculações de campo. Um leitor deve aplicar cada etapa até o `user_version` do documento; um leitor
mais antigo recusa um documento mais novo em vez de ler um esquema parcial. Um store de revisão 4
nunca reivindica a extensão MADQL de revisão 5 que não possui.

**Revisão 5: a definição MADQL estruturada.** Um documento salvo a partir de um programa
MADQL moderno candidato 2 (`madql save`) é gravado na revisão 5. A extensão adiciona tabelas
normalizadas sob o prefixo `RptqMADQL`: `RptqMADQLProgram` (uma linha marcadora que contém
`formatVersion`, `languageVersion`, `definitionDigest`, `rootNodeID` e texto canônico),
linhas ordenadas `Source`, `Parameter`, `QueryNode`, `SelectItem`, `Relation`, `OrderKey` e
`Output`, e linhas de referência `Expression`/`ExpressionArgument` mais `NamePath`. As
linhas estruturadas são autoritativas; o MADQL canônico é retido como texto secundário
regenerável cujo digest `sha256:` é verificado a cada leitura. Uma leitura de revisão 5 valida o
único marcador de programa, o par de versões de formato/linguagem (ambas 1), o digest, a integridade
da árvore, as referências, as identidades de ponte e o texto canônico; uma definição ausente,
duplicada, parcial, de versão desconhecida ou divergente falha com
`MADStoreErrorInvalidMADQLDefinition` e nunca recorre ao grafo de consulta legado. Nenhuma
credencial, material secreto, valor de parâmetro em tempo de execução, padrão ou linha de resultado é
armazenado na extensão. Cada nó de consulta tem uma linha de ponte `RptqQuery` estável e cada saída
pública uma linha de ponte `RptqQueryField` com seu `outputKey`/`outputIndex`; elementos de layout,
grupos e ordenações continuam vinculando-se a essas identidades de campo estáveis. Salvamentos apenas de layout preservam
as linhas de extensão existentes, o digest da definição e a capacidade `madql-definition`;
edições compatíveis reescrevem atomicamente as linhas de extensão validadas e o digest do
texto canônico, mantendo as identidades sobreviventes de ponte/layout e a capacidade.

Campos da tabela `RptqQuery`:

| Coluna | Tipo | Notas |
|---|---|---|
| `identifier` | INTEGER | a chave da linha |
| `cachedText` | TEXT | |
| `override` | INTEGER | |
| `overrideText` | TEXT | |
| `sqlSourceText` | TEXT | a última instrução SQL colada e aplicada com sucesso, na íntegra; NULL caso contrário |
| `inDatabase_identifier` | INTEGER | chave estrangeira para `RptqDatabase` |

Essas colunas não mudam na revisão 5: as linhas de ponte as usam como antes. `sqlSourceText`
continua sendo a proveniência de uma instrução colada na entrada SQL e não tem relação com uma
definição MADQL armazenada.

**Versões de linguagem do Stage 3D.** A revisão 5 aceita `languageVersion` 1 ou 2. A versão 2 acrescenta `RptqMADQLQueryExtension` (operador de conjunto e arestas de operandos) e `RptqMADQLExpressionExtension` (metadados de funções escalares e `CAST`), exigidas apenas por documentos versão 2 e declaradas pela capacidade `madql-extended`; documentos versão 1 não têm linhas de extensão; o gravador da revisão 5 cria as duas novas tabelas de extensão vazias para a versão 1 (leitores antigos toleram essas tabelas vazias) e mantém as expectativas de texto canônico. Uma estrutura versão 2 que declare versão 1 ou omita uma tabela de extensão necessária falha com `MADStoreErrorInvalidMADQLDefinition`, em vez de abrir parcialmente. Nós compostos guardam operandos na extensão de consulta e mantêm seus nós de braço como filhos de escopo.
