#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/scripts/git-ops.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export REAL_GIT="$(command -v git)" CALLS="$W/calls" NOTES="$W/notes"
unset PYTHONOPTIMIZE ILOOP_CONTEXT ILOOP_EVENTS_FD GH_REPO GITLAB_REPO GIT_OPS_ROLE
export G W PR_CLI="$ROOT/test/fixtures/integration_cli.py" GIT_ALLOW_PROTOCOL=file
mkdir "$W/bin"
cat > "$W/bin/git" <<'STUB'
#!/usr/bin/env bash
case "$1" in
 ls-remote)
  printf 'git %s\n' "$*" >> "$CALLS"
  [[ "${REMOTE_FAIL:-0}" == 0 ]] || exit 1
  case "$*" in
   *refs/tags*) [[ "${MISSING_TAG:-0}" == 0 ]] || exit 2; printf '%s\trefs/tags/v9.9.9\n' "${TAG_SHA:-$SHA}"; [[ "${ANNOTATED:-0}" == 0 ]] || printf '%s\trefs/tags/v9.9.9^{}\n' "$SHA" ;;
   *refs/heads*)
     ref=""
     for a in "$@"; do case "$a" in refs/heads/*) ref="$a" ;; esac; done
     [[ -n "$ref" ]] || ref=refs/heads/main
     if [[ -n "${CASE_DIR:-}" && "$ref" == refs/heads/riper/25 ]]; then
       echo ref >> "$CASE_DIR/trace"
       if [[ "$FAULT" == read-fail && -f "$CASE_DIR/pushed" ]]; then echo PRIVATE_CREDENTIAL >&2; exit 9; fi
       if [[ "$FAULT" == wrong-ref ]]; then ref=refs/heads/riper/26; fi
       if [[ ! -s "$CASE_DIR/ref" ]]; then exit 2; fi
       printf '%s\t%s\n' "$(cat "$CASE_DIR/ref")" "$ref"
       exit 0
     fi
     case "$ref" in
       refs/heads/main|refs/heads/2026|refs/heads/riper/25) printf '%s\t%s\n' "${REMOTE_SHA:-$SHA}" "$ref" ;;
       *) exit 2 ;;
     esac
     ;;
  esac; exit 0 ;;
 push)
   printf 'git %s\n' "$*" >> "$CALLS"
   echo push >> "$CASE_DIR/trace"
   [[ "$*" == "push origin $SHA:refs/heads/riper/25" ]] || exit 13
   touch "$CASE_DIR/pushed"
   echo PRIVATE_CREDENTIAL >&2
   [[ "$FAULT" == silent ]] && exit 0
   printf '%s' "${3%%:*}" > "$CASE_DIR/ref"
   case "$FAULT" in
     lost) exit 11 ;;
     concurrent) printf '%040d' 1 > "$CASE_DIR/ref" ;;
     moved) "$REAL_GIT" remote set-url origin https://github.com/other/repo.git ;;
   esac
   exit 0 ;;
 fetch) [[ "${FETCH_FAIL:-0}" == 0 ]] || exit 1; exit 0 ;;
esac
exec "$REAL_GIT" "$@"
STUB
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$CALLS"
if [[ "$1" == pr ]]; then exec python3 "$PR_CLI" gh "$@"; fi
if [[ "$1 $2" == 'issue view' ]]; then printf '%s\n' riper-verified; fi
if [[ "$1 $2" == 'release create' ]]; then
 while [[ $# -gt 0 ]]; do if [[ "$1" == --notes-file ]]; then cp "$2" "$NOTES"; break; fi; shift; done
 [[ "${CREATE_FAIL:-0}" == 0 ]] || exit 1
fi
STUB
for c in glab tea; do
 cat > "$W/bin/$c" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >> "$CALLS"
if [[ "$1" == mr || "$1" == pulls ]]; then exec python3 "$PR_CLI" "${0##*/}" "$@"; fi
if [[ "$*" == 'login list' ]]; then printf 'fixture https://codeberg.org\n'; fi
if [[ "$*" == *'issue view'* ]]; then printf '__ILOOP_LABELS_OK__\nriper-verified\n'; fi
if [[ "$*" == *'issues '* ]]; then printf '{"labels":[{"name":"riper-verified"}]}\n'; fi
STUB
 chmod +x "$W/bin/$c"
done
chmod +x "$W/bin/git" "$W/bin/gh"
export PATH="$W/bin:$PATH"
git init -q "$W/repo"; cd "$W/repo"
git config user.name fixture; git config user.email fixture@example.invalid
git checkout -qb main
printf 'base\n' > file
printf '# Changelog\n\n## [9.9.9] - date\n\nExact release notes\n\n## [9.9.8]\nOld notes\n' > CHANGELOG.md
git add .; git commit -qm base
git remote add origin https://github.com/owner/repo.git
git update-ref refs/remotes/origin/main HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git checkout -qb riper/25
export SHA="$(git rev-parse HEAD)"
: > "$CALLS"
for role in planner developer; do
 if bash "$G" --role "$role" integration push 25 > /dev/null 2>&1; then exit 1; fi
done
if env -u GIT_OPS_ROLE bash "$G" integration push 25 > /dev/null 2>&1; then exit 1; fi
[[ ! -s "$CALLS" ]] || exit 1
echo 'PASS role refusal before writes'
printf PRIVATE_BODY > "$W/body"
python3 -u - <<'PY'
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess

root = Path(os.environ["W"])
sha = os.environ["SHA"]
hosts = {"gh": "github.com/owner/repo", "glab": "gitlab.com/group/owner/repo",
         "tea": "codeberg.org/owner/repo"}
print("gh/glab projections:", "jq" if shutil.which("jq") else "fixture")


def matrix(tool):
    repo = hosts[tool]
    d = root / tool
    checkout = shutil.copytree(root/"repo", d/"repo")
    ref, prs, calls, events, trace = (d/name for name in ("ref", "prs", "calls", "events", "trace"))
    env = dict(os.environ, REPO=repo, CASE_DIR=str(d), CALLS=str(calls), ILOOP_CONTEXT="v2:25:unknown:unknown")

    def git(*args):
        subprocess.run([env["REAL_GIT"], *args], cwd=checkout, env=env, check=True)

    git("remote", "set-url", "origin", f"https://{repo}.git")
    options = ("--source-branch", "--target-branch") if tool == "glab" else ("--head", "--base")
    family = {"gh": "gh pr", "glab": "glab mr", "tea": "tea pulls"}[tool]

    def invoke(action, mode="normal", collect="on", base="", role="reviewer"):
        case = tool, action, mode, collect, base, role
        for file in calls, trace, events:
            file.write_text("")
        for file in prs, d/"pushed":
            if file.exists():
                file.unlink()
        ref.write_text("" if action == "push" else sha)
        args = ["--role", role] if role else []
        args += ["integration", action, "7" if action == "pr-view" else "25"]
        if action == "pr-create":
            args += ["PRIVATE_TITLE", str(root/"body")]
        if base:
            args += ["--base", base]
        redir = '3<"$CASE_DIR/events"' if collect == "broken" else '3>"$CASE_DIR/events"'
        p = subprocess.run(["bash", "-c", 'exec bash "$G" "$@" '+redir, "_", *args],
                           cwd=checkout, env=dict(env, FAULT=mode, ILOOP_EVENTS_FD="" if collect == "off" else "3"),
                           capture_output=True, text=True, timeout=120)
        history = trace.read_text().splitlines()
        output = p.stdout + p.stderr
        assert "PRIVATE_" not in output + events.read_text(), case
        if collect == "on":
            event = json.loads(events.read_text())
            assert event["action"] == "integration."+action and event["exit_code"] == p.returncode, (case, event)
        else:
            assert not events.read_text(), case
            event = {}
        if role != "reviewer" or mode == "wrong-origin":
            assert p.returncode and not history and not prs.exists(), (case, history)
            assert event["write_exit_code"] == "unknown" and event["side_effects"] == "none", (case, event)
            if role != "reviewer":
                assert event["result"] == "denied", (case, event)
            return
        log = calls.read_text()
        target = base.split("/")[-1] or "main"
        route = f"{options[0]} riper/25 {options[1]} {target}"
        if base:
            assert "git ls-remote --exit-code origin refs/heads/"+target in log, case
        if action in ("pr-list", "pr-view"):
            assert p.returncode == 0 and history == [action[3:]], (case, history, p)
            assert event["side_effects"] == "none" and "write_exit_code" not in event, (case, event)
            if action == "pr-list":
                flags = "--all" if tool == "glab" else "--state all"
                assert family+" list "+flags in log and (tool == "tea" or route in log), (case, log)
            if action == "pr-view" and tool == "gh":
                assert "gh pr view 7 --json url,state,baseRefName,headRefName,headRefOid" in log
            return

        if action == "push":
            assert history == ["push", "ref"] and not prs.exists(), (case, history, p)
            assert "git push origin "+sha+":refs/heads/riper/25\n" in log, (case, log)
            assert ref.read_text() == {"silent":"", "concurrent":"0"*39+"1"}.get(mode, sha), case
            if mode == "moved":
                git("remote", "set-url", "origin", f"https://{repo}.git")
        else:
            assert family+" create "+route in log, (case, log)
            assert ref.read_text() == sha
            saved = json.loads(prs.read_text()) if prs.exists() else []
            assert len(saved) == (0 if mode == "silent" else 2 if mode in ("ambiguous", "gap") else 1), case
            reads = ["view"]
            if mode == "wrong-receipt":
                reads = []
            if mode in ("silent", "lost", "no-id", "ambiguous", "gap", "concurrent"):
                reads = ["list"] * (2 if tool == "glab" else 1)
                if tool != "tea" and mode in ("lost", "no-id", "concurrent"):
                    reads.append("view")
            assert history == ["ref", "create", *reads], (case, history, p)
            if saved:
                expected = {"wrong-sha": "e"*40, "missing-sha": ""}.get(mode, sha)
                if mode == "concurrent":
                    expected = "d"*40
                assert saved[0][5] == expected, (case, saved)
                assert saved[0][3:5] == ["elsewhere" if mode == "wrong-base" else target,
                                         "riper/26" if mode == "wrong-head" else "riper/25"], (case, saved)
        verification = "confirmed" if mode in ("normal", "lost", "no-id") else "mismatch"
        if (mode in ("read-fail", "ambiguous", "gap", "missing-sha", "moved") or
                (action == "pr-create" and tool == "tea" and mode != "wrong-receipt")):
            verification = "unknown"
        raw = 11 if mode == "lost" else 0
        rc = raw or int(verification != "confirmed")
        result = "success" if not rc else "failed" if raw and verification != "confirmed" else "partial"
        assert p.returncode == rc, (case, p, event)
        if rc:
            assert f"write_exit_code={raw} verification={verification}" in p.stderr, (case, p)
        if action == "pr-create":
            assert p.stdout.strip() == (saved[0][1] if verification == "confirmed" else ""), (case, p)
        if event:
            assert (event["verification"], event["write_exit_code"], event["result"]) == (
                verification, raw, result), (case, event)
            assert event["side_effects"] == ("remote-write" if verification == "confirmed" else "unknown"), (case, event)
            if action == "pr-create" and verification == "confirmed":
                assert event["pr"] == "7", (case, event)

    for action in ("push", "pr-create"):
        for mode in ("normal", "lost", "silent", "read-fail", "concurrent"):
            invoke(action, mode)
        for collect in ("off", "broken"):
            invoke(action, "lost", collect)
        for role in ("", "planner", "developer"):
            invoke(action, role=role)
        git("remote", "set-url", "--push", "origin", "https://github.com/other/repo.git")
        invoke(action, "wrong-origin")
        git("config", "--unset", "remote.origin.pushurl")
        print("PASS", tool, action, "single write, readback, faults, events and permission boundaries")
    for mode in ("wrong-ref", "moved"):
        invoke("push", mode)
    for mode in ("no-id", "ambiguous", "gap", "wrong-receipt", "wrong-number", "wrong-repo",
                 "wrong-base", "wrong-head", "wrong-sha", "missing-sha", "fork"):
        invoke("pr-create", mode)
    invoke("pr-list")
    invoke("pr-view")
    invoke("pr-list", base="2026")
    invoke("pr-create", base="2026")
    if tool == "gh":
        invoke("pr-create", base="origin/2026")
    print("PASS", tool, "PR identities, candidate and page checks, branch routing, read-only list/view")


with ThreadPoolExecutor(3) as pool:
    list(pool.map(matrix, hosts))
PY
for bad in missing bad..name riper/25; do
 if bash "$G" --role reviewer integration pr-create 25 'Title' "$W/body" --base "$bad" > /dev/null 2>&1; then exit 1; fi
done
if bash "$G" --role reviewer integration pr-list 25 --base missing > /dev/null 2>&1; then exit 1; fi
echo 'PASS missing/malformed/source base fail closed'
git remote set-url origin https://github.com/owner/repo.git
if REMOTE_SHA=bad bash "$G" --role reviewer integration pr-create 25 Title "$W/body" > /dev/null 2>&1; then exit 1; fi
if REMOTE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa bash "$G" --role reviewer integration pr-create 25 Title "$W/body" >/dev/null 2>&1; then exit 1; fi
printf dirty >> file
if bash "$G" --role reviewer integration push 25 > /dev/null 2>&1; then exit 1; fi
git restore file
git checkout -q main
if bash "$G" --role reviewer integration push 25 >/dev/null 2>&1; then exit 1; fi
git checkout -q riper/25
if grep -Eq '^(gh pr create|git push) ' "$CALLS"; then exit 1; fi
if bash "$G" --role reviewer integration release-create invalid "$SHA" > /dev/null 2>&1; then exit 1; fi
if MISSING_TAG=1 bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null 2>&1; then exit 1; fi
if TAG_SHA=bad bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null 2>&1; then exit 1; fi
if REMOTE_SHA=bad bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null 2>&1; then exit 1; fi
if ANNOTATED=1 bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null 2>&1; then exit 1; fi
if bash "$G" --role reviewer integration release-create v9.9.8 "$SHA" > /dev/null 2>&1; then exit 1; fi
bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null
[[ "$(cat "$NOTES")" == *'Exact release notes'* && "$(cat "$NOTES")" != *'Old notes'* ]]
[[ "$(cat "$CALLS")" == *'--verify-tag --target main --title v9.9.9 --notes-file'* ]]
if CREATE_FAIL=1 bash "$G" --role reviewer integration release-create v9.9.9 "$SHA" > /dev/null 2>&1; then exit 1; fi
[[ ! -e .git/refs/tags/v9.9.9 ]]
echo 'PASS PR SHA/dirty rejection; release tag/SHA/version checks, exact notes and failure preservation'
# Real local Git: independent target succeeds, conflict remains unresolved.
printf 'source\n' > file; git add file; git commit -qm source
git worktree add -q -b local-delivery "$W/local" main
cd "$W/local"
bash "$G" --role developer integration local 25 local-delivery > "$W/local-result"
[[ "$(git rev-list --parents -n1 HEAD | wc -w | tr -d ' ')" == 3 ]]
[[ "$(cat "$W/local-result")" == *'保持 open'* ]]
if bash "$G" --role reviewer integration local 25 local-delivery >/dev/null 2>&1; then exit 1; fi
cd "$W/repo"
git worktree add -q -b conflict-target "$W/conflict" main
cd "$W/conflict"
printf 'other\n' > file; git add file; git commit -qm other
if bash "$G" --role developer integration local 25 conflict-target > "$W/conflict-result" 2>&1; then exit 1; fi
[[ -f "$(git rev-parse --git-path MERGE_HEAD)" && "$(git diff --name-only --diff-filter=U)" == file ]]
cd "$W/repo"; git checkout -q main
if bash "$G" --role developer integration local 25 main >/dev/null 2>&1; then exit 1; fi
# Cleanup must not delete worktrees when fetch fails or branch is unmerged.
if FETCH_FAIL=1 bash "$G" --role reviewer workspace finish 25 > /dev/null 2>&1; then exit 1; fi
[[ -d "$W/repo" ]] && git show-ref --verify --quiet refs/heads/riper/25
if bash "$G" --role reviewer workspace finish 25 > /dev/null 2>&1; then exit 1; fi
git show-ref --verify --quiet refs/heads/riper/25
echo 'PASS real local no-ff merge, conflict preservation, default-target refusal and cleanup fail-closed'
echo 'RESULT PASS'
