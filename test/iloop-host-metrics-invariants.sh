#!/usr/bin/env bash
# #122 / #131 Q3: feed independently numbered host records to the offline CLI.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE
python3 -u - <<'PY'
import subprocess

start, end, cutoff = ("2026-12-28T07:20:00Z", "2026-12-28T07:22:00Z", "2026-12-28T07:22:02Z")
scope, task, run, other = (p + "-" + x * 32 for p, x in zip("strr", "abcd"))
scope_row = f"host v1 {scope} {task} 7 "
header = scope_row + "15"
actions = """issue.priority issue.status issue.comment guard issue.claim.get issue.claim.claim
issue.claim.release issue.retry.get issue.retry.incr issue.retry.reset integration.push
integration.pr-list integration.pr-create integration.pr-view issue.close""".split()
roles = ["planner", "developer", "developer", "reviewer"] + ["planner"] * 3 + ["reviewer"] * 8
assert len(actions) == len(roles) == 15
slots = []
for i, (action, role) in enumerate(zip(actions, roles), 1):
    slots.append([f"dispatch {i} {start} standard v2 7 {action} {role} on {run} unknown",
                  f"started {i} {scope} {task} 7",
                  f"finish {i} completed reliable",
                  f"receipt {i} v2 7 {action} {role} {run} unknown e-{i:032x} {cutoff}"])
rows = [line for slot in slots for line in slot]
dispatch, started, finish, receipt = slots[-1]
prefix = rows[:-4]


def report(data, head=header, window=(start, end, cutoff), reject=False):
    cp = subprocess.run(["bash", "scripts/metrics.sh", "host-report", *window],
                        input="\n".join([head, *data]) + "\n", text=True, capture_output=True, timeout=10)
    assert cp.returncode == (2 if reject else 0), (cp.stderr, cp.stdout)
    assert "QA_PRIVATE" not in cp.stdout + cp.stderr
    if reject:
        assert not cp.stdout, cp
    return cp.stdout


def check(data, rates, *details, head=header):
    out = report(data, head)
    lines = [line.split() for line in out.splitlines() if line.startswith("02 rate ")]
    assert len(lines) == len(rates) == 4, out
    for name, expected in zip(("entry", "enabled", "delivery", "attribution"), rates):
        row, = [r[3:] for r in lines if r[2] == name]
        if expected.startswith("unknown:"):
            assert row[-1] == expected and not any(x in " ".join(row) for x in "/%"), (name, expected, out)
            if expected in ("unknown:no-eligible-calls", "unknown:orphan", "unknown:unreliable-evidence"):
                assert row[1].split("=")[1].isdigit(), row
                assert (row[1] == "denominator=0") == (expected == "unknown:no-eligible-calls"), row
            else:
                assert row[1] == "denominator=unknown" and row[2].startswith("observed="), row
        else:
            n, d = expected.split("/")
            assert row == [f"numerator={n}", f"denominator={d}", expected], (name, expected, out)
    for marker in details:
        assert f" {marker} " in " " + out.replace("\n", " "), (marker, out)
    return out


def counts(out, values, action=None, **exceptions):
    label = f"06 action {action} " if action else "07 window-counts "
    row, = [line[len(label):] for line in out.splitlines() if line.startswith(label)]
    fields = "registered supported enabled expected matched attributed".split()
    expected = dict(zip(fields, values))
    expected.update({name.replace("_", "-"): n for name, n in exceptions.items()})
    actual = dict(pair.split("=") for pair in row.split())
    assert expected.keys() <= actual.keys(), row
    assert all(int(v) == expected.get(k, 0) for k, v in actual.items()), row


full = ("15/15",) * 4
healthy = check(rows, full, "missing-dispatch=0", "conflict=0")
counts(healthy, (15,) * 6)
assert healthy.count("matched correct") == 15
assert report(rows[::-1] + rows) == healthy
counts(check(rows + ["duplicate 5 v1 2"], full), (15,) * 6, duplicates=2)
for actual, reason in (("unknown", "missing-run"), (other, "wrong-run")):
    altered = [x.replace(run, actual) if x.startswith("receipt ") else x for x in rows]
    out = check(altered, (*full[:3], "0/15"))
    assert out.count("matched " + reason) == 15
    counts(out, (15, 15, 15, 15, 15, 0), misbound=15)
partial = ("15/15", "15/15", "14/15", "14/15")
check(rows[:-1] + [slots[0][-1]], partial, "30 slot 15 standard v2 on uncovered missing-receipt")
off = prefix + [dispatch.replace(" on ", " off "), started, "finish 15 completed off"]
check(off, ("15/15", "14/15", "14/14", "14/14"), "off=1", "off excluded")
for i in (1, 8, 15):
    check([x for x in rows if x not in slots[i - 1]], ("unknown:missing-dispatch",) * 4,
          "missing-dispatch=1", f"30 slot {i} missing-dispatch gap-start",
          "denominator=unknown observed=14")
check(rows, ("unknown:outside-range",) * 4, "outside-range=1", head=scope_row + "14")
check(rows, ("unknown:missing-scope",) * 4, "slots=unknown", head="")
check(prefix + [dispatch], ("unknown:not-started",) * 4, "not-started=1", "not-started unconfirmed")
print("PASS 15 slots, independent run identity, off, replay, lost receipt, missing slots and startup")

# V2 does not imply standard entry. Direct guard is supported, direct close is not.
check([x.replace("standard", "inherited") for x in rows], ("0/15", *full[1:]))
direct = []
for i, (d, s, f, r) in enumerate(slots, 1):
    direct.extend([d.replace("standard v2", "direct v1"), s, f])
    if i <= 4:
        direct.append(r.replace("v2", "v1").replace(run, f"r-{i:032x}"))
check(direct, ("0/15", "4/4", "4/4", "unknown:no-eligible-calls"), "unsupported=11", "unbound-v1=4",
      "30 slot 4 direct v1 on matched unbound-v1", "30 slot 15 direct v1 on unsupported excluded")
unknown = "unknown:unknown-action"
check(prefix + [dispatch.replace("issue.close", "issue.clsoe"), started, finish],
      ("15/15", unknown, unknown, unknown), "unknown-action=1", "unsupported=0",
      "denominator=unknown observed=14")
check(prefix + [dispatch.replace("issue.close", "issue.get"), started, finish],
      ("15/15", "14/14", "14/14", "14/14"), "unsupported=1", "unknown-action=0")
check([x for x in rows if not x.startswith("receipt ")], (*full[:2], "0/15", "0/15"))
counts(check([], ("unknown:no-eligible-calls",) * 4, "denominator=0", head=scope_row + "0"), (0,) * 6)
print("PASS standard vs inherited vs direct, supported vs unknown, empty denominators")

# One window mixes historical, unknown and strict reads. Only the capture
# record proves two extra emissions, even when all exported rows are replayed.
mixed = []
reads = ["issue.get", "QA_PRIVATE"] + ["issue.get.strict"] * 6
for i, (slot, old, action) in enumerate(zip(slots, actions, reads), 1):
    d, s, f, r = (line.replace(old, action) for line in slot)
    if i == 3:
        d, f = d.replace(" on ", " off "), "finish 3 completed off"
    if i == 6:
        f = "finish 6 interrupted reliable"
    mixed.extend([d, s, f])
    if i > 4:
        mixed.append(r.replace(run, other) if i == 7 else r)
mixed.extend(rows[4 * len(reads):])
mixed.append("duplicate 5 v1 2")
out = check(mixed, ("15/15", unknown, unknown, unknown), "31 duplicate 5 extra=2")
assert report(mixed[::-1] + mixed) == out
counts(out, (1, 0, 1, 0, 0, 0), "issue.get", unsupported=1)
counts(out, (1, 0, 1, 0, 0, 0), "unknown", unknown_action=1)
strict = dict(off=1, missing=1, duplicates=2, interrupted=1, misbound=1)
counts(out, (6, 6, 5, 5, 3, 2), "issue.get.strict", **strict)
counts(out, (15, 13, 14, 12, 10, 9), unsupported=1, unknown_action=1, **strict)
print("PASS per-action and window counts, old and strict reads, private unknown action, duplicate vs replay")

for evidence, reason in [(started.replace(scope, "s-" + "1" * 32), "wrong-scope"),
                         (started.replace(task, "t-" + "2" * 32), "wrong-task"),
                         (started.replace(" 7", " 8"), "wrong-issue")]:
    check(prefix + [dispatch, evidence, finish, receipt], (*full[:3], "14/15"), "matched " + reason)
for evidence, reason in [(receipt.replace("reviewer", "developer"), "wrong-role"),
                         (receipt.replace("unknown", other), "wrong-previous")]:
    check(rows[:-1] + [evidence], (*full[:3], "14/15"), "matched " + reason)
resumed = prefix + [dispatch.replace(run, other).replace("unknown", run), started, finish]
next_receipt = receipt.replace(run, other)
check(resumed + [next_receipt.replace("unknown", run)], full)
check(resumed + [next_receipt], (*full[:3], "14/15"), "matched wrong-previous")
print("PASS scope, task, issue, role and predecessor checked independently of delivery")

unreliable = (*full[:2], "unknown:unreliable-evidence", "unknown:unreliable-evidence")
for status, reason in [("completed failed", "capture-failed"), ("interrupted reliable", "interrupted")]:
    check(rows[:-2] + ["finish 15 " + status, receipt], unreliable, reason + "=1", "denominator=15 unknown:unreliable-evidence")
check(rows[:-2], unreliable, "unfinished=1")
check(off + [receipt], ("15/15", "14/15", "unknown:orphan", "unknown:orphan"), "orphan=1")
check(rows + [receipt.replace("reviewer", "developer")], unreliable, "conflict=1")
check(rows[:-1] + [receipt.replace(f"e-{15:032x}", f"e-{1:032x}")], unreliable, "conflict=2")
check(rows + [dispatch.replace("standard", "inherited")], ("unknown:conflict",) * 4, "conflict=1")
before = "2026-12-28T07:19:59Z"
for old, new in [("v2", "v1"), (" 7 ", " 8 "), ("issue.close", "guard"), (cutoff, before)]:
    check(rows[:-1] + [receipt.replace(old, new)], unreliable, "conflict=1", "on mismatch")
print("PASS failed capture, interruption, unfinished, orphan, conflicting evidence, receipt mismatch")

for outside in (before, end):
    check(prefix + [dispatch.replace(start, outside), started, finish, receipt],
          ("14/14",) * 4, "outside=1", "30 slot 15 outside")
check(rows[:-1] + [receipt.replace(cutoff, "2026-12-28T07:22:03Z")], partial, "after-cutoff=1", "uncovered after-cutoff")
for invalid in [receipt + " QA_PRIVATE", receipt.replace(run, "r-x"), receipt.replace(cutoff, "2026-12-28T07:22:01.5Z"),
                dispatch.replace("standard", "direct"), dispatch.replace(start, "2026-02-30T07:20:00Z"), header]:
    report(rows + [invalid], reject=True)
report(rows, window=(start, end, start), reject=True)
print("PASS [from,to), inclusive cutoff, invalid records and windows rejected without partial output")
PY
