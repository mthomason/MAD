"""Check local MAD navigation guides. Literal presence cannot establish semantics."""
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
skills = root / ".claude/skills"
guides = "architecture cache cli continuity credentials document driver engineering-review exporter filesystem ios-navigation logging madql nullability query-engine report-element reporting test-lab types"
errors = []
count = 0
seen = set()
policy = (root / "AGENTS.md").read_text(encoding="utf-8")
for suffix in guides.split():
    name = "mad-" + suffix
    guide = skills / name / "SKILL.md"
    if "`" + name + "`" not in policy:
        errors.append(name + ": missing routing entry")
    if not guide.is_file():
        errors.append(name + ": missing guide")
        continue
    body = guide.read_text(encoding="utf-8")
    lines = body.splitlines()
    if (len(lines) < 5 or lines[:2] != ["---", "name: " + name]
            or not lines[2].startswith("description: ") or lines[3] != "---"):
        errors.append(name + ": expected name and one quoted description")
    else:
        try:
            desc = json.loads(lines[2].split(": ", 1)[1])
            if not isinstance(desc, str) or not desc.strip() or desc in seen:
                raise ValueError
            seen.add(desc)
        except ValueError:
            errors.append(name + ": missing, duplicate or invalid description")
    if "/Users/" in body or re.search(r"[A-Za-z]:[\\/]Users[\\/]", body):
        errors.append(name + ": personal path")
    anchors = 0
    for i, line in enumerate(lines, 1):
        if not line.startswith("- `") or " — " not in line:
            continue
        match = re.fullmatch(r"- `([^`]+)` — `([^`]+)`", line)
        where = f"{name}:{i}"
        if not match:
            errors.append(where + ": malformed anchor")
            continue
        path, literal = match.groups()
        target = (root / path).resolve()
        if (Path(path).is_absolute() or ".." in Path(path).parts
                or root not in target.parents or not target.is_file()):
            errors.append(where + ": invalid or missing file " + path)
        elif literal not in target.read_text(encoding="utf-8"):
            errors.append(where + ": missing " + literal + " in " + path)
        anchors += 1
    if anchors == 0:
        errors.append(name + ": no anchors")
    count += anchors
for path in ("mad-performance/references/payroll-baseline.md",
             "mad-docs/references/project-map.md"):
    if not (skills / path).is_file():
        errors.append("Missing " + path)
if errors:
    sys.exit("\n".join(errors))
print(f"Verified {len(seen)} guide headers and {count} literal anchors. Review meaning separately.")
