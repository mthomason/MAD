---
layout: default
title: "MADQL (implementação atual)"
description: "Os perfis implementados de MADQL candidato 2 autônomo e de documentos na revisão 5: gramática, parâmetros tipados, persistência, texto canônico e o limite de edição legado MADQL 1."
lang: pt-BR
---

# MADQL (implementação atual)

**Nota de implementação da Etapa 3C.** O `master` atual implementa o MADQL em três perfis:
o **perfil autônomo** (§0), executado por `mad run`, `mad check`, `mad plan`, os
aliases `madql run|check|plan`, `mad sources list|show|test|schema` e `mad demo`; o
**perfil de documento moderno**, que persiste um programa moderno candidato 2 (`SELECT`/`WITH`/
`PARAMETER`) como documento `.mad` de **revisão 5** e alimenta `check --for-save`,
`madql save`, `madql emit`, `madql apply`, `refresh`/`export` de documentos, `describe`,
`query` e `validate`; e o **perfil de edição legado**, que ainda aceita o texto
histórico `MADQL 1;` apenas para `madql save|emit|apply` e `check --for-save`. O
perfil de documento moderno não tem perdas para as construções candidato 2 suportadas e recusa
formas não suportadas com um diagnóstico codificado em vez de aproximá-las. Parâmetros
tipados estão implementados para programas autônomos e para `refresh`/`export` de documentos
modernos; os valores são validados antes de credenciais, conexões, publicação ou criação de
artefatos e nunca são armazenados em `.mad`, caches, recibos ou logs. A capacidade
`madql-definition` declara a dependência do contêiner (§2.1).

**Fundações das Etapas 3A/3B.** A gramática moderna suporta relações `SELECT` aninhadas,
definições `WITH`, aliases com escopo, expressões, junções, agrupamento, agregações,
`DISTINCT`, chaves de grupo de relatório, ordenação com `NULLS FIRST`/`NULLS LAST` e parâmetros
tipados. Programas autônomos materializam consultas intermediárias em uma área de trabalho
SQLite privada e isolada, aplicam semântica exata de decimais e NULL e impõem
`--max-rows`/`--max-bytes` por consulta de origem, nó intermediário e resultado final (não
como somas entre folhas independentes) e `--max-temp-bytes` na área de trabalho. A gramática
histórica `MADQL 1;` não é aceita por comandos autônomos nem por comandos de documento
modernos; ela fica confinada ao perfil de edição legado (§4–§5).

**Tipos declarados SQLite.** A importação legada de esquema SQLite mapeia a família `INT` para
Integer, `CHAR`/`CLOB`/`TEXT` para String, `BLOB` ou vazio para Blob, `REAL`/`FLOA`/`DOUB` para
Double, e o marcador `MAD_DECIMAL` para Decimal. Tipos declarados fora de qualquer família
reconhecida — incluindo `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY` e
`NUMERIC`/`DECIMAL` sem o marcador — recaem em `MADDataTypeNumber`; a escala é preservada
quando presente (por exemplo `NUMERIC(10,2)`), enquanto `DATE`/`DATETIME`/`MONEY` sem
parênteses não carregam marcador temporal/monetário. A Etapa 3C deliberadamente não
reinterpreta esses mapeamentos legados: relatórios existentes mantêm seus bytes e semântica, e
semânticas temporais/monetárias explicitamente tipadas exigem uma migração versionada
separada. A autoria MADQL registra o que o catálogo informa e recusa predicados numéricos
inseguros, como um literal com aparência de data em uma coluna Number, em vez de avaliar
aritmética bruta.

**Última versão estável pública.** A versão marcada `v0.8.0` (MAD Designer 0.8.0, engine
9.1 r5164) não contém MADQL nem a CLI de autoria: sua ferramenta `mad` apenas inspeciona,
imprime SQL, atualiza, exporta e grava documentos `.mad` existentes. A implementação
descrita aqui está presente no `master` atual após `v0.8.0` e não foi distribuída em uma
versão estável marcada.

Os arquivos companheiros [`cli.md`](cli.html) e [`cli-spec.md`](cli-spec.html) cuidam dos
comandos, do contrato de processo, das credenciais, dos envelopes de saída e dos adaptadores de
plataforma; este arquivo cuida do programa, de sua gramática, de sua semântica estática, de
seu texto canônico, de seu mapeamento para o grafo de consulta do documento e para a extensão
de revisão 5, e das regras de persistência, representabilidade e preservação. `MUST` e `MUST
NOT` descrevem o comportamento exigido dos perfis implementados; §8 registra apenas limites e
decisões remanescentes.


**Nota de implementação do Stage 3D.** O `master` atual adiciona junções diretas entre origens nomeadas com paridade em relação às formas aninhadas e `WITH` explícitas, consultas compostas (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), funções escalares exatas, `CAST` e o resto inteiro com sinal `%`. Documentos que usam essas construções novas gravam a versão de linguagem 2 e declaram a capacidade `madql-extended`; programas somente da versão 1 (incluindo junções diretas, aninhamento, `WITH`, agregações e parâmetros) continuam gravando a versão 1 com `madql-definition`, de modo que leitores antigos os interpretam sem alterações e recusam documentos estendidos antes de qualquer gravação. `INTERSECT ALL` e `EXCEPT ALL` são recusados com `E_UNSUPPORTED · unsupported_set_variant`. As palavras novas são contextuais e não reservadas; identificadores persistidos existentes continuam válidos.

---

## 0. O perfil autônomo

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

O programa moderno a seguir é o que `mad demo` grava. `billing` e `ledger` são arquivos
SQLite aqui, então o exemplo executa offline; o mesmo programa se vincula a MySQL,
PostgreSQL ou SQL Server alterando `sources.json`:

```
SELECT
    i.invoice_id,
    i.total,
    p.amount
FROM
(
    SELECT
        Invoice.InvoiceId AS invoice_id,
        Invoice.Total AS total
    FROM billing.Invoice AS Invoice
) AS i
LEFT OUTER JOIN
(
    SELECT
        Payment.InvoiceId AS invoice_id,
        Payment.Amount AS amount
    FROM ledger.Payment AS Payment
) AS p
    ON i.invoice_id = p.invoice_id
ORDER BY
    i.invoice_id ASC;
```

O chamador vincula os símbolos de origem:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

e cria e executa o demo offline:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Com linhas de Invoice `(1, 40)` e `(2, 60)` e linhas de Payment `(1, 10)`, `(1, 15)`, as
colunas ordenadas são `invoice_id`, `total`, `amount` e as linhas são
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

A CLI é dona do envelope de resultado e do contrato de comando
([`cli-spec.md`](cli-spec.html)). A linguagem fixa o contrato: os nomes de origem são
vinculados fora do texto, as credenciais ficam fora do texto, e as saídas do programa
determinam as colunas. `mad run` aceita um caminho ou `-` para o programa, `--bindings FILE`
ou `--against DOC` (mutuamente exclusivos; sem nenhum deles procura `sources.json` ao lado do
programa), e modos de credencial separados. Os formatos de saída são `table`, `text`, `csv`,
`json` e `ndjson`; `--json` escreve o envelope de comando. `--param NAME=JSON` (repetível)
e `--params FILE` vinculam parâmetros em tempo de execução tipados declarados, validados antes
de qualquer conexão com origem; `--offset` exige um `ORDER BY` explícito na consulta raiz e
caso contrário falha com `E_UNSUPPORTED`. `mad run` não lê nem grava o cache de resultados de
um documento.

### 0.1.1 A gramática implementada

A gramática moderna candidato 2 não tem cabeçalho `MADQL 1;`: um programa começa com
declarações `PARAMETER`, `WITH` ou `SELECT`. Uma construção fora da gramática é um
diagnóstico, não uma aproximação silenciosa.

```ebnf
program        = { parameter }, query, [ ";" ] ;
parameter      = "PARAMETER", name, type, [ "NULL" ], ";" ;
type           = "INTEGER" | "DECIMAL", "(", digits, ",", digits, ")"
               | "TEXT" | "BOOLEAN" | "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ;
query          = [ with ], union_expr, [ report_order ], [ result_order ] ;
with           = "WITH", definition, { ",", definition } ;
definition     = name, "AS", "(", query, ")" ;
union_expr     = intersect_expr, { union_op, intersect_expr } ;
union_op       = "UNION", [ "ALL" | "DISTINCT" ]
               | "EXCEPT", [ "DISTINCT" ] ;
intersect_expr = operand, { "INTERSECT", [ "DISTINCT" ], operand } ;
operand        = select_core | "(", query, ")" ;
select_core    = "SELECT", [ "DISTINCT" ], select_item, { ",", select_item },
                 "FROM", relation, { join }, [ "WHERE", expr ],
                 [ "GROUP", "BY", expr, { ",", expr } ], [ "HAVING", expr ] ;
select_item    = "*" | name, ".*" | expr, [ [ "AS" ], name ] ;
report_order   = "REPORT", "GROUP", "BY", order_key, { ",", order_key } ;
result_order   = "ORDER", "BY", order_key, { ",", order_key } ;
order_key      = table_path, [ "ASC" | "DESC" ],
                 [ "NULLS", ( "FIRST" | "LAST" ) ] ;
relation       = table_path, [ [ "AS" ], name ]
               | "(", query, ")", [ "AS" ], name
               | "(", relation, ")" ;
join           = [ "INNER" ] "JOIN", relation, "ON", expr
               | ( "LEFT" | "RIGHT" | "FULL" ), [ "OUTER" ], "JOIN", relation, "ON", expr ;
table_path     = name, { ".", name } ;
expr           = or_expr ;
or_expr        = and_expr, { "OR", and_expr } ;
and_expr       = not_expr, { "AND", not_expr } ;
not_expr       = "NOT", not_expr | predicate ;
predicate      = additive, [ comparison_op, additive
               | "IS", [ "NOT" ], "NULL"
               | [ "NOT" ], "IN", "(", expr, { ",", expr }, ")"
               | [ "NOT" ], "BETWEEN", additive, "AND", additive
               | [ "NOT" ], "LIKE", additive ] ;
additive       = multiplicative, { ( "+" | "-" ), multiplicative } ;
multiplicative = unary, { ( "*" | "/" | "%" ), unary } ;
unary          = { "+" | "-" }, primary ;
primary        = table_path | ":", parameter_name | literal | aggregate
               | coalesce | searched_case | scalar | cast
               | "(", expr, ")" ;
coalesce       = "COALESCE", "(", expr, ",", expr, { ",", expr }, ")" ;
searched_case  = "CASE", when_arm, { when_arm }, "ELSE", expr, "END" ;
when_arm       = "WHEN", expr, "THEN", expr ;
scalar         = unary_fn, "(", expr, ")"
               | "NULLIF", "(", expr, ",", expr, ")"
               | "ROUND", "(", expr, [ ",", expr ], ")"
               | "SUBSTRING", "(", expr, ",", expr, [ ",", expr ], ")" ;
unary_fn       = "ABS" | "CEILING" | "FLOOR" | "UPPER" | "LOWER" | "TRIM" | "LENGTH" ;
cast           = "CAST", "(", expr, "AS", type, ")" ;
aggregate      = "COUNT", "(", "*", ")"
               | ( "COUNT" | "SUM" | "MIN" | "MAX" | "AVG" ), "(", [ "DISTINCT" ], expr, ")" ;
literal        = "NULL" | "TRUE" | "FALSE" | integer | decimal | string
               | ( "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ), string ;
comparison_op  = "=" | "<>" | "<" | "<=" | ">" | ">=" ;
```

| Destino | Tipos de origem permitidos e verificações |
| --- | --- |
| `INTEGER` | Integer ou Boolean (0/1); Decimal integral exato; texto decimal estrito dentro do intervalo com sinal de 64 bits |
| `DECIMAL(p,s)` | Integer ou Boolean; Decimal exato; texto decimal estrito; o valor deve caber exatamente em precisão e escala (apenas preenchimento, sem arredondamento com perda) |
| `TEXT` | Text (identidade); Integer; Boolean (`TRUE`/`FALSE`); Decimal na escala declarada; texto canônico Date/Time/Timestamp |
| `BOOLEAN` | Boolean; Integer somente 0 ou 1; texto `TRUE`/`FALSE` (sem diferenciar maiúsculas ASCII) |
| `DATE` | Identidade Date; texto `YYYY-MM-DD` estrito e válido no calendário |
| `TIME` | Identidade Time; texto `HH:MM:SS[.fraction]` estrito |
| `TIMESTAMP` | Identidade Timestamp sem fuso horário; texto canônico sem fuso horário |
| `TIMESTAMPTZ` | Identidade Timestamp com fuso horário; texto canônico com deslocamento |

CAST mantém NULL como NULL tipado. Operandos de ponto flutuante aproximado e binários nunca são convertidos; um par origem/destino não suportado é `E_TYPE · unsupported_cast`, e um valor não representável exatamente ou inválido para o destino é `E_UNREPRESENTABLE` (`invalid_conversion` ou `numeric_loss`).

- Palavras contextuais e consultas compostas. `UNION`, `ALL`, `EXCEPT`, `INTERSECT`, `CAST`, `ABS`, `CEILING`, `FLOOR`, `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH` e `SUBSTRING` são reconhecidas contextualmente e não são reservadas; identificadores persistidos existentes continuam válidos e canônicos sem alteração. `UNION ALL` concatena multiconjuntos; `UNION`/`UNION DISTINCT` e `INTERSECT`/`EXCEPT` retornam linhas distintas; `INTERSECT` liga mais forte que `UNION`/`EXCEPT`, igual precedência associa à esquerda e parênteses prevalecem. `INTERSECT ALL`/`EXCEPT ALL` são recusados (`E_UNSUPPORTED · unsupported_set_variant`). Os operandos devem ter o mesmo número de colunas; nomes e chaves vêm do primeiro operando; cada posição usa um tipo exato comum (inteiro + decimal torna-se decimal sem perda na escala máxima, literais NULL adotam um tipo compatível conhecido, tipos incompatíveis, posições NULL sem tipo e reconhecimento de fuso incompatível resultam em `E_TYPE`). A detecção de duplicados compara valores convertidos, com NULL igual para pertinência, decimais por valor numérico e texto por pontos de código Unicode exatos sem aparar, normalizar ou alterar maiúsculas. O `ORDER BY` final de uma consulta composta só pode referenciar nomes de saída visíveis (`E_FIELD · unknown_output`).
- Funções escalares exatas, CAST e resto. `%` é apenas para inteiros (truncamento em direção a zero, resto com sinal, divisor zero recusado). `ABS`, `CEILING`, `FLOOR` e `ROUND` calculam exatamente em inteiros/decimais; `ROUND` arredonda metade para longe de zero, aceita quantidade inteira opcional de dígitos e preserva a escala. `UPPER`/`LOWER` dobram apenas ASCII, `TRIM` remove apenas U+0020, `LENGTH` conta valores escalares Unicode e `SUBSTRING` usa posições a partir de um com comprimento opcional (início zero ou comprimento negativo é `E_TYPE`). `NULLIF` retorna NULL tipado em igualdade exata (numérica por valor) e senão seu primeiro argumento. `CAST` mantém NULL tipado e suporta a matriz publicada; análises numéricas parciais, estreitamento com perda, estouro, não booleano para BOOLEAN e texto temporal inválido são `E_UNREPRESENTABLE` (`numeric_loss`/`invalid_conversion`). `CASE` avalia apenas o resultado escolhido e `COALESCE` para no primeiro argumento não NULL.

Regras:

- UTF-8, sem BOM. Espaço, tabulação, CR e LF separam tokens; `--` inicia um comentário de linha e
  `/* ... */` um comentário de bloco. UTF-8 inválido, bytes NUL, um comentário não fechado ou um BOM é
  `E_SYNTAX`.
- Palavras-chave são ASCII, não diferenciam maiúsculas de minúsculas e são reservadas; o conjunto
  reservado inclui `PARAMETER`, `WITH`, `SELECT`, `FROM`, `WHERE`, `GROUP`, `HAVING`, `REPORT`,
  `ORDER`, `ASC`, `DESC`, `NULLS`, as palavras de junção, operadores, palavras literais,
  `CASE`/`WHEN`/`THEN`/`ELSE`/`END`, `COALESCE` e os nomes de agregação. Uma palavra reservada
  usada como nome é delimitada por aspas duplas.
- Um identificador sem aspas corresponde a `[A-Za-z_][A-Za-z_0-9]*`. Um identificador entre aspas
  duplas duplica uma aspa embutida e denota a sequência decodificada exata; não pode ser vazio nem
  conter NUL, CR ou LF. A correspondência de nomes sem aspas não diferencia maiúsculas de
  minúsculas em ASCII; nomes entre aspas correspondem exatamente.
- Strings são delimitadas por aspas simples e duplicam uma aspa embutida; NUL é proibido.
  Inteiros são dígitos ASCII; decimais são dígitos ASCII com uma parte fracionária; não há
  expoente.
- Um programa que começa com `MADQL 1;` ou outro cabeçalho de versão é recusado com
  `E_VERSION` (`MADQL has no version header; start directly with SELECT, WITH or
  PARAMETER.`). Apenas uma instrução é permitida.
- `PARAMETER name TYPE [NULL];` declara um parâmetro em tempo de execução tipado, em ordem;
  `:name` o referencia. Os tipos são `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`,
  `TIME`, `TIMESTAMP` e `TIMESTAMPTZ`. Declarações duplicadas são `E_DUPLICATE`.
- Definições `WITH` e tabelas derivadas têm escopo léxico, devem ser nomeadas e referenciadas
  por alias, e podem ser compartilhadas por vários pais; nós compartilhados executam uma vez
  por atualização. Nomes duplicados, referências desconhecidas e ciclos são `E_DUPLICATE`,
  `E_REFERENCE` e `E_CYCLE`.
- Uma relação de tabela usa um caminho qualificado `<source>.<table>` (componentes
  qualificadores adicionais são preservados). Uma relação derivada exige um alias. As junções
  suportam `INNER`, `LEFT`, `RIGHT` e `FULL` com `OUTER` opcional e uma expressão `ON`
  booleana arbitrária; junções `NATURAL` e `CROSS` não são suportadas (`E_SYNTAX`). Uma
  relação entre parênteses preserva o agrupamento e os parênteses explícitos.
- Expressões suportam aritmética (`+`, `-`, `*`, `/`, sinais unários), comparações, `IS [NOT]
  NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`, `OR`, `NOT`, `COALESCE` com pelo
  menos dois argumentos, `CASE WHEN ... THEN ... ELSE ... END` (um `ELSE` é obrigatório),
  literais tipados (`NULL`, `TRUE`, `FALSE`, string, inteiro, decimal, `DATE`, `TIME`,
  `TIMESTAMP`, `TIMESTAMPTZ`) e agregações `COUNT(*)`, `COUNT([DISTINCT] expr)`,
  `SUM`/`MIN`/`MAX`/`AVG` (com `DISTINCT` opcional). Chamadas de funções gerais são
  `E_SYNTAX`.
- `REPORT GROUP BY` aceita chaves de ordenação (um caminho de campo com `ASC`/`DESC` opcional e
  `NULLS FIRST`/`NULLS LAST`); é metadado de apresentação e não realiza agrupamento relacional.
  `ORDER BY` controla a ordem das linhas do resultado. `GROUP BY` com agregações realiza
  agrupamento relacional; `HAVING` filtra grupos.
- `COUNT(*)` conta linhas; `COUNT(field)` conta entradas não NULL; `SUM` e `AVG` retornam
  decimais exatos; `MIN` e `MAX` mantêm o tipo do operando; `COUNT` retorna um inteiro. Entradas
  NULL são ignoradas por agregações e um grupo inteiramente NULL retorna NULL. `AVG` arredonda
  para seis casas decimais. Agregação e agrupamento são avaliados localmente com aritmética
  decimal exata depois que as entradas são materializadas: uma entrada com mais de 38 dígitos
  significativos, um valor não numérico em uma agregação numérica, um resultado não
  representável ou overflow, um valor não finito, ou um valor que não cabe em seu tipo de saída
  falha com `E_UNREPRESENTABLE`. A escala decimal declarada de uma coluna SQLite faz parte de
  seu valor (`NUMERIC(12,2)` retorna `"40.00"`). A ordenação decimal usa comparação numérica,
  então `10` ordena depois de `9`.

**Semântica de comparação local.** Uma junção ou predicado compositor/local compara valores
SQLite materializados. A igualdade de texto é igualdade exata de ponto de código Unicode
(`BINARY` do SQLite), independente das colações da origem. Ambos os operandos devem ser
inteiro/booleano ou ambos devem ser texto/data/hora/timestamp; um operando decimal exato, de
ponto flutuante ou binário é `E_TYPE` porque o SQLite não consegue compará-lo sem perda, e
tipos incompatíveis também são `E_TYPE`. Uma junção ou predicado de folha segue a comparação
do driver da sua origem; consultas numéricas SQLite são rebaixadas para materialização local
para que predicados e ordenação de Number legado sigam o caminho local. O MySQL não tem
`FULL JOIN`; a execução o rejeita com `E_UNSUPPORTED`. O verificador avisa que uma chave de
junção não tem unicidade provada e que leituras de várias origens são independentes, não uma
transação.

Os diagnósticos da linguagem usam `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`,
`E_GENERATION`, `E_STALE` e `E_CANCELLED`. Um diagnóstico de sintaxe ou semântica carrega um
span de bytes UTF-8 com base zero e fim exclusivo quando conhecido. As superfícies de autoria
da CLI adicionam `E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT` e `E_INTERNAL`.
Os códigos de saída pertencem a [`cli-spec.md`](cli-spec.html); neste arquivo, falhas de
validação ou de perfil saem com 6, conflitos de destino ou `--if-match` saem com 7, erros de
uso saem com 1, e uma falha de autoanálise do emit sai com 9.

### 0.2 Projeção independente de layout (autônomo)

O perfil autônomo implementa projeção independente de layout: a lista de saída explícita de
uma consulta, não um layout de relatório, determina o que ela expõe. Uma folha expõe
exatamente os campos listados, sob suas chaves de saída, em ordem; uma consulta compositora
expõe suas saídas ordenadas. Campos necessários apenas para junções, filtros ou agrupamento
são lidos internamente mas não fazem parte do resultado público. `SELECT *` exige metadados
de catálogo: `check` offline o recusa com `E_UNSUPPORTED`, enquanto `run` ou
`--live`/`--snapshot` o vincula contra o catálogo. `check`/`run` analisam a gramática,
símbolos, referências, saídas e vinculações (e campos/tipos físicos somente com `--live` ou
um snapshot).

O perfil de documento moderno persiste as mesmas saídas públicas ordenadas explícitas como
revisão 5 (§2.2). O perfil de edição legado `MADQL 1;` ainda exige que todo campo de esquema
capturado seja listado explicitamente e os armazena todos como campos da consulta folha do
documento; essa regra legada é descrita na §2.2.1 e nas §4–§5.

### 0.3 Situação e histórico

A primeira proposta presumia que uma folha tinha uma lista `SELECT` armazenada. O armazenamento
legado não tinha: o `SELECT` gerado de uma folha era guiado por campos ativos, e o perfil de
edição legado exige que um programa de folha nomeie todo campo armazenado. A Etapa 3C
adiciona a extensão de revisão 5 que armazena saídas públicas ordenadas explícitas, campos
internos ocultos, expressões, junções, agrupamento, ordenação, chaves de grupo de relatório e
declarações de parâmetros para documentos modernos; `madql save|emit|apply` e
`check --for-save` agora usam esse caminho para texto moderno candidato 2 enquanto mantêm o
caminho legado `MADQL 1;` para documentos existentes.

| Capacidade | Master atual | Notas |
| --- | --- | --- |
| Análise/verificação/execução autônoma | **Implementada** | `run`/`check`/`plan`, aliases `madql`, `demo`; gramática candidato 2 |
| Vinculação e autorização de origem autônoma | **Implementada** | arquivo de vinculações ou `--against`; modos de credencial separados |
| Parâmetros tipados autônomos, orçamentos e decimais exatos | **Implementada** | `--param`/`--params`, `--max-rows`/`--max-bytes`/`--max-temp-bytes`, materialização local |
| Persistência de documento moderno | **Implementada (revisão 5)** | `madql save`, contêiner 1.1 `madql-definition`, tabelas de definição normalizadas e identidades de ponte |
| Emit/apply/check de documento moderno | **Implementada** | emissão canônica, correspondência semântica de saídas, preservação de layout, `check --for-save` com snapshot/ao vivo |
| Parâmetros de documento e identidade de publicação | **Implementada** | `refresh`/`export --param/--params`; digest da declaração e impressão digital do valor com chave no recibo versão 2 |
| Perfil de edição legado `MADQL 1;` | **Implementado, estreito** | `madql save|emit|apply`, `check --for-save`; uma tabela por folha, todos os campos, predicados e uma ordenação; veja §4–§6 |
| Versão estável pública `v0.8.0` | **Não incluído** | nenhum MADQL nem comandos de autoria na versão marcada |

O objetivo de longo prazo não mudou: definir uma consulta multifonte que possa ser entendida e
usada sem um layout de relatório. Os perfis autônomo e de documento moderno o entregam hoje; o
perfil legado permanece apenas como o limite temporário `MADQL 1;`.

---

## 1. O que o MADQL é, e o que ele não é

O MADQL tem três perfis operacionais, todos implementados no `master` atual. O **perfil
autônomo** (§0) define suas próprias consultas; os nomes de origem são vinculados pelo
chamador a origens de dados configuradas, e saídas explícitas determinam o resultado; nenhum
`.mad`, grafo de relatório ou layout é necessário. O **perfil de documento moderno** (§2–§3)
persiste um programa moderno candidato 2 em um documento `.mad` de revisão 5, emite texto
canônico a partir da estrutura armazenada, aplica edições compatíveis preservando a identidade
do layout e executa a definição armazenada na atualização com parâmetros tipados. O **perfil
de edição legado** (§4–§6) permanece a projeção textual temporária do grafo de consulta
histórico `MADQL 1;`: uma tabela por folha com todo campo capturado, predicados opcionais e
uma ordenação, e uma consulta compositora unindo consultas filhas armazenadas por igualdade.
Os comandos de documento atuais são `madql save`, `madql emit`, `madql apply` e
`check --for-save`.

| Questão | Dono |
| --- | --- |
| Gramática alvo, referências de origem, projeção, semântica estática, texto canônico, forma do resultado | este arquivo |
| Execução autônoma, vinculações de origem, autorização, credenciais, envelopes de saída, intercâmbio de layout | [`cli.md`](cli.html) e [`cli-spec.md`](cli-spec.html) |
| Mapeamento para o grafo de consulta e regras de preservação dos perfis de documento | este arquivo |
| Traduzir um `SELECT` colado em uma consulta | [`sql-entry.md`](sql-entry.html) |
| Formato do documento e do store, identidade da linha de consulta, linhas de layout, extensão de revisão 5 | [a especificação do formato `.mad`](../README.html), `MAD/Source/rptq/store/MADStoreSchema.m` e `MAD/Source/MADQL/MADQLDocumentPersistence.h` |

Três regras valem em todo perfil:

1. **Nenhum segredo ou endpoint está no programa.** No perfil autônomo o chamador vincula
   um nome lógico de origem a uma origem configurada e fornece autorização. Nos perfis de
   documento o símbolo de origem nomeia uma linha `RptqDatabase` armazenada (ou uma origem do
   arquivo de vinculações para `save`); o documento registra endpoints não secretos, nunca
   credenciais. O programa nunca carrega host, porta, banco de dados, nome de usuário, senha ou
   string de conexão.
2. **Nenhum layout está no programa.** Programas autônomos não têm nenhum. Os perfis de
   documento preservam o layout, vinculam elementos de layout a campos de saída públicos
   estáveis e nunca expressam layout no texto do programa; `save` gera um layout de tabela e o
   intercâmbio de layout é uma superfície separada da CLI.
3. **As saídas são assunto do programa.** Programas modernos exigem saídas explícitas, e elas
   determinam as colunas públicas persistidas do resultado; campos usados apenas para junções,
   filtros, agrupamento ou ordenação permanecem privados. O perfil legado `MADQL 1;` mantém sua
   regra mais estreita de folha com todos os campos capturados.

Os perfis de documento preservam a identidade das consultas, o layout, os grupos, as origens e
os metadados. `save` cria um novo documento; `apply` grava um novo arquivo e nunca edita sua
entrada no lugar.

### 1.1 Perfis implementados

| Capacidade | Perfil autônomo | Perfil de documento moderno | Perfil de edição legado `MADQL 1;` |
| --- | --- | --- | --- |
| Documento base | Opcional; nenhum necessário | Criado por `save`; exigido por `emit`/`apply` | Exigido por `emit`/`apply`; `save` cria um |
| Vinculação de origem | O chamador vincula nomes lógicos a origens configuradas | Símbolos de origem lógicos persistidos em `RptqMADQLSource`; endpoints não secretos nas linhas `RptqDatabase` existentes | Símbolos de origem derivados dos nomes de folha ou do radical do documento |
| Autorização | O chamador fornece credenciais fora do texto | O chamador fornece credenciais na atualização; `emit`/`apply` são offline | O chamador fornece credenciais apenas para captura ao vivo; `emit`/`apply` offline |
| Projeção de folha | Saídas ordenadas explícitas | Saídas públicas ordenadas explícitas; campos privados ocultos; `SELECT *` vinculado contra o catálogo | Lista explícita de todo campo de esquema capturado; chaves padrão são nomes de campo |
| Expressões, junções, agrupamento | Gramática candidato 2 completa | Árvores persistidas de expressão/junção/relação/grupo/ordem | Predicados sobre campos e valores literais; junções de igualdade única; agregações/`GROUP BY` recusados |
| Parâmetros | Parâmetros tipados declarados em `run`/`check`/`plan` | Declarações persistidas em `RptqMADQLParameter`; fornecidas em `refresh`/`export`; sem padrões | Sem declarações de parâmetros no documento; o `check --for-save` legado recusa `--param`/`--params` com `E_UNSUPPORTED` |
| Esquema de resultado | Definido pelo programa | Saídas públicas da raiz; `describe`/`query`/`validate` informam o driver `madql` | Campos do documento ativos mais exigidos |
| Persistência | Somente texto | Tabelas normalizadas de revisão 5 mais texto canônico/digest | Linhas legadas do grafo de consulta |
| Apply | Não aplicável | Correspondência semântica de saídas; edições de alias/reordenação/predicado/junção/ordem preservam layout e identidades de campo | Substitui predicados e uma ordenação; mudanças estruturais recusadas |

O compilador de entrada SQL existente não é usado por `madql save`/`emit`/`apply`: a entrada
SQL substitui uma consulta por apagar-e-recrear e pode deixar referências de layout órfãs. O
perfil de documento moderno usa a extensão de revisão 5 mais linhas de ponte estáveis de
consulta/campo; o perfil legado usa as fábricas do grafo de consulta, preserva a identidade de
campo existente e recusa uma mudança estrutural (`E_UNSUPPORTED`) em vez de recriar uma
consulta.

---

## 2. Representação e projeção do documento

### 2.1 A definição armazenada e o grafo de consulta

Um documento legado armazena um grafo de linhas `RptqQuery`. Cada consulta possui zero ou mais
linhas `RptqQueryTable` (uma `RptqDatabaseSchemaTable` ou uma `upstreamQuery`), uma
`RptqQueryField` por campo de esquema, `RptqQueryLinks`, linhas `RptqQueryPredicate` unidas
por AND, linhas `RptqQueryGroup` (campo, direção, peso e seções de grupo de relatório), e
`sqlSourceText`/`override`/`overrideText`/`cachedText`. Essas entidades e colunas estão
declaradas em `MAD/Source/rptq/store/MADStoreSchema.m`; os tipos de junção estão em
`MAD/Source/MADQueryLinkType.h` e os operadores de predicado em `MAD/Source/MADPredicateOperator.h`.

Um **documento MADQL moderno de revisão 5** mantém esse armazenamento portável e adiciona as
tabelas normalizadas de extensão `RptqMADQL*`. `RptqMADQLProgram` tem uma linha marcadora com
`formatVersion` (1), `languageVersion` (1), `definitionDigest` (`sha256:` mais 64 dígitos
hexadecimais minúsculos do texto canônico), `rootNodeID` e texto canônico retido. A árvore
normalizada armazena símbolos ordenados `RptqMADQLSource` (cada um apontando para uma linha
`RptqDatabase` não secreta), declarações `RptqMADQLParameter`, linhas `RptqMADQLQueryNode` com
IDs de nó estáveis (`q0`, `q1`, … na ordem da origem) e escopo léxico, `RptqMADQLSelectItem`,
`RptqMADQLRelation` (árvores de tabela/derivada/junção com tipos de junção explícitos,
expressões `ON` e parênteses), `RptqMADQLExpression`/`ExpressionArgument` e
`RptqMADQLNamePath`, e `RptqMADQLOrderKey` (separando o `ORDER BY` de linhas do
`REPORT GROUP BY`). `RptqMADQLOutput` mapeia as saídas públicas ordenadas de cada nó para
linhas de ponte estáveis `RptqQueryField`; cada nó de consulta também tem uma linha de ponte
`RptqQuery`. As linhas estruturadas são autoritativas; o texto canônico é secundário,
regenerado a partir das linhas e verificado contra o texto retido e o digest a cada leitura.
Nenhuma credencial, valor de parâmetro em tempo de execução, padrão ou linha de resultado é
armazenado.

O contêiner grava o cabeçalho menor 1 e `requirements.plist` declarando `madql-definition` e
`query-composition` (veja o [capítulo do contêiner](../02-container.html)); um leitor mais
antigo o recusa antes de abrir o store. Abrir, validar ou emitir nunca regrava o arquivo
compactado. Uma definição danificada, parcial, ausente, duplicada, de versão desconhecida ou
divergente falha com `MADStoreErrorInvalidMADQLDefinition` e `reason`
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, erros de
dangling/ciclo/mapeamento); não há fallback para o grafo de consulta legado.

### 2.2 Saídas de folha, campos ativos e projeções armazenadas

Uma consulta folha legada não tem lista `SELECT` armazenada. Seu `SELECT` gerado é o conjunto
de campos que os elementos de dados, elementos de agregação, elementos de código de barras,
links, grupos e consumidores a jusante do relatório exigem — `MADQueryActiveQueryFields` — e
os nomes de coluna são aliases gerados `"<queryAlias>"."<schemaField>"`, ordenados pelo alias
(`MADQuerySelectExpressionActiveFields`). A forma com todos os campos é uma prévia do designer;
a atualização usa o conjunto ativo. As colunas `outputKey`/`outputIndex` existem em toda linha
de campo, mas o compilador de folha legado as ignora. Uma consulta compositora legada usa
`orderedOutputFieldsWithError:` (campos com um `outputKey` não vazio ordenados por
`outputIndex`).

Um nó de consulta moderno de revisão 5 armazena `projectionMode = 1` (saídas públicas
explícitas). Suas linhas ordenadas `RptqMADQLOutput` definem as colunas públicas do resultado
na ordem escrita, com chaves estáveis; vinculações e linhas `RptqMADQLSelectItem` preservam
aliases e a ordem de projeção. Campos usados apenas em junções, filtros, agrupamento,
ordenação ou saídas filhas permanecem saídas internas do nó (campos privados/ocultos) e nunca
são expostos como saídas da raiz ou campos de layout a menos que explicitamente selecionados.
Elementos de layout, grupos, ordenações, links, predicados e fórmulas vinculam-se à identidade
estável de `RptqQueryField` da saída pública da raiz; um elemento não pode vincular-se a um
campo oculto ou interno. Uma raiz sem saídas públicas é inválida.

#### 2.2.1 Projeção de folha em MADQL 1

O perfil legado `MADQL 1;` não aceita `SELECT *`: o analisador o rejeita com `E_UNSUPPORTED`.
Ele exige que um programa de folha liste todo campo de esquema capturado exatamente uma vez, em
qualquer ordem; `save` armazena uma `RptqQueryField` por campo de esquema e `emit` os escreve
em ordem canônica de nome de campo. As colunas em tempo de execução de um documento legado
salvo continuam sendo os campos ativos mais exigidos da §2.2, não a ordem escrita do programa: o
layout de tabela gerado vincula os campos de saída da esquerda para a direita na ordem de saída
do programa, e a atualização seleciona os campos que o layout, links, grupos e pais exigem. Um
alias de saída de folha é recusado com `E_UNREPRESENTABLE` por `save`, `check --for-save` com um
snapshot, `apply` e `emit`.

Programas modernos candidato 2 podem usar `SELECT *` (resolvido contra o catálogo e armazenado
como o item estrela, nunca expandido em colunas ocultas), aliases de saída explícitos,
projeções de subconjunto, saídas ordenadas, expressões, `DISTINCT`, agrupamento e relações
`WITH`/derivadas dinâmicas. `madql save` persiste essas saídas como a projeção pública;
`madql apply` casa saídas por identidade semântica em vez de apenas por ordinal.

#### 2.2.2 Uma folha com layout, grupo e exigência de pai

Tome uma folha legada `Customer` com campos `CustomerID`, `CompanyName`, `City`, `Phone` e
`Country`; seu layout exibe `CompanyName`, a consulta agrupa por `City`, e um pai compositor une
por `CustomerID`. A engine seleciona `CompanyName` (elemento), `City` (grupo) e `CustomerID`
(campo exigido pelo pai), produzindo aliases gerados `"Customer0"."City"`,
`"Customer0"."CompanyName"` e `"Customer0"."CustomerID"`, ordenados pelo alias completo. `Phone`
e `Country` não estão ativos. Adicionar um rótulo `Phone` o acrescenta ao conjunto ativo;
remover referências elimina campos a menos que outro elemento, link, grupo ou pai os exija. Sem
layout, grupo, link ou exigência de pai o conjunto ativo fica vazio e a atualização legada
falha com o código 5774. Em um documento moderno de revisão 5 o layout vincula-se apenas às
saídas públicas explícitas; adicionar uma saída exige edição do programa e reaplicação, e uma
saída referenciada pelo layout não pode ser removida.

#### 2.2.3 Os modos de seleção de campos

| Modo | O que é selecionado | Onde é usado | Endereçável por um consumidor |
| --- | --- | --- | --- |
| Ativos mais exigidos (atualização legada) | Elementos, links, grupos e campos exigidos a jusante | `MADQueryFull` com `onlyActiveFields:YES`; atualização legada | Toda coluna selecionada no resultado da folha |
| Todos os campos | Todo campo de toda tabela de consulta | Prévia do designer; fallback de `query` do `serve`; `SQLOnlyActiveFields:NO` | Não; não é o resultado da atualização |
| Saídas públicas ordenadas explícitas (autônomo e revisão 5) | Saídas públicas; campos internos/privados permanecem ocultos | Executor autônomo; atualização, layout e exportação de documentos modernos | Somente as saídas públicas |

#### 2.2.4 Encontrando o esquema efetivo

As colunas efetivas de uma folha legada dependem do contexto do documento: seus elementos de
layout, links, grupos e os campos exigidos pelo pai. As colunas públicas de um nó de revisão 5
são suas saídas ordenadas armazenadas.

| Superfície | O que informa | É o esquema efetivo? |
| --- | --- | --- |
| `mad describe` de execução única | As colunas/chaves de saída de campos ativos compilados de uma folha legada; as saídas públicas ordenadas de um nó compositor ou de revisão 5; um documento de revisão 5 informa `driver: "madql"` | Sim para as saídas públicas de um nó de revisão 5/compositor; a saída de folha legada é a projeção ativa, não o esquema de resultado retido |
| `describe` do `serve` com `query` | Todo campo por tabela de uma folha sob chaves de alias armazenadas, ou as saídas ordenadas de um nó compositor; funciona antes da atualização | Não para uma folha; é a lista de campos candidatos, não as colunas do resultado |
| `layout-model --query N` | Seções, elementos, vinculações de campo | Não; mostra quais campos o layout seleciona |
| `node-result --query N` | As `columns` e `rows` reais do resultado retido | Sim, após uma atualização; autoritativo para uma folha e um nó |
| `export --query N --format json` | As colunas e linhas reais do nó | Sim; `json-report` é somente raiz |
| `mad query` de execução única | SQL gerado para uma consulta legada/composição; texto MADQL canônico com `driver: "madql"` para um documento de revisão 5 | O SQL ou o programa canônico, não um esquema |
| `query` do `serve` | SQL de todos os campos primeiro, fallback de SQL ativo | Não; o fallback é uma prévia, não a consulta de atualização |

O `mad describe` de execução única deriva as colunas da folha legada da consulta de campos
ativos compilada e informa chaves de alias de consulta geradas; o `describe` do `serve` informa
todo campo das tabelas de consulta da folha usando chaves de alias armazenadas. Um documento de
revisão 5 informa `driver: "madql"` com suas saídas públicas ordenadas e omite tabelas de saída
sintéticas de `tables`; `mad validate` valida a definição armazenada (marcador, versão, digest,
árvore, ponte e texto canônico) e com `--live` a vincula contra o catálogo ativo. `mad query` em
um documento de revisão 5 imprime o texto MADQL canônico e inclui o grafo de ponte em `--json`.
`mad inspect` lista as linhas de ponte de consulta armazenadas para um documento de revisão 5 e
nunca regrava o arquivo compactado. `node-result` ou uma exportação de nó continua sendo a
leitura autoritativa das colunas e ordem reais do resultado.

#### 2.2.5 O contrato de esquema público (implementado para a revisão 5)

A revisão 5 resolve a questão anterior do esquema público para documentos modernos. Todo nó
armazena o modo de projeção 1: suas saídas públicas ordenadas são as únicas colunas visíveis
externamente; campos internos, chaves de junção, expressões de filtro/grupo/ordenação e saídas
filhas são estado privado do nó e não são expostos na raiz a menos que selecionados. Documentos
legados de revisão 2–4 mantêm o comportamento ativo-mais-exigido inalterado e nunca são
migrados implicitamente.

| Design | Esquema público | Chaves de junção | Status |
| --- | --- | --- | --- |
| A. Somente saídas | Campos `outputKey` na ordem de `outputIndex` | Uma chave de junção do pai deve ser uma saída | Superado por B para a revisão 5 |
| B. Saídas mais chaves ocultas | Saídas públicas explícitas mais campos internos/privados | Campos privados podem ser usados pelo nó mas não são expostos para fora | Implementado para documentos modernos de revisão 5 (modo de projeção 1) |
| C. Ativos mais exigidos | Todo o resultado ativo-mais-exigido | Qualquer campo de esquema | Retido para documentos legados de revisão 2–4 |

### 2.3 Aliases de tabela, origens e nomes de entrada

Uma `RptqQueryTable` legada carrega um alias armazenado; a entrada SQL calcula aliases e o SQL
gerado usa um alias de consulta separado carregando o índice. O perfil de edição legado aceita
um alias `AS` opcional em cada entrada, armazena-o e o emite; o alias de entrada de uma folha
tem como padrão seu nome de tabela. `apply` exige que o nome de tabela e o alias de um programa
de folha legado sejam iguais aos valores armazenados e recusa mudanças. Programas modernos
persistem símbolos de origem lógicos em `RptqMADQLSource` independentemente de nomes e aliases de
consulta; vários símbolos de origem podem resolver para uma linha `RptqDatabase` (por exemplo
`employees` e `periods` compartilhando um arquivo SQLite), e caminhos de tabela qualificados
são persistidos em `RptqMADQLNamePath` com componentes decodificados e flags de aspas. Símbolos
de origem, vinculações de tabela física e a estrutura raiz/aninhada são estruturais no `apply`
moderno: adicioná-los, removê-los ou revinculá-los é recusado com `E_UNSUPPORTED`
(`source_binding_change`/`structural_change`).

As entradas de uma consulta moderna são caminhos de tabela (`<source>.<table> [AS alias]`),
tabelas derivadas (`(query) AS alias`) ou nomes `WITH`; as referências são qualificadas por
alias e devem resolver dentro do escopo léxico. Aliases de entrada são únicos dentro de uma
consulta; aliases duplicados são `E_DUPLICATE`/`E_SYNTAX` conforme o caso. A impressora canônica
sempre emite um alias `AS` explícito para relações de tabela e relações derivadas.

### 2.4 Junções e predicados

O store legado guarda links com `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT
OUTER` e `FULL OUTER`. No perfil de edição legado o programa aceita apenas `INNER`, `LEFT`,
`RIGHT` e `FULL`, cada um com uma igualdade `ON` (`OUTER` opcional); outras palavras de junção
são erros de sintaxe. `INNER` e `EQUI` armazenados são lidos como junções internas; links
`NATURAL` e `CROSS` armazenados são recusados (`E_UNREPRESENTABLE`) em vez de silenciosamente
emitidos como `INNER JOIN`. Uma folha legada lê exatamente uma tabela e não tem junções; uma
consulta compositora conecta cada entrada com uma igualdade.

Um predicado legado tem um operador (`=`, `<>`, `>`, `>=`, `<`, `<=`), um campo à esquerda e um
campo ou string de valor armazenado à direita; os predicados são unidos por AND na ordem escrita.
Não há `OR`, `IN`, `LIKE`, `BETWEEN`, função, subconsulta, `NOT`, `IS NULL` nem literal `NULL`
na gramática legada. Um literal de string contendo uma barra invertida é `E_UNREPRESENTABLE`. O
predicado armazenado mantém apenas a string decodificada; a emissão escolhe as aspas a partir do
tipo de driver do campo à esquerda. Um valor comparado a um campo à esquerda de tipo numérico
deve ser um literal numérico SQL seguro (`[+-]?` dígitos ASCII com ponto decimal opcional; sem
espaços, expoentes, aspas ou sintaxe SQL); caso contrário save/check/apply/emit recusam com
`E_UNREPRESENTABLE` em vez de injetá-lo sem aspas. Campos à esquerda não numéricos sempre emitem
um literal entre aspas simples, mesmo quando o valor parece numérico. Um valor à esquerda é
recusado (`E_UNREPRESENTABLE`).

Programas modernos de revisão 5 armazenam árvores de expressão completas: relações de junção com
`INNER`, `LEFT`, `RIGHT`, `FULL` (com `OUTER` opcional), expressões `ON` arbitrárias, árvores de
junção entre parênteses e alias explícito por relação; predicados e expressões preservam tipo de
literal, texto inteiro/decimal e escala exata, booleano, `NULL`, tipo de literal temporal e
texto de fuso horário, operadores, ramos `CASE`, argumentos `COALESCE`, agregações (com
`DISTINCT` e `*`) e referências de parâmetro. Junções `NATURAL` e `CROSS` não estão na gramática
moderna (`E_SYNTAX`). A emissão canônica imprime `AS` explícito, junções inequívocas,
parênteses necessários e grafia exata de literais; a estrutura, não o texto, é autoritativa.
Comparações locais usam a semântica da §0.1.1; o MySQL rejeita `FULL JOIN` com `E_UNSUPPORTED`.

### 2.5 Grupos são apresentação além de definição

Uma `RptqQueryGroup` legada é tanto uma chave de ordenação no nível da consulta quanto a dona
das seções de cabeçalho/rodapé de grupo de relatório. O gerador de SQL legado nunca emite
`GROUP BY`; agrupamento e agregação são calculados sobre a tabela SQLite materializada. O perfil
de edição legado recusa `GROUP BY` e saídas agregadas em um programa com `E_UNREPRESENTABLE`
("use layout group bands"); `emit` omite grupos e `apply` preserva todo grupo e suas seções.

Programas modernos distinguem três cláusulas que são armazenadas e emitidas separadamente:
`GROUP BY` relacional (com `HAVING` opcional e saídas agregadas) reduz linhas no resultado
materializado; `REPORT GROUP BY` é metadado de apresentação persistido para chaves de grupo de
relatório (chaves de ordem, não uma cláusula de agrupamento agregado) e é preservado em
emit/apply; `ORDER BY` controla a ordem das linhas do resultado persistido, incluindo direção e
`NULLS FIRST`/`LAST` (a emissão canônica escreve `ASC`/`DESC` e apenas `NULLS FIRST` quando
explícito; `NULLS LAST` é o padrão e é omitido). A ordenação de linhas e as chaves de grupo de
relatório permanecem distintas; uma chave `REPORT GROUP BY` não implica agrupamento relacional
nem sobrepõe `ORDER BY`. O agrupamento de apresentação do relatório e os elementos de agregação
continuam executando sobre o resultado materializado.

### 2.6 Composição e relatórios por nó

Todo nó de uma composição é um relatório completo com sua própria consulta e layout; a raiz é o
nó padrão do documento, não o único relatório ([Relatórios de Composição](../composition.html)).
Um nó não raiz que não está a montante da raiz continua sendo um relatório legal e visualizável.
Um nó pode ser consumido por mais de uma consulta e em qualquer profundidade finita; o grafo deve
ser acíclico. Documentos modernos de revisão 5 armazenam nós intermediários/`WITH`
compartilhados uma vez, com chave por ID de nó estável, e os executam uma vez por atualização.
`madql emit` imprime a definição estruturada armazenada; `madql apply` recusa adicionar, remover
ou reordenar blocos de consulta, definições `WITH` ou relações derivadas (`structural_change`),
enquanto preserva nós intocados e suas identidades de ponte/layout.

---

## 3. Persistência de documentos e perfil de autoria

O perfil de documento moderno é implementado no `master` atual por `check --for-save`,
`madql save`, `madql emit` e `madql apply`, apoiados por `MADQLDocumentPersistence`,
`MADQLDocumentAuthoring`, `MADQLDocumentRefresh` e a extensão de store de revisão 5. O texto do
programa não contém ids de store nem a palavra-chave `ID`: origens, consultas e saídas são
nomeadas por símbolos e aliases locais ao programa. `save` aloca identidades de store e grava um
novo documento de revisão 5; `emit` lê um documento existente; `apply` grava um novo documento a
partir de uma base.

### 3.1 Exemplos de programa

Um programa moderno de origem única salvo em `sales.mad` é:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
```

`madql emit sales.mad` regenera o texto canônico a partir da estrutura armazenada:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

A impressora canônica usa indentação de quatro espaços, expande listas `SELECT` com vários itens
e `ORDER BY` de chave única um item/chave por linha, escreve aliases `AS` explícitos, palavras-
chave em maiúsculas e todos os identificadores entre aspas somente quando necessário; termina
com um ponto e vírgula e um LF final e nunca inclui comentários, spans ou espaços em branco da
entrada. Ela emite declarações `PARAMETER` primeiro, na ordem de declaração; `GROUP BY`,
`HAVING`, `REPORT GROUP BY` e `ORDER BY` aparecem nessa ordem; as junções imprimem `INNER JOIN`/
`LEFT OUTER JOIN`/`RIGHT OUTER JOIN`/`FULL OUTER JOIN`; literais preservam a grafia exata de
inteiro/decimal e palavras-chave temporais (strings `DATE`/`TIME`/`TIMESTAMP`/`TIMESTAMPTZ`
ficam entre aspas simples). Reanalisar o texto canônico e emiti-lo novamente é idêntico byte a
byte.

Um programa parametrizado salvo e atualizado a partir da linha de comando:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

A definição armazenada preserva ordem de declaração, tipos e precisão/escala/anulabilidade;
valores em tempo de execução nunca são armazenados. `mad refresh parameter.mad --param
minimum=1` vincula e valida o valor antes de credenciais ou conexões com origem; `mad export
parameter.mad --format csv --param minimum=1 --out rows.csv` faz o mesmo para uma exportação ao
vivo. Omitir um parâmetro declarado, fornecer um valor desconhecido ou duplicado, uma divergência
de tipo, um nulo para uma declaração não nula, ou um decimal fora de sua precisão/escala falha
antes de qualquer origem ser aberta; a publicação anterior é preservada.

O perfil de edição legado `MADQL 1;` permanece disponível para documentos legados. Sua forma
estreita é mostrada nas §4–§6: uma folha lista todo campo de esquema capturado, predicados
comparam um campo com um valor ou campo, e consultas compositoras unem filhos por igualdade.

### 3.2 Escopo e limites de representabilidade

A representabilidade de documento moderno (revisão 5) cobre as construções candidato 2 admitidas
pela §0.1.1 e persistidas pela extensão normalizada: declarações e referências `PARAMETER`;
consultas derivadas `WITH`/aninhadas e nós compartilhados; saídas públicas ordenadas, aliases,
`SELECT *`, `DISTINCT`; expressões, `CASE`, `COALESCE`, agregações, `GROUP BY`, `HAVING`,
`REPORT GROUP BY`; literais tipados; junções `INNER`/`LEFT`/`RIGHT`/`FULL` com `ON` arbitrário;
`ORDER BY` com `NULLS FIRST`/`LAST`; e múltiplos símbolos de origem. `save` exige vinculações de
origem e um esquema de `--snapshot` ou captura ao vivo; o documento resultante tem contêiner 1.1
com `madql-definition` e `query-composition` e store de revisão 5. A extensão recusa um programa
cujo plano não tem tabela de origem física vinculada (`missing_source`), cuja
expressão/literal/tipo não pode ser representado exatamente, ou cuja estrutura armazenada falha
na vinculação de releitura, em vez de gravar um documento com perdas. `apply` exige um documento
existente de revisão 5 e recusa mudanças de símbolo de origem ou de vinculação física,
adicionar/remover/reordenar blocos de consulta, definições `WITH` ou relações derivadas,
correspondências de saída ambíguas, remoção de uma saída referenciada pelo layout
(`removed_field_referenced` com identificadores dependentes de elemento/grupo/fórmula/ordenação/
link/predicado) e mudanças no tipo ou na escala decimal de uma saída referenciada pelo layout
(`incompatible_type_change`). Elementos de fórmula são texto-fonte armazenado e não são
avaliados nem renderizados por esta compilação: durante o `apply`, referências de saída são
resolvidas a partir dos tokens originais da fórmula contra o escopo de consulta ou layout ao qual
o elemento de fórmula pertence e substituídas simultaneamente quando aliases de saída mudam,
preservando formas de referência repetidas, qualificadas, não qualificadas e citadas/escapadas
entre colchetes, chaves, chaves com cifrão, crases e aspas duplas, enquanto literais, comentários,
legendas, metadados e nós não relacionados ficam inalterados. Uma fórmula cuja sintaxe ou
referência não pode ser resolvida com segurança, ou cujo novo nome não pode ser representado na
forma de token original, é recusada antes da publicação com `E_UNSUPPORTED` e o ID do elemento de
fórmula afetado.

Os valores materializados do cache SQLite seguem uma política de valor exato: valores de ponto
flutuante não finitos, zero negativo em colunas de ponto flutuante tipadas (a afinidade
`REAL`/`NUMERIC` do SQLite normaliza seu sinal), inteiros não integrais ou fora do intervalo,
incluindo estouro de não assinado, decimais exatos malformados ou fora do intervalo, texto que
não pode ser codificado como UTF-8 e blobs além do limite de bytes do SQLite são recusados durante
a vinculação/materialização com `E_UNREPRESENTABLE` em vez de se tornarem `NULL` ou valores
aproximados. Texto vazio, texto com NUL embutido, blobs de zero bytes e `NULL` SQL permanecem
distintos. Uma atualização que falha não publica linhas parciais e preserva a geração anterior.

A representabilidade legada `MADQL 1;` permanece como antes:

| Construção | Resultado | Notas |
| --- | --- | --- |
| Folha lendo não exatamente uma tabela | `E_UNREPRESENTABLE` | Divida em uma consulta por tabela e una em uma consulta compositora |
| Folha omite ou repete um campo capturado | `E_UNREPRESENTABLE` | Campos ausentes são nomeados em ordem ordenada |
| Saída agregada ou `GROUP BY` em uma consulta legada | `E_UNREPRESENTABLE` | Agregações de documento usam elementos de layout e faixas de grupo |
| Mais de uma ordenação | `E_UNREPRESENTABLE` | Uma consulta legada armazenada tem um campo de ordenação |
| Alias de saída de folha | `E_UNREPRESENTABLE` | Uma folha legada expõe seus nomes de campo; use uma projeção compositora |
| Chave de saída duplicada | `E_SYNTAX` | Diagnóstico do perfil de edição |
| Literal de string contendo uma barra invertida | `E_UNREPRESENTABLE` | Valores de predicado legados portáveis não conseguem armazená-lo com segurança |
| Alias de entrada compositor repetido | `E_UNREPRESENTABLE` | Uma consulta compositora legada não consegue auto-unir a mesma entrada |
| Junções compositoras diferentes de entradas menos um | `E_UNREPRESENTABLE` | Uma igualdade por entrada unida |
| Palavras de junção `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | Não estão na gramática de edição legada |
| Aplicar uma mudança estrutural | `E_UNSUPPORTED` | Mudança de tabela, alias, campos, junção, entrada ou vinculação de saída |

Salvar um programa legado cria as linhas de origem, esquema, grafo de consulta, seções
estruturais para nós não raiz e um layout de tabela editável gerado para a raiz: um rótulo de
título de cabeçalho de relatório, cabeçalhos de coluna de cabeçalho de página e campos de dados
de detalhe na ordem de saída do programa raiz. `save` sempre grava `"layout": true`; ele não cria
um relatório sem layout.

---

## 4. Sintaxe concreta para o perfil de edição legado `MADQL 1;`

A gramática moderna é a §0.1.1. Esta seção registra a gramática histórica `MADQL 1;` retida
apenas pelo perfil de edição legado (`MADQLProgram`/`MADQLCheck` e `MADCLIEditingProfile`). Ela
não adiciona palavra-chave `ID` nem produção de identificador de store. Suas palavras-chave
incluem `MADQL`, `SOURCE`, `QUERY`, `ON`, `AS`, `SELECT`, `FROM`, palavras de junção (`INNER`,
`LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`), `WHERE`, `AND`, `GROUP`, `BY`, `ORDER`, `ASC`,
`DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`, `AVG`.

A forma concreta é:

- `MADQL version ;` deve iniciar o programa; uma versão diferente de `1` é `E_VERSION`. Um
  programa moderno `SELECT`/`WITH`/`PARAMETER` não é sintaxe legada: os comandos de autoria o
  encaminham para o caminho moderno, e o próprio analisador legado não o aceita.
- `SOURCE name ;` declara um símbolo de origem; `QUERY name [ON source] AS SELECT ... FROM ...
  [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...];` declara cada consulta; `ROOT name;` nomeia
  a consulta retornada. Uma consulta com `ON` é uma folha lendo tabelas físicas dessa origem;
  uma consulta sem `ON` é compositora sobre símbolos de consulta.
- Entradas aceitam aliases `AS` opcionais; uma junção tem uma igualdade `field = field`;
  predicados comparam um campo à esquerda com um campo, string ou inteiro à direita e são
  unidos por AND; a ordenação tem no máximo uma chave no perfil legado; uma folha deve ser uma
  única consulta, e várias consultas exigem uma raiz compositora. Agregações, `GROUP BY`,
  termos de ordenação além de um, `SELECT *`, expressões, `OR`, `IN`, `LIKE`, `BETWEEN`,
  `DISTINCT`, subconsultas e parâmetros estão fora do perfil ou da gramática legados.
- Nomes entre aspas são delimitados por aspas duplas com aspas duplicadas; strings são
  delimitadas por aspas simples com aspas duplicadas; inteiros são um `-` opcional e dígitos
  ASCII sem expoente. Uma barra invertida em um literal de string é `E_UNREPRESENTABLE`.
- O editor legado rejeita a gramática moderna em tempo de análise; comandos modernos não aceitam
  programas `MADQL 1;` e retornam `E_VERSION`.

---

## 5. Semântica estática do perfil de edição legado

O verificador moderno (`MADQLChecker`/`MADQLBinder`) produz diagnósticos `E_SYNTAX`,
`E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`,
`E_SOURCE`, `E_UNSUPPORTED` e `E_LIMIT` com spans de bytes UTF-8 com base zero e fim exclusivo.
Os diagnósticos do perfil de edição legado vêm de `MADCLIEditingProfile` e usam
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` e `E_SNAPSHOT`, com um objeto de diagnóstico
carregando `code`, `message`, `query` opcional, `field` opcional, `reason` opcional e `span`
(`startByte`/`endByte`, ou `null`). `check --for-save` encaminha programas modernos candidato 2
para o verificador/vinculador compartilhado e valida `saveable` contra um snapshot ou catálogo ao
vivo; programas legados `MADQL 1;` usam as verificações de representabilidade do perfil de
edição.

### 5.1 Namespaces, identidade e pertencimento

1. Um símbolo de origem e um símbolo de consulta são nomes locais ao programa. Cada símbolo de
   consulta deve ser único (`E_SYNTAX` no perfil de edição legado; `E_DUPLICATE` no verificador
   moderno). Símbolos de origem e de consulta são namespaces separados. Programas modernos
   referenciam origens por caminhos de tabela qualificados e nomes derivados/`WITH` por aliases;
   os símbolos de consulta emitidos canonicamente pelo caminho legado são o nome armazenado da
   consulta, `main` para uma única consulta de relatório sem nome, ou `q<queryID>` quando sem
   nome em um documento de várias consultas, com sufixos `_2`, `_3`, … para duplicatas; os
   símbolos de origem legados são o nome da consulta folha em uma composição ou o radical do nome
   de arquivo do documento para um relatório de uma única folha.
2. Nenhum id de store aparece em um programa de perfil de documento. O `apply` legado casa cada
   consulta do programa com uma consulta existente pelo `RptqQuery.name` armazenado (uma única
   folha sem nome, posicionalmente); uma consulta do programa que não casa com nenhuma consulta
   existente é `E_BINDING`. O `apply` moderno casa nós de consulta armazenados estruturalmente e
   por vinculações de origem/tabela; ele não pode criar nem excluir um bloco de consulta ou
   mudar a estrutura raiz/aninhada.
3. O símbolo de origem de uma declaração deve resolver: `save` exige uma vinculação e esquema
   capturado para toda origem usada (a partir de arquivos de snapshot ou captura ao vivo);
   `check --for-save` exige `--bindings` mais `--live` ou `--snapshot`; `apply` exige que o
   documento tenha a origem, ou para um documento moderno o mesmo conjunto de símbolos de origem
   e vinculação de tabela física. Uma origem desconhecida é `E_BINDING`; um snapshot ausente,
   incompleto ou divergente é `E_SNAPSHOT` (ou `E_INPUT` para um arquivo de snapshot ilegível).
4. Nomes `WITH` e aliases derivados modernos têm escopo léxico; nomes duplicados em um escopo
   são `E_DUPLICATE`, referências não resolvidas `E_REFERENCE` e ciclos `E_CYCLE`. Um nó
   compartilhado é armazenado uma vez e reutilizado por todo pai.
5. Referências futuras são legais onde a gramática as permite; a ordem de dependência é resolvida
   antes da execução. Um ciclo é `E_SYNTAX` no perfil legado e `E_CYCLE` no verificador moderno.

### 5.2 Entradas e aliases

1. Em uma consulta moderna, uma relação de tabela é `<source>.<table>` (com componentes extras
   opcionais), uma relação derivada é `(query) AS alias`, e uma referência `WITH`/derivada usa seu
   nome ou alias; o vinculador valida tabelas/campos físicos contra o catálogo e resolve aliases
   lexicalmente. A entrada única de uma folha legada é uma tabela física da origem declarada da
   consulta, resolvida contra o esquema capturado dessa origem; um nome entre aspas corresponde
   exatamente.
2. Em uma consulta compositora legada, toda entrada é um símbolo de consulta declarado que não é
   a própria consulta e não cria um ciclo (`E_BINDING` para um filho não declarado, `E_SYNTAX`
   para um ciclo). Uma entrada de folha e uma entrada de consulta não podem compartilhar uma
   mesma cadeia `FROM`/junção.
3. Um alias de entrada tem como padrão o nome da entrada; um `AS <name>` explícito é armazenado.
   O nome de tabela e o alias de uma folha legada são estruturais no `apply`: mudar qualquer um
   é `E_UNSUPPORTED`. O alias de uma entrada compositora legada deve ser único dentro da
   consulta; um alias repetido é `E_UNREPRESENTABLE`. Aliases modernos devem ser únicos dentro
   de seu escopo.
4. Toda referência de campo é qualificada por um alias de entrada (ou resolvida a partir de um
   escopo de entrada única) quando exigido. Uma referência a um alias fora de escopo é
   `E_BINDING` (legado) ou `E_REFERENCE` (moderno); um campo ausente do esquema ou da lista de
   saída daquela entrada é `E_BINDING` (legado) ou `E_FIELD` (moderno).

### 5.3 Projeção

1. A lista de saída de uma folha legada deve conter todo campo de esquema capturado exatamente
   uma vez. Campos ausentes são `E_UNREPRESENTABLE` nomeando-os em ordem ordenada; selecionar um
   campo mais de uma vez é `E_UNREPRESENTABLE`. Uma saída agregada é `E_UNREPRESENTABLE`.
2. A chave de uma saída de folha legada é seu nome `AS` explícito ou nome de campo; uma chave
   duplicada é `E_SYNTAX`. Um alias de saída de folha é recusado por `save`, `check --for-save`
   com um snapshot, `apply` e `emit` (`E_UNREPRESENTABLE`); a folha armazenada usa nomes de campo
   do esquema.
3. A projeção de uma consulta compositora legada deve ser uma lista de saída não vazia; cada
   saída é `<input>.<childOutputKey> AS <key>` (chave explícita ou chave de saída do filho). O
   alias de entrada e a chave de saída do filho devem resolver (`E_BINDING`); uma chave duplicada
   é `E_SYNTAX`; uma saída agregada é `E_UNREPRESENTABLE`.
4. Um item de seleção moderno é `*`, `name.*` ou uma expressão com alias explícito ou implícito
   opcional. A ordem de saída é a ordem escrita e torna-se as saídas públicas ordenadas do nó e
   as chaves/índices de saída `RptqQueryField`. `SELECT *` é armazenado como o item estrela,
   nunca expandido em colunas ocultas; ele resolve em tempo de vinculação contra o catálogo. Um
   campo usado apenas em uma junção, filtro, grupo, ordenação ou saída filha é interno/privado e
   não é uma saída pública da raiz.
5. O `emit` canônico para uma folha legada ordena campos por nome de campo do esquema, depois
   por identificador de campo de consulta; uma consulta compositora legada ordena saídas por
   `outputIndex`. Um documento moderno emitido preserva a ordem de saída pública armazenada e os
   aliases `AS` explícitos.

### 5.4 Junções

1. Uma folha legada não tem junções: unir duas tabelas em uma folha é `E_UNREPRESENTABLE`. Uma
   consulta compositora legada deve ter uma junção por entrada após a primeira
   (`joins.count + 1 == inputs.count`); caso contrário `E_UNREPRESENTABLE`.
2. Uma junção legada tem exatamente uma igualdade, `left = right`; ambos os lados são campos e
   ambos resolvem para chaves de saída do filho. Os tipos de junção são `INNER`, `LEFT`, `RIGHT`
   e `FULL`; `OUTER` é aceito depois de `LEFT`, `RIGHT` ou `FULL` e omitido pelo `emit` legado.
3. Links armazenados com outros tipos (`EQUI`, `NATURAL`, `CROSS`) estão fora do perfil legado:
   `EQUI` é lido como interno; `NATURAL` e `CROSS` são recusados com `E_UNREPRESENTABLE`, e o
   `emit` legado não os rebaixa para `INNER JOIN`. O grafo deve ser acíclico; ciclos são
   `E_SYNTAX` (legado) ou `E_CYCLE` (moderno).
4. Junções modernas usam a árvore de junção completa com expressões `ON` booleanas arbitrárias e
   parênteses opcionais; `NATURAL` e `CROSS` são `E_SYNTAX`, e o MySQL rejeita `FULL JOIN` na
   execução com `E_UNSUPPORTED`. `apply` recusa mudanças em símbolos de origem, vinculações de
   tabela física e estrutura de bloco de consulta.

### 5.5 Predicados

1. Predicados legados são `field operator (field | literal)`; o campo à esquerda e um campo à
   direita resolvem contra o alias de entrada e o campo de esquema (folha) ou a chave de saída
   do filho (compositor). Um literal é uma string ou número; sua forma armazenada é a string
   decodificada. Um literal de string contendo uma barra invertida é `E_UNREPRESENTABLE`.
2. Predicados legados são unidos por AND na ordem escrita; predicados duplicados são redundantes,
   não erros. Não há `OR`, `IN`, `LIKE`, `BETWEEN`, função, subconsulta, `NOT`, `IS NULL` nem
   literal `NULL` na gramática legada. Predicados modernos são expressões booleanas arbitrárias
   com os operadores e literais da §0.1.1.
3. Um predicado legado cujos operandos não podem ser comparados fielmente é `E_TYPE` em uma
   consulta compositora; um predicado de folha segue a comparação de seu driver. O `apply`
   legado substitui todos os predicados de cada consulta editada e os vincula a linhas de campo
   existentes. Um valor comparado a um campo à esquerda de tipo numérico deve ser um literal
   numérico SQL seguro; valores inseguros são recusados por `save`, `check --for-save`, `apply`
   e `emit` com `E_UNREPRESENTABLE` em vez de emitidos sem aspas. Campos não numéricos sempre
   colocam o literal entre aspas, mesmo que pareça numérico.
4. `ORDER BY` no perfil legado aceita no máximo uma ordenação; mais é `E_UNREPRESENTABLE`. Seu
   campo deve resolver para um campo capturado (folha) ou chave de saída do filho (compositor),
   caso contrário `E_BINDING`. `ASC` é o padrão; o `emit` legado sempre escreve `ASC` ou `DESC`.
   O `ORDER BY` moderno aceita múltiplas chaves de ordem com direção e `NULLS FIRST`/`LAST`;
   chaves `REPORT GROUP BY` são armazenadas separadamente.
5. O `emit` legado escreve predicados sem parênteses e com aspas escolhidas a partir do tipo do
   campo à esquerda; a saída se autoanalisa e se reemite identicamente. Um predicado com um
   valor à esquerda, um operando direito ausente, um operador desconhecido ou um campo fora da
   consulta é recusado com `E_UNREPRESENTABLE` e nenhum texto parcial.

### 5.6 Raiz e alcançabilidade

1. Exige-se exatamente uma consulta raiz: `ROOT <query symbol>;` na gramática legada, ou a
   única consulta de nível superior (após `WITH`/`PARAMETER` opcional) no texto moderno. Uma
   raiz legada desconhecida é `E_BINDING`; um diagnóstico de raiz moderno usa `E_ROOT`.
2. Um programa legado de uma única consulta deve ser uma folha (`QUERY ... ON ...`); uma única
   consulta compositora é `E_UNREPRESENTABLE`. Um programa com várias consultas deve ter uma
   raiz compositora; uma raiz folha com várias consultas é `E_UNREPRESENTABLE`. Programas
   modernos usam relações `SELECT`/`WITH` aninhadas em vez de blocos `QUERY` de nível superior.
3. Uma consulta que não está a montante da raiz é legal em uma composição legada e visualizável
   de forma independente; `emit` a declara e `apply` pode visá-la ou preservá-la como qualquer
   outra consulta. Uma consulta pode alimentar vários consumidores; o grafo deve ser acíclico.
   Nós compartilhados/`WITH` modernos executam uma vez; todo nó armazenado deve ser alcançável a
   partir da raiz, e ciclos, IDs duplicados e pais de escopo inválidos são recusados.
4. Em um relatório legado padrão de consulta única não há linha raiz armazenada; `emit` nomeia a
   consulta folha padrão como `ROOT main;` e `apply` preserva o estado sem raiz. Um documento de
   revisão 5 sempre armazena seu nó raiz e consulta de ponte; abrir, validar ou emitir nunca o
   altera.

### 5.7 Verificações offline e vinculadas

| Comando | Lê | Grava | Verificações e conexões |
| --- | --- | --- | --- |
| `run` / `madql run` | programa, vinculações ou documento | linhas ou arquivo | gramática, símbolos, referências, saídas, campos/tipos ao vivo, credenciais, parâmetros; conecta |
| `check` / `madql check` | programa, vinculações/documento opcional | nada | verificações de grafo/documento; `--live` ou snapshot adiciona verificações de catálogo; `--for-save` exige `--bindings` mais `--live` ou `--snapshot`, valida salvabilidade e informa `saveable`/`saveDiagnostics` |
| `plan` / `madql plan` | programa, vinculações ou documento | nada | estágios de execução e SQL; sem linhas; `--live` opcional |
| `madql save` | programa, vinculações, snapshots ou metadados ao vivo | novo `.mad` | moderno: persistência de revisão 5, texto canônico/digest, ponte/layout; legado: diagnósticos do perfil de edição e layout gerado; captura ao vivo conecta para origens com senha |
| `madql emit` | `.mad` | texto para stdout ou `--out` | offline; moderno: texto canônico regenerado verificado contra o digest armazenado; legado: perfil/forma e autoanálise canônica; sem credenciais |
| `madql apply` | programa, `.mad` base | novo `.mad` | offline; moderno: correspondência semântica de saídas, recusas de layout/tipo/origem, gravação escalonada transacional; legado: esquema do documento, perfil e verificações estruturais; `--if-match` opcional; sem credenciais ou vinculações |

`check --for-save` informa `saveable`, `saveDiagnostics` e adiciona `save-profile` a
`checksPerformed`. Programas modernos validam contra o snapshot fornecido (offline, sem opções
AUTH/`--live`/TLS) ou o catálogo ativo; `--live` e `--snapshot` são mutuamente exclusivos. Um
programa moderno sem tabela de origem física vinculada é recusado com `E_UNREPRESENTABLE`
(`missing_source`); quando uma verificação de perfil de salvamento falha, o comando sai com 6 e
`saveable` é false. Programas legados avaliam a representabilidade do perfil de salvamento
contra o esquema capturado e rejeitam `--param`/`--params` com `E_UNSUPPORTED`. Sem `--bindings`
ou `--against`, `check` informa `level: "graph"`; com vinculações mas sem catálogo, informa
`documentChecks: "pending"`. O modo snapshot é offline e rejeita opções de autenticação,
`--live` e TLS; o `logicalName` do snapshot deve corresponder a uma origem, e um snapshot de
origem única sem `logicalName` herda o símbolo de origem único do programa. `apply` executa as
mesmas verificações contra o documento e não tem modo forçado.

---

## 6. Serialização, apply e preservação

`emit` e `apply` são as operações de serialização dos perfis de documento. Elas são offline;
nenhuma se conecta a uma origem. `save` é a operação inversa: reduz um programa verificado a um
novo documento com origens, esquema, definição, seções e um layout de tabela gerado.

### 6.1 Texto canônico e emit

`madql emit DOC [--out PATH]` escreve um programa UTF-8 com um LF final e sem BOM. Para um
documento de revisão 5 ele regenera o texto canônico a partir das linhas normalizadas e verifica
o texto retido e o digest `sha256:` na leitura; uma divergência é uma recusa de integridade,
nunca um fallback ou reparo. Para um documento legado ele emite a forma canônica `MADQL 1;`.
`--out PATH` grava o arquivo atomicamente, substituindo um caminho existente; sem `--out` ou com
`--out -` escreve na saída padrão; `--json` exige `--out PATH` e informa `path` e `bytes` (caso
contrário, uso `E_USAGE`). `emit` apenas lê o documento e nunca atualiza nem grava um cache.

Regras canônicas para documentos modernos:

1. Declarações `PARAMETER name TYPE [NULL];` vêm primeiro, na ordem de declaração, uma por
   linha, seguidas por uma linha em branco quando existem declarações; a consulta raiz vem em
   seguida.
2. A consulta começa com definições `WITH` opcionais na ordem escrita (`WITH name AS` seguido
   por uma consulta entre parênteses, vírgulas entre definições), depois `SELECT [DISTINCT]`,
   os itens de seleção ordenados, `FROM` e a árvore de junção, depois `WHERE`, `GROUP BY`,
   `HAVING`, `REPORT GROUP BY` e `ORDER BY` nessa ordem.
3. Palavras-chave ficam em maiúsculas; a indentação é de quatro espaços com relações aninhadas
   indentadas; uma lista de seleção com vários itens ou um `ORDER BY` de chave única se expande
   um item/chave por linha; aliases `AS` explícitos são sempre impressos; junções imprimem
   `INNER JOIN`, `LEFT OUTER JOIN`, `RIGHT OUTER JOIN` ou `FULL OUTER JOIN`; expressões `ON`
   ficam indentadas sob sua junção.
4. Identificadores ficam sem aspas quando correspondem a `[A-Za-z_][A-Za-z_0-9]*`, não são
   reservados e não são pontuados, e entre aspas duplas com aspas duplicadas caso contrário ou
   quando originalmente entre aspas; caminhos de tabela mantêm seus componentes decodificados e
   suas aspas. Strings ficam entre aspas simples com aspas duplicadas; inteiros e decimais mantêm
   o texto literal exato; booleanos são `TRUE`/`FALSE`; `NULL` é `NULL`; literais temporais são
   `DATE '...'`, `TIME '...'`, `TIMESTAMP '...'` ou `TIMESTAMPTZ '...'`; parâmetros são `:name`.
5. Expressões imprimem com parênteses mínimos necessários por precedência; comparações imprimem
   `=`, `<>`, `<`, `<=`, `>`, `>=`; `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`,
   `AND`, `OR`, `NOT`, `CASE WHEN ... THEN ... ELSE ... END`, `COALESCE(...)` e agregações
   imprimem em maiúsculas canônicas com `DISTINCT`/`*` onde armazenados. Chaves de ordem sempre
   imprimem `ASC` ou `DESC` e imprimem `NULLS FIRST` quando explícito; `NULLS LAST` é omitido. A
   linha final ganha `;`, seguida por um único LF final.
6. O texto emitido se reanalisa, se revincula contra o esquema do documento e se reemite de
   forma idêntica byte a byte. Comentários, spans, espaços em branco e estado de layout não são
   emitidos.
7. `emit` ignora seções de layout, elementos, grupos, endpoints de origem, credenciais, valores
   de parâmetro em tempo de execução e outros metadados: ele escreve apenas a definição.

O `emit` legado `MADQL 1;` mantém suas regras canônicas históricas (declarações de origem,
ordem de dependência, blocos `QUERY`/`ROOT`, ordem canônica de nome de campo em folhas,
`ASC`/`DESC` e sem parênteses em torno de predicados); ele recusa formas não representáveis com
`E_UNREPRESENTABLE` e não escreve texto parcial.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Analisa o programa, abre `DOC` offline, deriva descritores de origem e esquemas do documento
   (sem `--bindings`, credenciais ou conexão), e valida o programa.
2. Rejeita `--out` igual a `--against` (uso), um `NEW` existente (`E_CONFLICT`), e um SHA-256
   `--if-match` divergente dos bytes de entrada (`E_CONFLICT`). A entrada nunca é modificada no
   lugar.
3. Para um programa moderno, exige que `DOC` seja um documento MADQL de revisão 5
   (`E_UNSUPPORTED` caso contrário), valida a definição armazenada e vincula o programa ao
   esquema e às declarações de parâmetros do documento. As saídas são casadas por chave
   estrutural do nó e assinatura normalizada de expressão vinculada, nunca apenas por ordinal;
   uma renomeação atualiza o nome de campo/`outputKey` mantendo a identidade `RptqQueryField`,
   a referência de layout e as referências de fórmula — dependências de origem de fórmula são
   resolvidas a partir dos tokens originais no escopo de consulta ao qual pertencem e reescritas
   simultaneamente enquanto literais, comentários, legendas e metadados não relacionados são
   preservados; sintaxe/vinculações de fórmula não suportadas ou reescritas não representáveis
   falham antes da publicação com o ID do elemento de fórmula afetado; reordenar a projeção muda
   a ordem do resultado sem mover identidades de campo. Edições de predicado, condição de junção e
   ordenação são aplicadas. Conjunto de
   símbolos de origem, vinculação de tabela física, adição, remoção ou reordenação de bloco de
   consulta/`WITH`/relação derivada, mudanças estruturais raiz/aninhadas, correspondências de
   saída ambíguas, remoção de uma saída referenciada por elemento de layout/grupo/ordenação/link/
   predicado/fórmula (`removed_field_referenced`) e mudanças no tipo ou escala decimal de uma
   saída referenciada pelo layout (`incompatible_type_change`) são recusadas com identificadores
   dependentes. Uma recusa não escreve nada e deixa a entrada e qualquer destino existente
   inalterados.
4. Para um programa legado, casa consultas por nome armazenado (uma única folha sem nome por
   posição), verifica identidade estrutural (tabela/alias/campos/contagem de entradas/chaves de
   saída da folha; entradas/junções/vinculações de saída do compositor) e recusa mudanças com
   `E_UNSUPPORTED`; depois substitui predicados e a única ordenação nas consultas visadas,
   vinculados a linhas `RptqQueryField` existentes. Ele não exclui nem recria consultas, tabelas,
   campos, links, seções, grupos ou origens.
5. Grava um documento temporário escalonado ao lado de `NEW`, valida a releitura (incluindo
   definição armazenada/digest canônico para documentos modernos) e publica com uma renomeação
   atômica sem sobrescrita. Em qualquer falha `NEW` fica intocado e `DOC` fica inalterado. O
   comando não atualiza; o novo arquivo não tem cache (um `result` posterior sai com 4 e
   `E_NO_RESULT` até `mad refresh`).
6. Com `--json`, o corpo de sucesso contém `path`, `bytes` e `queries` (e `madql: true` para
   documentos modernos); o `apply` legado informa a contagem de consultas do programa, e o
   `apply` moderno informa a contagem de nós de consulta armazenados. Ele não relata um diff nem
   uma decisão de proveniência.

Os limites do apply legado permanecem: um alias de saída de folha é uma divergência estrutural
(`E_UNSUPPORTED`); a comparação armazenada de uma consulta compositora inclui toda linha de
campo filha, então um apply inalterado de uma composição emitida que omite uma saída filha
falha; aplicar um programa que nomeia apenas algumas consultas tem sucesso para essas e deixa o
resto inalterado.

### 6.3 Preservação

Para documentos modernos de revisão 5, `apply` preserva:

- o ID de nó estável de cada nó de consulta, linha de ponte `RptqQuery`, saídas públicas
  ordenadas, identidades `RptqQueryField` sobreviventes e vinculações de layout; aliases e ordem
  de saída são atualizados apenas onde o programa os altera;
- toda seção de layout, linha, elemento, tipografia, geometria, grupo, ordenação, link e
  predicado; nomes de elementos de fórmula, legendas, posições e metadados não relacionados são
  preservados enquanto referências de saída são reescritas simultaneamente a partir do
  texto-fonte original da fórmula no escopo de consulta ao qual ela pertence; uma mudança que
  deixaria uma referência órfã é recusada com os identificadores de elemento/grupo/fórmula
  dependentes, e sintaxe/vinculação de fórmula não segura ou uma reescrita não representável é
  recusada com o ID do elemento de fórmula;
- o símbolo lógico `RptqMADQLSource` de cada origem e a linha `RptqDatabase`/`RptqDatabaseCredentals`
  (endpoints, id de driver, dica de nome de usuário); credenciais nunca são copiadas para o
  programa, a extensão ou o texto de saída;
- ordem de declaração, nomes, tipos, precisão/escala e anulabilidade dos parâmetros; nenhum
  valor em tempo de execução, padrão, credencial ou linha de resultado é armazenado;
- a linha do documento, tamanho de papel, plist de metadados, miniatura, cabeçalho de contêiner
  1.1 e capacidades de `requirements.plist`, `user_version` 5 e todas as linhas de extensão
  sobreviventes;
- toda consulta não visada pelo programa e suas linhas intocadas; um salvamento apenas de layout
  preserva a extensão de revisão 5, o digest da definição e a capacidade `madql-definition`;
- `sqlSourceText` e outros metadados legados de consulta; `apply` não os limpa nem os marca como
  obsoletos.

Para documentos legados, `apply` preserva identidades de elemento/grupo/seção/campo de layout,
linhas de origem, endpoints, credenciais, papel, miniatura, metadados e `sqlSourceText`; ele
recusa mudanças estruturais que possam deixar uma referência de layout órfã. Um `apply` sem
alterações preserva identidades e `mad diff --scope all --exit-code` informa `identical` quando o
documento é equivalente em outros aspectos. A gravação escalonada nunca atualiza parcialmente o
destino.

---

### 6.4 Recusas e formas não representáveis

| Condição | Código | Superfície e comportamento |
| --- | --- | --- |
| `user_version` de store mais novo (>5) ou menor de contêiner mais novo | `MADStoreErrorUnsupportedVersion` / `MADFileFormatErrorDomain` | Recusado antes de extração/gravação de esquema; erro de atualização |
| Definição de revisão 5 ausente/duplicada/parcial/de versão desconhecida, digest/raiz inválidos, referência pendente, ponte quebrada ou divergência de texto canônico | `MADStoreErrorInvalidMADQLDefinition` (userInfo `reason`: `missing_program_marker`, `missing_extension_table`, `unsupported_format_version`, `unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`, `contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, …) | Recusa em abrir/validar/ler; sem fallback para o grafo legado; arquivo compactado intocado |
| Capacidade exigida desconhecida, ausente ou malformada em 1.1 | `MADFileFormatErrorDomain` (ausente/malformada/desconhecida) | Recusada antes de abrir/instalar o documento extraído; erro de atualização |
| Folha legada lê não exatamente uma tabela ou tem uma junção; folha omite/repete um campo; agregação/`GROUP BY`; mais de uma ordenação; alias de saída de folha; alias repetido; junções compositoras != entradas - 1 | `E_UNREPRESENTABLE` | save/check/apply/emit legados; nenhuma saída escrita |
| `SELECT *` offline no `check` moderno; `SELECT *` legado; junção `NATURAL`/`CROSS`; `MADQL 1;` em comandos modernos ou `SELECT` moderno em comandos legados | `E_UNSUPPORTED` / `E_VERSION` / `E_UNREPRESENTABLE` | Recusa do analisador/verificador; nenhuma saída escrita |
| Comparação local de decimal exato/binário/tipos incompatíveis; divergência de tipo de parâmetro ou nulo para declaração não nula | `E_TYPE` (`type_mismatch`, `null_not_allowed`, …) | Recusa de validação/execução antes de E/S na origem quando possível |
| Parâmetro ou vinculação ausente/desconhecido/duplicado; origem/tabela/campo/consulta desconhecidos | `E_BINDING` (`missing_parameter`, `unknown_parameter`, `duplicate_parameter`, `invalid_parameter_binding`, …) | Validado antes de credenciais/conexões; sem fallback para curinga |
| Overflow de precisão/escala de parâmetro numérico ou literal numérico inseguro; tipo/escala referenciados pelo layout alterados; saída referenciada removida; mapeamento de saída ambíguo; nenhuma tabela de origem vinculada | `E_UNREPRESENTABLE` (`numeric_loss`, `incompatible_type_change`, `removed_field_referenced`, `ambiguous_output_mapping`, `missing_source`, …) | save/apply/check/refresh/export modernos; nenhuma saída parcial ou publicação |
| Mudança de símbolo/vinculação de origem ou estrutural no apply moderno; mudança estrutural no apply legado; `not_madql_document`; driver desconhecido | `E_UNSUPPORTED` (`source_binding_change`, `structural_change`, `not_madql_document`, `unsupported_driver`) | Nenhuma saída escrita; entrada inalterada |
| Snapshot/esquema ausente, nome lógico de snapshot errado, dados de snapshot duplicados | `E_SNAPSHOT` / `E_INPUT` / `E_BINDING` | Validação de snapshot antes da saída |
| Seção de layout ou referência de layout ausente/malformada; validação de layout com falha | `E_LAYOUT` | Nenhuma saída parcial |
| Destino existente ou `--if-match` obsoleto | `E_CONFLICT` (`output_exists`, `if_match`) | Saída 7; entrada e destino intocados |
| Recibo ausente/malformado/inconsistente, versão errada, chave ou impressão digital de parâmetro ausente/divergente | `E_GENERATION` | Leitura/exportação em cache falha fechada; atualização necessária |
| Definição alterada após uma publicação ou publicação mais antiga que a idade máxima | `E_STALE` | Falha fechada; nunca substitui por outra geração |
| Orçamento/tempo esgotado/cancelamento | `E_LIMIT` / `E_TIMEOUT` / `E_CANCELLED` | Nenhum registro de sucesso; limpeza |

### 6.5 Exemplos trabalhados de save -> emit -> apply, predicados e parâmetros

Crie um fixture SQLite offline com MADQL moderno:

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
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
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

Comportamento esperado: `sources capture` sai com 0 com `complete: true`; `check --for-save`
sai com 0 com `saveable: true`, `saveDiagnostics` vazio e `save-profile` em `checksPerformed`;
`save` sai com 0 com `madql: true`, `layout: true`, `liveValidation: "pending"` e
`outputs: ["id", "region", "amount"]`; `sales.mad` é um contêiner 1.1 com `requirements.plist`
declarando `madql-definition` e `query-composition`, store `user_version` 5 e as linhas de
extensão normalizadas; `emitted.madql` contém:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

Aplicar esse texto sem alterações sai com 0; `diff sales.mad applied.mad --scope all --exit-code`
imprime `identical`, os ids de seção e elemento de layout ficam inalterados, e `mad result
applied.mad` sai com 4 e `E_NO_RESULT` até uma atualização.

Agora aplique uma edição de predicado:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
WHERE s.region = 'North'
ORDER BY
    s.amount DESC;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` sai com 0; os ids
de layout e as identidades de campo são preservados; `mad refresh filtered.mad --json` publica
duas linhas, e `mad result filtered.mad --json` retorna as colunas `id`, `region`, `amount` com
linhas na ordem `ORDER BY` armazenada: `[1, "North", "40.00"]` e `[3, "North", "20.00"]`.
`mad madql emit filtered.mad --out filtered.madql` tem sucesso e sua saída se reaplica como uma
operação sem alterações; a falha anterior de emissão de predicado legado não se aplica mais a
documentos de revisão 5.

Um documento parametrizado usa uma declaração e uma referência vinculada:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

`mad madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json` tem
sucesso; `mad refresh parameter.mad --json` sem um valor sai com 6 e `E_BINDING` com motivo
`missing_parameter` e preserva o documento; `mad refresh parameter.mad --param minimum=1 --json`
publica uma geração cujo recibo versão 2 registra o digest da declaração e a impressão digital
do valor com chave (nunca o valor), e `mad result parameter.mad --json` a lê; `mad export
parameter.mad --format csv --param minimum=1 --out rows.csv` renderiza a mesma atualização ao
vivo parametrizada; mudar para `minimum=3` e atualizar publica uma nova geração com uma
impressão digital diferente e uma linha. Valores de parâmetros em tempo de execução nunca
aparecem em `.mad`, snapshots de recuperação, caches, recibos, telemetria ou logs.

Um `apply` moderno recusado (remover uma saída referenciada pelo layout) sai com 6 e
`E_UNREPRESENTABLE` e `reason: "removed_field_referenced"` nomeando os elementos dependentes, e
não cria arquivo; um `apply` moderno recusado com um `--if-match` obsoleto sai com 7 e
`E_CONFLICT`, e a entrada e o destino existente permanecem idênticos byte a byte. Programas
legados `MADQL 1;` mantêm seus próprios exemplos de recusa: um alias de saída de folha, links
`NATURAL`/`CROSS` armazenados, uma vinculação de origem de folha alterada, uma projeção de folha
incompleta, um predicado de string em campo numérico e uma mudança estrutural de apply são
recusados antes da saída (veja §4–§6.4).

Editar não é reconstruir. `save` cria um novo documento a partir de um programa validado,
vinculações e esquema capturado, com ids alocados pelo store, um layout de tabela gerado e (para
programas modernos) a definição normalizada de revisão 5. `apply` grava um novo arquivo
preservando o layout, os grupos, as origens, os metadados e as identidades sobreviventes do
documento base. Mudar um endpoint de origem ou credencial é uma operação da CLI/tempo de
execução, não uma edição MADQL; reconstruir o layout de um documento existente ou alterar o
esquema não é uma operação de programa.

---

## 7. Corpus de aceitação

As linhas `Checked-in test` são exercitadas pelos testes versionados nomeados. As linhas `Built
mad binary` foram verificadas manualmente contra o binário `mad` compilado no `master` atual e
ainda não têm asserções de processo versionadas dedicadas. As linhas `Remaining` registram
limites, não afirmações implementadas.

| Caso | Cobertura | Base |
| --- | --- | --- |
| Programa de demo de duas origens, colunas e linhas exatas, envelope JSON | `CLI/Tests/run-cli-tests.sh` (verificações de substring) e binário `mad` compilado (envelope completo) | Teste versionado + verificação manual |
| Diagnósticos de analisador/verificador: `E_VERSION`, `E_UNSUPPORTED` para `SELECT *` offline, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, `E_SYNTAX` de agrupamento, spans UTF-8 | `MAD/MADTests/MADQLTests.m` | Teste versionado |
| `SUM`/`AVG`/`MIN`/`MAX` de decimais exatos, escala declarada, `E_UNREPRESENTABLE` por 38 dígitos/overflow/não finito/não integral, agregações NULL | `MAD/MADTests/MADQLTests.m` | Teste versionado |
| `E_TYPE` de comparação local, aviso de unicidade de junção, aviso de origens independentes, teto de linhas `E_LIMIT`, paginação | `MAD/MADTests/MADQLTests.m` (teto de linhas, paginação, avisos diferentes de zero) e binário `mad` compilado (`E_TYPE`, texto do aviso) | Teste versionado + verificação manual |
| Vinculação ausente `E_SOURCE`, sintaxe inválida `E_SYNTAX`, deslocamento sem `ORDER BY` na raiz `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Teste versionado |
| Parâmetros em tempo de execução tipados (todos os tipos), validação pré-conexão, vinculação local/origem, redação de trace | `CLI/Tests/run-madql-select-tests.sh` e `MAD/MADTests/MADQLTests.m` | Teste versionado |
| Preservação de abertura/salvamento das revisões 2/3/4, migração e reversão transacionais de revisão 5, recusas de marcador/versão/digest/estrutura/texto canônico, capacidades de arquivo 1.1 e recusa de capacidade desconhecida, ida e volta canônica, preservação de alias/reordenação/predicado/layout na autoria, falhas de atualização/parâmetro | `MAD/MADTests/MADQLDocumentPersistenceTests.m` (cópias idênticas para Linux/Windows) | Teste versionado (Apple/Linux/Windows) |
| Ciclo de vida completo de documento moderno em duas origens SQLite: check/save/inspeção de contêiner-store, validate/describe/query/inspect, oráculo refresh/result, exportação HTML/CSV, emit/apply/re-emit canônicos, edições de alias/reordenação/predicado com preservação de layout, recusas destrutivas/de tipo/origem, `--if-match`/conflito, grupos de relatório, `WITH` compartilhado + `GROUP BY` relacional, parâmetros tipados e varreduras de redação | `CLI/Tests/run-madql-document-tests.sh` | Teste versionado |
| Quatro famílias modernas de relatórios de folha de pagamento e o razão de seis origens/quatro níveis: igualdade de resultado autônomo/documento, totais exatos de 1.000 linhas, relatórios agrupados, apply canônico, realocação para caminhos com espaços/Unicode, atualização/validação/exportação do exemplo legado distribuído | `CLI/Tests/run-modern-payroll-tests.py` | Teste versionado |
| Idas e voltas de autoria legada `MADQL 1;`, recusas, identidade de layout e atomicidade sem saída | `CLI/Tests/run-authoring-tests.sh`, `run-sales-first-report-tests.sh` | Teste versionado |
| Identidade de recibo de refresh/export de documento parametrizado (`parameterDeclarationDigest`, `parameterValueFingerprint` com chave, recusa de versão 2, chave ausente/divergente, nenhum valor em texto puro) | Suítes de integridade de publicação e `CLI/Tests/run-madql-document-tests.sh` | Teste versionado / evidência da Etapa 3C |
| Colunas ativas de `mad describe` de execução única vs colunas por tabela de `describe` do `serve`, exportação de nó vs resultado | binário `mad` compilado | Verificação manual (sem teste versionado dedicado) |
| Emissão de predicado legado, recusa de alias de folha, `EQUI`/`NATURAL`/`CROSS` armazenados, limites estruturais de apply | binário `mad` compilado e suítes de autoria legadas | Teste versionado / verificação manual |
| Junções diretas/aninhadas/`WITH`, consultas compostas, matriz escalar/`CAST`/resto do Stage 3D, parâmetros C1, documentos portáteis e recusa por leitores antigos | `MAD/MADTests/MADQLTests.m`, `CLI/Tests/run-madql-stage3d-tests.py`, testes de persistência compartilhados | Teste versionado |
| Execução ao vivo MySQL/PostgreSQL/SQL Server entre plataformas e paridade de colação; desempenho físico no iOS | Evidência da Etapa 3C / verificação remanescente | Remanescente |

O corpus de documentos executa na mesma revisão da engine no Linux, Windows e macOS nativo onde
a engine é compilada. Uma build que apenas analisa não é conforme: ela deve salvar, emitir,
aplicar, reabrir, validar e preservar o layout conforme a §6.3 exige.

---

## 8. Decisões e limites remanescentes

| # | Decisão | Situação atual | Notas |
| --- | --- | --- | --- |
| 1 | Projeção de folha | Resolvida para a revisão 5 | Saídas públicas ordenadas explícitas; campos internos ocultos; layout vincula-se às saídas públicas; revisão legada 2–4 mantém ativos-mais-exigidos |
| 2 | Criação e ids | Resolvida | `madql save` cria um documento com ids alocados pelo store; apply moderno edita estrutura compatível, apply legado não consegue criar/excluir consultas |
| 3 | Agrupamento e grupos de apresentação | Resolvida para a revisão 5 | `GROUP BY`/`HAVING` relacional com agregações é armazenado separadamente de chaves de apresentação `REPORT GROUP BY` e da ordem de linhas `ORDER BY` |
| 4 | Tipos de junção | Resolvida | A gramática moderna tem `INNER`/`LEFT`/`RIGHT`/`FULL` com `ON` arbitrário; o `EQUI` legado armazenado é lido como interno e `NATURAL`/`CROSS` são recusados |
| 5 | Proveniência de entrada SQL | Preservada | `apply` preserva `sqlSourceText` intocado e não informa mudança de proveniência |
| 6 | Tipagem de literais, NULL, colação | Resolvida para documentos modernos | Literais tipados, NULL, IN/BETWEEN/LIKE, expressões, CASE/COALESCE e formas temporais fazem ida e volta; comparações locais recusam tipos com perda |
| 7 | Qualificação de esquema e catálogo | Resolvida | Caminhos qualificados de origem/tabela e componentes decodificados/flags de aspas são persistidos em `RptqMADQLNamePath`; tipos declarados legados SQLite permanecem como documentado |
| 8 | Intercâmbio de layout | Separado | O layout fica fora do MADQL; o intercâmbio de layout protege identidades de campo e recusa referências órfãs |
| 9 | Igualdade entre drivers | Falha explícita | Comparações locais usam valores SQLite materializados e recusam comparações com perda de decimal exato/binário; paridade de driver ao vivo permanece a verificar |
| 10 | Nomenclatura de linguagem/versão | Resolvida | A extensão de revisão 5 carrega formato 1/linguagem 1; valores desconhecidos são recusados; `MADQL 1;` permanece uma gramática somente legada |
| 11 | Superfície de esquema público | Resolvida para a revisão 5 | Somente saídas públicas; describe/query/validate/result informam o esquema público ou o resultado real; campos ocultos não são endereçáveis |
| 12 | Adesão ao modo de projeção | Resolvida | A revisão 5 armazena o modo de projeção 1 por nó; documentos legados permanecem em sua revisão e nunca são migrados implicitamente |
| 13 | Vinculação e autorização de origem | Resolvida | Vinculações e credenciais ficam fora do texto do programa em toda interface; símbolos de origem persistem independentemente de nomes de consulta |
| 14 | Execução sem documento | Implementada | O executor autônomo materializa consultas intermediárias em uma área de trabalho SQLite isolada; semântica de streaming/memória limitada preservada |
| 15 | Salvamento em `.mad` | Implementado | `madql save` persiste programas modernos na revisão 5 ou programas legados no perfil legado; layout de tabela gerado; relatórios sem layout permanecem trabalho futuro |

Limites remanescentes e decisões de produto em aberto: aposentadoria do legado `MADQL 1;` depois
que a cobertura de autoria legada for migrada; migração explícita de esquema SQLite para
semântica temporal/monetária tipada; pushdown de decimal exato com conhecimento de tipo para SQL
local à origem SQLite; evidência de equivalência entre drivers de colação/preenchimento/tipo ao
vivo; exposição pelo serve de persistência MADQL moderna ou parâmetros como métodos de sessão; e
medição de desempenho físico no iOS.

---

**Limite do Stage 3D.** Junções diretas entre origens, consultas compostas (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), funções escalares exatas, `CAST` e `%` estão implementados e testados nos perfis autônomo e de documento de revisão 5. Documentos de versão de linguagem 2 (capacidade `madql-extended`) contêm essas construções; documentos de versão 1 e leitores antigos permanecem compatíveis, e leitores antigos recusam documentos versão 2 antes de qualquer gravação. `INTERSECT ALL`/`EXCEPT ALL` continuam recusados. Elementos de fórmula permanecem texto armazenado: referências são preservadas/reescritas em aplicações compatíveis, a aritmética é avaliada apenas por consultas MADQL e a avaliação em tempo de impressão pertence ao Stage 3E. A ordenação local à origem em consultas de fonte única MySQL/SQL Server continua recusada conservadoramente por equivalência de posição de NULL; consultas entre origens, compostas e derivadas ordenam localmente. Documentos de rede não persistem rebaixamentos de transporte ou confiança; sobrescritas de transporte por invocação são somente de sessão e nunca publicam. CTEs recursivas, funções de janela, subconsultas correlacionadas, DML, procedimentos armazenados, funções de usuário executáveis, ODBC, agendamento e MCP permanecem fora do escopo.

## 9. Resumo de entrega

- **Que dados esta consulta expõe?** No perfil autônomo, as saídas ordenadas explícitas do
  programa. Em um documento moderno de revisão 5, as saídas públicas ordenadas do nó raiz;
  campos internos de junção/filtro/ordenação/grupo/filho são privados e não podem ser vinculados
  pelo layout. No perfil legado, as colunas em tempo de execução de uma folha são seus campos do
  documento ativos mais exigidos; `node-result` ou uma exportação de nó é a leitura autoritativa,
  não `describe` ou o texto do programa.
- **O que sobrevive a uma edição e reaplicação?** `emit` lê um documento sem alterá-lo. O
  `apply` moderno grava um novo documento de revisão 5 preservando IDs de nó estáveis, linhas de
  ponte, identidades de campo de consulta sobreviventes, elementos/grupos/seções de layout,
  origens, endpoints, credenciais (fora do documento), declarações de parâmetros, metadados,
  papel, miniatura, capacidade de contêiner e digest, enquanto aplica edições compatíveis de
  predicado/junção/ordem; mudanças incompatíveis são recusadas com identificadores dependentes
  antes de gravar. O `apply` legado preserva suas identidades estabelecidas e `sqlSourceText`
  enquanto substitui predicados e uma ordenação. Uma edição recusada não escreve nada; o novo
  documento não tem cache até a atualização.
- **O que é necessário antes de criar a partir de um diretório vazio?** `madql save` cria um
  relatório a partir de um programa quando vinculações de origem e um esquema capturado
  (snapshot ou ao vivo) são fornecidos, incluindo programas modernos com parâmetros, consultas
  `WITH`/aninhadas, junções, agrupamento e agregações. A autoria de layout fica nos comandos de
  layout separados; intercâmbio de layout, relatórios sem layout, aposentadoria do legado e
  evidência remanescente de driver ao vivo permanecem na §8.

---

## 10. Referências

- [`docs/developers/cli.md`](cli.html) — comandos, opções, parâmetros, recibos de geração e
  limites atuais da CLI.
- [`docs/developers/cli-spec.md`](cli-spec.html) — contratos de comando, processo, saída,
  credenciais, layout e plataforma.
- [`docs/developers/sql-entry.md`](sql-entry.html) — o analisador/compilador independente de
  entrada SQL que o MADQL não usa para substituição.
- [`docs/developers/data-object.md`](data-object.html) — contrato de definição, esquema e
  conjunto de resultados.
- [Relatórios de Composição](../composition.html) — todo nó é um relatório; a raiz é o nó
  padrão.
- [`docs/developers/data-sources.md`](data-sources.html) — identidade de origem, normalização de
  endpoint e vinculação de credencial.
- `MAD/Source/rptq/store/MADStoreSchema.m` — revisões do store e entidades do grafo de consulta;
  `MAD/Source/rptq/store/MADStore.m` — verificações de versão iniciadas pelo leitor e transações.
- `MAD/Source/MADQL/MADQLDocumentPersistence.h` e `.m` — esquema de revisão 5, marcador,
  validação, linhas estruturadas, texto canônico/digest e identidade de ponte.
- `MAD/Source/MADQL/MADQLDocumentAuthoring.h` e `.m` — autoria de documentos
  `madql save`/`emit`/`apply`, correspondência semântica de saídas e preservação de layout.
- `MAD/Source/MADQL/MADQLDocumentRefresh.h` e `.m` — execução de documentos, publicação
  escalonada de cache e validação de parâmetros.
- `MAD/Source/MADQL/MADQLStatement.m`, `MADQLBinding.m`, `MADQLCheck.m`, `MADQLExecutor.m` —
  lexer/analisador candidato 2, impressora canônica, vinculador, verificador, executor e
  validação de parâmetros; `MAD/MADTests/MADQLTests.m` e
  `MAD/MADTests/MADQLDocumentPersistenceTests.m` — testes de gramática, execução, persistência e
  arquivo.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`, `MADCLIQueryCommands.m`,
  `MADCLIReportCommands.m`, `MADCLIQueryCommands.h` — save/emit/apply moderno/legado,
  `check --for-save`, parâmetros de refresh/export, describe/query/validate e inspect.
- `CLI/Tests/run-cli-tests.sh`, `run-madql-document-tests.sh`, `run-modern-payroll-tests.py`,
  `run-madql-select-tests.sh` e `run-authoring-tests.sh` — testes de processo para MADQL
  autônomo, persistência/atualização de documentos modernos, parâmetros e autoria legada.
