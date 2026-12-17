#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # globals read by sourced fns, test overrides
# #2068 test order, the whole chain in a local sandbox: no money, no Prodamus, no Telegram, no network beyond 127.0.0.1.
#   1. a Prodamus-style webhook payload signed with a TEST secret -> journal line (tests/helpers/order_sandbox.py webhook)
#   2. the delivery daemon copy (server-copy/prodamus-deliver-daemon.py) delivers the key with its tariff (fake ChatPlace)
#   3. the activation server copy (server-copy/agent-activate.py serve) runs on 127.0.0.1 with a throwaway Ed25519 key
#   4. install.sh --solo activates (receipt checked and stored) and installs the payload into an isolated test root
#   5. an upgrade order (TEAM product) -> new key -> new activation on the same server -> TEAM receipt
# Also: a payload signed with the wrong secret gets no key. Prints EVIDENCE lines (key prefix only, receipt sha, tariff, rc).
# Run: bash tests/test_order_e2e.sh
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

PASS=0
FAIL=0
check() {
    local name=$1; shift
    if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$name"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name" >&2; fi
}
evidence() { printf 'EVIDENCE %s\n' "$*"; }
SANDBOX="${REPO}/tests/helpers/order_sandbox.py"
DAEMON="${REPO}/server-copy/prodamus-deliver-daemon.py"
ACTIVATE="${REPO}/server-copy/agent-activate.py"

# --- sandbox: shop state, activation server state, throwaway keys, test root ------------------------------------
SHOP="${TDIR}/shop"; ACT="${TDIR}/activate"; ROOT="${TDIR}/root"
mkdir -p "$SHOP" "${ACT}/payload/soul" "${ACT}/payload/skills/task-01" "${ROOT}/etc" "${TDIR}/inst/lib"
head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "${TDIR}/prodamus-test-secret"     # TEST secret, this run only
openssl genpkey -algorithm ed25519 -out "${TDIR}/receipt.key" 2>/dev/null                  # throwaway signing key
chmod 0600 "${TDIR}/receipt.key" "${TDIR}/prodamus-test-secret"
# the installer under test is the repo's install.sh + helper, trusting only the throwaway public key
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
printf 'order-e2e-test-machine\n' > "${ROOT}/etc/machine-id"

# deliver_order <order> <client> <product> [--wrong-secret] -- webhook + one daemon run; the key (or nothing) -> TDIR/key-<order>
deliver_order() {
    local order=$1 client=$2 product=$3 rc_w=0 rc_d=0
    python3 "$SANDBOX" webhook "$SHOP" "${TDIR}/prodamus-test-secret" "$order" "$client" "$product" "${4:-}" \
        > "${TDIR}/wh-${order}.out" || rc_w=$?
    python3 "$SANDBOX" deliver "$SHOP" "$ACT" "$DAEMON" "$ACTIVATE" "${TDIR}/dl-${order}.json" \
        > "${TDIR}/dl-${order}.log" 2>&1 || rc_d=$?
    evidence "step=webhook order=${order} product=${product} $(cat "${TDIR}/wh-${order}.out") rc=${rc_w}"
    evidence "step=deliver order=${order} rc=${rc_d} delivered=$(python3 -c 'import json,sys; print(str(sys.argv[2] in json.load(open(sys.argv[1]))["delivered"]).lower())' "${TDIR}/dl-${order}.json" "$order")"
    python3 -c 'import json,sys
for _, t in json.load(open(sys.argv[1]))["sent"]:
    if t.startswith("Твой ключ: "): print(t.split(": ", 1)[1])' "${TDIR}/dl-${order}.json" | tail -n 1 > "${TDIR}/key-${order}"
}

# --- 1+2. a paid SOLO order: signed webhook -> daemon -> key ------------------------------------------------------
deliver_order test-order-1 cli-1 "$P_SOLO"; KEY1=$(cat "${TDIR}/key-test-order-1")
check "order 1: the daemon delivered a key" test -n "$KEY1"
recorded_tariff() {   # <key> -- the tariff the activation server copy recorded for the key
    python3 - "$ACTIVATE" "$ACT" "$1" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
print(A.Store(state_dir=Path(sys.argv[2]), order_secret_file=Path(sys.argv[2]) / "order-secret").tariff_of(sys.argv[3]))
PY
}
T1=$(recorded_tariff "$KEY1" 2>/dev/null || true)
check "order 1: the key is recorded server-side with tariff SOLO" test "$T1" = SOLO
evidence "step=key order=test-order-1 key_prefix=${KEY1:0:8} tariff_recorded=${T1}"
deliver_order test-order-bad cli-x "$P_SOLO" --wrong-secret; KEYX=$(cat "${TDIR}/key-test-order-bad")
check "wrong secret: sign_ok false, no key delivered" bash -c "[[ -z '$KEYX' ]] && grep -q 'sign_ok=false' '${TDIR}/wh-test-order-bad.out'"

# --- 3. the activation server copy on 127.0.0.1 ---------------------------------------------------------------------
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
python3 "$ACTIVATE" --state-dir "$ACT" serve --host 127.0.0.1 --port "$PORT" > "${TDIR}/activate.log" 2>&1 &
SERVER_PID=$!
up=0
for _ in $(seq 1 50); do
    if curl -sf "http://127.0.0.1:${PORT}/agent/health" >/dev/null 2>&1; then up=1; break; fi
    sleep 0.1
done
check "activation server copy answers on 127.0.0.1" test "$up" = 1
evidence "step=activation-server host=127.0.0.1 up=${up}"

# --- 4. install.sh --solo into the test root ------------------------------------------------------------------------
# activate_install <name> <key> <parse_args...> -- azv_activate + azv_install_payload as --solo runs them, paths in ROOT
activate_install() {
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
        as_agent() { "$@"; }     # no second user without root; the user switch is not under test here
        parse_args --solo "$@"
        azv_activate
        azv_install_payload
    ) > "${TDIR}/inst-${name}.out" 2> "${TDIR}/inst-${name}.err" || rc=$?
    echo "$rc"
}
LIC="${ROOT}/var/lib/neurootdel/license"
WS="${ROOT}/home/neurootdel/.claude-lab/jarvis/.claude"
rc=$(activate_install solo "$KEY1")
check "install --solo with the delivered key: rc 0" test "$rc" = 0
check "install: payload in the agent workspace (watermarked soul)" grep -q 'Личная копия' "${WS}/azv/soul/CLAUDE.md"
check "install: skill wired into the workspace" test -f "${WS}/skills/task-01/SKILL.md"
check "install: receipt stored, tariff SOLO" test "$(cat "${LIC}/tariff" 2>/dev/null)" = SOLO
RSHA1=$(sha256sum "${LIC}/receipt.json" | cut -c1-16)
evidence "step=install key_prefix=${KEY1:0:8} rc=${rc} tariff=$(cat "${LIC}/tariff") receipt_sha=${RSHA1}"
rc=$(activate_install solo-team "$KEY1" --tariff TEAM)
check "install --tariff TEAM with the SOLO key: refused" test "$rc" != 0
check "refused TEAM request: receipt and tariff unchanged" bash -c "[[ \$(sha256sum '${LIC}/receipt.json' | cut -c1-16) == '$RSHA1' && \$(cat '${LIC}/tariff') == SOLO ]]"
evidence "step=install-above-tariff key_prefix=${KEY1:0:8} requested=TEAM rc=${rc}"

# --- 5. upgrade: a TEAM order -> new key -> new activation on the same server ---------------------------------------
deliver_order test-order-2 cli-1 "$P_TEAM"; KEY2=$(cat "${TDIR}/key-test-order-2")
check "upgrade order: a new key was delivered" bash -c "[[ -n '$KEY2' && '$KEY2' != '$KEY1' ]]"
T2=$(recorded_tariff "$KEY2" 2>/dev/null || true)
check "upgrade order: the new key is recorded with tariff TEAM (product mapping)" test "$T2" = TEAM
evidence "step=key order=test-order-2 key_prefix=${KEY2:0:8} tariff_recorded=${T2}"
rc=$(activate_install team "$KEY2" --tariff TEAM)
check "upgrade: activation with the TEAM key: rc 0" test "$rc" = 0
check "upgrade: tariff now TEAM" test "$(cat "${LIC}/tariff" 2>/dev/null)" = TEAM
evidence "step=upgrade key_prefix=${KEY2:0:8} rc=${rc} tariff=$(cat "${LIC}/tariff") receipt_sha=$(sha256sum "${LIC}/receipt.json" | cut -c1-16)"
check "no full key in any evidence or installer output" bash -c "! grep -qF -e '$KEY1' -e '$KEY2' '${TDIR}'/inst-*.out '${TDIR}'/inst-*.err"
check "the activation server log carries no key" bash -c "! grep -qF -e '$KEY1' -e '$KEY2' '${TDIR}/activate.log'"

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
