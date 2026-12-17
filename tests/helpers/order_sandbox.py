#!/usr/bin/env python3
"""order_sandbox.py -- the paid-order half of tests/test_order_e2e.sh (#2068), no money, no network.

    order_sandbox.py webhook <state_dir> <secret_file> <order> <client> <product> [--wrong-secret]
        A Prodamus-style webhook payload is signed with the TEST secret (HMAC-SHA256 over the sorted,
        stringified JSON, slashes escaped, the scheme Prodamus documents for its "Sign" header), then
        verified the way the webhook receiver does before it writes the journal line the delivery daemon
        reads ({"sign_ok": ..., "data": ...} in webhooks-<day>.jsonl). --wrong-secret signs with another
        secret: the line is written with sign_ok false. The live receiver (prodamus-webhook.py) is NOT in
        this repository: sign/verify here is the test's own implementation of that scheme.
    order_sandbox.py deliver <state_dir> <activate_state_dir> <daemon.py> <agent-activate.py> <out_json>
        One run of the delivery daemon copy (run(once)) over that journal, with ChatPlace and the invite
        module replaced by fakes (no network) and the key store of the activation server copy in a temp
        dir. Writes {"sent": [[chat, text], ...], "delivered": {...}} to out_json.
"""
from __future__ import annotations

import hashlib
import hmac
import importlib.util
import json
import sys
import types
from datetime import datetime, timedelta, timezone
from pathlib import Path

MSK = timezone(timedelta(hours=3))


def _stringify(v: object) -> object:
    if isinstance(v, dict):
        return {str(k): _stringify(x) for k, x in sorted(v.items())}
    if isinstance(v, list):
        return [_stringify(x) for x in v]
    return "" if v is None else str(v)


def prodamus_sign(data: dict, secret: bytes) -> str:
    msg = json.dumps(_stringify(data), ensure_ascii=False, separators=(",", ":")).replace("/", "\\/")
    return hmac.new(secret, msg.encode("utf-8"), hashlib.sha256).hexdigest()


def prodamus_verify(data: dict, sign: str, secret: bytes) -> bool:
    return hmac.compare_digest(prodamus_sign(data, secret), sign or "")


def cmd_webhook(state: Path, secret_file: Path, order: str, client: str, product: str, wrong: bool) -> int:
    secret = secret_file.read_bytes().strip()
    # sum/currency as the receiver journals them; the e2e configs price every test product at 300 RUB
    data = {"order_id": order, "order_num": order, "payment_status": "success", "sum": "300.00", "currency": "rub",
            "_param_product_id": product, "_param_client_id": client,
            "customer_email": f"{client}@example.invalid", "date": datetime.now(MSK).isoformat()}
    sign = prodamus_sign(data, secret + b"-other" if wrong else secret)
    ok = prodamus_verify(data, sign, secret)        # the receiver's check, with the shop's (test) secret
    state.mkdir(parents=True, exist_ok=True)
    day = datetime.now(MSK).strftime("%Y-%m-%d")
    with open(state / f"webhooks-{day}.jsonl", "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"sign_ok": ok, "data": data}, ensure_ascii=False) + "\n")
    print(f"sign_ok={str(ok).lower()}")
    return 0


def _load(name: str, path: Path) -> types.ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


class FakeChatPlace:
    """The ChatPlace client: every client has a chat, every message is recorded, nothing leaves."""
    sent: list[list[str]] = []

    def __init__(self, key: str) -> None:
        self.key = key

    def find_chats(self, wanted: set) -> dict:
        return {c: {"chatId": f"chat-{c}", "typeName": "open"} for c in wanted}

    def deliver(self, chat: dict, text: str) -> None:
        FakeChatPlace.sent.append([chat["chatId"], text])

    def call(self, *a: object, **k: object) -> list:
        return []


def cmd_deliver(state: Path, act_state: Path, daemon: Path, activate: Path, out: Path) -> int:
    # fakes for the two live-only modules the daemon imports (never /home/edgelab/bin)
    ti = types.ModuleType("tg_invite")

    class InviteError(Exception):
        pass
    ti.InviteError = InviteError
    ti.load_config = lambda *a, **k: {"enabled": False}
    cpm = types.ModuleType("chatplace_client")
    cpm.ChatPlace = FakeChatPlace
    sys.modules["tg_invite"], sys.modules["chatplace_client"] = ti, cpm
    D = _load("deliver_daemon", daemon)
    A = _load("agent_activate", activate)
    store = A.Store(state_dir=act_state, order_secret_file=act_state / "order-secret")
    keyf = state / "chatplace-key"
    keyf.write_text("test-not-a-key", encoding="utf-8")
    D.STATE_DIR, D.DELIVERED_FILE, D.LOCK_FILE = state, state / "delivered.json", state / "deliver.lock"
    D.CHATPLACE_KEY_FILE, D.INVITE_CONFIG = keyf, None
    D.START_ENABLED = False
    D.AZV_CONFIG = store.config_path
    D.time.sleep = lambda s: None
    # the daemon's azv() module, bound to the temp store (its defaults point at live paths)
    D._azv_mod = types.SimpleNamespace(
        order_products=lambda: A.order_products(store),
        key_on_hold=lambda: A.key_on_hold(store),
        hold_order=lambda o, c, e, **kw: A.hold_order(o, c, e, store, **kw),
        mark_key_sent=lambda o, c, via: A.mark_key_sent(o, c, via, store),
        key_messages=lambda o, c, e, product_id="": A.key_messages(
            o, c, e, store, guide_link=lambda ci, n, od: f"https://guide.invalid/{od}", product_id=product_id),
        payment_refusal=lambda p, s, c: A.payment_refusal(p, s, c, store),
        purchase_refusal=lambda o, c, p, s, cur, at=None: A.purchase_refusal(o, c, p, s, cur, at, store),
        purchased_orders=lambda: A.purchased_orders(store),
        order_resolution=lambda o: A.order_resolution(o, store),
        record_purchase=lambda o, c, p, s, cur, **kw: A.record_purchase(o, c, p, s, cur, store, **kw),
        order_conflicts=lambda: A.order_conflicts(store),
        record_conflict=lambda o, why: A.record_conflict(o, why, store),
        record_conflict_tariffs=lambda o, tariffs: A.record_conflict_tariffs(o, tariffs, store),
        conflict_tariffs=lambda: A.conflict_tariffs(store),
        order_ids=lambda: A.order_ids(store),
        conflict_scan_mark=lambda: A.conflict_scan_mark(store),
        set_conflict_scan_mark=lambda at, days: A.set_conflict_scan_mark(at, days, store),
        conflict_rescan_floor=lambda: A.conflict_rescan_floor(store),     # r14 (H-R13-1)
        set_conflict_rescan_floor=lambda frm: A.set_conflict_rescan_floor(frm, store),
        clear_conflict_rescan_floor=lambda: A.clear_conflict_rescan_floor(store),
        offer_label=lambda p, s, c, at=None: A.offer_label(p, s, c, at, store))
    rc = D.run(True, 3, False)
    out.write_text(json.dumps({"rc": rc, "sent": FakeChatPlace.sent, "delivered": D.load_delivered()},
                              ensure_ascii=False), encoding="utf-8")
    return rc


def main(argv: list[str]) -> int:
    if len(argv) >= 6 and argv[0] == "webhook":
        return cmd_webhook(Path(argv[1]), Path(argv[2]), argv[3], argv[4], argv[5], "--wrong-secret" in argv[6:])
    if len(argv) == 6 and argv[0] == "deliver":
        return cmd_deliver(*(Path(x) for x in argv[1:6]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
