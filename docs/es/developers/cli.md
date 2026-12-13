---
layout: default
title: "La herramienta de línea de comandos `mad`"
description: "Consultar bases de datos e inspeccionar, actualizar y exportar informes `.mad` sin una interfaz de usuario."
lang: es-419
---

# `mad` -- la interfaz de línea de comandos de MAD Designer

Esta página describe la herramienta de línea de comandos `mad` de la Etapa 1 distribuida: la superficie de integración del motor y la forma más rápida de consultar una base de datos o ejercitar un documento `.mad` sin la aplicación. Lee primero la especificación del formato si el contenedor y el almacén son nuevos para ti.

El mismo árbol `CLI/Source` compila un binario nativo de macOS (`./Mac/build.sh --cli`), la imagen de ejecución de Linux y `mad.exe` de Windows. La ruta de datos -- abrir el documento, ejecutar la consulta, llenar la caché, renderizar el informe -- está casi por completo libre de UIKit, que es lo que hace que la CLI sea portátil. El binario también se incluye en `MAD Designer.app/Contents/MacOS/mad`.

---

## 1. Alcance

**Distribuido en la Etapa 1.** Un único binario, `mad`, con una superficie de comandos respaldada por un registro:

- descubrimiento y automatización: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats list|show`, `locales list`;
- MADQL independiente: `run` (`madql run`), `check` (`madql check`), `plan` (`madql plan`), `sources list|show|test|schema`, y el `demo` sin conexión;
- informes existentes: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`;
- credenciales: `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`.

Los comandos son entradas de un único registro (`MADCLICommandRegistry`), y `help`, `capabilities`, `contract` y `completion` se generan a partir de él. Un comando que no está en el registro no puede ejecutarse.

**Aplazado, deliberadamente.** La creación y edición de documentos (`create`, `madql save`, `madql emit`, `madql apply`, `layout`, `compose`, `labels`), los trabajos y la entrega (`job`), el `shell` interactivo y `mcp` pertenecen a las Etapas 2 y 3. No están implementados y no se anuncian en `capabilities` ni en `contract`.

**Todavía distribuido.** `mad serve` conserva su protocolo JSON delimitado por saltos de línea, que es el contrato de máquina que usa el shell de Windows (véase §3.9). No forma parte de la superficie basada en el registro, así que no tiene entrada en `capabilities` ni esquema en `contract`.

---

## 2. Por qué primero una CLI

| | CLI | Aplicación de Mac |
|---|---|---|
| Necesita un kit de herramientas de interfaz | no | AppKit (reescritura) o Catalyst (rechazado) |
| Necesita que los frameworks sean portables | **sí** | sí |
| Necesita que la caché de filas sea portable | **sí** | sí |
| Necesita que `.mad` esté definido | **sí** | sí |
| Entrega algo que pediste | sí | sí |
| Trabajo que se descarta si el formato cambia | ninguno | la interfaz |

Todo lo que la aplicación de Mac necesita para existir -- frameworks portables, un
formato de archivo definido, bibliotecas compiladas para más de una plataforma -- la CLI lo necesita
primero. Hacer primero el port de la interfaz sería la forma cara de descubrir los mismos
problemas. La aplicación de Mac sigue siendo una decisión separada, tomada más adelante, con los
frameworks ya portables.

---

## 3. Superficie de comandos

```
mad <command> [subcommand] [options] [operands]
```

El comando es la ruta más larga registrada en `MADCLICommandRegistry`. Las opciones aceptan `--name value` y `--name=value`, antes o después de los operandos; `--` termina el análisis de opciones; una opción escalar repetida es un error de uso; una opción desconocida es un error de uso. `-o` y `-f` se aceptan para `--out` y `--format`. `mad <command> --help` escribe la ayuda de ese comando y sale con 0.

Opciones globales:

| Opción | Significado |
|---|---|
| `--json` | Escribir exactamente un objeto JSON y un LF en stdout. |
| `--quiet` | Suprimir la información de stderr; los errores aún se imprimen. |
| `--verbose` | Añadir detalle a stderr. |
| `--non-interactive` | Rechazar solicitudes y entrada interactiva antes de cualquier E/S. |
| `--locale TAG` | Seleccionar un idioma humano: en, zh-Hans, ja, pt-BR, de, es. |
| `--color MODE` | `auto`, `always` o `never`; se respeta `NO_COLOR`. |
| `--no-color` | Igual que `--color never`. |
| `--help` | Imprimir la ayuda de este comando y salir con 0. |

El texto orientado a máquina es invariante: los nombres de comando, las opciones, las palabras clave de MADQL, las claves JSON, los códigos de error, las etiquetas de tipo, los códigos de salida y las claves CSV no cambian con `--locale`. La ayuda humana, los diagnósticos con un ID de mensaje del catálogo, las solicitudes y los encabezados de tabla sí.

### 3.1 Descubrimiento y automatización

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]` imprime la ayuda general o el uso, las opciones y los ejemplos de un comando.
- `version` imprime la identidad de la aplicación, la versión y revisión del motor, el commit y la línea del contrato de comandos; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, `appVersion`, `commandContractVersion`, `madqlVersions` y `capabilities`.
- `capabilities` lista los comandos, los tokens de controlador (con sus identificadores almacenados), los exportadores de documentos, los formatos de fila, los límites, las versiones de MADQL, los perfiles de gramática, las configuraciones regionales y los alias; `--json` es la forma para máquina.
- `contract [COMMAND...]` imprime un JSON Schema para la entrada, el sobre de éxito y el sobre de fallo de cada comando.
- `completion bash|zsh|fish|powershell` imprime un script de finalización generado a partir del registro.
- `doctor [DOC]` comprueba la identidad de compilación, el directorio de caché, los controladores enlazados, los exportadores y el catálogo de mensajes; con un documento, también comprueba la preparación de ese documento.
- `formats list|show` distingue los exportadores de documentos de los formatos de fila.
- `locales list` informa el catálogo seleccionado y todos los idiomas instalados.
- `demo [--out DIR]` escribe dos bases de datos SQLite, un archivo de vinculaciones y un programa MADQL ejecutable. Sin `--out`, ejecuta el programa en un directorio temporal y lo elimina; con `--out`, el directorio no debe existir.

### 3.2 Ejecutar un programa MADQL

`run PROGRAM` analiza el programa completo, lo comprueba, se conecta a cada origen que lee una consulta y devuelve las filas de la raíz. `PROGRAM` es una ruta, o `-` para la entrada estándar. Los nombres de origen se vinculan con `--bindings FILE`; `--against DOC` los resuelve desde las consultas hoja de un documento, y las dos opciones son mutuamente excluyentes. Cuando no se da ninguna, `mad run` busca `sources.json` junto al programa.

Las credenciales están separadas de las vinculaciones: el archivo de vinculaciones solo contiene campos de controlador y extremo. Selecciona un modo de credenciales (§3.4): `--store user`, `--credential-map` con `--credential-dir`, `--prompt`, `--credentials-stdin`, o `--user` con `--password-stdin`. La entrada de un solo uso redirigida también necesita `--expect-endpoint`. La CLI resuelve cada origen que lleva contraseña antes de abrir la primera conexión.

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":1,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` realiza las comprobaciones de gramática, símbolos, referencias y salida, además de las comprobaciones de vinculación cuando se suministran vinculaciones o `--against`. `plan PROGRAM` imprime las etapas de ejecución y el SQL de origen generado sin leer filas. Ambos aceptan `--live`, que lee metadatos de catálogo autorizados para comprobar campos y tipos físicos; ninguno se conecta a menos que se dé `--live`.

Las opciones no compatibles de la Etapa 1 fallan en lugar de hacer algo aproximado: `--for-save` es una comprobación de guardado de la Etapa 2, `--snapshot` no está implementado, y `--param`/`--params` se rechazan porque MADQL 1 no tiene ranuras de parámetros declaradas. Cada una es `E_UNSUPPORTED` con estado de salida 6.

Los límites de recursos son `--timeout-ms`, `--max-rows`, `--max-bytes` y `--max-temp-bytes`; cruzar uno cancela la lectura y falla sin devolver un registro de éxito. `capabilities` informa los valores predeterminados de la compilación. `--limit` y `--offset` paginan las filas devueltas, y `--columns` selecciona y ordena las claves de salida. Para los formatos de datos CSV, JSON y NDJSON, un offset necesita un `ORDER BY` explícito en la consulta raíz; usa uno para una página estable en todos los formatos.

El ejecutor lee cada consulta hoja una vez. La proyección, las uniones, los predicados y la ordenación de una hoja simple se empujan a su origen; una hoja de agregado lee sus campos referenciados y agrega localmente. Las consultas componedoras, la agrupación y la agregación se ejecutan sobre una base de datos SQLite temporal aislada (directorio con modo 0700, base de datos con modo 0600), que se elimina en cada ruta de salida. No se escribe nada en una caché de informe, y los orígenes son lecturas independientes, no una transacción: el resultado no es una instantánea consistente entre orígenes.

### 3.3 Trabajar con informes

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json` lee el contenedor e informa el grafo de composición, los orígenes y el estado de la caché; nunca se conecta. El `mad inspect DOC` heredado conserva su informe de contenedor distribuido.
- `schema` imprime el esquema capturado de cada origen del documento, sin conexión.
- `describe` lista las tablas, los campos capturados y las claves de salida de una consulta. `query` con `--query ID` o `--root` imprime el SQL generado de ese nodo, o el grafo ascendente de un nodo componedor; el `mad query DOC` heredado conserva su salida de consulta principal distribuida.
- `validate` comprueba la integridad del documento; `--live` también compara las tablas y los campos referenciados con el catálogo en vivo.
- Un nodo se selecciona con el segundo operando `NODE`, `--query ID` (el identificador decimal de consulta) o `--root`; las formas son mutuamente excluyentes. Sin selección, se usa la consulta principal o predeterminada del documento.

`refresh` se conecta a los orígenes, ejecuta la actualización y publica un nuevo resultado. `--json` informa tanto el intento como el resultado disponible actualmente:

```
{"ok":true,"command":"refresh","commandContractVersion":1,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"}}
```

**Anulaciones de extremo.** `mad refresh` también acepta `--source ID`, `--host H`, `--port N` (1-65535) y `--database D` para una conexión desechable. `--source` es un identificador de consulta o el nombre de un origen hoja y debe acompañar al menos a una opción de extremo; un documento con un solo origen hoja puede omitirlo, y un documento con varios orígenes hoja debe nombrar uno. La anulación nunca edita el documento ni reescribe una vinculación de credencial: un perfil guardado o una vinculación del mapa de servicio sigue fijando su extremo almacenado, por lo que falla cerrado con `endpoint_mismatch`. Combine una anulación con `--prompt`, `--credentials-stdin`/`--password-stdin` más `--expect-endpoint`, o reprovisione el mapa de servicio para el nuevo extremo. Un origen SQLite rechaza `--host`, `--port` y `--database` con `E_USAGE`.

La forma heredada `mad refresh DOC --host ...` (sin otra opción de la Etapa 1) permanece en la ruta heredada, donde viven las antiguas anulaciones globales; añada `--json` u otra opción de la Etapa 1 para alcanzar la semántica por origen. Las formas heredadas no instalan la política de transporte gestionada y conservan la conexión no gestionada original; el valor verificado descrito arriba se aplica a la superficie de la Etapa 1. Una actualización de `serve` guarda la definición actual antes de publicar, para que el recibo nombre la definición que verá una lectura posterior del archivo.

Un éxito con cero filas publica una nueva generación con cero filas y sale con 0. Una actualización fallida deja intacta la generación anterior y la informa bajo `available`.

`result` lee la caché publicada sin conectarse. `--summary` devuelve metadatos y columnas pero ninguna fila; `--limit`, `--offset`, `--columns`, `--format`, `--out` y `--vertical` funcionan como en una ejecución. Un documento sin actualizar es `E_NO_RESULT` con salida 4.

**Generaciones.** Una actualización escribe un recibo, `generation.json`, junto a la caché de filas. El recibo nombra la generación raíz y la de cada nodo no raíz, su hora de publicación, la huella de la definición del documento y el mapa de columnas retenido. `--generation TOKEN` lee exactamente esa publicación y falla con `E_GENERATION` en lugar de sustituir una más nueva; el token debe pertenecer al nodo seleccionado, y un documento cuya definición cambió después de la publicación es `E_STALE`. `--cached` lee la última generación compatible y no se conecta a nada. `--cached` y `--generation` son mutuamente excluyentes.

`--max-age-seconds N` compara la hora actual solo con la hora de publicación del recibo -- no con la hora de obtención de filas ni con una hora de modificación de archivo -- y falla con `E_STALE` cuando la publicación es más antigua que N segundos. Un recibo ausente, o una hora de publicación con más de cinco minutos en el futuro, también falla. Una caché escrita antes de que existiera el recibo es legible como la última generación; una lectura fijada sobre una de ellas falla y pide una actualización con esta compilación.

Las filas de un nodo no raíz no sobreviven a un reinicio del proceso. `result --query N` (y `export --query N --cached`) instala la generación del nodo nombrada por el recibo, y por eso un resultado de nodo requiere una actualización realizada por esta compilación (heredada o de la Etapa 1). Sin un recibo, solo la última caché de la raíz es legible.

### 3.4 Credenciales

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status` informa la ruta del almacén, la revisión y el proveedor sin desbloquearlo.
- `add` crea un perfil nativo y lo vincula a un origen; acepta los mismos modos de entrada de un solo uso que una ejecución.
- `list` y `check` muestran el estado redactado de las vinculaciones y comprueban previamente cada vinculación requerida sin conectarse. Ambos leen un almacén nativo o un mapa de servicio.
- `remove`, `link`, `uses`, `rotate`, `enable`, `disable` y `delete` gestionan un perfil o una vinculación exactos.
- `template` escribe un mapa de servicio deshabilitado para los orígenes de un documento o archivo de vinculaciones; nunca contiene un secreto.

Se selecciona un modo de credenciales por comando, y solo uno. `--store user` selecciona el almacén de usuario del sistema operativo. `--credential-map FILE` selecciona un mapa de servicio y necesita `--credential-dir DIR` o un `CREDENTIALS_DIRECTORY` de systemd. `--prompt` lee un nombre de usuario y una contraseña oculta del terminal de control, `--credentials-stdin` lee un JSON `{user,password}`, y `--password-stdin` lee solo la contraseña cuando `--user` aporta el nombre. `--non-interactive` rechaza `--prompt` antes de cualquier E/S. Las contraseñas nunca se aceptan en argv.

| Proveedor | Seleccionado por | Almacenamiento |
|---|---|---|
| Llavero de Apple | `--store user` en macOS | elementos de contraseña genéricos, solo del dispositivo, sin sincronización |
| Administrador de credenciales de Windows | `--store user` en Windows | `CRED_TYPE_GENERIC` bajo `MAD/v2/<profile>/<version>` |
| Mapa de servicio | `--credential-map` | archivos de sobre de secreto de solo lectura en el directorio de credenciales |
| Sin almacén nativo | `--store user` en Linux | no disponible, informado con el motivo estable `libsecret_absent` |

El perfil nativo registra el extremo normalizado y una versión del secreto; una vinculación registra el ámbito del almacén, el tipo, la ruta canónica, la clave de origen y el extremo esperado. Una credencial solo se libera cuando el extremo efectivo aún coincide con la vinculación y el perfil. `sources show` imprime la huella del extremo, y `--expect-endpoint` en la entrada de un solo uso redirigida requiere ese digest SHA-256. El digest es una ayuda para la comparación; la vinculación protegida es la autoridad. Esta compilación exige la verificación de la cadena de certificados y del nombre del servidor para el acceso de red gestionado; MySQL y PostgreSQL aplican la política solicitada, FreeTDS devuelve E_UNSUPPORTED para verify-full/verify-ca que no puede verificar y no hay degradación silenciosa. Los orígenes de red usan verify-full de forma predeterminada.

`--credentials USER:PASS` permanece en la forma heredada de `refresh` y `export`, los comandos distribuidos que se conectan. Se excluye de la nueva ayuda, los ejemplos y `capabilities`, se redacta de los errores de análisis y lo rechaza cada comando de la Etapa 1. La compilación de Windows no tiene solicitud interactiva; usa un mapa de servicio o entrada de un solo uso. Linux no tiene almacén de usuario nativo; los mapas de servicio y la entrada de un solo uso funcionan sin sesión de escritorio. Garantías de seguridad y precisión: una actualización es una transacción con bloqueo, instantánea, publicación por etapas y un recibo duradero y validado; un fallo antes de la confirmación restaura la publicación anterior, y un lector nunca mezcla metadatos con filas ajenas. Un recibo presente pero malformado o incoherente es `E_GENERATION`; un recibo totalmente ausente es la forma heredada. Los decimales exactos admiten 38 dígitos significativos; los valores no representables fallan con `E_UNREPRESENTABLE`; `AVG` devuelve seis decimales. Las marcas de tiempo de PostgreSQL conservan fracciones y desplazamientos. Los perfiles gestionados exigen la confianza del sistema y rechazan una CA portátil con `unsafe_trust`; los mapas de servicio se abren una vez y se rechazan enlaces simbólicos, enlaces físicos adicionales, propietario, permisos privados, tamaño y reparse/DACL de Windows.

### 3.5 Filas en el terminal

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| Formato | Escribe | Filas |
|---|---|---|
| `table` | tabla de terminal alineada; columnas numéricas alineadas a la derecha | las primeras 25 por omisión |
| `text` | el mismo diseño sin color ANSI | las primeras 25 por omisión |
| `csv` | RFC 4180, encabezado de las claves de salida, NULL como vacío | todas las filas de la página |
| `json` | objeto de resultado con tipo: columns, rows, rowCount, returned, truncated | todas las filas de la página |
| `ndjson` | registros de esquema, fila y fin | todas las filas de la página |

Los formatos table y text nunca preguntan al terminal por su tamaño: el ancho predeterminado es 120 celdas y `--width` establece otro. Las celdas se miden en celdas de visualización, así que CJK, marcas combinantes y emoji se mantienen alineados; una celda demasiado ancha se trunca en un límite de grafema con puntos suspensivos. NULL es el marcador `NULL`, una cadena vacía es `""`, y cero y falso son `0` y `false`. Una página de table o text muestra 25 filas a menos que `--limit` indique otra cosa; un `--limit 0` explícito muestra solo las columnas. La línea final informa el total y si se mostraron filas o están disponibles. `--vertical` escribe un bloque `key: value` por registro.

CSV, JSON y NDJSON son formatos de datos: llevan cada fila de la página de resultados y sus valores son invariantes (decimales exactos y enteros inseguros como cadenas, binario como base64, instantes como RFC 3339, NULL como null). `--format json` escribe el objeto de resultado desnudo; `--json` escribe el sobre del comando. En `run` y `result`, combinar `--json` con un `--format` que no sea JSON es un error de uso; `export --json` escribe el sobre solo cuando el artefacto tiene su propio `--out`. La salida es UTF-8, nunca coloreada a menos que se dé `--color always`, e idéntica cuando se canaliza.

### 3.6 Sobre JSON y códigos de salida

Con `--json`, un comando escribe un objeto y un LF en stdout. Los diagnósticos se quedan en stderr. Un sobre de éxito fusiona el cuerpo del comando:

```
{"ok":true,"command":"validate","commandContractVersion":1,"valid":true,"diagnostics":[],"warnings":[]}
```

Un fallo conserva el mismo sobre y añade un error con tipo:

```
{"ok":false,"command":"check","commandContractVersion":1,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json` es el único comando cuyo JSON no es un sobre `ok`: conserva su objeto de identidad distribuido y gana los miembros de la Etapa 1 de forma aditiva. Los objetos de error pueden llevar `reason`, `phase`, `messageId`, `arguments`, `queryId`, `source`, `field` y un `span` UTF-8 de base cero y fin exclusivo cuando el comando los conoce. Los nombres de comando, los códigos, las claves y los estados de salida son estables; el mensaje humano puede cambiar.

| Salida | Significado |
|---|---|
| 0 | Éxito, incluido un resultado con cero filas |
| 1 | Error de uso o de invocación |
| 2 | Programa, archivo de vinculaciones o documento ilegible |
| 3 | Reservado para la semántica de métodos de `serve`; no lo usa un proceso de una sola ejecución |
| 4 | Fallo de origen, credencial, consulta, límite, tiempo de espera, resultado ausente, generación obsoleta o fijación de generación |
| 5 | Fallo de salida, exportación o escritura |
| 6 | Validación, semántica no compatible o conflicto de vinculación |
| 7 | Conflicto, incluido un destino existente con `--no-clobber` |
| 8 | Denegado |
| 9 | Fallo interno |
| 130 | Cancelado (incluido SIGINT) |

Una invocación con forma heredada de un comando distribuido conserva sus significados 0-5 y su texto distribuidos, como se describe en §3.9.

### 3.7 Formatos de exportación y `write`

`mad export` actualiza el documento a menos que `--cached` o `--generation` seleccionen el resultado publicado. Antes de esa actualización resuelve el formato, comprueba la disponibilidad y las opciones requeridas, rechaza un destino que sea el documento, un directorio o un enlace fijo al documento, crea el directorio principal y verifica que acepte un archivo. Por tanto, un fallo de destino deja intacta la generación anterior. Luego escribe a través del registro de exportadores (§5.3): cada formato es una clase registrada con `MADReportExporterRegistry`, y el texto de uso nombra lo que tenga la compilación.

| Formato | Escribe | Dónde se ejecuta |
|---|---|---|
| `pdf` | el informe renderizado (páginas, dibujado) | Apple: Core Graphics; Linux y Windows: Cairo y FreeType; dice por qué cuando falta el escritor |
| `html` | el informe renderizado como un archivo HTML, una caja de página por página, impreso desde un navegador | todas las plataformas |
| `html-flow` | el informe renderizado como HTML refluible, una tabla por sección | todas las plataformas |
| `text` | las filas como una tabla de ancho fijo | todas las plataformas |
| `csv` | las filas como CSV RFC 4180 | todas las plataformas |
| `json` | el esquema y las filas como JSON | todas las plataformas |
| `json-report` | `json` más las secciones del informe renderizado | todas las plataformas |

`--out` es opcional para los formatos de Foundation -- ausente, o `-`, escribe la salida estándar -- y obligatorio para `pdf`. Los formatos de Foundation escriben los mismos bytes en Apple, Linux y Windows para el mismo documento (`Linux/README.md`; las exportaciones del fixture de London de las plataformas se comparan como iguales por digest).

**El orden definido.** El orden de los grupos en la exportación forma parte de ese contrato, así que es un orden definido, no el de la plataforma: las claves de texto se comparan sin distinguir mayúsculas, luego por orden de punto de código sobre los bytes UTF-8. El plegado de mayúsculas es el plegado simple (uno a uno) de mayúsculas de Unicode 17.0.0, mantenido como una tabla versionada (`MADStringOrderingTable` en `MADFoundation/Source/NSString+Comparison.m`, generada a partir de las entradas de estado C/S de `CaseFolding.txt` del UCD) -- ASCII y todos los pares Unicode que la tabla mapea se pliegan; cualquier otra cosa, incluidos los diacríticos, se compara como su propio punto de código. Debido a que el plegado lleva cada letra al rango de minúsculas, que sigue a cada byte de puntuación ASCII, una clave que comienza con puntuación (`[1997] Black Light Syndrome`) se ordena antes que una que comienza con palabra (`Core`) -- el mismo lugar donde SQLite `NOCASE` la coloca. UTF-8 preserva el orden de puntos de código, así que la comparación de bytes es la comparación de puntos de código. Un comparador (`-[NSString mad_orderedCompare:]` y su núcleo C `MADStringOrderedCompareUTF8`) impulsa los tres sitios: la colación `LSASC` de la caché, los descriptores de ordenación en memoria (`MADDataTypeSelectorForSorting`), y la comparación de límites de grupo del formateador de informes. El orden es determinista entre plataformas, versiones de sistema operativo y configuraciones regionales; cambió del orden localizado el 2026-10-25, así que las exportaciones anteriores a esa fecha no se comparan como iguales con las posteriores.

**`json-report`** es el mismo esquema con el informe renderizado como un miembro `report`: páginas, las secciones de cada página en orden de dibujo (tipo, nivel de grupo, visibilidad), las filas de cada sección, y el tipo de elemento, marco y texto resuelto de cada línea. Es lo que leen las pruebas y un renderizador, y es la propia estructura del renderizador -- el recorrido de páginas sin nada dibujado -- así que no puede desviarse de lo que muestra un PDF. El marco es donde se asienta la línea **en la página** (el marco del elemento desplazado por su sección), que es lo que necesita un renderizador o un navegador. La mitad de renderizado se compila en Linux y Windows ahora, así que este formato se ejecuta en las tres plataformas.

**`html`** es el artefacto con forma de página que imprime un navegador: una caja de página CSS por cada página recorrida, cada elemento posicionado de forma absoluta en su marco, su texto resuelto en la fuente, tamaño, grosor, inclinación, decoración y alineación propios del elemento. La regla de salto de línea es la del renderizador (`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow: hidden; text-overflow: ellipsis`). Es un archivo UTF-8 con un bloque de estilo incrustado y sin script. **`html-flow`** es el mismo informe con las páginas eliminadas: un `<section>` por sección de informe, un `<table>` por sección, un `<td>` por elemento, el mobiliario de página emitido una vez, y una clase generada por cada estilo de elemento distinto. Es una vista de lectura; `json` es el contrato de datos. Ninguno lleva colores (las columnas de color del almacén no tienen lector en ninguna plataforma hoy) ni imágenes en Linux y Windows (la ruta de Apple las dibuja desde `UIImage`; una exportación sin interfaz coloca la caja vacía).

El renderizado a PDF pasa por `MADPrintPageRenderer` en Apple; el contenedor de la hoja de compartir `MADActivityItemProviderPdf` es su otro llamador, y `MADActivityItemProviderDelegate.h` es el protocolo con el que habla. Los tres viven en el framework `MAD` en lugar de en la aplicación. El escritor sin interfaz es `MADReportExporterPDFCairo`, que dibuja las mismas páginas recorridas con Cairo y FreeType a partir de las caras Liberation incluidas.

### 3.7.1 `mad write <doc.mad> --out <copy.mad>`

Escribe el documento como un `.mad` -- una *copia*: el directorio interno en el que se
leyó el documento, archivado de nuevo con la cabecera v1.  No edita el documento que leyó,
y la CLI sigue sin diseñar documentos (§1); para lo que sirve este verbo es para el
requisito de identidad de bytes -- el mismo documento escrito en dos plataformas debe ser el
mismo archivo -- y el fixture de ida y vuelta de §6.1, que necesita un escritor que un script pueda ejecutar.

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible` fija lo que el reloj y el sistema de archivos estamparían de otro modo en el
archivo: una hora de modificación fija (2001-01-12T00:00:00Z, el instante al que la exportación PDF
fija sus fechas), propietario y grupo 0, y un recorrido de miembros ordenado
(`MADArchiveManager.reproducible`).  Sin él se escribe un guardado ordinario, con los
metadatos reales de los miembros.  El documento se abre de forma headless en ambas plataformas
(`MADHeadlessDocument`), así que los dos lados de la comparación ejecutan el mismo escritor, y
el mismo documento escribe los mismos bytes allí (16,261 bytes en el fixture de London,
`Linux/README.md`).

### 3.8 Localización

La CLI distribuye un registro de mensajes, `CLI/Resources/Messages.json`, con un ID, texto en inglés, una nota para el traductor y variantes por idioma para cada cadena catalogada orientada a humanos. Los detalles de diagnóstico sin entrada en el catálogo vuelven al inglés; las máquinas los identifican por el código de error estable y el `messageId`. `--locale` prevalece sobre `MAD_LOCALE`, que prevalece sobre la preferencia de la plataforma y luego sobre `en`; una etiqueta exacta solo recurre a un padre compatible. Un catálogo se carga desde `MAD_CLI_MESSAGES`, el directorio `Resources` del ejecutable, `../share/mad/messages` o el árbol de compilación, y el texto del registro en inglés es el último respaldo. Una etiqueta explícitamente no compatible falla antes de trabajar. `locales list` informa lo que está instalado. Las opciones de presentación de informes (`--report-locale`, `--labels`, `--time-zone`) no forman parte de la Etapa 1.

### 3.9 Compatibilidad heredada y `serve`

Los siete comandos distribuidos (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`) conservan su argv, texto y estado de salida distribuidos cuando se invocan en su forma heredada. Los fixtures capturados en `CLI/Tests/Fixtures/legacy/` fijan argv, stdout, stderr y estado. `version` y `help` siempre se ejecutan a través del registro; `version --json` conserva su objeto de identidad distribuido y gana miembros. Añadir una nueva opción de la Etapa 1 enruta el mismo comando por la ruta más rica; una invocación heredada conserva su tolerancia a las opciones repetidas. `serve` es siempre el protocolo heredado: lee una solicitud JSON por línea y escribe una respuesta por línea, y es la frontera de proceso que usa el shell WPF de Windows. Se documenta en [el registro de compilación de Windows](build/windows.html) §6d.

`--credentials USER:PASS` es la opción de credenciales heredada y permanece solo en esta ruta heredada. Todo lo nuevo usa los modos de §3.4.

### 3.10 Límites actuales

- Sin creación ni edición de documentos: `create`, `madql save`, `madql emit`, `madql apply`, `layout`, `compose`, `labels`, `diff` y `sources capture/compare/apply` son las Etapas 2 y 3.
- Sin trabajos, shell interactivo ni host de agentes: `job`, `shell` y `mcp` no están implementados.
- Sin parámetros: `--param` y `--params` se rechazan con `E_UNSUPPORTED`.
- La compilación de desarrollo para el Simulador de iOS (`CLI/build.sh`) usa `MADocument` y no puede instalar una política de transporte; una actualización de documento de red allí devuelve `E_UNSUPPORTED`. La CLI nativa de macOS y el motor headless de Linux/Windows usan `MADHeadlessDocument` y aplican la política.
- SQL Server no puede exigir cifrado ni verificar la cadena de certificados o el nombre del servidor con FreeTDS; require, verify-full y verify-ca gestionados devuelven E_UNSUPPORTED. El verify-full de MySQL también rechaza nombres de loopback porque el cliente incluido omite allí la verificación del nombre; use un nombre que no sea loopback con un certificado de confianza.
- Un resultado de nodo no raíz requiere el recibo de generación escrito por esta compilación; sin uno, solo la última caché de la raíz es legible.
- La localización con ámbito de informe (`--report-locale`, `--labels`, `--time-zone`) y la traducción de etiquetas no están implementadas.
- Los títulos de ayuda y los resúmenes de comando de la CLI están traducidos; las descripciones individuales de opciones y los diagnósticos no catalogados vuelven al inglés, pendientes de revisión por hablantes nativos.
- Una sustitución de endpoint en refresh se rechaza cuando la hoja comparte una definición de base de datos con otra hoja, porque reescribir esa fila redirigiría la conexión hermana mientras su vinculación sigue fijando el endpoint antiguo. MySQL no tiene `FULL JOIN`; esa unión se rechaza en vez de emularse.

---

## 4. Qué debe existir antes de poder construir la CLI

La ruta de datos ya está casi libre de UIKit. Esto está medido, no estimado:

| Framework | Archivos que importan UIKit | Necesitado por la CLI |
|---|---|---|
| `MADDataStructures` | 0 / 37 | sí |
| `MADFileManager` | 0 / 31 | sí |
| `MADSqlite3` | 0 / 65 | sí |
| `MADMySQL` | 0 / 42 | sí |
| `MADTds` / `MADTdsClient` | 0 / 3, 0 / 9 | sí |
| `MADFoundation` | 4 / 66 | sí |
| `MADAPI` | 3 / 34 | en parte |
| `MAD` | 28 / 464 | en parte |

Cuatro archivos en `MADFoundation` llevan toda la dependencia de UIKit del framework base:

| Archivo | Uso de UIKit | Disposición |
|---|---|---|
| `MADApplication.{h,m}` | un contenedor de `UIApplication` | incluido; AppDelegate devuelve nil y el uso de UIKit está protegido |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | una llamada; devolver 2.0 fuera de iOS |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | una función, protegida por `#if TARGET_OS_IPHONE` |

El autor ya señaló el último (`MADOperation.m:21`): *"Wish I didn't have to
import UIApplication here, but it's really the cleanest way."* Para una compilación headless no
es la forma más limpia, y es el único lugar en el framework base donde eso es
cierto.

Los tres archivos de UIKit de `MADAPI` son *controladores de vista* de conexión y simplemente no forman
parte de un objetivo headless.

### 4.1 El núcleo de actualización debe moverse

La única pieza sustantiva de trabajo es esta. La orquestación de actualización está **en el objetivo de la aplicación,
no en un framework**:

| Archivo | Líneas | Símbolos de UIKit | Rol |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | construye el SQL, lo ejecuta, escribe la caché |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | recarga del lado de la interfaz |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | recarga del lado de la interfaz |

`MADOperationRefresh.m` solo importa `MADAPI`, `MADFoundation` y `MAD`, y no toca
nada de UIKit. Ya es el verbo de actualización de la CLI; simplemente está en el objetivo equivocado. Se
mueve al framework `MAD`, y las dos operaciones `Reload` se quedan en la aplicación,
que es lo que sus nombres han estado diciendo todo el tiempo.

### 4.2 El objetivo headless

Una configuración de compilación de `MADFoundation`, `MADAPI` y `MAD` que compila sin
UIKit, más el propio objetivo de la CLI. Mecánicamente, esto es `SUPPORTED_PLATFORMS` extendido
con `macosx`, las rutas de búsqueda de bibliotecas por SDK de `LIBRARIES.md` §6, y las tres
exclusiones a nivel de archivo anteriores.

**Hecho en Linux, 2026-10-16** (`MAD_LINUX.md` §9 Fase D), y hecho de esta manera: el
objetivo headless es los doce frameworks compilados por `Linux/CMakeLists.txt` contra
GNUstep, y la CLI es un objetivo junto a ellos. La pieza que §4.1 asignó al framework
`MAD` -- la cadena de actualización -- se movió allí, y la pieza que no anticipó --
`MADocument`, un `UIDocument`, sobre el cual se construyó `MADCLIDocument` -- se responde con
`MADHeadlessDocument` detrás de `MADDocumentDataProtocol`: la misma mitad de datos, sin
ciclo de vida de documento y nada que renderizar. `inspect`, `schema`, `query` y `refresh`
son las mismas fuentes en todas las plataformas; `export` está en la costura en todas partes.
El objetivo nativo de macOS se distribuyó con la Etapa 1: `./Mac/build.sh --cli` compila
`Mac/build/mad-cli/mad` a partir de las mismas fuentes, enlazado contra los doce frameworks
de `macosx`, y el paquete de la aplicación lleva el mismo binario en
`MAD Designer.app/Contents/MacOS/mad`.

---

## 5. Diseño

### 5.1 Un binario, sin frameworks en el camino

`mad` enlaza los frameworks headless directamente. No carga el paquete de la aplicación,
y no debe requerir que el modelo de Core Data esté presente en una fase de compilación --
una restricción con la que la suite de pruebas ya se ha encontrado (véase la nota sobre
`MADTestReportFormatter` en la memoria del proyecto).

### 5.2 El verbo de actualización reutiliza la ruta medida

`mad refresh` debe llamar al mismo código que llama la aplicación:
`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:`
→ `<MADDataTableWriting>`. No debe reimplementarlo. El benchmark añadido en
`MADDataTableFastBenchmarkTests` mide exactamente esta ruta a 200,000 filas
(1.16 s de ingesta, 2.5 MB transitorios), así que una CLI que la degrade aparecerá como una
prueba fallida en lugar de como una queja de usuario.

### 5.3 La exportación es un protocolo, no un switch

`MAD_FORMAT.md` describe documentos; los documentos contienen elementos de informe. La exportación debe
ser un punto extensible, que coincida con el objetivo declarado del proyecto de que los desarrolladores
"creen nuevos formatos de exportación de documentos (p. ej., exportar a PDF y JSON)". Define
`<MADReportExporting>` con un método y registra implementaciones, para que `--format json`
sea una clase nueva en lugar de una rama nueva en un switch.

**Hecho 2026-10-16**, con la forma que ya tiene el registro de controladores de §5.1: `MADReportExporting.h` es el
protocolo (el nombre de un formato, extensión, si necesita `--out`, si esta compilación puede
producirlo, y un método de exportación), `MADReportExporterRegistry` es la búsqueda, y cada
exportador se registra a sí mismo en `+load` -- así que qué formatos tiene un proceso es lo que enlaza,
y la CLI pide uno por nombre. `text`, `csv` y `json` son los propios del framework
(`MADReportExporterText/CSV/JSON`, Foundation puro, todas las plataformas);
`MADReportExportSource` es el único lugar donde un documento se lee como columnas y filas, así que los
formatos no pueden discrepar sobre qué es un documento; y `MADReportExportWriter` es el único
lugar donde los bytes llegan a un archivo o a la salida estándar. La CLI no tiene brazos de exportación locales;
cada formato, incluido `pdf`, se busca en el registro.

### 5.4 Credenciales

El modelo de la Etapa 1 está en §3.4: un modo seleccionado, perfiles y vinculaciones en el
almacén de la plataforma o un mapa de servicio, entrada de un solo uso para automatización, y
fijación de extremo antes de liberar un secreto. La CLI nunca pone una contraseña en argv en
un comando de la Etapa 1. La opción heredada `--credentials` sobrevive solo en la ruta
heredada, donde se redacta de los diagnósticos. Las aplicaciones de macOS y Windows conservan
su propia interfaz de credenciales; el almacén nativo de la CLI es el Llavero o el
Administrador de credenciales, no el esquema de llavero de la aplicación, y la compilación de
Linux no tiene almacén nativo.

### 5.5 Ejecutarla: la imagen de Linux

`Linux/build.sh --runtime` compila `mad-cli:latest`, una capa solo de tiempo de ejecución con la
CLI en PATH, las bibliotecas compartidas que enlaza, la base de datos de ejemplo Sqlite3 y el
catálogo de mensajes en `/usr/local/share/mad/messages/Messages.json` — sin compilador,
fuentes ni binarios de prueba (283 MB en disco; `Linux/README.md` tiene el contenido). Un
documento se monta, no se almacena:

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad refresh /docs/MySQL.employees.mad --credentials root:root --rows 50

Los comandos de la Etapa 1 se ejecutan en la misma imagen: `mad demo`, `mad run --bindings`,
`mad check`, `mad plan`, `sources list`, `result` y el resto de §3. Un llamador sin interfaz
suministra credenciales con `--credential-map`/`--credential-dir` o entrada de un solo uso;
no hay almacén de usuario nativo en la imagen.

La imagen se publica (2026-10-26, revirtiendo la decisión anterior de no publicar)
como `ghcr.io/mthomason/mad`, etiquetada `latest` y el SHA corto del commit,
empujada por `.github/workflows/publish-image.yml` en cada push a master
(más `workflow_dispatch`). Las etiquetas publicadas son **linux/amd64**, compiladas por
CI en ubuntu-latest; el `mad-cli:latest` local del Mac es arm64, y en
Apple silicon la etiqueta publicada necesita `--platform linux/amd64` (ejecutada bajo
emulación; sin la opción, el pull falla con `no matching manifest`).
Los mismos verbos sobre la imagen publicada:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Un documento Sqlite3 resuelve su nombre de base de datos almacenado contra el directorio
Application Support por usuario, que es
`/root/GNUstep/Library/ApplicationSupport` en la imagen; `chinook.sqlite3` está
allí, así que los fixtures de London y Music se actualizan sin configuración. La caché de filas
vive bajo el mismo home y es por contenedor; cada exportación actualiza el
documento mismo, así que una caché no necesita persistir entre ejecuciones. Los componentes LGPL
de la imagen publicada obligan a ofertas de relink; la oferta escrita en
`ThirdParty/Licenses/README.md` nombra la imagen (`THIRD_PARTY_LICENSES.md`
§9 es la entrada del registro).

`Linux/build.sh --verify` reconstruye la imagen y ejecuta la comprobación repetible: los
seis verbos sobre los fixtures, el digest fijado de cada formato, la comprobación estructural
de `pdf`, los bytes del escritor y los códigos de salida, además de la suite de procesos de
la Etapa 1 (`CLI/Tests/run-cli-tests.sh`; `--live` añade las tres bases de datos en vivo).

---

## 6. Pruebas

El formato y la CLI están fijados por **fixtures de ida y vuelta**, no por prosa:

1. **Fidelidad del contenedor.** Descomprime `Music.mad` y `London.mad`, vuelve a comprimirlos y
   afirma que la lista de miembros y los bytes de cada miembro no cambian. Esto fija
   `MAD_FORMAT.md` §2 y detecta H4 (archivos ocultos) de inmediato.  **Aterrizó
   2026-10-16** como la ida y vuelta de `Linux/Tests/MADArchiveManagerTests.m` -- `mad write`
   escribe el contenedor en ambas plataformas ahora -- con los bytes del modo reproducible
   fijados contra los del Mac.
2. **Legibilidad v0.** `mad inspect` en ambas muestras enviadas debe tener éxito e informar
   los valores de `MAD_FORMAT.md` §2 -- incluido el WAL sin checkpoint, que es la
   afirmación que prueba que el peligro del WAL se informa en lugar de ignorarse.
3. **Ida y vuelta sin caché.** Abrir un documento, actualizar, exportar, cerrar, reabrir. La
   segunda apertura no debe necesitar la red. Esto fija §5 del documento de formato -- que
   la caché es derivada y externa.
4. **Escala.** `mad refresh --rows 200000` contra una fuente SQLite local, afirmado
   contra los mismos techos que usa el benchmark, para que la CLI no pueda convertirse en silencio en la
   ruta lenta.
5. **Códigos de salida.** Cobertura de las clases de salida documentadas, impulsada por entradas
   deliberadamente rotas.

La Etapa 1 añade suites a nivel de proceso junto a la CLI: `CLI/Tests/run-cli-tests.sh`
ejercita el descubrimiento, la demostración sin conexión, run/check/plan, sources, los
formatos de fila, la inspección de informes y una lectura en caché contra el binario
compilado; `run-output-tests.sh` fija los escritores de tabla y filas;
`run-localization-tests.sh` fija la selección de idioma y el registro de mensajes. En macOS
la primera se ejecuta contra `Mac/build/mad-cli/mad`; en la imagen de Linux se ejecuta dentro
de `Linux/verify-cli.sh`.

Los fixtures viven junto a las muestras que prueban. Las pruebas que necesitan un servidor MySQL, SQL Server
o PostgreSQL en vivo **se omiten** cuando uno no es alcanzable, siguiendo la convención existente
en `MADMySQLLiveTests.m`, `MADTdsClientLiveTests.m` y
`MADPostgresLiveTests.m`.

---

## 7. Fases

| Fase | Entregable | Depende de |
|---|---|---|
| 0 | `MAD_FORMAT.md`, `MAD_CLI.md`, `LIBRARIES.md` | -- |
| 1 | Sistema de compilación de bibliotecas, opciones de sqlite fijadas | Fase 0 |
| 2 | Rutas de búsqueda por SDK; slices de macOS conectados | Fase 1 |
| 3 | Subconjunto headless; `MADOperationRefresh` movido a `MAD` | Fase 2 |
| 4 | Objetivo `mad`: `inspect`, `schema`, `query` | Fase 3 |
| 5 | `mad refresh` | Fase 4 |
| 6 | `mad export` (PDF primero) | Fase 5 |
| 7 | Fixtures de ida y vuelta conectados a la matriz de pruebas | Fase 6 |

Las fases 4-6 están ordenadas por dependencia, no por dificultad: `inspect` necesita solo el
contenedor, `query` necesita el modelo de documento, y `refresh` necesita una conexión
a base de datos. La Etapa 1 (la superficie basada en el registro, MADQL, las credenciales,
las generaciones y la compilación nativa de macOS) se construye sobre las mismas fases y no
cambia el formato.

---

## 8. Preguntas abiertas

1. **¿La CLI se envía, o es una herramienta de desarrollador?** Respondido para macOS: la CLI se
   compila con `Mac/build.sh --cli`, se instala con `--install-cli DIR` y se incluye en
   `MAD Designer.app`; la firma de código y la notarización siguen siendo decisiones de
   empaquetado.
2. **¿Debería `mad` aceptar la caché de filas desde un archivo externo?** Un `.mad` empaquetado
   (§8.3 del documento de formato) haría posible la exportación sin conexión. La Etapa 1 lee
   la caché publicada y una generación retenida, no un archivo de caché externo.
3. **¿Cuál es la forma de la exportación JSON? -- respondida 2026-10-16: ambas, la mitad del informe como
   su propio formato.** `--format json` es el contrato de datos, `--format json-report`
   añade el informe renderizado como un miembro extra. La forma está en
   `MADReportExporterJSON.h`, implementada por `MADReportExporterJSON` (la mitad de datos,
   todas las plataformas) y `MADReportExporterJSONReport` (el miembro de informe, donde está la mitad
   de renderizado). Sus columnas son las de la consulta, en el orden que define la lista SELECT
   -- el alias de la columna, ordenado (`BUGS.md`, la entrada de la lista SELECT) --
   y un valor conserva su tipo JSON: los números son números, NULL es `null`, las fechas son
   ISO 8601 y lo binario es base64.
