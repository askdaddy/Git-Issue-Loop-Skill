#!/usr/bin/env bash
# #123 Q4. Public comment IDs and UTC retained. Repository, claim and run IDs replaced.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE
python3 - <<'PY'
from collections import Counter
from pathlib import Path
import subprocess

repo = "example.org/team/project"
window = ("2026-12-25T00:00:00Z", "2026-12-28T07:19:00Z", "2026-12-28T07:19:23Z")


def report(data):
    return subprocess.check_output(["bash", "scripts/metrics.sh", "report", repo, *window],
                                   input=data, text=True, timeout=20).splitlines()


def check(lines, prefix, *fields):
    matches = [s for s in lines if s.startswith(prefix + " ")]
    assert len(matches) == 1 and set(fields) <= set(matches[0].split()), (prefix, fields, matches)


history = Path("test/fixtures/timeline-history.snapshot").read_text()
rows = history.splitlines()
assert Counter(int(s.split()[1]) for s in rows if s.startswith("# ")) == {112:11, 113:11, 114:12, 115:12}
# Recover the original select output before manual review. A review locator alone proves no result.
selected = report("".join(s.replace(" complete", " partial") + "\n" for s in rows if " manual " not in s))
check(selected, "01 sample", "tickets=4", "partial=4")
for metric in ("first-pass", "rework"):
    check(selected, "02 rate " + metric, "unknown=4", "valid=0", "unknown:no-decidable-sample")

out = report(history)
check(out, "02 rate first-pass", "4/4")
check(out, "02 rate rework", "0/4")
check(out, "04 confirmed-rework-rounds", "0")
assert "02 rate close opportunity total=4 valid=0 unknown=4 excluded=0 yes=0 no=0 unknown:no-decidable-sample" in out
for s in rows:
    kind, ticket, ref, *rest = s.split()
    if kind == "close":
        assert f"20 decision close opportunity {ticket}/{ref} unknown no-time" in out
    if kind in ("claim", "release") and ticket != "115":
        assert f"21 interval occupancy {ticket} {ref} unknown-link" in out
for lines in (selected, out):
    check(lines, "03 duration occupancy", "valid=1", "unknown=6", "sum=5930")
    check(lines, "21 interval occupancy 115", "8138700403", "8140667425", "5930")
for stage in ("research", "innovation", "plan", "execute", "review"):
    check(out, "03 duration " + stage, "valid=4")
    check(out, "03 duration " + stage + "-net", "valid=0", "unknown=4", "sum=unknown")
check(out, "03 duration block", "sum=unknown")
check(out, "03 duration wait", "valid=4", "sum=14943")
check(out, "22 union 115 wait", "4655")
print("PASS Q4 history: 46 comments, 4 partial -> first pass 4/4, rework 0/4, 4 closes and 20 net spans unknown")

# Separate synthetic control. Even complete streams and verified labels cannot certify QA history.
sample = f"""snapshot v1 {repo} sample fixture
ticket 1 partial
ticket 2 partial
stream 1 gh 1 2026-12-28T07:19:00Z complete ok
point 1 gh 120 2026-12-25T01:00:00Z note -
point 1 gh 121 2026-12-25T01:01:00Z add verified
trail 1 full
claim 1 101 read 2026-12-25T00:00:00Z c-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
release 2 103 read 2026-12-25T00:20:00Z c-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"""
cross = report(sample)
check(cross, "03 duration occupancy", "valid=0", "unknown=2", "sum=unknown")
check(cross, "20 decision first-pass ticket 1", "unknown")
paired = sample.replace("release 2 ", "release 1 ")
check(report(paired), "03 duration occupancy", "valid=1", "sum=1200")
collision = paired + "claim 1 102 read 2026-12-25T00:05:00Z c-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n"
check(report(collision), "03 duration occupancy", "valid=0", "unknown=1", "sum=unknown")
reviewed = paired + "review 1 120 manual 2026-12-25T01:00:00Z 1 pass none\n"
check(report(reviewed), "20 decision first-pass ticket 1", "unknown")
complete = reviewed.replace("ticket 1 partial", "ticket 1 complete")
check(report(complete), "20 decision first-pass ticket 1", "yes")
conflict = complete + "review 1 122 manual 2026-12-25T01:00:00Z 1 fail ?\n"
check(report(conflict), "20 decision first-pass ticket 1", "unknown")
print("PASS Q4 controls: ticket-local unique claim pairs and independent manual QA history")

# #132. Public #120–124 note and event IDs and UTC times, reduced to
# relevant evidence. Declarations, detail checks and commit IDs are synthetic.
window = ("2026-12-30T00:00:00Z", "2026-12-31T01:54:25Z", "2026-12-31T01:54:25Z")
history = f"snapshot v1 {repo} sample fixture\n"
evidence, manual, declared = [], [], []
for ticket, rounds, note, sent, close, closed in [
    (120, [(8212744008,"06:48:30",41213143914,"06:49:20"), (8212880650,"06:54:56")],
     8212912302,"06:56:26",41213692300,"06:56:44"),
    (121, [(8214417973,"08:03:56")],8214456704,"08:05:36",41219351283,"08:05:49"),
    (122, [(8215581926,"08:53:12")],8215618090,"08:54:44",41223549971,"08:54:56"),
    (123, [(8216432079,"09:27:47",41226675312,"09:28:30"), (8216611895,"09:35:10",41227412967,"09:36:19"),
           (8216743071,"09:40:32")],8216780160,"09:42:04",41227945709,"09:42:17"),
    (124, [(8240927412,"01:43:14")],8240966136,"01:45:00",41317886995,"01:45:18"),
]:
    day = "2026-12-31T" if ticket==124 else "2026-12-30T"
    pr = ticket+5
    evidence += [f"ticket {ticket} partial", f"stream {ticket} gh 1 2026-12-31T01:55:00Z complete ok"]
    for index, (qa, when, *redo) in enumerate(rounds, 1):
        sha = f"{qa:040x}"
        evidence.append(f"point {ticket} gh {qa} {day}{when}Z note -")
        if redo:
            evidence.append(f"point {ticket} gh {redo[0]} {day}{redo[1]}Z add plan")
        declared.append(f"qa {ticket} gh {qa} v1 {index} {'fail' if redo else 'pass'} {sha}")
    if ticket==122:
        evidence += ["candidate 122 gh 126", "candidate 122 gh 127"]
    evidence += [f"point {ticket} gh {note} {day}{sent}Z note {'-' if ticket==122 else pr}",
                 f"point {ticket} gh {close} {day}{closed}Z close -"]
    manual.append(f"basis {ticket} {close} {note} {pr}")
    declared.append(f"delivery {ticket} gh {note} v1 {index} {qa} {pr} {sha} verified")

check(report(history+"\n".join(evidence)), "02 rate close", "valid=0", "unknown=5")
baseline = report(history+"\n".join(evidence+manual))
check(baseline, "02 rate close", "valid=4", "unknown=1", "4/4")
check(baseline, "14 closure 122 gh 41223549971", "unknown", "wrong-reference")
out = report(history+"\n".join(evidence+declared))
assert out == report(history+"\n".join(reversed((evidence+declared)*2)))
check(out, "16 delivery 122 41223549971", "mode=structured", "note=8215618090", "qa=8215581926", "pr=127", "yes")
assert sum(s.startswith("24 review ") for s in out)==8
for metric, score in [("first-pass","3/5"),("rework","2/5"),("final-pass","5/5"),("close","5/5")]:
    check(out, "02 rate "+metric, "valid=5", score)
check(out, "04 confirmed-rework-rounds", "3")
print("PASS #132 five closures, 0/5 -> 4/5 -> 5/5 decidable, eight QA rounds, three confirmed returns")
PY
