# Git Issue Loop Skill

[简体中文](README_CN.md)

Current stable release: [v0.6.24](https://github.com/askdaddy/Git-Issue-Loop-Skill/releases/tag/v0.6.24). See [CHANGELOG.md](CHANGELOG.md) for release history.

`iloop` is an Agent Skill for running an issue-driven RIPER engineering loop:
**Goal registration → Research → Innovation → Plan → Execute → Review**. A plain
goal works too: the Planner drafts, confirms, and files it as an issue before the
loop starts (goal bootstrap). It treats the Git Issue
body, comments, and labels as the source of truth for workflow state. Stage records in
`docs/issues/<N>/` are used only as a degraded fallback when the remote Issue
platform is unavailable, never as redundant duplicates.

The Skill works with GitHub, GitLab, Gitea, and Forgejo through their official
CLIs: `gh`, `glab`, and `tea`.

## Keeping project documentation current

The Planner checks relevant guides against actual behavior and includes
reader-facing changes and verification in the plan. The Developer updates
documentation alongside the implementation. The Reviewer checks the final
diff against the evidence. At the end of an iteration, check shared guides
against the combined changes across issues.

For example, when a CLI default changes, update the configuration guide and
examples and check the help output. For an internal refactor with no reader
impact, record what you checked and why no edit is needed. Keep stage records
in the Issue. See [SKILL.md §0.1](SKILL.md#01-及时对齐项目文档) for path permissions.

### Well-Docs

[Well-Docs](references/well-docs.md) is the fourth engineering principle,
alongside Issue Driven, SDD and Lazy Ladder. No extra prompt is needed.
When users correct a misunderstanding, a tricky fix reveals a prerequisite,
QA sends work back or several issues affect one module, check whether
readers can complete the task using the project guides alone.

For example, if a local test command unexpectedly writes to a live service,
a Developer whose plan covers safe local testing can correct the example
and explain why isolation matters and what output to expect. The Reviewer
follows the guide from its entry point. Plan cross-module rewrites separately.

### Auditing documentation on request

Starting with v0.6.23, ask the Agent to run `/iloop docs` in the project root
for a [read-only audit](references/docs-audit.md). For a narrower review,
try `/iloop docs audit docs/deploy/`. The report lists what was checked, sources,
reader impact, confidence and a suggested fix for each finding. Local checks
work offline without a platform CLI.

Use `/iloop docs align D1` to preview a fix for finding D1. Both requests
leave files and Issues untouched. Repairs require explicit authorization
and follow the usual Issue, plan and review process.

## What it provides

- A `/iloop` entry point for a complete RIPER loop, planning-only work, review,
  environment diagnostics, or `help` (usage plus the locally installed version).
- A session-sticky iloop buffer: after an effective invocation, clarifying
  questions, confirmations, and blocked reports suspend rather than exit the
  loop. Your reply resumes the same Issue, stage, role, and scope; only an
  explicit `/iloop exit` (or equivalent, such as `退出 iloop`) or a new session
  leaves. Exit keeps the claim and does not change Issue state by itself.
- Visible provenance on skill-created Issues: `issue create` appends a footer
  with the Skill repository URL, version, short SHA, role, entry mode, and UTC
  time. It is a source note, not authentication; a missing footer does not
  change intake, stage protection, or permissions.
- Auto-pick on a bare `/iloop`: scans open issues read-only, orders them
  `p0`→`p3` then by ascending number, skips blocked, verified-but-open and claimed issues,
  as well as issues with a capped or unreliable [retry count](#check-qa-retries), and reports the candidate list with its reasoning and
  skipped items. It waits for your confirmation before loading any role, and
  handles exactly one issue per invocation.
- Stage-aware dispatch: after checking whether intake is needed, a numbered
  issue resumes the role and stage supported by its RIPER status and artifacts.
  External or unknown-origin reports first receive Planner-led investigation
  and minimal label correction; valid existing progress is preserved.
- On start, compare the installed Skill against the highest stable git tag and
  ask before upgrading; never switch installs unattended.
- Goal bootstrap: hand `/iloop` a plain goal instead of an issue number, and
  the Planner drafts it, confirms with you, files the issue, and enters the
  loop via dispatch (a newly created issue lands in Research).
- Strict role separation: Planner owns specification and planning, Developer
  implements the approved plan, and Reviewer performs black-box acceptance.
- Spec-driven delivery: the plan is a frozen contract and changes to it require
  an explicit return to the planning stage.
- Ten stage-aware [thinking methods](references/thinking-methods.md), selected
  automatically for the task or explicitly by name. Related findings feed the
  existing stage artifacts; method selection does not expand role permissions,
  scope, or frozen acceptance criteria.
- A minimum-code ladder (`references/lazy-ladder.md`) constraining HOW: take the
  shortest diff that still meets the frozen acceptance criteria, and leave a
  one-line `skipped:` comment for any legitimate detour.
- Three exclusive Issue-label families — priority (`p0`–`p3`), RIPER status, and
  retry count (`riper-retry-1`–`3`) — plus a managed non-exclusive claim label
  (`riper-claimed`, marking an Issue as taken so parallel sessions' auto-pick
  skips it), totalling 15 built-in labels that
  `labels init` creates idempotently. It also canonicalizes repository-level
  priority variants such as `P0` without losing their open or closed Issue
  associations; migration failures stop before the repository variant is
  deleted.
- Hard T0 boundaries: the Planner and Reviewer may not touch business code, and
  `guard <role>` verifies the writable area against `git status` before a commit.
- `scripts/git-ops.sh`, which detects the hosting platform from `git remote`,
  routes to the official CLI, enforces per-role Issue permissions, and refuses to
  fall back to REST APIs or hand-entered credentials.
- Per-Issue workspace isolation for parallel sessions. A branch alone is not
  isolation: sessions sharing one clone share a single HEAD and index lock.
  `workspace start <N>` therefore builds a real `git worktree` outside the
  repository at `../.iloop-worktrees/<repo>/<N>`, on a `riper/<N>` branch based
  on `origin/<default branch>` and never on a local branch, so a session cannot
  inherit another session's unpushed commits. `workspace status` reports which
  work tree, branch, and Issue you are in; `workspace finish <N>` cleans up only
  once the work is clean and already merged upstream, and refuses rather than
  discards work otherwise; `guard <role> <N>` additionally verifies that the
  current branch really is `riper/<N>`.
- [Chrome debugging profiles](references/browser-profile.md) (since v0.6.24).
  When the host supports it, iloop prefers the same dedicated profile for
  each agent tool across projects and sessions. Use an isolated environment
  for a clean start or conflicting sessions. Report any state the host cannot
  confirm. This guidance leaves global settings unchanged.
- Offline correction-only feedback: keep a cross-session queue outside the
  Skill installation, ask about reporting at loop completion / buffer suspend /
  exit when entries are pending, and submit only after per-entry authorization.
  Permission refusals, workspace violations, and missing Issue evidence also
  retain the existing limited-field draft workflow.
- Optional structured runtime output: `issue priority`, `issue status`,
  `issue comment`, and `guard` emit one NDJSON event on a caller-opened fd 3
  (`ILOOP_EVENTS_FD=3`), plus a provenance-aware stage summary template
  (`templates/run-summary.md`) that separates script-observed facts, Agent
  declarations, and unverified items. Off by default: no local event log, no
  network, and no change to stdout, stderr, or exit codes. See the
  [runtime output contract](references/runtime-output.md).
- QA delivery through a verified pull request, with separate authorization for
  merging and publishing. The PR base defaults to the repository default branch;
  `--base <branch>` targets a non-default integration branch. Local-only
  delivery keeps the Issue open.
- Shell invariant suites under `test/`, covering CLI behavior through stubs
  and contract checks. The intake scenario walkthroughs are protocol reviews,
  not independent Agent end-to-end tests. No suite count is written down here:
  a literal number goes stale the moment `test/` changes, and two parallel
  branches adding one suite each would merge silently into a wrong count (#86).

## Trace one task

On a clean `riper/42` worktree, run this read-only example in Bash. Use absolute Skill paths from other projects. The host starts once per task. For separate shells, bind the returned handle once in the host’s command prefix. For a workflow script, `bash scripts/run.sh start 42 -- bash workflow.sh` passes the context to all children. Keep that binding across roles. Give parallel tasks separate starts.

```bash
ctx=$(bash scripts/run.sh start 42)
task() { bash scripts/run.sh --context "$ctx" "$@"; }
(
  export ILOOP_EVENTS_FD=3
  task --role developer guard developer 42
  task --role developer guard developer 42
) 3> >(bash scripts/run.sh events >&2)
task render 1 '# Pause'
ctx=$(bash scripts/run.sh resume 42 "$ctx")
task render 1 '# Resume'
```

Only the subshell opens fd 3 and sets the switch. Expect two v2 events with one run ID, distinct event IDs and a matching pause marker. Leaving the subshell disables capture. Resume starts a new run with a predecessor. In actual use first check the paused task, claim and Issue with `issue get 42 --strict`. Pass `unknown` if the predecessor lacks evidence. Direct unbound `git-ops.sh` remains v1 with independent IDs by default.

Send authorized summaries with `task --role developer issue summary 42 2 "$body"`. Supply the title and text without a marker. If unsure of delivery, use the same arguments with `--recover` for read-only reconciliation. Stop on incomplete reads or conflicts. See the [event and summary contract](references/runtime-output.md) for platform limits and offline checks.

## Check host dispatch

Builds with #122 can record dispatches in a private directory outside Git. This Bash example runs four local checks on a clean `riper/42` branch. It keeps the task directory in temporary storage and sends nothing to the platform. Use absolute script paths from another project.

```bash
(
  set -euo pipefail
  unset ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_EVENTS_FD
  private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX")
  dir="$private/task"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash scripts/host.sh start "$dir" 42)
  bash scripts/host.sh call "$dir" "$ctx" --capture standard --role developer guard developer 42
  bash scripts/host.sh call "$dir" "$ctx" --capture inherited --role reviewer guard reviewer 42
  bash scripts/host.sh call "$dir" "$ctx" --capture direct --role reviewer guard reviewer 42
  ctx=$(bash scripts/host.sh resume "$dir" 42 "$ctx")
  bash scripts/host.sh call "$dir" "$ctx" standard --role reviewer guard reviewer 42
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  bash scripts/host.sh snapshot "$dir" |
    bash scripts/metrics.sh host-report "$from" "$to" "$to"
)
```

Expect `entry 2/4`, `enabled 3/4`, `delivery 3/3` and `attribution 2/2`. Only `standard` uses `run.sh`. The inherited call also emits v2. The direct v1 call lacks task attribution. Resume rotates the run ID. The last call omits `--capture` and still counts as a dispatch. The one-second wait puts it inside the half-open window.

Keep the directory and current handle together across shells and roles. Verify real pauses before resuming. Give parallel tasks separate directories. To stop recording, return to the plain entry above with capture disabled. These results cover only the enrolled task. See [host setup and recovery](references/runtime-output.md#host-dispatch) and [snapshot and denominators](references/window-metrics.md#host-report).

In builds with #124, replace `--capture` above with `--capture --timing` and use `snapshot "$dir" --timing` to see [elapsed milliseconds](references/window-metrics.md#command-timing). The optional probe uses an existing Python 3.10+ monotonic clock. It includes startup and capture overhead. Missing timings remain unknown. Omit the snapshot flag for legacy readers.

### Verify a complete task

With #131, a new task can keep an independent final dispatch count. Run this Bash example from the source root. It uses temporary local storage and a single guard check, with no platform access or upload. Only seal a task once all calls have ended. Sealing prevents further calls and resumes.

```bash
private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX") && (
  set -euo pipefail
  umask 077
  unset ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_EVENTS_FD
  scripts="$PWD/scripts"
  dir="$private/task"
  git init -q -b riper/42 "$private/repo"
  cd "$private/repo"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash "$scripts/host.sh" start "$dir" 42)
  bash "$scripts/host.sh" call "$dir" "$ctx" --capture standard --role reviewer guard reviewer 42
  set -C
  bash "$scripts/host.sh" seal "$dir" "$ctx" > "$private/seal"
  bash "$scripts/host.sh" snapshot "$dir" > "$private/host.txt"
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s %s %s\n' "$from" "$to" "$to" > "$private/window"
  bash "$scripts/metrics.sh" host-report "$from" "$to" "$to" --seal "$private/seal" < "$private/host.txt"
)
```

Expect `05 completeness state=complete` and `rates=task`. On `06 action guard`, all six counts from `registered` to `attributed` are 1. A missing seal leaves task completeness unknown. Even a complete count covers only enrolled calls. Keep `seal` separately from `host.txt` and preserve `window`. See [offline replay and cleanup](references/window-metrics.md#host-seal) before removing the temporary directory.

On an authorized real task, a top-level v2 `issue get 42 --strict` with capture enabled produces one `issue.get.strict` terminal on success or failure. The terminal omits the issue and comment text. Ordinary and historical `issue.get` calls remain excluded.

### Locate a failed command

In builds with #130, `--capture` keeps a restricted projection of command results. Export it with `snapshot "$dir" --results`, optionally alongside `--timing`. Run this Bash example from the source root. It checks issue 7 on a temporary repository’s `riper/8` branch. Expect a branch mismatch and exit code 1. The second report reads the legacy format without repeating the call.

```bash
(
  set -euo pipefail
  umask 077
  scripts="$PWD/scripts"
  private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX")
  cd "$private"
  git init -q -b riper/8 repo
  cd repo
  dir="$private/task"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash "$scripts/host.sh" start "$dir" 7)
  rc=0
  bash "$scripts/host.sh" call "$dir" "$ctx" --capture standard \
    --role reviewer guard reviewer 7 || rc=$?
  test "$rc" = 1
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  bash "$scripts/host.sh" snapshot "$dir" --results > "$private/results.txt"
  bash "$scripts/metrics.sh" host-report "$from" "$to" "$to" < "$private/results.txt"
  bash "$scripts/host.sh" snapshot "$dir" |
    bash "$scripts/metrics.sh" host-report "$from" "$to" "$to"
)
```

The first report shows 1/1 delivery and attribution. Find `failed=1` and `success_share=0/1` under `04 commands`, then inspect `33 command 1 guard failed`. Both process and event exit codes are 1. The second report shows `unknown:no-results`. Omit extension flags for legacy readers. For writes, check the command, remote verification and private handoff separately before deciding how to recover. Never replay automatically. See [per-slot results and missing data](references/window-metrics.md#command-results).

## Reconcile a write

In builds with #121, close, comment, claim, release, push and PR creation each verify the result even with event capture off. In v2, compare `write_exit_code` with `verification` and the final `exit_code`. For instance, a close can return 11 with `confirmed` if the issue closed before the response was lost. An unchanged open issue after a zero return gives `mismatch` and a nonzero final exit. Incomplete evidence gives `unknown`.

Stop on failure. Use `task --role reviewer issue get 42 --strict` to check the target and comments. Matching text alone cannot identify a comment. For a push, check the exact remote ref against the reviewed SHA. For a PR, use `integration pr-list` and `pr-view` to verify one matching repository, number, base, head and PR head SHA. Never replay the write. See [write recovery](references/runtime-output.md#write-recovery) and [delivery checks](references/integration.md#delivery-checks).

## Check QA retries

In builds with #120, use the task binding above in the target checkout. Substitute the actual issue number and role.

```bash
task --role reviewer issue list --state open --with-retry --with-claim
task --role reviewer issue retry 42 get
```

A complete read with no retry label gives `0`. One valid label gives `1`, `2` or `3`. Auto-pick skips `3` and any `conflict`, `duplicate`, `invalid` or `unknown` row, explaining each skip. For these errors, `get` exits nonzero with no count. Stop if the whole batch is unreliable. Only an explicit legacy capability warning allows individual checks before selection.

For a confirmed FAIL starting at 1, QA first publishes and verifies the unique review report, then calls `task --role reviewer issue retry 42 incr --expect 1` once. If the response is lost, stop. Check the original report, later changes and current count. If they confirm this round reached 2, complete only the missing handoff. Never replay the increment. See [event examples and recovery](references/runtime-output.md#retry-recovery).

**Reset migration.** The old `issue retry 42 reset` is rejected. Only after the user explicitly authorizes clearing this issue, a planner, developer or reviewer can run `task --role reviewer issue retry 42 reset --confirm-reset 42` with their actual role. Replace both numbers together. The repeated number guards against mistakes. It cannot grant permission. Confirm an empty retry set before reporting the reset.

## Recalculate a reporting window

Source including #115 adds a read-only tool. Use the repository root for this offline example. The last timestamp is the evidence cutoff. Times include offsets and the window excludes its right endpoint.

```bash
bash scripts/metrics.sh report example.org/team/project \
  2026-12-01T10:00:00Z 2026-12-01T10:30:00Z 2026-12-01T10:40:00Z <<'DATA'
snapshot v1 example.org/team/project sample fixture
ticket 1 complete
ticket 2 complete
ticket 3 complete
review 1 11 manual 2026-12-01T10:00:00Z 1 pass none
review 2 21 manual 2026-12-01T10:05:00Z 1 fail 2026-12-01T10:20:00Z
review 2 22 manual 2026-12-01T10:25:00Z 2 pass none
review 3 31 manual 2026-12-01T10:20:00Z 1 unknown ?
DATA
```

Expect `first-pass` and `rework` of 1/2 each. Ticket 3 remains unknown. `unknown:no-reliable-ledger` means the example has no independent list of expected calls. Replaying events alone cannot supply it.

For authorized real reads, run `bash /path/to/iloop/scripts/metrics.sh select example.org/team/project 1 2` in the target checkout. Replace the path, origin and issue numbers. Save stdout explicitly, inspect the numeric references with `issue get N --strict`, and add dated facts before marking QA history complete. Keep the `history` header. Use the same `report` arguments with `< snapshot.txt` to recalculate offline. See [input fields, denominators and comparison](references/window-metrics.md).

In builds with #123, use `metrics.sh timeline HOST/OWNER/REPO N` for an authorized, read-only history of one or more issues. Check the delivery evidence for each closure, including after a reopen. Net stage time requires a complete record of waits and blocks. Try the [offline example and review steps](references/window-metrics.md#timeline) without platform access.

### Match a closure to a QA round

In builds with #132, start each formal QA comment with `<!-- iloop-qa v1 N ROUND VERDICT SHA -->`. Count rounds from 1 across the life of the issue. Use `pass`, `fail` or `unknown` and the full tested commit. After verifying the PR/MR, start a separate delivery comment with `<!-- iloop-delivery v1 N ROUND QA_ID SHA HOST/OWNER/REPO PR BASE HEAD -->`. Use the passing comment’s numeric ID and the same commit. Check the posted evidence before closing. Other links can stay in the body.

Run `timeline` and replay its output with `report`. Trace `16 delivery` from the closure ID to the two comments and the PR. A later merge alone proves no ordering. Keep old comments intact. See the [two sample comments](references/integration.md#delivery-declarations) and [offline example with two PR links](references/window-metrics.md#delivery-replay).

## Coordinate a claim

The current source uses a fresh anonymous ID for each claim. The platform still shows its own author. Check `issue claim 42 get` for occupancy. Skip claimed issues and leave disputed or stale claims for human review.

In builds with #121, stop parsing stdout for receipts. The examples below **write to the platform**. Use them only in an authorized Bash workflow after starting the worktree. Reuse the `task` function above, change 42 and the role as needed, and keep tracing off. The redirection order connects private fd 4 to the capture pipe before discarding ordinary stdout. Keep fd 3 for events.

```bash
set +x
unset ref
claim_rc=0
ref=$(ILOOP_CLAIM_FD=4 task --role developer issue claim 42 claim 4>&1 >/dev/null) || claim_rc=$?
```

Keep `ref` private in the current task across shells, roles and resume. If `claim_rc` is nonzero or `ref` is missing, stop and inspect the issue. Preserve any receipt. The claim may already be active. Never claim again to retrieve a receipt. After independently confirming authority to release, pass the original receipt only to this call. Valid earlier v1 receipts still work.

```bash
ILOOP_CLAIM_REF="${ref:?}" task --role reviewer issue claim 42 release && unset ref
```

Check the label and each audit comment independently. Confirm the issue, action and anonymous ID. Missing receipts, conflicting records or partial history block automatic removal. Never rebuild a receipt from public comments. See [receipt checks and recovery](references/runtime-output.md#claim-receipts).

## Third-party Issue intake

Both `/iloop <N>` and the confirmed target from bare `/iloop` check whether the
Issue needs intake. External or unknown-origin Issues without valid intake
records go to the Planner, who verifies the report before changing labels:

1. Read the body, comments, provenance, and existing stage evidence. Investigate
   reproduction and root cause for bugs, or the scenario and scope for requests.
   Record facts, hypotheses, and unknowns; pause when information is insufficient.
2. Record findings in the original Issue, then minimally correct priority and
   stage labels within role permissions. Preserve unrelated labels, valid stage
   progress, retry counts, and claim history; reread to verify the changes.
3. Resume normal RIPER dispatch. Reuse valid intake findings and revisit only
   material changes; intake does not replace the specification or frozen plan.

`issue get <N> --strict` stops when a body or comment CLI call fails. It does
not certify pagination completeness or semantic accuracy. See the
[intake protocol](references/issue-intake.md) and [record template](templates/intake.md).

Support intake distinguishes questions, configuration/documentation problems, bugs,
and feature requests. It can answer, wait for information, link a duplicate,
record a maintainer decline, enter engineering, or associate a contribution.
Support completion is not engineering verification; support closure requires the
specific maintainer authorization described in the intake protocol.

Use `/iloop pr N` or `/iloop mr N` for an external contribution. All three roles
can read it with `integration pr-view N`; GitHub requests expanded metadata,
while GitLab/tea native output may require additional evidence before proceeding.
The [contribution protocol](references/contribution-intake.md) covers requirement
association, author-preserving reuse, fresh acceptance, and avoiding duplicate
PR delivery. This is a maintainer-invoked workflow, not a background support bot.

## Runtime feedback

Permission refusals, workspace guard failures, and missing stage evidence first
trigger task correction. `scripts/feedback.sh draft` produces a limited-field,
offline draft; it does not write files or submit a report. Before writing to the
maintainer repository, the Agent must redact the content, check duplicates, and
obtain authorization for that write.

`scripts/feedback.sh add|list|show|dismiss|reported` manages a local,
correction-only queue at `~/.agents/iloop-feedback/entries/` (override with
`ILOOP_FEEDBACK_DIR`). It stores bugs, protocol errors, misleading documentation,
and incorrect behavior; feature suggestions are outside this queue. Queue
commands stay offline and do not submit reports. Dismissed entries are terminal;
reported entries retain their Issue URL. Pending entries are presented at loop
completion or buffer suspend / exit, with per-entry review and authorization
before upstream writes. This user-data queue is separate from runtime event logs
and survives Skill upgrades.

Positive results include successful interception, safe recovery, regression
fixes, and corrected false positives. A published fix stays “awaiting observation”
until later runtime evidence supports verification. Feedback does not replace
product acceptance or automatically consume QA retries. See the
[feedback protocol](references/feedback-loop.md).

## Integration and releases

QA PASS → `riper-verified` → push and verify PR delivery → record evidence →
close the Issue and release its claim. Acceptance, PR delivery, upstream merge,
and publication are separate milestones. Offline or local-only merges keep the
Issue open. Workspace cleanup requires confirmed upstream integration.

PR merging and stable publication require separate authorization. A complete
stable publication includes both a new tag and a matching GitHub Release, after
the full test suite passes. See the [integration contract](references/integration.md).

## Install the latest stable release

Give a Git-capable Agent this single instruction:

> Install the latest `iloop` Skill from `https://github.com/askdaddy/Git-Issue-Loop-Skill.git` into `~/.agents/skills/iloop`. Safely update an existing installation only when it is from the same repository and has no local changes; otherwise stop and report the conflict. Verify `SKILL.md` after installation.

“Latest” means the highest stable `vX.Y.Z` Git tag. It never means tracking
`main` or installing an alpha, beta, or release candidate. The Agent should
report the resolved tag and commit SHA after a successful installation.

The full staging, validation, backup, update, and rollback protocol is in
[INSTALL.md](INSTALL.md). Its machine-readable counterpart is
[skill-manifest.json](skill-manifest.json). Same-origin updates rename the
previous install to `~/.agents/backups/iloop.backup-<timestamp>` (outside
`skills/`; a hidden prefix under `skills/` is not enough, because some Agent
hosts still scan dot directories and register a second `/iloop`). Staging
clones to `${TMPDIR:-/tmp}/iloop.staging-<id>`. Same-origin updates clone
staging first, then follow that staging `INSTALL.md` / `skill-manifest.json`
for backup, switch, verification, and keeping only the most recent
`iloop.backup-*` after the new install passes verification.

> A stable `vX.Y.Z` tag must be published before latest-release installation is
> available. A compliant Agent fails closed when no stable tag exists; it must
> not fall back to `main`.

## Get started

1. Refresh the Agent host so that it discovers `~/.agents/skills/iloop`.
2. Open the target Git repository and run the environment check from that
   repository root:

   ```bash
   ~/.agents/skills/iloop/scripts/git-ops.sh doctor
   ```

3. Complete any reported CLI installation or authentication step yourself; do
   not put tokens in the repository or ask an Agent to enter credentials.
4. Start the workflow with `/iloop`. With no arguments it auto-picks the single
   most actionable open issue and reports the candidate list for your
   confirmation first. You can also pass an issue number, hand it a plain goal,
   or ask the Agent to only plan or only review.

Common invocations:

| Invocation | Behavior |
|---|---|
| `/iloop` | Present candidates and wait for confirmation; handle one Issue. |
| `/iloop #44` | Read the target, check intake, then resume the supported stage. |
| `/iloop Build X` | Draft a goal Issue and create it after confirmation. |
| `/iloop help` | Show usage and the installed version; stop without entering the loop or activating the buffer. |
| `/iloop docs` or `/iloop docs audit <scope>` | Report findings in chat. Skip the environment check for local audits. |
| `/iloop docs align D1` | Preview the selected repair. |
| `/iloop exit` | Leave the buffer explicitly and print a handoff summary; keep the Issue open and the claim held. |
| `Plan only; do not execute` | Stop after planning, within the requested scope. |
| `Use the decision architect to compare these options` | Select the named thinking method within the current stage and scope. |

Once in the buffer, answering a confirmation, adding scope, or asking a side
question does not exit; the reply resumes the suspended step. Only an explicit
exit or a new session leaves.

For an initial label setup in a repository, run:

```bash
~/.agents/skills/iloop/scripts/git-ops.sh labels init
```

For existing labels, `labels init` updates colors and descriptions on GitHub and
GitLab; the tea path skips existing labels. Doctor checks label names only, so
passing it does not establish that updates work. See the [CLI guide](references/cli-setup.md)
for glab 1.130.0 ID-based updates and failure diagnosis.

Free labels can be added with `issue label N add "area/cli"`. The wrapper checks
for an existing repository label and creates it only when missing, preserving
existing colors and descriptions. A failed list read does not trigger blind
creation; assignment success can still confirm that a label exists. Priority,
status, retry, and claim labels retain their dedicated operations. See the
[CLI guide](references/cli-setup.md#自由标签补建).

## Requirements

- Git and an Agent host that loads Skills from `~/.agents/skills/`.
- macOS, or Windows running the supplied shell script from Git Bash. Linux is
  not currently a supported runtime target.
- The official Issue CLI for the target remote: `gh` for GitHub, `glab` for
  GitLab, or `tea` for Gitea and Forgejo.
- An authenticated CLI account with permission to read and write Issues and
  labels.

See [references/cli-setup.md](references/cli-setup.md) for platform-specific
installation and authentication guidance.

## Project layout

```text
SKILL.md                 Skill contract and RIPER workflow
INSTALL.md               Agent-managed Git installation protocol
skill-manifest.json      Machine-readable installation contract
scripts/git-ops.sh       Platform routing, Issue operations, and safeguards
scripts/check-update.sh  Compares the installed Skill against the highest stable tag
scripts/feedback.sh      Offline drafts and the global correction-only feedback queue
scripts/metrics.sh       Read-only evidence selection and offline window metrics
scripts/host.sh          Optional per-task dispatch records, sealing and snapshot export
scripts/run.sh           Task binding, local summary rendering and event replay
scripts/claim-receipt.sh Task-scoped claim receipt verification
scripts/summary.sh       Comment reconciliation for authorized summaries
scripts/runtime-events.sh Opt-in NDJSON runtime events written to fd 3
scripts/integration.sh   Push, PR, Release, and cleanup operations loaded by git-ops.sh
roles/                   Planner, Developer, and Reviewer role instructions
templates/               Intake, spec, design, plan, verification-report, and run-summary templates
references/              CLI setup, intake, feedback, integration, runtime output, thinking methods, minimum-code ladder, Well-Docs
test/                    Shell invariant suites and human-reviewed protocol scenarios
CHANGELOG.md             Stable-release change history
docs/README.md           Documentation map, maintenance checks, and historical context
docs/issues/1/           Retained historical bootstrap records, not current rules
docs/issues/<N>/         New stage documents only when the remote Issue platform
                         is unavailable
```

## Project maintenance

This repository contains a static Skill and Bash scripts; it has no Node dependency
installation or build step. See [docs/README.md](docs/README.md) for the document
map, offline checks, live smoke prerequisites and historical records. Verify documentation,
script behavior, and release versions against their owning sources; historical
Issue plans are not current specifications.

Use `./scripts/git-ops.sh smoke read` to check Issue reads in an existing
repository. See the [sandbox guide](references/cli-setup.md#冒烟沙箱) for
cleanup permissions and inventory before running a write test.

## Stable releases

`main` is the development branch. Each stable release must use a new immutable
`vX.Y.Z` tag and a matching GitHub Release containing its change
notes. Pre-release tags use a SemVer suffix such as `-beta.1` and are skipped by
the default installer. Changes to the install protocol (`INSTALL.md` or
`skill-manifest.json` `installation`) must ship in a new stable `vX.Y.Z` tag.

For the normative workflow rules, see [SKILL.md](SKILL.md). For the Chinese
version of this introduction, see [README_CN.md](README_CN.md). Stable release
history is recorded in [CHANGELOG.md](CHANGELOG.md).

## Safe label repair

Label-writing `issue priority`, `issue status` and `issue retry incr/reset`
require positive Issue identity from the official CLI. PRs and unconfirmed
metadata are rejected before writes; unsupported older CLI formats fail closed.
Other Issue operations do not yet share this type check.

In builds containing #112 (after v0.6.24), a normal priority or status
change checks for conflicts before adding the target. It then rereads the
labels and reports success only when the canonical target is the sole
member of its family. Even a successful CLI write can fail this last check.

If the final read fails, stop dispatch. Run
`./scripts/git-ops.sh --role planner issue get N --strict` with the actual
Issue number and your current role. Check the labels and latest claim
comment before deciding what to do. A failed command may have changed the
Issue. Avoid automatic retries and rollbacks. See the
[event outcomes](references/runtime-output.md#label-results).

For an explicitly justified repair, use `--role planner issue priority N none`,
or `--role <role> issue status N none`. Status clearing is limited to states
that role may set; mixed unauthorized states reject the entire clear. These
commands preserve unrelated labels and verify removal by rereading. Missing
roles, failed reads/removals and remaining family labels cannot report success.
They do not clear claims/retries, bypass intake/terminal protections, or repair
historical PR labels. There is no cross-request transaction guarantee.
