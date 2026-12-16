---
layout: default
---

## 7. The format as it should be defined

This is the normative target. It is deliberately a small delta from what exists,
because what exists is nearly right.

### 7.1 Identification by content, not by name

A `.mad` file should begin with a fixed header **outside** the compression stream,
so a reader can identify it from the first bytes:

```
offset 0  8 bytes   "MADFILE\0"      magic
offset 8  2 bytes   uint16 LE        format major version
offset 10 2 bytes   uint16 LE        format minor version
offset 12 4 bytes   uint32 LE        flags (bit 0: WAL checkpointed)
offset 16 ...       bzip2 stream
```

Rationale: this is what removes the Windows problem. The extension becomes a
*convention* for the file browser, not the thing that identifies the file. A `.mad`
renamed to `.zip`, or a document received over a channel that mangles extensions, is
still recognisably a `.mad`. It also gives version detection without decompressing.

The header is backwards-incompatible with the two shipping samples. That is
acceptable *only* because a reader can fall back: no `MADFILE` magic → treat as a
legacy v0 document (§7.4).

### 7.2 A checkpointed store

The writer checkpoints the store's WAL before archiving, so the WAL and SHM members
become optional and a reader that finds them must replay them rather than ignore them.
The result is recorded in the header's flag bit 0 — **not** in `meta.plist`, which is
written before the checkpoint runs, so the flag is the authoritative record and is
readable without decompressing.

This also shrinks documents: the `Music` sample spends a third of its bytes on a WAL
that a checkpoint would fold into the main file.

### 7.3 Members

| Member | Required | Contents |
|---|---|---|
| `meta.plist` | yes | `generator`, `version` |
| `requirements.plist` | for documents declaring required capabilities (composition and/or modern MADQL definition) | `format`, `requiredCapabilities` (e.g. `query-composition`, `madql-definition`) |
| `StoreContent/<name>` | yes | the document definition |
| `StoreContent/<name>-wal` / `-shm` | no | present only when not checkpointed (header flag bit 0 = 0) |
| `AdditionalContent/` | no | `thumbnail@2x.png` |

### 7.4 Compatibility

- **v0** -- what ships today: no magic, possibly a WAL, `version` 1. Readers must
  accept it indefinitely; both sample documents are v0.
- **v1.0** -- magic header, checkpointed store, `version` 1, new members as above.
  An ordinary report with no required capability is written at 1.0 with no requirements
  member.
- **v1.1** -- a document that declares required capabilities: a composed document
  (`query-composition`), a document whose store carries a revision-5 modern MADQL
  definition (`madql-definition`), or a document requiring both. It has the same header
  and members as v1.0, minor version 1, plus `requirements.plist` listing the required
  capabilities. A reader checks every required capability before opening the store; an
  unknown capability, or a missing or malformed record on a 1.1 document, is refused with
  an upgrade/read error. A reader that knows only 1.0 refuses a 1.1 document with an
  upgrade error instead of opening a store whose schema it cannot read.

A writer emits v1 with minor 0 and no requirements member when the document requires no
capability, and minor 1 with `requirements.plist` (an XML plist) listing exactly the
capabilities it requires otherwise; it never emits `requirements.plist` without a required
capability. `meta.plist` is unchanged. A reader detects v0 by the absence of the magic.

The capability list may also contain `madql-extended` for a revision-5 document using language version 2 (compound queries, scalar functions, `CAST`, remainder). A reader must recognize every listed capability before opening the store and refuses unknown ones before extraction.
