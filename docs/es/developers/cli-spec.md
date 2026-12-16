---
layout: default
title: "La interfaz del comando `mad` (borrador)"
description: "El registro de diseño y el estado de los hitos del contrato de comandos sin interfaz `mad`: descubrimiento, escenarios, diseño, credenciales y viabilidad por plataforma."
lang: es-419
---

# La interfaz del comando `mad` (borrador)

**Estado (master, 2026-12-16).** El master actual (después de la versión v0.8.0) implementa la Etapa 1, la Etapa 2 y la Etapa 3C de la CLI, incluida la superficie de comandos basada en registro, credenciales y fijaciones de generación, MADQL independiente (`run`/`check`/`plan` y los alias `madql`), persistencia y autoría modernas de documentos MADQL de revisión 5 (`madql save`/`emit`/`apply` y `check --for-save`), la capacidad de contenedor `madql-definition`, parámetros tipados de documento en `refresh`/`export` e identidad de parámetros en el recibo versión 2. El perfil de edición heredado `MADQL 1;` sigue siendo el límite acotado de documentos existentes. Los trabajos, el shell y MCP siguen en la Etapa 3; el adaptador de iOS sigue propuesto. La última versión pública estable, **v0.8.0** (etiqueta `v0.8.0`, motor 9.1 r5164), es anterior a estas adiciones de las Etapas 1/2/3C y a MADQL: distribuye los ocho comandos originales (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`) y el protocolo de composición de `serve`, pero no los comandos de las Etapas 1/2, MADQL, la autoría de una sola ejecución ni la CLI nativa de macOS. La superficie de comandos, las opciones y la salida distribuidas se documentan en [`cli.md`](cli.html); el lenguaje MADQL, la persistencia de revisión 5 y el límite heredado están en [`madql-spec.md`](madql-spec.html). La tabla siguiente registra el estado de los hitos en el master; el texto de propuesta que sigue se conserva como registro de diseño, con las afirmaciones superadas marcadas en línea.

| Hito | Estado | Qué se distribuye en el master |
|---|---|---|
| M1a descubrimiento y operación | **Distribuido** | adiciones de `version`, JSON de `inspect`/`describe`/`query`/`refresh`/`result`, credenciales, fijaciones de `result` y generación |
| M1b MADQL independiente | **Distribuido** | `run`/`check`/`plan` (alias `madql`), `sources list/show/test/schema`, `demo`; gramática candidato 2 y parámetros tipados |
| M1b texto de consulta de documentos existentes | **Distribuido** | `madql emit`, `madql apply`, `madql save`, `check --for-save`; persistencia moderna de revisión 5 y perfil de edición estrecho heredado (véase [`cli.md`](cli.html) §3.12) |
| M2 autoría por texto | **Distribuido** | `create`, `madql save/emit/apply`, `layout emit/init/check/apply/verify/preview/kinds`, `labels extract/check`, `sources capture/compare/check/apply`, `diff`, `compose init/check/build` |
| M3 CLI nativa de macOS | **Distribuido** | `Mac/build.sh --cli`, `--install-cli DIR`, el binario en `MAD Designer.app` |
| M3 adaptador de iOS | Propuesto | acción de documento de App Intent / Atajos (Etapa 3 o posterior) |
| Credenciales | **Distribuido** | perfiles, vinculaciones, Llavero, Administrador de credenciales, Secret Service (Linux), mapas de servicio, entrada de un solo uso, fijación de extremo; `--credentials USER:PASS` en texto plano eliminado en el master |
| Generaciones | **Distribuido** | recibos `generation.json` versiones 1/2, `--generation`, `--cached`, `--max-age-seconds`; resumen de declaración de parámetros y huella de valor con clave para documentos MADQL parametrizados |
| Anulaciones de extremo en la actualización | **Distribuido** | `--source`/`--host`/`--port`/`--database` describen una conexión desechable; `--param`/`--params` vinculan parámetros declarados en documentos MADQL modernos; las credenciales guardadas siguen fallando cerrado ante una divergencia de extremo |
| Diseño, composición, trabajos, shell, MCP | **Parcialmente distribuido** | `layout`, `compose`, `labels`, `sources` y `diff` se distribuyen; `job`, `shell` y `mcp` son de la Etapa 3 |

**Etapa 3C (implementada en el master).** Los programas MADQL modernos candidato 2 persisten en la revisión 5 del almacén con tablas normalizadas `RptqMADQL*`, texto canónico/resumen verificado e identidades de puente estables; los repositorios que los contienen declaran las capacidades de contenedor 1.1 `madql-definition` y `query-composition`. `madql save|emit|apply`, `check --for-save`, los parámetros de documento en `refresh`/`export` y las ramas MADQL de `describe`/`query`/`validate` están implementados. El perfil de edición heredado `MADQL 1;` no cambia y sigue siendo el límite acotado. Las generaciones parametrizadas usan el recibo versión 2; la publicación y las lecturas fijadas/en caché verifican el resumen de declaración y la huella de valor HMAC con clave sin almacenar valores de tiempo de ejecución en texto plano.

Las mediciones de §1, §8 y §12 describen la línea base anterior a la Etapa 1 (`a84df882f`), cuyo `CLI/Source` es idéntico a la etiqueta estable `v0.8.0`. Donde dicen que no existen una CLI nativa de macOS, una ejecución MADQL independiente, salida JSON ni autoría de una sola ejecución, las sustituyen la tabla de estado anterior, las notas superadas en línea y [`cli.md`](cli.html). El texto de la propuesta no se reescribe.

Cada afirmación a continuación está marcada como **Distribuido**, **Propuesto** o **Abierto**; las notas **Superado** marcan texto de propuesta original que el master actual implementó de otra forma o más tarde de lo previsto, y las etiquetas **Línea base** marcan evidencia anterior a la Etapa 1.

- **Distribuido** significa que el código fuente del master actual o una ejecución de un binario del master actual lo hace. Salvo que se indique lo contrario, no describe la versión estable `v0.8.0`, anterior a la Etapa 1 y la Etapa 2.
- **Propuesto** es un requisito que este borrador impondría a un hito con nombre (§10; normalmente la primera versión utilizable). Salvo que esté marcado como superado, no está implementado en el master actual ni en ninguna versión (por ejemplo, los trabajos, el shell y MCP de la Etapa 3, y el adaptador de iOS).
- **Abierto** es una decisión de producto o de diseño que debe tomar el mantenedor; las entradas registran dónde resolvió el master actual la decisión.
- **Superado** marca texto de propuesta histórico conservado para el registro de diseño; la nota indica qué implementa en su lugar el master actual (y, cuando procede, qué sigue haciendo la versión estable `v0.8.0`).

La interfaz se mide contra los trabajos que un llamador sin interfaz debe terminar: un script o una
tarea de compilación que abre, edita, ejecuta e inspecciona un informe sin la aplicación. Esa premisa
no cambia los comandos distribuidos; fija los trabajos contra los que se mide la interfaz.

---

**Adiciones de Stage 3D.** Los documentos con consultas compuestas (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), funciones escalares, `CAST` o `%` escriben versión de lenguaje 2 y declaran `madql-extended` (listada por `mad capabilities`); los programas base siguen en versión 1 con `madql-definition`. `mad credentials template DOC` deriva los mismos identificadores de origen usados por la actualización del documento (incluidos los símbolos de origen MADQL almacenados) y acepta opciones explícitas `--transport`, `--server-name`, `--trust` y `--ca` como `credentials add`. Las sobrescrituras de transporte o extremo por invocación en `mad refresh` siguen siendo solo de sesión y nunca publican una generación.

## 1. Lo que existe hoy

**Línea base histórica.** Las secciones §1, §8 y §12 registran la CLI de ocho comandos medida en `a84df882f`; el `CLI/Source` de ese commit coincide con la etiqueta estable `v0.8.0`. La superficie basada en registro del master actual está documentada en [`cli.md`](cli.html); las afirmaciones de abajo según las cuales no existen salida JSON, CLI nativa de macOS, ejecución MADQL independiente ni autoría de una sola ejecución quedan superadas por la tabla de estado anterior.

### 1.1 El binario de una sola ejecución

En la línea base, `mad <command> [options] <document.mad>` despachaba ocho comandos
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
`MADCLI.m`). El comando era el primer argumento posicional; el segundo era el documento. Las
opciones se aceptaban antes o después del comando, se aceptaba la forma `--name=value`, y toda
opción `--` desconocida era un error de uso (`MADCLI.m:118-252` en la línea base). El master
actual analiza los comandos mediante el registro en
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m);
la ruta registrada más larga es el comando, las opciones toman `--name value` o `--name=value`,
`--` termina las opciones, las opciones escalares repetidas son errores y `--json` selecciona la
envoltura de §5.3.

| Comando | Comportamiento de la **línea base** (`a84df882f`, mismo código CLI que `v0.8.0`) | Salida legible por máquina entonces |
| --- | --- | --- |
| `inspect` | Lee solo el contenedor: formato, miembros, generador, almacén, WAL, miniatura, recuentos de secciones y elementos, huella de la caché. | Solo texto. |
| `schema` | Imprime el esquema capturado de cada `RptqDatabase` del documento, sin conexión. Una composición imprime el esquema de cada origen por turno. | Solo texto. |
| `query` | Imprime el SQL que genera la `mainQuery` del documento. En una composición, esto resuelve la consulta de origen predeterminada, no la raíz compuesta (§1.4). | Solo texto. |
| `refresh` | Abre, conecta, ejecuta la actualización (compuesta u ordinaria), prepara un resultado y lo publica. | Un resumen en stderr; código de salida 4 ante cualquier fallo de actualización. |
| `export` | Actualiza el documento y luego escribe el formato seleccionado mediante `MADReportExporterRegistry`. | Bytes a stdout o a `--out`; código 4 si falla la actualización, 5 si falla la exportación. |
| `write` | Reabre el documento sin interfaz y lo escribe como una copia `.mad`. No lo edita. | Un resumen en stderr; código 5 si falla. |
| `serve` | El proceso JSON delimitado por saltos de línea que se describe en §1.3. Era la única superficie de autoría en la línea base. | Una respuesta JSON por solicitud en stdout. |
| `version` | Imprime la identidad del motor; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` y `capabilities`. | JSON con `--json`. |

**En el master actual (Etapa 2):** cada comando es una entrada del registro con las opciones
globales, la envoltura JSON y el vocabulario de salida de §5.2; `inspect`, `schema`, `describe`,
`query`, `validate`, `refresh`, `result`, `export` y `write` admiten todos `--json`; `describe` e
`inspect --json` exponen el grafo y las salidas; la selección de nodo usa un segundo operando
`NODE` o `--query`/`--root`; `query` informa `mode` (`refresh` o `preview`); `refresh --json`
informa `attempt` y `available`; `result` y `export --cached`/`--generation` leen la caché
publicada sin conexión; `version --json` añade `appVersion`, `commandContractVersion` 2,
`madqlVersions` `[1]` y los tokens de capacidad de las Etapas 1/2. `serve` ya no es la única
superficie de autoría; los comandos de autoría de una sola ejecución se documentan en
[`cli.md`](cli.html) §3.10.

**Orden de datos frente a orden renderizado.** Un resultado de datos — `node-result`, CSV,
JSON y la lectura de `mad result` — está en el orden de alias de columna compilado de la
consulta (`MADQuerySelectExpressionActiveFields.m`), porque ese mismo orden es el SQL generado
y el esquema de la caché de filas. Un informe renderizado sigue en cambio el orden de elementos
del diseño. Ambos son independientes y pueden no coincidir: las filas de datos de la fixture
Sales son `amount, id, label`, mientras que su tabla renderizada es `id, label, amount`. Este
es el contrato distribuido, registrado en `CLI/Tests/run-sales-first-report-tests.sh`.
`mad run` independiente sigue su orden explícito de salida, y `madql save` genera su diseño de
tabla predeterminado en ese orden. **Actualización de la Etapa 3C:** un documento moderno de
revisión 5 persiste salidas públicas ordenadas explícitas, así que sus columnas de resultado
siguen el orden de la proyección escrita; una hoja guardada heredada `MADQL 1;` sigue siendo
`amount, id, label` como su orden compilado de campos activos mientras su diseño generado es
`id, label, amount`.

En la línea base, los códigos de salida estaban en [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 éxito,
1 uso, 2 documento ilegible, 3 base de datos inalcanzable (solo los métodos de conexión de serve),
4 fallo de actualización o consulta de una sola ejecución, 5 fallo de exportación o escritura. El `refresh`
de una sola ejecución informaba *todo* fallo de actualización como 4, incluidas una credencial ausente y un servidor
inalcanzable (`CLI/Source/MADCLIRefresh.m` en `v0.8.0`); la ruta de una sola ejecución no usaba el código 3.
**Superado en el master:** el despachador del registro usa el vocabulario de salida más amplio de
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h):
0–9, 10 para `diff --exit-code` y 130 para cancelación (§5.2). Los códigos 6, 7 y 8 están
asignados, no reservados. `serve` conserva sus códigos de error de línea base 0–5 en sus
objetos de error JSON.

En la línea base `mad export` siempre actualizaba primero, así que no había forma de renderizar
la caché publicada anterior sin contactar el origen (`CLI/Source/MADCLIExport.m` en `v0.8.0`).
Eso importaba en §4.4. **Superado en el master:** `mad export --cached` y `--generation`
renderizan la caché publicada sin conectar, y `mad result` la lee sin conexión; la búsqueda del
exportador vive ahora en
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m).

### 1.2 La caché es externa, preparada y publicada

Una actualización no sobrescribe la tabla activa en el mismo lugar. `beginRefreshResultWithError:`
abre una nueva generación de preparación y `publishPendingResultWithError:` la convierte en el
resultado publicado solo en su punto de confirmación
([`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)). Una actualización
fallida deja utilizable el resultado publicado anterior; una actualización exitosa con cero filas
publica el resultado preparado (que puede estar vacío) y reemplaza el anterior. El directorio de caché
tiene como clave la ruta canónica del
documento ([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)),
así que un documento escrito en una ruta nueva empieza sin caché.

### 1.3 `mad serve` es la interfaz de sesión distribuida

`mad serve` lee una solicitud JSON por línea y escribe una respuesta por línea. Es el
contrato que usa el shell WPF de Windows; [`docs/developers/build/windows.md`](build/windows.html)
§6d registra la forma de transmisión y la tabla de métodos, y
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) lo ejercita de extremo a extremo. Los
métodos se agrupan en siete grupos (el grupo de recuperación es una adición del master; la
línea base tenía seis):

| Grupo | Métodos **distribuidos** |
| --- | --- |
| Sesión | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Recuperación | `recovery-list`, `recovery-checkpoint`, `recovery-discard`, `recovery-close`, `recovery-recover`, `recovery-adopt` (añadidos en el master) |
| Conexión | `test-connection`, `connection`, `apply-connection` (opcional `query`) |
| Definición de consultas | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Diseño | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Composición | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Datos y salida | `refresh` (opcional `rows`, `credentials`, `sourceCredentials`), `node-result` (opcional `query`, `summary`), `export` (opcional `path`, `query`, `generation`), `write` |

`export` trata una `generation` proporcionada como una identidad revisada, no como una pista: debe ser una cadena no vacía que nombre la generación del nodo solicitado, y un token no disponible o de otro nodo falla sin cambiar datos ni destino. Una clave omitida conserva la semántica normal de exportación. Las exportaciones a archivo se preparan junto al destino y se mueven a su lugar solo al tener éxito.

Las constantes de método están en [`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) y
el despachador en `MADCLIServe.m:4386-4505`. Las operaciones que hay detrás son las mismas
fábricas y ayudantes de `MADSQLQueryDocument` que llaman los diseñadores de Mac y Windows; `add-table`
refleja `-addSchemaTableToQuery:`, `apply-sql` ejecuta `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`, y `layout-model` lee el diseño con ámbito de
consulta que edita el Diseñador. El borrador original subestimó que **un agente ya podía
realizar autoría sustantiva mediante el binario `mad` de la línea base, hablando el JSON de
`serve`.** **Superado en el master:** las mismas operaciones del motor también son accesibles
mediante comandos de autoría de una sola ejecución (`create`, `madql save`/`emit`/`apply`,
`layout ...`, `labels ...`, `sources ...`, `compose ...`, `diff`), documentados en
[`cli.md`](cli.html) §3.10; `serve` sigue siendo el límite de sesión de larga duración de las
apps y añade el ciclo de vida de recuperación y campos de generación.

`mad serve` tiene estado: `create` y `create-empty` escriben el documento inicial, y a partir de
ahí cada mutación edita el documento abierto; nada vuelve a llegar al disco hasta `write`. Un
llamador que edita en un proceso y luego ejecuta un verbo de una sola ejecución en otro debe ejecutar `write`
primero.

**Dónde cada interfaz se vuelve suficiente.** En la línea base, `mad serve` era suficiente para
cada paso de autoría y los verbos de una sola ejecución no. M1a hizo suficientes el
descubrimiento, la actualización/resultado, las credenciales y la inspección de diseño desde el
shell sin añadir autoría. M1b añadió la edición de consultas MADQL. M2 añadió la creación de
una sola ejecución, la aplicación de diseño y las comodidades de composición. §4.1 recorre el
mismo ejemplo de Chinook en cada punto; la tabla de hitos está en §10. **Superado en el
master:** los verbos de una sola ejecución M1a/M1b/M2 están implementados en la Etapa 1/2
dentro del perfil de edición, y la ejecución MADQL independiente está implementada de forma
experimental; `mad serve` sigue siendo el límite de sesión de larga duración para las apps y
ediciones incrementales. La narrativa original de hitos se conserva.

### 1.4 Brechas de descubrimiento y salida de la línea base

Las viñetas registran los límites de la línea base (`a84df882f` / `v0.8.0`); cada una cierra con
el estado del master actual:

- **Línea base:** `version --json` no tenía versión de contrato de comandos ni de lenguaje.
  **Superado en el master:** `version --json` informa `commandContractVersion` 2,
  `madqlVersions` `[1]`, `appVersion` y tokens de capacidad, incluidos `madql-standalone-1`,
  `madql-core-1`, `inspect-json`, `result`, `credentials-v2`, `row-output`, `localization` y
  `generation-pin`.
- **Línea base:** solo `version` respetaba `--json`; otros comandos aceptaban la opción y la
  ignoraban. **Superado en el master:** todos los comandos respetan `--json` con la envoltura
  de §5.3 salvo `help`, `completion` y `serve`, que rechazan `--json` con `E_USAGE` (`help`
  escribe texto, `completion` escribe un script y `serve` posee stdout para su protocolo de
  sesión), y `version`, que escribe su objeto de identidad directo en lugar de una envoltura
  (véase §5.3).
- **Línea base:** `inspect` informaba recuentos del contenedor, no el grafo de consulta, la
  lista de orígenes, las salidas ni el diseño. **Superado en el master:** `inspect --json`
  informa el tipo de documento, la raíz, cada consulta con indicadores/nombre/controlador/extremo
  de hoja/`endpointSHA256`/entradas de composición/claves de salida, recuentos de sección y
  elemento y disponibilidad de caché; el diseño se lee mediante `describe`/`layout emit`.
- **Línea base:** `schema` imprimía los esquemas de origen pero no qué consulta usa qué origen.
  **Superado en el master:** `schema --json` informa los esquemas capturados, mientras que
  `describe --json` informa controlador, tablas, campos, columnas, claves de salida y metadatos
  de consulta de un nodo; `inspect --json` lista la pertenencia de consultas.
- **Línea base:** `query` en una composición imprimía el SQL de la primera consulta de origen
  (verificado en `Samples/Reports/Chinook-Composition.mad`); el `query` de `serve` respondía
  `""` para una raíz compuesta, y ninguno informaba la definición de la raíz. **Superado en el
  master:** `query` acepta un nodo (`NODE`, `--query` o `--root`), imprime `inputs` y `graph` de
  un nodo componedor (su `sql` está vacío) e informa `mode` (`refresh` o `preview`, este último
  con `--preview`).
- **Línea base:** `refresh` no tenía recuento de filas legible por máquina, tiempo transcurrido
  ni objeto de origen fallido. **Superado en el master:** `refresh --json` informa `attempt`
  (`status`, `rowCount`, `elapsed`), `available` (`generation`, `rowCount`, `publishedAt`),
  `published` y, en caso de fallo, un objeto de error que nombra el origen y la fase; véase
  [`cli.md`](cli.html) §3.3.
- **Línea base:** `export` no podía seleccionar un nodo; el `export` de `serve` sí. **Superado
  en el master:** `export` acepta un nodo, `--cached` o `--generation` para renderizar un
  resultado publicado sin conectar, y las mismas anulaciones de extremo solo de sesión que
  `refresh`.
- **Línea base:** `write` copiaba un documento y no podía guardar ediciones hechas por otro
  proceso. **Master actual:** `write` sigue siendo una copia de ida y vuelta y no guarda
  ediciones de otro proceso; las ediciones de una sola ejecución se escriben en un documento
  nuevo mediante `madql apply`, `layout apply`, `sources apply`, `compose build` y `create` (no
  se ofrece edición en el mismo lugar).

La guía pública de la CLI, [`docs/developers/cli.md`](cli.html) §1, solía decir que la CLI «no
diseña documentos». Eso era falso para `mad serve` ya en la línea base y es falso para los
comandos de autoría de una sola ejecución del master actual; la guía publicada distingue los
verbos de informe de los comandos de autoría y `serve`. Este borrador sigue siendo el registro
de diseño y el contrato futuro para las etapas restantes.

---

## 2. Lo que este borrador cambia y lo que no

**Nota de estado.** El master actual implementó el único motor de autoría, los miembros de descubrimiento aditivo y la mayor parte de la superficie de una sola ejecución en la Etapa 1/2, pero no todos los detalles de compatibilidad siguientes; las notas en línea indican las diferencias y la versión estable `v0.8.0` es anterior a estos cambios.

**Propuesto, la regla central.** La interfaz de comandos tiene un motor de autoría y tres frentes:

1. los verbos de una sola ejecución distribuidos, sin cambios donde funcionan;
2. el protocolo JSON `mad serve` distribuido, documentado como la superficie de máquina estable;
3. nuevos verbos de una sola ejecución que proyectan las mismas operaciones del motor en una forma cómoda
   para el shell: `mad madql` para el grafo de consulta, `mad layout` para el intercambio de diseño, `mad create` para
   la creación y `mad credentials` para ejecuciones desatendidas.

Ningún verbo nuevo puede contener una segunda implementación de una edición de consulta, una mutación de diseño, un guardado,
una actualización ni una exportación. Cada uno debe llamar a la misma función del motor que llama `serve`. Donde un
manejador de `serve` actualmente posee lógica en línea, esa lógica se traslada a un punto de entrada compartido del motor
y ambos frentes lo llaman.

**Superado / implementado en el master:** el despachador compartido basado en registro y los comandos de una sola ejecución (`create`, `madql`, `layout`, `labels`, `sources`, `compose`, `diff`, credenciales) están implementados; `mad credentials` se distribuyó como perfiles nativos/mapas de servicio/entrada de un solo uso en lugar de la vinculación basada en archivo esbozada en §4.4. El texto original de la regla se conserva.

**Propuesto, compatibilidad — superado en el master.** El borrador conservó el analizador
permisivo heredado de los ocho comandos de línea base y aplicó las reglas estrictas de §5 solo
a los comandos nuevos. La Etapa 1/2 sustituyó el analizador heredado por el único analizador
de registro: todos los comandos, incluidos los siete verbos de informe originales, rechazan
ahora las opciones escalares repetidas, las opciones desconocidas y los valores faltantes como
errores de uso, aceptan `--` para terminar las opciones e informan el vocabulario de salida de
§5.2. Siguen aceptando `--name=value`, `--format` y `--out` donde se documenta (con alias
`-o`/`-f`), pero `--credentials USER:PASS` en texto plano se eliminó en el master. La versión
estable `v0.8.0` sigue teniendo el antiguo analizador permisivo.

**Propuesto, descubrimiento aditivo — implementado en el master.** `mad version --json` informa
`commandContractVersion` 2 (el borrador preveía 1), `madqlVersions` `[1]`, `appVersion` y los
tokens de capacidad, incluido `madql-core-1`. El JSON siguiente es la propuesta temprana de
versión 1 y se conserva como historial; un motor más antiguo omite los miembros.

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion` versiona el contrato de comandos y salida de este archivo, no el
motor ni el formato del documento. `madqlVersions` nombra las versiones del programa que esta compilación puede
analizar; `madql-core-1` anuncia que las comprobaciones y ediciones obligatorias de MADQL pasan el corpus
de `madql-spec.md` §7. El token de versión en un programa es del lenguaje, no del motor.

**Abierto — resuelto en el master.** En `version --json`, el arreglo de capacidades existente
lleva tokens de lenguaje (`madql-standalone-1`, `madql-core-1`) junto a `madqlVersions`;
`grammarProfiles` lo emite `mad capabilities --json`, no `version --json`, y lista `standalone-1`
y `document-1`; `parameters` allí informa la compatibilidad con parámetros declarados. La recomendación de
línea base de mantener el arreglo y añadir `madql-core-1` allí, en lugar de introducir un objeto
`languages` separado, es lo que se distribuyó. **Etapa 3C:** el arreglo de capacidades también
lleva `madql-definition` junto a `query-composition` cuando la compilación entiende documentos de
revisión 5.

**No objetivos.** Este borrador no añade un segundo lenguaje de consultas (MADQL está en el archivo
complementario), un segundo compilador SQL (se reutiliza la ruta existente de `MADSQLParser`), un segundo modelo
de diseño (`layout-model` es el modelo), un almacén de credenciales en el motor ni un motor de
federación. No cambia el formato `.mad` ni la revisión del almacén. **Superado en la Etapa 3C:**
el formato `.mad` y la revisión del almacén sí cambiaron para documentos MADQL modernos —
contenedor 1.1 con capacidad `requirements.plist` `madql-definition` (junto a `query-composition`),
revisión 5 del almacén con la extensión normalizada `RptqMADQL*` y recibo versión 2 para
publicaciones parametrizadas. La oración original se conserva como declaración de alcance del
borrador.

---

## 3. La superficie propuesta de una sola ejecución

**Nota de estado.** La mayoría de los comandos de esta superficie se distribuyeron en el master
en la Etapa 1/2 (M1a, M1b y M2), con las diferencias indicadas abajo y documentadas en
[`cli.md`](cli.html). El bloque de sintaxis es la propuesta original, no el conjunto de
opciones distribuido; trátelo como el registro de diseño.

Los comandos nuevos se agrupan por aquello sobre lo que operan. Cada uno es una proyección de un método
`serve` o de una llamada al motor; la asignación está en §3.2.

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

`DOC` y `BASE` son rutas. `PROGRAM` es `-` para la entrada estándar. En `emit`, `--out -` o ningún `--out`
selecciona stdout. Una ruta que contiene espacios es un solo elemento argv; la herramienta no realiza
expansión de glob.

**Distribuido en el master:** los comandos M1a/M1b/M2 están implementados con los conjuntos de
opciones y envolturas de [`cli.md`](cli.html) §3.10. La sintaxis anterior es la propuesta
original; en particular la forma distribuida de `create` es
`NEW (--empty | --driver TOKEN [connection])`, la familia de credenciales usa perfiles
nativos/mapas de servicio y entrada de un solo uso (sin `--credentials-file` ni
`--credentials USER:PASS`), y `madql save` requiere `--bindings` más una instantánea de esquema
o un catálogo en vivo. **Etapa 3C:** `madql save|emit|apply` aceptan programas modernos candidato 2
y persisten/leen/actualizan documentos de revisión 5; `check --for-save` requiere `--bindings`
más `--live` o `--snapshot` y valida tanto programas modernos como heredados; `refresh` y
`export` en vivo aceptan `--param NAME=JSON` repetible y `--params FILE` para documentos MADQL
modernos. `result` y las exportaciones en caché verifican los recibos de generación
parametrizados contra los valores de parámetros efectivos del llamador.

`mad madql run` es el flujo de trabajo independiente: ejecuta el programa contra orígenes
vinculados por el llamador y devuelve un resultado tabular; no se requiere ningún `.mad`.
`mad madql apply` es el flujo de trabajo de edición de documentos existentes: reemplaza
predicados y ordenación en un documento base mientras preserva su diseño, identidades de campo
y estado circundante, y rechaza cambios estructurales (tabla, alias, unión o vinculación de
salida) con `E_UNSUPPORTED` (una proyección de hoja incompleta es `E_UNREPRESENTABLE`).
`--against DOC` en `run` resuelve opcionalmente los nombres de origen a partir de los orígenes
de un documento; no es obligatorio. **Superado en el master:** `madql save` se distribuye como
el puente de un programa independiente a un documento `.mad` nuevo; los programas modernos
candidato 2 persisten como documentos de revisión 5 con salidas públicas explícitas, expresiones,
relaciones `WITH`, uniones, agrupación y parámetros, mientras que los programas heredados
`MADQL 1;` conservan el perfil de edición estrecho. Requiere `--bindings` y una instantánea de
esquema (`--snapshot`) o captura en vivo, rechaza formas no representables con
`E_UNREPRESENTABLE` antes de escribir, y no reemplaza un destino existente (`E_CONFLICT`). El
borrador original trataba `save` como un puente futuro; véase [`cli.md`](cli.html) §3.10–3.12 y
[`madql-spec.md`](madql-spec.html).

### 3.1 Qué hace suficiente cada versión

| Interfaz | Para qué es suficiente | Ejemplo de Chinook |
| --- | --- | --- |
| Hoy: `mad serve` | Cada paso de autoría y operación; los verbos de una sola ejecución solo leen, ejecutan y copian | Crear, añadir tablas y la unión, crear la etiqueta y los campos de datos, actualizar, exportar, guardar |
| Hoy: una sola ejecución | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Leer el documento guardado, actualizarlo, exportar CSV |
| M1a: descubrimiento y operación de una sola ejecución | JSON de `inspect`/`describe`/`query`/`refresh`/`result`, `layout emit`, archivo de credenciales | Descubrir el grafo guardado, actualizar con una vinculación, leer el resultado anterior, emitir el diseño |
| M1b: texto de consulta de una sola ejecución | `mad madql check`/`emit`/`apply` para un grafo existente | Cambiar un predicado o una unión sin tocar el diseño |
| Ejecución independiente (distribuida en el master, experimental) | `mad madql run` con vinculaciones y credenciales; sin `.mad` | Unir billing y ledger sin informe |
| M2: autoría de una sola ejecución | `mad create`, `layout check`/`apply`, verbos de composición, `export --query` | Crear desde un directorio vacío, aplicar una consulta y un diseño, exportar un nodo |

**Estado en el master:** cada fila salvo la línea base original `Today` está implementada (M1a,
M1b, ejecución independiente, M2) o parcialmente en M3 (CLI nativa de macOS distribuida;
adaptador de iOS propuesto). Los trabajos, el shell y MCP de la Etapa 3 siguen sin implementar.
La tabla conserva el plan de hitos.

**M1a no añade una segunda ruta de autoría para diseño o composición.** Esos trabajos ya se ejecutan
mediante `mad serve`; M1a añade descubrimiento, actualización/resultado, credenciales e inspección de diseño.
M1b añade la edición de consultas MADQL. M2 añade `mad create`, `mad layout apply` y comodidades de
composición. M3 añade el binario nativo de macOS (distribuido en el master) y el adaptador de iOS
(todavía propuesto).

### 3.2 Asignación al motor distribuido

| Comando nuevo | Costura **distribuida** que reutilizar | Trabajo nuevo del motor |
| --- | --- | --- |
| `mad create` | `create` de `serve`; `MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | Ninguno más allá de extraer el manejador |
| `mad describe` | `describe` de `serve`; `MADCLIServeColumns` / `MADCLIServeTables` | El describe con ámbito de consulta ya existe |
| `mad inspect --json` | lector de contenedor de `inspect`; `document-info` de `serve`; modelo de lectura `RptqDocument` | Una proyección JSON de las lecturas existentes |
| `mad query --query ID` | `query` de `serve`; `MADQueryFull` | Resolver una consulta seleccionada en lugar de `mainQuery` |
| `mad refresh --json` | `refresh` de `serve`; `MADOperationRefresh` / `MADOperationRefreshComposed` | Un objeto de resultado con recuento de filas y estado del origen |
| `mad result` | `node-result` de `serve`; `MADDocumentDataProtocol` | Leer la caché publicada sin actualizar |
| `mad export --query ID` | `export` de `serve`; `MADReportExporterRegistry` | Solo la plomería de una sola ejecución |
| `mad madql run` | `MADQueryFull` y los controladores de base de datos; sin documento | Un ejecutor sin documento, vinculación/autorización de origen y un objeto de resultado |
| `mad madql check`/`emit`/`apply` | `MADSQLParser`/`MADSQLStatementResolver` para el cuerpo SELECT; grafo `Rptq` para el programa de edición | Un analizador de programas, un emisor, un diferenciador de grafos y una aplicación preparada (véase `madql-spec.md` §2 y §6) |
| `mad madql save` (distribuido en el master, experimental) | Escritura y asignación de ids del almacén; lowering del perfil de edición | Perfil estrecho: una tabla por hoja, todos los campos almacenados proyectados, diseño de tabla generado; rechaza agregados, `GROUP BY`, múltiples ordenaciones y hojas multitabla con `E_UNREPRESENTABLE` |
| `mad layout` | `layout-model` de `serve` y las nueve mutaciones | Un emisor JSON canónico; un aplicador preparado y con comprobación de conflictos |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 y §3.5 | El archivo de vinculación y el verificador de extremos; sin almacén en el motor |

**Superado en el master:** las asignaciones anteriores están implementadas en la Etapa 1/2 salvo
lo indicado; la columna «Trabajo nuevo del motor» registra lo que esperaba la propuesta, no el
trabajo restante. El perfil de edición heredado es compartido por `madql save`, `madql emit`,
`madql apply` y `check --for-save` en
[`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m).
El perfil heredado es deliberadamente estrecho: una hoja lee una tabla y proyecta todos los
campos almacenados (con predicados opcionales y como máximo una ordenación); una consulta
componedora une consultas almacenadas por igualdad, proyecta claves de salida con nombre y
puede tener predicados y como máximo una ordenación. Agregados, `GROUP BY`, múltiples
ordenaciones, hojas multitabla y alias de salida de hoja se rechazan con `E_UNREPRESENTABLE`
antes de escribir ningún byte. El `madql apply` heredado reemplaza solo predicados y ordenación;
los cambios estructurales se rechazan con `E_UNSUPPORTED` y las vinculaciones de campo ausentes
con `E_BINDING`. **Etapa 3C:** los programas modernos candidato 2 usan
`MAD/Source/MADQL/MADQLDocumentPersistence`, `MADQLDocumentAuthoring` y
`MADQLDocumentRefresh` con la extensión del almacén de revisión 5; `save` crea un documento de
contenedor 1.1 de revisión 5, `emit` regenera texto canónico verificado contra el resumen
almacenado, y `apply` preserva la identidad de diseño/campo para ediciones compatibles. Véase
[`cli.md`](cli.html) §3.12 y [`madql-spec.md`](madql-spec.html).

---

## 4. Escenarios

Cada escenario nombra el trabajo, muestra la secuencia **de línea base** registrada en
`a84df882f`/`v0.8.0`, luego la forma **propuesta** de una sola ejecución y, por último, las
brechas registradas en la línea base. Las secuencias de línea base se ejecutaron donde la §12
lo indica. En el master actual los comandos de una sola ejecución M1a/M1b/M2 y MADQL
independiente están implementados de forma experimental (Etapa 1/2) con los límites del perfil
de edición indicados abajo y en [`cli.md`](cli.html); las secuencias propuestas originales se
conservan como registro de diseño, no como afirmación de que no estén implementadas. Los
trabajos, el shell y MCP de la Etapa 3 y el adaptador de iOS siguen sin implementar.

### 4.1 De un directorio vacío a un informe terminado

**Trabajo.** Descubrir el esquema de un origen, crear un informe, definir su consulta, crear un diseño
básico, actualizarlo, inspeccionar el resultado y exportar un informe terminado.

**Distribuido en la línea base.** `mad serve` ya completa este trabajo. La secuencia siguiente está condensada de una
ejecución contra `Samples/Reports/chinook.sqlite3`; los resultados entre corchetes son reales.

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

Las referencias del informe son lo que hace activos los campos. Una tabla de consulta lleva un
`RptqQueryField` por cada campo del esquema, pero el SELECT generado son los campos a los que hacen referencia
los elementos, enlaces y grupos del informe
([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
En la ejecución anterior, los elementos de campo de datos más la unión produjeron cuatro columnas; añadir solo las
tablas habría producido una consulta que el informe no selecciona.

#### 4.1.1 ¿El informe guardado todavía tiene los campos y la colocación diseñados?

Un recuento de filas y un CSV prueban el **resultado de datos**. No prueban el **diseño** guardado. El
diseño se prueba con el modelo de diseño con ámbito de consulta más el recorrido de páginas renderizado, comparados antes
y después de reabrir:

- El modelo de diseño (`layout-model` de `serve`, o `mad layout emit`, distribuido en el master) da cada sección y
  elemento con su vinculación de campo (`field`), sección (`section`), marco (`x`, `y`, `w`, `h`),
  tipografía y tamaño de papel. No necesita conexión.
- `export --format json-report` da el recorrido de páginas:
  `report.pages[].sections[].rows[].lines[]`, con `kind`, `frame` y `text` resuelto de cada línea.
  Prueba que los campos llegaron a la página y se renderizaron. Actualiza, así que necesita un
  origen alcanzable o una caché publicada; en el master `export --cached` renderiza la caché
  publicada sin conectar y `mad result` (o `node-result` en proceso) la lee sin conexión.
- Reabrir el documento escrito en un proceso nuevo y repetir ambos. Los modelos de diseño deberían ser
  idénticos; los recorridos de páginas deberían tener las mismas secciones, marcos y texto. La generación
  de caché puede diferir; comparar el diseño y el informe, no la caché.

Hoy, mediante `serve`, la comprobación es:

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

En una composición, pasar `query` a `layout-model` y usar `export` con `query` y un formato
que tenga ámbito de nodo (`json-report` es solo de raíz en el contrato distribuido). Las afirmaciones son
concretas: el Report Detail todavía tiene la etiqueta "Album List"; los campos de datos todavía se vinculan a
`Album.Title`, `Artist.Name` y `Album.ArtistId`; sus marcos siguen siendo los `x`/`y`/`w`/`h` diseñados;
el recorrido de páginas todavía resuelve el título del álbum y el nombre del artista. En la ejecución de Chinook
esos campos produjeron cuatro columnas y 347 filas; la comprobación de diseño es lo que prueba que las cuatro
columnas siguen colocadas como se diseñaron.

**Propuesto, M1a.** No se requieren verbos de autoría nuevos para este trabajo. `mad serve` sigue siendo la
respuesta de autoría. Añadir `mad describe` y `mad layout emit` para que el descubrimiento y la inspección de diseño
no necesiten una solicitud JSON; M2 añade `mad create`. Dejar la autoría de consulta y diseño a `serve`
hasta que lleguen las superficies de texto.

**Superado en el master:** `mad describe`, `mad layout emit` y `mad create` se distribuyeron
en la Etapa 1/2; las etiquetas M1a/M2 registran el plan original.

**Propuesto, M2.** La canalización solo de texto:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Superado en el master:** esta canalización está implementada dentro del perfil de edición
(por ejemplo `mad create`, `mad describe`, `mad madql apply`, `mad layout apply`, `mad
refresh`, `mad export`). Un programa fuera del perfil de edición (agregados, `GROUP BY`,
múltiples ordenaciones, hoja multitabla) se rechaza con `E_UNREPRESENTABLE` antes de escribir.

**Brechas de línea base y estado en el master.** (a) **Línea base:** la superficie de una
sola ejecución no podía crear ni editar. **Superado en el master** para autoría dentro del
perfil de edición (`create`, `madql save/emit/apply`, `layout
init/emit/check/apply/verify/preview/kinds`, `sources ...`, `labels ...`, `compose
init/check/build`, `diff`); la edición en el mismo lugar del documento de entrada sigue sin
ofrecerse. (b) **Línea base:** `add-element` cubría seis tipos —etiqueta estática, campo de
datos, agregado, imagen, línea, código de barras— y no los tipos de clave de grupo, gráfico,
fórmula, lista de funciones de agregado, espacio en blanco o etiqueta-enlace que declara el
modelo de documento
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
**Master actual:** `layout kinds --json` informa soporte de creación/edición/renderizado para
`static-label`, `line`, `data-field`, `aggregate`, `barcode`, `image` y `group-key`; `formula`,
`chart` y `label-link` son solo de emisión (no se crean, editan, previsualizan ni renderizan), y
los elementos de lista de funciones de agregado y espacio en blanco no están admitidos por el
modelo de intercambio; `serve` `add-element` sigue aceptando solo los seis tipos de la línea
base. (c) El modelo de diseño v1 registra el número `row` de un elemento, pero `layout apply`
asocia los elementos a la primera fila de una sección y no expone un arreglo de filas; añadir
filas a una banda sigue sin admitirse. (d) Sigue sin haber una primitiva de orden Z más allá de
la colocación de secciones y el orden del diseño. (e) **Superado en el master en parte:**
`layout check` valida un modelo sin conexión, `layout verify` recorre una generación publicada e
informa defectos de renderizado como elementos fuera de página o vacíos, y `mad diff --scope
layout` compara diseños por significado; solo `export --format json-report` prueba el recorrido
de páginas renderizado (§7).

**Primera versión o después.** `mad create` y `mad describe` se distribuyeron en la Etapa 1/2.
Los tipos de elemento y la autoría de filas faltantes siguen siendo trabajo futuro en el orden
en que el producto los necesite. Los elementos de gráfico, fórmula y etiqueta-enlace necesitan
contratos de renderizado/edición y superficies de diseñador, no solo un brazo de serve (la
clave de grupo ya se renderiza en el modelo de diseño; fórmula, gráfico y etiqueta-enlace siguen
solo de emisión). No afirmar «paridad de diseño» hasta que pase la prueba de aceptación de la
§7.

### 4.2 Abrir un documento existente, descubrirlo, cambiar una cosa y demostrar que el resto sobrevivió

**Trabajo.** Abrir un `.mad`, descubrir su contenido y capacidades, hacer un cambio dirigido,
guardarlo y verificar que sobrevivió el contenido no relacionado del informe.

**Distribuido en la línea base.** `mad inspect` informa el contenedor; `mad schema` informa el esquema de cada origen;
`mad query` informa una sentencia generada; `mad serve` informa la definición:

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

Un cambio dirigido es una mutación: `set-link-type`, `set-element-content`,
`set-element-geometry`, `add-predicate`/`remove-predicate`, etc. `write` serializa la
sesión activa en una ruta nueva. Luego un llamador reabre el documento nuevo y compara
`document-info`, `query-model` y `layout-model` con los originales.

**Propuesto, M1a.** Añadir `mad inspect --json` y `mad describe --query ID --json` para que los primeros
dos descubrimientos sean de una sola ejecución y sin conexión. Añadir `mad madql emit`/`apply` para ediciones del grafo de
consulta. La tríada de verificación es:

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json` debe informar, no solo realizar, el cambio: nodos añadidos, eliminados
o editados; identidades de campo conservadas; vinculaciones de diseño comprobadas; y las partes del documento que quedaron
intactas. «El comando tuvo éxito» no es prueba de que sobreviviera el contenido no relacionado.

**Superado en el master:** `mad inspect --json`, `mad describe`, `mad query`, `mad result`,
`mad madql emit`/`apply` y `mad layout emit` se distribuyeron en la Etapa 1/2; las opciones y
envolturas distribuidas están en [`cli.md`](cli.html) §3.3 y §3.10. `madql apply --json` informa
`path`, `bytes` y `queries`, no un informe detallado de cambios por nodo/campo; demuestre la
conservación con comparaciones de `mad diff`, `madql emit` y `layout emit`. **Etapa 3C:** los
documentos modernos de revisión 5 admiten ediciones de alias y orden de proyección que preservan
la identidad de campo/diseño; `madql emit` regenera texto canónico a partir de la estructura
almacenada; y `describe`/`query`/`validate` informan `driver: "madql"` con salidas públicas o
texto canónico.

**Propuesto, M2.** `mad layout apply` hace que la mitad del diseño sea editable por texto; hasta entonces, la
mitad del diseño es el `layout-model` de `serve` más sus mutaciones.

**Superado en el master:** `mad layout check` y `mad layout apply` se distribuyeron en la Etapa
2, junto con `layout init`, `layout verify`, `layout preview` y `layout kinds`.

**Brechas de línea base y estado en el master.** En la línea base no había ningún resumen de
contenido ni diff distribuidos; `inspect` no podía responder «¿qué consultas y salidas tiene
este documento?»; `query` no tenía ámbito de consulta en una sola ejecución; y el modelo de
diseño solo estaba disponible mediante `serve`. **Superado en el master:** `mad diff` compara
documentos por significado y `--if-match` fija un resumen SHA-256 en los comandos `apply`
(`E_CONFLICT` ante discrepancia); `inspect --json` informa el grafo, `describe --json` informa
tablas, campos, columnas y claves de salida, y `query` selecciona un nodo e informa `mode`;
`layout emit` escribe el modelo de diseño versionado sin conexión. Un movimiento a una ruta
nueva sigue creando un nuevo espacio de nombres de caché, así que el documento revisado no
tiene filas en caché aunque la base sí
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); la verificación debe
comparar la definición, no la caché.

### 4.3 Construir una composición a partir de informes en conexiones distintas

**Trabajo.** Construir una composición a partir de informes que usan conexiones de base de datos distintas, inspeccionar su
grafo y claves de unión, actualizarla e identificar el origen fallido cuando una conexión no está
disponible.

**Distribuido en la línea base.** La autoría de composición es de `serve`:

1. `create-empty` crea un documento sin origen.
2. `import-child` abre otro `.mad` **sin conexión** e importa su grafo de consulta, esquema y
   diseño; `add-source` es la alternativa que se conecta a un servidor activo e importa su
   esquema.
3. `add-upstream` añade una consulta hija como entrada de la raíz compuesta.
4. `add-link` une las entradas de la raíz; `set-link-type` elige la unión.
5. `set-root-outputs` elige y ordena las columnas de salida de la raíz; cada una se convierte en un
   `outputKey`/`outputIndex` de un campo raíz.
6. `document-info` lista las consultas, sus indicadores de raíz/componedora y la conexión no secreta de cada hoja;
   `query-model` muestra `upstreamQuery`, enlaces y salidas.
7. `refresh` ejecuta cada nodo una vez; `node-result --query N` lee un nodo; `export --query N`
   exporta uno.

Un origen fallido se nombra en el error. Esta es la salida real de importar
`MySQL.employees.mad` en una composición nueva y actualizar sin credenciales:

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

Aportar la credencial y dejar el servidor caído produjo la misma forma:
`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`.
`MADOperationRefreshComposed` rellena `MADOperationRefreshSourceNameKey`,
`...SourceQueryIdentifierKey` y `...SourceConnectionStringKey`, y `serve` los proyecta
([`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Propuesto, M1a.** `mad inspect --json` debe exponer el mismo grafo: tipo de documento, raíz,
`isRoot`/`isComposing`/nombre/id de cada consulta, controlador y extremo de cada hoja (nunca un
secreto), entradas ascendentes de cada consulta componedora, enlaces y salidas ordenadas. `mad refresh
--json` debe devolver el objeto de origen fallido en caso de fallo y el recuento de filas de la raíz en caso de
éxito. `mad result --query N --json` debe leer un nodo sin actualizar.

**Superado en el master:** `inspect --json` informa el grafo (indicadores/nombres de consulta,
extremos de hoja con `endpointSHA256`, entradas de composición, claves de salida, recuentos de
sección/elemento); `refresh --json` informa `attempt`, `available`, `published` y un error que
nombra el origen fallido; `result` selecciona un nodo y lee sin conexión. `describe` y `query`
exponen definiciones a nivel de nodo.

**Propuesto, M2 — implementado de otra forma en el master.** La autoría de composición se
distribuyó como `mad create --empty` y la familia de manifiestos `mad compose init --input
NAME=DOC... --out MANIFEST`, `mad compose check MANIFEST` y `mad compose build MANIFEST --out
NEW` (importaciones, uniones, tipos y salidas sin conexión); no hay comando `mad import` ni
`mad compose input/outputs`. Véase [`cli.md`](cli.html) §3.10.

**Brechas de línea base y estado en el master.** (a) En la línea base no había autoría de
composición ni lectura/exportación por nodo de una sola ejecución. **Superado en el master en
parte:** la autoría de composición existe mediante los comandos de manifiesto
`compose init/check/build` y `create --empty`, y `describe`, `query`, `result` y `export`
seleccionan un nodo. Las ediciones incrementales del grafo (`add-link`, `set-link-type`,
`add-upstream`, `set-root-outputs`) siguen siendo métodos de `serve`; no hay `mad import` ni
`mad compose input/outputs` de una sola ejecución. (b) **Superado en el master:** `inspect
--json` lista cada consulta con su controlador/extremo de hoja y entradas de composición, y
`describe --query` informa tablas, campos, columnas y claves de salida de un nodo; `schema`
solo sigue imprimiendo los esquemas de origen capturados. (c) **Superado en el master:** `mad
query DOC --root` o `--query ID` imprime el SQL de un nodo o `inputs`/`graph` y `mode` de un
nodo componedor. (d) **Superado en el master:** `refresh` y `export` aceptan `--source ID`/
`--source NAME` con `--host`/`--port`/`--database` para una conexión desechable; un documento
con varias hojas de origen debe nombrar una, una hoja que comparte una definición de base de
datos con una hermana se rechaza en vez de redirigirse, las vinculaciones de credenciales
guardadas siguen fallando cerrado ante una divergencia de extremo, y una anulación es una vista
previa solo de sesión (`published: false`). La ambigüedad de la línea base en
`MADCLIApplyConnectionOverrides` (`MADCLI.m:254-301` en `v0.8.0`) ha desaparecido; véase
[`cli.md`](cli.html) §3.3.

### 4.4 Ejecutar un informe guardado de forma desatendida y distinguir cero filas de un fallo

**Trabajo.** Ejecutar un informe guardado usando una vinculación de credenciales establecida, y distinguir una
ejecución exitosa con cero filas de una actualización fallida que dejó intacta una caché anterior.

**Distribuido en la línea base (versión estable v0.8.0).** `mad refresh report.mad --credentials
user:pass` sale con 0 en caso de éxito y 4 ante cualquier fallo; escribe `refreshed N rows in S
s` en stderr. Por lo tanto, un éxito con cero filas imprime `refreshed 0 rows` y sale con 0; un
fallo sale con 4 e imprime el error. Con `--quiet`, se suprime el resumen de éxito y el código
de salida es la única señal. No había un mapa de credenciales por origen en el verbo de una
sola ejecución, así que una composición con dos orígenes autenticados de forma independiente no
podía ejecutarse de forma desatendida con el binario de la línea base; el mapa
`sourceCredentials` de `serve` sí podía.

**En el master actual:** el `--credentials USER:PASS` en texto plano argv se eliminó. Las
contraseñas se aportan mediante un modo de credenciales (`--store user` en
Llavero/Administrador de credenciales/Secret Service, `--credential-map` con
`--credential-dir`, `--prompt`, `--credentials-stdin`, o `--password-stdin` con
`--expect-endpoint`); los perfiles vinculan un extremo normalizado y liberan un secreto solo en
una coincidencia exacta. `refresh --json` informa `attempt`, `available` y `published`;
`mad result` y `mad export --cached`/`--generation` leen la caché publicada sin conexión ni
conexión al origen. Véase [`cli.md`](cli.html) §3.3–3.4.

La garantía de la caché de §1.2 es real: una actualización fallida deja intacto el resultado publicado anterior.
En la línea base `mad export` siempre actualizaba primero, así que la superficie de una sola ejecución no podía
renderizar la caché superviviente tras una actualización fallida. Solo el `node-result` de `serve` leía el
resultado publicado sin actualizar. **Superado en el master:** `mad result` y `mad export --cached`
(o `--generation`) leen el resultado publicado sin conexión, y `refresh --json` informa tanto el
intento como la generación `available` superviviente. Reabrir un documento también carga su
caché publicada bajo la misma ruta; una copia en una ruta nueva no.
**Etapa 3C:** la actualización en vivo de un documento MADQL moderno acepta `--param NAME=JSON`
y `--params FILE` y valida los valores antes de las credenciales o conexiones. Una actualización
parametrizada publica el recibo versión 2 con `parameterDeclarationDigest` y un
`parameterValueFingerprint` con clave; `result`, `export --cached` y las lecturas fijadas
verifican esas identidades contra los valores efectivos del llamador y fallan cerrados con
`E_GENERATION` ante discrepancia o clave ausente. No se almacena ningún valor de parámetro de
tiempo de ejecución en texto plano en el documento, la caché, el recibo ni los registros.

**Propuesto, M1a — implementado en el master con una interfaz de credenciales distinta.**
Las garantías del contrato (credenciales fuera del documento, vinculación de extremo, fallo
cerrado ante discrepancia, sin secreto en argv) se distribuyeron, pero no el archivo de
credenciales `--file FILE` ni la opción `--credentials-file` esbozados abajo. El master actual
usa perfiles de credenciales nativos y mapas de servicio (`--store user`, `--credential-map`
con `--credential-dir`, y entrada de un solo uso) más la familia `mad credentials` (`status`,
`add`, `list`, `check`, `remove`, `link`, `uses`, `rotate`, `enable`, `disable`, `delete`,
`template`). Véase [`cli.md`](cli.html) §3.4 y
[`docs/developers/data-sources.md`](data-sources.html). La propuesta original se conserva:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

El archivo propuesto tenía como clave la ruta absoluta canónica del informe y el id de consulta
del origen, y cada vinculación registraba el extremo normalizado (controlador, host, puerto
efectivo, base de datos y la instancia de SQL Server cuando se usaba). Una credencial se
liberaba solo cuando el extremo efectivo coincidía con el registrado; de lo contrario, la
actualización fallaba antes de conectar, nombraba el origen e imprimía ambos extremos. El
archivo tenía modo 0600 y pertenecía al ejecutor. **Superado en el master:** `--credentials
USER:PASS` se eliminó en lugar de mantenerse por compatibilidad, y la interfaz de
mapa de servicio/perfiles nativos sustituyó al archivo único de credenciales; las reglas de
coincidencia de extremo y fallo cerrado permanecen.

`mad refresh --json` informa tanto el intento como el resultado actualmente disponible para la
consulta seleccionada:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**Nota de implementación:** la envoltura `refresh --json` del master usa `attempt.status` `"ok"`
o `"failed"`, incluye `published` y `commandContractVersion` de nivel superior y, en caso de
fallo, coloca el `error` tipificado en el nivel superior (con el origen fallido); el anidamiento
`attempt.error` y el valor `"succeeded"` en los ejemplos propuestos siguientes no se
distribuyeron. La distinción `attempt`/`available` y el comportamiento de cero filas/fallo están
implementados; la forma exacta está en [`cli.md`](cli.html) §3.3.

#### 4.4.1 Cero filas, fallo y el resultado superviviente

La actualización es de todo el documento; `--query ID` selecciona de qué nodo se informa el resultado
`available` (omitido: la raíz). `attempt` describe solo esta invocación; `available` describe
el último resultado publicado con éxito. Un éxito con cero filas y una actualización fallida difieren en
`ok` y el estado de salida, y en si cambió `available.generation`: `rowCount` por sí solo es
ambiguo, porque cero es un éxito válido y un fallo conserva las filas anteriores.

Actualización exitosa, cero filas:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true` y salida 0; `available.generation` es nueva; `mad result --query 1 --json` lee cero
filas.

Actualización fallida, la caché anterior sobrevive:

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

Salida 4. `available` es la generación exitosa anterior; `mad result --query 1 --json` la lee:

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

El llamador no debe leer `available.rowCount` como el resultado de este intento.
`attempt.error.source` nombra la hoja fallida; el `query` de nivel superior identifica el nodo
cuyo resultado anterior está disponible. Una ruta nueva no tiene `available`; `mad result` da error y nombra
la consulta.

**Brechas de línea base; superadas en el master.** Existen un almacén nativo de credenciales y
una vinculación de extremo por origen (perfiles, Llavero/Administrador de credenciales/Secret
Service, mapas de servicio de solo lectura), y `mad result --query N` / `export --query N` leen
un nodo sin conexión. No hay una opción única `--credentials-file` ni `mad credentials add
--file FILE`; el contrato de credenciales distribuido es el de [`cli.md`](cli.html) §3.4. `mad
credentials add` sigue sin necesitar una conexión: lee los campos almacenados del origen y
normaliza el extremo; cambiar el extremo invalida la vinculación, y `apply --out NEW` produce
una ruta nueva sin vinculación.

**Abierto — resuelto de otra forma en el master.** `mad refresh` y `export` aceptan `--source
ID` más `--host`/`--port`/`--database` como una vista previa con una conexión desechable que
nunca publica ni edita el documento; las credenciales guardadas siguen fijando su extremo
almacenado y fallan cerrado con `endpoint_mismatch`. Los operadores prueban una réplica con
credenciales de un solo uso o un mapa de servicio reprovisionado. Véase [`cli.md`](cli.html)
§3.3.

### 4.5 Ejecutar un programa MADQL independiente contra orígenes configurados

**Trabajo.** Unir dos tablas de sistemas de bases de datos distintos que nunca han aparecido en un
informe. Este es el objetivo de MADQL; no necesita un `.mad`, un grafo de informe ni un diseño.

**Distribuido en el master (experimental).** MADQL independiente está implementado en la
Etapa 1 y distribuido de forma experimental: `mad run` (`madql run`), `check` y `plan` analizan
y ejecutan el programa de §0.1 contra orígenes vinculados por el llamador, y `mad demo` crea un
ejemplo local de dos orígenes. La propuesta original de invocación siguiente se conserva; las
credenciales distribuidas usan un modo de credenciales en lugar de `--credentials-file`.

El programa es el ejemplo de §0.1 en `madql-spec.md`; `billing` se vincula a un origen MySQL y
`ledger` a PostgreSQL. El llamador aporta vinculaciones no secretas y un archivo de credenciales
separado:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

La invocación distribuida se documenta en [`cli.md`](cli.html) §3.2; usa el mismo archivo
`--bindings` más un modo de credenciales (`--store user`, `--credential-map` con
`--credential-dir`, `--prompt`, `--credentials-stdin` o `--password-stdin` con
`--expect-endpoint`) en lugar de `--credentials-file`.

El archivo de vinculaciones contiene solo los campos de controlador y extremo; las credenciales quedan fuera de él y
fuera del programa. Una vinculación ausente o no verificada es un fallo de validación (salida
6); un origen que no puede conectar o rechaza una credencial es un fallo de ejecución (salida
4). `--against report.mad` resuelve opcionalmente los nombres a partir de los orígenes de un
documento; el texto del programa no cambia. **Superado en el master:** `mad madql save` se
distribuye como el puente que guarda un programa en un documento `.mad` nuevo; los programas
modernos candidato 2 persisten como documentos de revisión 5 con texto canónico/resumen
verificado e identidades de puente, mientras que los programas heredados `MADQL 1;` conservan
el perfil de edición. Requiere `--bindings` más una instantánea de esquema o captura en
vivo, rechaza programas no representables con `E_UNREPRESENTABLE` y un destino existente con
`E_CONFLICT`, y genera un diseño de tabla. Ya no es trabajo futuro;
véase [`cli.md`](cli.html) §3.10–3.12 y [`madql-spec.md`](madql-spec.html). **Etapa 3C:**
`refresh`/`export` independientes y de documento aceptan parámetros tipados declarados (`--param`
`NAME=JSON`, `--params FILE`) validados antes de las conexiones; los documentos parametrizados
usan el recibo de generación versión 2 con un resumen de declaración y una huella de valor HMAC
con clave.

**Resultado esperado.** El llamador recibe las columnas ordenadas del programa, filas tipificadas y un recuento
de filas, no un informe renderizado:

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

**Nota de implementación:** la envoltura distribuida añade `commandContractVersion`,
`returned`, `truncated` y campos de columna `key`/`encoding`; véase [`cli.md`](cli.html) §3.2
para la salida real. La forma anterior es la intención de diseño (columnas ordenadas, filas
tipificadas, recuento de filas).

`--format csv` y `--format text` escriben la misma tabla; `--out` la escribe en un archivo. El
resultado es una tabla, no un `.mad`: `apply` es el flujo de trabajo de edición separado, que toma
`--against BASE --out NEW` y preserva el diseño, los grupos, los orígenes y los metadatos de la base.

**Estado.** Este flujo de trabajo y los perfiles de documento se distribuyeron en el master:
los programas independientes tienen proyección independiente del diseño y un ejecutor sin
documento; los programas modernos candidato 2 persisten como documentos de revisión 5 con filas
de definición normalizadas, texto canónico/resumen, identidades de puente estables y parámetros
tipados; el perfil de edición heredado `MADQL 1;` sigue siendo el subconjunto estrecho
representable descrito en [`cli.md`](cli.html) §3.12 y [`madql-spec.md`](madql-spec.html). El
párrafo de dependencia se conserva como el registro de planificación original; la secuencia de
hitos de §10 por lo demás no cambia.

---

## 5. El contrato del shell y la automatización

### 5.1 Invocación

**Estado en el master.** Las reglas de invocación siguientes están implementadas por el
analizador basado en registro
([`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m))
para todos los comandos, incluidos los siete verbos de informe originales; la excepción es la
nota de compatibilidad de §2 (las antiguas reglas permisivas no se conservaron en el master).
`help` escribe texto, `completion` escribe un script y `serve` posee stdout para su protocolo de
sesión; los tres rechazan `--json` con `E_USAGE`. La versión estable `v0.8.0` es anterior a este
analizador.

**Propuesto.** La gramática es `mad <command> [<subcommand>] [options] [operands]`.

- `mad help`, `mad help <command>`, `mad help <command> <subcommand>` y
  `mad <command> --help` escriben el uso en stdout y salen con 0. Un error de uso escribe un mensaje
  breve en stderr y sale con 1.
- `--` termina el análisis de opciones. Todo lo que sigue es un operando.
- Una opción repetida en un comando nuevo es un error de uso. Un valor faltante para una opción es un
  error de uso, no un valor predeterminado silencioso. Una opción desconocida es un error de uso.
- `-` significa la entrada estándar para `PROGRAM` y la salida estándar para `--out` donde el comando
  lo define. Nunca es un archivo llamado `-`.
- Los operandos de archivo se toman literalmente; la herramienta no realiza expansión de glob.

**Superado en el master:** el analizador permisivo heredado no se conservó; el único analizador
de registro aplica las reglas anteriores (incluidos errores por opción repetida, valor faltante
y opción desconocida, y `--`) a todos los comandos. La línea base estable `v0.8.0` conserva el
analizador permisivo heredado.

### 5.2 Flujos y estado de salida

**Distribuido en el master.** Los resultados van a stdout; el progreso, las advertencias y los
diagnósticos van a stderr. `--quiet` suprime el stderr informativo pero nunca un error.
`--verbose` añade detalle al stderr y nunca a stdout. Los comandos no preguntan de forma
implícita; la opción explícita de credenciales `--prompt` lee un usuario y una contraseña oculta
del terminal, y `--non-interactive` rechaza las preguntas antes de cualquier E/S. La entrada
redirigida de un solo uso está admitida. Esta convención y el único analizador están
implementados en
[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m)
y
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m).

| Salida del proceso | Significado | Se aplica a |
| --- | --- | --- |
| 0 | Éxito, incluido un resultado exitoso con cero filas | todos los comandos |
| 1 | Error de uso o de invocación | todos los comandos |
| 2 | Programa, archivo de vinculaciones, base o documento ilegible; contenedor `.mad` incorrecto | todos los comandos |
| 3 | Reservado para la semántica de métodos de `serve`; no lo usa un proceso de una sola ejecución | errores JSON de `serve` |
| 4 | Fallo de origen, credencial, consulta, límite, tiempo de espera, resultado ausente, generación obsoleta o fijación de generación | refresh, export, run, result, etc. |
| 5 | Fallo de salida, exportación o escritura | todo comando con salida |
| 6 | Validación, semántica no admitida o conflicto de vinculación | check, validate, autoría, apply |
| 7 | Conflicto, incluido un destino existente o un `--if-match` obsoleto | create, save, apply, `--no-clobber` |
| 8 | Denegado (`E_DENIED`) | todos los comandos |
| 9 | Fallo interno (`E_INTERNAL`) | todos los comandos |
| 10 | Los documentos difieren (`diff --exit-code`) | `diff` |
| 130 | Cancelado, incluida SIGINT | todos los comandos |

**Superado en el master:** el borrador reservaba los códigos 6 y 7 como propuestos y decía que
la enumeración distribuida terminaba en 5. La Etapa 1/2 asigna 6 validación, 7 conflicto, 8
denegado, 9 fallo interno, 10 diferencia y 130 cancelado en cada invocación, incluidos los
siete verbos de informe originales, mediante
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h).
La versión estable `v0.8.0` solo tiene 0–5. `error.code` JSON de `serve` conserva el vocabulario
de línea base 0–5 y su significado (1 uso, 2 documento incorrecto, 3 base de datos inalcanzable,
4 consulta/actualización, 5 exportación/escritura) y es un vocabulario separado de las salidas
de proceso. El inventario de comandos lo genera el registro (`mad capabilities --json`, `mad
contract --json`), no la lista de línea base de §12.

### 5.3 Salida JSON

**Distribuido en el master.** Con `--json`, un comando escribe exactamente un objeto JSON UTF-8
seguido de un único LF en stdout y nada más; los diagnósticos se quedan en stderr. Una envoltura
de éxito fusiona los campos de cuerpo del comando:
`{"ok":true,"command":"...","commandContractVersion":2,"..."}`; un fallo añade un error
tipificado: `{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...",
"message":"...","..."}}`. El analizador también emite esa envoltura de fallo para errores de
análisis cuando `--json` aparece antes de cualquier `--`; junto a ella solo se escriben las
líneas humanas de stderr. `help` escribe texto, `completion` escribe un script y `serve` posee
stdout para su protocolo de sesión; los tres rechazan `--json` con `E_USAGE`. Los objetos de error pueden incluir `code`, `reason`, `phase`, `message`, `messageId`, `arguments`,
`retryable`, `queryId`, `source`, `field`, `element` (el identificador numérico del elemento
afectado, cuando se aplica una única dependencia de fórmula o elemento), `publication` y un
span UTF-8 de base cero con fin exclusivo (`startByte`/`endByte`). Los secretos nunca aparecen
en ninguna salida. La propuesta
original permitía que un fallo previo al comando escribiera solo stderr; el analizador
distribuido proporciona la envoltura JSON de fallo siempre que se solicitó `--json`.

`version --json` es el único comando cuyo JSON no es una envoltura `ok`: conserva su objeto de
identidad distribuido y añade `appVersion`, `commandContractVersion` 2, `madqlVersions` `[1]`,
`capabilities` y los tokens de las Etapas 1/2.

**`check --json` (implementado en el master).** `check` escribe una envoltura con `level`,
`documentChecks`, `diagnostics`, `warnings`, `checksPerformed` y `checksPending`; con
`--for-save` (que requiere `--snapshot FILE` o `--live`, y un `--bindings FILE` explícito) añade
`saveable`, `saveDiagnostics` y `save-profile` a `checksPerformed`. Para un programa moderno
candidato 2, el verificador/vinculador compartido valida contra la instantánea suministrada (sin
conexión; rechaza las opciones AUTH, `--live` y TLS) o el catálogo en vivo; un programa sin una
tabla de origen física vinculada se rechaza con `E_UNREPRESENTABLE` (`missing_source`) y un
programa no válido/no guardable sale con 6 y `saveable: false`. Para un programa heredado
`MADQL 1;`, la comprobación de representabilidad del perfil de edición requiere un esquema
capturado (una instantánea o captura en vivo) y se aplican las reglas estrechas anteriores; los
`--param`/`--params` heredados se rechazan con `E_UNSUPPORTED`. `--live` y `--snapshot` son
mutuamente excluyentes, y el modo instantánea es sin conexión. El ejemplo de la propuesta
original era:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` es `grammar`, `graph` o `document` según lo comprobado; `documentChecks` es `pending`,
`passed` o `failed`. Un diagnóstico tiene `code`, `message`, `query` opcional (el símbolo de
consulta) y `span` (`startByte`/`endByte`, base cero, desplazamientos UTF-8 con fin exclusivo); un
diagnóstico solo de documento omite el span. Los secretos nunca aparecen en ninguna salida.

El orden de las claves no forma parte del contrato. Los consumidores analizan el objeto, no sus bytes.

### 5.4 Archivos, sobrescritura e interrupción

**Distribuido.** `export` y `write` escriben en `--out` y pueden reemplazar un archivo existente;
en el master `export`, `result` y `write` también aceptan `--no-clobber`, que falla con salida 7
si el destino existe.

**Distribuido en el master.** Los comandos nuevos nunca sobrescriben:

- `mad create DOC` falla con el código 7 si `DOC` existe.
- Las salidas de documento e intercambio (`madql save`, `madql apply`, `layout init`, `layout
  apply`, `labels ...`, `sources capture/compare/check/apply`, `compose init/build`, `layout
  preview`) requieren que el destino no exista; no se proporciona edición en el mismo lugar. Un
  llamador que quiera reemplazo en el mismo lugar escribe un archivo nuevo y reemplaza el
  antiguo por sí mismo. `madql apply` y `layout apply` también rechazan `--out` igual a la
  entrada. Las salidas de texto/modelo de solo lectura `madql emit` y `layout emit` reemplazan
  un archivo de salida existente cuando `--out` nombra uno, como `export` y `write`.
- Las salidas se preparan junto al destino como `<destination>.tmp-<UUID>` (la escritura
  interna del documento de `madql apply` usa un archivo hermano `.mad-apply-<UUID>.mad`), se
  vacían y se publican sin reemplazo: POSIX usa `link(2)` exclusivo y luego elimina el nombre de
  preparación; Windows usa `MoveFileExW` sin `MOVEFILE_REPLACE_EXISTING`. Si un escritor
  competidor crea el destino primero, el comando falla con el código 7 y deja intacto al
  competidor. El borrador nombró `renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`; el
  mecanismo distribuido tiene la misma garantía sin reemplazo.
- Ante cualquier fallo o interrupción antes del punto de confirmación, el destino queda intacto y
  la ruta de preparación se elimina cuando el proceso aún puede ejecutar la limpieza. Un
  `SIGKILL` puede dejar el identificable `<destination>.tmp-<UUID>` (o
  `.mad-apply-<UUID>.mad`/`.mad-export-<UUID>.part`, este último usado por `export` antes de su
  paso de reemplazo) junto al destino en lugar de medio documento.
- `mad madql apply` y `mad layout apply` no actualizan. El documento nuevo no tiene caché
  hasta que se ejecuta `mad refresh`, porque la caché tiene como clave la ruta canónica. Para un
  documento moderno de revisión 5, apply prepara el archivo nuevo, valida la relectura
  (definición, texto canónico/resumen y consistencia de puente/diseño) y preserva la cabecera
  1.1 del contenedor y el registro de requisitos; un guardado solo de diseño preserva la
  extensión de revisión 5 y el resumen de definición.

### 5.5 Diagnósticos y códigos estables

**Propuesto, implementado en el master con un vocabulario más amplio.** El borrador cerró un
conjunto central para `commandContractVersion` 1: `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`,
`E_INPUT`, `E_OUTPUT`; el diseño añade `E_LAYOUT` y las credenciales añaden `E_CREDENTIAL` y
`E_SOURCE`. El master actual usa `commandContractVersion` 2. La superficie MADQL/checker
([`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h))
define `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`,
`E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`, `E_UNREPRESENTABLE`, `E_UNSUPPORTED`,
`E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`, `E_CANCELLED` y `E_INTERNAL`; los comandos de
CLI y autoría usan además `E_USAGE`, `E_CONFLICT`, `E_SNAPSHOT`, `E_LAYOUT`, `E_DENIED`,
`E_GENERATION`, `E_STALE`, `E_NO_RESULT`, `E_DELIVERY` y `E_QUERY`. Añadir o reutilizar un
código de diagnóstico es un cambio de versión de contrato; cambiar el significado de un código
es un cambio incompatible. El mensaje humano es para una persona y puede cambiar. El código es
para un script y no puede cambiar. Los secretos nunca aparecen en la salida.

**Categorías de diagnóstico de la Etapa 3C.** Los fallos de integridad del almacén de revisión 5
elevan `MADStoreErrorInvalidMADQLDefinition` en `MADStoreErrorDomain` con un `reason` en userInfo
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, errores de
referencia colgante/ciclo/mapeo de puente); una revisión futura del almacén eleva
`MADStoreErrorUnsupportedVersion`, y los fallos de capacidad del contenedor usan
`MADFileFormatErrorDomain` (capacidad requerida ausente/mal formada/desconocida). Las superficies
de CLI informan de fallos de parámetros como `E_BINDING` (`missing_parameter`,
`unknown_parameter`, `duplicate_parameter`, `invalid_parameter_binding`), `E_TYPE`
(`type_mismatch`, `null_not_allowed`) o `E_UNREPRESENTABLE` (`numeric_loss`, `integer_overflow`);
los rechazos de diseño de apply moderno son `E_UNREPRESENTABLE` (`removed_field_referenced`,
`incompatible_type_change`, `ambiguous_output_mapping`) con identificadores de
elemento/grupo/fórmula dependientes y un `element` numérico opcional cuando se aplica una única
dependencia de fórmula; los rechazos de vinculación/sintaxis/reescritura de fórmulas son
`E_UNSUPPORTED` (`formula_syntax`, `formula_unresolved_reference`, `formula_scope_unknown`,
`formula_rewrite_unrepresentable`, `formula_rewrite_conflict`, `formula_object_missing`) que
llevan el `element` de la fórmula afectada; los rechazos estructurales/de origen son
`E_UNSUPPORTED` (`source_binding_change`, `structural_change`, `not_madql_document`); los
fallos de recibo/identidad de parámetros son `E_GENERATION` y los fallos de definición
obsoleta/antigüedad son `E_STALE`. El `apply` moderno reescribe las referencias a salidas
renombradas simultáneamente a partir de los tokens originales de cada fórmula en el ámbito de
consulta al que pertenece, preservando la ortografía de los tokens, los literales, los
comentarios, los rótulos y los metadatos no afectados; los elementos de fórmula son solo de
emisión y esta compilación no los evalúa ni los renderiza. La vinculación de la caché SQLite es
exacta o rechaza: los valores de punto flotante no finitos, el cero negativo en columnas de punto
flotante tipadas (la afinidad `REAL`/`NUMERIC` de SQLite normaliza su signo), los enteros no
integrales o fuera de rango, incluido el desbordamiento sin signo, los decimales exactos mal
formados o fuera de rango, el texto que no se puede codificar como UTF-8 y los blobs demasiado
grandes fallan con `E_UNREPRESENTABLE` antes de la vinculación, mientras que el texto con NUL
incrustado, el texto vacío, los blobs de cero bytes y el `NULL` de SQL siguen siendo distintos;
una actualización fallida después de algunas filas no publica nada (`published: false`) y
preserva la generación anterior. Estas categorías no cambian los significados de códigos
existentes.

---

## 6. Descubrimiento y salida legible por máquina

**Distribuido en el master (Etapa 1/2/3C).** La superficie de descubrimiento es:

- `mad inspect [--json]`: datos del contenedor (formato, miembros, almacén, WAL, miniatura),
  tipo de documento (`standard`/`composed`), id de raíz, cada consulta con
  `isRoot`/`isComposing`/nombre/id, controlador, extremo no secreto y `endpointSHA256` de cada
  hoja, `inputs` y `outputKeys` de cada consulta componedora, recuentos de sección/elemento y
  disponibilidad de caché. Para un documento MADQL de revisión 5 enumera las filas puente de
  consulta almacenadas. Nunca conecta ni reescribe el archivo; el diseño en sí se lee mediante
  `describe`/`layout emit`.
- `mad describe [NODE] [--query ID|--root] [--json]`: token de controlador, `columns` (`key`,
  `name`, `table`, `type`), `tables` (nombre y campos), `outputKeys` y metadatos de consulta. Sin
  selección se describe la consulta predeterminada/principal del documento; una hoja informa sus
  propias tablas de esquema. Un documento MADQL de revisión 5 informa `driver: "madql"` y las
  salidas públicas ordenadas del nodo, omitiendo las tablas de salida sintéticas. Las formas `--query`/`--root` seleccionan un nodo explícitamente.
- `mad query [NODE] [--query ID|--root] [--json]`: el SQL generado para una hoja (campos activos
  para la actualización por defecto, `mode: "refresh"`; la vista previa de 50 filas del diseñador
  con `--preview`, `mode: "preview"`), o `inputs`, `outputKeys` y `graph` de un nodo componedor
  con `sql` vacío. Para un documento MADQL de revisión 5 informa texto MADQL canónico y
  `driver: "madql"` con el grafo de puente. El nodo seleccionado se informa en `query`.
- `mad result [NODE] [--query ID|--root] [--json]`: el resultado publicado (`query`, `name`,
  `rowCount`, `columns`, `rows`, `generation`) sin conexión; `--summary` devuelve solo metadatos y
  columnas; se admiten `--limit`, `--offset`, `--columns`, `--format`, `--out`, `--vertical`,
  `--width`, `--no-clobber`, `--generation` y `--max-age-seconds`; un nodo no actualizado es
  `E_NO_RESULT` (salida 4). La lectura en caché de un documento parametrizado verifica el resumen
  de declaración y la huella de valor con clave del recibo de generación contra los valores
  efectivos del llamador y falla cerrado ante discrepancia.
- `mad validate [DOC] [--live] [--json]`: comprueba la integridad del documento; para un
  documento MADQL de revisión 5 valida la definición almacenada (marcador, versión, resumen,
  árbol, identidades de puente y texto canónico), y `--live` la vincula contra el catálogo.

Esto es suficiente para que un agente responda «¿qué hay en este documento, qué puede hacer y qué
produjo la última ejecución?» sin analizar prosa. Las envolturas y opciones distribuidas están
en [`cli.md`](cli.html) §3.3 y §3.5. La etiqueta M1a era un nombre de hito; los comandos están
implementados.

---

## 7. Autoría y verificación del diseño

Una tabla de datos exportada no es un informe terminado. `mad export --format json` es el contrato
de datos; `json-report` añade la estructura renderizada (páginas, secciones en orden de dibujo, filas,
líneas con tipo/marco/texto). Un diseño es correcto solo cuando el recorrido de páginas produce las
secciones, filas y texto resuelto previstos.

**Estado en el master.** El grupo de diseño de `serve` permanece; el intercambio de diseño de una
sola ejecución se distribuyó en la Etapa 1/2 como `mad layout
emit|init|check|apply|verify|preview|kinds`. El modelo de diseño es
exacto; los detalles y opciones están en [`cli.md`](cli.html) §3.10, y el modelo de diseño está
implementado en
[`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m).

**Distribuido.** El grupo de diseño de `serve` es la superficie de autoría. Lee
`{paperSize, sections[], elements[], fields[]}` de una consulta y lo muta con:

| Mutación | Qué cambia |
| --- | --- |
| `add-element` | Inserta uno de `label`, `data-field`, `aggregate`, `image`, `line`, `barcode` |
| `set-element-content` | Texto de la etiqueta; vinculación del campo de datos; función/ámbito/campo del agregado; PNG de la imagen; tipo/campo/texto del código de barras |
| `set-element-typography` | Fuente, tamaño, negrita, cursiva, subrayado, tachado, alineaciones |
| `set-element-geometry` | `x`, `y`, `w`, `h` (el parámetro es `elements`, un arreglo) |
| `set-element-box-model` | Bordes, relleno, margen |
| `move-elements` / `duplicate-elements` / `remove-elements` | Movimientos de sección, copias, eliminación |
| `set-section` | Altura, salto de página, visibilidad |
| `set-paper-size` | Papel a nivel de documento |

El diseño tiene ámbito de consulta: omitir `query` para el diseño de documento de un informe estándar, pasar un
id de consulta para un nodo. Se rechaza un id de sección o elemento de otra consulta. El modelo por nodo se describe en [Informes de composición](../composition.html); el contrato serve
con ámbito de consulta está en el registro interno `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`
§3.3-3.4b, y las mutaciones se implementan en [`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).
En el master `layout kinds --json` informa las capacidades de cada tipo; `serve` `add-element`
sigue aceptando solo los seis tipos de línea base (`label`, `data-field`, `aggregate`, `image`,
`line`, `barcode`), no `group-key`.

**Distribuido en el master (M1a):** `mad layout emit DOC [--query ID|--root] [--out PATH]`
escribe el modelo de diseño versionado como JSON. Sin `--out` o con `--out -` escribe el modelo
en stdout; `--json` requiere `--out PATH` porque el modelo no puede compartir stdout con la
envoltura. Es de solo lectura y sin conexión: el lado «antes» de cada diff de diseño y la
entrada de `layout check`/`apply`.

**Distribuido en el master (M2):** `mad layout init DOC --style table --out PATH` genera un
modelo de tabla; `mad layout check LAYOUT --against DOC [NODE]` valida un modelo sin conexión;
`mad layout apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]` reemplaza el
diseño de la consulta seleccionada; `mad layout verify DOC [NODE] [--generation TOKEN]` recorre
una generación publicada e informa defectos de renderizado; `mad layout preview` renderiza
filas sintéticas tipificadas a una vista previa HTML marcada. El modelo distribuido es el modelo
de diseño v1 normalizado y versionado, no el JSON de `layout-model` crudo de `serve`, y su
semántica difiere de la propuesta original:

- Las secciones estructurales se emparejan por `type` (sus ids son estables); las secciones de
  grupo se recrean. Los elementos se reemplazan por completo: `layout apply` asigna nuevos ids de
  elemento del almacén, no exige que un id de elemento distinto de cero exista en la base y no
  devuelve ids asignados (`--json` devuelve `path`, `bytes` y `query`). Las referencias de campo
  de los elementos usan claves de campo estables (`alias.field` o clave de salida), no ids del
  almacén.
- Un elemento o grupo ausente del modelo se elimina; las bandas y grupos de grupo se reemplazan
  desde el modelo.
- Una clave de campo que no se resuelve contra la consulta seleccionada es `E_LAYOUT` con
  diagnóstico `unknown-field` (salida 6), no `E_BINDING`; se rechaza toda la edición y no se
  escribe ningún destino. (`E_BINDING` lo usa `madql apply` para vínculos de programa.) Una
  sección o elemento que referencia una sección o grupo no declarado es igualmente `E_LAYOUT`. El
  modelo registra el número `row` de un elemento, pero `layout apply` asocia los elementos a la
  primera fila de la sección y no expone un arreglo de filas, así que añadir filas a una banda
  sigue sin admitirse.
- La edición se prepara en un documento nuevo, se reabre y se publica sin reemplazo;
  `--if-match` fija el SHA-256 de la base y una discrepancia es `E_CONFLICT` (salida 7). Las
  consultas no relacionadas, los metadatos del documento, los esquemas capturados, las conexiones
  y el diseño del documento fuera de la consulta seleccionada quedan sin cambios. `layout apply`
  no actualiza; el documento nuevo no tiene caché hasta actualizarse. Para un documento MADQL de
  revisión 5, los campos de diseño se vinculan solo a las identidades de salida públicas de la
  raíz; un guardado solo de diseño preserva la extensión de revisión 5, el resumen de definición
  y la capacidad `madql-definition`, y `madql apply` rechaza eliminar una salida referenciada por
  el diseño o cambiar su tipo/escala con los identificadores de elemento/grupo dependientes.

Esto es deliberadamente un par de comandos, no un comando por control del diseñador. Las nueve
mutaciones de `serve` siguen siendo la API interactiva e incremental; `mad layout apply` es la
forma declarativa y diferenciable.

**Aceptación en el master.** Aplicar `mad layout apply` a un documento; reabrirlo; `mad export
--format json-report`; afirmar que el recorrido de páginas tiene las secciones, filas, marcos y
texto previstos, y que el `layout-model` de toda otra consulta es idéntico byte a byte a su
imagen anterior. `layout verify` comprueba defectos de renderizado en una generación publicada y
`mad diff --scope layout` compara diseños por significado; `export --format json-report` sigue
siendo la prueba completa del recorrido de páginas.

**Abierto — resuelto en el master.** El modelo de diseño distribuido es un JSON versionado
normalizado (`version: 1`) cuyas referencias de campo usan claves estables (`alias.field` o
clave de salida) mientras que los ids de elemento/sección y el id de consulta son ids del
almacén; el bloque `document` registra el SHA-256 del origen. No es el JSON de `layout-model`
crudo de `serve`. La portabilidad de diseño entre documentos sigue sin ofrecerse.

---

## 8. Viabilidad por plataforma

La pregunta no es solo «¿puede ejecutarse un binario?» sino «¿puede ejecutarse la misma operación del motor?» El
motor es la parte compartida; el adaptador es el trabajo de plataforma.

**Evidencia de línea base (anterior a la Etapa 1).** La revisión original ejercitó una **ejecución
en el Simulador de iOS** (iPhone 17, iOS 26.0), no un dispositivo físico ni un binario nativo de
macOS. Los hallazgos de Linux y Windows provinieron del código fuente versionado y de registros
de compilación ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d y los flujos de trabajo); no
se ejecutaron aquí. **Master actual:** la Etapa 1 (M3) distribuye una CLI nativa de macOS
(`./Mac/build.sh --cli`, instalada con `--install-cli DIR`, incluida en `MAD Designer.app`),
compilada desde el mismo árbol `CLI/Source` sobre `MADHeadlessDocument`; la imagen de tiempo de
ejecución de Linux y `mad.exe` de Windows compilan también la CLI de la Etapa 2. La versión
estable `v0.8.0` es anterior a la CLI nativa de macOS y a todas las adiciones de CLI de las
Etapas 1/2 y MADQL.

| Plataforma | Ejecutable de una sola ejecución | `serve` | Autoría mediante el motor | Credenciales | Evidencia y estado |
| --- | --- | --- | --- | --- | --- |
| Linux | Sí: `mad` nativo en PATH en la imagen de tiempo de ejecución ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Sí | Sí: compilan las mismas fuentes de `MADCLIServe` y de la Etapa 2 | Secret Service (`--store user` con libsecret-1), mapas de servicio y entrada de un solo uso; sin almacén en el documento | Distribuido en el master; las suites de proceso de la Etapa 2 se ejecutan en `Linux/verify-cli.sh`; véase [`cli.md`](cli.html) §4.2 |
| Windows | Sí: `mad.exe` nativo ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Sí; el shell WPF lo usa | Sí; la aplicación empaquetada incluye `mad.exe` y la CLI de la Etapa 2 compila | Administrador de credenciales de Windows (`--store user`), mapas de servicio y entrada de un solo uso | Distribuido en el master; véase [`cli.md`](cli.html) §3.4 y [`docs/developers/build/windows.md`](build/windows.html) §6b, §6d |
| macOS | `mad` nativo en macOS (`./Mac/build.sh --cli`, `--install-cli DIR`, incluido en `MAD Designer.app`; usa `MADHeadlessDocument`) | Sí | Sí: la misma ruta de `MADHeadlessDocument` que Linux/Windows | Llavero (`--store user`), mapas de servicio y entrada de un solo uso | Distribuido en el master (M3); la versión estable `v0.8.0` es anterior; véase [`cli.md`](cli.html) §4.2 |
| iOS | Sin proceso; el sandbox no tiene `exec` | No tiene sentido como proceso de larga vida | Solo el motor en proceso | Pregunta del Llavero / en la aplicación | Sin prueba en dispositivo físico; trabajo de producto propuesto (adaptador App Intent / Atajos, Etapa 3 o posterior) |

### 8.1 macOS

**Estado en el master: distribuido (M3).** Los doce frameworks compilan para `macosx` y el
objetivo de CLI nativo los enlaza contra `MADHeadlessDocument`, como hacen las compilaciones de
Linux y Windows. `./Mac/build.sh --cli` compila `Mac/build/mad-cli/mad`, `--install-cli DIR`
instala el binario, los frameworks, el modelo y el catálogo de mensajes, y `MAD Designer.app`
incluye el binario. La versión estable `v0.8.0` es anterior a este port. La elección propuesta
del borrador original — compilar el objetivo nativo o declarar que la autoría en macOS es una
función solo de la aplicación — se resolvió compilándolo; la implementación y la verificación
actual se documentan en [`docs/developers/cli.md`](cli.html) §4.2 y `Mac/build.sh`.

**Lista de comprobación original previa al port (histórica).** Antes de estimar el port, el
borrador enumeró qué debía verificarse. El port abordó después estos puntos; la lista se
conserva como requisitos que cumplió la implementación, no como brechas actuales:

1. Los doce frameworks se enlazan en un objetivo de CLI `macosx` desde sus slices `macosx`, sin
   Simulador, Xcode ni Docker en tiempo de ejecución.
2. La CLI de Apple cambia de `MADocument` a `MADHeadlessDocument`, para que las operaciones con ámbito de consulta
   `apply-connection`, `node-result` y `layout-model` funcionen como en
   Linux/Windows.
3. El escenario de creación a exportación de Chinook y el escenario de composición de dos orígenes se ejecutan de extremo
   a extremo desde una máquina limpia.
4. La firma de código, la notarización, el empaquetado (zip/instalador), y el tamaño y el arranque del binario
   son aceptables para una herramienta instalada.
5. El mismo corpus de MADQL, exportaciones idénticas byte a byte y comprobaciones de diseño pasan en `macosx`.

**Superado en el master:** el port está implementado; trate el esfuerzo como verificado por las
suites de compilación y de proceso versionadas, no como abierto.

### 8.2 iOS

**Estado en el master: propuesto, no implementado.** La aplicación está en sandbox, no tiene un
proceso de larga vida y no puede ejecutar otro binario. No se probó ningún comportamiento de iOS
en dispositivo físico en esta revisión; lo siguiente es diseño, y la evidencia de Apple en el
resto de este archivo es solo del simulador. Un adaptador de iOS útil es, por lo tanto, una
acción con ámbito de documento, no un shell:

- **Invocación.** Una acción de App Intents / Atajos, o un panel «Ejecutar» dentro de la aplicación, recibe un
  arreglo argv más identificadores de archivo con ámbito de seguridad seleccionados por la persona. Ejecuta las mismas
  operaciones del motor en proceso y devuelve bytes de stdout, bytes de stderr, un código de salida y cualquier
  documento de salida.
- **Capacidades que tienen sentido.** `inspect`, `describe`, `query`, `refresh` (con una credencial resuelta
  del Llavero o una pregunta), `export`, `madql check/emit/apply` y
  `layout emit/apply` contra el documento seleccionado. Sin `serve`, sin rutas arbitrarias, sin
  archivo de credenciales persistente, sin actualización en segundo plano más allá del presupuesto del sistema.
- **Trabajo requerido.** Integración con App Intents/Atajos, un selector de documentos con
  marcadores con ámbito de seguridad, un resolutor de credenciales del Llavero y una pregunta, manejo de tareas en segundo plano
  para la actualización, y una ruta de compartir/exportar para el documento de salida. Esto es trabajo de producto,
  no una opción de compilación.

**Abierto.** El punto de entrada de iOS, y si un Visor con marca separada puede producir un nuevo
documento. Recomendación: la autoría se queda en MAD Designer; el Visor puede ejecutar y exportar un
documento pero no escribir uno nuevo. **Estado en el master:** trabajo de producto propuesto no
implementado; la aplicación de iOS está entre versiones y vuelve a principios de 2027, y este
adaptador es M3 o posterior.

### 8.3 Conformidad

**Estado en el master.** `CLI/Tests/contract-conformance.py` verifica envolturas JSON reales
frente a los esquemas generados y los requisitos del analizador, y las suites de proceso de
macOS/Linux/Windows ejecutan las pruebas de la CLI; la matriz completa entre plataformas
siguiente sigue siendo un objetivo futuro de conformidad (Etapa 3 / iOS). La Etapa 3C añade
cobertura de persistencia del motor (`MADQLDocumentPersistenceTests` en Apple/Linux/Windows) y
fixtures de ciclo de vida de documentos modernos de CLI (`run-madql-document-tests.sh`,
`run-modern-payroll-tests.py`); la paridad de controladores en vivo y el rendimiento físico de
iOS siguen por verificar. Los códigos de salida
numéricos de §5.2 ya están fijados.

**Propuesto.** Una plataforma reclama un comando solo cuando ejecuta la misma revisión del motor y
produce los mismos bytes canónicos, diagnósticos y estado de salida que la compilación de referencia:

1. El corpus de MADQL (`madql-spec.md` §7) en Linux, Windows, macOS nativo y la acción
   de iOS: bytes canónicos, diagnósticos, esquemas, bolsas de filas y vinculaciones de diseño supervivientes.
2. Instrumentación de llamadas al controlador: emit, ambos modos de check y apply hacen cero conexiones
   de origen. Inyectar fallos de origen, análisis, guardado preparado y publicación; comparar los
   bytes de la base y del destino antes y después.
3. Pruebas de binario instalado, incluidas rutas con espacios e identificadores UTF-8: crear,
   descubrir, editar, aplicar, reabrir, actualizar, exportar y la vinculación de credenciales.
4. Documentos ordinarios, compuestos, heredados y de entrada SQL versionados, independientes de fixtures
   generados. Una exportación fiel o el `E_UNREPRESENTABLE` especificado; ediciones de GUI a texto y de
   texto a GUI en cada host.
5. El inventario de comandos/serve se genera desde el registro (`mad capabilities --json` y
   `mad contract --json`); los códigos de salida numéricos de §5.2 están asignados en el master.

---

## 9. Compatibilidad con el contrato JSON distribuido

**Estado en el master.** `mad serve` sigue siendo el límite de sesión JSON delimitado por
saltos de línea; sus métodos y formas de respuesta de línea base se conservan y se añadieron
campos aditivos (refresh y `node-result` informan `generation`/`publishedAt`; `export` acepta
una `generation` revisada; existen métodos de recuperación y estado de sesión en
`document-info`). La adición propuesta a `engine-info` **no está implementada en el master**:
`engine-info` devuelve `protocolVersion`, identidad del motor y capacidades (incluidos los
métodos de recuperación), pero no `commandContractVersion` ni `madqlVersions`; los llamadores de
una sola ejecución los leen de `mad version --json`.

**Propuesto.** `mad serve` no se reemplaza. Sus métodos, parámetros y respuestas siguen
siendo compatibles hacia atrás. Los miembros nuevos son aditivos. Un parámetro opcional nuevo es ignorado por un
llamador antiguo y tiene un valor predeterminado documentado para un servidor antiguo. El
borrador proponía que `engine-info` ganara los mismos miembros `commandContractVersion` y
`madqlVersions` que `version --json`; en el master esa adición sigue faltando (véase el estado
anterior).

El único significado existente que debe conservarse: el `error.code` de `serve` es el vocabulario 0-5 de la CLI,
y el fallo de una actualización compuesta lleva el objeto `source`. No renumerarlo con las nuevas salidas
del proceso; los dos vocabularios difieren por diseño (§5.2). Esto sigue siendo cierto en el
master.

**Abierto (todavía abierto en el master).** Si `mad serve` debe aceptar también un programa
MADQL de una sola línea como método (`madql-check`, `madql-apply`) para que un cliente de larga
vida pueda usar el texto sin lanzar un proceso de una sola ejecución. Recomendación: sí, pero
solo después de que existan los verbos de una sola ejecución y el punto de entrada compartido
del motor; es una proyección fina, no un segundo analizador. El master no expone esos métodos
serve; el texto MADQL solo lo manejan los comandos de una sola ejecución.
**Etapa 3C:** la persistencia MADQL de revisión 5, la autoría moderna y la identidad de
parámetros de documento no se exponen como métodos nuevos de serve; serve abre documentos
mediante su protocolo existente y las rutas de una sola ejecución/nativas poseen la ejecución
MADQL moderna.

---

## 10. Hitos

**Estado en el master.** M1a, M1b, M2, la Etapa 3C y la mitad de macOS de M3 están implementados;
MADQL independiente y la persistencia/parámetros modernos de documentos de revisión 5 se
distribuyen en el master, mientras que el perfil de edición heredado `MADQL 1;` sigue siendo un
límite acotado (véase [`cli.md`](cli.html) §3.12). El
adaptador de iOS (M3) sigue propuesto; los trabajos, el shell y MCP siguen en la Etapa 3. La
versión estable `v0.8.0` es anterior a M1a, M1b, M2, la Etapa 3C y a la CLI nativa de macOS. La tabla es el
plan original.

| Hito | Entregable | Qué desbloquea |
| --- | --- | --- |
| **M1a — descubrimiento y operación** | Añadidos de `version --json`; `inspect --json`; `describe --json`; `query --query/--json`; `refresh --json` con intento/disponible y distinción entre cero filas y fallo; `result --json`; `mad credentials add/list/remove` y `--credentials-file`; `mad layout emit` (solo lectura); puntos de entrada compartidos del motor para los manejadores de `serve` proyectados | Escenarios 1 (autoría mediante `serve`), 3 (grafo mediante `inspect --json`, fallo por origen mediante `refresh --json`) y 4 (ejecución desatendida y lectura de caché) |
| **M1b — texto de consulta** | `mad madql check/emit/apply` para documentos existentes (solo grafo de consulta) | Escenario 2 (edición de consulta por texto más emisión de diseño) y cambios de consulta dirigidos sin pérdida de diseño |
| **M2 — autoría por texto** | `mad create`; `mad layout check/apply`; verbos de composición (`create --empty`, `import`, `compose input/outputs`); `export --query`; ids de diseño portátiles si se requieren | La canalización solo de texto de §4.1 y la autoría de composición completa de una sola ejecución |
| **M3 — paridad de plataforma** | Objetivo de CLI nativo de macOS sobre `MADHeadlessDocument`; adaptador de App Intents/Atajos de iOS; matriz de conformidad de §8.3 | Los mismos trabajos en cada plataforma, medidos, no supuestos |

M1a/M1b mantienen deliberadamente la autoría de diseño y composición en `serve`. Eso no es una brecha en el
trabajo —es el motor de autoría distribuido— y evita construir una segunda superficie de diseño
antes de que se diseñe la forma de texto. Dividir M1 evita que el trabajo de descubrimiento/operación de bajo riesgo
espere al diferenciador de grafos que MADQL requiere.

**Diferencias con el plan en el master:** la familia de credenciales se distribuyó sin
`--credentials-file` (en su lugar, perfiles nativos y mapas de servicio); `madql save` y
`check --for-save` se distribuyeron con la superficie de autoría M2 y, en la Etapa 3C, persisten
programas modernos candidato 2 como documentos de revisión 5 con capacidad de contenedor
`madql-definition`; también se añadieron `layout init/verify/preview/kinds`, `labels`, migración
de `sources`, `compose init/check/build` y `diff`; `refresh`/`export` de documento moderno
aceptan parámetros tipados y publican identidades estrictas de recibo v2.

**Nota de planificación histórica (superada en el master).** El objetivo aclarado de MADQL
requería proyección independiente del diseño, un contrato de vinculación/autorización de origen
y un ejecutor sin documento. Esos elementos están implementados: los programas independientes
usan salidas explícitas, un archivo de vinculaciones, modos de credenciales y un ejecutor sin
documento; los documentos modernos persisten salidas públicas y parámetros explícitos en la
revisión 5; el perfil de edición heredado `MADQL 1;` sigue siendo el subconjunto estrecho
representable. La secuencia M1a/M1b/M2/M3 por lo demás no cambia.

---

## 11. Decisiones abiertas

1. **CLI nativa de macOS.** ¿Compilar un objetivo `macosx` o declarar la paridad de la CLI solo para Linux/Windows?
   Recomendación: compilarlo en M3, sobre `MADHeadlessDocument`, para que funcionen las operaciones
   de `serve` que solo requieren una interfaz sin gráficos. **Resuelto en el master:** compilado y
   distribuido (M3); la versión estable `v0.8.0` es anterior.
2. **Punto de entrada de iOS.** ¿App Intent, acción de Atajos, ejecutor dentro de la aplicación o ninguno? ¿El
   Visor escribe documentos? Recomendación: autoría solo en el Diseñador, y lectura/ejecución/exportación en el Visor.
   **Todavía abierto en el master:** propuesto; ningún adaptador implementado.
3. **Intercambio de diseño.** ¿Es el JSON de `layout-model` el intercambio, o un documento normalizado
   con nombres? Recomendación: el JSON del modelo en M2; nombres solo para portabilidad entre documentos.
   **Resuelto en el master:** modelo de diseño v1 normalizado y versionado con claves de campo
   estables y el SHA-256 del origen; la portabilidad entre documentos sigue sin ofrecerse.
4. **Creación en MADQL.** ¿Puede un programa crear un documento desde cero, o la creación sigue siendo una
   operación de la CLI/`serve`? Recomendación: creación fuera del núcleo 1 de MADQL; la CLI asigna
   ids, MADQL edita un grafo existente. `madql-spec.md` §8 mantiene esto abierto. **Estado en el
   master:** el lenguaje sigue sin una sentencia de creación de documentos; `mad madql save`
   construye un `.mad` nuevo desde un programa independiente cuando se aportan vinculaciones y una
   instantánea de esquema o un catálogo en vivo. **Etapa 3C:** los programas modernos candidato 2
   persisten como documentos de revisión 5 con filas de definición normalizadas y diseño de tabla
   generado; los programas heredados `MADQL 1;` permanecen en el perfil heredado estrecho.
5. **Estado de actualización por nodo.** ¿`refresh --json` informa un recuento por nodo, o solo el
   recuento de la raíz y el origen fallido? Recomendación: recuento de la raíz más origen fallido en M1a;
   recuentos por nodo desde `result --query` hasta que el motor pueda informar éxito parcial.
   **Estado en el master:** `refresh --json` informa el intento y el resultado `available` del
   nodo seleccionado; no se informan recuentos de intento por nodo y `result --query` lee un nodo
   sin conexión. Véase [`cli.md`](cli.html) §3.3.
6. **El secreto en argv de `--credentials`.** ¿Mantenerlo por compatibilidad, desaprobarlo en prosa o
   eliminarlo? Recomendación: mantenerlo, advertir y hacer del archivo la ruta documentada.
   **Resuelto en el master:** `--credentials USER:PASS` se eliminó; use stdin de un solo uso,
   pregunta, almacén del SO o un mapa de servicio. La versión estable `v0.8.0` todavía lo aceptaba.
7. **Códigos de salida 6 y 7.** Congelarlos después del inventario de despachadores (§12). Si un comando futuro
   necesita una clase de error distinta, obtiene 8, no una renumeración. **Resuelto en el master:**
   los códigos 6, 7, 8, 9, 10 y 130 están asignados en `MADCLIKit.h`; véase §5.2. Un comando futuro
   que necesite una clase nueva obtiene un código nuevo, no una renumeración.
8. **Anulaciones de extremo con ámbito de consulta.** ¿`--source` más `--host`/`--port`/`--database` en una
   composición, o ninguna anulación? Recomendación: la forma `--source`, aplicada antes de
   la comparación de extremos de la credencial. **Resuelto en el master:** `--source` (id de
   consulta o nombre de hoja) más `--host`/`--port`/`--database` en `refresh`/`export` es una
   conexión desechable; un documento con varias hojas debe nombrar un origen, las credenciales
   guardadas fallan cerrado ante una divergencia de extremo, y una anulación nunca publica. Véase
   [`cli.md`](cli.html) §3.3.
9. **Ejecución independiente de MADQL.** El formato de vinculación de origen y la autorización, el ejecutor
   sin documento y la materialización del resultado, y el guardado en un `.mad` son las opciones abiertas en
   las decisiones 13–15 de §8 de [`madql-spec.md`](madql-spec.html). Este borrador es responsable de la invocación,
   la envoltura de resultado y los códigos de salida; no elige el diseño de vinculación ni de almacenamiento.
   **Estado en el master:** `run`/`check`/`plan` independiente, el archivo de vinculaciones, los
   modos de credenciales separados, el ejecutor sin documento y `madql save` están implementados.
   **Resolución de la Etapa 3C:** los candidatos modernos persisten en la revisión 5 con salidas
   explícitas, parámetros tipados e identidades de puente estables; el perfil heredado `MADQL 1;`
   sigue siendo el límite acotado; los informes sin diseño y la retirada de lo heredado siguen
   siendo decisiones futuras.

---

## 12. Registro de verificación

**Registro histórico de línea base.** Esta ejecución se realizó el 2026-12-03 con un binario
compilado desde `a84df882f` (motor 9.1, `MADBuildInfo` `r5260`; `sourceDirty` era `true` en el
momento de la ejecución porque el directorio de borrador no estaba versionado) en un
**Simulador de iOS** (iPhone 17, iOS 26.0). El `CLI/Source` de ese commit es idéntico a la
etiqueta estable `v0.8.0`. No se ejecutó ningún dispositivo físico de iOS, binario nativo de
macOS ni binario de Linux/Windows en esta revisión. No es una verificación del master actual ni
de los comandos de las Etapas 1/2.

La verificación del master actual está en las suites de proceso versionadas:
`CLI/Tests/run-cli-tests.sh`, `run-authoring-tests.sh`, `run-sales-first-report-tests.sh`,
`run-grouped-rendering-tests.sh`, `run-credential-offline-tests.sh`,
`run-secret-service-tests.sh`, `run-output-tests.sh`, `run-localization-tests.sh`,
`CLI/Tests/contract-conformance.py` y `CLI/serve-protocol.py`; esta página no repite sus
resultados.

| Comprobación (línea base anterior a la Etapa 1) | Resultado |
| --- | --- |
| `mad help`, `mad version --json` | La ayuda lista los ocho comandos y formatos; el JSON de versión no tiene `commandContractVersion` ni `madqlVersions` |
| `mad inspect` en `CLI/Fixtures/London.portable.mad` | Contenedor v1, cuatro miembros, 41 secciones, 25 elementos |
| `mad schema` en `Samples/Reports/Chinook-Composition.mad` | Dos esquemas `Sqlite 3`, 11 tablas cada uno |
| `mad query` en la misma composición | Imprime el SQL de la primera consulta de origen, no la raíz |
| `create` de `mad serve` en `Samples/Reports/chinook.sqlite3` | Creó un documento, importó 11 tablas |
| `add-table` ×2, `add-link`, `set-link-type` de `mad serve` | Modelo de consulta con cuatro columnas activas tras añadir los elementos |
| `layout-model`, `add-element`, `set-element-content` de `mad serve` | Añadió una etiqueta y tres campos de datos; el modelo de diseño los informó |
| `refresh` de `mad serve` | `rowCount` 347, `elapsed` 0.055 s |
| `node-result` de `mad serve` | 347 filas, cuatro columnas |
| `export` `json`, `json-report`, `csv` de `mad serve` | Escribió 59.274 / 183.691 / 17.605 bytes |
| `write` de `mad serve` y luego `inspect`/`query` de una sola ejecución | El documento guardado se reabre; la consulta muestra la unión |
| `create-empty` + `import-child` de `mad serve` de `MySQL.employees.mad`, sin credenciales | La actualización falló con código 4 y `source {name, queryId, connectionString}` |
| Lo mismo, con `sourceCredentials` y sin servidor | La actualización falló con código 4, «no se pudo conectar», el mismo objeto de origen |
| `mad refresh` de una sola ejecución sobre la composición importada guardada | El error de texto nombra `'employees'`; la salida es el fallo de actualización 4 |
| `mad refresh` en `Samples/Reports/Chinook-Composition.mad` | 347 filas, salida 0 |
| `mad refresh` en `CLI/Fixtures/London.portable.mad` aquí | Salida 4: el archivo SQLite no está instalado en este simulador, así que es un fallo del entorno, no un resultado de consulta |

Leído del código fuente y de los registros de compilación en lugar de ejecutado: la imagen de tiempo de ejecución de Linux y `verify-cli.sh`; la
compilación de `mad.exe` de Windows y el uso de `serve` por el shell WPF; las fuentes y almacenes de credenciales
en `docs/developers/data-sources.md`; la actualización preparada y el espacio de nombres de caché en
`MADHeadlessDocument.m` y `MADDocumentStore.m`; las reglas de proyección del grafo de consulta en
`MADQueryFull.m` y `MADQueryActiveQueryFields.m`; el compilador de entrada SQL y su
escritura de `sqlSourceText` en `MADSQLQueryCompiler.m`; los manejadores de diseño y composición en
`MADCLIServe.m`.

No verificado aquí: un dispositivo físico de iOS (App Intents, marcadores con ámbito de seguridad, Llavero,
límites de segundo plano); una CLI nativa de macOS; los binarios de Linux y Windows; servidores MySQL,
PostgreSQL o SQL Server en vivo; escritores concurrentes compitiendo por el mismo destino; y
escala más allá de la ejecución de Chinook de 347 filas. El esfuerzo del port nativo de macOS no estaba estimado hasta que se hicieran
las comprobaciones de §8.1; todas estas son afirmaciones históricas de línea base, y las compilaciones y pruebas de
plataforma actuales se describen en [`cli.md`](cli.html) §4 y las páginas de compilación de plataformas.

### Referencias

- [`docs/developers/cli.md`](cli.html) — la guía distribuida de la CLI (Etapa 2 y Etapa 3C).
- [`docs/developers/data-sources.md`](data-sources.html) — el contrato de origen,
  conexión y credenciales; los comandos de credenciales distribuidos del master están en
  [`cli.md`](cli.html) §3.4.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — la
  tabla de métodos de `serve` y el límite de proceso de Windows.
- [`docs/developers/sql-entry.md`](sql-entry.html) — el analizador, resolutor, compilador
  y aplicación atómica SQL existentes; el cuerpo SELECT de MADQL los reutiliza.
- [Informes de composición](../composition.html) — el modelo por nodo. El contrato de diseño
  con ámbito de consulta, describe, node-result y exportación está en el registro interno
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — los métodos de serve
  distribuidos; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — la comprobación de extremo a extremo.
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m),
  [`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m),
  [`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m),
  [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)
  y
  [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) —
  el analizador de registro actual, los comandos de informe, los comandos de autoría, el perfil
  de edición y el intercambio de diseño; [`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh)
  — las pruebas de proceso de autoría.
- [`madql-spec.md`](madql-spec.html) — el lenguaje independiente candidato 2 implementado, su
  gramática, la persistencia de documentos de revisión 5, los parámetros tipados y el límite de
  edición heredado `MADQL 1;` con su corpus de ida y vuelta.

## Correcciones de la etapa 2.1 (master)

Estas correcciones registran el comportamiento del master actual; la versión estable `v0.8.0`
es anterior. Véase [`cli.md`](cli.html) §9 para las correcciones completas de promoción de
guardado, mínimo de transporte, escala decimal y recuperación.

Un guardado explícito de una vista previa completa la promociona mediante la transacción de recibo de generación cuando la definición no se editó después de la actualización, la vista previa no estaba limitada ni anulada, «Guardar como» no cambia dónde se resuelve una fuente SQLite relativa, y (para un documento MADQL parametrizado) el resumen de definición, el resumen de declaración de parámetros, la huella de valor con clave y las identidades de origen coinciden todos con la definición y los parámetros guardados previstos. La respuesta del guardado añade `"promoted": true|false`; una publicación fallida conserva la vista previa e informa `promotionError`. Una actualización de serve puede repetir o reforzar la política de transporte con la que se abrió la sesión, pero un modo más débil, otro nombre de servidor u otro contenido de CA falla con `E_DENIED` antes de conectar. La escala decimal declarada de SQLite se conserva durante la ejecución y en las exportaciones CSV/texto.

## Correcciones de la etapa 3C (master)

Estas correcciones registran el comportamiento del master actual; la versión estable `v0.8.0` es anterior a ellas. Véase [`cli.md`](cli.html) y [`madql-spec.md`](madql-spec.html) para las interfaces distribuidas.

Los documentos MADQL modernos candidato 2 persisten en la revisión 5 del almacén (`MADStoreMADQLVersion = 5`, `MADStoreMaximumReadableVersion = 5`, `MADQLDocumentFormatVersion = 1`, `MADQLDocumentLanguageVersion = 1`) con tablas normalizadas `RptqMADQL*`, texto canónico verificado por un resumen `sha256:`, filas puente estables de consulta/campo y capacidades de contenedor 1.1 `madql-definition` y `query-composition`. Las revisiones 2–4 siguen siendo legibles y sin cambios; la migración/escritura de revisión 5 es transaccional y con lectura previa, las capacidades desconocidas y los registros de requisitos ausentes o mal formados se rechazan antes de abrir el almacén, y las definiciones dañadas fallan con `MADStoreErrorInvalidMADQLDefinition` sin recurso de respaldo. `madql save|emit|apply`, `check --for-save` y `describe`/`query`/`validate` usan esta estructura; el perfil de edición heredado `MADQL 1;` sigue siendo el límite acotado.

Los parámetros tipados los aceptan `run`/`check`/`plan` independientes y `refresh`/`export` de documento moderno (`--param NAME=JSON`, `--params FILE`), se validan antes de las credenciales, conexiones, publicación o creación de artefactos, y nunca se almacenan en `.mad`, cachés, recibos, telemetría ni registros. Las generaciones parametrizadas usan el recibo versión 2 con `parameterDeclarationDigest` y el objeto exacto `parameterValueFingerprint` `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` calculado con una clave por caché de publicación almacenada fuera de documentos y recibos; una clave ausente/no coincidente, una versión de recibo incorrecta, una huella mal formada o un valor de parámetro cambiado falla cerrado con `E_GENERATION` y no puede reutilizar una generación anterior. Las lecturas en caché, las lecturas fijadas y la promoción de vistas previas de sesión verifican el resumen de definición, el resumen de declaración, la huella de valor y las identidades de origen. Los `DATE`/`DATETIME`/`MONEY` declarados de SQLite y `NUMERIC`/`DECIMAL` sin marcar conservan la asignación heredada `MADDataTypeNumber`; la semántica temporal/de moneda tipada requiere una migración versionada separada, y las predicaciones numéricas inseguras se rechazan.

