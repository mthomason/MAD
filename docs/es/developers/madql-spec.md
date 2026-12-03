---
layout: default
title: "MADQL (borrador)"
description: "Un borrador de trabajo del texto propuesto de definición de consultas: gramática, semántica, forma canónica y preservación del documento."
lang: es-419
---

# MADQL (borrador)

**Borrador — no distribuido.** Este es un núcleo candidato para revisión de diseño, no un lenguaje
publicado, y ningún binario distribuido lo analiza. `MUST` y `MUST NOT` son requisitos para un host
que reclama el núcleo propuesto; `SHOULD` marca una recomendación cuya infracción debe documentar la
implementación. La línea base es `master` en `a84df882f` (motor 9.1, compilación
`r5260`). El complemento [`cli-spec.md`](cli-spec.html) es responsable de los comandos, el contrato del proceso,
las credenciales, las envolturas de salida y los adaptadores de plataforma; este archivo es responsable del programa,
su gramática, su semántica estática, su texto canónico y su asignación al grafo de consulta
del documento. Ninguna parte de MADQL está distribuida: §2 registra hechos del motor distribuido que restringen
el lenguaje, y toda regla de gramática y comportamiento fuera de §2 está propuesta. Los ejemplos de aceptación
son especificaciones para pruebas futuras, no evidencia sobre un binario publicado.

---

## 1. Qué es MADQL y qué no es

MADQL es una proyección textual del grafo de consulta que ya almacena un documento `.mad`. Un
programa denota una edición de ese grafo: qué orígenes leen las consultas, qué tablas y
consultas ascendentes alimentan cada consulta, cómo se unen, qué filtros se aplican, qué nodo es la
raíz y (para una consulta componedora) qué columnas de salida publica. No denota el
diseño del informe, los extremos de conexión, las credenciales, las filas materializadas ni los
metadatos del documento.

| Asunto | Responsable |
| --- | --- |
| Gramática del programa, espacios de nombres, texto canónico, asignación al grafo de consulta, reglas de preservación | este archivo |
| Comandos, argumentos, flujos, estado de salida, envolturas JSON, credenciales, vinculaciones, intercambio de diseño, adaptadores de plataforma | [`cli-spec.md`](cli-spec.html) |
| Traducir un `SELECT` pegado en una consulta | [`docs/developers/sql-entry.md`](sql-entry.html) |
| Formato del documento y del almacén, identidad de fila de consulta, filas de diseño | [la especificación del formato `.mad`](../README.html) y `MAD/Source/rptq/store/MADStoreSchema.m` |

Se derivan tres consecuencias, y gobiernan el resto de este archivo.

1. **Un programa edita; no crea un documento.** El núcleo 1 requiere un documento base y
   conserva su pertenencia de consultas e identidad de raíz. Crear un documento es una operación de la CLI.
   Asignar un nuevo id de consulta es un perfil posterior (§8).
2. **Un programa nunca lleva un secreto ni un extremo.** Una declaración de origen vincula un
   símbolo local del programa a una fila `RptqDatabase` existente por su identificador del almacén. No
   lleva host, puerto, base de datos, nombre de usuario, contraseña ni cadena de conexión. Esos son
   estado del documento y de tiempo de ejecución.
3. **Un programa nunca lleva un diseño.** Las identidades de campo, secciones, elementos y sus
   vinculaciones se preservan con la edición, no se expresan en ella. El intercambio de diseño es la §7 de la
   especificación de la CLI, no esta.

### 1.1 Dos perfiles

| Capacidad | Perfil inicial: editar un documento existente | Perfil objetivo: autoría independiente del diseño |
| --- | --- | --- |
| Documento base | Obligatorio; la pertenencia de consultas y la raíz son las de la base | Puede crear consultas y orígenes |
| Proyección de hoja | Guiada por el diseño; se escribe `SELECT *` | Salidas de hoja explícitas y ordenadas |
| Salidas componedoras | `field AS key` explícito | `field AS key` explícito |
| Grupos y agregación | Preservados, no expresados | Expresados y editados |
| Diseño | Preservado; no expresado | Puede autorarse por separado |
| Esquema de resultado | Depende del diseño, enlaces, grupos y consumidores del documento | Definido por el programa |

El perfil inicial es el núcleo 1. El perfil objetivo es la meta a más largo plazo: una consulta
independiente del diseño y de múltiples orígenes que pueda autorarse desde texto sin que un diseño de informe
decida sus columnas. La proyección de hoja explícita y ordenada es la característica decisiva del perfil objetivo;
sigue abierta (decisión 1 de §8), no se asume.

El compilador de entrada SQL existente se reutiliza para el cuerpo `SELECT`, pero no para su
política de reemplazo de la consulta. La entrada SQL elimina y recrea la consulta y puede dejar huérfanas referencias
de diseño; MADQL debe preservar la identidad de campo y rechazar una edición que dejaría huérfana una
referencia de diseño, grupo o padre (véase §6.3). Los dos son compatibles en sintaxis y
distintos en preservación.

---

## 2. Qué puede representar el documento

Esta sección es la parte de la especificación que no es cuestión de gusto. Registra el
almacén y el compilador distribuidos; el lenguaje se construye alrededor de ellos.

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
Esa es la decisión 1 de §8; el núcleo 1 no la asume.

#### 2.2.1 Qué significa `SELECT *`

Bajo el perfil inicial, guiado por el diseño, `SELECT *` **no** es «todas las columnas» de SQL. Significa
«esta hoja no declara ninguna proyección; el documento decide las columnas en tiempo de ejecución». Los
elementos de datos, elementos de agregado, elementos de código de barras, enlaces, grupos y consumidores descendentes
del documento aportan los campos activos; el compilador de hoja los ordena por el alias generado. Si ninguno de ellos hace referencia a un campo, la hoja
no tiene campos activos: la actualización compila un SELECT vacío y falla con «Empty query while
using only active fields». La forma de todos los campos es una vista previa del diseñador, no el resultado de la
actualización. Por lo tanto, una hoja sin campos de diseño y sin referencias de enlace, grupo o consumidor descendente no puede producir un resultado, en lugar de devolver
todas las columnas del esquema.

Bajo el perfil objetivo, de proyección explícita, hay que dar a `SELECT *` un significado distinto
o prohibirlo. Si se conserva, significa todos los campos de todas las entradas declaradas en un orden que
define el perfil objetivo; ese orden debe especificarse antes de entregar el modo (por
ejemplo, orden de entrada y luego de esquema, o índices de salida explícitos). Si el orden
no se define, `*` se prohíbe y el programa lista cada salida explícitamente. El compilador
respeta la proyección, así que una hoja sin campos de diseño sigue devolviendo esas columnas. La
primera está más cerca de SQL; la segunda no es ambigua. Esto forma parte de la decisión 1.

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

## 3. El programa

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

Las columnas en tiempo de ejecución de las hojas no las especifica este programa: son los campos que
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
| Proyección de hoja independiente del diseño | Fuera del perfil | Perfil objetivo; las salidas de hoja explícitas y ordenadas siguen siendo la decisión 1 |
| Un alias de tabla libre (`Invoice AS i`) | `E_UNREPRESENTABLE` | Los alias se calculan |
| `GROUP BY`, `ORDER BY`, agregación | `E_SYNTAX` | Los grupos poseen secciones del informe; un perfil posterior |
| Uniones `NATURAL`, `CROSS`, `EQUI` | `E_UNREPRESENTABLE` en un documento; `E_SYNTAX` en un programa | La forma de un solo par del generador no encaja |
| `OR`, `IN`, `LIKE`, `BETWEEN`, funciones, subconsultas, `NOT` | `E_SYNTAX` | No es representable en el modelo de predicados |
| `DISTINCT`, `LIMIT` | `E_SYNTAX` | No se almacenan; la aplicación posee su límite de resultados |
| Extremos, credenciales, cadenas de conexión | n/a | Estado de la CLI y del documento |
| Diseño, secciones, elementos | n/a | Especificación de la CLI §7 |

---

## 4. Sintaxis concreta

Convención EBNF: terminales entre comillas; coma para secuencia; `|` para elección; `{}` cero o más;
`[]` opcional. El símbolo inicial consume toda la entrada. Los tokens léxicos siguientes son atómicos.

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

## 5. Semántica estática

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

## 6. Serialización, aplicación y preservación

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

---

## 7. Corpus de aceptación

Los ids siguientes son nombres de prueba estables. Cada fila nombra una mutación o fixture y el resultado
observable. `L01`–`L12` revisan el corpus original; `L13`–`L21` añaden los casos que la revisión encontró
faltantes.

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
| L23 | Una hoja del perfil objetivo con salidas explícitas y ordenadas | El núcleo 1 la rechaza por estar fuera del perfil; es la primera prueba cuando la decisión 1 selecciona el modo de proyección explícita |

El corpus se ejecuta en la misma revisión del motor en Linux, Windows, macOS nativo y la acción
de iOS cuando existe. Una compilación que solo analiza no es conforme: debe aplicar, guardar,
reabrir y preservar el diseño (§6.3). La matriz de plataformas y las comprobaciones de binario instalado
están en [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Decisiones antes de llamar al lenguaje 1.0

Estas son decisiones de producto genuinas, no de redacción. Cada una nombra las alternativas y una
recomendación; el mantenedor decide.

1. **La proyección de una hoja.** (a) Mantener el SELECT guiado por el diseño y `SELECT *` para el perfil
   inicial (sin cambio en el almacén; núcleo 1). En este modo `SELECT *` significa «sin proyección
   almacenada; el diseño decide», y una hoja sin campos activos falla en lugar de
   devolver todas las columnas. (b) Hacer que el compilador de hojas respete el `outputKey`/`outputIndex`
   existente en cada campo para el perfil objetivo, para que una hoja pueda declarar una proyección ordenada
   e independiente del diseño (sin columna nueva; un cambio en el compilador y en la escritura del almacén).
   Bajo (b), `SELECT *` debería significar todos los campos de entrada declarados en el orden
   del documento, o bien prohibirse en favor de salidas explícitas. **Recomendación:** (a) para 1.0;
   revisar (b) cuando un llamador sin interfaz deba definir las columnas de una hoja sin crear un
   diseño. Esta es la mayor restricción única del borrador, y la forma de `SELECT *`
   cambia de significado entre los dos modos.
2. **Creación y asignación de ids.** El núcleo 1 prohíbe consultas nuevas y orígenes nuevos. Añadir un
   nodo requiere un id de consulta, un diseño predeterminado y posiblemente un origen. **Recomendación:** un
   perfil de creación separado que solo añada consultas; los orígenes siguen siendo una operación de la CLI/`serve`
   porque requieren una conexión activa y la importación del esquema.
3. **Agrupación y grupos de presentación.** El núcleo 1 conserva los grupos. Un perfil posterior puede añadir
   `GROUP BY`/`ORDER BY`, asignándolos a `RptqQueryGroup` y creando secciones de grupo como hace el
   compilador de entrada SQL. **Recomendación:** añadirlo después de que la ruta de aplicación pueda crear y
   eliminar secciones sin dejar huérfanos elementos.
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

---

## 9. Referencias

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
  `MAD/Source/MADQueryActiveQueryFields.m:37-97` — la regla de campo activo.
