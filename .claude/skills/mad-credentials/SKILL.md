---
name: mad-credentials
description: "Use for MAD credential templates, missing or wrong source bindings, endpoint and trust mismatches, provider isolation or delayed credential completions."
---

# Trace one authorized source from discovery through refresh

Read the repository credentials policy. Use disposable identities and approved synthetic fixtures. Do not inspect personal stores or expose credentials in commands, documents, test failures or artifacts.

## Identify the failing operation

1. Record the client, standalone versus saved document, query or graph node, logical alias, credential mechanism and operation lifetime. Use redacted labels. Distinguish template construction, lookup, authentication, trust, query failure and publication. Never interpret a successful connection as proof of the intended principal.
2. Compare the requested source with the actual catalog and effective endpoint. Check driver, host, port, database, file resolution, identity, transport, trust and overrides. Preserve caller-specific authorization. Do not assume two same-named aliases share credentials.
3. For standalone success followed by saved refresh failure, generate a fresh disposable template for the actual saved document and compare the public target identifiers with refresh. Trace logical names through document context and any query-ID mapping. Recheck after Save As or relocation. Fail closed on stale or ambiguous identities. Keep passwords external.
4. Distinguish session-only results from durable publication. Exercise a trusted configuration when available. Explicit lab overrides must stay within their contract. Do not weaken a trust policy to make a fixture publish.

## Prove isolation

Use mad-test-lab for fixture ownership and restoration. Compare correct, missing, swapped and delayed credentials across two operations. Verify actual endpoint and principal, typed row digest, active document, node and generation. Refusal must preserve the previous reviewed result and destination. After cancellation verify there is no late substitution and the next operation succeeds.

For scenario K inspect the current gate configuration and counterexample trace first. Compare entry, cancellation, B completion, release reason, watchdog and exit events with unique operation identities and monotonic timings. A supplied-credential test gate does not establish an OS credential prompt. Exercise failure controls, isolated runs and controlled load separately. Report uncertainty if the original symptom cannot be reproduced.

## Source anchors

- `CLI/Source/Commands/MADCLIReportCommands.m` — `MADCLIResolveDocumentCredentials`
- `CLI/Source/Commands/MADCLIReportCommands.m` — `MADCLIApplyDocumentTransportOverrides`
- `MAD/Source/MADQL/MADQLDocumentRefresh.m` — `credentialForSource:`
- `CLI/Tests/run-cli-tests.sh` — `credentials template`
- `TestDatabase/payroll/lib/payroll_harness.py` — `K.bNewCompletedWhileALate`
- `TestDatabase/payroll/Tools/MADPayrollLabHarness.m` — `PSWaitAtGate`
