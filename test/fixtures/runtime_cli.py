#!/usr/bin/env python3
"""Throwaway issue/PR state. Delegate actual label behavior to the #112 fixture."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

import issue_target_cli as labels

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
d = Path(os.environ["ILOOP_FIXTURE_DIR"])
mode = os.environ.get("MODE", "ok")
command = " ".join(args[:2])
notes = d / "notes"
comments = json.loads(notes.read_text())
query = labels.option(args, "--jq")


def trace(op):
    labels.record(d / "calls", [tool, *args])
    labels.record(d / "trace", op)


def reject():
    print("FAKE_PRIVATE https://secret.invalid/hidden /home/private", file=sys.stderr)
    sys.exit(11)


def snapshot():
    trace("snapshot")
    if mode == "read-error" or (mode == "post-error" and comments):
        reject()
    count = len(comments) + int(mode in ("truncated", "gap"))
    url = "https://secret.invalid/private/issues/7"
    if tool == "gh":
        data = {"number": 7, "url": url, "comments": [
            {"url": f"{url}#issuecomment-{i}", "body": text}
            for i, text in enumerate(comments, 91)]}
    else:
        data = {"iid": 7, "user_notes_count": count, "notes": [
            {"id": i, "body": text, "system": False} for i, text in enumerate(comments, 91)]}
    if mode == "no-id":
        print("N1\nCunknown\nBtext\nEND")
    elif shutil.which("jq"):
        sys.exit(subprocess.run(["jq", "-r", query], input=json.dumps(data), text=True).returncode)
    else:
        print(f"N{count}")
        for i, text in enumerate(comments, 91):
            print(f"C{i}")
            for line in text.split("\n"):
                print("B" + line)
        print("END")


if tool == "tea" and labels.option(args, "--fields") == "index,comments":
    trace("header")
    print(json.dumps({"index": args[1], "comments": len(comments)+int(mode in ("truncated", "gap"))}))
elif tool == "tea" and command == "comments list":
    trace("snapshot")
    if mode == "read-error":
        reject()
    print(json.dumps([{"id": None if mode == "no-id" else i, "body": body} for i, body in enumerate(comments, 91)],
                     ensure_ascii=False))
elif "--comments" in args and "--output" not in args:
    trace("readback")
    for body in comments:
        print(body)
elif tool == "tea" and command == "issues 7" and "--output" not in args:
    trace("header")
    print("Issue #7")
elif command in ("issue comment", "issue note", "comments add"):
    trace("comment")
    if mode == "audit-fail":
        reject()
    body = args[3] if tool == "tea" else args[4]
    notes.write_text(json.dumps([*comments, body]))
    if mode == "receipt-lost":
        reject()
    print("https://secret.invalid/new")
elif command in ("issue close", "issues close"):
    trace("close")
    if mode == "close-fail":
        reject()
    (d / "closed").touch()
elif command == "issue view" and "C\"" in query and "END" in query:
    snapshot()
elif tool == "gh" and command == "issue view" and len(args) == 3:
    trace("header")
    print(f"comments:\t{len(comments)+int(mode in ('truncated', 'gap'))}\nnumber:\t7\n--")
    print(os.environ.get("ISSUE_BODY", ""))
elif args[0] in ("pr", "mr", "pulls") and labels.option(args, "--json") != "number,url":
    op = args[1] if args[1] in ("list", "create") else "view"
    trace(op)
    if mode == "query-fail":
        reject()
    if op == "create":
        (d / "pr").touch()
    if op != "list" or (d / "pr").exists():
        print("81\tFAKE_PRIVATE https://secret.invalid/hidden\n")
else:
    labels.main()
