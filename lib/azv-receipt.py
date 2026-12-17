#!/usr/bin/env python3
"""azv-receipt.py -- the tariff receipt of «Нейроотдел» on the installer's side (#2068).

The activation server signs {key_sha256, server_id, tariff, issued_at, version} with its Ed25519
private key and sends it in the X-AZV-Receipt header (base64 of {"alg","payload","sig","v"}).
install.sh ships the public key (lib/azv-receipt.pub) and calls this helper on install, --update
and the mode switch. The signature is checked by openssl 3 (pkeyutl -rawin): no Python crypto
dependency. Tariffs: SOLO < TEAM < AGENCY. What each feature needs is in FEATURES, one place.

    azv-receipt.py keysha <key>                      sha256 of the canonical key (rc 2: bad key)
    azv-receipt.py need <feature|tariff>             the tariff a feature needs
    azv-receipt.py from-header <value-file> <out>    header value -> receipt file (rc 3: malformed)
    azv-receipt.py verify --receipt F --pubkey P [--key-sha H] [--server-id S] [--need X]
                          [--tariff-file T]          prints "tariff=.. issued_at=.. receipt_sha=.."

    azv-receipt.py store --dir D --receipt F --key-sha H   the licence generation into D: receipt.json,
                          tariff, key.sha256, all three or none (journal D/.pending); prints the tariff
    azv-receipt.py recover --dir D                   finishes a store cut after its commit point, drops one
                          cut before it (rc 3: the journal does not match the files)
    azv-receipt.py quarantine --dir D                MANUAL only (the curator): moves the whole licence
                          generation of D (the three files, the journal, the .new files) into a new root-only
                          dir next to D and prints it; nothing is deleted. Then the owner activates again
                          online. rc 2: the journal is complete and matches (recover finishes it, nothing moved)

verify exit codes: 0 valid; 2 usage; 3 malformed or signature invalid (also an unusable public
key); 4 receipt of another key; 5 receipt of another server; 6 tariff below what is needed;
7 the plain tariff file next to the receipt was edited (differs from the signed tariff).
"""
from __future__ import annotations

import argparse
import base64
import binascii
import fcntl
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TARIFFS = ("SOLO", "TEAM", "AGENCY")
FEATURES = {
    "solo": "SOLO",              # --solo: one Claude agent («Агент за вечер»)
    "gpt-only": "SOLO",          # --profile gpt-only: one GPT agent
    "stage-intensive": "TEAM",   # --stage intensive: Coder + Auditor next to the agent
    "mode-switch": "TEAM",       # switching the agent GPT <-> Claude from chat
    "agency": "AGENCY",          # reserved: agency features (none exist in r29)
}
ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
HEX64 = re.compile(r"^[0-9a-f]{64}$")
FIELDS = ["issued_at", "key_sha256", "server_id", "tariff", "version"]
MAX_RECEIPT = 4096
LICENSE_FILES = ("receipt.json", "tariff", "key.sha256")   # one generation: replaced together or not at all
PENDING = ".pending"
# a committed generation that does not verify is never installed, and no automatic step clears it (that would let a
# damaged licence dir be "repaired" into an unchecked one). Removing only the journal would leave a mixed
# generation (a new receipt beside an old tariff) that every check refuses, also the --solo activation's (Codex r3
# M-R3-3): the curator moves the WHOLE generation aside (quarantine), and the online activation writes a new one.
MANUAL = ("the curator moves the whole licence generation aside: sudo python3 /usr/local/lib/<agent>/azv-receipt.py "
          "quarantine --dir <this licence dir> (kept, nothing deleted), then the owner activates again (--solo with "
          "the key)")


class Refuse(Exception):
    def __init__(self, rc: int, msg: str) -> None:
        super().__init__(msg)
        self.rc = rc


def canonical_key(text: str) -> str | None:
    """Same rule as the activation server (normalize_key): case, dashes, O/I/L typos."""
    s = re.sub(r"[\s\-_]", "", text or "").upper().translate(str.maketrans("OIL", "011"))
    if not s.startswith("AZV"):
        return None
    body = s[3:]
    if len(body) != 16 or any(c not in ALPHABET for c in body):
        return None
    return "-".join(["AZV"] + [body[i:i + 4] for i in range(0, 16, 4)])


def need_tariff(x: str) -> str:
    if x in TARIFFS:
        return x
    if x in FEATURES:
        return FEATURES[x]
    raise Refuse(2, f"unknown feature or tariff: {x}")


def b64(text: object) -> bytes:
    if not isinstance(text, str):
        raise Refuse(3, "receipt malformed")
    try:
        return base64.b64decode(text.encode(), validate=True)
    except (binascii.Error, ValueError):
        raise Refuse(3, "receipt malformed") from None


def parse_doc(raw: bytes) -> tuple[bytes, bytes, dict]:
    """(payload bytes, signature, payload dict) of a receipt file, or Refuse(3)."""
    if len(raw) > MAX_RECEIPT:
        raise Refuse(3, "receipt malformed (too large)")
    try:
        doc = json.loads(raw.decode("ascii"))
    except (UnicodeDecodeError, ValueError):
        raise Refuse(3, "receipt malformed") from None
    if not isinstance(doc, dict) or doc.get("v") != 1 or doc.get("alg") != "ed25519":
        raise Refuse(3, "receipt malformed (format)")
    payload, sig = b64(doc.get("payload")), b64(doc.get("sig"))
    if len(sig) != 64:
        raise Refuse(3, "receipt malformed (signature length)")
    try:
        body = json.loads(payload.decode("ascii"))
    except (UnicodeDecodeError, ValueError):
        raise Refuse(3, "receipt malformed (payload)") from None
    if not isinstance(body, dict) or sorted(body) != FIELDS or body.get("version") != 1 \
            or body.get("tariff") not in TARIFFS or not HEX64.fullmatch(str(body.get("key_sha256"))) \
            or not HEX64.fullmatch(str(body.get("server_id"))) or not isinstance(body.get("issued_at"), str):
        raise Refuse(3, "receipt malformed (fields)")
    return payload, sig, body


def signature_ok(pubkey: Path, payload: bytes, sig: bytes) -> bool:
    with tempfile.TemporaryDirectory(prefix="azv-receipt-") as td:
        p, s = Path(td) / "payload", Path(td) / "sig"
        p.write_bytes(payload)
        s.write_bytes(sig)
        try:
            res = subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", str(pubkey),
                                  "-rawin", "-in", str(p), "-sigfile", str(s)],
                                 capture_output=True, timeout=20, check=False)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return res.returncode == 0 and b"Signature Verified Successfully" in res.stdout


def verify(a: argparse.Namespace) -> str:
    try:
        raw = Path(a.receipt).read_bytes()
    except OSError:
        raise Refuse(3, f"no readable receipt at {a.receipt}") from None
    payload, sig, body = parse_doc(raw)
    if not signature_ok(Path(a.pubkey), payload, sig):
        raise Refuse(3, "receipt signature invalid (or the public key of this installer is unusable)")
    if a.key_sha and body["key_sha256"] != a.key_sha:
        raise Refuse(4, "receipt was issued for another key")
    if a.server_id and body["server_id"] != a.server_id:
        raise Refuse(5, "receipt was issued for another server")
    if a.tariff_file:
        try:
            plain = Path(a.tariff_file).read_text(encoding="ascii").strip()
        except (OSError, UnicodeDecodeError):
            plain = ""
        if plain != body["tariff"]:
            raise Refuse(7, "tariff file differs from the signed receipt (edited locally)")
    if a.need:
        need = need_tariff(a.need)
        if TARIFFS.index(body["tariff"]) < TARIFFS.index(need):
            raise Refuse(6, f"tariff {body['tariff']} is below {need} needed for {a.need}")
    return (f"tariff={body['tariff']} issued_at={body['issued_at']} "
            f"receipt_sha={hashlib.sha256(raw).hexdigest()[:16]}")


# --------------------------------------------------------------------------- licence generation (M1)
#
# The licence dir holds one generation: receipt.json + tariff + key.sha256 (the key this installation was
# activated with, M4). A store writes the three as .<name>.new, reads each back (size + sha256 must be what was
# meant: a short or failed write never reaches the commit, Codex r2 M-R2-1), then writes the journal .pending
# ("<sha256> <size> <name>" for all three) by rename = the commit point, then renames the three into place and
# drops the journal. A run cut before the commit point leaves the old generation (recover drops the .new files);
# one cut after it is finished by recover (every reader calls it first), which first checks every member of
# the generation against the journal and refuses (rc 3) rather than install a damaged one. So no reader sees a
# new receipt with an old tariff, nor a truncated file.

def _fsync_dir(d: Path) -> None:
    fd = os.open(str(d), os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _write_file(path: Path, data: bytes, mode: int = 0o644) -> None:
    """A new file, never through a link; every byte written (os.write may write less than asked), fsynced,
    then read back: size and sha256 must be those of data, else OSError and the file is removed."""
    try:
        path.unlink()
    except FileNotFoundError:
        pass
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
    try:
        view, done = memoryview(data), 0
        while done < len(data):
            n = os.write(fd, view[done:])
            if n <= 0:
                raise OSError(f"write of {path} made no progress")
            done += n
        os.fchmod(fd, mode)
        os.fsync(fd)
    finally:
        os.close(fd)
    if _digest(path) != (hashlib.sha256(data).hexdigest(), len(data)):
        path.unlink()
        raise OSError(f"{path} does not read back as written")


def _digest(path: Path) -> tuple[str, int] | None:
    """(sha256, size) of a plain file, None when it cannot be read (or is a link)."""
    try:
        if path.is_symlink():
            return None
        raw = path.read_bytes()
    except OSError:
        return None
    return hashlib.sha256(raw).hexdigest(), len(raw)


def _journal(entries: dict[str, tuple[str, int]]) -> bytes:
    return "".join(f"{sha} {size} {name}\n" for name, (sha, size) in entries.items()).encode()


def _read_journal(pend: Path) -> dict[str, tuple[str, int]] | None:
    """{name: (sha256, size)} for all three members, or None when the journal is not a complete one. A one-line
    journal of the earlier format (sha256 of the receipt only) cannot vouch for the other two: None."""
    try:
        lines = pend.read_text(encoding="ascii").splitlines()
    except (OSError, UnicodeDecodeError):
        return None
    out: dict[str, tuple[str, int]] = {}
    for line in lines:
        parts = line.split()
        if len(parts) != 3 or not HEX64.fullmatch(parts[0]) or not parts[1].isdigit() \
                or parts[2] not in LICENSE_FILES or parts[2] in out:
            return None
        out[parts[2]] = (parts[0], int(parts[1]))
    return out if set(out) == set(LICENSE_FILES) else None


def _finish(d: Path) -> None:
    for name in LICENSE_FILES:
        new = d / f".{name}.new"
        if new.exists():
            os.replace(new, d / name)
    _fsync_dir(d)
    (d / PENDING).unlink()
    _fsync_dir(d)


def recover(d: Path) -> str:
    """'clean' | 'finished' (a committed store completed) | 'dropped' (an uncommitted one removed)."""
    pend = d / PENDING
    if pend.is_symlink() or any((d / f".{n}.new").is_symlink() for n in LICENSE_FILES):
        raise Refuse(3, f"licence dir {d} holds a link where a journal file belongs")
    if pend.exists():
        want = _read_journal(pend)
        if want is None:
            raise Refuse(3, f"licence journal {pend} is incomplete or unreadable: {MANUAL}")
        # every member of the committed generation, renamed already or not, must be exactly what was written
        for name in LICENSE_FILES:
            new = d / f".{name}.new"
            if _digest(new if new.exists() else d / name) != want[name]:
                raise Refuse(3, f"licence journal {pend} does not match {name}: {MANUAL}")
        _finish(d)
        return "finished"
    dropped = False
    for name in LICENSE_FILES:
        new = d / f".{name}.new"
        if new.exists():
            new.unlink()
            dropped = True
    return "dropped" if dropped else "clean"


def quarantine(d: Path) -> str:
    """The curator's manual way out of a licence dir that no check accepts (Codex r3 M-R3-3): a committed journal
    that does not verify, or a mixed generation left by removing only the journal. Every licence file of D, the
    journal and the .new files move (as they are, links as links) into a new 0700 dir next to D, whose path is
    returned; nothing is deleted. D is then empty of licence files, so the online activation (--solo) stores a
    fresh generation. Never called automatically. A complete journal that matches its members is refused (rc 2):
    recover finishes that generation, there is nothing to repair."""
    d = Path(os.path.abspath(d))          # "--dir ." too lands NEXT to the licence dir (abspath follows no link)
    if d.is_symlink() or not d.is_dir():
        raise Refuse(3, f"licence dir {d} is not a plain directory")
    # the state lock install.sh and the mode switch take (dirname of the licence dir + /state.lock): never move a
    # generation while an activation, an update or a switch may be writing or reading it
    lock_fd = os.open(str(d.parent / "state.lock"), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o644)
    try:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Refuse(2, "an activation, update or mode switch is running: nothing moved, try again later")
        return _quarantine_locked(d)
    finally:
        os.close(lock_fd)


def _quarantine_locked(d: Path) -> str:
    pend = d / PENDING
    if pend.exists() and not pend.is_symlink():
        want = _read_journal(pend)
        if want is not None and not any((d / f".{n}.new").is_symlink() for n in LICENSE_FILES) and all(
                _digest(d / f".{n}.new" if (d / f".{n}.new").exists() else d / n) == want[n]
                for n in LICENSE_FILES):
            raise Refuse(2, f"licence journal {pend} is complete and matches: the next check finishes it, "
                            "nothing moved")
    names = [PENDING, ".pending.tmp", *LICENSE_FILES, *(f".{n}.new" for n in LICENSE_FILES)]
    present = [n for n in names if os.path.lexists(d / n)]
    if not present:
        return f"nothing to quarantine in {d}"
    stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
    q = Path(tempfile.mkdtemp(prefix=f"{d.name}.quarantine-{stamp}-", dir=str(d.parent)))
    os.chmod(q, 0o700)
    for n in present:
        os.replace(d / n, q / n)          # a rename: never follows a link, never copies
    _fsync_dir(q)
    _fsync_dir(d)
    return str(q)


def store(d: Path, receipt: Path, key_sha: str) -> str:
    raw = receipt.read_bytes()
    _, _, body = parse_doc(raw)
    if not HEX64.fullmatch(key_sha or "") or body["key_sha256"] != key_sha:
        raise Refuse(4, "receipt was issued for another key")
    d.mkdir(mode=0o755, parents=True, exist_ok=True)
    if d.is_symlink() or not d.is_dir():
        raise Refuse(3, f"licence dir {d} is not a plain directory")
    recover(d)
    members = {"receipt.json": raw, "tariff": (body["tariff"] + "\n").encode(),
               "key.sha256": (key_sha + "\n").encode()}
    for name, data in members.items():
        _write_file(d / f".{name}.new", data)            # read back inside: a short write raises here
    _fsync_dir(d)
    # the set as a whole, once more, right before the commit
    want = {name: (hashlib.sha256(data).hexdigest(), len(data)) for name, data in members.items()}
    for name in LICENSE_FILES:
        if _digest(d / f".{name}.new") != want[name]:
            raise OSError(f"{d / f'.{name}.new'} changed before the commit")
    _write_file(d / ".pending.tmp", _journal(want), 0o600)
    os.replace(d / ".pending.tmp", d / PENDING)          # the commit point
    _fsync_dir(d)
    _finish(d)
    return body["tariff"]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="tariff receipt check")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("keysha").add_argument("key")
    sub.add_parser("need").add_argument("what")
    p = sub.add_parser("from-header")
    p.add_argument("value_file")
    p.add_argument("out")
    p = sub.add_parser("verify")
    p.add_argument("--receipt", required=True)
    p.add_argument("--pubkey", required=True)
    p.add_argument("--key-sha", default="")
    p.add_argument("--server-id", default="")
    p.add_argument("--need", default="")
    p.add_argument("--tariff-file", default="")
    p = sub.add_parser("store")
    p.add_argument("--dir", required=True)
    p.add_argument("--receipt", required=True)
    p.add_argument("--key-sha", required=True)
    sub.add_parser("recover").add_argument("--dir", required=True)
    sub.add_parser("quarantine").add_argument("--dir", required=True)
    a = ap.parse_args(argv)
    try:
        if a.cmd == "keysha":
            k = canonical_key(a.key)
            if k is None:
                raise Refuse(2, "key format invalid")
            print(hashlib.sha256(k.encode()).hexdigest())
        elif a.cmd == "need":
            print(need_tariff(a.what))
        elif a.cmd == "from-header":
            value = Path(a.value_file).read_text(encoding="ascii", errors="replace").strip()
            raw = b64(value)
            parse_doc(raw)      # shape only; the signature is checked by verify
            Path(a.out).write_bytes(raw)
        elif a.cmd == "store":
            print(store(Path(a.dir), Path(a.receipt), a.key_sha))
        elif a.cmd == "recover":
            print(recover(Path(a.dir)))
        elif a.cmd == "quarantine":
            print(quarantine(Path(a.dir)))
        else:
            print(verify(a))
    except OSError as e:
        print(f"azv-receipt: {e.strerror or e}: {e.filename or ''}", file=sys.stderr)
        return 3
    except Refuse as e:
        print(f"azv-receipt: {e}", file=sys.stderr)
        return e.rc
    return 0


if __name__ == "__main__":
    sys.exit(main())
