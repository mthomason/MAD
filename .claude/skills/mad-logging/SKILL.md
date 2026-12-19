---
name: mad-logging
description: "Use when changing observable operations, troubleshooting repeated work or adding Objective-C diagnostics, especially refresh, credentials, publication, rendering and export."
---

# Trace one user action through completion

Start at the operation owner. Identify the question support needs to answer. Reuse existing events and context. Add missing evidence within the assignment.

1. For a new or materially changed operation, cover start and one terminal outcome per attempt, including early refusal, cancellation and stale completion. Prefer an existing safe process-local sequence. Connect retries to the originating action when feasible. Never use a credential, token, path, address or object pointer as an identifier.
2. Record only needed transitions. Separate user action, attempt, source, successful publication and actual display. A failed refresh may leave an older result visible. Distinguish source rows, source count and result rows. A credential lookup is not proof that macOS presented a prompt.
3. At a failure boundary, use a stable phase and allowlisted reason or numeric code. Preserve underlying errors for authorized error handling. Avoid duplicate logs at every forwarding layer. Use existing aggregate counters and monotonic elapsed time when available.
4. Keep row, field, pixel, layout-placement, drawing and polling loops free of new logging. No extra database, filesystem or Keychain work to produce diagnostics. Never change synchronization, retention or control flow for logging.

## Choose the existing sink

In Objective-C targets already using MADFoundation, prefer the shared madlog.h macros. Check imports, target MADLOG_ACCESSOR and nearby practice. Apple defaults to GetFoundationLog when unspecified. Preserve native logging where appropriate. Do not add a dependency or rewrite unrelated log calls.

- MADLogDebug for routine lifecycle details. It compiles away outside DEBUG. Keep arguments side-effect-free. Direct os_log_debug has different portable behavior.
- MADLogInfo for sparse, intentionally release-visible milestones. MADLogError for actionable failures. Reserve MADLogFault for broken invariants. Routine cancellation is expected.
- Use a constant C format string and matching argument types. Example using an existing integer attempt number and a fixed phase.
  ```objc
  MADLogDebug("refresh attempt=%lu phase=started", (unsigned long)attempt);
  ```
- Portable MADLogFormat strips privacy modifiers. Assume every argument may be visible on stderr or in system logs. Omit passwords, usernames, raw errors, arbitrary descriptions, SQL, paths, endpoints, parameters, customer values and binary data. Never rely on a privacy modifier for redaction.

## Check the result

Exercise success and one relevant refusal or retry with synthetic data. Confirm event order, counts and absence of sensitive values. Check Debug and Release behavior where affected. Keep stdout, protocol frames, expected stderr and exit codes intact. If a command promises silence, use a compatible diagnostic path. Report an existing trace that suffices or a concrete constraint if adding no events.

## Source anchors

- `MADFoundation/Source/madlog.h` — `MADLOG_ACCESSOR`
- `MADFoundation/Source/madlog.h` — `MADLogDebug(fmt, ...)`
- `MADFoundation/Source/madlog.m` — `MADLogFormat(NSString *format)`
- `MADFoundation/Source/madlog.m` — `fprintf(stderr`
