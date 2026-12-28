#!/usr/bin/env bash
# #114: observe the CLI boundary, simulated storage and FD 3 independently.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_CLAIM_REF ILOOP_SMOKE_REPO ILOOP_EVENTS_FD
python3 -u - <<'PY'
import base64
import concurrent.futures
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path.cwd()
entry, ops = (str(root / "scripts" / name) for name in ["run.sh", "git-ops.sh"])
hosts = {"gh": "github.com", "glab": "gitlab.example.com", "tea": "gitea.example.com"}
name, email, host, path, branch = probes = (
    "QA-SYNTH-NAME", "qa-probe@example.invalid", "HOST-PROBE", "WORKTREE-PROBE", "BRANCH-PROBE")
variants = [v for s in probes for v in (s, base64.b64encode(s.encode()).decode(),
            s.encode().hex(), "".join(f"%{b:02X}" for b in s.encode()))]
forbidden = variants + ["FAKE_PRIVATE", "/home/private", "secret.invalid", "v1:7:"]
utc = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"
base = ["p1", "riper-plan", "riper-retry-1"]
claim = "riper-claimed"


def clean(text):
    return not any(word.lower() in text.lower() for word in forbidden)


assert len(variants) == 20 and all(not clean("audit "+sample) for sample in variants)


def suite(tool):
    with tempfile.TemporaryDirectory() as tmp:
        matrix(Path(tmp), tool)


def matrix(d, tool):
    repo = d / path
    repo.mkdir()
    env = dict(os.environ, ILOOP_FIXTURE_DIR=str(d), PYTHONDONTWRITEBYTECODE="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_EXE=shutil.which("git"),
               PATH=str(d)+os.pathsep+os.environ["PATH"], OLD="riper-plan", TARGET="issue", MODE="ok")
    remote = "https://"+hosts[tool]+"/o/r.git"

    def run(*args, **opts):
        return subprocess.run(args, cwd=repo, text=True, capture_output=True,
                              env=dict(env, **opts), timeout=60)

    def checked(*args):
        cp = run(*args)
        cp.check_returncode()
        return cp.stdout.strip()

    def stub(filename, code):
        (d/filename).write_text("#!/bin/bash\n"+code+"\n")
        (d/filename).chmod(0o755)

    shutil.copy(root/"test/fixtures/issue_target_cli.py", d)
    for cli in hosts:
        shutil.copyfile(root/"test/fixtures/runtime_cli.py", d/cli)
        (d/cli).chmod(0o755)
    stub("hostname", "echo "+host)
    checked("git", "init", "-q")
    checked("git", "checkout", "-qb", "team/"+branch)
    checked("git", "remote", "add", "origin", remote)
    checked("git", "config", "user.name", name)
    checked("git", "config", "user.email", email)
    checked("git", "commit", "-qm", "test", "--allow-empty")
    ctx = checked("bash", entry, "start", "7")
    resumed = checked("bash", entry, "resume", "7", ctx)
    assert resumed.split(":")[2] != ctx.split(":")[2] == resumed.split(":")[3]

    def reset(busy=False, history=()):
        (d/"state").write_text("".join(x+"\n" for x in base+([claim] if busy else [])))
        (d/"notes").write_text(json.dumps(history))
        (d/"added").unlink(missing_ok=True)

    def notes():
        return json.loads((d/"notes").read_text())

    def readback():
        text = checked("bash", ops, "--role", "reviewer", "issue", "get", "7", "--strict")
        assert text.endswith("\n".join(notes())), tool

    def records(file):
        return list(map(json.loads, (d/file).read_text().splitlines()))

    def invoke(action, status, mode="ok", ref=None, context=ctx, fd="on", safe="unknown",
               clock=utc, random=True):
        result, point, rc = status
        old = notes()
        before = (d/"state").read_text().splitlines()
        for file in ["calls", "changes", "trace", "events", "fault"]:
            (d/file).write_text("")
        (d/"reads").write_text("0")
        setup = {"on": 'exec 3>"$ILOOP_FIXTURE_DIR/events"', "off": "exec 3>&-",
                 "broken": "exec 3> >(exit 0); sleep 0.1"}
        flags = {} if fd == "off" else {"ILOOP_EVENTS_FD": "3"}
        if ref is not None:
            flags["ILOOP_CLAIM_REF"] = ref
        role = "developer" if action == "claim" else "reviewer"
        start = [entry, "--context", context] if context else [ops]
        cp = run("/bin/bash", "-c", setup[fd]+'; exec "$@"', "probe", "bash", *start,
                 "--role", role, "issue", "claim", "7", action, MODE=mode, **flags)
        calls, edits, trace, rows = map(records, ["calls", "changes", "trace", "events"])
        state = (d/"state").read_text().splitlines()
        diag = cp.stderr+re.sub("^claim_ref=.*$", "", cp.stdout, flags=re.M)
        evidence = (tool, action, mode, point, cp.returncode, diag, edits, trace, rows)
        assert cp.returncode == rc and calls and all(x[0] == tool for x in calls), evidence
        assert len(rows) == int(fd == "on" and bool(context)), evidence
        if rows:
            event, = rows
            assert (event["schema"], event["issue"], event["role"], event["action"]) == (
                "iloop.runtime.v2", "7", role, "issue.claim."+action), evidence
            assert (event["result"], event["checkpoint"], event["exit_code"]) == status, evidence
            assert event["run_id"] == context.split(":")[2], evidence
        assert all(clean(line) for line in cp.stdout.splitlines() if not line.startswith("claim_ref="))
        assert clean(diag+json.dumps(rows)+json.dumps(calls, ensure_ascii=False)), evidence
        assert not re.search(r"c-[0-9a-f]{32}", diag+json.dumps(rows)), evidence
        writing = point not in ("unchanged", "already-claimed", "association-unknown")
        posting = writing and point != "add-failed"
        expected = [["add" if action == "claim" else "remove", claim]] if writing else []
        assert edits == expected and trace.count("comment") == int(posting), evidence
        expected_state = before
        if writing and mode not in ("add-fail", "delete-fail", "unchanged"):
            expected_state = base+([claim] if action == "claim" else [])
        assert state == expected_state, evidence
        messages = [x for x in calls if x[1:3] in (
            ["issue", "comment"], ["issue", "note"], ["comments", "add"])]
        assert len(messages) == int(posting), evidence
        if not posting:
            if point == "add-failed":
                assert "退出码 7" in diag and "未发审计评论" in diag and records("fault"), evidence
            assert notes() == old and not re.search("^claim_ref=", cp.stdout, re.M), evidence
            if point == "already-claimed":
                assert "issue get 7 --strict" in diag and "不会抢占" in diag, evidence
            if point == "association-unknown":
                assert "未移除标签" in diag, evidence
            return
        body = messages[0][4 if tool == "tea" else 5]
        edit = next(i for i, x in enumerate(calls) if claim in x)
        assert edit < calls.index(messages[0]) and any(
            "labels" in " ".join(x) for x in calls[edit+1:calls.index(messages[0])]), evidence
        assert notes() == old+([] if mode == "audit-fail" else [body]), evidence
        observed = "claimed" if claim in state else "unclaimed"
        if mode in ("final-read-fail", "readback-fail"):
            observed = "unknown"
            assert records("fault"), evidence
        uncertain = observed != ("claimed" if action == "claim" else "unclaimed")
        if rows:
            verification = "unknown" if observed == "unknown" else "mismatch" if uncertain else "confirmed"
            assert (event["verification"], event["observed"]) == (verification, observed), evidence
            assert event["side_effects"] == "remote-write", evidence
        verb = ("认领" if action == "claim" else "释放")+("（未确认）" if uncertain else "")
        token = ("c-[0-9a-f]{32}" if random else "unknown") if action == "claim" else (
            ref.split(":")[2] if ref else "unknown")
        match = re.fullmatch(f"RIPER {verb}：Issue #7\n\n- 动作：{action}\n- 时间戳（UTC）：({clock})"
                             f"\n- 分支：{safe}\n- 认领号：({token})\n- 标签：{observed}", body)
        assert match and clean(body), (evidence, body)
        if clock == utc:
            datetime.datetime.strptime(match[1], "%Y-%m-%dT%H:%M:%SZ")
        if point == "audit-failed":
            assert "退出码 11" in diag and "可能已落地" in diag and "claim_ref=" not in cp.stdout
        if uncertain or point == "audit-failed":
            assert "issue get 7 --strict" in diag and observed in diag and "已释放" not in diag, evidence
        if action == "claim" and not rc:
            receipt, = re.findall("^claim_ref=(.*)$", cp.stdout, re.M)
            if uncertain or not random or mode in ("gap", "no-id", "read-error"):
                assert receipt == "unknown", evidence
            else:
                assert re.fullmatch("v1:7:"+match[2]+":[0-9a-f]{40,64}", receipt), evidence
            return receipt
        return re.sub(utc, "UTC", json.dumps([calls, notes(), state, cp.stdout, cp.stderr], ensure_ascii=False))

    ok = ("success", "audited", 0)
    denial = ("denied", "already-claimed", 1)
    uncertain = ("partial", "removal-uncertain", 0)
    failed = ("partial", "audit-failed", 11)
    stop = ("failed", "association-unknown", 1)
    reset()
    a = invoke("claim", ok, context=None)
    invoke("claim", denial, context=None)
    assert len(notes()) == 1
    invoke("release", ok, ref=a, context=None)
    invoke("release", ("success", "unchanged", 0), context=None)
    assert len(notes()) == 2
    b = invoke("claim", ok, context=None)
    assert a.split(":")[2] != b.split(":")[2] and len(notes()) == 3
    invoke("release", ok, ref=b, context=None)
    assert len(notes()) == 4 and all(clean(x) for x in notes())
    readback()
    for action, mode, outcome, stored in [
        ("claim", "audit-fail", failed, 0), ("release", "audit-fail", failed, 0),
        ("claim", "receipt-lost", failed, 1), ("release", "delete-fail", uncertain, 1)]:
        reset(action == "release")
        invoke(action, outcome, mode, context=None)
        assert len(notes()) == stored
        readback()
    reset(True)
    invoke("release", ok)
    invoke("claim", ok)
    readback()
    print(tool, "baseline PASS 10 requests / 8 stored / 2 v2 events, 0 probe hits")

    # Retain evidence across processes, then challenge each input in isolation.
    reset()
    first = invoke("claim", ok, fd="off")
    invoke("claim", denial, context=resumed)
    invoke("release", ok, ref=first, context=resumed)
    current = invoke("claim", ok)
    assert first.split(":")[2] != current.split(":")[2]
    history = notes()
    for bad in (first, current.replace(":7:", ":8:"), current+"0", current.split(":")[2], "unknown"):
        invoke("release", stop, ref=bad)
    checked("git", "remote", "set-url", "origin", remote.replace("/r.git", "/other.git"))
    invoke("release", stop, ref=current)
    checked("git", "remote", "set-url", "origin", remote)
    for mode in ("read-error", "gap", "no-id"):
        invoke("release", stop, mode, ref=current)
        reset()
        invoke("claim", ok, mode)
        reset(True, history)
    for conflict in (history+[history[-1]], history[:-1]+[history[-1]+" edited"],
                     history+[history[0]], history+[history[1]], []):
        reset(True, conflict)
        invoke("release", stop, ref=current)
    reset(True, history)
    invoke("release", ok, ref=current, fd="broken")
    assert len(notes()) == 4
    readback()
    legacy = ["RIPER 认领：Issue #7\n"+" ".join(probes)]
    for mode, outcome in [("ok", ok), ("audit-fail", failed), ("receipt-lost", failed),
                          ("delete-fail", uncertain), ("readback-fail", uncertain)]:
        samples = []
        for fd in ["off", "on", "broken"]:
            reset(True, legacy)
            samples.append(invoke("release", outcome, mode, fd=fd))
        assert len(set(samples)) == 1, (tool, mode)
    reset(True, legacy)
    invoke("claim", denial)
    invoke("release", stop, ref=first)
    invoke("release", ok)
    readback()
    for mode in ("add-fail", "lost-response"):
        reset()
        invoke("claim", ("failed", "add-failed", 7), mode)
    for mode in ("unchanged", "final-read-fail"):
        reset()
        invoke("claim", ("partial", "claim-uncertain", 0), mode)
    for mode in ("receipt-lost", "audit-fail"):
        reset()
        invoke("claim", failed, mode)
    reset()
    stub("od", "exit 1")
    invoke("claim", ok, random=False)
    (d/"od").unlink()
    checked("git", "config", "--unset", "user.name")
    checked("git", "config", "--unset", "user.email")
    for target in (["checkout", "-qb", "riper/8"], ["checkout", "--detach", "-q"]):
        checked("git", *target)
        reset()
        invoke("claim", ok)
    checked("git", "checkout", "-qb", "riper/7")
    reset()
    stub("date", "exit 1")
    invoke("claim", ok, safe="riper/7", clock="unknown", context=None)
    (d/"date").unlink()
    reset()
    stub("git", 'if [[ "$*" == "rev-parse --show-toplevel" ]]; then exit 1; fi\nexec "$GIT_EXE" "$@"')
    invoke("claim", ok)
    print(tool, "PASS cross-run, stale/conflicting evidence, missing fields, faults and FD parity")


with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
    list(pool.map(suite, hosts))
PY
