#!/usr/bin/env python3
"""Isolated PR store for the integration tests. Only gh/glab expose a head SHA."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

tool, args = sys.argv[1], sys.argv[2:]
directory = Path(os.environ["CASE_DIR"])
platform = directory.name
mode = os.environ["FAULT"]
detail = directory / "prs"
assert tool == platform


def option(flag):
    return args[args.index(flag)+1] if flag in args else ""


def trace(action):
    with (directory / "trace").open("a") as log:
        print(action, file=log)


def url(number):
    suffix = {"gh": "pull", "glab": "-/merge_requests", "tea": "pulls"}[tool]
    return f'https://{os.environ["REPO"]}/{suffix}/{number}'


def project(pr):
    n, link, state, base, head, oid, same = pr
    if tool == "gh":
        return dict(number=n, url=link, state=state, baseRefName=base, headRefName=head,
                    headRefOid=oid, isCrossRepository=not same)
    if tool == "glab":
        return dict(iid=n, web_url=link, state=state, target_branch=base,
                    source_branch=head, sha=oid, source_project_id=1, target_project_id=1 if same else 2)
    return dict(index=str(n), url=link, state=state, head=head, base=base)


action = args[1] if args[1] in ("create", "list") else "view"
trace(action)
if action == "create" or "--jq" in args or (tool == "tea" and "--output" in args):
    assert option("--repo") == {"gh": os.environ["REPO"], "glab": "https://"+os.environ["REPO"],
                                "tea": "owner/repo"}[tool]
if action == "create":
    base = option("--target-branch" if tool == "glab" else "--base")
    head = option("--source-branch" if tool == "glab" else "--head")
    assert Path(option("--body-file" if tool == "gh" else "--description-file")).read_text() == "PRIVATE_BODY"
    print("PRIVATE_CREDENTIAL PRIVATE_BODY", file=sys.stderr)
    assert not detail.exists()
    if mode == "silent":
        sys.exit(0)
    state = {"gh": "OPEN", "glab": "opened", "tea": "open"}[tool]
    oid = (directory / "ref").read_text().strip()
    pr = [7, url(7), state, base, head, oid, True]
    if mode == "wrong-repo":
        pr[1] = pr[1].replace("/owner/", "/other/")
    if mode == "wrong-base":
        pr[3] = "elsewhere"
    if mode == "wrong-head":
        pr[4] = "riper/26"
    if mode == "wrong-sha":
        pr[5] = "e"*40
    if mode == "fork":
        pr[6] = False
    if mode == "missing-sha":
        pr[5] = ""
    rows = [pr]
    if mode in ("ambiguous", "gap"):
        rows.append([8, url(8), *pr[2:]])
    detail.write_text(json.dumps(rows))
    if mode == "lost":
        sys.exit(11)
    if mode not in ("no-id", "ambiguous", "gap", "concurrent"):
        print(url(7) if mode != "wrong-receipt" else url(7).replace("/owner/", "/other/"))
    sys.exit(0)

rows = json.loads(detail.read_text()) if detail.exists() else []
if mode == "read-fail":
    print("PRIVATE_CREDENTIAL PRIVATE_BODY", file=sys.stderr)
    sys.exit(12)
if mode == "concurrent" and rows and (tool == "tea" or action == "view"):
    # Move the PR after the list snapshot, or before the only tea read.
    rows[0][5] = "d"*40
    detail.write_text(json.dumps(rows))
if action == "view" and rows:
    assert args[1 if tool == "tea" else 2] == "7"
    if mode == "wrong-number":
        rows[0][:2] = [8, url(8)]
if mode == "gap" and (tool != "glab" or option("--page") == "2"):
    # A partial result followed by a transport error does not prove uniqueness.
    rows = rows[:1]
    rc = 12
else:
    rc = 0
if option("--page") == "2":
    rows = rows[1:] if mode == "gap" else []
data = [project(row) for row in rows]
if action == "view":
    data = data[0] if data else {}
if not option("--jq"):
    print(json.dumps(data))
elif shutil.which("jq"):
    subprocess.run(["jq", "-r", option("--jq")], input=json.dumps(data), text=True, check=True)
elif not rows:
    print("EMPTY")
elif len(rows) > 1:
    print("AMBIGUOUS")
else:
    print(*rows[0][:6], str(rows[0][6]).lower(), "END", sep="\t")
sys.exit(rc)
