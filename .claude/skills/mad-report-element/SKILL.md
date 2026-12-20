---
name: mad-report-element
description: "Use to add or trace a MAD report element such as a barcode, label or image, or diagnose lost bindings, measurement and section overflow."
---

# Follow a report element from definition to output

Compare the closest working element with a contrasting one. A static label supplies its own content. A data label resolves a field. A barcode may present a value through an encoder. Keep value computation independent of how often a page is drawn.

## Trace a vertical slice

1. Identify the persisted discriminator, stable ID, owning node, section, frame, position, style, options and field dependencies. Check copy, edit, undo, save, reopen and migration. Reuse supported primitives. Never recycle persisted type identifiers or silently erase an unsupported definition.
2. Trace data-reference construction separately from drawing-object construction. At the Stage 3D baseline both dispatch by type. Check actual dispatch sites in the checkout. A new enum case alone is insufficient. Trace invalid input and nil objects all the way to the host and exporter.
3. Follow the page builder's row context, selected layout, resolved content, section offset, line representation and optional drawing block. Keep the page loop generic. Use mad-reporting for group, page and aggregate scope. Inspect availability in native and headless builds separately.
4. Map each supported editor, palette, inspector, preview, accessibility label, rendered exporter and fallback. For a barcode test known data with an independent decoder when available. Check invalid data, missing encoder, insufficient bounds and a mixed page. Do not infer successful encoding from a nonempty image.

## Distinguish placement from rendering

Compare generated and manually moved elements with the same section and printable area. Record the proposed frame, stored frame after reopening, coordinate transform and final visible bounds. Check overflow in both axes, clipping, wrapping, font metrics, DPI and first/boundary/last page. Correct the earliest faulty stage. Preserve existing user-authored frames in unrelated operations.

Verify repeated rendering leaves content and document state intact. On failure check visible error and unchanged export target. Compare raw CSV fields separately from rendered pages. If another dispatch layer appears necessary, list duplicated responsibilities and measure a second implementation before proposing a registry.

## Source anchors

- `MAD/Source/MADDocumentObjectDataReference.m` — `newDocumentObjectDataReference:`
- `MAD/Source/MADDocumentObjectDataReference.m` — `MADPrintPageElementTypeBarcode`
- `MAD/Source/MADPrintPageElement+Constructor.m` — `MADPrintPageElementBarcode`
- `MAD/Source/MADReportPageBuilder.m` — `drawingObject.renderError`
- `MAD/Source/MADReportPageBuilder.m` — `ElementBounds(localFrame, rect.origin)`
- `MAD/MADTests/MADReportExporterTests.m` — `testNodeScopedHTMLRendersTheNodeLayout`
