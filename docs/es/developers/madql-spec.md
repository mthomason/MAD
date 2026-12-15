---
layout: default
title: "MADQL 1 (implementación experimental)"
description: "Los perfiles experimentales de MADQL 1 independiente y de edición de documentos existentes: gramática, semántica, límites de representabilidad, texto canónico y comportamiento de save/emit/apply."
lang: es-419
---

# MADQL 1 (implementación experimental)

**Nota de implementación de Stage 3A.** Los comandos independientes `mad run`, `mad check`, `mad plan` y los alias `madql` ahora aceptan la gramática candidate-2 definida en esta página, incluidas las relaciones SELECT anidadas, los alias con ámbito y la composición local entre fuentes vinculadas de forma independiente. El texto experimental `MADQL 1;` descrito en las secciones siguientes ya no es aceptado por esos comandos independientes; solo sigue aceptándose temporalmente por los comandos de edición de documentos existentes `madql save|emit|apply` y `check --for-save` mientras el almacenamiento portátil no tenga una representación relacional exacta. La vinculación de parámetros en tiempo de ejecución con tipos está implementada para programas independientes (véase la nota de Stage 3B abajo). En esta versión, las columnas declaradas `NUMERIC`/`DECIMAL` de SQLite siguen usando el mapeo numérico heredado de SQLite (REAL/double), por lo que un predicado local al origen comparado con el valor almacenado por el controlador y un predicado envuelto/local comparado con el valor materializado normalizado pueden diferir para valores más allá de la precisión doble; la decisión de migración está registrada en los hallazgos financieros de Stage 3B.

**Nota de implementación de Stage 3B — parámetros tipados y presupuestos.** Un programa independiente puede declarar `PARAMETER name TYPE [NULL];` para `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`, `TIME`, `TIMESTAMP` y `TIMESTAMPTZ` y referenciarlo como `:name`. Vincule valores con `--param NAME=JSON` repetible o un objeto JSON en `--params FILE`: los enteros son enteros JSON sin pérdida, los decimales son cadenas JSON invariantes en la escala declarada, los booleanos son booleanos JSON, los valores temporales y el texto son cadenas JSON, y un `NULL` explícito requiere una declaración `NULL`. Los valores ausentes, desconocidos, duplicados, incompatibles, fuera de rango y no representables se rechazan antes de abrir cualquier conexión de origen o espacio de trabajo local. Los pasos locales de SQLite vinculan valores como marcadores; el pushdown al origen los representa mediante el entrecomillado de literales verificado del controlador (nunca como identificadores o sintaxis SQL), y los diagnósticos, planes y SQL de traza de ejecución omiten los valores. `--max-rows` y `--max-bytes` se aplican por consulta de origen, nodo intermedio y resultado final (no como sumas entre hojas independientes); `--max-temp-bytes` limita la base de datos del espacio de trabajo SQLite privado.

**Implementación experimental en el maestro actual.** Este documento describe la sintaxis de
MADQL 1 implementada actualmente en dos perfiles: el **perfil independiente** (§0), ejecutado
por `mad run`, `mad check`, `mad plan`, los alias `madql run|check|plan`,
`mad sources list|show|test|schema` y `mad demo`; y el **perfil de edición de documentos
existentes** (§1–§6), implementado por `check --for-save`, `madql save`, `madql emit` y
`madql apply`. Ambos perfiles son experimentales. El lenguaje futuro se llamará MADQL y no
se requiere que acepte el texto de consulta experimental descrito aquí; este archivo no
promete compatibilidad hacia atrás con ese texto.

**Última publicación estable pública.** La versión etiquetada `v0.8.0` (MAD Designer 0.8.0,
motor 9.1 r5164) no contiene MADQL ni la CLI de autoría: su herramienta `mad` solo inspecciona,
imprime SQL, actualiza, exporta y escribe documentos `.mad` existentes. La implementación
descrita aquí está presente en el maestro actual posterior a `v0.8.0` y no se ha publicado en
una versión estable etiquetada.

Los archivos complementarios [`cli.md`](cli.html) y [`cli-spec.md`](cli-spec.html) son dueños
de los comandos, el contrato del proceso, las credenciales, las envolturas de salida y los
adaptadores de plataforma; este archivo es dueño del programa, su gramática, su semántica
estática, su texto canónico, su asignación al grafo de consulta del documento y las reglas de
representabilidad y preservación del perfil de edición. `MUST` y `MUST NOT` describen el
comportamiento requerido de los perfiles implementados; §8 registra únicamente la dirección
de diseño futuro y no es una lista de carencias actuales.

---

## 0. El perfil independiente implementado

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

El siguiente programa es el que escribe `mad demo`, y las pruebas de proceso de la Etapa 1 lo
ejecutan. `billing` y `ledger` son archivos SQLite aquí, así que el ejemplo se ejecuta sin
conexión; el mismo programa se vincula a MySQL, PostgreSQL o SQL Server cambiando
`sources.json`:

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

Cada hoja tiene una lista de salida explícita; la consulta de composición lee las claves de
salida de las hojas. El llamador vincula los nombres:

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

Con filas de Invoice `(1, 40)`, `(2, 60)` y filas de Payment `(1, 10)`, `(1, 15)`, las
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
`csv`, `json` y `ndjson`; `--json` escribe la envoltura del comando. `--param NAME=JSON` (repetible) y `--params FILE` vinculan parámetros declarados en tiempo de ejecución, validados antes de cualquier conexión; `--offset` requiere un `ORDER BY` explícito en la consulta
raíz y de lo contrario falla con `E_UNSUPPORTED`. `mad run` no lee ni escribe la caché de
resultados de un documento.

### 0.1.1 La gramática implementada

MADQL 1 usa una gramática para ambos perfiles. Un constructo fuera de ella es un diagnóstico,
no una aproximación silenciosa.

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

Reglas:

- UTF-8, sin BOM. Espacio, tabulador, CR, LF y un comentario de línea desde `--` hasta el
  final de la línea separan tokens. Un BOM o UTF-8 inválido es `E_SYNTAX`.
- Las palabras clave son ASCII, insensibles a mayúsculas y reservadas: `MADQL`, `SOURCE`,
  `QUERY`, `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`,
  `WHERE`, `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`,
  `MAX`, `AVG`. Una palabra reservada usada como nombre se entrecomilla con comillas dobles.
- `bare` coincide con `[A-Za-z_][A-Za-z_0-9]*`. Un nombre entre comillas dobles duplica una
  comilla incrustada y denota la secuencia escalar decodificada exacta; no puede estar vacío
  ni contener NUL, CR o LF. La comparación distingue mayúsculas y minúsculas.
- Un `string` está entre comillas simples y duplica una comilla incrustada; no puede contener
  NUL. Un `number` es un `-` opcional y dígitos ASCII, sin exponente y sin cero inicial salvo
  que el valor sea exactamente `0`. Un cero inicial es `E_SYNTAX`.
- A `MADQL` debe seguirle la versión `1` y `;`. Una versión distinta o un número de versión
  ausente es `E_VERSION`.
- `SELECT *` se rechaza con `E_UNSUPPORTED`; cada salida debe nombrar un campo (o agregado) y
  tiene una clave explícita o toma el nombre del campo.
- Una consulta con `ON` es una hoja: sus entradas son tablas físicas de ese origen, y `field`
  nombra un alias de tabla y un campo del esquema. Una consulta sin `ON` es de composición:
  sus entradas son símbolos de consulta, y `field` nombra una clave de salida hija.
- Las entradas aceptan un alias `AS` opcional. Una hoja puede unir varias tablas de su
  origen; una consulta de composición une salidas materializadas de hijos. Cada unión tiene
  exactamente una igualdad, evaluada de izquierda a derecha.
- Los predicados se combinan con AND y comparan un campo con un campo, una cadena o un
  número.
- Una consulta que mezcla salidas agregadas y no agregadas debe agrupar cada salida no
  agregada; `GROUP BY` sin un agregado es un error. `ORDER BY` nombra un campo en alcance; en
  una consulta agregada debe estar agrupado o ser una salida.
- `ROOT` nombra la consulta devuelta. Se comprueba cada consulta declarada, incluidos los
  nodos fuera del cierre de la raíz.
- `SELECT *`, expresiones arbitrarias, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`, `LIMIT`,
  parámetros y subconsultas no están en la gramática.

`COUNT(*)` cuenta filas; `COUNT(field)` cuenta entradas no NULL; `SUM` y `AVG` devuelven
decimales exactos, `MIN` y `MAX` conservan el tipo del operando, y `COUNT` devuelve un entero.
Los agregados ignoran las entradas NULL y un grupo totalmente NULL devuelve NULL. `AVG`
redondea a seis decimales. La agregación y la agrupación se evalúan localmente con aritmética
decimal exacta después de materializar las entradas: una entrada con más de 38 dígitos
significativos, un valor no numérico en un agregado numérico, un resultado no representable o
desbordamiento, un valor no finito o un valor que no cabe en su tipo de salida falla con
`E_UNREPRESENTABLE`. La escala decimal declarada de una columna SQLite es parte de su valor
(`NUMERIC(12,2)` devuelve `"40.00"`). El orden decimal usa comparación numérica, así que `10`
se ordena después de `9`.

**Semántica de comparación local.** Una unión o predicado de composición compara valores
SQLite materializados. La igualdad de texto es igualdad exacta de puntos de código Unicode
(SQLite `BINARY`), independiente de las colaciones del origen. Ambos operandos deben ser
enteros/booleanos o ambos deben ser texto/fecha/hora/marca temporal; un operando decimal
exacto, de punto flotante o binario es `E_TYPE` porque SQLite no puede compararlo sin pérdida,
y los tipos incompatibles también son `E_TYPE`. En cambio, una unión o predicado de hoja sigue
la comparación de su controlador de origen. MySQL no tiene `FULL JOIN`; la ejecución lo
rechaza con `E_UNSUPPORTED`. El comprobador advierte que una clave de unión no tiene unicidad
probada y que las lecturas de varios orígenes son independientes, no una transacción.

Los diagnósticos del lenguaje usan `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT` y
`E_CANCELLED`. Un diagnóstico de sintaxis o semántica lleva un `span` de bytes UTF-8 basado
en cero, con fin exclusivo, cuando se conoce. Las superficies de autoría de la CLI agregan
`E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT` y `E_INTERNAL`. Los códigos de salida son
propiedad de [`cli-spec.md`](cli-spec.html); en este archivo, los fallos de validación o
perfil salen con 6, los conflictos de destino o `--if-match` con 7, los errores de uso con 1
y un fallo interno de autoparse de emit con 9.

### 0.2 Proyección independiente del diseño (independiente)

El perfil independiente implementa proyección independiente del diseño: la lista explícita
de salidas de una consulta, no un diseño de informe, determina lo que expone. Una hoja expone
exactamente sus campos listados, bajo sus claves de salida, en orden; una consulta de
composición expone sus salidas ordenadas. Los campos necesarios solo para uniones, filtros o
agrupación se leen internamente pero no forman parte del resultado público. `SELECT *` no se
acepta; `check`/`run` revisan gramática, símbolos, referencias, salidas y vinculaciones (los
campos/tipos físicos solo con `--live` o una instantánea).

El perfil de edición de documentos existentes no deriva el texto del programa de una hoja a
partir del diseño. Exige que cada campo del esquema capturado se liste explícitamente y los
almacena todos como campos de consulta de la hoja en el documento; las columnas de ejecución
del documento siguen siendo los campos activos más requeridos que describe §2.2. El diseño a
largo plazo para almacenar salidas explícitas de hoja sigue abierto (§2.2.5, §8).

### 0.3 Estado e historia

La primera propuesta suponía que una hoja tenía una lista `SELECT` almacenada. El
almacén distribuido no la tiene: el `SELECT` generado de una hoja depende de los campos
activos. El perfil independiente resolvió el problema del esquema de resultados para
programas; el perfil de edición exige que un programa de hoja nombre todos los campos
almacenados y conserva la ejecución de campos activos del documento. La Etapa 2 añadió
`madql save`, `madql emit`, `madql apply` y `check --for-save` sobre el mismo analizador de
programas y grafo de consulta.

| Capacidad | Maestro actual | Notas |
| --- | --- | --- |
| Analizar/comprobar/ejecutar independiente | **Implementado** | `run`/`check`/`plan`, alias `madql`, `demo` |
| Vinculación y autorización independientes de origen | **Implementado** | archivo de vinculaciones o `--against`; modos de credenciales separados |
| Salidas ordenadas explícitas independientes | **Implementado** | el esquema de resultados viene del programa, no de un diseño |
| `GROUP BY`, agregados, `ORDER BY` independientes | **Implementado** | decimales exactos; materialización local |
| Guardado de documento existente | **Implementado** | `madql save` crea un documento con diseño de tabla generado |
| Emit de documento existente | **Implementado, con límites** | texto canónico; rechazos en §6.4; emit de predicados llega a `E_INTERNAL` (§6.1) |
| Apply de documento existente | **Implementado, con límites** | reemplaza predicados y un orden; cambios estructurales `E_UNSUPPORTED` (§6.2) |
| Publicación estable pública `v0.8.0` | **No incluido** | sin comandos MADQL ni de autoría en la versión etiquetada |
| Lenguaje MADQL futuro | **Solo diseño** | se conserva el nombre; la sintaxis experimental no promete compatibilidad (§8) |

El objetivo a largo plazo no ha cambiado: definir una consulta de varios orígenes que pueda
entenderse y usarse sin un diseño de informe. El perfil independiente lo entrega hoy; el
perfil de edición edita un documento existente sin expresar su diseño.

---

## 1. Qué es MADQL y qué no es

MADQL tiene dos perfiles operativos, ambos implementados en el maestro actual y ambos
experimentales. El **perfil independiente** (§0) define sus propias consultas; el llamador
vincula los nombres de origen a orígenes de datos configurados, y las salidas explícitas
determinan el resultado; no se requiere `.mad`, grafo de informe ni diseño. El **perfil de
edición de documentos existentes** (§1.1, §2–§6) es una proyección textual del grafo de
consulta que un `.mad` ya almacena: guarda un documento nuevo a partir de un programa, emite
el grafo de un documento existente como texto canónico y aplica una edición a un documento
existente que reemplaza predicados y un orden mientras preserva el diseño, los grupos, las
filas de origen, los extremos, las credenciales y los metadatos. Los comandos de edición
actuales son `madql save`, `madql emit`, `madql apply` y `check --for-save`.

| Asunto | Responsable |
| --- | --- |
| Gramática objetivo, referencias de origen, proyección, semántica estática, texto canónico, forma del resultado | este archivo |
| Ejecución independiente, vinculaciones de origen, autorización, credenciales, envolturas de salida, intercambio de diseño | [`cli.md`](cli.html) y [`cli-spec.md`](cli-spec.html) |
| Asignación al grafo de consulta y reglas de preservación del perfil de documentos existentes | este archivo |
| Traducir un `SELECT` pegado en una consulta | [`sql-entry.md`](sql-entry.html) |
| Formato de documento y almacén, identidad de fila de consulta, filas de diseño | [la especificación del formato `.mad`](../README.html) y `MAD/Source/rptq/store/MADStoreSchema.m` |

Tres reglas se cumplen en ambos perfiles:

1. **Ningún secreto ni extremo está en el programa.** En el perfil independiente el llamador
   vincula un nombre lógico de origen a un origen configurado y aporta la autorización. En el
   perfil de edición, una declaración de origen nombra un origen ya almacenado en el documento
   (para `apply`) o suministrado por el archivo de vinculaciones (para `save`); el documento
   registra extremos, nunca credenciales. El programa nunca contiene host, puerto, base de
   datos, usuario, contraseña ni cadena de conexión.
2. **Ningún diseño está en el programa.** El perfil independiente no tiene ninguno. El perfil
   de edición preserva el diseño del documento y no lo expresa; `save` genera un diseño de
   tabla; el intercambio de diseño es una superficie de CLI separada.
3. **Las salidas son asunto del programa.** El perfil independiente exige salidas explícitas,
   y estas determinan las columnas. El perfil de edición también exige salidas explícitas:
   una hoja lista todos los campos del esquema capturado, y una consulta de composición lista
   sus claves de salida en orden. Un lenguaje futuro puede cambiar cómo se almacena la
   proyección pública de una hoja; es una decisión de diseño (§8), no una función actual de
   edición.

El perfil de edición preserva además identidad de consulta, diseño, grupos, orígenes y
metadatos, y usa nombres de origen y consulta derivados del documento en lugar de ids de
almacén en el programa. `save` crea un documento nuevo; `apply` escribe un archivo nuevo y
nunca edita su entrada en el lugar.

### 1.1 Dos perfiles

| Capacidad | Perfil independiente | Perfil de edición de documentos existentes |
| --- | --- | --- |
| Documento base | Opcional; ninguno requerido | Requerido para `emit`/`apply`; `save` crea uno |
| Vinculación de origen | El llamador vincula nombres lógicos a orígenes configurados | Los símbolos de origen del programa deben coincidir con nombres de origen del documento (`apply`) o vinculaciones/instantáneas (`save`) |
| Autorización | El llamador aporta credenciales fuera del texto | El llamador aporta credenciales solo para captura en vivo; `emit`/`apply` son offline y no almacenan secretos |
| Identificadores | Sin ids de almacén; los símbolos son nombres locales del programa | Sin ids de almacén en el texto; `apply` empareja nombres de consulta almacenados (o una hoja sin nombre); emit deriva símbolos |
| Proyección de hoja | Salidas ordenadas explícitas; claves de `AS` o nombre de campo | Lista explícita de cada campo del esquema capturado; claves por defecto nombres de campo |
| Salidas de composición | Salidas ordenadas explícitas | Salidas explícitas `field AS key` en orden escrito |
| Grupos y agregación | `GROUP BY`, agregados, `ORDER BY` | Rechazados en el programa (`E_UNREPRESENTABLE`); se preservan los grupos de diseño del documento |
| Diseño | Ninguno requerido | Preservado por `apply`; emitido/ignorado por `madql emit`; generado por `save` |
| Esquema de resultado | Definido por el programa | Campos activos de ejecución del documento; `result`/`node-result` son autoritativos |
| Esquema público | Solo salidas; campos privados no direccionables | Todo el resultado activo-más-requerido del documento; el diseño del esquema público es futuro (§2.2.5) |
| Claves de unión | Salidas, o diseño futuro de clave oculta | Cualquier campo de esquema capturado que un padre requiera; las uniones de composición usan salidas hijas |
| Persistencia | Texto; `madql save` puede escribir un `.mad` | `emit` lee; `apply` escribe un `.mad` nuevo preservando la base |

El compilador existente de entrada SQL no lo usan `madql save`/`emit`/`apply`: la entrada SQL
reemplaza una consulta mediante borrar y recrear y puede dejar huérfanas referencias de
diseño. El perfil de edición usa las fábricas del grafo de consulta, preserva la identidad de
campo existente y rechaza un cambio estructural (`E_UNSUPPORTED`) en lugar de recrear una
consulta.

---

## 2. Qué puede representar el perfil de documentos existentes

Esta sección registra el comportamiento del almacén de documentos y del compilador que el
perfil de edición preserva. El perfil independiente comparte las primitivas del motor pero no
usa este modelo de documento; nada aquí restringe el lenguaje independiente.

### 2.1 El grafo de consulta

Un documento almacena un grafo de filas `RptqQuery`. Cada consulta posee:

- cero o más filas `RptqQueryTable`, cada una con un alias y una
  `RptqDatabaseSchemaTable` (una tabla física en la `inDatabase` de esa consulta) o una
  `upstreamQuery` (otro nodo de informe);
- un `RptqQueryField` por campo de esquema de cada tabla incluida;
- cero o más `RptqQueryLinks` (una condición de unión cada uno: campo izquierdo, campo derecho
  y un `MADLinkType`);
- cero o más filas `RptqQueryPredicate` (lado izquierdo, operador de comparación y lado
  derecho que es un campo o una cadena de valor almacenada; los predicados se combinan con
  AND);
- cero o más filas `RptqQueryGroup` (campo, dirección de orden, peso y las secciones de
  cabecera/pie de grupo del informe);
- un `sqlSourceText` (procedencia del último texto de entrada SQL aplicado), `override` y
  `overrideText`, y una ranura `cachedText`.

Las entidades y columnas se declaran en `MAD/Source/rptq/store/MADStoreSchema.m`. Los tipos de
unión están en `MAD/Source/MADQueryLinkType.h`; los operadores de predicado en
`MAD/Source/MADPredicateOperator.h`.

Una **consulta de origen** (una hoja) tiene una `inDatabase`, cero o más tablas físicas y (en
el perfil de edición) exactamente una tabla. Una **consulta de composición** tiene tablas de
consulta cuyo `upstreamQuery` apunta a otras consultas, cero o más enlaces y campos de salida.
Una consulta con origen y entrada ascendente a la vez, o sin ninguno de los dos, no la crea
`madql save` y queda fuera del perfil de edición; `emit` rechaza una hoja sin tabla, con más
de una tabla o con enlaces, y una consulta de composición sin entrada, sin salida o con un
árbol de unión no reducible (§6.1). El grafo debe ser acíclico. Un informe estándar de una
consulta no tiene `RptqDocument.rootQuery`; su consulta de hoja predeterminada es la raíz del
informe. Una composición tiene una consulta raíz almacenada.

### 2.2 Salidas de hoja, campos activos y proyecciones almacenadas

Una consulta de hoja no tiene una lista `SELECT` almacenada. Su `SELECT` generado es el
conjunto de campos que requieren los elementos de datos, elementos de agregado, elementos de
código de barras, enlaces, grupos y consumidores posteriores del informe —
`MADQueryActiveQueryFields` — y los nombres de columna son alias generados
`"<queryAlias>"."<schemaField>"` ordenados por el alias
(`MADQuerySelectExpressionActiveFields`). La forma de todos los campos es una vista previa
del diseñador; la actualización usa el conjunto activo. Las columnas `outputKey`/`outputIndex`
existen en cada fila de campo, pero el compilador de hojas las ignora; no hay una lista de
salidas de hoja que respete.

Una consulta de composición sí tiene una lista de salidas: su `SELECT` es
`orderedOutputFieldsWithError:`, los campos con un `outputKey` no vacío ordenados por
`outputIndex`, cada uno emitido bajo esa clave (`MAD/Source/MADQueryFull.m`).

Por tanto, una hoja sin campos activos (sin diseño, enlace, grupo ni requisito de padre)
compila un SELECT vacío y la actualización falla con el código 5774 ("Empty query while using
only active fields"); no devuelve todas las columnas del esquema. Un predicado de hoja no
agrega por sí mismo una columna de resultado; un predicado de composición exige que el hijo
proyecte su operando, así que el recorrido de actualización lo agrega a los campos
requeridos.

#### 2.2.1 Proyección de hoja en MADQL 1

MADQL 1 no acepta `SELECT *`: el analizador lo rechaza con `E_UNSUPPORTED`. El perfil de
edición exige que un programa de hoja liste cada campo del esquema capturado exactamente una
vez, en cualquier orden; `save` almacena un `RptqQueryField` por campo de esquema y `emit` los
escribe en orden canónico de nombre de campo. Las columnas de ejecución del documento guardado
siguen siendo los campos activos más requeridos de §2.2, no el orden escrito del programa: el
diseño de tabla generado enlaza los campos de salida de izquierda a derecha en el orden de
salida del programa, y la actualización selecciona los campos que requieren el diseño, los
enlaces, los grupos y los padres.

Ortografías que engañan a un lector de SQL:

| Ortografía | Qué es | Por qué engaña |
| --- | --- | --- |
| `SELECT *` | Rechazado con `E_UNSUPPORTED` | Los lectores de SQL esperan todas las columnas; MADQL exige salidas explícitas |
| `FROM q21` | Una entrada de consulta ascendente, no una tabla | Parece un nombre de tabla |
| `field AS key` | Una vinculación de clave de salida (composición; los alias de hoja no se preservan) | Parece un alias de expresión SQL |
| `WHERE n = 1` | Una cadena de valor almacenada, emitida sin comillas cuando parece numérica | Los lectores de SQL esperan tipado numérico |
| `JOIN ... ON a = b` | Una igualdad en una arista del grafo | Los lectores de SQL esperan predicados de unión arbitrarios |
| Sin `GROUP BY` | Los grupos son estado de diseño, no texto de consulta | Los lectores de SQL esperan agrupación en la sentencia |

#### 2.2.2 Una hoja con diseño, grupo y requisito de padre

Tome una tabla `Customer` con `CustomerID`, `CompanyName`, `City`, `Phone` y `Country`. El
diseño de la hoja muestra `CompanyName` en Report Detail; la consulta agrupa por `City`; un
padre de composición une por `CustomerID`.

El motor selecciona `CompanyName` porque la etiqueta de datos lo referencia, `City` porque el
grupo lo referencia y `CustomerID` porque el campo de unión del padre es un campo requerido.
`Phone` y `Country` no están activos y ningún consumidor los requiere. El SQL de la hoja son
los alias generados `"Customer0"."City"`, `"Customer0"."CompanyName"` y
`"Customer0"."CustomerID"`, ordenados por el alias completo. El resultado expone esas tres
columnas con esas claves.

Agregue una etiqueta de datos para `Phone`: se une al conjunto activo y al resultado, añadida
después de `CustomerID` en este ejemplo de una sola tabla. Quite la etiqueta de `CompanyName`:
`CompanyName` desaparece solo si ningún elemento, enlace, grupo o padre lo requiere. Quite el
grupo de `City`: `City` desaparece salvo que algo más lo referencie. Quite `CustomerID` de la
unión del padre: la hoja puede dejar de seleccionarlo y la referencia del padre debe irse con
él. Sin diseño alguno, el grupo sigue haciendo activo a `City` y el requisito del padre sigue
haciendo activo a `CustomerID`; sin diseño, grupo, enlace ni requisito de padre, el conjunto
activo está vacío y la actualización falla con el código 5774.

#### 2.2.3 Los modos de selección de campos

| Modo | Qué se selecciona | Dónde se usa | Direccionable por un consumidor |
| --- | --- | --- | --- |
| Activo más requerido (actualización) | Elementos, enlaces, grupos y campos requeridos descendientes | `MADQueryFull` con `onlyActiveFields:YES`; actualización | Cada columna seleccionada en el resultado de hoja |
| Todos los campos | Cada campo de cada tabla de consulta | Vista previa del diseñador; respaldo de `query` en `serve`; `SQLOnlyActiveFields:NO` | No; no es el resultado de actualización |
| Salidas ordenadas explícitas (independiente) | Salidas públicas; los campos privados quedan internos | Ejecutor independiente | Solo las salidas |

#### 2.2.4 Encontrar el esquema efectivo

Las columnas efectivas de una hoja dependen del contexto del documento: sus elementos de
diseño, enlaces, grupos y los campos requeridos del padre. El texto del programa no es un
esquema.

| Superficie | Qué informa | ¿Es el esquema efectivo? |
| --- | --- | --- |
| `mad describe --query N` de una vez | Las columnas/claves de salida activas compiladas de una hoja desde `MADQueryFull` (claves generadas del alias de consulta como `"Customer0"."City"`; `table` lleva el nombre de tabla de esquema almacenado, más tablas de esquema capturadas); las salidas ordenadas de un nodo de composición | No; es la proyección compilada/activa (hoja) o las salidas declaradas (composición), no el conjunto candidato neutral ni el esquema de resultado retenido |
| `serve` `describe` con `query` | Cada campo por tabla de una hoja bajo claves del alias almacenado (`<alias>.<field>`; `table` lleva el alias almacenado), o las salidas ordenadas de un nodo de composición; funciona antes de cualquier actualización | No para una hoja; es la lista de campos candidatos, no la selección activa de actualización ni las columnas del resultado |
| `layout-model --query N` | Secciones, elementos, vinculaciones de campo | No; muestra qué campos selecciona el diseño, no las columnas del resultado |
| `node-result --query N` | Las `columns` y `rows` reales del resultado retenido | Sí, tras una actualización; autoritativo para una hoja y un nodo |
| `export --query N --format json` | Las columnas y filas reales del nodo | Sí; `json-report` es solo para la raíz |
| `mad query --query N` de una vez | SQL de campos activos para una hoja | El SQL, no un esquema; puede estar vacío |
| `serve` `query` | Primero SQL de todos los campos, luego SQL activo de respaldo | No; el respaldo es una vista previa, no la consulta de actualización |

El `mad describe --query N` de una vez deriva las columnas de una hoja de la consulta
compilada de campos activos (`MADQueryFull -copySQLWithManagedObjectContext:`) e informa
claves generadas del alias de consulta como `"Customer0"."City"`; el campo `table` de la
columna lleva el nombre de tabla de esquema almacenado, no esa clave. `serve` `describe` con
`query` informa en cambio cada campo de las tablas de consulta de la hoja usando claves del
alias almacenado como `Customer.City`, y su campo `table` lleva el alias almacenado; un nodo
de composición informa salidas ordenadas en ambas superficies (el campo `table` es el nombre
de la consulta ascendente en `serve`). Ninguna superficie es el esquema de resultado efectivo
o retenido. La lectura que devuelve claves y orden reales de columnas de resultado es
`node-result` o un export de nodo.

#### 2.2.5 El objetivo de esquema público (diseño futuro)

Hoy una hoja no tiene distinción público/privado: su tabla materializada contiene los campos
activos y requeridos, y un padre puede referenciar cualquiera de ellos haciéndolo requerido.
Los siguientes tres diseños se registran como dirección de diseño futuro, no como
comportamiento actual:

| Diseño | Esquema público | Claves de unión | Coste |
| --- | --- | --- | --- |
| A. Solo salidas | Campos `outputKey` en orden `outputIndex` | Una clave de unión del padre debe ser una salida | Cambios en compilador, resolvedor y `describe`/`node-result`; sin bandera oculta |
| B. Salidas más claves ocultas | Salidas más claves privadas declaradas | Una clave privada puede ser referenciada por un padre pero no expuesta hacia fuera | Necesita bandera oculta/de proyección y reglas de resolvedor; probablemente una revisión de almacén |
| C. Activo-más-requerido actual | Todo el resultado activo-más-requerido | Cualquier campo del esquema | Sin cambio; sin esquema público estable |

El perfil independiente ya publica solo sus salidas explícitas. Un perfil de edición futuro
necesitaría claves de salida únicas y un orden `outputIndex` total y sin duplicados;
`orderedOutputFieldsWithError:` solo comprueba actualmente que exista una clave no vacía. Los
documentos existentes deben conservar el comportamiento actual salvo que el autor opte
deliberadamente; esa migración y la bandera de modo son trabajo futuro (§8).

### 2.3 Alias de tabla y nombres de entrada

`RptqQueryTable` lleva un alias almacenado. La entrada SQL calcula alias (`Invoice`,
`Invoice0`, ...) y rechaza un alias libre; el SQL generado usa un `queryAlias` separado con
índice. El perfil de edición de MADQL acepta un alias `AS` opcional en cada entrada, lo
almacena en la tabla de consulta y lo emite; el alias de entrada de una hoja por defecto es
su nombre de tabla. `apply` exige que el nombre de tabla y el alias de un programa de hoja
sean iguales a los almacenados; cambiar cualquiera es `E_UNSUPPORTED`. Una entrada de
composición se identifica por el símbolo de su consulta hija y puede tener alias; los alias de
entrada deben ser únicos dentro de la consulta. Un alias de entrada de composición duplicado
es `E_UNREPRESENTABLE`.

El símbolo de programa de una entrada de composición es el símbolo de la consulta hija, y una
referencia de campo es `<childSymbol>.<childOutputKey>`; con un alias, el programa usa
`<alias>.<childOutputKey>` y el alias se almacena y se emite.

### 2.4 Uniones y predicados

Un enlace almacenado es exactamente un par de campos, y el generador añade `ON left = right`
para cada tipo de enlace (`MAD/Source/MADQueryFull.m`). El almacén puede contener `INNER`,
`EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` y `FULL OUTER`. El programa de edición
acepta solo `INNER`, `LEFT`, `RIGHT` y `FULL`, cada uno con un `ON` y `OUTER` opcional; otras
palabras de unión son errores de sintaxis. Una hoja en el perfil de edición lee exactamente
una tabla, así que no tiene uniones; una consulta de composición conecta cada entrada con una
igualdad. Otros tipos de enlace almacenados (`EQUI`, `NATURAL`, `CROSS`) quedan fuera del
perfil previsto; el `emit` actual convierte cualquier enlace que no sea LEFT/RIGHT/FULL en
`INNER JOIN` en lugar de rechazarlo (§6.4).

Un predicado tiene un operador de `=`, `<>`, `>`, `>=`, `<`, `<=` y un lado izquierdo que es
un campo. El lado derecho es un campo o una cadena de valor almacenada. Todos los predicados
se combinan con AND. No hay `OR`, `IN`, `LIKE`, `BETWEEN`, función, subconsulta, `NOT`,
`IS NULL` ni literal `NULL`. Un valor se almacena como cadena; un programa puede escribir una
cadena o un número. Un literal de cadena que contiene una barra invertida es
`E_UNREPRESENTABLE` en el perfil de edición. El `emit` canónico escribe un valor almacenado
que parece numérico sin comillas y los demás valores entre comillas simples.

### 2.5 Los grupos son presentación además de definición

Un `RptqQueryGroup` es a la vez clave de orden a nivel de consulta y dueño de las secciones
de cabecera/pie de grupo del informe. El generador SQL nunca emite `GROUP BY`; la agrupación
y la agregación se calculan sobre la tabla SQLite materializada. El perfil de edición rechaza
`GROUP BY` y salidas agregadas en un programa con `E_UNREPRESENTABLE` ("use layout group
bands"). `emit` omite los grupos; `apply` preserva cada grupo y sus secciones porque nunca
cambia las tablas, campos ni diseño de la consulta. Un perfil futuro puede asignar
`GROUP BY`/`ORDER BY` a grupos y secciones almacenados (§8, decisión 3).

### 2.6 Composición e informes por nodo

Cada nodo de una composición es un informe completo con su propia consulta y diseño; la raíz
es el nodo predeterminado del documento, no el único informe
([Composition Reports](../composition.html)). Un nodo no raíz que no es una entrada
ascendente de la raíz sigue siendo un informe legal y visible. `emit` declara cada consulta
del documento, incluidos los nodos fuera del cierre de la raíz. `apply` puede apuntar a
cualquier subconjunto de consultas almacenadas nombradas por el programa y deja el resto
intacto. Un nodo puede ser consumido por más de una consulta y a cualquier profundidad
finita; el grafo debe ser acíclico.

---

## 3. El perfil de edición de documentos existentes

El perfil de edición está implementado en el maestro actual mediante `check --for-save`,
`madql save`, `madql emit` y `madql apply`. El texto del programa no contiene ids de almacén
ni la palabra clave `ID`: los orígenes y las consultas se nombran con símbolos locales del
programa. `save` asigna identidades de almacén y escribe un documento nuevo; `emit` lee un
documento existente; `apply` escribe un documento nuevo a partir de una base.

### 3.1 Ejemplos de programa

Un programa de una hoja guardado como `sales.mad` (descrito como coincidente con el origen
SQLite `sales`) es:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad` escribe el texto canónico siguiente. Como un informe estándar de una
consulta no tiene nombre de consulta almacenado, el emisor sintetiza el símbolo de consulta
`main`; como no tiene nombre lógico de origen almacenado, el emisor deriva el símbolo de origen
del nombre del archivo del documento (`sales`). Los campos de hoja se emiten en orden canónico
de nombre de campo (`amount`, `id`, `region`), no en el orden del programa; el diseño generado
y la lista `outputs` de `save` en JSON siguen reflejando el orden de salida del programa para
el diseño.

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Una composición declara hojas y una raíz de composición:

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

`madql emit` escribe:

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

Aquí el documento guardado almacena los nombres de las consultas de hoja (`invoices`,
`payments`) y el nombre de la raíz (`joined`), así que los símbolos de origen emitidos vienen
de los nombres de consulta de las hojas; las salidas de composición permanecen en el orden
escrito y los campos de cada hoja están en orden canónico de nombre. La línea en blanco antes
de `ORDER BY` es el formato actual del emisor.

### 3.2 Alcance y límites de representabilidad

En alcance del perfil de edición:

- declaraciones de origen, símbolos, una raíz, hojas y consultas de composición;
- una hoja que lee exactamente una tabla capturada con todos los campos capturados,
  predicados opcionales y como máximo un orden;
- una consulta de composición que lee símbolos de consulta declarados, une cada entrada con
  una igualdad, proyecta salidas nombradas y lleva predicados y como máximo un orden;
- `check --for-save`, `save` (crear un documento con un diseño de tabla generado), `emit` y
  `apply` contra un documento existente.

Fuera del perfil o rechazado:

| Constructo | Resultado | Notas |
| --- | --- | --- |
| Hoja que lee no exactamente una tabla | `E_UNREPRESENTABLE` | Dividir en una consulta por tabla y unir en una consulta de composición |
| Hoja omite o repite un campo capturado | `E_UNREPRESENTABLE` | Los campos faltantes se nombran en orden |
| Salida agregada o `GROUP BY` en una consulta | `E_UNREPRESENTABLE` | Los documentos agregan mediante elementos de diseño y bandas de grupo |
| Más de un orden | `E_UNREPRESENTABLE` | Una consulta almacenada tiene un campo de orden |
| Clave de salida duplicada | `E_SYNTAX` | Diagnóstico del perfil de edición |
| `SELECT *` | `E_UNSUPPORTED` | Rechazo del analizador; salida 6 |
| Literal de cadena con barra invertida | `E_UNREPRESENTABLE` | El valor de predicado portátil no puede almacenarlo con seguridad |
| Alias de entrada de composición repetido | `E_UNREPRESENTABLE` | Una consulta de documento no puede auto-unir la misma entrada |
| Uniones de composición distintas de entradas menos uno | `E_UNREPRESENTABLE` | Una igualdad por entrada unida |
| Raíz hoja con varias consultas, o una consulta de composición | `E_UNREPRESENTABLE` | Varias consultas necesitan una raíz de composición |
| Aplicar un cambio estructural | `E_UNSUPPORTED` | Cambio de tabla, alias, campos, unión, entrada o vinculación de salida |
| Aplicar una consulta nueva o eliminada | `E_BINDING` | `apply` preserva identidades de consulta existentes |
| Palabras de unión `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | No están en la gramática del programa de edición |

Guardar un programa crea las filas de origen, el esquema, el grafo de consulta, las secciones
estructurales para nodos no raíz y un diseño de tabla editable generado para la raíz: una
etiqueta de título en report-header, encabezados de columna en page-header y campos de datos
de detalle en el orden de salida del programa raíz. `save` siempre escribe `"layout": true`;
no crea un informe sin diseño.

---

## 4. Sintaxis concreta para el perfil de edición

El perfil de edición usa la gramática de §0.1.1 sin cambios. No añade palabra clave `ID`,
producción de identificador de almacén, forma `SELECT *` ni sintaxis nueva de literal o unión.
Las reglas semánticas siguientes deciden si un programa analizado es representable.

- Una versión distinta de `1` es `E_VERSION`; un token malformado o la falta de `AS`, `SELECT`,
  `FROM`, `;` o `ROOT` es `E_SYNTAX`. `SELECT *` es `E_UNSUPPORTED`.
- Los nombres `quoted` están entre comillas dobles; una comilla duplicada codifica una comilla.
  El nombre decodificado no debe estar vacío ni contener NUL, CR o LF. Los nombres desnudos y
  entrecomillados denotan secuencias exactas de escalares Unicode; la comparación distingue
  mayúsculas y minúsculas.
- Los literales `string` están entre comillas simples; una comilla duplicada codifica una
  comilla; NUL está prohibido. `number` es un `-` opcional y dígitos ASCII, sin exponente y sin
  cero inicial salvo `0`.
- Una `input` es un nombre de tabla física cuando la consulta declara `ON <source>`, y un
  símbolo de consulta en caso contrario. Un `AS <name>` opcional nombra su alias; si se omite,
  el alias es el nombre de entrada. Los dos espacios de nombres no se solapan dentro de una
  consulta.
- La `projection` es siempre una lista de salidas no vacía. Las salidas de una hoja deben
  cubrir cada campo capturado una vez; las salidas de una consulta de composición deben
  nombrar claves de salida hijas. El analizador acepta agregados sintácticamente, y el perfil
  de edición los rechaza después con `E_UNREPRESENTABLE`.
- `GROUP BY` y varios términos `ORDER BY` se analizan, y el perfil de edición los rechaza con
  `E_UNREPRESENTABLE`. Los predicados `WHERE` se combinan con AND; `NATURAL`, `CROSS`, `EQUI`,
  `OR`, `IN`, `LIKE`, `BETWEEN`, funciones, subconsultas, `NOT`, `IS NULL` y `NULL` no se
  aceptan.

---

## 5. Semántica estática del perfil de edición

Los diagnósticos del perfil de edición provienen de `MADCLIEditingProfile`. Usan
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` y `E_SNAPSHOT`, y llevan un objeto de
diagnóstico con `code`, `message`, `query` opcional, `field` opcional y `span`
(`startByte`/`endByte`, bytes UTF-8 o `null`). `check`/`run`/`plan` independientes usan
`MADQLChecker` y sus códigos `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE` y
`E_ROOT` cuando corresponde. `check --for-save` ejecuta el comprobador independiente; sus
diagnósticos de perfil de edición del perfil de guardado se evalúan solo cuando se suministra
`--snapshot`. Con `--live` y sin instantánea, la representabilidad no se evalúa y el resultado
informa `saveable: true` con `saveDiagnostics` vacío.

### 5.1 Espacios de nombres, identidad y pertenencia

1. Un símbolo de origen y un símbolo de consulta son nombres locales del programa. Cada
   símbolo de consulta debe ser único (`E_SYNTAX` en el perfil de edición; `E_DUPLICATE` en el
   comprobador independiente). Los símbolos de origen y consulta son espacios de nombres
   separados. Los símbolos de consulta canónicos emitidos son el nombre de consulta
   almacenado, `main` para una única consulta de informe sin nombre, o `q<queryID>` cuando no
   tiene nombre en un documento de varias consultas; los nombres duplicados reciben sufijos
   `_2`, `_3`, .... Los símbolos de origen canónicos emitidos son el nombre de consulta de la
   hoja en una composición, el nombre del archivo del documento para un informe de una hoja,
   o el respaldo `s<queryID>`, con sufijos si hace falta.
2. No hay id de almacén en el programa. `apply` empareja cada consulta del programa con una
   consulta existente del documento por el `RptqQuery.name` almacenado; un informe estándar
   cuya única consulta de hoja no tiene nombre se empareja por posición. Una consulta del
   programa que no coincide con ninguna existente es `E_BINDING`; `apply` nunca crea ni
   elimina una consulta. Puede nombrar un subconjunto de las consultas de una composición; las
   consultas no nombradas se preservan. `ROOT` debe nombrar una consulta declarada en el
   programa.
3. El símbolo de origen de una declaración debe nombrar un origen que el comando pueda
   resolver: `save` requiere una vinculación y un esquema capturado para cada origen declarado
   (de archivos `--snapshot` o captura en vivo); `check --for-save` requiere `--bindings` más
   `--live` o `--snapshot`, pero evalúa los diagnósticos de representabilidad del perfil de
   edición solo con `--snapshot` (`--live` comprueba la ruta independiente/catálogo y no
   evalúa representabilidad); `apply` requiere que el documento tenga un origen con ese nombre
   (derivado del nombre del archivo para un informe de una hoja, o de los nombres de consulta
   de hoja en una composición). Un origen desconocido es `E_BINDING`; una instantánea ausente,
   incompleta o no coincidente es `E_SNAPSHOT` (o `E_INPUT` para un archivo de instantánea
   ilegible).
4. Un símbolo no es un nombre de documento. `QUERY q21` no lee ni escribe `RptqQuery.name`;
   `save` escribe los símbolos de consulta del programa como nombres almacenados para
   documentos de varias consultas y deja sin nombre la consulta de hoja de un informe único.
5. Las referencias hacia delante entre consultas son legales; las consultas se procesan en
   orden de dependencia. Un ciclo es `E_SYNTAX` en el perfil de edición y `E_CYCLE` en el
   comprobador independiente.

### 5.2 Entradas y alias

1. En una hoja, la única entrada es una tabla física del origen declarado de la consulta,
   resuelta contra el esquema capturado de ese origen. El nombre de tabla debe coincidir con
   la ortografía capturada; un nombre entrecomillado se compara exactamente.
2. En una consulta de composición, cada entrada es un símbolo de consulta declarado que no es
   la propia consulta y no crea un ciclo (`E_BINDING` para un hijo no declarado, `E_SYNTAX`
   para un ciclo). Una entrada de hoja y una entrada de consulta no pueden compartir una
   cadena `FROM`/unión.
3. Un alias de entrada por defecto es el nombre de entrada; un `AS <name>` explícito se
   almacena en el `RptqQueryTable` y se emite. El nombre de tabla y el alias de una hoja son
   estructurales en `apply`: cambiar cualquiera es `E_UNSUPPORTED`. El alias de una entrada de
   composición debe ser único dentro de la consulta; un alias repetido es
   `E_UNREPRESENTABLE`.
4. Cada referencia de campo está calificada por un alias de entrada. Una referencia a un alias
   que no está en la consulta es `E_BINDING` (perfil de edición) o `E_REFERENCE` (comprobador
   independiente); un campo que no está en el esquema o lista de salida de esa entrada es
   `E_BINDING` (edición) o `E_FIELD` (independiente).

### 5.3 Proyección

1. La lista de salidas de una hoja debe contener cada campo del esquema capturado exactamente
   una vez. Omitir un campo es `E_UNREPRESENTABLE`, nombrando los campos faltantes en orden;
   seleccionar un campo más de una vez es `E_UNREPRESENTABLE`. Una salida agregada es
   `E_UNREPRESENTABLE`.
2. La clave de una salida de hoja es su nombre `AS` explícito o el nombre del campo; una clave
   duplicada es `E_SYNTAX`. El `save` y `emit` actuales no preservan un alias de salida de
   hoja: `save` triunfa y almacena el campo del esquema bajo su nombre de campo, y `emit`
   escribe el nombre del campo. No confíe en que un alias `AS` de hoja haga ida y vuelta
   (§6.4).
3. La proyección de una consulta de composición debe ser una lista de salidas no vacía; cada
   salida es `<input>.<childOutputKey> AS <key>` (la clave explícita o la clave de salida
   hija). El alias de entrada y la clave de salida hija deben resolverse (`E_BINDING`); una
   clave duplicada es `E_SYNTAX`; una salida agregada es `E_UNREPRESENTABLE`.
4. El orden de salida es el orden escrito y se convierte en `outputKey`/`outputIndex` en las
   filas `RptqQueryField` correspondientes. Un campo usado solo en una unión o predicado no es
   una salida; permanece como fila de campo no de salida.
5. El `emit` canónico ordena los campos de una hoja por nombre de campo del esquema y luego
   por identificador de campo de consulta. Ordena las salidas de una consulta de composición
   por `outputIndex`. El diseño generado por `save` ordena los campos de datos de la raíz en
   el orden de salida escrito del programa raíz.

### 5.4 Uniones

1. Una hoja en el perfil de edición no tiene uniones: unir dos tablas en una hoja es
   `E_UNREPRESENTABLE`. Una consulta de composición debe tener una unión por cada entrada
   después de la primera (`joins.count + 1 == inputs.count`); de lo contrario es
   `E_UNREPRESENTABLE`.
2. Una unión tiene exactamente una igualdad, `left = right`; ambos lados son campos y ambos
   deben resolverse a claves de salida hijas. Los tipos de unión son `INNER`, `LEFT`, `RIGHT`
   y `FULL`; `OUTER` se acepta después de `LEFT`, `RIGHT` o `FULL` y `emit` lo omite. Otras
   palabras de unión son `E_SYNTAX` en un programa.
3. Un enlace del documento que usa otro tipo almacenado (`EQUI`, `NATURAL`, `CROSS`) queda
   fuera del perfil previsto; el `emit` actual lo convierte en `INNER JOIN`. El grafo debe ser
   acíclico; los ciclos son `E_SYNTAX` (edición) o `E_CYCLE` (independiente).
4. Cada entrada está conectada por la cadena `FROM`/unión por construcción; la gramática no
   tiene unión por comas ni unión cruzada. `apply` rechaza cualquier cambio a entradas,
   uniones o vinculaciones de salida de una consulta de composición (`E_UNSUPPORTED`).

### 5.5 Predicados

1. Cada predicado es `field operator (field | literal)`. El campo izquierdo y un campo derecho
   se resuelven contra el alias y campo de esquema (hoja) o clave de salida hija (composición).
   Un literal es una cadena o un número; su forma almacenada es la cadena decodificada. Un
   literal de cadena con barra invertida es `E_UNREPRESENTABLE` en el perfil de edición.
2. Los predicados se combinan con AND en orden escrito y los duplicados son redundantes, no
   errores. No hay `OR`, `IN`, `LIKE`, `BETWEEN`, función, subconsulta, `NOT`, `IS NULL` ni
   literal `NULL`.
3. Un predicado cuyos operandos no pueden compararse fielmente es `E_TYPE` en una consulta de
   composición; un predicado de hoja sigue la comparación de su controlador. `apply` reemplaza
   todos los predicados de cada consulta editada y los vincula a las filas de campo
   existentes. El orden almacenado es el orden del programa.
4. `ORDER BY` acepta como máximo un orden en el perfil de edición; más es
   `E_UNREPRESENTABLE`. Su campo debe resolver a un campo capturado (hoja) o clave de salida
   hija (composición), de lo contrario `E_BINDING`. `ASC` es el valor predeterminado; `emit`
   escribe siempre `ASC` o `DESC`.
5. El `emit` actual escribe cada predicado entre paréntesis; el analizador de MADQL no acepta
   predicados entre paréntesis. Por tanto `emit` falla con `E_INTERNAL` (salida 9) y no
   escribe texto para un documento que lleva algún predicado (§6.1).

### 5.6 Raíz y alcanzabilidad

1. Se requiere exactamente un `ROOT <query symbol>;`, y el símbolo debe nombrar una consulta
   declarada (`E_BINDING` en el perfil de edición; `E_ROOT` en el comprobador independiente).
2. Un programa de una consulta debe ser una hoja (`QUERY ... ON ...`); una única consulta de
   composición es `E_UNREPRESENTABLE`. Un programa con varias consultas debe tener una raíz de
   composición; una raíz de hoja con varias consultas es `E_UNREPRESENTABLE`.
3. Una consulta que no es ascendente de la raíz es legal y visible de forma independiente
   (§2.6); `emit` la declara y `apply` puede apuntarla o preservarla como cualquier otra
   consulta. Una consulta puede alimentar varios consumidores. El grafo debe ser acíclico.
4. En un informe estándar de una consulta no hay fila de raíz almacenada; `emit` nombra la
   consulta de hoja predeterminada como `ROOT main;` y `apply` preserva el estado sin raíz. En
   una composición se preserva la raíz almacenada; `apply` no la cambia. Aplicar un programa
   que intenta cambiar la forma de la raíz es rechazado por las comprobaciones de programa
   anteriores.

### 5.7 Comprobaciones sin conexión y vinculadas

| Comando | Lee | Escribe | Comprobaciones y conexiones |
| --- | --- | --- | --- |
| `run` / `madql run` | programa, vinculaciones o documento | filas o archivo | gramática, símbolos, referencias, salidas, campos/tipos en vivo, credenciales; conecta |
| `check` / `madql check` | programa, vinculaciones/documento opcionales | nada | comprobaciones de grafo; `--live` o instantánea agrega comprobaciones de documento/catálogo; `--for-save` necesita `--bindings` más `--live` o `--snapshot`, y evalúa la representabilidad del perfil de guardado solo con `--snapshot` |
| `plan` / `madql plan` | programa, vinculaciones o documento | nada | etapas de ejecución y SQL; sin filas; `--live` opcional |
| `madql save` | programa, vinculaciones, instantáneas o metadatos en vivo | `.mad` nuevo | análisis, vinculaciones, esquema capturado, diagnósticos del perfil de edición, diseño generado; la captura en vivo conecta para orígenes con contraseña |
| `madql emit` | `.mad` | texto a stdout o `--out` | sin conexión; perfil/forma y autoparse canónico; sin credenciales |
| `madql apply` | programa, `.mad` base | `.mad` nuevo | sin conexión; esquema suministrado por el documento, diagnósticos del perfil de edición, comprobaciones estructurales, `--if-match` opcional; sin credenciales ni vinculaciones |

`check --for-save` informa `saveable` y `saveDiagnostics` y agrega `save-profile` a
`checksPerformed`. Sus diagnósticos de representabilidad del perfil de guardado se evalúan
solo cuando se suministra `--snapshot`; con `--live` y sin instantánea, `check --for-save`
ejecuta las comprobaciones independientes/catálogo, no evalúa representabilidad e informa
`saveable: true` con `saveDiagnostics` vacío (un programa de proyección parcial sale con 0).
Sin `--bindings` ni `--against`, `check` informa `level: "graph"`; con vinculaciones pero sin
catálogo informa `documentChecks: "pending"`. El modo instantánea es sin conexión y rechaza
opciones de autenticación, `--live` y TLS; `--live` y `--snapshot` son mutuamente excluyentes.
Las instantáneas deben estar completas y su `logicalName` debe coincidir con un origen
declarado; una instantánea de un solo origen sin `logicalName` hereda el único símbolo de
origen del programa. `apply` realiza las mismas comprobaciones de perfil contra el documento y
no tiene modo forzado. `--param` y `--params` se rechazan con `E_UNSUPPORTED`.

---

## 6. Serialización, apply y preservación

`emit` y `apply` son las operaciones de serialización del perfil de edición. Son sin conexión;
ninguna se conecta a un origen. `save` es la operación inversa: convierte un programa
comprobado en un documento nuevo con orígenes, esquema, grafo de consulta, secciones y un
diseño de tabla generado.

### 6.1 Texto canónico y emit

`madql emit DOC [--out PATH]` escribe un programa UTF-8 con `MADQL 1;` primero, un LF final y
sin BOM. `--out PATH` escribe el archivo atómicamente, reemplazando una ruta existente; sin
`--out` o con `--out -` escribe a stdout; `--json` requiere `--out PATH` e informa `path` y
`bytes` (si no, uso `E_USAGE`). `emit` solo lee el documento y nunca actualiza ni escribe
caché.

Reglas canónicas:

1. Las declaraciones de origen van primero, deduplicadas por símbolo de origen, en orden de
   primer uso entre consultas ordenadas por dependencia; luego una línea en blanco si hay
   orígenes.
2. Las definiciones de consulta siguen en orden de dependencia (consultas ascendentes antes
   que consumidores); la raíz se nombra al final con `ROOT <symbol>;`.
3. Las palabras clave van en mayúsculas; dos espacios de sangría para `SELECT` y `FROM`; una
   declaración por consulta separada por una línea en blanco; sin tabuladores; sin
   comentarios.
4. Los símbolos e identificadores van desnudos si coinciden con `[A-Za-z_][A-Za-z_0-9]*` y no
   son palabras clave; de lo contrario van entre comillas dobles con comillas dobladas.
5. Una hoja es `QUERY <symbol> ON <source> AS` con `SELECT <fields>` en orden canónico de
   campo y `FROM <table> AS <alias>`; el `AS <alias>` se emite siempre. Una consulta de
   composición es `QUERY <symbol> AS` con salidas ordenadas por `outputIndex`,
   `FROM <child> AS <alias>` y cada unión `INNER|LEFT|RIGHT|FULL JOIN <child> AS <alias> ON
   <left> = <right>`; `OUTER` se omite.
6. Un predicado se escribe como `(<left> <op> <right>)` unido por `AND` en orden almacenado;
   un valor almacenado que parece numérico va sin comillas y cualquier otro valor va entre
   comillas simples con comillas dobladas. El `emit` actual luego falla su propia comprobación
   de análisis para cualquier documento con un predicado (§6.4).
7. Un único orden se escribe `ORDER BY <alias>.<key> ASC|DESC`; no se escribe orden cuando no
   hay ninguno almacenado.
8. `emit` ignora secciones de diseño, elementos, grupos, extremos de origen, credenciales,
   `sqlSourceText` y otros metadatos: escribe solo el grafo.

`emit` falla con `E_UNREPRESENTABLE` y no escribe texto parcial cuando el documento no tiene
consulta, una hoja no tiene exactamente una tabla o tiene enlaces, una consulta de
composición no tiene entrada o salidas, o el grafo de uniones no puede reducirse a un árbol.
Falla con `E_INTERNAL` cuando el texto que produjo no se analiza; el caso conocido es el
predicado entre paréntesis anterior. Reemitir un documento sin cambios es determinista;
reaplicar un programa de hoja emitido sin cambios es un no-op.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Analiza el programa, abre `DOC` sin conexión, deriva descriptores de origen y esquemas
   capturados del documento (sin `--bindings`, credenciales ni conexión a origen) y ejecuta
   las comprobaciones del perfil de edición.
2. Rechaza `--out` igual a `--against` (uso), un `NEW` existente (`E_CONFLICT`) y un SHA-256
   `--if-match` no coincidente de los bytes de entrada (`E_CONFLICT`). La entrada nunca se
   modifica en el lugar.
3. Empareja cada consulta del programa con una consulta existente por nombre almacenado (una
   única hoja sin nombre por posición); una consulta no emparejada es `E_BINDING`.
4. Comprueba la identidad estructural antes de escribir: número de entradas, uniones, nombre
   de tabla, alias, conjunto de campos y claves de salida de una hoja deben coincidir con la
   hoja almacenada, de lo contrario `E_UNSUPPORTED`; entradas, uniones y vinculaciones de
   salida de una consulta de composición deben coincidir, de lo contrario `E_UNSUPPORTED`.
5. Borra y recrea los predicados y el único orden de cada consulta objetivo, vinculados a las
   filas `RptqQueryField` existentes. No borra ni recrea consultas, tablas, campos, enlaces,
   secciones, grupos u orígenes.
6. Escribe un documento temporal preparado junto a `NEW`, lo relee y lo publica con un
   renombrado atómico sin sobrescritura. Ante cualquier fallo `NEW` queda intacto y `DOC` sin
   cambios. El comando no actualiza; el archivo nuevo no tiene caché (un `result` posterior
   sale con 4 y `E_NO_RESULT` hasta `mad refresh`).
7. Con `--json`, el cuerpo de éxito contiene `path`, `bytes` y `queries` (el número de
   consultas del programa); no informa de un diff ni de una decisión de procedencia.

Límites actuales de apply (comportamiento verificado):

- Un alias de salida de hoja es una falta estructural: cambiar o añadir claves de salida es
  `E_UNSUPPORTED`.
- Para una consulta de composición, la comparación de salidas almacenadas incluye cada fila de
  campo hijo, incluidos los campos que no son salida. Aplicar sin cambios una composición
  emitida cuya consulta de composición omite alguna salida hija falla con `E_UNSUPPORTED`.
  Cuando todas las salidas hijas están presentes con su clave almacenada (renombrar todo el
  conjunto de salidas funciona solo si todos los campos siguen siendo salidas y las claves son
  únicas), el apply sin cambios triunfa.
- Aplicar un programa que nombra solo algunas consultas de una composición triunfa para esas
  consultas y deja las demás sin cambios.

### 6.3 Preservación

`apply` preserva, y la escritura preparada nunca actualiza parcialmente:

- cada sección, fila, elemento, tipografía, geometría y vinculación de campo del diseño de
  cada consulta (las identidades `referencesQueryField` sobreviven);
- cada `RptqQueryGroup` y sus secciones de cabecera/pie de grupo;
- cada fila `RptqDatabase` y `RptqDatabaseCredentals` de cada origen, extremos, id de
  controlador y sugerencia de usuario; las credenciales nunca se copian al programa ni al
  texto de salida;
- la fila del documento, el tamaño de papel, la plist de metadatos, la miniatura y el
  registro de capacidades requeridas;
- cada consulta no objetivo del programa, y los ids, alias de tabla, índices de caída, enlaces,
  filas de campo, claves de salida y orden de salida de cada consulta;
- el `sqlSourceText` de cada consulta; a diferencia de la política propuesta anteriormente,
  `apply` no lo borra ni lo marca como obsoleto y no informa de un cambio de procedencia.

La identidad de campo es `(consulta, tabla de consulta, campo de esquema)`. Como `apply`
rechaza cambios estructurales en tablas, campos, enlaces y vinculaciones de salida, no puede
dejar huérfana una referencia de campo de un elemento de diseño ni un campo de grupo mediante
una edición de programa; los predicados y órdenes no son referenciados por el diseño. Un
elemento de diseño que muestra un campo sobrevive con el mismo id y vinculación tras una
edición de predicado u orden aplicada. Un `apply` no-op de un documento de hoja representable
preserva los ids de elementos de diseño, y `diff --scope all --exit-code` informa `identical`.

### 6.4 Rechazos y formas no representables

| Condición | Código | Superficie y comportamiento |
| --- | --- | --- |
| La hoja lee no exactamente una tabla, o tiene una unión | `E_UNREPRESENTABLE` | Validación de `save`/`apply`; `check --for-save` con `--snapshot`; `emit` también rechaza |
| La hoja omite un campo capturado o repite uno | `E_UNREPRESENTABLE` | Campos faltantes listados en orden; no se escribe salida |
| La consulta tiene una salida agregada | `E_UNREPRESENTABLE` | Usar elementos de agregado del diseño |
| La consulta tiene `GROUP BY` | `E_UNREPRESENTABLE` | Usar bandas de grupo del diseño |
| La consulta tiene más de un orden | `E_UNREPRESENTABLE` | La consulta almacenada tiene un orden; no se escribe salida |
| Clave de salida duplicada | `E_SYNTAX` | Diagnóstico del perfil de edición; salida 6 |
| `SELECT *` | `E_UNSUPPORTED` | Rechazo del analizador; salida 6 |
| Literal de cadena con `\` | `E_UNREPRESENTABLE` | El valor de predicado portátil no puede almacenarlo con seguridad |
| Alias de entrada de composición repetido | `E_UNREPRESENTABLE` | Una fila de tabla de entrada por alias |
| Uniones de composición != entradas - 1 | `E_UNREPRESENTABLE` | Una igualdad por entrada unida |
| Raíz hoja con varias consultas; una consulta de composición | `E_UNREPRESENTABLE` | Regla de forma de raíz (§5.6) |
| Origen, tabla, campo, consulta, entrada, predicado o campo de orden desconocido | `E_BINDING` | Validación de edición; el comprobador independiente usa `E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| Símbolo de consulta duplicado o ciclo del grafo | `E_SYNTAX` | Perfil de edición; independiente usa `E_DUPLICATE`/`E_CYCLE` |
| Cambio estructural de apply | `E_UNSUPPORTED` | Entradas, uniones, tabla, alias, campos, vinculaciones de salida; sin salida |
| Consulta de apply no emparejada | `E_BINDING` | Sin creación ni eliminación de consultas |
| Documento de emit sin consulta, hoja multi-tabla, sin entrada/salida o árbol no unible | `E_UNREPRESENTABLE` | Sin texto parcial |
| Fallo de autoparse de emit por predicado entre paréntesis | `E_INTERNAL` | Salida 9; sin texto parcial |
| Instantánea ausente, incompleta o discrepancia de extremo | `E_SNAPSHOT` | Validación de instantánea de `save`/`check --for-save` |
| Nombre lógico de instantánea no declarado | `E_BINDING` | Validación de instantánea |
| Destino existente o `--if-match` obsoleto | `E_CONFLICT` | Salida 7; entrada y destino intactos |

Otras limitaciones actuales de implementación:

- Un alias `AS` de salida de hoja lo aceptan `check --for-save` con `--snapshot` y `save`
  (esa comprobación con instantánea informa `saveable: true`), pero `save` no lo almacena,
  emite ni preserva: la hoja almacenada usa nombres de campo del esquema. `apply` ve entonces
  un conjunto diferente de claves de salida y lo rechaza con `E_UNSUPPORTED`.
- Un documento con un tipo de enlace almacenado `EQUI`, `NATURAL` o `CROSS` queda fuera del
  perfil previsto; el `emit` actual emite silenciosamente `INNER JOIN` para él.
- El orden de consulta almacenado se preserva y se emite; el orden visible de filas de la ruta
  de actualización del documento no está garantizado por esta especificación.
- El texto nativo de entrada SQL (`sqlSourceText`) y el estado de diseño no son no
  representables: `emit` lee el grafo de consulta compilado e ignora el diseño; `apply`
  preserva ambos. La proyección de hoja dependiente del informe no se expresa en el programa.

### 6.5 Ejemplos trabajados de save -> emit -> apply y rechazo

Cree un fixture SQLite sin conexión y el programa correspondiente:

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

Capture el esquema y ejecute el flujo completo save -> emit -> apply:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Comportamiento esperado: `sources capture` sale con 0 y `complete: true`; `check --for-save`
(con el `--snapshot` mostrado) sale con 0, `saveable: true` y `saveDiagnostics` vacío; `save`
sale con 0, `layout: true`, `liveValidation: "pending"` y `outputs: ["amount", "id", "region"]` (nombres de campo de
esquema ordenados; los campos de datos del diseño generado permanecen en orden de programa
`id`, `region`, `amount`); `emitted.madql` contiene:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Aplicar ese texto sin cambios sale con 0; `diff sales.mad applied.mad --scope all --exit-code`
imprime `identical`, los ids de sección y elemento de diseño no cambian, y
`mad result applied.mad` sale con 4 y `E_NO_RESULT` hasta una actualización.

Ahora aplique una edición de predicado. Un programa cambiado (mismos campos) es:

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

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` sale con 0;
los ids de diseño se preservan; `mad refresh filtered.mad --json` publica dos filas, y
`mad result filtered.mad --json` devuelve columnas `"sales0"."amount"`, `"sales0"."id"`,
`"sales0"."region"` con filas `["40.00", 1, "North"]` y `["20.00", 3, "North"]`.
`mad madql emit filtered.mad --out filtered.madql` se rechaza actualmente: salida 9 con
`E_INTERNAL`, mensaje `The emitted program does not parse: Expected a name.`, y ningún
archivo de salida (la limitación de paréntesis de predicado de §6.1).

Un programa no representable verificado (falta el campo capturado `region`) es:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

Para este programa en un archivo `bad.madql`, `check --for-save --bindings sources.json --snapshot
sales.schema.json` y `madql save` salen ambos con 6, con `saveable: false` en `check`,
`code: "E_UNREPRESENTABLE"`, mensaje `The query 'sales' does not select every field of
'sales'; missing: region. A stored leaf projects all fields, so a layout element can bind to
any of them.`, y `saveDiagnostics` con `query: "sales"`, `field: "region"` y bytes de span
29-34; `bad.mad` no se crea. `check --for-save --bindings sources.json --live` no evalúa los diagnósticos del perfil
de guardado y sale con 0, `saveable: true` y `saveDiagnostics` vacío.

Un rechazo de edición estructural verificado usa una clave de salida cambiada:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json` sale con 6,
`E_UNSUPPORTED`, mensaje `Apply cannot change the leaf 'main' fields or output keys; save a
new report instead.`, y no escribe `changed.mad`. Un cambio de tabla o alias de hoja, de
entrada/unión/vinculación de salida de una composición y de tipo de unión en una composición
fallan todos de la misma manera `E_UNSUPPORTED`; un `--if-match` no coincidente sale con 7 y
`E_CONFLICT` y no escribe salida.

Editar no es reconstruir. `save` crea un documento nuevo a partir de un programa validado,
vinculaciones y esquema capturado, con ids asignados por el almacén y un diseño de tabla
generado. `apply` edita los predicados y el orden de un documento existente sin cambiar sus
identidades de consulta, diseño, grupos, orígenes o metadatos. Cambiar un extremo o
credencial de origen es una operación de CLI/ejecución, no una edición de MADQL; reconstruir
el diseño de un documento existente o alterar su esquema no es una operación de programa.

---

## 7. Corpus de aceptación

Las filas `Checked-in test` las ejercitan las pruebas registradas nombradas. Las filas
`Built mad binary` se verificaron manualmente contra el binario `mad` construido en el maestro
actual y todavía no tienen aserciones de proceso registradas dedicadas. Las filas
`Future design` son objetivos de diseño, no carencias actuales.

| Caso | Cobertura | Base |
| --- | --- | --- |
| Programa demostrativo de dos orígenes, columnas y filas exactas, envoltura JSON | `CLI/Tests/run-cli-tests.sh` (comprobaciones de subcadenas) y binario `mad` construido (envoltura completa) | Prueba registrada + verificación manual |
| Diagnósticos de analizador/comprobador: `E_VERSION`, `E_UNSUPPORTED` para `SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, agrupación `E_SYNTAX`, spans UTF-8 | `MAD/MADTests/MADQLTests.m` | Prueba registrada |
| `SUM`/`AVG`/`MIN`/`MAX` decimales exactos, escala declarada, `E_UNREPRESENTABLE` de 38 dígitos/desbordamiento/no finito/no entero, agregados NULL | `MAD/MADTests/MADQLTests.m` | Prueba registrada |
| Comparación local `E_TYPE`, advertencia de unicidad de unión, advertencia de orígenes independientes, techo de filas `E_LIMIT`, paginación | `MAD/MADTests/MADQLTests.m` (techo de filas, paginación, advertencias no vacías) y binario `mad` construido (`E_TYPE`, texto de advertencia) | Prueba registrada + verificación manual |
| Vinculación ausente `E_SOURCE`, sintaxis mala `E_SYNTAX`, offset sin `ORDER BY` raíz `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Prueba registrada |
| Parámetros tipados en tiempo de ejecución (INTEGER, DECIMAL, TEXT, BOOLEAN, DATE/TIME/TIMESTAMP/TIMESTAMPTZ, NULL), validación previa a la conexión, enlace local/fuente, redacción de la traza | `CLI/Tests/run-madql-select-tests.sh` y `MAD/MADTests/MADQLTests.m` | Prueba registrada |
| Proyección parcial de hoja rechazada por `save`/`check --for-save --snapshot` con `E_UNREPRESENTABLE` y sin archivo | `CLI/Tests/run-authoring-tests.sh` (`save`) y binario `mad` construido (`check --for-save --snapshot`) | Prueba registrada + verificación manual |
| Los diagnósticos del perfil de guardado de `check --for-save` requieren `--snapshot`; `--live` no evalúa representabilidad (programa parcial informa `saveable: true`, `saveDiagnostics` vacío) | binario `mad` construido | Verificación manual (sin prueba registrada dedicada) |
| Columnas activas compiladas de `mad describe --query N` de una vez vs. columnas por tabla con alias almacenado de `serve` `describe` | binario `mad` construido | Verificación manual (sin prueba registrada dedicada) |
| Save, emit, run y apply sin cambios preservan ids de diseño; `diff` informa idéntico | `CLI/Tests/run-authoring-tests.sh` | Prueba registrada |
| `--if-match` obsoleto y destino existente son `E_CONFLICT` sin salida | `CLI/Tests/run-authoring-tests.sh` (apply obsoleto, destino save existente) y binario `mad` construido (destino apply existente) | Prueba registrada + verificación manual |
| Emit de composición (de `compose build`) y cambio estructural de tipo de unión rechazado con `E_UNSUPPORTED` y sin salida | `CLI/Tests/run-authoring-tests.sh` | Prueba registrada |
| Agregado, `GROUP BY`, varios órdenes, hoja multi-tabla rechazados con `E_UNREPRESENTABLE` | binario `mad` construido | Verificación manual |
| Predicado editado por `apply`, actualización filtra filas, ids de diseño preservados | binario `mad` construido | Verificación manual |
| Emit de documento con predicado falla `E_INTERNAL`; alias de salida de hoja no preservado; reaplicar una composición emitida cuya consulta de composición proyecta solo un subconjunto de salidas hijas falla `E_UNSUPPORTED` | binario `mad` construido | Verificación manual (limitación actual) |
| Alias de hoja, alias de entrada libre, preservación de identidad de diseño/campo, preservación de extremo de origen | binario `mad` construido | Verificación manual |
| Creación/eliminación de consulta mediante el perfil de edición | Diseño futuro | §8 decisión 2 |
| Lista explícita de salida de hoja almacenada y opt-in de modo de proyección | Diseño futuro | §8 decisiones 1 y 12 |
| Asignación de `GROUP BY`/`ORDER BY` a grupos y secciones de diseño | Diseño futuro | §8 decisión 3 |
| Parámetros, literales tipados, `NULL`/`IS NULL`, controles de colación | Diseño futuro | §8 decisión 6 |
| Intercambio de diseño alrededor de MADQL; gramática unificada final | Diseño futuro | §8 decisiones 8 y dirección del lenguaje |

El corpus de edición se ejecuta en la misma revisión del motor en Linux, Windows y macOS
nativo donde se construye el motor. Una compilación que solo analiza no es conforme: debe
guardar, emitir, aplicar, reabrir y preservar el diseño como exige §6.3.

---

## 8. Dirección futura de MADQL y decisiones abiertas

Esta sección es dirección de diseño futuro, no una descripción de carencias actuales. La
sintaxis experimental de MADQL 1 descrita en este archivo no es un compromiso de
compatibilidad: el lenguaje futuro se llamará MADQL y no se requiere que acepte el texto de
consulta experimental. El código implementado sigue siendo la referencia del comportamiento
actual y las garantías de preservación hasta que llegue la nueva definición.

| # | Decisión | Estado experimental actual | Dirección futura |
| --- | --- | --- | --- |
| 1 | Proyección de hoja | Independiente salidas ordenadas explícitas; hoja de edición lista cada campo de esquema | Definir una representación almacenada de proyección de hoja, claves únicas y orden estable |
| 2 | Creación e ids | `madql save` crea un documento nuevo con ids asignados por almacén; `apply` no puede crear/eliminar consultas | Decidir si un programa futuro crea consultas o sigue siendo edición de documentos existentes |
| 3 | Agrupación y grupos de presentación | Independiente `GROUP BY`/`ORDER BY` y agregados; edición los rechaza y preserva grupos de diseño | Asignar agrupación a grupos/secciones de diseño solo después de que crear/eliminar secciones sea seguro |
| 4 | Tipos de unión | El programa admite `INNER`, `LEFT`, `RIGHT`, `FULL`; otros tipos almacenados se convierten en `INNER` al emitir | Decidir si `EQUI`/`NATURAL`/`CROSS` almacenados se rechazan o se representan explícitamente |
| 5 | Procedencia de entrada SQL | `apply` preserva `sqlSourceText` intacto y no informa nada | Elegir borrar al cambiar, marcar obsoleto o rechazar, e informarlo en el resultado |
| 6 | Tipado de literales, NULL y colación | El almacén conserva valores de predicado como cadenas; sin `NULL`/`IS NULL` ni anulación de colación | Fijar literales tipados, NULL y reglas de coerción por controlador antes de afirmar paridad |
| 7 | Cualificación de esquema y catálogo | El esquema capturado guarda nombres de tabla/campo; los nombres con puntos son nombres capturados | Definir ortografía de nombres calificados en vez de inventar una segunda gramática |
| 8 | Intercambio de diseño | El diseño no está en MADQL; existen comandos de diseño separados | Mantener separadas las especificaciones de consulta y diseño y proteger cada ida y vuelta |
| 9 | Igualdad entre controladores | Las comparaciones de composición usan SQLite local; las comparaciones infieles fallan `E_TYPE` | Mantener el fallo explícito; no convertir silenciosamente |
| 10 | Nombres de lenguaje y documento | La versión de programa `MADQL 1` es independiente de las versiones de motor y formato | Versionar los contratos legibles por máquina y rechazar versiones desconocidas con `E_VERSION` |
| 11 | Superficie de esquema público | Independiente expone salidas; los documentos exponen columnas activo-más-requerido | Definir un esquema público estable y cómo lo informan `describe`/`node-result`/export |
| 12 | Opt-in de modo de proyección | Las hojas de edición siempre usan consultas de todos los campos guiadas por diseño | Decidir bandera por consulta o declaración explícita con opt-in deliberado y migración |
| 13 | Vinculación de origen y autorización | Archivo de vinculaciones o `--against` más modos de credenciales separados; los secretos quedan fuera | Mantener vinculación y autorización fuera del texto del programa en cada interfaz |
| 14 | Ejecución sin documento | El ejecutor materializa consultas intermedias en SQLite aislado y devuelve resultado tipado | Considerar streaming sin cambiar semántica de resultado ni comportamiento de caché |
| 15 | Guardar como `.mad` | `madql save` crea un documento con diseño de tabla generado; requiere vinculaciones y esquema | Definir un guardado sin diseño o con diseño suministrado en el lenguaje futuro |

---

## 9. Resumen de traspaso

- **¿Qué datos expone esta consulta?** En el perfil independiente, las salidas ordenadas
  explícitas del programa; el llamador recibe columnas tipadas, filas y un recuento de filas
  sin documento ni diseño. En el perfil de edición, las columnas de ejecución de una hoja son
  sus campos activos más requeridos del documento; `node-result` o un export de nodo es la
  lectura autoritativa, no `describe` ni el texto del programa. Las consultas de composición
  exponen sus claves de salida ordenadas.
- **¿Qué sobrevive a una edición y reaplicación?** `emit` lee un documento sin cambiarlo.
  `apply` escribe un documento nuevo preservando ids de consulta, consultas intactas, tablas,
  alias, identidades de campo, enlaces, claves y orden de salida, elementos y vinculaciones de
  diseño, grupos y secciones de grupo, filas de origen, extremos, credenciales, papel,
  miniatura, metadatos y `sqlSourceText`. Reemplaza predicados y un orden en las consultas
  objetivo; los cambios estructurales son `E_UNSUPPORTED`; una edición rechazada no escribe
  nada y deja entrada y destino intactos; el documento nuevo no tiene caché hasta actualizar.
- **¿Qué se necesita antes de crear desde un directorio vacío?** `madql save` ya crea un
  informe a partir de un programa cuando se suministran vinculaciones de origen y un esquema
  capturado, y genera un diseño de tabla editable. La autoría de diseño son los comandos de
  diseño separados; el intercambio de diseño, los informes sin diseño, los parámetros y una
  gramática final de MADQL siguen siendo diseño futuro (§8).

---

## 10. Referencias

- [`docs/developers/cli.md`](cli.html) — comandos, opciones, ejemplos y límites actuales del
  perfil de edición de la CLI.
- [`docs/developers/cli-spec.md`](cli-spec.html) — contratos de comando, proceso, salida,
  credenciales, diseño y plataforma.
- [`docs/developers/sql-entry.md`](sql-entry.html) — el analizador/compilador independiente
  de entrada SQL que el perfil de edición de MADQL no usa para reemplazar.
- [`docs/developers/data-object.md`](data-object.html) — contrato de definición, esquema y
  conjunto de resultados; hechos de campos activos y consulta única.
- [Composition Reports](../composition.html) — cada nodo es un informe; la raíz es el nodo
  predeterminado.
- [`docs/developers/data-sources.md`](data-sources.html) — identidad de origen, normalización
  de extremos y vinculación de credenciales.
- `MAD/Source/rptq/store/MADStoreSchema.m` — entidades del grafo de consulta; el perfil de
  edición preserva estas filas.
- `MAD/Source/MADQueryFull.m` — compiladores de consultas de hoja y composición;
  `MAD/Source/MADQueryActiveQueryFields.m` — la regla de campos activos;
  `MAD/Source/MADOperationRefresh.m` — campos requeridos que un padre impone a una hoja.
- `CLI/Source/Authoring/MADCLIEditingProfile.h` y `.m` — diagnósticos del perfil de edición,
  conversión de save, emit canónico y preservación de apply.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` y
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`, `madql save|emit|apply`
  y registro de comandos independientes.
- `MAD/Source/MADQL/` — analizador de programa, comprobador, ejecutor y modelo de resultado;
  `MAD/MADTests/MADQLTests.m` — pruebas de gramática, comprobador y ejecutor.
- `CLI/Tests/run-cli-tests.sh` y `CLI/Tests/run-authoring-tests.sh` — pruebas de proceso para
  MADQL independiente y la superficie de autoría/edición.
