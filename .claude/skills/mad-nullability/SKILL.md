---
name: mad-nullability
description: "Use for Objective-C pointer contracts, public headers, NSError propagation, nil handling and focused Xcode analyzer triage."
---

# Establish the contract before annotating

Read the relevant sections of docs/project/design/MAD_ERROR_AND_NULLABILITY.md and applicable AGENTS.md. Check the protocol, superclass, category declarations, implementation, callers and failure tests. Follow each reachable return, including initialization, cancellation, partial construction and asynchronous completion.

- Expected absence permits nil without an error. Explain its meaning at the declaration.
- Recoverable input, file, credential, driver or SQL failure uses the documented failure result and NSError when supplied. Preserve domain, named code, context and underlying cause. Test error:NULL. Decide success from the return contract. Never read a caller's error slot as input or throw NSError.
- Programmer misuse follows the documented public exception contract. Keep external input failures recoverable. Assertions alone cannot validate external data in Release.

## Change only the reviewed surface

1. Follow the public-header policy for NS_ASSUME_NONNULL regions. Audit each implied promise first, including initializers, properties, callbacks, optional delegates and error paths. If adoption needs unrelated API changes, flag the conflict before expanding scope.
2. Check each level of indirect pointers separately. A caller may omit the error slot and the object it points to can be nil. Where explicit spelling is appropriate use NSError * _Nullable * _Nullable. Preserve ARC ownership conventions. Check the block itself and its arguments independently.
3. Keep inherited contracts substitutable. Check Swift imports where exposed. Distinguish Objective-C nil, C NULL, SQL NULL, NSNull, empty values, missing fields and an actual read failure.
4. Fix the cause of an impossible nil. Never cast away a warning, suppress diagnostics, invent a successful default or insert checks throughout a hot loop. Preserve rollback and prior published data.

## Verify and triage

Use the affected build, analyzer and focused tests. Cover success, legitimate absence, failure with and without an error receiver, and relevant callback or rollback behavior. Verify portable builds when shared headers change.

For an inventory, separate compiler warnings from analyzer findings. Group by repository path, declaration or statement, diagnostic rule and cause. Preserve differing analyzer paths and target/configuration counts. Prioritize demonstrated lifetime bugs and invalid access. Distinguish third-party, generated and project code. Record material findings under mad-engineering-review. Inventory work grants no authority for bulk edits.

## Source anchors

- `docs/project/design/MAD_ERROR_AND_NULLABILITY.md` — `The three outcomes`
- `docs/project/design/MAD_ERROR_AND_NULLABILITY.md` — `error:NULL`
- `docs/project/design/MAD_ERROR_AND_NULLABILITY.md` — `NS_ASSUME_NONNULL_BEGIN`
- `docs/project/design/MAD_ERROR_AND_NULLABILITY.md` — `Resolving a nullability warning`
