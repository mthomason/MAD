---
name: mad-test-lab
description: "Use to run MAD payroll fixtures, mixed-provider composition, credential and timing races, large live checks or portable sample acceptance."
---

# Select a payroll lab test

Choose the smallest route that can expose the problem. Read the relevant README section and inspect the current wrapper from the repo root. Confirm which CLI and native harness will run. Never assume that an existing executable matches this checkout.

## Preserve state first

- For live work run `bash TestDatabase/payroll/payroll-lab.sh status`. Record scale, state directory, container names and running states, volumes and ownership labels. Coordinate exclusive use of shared database state. A different local state directory may still target the same servers.
- The lab uses stock database servers plus a second PostgreSQL instance. Use only authorized synthetic identities. Keep generated credentials local and undisclosed. Never attach the state directory to a PR.
- Review the wrapper before any setup. `up` can provision resources. `seed` modifies test data and its INT/TERM trap invokes cleanup. `cleanup` and `reset` can destroy owned state. `down` stops the owned secondary PostgreSQL instance. Avoid blanket teardown and avoid interrupting a seed. Preserve existing resources and unrelated data.

## Choose a route

- **Offline query/document parity** — with the intended Mac CLI built, run `python3 -I CLI/Tests/run-modern-payroll-tests.py --mad Mac/build/mad-cli/mad`. Check output order, exact financial values and the grouped report. Use the portable distribution checks for relocation.
- **Live setup** — use the wrapper's `verify --scale small` for an already prepared small lab. If setup is required and authorized, follow the README sequence for the chosen scale. Recheck state after each mutation.
- **Live execution** — use wrapper actions `samples` for sample construction, `madql` for query verification and `tests` for the native harness. Verify actual providers exercised. Read individual scenario outcomes even if the command succeeds.
- **Race diagnosis** — distinguish reversed source completion, overlapping documents, swapped same-name credentials, late credential responses, generation pinning and cancellation. Check the actual session principal, allocation, row digest and generation. Equal row counts can hide incorrect bindings.
- **Scale** — inspect the large live verifier's CLI for the opt-in workload. Separate live operations from local benchmarks, and expected budget refusals from explicit-budget successes. Use mad-performance for provenance and performance comparisons.

On every exit restore the agreed lab scale and initial container states. Verify restored data while servers are available, then record final status, any blocked coverage and remaining cleanup.

## Jump points

- `TestDatabase/payroll/README.md` — `Credential, timing and publication harness`
- `TestDatabase/payroll/payroll-lab.sh` — `cleanup|reset)`
- `TestDatabase/payroll/lib/payroll_live.py` — `def command_cleanup`
- `TestDatabase/payroll/lib/payroll_harness.py` — `def run_harness`
- `TestDatabase/payroll/Tools/MADPayrollLabHarness.m` — `MADOperationRefreshComposed`
- `TestDatabase/payroll/lib/payroll_large.py` — `--skip-overlap`
- `CLI/Tests/run-modern-payroll-tests.py` — `compare_with_standalone`
