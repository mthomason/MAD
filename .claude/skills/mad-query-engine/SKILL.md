---
name: mad-query-engine
description: "Trace ordinary and composed report SQL, active fields, dependency ordering, SQLite ATTACH joins or unexpected refresh rows."
---

# Trace a report refresh

Identify the execution path before changing SQL. For modern MADQL ASTs or persisted SELECTs start with mad-madql. Use this procedure for stored report queries and their composition. Use mad-cache for publication failures and mad-performance before touching a hot path.

## Find the first divergent result

1. Record the selected query ID, logical root, expected output names and order, and expected row grain. A node may be viewed independently of the root. Trace the selected query in its store context. Check dialect, active field selection and generated SQL alongside the field-key sequence. Layout dependencies can affect active fields on ordinary reports. Modern explicit projections have their own contract.
2. For a missing or wrong column, compare schema field → query field → public output key and index → materialized column → layout reference. Distinguish table aliases from output aliases. Preserve hidden operational dependencies. Never repair a layout by guessing from column position or alphabetical order.
3. For composition, validate the graph before driver access. Follow upstream references from the explicit root and distinguish cycles from a shared dependency. Check missing links and mixed remote/upstream tables. The attachment limit applies to direct inputs of a composing node, independently of graph depth. Inspect the current validator and SQLite build before changing limits.
4. Follow leaf compilation and driver execution to the materialized result. A composing parent opens child row databases read-only under attachment aliases and evaluates its own SQL locally. Compare the actual ON keys and effective WHERE filters. Moving a predicate across an outer join can discard unmatched rows.
5. Separate SQL aggregation from report bands. Two invoice lines joined to three reviews yield six matching detail rows. Verify counts and amounts at each business grain. Do not apply DISTINCT to hide duplication.

## Verify the fix

Compare direct leaf, parent and root results on the same inputs. Include NULLs, duplicate matches and an unmatched parent. Change one leaf and verify refresh really reads it. Fail a second leaf and check that no partial root is published. Observe completion and generation identity, since the previous result can already have the expected row count. Capture only redacted diagnostics.

## Selective lookup

- `MAD/Source/MADQueryFull.m` — `SQLOnlyActiveFields:`
- `MAD/Source/MADOperationRefresh.m` — `refreshComposingNode:`
- `MAD/Source/rptq/RptqDocument+Extras.m` — `validateCompositionGraphWithError:`
- `MAD/Source/rptq/RptqQuery+Extras.m` — `orderedOutputFieldsWithError:`
- `MAD/MADTests/MADQueryFullTests.m` — `testActiveFieldsSelectListOmitsUnreferencedFields`
- `Linux/Tests/MADHeadlessDocumentTests.m` — `testTheRefreshChainFillsTheRowCache`
- `docs/project/design/MADQL_IMPLEMENTATION_MAP.md` — `Cache materialization, attachment, refresh and composition execution`
