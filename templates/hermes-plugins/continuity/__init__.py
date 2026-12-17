"""continuity: a Hermes role picks up its open work after a restart or a session reset (installed by neurootdel-install).

Our Claude agents get their open items back at every session start (SessionStart hooks over core/hot/handoff.md). A
Hermes session lives in state.db and a reset (or a new session after a restart) starts with only the engine's small
built-in memory. This plugin is the Hermes side of the same rule (#2068 G7, minimal port of continuity-guard):

- pre_llm_call, first call of a session this process has not seen: the text of <HERMES_HOME>/handoff.md (open items,
  cut at MAX_INJECT characters) and the pointer to decisions.md go into the turn's context;
- every REMIND_EVERY turns of a session: one line to keep handoff.md current;
- handoff.md over CAP_BYTES (15 KB): one line to remove closed items;
- any turn: the agent-run jobs of this role (role name in <HERMES_HOME>/.neurootdel-role, status files in
  ~/.claude-lab/shared/state/agent-run/<role>/, lib/agent-run.py) not yet told in their current state: running, done,
  fail, or lost (the wrapper died). Each state is told once (marker <id>.told, the same as the Claude SessionStart hook
  interrupted-work-notice.py), so a job started before a restart is picked up by the next session.

Never blocks anything; a read error only means no context. The log holds no handoff text, only sizes and verdicts.
Stop: hermes plugins disable continuity, then restart the role's unit.
"""
from __future__ import annotations

import json
import logging
import os
import re
import threading
import time
from collections import OrderedDict
from pathlib import Path
from typing import Any

log = logging.getLogger(__name__)

MAX_SESSIONS = 500
MAX_INJECT = 6000
CAP_BYTES = 15 * 1024
REMIND_EVERY = 15

START = ("Новая сессия. Ниже открытые пункты из {path} (то, что ты сам записал до сброса или перезапуска). "
         "Продолжай с записанного шага; решения владельца лежат в {decisions}.\n\n{body}")
EMPTY = ("Новая сессия. Открытых пунктов в {path} нет. Появится поручение, обещание или деньги: запиши строку "
         "в этот файл в тот же ход. Решения владельца лежат в {decisions}.")
CUT = "\n\n[дальше обрезано: файл длиннее {n} символов, прочитай его целиком]"
REMIND = ("Напоминание: обнови {path}, если с прошлой записи что-то открылось или закрылось "
          "(только открытое, потолок 15 КБ).")
OVER = ("{path} весит {kb} КБ, больше потолка 15 КБ: убери закрытые пункты, оставив по 2-4 строки итога.")

RUN_MAX_ITEMS = 3
RUN_MAX_AGE_SEC = 7 * 86400
RUN_TAIL = "Продолжи с указанного шага, старый транскрипт не читай."

_lock = threading.Lock()
_turns: "OrderedDict[str, int]" = OrderedDict()


def _home() -> Path:
    return Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")


def _log(rec: dict[str, Any]) -> None:
    try:
        p = _home() / "logs" / "continuity.log"
        p.parent.mkdir(parents=True, exist_ok=True)
        rec = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), **rec}
        with open(p, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except OSError:
        pass


def _read(path: Path) -> tuple[str, int]:
    if path.is_symlink() or not path.is_file():
        return "", 0
    data = path.read_bytes()
    return data.decode("utf-8", errors="replace"), len(data)


# Lines of the installer's empty handoff template (templates/hermes-handoff.md) that are not open items.
_TEMPLATE_LINES = frozenset({
    "Только открытые пункты: поручение, текущий шаг, обещания, деньги, кто чего ждёт. Закрытое убирай, оставляя 2-4",
    "строки итога. Потолок 15 КБ. Новая сессия начинается с чтения этого файла.",
})


def _has_items(text: str) -> bool:
    """Any line besides headings, blank lines and the template's explanation paragraph (list markers not required)."""
    for line in text.splitlines():
        s = line.strip()
        if s and not s.startswith("#") and s not in _TEMPLATE_LINES:
            return True
    return False


def _next_turn(session: str) -> int:
    with _lock:
        n = _turns.pop(session, 0) + 1
        _turns[session] = n
        while len(_turns) > MAX_SESSIONS:
            _turns.popitem(last=False)
        return n


def _run_dir() -> Path:
    return Path(os.environ.get("AGENT_RUN_BASE") or Path.home() / ".claude-lab/shared/state/agent-run")


def _clip(text: Any, n: int) -> str:
    t = " ".join(str(text or "").split())
    return t if len(t) <= n else t[: n - 1] + "…"


def _run_alive(pid: Any, jid: str) -> bool:
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        raw = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return False
    return b"agent-run" in raw and jid.encode() in raw


def agent_run_lines() -> list[str]:
    """agent-run jobs of this role not yet told in their current state; marks them told."""
    try:
        role = (_home() / ".neurootdel-role").read_text(encoding="utf-8").strip()
    except OSError:
        return []
    if not re.fullmatch(r"[a-z0-9-]+", role):
        return []
    adir = _run_dir() / role
    if not adir.is_dir():
        return []
    picked = []
    for p in sorted(adir.glob("*.json")):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict):
            continue
        st = str(data.get("state", ""))
        if st == "running" and not _run_alive(data.get("pid"), str(data.get("id", ""))):
            st = "lost"
        try:
            told = p.with_suffix(".told").read_text(encoding="utf-8").strip()
        except OSError:
            told = ""
        if told == st:
            continue
        ref = data.get("finished_ts") or data.get("started_ts")
        if st != "running" and isinstance(ref, int) and time.time() - ref > RUN_MAX_AGE_SEC:
            continue
        picked.append((p, data, st))
    if not picked:
        return []
    lines = []
    for p, data, st in picked[:RUN_MAX_ITEMS]:
        ex = data.get("exit")
        lines.append(_clip(f"agent-run {data.get('id')} {_clip(data.get('name'), 30)}: {st}"
                           + (f" exit={ex}" if ex is not None else "")
                           + (f", дальше: {_clip(data.get('next'), 120)}" if data.get("next") else "")
                           + f", лог {data.get('log')}", 300))
        try:
            p.with_suffix(".told").write_text(st, encoding="utf-8")
        except OSError:
            pass
    if len(picked) > RUN_MAX_ITEMS:
        lines.append(f"и ещё {len(picked) - RUN_MAX_ITEMS}: agent-run.py list {role} --open")
    lines.append(RUN_TAIL)
    return lines


def build_context(session_id: Any) -> str | None:
    session = str(session_id or "")
    n = _next_turn(session)
    home = _home()
    hp, dp = home / "handoff.md", home / "decisions.md"
    try:
        text, size = _read(hp)
    except OSError:
        _log({"event": "read_error", "session": session[:24]})
        return None
    parts = []
    if n == 1:
        if _has_items(text):
            body = text if len(text) <= MAX_INJECT else text[:MAX_INJECT] + CUT.format(n=MAX_INJECT)
            parts.append(START.format(path=hp, decisions=dp, body=body))
        else:
            parts.append(EMPTY.format(path=hp, decisions=dp))
    elif n % REMIND_EVERY == 0:
        parts.append(REMIND.format(path=hp))
    if size > CAP_BYTES and (n == 1 or n % REMIND_EVERY == 0):
        parts.append(OVER.format(path=hp, kb=round(size / 1024, 1)))
    try:
        runs = agent_run_lines()
    except (OSError, ValueError, TypeError):
        runs = []
    if runs:
        parts.append("\n".join(runs))
        _log({"event": "agent_run", "session": session[:24], "items": len(runs) - 1})
    if not parts:
        return None
    _log({"event": "context", "session": session[:24], "turn": n, "handoff_bytes": size})
    return "\n\n".join(parts)


def on_pre_llm_call(session_id: str = "", **_: Any) -> dict | None:
    try:
        ctx = build_context(session_id)
    except Exception:  # noqa: BLE001 - never break a turn: no context is the safe outcome
        log.warning("continuity failed", exc_info=True)
        return None
    return {"context": ctx} if ctx else None


def register(ctx: Any) -> None:
    ctx.register_hook("pre_llm_call", on_pre_llm_call)
    _log({"event": "loaded"})
