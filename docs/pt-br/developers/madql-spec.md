---
layout: default
title: "MADQL 1 (implementação experimental)"
description: "Os perfis experimentais de MADQL 1 autônomo e de edição de documentos existentes: gramática, semântica, limites de representabilidade, texto canônico e comportamento de save/emit/apply."
lang: pt-BR
---

# MADQL 1 (implementação experimental)

**Nota de implementação da Stage 3A.** Os comandos autônomos `mad run`, `mad check`, `mad plan` e os aliases `madql` agora aceitam a gramática candidate-2 definida nesta página, incluindo relações SELECT aninhadas, aliases com escopo e composição local entre fontes vinculadas independentemente. O texto experimental `MADQL 1;` descrito nas seções abaixo não é mais aceito por esses comandos autônomos; ele continua aceito temporariamente apenas pelos comandos de edição de documentos existentes `madql save|emit|apply` e `check --for-save` enquanto o armazenamento portátil não tem uma representação relacional exata. A vinculação de parâmetros em tempo de execução com tipos está implementada para programas autônomos (veja a nota da Stage 3B abaixo). Nesta versão, colunas declaradas `NUMERIC`/`DECIMAL` no SQLite ainda usam o mapeamento numérico legado do SQLite (REAL/double), de modo que um predicado local à fonte comparado ao valor armazenado pelo driver e um predicado envolvido/local comparado ao valor materializado normalizado podem diferir para valores além da precisão dupla; a decisão de migração está registrada nos achados financeiros da Stage 3B.

**Nota de implementação da Stage 3B — parâmetros tipados e orçamentos.** Um programa autônomo pode declarar `PARAMETER name TYPE [NULL];` para `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`, `TIME`, `TIMESTAMP` e `TIMESTAMPTZ` e referenciá-lo como `:name`. Vincule valores com `--param NAME=JSON` repetível ou um objeto JSON em `--params FILE`: inteiros são JSON inteiros sem perda, decimais são strings JSON invariantes na escala declarada, booleanos são JSON booleanos, valores temporais e texto são strings JSON, e `NULL` explícito exige uma declaração `NULL`. Valores ausentes, desconhecidos, duplicados, incompatíveis, fora do intervalo e não representáveis são rejeitados antes de abrir qualquer conexão de fonte ou área de trabalho local. Passos SQLite locais vinculam valores como placeholders; o pushdown à fonte os renderiza pela cotação de literais verificada do driver (nunca como identificadores ou sintaxe SQL), e diagnósticos, planos e SQL de trace de execução omitem os valores. `--max-rows` e `--max-bytes` se aplicam por consulta de fonte, nó intermediário e resultado final (não como somas entre folhas independentes); `--max-temp-bytes` limita o banco de trabalho SQLite privado.

**Implementação experimental no master atual.** Este documento descreve a sintaxe do MADQL 1
atualmente implementada em dois perfis: o **perfil autônomo** (§0), executado por `mad run`,
`mad check`, `mad plan`, os aliases `madql run|check|plan`, `mad sources list|show|test|schema`
e `mad demo`; e o **perfil de edição de documentos existentes** (§1–§6), implementado por
`check --for-save`, `madql save`, `madql emit` e `madql apply`. Ambos os perfis são
experimentais. A linguagem futura será chamada MADQL e não precisa aceitar o texto de consulta
experimental descrito aqui; este arquivo não promete compatibilidade retroativa com esse texto.

**Última versão estável pública.** A versão marcada `v0.8.0` (MAD Designer 0.8.0, motor 9.1
r5164) não contém MADQL nem a CLI de autoria: sua ferramenta `mad` apenas inspeciona, imprime
SQL, atualiza, exporta e grava documentos `.mad` existentes. A implementação descrita aqui
está presente no master atual após `v0.8.0` e não foi distribuída em uma versão estável marcada.

Os arquivos companheiros [`cli.md`](cli.html) e [`cli-spec.md`](cli-spec.html) cuidam dos
comandos, do contrato de processo, das credenciais, dos envelopes de saída e dos adaptadores de
plataforma; este arquivo cuida do programa, de sua gramática, de sua semântica estática, de seu
texto canônico, de seu mapeamento para o grafo de consulta do documento e das regras de
representabilidade e preservação do perfil de edição. `MUST` e `MUST NOT` descrevem o
comportamento exigido dos perfis implementados; §8 registra apenas a direção de design futura
e não é uma lista de lacunas atuais.

---

## 0. O perfil autônomo implementado

MADQL é uma linguagem de consulta relacional autônoma sobre origens de dados nomeadas e
configuradas. Dadas as vinculações de origem e a autorização, um autor pode referenciar
relações acessíveis, definir junções e consultas intermediárias e executar o programa para
obter um resultado tabular. Um documento `.mad`, um grafo de relatório preexistente e um
layout de relatório são todos opcionais: nenhum é necessário para escrever ou executar um
programa autônomo.

O programa nomeia suas origens; o chamador vincula cada nome a uma origem de dados configurada
e fornece a autorização. Credenciais nunca aparecem no programa. As saídas explícitas do
programa, não um layout de relatório, determinam as colunas do resultado. Um `.mad` pode
fornecer opcionalmente vinculações de origem por meio de `mad run --against DOC`; ele não é
necessário para executar.

### 0.1 Exemplo trabalhado: duas origens, sem relatório

O programa a seguir é o que `mad demo` grava, e os testes de processo da Etapa 1 o executam.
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

Cada folha tem uma lista de saída explícita; a consulta de composição lê as chaves de saída
das folhas. O chamador vincula os nomes:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

e cria e executa a demonstração offline:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Com linhas de Invoice `(1, 40)`, `(2, 60)` e linhas de Payment `(1, 10)`, `(1, 15)`, as
colunas ordenadas são `invoice_id`, `total`, `amount` e as linhas são
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

A CLI cuida do envelope do resultado e do contrato de comandos
([`cli-spec.md`](cli-spec.html)). A linguagem fixa o contrato: nomes de origem são vinculados
fora do texto, credenciais ficam fora do texto e as saídas do programa determinam as colunas.
`mad run` aceita um caminho ou `-` para o programa, `--bindings FILE` ou `--against DOC`
(mutuamente exclusivos; sem nenhum, procura `sources.json` ao lado do programa) e modos de
credencial separados. Os formatos de saída são `table`, `text`, `csv`, `json` e `ndjson`;
`--json` grava o envelope do comando. `--param NAME=JSON` (repetível) e `--params FILE` vinculam parâmetros declarados em tempo de execução, validados antes de qualquer conexão; `--offset` exige um `ORDER BY` explícito na consulta raiz e, de outro modo,
falha com `E_UNSUPPORTED`. `mad run` não lê nem grava o cache de resultados do documento.

### 0.1.1 A gramática implementada

MADQL 1 usa uma gramática para ambos os perfis. Um construto fora dela é um diagnóstico, não
uma aproximação silenciosa.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", name, ";" ;
version    = "1" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = (field | aggregate), ["AS", name] ;
aggregate  = "COUNT", "(", ("*" | field), ")"
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

Regras:

- UTF-8, sem BOM. Espaço, tabulação, CR, LF e um comentário de linha de `--` até o fim da
  linha separam tokens. Um BOM ou UTF-8 inválido é `E_SYNTAX`.
- Palavras-chave são ASCII, insensíveis a maiúsculas e reservadas: `MADQL`, `SOURCE`,
  `QUERY`, `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`,
  `WHERE`, `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`,
  `MAX`, `AVG`. Uma palavra reservada usada como nome é colocada entre aspas duplas.
- `bare` corresponde a `[A-Za-z_][A-Za-z_0-9]*`. Um nome entre aspas duplas duplica uma aspa
  incorporada e denota a sequência escalar decodificada exata; não pode ser vazio nem conter
  NUL, CR ou LF. A comparação diferencia maiúsculas e minúsculas.
- Um `string` fica entre aspas simples e duplica uma aspa incorporada; não pode conter NUL.
  Um `number` é um `-` opcional e dígitos ASCII, sem expoente e sem zero inicial salvo quando o
  valor é exatamente `0`. Um zero inicial é `E_SYNTAX`.
- `MADQL` deve ser seguido da versão `1` e de `;`. Outra versão ou um número de versão ausente
  é `E_VERSION`.
- `SELECT *` é rejeitado com `E_UNSUPPORTED`; toda saída deve nomear um campo (ou agregado) e
  tem uma chave explícita ou assume o nome do campo.
- Uma consulta com `ON` é uma folha: suas entradas são tabelas físicas dessa origem, e `field`
  nomeia um alias de tabela e um campo de esquema. Uma consulta sem `ON` é de composição: suas
  entradas são símbolos de consulta, e `field` nomeia uma chave de saída filha.
- Entradas aceitam um alias `AS` opcional. Uma folha pode unir várias tabelas de sua origem;
  uma consulta de composição une saídas materializadas de filhos. Cada junção tem exatamente
  uma igualdade, avaliada da esquerda para a direita.
- Predicados são combinados com AND e comparam um campo com um campo, string ou número.
- Uma consulta que mistura saídas agregadas e não agregadas deve agrupar cada saída não
  agregada; `GROUP BY` sem agregado é um erro. `ORDER BY` nomeia um campo em escopo; em uma
  consulta agregada ele deve ser agrupado ou ser uma saída.
- `ROOT` nomeia a consulta retornada. Toda consulta declarada é verificada, incluindo nós fora
  do fechamento da raiz.
- `SELECT *`, expressões arbitrárias, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`, `LIMIT`,
  parâmetros e subconsultas não estão na gramática.

`COUNT(*)` conta linhas; `COUNT(field)` conta entradas não NULL; `SUM` e `AVG` retornam
decimais exatos, `MIN` e `MAX` preservam o tipo do operando, e `COUNT` retorna um inteiro.
Agregados ignoram entradas NULL e um grupo totalmente NULL retorna NULL. `AVG` arredonda para
seis casas decimais. Agregação e agrupamento são avaliados localmente com aritmética decimal
exata após as entradas serem materializadas: uma entrada com mais de 38 dígitos significativos,
um valor não numérico em um agregado numérico, um resultado não representável ou overflow, um
valor não finito ou um valor que não cabe em seu tipo de saída falha com `E_UNREPRESENTABLE`.
A escala decimal declarada de uma coluna SQLite faz parte de seu valor (`NUMERIC(12,2)` retorna
`"40.00"`). A ordenação decimal usa comparação numérica, então `10` ordena depois de `9`.

**Semântica de comparação local.** Uma junção ou predicado de composição compara valores SQLite
materializados. A igualdade de texto é igualdade exata de pontos de código Unicode (SQLite
`BINARY`), independente das colações da origem. Ambos os operandos devem ser inteiro/booleano
ou ambos devem ser texto/data/hora/timestamp; um operando decimal exato, ponto flutuante ou
binário é `E_TYPE` porque SQLite não consegue compará-lo sem perda, e tipos incompatíveis
também são `E_TYPE`. Uma junção ou predicado de folha segue a comparação do driver da origem.
MySQL não tem `FULL JOIN`; a execução o rejeita com `E_UNSUPPORTED`. O verificador avisa que
uma chave de junção não tem unicidade comprovada e que leituras de várias origens são
independentes, não uma transação.

Os diagnósticos da linguagem usam `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT` e
`E_CANCELLED`. Um diagnóstico de sintaxe ou semântica carrega um `span` de bytes UTF-8 com
base zero e fim exclusivo, quando conhecido. As superfícies de autoria da CLI acrescentam
`E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT` e `E_INTERNAL`. Os códigos de saída
pertencem a [`cli-spec.md`](cli-spec.html); neste arquivo, falhas de validação ou perfil saem
com 6, conflitos de destino ou `--if-match` com 7, erros de uso com 1 e uma falha interna de
autoanálise do emit com 9.

### 0.2 Projeção independente de layout (autônomo)

O perfil autônomo implementa projeção independente de layout: a lista explícita de saídas de
uma consulta, não um layout de relatório, determina o que ela expõe. Uma folha expõe exatamente
seus campos listados, sob suas chaves de saída, em ordem; uma consulta de composição expõe suas
saídas ordenadas. Campos necessários apenas para junções, filtros ou agrupamento são lidos
internamente, mas não fazem parte do resultado público. `SELECT *` não é aceito;
`check`/`run` verificam gramática, símbolos, referências, saídas e vinculações (campos/tipos
físicos apenas com `--live` ou um snapshot).

O perfil de edição de documentos existentes não deriva o texto do programa de uma folha a
partir do layout. Ele exige que cada campo de esquema capturado seja listado explicitamente e
armazena todos eles como campos de consulta da folha no documento; as colunas de execução do
documento continuam sendo os campos ativos mais exigidos descritos em §2.2. O design de longo
prazo para armazenar saídas explícitas de folha continua aberto (§2.2.5, §8).

### 0.3 Situação e histórico

A primeira proposta supunha que uma folha tinha uma lista `SELECT` armazenada. O store
distribuído não tem: o `SELECT` gerado de uma folha é orientado por campos ativos. O perfil
autônomo resolveu o problema do esquema de resultados para programas; o perfil de edição exige
que um programa de folha nomeie todos os campos armazenados e mantém a execução por campos
ativos do documento. A Etapa 2 adicionou `madql save`, `madql emit`, `madql apply` e
`check --for-save` sobre o mesmo analisador de programas e grafo de consulta.

| Capacidade | Master atual | Observações |
| --- | --- | --- |
| Analisar/verificar/executar autônomo | **Implementado** | `run`/`check`/`plan`, aliases `madql`, `demo` |
| Vinculação e autorização de origem autônomas | **Implementado** | arquivo de vinculações ou `--against`; modos de credencial separados |
| Saídas ordenadas explícitas autônomas | **Implementado** | esquema de resultado vem do programa, não de um layout |
| `GROUP BY`, agregados, `ORDER BY` autônomos | **Implementado** | decimais exatos; materialização local |
| Salvamento de documento existente | **Implementado** | `madql save` cria documento com layout de tabela gerado |
| Emit de documento existente | **Implementado, com limites** | texto canônico; recusas em §6.4; emit de predicado chega a `E_INTERNAL` (§6.1) |
| Apply de documento existente | **Implementado, com limites** | substitui predicados e uma ordenação; mudanças estruturais `E_UNSUPPORTED` (§6.2) |
| Versão estável pública `v0.8.0` | **Não incluído** | sem comandos MADQL ou de autoria na versão marcada |
| Linguagem MADQL futura | **Somente design** | nome mantido; sintaxe experimental não promete compatibilidade (§8) |

O objetivo de longo prazo não mudou: definir uma consulta de várias origens que possa ser
entendida e usada sem um layout de relatório. O perfil autônomo a entrega hoje; o perfil de
edição edita um documento existente sem expressar seu layout.

---

## 1. O que o MADQL é, e o que ele não é

MADQL tem dois perfis operacionais, ambos implementados no master atual e ambos experimentais.
O **perfil autônomo** (§0) define suas próprias consultas; o chamador vincula nomes de origem a
origens de dados configuradas, e saídas explícitas determinam o resultado; nenhum `.mad`, grafo
de relatório ou layout é necessário. O **perfil de edição de documentos existentes** (§1.1,
§2–§6) é uma projeção textual do grafo de consulta que um `.mad` já armazena: salva um novo
documento a partir de um programa, emite o grafo de um documento existente como texto canônico
e aplica uma edição a um documento existente que substitui predicados e uma ordenação,
preservando o layout, os grupos, as linhas de origem, os endpoints, as credenciais e os
metadados. Os comandos de edição atuais são `madql save`, `madql emit`, `madql apply` e
`check --for-save`.

| Assunto | Responsável |
| --- | --- |
| Gramática alvo, referências de origem, projeção, semântica estática, texto canônico, forma do resultado | este arquivo |
| Execução autônoma, vinculações de origem, autorização, credenciais, envelopes de saída, intercâmbio de layout | [`cli.md`](cli.html) e [`cli-spec.md`](cli-spec.html) |
| Mapeamento do grafo de consulta e regras de preservação do perfil de documentos existentes | este arquivo |
| Tradução de um `SELECT` colado em uma consulta | [`sql-entry.md`](sql-entry.html) |
| Formato de documento e store, identidade de linha de consulta, linhas de layout | [a especificação do formato `.mad`](../README.html) e `MAD/Source/rptq/store/MADStoreSchema.m` |

Três regras valem em ambos os perfis:

1. **Nenhum segredo ou endpoint está no programa.** No perfil autônomo o chamador vincula um
   nome lógico de origem a uma origem configurada e fornece a autorização. No perfil de edição,
   uma declaração de origem nomeia uma origem já armazenada no documento (para `apply`) ou
   fornecida pelo arquivo de vinculações (para `save`); o documento registra endpoints, nunca
   credenciais. O programa nunca carrega host, porta, banco de dados, nome de usuário, senha ou
   string de conexão.
2. **Nenhum layout está no programa.** O perfil autônomo não tem nenhum. O perfil de edição
   preserva o layout do documento e não o expressa; `save` gera um layout de tabela; o
   intercâmbio de layout é uma superfície de CLI separada.
3. **As saídas são assunto do programa.** O perfil autônomo exige saídas explícitas, e elas
   determinam as colunas. O perfil de edição também exige saídas explícitas: uma folha lista
   todos os campos do esquema capturado, e uma consulta de composição lista suas chaves de saída
   em ordem. Uma linguagem futura pode mudar como a projeção pública de uma folha é armazenada;
   isso é uma decisão de design (§8), não um recurso atual de edição.

O perfil de edição preserva ainda identidade de consulta, layout, grupos, origens e metadados,
e usa nomes de origem e consulta derivados do documento em vez de ids de store no programa.
`save` cria um documento novo; `apply` grava um arquivo novo e nunca edita sua entrada no lugar.

### 1.1 Dois perfis

| Capacidade | Perfil autônomo | Perfil de edição de documentos existentes |
| --- | --- | --- |
| Documento base | Opcional; nenhum exigido | Exigido para `emit`/`apply`; `save` cria um |
| Vinculação de origem | Chamador vincula nomes lógicos a origens configuradas | Símbolos de origem do programa devem corresponder a nomes de origem do documento (`apply`) ou vinculações/snapshots (`save`) |
| Autorização | Chamador fornece credenciais fora do texto | Chamador fornece credenciais apenas para captura ao vivo; `emit`/`apply` são offline e não armazenam segredos |
| Identificadores | Sem ids de store; símbolos são nomes locais do programa | Sem ids de store no texto; `apply` corresponde a nomes de consulta armazenados (ou uma folha sem nome); emit deriva símbolos |
| Projeção de folha | Saídas ordenadas explícitas; chaves de `AS` ou nome do campo | Lista explícita de cada campo do esquema capturado; chaves por padrão nomes de campo |
| Saídas de composição | Saídas ordenadas explícitas | Saídas explícitas `field AS key` na ordem escrita |
| Grupos e agregação | `GROUP BY`, agregados, `ORDER BY` | Recusados no programa (`E_UNREPRESENTABLE`); grupos de layout do documento preservados |
| Layout | Nenhum exigido | Preservado por `apply`; emitido/ignorado por `madql emit`; gerado por `save` |
| Esquema de resultado | Definido pelo programa | Campos ativos de execução do documento; `result`/`node-result` são autoritativos |
| Esquema público | Somente saídas; campos privados não endereçáveis | Todo o resultado ativo-mais-exigido do documento; design de esquema público é futuro (§2.2.5) |
| Chaves de junção | Saídas, ou design futuro de chave oculta | Qualquer campo de esquema capturado que um pai exija; junções de composição usam saídas filhas |
| Persistência | Texto; `madql save` pode gravar um `.mad` | `emit` lê; `apply` grava um novo `.mad` preservando a base |

O compilador existente de entrada SQL não é usado por `madql save`/`emit`/`apply`: a entrada
SQL substitui uma consulta por excluir e recriar e pode deixar referências de layout órfãs. O
perfil de edição usa as fábricas do grafo de consulta, preserva a identidade de campo existente
e recusa uma mudança estrutural (`E_UNSUPPORTED`) em vez de recriar uma consulta.

---

## 2. O que o perfil de documentos existentes consegue representar

Esta seção registra o comportamento do store de documentos e do compilador que o perfil de
edição preserva. O perfil autônomo compartilha as primitivas do motor, mas não usa este modelo
de documento; nada aqui restringe a linguagem autônoma.

### 2.1 O grafo de consulta

Um documento armazena um grafo de linhas `RptqQuery`. Cada consulta possui:

- zero ou mais linhas `RptqQueryTable`, cada uma com um alias e uma
  `RptqDatabaseSchemaTable` (uma tabela física na `inDatabase` daquela consulta) ou uma
  `upstreamQuery` (outro nó de relatório);
- um `RptqQueryField` por campo de esquema de cada tabela incluída;
- zero ou mais `RptqQueryLinks` (uma condição de junção cada: campo esquerdo, campo direito e
  um `MADLinkType`);
- zero ou mais linhas `RptqQueryPredicate` (lado esquerdo, operador de comparação e lado
  direito que é um campo ou uma string de valor armazenada; predicados são combinados com AND);
- zero ou mais linhas `RptqQueryGroup` (campo, direção de ordenação, peso e as seções de
  cabeçalho/rodapé de grupo do relatório);
- um `sqlSourceText` (procedência do último texto de entrada SQL aplicado), `override` e
  `overrideText`, e um slot `cachedText`.

As entidades e colunas são declaradas em `MAD/Source/rptq/store/MADStoreSchema.m`. Os tipos de
junção estão em `MAD/Source/MADQueryLinkType.h`; os operadores de predicado em
`MAD/Source/MADPredicateOperator.h`.

Uma **consulta de origem** (uma folha) tem uma `inDatabase`, zero ou mais tabelas físicas e (no
perfil de edição) exatamente uma tabela. Uma **consulta de composição** tem tabelas de consulta
cujo `upstreamQuery` aponta para outras consultas, zero ou mais links e campos de saída. Uma
consulta com origem e entrada upstream ao mesmo tempo, ou sem nenhum dos dois, não é criada por
`madql save` e está fora do perfil de edição; `emit` recusa uma folha sem tabela, com mais de
uma tabela ou com links, e uma consulta de composição sem entrada, sem saída ou com árvore de
junção não redutível (§6.1). O grafo deve ser acíclico. Um relatório padrão de consulta única
não tem `RptqDocument.rootQuery`; sua consulta de folha padrão é a raiz do relatório. Uma
composição tem uma consulta raiz armazenada.

### 2.2 Saídas de folha, campos ativos e projeções armazenadas

Uma consulta de folha não tem lista `SELECT` armazenada. Seu `SELECT` gerado é o conjunto de
campos exigidos pelos elementos de dados, elementos de agregado, elementos de código de barras,
links, grupos e consumidores downstream do relatório — `MADQueryActiveQueryFields` — e os nomes
de coluna são aliases gerados `"<queryAlias>"."<schemaField>"` ordenados pelo alias
(`MADQuerySelectExpressionActiveFields`). A forma de todos os campos é uma prévia do designer;
o refresh usa o conjunto ativo. As colunas `outputKey`/`outputIndex` existem em cada linha de
campo, mas o compilador de folha as ignora; não há lista de saídas de folha que ele respeite.

Uma consulta de composição tem lista de saídas: seu `SELECT` é
`orderedOutputFieldsWithError:`, os campos com `outputKey` não vazio ordenados por
`outputIndex`, cada um emitido sob essa chave (`MAD/Source/MADQueryFull.m`).

Portanto, uma folha sem campos ativos (sem layout, link, grupo ou exigência de pai) compila um
SELECT vazio e o refresh falha com o código 5774 ("Empty query while using only active fields");
ela não retorna todas as colunas do esquema. Um predicado de folha não adiciona por si só uma
coluna de resultado; um predicado de composição exige que o filho projete seu operando, então a
varredura de refresh o adiciona aos campos exigidos.

#### 2.2.1 Projeção de folha em MADQL 1

MADQL 1 não aceita `SELECT *`: o analisador o rejeita com `E_UNSUPPORTED`. O perfil de edição
exige que um programa de folha liste cada campo do esquema capturado exatamente uma vez, em
qualquer ordem; `save` armazena um `RptqQueryField` por campo de esquema e `emit` os escreve em
ordem canônica de nome de campo. As colunas de execução do documento salvo continuam sendo os
campos ativos mais exigidos de §2.2, não a ordem escrita do programa: o layout de tabela gerado
vincula os campos de saída da esquerda para a direita na ordem de saída do programa, e o refresh
seleciona os campos exigidos pelo layout, links, grupos e pais.

Grafias que enganam um leitor de SQL:

| Grafia | O que é | Por que engana |
| --- | --- | --- |
| `SELECT *` | Rejeitado com `E_UNSUPPORTED` | Leitores de SQL esperam todas as colunas; MADQL exige saídas explícitas |
| `FROM q21` | Entrada de consulta upstream, não uma tabela | Parece um nome de tabela |
| `field AS key` | Vinculação de chave de saída (composição; aliases de folha não são preservados) | Parece um alias de expressão SQL |
| `WHERE n = 1` | String de valor armazenada, emitida sem aspas quando parece numérica | Leitores de SQL esperam tipagem numérica |
| `JOIN ... ON a = b` | Uma igualdade em uma aresta do grafo | Leitores de SQL esperam predicados de junção arbitrários |
| Sem `GROUP BY` | Grupos são estado de layout, não texto de consulta | Leitores de SQL esperam agrupamento na instrução |

#### 2.2.2 Uma folha com layout, grupo e exigência de pai

Tome uma tabela `Customer` com `CustomerID`, `CompanyName`, `City`, `Phone` e `Country`. O
layout da folha exibe `CompanyName` em Report Detail; a consulta agrupa por `City`; um pai de
composição une por `CustomerID`.

O motor seleciona `CompanyName` porque o rótulo de dados o referencia, `City` porque o grupo o
referencia e `CustomerID` porque o campo de junção do pai é um campo exigido. `Phone` e
`Country` não estão ativos e nenhum consumidor os exige. O SQL da folha são os aliases gerados
`"Customer0"."City"`, `"Customer0"."CompanyName"` e `"Customer0"."CustomerID"`, ordenados pelo
alias completo. O resultado expõe essas três colunas com essas chaves.

Adicione um rótulo de dados para `Phone`: ele entra no conjunto ativo e no resultado, anexado
depois de `CustomerID` neste exemplo de tabela única. Remova o rótulo de `CompanyName`:
`CompanyName` sai só se nenhum elemento, link, grupo ou pai o exigir. Remova o grupo `City`:
`City` sai a menos que algo mais o referencie. Remova `CustomerID` da junção do pai: a folha
pode parar de selecioná-lo, e a referência do pai deve ir com ele. Sem layout algum, o grupo
ainda torna `City` ativo e a exigência do pai ainda torna `CustomerID` ativo; sem layout, grupo,
link ou exigência de pai, o conjunto ativo é vazio e o refresh falha com o código 5774.

#### 2.2.3 Os modos de seleção de campos

| Modo | O que é selecionado | Onde é usado | Endereçável por um consumidor |
| --- | --- | --- | --- |
| Ativo mais exigido (refresh) | Elementos, links, grupos e campos exigidos downstream | `MADQueryFull` com `onlyActiveFields:YES`; refresh | Cada coluna selecionada no resultado da folha |
| Todos os campos | Cada campo de cada tabela de consulta | Prévia do designer; fallback de `query` no `serve`; `SQLOnlyActiveFields:NO` | Não; não é o resultado do refresh |
| Saídas ordenadas explícitas (autônomo) | Saídas públicas; campos privados ficam internos | Executor autônomo | Somente as saídas |

#### 2.2.4 Encontrando o esquema efetivo

As colunas efetivas de uma folha dependem do contexto do documento: seus elementos de layout,
links, grupos e os campos exigidos do pai. O texto do programa não é um esquema.

| Superfície | O que relata | É o esquema efetivo? |
| --- | --- | --- |
| `mad describe --query N` avulso | As colunas/chaves de saída ativas compiladas de uma folha a partir de `MADQueryFull` (chaves geradas do alias de consulta como `"Customer0"."City"`; `table` traz o nome de tabela de esquema armazenado, mais tabelas de esquema capturadas); as saídas ordenadas de um nó de composição | Não; é a projeção compilada/ativa (folha) ou saídas declaradas (composição), não o conjunto candidato neutro nem o esquema de resultado retido |
| `serve` `describe` com `query` | Cada campo por tabela de uma folha sob chaves do alias armazenado (`<alias>.<field>`; `table` traz o alias armazenado), ou as saídas ordenadas de um nó de composição; funciona antes de qualquer refresh | Não para uma folha; é a lista de campos candidatos, não a seleção ativa de refresh nem as colunas do resultado |
| `layout-model --query N` | Seções, elementos, vinculações de campo | Não; mostra quais campos o layout seleciona, não as colunas do resultado |
| `node-result --query N` | As `columns` e `rows` reais do resultado retido | Sim, após um refresh; autoritativo para uma folha e um nó |
| `export --query N --format json` | As colunas e linhas reais do nó | Sim; `json-report` é só da raiz |
| `mad query --query N` avulso | SQL de campos ativos para uma folha | O SQL, não um esquema; pode estar vazio |
| `serve` `query` | Primeiro SQL de todos os campos, depois SQL ativo de fallback | Não; o fallback é uma prévia, não a consulta de refresh |

O `mad describe --query N` avulso deriva as colunas de uma folha da consulta compilada de
campos ativos (`MADQueryFull -copySQLWithManagedObjectContext:`) e relata chaves geradas do
alias de consulta como `"Customer0"."City"`; o campo `table` da coluna traz o nome de tabela
de esquema armazenado, não essa chave. `serve` `describe` com `query` relata em vez disso cada
campo das tabelas de consulta da folha usando chaves do alias armazenado como `Customer.City`,
e seu campo `table` traz o alias armazenado; um nó de composição relata saídas ordenadas em
ambas as superfícies (o campo `table` é o nome da consulta upstream no `serve`). Nenhuma
superfície é o esquema de resultado efetivo ou retido. A leitura que retorna chaves e ordem
reais de colunas de resultado é `node-result` ou um export de nó.

#### 2.2.5 O alvo de esquema público (design futuro)

Hoje uma folha não tem distinção público/privado: sua tabela materializada contém os campos
ativos e exigidos, e um pai pode referenciar qualquer um deles tornando o campo exigido. Os
três designs a seguir são registrados como direção de design futuro, não comportamento atual:

| Design | Esquema público | Chaves de junção | Custo |
| --- | --- | --- | --- |
| A. Somente saídas | Campos `outputKey` em ordem `outputIndex` | Uma chave de junção do pai deve ser uma saída | Mudanças no compilador, resolvedor e `describe`/`node-result`; sem flag oculta |
| B. Saídas mais chaves ocultas | Saídas mais chaves privadas declaradas | Uma chave privada pode ser referenciada por um pai mas não exposta para fora | Precisa de flag oculta/projeção e regras de resolvedor; provavelmente uma revisão de store |
| C. Ativo-mais-exigido atual | Todo o resultado ativo-mais-exigido | Qualquer campo de esquema | Sem mudança; sem esquema público estável |

O perfil autônomo já publica apenas suas saídas explícitas. Um perfil de edição futuro
precisaria de chaves de saída únicas e uma ordem `outputIndex` total e sem duplicatas;
`orderedOutputFieldsWithError:` atualmente verifica apenas que existe uma chave não vazia.
Documentos existentes devem manter o comportamento atual a menos que o autor opte
deliberadamente; essa migração e a flag de modo são trabalho futuro (§8).

### 2.3 Aliases de tabela e nomes de entrada

`RptqQueryTable` carrega um alias armazenado. A entrada SQL calcula aliases (`Invoice`,
`Invoice0`, ...) e rejeita um alias livre; o SQL gerado usa um `queryAlias` separado com índice.
O perfil de edição do MADQL aceita um alias `AS` opcional em cada entrada, armazena-o na tabela
de consulta e o emite; o alias de entrada de uma folha é por padrão seu nome de tabela. `apply`
exige que o nome de tabela e o alias de um programa de folha sejam iguais aos armazenados;
mudar qualquer um é `E_UNSUPPORTED`. Uma entrada de composição é identificada pelo símbolo de
sua consulta filha e pode ter alias; aliases de entrada devem ser únicos dentro da consulta. Um
alias de entrada de composição duplicado é `E_UNREPRESENTABLE`.

O símbolo de programa de uma entrada de composição é o símbolo da consulta filha, e uma
referência de campo é `<childSymbol>.<childOutputKey>`; com um alias, o programa usa
`<alias>.<childOutputKey>` e o alias é armazenado e emitido.

### 2.4 Junções e predicados

Um link armazenado é exatamente um par de campos, e o gerador acrescenta `ON left = right`
para cada tipo de link (`MAD/Source/MADQueryFull.m`). O store pode conter `INNER`, `EQUI`,
`NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` e `FULL OUTER`. O programa de edição aceita
apenas `INNER`, `LEFT`, `RIGHT` e `FULL`, cada um com um `ON` e `OUTER` opcional; outras
palavras de junção são erros de sintaxe. Uma folha no perfil de edição lê exatamente uma
tabela, então não tem junções; uma consulta de composição conecta cada entrada com uma
igualdade. Outros tipos de link armazenados (`EQUI`, `NATURAL`, `CROSS`) estão fora do perfil
pretendido; o `emit` atual rebaixa qualquer link não LEFT/RIGHT/FULL para `INNER JOIN` em vez
de recusá-lo (§6.4).

Um predicado tem um operador de `=`, `<>`, `>`, `>=`, `<`, `<=` e um lado esquerdo que é um
campo. O lado direito é um campo ou uma string de valor armazenada. Todos os predicados são
combinados com AND. Não há `OR`, `IN`, `LIKE`, `BETWEEN`, função, subconsulta, `NOT`,
`IS NULL` ou literal `NULL`. Um valor é armazenado como string; um programa pode escrever uma
string ou um número. Um literal de string contendo uma barra invertida é `E_UNREPRESENTABLE`
no perfil de edição. O `emit` canônico escreve um valor armazenado que parece numérico sem
aspas e os demais valores entre aspas simples.

### 2.5 Grupos são apresentação além de definição

Um `RptqQueryGroup` é tanto uma chave de ordenação no nível da consulta quanto o dono das
seções de cabeçalho/rodapé de grupo do relatório. O gerador SQL nunca emite `GROUP BY`;
agrupamento e agregação são calculados sobre a tabela SQLite materializada. O perfil de edição
recusa `GROUP BY` e saídas agregadas em um programa com `E_UNREPRESENTABLE` ("use layout group
bands"). `emit` omite grupos; `apply` preserva cada grupo e suas seções porque nunca altera as
tabelas, campos ou layout da consulta. Um perfil futuro pode mapear `GROUP BY`/`ORDER BY` para
grupos e seções armazenados (§8, decisão 3).

### 2.6 Composição e relatórios por nó

Cada nó em uma composição é um relatório completo com sua própria consulta e layout; a raiz é o
nó padrão do documento, não o único relatório ([Composition Reports](../composition.html)). Um
nó não raiz que não é uma entrada upstream da raiz ainda é um relatório legal e visualizável.
`emit` declara toda consulta do documento, incluindo nós fora do fechamento da raiz. `apply`
pode visar qualquer subconjunto das consultas armazenadas nomeadas pelo programa e deixa o
resto intocado. Um nó pode ser consumido por mais de uma consulta e em qualquer profundidade
finita; o grafo deve ser acíclico.

---

## 3. O perfil de edição de documentos existentes

O perfil de edição está implementado no master atual por `check --for-save`, `madql save`,
`madql emit` e `madql apply`. O texto do programa não contém ids de store nem a palavra-chave
`ID`: origens e consultas são nomeadas por símbolos locais do programa. `save` aloca
identidades de store e grava um documento novo; `emit` lê um documento existente; `apply` grava
um documento novo a partir de uma base.

### 3.1 Exemplos de programa

Um programa de folha única salvo como `sales.mad` (descrito como correspondente à origem SQLite
`sales`) é:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad` escreve o texto canônico abaixo. Como um relatório padrão de consulta
única não tem nome de consulta armazenado, o emissor sintetiza o símbolo de consulta `main`;
como não tem nome lógico de origem armazenado, o emissor deriva o símbolo de origem do nome do
arquivo do documento (`sales`). Campos de folha são emitidos em ordem canônica de nome de campo
(`amount`, `id`, `region`), não na ordem do programa; o layout gerado e a lista `outputs` de
`save` em JSON ainda refletem a ordem de saída do programa para o layout.

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Uma composição declara folhas e uma raiz de composição:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i ORDER BY i.id ASC;
QUERY payments ON payments AS
  SELECT p.invoice_id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT i.id, i.label, i.total, p.invoice_id, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id
  ORDER BY i.id ASC;
ROOT joined;
```

`madql emit` escreve:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;

QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total
  FROM invoices AS i
  ORDER BY i.id ASC;

QUERY payments ON payments AS
  SELECT p.amount, p.invoice_id
  FROM payments AS p;

QUERY joined AS
  SELECT i.id AS id, i.label AS label, i.total AS total, p.invoice_id AS invoice_id, p.amount AS amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id

  ORDER BY i.id ASC;

ROOT joined;
```

Aqui o documento salvo armazena os nomes das consultas de folha (`invoices`, `payments`) e o
nome da raiz (`joined`), então os símbolos de origem emitidos vêm dos nomes de consulta das
folhas; saídas de composição permanecem na ordem escrita e os campos de cada folha estão em
ordem canônica de nome. A linha em branco antes de `ORDER BY` é a formatação atual do emissor.

### 3.2 Escopo e limites de representabilidade

No escopo do perfil de edição:

- declarações de origem, símbolos, uma raiz, folhas e consultas de composição;
- uma folha que lê exatamente uma tabela capturada com todos os campos capturados, predicados
  opcionais e no máximo uma ordenação;
- uma consulta de composição que lê símbolos de consulta declarados, une cada entrada com uma
  igualdade, projeta saídas nomeadas e carrega predicados e no máximo uma ordenação;
- `check --for-save`, `save` (criando um documento com layout de tabela gerado), `emit` e
  `apply` contra um documento existente.

Fora do perfil ou recusado:

| Construto | Resultado | Observações |
| --- | --- | --- |
| Folha lê não exatamente uma tabela | `E_UNREPRESENTABLE` | Divida em uma consulta por tabela e una em uma consulta de composição |
| Folha omite ou repete um campo capturado | `E_UNREPRESENTABLE` | Campos ausentes são nomeados em ordem |
| Saída agregada ou `GROUP BY` em uma consulta | `E_UNREPRESENTABLE` | Documentos agregam por elementos de layout e bandas de grupo |
| Mais de uma ordenação | `E_UNREPRESENTABLE` | Uma consulta armazenada tem um campo de ordenação |
| Chave de saída duplicada | `E_SYNTAX` | Diagnóstico do perfil de edição |
| `SELECT *` | `E_UNSUPPORTED` | Recusa do analisador; saída 6 |
| Literal de string com barra invertida | `E_UNREPRESENTABLE` | Valor de predicado portátil não pode armazená-lo com segurança |
| Alias de entrada de composição repetido | `E_UNREPRESENTABLE` | Uma consulta de documento não pode auto-unir a mesma entrada |
| Junções de composição diferentes de entradas menos um | `E_UNREPRESENTABLE` | Uma igualdade por entrada unida |
| Raiz folha com várias consultas, ou uma consulta de composição | `E_UNREPRESENTABLE` | Várias consultas exigem uma raiz de composição |
| Aplicar uma mudança estrutural | `E_UNSUPPORTED` | Mudança de tabela, alias, campos, junção, entrada ou vinculação de saída |
| Aplicar uma consulta nova ou removida | `E_BINDING` | `apply` preserve identidades de consulta existentes |
| Palavras de junção `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | Não estão na gramática do programa de edição |

Salvar um programa cria as linhas de origem, o esquema, o grafo de consulta, as seções
estruturais para nós não raiz e um layout de tabela editável gerado para a raiz: um rótulo de
título em report-header, cabeçalhos de coluna em page-header e campos de dados de detalhe na
ordem de saída do programa raiz. `save` sempre escreve `"layout": true`; não cria um relatório
sem layout.

---

## 4. Sintaxe concreta para o perfil de edição

O perfil de edição usa a gramática de §0.1.1 sem alterações. Não adiciona palavra-chave `ID`,
produção de identificador de store, forma `SELECT *` nem sintaxe nova de literal ou junção. As
regras semânticas abaixo decidem se um programa analisado é representável.

- Uma versão diferente de `1` é `E_VERSION`; um token malformado ou falta de `AS`, `SELECT`,
  `FROM`, `;` ou `ROOT` é `E_SYNTAX`. `SELECT *` é `E_UNSUPPORTED`.
- Nomes `quoted` ficam entre aspas duplas; uma aspa duplicada codifica uma aspa. O nome
  decodificado deve ser não vazio e não conter NUL, CR ou LF. Nomes simples e entre aspas
  denotam sequências exatas de escalares Unicode; a comparação diferencia maiúsculas e
  minúsculas.
- Literais `string` ficam entre aspas simples; uma aspa duplicada codifica uma aspa; NUL é
  proibido. `number` é um `-` opcional e dígitos ASCII, sem expoente e sem zero inicial salvo
  `0`.
- Um `input` é um nome de tabela física quando a consulta declara `ON <source>`, e um símbolo
  de consulta caso contrário. Um `AS <name>` opcional nomeia seu alias; se omitido, o alias é o
  nome de entrada. Os dois namespaces não se sobrepõem dentro de uma consulta.
- A `projection` é sempre uma lista de saídas não vazia. As saídas de uma folha devem cobrir
  cada campo capturado uma vez; as saídas de uma consulta de composição devem nomear chaves de
  saída filhas. O analisador aceita agregados sintaticamente, e o perfil de edição os recusa
  depois com `E_UNREPRESENTABLE`.
- `GROUP BY` e vários termos `ORDER BY` são analisados, e o perfil de edição os recusa com
  `E_UNREPRESENTABLE`. Predicados `WHERE` são combinados com AND; `NATURAL`, `CROSS`, `EQUI`,
  `OR`, `IN`, `LIKE`, `BETWEEN`, funções, subconsultas, `NOT`, `IS NULL` e `NULL` não são
  aceitos.

---

## 5. Semântica estática do perfil de edição

Os diagnósticos do perfil de edição vêm de `MADCLIEditingProfile`. Eles usam
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` e `E_SNAPSHOT`, e carregam um objeto de diagnóstico
com `code`, `message`, `query` opcional, `field` opcional e `span` (`startByte`/`endByte`,
bytes UTF-8 ou `null`). `check`/`run`/`plan` autônomos usam `MADQLChecker` e seus códigos
`E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE` e `E_ROOT` quando aplicável.
`check --for-save` executa o verificador autônomo; seus diagnósticos de perfil de edição do
perfil de salvamento são avaliados apenas quando `--snapshot` é fornecido. Com `--live` e sem
snapshot, a representabilidade não é avaliada e o resultado relata `saveable: true` com
`saveDiagnostics` vazio.

### 5.1 Namespaces, identidade e pertencimento

1. Um símbolo de origem e um símbolo de consulta são nomes locais do programa. Cada símbolo de
   consulta deve ser único (`E_SYNTAX` no perfil de edição; `E_DUPLICATE` no verificador
   autônomo). Símbolos de origem e consulta são namespaces separados. Símbolos de consulta
   canônicos emitidos são o nome de consulta armazenado, `main` para uma única consulta de
   relatório sem nome, ou `q<queryID>` quando sem nome em um documento de várias consultas;
   nomes duplicados recebem sufixos `_2`, `_3`, .... Símbolos de origem canônicos emitidos são o
   nome de consulta da folha em uma composição, o nome do arquivo do documento para um relatório
   de folha única, ou o fallback `s<queryID>`, com sufixos se necessário.
2. Não há id de store no programa. `apply` corresponde cada consulta do programa a uma consulta
   existente do documento pelo `RptqQuery.name` armazenado; um relatório padrão cuja única
   consulta de folha não tem nome é correspondido por posição. Uma consulta do programa que não
   corresponde a nenhuma existente é `E_BINDING`; `apply` nunca cria nem exclui uma consulta.
   Pode nomear um subconjunto das consultas de uma composição; consultas não nomeadas são
   preservadas. `ROOT` deve nomear uma consulta declarada no programa.
3. O símbolo de origem de uma declaração deve nomear uma origem que o comando consiga resolver:
   `save` exige uma vinculação e um esquema capturado para cada origem declarada (de arquivos
   `--snapshot` ou captura ao vivo); `check --for-save` exige `--bindings` mais `--live` ou
   `--snapshot`, mas avalia os diagnósticos de representabilidade do perfil de edição apenas
   com `--snapshot` (`--live` verifica o caminho autônomo/catálogo e não avalia
   representabilidade); `apply` exige que o documento tenha uma origem com esse nome (derivado
   do nome do arquivo para um relatório de folha única, ou dos nomes de consulta de folha em
   uma composição). Uma origem desconhecida é `E_BINDING`; um snapshot ausente, incompleto ou
   incompatível é `E_SNAPSHOT` (ou `E_INPUT` para um arquivo de snapshot ilegível).
4. Um símbolo não é um nome de documento. `QUERY q21` não lê nem grava `RptqQuery.name`; `save`
   grava os símbolos de consulta do programa como nomes armazenados para documentos de várias
   consultas e deixa a consulta de folha de um único relatório sem nome.
5. Referências futuras entre consultas são legais; consultas são processadas em ordem de
   dependência. Um ciclo é `E_SYNTAX` no perfil de edição e `E_CYCLE` no verificador autônomo.

### 5.2 Entradas e aliases

1. Em uma folha, a única entrada é uma tabela física da origem declarada da consulta, resolvida
   contra o esquema capturado dessa origem. O nome da tabela deve corresponder à grafia
   capturada; um nome entre aspas é comparado exatamente.
2. Em uma consulta de composição, toda entrada é um símbolo de consulta declarado que não é a
   própria consulta e não cria um ciclo (`E_BINDING` para um filho não declarado, `E_SYNTAX`
   para um ciclo). Uma entrada de folha e uma entrada de consulta não podem compartilhar uma
   cadeia `FROM`/junção.
3. Um alias de entrada é por padrão o nome de entrada; um `AS <name>` explícito é armazenado no
   `RptqQueryTable` e emitido. O nome da tabela e o alias de uma folha são estruturais em
   `apply`: mudar qualquer um é `E_UNSUPPORTED`. O alias de uma entrada de composição deve ser
   único dentro da consulta; um alias repetido é `E_UNREPRESENTABLE`.
4. Toda referência de campo é qualificada por um alias de entrada. Uma referência a um alias
   que não está na consulta é `E_BINDING` (perfil de edição) ou `E_REFERENCE` (verificador
   autônomo); um campo que não está no esquema ou na lista de saída dessa entrada é `E_BINDING`
   (edição) ou `E_FIELD` (autônomo).

### 5.3 Projeção

1. A lista de saídas de uma folha deve conter cada campo do esquema capturado exatamente uma
   vez. Omitir um campo é `E_UNREPRESENTABLE`, nomeando os campos ausentes em ordem; selecionar
   um campo mais de uma vez é `E_UNREPRESENTABLE`. Uma saída agregada é `E_UNREPRESENTABLE`.
2. A chave de uma saída de folha é seu nome `AS` explícito ou o nome do campo; uma chave
   duplicada é `E_SYNTAX`. O `save` e o `emit` atuais não preservam um alias de saída de folha:
   `save` sucede e armazena o campo de esquema sob seu nome de campo, e `emit` escreve o nome
   do campo. Não confie que um alias `AS` de folha faça ida e volta (§6.4).
3. A projeção de uma consulta de composição deve ser uma lista de saídas não vazia; cada saída
   é `<input>.<childOutputKey> AS <key>` (a chave explícita ou a chave de saída filha). O alias
   de entrada e a chave de saída filha devem resolver (`E_BINDING`); uma chave duplicada é
   `E_SYNTAX`; uma saída agregada é `E_UNREPRESENTABLE`.
4. A ordem de saída é a ordem escrita e se torna `outputKey`/`outputIndex` nas linhas
   `RptqQueryField` correspondentes. Um campo usado apenas em uma junção ou predicado não é uma
   saída; permanece uma linha de campo não saída.
5. O `emit` canônico ordena os campos de uma folha por nome de campo do esquema e depois por
   identificador de campo de consulta. Ordena as saídas de uma consulta de composição por
   `outputIndex`. O layout gerado por `save` ordena os campos de dados da raiz na ordem de
   saída escrita do programa raiz.

### 5.4 Junções

1. Uma folha no perfil de edição não tem junções: unir duas tabelas em uma folha é
   `E_UNREPRESENTABLE`. Uma consulta de composição deve ter uma junção por entrada após a
   primeira (`joins.count + 1 == inputs.count`); caso contrário é `E_UNREPRESENTABLE`.
2. Uma junção tem exatamente uma igualdade, `left = right`; ambos os lados são campos e ambos
   devem resolver para chaves de saída filhas. Os tipos de junção são `INNER`, `LEFT`, `RIGHT`
   e `FULL`; `OUTER` é aceito após `LEFT`, `RIGHT` ou `FULL` e omitido por `emit`. Outras
   palavras de junção são `E_SYNTAX` em um programa.
3. Um link do documento que usa outro tipo armazenado (`EQUI`, `NATURAL`, `CROSS`) está fora do
   perfil pretendido; o `emit` atual o rebaixa para `INNER JOIN`. O grafo deve ser acíclico;
   ciclos são `E_SYNTAX` (edição) ou `E_CYCLE` (autônomo).
4. Toda entrada é conectada pela cadeia `FROM`/junção por construção; a gramática não tem
   junção por vírgula nem junção cruzada. `apply` recusa qualquer mudança nas entradas, junções
   ou vinculações de saída de uma consulta de composição (`E_UNSUPPORTED`).

### 5.5 Predicados

1. Todo predicado é `field operator (field | literal)`. O campo esquerdo e um campo direito
   resolvem contra o alias e campo de esquema (folha) ou chave de saída filha (composição). Um
   literal é uma string ou número; sua forma armazenada é a string decodificada. Um literal de
   string com barra invertida é `E_UNREPRESENTABLE` no perfil de edição.
2. Predicados são combinados com AND na ordem escrita e duplicados são redundantes, não erros.
   Não há `OR`, `IN`, `LIKE`, `BETWEEN`, função, subconsulta, `NOT`, `IS NULL` ou literal
   `NULL`.
3. Um predicado cujos operandos não podem ser comparados fielmente é `E_TYPE` em uma consulta
   de composição; um predicado de folha segue a comparação de seu driver. `apply` substitui
   todos os predicados de cada consulta editada e os vincula às linhas de campo existentes. A
   ordem armazenada é a ordem do programa.
4. `ORDER BY` aceita no máximo uma ordenação no perfil de edição; mais é `E_UNREPRESENTABLE`.
   Seu campo deve resolver para um campo capturado (folha) ou chave de saída filha
   (composição), caso contrário `E_BINDING`. `ASC` é o padrão; `emit` sempre escreve `ASC` ou
   `DESC`.
5. O `emit` atual escreve cada predicado entre parênteses; o analisador MADQL não aceita
   predicados entre parênteses. Portanto `emit` falha com `E_INTERNAL` (saída 9) e não escreve
   texto para um documento que carrega qualquer predicado (§6.1).

### 5.6 Raiz e alcançabilidade

1. Exatamente um `ROOT <query symbol>;` é exigido, e o símbolo deve nomear uma consulta
   declarada (`E_BINDING` no perfil de edição; `E_ROOT` no verificador autônomo).
2. Um programa de consulta única deve ser uma folha (`QUERY ... ON ...`); uma única consulta de
   composição é `E_UNREPRESENTABLE`. Um programa com várias consultas deve ter uma raiz de
   composição; uma raiz folha com várias consultas é `E_UNREPRESENTABLE`.
3. Uma consulta que não é upstream da raiz é legal e visualizável independentemente (§2.6);
   `emit` a declara e `apply` pode visá-la ou preservá-la como qualquer outra consulta. Uma
   consulta pode alimentar vários consumidores. O grafo deve ser acíclico.
4. Em um relatório padrão de consulta única não há linha de raiz armazenada; `emit` nomeia a
   consulta de folha padrão como `ROOT main;` e `apply` preserva o estado sem raiz. Em uma
   composição a raiz armazenada é preservada; `apply` não a altera. Aplicar um programa que
   tenta mudar a forma da raiz é rejeitado pelas verificações de programa acima.

### 5.7 Verificações offline e vinculadas

| Comando | Lê | Grava | Verificações e conexões |
| --- | --- | --- | --- |
| `run` / `madql run` | programa, vinculações ou documento | linhas ou arquivo | gramática, símbolos, referências, saídas, campos/tipos ao vivo, credenciais; conecta |
| `check` / `madql check` | programa, vinculações/documento opcionais | nada | verificações de grafo; `--live` ou snapshot adiciona verificações de documento/catálogo; `--for-save` exige `--bindings` mais `--live` ou `--snapshot`, e avalia a representabilidade do perfil de salvamento apenas com `--snapshot` |
| `plan` / `madql plan` | programa, vinculações ou documento | nada | estágios de execução e SQL; sem linhas; `--live` opcional |
| `madql save` | programa, vinculações, snapshots ou metadados ao vivo | novo `.mad` | análise, vinculações, esquema capturado, diagnósticos do perfil de edição, layout gerado; captura ao vivo conecta para origens com senha |
| `madql emit` | `.mad` | texto para stdout ou `--out` | offline; perfil/forma e autoanálise canônica; sem credenciais |
| `madql apply` | programa, `.mad` base | novo `.mad` | offline; esquema fornecido pelo documento, diagnósticos do perfil de edição, verificações estruturais, `--if-match` opcional; sem credenciais nem vinculações |

`check --for-save` relata `saveable` e `saveDiagnostics` e adiciona `save-profile` a
`checksPerformed`. Seus diagnósticos de representabilidade do perfil de salvamento são
avaliados apenas quando `--snapshot` é fornecido; com `--live` e sem snapshot, `check
--for-save` executa as verificações autônomas/catálogo, não avalia representabilidade e
relata `saveable: true` com `saveDiagnostics` vazio (um programa de projeção parcial sai com
0). Sem `--bindings` ou `--against`, `check` relata `level: "graph"`; com vinculações mas sem
catálogo relata `documentChecks: "pending"`. O modo snapshot é offline e rejeita opções de
autenticação, `--live` e TLS; `--live` e `--snapshot` são mutuamente exclusivos. Snapshots
devem estar completos e seu `logicalName` deve corresponder a uma origem declarada; um snapshot
de origem única sem `logicalName` herda o único símbolo de origem do programa. `apply` realiza
as mesmas verificações de perfil contra o documento e não tem modo forçado. `--param` e
`--params` são rejeitados com `E_UNSUPPORTED`.

---

## 6. Serialização, apply e preservação

`emit` e `apply` são as operações de serialização do perfil de edição. São offline; nenhuma se
conecta a uma origem. `save` é a operação inversa: rebaixa um programa verificado para um novo
documento com origens, esquema, grafo de consulta, seções e um layout de tabela gerado.

### 6.1 Texto canônico e emit

`madql emit DOC [--out PATH]` grava um programa UTF-8 com `MADQL 1;` primeiro, um LF final e
sem BOM. `--out PATH` grava o arquivo atomicamente, substituindo um caminho existente; sem
`--out` ou com `--out -` grava em stdout; `--json` exige `--out PATH` e relata `path` e
`bytes` (caso contrário, uso `E_USAGE`). `emit` apenas lê o documento e nunca atualiza nem grava
cache.

Regras canônicas:

1. Declarações de origem vêm primeiro, deduplicadas por símbolo de origem, na ordem de primeiro
   uso entre consultas ordenadas por dependência; depois uma linha em branco se houver origens.
2. Definições de consulta seguem em ordem de dependência (consultas upstream antes de
   consumidores); a raiz é nomeada por último com `ROOT <symbol>;`.
3. Palavras-chave em maiúsculas; dois espaços de indentação para `SELECT` e `FROM`; uma
   declaração por consulta separada por uma linha em branco; sem tabulações; sem comentários.
4. Símbolos e identificadores ficam simples se correspondem a `[A-Za-z_][A-Za-z_0-9]*` e não
   são palavras-chave; caso contrário, ficam entre aspas duplas com aspas duplicadas.
5. Uma folha é `QUERY <symbol> ON <source> AS` com `SELECT <fields>` em ordem canônica de campo
   e `FROM <table> AS <alias>`; o `AS <alias>` é sempre emitido. Uma consulta de composição é
   `QUERY <symbol> AS` com saídas ordenadas por `outputIndex`, `FROM <child> AS <alias>` e cada
   junção `INNER|LEFT|RIGHT|FULL JOIN <child> AS <alias> ON <left> = <right>`; `OUTER` é
   omitido.
6. Um predicado é escrito como `(<left> <op> <right>)` unidos por `AND` na ordem armazenada; um
   valor armazenado que parece numérico fica sem aspas e qualquer outro valor fica entre aspas
   simples com aspas duplicadas. O `emit` atual então falha sua própria verificação de análise
   para qualquer documento com um predicado (§6.4).
7. Uma única ordenação é escrita `ORDER BY <alias>.<key> ASC|DESC`; nenhuma ordenação é escrita
   quando não há nenhuma armazenada.
8. `emit` ignora seções de layout, elementos, grupos, endpoints de origem, credenciais,
   `sqlSourceText` e outros metadados: grava apenas o grafo.

`emit` falha com `E_UNREPRESENTABLE` e não grava texto parcial quando o documento não tem
consulta, uma folha não tem exatamente uma tabela ou tem links, uma consulta de composição não
tem entrada ou saídas, ou o grafo de junções não pode ser reduzido a uma árvore. Falha com
`E_INTERNAL` quando o texto que produziu não é analisado; o caso conhecido é o predicado entre
parênteses acima. Reemitir um documento inalterado é determinístico; reaplicar um programa de
folha emitido sem alterações é uma operação nula.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Analisa o programa, abre `DOC` offline, deriva descritores de origem e esquemas capturados
   do documento (sem `--bindings`, credenciais ou conexão a origem) e executa as verificações
   do perfil de edição.
2. Rejeita `--out` igual a `--against` (uso), um `NEW` existente (`E_CONFLICT`) e um SHA-256
   `--if-match` incompatível dos bytes de entrada (`E_CONFLICT`). A entrada nunca é alterada no
   lugar.
3. Corresponde cada consulta do programa a uma consulta existente pelo nome armazenado (folha
   única sem nome por posição); uma consulta não correspondida é `E_BINDING`.
4. Verifica identidade estrutural antes de gravar: número de entradas, junções, nome de tabela,
   alias, conjunto de campos e chaves de saída de uma folha devem corresponder à folha
   armazenada, caso contrário `E_UNSUPPORTED`; entradas, junções e vinculações de saída de uma
   consulta de composição devem corresponder, caso contrário `E_UNSUPPORTED`.
5. Exclui e recria os predicados e a única ordenação de cada consulta alvo, vinculados às
   linhas `RptqQueryField` existentes. Não exclui nem recria consultas, tabelas, campos, links,
   seções, grupos ou origens.
6. Grava um documento temporário preparado ao lado de `NEW`, relê-o e o publica com renomeação
   atômica sem sobrescrita. Em qualquer falha `NEW` fica intocado e `DOC` inalterado. O comando
   não atualiza; o novo arquivo não tem cache (um `result` posterior sai com 4 e `E_NO_RESULT`
   até `mad refresh`).
7. Com `--json`, o corpo de sucesso contém `path`, `bytes` e `queries` (a contagem de consultas
   do programa); não relata um diff nem uma decisão de procedência.

Limites atuais do apply (comportamento verificado):

- Um alias de saída de folha é uma incompatibilidade estrutural: alterar ou adicionar chaves de
  saída é `E_UNSUPPORTED`.
- Para uma consulta de composição, a comparação de saídas armazenadas inclui cada linha de
  campo filho, incluindo campos não saída. Aplicar sem alterações uma composição emitida cuja
  consulta de composição omite alguma saída filha falha com `E_UNSUPPORTED`. Quando todas as
  saídas filhas estão presentes com sua chave armazenada (renomear todo o conjunto de saídas
  funciona apenas se todos os campos continuam sendo saídas e as chaves são únicas), o apply
  sem alterações sucede.
- Aplicar um programa nomeando apenas algumas consultas de uma composição sucede para essas
  consultas e deixa as outras inalteradas.

### 6.3 Preservação

`apply` preserva, e a gravação preparada nunca atualiza parcialmente:

- cada seção, linha, elemento, tipografia, geometria e vinculação de campo do layout de cada
  consulta (as identidades `referencesQueryField` sobrevivem);
- cada `RptqQueryGroup` e suas seções de cabeçalho/rodapé de grupo;
- cada linha `RptqDatabase` e `RptqDatabaseCredentals` de cada origem, endpoints, id de driver
  e dica de usuário; credenciais nunca são copiadas para o programa ou texto de saída;
- a linha do documento, tamanho de papel, plist de metadados, miniatura e registro de
  capacidades exigidas;
- cada consulta não alvo do programa, e os ids, aliases de tabela, índices de queda, links,
  linhas de campo, chaves de saída e ordem de saída de cada consulta;
- o `sqlSourceText` de cada consulta; diferentemente da política proposta anteriormente,
  `apply` não o limpa nem o marca como obsoleto e não relata mudança de procedência.

A identidade de campo é `(consulta, tabela de consulta, campo de esquema)`. Como `apply` recusa
mudanças estruturais em tabelas, campos, links e vinculações de saída, não pode deixar órfã uma
referência de campo de um elemento de layout nem um campo de grupo por uma edição de programa;
predicados e ordenações não são referenciados pelo layout. Um elemento de layout que exibe um
campo sobrevive com o mesmo id e vinculação após uma edição de predicado ou ordenação aplicada.
Um `apply` nulo de um documento de folha representável preserva os ids de elementos de layout,
e `diff --scope all --exit-code` relata `identical`.

### 6.4 Recusas e formas não representáveis

| Condição | Código | Superfície e comportamento |
| --- | --- | --- |
| Folha lê não exatamente uma tabela, ou tem uma junção | `E_UNREPRESENTABLE` | Validação de `save`/`apply`; `check --for-save` com `--snapshot`; `emit` também recusa |
| Folha omite um campo capturado ou repete um | `E_UNREPRESENTABLE` | Campos ausentes listados em ordem; nenhuma saída gravada |
| Consulta tem uma saída agregada | `E_UNREPRESENTABLE` | Use elementos de agregado do layout |
| Consulta tem `GROUP BY` | `E_UNREPRESENTABLE` | Use bandas de grupo do layout |
| Consulta tem mais de uma ordenação | `E_UNREPRESENTABLE` | Consulta armazenada tem uma ordenação; nenhuma saída gravada |
| Chave de saída duplicada | `E_SYNTAX` | Diagnóstico do perfil de edição; saída 6 |
| `SELECT *` | `E_UNSUPPORTED` | Recusa do analisador; saída 6 |
| Literal de string contendo `\` | `E_UNREPRESENTABLE` | Valor de predicado portátil não pode armazená-lo com segurança |
| Alias de entrada de composição repetido | `E_UNREPRESENTABLE` | Uma linha de tabela de entrada por alias |
| Junções de composição != entradas - 1 | `E_UNREPRESENTABLE` | Uma igualdade por entrada unida |
| Raiz folha com várias consultas; consulta de composição única | `E_UNREPRESENTABLE` | Regra de forma de raiz (§5.6) |
| Origem, tabela, campo, consulta, entrada, predicado ou campo de ordenação desconhecidos | `E_BINDING` | Validação de edição; verificador autônomo usa `E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| Símbolo de consulta duplicado ou ciclo do grafo | `E_SYNTAX` | Perfil de edição; autônomo usa `E_DUPLICATE`/`E_CYCLE` |
| Mudança estrutural de apply | `E_UNSUPPORTED` | Entradas, junções, tabela, alias, campos, vinculações de saída; sem saída |
| Consulta de apply não correspondida | `E_BINDING` | Sem criação nem remoção de consultas |
| Documento de emit sem consulta, folha multi-tabela, sem entrada/saída ou árvore não unível | `E_UNREPRESENTABLE` | Sem texto parcial |
| Falha de autoanálise de emit por predicado entre parênteses | `E_INTERNAL` | Saída 9; sem texto parcial |
| Snapshot ausente, incompleto ou incompatibilidade de endpoint | `E_SNAPSHOT` | Validação de snapshot de `save`/`check --for-save` |
| Nome lógico de snapshot não declarado | `E_BINDING` | Validação de snapshot |
| Destino existente ou `--if-match` obsoleto | `E_CONFLICT` | Saída 7; entrada e destino intocados |

Outras limitações atuais de implementação:

- Um alias `AS` de saída de folha é aceito por `check --for-save` com `--snapshot` e por `save`
  (essa verificação com snapshot relata `saveable: true`), mas não é armazenado, emitido nem
  preservado por `save`: a folha armazenada usa nomes de campo do esquema. `apply` então vê um
  conjunto diferente de chaves de saída e o recusa com `E_UNSUPPORTED`.
- Um documento com tipo de link armazenado `EQUI`, `NATURAL` ou `CROSS` está fora do perfil
  pretendido; o `emit` atual emite silenciosamente `INNER JOIN` para ele.
- A ordenação de consulta armazenada é preservada e emitida; a ordem visível de linhas do
  caminho de refresh do documento não é garantida por esta especificação.
- O texto nativo de entrada SQL (`sqlSourceText`) e o estado de layout não são não
  representáveis: `emit` lê o grafo de consulta compilado e ignora o layout; `apply` preserva
  ambos. A projeção de folha dependente do relatório não é expressa no programa.

### 6.5 Exemplos trabalhados de save -> emit -> apply e recusa

Crie um fixture SQLite offline e o programa correspondente:

```
python3 -I - <<'PY'
import sqlite3, json
db = sqlite3.connect('sales.sqlite3')
db.executescript("CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));"
                 "INSERT INTO sales VALUES (1,'North',40.00),(2,'South',60.00),(3,'North',20.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}}, open('sources.json', 'w'))
PY
cat > sales.madql <<'EOF'
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
EOF
```

Capture o esquema e execute o fluxo completo save -> emit -> apply:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Comportamento esperado: `sources capture` sai com 0 e `complete: true`; `check --for-save`
(com o `--snapshot` mostrado) sai com 0, `saveable: true` e `saveDiagnostics` vazio; `save` sai
com 0, `layout: true`, `liveValidation: "pending"` e `outputs: ["amount", "id", "region"]` (nomes de campo de esquema
ordenados; os campos de dados do layout gerado permanecem na ordem do programa `id`, `region`,
`amount`); `emitted.madql` contém:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Aplicar esse texto sem alterações sai com 0; `diff sales.mad applied.mad --scope all
--exit-code` imprime `identical`, os ids de seção e elemento de layout ficam inalterados, e
`mad result applied.mad` sai com 4 e `E_NO_RESULT` até um refresh.

Agora aplique uma edição de predicado. Um programa alterado (mesmos campos) é:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  WHERE s.region = 'North'
  ORDER BY s.amount DESC;

ROOT main;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` sai com 0; os
ids de layout são preservados; `mad refresh filtered.mad --json` publica duas linhas, e
`mad result filtered.mad --json` retorna colunas `"sales0"."amount"`, `"sales0"."id"`,
`"sales0"."region"` com linhas `["40.00", 1, "North"]` e `["20.00", 3, "North"]`.
`mad madql emit filtered.mad --out filtered.madql` é atualmente recusado: saída 9 com
`E_INTERNAL`, mensagem `The emitted program does not parse: Expected a name.`, e nenhum arquivo
de saída (a limitação de parênteses de predicado de §6.1).

Um programa não representável verificado (campo capturado `region` ausente) é:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

Para esse programa em um arquivo `bad.madql`, `check --for-save --bindings sources.json --snapshot sales.schema.json`
e `madql save` saem ambos com 6, com `saveable: false` em `check`,
`code: "E_UNREPRESENTABLE"`, mensagem `The query 'sales' does not select every field of
'sales'; missing: region. A stored leaf projects all fields, so a layout element can bind to
any of them.`, e `saveDiagnostics` nomeando `query: "sales"`, `field: "region"` e bytes de
span 29-34; `bad.mad` não é criado. `check --for-save --bindings sources.json --live` não avalia os diagnósticos do
perfil de salvamento e sai com 0, `saveable: true` e `saveDiagnostics` vazio.

Uma recusa de edição estrutural verificada usa uma chave de saída alterada:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json` sai com 6,
`E_UNSUPPORTED`, mensagem `Apply cannot change the leaf 'main' fields or output keys; save a
new report instead.`, e não grava `changed.mad`. Uma mudança de tabela ou alias de folha, de
entrada/junção/vinculação de saída de uma composição e de tipo de junção em uma composição
falham todas da mesma forma `E_UNSUPPORTED`; um `--if-match` incompatível sai com 7 e
`E_CONFLICT` e não grava saída.

Editar não é reconstruir. `save` cria um documento novo a partir de um programa validado,
vinculações e esquema capturado, com ids atribuídos pelo store e um layout de tabela gerado.
`apply` edita os predicados e a ordenação de um documento existente sem alterar suas
identidades de consulta, layout, grupos, origens ou metadados. Alterar um endpoint ou
credencial de origem é uma operação de CLI/execução, não uma edição do MADQL; reconstruir o
layout de um documento existente ou alterar seu esquema não é uma operação de programa.

---

## 7. Corpus de aceitação

As linhas `Checked-in test` são exercitadas pelos testes versionados nomeados. As linhas
`Built mad binary` foram verificadas manualmente contra o binário `mad` compilado no master
atual e ainda não têm asserções de processo versionadas dedicadas. As linhas `Future design`
são alvos de design, não lacunas atuais.

| Caso | Cobertura | Base |
| --- | --- | --- |
| Programa demonstrativo de duas origens, colunas e linhas exatas, envelope JSON | `CLI/Tests/run-cli-tests.sh` (verificações de subcadeia) e binário `mad` compilado (envelope completo) | Teste registrado + verificação manual |
| Diagnósticos de analisador/verificador: `E_VERSION`, `E_UNSUPPORTED` para `SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, agrupamento `E_SYNTAX`, spans UTF-8 | `MAD/MADTests/MADQLTests.m` | Teste registrado |
| `SUM`/`AVG`/`MIN`/`MAX` decimais exatos, escala declarada, `E_UNREPRESENTABLE` de 38 dígitos/overflow/não finito/não inteiro, agregados NULL | `MAD/MADTests/MADQLTests.m` | Teste registrado |
| Comparação local `E_TYPE`, aviso de unicidade de junção, aviso de origens independentes, teto de linhas `E_LIMIT`, paginação | `MAD/MADTests/MADQLTests.m` (teto de linhas, paginação, avisos não vazios) e binário `mad` compilado (`E_TYPE`, texto do aviso) | Teste registrado + verificação manual |
| Vinculação ausente `E_SOURCE`, sintaxe inválida `E_SYNTAX`, offset sem `ORDER BY` raiz `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Teste registrado |
| Parâmetros tipados em tempo de execução (INTEGER, DECIMAL, TEXT, BOOLEAN, DATE/TIME/TIMESTAMP/TIMESTAMPTZ, NULL), validação antes da conexão, vinculação local/fonte, redação do trace | `CLI/Tests/run-madql-select-tests.sh` e `MAD/MADTests/MADQLTests.m` | Teste versionado |
| Projeção parcial de folha recusada por `save`/`check --for-save --snapshot` com `E_UNREPRESENTABLE` e sem arquivo | `CLI/Tests/run-authoring-tests.sh` (`save`) e binário `mad` compilado (`check --for-save --snapshot`) | Teste registrado + verificação manual |
| Diagnósticos do perfil de salvamento de `check --for-save` exigem `--snapshot`; `--live` não avalia representabilidade (programa parcial relata `saveable: true`, `saveDiagnostics` vazio) | binário `mad` compilado | Verificação manual (sem teste registrado dedicado) |
| Colunas ativas compiladas de `mad describe --query N` avulso vs. colunas por tabela com alias armazenado do `serve` `describe` | binário `mad` compilado | Verificação manual (sem teste registrado dedicado) |
| Save, emit, run e apply sem alterações preservam ids de layout; `diff` relata idêntico | `CLI/Tests/run-authoring-tests.sh` | Teste registrado |
| `--if-match` obsoleto e destino existente são `E_CONFLICT` sem saída | `CLI/Tests/run-authoring-tests.sh` (apply obsoleto, destino save existente) e binário `mad` compilado (destino apply existente) | Teste registrado + verificação manual |
| Emit de composição (de `compose build`) e mudança estrutural de tipo de junção recusada com `E_UNSUPPORTED` e sem saída | `CLI/Tests/run-authoring-tests.sh` | Teste registrado |
| Agregado, `GROUP BY`, várias ordenações, folha multi-tabela recusados com `E_UNREPRESENTABLE` | binário `mad` compilado | Verificação manual |
| Predicado editado por `apply`, refresh filtra linhas, ids de layout preservados | binário `mad` compilado | Verificação manual |
| Emit de documento com predicado falha `E_INTERNAL`; alias de saída de folha não preservado; reaplicar uma composição emitida cuja consulta de composição projeta apenas um subconjunto de saídas filhas falha `E_UNSUPPORTED` | binário `mad` compilado | Verificação manual (limitação atual) |
| Alias de folha, alias de entrada livre, preservação de identidade de layout/campo, preservação de endpoint de origem | binário `mad` compilado | Verificação manual |
| Criação/remoção de consulta pelo perfil de edição | Design futuro | §8 decisão 2 |
| Lista explícita de saída de folha armazenada e opt-in de modo de projeção | Design futuro | §8 decisões 1 e 12 |
| Mapeamento de `GROUP BY`/`ORDER BY` para grupos e seções de layout | Design futuro | §8 decisão 3 |
| Parâmetros, literais tipados, `NULL`/`IS NULL`, controles de colação | Design futuro | §8 decisão 6 |
| Intercâmbio de layout ao redor do MADQL; gramática unificada final | Design futuro | §8 decisões 8 e direção da linguagem |

O corpus de edição executa na mesma revisão do motor no Linux, Windows e macOS nativo onde o
motor é compilado. Uma compilação que apenas analisa não é conforme: deve salvar, emitir,
aplicar, reabrir e preservar o layout como §6.3 exige.

---

## 8. Direção futura do MADQL e decisões abertas

Esta seção é direção de design futuro, não uma descrição de lacunas atuais. A sintaxe
experimental MADQL 1 descrita neste arquivo não é um compromisso de compatibilidade: a
linguagem futura será chamada MADQL e não precisa aceitar o texto de consulta experimental. O
código implementado continua sendo a referência do comportamento atual e das garantias de
preservação até que a nova definição chegue.

| # | Decisão | Situação experimental atual | Direção futura |
| --- | --- | --- | --- |
| 1 | Projeção de folha | Autônomo saídas ordenadas explícitas; folha de edição lista cada campo de esquema | Definir uma representação armazenada de projeção de folha, chaves únicas e ordem estável |
| 2 | Criação e ids | `madql save` cria novo documento com ids alocados pelo store; `apply` não cria/exclui consultas | Decidir se um programa futuro cria consultas ou permanece edição de documentos existentes |
| 3 | Agrupamento e grupos de apresentação | Autônomo `GROUP BY`/`ORDER BY` e agregados; edição os recusa e preserva grupos de layout | Mapear agrupamento para grupos/seções de layout só depois que criar/remover seções for seguro |
| 4 | Tipos de junção | Programa suporta `INNER`, `LEFT`, `RIGHT`, `FULL`; outros tipos armazenados são rebaixados para `INNER` no emit | Decidir se `EQUI`/`NATURAL`/`CROSS` armazenados são recusados ou representados explicitamente |
| 5 | Procedência de entrada SQL | `apply` preserva `sqlSourceText` intocado e não relata nada | Escolher limpar ao mudar, marcar obsoleto ou recusar, e relatar no resultado |
| 6 | Tipagem de literal, NULL e colação | Store mantém valores de predicado como strings; sem `NULL`/`IS NULL` nem override de colação | Fixar literais tipados, NULL e regras de coerção por driver antes de afirmar paridade |
| 7 | Qualificação de esquema e catálogo | Esquema capturado guarda nomes de tabela/campo; nomes pontuados são nomes capturados | Definir grafia de nome qualificado em vez de inventar uma segunda gramática |
| 8 | Intercâmbio de layout | Layout não está no MADQL; existem comandos de layout separados | Manter especificações de consulta e layout separadas e proteger cada ida e volta |
| 9 | Igualdade entre drivers | Comparações de composição usam SQLite local; comparações infiéis falham `E_TYPE` | Manter falha explícita; não converter silenciosamente |
| 10 | Nomes de linguagem e documento | Versão de programa `MADQL 1` é independente das versões de motor e formato | Versionar contratos legíveis por máquina e recusar versões desconhecidas com `E_VERSION` |
| 11 | Superfície de esquema público | Autônomo expõe saídas; documentos expõem colunas ativo-mais-exigido | Definir esquema público estável e como `describe`/`node-result`/export o relatam |
| 12 | Opt-in de modo de projeção | Folhas de edição sempre usam consultas de todos os campos orientadas por layout | Decidir flag por consulta ou declaração explícita com opt-in deliberado e migração |
| 13 | Vinculação de origem e autorização | Arquivo de vinculações ou `--against` mais modos de credencial separados; segredos ficam fora | Manter vinculação e autorização fora do texto do programa em cada interface |
| 14 | Execução sem documento | Executor materializa consultas intermediárias em SQLite isolado e retorna resultado tipado | Considerar streaming sem mudar semântica de resultado nem comportamento de cache |
| 15 | Salvar em `.mad` | `madql save` cria documento com layout de tabela gerado; exige vinculações e esquema | Definir salvamento sem layout ou com layout fornecido na linguagem futura |

---

## 9. Resumo de entrega

- **Que dados esta consulta expõe?** No perfil autônomo, as saídas ordenadas explícitas do
  programa; o chamador recebe colunas tipadas, linhas e contagem de linhas sem documento nem
  layout. No perfil de edição, as colunas de execução de uma folha são seus campos ativos mais
  exigidos do documento; `node-result` ou um export de nó é a leitura autoritativa, não
  `describe` nem o texto do programa. Consultas de composição expõem suas chaves de saída
  ordenadas.
- **O que sobrevive a uma edição e reaplicação?** `emit` lê um documento sem alterá-lo. `apply`
  grava um documento novo preservando ids de consulta, consultas intocadas, tabelas, aliases,
  identidades de campo, links, chaves e ordem de saída, elementos e vinculações de layout,
  grupos e seções de grupo, linhas de origem, endpoints, credenciais, papel, miniatura,
  metadados e `sqlSourceText`. Substitui predicados e uma ordenação nas consultas alvo; mudanças
  estruturais são `E_UNSUPPORTED`; uma edição recusada não grava nada e deixa entrada e destino
  intocados; o novo documento não tem cache até o refresh.
- **O que é necessário antes de criar a partir de um diretório vazio?** `madql save` já cria um
  relatório a partir de um programa quando vinculações de origem e um esquema capturado são
  fornecidos, e gera um layout de tabela editável. A autoria de layout são os comandos de layout
  separados; intercâmbio de layout, relatórios sem layout, parâmetros e uma gramática final do
  MADQL continuam sendo design futuro (§8).

---

## 10. Referências

- [`docs/developers/cli.md`](cli.html) — comandos, opções, exemplos e limites atuais do perfil
  de edição da CLI.
- [`docs/developers/cli-spec.md`](cli-spec.html) — contratos de comando, processo, saída,
  credenciais, layout e plataforma.
- [`docs/developers/sql-entry.md`](sql-entry.html) — o analisador/compilador independente de
  entrada SQL que o perfil de edição do MADQL não usa para substituição.
- [`docs/developers/data-object.md`](data-object.html) — contrato de definição, esquema e
  conjunto de resultados; fatos de campo ativo e consulta única.
- [Composition Reports](../composition.html) — cada nó é um relatório; a raiz é o nó padrão.
- [`docs/developers/data-sources.md`](data-sources.html) — identidade de origem, normalização
  de endpoint e vinculação de credenciais.
- `MAD/Source/rptq/store/MADStoreSchema.m` — entidades do grafo de consulta; o perfil de edição
  preserva essas linhas.
- `MAD/Source/MADQueryFull.m` — compiladores de consultas de folha e composição;
  `MAD/Source/MADQueryActiveQueryFields.m` — a regra de campos ativos;
  `MAD/Source/MADOperationRefresh.m` — campos exigidos que um pai impõe a uma folha.
- `CLI/Source/Authoring/MADCLIEditingProfile.h` e `.m` — diagnósticos do perfil de edição,
  rebaixamento de save, emit canônico e preservação de apply.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` e
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`, `madql save|emit|apply` e
  registro de comandos autônomos.
- `MAD/Source/MADQL/` — analisador de programa, verificador, executor e modelo de resultado;
  `MAD/MADTests/MADQLTests.m` — testes de gramática, verificador e executor.
- `CLI/Tests/run-cli-tests.sh` e `CLI/Tests/run-authoring-tests.sh` — testes de processo para
  MADQL autônomo e a superfície de autoria/edição.
