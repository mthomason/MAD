# ENGINEERING_PRINCIPLES.md

The durable reasoning behind MAD's rules. Root `AGENTS.md` is authoritative if this
summary and policy differ.

1. **Correctness and data integrity beat speed and convenience.** Never knowingly return
   wrong report results, silently approximate, truncate, substitute or reinterpret data.
   Reject unsupported operations with actionable errors. Preserve SQL NULL semantics,
   precision, source types, temporal meaning, field identity and required ordering.
2. **Publish only coherent, identifiable state.** A result belongs to a verified
   execution of the intended definition, sources, parameters and identities. Distinguish
   successful empty results, failed execution and absent results. Protect the previous
   valid publication through refresh failure, cancellation, interrupted writes and
   storage errors; disclose committed effects after failure.
3. **Offline means offline.** Cached reads never silently refresh, acquire credentials
   or contact providers. Derived layout can be rebuilt from verified rows; it is never
   promoted as verified data. Pinned reads return the requested generation or fail.
4. **Performance is a correctness requirement.** Measure an unchanged baseline on
   equivalent workloads and configurations, test realistic large inputs and scaling, and
   preserve raw evidence and exact revisions. Investigate material regressions before
   merging. Do not invent thresholds or conceal results.
5. **Own the lifecycle of every artifact.** Saved document, editing session, recovery
   snapshot and materialized cache have distinct owners and lifetimes. Save and Save As
   are explicit. Checkpoints are bounded and never overwrite the original. Every
   temporary file, cache, snapshot and staged artifact needs an owner, lifetime, cleanup
   and failure policy.
6. **One canonical implementation.** Shared semantics live in the engine/shared service
   layer; native apps, CLI, shells and automation call the same operations. Do not add
   parallel dispatchers, legacy branches or compatibility security exceptions to
   preserve old undocumented behavior. Protect user documents and supported contracts.
7. **Respect the extension boundaries.** Drivers acquire typed data, exporters write
   formats, elements present content and result views present verified selections. Keep
   provider, format and element specifics out of common row/pagination loops.
8. **Credentials and trust stay outside portable inputs.** Effective trust policy is
   part of authorization and portable input cannot weaken it. No plaintext passwords in
   arguments, implicit credential discovery, transport downgrade or secret leakage in
   logs, outputs, evidence or source control.
9. **Verify the observable guarantee.** Test success, boundaries, malformed inputs,
   failures, cancellation, concurrency and unintended effects; use deterministic fault
   injection where practical. Exercise the compiled CLI through process tests. Report
   skipped, simulated, partial or unverified checks honestly and identify the tested
   revision and whether source was newly compiled.
10. **Operate and hand off clearly.** Add safe diagnostics at operation boundaries, not
    hot loops. Record material findings and decisions in the registers; keep `TASKS.md`
    as the approved queue and never edit `TODO.md`. Update `STATUS.md` and `ROADMAP.md`
    as part of substantial PRs so the next person can resume from the repository alone.
