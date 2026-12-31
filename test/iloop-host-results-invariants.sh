#!/usr/bin/env bash
# #130. Black-box host, offline commands and distribution-only replay.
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
host = root/"scripts/host.sh"
metrics = root/"scripts/metrics.sh"
window = ("1971-01-01T00:00:00Z", "2099-01-01T00:00:00Z", "2099-01-01T00:00:00Z")
platforms = {"gh":"github.com", "glab":"gitlab.example.com", "tea":"gitea.example.com"}
private = "FAKE_PRIVATE /home/private @test-identity token=QA_SECRET"


def invoke(*args, rc=0, data="", **extra):
    p = subprocess.run(args, cwd=repo, input=data, capture_output=True, text=True,
                       env=dict(env, **extra), timeout=90)
    assert p.returncode == rc, (args[:2], p.returncode, rc)
    return p


def script(*args, **opts):
    return invoke("bash", *args, **opts).stdout


def report(text):
    return script(metrics, "host-report", *window, data=text)


def line(text, prefix, *words):
    row, = [r for r in text.splitlines() if r.startswith(prefix+" ")]
    assert all(w in row.split() for w in words), (row, words)
    return row


def clean(text):
    assert all(x not in text for x in [str(tmp), *private.split(), "secret.invalid", "v1:7:", "RIPER 认领"])
    assert not re.search(r'c-[0-9a-f]{32}', text)


def guard_trials():
    task = tmp/"guards"
    ctx = script(host, "start", task, "7").strip()
    guard = ("standard","--role","reviewer","guard","reviewer","7")
    for i in range(1,42):
        if i==41:
            invoke("git","checkout","-qb","riper/8")
        script(host,"call",task,ctx,"--capture",*(["--timing"] if i==1 else []),
               *guard, rc=int(i==41))
    invoke("git","checkout","-qb","riper/7")
    snapshot = script(host,"snapshot",task,"--results","--timing")
    out = report(snapshot)
    line(out,"02 rate delivery","41/41")
    line(out,"02 rate attribution","41/41")
    line(out,"04 commands","applicable=41","known=41","unknown=0","failed=1","success_share=40/41")
    line(out,"33 command 41","failed","process_exit_code=1","exit_code=1","verification=na")
    assert out.count(" guard failed ")==1
    old = script(host,"snapshot",task,"--timing")
    assert "outcome " not in old and "process " not in old
    line(report(old),"04 commands","unknown:no-results")
    print("PASS Q1 real guard 40/41, slot 41 exit 1, delivery and attribution 41/41")

    # Exercise the extension independently of base records and valid timing.
    header,*rows = snapshot.splitlines()
    assert report("\n".join([header,*reversed(rows),*rows]))==out
    base = [r for r in out.splitlines() if not r.startswith(("04 ","33 "))]
    def replace(prefix, change, reason, *words):
        raw = line(snapshot,prefix)
        damaged = report(snapshot.replace(raw+"\n",change(raw)+"\n"))
        line(damaged,"33 command 1","unknown","reason="+reason,*words)
        line(damaged,"04 commands","known=40","success_share=39/41")
        assert [r for r in damaged.splitlines() if not r.startswith(("04 ","33 "))]==base
        clean(damaged)

    replace("process 1",lambda r:r[:-1]+"1","exit-conflict","process_exit_code=1","exit_code=0")
    replace("outcome 1",lambda r:r.replace("success","failed"),"result-conflict")
    replace("outcome 1",lambda r:r.replace("success","QA_SECRET"),"invalid-outcome")
    replace("process 1",lambda r:r[:-1]+"256","invalid-process")
    replace("outcome 1",lambda r:"","missing-outcome","process_exit_code=0")
    replace("process 1",lambda r:"","missing-process","exit_code=0")
    replace("outcome 1",lambda r:r+"\n"+r.replace("success","failed"),"conflicting-outcome")
    replace("outcome 1",lambda r:re.sub("t-[0-9a-f]{32}", "t-"+"0"*32,r),"misbound-outcome")
    replace("process 1",lambda r:re.sub("r-[0-9a-f]{32}", "r-"+"0"*32,r),"misbound-process")
    replace("outcome 1",lambda r:line(snapshot,"outcome 2").replace("outcome 2 ","outcome 1 "),"wrong-event")

    for data, reason in [
        (snapshot.replace("finish 1 completed","finish 1 interrupted"),"interrupted"),
        (snapshot.replace("finish 1 completed reliable","finish 1 completed failed"),"capture-failed"),
        (snapshot.replace(line(snapshot,"receipt 1"),""),"missing-receipt"),
        (snapshot.replace(line(snapshot,"receipt 1"),line(snapshot,"receipt 1")[:-20]+"2100-01-01T00:00:00Z"),"after-cutoff"),
        (snapshot.replace(line(snapshot,"receipt 1"),line(snapshot,"receipt 1").replace(ctx.split(":")[2],"r-"+"0"*32)),"wrong-run")]:
        line(report(data),"33 command 1","unknown","reason="+reason)
    missing = report(snapshot.replace(line(snapshot,"dispatch 1"),""))
    line(missing,"04 commands","applicable=unknown","success_share=unknown:missing-dispatch")
    (task/"1/outcome").write_text(private+"\n")
    damaged = script(host,"snapshot",task,"--timing","--results")
    clean(damaged)
    line(report(damaged),"33 command 1","unknown","reason=invalid-outcome")
    assert script(host,"snapshot",task,"--timing")==old

    task=tmp/"excluded"
    ctx=script(host,"start",task,"7").strip()
    script(host,"call",task,ctx,*guard)
    script(host,"call",task,ctx,"--capture","direct",*guard[1:])
    data=script(host,"snapshot",task,"--results")
    assert not any(r.startswith(("outcome ","process ")) for r in data.splitlines())
    line(report(data),"04 commands","applicable=0","success_share=unknown:no-eligible-calls")
    print("PASS Q4 repeated/reordered, conflicts, binding, cutoff, legacy, off/v1 and local corruption")


def fixture(tool):
    d=tmp/tool
    d.mkdir()
    local=d/"repo"
    local.mkdir()
    opts=dict(env, ILOOP_FIXTURE_DIR=str(d), PATH=str(d)+os.pathsep+env["PATH"],
              GIT_EXE=shutil.which("git"), TARGET="issue", OLD="riper-plan")
    for args in (["init","-q","-b","riper/7"],["remote","add","origin",f"https://{platforms[tool]}/o/r.git"]):
        subprocess.run(["git",*args],cwd=local,env=opts,check=True)
    shutil.copy(root/"test/fixtures/issue_target_cli.py",d)
    for name in platforms:
        shutil.copyfile(root/"test/fixtures/runtime_cli.py",d/name)
        (d/name).chmod(0o755)
    def run(*args, rc=0, **extra):
        p=subprocess.run(["bash",*args],cwd=local,env=dict(opts,**extra),capture_output=True,
                         text=True,timeout=120)
        assert p.returncode==rc,(tool,args[:2],rc,p.returncode)
        return p
    task=d/"task"
    ctx=run(host,"start",task,"7").stdout.strip()
    def call(mode,args,rc,capture=True,**extra):
        for name,value in dict(state="",notes="[]",trace="",reads="0",calls="",changes="").items():
            (d/name).write_text(value)
        (d/"closed").unlink(missing_ok=True)
        flags=["--capture"] if capture else []
        p=run("-c",'exec 4>../ref; exec bash "$@"',"probe",host,"call",task,ctx,*flags,
              "standard","--role",*args,rc=rc,MODE=mode,**extra)
        return p.stdout,p.stderr,(d/"trace").read_text().splitlines()
    close=("reviewer","issue","close","7")
    comment=("developer","issue","comment","7",private)
    writes=[("receipt-lost",close,11,11,"partial","confirmed"),
            ("silent",close,0,1,"partial","mismatch"),
            ("receipt-lost",comment,11,11,"failed","unknown")]
    for mode,args,_,rc,_,_ in writes:
        off=call(mode,args,rc,False)
        on=call(mode,args,rc)
        assert on==off and on[2].count(json.dumps(args[2]))==1, (tool,mode)
        if args==comment:
            assert json.loads((d/"notes").read_text())==[private]
        else:
            assert (d/"closed").exists()==(mode=="receipt-lost")
    claim=("planner","issue","claim","7","claim")
    for mode,rc,channel in [("ok",1,False),("ok",0,True),("audit-fail",11,True)]:
        stdout,stderr,trace=call(mode,claim,rc,ILOOP_CLAIM_FD="4" if channel else "")
        assert trace.count('"comment"')==1 and (d/"state").read_text().strip()=="riper-claimed"
        assert bool((d/"ref").read_bytes())==(rc==0)
        clean(stdout+stderr)
    call("ok",("developer",*close[1:]),1)
    assert not (d/"closed").exists()
    data=run(host,"snapshot",task,"--results").stdout
    out=report(data)
    for f in task.rglob("*"):
        if f.is_file(): clean(f.read_text())
    clean(data+out)
    for i,(_,_,raw,rc,verdict,check) in zip((2,4,6),writes):
        line(out,f"33 command {i}",verdict,f"write_exit_code={raw}",f"exit_code={rc}",
             f"process_exit_code={rc}",f"verification={check}","claim_ref_state=na")
    line(out,"33 command 7","partial","claim_ref_state=withheld","verification=confirmed",
         "audit_verification=confirmed","audit_exit_code=0","process_exit_code=1")
    line(out,"33 command 8","success","claim_ref_state=available")
    line(out,"33 command 9","partial","audit_exit_code=11","audit_verification=mismatch")
    line(out,"33 command 10","denied")
    line(out,"04 commands","applicable=7","success=1","failed=1","partial=4","denied=1","unknown=0")
    print("PASS Q2/Q3",tool,"single writes, off/on parity, audit, private handoff, denial and redaction")



def distribution():
    bundle=tmp/"installed"
    for path in json.loads((root/"skill-manifest.json").read_text())["skill"]["requiredPaths"]:
        target=bundle/path
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy(root/path,target)
    for filename,heading in [("README.md","### Locate a failed command"),("README_CN.md","### 从宿主报告定位失败")]:
        probe=(root/filename).read_text().split(heading)[1].split("```bash\n")[1].split("```")[0]
        cp=subprocess.run(["bash"],text=True,cwd=bundle,env=env,input=probe,
                          capture_output=True,timeout=90)
        assert cp.returncode==0,(filename,cp.returncode)
        line(cp.stdout,"33 command 1","failed","exit_code=1","process_exit_code=1")
        assert "success_share=0/1" in cp.stdout and "unknown:no-results" in cp.stdout
    print("PASS Q5 distribution-only copy, EN and CN failure and legacy examples")


def duplicate_terminals():
    task=tmp/"repeated"
    ctx=script(host,"start",task,"7").strip()
    hook=tmp/"repeat"
    # Triplicate one real terminal on fd 3 without repeating the command.
    hook.write_text(r"""
repeat() {
    [[ "$0" == */run.sh ]] || return 0
    if [[ -n ${BLOCK:-} ]]; then mkdir "$BLOCK"; fi
    exec 3> >(awk '{print; print; print}' >&3)
}
trap 'trap - DEBUG; repeat' DEBUG
""")
    args=("bash",host,"call",task,ctx,"--capture","standard","--role","reviewer","guard","reviewer","7")
    ok=invoke(*args,BASH_ENV=str(hook))
    snap=script(host,"snapshot",task,"--results")
    assert snap.count("receipt ")==1 and "duplicate 1 v1 2\n" in snap
    out=report(snap)
    line(out,"06 action guard","matched=1","attributed=1","duplicates=2")
    line(out,"31 duplicate 1","extra=2")
    line(out,"04 commands","success_share=1/1")
    clean(snap+out)
    blocked=invoke(*args,BASH_ENV=str(hook),BLOCK=str(task/"2/duplicate"))
    assert (ok.stdout,ok.stderr)==(blocked.stdout,blocked.stderr)
    assert (task/"2/finish").read_text().strip()=="finish 2 completed failed"
    print("PASS #131 one delivery, two extra terminals, duplicate storage fault preserves business result")


def storage_faults():
    task=tmp/"faults"
    ctx=script(host,"start",task,"7").strip()
    hook=tmp/"fault"
    # Obstruct only the optional files between slot reservation and launch.
    # Bash 3.2 sources BASH_ENV before setting the script name.
    hook.write_text("""trap 'trap - DEBUG; if [[ "$0" == */run.sh ]]; then mkdir "$SLOT/process" "$SLOT/outcome"; fi' DEBUG
""")
    args=("bash",host,"call",task,ctx,"--capture","standard","--role","reviewer","guard","reviewer","7")
    a=invoke(*args)
    b=invoke(*args,BASH_ENV=str(hook),SLOT=str(task/"2"))
    assert (a.stdout,a.stderr)==(b.stdout,b.stderr)
    assert (task/"2/process").is_dir() and (task/"2/outcome").is_dir()
    snap=script(host,"snapshot",task,"--results")
    out=report(snap)
    line(out,"02 rate delivery","2/2")
    line(out,"02 rate attribution","2/2")
    line(out,"04 commands","known=1","unknown=1","success_share=1/2")
    line(out,"33 command 2","unknown","reason=invalid-outcome")
    clean(snap+out)
    print("PASS Q5 unavailable process and outcome paths preserve streams, rc and delivery")


with TemporaryDirectory(prefix="QA_SECRET-") as temp:
    tmp=Path(temp)
    repo=tmp/"repo"
    repo.mkdir()
    env=dict(HOME=str(tmp),PATH=os.environ["PATH"],TMPDIR=str(tmp),GIT_ALLOW_PROTOCOL="none",
             GIT_CONFIG_NOSYSTEM="1",PYTHONDONTWRITEBYTECODE="1")
    invoke("git","init","-q","-b","riper/7")
    with ThreadPoolExecutor(3) as pool:
        jobs=[pool.submit(fixture,t) for t in platforms]
        distribution()
        duplicate_terminals()
        storage_faults()
        guard_trials()
        for job in jobs: job.result()
PY
