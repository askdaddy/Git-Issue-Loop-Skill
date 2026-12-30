#!/usr/bin/env python3
"""Stateful offline glab for #100. Simulate the service, including partial writes."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

args = sys.argv[1:]
cmd = " ".join(args[:2])
mode = os.environ["CASE"]
root = Path(os.environ["CASE_DIR"])
state = root / "state"
data = json.loads(state.read_text())
issue = data["issue"]
labels = data["labels"]
url = os.environ["ILOOP_SMOKE_REPO"]
with (root / "calls").open("a") as log:
    print(json.dumps([Path(sys.argv[0]).name, *args]), file=log)


def option(flag):
    return args[args.index(flag) + 1] if flag in args else ""


def save():
    state.write_text(json.dumps(data))


def response(obj, projected):
    # Exercise the actual --jq filter when jq is available. The fallback uses
    # fixed CLI projections and keeps the offline suite usable without jq.
    assert option("--output") == "json" and option("--jq")
    if shutil.which("jq"):
        sys.exit(subprocess.run(["jq", "-r", option("--jq")], input=json.dumps(obj), text=True).returncode)
    print(projected)


if Path(sys.argv[0]).name != "glab":
    sys.exit("unexpected CLI")
if cmd == "auth status":
    sys.exit(0)

if cmd == "issue list":
    if mode == "network":
        sys.exit("request failed")
    if mode == "legacy":
        if "--jq" in args:
            sys.exit("unknown flag: --jq")
        print("#7\tlegacy title\t(p0, riper-claimed)\t1 day ago")
        sys.exit(0)
    rows = data.get("rows", [issue] if issue else [])
    if mode == "drift-before" and not issue:
        subprocess.run(["git", "remote", "remove", "origin"], check=True)
    if "--all" not in args:
        rows = [x for x in rows if x["state"] == ("closed" if "--closed" in args else "opened")]
    if "--label" in args:
        assert "--all" in args
        rows = [x for x in rows if option("--label") in x["labels"]]
        if mode == "shared":
            rows.append({"iid": 25, "state": "closed"})
        response(rows, len(rows))
    elif "--output" not in args:
        for x in rows:
            print(f"#{x['iid']}\t{x['title']}\t({', '.join(x.get('labels', []))})\t1 day ago")
    else:
        projected = [str(len(rows))]
        for x in rows:
            tags = ",".join(["-", *x["labels"]]) if "labels" in x else "?"
            cols = [str(x["iid"]), x["state"].replace("opened", "open"),
                    x["title"].replace("\t", "\\t"), x.get("projection", tags)]
            projected.append("\t".join(cols))
        if mode == "truncated":
            print("\n".join(projected))
            sys.exit(0)
        projected.append("__ILOOP_LIST_OK__")
        response(rows, "\n".join(projected))
elif cmd == "issue create":
    assert not issue
    title = option("--title")
    link = url + ("/-/issues/7/" if mode == "classic" else "/-/work_items/7")
    issue.update(iid=7, id=1234, title=title, state="opened", labels=[], web_url=link)
    if mode in ("preexisting", "case-collision"):
        name = "area/smoke-" + title.split()[-1]
        labels[name if mode == "preexisting" else name.lower()] = 42
    if mode == "drift":
        subprocess.run(["git", "remote", "set-url", "origin", url + "-other.git"], check=True)
    if mode == "wrong-title":
        issue["title"] = "unrelated"
    if mode == "wrong-id":
        issue["iid"] = 8
    if mode == "mr":
        issue["web_url"] = url + "/-/merge_requests/7"
    save()
    print("Creating issue in project 1234")
    print({"missing": "created", "conflict": link + "\n" + url + "/-/issues/8",
           "wrong-project": url + "-other/-/issues/7"}.get(mode, link))
elif cmd == "issue view":
    assert args[2] == "7"
    if mode == "unreadable" and issue["state"] == "closed":
        sys.exit(2)
    query = option("--jq")
    if not query:
        print(issue["title"])
    elif "__ILOOP_LABELS_OK__" in query:
        response(issue, "\n".join(["__ILOOP_LABELS_OK__", *issue["labels"]]))
    elif "@tsv" in query:
        response(issue, "\t".join(str(issue[k]) for k in ("iid", "web_url", "state", "title")))
    else:
        response(issue, "issue" if mode not in ("mr", "wrong-id") else "unknown")
elif cmd == "label list":
    assert option("--output") == "json"
    rows = [{"name": name, "id": lid} for name, lid in labels.items()]
    if "--jq" in args:
        response(rows, "\n".join([str(len(rows)), *(f"{k}\t{v}" for k, v in labels.items())]))
    else:
        print(json.dumps(rows, separators=(",", ":")))
elif cmd == "label create":
    name = option("--name")
    assert name and name not in labels
    labels[name] = 100 + len(labels)
    save()
elif cmd == "issue update":
    assert args[2] == "7"
    name = option("--label") or option("--unlabel")
    assert name in labels
    if "--label" in args:
        issue["labels"].append(name)
        save()
        if mode == "attach" and name.startswith("area/"):
            sys.exit(2)
    elif name in issue["labels"]:
        if mode == "detach" and name.startswith("area/"):
            sys.exit(2)
        issue["labels"].remove(name)
        if mode == "replaced" and name.startswith("area/"):
            labels[name] = 999
        save()
elif cmd == "label delete":
    assert args[2].startswith("area/smoke-") and args[2] not in issue["labels"]
    if mode == "delete":
        sys.exit(2)
    del labels[args[2]]
    save()
elif cmd == "issue close":
    assert args[2] == "7"
    if mode == "close":
        sys.exit(2)
    issue["state"] = "closed"
    save()
else:
    sys.exit("unexpected operation " + cmd)
