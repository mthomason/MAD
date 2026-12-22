---
name: mad-architecture
description: "Use to locate ownership of a MAD feature across frameworks, native apps and CLI, or to trace a cross-platform defect before editing."
---

# Find the owner before changing code

Start with the user's observable operation. Locate one real entry point, one shared implementation and a test that would catch the defect. Stop expanding the search once the applicable contract is clear. The framework inventory in mad-docs is a navigation aid. Verify ownership at the declaration.

| Starting point | Follow next |
|---|---|
| AppKit window or Viewer | Trace MADMacDocument into MADHeadlessDocument. Check document identity and the owning refresh completion before changing UI state. |
| iOS document | Follow MADocument, including its UIDocument lifecycle and the selected query. Keep Apple-specific code at the platform boundary. |
| Windows app | Follow the WPF action through its client request and the serve handler. Check the native engine version before changing shared behavior. |
| CLI or serve | Find the exact command registration or method handler. Trace into the shared service. Use mad-cli. |
| Stored definition vs displayed result | Separate the saved archive, edited working copy, published result and rendered pages. Choose mad-document, mad-cache or mad-reporting. |
| Driver or SQL | MADAPI declares MADDatabase. Provider implementations and the report engine have separate responsibilities. Choose mad-driver, mad-query-engine or mad-madql. |
| Platform capability or parity gap | Start with `docs/project/registers/UI_COVERAGE.md` and `mad-ui-coverage`; identify the engine capability, each surface entry point, persistence/round-trip and behavioral evidence before claiming parity or missing support. |

## Extending MAD

Trace a comparable implementation from registration or construction to the consuming surface and a failure test. Use mad-driver for acquisition, mad-credentials for authorization, mad-exporter for file formats and mad-report-element for a single visual object. A new view should first demonstrate bounded, offline reuse of the selected result without a refresh or a changed generation. Verify the actual interfaces before assuming a view registry exists.

## Trace and prove

1. Compare the same minimal input through affected consumers. If the typed rows agree but the page differs, inspect the renderer and selected layout. If only one client fails, compare request, endpoint, document, node, generation and error handling first.
2. Keep common business rules in shared code. Verify each affected adapter forwards the result and failure. UI tests should wait on the matching operation, even when old and new row counts are identical.
3. Check nested instructions. Use mad-headless-port for portable source changes and mad-verify for the smallest meaningful regression test. Keep the current task's test and approval boundaries.

## Evidence anchors

- `.claude/skills/mad-docs/references/project-map.md` — `## Source map`
- `MADAPI/Source/MADDatabase.h` — `@interface MADDatabase`
- `MAD/Source/MADocument.m` — `@implementation MADocument`
- `MAD/Source/MADHeadlessDocument.m` — `@implementation MADHeadlessDocument`
- `Mac/Source/MADMacDocument.m` — `activeRefreshGeneration`
- `Mac/Tests/MADMacSmokeTest.m` — `MADSmokeRefreshComposed`
- `CLI/serve-protocol.py` — `engine-info advertises node-result`
- `docs/project/registers/UI_COVERAGE.md` — `## Maintenance procedure`
