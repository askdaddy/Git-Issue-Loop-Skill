#!/usr/bin/env bash
# Black-box contract checks for Issue #20 (bare /iloop auto-pick).
# Two planes:
#   (A) protocol contract — SKILL.md must route a bare /iloop to a read-only
#       auto-pick (defaults instead of the three questions), with the ordering,
#       skip reasons, degradation, report fields, confirm stop, and the two terminal branches all stated; the old
#       "must ask three questions first" precondition must be gone.
#   (B) data-availability — a mixed stub backlog proves every pick input
#       (num / priority / status / retry) is obtainable from the read-only
#       subcommands alone, and that applying the documented rules yields exactly
#       one winner using the real batch output, plus glab fallback checks.
# Run from repository root: bash test/iloop-bare-iloop-autopick-invariants.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL="${ROOT}/SKILL.md"
GITOPS="${ROOT}/scripts/git-ops.sh"
FAILS=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }

has() {  # has <pattern> <label>  (ERE, SKILL.md)
  if grep -qE -- "$1" "$SKILL"; then pass "$2"; else fail "$2 — pattern absent: $1"; fi
}
lacks() {
  if grep -qE -- "$1" "$SKILL"; then fail "$2 — pattern still present: $1"; else pass "$2"; fi
}

echo "=== (A1) bare entry: defaults replace the three questions ==="
has '裸 `/iloop`（无任何参数）进入时，自动挑选最该处理的 Issue' "entry section declares auto-pick for a bare /iloop"
has '1\. \*\*目标 Issue\*\*：由 §3\.0\.1 第 0 层的「自动挑选」子程序选出唯一一个候选' "target issue default = auto-pick result"
has '2\. \*\*执行范围\*\*：默认所选 Issue 的\*\*完整闭环\*\*' "scope default = full closed loop for that one issue"
has '3\. \*\*落盘方式\*\*：沿用默认' "fallback default stated without asking"
has '每次调用只处理 1 个' "one issue per invocation"
lacks '必须先问清三件事|无参数进入时，必须先问|仍先问清目标 Issue' "old three-questions precondition removed"
has '容错：若用户在 `/iloop` 后直接带了编号或阶段意图' "explicit-input fast path retained"

echo "=== (A2) layer 0 routing ==="
has '\| \*\*裸 `/iloop`（无任何参数与意图词）\*\* \| \*\*自动挑选\*\*子程序（见下）→ 呈报待确认 → 对选中编号进入第 1 层 \|' "layer 0 has the bare-entry route"
has '上表显式路由\*\*均优先于\*\*自动挑选；裸 `/iloop` 是最末兜底路由' "explicit routes keep precedence over auto-pick"
has '\*\*自动挑选\*\*：只读、无角色、不写回 Issue' "auto-pick is read-only, role-free, writes nothing"
has '禁止\*\*为此提前加载任何 `roles/\*\.md`，禁止写状态/写标签/写评论' "no role loading and no writes before dispatch (C1)"

echo "=== (A3) pick inputs, ordering, skip rules, degradation ==="
has '`issue list --state open --with-retry --with-claim` 即可拿到编号、优先级、RIPER 状态、retry 值与认领状态' "list supplies the whole tuple in one call (supersedes C11)"
has '本条\*\*取代原 C11\*\*' "C11 supersession is written down, not silent"
has '\*\*不要\*\*再逐个调 `issue retry <N> get`' "per-issue retry get is explicitly deprecated"
has 'retry 与 claim 两列为空' "degraded platforms have empty retry/claim columns"
has '`riper-claimed`' "claim label still named in the pick rules"
has 'p0 → p1 → p2 → p3 → 无优先级；同键按编号升序' "ordering rule is written down"
has '该顺序由本步负责，不依赖 `issue list` 的打印顺序' "ordering owned by the pick step"
has '`riper-blocked`（等人工介入）' "skip state: blocked"
has '`riper-retry-3`（重试超限）' "skip state: retry cap"
has '`riper-verified` 但未关闭（异常态，仅提示人工关闭/重开，不改状态）' "skip state: verified-but-open"
has '`riper-claimed`（已被其他会话认领，`issue claim <N> get` 输出 `claimed`）' "skip state: claimed by another session"
has '陈旧认领只报告、不自动抢占' "stale claims are reported, never auto-preempted"
has '改逐条 `issue get <N> --strict` 读真实标签' "degradation switches to per-issue get (C10)"
has '并在报告中\*\*标注该降级依据\*\*，禁止按 `\(无\)` 占位静默误选' "degradation must be reported, never silent"

echo "=== (A4) report fields, confirm stop, terminal branches, no persistence ==="
has '每条含 `编号 / 优先级 / RIPER 状态 / retry 值 / 认领状态 / 是否跳过及原因`' "report carries the tuple (incl. claim state) plus skip reason"
has '末行给出选中项与一句话理由' "report ends with the pick and a reason"
has '\*\*停在此处等用户确认或改选\*\*，不得选完直接开工' "agent stops for confirmation before work"
has '改选任一编号等同显式 `/iloop <编号>`，重新进第 1 层分发' "user re-pick re-enters layer 1"
has '无 open Issue → 报告空态并指向 .\[G\].' "empty backlog branch"
has '\*\*禁止\*\*自动建 Issue、不加载角色' "empty branch must not create issues or load roles"
has '全部候选被跳过 → 报告各自卡点原因后停止，不改任何状态' "all-skipped branch reports and stops"
has '挑选报告是对话内产物，\*\*不落盘、不写 Issue 评论\*\*' "pick report is not persisted (C9)"

echo "=== (A5) other entry points unchanged ==="
has '/iloop                        → 自动挑选：doctor 自检后按 p0→p3（同键编号升序）挑出最该处理的 1 个 open Issue' "quick-usage bare row matches new semantics"
has '/iloop 我要实现 XXX' "goal bootstrap row intact"
has '"落地 issue #42"' "explicit number row intact"
has '"推进迭代"                    → 扫描 open issue' "backlog scan row intact"
has '/iloop help                   → 输出技能用法' "help row intact"
# Shared routing boundaries live in SKILL.md; roles reference that contract.
# The report must remain conversation-only, not a persisted stage artifact.
has '挑选报告是对话内产物.*不落盘、不写 Issue 评论' "shared contract: pick report is not persisted as a stage artifact"

# ===========================================================================
# (B) The agent owns the decision. Model its documented skips on actual CLI rows.
has 'conflict.*duplicate.*invalid.*unknown.*跳过' "unreliable retries are skipped with a reason"
has '显式点票.*计数异常.*停写' "explicit picks may not bypass uncertain counts"
has '整批无法核实或截断则停止' "an untrustworthy batch halts selection"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
for cli in gh glab tea; do
  cp "$ROOT/test/fixtures/retry_list_cli.py" "$WORK/$cli"
  chmod +x "$WORK/$cli"
done
export PATH="$WORK:$PATH" HOME="$WORK" GIT_ALLOW_PROTOCOL=none GIT_CONFIG_NOSYSTEM=1
unset PYTHONOPTIMIZE GIT_OPS_ROLE ILOOP_CONTEXT ILOOP_EVENTS_FD
for host in github.com gitlab.com gitea.example.org; do
  git init -q "$WORK/$host"
  cd "$WORK/$host"
  git remote add origin "https://$host/o/r.git"
  python3 - "$GITOPS" "$host" <<'PY'
from itertools import permutations
import json
import os
from pathlib import Path
import subprocess
import sys

ops, host = sys.argv[1:]
data = {31: ["p1", "riper-plan"], 32: ["p0", "riper-execute", "riper-retry-3"],
        33: ["p0", "riper-blocked"], 34: ["p0", "riper-retry-2"],
        35: ["p2", "riper-verified"], 36: ["riper-research"], 37: ["p0", "riper-claimed"],
        38: None, 39: ["p0", "riper-retry-1", "RIPER-RETRY-1"], 40: ["p0", "riper-retry-4"]}
reasons = {32: "cap", 33: "riper-blocked", 35: "riper-verified", 37: "claimed",
           38: "unknown", 39: "duplicate", 40: "invalid"}
orders = [seq for k in (2, 3) for seq in permutations("123", k)]
for n, order in enumerate(orders, 1):
    data[n] = ["p0", *["riper-retry-"+x for x in order]]
    reasons[n] = "conflict"
Path("labels").write_text(json.dumps(data))


def read(*args, mode="ok"):
    cp = subprocess.run(["bash", ops, "issue", *map(str, args)], text=True,
                        env=dict(os.environ, MODE=mode), capture_output=True, timeout=30)
    assert cp.returncode == 0, cp
    return cp.stdout


def listing(*flags, mode="ok"):
    return [line.split() for line in read("list", "--state", "open", *flags, mode=mode).splitlines()
            if line.startswith("#")]


# #80 supersedes the old per-issue path. Skip everything untrusted before ranking.
batch = listing("--with-retry", "--with-claim")
calls = Path("calls").read_text().splitlines()
assert len(calls) == 1 and calls[0].endswith(" list"), calls
assert len(batch) == len(data) and batch[0][0] == "#1", batch
eligible, skipped = [], {}
for ticket, priority, status, title, retry, claim in reversed(batch):
    n = int(ticket[1:])
    if status in ("riper-blocked", "riper-verified"):
        skipped[n] = status
    elif retry not in ("0", "1", "2"):
        skipped[n] = "cap" if retry == "3" else retry
    elif claim != "unclaimed":
        skipped[n] = claim
    else:
        eligible.append((["p0", "p1", "p2", "p3", "(无)"].index(priority), n))
assert skipped == reasons, skipped
assert sorted(eligible) == [(0, 34), (1, 31), (4, 36)], eligible
print(f"PASS {host} batch protocol: #34, #31, #36 eligible; 12 conflicts + 7 distinct skips")

if host == "github.com":
    assert listing() == [row[:-2] for row in batch]
    for n, k in ((32, 3), (34, 2), (31, 0), (33, 0)):
        assert read("retry", n, "get").strip() == str(k)
    assert "riper-blocked" in read("get", 33)
if host == "gitlab.com":
    Path("labels").write_text(json.dumps({41: ["p0", "riper-execute", "riper-retry-3"]}))
    assert listing(mode="legacy")[0][1] == "(无)"
    page = read("get", 41, "--strict", mode="legacy")
    assert "p0" in page and "riper-retry-3" in page
PY
done

if [[ "$FAILS" -ne 0 ]]; then
  echo "RESULT FAIL count=$FAILS"
  exit 1
fi
echo "RESULT PASS count=0"
