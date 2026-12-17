---
layout: default
lang: es-419
---

## 2. El contenedor

```
$ file Music.mad
Music.mad: bzip2 compressed data, block size = 900k
```

El escritor es `MADArchiveManager.m:86-100`:

| Propiedad | Valor | Dónde |
|---|---|---|
| Formato del archivo | `pax restricted` | `MADArchiveManager.m:88` |
| Filtro de compresión | bzip2 | `MADArchiveManager.m:95` |
| Archivos ocultos | **omitidos** | `MADArchiveManager.m:111` |
| Rutas de los miembros | relativas a la raíz del archivo | `MADArchiveManager.m:124-130` |

`pax restricted` significa pax POSIX con las extensiones que ustar ya cubre, de modo que
cualquier implementación de tar puede leer el archivo. bzip2 está en todos los gestores de
paquetes de todas las plataformas. **Nada del contenedor es específico de Apple.** Un archivo
`.mad` se descomprime con `tar xjf` tanto en macOS como en Linux y Windows.

### Miembros

Ambas muestras distribuidas contienen exactamente estas seis entradas, en este orden:

```
AdditionalContent/
StoreContent/
StoreContent/analyitics-wal
StoreContent/analyitics-shm
StoreContent/analyitics
meta.plist
```

`AdditionalContent/` está presente pero vacío en ambas muestras. Es el directorio que el
documento usa para una miniatura: `MADocument.m:571-583` lee
`thumbnail@2x.png` desde allí hacia `extraInformation`, y
`MADURLFactory.m:58-68` construye esa ruta. Lo escribe
`-writeAdditionalContent:toURL:…` (`MADocument.m:617-648`) como parte del
protocolo de contenido adicional de `UIManagedDocument`.

`StoreContent/` es el almacén persistente de Core Data, nombrado por
`+persistentStoreName` (`MADocument.m:650`), que devuelve `@"analyitics"`.

> El nombre está mal escrito, y está mal escrito **en disco, en documentos distribuidos**.
> No es una errata en un comentario que se pueda corregir: cambiarle el nombre cambia el
> nombre del archivo del almacén y rompe todos los archivos `.mad` existentes. Se queda, y esta nota existe para que
> el siguiente lector no lo «corrija».

`meta.plist` son los metadatos propios del documento, escritos en `MADocument.m:636-644`:

```xml
{
  "generator" => "MAD Designer"
  "version"   => 1
}
```

La versión se escribe como double (`MADocument.m:611`) y se lee como entero en
las muestras. Los consumidores deberían aceptar cualquiera de las dos formas.

### La cabecera de capacidades `1.1`

Un documento compuesto, un documento que contiene una definición MADQL moderna (revisión 5) o
un documento que requiere ambas escribe la versión de formato **1.1** en lugar de 1.0 y añade
un miembro `requirements.plist` junto a `meta.plist`. El registro es un plist XML pequeño:

```xml
{
  "format" => 1,
  "requiredCapabilities" => ["query-composition", "madql-definition"]
}
```

Un documento enumera solo las capacidades que requiere: `query-composition` para un grafo de
composición, `madql-definition` para una definición MADQL estructurada de revisión 5, o ambas
cuando requiere las dos; una composición sin definición MADQL enumera solo `query-composition`.
Un lector comprueba cada capacidad requerida contra la compilación antes de abrir el almacén y
antes de instalar el documento extraído: una capacidad desconocida, un registro ausente en un
archivo 1.1 o un registro mal formado (`format` incorrecto, una lista de capacidades vacía o
con elementos que no son cadenas, o XML no válido) produce un error accionable de «actualice
MAD Designer» en lugar de leer mal el documento. Un lector que solo conoce 1.0 rechaza un
archivo 1.1, y una versión menor de la cabecera más nueva que la que admite la compilación se
rechaza antes de la extracción. Un informe normal que no requiere ninguna capacidad permanece
en **1.0** sin miembro de requisitos: el registro es una adición, así que el resto del
contenedor no cambia. Las constantes de versión son
`MADFileFormatMajorVersion`, `MADFileFormatMinorVersion` y
`MADFileFormatCompositionMinorVersion` (usada para ambas capacidades 1.1), y los nombres de
capacidad son `MADDocumentCapabilityQueryComposition` y
`MADDocumentCapabilityMADQL` en `MAD/Source/MADConstants.m`; el archivo
escribe y comprueba el registro en `MADArchiveManager.m`.

**Capacidad de Stage 3D.** Los documentos de revisión 5 de versión de lenguaje 2 (consultas compuestas, funciones escalares, `CAST`, resto) declaran además `madql-extended` (`MADDocumentCapabilityMADQLExtended` en `MADConstants.m`). Estos documentos enumeran `madql-definition`, `madql-extended` y, si están compuestos, `query-composition`; los documentos MADQL base conservan solo `madql-definition` y versión de lenguaje 1. Los lectores anteriores rechazan `madql-extended` antes de extraer o escribir.
