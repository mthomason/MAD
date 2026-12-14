# MAD document lifecycle and recovery boundaries

**Status:** design record for Stage 1.2 and the input to the recovery milestone.
Internal; not published. This record describes boundaries and current
guarantees; it does **not** introduce the complete recovery feature.

> **Update (2026-12-14):** Recovery checkpoints described below as future or
> proposed (§§1, 6 and 7) have since landed on master in Stage 2 (PR #111):
> durable checkpoints, retention, exclusive ownership, adopt/discard and save
> promotion of an identity-equal complete preview are implemented in the engine
> and exposed by macOS/AppKit, Windows/WPF and `serve`; automatic saving to the
> original file is an app-side opt-in preference (macOS AppKit and Windows WPF),
> not a `serve` preference. The public stable release remains 0.8.0. See [the public CLI
> documentation](../../developers/cli.md) §3.11 and [the Stage 2 acceptance
> ledger](../registers/CLI_STAGE2_ACCEPTANCE.md). The original design text in
> §§6–7 is preserved as historical design input; the current guarantees in
> §§2–5 and 8 still apply.

---

## 1. The five things

A MAD document is not one object at runtime. The engine and the applications
must keep these five concepts distinct, with independent owners and lifetimes:

| Concept | What it is | Owner | Lifetime |
|---|---|---|---|
| Saved document | the `.mad` archive the user explicitly persisted | the user's file system | until the user or a store replaces it |
| Working representation | the portable store the session edits, extracted into a private guts directory | the editing session | the session (or until an explicit save) |
| Session-only settings | endpoint/transport overrides, credentials, read-result limits | the session | the invocation or session |
| Session result | rows computed from the working representation | the session | until the session ends; purgeable |
| Published result | a receipted generation in the document's shared cache | the document, keyed by its path | until a later publication, or as long as a pin retains it |
| Recovery snapshot | a future durable checkpoint of unsaved work | the application's recovery store | bounded; never the original document |

The first four exist today. Recovery snapshots are the future consumer of the
same identities; the current design deliberately leaves room for them without
creating a second document engine.

## 2. Current working representation

`MADHeadlessDocument` already is an isolated editing session:

* the archive is extracted into a private temporary guts directory named for the
  document path and a UUID (`MADHeadlessDocumentGutsURL`), so two readers cannot
  delete or overwrite one another's extraction;
* `MADDocumentStore` opens the portable store inside that guts directory and
  never writes the source archive;
* all edits — query graph, layout elements, connection rows — are writes to that
  private store, tracked by `RptqStoreContext.hasChanges` and, since Stage 1.2,
  by `RptqStoreContext.changeRevision`;
* `-writeToURL:reproducible:error:` archives the private store to an explicit
  destination; it is the only save path;
* `-dealloc` closes the store and removes the guts directory.

A physical copy of the archive is not needed: the extracted store is the working
copy, and the source bytes are never opened for writing. This is the model the
native macOS CLI, the Linux engine and the Windows engine already use. The iOS
Simulator developer CLI still uses `MADocument` (UIDocument); it cannot expose
its working store, so a `serve` save of its dirty in-memory document is refused
with an explicit error rather than silently discarding edits.

## 3. Session-only settings

Session-only endpoint and transport settings must never become document
fields. Stage 1.2 stores them on the document, not in the store:

* `MADDocumentSessionConnectionConfiguration` holds a
  `MADDatabaseConnection` per query identifier (0 is the document-level
  database) and is consulted when the refresh builds a connection;
* the composed refresh consults the same interface per leaf, so a per-source
  override reaches the leaf it names and no sibling;
* `MADDocumentSessionCacheConfiguration` redirects derived files (the staged row
  table and column map) to a caller-owned private directory.

Because neither interface writes a store row, `hasChanges` and `changeRevision`
do not move for a session override, a save cannot persist one, and a credential
binding that pins the stored endpoint still fails closed. A session override is
recorded in the refresh result as `"published": false`: the rows are a preview
of a different endpoint, not the saved definition's publication.

Persistent connection editing is a distinguishable operation: the document
commands (`serve`'s `apply-connection`, and the native designers' connection
forms) write the store row, mark the working definition dirty, and are persisted
only by an explicit save.

## 4. Session results

A refresh of a dirty working definition, of an overridden one, or one capped
with a preview row limit runs against a private session cache
(`MADCLICreateSessionCache`):

* the cache directory is mode 0700 under the platform temporary directory;
* the engine stages and publishes the row table and column map there;
* no `generation.json`, no `publication-format.json` and no shared stable map is
  written in the document's shared publication directory;
* the in-process document keeps reading its own result for `node-result`,
  `export`, and the viewer;
* the directory is removed when the session ends, and a process-exit cleanup
  removes one left by a normal exit. A crash may leave the directory to the
  platform's temporary-file policy: a session result is purgeable, not
  recoverable work.

The shared publication of the saved document is untouched, so an independent
reader continues to see the previous verified generation. A reader that opens
the same file while an editing session is active gets its own working
representation and sees no session rows.

## 5. Publication and save

The publication transaction in `MADCLIPublication.m` remains the only writer of
a published generation:

1. take the per-document lock;
2. snapshot the stable map, receipt and format marker;
3. write a durable `pending` format marker naming the prior format;
4. run the engine refresh;
5. write and validate the receipt;
6. write and flush the committed format marker;
7. on failure, restore the snapshot and remove the uncommitted files.

An explicit save is separate:

* it writes the working store to the requested path through the archive
  writer's backup/restore path;
* it identifies the source by file identity, not path spelling: a hard link or
  symbolic link to the source is the source, so it cannot bypass the conflict
  check;
* it refuses to overwrite the source when the file's digest differs from the
  digest recorded when the session opened it, and refuses when the file has
  disappeared -- a vanished source is a conflict, not a successful no-op;
* it does nothing when the working definition has no changes, which keeps a
  valid receipt valid (for every document class, headless or app);
* it promotes a session result only when the preview is a complete execution of
  exactly the saved definition: no edit after the refresh, no row cap, no
  endpoint or transport override, and a Save As does not move a relative SQLite
  source. The rows and column map move through the receipt transaction and the
  new receipt is bound to the saved bytes; a capped or overridden preview is
  never promoted, and the next refresh publishes it;
* Save As moves the session to the file it wrote: the source URL, conflict
  digest and cache namespace follow the save, and session-only settings are
  re-applied, so a later refresh cannot publish under the original path.

A published result is current only while the saved archive's digest still
matches the digest recorded when the rows were computed.  An explicit save or
another process's write changes that digest, so `serve` refuses the old
generation with `E_STALE` and reports `resultStale` in `document-info` until a
refresh republishes it.  An in-session edit that has not been saved does not
change the archive, so the session keeps reading its own last refresh -- the
client refreshes again when it wants new rows.  A later milestone may promote a
result after a save, but only when every required identity (definition,
endpoints, parameters, schema) is proven equal.

## 6. Recovery: proposed boundaries

> **Historical design input (2026-12-14):** The recovery system now exists on
> master; this proposal is retained as the design that led to it. Current
> behavior and limits are in the public CLI documentation §3.11 and the Stage 2
> acceptance ledger (see the update note at the top).

The complete recovery system is deferred. The current model is compatible with
it because it already provides stable session identities and a private working
store. The proposed division is:

### Shared engine (portable)

* a session identity and a monotonically increasing working revision;
* a checkpoint format for the working store (not a second document format: the
  same portable store, copied atomically with its metadata);
* checkpoint retention (bounded count and bytes), ownership markers and the
  discard operation;
* conflict detection primitives: a saved-file digest and a session's base
  digest, so a save can distinguish "unchanged", "edited here" and "changed on
  disk";
* the same session cache and publication transaction described above.

### Native application (platform)

* choosing and protecting the recovery directory (Application Support, not a
  purgeable cache);
* the checkpoint cadence and any optional automatic-save preference;
* recovery dialogs, discard confirmation, and the user's choice of document
  when an unnamed document is recovered;
* coordinating window/scene lifetimes with the session identity;
* OS credential-store interaction.

### Recoverable work vs purgeable caches

| Data | Classification | Location |
|---|---|---|
| Working definition edits | recoverable | durable application recovery store (future) |
| Session result rows | purgeable | private temporary session cache |
| Published generation | derived, regenerable, receipted | document cache directory |
| Credentials | secret, never in either | OS credential store / service map |
| Recovery checkpoints | recoverable, bounded | application recovery store, never the original document |

## 7. Recovery invariants for the future implementation

> **Historical design input (2026-12-14):** These invariants were implemented
> in Stage 2 and are preserved as requirements; see the update note at the top,
> public CLI documentation §3.11, and the Stage 2 acceptance ledger.

The following are requirements on the recovery milestone, not implemented here:

1. Every editing session has a stable identity before the first checkpoint.
2. An unnamed or never-saved document can be checkpointed and recovered.
3. Checkpoints are atomic: a crash leaves the previous complete checkpoint or
   none, never a partial one.
4. Retention is bounded in count and size; a complete historical copy of every
   edit is not kept.
5. A recovered session never overwrites the original document automatically.
6. Abandoned sessions are reconciled without touching an active session.
7. Explicit discard removes the session's checkpoints and working files; normal
   close removes them; a crash leaves them for recovery.
8. The only recoverable copy of unsaved work is not deleted merely because it
   is old; a user-directed cleanup exists.
9. A save detects a document changed on disk since the session's base revision
   and refuses to overwrite it without an explicit user decision.
10. Results and recovery checkpoints remain separate: a checkpoint does not
    carry the materialized rows unless a workflow explicitly needs them.
11. Optional automatic save to the original document is a preference or an
    explicit application policy, never a side effect of refresh, export or
    recovery.

## 8. Current deliberate limits

* Checkpoints are validated as reopenable MAD archives before commit; a live
  process remains the owner while it exists, not merely while its lease is
  recent. Claim, checkpoint and discard are serialized and refuse a live foreign
  owner.
* `serve` exposes `recovery-close` for an explicit per-handle close; EOF or loss
  of the client is never consent to discard.
* The iOS Simulator developer build cannot save a dirty app document through
  `serve`; it fails explicitly. The native builds use the headless working
  representation.
* A save promotes only a complete, identity-equal preview; otherwise the next
  refresh publishes.
* External-modification detection is a digest comparison at save time, not a
  file-watcher or a live conflict UI.
