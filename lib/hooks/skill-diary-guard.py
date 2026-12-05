#!/usr/bin/env python3
"""PreToolUse hook: skills and rules files hold only the CURRENT rule.

Guarded: SKILL.md, any .md under skills/, playbooks/, core/school/, rules*.md, and (#2033, for the agents that
serve people) PEOPLE_RULES.md, TONE_OF_VOICE.md, TEXT_RULES.md. Archives (archive/, archive_*) are not guarded.

Denies an Edit / Write / MultiEdit on a skill or rules file when the edit ADDS a
cancellation mark (ОТМЕНЕНО, ОТМЕНЁН, УСТАРЕЛО), a strikethrough (~~) or a dated
diary heading («## Правки ...», a heading ending in a date). Marks that already
exist and stay, or are removed, pass: only newly added occurrences count.

Exit 2 + stderr = deny (Claude Code PreToolUse contract). Any parse problem = allow.
Installed by neurootdel-install. Stop switch: touch ~/.claude-lab/shared/state/skill-diary-guard/STOP
"""
from __future__ import annotations

import json
import re
import sys
from collections import Counter
from pathlib import Path

STOP = Path.home() / ".claude-lab/shared/state/skill-diary-guard/STOP"
MESSAGE = ("Файл правил хранит только действующее правило: перепиши старое на месте, отменённое удали "
           "(история в references/archive_*)")
TOKENS: dict[str, re.Pattern[str]] = {
    "ОТМЕНЕНО": re.compile(r"ОТМЕНЕНО"),
    "ОТМЕНЁН/ОТМЕНЕН": re.compile(r"ОТМЕН[ЁЕ]Н(?!О)"),
    "УСТАРЕЛО": re.compile(r"УСТАРЕЛО"),
    "~~": re.compile(r"~~"),
}
# Files of the agents that serve people (#2033): the people's corrections, tone of voice, text rules.
PEOPLE_FILES = frozenset({"PEOPLE_RULES.md", "TONE_OF_VOICE.md", "TEXT_RULES.md", "KNOWLEDGE.md"})
DIARY_HEADING = re.compile(
    r"^#+\s*Правки\b|^#+.*\d{2}\.\d{2}(\.\d{2,4})?\s*:?\s*$", re.IGNORECASE)


def is_guarded(path: str) -> bool:
    """SKILL.md, any .md under skills/ or playbooks/ or core/school/, rules*.md, PEOPLE_RULES / TONE_OF_VOICE / TEXT_RULES;
    never references/archive_*, archive_* or archive/ dirs, nor the course knowledge base core/school/course/."""
    p = Path(path)
    if p.suffix.lower() != ".md":
        return False
    parts = p.parts
    for i, part in enumerate(parts[:-1]):
        if part == "references" and parts[i + 1].startswith("archive_"):
            return False
    if any(part.startswith("archive_") or part == "archive" for part in parts):
        return False
    # The course knowledge base (core/school/course/*.md) is content, not rules: «## Вебинар от 24.04.26» is legit there.
    if any(x == "school" and y == "course" for x, y in zip(parts, parts[1:])):
        return False
    name = p.name
    if name == "SKILL.md" or name.startswith("rules") or name in PEOPLE_FILES:
        return True
    dirs = parts[:-1]
    if "skills" in dirs or "playbooks" in dirs:
        return True
    return any(a == "core" and b == "school" for a, b in zip(dirs, dirs[1:]))


def diary_headings(text: str) -> Counter[str]:
    return Counter(line.strip() for line in text.splitlines() if DIARY_HEADING.search(line.strip()))


def added_marks(old: str, new: str, headings: bool = True) -> list[str]:
    """Marks whose count grows from old to new text. headings=False: dated headings are legit (knowledge files)."""
    found = [label for label, rx in TOKENS.items() if len(rx.findall(new)) > len(rx.findall(old))]
    extra = diary_headings(new) - diary_headings(old) if headings else Counter()
    found += [f"заголовок-дневник «{h}»" for h in extra]
    return found


def old_new_pairs(tool_name: str, tool_input: dict[str, object]) -> list[tuple[str, str]]:
    if tool_name == "Edit":
        return [(str(tool_input.get("old_string") or ""), str(tool_input.get("new_string") or ""))]
    if tool_name == "MultiEdit":
        edits = tool_input.get("edits")
        edits = edits if isinstance(edits, list) else []
        return [(str(e.get("old_string") or ""), str(e.get("new_string") or ""))
                for e in edits if isinstance(e, dict)]
    if tool_name == "Write":
        path = Path(str(tool_input.get("file_path") or ""))
        try:
            current = path.read_text(encoding="utf-8") if path.is_file() else ""
        except (OSError, UnicodeDecodeError):
            current = ""
        return [(current, str(tool_input.get("content") or ""))]
    return []


def main() -> int:
    if STOP.exists():
        return 0
    try:
        event = json.load(sys.stdin)
    except (json.JSONDecodeError, ValueError):
        return 0
    if not isinstance(event, dict):
        return 0
    tool_name = str(event.get("tool_name") or "")
    tool_input = event.get("tool_input") or {}
    if tool_name not in ("Edit", "Write", "MultiEdit") or not isinstance(tool_input, dict):
        return 0
    path = str(tool_input.get("file_path") or "")
    if not path or not is_guarded(path):
        return 0
    marks: list[str] = []
    for old, new in old_new_pairs(tool_name, tool_input):
        # core/KNOWLEDGE.md holds facts: «## Вебинар от 24.04.26» is legit, stale marks still are not
        marks += [m for m in added_marks(old, new, headings=Path(path).name != "KNOWLEDGE.md") if m not in marks]
    if not marks:
        return 0
    print(f"{MESSAGE}. Добавлено: {', '.join(marks)}. Файл: {path}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
