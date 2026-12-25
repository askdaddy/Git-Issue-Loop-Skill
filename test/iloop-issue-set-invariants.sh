#!/usr/bin/env bash
# #112 normal priority/status writes. All CLIs run in isolated repos on local state.
set -euo pipefail
unset PYTHONOPTIMIZE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

root = Path(sys.argv[1])
hosts = {"gh": "github.com", "glab": "gitlab.example.com", "tea": "gitea.example.com"}
families = [
    ("priority", "planner", "p2", "p1", "riper-plan"),
    ("status", "planner", "riper-plan", "riper-innovation", "p2"),
]
success = ("success", "completed", "remote-write")
cleanup = ("failed", "family-cleanup-failed", "unknown")
add_failed = ("partial", "add-failed", "label-cleanup-only")
unverified = ("partial", "write-failed", "unknown")


def exercise(tool):
    with TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        subprocess.run(["git", "remote", "add", "origin", f"https://{hosts[tool]}/o/r.git"],
                       cwd=repo, check=True)
        for name in hosts:
            cli = repo / name
            shutil.copyfile(root / "test/fixtures/issue_target_cli.py", cli)
            cli.chmod(0o755)

        def log(name):
            return [json.loads(line) for line in (repo / name).read_text().splitlines()]

        count = 0
        for action, role, old, target, other in families:
            keep = [other, "riper-claimed", "riper-retry-1", "riper-plan-extra", "p1-other", "team, p2"]

            def check(mode, initial, expected, outcome, *, rc=1, actor=role, goal=target,
                      kind="issue", events="on", message="", injected=True):
                nonlocal count
                for name in ("changes", "calls", "observations", "fault", "events"):
                    (repo / name).write_text("")
                (repo / "added").unlink(missing_ok=True)
                (repo / "reads").write_text("0")
                (repo / "state").write_text("".join(s + "\n" for s in initial + keep))
                env = dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"], TARGET=kind,
                           MODE=mode, OLD=old, ILOOP_FIXTURE_DIR=tmp)
                env.pop("ILOOP_EVENTS_FD", None)
                if events != "off":
                    env["ILOOP_EVENTS_FD"] = "3"
                cmd = ["/bin/bash", str(root / "scripts/git-ops.sh"), "--role", actor,
                       "issue", action, "7", goal]
                redirect = {"on": 'exec 3>events', "off": 'exec 3>&-', "broken": 'exec 3</dev/null'}
                cp = subprocess.run(["/bin/bash", "-c", redirect[events] + '; exec "$@"', "fixture", *cmd],
                                    cwd=repo, env=env, text=True, capture_output=True, timeout=30)
                final = (repo / "state").read_text().splitlines()
                changes, reads = log("changes"), log("observations")
                emitted = log("events")
                evidence = (tool, action, mode, kind, initial, final, changes, reads, cp.returncode,
                            cp.stdout, cp.stderr, emitted)
                assert cp.returncode == rc and sorted(final) == sorted(expected + keep), evidence
                assert all(c[0] == tool for c in log("calls")), evidence
                if injected:
                    assert mode in log("fault"), evidence
                assert not any(label in keep for op, label in changes), evidence
                adds = [label for op, label in changes if op == "add"]
                if outcome[1] in ("permission-denied", "requested"):
                    assert not changes, evidence
                else:
                    assert reads and reads[0][0] == "before", evidence
                    if outcome[1] == "family-cleanup-failed":
                        assert not adds and "清理已核验" not in cp.stderr, evidence
                        if any(label.isupper() for label in initial):
                            assert len(reads) >= 2, evidence
                    else:
                        assert adds == [goal] and changes[-1] == ["add", goal], evidence
                        if outcome != add_failed:
                            assert reads[-1] == ["after", final], evidence
                if rc:
                    assert "已排他清理" not in cp.stdout + cp.stderr and cp.stderr, evidence
                    assert message in cp.stderr and "unbound variable" not in cp.stderr, evidence
                else:
                    assert "已排他清理" in cp.stdout and not cp.stderr, evidence
                if events == "on":
                    assert len(emitted) == 1, evidence
                    ev = emitted[0]
                    assert ev["exit_code"] == rc and ev["action"] == "issue." + action, evidence
                    assert (ev["result"], ev["checkpoint"], ev["side_effects"]) == outcome, evidence
                else:
                    assert not emitted, evidence
                count += 1
                return cp.stdout, cp.stderr, changes, reads

            # Lead with the original regression so a baseline run shows the
            # conflicting final labels, even on versions with no final read.
            check("old-error", [old], [old], cleanup, message="冲突")
            check("ok", [old], [target], success, rc=0, injected=False)
            check("delete-fail", [old], [old], cleanup, message="冲突")
            check("retained", [old], [old], cleanup, message="冲突")
            check("retained", [old.upper()], [old.upper()], cleanup, message="冲突")
            check("partial", [target.upper(), old.upper()], [old.upper()],
                  ("partial", "family-cleanup-failed", "unknown"), message="消失")
            check("readback-fail", [old.upper()], [], cleanup, message="补删")
            for mode in ("missing-field", "truncated", "read-fail"):
                check(mode, [old], [], cleanup, message="不能保证同族标签排他")
            for mode, after in (("add-fail", []), ("lost-response", [target])):
                check(mode, [old], after, add_failed, rc=7, message="写入结果未知")
            for mode, after in (("unchanged", []), ("reappeared", [target, old]),
                                ("uppercase", [target.upper()])):
                check(mode, [old], after, unverified, message="回读不符")
            observed = check("final-read-fail", [old], [target], unverified, message="回读失败")
            for channel in ("off", "broken"):
                assert check("final-read-fail", [old], [target], unverified, events=channel) == observed
            for before in ([], [target], [old.upper(), target.upper()]):
                check("ok", before, [target], success, rc=0, injected=False)
            check("absent-error", [], [target], success, rc=0)
            if tool == "tea":
                check("unrelated-name", [old], [target], success, rc=0, injected=False)
            if tool == "glab":
                check("legacy", [old], [target], success, rc=0)
            check("ok", [old], [old], ("denied", "permission-denied", "none"),
                  actor="developer", injected=False)
            for kind, mode in (("pr", "ok"), ("unknown", "ok"), ("issue", "wrong-number")):
                check(mode, [old], [old], ("failed", "requested", "none"), kind=kind, injected=False)
            if action == "status":
                check("old-error", [old], [old], cleanup, actor="developer", goal="riper-review")
                check("ok", [old], ["riper-review"], success, rc=0,
                      actor="developer", goal="riper-review", injected=False)
            print(f"PASS {tool} {action}: cleanup, write, verification, permissions, events", flush=True)
        return count


with ThreadPoolExecutor(max_workers=len(hosts)) as pool:
    total = sum(pool.map(exercise, hosts))
print(f"PASS {total} isolated label write cases")
PY
