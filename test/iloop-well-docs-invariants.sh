#!/usr/bin/env bash
# #103 / #104: shipped resources, entry points and the offline testing example.
# Reader outcomes are reviewed separately in iloop-project-docs-scenarios.md.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json
import re
import subprocess
from pathlib import Path

def read(name):
    return Path(name).read_text(encoding="utf-8")

required = json.loads(read("skill-manifest.json"))["skill"]["requiredPaths"]

def check_guide(guide, sources):
    if str(guide) not in required or not guide.is_file():
        raise SystemExit(f"FAIL missing installation resource {guide}")
    for name in sources:
        links = re.findall(r"\]\(([^)#]+\.md)(?:#[^)]*)?\)", read(name))
        if not any((Path(name).parent / link).resolve() == guide.resolve() for link in links):
            raise SystemExit(f"FAIL no direct link to {guide} in {name}")

entries = ("SKILL.md", "README.md", "README_CN.md", "docs/README.md")
check_guide(Path("references/well-docs.md"), entries + (
    "roles/planner.md", "roles/developer.md", "roles/reviewer.md",
    "references/issue-intake.md", "references/integration.md", "references/docs-audit.md"))
check_guide(Path("references/docs-audit.md"), entries + ("references/well-docs.md",))
print("PASS both Well-Docs guides are required and reachable from their entry points")

# Check the actual dispatch table, not the examples in the quick reference.
routing = read("SKILL.md").split("#### 第 0 层", 1)[1].split("#### ", 1)[0]
rows = re.findall(r"^\| ([^|]+?) \| ([^|]+?) \|$", routing, re.M)

def route(token):
    matches = [i for i, (request, _) in enumerate(rows) if token in request]
    if len(matches) != 1:
        raise SystemExit(f"FAIL expected one dispatch row for {token}")
    return matches[0]

audit = route("/iloop docs audit")
align = route("/iloop docs align")
if "`/iloop docs`" not in rows[audit][0]:
    raise SystemExit("FAIL missing short form for docs audit")
for index, action in ((audit, "盘点"), (align, "预览")):
    if not route("/iloop help") < index < route("一句新目标"):
        raise SystemExit("FAIL docs routing priority")
    if not all(term in rows[index][1] for term in ("只读", action, "停止")):
        raise SystemExit(f"FAIL missing read-only exit for {action}")
print("PASS docs routes precede goal registration and declare read-only exits")

# Parse, never execute Markdown in the test runner. Check the local block
# separately so an example enabling live writes cannot leak into that block.
local = read("docs/README.md").split("## 本地维护检查\n", 1)[1].split("\n### ", 1)[0]
example = local.split("```bash\n", 1)[1].split("\n```", 1)[0]
subprocess.run(["bash", "-n"], input=example, text=True, check=True)
unset = example.find("unset ILOOP_SMOKE_REPO")
if not (0 <= unset < example.find("test/*-invariants.sh")) or "ILOOP_SMOKE_REPO=" in example:
    raise SystemExit("FAIL local testing instructions must disable inherited live writes first")
print("PASS local example parses and disables the sandbox before the suite loop")
PY
