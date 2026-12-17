#!/usr/bin/env python3
"""order_isolated.py -- helper of tests/test_order_isolated.sh (#2068 item 3), an isolated copy of the delivery
chain: temp state dirs, a TEST HMAC secret, no network beyond 127.0.0.1, never the live state.

    webhook <shop> <secret_file> <order> <client> <product> [--sum S | --no-sum] [--currency C | --no-currency]
            [--status S] [--wrong-secret] [--days-ago N] [--numeric-order] [--raw-product JSON] [--raw-client JSON]
            [--date ISO]
        A Prodamus-style payload signed with the TEST secret (the scheme of tests/helpers/order_sandbox.py),
        verified with the shop's test secret and appended to <shop>/webhooks-<day>.jsonl in the receiver's line
        shape {ts, sign_ok, fields, data}. --wrong-secret signs with another secret (a foreign signature).
    replay <shop> <order>
        Appends the last journal line of <order> again, byte for byte (a repeated event).
    forget <shop> <order>
        Drops <order> from <shop>/delivered.json (the daemon's record of that order lost).
    deliver <shop> <act> <daemon.py> <agent-activate.py> <chatlog> [--crash-on-send] [--slow SEC] [--barrier DIR]
        One cron run of the delivery daemon copy through its own main() (--once, its flock on deliver.lock), with
        ChatPlace replaced by a fake that appends every message to <chatlog> (JSONL) and the invite module off.
        --crash-on-send: the process kills itself with SIGKILL at the first message (after the key was issued).
        --slow: each message takes SEC seconds (the run holds the flock meanwhile).
        --barrier DIR: touch DIR/ready-<pid>, then wait for DIR/go (two runs started together).
        --crash-after N / --fail-on N / --error-after N: see FakeChatPlace (failure points after a message).
        --fail-conflict-read: reading keys.db order_conflicts raises (Codex team r6 H-R6-3, ISO-24).
        --fail-conflict-write: writing a conflict (or its tariffs) to keys.db raises (H-R6-3, ISO-25).
        --lookback-days N: the daemon's own --lookback-days (a manual run with a wider window, Codex team r7 ISO-29).
        --fail-mark-write: writing the keys.db conflict scan mark raises (Codex team r8 H-R8-1, ISO-33).
        --fail-tariff-write: writing only the conflict's tariffs raises, the conflict row is written (r8 ISO-36).
        --fail-pending-read all|N[,M..]: reading <shop>/azv-scan-pending.json raises EIO (every read / the N-th read
            of this run); an absent file stays absent (r9 H-R9-1, ISO-37/38).
        --fail-state-list: listing <shop> raises PermissionError, files of known names stay reachable (r10 ISO-40a).
        Codex team r11 (#2068 r12):
        --fail-purchase-write N: the N-th purchase record of the run raises sqlite3.OperationalError("disk I/O
            error") (H-R11-1, ISO-41a/b).
        --fail-state-list-after N: listing <shop> yields N entries, then the next step raises EIO (ISO-41c).
        --invites PRODUCT: the invite module ON for PRODUCT (an intro text, one fake link per order), still no
            network (H-R11-2, ISO-42).
        --fail-config-read-after N: every read of <act>/config.json after the N-th of this process raises EIO
            (pathlib read_text / read_bytes; H-R11-2, ISO-42).
        --fail-offer-at ISO[,ISO..]: the offer lookup of a line paid at exactly that time raises EIO (H-R11-3, ISO-43).
        --dirsync-fail NAME:EINVAL|ENOTSUP: the directory fsync right after the rename of <shop>/NAME fails with
            that errno (H-R11-4, ISO-44; EIO too, r13 ISO-45).
        --fail-stamp-read-once: the first read of <shop>/azv-scan-scheme.json in the run raises EIO (r13 ISO-45).
        --dirsync-fail-all ERRNO: every directory fsync of the run fails with that errno (r13 ISO-45c).
        --fail-purchases-read: reading the verified purchase records raises «disk I/O error» (r13 ISO-47).
        --hidden-exists FUNC: agent-activate's keys.db existence check inside FUNC fails while the db exists:
            Path.exists answers False, os.stat raises EIO (r13 ISO-48).
        --fail-floor-write: committing the keys.db rescan bound raises «disk I/O error» (r14 ISO-49).
        --fail-journal-read DAY: reading the whole <shop>/webhooks-DAY.jsonl raises EIO (r14 ISO-50c).
    corrupt <journal> <order> status|order|sign|torn|syntax
        One invalid UTF-8 byte inside a JSON string of the order's line(s): the payment status, the order id or the
        sign_ok field name (r13 ISO-46); r14 ISO-50a/b: the line torn right after its whole order id (valid UTF-8,
        broken JSON) / one invalid byte right after it, outside any string.
    mark-shift <act> <days>
        Moves the keys.db conflict scan mark <days> into the past (time passing for a test that ages its journals
        by renaming them); no mark / no keys.db -> nothing to move.
    mark-clear <act>
        Drops the keys.db conflict scan mark (a db before r6 / a fresh install: the daemon's first survey, r8 ISO-34).
    mark-stale <act> <lookback>
        Replaces the mark with one of a version before r7 (no "v"): starts now, <lookback> days (r8 ISO-35).
    cfg <act> set <a/b> <json> | cfg <act> del <a/b>
        The curator's edit of the activation config copy (a price change, a product removed, a resolution).
    trace <shop> <act> <chatlog> <order> <client>
        One line: delivered.json entry, keys.db rows of the order, messages in the client's chat, refusal.
    keycheck <act> <chatlog> <order> <client>
        "match" when every key sent to the client's chat hashes to the stored key_hash of the order.
    limits <agent-activate.py> <act> <order>
        The activation limits of the order's key (same constants for every tariff) and the key row's rebinds.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import signal
import sqlite3
import sys
import time
import types
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from order_sandbox import prodamus_sign, prodamus_verify  # noqa: E402

MSK = timezone(timedelta(hours=3))
KEY_PREFIX_TEXT = "Твой ключ: "
_sleep = time.sleep   # kept before the daemon's sleep is silenced


def _safe(*paths: Path) -> None:
    """The isolated copy never touches the live state."""
    for p in paths:
        if str(p.resolve()).startswith("/home/edgelab/var/"):
            raise SystemExit(f"refused: {p} is live state")


def _load(name: str, path: Path) -> types.ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def _opt(argv: list[str], name: str) -> str | None:
    return argv[argv.index(name) + 1] if name in argv else None


def _journal_lines(shop: Path) -> list[tuple[Path, str]]:
    out = []
    for f in sorted(shop.glob("webhooks-*.jsonl")):
        out += [(f, line) for line in f.read_text(encoding="utf-8").splitlines() if line.strip()]
    return out


def cmd_webhook(shop: Path, secret_file: Path, order: str, client: str, product: str, argv: list[str]) -> int:
    secret = secret_file.read_bytes().strip()
    # --numeric-order: order_id/order_num as JSON numbers (Codex team r5 H-R5-2); --raw-product / --raw-client JSON:
    # a structurally wrong id (a list, an object) on a signed line (M-R5-2); --date ISO: the payment time Prodamus
    # reports (the price in effect then decides, H-R5-4)
    oid: object = int(order) if "--numeric-order" in argv else order
    prod: object = json.loads(_opt(argv, "--raw-product")) if "--raw-product" in argv else product
    cli: object = json.loads(_opt(argv, "--raw-client")) if "--raw-client" in argv else client
    data = {"order_id": oid, "order_num": oid, "payment_status": _opt(argv, "--status") or "success",
            "_param_product_id": prod, "_param_client_id": cli,
            "customer_email": f"{client}@example.invalid", "date": _opt(argv, "--date") or datetime.now(MSK).isoformat()}
    if "--no-sum" not in argv:
        data["sum"] = _opt(argv, "--sum") or "300.00"
    if "--no-currency" not in argv:
        data["currency"] = _opt(argv, "--currency") or "rub"
    sign = prodamus_sign(data, secret + b"-foreign" if "--wrong-secret" in argv else secret)
    ok = prodamus_verify(data, sign, secret)          # the receiver's check with the shop's (test) secret
    shop.mkdir(parents=True, exist_ok=True)
    rec = {"ts": datetime.now(MSK).isoformat(), "sign_ok": ok, "fields": sorted(data), "data": data}
    line = json.dumps(rec, ensure_ascii=False)
    # --days-ago N: the line lands in the journal of that earlier day (the receiver writes one file per day)
    day = datetime.now(MSK) - timedelta(days=int(_opt(argv, "--days-ago") or 0))
    with open(shop / f"webhooks-{day.strftime('%Y-%m-%d')}.jsonl", "a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    print(f"sign_ok={str(ok).lower()} status={data['payment_status']} sum={data.get('sum', '<absent>')} "
          f"currency={data.get('currency', '<absent>')} line_sha={hashlib.sha256(line.encode()).hexdigest()[:12]}")
    return 0


def cmd_replay(shop: Path, order: str) -> int:
    last = None
    for f, line in _journal_lines(shop):
        rec = json.loads(line)
        if (rec.get("data") or {}).get("order_id") == order:
            last = (f, line)
    if last is None:
        print("no line to replay", file=sys.stderr)
        return 1
    with open(last[0], "a", encoding="utf-8") as fh:
        fh.write(last[1] + "\n")
    print(f"replayed line_sha={hashlib.sha256(last[1].encode()).hexdigest()[:12]}")
    return 0


def cmd_forget(shop: Path, order: str) -> int:
    path = shop / "delivered.json"
    d = json.loads(path.read_text(encoding="utf-8"))
    d.pop(order, None)
    path.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
    return 0


class FakeChatPlace:
    """Every client has a chat; every message goes to the chat log file; nothing leaves the box.
    Failure points, counted per process from message 1 (Codex team r4 M-R4-4):
      crash           SIGKILL before the first message is accepted (after the key was issued);
      crash_after N   SIGKILL right after message N was accepted (written), before anything else;
      fail_on N       message N is NOT accepted, the call raises (e.g. the guide link after the key);
      error_after N   message N IS accepted, then the call raises (the client saw an error / timeout)."""
    log_path: Path = Path("/dev/null")
    crash = False
    crash_after = 0
    fail_on = 0
    error_after = 0
    slow = 0.0
    count = 0

    def __init__(self, key: str) -> None:
        self.key = key

    def find_chats(self, wanted: set) -> dict:
        return {c: {"chatId": f"chat-{c}", "typeName": "open"} for c in wanted}

    def deliver(self, chat: dict, text: str) -> None:
        if FakeChatPlace.crash:
            os.kill(os.getpid(), signal.SIGKILL)      # a hard crash: no finally, no except, no flush
        FakeChatPlace.count += 1
        n = FakeChatPlace.count
        if n == FakeChatPlace.fail_on:
            raise RuntimeError(f"fake ChatPlace: message {n} not accepted")
        if FakeChatPlace.slow:
            _sleep(FakeChatPlace.slow)
        with open(FakeChatPlace.log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"chat": chat["chatId"], "text": text, "pid": os.getpid()},
                                ensure_ascii=False) + "\n")
            fh.flush()
            os.fsync(fh.fileno())
        if n == FakeChatPlace.crash_after:
            os.kill(os.getpid(), signal.SIGKILL)
        if n == FakeChatPlace.error_after:
            raise TimeoutError(f"fake ChatPlace: message {n} accepted, the reply timed out")

    def call(self, *a: object, **k: object) -> list:
        return []


def cmd_deliver(shop: Path, act: Path, daemon: Path, activate: Path, chatlog: Path, argv: list[str]) -> int:
    _safe(shop, act, chatlog)
    ti = types.ModuleType("tg_invite")

    class InviteError(Exception):
        pass
    ti.InviteError = InviteError
    ti.load_config = lambda *a, **k: {"enabled": False}
    cpm = types.ModuleType("chatplace_client")
    cpm.ChatPlace = FakeChatPlace
    sys.modules["tg_invite"], sys.modules["chatplace_client"] = ti, cpm
    FakeChatPlace.log_path = chatlog
    FakeChatPlace.crash = "--crash-on-send" in argv
    FakeChatPlace.crash_after = int(_opt(argv, "--crash-after") or 0)
    FakeChatPlace.fail_on = int(_opt(argv, "--fail-on") or 0)
    FakeChatPlace.error_after = int(_opt(argv, "--error-after") or 0)
    FakeChatPlace.slow = float(_opt(argv, "--slow") or 0)
    inv_prod = _opt(argv, "--invites")
    if inv_prod:
        # r12 ISO-42: the invite module ON for one product, no network: the links are fake, made here
        icfg = {"enabled": True, "bot_token_file": "/dev/null", "products": {inv_prod: {
            "intro_text": "Ссылки на закрытый канал:", "targets": [{"key": "lessons", "title": "Уроки", "chat_id": -1}]}}}
        ti.load_config = lambda *a, **k: icfg
        ti.load_admin_token = lambda c: "test-not-a-token"
        ti.issue_for_order = lambda c, t, p, o, **kw: [{"invite_link": f"https://t.me/+iso-{o}", "title": "Уроки"}]
        ti.format_links = lambda links: "\n".join(x["invite_link"] for x in links)
    D = _load("deliver_daemon", daemon)
    A = _load("agent_activate", activate)
    # every live default of both modules points into the temp copy
    A.STATE_DIR, A.ORDER_SECRET_FILE, A.PAYMENTS_DIR = act, act / "order-secret", shop
    store = A.Store(state_dir=act, order_secret_file=act / "order-secret")
    keyf = shop / "chatplace-key"
    keyf.write_text("test-not-a-key", encoding="utf-8")
    D.STATE_DIR, D.DELIVERED_FILE, D.LOCK_FILE = shop, shop / "delivered.json", shop / "deliver.lock"
    D.CHATPLACE_KEY_FILE, D.INVITE_CONFIG = keyf, None
    D.START_ENABLED = False
    D.AZV_CONFIG, D.AZV_MODULE = store.config_path, activate
    D.time.sleep = lambda s: None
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
    # r12: the daemon pins agent-activate's config reads to its one snapshot per run (a base version: as it is)
    getattr(D, "pin_azv_module", lambda m: m)(A)
    if "--fail-purchase-write" in argv:
        nth, real_rp, seen_rp = int(_opt(argv, "--fail-purchase-write") or 1), D._azv_mod.record_purchase, {"n": 0}

        def record_purchase(*a: object, **k: object) -> object:
            seen_rp["n"] += 1
            if seen_rp["n"] == nth:
                raise sqlite3.OperationalError("disk I/O error")
            return real_rp(*a, **k)
        D._azv_mod.record_purchase = record_purchase
    if "--fail-offer-at" in argv:
        bad_at = {datetime.fromisoformat(x).isoformat() for x in (_opt(argv, "--fail-offer-at") or "").split(",") if x}
        real_ol = D._azv_mod.offer_label

        def offer_label(p: object, s: object, c: object, at: object = None) -> object:
            if isinstance(at, datetime) and at.isoformat() in bad_at:
                raise OSError(5, "Input/output error (test: offer lookup)")
            return real_ol(p, s, c, at)
        D._azv_mod.offer_label = offer_label
    after = _opt(argv, "--fail-config-read-after")
    if after is not None:
        cfg_path, seen_cfg = str(store.config_path), {"n": 0}
        real_rt, real_rb = Path.read_text, Path.read_bytes

        def _cfg_check(self: Path) -> None:
            if str(self) == cfg_path:
                seen_cfg["n"] += 1
                if seen_cfg["n"] > int(after):
                    raise OSError(5, "Input/output error (test: config read)", str(self))

        def read_text(self: Path, *a: object, **k: object) -> str:
            _cfg_check(self)
            return real_rt(self, *a, **k)

        def read_bytes(self: Path) -> bytes:
            _cfg_check(self)
            return real_rb(self)
        Path.read_text, Path.read_bytes = read_text, read_bytes
    dsf = _opt(argv, "--dirsync-fail")
    if dsf:
        import errno as _errno
        ds_name, ds_code = dsf.split(":")
        last = {"name": None}
        real_replace = Path.replace

        def replace(self: Path, target: object) -> object:
            last["name"] = Path(os.fspath(target)).name
            return real_replace(self, target)
        Path.replace = replace
        dir_fds: set = set()

        class _OS:
            def __getattr__(self, name: str) -> object:
                return getattr(os, name)

            def open(self, path: object, flags: int, *a: object, **k: object) -> int:
                fd = os.open(path, flags, *a, **k)
                if os.path.isdir(path):
                    dir_fds.add(fd)
                return fd

            def fsync(self, fd: int) -> None:
                if fd in dir_fds and last["name"] == ds_name:
                    code = getattr(_errno, ds_code)
                    raise OSError(code, os.strerror(code) + " (test: directory fsync)")
                return os.fsync(fd)

            def close(self, fd: int) -> None:
                dir_fds.discard(fd)
                return os.close(fd)
        D.os = _OS()
    lst_after = _opt(argv, "--fail-state-list-after")
    if lst_after is not None:
        real_sd = os.scandir

        class _Listing:
            def __init__(self, it: object) -> None:
                self.it, self.n = it, 0

            def __enter__(self) -> object:
                return self

            def __exit__(self, *exc: object) -> None:
                self.it.close()

            def __iter__(self) -> object:
                return self

            def __next__(self) -> object:
                if self.n >= int(lst_after):
                    raise OSError(5, "Input/output error (test: listing step)")
                self.n += 1
                return next(self.it)

        def scandir_after(p: object = ".") -> object:
            if os.path.abspath(os.fspath(p)) == os.path.abspath(shop):
                return _Listing(real_sd(p))
            return real_sd(p)
        os.scandir = scandir_after
    if "--fail-conflict-read" in argv:
        D._azv_mod.order_conflicts = lambda: (_ for _ in ()).throw(OSError("test: order_conflicts unreadable"))
    if "--fail-conflict-write" in argv:
        D._azv_mod.record_conflict = lambda o, why: (_ for _ in ()).throw(OSError("test: order_conflicts read-only"))
        D._azv_mod.record_conflict_tariffs = lambda o, t: (_ for _ in ()).throw(OSError("test: keys.db read-only"))
    if "--fail-tariff-write" in argv:
        D._azv_mod.record_conflict_tariffs = lambda o, t: (_ for _ in ()).throw(OSError("test: conflict_tariffs read-only"))
    if "--fail-mark-write" in argv:
        D._azv_mod.set_conflict_scan_mark = lambda at, days: (_ for _ in ()).throw(OSError("test: meta read-only"))
    fail_reads = _opt(argv, "--fail-pending-read")
    if fail_reads:
        # Codex team r9 H-R9-1 (ISO-37/38): a transient EIO on reading the pending scan note, by the 1-based number of
        # the read in this run ("all" = every read). Patched on pathlib itself, so it hits any daemon version.
        which = None if fail_reads == "all" else {int(x) for x in fail_reads.split(",")}
        real_read_text = Path.read_text
        seen = {"n": 0}

        def read_text(self: Path, *a: object, **k: object) -> str:
            if self.name == "azv-scan-pending.json":
                seen["n"] += 1
                if which is None or seen["n"] in which:
                    if not self.exists():
                        raise FileNotFoundError(2, "No such file or directory", str(self))
                    raise OSError(5, "Input/output error (test)", str(self))
            return real_read_text(self, *a, **k)
        Path.read_text = read_text
    if "--fail-state-list" in argv:
        # Codex team r10 H-R10-2 (ISO-40a): listing <shop> raises PermissionError while every file of a known name
        # stays reachable. Patched on os.scandir itself: pathlib.glob (any daemon version) and os.scandir both hit it.
        real_scandir = os.scandir

        def scandir(p: object = ".") -> object:
            if os.path.abspath(os.fspath(p)) == os.path.abspath(shop):
                raise PermissionError(13, "Permission denied (test)", os.fspath(p))
            return real_scandir(p)
        os.scandir = scandir
    if "--fail-stamp-read-once" in argv:
        # r13 ISO-45 (H-R12-1): the first read of the migration stamp of this run fails with EIO (the stamp is there)
        real_rt_st, seen_st = Path.read_text, {"n": 0}

        def read_text_st(self: Path, *a: object, **k: object) -> str:
            if self.name == "azv-scan-scheme.json":
                seen_st["n"] += 1
                if seen_st["n"] == 1:
                    raise OSError(5, "Input/output error (test: stamp read)", str(self))
            return real_rt_st(self, *a, **k)
        Path.read_text = read_text_st
    dsa = _opt(argv, "--dirsync-fail-all")
    if dsa:
        # r13 ISO-45c: every directory fsync of the run fails (also the confirmation of a note left by an earlier run)
        import errno as _errno2
        dir_fds2: set = set()

        class _OS2:
            def __getattr__(self, name: str) -> object:
                return getattr(os, name)

            def open(self, path: object, flags: int, *a: object, **k: object) -> int:
                fd = os.open(path, flags, *a, **k)
                if os.path.isdir(path):
                    dir_fds2.add(fd)
                return fd

            def fsync(self, fd: int) -> None:
                if fd in dir_fds2:
                    code = getattr(_errno2, dsa)
                    raise OSError(code, os.strerror(code) + " (test: directory fsync)")
                return os.fsync(fd)

            def close(self, fd: int) -> None:
                dir_fds2.discard(fd)
                return os.close(fd)
        D.os = _OS2()
    if "--fail-floor-write" in argv:
        # r14 ISO-49 (H-R13-1): committing the rescan bound to keys.db fails
        D._azv_mod.set_conflict_rescan_floor = lambda frm: (_ for _ in ()).throw(
            sqlite3.OperationalError("disk I/O error"))
    jday = _opt(argv, "--fail-journal-read")
    if jday:
        # r14 ISO-50c (H-R13-2): reading the whole webhook journal of that day fails with EIO (the file is there)
        real_rb_j, jname = Path.read_bytes, f"webhooks-{jday}.jsonl"

        def read_bytes_j(self: Path, *a: object, **k: object) -> bytes:
            if self.name == jname and os.path.abspath(self.parent) == os.path.abspath(shop):
                raise OSError(5, "Input/output error (test: journal read)", str(self))
            return real_rb_j(self, *a, **k)
        Path.read_bytes = read_bytes_j
    if "--fail-purchases-read" in argv:
        # r13 ISO-47: the verified purchase records cannot be read (sqlite's «disk I/O error»)
        D._azv_mod.purchased_orders = lambda: (_ for _ in ()).throw(sqlite3.OperationalError("disk I/O error"))
    hidden = _opt(argv, "--hidden-exists")
    if hidden:
        # r13 ISO-48 (H-R12-4): agent-activate's existence check of keys.db made inside the function <hidden> fails
        # while the db exists: Path.exists answers False (Python 3.14), os.stat raises EIO (a strict check)
        db_path, real_exists, real_stat = Path(store.db_path), Path.exists, os.stat

        def _inside() -> bool:
            f = sys._getframe(2)
            while f is not None:
                if f.f_code.co_name == hidden:
                    return True
                f = f.f_back
            return False

        def exists_h(self: Path, *a: object, **k: object) -> bool:
            if Path(self) == db_path and _inside():
                return False
            return real_exists(self, *a, **k)

        def stat_h(path: object, *a: object, **k: object) -> object:
            if not isinstance(path, int) and Path(os.fspath(path)) == db_path and _inside():
                raise OSError(5, "Input/output error (test: keys.db existence check)", os.fspath(path))
            return real_stat(path, *a, **k)
        Path.exists, os.stat = exists_h, stat_h
    barrier = _opt(argv, "--barrier")
    if barrier:
        Path(barrier, f"ready-{os.getpid()}").touch()
        deadline = time.monotonic() + 20
        while not Path(barrier, "go").exists() and time.monotonic() < deadline:
            _sleep(0.005)
    sys.argv = [str(daemon), "--once"] + (["--lookback-days", _opt(argv, "--lookback-days")]
                                           if "--lookback-days" in argv else [])
    return D.main()


def _rows(act: Path, order: str) -> list[dict]:
    db = act / "keys.db"
    if not db.exists():
        return []
    with sqlite3.connect(f"file:{db}?mode=ro", uri=True) as conn:
        conn.row_factory = sqlite3.Row
        return [dict(r) for r in conn.execute(
            "SELECT key_hash, key_hint, client_id, status, tariff, machine_hash, downloads, rebinds_left"
            " FROM keys WHERE order_id = ?", (order,))]


def _chat(chatlog: Path, client: str) -> list[str]:
    if not chatlog.exists():
        return []
    msgs = [json.loads(x) for x in chatlog.read_text(encoding="utf-8").splitlines() if x.strip()]
    return [m["text"] for m in msgs if m["chat"] == f"chat-{client}"]


def cmd_trace(shop: Path, act: Path, chatlog: Path, order: str, client: str) -> int:
    try:
        entry = json.loads((shop / "delivered.json").read_text(encoding="utf-8")).get(order)
    except FileNotFoundError:
        entry = None
    shown = "absent" if entry is None else json.dumps(
        {k: v for k, v in entry.items() if k != "email"}, ensure_ascii=False, separators=(",", ":"))
    rows = _rows(act, order)
    rows_s = ";".join(f"{r['tariff']}/{r['status']}/client={r['client_id']}/hint=…{r['key_hint']}"
                      f"/dl={r['downloads']}" for r in rows) or "-"
    msgs = _chat(chatlog, client)
    keys = sum(1 for m in msgs if m.startswith(KEY_PREFIX_TEXT))
    refused = "-"
    rf = shop / "azv-refused.jsonl"
    if rf.exists():
        recs = []
        for x in rf.read_text(encoding="utf-8", errors="replace").splitlines():
            try:
                recs.append(json.loads(x))
            except Exception:     # noqa: BLE001 -- also RecursionError of a deeply nested line (ISO-21)
                continue          # a damaged line (ISO-14) is not this trace's business
        mine = [r["reason"] for r in recs if isinstance(r, dict) and r.get("order") == order]
        refused = mine[-1] if mine else "-"
    print(f"delivered.json={shown} | keys.db rows={len(rows)} [{rows_s}] | chat({client}) msgs={len(msgs)} "
          f"key_msgs={keys} | refused={refused}")
    return 0


def cmd_keycheck(act: Path, chatlog: Path, order: str, client: str) -> int:
    rows = _rows(act, order)
    keys = [m[len(KEY_PREFIX_TEXT):] for m in _chat(chatlog, client) if m.startswith(KEY_PREFIX_TEXT)]
    ok = len(rows) == 1 and keys and all(hashlib.sha256(k.encode()).hexdigest() == rows[0]["key_hash"] for k in keys)
    print("match" if ok else "mismatch")
    return 0 if ok else 1


def cmd_limits(activate: Path, act: Path, order: str) -> int:
    A = _load("agent_activate", activate)
    rows = _rows(act, order)
    rb = rows[0]["rebinds_left"] if rows else "-"
    print(f"servers_per_key=1 rebinds_left={rb} per_ip_daily={A.PER_IP_DAILY} per_key_daily={A.PER_KEY_DAILY} "
          f"global_failed_daily={A.GLOBAL_DAILY}")
    return 0


def cmd_mark_shift(act: Path, days: str) -> int:
    _safe(act)
    db = act / "keys.db"
    if not db.exists():
        return 0
    with sqlite3.connect(db) as conn:
        try:
            row = conn.execute("SELECT value FROM meta WHERE name = 'conflict_scan_mark'").fetchone()
        except sqlite3.Error:
            return 0          # a db without the mark (before Codex team r6)
        if row:
            mark = json.loads(row[0])
            mark["at"] = (datetime.fromisoformat(mark["at"]) - timedelta(days=float(days))).isoformat()
            conn.execute("UPDATE meta SET value = ? WHERE name = 'conflict_scan_mark'", (json.dumps(mark),))
    return 0


def cmd_mark_set(act: Path, value: str | None) -> int:
    """The conflict scan mark replaced by `value` (None = dropped); no keys.db -> nothing to change."""
    _safe(act)
    db = act / "keys.db"
    if not db.exists():
        return 0
    with sqlite3.connect(db) as conn:
        if value is None:
            conn.execute("DELETE FROM meta WHERE name = 'conflict_scan_mark'")
        else:
            conn.execute("INSERT OR REPLACE INTO meta (name, value) VALUES ('conflict_scan_mark', ?)", (value,))
    return 0


def cmd_cfg(act: Path, op: str, path: str, value: str | None) -> int:
    """The curator's edit of the activation config copy: set <a/b/c> <json> | del <a/b/c>."""
    _safe(act)
    f = act / "config.json"
    cfg = json.loads(f.read_text(encoding="utf-8"))
    *parents, last = path.split("/")
    node = cfg
    for k in parents:
        node = node.setdefault(k, {})
    if op == "set":
        node[last] = json.loads(value or "null")
    elif op == "del":
        if isinstance(node, list):
            node.remove(last)
        else:
            node.pop(last, None)
    else:
        return 2
    f.write_text(json.dumps(cfg, ensure_ascii=False, indent=1), encoding="utf-8")
    return 0


def cmd_corrupt(path: Path, order: str, what: str) -> int:
    """r13 ISO-46 (H-R12-2): one invalid UTF-8 byte inside a JSON string of the order's journal line(s): the payment
    status, the order id or the sign_ok field name; the line stays syntactically valid JSON once decoded with U+FFFD."""
    want = json.dumps(order).encode()
    out, n = [], 0
    if what in ("torn", "syntax"):
        # r14 ISO-50a/b (H-R13-2): the order id stays whole; the line is torn right after it (valid UTF-8, broken
        # JSON) / gets one invalid UTF-8 byte right after it, outside any string (broken JSON once decoded leniently)
        for line in path.read_bytes().split(b"\n"):
            i = line.find(want)
            if i >= 0:
                cut = i + len(want)
                line, n = (line[:cut] if what == "torn" else line[:cut] + b"\xff" + line[cut:]), n + 1
            out.append(line)
        path.write_bytes(b"\n".join(out))
        print(f"corrupted {n} line(s)")
        return 0 if n else 1
    good, bad = {"status": (b'"success"', b'"succ\xffss"'), "order": (want, want[:-2] + b'\xff"'),
                 "sign": (b'"sign_ok"', b'"sign\xffok"')}[what]
    for line in path.read_bytes().split(b"\n"):
        if want in line and good in line:
            line, n = line.replace(good, bad, 1), n + 1
        out.append(line)
    path.write_bytes(b"\n".join(out))
    print(f"corrupted {n} line(s)")
    return 0 if n else 1


def main(argv: list[str]) -> int:
    cmd, rest = (argv[0], argv[1:]) if argv else ("", [])
    if cmd == "corrupt" and len(rest) == 3:
        return cmd_corrupt(Path(rest[0]), rest[1], rest[2])
    if cmd == "cfg" and len(rest) in (3, 4):
        return cmd_cfg(Path(rest[0]), rest[1], rest[2], rest[3] if len(rest) == 4 else None)
    if cmd == "mark-shift" and len(rest) == 2:
        return cmd_mark_shift(Path(rest[0]), rest[1])
    if cmd == "mark-clear" and len(rest) == 1:
        return cmd_mark_set(Path(rest[0]), None)
    if cmd == "mark-stale" and len(rest) == 2:
        return cmd_mark_set(Path(rest[0]), json.dumps({"at": datetime.now(MSK).isoformat(),
                                                       "lookback_days": int(rest[1])}))
    if cmd == "webhook" and len(rest) >= 5:
        return cmd_webhook(Path(rest[0]), Path(rest[1]), rest[2], rest[3], rest[4], rest[5:])
    if cmd == "replay" and len(rest) == 2:
        return cmd_replay(Path(rest[0]), rest[1])
    if cmd == "forget" and len(rest) == 2:
        return cmd_forget(Path(rest[0]), rest[1])
    if cmd == "deliver" and len(rest) >= 5:
        return cmd_deliver(*(Path(x) for x in rest[:5]), rest[5:])
    if cmd == "trace" and len(rest) == 5:
        return cmd_trace(Path(rest[0]), Path(rest[1]), Path(rest[2]), rest[3], rest[4])
    if cmd == "keycheck" and len(rest) == 4:
        return cmd_keycheck(Path(rest[0]), Path(rest[1]), rest[2], rest[3])
    if cmd == "limits" and len(rest) == 3:
        return cmd_limits(Path(rest[0]), Path(rest[1]), rest[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
