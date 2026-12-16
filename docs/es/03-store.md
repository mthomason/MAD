---
layout: default
lang: es-419
---

## 3. El almacén

`StoreContent/analyitics` es una base de datos SQLite ordinaria:

```
StoreContent/analyitics: SQLite 3.x database, last written using SQLite version 3043002,
  writer version 2, read version 2, file counter 52, database pages 126, cookie 0x6e,
  schema 4, largest root page 113, UTF-8, vacuum mode 1, version-valid-for 52
```

Contiene la **definición del documento**: la consulta, sus tablas y joins, las secciones
y elementos del informe, y la instantánea del esquema de la base de datos. El modelo de Core Data es
`MAD/MAD.xcdatamodel`; todas sus entidades llevan el prefijo `Rptq` (`RptqDocument`,
`RptqQuery`, `RptqDocumentElement`, `RptqDocumentSection`, …).

Las dos primeras propiedades a continuación describen el almacén histórico de Core Data
anterior a la migración; los documentos actuales usan el almacén portátil de §3.1
(`docs/project/design/MAD_STORE_MIGRATION.md`).

Dos propiedades de este almacén son fundamentales para la portabilidad:

1. **Se escribe en modo WAL.** `-wal` y `-shm` se distribuyen dentro del archivo
   junto a la base de datos principal. Un lector que extraiga solo `analyitics` e ignore
   el WAL leerá una base de datos hasta un checkpoint desactualizada. En la muestra `Music` el
   WAL ocupa **313 KB frente a un archivo principal de 516 KB**: esto no es un riesgo teórico.
2. **Es un almacén de Core Data**, así que su esquema es el de Core Data, no el nuestro. Leerlo
   sin Core Data significa leer las propias tablas de Core Data. Eso es posible —es
   SQLite, y la correspondencia es estable—, pero es la parte de este formato que ata un
   lector a Core Data, y es la razón por la que la migración para salir de Core Data importa aquí
   más que en cualquier otro lugar.

### 3.1 El almacén portátil (desde la migración del almacén)

Desde la migración del almacén (`docs/project/design/MAD_STORE_MIGRATION.md`), la definición de un documento vive en
un almacén SQLite portátil de nuestro propio diseño. Su esquema se describe mediante los
descriptores `MADStoreSchema` mantenidos a mano (`MAD/Source/rptq/store/`), generados por
`-createSchemaSQL` y contrastados con el modelo compilado por `MADStoreTests`.
El almacén registra la revisión de su esquema en `PRAGMA user_version`; la escala es:

| Revisión | Significado |
|---|---|
| 1 (ausente o 0) | el esquema tal como se distribuyó |
| 2 (`MADStoreCurrentVersion`) | añade `RptqQuery.sqlSourceText`, el SQL pegado por el usuario conservado textualmente (`docs/developers/sql-entry.md` §8); los informes normales se escriben en esta revisión |
| 3 | añade los campos de composición (`name`, `rootQuery`, `upstreamQuery`, `outputIndex`/`outputKey`) |
| 4 (`MADStoreCompositionVersion`) | añade la propiedad de diseño por nodo (`RptqDocumentSection.ownerQuery`); los documentos compuestos se escriben en esta revisión |
| 5 (`MADStoreMADQLVersion`) | añade la extensión de definición MADQL estructurada; un documento que contiene un programa MADQL moderno se escribe en esta revisión |

`MADStoreMaximumReadableVersion` es 5. `MADStore` lee `PRAGMA user_version` y rechaza un
valor superior a 5 con `MADStoreErrorUnsupportedVersion` antes de las escrituras de modo
journal, creación de esquema, extracción o migración. Las revisiones 2–4 se abren
exactamente como antes y no contienen tablas de la revisión 5; abrir, guardar, validar o
actualizar un documento heredado deja sin cambios su revisión y la ausencia de tablas de
extensión. La revisión 5 solo se crea con la migración/escritura MADQL transaccional
explícita (2→3→4→5 o 4→5); una escritura fallida o una conexión de solo lectura revierte
las tablas de extensión y el sello de versión. Las escrituras de composición sellan
explícitamente la revisión 4 y nunca elevan un almacén heredado a 5 ni rebajan una
revisión 5 existente. Cada descriptor marca la revisión que lo introdujo con
`introducedInVersion` en `MAD/Source/rptq/store/MADStoreSchema.m`.

La composición añadió, en la revisión 3:

| Adición | Propósito |
|---|---|
| `RptqQuery.name` | Un nombre legible para un informe del grafo. |
| `RptqDocument.rootQuery` | El informe predeterminado del documento (el Resultado). |
| `RptqQueryTable.upstreamQuery` | Una tabla cuyo origen es otra consulta, no una tabla de esquema remota. |
| `RptqQueryField.outputIndex`, `RptqQueryField.outputKey` | El nombre y el orden estables de las columnas de salida de un informe compuesto. |

La revisión 4 añade `RptqDocumentSection.ownerQuery`: cada consulta puede tener sus propias secciones y elementos
de diseño, de modo que cada informe de una composición tiene sus propias bandas y enlaces de
campos. Un lector debe aplicar todos los pasos hasta el `user_version` del documento; un lector más antiguo
rechaza un documento más nuevo en lugar de leer un esquema parcial. Un almacén de revisión 4
nunca reclama la extensión MADQL de revisión 5 que no contiene.

**Revisión 5: la definición MADQL estructurada.** Un documento guardado desde un programa
MADQL moderno candidato 2 (`madql save`) se escribe en la revisión 5. La extensión añade
tablas normalizadas con el prefijo `RptqMADQL`: `RptqMADQLProgram` (una fila marcadora con
`formatVersion`, `languageVersion`, `definitionDigest`, `rootNodeID` y texto canónico),
filas ordenadas `Source`, `Parameter`, `QueryNode`, `SelectItem`, `Relation`, `OrderKey` y
`Output`, y filas de referencia `Expression`/`ExpressionArgument` más `NamePath`. Las filas
estructuradas son autoritativas; el MADQL canónico se conserva como texto secundario
regenerable cuyo resumen `sha256:` se verifica en cada lectura. Una lectura de revisión 5
valida el marcador único del programa, el par de versiones formato/lenguaje (ambas 1), el
resumen, la integridad del árbol, las referencias, las identidades de puente y el texto
canónico; una definición ausente, duplicada, parcial, de versión desconocida o no
coincidente falla con `MADStoreErrorInvalidMADQLDefinition` y nunca recurre al grafo de
consultas heredado. No se almacenan credenciales, material secreto, valores de parámetros en
tiempo de ejecución, valores predeterminados ni filas de resultado en la extensión. Cada
nodo de consulta tiene una fila puente `RptqQuery` estable y cada salida pública una fila
puente `RptqQueryField` con su `outputKey`/`outputIndex`; los elementos, grupos y
ordenamientos de diseño siguen vinculados a esas identidades de campo estables. Los
guardados solo de diseño conservan las filas de extensión existentes, el resumen de
definición y la capacidad `madql-definition`; los cambios compatibles reescriben
atómicamente las filas de extensión validadas y el resumen del texto canónico conservando
las identidades supervivientes de puente/diseño y la capacidad.

Los campos de la tabla `RptqQuery`:

| Columna | Tipo | Notas |
|---|---|---|
| `identifier` | INTEGER | la clave de la fila |
| `cachedText` | TEXT | |
| `override` | INTEGER | |
| `overrideText` | TEXT | |
| `sqlSourceText` | TEXT | la última sentencia pegada aplicada con éxito, textualmente; NULL en caso contrario |
| `inDatabase_identifier` | INTEGER | clave foránea a `RptqDatabase` |

Estas columnas no cambian en la revisión 5: las filas puente las usan como antes.
`sqlSourceText` sigue siendo la procedencia de una sentencia pegada de SQL y no está
relacionada con una definición MADQL almacenada.

**Versiones de lenguaje de Stage 3D.** La revisión 5 acepta `languageVersion` 1 o 2. La versión 2 añade `RptqMADQLQueryExtension` (operador de conjunto y aristas de operandos) y `RptqMADQLExpressionExtension` (metadatos de funciones escalares y `CAST`), necesarias solo para documentos versión 2 y declaradas mediante la capacidad `madql-extended`; los documentos versión 1 no tienen filas de extensión; el escritor de revisión 5 crea ambas tablas de extensión nuevas vacías para la versión 1 (los lectores anteriores toleran esas tablas vacías) y conserva las expectativas de texto canónico. Una estructura versión 2 que declare versión 1 o carezca de una tabla de extensión requerida falla con `MADStoreErrorInvalidMADQLDefinition` en lugar de abrirse parcialmente. Los nodos compuestos guardan operandos en la extensión de consulta y mantienen sus nodos brazo como hijos de ámbito.
