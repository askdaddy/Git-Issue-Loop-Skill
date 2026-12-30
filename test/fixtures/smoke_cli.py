#!/usr/bin/env python3
"""Offline gh/glab/tea responses for the read-only and sandbox smoke tests."""
import json
import os
from pathlib import Path
import sys

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
cmd = args[:2]
mode = os.environ.get("SMOKE_CASE", "present")
marker = "Created by iloop smoke sandbox"
private = "PRIVATE_FIXTURE_DATA"
with open(os.environ["STUB_LOG"], "a") as log:
    print(json.dumps([tool, *args]), file=log)


def option(flag):
    return args[args.index(flag) + 1] if flag in args else ""


def inventory():
    # gh paginates internally. glab/tea need a separate request for the next page.
    if tool == "gh":
        if "--paginate" not in args or "affiliation=owner" not in args[1]:
            sys.exit(2)
        pages = [1, 2]
    else:
        pages = [int(option("--page"))]
    if tool == "tea":
        print("Owner\tName\tDescription")
    if mode == "empty":
        return
    for page in pages:
        if page == 2 and mode == "page-error":
            sys.exit(private)
        if page == 1:
            rows = [("regular", private), ("iloop-smoke-old", "")]
        elif page == 2:
            rows = [("iloop-smoke-new", marker)]
        else:
            return
        for name, description in rows:
            sep = "\t" if tool == "tea" else "/"
            print(f"tester{sep}{name}\t{description}")


if cmd == ["auth", "status"] or cmd == ["login", "list"]:
    if mode == "unauthorized":
        sys.exit(private)
    print("https://gitea.example.com " + private)
elif cmd == ["api", "user"] and "--include" in args:
    print("X-Accepted-OAuth-Scopes: delete_repo")
    print("X-Other: " + private)
    if mode == "scope-error":
        sys.exit(private)
    if mode == "present":
        print("x-oauth-scopes: repo, delete_repo, gist\r")
    elif mode == "missing":
        print("X-OAuth-Scopes: repo, delete_repo_extra")
elif cmd == ["api", "user"]:
    print({"gh": "tester", "glab": '{"username": "tester"}', "tea": '{"login":"tester"}'}[tool])
elif cmd in (["repo", "create"], ["repos", "create"]):
    if "--private" not in args or option("--description") != marker or "--repo" in args:
        sys.exit(2)
    if tool == "glab" and "--skipGitInit" not in args:
        sys.exit(2)
    print(private)
elif (args[0] == "api" and args[1].startswith("user/repos?")) or cmd in (["repo", "list"], ["repos", "list"]):
    inventory()
elif cmd in (["label", "list"], ["labels", "list"]):
    if tool == "glab":
        print('[{"name":"unrelated"}]')
    elif tool == "tea":
        print("│ 1 │ abcdef │ unrelated │ text │")
    else:
        print("unrelated")
elif cmd == ["issue", "list"] or cmd == ["issues", "--state"]:
    if mode == "list-error":
        sys.exit(3)
    if mode == "bad-format":
        print("│ 7 │ unexpected │")
    elif tool == "tea":
        assert option("--output") == "json" and option("--fields") == "index,title,state,labels"
        print(json.dumps([] if mode == "empty" else [
            {"index": 7, "title": private, "state": "open", "labels": [{"name": "bug"}]}]))
    else:
        assert "__ILOOP_LIST_OK__" in option("--jq")
        print(0 if mode == "empty" else 1)
        if mode != "empty":
            print("7\topen\t" + private + "\t-")
        print("__ILOOP_LIST_OK__")
elif cmd == ["issue", "view"] or args[0] == "issues":
    number = args[1] if tool == "tea" else args[2]
    if "--comments" in args:
        if mode == "comment-error":
            sys.exit(private)
        print(private)
    elif option("--fields") == "index,url":
        print(json.dumps({"index": number, "url": f"https://gitea.example.com/org/r/issues/{number}"}))
    elif option("--json") == "number,url" or ".web_url" in option("--jq"):
        print("pull-request" if mode == "pr" else "issue")
    elif option("--fields") == "labels":
        print('{"labels":[]}')
    elif "__ILOOP_LABELS_OK__" in option("--jq"):
        print("__ILOOP_LABELS_OK__")
    elif option("--json") == "labels":
        if mode == "labels-error":
            sys.exit(4)
    elif mode != "empty-body":
        print("title: " + private)
else:
    sys.exit("unexpected command")
