#!/usr/bin/env bash
# #131 Q2. Real guard calls, then offline replay after disposing of the host.
set -euo pipefail
unset PYTHONOPTIMIZE ILOOP_CONTEXT ILOOP_EVENTS_FD ILOOP_CLAIM_REF ILOOP_CLAIM_FD
cd "$(dirname "$0")/.."
python3 -u - <<'PY'
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import time

scripts = Path.cwd() / "scripts"
host = ["bash", scripts/"host.sh"]
guard = "--capture standard --role reviewer guard reviewer 7".split()


def invoke(*args, rc=0):
    p = subprocess.run([*host, *args], cwd=repo, text=True, capture_output=True, timeout=20)
    assert p.returncode == rc and (not rc or not p.stdout), (args[0], p.returncode, p.stderr)
    return p.stdout.strip()


with TemporaryDirectory() as tmp:
    repo, task, hook = (Path(tmp)/name for name in ("repo", "task", "hook"))
    subprocess.run(["git", "init", "-q", "-b", "riper/7", repo], check=True)
    ctx = invoke("start", task, "7")
    # Block run.sh on stdin after reservation. No timing assumptions about the caller.
    hook.write_text('trap \'trap - DEBUG; if [[ "$0" == */run.sh ]]; then read -r gate; fi\' DEBUG\n')
    with subprocess.Popen([*host, "call", task, ctx, *guard], cwd=repo, stdin=subprocess.PIPE,
                          text=True, env=dict(os.environ, BASH_ENV=str(hook))) as child:
        try:
            end = time.monotonic()+10
            while not (task/"1/started").exists():
                assert child.poll() is None and time.monotonic()<end
                time.sleep(.02)
            invoke("seal", task, ctx, rc=2)
            assert child.poll() is None
        finally:
            child.communicate("continue\n", timeout=20)
        assert child.returncode == 0
    next_ctx = invoke("resume", task, "7", ctx)
    invoke("seal", task, ctx, rc=2)
    for _ in range(14):
        invoke("call", task, next_ctx, *guard)
    # Even the source snapshot header cannot substitute for the independent count.
    header = (task/"host").read_text()
    (task/"host").write_text(header.replace(" 15\n", " 14\n"))
    invoke("seal", task, next_ctx, rc=2)
    (task/"host").write_text(header)
    seal = invoke("seal", task, next_ctx)
    assert seal.split() == ["seal", "v1", *header.split()[2:4], "7", "15", "complete"]
    invoke("call", task, next_ctx, *guard, rc=2)
    invoke("resume", task, "7", next_ctx, rc=2)
    assert seal == invoke("seal", task, next_ctx)
    rows = invoke("snapshot", task, "--results").splitlines()
    print("PASS in-flight rejection, resume, independent counter, finality and stable seal")

    empty, old = Path(tmp)/"empty", Path(tmp)/"old"
    empty_seal = invoke("seal", empty, invoke("start", empty, "7"))
    empty_rows = invoke("snapshot", empty).splitlines()
    legacy = invoke("start", old, "7")
    scope, name = (old/"host").read_text().split()[2:4]
    (old/"context").write_text(f"{scope} {name} {legacy}\n")
    invoke("call", old, legacy, *guard)
    invoke("seal", old, invoke("resume", old, "7", legacy), rc=2)
    assert invoke("snapshot", old).splitlines()[0].endswith(" 7 1")
    print("PASS legacy binding remains usable without a retrospective seal")


with TemporaryDirectory() as tmp:
    side = Path(tmp)/"task seal"
    stop = "9999-12-31T23:59:59Z"

    def report(data=rows, record=seal, start="1971-01-01T00:00:00Z"):
        cmd = ["bash", scripts/"metrics.sh", "host-report", start, stop, stop]
        if record is not None:
            side.write_text(record+"\n")
            cmd += ["--seal", side]
        return subprocess.run(cmd, cwd=tmp, text=True, input="\n".join(data)+"\n",
                              check=True, stdout=subprocess.PIPE, timeout=10).stdout

    full = report()
    assert "state=complete reason=verified sealed=15 registered=15 rates=task" in full
    assert full.count("matched correct") == 15
    assert [r.split()[-1] for r in full.splitlines() if r.startswith("02 rate ")] == ["15/15"]*4
    assert report() == report([rows[0], *reversed(rows[1:])]) == full
    cut = [r for r in rows if r.split()[1] != "15"]
    shrunk = [cut[0].replace(" 15", " 14"), *cut[1:]]
    for data, reason in [(cut, "missing-dispatch"), (shrunk, "count-mismatch")]:
        result = report(data)
        assert f"state=conflict reason={reason} sealed=15 registered=14 rates=window" in result
        assert "14/14" not in result and "denominator=unknown" in result
    print("PASS independent 15/15 replay, tail deletion and joint truncation rejected")

    for record in (None, "", seal.replace("complete", "incomplete"), seal+"\nPRIVATE",
                   seal.replace(seal.split()[3], empty_seal.split()[3])):
        result = report(shrunk, record)
        assert "state=unknown" in result and "rates=window" in result and "PRIVATE" not in result
    assert "state=unknown" in report([], None)
    assert "state=unknown" in report([], seal)
    outside = report(start="9999-01-01T00:00:00Z")
    assert "state=complete reason=verified sealed=15 registered=15 rates=window" in outside
    zero = report(empty_rows, empty_seal)
    assert "state=complete reason=verified sealed=0 registered=0 rates=task" in zero
    for result in (zero, outside):
        assert result.count("denominator=0 unknown:no-eligible-calls") == 4 and "0/0" not in result
    print("PASS missing, malformed, incomplete, foreign, both missing, window and zero cases")
PY
