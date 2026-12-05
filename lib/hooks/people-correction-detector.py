#!/usr/bin/env python3
"""UserPromptSubmit hook: notice a tracked person's correction or teaching and remind the agent at once.

The partner of the Stop hook people-correction-guard.py: the guard blocks the END of the turn when a correction (or a teaching)
is not written down, this one tells the agent at the START of the turn, so the record is made while the work is done.
Tracked people: <workspace>/core/tracked_people.json (see people_core.py); nobody tracked = silent exit.
The kind of a message comes from the small-model classifier (people_classifier.py, cached by message_id, the guard reads the
cache). Policy: teaching = model verdict (teaching/both) OR the strict regex; correction = model verdict (correction/both), the
regex only when there is no verdict (model failed, timed out, CLASSIFIER_STOP). Only messages of tracked people reach the model.
Never blocks: exit 0 on every path.
Usage: python3 people-correction-detector.py <workspace>     (workspace = ~/.claude-lab/<agent>/.claude)
Stop: touch ~/.claude-lab/shared/state/people-correction-guard/STOP; classifier only: CLASSIFIER_STOP in the same dir.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import people_core as core  # noqa: E402

try:
    import people_classifier  # noqa: E402
except ImportError:  # pragma: no cover
    people_classifier = None  # type: ignore[assignment]

CHANNEL_RE = re.compile(r"<channel\b([^>]*)>(.*?)(?:</channel>|\Z)", re.S)
ATTR_RE = re.compile(r'(\w+)="([^"]*)"')
MIN_LEN = 8


def find_hits(ws: Path, prompt: str, kind: str = "correction") -> list[tuple[str, str, str]]:
    """[(name, message_id, text)] of the corrections (kind="teaching": teachings) of tracked people in the prompt."""
    test = core.is_teaching if kind == "teaching" else core.is_correction
    want = ("teaching", "both") if kind == "teaching" else ("correction", "both")
    people = core.load_people(ws)
    if not people:
        return []
    agent = core.agent_of(ws)
    out: list[tuple[str, str, str]] = []
    for m in CHANNEL_RE.finditer(prompt):
        attrs = dict(ATTR_RE.findall(m.group(1)))
        name = people.get(attrs.get("user_id", ""))
        if not name:
            continue
        body = core.META_RE.sub("", m.group(2))
        transcript = " ".join(v for k, v in ATTR_RE.findall(body) if k == "transcript")
        text = (re.sub(r"<[^>]+>", " ", body).strip() + " " + transcript).strip()
        if len(text) < MIN_LEN:
            continue
        mid = attrs.get("message_id", "?")
        verdict = None
        if people_classifier is not None:
            try:
                verdict = people_classifier.classify_message(agent, mid, name, text)
            except Exception as exc:  # noqa: BLE001  fail-open: the classifier must never break the turn
                core._log(f"{agent} classifier error {type(exc).__name__}: {exc}")
        if kind == "teaching":
            hit = bool(test(text)) or (verdict in want)
        else:
            hit = (verdict in want) if verdict else bool(test(text))
        if hit:
            out.append((name, mid, text.replace("\n", " ")[:160]))
    return out


def reminder(hits: list[tuple[str, str, str]]) -> str:
    rows = "\n".join(f"  - {name}, msg {mid}: {text}" for name, mid, text in hits)
    return (
        "[people-correction] В этом сообщении похоже на правку человека:\n" + rows + "\n"
        "В ЭТОМ ЖЕ ходу запиши её 1-2 строками с номером сообщения: core/PEOPLE_RULES.md "
        "(тон и тексты: TONE_OF_VOICE.md / TEXT_RULES.md, конкретный процесс: плейбук). "
        "Новая правка заменяет старую на месте, без дневника. Без записи конец хода блокирует people-correction-guard."
    )


def teaching_reminder(hits: list[tuple[str, str, str]], missing: bool) -> str:
    rows = "\n".join(f"  - {name}, msg {mid}: {text}" for name, mid, text in hits)
    create = " Файла ещё нет: создай core/KNOWLEDGE.md (заголовок, разделы по темам)." if missing else ""
    return (
        "[people-teaching] В этом сообщении человек тебя ОБУЧАЕТ (объясняет, как устроено):\n" + rows + "\n"
        "Обучение: запиши в core/KNOWLEDGE.md в этом же ходу, с автором и номером сообщения, "
        "факт или принцип своими словами, в нужный раздел; старое переписывай на месте, без дневника. "
        "Это знание, а не правило: правки идут в PEOPLE_RULES.md." + create +
        " Без записи конец хода блокирует people-correction-guard."
    )


def main() -> int:
    ws = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/nonexistent")
    try:
        if (core.STATE_DIR / "STOP").exists():
            return 0
        data = json.loads(sys.stdin.read() or "{}")
        prompt = data.get("prompt") if isinstance(data, dict) else ""
        if not isinstance(prompt, str) or not prompt:
            return 0
        hits = find_hits(ws, prompt)
        if hits:
            core._log(f"{ws} correction: " + "; ".join(f"{n} {i}" for n, i, _ in hits))
            print(reminder(hits))
        teach = find_hits(ws, prompt, "teaching")
        if teach:
            core._log(f"{ws} teaching: " + "; ".join(f"{n} {i}" for n, i, _ in teach))
            print(teaching_reminder(teach, core.knowledge_missing(ws)))
    except (OSError, ValueError, TypeError) as exc:
        core._log(f"{ws} fail-open {type(exc).__name__}: {exc}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
