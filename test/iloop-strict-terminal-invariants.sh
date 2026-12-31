#!/usr/bin/env bash
# #131 Q1: one terminal per top-level strict read, including provider failures.
set -euo pipefail
unset PYTHONOPTIMIZE
cd "$(dirname "$0")/.."
python3 -u - <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path.cwd()
host, entry, ops, metrics = (root/"scripts"/f"{name}.sh" for name in ("host", "run", "git-ops", "metrics"))
providers = {"gh": "github.com", "glab": "gitlab.com", "tea": "gitea.example.com"}
role = ["--role", "reviewer"]
get = ["issue", "get", "7"]
strict = [*get, "--strict"]
stop = "9999-12-31T23:59:59Z"
private = "PRIVATE_FIXTURE_DATA"


def run(*args, mode="ok", rc=0, data=None, events=False):
    log.write_text("")
    cmd = ["bash", *args]
    if events:  # Keep the fd 3 stream in memory, separate from provider output.
        cmd = ["bash", "-c", 'exec 3>&1; exec "$@" > business', "_", *cmd]
    cp = subprocess.run(cmd, cwd=repo, text=True, capture_output=True, input=data, timeout=30,
                        env=dict(env, SMOKE_CASE=mode, ILOOP_EVENTS_FD="3" if events else ""))
    assert cp.returncode == rc, (tool, mode, args[-3:], cp.returncode, cp.stderr)
    if events:
        assert private not in cp.stdout and str(repo) not in cp.stdout
    return cp


with TemporaryDirectory() as tmp:
    repo = Path(tmp)
    log = repo/"calls"
    env = dict(HOME=tmp, PATH=tmp+os.pathsep+os.environ["PATH"], STUB_LOG=str(log),
               GIT_ALLOW_PROTOCOL="", GIT_CONFIG_NOSYSTEM="1", PYTHONDONTWRITEBYTECODE="1")
    subprocess.run(["git", "init", "-q"], cwd=repo, env=env, check=True)
    (repo/"fixture").mkdir()
    for name in providers:
        stub = repo/"fixture"/name
        shutil.copyfile(root/"test/fixtures/smoke_cli.py", stub)
        stub.chmod(0o755)
        (repo/name).write_text(r'''#!/bin/bash
case "$SMOKE_CASE:$*" in
  "body-error:issue view 7"|"body-error:issues 7 --repo org/project")
    echo body >> "$STUB_LOG"; echo PRIVATE_FIXTURE_DATA >&2; exit 41 ;;
esac
exec "$HOME/fixture/${0##*/}" "$@"
''')
        (repo/name).chmod(0o755)
    for tool, domain in providers.items():
        subprocess.run(["git", "config", "remote.origin.url", f"https://{domain}/org/project.git"],
                       cwd=repo, env=env, check=True)
        task = repo/("task-"+tool)
        ctx = run(host, "start", task, "7").stdout.strip()
        bound = [entry, "--context", ctx, *role]
        invoke = [host, "call", task, ctx, "--capture"]
        for mode, rc in [("present", 0), ("body-error", 1), ("comment-error", 1)]:
            plain = run(ops, *role, *strict, mode=mode, rc=rc)
            trace = log.read_text()
            assert trace.count("--comments") == (mode != "body-error")
            assert private in (plain.stderr if rc else plain.stdout)
            raw = run(*bound, *strict, mode=mode, rc=rc, events=True)
            assert log.read_text() == trace
            assert ((repo/"business").read_text(), raw.stderr) == (plain.stdout, plain.stderr)
            event, = map(json.loads, raw.stdout.splitlines())
            assert event["schema"] == "iloop.runtime.v2" and event["action"] == "issue.get.strict"
            assert event["exit_code"] == rc and event["result"] == ("failed" if rc else "success")
            assert event["checkpoint"] == ("query-failed" if rc else "read") and event["side_effects"] == "none"
            observed = run(*invoke, "standard", *role, *strict, mode=mode, rc=rc)
            assert (observed.stdout, observed.stderr, log.read_text()) == (plain.stdout, plain.stderr, trace)

        assert not run(*bound, *get, mode="comment-error", events=True).stdout
        assert not run(ops, *role, *strict, events=True).stdout
        assert not run(*bound, *strict, "extra", rc=1, events=True).stdout and not log.read_text()
        assert not run(*bound, "smoke", "read", "7", events=True).stdout
        assert "--comments" in log.read_text()
        run(*invoke, "direct", *role, *strict)
        run(*invoke, "standard", *role, *get)
        snapshot = run(host, "snapshot", task, "--results").stdout
        report = run(metrics, "host-report", "1971-01-01T00:00:00Z", stop, stop, data=snapshot).stdout
        assert private not in snapshot+report and "iloop.runtime" not in snapshot
        assert "06 action issue.get.strict registered=3 supported=3 enabled=3 expected=3 matched=3 attributed=3" in report
        assert "06 action issue.get registered=2 supported=0" in report and report.count("unsupported excluded") == 2
        assert "duplicates=0" in next(row for row in report.splitlines() if row.startswith("07 "))
        for n, result in enumerate(["success", "failed", "failed"], 1):
            assert f"33 command {n} issue.get.strict {result} process_exit_code={int(n>1)} " in report
        print("PASS", tool, "strict success/body/comment failure, stream parity, exclusions, redaction and results")
PY
