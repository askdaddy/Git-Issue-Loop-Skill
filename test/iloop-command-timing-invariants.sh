#!/usr/bin/env bash
# #124. Offline, disposable Git repository, real host and reducers.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE ILOOP_CONTEXT ILOOP_RUN_ID ILOOP_EVENTS_FD ILOOP_CLAIM_FD ILOOP_CLAIM_REF
python3 -u - <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

root = Path.cwd()
fixtures = root/"test/fixtures"
metrics, host = [root/"scripts"/s for s in ("metrics.sh", "host.sh")]
legacy = (fixtures/"timing-v2.snapshot").read_text()
window = (fixtures/"timing-v2.window").read_text().split()
eid = {n: json.loads(raw)["event_id"] for line in legacy.splitlines()
       if line.startswith("event ") for _, n, raw in [line.split()]}


def report(data):
    return subprocess.check_output(["bash", metrics, "report", "github.com/o/r", *window],
                                   text=True, input=data)


def row(out, prefix, *expected):
    found, = [r for r in out.splitlines() if r.startswith(prefix+" ")]
    assert set(expected) <= set(found.split()), (found, expected)


def sample(n, value):
    return f"timing {n} v1 7 {eid[str(n)]} mono-ms {value}\n"


old = report(legacy)
assert old == (fixtures/"timing-v2.report").read_text()
row(old, "03 duration command", "zero-ticks=11", "precision=1000ms")
event = next(s for s in legacy.splitlines() if s.startswith("event 4 "))
bad = legacy.replace(event, event.replace('"duration_ms":0', '"duration_ms":97'))
row(report(bad), "02 rate coverage", "invalid=1", "unknown:ambiguous-events")
other = "".join(sample(n, 1000 if n%2 else 0) for n in range(1,16) if n!=4)
s = sample(4, 97)
for extra, want in [(s+s,"97ms"), ("","missing"), (s+sample(4, 2),"conflict"),
                    (s.replace("v1 7","v1 8"),"mismatch"), (s.replace(eid["4"],eid["2"]),"mismatch"),
                    ("timing 4 PRIVATE\n","invalid"), (sample(4,-1),"invalid"),
                    *[(sample(4,k), k) for k in ("no-clock","reset","negative","invalid")]]:
    out = report(legacy + extra + other)
    assert out == report(legacy + other + extra) and "PRIVATE" not in out
    assert old == "".join(l for l in out.splitlines(True)
                          if not l.startswith(("03 duration host-command","32 timing ")))
    row(out,"02 rate coverage","15/15")
    row(out,"03 duration host-command","total=15",
        *("valid=15","unknown=0") if want=="97ms" else ("valid=14","unknown=1"))
    row(out,"32 timing 1","1000ms")
    row(out,"32 timing 2","0ms")
    row(out,"32 timing 4",want)
for changed in (bad, legacy.replace(event,event.replace('"issue":"7"','"issue":"8"')),
                legacy.replace(eid["2"],eid["4"]),legacy.replace('"success"','"bad"',1)):
    out = report(changed+s)
    row(out, "02 rate coverage", "unknown:ambiguous-events")
    row(out, "32 timing 4", "unknown", "unverified-terminal")
print("PASS archived v2 15/15, old rejection, timing isolation, identity and terminal conflicts")


def invoke(*args, rc=0, **extra):
    p = subprocess.run(args, cwd=repo, env=dict(env,**extra), text=True, capture_output=True,
                       input="business input\n",timeout=40)
    assert p.returncode==rc, (p.returncode,p.stderr)
    return p


def snapshot():
    return invoke("bash",host,"snapshot",task,"--timing").stdout


def reduce(data):
    return subprocess.check_output(["bash",metrics,"host-report","2020-01-01T00:00:00Z",
                                    "2099-01-01T00:00:00Z","2099-01-01T00:00:00Z"],
                                   text=True,input=data)


def guard(**extra):
    return invoke(*call,"--capture","--timing","standard","--role","reviewer",
                  "guard","reviewer","7",**extra)


with TemporaryDirectory() as tmp:
    d=Path(tmp)
    repo=d/"repo"
    repo.mkdir()
    env=dict(os.environ,PATH=tmp+os.pathsep+os.environ["PATH"],GIT_CONFIG_GLOBAL=os.devnull,
             GIT_CONFIG_NOSYSTEM="1",ILOOP_FIXTURE_DIR=tmp,MODE="ok",TARGET="issue")
    invoke("git","init","-q")
    invoke("git","checkout","-qb","riper/7")
    invoke("git","remote","add","origin","https://github.com/o/r.git")
    task=d/"task"
    ctx=invoke("bash",host,"start",task,"7").stdout.strip()
    call=["bash",host,"call",task,ctx]
    hook=d/"preflight"
    # Bash 3.2 loads BASH_ENV before assigning the script arguments.
    hook.write_text("""trap 'trap - DEBUG; if [[ "$0" == */run.sh ]]; then sleep "$DELAY"; fi' DEBUG\n""")
    n=0
    # Independent enclosing timer also counts task binding and cleanup.
    for delay in (25,180,1050)*int(os.environ.get("ILOOP_TIMING_REPEATS","1")):
        n+=1
        t=time.perf_counter()
        guard(BASH_ENV=str(hook),DELAY=str(delay/1000))
        outer=(time.perf_counter()-t)*1000
        line=next(l for l in snapshot().splitlines() if l.startswith(f"timing {n} "))
        value=line.split()[-1]
        print(sys.platform,"delay",delay,"host",value,"outer-ms",round(outer,2))
        if value=="no-clock":
            print("SKIP native high-resolution probe unavailable")
        else:
            assert delay-1<=int(value)<=outer+1
        if delay>=1000:
            slot=task/str(n)
            assert (slot/"dispatch").read_text().split()[2] < (slot/"receipt").read_text().split()[-1]

    # Real Bash orchestration with injected Darwin/Windows clock readings.
    # Only intercept the isolated probe, leave fixture CLIs on real Python.
    stub=d/"python3"
    stub.write_text(r'''#!/usr/bin/env bash
if [[ "$1" != -I ]]; then exec "$REAL" "$@"; fi
echo tick >>"$ILOOP_FIXTURE_DIR/ticks"
[[ -z "${ILOOP_CLAIM_REF:-}" && -z "${ILOOP_CONTEXT:-}" && $# == 4 ]] || exit 44
if [[ "$SIM" == fail ]]; then echo PRIVATE >&2; exit 17; fi
exec "$REAL" -I -S -c '
import os,sys,time
from pathlib import Path
p=Path(os.environ["ILOOP_FIXTURE_DIR"])/"ticks"
second=len(p.read_text().splitlines())==2
sys.platform="changed" if second and os.environ["SIM"]=="reset" else os.environ["DOMAIN"]
time.monotonic_ns=lambda: 9999000000+(int(os.environ["MS"])*1000000 if second else 0)
exec(sys.argv[1])
' "$4"
''')
    stub.chmod(0o755)
    env.update(REAL=sys.executable,DOMAIN="darwin",SIM="ok",MS="97")
    damaged_slot=n+1
    for domain in ("darwin","win32"):
        env["DOMAIN"]=domain
        for ms,mode,want in [(0,"ok","0ms"),(97,"ok","97ms"),(1000,"ok","1000ms"),
                             (25,"ok","25ms"),(180,"ok","180ms"),(1050,"ok","1050ms"),
                             (97,"reset","reset"),(-1,"ok","negative"),(0,"fail","no-clock")]:
            (d/"ticks").write_text("")
            n+=1
            p=guard(MS=str(ms),SIM=mode)
            assert "PRIVATE" not in p.stderr+p.stdout
            row(reduce(snapshot()),f"32 timing {n}",want)
        print("PASS simulated",domain,"fixed delays across seconds, 0, reset, negative, unavailable")
    plain=invoke("bash",host,"snapshot",task).stdout
    assert "timing" not in plain
    adjacent=damaged_slot+1
    (task/str(damaged_slot)/"timing").write_text("PRIVATE\n")
    damaged=snapshot()
    assert "PRIVATE" not in damaged
    row(reduce(damaged),f"32 timing {damaged_slot}","invalid")
    row(reduce(damaged),f"32 timing {adjacent}","97ms")
    row(reduce(damaged),"02 rate delivery",f"{n}/{n}")
    assert invoke("bash",host,"snapshot",task).stdout==plain
    wrong=damaged.replace(f"timing {adjacent} v1 7",f"timing {adjacent} v1 8")
    row(reduce(wrong),f"32 timing {adjacent}","mismatch")
    bad=damaged.replace(f"receipt {adjacent} v2 7",f"receipt {adjacent} v2 8")
    row(reduce(bad),f"32 timing {adjacent}","unverified-terminal")
    row(reduce(bad),"02 rate delivery","unknown:unreliable-evidence")

    for file in ("runtime_cli.py","issue_target_cli.py"):
        shutil.copyfile(fixtures/file,d/("gh" if file=="runtime_cli.py" else file))
    (d/"gh").chmod(0o755)
    for name,value in (("notes","[]"),("reads","0"),("state",""),("changes","")):
        (d/name).write_text(value)
    hook.write_text("""trap 'trap - DEBUG; if [[ "$0" == */run.sh ]]; then
  IFS= read -r marker
  echo "$marker"
  echo "stderr preserved" >&2
fi' DEBUG
""")
    body="PRIVATE single comment"
    count=0
    for mode,rc in (("ok",0),("receipt-lost",11)):
        for flags in ([],["--timing"],["--capture"],["--capture","--timing"]):
            (d/"ticks").write_text("")
            (d/"trace").write_text("")
            p=invoke(*call,*flags,"standard","--role","developer","issue","comment","7",
                     body,SIM="fail",MODE=mode,rc=rc,BASH_ENV=str(hook))
            count+=1
            assert (d/"trace").read_text().splitlines().count('"comment"')==1
            assert json.loads((d/"notes").read_text())==[body]*count
            assert bool((d/"ticks").read_text())==(len(flags)==2)
            if not flags:
                baseline=p.stdout,p.stderr
                assert p.stdout.startswith("business input\n") and "stderr preserved" in p.stderr
            assert (p.stdout,p.stderr)==baseline
    assert "PRIVATE" not in snapshot()
    print("PASS timing corruption isolated, capture off, 8 simulated writes, stdout/stderr and rc 0/11")
PY
