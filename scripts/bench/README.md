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
Each workload's expected block also records the PDF content specification
(`page_count`, headings, group captions, parsed rows/totals and forbidden
text).  Fixture generation records `page_count` from the same CLI's export;
the textual expectations come from the fixture's validated expected block.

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

PDF validation runs outside the timed interval.  In addition to the `%PDF-`
header and `%%EOF` trailer, a small Swift helper (`pdf_oracle.swift`) is
compiled on demand against macOS PDFKit and extracts each page's text.  The
oracle then verifies page count, per-page headings, group captions, data values,
NULL/Unicode handling and totals; a structurally valid PDF from a different
report or with different values fails validation.  Extraction is cached per
artifact digest, so repeated deterministic samples pay for it once.  CSV
header order is also pinned to the compiled column order (for Sales,
`amount,id,label`), while the rendered layout order (`id,label,amount`) is
verified in the PDF.

Focused content validation of existing fixtures (no timing matrix; refresh and
export each selected workload once, plus the Sales A/B row-2 60.00 -> 600.00
variant) uses the same validators:

```sh
python3 -I scripts/bench/verify_fixture_outputs.py \
  --mad /path/to/release/mad \
  --fixtures /tmp/mad-bench/fixtures
```

The pure validation tests and the PDFKit oracle test run with:

```sh
python3 -I scripts/bench/test_bench_pdf.py
```

Useful filters while iterating:

- `--runs N` overrides the per-workload repeat counts (5 small, 3–4 large by default).
- `--workloads sales,archive` and `--operations export_pdf,refresh_cold` narrow cells.
- `--keep-workdirs` retains per-sample scratch directories for inspection.

The Python scripts use only the standard library and run with `python3 -I`.
PDF content validation requires macOS PDFKit (through `swiftc`/`xcrun`); it is
compiled on first verification, never used during the measured interval, and
is not linked into or required by the benchmarked CLI.

## Image element workload

`image_workload.py` is the opt-in static-image workload: it builds synthetic
headers/detail/footer layouts (core `none`, `repeated`, `distinct`, plus
`photo`, `transparent`, `sizes`, `rotating` and `oversized` modes), validates
the generated report JSON, HTML data URIs and PDF structure/visible geometry
independently, and measures wall/CPU/peak RSS with a tiny fork/wait4 helper
(`rss_exec.c`; true child peak RSS rather than the Python parent's inherited
high-water mark).  A limited classic-xref PDF inspector (`pdf_structure.py`)
fails closed on unsupported structures; visible output can be checked with
the macOS PDFKit helper (`pdf_raster.swift`).

```sh
python3 -I scripts/bench/image_workload.py --mad /cand/mad --baseline-mad /base/mad \
  --out /tmp/image-workload --rows 100,1000 --runs 3 --warmup 1 \
  --modes none,repeated,distinct --check-efficiency --keep-pdf
python3 -I scripts/bench/test_bench_pdf.py
```

`--check-efficiency` keeps embedded-resource assertions separate from
correctness.  Normal/production builds contain **no** environment-triggered
diagnostics writer: setting `MAD_IMAGE_RESOURCE_STATS` has no effect.  To
collect operation-scoped decode/hit/miss/eviction/bypass/retained high-water
counters, build a separate explicit Linux benchmark binary (never enable this
option for a normal or production build):

```sh
# Run inside the Linux toolchain image (the repo is mounted at /repo and the
# build/counter directories are host-owned or bind-mounted):
docker run --rm -v "$PWD":/repo -v /tmp/mad-bench-build:/tmp/mad-bench-build \
  -w /repo mad-linux:phase-b bash -c '
    cmake -S /repo/Linux -B /tmp/mad-bench-build -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld \
      -DMAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS=ON &&
    cmake --build /tmp/mad-bench-build -j"$(nproc)" --target mad-cli
  '
docker run --rm -v "$PWD":/repo:ro -v /tmp/mad-bench-build:/cand:ro \
  -v /tmp/image-counters:/out -w /repo mad-linux:phase-b bash -c '
    python3 -I /repo/scripts/bench/image_workload.py --mad /cand/mad \
      --out /out --rows 100,1000 --runs 1 --warmup 0 \
      --modes none,repeated,distinct,photo,transparent,sizes,rotating,oversized \
      --operations export_pdf,export_html,export_json_report --resource-stats \
      --check-efficiency --keep-pdf
  '
```

Report production timing from the normal Release binary in a separate run
without `--resource-stats`; record both binary SHA-256 identities and verify
the instrumented and production outputs match byte-for-byte for each cell and
operation before presenting counters.  The compile-time option adds
`MAD_IMAGE_RESOURCE_BENCHMARK_DIAGNOSTICS=1` only to the `mad` library target;
the benchmark process writes one JSON file per operation when
`MAD_IMAGE_RESOURCE_STATS` names it.  A process-level sentinel check (missing
path remains absent; an existing file stays byte-identical across success,
failure, cancellation and repeated exports) belongs with production evidence.
