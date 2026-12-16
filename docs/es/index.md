---
title: Documentación
description: >-
  Un formato abierto y un motor embebible para la generación de informes relacionales — MAD Designer y MAD Viewer para macOS nativo (AppKit), Windows e iOS, la CLI mad sin interfaz gráfica (headless) para Linux y Windows, y la especificación abierta de .mad.
image: /assets/og-card.png
lang: es-419
---

<div class="home-hero">
<h1>Un formato abierto y un motor embebible para la generación de informes relacionales</h1>
<p>Cada informe es un grafo de consultas portátil, una tabla SQLite materializada y un diseño paramétrico.</p>
</div>

MAD es una plataforma integrada de generación de informes relacionales para consultas ad hoc, informes y diseño: las apps **MAD Designer** y **MAD Viewer** para macOS nativo (`AppKit`), Windows e iOS, el motor sin interfaz gráfica y la CLI `mad` para Linux y Windows, y el formato abierto de documento `.mad`. Un archivo `.mad` contiene la definición completa de un informe —la instantánea del esquema de la base de datos, el grafo de consultas (tablas, joins, predicados, agrupaciones) y el diseño por bandas de sus elementos— en menos de 100 KB, separado limpiamente de la tabla SQLite materializada (`.maddb` + `.mdcache`) que produce al actualizar. Un **Informe de composición** combina varios informes —cada uno con su propia consulta, diseño y datos— en un solo documento, uniendo MySQL, PostgreSQL, SQL Server y SQLite sin un servidor de federación.

El código está en
[github.com/mthomason/MAD](https://github.com/mthomason/MAD), con licencia MIT;
los nombres y el arte de las apps no están cubiertos por esa licencia (consulta
[NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)).

**Plataformas.** Las apps se ejecutan en macOS, Windows e iOS (iOS está entre versiones y vuelve a principios de 2027). El motor sin interfaz gráfica y la CLI `mad` son compatibles con Linux y Windows. En macOS, `./Mac/build.sh --cli` compila un `mad` nativo (macOS 12+, arm64) en `Mac/build/mad-cli`, y la app empaquetada lleva el mismo binario en `MAD Designer.app/Contents/MacOS/mad`; la compilación de desarrollador anterior para el Simulador de iOS (`CLI/build.sh`) sigue disponible para probar dependencias.

## Pruébalo en un minuto

* **macOS** (12.0+, Apple Silicon): `brew install --cask mthomason/tap/mad-designer`, o descarga el [DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / el [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip). En las descargas directas, ejecuta `xattr -cr "/Applications/MAD Designer.app"` una vez después de copiar a `/Applications`. Consulta [la guía de macOS](macos.html).
* **Windows** (10 1903+, 11, 64 bits): descarga el [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip). No está firmado, así que SmartScreen preguntará: elige Más información → Ejecutar de todos modos. Autocontenido; sin instalación de .NET. Consulta [la guía de Windows](windows.html).
* **CLI de Linux** (amd64, Docker): descarga [mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz), luego carga y ejecuta la imagen:

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **Informes de muestra**: abre [`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports) en MAD Designer y pulsa **Refresh**. La muestra SQLite no necesita servidor de base de datos ni credenciales.

La versión publicada es app {{ site.data.versions.release_tag | remove_first: "v" }} / motor {{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }}).

**Idiomas.** La interfaz de la app está disponible en inglés, chino simplificado, japonés, portugués de Brasil, alemán y español latinoamericano. Las traducciones son asistidas por máquina y pueden contener errores; infórmalos en <https://github.com/mthomason/MAD/issues>.

## Ayude a que MAD crezca

<div class="cta">
<p><strong>MAD funciona hoy.</strong> Si se gana un lugar en su conjunto de herramientas, una estrella en GitHub ayuda a que otros desarrolladores lo encuentren y respalda el trabajo de la próxima versión. Pruébelo con una base de datos que ya conoce; si algo se interpone, cuéntenos. Esa retroalimentación decide lo que viene después.</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> Marcar el repositorio con una estrella</a><a class="cta-secondary" href="https://mad.everydayapps.com/">Probar MAD Designer</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">Informar un problema</a></p>
</div>

## Míralo en acción

MAD Designer para macOS: el diseñador de consultas y el diseñador de informes. Haz clic en una miniatura para ver la imagen a tamaño completo.

<div class="shot-grid shot-grid--two">
<figure class="shot-card">
<a href="../assets/macos-native-mad-query-es.webp"><img src="../assets/macos-native-mad-query-es.webp" width="250" height="150" alt="El diseñador de consultas MAD Query en la app nativa de macOS"></a>
<figcaption>macOS — Diseñador de consultas</figcaption>
</figure>
<figure class="shot-card">
<a href="../assets/macos-native-mad-designer-es.webp"><img src="../assets/macos-native-mad-designer-es.webp" width="250" height="150" alt="El diseñador de informes MAD Designer en la app nativa de macOS"></a>
<figcaption>macOS — Diseñador de informes</figcaption>
</figure>
</div>

Lee [la guía de composición](composition.html) para el modelo, el flujo de trabajo y los límites actuales.

**MAD Designer para iOS**, desde elegir un origen de datos hasta leer el informe terminado en MAD Viewer:

<video controls playsinline preload="metadata" width="220"
  poster="../assets/app-preview-poster.png">
  <source src="../assets/app-preview.mp4" type="video/mp4">
  Tu navegador no admite el elemento de vídeo; la
  <a href="../assets/app-preview.mp4">vista previa de la app</a> es un archivo MP4 normal.
</video>

**El mismo motor sin interfaz gráfica en Linux**, mostrado aquí con `inspect`, `schema`, `query`, `refresh` y `export` a través de la CLI `mad`, sin servidor de base de datos ni credenciales:

<img src="../assets/mad-cli-demo.gif" width="640" alt="La CLI mad inspeccionando, consultando, actualizando y exportando un documento .mad">

El [informe exportado](../assets/london.html) de la grabación es HTML puro y se puede abrir en cualquier navegador.

## Construye con él

El motor es una superficie de integración: una aplicación que enlace el framework `MAD`, un controlador de base de datos (`MADMySQL`, `MADPostgres`, `MADTdsClient` o el controlador SQLite integrado) y `MADSqlite3` para la caché local de filas tiene informes relacionales sin servidor de por medio. La CLI `mad` es ese motor con una línea de comandos: `inspect`, `schema`, `query`, `refresh`, `export`, `write` y el protocolo JSON `serve`. La versión estable v0.8.0 tiene los ocho comandos originales (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`); el branch `master` actual, aún sin publicar, también añade descubrimiento, MADQL independiente con persistencia moderna de documentos de revisión 5 y parámetros tipados (`run`/`check`/`plan`, `madql save|emit|apply`, `check --for-save`, `refresh`/`export --param/--params`), además del límite de edición restante de `MADQL 1;` heredado, y autoría de la Etapa 2 (`create`, `layout`, `labels`, `sources`, `compose`, `diff`). Los controladores y los formatos de exportación se registran solos (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), así que añadir un origen de datos o un formato de salida es una subclase, no un fork; un documento compuesto se actualiza a través de `MADOperationRefreshComposed`, la misma ruta que usan las apps. Doce de los trece frameworks no dependen de UIKit y compilan sin interfaz gráfica, y las suites de Linux se ejecutan sin interfaz gráfica en Docker.

Empieza en el [centro para desarrolladores](developers/) para la superficie de integración y los comandos de [compilación y verificación](developers/), luego lee la [guía de la CLI](developers/cli.html), el [tutorial de creación de controladores](tutorials/driver-authoring.html) y el [diseño del objeto de datos](developers/data-object.html). El [README](https://github.com/mthomason/MAD/blob/master/translations/README_es.md) del repositorio contiene el inicio rápido de un minuto, y [`mad-action`](https://github.com/mthomason/mad-action) ejecuta un `.mad` incluido en el repositorio dentro de GitHub Actions.

## Participa

MAD es un mantenedor y un proceso de desarrollo abierto; las contribuciones de cualquier tamaño son bienvenidas. Buenas primeras vías:

* **Documentación**: una corrección, un ejemplo más claro o una corrección de traducción.
* **Pruebas**: una prueba que fije un fallo real, con el fallo comprendido antes de la corrección.
* **Un exportador**: un nuevo formato de salida a través de `MADReportExporterRegistry`.
* **Una corrección de controlador**: una mejora en el controlador existente de MySQL, SQL Server, PostgreSQL o SQLite. Un controlador totalmente nuevo es una tarea mayor; el [tutorial](tutorials/driver-authoring.html) lo recorre.

Busca la etiqueta [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), pregunta en las [Discusiones](https://github.com/mthomason/MAD/discussions) y lee [CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md) antes de tu primera solicitud de incorporación.

## Para agentes

Un agente de IA debe empezar por [AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md) y las habilidades del repositorio: [`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md) dirige un cambio a la verificación más barata que puede pasar o fallar por él, y [`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md) porta un archivo fuente al motor sin interfaz gráfica. Las buenas primeras tareas son las vías humanas de arriba: una corrección de documentación, una prueba que fije un fallo o un exportador pequeño. Otras habilidades del repositorio: [`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) y [`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Por qué MAD

* **Interoperable por contrato.** Un archivo `.mad` empaqueta el contrato del esquema, el AST de la consulta y el diseño de presentación en un único artefacto inspeccionable y comparable con diff que produce SQL y exportaciones idénticos byte a byte entre Apple, Windows y Linux.
* **Escrito, no ensamblado.** La generación de SQL, el analizador de SQL, el motor de tablas de datos, el almacén, el modelo de diseño y el renderizador son Objective-C propio en trece frameworks. El código de terceros se limita al transporte —MariaDB Connector/C, FreeTDS, `libpq`, SQLite— más `libarchive`/`bzip2` y `zint` para códigos de barras.
* **Mobile-first, embebible y portátil.** Una actualización lee el conjunto de resultados una vez en una caché de filas SQLite (`MADDataTableFast`) y calcula agrupaciones y agregados desde allí, manteniendo rápida la representación paginada en un teléfono; doce de los trece frameworks no dependen de UIKit y ejecutan sus suites en Linux en Docker.

## El formato `.mad`

Lee primero la [introducción a la especificación](README.html), o salta a un capítulo:

[Qué es un documento](01-document.html) ·
[El contenedor](02-container.html) ·
[El almacén](03-store.html) ·
[Lectura y escritura](04-reading-writing.html) ·
[Archivos complementarios](05-companion-files.html) ·
[Riesgos](06-hazards.html) ·
[`v1` normativa](07-normative.html) ·
[Preguntas abiertas](08-open-questions.html) ·
[Verificación](09-verification.html)

## La dirección

[Visión](vision.html) — de informes a objetos de datos componibles, consultas multifuente materializadas localmente, un motor integrado y sin interfaz gráfica, presentación más allá del paradigma del papel, y documentos escritos por IA y editables.

---

La app **MAD Designer** —el diseñador de informes construido sobre este motor— tiene su propio sitio en [mad.everydayapps.com](https://mad.everydayapps.com/).
