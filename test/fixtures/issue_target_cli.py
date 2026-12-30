#!/usr/bin/env python3
"""Offline CLI for iloop-issue-target-clear-invariants.sh.

Preview: python3 test/fixtures/issue_target_cli.py tea issues 42 --output json --fields index,url
The suite installs copies named gh/glab/tea and supplies a temporary state directory.
"""
import json
import os
from pathlib import Path
import sys


def option(args, flag):
    if flag not in args:
        return ""
    pos = args.index(flag) + 1
    if pos == len(args):
        sys.exit(f"missing value for {flag}")
    return args[pos]


def view_kind(tool, args):
    """Match the requested fields, not substrings of arbitrary arguments."""
    if tool == "tea" and args[:1] == ["issues"] and option(args, "--output") == "json":
        return {"index,url": "target", "labels": "labels"}.get(option(args, "--fields"))
    if tool == "gh" and args[:2] in (["issue", "view"], ["pr", "view"]):
        return {"number,url": "target", "labels": "labels"}.get(option(args, "--json"))
    if tool == "glab" and args[:2] == ["issue", "view"]:
        query = option(args, "--jq")
        if "__ILOOP_LABELS_OK__" in query:
            return "labels"
        if ".web_url" in query:
            return "target"
        if not query:
            return "text-labels"  # Legacy fallback after a failed JSON read.


def tea_target(number, target, mode):
    if target == "unknown":
        print("unsupported output")
        return
    segment = "issues" if target == "issue" else "pulls"
    if mode == "wrong-number":
        number = str(int(number) + 1)
    # Normal output uses a string index. The ambiguous response has two numeric indices.
    indices = [int(number), int(number) + 1] if mode == "extra-row" else [number]
    for index in indices:
        row = {
            "id": int(index) + 100,
            "title": "stub",
            "state": "open",
            "url": f"https://gitea.example.com/o/r/{segment}/{index}",
        }
        if mode != "wrong-kind":  # Only the index is missing, even the URL is valid.
            row["index"] = index
        print(json.dumps(row))


def show_target(tool, args, target, mode):
    if target == "unavailable":
        sys.exit(3)
    if tool == "tea":
        return tea_target(args[1], target, mode)
    if mode == "wrong-number":
        print("unknown")
        return
    is_pr = target in ("pr", "pr-fallback")
    if tool == "gh" and args[0] == "pr" and not is_pr:
        sys.exit(1)
    if tool == "gh" and args[0] == "issue" and target == "pr-fallback":
        sys.exit(1)
    print("pull-request" if is_pr else "issue" if target == "issue" else "unknown")


def show_labels(tool, labels, directory, mode, kind, query):
    reads = 1
    if directory:
        counter = directory / "reads"
        reads += int(counter.read_text())
        counter.write_text(str(reads))
        added = (directory / "added").exists()
        if mode == "prewrite-change" and reads == 2:
            record(directory / "fault", mode)
            labels = ["riper-retry-3" if v == "riper-retry-1" else v for v in labels]
            (directory / "state").write_text("".join(v + "\n" for v in labels))
        record(directory / "observations", ["after" if added else "before", labels])
        if ((added and mode == "final-read-fail") or
                (mode == "cleanup-read-fail" and (directory / "changes").stat().st_size)):
            record(directory / "fault", mode)
            sys.exit(4)
        if mode in ("missing-field", "truncated"):
            record(directory / "fault", mode)
            if tool == "tea":
                print('{"labels":[{"name":"p1"}]' if mode == "truncated" else '{"author":{"name":"p1"}}')
            elif mode == "truncated":
                print("2\np1")
            else:
                sys.exit(4)
            return
    if mode == "read-fail" or (mode == "readback-fail" and reads > 1):
        if directory:
            record(directory / "fault", mode)
        sys.exit(4)
    if kind == "text-labels":
        print("labels: " + ", ".join(labels))
    elif tool == "tea":
        data = {"labels": [{"name": label} for label in labels]}
        if mode == "unrelated-name":
            data["author"] = {"name": os.environ["OLD"]}
        print(json.dumps(data))
    elif "__ILOOP_LABELS_OK__" in query and "length" in query:
        print(len(labels))
        for label in labels:
            print(label)
        print("__ILOOP_LABELS_OK__")
    else:
        if tool == "glab":
            print("__ILOOP_LABELS_OK__")
        for label in labels:
            print(label)


def record(path, entry):
    with path.open("a") as log:
        print(json.dumps(entry), file=log)


def edit_labels(directory, labels, operation, label, mode):
    changes = directory / "changes"
    record(changes, [operation, label])
    if operation == "remove":
        fail_second = mode == "delete-second" and len(changes.read_text().splitlines()) == 2
        if mode == "delete-fail" or fail_second or (mode == "old-error" and label in labels):
            record(directory / "fault", mode)
            if mode == "old-error":
                sys.exit(9)
            sys.exit(7)
        if mode == "retained" or (mode == "partial" and label == os.environ["OLD"].upper()):
            if label in labels:
                record(directory / "fault", mode)
        elif mode != "absent-error" or label in labels:
            labels = [item for item in labels if item != label]
            if mode == "insert-during-cleanup":
                record(directory / "fault", mode)
                labels.append("riper-retry-3")
        else:
            record(directory / "fault", mode)
            sys.exit(7)
    else:
        (directory / "added").touch()
        if mode in ("add-fail", "lost-response", "unchanged", "reappeared", "uppercase"):
            record(directory / "fault", mode)
        if mode == "add-fail":
            sys.exit(7)
        if mode != "unchanged" and label not in labels:
            labels.append(label.upper() if mode == "uppercase" else label)
        if mode == "reappeared":
            labels.append(os.environ["OLD"])
    (directory / "state").write_text("".join(item + "\n" for item in labels))
    if operation == "remove" and mode == "delete-lost":
        record(directory / "fault", mode)
        sys.exit(7)
    if operation == "add" and mode == "lost-response":
        sys.exit(7)


def main():
    tool, args = Path(sys.argv[0]).name, sys.argv[1:]
    directory = None
    if tool in ("gh", "glab", "tea"):
        directory = Path(os.environ["ILOOP_FIXTURE_DIR"])
        record(directory / "calls", [tool, *args])
    elif args and args[0] in ("gh", "glab", "tea"):
        tool = args.pop(0)
    else:
        sys.exit("usage: issue_target_cli.py {gh|glab|tea} COMMAND ...")

    mode = os.environ.get("MODE", "ok")
    target = os.environ.get("TARGET", "issue")
    if tool in ("gh", "glab") and args == ["auth", "status"]:
        return
    if tool == "tea" and args[:2] == ["login", "list"]:
        print("https://gitea.example.com user token")
        return
    if tool == "tea" and args[:2] == ["labels", "list"]:
        for name in ("p0", "p1", "p2", "p3", "riper-research", "riper-plan", "riper-execute",
                     "riper-review", "riper-verified", "riper-blocked", "riper-retry-1"):
            print(f"│ 1 │ c0ffee │ {name} │ desc │")
        return
    if tool in ("gh", "glab") and args[:2] == ["label", "list"]:
        return  # No repository labels returned by these fixtures.

    kind = view_kind(tool, args)
    if kind == "target":
        return show_target(tool, args, target, mode)
    labels = (directory / "state").read_text().splitlines() if directory else []
    if kind in ("labels", "text-labels"):
        return show_labels(tool, labels, directory, mode, kind, option(args, "--jq"))
    if directory:
        if tool == "glab" and args[:2] == ["issue", "label"]:
            return edit_labels(directory, labels, "add", args[-1], mode)
        add, remove = {
            "gh": ("--add-label", "--remove-label"),
            "glab": ("--label", "--unlabel"),
            "tea": ("--add-labels", "--remove-labels"),
        }[tool]
        for flag, operation in ((remove, "remove"), (add, "add")):
            if flag in args:
                if tool == "glab" and mode == "legacy" and operation == "add":
                    print("unknown flag: --label", file=sys.stderr)
                    record(directory / "fault", mode)
                    sys.exit(1)
                return edit_labels(directory, labels, operation, option(args, flag), mode)
    sys.exit(f"unsupported fixture request: {tool} {args}")


if __name__ == "__main__":
    main()
