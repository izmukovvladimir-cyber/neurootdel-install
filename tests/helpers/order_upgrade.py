#!/usr/bin/env python3
"""order_upgrade.py -- helper of tests/test_order_upgrade.sh (#2068): the delivery daemon of ONE version (a code tree
given by path) over a state directory shared with the other version. No network, never the live state.

    deliver <codedir> <shop> <act> <chatlog> <invite_cfg> <invite_state> <apilog> [--fail-on N]
            [--fail-conflict-write]   (keys.db conflict writes raise, in any version: the r10 migration case)
        Loads <codedir>/tests/helpers/order_isolated.py (that version's own harness: ChatPlace fake, activation
        store bound to <act>, the daemon's main() with its flock) and runs one cron pass of
        <codedir>/server-copy/prodamus-deliver-daemon.py. The invite module is the REAL /home/edgelab/bin/tg_invite
        (the daemon's own import), pointed at <invite_cfg> / <invite_state>; only its Telegram call is replaced:
        every createChatInviteLink is appended to <apilog> and answered with a made-up link. Nothing leaves.
    snap <shop> <act> <chatlog> <invite_state> <apilog>
        One JSON line of the real artifacts: delivered.json ids, keys.db rows, key / all messages to chats,
        invite links created (apilog), invite entries in the state file, the links sent to chats and the links
        the invite state holds.
"""
from __future__ import annotations

import importlib.util
import json
import re
import sqlite3
import sys
import types
from pathlib import Path

BIN = "/home/edgelab/bin"


def _opt(argv: list[str], name: str) -> str | None:
    return argv[argv.index(name) + 1] if name in argv else None


def cmd_deliver(code: Path, shop: Path, act: Path, chatlog: Path, icfg: Path, istate: Path, apilog: Path,
                argv: list[str]) -> int:
    for p in (shop, act, chatlog, icfg, istate, apilog):
        if str(p.resolve()).startswith("/home/edgelab/var/"):
            raise SystemExit(f"refused: {p} is live state")
    sys.path.insert(0, BIN)
    import tg_invite as real  # the daemon's own import

    counter = {"n": 0}

    def fake_api(token: str, method: str, payload: dict, tries: int = 4, **kw: object) -> dict:
        if method != "createChatInviteLink":
            raise AssertionError(f"unexpected Telegram call {method}")
        counter["n"] += 1
        link = f"https://t.invalid/+{apilog.stat().st_size if apilog.exists() else 0}-{counter['n']}"
        with open(apilog, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"chat_id": payload["chat_id"], "name": payload.get("name")}) + "\n")
        return {"invite_link": link, "member_limit": payload["member_limit"],
                "expire_date": payload.get("expire_date")}

    real.call_api = fake_api
    sentinel = object()

    class Proxy:
        """What `import tg_invite` yields inside the daemon: the real module, config/state paths of this copy."""
        def __getattr__(self, name: str) -> object:
            if name == "load_config":
                return lambda path=sentinel: real.load_config(icfg)
            if name == "STATE_FILE":          # the invite stores the daemon reads (#2068 ISO-32): this copy's
                return istate
            if name == "JOURNAL_FILE":
                return istate.with_suffix(".jsonl")
            if name == "issue_for_order":
                return lambda *a, **k: real.issue_for_order(*a, state_path=istate, journal_path=istate.with_suffix(".jsonl"),
                                                            **k)
            return getattr(real, name)

        def __setattr__(self, name: str, value: object) -> None:
            pass          # the harness's own fake assignments (load_config = off) must not touch the real module

    proxy = Proxy()

    class _Types:
        SimpleNamespace = types.SimpleNamespace

        @staticmethod
        def ModuleType(name: str) -> object:
            return proxy if name == "tg_invite" else types.ModuleType(name)

    spec = importlib.util.spec_from_file_location("oi_version", code / "tests/helpers/order_isolated.py")
    oi = importlib.util.module_from_spec(spec)
    sys.path.insert(0, str(code / "tests/helpers"))
    spec.loader.exec_module(oi)
    oi.types = _Types
    if "--fail-conflict-write" in argv:
        # #2068 r10 migration case: writing a conflict to keys.db raises in ANY version (the old harness has no such
        # flag): the activation module that version's harness loads gets a raising record_conflict(_tariffs)
        real_load = oi._load

        def boom(*a: object, **k: object) -> None:
            raise OSError("test: order_conflicts read-only")

        def load(name: str, path: Path) -> types.ModuleType:
            mod = real_load(name, path)
            if name == "agent_activate":
                mod.record_conflict = boom
                if hasattr(mod, "record_conflict_tariffs"):
                    mod.record_conflict_tariffs = boom
            return mod
        oi._load = load
    return oi.cmd_deliver(shop, act, code / "server-copy/prodamus-deliver-daemon.py",
                          code / "server-copy/agent-activate.py", chatlog, argv)


def cmd_snap(shop: Path, act: Path, chatlog: Path, istate: Path, apilog: Path) -> int:
    def jl(p: Path) -> list:
        return [json.loads(x) for x in p.read_text(encoding="utf-8").splitlines() if x.strip()] if p.exists() else []
    delivered = sorted(json.loads((shop / "delivered.json").read_text(encoding="utf-8"))) \
        if (shop / "delivered.json").exists() else []
    rows = 0
    if (act / "keys.db").exists():
        with sqlite3.connect(f"file:{act / 'keys.db'}?mode=ro", uri=True) as c:
            rows = c.execute("SELECT COUNT(*) FROM keys").fetchone()[0]
    msgs = jl(chatlog)
    state = json.loads(istate.read_text(encoding="utf-8")) if istate.exists() else {}
    # which links went to the chat and which the invite state holds (#2068 ISO-32: the links sent after the update
    # are the ones the old version created)
    sent = sorted({u for m in msgs for u in re.findall(r"https://t\.invalid/\S+", m["text"])})
    held = sorted({str(v.get("invite_link")) for v in state.values() if isinstance(v, dict)})
    print(json.dumps({"delivered": delivered, "rows": rows, "msgs": len(msgs),
                      "sent_links": sent, "state_links": held,
                      "key_msgs": sum(1 for m in msgs if m["text"].startswith("Твой ключ: ")),
                      "link_msgs": sum(1 for m in msgs if "t.invalid" in m["text"]),
                      "links_created": len(jl(apilog)), "invite_state": len(state)}, sort_keys=True))
    return 0


def main(argv: list[str]) -> int:
    if argv and argv[0] == "deliver" and len(argv) >= 8:
        return cmd_deliver(*(Path(x) for x in argv[1:8]), argv[8:])
    if argv and argv[0] == "snap" and len(argv) == 6:
        return cmd_snap(*(Path(x) for x in argv[1:6]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
