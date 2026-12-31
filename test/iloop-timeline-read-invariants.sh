#!/usr/bin/env bash
# #123 Q1. Drive the public selector in an offline repository, then replay its actual output.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE
python3 -u - <<'PY'
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path.cwd()
tool = root / "scripts/metrics.sh"
window = ("2025-12-01T10:00:00Z", "2025-12-01T10:30:00Z", "2025-12-01T10:40:00Z")
secret = "PRIVATE-author /home/PRIVATE-path PRIVATE-body token=PRIVATE-key c-" + "a"*32
stamp = "2025-12-01T18:00:00.234+08:00"


def run(*args, data="", reject=False):
    p = subprocess.run(args, cwd=work, env=env, input=data, capture_output=True, text=True, timeout=30)
    assert all(x not in p.stdout+p.stderr for x in secret.split()+["PRIVATE", str(home)])
    assert bool(p.returncode) == reject and (not reject or not p.stdout), (cli, args[:3], p.returncode)
    return p.stdout


def collect(queue, issue="7", reject=False, remote=None):
    (home/"queue").write_text(json.dumps(queue))
    (home/"calls").write_text("")
    raw = run("bash", tool, "timeline", remote or repo, *issue.split(), reject=reject)
    assert (home/"calls").read_text() == "ok\n"*len(queue), (cli, "GET allowlist", len(queue))
    return raw


def select(queue, **opts):
    raw = collect(queue, **opts)
    if raw:
        report = run("bash", tool, "report", repo, *window, data=raw)
        for row in raw.splitlines()[2:]:
            assert ("12 " if row.startswith("stream ") else "13 ")+row in report.splitlines()
    return raw.splitlines()[1:]


def page(path, body, n=1, hints=""):
    endpoint = f"{base}/{path}?{size}&page={n}"
    response = f"HTTP/2 200 OK\r\nX-Page: {n}\r\nX-Private: {secret}\r\n{hints}\r\n"
    return [*get, "--include", endpoint, *flags], response, body


def check(rows, source, result):
    match, = [r.split() for r in rows if r.startswith(f"stream 7 {source} ")]
    assert [match[3], *match[5:]] == result.split(), (cli, source, result, match)


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    work = home/"repo"
    work.mkdir()
    env = dict(HOME=tmp, PATH=tmp, GIT_CONFIG_NOSYSTEM="1", GH_REPO="other/repo", GITLAB_REPO="other/repo")
    for name in ("python3", "git", "bash", "awk", "dirname", "tr", "date", "cat", "sort"):
        (home/name).symlink_to(shutil.which(name))
    for cli in ("gh", "glab", "tea"):
        shutil.copyfile(root/"test/fixtures/timeline_cli.py", home/cli)
        (home/cli).chmod(0o700)
    run("git", "init", "-q")
    repo = "codeberg.org/o/r"
    run("git", "remote", "add", "origin", "https://"+repo+".git")
    assert select([]) == ["ticket 7 missing"]  # tea without jq
    for bad in ("0", "07", "-1", "7 8.5"):
        select([], issue=bad, reject=True)
    select([], remote="github.com/o/r", reject=True)
    run("git", "remote", "add", "extra", "https://github.com/o/r.git")
    select([], reject=True)
    run("git", "remote", "remove", "extra")
    if not shutil.which("jq"):
        print("SKIP three-platform projection tests need local jq")
        raise SystemExit
    (home/"jq").symlink_to(shutil.which("jq"))

    gaps = []
    for cli, repo, suffix in (("gh","github.com/o/r","/pull/"), ("tea","codeberg.org/o/r","/pulls/"),
                              ("glab","gitlab.com/o/sub/r","/-/merge_requests/")):
        run("git", "remote", "set-url", "origin", "https://"+repo+".git")
        web = "https://"+repo
        gl, tea = cli=="glab", cli=="tea"
        base = ("projects/o%2Fsub%2Fr" if gl else "repos/o/r")+"/issues/7"
        size = "limit=50" if tea else "per_page=100"
        flags = [] if tea else ["--jq"]
        get = [cli, "api", *(["--remote","origin"] if tea else ["--hostname", repo.split("/")[0]]), "-X", "GET"]
        num, url = ("iid", "web_url") if gl else ("number", "html_url")
        meta = {num:7, url:web+("/-/issues/7" if gl else "/issues/7"), "id":70, "title":secret}
        if gl:
            meta["project_id"] = 5
        first = ([*get,base,*flags], "", meta)
        for wrong in ({num:8}, {url:meta[url].replace("/o/", "/other/")}, {"merge_request" if gl else "pull_request":{}}):
            assert select([(*first[:2],dict(meta,**wrong))]) == ["ticket 7 missing"]

        link = web+suffix
        e = dict(created_at=stamp, user={"login":secret})
        label = dict(e, label={"name":"riper-review"})
        comment = dict(e, updated_at=stamp, body=secret+" "+link+"8")
        close = dict(e, id=11, state="closed", resource_id=70) if gl else dict(e, id=11, **({"type":"close"} if tea else {"event":"closed"}))
        reopen = dict(id=12, created_at="2025-12-01T10:05:00Z")
        if gl:
            path, state = "resource_state_events", "gl-state"
            p1 = [dict(reopen, state="opened"), dict(e, id=10, state="opened", created_at="2025-12-01T09:00:00Z")]
            p2 = [close]
            end = "X-Total-Pages: 1\r\n"
            other = [
                page("resource_label_events",[dict(label,id=21,action="add"),dict(label,id=22,action="remove")],hints=end),
                page("notes",[dict(comment,id=31,system=False,noteable_id=70),dict(e,id=32,system=True)],hints=end),
                page("related_merge_requests",[dict(e,id=41,iid=9,project_id=5,web_url=link+"9")],hints=end),
            ]
        else:
            path, state, other = "timeline", cli, []
            ref = dict(number=9, html_url=link+"9", pull_request={})
            p1 = [close, dict(label,id=21,**({"type":"label","body":"1"} if tea else {"event":"labeled"})),
                  dict(comment,id=31,**({"type":"comment"} if tea else {"event":"commented"}))]
            p2 = [dict(reopen, **({"type":"reopen"} if tea else {"event":"reopened"})),
                  dict(label,id=22,**({"type":"label","body":""} if tea else {"event":"unlabeled"})),
                  dict(e,id=41,type="pull_ref",ref_issue=ref) if tea else dict(e,event="cross-referenced",source={"issue":ref})]
        one = page(path, p1, hints='Link: <https://unused.invalid/?page=2>; rel="next"\r\n')
        two = page(path, p2, 2, f"X-Total-Count: {len(p1+p2)}\r\n")
        rows = select([first,one,two,*other], issue="7 7")
        check(rows, state, "2 complete ok")
        expected = ["ticket 7 partial"]
        for part, i, value in (("state",11,"close -"),("state",12,"reopen -"),("label",21,"add review"),
                               ("label",22,"drop review"),("note",31,"note 8"),("note",32,"system -"),("mr",41,"pr 9")):
            if i==32 and not gl:
                continue
            s = "gl-"+part if gl else cli
            t = "2025-12-01T10:05:00Z" if i==12 else window[0]
            expected.append("candidate 7 gh 9" if i==41 and cli=="gh" else f"point 7 {s} {i} {t} {value}")
        if gl:
            for s in ("gl-label","gl-note","gl-mr"):
                check(rows,s,"1 complete ok")
        assert sorted(r for r in rows if not r.startswith("stream ")) == sorted(expected), cli
        for failed in (None, [dict(close, **({"resource_id":71} if gl else {"issue":{"number":8}}))]):
            rows = select([first,page(path,failed),*other])
            check(rows,state,"0 missing unavailable")
            assert not any(" close " in r for r in rows)
        for failed in (None, [], p1):
            rows = select([first,one,page(path,failed,2),*other])
            check(rows,state,"1 partial page")
            assert any(r.endswith(" note 8") for r in rows)
        rows = select([first,page(path,[close,dict(close,id=None)],hints="X-Total: 2\r\n"),*other])
        check(rows,state,"1 partial field")
        assert f"point 7 {state} 11 {window[0]} close -" in rows
        print("PASS",cli,"GET scope, target, ordinary pagination, failures, privacy, report")

        # #132. Replay the two links from #122. Only #127 may trigger a detail GET.
        source = "gl-note" if gl else cli
        sha = "b"*40
        header = "<!-- iloop-summary run_id=unknown node=5 -->\r\n"
        marker = f"<!-- iloop-delivery v1 7 1 106 {sha} {repo} 127 main riper/7 -->"
        note = other[1][2][0] if gl else p1[2]
        qa = dict(note, id=106, body=header+f"<!-- iloop-qa v1 7 1 pass {sha} -->\r\n"+secret)
        delivered = "2025-12-01T10:01:00Z"
        closed = dict(close, id=108, created_at="2025-12-01T10:02:00Z")
        endpoint = base.split("/issues/")[0]+("/merge_requests/" if gl else "/pulls/")+"127"
        project = {"full_name":"o/r"}
        detail = {num:127, url:link+"127", "created_at":stamp, "title":secret}
        if gl:
            detail.update(source_project_id=5, target_project_id=5, source_branch="riper/7",
                          target_branch="main", sha=sha)
        else:
            detail.update(head=dict(ref="riper/7",repo=project,sha=sha),base=dict(ref="main",repo=project))

        def evidence(links=(126,127), line=marker, edited=False, changes=None, defect=None):
            body = header+line+"\n"+secret+" "+" ".join(link+str(n) for n in links)
            msg = dict(note, id=107, body=body, created_at=delivered,
                       updated_at=window[1] if edited else delivered)
            notes = [msg,qa]
            queue = [first,page(path, [closed] if gl else [closed,*notes], hints="X-Total-Pages: 1\r\n")]
            if gl:
                queue += [other[0],page("notes",notes,hints=end),other[2]]
            if not defect:
                queue.append(([*get,endpoint,*flags], "", dict(detail,**(changes or {}))))
            raw = collect(queue)
            assert f"qa 7 {source} 106 v1 1 pass {sha}\n" in raw
            assert all(f"candidate 7 {source} {n}\n" in raw for n in links)
            if defect:
                assert f"defect 7 {source} 107 delivery {defect}\n" in raw
            result = run("bash",tool,"report",repo,*window,data=raw)
            row, = [x for x in result.splitlines() if x.startswith("16 delivery 7 108 ")]
            return row

        for links in [(126,127),(127,126),(125,127,126)]:
            assert evidence(links)==f"16 delivery 7 108 mode=structured note=107 qa=106 round=1 pr=127 sha={sha} yes prior-evidence"
        for change, reason in [
            ({num:126}, "wrong-pr"), ({"created_at":window[1]}, "late-pr"),
            ({"source_project_id":9} if gl else {"head":dict(detail["head"],repo={"full_name":"other/r"})}, "wrong-repo"),
            ({"target_branch":"other"} if gl else {"base":dict(detail["base"],ref="other")}, "wrong-branch"),
            ({"sha":"d"*40} if gl else {"head":dict(detail["head"],sha="d"*40)}, "wrong-sha"),
            ({"sha":None} if gl else {"head":None}, "missing-field")]:
            assert evidence(changes=change).endswith(" unknown "+reason), (cli,reason)
        for line, reason in [(marker, "edited"), (marker+"\n"+marker, "duplicate"),
                             (marker.replace(repo,"other.invalid/o/r"), "wrong-repo"),
                             (marker.replace("riper/7","riper/8"), "wrong-branch")]:
            assert evidence(line=line,edited=reason=="edited",defect=reason).endswith(" unknown "+reason)
        print("PASS",cli,"#132 two links, order, QA ID, detail checks, defects, GET allowlist and redaction")

        # Raw counts agree with the server total, but stable IDs expose missing history.
        a, b, c = [dict(close,id=i) for i in (51,52,53)]
        total = "X-Total-Count: 4\r\n"
        for fault, second in (("reordered", [b,a]), ("overlap", [b,c])):
            rows = select([first,page(path,[a,b],1,total),page(path,second,2,total),*other])
            assert all(f"point 7 {state} {i} {window[0]} close -" in rows for i in (51,52))
            source, = [r for r in rows if r.startswith(f"stream 7 {state} ")]
            if " partial " not in source:
                gaps.append((cli, fault, source.split()[-2:]))
    assert not gaps, ("cross-page duplicates must downgrade the stream", gaps)
    print("PASS cross-page overlap and reordered duplicates")
PY
