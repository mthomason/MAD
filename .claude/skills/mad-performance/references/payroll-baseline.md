# Local payroll comparison

Read the benchmark section of TestDatabase/payroll/README.md and check TestDatabase/payroll/lib/payroll_bench.py --help. Run from each revision's own clean checkout. Use separate output directories. Set MAD to the matching executable's absolute path, BUILD_CONFIG to its actual configuration and OUT to a new JSON file outside the checkout in an existing directory.

```sh
python3 TestDatabase/payroll/lib/payroll_bench.py madql \
  --scale 1k --cli "${MAD:?}" --provenance strict \
  --expected-commit "$(git rev-parse HEAD)" --build-config "${BUILD_CONFIG:?}" \
  --out "${OUT:?}"
```

This is a standalone smoke measurement. Inspect every outcome, budget and provenance field. A report can record a refusal. Use the harness's run command for ordinary and composed comparisons. Select scales representative of the change, retain default limits as a control and label diagnostic overrides separately. Never relax strict provenance to fix a stale build.

Keep inputs, optimization, cache state and concurrency comparable. Interleave baseline and candidate after warmup. Compare raw runs, medians, peak resident memory, temporary storage and output digests or exact typed rows. Check row counts and independent integer-cent totals. Separate source transfer, local joins, rendering and export. A desktop benchmark cannot establish physical iOS memory use. Use the parent skill for acceptance and reporting.
