[English](../SECURITY.md) | [简体中文](SECURITY_zh.md) | [日本語](SECURITY_ja.md) | [Português (Brasil)](SECURITY_pt-BR.md) | [Deutsch](SECURITY_de.md) | **Español**

# Política de seguridad

## Versiones admitidas

Solo la última versión recibe correcciones de seguridad. La última versión es la **0.8.0**; cualquier versión anterior no es compatible, y se espera que los usuarios actualicen.

| Versión | Admitida |
|---|---|
| 0.8.0 (última versión) | :white_check_mark: |
| todas las anteriores | :x: |

## Qué está en el alcance

* El motor y sus frameworks: el lector y el escritor de `.mad`, el compilador de consultas y la composición, los renderizadores, los cuatro controladores de base de datos (MySQL, SQL Server, PostgreSQL y SQLite) y la CLI `mad`.
* Las apps, MAD Designer y MAD Viewer, en macOS, Windows e iOS, para las partes alcanzables desde un documento o una conexión: análisis de documentos, almacenamiento de credenciales, composición y cualquier cosa que tome como entrada una respuesta de servidor o un archivo.
* El motor sin interfaz gráfica y la CLI en Linux y Windows.

Recuerda el modelo de confianza: un documento `.mad` contiene una consulta, y abrirlo es elegir ejecutar un informe: el formato es una definición, no código en sandbox, y nunca se ejecuta código dentro de un documento.

## Informar de una vulnerabilidad

**No abras un issue público.** Informa de forma privada a través del flujo **Report a vulnerability** de GitHub (**Security → Advisories → Report a vulnerability**). Mantiene el informe confidencial y nos permite publicar un aviso con tu crédito cuando llegue la corrección.

Incluye, si puedes: el componente y la versión afectados, un reproductor mínimo o el documento/consulta que lo desencadena, y el impacto que esperas. Recibirás un acuse de recibo en una semana y una corrección o una evaluación por escrito en cuanto exista.

## Expectativas

No hay recompensa por errores. El proyecto es el esfuerzo de un único mantenedor; lo que obtienes es una corrección rápida y acreditada y un aviso por escrito. Se presupone la divulgación responsable (el informe permanece privado hasta que se publica una corrección), y el aviso nombra a los informantes que quieran ser nombrados.

## Compromisos conocidos y aceptados

Estas son decisiones de diseño, no errores reportables: están documentadas en la especificación y en el registro de errores, y cambiarlas es una decisión de producto:

* El contenedor publicado lleva el magic de 8 bytes `MADFILE\0`, así que un lector puede validarlo por su contenido, pero los documentos escritos antes del magic (v0) no tienen cabecera y el lector recurre a ellos. El riesgo "sin bytes mágicos" (H1 en [`docs/06-hazards.md`](../docs/es/06-hazards.md)) describe esa historia v0; la nota de estado del formato en [`docs/README.md`](../docs/es/README.md) registra la historia y el objetivo normativo v1, y la reescritura completa de la especificación sigue siendo una tarea aparte.
* La caché de renderizado se indexa por nombre de archivo y tamaño de página, no por contenido ([`docs/05-companion-files.md`](../docs/es/05-companion-files.md) §5.3), así que editar un documento con el mismo nombre puede servir páginas obsoletas hasta que se eliminen los archivos de caché.
* Las credenciales de base de datos de las suites de prueba en [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) son credenciales desechables de Docker local, no secretos de producción.
