---
layout: default
---

## 9. Verification

The claims in §§2-5 are reproducible (run these from the repository root):

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

The claims in §5 are reproducible from a device or simulator container:

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

Any change to the format must extend the round-trip fixtures described in
`docs/developers/cli.md` §6, so that the definition in this file is pinned by a test rather than
by this prose.  The container's fixture exists as of 2026-10-16
(`../Linux/Tests/MADArchiveManagerTests.m`: unpack, repack, unpack again, member list and
bytes unchanged), and §7.2's checkpoint bit is pinned by the writer that sets it (`mad
write`).  The writer's *reproducible mode* — fixed member time, ownership 0, sorted
walk — is what makes two platforms' documents equal; it is opt-in, so an ordinary
archive still records the filesystem's metadata, and it is not a format version (the
file is v1 either way).

Revision-5 and container-1.1 fixtures are pinned by `MAD/MADTests/MADQLDocumentPersistenceTests.m`
and its identical Linux and Windows copies.  They cover revision 2/3/4 open and save
preservation (no extension tables, `user_version` unchanged, no archive rewrite);
transactional revision-5 migration/write and rollback (including read-only refusal);
missing/duplicate marker, missing extension table, unknown format/language version,
malformed digest/root and contradictory-version refusals; a revision above the readable
maximum refused as unsupported; container 1.1 `requirements.plist` capabilities
(`query-composition` and `madql-definition`), ordinary 1.0 archives without a requirements
member, and unknown-capability refusal; canonical round-trip, structure-authority and
digest verification; exact decimals, `WITH`/shared-node reuse, joins and parameters;
authoring alias/reorder/predicate/layout preservation; and refresh
publication/parameter-validation failures.  The process-level lifecycle fixtures
`CLI/Tests/run-madql-document-tests.sh` and `CLI/Tests/run-modern-payroll-tests.py` add
container/store inspection, canonical emit/apply stability and parameter/redaction checks.
§5 is the part with no such fixture today — the companion files are
described here from measurement, and nothing fails if the measurement stops being
true.

Stage 3D adds shared MADQL checks for direct cross-source joins, compound queries (`UNION ALL`, `UNION`, `INTERSECT`, `EXCEPT`), scalar functions, `CAST` and remainder; persistence tests for revision-5 language version 2 extension rows and old-reader capability refusal; `CLI/Tests/run-madql-stage3d-tests.py` process acceptance over portable SQLite fixtures; and live SQL Server 2022, PostgreSQL 17 and MySQL 8.4 acceptance evidence for the A, B and C1 scenarios with disposable test-owned databases and roles removed afterward.
