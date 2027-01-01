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
`LOCALAPPDATA` on Windows). An explicit test-hooks build (`MAD_TEST_HOOKS=1`)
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
  temporary workspaces.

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
- One filename suggestion scheme remains (`name`, `name 1`, `name 2`, ...) for
  `MADURLFactory +newURLWithUniqueFilenameForURL:`. Creation points use the
  atomic reservations `+reserveUniqueFileURLForDesiredURL:error:` (POSIX
  `O_CREAT|O_EXCL`, Windows `CREATE_NEW` with private security) and
  `+reserveUniqueDirectoryURLForDesiredURL:error:` (`mkdir 0700` / private
  `CreateDirectoryW`), which never overwrite a sibling or sentinel.

## Recovery hardening without stranding sessions

`MADDocumentRecoveryStore` creates missing recovery directories privately,
tightens existing owner-owned directories (and their immediate session
subdirectories on POSIX) to 0700 without moving or deleting checkpoints, and on
Windows validates ownership under the existing acceptable-owner policy (the
current user, the user's default owner, or Administrators for an
administrator-member token) and that the DACL grants only trusted principals
(current user, SYSTEM, Administrators), OWNER RIGHTS for that verified
acceptable owner, or the inherit-only CREATOR OWNER placeholder. Existing
session files remain readable; failure leaves the directory unchanged rather
than removing it.

## Windows DACL inspection and BUG-107

`MADWinVisitDacl` / `MADWinIdentity` (`MADWindowsSecurity.m`) share Windows
identity and ACE-walking mechanics between result storage and the credential
stores. Each caller states its own policy:

- **Result storage:** a protected owner-acceptable DACL whose allow ACEs name
  only the current user, SYSTEM or Administrators is private. The `OWNER
  RIGHTS` SID (`S-1-3-4`) is accepted only as an allow ACE when the same object's
  verified owner passes the existing acceptable-owner policy
  (`MADWinOwnerIsAcceptable`; for example an elevated administrator's
  `BUILTIN\Administrators` default owner in Python 3.13 temp directories); it
  is never allow-listed unconditionally, equated with the caller, or accepted
  for a foreign-owner object. Other grants still require repair/refusal; directories
  still require a protected DACL; deny ACEs remain denied; unknown ACE types and
  null DACLs fail closed.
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
