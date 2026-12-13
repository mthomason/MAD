# CLI Stage 2 acceptance ledger

**Status:** working record for `feat/cli-stage2-authoring`. Internal; not published.
**Design:** revision 6 (`MAD-CLI-Design-v6.md` / `.json`), prepared against
`30031e2ec`; the integrated base is newer. This ledger is the single evidence
table required by the assignment. Every row names the tested revision,
environment, binary or fixture, the expected and observed result, and the
evidence reference.

## Baseline

| Item | Value |
|---|---|
| Integrated base | `1d81b399cf27340e656161a54a222d34a046b107` (merge of PR #110) |
| Reviewed Stage 1.2 head | `2d602b2a0` |
| Stage 1.1 reference | `dead1c9fd` |
| Ancestry check | `git merge-base --is-ancestor 1d81b399… origin/master` → yes |
| Differences since `dead1c9fd` | 42 non-merge commits, 127 files, +4,806/−1,993, including the one-dispatcher migration, serve protocol 2, explicit save, trust-byte binding, Linux live network, Windows build-header fix |
| Branch | `feat/cli-stage2-authoring` from `origin/master` |
| Registry at base | 39 commands (the 39 baseline signatures) |
| Required Stage 2 invocations | 61 = 39 baseline + 22 authoring; 6 later invocations excluded |
| Native CLI at base | `Mac/build/mad-cli/mad`, source `1d81b399`, `sourceDirty:false`, engine r5376, contract 2, serve 2 |

## Gate table

| Gate | Status | Tested revision | Environment / binary / fixture | Expected | Observed | Evidence |
|---|---|---|---|---|---|---|
| S2-01 Integrated baseline | IN PROGRESS | `1d81b399` | macOS 15.6, `Mac/build/mad-cli/mad` | 39 commands, contract 2, serve 2, ancestry | 39 commands; `version --json` source `1d81b399`, `sourceDirty:false` | this ledger; `/tmp/mad-s2-build.log` |
| S2-02 First editable report | NOT RUN | — | — | — | — | — |
| S2-03 Edit and repair | NOT RUN | — | — | — | — | — |
| S2-04 Layout and composition | NOT RUN | — | — | — | — | — |
| S2-05 Recovery and saving | NOT RUN | — | — | — | — | — |
| S2-06 Windows designer | NOT RUN | — | — | — | — | — |
| S2-07 Linux credential storage | NOT RUN | — | — | — | — | — |
| S2-08 Data and trust fidelity | NOT RUN | — | — | — | — | — |
| S2-09 Cross-platform acceptance | NOT RUN | — | — | — | — | — |

## Environment records

- **macOS:** Darwin 25.6.0 (macOS 15.6), Apple silicon; Xcode toolchain used by
  `Mac/build.sh`; shared DerivedData `~/Library/Developer/Xcode/DerivedData/Reports-shared`.
- **Windows:** `ssh mad` → `desktop-9kv87co`; `C:\dev\MAD` on `master` at
  `1d81b399` with one modified fixture (`CLI/Fixtures/London.portable.mad`,
  preserved); `C:\dev\MAD-stage12` detached at `1d81b399` with a modified
  `CLI/Tests/run-live-tests.sh` (preserved). Docker Desktop 4.102.0, engine
  29.10.1, no running containers at baseline.
- **Linux:** Docker on the Mac (to be recorded per run), `Linux/build.sh`.

## Scope notes

- The 22 authoring signatures are implemented within a declared editing
  profile. Unsupported constructs are refused before writing with a location and
  reason, as revision 6 requires; capability surface reports the profile.
- Six later signatures (`shell`, `job check/run/status/retry`, `mcp`) stay
  unimplemented and unadvertised.
- Requirements that need the owner's interactive desktop session are bundled
  into one request rather than assumed.
