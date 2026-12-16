[English](../CONTRIBUTING.md) | [简体中文](CONTRIBUTING_zh.md) | [日本語](CONTRIBUTING_ja.md) | [Português (Brasil)](CONTRIBUTING_pt-BR.md) | [Deutsch](CONTRIBUTING_de.md) | **Español**

# Contribuir a MAD

Gracias por estar aquí. MAD (Mobile Analytics Document) es un formato abierto y un motor embebible para la generación de informes relacionales: el documento `.mad`, el motor que lo actualiza y renderiza, las apps MAD Designer y MAD Viewer, y la CLI `mad`. Las apps se ejecutan en macOS, Windows e iOS (iOS está entre versiones y vuelve a principios de 2027); el motor sin interfaz gráfica y la CLI se ejecutan en Linux y Windows, y en macOS `./Mac/build.sh --cli` compila un `mad` nativo (la compilación de desarrollador anterior para el Simulador de iOS, `CLI/build.sh`, sigue disponible para probar dependencias). Trece frameworks forman el repositorio: doce compilan para macOS además de iOS, y doce compilan sin interfaz gráfica en Linux y Windows.

Es un mantenedor y un proceso de desarrollo abierto; las contribuciones de cualquier tamaño son bienvenidas, la revisión es exacta y el mejor primer cambio es pequeño. Esta página es la vía de entrada, y [`AGENTS.md`](../AGENTS.md) es el mapa para agentes de IA.

## Antes de tu primer cambio

Haz un fork del repositorio, clona tu fork, y compila y prueba antes de cambiar nada para saber cómo se ve el verde. La ruta compartida de DerivedData no es opcional: los frameworks se referencian entre sí a través de `BUILT_PRODUCTS_DIR`.

| Necesidad | Para qué sirve | Notas |
| --- | --- | --- |
| macOS con Xcode | las apps de macOS y iOS, y los frameworks de Apple | iOS 15+ y macOS nativo 12.0+; Objective-C |
| Docker | la compilación sin interfaz gráfica de Linux | la primera ejecución compila desde el código fuente la cadena de herramientas libobjc2/GNUstep |
| Opcional: MySQL, SQL Server, PostgreSQL | las suites de controladores en vivo | las suites se omiten cuando no hay un servidor accesible; [`DEVELOPER.md`](../docs/project/build/DEVELOPER.md) tiene contenedores |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) tiene la matriz completa de comandos, la compilación de bibliotecas y la configuración de las bases de datos de prueba.

## Elige una primera tarea

Todo aquí parte de una línea base verde y un cambio acotado. Estas vías están dimensionadas para una primera solicitud de incorporación:

* **Una corrección de documentación.** Un comando incorrecto, un dato desactualizado, un enlace roto o un ejemplo más claro. Una corrección no añade una página pública: la documentación tiene seis idiomas y 45 documentos públicos —35 páginas del sitio, 10 documentos raíz y de carpeta (4 en la raíz del repositorio)— y una página nueva debe traducirse a los otros cinco idiomas a la vez.
* **Una prueba que fije un fallo conocido.** Un issue abierto que nombra un defecto es un testigo esperando a ser escrito: haz que el fallo sea reproducible y luego corrígelo.
* **Un exportador pequeño.** Un nuevo formato de salida a través de `MADReportExporterRegistry`; el registro acepta una subclase, no un fork.
* **Una corrección acotada en un controlador existente.** Una corrección o pequeña mejora en el controlador de MySQL, SQL Server, PostgreSQL o SQLite.

Un controlador de base de datos totalmente nuevo es una contribución avanzada, no la primera prevista: cada controlador es un framework propio, con su propia biblioteca cliente C, servidor de pruebas en vivo e inventario de código fuente sin interfaz gráfica. El [tutorial de creación de controladores](../docs/es/tutorials/driver-authoring.md) lo recorre cuando estés listo.

Busca la etiqueta [`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue) y pregunta en las [Discusiones](https://github.com/mthomason/MAD/discussions) si el alcance no está claro. Para reclamar un issue, comenta que lo vas a tomar; ese comentario es la reclamación, y no hay un paso separado de asignación.

## La regla de la prueba primero

**Escribe primero la prueba que falla.** Esta es la cultura del proyecto, no una sugerencia: la prueba fija el comportamiento antes de que exista el código, y la corrección es el cambio que la vuelve verde. Para trabajo de formato o datos, toma una instantánea del fixture anterior al cambio en lugar de generar el valor esperado con código nuevo: el fixture es el testigo de que el comportamiento era real.

El ciclo, en orden:

1. Añade una prueba que falla y declara el comportamiento que pretendes.
2. Ejecútala; mírala fallar por el motivo correcto.
3. Implementa y vuelve a ponerla en verde.
4. Ejecuta la suite completa de lo que tocaste: los destinos iOS y macOS del framework afectado, la suite de humo de macOS para cambios en las apps, y `./Linux/build.sh` cuando la compilación sin interfaz gráfica compila el archivo (`Linux/cmake/*Sources.cmake`, `Windows/Engine/cmake/*Sources.cmake`). Cada commit debe dejar todas las suites en verde.

Las suites de Linux registran divergencias de plataforma conocidas como líneas `NEED` en lugar de omitirlas en silencio: una nueva `NEED` debe llevar un motivo, y una divergencia que ni se corrige ni se registra es un cambio que falla.

## Estilo y DCO

* Tabulaciones, no espacios. Comentarios donde se los ganan, no en todas partes.
* Los archivos nuevos llevan el encabezado de una línea, `Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT` (`//` para código fuente, `#` para scripts).
* El código deliberadamente no usado se marca con el atributo `unused` de clang en la declaración: una advertencia de no usado sin marca significa que el código está muerto.

Las contribuciones están bajo la licencia MIT (consulta [`LICENSE`](../LICENSE)) y requieren un sign-off de DCO en lugar de un CLA. Cada commit debe terminar con:

    Signed-off-by: Name <email>

`git commit -s` lo añade. Al añadir la línea certificas, bajo [developercertificate.org](https://developercertificate.org), que escribiste el cambio o tienes derecho a contribuirlo. La comprobación de DCO se ejecuta en cada solicitud de incorporación.

## Solicitudes de incorporación

Trabaja en una rama a partir de `master` y abre la solicitud de incorporación contra `master`.

* Una preocupación por PR. Mantén los commits revisables; el historial del proyecto es un registro, no un borrador.
* Rellena la [plantilla de PR](../.github/PULL_REQUEST_TEMPLATE.md): la lista de comprobación de prueba primero está ahí para el revisor, y las respuestas "no aplicable" son válidas cuando lo son.
* Muestra la evidencia de prueba: nombra la prueba que falla, di qué demostró y reporta toda la suite en verde. Un PR que toca la compilación sin interfaz gráfica debe mostrar `./Linux/build.sh` en verde en su propia rama.
* La revisión es exacta, y el mantenedor revisa cada PR. Los diffs pequeños y enfocados entran más rápido; espera preguntas sobre la prueba que falla y el alcance.

**El merge publica.** Después de que un PR se fusiona en `master`, una ejecución exitosa de `Linux verification` publica automáticamente la imagen de ejecución de forma pública en `ghcr.io/mthomason/mad` como `latest` y los primeros 8 caracteres del SHA del commit, compilada para `linux/amd64`; la publicación se omite si `Linux verification` falla o si `master` ha avanzado más allá de ese commit, y los pull requests nunca publican. El repositorio es público, así que la decisión de merge cubre esa publicación. Consulta [`docs/developers/cli.md`](../docs/developers/cli.md) §5.5 y [`.github/workflows/linux.yml`](../.github/workflows/linux.yml).

## Si eres un agente

Empieza por [`AGENTS.md`](../AGENTS.md). Antes de declarar un cambio como completo, usa la habilidad [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) para dirigirlo a la verificación más barata que realmente pueda fallar; al añadir, mover o eliminar un archivo fuente en uno de los doce frameworks sin interfaz gráfica, usa [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md). Para trabajo sensible al rendimiento usa [`mad-performance`](../.claude/skills/mad-performance/SKILL.md), para commits y PRs [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) y para documentación y registros [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

Se aplica la puerta de aprobación: los cambios de diseño o arquitectura, la API pública, los formatos de documento o de almacenamiento, las funciones y dependencias añadidas o eliminadas, y las reescrituras, renombrados y eliminaciones se describen al mantenedor y se aprueban en el chat antes de subir una rama. El repositorio es público; una rama subida es visible para todos.

## Ayuda

Las [Discusiones](https://github.com/mthomason/MAD/discussions) son el lugar para preguntas, ideas y "¿esto está en el alcance?" antes de invertir tiempo. Los fallos y las propuestas de controladores pertenecen a los issues, con las plantillas en [`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/). Los informes de seguridad van por la vía privada de [`SECURITY.md`](SECURITY_es.md), nunca por un issue público.

**Nota del mantenedor.** La identidad de la versión ([`Versions.yml`](../Versions.yml); actualmente app 0.8.0 / motor 9.1 (r5164)), los registros de fallos y corregidos en `docs/project/registers/`, y la lista `good first issue` los mantiene el mantenedor; los contribuyentes abren issues y envían solicitudes de incorporación.
