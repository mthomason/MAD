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

## 0. Intención de diseño e historia

La primera propuesta de MADQL, antes de la revisión del motor, comenzaba con un modelo relacional limpio:
cada consulta —hoja o componedora— tenía un esquema de salida nombrado y ordenado; una hoja era un `SELECT`
con proyecciones y alias explícitos; una consulta componedora leía las salidas de otros nodos.
El motor distribuido no almacena eso para una hoja. El `SELECT` de una hoja es el conjunto de campos que sus
elementos de diseño, enlaces, grupos y consumidores descendentes requieren, ordenados por el alias generado;
el compilador de hojas ignora `outputKey` y `outputIndex`. La reescritura conservó la intención de edición del grafo y
de preservación, y trasladó la proyección de hoja al perfil objetivo.

| Capacidad en la primera propuesta | Estado en este borrador | Por qué |
| --- | --- | --- |
| Proyección y alias de hoja explícitos | Aplazados; decisión 1 abierta | El compilador de hojas no tiene una proyección almacenada que respetar |
| Esquema de salida ordenado en cada consulta | En parte: componedora sí, hoja no | `outputKey`/`outputIndex` solo los respeta el compilador de componedoras |
| Predicados | Incluidos | El modelo de predicados admite comparaciones AND planas |
| Grupos y ordenación | Preservados, no expresados | Los grupos también poseen secciones del informe; acoplamiento con el diseño |
| Creación y asignación de ids | Aplazadas al perfil objetivo | El núcleo 1 edita un documento existente |
| Texto nativo de entrada SQL | No es una entrada semántica; se preserva la procedencia | El grafo compilado es la consulta; `sqlSourceText` es procedencia |
| Nodos fuera del cierre de la raíz | Incluidos | Cada nodo de una composición es un informe |
| Intercambio de diseño | Separado (especificación de la CLI §7) | El diseño no es texto de consulta |

La meta a largo plazo no cambia: definir una consulta de múltiples orígenes que pueda entenderse y usarse
sin un diseño de informe. El perfil objetivo (§1.1) y la decisión 1 (§8) la llevan.

---

## 1. Qué es MADQL y qué no es

MADQL es una proyección textual del grafo de consulta que ya almacena un documento `.mad`. Un
programa denota una edición de ese grafo: qué orígenes leen las consultas, qué tablas y
consultas ascendentes alimentan cada consulta, cómo se unen, qué filtros se aplican, qué nodo es la
raíz y qué columnas de salida publica (una consulta componedora siempre; una hoja en el perfil
objetivo). No denota el diseño del informe, los extremos de conexión, las credenciales, las filas
materializadas ni los metadatos del documento.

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
| Documento base | Obligatorio; la pertenencia de consultas y la raíz son las de la base | Puede crear consultas; los orígenes siguen siendo una operación de la CLI/`serve` |
| Proyección de hoja | Guiada por el diseño; se escribe `SELECT *` | Salidas de hoja explícitas y ordenadas |
| Salidas componedoras | `field AS key` explícito | `field AS key` explícito |
| Grupos y agregación | Preservados, no expresados | Expresados y editados |
| Diseño | Preservado; no expresado | Puede autorarse por separado |
| Esquema de resultado | Depende del diseño, enlaces, grupos y consumidores del documento | Definido por el programa |
| Esquema público | Todo el resultado activo-más-requerido | Solo las salidas; los campos privados no son direccionables |
| Claves de unión | Cualquier campo de esquema que requiera un padre | Debe ser una salida, o una clave oculta declarada (decisión 1 y §2.2.5) |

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
no se define, `*` se prohíbe y el programa lista cada salida explícitamente. La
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

Recomendación: A para el objetivo, con B solo si un informe real necesita ocultar una clave de unión. C es el perfil inicial. Los documentos existentes conservan C a menos que el autor opte por A o B.

Ambos diseños exigen claves de salida únicas y un orden de `outputIndex` total y sin
duplicados. El `orderedOutputFieldsWithError:` actual solo comprueba que exista una clave no
vacía; un compilador objetivo también debe rechazar claves duplicadas e índices duplicados o
con huecos.

El autor opta por declarar las salidas ordenadas de la consulta (un futuro editor de salidas en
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

Los ids siguientes son nombres de prueba estables. Cada fila nombra una mutación o fixture y el resultado
observable. `L01`–`L12` revisan el corpus original; `L13`–`L23` añaden los casos que la revisión encontró
faltantes.

**Base.** Las filas L son pruebas de aceptación propuestas; L12, L16–L18 y L21–L22 también afirman comportamiento fijado por pruebas existentes. Las filas C dicen explícitamente si el comportamiento esperado es actual o propuesto. Evidencia existente:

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
| L23 | Una hoja del perfil objetivo con salidas explícitas y ordenadas | El núcleo 1 la rechaza por estar fuera del perfil; es la primera prueba cuando la decisión 1 selecciona el modo de proyección explícita |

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

El corpus se ejecuta en la misma revisión del motor en Linux, Windows, macOS nativo y la acción
de iOS cuando existe. Una compilación que solo analiza no es conforme: debe aplicar, guardar,
reabrir y preservar el diseño (§6.3). La matriz de plataformas y las comprobaciones de binario instalado
están en [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Decisiones antes de llamar al lenguaje 1.0

Estas son decisiones de producto genuinas, no de redacción. Cada una nombra las alternativas y una
recomendación; el mantenedor decide. Las decisiones de las que más directamente depende una
implementación 1.0:

| Decisión | Dirección recomendada | Por qué importa | Depende de |
| --- | --- | --- | --- |
| 1. Proyección de hoja | Guiada por el diseño para 1.0; salidas explícitas y ordenadas para el perfil objetivo | Es la diferencia entre un resultado dependiente del documento y un esquema público estable | Compilador de hojas, resolutor de padres, `describe`/`node-result`, corpus |
| 2. Creación e ids | Perfil de creación separado | Necesario antes de que un autor de directorio vacío pueda ejecutar | Inserción/asignación de ids del almacén, diseño predeterminado para nodos nuevos |
| 3. Agrupación | Perfil posterior | Los grupos existentes deben seguir siendo expresables con el tiempo | Creación/eliminación de secciones sin elementos huérfanos |
| 5. Procedencia de la entrada SQL | Borrar `sqlSourceText` cuando cambia el grafo | Mantiene honesta la pestaña «As entered» | Diferenciador de aplicación, interfaz del editor |
| 11. Superficie del esquema público | Solo las salidas del informe para una hoja explícita | Un llamador debe saber qué es público | `describe`, `node-result`, exportación |
| 12. Opt-in del modo de proyección | Indicador de modo por consulta en la próxima revisión del almacén | Los documentos heredados deben conservar su comportamiento; optar por el nuevo debe ser deliberado | Revisión/migración del almacén, editor de salidas de la GUI/serve, aplicación |

1. **La proyección de una hoja.** (a) Mantener el SELECT guiado por el diseño y `SELECT *` para el perfil
   inicial (sin cambio en el almacén; núcleo 1). En este modo `SELECT *` significa «sin proyección
   almacenada; el diseño decide», y una hoja sin campos activos falla en lugar de
   devolver todas las columnas. (b) Hacer que el compilador de hojas respete el `outputKey`/`outputIndex`
   existente en cada campo para el perfil objetivo, para que una hoja pueda declarar una proyección ordenada
   e independiente del diseño (sin columna nueva; un cambio en el compilador y en la escritura del almacén).
   Bajo (b), el esquema público son las salidas ordenadas; los campos privados para diseño, uniones,
   grupos y predicados aún pueden seleccionarse. `SELECT *` significa entonces cada campo de cada
   entrada declarada en un orden definido (recomendado: orden de entrada y luego de esquema), o se
   prohíbe en favor de una lista de salida explícita. **Recomendación:** (a) para 1.0; (b) como objetivo,
   con las opciones público/privado y de clave de unión de §2.2.5. Esta es la mayor restricción única del
   borrador, y la forma de `SELECT *` cambia de significado entre los dos modos.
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
11. **La superficie del esquema público.** Para una consulta de proyección explícita, `describe --query` y
    `node-result --query` deberían informar solo las salidas; los campos privados siguen visibles
    mediante `layout-model` y el informe renderizado. La alternativa es informar cada
    columna materializada con un marcador `public`/`private`. **Recomendación:** solo las salidas para
    la lectura predeterminada, con un diagnóstico `includePrivate` opcional si hace falta. **Por qué
    importa:** el punto del perfil objetivo es un esquema público estable; un llamador que ve columnas
    privadas no puede saber qué es contractual. **Depende de:** cambios en `describe`, `node-result` y
    `export` de nodo; corpus C06/C07.
12. **Opt-in del modo de proyección.** ¿Cómo se vuelve explícita una hoja? (a) La presencia de cualquier
    `outputKey` en la hoja; (b) un indicador `projectionMode` por consulta en la próxima revisión del
    almacén; (c) un modo a nivel de documento. **Recomendación:** (b) un indicador por consulta, con
    documentos heredados que migran a guiados por el diseño y una acción deliberada del autor para optar
    por el nuevo. (a) es tentador, pero un `outputKey` disperso o mezclado vuelve ambigua la palabra
    «explícito», y hoy no hay un editor de salidas de hoja en la GUI. **Por qué importa:** los
    documentos existentes deben conservar su comportamiento; un autor debe poder elegir el esquema
    estable sin un «flag day». **Depende de:** la revisión y migración del almacén, un editor de salidas
    de hoja en la GUI/`serve` y la ruta de aplicación de MADQL.

---

## 9. Resumen de traspaso

- **¿Qué datos expone esta consulta?** En el perfil inicial, las columnas efectivas son el resultado
  activo-más-requerido de la hoja, que depende del diseño, los enlaces, los grupos y los requisitos de
  los padres; `node-result` (o una exportación de nodo) es la lectura autoritativa, no `describe` ni
  el texto del programa. En el perfil objetivo, el esquema público es la lista de salida ordenada;
  los campos privados seleccionados para diseño, uniones, grupos o predicados no son direccionables
  por un consumidor.
- **¿Qué sobrevive a una edición y reaplicación?** Ids de consulta, tablas y campos supervivientes,
  claves de salida y orden, diseños y sus vinculaciones de campo, grupos, orígenes, extremos,
  credenciales, papel y metadatos del documento. Una salida eliminada o renombrada que usa un
  consumidor descendente o un diseño del mismo nodo es `E_BINDING`; un campo/tabla eliminado que usa
  cualquier referencia retenida también es `E_BINDING`. Los predicados y enlaces se reemplazan por
  consulta editada; `sqlSourceText` se borra en una consulta cambiada y se preserva en una operación
  sin efecto. La caché no forma parte de la edición.
- **¿Qué más necesitaría MAD antes de la autoría desde un directorio vacío?** La creación de documentos
  y la asignación de ids de consulta, las definiciones de origen con captura de esquema, el
  aprovisionamiento de credenciales, la autoría de diseño y grupos o el intercambio de diseño, y un
  opt-in deliberado del modo de proyección. El texto de MADQL no suministra nada de eso; las superficies
  de creación, credenciales y diseño de la CLI sí.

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
