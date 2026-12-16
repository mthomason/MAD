---
layout: default
title: "Tu primera ejecución con la línea de comandos `mad`"
description: "Compila o instala `mad`, ejecuta la demostración sin conexión de dos orígenes, lee y exporta un resultado, fija una generación de informe y usa un mapa de servicio."
lang: es-419
---

# Tu primera ejecución con la línea de comandos `mad`

Este tutorial usa la superficie de la Etapa 1 del binario `mad` en la rama actual `master` (la autoría
de la Etapa 2 también está implementada en `master`, pero no está publicada; la última versión estable,
v0.8.0, es anterior a ambas) para llevarte de una compilación a una consulta
funcional, un informe actualizado y una exportación fijada. Usa la demostración sin conexión para la
mitad de consulta y la muestra `Chinook-Standard.mad` versionada para la mitad de informe; no se
requiere ningún servidor de base de datos. La sección del mapa de servicio describe los comandos y los
archivos que aprovisiona un operador, pero su ejecución final necesita el servidor que nombran las
vinculaciones.

Cada comando siguiente lo implementa esta compilación. La superficie completa está en
[la guía de la CLI](../developers/cli.html); el lenguaje está en
[la especificación de MADQL](../developers/madql-spec.html).

---

## 1. Compilar o instalar `mad`

**macOS (nativo).** La CLI se compila a partir de las mismas fuentes que la aplicación, contra los
doce frameworks `macosx`:

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

Instálala bajo un prefijo con `--install-cli`:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

La aplicación empaquetada lleva el mismo binario en
`MAD Designer.app/Contents/MacOS/mad`, así que un Mac con la app instalada ya tiene la
herramienta.

**Linux (la imagen de ejecución).** `./Linux/build.sh --runtime` compila `mad-cli:latest`:

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

La imagen publicada es `ghcr.io/mthomason/mad`; en Apple silicon descarga la etiqueta amd64
explícitamente:

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows.** Desde un símbolo del sistema de PowerShell elevado, la compilación del motor produce
`Windows\Engine\build\mad.exe`:

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

Ejecuta la comprobación de instalación. Informa la identidad de compilación, el directorio de caché,
los controladores enlazados, los exportadores y el catálogo de mensajes:

```sh
mad doctor
```

---

## 2. Ejecutar la demostración sin conexión

`mad demo` escribe dos bases de datos SQLite, un archivo de vinculaciones y un programa MADQL. Nunca
necesita un servidor.

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

El directorio contiene `billing.sqlite3`, `ledger.sqlite3`, `sources.json` y
`balance.madql`. `mad run` encuentra `sources.json` junto al programa, así que no se necesita
ninguna opción. El programa une una lectura hoja sobre `billing` con otra sobre `ledger`, localmente, y
ordena el resultado:

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL` es el marcador de SQL NULL. El programa es el de
[la especificación de MADQL](../developers/madql-spec.html) §0.1; abre `balance.madql` para
ver las dos declaraciones `SOURCE`, las dos consultas hoja y la consulta componedora.

`check` valida el programa sin conectarse, y `plan` muestra sus etapas y el SQL de origen
que ejecutará:

```sh
mad check balance.madql
mad plan balance.madql
```

La comprobación advierte que la clave de unión no está demostrada como única y que las dos lecturas
de origen no son una transacción. Ninguna advertencia es un error; indican lo que el resultado
garantiza y lo que no.

---

## 3. Pedir JSON, CSV o una página más estrecha

`--json` escribe un sobre de comando. Las columnas, filas y recuentos del resultado son
miembros de ese objeto:

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv` escribe el encabezado a partir de las claves de salida y cada fila de la página de resultados.
`--columns` selecciona y ordena las claves de salida, y `--limit` y `--offset` paginan las filas:

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

Los formatos table y text muestran 25 filas de forma predeterminada; los formatos de datos CSV, JSON y NDJSON
llevan cada fila de la página. `--format json` escribe el objeto de resultado desnudo;
`--json` escribe el sobre del comando. En `run` y `result`, combinar `--json` con un
`--format` que no sea JSON es un error de uso.

---

## 4. Inspeccionar y actualizar un informe

Vuelve a la raíz del repositorio (`cd ..` desde `trial`) antes de estos comandos. Las rutas `/tmp`
siguientes son ejemplos POSIX; en Windows usa un directorio escribible. El informe de muestra
del repositorio almacena un origen Sqlite3 y una consulta. Estos comandos son sin conexión:

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect` lee el contenedor (`--json` añade el grafo de consulta y el estado de la caché);
`describe` lista las tablas, los campos y las claves de salida capturados; `query` imprime el
SQL generado; `validate` informa `valid · 0 diagnostics` para la muestra.

Copia la muestra antes de actualizar, para que el archivo versionado no se toque, luego publica un
resultado y léelo sin conexión:

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh` se conecta, ejecuta la consulta y publica una generación; `--json` informa tanto
el intento como el resultado disponible. `result` lee la caché publicada sin
conectarse, y `--summary` devuelve solo metadatos y columnas. `export --cached`
renderiza el resultado publicado en lugar de actualizar de nuevo.

Una actualización escribe un recibo, `generation.json`, junto a la caché de filas. Un token de generación
es opaco; lee uno de un resultado y luego pide exactamente esa publicación:

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached` y `--generation` son mutuamente excluyentes. `--max-age-seconds` rechaza una
publicación más antigua que el límite; la comparación usa solo la hora de publicación del recibo,
no la hora en que se obtuvieron las filas:

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

Una actualización fallida deja intacta la generación anterior. Las filas de un nodo no raíz también
se leen a través del recibo, y por eso un resultado de nodo necesita una actualización realizada por
esta compilación. `mad write` copia el documento sin editarlo:

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible` fija la hora, la propiedad y el orden de miembros del archivo, así que el mismo
documento escribe los mismos bytes en todas las plataformas.

---

## 5. Credenciales con un mapa de servicio

Un archivo de vinculaciones contiene solo campos de extremo no secretos. Guarda esto como `sources.json` en un
directorio de trabajo; no es el archivo de vinculaciones de la demostración:

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

Las tablas `Invoice` y `Payment` del programa de demostración deben existir en los orígenes
vinculados; de lo contrario, usa tu propio programa MADQL y nombres de tabla. Un mapa de
servicio es el almacén de credenciales sin interfaz basado en archivos. Genera una plantilla
deshabilitada para los orígenes de un archivo de vinculaciones:

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

La plantilla nombra un perfil y una vinculación por cada origen que lleva contraseña y no contiene
ningún secreto. Un operador habilita los perfiles y aprovisiona el sobre de secreto de cada perfil
en el directorio de credenciales, bajo el nombre de archivo que da su `secretRef`. El
proveedor es de solo lectura: valida el directorio y cada archivo (sin enlaces simbólicos, un archivo
regular, como máximo 64 KiB, permisos privados, el usuario efectivo como propietario) y nunca busca
nada más.

`credentials check` comprueba previamente cada vinculación requerida sin conectarse; falla hasta
que los sobres estén aprovisionados. La ejecución luego suministra el mismo mapa y directorio:

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

En un host systemd, `CREDENTIALS_DIRECTORY` suministra el directorio cuando
se omite `--credential-dir`. En macOS y Windows también hay disponible un almacén de usuario nativo:
`--store user` selecciona el Llavero o el Administrador de credenciales, y
`mad credentials add ... --prompt` (macOS) crea un perfil y una vinculación.

Para una credencial de un solo uso, la contraseña llega por la entrada estándar y el extremo se
fija por su digest SHA-256. Lee el digest con `sources show`:

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

Las contraseñas nunca se aceptan en argv. `--credentials USER:PASS` se eliminó con el
despachador heredado; use la entrada de un solo uso, un mapa de servicio o el almacén nativo. Linux
usa el Secret Service de la sesión cuando se compila con `libsecret-1`; una compilación sin él
informa `libsecret_absent`, y una sesión sin bus informa `no_session_bus`. El mapa de servicio y
la entrada de un solo uso siguen funcionando sin sesión de escritorio.

---

## 6. Ponerlo en un script

Un trabajo de CI o una entrada de cron usan los mismos comandos. Este script actualiza la demostración, escribe
CSV solo si el archivo no existe, y lee el recuento de filas del sobre JSON:

```sh
#!/bin/sh
set -eu
cd "$(dirname "$0")"
mad run balance.madql --bindings sources.json --format csv \
    --out reviewed.csv --no-clobber
rows=$(mad run balance.madql --json | \
    python3 -c 'import json,sys; print(json.load(sys.stdin)["rowCount"])')
printf 'balance: %s rows\n' "$rows"
```

Guárdalo como `report.sh` junto a `balance.madql`, dale permisos de ejecución y ejecútalo una vez. Una
segunda ejecución falla en `--no-clobber` en lugar de sobrescribir el CSV revisado, que es el
comportamiento previsto para un artefacto versionado.

---

## 7. Adónde ir después

- [La guía de la CLI](../developers/cli.html) es la superficie completa: descubrimiento, el sobre JSON
  y los códigos de salida, filas y terminales, credenciales, generaciones y límites.
- [La especificación de MADQL](../developers/madql-spec.html) da la gramática y la
  semántica local de comparación y agregación.
- [El borrador de la interfaz de la CLI](../developers/cli-spec.html) es el contrato futuro para la
  superficie diferida de la Etapa 3: trabajos, el shell y MCP.

La rama actual `master` implementa la Etapa 1, la Etapa 2 y la autoría de la Etapa 3C — `madql
save`, `emit` y `apply` (persistencia moderna de documentos MADQL de revisión 5 y el límite
`MADQL 1;` heredado), `check --for-save`, `layout`, migración de `sources`, `labels`,
`compose` y `diff` — pero ninguna versión etiquetada las incluye: la última versión estable,
v0.8.0, es anterior a estas etapas. Los trabajos, el shell interactivo y MCP siguen en la
Etapa 3. Los comandos MADQL independientes y `mad refresh`/`mad export` para documentos MADQL
modernos de revisión 5 aceptan parámetros de tiempo de ejecución tipados mediante
`--param NAME=JSON` y `--params FILE`; los valores se validan antes de conectar y nunca se
almacenan en el documento, la caché ni los registros, mientras que los comandos de edición
de `MADQL 1;` heredados siguen rechazándolos. Las fuentes de red gestionadas usan
`verify-full` de forma predeterminada, y cada actualización y exportación usa la misma
política gestionada. Una actualización de trabajo sin guardar o anulado temporalmente es una
vista previa de sesión: no guarda el documento ni reemplaza su resultado publicado.
