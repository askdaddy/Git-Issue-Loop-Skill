#!/usr/bin/env bash
# #123 Q2/Q3 and #132 Q3. Synthetic v1 snapshots through the offline public CLI only.
set -euo pipefail
cd "$(dirname "$0")/.."
unset PYTHONOPTIMIZE ILOOP_EVENTS_FD
python3 -u - <<'PY'
import subprocess
import unittest

repo = "example.org/team/project"
day = "2026-12-01T"
window = [day+t+"Z" for t in ("10:00:00", "10:30:00", "10:40:00")]
stream = f"stream 1 gh 1 {day}10:45:00Z complete ok"


def point(key, clock, what):
    return f"point 1 gh {key} {day}{clock}Z {what}"


def report(*rows, reject=False):
    data = "\n".join([f"snapshot v1 {repo} sample fixture", "ticket 1 partial", *rows, ""])
    cp = subprocess.run(["bash", "scripts/metrics.sh", "report", repo, *window],
                        text=True, input=data, capture_output=True, timeout=20)
    assert (cp.returncode != 0) == reject, (cp.returncode, cp.stderr, rows)
    if reject:
        assert not cp.stdout
    return cp.stdout.splitlines()


def row(lines, prefix, *tokens):
    found = [line for line in lines if line.startswith(prefix+" ")]
    assert len(found) == 1, (prefix, found)
    assert all(t in found[0].split() for t in tokens), (found[0], tokens)


closures = [point(10, "09:59:59", "note 77"), point(11, "10:00:00", "close -"),
            point(12, "10:02:00", "reopen -"), point(13, "10:03:00", "close -"),
            "basis 1 11 10 77"]
late = [point(14, "10:04:00", "note 78"), "basis 1 13 14 78"]
stage = [point(8, "09:57:00", "add execute"), point(9, "10:32:00", "drop execute")]
wait = [point(20, "10:05:00", "note -"), point(21, "10:15:00", "note -"), "pause 1 20 21"]
block = [point(22, "10:10:00", "add blocked"), point(23, "10:20:00", "drop blocked")]
full = [stream, "trail 1 full", *stage, *wait, *block]


class Delivery(unittest.TestCase):
    sha = "a"*40
    qa = f"qa 1 gh 40 v1 1 pass {sha}"
    delivery = f"delivery 1 gh 41 v1 1 40 77 {sha} verified"
    first = [stream, point(40, "10:01:00", "note -"), qa,
             point(41, "10:02:00", "note 77"), delivery, point(42, "10:03:00", "close -")]

    def test_order_and_cutoff(self):
        for clock, verdict, why in [
            ("10:01:00", "unknown", "unproven-order"),
            ("10:03:00", "unknown", "unproven-order"),
            ("10:40:00", "no", "confirmed-deviation"),
            ("10:40:01", "unknown", "no-delivery"),
        ]:
            data = self.first.copy()
            data[3] = point(41, clock, "note 77")
            row(report(*data), "16 delivery 1 42", verdict, why)

    def test_reopen(self):
        base = self.first + [point(43, "10:05:00", "reopen -"), point(46, "10:08:00", "close -")]
        second = [point(44, "10:06:00", "note -"), f"qa 1 gh 44 v1 2 pass {self.sha}",
                  point(45, "10:07:00", "note -"), f"delivery 1 gh 45 v1 2 44 78 {self.sha} verified"]
        out = report(*base, *second)
        self.assertEqual(out, report(*reversed((base+second)*2)))
        row(out, "16 delivery 1 42", "mode=structured", "qa=40", "note=41", "round=1", "pr=77", "yes")
        row(out, "16 delivery 1 46", "mode=structured", "qa=44", "note=45", "round=2", "pr=78", "yes")
        row(out, "02 rate close", "total=2", "2/2")
        for extra in ([], [second[2], self.delivery.replace("gh 41", "gh 45")], second[:2]):
            out = report(*base, *extra)
            row(out, "16 delivery 1 42", "yes")
            row(out, "16 delivery 1 46", "unknown")
            row(out, "02 rate close", "total=2", "unknown=1", "1/1")

    def test_uncertain_evidence(self):
        for old, new, reason in [
            ("complete ok", "partial page", "incomplete-source"),
            ("note 77", "edited 77", "edited"),
            ("note -", "edited -", "edited"),
            ("pass", "fail", "qa-not-passed"),
            (self.delivery, "defect 1 gh 41 delivery duplicate", "duplicate"),
            (self.delivery, self.delivery.replace(self.sha, "b"*40), "wrong-sha"),
            ("v1 1", "v1 2", "missing-round"),
            *[("verified", why, why) for why in ("wrong-repo", "wrong-branch", "wrong-sha", "missing-pr")],
        ]:
            with self.subTest(new=new):
                data = [s.replace(old, new) for s in self.first]
                out = report(*data)
                row(out, "16 delivery 1 42", "unknown", reason)
                row(report(*data, "basis 1 42 41 77"), "16 delivery 1 42", "unknown")
                if new == "fail":
                    row(out, "02 rate rework", "unknown=1")

    def test_conflicts(self):
        for extra in ([self.delivery.replace("77", "78")],
                      [point(51, "10:02:01", "note -"), self.delivery.replace("gh 41", "gh 51")],
                      [point(51, "10:02:01", "note -"), self.qa.replace("gh 40", "gh 51")],
                      [point(51, "10:02:01", "note -"), f"qa 1 gh 51 v1 2 fail {self.sha}"],
                      [f"review 1 51 manual {day}10:01:00Z 1 fail ?"], ["basis 1 42 41 78"]):
            out = report(*self.first, *extra)
            row(out, "16 delivery 1 42", "unknown")
            self.assertEqual(out, report(*reversed(self.first+extra)))
        missing = [s.replace("v1 1 40", "v1 2 50") for s in self.first]
        out = report(*missing)
        row(out, "16 delivery 1 42", "unknown", "missing-qa")
        row(out, "02 rate final-pass", "unknown=1")


class Timeline(unittest.TestCase):
    def test_closures_and_replay(self):
        data = full + closures + late
        out = report(*data)
        self.assertEqual(out, report(*reversed(data*2)))
        row(out, "14 closure 1 gh 11", "basis=10", "reference=77", "yes", "prior-evidence")
        row(out, "14 closure 1 gh 13", "basis=14", "reference=78", "no", "confirmed-deviation")
        row(out, "02 rate close", "total=2", "valid=2", "yes=1", "no=1", "1/2")
        for conflict in [point(13, "10:04:00", "close -"), "basis 1 13 10 77",
                         "close 1 91 manual "+window[0]+" ?", point(99, "10:45:01", "note -")]:
            report(*data, conflict, reject=True)

    def test_evidence(self):
        # Even a later merged PR supplies only a candidate unless separately attested.
        for facts, reason in [
            ([point(14, "10:03:00", "note 78"), late[1]], "unproven-order"),
            ([point(14, "10:05:00", "pr 78"), "candidate 1 gh 78"], "no-basis"),
            ([point(14, "10:05:00", "pr 78"), late[1]], "unverified-note"),
            ([point(14, "10:05:00", "edited 78"), late[1]], "unverified-note"),
            ([late[0], "basis 1 13 14 77"], "wrong-reference"),
            (["basis 1 13 10 77"], "ambiguous-cycle"),
            ([point(14, "10:40:01", "note 78"), late[1]], "unverified-note"),
        ]:
            out = report(stream, *closures, *facts)
            row(out, "14 closure 1 gh 13", "unknown", reason)
            row(out, "02 rate close", "valid=1", "unknown=1", "1/1")
        out = report(stream, *closures, point(14, "10:40:00", "note 78"), late[1])
        row(out, "14 closure 1 gh 13", "no", "confirmed-deviation")
        out = report(stream, *closures, point(15, "10:30:00", "close -"))
        row(out, "14 closure 1 gh 15", "excluded", "outside")

    def test_sources(self):
        for status in ("partial page", "missing absent"):
            src = "" if status == "missing absent" else stream.replace("complete ok", status)
            out = report(src, *full[1:], *closures, *late)
            row(out, "12 stream 1 gh", *status.split())
            for key in (11, 13):
                row(out, f"14 closure 1 gh {key}", "unknown", "incomplete-source")
            row(out, "02 rate close", "valid=0", "unknown=2", "unknown:no-decidable-sample")
            row(out, "03 duration execute-net", "valid=0", "sum=unknown")

    def test_union(self):
        out = report(*full)
        for metric, seconds in (("execute", 1800), ("wait", 300), ("block", 600), ("execute-net", 900)):
            row(out, "03 duration "+metric, "valid=1", f"sum={seconds}")
        row(out, "15 span 1 phase execute", "8", "9")
        row(out, "23 stage 1 8 execute", "1796119200", "1796121000", "1800", "net=900")
        out = report(*full, point(30, "10:08:00", "note -"), point(31, "10:25:00", "note -"),
                     "pause 1 30 31")
        row(out, "03 duration wait", "valid=2", "sum=600")
        row(out, "03 duration block", "valid=1", "sum=600")
        row(out, "23 stage 1 8 execute", "net=600")

    def test_gaps(self):
        for end in ("", point(9, "10:40:01", "drop execute")):
            out = report(stream, stage[0], end, "trail 1 full")
            row(out, "15 span 1 phase execute", "8", "?")
            row(out, "03 duration execute", "unknown=1", "sum=unknown")
        for facts in [full[:1]+full[2:], full[:-1], full+["pause 1 20 ?"],
                      [stream, *stage, "trail 1 full", wait[0], "pause 1 20 ?"],
                      [stream, *stage, "trail 1 full", *wait[:2], "pause 1 21 20"]]:
            row(report(*facts), "03 duration execute-net", "valid=0", "unknown=1", "sum=unknown")

    def test_open_phase_overlap(self):
        # Starting an unfinished second phase after execute cannot invalidate execute.
        outside = point(111, "10:33:00", "add plan")
        inside = point(111, "10:10:00", "add plan")
        row(report(*full, outside), "03 duration execute-net", "sum=900")
        for end in (point(112, "10:25:00", "drop plan"), ""):
            row(report(*full, inside, end), "03 duration execute-net", "valid=0", "sum=unknown")

    def test_enclosing_phase(self):
        # Execute spans 09:57–10:32. An unresolved endpoint can leave the entire
        # phase ambiguous even when no other transition falls inside it.
        for start, end, expected in [
            ("10:32:00", None, "900"), (None, "09:57:00", "900"),
            ("09:56:00", "10:40:00", "unknown"), ("09:56:00", "10:40:01", "unknown"),
            ("09:56:00", None, "unknown"), (None, "10:33:00", "unknown"),
            (None, "10:40:01", "900"),
        ]:
            with self.subTest(start=start, end=end):
                facts = full.copy()
                if start:
                    facts.append(point(111, start, "add plan"))
                if end:
                    facts.append(point(112, end, "drop plan"))
                out = report(*facts)
                self.assertEqual(out, report(*reversed(facts*2)))
                row(out, "03 duration execute-net", "sum="+expected)

    def test_future_pause(self):
        # Both notes lie beyond ASOF. Only a pause already open in the window is a gap.
        end = point(112, "10:42:00", "note -")
        for start, expected in (("10:25:00", "unknown"), ("10:41:00", "900")):
            out = report(*full, point(111, start, "note -"), end, "pause 1 111 112")
            row(out, "13 point 1 gh 112", "after-cutoff")
            row(out, "03 duration execute-net", "sum="+expected)


unittest.main(verbosity=2)
PY
