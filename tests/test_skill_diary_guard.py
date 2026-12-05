#!/usr/bin/env python3
"""Tests for lib/hooks/skill-diary-guard.py. Run: python3 tests/test_skill_diary_guard.py"""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

GUARD = Path(__file__).resolve().parent.parent / "lib" / "hooks" / "skill-diary-guard.py"
FAIL = 0


def run(tool_name: str, tool_input: dict[str, object]) -> int:
    event = {"tool_name": tool_name, "tool_input": tool_input}
    return subprocess.run([sys.executable, str(GUARD)], input=json.dumps(event), text=True,
                          capture_output=True).returncode


def check(label: str, got: object, want: object) -> None:
    global FAIL
    ok = got == want
    FAIL += not ok
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r}, want {want!r}"))


SKILL = "/x/.claude/skills/demo/SKILL.md"
RULES = "/x/.claude/core/rules.md"

# Edit adding marks: denied
check("edit adds ОТМЕНЕНО", run("Edit", {"file_path": SKILL, "old_string": "- правило А",
                                         "new_string": "- правило А (ОТМЕНЕНО)\n- правило Б"}), 2)
check("edit adds strikethrough", run("Edit", {"file_path": RULES, "old_string": "a", "new_string": "~~a~~"}), 2)
check("edit adds УСТАРЕЛО in skills subfile", run("Edit", {"file_path": "/x/skills/demo/guide.md",
                                                          "old_string": "a", "new_string": "a УСТАРЕЛО"}), 2)
check("edit adds Правки heading", run("Edit", {"file_path": SKILL, "old_string": "x",
                                               "new_string": "x\n\n## Правки 05.12\n- новое"}), 2)
check("edit adds dated heading", run("Edit", {"file_path": SKILL, "old_string": "x",
                                              "new_string": "x\n### 05.12.2026\n- y"}), 2)
check("multiedit one bad edit", run("MultiEdit", {"file_path": SKILL, "edits": [
    {"old_string": "a", "new_string": "b"}, {"old_string": "c", "new_string": "c ОТМЕНЁН"}]}), 2)
check("multiedit with edits not a list: fail open", run("MultiEdit", {"file_path": SKILL, "edits": 1}), 0)
check("multiedit with edits a string: fail open", run("MultiEdit", {"file_path": SKILL, "edits": "x"}), 0)

# Additions without marks, removals, kept marks: allowed
check("plain addition passes", run("Edit", {"file_path": SKILL, "old_string": "- правило А",
                                            "new_string": "- правило Б, переписано на месте"}), 0)
check("removal of ОТМЕНЕНО passes", run("Edit", {"file_path": SKILL,
                                                 "old_string": "- А (ОТМЕНЕНО)\n## Правки 01.12\n- Б",
                                                 "new_string": "- Б"}), 0)
check("existing mark kept in context passes", run("Edit", {"file_path": SKILL,
                                                           "old_string": "- А ОТМЕНЕНО\n- Б",
                                                           "new_string": "- А ОТМЕНЕНО\n- В"}), 0)
check("provenance heading with date in parens passes",
      run("Edit", {"file_path": RULES, "old_string": "x",
                   "new_string": "x\n## Время только МСК (hard, 03.09.2026)"}), 0)
check("archive path passes", run("Edit", {"file_path": "/x/skills/demo/references/archive_2026.md",
                                          "old_string": "a", "new_string": "## Правки 05.12\nОТМЕНЕНО ~~a~~"}), 0)
check("unrelated md passes", run("Edit", {"file_path": "/x/.claude/core/hot/handoff.md",
                                          "old_string": "a", "new_string": "## Правки 05.12\nОТМЕНЕНО"}), 0)
check("non-edit tool passes", run("Bash", {"command": "echo ОТМЕНЕНО >> SKILL.md"}), 0)
check("garbage stdin passes", subprocess.run([sys.executable, str(GUARD)], input="not json", text=True,
                                             capture_output=True).returncode, 0)

# Write: compared with the current file
with tempfile.TemporaryDirectory() as d:
    skill = Path(d) / "skills" / "demo" / "SKILL.md"
    skill.parent.mkdir(parents=True)
    skill.write_text("# Demo\n- А ОТМЕНЕНО\n- Б\n", encoding="utf-8")
    check("write with new diary heading denied",
          run("Write", {"file_path": str(skill), "content": "# Demo\n- Б\n\n## Правки 05.12\n- В\n"}), 2)
    check("write removing mark passes", run("Write", {"file_path": str(skill), "content": "# Demo\n- Б\n"}), 0)
    check("write new file with mark denied",
          run("Write", {"file_path": str(Path(d) / "skills" / "new" / "SKILL.md"), "content": "~~x~~"}), 2)

# #2033: people files, playbooks, core/school
CORE = "/x/.claude-lab/agent-one/.claude/core"
for label, path in (("PEOPLE_RULES", CORE + "/PEOPLE_RULES.md"), ("TONE_OF_VOICE", CORE + "/TONE_OF_VOICE.md"),
                    ("TEXT_RULES", CORE + "/TEXT_RULES.md"), ("playbook", CORE + "/school/playbooks/04_telegram.md"),
                    ("core/school file", CORE + "/school/06_donors.md")):
    check(f"{label}: diary heading denied", run("Edit", {"file_path": path, "old_string": "x",
                                                          "new_string": "x\n## Правки 05.12\n- новое"}), 2)
    check(f"{label}: strikethrough denied", run("Edit", {"file_path": path, "old_string": "a", "new_string": "~~a~~"}), 2)
    check(f"{label}: plain rewrite passes", run("Edit", {"file_path": path, "old_string": "a",
                                                          "new_string": "a, переписано на месте"}), 0)
check("people file: existing strikethrough kept passes", run("Edit", {"file_path": CORE + "/PEOPLE_RULES.md",
      "old_string": "~~a~~ x", "new_string": "~~a~~ y"}), 0)
check("core/archive passes", run("Edit", {"file_path": CORE + "/archive/PEOPLE_RULES_old.md",
      "old_string": "a", "new_string": "ОТМЕНЕНО"}), 0)
check("core/school/archive passes", run("Edit", {"file_path": CORE + "/school/archive/x.md",
      "old_string": "a", "new_string": "ОТМЕНЕНО"}), 0)
check("school file outside core passes", run("Edit", {"file_path": "/x/school/notes.md",
      "old_string": "a", "new_string": "ОТМЕНЕНО"}), 0)
check("TOV py file passes", run("Edit", {"file_path": CORE + "/TONE_OF_VOICE.py",
      "old_string": "a", "new_string": "ОТМЕНЕНО"}), 0)

# the course knowledge base is content, a dated heading there is legit; rules around it stay guarded
check("course kb_st dated heading passes", run("Edit", {"file_path": CORE + "/school/course/kb_st1.md",
      "old_string": "a", "new_string": "a\n## Дополнительный вебинар от 24.04.26"}), 0)
check("playbook dated heading still denied", run("Edit", {"file_path": CORE + "/school/playbooks/04_telegram.md",
      "old_string": "a", "new_string": "a\n## Дополнительный вебинар от 24.04.26"}), 2)
check("core/school rules dated heading still denied", run("Edit", {"file_path": CORE + "/school/06_donors.md",
      "old_string": "a", "new_string": "a\n## Вебинар от 24.04.26"}), 2)

# KNOWLEDGE.md is a guarded file (stale marks), but dated headings are facts there
check("KNOWLEDGE.md dated heading passes", run("Edit", {"file_path": CORE + "/KNOWLEDGE.md",
      "old_string": "a", "new_string": "a\n## Вебинар от 24.04.26"}), 0)
check("KNOWLEDGE.md 'Правки' heading passes", run("Edit", {"file_path": CORE + "/KNOWLEDGE.md",
      "old_string": "a", "new_string": "a\n## Правки 05.12"}), 0)
check("KNOWLEDGE.md stale mark denied", run("Edit", {"file_path": CORE + "/KNOWLEDGE.md",
      "old_string": "a", "new_string": "a ОТМЕНЕНО"}), 2)
check("KNOWLEDGE.md strikethrough denied", run("Write", {"file_path": CORE + "/KNOWLEDGE.md",
      "content": "~~старое~~"}), 2)

# Deny message text
r = subprocess.run([sys.executable, str(GUARD)], text=True, capture_output=True, input=json.dumps(
    {"tool_name": "Edit", "tool_input": {"file_path": SKILL, "old_string": "a", "new_string": "a ОТМЕНЕНО"}}))
check("message names the rule", "перепиши старое на месте" in r.stderr, True)

print(f"\n{'OK' if not FAIL else 'FAILED'}: {FAIL} failed")
sys.exit(1 if FAIL else 0)
