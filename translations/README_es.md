[English](../README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | **Español**

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="Icono de MAD Designer" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![Licencia MIT](https://img.shields.io/github/license/mthomason/MAD?label=Licencia)](../LICENSE) [![Última versión](https://img.shields.io/github/v/release/mthomason/MAD?label=%C3%9Altima%20versi%C3%B3n)](https://github.com/mthomason/MAD/releases/latest)

**Un formato abierto y un motor embebible para la generación de informes relacionales: cada informe es un grafo de consultas portátil, una tabla SQLite materializada y un diseño paramétrico, y un informe de composición une varios informes de distintas bases de datos en un solo documento.**

## Qué es MAD

Un archivo `.mad` contiene la definición completa de un informe —la instantánea del esquema de la base de datos, el grafo de consultas relacional (tablas, joins, predicados, agrupaciones) y el árbol de diseño por bandas— en un único contenedor portátil, separado limpiamente de los datos que muestra. No es una impresión estática ni un volcado de filas: es un documento declarativo que cualquier entorno de ejecución que hable `.mad` puede abrir, inspeccionar, compilar a SQL, actualizar y renderizar. El contenedor es un almacén SQLite versionado dentro de un archivo tar bzip2, normalmente muy por debajo de los 100 KB, y abrirlo no necesita ningún framework de Apple ni un servidor de informes.

Al actualizar, el motor valida el grafo de consultas contra la instantánea del esquema del documento, compila SQL determinista para la base de datos de destino y lee el conjunto de resultados una vez en una tabla SQLite local (`MADDataTableFast`). Las agrupaciones, las claves de ordenación y los agregados de encabezado y pie (`SUM`, `COUNT`, `AVG`, `MIN`, `MAX`) se calculan a partir de esa tabla en dos pasadas, de modo que volver a renderizar y volver a paginar nunca consultan de nuevo la base de datos remota: un teléfono o un contenedor pequeño puede paginar un informe de cien mil filas sin mantener el conjunto de datos en la memoria.

Un **Informe de composición** combina otros informes en un solo documento. Cada origen es un informe completo —consulta, diseño y filas— ejecutado contra su propia base de datos con sus propias credenciales; el Resultado une las tablas materializadas localmente en SQLite. Un solo archivo `.mad` portátil puede abarcar MySQL, PostgreSQL, SQL Server y SQLite sin servidor de federación, sin almacén compartido y sin un segundo dialecto SQL que mantener. La composición está en MAD Designer para macOS y Windows; la app de iOS todavía no crea composiciones.

## Pruébalo en un minuto

* **macOS** (12.0+, Apple Silicon): app 0.8.0: `brew install --cask mthomason/tap/mad-designer`, o descarga el [DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / el [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip). En las descargas directas, ejecuta `xattr -cr "/Applications/MAD Designer.app"` una vez después de copiar a `/Applications`. Consulta [la guía de macOS](../docs/es/macos.md).
* **Windows** (10 1903+, 11, 64 bits): app 0.8.0: descarga el [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip). No está firmado, así que SmartScreen preguntará: elige Más información → Ejecutar de todos modos. Autocontenido; sin instalación de .NET. Consulta [la guía de Windows](../docs/es/windows.md).
* **Informes de muestra**: [MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip), o el [`Samples/Reports/`](../Samples/README.md) incluido en el repositorio.
* **CLI de Linux** (amd64, Docker): descarga [mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz), luego carga y ejecuta la imagen:

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

Abre `Samples/Reports/Chinook-Standard.mad` en MAD Designer y pulsa **Refresh**. La muestra SQLite no necesita servidor de base de datos ni credenciales. La descarga publicada es app 0.8.0 / motor 9.1 (r5164).

**Plataformas.** Las apps se ejecutan en macOS, Windows e iOS (iOS está entre versiones y vuelve a principios de 2027). El motor sin interfaz gráfica y la CLI `mad` son compatibles con Linux y Windows. En macOS, `./Mac/build.sh --cli` compila un `mad` nativo (macOS 12+, arm64) en `Mac/build/mad-cli`, y la app empaquetada lleva el mismo binario en `MAD Designer.app/Contents/MacOS/mad`; la compilación de desarrollador anterior para el Simulador de iOS (`CLI/build.sh`) sigue disponible para probar dependencias.

## Míralo en acción

MAD Designer para macOS: el diseñador de consultas y el diseñador de informes. Haz clic en una miniatura para ver la imagen a tamaño completo.

<table>
<tr>
<td><a href="../docs/assets/macos-native-mad-query-es.webp"><img src="../docs/assets/macos-native-mad-query-es.webp" width="250" alt="El diseñador de consultas MAD Query en la app nativa de macOS"></a></td>
<td><a href="../docs/assets/macos-native-mad-designer-es.webp"><img src="../docs/assets/macos-native-mad-designer-es.webp" width="250" alt="El diseñador de informes MAD Designer en la app nativa de macOS"></a></td>
</tr>
</table>

**MAD Designer para iOS**: desde elegir un origen de datos hasta leer el informe terminado en MAD Viewer (28 segundos):

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="../docs/assets/app-preview-poster.png" width="180" alt="Vídeo de vista previa de la app MAD Designer para iOS"></a>

**El mismo motor sin interfaz gráfica en Linux**: `inspect`, `schema`, `query`, `refresh` y `export` a través de la CLI `mad`, sin servidor de informes:

<img src="../docs/assets/mad-cli-demo.gif" width="640" alt="La CLI mad inspeccionando, consultando, actualizando y exportando un documento .mad">

Lee [la guía de composición](../docs/es/composition.md) para el modelo, el flujo de trabajo y los límites actuales.

## Construye con él

El motor es una superficie de integración: una aplicación que enlace `MAD`, un controlador de base de datos y `MADSqlite3` tiene informes relacionales sin servidor de por medio. La CLI `mad` es ese motor con una línea de comandos: `inspect`, `schema`, `query`, `refresh`, `export`, `write` y el protocolo JSON `serve`. Los controladores y los formatos de exportación se registran solos (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), así que añadir un origen de datos o un formato de salida es una subclase, no un fork; un documento compuesto se actualiza a través de `MADOperationRefreshComposed`, la misma ruta que usan las apps. Doce de los trece frameworks no dependen de UIKit y compilan sin interfaz gráfica, y la suite de Linux ejecuta 132 suites y 1 414 pruebas.

Empieza en el [centro para desarrolladores](../docs/es/developers/), luego lee la [guía de la CLI](../docs/es/developers/cli.md), el [tutorial de creación de controladores](../docs/es/tutorials/driver-authoring.md) y el [diseño del objeto de datos](../docs/es/developers/data-object.md).

## Participa

MAD es un mantenedor y un proceso de desarrollo abierto; las contribuciones de cualquier tamaño son bienvenidas. Buenas primeras vías:

* **Documentación**: una corrección, un ejemplo más claro o una corrección de traducción.
* **Pruebas**: una prueba que fije un fallo real, con el fallo comprendido antes de la corrección.
* **Un exportador**: un nuevo formato de salida a través de `MADReportExporterRegistry`.
* **Una corrección de controlador**: una mejora en el controlador existente de MySQL, SQL Server, PostgreSQL o SQLite. Un controlador totalmente nuevo es una tarea mayor; el [tutorial](../docs/es/tutorials/driver-authoring.md) lo recorre.

Busca la etiqueta [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), pregunta en las [Discusiones](https://github.com/mthomason/MAD/discussions) y lee [CONTRIBUTING.md](CONTRIBUTING_es.md) antes de tu primera solicitud de incorporación. Los agentes empiezan por [AGENTS.md](../AGENTS.md) y las habilidades del repositorio: [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) dirige un cambio a la verificación más barata que puede pasar o fallar por él, y [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md) porta un archivo fuente al motor sin interfaz gráfica. Otras habilidades del repositorio: [`mad-performance`](../.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) y [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

## Soporte y licencia

MAD es software libre y sigue siéndolo, mantenido por una sola persona. Si ahorra tiempo a tu equipo, [patrocina el trabajo](https://github.com/sponsors/mthomason), y gracias de todos modos.

MIT: consulta [LICENSE](../LICENSE). La licencia cubre el software; los nombres "MAD", "MAD Designer" y "MAD Viewer", los iconos de las apps y demás arte de producto, y los medios de vista previa de la app pertenecen al autor y quedan excluidos de ella (consulta [NOTICE](../NOTICE)).

El sitio de documentación es <https://docs.everydayapps.com>. Para la profundidad que se omite en esta página, lee la [especificación `.mad`](../docs/es/README.md), los [registros de arquitectura](../docs/es/developers/), las guías de compilación para [Linux](../docs/es/developers/build/linux.md) y [Windows](../docs/es/developers/build/windows.md), la [privacidad](https://mad.everydayapps.com/privacy.html) y la [visión](../docs/es/vision.md); las guías de las apps para [macOS](../docs/es/macos.md) y [Windows](../docs/es/windows.md) están enlazadas arriba.
