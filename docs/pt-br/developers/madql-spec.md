---
layout: default
title: "MADQL (subconjunto implementado da Etapa 1)"
description: "O texto de consulta autônomo entregue, sua gramática, semântica e o perfil proposto de edição de documentos existentes."
lang: pt-BR
---

# MADQL (subconjunto implementado da Etapa 1)

**Subconjunto implementado da Etapa 1, mais um perfil de edição proposto.** Um binário `mad`
entregue analisa e executa a linguagem autônoma da §0.1 e da §0.1.1 contra origens vinculadas
pelo chamador. O perfil de documento existente na §1.1 e nas §2-§6 -- `madql emit`, `madql apply`
e salvar um programa em um `.mad` -- continua proposto e não é implementado por nenhuma etapa.
`MUST` e `MUST NOT` são requisitos para um host que reivindica o núcleo implementado; `SHOULD`
marca uma recomendação cuja violação a implementação deve documentar. O registro de implementação
da Etapa 1 vive na árvore de design interno; o companheiro [`cli-spec.md`](cli-spec.html) cuida
dos comandos, do contrato de processo, das credenciais, dos envelopes de saída e dos adaptadores
de plataforma; este arquivo cuida do programa, de sua gramática, de sua semântica estática, de
seu texto canônico e de seu mapeamento para o grafo de consulta do documento. Os exemplos de
aceitação do perfil de edição são especificações para trabalho futuro; os exemplos da §0.1 são
executados pelos testes de processo da Etapa 1.

---

## 0. O contrato autônomo implementado

O MADQL é uma linguagem de consulta relacional autônoma sobre origens de dados nomeadas e
configuradas. Dadas as vinculações de origem e a autorização, um autor pode referenciar relações
acessíveis, definir novas junções e consultas intermediárias, e executar o programa para obter um
resultado tabular. Um documento `.mad`, um grafo de relatório preexistente e um layout de
relatório são todos opcionais: nenhum é necessário para escrever ou executar um programa MADQL.

O programa nomeia suas origens; o chamador vincula cada nome a uma origem de dados configurada e
fornece a autorização. As credenciais nunca aparecem no programa. As saídas explícitas do
programa, não um layout de relatório, determinam as colunas do resultado. Um `.mad` pode
opcionalmente fornecer vinculações de origem por meio de `mad run --against DOC`; ele não é
necessário para executar.

### 0.1 Exemplo trabalhado: dois sistemas de banco de dados, sem relatório (implementado)

O programa a seguir é o que o `mad demo` grava, e os testes de processo da Etapa 1 o executam.
`billing` e `ledger` são arquivos SQLite aqui, então o exemplo executa offline; o mesmo programa
se vincula a MySQL, PostgreSQL ou SQL Server alterando `sources.json`:

```
MADQL 1;
SOURCE billing;
SOURCE ledger;

QUERY invoices ON billing AS
  SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total
  FROM Invoice;

QUERY payments ON ledger AS
  SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount
  FROM Payment;

QUERY balance AS
  SELECT i.invoice_id, i.total, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id
  ORDER BY i.invoice_id;

ROOT balance;
```

Cada folha tem uma lista de saída explícita; a consulta de composição lê as chaves de saída das
folhas. O chamador vincula os nomes:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

e executa:

```sh
mad run balance.madql --bindings sources.json --format json
```

Com linhas Invoice `(1, 40)`, `(2, 60)` e linhas Payment `(1, 10)`, `(1, 15)`, as colunas
ordenadas são `invoice_id`, `total`, `amount` e as linhas são `(1, "40.00", "10.00")`,
`(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"command":"run","commandContractVersion":1,
 "columns":[{"key":"invoice_id","type":"Integer"},
            {"key":"total","type":"String"},
            {"key":"amount","type":"String"}],
 "rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],
 "rowCount":3}
```

A CLI é dona do envelope de resultado e do contrato de comando ([`cli-spec.md`](cli-spec.html)).
O que a linguagem fixa é o contrato: os nomes de origem são vinculados fora do texto, as
credenciais ficam fora do texto, e as saídas do programa determinam as colunas.

### 0.1.1 A gramática implementada

O analisador da Etapa 1 aceita esta gramática; uma construção fora dela é um diagnóstico, não
uma aproximação silenciosa.

```ebnf
program    = "MADQL", "1", ";", {source}, query, {query}, "ROOT", name, ";" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = field | aggregate, ["AS", name] ;
aggregate  = ("COUNT", "(", ("*" | field), ")")
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

Regras:

- UTF-8, sem BOM. Espaço, tabulação, CR, LF e um comentário de linha de `--` até o fim da linha
  separam tokens.
- As palavras-chave são ASCII, sem diferenciação de maiúsculas e minúsculas, e reservadas: `MADQL`, `SOURCE`, `QUERY`, `ON`,
  `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`, `WHERE`,
  `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`,
  `AVG`. Uma palavra reservada usada como nome é colocada entre aspas duplas.
- `bare` corresponde a `[A-Za-z_][A-Za-z_0-9]*`. Um nome entre aspas duplas dobra uma aspa
  embutida e denota a sequência escalar decodificada exata; a comparação diferencia maiúsculas de minúsculas.
- Uma `string` é colocada entre aspas simples e dobra uma aspa embutida. Um `number` é um `-`
  opcional e dígitos ASCII, sem expoente.
- Uma consulta com `ON` é uma folha: suas entradas são tabelas físicas daquela origem, e
  `field` nomeia um alias de tabela e um campo do esquema. Uma consulta sem `ON` é de composição:
  suas entradas são símbolos de consulta, e `field` nomeia uma chave de saída filha.
- A chave de uma saída é o nome explícito de `AS` ou, quando `AS` é omitido, o nome do
  campo. Uma saída é um campo ou um dos cinco agregados; uma expressão arbitrária não é
  uma saída.
- Uma folha pode juntar várias tabelas de sua origem; uma consulta de composição junta saídas
  filhas materializadas. Cada junção tem exatamente uma igualdade, avaliada da esquerda para a direita.
- Os predicados são combinados com AND e comparam um campo com um campo, string ou número.
- Uma consulta que mistura saídas agregadas e não agregadas deve agrupar toda saída não agregada;
  `GROUP BY` sem um agregado é um erro. `ORDER BY` nomeia um campo no escopo; em uma consulta
  agregada, ele deve estar agrupado ou ser uma saída.
- `ROOT` nomeia a consulta retornada. Toda consulta declarada é verificada, incluindo nós fora
  do fecho da raiz.
- `SELECT *`, expressões arbitrárias, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`, `LIMIT`,
  parâmetros e subconsultas não estão na gramática.

`COUNT(*)` conta linhas. `SUM` e `AVG` retornam decimais exatos, `MIN` e `MAX` mantêm o tipo do
operando, e `COUNT` retorna um inteiro. A agregação e o agrupamento são avaliados localmente com
aritmética decimal exata depois que as entradas são materializadas.

**Semântica de comparação local.** Uma junção ou predicado de composição compara valores SQLite
materializados. A igualdade de texto é a igualdade exata de pontos de código Unicode (SQLite
`BINARY`), independente das ordenações da origem. Ambos os operandos devem ser inteiro/booleano
ou ambos devem ser texto/data/hora/timestamp; um operando decimal exato ou de ponto flutuante é
`E_TYPE` porque o SQLite não consegue compará-lo sem perda, e tipos incompatíveis também são
`E_TYPE`. Uma junção ou predicado de folha segue a comparação do driver de sua origem.

Os diagnósticos da linguagem usam `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED` e `E_LIMIT`; falhas de entrada e de saída usam
`E_INPUT` e `E_OUTPUT`. Um diagnóstico de sintaxe ou semântica carrega um span UTF-8 baseado em
zero e com fim exclusivo quando ele é conhecido.

### 0.2 A projeção independente de layout está implementada para programas autônomos

O perfil autônomo implementa a projeção independente de layout: a lista de saída explícita de uma
consulta, não um layout de relatório, determina o que ela expõe. Uma folha expõe exatamente os
campos listados, sob suas chaves de saída, em ordem; uma consulta de composição expõe suas saídas
ordenadas. Campos necessários apenas para junções, filtros ou agrupamento são lidos internamente,
mas não fazem parte do resultado público. `SELECT *` não é aceito.

O perfil de edição de documento existente (§1.1, §2-§6) ainda deriva os campos de uma folha do
layout do documento, e sua representação de projeção -- se as saídas explícitas reutilizam
`outputKey`/`outputIndex`, uma nova entidade de projeção ou um modo por consulta -- continua uma
decisão de design. A §2.2.5 apresenta os designs e a §8 as escolhas em aberto.

### 0.3 Intenção de design e histórico

A primeira proposta, antes da revisão da engine, começava com um modelo relacional limpo: toda
consulta — folha ou de composição — tinha um esquema de saída nomeado e ordenado; uma folha era um
`SELECT` com projeções e aliases explícitos; uma consulta de composição lia as saídas de outros
nós. A engine entregue não armazena isso para uma folha. A reescrita manteve a intenção de edição
de grafo e de preservação e moveu a projeção de folha para o perfil alvo. A Etapa 1 implementa
esse alvo para programas autônomos: uma consulta sobre origens configuradas, com projeção
independente de layout.

| Capacidade | Status | Por quê |
| --- | --- | --- |
| Projeção e aliases de folha explícitos | **Implementado** para programas autônomos; o perfil de edição permanece em aberto | O esquema do resultado vem do programa, não de um layout |
| Esquema de saída ordenado em toda consulta | **Implementado** para folhas autônomas e consultas de composição | A lista de saída é o esquema do resultado |
| Vinculação de origem autônoma | **Implementado** (`--bindings`/`--against`) | Um programa nomeia origens; o chamador as vincula a origens configuradas |
| Predicados | **Implementado** (comparações AND planas) | O modelo de predicados suporta comparações AND planas |
| Agrupamentos e ordenação | **Implementado** em programas autônomos; o perfil de edição preserva agrupamentos | Agrupamentos também possuem seções do relatório; o acoplamento ao layout permanece para edições |
| Criação e alocação de ids | O texto autônomo nomeia consultas; salvar em um `.mad` é adiado | O perfil de edição exige ids de store; o alvo não |
| Texto de entrada SQL nativo | Não é uma entrada semântica; proveniência preservada | O grafo compilado é a consulta; `sqlSourceText` é proveniência |
| Nós fora do fecho da raiz | **Implementado** em programas autônomos | Todo nó em uma composição é um relatório |
| Intercâmbio de layout | Separado (especificação da CLI §7) | Layout não é texto de consulta |

O objetivo de longo prazo não mudou: definir uma consulta com várias origens que possa ser
entendida e usada sem um layout de relatório. A Etapa 1 o entrega para o perfil autônomo; a §1.1 e
a decisão 1 carregam as escolhas restantes do perfil de edição.

---

## 1. O que o MADQL é, e o que ele não é

O MADQL tem dois perfis de operação. O **perfil autônomo** (§0) está implementado: um programa
define suas próprias consultas, os nomes de origem são vinculados pelo chamador a origens de dados
configuradas, e saídas explícitas determinam o resultado; nenhum `.mad`, grafo de relatório ou
layout é necessário. O **perfil de edição de documento existente** (§1.1, §2–§6) é proposto: um
programa seria uma projeção textual do grafo de consulta que um `.mad` já armazena, editando esse
grafo, mantendo a participação de consultas e a raiz do documento, resolvendo identificadores de
store, e preservando o layout e o estado ao redor. Nenhum comando da Etapa 1 implementa `emit`,
`apply` ou `save`.

| Preocupação | Responsável |
| --- | --- |
| Gramática alvo, referências de origem, projeção, semântica estática, texto canônico, forma do resultado | este arquivo |
| Execução autônoma, vinculações de origem, autorização, credenciais, envelopes de saída, comandos `emit`/`apply` | [`cli-spec.md`](cli-spec.html) |
| Mapeamento para o grafo de consulta e regras de preservação para o perfil de documento existente | este arquivo |
| Traduzir um `SELECT` colado em uma consulta | [`docs/developers/sql-entry.md`](sql-entry.html) |
| Formato do documento e do store, identidade de linha de consulta, linhas de layout | [a especificação do formato `.mad`](../README.html) e `MAD/Source/rptq/store/MADStoreSchema.m` |

Três regras valem em ambos os perfis:

1. **Nenhum segredo ou endpoint está no programa.** No alvo, o chamador vincula um nome lógico de
   origem a uma origem configurada e fornece a autorização. No perfil de edição, uma declaração de
   origem se vincula a uma linha `RptqDatabase` existente por seu identificador de store. O
   programa nunca carrega host, porta, banco de dados, nome de usuário, senha nem string de
   conexão.
2. **Nenhum layout está no programa.** O alvo não tem nenhum. O perfil de edição preserva o
   layout do documento e não o expressa; o intercâmbio de layout é a §7 da especificação da CLI.
3. **As saídas são assunto do programa.** O perfil autônomo exige saídas explícitas, e elas
   determinam as colunas. O perfil de edição proposto derivaria os campos de uma folha do layout,
   dos links, dos agrupamentos e dos consumidores do documento; uma implementação futura deve
   preservar esse comportamento.

O perfil de edição também fixa a participação de consultas e a identidade da raiz, usa
identificadores de store e preserva layouts, agrupamentos, origens e metadados. Essas regras se
aplicam somente a esse perfil; elas não restringem o alvo.

### 1.1 Dois perfis

| Capacidade | Perfil autônomo (implementado) | Perfil de edição (proposto) |
| --- | --- | --- |
| Documento base | Opcional; nenhum necessário | Obrigatório; a participação de consultas e a raiz são da base |
| Vinculação de origem | O chamador vincula nomes lógicos a origens configuradas | `SOURCE ... ID` vincula linhas `RptqDatabase` existentes |
| Autorização | O chamador fornece credenciais fora do texto | O chamador fornece credenciais na atualização; nenhum segredo no documento |
| Identificadores de store | Nenhum no programa | Ids de store de consulta, origem e campo são a identidade |
| Projeção de folha | Saídas explícitas e ordenadas (**implementado**) | Campos ativos orientados pelo layout; escrito `SELECT *` |
| Saídas de composição | Saídas explícitas e ordenadas | `field AS key` explícito |
| Agrupamentos e agregação | `GROUP BY` e agregados (**implementado**) | Preservados, não expressos |
| Layout | Nenhum necessário | Preservado; não expresso |
| Esquema de resultado | Definido pelo programa | Depende do layout, links, agrupamentos e consumidores |
| Esquema público | Somente saídas; campos privados não são endereçáveis | Todo o resultado ativo-mais-requerido |
| Chaves de junção | Saídas, ou uma chave oculta declarada (design em aberto) | Qualquer campo de esquema que um pai exija |
| Persistência | Texto; salvar em um `.mad` é um recurso futuro | Edita o `.mad` existente |

O perfil autônomo está implementado na Etapa 1. O perfil de edição, incluindo sua representação
de projeção e caminho de migração, permanece proposto (§0.2, §8).

O compilador de entrada SQL existente é reutilizado para o corpo `SELECT` no perfil de edição, mas
não para sua política de substituir a consulta. A entrada SQL exclui e recria a consulta e pode
orfanar referências de layout; o perfil de edição deve preservar a identidade de campo e recusar
uma edição que orfanaria uma referência de layout, agrupamento ou pai (veja §6.3). O compilador do
alvo pode compartilhar o analisador de corpo, mas suas semânticas de saída e de vinculação de
origem são próprias.

---

## 2. O que o perfil de documento existente consegue representar

Esta seção registra o store e o compilador entregues que o perfil de edição proposto deve
preservar. O perfil autônomo implementado reutiliza as mesmas primitivas da engine, mas não usa
este modelo de documento. Nada nesta seção é uma restrição à linguagem autônoma.

### 2.1 O grafo de consulta

Um documento armazena um grafo de linhas `RptqQuery`. Cada consulta possui:

- zero ou mais linhas `RptqQueryTable`, cada uma com um alias computado e ou uma
  `RptqDatabaseSchemaTable` (uma tabela física no `inDatabase` daquela consulta) ou uma
  `upstreamQuery` (outro nó do relatório);
- um `RptqQueryField` por campo de esquema de cada tabela incluída;
- zero ou mais `RptqQueryLinks` (uma condição de junção cada: um campo esquerdo, um campo direito
  e um `MADLinkType`);
- zero ou mais linhas `RptqQueryPredicate` (um lado esquerdo, um operador de comparação e um lado
  direito que é um campo ou uma string de valor armazenado; os predicados são combinados com AND
  de forma plana);
- zero ou mais linhas `RptqQueryGroup` (um campo, uma direção de classificação, um peso e as seções
  de cabeçalho/rodapé de agrupamento do relatório);
- um `sqlSourceText` (proveniência do último texto de entrada SQL aplicado), `override` e
  `overrideText` (lidos hoje apenas por uma descrição de depuração), e um slot `cachedText`.

As entidades e colunas são declaradas em
[`MADStoreSchema.m:494-586`](https://github.com/mthomason/MAD/blob/master/MAD/Source/rptq/store/MADStoreSchema.m). Os tipos de
junção são [`MADQueryLinkType.h:12-20`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryLinkType.h); os operadores
de predicado são [`MADPredicateOperator.h:12-19`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADPredicateOperator.h).

Uma **consulta de origem** (uma folha) tem um `inDatabase` e tabelas físicas. Uma **consulta de
composição** tem tabelas de consulta cujo `upstreamQuery` aponta para outra consulta. Uma consulta
com ambos está fora do perfil; também está uma consulta sem nenhum dos dois (uma consulta vazia),
exceto uma raiz recém-criada antes de sua primeira entrada, que o MADQL nunca vê.

### 2.2 A saída da consulta não é uma lista SELECT armazenada

Este é o fato decisivo, e o rascunho original assumiu o oposto.

- **Uma consulta folha não tem projeção.** O `SELECT` gerado é o conjunto de campos que os
  elementos de dados, elementos agregados, elementos de código de barras, links e agrupamentos do
  relatório referenciam — `MADQueryActiveQueryFields` — mais os campos que um consumidor downstream
  exige
  ([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
  A forma com todos os campos é uma prévia do designer; a atualização usa o conjunto ativo. Os
  nomes de coluna são os aliases gerados `"<queryAlias>"."<schemaField>"` — o alias SQL, por
  exemplo `Invoice0.InvoiceId` — ordenados por esse alias
  ([`MADQuerySelectExpressionActiveFields.m:32-56`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQuerySelectExpressionActiveFields.m)).
  As colunas `outputKey`/`outputIndex` existem em toda linha de campo, mas o compilador da folha
  as ignora; não há projeção de folha que ele respeite.
- **Uma consulta de composição tem uma lista de saída.** Seu `SELECT` é
  `orderedOutputFieldsWithError:`: os campos com um `outputKey` não vazio, ordenados por
  `outputIndex`, cada um emitido sob essa chave
  ([`MADQueryFull.m:415-480`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). Este é o único lugar onde
  um programa pode nomear colunas de saída.

Portanto:

- Uma consulta folha é escrita `SELECT *`. `*` denota "a folha não tem projeção a declarar";
  **não** é uma promessa de que o resultado em runtime tenha todos os campos de esquema. As colunas
  em runtime são uma função do grafo *e* do layout.
- Um alias `AS` em uma projeção de folha é `E_UNREPRESENTABLE` no core 1. Não há onde armazená-lo.
- Uma consulta de composição é escrita com saídas explícitas `field AS key`; a ordem é a ordem de
  saída. Uma chave de saída deve ser não vazia e única.

Se o produto de edição precisar de uma projeção de folha definida por texto, isso é uma mudança
no compilador e na gravação do store: fazer o compilador da folha respeitar o
`outputKey`/`outputIndex` existente em cada `RptqQueryField`. O perfil autônomo já usa saídas
explícitas; o perfil de edição não.

#### 2.2.1 O que `SELECT *` significa

No perfil inicial, orientado pelo layout, `SELECT *` **não** é o "todas as colunas" do SQL.
Ele significa "esta folha não declara projeção; o documento decide as colunas em runtime". Os
elementos de dados, elementos agregados, elementos de código de barras, links, agrupamentos e
consumidores downstream do documento fornecem os campos ativos; o compilador da folha os ordena pelo alias gerado. Se nenhum deles referenciar um
campo, a folha não tem campos ativos: a atualização compila um SELECT vazio e falha com "Empty
query while using only active fields". A forma com todos os campos é uma prévia do designer, não
o resultado da atualização. Uma folha sem campos de layout e sem referências de link, grupo ou consumidor downstream, portanto, não consegue produzir um
resultado, em vez de retornar todas as colunas de esquema.

O perfil autônomo implementado proíbe `SELECT *`: toda saída é listada explicitamente, então a
ordem do resultado é a ordem escrita e nunca depende de metadados. O perfil de edição mantém o
significado orientado pelo layout acima.

Grafias que enganam um leitor de SQL:

| Grafia | O que é | Por que engana |
| --- | --- | --- |
| `SELECT *` (perfil inicial) | "Nenhuma projeção armazenada; o layout decide" | Leitores de SQL esperam todas as colunas; uma folha sem campos ativos falha em vez de retorná-las |
| `FROM q21` | Uma entrada de consulta upstream, não uma tabela | Parece um nome de tabela |
| `field AS key` (composição) | Uma vinculação de chave de saída, não um alias de expressão | Parece um alias SQL; ele define o nome da coluna publicada |
| `WHERE n = 1` | Um literal de string armazenado, canonicalizado para `'1'` | Leitores de SQL esperam tipagem numérica |
| `JOIN ... ON a = b` | Uma igualdade em uma aresta do grafo | Leitores de SQL esperam predicados de junção arbitrários |
| Sem `GROUP BY` | Os agrupamentos são preservados, não expressos | Leitores de SQL esperam agrupamento na instrução |

Uma grafia futura como `SELECT BY LAYOUT` (inicial) ou `SELECT OUTPUT ...` (alvo) evitaria a
ambiguidade da primeira linha; o core 1 mantém `SELECT *` e o documenta aqui.

#### 2.2.2 Uma folha com um layout, um agrupamento e um requisito de pai

Tome uma tabela `Customer` com `CustomerID`, `CompanyName`, `City`, `Phone` e `Country`.
O layout da folha exibe `CompanyName` em Report Detail; a consulta agrupa por `City`; um
pai de composição faz a junção por `CustomerID`.

A engine seleciona `CompanyName` porque o rótulo de dados o referencia, `City` porque o
agrupamento o referencia, e `CustomerID` porque o campo de junção do pai é um campo requerido.
`Phone` e `Country` não estão ativos e nenhum consumidor os exige. O SQL da folha é os
aliases gerados `"Customer0"."City"`, `"Customer0"."CompanyName"` e
`"Customer0"."CustomerID"`, ordenados pelo alias completo. O resultado expõe essas três colunas
com essas chaves.

O layout decide quais campos são selecionados; o pai decide que `CustomerID` também é
requerido; nenhum dos dois decide a ordem. O compilador da folha decide.

Adicione um rótulo de dados para `Phone`: ele entra no conjunto ativo e no resultado, anexado após
`CustomerID` neste exemplo de tabela única. Remova o rótulo `CompanyName`: `CompanyName`
sai somente se nenhum elemento, link, agrupamento ou pai o exigir; a junção do pai por `CustomerID`
não é afetada. Remova o agrupamento `City`: `City` sai a menos que algo mais o referencie. Remova
`CustomerID` da junção e da saída do pai: a folha pode deixar de selecioná-lo, e a referência do
pai deve ir com ele.

Sem layout algum, o agrupamento ainda torna `City` ativo e o requisito do pai ainda
torna `CustomerID` ativo; `CompanyName` desaparece a menos que o pai o exija. Sem
layout, sem agrupamento, sem link e sem requisito de pai, o conjunto ativo fica vazio: o
compilador de campos ativos retorna um SELECT vazio e a atualização falha com o código 5774 ("Empty query
while using only active fields"). Ele não retorna toda coluna de esquema.

#### 2.2.3 Os modos de seleção de campos

| Modo | O que é selecionado | Onde é usado | Endereçável por um consumidor |
| --- | --- | --- | --- |
| Ativo mais requerido (atualização) | Elementos, links, agrupamentos e campos requeridos downstream | `MADQueryFull` com `onlyActiveFields:YES`; atualização | Hoje: toda coluna selecionada no resultado da folha |
| Todos os campos | Todo campo de toda tabela de consulta | Prévia do designer; fallback de `query` do `serve`; `SQLOnlyActiveFields:NO` | Não; não é o resultado da atualização |
| Saídas ordenadas explícitas (alvo proposto) | Saídas públicas mais campos privados para layout, junções, agrupamentos e predicados | Compilador alvo | Somente as saídas |

Predicados de folha são um caso especial: o SQL pode filtrar por uma coluna que não é selecionada,
então um predicado de folha não acrescenta por si só uma coluna ao resultado. Um predicado de
composição é diferente: a filha deve projetar o operando, então a caminhada de atualização o
acrescenta aos campos requeridos.

#### 2.2.4 Encontrando o esquema efetivo

As colunas efetivas de uma folha dependem do contexto do documento: seus elementos de layout,
links, agrupamentos e os campos requeridos do pai. O texto do programa não pode ser lido como um
esquema.

| Superfície | O que informa | É o esquema efetivo? |
| --- | --- | --- |
| `describe --query N` | Os campos declarados de uma folha (todo campo de toda tabela de consulta); as saídas de um nó de composição | Não para uma folha; é o conjunto candidato, não o conjunto selecionado |
| `layout-model --query N` | Seções, elementos, vinculações de campo | Não; mostra quais campos o layout seleciona, não as colunas de resultado |
| `node-result --query N` | As `columns` e `rows` reais do resultado retido | Sim, após uma atualização; autoritativo para uma folha e um nó |
| `export --query N --format json` | As colunas e linhas reais do nó | Sim; `json-report` é somente raiz no contrato atual |
| `mad query --query N` de execução única | SQL de campos ativos para uma folha | O SQL, não um esquema; pode ficar vazio e falhar |
| `query` do `serve` | Primeiro SQL de todos os campos, fallback para o ativo | Não; o fallback é uma prévia, não a consulta de atualização |

O SQL gerado usa o alias de consulta (`Customer0`); `describe` informa o alias armazenado
(`Customer`). Um chamador que compara chaves entre superfícies deve levar isso em conta. A
leitura que retorna as chaves e a ordem reais das colunas é `node-result`, ou um `export` de nó.

#### 2.2.5 O alvo do esquema público

Hoje uma folha não tem distinção público/privado. Sua tabela materializada contém os campos
ativos e requeridos, e um pai pode referenciar qualquer um deles tornando o campo requerido.
Adicionar um campo de layout pode adicionar uma coluna que um consumidor poderia ler; removê-lo
pode remover a coluna. O esquema é uma função do documento, não da consulta.

O perfil alvo dá a uma consulta um esquema público estável: sua lista de saídas ordenada. A tabela
de resultado ainda pode carregar campos privados para layout, junções, agrupamentos e predicados,
mas os consumidores resolvem apenas saídas. Três designs são viáveis:

| Design | Esquema público | Chaves de junção | Custo |
| --- | --- | --- | --- |
| A. Somente saídas | campos `outputKey` na ordem de `outputIndex` | Uma chave de junção de pai deve ser uma saída | Mudanças no compilador, no resolvedor e em `describe`/`node-result`; sem sinalizador oculto |
| B. Saídas mais chaves ocultas | Saídas mais chaves privadas declaradas | Uma chave privada pode ser referenciada por um pai mas não exposta para fora | Precisa de um sinalizador de oculto/projeção e regras de resolvedor; provavelmente uma revisão do store |
| C. Atual tudo-requerido-visível | Todo o resultado ativo-mais-requerido | Qualquer campo de esquema | Sem mudança; sem esquema estável |

Qualquer um dos designs exige chaves de saída únicas e uma ordem de `outputIndex` total e sem
duplicatas. O `orderedOutputFieldsWithError:` atual verifica apenas se existe uma chave não
vazia; um compilador alvo também deve rejeitar chaves duplicadas e índices duplicados ou com
lacunas.

Recomendação: A para o alvo, com B apenas se um relatório real precisar ocultar uma chave de
junção. C é o perfil inicial. Documentos existentes mantêm C a menos que o autor opte por A ou B.
O autor opta por declarar as saídas ordenadas da consulta (um futuro editor de saídas na GUI ou
no `serve`, e a lista de saídas do MADQL alvo) e definir o modo de projeção; nenhum documento
existente muda sozinho.

Acompanhe uma saída através de uma composição aninhada. A folha L publica `customer_id`,
`company_name` e `city`; o pai P faz junção em `L.customer_id` e publica `customer_name` e
`customer.city`; a raiz R consome P e publica `customer_name`. O `Phone` privado de L e qualquer
campo somente de layout nunca chegam a P. Se L remover `company_name`, a saída de P é
`E_BINDING`; se L renomear, P precisa atualizar; se L adicionar ou remover `Phone` em seu
layout, o esquema público não muda.

### 2.3 Os aliases de tabela são computados, não declarados

O alias armazenado de `RptqQueryTable` é o nome da tabela de esquema para a primeira cópia e o nome
mais um índice de descarte para cópias posteriores (`Invoice`, `Invoice0`, …). O SQL gerado usa um
`queryAlias` separado que sempre carrega o índice (`Invoice0`, `Invoice1`, …); o MADQL usa o alias
armazenado, e o compilador o mapeia para o alias SQL. O analisador de entrada SQL aceita ambas as
formas e rejeita `Invoice AS i`
([`docs/developers/sql-entry.md`](sql-entry.html) §5). O MADQL segue a mesma
regra: o alias de uma entrada é o alias computado do documento. Um programa pode escrever o alias,
mas não pode renomear uma tabela. Um alias livre é `E_UNREPRESENTABLE`.

Uma entrada de composição não tem alias de tabela de esquema a computar; ela é identificada por
sua `upstreamQuery`. Seu símbolo no programa é o símbolo da consulta filha, e uma referência de
campo é `<childSymbol>.<outputColumn>`.

### 2.4 Junções e predicados

Um link é exatamente um par de campos, e o gerador acrescenta `ON left = right` para todo tipo de
link ([`MADQueryFull.m:366-380`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). O store pode conter
`INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` e `FULL OUTER`; o analisador de
entrada SQL rejeita `NATURAL` e `CROSS` porque suas formas SQL não aceitam essa condição.
O core 1 suporta `INNER`, `LEFT`, `RIGHT` e `FULL`, cada um com um `ON`. Os outros três estão fora
do perfil: um programa não pode escrevê-los, e um documento contendo um não é representável
(`E_UNREPRESENTABLE`).

Um predicado tem um operador de `=`, `<>`, `>`, `>=`, `<`, `<=` e um lado esquerdo que é um campo.
O lado direito é um campo ou uma string de valor armazenado. Todos os predicados são combinados
com AND. Não há `OR`, `IN`, `LIKE`, `BETWEEN`, função, subconsulta nem `NOT`. Um valor é uma string
no store; o driver o cita na geração. O core 1 aceita uma string entre aspas ou um número como
açúcar e canonicaliza ambos para uma string entre aspas simples, porque é isso que o store guarda.

### 2.5 Agrupamentos são apresentação além de definição

Um `RptqQueryGroup` é tanto uma chave de classificação no nível da consulta quanto o dono das
seções de cabeçalho/rodapé de agrupamento do relatório. O gerador de SQL nunca emite `GROUP BY`;
o agrupamento e a agregação são computados sobre a tabela SQLite materializada. O core 1 não
expressa agrupamentos no programa. `emit` os omite, `apply` os preserva, e uma edição que removeria
o campo ou a tabela de um agrupamento é `E_BINDING`. Um perfil posterior pode adicionar
`GROUP BY`/`ORDER BY` com a semântica de criação de seção que o compilador de entrada SQL já tem;
essa é a decisão 3 da §8.

### 2.6 Composição e relatórios por nó

Todo nó em uma composição é um relatório completo com sua própria consulta e layout; a raiz é o nó
padrão do documento, não o único relatório
([Relatórios de Composição](../composition.html)). Um nó que não é raiz e não é uma entrada
upstream da raiz ainda é um relatório legal e visualizável. Um programa DEVE preservar tal nó; ele
NÃO DEVE rejeitá-lo por estar fora do fecho transitivo da raiz. Isso corrige a §4.4 do rascunho
original.

Um nó pode ser consumido por mais de uma consulta. Um nó pode alimentar outro nó compositor até
qualquer profundidade finita. O grafo deve ser acíclico.

---

## 3. O programa de documento existente (proposto)

**Não implementado na Etapa 1.** Tudo nesta seção descreve o perfil de edição proposto. O exemplo
autônomo implementado é a §0.1; `emit`, `apply` e `save` são comandos futuros, então nenhum
binário entregue lê esta forma.

### 3.1 Exemplo

O exemplo usa símbolos canônicos (`s<sourceID>`, `q<queryID>`), então também é uma saída `emit`
válida. A origem 7 é SQL Server com a tabela `Invoice`; a origem 9 é PostgreSQL com a tabela
`Payment`. Os ids são ilustrativos.

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;
QUERY q21 ID 21 ON s7 AS SELECT * FROM Invoice;
QUERY q22 ID 22 ON s9 AS SELECT * FROM Payment;
QUERY q23 ID 23 AS SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid FROM q21 LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;
ROOT q23;
```

Para legibilidade, este é o mesmo programa com quebras de linha; `emit` escreve a forma canônica
de uma linha da §6.1:

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;

QUERY q21 ID 21 ON s7 AS
  SELECT * FROM Invoice;

QUERY q22 ID 22 ON s9 AS
  SELECT * FROM Payment;

QUERY q23 ID 23 AS
  SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid
  FROM q21
  LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;

ROOT q23;
```

`q21` e `q22` são folhas. `q23` é de composição: suas entradas são os dois símbolos de consulta,
suas saídas são as duas colunas nomeadas. `q21.InvoiceId` nomeia a coluna de saída da folha pelo
nome do campo de esquema (o alias gerado da folha é interno); `q22.Amount` igualmente. Se `q22`
fosse de composição, suas saídas seriam seus `outputKey`s.

Os dados: ids de Invoice 1, 2, 3; linhas de Payment `(1, 10)`, `(1, 15)`, `(3, 0)`. O resultado é
o saco `(1, 10)`, `(1, 15)`, `(2, NULL)`, `(3, 0)`: ambos os pagamentos sobrevivem, a fatura não
paga sobrevive, e a coluna `paid` é anulável no lado direito da junção à esquerda. Este é o
resultado da consulta antes do agrupamento, classificação ou paginação do relatório.

Os próprios campos de runtime das folhas não são especificados por este programa: `SELECT *` é a
forma orientada pelo layout da §2.2.1, não o todas-as-colunas do SQL, e as colunas de runtime são
os campos que o relatório seleciona (§2.2). O programa de composição referencia dois deles, o que
os torna obrigatórios no `SELECT` gerado de cada folha; as folhas ainda podem projetar mais campos
para seus próprios layouts.

### 3.2 Escopo do core 1

Em escopo:

- origens, ids e símbolos de consulta, a raiz, origens versus consultas de composição;
- tabelas físicas e aliases computados em uma folha;
- entradas de consulta upstream em uma consulta de composição;
- junções `INNER`, `LEFT`, `RIGHT` e `FULL` com uma igualdade;
- predicados combinados com AND sobre campos e valores de string/número;
- colunas de saída de composição com nomes e ordem;
- emit canônico e apply em staging contra um documento existente;
- preservação de layout, agrupamentos, origens, endpoints, credenciais e metadados.

Fora do escopo no core 1, e o motivo:

| Construção | Status | Por quê |
| --- | --- | --- |
| Criar ou excluir uma consulta | `E_REFERENCE` | A participação de consultas é da base; a alocação é um perfil posterior |
| Uma projeção ou alias de folha no core 1 | `E_UNREPRESENTABLE` | O compilador da folha não tem projeção armazenada a respeitar |
| Projeção de folha independente de layout | Fora do perfil de edição | **Implementado** no perfil autônomo; o armazenamento do perfil de edição está em aberto |
| Um alias de tabela livre (`Invoice AS i`) | `E_UNREPRESENTABLE` | Os aliases são computados |
| `GROUP BY`, `ORDER BY`, agregação | `E_SYNTAX` para um programa de edição | **Implementado** no perfil autônomo; o perfil de edição preserva agrupamentos |
| Junções `NATURAL`, `CROSS`, `EQUI` | `E_UNREPRESENTABLE` em um documento; `E_SYNTAX` em um programa | A forma de um par do gerador não se encaixa |
| `OR`, `IN`, `LIKE`, `BETWEEN`, funções, subconsultas, `NOT` | `E_SYNTAX` | Não representável no modelo de predicados |
| `DISTINCT`, `LIMIT` | `E_SYNTAX` | Não armazenados; o aplicativo possui seu limite de resultados |
| Endpoints, credenciais, strings de conexão | n/a | Estado da CLI e do documento |
| Layout, seções, elementos | n/a | Especificação da CLI §7 |

---

## 4. Sintaxe concreta para o perfil de edição (proposto)

Convenção EBNF: terminais entre aspas; vírgula para sequência; `|` para escolha; `{}` zero ou
mais; `[]` opcional. O símbolo inicial consome toda a entrada. Os tokens léxicos abaixo são
atômicos. Esta é a gramática de edição do core 1; a gramática autônoma implementada é a §0.1.1.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", symbol, ";" ;
source     = "SOURCE", symbol, "ID", positive, ";" ;
query      = "QUERY", symbol, "ID", positive, ["ON", symbol], "AS", select, ";" ;
select     = "SELECT", projection, "FROM", input, {join}, [where] ;
projection = "*" | output, {",", output} ;
output     = field, "AS", name ;
input      = (tableName | symbol), ["AS", name] ;
join       = joinType, "JOIN", input, "ON", field, "=", field ;
joinType   = "INNER" | "LEFT" ["OUTER"] | "RIGHT" ["OUTER"] | "FULL" ["OUTER"] ;
where      = "WHERE", predicate, {"AND", predicate} ;
predicate  = field, operator, (field | literal) ;
field      = name, ".", name ;
operator   = "=" | "<>" | ">" | ">=" | "<" | "<=" ;
literal    = string | number ;
name       = bare | quoted ;
tableName  = name ;
symbol     = name ;
version    = "1" ;
positive   = decimal, 1..9223372036854775807, no leading zero ;
```

Regras léxicas:

- UTF-8, sem BOM. Entre tokens: espaço, tabulação, CR, LF, e um comentário de linha de `--` até o
  fim da linha ou do arquivo.
- Faça a varredura de tokens maximais. Tokens de palavra ou número adjacentes exigem um separador.
- `bare` corresponde a `[A-Za-z_][A-Za-z_0-9]*`. As palavras-chave são ASCII, não diferenciam
  maiúsculas de minúsculas, e são reservadas: `MADQL`, `SOURCE`, `QUERY`, `ID`, `ON`, `AS`,
  `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `JOIN`, `WHERE`, `AND`, `ROOT`.
- `quoted` é um nome entre aspas duplas; uma aspa duplicada codifica uma aspa. O nome decodificado
  deve ser não vazio e não deve conter NUL, CR nem LF. Nomes nus e entre aspas denotam a sequência
  exata de valores escalares Unicode decodificada; a comparação diferencia maiúsculas de
  minúsculas, sem normalização.
- `string` fica entre aspas simples; uma aspa simples duplicada codifica uma aspa. O valor
  decodificado pode conter qualquer escalar exceto NUL. `number` é um `-` opcional e dígitos ASCII,
  sem expoente e sem zero à esquerda, a menos que o valor seja exatamente `0`.
- Uma versão diferente de `1` é `E_VERSION`.
- Fim da entrada dentro de um nome ou string entre aspas é `E_SYNTAX`.
- Um nome que é uma palavra-chave nua deve estar entre aspas.

A gramática tem deliberadamente uma produção `projection` para os dois tipos de consulta, mas as
semânticas diferem (§5.3): `*` é legal somente em uma folha; uma lista de saída é legal somente em
uma consulta de composição. Escrever a errada é `E_UNREPRESENTABLE`, não um erro de análise,
porque o texto está bem formado e o modelo do documento é o que o recusa.

Uma `input` é um nome de tabela física quando a consulta declara `ON <source>`; é um símbolo de
consulta quando a consulta não declara. Os dois namespaces não se sobrepõem dentro de uma consulta.

Um `AS <name>` opcional em uma entrada DEVE ser igual ao alias computado da entrada (§2.3). `emit`
o omite quando ele repetiria o nome da tabela. Um alias diferente é `E_UNREPRESENTABLE`.

---

## 5. Semântica estática do perfil de edição (proposto)

A regra de participação, os identificadores de store, os campos derivados do layout e as regras de
vinculação nesta seção pertencem ao perfil de edição proposto. As semânticas autônomas
implementadas compartilham a intenção relacional, mas não estas regras de identidade de documento.

### 5.1 Namespaces e identidade

1. Um símbolo de origem e um símbolo de consulta são locais ao programa. Cada um é declarado
   exatamente uma vez. Símbolos de origem e símbolos de consulta são namespaces separados; uma
   origem e uma consulta podem compartilhar um nome. Os símbolos canônicos são `s<decimal source
   id>` e `q<decimal query id>`.
2. Um `ID` de origem é um `RptqDatabase.identifier` existente na base. Um `ID` de consulta é um
   `RptqQuery.identifier` existente. Uma declaração cujo id não existe, ou cujo id pertence ao
   tipo errado, é `E_REFERENCE`.
3. Um programa DEVE declarar toda consulta da base exatamente uma vez, com o mesmo id e a mesma
   raiz. Consultas ausentes, extras, duplicadas ou renumeradas são `E_REFERENCE`. Esta é a regra
   de participação. É o que permite que uma edição direcionada preserve nós não relacionados.
4. Uma origem pode ser declarada e usada por várias folhas. Uma origem na base que nenhuma folha
   usa não é declarada e é preservada.
5. Um símbolo não é um nome de documento. Declarar `QUERY q21` não lê nem grava `RptqQuery.name`;
   não é uma renomeação. O nome de exibição de uma consulta é metadado do documento.

### 5.2 Entradas e aliases

1. Em uma folha, toda entrada é uma tabela física da origem declarada pela consulta, resolvida
   contra o esquema capturado dessa origem. O nome da tabela DEVE coincidir com a grafia capturada;
   um nome entre aspas é comparado exatamente. Não há qualificação de catálogo ou esquema no core
   1: um nome com um ponto é um nome de tabela, entre aspas.
2. Em uma consulta de composição, toda entrada é um símbolo de consulta, e essa consulta DEVE
   existir, NÃO DEVE ser a própria consulta, e NÃO DEVE criar um ciclo. Uma entrada de folha e uma
   entrada de consulta não podem compartilhar um `FROM`.
3. Um alias de entrada DEVE ser o alias computado: o nome da tabela para a primeira cópia, o nome
   mais um índice de descarte decimal para cópias posteriores, ou o símbolo da consulta filha para
   uma entrada de composição. Um alias que renomeia é `E_UNREPRESENTABLE`.
4. Um alias de relação é único dentro de um `FROM`. Duas cópias de uma tabela usam dois aliases
   computados diferentes.
5. Toda referência de campo é qualificada por um alias de entrada. Uma referência a um alias que
   não está no `FROM` é `E_REFERENCE`; um campo que não está no esquema daquela entrada é
   `E_FIELD`.

### 5.3 Projeção

1. A projeção de uma folha DEVE ser `*`. Ela declara que a folha não tem projeção armazenada; as
   colunas de runtime seguem a §2.2. Qualquer lista de saída explícita em uma folha é
   `E_UNREPRESENTABLE`.
2. A projeção de uma consulta de composição DEVE ser uma lista de saída não vazia. Cada saída é
   `<input>.<field> AS <key>`:
   - `<input>` é um alias de entrada no `FROM`;
   - `<field>` é um campo do esquema de saída daquela entrada — o nome de campo de esquema de uma
     filha folha, ou o `outputKey` de uma filha de composição;
   - `<key>` é não vazia e única na lista; uma duplicata é `E_DUPLICATE`.
3. A ordem de saída é a ordem escrita, e ela se torna o par `outputKey`/`outputIndex` nas linhas
   `RptqQueryField` correspondentes. Um campo usado apenas em uma junção ou predicado não é uma
   saída; ele permanece na consulta como um campo que não é de saída.
4. Uma consulta de composição DEVE ter ao menos uma saída. Uma consulta de composição com zero
   saídas não tem colunas de resultado representáveis no core 1; ela é `E_UNREPRESENTABLE`, não
   uma lista vazia.

### 5.4 Junções

1. Uma junção tem exatamente uma igualdade, `left = right`. Cada lado é um campo. Exatamente um
   lado pertence à entrada recém-introduzida; o outro pertence ao lado esquerdo acumulado. A junção
   é avaliada da esquerda para a direita.
2. O tipo de junção é um de `INNER`, `LEFT`, `RIGHT`, `FULL`. `OUTER` é aceito como palavra
   opcional depois de `LEFT`, `RIGHT` ou `FULL`; `emit` o omite. Um tipo fora deste conjunto é
   `E_SYNTAX` em um programa e `E_UNREPRESENTABLE` em um documento.
3. O grafo de junções DEVE ser acíclico. Uma aresta de retorno é `E_CYCLE`, e o diagnóstico
   identifica um membro do ciclo.
4. Toda entrada é conectada pela cadeia de `FROM`/junção por construção; a gramática não tem junção
   por vírgula, e uma junção cruzada não está no core 1.

### 5.5 Predicados

1. Todo predicado é `field operator (field | literal)`. Um operando de campo resolve como um campo
   de projeção. Um literal é uma string ou número; sua forma armazenada é a string decodificada.
2. Um predicado sobre um campo de uma entrada que não está no `FROM` é `E_REFERENCE`. Uma
   comparação cujos operandos não podem ser comparados fielmente é `E_TYPE`; o core 1 não define
   coerções entre drivers além da própria comparação do driver da folha e das regras de
   materialização SQLite da consulta de composição.
3. Os predicados são combinados com AND na ordem escrita. Predicados duplicados não são um erro;
   eles são redundantes, não errados.
4. Um literal `NULL` não está no core 1. Uma comparação com SQL NULL não tem predicado
   representável; use uma comparação de campo ou deixe o filtro de fora.

### 5.6 Raiz e alcançabilidade

1. Exatamente um `ROOT <query symbol>;` é exigido. O símbolo DEVE nomear uma consulta declarada.
2. Em uma composição, o id da raiz DEVE ser igual ao id de raiz armazenado na base; uma raiz
   diferente é `E_ROOT`. Em um relatório comum não há `RptqDocument.rootQuery` armazenado: sua
   única consulta padrão é a raiz do relatório para o programa. `emit` nomeia essa consulta, e
   `apply` preserva o estado sem raiz do store; criar uma linha de raiz em um relatório comum é
   `E_ROOT`, não uma correção de compatibilidade.
3. Uma consulta que não está upstream da raiz ainda é legal: uma composição pode conter um
   relatório folha que a raiz não consome, e esse relatório é visualizável independentemente
   (§2.6). O programa o declara como qualquer outra consulta.
4. O grafo DEVE ser acíclico. Uma consulta pode alimentar vários consumidores. Um consumidor pode
   consumir várias entradas.

### 5.7 Verificações offline e vinculadas

1. Gramática, namespaces de símbolos, declarações duplicadas, unicidade de nomes de saída, sintaxe
   de alias e o grafo de dependências são verificáveis sem um documento (`check PROGRAM`).
2. Correspondência de alias computado, resolução de esquema de origem, existência de id de
   origem/consulta, participação, identidade de raiz, representabilidade de folha, existência de
   campo de saída e preservação de vinculação de layout/agrupamento/pai exigem a base
   (`check --against BASE` e `apply`).
3. Nenhum dos modos se conecta a uma origem. As verificações de campo físico usam o esquema
   capturado, não o servidor ativo. Um `check PROGRAM` sem uma base informa
   `documentChecks: "pending"`.
4. `apply` realiza as mesmas verificações que o `check` vinculado; não há um modo "forçar"
   separado no core 1.

---

## 6. Serialização, aplicação e preservação (perfil de edição, proposto)

`emit` e `apply` são as operações do perfil de edição proposto, e nenhum comando da Etapa 1 as
implementa. A execução autônoma não as usa: seu programa é o texto-fonte, e executá-lo produz um
resultado em vez de editar um relatório. As regras de preservação abaixo são o que uma
implementação futura de edição deve manter.

### 6.1 Texto canônico

`emit BASE` escreve um programa UTF-8, `MADQL 1;` primeiro, um LF final e nenhum BOM. Ele escreve:

1. declarações de origem em id de origem crescente;
2. definições de consulta em id de consulta crescente;
3. `ROOT q<id>;`.

Regras de formatação:

- Palavras-chave em maiúsculas; um espaço ASCII entre tokens; uma vírgula seguida de um espaço;
  nenhum preenchimento ao redor de `.`; sem tabulações; uma declaração por linha.
- Os símbolos canônicos são `s<sourceID>` e `q<queryID>`, sempre nus.
- Um nome de tabela, campo ou saída é nu quando corresponde a `[A-Za-z_][A-Za-z_0-9]*` e não é uma
  palavra-chave; caso contrário, fica entre aspas duplas com aspas duplicadas.
- Um valor de predicado é sempre uma string entre aspas simples, mesmo quando parece numérico.
  Esta é a forma armazenável; um programa pode escrever um número, e `apply` armazena seu texto
  decimal.
- Uma folha é `SELECT * FROM <table> [AS <computed alias>] ...`; o `AS` é omitido quando o alias é
  igual ao nome da tabela.
- Uma entrada de composição é `FROM q<childID>`; um campo é `q<childID>.<name>`.
- Uma junção é `LEFT JOIN <input> ON <left> = <right>`. `INNER` é escrito para uma junção interna;
  `OUTER` é omitido.
- Uma cláusula `WHERE` é `WHERE <predicate> AND <predicate> ...` na ordem armazenada.
- Comentários são ignorados na entrada e nunca emitidos.
- `emit` falha com `E_UNREPRESENTABLE` e não escreve texto parcial se alguma consulta não puder ser
  representada.

Emissão seguida de `apply` DEVE reproduzir os ids de consulta, os aliases de tabela e os índices de
descarte, os tipos de link e pares de campos, os predicados e seus valores armazenados, as chaves
de saída e a ordem, o id da raiz, e toda consulta que não está upstream da raiz. Reemitir um
programa aplicado com sucesso DEVE ser idêntico byte a byte.

### 6.2 Apply é uma edição de documento em staging

`apply PROGRAM --against BASE --out NEW`:

1. Analisa e verifica o programa, depois o verifica contra `BASE` (§5.7).
2. Copia `BASE` para um diretório de staging no sistema de arquivos do destino.
3. Aplica a edição do grafo ao store em staging, usando as mesmas fábricas que o designer de
   consultas e `serve` usam (`newQueryTableForSchemaTable:`, `newQueryLinksWithLeftField:`,
   `newQueryPredicateFactory…`, os auxiliares de agrupamento e saída). Não usa a substituição
   excluir-e-recrear do compilador de entrada SQL.
4. Salva, reabre o documento em staging e verifica os ids, arestas, saídas e vinculações
   sobreviventes.
5. Publica `NEW` com uma renomeação atômica sem substituição; em qualquer falha, `NEW` fica
   intacto.

O contrato de comando, o staging e os códigos de saída estão em [`cli-spec.md`](cli-spec.html)
§5.4. `apply` não atualiza. Um novo caminho não tem cache nem vinculação de credencial.

### 6.3 Preservação

Apply DEVE preservar, byte a byte onde o formato permitir:

- as seções de layout, linhas, elementos, tipografia, geometria e vinculações de campo de cada
  consulta;
- todo `RptqQueryGroup` e suas seções de cabeçalho/rodapé de agrupamento;
- as linhas `RptqDatabase` e `RptqDatabaseCredentals`, endpoints, id de driver e dica de nome de
  usuário de cada origem;
- a linha do documento, o tamanho do papel, o plist de metadados, a miniatura e o registro de
  capacidades exigidas;
- o `sqlSourceText` de cada consulta quando o programa não muda o grafo daquela consulta;
- toda consulta que não está upstream da raiz.

A identidade de campo é `(query, query table, schema field)`. Uma edição que mantém uma tabela e um
campo mantém a linha `RptqQueryField`, então o `referencesQueryField` de um elemento de layout
continua válido. Uma saída de composição que mantém sua chave e campo mantém sua linha de saída;
uma saída renomeada muda a chave na mesma linha de campo, e um pai que resolve o campo de esquema
compartilhado segue a nova chave. Remover a própria saída é diferente: um consumidor que precisava
daquela coluna não a tem mais.

Apply DEVE recusar a edição inteira, com `E_BINDING`, quando ela orfanaria qualquer referência
retida:

- o `referencesQueryField` de um elemento de layout cuja tabela ou campo seria removido;
- o campo de um agrupamento ou suas seções;
- a referência de um pai de composição a um campo filho que deixaria de ser uma saída;
- uma saída que um elemento de layout no mesmo nó exibe, se a saída for removida.

Nada é gravado parcialmente: a base e o destino ficam inalterados.

`sqlSourceText` é proveniência, não semântica. Uma consulta de entrada SQL é emitida a partir de
seu grafo compilado; o texto inserido não faz parte do programa. O core 1 DEVE limpar
`sqlSourceText` em uma consulta cujo grafo o programa muda, e DEVE preservá-lo em uma consulta que
o programa não muda; o resultado do apply DEVE informar qual ocorreu. A decisão 5 da §8 registra a
alternativa (deixar o texto obsoleto e marcá-lo como obsoleto) e a recomendação.

### 6.4 O que é não representável

Um estado de documento que o core 1 não consegue reproduzir é `E_UNREPRESENTABLE` em `emit`. Ele
NÃO DEVE ser silenciosamente descartado ou aproximado:

- uma consulta com tanto um banco de dados de origem quanto uma entrada upstream, ou com nenhum
  dos dois;
- uma consulta cujo tipo de junção é `EQUI`, `NATURAL` ou `CROSS`;
- uma consulta com uma referência de campo que não resolve exatamente um campo de esquema;
- uma consulta de composição com um `outputKey` duplicado ou vazio, ou uma ordem de saída não
  contígua que não pode ser reconstruída;
- uma consulta cujo `override` ou `overrideText` é lido por um compilador futuro (hoje não; hoje é
  preservado como metadado);
- um documento cuja revisão de store é mais nova do que a engine consegue ler, o que falha antes
  como um erro de contêiner/documento.

Texto de entrada SQL nativo e projeção dependente do relatório **não** são não representáveis. Eles
são proveniência e layout, respectivamente; o grafo compilado é o que o MADQL lê, e o layout é
preservado. Isso corrige o L08 do rascunho original e sua regra de "entrada SQL nativa".

### 6.5 Edições trabalhadas contra um documento composto

Tome o exemplo da §3.1: folhas `q21` e `q22`, raiz de composição `q23`, e um layout em cada
nó. `emit` escreve o grafo, não o layout.

**Aplique o texto emitido sem mudanças.** É um no-op: os mesmos ids de consulta, tabelas, links,
predicados, chaves e ordem de saída, e raiz; layouts, agrupamentos, origens, endpoints, credenciais,
papel e metadados ficam intocados; `sqlSourceText` é preservado porque nenhum grafo mudou. Nenhuma
atualização roda, então nenhum cache é publicado.

**Edite um predicado.** Mude o `WHERE Customer.City = 'London'` de `q21` para `'Paris'`. A
consulta é identificada pelo id 21; o operando do predicado pelo seu alias de entrada e campo.
Predicados e links são substituídos integralmente para a consulta editada; tabelas, campos, chaves
e ordem de saída, vinculações de layout, agrupamentos e origens sobrevivem. `sqlSourceText` de
`q21` é limpo porque seu grafo mudou, e o resultado do apply informa isso. O cache permanece a
geração anterior até uma atualização; um documento gravado em um novo caminho não tem cache.

**Remova ou renomeie uma saída usada downstream.** Remover uma saída filha que um pai de
composição consome — por exemplo, a chave de cliente em que `q23` faz junção — enquanto o pai a
referencia é `E_BINDING`; nada é gravado. Renomeá-la mantém a linha de campo e toda vinculação de
layout, mas muda a chave pública; um pai que ainda referencia a chave antiga é
`E_BINDING` a menos que o mesmo programa atualize o pai. Remover uma saída que ninguém usa é
permitido; o campo pode permanecer privado, o esquema público encolhe, e um consumidor externo
que lia a coluna antiga quebra de uma forma que o MAD não consegue ver. É por isso que a remoção é
explícita e o resultado do apply nomeia a mudança do esquema público.

**Regras de ambiguidade.** Uma consulta é identificada por `RptqQuery.identifier`, nunca pelo nome
de exibição. Um campo é identificado por sua tabela de consulta (alias e índice de descarte) e
campo de esquema; um nome que resolve para duas cópias é `E_REFERENCE`, e uma chave de saída
duplicada é `E_DUPLICATE`. Predicados e links são substituídos integralmente por consulta editada,
então triplas duplicadas `(left, operator, value)` não podem ser confundidas entre si; nenhuma
delas é referenciada por um layout. Uma chave de saída alterada no mesmo campo é uma renomeação;
um campo alterado com a mesma chave é uma substituição; se uma referência downstream não puder ser
classificada, a edição é `E_BINDING`.

Remover uma tabela também remove seus links e predicados; se qualquer layout, grupo, saída de pai ou link de pai retido referenciar um de seus campos, a edição é `E_BINDING`. Uma junção não é uma referência nomeada por si só, então um programa consistente pode substituí-la; ela nunca é preservada apenas pelo nome.

**O que a linguagem não consegue expressar e deve preservar.** Geometria de layout, conteúdo,
tipografia, linhas de seção, seções de agrupamento, campos de conexão, credenciais, papel e
metadados do documento não estão no programa. Apply os preserva. Mudar um endpoint de origem ou
uma credencial é uma operação da CLI/runtime, não uma edição do MADQL; mudar um id de origem no
programa é um `E_REFERENCE`.

**Editar não é reconstruir.** O core 1 edita um `.mad` existente. O programa depende dos ids de
consulta, esquemas capturados, origens, layouts, agrupamentos e metadados da base. Reconstruir um
documento apenas a partir de texto MADQL também precisaria de criação de documento, definições de
origem e credenciais, captura de esquema, criação de consulta/layout/agrupamento/seção, alocação de
id e intercâmbio de layout. O MADQL não fornece isso; as superfícies de criação, credencial e
layout da CLI fornecem. Essa lacuna é a resposta a "o que mais o MAD precisaria antes de criar a
partir de um diretório vazio".

---

## 7. Corpus de aceitação

Os casos L e C são testes propostos do perfil de edição de documento existente. `L01`–`L12`
revisam o corpus original; `L13`–`L23` adicionam os casos que a revisão considerou ausentes. Os
casos T são requisitos autônomos: T01 é implementado pelos testes de processo da Etapa 1, e os
casos de edição não são implementados por nenhum comando entregue.

**Base.** As linhas L são testes de aceitação propostos; L12, L16–L18 e L21–L22 também afirmam
comportamento fixado por testes existentes. As linhas C dizem explicitamente se o comportamento
esperado é atual ou proposto. Evidência existente:

| Teste existente | O que ele fixa |
| --- | --- |
| `MADQuerySelectExpressionTests.m` | Elementos, agregados, códigos de barras, links e agrupamentos tornam campos ativos; um campo não referenciado não é |
| `MADQueryFullTests.m` | SQL ativo versus de todos os campos; ordem de alias gerada; o contrato de consulta ativa vazia (código 5774) |
| `RptqStoreContextTests.m` | `outputKey`/`outputIndex` e revinculação através de uma composição aninhada |
| `MADReportExporterTests.m` | Projeções de nó, projeções estreitas e as colunas publicadas |

| ID | Mutação ou fixture | Resultado observável |
| --- | --- | --- |
| L01 | O exemplo da §3.1 sobre as linhas da §3.1 | Esquema ordenado `invoice_id, paid` e o saco de quatro linhas `(1,10) (1,15) (2,NULL) (3,0)` |
| L02 | Declarar `q23` antes de `q21`/`q22` | Mesmo grafo e resultado; referências para frente são legais |
| L03 | Um programa que adiciona uma quarta consulta consumindo `q23` e `q22`, e a define como raiz | `E_REFERENCE` no core 1 (a participação é da base); o mesmo caso é o primeiro teste do perfil de criação na §8 |
| L04 | Mudar um `FROM` de composição para um símbolo de consulta não declarado | `E_REFERENCE` naquela entrada |
| L05 | Introduzir uma aresta de retorno | `E_CYCLE`; o diagnóstico identifica um membro do ciclo |
| L06 | Duplicar uma chave de saída, um id de consulta ou um símbolo de consulta | `E_DUPLICATE` na segunda definição |
| L07 | Escrever errado um campo de origem projetado | `E_FIELD` com a consulta e a localização do campo |
| L08 | Emitir um documento cuja consulta foi construída através da entrada SQL | Emite a partir do grafo compilado; a política de `sqlSourceText` da §6.3 é verificada; nenhum `E_UNREPRESENTABLE` apenas por proveniência |
| L09 | Emit/apply/emit de um grafo representável com um layout em cada nó | Bytes canônicos idênticos; todo layout, vinculação de campo e agrupamento inalterados |
| L10 | Remover uma saída que um pai ou um layout no mesmo nó ainda usa | `E_BINDING`; base e destino inalterados |
| L11 | Campos de origem chamados `Order`, `a.b` e `a"b` | Nomes entre aspas sobrevivem à ida e volta |
| L12 | Uma única origem SQLite, uma folha, sem junções, sem linha de raiz armazenada | `emit` nomeia a consulta padrão como `ROOT`; apply preserva o relatório comum (sem raiz) e seu layout |
| L13 | `SELECT i.Id AS x` em uma folha | `E_UNREPRESENTABLE`; uma folha não tem projeção |
| L14 | `FROM Invoice AS i` (um alias livre) | `E_UNREPRESENTABLE`; os aliases são computados |
| L15 | Um predicado `WHERE Invoice.City = 'London'` e um valor contendo uma aspa | A ida e volta preserva o operador e o valor decodificado byte a byte |
| L16 | Um documento com um link `CROSS`, `NATURAL` ou `EQUI` | `emit` dá `E_UNREPRESENTABLE`; um programa que escreve um dá `E_SYNTAX` |
| L17 | Um relatório agrupado emite sem `GROUP BY`; apply deixa suas seções de agrupamento inalteradas; remover o campo do agrupamento | O texto canônico omite o agrupamento; as seções sobrevivem; a remoção é `E_BINDING` |
| L18 | Aplicar uma edição de consulta e reabrir | `document-info` mostra o mesmo driver, endpoint e dica de nome de usuário; nenhuma credencial aparece em lugar algum do documento |
| L19 | Mudar o id da raiz | `E_ROOT`; nada é gravado |
| L20 | Omitir uma consulta da base, adicionar uma nova consulta ou renumerar uma | `E_REFERENCE`; a participação é exata |
| L21 | Uma folha que não é raiz e que a raiz não consome | Legal; emit a declara, apply a preserva e ao seu layout |
| L22 | Uma folha sem campos ativos no perfil inicial | `emit` escreve `SELECT *`; a atualização falha com "Empty query while using only active fields"; nenhuma coluna é inventada |
| L23 | Uma folha do perfil de edição com saídas explícitas e ordenadas | O perfil autônomo a aceita; o perfil de edição proposto a rejeita por estar fora daquele perfil; o primeiro teste da decisão de projeção do perfil de edição |

O exemplo de folha da §2.2.2, declarado como casos com uma base atual/proposta:

| ID | Mutação ou fixture | Base | Resultado observável |
| --- | --- | --- | --- |
| C01 | Layout exibe `CompanyName`, agrupa por `City`, pai faz junção em `CustomerID` | Atual | Colunas efetivas `Customer0.City`, `Customer0.CompanyName`, `Customer0.CustomerID`, nessa ordem; o pai lê `CustomerID` |
| C02 | C01 mais um rótulo de dados `Phone` | Atual para legado; proposto para alvo | O legado adiciona `Customer0.Phone`; as saídas públicas do alvo ficam inalteradas e `Phone` é privado |
| C03 | C01 sem o rótulo `CompanyName`, com e sem um requisito de pai | Atual | Sem requisito de pai `CompanyName` está ausente; com um, ele permanece |
| C04 | C01 sem layout algum | Atual | `City` (agrupamento) e `CustomerID` (pai) permanecem; `CompanyName` está ausente |
| C05 | Sem layout, agrupamento, link ou requisito de pai | Atual | O SQL de campos ativos fica vazio; a atualização falha com o código 5774; `describe` ainda lista todo campo e a prévia de todos os campos do `serve` não é o resultado |
| C06 | Saídas de folha explícitas `customer_id`, `company_name`, `city`; `Phone` privado | Proposto | Colunas públicas na ordem de `outputIndex`; `Phone` não é endereçável por um pai; `describe` e `node-result` informam somente saídas |
| C07 | Aninhado: L produz `customer_id`/`company_name`/`city`; P faz junção em `customer_id` e produz `customer_name`/`city`; R consome P | Proposto | P vê somente as saídas de L; R vê somente as saídas de P; adicionar ou remover um campo privado de layout em L não muda nenhum dos dois |
| C08 | Remover a saída `company_name` de L enquanto P a produz | Proposto | `E_BINDING`; nada é gravado |
| C09 | Renomear `company_name` de L para `name` enquanto P ainda referencia `company_name` | Proposto | `E_BINDING`; se o mesmo programa atualizar P, a identidade de campo e o layout sobrevivem e a chave pública muda |
| C10 | Editar somente um predicado | Proposto | Layout, agrupamentos, origens e saídas sobrevivem; `sqlSourceText` daquela consulta é limpo; o cache fica inalterado até a atualização |
| C11 | Emit e apply sem mudanças | Proposto | No-op; os bytes reemitidos são idênticos; layout, agrupamentos, origens e metadados ficam inalterados |
| C12 | Cópias de tabela duplicadas com o mesmo campo de esquema; chaves de saída duplicadas | Atual para a ambiguidade; proposto para os diagnósticos | Um requisito pelo id do campo de esquema pode selecionar ambas as cópias; uma referência de programa não qualificada é `E_REFERENCE`; chaves de saída duplicadas são `E_DUPLICATE` |
| C13 | O mesmo programa de folha `SELECT *` contra dois layouts diferentes | Atual | Os dois esquemas de `node-result` diferem; o chamador deve ler `node-result` ou um export de nó, não o texto do programa ou `describe` |

Os casos ilustrativos do alvo:

| ID | Caso | Base | Resultado observável |
| --- | --- | --- | --- |
| T01 | O programa de dois sistemas da §0.1 com ambos os nomes vinculados | **Implementado** (Etapa 1) | As colunas ordenadas e as três linhas da §0.1; nenhum `.mad`, grafo de relatório ou layout existe |
| T02 | Omitir a vinculação `ledger` | **Implementado** (Etapa 1) | `E_SOURCE` antes de conectar; o diagnóstico nomeia `ledger`; nenhum resultado parcial |
| T03 | Omitir ou rejeitar a credencial `billing` | **Implementado** (Etapa 1) | `E_CREDENTIAL`/`E_SOURCE` antes de conectar; nenhum segredo aparece na saída |
| T04 | Executar o mesmo programa com um documento opcional cujas origens coincidem | **Implementado** (`--against`) | Os nomes resolvem para as origens do documento; o texto do programa fica inalterado |
| T05 | Salvar o programa em um `.mad` | Futuro | Um documento carrega a definição; um layout é opcional; executá-lo não exige `emit`/`apply` |

O corpus de edição executa na mesma revisão da engine no Linux, Windows, macOS nativo e na ação do
iOS quando ela existir. Uma build que apenas analisa não é conforme: ela deve aplicar, salvar,
reabrir e preservar o layout (§6.3). Uma execução autônoma alvo deve produzir o resultado da §0.1 a
partir da mesma revisão da engine sem um documento. A matriz de plataformas e as verificações do
binário instalado estão em [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Decisões antes de chamar a linguagem de 1.0

Estas são decisões de design e escolhas de implementação em aberto. A Etapa 1 implementa a
linguagem relacional autônoma com projeção independente de layout, vinculação de origem e um
executor sem documento. A representação, a migração e o salvamento em um `.mad` do perfil de
edição continuam decisões. As decisões das quais uma implementação depende mais diretamente:

| Decisão | Direção recomendada | Por que importa | Depende de |
| --- | --- | --- | --- |
| 1. Projeção de folha | **Implementado** para saídas autônomas; representação do perfil de edição em aberto | O esquema do resultado deve vir do programa, não de um layout | Compilador alvo, resolução público/privado, migração |
| 2. Criação e ids | Perfil de edição: criação separada; alvo: consultas definidas pelo programa; salvamento adiado | A autoria a partir de um diretório vazio precisa de uma identidade de consulta que não seja um id de store | Inserção no store para salvar, nós com layout opcional |
| 3. Agrupamento | **Implementado** em programas autônomos; o perfil de edição preserva agrupamentos | Agrupamentos existentes devem continuar expressáveis; o agrupamento alvo é relacional | Criação/remoção de seção; gramática alvo |
| 5. Proveniência de entrada SQL | Limpar `sqlSourceText` quando o grafo muda | Mantém "As entered" honesto | Diferencial de apply, UI do editor |
| 11. Superfície do esquema público | Somente saídas de relatório para uma folha explícita | Um chamador precisa saber o que é público | `describe`, `node-result`, export |
| 12. Opt-in do modo de projeção | Sinalizador de modo por consulta na próxima revisão do store | Documentos legados devem manter o comportamento; optar por entrar deve ser deliberado | Revisão/migração do store, editor de saída GUI/serve, apply |
| 13. Vinculação de origem | **Implementado:** arquivo de vinculações com campos não secretos mais modos de credencial separados | Os nomes devem ser vinculados fora do texto e as credenciais devem ficar de fora | `run` da CLI, verificação de origem |
| 14. Execução sem documento | **Implementado:** executar sobre os drivers, materializar nós, retornar esquema e linhas | O alvo não pode depender de um `.mad` nem de um layout | Executor da engine, contrato de resultado, T01 |
| 15. Salvamento em `.mad` | Salvar a definição autônoma em um documento sem layout | Um `.mad` pode receber a definição; o layout continua opcional | Gravação no store/alocação de id, relatório com layout opcional |

1. **Projeção de folha (implementada para programas autônomos).** Um programa autônomo, e não o
   layout, determina suas saídas: cada consulta tem saídas explícitas e ordenadas. O perfil de
   edição mantém o SELECT orientado pelo layout e `SELECT *` e permanece proposto. Escolhas de
   edição em aberto: reutilizar `outputKey`/`outputIndex`, introduzir uma entidade de projeção ou
   usar um modo por consulta; resolução público/privado; chaves de junção ocultas; migração de
   documentos legados. **Direção recomendada:** saídas ordenadas explícitas, com chaves únicas e
   uma ordem de índice total e sem duplicatas (§2.2.5) também para o perfil de edição.
2. **Criação e alocação de ids.** O perfil de edição proposto proíbe novas consultas e novas
   origens. Adicionar um nó exige um id de consulta, um layout padrão e possivelmente uma origem.
   **Recomendação:** um perfil de criação separado que adiciona somente consultas; as origens
   continuam sendo uma operação da CLI/`serve` porque exigem uma conexão ativa e importação de
   esquema.
3. **Agrupamento e grupos de apresentação.** O perfil autônomo implementa `GROUP BY` e `ORDER BY`.
   O perfil de edição preserva linhas `RptqQueryGroup`; um perfil de edição posterior pode mapear
   `GROUP BY`/`ORDER BY` para elas e criar seções de agrupamento como o compilador de entrada SQL
   faz. **Recomendação:** adicioná-lo depois que o caminho de apply puder criar e remover seções
   sem orfanar elementos.
4. **Tipos de junção.** O core 1 suporta `INNER`, `LEFT`, `RIGHT`, `FULL`. `NATURAL`, `CROSS` e
   `EQUI` existem no store mas não na forma de um par do gerador. **Recomendação:** deixá-los de
   fora; um documento contendo um é `E_UNREPRESENTABLE` em vez de aproximado.
5. **Proveniência de entrada SQL.** Limpar `sqlSourceText` quando o grafo de sua consulta muda,
   deixá-lo e marcá-lo como obsoleto, ou recusar a edição. **Recomendação:** limpar na mudança,
   preservar em um no-op e informá-lo no resultado do apply. A alternativa deixa a aba "As entered"
   da UI afirmando uma instrução que não compila mais para o grafo.
6. **Tipagem de literais, NULL e collation.** O store mantém valores de predicado como strings e o
   driver os cita. O core 1 não tem `NULL`, `IS NULL` nem substituição de collation.
   **Recomendação:** manter essa fronteira e fixar vetores de tipo/coerção por driver antes de
   afirmar paridade de dados entre drivers.
7. **Qualificação de esquema e catálogo.** O esquema capturado tem nomes de tabela e campo, não uma
   hierarquia de catálogo/esquema. O core 1 trata um nome com pontos como um único nome entre
   aspas. Um driver que precisa de `schema.table` ou `catalog.schema.table` deve capturar o nome
   qualificado como o nome da tabela ou esperar por um perfil de nomes qualificados.
   **Recomendação:** capturar a grafia qualificada; não inventar uma segunda gramática de nomes.
8. **Intercâmbio de layout.** Layout não está no MADQL. A §7 da especificação da CLI propõe um
   documento de layout declarativo. **Recomendação:** manter as especificações de consulta e
   layout separadas; uma ida e volta de layout ainda deve proteger a consulta, e vice-versa.
9. **Igualdade entre drivers.** Uma junção de composição compara valores SQLite materializados; uma
   comparação de folha segue seu driver. O core 1 falha com `E_TYPE` quando uma igualdade não pode
   ser representada fielmente. **Recomendação:** manter a falha; não coagir silenciosamente.
10. **Nomeação de linguagem e documento.** `MADQL 1` é a versão do programa; o formato do documento
    e a revisão do store são independentes. Uma versão futura da linguagem deve ser recusada por um
    analisador `1` com `E_VERSION` e anunciada por `madqlVersions`
    ([`cli-spec.md`](cli-spec.html) §2). Não reutilize os números de versão da engine ou do formato
    para a linguagem.
11. **A superfície do esquema público.** Para uma consulta de projeção explícita, `describe
    --query` e `node-result --query` devem informar somente as saídas; campos privados permanecem
    visíveis por `layout-model` e pelo relatório renderizado. A alternativa é informar toda coluna
    materializada com um marcador `public`/`private`. **Recomendação:** somente saídas para a
    leitura padrão, com um diagnóstico opcional `includePrivate` se necessário. **Por que
    importa:** o ponto do perfil alvo é um esquema público estável; um chamador que vê colunas
    privadas não consegue dizer o que é contratual. **Depende de:** mudanças em `describe`,
    `node-result` e `export` de nó; corpus C06/C07.
12. **Opt-in do modo de projeção no perfil de edição.** Como uma folha legada se torna explícita?
    (a) A presença de qualquer
    `outputKey` na folha; (b) um sinalizador `projectionMode` por consulta na próxima revisão do
    store; (c) um modo no nível do documento. **Recomendação:** (b) um sinalizador por consulta,
    com documentos legados migrando para orientado pelo layout e uma ação deliberada do autor para
    optar por entrar. (a) é tentador, mas um `outputKey` perdido ou misturado torna "explícito"
    ambíguo, e não há editor de saída de folha na GUI hoje. **Por que importa:** documentos
    existentes devem manter seu comportamento; um autor deve poder escolher o esquema estável sem
    um dia de mudança. **Depende de:** revisão e migração do store, um editor de saída de folha
    GUI/`serve`, e o caminho de apply do MADQL.
13. **Vinculação de origem e autorização (implementada).** Um programa nomeia suas origens; o
    chamador vincula cada nome a uma origem configurada e fornece credenciais. A Etapa 1 implementa
    um arquivo de vinculações com campos de endpoint não secretos (`--bindings`) ou as origens de
    um documento (`--against`), mais modos de credencial separados: `--store user`, um mapa de
    serviços ou entrada de uso único. Nenhum segredo está no programa nem nas vinculações. **Por
    que importa:** a linguagem não pode executar sem uma história de vinculação e autorização, e
    um documento não deve ser obrigatório. **Depende de:** `run` da CLI, verificação de origem, o
    contrato de credenciais.
14. **Execução sem documento e o contrato de resultado (implementada).** O executor executa um
    programa sobre os drivers, materializa consultas intermediárias em um banco de dados SQLite
    local isolado e retorna a raiz como colunas ordenadas, linhas tipadas e uma contagem de linhas
    (`MADQueryResult`). O fluxo continua uma otimização. **Por que importa:** a linguagem é uma
    linguagem de consulta, não um relatório, e seu resultado é o contrato do chamador. **Depende
    de:** o executor sem documento, o compilador de consulta, o envelope de resultado da CLI,
    T01/T02.
15. **Salvar um programa autônomo em um `.mad` (futuro).** Um `.mad` pode receber a definição
    salva. Candidatos: um novo `mad madql save` que grava um documento com o grafo do programa e
    as vinculações de origem e nenhum layout; ou uma extensão de `apply` que cria um novo
    documento. **Direção recomendada:** `save` depois que o perfil de edição existir; o nó salvo é
    visualizável como linhas e pode receber um layout depois. **Por que importa:** é a ponte de
    uma consulta autônoma para um relatório sem tornar um documento obrigatório. **Depende de:**
    gravação no store e alocação de id, nós com layout opcional, o perfil de edição, `save` da
    CLI.

---

## 9. Resumo de entrega

- **Quais dados esta consulta expõe?** No perfil autônomo implementado, as saídas ordenadas
  explícitas do programa; o chamador recebe aquelas colunas, linhas tipadas e uma contagem de
  linhas, sem documento nem layout envolvidos. No perfil de edição proposto, as colunas efetivas
  seriam o resultado ativo-mais-requerido da folha, que depende do layout, dos links, dos
  agrupamentos e dos requisitos do pai; `node-result` (ou um export de nó) é a leitura autoritativa,
  não `describe` ou o texto do programa.
- **O que sobrevive a uma edição e reaplicação?** No perfil autônomo, uma execução não deixa estado
  de documento a preservar; o texto do programa é a definição, e salvá-lo em um `.mad` é um recurso
  futuro. No perfil de edição proposto, sobrevivem ids de consulta, tabelas e campos sobreviventes,
  chaves e ordem de saída, layouts e suas vinculações de campo, agrupamentos, origens, endpoints,
  credenciais, papel e metadados do documento. Uma saída removida ou renomeada que um consumidor
  downstream ou um layout no mesmo nó usa é `E_BINDING`; um campo/tabela removido que qualquer
  referência retida usa também é `E_BINDING`. Predicados e links são substituídos por consulta
  editada; `sqlSourceText` é limpo em uma consulta alterada e preservado em um no-op.
- **O que mais o MAD precisaria antes de criar a partir de um diretório vazio?** O perfil autônomo
  implementa a projeção independente de layout, a vinculação de origem e autorização, um executor
  sem documento e o contrato de resultado. Salvar o programa em um `.mad` adicionalmente precisa de
  gravação no store, alocação de id e nós com layout opcional. O perfil de edição de documento
  existente permanece proposto e não depende dessas peças autônomas.

---

## 10. Referências

- [`docs/developers/sql-entry.md`](sql-entry.html) — o analisador, resolvedor, compilador,
  subconjunto suportado e aplicação atômica que este rascunho reutiliza e estende.
- [`docs/developers/data-object.md`](data-object.html) — o contrato de definição, esquema e
  conjunto de resultados; a §3 registra os fatos de campo ativo e consulta única.
- [Relatórios de Composição](../composition.html) — cada nó é um relatório; a raiz é o
  nó padrão. O layout com escopo de consulta e o contrato de describe, node-result e export
  estão no registro interno `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`docs/developers/data-sources.md`](data-sources.html) — identidade de origem,
  normalização de endpoint e a vinculação de credenciais autônoma que a especificação da CLI adota.
- [`cli-spec.md`](cli-spec.html) — os contratos de comando, processo, saída, credenciais, layout,
  e plataforma.
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586` — as entidades do grafo de consulta;
  `MAD/Source/MADQueryFull.m:245-480` — os compiladores de folha e de composição;
  `MAD/Source/MADQueryActiveQueryFields.m:37-97` — a regra de campo ativo;
  `MAD/Source/MADOperationRefresh.m:384-451` — os campos requeridos que um pai impõe a uma folha.
- `MAD/MADTests/MADQuerySelectExpressionTests.m` — os casos de campo ativo de elemento/link/agrupamento;
  `MAD/MADTests/MADQueryFullTests.m` — ordem de alias gerada e o contrato de consulta ativa vazia;
  `MAD/MADTests/RptqStoreContextTests.m` — chaves de saída e revinculação aninhada;
  `MAD/MADTests/MADReportExporterTests.m` — projeções de nó e projeções estreitas.
