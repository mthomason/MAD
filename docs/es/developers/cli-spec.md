---
layout: default
title: "La interfaz del comando `mad` (borrador)"
description: "Un borrador de trabajo del contrato propuesto de comandos sin interfaz: descubrimiento, escenarios, diseño, credenciales y viabilidad por plataforma."
lang: es-419
---

# La interfaz del comando `mad` (borrador)

**Estado (2026-12-13).** La Etapa 2 distribuye la superficie de autoría que propone este borrador; los trabajos, el shell y MCP siguen en la Etapa 3. La tabla siguiente
registra el estado de los hitos; el texto de propuesta que sigue se conserva como registro de
diseño. La superficie de comandos, las opciones y la salida distribuidas se documentan en
[`cli.md`](cli.html).

| Hito | Estado | Qué se distribuye |
|---|---|---|
| M1a descubrimiento y operación | **Distribuido** | adiciones de `version`, JSON de `inspect`/`describe`/`query`/`refresh`/`result`, credenciales, fijaciones de `result` y generación |
| M1b MADQL independiente | **Distribuido** | `run`/`check`/`plan` (alias `madql`), `sources list/show/test/schema`, `demo` |
| M1b texto de consulta de documentos existentes | **Distribuido** | `madql emit`, `madql apply`, `madql save` |
| M2 autoría por texto | **Distribuido** | `create`, `layout check/apply`, verbos de composición |
| M3 CLI nativa de macOS | **Distribuido** | `Mac/build.sh --cli`, `--install-cli DIR`, el binario en `MAD Designer.app` |
| M3 adaptador de iOS | Propuesto | acción de documento de App Intent / Atajos |
| Credenciales | **Distribuido** | perfiles, vinculaciones, Llavero, Administrador de credenciales, mapas de servicio, entrada de un solo uso, fijación de extremo |
| Generaciones | **Distribuido** | recibo `generation.json`, `--generation`, `--cached`, `--max-age-seconds` |
| Anulaciones de extremo en la actualización | **Distribuido** | `--source`/`--host`/`--port`/`--database` describen una conexión desechable; las credenciales guardadas siguen fallando cerrado ante una divergencia de extremo |
| Diseño, composición, trabajos, shell, MCP | **Parcialmente distribuido** | `layout`, `compose`, `labels`, `sources` y `diff` se distribuyen; `job`, `shell` y `mcp` son de la Etapa 3 |

Las mediciones de §1, §8 y §12 describen la línea base anterior a la Etapa 1 (`a84df882f`); donde
dicen que no existe una CLI nativa de macOS ni una ejecución MADQL independiente, la tabla de estado anterior
y [`cli.md`](cli.html) las sustituyen. El texto de la propuesta no se reescribe.

Cada afirmación a continuación está marcada como **Distribuido**, **Propuesto** o **Abierto**.

- **Distribuido** significa que el código fuente actual o una ejecución del binario actual lo hace.
- **Propuesto** es un requisito que este borrador impondría a un hito con nombre (§10; normalmente
  la primera versión utilizable). Está escrito con un tono asertivo a propósito, pero ningún binario
  publicado lo implementa.
- **Abierto** es una decisión de producto o de diseño que debe tomar el mantenedor; este borrador nombra las
  alternativas y recomienda una.

La interfaz se mide contra los trabajos que un llamador sin interfaz debe terminar: un script o una
tarea de compilación que abre, edita, ejecuta e inspecciona un informe sin la aplicación. Esa premisa
no cambia los comandos distribuidos; fija los trabajos contra los que se mide la interfaz.

---

## 1. Lo que existe hoy

### 1.1 El binario de una sola ejecución

`mad <command> [options] <document.mad>` despacha ocho comandos
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). El comando es el primer argumento
posicional; el segundo es el documento. Las opciones se aceptan antes o después del comando, se
acepta la forma `--name=value`, y toda opción `--` desconocida es un error de uso
(`MADCLI.m:118-252`).

| Comando | Comportamiento **distribuido** | Salida legible por máquina |
| --- | --- | --- |
| `inspect` | Lee solo el contenedor: formato, miembros, generador, almacén, WAL, miniatura, recuentos de secciones y elementos, huella de la caché. | Solo texto. |
| `schema` | Imprime el esquema capturado de cada `RptqDatabase` del documento, sin conexión. Una composición imprime el esquema de cada origen por turno. | Solo texto. |
| `query` | Imprime el SQL que genera la `mainQuery` del documento. En una composición, esto resuelve la consulta de origen predeterminada, no la raíz compuesta (§1.4). | Solo texto. |
| `refresh` | Abre, conecta, ejecuta la actualización (compuesta u ordinaria), prepara un resultado y lo publica. | Un resumen en stderr; código de salida 4 ante cualquier fallo de actualización. |
| `export` | Actualiza el documento y luego escribe el formato seleccionado mediante `MADReportExporterRegistry`. | Bytes a stdout o a `--out`; código 4 si falla la actualización, 5 si falla la exportación. |
| `write` | Reabre el documento sin interfaz y lo escribe como una copia `.mad`. No lo edita. | Un resumen en stderr; código 5 si falla. |
| `serve` | El proceso JSON delimitado por saltos de línea que se describe en §1.3. Es la única superficie de autoría distribuida. | Una respuesta JSON por solicitud en stdout. |
| `version` | Imprime la identidad del motor; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` y `capabilities`. | JSON con `--json`. |

Los códigos de salida existentes están en [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 éxito,
1 uso, 2 documento ilegible, 3 base de datos inalcanzable (solo los métodos de conexión de serve),
4 fallo de actualización o consulta de una sola ejecución, 5 fallo de exportación o escritura. El `refresh`
de una sola ejecución informa *todo* fallo de actualización como 4, incluidas una credencial ausente y un servidor
inalcanzable ([`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)); la ruta de una sola
ejecución no usa el código 3.

`mad export` siempre actualiza primero, así que no hay forma distribuida de renderizar la caché
publicada anterior sin contactar el origen
([`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)). Eso importa en §4.4.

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

### 1.3 `mad serve` es la interfaz de autoría distribuida

`mad serve` lee una solicitud JSON por línea y escribe una respuesta por línea. Es el
contrato que usa el shell WPF de Windows; [`docs/developers/build/windows.md`](build/windows.html)
§6d registra la forma de transmisión y la tabla de métodos, y
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) lo ejercita de extremo a extremo. Los
métodos se agrupan en cinco grupos:

| Grupo | Métodos **distribuidos** |
| --- | --- |
| Sesión | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Conexión | `test-connection`, `connection`, `apply-connection` (opcional `query`) |
| Definición de consultas | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Diseño | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Composición | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Datos y salida | `refresh` (opcional `rows`, `credentials`, `sourceCredentials`), `node-result` (opcional `query`), `export` (opcional `path`, `query`), `write` |

Las constantes de método están en [`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) y
el despachador en `MADCLIServe.m:3084-3180`. Las operaciones que hay detrás son las mismas
fábricas y ayudantes de `MADSQLQueryDocument` que llaman los diseñadores de Mac y Windows; `add-table`
refleja `-addSchemaTableToQuery:`, `apply-sql` ejecuta `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`, y `layout-model` lee el diseño con ámbito de
consulta que edita el Diseñador. Este es el hecho que el borrador original subestimó: **un agente ya puede
realizar autoría sustantiva mediante el binario `mad` distribuido, hablando el JSON de `serve`.** Los verbos de una
sola ejecución son una comodidad de lectura, ejecución y copia por encima.

`mad serve` tiene estado: `create` y `create-empty` escriben el documento inicial, y a partir de
ahí cada mutación edita el documento abierto; nada vuelve a llegar al disco hasta `write`. Un
llamador que edita en un proceso y luego ejecuta un verbo de una sola ejecución en otro debe ejecutar `write`
primero.

**Dónde cada interfaz se vuelve suficiente.** `mad serve` es suficiente para cada paso de autoría
hoy; los verbos de una sola ejecución no lo son. M1a hace suficientes el descubrimiento, la actualización/resultado, las credenciales y
la inspección de diseño desde el shell sin añadir autoría. M1b añade la edición de consultas MADQL.
M2 añade la creación de una sola ejecución, la aplicación de diseño y las comodidades de composición.
§4.1 recorre el mismo ejemplo de Chinook en cada punto; la tabla de hitos está en §10.

### 1.4 Brechas de descubrimiento y salida en la superficie distribuida

Estos son los límites concretos con los que un llamador sin interfaz se encuentra hoy:

- `version --json` no tiene versión de contrato de comandos ni de lenguaje. Un llamador no puede preguntar
  «¿esta compilación entiende MADQL?» sin sondear y fallar.
- Solo `version` respeta `--json`. `inspect`, `schema`, `query` y `refresh` aceptan la
  opción —el analizador toma cualquier opción `--` en cualquier lugar— pero la ignoran. Su salida es prosa.
- `inspect` informa recuentos del contenedor, no el grafo de consulta, la lista de orígenes, las salidas ni el diseño.
- `schema` imprime los esquemas de origen pero no qué consulta usa qué origen.
- `query` en una composición imprime el SQL de la primera consulta de origen (verificado en
  `Samples/Reports/Chinook-Composition.mad`); el `query` de `serve` responde `""` para una raíz
  compuesta. Ninguno informa la definición de la raíz.
- `refresh` no tiene un recuento de filas legible por máquina, tiempo transcurrido ni objeto de origen
  fallido; el mensaje de texto nombra el origen cuando el motor lo hace.
- `export` no puede seleccionar un nodo; el `export` de `serve` sí.
- `write` copia un documento; no puede guardar ediciones hechas por otro proceso.

La guía pública de la CLI, [`docs/developers/cli.md`](cli.html) §1, solía decir que la CLI «no
diseña documentos». Eso es falso para `mad serve`, que crea documentos, edita grafos de consulta
y diseños, y compone informes de composición; la guía publicada ahora distingue los verbos de una sola
ejecución del modo de autoría `serve`. Este borrador sigue siendo el contrato futuro.

---

## 2. Lo que este borrador cambia y lo que no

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

**Propuesto, compatibilidad.** Los ocho comandos distribuidos conservan sus nombres, argumentos,
valores predeterminados, texto de salida y códigos de salida. Sus opciones siguen siendo permisivas: las opciones
repetidas siguen ganando la última, y `--format` y `--out` se siguen aceptando donde están hoy. Las
reglas nuevas de la §5 (rechazar opciones repetidas, `--` como fin de opciones, salida sin reemplazo) se aplican
solo a los comandos nuevos, así que este borrador no puede romper un script existente.

**Propuesto, descubrimiento aditivo.** `mad version --json` gana dos miembros y un token de capacidad.
Un motor más antiguo los omite; su ausencia significa «esta compilación no implementa el
contrato».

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

**Abierto.** Si el arreglo de capacidades existente debe llevar tokens de lenguaje. El
arreglo ya mezcla capacidades de documento (`query-composition`) con superficies del motor
(`node-result`). La alternativa es un objeto `languages` separado. Recomendación: mantener el
arreglo tal como se distribuye y añadir `madql-core-1` allí; no introducir un segundo mecanismo de descubrimiento
para un solo token.

**No objetivos.** Este borrador no añade un segundo lenguaje de consultas (MADQL está en el archivo
complementario), un segundo compilador SQL (se reutiliza la ruta existente de `MADSQLParser`), un segundo modelo
de diseño (`layout-model` es el modelo), un almacén de credenciales en el motor ni un motor de
federación. No cambia el formato `.mad` ni la revisión del almacén.

---

## 3. La superficie propuesta de una sola ejecución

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` y `BASE` son rutas. `PROGRAM` es `-` para la entrada estándar. En `emit`, `--out -` o ningún `--out`
selecciona stdout. Una ruta que contiene espacios es un solo elemento argv; la herramienta no realiza
expansión de glob.

`mad madql run` es el flujo de trabajo independiente del objetivo: ejecuta el programa contra orígenes
vinculados por el llamador y devuelve un resultado tabular; no se requiere ningún `.mad`. `mad madql apply` es
el flujo de trabajo de edición de documentos existentes: edita un documento base y preserva su diseño y
el estado circundante. `--against DOC` en `run` resuelve opcionalmente los nombres de origen a partir de los
orígenes de un documento; no es obligatorio. `save` es un puente futuro de un programa independiente
a un `.mad` y no forma parte del primer entregable.

### 3.1 Qué hace suficiente cada versión

| Interfaz | Para qué es suficiente | Ejemplo de Chinook |
| --- | --- | --- |
| Hoy: `mad serve` | Cada paso de autoría y operación; los verbos de una sola ejecución solo leen, ejecutan y copian | Crear, añadir tablas y la unión, crear la etiqueta y los campos de datos, actualizar, exportar, guardar |
| Hoy: una sola ejecución | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Leer el documento guardado, actualizarlo, exportar CSV |
| M1a: descubrimiento y operación de una sola ejecución | JSON de `inspect`/`describe`/`query`/`refresh`/`result`, `layout emit`, archivo de credenciales | Descubrir el grafo guardado, actualizar con una vinculación, leer el resultado anterior, emitir el diseño |
| M1b: texto de consulta de una sola ejecución | `mad madql check`/`emit`/`apply` para un grafo existente | Cambiar un predicado o una unión sin tocar el diseño |
| Objetivo: ejecución independiente | `mad madql run` con vinculaciones y credenciales; sin `.mad` | Unir billing y ledger sin informe |
| M2: autoría de una sola ejecución | `mad create`, `layout check`/`apply`, verbos de composición, `export --query` | Crear desde un directorio vacío, aplicar una consulta y un diseño, exportar un nodo |

**M1a no añade una segunda ruta de autoría para diseño o composición.** Esos trabajos ya se ejecutan
mediante `mad serve`; M1a añade descubrimiento, actualización/resultado, credenciales e inspección de diseño.
M1b añade la edición de consultas MADQL. M2 añade `mad create`, `mad layout apply` y comodidades de
composición. M3 añade el binario nativo de macOS y el adaptador de iOS.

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
| `mad madql save` (futuro) | Escritura y asignación de ids del almacén | Un puente de guardado de definiciones independientes |
| `mad layout` | `layout-model` de `serve` y las nueve mutaciones | Un emisor JSON canónico; un aplicador preparado y con comprobación de conflictos |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 y §3.5 | El archivo de vinculación y el verificador de extremos; sin almacén en el motor |

El trabajo de texto de consulta y texto de diseño es la única superficie nueva sustancial del motor. Todo lo
demás es una proyección.

---

## 4. Escenarios

Cada escenario nombra el trabajo, muestra la secuencia **Distribuida** (lo que se ejecuta hoy), luego la
forma **Propuesta** de una sola ejecución y, por último, las brechas. Las secuencias distribuidas se ejecutaron contra la
compilación actual donde la §12 lo indica; las secuencias propuestas no están implementadas.

### 4.1 De un directorio vacío a un informe terminado

**Trabajo.** Descubrir el esquema de un origen, crear un informe, definir su consulta, crear un diseño
básico, actualizarlo, inspeccionar el resultado y exportar un informe terminado.

**Distribuido.** `mad serve` ya completa este trabajo. La secuencia siguiente está condensada de una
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

- El modelo de diseño (`layout-model` de `serve`, o `mad layout emit` de M1a) da cada sección y
  elemento con su vinculación de campo (`field`), sección (`section`), marco (`x`, `y`, `w`, `h`),
  tipografía y tamaño de papel. No necesita conexión.
- `export --format json-report` da el recorrido de páginas:
  `report.pages[].sections[].rows[].lines[]`, con `kind`, `frame` y `text` resuelto de cada línea.
  Prueba que los campos llegaron a la página y se renderizaron. Actualiza, así que necesita un
  origen alcanzable o una caché publicada (en el mismo proceso, `node-result`; en una sola ejecución, M1a
  `mad result`).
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

**Propuesto, M2.** La canalización solo de texto:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Brechas.** (a) La superficie de una sola ejecución no puede crear ni editar. (b) `add-element` cubre seis tipos
—etiqueta estática, campo de datos, agregado, imagen, línea, código de barras— y no los tipos de gráfico, fórmula,
clave de grupo, lista de funciones de agregado, espacio en blanco o etiqueta-enlace que declara el modelo de documento
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
(c) El modelo de diseño expone secciones y elementos, no filas: un agente puede colocar varios
elementos en diferentes desplazamientos `y` en una fila, pero no puede añadir filas a una banda. (d) No hay
primitiva de orden Z más allá de la colocación de secciones. (e) Un diseño exitoso solo se verifica
renderizando; véase §7.

**Primera versión o después.** `mad create` y `mad describe` pertenecen a M1a/M2; los tipos de elemento
y la autoría de filas faltantes pueden seguir, en el orden en que el producto los necesite. Un elemento de gráfico,
un elemento de fórmula y un elemento de clave de grupo necesitan cada uno un contrato de renderizador y una superficie de diseñador,
no solo un brazo de serve. No afirmar «paridad de diseño» hasta que pase la prueba de aceptación de la §7.

### 4.2 Abrir un documento existente, descubrirlo, cambiar una cosa y demostrar que el resto sobrevivió

**Trabajo.** Abrir un `.mad`, descubrir su contenido y capacidades, hacer un cambio dirigido,
guardarlo y verificar que sobrevivió el contenido no relacionado del informe.

**Distribuido.** `mad inspect` informa el contenedor; `mad schema` informa el esquema de cada origen;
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

**Propuesto, M2.** `mad layout apply` hace que la mitad del diseño sea editable por texto; hasta entonces, la
mitad del diseño es el `layout-model` de `serve` más sus mutaciones.

**Brechas.** No hay un resumen de contenido ni un diff distribuidos. `inspect` no puede responder «¿qué consultas
y salidas tiene este documento?» `query` no tiene ámbito de consulta en una sola ejecución. El modelo de diseño
solo está disponible mediante `serve`. Un movimiento a una ruta nueva crea un nuevo espacio de nombres de caché, así que
el documento revisado no tiene filas en caché aunque la base sí
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); la verificación debe
comparar la definición, no la caché.

### 4.3 Construir una composición a partir de informes en conexiones distintas

**Trabajo.** Construir una composición a partir de informes que usan conexiones de base de datos distintas, inspeccionar su
grafo y claves de unión, actualizarla e identificar el origen fallido cuando una conexión no está
disponible.

**Distribuido.** La autoría de composición es de `serve`:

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
([`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Propuesto, M1a.** `mad inspect --json` debe exponer el mismo grafo: tipo de documento, raíz,
`isRoot`/`isComposing`/nombre/id de cada consulta, controlador y extremo de cada hoja (nunca un
secreto), entradas ascendentes de cada consulta componedora, enlaces y salidas ordenadas. `mad refresh
--json` debe devolver el objeto de origen fallido en caso de fallo y el recuento de filas de la raíz en caso de
éxito. `mad result --query N --json` debe leer un nodo sin actualizar.

**Propuesto, M2.** Una pequeña familia de composición para que un script de shell no tenga que hablar JSON-RPC:
`mad create --empty`, `mad import DOC --report CHILD.mad [--name N]`,
`mad compose input DOC --query ID` y `mad compose outputs DOC --query ID ...`. Estas son
proyecciones de `create-empty`, `import-child`, `add-upstream` y `set-root-outputs`.

**Brechas.** (a) No hay autoría de composición ni lectura/exportación por nodo de una sola ejecución. (b) `mad schema`
imprime esquemas pero no qué consulta usa cuál. (c) El `query` de una sola ejecución resuelve un origen, no
la raíz. (d) Las anulaciones de extremo son ambiguas en una composición: `MADCLIApplyConnectionOverrides`
deriva la nueva conexión de `model.hasDatabaseSchemas.anyObject` —un conjunto sin orden—
y la aplica con `updateDatabaseWithConnection:` a la base de datos de nivel de documento, no a una
hoja con nombre. La actualización por origen no la recibe de forma fiable, así que la anulación puede
derivarse de un origen y no usarla ninguno
([`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). **Propuesto:** esas anulaciones están
definidas para un informe de un solo origen; en una composición son un error de uso a menos que
`--source ID` seleccione la hoja, y `--source` se aplica solo a esa hoja. Esto es un
cambio de comportamiento solo para el caso ambiguo, con el que ningún script correcto puede contar.

### 4.4 Ejecutar un informe guardado de forma desatendida y distinguir cero filas de un fallo

**Trabajo.** Ejecutar un informe guardado usando una vinculación de credenciales establecida, y distinguir una
ejecución exitosa con cero filas de una actualización fallida que dejó intacta una caché anterior.

**Distribuido.** `mad refresh report.mad --credentials user:pass` sale con 0 en caso de éxito y 4 ante
cualquier fallo; escribe `refreshed N rows in S s` en stderr. Por lo tanto, un éxito con cero filas
imprime `refreshed 0 rows` y sale con 0; un fallo sale con 4 e imprime el error. Con
`--quiet`, se suprime el resumen de éxito y el código de salida es la única señal. No hay
un mapa de credenciales por origen en el verbo de una sola ejecución, así que una composición con dos orígenes autenticados
de forma independiente no puede ejecutarse de forma desatendida con el binario distribuido; el mapa
`sourceCredentials` de `serve` sí puede.

La garantía de la caché de §1.2 es real: una actualización fallida deja intacto el resultado publicado anterior.
Pero `mad export` siempre actualiza primero, así que la superficie distribuida de una sola ejecución no puede
renderizar la caché superviviente tras una actualización fallida. Solo el `node-result` de `serve` lee el
resultado publicado sin actualizar. Reabrir un documento también carga su caché publicada
bajo la misma ruta; una copia en una ruta nueva no.

**Propuesto, M1a.** Adoptar el contrato de credenciales ya escrito en
[`docs/developers/data-sources.md`](data-sources.html) §3.3 y §3.5 en lugar
de inventar uno:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

El archivo tiene como clave la ruta absoluta canónica del informe y el id de consulta del origen, y
cada vinculación registra el extremo normalizado (controlador, host, puerto efectivo, base de datos y
la instancia de SQL Server cuando se usa). Una credencial se libera solo cuando el extremo efectivo
coincide con el registrado; de lo contrario, la actualización falla antes de conectar, nombra el
origen e imprime ambos extremos. El archivo tiene modo 0600 y pertenece al ejecutor. `--credentials`
se mantiene por compatibilidad, pero este borrador recomienda el archivo porque un secreto en argv es
visible en un listado de procesos.

`mad refresh --json` informa tanto el intento como el resultado actualmente disponible para la
consulta seleccionada:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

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

**Brechas.** El archivo de credenciales, la vinculación por origen y la lectura por nodo de una sola ejecución no
existen. `mad credentials add` no debe necesitar una conexión: lee los campos almacenados del origen
y normaliza el extremo. Cambiar el extremo invalida la vinculación; `apply --out
NEW` produce una ruta nueva, que por diseño no hereda ninguna vinculación.

**Abierto.** Si `mad refresh --credentials-file` debe aceptar también una anulación por origen
del extremo en la línea de comandos (el `--host` actual etc. son ambiguos en una
composición). Recomendación: `--source ID` más `--host/--port/--database`, aplicados a esa
hoja antes de la comparación de extremos, para que un operador pueda probar una réplica sin editar el
documento.

### 4.5 Ejecutar un programa MADQL independiente contra orígenes configurados

**Trabajo.** Unir dos tablas de sistemas de bases de datos distintos que nunca han aparecido en un
informe. Este es el objetivo de MADQL; no necesita un `.mad`, un grafo de informe ni un diseño.

**Invocación propuesta.** El programa es el ejemplo de §0.1 en `madql-spec.md`; `billing` se vincula
a un origen MySQL y `ledger` a PostgreSQL. El llamador aporta vinculaciones no secretas y un archivo de
credenciales separado:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

El archivo de vinculaciones contiene solo los campos de controlador y extremo; las credenciales quedan fuera de él y
fuera del programa. Una vinculación ausente o no verificada es `E_SOURCE` (salida 6); un origen que
no puede conectar o rechaza una credencial es un fallo de consulta (salida 4). `--against report.mad`
resuelve opcionalmente los nombres a partir de los orígenes de un documento; el texto del programa no cambia.
`mad madql save balance.madql --out balance.mad` es el puente futuro que guarda la
definición en un documento; no forma parte del primer entregable.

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

`--format csv` y `--format text` escriben la misma tabla; `--out` la escribe en un archivo. El
resultado es una tabla, no un `.mad`: `apply` es el flujo de trabajo de edición separado, que toma
`--against BASE --out NEW` y preserva el diseño, los grupos, los orígenes y los metadatos de la base.

**Dependencia.** Este flujo de trabajo es el objetivo aclarado y necesita la proyección independiente
del diseño del objetivo, el contrato de vinculación/autorización de origen y un ejecutor sin documento.
M1b sigue siendo la edición de documentos existentes; la ejecución independiente le sigue. El orden de hitos
de §10 por lo demás no cambia.

---

## 5. El contrato del shell y la automatización

### 5.1 Invocación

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

Las reglas permisivas del analizador distribuido se mantienen para los comandos distribuidos (§2).

### 5.2 Flujos y estado de salida

**Propuesto.** Los resultados van a stdout; el progreso, las advertencias y los diagnósticos van a stderr. Esta
ya es la convención distribuida ([`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)).
`--quiet` suprime el stderr informativo pero nunca un error. `--verbose` añade detalle al
stderr y nunca a stdout. Ningún comando lee del terminal; ningún comando pregunta.

| Salida del proceso | Significado | Se aplica a |
| --- | --- | --- |
| 0 | Éxito, incluida una actualización exitosa con cero filas | todos los comandos |
| 1 | Error de uso o de invocación | todos los comandos |
| 2 | Programa, base o documento ilegible; contenedor `.mad` incorrecto | todos los comandos |
| 3 | Base de datos inalcanzable (reservado; `serve` lo usa en su código de error JSON) | métodos de `serve` |
| 4 | Falló la actualización o la consulta | `refresh`, `export` |
| 5 | Falló la exportación o la escritura | `export`, `write` |
| 6 | MADQL inválido, semántica no admitida o conflicto de vinculación | `madql`, `layout` |
| 7 | El destino existe o falló la publicación preparada | `create`, `madql apply`, `layout apply` |

Los códigos 6 y 7 son reservas **Propuestas**. La enumeración distribuida termina en 5 y ningún despachador
usa 6 ni 7 (verificado en [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)); el `error.code` de
`serve` es el mismo vocabulario de 0 a 5 y conserva su significado. Congelar estos números solo
después de capturar el inventario de despachadores de §12 y comprobarlo contra ellos, y antes de que
`commandContractVersion` 1 anuncie cualquiera de los dos códigos.

### 5.3 Salida JSON

**Propuesto.** `--json` escribe exactamente un objeto JSON UTF-8 seguido de un único LF en
stdout, y nada más. Los diagnósticos se quedan en stderr. En una invocación bien formada, un
fallo igualmente escribe el objeto; una invocación que falla antes de que se reconozca el comando
(p. ej., una opción desconocida) puede salir con 1 con solo un mensaje en stderr. Esta es la forma de `serve`,
no una nueva: `{"ok":true,"command":"...","..."}` o
`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`.

`version --json` conserva su forma distribuida y solo gana los miembros de §2; es el único
comando cuyo JSON no es una envoltura `ok`.

`check --json` escribe:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` es `graph` o `document` según si se aportó una base.
`documentChecks` es `pending`, `passed` o `failed`. Un fallo tiene al menos un diagnóstico
con `code`, `message`, `queryId` anulable y `span` anulable; un span de texto es
`startByte`/`endByte`, base cero, desplazamientos UTF-8 con fin exclusivo. Un diagnóstico solo de documento
usa `null` para el span. Los secretos nunca aparecen en ninguna salida.

El orden de las claves no forma parte del contrato. Los consumidores analizan el objeto, no sus bytes.

### 5.4 Archivos, sobrescritura e interrupción

**Distribuido.** `export` y `write` escriben en `--out` y pueden reemplazar un archivo existente. Su
comportamiento se conserva.

**Propuesto.** Los comandos nuevos nunca sobrescriben:

- `mad create DOC` falla con el código 7 si `DOC` existe.
- `mad madql apply` y `mad layout apply` requieren que `--out NEW` no exista. No se
  proporciona edición en el mismo lugar; un llamador que la quiera escribe un archivo nuevo y reemplaza el antiguo por sí mismo.
- Las salidas de `mad layout` y `mad madql` se preparan en el sistema de archivos del destino, se reabren
  y verifican, y luego se publican con un renombrado atómico sin reemplazo
  (`renameatx_np(RENAME_EXCL)` en macOS, `renameat2(RENAME_NOREPLACE)` en Linux,
  `MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)` en Windows). Si un escritor competidor crea el
  destino primero, el comando falla con el código 7 y deja intacto al competidor.
- Ante cualquier fallo o interrupción antes del punto de confirmación, el destino queda intacto y
  la ruta de preparación se elimina cuando el proceso aún puede ejecutar la limpieza. El nombre de preparación está
  documentado para que un `SIGKILL` deje un archivo temporal identificable en lugar de medio documento.
- `mad madql apply` y `mad layout apply` no actualizan. El documento nuevo no tiene caché
  hasta que se ejecuta `mad refresh`, porque la caché tiene como clave la ruta canónica.

### 5.5 Diagnósticos y códigos estables

**Propuesto.** Los códigos centrales de MADQL están cerrados para `commandContractVersion` 1:
`E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`,
`E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`, `E_INPUT`, `E_OUTPUT`. El diseño añade
`E_LAYOUT` para un documento de diseño mal formado y reutiliza `E_BINDING` para una referencia de campo o sección
que ya no se resuelve. Las credenciales añaden `E_CREDENTIAL` para una vinculación ausente o
que no coincide, y `E_SOURCE` para un origen sin nombre o desconocido. Añadir un código es un
cambio de versión de contrato; cambiar el significado de un código es un cambio incompatible.

El mensaje humano es para una persona y puede cambiar. El código es para un script y no puede cambiar.

---

## 6. Descubrimiento y salida legible por máquina

**Propuesto.** La superficie de descubrimiento de M1a es un conjunto pequeño y estable:

- `mad inspect --json`: datos del contenedor (formato, miembros, generador, revisión del almacén,
  WAL, miniatura), tipo de documento (`standard`/`composed`), id de raíz, cada consulta con
  `isRoot`/`isComposing`/nombre, controlador y extremo no secreto de cada hoja, ids ascendentes y columnas de salida
  de cada consulta componedora, y recuentos de secciones y elementos. Nunca conecta.
- `mad describe [--query ID] --json`: token de controlador, `columns` (`key`, `name`, `table`,
  `type`) y `tables` (nombre y campos). Sin `--query`, se conserva el comportamiento distribuido de
  todas las bases de datos. Con `--query`, una hoja informa sus propias tablas de esquema y un
  nodo componedor informa `[]`.
- `mad query [--query ID] [--json]`: el SQL generado para una hoja; para una raíz componedora,
  `sql` es `""` y el JSON lleva el grafo ascendente y las salidas, igual que `serve`.
  Las vistas previas de una sola ejecución y de `serve` difieren hoy: la de una sola ejecución
  imprime el SQL de campos activos que usa la actualización (y una hoja sin campos activos falla),
  mientras que `serve` intenta primero la vista previa de todos los campos y recurre a la de
  activos. El objeto `--json` propuesto **MUST** decir qué forma informa (`mode: "refresh"` o
  `"preview"`), y una opción `--preview` **SHOULD** solicitar la forma de todos los campos. Esta es
  la única inconsistencia entre documentos de la CLI y MADQL que encontró esta revisión.
- `mad result [--query ID] [--json]`: el resultado publicado (`query`, `name`, `rowCount`,
  `columns`, `rows`) sin conexión; un nodo no actualizado es un error que lo nombra.

Esto es suficiente para que un agente responda «¿qué hay en este documento, qué puede hacer y qué
produjo la última ejecución?» sin analizar prosa.

---

## 7. Autoría y verificación del diseño

Una tabla de datos exportada no es un informe terminado. `mad export --format json` es el contrato
de datos; `json-report` añade la estructura renderizada (páginas, secciones en orden de dibujo, filas,
líneas con tipo/marco/texto). Un diseño es correcto solo cuando el recorrido de páginas produce las
secciones, filas y texto resuelto previstos.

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
§3.3-3.4b, y las mutaciones se implementan en [`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).

**Propuesto, M1a.** `mad layout emit DOC [--query ID] [--out PATH]` escribe el modelo de diseño con ámbito de consulta
como JSON canónico. Es de solo lectura y sin conexión. Es el lado «antes» de
cada diff de diseño y la entrada de una futura aplicación.

**Propuesto, M2.** `mad layout check` y `mad layout apply` aceptan ese documento de vuelta. Apply
es un reemplazo completo del diseño de la consulta seleccionada, no un RPC por control:

- Una sección o elemento con un id distinto de cero debe existir en la base y pertenecer a la consulta
  seleccionada; su identidad se conserva.
- Un id cero crea una sección o elemento nuevo; el resultado devuelve los ids asignados.
- Un elemento ausente del documento se elimina; eliminar una sección elimina sus elementos.
- Una vinculación de campo se resuelve contra la consulta seleccionada; un campo ausente es `E_BINDING`
  y se rechaza toda la edición.
- La edición se prepara, se reabre y se publica de forma atómica; las consultas no relacionadas, los metadatos
  del documento, los esquemas capturados, las conexiones y todo el diseño del documento quedan sin cambios.

Esto es deliberadamente un par de comandos, no un comando por control del diseñador. Las nueve
mutaciones de `serve` siguen siendo la API interactiva e incremental; `mad layout apply` es la
forma declarativa y diferenciable.

**Aceptación.** Aplicar `mad layout apply` a un documento; reabrirlo; `mad export --format
json-report`; afirmar que el recorrido de páginas tiene las secciones, filas, marcos y texto previstos, y
que el `layout-model` de toda otra consulta es idéntico byte a byte a su imagen anterior.

**Abierto.** Si el documento de diseño es el JSON de `layout-model` literal o una forma normalizada
con nombres estables en lugar de ids del almacén. Recomendación: empezar con el modelo literal
(los ids son estables dentro de un documento) y añadir una forma basada en nombres solo cuando se requiera portabilidad
de diseño entre documentos. La portabilidad de diseño entre documentos no está en este borrador.

---

## 8. Viabilidad por plataforma

La pregunta no es solo «¿puede ejecutarse un binario?» sino «¿puede ejecutarse la misma operación del motor?» El
motor es la parte compartida; el adaptador es el trabajo de plataforma.

**Evidencia.** El entorno de ejecución de Apple ejercitado en esta revisión es una **ejecución en el Simulador de iOS** (iPhone
17, iOS 26.0), no un dispositivo físico ni un binario nativo de macOS. Los hallazgos de Linux y Windows
provienen del código fuente versionado y de registros de compilación ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d y los flujos de trabajo); no
se ejecutaron aquí. La CLI nativa de macOS es un port propuesto, no un artefacto existente.

| Plataforma | Ejecutable de una sola ejecución | `serve` | Autoría mediante el motor | Credenciales | Evidencia y estado |
| --- | --- | --- | --- | --- | --- |
| Linux | Sí: `mad` nativo en PATH en la imagen de tiempo de ejecución ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Sí | Sí: compilan las mismas fuentes de `MADCLIServe` | Aportadas por el llamador; sin almacén | Registros de código fuente y compilación; completo para M1a |
| Windows | Sí: `mad.exe` nativo ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Sí; el shell WPF lo usa | Sí; la aplicación empaquetada incluye `mad.exe` | Administrador de credenciales de Windows para la aplicación; aportadas por el llamador para `mad` | Registros de código fuente y compilación; completo para M1a |
| macOS | **No hay binario nativo.** `CLI/build.sh` compila para el Simulador de iOS y se ejecuta mediante `xcrun simctl spawn` ([`docs/developers/cli.md`](cli.html) §4.2). | Sí, mediante la compilación de desarrollador para el simulador | Sí, pero mediante `MADocument` (un `UIDocument`) en Apple; se rechaza la `apply-connection` con ámbito de consulta y solo sin interfaz («requiere un documento sin interfaz») | Aportadas por el llamador | Solo ejecución en el simulador; port nativo propuesto |
| iOS | Sin proceso; el sandbox no tiene `exec` | No tiene sentido como proceso de larga vida | Solo el motor en proceso | Pregunta del Llavero / en la aplicación | Sin prueba en dispositivo físico; trabajo de producto |

### 8.1 macOS

Los doce frameworks ya compilan para `macosx`; la aplicación nativa lo demuestra. La pieza que falta es
un objetivo de CLI que los enlace y use `MADHeadlessDocument`, como hacen las compilaciones de Linux y Windows,
en lugar del `MADocument` de la aplicación. La compilación de desarrollador para macOS distribuida no es un
comando instalable, y el requisito del borrador original de que «cada instalación incluye un ejecutable nativo»
es una decisión de producto, no una afirmación de hecho.

**Propuesto.** O bien compilar el objetivo nativo, o bien declarar que la autoría en macOS es una función de la aplicación y no
afirmar paridad con la CLI. Recomendación: compilarlo en M3; hasta entonces, la compilación para el simulador es una
herramienta de desarrollador.

**Qué debe verificarse antes de estimar el port.** La ruta mecánica es una configuración `macosx`
de las fuentes de la CLI, `MADHeadlessDocument` en Apple, un artefacto firmado con código y una
`--smoke-test` en `Mac/build.sh`. La estimación no es honesta hasta que se comprueben estas cosas:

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

Hasta que existan esas mediciones, tratar el esfuerzo como no estimado.

### 8.2 iOS

La aplicación está en sandbox, no tiene un proceso de larga vida y no puede ejecutar otro binario. No
se probó ningún comportamiento de iOS en dispositivo físico en esta revisión; lo siguiente es diseño, y la
evidencia de Apple en el resto de este archivo es solo del simulador. Un
adaptador de iOS útil es, por lo tanto, una acción con ámbito de documento, no un shell:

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
documento pero no escribir uno nuevo. La aplicación de iOS está entre versiones y vuelve a principios de
2027; este adaptador es M3 o posterior.

### 8.3 Conformidad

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
5. Un inventario capturado de comandos/serve desde el despachador compilado, que coincida con las
   aserciones de los fixtures antes de congelar cualquiera de las dos reservas numéricas (§5.2).

---

## 9. Compatibilidad con el contrato JSON distribuido

**Propuesto.** `mad serve` no se reemplaza. Sus métodos, parámetros y respuestas siguen
siendo compatibles hacia atrás. Los miembros nuevos son aditivos. Un parámetro opcional nuevo es ignorado por un
llamador antiguo y tiene un valor predeterminado documentado para un servidor antiguo. `engine-info` gana los mismos
miembros `commandContractVersion` y `madqlVersions` que `version --json`, para que un cliente de larga
vida pueda descubrirlos una vez.

El único significado existente que debe conservarse: el `error.code` de `serve` es el vocabulario 0-5 de la CLI,
y el fallo de una actualización compuesta lleva el objeto `source`. No renumerarlo con las nuevas salidas
del proceso; los dos vocabularios difieren por diseño (§5.2).

**Abierto.** Si `mad serve` debe aceptar también un programa MADQL de una sola línea como método
(`madql-check`, `madql-apply`) para que un cliente de larga vida pueda usar el texto sin lanzar un
proceso de una sola ejecución. Recomendación: sí, pero solo después de que existan los verbos de una sola ejecución y el punto de entrada
compartido del motor; es una proyección fina, no un segundo analizador.

---

## 10. Hitos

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

El objetivo aclarado de MADQL añade una dependencia real: `mad madql run` requiere proyección independiente
del diseño, un contrato de vinculación/autorización de origen y un ejecutor sin documento. No es M1b;
M1b sigue siendo la edición de documentos existentes. La ejecución independiente sigue a M1b, y la secuencia
M1a/M1b/M2/M3 por lo demás no cambia.

---

## 11. Decisiones abiertas

1. **CLI nativa de macOS.** ¿Compilar un objetivo `macosx` o declarar la paridad de la CLI solo para Linux/Windows?
   Recomendación: compilarlo en M3, sobre `MADHeadlessDocument`, para que funcionen las operaciones
   de `serve` que solo requieren una interfaz sin gráficos.
2. **Punto de entrada de iOS.** ¿App Intent, acción de Atajos, ejecutor dentro de la aplicación o ninguno? ¿El
   Visor escribe documentos? Recomendación: autoría solo en el Diseñador, y lectura/ejecución/exportación en el Visor.
3. **Intercambio de diseño.** ¿Es el JSON de `layout-model` el intercambio, o un documento normalizado
   con nombres? Recomendación: el JSON del modelo en M2; nombres solo para portabilidad entre documentos.
4. **Creación en MADQL.** ¿Puede un programa crear un documento desde cero, o la creación sigue siendo una
   operación de la CLI/`serve`? Recomendación: creación fuera del núcleo 1 de MADQL; la CLI asigna
   ids, MADQL edita un grafo existente. `madql-spec.md` §8 mantiene esto abierto.
5. **Estado de actualización por nodo.** ¿`refresh --json` informa un recuento por nodo, o solo el
   recuento de la raíz y el origen fallido? Recomendación: recuento de la raíz más origen fallido en M1a;
   recuentos por nodo desde `result --query` hasta que el motor pueda informar éxito parcial.
6. **El secreto en argv de `--credentials`.** ¿Mantenerlo por compatibilidad, desaprobarlo en prosa o
   eliminarlo? Recomendación: mantenerlo, advertir y hacer del archivo la ruta documentada.
7. **Códigos de salida 6 y 7.** Congelarlos después del inventario de despachadores (§12). Si un comando futuro
   necesita una clase de error distinta, obtiene 8, no una renumeración.
8. **Anulaciones de extremo con ámbito de consulta.** ¿`--source` más `--host`/`--port`/`--database` en una
   composición, o ninguna anulación? Recomendación: la forma `--source`, aplicada antes de
   la comparación de extremos de la credencial.
9. **Ejecución independiente de MADQL.** El formato de vinculación de origen y la autorización, el ejecutor
   sin documento y la materialización del resultado, y el guardado en un `.mad` son las opciones abiertas en
   las decisiones 13–15 de §8 de [`madql-spec.md`](madql-spec.html). Este borrador es responsable de la invocación,
   la envoltura de resultado y los códigos de salida; no elige el diseño de vinculación ni de almacenamiento.

---

## 12. Registro de verificación

Ejecutado el 2026-12-03 con un binario compilado desde `a84df882f` (motor 9.1, `MADBuildInfo`
`r5260`; `sourceDirty` era `true` en el momento de la ejecución porque el directorio de borrador no estaba
versionado) en un **Simulador de iOS** (iPhone 17, iOS 26.0). No se ejecutó ningún dispositivo físico de iOS, binario nativo
de macOS ni binario de Linux/Windows en esta revisión.

| Comprobación | Resultado |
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
escala más allá de la ejecución de Chinook de 347 filas. El esfuerzo del port nativo de macOS no está estimado hasta que se hagan
las comprobaciones de §8.1.

### Referencias

- [`docs/developers/cli.md`](cli.html) — la guía distribuida de la CLI.
- [`docs/developers/data-sources.md`](data-sources.html) — el contrato de origen,
  conexión y credenciales; §3.5 es la vinculación desatendida que adopta este borrador.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — la
  tabla de métodos de `serve` y el límite de proceso de Windows.
- [`docs/developers/sql-entry.md`](sql-entry.html) — el analizador, resolutor, compilador
  y aplicación atómica SQL existentes; el cuerpo SELECT de MADQL los reutiliza.
- [Informes de composición](../composition.html) — el modelo por nodo. El contrato de diseño
  con ámbito de consulta, describe, node-result y exportación está en el registro interno
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — los métodos de autoría
  distribuidos; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — la comprobación de extremo a extremo.
- [`madql-spec.md`](madql-spec.html) — el lenguaje de definición de consultas y sus reglas de
  representabilidad.

## Correcciones de la etapa 2.1

Un guardado explícito de una vista previa completa la promociona mediante la transacción de recibo de generación cuando la definición no se editó después de la actualización, la vista previa no estaba limitada ni anulada, y «Guardar como» no cambia dónde se resuelve una fuente SQLite relativa. La respuesta del guardado añade `"promoted": true|false`; una publicación fallida conserva la vista previa e informa `promotionError`. Una actualización de serve puede repetir o reforzar la política de transporte con la que se abrió la sesión, pero un modo más débil, otro nombre de servidor u otro contenido de CA falla con `E_DENIED` antes de conectar. La escala decimal declarada de SQLite se conserva durante la ejecución y en las exportaciones CSV/texto.

