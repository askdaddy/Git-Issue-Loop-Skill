#!/usr/bin/env bash
# #115: observe the public tools only. No platform credentials or live writes.
set -euo pipefail
cd "$(dirname "$0")/.."
unset ILOOP_SMOKE_REPO ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_EVENTS_FD ILOOP_CLAIM_REF PYTHONOPTIMIZE
python3 -u - <<'PY'
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path.cwd()
tool, run, ops = (str(root/"scripts"/name) for name in ("metrics.sh", "run.sh", "git-ops.sh"))
repo = "example.org/team/project"
header = f"snapshot v1 {repo} sample fixture\n"
window = ("2026-12-01T10:00:00Z", "2026-12-01T10:30:00Z", "2026-12-01T10:40:00Z")
private = ["QA-PRIVATE", "name@secret.invalid", "host-probe", "/home/private", "credential-probe", "FAKE_PRIVATE"]


def time(minute):
    return (datetime(2026, 12, 1, 10) + timedelta(minutes=minute)).strftime("%Y-%m-%dT%H:%M:%SZ")


def invoke(*args, data="", reject=False, **variables):
    cp = subprocess.run(args, input=data, text=True, env=dict(env, **variables),
                        cwd=work, capture_output=True, timeout=40)
    assert not any(x in cp.stdout+cp.stderr for x in private)
    assert (cp.returncode != 0) == reject, (args[:3], cp.returncode, cp.stderr)
    if reject:
        assert not cp.stdout
    return cp.stdout


def report(data, times=window, remote=repo, reject=False):
    return invoke("bash", tool, "report", remote, *times, data=data, reject=reject)


def row(text, prefix, *checks):
    matches = [x for x in text.splitlines() if x.startswith(prefix+" ")]
    assert len(matches) == 1, (prefix, matches)
    line, = matches
    assert all(check in line.split() for check in checks), (line, checks)
    return line


def inventory():
    return {str(p.relative_to(work)): p.read_bytes() for p in work.rglob("*") if p.is_file()}


def selection():
    for cli, host in [("gh","github.com"), ("glab","gitlab.example.com"), ("tea","gitea.example.com")]:
        target = host+"/o/r"
        invoke("git", "remote", "set-url", "origin", "https://"+target+".git")
        start = "RIPER 认领：Issue #7\n\n- 动作：claim\n- 时间戳（UTC）："+time(0)
        start += "\n- 分支：riper/7\n- 认领号：c-"+"a"*32+"\n- 标签：claimed"
        end = start.replace("认领：Issue", "释放：Issue").replace("动作：claim","动作：release")
        end = end.replace(time(0),time(10)).replace("标签：claimed", "标签：unclaimed")
        (d/"notes").write_text(json.dumps([start, "# Verify Report\n"+" ".join(private), end]))
        (d/"calls").write_text("")
        data = invoke("bash",tool,"select",target,"7")
        assert "ticket 7 partial" in data and "# 7 92 review" in data, (cli,data)
        partial = report(data,remote=target)
        row(partial,"03 duration occupancy","sum=600","valid=1")
        row(partial,"02 rate first-pass","unknown=1")
        # A human supplies reviewed facts with source locators, not a heading match.
        annotated = data.replace("ticket 7 partial","ticket 7 complete")+f"review 7 92 manual {time(20)} 1 pass none\n"
        row(report(annotated,remote=target),"02 rate first-pass","1/1")
        report(annotated,remote="elsewhere.example/o/r",reject=True)
        for fault in ("gap","read-error","no-id"):
            missing = invoke("bash",tool,"select",target,"7",MODE=fault)
            assert "ticket 7 missing" in missing and "claim 7 " not in missing, (cli, fault, missing)
        calls = [json.loads(v) for v in (d/"calls").read_text().splitlines()]
        assert any("--comments" in c for c in calls)
        assert all(c[0]==cli and c[1:3] in (["issue","view"],["pr","view"],["issues","7"],
                                                ["auth","status"],["login","list"],["comments","list"]) for c in calls), calls
        invoke("bash",tool,"select",repo,"7",reject=True)
    print("PASS Q1 selection gh/glab/tea, no mutations, partial history, missing IDs, incomplete pages, wrong origin")


def qualities():
    a = f"review 1 101 read {time(0)} 1 pass none\n"
    b = f"review 2 201 manual {time(5)} 1 fail {time(10)}\n"
    c = f"review 3 301 manual {time(25)} 1 unknown ?\n"
    second = f"review 2 202 manual {time(20)} 2 pass none\n"
    tickets = "ticket 1 complete\nticket 2 complete\nticket 3 complete\n"
    source = header+tickets
    out = report(source+a+b+c+second+b)
    assert out==report(source+second+c+b+a)
    row(out,"02 rate first-pass","total=3","valid=2","unknown=1","1/2")
    row(out,"02 rate rework","valid=2","unknown=1","1/2")
    row(out,"04 confirmed-rework-rounds","1")
    row(out,"20 decision first-pass ticket 3","unknown")
    row(out,"24 review 2 201","round=1","fail")
    row(out,"24 review 2 202","round=2","pass")
    # F6: independent redacted historical comparison, never mixed into F2.
    # Dates are synthetic offsets. Only the published round outcomes and IDs are historical.
    history = header.replace("fixture","history")+"ticket 100 complete\nticket 83 partial\n"
    first = f"review 100 7989207366 manual {time(1)} 1 fail {time(6)}\n"
    again = f"review 100 7989417567 manual {time(15)} 2 pass none\n"
    result = report(history+first*2+again+"claim 83 7095057515 read ? ?\n")
    row(result,"02 rate first-pass","0/1")
    row(result,"02 rate rework","1/1")
    row(result,"03 duration occupancy","unknown=1","sum=unknown")
    # Missing first report, a contradiction and a revision after cutoff.
    row(report(source+second),"02 rate first-pass","unknown=1","excluded=2")
    alt = a.replace("101","102").replace("pass none","fail ?")
    row(report(source+a+alt),"02 rate first-pass","unknown=1")
    before=source+a+alt+f"replace 1 review 101 102 {time(41)}\n"
    row(report(before),"02 rate first-pass","1/1")
    revised=report(before.replace(time(41),time(40)))
    row(revised,"02 rate first-pass","0/1")
    row(revised,"02 rate rework","unknown=1")
    report(source+a+alt.replace("102","101"),reject=True)
    late=report(source+b.replace(time(10),time(41)))
    row(late,"02 rate first-pass","0/1")
    row(late,"02 rate rework","unknown=1")
    earlier=report(source+b.replace(time(5),time(-1))+second)
    row(earlier,"02 rate first-pass","excluded=3","unknown:no-decidable-sample")
    print("PASS Q2 F2 1/2 first, 1/2 reworked, 1 pending; F6 two rounds, one return, missing release")


def intervals():
    source=header+"ticket 7 complete\n"
    r,s="r-"+"a"*32,"r-"+"b"*32
    phase=f"phase 7 1 read {time(-5)} {time(35)} execute full\n"
    wait=f"wait 7 2 read {time(5)} {time(10)} {r} {s} {r}\n"
    block=f"block 7 3 read {time(10)} {time(20)}\n"
    facts = source+phase+wait+block*2+f"block 7 4 read {time(15)} {time(20)}\n"
    for key,a,b,id1 in [("1",-5,10,60),("2",15,35,70)]:
        facts+=f"claim 7 {id1} read {time(a)} c-{key*32}\nrelease 7 {id1+1} read {time(b)} c-{key*32}\n"
    out=report(facts)
    assert report(header+"\n".join(sorted(facts.splitlines()[1:],reverse=True))+"\n")==out
    for name,n in [("execute",1800),("wait",300),("block",600),("execute-net",900)]:
        row(out,"03 duration "+name,"sum="+str(n),"valid=1","precision=1s")
    row(out,"03 duration occupancy","valid=2","sum=1500")
    row(out,"21 interval occupancy 7 60","600")
    row(out,"21 interval occupancy 7 70","900")
    overlap=report(facts.replace(wait,wait.replace(time(10),time(15))))
    row(overlap,"03 duration wait","sum=300")
    row(overlap,"03 duration execute-net","sum=900")
    for bad in [facts.replace(s+" "+r,s+" "+s), facts.replace(block,block.replace(time(20),"?"))]:
        row(report(bad),"03 duration execute","sum=1800")
        row(report(bad),"03 duration execute-net","sum=unknown","unknown=1")
    opened=report(source+phase.replace(time(35),"?")+block.replace(time(20),"?"))
    for kind in ("execute","block"):
        row(opened,"03 duration "+kind,"sum=unknown","unknown=1")
    repeated=report(source+phase.replace(time(35),time(5))+f"phase 7 5 read {time(20)} {time(30)} execute full\n")
    row(repeated,"03 duration execute","valid=2","sum=900","mean=450.000")
    print("PASS Q3 F3 stage 1800, wait 300, block 600, net 900s; 2 pairs; gaps, overlap and wrong predecessor")


def rules():
    for rule in ("enter","close"):
        sample=header+"".join(f"ticket {i} complete\n" for i in range(1,5))
        terms=[f"{rule} {i} {i} manual {time(1)} {value}\n"
               for i,value in enumerate([time(-1),"breach","?","na"],1)]
        raw=sample+"".join(terms)
        out=report(raw+terms[1])
        row(out,"02 rate "+rule,"total=4","excluded=1","yes=1","no=1","unknown=1","1/2")
        changed=report(raw.replace("breach",time(-1)))
        row(changed,"02 rate "+rule,"2/2")
        delta=set(changed.splitlines())^set(out.splitlines())
        assert len(delta)==4 and all(rule in l for l in delta)
        row(report(sample+terms[2]),"02 rate "+rule,"unknown:no-decidable-sample")
        row(report(sample+terms[0].replace(time(-1),time(2))),"02 rate "+rule,"no=1")
    print("PASS Q4 F4 both rules 1/2 -> 2/2, four changed lines, unknown-only has no rate")


def coverage():
    def now(offset=0):
        return (datetime.now(timezone.utc)+timedelta(days=offset)).strftime("%Y-%m-%dT%H:%M:%SZ")
    times=(now(-1),now(1),now(1))
    ctx=invoke("bash",run,"start","7").strip()
    base=header+"ticket 7 partial\nledger complete full\n"
    events={}
    for i in range(1,5):
        version="v1" if i==1 else "v2"
        base+=f"call 7 {i} read {now()} {version} guard on\n"
        entry=[ops] if i==1 else [run,"--context",ctx]
        invoke("bash","-c",'exec 3>"$ILOOP_FIXTURE_DIR/emitted"; exec bash "$@"',"qa",*entry,
               "--role","reviewer","guard","reviewer","7",ILOOP_EVENTS_FD="3")
        raw=(d/"emitted").read_text().strip()
        event=json.loads(raw)
        assert event["schema"]=="iloop.runtime."+version and event["issue"]=="7"
        events[i]=f"event {i} {raw}\n"
    for i,action in enumerate(["v2 guard off","v2 issue.comment nested","v1 issue.close on"],5):
        base+=f"call 7 {i} read {now()} {action}\n"
    def check(data,*want):
        report_text=report(data,times)
        row(report_text,"02 rate coverage",*want)
        assert "p95" not in report_text.lower()
        return report_text
    captured=events[3]+events[1]+events[1]+events[2]
    a=check(base+captured,"3/4","expected=4","excluded=3","uncovered=1")
    assert a==report(base+events[2]+events[1]+events[3],times)
    row(a,"30 call 7 4","uncovered")
    row(a,"03 duration command","precision=1000ms","valid=3")
    done=check(base+events[4]+captured,"4/4")
    assert all("call" in l or "command" in l for l in set(a.splitlines())^set(done.splitlines()))
    check(base,"0/4")
    check(base.replace("complete full","complete missing"),"unknown:capture-unavailable")
    check(base.replace("ledger complete full\n","")+captured,"unknown:no-reliable-ledger")
    check(base.replace("guard on","guard off"),"unknown:no-eligible-calls")
    for bad in [events[1].replace("event 1","event 4"), events[1].replace("success","failed"),
                events[4].replace("event 4","event 9"), 'event 4 {"schema":"bad"}\n',
                events[4].replace('"action":"guard"','"action":"issue.status"')]:
        check(base+captured+bad,"unknown:ambiguous-events")
    changed=events[1].replace(json.loads(events[1].split(" ",2)[2])["event_id"],"unknown")
    check(base+changed,"unknown:ambiguous-events")
    print("PASS Q4 F5 v1/v2 independent slots 3/4 -> 4/4, 0/4, orphan/conflict, capture missing")

    # Exercise the real optional v2 extension. Denial must precede any CLI
    # invocation. The slot measures call coverage, not remote mutations.
    ledger=base+f"call 7 8 read {now()} v2 issue.close on\n"+captured+events[4]
    invoke("bash","-c",'exec 3>"$ILOOP_FIXTURE_DIR/emitted"; exec bash "$@"',"qa",
           run,"--context",ctx,"--role","developer","issue","close","7",
           ILOOP_EVENTS_FD="3",reject=True)
    raw=(d/"emitted").read_text()
    extended=json.loads(raw)
    extra=["write_exit_code","audit_exit_code","audit_verification","claim_ref_state"]
    assert list(extended)[-4:]==extra and all(extended[k]=="unknown" for k in extra)
    assert extended["result"]=="denied" and extended["side_effects"]=="none"
    assert invoke("bash",run,"events",data=raw*2)==raw
    def encoded(values):
        return "event 8 "+json.dumps(values,separators=(",",":"))+"\n"
    check(ledger+"event 8 "+raw,"5/5","invalid=0")
    check(ledger+encoded({k:v for k,v in extended.items() if k not in extra}),"5/5","invalid=0")
    for change in (dict(write_exit_code="0"),dict(audit_exit_code=256),
                   dict(audit_verification="garbage"),dict(claim_ref_state="QA-PRIVATE"),
                   dict(action="guard"),dict(other=0)):
        check(ledger+encoded(dict(extended,**change)),"unknown:ambiguous-events","invalid=1")
    print("PASS #121 mixed legacy and extended v2, denied before CLI, malformed extensions rejected")


def boundaries():
    facts=header
    for i,m in enumerate([-5,0,25,30],1):
        facts+=f"ticket {i} complete\nreview {i} {i} manual {time(m)} 1 pass none\n"
    a=report(facts)
    row(a,"02 rate first-pass","2/2","excluded=2")
    b=report(facts,tuple(t.replace("T10","T18").replace("Z","+08:00") for t in window))
    assert a.splitlines()[1:]==b.splitlines()[1:]
    for bad in [time(30),time(31),time(0)[:-1],"2026-02-29T00:00:00Z",time(0)[:-1]+"+16:00"]:
        report(facts,(bad,*window[1:]),reject=True)
    report(facts,(*window[:2],time(29)),reject=True)
    print("PASS Q1 F1 adjacent boundaries, equivalent offsets, invalid date/zone/range/cutoff")


def privacy():
    before=inventory()
    for file in ["README.md","README_CN.md"]:
        example,=[s for s in re.findall(r"```bash\n(.*?)```",(root/file).read_text(),re.S)
                  if "metrics.sh report" in s]
        assert example.startswith("bash scripts/metrics.sh report ")
        args,text=example.split("<<'DATA'\n")
        snapshot=text.removesuffix("DATA\n")
        out=report(snapshot,tuple(args.replace("\\\n"," ").split()[4:]))
        row(out,"02 rate coverage","unknown:no-reliable-ledger")
        row(out,"02 rate first-pass","1/2")
        row(out,"02 rate rework","1/2")
    for probe in private:
        report(header+"ticket 1 complete\nreview 1 12 read "+time(7)+" 1 pass "+probe+"\n",reject=True)
        report(header+"# "+probe+"\nticket 1 partial\nevent 1 "+probe+"\n")
    report(header+"ticket 1 complete\n"+"$(touch QA-PRIVATE)\n",reject=True)
    assert inventory()==before and not (d/"feedback").exists()
    print("PASS Q5 both README examples, private values withheld, no repository or queue writes")


with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp)
    work=d/"repo"; work.mkdir()
    env=dict(os.environ,PATH=str(d)+os.pathsep+os.environ["PATH"],PYTHONDONTWRITEBYTECODE="1",
             ILOOP_FIXTURE_DIR=str(d),ILOOP_FEEDBACK_DIR=str(d/"feedback"),HOME=str(d),
             MODE="ok",TARGET="issue",OLD="riper-review",ISSUE_BODY=" ".join(private))
    for cli in ("gh","glab","tea"):
        shutil.copyfile(root/"test/fixtures/runtime_cli.py",d/cli)
        (d/cli).chmod(0o755)
    shutil.copy(root/"test/fixtures/issue_target_cli.py",d)
    (d/"reads").write_text("0")
    (d/"state").write_text("p2\nriper-verified\n")
    invoke("git","init","-q")
    invoke("git","checkout","-qb","riper/7")
    invoke("git","remote","add","origin","https://github.com/o/r.git")
    for cli in ("gh","glab","tea"):
        assert shutil.which(cli,path=env["PATH"])==str(d/cli)
    selection()
    calls=(d/"calls").read_bytes()
    boundaries()
    qualities()
    intervals()
    rules()
    coverage()
    privacy()
    assert (d/"calls").read_bytes()==calls
PY
