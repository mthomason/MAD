---
layout: default
title: "MADQL (implementación actual)"
description: "Los perfiles implementados de MADQL candidato 2 independiente y de documento de revisión 5: gramática, parámetros tipados, persistencia, texto canónico y el límite de edición heredado MADQL 1."
lang: es-419
---

# MADQL (implementación actual)

**Nota de implementación de la Etapa 3C.** El `master` actual implementa MADQL en tres
perfiles: el **perfil independiente** (§0), ejecutado por `mad run`, `mad check`, `mad plan`,
los alias `madql run|check|plan`, `mad sources list|show|test|schema` y `mad demo`; el
**perfil de documento moderno**, que persiste un programa moderno candidato 2
(`SELECT`/`WITH`/`PARAMETER`) como un documento `.mad` de **revisión 5** e impulsa
`check --for-save`, `madql save`, `madql emit`, `madql apply`, `refresh`/`export` de
documento, `describe`, `query` y `validate`; y el **perfil de edición heredado**, que aún
acepta el texto histórico `MADQL 1;` solo para `madql save|emit|apply` y `check --for-save`.
El perfil de documento moderno es sin pérdida para los constructos candidato 2 admitidos y
rechaza las formas no admitidas con un diagnóstico codificado en lugar de aproximarlas. Los
parámetros tipados están implementados para programas independientes y para `refresh`/`export`
de documento moderno; los valores se validan antes de las credenciales, conexiones, publicación
o creación de artefactos y nunca se almacenan en `.mad`, cachés, recibos ni registros. La
capacidad `madql-definition` declara la dependencia del contenedor (§2.1).

**Bases de las Etapas 3A/3B.** La gramática moderna admite relaciones `SELECT` anidadas,
definiciones `WITH`, alias con ámbito, expresiones, uniones, agrupación, agregados, `DISTINCT`,
claves de grupo de informe, ordenación con `NULLS FIRST`/`NULLS LAST` y parámetros tipados.
Los programas independientes materializan consultas intermedias en un espacio de trabajo
SQLite privado aislado, aplican semántica de decimales exactos y NULL, y aplican
`--max-rows`/`--max-bytes` por consulta de origen, nodo intermedio y resultado final (no como
sumas entre hojas independientes) y `--max-temp-bytes` al espacio de trabajo. La gramática
histórica `MADQL 1;` no la aceptan los comandos independientes ni los de documento moderno;
está confinada al perfil de edición heredado (§4–§5).

**Tipos declarados de SQLite.** La importación heredada del esquema SQLite asigna la familia
`INT` a Integer, `CHAR`/`CLOB`/`TEXT` a String, `BLOB` o vacío a Blob, `REAL`/`FLOA`/`DOUB` a
Double, y el marcador `MAD_DECIMAL` a Decimal. Los tipos declarados que no pertenecen a ninguna
familia reconocida —incluidos `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY` y
`NUMERIC`/`DECIMAL` sin el marcador— recaen en `MADDataTypeNumber`; la escala se conserva cuando
está presente (por ejemplo `NUMERIC(10,2)`), mientras que `DATE`/`DATETIME`/`MONEY` sin
paréntesis no llevan marcador temporal/de moneda. La Etapa 3C deliberadamente no reinterpreta
estas asignaciones heredadas: los informes existentes conservan sus bytes y semántica, y la
semántica temporal/de moneda tipada explícita requiere una migración versionada separada. La
autoría MADQL registra lo que informa el catálogo y rechaza predicados numéricos inseguros,
como un literal con aspecto de fecha en una columna Number, en lugar de evaluar aritmética sin
procesar.

**Última versión estable pública.** La versión etiquetada `v0.8.0` (MAD Designer 0.8.0, motor
9.1 r5164) no contiene MADQL ni la CLI de autoría: su herramienta `mad` solo inspecciona,
imprime SQL, actualiza, exporta y escribe documentos `.mad` existentes. La implementación
descrita aquí está presente en el `master` actual posterior a `v0.8.0` y no se ha publicado en
una versión estable etiquetada.

Los archivos complementarios [`cli.md`](cli.html) y [`cli-spec.md`](cli-spec.html) son dueños
de los comandos, el contrato del proceso, las credenciales, las envolturas de salida y los
adaptadores de plataforma; este archivo es dueño del programa, su gramática, su semántica
estática, su texto canónico, su asignación al grafo de consulta del documento y a la extensión
de revisión 5, y las reglas de persistencia, representabilidad y preservación. `MUST` y
`MUST NOT` describen el comportamiento requerido de los perfiles implementados; §8 registra
únicamente los límites y decisiones restantes.


**Nota de implementación de Stage 3D.** El `master` actual añade uniones directas entre fuentes nombradas con paridad respecto de las formas anidadas y `WITH` explícitas, consultas compuestas (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), funciones escalares exactas, `CAST` y el resto entero con signo `%`. Los documentos que usan estas construcciones nuevas escriben la versión de lenguaje 2 y declaran la capacidad `madql-extended`; los programas solo de versión 1 (incluidas uniones directas, anidamiento, `WITH`, agregados y parámetros) siguen escribiendo la versión 1 con `madql-definition`, de modo que los lectores anteriores los interpretan sin cambios y rechazan los documentos extendidos antes de cualquier escritura. `INTERSECT ALL` y `EXCEPT ALL` se rechazan con `E_UNSUPPORTED · unsupported_set_variant`. Las palabras nuevas son contextuales y no reservadas; los identificadores persistidos existentes siguen siendo válidos.

---

## 0. El perfil independiente

MADQL es un lenguaje de consultas relacional independiente sobre orígenes de datos con nombre
y configurados. Dadas las vinculaciones de origen y la autorización, un autor puede
referenciar relaciones accesibles, definir uniones y consultas intermedias, y ejecutar el
programa para obtener un resultado tabular. Un documento `.mad`, un grafo de informe
preexistente y un diseño de informe son todos opcionales: ninguno se requiere para escribir
o ejecutar un programa independiente.

El programa nombra sus orígenes; el llamador vincula cada nombre a un origen de datos
configurado y aporta la autorización. Las credenciales nunca aparecen en el programa. Las
salidas explícitas del programa, no un diseño de informe, determinan las columnas del
resultado. Un `.mad` puede aportar opcionalmente vinculaciones de origen mediante
`mad run --against DOC`; no se requiere para ejecutar.

### 0.1 Ejemplo trabajado: dos orígenes, sin informe

El siguiente programa moderno es el que escribe `mad demo`. `billing` y `ledger` son archivos
SQLite aquí, así que el ejemplo se ejecuta sin conexión; el mismo programa se vincula a MySQL,
PostgreSQL o SQL Server cambiando `sources.json`:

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

El llamador vincula los símbolos de origen:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

y crea y ejecuta la demostración sin conexión:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Con filas de Invoice `(1, 40)` y `(2, 60)` y filas de Payment `(1, 10)`, `(1, 15)`, las
columnas ordenadas son `invoice_id`, `total`, `amount` y las filas son
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

La CLI es dueña de la envoltura del resultado y del contrato de comandos
([`cli-spec.md`](cli-spec.html)). El lenguaje fija el contrato: los nombres de origen se
vinculan fuera del texto, las credenciales están fuera del texto y las salidas del programa
determinan las columnas. `mad run` acepta una ruta o `-` para el programa, `--bindings FILE`
o `--against DOC` (mutuamente excluyentes; sin ninguno busca `sources.json` junto al
programa) y modos de credenciales separados. Los formatos de salida son `table`, `text`,
`csv`, `json` y `ndjson`; `--json` escribe la envoltura del comando. `--param NAME=JSON`
(repetible) y `--params FILE` vinculan parámetros tipados declarados en tiempo de ejecución,
validados antes de cualquier conexión de origen; `--offset` requiere un `ORDER BY` explícito
en la consulta raíz y de lo contrario falla con `E_UNSUPPORTED`. `mad run` no lee ni escribe
la caché de resultados de un documento.

### 0.1.1 La gramática implementada

La gramática moderna candidato 2 no tiene cabecera `MADQL 1;`: un programa comienza con
declaraciones `PARAMETER`, `WITH` o `SELECT`. Un constructo fuera de la gramática es un
diagnóstico, no una aproximación silenciosa.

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

| Destino | Tipos de origen permitidos y comprobaciones |
| --- | --- |
| `INTEGER` | Integer o Boolean (0/1); Decimal integral exacto; texto decimal estricto dentro del rango con signo de 64 bits |
| `DECIMAL(p,s)` | Integer o Boolean; Decimal exacto; texto decimal estricto; el valor debe caber exactamente en precisión y escala (solo relleno, sin redondeo con pérdida) |
| `TEXT` | Text (identidad); Integer; Boolean (`TRUE`/`FALSE`); Decimal en su escala declarada; texto canónico Date/Time/Timestamp |
| `BOOLEAN` | Boolean; Integer solo 0 o 1; texto `TRUE`/`FALSE` (sin distinción de mayúsculas ASCII) |
| `DATE` | Identidad Date; texto `YYYY-MM-DD` estricto y válido en calendario |
| `TIME` | Identidad Time; texto `HH:MM:SS[.fraction]` estricto |
| `TIMESTAMP` | Identidad Timestamp sin zona horaria; texto canónico sin zona horaria |
| `TIMESTAMPTZ` | Identidad Timestamp con zona horaria; texto canónico con desplazamiento |

CAST mantiene NULL como NULL tipado. Los operandos de punto flotante aproximado y binarios nunca se convierten; un par origen/destino no admitido es `E_TYPE · unsupported_cast`, y un valor no representable exactamente o inválido para el destino es `E_UNREPRESENTABLE` (`invalid_conversion` o `numeric_loss`).

- Palabras contextuales y consultas compuestas. `UNION`, `ALL`, `EXCEPT`, `INTERSECT`, `CAST`, `ABS`, `CEILING`, `FLOOR`, `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH` y `SUBSTRING` se reconocen contextualmente y no son reservadas, por lo que los identificadores persistidos existentes siguen siendo válidos y canónicos sin cambios. `UNION ALL` concatena bolsas; `UNION`/`UNION DISTINCT` e `INTERSECT`/`EXCEPT` devuelven filas distintas; `INTERSECT` tiene mayor precedencia que `UNION`/`EXCEPT`, igual precedencia asocia a la izquierda y los paréntesis prevalecen. `INTERSECT ALL`/`EXCEPT ALL` se rechazan (`E_UNSUPPORTED · unsupported_set_variant`). Los operandos deben tener el mismo número de columnas; los nombres y claves salen del primer operando; cada posición usa un tipo exacto común (entero + decimal se vuelve decimal sin pérdida con la escala máxima, NULL adopta un tipo compatible conocido, tipos incompatibles, posiciones NULL sin tipo y zonas horarias incompatibles dan `E_TYPE`). La detección de duplicados compara valores convertidos con NULL igual para pertenencia, decimales por valor numérico y texto por puntos de código Unicode exactos sin recortar, normalizar ni cambiar mayúsculas. El `ORDER BY` final de una consulta compuesta solo puede referirse a nombres de salida visibles (`E_FIELD · unknown_output`).
- Funciones escalares exactas, CAST y resto. `%` es solo para enteros (truncamiento hacia cero, resto con signo, divisor cero rechazado). `ABS`, `CEILING`, `FLOOR` y `ROUND` operan exactamente sobre enteros/decimales; `ROUND` redondea medio alejándose de cero, acepta un número entero opcional de dígitos y conserva la escala. `UPPER`/`LOWER` solo pliegan ASCII, `TRIM` elimina solo U+0020, `LENGTH` cuenta valores escalares Unicode y `SUBSTRING` usa posiciones de uno en adelante con longitud opcional (inicio cero o longitud negativa es `E_TYPE`). `NULLIF` devuelve NULL tipado ante igualdad exacta (numérica por valor) y si no su primer argumento. `CAST` mantiene NULL tipado y admite la matriz publicada; análisis numéricos parciales, estrechamiento con pérdida, desbordamiento, no-booleano a BOOLEAN y texto temporal inválido son `E_UNREPRESENTABLE` (`numeric_loss`/`invalid_conversion`). `CASE` evalúa solo el resultado elegido y `COALESCE` se detiene en el primer argumento no NULL.

Reglas:

- UTF-8, sin BOM. Espacio, tabulador, CR y LF separan tokens; `--` inicia un comentario de
  línea y `/* ... */` un comentario de bloque. UTF-8 inválido, bytes NUL, un comentario sin
  cerrar o un BOM es `E_SYNTAX`.
- Las palabras clave son ASCII, insensibles a mayúsculas y reservadas; el conjunto reservado
  incluye `PARAMETER`, `WITH`, `SELECT`, `FROM`, `WHERE`, `GROUP`, `HAVING`, `REPORT`, `ORDER`,
  `ASC`, `DESC`, `NULLS`, las palabras de unión, los operadores, las palabras literales,
  `CASE`/`WHEN`/`THEN`/`ELSE`/`END`, `COALESCE` y los nombres de agregado. Una palabra
  reservada usada como nombre va entre comillas dobles.
- Un identificador sin comillas coincide con `[A-Za-z_][A-Za-z_0-9]*`. Un identificador entre
  comillas dobles duplica una comilla incrustada y denota la secuencia decodificada exacta; no
  puede estar vacío ni contener NUL, CR o LF. La coincidencia de nombres sin comillas es
  insensible a mayúsculas en ASCII; los nombres entre comillas coinciden exactamente.
- Las cadenas van entre comillas simples y duplican una comilla incrustada; NUL está prohibido.
  Los enteros son dígitos ASCII; los decimales son dígitos ASCII con una parte fraccionaria; no
  hay exponente.
- Un programa que comienza con `MADQL 1;` u otra cabecera de versión se rechaza con
  `E_VERSION` (`MADQL has no version header; start directly with SELECT, WITH or
  PARAMETER.`). Solo se permite una sentencia.
- `PARAMETER name TYPE [NULL];` declara en orden un parámetro tipado en tiempo de ejecución;
  `:name` lo referencia. Los tipos son `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`,
  `TIME`, `TIMESTAMP` y `TIMESTAMPTZ`. Las declaraciones duplicadas son `E_DUPLICATE`.
- Las definiciones `WITH` y las tablas derivadas tienen ámbito léxico, deben tener nombre y
  referenciarse por alias, y pueden ser compartidas por varios padres; los nodos compartidos se
  ejecutan una vez por actualización. Los nombres duplicados, las referencias desconocidas y
  los ciclos son `E_DUPLICATE`, `E_REFERENCE` y `E_CYCLE`.
- Una relación de tabla usa una ruta cualificada `<source>.<table>` (los componentes
  cualificadores adicionales se conservan). Una relación derivada requiere un alias. Las
  uniones admiten `INNER`, `LEFT`, `RIGHT` y `FULL` con `OUTER` opcional y una expresión `ON`
  booleana arbitraria; las uniones `NATURAL` y `CROSS` no se admiten (`E_SYNTAX`). Una
  relación entre paréntesis conserva la agrupación y los paréntesis explícitos.
- Las expresiones admiten aritmética (`+`, `-`, `*`, `/`, signos unarios), comparaciones,
  `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`, `OR`, `NOT`, `COALESCE`
  con al menos dos argumentos, `CASE WHEN ... THEN ... ELSE ... END` (se requiere `ELSE`),
  literales tipados (`NULL`, `TRUE`, `FALSE`, cadena, entero, decimal, `DATE`, `TIME`,
  `TIMESTAMP`, `TIMESTAMPTZ`) y agregados `COUNT(*)`, `COUNT([DISTINCT] expr)`,
  `SUM`/`MIN`/`MAX`/`AVG` (con `DISTINCT` opcional). Las llamadas a funciones generales son
  `E_SYNTAX`.
- `REPORT GROUP BY` acepta claves de orden (una ruta de campo con `ASC`/`DESC` y `NULLS
  FIRST`/`NULLS LAST` opcionales); es metadato de presentación y no realiza agrupación
  relacional. `ORDER BY` controla el orden de las filas del resultado. `GROUP BY` con agregados
  realiza agrupación relacional; `HAVING` filtra grupos.
- `COUNT(*)` cuenta filas; `COUNT(field)` cuenta entradas no NULL; `SUM` y `AVG` devuelven
  decimales exactos; `MIN` y `MAX` conservan el tipo del operando; `COUNT` devuelve un entero.
  Los agregados ignoran las entradas NULL y un grupo totalmente NULL devuelve NULL. `AVG`
  redondea a seis decimales. La agregación y la agrupación se evalúan localmente con aritmética
  decimal exacta después de materializar las entradas: una entrada con más de 38 dígitos
  significativos, un valor no numérico en un agregado numérico, un resultado no representable o
  desbordamiento, un valor no finito o un valor que no cabe en su tipo de salida falla con
  `E_UNREPRESENTABLE`. La escala decimal declarada de una columna SQLite es parte de su valor
  (`NUMERIC(12,2)` devuelve `"40.00"`). El orden decimal usa comparación numérica, así que `10`
  se ordena después de `9`.

**Semántica de comparación local.** Una unión o predicado de composición/local compara valores
SQLite materializados. La igualdad de texto es igualdad exacta de puntos de código Unicode
(SQLite `BINARY`), independiente de las colaciones del origen. Ambos operandos deben ser
enteros/booleanos o ambos deben ser texto/fecha/hora/marca temporal; un operando decimal
exacto, de punto flotante o binario es `E_TYPE` porque SQLite no puede compararlo sin pérdida,
y los tipos incompatibles también son `E_TYPE`. En cambio, una unión o predicado de hoja sigue
la comparación de su controlador de origen; las consultas numéricas de SQLite se rebajan a
materialización local para que los predicados y el orden heredados de Number sigan la ruta
local. MySQL no tiene `FULL JOIN`; la ejecución lo rechaza con `E_UNSUPPORTED`. El comprobador
advierte que una clave de unión no tiene unicidad probada y que las lecturas de varios orígenes
son independientes, no una transacción.

Los diagnósticos del lenguaje usan `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`,
`E_GENERATION`, `E_STALE` y `E_CANCELLED`. Un diagnóstico de sintaxis o semántica lleva un
`span` de bytes UTF-8 basado en cero, con fin exclusivo, cuando se conoce. Las superficies de
autoría de la CLI agregan `E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT` y `E_INTERNAL`. Los
códigos de salida son propiedad de [`cli-spec.md`](cli-spec.html); en este archivo, los fallos
de validación o perfil salen con 6, los conflictos de destino o `--if-match` con 7, los errores
de uso con 1 y un fallo interno de autoparse de emit con 9.

### 0.2 Proyección independiente del diseño (independiente)

El perfil independiente implementa proyección independiente del diseño: la lista explícita
de salidas de una consulta, no un diseño de informe, determina lo que expone. Una hoja expone
exactamente sus campos listados, bajo sus claves de salida, en orden; una consulta de
composición expone sus salidas ordenadas. Los campos necesarios solo para uniones, filtros o
agrupación se leen internamente pero no forman parte del resultado público. `SELECT *` requiere
metadatos de catálogo: `check` sin conexión lo rechaza con `E_UNSUPPORTED`, mientras que `run` o
`--live`/`--snapshot` lo vincula contra el catálogo. `check`/`run` examinan gramática, símbolos,
referencias, salidas y vinculaciones (y los campos/tipos físicos solo con `--live` o una
instantánea).

El perfil de documento moderno persiste las mismas salidas públicas ordenadas explícitas como
revisión 5 (§2.2). El perfil de edición heredado `MADQL 1;` sigue exigiendo que cada campo del
esquema capturado se liste explícitamente y los almacena todos como campos de consulta de la
hoja en el documento; esa regla heredada se describe en §2.2.1 y §4–§5.

### 0.3 Estado e historia

La primera propuesta suponía que una hoja tenía una lista `SELECT` almacenada. El almacén
heredado no la tiene: el `SELECT` generado de una hoja dependía de los campos activos, y el
perfil de edición heredado exige que un programa de hoja nombre todos los campos almacenados.
La Etapa 3C añade la extensión de revisión 5 que almacena salidas públicas ordenadas
explícitas, campos internos ocultos, expresiones, uniones, agrupación, ordenación, claves de
grupo de informe y declaraciones de parámetros para documentos modernos; `madql save|emit|apply`
y `check --for-save` ahora usan esa ruta para texto moderno candidato 2 mientras conservan la
ruta heredada `MADQL 1;` para documentos existentes.

| Capacidad | Maestro actual | Notas |
| --- | --- | --- |
| Análisis/comprobación/ejecución independiente | **Implementado** | `run`/`check`/`plan`, alias `madql`, `demo`; gramática candidato 2 |
| Vinculación y autorización independientes de origen | **Implementado** | archivo de vinculaciones o `--against`; modos de credenciales separados |
| Parámetros tipados independientes, presupuestos y decimales exactos | **Implementado** | `--param`/`--params`, `--max-rows`/`--max-bytes`/`--max-temp-bytes`, materialización local |
| Persistencia de documento moderno | **Implementado (revisión 5)** | `madql save`, contenedor 1.1 `madql-definition`, tablas de definición normalizadas e identidades de puente |
| Emit/apply/check de documento moderno | **Implementado** | emisión canónica, emparejamiento semántico de salidas, preservación de diseño, `check --for-save` con instantánea/en vivo |
| Parámetros de documento e identidad de publicación | **Implementado** | `refresh`/`export --param/--params`; resumen de declaración y huella de valor con clave del recibo versión 2 |
| Perfil de edición heredado `MADQL 1;` | **Implementado, acotado** | `madql save|emit|apply`, `check --for-save`; una tabla por hoja, todos los campos, predicados y un orden; véase §4–§6 |
| Versión estable pública `v0.8.0` | **No incluido** | sin comandos MADQL ni de autoría en la versión etiquetada |

El objetivo a largo plazo no ha cambiado: definir una consulta de varios orígenes que pueda
entenderse y usarse sin un diseño de informe. Los perfiles independiente y de documento moderno
lo entregan hoy; el perfil heredado permanece solo como el límite temporal `MADQL 1;`.

---

## 1. Qué es MADQL y qué no es

MADQL tiene tres perfiles operativos, todos implementados en el maestro actual. El **perfil
independiente** (§0) define sus propias consultas; el llamador vincula los nombres de origen a
orígenes de datos configurados, y las salidas explícitas determinan el resultado; no se requiere
`.mad`, grafo de informe ni diseño. El **perfil de documento moderno** (§2–§3) persiste un
programa moderno candidato 2 en un documento `.mad` de revisión 5, emite texto canónico a partir
de la estructura almacenada, aplica ediciones compatibles preservando la identidad de diseño, y
ejecuta la definición almacenada en la actualización con parámetros tipados. El **perfil de
edición heredado** (§4–§6) sigue siendo la proyección textual temporal del grafo de consulta
histórico `MADQL 1;`: una tabla por hoja con todos los campos capturados, predicados opcionales
y un orden, y una consulta de composición que une hijos almacenados por igualdad. Los comandos
de documento actuales son `madql save`, `madql emit`, `madql apply` y `check --for-save`.

| Asunto | Responsable |
| --- | --- |
| Gramática objetivo, referencias de origen, proyección, semántica estática, texto canónico, forma del resultado | este archivo |
| Ejecución independiente, vinculaciones de origen, autorización, credenciales, envolturas de salida, intercambio de diseño | [`cli.md`](cli.html) y [`cli-spec.md`](cli-spec.html) |
| Asignación al grafo de consulta y reglas de preservación para los perfiles de documento | este archivo |
| Traducir un `SELECT` pegado en una consulta | [`sql-entry.md`](sql-entry.html) |
| Formato de documento y almacén, identidad de fila de consulta, filas de diseño, extensión de revisión 5 | [la especificación del formato `.mad`](../README.html), `MAD/Source/rptq/store/MADStoreSchema.m` y `MAD/Source/MADQL/MADQLDocumentPersistence.h` |

Tres reglas se cumplen en todos los perfiles:

1. **Ningún secreto ni extremo está en el programa.** En el perfil independiente el llamador
   vincula un nombre lógico de origen a un origen configurado y aporta la autorización. En los
   perfiles de documento, el símbolo de origen nombra una fila `RptqDatabase` almacenada (o un
   origen del archivo de vinculaciones para `save`); el documento registra extremos no secretos,
   nunca credenciales. El programa nunca contiene host, puerto, base de datos, usuario,
   contraseña ni cadena de conexión.
2. **Ningún diseño está en el programa.** Los programas independientes no tienen ninguno. Los
   perfiles de documento preservan el diseño, vinculan los elementos de diseño a campos de
   salida públicos estables y nunca expresan el diseño en el texto del programa; `save` genera
   un diseño de tabla y el intercambio de diseño es una superficie de CLI separada.
3. **Las salidas son asunto del programa.** Los programas modernos exigen salidas explícitas,
   y estas determinan las columnas públicas del resultado persistido; los campos usados solo
   para uniones, filtros, agrupación u ordenación permanecen privados. El perfil heredado
   `MADQL 1;` conserva su regla más estrecha de todos los campos capturados en la hoja.

Los perfiles de documento preservan identidad de consulta, diseño, grupos, orígenes y
metadatos. `save` crea un documento nuevo; `apply` escribe un archivo nuevo y nunca edita su
entrada en el lugar.

### 1.1 Perfiles implementados

| Capacidad | Perfil independiente | Perfil de documento moderno | Perfil de edición heredado `MADQL 1;` |
| --- | --- | --- | --- |
| Documento base | Opcional; ninguno requerido | Creado por `save`; requerido para `emit`/`apply` | Requerido para `emit`/`apply`; `save` crea uno |
| Vinculación de origen | El llamador vincula nombres lógicos a orígenes configurados | Símbolos lógicos de origen persistidos en `RptqMADQLSource`; extremos no secretos en filas `RptqDatabase` existentes | Símbolos de origen derivados de nombres de hoja o del nombre del documento |
| Autorización | El llamador aporta credenciales fuera del texto | El llamador aporta credenciales en la actualización; `emit`/`apply` son sin conexión | El llamador aporta credenciales solo para captura en vivo; `emit`/`apply` sin conexión |
| Proyección de hoja | Salidas ordenadas explícitas | Salidas públicas ordenadas explícitas; campos privados ocultos; `SELECT *` vinculado contra el catálogo | Lista explícita de cada campo del esquema capturado; claves por defecto nombres de campo |
| Expresiones, uniones, agrupación | Gramática candidato 2 completa | Árboles de expresión/unión/relación/grupo/orden persistidos | Predicados sobre campos y valores literales; uniones de igualdad simples; agregados/`GROUP BY` rechazados |
| Parámetros | Parámetros tipados declarados en `run`/`check`/`plan` | Declaraciones persistidas en `RptqMADQLParameter`; suministradas en `refresh`/`export`; sin valores predeterminados | Sin declaraciones de parámetros en el documento; el `check --for-save` heredado rechaza `--param`/`--params` con `E_UNSUPPORTED` |
| Esquema de resultado | Definido por el programa | Salidas públicas de la raíz; `describe`/`query`/`validate` informan del controlador `madql` | Campos del documento activos más requeridos |
| Persistencia | Solo texto | Tablas normalizadas de revisión 5 más texto canónico/resumen | Filas heredadas del grafo de consulta |
| Apply | No aplicable | Emparejamiento semántico de salidas; ediciones de alias/reordenamiento/predicado/unión/orden preservan diseño e identidades de campo | Sustituye predicados y un orden; cambios estructurales rechazados |

El compilador existente de entrada SQL no lo usan `madql save`/`emit`/`apply`: la entrada SQL
reemplaza una consulta mediante borrar y recrear y puede dejar huérfanas referencias de
diseño. El perfil de documento moderno usa la extensión de revisión 5 más filas puente estables
de consulta/campo; el perfil heredado usa las fábricas del grafo de consulta, preserva la
identidad de campo existente y rechaza un cambio estructural (`E_UNSUPPORTED`) en lugar de
recrear una consulta.

---

## 2. Representación del documento y proyección

### 2.1 La definición almacenada y el grafo de consulta

Un documento heredado almacena un grafo de filas `RptqQuery`. Cada consulta posee cero o más
filas `RptqQueryTable` (una `RptqDatabaseSchemaTable` o una `upstreamQuery`), un
`RptqQueryField` por campo de esquema, `RptqQueryLinks`, filas `RptqQueryPredicate` combinadas
con AND, filas `RptqQueryGroup` (campo, dirección, peso y secciones de grupo de informe), y
`sqlSourceText`/`override`/`overrideText`/`cachedText`. Estas entidades y columnas se declaran
en `MAD/Source/rptq/store/MADStoreSchema.m`; los tipos de unión están en
`MAD/Source/MADQueryLinkType.h` y los operadores de predicado en `MAD/Source/MADPredicateOperator.h`.

Un **documento MADQL moderno de revisión 5** conserva ese almacén portátil y añade las tablas
de extensión normalizadas `RptqMADQL*`. `RptqMADQLProgram` tiene una fila marcadora con
`formatVersion` (1), `languageVersion` (1), `definitionDigest` (`sha256:` más 64 dígitos
hexadecimales en minúsculas del texto canónico), `rootNodeID` y texto canónico retenido. El
árbol normalizado almacena símbolos `RptqMADQLSource` ordenados (cada uno apuntando a una fila
`RptqDatabase` no secreta), declaraciones `RptqMADQLParameter`, filas `RptqMADQLQueryNode` con
IDs de nodo estables (`q0`, `q1`, … en orden de origen) y ámbito léxico, `RptqMADQLSelectItem`,
`RptqMADQLRelation` (árboles de tabla/derivada/unión con tipos de unión explícitos, expresiones
ON y paréntesis), `RptqMADQLExpression`/`ExpressionArgument` y `RptqMADQLNamePath`, y
`RptqMADQLOrderKey` (que separa el `ORDER BY` de filas del `REPORT GROUP BY`). `RptqMADQLOutput`
asigna las salidas públicas ordenadas de cada nodo a filas puente `RptqQueryField` estables;
cada nodo de consulta también tiene una fila puente `RptqQuery`. Las filas estructuradas son
autoritativas; el texto canónico es secundario, se regenera a partir de las filas y se verifica
contra el texto retenido y el resumen en cada lectura. No se almacenan credenciales, valores de
parámetros en tiempo de ejecución, valores predeterminados ni filas de resultado.

El contenedor escribe la versión menor 1 de la cabecera y `requirements.plist` declarando
`madql-definition` y `query-composition` (véase el [capítulo del contenedor](../02-container.html));
un lector más antiguo lo rechaza antes de abrir el almacén. Abrir, validar o emitir nunca
reescribe el archivo. Una definición dañada, parcial, ausente, duplicada, de versión desconocida
o no coincidente falla con `MADStoreErrorInvalidMADQLDefinition` y `reason`
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, errores de
referencia colgante/ciclo/mapeo); no hay recurso de respaldo al grafo de consulta heredado.

### 2.2 Salidas de hoja, campos activos y proyecciones almacenadas

Una consulta de hoja heredada no tiene una lista `SELECT` almacenada. Su `SELECT` generado es
el conjunto de campos que requieren los elementos de datos, elementos de agregado, elementos de
código de barras, enlaces, grupos y consumidores posteriores del informe —
`MADQueryActiveQueryFields` — y los nombres de columna son alias generados
`"<queryAlias>"."<schemaField>"` ordenados por el alias
(`MADQuerySelectExpressionActiveFields`). La forma de todos los campos es una vista previa del
diseñador; la actualización usa el conjunto activo. Las columnas `outputKey`/`outputIndex`
existen en cada fila de campo, pero el compilador de hoja heredado las ignora. Una consulta de
composición heredada usa `orderedOutputFieldsWithError:` (campos con una `outputKey` no vacía
ordenados por `outputIndex`).

Un nodo de consulta moderno de revisión 5 almacena `projectionMode = 1` (salidas públicas
explícitas). Sus filas `RptqMADQLOutput` ordenadas definen las columnas públicas del resultado
en el orden escrito, con claves estables; las vinculaciones y las filas `RptqMADQLSelectItem`
preservan los alias y el orden de proyección. Los campos usados solo en uniones, filtros,
agrupación, ordenación o salidas hijas permanecen como salidas internas del nodo (campos
privados/ocultos) y nunca se exponen como salidas de la raíz ni como campos de diseño salvo que
se seleccionen explícitamente. Los elementos de diseño, grupos, ordenaciones, enlaces,
predicados y fórmulas se vinculan a la identidad `RptqQueryField` estable de la salida pública
de la raíz; un elemento no puede vincularse a un campo oculto o interno. Una raíz sin salidas
públicas no es válida.

#### 2.2.1 Proyección de hoja en MADQL 1

El perfil heredado `MADQL 1;` no acepta `SELECT *`: el analizador lo rechaza con
`E_UNSUPPORTED`. Exige que un programa de hoja liste cada campo del esquema capturado
exactamente una vez, en cualquier orden; `save` almacena un `RptqQueryField` por campo de
esquema y `emit` los escribe en orden canónico de nombre de campo. Las columnas de ejecución de
un documento heredado guardado siguen siendo los campos activos más requeridos de §2.2, no el
orden escrito del programa: el diseño de tabla generado vincula los campos de salida de
izquierda a derecha en el orden de salida del programa, y la actualización selecciona los
campos que requieren el diseño, los enlaces, los grupos y los padres. Un alias de salida de
hoja es rechazado con `E_UNREPRESENTABLE` por `save`, `check --for-save` con una instantánea,
`apply` y `emit`.

Los programas modernos candidato 2 pueden usar `SELECT *` (resuelto contra el catálogo y
almacenado como el elemento estrella, nunca expandido a columnas ocultas), alias de salida
explícitos, proyecciones de subconjunto, salidas ordenadas, expresiones, `DISTINCT`, agrupación
y relaciones `WITH`/derivadas dinámicas. `madql save` persiste esas salidas como la proyección
pública; `madql apply` empareja salidas por identidad semántica en lugar de solo por ordinal.

#### 2.2.2 Una hoja con diseño, grupo y requisito de padre

Tome una hoja heredada `Customer` con los campos `CustomerID`, `CompanyName`, `City`, `Phone` y
`Country`; su diseño muestra `CompanyName`, la consulta agrupa por `City`, y un padre de
composición une por `CustomerID`. El motor selecciona `CompanyName` (elemento), `City` (grupo)
y `CustomerID` (campo requerido por el padre), produciendo los alias generados
`"Customer0"."City"`, `"Customer0"."CompanyName"` y `"Customer0"."CustomerID"`, ordenados por el
alias completo. `Phone` y `Country` no están activos. Añadir una etiqueta `Phone` lo agrega al
conjunto activo; eliminar referencias quita campos a menos que otro elemento, enlace, grupo o
padre los requiera. Sin diseño, grupo, enlace ni requisito de padre, el conjunto activo está
vacío y la actualización heredada falla con el código 5774. En un documento moderno de revisión
5 el diseño se vincula solo a salidas públicas explícitas; añadir una salida requiere editar el
programa y volver a aplicarlo, y una salida referenciada por el diseño no puede eliminarse.

#### 2.2.3 Los modos de selección de campos

| Modo | Qué se selecciona | Dónde se usa | Direccionable por un consumidor |
| --- | --- | --- | --- |
| Activo más requerido (actualización heredada) | Campos de elementos, enlaces, grupos y requeridos posteriores | `MADQueryFull` con `onlyActiveFields:YES`; actualización heredada | Cada columna seleccionada en el resultado de la hoja |
| Todos los campos | Cada campo de cada tabla de consulta | Vista previa del diseñador; respaldo de `query` de `serve`; `SQLOnlyActiveFields:NO` | No; no es el resultado de la actualización |
| Salidas públicas ordenadas explícitas (independiente y revisión 5) | Salidas públicas; los campos internos/privados quedan ocultos | Ejecutor independiente; actualización, diseño y exportación de documento moderno | Solo las salidas públicas |

#### 2.2.4 Encontrar el esquema efectivo

Las columnas efectivas de una hoja heredada dependen del contexto del documento: sus elementos
de diseño, enlaces, grupos y los campos requeridos por el padre. Las columnas públicas de un
nodo de revisión 5 son sus salidas ordenadas almacenadas.

| Superficie | Qué informa | ¿Es el esquema efectivo? |
| --- | --- | --- |
| `mad describe` de una sola ejecución | Las columnas/claves de salida de campos activos compilados de una hoja heredada; las salidas públicas ordenadas de un nodo componedor o de revisión 5; un documento de revisión 5 informa `driver: "madql"` | Sí para las salidas públicas de un nodo de revisión 5/componedor; la salida de hoja heredada es la proyección activa, no el esquema de resultado retenido |
| `serve` `describe` con `query` | Cada campo por tabla de una hoja bajo claves de alias almacenado, o las salidas ordenadas de un nodo componedor; funciona antes de la actualización | No para una hoja; es la lista de campos candidata, no las columnas del resultado |
| `layout-model --query N` | Secciones, elementos, vinculaciones de campo | No; muestra qué campos selecciona el diseño |
| `node-result --query N` | Las `columns` y `rows` reales del resultado retenido | Sí, tras una actualización; autoritativo para una hoja y un nodo |
| `export --query N --format json` | Las columnas y filas reales del nodo | Sí; `json-report` es solo para la raíz |
| `mad query` de una sola ejecución | SQL generado para una consulta heredada/composición; texto MADQL canónico con `driver: "madql"` para un documento de revisión 5 | El SQL o programa canónico, no un esquema |
| `serve` `query` | SQL de todos los campos primero, respaldo de SQL activo | No; el respaldo es una vista previa, no la consulta de actualización |

`mad describe` de una sola ejecución deriva las columnas de hoja heredada de la consulta de
campos activos compilada e informa claves de alias de consulta generadas; `serve` `describe`
informa cada campo de las tablas de consulta de la hoja usando claves de alias almacenado. Un
documento de revisión 5 informa `driver: "madql"` con sus salidas públicas ordenadas y omite
las tablas de salida sintéticas de `tables`; `mad validate` valida la definición almacenada
(marcador, versión, resumen, árbol, puente y texto canónico) y con `--live` la vincula contra el
catálogo en vivo. `mad query` en un documento de revisión 5 imprime el texto MADQL canónico e
incluye el grafo de puente en `--json`. `mad inspect` enumera las filas puente de consulta
almacenadas de un documento de revisión 5 y nunca reescribe el archivo. `node-result` o una
exportación de nodo sigue siendo la lectura autoritativa de las columnas y el orden reales del
resultado.

#### 2.2.5 El contrato de esquema público (implementado para revisión 5)

La revisión 5 resuelve la pregunta anterior del esquema público para documentos modernos. Cada
nodo almacena el modo de proyección 1: sus salidas públicas ordenadas son las únicas columnas
visibles hacia fuera; los campos internos, claves de unión, expresiones de filtro/grupo/orden y
salidas hijas son estado privado del nodo y no se exponen en la raíz salvo que se seleccionen.
Los documentos heredados de revisiones 2–4 conservan sin cambios el comportamiento de activo
más requerido y nunca se migran de forma implícita.

| Diseño | Esquema público | Claves de unión | Estado |
| --- | --- | --- | --- |
| A. Solo salidas | Campos `outputKey` en orden `outputIndex` | Una clave de unión del padre debe ser una salida | Sustituido por B para revisión 5 |
| B. Salidas más claves ocultas | Salidas públicas explícitas más campos internos/privados | Los campos privados pueden usarlos el nodo pero no se exponen hacia fuera | Implementado para documentos modernos de revisión 5 (modo de proyección 1) |
| C. Activo más requerido | Todo el resultado activo más requerido | Cualquier campo del esquema | Conservado para documentos heredados de revisiones 2–4 |

### 2.3 Alias de tabla, orígenes y nombres de entrada

Una `RptqQueryTable` heredada lleva un alias almacenado; la entrada SQL calcula alias y el SQL
generado usa un alias de consulta separado que lleva el índice. El perfil de edición heredado
acepta un alias `AS` opcional en cada entrada, lo almacena y lo emite; el alias de entrada de
una hoja toma por defecto su nombre de tabla. `apply` exige que el nombre de tabla y el alias
de un programa de hoja heredado sean iguales a los valores almacenados y rechaza cambios. Los
programas modernos persisten símbolos lógicos de origen en `RptqMADQLSource` con independencia
de los nombres y alias de consulta; varios símbolos de origen pueden resolverse a una fila
`RptqDatabase` (por ejemplo `employees` y `periods` compartiendo un archivo SQLite), y las rutas
de tabla cualificadas se persisten en `RptqMADQLNamePath` con componentes decodificados y
banderas de comillas. Los símbolos de origen, las vinculaciones físicas de tabla y la
estructura de raíz/anidada son estructurales en `apply` moderno: añadirlos, eliminarlos o
revincularlos se rechaza con `E_UNSUPPORTED` (`source_binding_change`/`structural_change`).

Las entradas de una consulta moderna son rutas de tabla (`<source>.<table> [AS alias]`), tablas
derivadas (`(query) AS alias`) o nombres `WITH`; las referencias se cualifican por alias y
deben resolverse dentro del ámbito léxico. Los alias de entrada son únicos dentro de una
consulta; los alias duplicados son `E_DUPLICATE`/`E_SYNTAX` según corresponda. La impresora
canónica siempre emite un alias `AS` explícito para relaciones de tabla y relaciones derivadas.

### 2.4 Uniones y predicados

El almacén heredado guarda enlaces con `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`,
`RIGHT OUTER` y `FULL OUTER`. En el perfil de edición heredado el programa acepta solo `INNER`,
`LEFT`, `RIGHT` y `FULL`, cada uno con una igualdad `ON` (`OUTER` opcional); otras palabras de
unión son errores de sintaxis. Los `INNER` y `EQUI` almacenados se leen como uniones internas;
los enlaces almacenados `NATURAL` y `CROSS` se rechazan (`E_UNREPRESENTABLE`) en lugar de
emitirse silenciosamente como `INNER JOIN`. Una hoja heredada lee exactamente una tabla y no
tiene uniones; una consulta de composición conecta cada entrada con una igualdad.

Un predicado heredado tiene un operador (`=`, `<>`, `>`, `>=`, `<`, `<=`), un campo izquierdo y
un campo derecho o una cadena de valor almacenada; los predicados se combinan con AND en el
orden escrito. No hay `OR`, `IN`, `LIKE`, `BETWEEN`, función, subconsulta, `NOT`, `IS NULL` ni
literal `NULL` en la gramática heredada. Una cadena literal que contiene una barra invertida es
`E_UNREPRESENTABLE`. El predicado almacenado conserva solo la cadena decodificada; la emisión
elige el entrecomillado según el tipo de controlador del campo izquierdo. Un valor comparado con
un campo izquierdo de tipo numérico debe ser un literal numérico SQL seguro (`[+-]?` dígitos
ASCII con un punto decimal opcional; sin espacio en blanco, exponentes, comillas ni sintaxis
SQL); de lo contrario save/check/apply/emit rechazan con `E_UNREPRESENTABLE` en lugar de
inyectarlo sin comillas. Los campos izquierdos no numéricos siempre emiten un literal entre
comillas simples, incluso cuando el valor parece numérico. Un valor en el lado izquierdo se
rechaza (`E_UNREPRESENTABLE`).

Los programas modernos de revisión 5 almacenan árboles de expresión completos: relaciones de
unión con `INNER`, `LEFT`, `RIGHT`, `FULL` (con `OUTER` opcional), expresiones `ON`
arbitrarias, árboles de unión entre paréntesis y alias explícito por relación; los predicados y
expresiones preservan el tipo de literal, el texto entero/decimal y la escala exacta, booleano,
`NULL`, tipo de literal temporal y texto de zona horaria, operadores, ramas `CASE`, argumentos
`COALESCE`, agregados (con `DISTINCT` y `*`) y referencias de parámetro. Las uniones `NATURAL`
y `CROSS` no están en la gramática moderna (`E_SYNTAX`). La emisión canónica imprime `AS`
explícito, uniones inequívocas, paréntesis necesarios y ortografía exacta de literales; la
estructura, no el texto, es autoritativa. Las comparaciones locales usan la semántica de §0.1.1;
MySQL rechaza `FULL JOIN` con `E_UNSUPPORTED`.

### 2.5 Los grupos son presentación además de definición

Un `RptqQueryGroup` heredado es tanto una clave de orden a nivel de consulta como el propietario
de las secciones de cabecera/pie de grupo del informe. El generador SQL heredado nunca emite
`GROUP BY`; la agrupación y la agregación se calculan sobre la tabla SQLite materializada. El
perfil de edición heredado rechaza `GROUP BY` y salidas agregadas en un programa con
`E_UNREPRESENTABLE` («use layout group bands»); `emit` omite los grupos y `apply` preserva cada
grupo y sus secciones.

Los programas modernos distinguen tres cláusulas que se almacenan y emiten por separado:
`GROUP BY` relacional (con `HAVING` opcional y salidas agregadas) reduce filas en el resultado
materializado; `REPORT GROUP BY` es metadato de presentación persistido para claves de grupo de
informe (claves de orden, no una cláusula de agrupación agregada) y se preserva en
emit/apply; `ORDER BY` controla el orden de filas del resultado persistido, incluida la
dirección y `NULLS FIRST`/`LAST` (la emisión canónica escribe `ASC`/`DESC` y solo `NULLS FIRST`
cuando es explícito; `NULLS LAST` es el valor predeterminado y se omite). El orden de filas y
las claves de grupo de informe permanecen distintos; una clave `REPORT GROUP BY` no implica
agrupación relacional ni anula `ORDER BY`. La agrupación de presentación del informe y los
elementos agregados siguen ejecutándose sobre el resultado materializado.

### 2.6 Composición e informes por nodo

Cada nodo de una composición es un informe completo con su propia consulta y diseño; la raíz es
el nodo predeterminado del documento, no el único informe ([Informes de composición](../composition.html)).
Un nodo no raíz que no está aguas arriba de la raíz sigue siendo un informe legal y visible. Un
nodo puede ser consumido por más de una consulta y a cualquier profundidad finita; el grafo debe
ser acíclico. Los documentos modernos de revisión 5 almacenan los nodos intermedios/`WITH`
compartidos una vez, con clave por ID de nodo estable, y los ejecutan una vez por actualización.
`madql emit` imprime la definición estructurada almacenada; `madql apply` rechaza añadir,
eliminar o reordenar bloques de consulta, definiciones `WITH` o relaciones derivadas
(`structural_change`), mientras preserva los nodos no tocados y sus identidades de
puente/diseño.

---

## 3. Persistencia de documentos y perfil de autoría

El perfil de documento moderno está implementado en el maestro actual mediante
`check --for-save`, `madql save`, `madql emit` y `madql apply`, respaldado por
`MADQLDocumentPersistence`, `MADQLDocumentAuthoring`, `MADQLDocumentRefresh` y la extensión del
almacén de revisión 5. El texto del programa no contiene ids de almacén ni la palabra clave
`ID`: los orígenes, las consultas y las salidas se nombran con símbolos locales del programa y
alias. `save` asigna identidades de almacén y escribe un documento nuevo de revisión 5; `emit`
lee un documento existente; `apply` escribe un documento nuevo a partir de una base.

### 3.1 Ejemplos de programa

Un programa moderno de un solo origen guardado en `sales.mad` es:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
```

`madql emit sales.mad` regenera texto canónico a partir de la estructura almacenada:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

La impresora canónica usa indentación de cuatro espacios, expande las listas `SELECT` de varios
elementos y `ORDER BY` de una sola clave a una clave por línea, escribe alias `AS` explícitos,
palabras clave en mayúsculas e identificadores solo entrecomillados cuando es necesario;
termina con un punto y coma y un LF final y nunca incluye comentarios, spans ni espacios en
blanco de la entrada. Emite las declaraciones `PARAMETER` primero en orden de declaración;
`GROUP BY`, `HAVING`, `REPORT GROUP BY` y `ORDER BY` aparecen en ese orden; las uniones imprimen
`INNER JOIN`/`LEFT OUTER JOIN`/`RIGHT OUTER JOIN`/`FULL OUTER JOIN`; los literales preservan la
ortografía entera/decimal exacta y las palabras clave temporales (`DATE`/`TIME`/`TIMESTAMP`/
`TIMESTAMPTZ` las cadenas van entre comillas simples). Reanalizar el texto canónico y volver a
emitirlo es idéntico byte a byte.

Un programa parametrizado guardado y actualizado desde la línea de comandos:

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

La definición almacenada preserva el orden de declaración, los tipos y la precisión/escala/
anulabilidad; los valores de tiempo de ejecución nunca se almacenan.
`mad refresh parameter.mad --param minimum=1` vincula y valida el valor antes de las
credenciales o conexiones de origen; `mad export parameter.mad --format csv --param minimum=1
--out rows.csv` hace lo mismo para una exportación en vivo. Omitir un parámetro declarado,
suministrar un valor desconocido o duplicado, un tipo no coincidente, un null para una
declaración no nula o un decimal fuera de su precisión/escala falla antes de abrir ningún
origen; se preserva la publicación anterior.

El perfil de edición heredado `MADQL 1;` sigue estando disponible para documentos heredados. Su
forma estrecha se muestra en §4–§6: una hoja lista cada campo del esquema capturado, los
predicados comparan un campo con un valor o campo, y las consultas de composición unen hijos por
igualdad.

### 3.2 Alcance y límites de representabilidad

La representabilidad de documento moderno (revisión 5) cubre los constructos candidato 2
admitidos por §0.1.1 y persistidos por la extensión normalizada: declaraciones y referencias
`PARAMETER`; consultas `WITH`/derivadas anidadas y nodos compartidos; salidas públicas
ordenadas, alias, `SELECT *`, `DISTINCT`; expresiones, `CASE`, `COALESCE`, agregados,
`GROUP BY`, `HAVING`, `REPORT GROUP BY`; literales tipados; uniones `INNER`/`LEFT`/`RIGHT`/`FULL`
con `ON` arbitrario; `ORDER BY` con `NULLS FIRST`/`LAST`; y múltiples símbolos de origen.
`save` requiere vinculaciones de origen y un esquema de `--snapshot` o captura en vivo; el
documento resultante es contenedor 1.1 con `madql-definition` y `query-composition` y almacén de
revisión 5. La extensión rechaza un programa cuyo plan no tiene tabla de origen física vinculada
(`missing_source`), cuya expresión/literal/tipo no puede representarse exactamente, o cuya
estructura almacenada falla la vinculación de relectura, en lugar de escribir un documento con
pérdidas. `apply` requiere un documento de revisión 5 existente y rechaza cambios de símbolos
de origen o de vinculación física, añadir/eliminar/reordenar bloques de consulta, definiciones
`WITH` o relaciones derivadas, emparejamientos de salida ambiguos, eliminar una salida
referenciada por el diseño (`removed_field_referenced` con identificadores de
elemento/grupo/fórmula/orden/enlace/predicado dependientes) y cambios al tipo o escala decimal
de una salida referenciada por el diseño (`incompatible_type_change`). Los elementos de fórmula
son texto de origen almacenado y esta compilación no los evalúa ni los renderiza: durante
`apply`, las referencias de salida se resuelven a partir de los tokens originales de la fórmula
frente al ámbito de consulta o de diseño al que pertenece el elemento de fórmula y se sustituyen
simultáneamente cuando cambian los alias de salida, preservando las formas de referencia
repetidas, cualificadas, sin comillas y entrecomilladas/escapadas con corchetes, llaves, llaves
de dólar, comillas invertidas y comillas dobles, mientras que los literales, comentarios,
rótulos, metadatos y nodos no relacionados quedan sin cambios. Una fórmula cuya sintaxis o
referencia no se pueda resolver con seguridad, o cuyo nuevo nombre no pueda representarse en la
forma de token original, se rechaza antes de la publicación con `E_UNSUPPORTED` y el ID del
elemento de fórmula afectado.

Los valores materializados de la caché SQLite siguen una política de valores exactos: los
valores de punto flotante no finitos, el cero negativo en columnas de punto flotante tipadas
(la afinidad `REAL`/`NUMERIC` de SQLite normaliza su signo), los enteros no integrales o fuera
de rango incluido el desbordamiento sin signo, los decimales exactos mal formados o fuera de
rango, el texto que no se puede codificar como UTF-8 y los blobs más allá del límite de bytes
de SQLite se rechazan durante la vinculación/materialización con `E_UNREPRESENTABLE` en lugar
de convertirse en `NULL` o valores aproximados. El texto vacío, el texto con NUL incrustado,
los blobs de cero bytes y el `NULL` de SQL siguen siendo distintos. Una actualización fallida
no publica filas parciales y preserva la generación anterior.

La representabilidad heredada `MADQL 1;` sigue como antes:

| Constructo | Resultado | Notas |
| --- | --- | --- |
| Hoja que lee no exactamente una tabla | `E_UNREPRESENTABLE` | Divida en una consulta por tabla y una unión en una consulta de composición |
| Hoja que omite o repite un campo capturado | `E_UNREPRESENTABLE` | Los campos ausentes se nombran en orden ordenado |
| Salida agregada o `GROUP BY` en una consulta heredada | `E_UNREPRESENTABLE` | Los agregados del documento usan elementos de diseño y bandas de grupo |
| Más de una ordenación | `E_UNREPRESENTABLE` | Una consulta heredada almacenada tiene un campo de orden |
| Alias de salida de hoja | `E_UNREPRESENTABLE` | Una hoja heredada expone sus nombres de campo; use una proyección de composición |
| Clave de salida duplicada | `E_SYNTAX` | Diagnóstico del perfil de edición |
| Cadena literal que contiene una barra invertida | `E_UNREPRESENTABLE` | Los valores portátiles de predicado heredado no pueden almacenarla con seguridad |
| Alias de entrada de composición repetido | `E_UNREPRESENTABLE` | Una consulta de composición heredada no puede autounir la misma entrada |
| Uniones de composición distintas de entradas menos uno | `E_UNREPRESENTABLE` | Una igualdad por entrada unida |
| Palabras de unión `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | No están en la gramática de edición heredada |
| Aplicar un cambio estructural | `E_UNSUPPORTED` | Cambio de tabla, alias, campos, unión, entrada o vinculación de salida |

Guardar un programa heredado crea las filas de origen, el esquema, el grafo de consulta, las
secciones estructurales para nodos no raíz y un diseño de tabla editable generado para la raíz:
una etiqueta de título de cabecera de informe, encabezados de columna de cabecera de página y
campos de datos de detalle en el orden de salida del programa raíz. `save` siempre escribe
`"layout": true`; no crea un informe sin diseño.

---

## 4. Sintaxis concreta para el perfil de edición heredado `MADQL 1;`

La gramática moderna es §0.1.1. Esta sección registra la gramática histórica `MADQL 1;`
retenida solo por el perfil de edición heredado (`MADQLProgram`/`MADQLCheck` y
`MADCLIEditingProfile`). No añade ninguna palabra clave `ID` ni producción de identificador de
almacén. Sus palabras clave incluyen `MADQL`, `SOURCE`, `QUERY`, `ON`, `AS`, `SELECT`, `FROM`,
las palabras de unión (`INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`), `WHERE`, `AND`,
`GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`, `AVG`.

La forma concreta es:

- `MADQL version ;` debe iniciar el programa; una versión distinta de `1` es `E_VERSION`. Un
  programa moderno `SELECT`/`WITH`/`PARAMETER` no es sintaxis heredada: los comandos de autoría
  lo enrutan a la ruta moderna, y el analizador heredado mismo no lo acepta.
- `SOURCE name ;` declara un símbolo de origen; `QUERY name [ON source] AS SELECT ... FROM ...
  [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...];` declara cada consulta; `ROOT name;` nombra
  la consulta devuelta. Una consulta con `ON` es una hoja que lee tablas físicas de ese origen;
  una consulta sin `ON` es de composición sobre símbolos de consulta.
- Las entradas aceptan alias `AS` opcionales; una unión tiene una igualdad `field = field`; los
  predicados comparan un campo izquierdo con un campo derecho, una cadena o un entero y se
  combinan con AND; la ordenación tiene como máximo una clave en el perfil heredado; una hoja
  debe ser una sola consulta, y varias consultas requieren una raíz de composición. Agregados,
  `GROUP BY`, términos de ordenación más allá de uno, `SELECT *`, expresiones, `OR`, `IN`, `LIKE`,
  `BETWEEN`, `DISTINCT`, subconsultas y parámetros están fuera del perfil o gramática heredados.
- Los nombres entrecomillados usan comillas dobles con comillas duplicadas; las cadenas usan
  comillas simples con comillas duplicadas; los enteros son un `-` opcional y dígitos ASCII sin
  exponente. Una barra invertida en una cadena literal es `E_UNREPRESENTABLE`.
- El editor heredado rechaza la gramática moderna en tiempo de análisis; los comandos modernos
  no aceptan programas `MADQL 1;` y devuelven `E_VERSION`.

---

## 5. Semántica estática del perfil de edición heredado

El comprobador moderno (`MADQLChecker`/`MADQLBinder`) produce diagnósticos `E_SYNTAX`,
`E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`,
`E_UNSUPPORTED` y `E_LIMIT` con spans de bytes UTF-8 basados en cero con fin exclusivo. Los
diagnósticos del perfil de edición heredado proceden de `MADCLIEditingProfile` y usan
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` y `E_SNAPSHOT`, con un objeto de diagnóstico que
lleva `code`, `message`, `query` opcional, `field` opcional, `reason` opcional y `span`
(`startByte`/`endByte`, o `null`). `check --for-save` enruta los programas modernos candidato 2
al comprobador/vinculador compartido y valida `saveable` contra una instantánea o catálogo en
vivo; los programas heredados `MADQL 1;` usan las comprobaciones de representabilidad del perfil
de edición.

### 5.1 Espacios de nombres, identidad y pertenencia

1. Un símbolo de origen y un símbolo de consulta son nombres locales del programa. Cada símbolo
   de consulta debe ser único (`E_SYNTAX` en el perfil de edición heredado; `E_DUPLICATE` en el
   comprobador moderno). Los símbolos de origen y de consulta son espacios de nombres separados.
   Los programas modernos referencian orígenes mediante rutas de tabla cualificadas y nombres
   derivados/`WITH` mediante alias; los símbolos de consulta canónicos emitidos heredados son el
   nombre de consulta almacenado, `main` para una única consulta de informe sin nombre, o
   `q<queryID>` cuando no tiene nombre en un documento de varias consultas, con sufijos `_2`,
   `_3`, … para duplicados; los símbolos de origen heredados son el nombre de consulta hoja en
   una composición o el nombre de archivo del documento sin extensión para un informe de una
   hoja.
2. Ningún id de almacén aparece en un programa del perfil de documento. El `apply` heredado
   empareja cada consulta del programa con una consulta existente por `RptqQuery.name`
   almacenado (una única hoja sin nombre por posición); una consulta del programa que no
   coincide con ninguna existente es `E_BINDING`. El `apply` moderno empareja nodos de consulta
   almacenados estructuralmente y por vinculaciones de origen/tabla; no puede crear ni eliminar
   un bloque de consulta ni cambiar la estructura de raíz/anidada.
3. El símbolo de origen de una declaración debe resolverse: `save` requiere una vinculación y un
   esquema capturado para cada origen usado (de archivos de instantánea o captura en vivo);
   `check --for-save` requiere `--bindings` más `--live` o `--snapshot`; `apply` requiere que el
   documento tenga el origen, o para un documento moderno el mismo conjunto de símbolos de origen
   y vinculación de tabla física. Un origen desconocido es `E_BINDING`; una instantánea ausente,
   incompleta o no coincidente es `E_SNAPSHOT` (o `E_INPUT` para un archivo de instantánea
   ilegible).
4. Los nombres `WITH` y alias derivados modernos tienen ámbito léxico; los nombres duplicados en
   un ámbito son `E_DUPLICATE`, las referencias sin resolver `E_REFERENCE` y los ciclos
   `E_CYCLE`. Un nodo compartido se almacena una vez y se reutiliza por cada padre.
5. Las referencias hacia adelante son legales donde la gramática las permite; el orden de
   dependencia se resuelve antes de la ejecución. Un ciclo es `E_SYNTAX` en el perfil heredado y
   `E_CYCLE` en el comprobador moderno.

### 5.2 Entradas y alias

1. En una consulta moderna, una relación de tabla es `<source>.<table>` (con componentes
   adicionales opcionales), una relación derivada es `(query) AS alias`, y una referencia
   `WITH`/derivada usa su nombre o alias; el vinculador valida tablas/campos físicos contra el
   catálogo y resuelve alias léxicamente. La entrada única de una hoja heredada es una tabla
   física del origen declarado de la consulta, resuelta contra el esquema capturado de ese
   origen; un nombre entrecomillado coincide exactamente.
2. En una consulta de composición heredada, cada entrada es un símbolo de consulta declarado que
   no es la consulta misma y no crea un ciclo (`E_BINDING` para un hijo no declarado, `E_SYNTAX`
   para un ciclo). Una entrada de hoja y una entrada de consulta no pueden compartir una misma
   cadena `FROM`/unión.
3. Un alias de entrada toma por defecto el nombre de la entrada; un `AS <name>` explícito se
   almacena. El nombre de tabla y el alias de una hoja heredada son estructurales en `apply`:
   cambiar cualquiera es `E_UNSUPPORTED`. El alias de una entrada de composición heredada debe
   ser único dentro de la consulta; un alias repetido es `E_UNREPRESENTABLE`. Los alias
   modernos deben ser únicos dentro de su ámbito.
4. Cada referencia de campo se cualifica por un alias de entrada (o se resuelve desde un ámbito
   de entrada único) cuando se requiere. Una referencia a un alias fuera de ámbito es `E_BINDING`
   (heredado) o `E_REFERENCE` (moderno); un campo que no está en el esquema o lista de salidas
   de esa entrada es `E_BINDING` (heredado) o `E_FIELD` (moderno).

### 5.3 Proyección

1. La lista de salida de una hoja heredada debe contener cada campo del esquema capturado
   exactamente una vez. Los campos ausentes son `E_UNREPRESENTABLE` nombrándolos en orden
   ordenado; seleccionar un campo más de una vez es `E_UNREPRESENTABLE`. Una salida agregada es
   `E_UNREPRESENTABLE`.
2. La clave de salida de una hoja heredada es su nombre `AS` explícito o nombre de campo; una
   clave duplicada es `E_SYNTAX`. Un alias de salida de hoja es rechazado por `save`,
   `check --for-save` con una instantánea, `apply` y `emit` (`E_UNREPRESENTABLE`); la hoja
   almacenada usa nombres de campo del esquema.
3. La proyección de una consulta de composición heredada debe ser una lista de salida no vacía;
   cada salida es `<input>.<childOutputKey> AS <key>` (clave explícita o clave de salida hija).
   El alias de entrada y la clave de salida hija deben resolverse (`E_BINDING`); una clave
   duplicada es `E_SYNTAX`; una salida agregada es `E_UNREPRESENTABLE`.
4. Un elemento de selección moderno es `*`, `name.*` o una expresión con un alias explícito o
   implícito opcional. El orden de salida es el orden escrito y se convierte en las salidas
   públicas ordenadas del nodo y en las claves/índices de salida `RptqQueryField`. `SELECT *` se
   almacena como el elemento estrella, nunca expandido a columnas ocultas; se resuelve en
   tiempo de vinculación contra el catálogo. Un campo usado solo en una unión, filtro, grupo,
   orden o salida hija es interno/privado y no es una salida pública de la raíz.
5. El `emit` canónico de una hoja heredada ordena los campos por nombre de campo del esquema,
   luego por identificador de campo de consulta; una consulta de composición heredada ordena
   las salidas por `outputIndex`. Un documento moderno emitido preserva el orden de salida
   pública almacenado y los alias `AS` explícitos.

### 5.4 Uniones

1. Una hoja heredada no tiene uniones: unir dos tablas en una hoja es `E_UNREPRESENTABLE`. Una
   consulta de composición heredada debe tener una unión por entrada después de la primera
   (`joins.count + 1 == inputs.count`); de lo contrario `E_UNREPRESENTABLE`.
2. Una unión heredada tiene exactamente una igualdad, `left = right`; ambos lados son campos y
   ambos se resuelven a claves de salida hijas. Los tipos de unión son `INNER`, `LEFT`, `RIGHT` y
   `FULL`; `OUTER` se acepta después de `LEFT`, `RIGHT` o `FULL` y el `emit` heredado lo omite.
3. Los enlaces almacenados con otros tipos (`EQUI`, `NATURAL`, `CROSS`) están fuera del perfil
   heredado: `EQUI` se lee como interna; `NATURAL` y `CROSS` se rechazan con
   `E_UNREPRESENTABLE`, y el `emit` heredado no los rebaja a `INNER JOIN`. El grafo debe ser
   acíclico; los ciclos son `E_SYNTAX` (heredado) o `E_CYCLE` (moderno).
4. Las uniones modernas usan el árbol de unión completo con expresiones `ON` booleanas
   arbitrarias y paréntesis opcionales; `NATURAL` y `CROSS` son `E_SYNTAX`, y MySQL rechaza
   `FULL JOIN` al ejecutar con `E_UNSUPPORTED`. `apply` rechaza cambios a los símbolos de origen,
   las vinculaciones físicas de tabla y la estructura de bloques de consulta.

### 5.5 Predicados

1. Los predicados heredados son `field operator (field | literal)`; el campo izquierdo y un
   campo derecho se resuelven contra el alias de entrada y el campo del esquema (hoja) o la clave
   de salida hija (composición). Un literal es una cadena o un número; su forma almacenada es la
   cadena decodificada. Una cadena literal que contiene una barra invertida es
   `E_UNREPRESENTABLE`.
2. Los predicados heredados se combinan con AND en el orden escrito; los predicados duplicados
   son redundantes, no errores. No hay `OR`, `IN`, `LIKE`, `BETWEEN`, función, subconsulta,
   `NOT`, `IS NULL` ni literal `NULL` en la gramática heredada. Los predicados modernos son
   expresiones booleanas arbitrarias con los operadores y literales de §0.1.1.
3. Un predicado heredado cuyos operandos no pueden compararse fielmente es `E_TYPE` en una
   consulta de composición; un predicado de hoja sigue la comparación de su controlador. El
   `apply` heredado sustituye todos los predicados de cada consulta editada y los vincula a
   filas de campo existentes. Un valor comparado con un campo izquierdo de tipo numérico debe ser
   un literal numérico SQL seguro; los valores inseguros se rechazan por `save`,
   `check --for-save`, `apply` y `emit` con `E_UNREPRESENTABLE` en lugar de emitirse sin
   comillas. Los campos no numéricos siempre entrecomillan el literal, incluso si parece
   numérico.
4. `ORDER BY` en el perfil heredado acepta como máximo una ordenación; más es
   `E_UNREPRESENTABLE`. Su campo debe resolverse a un campo capturado (hoja) o clave de salida
   hija (composición); de lo contrario `E_BINDING`. `ASC` es el valor predeterminado; el `emit`
   heredado siempre escribe `ASC` o `DESC`. El `ORDER BY` moderno acepta múltiples claves de
   orden con dirección y `NULLS FIRST`/`LAST`; las claves `REPORT GROUP BY` se almacenan por
   separado.
5. El `emit` heredado escribe predicados sin paréntesis y con entrecomillado elegido según el
   tipo del campo izquierdo; la salida se autoparsea y reemite de forma idéntica. Un predicado
   con un valor a la izquierda, un operando derecho ausente, un operador desconocido o un campo
   fuera de la consulta se rechaza con `E_UNREPRESENTABLE` y sin texto parcial.

### 5.6 Raíz y alcanzabilidad

1. Se requiere exactamente una consulta raíz: `ROOT <query symbol>;` en la gramática heredada, o
   la única consulta de nivel superior (después de `WITH`/`PARAMETER` opcionales) en el texto
   moderno. Una raíz heredada desconocida es `E_BINDING`; un diagnóstico de raíz moderno usa
   `E_ROOT`.
2. Un programa heredado de una sola consulta debe ser una hoja (`QUERY ... ON ...`); una única
   consulta de composición es `E_UNREPRESENTABLE`. Un programa con varias consultas debe tener
   una raíz de composición; una raíz de hoja con varias consultas es `E_UNREPRESENTABLE`. Los
   programas modernos usan relaciones `SELECT`/`WITH` anidadas en lugar de bloques `QUERY` de
   nivel superior.
3. Una consulta que no está aguas arriba de la raíz es legal en una composición heredada y
   visible de forma independiente; `emit` la declara y `apply` puede apuntar a ella o
   preservarla como cualquier otra consulta. Una consulta puede alimentar varios consumidores;
   el grafo debe ser acíclico. Los nodos compartidos/`WITH` modernos se ejecutan una vez; cada
   nodo almacenado debe ser alcanzable desde la raíz, y los ciclos, IDs duplicados y padres de
   ámbito no válidos se rechazan.
4. En un informe estándar heredado de una sola consulta no hay fila raíz almacenada; `emit`
   nombra la consulta hoja predeterminada como `ROOT main;` y `apply` preserva el estado sin
   raíz. Un documento de revisión 5 siempre almacena su nodo raíz y su consulta puente; abrir,
   validar o emitir nunca lo cambia.

### 5.7 Comprobaciones sin conexión y vinculadas

| Comando | Lee | Escribe | Comprobaciones y conexiones |
| --- | --- | --- | --- |
| `run` / `madql run` | programa, vinculaciones o documento | filas o archivo | gramática, símbolos, referencias, salidas, campos/tipos en vivo, credenciales, parámetros; conecta |
| `check` / `madql check` | programa, vinculaciones/documento opcionales | nada | comprobaciones de grafo/documento; `--live` o instantánea añade comprobaciones de catálogo; `--for-save` necesita `--bindings` más `--live` o `--snapshot`, valida la guardabilidad e informa `saveable`/`saveDiagnostics` |
| `plan` / `madql plan` | programa, vinculaciones o documento | nada | etapas de ejecución y SQL; sin filas; `--live` opcional |
| `madql save` | programa, vinculaciones, instantáneas o metadatos en vivo | `.mad` nuevo | moderno: persistencia de revisión 5, texto canónico/resumen, puente/diseño; heredado: diagnósticos del perfil de edición y diseño generado; la captura en vivo conecta para orígenes con contraseña |
| `madql emit` | `.mad` | texto a stdout o `--out` | sin conexión; moderno: texto canónico regenerado verificado contra el resumen almacenado; heredado: perfil/forma y autoparse canónico; sin credenciales |
| `madql apply` | programa, `.mad` base | `.mad` nuevo | sin conexión; moderno: emparejamiento semántico de salidas, rechazos de diseño/tipo/origen, escritura transaccional por etapas; heredado: esquema del documento, comprobaciones de perfil y estructurales; `--if-match` opcional; sin credenciales ni vinculaciones |

`check --for-save` informa `saveable`, `saveDiagnostics` y añade `save-profile` a
`checksPerformed`. Los programas modernos validan contra la instantánea suministrada (sin
conexión, sin opciones AUTH/`--live`/TLS) o el catálogo en vivo; `--live` y `--snapshot` son
mutuamente excluyentes. Un programa moderno sin tabla de origen física vinculada se rechaza con
`E_UNREPRESENTABLE` (`missing_source`); cuando falla una comprobación de perfil de guardado, el
comando sale con 6 y `saveable` es false. Los programas heredados evalúan la representabilidad
del perfil de guardado contra el esquema capturado y rechazan `--param`/`--params` con
`E_UNSUPPORTED`. Sin `--bindings` ni `--against`, `check` informa `level: "graph"`; con
vinculaciones pero sin catálogo informa `documentChecks: "pending"`. El modo instantánea es sin
conexión y rechaza las opciones de autenticación, `--live` y TLS; el `logicalName` de una
instantánea debe coincidir con un origen, y una instantánea de un solo origen sin `logicalName`
hereda el único símbolo de origen del programa. `apply` realiza las mismas comprobaciones contra
el documento y no tiene modo forzado.

---

## 6. Serialización, apply y preservación

`emit` y `apply` son las operaciones de serialización de los perfiles de documento. Son sin
conexión; ninguno se conecta a un origen. `save` es la operación inversa: reduce un programa
comprobado a un documento nuevo con orígenes, esquema, definición, secciones y un diseño de
tabla generado.

### 6.1 Texto canónico y emit

`madql emit DOC [--out PATH]` escribe un programa UTF-8 con un LF final y sin BOM. Para un
documento de revisión 5 regenera texto canónico a partir de las filas normalizadas y verifica el
texto retenido y el resumen `sha256:` al leer; una discrepancia es un rechazo de integridad,
nunca un respaldo ni una reparación. Para un documento heredado emite la forma canónica
`MADQL 1;`. `--out PATH` escribe el archivo atómicamente, reemplazando una ruta existente; sin
`--out` o con `--out -` escribe a stdout; `--json` requiere `--out PATH` e informa `path` y
`bytes` (de lo contrario, uso `E_USAGE`). `emit` solo lee el documento y nunca actualiza ni
escribe una caché.

Reglas canónicas para documentos modernos:

1. Las declaraciones `PARAMETER name TYPE [NULL];` van primero en orden de declaración, una por
   línea, seguidas de una línea en blanco cuando existen declaraciones; la consulta raíz va
   después.
2. La consulta comienza con definiciones `WITH` opcionales en el orden escrito (`WITH name AS`
   seguido de una consulta entre paréntesis, comas entre definiciones), luego `SELECT [DISTINCT]`,
   los elementos de selección ordenados, `FROM` y el árbol de unión, luego `WHERE`, `GROUP BY`,
   `HAVING`, `REPORT GROUP BY` y `ORDER BY` en ese orden.
3. Las palabras clave van en mayúsculas; la indentación es de cuatro espacios con relaciones
   anidadas indentadas; una lista de selección de varios elementos o un `ORDER BY` de una sola
   clave se expande a un elemento/clave por línea; los alias `AS` explícitos siempre se
   imprimen; las uniones imprimen `INNER JOIN`, `LEFT OUTER JOIN`, `RIGHT OUTER JOIN` o
   `FULL OUTER JOIN`; las expresiones `ON` se indentan bajo su unión.
4. Los identificadores van sin comillas cuando coinciden con `[A-Za-z_][A-Za-z_0-9]*`, no son
   reservados y no tienen puntos, y entre comillas dobles con comillas duplicadas en caso
   contrario o cuando originalmente estaban entrecomillados; las rutas de tabla conservan sus
   componentes decodificados y su entrecomillado. Las cadenas van entre comillas simples con
   comillas duplicadas; los enteros y decimales conservan el texto literal exacto; los booleanos
   son `TRUE`/`FALSE`; `NULL` es `NULL`; los literales temporales son `DATE '...'`, `TIME '...'`,
   `TIMESTAMP '...'` o `TIMESTAMPTZ '...'`; los parámetros son `:name`.
5. Las expresiones imprimen con los paréntesis mínimos necesarios por precedencia; las
   comparaciones imprimen `=`, `<>`, `<`, `<=`, `>`, `>=`; `IS [NOT] NULL`, `[NOT] IN`,
   `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`, `OR`, `NOT`, `CASE WHEN ... THEN ... ELSE ... END`,
   `COALESCE(...)` y los agregados imprimen en mayúsculas canónicas con `DISTINCT`/`*` donde se
   almacenaron. Las claves de orden siempre imprimen `ASC` o `DESC` e imprimen `NULLS FIRST`
   cuando es explícito; `NULLS LAST` se omite. La línea final recibe `;`, seguido de un único
   LF final.
6. El texto emitido se reanaliza, se revincula contra el esquema del documento y se reemite de
   forma idéntica byte a byte. No se emiten comentarios, spans, espacios en blanco ni estado de
   diseño.
7. `emit` ignora las secciones de diseño, elementos, grupos, extremos de origen, credenciales,
   valores de parámetros en tiempo de ejecución y otros metadatos: escribe solo la definición.

El emit heredado `MADQL 1;` conserva sus reglas canónicas históricas (declaraciones de origen,
orden de dependencia, bloques `QUERY`/`ROOT`, orden canónico de nombre de campo en hojas,
`ASC`/`DESC` y sin paréntesis alrededor de predicados); rechaza formas no representables con
`E_UNREPRESENTABLE` y no escribe texto parcial.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Analiza el programa, abre `DOC` sin conexión, deriva descriptores de origen y esquemas del
   documento (sin `--bindings`, credenciales ni conexión) y valida el programa.
2. Rechaza `--out` igual a `--against` (uso), un `NEW` existente (`E_CONFLICT`) y un SHA-256
   `--if-match` no coincidente de los bytes de entrada (`E_CONFLICT`). La entrada nunca se
   modifica en el lugar.
3. Para un programa moderno, requiere que `DOC` sea un documento MADQL de revisión 5
   (`E_UNSUPPORTED` en caso contrario), valida la definición almacenada y vincula el programa
   contra el esquema y las declaraciones de parámetros del documento. Las salidas se emparejan
   por clave estructural de nodo y firma de expresión vinculada normalizada, nunca solo por
   ordinal; un renombramiento actualiza el nombre de campo/outputKey mientras retiene la
   identidad `RptqQueryField`, la referencia de diseño y las referencias de fórmula — las
   dependencias de origen de la fórmula se resuelven a partir de los tokens originales en el
   ámbito de consulta al que pertenece la fórmula y se reescriben simultáneamente mientras se
   preservan literales, comentarios, rótulos y metadatos no relacionados; la
   sintaxis/vinculaciones de fórmula no admitidas o las reescrituras no representables fallan
   antes de la publicación con el ID del elemento de fórmula afectado; la reordenación de
   proyección cambia el orden del resultado sin mover las identidades de campo. Se aplican las ediciones de
   predicado, condición de unión y ordenación. El conjunto de símbolos de origen, la vinculación
   física de tabla, añadir/eliminar/reordenar bloques de consulta/`WITH`/relaciones derivadas,
   los cambios estructurales de raíz/anidada, los emparejamientos de salida ambiguos, eliminar
   una salida referenciada por un elemento/grupo/orden/enlace/predicado/fórmula de diseño
   (`removed_field_referenced`) y los cambios al tipo o escala decimal de una salida
   referenciada por el diseño (`incompatible_type_change`) se rechazan con identificadores
   dependientes. Un rechazo no escribe nada y deja la entrada y cualquier destino existente sin
   cambios.
4. Para un programa heredado, empareja consultas por nombre almacenado (una única hoja sin
   nombre por posición), comprueba la identidad estructural (tabla/alias/campos/número de
   entradas/claves de salida de la hoja; entradas/uniones/vinculaciones de salida de la
   composición) y rechaza cambios con `E_UNSUPPORTED`; luego sustituye los predicados y la única
   ordenación en las consultas objetivo, vinculados a filas `RptqQueryField` existentes. No
   elimina ni recrea consultas, tablas, campos, enlaces, secciones, grupos ni orígenes.
5. Escribe un documento temporal por etapas junto a `NEW`, valida la relectura (incluido el
   resumen de definición/texto canónico para documentos modernos) y publica con un renombrado
   atómico sin sobrescritura. Ante cualquier fallo `NEW` queda intacto y `DOC` no cambia. El
   comando no actualiza; el archivo nuevo no tiene caché (un `result` posterior sale con 4 y
   `E_NO_RESULT` hasta `mad refresh`).
6. Con `--json`, el cuerpo de éxito contiene `path`, `bytes` y `queries` (y `madql: true` para
   documentos modernos); el `apply` heredado informa el número de consultas del programa, y el
   `apply` moderno informa el número de nodos de consulta almacenados. No informa de un diff ni
   de una decisión de procedencia.

Los límites del apply heredado permanecen: un alias de salida de hoja es una discrepancia
estructural (`E_UNSUPPORTED`); la comparación almacenada de una consulta de composición incluye
cada fila de campo hija, así que un apply sin cambios de una composición emitida que omite una
salida hija falla; aplicar un programa que nombra solo algunas consultas tiene éxito para esas y
deja el resto sin cambios.

### 6.3 Preservación

Para documentos modernos de revisión 5, `apply` preserva:

- el ID de nodo estable de cada nodo de consulta, la fila puente `RptqQuery`, las salidas
  públicas ordenadas, las identidades `RptqQueryField` supervivientes y las vinculaciones de
  diseño; los alias y el orden de salida se actualizan solo donde el programa los cambia;
- cada sección, fila, elemento, tipografía, geometría, grupo, ordenación, enlace y predicado del
  diseño; los nombres, rótulos, posiciones y metadatos no relacionados de los elementos de
  fórmula se preservan mientras las referencias de salida se reescriben simultáneamente desde el
  texto de origen original de la fórmula en el ámbito de consulta al que pertenece la fórmula;
  un cambio que dejaría huérfana una referencia se rechaza con los identificadores de
  elemento/grupo/fórmula dependientes, y una sintaxis/vinculación de fórmula insegura o una
  reescritura no representable se rechaza con el ID del elemento de fórmula;
- el símbolo lógico `RptqMADQLSource` de cada origen y la fila
  `RptqDatabase`/`RptqDatabaseCredentals` (extremos, id de controlador, indicación de nombre de
  usuario); las credenciales nunca se copian al programa, la extensión ni el texto de salida;
- el orden de declaración de parámetros, los nombres, tipos, precisión/escala y anulabilidad; no
  se almacenan valores de tiempo de ejecución, valores predeterminados, credenciales ni filas de
  resultado;
- la fila del documento, el tamaño de papel, el plist de metadatos, la miniatura, la cabecera de
  contenedor 1.1 y las capacidades de `requirements.plist`, `user_version` 5 y todas las filas
  de extensión supervivientes;
- cada consulta no objetivo del programa y sus filas intactas; un guardado solo de diseño
  preserva la extensión de revisión 5, el resumen de definición y la capacidad
  `madql-definition`;
- `sqlSourceText` y otros metadatos de consulta heredados; `apply` ni lo borra ni lo marca
  obsoleto.

Para documentos heredados, `apply` preserva las identidades de elemento/grupo/sección/campo del
diseño, filas de origen, extremos, credenciales, papel, miniatura, metadatos y `sqlSourceText`;
rechaza cambios estructurales que podrían dejar huérfana una referencia de diseño. Un `apply`
sin cambios preserva las identidades y `mad diff --scope all --exit-code` informa `identical`
cuando el documento es por lo demás equivalente. La escritura por etapas nunca actualiza
parcialmente el destino.

### 6.4 Rechazos y formas no representables

| Condición | Código | Superficie y comportamiento |
| --- | --- | --- |
| `user_version` de almacén más nueva (>5) o versión menor de contenedor más nueva | `MADStoreErrorUnsupportedVersion` / `MADFileFormatErrorDomain` | Rechazada antes de la extracción/escritura de esquema; error de actualización |
| Definición de revisión 5 ausente/duplicada/parcial/de versión desconocida, resumen/raíz no válidos, referencia colgante, puente roto o texto canónico no coincidente | `MADStoreErrorInvalidMADQLDefinition` (userInfo `reason`: `missing_program_marker`, `missing_extension_table`, `unsupported_format_version`, `unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`, `contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, …) | Rechazo de apertura/validación/lectura; sin respaldo al grafo heredado; archivo intacto |
| Capacidad requerida desconocida, ausente o mal formada en 1.1 | `MADFileFormatErrorDomain` (ausente/mal formada/desconocida) | Rechazada antes de abrir/instalar el documento extraído; error de actualización |
| Hoja heredada que lee no exactamente una tabla o tiene una unión; hoja que omite/repite un campo; agregado/`GROUP BY`; más de una ordenación; alias de salida de hoja; alias repetido; uniones de composición != entradas - 1 | `E_UNREPRESENTABLE` | save/check/apply/emit heredados; no se escribe salida |
| `SELECT *` sin conexión en `check` moderno; `SELECT *` heredado; unión `NATURAL`/`CROSS`; `MADQL 1;` en comandos modernos o `SELECT` moderno en comandos heredados | `E_UNSUPPORTED` / `E_VERSION` / `E_UNREPRESENTABLE` | Rechazo del analizador/comprobador; no se escribe salida |
| Comparación local de tipos decimal exacto/binario/no coincidentes; tipo de parámetro no coincidente o null para declaración no nula | `E_TYPE` (`type_mismatch`, `null_not_allowed`, …) | Rechazo de validación/ejecución antes de E/S de origen cuando es posible |
| Parámetro o vinculación ausente/desconocido/duplicado; origen/tabla/campo/consulta desconocidos | `E_BINDING` (`missing_parameter`, `unknown_parameter`, `duplicate_parameter`, `invalid_parameter_binding`, …) | Validado antes de credenciales/conexiones; sin respaldo a comodín |
| Desbordamiento de precisión/escala de parámetro numérico o literal numérico inseguro; tipo/escala referenciados por diseño cambiados; salida referenciada eliminada; mapeo de salida ambiguo; sin tabla de origen vinculada | `E_UNREPRESENTABLE` (`numeric_loss`, `incompatible_type_change`, `removed_field_referenced`, `ambiguous_output_mapping`, `missing_source`, …) | save/apply/check/refresh/export modernos; sin salida parcial ni publicación |
| Cambio de símbolo/vinculación de origen o estructural en apply moderno; cambio estructural en apply heredado; `not_madql_document`; controlador desconocido | `E_UNSUPPORTED` (`source_binding_change`, `structural_change`, `not_madql_document`, `unsupported_driver`) | No se escribe salida; entrada sin cambios |
| Instantánea/esquema ausente, nombre lógico de instantánea incorrecto, datos de instantánea duplicados | `E_SNAPSHOT` / `E_INPUT` / `E_BINDING` | Validación de instantánea antes de la salida |
| Sección de diseño o referencia de diseño ausente/mal formada; validación de diseño fallida | `E_LAYOUT` | Sin salida parcial |
| Destino existente o `--if-match` obsoleto | `E_CONFLICT` (`output_exists`, `if_match`) | Salida 7; entrada y destino intactos |
| Recibo ausente/mal formado/incoherente, versión incorrecta, clave o huella de parámetro ausente/no coincidente | `E_GENERATION` | La lectura/exportación en caché falla cerrada; se requiere actualización |
| Definición cambiada tras una publicación o publicación más antigua que la antigüedad máxima | `E_STALE` | Falla cerrado; nunca sustituye otra generación |
| Presupuesto/tiempo de espera/cancelación | `E_LIMIT` / `E_TIMEOUT` / `E_CANCELLED` | Sin registro de éxito; limpieza |

### 6.5 Ejemplos trabajados de save -> emit -> apply, predicado y parámetros

Cree una fixture SQLite sin conexión con MADQL moderno:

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

Capture el esquema y ejecute el flujo completo save -> emit -> apply:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Comportamiento esperado: `sources capture` sale con 0 y `complete: true`; `check --for-save`
sale con 0 y `saveable: true`, `saveDiagnostics` vacío y `save-profile` en `checksPerformed`;
`save` sale con 0 y `madql: true`, `layout: true`, `liveValidation: "pending"` y
`outputs: ["id", "region", "amount"]`; `sales.mad` es contenedor 1.1 con `requirements.plist`
declarando `madql-definition` y `query-composition`, almacén `user_version` 5 y las filas de
extensión normalizadas; `emitted.madql` contiene:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

Aplicar ese texto sin cambios sale con 0; `diff sales.mad applied.mad --scope all --exit-code`
imprime `identical`, los ids de sección y elemento del diseño no cambian, y
`mad result applied.mad` sale con 4 y `E_NO_RESULT` hasta una actualización.

Ahora aplique una edición de predicado:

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

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` sale con 0; los
ids de diseño y las identidades de campo se preservan; `mad refresh filtered.mad --json` publica
dos filas, y `mad result filtered.mad --json` devuelve las columnas `id`, `region`, `amount` con
filas en el orden `ORDER BY` almacenado: `[1, "North", "40.00"]` y `[3, "North", "20.00"]`.
`mad madql emit filtered.mad --out filtered.madql` tiene éxito y su salida se vuelve a aplicar
como no-op; el fallo anterior de emisión de predicados heredado ya no se aplica a documentos de
revisión 5.

Un documento parametrizado usa una declaración y una referencia vinculada:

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

`mad madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json`
tiene éxito; `mad refresh parameter.mad --json` sin un valor sale con 6 y `E_BINDING` con motivo
`missing_parameter` y preserva el documento; `mad refresh parameter.mad --param minimum=1 --json`
publica una generación cuyo recibo versión 2 registra el resumen de declaración y la huella de
valor con clave (nunca el valor), y `mad result parameter.mad --json` la lee;
`mad export parameter.mad --format csv --param minimum=1 --out rows.csv` representa la misma
actualización en vivo parametrizada; cambiar a `minimum=3` y actualizar publica una nueva
generación con una huella distinta y una fila. Los valores de parámetros en tiempo de ejecución
nunca aparecen en `.mad`, instantáneas de recuperación, cachés, recibos, telemetría ni registros.

Un apply moderno rechazado (eliminar una salida referenciada por el diseño) sale con 6 y
`E_UNREPRESENTABLE` y `reason: "removed_field_referenced"` nombrando los elementos dependientes,
y no crea ningún archivo; un apply moderno rechazado con un `--if-match` obsoleto sale con 7 y
`E_CONFLICT`, y la entrada y el destino existente permanecen idénticos byte a byte. Los
programas heredados `MADQL 1;` conservan sus propios ejemplos de rechazo: un alias de salida de
hoja, enlaces almacenados `NATURAL`/`CROSS`, una vinculación de origen de hoja cambiada, una
proyección de hoja incompleta, un predicado de cadena en campo numérico y un cambio estructural
de apply se rechazan antes de la salida (véase §4–§6.4).

Editar no es reconstruir. `save` crea un documento nuevo a partir de un programa validado,
vinculaciones y esquema capturado, con ids asignados por el almacén, un diseño de tabla generado
y (para programas modernos) la definición normalizada de revisión 5. `apply` escribe un archivo
nuevo preservando el diseño, los grupos, los orígenes, los metadatos y las identidades
supervivientes del documento base. Cambiar un extremo o credencial de origen es una operación de
CLI/tiempo de ejecución, no una edición MADQL; reconstruir el diseño de un documento existente o
alterar el esquema no es una operación de programa.

---

## 7. Corpus de aceptación

Las filas `Prueba versionada` las ejercitan las pruebas versionadas nombradas. Las filas
`Binario mad compilado` se verificaron manualmente contra el binario `mad` compilado en el
maestro actual y aún no tienen aserciones de proceso versionadas dedicadas. Las filas
`Restante` registran límites, no afirmaciones implementadas.

| Caso | Cobertura | Base |
| --- | --- | --- |
| Programa de demostración de dos orígenes, columnas y filas exactas, envoltura JSON | `CLI/Tests/run-cli-tests.sh` (comprobaciones de subcadena) y binario `mad` compilado (envoltura completa) | Prueba versionada + verificación manual |
| Diagnósticos del analizador/comprobador: `E_VERSION`, `E_UNSUPPORTED` para `SELECT *` sin conexión, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, `E_SYNTAX` de agrupación, spans UTF-8 | `MAD/MADTests/MADQLTests.m` | Prueba versionada |
| `SUM`/`AVG`/`MIN`/`MAX` decimal exacto, escala declarada, `E_UNREPRESENTABLE` de 38 dígitos/desbordamiento/no finito/no integral, agregados NULL | `MAD/MADTests/MADQLTests.m` | Prueba versionada |
| `E_TYPE` de comparación local, advertencia de unicidad de unión, advertencia de orígenes independientes, techo de filas `E_LIMIT`, paginación | `MAD/MADTests/MADQLTests.m` (techo de filas, paginación, advertencias no nulas) y binario `mad` compilado (`E_TYPE`, texto de advertencia) | Prueba versionada + verificación manual |
| Vinculación ausente `E_SOURCE`, sintaxis incorrecta `E_SYNTAX`, offset sin `ORDER BY` de raíz `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Prueba versionada |
| Parámetros de tiempo de ejecución tipados (todos los tipos), validación previa a la conexión, vinculación local/origen, redacción de trazas | `CLI/Tests/run-madql-select-tests.sh` y `MAD/MADTests/MADQLTests.m` | Prueba versionada |
| Preservación al abrir/guardar de revisiones 2/3/4, migración y reversión transaccional de revisión 5, rechazos de marcador/versión/resumen/estructura/texto canónico, capacidades de archivo 1.1 y rechazo de capacidad desconocida, ida y vuelta canónica, preservación de alias/reordenamiento/predicado/diseño al autorizar, fallos de actualización/parámetros | `MAD/MADTests/MADQLDocumentPersistenceTests.m` (copias idénticas de Linux/Windows) | Prueba versionada (Apple/Linux/Windows) |
| Ciclo de vida completo de documento moderno en dos orígenes SQLite: inspección de check/save/contenedor-almacén, validate/describe/query/inspect, oráculo de refresh/result, exportación HTML/CSV, emit/apply/re-emit canónico, ediciones de alias/reordenamiento/predicado con preservación de diseño, rechazos destructivos/de tipo/de origen, `--if-match`/conflicto, grupos de informe, `WITH` compartido + `GROUP BY` relacional, parámetros tipados y escaneos de redacción | `CLI/Tests/run-madql-document-tests.sh` | Prueba versionada |
| Cuatro familias modernas de informes de nómina y el libro mayor de seis orígenes/cuatro niveles: igualdad de resultados independiente/documento, totales exactos de 1.000 filas, informes agrupados, apply canónico, reubicación en rutas con espacios/Unicode, actualización/validación/exportación de muestra heredada distribuida | `CLI/Tests/run-modern-payroll-tests.py` | Prueba versionada |
| Idas y vueltas de autoría heredada `MADQL 1;`, rechazos, identidad de diseño y atomicidad sin salida | `CLI/Tests/run-authoring-tests.sh`, `run-sales-first-report-tests.sh` | Prueba versionada |
| Identidad de recibo de actualización/exportación de documento parametrizado (`parameterDeclarationDigest`, `parameterValueFingerprint` con clave, rechazo de versión 2, clave ausente/no coincidente, sin valores en texto plano) | Suites de integridad de publicación y `CLI/Tests/run-madql-document-tests.sh` | Prueba versionada / evidencia de la Etapa 3C |
| Columnas activas de `mad describe` de una sola ejecución frente a columnas por tabla de `serve` `describe`, exportación de nodo frente a resultado | binario `mad` compilado | Verificación manual (sin prueba versionada dedicada) |
| Emisión de predicado heredado, rechazo de alias de hoja, `EQUI`/`NATURAL`/`CROSS` almacenados, límites estructurales de apply | binario `mad` compilado y suites de autoría heredadas | Prueba versionada / verificación manual |
| Uniones directas/anidadas/`WITH`, consultas compuestas, matriz escalar/`CAST`/resto de Stage 3D, parámetros C1, documentos portátiles y rechazo por lectores antiguos | `MAD/MADTests/MADQLTests.m`, `CLI/Tests/run-madql-stage3d-tests.py`, pruebas de persistencia compartidas | Prueba registrada |
| Ejecución en vivo multiplataforma de MySQL/PostgreSQL/SQL Server y paridad de colación; rendimiento físico de iOS | Evidencia de la Etapa 3C / verificación restante | Restante |

El corpus de documentos se ejecuta en la misma revisión del motor en Linux, Windows y macOS
nativo donde se compila el motor. Una compilación que solo analiza no es conforme: debe
guardar, emitir, aplicar, reabrir, validar y preservar el diseño como exige §6.3.

---

## 8. Decisiones y límites restantes

| # | Decisión | Estado actual | Notas |
| --- | --- | --- | --- |
| 1 | Proyección de hoja | Resuelto para revisión 5 | Salidas públicas ordenadas explícitas; campos internos ocultos; el diseño se vincula a las salidas públicas; las revisiones heredadas 2–4 conservan activo más requerido |
| 2 | Creación e ids | Resuelto | `madql save` crea un documento con ids asignados por el almacén; apply moderno edita estructura compatible, apply heredado no puede crear/eliminar consultas |
| 3 | Agrupación y grupos de presentación | Resuelto para revisión 5 | `GROUP BY`/`HAVING` relacional con agregados se almacena por separado de las claves de presentación `REPORT GROUP BY` y del orden de filas `ORDER BY` |
| 4 | Tipos de unión | Resuelto | La gramática moderna tiene `INNER`/`LEFT`/`RIGHT`/`FULL` con `ON` arbitrario; el `EQUI` almacenado heredado se lee como interna y `NATURAL`/`CROSS` se rechazan |
| 5 | Procedencia de entrada SQL | Preservada | `apply` preserva `sqlSourceText` sin tocarlo e informa que no cambia la procedencia |
| 6 | Tipado de literales, NULL, colación | Resuelto para documentos modernos | Literales tipados, NULL, IN/BETWEEN/LIKE, expresiones, CASE/COALESCE y formas temporales hacen ida y vuelta; las comparaciones locales rechazan tipos con pérdida |
| 7 | Cualificación de esquema y catálogo | Resuelto | Las rutas cualificadas de origen/tabla y los componentes decodificados/banderas de comillas se persisten en `RptqMADQLNamePath`; los tipos declarados heredados de SQLite permanecen como se documenta |
| 8 | Intercambio de diseño | Separado | El diseño permanece fuera de MADQL; el intercambio de diseño protege las identidades de campo y rechaza referencias huérfanas |
| 9 | Igualdad entre controladores | Fallo explícito | Las comparaciones locales usan valores SQLite materializados y rechazan comparaciones con pérdida de decimal exacto/binario; la paridad de controladores en vivo sigue por verificar |
| 10 | Nomenclatura de lenguaje/versión | Resuelto | La extensión de revisión 5 lleva formato 1/lenguaje 1; los valores desconocidos se rechazan; `MADQL 1;` sigue siendo una gramática solo heredada |
| 11 | Superficie de esquema público | Resuelto para revisión 5 | Solo salidas públicas; describe/query/validate/result informan el esquema público o el resultado real; los campos ocultos no son direccionables |
| 12 | Adopción del modo de proyección | Resuelto | La revisión 5 almacena el modo de proyección 1 por nodo; los documentos heredados permanecen en su revisión y nunca se migran de forma implícita |
| 13 | Vinculación de origen y autorización | Resuelto | Las vinculaciones y credenciales permanecen fuera del texto del programa en toda interfaz; los símbolos de origen persisten con independencia de los nombres de consulta |
| 14 | Ejecución sin documento | Implementado | El ejecutor independiente materializa consultas intermedias en un espacio de trabajo SQLite aislado; se preserva la semántica de transmisión/memoria acotada |
| 15 | Guardado en `.mad` | Implementado | `madql save` persiste programas modernos en revisión 5 o programas heredados en el perfil heredado; diseño de tabla generado; los informes sin diseño siguen siendo trabajo futuro |

Límites restantes y decisiones abiertas de producto: retirada del heredado `MADQL 1;` tras
migrar la cobertura de autoría heredada; migración explícita de esquema SQLite temporal/de
moneda tipada; pushdown decimal exacto con reconocimiento de tipos para SQL local al origen
SQLite; evidencia de equivalencia de colación/relleno/tipos entre controladores en vivo; que
serve exponga la persistencia o los parámetros MADQL modernos como métodos de sesión; y medición
física del rendimiento de iOS.

---

**Límite de Stage 3D.** Las uniones directas entre fuentes, consultas compuestas (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), funciones escalares exactas, `CAST` y `%` están implementados y probados en los perfiles independiente y de documento de revisión 5. La versión de lenguaje 2 (capacidad `madql-extended`) contiene estas construcciones; los documentos de versión 1 y los lectores anteriores siguen siendo compatibles, y los lectores antiguos rechazan documentos versión 2 antes de cualquier escritura. `INTERSECT ALL`/`EXCEPT ALL` siguen rechazados. Los elementos de fórmula siguen siendo texto almacenado: las referencias se preservan/reescriben al aplicar de forma compatible, la aritmética solo se evalúa en consultas MADQL y la evaluación en tiempo de impresión pertenece a Stage 3E. El orden local a la fuente en consultas de una sola fuente MySQL/SQL Server sigue rechazándose conservadoramente por equivalencia de colocación de NULL; las consultas entre fuentes, compuestas y derivadas ordenan localmente. Los documentos de red no persisten degradaciones de transporte o confianza; las sobrescrituras de transporte por invocación son solo de sesión y nunca publican. CTE recursivas, funciones de ventana, subconsultas correlacionadas, DML, procedimientos almacenados, funciones de usuario ejecutables, ODBC, planificación y MCP quedan fuera de alcance.

## 9. Resumen de traspaso

- **¿Qué datos expone esta consulta?** En el perfil independiente, las salidas ordenadas
  explícitas del programa. En un documento moderno de revisión 5, las salidas públicas ordenadas
  del nodo raíz; los campos internos de unión/filtro/orden/grupo/hijo son privados y no pueden
  vincularse por el diseño. En el perfil heredado, las columnas de tiempo de ejecución de una
  hoja son sus campos del documento activos más requeridos; `node-result` o una exportación de
  nodo es la lectura autoritativa, no `describe` ni el texto del programa.
- **¿Qué sobrevive a una edición y reaplicación?** `emit` lee un documento sin cambiarlo. El
  `apply` moderno escribe un documento nuevo de revisión 5 preservando IDs de nodo estables,
  filas puente, identidades de campo de consulta supervivientes, elementos/grupos/secciones de
  diseño, orígenes, extremos, credenciales (fuera del documento), declaraciones de parámetros,
  metadatos, papel, miniatura, capacidad de contenedor y resumen, mientras aplica ediciones
  compatibles de predicado/unión/orden; los cambios incompatibles se rechazan con identificadores
  dependientes antes de escribir. El `apply` heredado preserva sus identidades establecidas y
  `sqlSourceText` mientras sustituye predicados y un orden. Una edición rechazada no escribe
  nada; el documento nuevo no tiene caché hasta la actualización.
- **¿Qué se necesita antes de autorizar desde un directorio vacío?** `madql save` crea un
  informe a partir de un programa cuando se suministran vinculaciones de origen y un esquema
  capturado (instantánea o en vivo), incluidos programas modernos con parámetros, consultas
  `WITH`/anidadas, uniones, agrupación y agregados. La autoría de diseño son los comandos de
  diseño separados; el intercambio de diseño, los informes sin diseño, la retirada de lo
  heredado y la evidencia restante de controladores en vivo permanecen en §8.

---

## 10. Referencias

- [`docs/developers/cli.md`](cli.html) — comandos, opciones, parámetros, recibos de generación
  y límites actuales de la CLI.
- [`docs/developers/cli-spec.md`](cli-spec.html) — contratos de comandos, proceso, salida,
  credenciales, diseño y plataforma.
- [`docs/developers/sql-entry.md`](sql-entry.html) — el analizador/compilador independiente de
  entrada SQL que MADQL no usa para reemplazo.
- [`docs/developers/data-object.md`](data-object.html) — contrato de definición, esquema y
  conjunto de resultados.
- [Informes de composición](../composition.html) — cada nodo es un informe; la raíz es el nodo
  predeterminado.
- [`docs/developers/data-sources.md`](data-sources.html) — identidad de origen, normalización de
  extremos y vinculación de credenciales.
- `MAD/Source/rptq/store/MADStoreSchema.m` — revisiones del almacén y entidades del grafo de
  consulta; `MAD/Source/rptq/store/MADStore.m` — comprobaciones de versión con lectura previa y
  transacciones.
- `MAD/Source/MADQL/MADQLDocumentPersistence.h` y `.m` — esquema de revisión 5, marcador,
  validación, filas estructuradas, texto canónico/resumen e identidad de puente.
- `MAD/Source/MADQL/MADQLDocumentAuthoring.h` y `.m` — autoría de documentos
  `madql save`/`emit`/`apply`, emparejamiento semántico de salidas y preservación de diseño.
- `MAD/Source/MADQL/MADQLDocumentRefresh.h` y `.m` — ejecución de documentos, publicación de
  caché por etapas y validación de parámetros.
- `MAD/Source/MADQL/MADQLStatement.m`, `MADQLBinding.m`, `MADQLCheck.m`, `MADQLExecutor.m` —
  analizador léxico/sintáctico candidato 2, impresora canónica, vinculador, comprobador,
  ejecutor y validación de parámetros; `MAD/MADTests/MADQLTests.m` y
  `MAD/MADTests/MADQLDocumentPersistenceTests.m` — pruebas de gramática, ejecución, persistencia
  y archivo.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`, `MADCLIQueryCommands.m`,
  `MADCLIReportCommands.m`, `MADCLIQueryCommands.h` — save/emit/apply moderno/heredado,
  `check --for-save`, parámetros de refresh/export, describe/query/validate e inspect.
- `CLI/Tests/run-cli-tests.sh`, `run-madql-document-tests.sh`,
  `run-modern-payroll-tests.py`, `run-madql-select-tests.sh` y
  `run-authoring-tests.sh` — pruebas de proceso para MADQL independiente, persistencia/
  actualización de documentos modernos, parámetros y autoría heredada.
