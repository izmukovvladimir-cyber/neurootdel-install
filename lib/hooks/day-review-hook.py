#!/usr/bin/env python3
"""SessionStart hook (startup|clear): show the agent the lessons the night day review wrote for it.

day_review.py --apply (nightly, before the 04:00 restart) appends lessons to the agent's
core/LEARNINGS.md and leaves <state>/day-review/latest/<agent>.json. LEARNINGS.md is cold memory
(Read on demand), so without this hook the new rule would sit unread. Printed once per session
start, capped, only while fresh (FRESH): nothing is added to handoff/decisions (rule 5b caps).
The agent is taken from the hook's cwd (~/.claude-lab/<agent>/...).
Never fails the session: any error prints nothing.
"""
from __future__ import annotations

import json
import os
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

LATEST = Path(os.environ.get("DAY_REVIEW_STATE", str(Path.home() / ".claude-lab/shared/state/day-review"))) / "latest"
FRESH = timedelta(hours=40)
MAX_ITEMS = 6
CAP = 1800


def render(agent: str, data: dict, now: datetime) -> str:
    written = datetime.fromisoformat(str(data.get("written", "")).replace("Z", "+00:00"))
    if now - written > FRESH:
        return ""
    rows = []
    for les in (data.get("lessons") or [])[:MAX_ITEMS]:
        tag = "повтор" if les.get("op") == "merge" else "новое"
        rows.append(f"- {les.get('id')} ({tag}): {les.get('rule')} How: {les.get('how')}")
    if not rows:
        return ""
    head = (f"Ночной разбор дня {data.get('date')}: правила из поправок владельца и людей агента, записаны в "
            f"core/LEARNINGS.md ({agent}). Применяй с этого хода; «повтор» значит прежнее правило не сработало.")
    return (head + "\n" + "\n".join(rows))[:CAP]


def main() -> None:
    try:
        payload = json.loads(sys.stdin.read() or "{}")
        m = re.search(r"/\.claude-lab/([\w-]+)/", str(payload.get("cwd", "")) + "/")
        if not m:
            return
        agent = m.group(1)
        data = json.loads((LATEST / f"{agent}.json").read_text(encoding="utf-8"))
        text = render(agent, data, datetime.now(timezone.utc))
        if text:
            print(text)
    except Exception:  # a hook must never break session start
        return


if __name__ == "__main__":
    main()
