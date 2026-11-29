**English** | [简体中文](translations/SECURITY_zh.md) | [日本語](translations/SECURITY_ja.md) | [Português (Brasil)](translations/SECURITY_pt-BR.md) | [Deutsch](translations/SECURITY_de.md) | [Español](translations/SECURITY_es.md)

# Security Policy

## Supported versions

Only the latest release receives security fixes. The latest release is
**0.8.0**; anything older is unsupported, and users are expected to upgrade.

| Version | Supported |
|---|---|
| 0.8.0 (latest release) | :white_check_mark: |
| everything earlier | :x: |

## What is in scope

* The engine and its frameworks: the `.mad` reader and writer, the query
  compiler and composition, the renderers, the four database drivers (MySQL,
  SQL Server, PostgreSQL, and SQLite), and the `mad` CLI.
* The apps, MAD Designer and MAD Viewer, on macOS, Windows, and iOS, for the
  parts reachable from a document or a connection: document parsing, credential
  storage, composition, and anything that takes a server answer or a file as
  input.
* The headless engine and CLI on Linux and Windows.

Please remember the trust model: a `.mad` document contains a query, and
opening one is choosing to run a report — the format is a definition, not
sandboxed code, and no code inside a document is ever executed.

## Reporting a vulnerability

**Do not open a public issue.** Report privately through GitHub's **Report a
vulnerability** flow (**Security → Advisories → Report a vulnerability**). It
keeps the report confidential and lets us publish an advisory with you credited
when the fix lands.

Include, if you can: the affected component and version, a minimal reproducer
or the document/query that triggers it, and the impact you expect. You will
get an acknowledgement within a week and a fix or a written assessment as
soon as one exists.

## Expectations

There is no bug bounty. The project is a solo maintainer's effort; what you
get is a fast, credited fix and a written advisory. Responsible disclosure
(the report stays private until a fix ships) is assumed, and the advisory
names reporters who want to be named.

## Known, accepted trade-offs

These are design decisions, not reportable bugs — they are documented in the
spec and the bug register, and changing them is a product decision:

* The shipping container carries the 8-byte `MADFILE\0` magic, so a reader can
  validate it by content, but documents written before the magic (v0) are
  headerless and the reader falls back to them. The "no magic bytes" hazard
  (H1 in [`docs/06-hazards.md`](docs/06-hazards.md)) describes that v0 history;
  the format-status note in [`docs/README.md`](docs/README.md) records the
  history and the normative v1 target, and the full spec rewrite remains a
  separate task.
* The render cache is keyed by filename and page size, not content
  ([`docs/05-companion-files.md`](docs/05-companion-files.md) §5.3), so editing
  a document under the same name can serve stale pages until the cache files
  are removed.
* The test suites' database credentials in
  [`docs/project/build/DEVELOPER.md`](docs/project/build/DEVELOPER.md) are throwaway
  local-docker credentials, not production secrets.
