---
layout: default
title: "A interface do comando `mad` (rascunho)"
description: "O registro de design e o status dos marcos do contrato de comando headless `mad`: descoberta, cenários, layout, credenciais e viabilidade de plataforma."
lang: pt-BR
---

# A interface do comando `mad` (rascunho)

**Status (master, 2026-12-16).** O master atual (após a versão v0.8.0) implementa as Etapas 1, 2 e 3C da CLI, incluindo a superfície de comandos baseada em registro, credenciais e fixações de geração, MADQL autônomo (`run`/`check`/`plan` e os aliases `madql`), a persistência e autoria modernas de documentos MADQL na revisão 5 (`madql save`/`emit`/`apply` e `check --for-save`), a capacidade de contêiner `madql-definition`, parâmetros tipados de documento em `refresh`/`export` e identidade de parâmetros no recibo versão 2. O perfil de edição legado `MADQL 1;` permanece o limite estreito para documentos existentes. Jobs, o shell e MCP permanecem na Etapa 3; o adaptador iOS permanece proposto. A última versão pública estável, **v0.8.0** (tag `v0.8.0`, engine 9.1 r5164), é anterior a estas adições das Etapas 1/2/3C e ao MADQL: ela entrega os oito comandos originais (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`) e o protocolo de composição do `serve`, mas não os comandos das Etapas 1/2, MADQL, autoria de execução única nem a CLI nativa para macOS. A superfície de comando, as opções e a saída entregues estão documentadas em [`cli.md`](cli.html); a linguagem MADQL, a persistência de revisão 5 e o limite legado estão em [`madql-spec.md`](madql-spec.html). A tabela abaixo registra o status dos marcos no master; o texto de proposta que se segue é mantido como registro de design, com afirmações superadas marcadas em linha.

| Marco | Status | O que entrega no master |
|---|---|---|
| M1a descoberta e operação | **Entregue** | adições de `version`, JSON de `inspect`/`describe`/`query`/`refresh`/`result`, credenciais, `result` e fixações de geração |
| M1b MADQL autônomo | **Entregue** | `run`/`check`/`plan` (aliases `madql`), `sources list/show/test/schema`, `demo`; gramática candidato 2 e parâmetros tipados |
| M1b texto de consulta de documento existente | **Entregue** | `madql emit`, `madql apply`, `madql save`, `check --for-save`; persistência moderna de revisão 5 e perfil de edição legado estreito (veja [`cli.md`](cli.html) §3.12) |
| M2 autoria por texto | **Entregue** | `create`, `madql save/emit/apply`, `layout emit/init/check/apply/verify/preview/kinds`, `labels extract/check`, `sources capture/compare/check/apply`, `diff`, `compose init/check/build` |
| M3 CLI nativa para macOS | **Entregue** | `Mac/build.sh --cli`, `--install-cli DIR`, o binário em `MAD Designer.app` |
| M3 adaptador iOS | Proposto | ação de documento App Intent / Shortcuts (Etapa 3 ou posterior) |
| Credenciais | **Entregue** | perfis, vinculações, Keychain, Gerenciador de Credenciais, Secret Service (Linux), mapas de serviços, entrada de uso único, fixação de endpoint; `--credentials USER:PASS` em texto claro removido no master |
| Gerações | **Entregue** | recibo `generation.json` versões 1/2, `--generation`, `--cached`, `--max-age-seconds`; digest da declaração de parâmetros e impressão digital do valor com chave para documentos MADQL parametrizados |
| Substituições de endpoint na atualização | **Entregue** | `--source`/`--host`/`--port`/`--database` descrevem uma conexão descartável; `--param`/`--params` vinculam parâmetros declarados em documentos MADQL modernos; credenciais salvas continuam falhando fechado em uma divergência de endpoint |
| Layout, composição, jobs, shell, MCP | **Parcialmente entregue** | `layout`, `compose`, `labels`, `sources` e `diff` são entregues; `job`, `shell` e `mcp` são da Etapa 3 |

**Etapa 3C (implementada no master).** Programas MADQL modernos candidato 2 persistem na revisão 5 do store com tabelas normalizadas `RptqMADQL*`, texto canônico/digest verificado e identidades de ponte estáveis; repositórios que os contêm declaram as capacidades de contêiner 1.1 `madql-definition` e `query-composition`. `madql save|emit|apply`, `check --for-save`, os parâmetros de `refresh`/`export` de documentos e os ramos MADQL de `describe`/`query`/`validate` estão implementados. O perfil de edição legado `MADQL 1;` permanece inalterado e continua sendo o limite estreito. Gerações parametrizadas usam o recibo versão 2; a publicação e as leituras fixadas/em cache verificam o digest da declaração e a impressão digital HMAC do valor com chave sem armazenar valores de tempo de execução em texto puro.

As medições nas §1, §8 e §12 descrevem a linha de base anterior à Etapa 1 (`a84df882f`), cujo `CLI/Source` é idêntico à tag estável `v0.8.0`. Onde dizem que não existe CLI nativa para macOS, execução MADQL autônoma, saída JSON nem autoria de execução única, a tabela de status acima, as notas superadas em linha e [`cli.md`](cli.html) as substituem. O texto da proposta não é reescrito.

Cada afirmação abaixo está marcada como **Entregue**, **Proposto** ou **Em aberto**; notas **Superado** marcam o texto de proposta original que o master atual implementou de forma diferente ou mais tarde do que o previsto, e rótulos **Linha de base** marcam evidência anterior à Etapa 1.

- **Entregue** significa que o código-fonte do master atual ou uma execução de um binário do master atual o faz. Salvo indicação contrária, não descreve a versão estável `v0.8.0`, que antecede a Etapa 1 e a Etapa 2.
- **Proposto** é um requisito que este rascunho importaria a um marco nomeado (§10; normalmente a primeira versão utilizável). Salvo quando marcado como superado, não está implementado no master atual nem em nenhuma versão (por exemplo, os jobs, o shell e MCP da Etapa 3, e o adaptador iOS).
- **Em aberto** é uma decisão de produto ou de design que o mantenedor precisa tomar; as entradas registram onde o master atual resolveu a decisão.
- **Superado** marca texto de proposta histórico mantido para o registro de design; a nota indica o que o master atual implementa em seu lugar (e, quando relevante, o que a versão estável `v0.8.0` ainda faz).

A interface é medida em relação aos trabalhos que um chamador headless precisa concluir: um script
ou um job de build que abre, edita, executa e inspeciona um relatório sem o aplicativo. Essa
premissa não muda os comandos entregues; ela define os trabalhos contra os quais a interface é
medida.

---

**Adições do Stage 3D.** Documentos com consultas compostas (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), funções escalares, `CAST` ou `%` gravam a versão de linguagem 2 e declaram `madql-extended` (listada por `mad capabilities`); programas básicos permanecem na versão 1 com `madql-definition`. `mad credentials template DOC` deriva os mesmos identificadores de origem usados na atualização do documento (incluindo os símbolos de origem MADQL armazenados) e aceita opções explícitas `--transport`, `--server-name`, `--trust` e `--ca` como `credentials add`. Sobrescritas de transporte ou endpoint por invocação em `mad refresh` são somente de sessão e nunca publicam uma geração.

## 1. O que existe hoje

**Linha de base histórica.** As seções §1, §8 e §12 registram a CLI de oito comandos medida em `a84df882f`; o `CLI/Source` desse commit coincide com a tag estável `v0.8.0`. A superfície baseada em registro do master atual está documentada em [`cli.md`](cli.html); as afirmações abaixo de que não existem saída JSON, CLI nativa para macOS, execução MADQL autônoma nem autoria de execução única são superadas pela tabela de status acima.

### 1.1 O binário de execução única

Na linha de base, `mad <command> [options] <document.mad>` despachava oito comandos
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
`MADCLI.m`). O comando era o primeiro argumento posicional; o segundo era o documento.
Opções eram aceitas antes ou depois do comando, a grafia `--name=value` era aceita, e toda
opção `--` desconhecida era um erro de uso (`MADCLI.m:118-252` na linha de base). O master
atual analisa comandos através do registro em
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m);
o caminho registrado mais longo é o comando, opções aceitam `--name value` ou `--name=value`,
`--` encerra opções, opções escalares repetidas são erros, e `--json` seleciona o envelope da
§5.3.

| Comando | Comportamento da **linha de base** (`a84df882f`, mesmo código CLI que `v0.8.0`) | Saída de máquina então |
| --- | --- | --- |
| `inspect` | Lê somente o contêiner: formato, membros, gerador, store, WAL, miniatura, contagens de seções/elementos, pegada de cache. | Somente texto. |
| `schema` | Imprime o esquema capturado de cada `RptqDatabase` no documento, offline. Uma composição imprime o esquema de cada origem, por vez. | Somente texto. |
| `query` | Imprime o SQL que o `mainQuery` do documento gera. Em uma composição, isto resolve a consulta da origem padrão, não a raiz composta (§1.4). | Somente texto. |
| `refresh` | Abre, conecta, executa a atualização (composta ou comum), prepara um resultado e o publica. | Um resumo em stderr; saída 4 em qualquer falha de atualização. |
| `export` | Atualiza o documento e então grava o formato selecionado através de `MADReportExporterRegistry`. | Bytes para a saída padrão ou `--out`; saída 4 se a atualização falhar, 5 se a exportação falhar. |
| `write` | Reabre o documento de forma headless e o grava como uma cópia `.mad`. Não edita. | Um resumo em stderr; saída 5 em caso de falha. |
| `serve` | O processo JSON delimitado por linhas descrito na §1.3. Era a única superfície de autoria na linha de base. | Uma resposta JSON por requisição na saída padrão. |
| `version` | Imprime a identidade da engine; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` e `capabilities`. | JSON com `--json`. |

**No master atual (Etapa 2):** cada comando é uma entrada do registro com as opções globais, o
envelope JSON e o vocabulário de saída da §5.2; `inspect`, `schema`, `describe`, `query`,
`validate`, `refresh`, `result`, `export` e `write` aceitam todos `--json`; `describe` e
`inspect --json` expõem o grafo e as saídas; a seleção de nó usa um segundo operando `NODE` ou
`--query`/`--root`; `query` informa `mode` (`refresh` ou `preview`); `refresh --json` informa
`attempt` e `available`; `result` e `export --cached`/`--generation` leem o cache publicado
offline; `version --json` adiciona `appVersion`, `commandContractVersion` 2, `madqlVersions`
`[1]` e os tokens de capacidade das Etapas 1/2. `serve` não é mais a única superfície de
autoria; os comandos de autoria de execução única estão documentados em [`cli.md`](cli.html)
§3.10.

**Ordem de dados versus ordem renderizada.** Um resultado de dados — `node-result`, CSV, JSON
e a leitura de `mad result` — está na ordem de alias de coluna compilada da consulta
(`MADQuerySelectExpressionActiveFields.m`), porque essa mesma ordem é o SQL gerado e o esquema
do cache de linhas. Um relatório renderizado segue em vez disso a ordem dos elementos do
layout. Os dois são independentes e podem não coincidir: as linhas de dados do fixture Sales
são `amount, id, label`, enquanto sua tabela renderizada é `id, label, amount`. Este é o
contrato entregue, registrado em `CLI/Tests/run-sales-first-report-tests.sh`. O `mad run`
autônomo segue sua ordem explícita de saída, e `madql save` gera seu layout de tabela padrão
nessa ordem. **Atualização da Etapa 3C:** um documento moderno de revisão 5 persiste saídas
públicas ordenadas explícitas, então suas colunas de resultado seguem a ordem da projeção
escrita; uma folha salva legada `MADQL 1;` permanece `amount, id, label` como sua ordem compilada
de campos ativos, enquanto seu layout gerado é `id, label, amount`.

Na linha de base, os códigos de saída eram [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 sucesso,
1 uso, 2 documento ilegível, 3 banco de dados inacessível (somente os métodos de conexão do serve),
4 falha de atualização/consulta de execução única, 5 falha de exportação ou gravação. O `refresh`
de execução única informava *toda* falha de atualização como 4, incluindo uma credencial ausente e
um servidor inacessível (`CLI/Source/MADCLIRefresh.m` em `v0.8.0`); o código 3 não era usado pelo
caminho de execução única. **Superado no master:** o despachante do registro usa o vocabulário
de saída mais amplo de
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h):
0–9, 10 para `diff --exit-code` e 130 para cancelamento (§5.2). Os códigos 6, 7 e 8 estão
atribuídos, não reservados. `serve` mantém seus códigos de erro de linha de base 0–5 em seus
objetos de erro JSON.

Na linha de base `mad export` sempre atualizava primeiro, então não havia forma de renderizar o
cache publicado anterior sem contatar a origem (`CLI/Source/MADCLIExport.m` em `v0.8.0`). Isso
importava na §4.4. **Superado no master:** `mad export --cached` e `--generation` renderizam o
cache publicado sem conectar, e `mad result` o lê offline; a busca do exportador agora vive em
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m).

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

### 1.3 `mad serve` é a interface de sessão entregue

`mad serve` lê uma requisição JSON por linha e grava uma resposta por linha. É o contrato que o
shell WPF do Windows usa; [`docs/developers/build/windows.md`](build/windows.html) §6d registra a
forma do protocolo e a tabela de métodos, e
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) o exercita de ponta a ponta. Os
métodos se dividem em sete grupos (o grupo de recuperação é uma adição do master; a linha de
base tinha seis):

| Grupo | **Métodos entregues** |
| --- | --- |
| Sessão | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Recuperação | `recovery-list`, `recovery-checkpoint`, `recovery-discard`, `recovery-close`, `recovery-recover`, `recovery-adopt` (adicionados no master) |
| Conexão | `test-connection`, `connection`, `apply-connection` (opcional `query`) |
| Definição de consulta | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Layout | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Composição | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Dados e saída | `refresh` (opcional `rows`, `credentials`, `sourceCredentials`), `node-result` (opcional `query`, `summary`), `export` (opcional `path`, `query`, `generation`), `write` |

`export` trata uma `generation` fornecida como uma identidade revisada, não como uma dica: ela deve ser uma string não vazia que nomeie a geração do nó solicitado, e um token indisponível ou de outro nó falha sem alterar dados nem destino. Uma chave omitida mantém a semântica comum de exportação. Exportações para arquivo são preparadas ao lado do destino e movidas para o lugar apenas em caso de sucesso.

As constantes dos métodos estão em [`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) e o
despachante em `MADCLIServe.m:4386-4505`. As operações por trás deles são as mesmas fábricas e
auxiliares `MADSQLQueryDocument` que os designers do Mac e do Windows chamam; `add-table` espelha
`-addSchemaTableToQuery:`, `apply-sql` executa `MADSQLParser` → `MADSQLStatementResolver` →
`MADSQLQueryCompiler`, e `layout-model` lê o layout com escopo de consulta que o Designer edita.
O rascunho original subestimou que **um agente já podia fazer autoria substancial através do
binário `mad` da linha de base, falando o JSON do `serve`.** **Superado no master:** as mesmas
operações da engine também são alcançáveis através de comandos de autoria de execução única
(`create`, `madql save`/`emit`/`apply`, `layout ...`, `labels ...`, `sources ...`, `compose ...`,
`diff`), documentados em [`cli.md`](cli.html) §3.10; `serve` permanece a fronteira de sessão de
longa duração usada pelos aplicativos e adiciona o ciclo de vida de recuperação e campos de
geração.

`mad serve` tem estado: `create` e `create-empty` gravam o documento inicial, e depois disso toda
mutação edita o documento aberto; nada chega ao disco novamente até `write`. Um chamador que
edita em um processo e então executa um verbo de execução única em outro precisa executar `write`
primeiro.

**Onde cada interface se torna suficiente.** Na linha de base, o `mad serve` era suficiente para
todo passo de autoria e os verbos de execução única não. O M1a tornou suficientes a descoberta, a
atualização/resultado, as credenciais e a inspeção de layout a partir do shell sem adicionar
autoria. O M1b adicionou a edição de consulta MADQL. O M2 adicionou criação, aplicação de layout
e conveniências de composição de execução única. A §4.1 percorre o mesmo exemplo Chinook em cada
ponto; a tabela de marcos está na §10. **Superado no master:** os verbos de execução única
M1a/M1b/M2 estão implementados na Etapa 1/2 dentro do perfil de edição, e a execução MADQL
autônoma está implementada experimentalmente; `mad serve` permanece a fronteira de sessão de
longa duração para os aplicativos e edições incrementais. A narrativa original dos marcos é
mantida.

### 1.4 Lacunas de descoberta e saída da linha de base

Os itens registram os limites da linha de base (`a84df882f` / `v0.8.0`); cada um termina com o
status do master atual:

- **Linha de base:** `version --json` não tinha versão de contrato de comando nem de linguagem.
  **Superado no master:** `version --json` informa `commandContractVersion` 2, `madqlVersions`
  `[1]`, `appVersion` e tokens de capacidade, incluindo `madql-standalone-1`, `madql-core-1`,
  `inspect-json`, `result`, `credentials-v2`, `row-output`, `localization` e `generation-pin`.
- **Linha de base:** somente `version` honrava `--json`; outros comandos aceitavam a flag e a
  ignoravam. **Superado no master:** todo comando honra `--json` com o envelope da §5.3 exceto
  `help`, `completion` e `serve`, que rejeitam `--json` com `E_USAGE` (`help` escreve texto,
  `completion` escreve um script e `serve` é dono da saída padrão para seu protocolo de sessão),
  e `version`, que escreve seu objeto de identidade direto em vez de um envelope (veja §5.3).
- **Linha de base:** `inspect` informava contagens do contêiner, não o grafo de consulta, a
  lista de origens, as saídas ou o layout. **Superado no master:** `inspect --json` informa tipo
  de documento, raiz, cada consulta com flags/nome/driver/endpoint de folha/`endpointSHA256`/
  entradas de composição/chaves de saída, contagens de seção/elemento e disponibilidade de cache;
  o layout é lido através de `describe`/`layout emit`.
- **Linha de base:** `schema` imprimia os esquemas das origens mas não qual consulta usava qual
  origem. **Superado no master:** `schema --json` informa os esquemas capturados, enquanto
  `describe --json` informa driver, tabelas, campos, colunas, chaves de saída e metadados de
  consulta de um nó; `inspect --json` lista a pertinência das consultas.
- **Linha de base:** `query` em uma composição imprimia o SQL da consulta da primeira origem
  (verificado em `Samples/Reports/Chinook-Composition.mad`); o `query` do `serve` respondia `""`
  para uma raiz composta, e nenhum dos dois informava a definição da raiz. **Superado no
  master:** `query` aceita um nó (`NODE`, `--query` ou `--root`), imprime `inputs` e `graph` de
  um nó compositor (seu `sql` é vazio) e informa `mode` (`refresh` ou `preview`, este último com
  `--preview`).
- **Linha de base:** `refresh` não tinha contagem de linhas legível por máquina, tempo decorrido
  nem objeto de origem com falha. **Superado no master:** `refresh --json` informa `attempt`
  (`status`, `rowCount`, `elapsed`), `available` (`generation`, `rowCount`, `publishedAt`),
  `published` e, em caso de falha, um objeto de erro que nomeia a origem e a fase; veja
  [`cli.md`](cli.html) §3.3.
- **Linha de base:** `export` não conseguia selecionar um nó; o `export` do `serve` conseguia.
  **Superado no master:** `export` aceita um nó, `--cached` ou `--generation` para renderizar um
  resultado publicado sem conectar, e as mesmas substituições de endpoint somente de sessão que
  `refresh`.
- **Linha de base:** `write` copiava um documento e não conseguia salvar edições feitas por
  outro processo. **Master atual:** `write` continua sendo uma cópia de ida e volta e não salva
  edições de outro processo; edições de execução única são gravadas em um novo documento por
  `madql apply`, `layout apply`, `sources apply`, `compose build` e `create` (edição no lugar não
  é fornecida).

O guia público da CLI, [`docs/developers/cli.md`](cli.html) §1, costumava dizer que a CLI "não
projeta documentos". Isso era falso para o `mad serve` já na linha de base e é falso para os
comandos de autoria de execução única do master atual; o guia publicado distingue os verbos de
relatório dos comandos de autoria e do `serve`. Este rascunho continua sendo o registro de design
e o contrato prospectivo para as etapas restantes.

---

## 2. O que este rascunho muda, e o que não muda

**Nota de status.** O master atual implementou a engine única de autoria, os membros de descoberta aditiva e a maior parte da superfície de execução única na Etapa 1/2, mas não todo detalhe de compatibilidade abaixo; as notas em linha indicam as diferenças e a versão estável `v0.8.0` antecede estas mudanças.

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

**Superado / implementado no master:** o despachante compartilhado baseado em registro e os comandos de execução única (`create`, `madql`, `layout`, `labels`, `sources`, `compose`, `diff`, credenciais) estão implementados; `mad credentials` foi entregue como perfis nativos/mapas de serviços/entrada de uso único em vez da vinculação baseada em arquivo esboçada na §4.4. O texto original da regra é mantido.

**Proposto, compatibilidade — superado no master.** O rascunho manteve o analisador
permissivo legado dos oito comandos de linha de base e aplicou as regras estritas da §5 apenas
aos comandos novos. A Etapa 1/2 substituiu o analisador legado pelo único analisador de
registro: todos os comandos, incluindo os sete verbos de relatório originais, agora rejeitam
opções escalares repetidas, opções desconhecidas e valores ausentes como erros de uso, aceitam
`--` para encerrar opções e informam o vocabulário de saída da §5.2. Eles continuam aceitando
`--name=value`, `--format` e `--out` onde documentado (com aliases `-o`/`-f`), mas
`--credentials USER:PASS` em texto claro foi removido no master. A versão estável `v0.8.0`
ainda tem o antigo analisador permissivo.

**Proposto, descoberta aditiva — implementado no master.** `mad version --json` informa
`commandContractVersion` 2 (o rascunho previa 1), `madqlVersions` `[1]`, `appVersion` e os
tokens de capacidade, incluindo `madql-core-1`. O JSON abaixo é a proposta inicial de versão 1
e é mantido como histórico; uma engine mais antiga omite os membros.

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

**Em aberto — resolvido no master.** Em `version --json`, o array de capacidades existente
carrega tokens de linguagem (`madql-standalone-1`, `madql-core-1`) junto com `madqlVersions`;
`grammarProfiles` é emitido por `mad capabilities --json`, não por `version --json`, e lista
`standalone-1` e `document-1`; `parameters` ali informa o suporte a parâmetros declarados. A
recomendação da linha de base de manter o array e adicionar `madql-core-1` nele, em vez de
introduzir um objeto `languages` separado, é o que foi entregue. **Etapa 3C:** o array de
capacidades também carrega `madql-definition` junto com `query-composition` quando a build
entende documentos de revisão 5.

**Não objetivos.** Este rascunho não adiciona uma segunda linguagem de consulta (o MADQL está no
arquivo companheiro), um segundo compilador SQL (o caminho existente do `MADSQLParser` é
reutilizado), um segundo modelo de layout (`layout-model` é o modelo), um armazenamento de
credenciais na engine, nem uma engine de federação. Ele não muda o formato `.mad` nem a revisão
do store. **Superado na Etapa 3C:** o formato `.mad` e a revisão do store mudaram para documentos
MADQL modernos — contêiner 1.1 com capacidade `madql-definition` em `requirements.plist` (junto
com `query-composition`), revisão 5 do store com a extensão normalizada `RptqMADQL*`, e recibo
versão 2 para publicações parametrizadas. A frase original é mantida como a declaração de escopo
do rascunho.

---

## 3. A superfície de execução única proposta

**Nota de status.** A maioria dos comandos desta superfície foi entregue no master na Etapa
1/2 (M1a, M1b e M2), com as diferenças indicadas abaixo e documentadas em [`cli.md`](cli.html).
O bloco de sintaxe é a proposta original, não o conjunto de opções entregue; trate-o como o
registro de design.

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # shipped on master (experimental; editing profile)
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a; shipped on master
             check LAYOUT --against DOC [--query ID] [--json]   # M2; shipped on master
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2; shipped on master
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` e `BASE` são caminhos. `PROGRAM` é `-` para a entrada padrão. Em `emit`, `--out -` ou nenhum
`--out` seleciona a saída padrão. Um caminho que contém espaços é um único elemento de argv; a
ferramenta não faz expansão de glob.

**Entregue no master:** os comandos M1a/M1b/M2 estão implementados com os conjuntos de opções e
envelopes de [`cli.md`](cli.html) §3.10. A sintaxe acima é a proposta original; em particular a
forma entregue de `create` é `NEW (--empty | --driver TOKEN [connection])`, a família de
credenciais usa perfis nativos/mapas de serviços e entrada de uso único (sem
`--credentials-file` ou `--credentials USER:PASS`), e `madql save` exige `--bindings` mais um
snapshot de esquema ou catálogo ao vivo. **Etapa 3C:** `madql save|emit|apply` aceitam programas
modernos candidato 2 e persistem/leem/atualizam documentos de revisão 5; `check --for-save` exige
`--bindings` mais `--live` ou `--snapshot` e valida programas modernos assim como programas
legados; `refresh` e `export` ao vivo aceitam `--param NAME=JSON` repetível e `--params FILE` para
documentos MADQL modernos. `result` e exportações em cache verificam recibos de geração
parametrizados contra os valores efetivos de parâmetros do chamador.

`mad madql run` é o fluxo de trabalho autônomo: executa o programa contra origens vinculadas
pelo chamador e retorna um resultado tabular; nenhum `.mad` é necessário. `mad madql apply` é o
fluxo de trabalho de edição de documento existente: substitui predicados e ordenação em um
documento base enquanto preserva seu layout, identidades de campo e estado ao redor, e recusa
mudanças estruturais (tabela, alias, junção ou vinculação de saída) com `E_UNSUPPORTED` (uma
projeção de folha incompleta é `E_UNREPRESENTABLE`). `--against DOC` em `run` opcionalmente
resolve nomes de origem a partir das origens de um documento; não é obrigatório. **Superado no
master:** `madql save` é entregue como a ponte de um programa autônomo para um novo documento
`.mad`; programas modernos candidato 2 persistem como documentos de revisão 5 com saídas públicas
explícitas, expressões, relações `WITH`, junções, agrupamento e parâmetros, enquanto programas
legados `MADQL 1;` mantêm o perfil de edição estreito. Ele exige `--bindings` e um snapshot de
esquema (`--snapshot`) ou captura ao vivo, recusa formas não representáveis com
`E_UNREPRESENTABLE` antes de gravar e não substitui um destino existente (`E_CONFLICT`). O
rascunho original tratava `save` como ponte futura; veja [`cli.md`](cli.html) §3.10–3.12 e
[`madql-spec.md`](madql-spec.html).

### 3.1 O que cada versão torna suficiente

| Interface | Para o que é suficiente | Exemplo Chinook |
| --- | --- | --- |
| Hoje: `mad serve` | Todo passo de autoria e operação; os verbos de execução única apenas leem, executam e copiam | Criar, adicionar tabelas e a junção, criar o rótulo e os campos de dados, atualizar, exportar, salvar |
| Hoje: execução única | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Ler o documento salvo, atualizá-lo, exportar CSV |
| M1a: descoberta e operação de execução única | JSON de `inspect`/`describe`/`query`/`refresh`/`result`, `layout emit`, arquivo de credenciais | Descobrir o grafo salvo, atualizar com uma vinculação, ler o resultado anterior, emitir o layout |
| M1b: texto de consulta de execução única | `mad madql check`/`emit`/`apply` para um grafo existente | Mudar um predicado ou junção sem tocar no layout |
| Execução autônoma (entregue no master, experimental) | `mad madql run` com vinculações e credenciais; nenhum `.mad` | Unir billing e ledger sem relatório |
| M2: autoria de execução única | `mad create`, `layout check`/`apply`, verbos de composição, `export --query` | Criar a partir de um diretório vazio, aplicar uma consulta e um layout, exportar um nó |

**Status no master:** cada linha exceto a linha de base original `Today` está implementada
(M1a, M1b, execução autônoma, M2) ou parcialmente em M3 (CLI nativa para macOS entregue;
adaptador iOS proposto). Os jobs, o shell e MCP da Etapa 3 permanecem não implementados. A
tabela mantém o plano de marcos.

**O M1a não adiciona um segundo caminho de autoria para layout ou composição.** Esses trabalhos já
executam através de `mad serve`; o M1a adiciona descoberta, atualização/resultado, credenciais e
inspeção de layout. O M1b adiciona a edição de consulta MADQL. O M2 adiciona `mad create`,
`mad layout apply` e conveniências de composição. O M3 adiciona o binário nativo para macOS
(entregue no master) e o adaptador iOS (ainda proposto).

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
| `mad madql save` (entregue no master, experimental) | Gravação no store e alocação de id; lowering do perfil de edição | Perfil estreito: uma tabela por folha, todo campo armazenado projetado, layout de tabela gerado; recusa agregados, `GROUP BY`, múltiplas ordenações e folhas multitabela com `E_UNREPRESENTABLE` |
| `mad layout` | `serve` `layout-model` e as nove mutações | Um emissor JSON canônico; um aplicador em staging com verificação de conflitos |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 e §3.5 | O arquivo de vinculação e o verificador de endpoint; nenhum armazenamento na engine |

**Superado no master:** os mapeamentos acima estão implementados na Etapa 1/2, exceto onde
indicado; a coluna "Novo trabalho na engine" registra o que a proposta esperava, não trabalho
restante. O perfil de edição legado é compartilhado por `madql save`, `madql emit`, `madql apply`
e `check --for-save` em
[`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m).
O perfil legado é deliberadamente estreito: uma folha lê uma tabela e projeta todos os campos
armazenados (com predicados opcionais e no máximo uma ordenação); uma consulta compositora une
consultas armazenadas por igualdade, projeta chaves de saída nomeadas e pode ter predicados e no
máximo uma ordenação. Agregados, `GROUP BY`, múltiplas ordenações, folhas multitabela e aliases de
saída de folha são recusados com `E_UNREPRESENTABLE` antes de qualquer byte ser gravado. O
`madql apply` legado substitui apenas predicados e ordenação; mudanças estruturais são recusadas
com `E_UNSUPPORTED` e vinculações de campo ausentes com `E_BINDING`. **Etapa 3C:** programas
modernos candidato 2 usam `MAD/Source/MADQL/MADQLDocumentPersistence`, `MADQLDocumentAuthoring` e
`MADQLDocumentRefresh` com a extensão de store de revisão 5; `save` cria um documento de revisão
5 em contêiner 1.1, `emit` regenera texto canônico verificado contra o digest armazenado, e
`apply` preserva identidade de layout/campo para edições compatíveis. Veja [`cli.md`](cli.html)
§3.12 e [`madql-spec.md`](madql-spec.html).

---

## 4. Cenários

Cada cenário nomeia o trabalho, mostra a sequência da **linha de base** registrada em
`a84df882f`/`v0.8.0`, depois a forma **proposta** de execução única e então as lacunas
registradas na linha de base. As sequências da linha de base foram executadas onde a §12 diz
isso. No master atual, os comandos de execução única M1a/M1b/M2 e o MADQL autônomo estão
implementados experimentalmente (Etapa 1/2) com os limites do perfil de edição indicados abaixo
e em [`cli.md`](cli.html); as sequências propostas originais são mantidas como registro de
design, não como afirmação de que não estão implementadas. Os jobs, o shell e MCP da Etapa 3 e o
adaptador iOS permanecem não implementados.

### 4.1 De um diretório vazio a um relatório finalizado

**Trabalho.** Descobrir o esquema de uma origem, criar um relatório, definir sua consulta, projetar
um layout básico, atualizá-lo, inspecionar o resultado e exportar um relatório finalizado.

**Entregue na linha de base.** `mad serve` já conclui este trabalho. A sequência abaixo é condensada de uma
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

- O modelo de layout (`layout-model` do `serve`, ou `mad layout emit`, entregue no master) fornece toda seção e
  elemento com sua vinculação de campo (`field`), seção (`section`), quadro (`x`, `y`, `w`, `h`),
  tipografia e tamanho do papel. Não precisa de conexão.
- `export --format json-report` fornece a caminhada pelas páginas:
  `report.pages[].sections[].rows[].lines[]`, com o `kind`, o `frame` e o `text` resolvido de cada
  linha. Ela prova que os campos chegaram à página e foram renderizados. Ela atualiza, então precisa
  de uma origem alcançável ou de um cache publicado; no master `export --cached` renderiza o cache
  publicado sem conectar, e `mad result` (ou `node-result` em processo) o lê offline.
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

**Superado no master:** `mad describe`, `mad layout emit` e `mad create` foram entregues na
Etapa 1/2; os rótulos M1a/M2 registram o plano original.

**Proposto, M2.** O pipeline somente de texto:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Superado no master:** este pipeline está implementado dentro do perfil de edição (por exemplo
`mad create`, `mad describe`, `mad madql apply`, `mad layout apply`, `mad refresh`,
`mad export`). Um programa fora do perfil de edição (agregados, `GROUP BY`, múltiplas
ordenações, folha multitabela) é recusado com `E_UNREPRESENTABLE` antes de gravar.

**Lacunas da linha de base e status no master.** (a) **Linha de base:** a superfície de
execução única não conseguia criar nem editar. **Superado no master** para autoria dentro do
perfil de edição (`create`, `madql save/emit/apply`, `layout
init/emit/check/apply/verify/preview/kinds`, `sources ...`, `labels ...`, `compose
init/check/build`, `diff`); a edição no lugar do documento de entrada continua não fornecida.
(b) **Linha de base:** `add-element` cobria seis tipos — rótulo estático, campo de dados,
agregado, imagem, linha, código de barras — e não os tipos chave de grupo, gráfico, fórmula,
lista de funções de agregação, espaço em branco ou vínculo de rótulo que o modelo de documento
declara
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
**Master atual:** `layout kinds --json` informa suporte de criação/edição/renderização para
`static-label`, `line`, `data-field`, `aggregate`, `barcode`, `image` e `group-key`; `formula`,
`chart` e `label-link` são somente emit (não criados, editados, pré-visualizados nem
renderizados), e elementos de lista de funções de agregação e espaço em branco não são
suportados pelo modelo de intercâmbio; `serve` `add-element` ainda aceita apenas os seis tipos da
linha de base. (c) O modelo de layout v1 registra o número `row` de um elemento, mas `layout
apply` associa elementos à primeira linha de uma seção e não expõe um array de linhas; adicionar
linhas a uma faixa continua não suportado. (d) Ainda não há primitiva de ordem z além do
posicionamento de seção e da ordem do layout. (e) **Superado no master em parte:** `layout
check` valida um modelo offline, `layout verify` percorre uma geração publicada e informa
defeitos de renderização como elementos fora da página ou vazios, e `mad diff --scope layout`
compara layouts por significado; somente `export --format json-report` prova a caminhada pelas
páginas renderizadas (§7).

**Primeira versão ou depois.** `mad create` e `mad describe` foram entregues na Etapa 1/2. Os
tipos de elemento ausentes e a autoria de linhas continuam sendo trabalho futuro na ordem em que
o produto precisar deles. Elementos de gráfico, fórmula e vínculo de rótulo precisam de
contratos de renderização/edição e superfícies de designer, não apenas de um braço do serve (a
chave de grupo agora renderiza no modelo de layout; fórmula, gráfico e vínculo de rótulo
continuam somente emit). Não afirme "paridade de layout" até que o teste de aceitação da §7
passe.

### 4.2 Abrir um documento existente, descobri-lo, mudar uma coisa e provar que o resto sobreviveu

**Trabalho.** Abrir um `.mad`, descobrir seu conteúdo e suas capacidades, fazer uma mudança
direcionada, salvá-lo, e verificar que o conteúdo não relacionado do relatório sobreviveu.

**Entregue na linha de base.** `mad inspect` informa o contêiner; `mad schema` informa o esquema de cada origem;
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

**Superado no master:** `mad inspect --json`, `mad describe`, `mad query`, `mad result`,
`mad madql emit`/`apply` e `mad layout emit` foram entregues na Etapa 1/2; as opções e envelopes
entregues estão em [`cli.md`](cli.html) §3.3 e §3.10. `madql apply --json` informa `path`,
`bytes` e `queries`, não um relatório detalhado de mudanças por nó/campo; prove a preservação com
comparações de `mad diff`, `madql emit` e `layout emit`. **Etapa 3C:** documentos modernos de
revisão 5 suportam edições de alias e ordem de projeção que preservam identidade de campo/layout;
`madql emit` regenera texto canônico a partir da estrutura armazenada; e
`describe`/`query`/`validate` informam `driver: "madql"` com saídas públicas ou texto canônico.

**Proposto, M2.** `mad layout apply` torna a metade de layout editável por texto; até então, a
metade de layout é o `layout-model` do `serve` mais suas mutações.

**Superado no master:** `mad layout check` e `mad layout apply` foram entregues na Etapa 2,
junto com `layout init`, `layout verify`, `layout preview` e `layout kinds`.

**Lacunas da linha de base e status no master.** Na linha de base não havia digest nem diff de
conteúdo entregues; `inspect` não conseguia responder "quais consultas e saídas este documento
tem?"; `query` não era de execução única com escopo de consulta; e o modelo de layout só estava
disponível através de `serve`. **Superado no master:** `mad diff` compara documentos por
significado e `--if-match` fixa um digest SHA-256 nos comandos `apply` (`E_CONFLICT` em caso de
divergência); `inspect --json` informa o grafo, `describe --json` informa tabelas, campos,
colunas e chaves de saída, e `query` seleciona um nó e informa `mode`; `layout emit` grava o
modelo de layout versionado offline. Uma mudança para um novo caminho ainda cria um novo
namespace de cache, então o documento revisado não tem linhas em cache mesmo que a base tivesse
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); a verificação deve
comparar a definição, não o cache.

### 4.3 Construir uma composição a partir de relatórios em conexões diferentes

**Trabalho.** Construir uma composição a partir de relatórios usando conexões de banco de dados
diferentes, inspecionar seu grafo e chaves de junção, atualizá-la, e identificar a origem com
falha quando uma conexão está indisponível.

**Entregue na linha de base.** A autoria de composição é do `serve`:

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
([`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Proposto, M1a.** `mad inspect --json` deve expor o mesmo grafo: tipo de documento, raiz,
`isRoot`/`isComposing`/nome/id de cada consulta, driver e endpoint de cada folha (nunca um
segredo), as entradas upstream de cada consulta de composição, links e saídas ordenadas. `mad
refresh --json` deve retornar o objeto de origem com falha em caso de falha e a contagem de linhas
da raiz em caso de sucesso. `mad result --query N --json` deve ler um nó sem atualizar.

**Superado no master:** `inspect --json` informa o grafo (flags/nomes de consulta, endpoints de
folha com `endpointSHA256`, entradas de composição, chaves de saída, contagens de
seção/elemento); `refresh --json` informa `attempt`, `available`, `published` e um erro que
nomeia a origem com falha; `result` seleciona um nó e lê offline. `describe` e `query` expõem
definições de nível de nó.

**Proposto, M2 — implementado de forma diferente no master.** A autoria de composição foi
entregue como `mad create --empty` e a família de manifestos `mad compose init --input
NAME=DOC... --out MANIFEST`, `mad compose check MANIFEST` e `mad compose build MANIFEST --out
NEW` (importações, junções, tipos e saídas offline); não há comando `mad import` ou
`mad compose input/outputs`. Veja [`cli.md`](cli.html) §3.10.

**Lacunas da linha de base e status no master.** (a) Na linha de base não havia autoria de
composição nem leitura/exportação por nó de execução única. **Superado no master em parte:** a
autoria de composição existe através dos comandos de manifesto `compose init/check/build` e
`create --empty`, e `describe`, `query`, `result` e `export` selecionam um nó. Edições
incrementais do grafo (`add-link`, `set-link-type`, `add-upstream`, `set-root-outputs`) continuam
métodos do `serve`; não há `mad import` nem `mad compose input/outputs` de execução única. (b)
**Superado no master:** `inspect --json` lista cada consulta com seu driver/endpoint de folha e
entradas de composição, e `describe --query` informa tabelas, campos, colunas e chaves de saída
de um nó; `schema` sozinho ainda imprime os esquemas de origem capturados. (c) **Superado no
master:** `mad query DOC --root` ou `--query ID` imprime o SQL de um nó ou `inputs`/`graph` e
`mode` de um nó compositor. (d) **Superado no master:** `refresh` e `export` aceitam `--source
ID`/`--source NAME` com `--host`/`--port`/`--database` para uma conexão descartável; um documento
com várias folhas de origem deve nomear uma, uma folha que compartilha uma definição de banco de
dados com uma irmã é recusada em vez de redirecionada, vinculações de credenciais salvas
continuam falhando fechado em uma divergência de endpoint, e uma substituição é uma prévia
somente de sessão (`published: false`). A ambiguidade da linha de base em
`MADCLIApplyConnectionOverrides` (`MADCLI.m:254-301` em `v0.8.0`) desapareceu; veja
[`cli.md`](cli.html) §3.3.

### 4.4 Executar um relatório salvo de forma autônoma, e distinguir zero linhas de falha

**Trabalho.** Executar um relatório salvo usando uma vinculação de credencial estabelecida, e
distinguir uma execução bem-sucedida com zero linhas de uma atualização que falhou e deixou um
cache anterior intacto.

**Entregue na linha de base (versão estável v0.8.0).** `mad refresh report.mad --credentials
user:pass` sai com 0 em caso de sucesso e 4 em qualquer falha; ele escreve `refreshed N rows in
S s` em stderr. Um sucesso com zero linhas, portanto, imprime `refreshed 0 rows` e sai com 0;
uma falha sai com 4 e imprime o erro. Com `--quiet`, o resumo de sucesso é suprimido e o código
de saída é o único sinal. Não havia mapa de credenciais por origem no verbo de execução única,
então uma composição com duas origens autenticadas independentemente não podia ser executada de
forma autônoma pelo binário da linha de base; o mapa `sourceCredentials` do `serve` conseguia.

**No master atual:** o `--credentials USER:PASS` em texto claro argv foi removido. Senhas são
fornecidas através de um modo de credencial (`--store user` no Keychain/Gerenciador de
Credenciais/Secret Service, `--credential-map` com `--credential-dir`, `--prompt`,
`--credentials-stdin`, ou `--password-stdin` com `--expect-endpoint`); perfis vinculam um endpoint
normalizado e liberam um segredo apenas em correspondência exata. `refresh --json` informa
`attempt`, `available` e `published`; `mad result` e `mad export --cached`/`--generation` leem o
cache publicado offline sem conectar. Veja [`cli.md`](cli.html) §3.3–3.4.

A garantia de cache da §1.2 é real: uma atualização que falha deixa o resultado publicado anterior
intacto. Na linha de base `mad export` sempre atualizava primeiro, então a superfície de execução
única não conseguia renderizar o cache sobrevivente após uma atualização que falhou. Somente o
`node-result` do `serve` lia o resultado publicado sem atualizar. **Superado no master:**
`mad result` e `mad export --cached` (ou `--generation`) leem o resultado publicado offline, e
`refresh --json` informa tanto a tentativa quanto a geração `available` sobrevivente. Reabrir um
documento também carrega seu cache publicado sob o mesmo caminho; uma cópia em um novo caminho
não. **Etapa 3C:** uma atualização ao vivo de um documento MADQL moderno aceita `--param
NAME=JSON` e `--params FILE` e valida os valores antes de credenciais ou conexões. Uma atualização
parametrizada publica recibo versão 2 com `parameterDeclarationDigest` e um
`parameterValueFingerprint` com chave; `result`, `export --cached` e leituras fixadas verificam
essas identidades contra os valores efetivos do chamador e falham fechadas com `E_GENERATION` em
divergência ou chave ausente. Nenhum valor de parâmetro em tempo de execução em texto puro é
armazenado no documento, cache, recibo ou logs.

**Proposto, M1a — implementado no master com uma interface de credenciais diferente.** As
garantias do contrato (credenciais fora do documento, vinculação de endpoint, falha fechada em
divergência, sem segredo em argv) foram entregues, mas não o arquivo de credenciais `--file
FILE` nem a opção `--credentials-file` esboçados abaixo. O master atual usa perfis nativos de
credenciais e mapas de serviços (`--store user`, `--credential-map` com `--credential-dir`, e
entrada de uso único) mais a família `mad credentials` (`status`, `add`, `list`, `check`,
`remove`, `link`, `uses`, `rotate`, `enable`, `disable`, `delete`, `template`). Veja
[`cli.md`](cli.html) §3.4 e [`docs/developers/data-sources.md`](data-sources.html). A proposta
original é mantida:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

O arquivo proposto tinha como chave o caminho absoluto canônico do relatório e o id de consulta
da origem, e cada vinculação registrava o endpoint normalizado (driver, host, porta efetiva,
banco de dados e a instância do SQL Server quando usada). Uma credencial só era liberada quando o
endpoint efetivo coincidia com o registrado; caso contrário, a atualização falhava antes de
conectar, nomeava a origem e imprimia ambos os endpoints. O arquivo tinha modo 0600 e pertencia
ao executor. **Superado no master:** `--credentials USER:PASS` foi removido em vez de mantido
por compatibilidade, e a interface de mapa de serviço/perfis nativos substituiu o arquivo único
de credenciais; as regras de correspondência de endpoint e falha fechada permanecem.

`mad refresh --json` relata tanto a tentativa quanto o resultado atualmente disponível para a
consulta selecionada:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**Nota de implementação:** o envelope `refresh --json` do master usa `attempt.status` `"ok"` ou
`"failed"`, inclui `published` e `commandContractVersion` de nível superior e, em caso de falha,
coloca o `error` tipado no nível superior (com a origem com falha); o aninhamento
`attempt.error` e o valor `"succeeded"` nos exemplos propostos abaixo não foram entregues. A
distinção `attempt`/`available` e o comportamento de zero linhas/falha estão implementados; a
forma exata está em [`cli.md`](cli.html) §3.3.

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
`attempt.error.source` nomeia a folha com falha; `query` identifica o nó cujo resultado
anterior está disponível. Um novo caminho não tem `available`; `mad result` erra e nomeia a
consulta.

**Lacunas da linha de base; superadas no master.** Existem um armazenamento nativo de
credenciais e uma vinculação de endpoint por origem (perfis, Keychain/Gerenciador de
Credenciais/Secret Service, mapas de serviços somente leitura), e `mad result --query N` /
`export --query N` leem um nó offline. Não há uma opção única `--credentials-file` nem `mad
credentials add --file FILE`; o contrato de credenciais entregue é o de [`cli.md`](cli.html)
§3.4. `mad credentials add` continua sem precisar de conexão: lê os campos armazenados da origem
e normaliza o endpoint; alterar o endpoint invalida a vinculação, e `apply --out NEW` produz um
novo caminho sem vinculação.

**Em aberto — resolvido de forma diferente no master.** `mad refresh` e `export` aceitam
`--source ID` mais `--host`/`--port`/`--database` como uma prévia com uma conexão descartável
que nunca publica nem edita o documento; credenciais salvas continuam fixando seu endpoint
armazenado e falham fechado com `endpoint_mismatch`. Operadores testam uma réplica com
credenciais de uso único ou um mapa de serviço reprovisionado. Veja [`cli.md`](cli.html) §3.3.

### 4.5 Executar um programa MADQL autônomo contra origens configuradas

**Trabalho.** Unir duas tabelas de sistemas de banco de dados diferentes que nunca apareceram em
um relatório. Este é o alvo do MADQL; ele não precisa de um `.mad`, de um grafo de relatório nem de
um layout.

**Entregue no master (experimental).** MADQL autônomo está implementado na Etapa 1 e entregue
experimentalmente: `mad run` (`madql run`), `check` e `plan` analisam e executam o programa da
§0.1 contra origens vinculadas pelo chamador, e `mad demo` cria um exemplo local de duas
origens. A proposta original de invocação abaixo é mantida; credenciais entregues usam um modo de
credencial em vez de `--credentials-file`.

O programa é o exemplo da §0.1 em `madql-spec.md`; `billing` se vincula a uma origem MySQL e
`ledger` a PostgreSQL. O chamador fornece vinculações não secretas e um arquivo de credenciais
separado:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

A invocação entregue está documentada em [`cli.md`](cli.html) §3.2; ela usa o mesmo arquivo
`--bindings` mais um modo de credencial (`--store user`, `--credential-map` com
`--credential-dir`, `--prompt`, `--credentials-stdin` ou `--password-stdin` com
`--expect-endpoint`) em vez de `--credentials-file`.

O arquivo de vinculações contém apenas os campos de driver e endpoint; as credenciais ficam fora
dele e fora do programa. Uma vinculação ausente ou não verificada é uma falha de validação
(saída 6); uma origem que não consegue conectar ou que rejeita uma credencial é uma falha de
execução (saída 4). `--against report.mad` opcionalmente resolve os nomes a partir das origens de
um documento; o texto do programa não muda. **Superado no master:** `mad madql save` é entregue
como a ponte que armazena um programa em um novo documento `.mad`; programas modernos candidato
2 são persistidos como documentos de revisão 5 com texto canônico/digest verificado e identidades
de ponte, enquanto programas legados `MADQL 1;` mantêm o perfil de edição. Ele exige `--bindings`
mais um snapshot de esquema ou captura ao vivo, recusa programas não representáveis com
`E_UNREPRESENTABLE` e um destino existente com `E_CONFLICT`, e gera um layout de tabela. Não é
mais trabalho futuro; veja [`cli.md`](cli.html) §3.10–3.12 e [`madql-spec.md`](madql-spec.html).
**Etapa 3C:** `refresh`/`export` autônomos e de documento aceitam parâmetros tipados declarados
(`--param NAME=JSON`, `--params FILE`) validados antes de conexões; documentos parametrizados usam
o recibo de geração versão 2 com digest da declaração e impressão digital HMAC do valor com chave.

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

**Nota de implementação:** o envelope entregue adiciona `commandContractVersion`, `returned`,
`truncated` e campos de coluna `key`/`encoding`; veja [`cli.md`](cli.html) §3.2 para a saída
real. A forma acima é a intenção de design (colunas ordenadas, linhas tipadas, contagem de
linhas).

`--format csv` e `--format text` gravam a mesma tabela; `--out` a grava em um arquivo. O resultado
é uma tabela, não um `.mad`: `apply` é o fluxo de trabalho de edição separado, que recebe
`--against BASE --out NEW` e preserva o layout, os agrupamentos, as origens e os metadados da base.

**Status.** Este fluxo de trabalho e os perfis de documento foram entregues no master: programas
autônomos têm projeção independente de layout e um executor sem documento; programas modernos
candidato 2 persistem como documentos de revisão 5 com linhas de definição normalizadas, texto
canônico/digest, identidades de ponte estáveis e parâmetros tipados; o perfil de edição legado
`MADQL 1;` permanece o subconjunto estreito representável descrito em [`cli.md`](cli.html) §3.12
e [`madql-spec.md`](madql-spec.html). O parágrafo de dependência é mantido como o registro de
planejamento original; a sequência de marcos da §10 permanece inalterada no restante.

---

## 5. O contrato de shell e automação

### 5.1 Invocação

**Status no master.** As regras de invocação abaixo estão implementadas pelo analisador baseado
em registro
([`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m))
para todos os comandos, incluindo os sete verbos de relatório originais; a exceção é a nota de
compatibilidade da §2 (as antigas regras permissivas não foram mantidas no master). `help`
escreve texto, `completion` escreve um script e `serve` é dono da saída padrão para seu protocolo
de sessão; os três rejeitam `--json` com `E_USAGE`. A versão estável `v0.8.0` antecede este
analisador.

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

**Superado no master:** o analisador legado permissivo não foi mantido; o único analisador de
registro aplica as regras acima (incluindo erros de opção repetida, valor ausente e opção
desconhecida, e `--`) a todos os comandos. A linha de base estável `v0.8.0` mantém o analisador
legado permissivo.

### 5.2 Fluxos e status de saída

**Entregue no master.** Resultados vão para a saída padrão; progresso, avisos e diagnósticos vão
para stderr. `--quiet` suprime stderr informativo mas nunca um erro. `--verbose` adiciona detalhe
a stderr e nunca à saída padrão. Comandos não perguntam implicitamente; a opção explícita de
credencial `--prompt` lê um usuário e uma senha oculta do terminal, e `--non-interactive` rejeita
perguntas antes de qualquer E/S. Entrada redirecionada de uso único é suportada. Esta convenção e
o único analisador estão implementados em
[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m)
e
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m).

| Saída do processo | Significado | Aplica-se a |
| --- | --- | --- |
| 0 | Sucesso, incluindo um resultado bem-sucedido com zero linhas | todo comando |
| 1 | Erro de uso ou de invocação | todo comando |
| 2 | Programa, arquivo de vinculações, base ou documento ilegível; contêiner `.mad` inválido | todo comando |
| 3 | Reservado para a semântica de métodos do `serve`; não usado por um processo de execução única | erros JSON do `serve` |
| 4 | Falha de origem, credencial, consulta, limite, tempo esgotado, resultado ausente, geração obsoleta ou fixação de geração | refresh, export, run, result, etc. |
| 5 | Falha de saída, exportação ou gravação | todo comando com saída |
| 6 | Validação, semântica não suportada ou conflito de vinculação | check, validate, autoria, apply |
| 7 | Conflito, incluindo um destino existente ou um `--if-match` obsoleto | create, save, apply, `--no-clobber` |
| 8 | Negado (`E_DENIED`) | todo comando |
| 9 | Falha interna (`E_INTERNAL`) | todo comando |
| 10 | Documentos diferem (`diff --exit-code`) | `diff` |
| 130 | Cancelado, incluindo SIGINT | todo comando |

**Superado no master:** o rascunho reservava os códigos 6 e 7 como propostos e dizia que o enum
entregue terminava em 5. A Etapa 1/2 atribui 6 validação, 7 conflito, 8 negado, 9 falha interna,
10 diferença e 130 cancelado em cada invocação, incluindo os sete verbos de relatório originais,
através de
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h).
A versão estável `v0.8.0` tem apenas 0–5. O `error.code` JSON do `serve` mantém o vocabulário
0–5 da linha de base e seu significado (1 uso, 2 documento inválido, 3 banco inacessível, 4
consulta/atualização, 5 exportação/gravação) e é um vocabulário separado das saídas de processo.
O inventário de comandos é gerado pelo registro (`mad capabilities --json`, `mad contract
--json`), não pela lista de linha de base da §12.

### 5.3 Saída JSON

**Entregue no master.** Com `--json`, um comando escreve exatamente um objeto JSON UTF-8 seguido
de um único LF na saída padrão e nada mais; diagnósticos ficam em stderr. Um envelope de sucesso
mescla os campos de corpo do comando:
`{"ok":true,"command":"...","commandContractVersion":2,"..."}`; uma falha adiciona um erro
tipado: `{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...",
"message":"...","..."}}`. O analisador também emite esse envelope de falha para erros de análise
quando `--json` aparece antes de qualquer `--`; apenas as linhas humanas de stderr são escritas
junto. `help` escreve texto, `completion` escreve um script e `serve` é dono da saída padrão
para seu protocolo de sessão; os três rejeitam `--json` com `E_USAGE`. Objetos de erro podem incluir
`code`, `reason`, `phase`, `message`, `messageId`, `arguments`, `retryable`, `queryId`, `source`,
`field`, `element` (o identificador numérico do elemento afetado, quando uma única dependência de fórmula ou elemento se aplica), `publication` e um span UTF-8 de base zero com fim exclusivo (`startByte`/`endByte`).
Segredos nunca aparecem em nenhuma saída. A proposta original permitia que uma falha anterior ao
comando escrevesse apenas stderr; o analisador entregue fornece o envelope JSON de falha sempre
que `--json` foi solicitado.

`version --json` é o único comando cujo JSON não é um envelope `ok`: mantém seu objeto de
identidade entregue e adiciona `appVersion`, `commandContractVersion` 2, `madqlVersions` `[1]`,
`capabilities` e os tokens das Etapas 1/2.

**`check --json` (implementado no master).** `check` escreve um envelope com `level`,
`documentChecks`, `diagnostics`, `warnings`, `checksPerformed` e `checksPending`; com
`--for-save` (que exige `--snapshot FILE` ou `--live`, e um `--bindings FILE` explícito) ele
adiciona `saveable`, `saveDiagnostics` e `save-profile` a `checksPerformed`. Para um programa
moderno candidato 2, o verificador/vinculador compartilhado valida contra o snapshot fornecido
(offline; rejeita AUTH/`--live`/opções TLS) ou o catálogo ativo; um programa sem tabela de origem
física vinculada é recusado com `E_UNREPRESENTABLE` (`missing_source`) e um programa
inválido/não salvável sai com 6 e `saveable: false`. Para um programa legado `MADQL 1;`, a
verificação de representabilidade do perfil de edição exige um esquema capturado (um snapshot ou
captura ao vivo) e as regras estreitas mais antigas se aplicam; `--param`/`--params` legados são
recusados com `E_UNSUPPORTED`. `--live` e `--snapshot` são mutuamente exclusivos, e o modo
snapshot é offline. O exemplo da proposta original era:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` é `grammar`, `graph` ou `document` conforme o verificado; `documentChecks` é `pending`,
`passed` ou `failed`. Um diagnóstico tem `code`, `message`, `query` opcional (o símbolo da
consulta) e `span` (`startByte`/`endByte`, offsets UTF-8 com base zero e fim exclusivo); um
diagnóstico somente de documento omite o span. Segredos nunca aparecem em nenhuma saída.

A ordem das chaves não faz parte do contrato. Os consumidores analisam o objeto, não seus bytes.

### 5.4 Arquivos, sobrescrita e interrupção

**Entregue.** `export` e `write` gravam em `--out` e podem substituir um arquivo existente; no
master `export`, `result` e `write` também aceitam `--no-clobber`, que falha com saída 7 se o
destino existir.

**Entregue no master.** Novos comandos nunca sobrescrevem:

- `mad create DOC` falha com o código 7 se `DOC` existir.
- As saídas de documento e intercâmbio (`madql save`, `madql apply`, `layout init`, `layout
  apply`, `labels ...`, `sources capture/compare/check/apply`, `compose init/build`, `layout
  preview`) exigem que o destino esteja ausente; edição no lugar não é fornecida. Um chamador que
  queira substituição no lugar grava um novo arquivo e substitui o antigo por conta própria.
  `madql apply` e `layout apply` também recusam `--out` igual à entrada. As saídas de
  texto/modelo somente leitura `madql emit` e `layout emit` substituem um arquivo de saída
  existente quando `--out` nomeia um, como `export` e `write`.
- As saídas são preparadas ao lado do destino como `<destination>.tmp-<UUID>` (a gravação interna
  do documento de `madql apply` usa um arquivo irmão `.mad-apply-<UUID>.mad`), liberadas e
  publicadas sem substituição: POSIX usa `link(2)` exclusivo e então remove o nome de staging;
  Windows usa `MoveFileExW` sem `MOVEFILE_REPLACE_EXISTING`. Se um gravador concorrente criar o
  destino primeiro, o comando falha com o código 7 e deixa o concorrente em paz. O rascunho nomeou
  `renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`; o mecanismo entregue tem a mesma garantia
  sem substituição.
- Em qualquer falha ou interrupção antes do ponto de commit, o destino fica intacto e o caminho de
  staging é removido quando o processo ainda consegue executar a limpeza. Um `SIGKILL` pode deixar
  o identificável `<destination>.tmp-<UUID>` (ou `.mad-apply-<UUID>.mad`/`.mad-export-<UUID>.part`,
  este último usado por `export` antes de seu passo de substituição) ao lado do destino em vez de
  um documento pela metade.
- `mad madql apply` e `mad layout apply` não atualizam. O novo documento não tem cache até `mad
  refresh` executar, porque o cache tem como chave o caminho canônico. Para um documento moderno
  de revisão 5, `apply` prepara o novo arquivo em staging, valida a releitura (definição, texto
  canônico/digest e consistência de ponte/layout) e preserva o cabeçalho de contêiner 1.1 e o
  registro de requisitos; um salvamento apenas de layout preserva a extensão de revisão 5 e o
  digest da definição.

### 5.5 Diagnósticos e códigos estáveis

**Proposto, implementado no master com um vocabulário mais amplo.** O rascunho fechou um
conjunto central para `commandContractVersion` 1: `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`,
`E_INPUT`, `E_OUTPUT`; o layout adiciona `E_LAYOUT` e as credenciais adicionam `E_CREDENTIAL` e
`E_SOURCE`. O master atual usa `commandContractVersion` 2. A superfície MADQL/checker
([`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h))
define `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`,
`E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`, `E_UNREPRESENTABLE`, `E_UNSUPPORTED`,
`E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`, `E_CANCELLED` e `E_INTERNAL`; os comandos de CLI
e autoria também usam `E_USAGE`, `E_CONFLICT`, `E_SNAPSHOT`, `E_LAYOUT`, `E_DENIED`,
`E_GENERATION`, `E_STALE`, `E_NO_RESULT`, `E_DELIVERY` e `E_QUERY`. Adicionar ou reutilizar um
código de diagnóstico é uma mudança de versão de contrato; mudar o significado de um código é
uma mudança incompatível. A mensagem humana é para uma pessoa e pode mudar. O código é para um
script e não pode. Segredos nunca aparecem na saída.

**Categorias de diagnóstico da Etapa 3C.** Falhas de integridade do store de revisão 5 levantam
`MADStoreErrorInvalidMADQLDefinition` em `MADStoreErrorDomain` com um `reason` em userInfo
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, erros de
dangling/ciclo/mapeamento de ponte); uma revisão futura do store levanta
`MADStoreErrorUnsupportedVersion`, e falhas de capacidade de contêiner usam
`MADFileFormatErrorDomain` (capacidade exigida ausente/malformada/desconhecida). As superfícies
da CLI informam falhas de parâmetros como `E_BINDING` (`missing_parameter`, `unknown_parameter`,
`duplicate_parameter`, `invalid_parameter_binding`), `E_TYPE` (`type_mismatch`,
`null_not_allowed`) ou `E_UNREPRESENTABLE` (`numeric_loss`, `integer_overflow`); recusas de
layout de `apply` moderno são `E_UNREPRESENTABLE` (`removed_field_referenced`,
`incompatible_type_change`, `ambiguous_output_mapping`) com identificadores dependentes de
elemento/grupo/fórmula e um `element` numérico opcional quando uma dependência de fórmula se
aplica; recusas de vinculação/sintaxe/reescrita de fórmula são `E_UNSUPPORTED` (`formula_syntax`,
`formula_unresolved_reference`, `formula_scope_unknown`, `formula_rewrite_unrepresentable`,
`formula_rewrite_conflict`, `formula_object_missing`) com o `element` da fórmula afetada;
recusas estruturais/de origem são `E_UNSUPPORTED` (`source_binding_change`,
`structural_change`, `not_madql_document`); falhas de recibo/identidade de parâmetros são
`E_GENERATION` e falhas de definição obsoleta/idade são `E_STALE`. O `apply` moderno reescreve
referências a saídas renomeadas simultaneamente a partir dos tokens originais de cada fórmula no
escopo de consulta ao qual ela pertence, preservando a grafia dos tokens, literais, comentários,
legendas e metadados não afetados; elementos de fórmula são somente emissão e não são avaliados
nem renderizados por esta compilação. A vinculação do cache SQLite é exata ou recusa: valores de
ponto flutuante não finitos, zero negativo em colunas de ponto flutuante tipadas (a afinidade
`REAL`/`NUMERIC` normaliza seu sinal), inteiros não integrais ou fora do intervalo, incluindo
estouro de não assinado, decimais exatos malformados/fora do intervalo, texto não codificável e
blobs grandes demais falham com `E_UNREPRESENTABLE` antes da vinculação, enquanto texto com NUL
embutido, texto vazio, blobs de zero bytes e `NULL` SQL permanecem distintos; uma atualização que
falha após linhas anteriores não publica nada (`published: false`) e preserva a geração anterior.
Essas categorias não mudam os significados dos códigos existentes.

---

## 6. Descoberta e saída legível por máquina

**Entregue no master (Etapa 1/2/3C).** A superfície de descoberta é:

- `mad inspect [--json]`: fatos do contêiner (formato, membros, store, WAL, miniatura), tipo de
  documento (`standard`/`composed`), id da raiz, cada consulta com
  `isRoot`/`isComposing`/nome/id, driver, endpoint não secreto e `endpointSHA256` de cada folha,
  `inputs` e `outputKeys` de cada consulta de composição, contagens de seção/elemento e
  disponibilidade de cache. Para um documento MADQL de revisão 5, lista as linhas de ponte de
  consulta armazenadas. Nunca conecta e nunca regrava o arquivo compactado; o layout em si é lido
  através de `describe`/`layout emit`.
- `mad describe [NODE] [--query ID|--root] [--json]`: token de driver, `columns` (`key`, `name`,
  `table`, `type`), `tables` (nome e campos), `outputKeys` e metadados de consulta. Sem seleção,
  a consulta padrão/principal do documento é descrita; uma folha informa suas próprias tabelas
  de esquema. Um documento MADQL de revisão 5 informa `driver: "madql"` e as saídas públicas
  ordenadas do nó, omitindo tabelas de saída sintéticas. As formas `--query`/`--root` selecionam
  um nó explicitamente.
- `mad query [NODE] [--query ID|--root] [--json]`: o SQL gerado para uma folha (campos ativos
  para atualização por padrão, `mode: "refresh"`; a prévia de 50 linhas do designer com
  `--preview`, `mode: "preview"`), ou `inputs`, `outputKeys` e `graph` de um nó compositor com
  `sql` vazio. Para um documento MADQL de revisão 5, informa texto MADQL canônico e
  `driver: "madql"` com o grafo de ponte. O nó selecionado é informado em `query`.
- `mad result [NODE] [--query ID|--root] [--json]`: o resultado publicado (`query`, `name`,
  `rowCount`, `columns`, `rows`, `generation`) sem conexão; `--summary` retorna apenas metadados e
  colunas; são suportados `--limit`, `--offset`, `--columns`, `--format`, `--out`, `--vertical`,
  `--width`, `--no-clobber`, `--generation` e `--max-age-seconds`; um nó não atualizado é
  `E_NO_RESULT` (saída 4). A leitura em cache de um documento parametrizado verifica o digest da
  declaração do recibo de geração e a impressão digital do valor com chave contra os valores
  efetivos do chamador e falha fechada em caso de divergência.
- `mad validate [DOC] [--live] [--json]`: verifica a integridade do documento; para um documento
  MADQL de revisão 5, valida a definição armazenada (marcador, versão, digest, árvore,
  identidades de ponte e texto canônico) e, com `--live`, a vincula contra o catálogo.

Isso basta para um agente responder "o que está neste documento, o que ele consegue fazer, e o que
a última execução produziu?" sem analisar prosa. Os envelopes e opções entregues estão em
[`cli.md`](cli.html) §3.3 e §3.5. O rótulo M1a era um nome de marco; os comandos estão
implementados.

---

## 7. Autoria e verificação de layout

Uma tabela de dados exportada não é um relatório finalizado. `mad export --format json` é o
contrato de dados; `json-report` adiciona a estrutura renderizada (páginas, seções na ordem de
desenho, linhas, linhas com tipo/quadro/texto). Um layout só está correto quando a caminhada pelas
páginas produz as seções, linhas e texto resolvido pretendidos.

**Status no master.** O grupo de layout do `serve` permanece; o intercâmbio de layout de execução
única foi entregue na Etapa 1/2 como `mad layout emit|init|check|apply|verify|preview|kinds`. O
modelo de layout é exato; detalhes e opções estão em
[`cli.md`](cli.html) §3.10, e o modelo de layout está implementado em
[`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m).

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
§3.3-3.4b, e as mutações são implementadas em [`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).
No master `layout kinds --json` informa as capacidades de cada tipo; `serve` `add-element` ainda
aceita apenas os seis tipos da linha de base (`label`, `data-field`, `aggregate`, `image`,
`line`, `barcode`), não `group-key`.

**Entregue no master (M1a):** `mad layout emit DOC [--query ID|--root] [--out PATH]` escreve o
modelo de layout versionado como JSON. Sem `--out` ou com `--out -` escreve o modelo na saída
padrão; `--json` exige `--out PATH` porque o modelo não pode compartilhar a saída padrão com o
envelope. É somente leitura e offline: o lado "antes" de todo diff de layout e a entrada para
`layout check`/`apply`.

**Entregue no master (M2):** `mad layout init DOC --style table --out PATH` gera um modelo de
tabela; `mad layout check LAYOUT --against DOC [NODE]` valida um modelo offline; `mad layout
apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]` substitui o layout da consulta
selecionada; `mad layout verify DOC [NODE] [--generation TOKEN]` percorre uma geração publicada e
informa defeitos de renderização; `mad layout preview` renderiza linhas sintéticas tipadas para
uma prévia HTML marcada. O modelo entregue é o modelo de layout v1 normalizado e versionado, não
o JSON cru de `layout-model` do `serve`, e sua semântica difere da proposta original:

- Seções estruturais são pareadas por `type` (seus ids são estáveis); seções de grupo são
  recriadas. Elementos são substituídos integralmente: `layout apply` atribui novos ids de
  elemento do store, não exige que um id de elemento diferente de zero exista na base e não
  retorna ids alocados (`--json` retorna `path`, `bytes` e `query`). Referências de campo de
  elementos usam chaves de campo estáveis (`alias.field` ou chave de saída), não ids do store.
- Um elemento ou grupo ausente do modelo é excluído; faixas e grupos de grupo são substituídos a
  partir do modelo.
- Uma chave de campo que não resolve contra a consulta selecionada é `E_LAYOUT` com diagnóstico
  `unknown-field` (saída 6), não `E_BINDING`; a edição inteira é recusada e nenhum destino é
  gravado. (`E_BINDING` é usado por `madql apply` para vinculações de programa.) Uma seção ou
  elemento que referencia uma seção ou grupo não declarado também é `E_LAYOUT`. O modelo registra
  o número `row` de um elemento, mas `layout apply` associa elementos à primeira linha da seção e
  não expõe um array de linhas, então adicionar linhas a uma faixa continua não suportado.
- A edição é preparada em um novo documento, reaberta e publicada sem substituição; `--if-match`
  fixa o SHA-256 da base e uma divergência é `E_CONFLICT` (saída 7). Consultas não relacionadas,
  metadados do documento, esquemas capturados, conexões e o layout do documento fora da consulta
  selecionada ficam inalterados. `layout apply` não atualiza; o novo documento não tem cache até
  ser atualizado. Para um documento MADQL de revisão 5, os campos de layout vinculam-se apenas às
  identidades de saída públicas da raiz; um salvamento apenas de layout preserva a extensão de
  revisão 5, o digest da definição e a capacidade `madql-definition`, e `madql apply` recusa
  remover uma saída referenciada pelo layout ou mudar seu tipo/escala, com os identificadores de
  elemento/grupo dependentes.

Este é deliberadamente um par de comandos, não um comando por controle do designer. As nove
mutações do `serve` continuam sendo a API interativa e incremental; `mad layout apply` é a forma
declarativa e diferenciável.

**Aceitação no master.** `mad layout apply` aplica um layout a um documento; reabra-o; `mad export
--format json-report`; afirme que a caminhada pelas páginas tem as seções, linhas, quadros e texto
pretendidos, e que o `layout-model` de toda outra consulta é idêntico byte a byte à sua imagem
anterior. `layout verify` verifica defeitos de renderização em uma geração publicada e `mad diff
--scope layout` compara layouts por significado; `export --format json-report` continua sendo a
prova completa da caminhada pelas páginas.

**Em aberto — resolvido no master.** O modelo de layout entregue é um JSON versionado
normalizado (`version: 1`) cujas referências de campo usam chaves estáveis (`alias.field` ou
chave de saída), enquanto ids de elemento/seção e o id da consulta são ids do store; o bloco
`document` registra o SHA-256 da origem. Não é o JSON cru de `layout-model` do `serve`. A
portabilidade de layout entre documentos continua não sendo fornecida.

---

## 8. Viabilidade de plataforma

A questão não é apenas "um binário consegue executar?" mas "a mesma operação da engine consegue
executar?" A engine é a parte compartilhada; o adaptador é o trabalho de plataforma.

**Evidência da linha de base (anterior à Etapa 1).** A revisão original exercitou uma execução no
**Simulador do iOS** (iPhone 17, iOS 26.0), não um dispositivo físico nem um binário nativo para
macOS. As conclusões sobre Linux e Windows vieram do código-fonte e dos registros de build
versionados ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d e os workflows); elas não foram
executadas aqui. **Master atual:** a Etapa 1 (M3) entrega uma CLI nativa para macOS
(`./Mac/build.sh --cli`, instalada com `--install-cli DIR`, incluída em `MAD Designer.app`),
compilada a partir da mesma árvore `CLI/Source` sobre `MADHeadlessDocument`; a imagem de runtime
Linux e o `mad.exe` do Windows compilam também a CLI da Etapa 2. A versão estável `v0.8.0`
antecede a CLI nativa para macOS e todas as adições de CLI das Etapas 1/2 e MADQL.

| Plataforma | Executável de execução única | `serve` | Autoria através da engine | Credenciais | Evidência e status |
| --- | --- | --- | --- | --- | --- |
| Linux | `mad` nativo no PATH na imagem de runtime ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Sim | Sim: as mesmas fontes `MADCLIServe` e da Etapa 2 compilam | Secret Service (`--store user` com libsecret-1), mapas de serviços e entrada de uso único; sem armazenamento no documento | Entregue no master; as suítes de processo da Etapa 2 executam em `Linux/verify-cli.sh`; veja [`cli.md`](cli.html) §4.2 |
| Windows | `mad.exe` nativo ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Sim; o shell WPF o usa | Sim; o aplicativo empacotado inclui `mad.exe` e a CLI da Etapa 2 compila | Gerenciador de Credenciais do Windows (`--store user`), mapas de serviços e entrada de uso único | Entregue no master; veja [`cli.md`](cli.html) §3.4 e [`docs/developers/build/windows.md`](build/windows.html) §6b, §6d |
| macOS | `mad` nativo no macOS (`./Mac/build.sh --cli`, `--install-cli DIR`, incluído em `MAD Designer.app`; usa `MADHeadlessDocument`) | Sim | Sim: o mesmo caminho `MADHeadlessDocument` que Linux/Windows | Keychain (`--store user`), mapas de serviços e entrada de uso único | Entregue no master (M3); a versão estável `v0.8.0` antecede; veja [`cli.md`](cli.html) §4.2 |
| iOS | Sem processo; o sandbox não tem `exec` | Não faz sentido como processo de longa duração | Somente engine em processo | Prompt do Keychain / no aplicativo | Nenhum teste em dispositivo físico; trabalho de produto proposto (adaptador App Intent / Atalhos, Etapa 3 ou posterior) |

### 8.1 macOS

**Status no master: entregue (M3).** Os doze frameworks compilam para `macosx` e o alvo de CLI
nativo os vincula contra `MADHeadlessDocument`, como as builds de Linux e Windows fazem.
`./Mac/build.sh --cli` compila `Mac/build/mad-cli/mad`, `--install-cli DIR` instala o binário,
os frameworks, o modelo e o catálogo de mensagens, e `MAD Designer.app` inclui o binário. A versão
estável `v0.8.0` antecede esta portabilidade. A escolha proposta do rascunho original — construir
o alvo nativo ou declarar que a autoria no macOS é um recurso somente do aplicativo — foi
resolvida construindo-o; a implementação e a verificação atual estão documentadas em
[`docs/developers/cli.md`](cli.html) §4.2 e `Mac/build.sh`.

**Lista de verificação original pré-portabilidade (histórica).** Antes de estimar a
portabilidade, o rascunho listou o que precisava ser verificado. A portabilidade abordou
posteriormente estes pontos; a lista é mantida como os requisitos que a implementação cumpriu,
não como lacunas atuais:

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

**Superado no master:** a portabilidade está implementada; trate o esforço como verificado pelas
suítes de build e de processo versionadas, não como aberto.

### 8.2 iOS

**Status no master: proposto, não implementado.** O aplicativo é isolado em sandbox, não tem
processo de longa duração e não consegue executar outro binário. Nenhum comportamento do iOS em
dispositivo físico foi testado nesta revisão; o que segue é design, e a evidência Apple no
restante deste arquivo é somente de simulador. Um adaptador iOS útil é, portanto, uma ação com
escopo de documento, não um shell:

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
documento mas não gravar um novo. **Status no master:** trabalho de produto proposto não
implementado; o aplicativo iOS está entre versões e volta no início de 2027, e este adaptador é
M3 ou posterior.

### 8.3 Conformidade

**Status no master.** `CLI/Tests/contract-conformance.py` verifica envelopes JSON reais contra
os esquemas gerados e os requisitos do analisador, e as suítes de processo de macOS/Linux/Windows
executam os testes da CLI; a matriz completa entre plataformas abaixo continua sendo um alvo
futuro de conformidade (Etapa 3 / iOS). A Etapa 3C adiciona cobertura de persistência da engine
(`MADQLDocumentPersistenceTests` no Apple/Linux/Windows) e fixtures de ciclo de vida de documentos
modernos da CLI (`run-madql-document-tests.sh`, `run-modern-payroll-tests.py`); paridade de driver
ao vivo e desempenho físico no iOS permanecem a verificar. Os códigos de saída numéricos da §5.2
já estão fixados.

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
5. O inventário de comandos/serve é gerado a partir do registro (`mad capabilities --json` e
   `mad contract --json`); os códigos de saída numéricos da §5.2 estão atribuídos no master.

---

## 9. Compatibilidade com o contrato JSON entregue

**Status no master.** `mad serve` permanece a fronteira de sessão JSON delimitada por linhas;
seus métodos e formas de resposta da linha de base são mantidos e campos aditivos foram
adicionados (refresh e `node-result` informam `generation`/`publishedAt`; `export` aceita uma
`generation` revisada; existem métodos de recuperação e estado de sessão em `document-info`). A
adição proposta a `engine-info` **não está implementada no master**: `engine-info` retorna
`protocolVersion`, identidade da engine e capacidades (incluindo os métodos de recuperação), mas
não `commandContractVersion` nem `madqlVersions`; chamadores de execução única leem esses dados
de `mad version --json`.

**Proposto.** `mad serve` não é substituído. Seus métodos, parâmetros e respostas permanecem
compatíveis com versões anteriores. Novos membros são aditivos. Um novo parâmetro opcional é
ignorado por um chamador antigo e tem um padrão documentado para um servidor antigo. O rascunho
propôs que `engine-info` ganhasse os mesmos membros `commandContractVersion` e `madqlVersions`
que `version --json`; no master essa adição ainda falta (veja o status acima).

O único significado existente que precisa ser preservado: o `error.code` do `serve` é o vocabulário
0–5 da CLI, e uma falha de atualização composta carrega o objeto `source`. Não o renumere para as
novas saídas de processo; os dois vocabulários diferem por design (§5.2). Isso continua verdadeiro
no master.

**Em aberto (ainda aberto no master).** Se `mad serve` também deve aceitar um programa MADQL de
uma linha como método (`madql-check`, `madql-apply`) para que um cliente de longa duração possa
usar o texto sem gerar um processo de execução única. Recomendação: sim, mas somente depois que
os verbos de execução única e o ponto de entrada compartilhado da engine existirem; é uma
projeção fina, não um segundo analisador. O master não expõe esses métodos serve; o texto MADQL
é tratado apenas pelos comandos de execução única. **Etapa 3C:** persistência MADQL de revisão 5,
autoria moderna e identidade de parâmetros de documento não são expostas como novos métodos serve;
`serve` abre documentos por seu protocolo existente e os caminhos de execução única/nativos são
donos da execução MADQL moderna.

---

## 10. Marcos

**Status no master.** M1a, M1b, M2, a Etapa 3C e a metade macOS do M3 estão implementados;
MADQL autônomo e a persistência moderna de documentos de revisão 5/parâmetros são entregues no
master, enquanto o perfil de edição legado `MADQL 1;` permanece um limite estreito (veja
[`cli.md`](cli.html) §3.12). O adaptador iOS (M3) permanece proposto; os jobs, o shell e MCP
permanecem na Etapa 3. A versão estável `v0.8.0` antecede M1a, M1b, M2, a Etapa 3C e a CLI nativa
para macOS. A tabela é o plano original.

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

**Diferenças em relação ao plano no master:** a família de credenciais foi entregue sem
`--credentials-file` (perfis nativos e mapas de serviços em vez disso); `madql save` e
`check --for-save` foram entregues com a superfície de autoria M2 e, na Etapa 3C, persistem
programas modernos candidato 2 como documentos de revisão 5 com capacidade de contêiner
`madql-definition`; `layout init/verify/preview/kinds`, `labels`, migração de `sources`,
`compose init/check/build` e `diff` também foram adicionados; `refresh`/`export` de documentos
modernos aceitam parâmetros tipados e publicam identidades estritas de recibo v2.

**Nota de planejamento histórica (superada no master).** O alvo esclarecido do MADQL exigia
projeção independente de layout, um contrato de vinculação de origem/autorização e um executor
sem documento. Esses itens estão implementados: programas autônomos usam saídas explícitas, um
arquivo de vinculações, modos de credencial e um executor sem documento; documentos modernos
persistem saídas públicas explícitas e parâmetros na revisão 5; o perfil de edição legado
`MADQL 1;` permanece o subconjunto estreito representável. A sequência M1a/M1b/M2/M3 permanece
inalterada no restante.

---

## 11. Decisões em aberto

1. **CLI nativa para macOS.** Construir um alvo `macosx`, ou declarar paridade de CLI apenas para
   Linux/Windows? Recomendação: construí-lo no M3, sobre `MADHeadlessDocument`, para que as
   operações somente headless do `serve` funcionem. **Resolvido no master:** construído e
   entregue (M3); a versão estável `v0.8.0` antecede.
2. **Ponto de entrada do iOS.** App Intent, ação de Atalhos, executor no aplicativo, ou nenhum? O
   Viewer grava documentos? Recomendação: autoria somente no Designer, Viewer lê/executa/exporta.
   **Ainda aberto no master:** proposto; nenhum adaptador implementado.
3. **Intercâmbio de layout.** O JSON do `layout-model` é o intercâmbio, ou um documento normalizado
   com nomes? Recomendação: JSON do modelo no M2; nomes somente para portabilidade entre
   documentos. **Resolvido no master:** modelo de layout v1 normalizado e versionado com chaves
   de campo estáveis e o SHA-256 da origem; a portabilidade entre documentos continua não
   fornecida.
4. **Criação pelo MADQL.** Um programa pode criar um documento do nada, ou a criação continua sendo
   uma operação da CLI/`serve`? Recomendação: criação fora do MADQL core 1; a CLI aloca ids, o
   MADQL edita um grafo existente. `madql-spec.md` §8 mantém isso em aberto. **Status no master:**
   a linguagem ainda não tem instrução de criação de documento; `mad madql save` constrói um novo
   `.mad` a partir de um programa autônomo dentro do perfil de edição quando vinculações e um
   snapshot de esquema ou catálogo ao vivo são fornecidos. **Etapa 3C:** programas modernos
   candidato 2 persistem como documentos de revisão 5 com linhas de definição normalizadas e
   layout de tabela gerado; programas legados `MADQL 1;` permanecem no perfil legado estreito.
5. **Status de atualização por nó.** `refresh --json` informa uma contagem por nó, ou somente a
   contagem da raiz e a origem com falha? Recomendação: contagem da raiz mais origem com falha no
   M1a; contagens por nó a partir de `result --query` até que a engine consiga informar sucesso
   parcial. **Status no master:** `refresh --json` informa a tentativa e o resultado `available`
   do nó selecionado; contagens de tentativa por nó não são informadas e `result --query` lê um
   nó offline. Veja [`cli.md`](cli.html) §3.3.
6. **O segredo em argv de `--credentials`.** Mantê-lo por compatibilidade, depreciá-lo em prosa, ou
   removê-lo? Recomendação: manter, avisar e tornar o arquivo o caminho documentado. **Resolvido
   no master:** `--credentials USER:PASS` foi removido; use stdin de uso único, prompt, store do
   SO ou um mapa de serviço. A versão estável `v0.8.0` ainda o aceitava.
7. **Códigos de saída 6 e 7.** Congele-os após o inventário de despachantes (§12). Se um comando
   futuro precisar de uma classe de erro distinta, ele recebe 8, não uma renumeração. **Resolvido
   no master:** os códigos 6, 7, 8, 9, 10 e 130 estão atribuídos em `MADCLIKit.h`; veja §5.2. Um
   comando futuro que precise de uma classe nova recebe um código novo, não uma renumeração.
8. **Substituições de endpoint com escopo de consulta.** `--source` mais
   `--host`/`--port`/`--database` em uma composição, ou nenhuma substituição? Recomendação: a
   forma `--source`, aplicada antes da comparação de endpoint da credencial. **Resolvido no
   master:** `--source` (id de consulta ou nome de folha) mais `--host`/`--port`/`--database` em
   `refresh`/`export` é uma conexão descartável; um documento com várias folhas deve nomear uma
   origem, credenciais salvas falham fechado em divergência de endpoint, e uma substituição nunca
   publica. Veja [`cli.md`](cli.html) §3.3.
9. **Execução autônoma do MADQL.** O formato de vinculação de origem e a autorização, o executor
   sem documento e a materialização do resultado, e o salvamento em um `.mad` são as escolhas em
   aberto nas decisões 13–15 da §8 de [`madql-spec.md`](madql-spec.html). Este rascunho cuida da
   invocação, do envelope de resultado e dos códigos de saída; ele não escolhe o design de
   vinculação ou armazenamento. **Status no master:** `run`/`check`/`plan` autônomos, o arquivo
   de vinculações, modos de credencial separados, o executor sem documento e `madql save` estão
   implementados. **Resolução da Etapa 3C:** programas modernos persistem na revisão 5 com saídas
   explícitas, parâmetros tipados e identidades de ponte estáveis; o perfil legado `MADQL 1;`
   permanece o limite estreito; relatórios sem layout e aposentadoria do legado permanecem
   decisões futuras.

---

## 12. Registro de verificação

**Registro histórico da linha de base.** Esta execução ocorreu em 2026-12-03 com um binário
compilado a partir de `a84df882f` (engine 9.1, `MADBuildInfo` `r5260`; `sourceDirty` era `true`
no momento da execução porque este diretório de rascunho não estava versionado) em um **Simulador
do iOS** (iPhone 17, iOS 26.0). O `CLI/Source` desse commit é idêntico à tag estável `v0.8.0`.
Nenhum dispositivo físico iOS, binário nativo para macOS ou binário Linux/Windows foi executado
nesta revisão. Não é uma verificação do master atual nem dos comandos das Etapas 1/2.

A verificação do master atual está nas suítes de processo versionadas:
`CLI/Tests/run-cli-tests.sh`, `run-authoring-tests.sh`, `run-sales-first-report-tests.sh`,
`run-grouped-rendering-tests.sh`, `run-credential-offline-tests.sh`,
`run-secret-service-tests.sh`, `run-output-tests.sh`, `run-localization-tests.sh`,
`CLI/Tests/contract-conformance.py` e `CLI/serve-protocol.py`; esta página não repete seus
resultados.

| Verificação (linha de base anterior à Etapa 1) | Resultado |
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
macOS não era estimado até que as verificações da §8.1 fossem feitas; todas estas são afirmações
históricas da linha de base, e as builds e testes atuais de plataforma são descritos em
[`cli.md`](cli.html) §4 e nas páginas de build das plataformas.

### Referências

- [`docs/developers/cli.md`](cli.html) — o guia entregue da CLI (Etapa 2 e Etapa 3C).
- [`docs/developers/data-sources.md`](data-sources.html) — o contrato de origem,
  conexão e credenciais; os comandos de credenciais entregues do master estão em
  [`cli.md`](cli.html) §3.4.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — a
  tabela de métodos do `serve` e a fronteira de processo do Windows.
- [`docs/developers/sql-entry.md`](sql-entry.html) — o analisador, resolvedor, compilador e
  aplicação atômica de SQL existentes; o corpo SELECT do MADQL os reutiliza.
- [Relatórios de Composição](../composition.html) — o modelo por nó. O layout com escopo de
  consulta e o contrato de describe, node-result e export estão no registro interno
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — os métodos de serve
  entregues; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — a verificação de ponta a ponta.
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m),
  [`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m),
  [`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m),
  [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)
  e
  [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) —
  o analisador de registro atual, os comandos de relatório, os comandos de autoria, o perfil de
  edição e o intercâmbio de layout; [`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh)
  — os testes de processo de autoria.
- [`madql-spec.md`](madql-spec.html) — a linguagem autônoma candidato 2 implementada, sua
  gramática, persistência de documentos de revisão 5, parâmetros tipados e o limite de edição
  legado `MADQL 1;` com seu corpus de ida e volta.

## Correções da etapa 2.1 (master)

Estas correções registram o comportamento do master atual; a versão estável `v0.8.0` antecede.
Veja [`cli.md`](cli.html) §9 para as correções completas de promoção de salvamento, mínimo de
transporte, escala decimal e recuperação.

Um salvamento explícito de uma prévia completa a promove pela transação de recibo de geração quando a definição não foi editada após a atualização, a prévia não foi limitada nem substituída, “Salvar como” não altera onde uma fonte SQLite relativa é resolvida, e (para um documento MADQL parametrizado) o digest da definição, o digest da declaração de parâmetros, a impressão digital do valor com chave e as identidades das origens coincidem com a definição e os parâmetros salvos pretendidos. A resposta do salvamento ganha `"promoted": true|false`; uma publicação com falha mantém a prévia e informa `promotionError`. Uma atualização do serve pode repetir ou reforçar a política de transporte com que a sessão foi aberta, mas um modo mais fraco, outro nome de servidor ou outro conteúdo de CA falha com `E_DENIED` antes de conectar. A escala decimal declarada do SQLite é preservada na execução e nas exportações CSV/texto.

## Correções da Etapa 3C (master)

Estas correções registram o comportamento do master atual; a versão estável `v0.8.0` antecede. Veja [`cli.md`](cli.html) e [`madql-spec.md`](madql-spec.html) para as interfaces entregues.

Documentos MADQL modernos candidato 2 persistem na revisão 5 do store (`MADStoreMADQLVersion = 5`, `MADStoreMaximumReadableVersion = 5`, `MADQLDocumentFormatVersion = 1`, `MADQLDocumentLanguageVersion = 1`) com tabelas normalizadas `RptqMADQL*`, texto canônico verificado por um digest `sha256:`, linhas de ponte estáveis de consulta/campo e capacidades de contêiner 1.1 `madql-definition` e `query-composition`. As revisões 2–4 permanecem legíveis e inalteradas; a migração/gravação de revisão 5 é transacional e iniciada pelo leitor, capacidades desconhecidas e registros de requisitos ausentes/malformados são recusados antes de abrir o store, e definições danificadas falham com `MADStoreErrorInvalidMADQLDefinition` sem fallback. `madql save|emit|apply`, `check --for-save` e `describe`/`query`/`validate` usam essa estrutura; o perfil de edição legado `MADQL 1;` permanece o limite estreito.

Parâmetros tipados são aceitos por `run`/`check`/`plan` autônomos e por `refresh`/`export` de documentos modernos (`--param NAME=JSON`, `--params FILE`), validados antes de credenciais, conexões, publicação ou criação de artefatos, e nunca armazenados em `.mad`, caches, recibos, telemetria ou logs. Gerações parametrizadas usam o recibo versão 2 com `parameterDeclarationDigest` e o objeto exato `parameterValueFingerprint` `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` calculado com uma chave por cache de publicação armazenada fora de documentos e recibos; uma chave ausente/divergente, versão de recibo errada, impressão digital malformada ou valor de parâmetro alterado falha fechado com `E_GENERATION` e não pode reutilizar uma geração anterior. Leituras em cache, leituras fixadas e promoção de prévia de sessão verificam digest da definição, digest da declaração, impressão digital do valor e identidades das origens. `DATE`/`DATETIME`/`MONEY` declarados SQLite e `NUMERIC`/`DECIMAL` sem marcador mantêm o mapeamento legado `MADDataTypeNumber`; semânticas temporais/monetárias tipadas exigem uma migração versionada separada, e predicados numéricos inseguros são recusados.

