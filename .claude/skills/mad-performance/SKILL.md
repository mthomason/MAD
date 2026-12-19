---
name: mad-performance
description: Prevent MAD performance regressions by establishing comparable baselines, measuring execution time and memory, checking scaling and repeated workloads, investigating regressions, and publishing reproducible evidence. Use before changing query graphs, SQL generation, drivers, composition, caches, document load/save, rendering, exports, CLI or shared engine hot paths, and when diagnosing a hang, leak or memory spike.
---

# MAD performance verification

Root `AGENTS.md` makes performance an engineering requirement alongside correctness. Use `mad-verify` for functional verification; this skill adds targeted performance evidence, not a requirement to run every benchmark for every change. Do not turn an unrelated fix into an unauthorized optimization project.

## Establish the baseline before editing

1. Identify the affected workload and likely hot paths. Read the existing implementation and applicable design/behavior contracts. Search existing benchmark scripts, performance tests, prior artifacts and known regression records before inventing a harness. Prefer existing representative fixtures and budgets.
2. Record the unchanged base SHA, build configuration, toolchain, dependency/provider versions, machine/OS, available memory, dataset shape/size, relevant parameters and cache state. Use synthetic or approved non-sensitive fixtures. Record whether the baseline is dirty, and isolate the experiment from user work and concurrent agents.
3. Build the baseline and candidate from their actual sources using equivalent compiler flags, optimization levels, dependencies, and test harness. Keep separate worktree/build outputs where needed. Do not use a previously packaged binary as proof of an edited source tree. Separate build time from run time unless build performance is the task.
4. If work already started before baseline collection, reconstruct the unchanged base in a separate checkout/worktree without discarding current edits. If no comparable baseline can be measured, explain why and label the verification incomplete rather than inventing numbers.

For payroll measurements, see `references/payroll-baseline.md` for a local starting point. Use mad-test-lab before changing live fixture state.

## Choose workloads that can reveal regressions

| Surface | Representative checks |
|---|---|
| Graph / SQL generation | Increasing node/edge counts; joins, grouping, filters, composition depth; avoid redundant traversal and exponential enumeration. |
| Drivers / refresh / composition | Large row counts, wide rows, multiple sources, NULLs, data precision, round trips, materialization time and peak memory. |
| Cache and publication | Generation staging, pinned reads, offline access, repeated refreshes, failure/cancel cleanup, file sizes, retained generation counts. |
| Open / save / recovery | Large documents, repeated open/close, extraction and replacement; memory, disk growth and cleanup. |
| Viewer / rendering / export | First usable result, large reports, page counts, aggregates, repeated render/export, UI responsiveness. |
| CLI / shared adapters | Startup, machine output, long-running commands, repeated operations, bounded buffering and non-interactive behavior. |

Choose small, representative and stress cases as appropriate, including multiple sizes to expose unexpected scaling. Use identical inputs and compare outputs (row counts, identities, checksums or semantic assertions as applicable) so a faster incorrect or truncated result cannot pass. Preserve existing correctness, security and failure behavior. For remote providers, isolate network variability and report query counts and provider latency separately when feasible. Test cold/warm cache states separately rather than blending them.

For isolated worktrees inventory dependency and Compressor prerequisites. Check build identity before accepting any reused artifact. Measure a wide input with small projected output and a tiny substring of a large string. Report plain-text export separately from CSV, query materialization and refresh. For an interactive view, test the first, middle and final viewport while holding the same generation.

## Measure and record

- Measure wall time, CPU time and peak resident memory where supported. For long-running/repeated workloads, sample memory across cycles and after cleanup; peak memory alone does not prove a leak. Capture rows processed, query counts, I/O, cache/temp disk growth or time to first result as relevant. Use the same measurement method on both revisions.
- Prefer several comparable runs (e.g., five after documented warm-up for inexpensive deterministic workloads); choose fewer for expensive tests with reasons. Alternate baseline and candidate runs if practical; report raw samples, median and range or another justified statistic. Avoid claims of significance from a single noisy run. Keep debug, release, instrumented and uninstrumented results separate.
- Set a sensible timeout based on baseline/established policy for potential hangs; record elapsed time, exit status and whether termination was forced. Do not silently discard timeouts, OOMs, skipped runs or incomplete samples. Stop runaway synthetic experiments before exhausting the workstation.
- Platform measurement examples (verify units and tool availability): macOS `/usr/bin/time -l <command>` reports maximum resident set size in bytes; Linux GNU `/usr/bin/time -v <command>` reports maximum resident set size in KiB. For Windows use existing process/benchmark tooling and document what is actually measured. A parent-process metric may not cover child processes; measure the relevant engine process or process tree. Do not compare raw numbers across unlike environments.
- Inspect asymptotic changes in addition to elapsed timings: repeated graph traversal, O(n²) loops, repeated SQL/schema discovery, materialization or copies, unbounded buffering/caches, repeated full document reads, unnecessary locks and retained objects. Use profilers when needed to localize a regression, not as a substitute for comparable measurements.

## Decide readiness

Use established workload-specific budgets or baseline expectations. Do not invent a global permissible percentage regression or weaken existing budgets to pass. Assess repeatability, measurement noise, real workload impact and scaling. Treat new hangs, OOMs, unbounded growth or substantial reproducible degradation as defects, even when all functional tests pass. Fix and rerun affected benchmarks; if a trade-off is necessary, document its cause, impact and alternatives and obtain explicit approval before merging. If verification is blocked or inconclusive, report that plainly and do not claim performance readiness; a materially risky unverified change requires resolution or explicit user disposition before merge.

Add a targeted regression test or reproducible benchmark for a diagnosed issue when practical. Prefer deterministic complexity/operation-count/memory-bound assertions over flaky wall-clock CI thresholds. New performance gates or threshold changes require explicit approval. Do not widen scope into speculative optimizations.

## Cache, index and encoding baselines (Stage 3E.3A)

- Inventory the structures that scale with rows before changing materialization/rendering:
  `.maddb` row table (8192-byte pages), sort/group indexes, `MADArrayCaching` page layout/index
  table `ac(ci INTEGER PRIMARY KEY, ck BLOB)` keyed by layout hash and generation, publication
  receipt/column map, document store and the temporary MADQL workspace (`journal_mode=OFF`,
  `temp_store=FILE`, `cache_size=-8000`, lazy row source, operation-owned cleanup). Check `dbstat`,
  `EXPLAIN QUERY PLAN`, rowid seeks and generation retention sizes. One sort descriptor currently
  creates two identical single-column indexes (`i0`/`i1`: 4,587,520 B each = **15.50%** of a
  29,605,888 B/331,603-row report cache; both = **30.99%** combined; one potentially redundant copy
  = 15.50% / 4.59 MB / 560 pages; potential savings not realized savings; `DEBT-012`). The helper
  `sortDescriptorIndexGroupsForSortDescriptors:` emits the full descriptor list plus one single-key
  list per descriptor; no consumer names the indexes and `EXPLAIN` uses `i1` only. Size/build
  changes must account for or explicitly measure removal.
- Base benchmark (clean base `6002a15e1` CLI, 331,603 rows, 64 groups, macOS arm64; one run each,
  not a precision budget): cold/warm refresh 2.54/2.61 s, RSS 37.6/43.5 MB; result CSV 3.94 s;
  export CSV 4.64 s; json-report 118.03 s, RSS 165.5 MB, 343 MB output, 11,848 pages; composed
  parent refresh 3.56 s, RSS 74.7 MB, three 20.43 MB row files; rowid lookup p50 5.5 µs warm,
  region equality p50 8.1 ms, region+id order temp B-tree p50 2.13 s. Verify page partition
  counts/totals when measuring export. Historical UX.3 iOS page-layout cache numbers (331,603
  rows ~63.6 MB, random lookup p50 0.22 ms; 331,604 pages ~270.6 MiB) are from another app and
  platform; do not mix them with headless CLI measurements.
- Candidate typed encodings trade storage/order/lookup: for 100 ns precision (100k rows), fixed7
  UTC text is exact/orderable/equal at 7.43 MB table+index (range p50 ~0.0067 ms); fixed6 is lossy
  (only 9,937/100,000 exact) and must not be chosen; int64 100 ns ticks are exact/orderable/equal
  at 3.39 MB (range p50 ~0.0065 ms) and cover 0001–9999 but not full PG range; split day+intraday
  ticks cover wide range at 3.79 MB with composite index; preserving `datetimeoffset` needs a
  separate offset column with UTC instant order/equality (fixed7+offset 7.69 MB or ticks+offset
  3.65 MB; verbatim offset text misorders/equality 5/10). Signed duration int64 ticks 2.99 MB.
  Decimal `TEXT COLLATE MAD_DECIMAL` is exact+ordered at higher collation cost than BINARY/REAL;
  raw `DDMMYYYY` misorders. Full numbers/commands: `docs/project/design/STAGE3E3A_TYPED_FIELD_JOURNEY.md`
  and the Stage 3E.3A evidence package (`REPORT.md` §7, `measurements/`, `probes/`). No production
  cache format change is approved.

## Evidence report

Save raw measurements and commands in the owned local evidence directory; publish a curated report through `mad-pr-workflow` under a stable name such as `Performance report`.

Use this structure, omitting inapplicable metrics and marking unmeasured ones clearly:

```markdown
# Performance report
- Scope and risk:
- Baseline full SHA and candidate full SHA:
- Clean/dirty status, build and measurement environment:
- Dataset/fixture, cache state, repetitions, commands and exit statuses:
- Existing budgets / acceptance criteria:

| Workload | Baseline | Candidate | Change | Notes |
|---|---:|---:|---:|---|
| Wall time (median, range) | ... | ... | ... | ... |
| Peak RSS (same units) | ... | ... | ... | ... |
| Relevant workload counters | ... | ... | ... | ... |

## Scaling and repeated operations
## Output equivalence and correctness
## Regressions, failures, skips and limitations
## Conclusion and remaining work
```

Compute relative change only for comparable nonzero baselines: `(candidate - baseline) / baseline × 100%`; identify the direction of improvement. Include sufficient raw samples or reproducible commands to let a reviewer evaluate the claim. Do not upload sensitive data or pretend unmeasured metrics were collected. Reassociate reports only with the revision actually measured; refresh evidence after corrective commits.
