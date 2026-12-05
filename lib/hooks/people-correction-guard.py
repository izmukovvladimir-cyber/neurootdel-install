#!/usr/bin/env python3
"""Stop hook: a tracked person's correction or teaching must be written down before the turn ends.

Cause: a colleague corrects the agent in chat, the agent fixes the work for that one turn and writes nothing into its memory
files; the session resets every few hours and the rule is gone. Reads the Stop-hook JSON on stdin ({transcript_path,
stop_hook_active, ...}). The turn is the last human channel message plus the human messages queued right before it.
  - none is from a tracked person, or none is a correction / teaching  -> pass;
  - correction: the turn wrote to a rules file (core/PEOPLE_RULES.md, TONE_OF_VOICE.md, TEXT_RULES.md, core/rules.md, a playbook
    or skill file); teaching: the turn wrote to core/KNOWLEDGE.md  -> pass;
  - otherwise -> {"decision": "block", "reason": ...} once; a second Stop in a row (stop_hook_active, checked first) is let through, so the
    agent is never trapped in a loop.
Kinds: correction = the cached verdict of people_classifier.py for the SAME text hash (written by the detector), the regex when there is none
(or the classifier is stopped); a write counts only when its tool_result is not an error and the path is exactly a record file;
teaching = the strict regex OR the cached verdict.
Any internal failure passes (fail open). Tracked people: <workspace>/core/tracked_people.json, empty = untouched.
Usage: python3 people-correction-guard.py <workspace>      Stop: touch ~/.claude-lab/shared/state/people-correction-guard/STOP
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
try:
    import people_core as core  # noqa: E402
except Exception:  # noqa: BLE001  fail-open: a broken install must not trap the agent
    core = None  # type: ignore[assignment]


def main() -> int:
    ws = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/nonexistent")
    if core is None:
        return 0
    try:
        if (core.STATE_DIR / "STOP").exists():
            return 0
        data = json.loads(sys.stdin.read() or "{}")
        if not isinstance(data, dict) or data.get("stop_hook_active") is True:
            return 0  # a second Stop in a row is always let through: no loop
        tp = data.get("transcript_path")
        if not isinstance(tp, str) or not Path(tp).is_file():
            return 0
        verdict, log_detail, kinds, detail = core.evaluate_full(ws, Path(tp))
        if verdict == "block":
            core._log(f"{ws} BLOCK: {log_detail}")  # kind + message id only, never the message text
            print(json.dumps({"decision": "block", "reason": core.build_reason(ws, detail, kinds)}, ensure_ascii=False))
        return 0
    except Exception as exc:  # noqa: BLE001  fail-open on ANY error: exit 0
        try:
            core._log(f"{ws} fail-open {type(exc).__name__}")
        except Exception:  # noqa: BLE001
            pass
        return 0


if __name__ == "__main__":
    sys.exit(main())
