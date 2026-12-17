#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # globals read by sourced fns, test overrides
# #2068 stage 3: the tariff receipt on the installer's side. A fake activation server on 127.0.0.1 signs receipts
# with the server copy's own code (server-copy/agent-activate.py: receipt_payload + sign_receipt) and a throwaway
# Ed25519 pair made here; per key it answers a valid receipt, a forged one, one for another key / server, or none.
# Every refusal must leave nothing installed or changed: no stage, no payload, no licence files, no backup.
# INSTALL_SH=<file> runs the same checks against another install.sh (e.g. the r29 base, to show them failing there).
# Run: bash tests/test_azv_license.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL_SH="${INSTALL_SH:-${REPO}/install.sh}"
TDIR="$(mktemp -d)"
SERVER_PID=""
cleanup() {
    if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; fi
    rm -rf "${TDIR:?}"
}
trap cleanup EXIT
export PYTHONDONTWRITEBYTECODE=1

PASS=0
FAIL=0
check() {
    local name=$1; shift
    if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$name"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name" >&2; fi
}

# keys (valid Crockford bodies); the fake server decides by key what it answers
K_SOLO="AZV-S010-0000-0000-0001"
K_TEAM="AZV-TEAM-0000-0000-0002"
K_FORGED="AZV-F0RG-0000-0000-0003"
K_OTHERKEY="AZV-0THK-0000-0000-0004"
K_OTHERSRV="AZV-0THS-0000-0000-0005"
K_NORCPT="AZV-N0RC-0000-0000-0006"
K_GARBAGE="AZV-GARB-0000-0000-0007"

openssl genpkey -algorithm ed25519 -out "${TDIR}/server.key" 2>/dev/null
openssl genpkey -algorithm ed25519 -out "${TDIR}/attacker.key" 2>/dev/null
mkdir -p "${TDIR}/inst/lib" "${TDIR}/placeholder/lib"
openssl pkey -in "${TDIR}/server.key" -pubout -out "${TDIR}/inst/lib/azv-receipt.pub" 2>/dev/null
cp "${REPO}/lib/azv-receipt.py" "${TDIR}/inst/lib/"
cp "${REPO}/lib/azv-receipt.py" "${REPO}/lib/azv-receipt.pub" "${TDIR}/placeholder/lib/"

cat > "${TDIR}/server.py" <<'PY'
import importlib.util, io, json, sys, tarfile
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[2])
A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A
spec.loader.exec_module(A)
LOG, SRV, ATT = sys.argv[1], Path(sys.argv[3]), Path(sys.argv[4])
TARIFF = {"AZV-TEAM-0000-0000-0002": "TEAM"}

def tgz():
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        raw = "# Душа\n".encode()
        info = tarfile.TarInfo("soul/CLAUDE.md"); info.size = len(raw)
        tar.addfile(info, io.BytesIO(raw))
    return buf.getvalue()

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        with open(LOG, "ab") as f:
            f.write(body + b"\n")
        req = json.loads(body)
        key, mh = A.normalize_key(req.get("key", "")), req.get("machine_hash", "")
        tariff = TARIFF.get(key, "SOLO")
        rc = ""
        if key == "AZV-F0RG-0000-0000-0003":
            rc = A.sign_receipt(A.receipt_payload(key, mh, "AGENCY"), ATT)          # not the server's key
        elif key == "AZV-0THK-0000-0000-0004":
            rc = A.sign_receipt(A.receipt_payload("AZV-0000-0000-0000-0000", mh, tariff), SRV)
        elif key == "AZV-0THS-0000-0000-0005":
            rc = A.sign_receipt(A.receipt_payload(key, "f" * 64, tariff), SRV)
        elif key == "AZV-GARB-0000-0000-0007":
            rc = "bm90LWpzb24="
        elif key != "AZV-N0RC-0000-0000-0006":
            rc = A.sign_receipt(A.receipt_payload(key, mh, tariff), SRV)
        data = tgz()
        self.send_response(200)
        self.send_header("Content-Type", "application/gzip")
        self.send_header("Content-Length", str(len(data)))
        if rc:
            self.send_header("X-AZV-Receipt", rc)
        self.end_headers()
        self.wfile.write(data)

srv = HTTPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
PY
REQ_LOG="${TDIR}/requests.log"
: > "$REQ_LOG"
exec 3< <(python3 "${TDIR}/server.py" "$REQ_LOG" "${REPO}/server-copy/agent-activate.py" "${TDIR}/server.key" "${TDIR}/attacker.key")
SERVER_PID=$!
read -r PORT <&3

printf 'license-test-machine\n' > "${TDIR}/machine-id"
export NEUROOTDEL_AZV_URL="http://127.0.0.1:${PORT}/agent/activate"
export NEUROOTDEL_AZV_MACHINE_ID_FILE="${TDIR}/machine-id"
export NEUROOTDEL_NONINTERACTIVE=1
export INSTALL_SH_SOURCED_FOR_TESTING=1
export NEUROOTDEL_INSTALLER_ROOT="${TDIR}/inst"
requests() { wc -l < "$REQ_LOG"; }

# run_step <dir> <key> <args for parse_args> -- azv_activate + azv_install_payload as --solo does, sandboxed.
run_step() {
    local out=$1 key=$2; shift 2
    local rc=0
    (
        export NEUROOTDEL_AZV_KEY="$key"
        export NEUROOTDEL_AZV_STAGE_DIR="${TDIR}/${out}/stage"
        export NEUROOTDEL_AZV_AGENT_DIR="${TDIR}/${out}/agent/azv"
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/${out}/license"
        mkdir -p "${TDIR}/${out}"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        fix_owner() { :; }
        as_agent() { "$@"; }
        # what guard.conf of this server records (an intensive server keeps Coder/Auditor on --solo/--update)
        if [[ -n "${RUN_STEP_STAGE_RECORDED:-}" ]]; then _stage_recorded() { printf '%s\n' "$RUN_STEP_STAGE_RECORDED"; }; fi
        parse_args --solo "$@"
        azv_activate
        azv_install_payload
    ) > "${TDIR}/${out}.out" 2> "${TDIR}/${out}.err" || rc=$?
    echo "$rc"
}
nothing_done() {   # <dir>: no stage, no payload, no licence files
    [[ ! -e "${TDIR}/$1/stage" && ! -e "${TDIR}/$1/agent/azv" && ! -e "${TDIR}/$1/license/receipt.json" ]]
}
# lic_check <dir> <feature> [--allow-missing] -- AZV_LICENSE_CHECK on the licence dir of <dir>
lic_check() {
    local d=$1; shift
    (
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/${d}/license"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        set +e
        AZV_LICENSE_CHECK "$@"
    ) > "${TDIR}/lc.out" 2> "${TDIR}/lc.err"
    echo $?
}

# --- 1. valid SOLO receipt: installed, receipt + tariff stored -------------------------------------------------
rc=$(run_step solo "$K_SOLO")
check "valid SOLO receipt: rc 0" test "$rc" = 0
check "valid SOLO receipt: payload installed" test -f "${TDIR}/solo/agent/azv/soul/CLAUDE.md"
check "valid SOLO receipt: receipt stored" test -s "${TDIR}/solo/license/receipt.json"
check "valid SOLO receipt: tariff file says SOLO" test "$(cat "${TDIR}/solo/license/tariff" 2>/dev/null)" = SOLO
check "valid SOLO receipt: says accepted with tariff" grep -q 'Квитанция тарифа принята: tariff=SOLO' "${TDIR}/solo.out"

# --- 2. refusals at activation: nothing installed ---------------------------------------------------------------
rc=$(run_step forged "$K_FORGED")
check "refuse: receipt signed by another key (rc != 0)" test "$rc" != 0
check "refuse: forged receipt: nothing installed" nothing_done forged
check "refuse: forged receipt: says signature" grep -q 'подпись квитанции не сходится' "${TDIR}/forged.err"
rc=$(run_step otherkey "$K_OTHERKEY")
check "refuse: receipt for another key (rc != 0)" test "$rc" != 0
check "refuse: other key: nothing installed" nothing_done otherkey
check "refuse: other key: says so" grep -q 'другой ключ' "${TDIR}/otherkey.err"
rc=$(run_step othersrv "$K_OTHERSRV")
check "refuse: receipt for another server (rc != 0)" test "$rc" != 0
check "refuse: other server: nothing installed" nothing_done othersrv
check "refuse: other server: says so" grep -q 'другой сервер' "${TDIR}/othersrv.err"
rc=$(run_step norcpt "$K_NORCPT")
check "refuse: no receipt from the server (rc != 0)" test "$rc" != 0
check "refuse: no receipt: nothing installed" nothing_done norcpt
rc=$(run_step garbage "$K_GARBAGE")
check "refuse: garbage receipt header (rc != 0)" test "$rc" != 0
check "refuse: garbage receipt: nothing installed" nothing_done garbage
rc=$(run_step above "$K_SOLO" --tariff TEAM)
check "refuse: --tariff TEAM on a SOLO receipt (rc != 0)" test "$rc" != 0
check "refuse: tariff above receipt: nothing installed" nothing_done above
check "refuse: tariff above receipt: names the upgrade path" grep -q 'новая покупка и новая активация' "${TDIR}/above.err"
rc=$(run_step stage2 "$K_SOLO" --stage intensive)
check "refuse: --stage intensive (TEAM feature) on a SOLO receipt (rc != 0)" test "$rc" != 0
check "refuse: stage intensive on SOLO: nothing installed" nothing_done stage2
rc=$(NEUROOTDEL_INSTALLER_ROOT="${TDIR}/placeholder" run_step placeholder "$K_SOLO")
check "refuse: shipped placeholder public key fails closed (rc != 0)" test "$rc" != 0
check "refuse: placeholder key: nothing installed" nothing_done placeholder

# --- 3. TEAM key with --tariff TEAM: ok ---------------------------------------------------------------------------
rc=$(run_step team "$K_TEAM" --tariff TEAM)
check "valid TEAM receipt with --tariff TEAM: rc 0" test "$rc" = 0
check "valid TEAM receipt: tariff file TEAM" test "$(cat "${TDIR}/team/license/tariff" 2>/dev/null)" = TEAM

# --- 4. locally edited receipt / tariff file: refused before the server is asked ---------------------------------
cp -r "${TDIR}/solo" "${TDIR}/edit1"; rm -rf "${TDIR}/edit1/stage" "${TDIR}/edit1/agent"
python3 - "${TDIR}/edit1/license/receipt.json" <<'PY'
import base64, json, sys
p = sys.argv[1]; d = json.load(open(p))
body = json.loads(base64.b64decode(d["payload"])); body["tariff"] = "AGENCY"
d["payload"] = base64.b64encode(json.dumps(body, sort_keys=True, separators=(",", ":")).encode()).decode()
open(p, "w").write(json.dumps(d))
PY
printf 'AGENCY\n' > "${TDIR}/edit1/license/tariff"
before=$(requests)
rc=$(run_step edit1 "$K_SOLO")
check "refuse: locally edited receipt (SOLO -> AGENCY) (rc != 0)" test "$rc" != 0
check "refuse: edited receipt: server not asked" test "$(requests)" = "$before"
check "refuse: edited receipt: nothing installed" bash -c "[[ ! -e '${TDIR}/edit1/stage' && ! -e '${TDIR}/edit1/agent' ]]"
check "lic: edited receipt refused by AZV_LICENSE_CHECK (rc 3)" test "$(lic_check edit1 SOLO)" = 3

cp -r "${TDIR}/solo" "${TDIR}/edit2"; rm -rf "${TDIR}/edit2/stage" "${TDIR}/edit2/agent"
printf 'AGENCY\n' > "${TDIR}/edit2/license/tariff"
before=$(requests)
rc=$(run_step edit2 "$K_SOLO")
check "refuse: locally edited tariff file (SOLO -> AGENCY) (rc != 0)" test "$rc" != 0
check "refuse: edited tariff file: server not asked" test "$(requests)" = "$before"
check "lic: edited tariff file refused (rc 7)" test "$(lic_check edit2 SOLO)" = 7
rm -f "${TDIR}/edit2/license/tariff"
check "lic: deleted tariff file refused (rc 7)" test "$(lic_check edit2 SOLO)" = 7

# a valid receipt of another server copied here
mkdir -p "${TDIR}/copied/license"
(
    # shellcheck disable=SC1090
    source "$INSTALL_SH" >/dev/null 2>&1
    python3 - "${REPO}/server-copy/agent-activate.py" "${TDIR}/server.key" "${TDIR}/copied/license/receipt.json" <<'PY'
import base64, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
Path(sys.argv[3]).write_bytes(base64.b64decode(A.sign_receipt(A.receipt_payload("AZV-0000-0000-0000-0009", "e" * 64, "AGENCY"), Path(sys.argv[2]))))
Path(sys.argv[3]).with_name("key.sha256").write_text(A.key_hash("AZV-0000-0000-0000-0009") + "\n")
PY
)
printf 'AGENCY\n' > "${TDIR}/copied/license/tariff"
check "lic: valid receipt of another server refused (rc 5)" test "$(lic_check copied agency)" = 5

# --- 5. feature gates on the stored receipt -----------------------------------------------------------------------
check "lic: SOLO receipt covers gpt-only" test "$(lic_check solo gpt-only)" = 0
check "lic: SOLO receipt does not cover mode-switch (rc 6)" test "$(lic_check solo mode-switch)" = 6
check "lic: TEAM receipt covers mode-switch" test "$(lic_check team mode-switch)" = 0
check "lic: TEAM receipt does not cover agency (rc 6)" test "$(lic_check team agency)" = 6
check "lic: no receipt refused" test "$(lic_check nothing-here SOLO)" != 0
check "lic: no receipt allowed only with --allow-missing" test "$(lic_check nothing-here SOLO --allow-missing)" = 0

# --- 6. upgrade only through a new activation: SOLO server + TEAM key -> TEAM receipt ------------------------------
cp -r "${TDIR}/solo" "${TDIR}/upgrade"
rc=$(run_step upgrade "$K_TEAM" --tariff TEAM)
check "upgrade: new activation with the upgrade key: rc 0" test "$rc" = 0
check "upgrade: tariff file now TEAM" test "$(cat "${TDIR}/upgrade/license/tariff" 2>/dev/null)" = TEAM
check "upgrade: the stored receipt now covers mode-switch" test "$(lic_check upgrade mode-switch)" = 0
check "upgrade: key.sha256 now names the upgrade key" \
    test "$(cat "${TDIR}/upgrade/license/key.sha256" 2>/dev/null)" = "$(python3 "${REPO}/lib/azv-receipt.py" keysha "$K_TEAM")"

# --- 7. Codex r1 regressions ----------------------------------------------------------------------------------------
# H5: the tariff follows what the server ends up with, not the launch arguments
rc=$(RUN_STEP_STAGE_RECORDED=intensive run_step h5rec "$K_SOLO")
check "H5 intensive stage recorded on this server, --solo with a SOLO key: refused" test "$rc" != 0
check "H5 recorded intensive: nothing installed" nothing_done h5rec
check "H5 recorded intensive: says the tariff is below" grep -q 'тариф в квитанции ниже нужного' "${TDIR}/h5rec.err"
rc=$(NEUROOTDEL_CODER_BOT_TOKEN=123:abc run_step h5tok "$K_SOLO")
check "H5 Coder token given with a SOLO key (no --stage): refused" test "$rc" != 0
check "H5 Coder token: nothing installed" nothing_done h5tok
# the gate every install path passes after collect_inputs: a run without --solo on a «Агент за вечер» server
gate() {   # <dir> <STAGE> [coder token] -> rc of azv_tariff_gate
    (
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/$1/license" NEUROOTDEL_AZV_AGENT_DIR="${TDIR}/$1/agent/azv"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        set +e
        STAGE=$2; CODER_BOT_TOKEN=${3:-}; AUDITOR_BOT_TOKEN=""
        azv_tariff_gate
    ) > "${TDIR}/gate.out" 2> "${TDIR}/gate.err"
    echo $?
}
check "H5 gate: --stage intensive without --solo on a SOLO server: refused" test "$(gate solo intensive)" != 0
check "H5 gate: says the tariff is below" grep -q 'тариф в квитанции ниже нужного' "${TDIR}/gate.err"
check "H5 gate: Coder token without --stage on a SOLO server: refused" test "$(gate solo workshop 123:abc)" != 0
check "H5 gate: workshop without Coder/Auditor on a SOLO server: allowed" test "$(gate solo workshop)" = 0
check "H5 gate: intensive on a TEAM server: allowed" test "$(gate team intensive)" = 0
check "H5 gate: a plain course install (no key, no payload) is not tariffed" test "$(gate nothing-here intensive)" = 0
# acceptance 66: an AGENCY request (--tariff AGENCY) on a SOLO or TEAM receipt is refused on every path, and a tariff file
# swapped to AGENCY next to a signed TEAM receipt does not pass
gate_t() {   # <dir> <tariff arg> -> rc of azv_tariff_gate for a workshop run asking --tariff <tariff>
    (
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/$1/license" NEUROOTDEL_AZV_AGENT_DIR="${TDIR}/$1/agent/azv"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        set +e
        parse_args --tariff "$2"
        STAGE=workshop; CODER_BOT_TOKEN=""; AUDITOR_BOT_TOKEN=""
        azv_tariff_gate
    ) > "${TDIR}/gate.out" 2> "${TDIR}/gate.err"
    echo $?
}
check "66 gate: --tariff AGENCY on a SOLO receipt: refused" test "$(gate_t solo AGENCY)" != 0
check "66 ... says the tariff is below"                      grep -q 'тариф в квитанции ниже нужного' "${TDIR}/gate.err"
check "66 gate: --tariff AGENCY on a TEAM receipt: refused" test "$(gate_t team AGENCY)" != 0
check "66 ... says the tariff is below"                      grep -q 'тариф в квитанции ниже нужного' "${TDIR}/gate.err"
check "66 gate: --tariff TEAM on a TEAM receipt: allowed (control)" test "$(gate_t team TEAM)" = 0
cp -r "${TDIR}/team" "${TDIR}/swap66"; printf 'AGENCY\n' > "${TDIR}/swap66/license/tariff"
check "66 gate: TEAM receipt with the tariff file swapped to AGENCY, --tariff AGENCY: refused" test "$(gate_t swap66 AGENCY)" != 0
check "66 ... named as a locally edited licence, not as a tariff shortfall" grep -q 'правили руками' "${TDIR}/gate.err"
check "66 gate: the same swapped file refuses even a plain SOLO run"         test "$(gate_t swap66 SOLO)" != 0
check "66 lic: swapped tariff file refused (rc 7)"                           test "$(lic_check swap66 SOLO)" = 7
cp -r "${TDIR}/team" "${TDIR}/swap66b"; cp "${TDIR}/solo/license/tariff" "${TDIR}/swap66b/license/tariff"
check "66 lic: TEAM receipt with the SOLO server's tariff file: refused (rc 7)" test "$(lic_check swap66b SOLO)" = 7
before=$(requests)
rc=$(run_step agency66s "$K_SOLO" --tariff AGENCY)
check "66 activation: SOLO key with --tariff AGENCY: refused, nothing installed" bash -c "[[ $rc != 0 ]] && $(declare -f nothing_done); TDIR='${TDIR}' nothing_done agency66s"
check "66 ... says the tariff is below"                      grep -q 'тариф в квитанции ниже нужного' "${TDIR}/agency66s.err"
rc=$(run_step agency66t "$K_TEAM" --tariff AGENCY)
check "66 activation: TEAM key with --tariff AGENCY: refused, nothing installed" bash -c "[[ $rc != 0 ]] && $(declare -f nothing_done); TDIR='${TDIR}' nothing_done agency66t"

# the gate's check may finish a cut licence write: it takes the state lock first (review)
( exec 9>"${TDIR}/solo/state.lock"; flock 9; : > "${TDIR}/gate.locked"; sleep 5 ) &
LP=$!
for _ in $(seq 50); do [[ -e "${TDIR}/gate.locked" ]] && break; sleep 0.1; done
rc=$(gate solo workshop)
kill "$LP" 2>/dev/null || true; wait "$LP" 2>/dev/null || true
check "M2 gate while an activation/mode switch holds the lock: refused, says so" \
    bash -c "[[ $rc != 0 ]] && grep -q 'Сейчас идёт другое изменение' '${TDIR}/gate.err'"

# M4: the stored receipt must be the one of THIS installation's key
cp -r "${TDIR}/team" "${TDIR}/m4"
python3 "${REPO}/lib/azv-receipt.py" keysha "$K_SOLO" > "${TDIR}/m4/license/key.sha256"
check "M4 an old TEAM receipt of another key, this installation's key is SOLO: refused (rc 4)" test "$(lic_check m4 mode-switch)" = 4
rm -f "${TDIR}/m4/license/key.sha256"
check "M4 a receipt without key.sha256 is refused (rc 3)" test "$(lic_check m4 SOLO)" = 3

# M2: the state lock is shared with the mode switch and --update: an activation waits for nothing, it refuses
mkdir -p "${TDIR}/m2"
( exec 9>"${TDIR}/m2/state.lock"; flock 9; : > "${TDIR}/m2.locked"; sleep 5 ) &
LP=$!
for _ in $(seq 50); do [[ -e "${TDIR}/m2.locked" ]] && break; sleep 0.1; done
before=$(requests)
rc=$(run_step m2 "$K_SOLO")
kill "$LP" 2>/dev/null || true; wait "$LP" 2>/dev/null || true
check "M2 state lock held (mode switch / update running): activation refused" test "$rc" != 0
check "M2 lock held: the server was not asked" test "$(requests)" = "$before"
check "M2 lock held: says another change is running" grep -q 'Сейчас идёт другое изменение' "${TDIR}/m2.err"
check "M2 lock held: nothing installed" nothing_done m2

# M1: receipt + tariff + key are one generation. (a) the installer's store with its second rename cut:
mkreceipt() {   # <key> <tariff> <out> -- a valid receipt for this machine signed by the server key
    python3 - "${REPO}/server-copy/agent-activate.py" "${TDIR}/server.key" "${TDIR}/machine-id" "$1" "$2" "$3" <<'PY'
import base64, hashlib, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
mid = "".join(Path(sys.argv[3]).read_text().split())
mh = hashlib.sha256((mid + "agent-za-vecher-v1").encode()).hexdigest()
Path(sys.argv[6]).write_bytes(base64.b64decode(A.sign_receipt(A.receipt_payload(sys.argv[4], mh, sys.argv[5]), Path(sys.argv[2]))))
PY
}
mkreceipt "$K_TEAM" TEAM "${TDIR}/team-receipt.json"
cp -r "${TDIR}/solo" "${TDIR}/m1a"
mkdir -p "${TDIR}/shim"
cat > "${TDIR}/shim/mv" <<EOF
#!/usr/bin/env bash
n=\$(( \$(cat "${TDIR}/shim/count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "${TDIR}/shim/count"
[[ "\$n" == 2 ]] && { echo "mv: cut" >&2; kill -9 \$PPID; exit 1; }
exec /bin/mv "\$@"
EOF
chmod +x "${TDIR}/shim/mv"
(
    export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/m1a/license" PATH="${TDIR}/shim:${PATH}"
    # shellcheck disable=SC1090
    source "$INSTALL_SH"
    azv_license_store "${TDIR}/team-receipt.json" "$(python3 "${REPO}/lib/azv-receipt.py" keysha "$K_TEAM")"
) >/dev/null 2>&1 || true
check "M1a store cut at its second rename: the next check is not stuck (rc 0 for TEAM)" test "$(lic_check m1a TEAM)" = 0
# (b) the journalled store killed after the commit point, between the renames (azv-receipt.py, os.replace cut)
cp -r "${TDIR}/solo" "${TDIR}/m1b"
python3 - "${REPO}/lib/azv-receipt.py" "${TDIR}/m1b/license" "${TDIR}/team-receipt.json" \
    "$(python3 "${REPO}/lib/azv-receipt.py" keysha "$K_TEAM")" <<'PY' >/dev/null 2>&1 || true
import importlib.util, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("azv_receipt", sys.argv[1]); R = importlib.util.module_from_spec(spec)
spec.loader.exec_module(R)
real, n = os.replace, [0]
def cut(a, b):
    n[0] += 1
    if n[0] == 3:            # .pending is in place, receipt.json renamed, the tariff rename never happens
        raise SystemExit("cut")
    real(a, b)
R.os.replace = cut
R.store(Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
PY
check "M1b journal: after the cut the old tariff file is still there (the cut really happened)" \
    test "$(cat "${TDIR}/m1b/license/tariff")" = SOLO
check "M1b journal: the next check finishes the write and passes for TEAM" test "$(lic_check m1b TEAM)" = 0
check "M1b journal: tariff file and key.sha256 are the new generation" \
    bash -c "[[ \$(cat '${TDIR}/m1b/license/tariff') == TEAM && ! -e '${TDIR}/m1b/license/.pending' ]]"
# (c) killed before the commit point: the old generation stays, the half new one is dropped
cp -r "${TDIR}/solo" "${TDIR}/m1c"
: > "${TDIR}/m1c/license/.receipt.json.new"; printf 'AGENCY\n' > "${TDIR}/m1c/license/.tariff.new"
check "M1c uncommitted leftovers: the old SOLO generation still checks" test "$(lic_check m1c SOLO)" = 0
check "M1c uncommitted leftovers: dropped" test ! -e "${TDIR}/m1c/license/.tariff.new"

# --- 8. Codex r2 regressions ----------------------------------------------------------------------------------------
# H-R2-1: a licence of the 49407cb format (receipt.json + tariff, no key.sha256) is re-activated with the same key
cp -r "${TDIR}/solo" "${TDIR}/legacy"; rm -rf "${TDIR}/legacy/stage" "${TDIR}/legacy/agent"
rm -f "${TDIR}/legacy/license/key.sha256"
check "H-R2-1 legacy licence: offline checks still refuse it before the re-activation (rc 3)" test "$(lic_check legacy SOLO)" = 3
before=$(requests)
rc=$(run_step legacy "$K_SOLO")
check "H-R2-1 legacy licence: --solo with the same key re-activates (rc 0)" test "$rc" = 0
check "H-R2-1 legacy licence: the server was asked (a real online activation)" test "$(requests)" -gt "$before"
check "H-R2-1 legacy licence: key.sha256 now stored, of this key" \
    test "$(cat "${TDIR}/legacy/license/key.sha256" 2>/dev/null)" = "$(python3 "${REPO}/lib/azv-receipt.py" keysha "$K_SOLO")"
check "H-R2-1 legacy licence: the offline check passes afterwards" test "$(lic_check legacy SOLO)" = 0
cp -r "${TDIR}/solo" "${TDIR}/legacy2"; rm -rf "${TDIR}/legacy2/stage" "${TDIR}/legacy2/agent"
rm -f "${TDIR}/legacy2/license/key.sha256"; printf 'TEAM\n' > "${TDIR}/legacy2/license/tariff"
before=$(requests)
rc=$(run_step legacy2 "$K_SOLO")
check "H-R2-1 legacy licence with an edited tariff file: still refused before the server is asked" \
    bash -c "[[ $rc != 0 && \$(wc -l < '$REQ_LOG') == $before ]]"
check "H-R2-1 legacy licence with an edited tariff file: no key.sha256 written" test ! -e "${TDIR}/legacy2/license/key.sha256"

# H-R2-4: a plain install (no --solo) on a server switched to the GPT engine is refused by the gate
gate_mode() {   # <dir> <STAGE> <mode file content> -> rc of azv_tariff_gate with that mode file
    printf '%s\n' "$3" > "${TDIR}/$1.mode"
    (
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/$1/license" NEUROOTDEL_AZV_AGENT_DIR="${TDIR}/$1/agent/azv"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        set +e
        AZV_MODE_FILE="${TDIR}/$1.mode"; STAGE=$2; CODER_BOT_TOKEN=""; AUDITOR_BOT_TOKEN=""
        azv_tariff_gate
    ) > "${TDIR}/gate.out" 2> "${TDIR}/gate.err"
    echo $?
}
check "H-R2-4 TEAM server switched to GPT, plain --stage intensive run: refused by the gate" test "$(gate_mode team intensive gpt)" != 0
check "H-R2-4 GPT mode: says to switch back to Claude first" grep -q 'mode claude' "${TDIR}/gate.err"
check "H-R2-4 TEAM server in Claude mode, plain run: allowed" test "$(gate_mode team intensive claude)" = 0
# ... and main() of a plain run stops before its FIRST install step (no packages, no Claude CLI, no agent files)
main_trace() {   # <dir> <mode> <args...> -- main with every install step stubbed to print its name
    local d=$1 m=$2; shift 2
    printf '%s\n' "$m" > "${TDIR}/$d.mode"
    (
        export NEUROOTDEL_AZV_LICENSE_DIR="${TDIR}/$d/license" NEUROOTDEL_AZV_AGENT_DIR="${TDIR}/$d/agent/azv"
        # shellcheck disable=SC1090
        source "$INSTALL_SH"
        AZV_MODE_FILE="${TDIR}/$d.mode"
        for fn in banner preflight install_apt_deps require_step_packages install_node ensure_agent_user \
                  check_node_for_agent install_claude_cli install_bun collect_inputs resolve_role_settings \
                  install_jarvis install_coder install_richard setup_global_claude install_skills install_superpowers \
                  install_sudoers install_memory_cron install_guard install_group_watch install_auditor setup_agent_hooks \
                  install_team_refs enable_services report_claude_plan final_instructions run_stage_verify \
                  team_prep_begin team_prep_finish; do
            eval "${fn}() { echo STEP ${fn}; }"
        done
        azv_final_need() { echo TEAM; }
        main "$@"
    ) > "${TDIR}/main.out" 2> "${TDIR}/main.err"
    echo $?
}
rc=$(main_trace team gpt --stage intensive)
check "H-R2-4 main(), GPT mode, plain --stage intensive: refused" test "$rc" != 0
check "H-R2-4 main(), GPT mode: no install step ran at all (not even packages)" bash -c "! grep -q STEP '${TDIR}/main.out'"
check "H-R2-4 main(), GPT mode: says to switch back to Claude first" grep -q 'mode claude' "${TDIR}/main.err"
rc=$(main_trace team claude --stage intensive)
check "H-R2-4 main(), Claude mode, plain run: goes through to enable_services" grep -q 'STEP enable_services' "${TDIR}/main.out"

# M-R2-1: a short or failed write never becomes the licence
keysha_team=$(python3 "${REPO}/lib/azv-receipt.py" keysha "$K_TEAM")
store_patched() {   # <dir> <patch: partial|lying|cut2> -- azv-receipt.py store of the TEAM receipt with os.* patched
    python3 - "${REPO}/lib/azv-receipt.py" "${TDIR}/$1/license" "${TDIR}/team-receipt.json" "$keysha_team" "$2" <<'PY' >/dev/null 2>&1 || true
import importlib.util, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("azv_receipt", sys.argv[1]); R = importlib.util.module_from_spec(spec)
spec.loader.exec_module(R)
real_w, real_r, n = os.write, os.replace, [0]
def partial(fd, data):            # the kernel may write less than asked: half of it per call
    data = bytes(data)
    return real_w(fd, data[:max(1, len(data) // 2)])
def lying(fd, data):              # the tariff file gets 2 bytes but the call claims all of them
    data = bytes(data)
    if os.readlink(f"/proc/self/fd/{fd}").endswith(".tariff.new"):
        real_w(fd, data[:2])
        return len(data)
    return real_w(fd, data)
def cut2(a, b):                   # the journal is committed, then the run dies before the first member rename
    n[0] += 1
    if n[0] == 2:
        raise SystemExit("cut")
    real_r(a, b)
def cut3(a, b):                   # committed, receipt.json already replaced, the run dies before the tariff rename
    n[0] += 1
    if n[0] == 3:
        raise SystemExit("cut")
    real_r(a, b)
mode = sys.argv[5]
if mode == "partial": R.os.write = partial
if mode == "lying": R.os.write = lying
if mode == "cut2": R.os.replace = cut2
if mode == "cut3": R.os.replace = cut3
R.store(Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
PY
}
cp -r "${TDIR}/solo" "${TDIR}/m21a"; store_patched m21a partial
check "M-R2-1 short writes (os.write returns less): the whole new generation lands, TEAM checks" test "$(lic_check m21a TEAM)" = 0
cp -r "${TDIR}/solo" "${TDIR}/m21b"; store_patched m21b lying
check "M-R2-1 a write that lost bytes: the old SOLO generation still checks" test "$(lic_check m21b SOLO)" = 0
check "M-R2-1 a write that lost bytes: the tariff file is the old one, no journal left" \
    bash -c "[[ \$(cat '${TDIR}/m21b/license/tariff') == SOLO && ! -e '${TDIR}/m21b/license/.pending' ]]"
cp -r "${TDIR}/solo" "${TDIR}/m21c"; R0=$(sha256sum < "${TDIR}/m21c/license/receipt.json"); store_patched m21c cut2
check "M-R2-1 journal committed, cut before any rename (the cut really happened)" test -e "${TDIR}/m21c/license/.pending"
printf 'TE' > "${TDIR}/m21c/license/.tariff.new"      # a member damaged after the commit
check "M-R2-1 a damaged member of a committed generation: refused (rc 3), not installed" test "$(lic_check m21c TEAM)" = 3
check "M-R2-1 damaged member: the old receipt and tariff file stay as they were" \
    bash -c "[[ \$(cat '${TDIR}/m21c/license/tariff') == SOLO && \$(sha256sum < '${TDIR}/m21c/license/receipt.json') == '$R0' ]]"

# M-R3-3 (Codex r3): the documented manual recovery of a licence journal that does not verify really works.
# The review's state: SOLO installed, a TEAM generation committed, receipt.json already the TEAM one, the tariff
# and key still the old ones, .tariff.new damaged -> recover refuses.
cp -r "${TDIR}/solo" "${TDIR}/m33"; rm -rf "${TDIR}/m33/stage" "${TDIR}/m33/agent"
R0=$(sha256sum < "${TDIR}/m33/license/receipt.json"); store_patched m33 cut3
check "M-R3-3 (the cut happened after receipt.json was replaced: journal left, new receipt beside the SOLO tariff)" \
    bash -c "[[ -e '${TDIR}/m33/license/.pending' && \$(cat '${TDIR}/m33/license/tariff') == SOLO \
              && \$(sha256sum < '${TDIR}/m33/license/receipt.json') != '$R0' ]]"
printf 'TE' > "${TDIR}/m33/license/.tariff.new"
check "M-R3-3 damaged member of the half-installed generation: refused (rc 3)" test "$(lic_check m33 TEAM)" = 3
check "M-R3-3 the refusal names the quarantine command, not 'remove .pending'" \
    bash -c "grep -q 'azv-receipt.py quarantine --dir' '${TDIR}/lc.err' && ! grep -q 'removes .pending' '${TDIR}/lc.err'"
# what the r2 text prescribed (remove only .pending and .*.new) leaves a mixed generation: the activation refuses it
cp -r "${TDIR}/m33" "${TDIR}/m33old"; rm -f "${TDIR}/m33old/license/.pending" "${TDIR}/m33old/license/".*.new
before=$(requests); rc=$(run_step m33old "$K_TEAM")
check "M-R3-3 (why: removing only the journal leaves a licence the --solo activation refuses before asking)" \
    bash -c "[[ $rc != 0 && \$(wc -l < '$REQ_LOG') == $before ]]"
# the documented procedure: quarantine (manual), then the online activation
qrc=0; q=$(python3 "${REPO}/lib/azv-receipt.py" quarantine --dir "${TDIR}/m33/license" 2>"${TDIR}/q.err") || qrc=$?
check "M-R3-3 quarantine: rc 0, a new root-only dir next to the licence dir" \
    bash -c "[[ $qrc == 0 && '$q' == '${TDIR}/m33/license.quarantine-'* && -d '$q' && \$(stat -c %a '$q') == 700 ]]"
check "M-R3-3 quarantine: the whole generation is kept there (nothing deleted)" \
    bash -c "for f in receipt.json tariff key.sha256 .pending .tariff.new .key.sha256.new; do [[ -e '$q'/\$f ]] || exit 1; done"
check "M-R3-3 quarantine: no licence file left in the licence dir" \
    bash -c "[[ -z \$(ls -A '${TDIR}/m33/license') ]]"
rc=$(run_step m33 "$K_TEAM")
check "M-R3-3 after the quarantine the --solo activation goes through (rc 0)" test "$rc" = 0
check "M-R3-3 after the activation the new TEAM licence checks" test "$(lic_check m33 TEAM)" = 0
# a committed journal whose members are intact is finished by recover: quarantine refuses it, moves nothing
cp -r "${TDIR}/solo" "${TDIR}/m33b"; rm -rf "${TDIR}/m33b/stage" "${TDIR}/m33b/agent"; store_patched m33b cut2
qrc=0; python3 "${REPO}/lib/azv-receipt.py" quarantine --dir "${TDIR}/m33b/license" >/dev/null 2>&1 || qrc=$?
check "M-R3-3 quarantine of a generation recover can finish: refused (rc 2), nothing moved" \
    bash -c "[[ $qrc == 2 && -e '${TDIR}/m33b/license/.pending' ]] && ! ls -d '${TDIR}/m33b/license.quarantine-'* >/dev/null 2>&1"
check "M-R3-3 ... and recover then finishes it: the TEAM licence checks" test "$(lic_check m33b TEAM)" = 0
# quarantine takes the installer's state lock: never while an activation / update / mode switch runs
cp -r "${TDIR}/m33old" "${TDIR}/m33lk"; rm -rf "${TDIR}/m33lk/stage" "${TDIR}/m33lk/agent"
( exec 9>"${TDIR}/m33lk/state.lock"; flock 9; : > "${TDIR}/m33lk.locked"; sleep 5 ) &
LKP=$!
for _ in $(seq 50); do [[ -e "${TDIR}/m33lk.locked" ]] && break; sleep 0.1; done
qrc=0; python3 "${REPO}/lib/azv-receipt.py" quarantine --dir "${TDIR}/m33lk/license" >/dev/null 2>&1 || qrc=$?
kill "$LKP" 2>/dev/null || true; wait "$LKP" 2>/dev/null || true
check "M-R3-3 quarantine while the state lock is held: refused (rc 2), nothing moved" \
    bash -c "[[ $qrc == 2 && -e '${TDIR}/m33lk/license/receipt.json' ]] && ! ls -d '${TDIR}/m33lk/license.quarantine-'* >/dev/null 2>&1"
# --dir . from inside the licence dir: the quarantine still lands next to it, not inside
cp -r "${TDIR}/m33old" "${TDIR}/m33dot"
q=$(cd "${TDIR}/m33dot/license" && python3 "${REPO}/lib/azv-receipt.py" quarantine --dir . 2>/dev/null) || q=""
check "M-R3-3 quarantine --dir . lands next to the licence dir, the licence dir is left empty" \
    bash -c "[[ '$q' == '${TDIR}/m33dot/license.quarantine-'* && -e '$q/receipt.json' && -z \$(ls -A '${TDIR}/m33dot/license') ]]"

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
