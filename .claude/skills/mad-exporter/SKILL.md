---
name: mad-exporter
description: "Use to add a MAD export format, diagnose exporter discovery or verify data, rendered, file and stream output behavior."
---

# Add or trace an export format

First decide what the recipient should see. Data uses the ordered public projection. A flowing representation can consume resolved report content. A paginated representation follows the selected layout and paper. Use mad-reporting for layout problems and mad-cache for reviewed result lifetime.

## Implementation path

1. Read MADReportExporting and the closest working format. Inspect construction, options and caller ownership before copying code. Supply a distinct stable format name, description, extension, output-path requirements, availability and an actionable unavailable reason. Respect existing localization and option handling.
2. Implement the protocol and register the class using the existing exporter pattern. Preserve duplicate-name detection. Follow mad-headless-port for portable source inventory changes. Test discovery in a fresh linked executable, with and without optional dependencies where applicable.
3. Verify format enumeration, usage text, one-shot CLI, serve requests and native menus separately. Record where a client intentionally supports a subset. Keep format logic out of refresh and page traversal.
4. Capture the requested document, node, generation and relevant paper before asynchronous work. Obtain the matching export source. Never substitute a newer result on failure. Follow caller and exporter responsibilities for staging, final publication and cleanup. Propagate underlying errors including finalization failures.

## Small proof

Use a fixture with public order different from layout order, Unicode, quoted text, NULL, an empty cell and exact money. Check escaping, binary versus text output, deterministic mode where supported and bounded processing at scale. Test required-path refusal and a write failure after partial progress. Compare the destination bytes from disk, including an existing sentinel. A stream cannot retract bytes already sent, so test final status and framing separately. Keep diagnostics out of the payload. Hold A, publish B, then export A or explicitly refuse.

## Integrity and coverage

An export must emit complete verified values or fail explicitly and preserve an
existing destination (`AGENTS.md`, `ENGINEERING_PRINCIPLES.md`). Confirmed R1.0
findings include BUG-076 (HTML rendered export succeeds with incomplete content),
BUG-077 (`inspect`/summary availability metadata) and BUG-078 (CSV scale loss under
wrong metadata); approved failure behavior is D1 in
`docs/project/design/MAD_RESULT_INTEGRITY.md`. Record exporter platform coverage
(for example iOS PDF-only share-sheet export, `UI_COVERAGE.md` UI-097) with
`mad-ui-coverage`.

## Source anchors

- `MAD/Source/MADReportExporting.h` — `requiresOutputPath`
- `MAD/Source/MADReportExporterRegistry.m` — `exporterClassForFormat:`
- `MAD/Source/MADReportExporterCSV.m` — `registerExporterClass: self`
- `MAD/MADTests/MADReportExporterTests.m` — `testTheBuiltInFormatsAreRegisteredByLinking`
- `MAD/MADTests/MADReportExporterTests.m` — `testASecondExporterForOneNameRaises`
- `MAD/MADTests/MADReportExporterTests.m` — `testRenderOperationPinsOneGeneration`

## Stage 3E.3B exact export option

- `+supportsExactValues` on the exporter class opts a format into `MADReportExportOptionsExactValues`; callers must check it before side effects and refuse unsupported formats (`E_UNSUPPORTED`/`exact_unavailable`). JSON/JSON-report implement it as `mad.report/2`: declared `encoding`s, canonical decimal/unsafe-integer strings, base64 binary and complete refusal (`MADReportExport` code 6, column key in userInfo, no raw value) while preserving an existing destination on failure. Legacy `mad.report/1` output remains byte-identical. See `MAD/Source/MADReportExportSource.m` and `docs/project/design/STAGE3E3B_DATA_INTEGRITY.md`.
