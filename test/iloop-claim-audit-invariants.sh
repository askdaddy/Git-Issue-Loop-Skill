#!/usr/bin/env bash
# #114, #121: observe CLI calls, storage, FD 3 events and FD 4 receipts independently.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_CLAIM_REF ILOOP_SMOKE_REPO ILOOP_EVENTS_FD ILOOP_CLAIM_FD GH_REPO GITLAB_REPO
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
                              env=dict(env, **opts), timeout=120)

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
               clock=utc, random=True, channel="private", audit="confirmed", target="issue",
               same_repo=True):
        result, point, rc = status
        old = notes()
        before = (d/"state").read_text().splitlines()
        for file in ["calls", "changes", "trace", "events", "fault", "private"]:
            (d/file).write_text("")
        (d/"reads").write_text("0")
        setup = {"on": 'exec 3>"$ILOOP_FIXTURE_DIR/events"', "off": "exec 3>&-",
                 "broken": "exec 3> >(exit 0); sleep 0.1"}
        private = {"private": 'exec 4>"$ILOOP_FIXTURE_DIR/private"', "closed": "exec 4>&-",
                   "stdout": "exec 4>&1", "stderr": "exec 4>&2", "events": "exec 4>&3",
                   "broken": "exec 4> >(exit 0); sleep 0.1"}
        flags = {} if fd == "off" else {"ILOOP_EVENTS_FD": "3"}
        if channel != "unset":
            flags["ILOOP_CLAIM_FD"] = "4"
        if ref is not None:
            flags["ILOOP_CLAIM_REF"] = ref
        role = "developer" if action == "claim" else "reviewer"
        start = [entry, "--context", context] if context else [ops]
        command = setup[fd] + "; " + private.get(channel, private["private"]) + '; exec "$@"'
        cp = run("/bin/bash", "-c", command, "probe", "bash", *start, "--role", role,
                 "issue", "claim", "7", action, MODE=mode, TARGET=target, **flags)
        # Never print the captured audit, private channel or CLI streams on failure.
        diag = cp.stderr + cp.stdout
        public = diag + (d/"events").read_text()
        evidence = (tool, action, mode, point, cp.returncode, fd, channel)
        assert clean(public) and not re.search(r"c-[0-9a-f]{32}|RIPER |认领号：|时间戳（UTC）", public), evidence
        calls, edits, trace, rows = map(records, ["calls", "changes", "trace", "events"])
        state = (d/"state").read_text().splitlines()
        assert clean(json.dumps(calls, ensure_ascii=False)), evidence
        assert cp.returncode == rc and calls and all(x[0] == tool for x in calls), evidence
        assert len(rows) == int(fd == "on" and bool(context)), evidence
        writing = point not in ("unchanged", "already-claimed", "association-unknown", "requested")
        posting = writing and point != "add-failed"
        expected = [["add" if action == "claim" else "remove", claim]] if writing else []
        assert edits == expected and trace.count("comment") == int(posting), evidence
        expected_state = before
        if writing and mode not in ("add-fail", "delete-fail", "unchanged", "retained", "claim-race"):
            expected_state = base+([claim] if action == "claim" else [])
        assert state == expected_state, evidence
        messages = [x for x in calls if x[1:3] in (
            ["issue", "comment"], ["issue", "note"], ["comments", "add"])]
        assert len(messages) == int(posting), evidence
        observed = "claimed" if claim in state else "unclaimed"
        if mode in ("final-read-fail", "readback-fail"):
            observed = "unknown"
            assert records("fault"), evidence
        wanted = "claimed" if action == "claim" else "unclaimed"
        verification = "unknown" if observed == "unknown" else "confirmed" if observed == wanted else "mismatch"
        write_rc = 7 if mode in ("add-fail", "lost-response", "delete-fail", "delete-lost") else 0
        audit_rc = 11 if mode in ("audit-fail", "receipt-lost") else 0
        binding = "unknown"
        if action == "release" and writing:
            binding = "matched"
        elif posting and audit == "confirmed" and verification == "confirmed":
            binding = "available" if channel == "private" else "withheld"
        private_data = (d/"private").read_text()
        if binding != "available":
            assert not private_data, evidence
        if rows:
            event, = rows
            assert (event["schema"], event["issue"], event["role"], event["action"]) == (
                "iloop.runtime.v2", "7", role, "issue.claim."+action), evidence
            assert (event["result"], event["checkpoint"], event["exit_code"]) == status, evidence
            expected_run = context.split(":")[2] if same_repo else "unknown"
            assert event["run_id"] == expected_run, evidence
            assert event["write_exit_code"] == (write_rc if writing else "unknown"), evidence
            assert event["audit_exit_code"] == (audit_rc if posting else "unknown"), evidence
            assert event["audit_verification"] == (audit if posting else "unknown"), evidence
            assert event["claim_ref_state"] == binding, evidence
            if writing:
                assert (event["verification"], event["observed"]) == (verification, observed), evidence
                assert event["side_effects"] == ("unknown" if mode == "add-fail" else "remote-write"), evidence
            else:
                assert event["side_effects"] == "none", evidence
        if not posting:
            if point == "add-failed":
                assert "退出码 7" in diag and "未发审计评论" in diag and records("fault"), evidence
            assert notes() == old, evidence
            if point == "already-claimed":
                assert "issue get 7 --strict" in diag and "不会抢占" in diag, evidence
            if point == "association-unknown":
                assert "未移除标签" in diag, evidence
            return
        body = messages[0][4 if tool == "tea" else 5]
        edit = next(i for i, x in enumerate(calls) if claim in x)
        post = calls.index(messages[0])
        assert edit < post and any("labels" in " ".join(x) for x in calls[edit+1:post]), evidence
        assert "snapshot" in trace[trace.index("comment")+1:], evidence
        if action == "release":
            assert "snapshot" in trace[:trace.index("comment")], evidence
        added = [] if mode in ("audit-fail", "silent") else [body]
        if mode == "audit-race":
            added.append("RIPER 认领：Issue #7\n- 认领号：c-" + "0"*32)
        assert notes() == old+added, evidence
        first = wanted if mode == "claim-race" else observed
        verb = ("认领" if action == "claim" else "释放")+("（未确认）" if first != wanted else "")
        token = ("c-[0-9a-f]{32}" if random else "unknown") if action == "claim" else ref.split(":")[2]
        match = re.fullmatch(f"RIPER {verb}：Issue #7\n\n- 动作：{action}\n- 时间戳（UTC）：({clock})"
                             f"\n- 分支：{safe}\n- 认领号：({token})\n- 标签：{first}", body)
        assert match and clean(body), evidence
        if clock == utc:
            datetime.datetime.strptime(match[1], "%Y-%m-%dT%H:%M:%SZ")
        if rc:
            assert "issue get 7 --strict" in diag and observed in diag and "已释放" not in diag, evidence
            for field in [f"write_exit_code={write_rc}", f"audit_exit_code={audit_rc}",
                          f"audit_verification={audit}", f"claim_ref_state={binding}"]:
                assert field in diag, evidence
        if binding == "available":
            assert re.fullmatch("v1:7:"+match[2]+":[0-9a-f]{40,64}\n", private_data), evidence
            return private_data.strip()
        return re.sub(utc, "UTC", json.dumps([calls, notes(), state, cp.stdout, cp.stderr], ensure_ascii=False))

    ok = ("success", "audited", 0)
    denial = ("denied", "already-claimed", 1)
    failed = ("partial", "audit-failed", 11)
    uncertain = ("partial", "audit-uncertain", 1)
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
    print(tool, "PASS direct entry, idempotence and audit privacy")

    # Retain evidence across processes, then challenge each input in isolation.
    reset()
    first = invoke("claim", ok, fd="off")
    invoke("claim", denial, context=resumed)
    invoke("release", ok, ref=first, context=resumed)
    current = invoke("claim", ok)
    assert first.split(":")[2] != current.split(":")[2]
    history = notes()
    for bad in (None, first, current.replace(":7:", ":8:"), current+"0", current.split(":")[2], "unknown"):
        invoke("release", stop, ref=bad)
    checked("git", "remote", "set-url", "origin", remote.replace("/r.git", "/other.git"))
    # #122: changing the origin invalidates the scoped run as well as the claim.
    invoke("release", stop, ref=current, same_repo=False)
    checked("git", "remote", "set-url", "origin", remote)
    for mode in ("read-error", "gap", "no-id", "wrong-repo", "duplicate-id"):
        invoke("release", stop, mode, ref=current)
        reset(False, ["earlier"])
        invoke("claim", uncertain, mode, audit="unknown")
        reset(True, history)
    for conflict in (history+[history[-1]], history[:-1]+[history[-1]+" edited"],
                     history+[history[0]], history+[history[1]], []):
        reset(True, conflict)
        invoke("release", stop, ref=current)
    reset(True, history)
    invoke("release", ok, ref=current, fd="broken")
    assert len(notes()) == 4
    readback()
    reset(True, ["RIPER 认领：Issue #7\n"+" ".join(probes)])
    invoke("claim", denial)
    invoke("release", stop, ref=first)
    invoke("release", stop)
    readback()
    print(tool, "PASS cross-run, stale/conflicting evidence and incomplete reads")

    # A synthetic pre-#121 binding, independent of the new claim producer.
    token = "c-" + "1"*32
    original = ("RIPER 认领：Issue #7\n\n- 动作：claim\n- 时间戳（UTC）：2026-10-01T00:00:00Z"
                f"\n- 分支：unknown\n- 认领号：{token}\n- 标签：claimed")
    raw = f"{remote}\n7\n91\n{original}\n"
    digest = subprocess.check_output(["git", "hash-object", "--stdin"], cwd=repo,
                                     input=raw, text=True, env=env).strip()
    legacy = f"v1:7:{token}:{digest}"
    for action in ("claim", "release"):
        release = action == "release"
        prior = legacy if release else None
        uncertain_label = "removal-uncertain" if release else "claim-uncertain"
        for mode, outcome, audit in [
            ("ok", ok, "confirmed"), ("audit-fail", failed, "mismatch"),
            ("receipt-lost", failed, "confirmed"), ("silent", uncertain, "mismatch"),
            ("post-error", uncertain, "unknown"), ("audit-race", uncertain, "unknown"),
            ("claim-race", ("partial", uncertain_label, 1), "confirmed"),
            ("retained" if release else "unchanged", ("partial", uncertain_label, 1), "confirmed"),
            ("readback-fail" if release else "final-read-fail", ("partial", uncertain_label, 1), "confirmed"),
            ("delete-fail" if release else "add-fail",
             ("partial", uncertain_label, 7) if release else ("failed", "add-failed", 7), "unknown" if not release else "confirmed"),
            ("delete-lost" if release else "lost-response",
             ("partial", uncertain_label if release else "add-failed", 7), "unknown" if not release else "confirmed")]:
            samples = []
            parity = mode in ("ok", "audit-fail", "receipt-lost", "delete-fail", "readback-fail")
            for fd in (["on", "off", "broken"] if parity else ["on"]):
                reset(release, [original] if release else [])
                sample = invoke(action, outcome, mode, ref=prior, fd=fd, audit=audit)
                if release:
                    samples.append(sample)
            assert len(set(samples)) <= 1, (tool, mode)
            if mode in ("audit-fail", "receipt-lost", "delete-fail"):
                readback()
        reset(release, [original] if release else [])
        invoke(action, ("failed", "requested", 1), ref=prior, target="pr")
        print(tool, action, "PASS fault matrix, legacy v1, single writes and event parity")

    for channel in ("unset", "closed", "broken", "stdout", "stderr", "events"):
        reset()
        invoke("claim", ("partial", "receipt-withheld", 1), channel=channel)
    reset()
    stub("od", "exit 1")
    invoke("claim", uncertain, random=False, audit="unknown")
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
