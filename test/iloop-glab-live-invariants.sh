#!/usr/bin/env bash
# Exercise the real entry point offline. No account or sandbox is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path.cwd()
ops = str(root / "scripts/git-ops.sh")
live = str(root / "test/iloop-live-smoke-invariants.sh")
url = "https://gitlab.example.org/team/sub/sandbox"
print("list projection:", "jq" if shutil.which("jq") else "fixture")


def run(mode, *args, rows=None, success=True):
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        for cli in ("gh", "glab", "tea"):
            target = tmp / cli
            shutil.copyfile(root / "test/fixtures/glab_live.py", target)
            target.chmod(0o755)
        env = dict(os.environ, CASE=mode, CASE_DIR=d, PATH=d+os.pathsep+os.environ["PATH"],
                   ILOOP_SMOKE_REPO=url, GITLAB_HOST="gitlab.example.org")
        subprocess.run(["git", "init", "-q"], cwd=d, check=True)
        subprocess.run(["git", "remote", "add", "origin", url+".git"], cwd=d, check=True)
        state = {"labels": {"Bug": 1}, "issue": {}}
        if mode == "priority-variant":
            state["labels"]["P0"] = 5
        if rows is not None:
            state["rows"] = rows
        (tmp / "state").write_text(json.dumps(state))
        command = [ops, "issue", "list", *args] if args else ["bash", live]
        cp = subprocess.run(command, env=env, cwd=d, capture_output=True, text=True, timeout=100)
        calls = [json.loads(line) for line in (tmp / "calls").read_text().splitlines()]
        out = cp.stdout + cp.stderr
        assert all(c[0] == "glab" for c in calls), (mode, calls)
        assert (cp.returncode == 0) == success, (mode, out, calls[-3:])
        if not args:
            assert ("ALL PASS" in out) == success, (mode, out)
        else:
            assert not any(c[1:3] == ["issue", "view"] for c in calls), calls
        return out, json.loads((tmp / "state").read_text()), [" ".join(c[1:3]) for c in calls]


def listing(*args, **kwargs):
    out, _, _ = run("list", *args, **kwargs)
    return [line.split() for line in out.splitlines() if line.startswith("#")]


rows = [
    dict(iid=11, title="title (p0)\tdate", state="opened", labels=["area, p0", "p3", "riper-research"],
         projection="-,p3,riper-research"),
    dict(iid=8, title="free", state="opened", labels=["team p0", "riper-claimed extra"], projection="-"),
    dict(iid=7, title="retry", state="opened", labels=["P3", "riper-review", "riper-retry-2", "riper-claimed"],
         projection="-,p3,riper-review,riper-retry-2,riper-claimed"),
    dict(iid=9, title="closed", state="closed", labels=[]),
    dict(iid=10, title="urgent", state="opened", labels=["p0"]),
]
batch = listing("--state", "all", "--with-retry", "--with-claim", rows=rows)
assert [x[0] for x in batch] == ["#10", "#7", "#11", "#8", "#9"], batch
assert batch[1][1:3] == ["p3", "riper-review"] and batch[1][-2:] == ["2", "claimed"]
assert batch[2][1:5] == ["p3", "riper-research", "title", "(p0)\\tdate"]
assert batch[3][-2:] == ["0", "unclaimed"] and batch[4][2] == "closed"
assert listing("--state", "closed", rows=rows)[0][0] == "#9"
assert not listing("--state", "closed", "--priority", "p3", rows=rows)
assert not listing("--priority", "p0", "--status", "riper-research", rows=rows)
assert len(listing("--priority", "p3", rows=rows)) == 2
assert listing("--status", "riper-research", rows=rows)[0][0] == "#11"
mixed = [rows[0], {"iid": 12, "state": "opened", "title": "missing labels"}, rows[2]]
batch = listing("--state", "all", "--with-retry", "--with-claim", rows=mixed)
assert [(row[0], *row[-2:]) for row in batch] == [
    ("#7", "2", "claimed"), ("#11", "0", "unclaimed"), ("#12", "unknown", "unknown")], batch
for mode in ("network", "truncated", "broken"):
    bad = [rows[0], dict(rows[2], iid=0)] if mode == "broken" else mixed
    out, _, calls = run(mode, "--state", "all", rows=bad, success=False)
    assert "#11" not in out and calls.count("issue list") == 1
out, _, _ = run("legacy", "--priority", "p0", "--with-claim", "--with-retry")
assert "legacy title" in out and "--strict" in out and "unclaimed" not in out and "1 day ago" not in out
print("PASS glab list fidelity, filters, unknowns and fail-closed reads", flush=True)

for mode in ("drift-before", "priority-variant"):
    out, state, calls = run(mode, success=False)
    assert not state["issue"] and not set(calls) & {"issue create", "issue update", "issue close", "label create"}
    print("PASS preflight", mode, flush=True)

for mode in ("work-item", "classic", "missing", "conflict", "wrong-project", "wrong-title",
             "wrong-id", "mr", "drift", "preexisting", "case-collision", "attach", "detach", "replaced",
             "shared", "delete", "close", "unreadable"):
    success = mode in ("work-item", "classic")
    out, state, calls = run(mode, success=success)
    issue = state["issue"]
    labels = state["labels"]
    assert calls.count("issue create") == 1 and labels["Bug"] == 1
    if mode in ("missing", "conflict", "wrong-project", "wrong-title", "wrong-id", "mr", "drift"):
        assert "UNKNOWN" in out and "live smoke " in out and "label area/" not in out, out
        assert not set(calls) & {"issue close", "issue update", "label create", "label delete"}
    else:
        assert calls.count("issue close") == 1
        assert (issue["state"] == "closed") == (mode != "close")
        assert any(x.startswith("area/") for x in labels) == (mode in (
            "preexisting", "case-collision", "detach", "delete", "shared", "replaced")), (mode, labels, out)
        if mode in ("preexisting", "case-collision", "detach", "shared", "replaced"):
            assert "label delete" not in calls
        if mode in ("close", "detach", "delete"):
            assert "RESIDUE" in out
        if mode in ("unreadable", "shared", "replaced"):
            assert "UNKNOWN" in out
        if success:
            assert set(issue["labels"]) == {"p3", "riper-research"}
            assert "combined filters matched" in out and "UNKNOWN" not in out and "RESIDUE" not in out
    print("PASS live fixture", mode, flush=True)
PY
