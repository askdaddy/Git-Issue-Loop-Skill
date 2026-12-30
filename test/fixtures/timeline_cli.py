#!/usr/bin/env python3
"""Serve one queued API response. Reject unlisted commands, even during error handling."""
import json
from pathlib import Path
import subprocess
import sys

home = Path.home()
calls = home / "calls"
index = len(calls.read_text().splitlines())
cli, *args = sys.argv
cli = Path(cli).name
queue = json.loads((home / "queue").read_text())
expected, headers, body = queue[index] if index < len(queue) else ([], "", None)
if cli != "tea":
    if len(args) < 2 or args[-2] != "--jq":
        args = []
    else:
        query = args.pop()
with calls.open("a") as log:
    log.write("ok\n" if [cli, *args] == expected else "unexpected\n")
if [cli, *args] != expected:
    sys.exit(99)
if body is None:
    print("PRIVATE-error", file=sys.stderr)
    sys.exit(1)
print(headers, end="", file=sys.stderr if cli == "tea" else sys.stdout, flush=True)
if cli == "tea":
    print(json.dumps(body))
else:
    sys.exit(subprocess.run(["jq", "-r", query], input=json.dumps(body), text=True).returncode)
