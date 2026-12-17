#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # globals read by sourced fns, test overrides
# #2068 stages 3-4 demonstration: a repeat of ONE order never issues a second key, and a repeat never raises the
# tariff. The same local sandbox as tests/test_order_e2e.sh (signed TEST webhook -> delivery daemon copy with a fake
# ChatPlace -> activation server copy on 127.0.0.1 -> install.sh --solo into a temp root). SIMULATION of the
# shop and the messenger; the issuing code (server-copy/prodamus-deliver-daemon.py, server-copy/agent-activate.py,
# install.sh azv_activate) is the repo's own. No money, no Prodamus, no Telegram.
#   R1. the same paid order: webhook replayed, daemon run again, daemon state lost, payment replayed with another
#       product -> one key row, the same key in every message, one message per daemon state, tariff of the first issue;
#   R1. the same key activated again on the same server -> "reinstall" of the same key, no new key, same tariff;
#   R2. tariff upgrade without a new order is refused: --tariff TEAM with the SOLO key, an edited tariff file.
# Run: bash tests/test_order_repeat_demo.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TDIR="$(mktemp -d)"
SERVER_PID=""
cleanup() {
    if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
    rm -rf "${TDIR:?}"
}
trap cleanup EXIT
export PYTHONDONTWRITEBYTECODE=1
PASS=0; FAIL=0
check() { local name=$1; shift; if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$name"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name" >&2; fi; }
evidence() { printf 'EVIDENCE %s\n' "$*"; }
SANDBOX="${REPO}/tests/helpers/order_sandbox.py"
DAEMON="${REPO}/server-copy/prodamus-deliver-daemon.py"
ACTIVATE="${REPO}/server-copy/agent-activate.py"

SHOP="${TDIR}/shop"; ACT="${TDIR}/activate"; ROOT="${TDIR}/root"
mkdir -p "$SHOP" "${ACT}/payload/soul" "${ACT}/payload/skills/task-01" "${ROOT}/etc" "${TDIR}/inst/lib"
head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "${TDIR}/prodamus-test-secret"
openssl genpkey -algorithm ed25519 -out "${TDIR}/receipt.key" 2>/dev/null
chmod 0600 "${TDIR}/receipt.key" "${TDIR}/prodamus-test-secret"
openssl pkey -in "${TDIR}/receipt.key" -pubout -out "${TDIR}/inst/lib/azv-receipt.pub" 2>/dev/null
cp "${REPO}/lib/azv-receipt.py" "${TDIR}/inst/lib/"
printf '# Душа агента\nОтвечай коротко.\n' > "${ACT}/payload/soul/CLAUDE.md"
printf -- '---\nname: task-01\n---\nПервая задача.\n' > "${ACT}/payload/skills/task-01/SKILL.md"
P_SOLO="test-product-solo"; P_TEAM="test-product-team"
python3 - "${ACT}/config.json" "$P_SOLO" "$P_TEAM" "${TDIR}/receipt.key" <<'PY'
import json, sys
json.dump({"enabled": True, "product_ids": [sys.argv[2]], "product_tariffs": {sys.argv[3]: "TEAM"},
           "deliver_text": "Твой ключ: {key}", "guide_text": "Инструкция: {guide}",
           "receipt_key_file": sys.argv[4],
           "product_prices": {p: {"sum": "300", "currency": "RUB"} for p in sys.argv[2:4]}}, open(sys.argv[1], "w"))
PY
printf 'order-repeat-test-machine\n' > "${ROOT}/etc/machine-id"

webhook() { python3 "$SANDBOX" webhook "$SHOP" "${TDIR}/prodamus-test-secret" "$1" "$2" "$3" > "${TDIR}/wh.out"; cat "${TDIR}/wh.out"; }
deliver() {   # one daemon run; prints how many key messages it sent and the keys in them
    local N; N=$(( $(cat "${TDIR}/runs" 2>/dev/null || echo 0) + 1 )); echo "$N" > "${TDIR}/runs"
    python3 "$SANDBOX" deliver "$SHOP" "$ACT" "$DAEMON" "$ACTIVATE" "${TDIR}/dl-$N.json" > "${TDIR}/dl-$N.log" 2>&1 || true
    python3 -c 'import json,sys
ks=[t.split(": ",1)[1] for _, t in json.load(open(sys.argv[1]))["sent"] if t.startswith("Твой ключ: ")]
print(len(ks), " ".join(ks))' "${TDIR}/dl-$N.json"
}
store_py() {   # <python body using A and store>
    python3 - "$ACTIVATE" "$ACT" "$@" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
store = A.Store(state_dir=Path(sys.argv[2]), order_secret_file=Path(sys.argv[2]) / "order-secret")
exec(sys.argv[3])
PY
}
rows_for() { store_py "print(sum(1 for r in store.rows() if r['order_id'] == '$1'))"; }
all_rows() { store_py "print(len(store.rows()))"; }
tariff_of() { store_py "print(store.tariff_of('$1'))"; }

# --- R1: the first issue -------------------------------------------------------------------------------------------
webhook ord-1 cli-1 "$P_SOLO" >/dev/null
read -r n1 K1 <<<"$(deliver)"
check "R1 first run: one key message" test "$n1" = 1
check "R1 first run: one key row for ord-1" test "$(rows_for ord-1)" = 1
check "R1 first run: tariff SOLO" test "$(tariff_of "$K1")" = SOLO
evidence "R1 step=first-issue order=ord-1 messages=$n1 key_prefix=${K1:0:8} rows=$(rows_for ord-1) tariff=$(tariff_of "$K1")"

# --- R1: the shop retries the same webhook, the daemon runs again ----------------------------------------------------
webhook ord-1 cli-1 "$P_SOLO" >/dev/null
read -r n2 K2 <<<"$(deliver)"
check "R1 webhook replayed + daemon again: nothing sent" test "$n2" = 0
check "R1 webhook replayed: still one key row" test "$(rows_for ord-1)" = 1
evidence "R1 step=webhook-replay messages=${n2} rows=$(rows_for ord-1)"

# --- R1: the daemon lost its state (delivered.json gone): it re-sends, with the SAME key, no new row -----------------
rm -f "${SHOP}/delivered.json"
read -r n3 K3 <<<"$(deliver)"
check "R1 daemon state lost: one re-delivery" test "$n3" = 1
check "R1 daemon state lost: the re-delivered key is the first key" test "$K3" = "$K1"
check "R1 daemon state lost: still one key row" test "$(rows_for ord-1)" = 1
evidence "R1 step=state-lost messages=$n3 same_key=$([[ "$K3" == "$K1" ]] && echo yes || echo no) rows=$(rows_for ord-1)"

# --- R1+R2: the same order replayed with a higher product: no second key, no upgrade ---------------------------------
webhook ord-1 cli-1 "$P_TEAM" >/dev/null
rm -f "${SHOP}/delivered.json"
read -r n4 K4 <<<"$(deliver)"
check "R1/R2 same order, TEAM product: no other key was sent" bash -c "[[ -z '$K4' || '$K4' == '$K1' ]]"
check "R1/R2 same order, TEAM product: still one key row" test "$(rows_for ord-1)" = 1
check "R1/R2 same order, TEAM product: tariff stays SOLO (first issue)" test "$(tariff_of "$K1")" = SOLO
evidence "R1/R2 step=replay-with-team-product messages=$n4 same_key=$([[ -z "$K4" || "$K4" == "$K1" ]] && echo yes || echo no) rows=$(rows_for ord-1) tariff=$(tariff_of "$K1")"
check "R1 total: one key in the whole store" test "$(all_rows)" = 1

# --- activation server copy ------------------------------------------------------------------------------------------
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
python3 "$ACTIVATE" --state-dir "$ACT" serve --host 127.0.0.1 --port "$PORT" > "${TDIR}/activate.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do curl -sf "http://127.0.0.1:${PORT}/agent/health" >/dev/null 2>&1 && break; sleep 0.1; done
activate_install() {   # <name> <key> <parse_args...> -- azv_activate + azv_install_payload as --solo runs them
    local name=$1 key=$2; shift 2
    local rc=0
    (
        export INSTALL_SH_SOURCED_FOR_TESTING=1 NEUROOTDEL_NONINTERACTIVE=1
        export NEUROOTDEL_AZV_KEY="$key" NEUROOTDEL_AZV_URL="http://127.0.0.1:${PORT}/agent/activate"
        export NEUROOTDEL_AZV_MACHINE_ID_FILE="${ROOT}/etc/machine-id" NEUROOTDEL_INSTALLER_ROOT="${TDIR}/inst"
        export NEUROOTDEL_AZV_STAGE_DIR="${ROOT}/var/lib/neurootdel/azv"
        export NEUROOTDEL_AZV_LICENSE_DIR="${ROOT}/var/lib/neurootdel/license"
        export NEUROOTDEL_AZV_AGENT_DIR="${ROOT}/home/neurootdel/.claude-lab/jarvis/.claude/azv"
        # shellcheck disable=SC1091
        source "${REPO}/install.sh"
        fix_owner() { :; }
        as_agent() { "$@"; }
        parse_args --solo "$@"
        azv_activate
        azv_install_payload
    ) > "${TDIR}/inst-${name}.out" 2> "${TDIR}/inst-${name}.err" || rc=$?
    echo "$rc"
}
LIC="${ROOT}/var/lib/neurootdel/license"
status_of() { store_py "print(store._row(store.connect(), '$1')['status'])"; }
rc=$(activate_install first "$K1")
check "R1 activation 1: rc 0, receipt SOLO" bash -c "[[ '$rc' == 0 && \$(cat '${LIC}/tariff') == SOLO ]]"
RS1=$(sha256sum "${LIC}/receipt.json" | cut -c1-16)
rc2=$(activate_install again "$K1")
check "R1 activation repeated on the same server: rc 0" test "$rc2" = 0
check "R1 activation repeated: still one key in the store, same tariff SOLO" bash -c "[[ \$(cat '${LIC}/tariff') == SOLO && '$(all_rows)' == 1 ]]"
check "R1 activation repeated: the key row is active (bound to this server), no second key" test "$(status_of "$K1")" = active
evidence "R1 step=activate-twice rc1=$rc rc2=$rc2 rows=$(all_rows) tariff=$(cat "${LIC}/tariff") receipt1=${RS1} receipt2=$(sha256sum "${LIC}/receipt.json" | cut -c1-16)"
grep -hiE 'reinstall|activat' "${TDIR}/inst-again.out" "${TDIR}/inst-again.err" 2>/dev/null | head -n 3 | sed 's/^/EVIDENCE R1 installer: /' | grep -vF "$K1" || true

# --- R2: upgrade without a new order is refused ------------------------------------------------------------------
RS2=$(sha256sum "${LIC}/receipt.json" | cut -c1-16)
rc3=$(activate_install up "$K1" --tariff TEAM)
check "R2 --tariff TEAM with the SOLO key: refused (rc != 0)" test "$rc3" != 0
check "R2 refused: receipt and tariff unchanged" bash -c "[[ \$(sha256sum '${LIC}/receipt.json' | cut -c1-16) == '$RS2' && \$(cat '${LIC}/tariff') == SOLO ]]"
check "R2 refused: the server still records SOLO for the key" test "$(tariff_of "$K1")" = SOLO
evidence "R2 step=tariff-above-key requested=TEAM rc=$rc3 reason=$(grep -m1 -iE 'tariff|тариф' "${TDIR}/inst-up.err" "${TDIR}/inst-up.out" 2>/dev/null | cut -d: -f2- | tr -d '\n')"
printf 'TEAM\n' > "${LIC}/tariff"   # the owner edits the tariff file by hand
rc4=$(activate_install edited "$K1" --tariff TEAM)
check "R2 tariff file edited to TEAM: refused (rc != 0)" test "$rc4" != 0
evidence "R2 step=tariff-file-edited rc=$rc4 reason=$(grep -m1 -iE 'tariff|тариф|receipt|квитанц' "${TDIR}/inst-edited.err" "${TDIR}/inst-edited.out" 2>/dev/null | cut -d: -f2- | tr -d '\n')"

check "no full key in installer output or server log" bash -c "! grep -qF -e '$K1' '${TDIR}'/inst-*.out '${TDIR}'/inst-*.err '${TDIR}/activate.log'"
printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
