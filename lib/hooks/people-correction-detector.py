#!/usr/bin/env python3
"""UserPromptSubmit hook: notice a tracked person's correction or teaching and remind the agent at once.

The partner of the Stop hook people-correction-guard.py: the guard blocks the END of the turn when a correction (or a teaching)
is not written down, this one tells the agent at the START of the turn, so the record is made while the work is done.
Tracked people: <workspace>/core/tracked_people.json (see people_core.py); nobody tracked = silent exit.
The kind of a message comes from the small-model classifier (people_classifier.py, cached by message_id, the guard reads the
cache). Each message is classified once for both kinds; a verdict that is not stored (no message_id, write failed) is dropped and the
regexes decide in both hooks; CLASSIFIER_STOP / PCG_CLASSIFIER=0 = regex only. Policy: teaching = model verdict (teaching/both) OR the strict regex; correction = model verdict (correction/both), the
regex only when there is no verdict (model failed, timed out, CLASSIFIER_STOP). Only messages of tracked people reach the model.
Never blocks: exit 0 on every path.
Usage: python3 people-correction-detector.py <workspace>     (workspace = ~/.claude-lab/<agent>/.claude)
Stop: touch ~/.claude-lab/shared/state/people-correction-guard/STOP; classifier only: CLASSIFIER_STOP in the same dir.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
try:
    import people_core as core  # noqa: E402
except Exception:  # noqa: BLE001  fail-open: a broken install must not break the turn
    core = None  # type: ignore[assignment]

try:
    import people_classifier  # noqa: E402
except Exception:  # noqa: BLE001
    people_classifier = None  # type: ignore[assignment]

Hit = tuple[str, str, str]


def find_all(ws: Path, prompt: str) -> tuple[list[Hit], list[Hit]]:
    """([corrections], [teachings]) of tracked people as (name, message_id, text). Each message is classified ONCE for both kinds,
    with the same parser and the same text hash the guard uses. No usable verdict (disabled, no message id, not stored): regexes."""
    people = core.load_people(ws)
    if not people:
        return [], []
    agent = core.agent_of(ws)
    corr: list[Hit] = []
    teach: list[Hit] = []
    for m in core.parse_channels(prompt):
        name = people.get(m.user_id)
        if not name or not m.text.strip():
            continue
        verdict = None
        if people_classifier is not None:
            try:
                verdict = people_classifier.classify_message(agent, m.message_id, name, m.text)
            except Exception as exc:  # noqa: BLE001  fail-open: the classifier must never break the turn
                core._log(f"{agent} classifier error {type(exc).__name__}: {exc}")
        is_corr, is_teach = core.kinds_from(verdict, m.text)
        hit = (name, m.message_id or "?", m.text.replace("\n", " ")[:160])
        if is_corr:
            corr.append(hit)
        if is_teach:
            teach.append(hit)
    return corr, teach


def find_hits(ws: Path, prompt: str, kind: str = "correction") -> list[Hit]:
    """One kind of find_all (kind="teaching": teachings)."""
    corr, teach = find_all(ws, prompt)
    return teach if kind == "teaching" else corr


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
    if core is None:
        return 0
    try:
        if (core.STATE_DIR / "STOP").exists():
            return 0
        data = json.loads(sys.stdin.read() or "{}")
        prompt = data.get("prompt") if isinstance(data, dict) else ""
        if not isinstance(prompt, str) or not prompt:
            return 0
        hits, teach = find_all(ws, prompt)
        if hits:
            core._log(f"{ws} correction: " + "; ".join(f"{n} {i}" for n, i, _ in hits))
            print(reminder(hits))
        if teach:
            core._log(f"{ws} teaching: " + "; ".join(f"{n} {i}" for n, i, _ in teach))
            print(teaching_reminder(teach, core.knowledge_missing(ws)))
    except Exception as exc:  # noqa: BLE001  fail-open on ANY error: exit 0
        try:
            core._log(f"{ws} fail-open {type(exc).__name__}")
        except Exception:  # noqa: BLE001
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
