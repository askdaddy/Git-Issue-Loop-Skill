#!/usr/bin/env bash
# #122 Q1/Q2. Real shell entry points, disposable local Git, offline CLI only.
set -euo pipefail
unset PYTHONOPTIMIZE GH_REPO GITLAB_REPO ILOOP_CLAIM_FD ILOOP_CLAIM_REF ILOOP_RUN_ID ILOOP_EVENTS_FD ILOOP_CONTEXT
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

scripts = Path.cwd() / "scripts"
host, run, ops = (scripts / name for name in ("host.sh", "run.sh", "git-ops.sh"))
secret = "FAKE_PRIVATE"
body = secret+" /home/private @hidden-user token=FAKE_TOKEN"
guard = ("--role", "reviewer", "guard", "reviewer", "7")


def invoke(repo, *args, rc=0, **extra):
    p = subprocess.run(["bash", "-c", 'export QA_HOST_PID=$$; exec 3>"$FD3" 4>"$FD4"; exec bash "$@"', "probe", *args],
                       cwd=repo, env=dict(env, **extra), text=True, input="stdin marker\n",
                       capture_output=True, timeout=30)
    assert p.returncode == rc, (args[:2], extra.get("FAULT"), p.returncode, p.stderr)
    return p


def local(repo, *args):
    return invoke(repo, *args).stdout.strip()


def event(repo, ctx, rid, prev="unknown"):
    args = ("--context", ctx) if ctx is not None else ()
    invoke(repo, run, *args, *guard, ILOOP_EVENTS_FD="3")
    row = json.loads((d/"fd3").read_text())
    assert (row["schema"], row["run_id"], row["previous_run_id"]) == ("iloop.runtime.v2", rid, prev)


def bindings():
    left, right, other = d/"left", d/"right", d/"other"
    x, y, z = [local(repo, host, "start", task, "7") for repo, task in ((a,left), (a,right), (b,other))]
    _, _, rid, _, key = x.split(":")
    assert len({c.split(":")[2] for c in (x, y, z)}) == 3 and key != z.split(":")[-1]
    event(a, x, rid)
    event(b, x, "unknown")
    event(a, local(a, run, "start", "8"), "unknown")
    event(a, "v2:7:"+rid+":unknown", rid)
    event(a, None, "unknown")
    event(a, "invalid", "unknown")
    assert local(b, run, "resume", "7", x).split(":")[3] == "unknown"
    invoke(a, ops, *guard, ILOOP_EVENTS_FD="3")
    assert json.loads((d/"fd3").read_text())["schema"] == "iloop.runtime.v1"
    assert not (left/"1").exists()  # Ordinary invocations did not enroll themselves.

    def rejected(repo, ctx, ticket="7"):
        before = (left/"host").read_bytes()
        invoke(repo, host, "call", left, ctx, "--capture", "standard", *guard[:-1], ticket, rc=2)
        invoke(repo, host, "resume", left, ticket, ctx, rc=2)
        assert (left/"host").read_bytes() == before

    rejected(b, x)
    rejected(a, y)
    rejected(a, x, "8")
    rejected(a, "")
    (left/"context").rename(d/"saved")
    rejected(a, x)
    shutil.copy(right/"context", left/"context")
    rejected(a, y)
    (d/"saved").replace(left/"context")

    def call(spec):
        repo, task, ctx, role = spec
        invoke(repo, host, "call", task, ctx, "--capture", "standard", "--role", role, "guard", role, "7",
               FD3=str(task/role))
        assert not (task/role).read_bytes()

    with ThreadPoolExecutor(4) as pool:
        list(pool.map(call, [(a,left,x,"reviewer"), (a,left,x,"developer"),
                             (a,right,y,"planner"), (b,other,z,"reviewer")]))
    resumed = local(a, host, "resume", left, "7", x)
    assert resumed.split(":")[2] != rid and resumed.split(":")[3] == rid
    rejected(a, x)
    event(a, resumed, resumed.split(":")[2], rid)
    event(b, resumed, "unknown")
    invoke(a, host, "call", left, resumed, "--capture", "inherited", "--role", "planner", "guard", "planner", "7")
    ids = set()
    for task, ctx, roles in [(left,x,["developer","reviewer","planner"]),
                             (right,y,["planner"]), (other,z,["reviewer"])]:
        lines = local(a, host, "snapshot", task).splitlines()
        header = lines[0].split()
        assert header[:2] == ["host","v1"] and header[4:] == ["7",str(len(roles))]
        receipts = [line.split() for line in lines if line.startswith("receipt ")]
        assert sorted(r[5] for r in receipts) == sorted(roles)
        for n, row in enumerate(receipts, 1):
            expected = resumed if n == 3 else ctx
            assert row[1:5] == [str(n),"v2","7","guard"] and row[6:8] == expected.split(":")[2:4]
            assert (task/str(n)/"dispatch").read_text().split()[7] == row[5]
            assert (task/str(n)/"started").read_text().split()[2:] == header[2:5]
            ids.add(row[8])
    assert len(ids) == 5
    print("PASS Q1 two clones, concurrent tasks and slots, cross-shell roles, invalid bindings, resume, v1/v2")


# Probe before the first statement in run.sh. Break both the parser and the
# drain on one trial so the emitter really has no reader on its private pipe.
probe = r'''
preflight() {
  if [[ "$0" == */host.sh && "$FAULT" == broken ]]; then
    awk() { if [[ "${2:-}" == capture_slot=* ]]; then return 51; fi; command awk "$@"; }
    cat() { return 51; }
  fi
  [[ "$0" == */run.sh && "$1" == --context ]] || return 0
  set -e
  if [[ "$FAULT" == off ]]; then [[ -z "${ILOOP_EVENTS_FD:-}" ]]; else [[ "$ILOOP_EVENTS_FD" == 3 ]]; fi
  [[ ! -e "$SLOT/finish" && ! -e "$SLOT/receipt" ]]
  cat "$SLOT/../host" "$SLOT/dispatch" "$SLOT/started" > "$SLOT/before"
  IFS= read -r marker
  [[ "$marker" == "stdin marker" ]]
  echo 'business stdout'
  echo 'business stderr' >&2
  if [[ "$FAULT" == broken ]]; then
    for ((i=0; i<100; i++)); do
      if ! (printf 'probe\n' >&3) 2>/dev/null; then touch "$SLOT/epipe"; break; fi
      sleep 0.01
    done
  elif [[ "$FAULT" == dirty ]]; then
    printf '%s\n' "$SECRET" >&3
  fi
}
# Bash 3.2 loads BASH_ENV before assigning script arguments.
trap 'trap - DEBUG; preflight "$@"' DEBUG
'''


def writes():
    task = d/"writes"
    ctx = local(a, host, "start", task, "7")
    (d/"hook").write_text(probe)
    original = (d/"gh").read_text()
    # Interrupt only our host child, immediately after the simulated write lands.
    (d/"gh").write_text(original + '''
if command == "issue comment" and os.getenv("FAULT") == "term":
    import signal
    os.kill(int(os.environ["QA_HOST_PID"]), signal.SIGTERM)
''')
    common = dict(BASH_ENV=str(d/"hook"), SECRET=body, ILOOP_EVENTS_FD="3")
    trials = ["off", "on", "dirty", "broken", "lost", "term"]
    for n, fault in enumerate(trials, 1):
        slot = task/str(n)
        capture = [] if fault == "off" else ["--capture"]
        rc = {"lost":11, "term":143}.get(fault, 0)
        (d/"trace").write_text("")
        p = invoke(a, host, "call", task, ctx, *capture, "standard", "--role", "developer",
                   "issue", "comment", "7", body, rc=rc, SLOT=str(slot), FAULT=fault,
                   MODE="receipt-lost" if fault == "lost" else "ok", **common)
        assert (d/"trace").read_text().splitlines().count('"comment"') == 1
        assert json.loads((d/"notes").read_text()) == [body]*n
        assert not (d/"fd3").read_bytes() and not (d/"fd4").read_bytes()
        h, dispatch, started = [s.split() for s in (slot/"before").read_text().splitlines()]
        assert h[-2:] == ["7", str(n)] and started == ["started",str(n),*h[2:5]]
        assert dispatch[:2] == ["dispatch",str(n)] and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", dispatch[2])
        assert dispatch[3:] == ["standard","v2","7","issue.comment","developer",
                               "on" if capture else "off", *ctx.split(":")[2:4]]
        assert p.stdout == "business stdout\n" and p.stderr.startswith("business stderr\n")
        assert secret not in p.stderr
        if fault == "off":
            baseline = p.stderr
        if fault in ("on", "dirty", "broken"):
            assert p.stderr == baseline
        if fault == "broken":
            assert (slot/"epipe").exists()
        if fault == "term":
            assert (slot/"finish").read_text().split()[2] == "interrupted"
        else:
            channel = {"off":"off", "broken":"failed", "dirty":"failed"}.get(fault, "reliable")
            assert (slot/"finish").read_text().split() == ["finish",str(n),"completed",channel]
            assert (slot/"receipt").exists() == (channel == "reliable")

    def managed(*args, **extra):
        return invoke(a, host, "call", task, ctx, "--capture", "standard", "--role", "developer", "issue", *args, **extra)

    managed("close", "7", rc=1)
    assert not (d/"closed").exists()
    claim = managed("claim", "7", "claim", ILOOP_CLAIM_FD="4")
    assert not (d/"fd3").read_bytes()
    ref = (d/"fd4").read_text().strip()
    assert re.fullmatch("v1:7:c-[0-9a-f]{32}:[0-9a-f]{40,64}", ref)
    release = managed("claim", "7", "release", ILOOP_CLAIM_REF=ref)
    assert list(map(json.loads, (d/"changes").read_text().splitlines())) == [
        ["add","riper-claimed"], ["remove","riper-claimed"]]
    snapshot = local(a, host, "snapshot", task)
    assert "receipt 8 v2 7 issue.claim.claim " in snapshot and "receipt 9 v2 7 issue.claim.release " in snapshot
    assert ref not in claim.stdout+claim.stderr+release.stdout+release.stderr
    assert not any(s in snapshot for s in (secret, "FAKE_TOKEN", "hidden-user", "c-", ref,
                                           ctx.split(":")[-1], "/", "github.com", "@"))
    target = task/"2"/"receipt"
    clean = target.read_text()
    for dirty in (clean.replace("receipt 2", "receipt 1"), clean.replace("developer", secret), clean+ref+"\n"):
        target.write_text(dirty)
        assert not invoke(a, host, "snapshot", task, rc=2).stdout
    print("PASS Q2 pre-launch evidence, isolated FD3/4, six single writes, EPIPE, TERM, redaction, dirty exports")


with TemporaryDirectory(prefix=secret) as tmp:
    d = Path(tmp)
    env = dict(os.environ, PATH=tmp+os.pathsep+os.environ["PATH"], PYTHONDONTWRITEBYTECODE="1",
               ILOOP_FIXTURE_DIR=tmp, FD3=str(d/"fd3"), FD4=str(d/"fd4"), MODE="ok", TARGET="issue",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_OPTIONAL_LOCKS="0")
    for tool in ("gh", "glab", "tea"):
        shutil.copyfile("test/fixtures/runtime_cli.py", d/tool)
        (d/tool).chmod(0o755)
    shutil.copy("test/fixtures/issue_target_cli.py", d)
    for name, text in (("notes","[]"), ("reads","0"), ("state",""), ("changes","")):
        (d/name).write_text(text)
    a, b = d/"A", d/"B"
    for repo in (a,b):
        repo.mkdir()
        for args in (["init","-q"], ["checkout","-qb","riper/7"],
                     ["remote","add","origin","https://github.com/o/r.git"]):
            subprocess.run(["git", *args], cwd=repo, env=env, check=True)
    bindings()
    writes()
PY
