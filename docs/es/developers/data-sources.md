---
layout: default
lang: es-419
title: "Orígenes de datos, conexiones y credenciales"
description: "Cómo un documento .mad identifica un origen de datos, almacena su conexión y obtiene credenciales al actualizar."
---

# Orígenes de datos, conexiones y credenciales

Esta página es el contrato definitivo para la conexión de origen de un informe. Tiene dos mitades. La primera registra lo que MAD almacena y hace hoy, verificado en el código fuente en el commit `2f77939d8161e55d711d6f6c1541f88221230db8` (2026-12-01) e inspeccionado el 2026-12-03. La segunda es el contrato acordado para la próxima versión; es diseño, no implementación. Todo lo marcado como **próxima versión** todavía no existe.

El contrato responde dos preguntas con la precisión suficiente para implementar un resolutor de conexiones sin interfaz: qué almacena un documento `.mad` sobre su origen y de dónde obtiene cada entorno de ejecución el secreto que lo abre. No cubre la gramática de MADQL, el diseño ni el modelo general de permisos.

## 1. El contrato en una página

Un informe almacena su conexión como una pequeña fila de campos portátiles y un identificador de controlador separado, no como una cadena de conexión; MAD reconstruye la conexión activa a partir de esos campos, y el controlador decide qué significan. `RptqDatabaseCredentals.key` puede contener una instantánea de un `connectionString` anterior, pero no es la definición de la conexión. Los secretos de conexión nunca están en el documento.

| Pregunta | Respuesta | Dónde vive |
| --- | --- | --- |
| ¿Qué selecciona el controlador? | El identificador de texto `MySQL`, `TDS`, `PostgreSQL` o `Sqlite 3`. | `RptqDatabaseCredentals.driverID`, en el almacén |
| ¿Qué localiza el origen? | `host`, `port` y `dbname`; `server` es la instancia de SQL Server (y un host duplicado para los demás controladores de servidor). | `RptqDatabaseCredentals` |
| ¿Qué nombra el origen para una persona? | `RptqQuery.name` para un origen de composición; el nombre del archivo del documento para un informe ordinario. | `RptqQuery.name` o el nombre del archivo `.mad` |
| ¿Qué es secreto? | Ningún secreto de conexión está en el `.mad`. Los nombres de usuario, las contraseñas, las claves de API y los tokens los aporta el entorno de ejecución. | Keychain, Administrador de credenciales o el llamador |
| ¿Qué es estable? | Los identificadores de fila de `RptqDatabase` y `RptqQuery`. | Claves primarias del almacén |

En esta página, "secreto" significa una credencial de conexión. Los datos, el texto y el diseño del informe pueden ser sensibles por sí mismos; este contrato no los clasifica.

## 2. Lo que MAD almacena hoy

### 2.1 Las dos filas detrás de un origen

Un origen son dos filas del almacén unidas uno a uno: `RptqDatabase` (controlador, esquema importado, consultas) y `RptqDatabaseCredentals` (los campos de conexión). `RptqDatabaseCredentals.inDatabase_identifier` apunta a la base de datos. Una consulta cuelga de la base de datos, así que una hoja de composición es el par (fila de base de datos, fila de consulta). El esquema del almacén se declara en `MAD/Source/rptq/store/MADStoreSchema.m:439` y `:453`; los lectores y escritores son objetos simples sobre esas filas.

MAD reconstruye la conexión activa a partir de `driverID`, `host`, `port`, `server` y `dbname`. `RptqDatabaseCredentals.key` puede contener una instantánea de un `connectionString` anterior, pero no es la definición de la conexión y nunca es necesaria para abrir el informe.

### 2.2 Matriz de almacenamiento campo por campo

| Columna del almacén | Tipo | Escrita por | Leída por | Significado |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER, clave primaria | almacén | identidad del grafo | Identidad estable del origen dentro del documento |
| `RptqDatabase.databaseDriverType` | TEXT | escritor de creación/importación | visualización de exportación y `document-info` | Texto de visualización del controlador; NO se usa para construir una conexión |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | ambos escritores | `-[RptqDatabase databaseType]` | Tipo numérico de controlador; NULL o 0 en algunos fixtures |
| `RptqDatabaseCredentals.driverID` | TEXT | ambos escritores | `-databaseType`, luego el constructor de conexión | Identificador autoritativo del controlador |
| `RptqDatabaseCredentals.host` | TEXT | ambos escritores | resolutor de SQLite; constructores de controladores de servidor | Nombre de host o ruta del archivo SQLite |
| `RptqDatabaseCredentals.port` | INTEGER | ambos escritores | constructores de controladores de servidor | Puerto numérico; 0 significa el valor predeterminado del controlador |
| `RptqDatabaseCredentals.server` | TEXT | ambos escritores | solo el constructor de TDS | Instancia de SQL Server; host duplicado en los demás casos; nunca se lee para SQLite |
| `RptqDatabaseCredentals.dbname` | TEXT | ambos escritores | todos los constructores de controlador | Nombre de la base de datos o nombre base del archivo SQLite |
| `RptqDatabaseCredentals.domain` | TEXT | escritores de ejemplos y herramientas | `usernameHint` de `document-info`; rellenado previo en macOS | Indicación de cuenta no secreta |
| `RptqDatabaseCredentals.key` | TEXT | ambos escritores | resolutor de credenciales de macOS (heredado) | Instantánea de `connectionString`; nunca un secreto |
| `RptqDatabaseCredentals.url` | TEXT | nunca | nunca | Ranura sin uso |
| `RptqDatabaseCredentals.inUse` | INTEGER | nunca | nunca | Ranura sin uso |
| `RptqQuery.name` | TEXT, revisión 3 y posteriores | escritores de composición | interfaz, errores, `document-info` | Alias por origen |
| `RptqQuery.identifier` | INTEGER, clave primaria | almacén | mapa de credenciales de composición | Identidad del origen para credenciales en tiempo de ejecución |

"Ambos escritores" significa `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` (`MAD/Source/rptq/RptqDocument+Extras.m:376`) y `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]` (`MAD/Source/MADHeadlessDocument.m:462`). El escritor de creación establece `databaseDriverType` a partir de la clase del controlador; el escritor de reconexión actualiza `driverID` y la enumeración pero deja obsoleto el campo de texto. Por eso el campo de texto es solo de visualización y `driverID` es el contrato.

Estas categorías no son intercambiables. Un campo de la interfaz es un control de la hoja de conexión; solo se serializa cuando un escritor lo copia en las filas anteriores. Una propiedad en memoria es un valor de una `MADDatabaseConnection` construida para una ejecución. Un argumento de tiempo de ejecución es una opción o un mapa por origen que se entrega al motor (`--host`, `--credentials-stdin`, `--password-stdin`, `sourceCredentials`). Una entrada del almacén de credenciales del sistema operativo es un elemento del Keychain o del Administrador de credenciales, con clave por la conexión serializada, y nunca forma parte del `.mad`. La tabla registra solo la columna serializada; los entornos de §2.7 registran el resto.

### 2.3 Identidad del controlador

Tres señales almacenadas describen el controlador: `RptqDatabase.databaseDriverType` (texto), `RptqDatabase.databaseDriverTypeEnum` (entero) y `RptqDatabaseCredentals.driverID` (texto). Al reabrir, el constructor de conexión lee `driverID` mediante `-[RptqDatabaseCredentals databaseType]` (`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`) y despacha al controlador registrado para ese tipo (`MADAPI/Source/MADDatabaseDriverRegistry.h`). La enumeración y el campo de texto no se consultan para construir la conexión. Un `driverID` desconocido o ausente se asigna a `MADDatabaseTypeSqlite3` en ese método, lo que es un peligro y no un valor predeterminado válido.

### 2.4 Asignación de campos por controlador

| Controlador | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | Puerto predeterminado |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | Nombre de host | Numérico | Host duplicado; el lector lo ignora | Nombre de la base de datos | YES | 3306 |
| PostgreSQL | `PostgreSQL` | Nombre de host | Numérico | Host duplicado; el lector lo ignora | Nombre de la base de datos | YES | 5432 |
| SQL Server (TDS) | `TDS` | Nombre de host | Numérico | Nombre de instancia o host | Nombre de la base de datos | YES | 1433 |
| SQLite | `Sqlite 3` | Ruta absoluta del archivo | 0 o NULL; se ignora | NULL; se ignora | Nombre base del archivo | NO | Ninguno |

Cada controlador también calcula un `connectionString`. No se almacena por separado; `RptqDatabaseCredentals.key` puede contener una instantánea antigua. Los formatos son las claves del Keychain de Apple y las claves del mapa de cadenas de conexión de la composición:

- MySQL: `(MySQL)[host:port]database`
- PostgreSQL: `(PostgreSQL)[host:port]database`
- SQL Server: `(TDS)[host:server:port]database`
- SQLite: `(Sqlite 3)[<file URL description>]`

El puerto es un número, no una cadena. Un 0 almacenado significa "valor predeterminado del controlador": PostgreSQL lo resuelve a 5432 en su descriptor, MySQL lo pasa a la biblioteca cliente y SQL Server omite el puerto en su cadena de servidor. La interfaz escribe el valor predeterminado efectivo (3306, 5432 o 1433) cuando crea una conexión.

### 2.5 SQLite: la regla autoritativa

SQLite es un archivo, no un servidor. El controlador consume exactamente un valor: la URL de archivo resuelta. El resolutor es `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]` (`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`). Aplica este orden:

1. `host`, cuando es absoluto y nombra un archivo existente y no vacío.
2. `dbname`, cuando es absoluto y nombra un archivo existente y no vacío.
3. Sea `name` el último componente de ruta de `dbname`; si está vacío, el de `host`.
4. El archivo hermano del documento `.mad` llamado `name`, cuando es un archivo existente y no vacío.
5. El directorio Application Support llamado `name`: primero el contenedor de grupo, luego el directorio de la aplicación, cuando es un archivo existente y no vacío.
6. El recurso del paquete de la aplicación llamado `name`, cuando es un archivo existente y no vacío.
7. El respaldo de error: la primera ruta absoluta de `host` o `dbname`, si no el hermano del documento, si no Application Support, si no el directorio Application Support predeterminado.

Un archivo de 0 bytes se elimina y se trata como ausente. `server` nunca se lee para SQLite. Si `host` y `dbname` están ambos poblados y difieren, gana la primera ruta absoluta existente, así que `host` vence a `dbname`; si `host` nombra un archivo existente, un nombre base distinto en `dbname` no lo anula. La regla de escritura compatible es la que ya usan los escritores distribuidos: `host` es la ruta absoluta, `dbname` el último componente de ruta, `server` es NULL y `port` es 0 o no está definido. Un escritor puede omitir `host` y escribir solo el nombre base; `CLI/Fixtures/London.portable.mad` hace exactamente eso, y el lector encuentra el archivo por su nombre base. La ruta absoluta no es portátil por sí sola; el nombre base más la regla del hermano permiten que un documento y su base de datos viajen juntos.

Un origen SQLite externo es un `RptqDatabase` con controlador `Sqlite 3`. Una caché de resultados `.maddb` no es un origen: es un archivo compañero fuera del `.mad`, escrito por `MADDataTableFast` para las filas de un informe, y las materializaciones de hoja de una composición se direccionan por el identificador de consulta, no por `RptqDatabaseCredentals`. Apuntar un origen SQLite a un `.maddb` solo es posible como elección explícita de archivo, y el documento nunca incrusta ninguno de los dos archivos.

### 2.6 Lo que contienen los archivos distribuidos

Estos valores se leyeron de los fixtures distribuidos con `sqlite3` tras extraer `StoreContent/store.sqlite`. Muestran las combinaciones de campos que los lectores deben aceptar.

| Fixture | Revisión del almacén | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | Ruta absoluta | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3` (dos filas) | Ruta absoluta | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`, `PostgreSQL`, `TDS` | `127.0.0.1` | 13306, 5432, 1433 | `127.0.0.1` | `employees`, `chinook`, `AdventureWorksLT2022` | `root`, `mad`, `sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

El fixture de composición tiene cuatro consultas: `Result` (la raíz), `MySQL`, `PostgreSQL` y `SQL Server`. Cada origen hoja tiene su propia fila `RptqDatabase`, su propia fila de credenciales y su propio identificador de consulta. Dos orígenes pueden usar el mismo controlador, y los dos orígenes SQLite de la composición apuntan al mismo archivo; las filas siguen siendo distintas. El almacén trata `PRAGMA user_version` 0 como revisión 1 (`MADStore.openWithError:`), así que los fixtures de la CLI de la tabla son legibles como revisión 1.

### 2.7 Dónde viven las credenciales

El motor no tiene un almacén de credenciales propio. La aplicación resuelve una credencial y la inyecta en la operación de actualización mediante `MADOperationHoldsCredentialsProtocol` (`MAD/Source/MADOperationHoldsCredentialsProtocol.h`). Los almacenes específicos de cada entorno son:

| Entorno | Almacén y nombre | Clave | Credencial ausente |
| --- | --- | --- | --- |
| Aplicación de macOS e iOS | Keychain de Apple, contraseña genérica; servicio `u:<key>` para el usuario y `p:<key>` para la contraseña; cuenta `Client Database Username` o `Client Database Password` | `connectionString`; macOS también prueba el `key` almacenado y el identificador del controlador | iOS pregunta; macOS informa el error y pregunta |
| Aplicación de Windows | Administrador de credenciales de Windows, credencial genérica; destino `MAD/<driver>:<host>:<port>/<database>` | Ese destino, por ejemplo `MAD/mysql:127.0.0.1:13306/employees` | La aplicación pregunta por un origen de composición; la ventana de conexión proporciona la credencial de un informe ordinario |
| CLI `mad` (Etapa 1) | Nativo: Keychain de Apple en macOS, Administrador de credenciales de Windows en Windows, Secret Service de Linux mediante `libsecret-1` cuando se compila con él. Mapa de servicio: archivos de sobre de solo lectura. | Nativo: ID de perfil y versión del índice. Mapa de servicio: el `secretRef` del perfil. | Se libera solo cuando el extremo efectivo coincide con la vinculación y el perfil; de lo contrario, la actualización falla antes de conectar. |
| `mad serve` | Ninguno; el llamador aporta el secreto por solicitud. | No aplica. | La actualización falla y nombra el origen. |
| La sesión de un documento | `MADCredential` en memoria, con clave por cadena de conexión o identificador de consulta | No se persiste | No aplica |

La CLI de la Etapa 1 no mantiene una base de contraseñas en texto claro. Un perfil nativo registra el extremo normalizado y una versión del secreto; una vinculación registra el ámbito del almacén, el tipo, la ruta canónica, la clave del origen y el extremo esperado. El sobre del secreto vive en el Keychain, el Administrador de credenciales o el Secret Service de Linux, nunca en el índice. Linux compila el proveedor de Secret Service cuando `libsecret-1` está presente (`-DMAD_WITH_LIBSECRET=OFF` lo omite); una compilación sin él informa `libsecret_absent`, y una sesión sin bus informa `no_session_bus`. Los mapas de servicio y la entrada de un solo uso funcionan sin sesión de escritorio. Una credencial guardada se libera solo cuando el extremo efectivo sigue coincidiendo con la vinculación y el perfil. `--credentials USER:PASS` se eliminó con el despachador heredado; una contraseña nunca se acepta en argv.

Los proveedores nativos de la CLI usan sus propios espacios de nombres: el servicio de Keychain `com.everydayapps.mad.cli` con cuenta `<profileId>/<versionId>`, y destinos del Administrador de credenciales `MAD/v2/<profile>/<version>`. Los almacenes de las aplicaciones descritos abajo son distintos.

Los nombres del Keychain de la aplicación son `MADKeyChainUsernameAccountDesc` y `MADKeyChainPasswordAccountDesc`, y su servicio está en `MADFoundation/Source/MADKeyChain.m:30` (prefijos `u:` y `p:`). El almacén de Windows de la aplicación es `WindowsCredentialStore` (`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`), que llama a `CredRead`, `CredWrite` y `CredDelete` con una credencial genérica cuyo destino lleva el prefijo `MAD/`. El destino de Windows usa el token de cable de `serve` (`mysql`, `sqlserver`, `postgres`), no el `driverID` almacenado (`MySQL`, `TDS`, `PostgreSQL`). El destino actual de Windows omite la instancia de SQL Server (`server`); el `connectionString` de Apple la incluye. Los dos nombres no son intercambiables, y ninguno forma parte del formato `.mad`.

`RptqDatabaseCredentals.domain` es la única información de cuenta que el documento puede llevar. Es una indicación de nombre de usuario no secreta: los documentos de ejemplo guardan allí `root`, `mad` y `sa`, `document-info` la expone como `usernameHint`, y la hoja de conexión de Windows la rellena previamente. Nunca es una contraseña ni una clave de búsqueda.

### 2.8 El orden de resolución que se usa hoy

1. Lee las filas `RptqDatabase` y `RptqDatabaseCredentals` del origen.
2. Asigna `driverID` a un `MADDatabaseType`; un valor desconocido o ausente hoy recurre a SQLite.
3. Construye el descriptor de conexión. SQLite resuelve una ruta de archivo con la regla de §2.5; los controladores de servidor copian `host`, `port`, `server` y `dbname`.
4. Si la conexión requiere credenciales, encuentra una. La actualización de composición prefiere un mapa con clave por `RptqQuery.identifier`, luego un mapa con clave por `connectionString`, luego la credencial única que aportó una dependencia (`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`, `MAD/Source/MADOperationRefresh.m:593`). La actualización ordinaria usa la credencial de la dependencia; la aplicación de macOS la resuelve desde la sesión y el Keychain (`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`, `Mac/Source/MADMacDocument.m:766`), probando el `connectionString` actual, luego `credRow.key`, luego el identificador de controlador desnudo (`MADMacDocument.m:790`); la aplicación de iOS lee el Keychain y pregunta (`MADDesigner/Source/MADOperationGetCredentials.m`); la aplicación de Windows lee el Administrador de credenciales, y una actualización de composición pregunta por cada origen faltante.
5. Si se requiere una credencial y no se encuentra ninguna, la actualización falla antes de conectar con el dominio de error `com.everydayapps.operation.refresh` y el código 3. Una actualización de composición nombra el origen en `MADOperationRefreshSourceNameKey`, `MADOperationRefreshSourceConnectionStringKey` y `MADOperationRefreshSourceQueryIdentifierKey`.
6. Conecta, ejecuta y materializa. Un documento de composición ejecuta sus hojas de abajo hacia arriba, adjunta sus materializaciones y las une en la raíz.

Los dos caminos de principio a fin:

- Informe ordinario: `-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` crea la conexión, `+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` la almacena mediante `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`, y `-[MADHeadlessDocument writeToURL:reproducible:error:]` escribe el documento. Al reabrir, `-[MADHeadlessDocument database]` construye la conexión desde la fila de credenciales y actualiza mediante `MADOperationRefresh`.
- Informe de composición: `-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` añade una base de datos de origen y nombra su consulta, `-[MADMacDocument addRootQueryNamed:error:]` y `addChildQuery:error:` construyen el grafo, y `saveComposed:` escribe la revisión 4 del almacén. Al reabrir se ejecuta `MADOperationRefreshComposed`, que resuelve las credenciales de cada hoja, ejecuta la hoja y une los resultados.

### 2.9 Discrepancias en la documentación existente

- El alias del origen no es un campo independiente. El único nombre por origen es `RptqQuery.name`, que solo existe en la revisión 3 del almacén y posteriores y lo escriben los flujos de composición. El campo **Report Name** de la interfaz de conexión nombra el archivo del documento (`MADDesigner/Source/MADDriverSelectorController.m:155`), no un origen.
- SQLite no pone su ruta en `server`. Los escritores distribuidos ponen la ruta absoluta en `host` y el nombre base en `dbname`; `server` es NULL y nunca se lee. El fixture `London.portable` omite `host` y guarda solo el nombre base en `dbname`.
- En el commit inspeccionado, `docs/developers/cli.md` describía un respaldo de Keychain para `--credentials`, enumeraba `--no-cache` y daba el código de salida 3 para una base de datos inalcanzable o credenciales rechazadas. El código no hacía eso: `MADCLIRefresh.m` y `MADCLIExport.m` construyen una credencial solo a partir de la opción y la compilación sin interfaz excluye `MADKeyChain`; `--no-keychain` se analiza pero nunca se lee; el analizador rechaza `--no-cache`; y el verbo `refresh` de una sola ejecución devuelve el código 4 para cualquier fallo de actualización (`CLI/Source/MADCLIRefresh.m:57`). Solo los métodos de conexión de `mad serve` usan el código 3. La guía revisada de la CLI ahora declara esos hechos y distingue el código de salida del proceso de una sola ejecución del código de error del motor.
- La clave de credenciales de Windows omite `server` para SQL Server, mientras que la clave de Apple lo incluye. Dos instancias con nombre en un host y puerto pueden compartir una entrada del Administrador de credenciales.
- El comentario del esquema del almacén dice que nadie lee `RptqDatabaseCredentals.key`. El resolutor de macOS lo lee como clave heredada del Keychain (`Mac/Source/MADMacDocument.m:790`), así que el comentario está obsoleto.
- El registro de diseño multifuente describe `username` y `password` en la fila de credenciales y una columna de opciones. El almacén no tiene ninguna de las dos; `domain` es el único campo de cuenta, y no hay columna de opciones.

## 3. El contrato de la próxima versión

En esta sección, **MUST** y **MUST NOT** son requisitos para la próxima versión. No describen el estado actual. **SHOULD** marca una recomendación cuya infracción debe documentar la implementación.

### 3.1 Definición portátil del origen

- Cada origen **MUST** almacenar el identificador del controlador y los campos no secretos que el controlador necesita para localizarlo: `host`, `port` y `dbname`, con `server` reservado para la instancia de SQL Server.
- Cada controlador **MUST** definir el significado, la etiqueta, la validación, los valores predeterminados y los campos sin uso de su tipo de origen. La interfaz **MAY** presentar `host` como **Host**, **File path** o **Base URL**, pero el nombre de la columna almacenada no cambia.
- El puerto **MUST** seguir siendo numérico. Un 0 almacenado **MUST** significar el valor predeterminado del controlador; una implementación **SHOULD** normalizar 0 al valor predeterminado efectivo antes de comparar o almacenar una clave de credencial.
- SQLite **MUST** usar la regla de lectura de §2.5. Los escritores **SHOULD** escribir `host` como ruta absoluta y `dbname` como nombre base; **MAY** omitir `host`; **MUST NOT** escribir `server` ni un puerto distinto de 0 para SQLite.
- Un `driverID` desconocido o ausente **MUST** fallar con un error que nombre el documento, el origen y el identificador. **MUST NOT** convertirse silenciosamente en una conexión SQLite.
- Las credenciales **MUST NOT** almacenarse en ninguno de estos campos. `domain` **MAY** llevar una indicación de nombre de usuario no secreta.

### 3.2 Alias e identidad

El alias es una referencia definida por el usuario, no un identificador. La palabra tiene dos significados. En este contrato significa `RptqQuery.name`, que etiqueta una consulta dentro de un informe. Un futuro catálogo de conexiones del lado del servidor podría dar a un origen configurado su propio nombre (por ejemplo `accounting`) para que una persona o un agente lo descubra antes de que exista un informe; ese catálogo es un diseño aparte y no se almacena en el `.mad`. Las reglas de solo visualización y de no ser clave se aplican a `RptqQuery.name`, no a un nombre de catálogo. El contrato distingue los conceptos en esta tabla.

| Concepto | Campo | Ámbito | ¿Mutable? | ¿Se usa para buscar? |
| --- | --- | --- | --- | --- |
| Identidad del controlador | `RptqDatabaseCredentals.driverID` | Documento | No; cambiarlo cambia el controlador | Solo selecciona el controlador |
| Identidad del origen | `RptqDatabase.identifier` | Documento | No | Identidad del grafo |
| Identidad de la consulta | `RptqQuery.identifier` | Documento | No | Sí, para credenciales por origen |
| Alias de consulta | `RptqQuery.name` | Documento | Sí | Nunca |
| Identidad del documento | URL o nombre del archivo | Sistema de archivos | Sí | Sí para la vinculación persistente; nunca sola |

- El alias de consulta (`RptqQuery.name`) **MUST** tener ámbito de documento, no ser único y ser solo de visualización. **MUST NOT** ser un componente de una vinculación ni de una clave de credencial.
- Un informe de composición **MUST** identificar cada origen por su `RptqQuery.identifier` y su referencia `RptqQueryTable.upstreamQuery`. Dos orígenes con el mismo controlador **MUST** ser filas distintas de base de datos y consulta; se permite el mismo extremo.
- Un cambio de nombre **MUST** cambiar solo `RptqQuery.name`. **MUST NOT** exigir volver a introducir una credencial ni cambiar una clave de credencial.
- Las colisiones **MUST** permitirse. El editor **SHOULD** advertir sobre nombres duplicados no vacíos, y un error **SHOULD** incluir tanto el alias como el identificador de consulta para que el origen que falla sea inequívoco.
- En un informe ordinario el alias **MAY** estar vacío; el nombre del documento identifica el informe. Almacenar un alias en un informe ordinario requiere la columna `RptqQuery.name` de la revisión 3, que los informes ordinarios no tienen hoy. Este contrato no exige ese cambio.

### 3.3 Credenciales fuera del documento

- Los nombres de usuario, las contraseñas, las claves de API y los tokens **MUST** permanecer fuera del `.mad`. La definición portátil del origen **MUST** contener solo los campos de conexión no secretos y, si existe, una indicación no secreta.
- Una credencial **MUST** asociarse a un extremo canónico: el identificador del controlador, el host, el puerto efectivo, la base de datos y, cuando el controlador usa `server`, la instancia de SQL Server. Un entorno **MAY** codificar esa tupla como el `connectionString` de Apple; el destino de Windows **MUST** ampliarse para que dos instancias en un host y puerto no colisionen.
- Una vinculación persistente **MUST** registrar la ruta absoluta canónica del informe, el `RptqQuery.identifier` del origen y el extremo esperado. **MUST** seleccionarse solo cuando coincidan tanto la ruta como el identificador de consulta; una consulta 2 en otro informe **MUST NOT** seleccionarla.
- Un alias, una ruta de documento por sí sola o un identificador de controlador desnudo **MUST NOT** autorizar una credencial. Solo una coincidencia exacta de extremo puede liberar un secreto guardado.
- La vinculación persistente de la CLI de una sola ejecución **MUST** seleccionarse por la ruta absoluta canónica del informe y el identificador de consulta del origen, y **MUST** verificar el extremo efectivo contra el extremo esperado guardado antes de liberar la credencial.
- Un cliente de escritorio **MAY** resolver una credencial guardada desde su propio almacén del sistema operativo mediante un extremo canónico verificado. **MUST NOT** usar un alias, una ruta de informe o un identificador de controlador desnudo como coincidencia.
- `mad serve` **MAY** aceptar una credencial por solicitud de su llamador. El motor no la persiste ni verifica su extremo; el llamador es responsable de enviar el secreto correcto al extremo correcto.
- Cuando un origen que exige credenciales no tiene ninguna para su mecanismo, la actualización **MUST** fallar con un error que nombre el origen; no hay respaldo anónimo para un controlador que exige credenciales.
- La búsqueda automática por un identificador de controlador desnudo, o por un `RptqDatabaseCredentals.key` almacenado cuyo extremo no pueda verificarse, **MUST** retirarse. Si no existe una coincidencia verificada, un entorno interactivo **MUST** preguntar una vez y guardar la credencial bajo el extremo canónico; un entorno desatendido **MUST** fallar antes de conectar.
- Dos orígenes en el mismo extremo con cuentas distintas **MUST** tener vinculaciones separadas por ruta de informe e identificador de consulta; cada una lleva el mismo extremo y su propia credencial. Una clave solo de extremo no puede distinguirlos.

### 3.4 Cambiar un extremo o rotar un secreto

- Para la vinculación persistente de la CLI de una sola ejecución, rotar una contraseña **MUST** sobrescribir la credencial en la misma vinculación de informe/consulta. El extremo esperado no cambia y el informe no se edita.
- Para la vinculación persistente, cambiar el host, el puerto, la base de datos o la instancia de SQL Server **MUST** hacer que el extremo esperado guardado difiera del extremo efectivo. La vinculación **MUST** fallar de forma cerrada; el operador vuelve a aprovisionar el origen, lo que captura el nuevo extremo, y aporta el nuevo secreto. Un secreto antiguo **MUST NOT** enviarse al nuevo extremo. Cualquier ayuda de migración **MUST NOT** transmitir el secreto antiguo al nuevo extremo para probarlo.
- Para el almacén de un cliente de escritorio con clave por extremo, rotar una contraseña **MUST** sobrescribir la entrada bajo el mismo extremo canónico. Cambiar el extremo **MUST** crear una nueva clave, y el secreto antiguo **MUST NOT** usarse.
- Una anulación del extremo en tiempo de ejecución (`mad refresh --host`, `--port` o `--database`) **MUST** aplicarse antes de calcular el extremo efectivo. La vinculación persistente **MUST** coincidir con el extremo anulado, una clave del almacén de escritorio **MUST** ser el extremo anulado, y un llamador por solicitud **MUST** usar como clave su propia credencial para la anulación.
- Cambiar el nombre de un origen **MUST NOT** afectar una vinculación o clave que usa el identificador de consulta o el extremo, no el nombre.

### 3.5 Actualización desatendida en Linux

El motor sin interfaz no tiene pregunta ni almacén persistente de credenciales. Un informe que lleva sus propias definiciones de origen no debería obligar a un administrador a repetir cada host, puerto y base de datos; el operador debería aportar solo los secretos.

Una vinculación no puede tener como clave solo el identificador de consulta. Los identificadores de consulta son locales a un informe, y una consulta conserva su identificador cuando su origen se reconecta a otro host. Por tanto, la vinculación debe registrar el extremo esperado y el informe al que pertenece.

El formato `.mad` no tiene UUID de documento: `RptqDocument` solo tiene `identifier` y `papersize` (`MAD/Source/rptq/store/MADStoreSchema.m:588`), y `meta.plist` solo lleva el generador y la versión (`MAD/Source/MADDocumentStore.h:36`). Este contrato vincula por la ruta absoluta canónica del informe y el `RptqQuery.identifier` del origen. Una consulta 2 en otro informe no puede seleccionarla. Un informe movido o renombrado tiene otra ruta y falla de forma cerrada hasta que se vuelve a aprovisionar.

La garantía es exactamente por ruta: una ruta canónica diferente no puede seleccionar la entrada. Un informe de reemplazo escrito en la misma ruta con el mismo identificador de consulta y el mismo extremo sí puede seleccionarla, porque la vinculación no lleva UUID de documento. Desplegar un informe nuevo sobre el antiguo en la misma ruta reutiliza la vinculación de forma deliberada; si su consulta 2 apunta al mismo extremo, hereda la credencial. Si no se desea, aprovisiona el nuevo informe en otra ruta o elimina la vinculación antes del despliegue. Si se requieren vinculaciones estables ante movimientos o por identidad de contenido, añadir un UUID de documento al `.mad` es la razón exacta para considerar un cambio de formato; este contrato no lo exige.

**Implementado en la Etapa 1.** La CLI de una sola ejecución aprovisiona un mapa de servicio y un
directorio de sobres de secreto, y resuelve el mapa antes de abrir una
conexión. `mad credentials template --bindings SOURCES.json --out MAP.json`
escribe los perfiles, vinculaciones y digests de extremo deshabilitados; el operador llena
los sobres en `--credential-dir` y habilita los perfiles. El mapa nunca
contiene un secreto. `mad credentials list` y `mad credentials check` muestran el
estado de las vinculaciones sin desbloquearlo, y `mad credentials add` crea un perfil nativo
en el almacén del sistema operativo.

```sh
mad credentials template --bindings sources.json --out credentials.json --json
mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
```

Para una ejecución manual atendida, `--prompt` lee el nombre de usuario y la contraseña oculta
del terminal de control. Para la automatización, la entrada de un solo uso redirigida
también necesita una fijación de extremo:

```sh
printf '%s' "$PASSWORD" | mad refresh report.mad --user report_reader \
    --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

El digest del extremo efectivo cubre el controlador, el host, el puerto, la base de datos,
la instancia, el tipo de autenticación, el modo de transporte, el nombre del servidor, la política
de confianza y (cuando se nombra una) el contenido del paquete de CA. El sobre de secreto repite el digest; un
extremo o ancla de confianza cambiados fallan cerrados antes de liberar el secreto.

En la actualización, para cada origen hoja que requiere credenciales:

1. Calcula la ruta absoluta canónica del informe y el identificador de consulta del origen.
2. Busca la vinculación. Si no existe, falla antes de conectar y nombra el origen.
3. Aplica las anulaciones de tiempo de ejecución (`--host`, `--port`, `--database`) a los campos del origen y normaliza el extremo efectivo con las reglas del controlador: recorta el host, pasa a minúsculas un nombre DNS o de instancia, resuelve el puerto 0 al valor predeterminado del controlador, conserva la cadena de base de datos, incluye la instancia de SQL Server e incluye el digest del paquete de CA cuando se nombra una.
4. Compara el extremo efectivo con el extremo guardado de la vinculación. Si algún campo difiere, falla antes de conectar, nombra el origen y ambos extremos, y no libera la credencial.
5. Si coinciden, libera la credencial para ese origen. Dos orígenes en el mismo extremo pueden tener cuentas distintas porque cada uno tiene su propia vinculación de informe/consulta.

Rotar una contraseña edita la credencial de una vinculación existente; el extremo esperado no cambia. Volver a aprovisionar tras un cambio de extremo o de ancla de confianza captura el nuevo extremo y el nuevo secreto.

`sourceCredentials` de `mad serve` sigue siendo un mapa por solicitud con clave por identificador de consulta. No se persiste y el motor no lo vincula al extremo; un llamador que lo use es responsable de enviar el secreto correcto al extremo correcto. La aplicación WPF nativa lee sus propias entradas del Administrador de credenciales; el mapa de servicio es el mecanismo de la CLI de una sola ejecución. Un proveedor de Secret Service para Linux es opcional y no es necesario para la actualización desatendida.

### 3.6 Un controlador de API web como ejemplo de extensión

Un controlador futuro puede asignar las mismas columnas sin un campo persistente nuevo. Esta asignación es ilustrativa, no está implementada.

| Campo existente | Significado propuesto para una API web |
| --- | --- |
| `driverID` | Un identificador nuevo registrado por el controlador |
| `host` | La URL base, por ejemplo `https://api.example.com/v1` |
| `port` | Sin uso; se almacena como 0 |
| `database` (`dbname`) | El espacio de trabajo o conjunto de datos, cuando el servicio tiene uno |
| `server` | Sin uso; se almacena como NULL |
| Credencial | La clave de API o el token, del almacén local, con clave por URL base y espacio de trabajo |

El controlador posee las etiquetas: puede mostrar `host` como **Base URL** y `database` como **Workspace** o **Dataset**, y ocultar `port` y `server`. El informe portátil **MUST** rechazar una URL base que lleve información de usuario o un secreto en su cadena de consulta, y el secreto **MUST** vivir en el almacén de credenciales, no en la URL.

El diseño multifuente anterior (`docs/developers/multi-source.md` §9.2, punto 6) registra un posible campo único de opciones extensible para un futuro controlador genérico de API. El almacén inspeccionado no implementa ese campo: `RptqDatabaseCredentals` no tiene columna de opciones. Este contrato no añade una. Para esta versión, un controlador **SHOULD** usar un campo existente solo cuando su significado sea compatible con los lectores y herramientas actuales. `domain` ya tiene un consumidor que lo presenta como indicación de nombre de usuario, así que un controlador **MUST NOT** reutilizarlo para otra cosa. Si un controlador concreto necesita un valor no secreto que ningún campo existente pueda llevar de forma compatible, la decisión sobre el campo de opciones se aplaza a ese controlador y requeriría una revisión del almacén; no forma parte de este contrato.

### 3.7 Compatibilidad

El diseño elegido no cambia ningún formato de documento, revisión del almacén ni capacidad. La tabla registra por qué, según las reglas reales del repositorio.

| Superficie | Cambio | Por qué |
| --- | --- | --- |
| Contenedor `.mad` | Ninguno | La conexión está dentro del almacén; no se añade ni se quita ningún miembro |
| Revisión del almacén | Ninguna para este contrato | Los campos ya existen en las revisiones 1 y 2; `RptqQuery.name` existe en la revisión 3 para composiciones; los documentos de composición ya escriben la revisión 4; los documentos con definición MADQL moderna escriben la revisión 5 por separado |
| Capacidad | Ninguna | Los documentos de composición ya declaran `query-composition` en `requirements.plist` (`MAD/Source/MADArchiveManager.m`); los documentos MADQL modernos de revisión 5 declaran además `madql-definition` |
| Informes ordinarios | Ninguno | La regla de lectura de SQLite es la del lector distribuido, y no se exige un alias |

Las reglas de compatibilidad del almacén son la escalera de versiones de `MADStoreSchema` y la puerta en `MADStore.openWithError:` (`MAD/Source/rptq/store/MADStore.m`): un lector rechaza un almacén más nuevo que `MADStoreMaximumReadableVersion` antes de cualquier escritura, y lee solo las revisiones que entiende. Los informes ordinarios permanecen en la revisión 2; los informes de composición permanecen en la revisión 4; los documentos con definición MADQL moderna escriben la revisión 5 y declaran `madql-definition` (junto a `query-composition` cuando son compuestos). `query-composition` ya no es la única capacidad requerida posible. Un futuro alias para informes ordinarios o un valor no secreto específico de un controlador sería una escritura de revisión 3 o posterior, no parte de este contrato, y necesitaría su propia decisión de compatibilidad. La clave de credenciales de Windows debe incluir la instancia de SQL Server, así que una entrada existente de una instancia con nombre se vuelve a introducir una vez; es un cambio del almacén en tiempo de ejecución, no del formato del documento. La vinculación persistente es configuración fuera del `.mad`; no añade ningún campo al documento. La vinculación por la ruta del informe se apoya en la identidad de archivo existente; un UUID de documento estable sería un cambio de formato y no es necesario para este contrato.

## 4. Escenarios de aceptación

| Escenario | Resultado esperado |
| --- | --- |
| Uso compartido empresarial con usuarios diferentes | El `.mad` del autor contiene el controlador y el extremo, pero ningún secreto. Cada destinatario lo abre, recibe la pregunta y guarda su propia credencial bajo su propia cuenta. Ningún destinatario puede leer la contraseña de otro. |
| Actualización desatendida con dos orígenes autenticados de forma independiente | El operador aprovisiona cada origen una vez con `mad credentials add`; el comando captura el extremo del informe. La actualización reutiliza las vinculaciones y libera cada credencial solo cuando coincide el extremo efectivo. Dos orígenes en el mismo extremo pueden usar cuentas distintas. |
| Archivos SQLite con valores de campo heredados | Un archivo con `host` como ruta absoluta la usa mientras existe; un archivo con solo `dbname` usa el archivo hermano o de Application Support con ese nombre base; `server` se ignora; `host` vence a un `dbname` distinto cuando ambos son absolutos y válidos. |
| Rotación de contraseña | El nuevo secreto sustituye la credencial en la misma vinculación de informe/consulta. El extremo esperado no cambia, y la siguiente actualización tiene éxito sin editar el `.mad`. |
| Extremo cambiado | El nuevo host, puerto, base de datos o instancia de SQL Server ya no coincide con el extremo guardado de la vinculación. La actualización falla antes de conectar; volver a aprovisionar captura el nuevo extremo y un nuevo secreto. |
| Origen reconectado conservando su identificador de consulta | La vinculación de la consulta 2 registra `accounting-prod`. El informe se reconecta a `accounting-test`; la actualización calcula el nuevo extremo, encuentra la vinculación bajo la ruta del informe y la consulta 2, compara y falla antes de conectar. Volver a aprovisionar la consulta 2 captura `accounting-test` y una nueva credencial. Cambiar solo el nombre de la consulta no cambia ningún extremo y sigue teniendo éxito. |
| Colisión y cambio de nombre de alias | Dos orígenes llamados `Sales` siguen actualizándose de forma independiente porque las vinculaciones usan la ruta del informe y los identificadores de consulta. Cambiar el nombre de uno solo cambia su nombre de visualización y no invalida su vinculación. |

## 5. Decisiones y puntos abiertos

1. **Búsqueda heredada de credenciales (decidida).** El resolutor de macOS prueba el `connectionString` actual, luego `RptqDatabaseCredentals.key`, luego el identificador de controlador desnudo (`MADMacDocument.m:790`); §2.8 registra ese comportamiento observado. Para la próxima versión, §3.3 retira los dos últimos: una credencial solo se libera para un extremo canónico verificado, y un usuario sin coincidencia verificada recibe la pregunta una vez y se guarda bajo ese extremo. No queda ninguna decisión del mantenedor.
2. **Un alias para informes ordinarios (aplazado).** La columna `RptqQuery.name` solo existe en la revisión 3 del almacén, y los informes ordinarios se escriben en la revisión 2. Si se requiere un alias para un informe de un solo origen, el escritor debe aplicar la migración de composición o añadir una nueva revisión; este contrato no lo exige.
3. **Un proveedor persistente para Linux (resuelto).** El proveedor de Secret Service se incluye como componente opcional en tiempo de compilación (`libsecret-1`, omitido con `-DMAD_WITH_LIBSECRET=OFF`) y nunca es un requisito para la actualización sin interfaz. El archivo de credenciales sigue siendo el mecanismo desatendido recomendado.
4. **Vinculaciones estables ante movimientos (aplazado).** La vinculación por ruta falla de forma cerrada cuando un informe se mueve. Un UUID de documento en el `.mad` haría las vinculaciones estables ante movimientos, pero es un cambio de formato del documento; este contrato no lo exige. La razón exacta para revisarlo es un despliegue que no pueda mantener estable la ruta del informe.

## 6. Evidencia

Las observaciones anteriores se verificaron en `2f77939d8161e55d711d6f6c1541f88221230db8` sobre `master`. Los símbolos principales son:

| Afirmación | Evidencia |
| --- | --- |
| La identidad del controlador se lee de `driverID` | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`; `MADAPI/Source/MADDatabaseDriverRegistry.h` |
| Los dos escritores de conexión | `MAD/Source/rptq/RptqDocument+Extras.m:376`; `MAD/Source/MADHeadlessDocument.m:462` |
| Orden de resolución de SQLite | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| Precedencia de credenciales de composición | `MAD/Source/MADOperationRefresh.m:593`; `CLI/Source/MADCLIServe.m:293` |
| Nombres del Keychain de Apple | `MADFoundation/Source/MADKeyChain.m:30`; `Mac/Source/MADMacDocument.m:766` |
| Nombres del Administrador de credenciales de Windows | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`; `Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| Revisiones y compatibilidad del almacén | `MAD/Source/rptq/store/MADStoreSchema.m:13`; `MAD/Source/rptq/store/MADStore.m:112` |

Los fixtures de §2.6 se extrajeron con `bzip2 -dc | tar -xf -` después de la cabecera `MADFILE` de 16 bytes y se consultaron con `sqlite3`; así se confirmaron las combinaciones de campos SQLite y las filas de composición. El comportamiento también está fijado por `Mac/Tests/MADMacSmokeTest.m` (archivos SQLite ausentes y de 0 bytes, resolución de hermanos, reconexión), `Linux/Tests/RptqStoreContextTests.m` (ida y vuelta de `dbname`, orígenes recuperados por nombre), `Linux/Tests/MADDatabaseDriverDispatchTests.m` (despacho de controlador por tipo) y `MAD/MADTests/MADReportExporterTests.m` (precedencia por consulta y por conexión).

La aplicación de Windows y la pregunta del Keychain de iOS se verificaron solo por inspección del código fuente; ninguna se compiló ni se ejecutó para esta página. No se usó ningún servidor real. Las comprobaciones de documentación se ejecutaron por separado, como se registra en el cambio que añadió esta página.
