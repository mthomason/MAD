# MAD CLI benchmark tools

These scripts build deterministic report fixtures and measure a Release `mad`
CLI across the refresh/review/export path.  Raw samples and large fixtures stay
outside the repository (default under `/tmp/mad-bench`); only the generator and
driver are checked in.

## Fixtures

The five workloads are small Sales, a 10,000-row grouped report, a 50,000-row
detail report with realistic non-repeating text, a multi-cache composition, and
a large-definition archive carrying embedded images.

```sh
python3 -I scripts/bench/generate_fixtures.py \
  --mad /path/to/release/mad \
  --out /tmp/mad-bench/fixtures
```

`--out` must be a fresh or empty directory.  The script writes a
`fixture_manifest.json` with row counts, sizes, sample rows, totals and SHA-256
digests; `run_bench.py` verifies every fixture against it before measuring.

## Measurements

One binary (single-build run):

```sh
python3 -I scripts/bench/run_bench.py \
  --mad candidate=/path/to/release/mad \
  --fixtures /tmp/mad-bench/fixtures \
  --out /tmp/mad-bench/results-candidate
```

Paired A/B run (alternating ABBA blocks, one warm-up per cell and binary):

```sh
python3 -I scripts/bench/run_bench.py \
  --mad head=/path/to/head/mad \
  --mad corrected=/path/to/corrected/mad \
  --fixtures /tmp/mad-bench/fixtures \
  --out /tmp/mad-bench/results-head-corrected
```

Each sample copies the fixture into a fresh work directory with a fresh
`CFFIXED_USER_HOME`, so cache and receipt state never leak between samples.
Wall time, child user/system CPU, peak RSS and output digests are recorded;
warm-up samples stay in `samples.jsonl` and are excluded from `summary.json`.
Validation checks row counts, values, NULLs, ordered columns, generation
identity and deterministic output bytes, and a failed validation aborts rather
than producing a misleading timing.

Useful filters while iterating:

- `--runs N` overrides the per-workload repeat counts (5 small, 3–4 large by default).
- `--workloads sales,archive` and `--operations export_pdf,refresh_cold` narrow cells.
- `--keep-workdirs` retains per-sample scratch directories for inspection.

Both scripts use only the Python standard library and run with `python3 -I`.
