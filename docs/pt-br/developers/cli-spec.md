---
layout: default
title: "A interface do comando `mad` (rascunho)"
description: "Um rascunho de trabalho do contrato de comando headless proposto: descoberta, cenários, layout, credenciais e viabilidade de plataforma."
lang: pt-BR
---

# A interface do comando `mad` (rascunho)

**Status (2026-12-13).** A Etapa 2 entrega a superfície de criação que este rascunho propõe; jobs, o shell e MCP permanecem na Etapa 3. A tabela abaixo registra
o status dos marcos; o texto de proposta que se segue é mantido como o registro de design. A
superfície de comando, as opções e a saída entregues estão documentadas em [`cli.md`](cli.html).

| Marco | Status | O que entrega |
|---|---|---|
| M1a descoberta e operação | **Entregue** | adições de `version`, JSON de `inspect`/`describe`/`query`/`refresh`/`result`, credenciais, `result` e fixações de geração |
| M1b MADQL autônomo | **Entregue** | `run`/`check`/`plan` (aliases `madql`), `sources list/show/test/schema`, `demo` |
| M1b texto de consulta de documento existente | **Entregue** | `madql emit`, `madql apply`, `madql save` |
| M2 autoria por texto | **Entregue** | `create`, `layout check/apply`, verbos de composição |
| M3 CLI nativa para macOS | **Entregue** | `Mac/build.sh --cli`, `--install-cli DIR`, o binário em `MAD Designer.app` |
| M3 adaptador iOS | Proposto | ação de documento App Intent / Shortcuts |
| Credenciais | **Entregue** | perfis, vinculações, Keychain, Gerenciador de Credenciais, mapas de serviços, entrada de uso único, fixação de endpoint |
| Gerações | **Entregue** | recibo `generation.json`, `--generation`, `--cached`, `--max-age-seconds` |
| Substituições de endpoint na atualização | **Entregue** | `--source`/`--host`/`--port`/`--database` descrevem uma conexão descartável; credenciais salvas continuam falhando fechado em uma divergência de endpoint |
| Layout, composição, jobs, shell, MCP | **Parcialmente entregue** | `layout`, `compose`, `labels`, `sources` e `diff` são entregues; `job`, `shell` e `mcp` são da Etapa 3 |

As medições nas §1, §8 e §12 descrevem a linha de base anterior à Etapa 1 (`a84df882f`); onde
elas dizem que não existe CLI nativa para macOS nem execução MADQL autônoma, a tabela de status
acima e [`cli.md`](cli.html) as substituem. O texto da proposta não é reescrito.

Cada afirmação abaixo está marcada como **Entregue**, **Proposto** ou **Em aberto**.

- **Entregue** significa que o código-fonte atual ou uma execução do binário atual o faz.
- **Proposto** é um requisito que este rascunho importaria a um marco nomeado (§10; normalmente
  a primeira versão utilizável). Está escrito no modo definido de propósito, mas nenhum binário
  lançado o implementa.
- **Em aberto** é uma decisão de produto ou de design que o mantenedor precisa tomar; este
  rascunho nomeia as alternativas e recomenda uma.

A interface é medida em relação aos trabalhos que um chamador headless precisa concluir: um script
ou um job de build que abre, edita, executa e inspeciona um relatório sem o aplicativo. Essa
premissa não muda os comandos entregues; ela define os trabalhos contra os quais a interface é
medida.

---

## 1. O que existe hoje

### 1.1 O binário de execução única

`mad <command> [options] <document.mad>` despacha oito comandos
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). O comando é o primeiro argumento
posicional; o segundo é o documento. Opções são aceitas antes ou depois do comando, a
grafia `--name=value` é aceita, e toda opção `--` desconhecida é um erro de uso
(`MADCLI.m:118-252`).

| Comando | Comportamento **entregue** | Saída de máquina |
| --- | --- | --- |
| `inspect` | Lê somente o contêiner: formato, membros, gerador, store, WAL, miniatura, contagens de seções/elementos, pegada de cache. | Somente texto. |
| `schema` | Imprime o esquema capturado de cada `RptqDatabase` no documento, offline. Uma composição imprime o esquema de cada origem, por vez. | Somente texto. |
| `query` | Imprime o SQL que o `mainQuery` do documento gera. Em uma composição, isto resolve a consulta da origem padrão, não a raiz composta (§1.4). | Somente texto. |
| `refresh` | Abre, conecta, executa a atualização (composta ou comum), prepara um resultado e o publica. | Um resumo em stderr; saída 4 em qualquer falha de atualização. |
| `export` | Atualiza o documento e então grava o formato selecionado através de `MADReportExporterRegistry`. | Bytes para a saída padrão ou `--out`; saída 4 se a atualização falhar, 5 se a exportação falhar. |
| `write` | Reabre o documento de forma headless e o grava como uma cópia `.mad`. Não edita. | Um resumo em stderr; saída 5 em caso de falha. |
| `serve` | O processo JSON delimitado por linhas descrito na §1.3. É a única superfície de autoria entregue. | Uma resposta JSON por requisição na saída padrão. |
| `version` | Imprime a identidade da engine; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` e `capabilities`. | JSON com `--json`. |

Os códigos de saída existentes são [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 sucesso,
1 uso, 2 documento ilegível, 3 banco de dados inacessível (somente os métodos de conexão do serve),
4 falha de atualização/consulta de execução única, 5 falha de exportação ou gravação. O `refresh`
de execução única informa *toda* falha de atualização como 4, incluindo uma credencial ausente e
um servidor inacessível
([`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)); o código 3 não é usado pelo
caminho de execução única.

`mad export` sempre atualiza primeiro, então não há uma forma entregue de renderizar o cache
publicado anterior sem contatar a origem
([`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)). Isso importa na §4.4.

### 1.2 O cache é externo, preparado e publicado

Uma atualização não sobrescreve a tabela ativa no lugar. `beginRefreshResultWithError:` abre uma
nova geração de staging e `publishPendingResultWithError:` a torna o resultado publicado
somente em seu ponto de commit
([`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)). Uma atualização
que falha deixa o resultado publicado anterior utilizável; uma atualização bem-sucedida com zero
linhas publica o resultado em staging (que pode estar vazio) e substitui o anterior. O diretório
de cache tem como chave o caminho canônico do documento
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)),
então um documento gravado em um novo caminho começa sem cache.

### 1.3 `mad serve` é a interface de autoria entregue

`mad serve` lê uma requisição JSON por linha e grava uma resposta por linha. É o contrato que o
shell WPF do Windows usa; [`docs/developers/build/windows.md`](build/windows.html) §6d registra a
forma do protocolo e a tabela de métodos, e
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) o exercita de ponta a ponta. Os
métodos se dividem em cinco grupos:

| Grupo | **Métodos entregues** |
| --- | --- |
| Sessão | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Conexão | `test-connection`, `connection`, `apply-connection` (opcional `query`) |
| Definição de consulta | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Layout | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Composição | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Dados e saída | `refresh` (opcional `rows`, `credentials`, `sourceCredentials`), `node-result` (opcional `query`), `export` (opcional `path`, `query`), `write` |

As constantes dos métodos estão em [`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) e o
despachante em `MADCLIServe.m:3084-3180`. As operações por trás deles são as mesmas fábricas e
auxiliares `MADSQLQueryDocument` que os designers do Mac e do Windows chamam; `add-table` espelha
`-addSchemaTableToQuery:`, `apply-sql` executa `MADSQLParser` → `MADSQLStatementResolver` →
`MADSQLQueryCompiler`, e `layout-model` lê o layout com escopo de consulta que o Designer edita.
Este é o fato que o rascunho original subestimou: **um agente já pode fazer autoria substancial
através do binário `mad` entregue, falando o JSON do `serve`.** Os verbos de execução única são
uma conveniência de leitura/execução/cópia por cima.

`mad serve` tem estado: `create` e `create-empty` gravam o documento inicial, e depois disso toda
mutação edita o documento aberto; nada chega ao disco novamente até `write`. Um chamador que
edita em um processo e então executa um verbo de execução única em outro precisa executar `write`
primeiro.

**Onde cada interface se torna suficiente.** O `mad serve` é suficiente para todo passo de autoria
hoje; os verbos de execução única não são. O M1a torna suficientes a descoberta, a
atualização/resultado, as credenciais e a inspeção de layout a partir do shell sem adicionar
autoria. O M1b adiciona a edição de consulta MADQL. O M2 adiciona criação, aplicação de layout e
conveniências de composição de execução única. A §4.1 percorre o mesmo exemplo Chinook em cada
ponto; a tabela de marcos está na §10.

### 1.4 Lacunas de descoberta e saída na superfície entregue

Estes são os limites concretos que um chamador headless encontra hoje:

- `version --json` não tem versão de contrato de comando nem de linguagem. Um chamador não pode
  perguntar "esta build entende MADQL?" sem sondar e falhar.
- Somente `version` honra `--json`. `inspect`, `schema`, `query` e `refresh` aceitam a flag — o
  analisador aceita qualquer opção `--` em qualquer lugar — mas a ignoram. Sua saída é prosa.
- `inspect` informa contagens do contêiner, não o grafo de consulta, a lista de origens, as
  saídas ou o layout.
- `schema` imprime os esquemas das origens mas não qual consulta usa qual origem.
- `query` em uma composição imprime o SQL da consulta da primeira origem (verificado em
  `Samples/Reports/Chinook-Composition.mad`); o `query` do `serve` responde `""` para uma raiz
  composta. Nenhum dos dois informa a definição da raiz.
- `refresh` não tem contagem de linhas legível por máquina, tempo decorrido nem objeto de origem
  com falha; a mensagem de texto nomeia a origem quando a engine o faz.
- `export` não consegue selecionar um nó; o `export` do `serve` consegue.
- `write` copia um documento; não consegue salvar edições feitas por outro processo.

O guia público da CLI, [`docs/developers/cli.md`](cli.html) §1, costumava dizer que a CLI "não
projeta documentos". Isso é falso para o `mad serve`, que cria documentos, edita grafos de consulta
e layouts, e cria composições; o guia publicado agora distingue os verbos de execução única do
modo de autoria do `serve`. Este rascunho continua sendo o contrato prospectivo.

---

## 2. O que este rascunho muda, e o que não muda

**Proposto, a regra central.** A interface de comando tem uma engine de autoria e três frentes:

1. os verbos de execução única entregues, inalterados onde funcionam;
2. o protocolo JSON `mad serve` entregue, documentado como a superfície de máquina estável;
3. novos verbos de execução única que projetam as mesmas operações da engine em uma forma
   amigável ao shell: `mad madql` para o grafo de consulta, `mad layout` para intercâmbio de
   layout, `mad create` para criação, e `mad credentials` para execuções autônomas.

Nenhum verbo novo pode conter uma segunda implementação de uma edição de consulta, uma mutação de
layout, uma gravação, uma atualização ou uma exportação. Cada um deve chamar a mesma função da
engine que `serve` chama. Onde um manipulador do `serve` atualmente possui lógica embutida, essa
lógica se move para um ponto de entrada compartilhado da engine e ambas as frentes o chamam.

**Proposto, compatibilidade.** Os oito comandos entregues mantêm seus nomes, argumentos,
padrões, texto de saída e códigos de saída. Suas opções permanecem permissivas: opções repetidas
continuam valendo a última, e `--format` e `--out` continuam aceitos onde estão hoje. As novas
regras da §5 (rejeitar opções repetidas, `--` para fim de opções, saída sem substituição) se
aplicam somente aos novos comandos, então um script existente não pode ser quebrado por este
rascunho.

**Proposto, descoberta aditiva.** `mad version --json` ganha dois membros e um token de
capacidade. Uma engine mais antiga os omite; a ausência significa "esta build não implementa o
contrato".

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion` versiona o contrato de comando e saída neste arquivo, não a engine nem o
formato do documento. `madqlVersions` nomeia as versões de programa que esta build consegue
analisar; `madql-core-1` anuncia que as verificações e edições obrigatórias do MADQL passam o
corpus em `madql-spec.md` §7. O token de versão em um programa é o da linguagem, não o da engine.

**Em aberto.** Se o array de capacidades existente deve ou não carregar tokens de linguagem. O
array já mistura capacidades de documento (`query-composition`) com superfícies da engine
(`node-result`). A alternativa é um objeto `languages` separado. Recomendação: manter o array
como entregue e adicionar `madql-core-1` nele; não introduzir um segundo mecanismo de descoberta
para um token.

**Não objetivos.** Este rascunho não adiciona uma segunda linguagem de consulta (o MADQL está no
arquivo companheiro), um segundo compilador SQL (o caminho existente do `MADSQLParser` é
reutilizado), um segundo modelo de layout (`layout-model` é o modelo), um armazenamento de
credenciais na engine, nem uma engine de federação. Ele não muda o formato `.mad` nem a revisão
do store.

---

## 3. A superfície de execução única proposta

Os novos comandos são agrupados pelo que operam. Cada um é uma projeção de um método `serve` ou
de uma chamada da engine; o mapeamento está na §3.2.

```
mad create   DOC --driver TOKEN (--file PATH | --host H --port N --database D)
             [--server INSTANCE] [--credentials USER:PASS] [--json]
mad describe DOC [--query ID] [--json]
mad inspect  DOC [--json]
mad query    DOC [--query ID] [--json]
mad refresh  DOC [--query ID] [--json]
             [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    run   PROGRAM [--bindings FILE] [--credentials-file FILE]
                   [--against DOC] [--format json|csv|text] [--out PATH] [--json]
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` e `BASE` são caminhos. `PROGRAM` é `-` para a entrada padrão. Em `emit`, `--out -` ou nenhum
`--out` seleciona a saída padrão. Um caminho que contém espaços é um único elemento de argv; a
ferramenta não faz expansão de glob.

`mad madql run` é o fluxo de trabalho autônomo alvo: ele executa o programa contra origens
vinculadas pelo chamador e retorna um resultado tabular; nenhum `.mad` é necessário. `mad madql
apply` é o fluxo de trabalho de edição de documento existente: ele edita um documento base e
preserva seu layout e o estado ao redor. `--against DOC` em `run` opcionalmente resolve nomes de
origem a partir das origens de um documento; não é obrigatório. `save` é uma ponte futura de um
programa autônomo para um `.mad` e não faz parte da primeira entrega.

### 3.1 O que cada versão torna suficiente

| Interface | Para o que é suficiente | Exemplo Chinook |
| --- | --- | --- |
| Hoje: `mad serve` | Todo passo de autoria e operação; os verbos de execução única apenas leem, executam e copiam | Criar, adicionar tabelas e a junção, criar o rótulo e os campos de dados, atualizar, exportar, salvar |
| Hoje: execução única | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Ler o documento salvo, atualizá-lo, exportar CSV |
| M1a: descoberta e operação de execução única | JSON de `inspect`/`describe`/`query`/`refresh`/`result`, `layout emit`, arquivo de credenciais | Descobrir o grafo salvo, atualizar com uma vinculação, ler o resultado anterior, emitir o layout |
| M1b: texto de consulta de execução única | `mad madql check`/`emit`/`apply` para um grafo existente | Mudar um predicado ou junção sem tocar no layout |
| Alvo: execução autônoma | `mad madql run` com vinculações e credenciais; nenhum `.mad` | Unir billing e ledger sem relatório |
| M2: autoria de execução única | `mad create`, `layout check`/`apply`, verbos de composição, `export --query` | Criar a partir de um diretório vazio, aplicar uma consulta e um layout, exportar um nó |

**O M1a não adiciona um segundo caminho de autoria para layout ou composição.** Esses trabalhos já
executam através de `mad serve`; o M1a adiciona descoberta, atualização/resultado, credenciais e
inspeção de layout. O M1b adiciona a edição de consulta MADQL. O M2 adiciona `mad create`,
`mad layout apply` e conveniências de composição. O M3 adiciona o binário nativo para macOS e o
adaptador iOS.

### 3.2 Mapeamento para a engine entregue

| Novo comando | Costura **entregue** a reutilizar | Novo trabalho na engine |
| --- | --- | --- |
| `mad create` | `serve` `create`; `MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | Nada além de extrair o manipulador |
| `mad describe` | `serve` `describe`; `MADCLIServeColumns` / `MADCLIServeTables` | O describe com escopo de consulta já existe |
| `mad inspect --json` | leitor de contêiner do `inspect`; `serve` `document-info`; modelo de leitura `RptqDocument` | Uma projeção JSON das leituras existentes |
| `mad query --query ID` | `serve` `query`; `MADQueryFull` | Resolver uma consulta selecionada em vez de `mainQuery` |
| `mad refresh --json` | `serve` `refresh`; `MADOperationRefresh` / `MADOperationRefreshComposed` | Um objeto de resultado com contagem de linhas e status da origem |
| `mad result` | `serve` `node-result`; `MADDocumentDataProtocol` | Ler o cache publicado sem atualizar |
| `mad export --query ID` | `serve` `export`; `MADReportExporterRegistry` | Apenas encanamento de execução única |
| `mad madql run` | `MADQueryFull` e os drivers de banco de dados; nenhum documento | Um executor sem documento, vinculação/autorização de origem e um objeto de resultado |
| `mad madql check`/`emit`/`apply` | `MADSQLParser`/`MADSQLStatementResolver` para o corpo SELECT; grafo `Rptq` para o programa de edição | Um analisador de programa, emissor, diferenciador de grafo e aplicação em staging (veja `madql-spec.md` §2 e §6) |
| `mad madql save` (futuro) | Gravação no store e alocação de id | Uma ponte de salvamento de definição autônoma |
| `mad layout` | `serve` `layout-model` e as nove mutações | Um emissor JSON canônico; um aplicador em staging com verificação de conflitos |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 e §3.5 | O arquivo de vinculação e o verificador de endpoint; nenhum armazenamento na engine |

O trabalho de texto de consulta e texto de layout é a única nova superfície substancial da engine.
Todo o resto é projeção.

---

## 4. Cenários

Cada cenário nomeia o trabalho, mostra a sequência **entregue** (o que executa hoje), depois a
forma **proposta** de execução única, e então as lacunas. As sequências entregues foram executadas
contra a build atual onde a §12 diz isso; as sequências propostas não estão implementadas.

### 4.1 De um diretório vazio a um relatório finalizado

**Trabalho.** Descobrir o esquema de uma origem, criar um relatório, definir sua consulta, projetar
um layout básico, atualizá-lo, inspecionar o resultado e exportar um relatório finalizado.

**Entregue.** `mad serve` já conclui este trabalho. A sequência abaixo é condensada de uma
execução contra `Samples/Reports/chinook.sqlite3`; os resultados entre colchetes são reais.

```jsonc
{"method":"create","params":{"path":"/tmp/fresh.mad","driver":"sqlite3",
                             "file":".../chinook.sqlite3"}}
// {"handle":0,"filename":"fresh.mad","driver":"Sqlite 3"}

{"method":"describe","params":{"handle":0}}
// {"driver":"sqlite3","columns":[],"tables":[{"name":"Album",...},...]}

{"method":"add-table","params":{"handle":0,"table":"Artist"}}
{"method":"add-table","params":{"handle":0,"table":"Album"}}
{"method":"add-link","params":{"handle":0,"leftField":5,"rightField":1}}
{"method":"set-link-type","params":{"handle":0,"link":1,"type":4}}   // left outer
{"method":"layout-model","params":{"handle":0}}
// {"paperSize":0,"sections":[{"id":5,"title":"Report Detail",...}],"elements":[],...}

{"method":"add-element","params":{"handle":0,"section":1,"kind":"label"}}
{"method":"set-element-content","params":{"handle":0,"element":2,
                                          "content":{"text":"Album List"}}}
{"method":"add-element","params":{"handle":0,"section":5,"kind":"data-field","x":0,"y":0}}
{"method":"set-element-content","params":{"handle":0,"element":3,
                                          "content":{"field":4}}}    // Album.Title
{"method":"set-element-geometry","params":{"handle":0,"elements":[3],
                                            "x":0,"y":0,"w":160,"h":20}}
// Two more data fields were added and bound to Artist.Name and Album.ArtistId;
// the three fields plus the join make four active columns.
{"method":"refresh","params":{"handle":0}}
// {"elapsed":0.055,"rowCount":347,"published":true,"generation":"G2"}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...],
//  "generation":"G2","publishedAt":"2026-12-13T22:58:40Z"}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

As referências do relatório são o que torna os campos ativos. Uma tabela de consulta carrega um
`RptqQueryField` por campo de esquema, mas o SELECT gerado são os campos que os elementos, links e
agrupamentos do relatório referenciam
([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
Na execução acima, os elementos de campo de dados mais a junção produziram quatro colunas;
adicionar apenas as tabelas teria produzido uma consulta que o relatório não seleciona.

#### 4.1.1 O relatório salvo ainda tem os campos e o posicionamento projetados?

Uma contagem de linhas e um CSV provam o **resultado de dados**. Eles não provam o **layout** salvo.
O layout é provado pelo modelo de layout com escopo de consulta mais a caminhada pelas páginas
renderizadas, comparados antes e depois de reabrir:

- O modelo de layout (`layout-model` do `serve`, ou `mad layout emit` do M1a) fornece toda seção e
  elemento com sua vinculação de campo (`field`), seção (`section`), quadro (`x`, `y`, `w`, `h`),
  tipografia e tamanho do papel. Não precisa de conexão.
- `export --format json-report` fornece a caminhada pelas páginas:
  `report.pages[].sections[].rows[].lines[]`, com o `kind`, o `frame` e o `text` resolvido de cada
  linha. Ela prova que os campos chegaram à página e foram renderizados. Ela atualiza, então precisa
  de uma origem alcançável ou de um cache publicado (no mesmo processo, `node-result`; de execução
  única, `mad result` do M1a).
- Reabra o documento gravado em um processo novo e repita ambos. Os modelos de layout devem ser
  idênticos; as caminhadas pelas páginas devem ter as mesmas seções, quadros e texto. A geração do
  cache pode diferir; compare o layout e o relatório, não o cache.

Hoje, através do `serve`, a verificação é:

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

Em uma composição, passe `query` para `layout-model` e use `export` com `query` e um formato que
tenha escopo de nó (`json-report` é somente raiz no contrato entregue). As asserções são concretas:
o Report Detail ainda tem o rótulo "Album List"; os campos de dados ainda se vinculam a
`Album.Title`, `Artist.Name` e `Album.ArtistId`; seus quadros ainda são os `x`/`y`/`w`/`h`
projetados; a caminhada pelas páginas ainda resolve o título do álbum e o nome do artista. Na
execução Chinook, aqueles campos produziram quatro colunas e 347 linhas; a verificação de layout é
o que prova que as quatro colunas ainda estão posicionadas como projetadas.

**Proposto, M1a.** Nenhum verbo novo de autoria é necessário para este trabalho. `mad serve`
continua sendo a resposta de autoria. Adicione `mad describe` e `mad layout emit` para que a
descoberta e a inspeção de layout não precisem de uma requisição JSON; o M2 adiciona `mad create`.
Deixe a autoria de consulta e layout para `serve` até as superfícies de texto chegarem.

**Proposto, M2.** O pipeline somente de texto:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Lacunas.** (a) A superfície de execução única não consegue criar nem editar. (b) `add-element`
cobre seis tipos — rótulo estático, campo de dados, agregado, imagem, linha, código de barras — e
não os tipos gráfico, fórmula, chave de grupo, lista de funções de agregação, espaço em branco ou
vínculo de rótulo que o modelo de documento declara
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
(c) O modelo de layout expõe seções e elementos, não linhas: um agente pode colocar vários
elementos em deslocamentos `y` diferentes em uma linha, mas não consegue adicionar linhas a uma
faixa. (d) Não há primitiva de ordem z além do posicionamento de seção. (e) Um layout
bem-sucedido só é verificado renderizando; veja §7.

**Primeira versão ou depois.** `mad create` e `mad describe` pertencem ao M1a/M2; os tipos de
elemento ausentes e a autoria de linhas podem vir depois, na ordem em que o produto precisar
deles. Um elemento gráfico, um elemento de fórmula e um elemento de chave de grupo precisam cada
um de um contrato de renderizador e de uma superfície de designer, não apenas de um braço do
serve. Não afirme "paridade de layout" até que o teste de aceitação da §7 passe.

### 4.2 Abrir um documento existente, descobri-lo, mudar uma coisa e provar que o resto sobreviveu

**Trabalho.** Abrir um `.mad`, descobrir seu conteúdo e suas capacidades, fazer uma mudança
direcionada, salvá-lo, e verificar que o conteúdo não relacionado do relatório sobreviveu.

**Entregue.** `mad inspect` informa o contêiner; `mad schema` informa o esquema de cada origem;
`mad query` informa uma instrução gerada; `mad serve` informa a definição:

```jsonc
{"method":"open","params":{"path":"Samples/Reports/Chinook-Composition.mad"}}
{"method":"document-info","params":{"handle":0}}
// {"composed":true,"rootQuery":1,"queries":[
//   {"id":1,"name":"Result","isRoot":true,"isComposing":true},
//   {"id":2,"name":"Albums","isRoot":false,"isComposing":false,
//    "connection":{"driver":"sqlite3","file":".../chinook.sqlite3",...}}, ...]}

{"method":"query-model","params":{"handle":0,"query":1}}
// {"isRoot":1,"isComposing":true,"tables":[
//   {"name":"Albums","upstreamQuery":2,"fields":[{"name":"AlbumId",
//     "outputKey":"album_id","outputIndex":0}, ...]},
//   {"name":"Artists","upstreamQuery":3, ...}],
//  "links":[{"id":1,"leftField":6,"rightField":9,"type":0}], ...}

{"method":"layout-model","params":{"handle":0,"query":2}}
// {"paperSize":0,"sections":[...],"elements":[...],"fields":[...]}
```

Uma mudança direcionada é uma mutação: `set-link-type`, `set-element-content`,
`set-element-geometry`, `add-predicate`/`remove-predicate`, e assim por diante. `write` serializa a
sessão ativa para um novo caminho. Um chamador então reabre o novo documento e compara
`document-info`, `query-model` e `layout-model` com os originais.

**Proposto, M1a.** Adicione `mad inspect --json` e `mad describe --query ID --json` para que as
duas primeiras descobertas sejam de execução única e offline. Adicione `mad madql emit`/`apply`
para edições de grafo de consulta. A tríade de verificação é:

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json` deve relatar, e não apenas realizar, a mudança: nós adicionados,
removidos ou editados; identidades de campo mantidas; vinculações de layout verificadas; e as
partes do documento deixadas intactas. "O comando teve sucesso" não é prova de que o conteúdo não
relacionado sobreviveu.

**Proposto, M2.** `mad layout apply` torna a metade de layout editável por texto; até então, a
metade de layout é o `layout-model` do `serve` mais suas mutações.

**Lacunas.** Não há digest nem diff de conteúdo entregue. `inspect` não consegue responder "quais
consultas e saídas este documento tem?" `query` não é de execução única com escopo de consulta. O
modelo de layout só está disponível através de `serve`. Uma mudança para um novo caminho cria um
novo namespace de cache, então o documento revisado não tem linhas em cache mesmo que a base
tivesse
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); a verificação deve
comparar a definição, não o cache.

### 4.3 Construir uma composição a partir de relatórios em conexões diferentes

**Trabalho.** Construir uma composição a partir de relatórios usando conexões de banco de dados
diferentes, inspecionar seu grafo e chaves de junção, atualizá-la, e identificar a origem com
falha quando uma conexão está indisponível.

**Entregue.** A autoria de composição é do `serve`:

1. `create-empty` cria um documento sem origem.
2. `import-child` abre outro `.mad` **offline** e importa seu grafo de consulta, esquema e layout;
   `add-source` é a alternativa que se conecta a um servidor ativo e importa seu esquema.
3. `add-upstream` adiciona uma consulta filha como entrada da raiz composta.
4. `add-link` une as entradas da raiz; `set-link-type` escolhe a junção.
5. `set-root-outputs` escolhe e ordena as colunas de saída da raiz; cada uma se torna um
   `outputKey`/`outputIndex` em um campo da raiz.
6. `document-info` lista as consultas, suas flags de raiz/composição, e a conexão não secreta de
   cada folha; `query-model` mostra `upstreamQuery`, links e saídas.
7. `refresh` executa cada nó uma vez; `node-result --query N` lê um nó; `export --query N`
   exporta um.

Uma origem com falha é nomeada no erro. Esta é a saída real de importar `MySQL.employees.mad` em
uma nova composição e atualizar sem credenciais:

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

O fornecimento da credencial e o servidor desligado produziram a mesma forma:
`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`.
`MADOperationRefreshComposed` preenche `MADOperationRefreshSourceNameKey`,
`...SourceQueryIdentifierKey` e `...SourceConnectionStringKey`, e `serve` os projeta
([`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Proposto, M1a.** `mad inspect --json` deve expor o mesmo grafo: tipo de documento, raiz,
`isRoot`/`isComposing`/nome/id de cada consulta, driver e endpoint de cada folha (nunca um
segredo), as entradas upstream de cada consulta de composição, links e saídas ordenadas. `mad
refresh --json` deve retornar o objeto de origem com falha em caso de falha e a contagem de linhas
da raiz em caso de sucesso. `mad result --query N --json` deve ler um nó sem atualizar.

**Proposto, M2.** Uma pequena família de composição para que um script de shell não precise falar
JSON-RPC: `mad create --empty`, `mad import DOC --report CHILD.mad [--name N]`,
`mad compose input DOC --query ID`, e `mad compose outputs DOC --query ID ...`. Estas são
projeções de `create-empty`, `import-child`, `add-upstream` e `set-root-outputs`.

**Lacunas.** (a) Nenhuma autoria de composição de execução única nem leitura/exportação por nó.
(b) `mad schema` imprime esquemas mas não qual consulta usa qual. (c) O `query` de execução única
resolve uma origem, não a raiz. (d) As substituições de endpoint são ambíguas em uma composição:
`MADCLIApplyConnectionOverrides` deriva a nova conexão de `model.hasDatabaseSchemas.anyObject` — um
conjunto não ordenado — e a aplica com `updateDatabaseWithConnection:` ao banco de dados no nível
do documento, não a uma folha nomeada. A atualização por origem não a recebe de forma confiável,
então a substituição pode ser derivada de uma origem e não ser usada por nenhuma
([`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). **Proposto:** essas substituições são
definidas para um relatório de origem única; em uma composição elas são um erro de uso a menos que
`--source ID` selecione a folha, e `--source` se aplica somente àquela folha. Esta é uma mudança
de comportamento apenas para o caso ambíguo, com o qual nenhum script correto pode contar.

### 4.4 Executar um relatório salvo de forma autônoma, e distinguir zero linhas de falha

**Trabalho.** Executar um relatório salvo usando uma vinculação de credencial estabelecida, e
distinguir uma execução bem-sucedida com zero linhas de uma atualização que falhou e deixou um
cache anterior intacto.

**Entregue.** `mad refresh report.mad --credentials user:pass` sai com 0 em caso de sucesso e 4 em
qualquer falha; ele escreve `refreshed N rows in S s` em stderr. Um sucesso com zero linhas,
portanto, imprime `refreshed 0 rows` e sai com 0; uma falha sai com 4 e imprime o erro. Com
`--quiet`, o resumo de sucesso é suprimido e o código de saída é o único sinal. Não há mapa de
credenciais por origem no verbo de execução única, então uma composição com duas origens
autenticadas independentemente não pode ser executada de forma autônoma pelo binário entregue; o
mapa `sourceCredentials` do `serve` consegue.

A garantia de cache da §1.2 é real: uma atualização que falha deixa o resultado publicado anterior
intacto. Mas `mad export` sempre atualiza primeiro, então a superfície entregue de execução única
não consegue renderizar o cache sobrevivente após uma atualização que falhou. Somente o
`node-result` do `serve` lê o resultado publicado sem atualizar. Reabrir um documento também
carrega seu cache publicado sob o mesmo caminho; uma cópia em um novo caminho não.

**Proposto, M1a.** Adote o contrato de credenciais já escrito em
[`docs/developers/data-sources.md`](data-sources.html) §3.3 e §3.5 em vez de inventar um:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

O arquivo tem como chave o caminho absoluto canônico do relatório e o id de consulta da origem, e
cada vinculação registra o endpoint normalizado (driver, host, porta efetiva, banco de dados e a
instância do SQL Server quando usada). Uma credencial só é liberada quando o endpoint efetivo
coincide com o registrado; caso contrário, a atualização falha antes de conectar, nomeia a origem
e imprime ambos os endpoints. O arquivo tem modo 0600 e pertence ao executor. `--credentials`
permanece por compatibilidade, mas este rascunho recomenda o arquivo porque um segredo em argv é
visível em uma listagem de processos.

`mad refresh --json` relata tanto a tentativa quanto o resultado atualmente disponível para a
consulta selecionada:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

#### 4.4.1 Zero linhas, falha e o resultado sobrevivente

A atualização é do documento inteiro; `--query ID` seleciona qual nó tem seu resultado
`available` relatado (omitido: a raiz). `attempt` descreve somente esta invocação; `available`
descreve o último resultado publicado com sucesso. Um sucesso com zero linhas e uma atualização
que falhou diferem em `ok` e no status de saída, e em se `available.generation` mudou: apenas
`rowCount` é ambíguo, porque zero é um sucesso válido e uma falha mantém as linhas anteriores.

Atualização bem-sucedida, zero linhas:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true` e saída 0; `available.generation` é novo; `mad result --query 1 --json` lê zero linhas.

Atualização que falhou, cache anterior sobrevive:

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

Saída 4. `available` é a geração bem-sucedida anterior; `mad result --query 1 --json` a lê:

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

O chamador não deve ler `available.rowCount` como o resultado desta tentativa.
`attempt.error.source` nomeia a folha com falha; `available.query` identifica o nó cujo resultado
anterior está disponível. Um novo caminho não tem `available`; `mad result` erra e nomeia a
consulta.

**Lacunas.** O arquivo de credenciais, a vinculação por origem e a leitura por nó de execução única
não existem. `mad credentials add` não deve precisar de conexão: ele lê os campos armazenados da
origem e normaliza o endpoint. Alterar o endpoint invalida a vinculação; `apply --out NEW` produz
um novo caminho, que por design não herda nenhuma vinculação.

**Em aberto.** Se `mad refresh --credentials-file` também deve aceitar uma substituição de endpoint
por origem na linha de comando (os atuais `--host` etc. são ambíguos em uma composição).
Recomendação: `--source ID` mais `--host/--port/--database`, aplicados àquela folha antes da
comparação de endpoint, para que um operador possa testar uma réplica sem editar o documento.

### 4.5 Executar um programa MADQL autônomo contra origens configuradas

**Trabalho.** Unir duas tabelas de sistemas de banco de dados diferentes que nunca apareceram em
um relatório. Este é o alvo do MADQL; ele não precisa de um `.mad`, de um grafo de relatório nem de
um layout.

**Invocação proposta.** O programa é o exemplo da §0.1 em `madql-spec.md`; `billing` se vincula a
uma origem MySQL e `ledger` a PostgreSQL. O chamador fornece vinculações não secretas e um arquivo
de credenciais separado:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

O arquivo de vinculações contém apenas os campos de driver e endpoint; as credenciais ficam fora
dele e fora do programa. Uma vinculação ausente ou não verificada é `E_SOURCE` (saída 6); uma
origem que não consegue conectar ou que rejeita uma credencial é uma falha de consulta (saída 4).
`--against report.mad` opcionalmente resolve os nomes a partir das origens de um documento; o
texto do programa não muda. `mad madql save balance.madql --out balance.mad` é a ponte futura que
armazena a definição em um documento; ela não faz parte da primeira entrega.

**Resultado esperado.** O chamador recebe as colunas ordenadas do programa, linhas tipadas e uma
contagem de linhas, não um relatório renderizado:

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

`--format csv` e `--format text` gravam a mesma tabela; `--out` a grava em um arquivo. O resultado
é uma tabela, não um `.mad`: `apply` é o fluxo de trabalho de edição separado, que recebe
`--against BASE --out NEW` e preserva o layout, os agrupamentos, as origens e os metadados da base.

**Dependência.** Este fluxo de trabalho é o alvo esclarecido e precisa da projeção independente de
layout do alvo, do contrato de vinculação de origem/autorização e de um executor sem documento. O
M1b continua sendo a edição de documento existente; a execução autônoma vem depois dele. A ordem
dos marcos na §10 permanece inalterada no restante.

---

## 5. O contrato de shell e automação

### 5.1 Invocação

**Proposto.** A gramática é `mad <command> [<subcommand>] [options] [operands]`.

- `mad help`, `mad help <command>`, `mad help <command> <subcommand>`, e
  `mad <command> --help` escrevem o uso na saída padrão e saem com 0. Um erro de uso escreve uma
  mensagem curta em stderr e sai com 1.
- `--` encerra a análise de opções. Tudo depois dele é um operando.
- Uma opção repetida em um novo comando é um erro de uso. Um valor ausente para uma opção é um
  erro de uso, não um padrão silencioso. Uma opção desconhecida é um erro de uso.
- `-` significa entrada padrão para `PROGRAM` e saída padrão para `--out` onde o comando define
  isso. Nunca é um arquivo chamado `-`.
- Operandos de arquivo são tomados literalmente; nenhuma expansão de glob é realizada pela
  ferramenta.

As regras permissivas do analisador entregue permanecem para os comandos entregues (§2).

### 5.2 Fluxos e status de saída

**Proposto.** Resultados vão para a saída padrão; progresso, avisos e diagnósticos vão para
stderr. Esta já é a convenção entregue
([`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). `--quiet` suprime stderr informativo
mas nunca um erro. `--verbose` adiciona detalhe a stderr e nunca à saída padrão. Nenhum comando lê
do terminal; nenhum comando pergunta.

| Saída do processo | Significado | Aplica-se a |
| --- | --- | --- |
| 0 | Sucesso, incluindo uma atualização bem-sucedida com zero linhas | todo comando |
| 1 | Erro de uso ou de invocação | todo comando |
| 2 | Programa, base ou documento ilegível; contêiner `.mad` inválido | todo comando |
| 3 | Banco de dados inacessível (reservado; `serve` o usa em seu código de erro JSON) | métodos `serve` |
| 4 | Falha na atualização ou na consulta | `refresh`, `export` |
| 5 | Falha na exportação ou gravação | `export`, `write` |
| 6 | MADQL inválido, semântica não suportada ou conflito de vinculação | `madql`, `layout` |
| 7 | Destino existe, ou falha na publicação em staging | `create`, `madql apply`, `layout apply` |

Os códigos 6 e 7 são reservas **propostas**. O enum entregue termina em 5 e nenhum despachante usa
6 ou 7 (verificado em [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)); o `error.code` do
`serve` é o mesmo vocabulário 0–5 e mantém seu significado. Congele esses números somente depois
que o inventário de despachantes da §12 for capturado e verificado contra eles, e antes que
qualquer um dos códigos seja anunciado por `commandContractVersion` 1.

### 5.3 Saída JSON

**Proposto.** `--json` escreve exatamente um objeto JSON UTF-8 seguido de um único LF na saída
padrão, e nada mais. Diagnósticos ficam em stderr. Em uma invocação bem formada, uma falha ainda
escreve o objeto; uma invocação que falha antes que o comando seja reconhecido (por exemplo, uma
opção desconhecida) pode sair com 1 apenas com uma mensagem em stderr. Esta é a forma do `serve`,
não uma nova: `{"ok":true,"command":"...","..."}` ou
`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`.

`version --json` mantém sua forma entregue e ganha apenas os membros da §2; é o único comando cujo
JSON não é um envelope `ok`.

`check --json` escreve:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` é `graph` ou `document` conforme uma base tenha sido fornecida. `documentChecks` é
`pending`, `passed` ou `failed`. Uma falha tem ao menos um diagnóstico com `code`, `message`,
`queryId` anulável e `span` anulável; um span de texto é `startByte`/`endByte`, offsets UTF-8 com
base zero e fim exclusivo. Um diagnóstico somente de documento usa `null` para o span. Segredos
nunca aparecem em nenhuma saída.

A ordem das chaves não faz parte do contrato. Os consumidores analisam o objeto, não seus bytes.

### 5.4 Arquivos, sobrescrita e interrupção

**Entregue.** `export` e `write` gravam em `--out` e podem substituir um arquivo existente. Seu
comportamento é preservado.

**Proposto.** Novos comandos nunca sobrescrevem:

- `mad create DOC` falha com o código 7 se `DOC` existir.
- `mad madql apply` e `mad layout apply` exigem que `--out NEW` esteja ausente. Edição no lugar
  não é fornecida; um chamador que a queira grava um novo arquivo e substitui o antigo por conta
  própria.
- As saídas de `mad layout` e `mad madql` são preparadas no sistema de arquivos do destino,
  reabertas e verificadas, e então publicadas com uma renomeação atômica sem substituição
  (`renameatx_np(RENAME_EXCL)` no macOS, `renameat2(RENAME_NOREPLACE)` no Linux,
  `MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)` no Windows). Se um gravador concorrente criar o destino
  primeiro, o comando falha com o código 7 e deixa o concorrente em paz.
- Em qualquer falha ou interrupção antes do ponto de commit, o destino fica intacto e o caminho de
  staging é removido quando o processo ainda consegue executar a limpeza. O nome de staging é
  documentado para que um `SIGKILL` deixe um arquivo temporário identificável em vez de um
  documento pela metade.
- `mad madql apply` e `mad layout apply` não atualizam. O novo documento não tem cache até `mad
  refresh` executar, porque o cache tem como chave o caminho canônico.

### 5.5 Diagnósticos e códigos estáveis

**Proposto.** Os códigos centrais do MADQL são fechados para `commandContractVersion` 1:
`E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`,
`E_BINDING`, `E_UNREPRESENTABLE`, `E_INPUT`, `E_OUTPUT`. O layout adiciona `E_LAYOUT` para um
documento de layout malformado e reutiliza `E_BINDING` para uma referência de campo ou seção que
não resolve mais. As credenciais adicionam `E_CREDENTIAL` para uma vinculação ausente ou
incompatível e `E_SOURCE` para uma origem sem nome ou desconhecida. Adicionar um código é uma
mudança de versão de contrato; mudar o significado de um código é uma mudança incompatível.

A mensagem humana é para uma pessoa e pode mudar. O código é para um script e não pode.

---

## 6. Descoberta e saída legível por máquina

**Proposto.** A superfície de descoberta do M1a é um conjunto pequeno e estável:

- `mad inspect --json`: fatos do contêiner (formato, membros, gerador, revisão do store, WAL,
  miniatura), tipo de documento (`standard`/`composed`), id da raiz, cada consulta com
  `isRoot`/`isComposing`/nome, driver e endpoint não secreto de cada folha, ids upstream e colunas
  de saída de cada consulta de composição, e contagens de seções/elementos. Nunca conecta.
- `mad describe [--query ID] --json`: token de driver, `columns` (`key`, `name`, `table`, `type`)
  e `tables` (nome e campos). Sem `--query`, o comportamento entregue de todos os bancos de dados é
  preservado. Com `--query`, uma folha informa suas próprias tabelas de esquema e um nó compositor
  informa `[]`.
- `mad query [--query ID] [--json]`: o SQL gerado para uma folha; para uma raiz composta, `sql` é
  `""` e o JSON carrega o grafo upstream e as saídas, correspondendo ao `serve`.
  As prévias de execução única e do `serve` diferem hoje: a de execução única imprime o SQL de
  campos ativos que a atualização usa (e uma folha sem campos ativos falha), enquanto o `serve`
  tenta primeiro a prévia de todos os campos e recai para o ativo. O objeto `--json` proposto DEVE
  dizer qual forma informa (`mode: "refresh"` ou `"preview"`), e uma opção `--preview` DEVERIA
  solicitar a forma de todos os campos. Esta é a única inconsistência entre documentos da
  CLI/MADQL que esta revisão encontrou.
- `mad result [--query ID] [--json]`: o resultado publicado (`query`, `name`, `rowCount`,
  `columns`, `rows`) sem conexão; um nó não atualizado é um erro que o nomeia.

Isso basta para um agente responder "o que está neste documento, o que ele consegue fazer, e o que
a última execução produziu?" sem analisar prosa.

---

## 7. Autoria e verificação de layout

Uma tabela de dados exportada não é um relatório finalizado. `mad export --format json` é o
contrato de dados; `json-report` adiciona a estrutura renderizada (páginas, seções na ordem de
desenho, linhas, linhas com tipo/quadro/texto). Um layout só está correto quando a caminhada pelas
páginas produz as seções, linhas e texto resolvido pretendidos.

**Entregue.** O grupo de layout do `serve` é a superfície de autoria. Ele lê
`{paperSize, sections[], elements[], fields[]}` para uma consulta e o muta com:

| Mutação | O que muda |
| --- | --- |
| `add-element` | Insere um de `label`, `data-field`, `aggregate`, `image`, `line`, `barcode` |
| `set-element-content` | Texto do rótulo; vinculação do campo de dados; função/escopo/campo do agregado; PNG da imagem; tipo/campo/texto do código de barras |
| `set-element-typography` | Fonte, tamanho, negrito, itálico, sublinhado, tachado, alinhamentos |
| `set-element-geometry` | `x`, `y`, `w`, `h` (o parâmetro é `elements`, um array) |
| `set-element-box-model` | Bordas, preenchimento, margem |
| `move-elements` / `duplicate-elements` / `remove-elements` | Movimentação, cópia, exclusão de seções |
| `set-section` | Altura, quebra de página, visibilidade |
| `set-paper-size` | Papel no nível do documento |

O layout tem escopo de consulta: omita `query` para o layout de documento de um relatório padrão,
passe um id de consulta para um nó. Um id de seção ou elemento de outra consulta é rejeitado. O
modelo por nó é descrito em [Relatórios de Composição](../composition.html); o contrato serve
com escopo de consulta está no registro interno `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`
§3.3-3.4b, e as mutações são implementadas em [`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).

**Proposto, M1a.** `mad layout emit DOC [--query ID] [--out PATH]` escreve o modelo de layout com
escopo de consulta como JSON canônico. É somente leitura e offline. É o lado "antes" de todo diff
de layout e a entrada para um futuro apply.

**Proposto, M2.** `mad layout check` e `mad layout apply` aceitam esse documento de volta. Apply é
uma substituição total do layout da consulta selecionada, não um RPC por controle:

- Uma seção ou elemento com id diferente de zero deve existir na base e pertencer à consulta
  selecionada; sua identidade é mantida.
- Um id zero cria uma nova seção ou elemento; o resultado retorna os ids alocados.
- Um elemento ausente do documento é excluído; excluir uma seção exclui seus elementos.
- Uma vinculação de campo é resolvida contra a consulta selecionada; um campo ausente é
  `E_BINDING` e a edição inteira é recusada.
- A edição é preparada, reaberta e publicada atomicamente; consultas não relacionadas, os
  metadados do documento, os esquemas capturados, as conexões e o layout do documento inteiro
  ficam inalterados.

Este é deliberadamente um par de comandos, não um comando por controle do designer. As nove
mutações do `serve` continuam sendo a API interativa e incremental; `mad layout apply` é a forma
declarativa e diferenciável.

**Aceitação.** `mad layout apply` aplica um layout a um documento; reabra-o; `mad export --format
json-report`; afirme que a caminhada pelas páginas tem as seções, linhas, quadros e texto
pretendidos, e que o `layout-model` de toda outra consulta é idêntico byte a byte à sua imagem
anterior.

**Em aberto.** Se o documento de layout é o JSON do `layout-model` literal ou uma forma
normalizada com nomes estáveis em vez de ids do store. Recomendação: começar com o modelo literal
(os ids são estáveis dentro de um documento) e adicionar uma forma baseada em nomes somente quando
a portabilidade de layout entre documentos for necessária. A portabilidade de layout entre
documentos não está neste rascunho.

---

## 8. Viabilidade de plataforma

A questão não é apenas "um binário consegue executar?" mas "a mesma operação da engine consegue
executar?" A engine é a parte compartilhada; o adaptador é o trabalho de plataforma.

**Evidência.** O runtime Apple exercitado nesta revisão é uma execução no **Simulador do iOS**
(iPhone 17, iOS 26.0), não um dispositivo físico nem um binário nativo para macOS. As conclusões
sobre Linux e Windows vêm do código-fonte e dos registros de build versionados
([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d e os workflows); elas não foram
executadas aqui. A CLI nativa para macOS é uma portabilidade proposta, não um artefato existente.

| Plataforma | Executável de execução única | `serve` | Autoria através da engine | Credenciais | Evidência e status |
| --- | --- | --- | --- | --- | --- |
| Linux | `mad` nativo no PATH na imagem de runtime ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Sim | Sim: as mesmas fontes `MADCLIServe` compilam | Fornecidas pelo chamador; sem armazenamento | Código-fonte e registros de build; completo para o M1a |
| Windows | `mad.exe` nativo ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Sim; o shell WPF o usa | Sim; o aplicativo empacotado inclui `mad.exe` | Gerenciador de Credenciais do Windows para o aplicativo; fornecidas pelo chamador para `mad` | Código-fonte e registros de build; completo para o M1a |
| macOS | **Sem binário nativo.** `CLI/build.sh` compila para o Simulador do iOS e executa através de `xcrun simctl spawn` ([`docs/developers/cli.md`](cli.html) §4.2). | Sim, através da build de desenvolvedor do simulador | Sim, mas através de `MADocument` (um `UIDocument`) na Apple; o `apply-connection` com escopo de consulta somente headless é rejeitado ("requires a headless document") | Fornecidas pelo chamador | Somente execução no simulador; portabilidade nativa proposta |
| iOS | Sem processo; o sandbox não tem `exec` | Não faz sentido como processo de longa duração | Somente engine em processo | Prompt do Keychain / no aplicativo | Nenhum teste em dispositivo físico; trabalho de produto |

### 8.1 macOS

Os doze frameworks já compilam para `macosx`; o aplicativo nativo compila. A peça que falta é um
alvo de CLI que os vincule e use `MADHeadlessDocument`, como as builds de Linux e Windows fazem,
em vez do `MADocument` do aplicativo. A build de desenvolvedor de macOS entregue não é um comando
instalável, e o requisito do rascunho original de que "toda instalação inclui um executável
nativo" é uma decisão de produto, não uma afirmação de fato.

**Proposto.** Ou construa o alvo nativo, ou declare que a autoria no macOS é um recurso do
aplicativo e não afirme paridade de CLI. Recomendação: construí-lo no M3; até então, a build do
simulador é uma ferramenta de desenvolvedor.

**O que precisa ser verificado antes de estimar a portabilidade.** O caminho mecânico é uma
configuração `macosx` das fontes da CLI, `MADHeadlessDocument` na Apple, um artefato assinado e
um `--smoke-test` em `Mac/build.sh`. A estimativa não é honesta até que estes pontos sejam
verificados:

1. Todos os doze frameworks vinculam em um alvo de CLI `macosx` a partir de suas fatias
   `macosx`, sem Simulador, Xcode ou Docker em tempo de execução.
2. A CLI Apple muda de `MADocument` para `MADHeadlessDocument`, para que as operações
   `apply-connection`, `node-result` e `layout-model` com escopo de consulta funcionem como
   funcionam no Linux/Windows.
3. O cenário Chinook de criação até exportação e o cenário de composição de duas origens
   executam de ponta a ponta a partir de uma máquina limpa.
4. Assinatura de código, notarização, empacotamento (zip/instalador) e o tamanho e a inicialização
   do binário são aceitáveis para uma ferramenta instalada.
5. O mesmo corpus MADQL, exportações idênticas byte a byte e verificações de layout passam no
   `macosx`.

Até que essas medições existam, trate o esforço como não estimado.

### 8.2 iOS

O aplicativo é isolado em sandbox, não tem processo de longa duração e não consegue executar outro
binário. Nenhum comportamento do iOS em dispositivo físico foi testado nesta revisão; o que segue é
design, e a evidência Apple no restante deste arquivo é somente de simulador. Um adaptador iOS útil
é, portanto, uma ação com escopo de documento, não um shell:

- **Invocação.** Uma ação de App Intent / Atalhos, ou um painel "Executar" no aplicativo, recebe
  um array argv mais identificadores de arquivo com escopo de segurança selecionados pela pessoa.
  Ele executa as mesmas operações da engine em processo e retorna bytes de saída padrão, bytes de
  stderr, um código de saída e qualquer documento de saída.
- **Capacidades que fazem sentido.** `inspect`, `describe`, `query`, `refresh` (com uma credencial
  resolvida pelo Keychain ou um prompt), `export`, `madql check/emit/apply` e
  `layout emit/apply` contra o documento selecionado. Sem `serve`, sem caminhos arbitrários, sem
  arquivo de credenciais persistente, sem atualização em segundo plano além do orçamento do
  sistema.
- **Trabalho necessário.** Integração com App Intents/Atalhos, um seletor de documentos com
  marcadores com escopo de segurança, um resolvedor de credenciais do Keychain e prompt,
  tratamento de tarefa em segundo plano para atualização, e um caminho de compartilhamento/
  exportação para o documento de saída. Isto é trabalho de produto, não uma flag de build.

**Em aberto.** O ponto de entrada do iOS, e se um Viewer com marca separada pode produzir um novo
documento. Recomendação: a autoria fica no MAD Designer; o Viewer pode executar e exportar um
documento mas não gravar um novo. O aplicativo iOS está entre versões e volta no início de 2027;
este adaptador é M3 ou posterior.

### 8.3 Conformidade

**Proposto.** Uma plataforma reivindica um comando somente quando executa a mesma revisão da engine
e produz os mesmos bytes canônicos, diagnósticos e status de saída que a build de referência:

1. O corpus MADQL (`madql-spec.md` §7) no Linux, Windows, macOS nativo e a ação do iOS: bytes
   canônicos, diagnósticos, esquemas, sacos de linhas e vinculações de layout sobreviventes.
2. Instrumentação de chamadas de driver: emit, ambos os modos de check e apply fazem zero conexões
   com a origem. Injete falhas de origem, de análise, de gravação em staging e de publicação;
   compare os bytes da base e do destino antes e depois.
3. Testes do binário instalado, incluindo caminhos com espaços e identificadores UTF-8: criar,
   descobrir, editar, aplicar, reabrir, atualizar, exportar e a vinculação de credencial.
4. Documentos comuns, compostos, legados e de entrada SQL versionados, independentes de fixtures
   gerados. Uma exportação fiel ou o `E_UNREPRESENTABLE` especificado; edições GUI-para-texto e
   texto-para-GUI em cada host.
5. Um inventário capturado de comandos/serve a partir do despachante compilado, correspondendo às
   asserções dos fixtures antes que qualquer reserva numérica (§5.2) seja congelada.

---

## 9. Compatibilidade com o contrato JSON entregue

**Proposto.** `mad serve` não é substituído. Seus métodos, parâmetros e respostas permanecem
compatíveis com versões anteriores. Novos membros são aditivos. Um novo parâmetro opcional é
ignorado por um chamador antigo e tem um padrão documentado para um servidor antigo. `engine-info`
ganha os mesmos membros `commandContractVersion` e `madqlVersions` que `version --json`, para que
um cliente de longa duração possa descobri-los uma vez.

O único significado existente que precisa ser preservado: o `error.code` do `serve` é o vocabulário
0–5 da CLI, e uma falha de atualização composta carrega o objeto `source`. Não o renumere para as
novas saídas de processo; os dois vocabulários diferem por design (§5.2).

**Em aberto.** Se `mad serve` também deve aceitar um programa MADQL de uma linha como método
(`madql-check`, `madql-apply`) para que um cliente de longa duração possa usar o texto sem gerar um
processo de execução única. Recomendação: sim, mas somente depois que os verbos de execução única
e o ponto de entrada compartilhado da engine existirem; é uma projeção fina, não um segundo
analisador.

---

## 10. Marcos

| Marco | Entregável | O que desbloqueia |
| --- | --- | --- |
| **M1a — descoberta e operação** | Adições a `version --json`; `inspect --json`; `describe --json`; `query --query/--json`; `refresh --json` com tentativa/disponível e distinção entre zero linhas e falha; `result --json`; `mad credentials add/list/remove` e `--credentials-file`; `mad layout emit` (somente leitura); pontos de entrada compartilhados da engine para os manipuladores projetados do `serve` | Cenários 1 (autoria através do `serve`), 3 (grafo via `inspect --json`, falha por origem via `refresh --json`) e 4 (execução autônoma e leitura de cache) |
| **M1b — texto de consulta** | `mad madql check/emit/apply` para documentos existentes (somente grafo de consulta) | Cenário 2 (edição de consulta por texto mais emit de layout) e mudanças direcionadas de consulta sem perda de layout |
| **M2 — autoria por texto** | `mad create`; `mad layout check/apply`; verbos de composição (`create --empty`, `import`, `compose input/outputs`); `export --query`; ids de layout portáteis se necessário | O pipeline somente de texto da §4.1 e a autoria de composição de execução única completa |
| **M3 — paridade de plataforma** | Alvo de CLI nativo para macOS sobre `MADHeadlessDocument`; adaptador iOS App Intent/Atalhos; matriz de conformidade da §8.3 | Os mesmos trabalhos em toda plataforma, medidos, não presumidos |

O M1a/M1b deliberadamente mantém a autoria de layout e composição no `serve`. Isso não é uma lacuna
no trabalho — é a engine de autoria entregue — e evita construir uma segunda superfície de layout
antes que a forma textual seja projetada. A divisão do M1 mantém o trabalho de descoberta/operação
de baixo risco sem esperar pelo diferenciador de grafo que o MADQL exige.

O alvo esclarecido do MADQL adiciona uma dependência real: `mad madql run` exige projeção
independente de layout, um contrato de vinculação de origem/autorização e um executor sem
documento. Ele não é o M1b; o M1b continua sendo a edição de documento existente. A execução
autônoma vem depois do M1b, e a sequência M1a/M1b/M2/M3 permanece inalterada no restante.

---

## 11. Decisões em aberto

1. **CLI nativa para macOS.** Construir um alvo `macosx`, ou declarar paridade de CLI apenas para
   Linux/Windows? Recomendação: construí-lo no M3, sobre `MADHeadlessDocument`, para que as
   operações somente headless do `serve` funcionem.
2. **Ponto de entrada do iOS.** App Intent, ação de Atalhos, executor no aplicativo, ou nenhum? O
   Viewer grava documentos? Recomendação: autoria somente no Designer, Viewer lê/executa/exporta.
3. **Intercâmbio de layout.** O JSON do `layout-model` é o intercâmbio, ou um documento normalizado
   com nomes? Recomendação: JSON do modelo no M2; nomes somente para portabilidade entre
   documentos.
4. **Criação pelo MADQL.** Um programa pode criar um documento do nada, ou a criação continua sendo
   uma operação da CLI/`serve`? Recomendação: criação fora do MADQL core 1; a CLI aloca ids, o
   MADQL edita um grafo existente. `madql-spec.md` §8 mantém isso em aberto.
5. **Status de atualização por nó.** `refresh --json` informa uma contagem por nó, ou somente a
   contagem da raiz e a origem com falha? Recomendação: contagem da raiz mais origem com falha no
   M1a; contagens por nó a partir de `result --query` até que a engine consiga informar sucesso
   parcial.
6. **O segredo em argv de `--credentials`.** Mantê-lo por compatibilidade, depreciá-lo em prosa, ou
   removê-lo? Recomendação: manter, avisar e tornar o arquivo o caminho documentado.
7. **Códigos de saída 6 e 7.** Congele-os após o inventário de despachantes (§12). Se um comando
   futuro precisar de uma classe de erro distinta, ele recebe 8, não uma renumeração.
8. **Substituições de endpoint com escopo de consulta.** `--source` mais
   `--host`/`--port`/`--database` em uma composição, ou nenhuma substituição? Recomendação: a
   forma `--source`, aplicada antes da comparação de endpoint da credencial.
9. **Execução autônoma do MADQL.** O formato de vinculação de origem e a autorização, o executor
   sem documento e a materialização do resultado, e o salvamento em um `.mad` são as escolhas em
   aberto nas decisões 13–15 da §8 de [`madql-spec.md`](madql-spec.html). Este rascunho cuida da
   invocação, do envelope de resultado e dos códigos de saída; ele não escolhe o design de
   vinculação ou armazenamento.

---

## 12. Registro de verificação

Executado em 2026-12-03 com um binário compilado a partir de `a84df882f` (engine 9.1,
`MADBuildInfo` `r5260`; `sourceDirty` era `true` no momento da execução porque este diretório de
rascunho não estava versionado) em um **Simulador do iOS** (iPhone 17, iOS 26.0). Nenhum
dispositivo físico iOS, binário nativo para macOS ou binário Linux/Windows foi executado nesta
revisão.

| Verificação | Resultado |
| --- | --- |
| `mad help`, `mad version --json` | A ajuda lista os oito comandos e formatos; o JSON de versão não tem `commandContractVersion` nem `madqlVersions` |
| `mad inspect` em `CLI/Fixtures/London.portable.mad` | Contêiner v1, quatro membros, 41 seções, 25 elementos |
| `mad schema` em `Samples/Reports/Chinook-Composition.mad` | Dois esquemas `Sqlite 3`, 11 tabelas cada |
| `mad query` na mesma composição | Imprime o SQL da consulta da primeira origem, não a raiz |
| `mad serve` `create` em `Samples/Reports/chinook.sqlite3` | Criou um documento, importou 11 tabelas |
| `mad serve` `add-table` ×2, `add-link`, `set-link-type` | Modelo de consulta com quatro colunas ativas depois que os elementos foram adicionados |
| `mad serve` `layout-model`, `add-element`, `set-element-content` | Adicionou um rótulo e três campos de dados; o modelo de layout os informou |
| `mad serve` `refresh` | `rowCount` 347, `elapsed` 0,055 s |
| `mad serve` `node-result` | 347 linhas, quatro colunas |
| `mad serve` `export` `json`, `json-report`, `csv` | Gravou 59.274 / 183.691 / 17.605 bytes |
| `mad serve` `write` e então `inspect`/`query` de execução única | O documento salvo reabre; a consulta mostra a junção |
| `mad serve` `create-empty` + `import-child` de `MySQL.employees.mad`, sem credenciais | A atualização falhou com o código 4 e `source {name, queryId, connectionString}` |
| O mesmo, com `sourceCredentials` e sem servidor | A atualização falhou com o código 4, "could not connect", mesmo objeto de origem |
| `mad refresh` de execução única na composição importada salva | O erro de texto nomeia `'employees'`; a saída é a falha de atualização 4 |
| `mad refresh` em `Samples/Reports/Chinook-Composition.mad` | 347 linhas, saída 0 |
| `mad refresh` em `CLI/Fixtures/London.portable.mad` aqui | Saída 4: o arquivo SQLite não está instalado neste simulador, então esta é uma falha de ambiente, não um resultado de consulta |

Lido do código-fonte em vez de executado: a imagem de runtime Linux e `verify-cli.sh`; a build
`mad.exe` do Windows e o uso do `serve` pelo shell WPF; as fontes e armazenamentos de credenciais
em `docs/developers/data-sources.md`; a atualização em staging e o namespace de cache em
`MADHeadlessDocument.m` e `MADDocumentStore.m`; as regras de projeção do grafo de consulta em
`MADQueryFull.m` e `MADQueryActiveQueryFields.m`; o compilador de entrada SQL e sua gravação de
`sqlSourceText` em `MADSQLQueryCompiler.m`; os manipuladores de layout e composição em
`MADCLIServe.m`.

Não verificado aqui: um dispositivo físico iOS (App Intents, marcadores com escopo de segurança,
Keychain, limites de segundo plano); uma CLI nativa para macOS; os binários Linux e Windows;
servidores MySQL, PostgreSQL ou SQL Server ativos; gravadores concorrentes disputando o mesmo
destino; e escala além da execução Chinook de 347 linhas. O esforço da portabilidade nativa para
macOS não é estimado até que as verificações da §8.1 sejam feitas.

### Referências

- [`docs/developers/cli.md`](cli.html) — o guia entregue da CLI.
- [`docs/developers/data-sources.md`](data-sources.html) — o contrato de origem,
  conexão e credenciais; a §3.5 é a vinculação autônoma que este rascunho adota.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — a
  tabela de métodos do `serve` e a fronteira de processo do Windows.
- [`docs/developers/sql-entry.md`](sql-entry.html) — o analisador, resolvedor, compilador e
  aplicação atômica de SQL existentes; o corpo SELECT do MADQL os reutiliza.
- [Relatórios de Composição](../composition.html) — o modelo por nó. O layout com escopo de
  consulta e o contrato de describe, node-result e export estão no registro interno
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — os métodos de autoria
  entregues; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — a verificação de ponta a ponta.
- [`madql-spec.md`](madql-spec.html) — a linguagem de definição de consulta e suas regras de
  representabilidade.

## Correções da etapa 2.1

Um salvamento explícito de uma prévia completa a promove pela transação de recibo de geração quando a definição não foi editada após a atualização, a prévia não foi limitada nem substituída, e “Salvar como” não altera onde uma fonte SQLite relativa é resolvida. A resposta do salvamento ganha `"promoted": true|false`; uma publicação com falha mantém a prévia e informa `promotionError`. Uma atualização do serve pode repetir ou reforçar a política de transporte com que a sessão foi aberta, mas um modo mais fraco, outro nome de servidor ou outro conteúdo de CA falha com `E_DENIED` antes de conectar. A escala decimal declarada do SQLite é preservada na execução e nas exportações CSV/texto.

