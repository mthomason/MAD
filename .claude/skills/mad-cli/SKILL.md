---
name: mad-cli
description: "Use for MAD command dispatch, JSON contracts, help, stdout, serve methods, client parity or CLI error handling."
---

# Trace one command through its actual surface

1. For one-shot calls, start at MADCLIMain and its registry setup. Inspect the matching registration, aliases, flags, validation and handler. Trace standalone run/check/plan in MADCLIQueryCommands, reports in MADCLIReportCommands and document edits in MADCLIAuthoringCommands. Compare discovery, localized help and command contract against the registration.
2. For serve, locate the method constant, dispatch, parameter checks and implementation in MADCLIServe.m. Follow the document handle and selected node into the engine. Inspect actual capabilities and version from the executable being tested. A CLI feature does not automatically become a serve method. In particular, refreshing a stored MADQL document and executing standalone text are distinct operations.
3. For mismatched results compare source bindings, typed runtime parameters, public output order, generation and paper identity before editing serialization. Follow mad-cache for retained results, mad-types for conversion and mad-madql for compiler behavior.
4. Validate before side effects. Preserve stable error codes, exit status, scoped context and redaction through nested errors. Keep stdout machine-readable for the requested format. Keep diagnostics on the contract's diagnostic channel. Preserve request IDs and response framing under serve. For writes test partial failures and a preexisting sentinel destination.

## Prove a contract change

- Capture argv or the redacted request, executable identity, status, output structure and side effects. Exercise one success, one malformed request and one real engine failure. Check omitted, null, wrong-type, empty and unknown values where relevant.
- Use `bash CLI/Tests/run-cli-tests.sh /absolute/path/to/mad` for the one-shot surface. For session changes inspect CLI/serve-protocol.py and its current launcher. Check a subsequent valid request in the same session. Exercise affected Windows client call sites using the matching source-built engine.
- Update applicable help, contract fixtures and translated references. Retain the public distinction between output fields and visual element order. Never test against a different binary by accident.

## Evidence anchors

- `CLI/Source/Core/MADCLIParser.m` — `MADCLIRegisterDiscoveryCommands`
- `CLI/Source/Core/MADCLIKit.m` — `@implementation MADCLICommandRegistry`
- `CLI/Source/Commands/MADCLIQueryCommands.m` — `MADCLIRunCommand`
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` — `MADCLIRegisterAuthoringCommand`
- `CLI/Source/MADCLIServe.m` — `MADCLIServeRefreshMADQLDocument`
- `CLI/Tests/run-cli-tests.sh` — `contract-run-name`
- `CLI/serve-protocol.py` — `client.request("node-result"`
