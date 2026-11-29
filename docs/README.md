---
layout: default
---

# The `.mad` Document Format

> **Format status.** Chapters 1--6 describe **v0**, the format the sample documents
> were written in before the magic-byte container. They are history: kept because a
> reader still has to tolerate v0 documents, not because they define what a new
> writer produces. Chapter 7 is the **current normative target** (`v1`). The
> shipping container begins with the 8-byte `MADFILE\0` magic (a 16-byte header
> ahead of the bzip2 stream), so a reader can identify it by content; v0 documents
> are headerless and remain readable. The full normative rewrite of chapters 1--6
> is separate work.

This document defines what a `.mad` file is. It describes the **v0** format **as it
shipped**, taken from two shipping sample documents and the code that reads and writes
them, and then states the format **as it should be defined** (the `v1` target) so that
a reader on another platform -- a command-line tool, a Windows build -- can open a
document without relying on Core Data or on any Apple framework.

The format matters because a report is *small* -- the shipping samples are
under 80 KB -- and because the engine that runs it fits on a phone and in a
container: the same definition runs on iOS, macOS, and the headless Linux
build. A report's result table can now be a data source for other reports, so
one document can span several databases: [Composition Reports](composition.md)
describes the model, and [`vision.md`](vision.md) records the wider direction.
The spec is also served as a website at <https://docs.everydayapps.com>.

Everything in the first half is measured from v0, not inferred. The two samples are
`../MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad` and
`…/London.dataset/London.mad`.

---

**The `.mad` format is an open specification.** Anyone may read it and implement
it. The MIT licence covers the project's code. The names "MAD", "MAD Designer"
and "MAD Viewer", and the application icons and other product artwork, are the
author's and are not licensed; descriptive references to `.mad` files and to
this project are welcome. See [`../LICENSE`](https://github.com/mthomason/MAD/blob/master/LICENSE), [`../NOTICE`](https://github.com/mthomason/MAD/blob/master/NOTICE)
and [`../project/THIRD_PARTY_LICENSES.md`](https://github.com/mthomason/MAD/blob/master/docs/project/THIRD_PARTY_LICENSES.md).

The spec is organised as one chapter per file. Chapters 1-6 describe v0 as it
shipped; chapter 7 is the current normative target (`v1`); chapters 8-9 are the open
questions and how the claims are verified:

1. [What a document is, in one sentence](01-document.md)
2. [The container](02-container.md)
3. [The store](03-store.md)
4. [Reading and writing, as implemented](04-reading-writing.md)
5. [What is *not* in the document: the companion files](05-companion-files.md)
6. [Hazards a second reader must handle](06-hazards.md)
7. [The format as it should be defined](07-normative.md)
8. [Open questions](08-open-questions.md)
9. [Verification](09-verification.md)

For the engine's embedding surface, the `mad` CLI, the data-object contract, and
the architecture records, see the [developer documentation](developers/).
