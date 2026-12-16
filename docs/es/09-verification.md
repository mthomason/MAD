---
layout: default
lang: es-419
---

## 9. Verificación

Las afirmaciones de las §§2-5 son reproducibles (ejecute estos comandos desde la raíz del repositorio):

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

Las afirmaciones de la §5 son reproducibles desde un contenedor de dispositivo o simulador:

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

Cualquier cambio en el formato debe ampliar las fixtures de ida y vuelta descritas en
`docs/developers/cli.md` §6, para que la definición de este archivo quede fijada por una prueba y no
por esta prosa. La fixture del contenedor existe desde el 2026-10-16
(`../Linux/Tests/MADArchiveManagerTests.m`: descomprimir, recomprimir, descomprimir de nuevo, lista de miembros y
bytes sin cambios), y el bit de checkpoint de la §7.2 está fijado por el escritor que lo establece (`mad
write`). El *modo reproducible* del escritor —hora fija de los miembros, propietario 0, recorrido ordenado—
es lo que hace iguales los documentos de dos plataformas; es opcional, así que un archivo
ordinario todavía registra los metadatos del sistema de archivos, y no es una versión del formato (el
archivo es v1 en ambos casos).

Las fixtures de revisión 5 y contenedor 1.1 están fijadas por `MAD/MADTests/MADQLDocumentPersistenceTests.m`
y sus copias idénticas de Linux y Windows. Cubren la apertura y preservación al guardar de
las revisiones 2/3/4 (sin tablas de extensión, `user_version` sin cambios, sin reescritura
del archivo); la migración/escritura transaccional de revisión 5 y su reversión (incluido el
rechazo en solo lectura); los rechazos por marcador ausente/duplicado, tabla de extensión
ausente, versión de formato/lenguaje desconocida, resumen/raíz mal formado y versión
contradictoria; el rechazo como no admitida de una revisión superior al máximo legible; las
capacidades `requirements.plist` del contenedor 1.1 (`query-composition` y
`madql-definition`), los archivos ordinarios 1.0 sin miembro de requisitos y el rechazo de
capacidades desconocidas; la verificación de ida y vuelta canónica, la autoridad de la
estructura y el resumen; los decimales exactos, la reutilización `WITH`/de nodo compartido,
los joins y los parámetros; la preservación de alias/reordenamiento/predicados/diseño al
autorizar; y los fallos de publicación/validación de parámetros en la actualización. Las
fixtures de ciclo de vida a nivel de proceso `CLI/Tests/run-madql-document-tests.sh` y
`CLI/Tests/run-modern-payroll-tests.py` añaden inspección del contenedor/almacén,
estabilidad de emisión/aplicación canónica y comprobaciones de parámetros/redacción.
La §5 es la parte que hoy no tiene esa fixture: los archivos complementarios se
describen aquí a partir de mediciones, y nada falla si la medición deja de ser
cierta.

Stage 3D añade comprobaciones compartidas de MADQL para uniones directas entre fuentes, consultas compuestas (`UNION ALL`, `UNION`, `INTERSECT`, `EXCEPT`), funciones escalares, `CAST` y resto; pruebas de persistencia para filas de extensión de versión de lenguaje 2 en revisión 5 y rechazo de capacidad por lectores antiguos; aceptación de proceso `CLI/Tests/run-madql-stage3d-tests.py` sobre fixtures SQLite portables; y evidencia de aceptación en vivo con SQL Server 2022, PostgreSQL 17 y MySQL 8.4 para los escenarios A, B y C1, con bases de datos y roles de prueba desechables eliminados después.
