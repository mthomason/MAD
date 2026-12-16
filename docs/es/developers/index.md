---
layout: default
title: Desarrolladores
description: "Integra el motor de MAD, usa la CLI mad, añade un controlador o un formato de exportación, compila el motor sin interfaz gráfica y comprende el formato .mad."
lang: es-419
---

# Desarrolladores

MAD es un motor de informes relacionales integrable: un documento `.mad` portable, un
motor Objective-C propio, y una herramienta de línea de comandos `mad` que ejecuta el mismo
motor de forma sin interfaz gráfica en Linux y Windows y de forma nativa en macOS. Estas
páginas están organizadas por lo que quieres hacer.

**¿Vas a contribuir?** Lee
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
para los requisitos previos, la línea base verde y las vías de primera tarea. **¿Un agente de IA?**
Empieza por [`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md) y las
habilidades del repositorio en [`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills):
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md), y
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Integra el motor

Una aplicación que enlace el framework `MAD`, un controlador de base de datos (`MADMySQL`,
`MADPostgres`, `MADTdsClient` o el controlador SQLite de `MADSqlite3`), y
`MADSqlite3` para la caché local de filas tiene informes relacionales sin servidor
de por medio. Abre un documento, actualízalo a través de la cadena de operaciones compartida y
expórtalo a través del registro de formatos:

```objc
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MADFoundation/MADOperationQueue.h>

NSError *error = nil;
id <MADDocumentDataProtocol> document =
	[MADHeadlessDocument documentWithContentsOfURL: url error: &error];
if (document == nil) { /* report error */ }

MADOperationQueue *queue = [[MADOperationQueue alloc] init];
queue.maxConcurrentOperationCount = 1;

MADOperationRefreshInitializeMainDataTable *initializeTable =
	[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
MADOperationRefreshInitialize *initialize =
	[[MADOperationRefreshInitialize alloc] initWithDocument: document];
MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];

[initialize addDependency: initializeTable];
[refresh addDependency: initializeTable];
[refresh addDependency: initialize];

[queue addOperation: initializeTable];
[queue addOperation: initialize];
[queue addOperation: refresh];

// The operations are asynchronous; turn the run loop until they finish, as the CLI does.
while (queue.operationCount > 0) {
	@autoreleasepool {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
}
if (refresh.errors.count > 0) { /* report refresh.errors.firstObject */ }

Class <MADReportExporting> exporterClass =
	[MADReportExporterRegistry exporterClassForFormat: @"html"];
id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
[exporter exportDocument: document
				   toURL: outURL
				 options: MADReportExportOptionsNone
				   error: &error];
```

Ese es el propio camino de la CLI:
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
construye exactamente esta cadena, y
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
busca el exportador por nombre en lugar de nombrar una clase (`MADCLIExportCommand`). Un documento cuyo origen
necesita credenciales añade una operación que adopta
`MADOperationHoldsCredentialsProtocol` como dependencia de la operación de actualización,
del mismo modo que el `MADCLICredentialsOperation` de la CLI. Un documento compuesto toma
`MADOperationRefreshComposed`; `+[MADOperationRefresh documentUsesComposedRefresh:]`
es la prueba.

## Controla la CLI

[La herramienta de línea de comandos `mad`](cli.html) es el mismo motor con verbos. El
máster actual distribuye la Etapa 2 y la Etapa 3C: descubrimiento y automatización (`help`,
`version`, `capabilities`, `contract`, `completion`, `doctor`, `formats`, `locales`); MADQL
(`run`/`check`/`plan` y los alias `madql`, persistencia moderna de documentos candidato 2 en
la revisión 5 mediante `madql save`/`emit`/`apply` y `check --for-save`, parámetros tipados
en `refresh`/`export` independientes y de documento, y el límite de edición restante de
`MADQL 1;` heredado); comandos de informe (`inspect`, `schema`, `describe`, `query`,
`validate`, `refresh`, `result`, `export`, `write`); la familia `credentials`; autoría
(`create`, `layout ...`, `labels ...`, `sources ...`, `compose ...`, `diff`); `demo`; y el
protocolo JSON `serve`. La CLI se compila de forma nativa en macOS
(`./Mac/build.sh --cli`), Linux (la imagen de ejecución) y Windows (`mad.exe`). [El
tutorial de primera ejecución](../tutorials/cli-first-run.html) recorre desde `mad demo`
hasta una unión de dos orígenes, una actualización de informe, una exportación fijada y un
mapa de servicio.

La última versión estable, `v0.8.0`, es anterior a estas adiciones de CLI de las Etapas
1/2/3C y a MADQL; distribuye la CLI original de ocho comandos y el protocolo de composición
de `serve`. El registro de diseño, el estado de los hitos, el trabajo restante de la Etapa 3
(`job`, `shell`, `mcp`) y los adaptadores de plataforma propuestos están en
[la interfaz de comandos `mad` (registro de diseño)](cli-spec.html).

## Añade un controlador

Un controlador de base de datos son dos clases: una subclase de `MADDatabase` que devuelve el
esquema y las filas, y una subclase de `MADDatabaseConnection` que cumple
`MADDatabaseDriver` y se registra en `MADDatabaseDriverRegistry` en `+load`, de modo que
el motor lo construye por tipo sin un fork. El
[tutorial de creación de controladores](../tutorials/driver-authoring.html) recorre el primer
controlador de principio a fin. Las suites en vivo (`MADMySQLLiveTests`,
`MADTdsClientLiveTests`, `MADPostgresLiveTests`) se omiten cuando no hay un servidor
accesible, así que las suites de los frameworks siguen en verde sin uno.

## Añade un formato de exportación

Un formato de exportación adopta `MADReportExporting` y se registra en
`MADReportExporterRegistry` en `+load`; la CLI lo pide por el nombre de `--format`
y nada más cambia. El protocolo proporciona el nombre del formato,
la descripción, la extensión de archivo, el requisito de ruta de salida y una puerta `+isAvailable`
para maquinaria que una compilación puede no tener. [La guía de la CLI](cli.html) registra la
costura de exportación (`MADReportExporterRegistry`).

## Añade un elemento

Un elemento de documento es una subclase de `RptqDocumentElement` almacenada en el almacén
portátil y producida a través de `RptqDocumentElementFactory`; la mitad de renderizado lo dibuja
como un `MADPrintPageElement`, y el diseñador necesita una vista para él. Añadir uno
toca el modelo de documento, el diseñador y el renderizador, así que es una tarea
avanzada en lugar de una primera contribución. Lee
[el diseño del objeto de datos](data-object.html) para saber dónde se sitúa el diseño en el
contrato, y [la arquitectura de MADDataTable](architecture/data-table.html) para saber
cómo llegan las filas.

## Compila y verifica

Las suites de Apple se ejecutan contra una ruta de datos derivados compartida (los frameworks
se referencian entre sí a través de `BUILT_PRODUCTS_DIR`); elige un simulador por id de
dispositivo:

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

El motor sin interfaz gráfica tiene sus propias compilaciones:

* [Compilar el motor en Linux](build/linux.html) — `./Linux/build.sh`, la imagen de Docker,
  los doce frameworks sin interfaz gráfica y sus suites.
* [Compilar el motor en Windows](build/windows.html) — la cadena de herramientas fijada de Clang y
  GNUstep y `Windows/Engine/build.ps1`.
* [Portabilidad y la aplicación nativa de macOS](build/macos.html) — la auditoría de
  frameworks y la arquitectura de `AppKit`; `./Mac/build.sh --smoke-test`
  compila y hace la prueba de humo de la aplicación.
* [La compilación de bibliotecas estáticas de Compressor](build/libraries.html) — las bibliotecas
  C de terceros y cómo llega Xcode a ellas.
* [El escritor de PDF sin interfaz gráfica](build/pdf.html) — Cairo, FreeType y exportación
  determinista.
* Las aplicaciones: [MAD Designer para macOS](../macos.html) y
  [MAD Designer para Windows](../windows.html). Los README del repositorio contienen los
  detalles de compilación y diseño para [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md) y
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md).

## Comprende el formato

* [La especificación del formato `.mad`](../README.html) — qué es un documento, el
  contenedor, el almacén, los riesgos y el objetivo normativo `v1`.
* [El objeto de datos](data-object.html) — la definición, el esquema y el
  conjunto de resultados de un informe como un solo contrato, y cómo la composición lo hace realidad.
* [Informes multi-origen](multi-source.html) — los informes como tablas, los controladores
  para cualquier cosa que devuelva una tabla, y la composición dentro del mismo documento.
* [Orígenes de datos, conexiones y credenciales](data-sources.html) — qué almacena un origen,
  cómo lo lee cada controlador y de dónde vienen las credenciales.
* [Pegar SQL en el diseñador de consultas](sql-entry.html) — el subconjunto admitido,
  el analizador y la ruta de aplicación.
* [MADQL](madql-spec.html) — los perfiles implementados de consulta independiente y de
  documento de revisión 5: gramática, parámetros tipados, persistencia, emisión canónica,
  aplicación con preservación de diseño y el límite restante de `MADQL 1;` heredado; la
  versión estable `v0.8.0` es anterior a MADQL.
* [La arquitectura de MADDataTable](architecture/data-table.html) — el
  clúster de clases de tabla de datos a través de los frameworks.
* [La capa MADModel](architecture/model-layer.html) — el modelo de lectura del documento
  sobre las entidades `Rptq`.
* [MADArrayCaching](architecture/array-caching.html) — el arreglo respaldado por disco de la
  caché de renderizado.
* [Informes de composición](../composition.html) y [la visión](../vision.html) —
  los informes como orígenes de datos componibles, materializados localmente.

## Contribuye

MAD es un mantenedor y un proceso de desarrollo abierto. Las buenas primeras vías son
una corrección de documentación, una prueba que fije un fallo real, un exportador pequeño o una corrección
acotada en un controlador existente; un controlador o elemento nuevo es avanzado. Lee
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
para los requisitos previos, la regla de la prueba primero, el sign-off de DCO y la puerta de Linux
cuando cambia una fuente sin interfaz gráfica, busca la etiqueta
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
y pregunta en las [Discusiones](https://github.com/mthomason/MAD/discussions).
[Repositorios satélite](satellites.html) registra cómo se publican `mad-action` y la
imagen de contenedor desde este repositorio.

## Para agentes

Un agente de IA debe empezar por
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md), el mapa del repositorio y la puerta de aprobación. Sus habilidades son
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
que dirige un cambio a la verificación más barata que puede pasar o fallar por él;
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
que porta un archivo fuente al motor sin interfaz gráfica;
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
que protege el rendimiento medido;
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md),
que cubre el ciclo de vida de las PR y la evidencia; y
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md),
que mantiene la documentación, la localización y los registros. Las primeras tareas son las
mismas que las vías humanas: una corrección de documentación, una prueba que fije un fallo o un exportador pequeño.
