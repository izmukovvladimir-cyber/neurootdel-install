#!/usr/bin/env bash
# #2068 upgrade regression: an order delivered by the OLD version (596da97, the id as written in the notification)
# must not be delivered again after the update to the NEW one (canonical id without leading zeros).
# Real cross-version run: the old server-copy + its own harness come from `git archive 596da97`, the new one is the
# working tree; one state directory per scenario is shared by both, nothing in it is written by hand.
# Cases: a  AZV product (activation key), order "00923042"
#        b  invite product (not AZV), order "00042", delivered completely by the old version
#        c  invite product, order "00042": the old version CREATED the invite links but the send failed (in-flight,
#           delivery not marked); expectation: after the update no NEW links are created, the delivery completes
#           once under the old spelling with the links the old version created (Codex team r7 ISO-32)
# Variants of the repeated notification: replay (the same line again) | stripped (the id without zeros) |
#           aged-replay / aged-stripped (the old journal line left the lookback window first).
# Codex team r8 M-R8-1: the old run's result is a mandatory precondition per case (a: rc 0, one key row, one key
#           message, delivered == [order]; b: rc 0, two links created, one link message, delivered == [order]; c: rc 0,
#           two links created, two invite state entries, no link message, delivered == [], the failed send in the old
#           log); a/b: every meaningful counter exactly equal after the update, the original id kept; c: one more run
#           of the new version after the completion changes nothing (ISO-32c+).
# #2068 r10 migration (Codex team r9 section 5, residual 2): the old version finds a conflict and fails to write it
#           (keys.db and the refusals journal), A's journal then unreadable: the first new run notes a full survey
#           before it reads a journal, stamps the migration once, B gets nothing; A readable -> the conflict is kept.
# Counted from real artifacts: keys.db rows, delivered.json, chat messages, createChatInviteLink calls of the real
# tg_invite (only its Telegram call is replaced), invites-state.json entries.
# Run: bash tests/test_order_upgrade.sh      (exit 0 only if every scenario holds)
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OLD_REV="${OLD_REV:-596da97}"
TDIR="$(mktemp -d)"
cleanup() { if [[ -n "${KEEP_TDIR:-}" ]]; then echo "kept: ${TDIR}" >&2; else rm -rf "${TDIR:?}"; fi; }
trap cleanup EXIT
export PYTHONDONTWRITEBYTECODE=1
OLD="${TDIR}/old"; mkdir -p "$OLD"
git -C "$REPO" archive "$OLD_REV" server-copy tests/helpers | tar -x -C "$OLD"
NEW_REV="$(git -C "$REPO" rev-parse --short HEAD)"
echo "UPGRADE old=${OLD_REV} (git archive) -> new=${NEW_REV} (working tree)"

U="${REPO}/tests/helpers/order_upgrade.py"
HOLD="${OLD}/tests/helpers/order_isolated.py"
HNEW="${REPO}/tests/helpers/order_isolated.py"
head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "${TDIR}/secret"; chmod 0600 "${TDIR}/secret"
P_AZV=up-product-azv; P_INV=up-product-invite
PASS=0; FAIL=0; SUMMARY=()

jget() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"; }
# scenario <case> <order> <product> <variant> [old-deliver-args...]
scenario() {
    local c=$1 order=$2 prod=$3 variant=$4; shift 4
    local D="${TDIR}/${c}-${variant}"; local shop="${D}/shop" act="${D}/act"
    local chat="${D}/chat.jsonl" icfg="${D}/invite-targets.json" ist="${D}/invites-state.json" api="${D}/api.jsonl"
    local client="cli-${c}-${variant}"
    mkdir -p "$shop" "$act" "${D}/tok"; echo "123456789:AAFakeTokenForIsolatedTestOnly_0123456789ab" > "${D}/tok/t"
    python3 - "${act}/config.json" "$shop" "$P_AZV" "$icfg" "${D}/tok/t" "$P_INV" <<'PY'
import json, sys
cfg, shop, azv, icfg, tok, inv = sys.argv[1:7]
json.dump({"enabled": True, "product_ids": [azv], "product_tariffs": {azv: "SOLO"},
           "product_prices": {azv: {"sum": "300", "currency": "RUB"}},
           "deliver_text": "Твой ключ: {key}", "guide_text": "Инструкция: {guide}", "payments_dir": shop},
          open(cfg, "w"), ensure_ascii=False)
json.dump({"enabled": True, "bot_token_file": tok,
           "products": {inv: {"intro_text": "Привет, вот доступ.",
                              "targets": [{"key": "chan", "chat_id": -100111, "title": "Канал"},
                                          {"key": "chat", "chat_id": -100222, "title": "Чат"}]}}},
          open(icfg, "w"), ensure_ascii=False)
PY
    local rc_old=0 rc_new=0
    python3 "$HOLD" webhook "$shop" "${TDIR}/secret" "$order" "$client" "$prod" >/dev/null
    python3 "$U" deliver "$OLD" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" "$@" > "${D}/old.log" 2>&1 || rc_old=$?
    local before; before=$(python3 "$U" snap "$shop" "$act" "$chat" "$ist" "$api")
    case "$variant" in
        replay)          python3 "$HNEW" replay "$shop" "$order" >/dev/null ;;
        stripped)        python3 "$HNEW" webhook "$shop" "${TDIR}/secret" "$(( 10#$order ))" "$client" "$prod" >/dev/null ;;
        aged-replay|aged-stripped)
            local f; f=$(ls "$shop"/webhooks-*.jsonl | head -1)
            mv "$f" "${shop}/webhooks-$(date -d '10 days ago' +%Y-%m-%d).jsonl"
            if [[ "$variant" == aged-replay ]]; then
                python3 "$HNEW" webhook "$shop" "${TDIR}/secret" "$order" "$client" "$prod" >/dev/null
            else
                python3 "$HNEW" webhook "$shop" "${TDIR}/secret" "$(( 10#$order ))" "$client" "$prod" >/dev/null
            fi ;;
    esac
    python3 "$U" deliver "$REPO" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" > "${D}/new.log" 2>&1 || rc_new=$?
    local after; after=$(python3 "$U" snap "$shop" "$act" "$chat" "$ist" "$api")
    local ok=PASS why=""
    # Codex team r8 M-R8-1: the old version's own result is a mandatory precondition, so an empty or failed old run
    # can never let the new one pass; <case>:<field>=<value> pairs are exact (delivered as a JSON list)
    local sent_fail=no; grep -q 'deliver failed: fake ChatPlace: message 1 not accepted' "${D}/old.log" && sent_fail=yes
    local pre
    case "$c" in
        a) pre="want rc_old=0 rows=1 key_msgs=1 delivered=[\"${order}\"]" ;;
        b) pre="want rc_old=0 links_created=2 link_msgs=1 delivered=[\"${order}\"]" ;;
        c) pre="want rc_old=0 links_created=2 invite_state=2 link_msgs=0 delivered=[] send failure in old.log" ;;
    esac
    if ! python3 - "$c" "$before" "$rc_old" "$sent_fail" "$order" <<'PY'
import json, sys
c, before, rc_old, sent_fail, order = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
want = {"a": {"rows": 1, "key_msgs": 1, "delivered": [order]},
        "b": {"links_created": 2, "link_msgs": 1, "delivered": [order]},
        "c": {"links_created": 2, "invite_state": 2, "link_msgs": 0, "delivered": []}}[c]
bad = [f"{k}={before.get(k)!r}!={v!r}" for k, v in want.items() if before.get(k) != v]
if rc_old != "0":
    bad.append(f"rc_old={rc_old}")
if c == "c" and sent_fail != "yes":
    bad.append("old send failure not confirmed in old.log")
print("precondition: " + ("ok" if not bad else "; ".join(bad)), file=sys.stderr)
sys.exit(1 if bad else 0)
PY
    then
        ok=FAIL; why+=" precondition($pre)"
    fi
    if [[ "$c" == c ]]; then
        # case c: the delivery the old version left unfinished completes ONCE after the update, under the order's
        # old spelling, with exactly the links the old version created (reused, none new)
        python3 -c 'import json,sys; b,a=json.loads(sys.argv[1]),json.loads(sys.argv[2]); sys.exit(0 if a["sent_links"] and a["sent_links"]==b["state_links"]==a["state_links"] and a["delivered"]==[sys.argv[3]] and a["link_msgs"]==1 and a["links_created"]==b["links_created"]==2 and a["invite_state"]==b["invite_state"]==2 and a["rows"]==b["rows"] and a["key_msgs"]==b["key_msgs"] else 1)' \
            "$before" "$after" "$order" || { ok=FAIL; why+=" completion"; }
        # r8 ISO-32c+: one more run of the new version after the completion changes nothing
        local rc_again=0
        python3 "$U" deliver "$REPO" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" > "${D}/new2.log" 2>&1 || rc_again=$?
        local again; again=$(python3 "$U" snap "$shop" "$act" "$chat" "$ist" "$api")
        [[ "$rc_again" == 0 && "$again" == "$after" ]] || { ok=FAIL; why+=" rerun(rc=${rc_again} ${again})"; }
    else
        # cases a/b: completed by the old version -> every meaningful counter exactly as before, the original id kept
        python3 -c 'import json,sys; b,a=json.loads(sys.argv[1]),json.loads(sys.argv[2]); sys.exit(0 if all(a[k]==b[k] for k in ("rows","key_msgs","links_created","link_msgs","invite_state","msgs","delivered","state_links","sent_links")) else 1)' \
            "$before" "$after" || { ok=FAIL; why+=" changed"; }
    fi
    [[ "$rc_new" == 0 ]] || { ok=FAIL; why+=" rc_new"; }
    if [[ "$ok" == PASS ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
    printf '  %s case %s/%s order=%s rc_old=%s rc_new=%s%s\n    before: %s\n    after:  %s\n' \
        "$ok" "$c" "$variant" "$order" "$rc_old" "$rc_new" "${why:+ |${why}}" "$before" "$after"
    SUMMARY+=("${c}|${variant}|${ok}|links ${before} -> ${after}")
}

for v in replay stripped aged-replay aged-stripped; do
    scenario a 00923042 "$P_AZV" "$v"
done
for v in replay stripped aged-replay aged-stripped; do
    scenario b 00042 "$P_INV" "$v"
done
for v in replay stripped aged-replay aged-stripped; do
    scenario c 00042 "$P_INV" "$v" --fail-on 1
done

# #2068 r10 (Codex team r9 section 5, residual 2): the versioned migration of the conflict scan. The OLD version finds
# a conflict (A yesterday / B today, one order, two clients), its keys.db write fails and its refusals journal is
# unavailable: the conflict is nowhere kept. A's journal then leaves the window and cannot be read when the NEW
# version first runs. Expected: the first new run notes a full survey on disk BEFORE it reads a journal (log order)
# and delivers B nothing (A's journal is required); r11 (Codex team r10 H-R10-2): that survey is incomplete, so no
# stamp yet. A readable again -> the conflict lands in keys.db, the note is cleared, the stamp written (the refusals
# journal, the curator queue, stays unavailable: no AZV delivery, but the survey completes); one more run leaves the
# stamp as it was (once).
mcheck() { local name=$1; shift; if "$@"; then PASS=$((PASS + 1)); printf '  PASS migration: %s\n' "$name"; else FAIL=$((FAIL + 1)); printf '  FAIL migration: %s\n' "$name"; fi; }
migration_case() {
    local D="${TDIR}/m"; local shop="${D}/shop" act="${D}/act" chat="${D}/chat.jsonl"
    local icfg="${D}/invite-targets.json" ist="${D}/invites-state.json" api="${D}/api.jsonl"
    local order=ISO-MIG-1 ca=cli-mig-a cb=cli-mig-b
    mkdir -p "$shop" "$act" "${D}/tok"; echo "123456789:AAFakeTokenForIsolatedTestOnly_0123456789ab" > "${D}/tok/t"
    python3 - "${act}/config.json" "$shop" "$P_AZV" "$icfg" "${D}/tok/t" "$P_INV" <<'PY'
import json, sys
cfg, shop, azv, icfg, tok, inv = sys.argv[1:7]
json.dump({"enabled": True, "product_ids": [azv], "product_tariffs": {azv: "SOLO"},
           "product_prices": {azv: {"sum": "300", "currency": "RUB"}},
           "deliver_text": "Твой ключ: {key}", "guide_text": "Инструкция: {guide}", "payments_dir": shop},
          open(cfg, "w"), ensure_ascii=False)
json.dump({"enabled": True, "bot_token_file": tok,
           "products": {inv: {"intro_text": "Привет, вот доступ.",
                              "targets": [{"key": "chan", "chat_id": -100111, "title": "Канал"}]}}},
          open(icfg, "w"), ensure_ascii=False)
PY
    python3 "$HOLD" webhook "$shop" "${TDIR}/secret" "$order" "$ca" "$P_AZV" --days-ago 1 >/dev/null
    python3 "$HOLD" webhook "$shop" "${TDIR}/secret" "$order" "$cb" "$P_AZV" >/dev/null
    mkdir "${shop}/azv-refused.jsonl"          # the refusals journal unavailable (a directory in its place)
    local rc_old=0 rc1=0 rc2=0 rc3=0
    python3 "$U" deliver "$OLD" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" --fail-conflict-write \
        > "${D}/old.log" 2>&1 || rc_old=$?
    local unsaved=no; grep -q 'конфликт строк НЕ сохранён' "${D}/old.log" && unsaved=yes
    mcheck "precondition: the old run rc 0, found the conflict and failed to write it, no key, no conflict row" \
        bash -c "[[ '$rc_old' == 0 && '$unsaved' == yes && '$(mrows "$act" keys)' == 0 && '$(mconf "$act" "$order")' == - && ! -e '${shop}/azv-scan-pending.json' ]]"
    local ja; ja="${shop}/webhooks-$(date -d '10 days ago' +%Y-%m-%d).jsonl"
    mv "${shop}/webhooks-$(TZ=Europe/Moscow date -d '1 day ago' +%Y-%m-%d).jsonl" "$ja"
    chmod 000 "$ja"                          # A out of the window and unreadable when the new version first runs
    python3 "$U" deliver "$REPO" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" > "${D}/new1.log" 2>&1 || rc1=$?
    chmod 600 "$ja"
    local mig_line read_line note1 stamp1 stamp2
    mig_line=$(grep -n 'миграция: каталог состояния прежней версии' "${D}/new1.log" | head -1 | cut -d: -f1 || true)
    read_line=$(grep -n "cannot read .*$(basename "$ja")" "${D}/new1.log" | head -1 | cut -d: -f1 || true)
    note1=$(mnote "$shop"); stamp1=$(cat "${shop}/azv-scan-scheme.json" 2>/dev/null || echo -)
    mcheck "first new run: rc 0, B no key / no row / not delivered, the note on disk a full survey, no stamp (incomplete)" \
        bash -c "[[ '$rc1' == 0 && '$(mrows "$act" keys)' == 0 && '$(mkeymsgs "$chat")' == 0 && '$(mdelivered "$shop")' == '[]' && '$note1' == null && '$stamp1' == - ]]"
    mcheck "first new run: the full survey was noted before the first journal read (log line ${mig_line:-none} < ${read_line:-none})" \
        bash -c "[[ -n '$mig_line' && -n '$read_line' && '$mig_line' -lt '$read_line' ]]"
    python3 "$U" deliver "$REPO" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" > "${D}/new2.log" 2>&1 || rc2=$?
    stamp2=$(cat "${shop}/azv-scan-scheme.json" 2>/dev/null || echo -)
    mcheck "A readable: rc 0, B still nothing, the conflict the old run lost is in keys.db, the note cleared, the stamp written" \
        bash -c "[[ '$rc2' == 0 && '$(mrows "$act" keys)' == 0 && '$(mkeymsgs "$chat")' == 0 && '$(mconf "$act" "$order")' == '$order' && '$(mnote "$shop")' == - && '$stamp2' == *'\"scheme\": 1'* ]]"
    python3 "$U" deliver "$REPO" "$shop" "$act" "$chat" "$icfg" "$ist" "$api" > "${D}/new3.log" 2>&1 || rc3=$?
    local mig_again=no; grep -q 'миграция' "${D}/new3.log" && mig_again=yes
    mcheck "once: one more run rc 0, no migration again, the stamp unchanged, no note, B nothing" \
        bash -c "[[ '$rc3' == 0 && '$mig_again' == no && '$(cat "${shop}/azv-scan-scheme.json" 2>/dev/null)' == '$stamp2' && '$(mnote "$shop")' == - && '$(mkeymsgs "$chat")' == 0 ]]"
    printf '    migration: rc_old=%s rc=%s/%s/%s note1=%s order_conflicts=%s\n' "$rc_old" "$rc1" "$rc2" "$rc3" "$note1" "$(mconf "$act" "$order")"
}
mrows() { python3 -c 'import sqlite3,sys,os; p=sys.argv[1]+"/keys.db"; print(sqlite3.connect(p).execute("SELECT COUNT(*) FROM keys").fetchone()[0] if os.path.exists(p) else 0)' "$1"; }
mconf() { python3 -c 'import sqlite3,sys,os
p=sys.argv[1]+"/keys.db"
try:
    print(",".join(r[0] for r in sqlite3.connect("file:"+p+"?mode=ro", uri=True).execute("SELECT order_id FROM order_conflicts WHERE order_id = ?", (sys.argv[2],))) or "-")
except sqlite3.Error:
    print("-")' "$1" "$2"; }
mnote() { python3 -c 'import json,sys
try:
    g=json.load(open(sys.argv[1]+"/azv-scan-pending.json"))
except FileNotFoundError:
    print("-"); sys.exit(0)
print("null" if g.get("from") is None else g["from"])' "$1"; }
mkeymsgs() { python3 -c 'import json,sys,os; p=sys.argv[1]; print(sum(1 for x in open(p) if x.strip() and json.loads(x)["text"].startswith("Твой ключ: ")) if os.path.exists(p) else 0)' "$1"; }
mdelivered() { python3 -c 'import json,sys,os; p=sys.argv[1]+"/delivered.json"; print(json.dumps(sorted(json.load(open(p)))) if os.path.exists(p) else "[]")' "$1"; }
if [[ "$(id -u)" == 0 ]]; then
    FAIL=$((FAIL + 1)); echo "  FAIL migration: chmod 000 needs a non-root user"
else
    migration_case
fi

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
