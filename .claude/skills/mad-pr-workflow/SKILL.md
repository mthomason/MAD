---
name: mad-pr-workflow
description: Follow MAD's signed feature-branch, approval, pull request, evidence artifact, CI, exact-revision review, merge and post-merge workflow. Use before committing, pushing, creating or updating a PR, reviewing a PR, or merging MAD work. Does not authorize an action that AGENTS.md or the user has not authorized.
---

# MAD pull request workflow

Read root `AGENTS.md` first, including approval, ownership, evidence, performance and confidentiality policies. Use `mad-verify` for test selection and `mad-performance` for performance-sensitive work. Use the official `gh-pr-artifact` skill when available. The steps below implement the root policy; they do not override it.

For long assignments keep a compact evidence index outside the checkout. Record each claim, command, actual tested SHA and dirty state, outcome, limitations and evidence path as you go. Before publication compare the tested revision with the PR head. Distinguish a pinned CI engine from a branch build. Reuse verified results where applicable and identify exactly which checks still need a rerun. Include only reviewed public material in artifacts.

## Evidence standards (revision-associated, sanitized)

Follow the root `AGENTS.md` policy for private review deliverables and public PR artifacts:

- **Private engineering review deliverable.** For substantive assignments requiring independent review, produce one primary self-contained Markdown document (use a ZIP only when contents materially require multiple files, such as multimedia or large fixtures). Include PR URL, base/implementation/tested revisions, architectural summary, behavioral changes, independent expected values, before-and-after evidence, platform verification matrix, sanitizer findings and qualifications, performance evidence, remaining limitations, documentation and register changes, CI and mergeability, published artifact references, a private raw evidence index and reproduction instructions. Store raw evidence outside the production repository and record its location and owner.
- **Public PR evidence.** Publish sanitized, revision-associated artifacts via `gh-pr-artifact publish`: engineering verification reports, performance comparisons, architecture diagrams, sanitizer summaries, UI screenshots/interaction recordings, cross-platform comparisons. Do not duplicate identical reports; never expose credentials, private machine paths or raw private diagnostics.
- **Mermaid diagrams.** Use Mermaid where it materially clarifies architecture, ownership, execution ordering, data flow, state transitions, before/after behavior or recovery/failure handling. Use native Mermaid in Markdown where supported; validate complete syntax with compatible tooling where available; avoid unescaped semicolons in sequence-diagram message text; use descriptive labels and separate messages as needed. Check rendered GitHub output when possible and state whether only syntax validation was performed. Prefer a self-contained HTML/SVG alternative when appropriate. For an evidence-only presentation fix, update the existing artifact in place keeping its commit association; a new production commit is not required.

## Focus the review

Assign one integrated reviewer a concrete risk list unless independent scopes justify additional reviewers. Ask for source locations, a reproducer, severity and a way to disprove each finding. Consolidate verification by cause. Avoid chains of agents rereading the same diff. Follow explicit review requirements. Label inherited, dirty-tree and clean evidence separately. Use a unique output path per revision, configuration and scale. Verify that the trace table names tests present in the attached evidence.

## 1. Establish scope and ownership

- Inspect `git status --short --branch`, `git worktree list`, current branch, remotes and current base. Identify existing work; never discard or absorb unrelated edits. Fetch `origin/master` when preparing a fresh branch; use it as the base unless an authorized task continues an existing branch. Do not reset a user's checkout to update it.
- For a clean new engagement, create a feature branch from the fetched base, for example `git switch -c <branch-name> origin/master`. If another session owns the checkout, use an isolated worktree. Avoid simultaneous writers to the same build output, evidence directory or test database.
- Establish the requested stopping point. An ordinary unqualified request to commit, push or merge invokes the existing end-to-end lifecycle. Explicit local-only, push-only, PR-only, independent-review, no-merge or stop instructions take precedence. An implementation/review request alone does not authorize publication.
- Obtain applicable approval in chat **before pushing**; modifications to protected policy surfaces require explicit approval before modification. Do not treat test success as design approval. Stop if scope expands beyond approval.

## 2. Verify and sign

- Use the cheapest verification that actually exercises the changed source, followed by relevant PR-time gates. Run the full source-build Linux gate once before the PR for headless source changes; do not repeatedly run it after each edit. Follow `mad-verify` and any nested policy. If blocked, identify the missing gate rather than substituting an old binary.
- Collect evidence while working, including failures, exact commands, exit codes, test/skip counts, environment and source identity. Benchmark applicable changes against an unchanged baseline. Keep evidence out of source control unless the file is an intentional fixture or documentation deliverable.
- Inspect the diff and stage intended files only. Use `git commit -s` (DCO, not cryptographic signing). Check signoffs on all branch commits and run relevant verification against the final committed tree. Record whether prior measurements used a dirty tree; do not present them as clean commit results. Rerun affected verification at the exact head before declaring it verified.
- If a commit lacks a signoff, repair only commits whose authorship and DCO certification are legitimate. Do not sign for someone else, rewrite a shared branch without explicit permission, or run an indiscriminate rebase. The historic command `git rebase --exec 'git commit --amend --no-edit -s' <base>` is appropriate only for an owned, unpublished branch consisting of commits the signer can legitimately certify.

## 3. Push and create or update the PR

After the applicable approval and local checks:

```sh
git push -u origin <branch-name>
gh pr create --base master --head <branch-name> --title "<title>" --body-file <summary-file>
```

Use the existing PR rather than creating a duplicate. Verify repository, target branch, PR URL and head SHA with `gh pr view`. Use the PR template at `.github/PULL_REQUEST_TEMPLATE.md`; do not check unperformed steps. If the authorized endpoint is push-only, stop before creating a PR.

## 4. Publish verification artifacts

Use the official [gh-pr-artifact skill](https://github.com/github/gh-pr-artifact/tree/main/skills/gh-pr-artifact) or its [CLI documentation](https://github.com/github/gh-pr-artifact). The root policy governs what to publish even if the skill is absent. This is the PR Artifacts feature, not `gh run` artifacts. Preview access and command availability can differ by account or host.

Check `gh auth status` and `gh pr-artifact --help`. If unavailable, use an equivalent authorized PR-artifact API/MCP operation with the same safeguards, if available; do not install software or alter credentials without applicable permission. Do not substitute a PR comment or Actions artifact and call it successful PR artifact publication.

Use a verified PR URL and the full SHA of the source actually tested. Examples below assume `PR_URL` and `TESTED_SHA` are already set and that the corresponding files exist and have been reviewed:

```sh
gh pr-artifact list "$PR_URL"
gh pr-artifact publish "$PR_URL" --commit "$TESTED_SHA" \
  'evidence/verification.md#Verification report' \
  'evidence/performance.md#Performance report'
gh pr-artifact list "$PR_URL" --json number,name,commitOid,url
# Use each actual artifact number from list:
gh pr-artifact view "$PR_URL" <artifact-number>
```

Publish only applicable reports; do not create empty performance reports or manufacture evidence. Stable names update your own existing artifacts; check existing entries first. Never overwrite another author's work by number. For screenshots and video, explicitly attach reviewed files with `--attach` to a Markdown artifact; local references alone do not upload them. HTML documents and Markdown attachments have different constraints. Use the current CLI help when necessary.

Every substantive report should identify scope, tested commit or explicitly dirty-tree provenance, build/runtime configuration, commands, exit statuses, actual measurements/results, negative findings, skips, limitations and conclusions. For multi-platform evidence, identify the exact revision and environment of each result. Separate historical baseline data from final-head data. Never make a result appear to cover a newer untested revision. If the PR head changes, refresh affected reports or retain them as clearly historical; `gh pr-artifact list "$PR_URL" --commit all` discovers earlier commit-associated entries.

Review all text, code blocks, file names, links, screenshots, recordings and HTML for secrets and private data; historical versions may persist. Do not publish entire raw logs or evidence directories indiscriminately. Avoid environment dumps and real database records; use sanitized excerpts or synthetic data. Keep local evidence complete, access-controlled where needed, and identify its owner and location. Retain evidence through review and any unresolved investigation; never delete another session's material or apply an unapproved cleanup policy.

Check command exit status and output; partial upload is not success. Confirm name, content, URL and commit association by listing and viewing each artifact. Add verified links to the existing PR description without erasing other contributors' content, and include links in the final report. If unavailable/failed, report the exact limitation and retain local evidence. Leave unmerged unless the user explicitly waives publication; do not waive correctness or confidentiality. Avoid blind retries of partially successful uploads.

## 5. Checks and review

- Verify the live ruleset and check contexts. Historically the required names are `Linux verification`, `DCO` and `docs checks` (ruleset `25908611`); see `.github/workflows/linux.yml`, `dco.yml`, `docs.yml`. GitHub matches job names, not workflow names. macOS and Windows verification are advisory until the green-streak criterion in `docs/project/registers/TASKS.md` §21.2 is satisfied. Never change the gate to obtain a pass.
- `gh pr checks <n> --watch` watches checks; inspect individual failures and actual status. Required checks must pass. For applicable advisory checks, distinguish new regressions, existing baseline failures, infrastructure failures and uninvestigated failures. New or unexplained relevant failures block readiness. A known unrelated failure requires supporting evidence and disclosure.
- Read existing PR artifacts before duplicating expensive investigations; verify their relevance and exact revision. Review the actual diff and relevant behavioral, performance, security and compatibility contracts; do not equate CI with review. If the user assigned a separate reviewer or reserved the decision, stop for review. An expressly review-only engagement does not merge.
- Record final reviewed full PR head SHA; ensure checks and verification apply to that SHA. A changed head invalidates readiness until affected review, tests and artifacts are refreshed.

## 6. Merge only when authorized and ready

Normal merge preserves the existing linear-history preference. Use the reviewed SHA, not a newly fetched unreviewed SHA:

```sh
gh pr merge <n> --rebase --delete-branch --match-head-commit "$REVIEWED_SHA"
```

Before branch deletion, ensure no other worktree or agent depends on that branch; omit automatic deletion if unsafe and report why. If rebase-and-merge is unavailable (for example a large PR exceeds GitHub's rebase limit or there are conflicts), do not silently switch to squash or merge commit, rewrite shared history, or split a PR without approval. Explain the options and request approval for the alternative. Do not use admin overrides. Do not claim merge success until verified.

## 7. Post-merge verification

Fetch and inspect the resulting `master` revision without disturbing another checkout. Record reviewed PR head, actual merged master SHA, and whether the resulting trees match (e.g., compare tree IDs or `git diff` of the two commits; concurrent base changes can make them differ). Rebase changes commit identities. A pre-merge result is not automatically a post-merge run.

The merged push triggers `linux.yml` and public container publication (`publish-image.yml`, `ghcr.io/mthomason/mad`, `latest` and short-SHA tags, `linux/amd64` as configured). Inspect actual workflows and runs for the merged revision and report verification and publication separately. The approval gate covers these consequences. Never claim a running, failed or inaccessible workflow succeeded. Report whether safe local branch cleanup and checkout return to `master` occurred; preserve unrelated work.

Final report: scope, PR URL, reviewed SHA, test results/skips/blocks, performance findings if applicable, artifact URLs and evidence directory, merge status, resulting master SHA and post-merge statuses. State any unresolved findings and authorization or environmental blockers.

Every handoff also reports engineering-record **additions, updates, resolutions, pending decisions and any explicitly skipped recording** (zero is acceptable), using `mad-engineering-review` and the register IDs where applicable. Do not turn a recorded finding into remediation or queue it in `TASKS.md` without owner authorization.
