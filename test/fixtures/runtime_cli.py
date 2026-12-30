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
fields = labels.option(args, "--fields")
host = {"gh": "github.com", "glab": "gitlab.example.com", "tea": "gitea.example.com"}[tool]
repo = f"https://{host}/o/r"
issue = repo + ("/-/issues/7" if tool == "glab" else "/issues/7")
url = issue.replace("/o/", "/other/") if mode == "wrong-repo" else issue
count = len(comments) + int(mode in ("truncated", "gap"))


def trace(op):
    labels.record(d / "calls", [tool, *args])
    labels.record(d / "trace", op)


def reject():
    print("FAKE_PRIVATE https://secret.invalid/hidden /home/private", file=sys.stderr)
    sys.exit(11)


def snapshot():
    trace("snapshot")
    if mode == "read-error" or (mode == "post-error" and '"comment"' in (d/"trace").read_text()):
        reject()
    rows = [{"id": None if mode == "no-id" else 91 if mode == "duplicate-id" else i,
             "body": body} for i, body in enumerate(comments, 91)]
    if tool == "tea":
        print(json.dumps(rows, ensure_ascii=False))
        return
    if tool == "gh":
        data = {"number": 7, "url": url, "comments": [
            {"url": f"{url}#issuecomment-{row['id']}", "body": row["body"]} for row in rows]}
    else:
        data = {"iid": 7, "web_url": url, "user_notes_count": count,
                "notes": [dict(row, system=False) for row in rows]}
    if shutil.which("jq"):
        sys.exit(subprocess.run(["jq", "-r", query], input=json.dumps(data), text=True).returncode)
    if mode == "wrong-repo" and issue in query:
        reject()
    print(f"N{count}")
    for row in rows:
        print(f"C{row['id']}")
        for line in row["body"].split("\n"):
            print("B" + line)
    print("END")


def comment():
    trace("comment")
    if mode == "audit-fail":
        reject()
    body = args[3] if tool == "tea" else args[4]
    stored = list(comments)
    if mode != "silent":
        stored.append("competing edit" if mode == "edited" else body)
    if mode == "audit-race":
        stored.append("RIPER 认领：Issue #7\n- 认领号：c-" + "0"*32)
    if mode == "claim-race":
        state = d / "state"
        items = state.read_text().splitlines()
        if "riper-claimed" in items:
            items.remove("riper-claimed")
        else:
            items.append("riper-claimed")
        state.write_text("".join(item+"\n" for item in items))
    notes.write_text(json.dumps(stored))
    if mode == "receipt-lost":
        reject()
    receipt = issue + ("#note_" if tool == "glab" else "#issuecomment-")
    if mode == "wrong-url":
        receipt = receipt.replace("/o/", "/other/")
    if mode != "missing-receipt":
        print(receipt + str(91 + len(comments) + int(mode == "wrong-id")))
    if mode == "nonzero-id":
        reject()


def close():
    if "--help" in args:
        trace("help")
        if args[0] == os.environ.get("TEA_CLOSE", "issues"):
            print(f"USAGE:\n    tea {args[0]} close <number>")
        elif os.environ.get("TEA_CLOSE") == "unsupported":
            print("unknown command. See tea issues")
        else:
            reject()
        return
    trace("close")
    if mode == "close-fail":
        reject()
    if mode != "silent":
        (d/"closed").touch()
    if mode == "reopened":
        (d/"closed").unlink()
    if mode == "receipt-lost":
        reject()
    print("FAKE_PRIVATE")


def close_state():
    trace("close-state")
    if mode == "read-error":
        reject()
    number = 8 if mode == "wrong-ticket" else 7
    state = "closed" if (d/"closed").exists() else ("opened" if tool == "glab" else "open")
    if mode == "missing-state":
        state = ""
    if tool == "tea":
        print(json.dumps({"index": str(number), "url": url, "state": state}))
    else:
        print(number, url, state.upper() if tool == "gh" else state, sep="\t")


if tool == "tea" and fields in ("index,comments", "index,url,comments"):
    trace("header")
    print(json.dumps({"index": args[1], "url": url, "comments": count}))
elif tool == "tea" and command == "comments list":
    snapshot()
elif "--comments" in args and "--output" not in args:
    trace("readback")
    for body in comments:
        print(body)
elif tool == "tea" and command == "issues 7" and "--output" not in args:
    trace("header")
    print("Issue #7")
elif command in ("issue comment", "issue note", "comments add"):
    comment()
elif command in ("issue close", "issues close"):
    close()
elif (command == "issue view" and query in ("[.number,.url,.state] | @tsv",
                                            "[.iid,.web_url,.state] | @tsv")) or fields == "index,url,state":
    close_state()
elif command == "issue view" and 'C"' in query and "END" in query:
    snapshot()
elif tool == "gh" and command == "issue view" and len(args) == 3:
    trace("header")
    print(f"comments:\t{count}\nnumber:\t7\n--")
    print(os.environ.get("ISSUE_BODY", ""))
elif args[0] in ("pr", "mr", "pulls") and labels.option(args, "--json") != "number,url":
    op = args[1] if args[1] in ("list", "create") else "view"
    trace(op)
    if mode == "query-fail":
        reject()
    link = repo + {"gh": "/pull/81", "glab": "/-/merge_requests/81", "tea": "/pulls/81"}[tool]
    if op == "create":
        (d / "pr").touch()
        print(link)
    elif op == "view" and query and (d / "pr").exists():
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        print(81, link, "OPEN" if tool == "gh" else "opened", "main", "riper/7", sha, "true", "END", sep="\t")
    elif op != "list" or (d / "pr").exists():
        print("81\tFAKE_PRIVATE https://secret.invalid/hidden\n")
else:
    labels.main()
