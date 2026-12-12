---
layout: default
title: "MADQL (subconjunto implementado de la Etapa 1)"
description: "El texto de consulta independiente distribuido, su gramática, su semántica y el perfil propuesto de edición de documentos existentes."
lang: es-419
---

# MADQL (subconjunto implementado de la Etapa 1)

**Subconjunto implementado de la Etapa 1, más un perfil de edición propuesto.** Un binario `mad`
distribuido analiza y ejecuta el lenguaje independiente de §0.1 y §0.1.1 contra
orígenes vinculados por el llamador. El perfil de documentos existentes de §1.1 y §2-§6 -- `madql
emit`, `madql apply` y guardar un programa en un `.mad` -- sigue propuesto y
ninguna etapa lo implementa. `MUST` y `MUST NOT` son requisitos para un host
que reclama el núcleo implementado; `SHOULD` marca una recomendación cuya infracción
debe documentar la implementación. El registro de implementación de la Etapa 1 vive en el
árbol de diseño interno; el complemento [`cli-spec.md`](cli-spec.html) es responsable de los
comandos, el contrato del proceso, las credenciales, las envolturas de salida y los adaptadores
de plataforma; este archivo es responsable del programa, su gramática, su semántica estática, su
texto canónico y su asignación al grafo de consulta del documento. Los ejemplos de aceptación
del perfil de edición son especificaciones para trabajo futuro; los ejemplos
de §0.1 los ejecutan las pruebas de proceso de la Etapa 1.

---

## 0. El contrato independiente implementado

MADQL es un lenguaje de consultas relacional independiente sobre orígenes de datos con nombre y configurados. Dadas
las vinculaciones de origen y la autorización, un autor puede referenciar relaciones accesibles, definir nuevas
uniones y consultas intermedias, y ejecutar el programa para obtener un resultado tabular. Un documento `.mad`,
un grafo de informe preexistente y un diseño de informe son todos opcionales: ninguno se requiere
para escribir o ejecutar un programa MADQL.

El programa nombra sus orígenes; el llamador vincula cada nombre a un origen de datos configurado y
aporta la autorización. Las credenciales nunca aparecen en el programa. Las salidas explícitas del
programa, no un diseño de informe, determinan las columnas del resultado. Un `.mad` puede aportar
opcionalmente vinculaciones de origen mediante `mad run --against DOC`; no se requiere para ejecutar.

### 0.1 Ejemplo trabajado: dos sistemas de bases de datos, sin informe (implementado)

El siguiente programa es el que escribe `mad demo`, y las pruebas de proceso de la Etapa 1 lo ejecutan.
`billing` y `ledger` son archivos SQLite aquí, así que el ejemplo se ejecuta sin conexión; el mismo
programa se vincula a MySQL, PostgreSQL o SQL Server cambiando `sources.json`:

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

Cada hoja tiene una lista de salida explícita; la consulta componedora lee las claves de salida de las hojas.
El llamador vincula los nombres:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

y ejecuta:

```sh
mad run balance.madql --bindings sources.json --format json
```

Con las filas de Invoice `(1, 40)`, `(2, 60)` y las filas de Payment `(1, 10)`, `(1, 15)`, las columnas
ordenadas son `invoice_id`, `total`, `amount` y las filas son `(1, "40.00", "10.00")`,
`(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"command":"run","commandContractVersion":1,
 "columns":[{"key":"invoice_id","type":"Integer"},
            {"key":"total","type":"String"},
            {"key":"amount","type":"String"}],
 "rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],
 "rowCount":3}
```

La CLI es responsable del sobre de resultado y del contrato de comandos ([`cli-spec.md`](cli-spec.html)).
Lo que fija el lenguaje es el contrato: los nombres de origen se vinculan fuera del texto,
las credenciales están fuera del texto, y las salidas del programa determinan las columnas.

### 0.1.1 La gramática implementada

El analizador de la Etapa 1 acepta esta gramática; una construcción fuera de ella es un diagnóstico, no una
aproximación silenciosa.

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

Reglas:

- UTF-8, sin BOM. Espacio, tabulador, CR, LF y un comentario de línea desde `--` hasta el final de la línea
  separan tokens.
- Las palabras clave son ASCII, no distinguen mayúsculas y están reservadas: `MADQL`, `SOURCE`, `QUERY`, `ON`,
  `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`, `WHERE`,
  `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`,
  `AVG`. Una palabra reservada usada como nombre se escribe entre comillas dobles.
- `bare` coincide con `[A-Za-z_][A-Za-z_0-9]*`. Un nombre entre comillas dobles duplica una comilla
  incrustada y denota la secuencia escalar decodificada exacta; la comparación distingue mayúsculas.
- Una `string` se escribe entre comillas simples y duplica una comilla incrustada. Un `number` es un
  `-` opcional y dígitos ASCII, sin exponente.
- Una consulta con `ON` es una hoja: sus entradas son tablas físicas de ese origen, y
  `field` nombra un alias de tabla y un campo de esquema. Una consulta sin `ON` es componedora:
  sus entradas son símbolos de consulta, y `field` nombra una clave de salida hija.
- La clave de una salida es el nombre explícito de `AS` o, cuando se omite `AS`, el nombre
  del campo. Una salida es un campo o uno de los cinco agregados; una expresión arbitraria
  no es una salida.
- Una hoja puede unir varias tablas de su origen; una consulta componedora une salidas hijas
  materializadas. Cada unión tiene exactamente una igualdad, evaluada de izquierda a derecha.
- Los predicados se combinan con AND y comparan un campo con un campo, una cadena o un número.
- Una consulta que mezcla salidas de agregado y no de agregado debe agrupar cada salida no de agregado;
  `GROUP BY` sin un agregado es un error. `ORDER BY` nombra un campo en
  alcance; en una consulta de agregado debe estar agrupado o ser una salida.
- `ROOT` nombra la consulta devuelta. Se comprueba cada consulta declarada, incluidos los nodos
  fuera del cierre de la raíz.
- `SELECT *`, las expresiones arbitrarias, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`,
  `LIMIT`, los parámetros y las subconsultas no están en la gramática.

`COUNT(*)` cuenta filas. `SUM` y `AVG` devuelven decimales exactos, `MIN` y `MAX` conservan
el tipo del operando, y `COUNT` devuelve un entero. La agregación y la agrupación se evalúan
localmente con aritmética decimal exacta después de materializar las entradas.

**Semántica de comparación local.** Una unión o un predicado componedor compara valores SQLite
materializados. La igualdad de texto es igualdad exacta de puntos de código Unicode (SQLite `BINARY`), independiente
de las colaciones del origen. Ambos operandos deben ser entero/booleano o ambos deben ser
texto/fecha/hora/marca de tiempo; un operando decimal exacto o de punto flotante es `E_TYPE` porque
SQLite no puede compararlo sin pérdida, y los tipos incompatibles también son `E_TYPE`. Una unión
o predicado de hoja sigue la comparación de su controlador de origen.

Los diagnósticos del lenguaje usan `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED` y `E_LIMIT`; los fallos de entrada y salida usan
`E_INPUT` y `E_OUTPUT`. Un diagnóstico de sintaxis o semántica lleva un span UTF-8 de base cero
y fin exclusivo cuando se conoce.

### 0.2 La proyección independiente del diseño está implementada para programas independientes

El perfil independiente implementa la proyección independiente del diseño: la lista de salida explícita de una consulta,
no un diseño de informe, determina lo que expone. Una hoja expone exactamente sus campos listados,
bajo sus claves de salida, en orden; una consulta componedora expone sus salidas ordenadas.
Los campos necesarios solo para uniones, filtros o agrupación se leen internamente pero no forman parte del
resultado público. `SELECT *` no se acepta.

El perfil de edición de documentos existentes (§1.1, §2-§6) aún deriva los campos de una hoja del
diseño del documento, y su representación de proyección -- si las salidas explícitas reutilizan
`outputKey`/`outputIndex`, una nueva entidad de proyección o un modo por consulta -- sigue siendo una decisión
de diseño. §2.2.5 da los diseños y §8 las opciones abiertas.

### 0.3 Intención de diseño e historia

La primera propuesta, antes de la revisión del motor, comenzaba con un modelo relacional limpio:
cada consulta —hoja o componedora— tenía un esquema de salida nombrado y ordenado; una hoja era un `SELECT`
con proyecciones y alias explícitos; una consulta componedora leía las salidas de otros nodos.
El motor distribuido no almacena eso para una hoja. La reescritura conservó la intención de edición del grafo y
de preservación, y trasladó la proyección de hoja al perfil objetivo. La Etapa 1 implementa
ese objetivo para programas independientes: una consulta sobre orígenes configurados, con
proyección independiente del diseño.

| Capacidad | Estado | Por qué |
| --- | --- | --- |
| Proyección y alias de hoja explícitos | **Implementado** para programas independientes; el perfil de edición sigue abierto | El esquema de resultado viene del programa, no de un diseño |
| Esquema de salida ordenado en cada consulta | **Implementado** para hojas independientes y consultas componedoras | La lista de salida es el esquema de resultado |
| Vinculación de origen independiente | **Implementado** (`--bindings`/`--against`) | Un programa nombra orígenes; el llamador los vincula a orígenes configurados |
| Predicados | **Implementado** (comparaciones AND planas) | El modelo de predicados admite comparaciones AND planas |
| Grupos y ordenación | **Implementado** en programas independientes; el perfil de edición preserva los grupos | Los grupos también poseen secciones del informe; el acoplamiento con el diseño sigue para las ediciones |
| Creación y asignación de ids | El texto independiente nombra consultas; guardar en un `.mad` se aplaza | El perfil de edición requiere ids del almacén; el objetivo no |
| Texto nativo de entrada SQL | No es una entrada semántica; se preserva la procedencia | El grafo compilado es la consulta; `sqlSourceText` es procedencia |
| Nodos fuera del cierre de la raíz | **Implementado** en programas independientes | Cada nodo de una composición es un informe |
| Intercambio de diseño | Separado (especificación de la CLI §7) | El diseño no es texto de consulta |

La meta a largo plazo no cambia: definir una consulta de múltiples orígenes que pueda entenderse y usarse
sin un diseño de informe. La Etapa 1 la entrega para el perfil independiente; §1.1 y la decisión 1
llevan las opciones restantes del perfil de edición.

---

## 1. Qué es MADQL y qué no es

MADQL tiene dos perfiles operativos. El **perfil independiente** (§0) está implementado: un programa
define sus propias consultas, el llamador vincula los nombres de origen a orígenes de datos configurados, y
las salidas explícitas determinan el resultado; no se requiere ningún `.mad`, grafo de informe ni diseño. El
**perfil de edición de documentos existentes** (§1.1, §2–§6) está propuesto: un programa sería una proyección textual
del grafo de consulta que un `.mad` ya almacena, editaría ese grafo,
conservaría la pertenencia de consultas y la raíz del documento, resolvería identificadores del almacén y preservaría el
diseño y el estado circundante. Ningún comando de la Etapa 1 implementa `emit`, `apply` ni `save`.

| Asunto | Responsable |
| --- | --- |
| Gramática objetivo, referencias de origen, proyección, semántica estática, texto canónico, forma del resultado | este archivo |
| Ejecución independiente, vinculaciones de origen, autorización, credenciales, envolturas de salida, comandos `emit`/`apply` | [`cli-spec.md`](cli-spec.html) |
| Asignación al grafo de consulta y reglas de preservación para el perfil de documentos existentes | este archivo |
| Traducir un `SELECT` pegado en una consulta | [`docs/developers/sql-entry.md`](sql-entry.html) |
| Formato del documento y del almacén, identidad de fila de consulta, filas de diseño | [la especificación del formato `.mad`](../README.html) y `MAD/Source/rptq/store/MADStoreSchema.m` |

Tres reglas rigen en ambos perfiles:

1. **Ningún secreto ni extremo está en el programa.** En el objetivo, el llamador vincula un nombre de origen
   lógico a un origen configurado y aporta la autorización. En el perfil de edición, una
   declaración de origen se vincula a una fila `RptqDatabase` existente por su identificador del almacén. El
   programa nunca lleva host, puerto, base de datos, nombre de usuario, contraseña ni cadena de conexión.
2. **Ningún diseño está en el programa.** El objetivo no tiene ninguno. El perfil de edición preserva el
   diseño del documento y no lo expresa; el intercambio de diseño es la §7 de la especificación de la CLI.
3. **Las salidas son asunto del programa.** El perfil independiente requiere salidas explícitas,
   y ellas determinan las columnas. El perfil de edición propuesto derivaría los campos de una hoja
   del diseño, los enlaces, los grupos y los consumidores del documento; una implementación futura
   debe preservar ese comportamiento.

El perfil de edición además fija la pertenencia de consultas y la identidad de raíz, usa identificadores
del almacén y preserva diseños, grupos, orígenes y metadatos. Esas reglas se aplican a ese
perfil solamente; no restringen el objetivo.

### 1.1 Dos perfiles

| Capacidad | Perfil independiente (implementado) | Perfil de edición (propuesto) |
| --- | --- | --- |
| Documento base | Opcional; no se requiere ninguno | Obligatorio; la pertenencia de consultas y la raíz son las de la base |
| Vinculación de origen | El llamador vincula nombres lógicos a orígenes configurados | `SOURCE ... ID` vincula filas `RptqDatabase` existentes |
| Autorización | El llamador aporta credenciales fuera del texto | El llamador aporta credenciales al actualizar; ningún secreto en el documento |
| Identificadores del almacén | Ninguno en el programa | Los ids de consulta, origen y campo del almacén son la identidad |
| Proyección de hoja | Salidas explícitas y ordenadas (**implementado**) | Campos activos guiados por el diseño; se escribe `SELECT *` |
| Salidas componedoras | Salidas explícitas y ordenadas | `field AS key` explícito |
| Grupos y agregación | `GROUP BY` y agregados (**implementado**) | Preservados, no expresados |
| Diseño | No se requiere ninguno | Preservado; no expresado |
| Esquema de resultado | Definido por el programa | Depende del diseño, los enlaces, los grupos y los consumidores |
| Esquema público | Solo las salidas; los campos privados no son direccionables | Todo el resultado activo-más-requerido |
| Claves de unión | Las salidas, o una clave oculta declarada (diseño abierto) | Cualquier campo de esquema que requiera un padre |
| Persistencia | Texto; guardar en un `.mad` es una capacidad futura | Edita el `.mad` existente |

El perfil independiente está implementado en la Etapa 1. El perfil de edición, incluida su
representación de proyección y su ruta de migración, sigue propuesto (§0.2, §8).

El compilador de entrada SQL existente se reutiliza para el cuerpo `SELECT` en el perfil de edición, pero
no para su política de reemplazo de la consulta. La entrada SQL elimina y recrea la consulta y puede dejar
huérfanas referencias de diseño; el perfil de edición debe preservar la identidad de campo y rechazar una
edición que dejaría huérfana una referencia de diseño, grupo o padre (véase §6.3). El compilador del objetivo
puede compartir el analizador del cuerpo, pero su semántica de salida y de vinculación de origen es propia.

---

## 2. Qué puede representar el perfil de documentos existentes

Esta sección registra el almacén y el compilador distribuidos que el perfil de edición propuesto debe
preservar. El perfil independiente implementado reutiliza las mismas primitivas del motor pero no
usa este modelo de documento. Nada en esta sección restringe el lenguaje independiente.

### 2.1 El grafo de consulta

Un documento almacena un grafo de filas `RptqQuery`. Cada consulta posee:

- cero o más filas `RptqQueryTable`, cada una con un alias calculado y ya sea una
  `RptqDatabaseSchemaTable` (una tabla física en el `inDatabase` de esa consulta) o una
  `upstreamQuery` (otro nodo del informe);
- un `RptqQueryField` por cada campo de esquema de cada tabla incluida;
- cero o más `RptqQueryLinks` (una condición de unión cada uno: un campo izquierdo, un campo derecho y un
  `MADLinkType`);
- cero o más filas `RptqQueryPredicate` (un lado izquierdo, un operador de comparación y un lado
  derecho que es un campo o una cadena de valor almacenada; los predicados se combinan con AND de forma plana);
- cero o más filas `RptqQueryGroup` (un campo, una dirección de ordenación, un peso y las secciones
  de encabezado/pie de grupo del informe);
- un `sqlSourceText` (procedencia del último texto de entrada SQL aplicado), `override` y
  `overrideText` (hoy solo los lee una descripción de depuración) y una ranura `cachedText`.

Las entidades y columnas se declaran en
[`MADStoreSchema.m:494-586`](https://github.com/mthomason/MAD/blob/master/MAD/Source/rptq/store/MADStoreSchema.m). Los tipos de unión
son [`MADQueryLinkType.h:12-20`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryLinkType.h); los operadores de predicado
son [`MADPredicateOperator.h:12-19`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADPredicateOperator.h).

Una **consulta de origen** (una hoja) tiene un `inDatabase` y tablas físicas. Una **consulta componedora**
tiene tablas de consulta cuyo `upstreamQuery` apunta a otra consulta. Una consulta con ambos está
fuera del perfil; también lo está una consulta sin ninguno de los dos (una consulta vacía), excepto una raíz recién creada
antes de su primera entrada, que MADQL nunca ve.

### 2.2 La salida de la consulta no es una lista SELECT almacenada

Este es el hecho decisivo, y el borrador original asumió lo contrario.

- **Una consulta hoja no tiene proyección.** El `SELECT` generado es el conjunto de campos a los que hacen referencia
  los elementos de datos, elementos de agregado, elementos de código de barras, enlaces y grupos del informe
  — `MADQueryActiveQueryFields` — más los campos que requiere un consumidor descendente
  ([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
  La forma de todos los campos es una vista previa del diseñador; la actualización usa el conjunto activo. Los nombres
  de columna son los alias generados `"<queryAlias>"."<schemaField>"` —el alias SQL, por ejemplo
  `Invoice0.InvoiceId`— ordenados por ese alias
  ([`MADQuerySelectExpressionActiveFields.m:32-56`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQuerySelectExpressionActiveFields.m)).
  Las columnas `outputKey`/`outputIndex` existen en cada fila de campo, pero el compilador de hojas
  las ignora; no hay una proyección de hoja que respete.
- **Una consulta componedora sí tiene una lista de salida.** Su `SELECT` es
  `orderedOutputFieldsWithError:`: los campos con un `outputKey` no vacío, ordenados por
  `outputIndex`, cada uno emitido bajo esa clave
  ([`MADQueryFull.m:415-480`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). Este es el único lugar donde un
  programa puede nombrar columnas de salida.

Por lo tanto:

- Una consulta hoja se escribe `SELECT *`. `*` denota «la hoja no tiene una proyección que declarar»;
  **no** es una promesa de que el resultado en tiempo de ejecución tenga todos los campos de esquema. Las columnas
  en tiempo de ejecución son una función del grafo *y* del diseño.
- Un alias `AS` en una proyección de hoja es `E_UNREPRESENTABLE` en el núcleo 1. No hay dónde
  almacenarlo.
- Una consulta componedora se escribe con salidas explícitas `field AS key`; el orden es el orden de salida.
  Una clave de salida debe ser no vacía y única.

Si el producto necesita una proyección de hoja definida por texto, eso es un cambio en el compilador y en la escritura del almacén:
hacer que el compilador de hojas respete el `outputKey`/`outputIndex` existente en cada `RptqQueryField`.
El perfil independiente ya usa salidas explícitas; el perfil de edición no.

#### 2.2.1 Qué significa `SELECT *`

Bajo el perfil inicial, guiado por el diseño, `SELECT *` **no** es «todas las columnas» de SQL. Significa
«esta hoja no declara ninguna proyección; el documento decide las columnas en tiempo de ejecución». Los
elementos de datos, elementos de agregado, elementos de código de barras, enlaces, grupos y consumidores descendentes
del documento aportan los campos activos; el compilador de hoja los ordena por el alias generado. Si ninguno de ellos hace referencia a un campo, la hoja
no tiene campos activos: la actualización compila un SELECT vacío y falla con «Empty query while
using only active fields». La forma de todos los campos es una vista previa del diseñador, no el resultado de la
actualización. Por lo tanto, una hoja sin campos de diseño y sin referencias de enlace, grupo o consumidor descendente no puede producir un resultado, en lugar de devolver
todas las columnas del esquema.

El perfil independiente implementado prohíbe `SELECT *`: cada salida se lista explícitamente,
así que el orden del resultado es el orden escrito y nunca depende de los metadatos. El perfil
de edición conserva el significado guiado por el diseño descrito arriba.

Formas que engañan a un lector de SQL:

| Forma | Qué es | Por qué engaña |
| --- | --- | --- |
| `SELECT *` (perfil inicial) | «Sin proyección almacenada; el diseño decide» | Los lectores de SQL esperan todas las columnas; una hoja sin campos activos falla en lugar de devolverlas |
| `FROM q21` | Una entrada de consulta ascendente, no una tabla | Parece un nombre de tabla |
| `field AS key` (componedora) | Una vinculación de clave de salida, no un alias de expresión | Parece un alias SQL; establece el nombre de la columna publicada |
| `WHERE n = 1` | Un literal de cadena almacenado, canonicalizado a `'1'` | Los lectores de SQL esperan tipificación numérica |
| `JOIN ... ON a = b` | Una igualdad en una arista del grafo | Los lectores de SQL esperan predicados de unión arbitrarios |
| Sin `GROUP BY` | Los grupos se preservan, no se expresan | Los lectores de SQL esperan agrupación en la sentencia |

Una forma futura como `SELECT BY LAYOUT` (inicial) o `SELECT OUTPUT ...` (objetivo) evitaría
la ambigüedad de la primera fila; el núcleo 1 conserva `SELECT *` y lo documenta aquí.

#### 2.2.2 Una hoja con un diseño, un grupo y un requisito de padre

Tomemos una tabla `Customer` con `CustomerID`, `CompanyName`, `City`, `Phone` y `Country`.
El diseño de la hoja muestra `CompanyName` en Report Detail; la consulta agrupa por `City`; un padre componedor se une por `CustomerID`.

El motor selecciona `CompanyName` porque la etiqueta de datos lo referencia, `City` porque el grupo lo referencia y `CustomerID` porque el campo de unión del padre es un campo requerido.
`Phone` y `Country` no están activos y ningún consumidor los requiere. El SQL de la hoja son los alias generados `"Customer0"."City"`, `"Customer0"."CompanyName"` y `"Customer0"."CustomerID"`, ordenados por el alias completo. El resultado expone esas tres columnas con esas claves.

El diseño decide qué campos se seleccionan; el padre decide que `CustomerID` también es requerido; ninguno decide el orden. Lo hace el compilador de hojas.

Añadir una etiqueta de datos para `Phone`: se une al conjunto activo y al resultado, añadida después de `CustomerID` en este ejemplo de una sola tabla. Eliminar la etiqueta `CompanyName`: `CompanyName` desaparece solo si ningún elemento, enlace, grupo o padre lo requiere; la unión `CustomerID` del padre no se ve afectada. Eliminar el grupo `City`: `City` desaparece a menos que otra cosa lo referencie. Eliminar `CustomerID` de la unión y la salida del padre: la hoja puede dejar de seleccionarlo, y la referencia del padre debe irse con él.

Sin diseño alguno, el grupo aún hace activo `City` y el requisito del padre aún hace activo `CustomerID`; `CompanyName` desaparece a menos que el padre lo requiera. Sin diseño, sin grupo, sin enlace y sin requisito de padre, el conjunto activo está vacío: el compilador de campos activos devuelve un SELECT vacío y la actualización falla con el código 5774 («Empty query while using only active fields»). No devuelve todas las columnas del esquema.

#### 2.2.3 Los modos de selección de campos

| Modo | Qué se selecciona | Dónde se usa | Direccionable por un consumidor |
| --- | --- | --- | --- |
| Activos más requeridos (actualización) | Elementos, enlaces, grupos y campos requeridos descendentes | `MADQueryFull` con `onlyActiveFields:YES`; actualización | Hoy: cada columna seleccionada en el resultado de la hoja |
| Todos los campos | Cada campo de cada tabla de consulta | Vista previa del diseñador; respaldo de `query` de `serve`; `SQLOnlyActiveFields:NO` | No; no es el resultado de la actualización |
| Salidas ordenadas explícitas (objetivo propuesto) | Salidas públicas más campos privados para diseño, uniones, grupos y predicados | Compilador objetivo | Solo las salidas |

Los predicados de hoja son un caso especial: SQL puede filtrar por una columna que no está seleccionada, así que un predicado de hoja no añade por sí mismo una columna de resultado. Un predicado componedor es distinto: el hijo debe proyectar el operando, así que el recorrido de actualización lo añade a los campos requeridos.

#### 2.2.4 Cómo encontrar el esquema efectivo

Las columnas efectivas de una hoja dependen del contexto del documento: sus elementos de diseño, enlaces, grupos y los campos requeridos del padre. El texto del programa no puede leerse como un esquema.

| Superficie | Qué informa | ¿Es el esquema efectivo? |
| --- | --- | --- |
| `describe --query N` | Los campos declarados de una hoja (cada campo de cada tabla de consulta); las salidas de un nodo componedor | No para una hoja; es el conjunto candidato, no el conjunto seleccionado |
| `layout-model --query N` | Secciones, elementos, vinculaciones de campo | No; muestra qué campos selecciona el diseño, no las columnas del resultado |
| `node-result --query N` | Las `columns` y `rows` reales del resultado retenido | Sí, tras una actualización; autoritativo para una hoja y un nodo |
| `export --query N --format json` | Las columnas y filas reales del nodo | Sí; `json-report` es solo para la raíz en el contrato actual |
| `mad query --query N` de una sola ejecución | El SQL de campos activos de una hoja | El SQL, no un esquema; puede estar vacío y fallar |
| `query` de `serve` | Primero el SQL de todos los campos, con respaldo al de activos | No; el respaldo es una vista previa, no la consulta de actualización |

El SQL generado usa el alias de consulta (`Customer0`); `describe` informa el alias almacenado (`Customer`). Un llamador que compare claves entre superficies debe tenerlo en cuenta. La lectura que devuelve las claves de columna y el orden reales es `node-result`, o un `export` de nodo.

#### 2.2.5 El objetivo de esquema público

Hoy una hoja no tiene distinción público/privado. Su tabla materializada contiene los campos activos y requeridos, y un padre puede referenciar cualquiera de ellos haciendo que el campo sea requerido. Añadir un campo de diseño puede añadir una columna que un consumidor podría leer; eliminarlo puede eliminar la columna. El esquema es una función del documento, no de la consulta.

El perfil objetivo da a una consulta un esquema público estable: su lista de salida ordenada. La tabla de resultados aún puede llevar campos privados para diseño, uniones, grupos y predicados, pero los consumidores resuelven solo las salidas. Tres diseños son viables:

| Diseño | Esquema público | Claves de unión | Costo |
| --- | --- | --- | --- |
| A. Solo salidas | Campos `outputKey` en orden `outputIndex` | Una clave de unión de padre debe ser una salida | Cambios en compilador, resolutor y `describe`/`node-result`; sin indicador oculto |
| B. Salidas más claves ocultas | Salidas más claves privadas declaradas | Un padre puede referenciar una clave privada pero no exponerla hacia fuera | Requiere un indicador oculto/de proyección y reglas de resolutor; probablemente una revisión del almacén |
| C. Todos los requeridos visibles actual | Todo el resultado activo-más-requerido | Cualquier campo de esquema | Sin cambios; sin esquema estable |

Cualquiera de los dos diseños exige claves de salida únicas y un orden de `outputIndex` total y sin
duplicados. El `orderedOutputFieldsWithError:` actual solo comprueba que exista una clave no
vacía; un compilador objetivo también debe rechazar claves duplicadas e índices duplicados o
con huecos.

Recomendación: A para el objetivo, con B solo si un informe real necesita ocultar una clave de unión. C es
el perfil inicial. Los documentos existentes conservan C a menos que el autor opte por A o B. Un autor
opta por declarar las salidas ordenadas de la consulta (un futuro editor de salidas en
la GUI o en `serve`, y la lista de salidas de MADQL objetivo) y establecer su modo de
proyección; ningún documento existente cambia por sí solo.

Siga una salida a través de una composición anidada. La hoja L publica `customer_id`,
`company_name` y `city`; el padre P se une por `L.customer_id` y publica `customer_name` y
`customer.city`; la raíz R consume P y publica `customer_name`. El `Phone` privado de L y
cualquier campo solo de diseño nunca llegan a P. Si L elimina `company_name`, la salida de P es
`E_BINDING`; si L la renombra, P debe actualizarse; si L añade o elimina `Phone` en su diseño,
el esquema público no cambia.

### 2.3 Los alias de tabla se calculan, no se declaran

El alias almacenado de `RptqQueryTable` es el nombre de la tabla de esquema para la primera copia y el nombre
más un índice de copia para las copias posteriores (`Invoice`, `Invoice0`, …). El SQL generado usa un
`queryAlias` separado que siempre lleva el índice (`Invoice0`, `Invoice1`, …); MADQL usa
el alias almacenado, y el compilador lo asigna al alias SQL. El analizador de entrada SQL acepta
ambas formas y rechaza `Invoice AS i`
([`docs/developers/sql-entry.md`](sql-entry.html) §5). MADQL sigue la misma
regla: el alias de una entrada es el alias calculado del documento. Un programa puede escribir el alias, pero
no puede renombrar una tabla. Un alias libre es `E_UNREPRESENTABLE`.

Una entrada componedora no tiene un alias de tabla de esquema que calcular; se identifica por su
`upstreamQuery`. Su símbolo de programa es el símbolo de la consulta hija, y una referencia de campo es
`<childSymbol>.<outputColumn>`.

### 2.4 Uniones y predicados

Un enlace es exactamente un par de campos, y el generador añade `ON left = right` para cada tipo de enlace
([`MADQueryFull.m:366-380`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). El almacén puede contener
`INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` y `FULL OUTER`; el analizador de entrada
SQL rechaza `NATURAL` y `CROSS` porque sus formas SQL no aceptan esa condición.
El núcleo 1 admite `INNER`, `LEFT`, `RIGHT` y `FULL`, cada uno con un `ON`. Los otros tres
están fuera del perfil: un programa no puede escribirlos, y un documento que contenga uno no es
representable (`E_UNREPRESENTABLE`).

Un predicado tiene un operador de `=`, `<>`, `>`, `>=`, `<`, `<=` y un lado izquierdo que es un
campo. El lado derecho es un campo o una cadena de valor almacenada. Todos los predicados se combinan con AND. No
hay `OR`, `IN`, `LIKE`, `BETWEEN`, función, subconsulta ni `NOT`. Un valor es una cadena en
el almacén; el controlador la cita al generar. El núcleo 1 acepta una cadena entre comillas o un número
como azúcar y canonicaliza ambos a una cadena entre comillas simples, porque eso es lo que almacena
el almacén.

### 2.5 Los grupos son presentación además de definición

Un `RptqQueryGroup` es tanto una clave de ordenación a nivel de consulta como el propietario de las secciones de encabezado/pie
de grupo del informe. El generador SQL nunca emite `GROUP BY`; la agrupación y la agregación
se calculan sobre la tabla SQLite materializada. El núcleo 1 no expresa grupos en el
programa. `emit` los omite, `apply` los conserva, y una edición que eliminaría el campo o la tabla de un grupo
es `E_BINDING`. Un perfil posterior puede añadir `GROUP BY`/`ORDER BY` con la
semántica de creación de secciones que ya tiene el compilador de entrada SQL; esa es la decisión 3 de §8.

### 2.6 Composición e informes por nodo

Cada nodo de una composición es un informe completo con su propia consulta y diseño; la raíz es
el nodo predeterminado del documento, no el único informe
([Informes de composición](../composition.html)). Un nodo no raíz que no es una
entrada ascendente de la raíz sigue siendo un informe legal y visible. Un programa **MUST** preservar tal
nodo; **MUST NOT** rechazarlo por estar fuera del cierre transitivo de la raíz. Esto corrige
la §4.4 del borrador original.

Un nodo puede ser consumido por más de una consulta. Un nodo puede alimentar a otro nodo componedor hasta
cualquier profundidad finita. El grafo debe ser acíclico.

---

## 3. El programa de documentos existentes (propuesto)

**No implementado en la Etapa 1.** Todo en esta sección describe el perfil de edición propuesto.
El ejemplo independiente implementado es §0.1; `emit`, `apply` y `save` son comandos futuros,
así que ningún binario distribuido lee esta forma.

### 3.1 Ejemplo

El ejemplo usa símbolos canónicos (`s<sourceID>`, `q<queryID>`), así que también es una salida
`emit` válida. El origen 7 es SQL Server con la tabla `Invoice`; el origen 9 es PostgreSQL con la
tabla `Payment`. Los ids son ilustrativos.

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;
QUERY q21 ID 21 ON s7 AS SELECT * FROM Invoice;
QUERY q22 ID 22 ON s9 AS SELECT * FROM Payment;
QUERY q23 ID 23 AS SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid FROM q21 LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;
ROOT q23;
```

Para facilitar la lectura, este es el mismo programa con saltos de línea; `emit` escribe la forma canónica
de una línea de §6.1:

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

`q21` y `q22` son hojas. `q23` es componedora: sus entradas son los dos símbolos de consulta, sus
salidas son las dos columnas nombradas. `q21.InvoiceId` nombra la columna de salida de la hoja por el
nombre del campo de esquema (el alias generado de la hoja es interno); `q22.Amount` igualmente. Si
`q22` fuera componedora, sus salidas serían sus `outputKey`.

Los datos: ids de Invoice 1, 2, 3; filas de Payment `(1, 10)`, `(1, 15)`, `(3, 0)`. El resultado es
la bolsa `(1, 10)`, `(1, 15)`, `(2, NULL)`, `(3, 0)`: ambos pagos sobreviven, la factura
impaga sobrevive, y la columna `paid` es anulable en el lado derecho de la unión izquierda.
Este es el resultado de la consulta antes de la agrupación, ordenación o paginación del informe.

Las columnas en tiempo de ejecución de las hojas no las especifica este programa: `SELECT *` es la forma
guiada por el diseño de §2.2.1, no la de todas las columnas de SQL, y las columnas en tiempo de ejecución son los campos que
selecciona el informe (§2.2). El programa componedor hace referencia a dos de ellos, lo que los hace
obligatorios en el `SELECT` generado de cada hoja; las hojas aún pueden proyectar más campos para
sus propios diseños.

### 3.2 Alcance del núcleo 1

En alcance:

- orígenes, ids y símbolos de consulta, la raíz, consultas de origen frente a consultas componedoras;
- tablas físicas y alias calculados en una hoja;
- entradas de consulta ascendente en una consulta componedora;
- uniones `INNER`, `LEFT`, `RIGHT` y `FULL` con una igualdad;
- predicados combinados con AND sobre campos y valores de cadena/número;
- columnas de salida componedoras con nombres y orden;
- emisión canónica y aplicación preparada contra un documento existente;
- preservación del diseño, los grupos, los orígenes, los extremos, las credenciales y los metadatos.

Fuera del alcance en el núcleo 1, y el motivo:

| Construcción | Estado | Por qué |
| --- | --- | --- |
| Crear o eliminar una consulta | `E_REFERENCE` | La pertenencia de consultas es de la base; la asignación es un perfil posterior |
| Una proyección o alias de hoja en el núcleo 1 | `E_UNREPRESENTABLE` | El compilador de hojas no tiene una proyección almacenada que respetar |
| Proyección de hoja independiente del diseño | Fuera del perfil de edición | **Implementado** en el perfil independiente; el almacenamiento del perfil de edición está abierto |
| Un alias de tabla libre (`Invoice AS i`) | `E_UNREPRESENTABLE` | Los alias se calculan |
| `GROUP BY`, `ORDER BY`, agregación | `E_SYNTAX` para un programa de edición | **Implementado** en el perfil independiente; el perfil de edición preserva los grupos |
| Uniones `NATURAL`, `CROSS`, `EQUI` | `E_UNREPRESENTABLE` en un documento; `E_SYNTAX` en un programa | La forma de un solo par del generador no encaja |
| `OR`, `IN`, `LIKE`, `BETWEEN`, funciones, subconsultas, `NOT` | `E_SYNTAX` | No es representable en el modelo de predicados |
| `DISTINCT`, `LIMIT` | `E_SYNTAX` | No se almacenan; la aplicación posee su límite de resultados |
| Extremos, credenciales, cadenas de conexión | n/a | Estado de la CLI y del documento |
| Diseño, secciones, elementos | n/a | Especificación de la CLI §7 |

---

## 4. Sintaxis concreta para el perfil de edición (propuesto)

Convención EBNF: terminales entre comillas; coma para secuencia; `|` para elección; `{}` cero o más;
`[]` opcional. El símbolo inicial consume toda la entrada. Los tokens léxicos siguientes son atómicos.
Esta es la gramática de edición del núcleo 1; la gramática independiente implementada es §0.1.1.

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

Reglas léxicas:

- UTF-8, sin BOM. Entre tokens: espacio, tabulador, CR, LF y un comentario de línea desde `--` hasta
  el fin de línea o de archivo.
- Escanear tokens maximales. Los tokens de palabra o número adyacentes requieren un separador.
- `bare` coincide con `[A-Za-z_][A-Za-z_0-9]*`. Las palabras clave son ASCII, no distinguen mayúsculas
  y están reservadas: `MADQL`, `SOURCE`, `QUERY`, `ID`, `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`,
  `RIGHT`, `FULL`, `JOIN`, `WHERE`, `AND`, `ROOT`.
- `quoted` es un nombre entre comillas dobles; una comilla doble duplicada codifica una comilla. El nombre decodificado debe
  ser no vacío y no debe contener NUL, CR ni LF. Los nombres sin comillas y entre comillas denotan la secuencia decodificada exacta
  de valores escalares Unicode; la comparación distingue mayúsculas, sin
  normalización.
- `string` va entre comillas simples; una comilla simple duplicada codifica una comilla. El valor decodificado puede
  contener cualquier escalar excepto NUL. `number` es un `-` opcional y dígitos ASCII, sin
  exponente y sin cero inicial a menos que el valor sea exactamente `0`.
- Una versión distinta de `1` es `E_VERSION`.
- El fin de la entrada dentro de un nombre o cadena entre comillas es `E_SYNTAX`.
- Un nombre que es una palabra clave sin comillas debe ir entre comillas.

La gramática tiene deliberadamente una sola producción `projection` para ambos tipos de consulta, pero la
semántica difiere (§5.3): `*` es legal solo en una hoja; una lista de salida es legal solo en una
consulta componedora. Escribir la incorrecta es `E_UNREPRESENTABLE`, no un error de análisis, porque
el texto está bien formado y el modelo de documento es lo que lo rechaza.

Una `input` es un nombre de tabla física cuando la consulta declara `ON <source>`; es un símbolo de consulta
cuando la consulta no lo declara. Los dos espacios de nombres no se superponen dentro de una consulta.

Un `AS <name>` opcional en una entrada **MUST** ser igual al alias calculado de la entrada (§2.3). `emit`
lo omite cuando repetiría el nombre de la tabla. Un alias distinto es `E_UNREPRESENTABLE`.

---

## 5. Semántica estática del perfil de edición (propuesto)

La regla de pertenencia, los identificadores del almacén, los campos derivados del diseño y las reglas de
vinculación de esta sección pertenecen al perfil de edición propuesto. La semántica independiente
implementada comparte la intención relacional pero no estas reglas de identidad de documento.

### 5.1 Espacios de nombres e identidad

1. Un símbolo de origen y un símbolo de consulta son locales del programa. Cada uno se declara exactamente una vez. Los símbolos
   de origen y los símbolos de consulta son espacios de nombres separados; un origen y una consulta pueden compartir un
   nombre. Los símbolos canónicos son `s<decimal source id>` y `q<decimal query id>`.
2. El `ID` de un origen es un `RptqDatabase.identifier` existente en la base. El `ID` de una consulta es un
   `RptqQuery.identifier` existente. Una declaración cuyo id no existe, o cuyo id
   pertenece al tipo equivocado, es `E_REFERENCE`.
3. Un programa **MUST** declarar cada consulta de la base exactamente una vez, con el mismo id y la
   misma raíz. Consultas ausentes, adicionales, duplicadas o renumeradas son `E_REFERENCE`. Esta es
   la regla de pertenencia. Es lo que permite que una edición dirigida preserve nodos no relacionados.
4. Un origen puede declararse y usarse por varias hojas. Un origen de la base que ninguna hoja
   usa no se declara y se conserva.
5. Un símbolo no es un nombre de documento. Declarar `QUERY q21` no lee ni escribe
   `RptqQuery.name`; no es un cambio de nombre. El nombre visible de una consulta son metadatos del documento.

### 5.2 Entradas y alias

1. En una hoja, cada entrada es una tabla física del origen declarado de la consulta, resuelta
   contra el esquema capturado de ese origen. El nombre de la tabla **MUST** coincidir con la forma capturada;
   un nombre entre comillas se compara exactamente. No hay calificación de catálogo ni esquema en el núcleo
   1: un nombre con un punto es un nombre de tabla, entre comillas.
2. En una consulta componedora, cada entrada es un símbolo de consulta, y esa consulta **MUST** existir, **MUST NOT**
   ser la consulta misma y **MUST NOT** crear un ciclo. Una entrada de hoja y una entrada de consulta no pueden
   compartir un `FROM`.
3. Un alias de entrada **MUST** ser el alias calculado: el nombre de la tabla para la primera copia, el nombre
   más un índice decimal de copia para las copias posteriores, o el símbolo de la consulta hija para una entrada componedora.
   Un alias que renombra es `E_UNREPRESENTABLE`.
4. Un alias de relación es único dentro de un `FROM`. Dos copias de una tabla usan dos
   alias calculados distintos.
5. Cada referencia de campo está calificada por un alias de entrada. Una referencia a un alias que no está en el
   `FROM` es `E_REFERENCE`; un campo que no está en el esquema de esa entrada es `E_FIELD`.

### 5.3 Proyección

1. La proyección de una hoja **MUST** ser `*`. Declara que la hoja no tiene una proyección almacenada; las
   columnas en tiempo de ejecución siguen §2.2. Cualquier lista de salida explícita en una hoja es
   `E_UNREPRESENTABLE`.
2. La proyección de una consulta componedora **MUST** ser una lista de salida no vacía. Cada salida es
   `<input>.<field> AS <key>`:
   - `<input>` es un alias de entrada en el `FROM`;
   - `<field>` es un campo del esquema de salida de esa entrada —el nombre de campo de esquema de una hoja hija,
     o el `outputKey` de un hijo componedor—;
   - `<key>` no está vacío y es único en la lista; un duplicado es `E_DUPLICATE`.
3. El orden de salida es el orden escrito, y se convierte en el par `outputKey`/`outputIndex` de
   las filas `RptqQueryField` correspondientes. Un campo usado solo en una unión o predicado no es
   una salida; permanece en la consulta como campo no de salida.
4. Una consulta componedora **MUST** tener al menos una salida. Una consulta componedora con cero salidas no tiene
   columnas de resultado representables en el núcleo 1; es `E_UNREPRESENTABLE`, no una lista vacía.

### 5.4 Uniones

1. Una unión tiene exactamente una igualdad, `left = right`. Cada lado es un campo. Exactamente un lado
   pertenece a la entrada recién introducida; el otro pertenece al lado izquierdo acumulado.
   La unión se evalúa de izquierda a derecha.
2. El tipo de unión es uno de `INNER`, `LEFT`, `RIGHT`, `FULL`. `OUTER` se acepta como
   palabra opcional después de `LEFT`, `RIGHT` o `FULL`; `emit` la omite. Un tipo fuera de este conjunto
   es `E_SYNTAX` en un programa y `E_UNREPRESENTABLE` en un documento.
3. El grafo de uniones **MUST** ser acíclico. Una arista de retorno es `E_CYCLE`, y el diagnóstico identifica
   un miembro del ciclo.
4. Cada entrada está conectada por la cadena `FROM`/unión por construcción; la gramática no tiene
   unión por coma, y una unión cruzada no está en el núcleo 1.

### 5.5 Predicados

1. Cada predicado es `field operator (field | literal)`. Un operando de campo se resuelve como un
   campo de proyección. Un literal es una cadena o un número; su forma almacenada es la cadena decodificada.
2. Un predicado sobre un campo de una entrada que no está en el `FROM` es `E_REFERENCE`. Una
   comparación cuyos operandos no se pueden comparar fielmente es `E_TYPE`; el núcleo 1 no
   define coerciones entre controladores más allá de la comparación propia del controlador de la hoja y las reglas de
   materialización SQLite de la consulta componedora.
3. Los predicados se combinan con AND en el orden escrito. Los predicados duplicados no son un error; son
   redundantes, no incorrectos.
4. Un literal `NULL` no está en el núcleo 1. Una comparación con SQL NULL no tiene un
   predicado representable; usar una comparación de campo u omitir el filtro.

### 5.6 Raíz y alcanzabilidad

1. Se requiere exactamente un `ROOT <query symbol>;`. El símbolo **MUST** nombrar una consulta declarada.
2. En una composición, el id de raíz **MUST** ser igual al id de raíz almacenado de la base; una raíz distinta es
   `E_ROOT`. En un informe ordinario no hay un `RptqDocument.rootQuery` almacenado: su única
   consulta predeterminada es la raíz del informe para el programa. `emit` nombra esa consulta, y `apply`
   conserva el estado del almacén sin raíz; crear una fila de raíz en un informe ordinario es
   `E_ROOT`, no una corrección de compatibilidad.
3. Una consulta que no es ascendente de la raíz sigue siendo legal: una composición puede contener un
   informe hoja que la raíz no consume, y ese informe es visible de forma independiente
   (§2.6). El programa lo declara como cualquier otra consulta.
4. El grafo **MUST** ser acíclico. Una consulta puede alimentar a varios consumidores. Un consumidor puede consumir
   varias entradas.

### 5.7 Comprobaciones sin conexión y vinculadas

1. La gramática, los espacios de nombres de símbolos, las declaraciones duplicadas, la unicidad de nombres de salida, la sintaxis de alias
   y el grafo de dependencias se pueden comprobar sin un documento (`check PROGRAM`).
2. La coincidencia de alias calculados, la resolución del esquema de origen, la existencia de ids de origen/consulta, la pertenencia,
   la identidad de raíz, la representabilidad de hojas, la existencia de campos de salida y la preservación de vinculaciones de diseño/grupo/padre
   requieren la base (`check --against BASE` y `apply`).
3. Ningún modo se conecta a un origen. Las comprobaciones de campos físicos usan el esquema capturado, no el
   servidor activo. Un `check PROGRAM` sin una base informa `documentChecks: "pending"`.
4. `apply` realiza las mismas comprobaciones que un `check` vinculado; no hay un modo «forzar» separado en el
   núcleo 1.

---

## 6. Serialización, aplicación y preservación (perfil de edición, propuesto)

`emit` y `apply` son las operaciones del perfil de edición propuesto, y ningún comando de la Etapa 1
las implementa. La ejecución independiente no las usa: su programa es el texto fuente, y
ejecutarlo produce un resultado en lugar de editar un informe. Las reglas de preservación a continuación son
lo que una futura implementación de edición debe conservar.

### 6.1 Texto canónico

`emit BASE` escribe un programa UTF-8, `MADQL 1;` primero, un LF final y sin BOM. Escribe:

1. declaraciones de origen en orden ascendente de id de origen;
2. definiciones de consulta en orden ascendente de id de consulta;
3. `ROOT q<id>;`.

Reglas de formato:

- Palabras clave en mayúsculas; un espacio ASCII entre tokens; una coma seguida de un espacio; sin
  relleno alrededor de `.`; sin tabuladores; una declaración por línea.
- Los símbolos canónicos son `s<sourceID>` y `q<queryID>`, siempre sin comillas.
- Un nombre de tabla, campo o salida va sin comillas cuando coincide con `[A-Za-z_][A-Za-z_0-9]*` y no es
  una palabra clave; de lo contrario va entre comillas dobles con comillas duplicadas.
- Un valor de predicado es siempre una cadena entre comillas simples, incluso cuando parece numérico. Esta es
  la forma almacenable; un programa puede escribir un número, y `apply` almacena su texto decimal.
- Una hoja es `SELECT * FROM <table> [AS <computed alias>] ...`; el `AS` se omite cuando el
  alias es igual al nombre de la tabla.
- Una entrada componedora es `FROM q<childID>`; un campo es `q<childID>.<name>`.
- Una unión es `LEFT JOIN <input> ON <left> = <right>`. `INNER` se escribe para una unión interna;
  `OUTER` se omite.
- Una cláusula `WHERE` es `WHERE <predicate> AND <predicate> ...` en el orden almacenado.
- Los comentarios se ignoran en la entrada y nunca se emiten.
- `emit` falla con `E_UNREPRESENTABLE` y no escribe texto parcial si alguna consulta no se puede
  representar.

La emisión seguida de `apply` **MUST** reproducir los ids de consulta, los alias de tabla e índices de copia,
los tipos de enlace y pares de campos, los predicados y sus valores almacenados, las claves de salida y el orden, el
id de raíz y cada consulta que no sea ascendente de la raíz. Volver a emitir un programa aplicado con éxito **MUST** ser
idéntico byte a byte.

### 6.2 La aplicación es una edición preparada del documento

`apply PROGRAM --against BASE --out NEW`:

1. Analiza y comprueba el programa, y luego lo comprueba contra `BASE` (§5.7).
2. Copia `BASE` a un directorio de preparación en el sistema de archivos del destino.
3. Aplica la edición del grafo al almacén preparado, usando las mismas fábricas que usan el diseñador de consultas
   y `serve` (`newQueryTableForSchemaTable:`, `newQueryLinksWithLeftField:`,
   `newQueryPredicateFactory…`, los ayudantes de grupo y salida). No usa el reemplazo de eliminar y recrear del
   compilador de entrada SQL.
4. Guarda, reabre el documento preparado y verifica los ids, aristas, salidas y vinculaciones
   supervivientes.
5. Publica `NEW` con un renombrado atómico sin reemplazo; ante cualquier fallo, `NEW` queda intacto.

El contrato de comandos, la preparación y los códigos de salida están en [`cli-spec.md`](cli-spec.html)
§5.4. `apply` no actualiza. Una ruta nueva no tiene caché ni vinculación de credenciales.

### 6.3 Preservación

Apply **MUST** preservar, byte a byte donde el formato lo permita:

- las secciones de diseño, filas, elementos, tipografía, geometría y vinculaciones de campo de cada consulta;
- cada `RptqQueryGroup` y sus secciones de encabezado/pie de grupo;
- las filas `RptqDatabase` y `RptqDatabaseCredentals`, extremos, id de controlador
  e indicio de nombre de usuario de cada origen;
- la fila del documento, el tamaño de papel, el plist de metadatos, la miniatura y el registro de capacidades requeridas;
- el `sqlSourceText` de cada consulta cuando el programa no cambia el grafo de esa consulta;
- cada consulta que no sea ascendente de la raíz.

La identidad de campo es `(query, query table, schema field)`. Una edición que conserva una tabla y un campo
conserva la fila `RptqQueryField`, así que el `referencesQueryField` de un elemento de diseño sigue siendo válido. Una
salida componedora que conserva su clave y su campo conserva su fila de salida; una salida renombrada cambia
la clave en la misma fila de campo, y un padre que resuelve el campo de esquema compartido sigue la
nueva clave. Eliminar la salida misma es distinto: un consumidor que necesitaba esa columna ya
no la tiene.

Apply **MUST** rechazar toda la edición, con `E_BINDING`, cuando dejaría huérfana cualquier referencia
conservada:

- un `referencesQueryField` de un elemento de diseño cuya tabla o campo se eliminaría;
- el campo de un grupo o sus secciones;
- la referencia de un padre componedor a un campo hijo que ya no sería una salida;
- una salida que muestra un elemento de diseño del mismo nodo, si se elimina la salida.

Nada se escribe parcialmente: la base y el destino quedan sin cambios.

`sqlSourceText` es procedencia, no semántica. Una consulta de entrada SQL emite desde su grafo
compilado; el texto introducido no forma parte del programa. El núcleo 1 **SHOULD** borrar `sqlSourceText` en una
consulta cuyo grafo cambia el programa, y **MUST** preservarlo en una consulta que el programa no
cambia; el resultado de la aplicación **MUST** informar cuál ocurrió. La decisión 5 de §8 registra la
alternativa (dejar el texto obsoleto y marcarlo como obsoleto) y la recomendación.

### 6.4 Qué es irrepresentable

Un estado del documento que el núcleo 1 no puede reproducir es `E_UNREPRESENTABLE` en `emit`. **MUST NOT**
descartarse ni aproximarse en silencio:

- una consulta con una base de datos de origen y una entrada ascendente, o con ninguna de las dos;
- una consulta cuyo tipo de unión es `EQUI`, `NATURAL` o `CROSS`;
- una consulta con una referencia de campo que no se resuelve a exactamente un campo de esquema;
- una consulta componedora con un `outputKey` duplicado o vacío, o un orden de salida no contiguo
  que no se puede reconstruir;
- una consulta cuyo `override` o `overrideText` lee un compilador futuro (hoy no; hoy
  se conserva como metadatos);
- un documento cuya revisión de almacén es más nueva que la que el motor puede leer, lo que falla antes como
  un error de contenedor/documento.

El texto nativo de entrada SQL y la proyección dependiente del informe **no** son irrepresentables. Son
procedencia y diseño, respectivamente; el grafo compilado es lo que lee MADQL, y el diseño
se conserva. Esto corrige el L08 del borrador original y su regla de «entrada SQL nativa».

### 6.5 Ediciones trabajadas contra un documento compuesto

Tomemos el ejemplo de §3.1: hojas `q21` y `q22`, raíz componedora `q23`, y un diseño en cada nodo. `emit` escribe el grafo, no el diseño.

**Aplicar el texto emitido sin cambios.** Es una operación sin efecto: los mismos ids de consulta, tablas, enlaces, predicados, claves de salida y orden, y raíz; los diseños, grupos, orígenes, extremos, credenciales, papel y metadatos quedan intactos; `sqlSourceText` se preserva porque ningún grafo cambió. No se ejecuta ninguna actualización, así que no se publica ninguna caché.

**Editar un predicado.** Cambiar `WHERE Customer.City = 'London'` de `q21` a `'Paris'`. La consulta se identifica por el id 21; el operando del predicado por su alias de entrada y su campo. Los predicados y enlaces se reemplazan por completo para la consulta editada; las tablas, campos, claves de salida y orden, vinculaciones de diseño, grupos y orígenes sobreviven. `sqlSourceText` de `q21` se borra porque su grafo cambió, y el resultado de la aplicación lo informa. La caché sigue siendo la generación anterior hasta una actualización; un documento escrito en una ruta nueva no tiene caché.

**Eliminar o renombrar una salida usada aguas abajo.** Eliminar una salida hija que consume un padre componedor —por ejemplo, la clave de cliente por la que se une `q23`— mientras el padre la referencia es `E_BINDING`; no se escribe nada. Renombrarla conserva la fila de campo y cada vinculación de diseño, pero cambia la clave pública; un padre que todavía referencia la clave antigua es `E_BINDING` a menos que el mismo programa actualice el padre. Eliminar una salida que nadie usa está permitido; el campo puede seguir siendo privado, el esquema público se reduce, y un consumidor externo que leía la columna antigua se rompe de una forma que MAD no puede ver. Por eso la eliminación es explícita y el resultado de la aplicación nombra el cambio del esquema público.

**Reglas de ambigüedad.** Una consulta se identifica por `RptqQuery.identifier`, nunca por el nombre visible. Un campo se identifica por su tabla de consulta (alias e índice de copia) y su campo de esquema; un nombre que se resuelve a dos copias es `E_REFERENCE`, y una clave de salida duplicada es `E_DUPLICATE`. Los predicados y enlaces se reemplazan por completo por consulta editada, así que los triples `(left, operator, value)` duplicados no pueden confundirse entre sí; ninguno es referenciado por un diseño. Una clave de salida cambiada sobre el mismo campo es un cambio de nombre; un campo cambiado con la misma clave es un reemplazo; si una referencia descendente no se puede clasificar, la edición es `E_BINDING`.

Eliminar una tabla también elimina sus enlaces y predicados; si cualquier diseño, grupo, salida de padre o enlace de padre retenido hace referencia a uno de sus campos, la edición es `E_BINDING`. Una unión no es una referencia con nombre por sí misma, así que un programa coherente puede reemplazarla; nunca se conserva solo por el nombre.

**Lo que el lenguaje no puede expresar y debe preservar.** La geometría del diseño, el contenido, la tipografía, las filas de sección, las secciones de grupo, los campos de conexión, las credenciales, el papel y los metadatos del documento no están en el programa. La aplicación los preserva. Cambiar un extremo de origen o una credencial es una operación de la CLI/tiempo de ejecución, no una edición de MADQL; cambiar un id de origen en el programa es un `E_REFERENCE`.

**Editar no es reconstruir.** El núcleo 1 edita un `.mad` existente. El programa se apoya en los ids de consulta, los esquemas capturados, los orígenes, los diseños, los grupos y los metadatos de la base. Reconstruir un documento solo a partir del texto de MADQL también necesitaría la creación de documentos, las definiciones de origen y las credenciales, la captura de esquema, la creación de consultas/diseños/grupos/secciones, la asignación de ids y el intercambio de diseño. MADQL no los suministra; las superficies de creación, credenciales y diseño de la CLI sí. Esa brecha es la respuesta a «qué más necesitaría MAD antes de la autoría desde un directorio vacío».

---

## 7. Corpus de aceptación

Los casos L y C son pruebas propuestas del perfil de edición de documentos existentes. `L01`–`L12` revisan
el corpus original; `L13`–`L23` añaden los casos que la revisión encontró faltantes. Los casos T son
requisitos independientes: T01 lo implementan las pruebas de proceso de la Etapa 1, y los casos de edición
no los implementa ningún comando distribuido.

**Base.** Las filas L son pruebas de aceptación propuestas; L12, L16–L18 y L21–L22 también afirman
comportamiento que el motor actual ya tiene (y, para la mayoría, las pruebas lo fijan). Las filas C dicen
explícitamente si el comportamiento esperado es actual o propuesto. Evidencia existente:

| Prueba existente | Qué fija |
| --- | --- |
| `MADQuerySelectExpressionTests.m` | Los elementos, agregados, códigos de barras, enlaces y grupos hacen activos los campos; un campo no referenciado no lo es |
| `MADQueryFullTests.m` | SQL de activos frente a todos los campos; orden de alias generados; el contrato de consulta activa vacía (código 5774) |
| `RptqStoreContextTests.m` | `outputKey`/`outputIndex` y la revinculación a través de una composición anidada |
| `MADReportExporterTests.m` | Proyecciones de nodo, proyecciones estrechas y las columnas publicadas |

| ID | Mutación o fixture | Resultado observable |
| --- | --- | --- |
| L01 | El ejemplo de §3.1 sobre las filas de §3.1 | Esquema ordenado `invoice_id, paid` y la bolsa de cuatro filas `(1,10) (1,15) (2,NULL) (3,0)` |
| L02 | Declarar `q23` antes de `q21`/`q22` | El mismo grafo y resultado; las referencias hacia adelante son legales |
| L03 | Un programa que añade una cuarta consulta que consume `q23` y `q22`, y la establece como raíz | `E_REFERENCE` en el núcleo 1 (la pertenencia es de la base); el mismo caso es la primera prueba del perfil de creación de §8 |
| L04 | Cambiar un `FROM` componedor a un símbolo de consulta no declarado | `E_REFERENCE` en esa entrada |
| L05 | Introducir una arista de retorno | `E_CYCLE`; el diagnóstico identifica un miembro del ciclo |
| L06 | Duplicar una clave de salida, un id de consulta o un símbolo de consulta | `E_DUPLICATE` en la segunda definición |
| L07 | Escribir mal un campo de origen proyectado | `E_FIELD` con la consulta y la ubicación del campo |
| L08 | Emitir un documento cuya consulta se construyó mediante entrada SQL | Emite desde el grafo compilado; se afirma la política de `sqlSourceText` de §6.3; ningún `E_UNREPRESENTABLE` solo por procedencia |
| L09 | Emitir/aplicar/emitir un grafo representable con un diseño en cada nodo | Bytes canónicos idénticos; cada diseño, vinculación de campo y grupo sin cambios |
| L10 | Eliminar una salida que un padre o un diseño del mismo nodo todavía usa | `E_BINDING`; la base y el destino sin cambios |
| L11 | Campos de origen llamados `Order`, `a.b` y `a"b` | Los nombres entre comillas sobreviven la ida y vuelta |
| L12 | Un solo origen SQLite, una hoja, sin uniones, sin fila de raíz almacenada | `emit` nombra la consulta predeterminada como `ROOT`; apply conserva el informe ordinario (sin raíz) y su diseño |
| L13 | `SELECT i.Id AS x` en una hoja | `E_UNREPRESENTABLE`; una hoja no tiene proyección |
| L14 | `FROM Invoice AS i` (un alias libre) | `E_UNREPRESENTABLE`; los alias se calculan |
| L15 | Un predicado `WHERE Invoice.City = 'London'` y un valor que contiene una comilla | La ida y vuelta conserva el operador y el valor decodificado byte a byte |
| L16 | Un documento con un enlace `CROSS`, `NATURAL` o `EQUI` | `emit` da `E_UNREPRESENTABLE`; un programa que escribe uno da `E_SYNTAX` |
| L17 | Un informe agrupado se emite sin `GROUP BY`; apply deja sus secciones de grupo sin cambios; eliminar el campo del grupo | El texto canónico omite el grupo; las secciones sobreviven; la eliminación es `E_BINDING` |
| L18 | Aplicar una edición de consulta y reabrir | `document-info` muestra el mismo controlador, extremo e indicio de nombre de usuario; ninguna credencial aparece en ningún lugar del documento |
| L19 | Cambiar el id de raíz | `E_ROOT`; no se escribe nada |
| L20 | Omitir una consulta de la base, añadir una consulta nueva o renumerar una | `E_REFERENCE`; la pertenencia es exacta |
| L21 | Una hoja no raíz que la raíz no consume | Legal; emit la declara, apply la conserva junto con su diseño |
| L22 | Una hoja sin campos activos bajo el perfil inicial | `emit` escribe `SELECT *`; la actualización falla con «Empty query while using only active fields»; no se inventan columnas |
| L23 | Una hoja del perfil de edición con salidas explícitas y ordenadas | El perfil independiente la acepta; el perfil de edición propuesto la rechaza por estar fuera de ese perfil; la primera prueba de la decisión de proyección del perfil de edición |

El ejemplo de hoja de §2.2.2, planteado como casos con una base actual/propuesta:

| ID | Mutación o fixture | Base | Resultado observable |
| --- | --- | --- | --- |
| C01 | El diseño muestra `CompanyName`, agrupa por `City`, el padre se une por `CustomerID` | Actual | Columnas efectivas `Customer0.City`, `Customer0.CompanyName`, `Customer0.CustomerID`, en ese orden; el padre lee `CustomerID` |
| C02 | C01 más una etiqueta de datos `Phone` | Actual para heredado; propuesta para el objetivo | Heredado añade `Customer0.Phone`; las salidas públicas del objetivo no cambian y `Phone` es privado |
| C03 | C01 sin la etiqueta `CompanyName`, con y sin un requisito de padre | Actual | Sin un requisito de padre `CompanyName` está ausente; con uno permanece |
| C04 | C01 sin diseño alguno | Actual | `City` (grupo) y `CustomerID` (padre) permanecen; `CompanyName` está ausente |
| C05 | Sin diseño, grupo, enlace ni requisito de padre | Actual | El SQL de campos activos está vacío; la actualización falla con el código 5774; `describe` aún lista cada campo y la vista previa de todos los campos de `serve` no es el resultado |
| C06 | Salidas de hoja explícitas `customer_id`, `company_name`, `city`; `Phone` privado | Propuesta | Columnas públicas en orden `outputIndex`; `Phone` no es direccionable por un padre; `describe` y `node-result` informan solo las salidas |
| C07 | Anidado: L produce `customer_id`/`company_name`/`city`; P se une por `customer_id` y produce `customer_name`/`city`; R consume P | Propuesta | P ve solo las salidas de L; R ve solo las salidas de P; añadir o eliminar un campo de diseño privado en L no cambia ninguno de los dos |
| C08 | Eliminar la salida `company_name` de L mientras P la produce | Propuesta | `E_BINDING`; no se escribe nada |
| C09 | Renombrar `company_name` de L a `name` mientras P todavía referencia `company_name` | Propuesta | `E_BINDING`; si el mismo programa actualiza P, la identidad de campo y el diseño sobreviven y la clave pública cambia |
| C10 | Editar solo un predicado | Propuesta | El diseño, los grupos, los orígenes y las salidas sobreviven; `sqlSourceText` de esa consulta se borra; la caché no cambia hasta la actualización |
| C11 | Emitir y aplicar sin cambios | Propuesta | Sin efecto; los bytes reemitidos son idénticos; el diseño, los grupos, los orígenes y los metadatos no cambian |
| C12 | Copias de tabla duplicadas con el mismo campo de esquema; claves de salida duplicadas | Actual para la ambigüedad; propuesta para los diagnósticos | Un requisito por id de campo de esquema puede seleccionar ambas copias; una referencia de programa no calificada es `E_REFERENCE`; las claves de salida duplicadas son `E_DUPLICATE` |
| C13 | El mismo programa de hoja `SELECT *` contra dos diseños distintos | Actual | Los dos esquemas de `node-result` difieren; el llamador debe leer `node-result` o una exportación de nodo, no el texto del programa ni `describe` |

Los casos ilustrativos del objetivo:

| ID | Caso | Base | Resultado observable |
| --- | --- | --- | --- |
| T01 | El programa de dos sistemas de §0.1 con ambos nombres vinculados | **Implementado** (Etapa 1) | Las columnas ordenadas y tres filas de §0.1; no existe ningún `.mad`, grafo de informe ni diseño |
| T02 | Omitir la vinculación `ledger` | **Implementado** (Etapa 1) | `E_SOURCE` antes de conectar; el diagnóstico nombra `ledger`; ningún resultado parcial |
| T03 | Omitir o rechazar la credencial `billing` | **Implementado** (Etapa 1) | `E_CREDENTIAL`/`E_SOURCE` antes de conectar; ningún secreto aparece en la salida |
| T04 | Ejecutar el mismo programa con un documento opcional cuyos orígenes coincidan | **Implementado** (`--against`) | Los nombres se resuelven a los orígenes del documento; el texto del programa no cambia |
| T05 | Guardar el programa en un `.mad` | Futuro | Un documento lleva la definición; un diseño es opcional; ejecutarlo no requiere `emit`/`apply` |

El corpus de edición se ejecuta en la misma revisión del motor en Linux, Windows, macOS nativo y la acción
de iOS cuando existe. Una compilación que solo analiza no es conforme: debe aplicar, guardar,
reabrir y preservar el diseño (§6.3). Una ejecución independiente del objetivo debe producir el resultado de §0.1
desde la misma revisión del motor sin un documento. La matriz de plataformas y las comprobaciones de binario instalado
están en [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Decisiones antes de llamar al lenguaje 1.0

Estas son decisiones de diseño y opciones de implementación abiertas. La Etapa 1 implementa el lenguaje
relacional independiente con proyección independiente del diseño, vinculación de origen y un ejecutor
sin documento. La representación, la migración y el guardado en un `.mad` del perfil de edición siguen siendo
decisiones. Las decisiones de las que más directamente depende una implementación:

| Decisión | Dirección recomendada | Por qué importa | Depende de |
| --- | --- | --- | --- |
| 1. Proyección de hoja | **Implementado** para salidas independientes; la representación del perfil de edición abierta | El esquema de resultado debe venir del programa, no de un diseño | Compilador objetivo, resolución público/privado, migración |
| 2. Creación e ids | Perfil de edición: creación separada; objetivo: consultas definidas por el programa; guardado aplazado | La autoría desde un directorio vacío necesita una identidad de consulta que no sea un id del almacén | Inserción en el almacén para guardar, nodos con diseño opcional |
| 3. Agrupación | **Implementado** en programas independientes; el perfil de edición preserva los grupos | Los grupos existentes deben seguir siendo expresables; la agrupación objetivo es relacional | Creación/eliminación de secciones; gramática objetivo |
| 5. Procedencia de la entrada SQL | Borrar `sqlSourceText` cuando cambia el grafo | Mantiene honesta la pestaña «As entered» | Diferenciador de aplicación, interfaz del editor |
| 11. Superficie del esquema público | Solo las salidas del informe para una hoja explícita | Un llamador debe saber qué es público | `describe`, `node-result`, exportación |
| 12. Opt-in del modo de proyección | Indicador de modo por consulta en la próxima revisión del almacén | Los documentos heredados deben conservar su comportamiento; optar por el nuevo debe ser deliberado | Revisión/migración del almacén, editor de salidas de la GUI/serve, aplicación |
| 13. Vinculación de origen | **Implementado:** archivo de vinculaciones con campos no secretos más modos de credenciales separados | Los nombres deben vincularse fuera del texto y las credenciales deben quedar fuera | `run` de la CLI, verificación de origen |
| 14. Ejecución sin documento | **Implementado:** ejecutar sobre los controladores, materializar nodos, devolver esquema y filas | El objetivo no puede depender de un `.mad` ni de un diseño | Ejecutor del motor, contrato de resultado, T01 |
| 15. Guardar en `.mad` | Guardar la definición independiente en un documento sin diseño | Un `.mad` puede recibir la definición; el diseño sigue siendo opcional | Escritura/asignación de ids del almacén, informe con diseño opcional |

1. **Proyección de hoja (implementada para programas independientes).** Un programa independiente, no un diseño,
   determina sus salidas: cada consulta tiene salidas explícitas y ordenadas. El perfil de edición
   conserva el SELECT guiado por el diseño y `SELECT *` y sigue propuesto. Opciones abiertas de edición:
   reutilizar `outputKey`/`outputIndex`, introducir una entidad de proyección o usar un modo por consulta;
   resolución público/privado; claves de unión ocultas; migración de documentos heredados. **Dirección
   recomendada:** salidas explícitas y ordenadas, con claves únicas y un orden de índice total y sin
   duplicados (§2.2.5) también para el perfil de edición.
2. **Creación y asignación de ids.** El perfil de edición propuesto prohíbe consultas y orígenes nuevos.
   Añadir un nodo requiere un id de consulta, un diseño predeterminado y posiblemente un origen.
   **Recomendación:** un perfil de creación separado que solo añade consultas; los orígenes siguen siendo una
   operación de la CLI/`serve` porque requieren una conexión en vivo y una importación de esquema.
3. **Agrupación y grupos de presentación.** El perfil independiente implementa `GROUP BY` y
   `ORDER BY`. El perfil de edición preserva las filas `RptqQueryGroup`; un perfil de edición posterior
   puede asignar `GROUP BY`/`ORDER BY` a ellas y crear secciones de grupo como hace el compilador
   de entrada SQL. **Recomendación:** añadirlo después de que la ruta de aplicación pueda crear y eliminar
   secciones sin dejar huérfanos elementos.
4. **Tipos de unión.** El núcleo 1 admite `INNER`, `LEFT`, `RIGHT`, `FULL`. `NATURAL`, `CROSS` y
   `EQUI` existen en el almacén pero no en la forma de un solo par del generador. **Recomendación:**
   dejarlos fuera; un documento que contenga uno es `E_UNREPRESENTABLE` en lugar de aproximarse.
5. **Procedencia de la entrada SQL.** Borrar `sqlSourceText` cuando cambia el grafo de su consulta, dejarlo
   y marcarlo obsoleto, o rechazar la edición. **Recomendación:** borrar al cambiar, conservar en una
   operación sin efecto e informarlo en el resultado de la aplicación. La alternativa deja que la pestaña «As entered»
   de la interfaz afirme una sentencia que ya no compila al grafo.
6. **Tipificación de literales, NULL y colación.** El almacén guarda los valores de predicado como cadenas y
   el controlador las cita. El núcleo 1 no tiene `NULL`, `IS NULL` ni anulación de colación.
   **Recomendación:** mantener ese límite y fijar vectores de tipo/coerción por controlador antes de
   afirmar paridad de datos entre controladores.
7. **Calificación de esquema y catálogo.** El esquema capturado tiene nombres de tabla y campo, no
   una jerarquía de catálogo/esquema. El núcleo 1 trata un nombre con puntos como un solo nombre entre comillas. Un controlador que
   necesita `schema.table` o `catalog.schema.table` debe capturar el nombre calificado como
   nombre de tabla o esperar a un perfil de nombres calificados. **Recomendación:** capturar la
   forma calificada; no inventar una segunda gramática de nombres.
8. **Intercambio de diseño.** El diseño no está en MADQL. La §7 de la especificación de la CLI propone un documento de diseño
   declarativo. **Recomendación:** mantener separadas las especificaciones de consulta y diseño; una ida y vuelta
   de diseño debe seguir protegiendo la consulta, y viceversa.
9. **Igualdad entre controladores.** Una unión componedora compara valores SQLite materializados; una comparación
   de hoja sigue a su controlador. El núcleo 1 falla con `E_TYPE` cuando una igualdad no se puede
   representar fielmente. **Recomendación:** mantener el fallo; no coercionar en silencio.
10. **Nomenclatura del lenguaje y del documento.** `MADQL 1` es la versión del programa; el formato del documento
    y la revisión del almacén son independientes. Un analizador `1` debe rechazar una versión futura del lenguaje
    con `E_VERSION` y debe anunciarla `madqlVersions`
    ([`cli-spec.md`](cli-spec.html) §2). No reutilizar los números de versión del motor ni del formato
    para el lenguaje.
11. **La superficie del esquema público.** Para una consulta de proyección explícita, `describe --query` y
    `node-result --query` deberían informar solo las salidas; los campos privados siguen visibles
    mediante `layout-model` y el informe renderizado. La alternativa es informar cada
    columna materializada con un marcador `public`/`private`. **Recomendación:** solo las salidas para
    la lectura predeterminada, con un diagnóstico `includePrivate` opcional si hace falta. **Por qué
    importa:** el punto del perfil objetivo es un esquema público estable; un llamador que ve columnas
    privadas no puede saber qué es contractual. **Depende de:** cambios en `describe`, `node-result` y
    `export` de nodo; corpus C06/C07.
12. **Opt-in del modo de proyección en el perfil de edición.** ¿Cómo se vuelve explícita una hoja heredada? (a) La presencia de cualquier
    `outputKey` en la hoja; (b) un indicador `projectionMode` por consulta en la próxima revisión del
    almacén; (c) un modo a nivel de documento. **Recomendación:** (b) un indicador por consulta, con
    documentos heredados que migran a guiados por el diseño y una acción deliberada del autor para optar
    por el nuevo. (a) es tentador, pero un `outputKey` disperso o mezclado vuelve ambigua la palabra
    «explícito», y hoy no hay un editor de salidas de hoja en la GUI. **Por qué importa:** los
    documentos existentes deben conservar su comportamiento; un autor debe poder elegir el esquema
    estable sin un «flag day». **Depende de:** la revisión y migración del almacén, un editor de salidas
    de hoja en la GUI/`serve` y la ruta de aplicación de MADQL.
13. **Vinculación de origen y autorización (implementada).** Un programa nombra sus orígenes; el
    llamador vincula cada nombre a un origen configurado y aporta credenciales. La Etapa 1 implementa
    un archivo de vinculaciones con campos de extremo no secretos (`--bindings`) o los orígenes de un documento
    (`--against`), más modos de credenciales separados: `--store user`, un mapa de servicio o entrada
    de un solo uso. Ningún secreto está en el programa ni en las vinculaciones. **Por qué importa:** el lenguaje
    no puede ejecutarse sin una historia de vinculación y autorización, y no debe requerirse un documento.
    **Depende de:** `run` de la CLI, verificación de origen, el contrato de credenciales.
14. **Ejecución sin documento y el contrato de resultado (implementados).** El ejecutor ejecuta un
    programa sobre los controladores, materializa consultas intermedias en una base de datos SQLite local aislada,
    y devuelve la raíz como columnas ordenadas, filas tipificadas y un recuento de filas
    (`MADQueryResult`). El streaming sigue siendo una optimización. **Por qué importa:** el lenguaje es
    un lenguaje de consultas, no un informe, y su resultado es el contrato del llamador. **Depende de:**
    el ejecutor sin documento, el compilador de consultas, el sobre de resultado de la CLI, T01/T02.
15. **Guardar un programa independiente en un `.mad` (futuro).** Un `.mad` puede recibir la definición
    guardada. Candidatos: un nuevo `mad madql save` que escribe un documento con el grafo y las vinculaciones
    de origen del programa y sin diseño; o una extensión de `apply` que crea un nuevo
    documento. **Dirección recomendada:** `save` después de que exista el perfil de edición; el nodo
    guardado es visible como filas y puede recibir un diseño más adelante. **Por qué importa:** es el
    puente de una consulta independiente a un informe sin hacer obligatorio un documento.
    **Depende de:** escritura y asignación de ids del almacén, nodos con diseño opcional, el perfil de edición,
    `save` de la CLI.

---

## 9. Resumen de traspaso

- **¿Qué datos expone esta consulta?** En el perfil independiente implementado, las salidas explícitas y
  ordenadas del programa; el llamador recibe esas columnas, filas tipificadas y un recuento de filas,
  sin que intervenga ningún documento ni diseño. En el perfil de edición propuesto, las columnas efectivas
  serían el resultado activo-más-requerido de la hoja, que depende del diseño, los enlaces, los grupos
  y los requisitos de los padres; `node-result` (o una exportación de nodo) es la lectura autoritativa, no
  `describe` ni el texto del programa.
- **¿Qué sobrevive a una edición y reaplicación?** En el perfil independiente, una ejecución no deja estado de documento
  que preservar; el texto del programa es la definición, y guardarlo en un `.mad` es una capacidad
  futura. En el perfil de edición propuesto, sobreviven los ids de consulta, las tablas y campos supervivientes, las claves de salida y
  el orden, los diseños y sus vinculaciones de campo, los grupos, los orígenes, los extremos, las credenciales, el papel y
  los metadatos del documento. Una salida eliminada o renombrada que usa un consumidor descendente o un
  diseño del mismo nodo es `E_BINDING`; un campo/tabla eliminado que usa cualquier referencia retenida
  también es `E_BINDING`. Los predicados y enlaces se reemplazan por consulta editada; `sqlSourceText` se
  borra en una consulta cambiada y se preserva en una operación sin efecto.
- **¿Qué más necesitaría MAD antes de la autoría desde un directorio vacío?** El perfil independiente
  implementa la proyección independiente del diseño, la vinculación de origen y la autorización, un
  ejecutor sin documento y el contrato de resultado. Guardar el programa en un `.mad` necesita además
  escritura en el almacén, asignación de ids y nodos con diseño opcional. El perfil de edición de documentos
  existentes sigue propuesto y no depende de esas piezas independientes.

---

## 10. Referencias

- [`docs/developers/sql-entry.md`](sql-entry.html) — el analizador, resolutor,
  compilador, subconjunto admitido y aplicación atómica que este borrador reutiliza y amplía.
- [`docs/developers/data-object.md`](data-object.html) — el contrato de definición,
  esquema y conjunto de resultados; §3 registra los hechos de campo activo y consulta única.
- [Informes de composición](../composition.html) — cada nodo es un informe; la raíz es el
  nodo predeterminado. El contrato de diseño con ámbito de consulta, describe, node-result y
  exportación está en el registro interno `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`docs/developers/data-sources.md`](data-sources.html) — identidad del origen,
  normalización de extremos y la vinculación de credenciales desatendida que adopta la especificación de la CLI.
- [`cli-spec.md`](cli-spec.html) — los contratos de comando, proceso, salida, credenciales, diseño
  y plataforma.
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586` — las entidades del grafo de consulta;
  `MAD/Source/MADQueryFull.m:245-480` — los compiladores de hojas y componedores;
  `MAD/Source/MADQueryActiveQueryFields.m:37-97` — la regla de campo activo;
  `MAD/Source/MADOperationRefresh.m:384-451` — los campos requeridos que un padre impone a una hoja.
- `MAD/MADTests/MADQuerySelectExpressionTests.m` — los casos de campo activo de elementos/enlaces/grupos;
  `MAD/MADTests/MADQueryFullTests.m` — el orden de alias generados y el contrato de consulta activa
  vacía; `MAD/MADTests/RptqStoreContextTests.m` — las claves de salida y la revinculación anidada;
  `MAD/MADTests/MADReportExporterTests.m` — las proyecciones de nodo y las proyecciones estrechas.
