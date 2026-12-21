#!/usr/bin/env bash
# #99: isolate all forge calls, including the explicit create tests.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
unset PYTHONOPTIMIZE
python3 - "$ROOT" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
ops = root / "scripts/git-ops.sh"
hosts = {"gh": "github.com", "glab": "gitlab.com", "tea": "gitea.example.com"}
failures = []


def run(*args, mode="present", success=True):
    log.write_text("")
    env = dict(os.environ, PATH=str(bins)+os.pathsep+os.environ["PATH"], STUB_LOG=str(log),
               SMOKE_CASE=mode, ILOOP_SMOKE_REPO="tester/iloop-smoke-should-never-run")
    cp = subprocess.run(["bash", str(ops), "--role", "reviewer", "smoke", *args],
                        cwd=repo, env=env, text=True, capture_output=True, errors="replace", timeout=20)
    calls = [json.loads(line) for line in log.read_text().splitlines()]
    output = cp.stdout + cp.stderr
    assert "PRIVATE_FIXTURE_DATA" not in output, (args, output)
    assert (cp.returncode == 0) == success, (args, mode, cp.returncode, output)
    if args[:2] != ("sandbox", "create"):
        for call in calls:
            assert call[0] == tool
            assert call[1] in ("auth", "login", "api", "label", "labels", "issue", "issues", "repo", "repos")
            assert not set(call[1:]) & {"create", "delete", "edit", "update", "add", "remove", "comment",
                                       "close", "refresh", "token", "POST", "PUT", "PATCH", "DELETE"}, call
    return cp, calls


def reads():
    cp, calls = run("read")
    assert "PASS smoke read" in cp.stdout and "#7" in cp.stdout and "未初始化" in cp.stdout
    assert any("--comments" in c for c in calls)
    assert any("number,url" in c or "index,url" in c or ".web_url" in " ".join(c) for c in calls)
    assert any("labels" in c[2:] or "__ILOOP_LABELS_OK__" in " ".join(c) for c in calls)
    cp, calls = run("read", "31")
    assert "#31" in cp.stdout and any("31" in c and "--comments" in c for c in calls)
    for mode in ["empty", "bad-format", "list-error", "empty-body", "comment-error", "unauthorized"]:
        cp, _ = run("read", mode=mode, success=False)
        assert "PASS" not in cp.stdout
    if tool == "gh":
        for mode in ("pr", "labels-error"):
            run("read", mode=mode, success=False)
    for bad in ("-1", "01", "0", "not-a-number"):
        assert not run("read", bad, success=False)[1]


def inventory():
    cp, calls = run("sandbox", "list")
    assert cp.stdout.splitlines() == ["candidate\ttester/iloop-smoke-old", "marked\ttester/iloop-smoke-new"]
    if tool != "gh":
        assert any("--page" in c and "2" in c for c in calls)
    cp, _ = run("sandbox", "list", mode="page-error", success=False)
    assert not cp.stdout
    cp, _ = run("sandbox", "list", mode="empty")
    assert "未发现" in cp.stdout


def scopes():
    if tool != "gh":
        assert "不适用" in run("sandbox", "check")[0].stdout
        return
    for mode, status in [("present","present"), ("missing","missing"), ("unknown","unknown"),
                         ("scope-error","unknown")]:
        cp, _ = run("sandbox", "check", mode=mode)
        assert "delete_repo="+status in cp.stdout
        if status != "present":
            cp, calls = run("sandbox", "create", mode=mode, success=False)
            assert "delete_repo="+status in cp.stderr and "--allow-residue" in cp.stderr
            assert not cp.stdout and not any("create" in c for c in calls)


def creates():
    for mode in (["present", "missing", "unknown"] if tool == "gh" else ["present"]):
        extra = ["--allow-residue"] if mode != "present" else []
        cp, calls = run("sandbox", "create", "--name", "iloop-smoke-test", *extra, mode=mode)
        assert cp.stdout == "tester/iloop-smoke-test\n"
        writes = [i for i,c in enumerate(calls) if "create" in c]
        assert len(writes) == 1
        if tool == "gh":
            assert any("--include" in c for c in calls[:writes[0]])
            assert "delete_repo="+mode in cp.stderr


with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp)
    bins, log = repo / "bin", repo / "calls"
    bins.mkdir()
    for tool in hosts:
        shutil.copyfile(root / "test/fixtures/smoke_cli.py", bins/tool)
        (bins/tool).chmod(0o755)
    subprocess.run(["git", "init", "-q", tmp], check=True)
    for tool, host in hosts.items():
        subprocess.run(["git", "-C", tmp, "config", "remote.origin.url", f"https://{host}/org/project.git"], check=True)
        for case in (reads, inventory, scopes, creates):
            try:
                case()
            except AssertionError as exc:
                failures.append((tool, case.__name__, str(exc)))
            else:
                print("PASS", tool, case.__name__)
if failures:
    for failure in failures:
        print("FAIL", *failure)
    sys.exit(1)
PY
