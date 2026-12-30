#!/usr/bin/env bash
# #80 / #120. Feed the same issue data to the real list and single-ticket paths.
set -euo pipefail
unset PYTHONOPTIMIZE
cd "$(dirname "$0")/.."
python3 -u - <<'PY'
from concurrent.futures import ThreadPoolExecutor
from itertools import permutations
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path.cwd()
hosts = {"gh": "github.com", "glab": "gitlab.com", "tea": "gitea.example.org"}
print("gh/glab projections:", "jq" if shutil.which("jq") else "fixture")


def retry(seq):
    return ["riper-retry-"+k for k in seq]


def matrix(tool):
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        env = dict(PATH=tmp+os.pathsep+os.environ["PATH"], HOME=tmp, GIT_ALLOW_PROTOCOL="none",
                   GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, ILOOP_EVENTS_FD="3")
        for name in hosts:
            shutil.copyfile(root / "test/fixtures/retry_list_cli.py", d/name)
            (d/name).chmod(0o755)
        subprocess.run(["git", "init", "-q"], cwd=d, env=env, check=True)
        subprocess.run(["git", "remote", "add", "origin", f"https://{hosts[tool]}/o/r.git"],
                       cwd=d, env=env, check=True)

        def invoke(data, *args, mode="ok"):
            (d/"labels").write_text(json.dumps(data))
            (d/"calls").write_text("")
            ctx = "v2:" + (str(args[1]) if args[0] == "retry" else "unknown") + ":r-" + "a"*32 + ":unknown"
            cp = subprocess.run(["/bin/bash", "-c", 'exec 3>events; exec "$@"', "test",
                                 "bash", str(root/"scripts/run.sh"), "--context", ctx,
                                 "--role", "planner", "issue", *map(str, args)], cwd=d, env=dict(env, MODE=mode),
                                text=True, capture_output=True, timeout=30)
            return cp, (d/"calls").read_text().splitlines()

        def batch(data, *flags, mode="ok"):
            cp, calls = invoke(data, "list", "--state", "open", *flags, mode=mode)
            assert calls == [tool+" list"], (tool, calls, cp.stderr)
            assert cp.returncode == 0, (tool, cp)
            rows = [line.split() for line in cp.stdout.splitlines() if line.startswith("#")]
            result = {int(row[0][1:]): row[1:] for row in rows}
            assert len(result) == len(rows), rows
            return result

        def get(n, labels, mode="ok"):
            cp, calls = invoke({n: labels}, "retry", n, "get", mode=mode)
            assert calls == [f"{tool} view {n}"], (tool, calls, cp.stderr)
            event = json.loads((d/"events").read_text())
            assert event["exit_code"] == cp.returncode and event["side_effects"] == "none", event
            state = event["observed"]
            if cp.returncode:
                assert not cp.stdout and event["verification"] != "confirmed", (tool, cp, event)
                assert event["result"] == "failed" and state in cp.stderr, (tool, cp, event)
            else:
                assert state in ("0", "1", "2", "3") and cp.stdout == state+"\n", (tool, cp, event)
                assert event["verification"] == "confirmed", event
            return state

        flags = ("--with-retry", "--with-claim")
        data = {1: ["p0", "riper-research", "riper-claimed"], 2: ["p1", "riper-research", *retry("2")],
                3: ["p2", *retry("3"), "riper-claimed"], 4: ["p3", "riper-plan"], 5: ["riper-innovation"]}
        plain = batch(data)
        both = batch(data, *flags)
        assert list(plain) == list(both) == list(data) and all(len(row) == 3 for row in plain.values()), plain
        assert all(row[:-2] == plain[n] for n, row in both.items()), both
        assert [row[-2:] for row in both.values()] == [
            ["0", "claimed"], ["2", "unclaimed"], ["3", "claimed"], ["0", "unclaimed"], ["0", "unclaimed"]]
        assert both[2][1] == "riper-research" and both[3][1].lower() == "open"
        assert batch(data, "--with-claim", "--priority", "p2") == {3: plain[3]+["claimed"]}
        assert batch({11: ["RIPER-RETRY-2"]}, "--with-retry")[11][-1] == "2"

        def compare(rows, n, labels):
            actual = get(n, labels)
            assert rows[n][-2] == actual, (tool, n, rows[n], actual)
            return actual

        pair = {7: ["p1", *retry("2")], 8: ["p2", *retry("1"), "riper-claimed"]}
        rows = batch(pair, *flags)
        assert compare(rows, 7, pair[7]) == "2" and rows[8][-1] == "claimed", rows
        try:
            compare(rows, 7, [])
        except AssertionError as e:
            assert e.args == ((tool, 7, rows[7], "0"),), e
        else:
            raise AssertionError("M4 missed batch 2 vs get 0")
        print(f"PASS {tool} M4: five rows, one list request, no views; mismatch 2 vs 0 detected")

        cases = [(retry(seq), "conflict") for k in (2, 3) for seq in permutations("123", k)]
        assert len(cases) == 12
        cases += [(retry(seq), seq or "0") for seq in ("", "1", "2", "3")]
        cases += [(retry("11"), "duplicate"), (["RIPER-RETRY-2", *retry("2")], "duplicate"),
                  (["RIPER-RETRY-2"], "2"), (["entry riper-retry-3", "red, riper-retry-3"], "0"),
                  (["riper-retry-2,other"], "invalid"), (retry("14"), "invalid"), (None, "unknown")]
        cases += [(retry([k]), "invalid") for k in ("0", "4", "01", "x", "")]
        rows = batch(dict(enumerate([labels for labels, _ in cases], 1)), *flags)
        assert set(rows) == set(range(1, len(cases)+1)), rows
        for n, (labels, expected) in enumerate(cases, 1):
            assert compare(rows, n, labels) == expected, (tool, n, labels, expected, rows[n])
            assert rows[n][-1] == ("unknown" if labels is None else "unclaimed")
        print(f"PASS {tool} M1 0/12 false confirmations, M2 4/4 correct, {len(cases)-16} boundary cases")
        for mode in ("truncated", "failure"):
            assert get(7, retry("1"), mode) == "unknown"
            cp, calls = invoke(data, "list", *flags, mode=mode)
            assert cp.returncode and not cp.stdout and calls == [tool+" list"], (mode, cp, calls)
        if tool != "gh":
            cp, calls = invoke({7: retry("2")}, "list", *flags, mode="legacy")
            assert not cp.returncode and "--strict" in cp.stderr and calls == [tool+" list"]*2, (cp, calls)
            assert cp.stdout.splitlines()[-1].split() == ["#7", "(无)", "open", "title-7"], cp
            for mode, labels, want in [("legacy", retry("2"), "2"), ("legacy", [], "0"),
                                       ("legacy", retry("12"), ""), ("no-end", [], "")]:
                cp, calls = invoke({7: labels}, "retry", 7, "get", mode=mode)
                assert calls == [tool+" view 7"]*2 and cp.stdout.strip() == want, (mode, cp, calls)
                assert (cp.returncode == 0) == bool(want), cp
        print(f"PASS {tool} truncated and failed snapshots stop before output")


with ThreadPoolExecutor(max_workers=3) as pool:
    list(pool.map(matrix, hosts))
print("ALL PASS")
PY
