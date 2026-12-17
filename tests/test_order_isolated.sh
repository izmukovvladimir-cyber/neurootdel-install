#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # globals read by sourced fns, test overrides
# #2068 item 3: the isolated copy of the delivery chain. One order ID per case, before/after traces, a label per case.
# Copy = temp state dirs, a generated TEST Prodamus HMAC secret, a generated Ed25519 receipt key pair, a fake ChatPlace
# that appends every message to a file, the activation server copy (server-copy/agent-activate.py serve) on
# 127.0.0.1:<random port>, install.sh azv_activate pointed at it with the test public key (the test hooks of
# tests/test_order_e2e.sh). The delivery daemon copy runs through its own main() (--once, its flock).
# No network beyond 127.0.0.1, no real keys, no /home/edgelab/var/lib state, no Prodamus, no ChatPlace, no Telegram.
#
#   T-SOLO, T-TEAM, T-AGENCY  paid 300 each: webhook -> daemon -> one key message -> activation -> receipt -> tariff,
#                             roles (the installer's own licence check per feature) and limits
#   1  wrong amount (+ wrong currency, sum missing)    2  wrong product (+ product without a price)
#   3  someone else's order: foreign signature, foreign client, the key on a foreign server
#   4  unpaid (no success status)    5  repeated event    6  parallel duplicate    7  crash recovery
#   8  tariff upgrade without a purchase
#   Codex team r4: 9 two clients of one order before the first issue (+ the curator's resolution)  10 two tariffs of
#   one order  11 price change / product removed after SIGKILL, price history  12 SIGKILL / timeout after the key
#   message was accepted  13 the guide message failed; delivered.json lost  14 a damaged refusals journal
#   15 a wrong-sum and a right-sum line of one order.
#   Codex team r5: 17 the order id as a number and as a string  18 the conflict's journal line lost  19 the tariff
#   changes before the first run  20 several successive prices  21 a journal line whose parse raises  22 a product /
#   client id that is not a string.
#   Codex team r6: 23 one order id across runs ("00923042", later 923042)  24 a conflict while keys.db cannot be read
#   25 a conflict whose keys.db write fails, the journal unavailable  26 duplicate lines on both sides of a tariff
#   change at the same price.
#   Codex team r7: 27 ISO-25, then the old journal of the rescan is unreadable  28 an unreadable journal inside the
#   window  29 a failed wider manual run, then the regular narrow one  30/31 a resolution without a tariff after the
#   line of one tariff aged out of every window (both directions). ISO-32 (invite links across the upgrade) is in
#   tests/test_order_upgrade.sh.
#   Codex team r8: 33a/33b a wider manual run whose mark write fails (and the conflict write too), then the normal
#   run  34/35 a first / stale-mark survey whose conflict write fails, then A's journal unreadable  36 only the
#   conflict's tariffs fail to be written, A unreadable, a resolution without a tariff.
#   Codex team r9 (H-R9-1): 37 a narrow pending note unreadable (EIO) in a normal run that finds an old conflict and
#   fails to write it, then the normal run  38 the re-read of the note fails while a wider run widens it.
#   Codex team r10: 39 (H-R10-1) a wider run over a 5-day-old mark whose mark, conflict and journal writes fail: the
#   note must reach as far back as the run read  40a/40b (H-R10-2) the migration with the state dir unlistable
#   (an injected listing error / no read right on the dir).
#   Codex team r11 (#2068 r12): 41a/41b (H-R11-1) the 1st / 2nd purchase record fails next to a second clean order and
#   a plain one  41c a listing that fails after 3 entries  42 (H-R11-2) every config read after the first fails, an
#   AZV product with invite links  43 (H-R11-3) offer lookups fail in the survey, then the old lines age out  44a-d
#   (H-R11-4) the directory fsync of the pending note / the stamp fails with EINVAL / ENOTSUP.
#   Every negative case also checks the daemon's rc.
# Labels: «имитация» = the triggering event is staged by the test (an edited or forged webhook, a replay, a forced
# crash, two runs started together, a lost record); «live-on-copy» = a normal buyer/owner action, the chain below it
# unchanged code on the copy. In EVERY case the payment side itself is a test-signed webhook, not Prodamus.
# Run: bash tests/test_order_isolated.sh      (exit 0 only if every case matches)
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TDIR="$(mktemp -d)"
SERVER_PID=""
cleanup() {
    if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
    if [[ -n "${KEEP_TDIR:-}" ]]; then echo "kept: ${TDIR}" >&2; else rm -rf "${TDIR:?}"; fi
}
trap cleanup EXIT
export PYTHONDONTWRITEBYTECODE=1

PASS=0; FAIL=0; SUMMARY=()
check() { local name=$1; shift; if "$@"; then PASS=$((PASS + 1)); printf '  ok   %s\n' "$name"; else FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$name"; fi; }
H="${REPO}/tests/helpers/order_isolated.py"
DAEMON="${DELIVER_DAEMON:-${REPO}/server-copy/prodamus-deliver-daemon.py}"   # env: a base copy for red runs
ACTIVATE="${AGENT_ACTIVATE:-${REPO}/server-copy/agent-activate.py}"   # env: a base copy for red runs (r13)

# --- the copy ---------------------------------------------------------------------------------------------------------
SHOP="${TDIR}/shop"; ACT="${TDIR}/activate"; CHAT="${TDIR}/chat.jsonl"
mkdir -p "$SHOP" "${ACT}/payload/soul" "${ACT}/payload/skills/task-01" "${TDIR}/inst/lib"
head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "${TDIR}/prodamus-test-secret"      # TEST secret, this run only
openssl genpkey -algorithm ed25519 -out "${TDIR}/receipt.key" 2>/dev/null                   # TEST receipt key pair
chmod 0600 "${TDIR}/receipt.key" "${TDIR}/prodamus-test-secret"
openssl pkey -in "${TDIR}/receipt.key" -pubout -out "${TDIR}/inst/lib/azv-receipt.pub" 2>/dev/null
cp "${REPO}/lib/azv-receipt.py" "${TDIR}/inst/lib/"
printf '# Душа агента\nОтвечай коротко.\n' > "${ACT}/payload/soul/CLAUDE.md"
printf -- '---\nname: task-01\n---\nПервая задача.\n' > "${ACT}/payload/skills/task-01/SKILL.md"
P_SOLO=iso-product-solo; P_TEAM=iso-product-team; P_AGENCY=iso-product-agency
P_NOPRICE=iso-product-noprice   # an AZV product with no price in the config
P_OTHER=iso-product-other       # a product the AZV config does not know
PRICE=300                       # the test price; prices live in the config, never in code
python3 - "${ACT}/config.json" "${TDIR}/receipt.key" "$SHOP" "$PRICE" "$P_SOLO" "$P_TEAM" "$P_AGENCY" "$P_NOPRICE" <<'PY'
import json, sys
cfg, rkey, shop, price, solo, team, agency, noprice = sys.argv[1:9]
json.dump({"enabled": True, "product_ids": [solo, noprice],
           "product_tariffs": {solo: "SOLO", team: "TEAM", agency: "AGENCY"},
           "product_prices": {p: {"sum": price, "currency": "RUB"} for p in (solo, team, agency)},
           "deliver_text": "Твой ключ: {key}", "guide_text": "Инструкция: {guide}",
           "receipt_key_file": rkey, "payments_dir": shop}, open(cfg, "w"), ensure_ascii=False, indent=1)
PY

webhook() { python3 "$H" webhook "$SHOP" "${TDIR}/prodamus-test-secret" "$@"; }
deliver() { local rc=0; python3 "$H" deliver "${DSHOP:-$SHOP}" "$ACT" "$DAEMON" "$ACTIVATE" "$CHAT" "$@" > "${TDIR}/last-deliver.log" 2>&1 || rc=$?; echo "$rc"; }
trace() { python3 "$H" trace "${DSHOP:-$SHOP}" "$ACT" "$CHAT" "$1" "$2"; }
key_msgs() { trace "$1" "$2" | sed -n 's/.*key_msgs=\([0-9]*\).*/\1/p'; }
rows_of() { trace "$1" "$2" | sed -n 's/.*keys.db rows=\([0-9]*\).*/\1/p'; }
refused_of() { trace "$1" "$2" | sed -n 's/.*refused=//p'; }
delivered_of() { trace "$1" "$2" | sed -n 's/^delivered.json=\([^ ]*\) .*/\1/p'; }
outcome() {   # <order> <client> -> what really happened, measured (the summary's "actual" column)
    local d; d=$(delivered_of "$1" "$2"); [[ "$d" == absent ]] && d=no || d=yes
    printf 'key_msgs=%s rows=%s delivered=%s refused=%s' "$(key_msgs "$1" "$2")" "$(rows_of "$1" "$2")" "$d" \
        "$(refused_of "$1" "$2" | cut -d: -f1)"
}
key_of() {   # the key sent to the client's chat (only the test reads it; never printed in full)
    python3 -c 'import json,sys
ks=[json.loads(x)["text"].split(": ",1)[1] for x in open(sys.argv[1]) if json.loads(x)["chat"]=="chat-"+sys.argv[2] and json.loads(x)["text"].startswith("Твой ключ: ")]
print(ks[-1] if ks else "")' "$CHAT" "$1" 2>/dev/null || true
}

# --- the activation server copy on 127.0.0.1 ---------------------------------------------------------------------------
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
python3 "$ACTIVATE" --state-dir "$ACT" serve --host 127.0.0.1 --port "$PORT" > "${TDIR}/activate.log" 2>&1 &
SERVER_PID=$!
up=0
for _ in $(seq 1 50); do curl -sf "http://127.0.0.1:${PORT}/agent/health" >/dev/null 2>&1 && { up=1; break; }; sleep 0.1; done
[[ "$up" == 1 ]] || { echo "activation server copy did not start" >&2; exit 1; }
echo "COPY shop=${SHOP#"$TDIR"/} activate=${ACT#"$TDIR"/} server=127.0.0.1:${PORT} price=${PRICE} RUB (config product_prices)"

# activate_install <machine> <key> <parse_args...> -- azv_activate + azv_install_payload as --solo runs them, in a
# temp root per machine; then the installer's own licence check per feature (AZV_LICENSE_CHECK) -> FEATURE lines
activate_install() {
    local m=$1 key=$2; shift 2
    local R="${TDIR}/root-${m}" rc=0
    mkdir -p "${R}/etc"
    [[ -s "${R}/etc/machine-id" ]] || printf 'isolated-machine-%s\n' "$m" > "${R}/etc/machine-id"
    (
        export INSTALL_SH_SOURCED_FOR_TESTING=1 NEUROOTDEL_NONINTERACTIVE=1
        export NEUROOTDEL_AZV_KEY="$key" NEUROOTDEL_AZV_URL="http://127.0.0.1:${PORT}/agent/activate"
        export NEUROOTDEL_AZV_MACHINE_ID_FILE="${R}/etc/machine-id" NEUROOTDEL_INSTALLER_ROOT="${TDIR}/inst"
        export NEUROOTDEL_AZV_STAGE_DIR="${R}/var/lib/neurootdel/azv"
        export NEUROOTDEL_AZV_LICENSE_DIR="${R}/var/lib/neurootdel/license"
        export NEUROOTDEL_AZV_AGENT_DIR="${R}/home/neurootdel/.claude-lab/jarvis/.claude/azv"
        # shellcheck disable=SC1091
        source "${REPO}/install.sh"
        fix_owner() { :; }
        as_agent() { "$@"; }     # no second user without root; the user switch is not under test here
        parse_args --solo "$@"
        azv_activate
        # CUT_INSTALL=1: the install dies right after the activation, before the payload is laid out (SIGKILL)
        if [[ -n "${CUT_INSTALL:-}" ]]; then kill -9 "$BASHPID"; fi
        azv_install_payload
        for f in solo gpt-only stage-intensive mode-switch agency; do
            frc=0; AZV_LICENSE_CHECK "$f" >/dev/null 2>&1 || frc=$?; echo "FEATURE ${f} rc=${frc}"
        done
    ) > "${TDIR}/inst-${m}.out" 2> "${TDIR}/inst-${m}.err" || rc=$?
    echo "$rc"
}
lic() { echo "${TDIR}/root-$1/var/lib/neurootdel/license"; }
rsha() { local f; f="$(lic "$1")/receipt.json"; if [[ -f "$f" ]]; then sha256sum "$f" | cut -c1-16; else echo -; fi; }
ltariff() { cat "$(lic "$1")/tariff" 2>/dev/null || echo -; }

# case_head <id> <label> <order> <expected>
case_head() { CASE_ID=$1; CASE_LABEL=$2; CASE_ORDER=$3; CASE_EXP=$4; CASE_F0=$FAIL
    printf '\n=== CASE %s [%s] order=%s\n  expected: %s\n' "$1" "$2" "$3" "$4"; }
before() { printf '  before: %s | receipt=%s\n' "$1" "${2:--}"; }
after() { printf '  after:  %s | receipt=%s\n' "$1" "${2:--}"; }
case_end() {   # <actual>
    local res=match; [[ "$FAIL" == "$CASE_F0" ]] || res=MISMATCH
    printf '  actual:   %s\n  RESULT %s\n' "$1" "$res"
    SUMMARY+=("${CASE_ID}|${CASE_ORDER}|${CASE_LABEL}|${CASE_EXP}|$1|${res}")
}
ROLE_solo="Джарвис (главный агент, Claude)"; ROLE_gpt_only="профиль gpt-only (агент на GPT)"
ROLE_stage_intensive="Кодер + Аудитор (--stage intensive)"; ROLE_mode_switch="смена движка GPT<->Claude из чата"
ROLE_agency="agency (зарезервировано: ни одна функция установщика его не требует)"
roles_of() {   # <machine> -> the features its stored licence passes, by the installer's own check
    local out="" f v
    while read -r _ f rcs; do
        [[ "$rcs" == rc=0 ]] || continue
        v="ROLE_${f//-/_}"; out+="${out:+; }${!v}"
    done < <(grep '^FEATURE ' "${TDIR}/inst-$1.out")
    echo "$out"
}
denied_of() { local d; d=$(grep '^FEATURE ' "${TDIR}/inst-$1.out" | awk '$3 != "rc=0" {print $2"("$3")"}' | paste -sd, -); echo "${d:--}"; }

# === three tariffs, 300 each =============================================================================================
declare -A TROLES
for T in SOLO TEAM AGENCY; do
    order="ISO-T-${T}"; client="cli-t-${T,,}"; prod_var="P_${T}"; m="t-${T,,}"
    case_head "T-${T}" live-on-copy "$order" "paid ${PRICE} RUB -> one key message, receipt ${T}"
    before "$(trace "$order" "$client")" "$(rsha "$m")"
    printf '  webhook: %s\n' "$(webhook "$order" "$client" "${!prod_var}" --sum "${PRICE}.00" --currency rub)"
    rc=$(deliver)
    KEY=$(key_of "$client")
    targs=(); [[ "$T" == SOLO ]] || targs=(--tariff "$T")
    irc=$(activate_install "$m" "$KEY" "${targs[@]}")
    after "$(trace "$order" "$client")" "$(rsha "$m")"
    check "T-${T}: daemon rc 0, exactly one key message in the chat" bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 ]]"
    check "T-${T}: one keys.db row, tariff ${T}" bash -c "[[ '$(rows_of "$order" "$client")' == 1 ]] && grep -q '\[${T}/' <<<'$(trace "$order" "$client")'"
    check "T-${T}: the key in the chat is the stored key of the order" test "$(python3 "$H" keycheck "$ACT" "$CHAT" "$order" "$client")" = match
    check "T-${T}: activation rc 0, receipt accepted and stored, tariff ${T}" bash -c "[[ '$irc' == 0 && '$(ltariff "$m")' == '$T' ]]"
    TROLES[$T]="$(roles_of "$m")"
    printf '  tariff=%s key_prefix=%s receipt_sha=%s\n  roles: %s\n  refused features: %s\n  limits: %s (same constants for every tariff)\n' \
        "$(ltariff "$m")" "${KEY:0:8}" "$(rsha "$m")" "${TROLES[$T]}" "$(denied_of "$m")" "$(python3 "$H" limits "$ACTIVATE" "$ACT" "$order")"
    case_end "rc=${rc} key_msgs=$(key_msgs "$order" "$client") tariff=$(ltariff "$m") install_rc=${irc}"
done
check "T: SOLO roles are a strict subset of TEAM" bash -c "[[ '${TROLES[SOLO]}' != '${TROLES[TEAM]}' && '${TROLES[TEAM]}' == '${TROLES[SOLO]}'* ]]"
AG_EXTRA="${TROLES[AGENCY]#"${TROLES[TEAM]}"}"
check "T: AGENCY = TEAM + only the reserved 'agency' feature (nothing in install.sh needs it)" \
    bash -c "[[ '${TROLES[AGENCY]}' == '${TROLES[TEAM]}'* && '$AG_EXTRA' == '; ${ROLE_agency}' ]] && ! grep -qE 'AZV_LICENSE_CHECK +agency|need[= ]+AGENCY' '${REPO}/install.sh'"
echo "  NOTE AGENCY installs exactly what TEAM installs: the only difference is the reserved feature 'agency' (lib/azv-receipt.py FEATURES), which no installer step requires."

# === 1. wrong amount ====================================================================================================
for sub in "1:ISO-1-SUM:--sum 1.00 --currency rub:sum_mismatch" "1b:ISO-1-CUR:--sum ${PRICE}.00 --currency usd:currency_mismatch" \
           "1c:ISO-1-NOSUM:--no-sum --currency rub:sum_missing" "1d:ISO-1-NOCUR:--sum ${PRICE}.00 --no-currency:currency_missing"; do
    IFS=: read -r id order wargs code <<<"$sub"; client="cli-${id}"
    case_head "$id" имитация "$order" "no delivery, refusal ${code} recorded"
    before "$(trace "$order" "$client")"
    # shellcheck disable=SC2086
    printf '  webhook: %s\n' "$(webhook "$order" "$client" "$P_SOLO" $wargs)"
    rc=$(deliver)
    after "$(trace "$order" "$client")"
    check "${id}: daemon rc 0" test "$rc" = 0
    check "${id}: no message, no key row, not marked delivered" bash -c "[[ '$(key_msgs "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
    check "${id}: refusal reason ${code}" bash -c "[[ '$(refused_of "$order" "$client")' == ${code}* ]]"
    case_end "$(outcome "$order" "$client")"
done

# === 2. wrong product ===================================================================================================
order=ISO-2-PROD; client=cli-2
case_head 2 имитация "$order" "a product the AZV config does not know -> no key, no message"
before "$(trace "$order" "$client")"
printf '  webhook: %s\n' "$(webhook "$order" "$client" "$P_OTHER" --sum "${PRICE}.00" --currency rub)"
rc=$(deliver)
after "$(trace "$order" "$client")"
check "2: daemon rc 0 (a clean refusal, not a crash)" test "$rc" = 0
check "2: no message, no key row, not marked delivered" bash -c "[[ '$(key_msgs "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
case_end "$(outcome "$order" "$client")"
order=ISO-2-NOPRICE; client=cli-2b
case_head 2b имитация "$order" "an AZV product without a configured price -> refused no_price"
before "$(trace "$order" "$client")"
printf '  webhook: %s\n' "$(webhook "$order" "$client" "$P_NOPRICE" --sum "${PRICE}.00" --currency rub)"
rc=$(deliver)
after "$(trace "$order" "$client")"
check "2b: daemon rc 0" test "$rc" = 0
check "2b: no message, no key row, refused no_price" bash -c "[[ '$(key_msgs "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(refused_of "$order" "$client")' == no_price* ]]"
case_end "$(outcome "$order" "$client")"

# === 3. someone else's order ============================================================================================
order=ISO-3-SIGN; client=cli-3a
case_head 3a имитация "$order" "foreign signature (sign_ok=false) -> no delivery"
before "$(trace "$order" "$client")"
W=$(webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --wrong-secret); printf '  webhook: %s\n' "$W"
rc=$(deliver)
after "$(trace "$order" "$client")"
check "3a: receiver check sign_ok=false" grep -q 'sign_ok=false' <<<"$W"
check "3a: daemon rc 0" test "$rc" = 0
check "3a: no message, no key row" bash -c "[[ '$(key_msgs "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 ]]"
case_end "$(sed -n 's/^\(sign_ok=[a-z]*\).*/\1/p' <<<"$W") $(outcome "$order" "$client")"

order=ISO-3-CLIENT; client=cli-3b-owner; other=cli-3b-foreign
case_head 3b имитация "$order" "the order is paid by its owner; the same order for a foreign client -> nothing to the foreign chat"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null; rc=$(deliver)
before "owner: $(trace "$order" "$client") || foreign: $(trace "$order" "$other")"
printf '  webhook (foreign client, same order): %s\n' "$(webhook "$order" "$other" "$P_SOLO" --sum "${PRICE}.00" --currency rub)"
rc2=$(deliver)
after "owner: $(trace "$order" "$client") || foreign: $(trace "$order" "$other")"
check "3b: owner got one key message" test "$(key_msgs "$order" "$client")" = 1
check "3b: daemon runs rc 0" bash -c "[[ '$rc' == 0 && '$rc2' == 0 ]]"
check "3b: the foreign client's chat got nothing (order already delivered)" test "$(key_msgs "$order" "$other")" = 0
# the daemon's view holds ONLY the foreign line (its record of the order lost, the owner's line out of the window):
# the key store refuses, since the stored row belongs to another client
DSHOP="${TDIR}/shop-3b"; mkdir -p "$DSHOP"
python3 "$H" webhook "$DSHOP" "${TDIR}/prodamus-test-secret" "$order" "$other" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc3=$(deliver); grep -o "AZV order=${order}: ключ не выдан ([^)]*)" "${TDIR}/last-deliver.log" | head -n 1 | sed 's/^/  daemon log: /' || true
after "foreign-only view: $(trace "$order" "$other")"
unset DSHOP
check "3b: foreign-only view: still nothing to the foreign chat, still one row, owner's client" \
    bash -c "[[ '$(key_msgs "$order" "$other")' == 0 && '$(rows_of "$order" "$client")' == 1 ]] && grep -q 'client=${client}/' <<<'$(trace "$order" "$client")'"
case_end "owner key_msgs=$(key_msgs "$order" "$client"), foreign key_msgs=$(key_msgs "$order" "$other")"

order=ISO-3-SERVER; client=cli-3c
case_head 3c live-on-copy "$order" "the key activated on its server, then on a foreign server -> 403 bound_other, no receipt there"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null; rc=$(deliver); KEY=$(key_of "$client")
irc=$(activate_install s3c-own "$KEY")
before "$(trace "$order" "$client")" "own=$(rsha s3c-own) foreign=$(rsha s3c-foreign)"
irc2=$(activate_install s3c-foreign "$KEY")
after "$(trace "$order" "$client")" "own=$(rsha s3c-own) foreign=$(rsha s3c-foreign)"
check "3c: own server activated (rc 0)" test "$irc" = 0
check "3c: foreign server refused, no receipt stored there" bash -c "[[ '$irc2' != 0 && '$(rsha s3c-foreign)' == - ]] && grep -q 'привязан к другому серверу' '${TDIR}/inst-s3c-foreign.err' '${TDIR}/inst-s3c-foreign.out'"
check "3c: the key row stays bound once (dl=1)" grep -q '/dl=1\]' <<<"$(trace "$order" "$client")"
case_end "own rc=${irc}, foreign rc=${irc2} ($(grep -qh 'привязан к другому серверу' "${TDIR}/inst-s3c-foreign.err" "${TDIR}/inst-s3c-foreign.out" && echo bound_other || echo other-error)), foreign receipt=$(rsha s3c-foreign)"

# === 4. unpaid ==========================================================================================================
order=ISO-4-UNPAID; client=cli-4
case_head 4 имитация "$order" "status order_denied (no success) -> no delivery"
before "$(trace "$order" "$client")"
printf '  webhook: %s\n' "$(webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --status order_denied)"
rc=$(deliver)
after "$(trace "$order" "$client")"
check "4: daemon rc 0" test "$rc" = 0
check "4: no message, no key row, not marked delivered" bash -c "[[ '$(key_msgs "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
case_end "$(outcome "$order" "$client")"

# === 5. repeated event ==================================================================================================
order=ISO-5-REPEAT; client=cli-5
case_head 5 имитация "$order" "the same signed webhook twice -> one delivery"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null; rc=$(deliver)
before "$(trace "$order" "$client")"
printf '  replay: %s\n' "$(python3 "$H" replay "$SHOP" "$order")"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "5: one key message, one row after the replay" bash -c "[[ '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 ]]"
case_end "key_msgs=$(key_msgs "$order" "$client") rows=$(rows_of "$order" "$client")"

# === 6. parallel duplicate ==============================================================================================
order=ISO-6-PARALLEL; client=cli-6
case_head 6 имитация "$order" "two webhook lines + two daemon runs started together -> one delivery"
before "$(trace "$order" "$client")"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null; python3 "$H" replay "$SHOP" "$order" >/dev/null
BAR="${TDIR}/barrier-6"; mkdir -p "$BAR"
python3 "$H" deliver "$SHOP" "$ACT" "$DAEMON" "$ACTIVATE" "$CHAT" --slow 1.5 --barrier "$BAR" > "${TDIR}/d6a.log" 2>&1 & PA=$!
python3 "$H" deliver "$SHOP" "$ACT" "$DAEMON" "$ACTIVATE" "$CHAT" --slow 1.5 --barrier "$BAR" > "${TDIR}/d6b.log" 2>&1 & PB=$!
for _ in $(seq 1 400); do [[ $(find "$BAR" -name 'ready-*' | wc -l) -ge 2 ]] && break; sleep 0.05; done
touch "${BAR}/go"; ra=0; rb=0; wait "$PA" || ra=$?; wait "$PB" || rb=$?
LOCKED=$(cat "${TDIR}/d6a.log" "${TDIR}/d6b.log" | grep -c 'another instance running' || true)
after "$(trace "$order" "$client")"
printf '  runs: rc=%s,%s; runs that met the held flock: %s\n' "$ra" "$rb" "$LOCKED"
check "6: both runs ended rc 0" bash -c "[[ '$ra' == 0 && '$rb' == 0 ]]"
check "6: exactly one key message, one row" bash -c "[[ '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 ]]"
check "6: the second run met the flock of the first" test "$LOCKED" = 1
case_end "key_msgs=$(key_msgs "$order" "$client") rows=$(rows_of "$order" "$client") flock_hits=${LOCKED}"

# === 7. crash recovery ==================================================================================================
order=ISO-7-CRASH; client=cli-7
case_head 7 имитация "$order" "daemon killed (SIGKILL) after the key was issued, before the send -> the next run sends the SAME key; install killed after the activation -> rerun = reinstall, same key, same tariff"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
before "$(trace "$order" "$client")"
rc=$(deliver --crash-on-send)
printf '  crash run rc=%s | %s\n' "$rc" "$(trace "$order" "$client")"
check "7: the crashed run was killed (rc 137), the key row exists, nothing sent, not marked" \
    bash -c "[[ '$rc' == 137 && '$(rows_of "$order" "$client")' == 1 && '$(key_msgs "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
rc2=$(deliver)
check "7: the next run (flock free again) sent one key message, still one row" bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 ]]"
check "7: the sent key is the key issued before the crash" test "$(python3 "$H" keycheck "$ACT" "$CHAT" "$order" "$client")" = match
KEY=$(key_of "$client")
irc=$(CUT_INSTALL=1 activate_install s7 "$KEY"); R1=$(rsha s7); K1=$(cat "$(lic s7)/key.sha256" 2>/dev/null || echo -)
SOUL="${TDIR}/root-s7/home/neurootdel/.claude-lab/jarvis/.claude/azv/soul/CLAUDE.md"
printf '  cut install rc=%s | %s | receipt=%s tariff=%s payload_in_workspace=%s\n' "$irc" "$(trace "$order" "$client")" "$R1" "$(ltariff s7)" "$([[ -f "$SOUL" ]] && echo yes || echo no)"
check "7: the install was killed after the activation (rc 137): key bound, receipt SOLO stored, payload not laid out" \
    bash -c "[[ '$irc' == 137 && '$(ltariff s7)' == SOLO && ! -f '$SOUL' ]] && grep -q 'SOLO/active/client=${client}/.*dl=1' <<<'$(trace "$order" "$client")'"
irc2=$(activate_install s7 "$KEY"); R2=$(rsha s7); K2=$(cat "$(lic s7)/key.sha256")
after "$(trace "$order" "$client")" "${R1} -> ${R2}"
check "7: the rerun with the same key: rc 0 (reinstall, same server binding), same key hash, tariff SOLO, 2 downloads, payload laid out" \
    bash -c "[[ '$irc2' == 0 && '$K1' == '$K2' && '$(ltariff s7)' == SOLO && -f '$SOUL' ]] && grep -q 'SOLO/active/client=${client}/.*dl=2' <<<'$(trace "$order" "$client")'"
case_end "crash rc=${rc}, retry key_msgs=$(key_msgs "$order" "$client") same_key=$(python3 "$H" keycheck "$ACT" "$CHAT" "$order" "$client" || true); cut install rc=${irc}, rerun rc=${irc2} key_sha_same=$([[ "$K1" == "$K2" ]] && echo yes || echo no) tariff=$(ltariff s7)"

# === 8. tariff upgrade without a purchase ===============================================================================
order=ISO-8-UPGRADE; client=cli-8
case_head 8 live-on-copy "$order" "a SOLO key: --tariff TEAM refused, previous receipt and server tariff unchanged"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null; rc=$(deliver); KEY=$(key_of "$client")
irc=$(activate_install s8 "$KEY")
RB=$(rsha s8)
before "$(trace "$order" "$client")" "${RB} tariff=$(ltariff s8)"
irc2=$(activate_install s8 "$KEY" --tariff TEAM)
RA=$(rsha s8)
after "$(trace "$order" "$client")" "${RA} tariff=$(ltariff s8)"
grep -m1 -hE 'тариф|Тариф' "${TDIR}/inst-s8.err" "${TDIR}/inst-s8.out" 2>/dev/null | sed 's/^/  installer: /' || true
check "8: SOLO activation rc 0" test "$irc" = 0
check "8: --tariff TEAM with the SOLO key refused" test "$irc2" != 0
check "8: receipt byte-identical, tariff file SOLO, server row SOLO" \
    bash -c "[[ '$RA' == '$RB' && '$(ltariff s8)' == SOLO ]] && grep -q '\[SOLO/' <<<'$(trace "$order" "$client")'"
case_end "--tariff TEAM rc=${irc2}, receipt unchanged=$([[ "$RA" == "$RB" ]] && echo yes || echo no), tariff=$(ltariff s8)"

# === Codex team r4: conflicting lines of one order (H-R4-3), price change after the payment (H-R4-4), the refusals
# journal (M-R4-3), the boundaries of a re-delivery (M-R4-4) =========================================================
cfg() { python3 "$H" cfg "$ACT" "$@"; }
cp "${ACT}/config.json" "${TDIR}/config.orig.json"
cfg_restore() { cp "${TDIR}/config.orig.json" "${ACT}/config.json"; }
msgs_of() { trace "$1" "$2" | sed -n 's/.* msgs=\([0-9]*\) .*/\1/p'; }
guide_msgs() { echo $(( $(msgs_of "$1" "$2") - $(key_msgs "$1" "$2") )); }
same_keys() {   # every key message in the client's chat carries one and the same key, the order's stored one
    python3 "$H" keycheck "$ACT" "$CHAT" "$1" "$2" >/dev/null 2>&1
}

# ISO-9: two clients, one order, before the first issue, both line orders -> no key, order_conflict; the curator's
# order_resolutions names the owner -> delivered to the owner only
for sub in "ISO-9-AB:cli-9ab-a:cli-9ab-b" "ISO-9-BA:cli-9ba-b:cli-9ba-a"; do
    IFS=: read -r order c1 c2 <<<"$sub"
    case_head "${order#ISO-}" имитация "$order" "two signed success lines, clients ${c1} then ${c2} -> no key to either, refused order_conflict"
    before "${c1}: $(trace "$order" "$c1") || ${c2}: $(trace "$order" "$c2")"
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    rc=$(deliver)
    after "${c1}: $(trace "$order" "$c1") || ${c2}: $(trace "$order" "$c2")"
    check "${order}: daemon rc 0" test "$rc" = 0
    check "${order}: no key to either client, no key row, not marked delivered" \
        bash -c "[[ '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c1")' == 0 && '$(delivered_of "$order" "$c1")' == absent ]]"
    check "${order}: refused order_conflict" bash -c "[[ '$(refused_of "$order" "$c1")' == order_conflict* ]]"
    case_end "$(outcome "$order" "$c1"); other client msgs=$(msgs_of "$order" "$c2")"
done
order=ISO-9-AB; owner=cli-9ab-a; other=cli-9ab-b
case_head 9r имитация "$order" "the curator names the owner's line in order_resolutions -> one key to the owner, nothing to the other"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${owner}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc=$(deliver)
after "owner: $(trace "$order" "$owner") || other: $(trace "$order" "$other")"
check "9r: rc 0, the owner got one key, the other client nothing, one row of the owner" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$owner")' == 1 && '$(msgs_of "$order" "$other")' == 0 && '$(rows_of "$order" "$owner")' == 1 ]] && grep -q 'client=${owner}/' <<<'$(trace "$order" "$owner")'"
case_end "owner key_msgs=$(key_msgs "$order" "$owner"), other msgs=$(msgs_of "$order" "$other")"
cfg_restore

# ISO-10: one client, one order, two tariffs (both priced 300) -> no key
order=ISO-10-TARIFFS; client=cli-10
case_head 10 имитация "$order" "SOLO and TEAM lines of one order, both with the right price -> no key, order_conflict"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook "$order" "$client" "$P_TEAM" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver)
after "$(trace "$order" "$client")"
check "10: rc 0, no message, no key row, refused order_conflict" \
    bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(refused_of "$order" "$client")' == order_conflict* ]]"
case_end "$(outcome "$order" "$client")"

# ISO-11: SIGKILL after the key was issued, before the send; then the price changes / the product leaves the config ->
# the next run delivers the ORIGINAL paid order (its verified purchase record), the same key
order=ISO-11-PRICE; client=cli-11
case_head 11 имитация "$order" "paid ${PRICE}, killed before the send, the price goes to 500 -> the same key is delivered"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --crash-on-send)
before "$(trace "$order" "$client")"
cfg set "product_prices/${P_SOLO}" '{"sum": "500", "currency": "RUB"}'
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "11: crash rc 137 with the key row there; after the price change: rc 0, one key message, the stored key, delivered" \
    bash -c "[[ '$rc' == 137 && '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "11: the key sent is the one issued before the crash" same_keys "$order" "$client"
case_end "crash rc=${rc}, then $(outcome "$order" "$client")"
cfg_restore
order=ISO-11-GONE; client=cli-11b
case_head 11b имитация "$order" "paid ${PRICE}, killed before the send, the product leaves the config -> still delivered, tariff kept"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --crash-on-send)
cfg del "product_ids/${P_SOLO}"; cfg del "product_tariffs/${P_SOLO}"; cfg del "product_prices/${P_SOLO}"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "11b: product removed after the payment: rc 0, one key message (the stored key), SOLO row, delivered" \
    bash -c "[[ '$rc' == 137 && '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]] && grep -q '\[SOLO/' <<<'$(trace "$order" "$client")'"
check "11b: the key sent is the one issued before the crash" same_keys "$order" "$client"
case_end "$(outcome "$order" "$client")"
cfg_restore
order=ISO-11-HIST; client=cli-11c
case_head 11c имитация "$order" "paid ${PRICE} before a price change the daemon had not seen -> refused; the old price kept as history -> delivered"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
CHANGED_AT="$(python3 -c 'from datetime import datetime, timezone; print(datetime.now(timezone.utc).isoformat())')"
cfg set "product_prices/${P_SOLO}" '{"sum": "500", "currency": "RUB"}'
rc=$(deliver)
before "$(trace "$order" "$client")"
check "11c: new price only: rc 0, no key, refused sum_mismatch" \
    bash -c "[[ '$rc' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(refused_of "$order" "$client")' == sum_mismatch* ]]"
cfg set "product_prices/${P_SOLO}" "{\"sum\": \"500\", \"currency\": \"RUB\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"SOLO\"}]}"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "11c: the old price as history (until the change): rc 0, one key message, delivered" \
    bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
webhook ISO-11-HIST-LATE cli-11d "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc3=$(deliver)
check "11c: a payment of the OLD price made after the change is still refused" \
    bash -c "[[ '$rc3' == 0 && '$(rows_of ISO-11-HIST-LATE cli-11d)' == 0 && '$(refused_of ISO-11-HIST-LATE cli-11d)' == sum_mismatch* ]]"
cfg_restore
rc4=$(deliver)
check "11c: the price back to ${PRICE} (the doubt resolved by the curator): the late payment is delivered on the next run" \
    bash -c "[[ '$rc4' == 0 && '$(key_msgs ISO-11-HIST-LATE cli-11d)' == 1 && '$(delivered_of ISO-11-HIST-LATE cli-11d)' != absent ]]"
case_end "$(outcome "$order" "$client"); late old-price payment: refused while 500, then $(outcome ISO-11-HIST-LATE cli-11d)"

# ISO-12: SIGKILL right after ChatPlace accepted the key message (before delivered.json): the next run sends the key
# message AGAIN (at-least-once: ChatPlace has no idempotent send) -- the same key, never a second key
order=ISO-12-SENT; client=cli-12
case_head 12 имитация "$order" "killed right after the key message was accepted -> retry repeats the SAME key once, then the guide; one key row"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --crash-after 1)
before "$(trace "$order" "$client")"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "12: crash rc 137 after 1 accepted key message, not marked" \
    bash -c "[[ '$rc' == 137 ]]"
check "12: retry rc 0: 2 key messages with the same stored key, 1 guide message, one row, delivered" \
    bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 2 && '$(guide_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "12: both key messages carry the one stored key" same_keys "$order" "$client"
case_end "$(outcome "$order" "$client") guide=$(guide_msgs "$order" "$client")"
order=ISO-12-TIMEOUT; client=cli-12b
case_head 12b имитация "$order" "ChatPlace accepted the key message but the call failed (timeout) -> retry repeats the same key"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --error-after 1)
before "$(trace "$order" "$client")"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "12b: rc 0 both runs; 2 key messages, the same key, 1 guide, one row, delivered" \
    bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 2 && '$(guide_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "12b: the same stored key" same_keys "$order" "$client"
case_end "$(outcome "$order" "$client") guide=$(guide_msgs "$order" "$client")"

# ISO-13: the key went out, the guide message failed -> recovery without a second key
order=ISO-13-GUIDE; client=cli-13
case_head 13 имитация "$order" "key accepted, guide message failed -> not marked; retry: same key again + guide, no second key"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --fail-on 2)
before "$(trace "$order" "$client")"
check "13: first run rc 0, 1 key message, no guide, not marked" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(guide_msgs "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "13: retry rc 0: one key row, the same key (2 key messages), 1 guide, delivered" \
    bash -c "[[ '$rc2' == 0 && '$(rows_of "$order" "$client")' == 1 && '$(key_msgs "$order" "$client")' == 2 && '$(guide_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "13: the same stored key" same_keys "$order" "$client"
case_end "$(outcome "$order" "$client") guide=$(guide_msgs "$order" "$client")"
order=ISO-13-LOST; client=cli-13b
case_head 13b имитация "$order" "delivered.json lost after a delivery, the key is in keys.db -> the same key is sent again, no new key"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver); python3 "$H" forget "$SHOP" "$order"
before "$(trace "$order" "$client")"
rc2=$(deliver)
after "$(trace "$order" "$client")"
check "13b: rc 0 both; one key row, 2 key messages with the same key, delivered again" \
    bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(rows_of "$order" "$client")' == 1 && '$(key_msgs "$order" "$client")' == 2 && '$(delivered_of "$order" "$client")' != absent ]]"
check "13b: the same stored key" same_keys "$order" "$client"
case_end "$(outcome "$order" "$client")"

# ISO-14: a damaged refusals journal (structured garbage, a torn last line) does not stop a correct payment
order=ISO-14-OK; client=cli-14
case_head 14 имитация "$order" "refusals journal with a list as order, an object as reason, a non-object line and a torn last line -> the correct order is delivered, a new refusal still journaled"
{ printf '{"order": ["x"], "reason": {"a": 1}}\n[1, 2]\n"text"\n'; printf '{"order": "ISO-TORN", "reason": "sum_mis'; } >> "${SHOP}/azv-refused.jsonl"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-14-BAD cli-14b "$P_SOLO" --sum 1.00 --currency rub >/dev/null
rc=$(deliver)
after "$(trace "$order" "$client") || bad: $(trace ISO-14-BAD cli-14b)"
check "14: rc 0, the correct order got one key message and is marked" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "14: the new refusal is journaled as a whole line (sum_mismatch)" bash -c "[[ '$(refused_of ISO-14-BAD cli-14b)' == sum_mismatch* ]]"
case_end "$(outcome "$order" "$client"); bad: $(outcome ISO-14-BAD cli-14b)"

# ISO-15: a wrong-sum line and a right-sum line of one order, both orders -> refused until the conflict is resolved
for sub in "ISO-15-AB:1.00:${PRICE}.00" "ISO-15-BA:${PRICE}.00:1.00"; do
    IFS=: read -r order s1 s2 <<<"$sub"; client="cli-${order,,}"
    case_head "${order#ISO-}" имитация "$order" "lines with sum ${s1} then ${s2} -> no key, refused order_conflict"
    webhook "$order" "$client" "$P_SOLO" --sum "$s1" --currency rub >/dev/null
    webhook "$order" "$client" "$P_SOLO" --sum "$s2" --currency rub >/dev/null
    rc=$(deliver)
    after "$(trace "$order" "$client")"
    check "${order}: rc 0, no message, no key row, not marked" \
        bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent ]]"
    check "${order}: refused order_conflict (the disagreement itself, whatever the line order)" bash -c "[[ '$(refused_of "$order" "$client")' == order_conflict* ]]"
    case_end "$(outcome "$order" "$client")"
done

# ISO-16 (review of this round): a conflict stays refused when the older line leaves the lookback window; only the
# curator's resolution releases it, and a resolution must name a line that is there
order=ISO-16-AGED; c1=cli-16-a; c2=cli-16-b
case_head 16 имитация "$order" "client A two days ago, client B today -> order_conflict; A's journal ages out of the window -> still refused; resolution names B -> B gets the key"
python3 "$H" webhook "$SHOP" "${TDIR}/prodamus-test-secret" "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver)
check "16: both lines in the window: rc 0, refused order_conflict, nothing sent" \
    bash -c "[[ '$rc' == 0 && '$(refused_of "$order" "$c1")' == order_conflict* && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 ]]"
OLD="$(python3 -c 'from datetime import datetime, timedelta, timezone; print((datetime.now(timezone(timedelta(hours=3))) - timedelta(days=2)).strftime("%Y-%m-%d"))')"
AGED="$(python3 -c 'from datetime import datetime, timedelta, timezone; print((datetime.now(timezone(timedelta(hours=3))) - timedelta(days=30)).strftime("%Y-%m-%d"))')"
mv "${SHOP}/webhooks-${OLD}.jsonl" "${SHOP}/webhooks-${AGED}.jsonl"     # A's line is now out of the 3-day window
rc2=$(deliver)
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2")"
check "16: only B's line left in the window: still refused (order_conflict), B got nothing, no key row" \
    bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent ]]"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc3=$(deliver)
check "16: a resolution naming A, whose line is gone: still nothing to B" \
    bash -c "[[ '$rc3' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c2")' == 0 ]]"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${c2}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc4=$(deliver)
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2")"
check "16: the resolution names B: rc 0, B got one key, one row of B" \
    bash -c "[[ '$rc4' == 0 && '$(key_msgs "$order" "$c2")' == 1 && '$(rows_of "$order" "$c2")' == 1 ]] && grep -q 'client=${c2}/' <<<'$(trace "$order" "$c2")'"
case_end "A msgs=$(msgs_of "$order" "$c1"), B $(outcome "$order" "$c2")"
cfg_restore

# === Codex team r5: one canonical order id (H-R5-2), conflicts kept in keys.db (H-R5-3), the offer in effect at the
# payment decides price AND tariff (H-R5-4), a damaged journal line (M-R5-1), a malformed product id (M-R5-2) =======
ts_ago() { python3 -c 'import sys; from datetime import datetime, timedelta, timezone; print((datetime.now(timezone(timedelta(hours=3))) - timedelta(hours=float(sys.argv[1]))).isoformat())' "$1"; }
day_ago() { python3 -c 'import sys; from datetime import datetime, timedelta, timezone; print((datetime.now(timezone(timedelta(hours=3))) - timedelta(days=int(sys.argv[1]))).strftime("%Y-%m-%d"))' "$1"; }
age_out() {   # the journals of 2 and 3 days ago (a line written "2 days ago" just before MSK midnight is in the
              # day-3 file now) move out of the 3-day lookback window; only ISO-16/17/18 write such lines
    local d f
    for d in 2 3; do
        f="${SHOP}/webhooks-$(day_ago "$d").jsonl"
        if [[ -f "$f" ]]; then cat "$f" >> "${SHOP}/webhooks-$(day_ago 30).jsonl"; rm -f "$f"; fi
    done
}
conflicts_db() {   # <order> -> the order's row in keys.db order_conflicts, "-" when there is none
    python3 -c 'import sqlite3, sys
c = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
try:
    print(",".join(r[0] for r in c.execute("SELECT order_id FROM order_conflicts WHERE order_id = ?", (sys.argv[2],))) or "-")
except sqlite3.Error:
    print("-")' "${ACT}/keys.db" "$1"
}

# ISO-17: the same order as a JSON number and as a string, two clients, both line orders -> one order, order_conflict
for sub in "917001:num-first" "917002:str-first"; do
    IFS=: read -r order how <<<"$sub"; c1="cli-17-${order}-a"; c2="cli-17-${order}-b"
    case_head "17-${how}" имитация "$order" "order_id ${order} as a number and as a string (${how}), clients ${c1} / ${c2} -> order_conflict, no key; still refused after one line ages out"
    if [[ "$how" == num-first ]]; then
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --numeric-order --days-ago 2 >/dev/null
        webhook "$order" "$c2" "$P_TEAM" --sum "${PRICE}.00" --currency rub >/dev/null
    else
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
        webhook "$order" "$c2" "$P_TEAM" --sum "${PRICE}.00" --currency rub --numeric-order >/dev/null
    fi
    rc=$(deliver)
    after "${c1}: $(trace "$order" "$c1") || ${c2}: $(trace "$order" "$c2")"
    check "17-${how}: rc 0, no message to either client, no key row, not marked" \
        bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c1")' == 0 && '$(delivered_of "$order" "$c1")' == absent ]]"
    check "17-${how}: refused order_conflict under the one canonical id" bash -c "[[ '$(refused_of "$order" "$c1")' == order_conflict* ]]"
    age_out 2
    rc2=$(deliver)
    check "17-${how}: the older line left the window: rc 0, still nothing to either client, no key row" \
        bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c1")' == 0 ]]"
    check "17-${how}: refused because of the conflict kept in keys.db (one line left)" \
        bash -c "[[ '$(conflicts_db "$order")' == '$order' ]] && grep -q 'seen before' <<<'$(refused_of "$order" "$c2")'"
    case_end "$(outcome "$order" "$c1"); other client msgs=$(msgs_of "$order" "$c2")"
done
order=917003; client=cli-17-single
case_head 17s live-on-copy "$order" "one numeric order id, one client -> delivered once under the text id, no re-send on the next run"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --numeric-order >/dev/null
rc=$(deliver); rc2=$(deliver)
check "17s: rc 0 twice, one key message, one row, marked under the text id" \
    bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
case_end "$(outcome "$order" "$client")"

# ISO-18: ISO-16 with the journal record of the conflict lost: deleted, never written (the journal path is a
# directory), the conflict line damaged. Only the curator's resolution releases the order.
for how in deleted unwritable damaged; do
    order="ISO-18-${how^^}"; c1="cli-18-${how}-a"; c2="cli-18-${how}-b"
    case_head "18-${how}" имитация "$order" "conflict A (2 days ago) / B (today), the journal ${how}, A ages out -> still no key to B; the resolution names B -> B gets it"
    if [[ "$how" == unwritable ]]; then mv "${SHOP}/azv-refused.jsonl" "${TDIR}/journal.keep"; mkdir "${SHOP}/azv-refused.jsonl"; fi
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    rc=$(deliver)
    case "$how" in
        deleted) cp "${SHOP}/azv-refused.jsonl" "${TDIR}/journal.keep"; rm -f "${SHOP}/azv-refused.jsonl" ;;
        unwritable) rmdir "${SHOP}/azv-refused.jsonl"; mv "${TDIR}/journal.keep" "${SHOP}/azv-refused.jsonl" ;;
        damaged) python3 -c 'import sys
p, o = sys.argv[1], sys.argv[2]
lines = open(p, encoding="utf-8").read().splitlines()
open(p, "w", encoding="utf-8").write("".join((x[:25] if o in x else x) + "\n" for x in lines))' "${SHOP}/azv-refused.jsonl" "$order" ;;
    esac
    age_out 2
    rc2=$(deliver)
    after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
    check "18-${how}: rc 0 both runs; only B in the window: B got nothing, no key row, not marked" \
        bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent ]]"
    check "18-${how}: the conflict is kept in keys.db order_conflicts" test "$(conflicts_db "$order")" = "$order"
    cfg set "order_resolutions/${order}" "{\"client_id\": \"${c2}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
    rc3=$(deliver)
    check "18-${how}: the resolution names B: rc 0, B got one key, one row of B" \
        bash -c "[[ '$rc3' == 0 && '$(key_msgs "$order" "$c2")' == 1 && '$(rows_of "$order" "$c2")' == 1 ]]"
    if [[ "$how" == deleted ]]; then
        cat "${TDIR}/journal.keep" "${SHOP}/azv-refused.jsonl" > "${TDIR}/journal.join" 2>/dev/null || true
        mv "${TDIR}/journal.join" "${SHOP}/azv-refused.jsonl"
    fi
    case_end "A msgs=$(msgs_of "$order" "$c1"), B $(outcome "$order" "$c2")"
    cfg_restore
done

# ISO-19: the tariff changes between the payment and the first run -> the paid tariff (the offer in effect at the
# payment) is recorded and issued, not the current one; a payment after the change gets the new tariff
tariff_of_row() { trace "$1" "$2" | sed -n 's/.*keys.db rows=1 \[\([A-Z]*\)\/.*/\1/p'; }
for sub in "ISO-19-UP:${P_SOLO}:SOLO:TEAM:500" "ISO-19-SAME:${P_SOLO}:SOLO:TEAM:${PRICE}" "ISO-19-DOWN:${P_TEAM}:TEAM:SOLO:500"; do
    IFS=: read -r order prod was now newsum <<<"$sub"; client="cli-${order,,}"
    case_head "${order#ISO-}" имитация "$order" "paid ${PRICE} for ${was}; the product becomes ${now} at ${newsum} before the first run -> the ${was} key"
    webhook "$order" "$client" "$prod" --sum "${PRICE}.00" --currency rub >/dev/null
    CHANGED_AT="$(ts_ago 0)"
    cfg set "product_tariffs/${prod}" "\"${now}\""
    cfg set "product_prices/${prod}" "{\"sum\": \"${newsum}\", \"currency\": \"RUB\", \"from\": \"${CHANGED_AT}\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"${was}\"}]}"
    rc=$(deliver)
    after "$(trace "$order" "$client")"
    check "${order#ISO-}: rc 0, one key message, one ${was} row (the paid tariff), delivered" \
        bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(tariff_of_row "$order" "$client")' == '${was}' && '$(delivered_of "$order" "$client")' != absent ]]"
    nord="${order}-NEW"; ncli="${client}-new"
    webhook "$nord" "$ncli" "$prod" --sum "${newsum}.00" --currency rub >/dev/null
    rc2=$(deliver)
    check "${order#ISO-}: a payment of ${newsum} after the change -> the ${now} key" \
        bash -c "[[ '$rc2' == 0 && '$(key_msgs "$nord" "$ncli")' == 1 && '$(tariff_of_row "$nord" "$ncli")' == '${now}' ]]"
    case_end "$(outcome "$order" "$client") tariff=$(tariff_of_row "$order" "$client"); after the change: tariff=$(tariff_of_row "$nord" "$ncli")"
    cfg_restore
done

# ISO-20: several successive prices (300 until D1, 200 until D2, 500 since D2): only the price of the payment's period
order=ISO-20-OLD; client=cli-20
case_head 20 имитация "$order" "prices 300 -> 200 -> 500; 300 paid before D1 and 200 between D1 and D2 -> keys; 200 before D1, 500 before D2, 300 now -> refused"
D1="$(ts_ago 48)"; D2="$(ts_ago 24)"
cfg set "product_prices/${P_SOLO}" "{\"sum\": \"500\", \"currency\": \"RUB\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${D1}\", \"tariff\": \"SOLO\"}, {\"sum\": \"200\", \"currency\": \"RUB\", \"until\": \"${D2}\", \"tariff\": \"SOLO\"}]}"
webhook ISO-20-OLD cli-20 "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 60)" >/dev/null
webhook ISO-20-MID cli-20m "$P_SOLO" --sum 200.00 --currency rub --date "$(ts_ago 30)" >/dev/null
webhook ISO-20-EARLY200 cli-20e "$P_SOLO" --sum 200.00 --currency rub --date "$(ts_ago 60)" >/dev/null
webhook ISO-20-EARLY500 cli-20f "$P_SOLO" --sum 500.00 --currency rub --date "$(ts_ago 30)" >/dev/null
webhook ISO-20-LATE300 cli-20l "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 1)" >/dev/null
rc=$(deliver)
after "old: $(outcome ISO-20-OLD cli-20) | mid: $(outcome ISO-20-MID cli-20m) | 200 early: $(outcome ISO-20-EARLY200 cli-20e) | 500 early: $(outcome ISO-20-EARLY500 cli-20f) | 300 late: $(outcome ISO-20-LATE300 cli-20l)"
check "20: rc 0; 300 paid in the 300 period and 200 paid in the 200 period -> one key each" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs ISO-20-OLD cli-20)' == 1 && '$(key_msgs ISO-20-MID cli-20m)' == 1 ]]"
check "20: 200 paid in the 300 period -> no key, sum_mismatch" \
    bash -c "[[ '$(rows_of ISO-20-EARLY200 cli-20e)' == 0 && '$(refused_of ISO-20-EARLY200 cli-20e)' == sum_mismatch* ]]"
check "20: 500 (the current price) paid in the 200 period -> no key, sum_mismatch" \
    bash -c "[[ '$(rows_of ISO-20-EARLY500 cli-20f)' == 0 && '$(refused_of ISO-20-EARLY500 cli-20f)' == sum_mismatch* ]]"
check "20: 300 paid now (500 in effect) -> no key, sum_mismatch" \
    bash -c "[[ '$(rows_of ISO-20-LATE300 cli-20l)' == 0 && '$(refused_of ISO-20-LATE300 cli-20l)' == sum_mismatch* ]]"
case_end "old $(outcome ISO-20-OLD cli-20); mid $(outcome ISO-20-MID cli-20m); 200 early $(outcome ISO-20-EARLY200 cli-20e); 500 early $(outcome ISO-20-EARLY500 cli-20f)"
cfg_restore

# ISO-21: journal lines whose parse raises (deep nesting -> RecursionError; one under, one over the line cap) -> the
# correct independent order is delivered, the run does not stop
order=ISO-21-OK; client=cli-21
case_head 21 имитация "$order" "refusals journal with a 20000-deep (RecursionError) and a 100000-deep (over the cap) JSON line -> rc 0, the correct order gets its key"
python3 -c 'import sys; open(sys.argv[1], "a").write("[" * 20000 + "\n" + "[" * 100000 + "\n")' "${SHOP}/azv-refused.jsonl"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-21-BAD cli-21b "$P_SOLO" --sum 1.00 --currency rub >/dev/null
rc=$(deliver)
after "$(trace "$order" "$client") || bad: $(trace ISO-21-BAD cli-21b)"
check "21: rc 0, the correct order got one key message and is marked" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "21: the wrong-sum order is still refused (sum_mismatch journaled)" \
    bash -c "[[ '$(rows_of ISO-21-BAD cli-21b)' == 0 && '$(refused_of ISO-21-BAD cli-21b)' == sum_mismatch* ]]"
case_end "$(outcome "$order" "$client"); bad: $(outcome ISO-21-BAD cli-21b)"

# ISO-22: signed lines with a product id / client id that is not a string, next to an independent correct order
order=ISO-22-OK; client=cli-22
case_head 22 имитация "$order" "lines with product [\"x\"], product {\"a\":1}, client [\"c\"]; an AZV order with such a line -> that order refused and kept; the correct order gets its key"
webhook ISO-22-BADP cli-22p x --raw-product '["x"]' --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-22-BADO cli-22o x --raw-product '{"a": 1}' --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-22-BADC cli-22c "$P_SOLO" --raw-client '["c"]' --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-22-MIX cli-22m "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook ISO-22-MIX cli-22n x --raw-product '["x"]' --sum "${PRICE}.00" --currency rub >/dev/null
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver)
after "$(trace "$order" "$client") || mix: $(trace ISO-22-MIX cli-22m)"
check "22: rc 0, the correct order got one key message and is marked" \
    bash -c "[[ '$rc' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
check "22: no key for the malformed lines (product list / object, client list)" \
    bash -c "[[ '$(rows_of ISO-22-BADP cli-22p)' == 0 && '$(rows_of ISO-22-BADO cli-22o)' == 0 && '$(rows_of ISO-22-BADC cli-22c)' == 0 ]]"
check "22: an AZV order with a malformed second line -> no key, refused order_conflict, kept in order_conflicts" \
    bash -c "[[ '$(rows_of ISO-22-MIX cli-22m)' == 0 && '$(msgs_of ISO-22-MIX cli-22m)' == 0 && '$(refused_of ISO-22-MIX cli-22m)' == order_conflict* && '$(conflicts_db ISO-22-MIX)' == ISO-22-MIX ]]"
check "22: an AZV order whose only line has a client list -> refused order_conflict, kept in order_conflicts" \
    bash -c "[[ '$(refused_of ISO-22-BADC cli-22c)' == order_conflict* && '$(conflicts_db ISO-22-BADC)' == ISO-22-BADC ]]"
case_end "$(outcome "$order" "$client"); mix: $(outcome ISO-22-MIX cli-22m)"

# === Codex team r6: one stable order id across runs (H-R6-2), a conflict seen while keys.db fails is not lost
# (H-R6-3), the offer of each duplicate line, not the first line's, decides (H-R6-4) ================================
mark_shift() { python3 "$H" mark-shift "$ACT" "$1"; }   # time passing for the scan mark, as age_out does for journals
rows_sum() { echo $(( $(rows_of "$1" "$3") + $(rows_of "$2" "$3") )); }

# ISO-23: "00923042" delivered, its line leaves the window, then the same payment arrives as 923042 -> no second key;
# the same with another client on the second spelling -> nothing to that client
for sub in "23-same:00923042:923042:cli-23:cli-23" "23-other:00923043:923043:cli-23b-a:cli-23b-b"; do
    IFS=: read -r cid o0 o c1 c2 <<<"$sub"
    case_head "$cid" имитация "$o" "\"${o0}\" (client ${c1}) delivered, its line ages out; ${o} (client ${c2}) arrives -> no second key"
    webhook "$o0" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
    rc=$(deliver)
    age_out 2
    webhook "$o" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub --numeric-order >/dev/null
    rc2=$(deliver)
    after "${o0}: $(trace "$o0" "$c1") || ${o}: $(trace "$o" "$c2")"
    if [[ "$c1" == "$c2" ]]; then
        check "${cid}: rc 0 twice, one key message in the client's chat, one key row over both spellings" \
            bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(key_msgs "$o" "$c1")' == 1 && '$(rows_sum "$o0" "$o" "$c1")' == 1 ]]"
    else
        check "${cid}: rc 0 twice, ${c1} got one key, ${c2} got nothing, one key row over both spellings" \
            bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(key_msgs "$o" "$c1")' == 1 && '$(msgs_of "$o" "$c2")' == 0 && '$(rows_sum "$o0" "$o" "$c1")' == 1 ]]"
    fi
    case_end "${c1} key_msgs=$(key_msgs "$o" "$c1"), ${c2} msgs=$(msgs_of "$o" "$c2"), rows=$(rows_sum "$o0" "$o" "$c1")"
done

# ISO-24: A/B conflict while keys.db order_conflicts cannot be read; then A leaves the window -> B stays refused
order=ISO-24-READ; c1=cli-24-a; c2=cli-24-b
case_head 24 имитация "$order" "A (2 days ago) / B (today), the conflict store unreadable in that run; A ages out -> B still gets nothing"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --fail-conflict-read)
check "24: the run with the unreadable store: rc 0, nothing sent, the current conflict is kept in keys.db anyway" \
    bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(conflicts_db "$order")' == '$order' ]]"
age_out 2; mark_shift 28
rc2=$(deliver)
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
check "24: only B in the window: rc 0, B got nothing, no key row, not marked" \
    bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent ]]"
case_end "A msgs=$(msgs_of "$order" "$c1"), B $(outcome "$order" "$c2")"

# ISO-25: A/B conflict, writing it to keys.db fails and the refusals journal is unavailable; A leaves the window ->
# the next run rescans the interval since the last complete scan, finds A next to B, B stays refused
order=ISO-25-WRITE; c1=cli-25-a; c2=cli-25-b
case_head 25 имитация "$order" "A (2 days ago) / B (today), the conflict write fails, the journal is a directory; A ages out -> B still gets nothing"
mv "${SHOP}/azv-refused.jsonl" "${TDIR}/journal25.keep"; mkdir "${SHOP}/azv-refused.jsonl"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --fail-conflict-write)
rmdir "${SHOP}/azv-refused.jsonl"; mv "${TDIR}/journal25.keep" "${SHOP}/azv-refused.jsonl"
check "25: the run with the failed write: rc 0, nothing sent, no conflict row, no journal line" \
    bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(conflicts_db "$order")' == - && '$(refused_of "$order" "$c2")' == - ]]"
age_out 2; mark_shift 28
rc2=$(deliver)
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
check "25: only B in the normal window: rc 0, B got nothing, no key row, not marked; the conflict is now in keys.db" \
    bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(rows_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(conflicts_db "$order")' == '$order' ]]"
case_end "A msgs=$(msgs_of "$order" "$c1"), B $(outcome "$order" "$c2")"

# ISO-26: one order, identical lines (client, product, 300 RUB) dated on both sides of a SOLO -> TEAM change at the
# same price, both line orders -> the same safe result: no key, order_conflict; a resolution naming the tariff decides
for sub in "ISO-26-AB:30:1" "ISO-26-BA:1:30"; do
    IFS=: read -r order h1 h2 <<<"$sub"; client="cli-${order,,}"
    case_head "${order#ISO-}" имитация "$order" "lines paid ${h1} h and ${h2} h ago, the product SOLO -> TEAM 24 h ago at ${PRICE} -> no key, order_conflict; resolution with tariff TEAM -> one TEAM key"
    CHANGED_AT="$(ts_ago 24)"
    cfg set "product_tariffs/${P_SOLO}" '"TEAM"'
    cfg set "product_prices/${P_SOLO}" "{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"from\": \"${CHANGED_AT}\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"SOLO\"}]}"
    webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago "$h1")" >/dev/null
    webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago "$h2")" >/dev/null
    rc=$(deliver)
    after "$(trace "$order" "$client")"
    check "${order#ISO-}: rc 0, no message, no key row, not marked, refused order_conflict" \
        bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 && '$(delivered_of "$order" "$client")' == absent && '$(refused_of "$order" "$client")' == order_conflict* ]]"
    cfg set "order_resolutions/${order}" "{\"client_id\": \"${client}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
    rc2=$(deliver)
    check "${order#ISO-}: a resolution without a tariff cannot tell the lines apart: still no key" \
        bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$client")' == 0 && '$(rows_of "$order" "$client")' == 0 ]]"
    cfg set "order_resolutions/${order}/tariff" '"TEAM"'
    rc3=$(deliver)
    check "${order#ISO-}: the resolution names TEAM: rc 0, one key message, one TEAM row" \
        bash -c "[[ '$rc3' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(tariff_of_row "$order" "$client")' == TEAM ]]"
    case_end "$(outcome "$order" "$client") tariff=$(tariff_of_row "$order" "$client")"
    cfg_restore
done

# === Codex team r7: a rescan that cannot read its journals or ran wider than the mark keeps the conflict (H-R7-2); a
# conflict whose lines bought different tariffs keeps needing a tariff in the resolution after a line aged out (H-R7-3)
age_to() {   # <days>: the journals of 2 and 3 days ago move into the journal of <days> days ago; prints that file
    local d f t="${SHOP}/webhooks-$(day_ago "$1").jsonl"
    for d in 2 3; do
        f="${SHOP}/webhooks-$(day_ago "$d").jsonl"
        if [[ -f "$f" ]]; then cat "$f" >> "$t"; rm -f "$f"; fi
    done
    echo "$t"
}
journal_off() { mv "${SHOP}/azv-refused.jsonl" "${TDIR}/journal.keep"; mkdir "${SHOP}/azv-refused.jsonl"; }
journal_on() { rmdir "${SHOP}/azv-refused.jsonl"; mv "${TDIR}/journal.keep" "${SHOP}/azv-refused.jsonl"; }
nd() {   # <order> <client> <rc> -> "yes" when rc 0, nothing in the chat, no key row, not marked
    if [[ "$3" == 0 && "$(msgs_of "$1" "$2")" == 0 && "$(rows_of "$1" "$2")" == 0 && "$(delivered_of "$1" "$2")" == absent ]]; then
        echo yes
    else
        echo no
    fi
}

# ISO-27: ISO-25 (the conflict write fails, the journal unavailable), A ages out; in the rescan A's old journal cannot
# be read -> B gets nothing and the rescan interval stays; A readable again -> the conflict is found and kept
order=ISO-27-LOCKED; c1=cli-27-a; c2=cli-27-b
case_head 27 имитация "$order" "ISO-25, then A's journal (outside the window, inside the rescan) unreadable -> B gets nothing; readable again -> conflict kept"
journal_off
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 2 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --fail-conflict-write)
journal_on
check "27: the run with the failed write: rc 0, nothing sent, no conflict row" \
    bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(conflicts_db "$order")' == - ]]"
J27=$(age_to 20); mark_shift 28
chmod 000 "$J27"
rc2=$(deliver)
chmod 600 "$J27"
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
check "27: A's journal unreadable in the rescan: rc 0, B got nothing, no key row, not marked, refused conflict_state_unknown" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(refused_of "$order" "$c2")' == conflict_state_unknown* ]]"
rc3=$(deliver)
check "27: A readable again, the rescan interval was kept: B still nothing, the conflict is now in keys.db" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc3")' == yes && '$(conflicts_db "$order")' == '$order' ]]"
case_end "A msgs=$(msgs_of "$order" "$c1"), B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order")"

# ISO-28: A's journal inside the window is unreadable, B is readable -> no automatic delivery on partial data
order=ISO-28-INWIN; c1=cli-28-a; c2=cli-28-b
case_head 28 имитация "$order" "A (1 day ago, its journal unreadable) / B (today) -> B gets nothing; readable again -> order_conflict, kept"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 1 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
J28="${SHOP}/webhooks-$(day_ago 1).jsonl"
chmod 000 "$J28"
rc=$(deliver)
chmod 600 "$J28"
after "B: $(trace "$order" "$c2")"
check "28: yesterday's journal unreadable: rc 0, B got nothing, no key row, not marked, refused conflict_state_unknown" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc")' == yes && '$(refused_of "$order" "$c2")' == conflict_state_unknown* ]]"
rc2=$(deliver)
check "28: readable again: B still nothing, refused order_conflict, kept in keys.db" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(refused_of "$order" "$c2")' == order_conflict* && '$(conflicts_db "$order")' == '$order' ]]"
case_end "B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order")"

# ISO-29: a complete run with lookback 1, then a manual run with lookback 10 finds A (7 days ago) next to B and fails
# to write the conflict (the journal unavailable), then the regular run with lookback 1 -> the conflict is not lost
order=ISO-29-WIDE; c1=cli-29-a; c2=cli-29-b
case_head 29 имитация "$order" "lookback 1 ok -> lookback 10 finds A (7 days ago) / B, the write fails -> lookback 1: B gets nothing, conflict kept"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 7 >/dev/null
rc=$(deliver --lookback-days 1)
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
journal_off
rc2=$(deliver --lookback-days 10 --fail-conflict-write)
journal_on
check "29: the narrow run and the failing wide run: rc 0 twice, nothing sent, no conflict row" \
    bash -c "[[ '$rc' == 0 && '$rc2' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(conflicts_db "$order")' == - ]]"
rc3=$(deliver --lookback-days 1)
after "A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
check "29: the regular run with lookback 1: B got nothing, no key row, not marked, the conflict is now in keys.db" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc3")' == yes && '$(conflicts_db "$order")' == '$order' ]]"
case_end "B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order")"

# ISO-30/31: ISO-26 (one client, 300 RUB, lines on both sides of a tariff change), the curator's resolution without a
# tariff; then the line of one tariff leaves every window -> the resolution is still not enough; a tariff the line
# left cannot confirm -> no key; the tariff of the line left -> one key of that tariff. Both directions of the change.
for sub in "ISO-30-AGE:SOLO:TEAM" "ISO-31-AGE:TEAM:SOLO"; do
    IFS=: read -r order was now <<<"$sub"; client="cli-${order,,}"
    case_head "${order#ISO-}" имитация "$order" "${was} line (50 h ago) / ${now} line (1 h ago), resolution without a tariff; the ${was} line ages out -> still no key; tariff ${was} -> no key; tariff ${now} -> one ${now} key"
    CHANGED_AT="$(ts_ago 24)"
    cfg set "product_tariffs/${P_SOLO}" "\"${now}\""
    cfg set "product_prices/${P_SOLO}" "{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"from\": \"${CHANGED_AT}\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"${was}\"}]}"
    webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 50)" --days-ago 2 >/dev/null
    webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 1)" >/dev/null
    rc=$(deliver)
    check "${order#ISO-}: both lines seen: rc 0, no key, refused order_conflict" \
        bash -c "[[ '$(nd "$order" "$client" "$rc")' == yes && '$(refused_of "$order" "$client")' == order_conflict* ]]"
    cfg set "order_resolutions/${order}" "{\"client_id\": \"${client}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
    rc2=$(deliver)
    check "${order#ISO-}: the resolution without a tariff, both lines seen: still no key" \
        test "$(nd "$order" "$client" "$rc2")" = yes
    age_to 40 >/dev/null
    rc3=$(deliver)
    after "$(trace "$order" "$client")"
    check "${order#ISO-}: the ${was} line out of every window, the resolution unchanged: rc 0, no key, not marked" \
        test "$(nd "$order" "$client" "$rc3")" = yes
    cfg set "order_resolutions/${order}/tariff" "\"${was}\""
    rc4=$(deliver)
    check "${order#ISO-}: the resolution names ${was}, which the line left cannot confirm: still no key" \
        test "$(nd "$order" "$client" "$rc4")" = yes
    cfg set "order_resolutions/${order}/tariff" "\"${now}\""
    rc5=$(deliver)
    check "${order#ISO-}: the resolution names ${now}: rc 0, one key message, one ${now} row" \
        bash -c "[[ '$rc5' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(tariff_of_row "$order" "$client")' == '$now' ]]"
    case_end "$(outcome "$order" "$client") tariff=$(tariff_of_row "$order" "$client")"
    cfg_restore
done

# === Codex team r8: a run whose wider window cannot be noted delivers no AZV order (H-R8-1); a first or migration
# survey that found a conflict and failed to write it keeps its whole range required until it completes (H-R8-2) ======
mark_clear() { python3 "$H" mark-clear "$ACT"; }
mark_stale() { python3 "$H" mark-stale "$ACT" "$1"; }
PENDING="${SHOP}/azv-scan-pending.json"
tariffs_db() {   # <order> -> how many keys.db conflict_tariffs rows the order has (0 when none / no table)
    python3 -c 'import sqlite3, sys
c = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
try:
    print(c.execute("SELECT COUNT(*) FROM conflict_tariffs WHERE order_id = ?", (sys.argv[2],)).fetchone()[0])
except sqlite3.Error:
    print(0)' "${ACT}/keys.db" "$1"
}
pending_from() {   # the "from" the pending scan note holds on disk: a day, "null" (full survey), "-" (no note)
    python3 -c 'import json, sys
try:
    got = json.load(open(sys.argv[1]))
except FileNotFoundError:
    print("-"); sys.exit(0)
print("null" if got.get("from") is None else got["from"])' "$PENDING"
}

# ISO-33: mark of 1 day -> a 10-day run whose mark write fails (a: only the mark; b: the mark and the conflict, the
# journal off) -> A (6 days ago) / B (today) and a clean order C (today) get nothing, diagnosed; the next normal run:
# B nothing, the conflict kept; C (a) gets its key
for sub in "33a:mark" "33b:mark+conflict"; do
    IFS=: read -r cid what <<<"$sub"; order="ISO-${cid^^}-UNNOTED"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"
    case_head "$cid" имитация "$order" "lookback 1 ok -> lookback 10, the ${what} write fails -> B and the clean ${order}-C get nothing; next lookback 1: B nothing, conflict kept"
    rc0=$(deliver --lookback-days 1)
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 6 >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    if [[ "$cid" == 33a ]]; then
        rc=$(deliver --lookback-days 10 --fail-mark-write)
    else
        journal_off; rc=$(deliver --lookback-days 10 --fail-mark-write --fail-conflict-write); journal_on
    fi
    diag=no; grep -q 'проверка конфликтов неполная.*--lookback-days 10' "${TDIR}/last-deliver.log" && diag=yes
    check "${cid}: the wide run: rc 0, B and C: no message, no key row, not marked; incomplete scan diagnosed" \
        bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$diag' == yes ]]"
    if [[ "$cid" == 33a ]]; then
        check "33a: the whole 10-day window was read: B refused order_conflict (kept), C refused conflict_state_unknown" \
            bash -c "[[ '$(refused_of "$order" "$c2")' == order_conflict* && '$(conflicts_db "$order")' == '$order' && '$(refused_of "${order}-C" "$c3")' == conflict_state_unknown* ]]"
    fi
    rc2=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order")"
    check "${cid}: the next normal run: B nothing, the conflict in keys.db; C got one key message" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"
done

# ISO-34 / ISO-35: no mark (a fresh survey) / a mark of the version before r7 (stale); A (N days ago) / B (today), the
# conflict write fails, the journal off; then A's journal unreadable -> B gets nothing; readable -> the conflict kept
for sub in "34:none:5" "35:stale:8"; do
    IFS=: read -r cid mk days <<<"$sub"; order="ISO-${cid}-SURVEY"; c1="cli-${cid}-a"; c2="cli-${cid}-b"
    case_head "$cid" имитация "$order" "mark ${mk}, A (${days} days ago) / B, the conflict write fails -> A's journal unreadable: B gets nothing; readable: conflict kept"
    if [[ "$mk" == none ]]; then mark_clear; else mark_stale 1; fi
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago "$days" >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    journal_off; rc=$(deliver --fail-conflict-write); journal_on
    check "${cid}: the survey with the failed write: rc 0, B got nothing, no conflict row" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc")' == yes && '$(conflicts_db "$order")' == - ]]"
    JA="${SHOP}/webhooks-$(day_ago "$days").jsonl"
    chmod 000 "$JA"; rc2=$(deliver); chmod 600 "$JA"
    after "B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order")"
    check "${cid}: A's journal unreadable: rc 0, B nothing, no key row, not marked, refused conflict_state_unknown" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(refused_of "$order" "$c2")' == conflict_state_unknown* ]]"
    rc3=$(deliver)
    check "${cid}: A readable again: B nothing, the conflict now in keys.db, the pending scan note cleared" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc3")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' ]]"
    case_end "B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order")"
done

# ISO-36: no mark; one client, 300 RUB, lines on both sides of a SOLO -> TEAM change (A in a journal 9 days old), the
# curator's resolution without a tariff; the conflict row is written, only its tariffs fail; A's journal unreadable ->
# no key; readable -> tariffs kept; A out of the window -> the resolution without a tariff is still not enough
order=ISO-36-TARIFF; client=cli-iso-36
case_head 36 имитация "$order" "SOLO line (50 h ago, journal of 9 days ago) / TEAM line, tariffs write fails -> A unreadable: no key; readable: kept; A outside the window: still name the tariff; tariff TEAM -> one TEAM key"
mark_clear
CHANGED_AT="$(ts_ago 24)"
cfg set "product_tariffs/${P_SOLO}" '"TEAM"'
cfg set "product_prices/${P_SOLO}" "{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"from\": \"${CHANGED_AT}\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"SOLO\"}]}"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${client}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 50)" --days-ago 9 >/dev/null
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$(ts_ago 1)" >/dev/null
rc=$(deliver --fail-tariff-write)
check "36: the survey: rc 0, no key, the conflict row written, its tariffs not (no conflict_tariffs row)" \
    bash -c "[[ '$(nd "$order" "$client" "$rc")' == yes && '$(conflicts_db "$order")' == '$order' && '$(tariffs_db "$order")' == 0 ]]"
JA="${SHOP}/webhooks-$(day_ago 9).jsonl"
chmod 000 "$JA"; rc2=$(deliver); chmod 600 "$JA"
after "$(trace "$order" "$client")"
check "36: A's journal unreadable, the resolution without a tariff: rc 0, no key, not marked, conflict_state_unknown" \
    bash -c "[[ '$(nd "$order" "$client" "$rc2")' == yes && '$(refused_of "$order" "$client")' == conflict_state_unknown* ]]"
rc3=$(deliver)
check "36: A readable: still no key, the pending scan note cleared, the conflict_tariffs rows written" \
    bash -c "[[ '$(nd "$order" "$client" "$rc3")' == yes && ! -e '$PENDING' && '$(tariffs_db "$order")' -gt 0 ]]"
rc4=$(deliver)
check "36: A outside the window and the mark: the kept tariffs still demand one: no key, 'name the tariff'" \
    bash -c "[[ '$(nd "$order" "$client" "$rc4")' == yes && '$(refused_of "$order" "$client")' == *'name the tariff'* ]]"
cfg set "order_resolutions/${order}/tariff" '"TEAM"'
rc5=$(deliver)
check "36: the resolution names TEAM: rc 0, one key message, one TEAM row" \
    bash -c "[[ '$rc5' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(tariff_of_row "$order" "$client")' == TEAM ]]"
case_end "$(outcome "$order" "$client") tariff=$(tariff_of_row "$order" "$client")"
cfg_restore

# === Codex team r9 H-R9-1: a pending note that cannot be read is UNKNOWN (never a reliable full survey): a full survey
# is noted durably before the run reads past the mark, and an unknown re-read never proves a wide enough note =========
# setup of both: A (7 days ago, outside every window), a complete 1-day run (mark 1 day), then a 2-day run with
# keys.db unreadable notes a narrow pending range (from = 2 days ago) on disk; then B (today), same order, client B
narrow_pending() {   # <order> <client A> -> "rc0 rc1 from" of the setup
    # r16: no owed plain range of an earlier case (its admission would widen the range the 2-day run notes)
    rm -f "${SHOP}/plain-owed.json"
    webhook "$1" "$2" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 7 >/dev/null
    local r0 r1; r0=$(deliver --lookback-days 1); r1=$(deliver --lookback-days 2 --fail-conflict-read)
    echo "$r0 $r1 $(pending_from)"
}

# ISO-37: the narrow note -> a normal 1-day run with EIO on every read of the note finds A/B (old conflict), the
# conflict write and the refusals journal fail -> the note reads again -> the normal 1-day run: B nothing, kept
order=ISO-37-EIO; c1=cli-37-a; c2=cli-37-b
case_head 37 имитация "$order" "narrow pending (2 days) -> lookback 1 with the note unreadable (EIO) finds A (7 days ago) / B, conflict write + journal fail -> note readable, lookback 1: B gets nothing, conflict kept"
setup=$(narrow_pending "$order" "$c1")
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
journal_off; rc=$(deliver --lookback-days 1 --fail-pending-read all --fail-conflict-write); journal_on
from_after=$(pending_from)
check "37: setup: the 1-day run and the keys.db-unreadable 2-day run rc 0, the note on disk from=$(day_ago 2)" \
    test "$setup" = "0 0 $(day_ago 2)"
check "37: the note unreadable: rc 0, B nothing, no conflict row; the note on disk is now a full survey (from=null)" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc")' == yes && '$(conflicts_db "$order")' == - && '$from_after' == null ]]"
rc2=$(deliver --lookback-days 1)
after "B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
check "37: the note readable, the normal 1-day run: B nothing, the conflict now in keys.db, the note cleared" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' ]]"
case_end "B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order"), note after EIO run=${from_after}"

# ISO-38: the narrow note -> a 10-day run (mark write fails) whose widening re-read of the note raises EIO (the first
# read of the run succeeds), conflict write + journal fail -> the file on disk must hold a full survey, not the
# 2-day range -> the normal 1-day run: B nothing, the conflict kept
order=ISO-38-NOTE; c1=cli-38-a; c2=cli-38-b
case_head 38 имитация "$order" "narrow pending (2 days) -> lookback 10, the note's re-read while widening raises EIO, mark + conflict write + journal fail -> note on disk full survey; lookback 1: B gets nothing, conflict kept"
setup=$(narrow_pending "$order" "$c1")
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
journal_off
rc=$(deliver --lookback-days 10 --fail-pending-read 2 --fail-mark-write --fail-conflict-write)
journal_on
from_after=$(pending_from)
check "38: setup: rc 0 twice, the note on disk from=$(day_ago 2)" test "$setup" = "0 0 $(day_ago 2)"
check "38: the widening re-read failed: rc 0, B nothing, no conflict row; the file on disk is a full survey (from=null)" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc")' == yes && '$(conflicts_db "$order")' == - && '$from_after' == null ]]"
rc2=$(deliver --lookback-days 1)
after "B: $(trace "$order" "$c2") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
check "38: the normal 1-day run: B nothing, the conflict now in keys.db, the note cleared" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' ]]"
case_end "B $(outcome "$order" "$c2"), order_conflicts=$(conflicts_db "$order"), note after the wide run=${from_after}"

# === Codex team r10 (H-R10-1, H-R10-2): the range a scan really reads is noted before it reads (also when the mark
# write fails and the read goes back from an OLD mark), and a state dir that cannot be listed never finishes a survey
mark_raw() {   # the keys.db conflict scan mark as stored ("-" when there is none)
    python3 -c 'import sqlite3, sys
c = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
try:
    row = c.execute("SELECT value FROM meta WHERE name = ?", ("conflict_scan_mark",)).fetchone()
except sqlite3.Error:
    row = None
print(row[0] if row and row[0] else "-")' "${ACT}/keys.db"
}
covers() {   # <from> <day> -> yes when the pending note from (a day or "null") reaches back to <day>
    if [[ "$1" == null ]] || [[ "$1" != - && ! "$1" > "$2" ]]; then echo yes; else echo no; fi
}

# ISO-39: a complete 1-day run, the mark then 5 days old (lookback 1); A (12 days ago) / B (today) and a clean C; a
# manual 10-day run reads back from the OLD mark (D-15) while the mark, the conflict write and the refusals journal
# fail -> the note on disk must reach D-15; the normal 1-day run: B nothing, the conflict kept, C its key
order=ISO-39-OLDMARK; c1=cli-39-a; c2=cli-39-b; c3=cli-39-c
case_head 39 имитация "$order" "mark 5 days old (lookback 1), A (12 days ago) / B, lookback 10 with mark + conflict write + journal failing -> note reaches D-15; lookback 1: B gets nothing, conflict kept, clean C its key"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 12 >/dev/null
rc0=$(deliver --lookback-days 1)
mark_shift 5
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
journal_off; rc=$(deliver --lookback-days 10 --fail-mark-write --fail-conflict-write); journal_on
from_after=$(pending_from)
check "39: the wide run: rc 0, B and C nothing, no conflict row; the note on disk reaches D-15 (from=${from_after})" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$(conflicts_db "$order")' == - && '$(covers "$from_after" "$(day_ago 15)")' == yes ]]"
rc2=$(deliver --lookback-days 1)
after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
check "39: the normal 1-day run: B nothing, the conflict now in keys.db, the note cleared; C got one key message" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order"), note after the wide run=${from_after}"

# ISO-40: a complete 1-day run (a current narrow mark), the migration stamp gone (a state dir of an older version);
# A (8 days ago) / B (today) and a clean C; listing the state dir fails while every file of a known name works
# (a: the listing raises PermissionError, injected; b: the dir loses its read right, write + search stay) -> no survey
# finished: the full survey stays noted, no stamp, the mark unmoved, B and C nothing; listable again -> B nothing, the
# conflict kept, the note cleared, the stamp written, C its key
for cid in 40a 40b; do
    order="ISO-${cid^^}-LIST"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"
    case_head "$cid" имитация "$order" "no stamp, current 1-day mark, A (8 days ago) / B, the state dir cannot be listed (${cid}) -> full survey stays noted, no stamp, mark unmoved, nothing sent; listable -> B nothing, conflict kept, C its key"
    rc0=$(deliver --lookback-days 1)
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    rm -f "${SHOP}/azv-scan-scheme.json"
    mark0=$(mark_raw)
    if [[ "$cid" == 40a ]]; then
        rc=$(deliver --lookback-days 1 --fail-state-list)
    else
        shop_mode=$(stat -c %a "$SHOP"); chmod 0300 "$SHOP"; rc=$(deliver --lookback-days 1); chmod "$shop_mode" "$SHOP"
    fi
    from_after=$(pending_from); mark1=$(mark_raw)
    check "${cid}: the state dir unlistable: rc 0, B and C nothing; the note is a full survey (from=${from_after}), no stamp, the mark unmoved" \
        bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$from_after' == null && ! -e '${SHOP}/azv-scan-scheme.json' && '$mark1' == '$mark0' ]]"
    rc2=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
    check "${cid}: listable again, the normal run: B nothing, the conflict in keys.db, the note cleared, the stamp written; C one key" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && -e '${SHOP}/azv-scan-scheme.json' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"
done

# === Codex team r11 (#2068 r12): the class «an I/O failure anywhere on the conflict-state path loses a found conflict
# or lets an AZV key go out in that run» -- the gate after the last state I/O, one config snapshot per run, survey gaps
P_PLAIN=019e12ea-2ca7-735c-83ce-1642eb0d2ff4   # a DELIVER_MAP product of the daemon: a plain (non-AZV) order

# ISO-41a/41b (H-R11-1): two clean AZV orders Y, Z, a conflicting X (two clients), a plain W; the 1st / 2nd purchase
# record of the run fails with sqlite's «disk I/O error» -> no AZV key at all in that run, W delivered, X kept; the next
# run: Y and Z one key each
for cid in 41a 41b; do
    if [[ "$cid" == 41a ]]; then n=1; else n=2; fi
    order="ISO-${cid^^}-REC"; cx1="cli-${cid}-x1"; cx2="cli-${cid}-x2"; cy="cli-${cid}-y"; cz="cli-${cid}-z"; cw="cli-${cid}-w"
    case_head "$cid" имитация "$order" "clean AZV Y and Z, conflicting X, plain W; purchase record #${n} fails (sqlite disk I/O error) -> no AZV key at all, W delivered, X kept; next run: Y and Z one key each"
    rc0=$(deliver --lookback-days 1)
    webhook "${order}-X" "$cx1" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-X" "$cx2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-Y" "$cy" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-Z" "$cz" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-W" "$cw" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    rc=$(deliver --lookback-days 1 --fail-purchase-write "$n")
    after "fault run: Y: $(trace "${order}-Y" "$cy") || Z: $(trace "${order}-Z" "$cz") || W: $(trace "${order}-W" "$cw")"
    check "${cid}: purchase record #${n} fails: rc 0, Y, Z and X nothing; the plain W got its message; X kept in keys.db" \
        bash -c "[[ '$rc0' == 0 && '$(nd "${order}-Y" "$cy" "$rc")' == yes && '$(nd "${order}-Z" "$cz" "$rc")' == yes && '$(nd "${order}-X" "$cx2" "$rc")' == yes && '$(msgs_of "${order}-W" "$cw")' == 1 && '$(conflicts_db "${order}-X")' == '${order}-X' ]]"
    rc2=$(deliver --lookback-days 1)
    check "${cid}: the next run: Y and Z one key message each, X nothing, W not sent again" \
        bash -c "[[ '$rc2' == 0 && '$(key_msgs "${order}-Y" "$cy")' == 1 && '$(key_msgs "${order}-Z" "$cz")' == 1 && '$(nd "${order}-X" "$cx1" "$rc2")' == yes && '$(nd "${order}-X" "$cx2" "$rc2")' == yes && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    case_end "Y $(outcome "${order}-Y" "$cy"), Z $(outcome "${order}-Z" "$cz"), W msgs=$(msgs_of "${order}-W" "$cw")"
done

# ISO-41c (the brief's scandir case; Codex team r11 section 5 / M-R11-1 line 587): the migration (stamp gone), a current
# narrow mark, A (8 days ago) / B and a clean C; listing the state dir yields 3 entries, then the next step raises EIO
# -> the partial listing is never used: full survey stays noted, no stamp, mark unmoved, nothing sent; listable -> B
# nothing, conflict kept, C its key
order="ISO-41C-LIST"; c1="cli-41c-a"; c2="cli-41c-b"; c3="cli-41c-c"
case_head 41c имитация "$order" "no stamp, current mark, A (8 days ago) / B, listing fails after 3 entries -> full survey stays noted, no stamp, mark unmoved, nothing sent; listable -> B nothing, conflict kept, C its key"
rc0=$(deliver --lookback-days 1)
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rm -f "${SHOP}/azv-scan-scheme.json"
mark0=$(mark_raw)
rc=$(deliver --lookback-days 1 --fail-state-list-after 3)
from_after=$(pending_from); mark1=$(mark_raw)
check "41c: the listing fails after 3 entries: rc 0, B and C nothing; the note a full survey (from=${from_after}), no stamp, the mark unmoved" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$from_after' == null && ! -e '${SHOP}/azv-scan-scheme.json' && '$mark1' == '$mark0' ]]"
rc2=$(deliver --lookback-days 1)
after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
check "41c: listable again: B nothing, the conflict in keys.db, the note cleared, the stamp written; C one key" \
    bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && -e '${SHOP}/azv-scan-scheme.json' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"

# ISO-42 (H-R11-2): an AZV order whose product also has invite links; every read of the activation config after the
# first one of the run raises EIO (the base version re-read it inside the product list: {} = «not AZV», links alone,
# marked delivered, the key lost) -> the order never goes out as links alone; after the next run exactly one key
order="ISO-42-CFG"; client="cli-42"
case_head 42 имитация "$order" "AZV product with invite links; config reads after the first fail (EIO) -> never links-only + delivered without the key; after the next run one key message"
rc0=$(deliver --lookback-days 1)
webhook "$order" "$client" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --lookback-days 1 --invites "$P_SOLO" --fail-config-read-after 1)
after "fault run: $(trace "$order" "$client")"
lost=no
if [[ "$(delivered_of "$order" "$client")" != absent && "$(key_msgs "$order" "$client")" == 0 ]]; then lost=yes; fi
check "42: config reads after the first fail: rc 0, the order is NOT marked delivered without its key (lost=${lost})" \
    bash -c "[[ '$rc0' == 0 && '$rc' == 0 && '$lost' == no ]]"
rc2=$(deliver --lookback-days 1 --invites "$P_SOLO")
check "42: after the next run: one key message, one key row, marked" \
    bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$client")' == 1 && '$(rows_of "$order" "$client")' == 1 && '$(delivered_of "$order" "$client")' != absent ]]"
case_end "$(outcome "$order" "$client")"

# ISO-43 (H-R11-3): one order, A (C1, 8 days ago, SOLO) / B (C1, today, TEAM) / C (C2, 8 days ago); the migration
# survey (stamp gone), the offer lookups of A and B fail -> the survey is NOT complete (full survey stays noted, no
# stamp); the lookups back + a resolution naming C1 without a tariff -> the tariffs kept in keys.db; A and C leave
# every range -> the resolution without a tariff is still refused (no key)
order="ISO-43-OFFER"; c1="cli-43-a"; c2="cli-43-c"
case_head 43 имитация "$order" "A (C1, D-8, SOLO) / B (C1, today, TEAM) / C (C2, D-8), migration survey with the offer lookups of A and B failing -> not complete; then tariffs kept; A, C gone -> resolution without tariff refused"
rc0=$(deliver --lookback-days 1)
CHANGED_AT="$(ts_ago 24)"
cfg set "product_tariffs/${P_SOLO}" '"TEAM"'
cfg set "product_prices/${P_SOLO}" "{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"from\": \"${CHANGED_AT}\", \"history\": [{\"sum\": \"${PRICE}\", \"currency\": \"RUB\", \"until\": \"${CHANGED_AT}\", \"tariff\": \"SOLO\"}]}"
at_a="$(ts_ago 193)"; at_b="$(ts_ago 1)"
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 --date "$at_a" >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 --date "$(ts_ago 194)" >/dev/null
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --date "$at_b" >/dev/null
rm -f "${SHOP}/azv-scan-scheme.json"
rc=$(deliver --lookback-days 1 --fail-offer-at "${at_a},${at_b}")
from_after=$(pending_from)
check "43: the offer lookups of A and B fail: rc 0, B nothing; the survey not complete (note from=${from_after}, no stamp)" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c1" "$rc")' == yes && '$from_after' == null && ! -e '${SHOP}/azv-scan-scheme.json' ]]"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc2=$(deliver --lookback-days 1)
old43="${SHOP}/webhooks-$(day_ago 8).jsonl"
grep -v "\"${order}\"" "$old43" > "${TDIR}/old43.jsonl" || true
mv "${TDIR}/old43.jsonl" "$old43"
rc3=$(deliver --lookback-days 1)
after "B: $(trace "$order" "$c1") | order_conflicts=$(conflicts_db "$order") | tariffs=$(tariffs_db "$order")"
check "43: lookups back: the conflict and its tariffs in keys.db; A and C gone, the resolution without a tariff: B still nothing" \
    bash -c "[[ '$rc2' == 0 && '$rc3' == 0 && '$(conflicts_db "$order")' == '$order' && '$(tariffs_db "$order")' -ge 1 && '$(msgs_of "$order" "$c1")' == 0 && '$(rows_of "$order" "$c1")' == 0 ]]"
case_end "B $(outcome "$order" "$c1"), order_conflicts=$(conflicts_db "$order"), tariffs=$(tariffs_db "$order")"
cfg_restore

# ISO-44a-d (H-R11-4): the directory fsync after the rename of the pending note (a wide 10-day run over a 5-day-old
# mark, as ISO-39) / of the stamp (the migration) fails with EINVAL / ENOTSUP (a file system without directory fsync;
# the base version took it as success) -> no AZV key in that run; the next normal run: B nothing, kept, C one key
for sub in "44a:azv-scan-pending.json:EINVAL" "44b:azv-scan-pending.json:ENOTSUP" "44c:azv-scan-scheme.json:EINVAL" "44d:azv-scan-scheme.json:ENOTSUP"; do
    IFS=: read -r cid fname code <<<"$sub"
    order="ISO-${cid^^}-DSYNC"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"
    case_head "$cid" имитация "$order" "directory fsync after ${fname} fails ${code} -> no AZV key in that run; next normal run: B nothing, conflict kept, C one key"
    rc0=$(deliver --lookback-days 1)
    if [[ "$fname" == azv-scan-pending.json ]]; then
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 12 >/dev/null
        mark_shift 5
        lb=10
    else
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
        rm -f "${SHOP}/azv-scan-scheme.json"
        lb=1
    fi
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    rc=$(deliver --lookback-days "$lb" --dirsync-fail "${fname}:${code}")
    check "${cid}: ${fname} directory fsync ${code}: rc 0, B and the clean C nothing in that run" \
        bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes ]]"
    rc2=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
    check "${cid}: the next normal run: B nothing, the conflict in keys.db, the note cleared, the stamp there; C one key" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && -e '${SHOP}/azv-scan-scheme.json' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"
done

# === Codex team r12 (#2068 r13): four more cases of the class -- an unconfirmed pending note as proof, invalid UTF-8
# inside a JSON string, a plain line of an order of unknown AZV composition, a hidden «no keys.db» answer
evidence_limited() { grep -q 'не считаются для конфликтов AZV' "${TDIR}/last-deliver.log" && echo yes || echo no; }
conflict_seen() {   # <order> <log> -> yes when that run found the order's conflict (its refusal names order_conflict)
    grep -q "AZV order=$1 .*order_conflict" "$2" && echo yes || echo no
}

# ISO-45a/45b (H-R12-1): the stamp there, a current 1-day mark, A (8 days ago) / B today and a clean C; the first stamp
# read fails (EIO), so the migration notes a full survey: the rename succeeds, its directory fsync fails (EIO); the
# conflict cannot be kept (keys.db conflict write fails, the curator queue off) -> the unconfirmed note is no evidence:
# A's old line is not used, nothing sent; (a) the rename lost in a power loss / (b) kept: a conflict found is never lost
for sub in "45a:lost" "45b:kept"; do
    IFS=: read -r cid fate <<<"$sub"
    order="ISO-${cid^^}-UNCONF"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"
    case_head "$cid" имитация "$order" "stamp there, current mark, A (8 days ago) / B, C; stamp read EIO once, the migration note's dir fsync EIO, conflict unkeepable -> A no evidence, nothing sent; rename ${fate}: a found conflict never lost"
    rc0=$(deliver --lookback-days 1)
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    mark0=$(mark_raw)
    journal_off
    rc=$(deliver --lookback-days 1 --fail-stamp-read-once --dirsync-fail azv-scan-pending.json:EIO --fail-conflict-write)
    journal_on
    cp "${TDIR}/last-deliver.log" "${TDIR}/d${cid}.log"
    limited=$(evidence_limited); seen=$(conflict_seen "$order" "${TDIR}/d${cid}.log")
    check "${cid}: the failing run: rc 0, B and C nothing, the mark unmoved; the unconfirmed note is no evidence (limited=${limited}, conflict found=${seen})" \
        bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$(mark_raw)' == '$mark0' && '$limited' == yes && '$seen' == no ]]"
    if [[ "$fate" == lost ]]; then rm -f "$PENDING"; fi
    rc2=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
    if [[ "$fate" == lost ]]; then
        check "${cid}: the rename lost, the next run: a conflict the failing run found would be kept (found=${seen}); C one key" \
            bash -c "[[ '$rc2' == 0 && ( '$seen' == no || ( '$(conflicts_db "$order")' == '$order' && '$(key_msgs "$order" "$c2")' == 0 ) ) && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    else
        check "${cid}: the rename kept, the next run reads the full survey: B nothing, the conflict in keys.db, the note cleared; C one key" \
            bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && -e '${SHOP}/azv-scan-scheme.json' && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    fi
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"
done

# ISO-45c (H-R12-1, across runs): a full-survey note an earlier run left (its directory fsync may have failed: on disk
# it looks the same); this run cannot confirm it (every directory fsync EIO), the conflict cannot be kept -> the note
# is no evidence, nothing sent; the note then lost -> a conflict the failing run found would be kept
order="ISO-45C-LEFT"; c1="cli-45c-a"; c2="cli-45c-b"; c3="cli-45c-c"
case_head 45c имитация "$order" "a full note left by an earlier run, unconfirmable now (dir fsync EIO), conflict unkeepable -> no evidence beyond the mark, nothing sent; note lost -> a found conflict never lost"
rc0=$(deliver --lookback-days 1)
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
printf '{"from": null, "since": "%s", "v": 1}' "$(ts_ago 1)" > "$PENDING"
journal_off
rc=$(deliver --lookback-days 1 --dirsync-fail-all EIO --fail-conflict-write)
journal_on
cp "${TDIR}/last-deliver.log" "${TDIR}/d45c.log"
limited=$(evidence_limited); seen=$(conflict_seen "$order" "${TDIR}/d45c.log")
# r14 (H-R13-1): a note an earlier run left is confirmed by committing its bound to keys.db, never by an fsync (the
# directory fsync failing here no longer matters): the run uses A as evidence and finds X, which must then survive the
# loss of the note (next check); ISO-49b covers the bound that cannot be committed
check "45c: the failing run: rc 0, B and C nothing; the note's bound committed to keys.db -> A is evidence (limited=${limited}, conflict found=${seen})" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$limited' == no && '$seen' == yes ]]"
rm -f "$PENDING"
rc2=$(deliver --lookback-days 1)
check "45c: the note lost, the next run: a conflict the failing run found would be kept (found=${seen}); C one key" \
    bash -c "[[ '$rc2' == 0 && ( '$seen' == no || ( '$(conflicts_db "$order")' == '$order' && '$(key_msgs "$order" "$c2")' == 0 ) ) && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3")"

# ISO-46a-c (H-R12-2): the migration (stamp gone), A (8 days ago) / B and a clean C, a plain W; one invalid UTF-8 byte
# inside a JSON string of A (the payment status / the order id / the sign_ok name; the line still parses once decoded
# with U+FFFD) -> the survey not complete (full note stays, no stamp, mark unmoved), B and C nothing, W delivered;
# A repaired -> B nothing, the conflict kept, C one key
for sub in "46a:status" "46b:order" "46c:sign"; do
    IFS=: read -r cid what <<<"$sub"
    order="ISO-${cid^^}-UTF8"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"; cw="cli-${cid}-w"
    case_head "$cid" имитация "$order" "migration, A (8 days ago) with one invalid UTF-8 byte in its ${what} / B, C, plain W -> survey not complete, B and C nothing, W delivered; A repaired -> conflict kept, C one key"
    rc0=$(deliver --lookback-days 1)
    old46="${SHOP}/webhooks-$(day_ago 8).jsonl"
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
    cp "$old46" "${TDIR}/old46.good"
    python3 "$H" corrupt "$old46" "$order" "$what" >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-W" "$cw" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    rm -f "${SHOP}/azv-scan-scheme.json"
    mark0=$(mark_raw)
    rc=$(deliver --lookback-days 1)
    from_after=$(pending_from)
    check "${cid}: invalid UTF-8 in A's ${what}: rc 0, B and C nothing, W waits (r14 H-R13-2: a hole in the survey); the note a full survey (from=${from_after}), no stamp, the mark unmoved" \
        bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && '$(msgs_of "${order}-W" "$cw")' == 0 &&'$from_after' == null && ! -e '${SHOP}/azv-scan-scheme.json' && '$(mark_raw)' == '$mark0' ]]"
    cp "${TDIR}/old46.good" "$old46"
    rc2=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
    check "${cid}: A repaired: B nothing, the conflict in keys.db, the note cleared, the stamp written; C one key, W once (delivered now)" \
        bash -c "[[ '$(nd "$order" "$c2" "$rc2")' == yes && '$(conflicts_db "$order")' == '$order' && ! -e '$PENDING' && -e '${SHOP}/azv-scan-scheme.json' && '$(key_msgs "${order}-C" "$c3")' == 1 && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), W msgs=$(msgs_of "${order}-W" "$cw")"
done

# ISO-47a-c (H-R12-3): order X has a verified purchase of C1 (no key yet: its first run found no chat... here: the
# record is written by a run that is held before the key); today A (C1, AZV) and B (C2, a plain product) of X, and an
# independent plain W; the activation config unreadable (a: A there, b: A gone) / the purchase records unreadable (c:
# A gone) -> no message and no delivery mark for X; r15 (H-R14-1): W waits too (AZV may be on); readable again -> X
# judged as the AZV order it is, W once
for sub in "47a:cfg:yes" "47b:cfg:no" "47c:purchases:no"; do
    IFS=: read -r cid fault apresent <<<"$sub"
    order="ISO-${cid^^}-MIX"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; cw="cli-${cid}-w"
    case_head "$cid" имитация "$order" "X: purchase of C1 recorded, no key; today $( [[ $apresent == yes ]] && echo 'A (C1, AZV) and ' )B (C2, plain) of X, plain W; ${fault} unreadable -> X no message, no mark; W waits; readable -> X as AZV, W once"
    rc0=$(deliver --lookback-days 1)
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    rcr=$(deliver --lookback-days 1 --fail-on 1)       # the record is written, the first message fails: no key sent
    if [[ "$apresent" == no ]]; then
        today47="${SHOP}/webhooks-$(day_ago 0).jsonl"
        grep -v "\"${order}\"" "$today47" > "${TDIR}/t47.jsonl" || true
        mv "${TDIR}/t47.jsonl" "$today47"
    fi
    webhook "$order" "$c2" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    webhook "${order}-W" "$cw" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    if [[ "$fault" == cfg ]]; then
        rc=$(deliver --lookback-days 1 --fail-config-read-after 0)
    else
        rc=$(deliver --lookback-days 1 --fail-purchases-read)
    fi
    after "fault run: A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") || W: $(trace "${order}-W" "$cw")"
    check "${cid}: ${fault} unreadable: rc 0, X (C1 and C2) no message, X not marked; r15: the plain W waits (no message, not marked)" \
        bash -c "[[ '$rc0' == 0 && '$rc' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(key_msgs "$order" "$c1")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 0 && '$(delivered_of "${order}-W" "$cw")' == absent ]]"
    if [[ "$apresent" == yes ]]; then
        cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
    fi
    rc2=$(deliver --lookback-days 1)
    if [[ "$apresent" == yes ]]; then
        check "${cid}: readable again, the resolution names C1: C1 one key message, C2 nothing; W once" \
            bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$c1")' == 1 && '$(msgs_of "$order" "$c2")' == 0 && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    else
        check "${cid}: readable again: X judged as AZV (its only line now is C2's, against C1's purchase): C2 nothing, X not marked; W once" \
            bash -c "[[ '$rc2' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    fi
    case_end "C1 key_msgs=$(key_msgs "$order" "$c1"), C2 msgs=$(msgs_of "$order" "$c2"), W msgs=$(msgs_of "${order}-W" "$cw")"
    cfg_restore
done

# ISO-48a (H-R12-4, tariffs): a conflict kept with two offers for C1's payment; only C1's line left, a resolution
# without a tariff; agent-activate's existence check of keys.db inside conflict_tariffs fails (Path.exists False on
# Python 3.14, os.stat EIO) -> never «no tariffs»: nothing to C1, no AZV key at all in that run; then still refused
order="ISO-48A-TARIFF"; c1="cli-48a"; cc="cli-48a-c"
case_head 48a имитация "$order" "conflict with 2 offers kept, resolution without tariff; existence check inside conflict_tariffs fails -> no key; then still refused (name the tariff)"
rc0=$(deliver --lookback-days 1)
python3 - "$ACTIVATE" "$ACT" "$order" "$c1" "$P_SOLO" "$PRICE" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("aa48", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["aa48"] = A; spec.loader.exec_module(A)
store = A.Store(state_dir=Path(sys.argv[2]), order_secret_file=Path(sys.argv[2]) / "order-secret")
A.record_conflict(sys.argv[3], "order_conflict: two clients seen before (test)", store)
A.record_conflict_tariffs(sys.argv[3], [((sys.argv[4], sys.argv[5], sys.argv[6], "RUB"), ["tariff:SOLO", "tariff:TEAM"])], store)
PY
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
webhook "${order}-C" "$cc" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc=$(deliver --lookback-days 1 --hidden-exists conflict_tariffs)
check "48a: the existence check inside conflict_tariffs fails: rc 0, C1 nothing, the clean C nothing (no AZV key in that run)" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c1" "$rc")' == yes && '$(nd "${order}-C" "$cc" "$rc")' == yes ]]"
rc2=$(deliver --lookback-days 1)
check "48a: the next run: C1 still nothing (the tariff must be named), C one key" \
    bash -c "[[ '$(nd "$order" "$c1" "$rc2")' == yes && '$(key_msgs "${order}-C" "$cc")' == 1 ]]"
case_end "C1 $(outcome "$order" "$c1"), C key_msgs=$(key_msgs "${order}-C" "$cc")"
cfg_restore

# ISO-48b (H-R12-4, purchases): an order whose verified purchase is of a product that left the config, the product
# has invite links; the existence check inside purchased_orders fails -> never «no purchases»: the order is not sent
# links alone and marked (its key lost); then its key with the links
order="ISO-48B-PURCH"; c1="cli-48b"; P_OLD="azv-product-retired-48b"
case_head 48b имитация "$order" "purchase of a retired AZV product with invite links; existence check inside purchased_orders fails -> not links-only + marked; then key + links"
rc0=$(deliver --lookback-days 1)
python3 - "$ACTIVATE" "$ACT" "$order" "$c1" "$P_OLD" "$PRICE" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("aa48", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["aa48"] = A; spec.loader.exec_module(A)
store = A.Store(state_dir=Path(sys.argv[2]), order_secret_file=Path(sys.argv[2]) / "order-secret")
store.add_purchase(dict(A.purchase_attrs(sys.argv[4], sys.argv[5], sys.argv[6], "RUB"), order_id=sys.argv[3], tariff="SOLO"))
PY
webhook "$order" "$c1" "$P_OLD" --sum "${PRICE}.00" --currency rub >/dev/null
rc=$(deliver --lookback-days 1 --invites "$P_OLD" --hidden-exists purchased_orders)
after "fault run: $(trace "$order" "$c1")"
check "48b: the existence check inside purchased_orders fails: rc 0, nothing sent, not marked (never links alone)" \
    bash -c "[[ '$rc0' == 0 && '$(nd "$order" "$c1" "$rc")' == yes ]]"
rc2=$(deliver --lookback-days 1 --invites "$P_OLD")
check "48b: the next run: one key message (with the links), one key row, marked" \
    bash -c "[[ '$rc2' == 0 && '$(key_msgs "$order" "$c1")' == 1 && '$(rows_of "$order" "$c1")' == 1 && '$(delivered_of "$order" "$c1")' != absent ]]"
case_end "$(outcome "$order" "$c1")"

# === Codex team r13 (#2068 r14): H-R13-1 a note an earlier run left after its directory fsync failed, confirmed by a
# new process whose fsyncs succeed, loses the conflict it then finds with the note; H-R13-2 a journal hole lets a plain
# line of the same order mark it delivered
# ISO-49a/b (H-R13-1): three runs. R1: the stamp read fails once, the migration's full note is renamed, its directory
# fsync fails (EIO), the conflict unkeepable; R2 (a new process, every fsync succeeds, the conflict still unkeepable):
# (a) the note's bound is committed to keys.db first -> A is evidence, X found; (b) that commit fails -> A no evidence;
# then a power loss drops R1's unconfirmed rename; R3: (a) X kept, B nothing / (b) nothing found was lost
for sub in "49a:floor" "49b:nofloor"; do
    IFS=: read -r cid how <<<"$sub"
    order="ISO-${cid^^}-XRUN"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; c3="cli-${cid}-c"
    case_head "$cid" имитация "$order" "R1: stamp read EIO, note's dir fsync EIO; R2 new process, fsyncs ok, conflict unkeepable, keys.db bound ${how}; note lost; R3: a found conflict never lost"
    rc0=$(deliver --lookback-days 1)
    webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 8 >/dev/null
    webhook "$order" "$c2" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    webhook "${order}-C" "$c3" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    journal_off
    rc1=$(deliver --lookback-days 1 --fail-stamp-read-once --dirsync-fail azv-scan-pending.json:EIO --fail-conflict-write)
    note1=$(pending_from)
    if [[ "$how" == floor ]]; then
        rc=$(deliver --lookback-days 1 --fail-conflict-write)
    else
        rc=$(deliver --lookback-days 1 --fail-conflict-write --fail-floor-write)
    fi
    journal_on
    cp "${TDIR}/last-deliver.log" "${TDIR}/d${cid}.log"
    limited=$(evidence_limited); seen=$(conflict_seen "$order" "${TDIR}/d${cid}.log")
    check "${cid}: R1/R2 rc 0, the R1 note a full survey (from=${note1}), B and C nothing; R2 limited=${limited}, X found=${seen}" \
        bash -c "[[ '$rc0' == 0 && '$rc1' == 0 && '$note1' == null && '$(nd "$order" "$c2" "$rc")' == yes && '$(nd "${order}-C" "$c3" "$rc")' == yes && ( ( '$how' == floor && '$seen' == yes ) || ( '$how' == nofloor && '$limited' == yes && '$seen' == no ) ) ]]"
    rm -f "$PENDING"
    rc3=$(deliver --lookback-days 1)
    after "B: $(trace "$order" "$c2") || C: $(trace "${order}-C" "$c3") | order_conflicts=$(conflicts_db "$order") | note=$(pending_from)"
    check "${cid}: the note lost, R3: a conflict R2 found is kept (found=${seen}), B nothing; C one key" \
        bash -c "[[ '$rc3' == 0 && ( '$seen' == no || ( '$(conflicts_db "$order")' == '$order' && '$(nd "$order" "$c2" "$rc3")' == yes ) ) && '$(key_msgs "${order}-C" "$c3")' == 1 ]]"
    case_end "B $(outcome "$order" "$c2"), C key_msgs=$(key_msgs "${order}-C" "$c3"), order_conflicts=$(conflicts_db "$order")"
done

# ISO-50a-d (H-R13-2): order X: A (C1, AZV) and B (C2, a plain product), no purchase of X; an independent plain W.
# A torn after its whole order id (a) / an invalid byte outside a string after it (b) / its whole journal (yesterday)
# unreadable, EIO (c) / its order id garbled (d) -> X not marked, C1 and C2 nothing; W waits (no order's composition
# can be proven complete); repaired -> X a conflict kept, W once; the resolution names C1 -> C1 one key, C2 nothing
for sub in "50a:torn" "50b:syntax" "50c:eio" "50d:order"; do
    IFS=: read -r cid what <<<"$sub"
    order="ISO-${cid^^}-HOLE"; c1="cli-${cid}-a"; c2="cli-${cid}-b"; cw="cli-${cid}-w"
    case_head "$cid" имитация "$order" "A (C1, AZV) ${what}, B (C2, plain) of X, plain W -> X not marked, nothing to C1/C2, W waits; repaired -> conflict kept, W once; resolution C1 -> C1 one key"
    rc0=$(deliver --lookback-days 1)
    if [[ "$what" == eio ]]; then
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 1 >/dev/null
    else
        webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub >/dev/null
    fi
    webhook "$order" "$c2" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    webhook "${order}-W" "$cw" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
    j50="${SHOP}/webhooks-$(day_ago 0).jsonl"
    if [[ "$what" == eio ]]; then
        rc=$(deliver --lookback-days 1 --fail-journal-read "$(day_ago 1)")
    else
        cp "$j50" "${TDIR}/j50.good"
        # only A's line carries C1: corrupt just it (B carries the same order id)
        python3 - "$j50" "$c1" <<'PY'
import sys
from pathlib import Path
p, c1 = Path(sys.argv[1]), sys.argv[2].encode()
lines = p.read_bytes().split(b"\n")
Path(sys.argv[1] + ".a").write_bytes(b"\n".join(x for x in lines if c1 in x))
p.write_bytes(b"\n".join(x for x in lines if c1 not in x))
PY
        python3 "$H" corrupt "${j50}.a" "$order" "$what" >/dev/null
        { cat "${j50}.a"; printf '\n'; } >> "$j50"; rm -f "${j50}.a"
        rc=$(deliver --lookback-days 1)
    fi
    after "fault run: A: $(trace "$order" "$c1") || B: $(trace "$order" "$c2") || W: $(trace "${order}-W" "$cw")"
    check "${cid}: A ${what}: rc 0, C1 and C2 nothing, X not marked; W waits (no message, not marked)" \
        bash -c "[[ '$rc0' == 0 && '$rc' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 0 && '$(delivered_of "${order}-W" "$cw")' == absent ]]"
    if [[ "$what" != eio ]]; then cp "${TDIR}/j50.good" "$j50"; fi
    rc2=$(deliver --lookback-days 1)
    check "${cid}: repaired: X a conflict in keys.db, C1 and C2 nothing, X not marked; W once" \
        bash -c "[[ '$rc2' == 0 && '$(conflicts_db "$order")' == '$order' && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
    rc3=$(deliver --lookback-days 1)
    rc4=$(deliver --lookback-days 1)
    check "${cid}: the resolution names C1: C1 one key message, C2 nothing, W still once" \
        bash -c "[[ '$rc3' == 0 && '$rc4' == 0 && '$(key_msgs "$order" "$c1")' == 1 && '$(msgs_of "$order" "$c2")' == 0 && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
    case_end "C1 key_msgs=$(key_msgs "$order" "$c1"), C2 msgs=$(msgs_of "$order" "$c2"), W msgs=$(msgs_of "${order}-W" "$cw")"
    cfg_restore
done

# === Codex team r14 (#2068 r15): H-R14-1 the AZV config unreadable (EIO), keys.db sound, no purchase: the run took
# AZV for off, never read the range its mark requires, and the plain line B closed X before its AZV line A was seen
# ISO-50g: the mark moved 2 days back (requires D-3), A (C1, AZV) at D-3, B (C2, plain) today, an independent plain W;
# every config read fails -> X not marked, C1/C2 nothing, W waits; readable -> X a conflict kept, W once; A out of every
# range -> B still never closes X; the resolution names C1 + a run back to A -> C1 one key, C2 nothing
order="ISO-50G-CFG"; c1="cli-50g-a"; c2="cli-50g-b"; cw="cli-50g-w"
case_head 50g имитация "$order" "config EIO, no purchase, A (C1, AZV) only in the mark range, B (C2, plain) -> X not marked, W waits; readable -> conflict kept, W once; resolution C1 -> C1 one key"
rc0=$(deliver --lookback-days 1)
mark_shift 2
webhook "$order" "$c1" "$P_SOLO" --sum "${PRICE}.00" --currency rub --days-ago 3 >/dev/null
webhook "$order" "$c2" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
webhook "${order}-W" "$cw" "$P_PLAIN" --sum "990.00" --currency rub >/dev/null
rc=$(deliver --lookback-days 1 --fail-config-read-after 0)
after "fault run: B: $(trace "$order" "$c2") || W: $(trace "${order}-W" "$cw")"
check "50g: config EIO: rc 0, C1 and C2 nothing, X not marked; W waits (no message, not marked)" \
    bash -c "[[ '$rc0' == 0 && '$rc' == 0 && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 0 && '$(delivered_of "${order}-W" "$cw")' == absent ]]"
rc2=$(deliver --lookback-days 1)
check "50g: config readable: X a conflict in keys.db, C1 and C2 nothing, X not marked; W once" \
    bash -c "[[ '$rc2' == 0 && '$(conflicts_db "$order")' == '$order' && '$(msgs_of "$order" "$c1")' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
rc3=$(deliver --lookback-days 1)
check "50g: A out of every range: the plain B still never closes X (C2 nothing, X not marked)" \
    bash -c "[[ '$rc3' == 0 && '$(msgs_of "$order" "$c2")' == 0 && '$(delivered_of "$order" "$c2")' == absent ]]"
cfg set "order_resolutions/${order}" "{\"client_id\": \"${c1}\", \"product_id\": \"${P_SOLO}\", \"sum\": \"${PRICE}\", \"currency\": \"RUB\"}"
rc4=$(deliver --lookback-days 4)
rc5=$(deliver --lookback-days 1)
check "50g: the resolution names C1 (a run back to A): C1 one key message, C2 nothing, W still once" \
    bash -c "[[ '$rc4' == 0 && '$rc5' == 0 && '$(key_msgs "$order" "$c1")' == 1 && '$(msgs_of "$order" "$c2")' == 0 && '$(msgs_of "${order}-W" "$cw")' == 1 ]]"
case_end "C1 key_msgs=$(key_msgs "$order" "$c1"), C2 msgs=$(msgs_of "$order" "$c2"), W msgs=$(msgs_of "${order}-W" "$cw")"
cfg_restore

# === Codex team r15 (#2068 r16): H-R15-1 A, the hold of a plain order lived only in the process. ISO-51a: a manual run
# with --lookback-days 8 while the AZV config is unreadable holds W (plain, D-5); the next normal 1-day run never read
# D-5 again and W was lost. Now the owed range (plain-owed.json) is noted before the journals are read and admitted by
# every later run: the normal run delivers W once, the next one nothing
order="ISO-51A-W"; cw="cli-51a-w"
case_head 51a имитация "$order" "config EIO + --lookback-days 8 holds W (D-5); the normal 1-day run -> W once, then nothing"
webhook "$order" "$cw" "$P_PLAIN" --sum "990.00" --currency rub --days-ago 5 >/dev/null
rc=$(deliver --lookback-days 8 --fail-config-read-after 0)
after "fault run: W: $(trace "$order" "$cw")"
check "51a: config EIO, --lookback-days 8: rc 0, W waits (no message, not marked), the owed range noted" \
    bash -c "[[ '$rc' == 0 && '$(msgs_of "$order" "$cw")' == 0 && '$(delivered_of "$order" "$cw")' == absent && -s '${SHOP}/plain-owed.json' ]]"
rc2=$(deliver --lookback-days 1)
rc3=$(deliver --lookback-days 1)
check "51a: config readable, the normal 1-day runs: W once (D-5 admitted from the owed range), marked" \
    bash -c "[[ '$rc2' == 0 && '$rc3' == 0 && '$(msgs_of "$order" "$cw")' == 1 && '$(delivered_of "$order" "$cw")' != absent ]]"
case_end "W msgs=$(msgs_of "$order" "$cw")"
cfg_restore

# === hygiene ============================================================================================================
printf '\n=== hygiene\n'
check "no full key in installer output or the activation server log" bash -c "! grep -qE 'AZV-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}' '${TDIR}'/inst-*.out '${TDIR}'/inst-*.err '${TDIR}/activate.log'"
check "nothing under /home/edgelab/var was named by the copy" bash -c "! grep -rqs '/home/edgelab/var' '${ACT}/config.json'"

printf '\n=== SUMMARY (case | order | label | expected | actual | result)\n'
printf '%s\n' "${SUMMARY[@]}"
printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
