#!/usr/bin/env bash
# #113. Offline black-box checks. No real CLI, token or workspace mutation.
set -euo pipefail
unset PYTHONOPTIMIZE ILOOP_CLAIM_REF ILOOP_RUN_ID ILOOP_EVENTS_FD ILOOP_CONTEXT ILOOP_SMOKE_REPO
cd "$(dirname "$0")/.."
python3 -u - <<'PY'
from concurrent.futures import ThreadPoolExecutor
from itertools import permutations
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path.cwd()
entry = str(root / "scripts/run.sh")
ops = str(root / "scripts/git-ops.sh")
hosts = {"gh": "github.com", "glab": "gitlab.example.com", "tea": "gitea.example.com"}
secret = "FAKE_PRIVATE"
ident = "r-" + "b" * 32
roles = ("planner", "developer", "developer", "reviewer")
actions = ("issue.priority", "issue.status", "issue.comment", "guard")


def run(env, *args, **kwargs):
    return subprocess.run(args, cwd=env["REPO"], env=env, text=True, capture_output=True,
                          timeout=80, **kwargs)


def fixture(d, tool="gh"):
    repo = d / "repo"
    repo.mkdir(parents=True)
    env = dict(os.environ, ILOOP_FIXTURE_DIR=str(d), REPO=str(repo), PYTHONDONTWRITEBYTECODE="1",
               PATH=str(d)+os.pathsep+os.environ["PATH"], GIT_EXE=shutil.which("git"),
               ENTRY=entry, OPS=ops, OLD="riper-plan", TARGET="issue", MODE="ok")
    for cmd in [["init", "-q"], ["checkout", "-qb", "riper/7"],
                ["remote", "add", "origin", f"https://{hosts[tool]}/o/r.git"],
                ["-c", "user.name=test", "-c", "user.email=test@example.invalid",
                 "commit", "--allow-empty", "-qm", "fixture"]]:
        run(env, "git", *cmd, check=True)
    shutil.copy(root / "test/fixtures/issue_target_cli.py", d)
    for name in hosts:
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
    (d / "body").write_text(secret)
    (d / "notes").write_text("[]")
    (d / "state").write_text("riper-plan\n")
    (d / "reads").write_text("0")
    for name in ("calls", "changes", "events", "trace"):
        (d / name).touch()
    return env


def records(d, name):
    return list(map(json.loads, (d / name).read_text().splitlines()))


def check_event(row, rc):
    assert row["exit_code"] == rc and re.fullmatch(r"e-[0-9a-f]{32}", row["event_id"]), row
    assert not any(s in json.dumps(row) for s in (secret, "private", "/", "secret.invalid", "riper/")), row


# The harness supplies only the switch. The standard entry binds the whole
# workflow once, including the four separately exec'd shells and the summary.
def group(d, standard=True, enabled=True, override=None):
    env = fixture(d)
    if enabled:
        env["ILOOP_EVENTS_FD"] = "3"
    if override:
        env["ILOOP_RUN_ID"] = override
    script = r'''
set -e
exec 3>"$ILOOP_FIXTURE_DIR/events"
bash -c 'exec bash "$OPS" --role planner issue priority 7 p1'
bash -c 'exec bash "$OPS" --role developer issue status 7 riper-review'
bash -c 'exec bash "$OPS" --role developer issue comment 7 handoff'
bash -c 'exec bash "$OPS" --role reviewer guard reviewer 7'
bash "$ENTRY" render 1 "# Pause"
'''
    cmd = ["bash", entry, "start", "7", "--"] if standard else []
    cp = run(env, *cmd, "/bin/bash", "-c", script)
    assert cp.returncode == 0, cp
    assert sorted((d / "state").read_text().splitlines()) == ["p1", "riper-review"]
    assert json.loads((d / "notes").read_text()) == ["handoff"]
    assert records(d, "changes").count(["add", "p1"]) == 1
    assert records(d, "changes").count(["add", "riper-review"]) == 1
    rows = records(d, "events")
    if standard:
        pause = re.search(r"^<!-- iloop-summary run_id=(r-[a-f0-9]{32}) node=1 -->$", cp.stdout, re.M)[1]
    assert len(rows) == (4 if enabled else 0)
    for event, role, action in zip(rows, roles, actions):
        check_event(event, 0)
        assert event["result"] == "success" and event["role"] == role and event["action"] == action
        assert event["schema"] == ("iloop.runtime.v2" if standard else "iloop.runtime.v1")
        if standard:
            assert event["run_id"] == pause and event["issue"] == "7"
        else:
            assert len(event) == 15 and "verification" not in event
        if override:
            assert event["run_id"] == override
    print(d.name, [(e["action"], e["role"], e["exit_code"]) for e in rows],
          "events/runs/ids", len(rows), len({e["run_id"] for e in rows}),
          len({e["event_id"] for e in rows}), "label calls", len(records(d, "changes")))
    return rows


def lifecycle(tmp):
    with ThreadPoolExecutor(3) as pool:
        a, b, old, explicit, off = list(pool.map(lambda args: group(*args), [
            (tmp/"a",), (tmp/"b",), (tmp/"old", False), (tmp/"explicit", False, True, ident),
            (tmp/"off", True, False)]))
    assert len({r["run_id"] for r in a+b}) == 2 and len({r["event_id"] for r in a+b}) == 8
    assert len({r["run_id"] for r in old}) == 4 and not off
    d = tmp / "lifecycle"
    env = fixture(d)

    def local(*args, extra=None):
        cp = run(dict(env, **(extra or {})), "bash", entry, *args)
        assert cp.returncode == 0 and secret not in cp.stdout+cp.stderr, cp
        return cp.stdout.strip()

    ctx = local("start", "7")
    resume = local("resume", "7", ctx)
    assert resume.split(":")[2] != ctx.split(":")[2] == resume.split(":")[3]
    assert "previous_run_id="+ctx.split(":")[2] in local("--context", resume, "render", "1", "Resume")
    assert local("resume", "7", secret).endswith(":unknown")
    assert local("resume", "8", ctx).endswith(":unknown")
    assert local("start", "7", extra={"ILOOP_RUN_ID": ident}) == "v2:7:"+ident+":unknown"
    assert local("start", "7", extra={"ILOOP_RUN_ID": secret}) == "v2:7:unknown:unknown"
    (d / "od").write_text("#!/bin/sh\nexit 3\n")
    (d / "od").chmod(0o755)
    assert local("start", "7") == "v2:7:unknown:unknown"
    assert "run_id=unknown" in local("--context", secret, "render", "1", "Resume")
    (d / "od").unlink()

    def replay(rows, code=0):
        cp = run(env, "bash", entry, "events",
                 input="".join(json.dumps(x, separators=(",", ":"))+"\n" for x in rows))
        assert cp.returncode == code, cp
        return list(map(json.loads, cp.stdout.splitlines()))

    assert replay(a+[a[0]]) == a
    missing = {k: v for k, v in a[0].items() if k != "event_id"}
    unknown = dict(a[0], event_id="unknown")
    distinct = dict(a[0], event_id=b[0]["event_id"])
    assert len(replay([a[0], distinct, unknown, unknown, missing, missing])) == 6
    replay([a[0], dict(a[0], result="failed")], 1)
    print("PASS Q1/Q2, replay 5 -> 4, unknown x 2, missing x 2, distinct kept, conflict stopped")

def retry_cases(d, tool, labels, state, issue):
    """#120. Keep a trace of attempted edits independently of the final snapshot."""
    first, second, third = [f"riper-retry-{k}" for k in (1, 2, 3)]
    keep = ["p1", "riper-claimed", "riper-review", secret]
    reset = ("reset", "--confirm-reset", "7")
    incr = ("incr", "--expect", "1")
    remove = [["remove", first]]
    advance = remove + [["add", second]]

    def check(args, final, changes, *, rc=0, mode="ok", **opts):
        out, err, calls, trace, edits = issue("retry", *args, rc=rc, mode=mode, **opts)
        evidence = (tool, args, mode, out, err, edits, state())
        assert not trace and edits == changes and state() == keep + final, evidence
        assert "unbound variable" not in err and "riper-retry-" not in (d/"events").read_text(), evidence
        if mode != "ok":
            assert records(d, "fault") == [mode], evidence
        if rc:
            assert not out and err, evidence
        elif args[0] == "get":
            assert out == final[0][-1] + "\n", evidence
        else:
            assert ("已清零" if args == reset else "已登记") in out, evidence
        return out, err, calls, edits

    assert issue("retry", "get", observed="0")[0] == "0\n"
    issue("retry", "incr", role="developer", rc=1, rule="ROLE-001", result="denied")
    for size in (2, 3):
        for order in permutations([first, second, third], size):
            labels(*keep, *order)
            check(("incr",), list(order), [], rc=1, result="failed",
                  checkpoint="retry-conflict", verification="unknown", side_effects="none")
    for initial, reason in [([first, first.upper()], "duplicate"), ([first, "riper-retry-0"], "invalid"),
                            ([first, second], "conflict")]:
        for args in (incr, reset):
            labels(*keep, *initial)
            check(args, initial, [], rc=1, checkpoint="retry-"+reason, side_effects="none")
    for mode in ("missing-field", "read-fail", "truncated"):
        labels(*keep, first)
        check(incr, [first], [], mode=mode, rc=1, checkpoint="retry-unknown", side_effects="none")
    print(tool, "#120 M1 PASS 12/12 conflicting increments refused with zero edits")

    for role, old in zip(("planner", "developer", "reviewer"), (first.upper(), second, third)):
        labels(*keep, old)
        check(reset, [], [["remove", old]], role=role, target="0", observed="0",
              result="success", verification="confirmed", checkpoint="cleared")
    check(reset, [], [], verification="confirmed", observed="0", side_effects="none")
    check(("incr", "--expect", "0"), [first], [["add", first]], result="success",
          target="1", observed="1", checkpoint="incremented", verification="confirmed")
    labels(*keep, first.upper())
    check(incr, [second], [["remove", first.upper()], ["add", second]],
          verification="confirmed", observed="2", target="2")

    # M3 is exactly the first three rows. Each injection must have fired.
    for args, mode, final, edits, observed, checkpoint, rc, result, verify, effects in [
        (incr, "retained", [first], remove, "1", "cleanup-mismatch", 1, "failed", "mismatch", "unknown"),
        (incr, "unchanged", [], advance, "0", "write-mismatch", 1, "partial", "mismatch", "label-cleanup-only"),
        (reset, "retained", [first], remove, "1", "cleanup-mismatch", 1, "failed", "mismatch", "unknown"),
        (incr, "delete-fail", [first], remove, "1", "remove-failed", 7, "failed", "mismatch", "unknown"),
        (incr, "delete-lost", [], remove, "0", "remove-failed", 7, "partial", "mismatch", "label-cleanup-only"),
        (reset, "delete-lost", [], remove, "0", "remove-failed", 7, "partial", "confirmed", "label-cleanup-only"),
        (incr, "add-fail", [], advance, "0", "add-failed", 7, "partial", "mismatch", "label-cleanup-only"),
        (incr, "final-read-fail", [second], advance, "unknown", "readback-failed", 1, "partial", "unknown", "unknown"),
        (incr, "cleanup-read-fail", [], remove, "unknown", "readback-failed", 1, "failed", "unknown", "unknown"),
        (reset, "cleanup-read-fail", [], remove, "unknown", "readback-failed", 1, "failed", "unknown", "unknown"),
        (incr, "insert-during-cleanup", [third], remove, "3", "cleanup-mismatch", 1, "partial", "mismatch", "label-cleanup-only"),
    ]:
        labels(*keep, first)
        check(args, final, edits, rc=rc, mode=mode, target="0" if args == reset else "2",
              checkpoint=checkpoint, observed=observed, result=result, verification=verify, side_effects=effects)
        print(tool, args[0], mode, "rc", rc, "observed", observed, checkpoint, verify, effects, "final", final)
    print(tool, "#120 M3 PASS 0/3 false completions")
    for args in (reset, incr):
        labels(*keep, first)
        check(args, [third], [], rc=1, mode="prewrite-change", checkpoint="retry-changed", side_effects="none")

    # Replay identical *fixtures*, never an actual increment. Compare CLI calls,
    # messages, return code, state and edits with and without the event writer.
    for mode, rc in (("ok", 0), ("lost-response", 7)):
        trials = []
        for channel in ("off", "closed", "readonly", "direct", "on"):
            labels(*keep, first)
            trials.append(check(incr, [second], advance, rc=rc, mode=mode, channel=channel,
                                verification="confirmed", target="2", observed="2",
                                checkpoint="add-failed" if rc else "incremented",
                                result="partial" if rc else "success",
                                side_effects="unknown" if rc else "remote-write"))
        assert all(t == trials[0] for t in trials), trials

    # The last fixture persisted 2 but the add returned 7. Recovery is read-only.
    for _ in range(2):
        check(("get",), [second], [], observed="2", verification="confirmed")
    check(incr, [second], [], rc=1, checkpoint="retry-changed", side_effects="none")
    check(("incr", "--expect", "2"), [third], [["remove", second], ["add", third]],
          target="3", observed="3", verification="confirmed")
    check(("incr",), [third], [], rc=1, checkpoint="retry-limit", observed="3", result="denied")
    labels()
    print(tool, "#120 PASS 1->2 lost response rc=7, two read-only recoveries, stale K rejected, 2->3, cap")


def matrix(d, tool):
    env = fixture(d, tool)
    ctx = run(env, "bash", entry, "start", "7", check=True).stdout.strip()
    total = 0

    def labels(*values):
        (d/"state").write_text("".join(v+"\n" for v in values))
        (d/"added").unlink(missing_ok=True)
        (d/"reads").write_text("0")

    def state():
        return (d/"state").read_text().splitlines()

    def invoke(args, role="reviewer", mode="ok", rc=0, context=ctx, channel="on", **expected):
        nonlocal total
        total += 1
        for name in ("calls", "events", "changes", "trace", "fault"):
            (d/name).write_text("")
        opts = dict(env, MODE=mode)
        if args[:2] == ["issue", "retry"]:
            # Bash 3.2 can consume a byte of UTF-8 punctuation adjacent to
            # an unbraced variable. Run these paths under a multibyte locale.
            opts["LC_ALL"] = "C.UTF-8"
        if channel not in ("off", "fd"):
            opts["ILOOP_EVENTS_FD"] = "3"
        setup = {"on": 'exec 3>"$ILOOP_FIXTURE_DIR/events"', "off": "exec 3>&-",
                 "closed": "exec 3>&-", "fd": 'exec 3>"$ILOOP_FIXTURE_DIR/events"',
                 "readonly": "exec 3</dev/null", "broken": "exec 3> >(exit 0); sleep 0.1"}
        argv = ["bash", entry, "--context", context, "--role", role, *args]
        if channel == "direct":
            argv = ["/bin/bash", ops, "--role", role, *args]
        redirect = setup["on" if channel == "direct" else channel]
        cp = run(opts, "/bin/bash", "-c", redirect+'; exec "$@"', "probe", *argv)
        events, calls = records(d, "events"), records(d, "calls")
        trace, changes = records(d, "trace"), records(d, "changes")
        evidence = (tool, args, mode, cp.returncode, cp.stderr, trace, changes, events)
        assert all(c[0] == tool for c in calls), evidence
        assert cp.returncode == rc and len(events) == int(channel == "on"), evidence
        if events:
            row, = events
            check_event(row, rc)
            action = ".".join(args[:2])
            if args[1] in ("claim", "retry"):
                action += "."+args[3]
            assert row["role"] == role and row["action"] == action, evidence
            _, ticket, bound, _ = context.split(":")
            expected_id = bound if ticket in ("7", "unknown") else "unknown"
            assert row["schema"] == "iloop.runtime.v2" and row["run_id"] == expected_id, evidence
            for key, value in expected.items():
                assert row[key] == value, (key, value, evidence)
            if row["result"] == "denied":
                assert not trace and not changes and row["side_effects"] == "none", evidence
        return cp.stdout, cp.stderr, calls, trace, changes

    def issue(action, value, *more, **opts):
        return invoke(["issue", action, "7", value, *more], **opts)

    for stage in ("riper-review", "riper-blocked"):
        labels("riper-plan")
        issue("status", stage, role="developer", target=stage, verification="confirmed",
              observed=stage, result="success")
        assert state() == [stage]
    issue("status", "none", role="developer", target="none", observed="none", verification="confirmed")
    assert state() == []
    for mode, checkpoint, verification, rc in [
        ("old-error", "family-cleanup-failed", "mismatch", 1),
        ("add-fail", "add-failed", "unknown", 7), ("lost-response", "add-failed", "unknown", 7),
        ("unchanged", "write-failed", "mismatch", 1), ("final-read-fail", "write-failed", "unknown", 1)]:
        labels("riper-plan")
        issue("status", "riper-review", role="developer", mode=mode, rc=rc,
              target="riper-review", checkpoint=checkpoint, verification=verification)
        assert mode in records(d, "fault"), (tool, mode)
        assert state() == (["riper-review"] if mode in ("lost-response", "final-read-fail") else
                           ["riper-plan"] if mode == "old-error" else [])
    issue("priority", secret, role="planner", rc=1, target="unknown")
    labels()
    issue("claim", "get", observed="unclaimed", verification="confirmed")
    claim_reads = ["snapshot"] if tool == "glab" else ["header", "snapshot"]
    assert issue("claim", "claim", checkpoint="audited")[3] == ["comment"] + claim_reads
    assert state() == ["riper-claimed"]
    issue("claim", "claim", rc=1, result="denied", checkpoint="already-claimed")
    issue("claim", "release", mode="delete-fail", result="partial", checkpoint="removal-uncertain")
    assert state() == ["riper-claimed"]
    issue("claim", "release", mode="audit-fail", rc=11, result="partial", checkpoint="audit-failed")
    assert state() == []
    assert issue("claim", "release", checkpoint="unchanged")[3:] == ([], [])
    issue("claim", "claim", mode="audit-fail", rc=11, result="partial", checkpoint="audit-failed")
    assert state() == ["riper-claimed"]
    assert issue("claim", "release", checkpoint="audited")[3] == ["comment"]
    assert state() == []
    issue("claim", "claim", mode="add-fail", rc=7, result="failed", checkpoint="add-failed")
    assert state() == [] and not records(d, "trace")
    retry_cases(d, tool, labels, state, issue)
    close = ["issue", "close", "7"]
    invoke(close, role="developer", rc=1, result="denied", rule="ROLE-001")
    invoke(close, mode="close-fail", rc=11, result="failed", rule="unknown")
    assert not (d/"closed").exists() and "close" in records(d, "trace")
    invoke(close, checkpoint="returned", verification="unknown")
    assert (d/"closed").exists()

    labels("riper-verified")
    push = ["integration", "push", "7"]
    listing = ["integration", "pr-list", "7", "--base", "main"]
    create = ["integration", "pr-create", "7", secret, str(d/"body"), "--base", "main"]
    view = ["integration", "pr-view", "81"]
    for cmd in (push, listing, create):
        invoke(cmd, role="developer", rc=1, rule="ROLE-001", result="denied")
    assert invoke(push, checkpoint="returned")[3] == ["push"]
    assert invoke(listing, checkpoint="empty")[3] == ["list"]
    invoke(listing, mode="query-fail", rc=11, checkpoint="query-failed", result="failed")
    assert invoke(create, checkpoint="returned", issue="7", pr="unknown")[3] == ["create"]
    assert (d/"pr").exists()
    assert invoke(listing, checkpoint="rows")[0].endswith("\n\n")
    assert invoke(view, checkpoint="read", issue="7", pr="81")[3] == ["view"]
    invoke(view, context="v2:unknown:"+ident+":unknown", issue="unknown", pr="81")
    invoke(view, mode="query-fail", rc=11, checkpoint="query-failed")

    def send(text, **opts):
        return issue("summary", "2", text, **opts)
    body = "# Handoff\n\n[script-observed] proof\n[unverified] pending"
    marker = "<!-- iloop-summary run_id="+ctx.split(":")[2]+" node=2 -->"
    valid = marker+"\n"+body
    if tool == "tea":
        assert send(body, rc=1, checkpoint="lookup-uncertain")[3] == []
    else:
        reads = ["header", "snapshot"] if tool == "gh" else ["snapshot"]
        for old in [valid, "# Handoff\n"+marker+"\n\n"+body.split("\n\n")[1], body+"\n"+marker]:
            (d/"notes").write_text(json.dumps([old.replace("\n", "\r\n")]))
            out, _, _, trace, _ = send(body, checkpoint="reused", node="2")
            assert out == "comment_id=91\n" and trace == reads
        for notes, mode in [([valid+"x"], "ok"), ([valid, valid], "ok"),
                            ([], "read-error"), ([], "truncated"), ([valid], "no-id")]:
            (d/"notes").write_text(json.dumps(notes))
            assert send(body, mode=mode, rc=1, checkpoint="lookup-uncertain")[3] == reads
        env["ISSUE_BODY"] = valid
        decoys = ["> "+marker, "    "+marker, "```md\n"+valid+"\n```", "~~~\n"+valid+"\n~~~",
                  "example "+marker, marker.replace("2 -->","02 -->"), marker.replace("2 -->","3 -->"),
                  marker.replace(ctx.split(":")[2], "unknown"), marker.replace(ctx.split(":")[2], ident),
                  "<!-- iloop-summary run_id=<run_id> node=<n> -->"]
        (d/"notes").write_text(json.dumps(decoys))
        out, _, _, trace, _ = send(body, mode="receipt-lost", checkpoint="recovered",
                                    result="success", verification="confirmed")
        assert trace == reads+["comment"]+reads and out == f"comment_id={91+len(decoys)}\n"
        assert json.loads((d/"notes").read_text()) == decoys+[valid]
        assert issue("summary", "2", body, "--recover", checkpoint="reused")[3] == reads
        (d/"notes").write_text("[]")
        assert issue("summary", "2", body, "--recover", rc=1)[3] == reads
        assert send(body, mode="post-error", rc=1, checkpoint="receipt-uncertain")[3] == reads+["comment"]+reads
        assert issue("summary", "2", body, "--recover", checkpoint="reused")[3] == reads
        assert issue("summary", "3", body, checkpoint="published")[3] == reads+["comment"]+reads
        # Switching capture off must not skip either snapshot or alter a
        # remote write, even when the response was lost.
        attempts = []
        for channel in ("off", "on"):
            (d/"notes").write_text("[]")
            attempts.append(send(body, channel=channel, mode="receipt-lost"))
        assert attempts[0] == attempts[1] and attempts[0][3] == reads+["comment"]+reads
        other = run(env, "bash", entry, "start", "8", check=True).stdout.strip()
        assert send(body, context=other, rc=2)[2] == []
        assert issue("summary", "0", body, rc=2)[2] == []
        assert send(body, context="v2:7:unknown:unknown", rc=2)[2] == []
        print(tool, "PASS Q4 three historical positions, conflict/partial reads, receipt lost", trace)

    for mode in ("ok", "receipt-lost"):
        trials = []
        for channel in ("off", "fd", "closed", "readonly", "broken", "on"):
            (d/"notes").write_text("[]")
            result = issue("comment", secret, mode=mode, channel=channel, rc=0 if mode=="ok" else 11)
            assert result[3] == ["comment"] and json.loads((d/"notes").read_text()) == [secret]
            trials.append(result)
        assert all(t == trials[0] for t in trials), trials
    assert not any(p.name != ".git" for p in (d/"repo").iterdir())
    print(tool, "PASS Q3/Q5", total, "calls, actions, state, denial, six FD modes, no payloads")


with TemporaryDirectory() as temp:
    tmp = Path(temp)
    with ThreadPoolExecutor(4) as pool:
        jobs = [pool.submit(matrix, tmp/tool, tool) for tool in hosts]
        jobs.append(pool.submit(lifecycle, tmp))
        errors = [job.exception() for job in jobs if job.exception()]
        for error in errors:
            print("fixture failure", error)
        if errors:
            raise errors[0]
PY
