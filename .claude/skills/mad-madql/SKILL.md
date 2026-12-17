---
name: mad-madql
description: "Trace MADQL SELECT syntax, binding, planning, execution, canonical emission or document save, emit and apply behavior."
---

# Trace a MADQL feature

First identify the frontend. Modern SELECT statements can begin with parameter declarations or WITH. The historical MADQL 1 editing profile uses MADQLProgram and MADQLCheck. SQL entry has a separate compiler. Find the actual dispatch before selecting a parser. Consult the public MADQL spec for the current grammar and the implementation map for adjacent paths. Avoid copying a fixed feature inventory into this skill.

## Isolate the failing phase

1. Minimize to one query, typed source metadata and independent expected rows. Preserve original UTF-8 bytes for scanner errors. Check the AST, diagnostic spans, alias quoting and expression precedence. Verify the canonical printer also knows any added syntax.
2. Bind against a catalog. Inspect lexical scope, source symbols, qualified column identity, shared WITH dependencies, hidden keys, output order, exact types, scale and nullability. Distinguish caller-supplied runtime values from stored declarations.
3. Inspect the executor's plan and compare source-node operations with local SQLite operations. Check provider capabilities, collation, NULLs, decimal precision, join multiplicity, parameter redaction and clause placement before changing pushdown. Retain a local operation or refuse when equivalence is uncertain. Preserve bounded row delivery and cancellation.
4. Check standalone execution and document representability separately. For persisted queries inspect structured rows, canonical text and digest validation. Never bypass mismatches. Keep runtime credentials and parameter values out of documents. Consult mad-document before changing storage. Preserve old-reader refusal for unsupported capabilities.
5. For apply, track field IDs and dependent elements by node. Rename formula references simultaneously in their original scopes, preserving quotes, literal text, comments and layout positions. Test a swap and a child field sharing a root name. Refuse ambiguity before touching original files. Stored formula text alone proves no render-time evaluation.

## Verify observably

Compare direct, nested and WITH equivalents where their semantics agree. Include a shared dependency and inspect actual execution count. Save, exit, reopen, emit, parse, reapply and emit again. Compare typed rows and multiplicity, explicit ordering, layout dependencies and deterministic text. Change data to distinguish refresh from cached success. Confirm incompatible edits leave input and sentinel destination bytes unchanged.

For compounds compare a NULL arm in both positions, mixed scales, distinct versus bag counts and an INTERSECT nested in UNION. Check final ordering against visible output names. Verify parenthesized operands and compatible edits after save and reopen. A successful bind with a runtime type failure still needs investigation.

## Selective lookup

- `MAD/Source/MADQL/MADQLStatement.m` — `MADQLParseStatement`
- `MAD/Source/MADQL/MADQLCheck.m` — `checkProgram:`
- `MAD/Source/MADQL/MADQLBinding.m` — `bindStatement:`
- `MAD/Source/MADQL/MADQLExecutor.m` — `planWithCatalog:`
- `MAD/Source/MADQL/MADQLDocumentPersistence.m` — `MADQLCanonicalTextForStatement`
- `MAD/Source/MADQL/MADQLDocumentAuthoring.m` — `MADQLFormulaTokenize`
- `MAD/Source/MADQL/MADQLDocumentRefresh.m` — `refreshDocument:`
- `MAD/MADTests/MADQLTests.m` — `testExecutorWithSharedNodeExecutesOnce`
- `MAD/MADTests/MADQLDocumentPersistenceTests.m` — `testCanonicalRoundTripAndStructureAuthority`
- `docs/project/design/MADQL_IMPLEMENTATION_MAP.md` — `Separate SQL entry compiler`
