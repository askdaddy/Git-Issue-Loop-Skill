#!/usr/bin/env bash
# #103: shipped resources, entry points and the offline testing example.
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

guide = Path("references/well-docs.md")
required = json.loads(read("skill-manifest.json"))["skill"]["requiredPaths"]
if str(guide) not in required or not guide.is_file():
    raise SystemExit("FAIL missing Well-Docs installation resource")

for name in ("SKILL.md", "roles/planner.md", "roles/developer.md", "roles/reviewer.md",
             "references/issue-intake.md", "references/integration.md",
             "README.md", "README_CN.md", "docs/README.md"):
    links = re.findall(r"\]\(([^)#]+\.md)(?:#[^)]*)?\)", read(name))
    if not any((Path(name).parent / link).resolve() == guide.resolve() for link in links):
        raise SystemExit(f"FAIL no direct link to {guide} in {name}")
print("PASS Well-Docs is required and reachable from workflow and reader entry points")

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
