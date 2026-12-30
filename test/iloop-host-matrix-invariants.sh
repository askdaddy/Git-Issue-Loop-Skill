#!/usr/bin/env bash
# #122 Q3. Real host and reducer, disposable repositories and offline providers.
set -euo pipefail
unset PYTHONOPTIMIZE
cd "$(dirname "$0")/.."
python3 -u - <<'PY'
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path.cwd()
host = root / "scripts/host.sh"
metrics = root / "scripts/metrics.sh"
providers = {"gh": "github.com", "glab": "gitlab.example.com", "tea": "gitea.example.com"}
# Fixed independent manifest in the original sample order. Summary is a separate task.
common = [
    ("issue.priority", "planner", "issue priority 7 p1"),
    ("issue.status", "developer", "issue status 7 riper-review"),
    ("issue.comment", "developer", "issue comment 7 FAKE_PRIVATE"),
    ("guard", "reviewer", "guard reviewer 7"),
    ("issue.claim.get", "planner", "issue claim 7 get"),
    ("issue.claim.claim", "planner", "issue claim 7 claim"),
    ("issue.claim.release", "planner", "issue claim 7 release"),
    ("issue.retry.get", "reviewer", "issue retry 7 get"),
    ("issue.retry.incr", "reviewer", "issue retry 7 incr --expect 0"),
    ("issue.retry.reset", "reviewer", "issue retry 7 reset --confirm-reset 7"),
    ("integration.push", "reviewer", "integration push 7"),
    ("integration.pr-list", "reviewer", "integration pr-list 7 --base main"),
    ("integration.pr-create", "reviewer", "integration pr-create 7 FAKE_PRIVATE ../body --base main"),
    ("integration.pr-view", "reviewer", "integration pr-view 81"),
    ("issue.close", "reviewer", "issue close 7"),
]
summary = [("issue.summary", "developer", "issue summary 7 2 FAKE_PRIVATE")]
legacy = {"issue.priority", "issue.status", "issue.comment", "guard"}


def matrix(tool, entry):
    d = tmp / (tool + "-" + entry)
    repo = d / "repo"
    repo.mkdir(parents=True)
    env = dict(PATH=str(d)+os.pathsep+os.environ["PATH"], HOME=str(d), LC_ALL="C.UTF-8",
               GIT_EXE=shutil.which("git"), GIT_ALLOW_PROTOCOL="", GIT_CONFIG_NOSYSTEM="1",
               ILOOP_FIXTURE_DIR=str(d), PYTHONDONTWRITEBYTECODE="1")
    for cmd in [["init", "-q"], ["checkout", "-qb", "riper/7"],
                ["remote", "add", "origin", f"https://{providers[tool]}/o/r.git"],
                ["-c", "user.name=test", "-c", "user.email=test@example.invalid",
                 "commit", "--allow-empty", "-qm", "fixture"]]:
        subprocess.run(["git", *cmd], cwd=repo, env=env, check=True)
    shutil.copy(root / "test/fixtures/issue_target_cli.py", d)
    for name in providers:
        shutil.copyfile(root / "test/fixtures/runtime_cli.py", d / name)
        (d / name).chmod(0o755)
    (d / "git").write_text(r'''#!/bin/bash
case "$1" in
  ls-remote) printf '%s\t%s\n' "$("$GIT_EXE" rev-parse HEAD)" "$4"; exit 0 ;;
  push) echo '"push"' >> "$ILOOP_FIXTURE_DIR/trace"; exit 0 ;;
  fetch|pull|clone) exit 88 ;;
esac
exec "$GIT_EXE" "$@"
''')
    (d / "git").chmod(0o755)
    for name, value in dict(body="FAKE_PRIVATE", notes="[]", state="riper-plan\n", reads="0").items():
        (d / name).write_text(value)

    def run(*args, rc=0, data=None, **extra):
        cp = subprocess.run(["bash", *args], cwd=repo, env=dict(env, **extra), text=True,
                            capture_output=True, timeout=80, input=data)
        assert cp.returncode == rc, (tool, entry, args[-3:], cp.returncode, cp.stderr)
        return cp.stdout

    standard = entry == "standard"
    version = "v2" if standard else "v1"
    for name, actions in [("summary", summary), ("common", common)]:
        task = d / name
        ctx = run(host, "start", task, "7").strip()
        bound = ctx.split(":")[2]
        assert re.fullmatch(r"r-[0-9a-f]{32}", bound)
        expected = {}
        for index, (action, role, command) in enumerate(actions, 1):
            args = [host, "call", task, ctx, "--capture", entry, "--role", role, *command.split()]
            if action == "issue.claim.get":
                (d / "state").write_text("")
            if action == "integration.push":
                assert not (d / "state").read_text()
                (d / "state").write_text("riper-verified\n")
            if action == "issue.claim.claim":
                run("-c", 'exec 4>../private-ref; exec bash "$@"', "claim", *args, ILOOP_CLAIM_FD="4")
            elif action == "issue.claim.release":
                ref = (d / "private-ref").read_text().strip()
                assert re.fullmatch(r"v1:7:c-[0-9a-f]{32}:[0-9a-f]{40}", ref)
                run(*args, ILOOP_CLAIM_REF=ref)
            else:
                # Business refusals still complete. Direct summary needs context,
                # tea cannot certify a summary snapshot or a created PR's head.
                rc = int(tool == "tea" and action in ("issue.summary", "integration.pr-create"))
                if action == "issue.summary" and not standard:
                    rc = 2
                run(*args, rc=rc)
            expected[str(index)] = (action, role, standard or action in legacy)

        snapshot = run(host, "snapshot", task)
        assert not re.search(r"FAKE_PRIVATE|v1:7:|c-[0-9a-f]{32}|/", snapshot)
        header, *records = [line.split() for line in snapshot.splitlines()]
        n = len(actions)
        assert header[:2] == ["host", "v1"] and header[4:] == ["7", str(n)]
        rows = {(kind, slot): payload for kind, slot, *payload in records}
        supported = sum(enabled for _, _, enabled in expected.values())
        assert len(rows) == len(records) == n * 3 + supported
        stop = "9999-12-31T23:59:59Z"
        report = run(metrics, "host-report", "1971-01-01T00:00:00Z", stop, stop, data=snapshot).splitlines()
        for slot, (action, role, emit) in expected.items():
            key = (tool, entry, slot, action)
            dispatch = rows["dispatch", slot]
            assert dispatch[1:] == [entry, version, "7", action, role, "on", bound, "unknown"], key
            assert rows["started", slot] == header[2:5], key
            assert rows["finish", slot] == ["completed", "reliable"], key
            result = "unsupported excluded"
            if emit:
                event = rows["receipt", slot]
                assert event[:4] == [version, "7", action, role] and event[-1] >= dispatch[0], key
                assert event[5] == "unknown" and (event[4] == bound) == standard, key
                result = "matched correct" if standard else "matched unbound-v1"
            assert f"30 slot {slot} {entry} {version} on {result}" in report, (key, report)
        required = supported if standard else 0
        for metric, num, den in [("entry", n if standard else 0, n), ("enabled", supported, supported),
                                 ("delivery", supported, supported), ("attribution", required, required)]:
            ratio = f"{num}/{den}" if den else "unknown:no-eligible-calls"
            assert f"02 rate {metric} numerator={num} denominator={den} {ratio}" in report, (tool, entry, report)
        assert f"unsupported={n-supported} unknown-action=0" in report[1]
        assert report[1].endswith(f"unbound-v1={supported-required}")
        print("PASS", tool, entry, name, "receipts/top-level", f"{supported}/{n}")
    assert {json.loads(line)[0] for line in (d / "calls").read_text().splitlines()} == {tool}
    trace = list(map(json.loads, (d / "trace").read_text().splitlines()))
    assert all(trace.count(op) == 1 for op in ("push", "create", "close"))
    assert trace.count("comment") == 3 + int(standard and tool != "tea")


with TemporaryDirectory() as temp, ThreadPoolExecutor(2) as pool:
    tmp = Path(temp)
    jobs = [pool.submit(matrix, tool, entry) for tool in providers for entry in ("standard", "direct")]
    for job in jobs:
        job.result()
PY
