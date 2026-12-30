#!/usr/bin/env python3
"""Read-only gh/glab/tea doubles for #80/#120. The input is {issue number: labels}."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
mode = os.environ["MODE"]
if args[:2] in (["auth", "status"], ["login", "list"]):
    print("https://gitea.example.org")
    sys.exit(0)
if tool == "tea":
    assert args[0] == "issues"
    listing = args[1] == "--state"
    number = None if listing else args[1]
    if "--fields" in args:
        assert args[args.index("--fields")+1] == ("index,title,state,labels" if listing else "labels")
else:
    assert args[:2] in (["issue", "list"], ["issue", "view"])
    listing = args[1] == "list"
    number = None if listing else args[2]
    if "--json" in args:
        assert args[args.index("--json")+1] == ("number,title,labels,state" if listing else "labels")
data = json.loads(Path("labels").read_text())
with open("calls", "a") as calls:
    print(tool, "list" if listing else "view "+number, file=calls)
if mode == "failure":
    sys.exit("read failed")
if "--jq" not in args and "--output" not in args:
    if listing:
        for n in data:
            print(f"#{n}  title-{n}")
    else:
        print("title: stub")
        print("labels: " + ", ".join(data[number]))
        if mode != "no-end":
            print("--\nlabels: riper-retry-3")
    sys.exit(0)
if mode in ("legacy", "no-end"):
    sys.exit("flag provided but not defined: --fields" if tool == "tea" else "unknown flag: --jq")


def issue(n):
    key = {"gh": "number", "glab": "iid", "tea": "index"}[tool]
    row = {key: int(n), "title": "title-"+n, "state": "opened" if tool == "glab" else "open",
           "body": "labels: riper-retry-3", "author": {"name": "riper-retry-1"}}
    if data[n] is not None:
        row["labels"] = data[n] if tool == "glab" else [{"name": label} for label in data[n]]
    return row


payload = json.dumps([issue(n) for n in data] if listing else issue(number))
if tool == "tea":
    output = payload
elif shutil.which("jq"):
    cp = subprocess.run(["jq", "-r", args[args.index("--jq")+1]], input=payload,
                        text=True, capture_output=True, check=True)
    output = cp.stdout.rstrip("\n")
elif listing:
    # The tests remain offline-portable on machines without a standalone jq.
    rows = [str(len(data))]
    for n, labels in data.items():
        names = [s.lower().replace(",", "%2c") for s in (labels or [])
                 if re.fullmatch(r"p[0-3]|riper-[a-z]+|riper-retry-.*", s, re.I)]
        col = "?" if labels is None else ",".join(["-", *names])
        rows.append(f"{n}\topen\ttitle-{n}\t{col}")
    output = "\n".join([*rows, "__ILOOP_LIST_OK__"])
else:
    labels = data[number]
    if labels is None:
        sys.exit("labels missing")
    output = "\n".join([str(len(labels)), *labels, "__ILOOP_LABELS_OK__"])
print(output[:-1] if mode == "truncated" else output)
