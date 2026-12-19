---
name: mad-driver
description: "Use when adding a MADDatabase driver or tracing registration, schema discovery, provider SQL, credentials, native parameters, streaming or cancellation."
---

# Trace a MAD database driver

Start at the affected boundary. For a query returning wrong SQL, inspect compilation and provider dialect selection before changing row delivery. For a missing driver in one executable, check registration and linkage first. For wrong values, pair with mad-types. Use mad-headless-port for portable source inventory changes.

## Connect the pieces

1. For a new provider, inspect the existing type constants and choose a distinct stable type. Subclass `MADDatabase`. Read the required methods of `MADDatabaseDataSource` for schema browsing, connection, SQL and query execution. Check dialect, quoting and metadata mapping against the actual provider. The graphical query compiler and MADQL may exercise different paths.
2. A separate `MADDatabaseConnection` subclass adopts `MADDatabaseDriver` and registers itself in `+load`. Keep `+Identifier` stable because it is stored in documents. Verify lookup by type, database class and construction from connection properties. Check document-relative URL handling for file sources.
3. Link the registration class into each supported executable. A passing framework build alone cannot prove discovery. Test in a fresh process and confirm the intended class actually executes.
4. Resolve synthetic credentials through the established caller path. Check effective endpoint, trust policy, database and principal independently of source nickname. Fail before use if authorization cannot be established. Keep values out of archives, arguments, traces and errors.

## Check a statement end to end

- Follow both SQL execution overloads. Check typed placeholders, parameter ordering, NULL, exact decimals and capability limits. Exercise the optional bound-parameter check. A fallback needs verified driver-specific literal encoding or an explicit refusal.
- Fill the supplied `MADDataTableWriting` destination. Verify zero-row column metadata, bounded streaming, late provider errors and sink failures. For PostgreSQL inspect single-row mode on the actual execution path. A search hit for PQexec elsewhere does not establish full-result buffering here.
- Audit connection ownership on success, error and cancellation. SQL Server can close the supplied process during execution. Never double-close. A cancellation check can run concurrently. End statement-specific monitoring before reuse and verify a subsequent query.
- Pair offline registration and type tests with real provider tests. Force an error after valid rows, verify no partial publication and check the next request. Report unavailable live suites separately. Use mad-test-lab for multi-source races.
- Classify provider findings separately: observed incorrect values (confirmed by live synthetic probes), source-level memory-safety concerns (not runtime-confirmed unless sanitizer evidence exists), and runtime-confirmed memory diagnostics. Route memory-safety findings through the private `SECURITY.md` advisory process; do not publish sensitive diagnostic or exploit details in public docs, registers, PR artifacts or test output. Prioritize containment before general type work when unsafe parsing is present (see Stage 3E.3A BUG-029).

## New provider handoff

Record the stable type and connection identifier, dialect, parameter capabilities, target membership, availability, live fixture and two smallest test commands for this checkout. Trace one real row through the supplied writer to the public result and a second operation after cancellation. For identity and trust failures follow mad-credentials. Flag provider-specific changes to shared loops for design review.

## Jump points

- `docs/tutorials/driver-authoring.md` — `the connection class and registration`
- `MADAPI/Source/MADDatabase.h` — `setQueryCancellationCheck:`
- `MADAPI/Source/MADDatabaseProtocol.h` — `canExecuteSQLWithBoundParameters:`
- `MADAPI/Source/MADDatabaseDriverRegistry.h` — `driverClassForType:`
- `MADPostgres/Source/MADDatabaseConnectionPostgres.m` — `+ (void)load`
- `MADPostgres/Source/MADDatabasePostgres.m` — `PQsetSingleRowMode`
- `MAD/Source/MADOperationRefresh.m` — `closeConnection: dbconn`
- `MADAPI/MADAPITests/MADDatabaseDriverRegistryTests.m` — `testASecondDriverForOneTypeRaises`
- `MADPostgres/MADPostgresTests/MADPostgresLiveTests.m` — `testExecuteSQLErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy`

## Stage 3E.3B MySQL BIT boundary

- `MYSQL_TYPE_BIT` wire bytes are big-endian `ceil(M/8)` (field length is bit width); validate width and buffer bounds before schema/rows. This build supports `BIT(1)` only (Boolean false/true/NULL); refuse wider widths with `MADMySQLFetch` 4535 naming the column and width without raw values, publish no rows/partial columns, and keep the connection usable for retry. Parameterized execution must enforce the same preflight.
