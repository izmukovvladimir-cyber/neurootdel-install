#!/usr/bin/env python3
"""agent-run: long work that survives a restart or a session reset of the agent (installed by neurootdel-install).

A restart of the agent's service kills every process in its cgroup, nohup and setsid included. agent-run starts the
job as a transient unit of the agent user's OWN systemd manager (systemd-run --user; the installer enables lingering
for the agent user), so the job lives outside the agent's service and a restart does not cut it. A status file keeps
what the job is and the step after it; at the next session the agent is told once (Claude: SessionStart hook
interrupted-work-notice.py; GPT/Hermes: plugin continuity), in each new state.

  agent-run start <agent> <name> [--next "step after it ends"] -- <cmd...>
  agent-run status <agent> [id]
  agent-run note <agent> <id> "<next step>"
  agent-run list <agent> [--open]

<agent> is the agent's id: $AGENT_ID of a Claude agent, the role name of a GPT agent (its AGENTS.md names it).
State: ~/.claude-lab/shared/state/agent-run/<agent>/<id>.json and <id>.log (AGENT_RUN_BASE overrides, tests).
Times are shown in the owner's timezone (OWNER_TIMEZONE of guard.conf next to this file). Never prints env values.
"""
from __future__ import annotations

import json
import logging
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

sys.path.insert(0, str(Path(__file__).resolve().parent))
from guard_conf import read_raw  # noqa: E402

log = logging.getLogger("agent_run")

BASE = Path(os.environ.get("AGENT_RUN_BASE") or Path.home() / ".claude-lab/shared/state/agent-run")
MIN_FREE = 3 * 1024**3
CMD_SHORT = 60
SELF = Path(__file__).resolve()
AGENT_RE = re.compile(r"[a-z0-9-]+")
ID_RE = re.compile(r"[0-9]{8}-[0-9]{6}-[0-9a-f]{4}")
ENV_NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
# per-process or per-unit variables that must not leak into the new unit
ENV_SKIP = {"_", "SHLVL", "PWD", "OLDPWD", "TMUX", "TMUX_PANE", "INVOCATION_ID", "JOURNAL_STREAM",
            "SYSTEMD_EXEC_PID", "MANAGERPID", "NOTIFY_SOCKET", "LISTEN_PID", "LISTEN_FDS", "LISTEN_FDNAMES",
            "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS", "MAINPID", "FDSTORE", "WATCHDOG_PID", "WATCHDOG_USEC"}


def owner_tz() -> ZoneInfo:
    try:
        return ZoneInfo(read_raw().get("OWNER_TIMEZONE") or "Europe/Moscow")
    except (ZoneInfoNotFoundError, ValueError):
        return ZoneInfo("UTC")


def now_label() -> str:
    """Wall time in the owner's timezone with its abbreviation: `2026-12-17 10:00 MSK`."""
    return datetime.now(owner_tz()).strftime("%Y-%m-%d %H:%M %Z")


def short_cmd(cmd: list[str]) -> str:
    """First two words, basename of the program."""
    if not cmd:
        return "?"
    words = [Path(cmd[0]).name] + cmd[1:2]
    return " ".join(words)[:CMD_SHORT]


def agent_dir(agent: str) -> Path:
    if not AGENT_RE.fullmatch(agent):
        raise SystemExit(f"bad agent name: {agent!r}")
    return BASE / agent


def write_status(path: Path, data: dict) -> None:
    """Atomic write of a status file."""
    tmp = path.with_name(path.name + f".tmp{os.getpid()}")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, path)


def read_status(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def pid_alive(pid: object, jid: str = "") -> bool:
    """True when pid exists and is THIS job's agent-run wrapper (guards against pid reuse)."""
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        raw = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return False
    return b"agent-run" in raw and jid.encode() in raw


def effective_state(data: dict) -> str:
    """running with a dead wrapper is reported as lost, not as running forever."""
    st = str(data.get("state", ""))
    if st == "running" and not pid_alive(data.get("pid"), str(data.get("id", ""))):
        return "lost"
    return st


def split_dashdash(argv: list[str]) -> tuple[list[str], list[str]]:
    if "--" in argv:
        i = argv.index("--")
        return argv[:i], argv[i + 1:]
    return argv, []


def setenv_args() -> list[str]:
    """--setenv=NAME (no value): systemd-run copies the value from its own environment, so the
    unit keeps the caller's environment (config dirs, API keys). Values never touch argv or output."""
    return [f"--setenv={k}" for k in sorted(os.environ) if k not in ENV_SKIP and ENV_NAME_RE.fullmatch(k)]


def cmd_start(argv: list[str]) -> int:
    head, cmd = split_dashdash(argv)
    nxt = ""
    pos: list[str] = []
    i = 0
    while i < len(head):
        if head[i] == "--next" and i + 1 < len(head):
            nxt = head[i + 1]
            i += 2
        else:
            pos.append(head[i])
            i += 1
    if len(pos) != 2 or not cmd:
        print("usage: agent-run start <agent> <name> [--next STEP] -- <cmd...>", file=sys.stderr)
        return 2
    agent, name = pos
    adir = agent_dir(agent)
    if shutil.disk_usage("/").free < MIN_FREE:
        print("refused: less than 3 GB free on /", file=sys.stderr)
        return 3
    adir.mkdir(parents=True, exist_ok=True, mode=0o700)
    jid = f"{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    logp = adir / f"{jid}.log"
    stp = adir / f"{jid}.json"
    data = {
        "id": jid, "agent": agent, "name": name[:80], "cmd_short": short_cmd(cmd),
        "started": now_label(), "started_ts": int(time.time()), "state": "running", "exit": None,
        "next": nxt[:300], "log": str(logp), "cwd": os.getcwd(), "pid": None,
    }
    write_status(stp, data)
    env = dict(os.environ)
    env["XDG_RUNTIME_DIR"] = f"/run/user/{os.getuid()}"
    unit = f"agentrun-{agent}-{jid}"
    sd = [
        "systemd-run", "--user", f"--unit={unit}", "--collect", "--quiet",
        f"--working-directory={os.getcwd()}", *setenv_args(),
        "--", sys.executable or "/usr/bin/python3", str(SELF), "_run", agent, jid, "--", *cmd,
    ]
    try:
        res = subprocess.run(sd, env=env, capture_output=True, text=True, timeout=30, check=False)
        rc, err = res.returncode, res.stderr.strip()[:300]
    except (OSError, subprocess.TimeoutExpired) as exc:
        rc, err = 127, f"{type(exc).__name__}"
    if rc != 0:
        data.update(state="fail", exit=rc)
        write_status(stp, data)
        print(f"systemd-run failed rc={rc}: {err} (no user manager? the owner runs: sudo loginctl enable-linger "
              f"{os.environ.get('USER', '<agent user>')})", file=sys.stderr)
        return 1
    print(f"{jid} unit={unit} log={logp}")
    return 0


def cmd_run(argv: list[str]) -> int:
    """Wrapper inside the unit: run the command, write the final state."""
    head, cmd = split_dashdash(argv)
    if len(head) != 2 or not ID_RE.fullmatch(head[1]):
        return 2
    agent, jid = head
    adir = agent_dir(agent)
    stp = adir / f"{jid}.json"
    data = read_status(stp) or {}
    data["pid"] = os.getpid()
    write_status(stp, data)
    child: subprocess.Popen[bytes] | None = None
    stopped = False

    def on_term(signum: int, _frame: object) -> None:
        nonlocal stopped
        stopped = True
        if child is not None and child.poll() is None:
            child.terminate()

    signal.signal(signal.SIGTERM, on_term)
    rc = 127
    with open(adir / f"{jid}.log", "ab") as lf:
        try:
            child = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=lf, stderr=subprocess.STDOUT)
            rc = child.wait()
        except OSError as exc:
            lf.write(f"agent-run: cannot start: {exc}\n".encode())
    data = read_status(stp) or data
    data.update(state="done" if rc == 0 and not stopped else "fail", exit=rc if not stopped else -15,
                finished=now_label(), finished_ts=int(time.time()))
    write_status(stp, data)
    return rc


def told_state(status: Path) -> str:
    try:
        return status.with_suffix(".told").read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def job_files(agent: str) -> list[Path]:
    adir = agent_dir(agent)
    return sorted(adir.glob("*.json")) if adir.is_dir() else []


def fmt(data: dict) -> str:
    st = effective_state(data)
    ex = data.get("exit")
    tail = f" exit={ex}" if ex is not None else ""
    nxt = f" | next: {data['next']}" if data.get("next") else ""
    return f"{data.get('id')} {data.get('name')} [{st}{tail}] {data.get('cmd_short')} log={data.get('log')}{nxt}"


def cmd_status(argv: list[str]) -> int:
    if not argv:
        print("usage: agent-run status <agent> [id]", file=sys.stderr)
        return 2
    agent = argv[0]
    if len(argv) > 1:
        if not ID_RE.fullmatch(argv[1]):
            print("bad id", file=sys.stderr)
            return 2
        data = read_status(agent_dir(agent) / f"{argv[1]}.json")
        if data is None:
            print("not found", file=sys.stderr)
            return 1
        print(json.dumps({**data, "state": effective_state(data)}, ensure_ascii=False))
        return 0
    return cmd_list([agent])


def cmd_note(argv: list[str]) -> int:
    if len(argv) != 3 or not ID_RE.fullmatch(argv[1]):
        print('usage: agent-run note <agent> <id> "<next step>"', file=sys.stderr)
        return 2
    stp = agent_dir(argv[0]) / f"{argv[1]}.json"
    data = read_status(stp)
    if data is None:
        print("not found", file=sys.stderr)
        return 1
    data["next"] = argv[2][:300]
    write_status(stp, data)
    if data.get("state") != "running":
        stp.with_suffix(".told").unlink(missing_ok=True)  # changed next step of a finished job: tell again
    return 0


def cmd_list(argv: list[str]) -> int:
    if not argv:
        print("usage: agent-run list <agent> [--open]", file=sys.stderr)
        return 2
    only_open = "--open" in argv
    for p in job_files(argv[0]):
        data = read_status(p)
        if data is None:
            continue
        st = effective_state(data)
        if only_open and st != "running" and told_state(p) == st:
            continue
        print(fmt(data))
    return 0


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    cmds = {"start": cmd_start, "_run": cmd_run, "status": cmd_status, "note": cmd_note, "list": cmd_list}
    fn = cmds.get(argv[0])
    if fn is None:
        print(__doc__, file=sys.stderr)
        return 2
    return fn(argv[1:])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
