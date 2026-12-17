# TECHNICAL_DEBT.md

Maintainability, resource-cost, duplication and test-divergence findings with a
concrete consequence. This is a record, not a task queue: recording an entry never
authorizes remediation or starts a `TASKS.md` item.

**Status key:** **Open** · **Deferred** · **Resolved** · **Closed**. Completed entries
are kept in a concise `## Resolved` section with links; follow
`mad-engineering-review` when the file or resolved section needs archiving (`*_ARCHIVE.md`
with a one-line index left here). New structured entries use `DEBT-NNN` IDs and the
fields below; legacy text without an ID is valid legacy material. Search existing IDs
and run `python3 -I scripts/docs/check_registers.py`.

## Open

### DEBT-001 — Windows ported engine tests lag behind Apple and Linux coverage
- **Component:** Engine test ports / Windows verification
- **Status:** Open
- **Where:** `Windows/Engine/Tests/` versus `Linux/Tests/` and `MAD/MADTests/`; examples: `MADBarcodeExportTests.m` (2 Windows tests vs 7 Linux and 8 Apple), `MADReportExporterTests.m` (56 Windows vs 66 Linux and 92 Apple), `MADDocumentObjectDataReferenceImageTests.m` (4 Windows vs 6 Apple), and the Stage 3E.1/3E.2 additions not copied to `Windows/Engine/Tests/`.
- **Evidence:** Measured on base `786b3f4` (2026-12-17) by counting tests and diffing the ported files; PRs #117/#118 also record that the Windows ported copies are older (for example 56 exporter and 2 barcode-export tests) and that new element/barcode/image tests were not duplicated there.
- **Impact:** The advisory Windows gate can stay green while new barcode, image and exporter behavior regresses on Windows; a Windows-specific portability failure is discovered only after merge or not at all. The divergence also makes platform test totals look like full coverage when they are a subset.
- **Next decision / missing proof:** Decide whether Windows keeps a curated subset or tracks the shared suites; if it tracks them, port the missing tests and add a documented drift check. Until then treat Windows totals as partial coverage and do not claim parity.

### DEBT-002 — Static-image and barcode export decodes or materializes per placement without a shared resource
- **Component:** Cairo PDF exporter, HTML exporter, image elements
- **Status:** Open (PR #119 addresses the static-image portion; barcode and byte-export costs remain pending audit after merge)
- **Where:** `MAD/Source/MADReportExporterPDFCairo.m -drawImageData:frame:cr:` decodes the PNG stream for every placement; `MAD/Source/MADReportExporterHTML.m -appendLine:toHTML:` base64-encodes image bytes for every placement; `MAD/Source/MADPrintPageElementImage.m -renderedImageData`.
- **Evidence:** Source walk shows per-placement Cairo PNG decoding and per-placement HTML data-URI encoding with no operation-scoped decoder/resource reuse on master. The repository's `scripts/bench/image_workload.py` reproduces the cost: the clean baseline for a 1000-row repeated/distinct fixture has 4,030 PDF placements, ~1.8 MB PDF output and ~2.7 MB HTML output; PR #119 records the bounded shared-resource candidate reducing repeated/distinct PDF size and keeping HTML byte-identical.
- **Impact:** CPU, transient memory and output size scale with placements rather than unique image content; repeated large images re-decode/re-encode unnecessarily. The eventual #119 cache is an operation-scoped 8 MiB/32-entry retained budget, not a process-memory limit; page-held/bypassed decoded resources and Apple's transient complete-pixel copy still need separate accounting after merge.
- **Next decision / missing proof:** After PR #119 lands, re-measure large/rotating/oversized content with production and explicit instrumented binaries, document residual page-held and barcode costs, and decide whether barcode reuse or streaming HTML encoding is justified. Do not add arbitrary file-rejection thresholds or change eviction policy without owner approval.

## Resolved

_None yet._
