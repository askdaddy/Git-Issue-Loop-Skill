#!/usr/bin/env bash
# Black-box contract checks for Issue #14 (glab label removal silent failure).
# Stubs glab 1.118 behaviour — `issue view` prints lowercase `labels:`, unknown
# flags are rejected — and drives git-ops.sh inside a throwaway repo whose origin
# routes to glab. Removal must be issued as `glab issue update <N> --unlabel <l>`.
# Run from repository root: bash test/iloop-glab-label-remove-invariants.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GITOPS="${ROOT}/scripts/git-ops.sh"
FAILS=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }

# --- fixture: throwaway repo + stub glab ------------------------------------
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/proj"
git -C "$WORK/proj" init -q
git -C "$WORK/proj" remote add origin https://gitlab.com/o/r.git

cat > "$WORK/bin/glab" <<'STUB'
#!/usr/bin/env bash
# Known positive Issue metadata for #37; label-read failure modes remain independent.
if [[ "${1:-} ${2:-}" == "issue view" && " $* " == *".web_url"* ]]; then
  echo "$*" >> "${STUB_LOG:?}"
  printf '%s\n' issue
  exit 0
fi
# Stub of glab 1.118: records every call, mimics real output/flags.
echo "$*" >> "${STUB_LOG:?}"
if [[ "${1:-}" == "auth" ]]; then exit 0; fi
if [[ "${1:-} ${2:-}" == "issue view" ]]; then
  if [[ "$*" == *"__ILOOP_LABELS_OK__"* ]]; then
    awk 'END{print NR}' "$STUB_LOG.labels"
    cat "$STUB_LOG.labels"
    echo __ILOOP_LABELS_OK__
    exit 0
  fi
  printf 'title:\tstub issue\nstate:\topen\nauthor:\tstub_user\nlabels:\t%s\ncomments:\t0\nassignees:\t\n--\nstub body\n' "$(paste -sd, "$STUB_LOG.labels")"
  exit 0
fi
if [[ "${1:-} ${2:-}" != "issue update" ]]; then
  echo "Unknown command" >&2
  exit 1
fi
# issue update: only --label / --unlabel exist in 1.118 (verified against --help)
prev=""
for a in "$@"; do
  if [[ "$a" == "--remove-label" ]]; then
    echo "Unknown flag: --remove-label" >&2
    exit 1
  fi
  if [[ "$prev" == "--unlabel" && "$a" == "nonexistent" ]]; then
    echo "ERROR: label 'nonexistent' does not exist on this issue" >&2
    exit 1
  fi
  case "$prev" in
    --unlabel) grep -Fxv -- "$a" "$STUB_LOG.labels" > "$STUB_LOG.tmp" || true; mv "$STUB_LOG.tmp" "$STUB_LOG.labels" ;;
    --label) grep -Fxq -- "$a" "$STUB_LOG.labels" || echo "$a" >> "$STUB_LOG.labels" ;;
  esac
  prev="$a"
done
exit 0
STUB
chmod +x "$WORK/bin/glab"

# probe <args...>: run git-ops.sh with the stub on PATH inside the fixture repo.
# Sets RC / OUT / ERR / CALLS (recorded CLI invocations).
RC=0; OUT=""; ERR=""; CALLS=""
probe() {
  local log="$WORK/calls.log" errfile="$WORK/stderr"
  : > "$log"
  printf 'p1\nriper-research\nriper-plan\n' > "$log.labels"
  RC=0
  OUT="$( cd "$WORK/proj" && STUB_LOG="$log" PATH="$WORK/bin:$PATH" bash "$GITOPS" "$@" 2>"$errfile" )" || RC=$?
  ERR="$(cat "$errfile" 2>/dev/null || true)"
  CALLS="$log"
}

unlabel_set() { sed -n 's/.*--unlabel \([^ ]*\).*/\1/p' "$1" | sort | tr '\n' ' '; }
expected_set() { printf '%s\n' "$@" | sort | tr '\n' ' '; }

echo "=== step 1a: free-label removal uses official --unlabel (rc=0, no view parse) ==="
probe issue label 7 remove type/bug
if [[ "$RC" -eq 0 ]]; then pass "issue label remove exits 0 (rc=$RC)"; else fail "issue label remove rc=$RC, want 0"; fi
if [[ "$(unlabel_set "$CALLS")" == "type/bug " ]]; then
  pass "removal issued as: issue update 7 --unlabel type/bug"
else
  fail "unexpected unlabel set: '$(unlabel_set "$CALLS")'"
fi
if grep -q 'issue update 7 --unlabel type/bug' "$CALLS"; then
  pass "stub recorded the exact --unlabel invocation"
else
  fail "stub did not record 'issue update 7 --unlabel type/bug'"
fi
if grep -q 'issue view' "$CALLS"; then
  fail "removal path still calls 'issue view' (parse dependency left behind)"
else
  pass "removal path performs no 'issue view' call"
fi
if grep -q -- '--remove-label' "$CALLS"; then
  fail "removal path still uses the non-existent --remove-label flag"
else
  pass "no --remove-label flag reaches the CLI"
fi

echo "=== step 1b: removing a label that does not exist stays best-effort ==="
probe issue label 7 remove nonexistent
if [[ "$RC" -eq 0 ]]; then pass "missing label removal exits 0 (rc=$RC)"; else fail "missing label removal rc=$RC, want 0"; fi
if [[ -z "$ERR" || "$ERR" != *"ERROR"* ]]; then
  pass "no ERROR output on missing label"
else
  fail "ERROR surfaced on missing label: $ERR"
fi
if grep -q 'issue update 7 --unlabel nonexistent' "$CALLS"; then
  pass "missing label still issued via --unlabel (CLI-side error swallowed)"
else
  fail "missing label not issued via --unlabel"
fi

echo "=== step 1c: status exclusivity really removes the other 6 status labels ==="
probe issue status 7 riper-plan
if [[ "$RC" -eq 0 ]]; then pass "issue status exits 0 (rc=$RC)"; else fail "issue status rc=$RC, want 0"; fi
want_status="$(expected_set riper-blocked riper-execute riper-innovation riper-research riper-review riper-verified)"
got_status="$(unlabel_set "$CALLS")"
if [[ "$got_status" == "$want_status" ]]; then
  pass "6 exclusive unlabel calls for all non-target status labels"
else
  fail "status unlabel set: '$got_status', want '$want_status'"
fi
if grep -q 'issue update 7 --label riper-plan$' "$CALLS"; then
  pass "target status label added after cleanup"
else
  fail "target status label not added"
fi

echo "=== step 1d: priority exclusivity really removes the other 3 priority labels ==="
probe issue priority 7 p2
if [[ "$RC" -eq 0 ]]; then pass "issue priority exits 0 (rc=$RC)"; else fail "issue priority rc=$RC, want 0"; fi
want_prio="$(expected_set p0 p1 p3)"
got_prio="$(unlabel_set "$CALLS")"
if [[ "$got_prio" == "$want_prio" ]]; then
  pass "3 exclusive unlabel calls for all non-target priority labels"
else
  fail "priority unlabel set: '$got_prio', want '$want_prio'"
fi
if grep -q 'issue update 7 --label p2$' "$CALLS"; then
  pass "target priority label added after cleanup"
else
  fail "target priority label not added"
fi

echo "=== step 1e: structural evidence — broken removal pattern absent ==="
# cmd_issue_get still uses `glab issue view ... --comments` (unchanged). Since
# Issue #1 step 8, raw_issue_labels ALSO calls `glab issue view` to READ labels
# (lowercase `labels:` parse) for the retry counter — an approved read path, not
# the disproven removal-by-text-parse. So the brittle "exactly 1 occurrence"
# count is dropped; the removal contract is guarded by the --unlabel / no
# --remove-label / no uppercase-Labels:-parse assertions below.
# #44 shares the reader invocation across platforms. Assert observable calls,
# not the spelling of an internal function.
probe issue get 7 --strict
if [[ "$RC" -eq 0 ]] && grep -Fx 'issue view 7 --comments' "$CALLS" >/dev/null; then
  pass "cmd_issue_get still invokes glab issue view --comments"
else
  fail "cmd_issue_get lost its glab comment read"
fi
if grep -qE 'glab issue update.*--remove-label' "$GITOPS"; then
  fail "git-ops.sh still issues 'glab issue update ... --remove-label'"
else
  pass "no 'glab issue update ... --remove-label' left in git-ops.sh"
fi
# #14 disproved parsing the UPPERCASE `Labels:` line for removal. Lowercase
# `labels:` reading (raw_issue_labels, #1) is legitimate, so match uppercase only.
if grep -qE 's/\^Labels' "$GITOPS"; then
  fail "git-ops.sh still parses an uppercase 'Labels:' line (the disproven removal hack)"
else
  pass "no uppercase 'Labels:' text-parse left in git-ops.sh"
fi
if grep -q -- '--unlabel' "$GITOPS"; then
  pass "git-ops.sh uses the official --unlabel flag"
else
  fail "git-ops.sh does not use --unlabel"
fi

echo "=== out of scope: the --unlabel fix is in the committed blob ==="
# Not `grep -q`: under `set -o pipefail` it exits on first match, `git show` then dies
# of SIGPIPE and the pipeline reports 141, turning a match into a false negative.
if git -C "$ROOT" show HEAD:scripts/git-ops.sh | grep -- '--unlabel' >/dev/null; then
  pass "HEAD blob of git-ops.sh uses the official --unlabel flag"
else
  fail "HEAD blob of git-ops.sh does not use --unlabel"
fi

if [[ "$FAILS" -ne 0 ]]; then
  echo "RESULT FAIL count=$FAILS"
  exit 1
fi
echo "RESULT PASS count=0"
exit 0
