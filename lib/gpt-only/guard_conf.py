"""Settings of the gpt-only profile, read from guard.conf (installed as guard_conf.py next to hermes-*.py).

The profile writes <lib dir>/guard.conf (root-owned, no secrets) as plain KEY="value" lines. This is the small
GPT-only counterpart of lib/guard_conf.py: only what the Hermes memory tools read (the owner, the clock, the
agent user and its home). NEUROOTDEL_GUARD_CONF points to another file (tests).
"""
from __future__ import annotations

import os
import re
from dataclasses import dataclass
from pathlib import Path

_LINE = re.compile(r'^([A-Z_][A-Z0-9_]*)="([^"\\$`]*)"\s*$')


def conf_path() -> Path:
    env = os.environ.get("NEUROOTDEL_GUARD_CONF")
    return Path(env) if env else Path(__file__).resolve().parent / "guard.conf"


def read_raw(path: Path | None = None) -> dict[str, str]:
    out: dict[str, str] = {}
    try:
        with (path or conf_path()).open(encoding="utf-8") as fh:
            for line in fh:
                m = _LINE.match(line.rstrip("\n"))
                if m:
                    out[m.group(1)] = m.group(2)
    except (OSError, UnicodeDecodeError):
        return {}
    return out


@dataclass
class Conf:
    agent_user: str
    agent_home: Path
    owner_name: str
    owner_timezone: str

    @property
    def lab(self) -> Path:
        # Directory name of the shared state layout (the lib scripts keep their state here); not a vendor path.
        return self.agent_home / ".claude-lab"


def load(path: Path | None = None) -> Conf:
    raw = read_raw(path)
    user = raw.get("AGENT_USER", "neurootdel")
    return Conf(
        agent_user=user,
        agent_home=Path(raw.get("AGENT_HOME") or f"/home/{user}"),
        owner_name=raw.get("OWNER_NAME", ""),
        owner_timezone=raw.get("OWNER_TIMEZONE") or "Europe/Moscow",
    )
