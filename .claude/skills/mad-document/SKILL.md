---
name: mad-document
description: "Use for .mad archive and store changes, compatibility, migration, open/save, Save As, recovery or damaged layouts after editing."
---

# MAD document lifecycle

A .mad file packages a report definition. Trace the outer container through MADArchiveManager, including the version header, compressed tar payload and requirements.plist when present. Trace the SQLite definition store through MADStore. Query definitions, field identities and layout relationships serve a different purpose from a refreshed SQLite result table. Determine what is included from the applicable writer and version before assuming any result data travels with the file.

Identify the object at risk before changing a writer. The saved report definition, editable working copy, recovery checkpoint and materialized query results have independent ownership. Keep saves explicit under the applicable document policy. A recovery checkpoint protects unsaved work. For row results and publication, use mad-cache.

## Trace a defect

1. Work on a disposable copy. Record the original hash, archive/header generation, required capabilities, store revision and the operation that fails. Open through a supported reader. Modern archives can have a version header before the compressed tar payload. Older sample listings alone cannot establish the current manifest. Inspect the archive manager before assuming a raw tar stream or hard-coding member names.
2. Trace extraction and requirements validation through the reader for the failing platform. Distinguish an unreadable archive from a readable store with unsupported features. Check the store's version gates before changing schema. A normal open must preserve original bytes. Test unknown requirements, unsupported versions and interrupted writes.
3. For a field or band lost on save, inspect stable identifiers, relationship order and the incremental write path. A destructive replace can reset an existing relationship position. Compare stored rows and rendered order after a fresh reopen. Check layout-only saves as well as query edits.
4. For modern MADQL, validate the structured graph and its canonical text and digest together. Preserve explicit projections, logical sources, field bindings and parameter declarations. Keep runtime values and credentials external. Use mad-madql for compiler changes.
5. For Save As, verify the original hash, new document identity, subsequent save target and reopen. For recovery, exercise two crash cycles, exclusive session ownership and a damaged newest checkpoint. Never discard the only recoverable copy to fix an open failure.

For compound edits, compare persisted node and field identities before and after canonicalization drops redundant parentheses. Exercise read-only open, incompatible requirements, unexpected extension records, a compatible rename and a refused dependency removal. Verify stored relationships after process exit, independently of the emitted text.

## Verification

Use mad-verify to select platform commands. Prove the relevant compatible round trip, a refusal with unchanged source and destination, and rollback under a controlled failure. Check older readers before adding a format requirement.

## Source anchors

- `MAD/Source/MADArchiveManager.m` — `archiveRequirementsFileName`
- `MAD/Source/rptq/store/MADStore.m` — `sqlite3_open_v2`
- `MAD/Source/MADArchiveManager.m` — `unarchiveWithError:`
- `MAD/Source/MADHeadlessDocument.m` — `readFromURL:`
- `MAD/Source/rptq/store/MADStore.m` — `writeRowForObject:`
- `MAD/Source/MADDocumentRecoveryStore.m` — `checkpointDocument:`
- `docs/project/design/MADQL_PERSISTENCE.md` — `projectionMode`
- `MAD/MADTests/MADQLDocumentPersistenceTests.m` — `testExplicitMADQLMigrationRollsBackOnFailureAndReadOnly`
