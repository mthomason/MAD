---
name: mad-filesystem
description: "Use when adding, moving, reviewing or debugging MAD-owned filesystem locations, temporary or cache roots, staging siblings, archive/result/publication names, recovery or credential paths, file operation wrappers or Windows long-path handling."
---

# Filesystem ownership and path policy

Root `AGENTS.md` and `docs/project/design/MAD_STORAGE_LAYOUT.md` govern. This
guide is required for any change that chooses a root, names a MAD-owned file or
directory, stages/publishes/deletes an artifact, or converts paths at a native
Windows boundary. Reading a user-selected URL or a system-provided resource URL
is not choosing storage policy; inventing a root, prefix, suffix or sibling
name outside the policy module is.

## Ownership map

| Concern | Owner | Rules |
|---|---|---|
| Every MAD-owned root, purpose directory, temporary file, cache/session/snapshot/trust-bundle name, staging sibling, archive staging, publication/result/cache leaf name, recovery/credential leaf name, format member name, canonical identity path | `MADFoundation/Source/MADURLFactory.{h,m}` | Pure calculations with semantic purpose and caller-supplied identifier. Never creates, prepares, tightens or deletes. Returned paths are logical (no `\\?\` spelling). One API per purpose; no caller-side literal names or root joins. |
| Logical ↔ native Windows path conversion, wide-path SQLite/archive/export handles, Foundation path-operation wrappers, privacy-aware atomic writes, owned staging handles (`MADFileSystemOwnedFile`), identity-checked single-file cleanup, path sanitizing in errors, logical path equality | `MADFoundation/Source/MADFileSystemPath.{h,m}` | The only place that builds `\\?\` / `\\?\UNC\` spellings. Converts at native boundaries only; strips back to logical paths for URLs, messages, metadata, cache keys and receipts. Short absolute paths pass through unchanged. Device paths (`\\.\`, `\??\`) are untouched; already-extended paths are not double-prefixed. Private content uses `MADFileSystemWritePrivacyOwnerOnly`: 0600 from creation on POSIX (fchmod checked), private current-user DACL on Windows; ordinary output preserves an existing POSIX destination mode and otherwise honors umask. Staging cleanup goes through a retained handle/identity, never recursive removal. |
| Root selection overrides and platform discovery (`TEMP`, `TMP`, `TMPDIR`, `LOCALAPPDATA`, Known Folders, XDG, `MAD_RECOVERY_DIR`, `CREDENTIALS_DIRECTORY`) | `MADURLFactory` | Policy only. Test-only environment overrides are compiled under `MAD_TEST_HOOKS`; shipping builds ignore them. |
| Preparation, protection validation, private directories and files | `MADPrivateStorage`, `MADTemporaryWorkspace` | Fail closed. Owner-private creation, DACL/owner/no-follow validation, identity-checked cleanup. Operation owners never bypass preparation. |
| Exclusive no-replace sibling reservation and publication | `MADFileReservation` (in `MADURLFactory.m`) | Retained handle/descriptor; writes only the private staging object; atomic exclusive publication; cancellation removes only its own staging object. |
| Operation lifecycle: validation, exclusive staging creation with retry, retention of handles, overwrite semantics, publication rename, crash/stale cleanup discoverability, failure cleanup | The operation owner (`MADPublication`, `MADDocumentStore`, `MADDocumentRecoveryStore`, `MADCredentialIndexStore`, exporters, CLI commands, `serve`, native apps) | Policy computes the name; the owner creates it exclusively, preserves existing destinations unless the operation explicitly overwrites, removes only owned objects, and reports failures. |
| WPF app-owned storage (preview/export temp, preferences, recent files, WebView data) and owned staging | `Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs`, `MadStagingFile.cs` | The Objective-C policy is not callable from C#. Keep a single C# boundary aligned with the same purpose rules; staging siblings use a fixed compact app-owned name independent of the destination filename, exclusive `CreateNew` reservation and a retained handle for safe cleanup/publication; do not scatter `Path.GetTempPath()`/`Environment.GetFolderPath()` calls or append staging suffixes to user filenames. |

SQLite opens use `MADFileSystemSQLitePath`; libarchive, Win32 file APIs,
wide-character entry points and CLI-file helpers use the matching
`MADFileSystemPath` wrapper or `MADWinLongPathCopy`.

## Adding a new purpose

1. Add a purpose-specific method or enum case to `MADURLFactory`. Accept a
   semantic purpose plus a caller-supplied identifier/token; derive deterministic
   names that tests can reproduce with fixed identifiers. Return a logical URL.
   Do not expose a raw "make extended path" helper to callers.
2. Document the root, fixed leaf, privacy expectation, lifetime owner and
   cleanup in the header comment and in the purpose table in
   `docs/project/design/MAD_STORAGE_LAYOUT.md`.
3. Have the operation owner create it exclusively (retry with a fresh
   identifier on collision), validate parent ownership/privacy through the
   existing preparation path, publish atomically in the same directory when the
   operation is a publication, and remove only owned staging objects on failure.
4. Use `MADFileSystemPath` wrappers for the actual Foundation/Windows file
   operations; do not add a second wide-path converter or `\\?\` builder.
5. Add deterministic naming tests and a behavioral test (short control,
   near/over the Windows limit where applicable, failure cleanup and retry) to
   `MADFoundation/MADFoundationTests/MADURLFactoryTests.m` for Apple and the
   matching headless test files
   (`Linux/Tests/MADURLFactoryTests.m`, `Windows/Engine/Tests/MADURLFactoryTests.m`).
6. Run the checker and its tests; update the C# `MadStoragePaths` owner only
   when the new location is app-owned in the WPF app.

## Lifecycle and platform rules

- **Pure resolution.** Location methods never mutate the filesystem. Callers
  prepare (`MADPrivateStorage`), own (`MADTemporaryWorkspace`) and fail closed.
- **Same-directory staging.** Atomic replacement requires a sibling in the
  destination's directory. Use a compact hidden sibling name derived from the
  destination, purpose and collision token; never shorten or rename user files,
  redirect output elsewhere, or abandon atomicity for Windows path limits.
- **Never encode native extended syntax in user-facing state.** `\\?\` and
  `\\?\UNC\` are native spellings only. URLs, error messages, document
  metadata, cache keys, publication manifests and receipts keep logical paths.
  Error descriptions sanitize native paths through
  `MADFileSystemErrorSanitizingPath`.
- **Preserve canonical identity.** Use `MADFileSystemPathsEqual` and
  `MADURLFactory +canonicalIdentityPathForDocumentURL:` for case-insensitive
  identity instead of lowercasing or comparing extended/logical strings.
  Relative inputs still resolve against the current directory as the caller
  expects; drive, UNC and reparse rules stay with the existing platform
  boundary.
- **Unsupported or over-limit input fails safely.** An individual component
  over the native limit, an unencodable path or a conversion failure returns a
  clear error preserving the source and sentinel destinations; it must not
  truncate, approximate or leave owned staging debris. A refused write is not a
  successful long-path solution.
- **Privacy and ownership.** Keep existing ACL/owner checks, no-follow and
  reparse protections, POSIX modes, and reserved-handle publication. Cleanup
  verifies object identity before deleting. Do not scan, migrate or delete
  legacy `~/tmp` or foreign directories.
- **Windows conversion is at the native boundary.** Foundation GNUstep calls
  fail at `MAX_PATH` on normal paths (including `stringByStandardizingPath`
  mangling extended paths and atomic `NSData` writes), so use the wrappers,
  wide Win32 APIs, fd/wide SQLite paths and wide libarchive entry points. Do
  not call `stringByStandardizingPath` on a native extended spelling.

## Positive and negative examples

Good:

```objc
NSURL *staging = [MADURLFactory newStagingSiblingURLBesideURL:destinationURL
                                                      purpose:MADStagingSiblingPurposePDFExport
                                                   identifier:token];
if (!staging) return ...;
// operation owner creates the staging object exclusively (retry with a fresh
// token on collision), writes through the retained fd, then publishes
// atomically in the destination directory
```

```objc
NSData *data = MADFileSystemReadDataAtPath(path, &error);
BOOL ok = MADFileSystemWriteDataAtomicallyToPath(path, data, &error); // ordinary output
BOOL privateOK = MADFileSystemWriteDataAtomicallyToPathWithPrivacy(mapPath, data,
                                                            MADFileSystemWritePrivacyOwnerOnly, &error);
MADFileSystemOwnedFile *staged = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:tmp
                                                                                privacy:MADFileSystemWritePrivacyOrdinary
                                                                                  error:&error];
// publish with -publishExclusivelyToPath: or -publishReplacingPath:; cancel with -removeOwnedFileWithError:
```

```csharp
string preview = MadStoragePaths.NewPreviewFilePath(documentId);
```

Bad — do not merge or copy these:

```objc
NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"my-scratch"]; // unauthorized root and name
NSString *stage = [dest.stringByDeletingLastPathComponent
    stringByAppendingPathComponent:[NSString stringWithFormat:@".stage-%@", uuid]];   // owned naming outside policy
NSString *wide = [@"\\\\?\\" stringByAppendingString:path];                             // second converter
NSString *cacheKey = [wide stringByStandardizingPath];                                  // mangled, native spelling leaks
```

- Legitimate: consuming a user-selected or panel-provided URL, system-provided
  resource URLs, serialized archive member contracts, protocol tokens such as
  `mad-pin`/`mad-stage`/`mad-generation`, and third-party library callbacks.
- Misplaced path generation is a defect: when you find new root selection or
  MAD-owned naming outside the policy module, fix it within scope, or record
  the remaining violation in `docs/project/registers/BUGS.md` with the owning
  component and reason (follow `mad-engineering-review`). Do not add blanket
  exemptions or line baselines to make the checker pass.

## Commands

```sh
python3 -I scripts/dev/check_filesystem_policy.py          # source policy scan
python3 -I scripts/dev/check_filesystem_policy_test.py     # checker positive/negative fixtures
```

Also run `mad-verify` Tier 0 and the touched suite (`MADURLFactoryTests`,
`MADPublicationIntegrityTests`, `MADDocumentRecoveryStore` tests, CLI process
tests) according to the change. The checker fails if any monitored first-party shipping source tree is
missing or renamed, and rejects an unmonitored code suffix (for example a new
Swift/JS/Python file placed in a monitored tree) rather than silently skipping
it. It scans Objective-C/C/C++ (`m`, `mm`, `c`, `h`, `cpp`, `hpp`) and C# in
the shipping trees, including application-owned names such as
`preferences.json`, `recent.json`, `preview-temp.html` and `preview-*.html`,
plus roots, protocol tokens and duplicate wide-path conversion. Exemptions are
rule-specific: the policy modules and `MADWindowsSecurity` may use root
selection; naming is exempt only in the policy modules and the designated C#
`MadStoragePaths.cs` boundary. It strips comments and skips test/build/vendor
trees. It remains lexical: indirect naming through variables, dynamic assembly,
user-supplied filenames and every string-building form are outside detection,
and passing a user-selected URL to a file API is legitimate. It cannot prove
runtime ownership, lifecycle or concurrency behavior; behavioral tests remain
authoritative.

## Evidence anchors

- `MADFoundation/Source/MADURLFactory.h` — `newStagingSiblingURLBesideURL:`
- `MADFoundation/Source/MADURLFactory.m` — `exportStagingFileNameWithIdentifier:`
- `MADFoundation/Source/MADFileSystemPath.h` — `MADFileSystemNativePath`
- `MAD/Source/MADPublication.h` — `MADPublicationReserveExportStagingFileInDirectory`
- `Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs` — `class MadStoragePaths`
- `Windows/App/Mad.Designer.Windows/Infrastructure/MadStagingFile.cs` — `class MadStagingFile`
- `scripts/dev/check_filesystem_policy.py` — `Filesystem policy clean: no unauthorized root selection,`
- `docs/project/design/MAD_STORAGE_LAYOUT.md` — `## One authoritative location policy`
