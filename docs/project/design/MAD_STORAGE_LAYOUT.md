# Storage locations, working copies and privacy

Working record of the foundation/storage modernization decisions implemented in
the `feat/fnd-a-compat-cleanup` and `feat/fnd-b-storage-privacy` changes. It
does not close `DESIGN-017`'s execution-context, sharing or broader result-key
decisions.

## One authoritative location policy

`MADURLFactory` is the single pure location resolver for MAD-managed roots. Every
method calculates a URL and never creates, tightens, prepares or deletes a file
or directory; callers prepare/validate through `MADPrivateStorage` or own the
directory through `MADTemporaryWorkspace`, and fail closed when preparation
fails.

| Purpose | Apple | Linux | Windows |
|---|---|---|---|
| Temporary root | `NSTemporaryDirectory()` | absolute existing `TMPDIR`, else GNUstep `NSTemporaryDirectory()`, else `/tmp` | `GetTempPath2W` (via `GetProcAddress`, fallback `GetTempPathW`), then absolute `TEMP`/`TMP` |
| Derived cache root | per-user `NSCachesDirectory` (app-group `Cache` only for group callers) | absolute `XDG_CACHE_HOME/mad`, else `~/.cache/mad` | `LocalAppData` + `MAD\Cache` (absolute `LOCALAPPDATA` redirect when set, else Known Folder `LocalAppData`; privacy validation applies) |
| Recovery root (unchanged discovery) | Application Support/MAD Designer/Recovery | absolute `XDG_STATE_HOME/mad/recovery`, else `~/.local/state/mad/recovery` | Known Folder `LocalAppData`/MAD Designer/Recovery; a legacy `%LOCALAPPDATA%` session tree is still discovered when it is the only one present |
| Credentials | unchanged platform locations | unchanged `XDG_CONFIG_HOME`/`~/.config/mad` | unchanged |

The previous GNUstep `Library/Caches` result caches and legacy `~/tmp/<hash>.mada`
working copies are abandoned and left untouched: no migration, adoption,
cleanup or bulk deletion is performed. A clean cache miss is first-use behavior
with explicit Refresh; successful zero-row results persist normally.

Tests isolate home/temp/cache roots through the standard platform
environment (`HOME`/`TMPDIR`/`XDG_CACHE_HOME` on Linux, `TMP`/`TEMP`/
`LOCALAPPDATA` on Windows; Windows fixture runs also redirect `USERPROFILE`,
`APPDATA`, `HOMEDRIVE`/`HOMEPATH` and `MAD_RECOVERY_DIR` and are verified by a
non-MAD GNUstep and Known-Folder probe before any MAD executable is invoked).
On Linux, CTest creates a distinct owner-private (`0700`) `TMP`/`TEMP` root
for each registered test at configure time; GNUstep's `NSTemporaryDirectory()`
reads a startup snapshot of the environment and uses that private base
directly, so parallel test starts cannot race creating
`/tmp/GNUstepSecure<uid>`. Test executables launched directly without those
variables prepare the effective GNUstep base's `GNUstepSecure<uid>` directory
atomically with `mkdir(0700)` before tests run (verifying or tightening an
existing directory of the same user), so GNUstep's check-then-create path finds
an existing private directory instead of losing a concurrent creation race.
`MADWinCopyLocalAppDataPath` loads `shell32`/`ole32` explicitly so the Known
Folder API is available in console processes. An explicit test-hooks build (`MAD_TEST_HOOKS=1`)
additionally accepts absolute `MAD_TEST_TEMP_ROOT` and `MAD_TEST_CACHE_ROOT`
overrides; default and shipping builds compile them out and ignore those
variables (verified by `MADURLFactoryTests`). The temporary-root
predicate is `MADURLFactory -isPathUnderTemporaryRoot:` (exposed to cache
consumers as `MADPrivateStorage +isCallerTemporaryPath:`); `~/tmp` is no longer
a temporary root. `MADPrivateStorage` derives its supported roots from the same
resolver (temporary root and cache root; app-group `Cache` remains structurally
recognized on Apple).

Shared temporary consumers resolve the temporary root through `MADURLFactory`
rather than GNUstep's `NSTemporaryDirectory()`: `MADQLExecutor` workspaces,
`MADQLDocumentAuthoring` apply copies, `MADVerifiedResult` snapshots,
`MADPublicationDirectoryIsUnpublished` session checks, `MADReportExportWriter`
and `MADReportExporterHTMLFlow` spools, `MADDatabaseConnection` verified-CA
staging, and the CLI session cache, preview, demo, serve-capture and
layout-verify paths. GNUstep reads `TEMP`/`TMP` (ignoring `TMPDIR`) and appends
`GNUstepSecure<uid>` for a non-private base, so an isolated `TMPDIR`-only
environment produced a path `MADPrivateStorage` refused (`BUG-115`); resolving
every consumer through the one policy keeps validation and creation in step.
The Foundation-only `MADCLIRowOutput` unlinked stdout spool resolves its
location through an injected `MADCLIStdoutSpoolURLProvider` (the CLI main passes
a URL from `MADURLFactory +newURLForTemporaryFileWithPurpose:...`, and the
standalone output-writer test injects its own root), preserving compilation
without MADFoundation. The Apple-only PDF preview uses
`MADURLFactory +newURLForPDFPreviewFile`. No shipping path calls
`NSTemporaryDirectory()` directly.

## Policy modules, artifact names and enforcement

The location policy is one small set of Foundation modules rather than a
scattered convention:

| Module | Responsibility |
|---|---|
| `MADFoundation/Source/MADURLFactory.{h,m}` | Pure location arithmetic and naming for every MAD-owned root, temporary item, session/snapshot/trust-bundle directory, staging sibling, archive/publication/result/cache leaf, recovery and credential leaf, format member name, and canonical identity path. Purpose-specific APIs take semantic inputs and caller identifiers; nothing here creates, tightens or deletes. |
| `MADFoundation/Source/MADFileSystemPath.{h,m}` | The only logical/native Windows boundary: extended-length conversion (`\\?\`, `\\?\UNC\`), logical conversion for URLs/messages/cache keys/receipts, path equality and error sanitizing, SQLite UTF-8 spelling, wide-string helpers for Win32/libarchive/CRT, long-path-safe Foundation wrappers, privacy-aware atomic writes (`MADFileSystemWriteDataAtomicallyToPathWithPrivacy`), owned staging objects (`MADFileSystemOwnedFile` with retained handle/descriptor) and identity-checked single-file cleanup. POSIX conversions are identity. |
| `MADPrivateStorage`, `MADTemporaryWorkspace` | Preparation, owner-private creation, DACL/owner/no-follow validation, retained directory identity and owned cleanup. They derive roots and names from the policy and fail closed. |
| `MADFileReservation` (`MADURLFactory.m`) | Exclusive private sibling staging (`.mad-file-stage-<uuid>.tmp`) with retained handle/descriptor, content writes only through the retained handle, exclusive no-replace publication and owned cancellation cleanup. |
| Operation owners | Validate before effects, create staging siblings exclusively (retrying collisions with a fresh token), preserve existing destinations unless the operation explicitly overwrites, publish atomically in the same directory, remove only owned staging objects on failure, and retry safely. |
| `Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs` | The one C# boundary for WPF app-owned storage and naming (preview/export staging, preferences, recent files, WebView profile data, Win32 extended spelling); Objective-C policy cannot be called directly from C#, so the C# side mirrors the purpose rules in a single file. `MadStagingFile.cs` owns the retained Windows handle used for exclusive staging, handle-based publication and identity-checked cleanup; staging siblings use `.mad-wpf-<pid>-<guid>.part`, independent of the user filename. |

Purpose-specific naming implemented by the policy (all pure, logical paths):

- Temporary workspace directories `mad-<purpose>-<id>`, temporary files
  `mad-<purpose>-<id>[.<ext>]`, session caches `mad-session-<id>`, verified
  result snapshots `mad-verified-<id>`, verified trust bundles
  `mad-verified-ca-<id>/ca.pem`, the shared preview `<temp>/preview.pdf`, and
  temporary SQLite workspaces holding `rows.sqlite3`.
- Sibling staging names derived from the destination and a collision token:
  `.mad-build-<id>.mad`, `.mad-apply-<id>.mad`, `.mad-create-<id>.mad`,
  `.mad-layout-<id>.mad`, `.mad-sources-<id>.mad`, `.mad-compose-<id>.mad`,
  `.mad-run-<id>.part`, `.mad-export-probe-<id>`, `.mad-pdf-<id>.part` and
  `.mad-write-<id>.tmp` for atomic writes (independent of the
  user filename so a valid long destination leaf still fits). The WPF app's
  staging sibling is `.mad-wpf-<pid>-<guid>.part` in the destination directory.
  Archive extraction, body,
  output and backup staging are `.mex-<id>`, `.madb-<id>`, `.mads-<id>` and
  `.mbk-<id>`; archive requirements remain `requirements.plist`.
- Export staging is `.mad-export-<pid>-<token8>-<id16>.part` (about 50
  characters instead of the historical UUID-bearing name). The parser accepts
  the historical `.mad-export-<uuid>-<pid>-<token16>.part` form for stale
  cleanup and rejects unrelated `.mad-export-*.part` sentinels. The staging
  sibling is reserved exclusively with retry; HTML/CSV/JSON/PDF staging and
  the CLI output spool all use policy names, and the PDF/HTML writers create
  their private staging objects exclusively rather than truncating a
  predictable name.
- Private-storage staging is `.mad-private-<id>.tmp`; publication manifests,
  locks, leases, pins and stable staging use the policy constants; result rows,
  column maps, telemetry and SQLite sidecars are named
  `<generation>.maddb`, `<generation>.mdcache`, `<generation>.telemetry.json`
  and `<generation>.maddb-{journal,wal,shm}`; composer scratch rows are
  `<id>-composer.maddb`. Layout caches remain
  `<layoutId><side><size>[_<generation>]` with the existing `.madac` and
  `_v2_<digest>.madac` versioned names.
- Recovery session leaves (`session.json`, `owner.json`, `.owner.lock`,
  `.discard`, `checkpoint-<n>.mad`, `.revision`, `.checkpoint-<id>.mad`) and
  credential index leaves (`credentials-v2/index.json`, staging and lock
  siblings, `mad-<sanitized>-v1` secret files) are policy methods. Serialized
  format member names (`WorkingCopy`, `Document.mada`, `Contents`,
  `StoreContent`, `store.sqlite`, `meta.plist`, `AdditionalContent`) stay
  unchanged byte-for-byte.

### Windows long paths

The Windows boundary keeps ordinary short absolute paths unchanged (so existing
relative resolution, drive/UNC semantics and error text are preserved) and
converts a logical path to the native extended-length spelling once its
resolved length reaches 248 UTF-16 units: `\\?\C:\...` for drive paths and
`\\?\UNC\server\share\...` for UNC paths. Device paths (`\\.\`,
`\??\`) and already-extended paths are never rewritten or double-prefixed;
`MADFileSystemLogicalPath` maps native results back, including the UNC form, so
URLs, error messages, metadata, cache keys and receipts never persist extended
syntax. Conversions happen only at native boundaries: Foundation file
operations through the wrappers (GNUstep's atomic `NSData` writer and
`stringByStandardizingPath` do not work on extended spellings), SQLite through
`MADFileSystemSQLitePath`, libarchive through wide file descriptors, Win32
entry points through `MADWinLongPathCopy`/`MADWinLongPathCopyUTF8`, and CLI
exclusive staging through the long-path-safe helpers. Error descriptions are
sanitized back to the logical path. The policy never relies on the
`LongPathsEnabled` registry setting, Group Policy, an application manifest or
elevation; existing user profiles and permissions are never changed.

Staging retains same-directory atomicity with compact collision-resistant
names and exclusive creation/retry; user filenames are never shortened and
output is never redirected. A single component that exceeds the native limit,
an unencodable path or a conversion failure is refused with an actionable error
that preserves the source and any destination sentinel byte-for-byte and leaves
no owned staging object behind; cleanup remains discoverable by the operation
owner. The long-path matrix, exact UTF-16 length measurements and platform
outcomes are retained with the FS01 evidence and the `BUG-114` register entry.

### Enforcing the policy

`scripts/dev/check_filesystem_policy.py` scans the shipping source trees
(Objective-C/C/C++ `.m/.mm/.c/.h/.cpp/.hpp` and C# app) for unauthorized root
selection, MAD-owned naming outside the policy modules, and duplicate native
path conversion; `scripts/dev/check_filesystem_policy_test.py` exercises its
positive, negative and bypass fixtures. It fails when a monitored first-party
source tree is missing or renamed and rejects an unmonitored code language
suffix placed in a monitored tree instead of silently skipping it. Owned
application names include `preferences.json`, `recent.json`, `preview-temp.html`
and `preview-*.html`. Exemptions are rule-specific: policy modules and
`MADWindowsSecurity` may use root selection; naming is exempt only in the
policy modules and the designated C# `MadStoragePaths.cs` boundary. Both run in
the `mad-verify` Tier 0 static-check list and are referenced by the
`mad-filesystem` skill. The checker strips comments, allows documented protocol
literals and legacy format names in the policy module, and skips tests, build
scripts and vendor code. It is a static detector: it cannot prove runtime
ownership, lifecycle, privacy or concurrency correctness, and it does not
inspect every filesystem API form; behavioral tests remain authoritative. A
misplaced path generation found in review is a bug to fix or record in the
registers with an owning component, not something to exempt.

## Owned working copies and extraction privacy

`MADTemporaryWorkspace` creates one unique owner-private directory
(`mad-<purpose>-<UUID>`) under the temporary root: POSIX `mkdir` 0700 plus
verification, Windows `CreateDirectoryW` with a protected current-user DACL
(current user, SYSTEM, Administrators) with inheritable entries. It records the
filesystem identity (device/inode or volume serial/file index) of the directory
it created. `-relinquishWithError:` removes only that exact object (full DACL
and identity revalidation; POSIX recursive removal through directory
descriptors with `unlinkat`); a substituted or replacement directory is refused
and left intact. `-clearContentsWithError:` resets the contents while keeping
the private root and identity. Abandoned workspaces are never swept at launch.

Working copies use a stable workspace container with the guts directory as a
child, so archive extraction replacement never replaces the workspace identity:

- `MADDocumentStore +storeForDocumentURL:` owns a `document` workspace and
  places guts in `WorkingCopy/`; explicit `gutsURL:` stores (headless) are owned
  by their caller. Deallocation closes the store before relinquishing the
  workspace.
- `MADHeadlessDocument` owns a `headless` workspace; `dealloc` closes the store
  and relinquishes its workspace. Every create path allocates the workspace in
  `init` and releases it automatically on failure.
- `MADCLIContainer` owns a `cli` workspace with guts in `Contents/`. Failed
  `mad serve` create no longer reconstructs a default-factory store; the
  document releases its own workspace and any legacy default location is never
  touched.
- `MADReportFormatter` scratch and `MADDocumentExecution`'s fallback cache use
  owned workspaces. With an operation override the scratch layout cache
  filename omits the publication UUID (`<layoutId>ih|lh{size}_v2_<digest>.madac`;
  shared document-cache layout keys retain it): the fresh per-operation
  workspace already separates publications, and the shorter name keeps the
  versioned scratch path below Windows `MAX_PATH` for default Python 3.13
  temporary workspaces. This correction does not change packaging layout or
  manifests; broader Windows customer document/export paths near or beyond
  `MAX_PATH` remain limited and are recorded separately as `BUG-114`; the policy module and Windows boundary described below replace the
  earlier MAX_PATH-limited staging and path handling.

A document's portable-store notification handlers observe only its already-open
store context and never lazy-open the store; `-readFromURL:error:` also closes
any pre-existing context and cached model before extracting the archive, so a
pending notification from another context cannot create an empty working-copy
stub ahead of the extracted definition (`BUG-116`).

Archive extraction ignores archive member modes for protection: extraction
roots, created directories and staging directories are `0700`, extracted files
are created and kept `0600` (Windows children inherit the private workspace
DACL), and only modification dates are restored from the archive. The legacy
NSFileWrapper fallback follows the same rules. Document stores prepare their
guts/StoreContent directories and `store.sqlite` through `MADPrivateStorage`
(owner-private, SQLite sidecars inherit the database file mode).

## Thumbnails, suggestions and reservations

- Thumbnails are keyed by a SHA-256 hex digest of the document's standardized
  full path bytes (`mad-thumb-<key>/<name>@2x.png`), never by basename alone;
  case is preserved and no path is globally lowercased. Same-named documents in
  different folders, copies, renames and Save As get distinct locations; a
  stale asynchronous write is discarded when the document URL, thumbnail URL or
  `MADocument -thumbnailRevision` changed. The writer prepares the managed leaf
  privately and skips writing on failure; readers validate the private managed
  directory/file and fall back to the placeholder, so thumbnail failure never
  blocks opening a document. Files are created `0600` on POSIX.
- Filename suggestions are advisory and create nothing:
  `MADURLFactory +newURLWithUniqueFilenameForURL:` and
  `MADOperationUniqueUrlForFilename` use the visible `name`, `name 1`, ...
  numbering, and a concurrent creator may claim the suggested path before the
  creator runs.
- Atomic writes have an explicit privacy contract and ownership-safe cleanup.
  `MADFileSystemWriteDataAtomicallyToPathWithPrivacy(..., OwnerOnly, ...)`
  creates its sibling staging file owner-only before any bytes are written
  (POSIX `0600` at creation and an `fchmod(0600)` check; Windows
  `CreateFileW` with the current-user protected private DACL), retains the
  handle/descriptor through replacement, and removes only its own staging file
  on failure by handle identity. Credential service maps and archive private
  content use the owner-only policy; ordinary user-selected outputs honor the
  process umask for new files and preserve an existing regular file's ordinary
  POSIX access permissions through 0777 before content is written, while
  deliberately not carrying or restoring set-user-ID, set-group-ID or sticky
  bits onto newly generated content; a filesystem that will not retain the
  requested access mode fails the write cleanly. `MADFileSystemOwnedFile` is the shared owned-staging object
  for CLI/export/`serve`/Mac/WPF staging: exclusive creation, retained
  handle/descriptor, no-replace exclusive publication (with identity-checked
  hard-link/unlink rollback where the platform rename is unavailable) and
  cleanup that preserves any intervening replacement at the pathname. Export
  writers capture the staging identity from their exclusive descriptor and
  clean up through `MADFileSystemRemoveSingleFileIfIdentityMatches` rather
  than recursive path deletion.
- Atomic destination acquisitions are owned staging reservations:
  - `MADFileReservation` is the writable reservation behind content creation.
    It creates a private hidden sibling `.mad-file-stage-<UUID>.tmp` in the
    destination's directory (POSIX `open(O_CREAT|O_EXCL|O_CLOEXEC, 0600)` with
    `fchmod(0600)`; Windows `CreateFileW(CREATE_NEW)` with share mode 0 and the
    private security descriptor), retains the exclusive handle/descriptor, and
    never opens a writable destination pathname. `writeData:error:` truncates
    and writes only through that retained handle. On POSIX, publication and
    cancellation verify the staging pathname's device/inode against the
    retained descriptor; cancellation cleanup unlinks only that owned staging
    object. Windows cancellation marks deletion on its own handle
    (`FileDispositionInfo`). Publication is an atomic exclusive no-replace move:
    `renamex_np(RENAME_EXCL)` on Apple, `renameat2(RENAME_NOREPLACE)` on Linux
    with an identity-checked hard-link/unlink fallback where unavailable, and
    `SetFileInformationByHandle(FileRenameInfo, ReplaceIfExists=FALSE)` on
    Windows. An exact reservation that loses the name fails with
    `MADURLFactoryErrorAlreadyExists`; a unique reservation retries the next
    `name N` candidate and can skip an excluded source pathname. Writes,
    truncation, publication failures and cancellation therefore never modify or
    delete an intervening destination replacement, and no abandoned staging
    object or empty placeholder is left by failure. The Finder hidden-extension
    attribute is applied to the owned staging object before publication
    (`setFileExtensionHiddenWithError:`), not to a destination pathname after
    publication.
  - `+reserveFileURLForDesiredURL:error:` and
    `+reserveUniqueFileURLForDesiredURL:error:` remain empty-file creation
    helpers built on the same private staging and exclusive publication; they
    publish an empty file atomically and are not writable reservation leases.
  - `MADFileUtilities +createFileAtURL:completion:` uses an exact
    `MADFileReservation` in its file coordinator accessor, writes the initial
    archive through the retained staging handle, applies hidden-extension
    metadata before publication and publishes exclusively. An existing
    destination is refused and preserved. `MADOperationInstallSampleDocument`
    and `MADOperationInstallSampleDatabase` use exact reservations: an existing
    destination is treated as already installed and left byte-for-byte
    unchanged; a fresh staging file is filled and published exclusively.
  - Explorer paste reads the pasted bytes before reserving, stages them in a
    unique `MADFileReservation` excluding the pasted source pathname, and
    publishes under the next free sibling without replacing an existing or
    intervening destination. `MADFileUtilities +duplicateFileAtURL:completion:`
    and `MADFileReservation +reservationForDuplicateOfURL:error:` open the
    regular source first (POSIX `O_RDONLY|O_NONBLOCK|O_CLOEXEC` plus
    regular-file `fstat`; Windows attribute/directory check, `CreateFileW`
    read handle and `GetFileInformationByHandle` regular check), then create a
    unique staging reservation excluding the source pathname and copy from the
    retained source handle. A missing, non-regular or renamed-away source
    fails before any destination or staging file is created; the removed source
    pathname is never recreated, and source/destination filesystem identities
    are verified distinct. An existing empty source duplicates as an empty file
    with a distinct pathname and identity. On Apple, security-scoped access to
    the source wraps the duplicate call.
  - Rename/move uses an exclusive no-replace move inside the file coordinator
    (`renamex_np(RENAME_EXCL)` on Apple, `renameat2(RENAME_NOREPLACE)` with a
    hard-link/unlink fallback on Linux, `MoveFileExW` without the replace flag
    on Windows). On the Linux fallback, cleanup after a failed `unlink(source)`
    removes the linked destination only when its device/inode still matches
    the source, so it cannot delete an intervening replacement. The coordinator
    destination option is not "replace"; if a filename suggestion is claimed
    concurrently the next available name is retried.
  - The Designer create-document operation saves a brand-new document through
    `MADocument -saveNewDocumentExclusivelyToURL:completionHandler:`, which
    writes the new archive to a unique temporary sibling and publishes it with
    `renamex_np(RENAME_EXCL)`; an existing destination file is preserved and the
    save reports failure, while a fresh unique-name retry succeeds. The general
    `-saveToURL:forSaveOperation:completionHandler:` path keeps UIKit's
    explicitly authorized Save As/overwrite behavior (including a deliberate
    Save As back to an existing original URL); it is not treated as exclusive
    creation. The legacy unused cloud migration helper remains a suggestion +
    `setUbiquitous:` path.
- Tests exercise the actual application flows and ownership guarantees, not
  only reservation helpers: exact/unique creation collisions, missing source,
  source renamed before duplication, existing empty source identity separation,
  directory-source refusal, concurrent creation/duplicate/rename requests with
  matching bytes, sibling sentinel preservation, intervening destination
  replacement before staging write and before publication/cancellation cleanup,
  failure cleanup and successful retry, and absence of staging leftovers
  (`MADFileUtilitiesTests` on Linux/Windows/Apple, `MADLocalFileCoordinatorTests`,
  `MADOperationCreateDocumentCreateDocumentTests`, `MADDocumentTests` Save As
  overwrite preservation, `MADDesignerUnitTests` paste/sample-install checks,
  plus the platform `MADURLFactoryTests` exact/unique reservation cases).

## Recovery hardening without stranding sessions

`MADDocumentRecoveryStore` creates missing recovery directories privately,
tightens the recovery root itself (and existing recognized direct session
directories) to `0700` on POSIX without moving or deleting checkpoints, and on
Windows validates ownership under the existing acceptable-owner policy (the
current user, the user's default owner, or Administrators for an
administrator-member token) and that the DACL grants only trusted principals
(current user, SYSTEM, Administrators), OWNER RIGHTS only for a verified
current-user owner, or the inherit-only CREATOR OWNER placeholder. Note the
explicit OWNER RIGHTS exception is current-user-only; explicit SYSTEM and
Administrators ACEs remain governed by the existing trust rules.

The managed boundary is deliberately narrow: dedicated `MAD_RECOVERY_DIR` and
default recovery roots are the root boundary, and only direct child directories
that have a valid UUID name and recognizable recovery artifacts (`session.json`,
`owner.json`, `.owner.lock`, `.discard`, `checkpoint-*.mad`/`.revision`) are
recognized as prior MAD sessions and hardened individually. Unrelated sibling or
nested directories (including unrelated UUID-named directories) are never
recursively hardened or chmod'ed. Symlinks and Windows reparse points are never
followed for a root or recognized session; they fail closed and the link target
is untouched. Missing-chain creation uses `0700` from creation (POSIX
descriptor-verified via `mkdir` + `open(O_NOFOLLOW)`/`fstat`/`fchmod`, and
Windows private `CreateDirectoryW` with handle validation); an `EEXIST`
concurrent component is validated as a real owned directory but is not
chmod'ed/retightened on that pathname. POSIX existing-root/session tightening
uses `open(O_DIRECTORY|O_NOFOLLOW)` and `fchmod` on the verified descriptor;
Windows validation and private-DACL hardening use `GetSecurityInfo`/
`SetSecurityInfo` on the same no-reparse directory handle. Every session
directory operation revalidates the root first so a root replaced by a link,
reparse point or foreign directory fails with an error instead of redirecting
session writes. Existing session files remain readable and unchanged; failure
leaves existing directories and unrelated trees unchanged rather than removing
sessions.

## Windows DACL inspection and BUG-107

`MADWinVisitDacl` / `MADWinIdentity` (`MADWindowsSecurity.m`) share Windows
identity and ACE-walking mechanics between result storage and the credential
stores. Each caller states its own policy:

- **Result storage:** a protected owner-acceptable DACL whose allow ACEs name
  only the current user, SYSTEM or Administrators is private. The `OWNER
  RIGHTS` SID (`S-1-3-4`) exception is deliberately narrower than the
  acceptable-owner policy: it is accepted only as an allow ACE when the same
  object's verified owner is the **current user** (`MADWinOwnerIsCurrentUser`),
  never an Administrators-owned object merely because the token is an
  administrator member, never a foreign or non-current default owner, and never
  allow-listed unconditionally or equated with the caller. The existing
  `MADWinOwnerIsAcceptable` policy and explicit SYSTEM/Administrators principal
  trust rules are preserved separately; credential storage keeps its stricter
  policy. Other grants still require repair/refusal; directories still require
  a protected DACL; deny ACEs remain denied; unknown ACE types and null DACLs
  fail closed.
- **Credential stores:** policy is deliberately unchanged and stricter --
  ownership must be the effective user, a null DACL is refused, and `OWNER
  RIGHTS` is never trusted (a read grant through it is refused like any other
  untrusted principal). Non-read grants and deny entries keep their existing
  treatment.

## Deliberately out of scope

Broader `DESIGN-017` result-identity changes (replacing the canonical-path hash
namespace with a collision-resistant digest, execution-context binding,
sharing/import), iCloud/ubiquity cleanup, Windows legacy workspace cleanup,
recovery-session migration and any automatic legacy-directory cleanup remain
pending owner decisions.
