---
layout: default
title: "Your first run with the `mad` command line"
description: "Build or install `mad`, run the offline two-source demo, read and export a result, pin a report generation, and use a service map."
---

# Your first run with the `mad` command line

This tutorial uses the Stage 1 surface of the `mad` binary on the current `master`
branch (Stage 2 authoring is also implemented on `master` but is unreleased; the latest
stable release, v0.8.0, predates both) to take you from a build to a working query,
a refreshed report and a pinned export. It uses the offline demonstration for the
query half and the checked-in `Chinook-Standard.mad` sample for the report half; no
database server is required. The service-map section describes the commands and the
files an operator provisions, but its final run needs the server that the bindings
name.

Every command below is implemented by this build. The full surface is in
[the CLI guide](../developers/cli.html); the language is in
[the MADQL specification](../developers/madql-spec.html).

---

## 1. Build or install `mad`

**macOS (native).** The CLI is built from the same sources as the app, against the
twelve `macosx` frameworks:

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

Install it under a prefix with `--install-cli`:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

The packaged application carries the same binary at
`MAD Designer.app/Contents/MacOS/mad`, so a Mac with the app installed already has the
tool.

**Linux (the runtime image).** `./Linux/build.sh --runtime` builds `mad-cli:latest`:

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

The published image is `ghcr.io/mthomason/mad`; on Apple silicon pull the amd64 tag
explicitly:

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows.** From an elevated PowerShell prompt, the engine build produces
`Windows\Engine\build\mad.exe`:

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

The two directories on `PATH` are required at run time: `mad.exe` finds GNUstep's
DLLs in `C:\GNUstep\x64\Release\bin`, and later commands use the unqualified `mad`.

Run the installation check. It reports the build identity, cache directory, linked
drivers, exporters and message catalog:

```sh
mad doctor
```

---

## 2. Run the offline demonstration

`mad demo` writes two SQLite databases, a bindings file and a MADQL program. It never
needs a server.

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

The directory holds `billing.sqlite3`, `ledger.sqlite3`, `sources.json` and
`balance.madql`. `mad run` finds `sources.json` beside the program, so no option is
needed. The program joins a leaf read on `billing` with one on `ledger`, locally, and
orders the result:

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL` is the marker for SQL NULL. The program is the one in
[the MADQL specification](../developers/madql-spec.html) §0.1; open `balance.madql` to
see the two `SOURCE` declarations, the two leaf queries and the composing query.

`check` validates the program without connecting, and `plan` shows its stages and the
source SQL it will run:

```sh
mad check balance.madql
mad plan balance.madql
```

The check warns that the join key is not proven unique and that the two source reads
are not one transaction. Neither warning is an error; they state what the result does
and does not guarantee.

---

## 3. Ask for JSON, CSV or a narrower page

`--json` writes one command envelope. The result's columns, rows and counts are
members of that object:

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv` writes the header from the output keys and every row in the result page.
`--columns` selects and orders output keys, and `--limit` and `--offset` page the rows:

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

The table and text formats display 25 rows by default; the CSV, JSON and NDJSON data
formats carry every row in the page. `--format json` writes the bare result object;
`--json` writes the command envelope. On `run` and `result`, combining `--json` with a
non-JSON `--format` is a usage error.

---

## 4. Inspect and refresh a report

Return to the repository root (`cd ..` from `trial`) before these commands. The `/tmp`
paths below are POSIX examples; on Windows use a writable directory. The repository's
sample report stores a Sqlite3 source and a query. These commands are offline:

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect` reads the container (`--json` adds the query graph and cache status);
`describe` lists the captured tables, fields and output keys; `query` prints the
generated SQL; `validate` reports `valid · 0 diagnostics` for the sample.

Copy the sample before refreshing, so the checked-in file is untouched, then publish a
result and read it offline:

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh` connects, runs the query and publishes a generation; `--json` reports both
the attempt and the result available. `result` reads the published cache without
connecting, and `--summary` returns metadata and columns only. `export --cached`
renders the published result instead of refreshing again.

A refresh writes a receipt, `generation.json`, beside the row cache. A generation token
is opaque; read one from a result, then ask for exactly that publication:

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached` and `--generation` are mutually exclusive. `--max-age-seconds` rejects a
publication older than the limit; the comparison uses the receipt's publication time
only, not the time the rows were fetched:

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

A failed refresh leaves the previous generation untouched. A non-root node's rows are
read through the receipt too, which is why a node result needs a refresh performed by
this build. `mad write` copies the document without editing it:

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible` pins the archive's time, ownership and member order, so the same
document writes the same bytes on every platform.

---

## 5. Credentials with a service map

A bindings file holds only non-secret endpoint fields. Save this as `sources.json` in a
working directory; it is not the demo's bindings file:

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

The demo program's `Invoice` and `Payment` tables must exist on the bound sources; use
your own MADQL program and table names otherwise. A service map is the headless,
file-based credential store. Generate a disabled
template for the sources in a bindings file:

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

The template names one profile and one binding per password-bearing source and contains
no secret. An operator enables the profiles and provisions each profile's secret
envelope in the credential directory, under the file name its `secretRef` gives. The
provider is read-only: it validates the directory and every file (no symlinks, a regular
file, at most 64 KiB, private permissions, the effective user as owner) and never scans
for anything else.

`credentials check` preflights every required binding without connecting; it fails until
the envelopes are provisioned. The run then supplies the same map and directory:

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

On a systemd host, `CREDENTIALS_DIRECTORY` supplies the directory when
`--credential-dir` is omitted. On macOS and Windows a native user store is also
available: `--store user` selects the Keychain or Credential Manager, and
`mad credentials add ... --prompt` (macOS) creates a profile and binding.

For a one-use credential, the password arrives on standard input and the endpoint is
pinned by its SHA-256 digest. Read the digest with `sources show`:

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

Passwords are never accepted in argv. `--credentials USER:PASS` was removed with the
legacy dispatcher; use one-use input, a service map, or the native store. Linux uses the
session Secret Service when built with `libsecret-1`; a build without it reports
`libsecret_absent`, and a session with no bus reports `no_session_bus`. The service map
and one-use input still work with no desktop session.

---

## 6. Put it in a script

A CI job or cron entry uses the same commands. This script refreshes the demo, writes
CSV only if the file does not exist, and reads the row count from the JSON envelope:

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

Save it as `report.sh` beside `balance.madql`, make it executable, and run it once. A
second run fails at `--no-clobber` instead of overwriting the reviewed CSV, which is the
intended behaviour for a checked artifact.

---

## 7. Where next

- [The CLI guide](../developers/cli.html) is the complete surface: discovery, the JSON
  envelope and exit codes, rows and terminals, credentials, generations, and limits.
- [The MADQL specification](../developers/madql-spec.html) gives the grammar and the
  local comparison and aggregation semantics.
- [The CLI interface draft](../developers/cli-spec.html) is the forward contract for the
  deferred Stage 3 surface: jobs, the shell and MCP.

The current `master` branch implements Stage 1, Stage 2 and Stage 3C authoring — `madql
save`, `emit` and `apply` (modern revision-5 MADQL document persistence and the legacy
`MADQL 1;` boundary), `check --for-save`, `layout`, `sources` migration, `labels`,
`compose` and `diff` — but no tagged release includes them: the latest stable release,
v0.8.0, predates these stages. Jobs, the interactive shell and MCP remain Stage 3.
Standalone MADQL commands and `mad refresh`/`mad export` for modern revision-5 MADQL
documents accept typed runtime parameters through `--param NAME=JSON` and
`--params FILE`; values are validated before connections and never stored in the
document, cache or logs, while legacy `MADQL 1;` editing commands still reject them.
Managed network sources default to `verify-full`, and every refresh and export uses the
same managed policy. A refresh of unsaved or temporarily overridden work is a session
preview: it does not save the document or replace its published result.
