---
layout: default
title: "La herramienta de línea de comandos `mad`"
description: "Consultar bases de datos e inspeccionar, actualizar y exportar informes `.mad` sin una interfaz de usuario."
lang: es-419
---

# `mad` -- la interfaz de línea de comandos de MAD Designer

Esta página describe la herramienta de línea de comandos `mad` de la Etapa 2 y la Etapa 3C en la rama actual `master` (aún sin publicar en una versión etiquetada; la última versión, v0.8.0, es anterior): la superficie de integración del motor y la forma más rápida de consultar una base de datos, crear o editar un documento `.mad` o ejercitar un informe sin la aplicación. La Etapa 3C añade la persistencia moderna de documentos MADQL en la revisión 5 del almacén, la capacidad de contenedor `madql-definition`, parámetros tipados para `refresh`/`export` de documento y la identidad estricta de parámetros en el recibo de generación; el límite de edición `MADQL 1;` heredado permanece. Lee primero la especificación del formato si el contenedor y el almacén son nuevos para ti.

El mismo árbol `CLI/Source` compila un binario nativo de macOS (`./Mac/build.sh --cli`), la imagen de ejecución de Linux y `mad.exe` de Windows. La ruta de datos -- abrir el documento, ejecutar la consulta, llenar la caché, renderizar el informe -- está casi por completo libre de UIKit, que es lo que hace que la CLI sea portátil. El binario también se incluye en `MAD Designer.app/Contents/MacOS/mad`.

---

**Adiciones de Stage 3D.** Los documentos con consultas compuestas (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), funciones escalares, `CAST` o `%` escriben versión de lenguaje 2 y declaran `madql-extended` (listada por `mad capabilities`); los programas base siguen en versión 1 con `madql-definition`. `mad credentials template DOC` deriva los mismos identificadores de origen usados por la actualización del documento (incluidos los símbolos de origen MADQL almacenados) y acepta opciones explícitas `--transport`, `--server-name`, `--trust` y `--ca` como `credentials add`. Las sobrescrituras de transporte o extremo por invocación en `mad refresh` siguen siendo solo de sesión y nunca publican una generación.

## 1. Alcance

**Etapa 2 y Etapa 3C en `master`.** Un único binario, `mad`, con una superficie de comandos respaldada por un registro:

- descubrimiento y automatización: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats list|show`, `locales list`;
- MADQL independiente: `run` (`madql run`), `check` (`madql check`), `plan` (`madql plan`), `sources list|show|test|schema`, y el `demo` sin conexión; gramática moderna candidato 2 con parámetros tipados;
- informes existentes: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`; los documentos MADQL de revisión 5 se ejecutan mediante su definición almacenada e informan del controlador `madql` en `describe`/`query`;
- autoría: `create`, `madql save|emit|apply` (persistencia moderna de revisión 5 y `MADQL 1;` heredado), `layout emit|init|check|apply|verify|preview|kinds`, `labels extract|check`, `sources capture|compare|check|apply`, `diff`, `compose init|check|build`;
- credenciales: `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`.

Los programas modernos candidato 2 se guardan como documentos de revisión 5 con la capacidad de contenedor `madql-definition` (y `query-composition`), tablas de definición normalizadas, texto canónico/resumen verificado e identidades de puente estables de consulta/campo. `madql emit` imprime el texto canónico regenerado; `madql apply` escribe un nuevo documento de revisión 5 que preserva el diseño y las identidades de campo para ediciones compatibles y rechaza cambios estructurales, de vinculación de origen o que dejan huérfano el diseño antes de escribir. Los programas heredados `MADQL 1;` siguen usando el perfil estrecho de edición de documentos existentes.

Los comandos son entradas de un único registro (`MADCLICommandRegistry`), y `help`, `capabilities`, `contract` y `completion` se generan a partir de él. Un comando que no está en el registro no puede ejecutarse.

**Aplazado, deliberadamente.** Los trabajos y la entrega (`job check|run|status|retry`), el `shell` interactivo y `mcp` pertenecen a la Etapa 3. No están implementados y no se anuncian en `capabilities` ni en `contract`.

**También en el registro.** `mad serve` conserva su protocolo JSON delimitado por saltos de línea, que es el contrato de máquina que usa el shell de Windows (véase §3.9). Es un comando ordinario del registro (efecto `session`), así que `help`, `capabilities`, `contract` y `completion` lo incluyen; el esquema de éxito de `contract serve` es un descriptor de protocolo (`x-envelope: false`) en lugar de un sobre de comando porque el protocolo posee la salida estándar, y `serve --json` es un error de uso antes de leer cualquier solicitud.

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
- `version` imprime la identidad de la aplicación, la versión y revisión del motor, el commit y la línea del contrato de comandos; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, `appVersion`, `commandContractVersion`, `madqlVersions` y `capabilities` (incluidas las capacidades de contenedor `query-composition` y `madql-definition` y tokens de característica como `madql-standalone-1`, `madql-core-1`, `inspect-json`, `result` y `generation-pin`).
- `capabilities` lista los comandos con sus efectos, opciones y opciones requeridas, los tokens de controlador (con sus identificadores almacenados), los exportadores de documentos, los formatos de fila, los límites, las versiones de MADQL, los perfiles de gramática, las configuraciones regionales, los alias y los modos de transporte que exige cada controlador; `--json` es la forma para máquina.
- `contract [COMMAND...]` imprime un JSON Schema para la entrada, el sobre de éxito y el sobre de fallo de cada comando. La entrada nombra los operandos por su significado (`doc`, `program`, `shell`, ...), da a cada opción su tipo JSON y una enumeración cerrada, enumera los operandos y opciones requeridos, marca los grupos mutuamente excluyentes e incluye las opciones globales. El esquema de éxito exige los miembros que el comando siempre emite; el esquema de fallo tipifica los campos de cuerpo específicos del comando que un fallo aún lleva. `python3 CLI/Tests/contract-conformance.py` valida envolturas reales contra estos esquemas y comprueba que el analizador aplica los requisitos declarados.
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
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` realiza las comprobaciones de gramática, símbolos, referencias y salida, además de las comprobaciones de vinculación cuando se suministran vinculaciones o `--against`. `plan PROGRAM` imprime las etapas de ejecución y el SQL de origen generado sin leer filas. Ambos aceptan `--live`, que lee metadatos de catálogo autorizados para comprobar campos y tipos físicos; ninguno se conecta a menos que se dé `--live`.

`check` también acepta `--for-save` y `--snapshot FILE` repetible (una instantánea de catálogo capturada para una comprobación sin conexión); una comprobación de guardado o de instantánea requiere un `--bindings FILE` explícito, y `--snapshot` es mutuamente excluyente con `--live`. Los programas modernos candidato 2 usan el analizador, vinculador y ejecutor compartidos: `check --for-save` valida contra la instantánea proporcionada (el modo sin conexión rechaza AUTH, `--live` y las opciones TLS) o el catálogo en vivo, añade `save-profile` a `checksPerformed` e informa `saveable` y `saveDiagnostics`; un programa sin una tabla de origen física vinculada se rechaza con `E_UNREPRESENTABLE` (`missing_source`), y una comprobación de perfil de guardado fallida sale con 6. Los programas heredados `MADQL 1;` conservan el comportamiento del perfil de edición de documentos existentes y rechazan `--param` y `--params` con `E_UNSUPPORTED`. Los comandos MADQL independientes aceptan parámetros tipados en tiempo de ejecución mediante `--param NAME=JSON` repetible y `--params FILE`, validados antes de cualquier conexión de origen; `mad refresh` y `mad export` aceptan las mismas opciones para documentos MADQL modernos.

Los límites de recursos son `--timeout-ms`, `--max-rows`, `--max-bytes` y `--max-temp-bytes`; cruzar uno cancela la lectura y falla sin devolver un registro de éxito. `capabilities` informa los valores predeterminados de la compilación. `--limit` y `--offset` paginan las filas devueltas, y `--columns` selecciona y ordena las claves de salida. Para los formatos de datos CSV, JSON y NDJSON, un offset necesita un `ORDER BY` explícito en la consulta raíz; usa uno para una página estable en todos los formatos.

El ejecutor lee cada consulta hoja una vez. La proyección, las uniones, los predicados y la ordenación de una hoja simple se empujan a su origen; una hoja de agregado lee sus campos referenciados y agrega localmente. Las consultas componedoras, la agrupación y la agregación se ejecutan sobre una base de datos SQLite temporal aislada (directorio con modo 0700, base de datos con modo 0600), que se elimina en cada ruta de salida. Las consultas numéricas de SQLite se rebajan a la ruta local para que las comparaciones con escala declarada y con Number heredado coincidan con la semántica local. No se escribe nada en una caché de informe, y los orígenes son lecturas independientes, no una transacción: el resultado no es una instantánea consistente entre orígenes. La actualización de un documento MADQL de revisión 5 ejecuta la definición almacenada a través del mismo ejecutor, valida los parámetros declarados antes de las credenciales o conexiones y publica mediante el contrato de resultado por etapas del documento.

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

- `inspect --json` lee el contenedor e informa el grafo de composición, los orígenes y el estado de la caché; un documento MADQL de revisión 5 enumera sus filas puente de consulta almacenadas. Nunca se conecta ni reescribe el archivo. `mad inspect DOC` escribe el mismo informe como texto.
- `schema` imprime el esquema capturado de cada origen del documento, sin conexión.
- `describe` lista las tablas, los campos capturados y las claves de salida de una consulta; para un documento MADQL de revisión 5 informa `driver: "madql"` y las salidas públicas ordenadas del nodo, omitiendo las tablas de salida sintéticas. `query` con `--query ID` o `--root` imprime el SQL generado de un nodo, el grafo ascendente de un nodo componedor o, para un documento de revisión 5, su texto MADQL canónico con `driver: "madql"`; sin selección, imprime la consulta principal/raíz.
- `validate` comprueba la integridad del documento; para un documento MADQL de revisión 5 valida el marcador, la versión, el resumen, la estructura, las identidades de puente y el texto canónico, y con `--live` vincula la definición almacenada contra el catálogo en vivo.
- Un nodo se selecciona con el segundo operando `NODE`, `--query ID` (el identificador decimal de consulta) o `--root`; las formas son mutuamente excluyentes. Sin selección, se usa la consulta principal o predeterminada del documento.

`refresh` se conecta a los orígenes, ejecuta la actualización y publica un nuevo resultado. Para un documento MADQL moderno, `--param NAME=JSON` (repetible) y `--params FILE` suministran los parámetros tipados declarados; los valores se validan contra el nombre/tipo/precisión/escala/anulabilidad/orden de la declaración antes de las credenciales o conexiones, y los valores ausentes, desconocidos, duplicados, no coincidentes o fuera de rango fallan de forma accionable. Los valores de parámetros nunca se escriben en el documento, la caché, el recibo, la telemetría ni los registros. `--json` informa tanto el intento como el resultado disponible actualmente:

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**Anulaciones de extremo.** `mad refresh` también acepta `--source ID`, `--host H`, `--port N` (1-65535) y `--database D` para una conexión desechable. `--source` es un identificador de consulta o el nombre de un origen hoja y debe acompañar a una opción de extremo o de transporte; un documento con un solo origen hoja puede omitirlo, y un documento con varios orígenes hoja debe nombrar uno. La anulación es solo de sesión: nunca edita el documento ni reescribe una vinculación de credencial, y un perfil guardado o una vinculación del mapa de servicio sigue fijando su extremo almacenado, por lo que falla cerrado con `endpoint_mismatch`. Una actualización que usa una anulación es una vista previa, no una publicación: prepara sus filas en una caché de sesión privada y sale sin reemplazar la generación del documento guardado (`"published": false`). Combine una anulación con `--prompt`, `--credentials-stdin`/`--password-stdin` más `--expect-endpoint`, o reprovisione el mapa de servicio para el nuevo extremo. Un origen SQLite rechaza `--host`, `--port`, `--database` y las opciones de transporte con `E_USAGE`. `mad export` acepta las mismas opciones para su actualización en vivo y renderiza la vista previa sin publicar; `--cached` y `--generation` las rechazan.

**Transporte.** Un origen de red usa `verify-full` de forma predeterminada; no hay degradación implícita. `--transport` acepta `verify-full`, `verify-ca`, `require`, `prefer`, `allow` o `disable`; `--server-name` nombra la identidad del certificado, `--trust system` es la única política de confianza aceptada, y `--ca PATH` suministra un paquete de CA. MySQL y PostgreSQL exigen la verificación de la cadena y del nombre del servidor para `verify-full`, la verificación de la cadena para `verify-ca`, y el cifrado para `require`. MySQL establece el cifrado requerido antes de la autenticación: un servidor sin TLS se rechaza antes de enviar la contraseña, y la comprobación del cifrado posterior a la conexión sigue como verificación. El cliente MariaDB incluido no puede verificar un nombre de host de loopback, así que MySQL `verify-full` sobre `localhost`, `127.0.0.1` o `::1` devuelve `E_UNSUPPORTED`; `prefer` solicita TLS y acepta un servidor que no puede ofrecerlo, mientras que `allow` y `disable` permanecen en texto plano. FreeTDS db-lib no puede exigir cifrado ni verificar una cadena o un nombre, así que SQL Server `require`, `verify-full` y `verify-ca` devuelven `E_UNSUPPORTED` antes de enviar una contraseña; solo conectan los modos no gestionados explícitos `prefer`, `allow` y `disable`. Un valor de `--transport` elegido para un contenedor de prueba no gestionado también debe usarse al crear la vinculación gestionada, porque forma parte del digest del extremo; una actualización posterior con un valor distinto falla como `endpoint_mismatch` en lugar de debilitar el perfil almacenado.

Una CA suministrada con `--ca` (o `ca` en un archivo de vinculaciones) forma parte de la identidad del extremo por su contenido, no por su ruta. `sources show`, una vinculación y un sobre de secreto comparan el digest `MAD-ENDPOINT-V2`, que incluye el SHA-256 del paquete de CA; el mismo paquete en otra ruta es el mismo extremo, y un paquete distinto es un extremo distinto. Las huellas de confianza del sistema existentes conservan su valor `MAD-ENDPOINT-V1` exacto, así que los registros escritos antes de este cambio siguen siendo válidos. `--expect-endpoint` también fija la CA y, por tanto, puede combinarse con `--ca`. Al conectar, los controladores MySQL y PostgreSQL vuelven a leer el paquete, lo rechazan si su contenido ya no coincide con la identidad que lo autorizó, y entregan a su capa TLS una copia privada, legible solo por el propietario, de los bytes verificados; un archivo reemplazado no puede, por tanto, sustituir otro ancla de confianza.

Una actualización nunca guarda la definición de trabajo. Una sesión con ediciones sin guardar, o una actualización que usa un extremo solo de sesión, prepara sus filas en una caché privada y deja intacta la publicación del documento guardado; el miembro `published` del resultado dice cuál ocurrió. Un documento limpio sin anulación publica con normalidad. La sesión nativa de `serve` sigue la misma regla: una actualización de una definición de trabajo con cambios es una vista previa, y un `write` explícito es el único guardado.

Un éxito con cero filas publica una nueva generación con cero filas y sale con 0. Una actualización fallida deja intacta la generación anterior y la informa bajo `available`.

`result` lee la caché publicada sin conectarse. `--summary` devuelve metadatos y columnas pero ninguna fila; `--limit`, `--offset`, `--columns`, `--format`, `--out` y `--vertical` funcionan como en una ejecución. Un documento sin actualizar es `E_NO_RESULT` con salida 4. Para un documento MADQL parametrizado, `result` (y `export --cached`/`--generation`) acepta `--param NAME=JSON` y `--params FILE`, valida los parámetros declarados y verifica la identidad de parámetros de la versión 2 del recibo antes de devolver filas; los valores omitidos, no válidos o no coincidentes fallan en lugar de reutilizar un resultado publicado para otro conjunto de parámetros.

`inspect --json`, `result --summary --json` y `serve` `node-result` (incluidas las lecturas completas) añaden un objeto `verification`: `structure` es `verified`, `legacy`, `session`, `invalid`, `unavailable` o `none`; `rows` es `read` o `not-read`; y `content` siempre es `not-checked`. Los fallos de esquema o estructura nunca informan `available: true` ni un `rowCount` utilizable; una conversión de fila fallida se rechaza con `E_OUTPUT`. Los campos de salida existentes y la versión del contrato de comandos no cambian; no se afirma integridad del contenido.

**Límites de vista previa.** `--rows N` (N > 0) limita la actualización a N filas. Como una anulación de extremo, una actualización limitada es una vista previa de sesión: informa el recuento de filas limitado con `"published": false` y deja intacta la generación del documento guardado. Un `result` posterior sigue leyendo la última publicación completa.

**Generaciones.** Una actualización es una transacción de publicación. Toma un bloqueo por documento, hace una instantánea del mapa estable y del recibo anteriores, actualiza en archivos por etapas, copia cada mapa retenido, escribe y valida `generation.json`, lo vuelca a disco y solo entonces informa éxito. El recibo nombra la generación raíz y la de cada nodo no raíz, su hora de publicación, la huella de la definición del documento, los mapas de columnas retenidos y los archivos de filas, y las tablas de columnas y de orígenes. Los documentos sin parámetros emiten y leen el recibo **versión 1**; un documento que declara parámetros usa el recibo **versión 2**, que añade `parameterDeclarationDigest` y `parameterValueFingerprint` bajo el esquema `MAD-PARAM-VALUES-V1` (HMAC-SHA256 sobre valores tipados y declaraciones canónicos, con clave derivada de un secreto por caché de publicación cuyo `keyId` SHA-256 se registra; ningún valor de tiempo de ejecución en texto plano se escribe en ningún lugar). Cambiar el valor de un parámetro cambia la huella y no puede reutilizar ni publicar una generación anterior; las lecturas en caché y las exportaciones verifican el resumen de declaración y la huella con clave contra los valores efectivos del llamador y fallan cerradas en caso de discrepancia. Una vista previa de sesión parametrizada no es una publicación verificada del documento guardado hasta que el resumen de definición, el resumen de declaración, la huella de valor y las identidades de origen coinciden todos con la definición y los parámetros guardados previstos. Un recibo presente pero malformado, no compatible, incompleto o incoherente falla como `E_GENERATION`. Una caché sin ningún recibo solo es legible cuando es una caché genuina de una versión publicada anterior: sin marcador `publication-format.json` y sin mapa de generaciones retenido. Una publicación moderna escribe un marcador de formato duradero en su punto de confirmación. Una caché moderna cuyo recibo obligatorio falta, una primera publicación interrumpida y una caché cuyo mapa estable cambió sin un recibo confirmado fallan todas cerradas con `E_GENERATION`; un marcador pendiente que nombra un mapa estable heredado sin cambios es la única transición que aún puede recurrir a la forma heredada de solo la última generación. Tras una publicación confirmada, se eliminan los archivos de filas, mapas y telemetría de generaciones no referenciadas por el recibo actual ni por el recibo inmediatamente anterior, de modo que la caché conserva como máximo dos publicaciones; una lectura fijada de una generación eliminada falla cerrada con `E_GENERATION`. `--generation TOKEN` lee exactamente esa publicación y falla con `E_GENERATION` en lugar de sustituir una más nueva; el token debe pertenecer al nodo seleccionado, y un documento cuya definición cambió después de la publicación es `E_STALE`. `--cached` lee la última generación compatible y no se conecta a nada. `--cached` y `--generation` son mutuamente excluyentes.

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
- `rotate` conserva la identidad de extremo del perfil. Un perfil vinculado a un paquete de CA necesita ese mismo paquete de nuevo con `--ca PATH`; otro paquete es un `endpoint_mismatch` y la nueva contraseña no se almacena.
- `template` escribe un mapa de servicio deshabilitado para los orígenes de un documento o archivo de vinculaciones; nunca contiene un secreto.

Se selecciona un modo de credenciales por comando, y solo uno. `--store user` selecciona el almacén de usuario del sistema operativo. `--credential-map FILE` selecciona un mapa de servicio y necesita `--credential-dir DIR` o un `CREDENTIALS_DIRECTORY` de systemd. `--prompt` lee un nombre de usuario y una contraseña oculta del terminal de control, `--credentials-stdin` lee un JSON `{user,password}`, y `--password-stdin` lee solo la contraseña cuando `--user` aporta el nombre. `--non-interactive` rechaza `--prompt` antes de cualquier E/S. Las contraseñas nunca se aceptan en argv.

| Proveedor | Seleccionado por | Almacenamiento |
|---|---|---|
| Llavero de Apple | `--store user` en macOS | elementos de contraseña genéricos, solo del dispositivo, sin sincronización |
| Administrador de credenciales de Windows | `--store user` en Windows | `CRED_TYPE_GENERIC` bajo `MAD/v2/<profile>/<version>` |
| Mapa de servicio | `--credential-map` | archivos de sobre de secreto de solo lectura en el directorio de credenciales |
| Secret Service (Linux) | `--store user` en Linux compilado con libsecret-1 | elementos `com.everydayapps.mad.credential` con IDs aleatorios de perfil/versión, etiqueta genérica `MAD credential` |
| Sin almacén nativo | `--store user` en una compilación sin libsecret-1 | no disponible, informado con el motivo estable `libsecret_absent` |

En Linux, el proveedor de Secret Service se compila cuando `libsecret-1` está disponible; `-DMAD_WITH_LIBSECRET=OFF` lo omite. La disponibilidad y cada operación sondean `org.freedesktop.secrets` sin iniciar automáticamente un proveedor y llevan una fecha límite. Las lecturas no interactivas nunca desbloquean una colección. `status`, `doctor` y `capabilities` informan el motivo de disponibilidad del proveedor (`no_session_bus`, `provider_absent`, `timeout`, `access_denied`, `cancelled`, o `libsecret_absent` para una compilación sin el proveedor); `credentials list`/`check` y las operaciones protegidas informan `store_locked`, `ambiguous_item`, `invalid_envelope`, `secret_too_large` y los mismos motivos de disponibilidad. Más de un elemento coincidente es `ambiguous_item`, y una prueba, comprobación o búsqueda falla cerrada en lugar de elegir uno.

El perfil nativo registra el extremo normalizado, su modo de transporte, el nombre del servidor y el digest de la CA de confianza, y una versión del secreto; una vinculación registra el ámbito del almacén, el tipo, la ruta canónica, la clave de origen y el extremo esperado. Una credencial solo se libera cuando el extremo efectivo aún coincide con la vinculación y el perfil. `sources show` imprime la huella del extremo, y `--expect-endpoint` en la entrada de un solo uso redirigida requiere ese digest SHA-256. El digest es una ayuda para la comparación; la vinculación protegida es la autoridad. Esta compilación exige la verificación de la cadena de certificados y del nombre del servidor para el acceso de red gestionado: los campos de transporte del perfil provienen de una configuración de confianza, y un origen portátil no puede debilitarlos. Un perfil gestionado puede nombrar una CA; su SHA-256 forma parte de la identidad de extremo del perfil, así que la misma CA debe presentarse cuando se usa el perfil o la comparación de extremos falla cerrada. Un origen portátil que nombra una CA que la vinculación no autorizó es un `endpoint_mismatch`, no una extensión de confianza. Un controlador que no puede aplicar un modo solicitado devuelve `E_UNSUPPORTED`; no hay respaldo a una política más débil. Los orígenes de red usan `verify-full` de forma predeterminada.

Las contraseñas nunca se aceptan en argv. `--credentials USER:PASS` se eliminó con el despachador heredado; use `--credentials-stdin`, `--password-stdin`, `--prompt`, `--store user` o `--credential-map`. La compilación de Windows no tiene solicitud interactiva; usa un mapa de servicio o entrada de un solo uso. Linux usa el Secret Service de la sesión cuando se compila con `libsecret-1` (una compilación sin él informa `libsecret_absent`; una sesión sin bus informa `no_session_bus`); los mapas de servicio y la entrada de un solo uso funcionan sin sesión de escritorio. Garantías de seguridad y precisión: una actualización es una transacción con bloqueo, instantánea, publicación por etapas y un recibo duradero y validado; un fallo antes de la confirmación restaura la publicación anterior, y un lector nunca mezcla metadatos con filas ajenas. Un recibo presente pero malformado o incoherente es `E_GENERATION`; una caché moderna a la que le falta el recibo obligatorio falla cerrada. Los decimales exactos admiten 38 dígitos significativos; los valores no representables fallan con `E_UNREPRESENTABLE`; `AVG` devuelve seis decimales. Las marcas de tiempo de PostgreSQL conservan fracciones y desplazamientos. Los mapas de servicio se abren una vez y se rechazan enlaces simbólicos, enlaces físicos adicionales, propietario, permisos privados, tamaño y reparse/DACL de Windows.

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

CSV, JSON y NDJSON son formatos de datos: llevan cada fila de la página de resultados y sus valores son invariantes (decimales exactos y enteros inseguros como cadenas, binario como base64, instantes como RFC 3339, NULL como null). Una columna Integer declara `encoding: "number"`, pero un valor fuera del rango exacto de entero JSON se emite igualmente como cadena. `--format json` escribe el objeto de resultado desnudo; `--json` escribe el sobre del comando. En `run` y `result`, combinar `--json` con un `--format` que no sea JSON es un error de uso; `export --json` escribe el sobre solo cuando el artefacto tiene su propio `--out`. La salida es UTF-8, nunca coloreada a menos que se dé `--color always`, e idéntica cuando se canaliza.

### 3.6 Sobre JSON y códigos de salida

Con `--json`, un comando escribe un objeto y un LF en stdout. Los diagnósticos se quedan en stderr. Un sobre de éxito fusiona el cuerpo del comando:

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

Un fallo conserva el mismo sobre y añade un error con tipo:

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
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

Toda invocación, incluidos los siete verbos de informe distribuidos, informa estos estados de salida; no hay un segundo vocabulario.

### 3.7 Formatos de exportación y `write`

`mad export` actualiza el documento a menos que `--cached` o `--generation` seleccionen el resultado publicado. Para un documento MADQL moderno, la ruta de actualización en vivo acepta `--param NAME=JSON` y `--params FILE`; las lecturas `--cached`/`--generation` verifican la identidad de parámetros del recibo y rechazan una discrepancia en lugar de reutilizar otro conjunto de parámetros. Antes de esa actualización resuelve el formato, comprueba la disponibilidad y las opciones requeridas, rechaza un destino que sea el documento, un directorio o un enlace fijo al documento, crea el directorio principal y verifica que acepte un archivo. Por tanto, un fallo de destino deja intacta la generación anterior. Luego escribe a través del registro de exportadores (§5.3): cada formato es una clase registrada con `MADReportExporterRegistry`, y el texto de uso nombra lo que tenga la compilación.

**Elegibilidad de la exportación directa de resultados.** `mad export --cached`/`--generation`, `mad result` y `serve export` nunca actualizan de forma implícita. Un informe que nunca se ha ejecutado correctamente no tiene resultado exportable: estas exportaciones directas se rechazan con `E_NO_RESULT` (`reason: not_refreshed`; `serve` responde con código de salida 5, `reason: "not_refreshed"` y una indicación práctica para actualizar) antes de producir una carga útil o reemplazar un destino. Una ejecución correcta con cero filas es un resultado válido y se exporta normalmente con sus columnas proyectadas, encabezados, representación vacía y diseño aplicable. Un nodo no raíz sin resultado retenido se rechaza con `E_NO_RESULT` (`serve` con `reason` `node_not_refreshed`); un formato que no puede exportar un nodo concreto (`json-report`) mantiene la restricción de nodo (`serve` con `reason` `node_unsupported`) antes de cualquier comprobación de resultado ausente. Estas exportaciones directas no se conectan a fuentes ni solicitan credenciales. `mad export` sin `--cached`/`--generation` sigue actualizando primero, igual que la exportación del visor nativo donde la aplicación actualiza explícitamente.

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

**Valores exactos (`--exact`).** `mad export --format json|json-report --exact` escribe el contrato aditivo `mad.report/2`: cada columna declara una `encoding` (`decimal-string`, `integer`, `number`, `boolean`, `base64`, `string`); los decimales exactos son cadenas canónicas invariantes con la escala declarada; los enteros fuera de ±9007199254740991 (el rango contiguo de enteros seguros: ±2^53 es exacto individualmente pero queda fuera, por lo que también se entrecomilla; incluidos los extremos de 64 bits con signo) son cadenas canónicas mientras que los enteros seguros siguen siendo números JSON; los binarios son base64 (blob vacío `""`, SQL NULL `null`); los booleanos son booleanos JSON; y el texto nunca se reinterpreta como número. Los formatos sin soporte exacto se rechazan con `E_UNSUPPORTED` antes de escribir. Sin `--exact`, los bytes heredados de `mad.report/1` no cambian, por lo que los consumidores existentes siguen funcionando. `mad serve` negocia los mismos valores exactos mediante su capacidad `exact-values`; `node-result` y `export` aceptan un `exact` booleano opcional, y un resultado de nodo exacto añade `valueEncoding: "exact"` y `encoding` por columna.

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

La CLI distribuye un registro de mensajes, `CLI/Resources/Messages.json`, con un ID, texto en inglés, una nota para el traductor y variantes por idioma para cada cadena catalogada orientada a humanos. Los detalles de diagnóstico sin entrada en el catálogo vuelven al inglés; las máquinas los identifican por el código de error estable y el `messageId`. `--locale` prevalece sobre `MAD_LOCALE`, que prevalece sobre la preferencia de la plataforma y luego sobre `en`; una etiqueta exacta solo recurre a un padre compatible. Un catálogo se carga desde `MAD_CLI_MESSAGES`, el directorio `Resources` del ejecutable, `../share/mad/messages` o el árbol de compilación, y el texto del registro en inglés es el último respaldo. Una etiqueta explícitamente no compatible falla antes de trabajar. `locales list` informa lo que está instalado. Las opciones de presentación de informes (`--report-locale`, `--labels`, `--time-zone`) seleccionan el idioma del informe, un catálogo de etiquetas comprobado y la zona horaria de presentación; `export` las aplica a la generación fijada que representa.

### 3.9 Un solo despachador y `serve`

Todo comando, incluidos los siete verbos de informe distribuidos, se analiza y valida con el mismo registro. No hay detección de la forma de invocación, un segundo analizador, una ruta de salida heredada ni una regla de credenciales o de transporte específica de compatibilidad. `mad refresh DOC`, `mad refresh DOC --json`, un alias y la grafía de un script llegan todos a la misma operación, la misma validación y la misma política de credenciales y transporte; solo difiere la presentación. Las grafías heredadas eliminadas y sus reemplazos se enumeran en la tabla de migración del registro de diseño interno de la Etapa 1.2 del repositorio.

`version --json` conserva su objeto de identidad distribuido y gana miembros. `serve` es un comando ordinario del registro: lee una solicitud JSON por línea y escribe una respuesta por línea, y es la frontera de proceso que usa el shell WPF de Windows. Es dueño de la salida estándar durante toda su ejecución, así que `--json` es un error de uso. Sus solicitudes `open` y `refresh` aceptan `transport`, `serverName`, `trust` y `ca` opcionales; cuando se suministran, la política se aplica a cada origen de red para la sesión, y un documento que no puede aplicarla se rechaza. Sin ellos, se aplica el valor predeterminado documentado del controlador (prefer) y la aplicación nativa elige; la superficie de una sola ejecución de `refresh`/`export` usa `verify-full` de forma predeterminada. Se documenta en [el registro de compilación de Windows](build/windows.html) §6d.

### 3.10 Autoría, edición y composición

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` escribe un documento vacío, o uno cuyo esquema se captura de un origen activo; `--empty` omite la captura.
- `madql save` escribe un programa MADQL comprobado en un documento nuevo con orígenes, esquema, un diseño de tabla generado y la definición almacenada. Un programa moderno candidato 2 persiste como documento de revisión 5 (contenedor 1.1 que declara `madql-definition` y `query-composition`) con el árbol relacional normalizado, texto canónico/resumen e identidades de puente estables de consulta/campo; `madql emit` regenera e imprime texto canónico desde esa estructura; `madql apply` aplica un programa compatible a un documento de revisión 5 existente, emparejando salidas por identidad semántica para que los alias y la reordenación de proyecciones preserven las vinculaciones de campo/diseño, aplicando ediciones de predicado/unión/orden y rechazando cambios de símbolo de origen, estructurales, de coincidencia ambigua, de salida referenciada eliminada o de tipo/escala incompatibles antes de escribir. Los elementos de fórmula conservan sus rótulos, metadatos y la ortografía de los tokens: las referencias a salidas renombradas se resuelven a partir de los tokens originales de la fórmula frente al ámbito de consulta o de diseño al que pertenece la fórmula y se sustituyen simultáneamente, incluidas las referencias repetidas, cualificadas y entrecomilladas/escapadas con corchetes, llaves y llaves de dólar; los literales y los comentarios no se tocan. La sintaxis de fórmula o una referencia que no se pueda vincular con seguridad se rechaza antes de la publicación con `E_UNSUPPORTED` y el ID del elemento de fórmula afectado, y un renombramiento que no pueda representarse en la forma de token de la referencia se rechaza con `formula_rewrite_unrepresentable`. Los elementos de fórmula siguen siendo solo de emisión y esta compilación no los evalúa. Un programa heredado `MADQL 1;` conserva el comportamiento del perfil de edición de documentos existentes: sustituye predicados y un orden preservando las identidades, rechaza formas no representables con `E_UNREPRESENTABLE`, cambios estructurales con `E_UNSUPPORTED` y referencias desconocidas con `E_BINDING`, antes de escribir cualquier salida.
- `layout emit|init` escribe el modelo de diseño versionado; `layout check` valida un modelo con el documento; `layout apply` sustituye el diseño; `layout verify` recorre una publicación e informa elementos fuera de página o vacíos; para un documento de revisión 5 parametrizado acepta `--param NAME=JSON` y `--params FILE` y verifica la identidad de parámetros del recibo bajo el bloqueo de publicación; `layout kinds` lista los tipos de elemento y cuáles puede editar la autoría; `layout preview` representa filas sintéticas tipadas en una vista previa HTML marcada sin conectarse a un origen.
- `sources capture` registra el catálogo activo en una instantánea versionada; `sources compare` escribe un plan de cambio revisable; `sources check` valida el plan sin conexión; `sources apply` vuelve a vincular tablas y campos renombrados en un documento nuevo.
- `labels extract` recoge texto elegible de etiquetas estáticas y de enlaces de etiqueta con identidades de elemento estables; `labels check` verifica un catálogo de traducción; `--strict` trata una traducción ausente como error.
- `compose init` escribe un manifiesto con claves de unión candidatas para cada entrada; `compose check` valida importaciones, uniones, tipos y salidas; `compose build` importa documentos guardados y escribe un documento de composición sin conexión.
- `diff` compara dos documentos por significado, ignorando identificadores y marcas de tiempo; `--scope` limita la comparación a `query`, `layout` o `sources`; `--exit-code` sale con 10 cuando difieren.

**La persistencia moderna es sin pérdida o rechaza.** Para un programa moderno candidato 2, `madql save` persiste la definición admitida como revisión 5 y `madql apply` preserva la identidad de salida y el diseño; una forma de programa que el esquema de revisión 5 no puede representar exactamente se rechaza con un diagnóstico codificado (`E_UNREPRESENTABLE`/`E_UNSUPPORTED`) y no se escribe ninguna salida. Los programas heredados `MADQL 1;` usan el perfil de edición más estrecho: una hoja lee una tabla y proyecta cada campo capturado una vez, una consulta componedora une consultas almacenadas por igualdad, se rechazan agregados/`GROUP BY`/órdenes múltiples/hojas con varias tablas/alias de salida de hoja, se rechazan los enlaces almacenados `NATURAL`/`CROSS`, y `apply` sustituye predicados y un orden preservando las identidades. Un comando rechazado no escribe ningún archivo parcial, y un `emit`/`apply` sin cambios no cambia nada.

**El documento de entrada nunca se edita en el lugar.** Cada comando de autoría que cambia un documento escribe un archivo nuevo; `--if-match` fija el digest esperado de la entrada, y un plan obsoleto o una entrada modificada concurrentemente falla como `E_CONFLICT` antes de la salida. Los archivos de intercambio son JSON versionado estricto: se rechazan claves duplicadas, datos finales, un BOM y campos desconocidos.

**Modelo de diseño versión 2.** `mad layout emit` escribe la versión 2, donde cada elemento lleva un objeto opcional `numericFormat` `{enabled, decimalCount (0–38), locale?}` o `null`. `layout check` y `layout apply` aceptan las versiones 1 y 2; un objeto explícito establece el formato, `null` lo restablece, y un miembro omitido en una carga heredada de versión 1 conserva el formato almacenado del elemento existente. Las versiones o miembros desconocidos se rechazan antes de escribir ninguna salida. El formato numérico solo cambia la presentación renderizada; el resultado sin procesar, la exportación CSV, el orden y la pertenencia a grupos no cambian.

### 3.11 Recuperación y la sesión de trabajo

La aplicación macOS y el proceso `serve` mantienen el trabajo sin guardar en una sesión de recuperación duradera propiedad de la sesión de edición, no del documento guardado. Se escribe un punto de control tras cinco segundos de ediciones inactivas o cada sesenta segundos de ediciones continuas; se conservan los dos puntos de control más recientes dentro de un presupuesto de 64 MiB. El guardado automático en el archivo original está desactivado de forma predeterminada y es una preferencia separada del menú Archivo, opcional, para documentos con nombre y escribibles; por lo demás, guardar es explícito y la recuperación nunca sobrescribe el archivo guardado: tras una terminación inesperada, la aplicación ofrece Recuperar, Descartar o Decidir más tarde, y adoptar un punto de control marca el documento como modificado en lugar de guardarlo.

Una sesión lleva un arrendamiento de propietario (proceso, host, hora de actualización y un token de propietario por handle), de modo que un listado distingue un editor activo de una sesión abandonada. En este host, un proceso que aún existe es el propietario activo independientemente de la antigüedad del arrendamiento o del sueño de la máquina; solo un proceso muerto queda abandonado. Un punto de control se valida como archivo MAD reabrible antes de confirmarse, y su orden de archivo lo asigna el almacén, no un contador de edición local al proceso. Recuperar un punto de control inicia una sesión de trabajo distinta; la sesión de origen se conserva hasta que el punto de control sustituto sea duradero y luego se elimina de forma atómica del conjunto reclamable. Los metadatos dañados se reconstruyen desde el punto de control válido más reciente, y un punto de control válido anterior sobrevive a uno más reciente corrupto. La reclamación y el descarte se serializan bajo el bloqueo de la sesión: un descarte escribe un tombstone antes de eliminar el directorio, por lo que un reclamante competidor o gana una sesión activa o es rechazado, nunca ambos. `serve` expone el ciclo de vida mediante `recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard` y `recovery-close`, y `document-info` informa la sesión, su revisión, su secuencia duradera, su linaje de origen y cualquier fallo. Un guardado explícito retira la sesión a la que sustituye e inicia una sesión limpia que sigue al nuevo archivo. `MAD_RECOVERY_DIR` aísla el almacén para pruebas e integradores; el valor predeterminado es el almacenamiento de aplicaciones del usuario, nunca una caché purgable.

### 3.12 Límites actuales

- La autoría moderna de documentos de revisión 5 cubre las formas candidato 2 admitidas (incluidas consultas `WITH`/anidadas, expresiones, uniones, agrupación, agregados, claves de grupo de informe, ordenación y parámetros tipados) y rechaza las formas no admitidas en vez de aproximarlas. La autoría heredada `MADQL 1;` sigue restringida al perfil de edición estrecho: se rechazan agregados, `GROUP BY`, órdenes múltiples, hojas con varias tablas y alias de salida de hoja. `madql apply` no puede añadir, eliminar, reordenar ni volver a vincular símbolos de origen, bloques de consulta, definiciones `WITH` ni relaciones derivadas; rechaza eliminar una salida referenciada por el diseño o cambiar su tipo/escala con los identificadores de elemento/grupo/fórmula dependientes, y actualiza las referencias de origen de las fórmulas a partir de los tokens originales en el ámbito de consulta al que pertenecen. `layout apply` edita secciones, elementos, estilos y grupos; los elementos de fórmula, gráfico y enlace de etiqueta se emiten y comprueban (su estructura no se edita; las referencias de origen de las fórmulas siguen los alias de salida), y las fórmulas siguen siendo solo de emisión, sin evaluación ni renderizado. `sources apply` vuelve a vincular campos del esquema, uniones, predicados, grupos, agregados, etiquetas, códigos de barras, proyecciones compuestas y tokens de origen de fórmulas que se resuelven de forma inequívoca por la identidad tipada del campo de consulta; los enlaces de etiqueta no tienen una vinculación tipada de campo y se conservan sin cambios con una advertencia de limitación. Los planes obsoletos, las expresiones no admitidas, las referencias ambiguas o colgantes y las eliminaciones de campos referenciados se rechazan antes de producir cualquier salida.
- La materialización de la caché SQLite es exacta o falla: los valores de punto flotante no finitos, el cero negativo en columnas de punto flotante tipadas (la afinidad `REAL`/`NUMERIC` de SQLite no conserva su signo), los enteros no integrales o fuera de rango incluido el desbordamiento sin signo, los decimales exactos mal formados o fuera de rango, el texto que no se puede codificar como UTF-8 y los blobs más grandes que el límite de bytes de SQLite se rechazan con `E_UNREPRESENTABLE` antes de la vinculación. El texto vacío, el texto con NUL incrustado, los blobs de cero bytes y el `NULL` de SQL siguen siendo distintos. Una actualización que falla después de algunas filas informa `published: false` y deja intactas la publicación anterior y su recibo.
- Sin trabajos, shell interactivo ni host de agentes: `job check|run|status|retry`, `shell` y `mcp` no están implementados.
- Parámetros en tiempo de ejecución: los `mad run|check|plan` independientes y `mad result`/`mad refresh`/`mad export` para documentos MADQL modernos de revisión 5 vinculan parámetros tipados declarados desde `--param NAME=JSON` y `--params FILE`; los valores se validan antes de las credenciales, conexiones, publicación o creación de artefactos y nunca se almacenan en `.mad`, cachés, recibos ni registros. Una generación parametrizada usa el recibo versión 2 con resumen de declaración y huella de valor con clave; cambiar los valores requiere una nueva actualización, y las lecturas/exportaciones en caché fallan cerradas en caso de discrepancia de identidad. Los documentos heredados `MADQL 1;` no tienen declaraciones de parámetros, y el `check --for-save` heredado rechaza `--param`/`--params` con `E_UNSUPPORTED`; las opciones de parámetros se aplican solo a documentos MADQL modernos de revisión 5.
- Tipos declarados de SQLite: la importación heredada de esquema asigna `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY`, y `NUMERIC`/`DECIMAL` sin el marcador `MAD_DECIMAL` a `MADDataTypeNumber` (la escala declarada se conserva cuando está presente); los literales con aspecto de fecha en esas columnas Number se rechazan en lugar de evaluarse como aritmética. La semántica temporal/de moneda tipada explícita requiere una migración versionada separada.
- La compilación de desarrollo para el Simulador de iOS (`CLI/build.sh`) usa `MADocument`, que no puede instalar una política de transporte ni una caché de sesión aislada; una actualización de documento de red allí devuelve `E_UNSUPPORTED`, y `serve` no puede guardar un documento de aplicación en memoria con cambios sin guardar. La CLI nativa de macOS y el motor headless de Linux/Windows usan `MADHeadlessDocument` y aplican la política.
- SQL Server no puede exigir cifrado ni verificar la cadena de certificados o el nombre del servidor con FreeTDS; require, verify-full y verify-ca gestionados devuelven E_UNSUPPORTED. El verify-full de MySQL también rechaza nombres de loopback porque el cliente incluido omite allí la verificación del nombre; use un nombre que no sea loopback con un certificado de confianza.
- Un resultado de nodo no raíz requiere el recibo de generación escrito por esta compilación; sin uno, solo la última caché de la raíz es legible.
- La presentación del informe (`--report-locale`, `--labels`, `--time-zone`) se aplica al exportar; la zona horaria de presentación solo acepta UTC por ahora, y un catálogo de etiquetas debe ser el comprobado con el documento.
- Los títulos de ayuda y los resúmenes de comando de la CLI están traducidos; las descripciones individuales de opciones y los diagnósticos no catalogados vuelven al inglés, pendientes de revisión por hablantes nativos.
- Una sustitución de endpoint en refresh se rechaza cuando la hoja comparte una definición de base de datos con otra hoja, porque redirigir esa fila también redirigiría la conexión hermana mientras su vinculación sigue fijando el endpoint antiguo. MySQL no tiene `FULL JOIN`; esa unión se rechaza en vez de emularse.
- Un guardado explícito promociona una vista previa completa cuando todas las identidades son demostrablemente iguales (resumen de definición, resumen de declaración de parámetros, huella de valor con clave e identidades de origen; véase §9); una vista previa limitada, anulada o editada después de su actualización no se promociona, y la siguiente actualización bajo la definición guardada la publica.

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
fijación de extremo antes de liberar un secreto. La CLI nunca pone una contraseña en argv. La
opción heredada `--credentials` se eliminó con el despachador heredado; un llamador que aún la
suministre recibe un error de uso que nombra la opción pero nunca repite su valor. Las
aplicaciones de macOS y Windows conservan su propia interfaz de credenciales; el almacén
nativo de la CLI es el Llavero o el Administrador de credenciales (o el Secret Service de la
sesión en Linux cuando se compila con `libsecret-1`), no el esquema de llavero de la aplicación;
una compilación de Linux sin `libsecret-1` informa `libsecret_absent`.

### 5.5 Ejecutarla: la imagen de Linux

`Linux/build.sh --runtime` compila `mad-cli:latest`, una capa solo de tiempo de ejecución con la
CLI en PATH, las bibliotecas compartidas que enlaza, la base de datos de ejemplo Sqlite3 y el
catálogo de mensajes en `/usr/local/share/mad/messages/Messages.json` — sin compilador,
fuentes ni binarios de prueba (283 MB en disco; `Linux/README.md` tiene el contenido). Un
documento se monta, no se almacena:

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

Los comandos de la Etapa 1 y la Etapa 2 se ejecutan en la misma imagen: `mad demo`, `mad run --bindings`,
`mad check`, `mad plan`, `sources list`, `result` y el resto de §3. La imagen de ejecución
incluye el proveedor enlazado con libsecret pero ningún demonio de llavero de escritorio:
`--store user` informa `no_session_bus` sin bus de sesión, mientras que una compilación con
`-DMAD_WITH_LIBSECRET=OFF` informa `libsecret_absent`. Un llamador sin interfaz suministra
credenciales con `--credential-map`/`--credential-dir` o entrada de un solo uso sin bus.

La imagen se publica (2026-10-26, revirtiendo la decisión anterior de no publicar)
como `ghcr.io/mthomason/mad`, etiquetada `latest` y el SHA corto del commit (los primeros
8 caracteres hexadecimales), tras un push a `master` cuya ejecución de `Linux
verification` tiene éxito: `.github/workflows/linux.yml` ejecuta su trabajo `publish-image`
solo después de que el trabajo `Linux verification` pase, y ese trabajo llama al flujo de
trabajo reutilizable `.github/workflows/publish-image.yml`. La publicación se omite si
`master` ha avanzado más allá del commit verificado (`require_tip`), de modo que `:latest`
solo avanza para una punta verificada; los pull requests nunca publican, y está disponible
un `workflow_dispatch` manual de `publish-image.yml` con `require_tip` en falso de forma
predeterminada. Las etiquetas publicadas son **linux/amd64**, compiladas por
CI en ubuntu-24.04; el `mad-cli:latest` local del Mac es arm64, y en
Apple silicon la etiqueta publicada necesita `--platform linux/amd64` (ejecutada bajo
emulación; sin la opción, el pull falla con `no matching manifest`).
Los mismos verbos sobre la imagen publicada:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Un documento Sqlite3 resuelve su nombre de base de datos almacenado contra el directorio
Application Support por usuario, que es
`/root/GNUstep/Library/ApplicationSupport` en la imagen; `chinook.sqlite3` está
allí, así que los fixtures de London y Music se actualizan sin configuración. La caché de filas
vive bajo el mismo home y es por contenedor; una exportación limpia actualiza y
publica las filas del documento, así que una caché no necesita persistir entre ejecuciones. Los componentes LGPL
de la imagen publicada obligan a ofertas de relink; la oferta escrita en
`ThirdParty/Licenses/README.md` nombra la imagen (`THIRD_PARTY_LICENSES.md`
§9 es la entrada del registro).

`Linux/build.sh --verify` reconstruye la imagen y ejecuta la comprobación repetible: los
seis verbos sobre los fixtures, el digest fijado de cada formato, la comprobación estructural
de `pdf`, los bytes del escritor y los códigos de salida, además de las suites de procesos de
la Etapa 1 y la Etapa 2 (`CLI/Tests/run-cli-tests.sh` y `CLI/Tests/run-authoring-tests.sh`;
`--live` añade las tres bases de datos en vivo).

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

Las suites a nivel de proceso están junto a la CLI: `CLI/Tests/run-cli-tests.sh` ejercita
el descubrimiento, la demostración sin conexión, run/check/plan, sources, los formatos de fila,
la inspección de informes y una lectura en caché contra el binario compilado;
`run-output-tests.sh` fija los escritores de tabla y filas; `run-localization-tests.sh` fija la
selección de idioma y el registro de mensajes; `run-authoring-tests.sh` ejercita create, MADQL
save/emit/apply, layout init/check/apply/verify/preview, labels, migración de sources, compose y
diff, incluidos los caminos de fallo sin salida y de conflicto con `--if-match`.
`run-madql-document-tests.sh` y `run-modern-payroll-tests.py` ejercitan el ciclo de vida de
documentos modernos de revisión 5: inspección de contenedor 1.1/almacén revisión 5, idas y
vueltas de emisión/aplicación canónica, ediciones de predicados/alias/reordenamiento con
preservación de diseño, rechazos, agrupación de informes, `WITH` compartido, parámetros
tipados y escaneos de redacción. La persistencia a nivel de motor está cubierta por
`MAD/MADTests/MADQLDocumentPersistenceTests.m` y sus copias de Linux/Windows.
`run-secret-service-tests.sh` ejercita el proveedor de credenciales de Linux sobre una sesión
D-Bus privada, incluidos el redactado de metadatos, las colecciones bloqueadas, la ambigüedad y
los motivos de fallo estables; `run-credential-offline-tests.sh` cubre los caminos de SQLite,
mapa de servicio y un solo uso sin bus para compilaciones con y sin libsecret. `CLI/serve-protocol.py` fija el protocolo serve, incluido el ciclo de vida de
recuperación. En macOS las suites de proceso se ejecutan contra `Mac/build/mad-cli/mad`; en la
imagen de Linux se ejecutan dentro de `Linux/verify-cli.sh`.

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

## 9. Correcciones de la etapa 2.1

Un guardado explícito puede promocionar una vista previa completa cuando todas las identidades son demostrablemente iguales: la definición de trabajo no se editó después de la actualización, no hubo límite de filas ni anulación de punto de conexión o transporte, «Guardar como» no mueve una fuente SQLite relativa a otro directorio, y para un documento MADQL parametrizado el resumen de definición, resumen de declaración de parámetros, huella de valor con clave e identidades de origen coinciden todos con la definición y parámetros guardados previstos. Las filas y el mapa de columnas se copian a la caché compartida mediante la misma transacción de recibo, sin una segunda lectura de la fuente; el resultado del guardado informa `"promoted": true`. En caso contrario, el guardado tiene éxito, `"promoted"` es false, la vista previa sigue siendo un resultado de sesión y se requiere actualizar para publicar. Una vista previa limitada o anulada nunca se promociona.

La política de transporte aceptada al abrir una sesión de serve es el mínimo de confianza. Una actualización posterior puede repetirla o reforzarla; un modo más débil, otro nombre de servidor u otro contenido de CA se rechaza con `E_DENIED` antes de cualquier conexión o liberación de credenciales. Si una solicitud omite la política, se aplica la de la sesión.

La escala decimal declarada de una columna SQLite forma parte de su valor. Una columna `NUMERIC(12,2)` devuelve `"40.00"` y `"1234.50"` tanto si SQLite guardó el valor como entero como si lo guardó como real, y `run`, el JSON de resultado y las exportaciones CSV/texto conservan esas cadenas exactas. Los valores no finitos se siguen rechazando con `E_UNREPRESENTABLE`.

**Correcciones de la etapa 3C.** Los documentos modernos candidato 2 persisten como revisión 5 con la capacidad de contenedor 1.1 `madql-definition` (y `query-composition` cuando son compuestos); `madql save|emit|apply` y `check --for-save` usan esa estructura, y `MADQL 1;` heredado sigue siendo el perfil de edición estrecho. Un documento que declara parámetros usa el recibo de generación versión 2: `parameterDeclarationDigest` es el SHA-256 en minúsculas de las filas de declaración canónicas, y `parameterValueFingerprint` es un objeto exacto `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` calculado sobre la identidad de declaración y los valores tipados canónicos con una clave por caché de publicación; la clave permanece fuera de documentos y recibos y no se almacena ningún valor en texto plano. Las claves ausentes/no coincidentes, los recibos mal formados o de versión incorrecta y las discrepancias de valores de parámetros fallan cerrados con `E_GENERATION`. Los `DATE`/`DATETIME`/`MONEY` declarados de SQLite y `NUMERIC`/`DECIMAL` sin marcar siguen siendo asignaciones heredadas `MADDataTypeNumber`; la semántica temporal/de moneda tipada explícita requiere una migración versionada separada, y las predicaciones numéricas inseguras se rechazan.

Los puntos de control de recuperación se validan como archivos MAD reabribles antes de confirmarse. Un proceso vivo sigue siendo el propietario mientras exista, sin importar la antigüedad de su concesión o cuánto haya dormido la máquina; solo un proceso muerto queda abandonado. La recuperación y la adopción reclaman una sesión de forma exclusiva, los metadatos dañados se reconstruyen desde el punto de control válido más reciente, y un punto de control válido anterior sobrevive a uno más reciente corrupto. En la app de macOS, el temporizador de inactividad sigue la revisión de trabajo independientemente del estado `hasChanges` ya vaciado, por lo que una edición normal ahora crea un punto de control; la app también lo crea al dormir y al desactivarse. El guardado automático en el archivo original sigue desactivado por defecto y es una preferencia separada del menú Archivo, limitada a documentos con nombre y escribibles, y se pausa ante un cambio externo o un guardado fallido.

