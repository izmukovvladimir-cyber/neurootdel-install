#!/usr/bin/env python3
"""What a restart cut off, and what agent-run jobs did meanwhile: told to the agent once (installed by neurootdel-install).

Two modes:

  interrupted-work-notice.py --record <agent> <reason> [--turn] [--job "<agent_running_job.py line>"]
      Called right BEFORE a restart of channel-<agent> (agents-reset.sh, agents-guard.py), as the agent user.
      Takes the job line given (or measures it with agent_running_job.py --no-min-age, next to this file) and, when
      a work process or a live turn (--turn) is about to be cut, writes <state>/interrupted/<agent>.json (atomic).
      Nothing to cut: nothing is written. Always exits 0: a restart is never held by this record.

  interrupted-work-notice.py            (SessionStart hook, matcher "startup", in ~/.claude/settings.json)
      Prints ONE additionalContext: the line «Рестарт HH:MM прервал: ...» from that record (renamed to .shown, so
      it is told once; a record older than 6 h is not news) and the agent-run jobs of this agent (agent-run.py,
      running, or ended and not yet told in that state; marker <id>.told). Nothing to tell: prints nothing.
      The agent id comes from env AGENT_ID (channel.env of the unit), then TELEGRAM_WORKSPACE_ROOT or the hook's
      cwd under ~/.claude-lab/<agent>/. Never fails the session.

State: ~/.claude-lab/shared/state/{interrupted,agent-run}/ (INTERRUPTED_DIR, AGENT_RUN_BASE override, tests).
"""
from __future__ import annotations

import json
import logging
import os
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

sys.path.insert(0, str(Path(__file__).resolve().parent))
from guard_conf import read_raw  # noqa: E402

log = logging.getLogger("interrupted_work_notice")

HERE = Path(__file__).resolve().parent
SHARED_STATE = Path.home() / ".claude-lab/shared/state"
STATE_DIR = Path(os.environ.get("INTERRUPTED_DIR") or SHARED_STATE / "interrupted")
RUN_DIR = Path(os.environ.get("AGENT_RUN_BASE") or SHARED_STATE / "agent-run")
LAB = str(Path.home() / ".claude-lab") + "/"
AGENT_RE = re.compile(r"[a-z0-9-]+")
MAX_AGE_SEC = 6 * 3600       # a record of a long-dead restart is not news
RUN_MAX_AGE_SEC = 7 * 86400  # an agent-run job that ended a week ago is not news
RUN_MAX_ITEMS = 3
RUN_MAX_CHARS = 600
JOB_RE = re.compile(r"^(JOB|STALE) (\d+) (\d+) (.+)$")


def owner_tz() -> ZoneInfo:
    try:
        return ZoneInfo(read_raw().get("OWNER_TIMEZONE") or "Europe/Moscow")
    except (ZoneInfoNotFoundError, ValueError):
        return ZoneInfo("UTC")


def agent_name(payload: dict) -> str:
    """Agent id from env, then workspace root, then the hook's cwd."""
    name = os.environ.get("AGENT_ID", "").strip()
    if name:
        return name
    for src in (os.environ.get("TELEGRAM_WORKSPACE_ROOT", ""), str(payload.get("cwd") or "")):
        if src.startswith(LAB):
            return src[len(LAB):].split("/", 1)[0]
    return ""


def _clip(text: object, n: int) -> str:
    t = " ".join(str(text or "").split())
    return t if len(t) <= n else t[: n - 1] + "…"


# --- record (before a restart) ---------------------------------------------------------------------------

def measure(agent: str) -> str:
    try:
        res = subprocess.run([sys.executable or "python3", str(HERE / "agent_running_job.py"), "--no-min-age", agent],
                             capture_output=True, text=True, timeout=30, check=False)
        return res.stdout.strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return f"ERR {type(exc).__name__}"


def record(agent: str, reason: str, turn: bool, job_line: str | None) -> int:
    if not AGENT_RE.fullmatch(agent):
        return 0
    line = measure(agent) if job_line is None else job_line.strip()
    m = JOB_RE.match(line)
    procs = [{"pid": int(m.group(2)), "cmd": m.group(4)[:80], "elapsed_sec": int(m.group(3))}] if m else []
    if not procs and not turn:
        return 0
    data = {"ts": int(time.time()), "reason": _clip(reason, 80), "turn_active": turn, "procs": procs}
    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = STATE_DIR / f".{agent}.json.tmp{os.getpid()}"
        tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, STATE_DIR / f"{agent}.json")
    except OSError as exc:
        log.warning("interrupted record not written: %s", exc)
    return 0


# --- notice (SessionStart) -------------------------------------------------------------------------------

def build_line(data: dict) -> str:
    """The one-line notice, empty when nothing was interrupted."""
    procs = data.get("procs") or []
    if not procs and not data.get("turn_active"):
        return ""
    try:
        dt = datetime.fromtimestamp(int(data.get("ts", 0)), owner_tz())
        hhmm = dt.strftime("%H:%M %Z")
    except (TypeError, ValueError, OverflowError, OSError):
        hhmm = "?"
    parts: list[str] = []
    seen: set[str] = set()
    for p in procs:
        label = _clip(p.get("cmd", "?") if isinstance(p, dict) else "?", 60)
        if label not in seen:
            seen.add(label)
            parts.append(label)
    if data.get("turn_active"):
        parts.insert(0, "идущий ход")
    return f"Рестарт {hhmm} прервал: {', '.join(parts)}. Проверь и перезапусти нужное."


def interrupted_line(agent: str) -> str:
    """The one-time restart notice from interrupted/<agent>.json, empty when none."""
    path = STATE_DIR / f"{agent}.json"
    if path.is_symlink() or not path.is_file():
        return ""
    data = json.loads(path.read_text(encoding="utf-8"))
    # Claim first: the record is told once even if the print below fails.
    path.rename(path.with_name(path.name + ".shown"))
    if not isinstance(data, dict) or time.time() - int(data.get("ts", 0)) > MAX_AGE_SEC:
        return ""
    return build_line(data)


def _pid_alive(pid: object, jid: str) -> bool:
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        raw = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return False
    return b"agent-run" in raw and jid.encode() in raw


def _told(status: Path) -> str:
    try:
        return status.with_suffix(".told").read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def run_jobs_lines(agent: str) -> list[str]:
    """Lines about agent-run jobs not yet told in their current state; marks them told."""
    adir = RUN_DIR / agent
    if not adir.is_dir():
        return []
    picked: list[tuple[Path, dict, str]] = []
    for p in sorted(adir.glob("*.json")):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict):
            continue
        st = str(data.get("state", ""))
        if st == "running" and not _pid_alive(data.get("pid"), str(data.get("id", ""))):
            st = "lost"
        if _told(p) == st:
            continue
        if st != "running":
            ref = data.get("finished_ts") or data.get("started_ts")
            if isinstance(ref, int) and time.time() - ref > RUN_MAX_AGE_SEC:
                continue
        picked.append((p, data, st))
    if not picked:
        return []
    lines: list[str] = []
    budget = RUN_MAX_CHARS
    for p, data, st in picked[:RUN_MAX_ITEMS]:
        ex = data.get("exit")
        line = (f"agent-run {data.get('id')} {_clip(data.get('name'), 30)}: {st}"
                + (f" exit={ex}" if ex is not None else "")
                + (f", дальше: {_clip(data.get('next'), 120)}" if data.get("next") else "")
                + f", лог {data.get('log')}")
        line = _clip(line, max(budget, 80))
        budget -= len(line)
        lines.append(line)
        try:
            # a separate .told file: the job's wrapper owns the .json, no lost update between them
            p.with_suffix(".told").write_text(st, encoding="utf-8")
        except OSError as exc:
            log.warning("agent-run told-mark failed: %s", exc)
    if len(picked) > RUN_MAX_ITEMS:
        lines.append(f"и ещё {len(picked) - RUN_MAX_ITEMS}: agent-run list {agent} --open")
    lines.append("Продолжи с указанного шага, старый транскрипт не читай.")
    return lines


def notice() -> int:
    try:
        raw = sys.stdin.read() if not sys.stdin.isatty() else ""
        payload = json.loads(raw) if raw.strip() else {}
        agent = agent_name(payload if isinstance(payload, dict) else {})
        if not AGENT_RE.fullmatch(agent):
            return 0
        lines: list[str] = []
        try:
            first = interrupted_line(agent)
            if first:
                lines.append(first)
        except (OSError, ValueError, KeyError, TypeError) as exc:
            log.warning("interrupted-work-notice: %s", exc)
        try:
            lines.extend(run_jobs_lines(agent))
        except (OSError, ValueError, KeyError, TypeError) as exc:
            log.warning("agent-run notice: %s", exc)
        if lines:
            out = {"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "\n".join(lines)}}
            print(json.dumps(out, ensure_ascii=False))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        log.warning("interrupted-work-notice: %s", exc)
    return 0


def main(argv: list[str]) -> int:
    if argv[:1] == ["--record"]:
        rest = argv[1:]
        turn = "--turn" in rest
        job: str | None = None
        if "--job" in rest:
            i = rest.index("--job")
            job = rest[i + 1] if i + 1 < len(rest) else ""
            rest = rest[:i] + rest[i + 2:]
        rest = [a for a in rest if a != "--turn"]
        if len(rest) != 2:
            print("usage: interrupted-work-notice.py --record <agent> <reason> [--turn] [--job LINE]", file=sys.stderr)
            return 0
        try:
            return record(rest[0], rest[1], turn, job)
        except Exception as exc:  # noqa: BLE001 - a record must never hold a restart
            log.warning("interrupted record failed: %s", exc)
            return 0
    return notice()


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
