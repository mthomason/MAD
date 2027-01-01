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
  `MAX_PATH` remain limited and are recorded separately as `BUG-114` (for
  example export staging sibling names near the limit).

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
- Atomic destination acquisitions are separate:
  - `+reserveFileURLForDesiredURL:error:` creates exactly the desired path with
    exclusive creation (POSIX `O_EXCL`/`0600`, Windows `CREATE_NEW` with private
    security) and refuses an existing file, link or directory with
    `MADURLFactoryErrorAlreadyExists`. It is used by
    `MADFileUtilities +createFileAtURL:completion:` (coordinated exact-name new
    file; writes its initial bytes in place and removes only its own reservation
    on failure) and by `MADOperationInstallSampleDocument` /
    `MADOperationInstallSampleDatabase` (an existing file is treated as already
    installed and left byte-for-byte unchanged; a fresh reservation is filled
    immediately and removed on write failure).
  - `+reserveUniqueFileURLForDesiredURL:error:` / the directory counterpart
    claim the first free `name N` atomically. Explorer paste uses the unique
    file reservation for the pasted bytes and removes its own reservation on
    failure; duplicate uses the unique file reservation followed by a stream
    copy (and also removes its own reservation on failure). No operation leaves
    an abandoned reservation or an empty placeholder document.
  - Rename/move uses an exclusive no-replace move inside the file coordinator
    (`renamex_np(RENAME_EXCL)` on Apple, `renameat2(RENAME_NOREPLACE)` with a
    hard-link/unlink fallback on Linux, `MoveFileExW` without the replace flag
    on Windows). The coordinator destination option is not "replace"; if a
    filename suggestion is claimed concurrently the next available name is
    retried. `duplicateFileAtURL` likewise retries only on a destination-exists
    failure.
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
- Tests exercise the actual application flows, not only reservation helpers:
  exact/unique creation collisions, intervening existing-file creation,
  concurrent creation/duplicate/rename requests, sentinel preservation, failure
  cleanup and retry (`MADFileUtilitiesTests`, `MADLocalFileCoordinatorTests`,
  `MADOperationCreateDocumentCreateDocumentTests`, `MADDocumentTests`
  Save As overwrite preservation, `MADDesignerUnitTests` paste/sample-install
  checks, plus the platform `MADURLFactoryTests` exact-reservation cases).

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
