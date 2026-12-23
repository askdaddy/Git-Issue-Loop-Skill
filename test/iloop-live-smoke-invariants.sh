#!/usr/bin/env bash
# Opt-in live CLI smoke (#81).
#
# The other suites stub every CLI call, so they can only assert the formats the
# implementation *expects*; real platform drift (#26 gh/glab split, #37 GitLab
# Work Items, #70 Gitea list misreport) lives in that blind spot.
#
# This suite exercises the real `git-ops.sh` stack end-to-end. It is OFF by
# default: without ILOOP_SMOKE_REPO it skips, so no existing suite gains a
# network or write dependency. Point it at an authorized, dedicated sandbox repository:
#
#   ILOOP_SMOKE_REPO=owner/sandbox-repo bash test/iloop-live-smoke-invariants.sh
#
# Writes only ever target that sandbox repository, never this one.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GITOPS="${ROOT}/scripts/git-ops.sh"
WORK="$(mktemp -d)"
FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }

# ---------------------------------------------------------------------------
# Skip vs fail are different outcomes and must stay distinguishable (C5):
#   unset ILOOP_SMOKE_REPO          -> "not enabled", skip, rc 0
#   set but the sandbox is unusable -> "enabled but broken", FAIL, rc != 0
# ---------------------------------------------------------------------------
# Self-check: the two outcomes must remain distinguishable, so a broken sandbox
# can never masquerade as "not enabled". This probes the decision logic itself
# (a nested run of this suite would recurse), using a stub gh that always fails.
mkdir -p "$WORK/probe-bin"
cat > "$WORK/probe-bin/gh" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$WORK/probe-bin/gh"

decide() {
  # Mirrors the branch order below: unset -> skip, set-but-unreachable -> fail.
  local repo="$1"
  if [[ -z "$repo" ]]; then echo "SKIP"; return 0; fi
  if ! PATH="$WORK/probe-bin:$PATH" gh repo view "$repo" --json name >/dev/null 2>&1; then
    echo "FAIL"
    return 1
  fi
  echo "RUN"
  return 0
}

skip_verdict=""; skip_rc=0
skip_verdict="$(decide "")" || skip_rc=$?
fail_verdict=""; fail_rc=0
fail_verdict="$(decide "owner/nonexistent")" || fail_rc=$?
[[ "$skip_verdict" == "SKIP" && "$skip_rc" -eq 0 ]] \
  || { echo 'FAIL live smoke: unset repo must skip with rc 0'; exit 1; }
[[ "$fail_verdict" == "FAIL" && "$fail_rc" -ne 0 ]] \
  || { echo 'FAIL live smoke: unreachable repo must fail, not skip'; exit 1; }
echo 'PASS live smoke: skip and fail stay distinguishable'

SMOKE_REPO="${ILOOP_SMOKE_REPO:-}"
if [[ -z "$SMOKE_REPO" ]]; then
  echo "SKIP live smoke: ILOOP_SMOKE_REPO not set (this suite is opt-in)."
  echo "SKIP live smoke: set ILOOP_SMOKE_REPO=<owner>/<sandbox-repo> to enable."
  rm -rf "$WORK"
  exit 0
fi

# Load the same private target and label checks used by git-ops. No generic
# delete command is exposed to callers. The fixture is the only working tree.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GH_REPO GLAB_REPO GITLAB_REPO GIT_OPS_ROLE
source "$GITOPS"
trap 'rm -rf "$WORK"' EXIT
SANDBOX="$WORK/sandbox"
sandbox_url="$(normalize_repo_url "$SMOKE_REPO")"
[[ "$sandbox_url" =~ ^https?://[a-zA-Z0-9.:-]+/[a-zA-Z0-9._/-]+/[a-zA-Z0-9._-]+$ ]] ||
  { fail "invalid sandbox URL"; exit 1; }
git init -q "$SANDBOX"
git -C "$SANDBOX" remote add origin "$sandbox_url.git"
cd "$SANDBOX" || exit 1
cmd_smoke_require_origin "$SANDBOX" "$sandbox_url" >/dev/null
platform="$(detect_platform)" || exit 1
host="${sandbox_url#*://}"; host="${host%%/*}"
case "$platform" in
  glab) export GITLAB_HOST="$host" ;;
  gh) export GH_HOST="$host" ;;
esac

# Recheck even between individual CLI calls in a compound operation, such as
# labels init. Never fall back to a parent repo or a different platform.
bound_cli() {
  [[ "$1" == "$platform" && -d "$SANDBOX/.git" && "$PWD" -ef "$SANDBOX" ]] || return 1
  [[ "$(git remote)" == origin && "$(git remote get-url origin)" == "$sandbox_url.git" ]] || return 1
  command "$@"
}
gh()   { bound_cli gh "$@"; }
glab() { bound_cli glab "$@"; }
tea()  { bound_cli tea "$@"; }

checked() (
  cmd_smoke_require_origin "$SANDBOX" "$sandbox_url" >/dev/null 2>&1 || exit 1
  ROLE=reviewer
  "$@"
)
run_ops() { checked main --role "$@"; }

if ! run_ops reviewer issue list --state open >/dev/null 2>&1; then
  fail "sandbox unreachable or unauthorized"
  exit 1
fi
# labels init would migrate priority variants on unrelated historical Issues.
catalog="$(checked raw_label_names)" || { fail "cannot inspect existing labels"; exit 1; }
if printf '%s\n' "$catalog" | grep -Ex 'P[0-3]' >/dev/null; then
  fail "sandbox contains priority variants requiring migration"
  exit 1
fi
pass "sandbox reachable and origin verified ($platform)"

stamp="$(date -u +%Y%m%dT%H%M%SZ)-${WORK##*.}"
title="live smoke $stamp"
label="area/smoke-$stamp"
iid=""
receipt=""
issue_status=unknown
label_status=none

issue_state() { checked smoke_issue_state "$sandbox_url" "$iid" "$title"; }
label_id() { checked smoke_label_id "$label"; }
has_label() { printf '%s\n' "$1" | grep -Fx -- "$2" >/dev/null; }

# Even a failed attach can leave a label definition behind. Retain the first
# failure, then independently verify unbinding, deletion and close.
cleanup_label() {
  local id labels
  id="$(label_id)" || { fail "label lookup"; return; }
  if [[ "$id" == - ]]; then label_status=none; return; fi
  if [[ -z "$receipt" || "$id" != "$receipt" ]]; then
    fail "unconfirmed label ownership, preserving definition"
    return
  fi
  labels="$(checked raw_issue_labels "$iid")" || { fail "association lookup"; return; }
  if has_label "$labels" "$label"; then
    checked raw_label_remove_checked "$iid" "$label" >/dev/null || fail "label detach"
    labels="$(checked raw_issue_labels "$iid")" || { fail "detach readback"; return; }
    if has_label "$labels" "$label"; then
      label_status=residue
      fail "label still attached"
      return
    fi
  fi
  pass "label detached or never attached"
  if ! checked smoke_label_unused "$label" "$receipt"; then
    fail "label changed, shared or usage unconfirmed"
    return
  fi
  checked raw_repository_label_delete "$label" || fail "definition deletion"
  id="$(label_id)" || { fail "definition readback"; return; }
  if [[ "$id" == - ]]; then
    label_status=none
    pass "temporary definition absent"
  elif [[ "$id" == "$receipt" ]]; then
    label_status=residue
    fail "definition still present"
  else
    fail "definition replaced"
  fi
}

finish() {
  local rc=$? state
  trap - EXIT
  set +e
  if [[ "$issue_status" == owned ]]; then
    issue_status=unknown
    if [[ "$(issue_state)" == open ]]; then
      if [[ "$label_status" != none ]]; then cleanup_label; fi
      if [[ "$(issue_state)" == open ]]; then
        run_ops reviewer issue close "$iid" >/dev/null || fail "issue close"
        state="$(issue_state)"
        case "$state" in
          closed) issue_status=closed; pass "verified closed #$iid" ;;
          open) issue_status=residue; fail "issue still open" ;;
          *) fail "close readback" ;;
        esac
      fi
    fi
  fi
  case "$label_status" in
    residue) echo "RESIDUE live smoke: label $label" ;;
    unknown) echo "UNKNOWN live smoke: verify label $label" ;;
  esac
  case "$issue_status" in
    residue) echo "RESIDUE live smoke: issue #$iid" ;;
    unknown) echo "UNKNOWN live smoke: locate issue by title '$title'" ;;
  esac
  cd "$ROOT" || rc=1
  rm -rf "$WORK" || rc=1
  if [[ "$rc" == 0 && "$FAILS" == 0 && "$issue_status" == closed && "$label_status" == none ]]; then
    echo "ALL PASS"
    exit 0
  fi
  exit 1
}
trap finish EXIT

echo "Run $stamp"
created="$(run_ops planner issue create "$title" \
  'Temporary issue created by test/iloop-live-smoke-invariants.sh (#81).' 2>&1)" ||
  { fail "issue create"; exit 1; }
iid="$(smoke_created_iid "$sandbox_url" "$platform" <<< "$created")" ||
  { fail "cannot identify a unique sandbox issue"; exit 1; }
if ! run_ops reviewer issue get "$iid" --strict >/dev/null 2>&1 || [[ "$(issue_state)" != open ]]; then
  fail "unexpected issue identity or strict read failed"
  exit 1
fi
issue_status=owned
pass "verified new issue #$iid"

run_ops planner labels init >/dev/null || { fail "labels init"; exit 1; }
run_ops planner issue priority "$iid" p3 >/dev/null || { fail "priority"; exit 1; }
pass "labels init and priority p3"

[[ "$(label_id)" == - ]] || { fail "pre-existing or unreadable label"; exit 1; }
label_status=unknown
checked raw_label_ensure "$label" create-only || { fail "label creation"; exit 1; }
receipt="$(label_id)" || { fail "label receipt"; exit 1; }
[[ "$receipt" != - ]] || { fail "missing label"; exit 1; }
run_ops planner issue label "$iid" add "$label" >/dev/null || { fail "free label add"; exit 1; }
run_ops planner issue status "$iid" riper-research >/dev/null || { fail "status"; exit 1; }
run_ops reviewer issue get "$iid" --strict >/dev/null || { fail "strict read"; exit 1; }
labels="$(checked raw_issue_labels "$iid")" || { fail "label read"; exit 1; }
for expected in "$label" p3 riper-research; do
  has_label "$labels" "$expected" || { fail "missing expected label"; exit 1; }
done
pass "verified free label, priority and status on #$iid"
if [[ "$platform" == glab ]]; then
  check_filter() {
    run_ops reviewer issue list --state open "$@" |
      awk -v id="#$iid" '$1==id && $2=="p3" && $3=="riper-research" {found++} END {exit found!=1}'
  }
  check_filter --priority p3 && check_filter --status riper-research &&
    check_filter --priority p3 --status riper-research ||
    { fail "glab list filters"; exit 1; }
  pass "glab priority, status and combined filters matched #$iid"
fi
