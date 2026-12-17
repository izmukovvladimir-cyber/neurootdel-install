#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted bodies of the stub commands
# Tests for lib/verify-stage.sh (end-of-stage check), no root, no network:
#   a synthetic install (guard.conf, env files, workspaces, cron files, Hermes home) and stub
#   systemctl / curl / crontab on PATH. Green workshop and intensive, each broken item -> ❌ with a hint
#   and exit 1, the stage taken from guard.conf, editorial «выключено», tokens never in argv or output.
# Run: bash tests/test_verify_stage.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
V="${REPO}/lib/verify-stage.sh"
TDIR="$(mktemp -d)"
trap 'rm -rf "${TDIR:?}"' EXIT

PASS=0
FAIL=0
check() {
    local name=$1; shift
    if "$@"; then
        PASS=$((PASS + 1)); printf 'ok   %s\n' "$name"
    else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name" >&2
    fi
}
not() { ! "$@"; }

TOKEN_J="123456789:AAHabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_R="222333444:RRHabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_C="777888999:CCHabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_A="444555666:AUDabcdefghijklmnopqrstuvwxyz0123456"
OWNER=555

# --- stubs ---------------------------------------------------------------------------------------
BIN="${TDIR}/bin"; mkdir -p "$BIN"
cat >"${BIN}/systemctl" <<EOF
#!/usr/bin/env bash
# is-active <unit>: active when the unit is listed in ${TDIR}/active
[[ "\$1" == is-active ]] || exit 1
if grep -qx -- "\$2" "${TDIR}/active" 2>/dev/null; then echo active; else echo inactive; exit 3; fi
EOF
cat >"${BIN}/curl" <<EOF
#!/usr/bin/env bash
# getMe stub: records argv and stdin; bots listed in ${TDIR}/dead_bots are refused
printf '%s\n' "\$*" >>"${TDIR}/curl.argv"
in=\$(cat); printf '%s\n' "\$in" >>"${TDIR}/curl.stdin"
id=\${in#*bot}; id=\${id%%:*}
if grep -qx -- "\$id" "${TDIR}/dead_bots" 2>/dev/null; then echo '{"ok":false}'; else echo '{"ok":true,"result":{"username":"b"}}'; fi
EOF
cat >"${BIN}/crontab" <<EOF
#!/usr/bin/env bash
cat "${TDIR}/crontab" 2>/dev/null
EOF
chmod +x "${BIN}"/*

# --- a synthetic green install -------------------------------------------------------------------
OTAG=$(printf '%s' git@github.com:owner/agents-memory.git | sha256sum | cut -c1-12)
build() {
    rm -rf "${TDIR}/root"
    R="${TDIR}/root"; H="${R}/home/neurootdel"; CR="${R}/etc/vp"; LIB="${R}/lib"
    CRON="${R}/cron.d"; VARLIB="${R}/var/lib"; ETC="${R}/etc"
    mkdir -p "$H/.claude" "$CR/jarvis" "$CR/coder" "$LIB" "$CRON" "$VARLIB" "${R}/opt/richard"
    cat >"${LIB}/guard.conf" <<EOF
AGENT_USER="neurootdel"
AGENT_HOME="${H}"
CONFIG_ROOT="${CR}"
CHANNEL_AGENTS="jarvis"
OWNER_TG_ID="${OWNER}"
RICHARD_UNIT="claude-richard"
RICHARD_ENV="${R}/opt/richard/.env"
INSTALL_STAGE="${1:-workshop}"
SKILLS_EXPECTED="3"
OFFSITE_REPO="git@github.com:owner/agents-memory.git"
EOF
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USER_IDS=%s,777\nTELEGRAM_ALLOWED_CHAT_IDS=%s\n' "$TOKEN_J" "$OWNER" "$OWNER" >"$CR/jarvis/channel.env"
    printf 'TELEGRAM_BOT_TOKEN=%s\nALLOWED_USERS=%s\n' "$TOKEN_R" "$OWNER" >"${R}/opt/richard/.env"
    printf '# global\n<!-- agent-rules-starter:begin -->\nrules\n<!-- red-secrets-rule:begin -->\n@~/.claude-lab/shared/team-rules.md\n' >"$H/.claude/CLAUDE.md"
    printf '{"hooks":"block-dangerous.py protect-files.sh compact-open-items-reminder.py"}\n' >"$H/.claude/settings.json"
    mkdir -p "$H/.claude-lab/shared/checklists/samples"; echo team >"$H/.claude-lab/shared/team-rules.md"
    echo readme >"$H/.claude-lab/shared/checklists/samples/README.md"; echo 'Мой пост.' >"$H/.claude-lab/shared/checklists/samples/post.md"
    mkws jarvis
    for f in agents-reset agents-guard auth-watch memory-backup memory-offsite root-requests; do echo "* * * * * x" >"${CRON}/neurootdel-${f}"; done
    mkdir -p "$H/backups/offsite"; printf 'OK %s %s выгружено\n' "$(date +%s)" "$OTAG" >"$H/backups/offsite/last"
    printf '# neurootdel-install v3: memory rotation\n0 4 * * * x\n# neurootdel-install memory rotation end\n' >"${TDIR}/crontab"
    printf 'claude-richard\nchannel-jarvis\n' >"${TDIR}/active"
    : >"${TDIR}/dead_bots"; : >"${TDIR}/curl.argv"; : >"${TDIR}/curl.stdin"
}
mkws() {
    local ws="$H/.claude-lab/$1/.claude" pl
    pl="${ws}/dashi-plugin-claude-code/plugin"
    mkdir -p "${ws}/core" "${pl}/.claude/rules" "${ws}/skills/a" "${ws}/skills/b" "${ws}/skills/c" "${ws}/dashi-plugin-claude-code/.claude"
    ln -sfn "${ws}/skills" "${ws}/dashi-plugin-claude-code/.claude/skills"
    printf '# %s\n@core/rules.md\n@~/.claude-lab/shared/team-rules.md\n' "$1" >"${ws}/CLAUDE.md"
    echo rules >"${ws}/core/rules.md"
    echo lp >"${pl}/.claude/rules/learned-practices.md"
    echo '{"x":"fact-check-gate.py correction-detector.py fallback-reply-hook.ts precompact-flush.sh learnings-engine.py"}' >"${pl}/.claude/settings.json"
}
mkcoder() {
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USER_IDS=%s\nTELEGRAM_ALLOWED_CHAT_IDS=%s\n' "$TOKEN_C" "$OWNER" "$OWNER" >"$CR/coder/channel.env"
    mkws coder
    sed -i 's/^CHANNEL_AGENTS=.*/CHANNEL_AGENTS="jarvis coder"/' "${LIB}/guard.conf"
    echo channel-coder >>"${TDIR}/active"
}
mkauditor() {
    local hh="$H/.hermes"
    mkdir -p "${hh}/plugins/factcheck" "${hh}/plugins/secretguard" "${hh}/plugins/readonly" "$H/var/lib/auditor-bus/inbox"
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=%s\n' "$TOKEN_A" "$OWNER" >"${hh}/.env"
    echo soul >"${hh}/SOUL.md"
    echo '{"credential_pool":{"openai-codex":[{"refresh_token":"SECRET-REFRESH-XYZ"}]}}' >"${hh}/auth.json"
    printf 'hermes-auditor\nhermes-auditor-bridge\n' >>"${TDIR}/active"
    echo '# reset' >"${CRON}/neurootdel-hermes-reset"
}
run() {
    PATH="${BIN}:${PATH}" NEUROOTDEL_GUARD_CONF="${LIB}/guard.conf" VERIFY_CRON_DIR="$CRON" \
        VERIFY_VAR_LIB="$VARLIB" VERIFY_ETC="$ETC" bash "$V" "$@" >"${TDIR}/out" 2>&1 && RC=0 || RC=$?
}
out_has() { grep -qF -- "$1" "${TDIR}/out"; }
# fails_with <line text> -- that item is ❌ and a fix hint follows it
fails_with() { local a; a=$(grep -A1 -F -- "❌ $1" "${TDIR}/out"); [[ "$a" == *"как починить:"* ]]; }
# hint_has <line text> <word> -- the fix hint under that ❌ names the word
hint_has() { local a; a=$(grep -A1 -F -- "❌ $1" "${TDIR}/out"); [[ "$a" == *"$2"* ]]; }

# --- green workshop ------------------------------------------------------------------------------
build workshop
run
check "workshop green: exit 0"                 test "$RC" -eq 0
check "workshop green: no ❌"                  not grep -q "^❌" "${TDIR}/out"
check "workshop green: stage from guard.conf"  out_has "Проверка этапа: workshop"
check "workshop green: Jarvis service"         out_has "✅ Jarvis: сервис channel-jarvis работает"
check "workshop green: Richard bot getMe"      out_has "✅ Richard: свой бот отвечает Telegram (getMe)"
check "workshop green: memory rotation"        out_has "✅ Ротация памяти по расписанию"
check "workshop green: team-rules linked"      out_has "✅ Jarvis: правила команды подключены (@team-rules.md в CLAUDE.md)"
check "workshop green: Coder not checked"      not out_has "Coder:"
check "workshop green: Auditor not checked"    not out_has "Auditor:"
check "editorial off: «выключено», not ❌"     out_has "⏸ Редакционный контур: выключено"
check "token: never in curl argv"              not grep -qE 'AAHabc|RRHabc' "${TDIR}/curl.argv"
check "token: went through stdin"              grep -q "bot${TOKEN_J}/getMe" "${TDIR}/curl.stdin"
check "token: never in the output"             not grep -qE 'AAHabc|RRHabc' "${TDIR}/out"

# --- each broken item -> ❌ + hint + exit 1 ---------------------------------------------------------
build; printf 'channel-jarvis\n' >"${TDIR}/active"; run
check "richard down: exit 1"                   test "$RC" -eq 1
check "richard down: ❌ with hint"             fails_with "Richard: сервис claude-richard работает"
build; echo "${TOKEN_J%%:*}" >"${TDIR}/dead_bots"; run
check "jarvis bot refused: ❌ with hint"       fails_with "Jarvis: свой бот отвечает Telegram (getMe)"
check "jarvis bot refused: hint names the lesson" hint_has "Jarvis: свой бот" lesson-create-bots.md
build; sed -i 's/^TELEGRAM_ALLOWED_USER_IDS=.*/TELEGRAM_ALLOWED_USER_IDS=777/' "$CR/jarvis/channel.env"; run
check "owner not in allowlist: ❌"             fails_with "Jarvis: владелец в списке доступа бота"
build; sed -i 's/^TELEGRAM_ALLOWED_USER_IDS=.*/TELEGRAM_ALLOWED_USER_IDS=5555/' "$CR/jarvis/channel.env"; run
check "allowlist: 5555 is not owner 555"       fails_with "Jarvis: владелец в списке доступа бота"
build; sed -i '/^TELEGRAM_ALLOWED_CHAT_IDS=/d' "$CR/jarvis/channel.env"; run
check "owner not in chat ids: ❌"              fails_with "Jarvis: владелец в списке доступа бота"
build; printf 'TELEGRAM_BOT_TOKEN=%s\nALLOWED_USERS=%s\n' "$TOKEN_J" "$OWNER" >"${R}/opt/richard/.env"; run
check "Richard on Jarvis's bot: ❌"           fails_with "У каждого агента свой бот"
check "shared bot: exit 1"                     test "$RC" -eq 1
build intensive; mkcoder; mkauditor; printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=%s\n' "$TOKEN_C" "$OWNER" >"$H/.hermes/.env"; run
check "Auditor on Coder's bot: ❌"            fails_with "У каждого агента свой бот"
build; sed -i 's/^OFFSITE_REPO=.*/OFFSITE_REPO=""/' "${LIB}/guard.conf"; run
check "no offsite repo: ❌ «копии вне сервера нет»" fails_with "Копии памяти вне сервера нет"
check "no offsite repo: hint names the setup"   out_has "sudo neurootdel-offsite-setup"
check "no offsite repo: exit 1"                 test "$RC" -eq 1
build; printf 'ERR %s %s push failed\n' "$(date +%s)" "$OTAG" >"$H/backups/offsite/last"; run
check "offsite last run ERR: ❌"                fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; run
check "offsite fresh OK: ✅"                    out_has "✅ Копия памяти вне сервера (GitHub, каждую ночь)"
build; printf 'OK %s %s old\n' "$(( $(date +%s) - 31 * 3600 ))" "$OTAG" >"$H/backups/offsite/last"; run
check "offsite OK older than 30 h: ❌"         fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; printf 'OK 4102444800 %s future\n' "$OTAG" >"$H/backups/offsite/last"; run
check "offsite OK from the future: ❌"         fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; rm "$H/backups/offsite/last"; run
check "offsite never ran: ❌"                  fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; : >"$H/backups/offsite/last"; run
check "offsite empty status: ❌"               fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; printf 'OFF %s - x\n' "$(date +%s)" >"$H/backups/offsite/last"; run
check "offsite status OFF: ❌"                 fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; printf 'OK %s %s of-another-repo\n' "$(date +%s)" "$(printf '%s' git@github.com:owner/old.git | sha256sum | cut -c1-12)" >"$H/backups/offsite/last"; run
check "offsite OK of another repo: ❌"        fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; rm "${CRON}/neurootdel-memory-offsite"; run
check "offsite cron missing: ❌"               fails_with "Копия памяти вне сервера (GitHub, каждую ночь)"
build; rm "$H/.claude-lab/shared/team-rules.md"; run
check "@ path missing: Jarvis ❌"              fails_with "Jarvis: файлы по ссылкам @ из CLAUDE.md существуют (загружаются)"
check "@ path missing: Richard ❌"             fails_with "Richard: общий CLAUDE.md на месте, файлы по ссылкам @ существуют"
build; sed -i '/team-rules.md/d' "$H/.claude-lab/jarvis/.claude/CLAUDE.md"; run
check "team-rules @-line dropped: Jarvis ❌"   fails_with "Jarvis: правила команды подключены (@team-rules.md в CLAUDE.md)"
check "team-rules @-line dropped: other @ still ✅" out_has "✅ Jarvis: файлы по ссылкам @ из CLAUDE.md существуют (загружаются)"
check "team-rules @-line dropped: exit 1"       test "$RC" -eq 1
build; sed -i 's|^@~/.claude-lab/shared/team-rules.md$|# @~/.claude-lab/shared/team-rules.md|' "$H/.claude-lab/jarvis/.claude/CLAUDE.md"; run
check "team-rules @-line commented out: ❌"     fails_with "Jarvis: правила команды подключены"
build; sed -i "s|^@~/.claude-lab/shared/team-rules.md\$|@${H}/.claude-lab/shared/team-rules.md|" "$H/.claude-lab/jarvis/.claude/CLAUDE.md"; run
check "team-rules @-line by full path: ✅"      out_has "✅ Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$H/.claude-lab/jarvis/.claude/CLAUDE.md"; printf '```markdown\n@~/.claude-lab/shared/team-rules.md\n```\n' >>"$H/.claude-lab/jarvis/.claude/CLAUDE.md"; run
check "team-rules @-line only in a code block: ❌" fails_with "Jarvis: правила команды подключены"
J_MD="$H/.claude-lab/jarvis/.claude/CLAUDE.md"
# --solo (AGENT_MODE=solo): team rules and learned practices are references with a pointer, not loaded every turn.
solo_layout() {
    local pl="$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude"
    printf 'AGENT_MODE="solo"\n' >>"${LIB}/guard.conf"
    sed -i 's|^@~/.claude-lab/shared/team-rules.md$|- команда агентов: ~/.claude-lab/shared/team-rules.md|' "$J_MD"
    mkdir -p "${pl}/learned-practices"
    mv "${pl}/rules/learned-practices.md" "${pl}/learned-practices/learned-practices.md"
    printf -- '- опыт: ~/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md\n' >>"$J_MD"
}
build; solo_layout; run
check "solo: references ✅"                     out_has "✅ Jarvis: справочники на месте (правила команды, learned-practices) и названы в CLAUDE.md"
check "solo: no @team-rules demanded"           not out_has "правила команды подключены (@team-rules.md"
check "solo: exit 0"                            test "$RC" -eq 0
build; solo_layout; sed -i '/team-rules.md/d' "$J_MD"; run
check "solo: pointer dropped -> ❌"             fails_with "Jarvis: справочники на месте"
build; solo_layout; rm "$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md"; run
check "solo: learned-practices gone -> ❌"      fails_with "Jarvis: справочники на месте"
build; solo_layout; sed -i '/learned-practices.md$/d' "$J_MD"; run
check "solo: learned-practices pointer dropped -> ❌" fails_with "Jarvis: справочники на месте"
build; solo_layout; sed -i 's|plugin/.claude/learned-practices/learned-practices.md$|plugin/.claude/lp-wrong.md|' "$J_MD"; run
check "solo: wrong learned-practices pointer -> ❌" fails_with "Jarvis: справочники на месте"
build; solo_layout; sed -i '/learned-practices.md$/d' "$J_MD"; P_LP="$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude"
mv "${P_LP}/learned-practices/learned-practices.md" "${P_LP}/rules/learned-practices.md"; run
check "solo: owner copy kept in rules/, no pointer -> ✅" out_has "✅ Jarvis: справочники на месте"
build; solo_layout; sed -i '/learned-practices.md$/d' "$J_MD"; echo lp >"${P_LP}/rules/learned-practices.md"; run
check "solo: both copies, reference not named -> ❌" fails_with "Jarvis: справочники на месте"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '```\nexample\n```\n@~/.claude-lab/shared/team-rules.md\n' >>"$J_MD"; run
check "team-rules @-line after a closed code block: ✅" out_has "✅ Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '````md\n```\n@~/.claude-lab/shared/team-rules.md\n````\n' >>"$J_MD"; run
check "team-rules @-line inside a 4-backtick block after a 3-backtick line: ❌" fails_with "Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '```\n~~~\n@~/.claude-lab/shared/team-rules.md\n```\n' >>"$J_MD"; run
check "team-rules @-line inside a backtick block after a ~~~ line: ❌" fails_with "Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '```\n``` not a close\n@~/.claude-lab/shared/team-rules.md\n```\n' >>"$J_MD"; run
check "team-rules @-line after a fence with text (no close): ❌" fails_with "Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '```example```\n@~/.claude-lab/shared/team-rules.md\n' >>"$J_MD"; run
check "team-rules @-line after an inline triple-backtick line: ✅" out_has "✅ Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '~~~ a`b\n@~/.claude-lab/shared/team-rules.md\n~~~\n' >>"$J_MD"; run
check "team-rules @-line inside a tilde fence with a backtick in info: ❌" fails_with "Jarvis: правила команды подключены"
build; sed -i '/team-rules.md/d' "$J_MD"; printf '~~~~\nx\n~~~~~\n@~/.claude-lab/shared/team-rules.md\r\n' >>"$J_MD"; run
check "team-rules @-line after a longer ~ close, CRLF: ✅" out_has "✅ Jarvis: правила команды подключены"
build intensive; mkcoder; sed -i '/team-rules.md/d' "$H/.claude-lab/coder/.claude/CLAUDE.md"; run
check "team-rules @-line dropped: Coder ❌"     fails_with "Coder: правила команды подключены"
build; rm "$H/.claude-lab/jarvis/.claude/core/rules.md"; run
check "rules missing: ❌"                      fails_with "Jarvis: рабочая папка, CLAUDE.md и правила на месте"
build; rm "$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude/rules/learned-practices.md"; run
check "learned-practices missing: ❌"          fails_with "Jarvis: практики learned-practices подключены"
build; echo '{}' >"$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude/settings.json"; run
check "plugin hooks off: ❌"                   fails_with "Jarvis: хуки включены"
build; echo '{}' >"$H/.claude/settings.json"; run
check "user hooks off: ❌"                     fails_with "Хуки защиты всех сессий"
build; rm -rf "$H/.claude-lab/jarvis/.claude/skills/c"; run
check "skills below expected: ❌"              fails_with "Jarvis: навыки на месте"
build; rm "$H/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/.claude/skills"; run
check "skills not linked into session: ❌"     fails_with "Jarvis: навыки на месте"
build; sed -i '/agent-rules-starter/d' "$H/.claude/CLAUDE.md"; run
check "starter rules missing: ❌"              fails_with "Стартовые правила агентов в общем CLAUDE.md"
build; : >"${TDIR}/crontab"; run
check "memory rotation missing: ❌"            fails_with "Ротация памяти по расписанию"
build; mkdir -p "${VARLIB}/neurootdel-guard"; touch "${VARLIB}/neurootdel-guard/STOP"; run
check "guard stopped: ❌"                      fails_with "Сторож агентов следит"
build; rm "${CRON}/neurootdel-auth-watch"; run
check "auth watch missing: ❌"                 fails_with "Сторож входа в Claude"
build; mkdir -p "$H/backups/memory"; touch "$H/backups/memory/STOP"; run
check "backup stopped: ❌"                     fails_with "Ночной бэкап памяти"
build; touch "${ETC}/neurootdel-root-requests.STOP"; run
check "root requests stopped: ❌"              fails_with "Заявки агентов на root"
build; sed -i 's/^CHANNEL_AGENTS=.*/CHANNEL_AGENTS=""/' "${LIB}/guard.conf"; run
check "guard not watching Jarvis: ❌"          fails_with "Jarvis: сторож следит за агентом"

# --- intensive -----------------------------------------------------------------------------------
build intensive; run
check "intensive, nothing installed: exit 1"   test "$RC" -eq 1
check "intensive: Coder service ❌"            fails_with "Coder: сервис channel-coder работает"
check "intensive: Coder bot ❌"                fails_with "Coder: свой бот отвечает Telegram (getMe)"
check "intensive: Auditor login ❌"            fails_with "Auditor: вход ChatGPT сделан"
build intensive; mkcoder; mkauditor; run
check "intensive green: exit 0"                test "$RC" -eq 0
check "intensive green: no ❌"                 not grep -q "^❌" "${TDIR}/out"
check "intensive green: Auditor bridge"        out_has "✅ Auditor: мост для задач от агентов работает"
SMP="$H/.claude-lab/shared/checklists/samples"
check "samples: one genre on intensive ✅"     out_has "✅ Образцы текстов: 1 из 5 жанров"
build intensive; mkcoder; mkauditor; rm "${SMP}/post.md"; run
check "samples: zero on intensive ❌ with hint" hint_has "Образцы текстов: 0 из 5 жанров" "разложи как образцы"
build intensive; mkcoder; mkauditor; printf '  \n' >"${SMP}/post.md"; echo x >"${SMP}/letter.txt"; run
check "samples: blank file not counted"        out_has "✅ Образцы текстов: 1 из 5 жанров"
build intensive; mkcoder; mkauditor; echo x >"${SMP}/post.txt"; echo y >"${SMP}/post-2.md"; echo z >"${SMP}/Post3.md"; run
check "samples: files of one genre count once" out_has "✅ Образцы текстов: 1 из 5 жанров"
build intensive; mkcoder; mkauditor; echo x >"${SMP}/letter.md"; echo y >"${SMP}/client-reply.md"; run
check "samples: different genres counted"      out_has "✅ Образцы текстов: 3 из 5 жанров"
build; rm "${SMP}/post.md"; run
check "samples: zero on workshop ⏸, not ❌"   out_has "⏸ Образцы текстов: 0 из 5 жанров"
check "samples: zero on workshop keeps exit 0" test "$RC" -eq 0
build; for g in a b c d e f g; do echo t >"${SMP}/${g}.md"; done; run
check "samples: capped at 5"                   out_has "✅ Образцы текстов: 5 из 5 жанров"
build intensive; mkcoder; mkauditor; run
check "intensive green: Coder hooks"           out_has "✅ Coder: хуки включены"
check "intensive: login secret never printed"  not grep -q 'SECRET-REFRESH' "${TDIR}/out"
check "intensive: tokens never in argv"        not grep -qE 'CCHabc|AUDabc' "${TDIR}/curl.argv"
build intensive; mkcoder; mkauditor; echo '{"credential_pool":{}}' >"$H/.hermes/auth.json"; run
check "auditor not logged in: ❌"              fails_with "Auditor: вход ChatGPT сделан"
build intensive; mkcoder; mkauditor; sed -i '/hermes-auditor-bridge/d' "${TDIR}/active"; run
check "bridge down: ❌"                        fails_with "Auditor: мост для задач от агентов работает"
build intensive; mkcoder; mkauditor; rm "${CRON}/neurootdel-hermes-reset"; run
check "auditor reset cron missing: ❌"         fails_with "Auditor: сброс сессии аудитора по расписанию"
build intensive; mkcoder; mkauditor; mkdir -p "$H/.claude-lab/shared/state/hermes-auditor-reset"; touch "$H/.claude-lab/shared/state/hermes-auditor-reset/STOP"; run
check "auditor reset stopped: ❌"              fails_with "Auditor: сброс сессии аудитора по расписанию"
build intensive; mkcoder; mkauditor; sed -i 's/^CHANNEL_AGENTS=.*/CHANNEL_AGENTS="jarvis"/' "${LIB}/guard.conf"; run
check "guard not watching Coder: ❌"           fails_with "Coder: сторож следит за агентом"

# workshop server that already has a Coder bot: Coder is checked too; --stage overrides guard.conf
build workshop; mkcoder; run
check "workshop + Coder here: Coder checked"   out_has "✅ Coder: сервис channel-coder работает"
build workshop; run --stage intensive
check "--stage overrides guard.conf"           out_has "Проверка этапа: intensive"
run --stage big
check "wrong --stage: exit 2"                  test "$RC" -eq 2

# --- editorial on ----------------------------------------------------------------------------------
build; printf 'EDITORIAL_ENABLED=1\nCODEX_CHECK_BIN=~/nope.sh\n' >"$H/.claude-lab/shared/editorial.conf"; run
check "editorial on, skill missing: ❌"        fails_with "Редакционный контур: навык codex-check на месте"
build; printf 'EDITORIAL_ENABLED=1\nCODEX_CHECK_BIN=~/cc.sh\n' >"$H/.claude-lab/shared/editorial.conf"; echo x >"$H/cc.sh"
mkdir -p "$H/.local/bin"; printf '#!/bin/sh\n' >"$H/.local/bin/codex"; chmod +x "$H/.local/bin/codex"; run
check "editorial on, skill + codex: ✅"         out_has "✅ Редакционный контур: Codex установлен"

# --- before the first meeting: core/TONE_OF_VOICE.md is not there yet -> ⚠, not ❌ (#1920) -----------
tov_layout() {
    printf '@core/TONE_OF_VOICE.md\n' >>"$J_MD"
    printf '# USER\n<!-- onboarding:installer-default -->\n' >"$H/.claude-lab/jarvis/.claude/core/USER.md"
}
build; tov_layout; run
check "tone: before the meeting -> ⚠ line"      out_has "⚠ Jarvis: core/TONE_OF_VOICE.md появится после знакомства"
check "tone: before the meeting -> @ check ✅"  out_has "✅ Jarvis: файлы по ссылкам @ из CLAUDE.md существуют"
check "tone: before the meeting -> exit 0"     test "$RC" -eq 0
check "tone: total names the ⚠"                out_has "1 ⚠"
build; tov_layout; sed -i '/onboarding:installer-default/d' "$H/.claude-lab/jarvis/.claude/core/USER.md"; run
check "tone: after the meeting, file gone -> ❌" fails_with "Jarvis: файлы по ссылкам @ из CLAUDE.md существуют"
check "tone: after the meeting -> no ⚠"         not out_has "⚠ Jarvis: core/TONE_OF_VOICE.md"
build; tov_layout; echo tone >"$H/.claude-lab/jarvis/.claude/core/TONE_OF_VOICE.md"; run
check "tone: file there -> no ⚠, exit 0"        bash -c '! grep -qF "⚠" "$0" && [[ "$1" -eq 0 ]]' "${TDIR}/out" "$RC"
build; tov_layout; printf '@core/missing.md\n' >>"$J_MD"; run
check "tone: another @ file missing -> still ❌" fails_with "Jarvis: файлы по ссылкам @ из CLAUDE.md существуют"

# --- --solo without Richard's bot: ⚠ «не ставился», not ❌ (#1920) ----------------------------------
build; solo_layout; printf 'ALLOWED_USERS=%s\n' "$OWNER" >"${R}/opt/richard/.env"; printf 'channel-jarvis\n' >"${TDIR}/active"; run
check "richard skipped (solo, no token): ⚠"    out_has "⚠ Richard не ставился (соло без токена)"
check "richard skipped: no ❌ for Richard"      not out_has "❌ Richard"
check "richard skipped: global CLAUDE.md still checked" out_has "✅ Общий CLAUDE.md на месте"
check "richard skipped: exit 0"                test "$RC" -eq 0
build; solo_layout; rm -f "${R}/opt/richard/.env"; printf 'channel-jarvis\n' >"${TDIR}/active"; run
check "richard skipped (no env file): ⚠"       out_has "⚠ Richard не ставился"
build; solo_layout; printf 'channel-jarvis\n' >"${TDIR}/active"; run
check "solo with Richard's token, service down: ❌" fails_with "Richard: сервис claude-richard работает"
build; printf 'ALLOWED_USERS=%s\n' "$OWNER" >"${R}/opt/richard/.env"; printf 'channel-jarvis\n' >"${TDIR}/active"; run
check "team without Richard's token: ❌, no ⚠"  bash -c 'grep -qF "❌ Richard: свой бот" "$0" && ! grep -qF "⚠ Richard" "$0"' "${TDIR}/out"
if [[ "$(id -u)" -ne 0 ]]; then
    build; solo_layout; printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TOKEN_R" >"${R}/opt/richard/.env"; chmod 000 "${R}/opt/richard/.env"
    printf 'channel-jarvis\n' >"${TDIR}/active"; run; chmod 600 "${R}/opt/richard/.env"
    check "richard env unreadable: no ⚠ (proves nothing)" not out_has "⚠ Richard не ставился"
fi

# --- #2068 decision 2: TEAM installed for one client with only lead + richard (install.sh --roles) -----------
# Jarvis, Coder and Auditor are not chosen: not installed (no workspace, no env), their absence is no ❌; the
# Lead is checked; Richard on his GPT engine (after `mode gpt`) counts as running.
TOKEN_L="555666777:LEAabcdefghijklmnopqrstuvwxyz0123456"
roles_build() {
    build intensive
    rm -rf "$CR/jarvis" "$H/.claude-lab/jarvis"
    sed -i 's/^CHANNEL_AGENTS=.*/CHANNEL_AGENTS=""/' "${LIB}/guard.conf"
    printf 'TEAM_ROLES="lead,richard"\n' >>"${LIB}/guard.conf"
    mkdir -p "$H/.hermes-lead"
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=%s\n' "$TOKEN_L" "$OWNER" >"$H/.hermes-lead/.env"
    printf 'hermes-lead\nhermes-richard\n' >"${TDIR}/active"
}
roles_build; run
check "roles lead,richard: exit 0"                   test "$RC" -eq 0
check "roles lead,richard: no ❌"                    not grep -q "^❌" "${TDIR}/out"
check "roles lead,richard: roles named"              out_has "Роли этого сервера (выбраны при установке): lead,richard"
check "roles lead,richard: Jarvis not chosen, not checked" bash -c 'grep -qF "ℹ Jarvis не выбран" "$1" && ! grep -qF "Jarvis: сервис" "$1"' _ "${TDIR}/out"
check "roles lead,richard: Coder not chosen"         out_has "ℹ Coder не выбран"
check "roles lead,richard: Auditor not chosen"       out_has "ℹ Auditor не выбран"
check "roles lead,richard: Lead checked, green"      out_has "✅ Руководитель: сервис hermes-lead (или claude-lead) работает"
check "roles lead,richard: Lead bot getMe"           out_has "✅ Руководитель: свой бот отвечает Telegram (getMe)"
check "roles lead,richard: Richard on hermes-richard counts" out_has "✅ Richard: сервис claude-richard работает"
check "roles lead,richard: no memory rotation check (Jarvis' scripts)" not out_has "Ротация памяти"
check "roles lead,richard: no lead token in the output" not grep -q 'LEAabc' "${TDIR}/out"
roles_build; printf 'hermes-richard\n' >"${TDIR}/active"; run
check "roles lead,richard, Lead down: exit 1"        test "$RC" -eq 1
check "roles lead,richard, Lead down: ❌ named"       fails_with "Руководитель: сервис hermes-lead (или claude-lead) работает"
roles_build; printf 'hermes-lead\n' >"${TDIR}/active"; run
check "roles lead,richard, doctor down: ❌ Richard"   fails_with "Richard: сервис claude-richard работает"
build; run
check "no selection: no roles line, no Lead section" bash -c '! grep -qF "Роли этого сервера" "$1" && ! grep -qF "Руководитель" "$1"' _ "${TDIR}/out"

# --- D3 (#2068): TEAM on GPT, engine-aware service checks ---------------------------------------------------
# Roles on their GPT engines with no ChatGPT login yet: the GPT unit waits for the login = ⚠ with the reason, never
# ❌; a Claude login that does not start the Claude unit, or a GPT unit that is not there at all, stays ❌.
gpt_build() {   # gpt_build <claude login 0|1> <unit files 0|1>: five roles, nothing running, no ChatGPT login
    build intensive; mkcoder; mkauditor
    printf 'TEAM_ROLES="jarvis,coder,richard,auditor,lead"\n' >>"${LIB}/guard.conf"
    mkdir -p "$H/.hermes-lead"; printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=%s\n' "$TOKEN_L" "$OWNER" >"$H/.hermes-lead/.env"
    echo '{"credential_pool":{}}' >"$H/.hermes/auth.json"
    : >"${TDIR}/active"
    mkdir -p "${ETC}/systemd/system" "${VARLIB}/neurootdel-install"
    if [[ "${1:-0}" == 1 ]]; then mkdir -p "$H/.secrets"; echo 'CLAUDE_CODE_OAUTH_TOKEN=x' >"$H/.secrets/claude-oauth.env"; fi
    if [[ "${2:-1}" == 1 ]]; then
        local u
        for u in hermes-auditor hermes-auditor-bridge hermes-lead; do : >"${ETC}/systemd/system/${u}.service"; done
        printf 'role=jarvis unit=hermes-gpt state=incomplete missing=ChatGPT login (openai-codex in x)\nrole=coder unit=hermes-coder state=incomplete missing=ChatGPT login (openai-codex in x)\nrole=richard unit=hermes-richard state=incomplete missing=ChatGPT login (openai-codex in x)\n' \
            >"${VARLIB}/neurootdel-install/dual-engine.status"
    fi
}
gpt_build 0 1; run
check "D3 GPT no logins: no ❌ at all (bots, files fine)"      not grep -q "^❌" "${TDIR}/out"
check "D3 GPT no logins: exit 0"                               test "$RC" -eq 0
check "D3 GPT no logins: the verdict does not say «установлен полностью»" bash -c '! grep -q "установлен полностью" "$1" && grep -q "роли не запущены до входа" "$1"' _ "${TDIR}/out"
check "D3 GPT no logins: waiting roles named before the verdict" out_has "⏸ Не работают, пока не сделан вход"
for w in "Jarvis: сервис hermes-gpt не запущен: нет входа ChatGPT" "Coder: сервис hermes-coder не запущен: нет входа ChatGPT" \
         "Richard: сервис hermes-richard не запущен: нет входа ChatGPT" "Auditor: сервис hermes-auditor не запущен: нет входа ChatGPT" \
         "Auditor: вход ChatGPT не сделан: нет входа ChatGPT" "Auditor: мост hermes-auditor-bridge не запущен: нет входа ChatGPT" \
         "Руководитель: сервис hermes-lead не запущен: нет входа ChatGPT"; do
    check "D3 GPT no logins: ⚠ ${w%%:*} ${w#*: }" out_has "⚠ ${w}"
done
check "D3 GPT no logins: no Claude unit name as a ❌ (channel-jarvis / channel-coder / claude-richard)" \
    bash -c '! grep -E "^❌.*(channel-jarvis|channel-coder|claude-richard)" "$1"' _ "${TDIR}/out"
gpt_build 0 1; printf 'hermes-gpt\n' >"${TDIR}/active"; run
check "D3 Jarvis running on hermes-gpt: ✅"                    out_has "✅ Jarvis: сервис channel-jarvis работает"
check "D3 Jarvis running on hermes-gpt: no ⚠ for it"           not out_has "Jarvis: сервис hermes-gpt не запущен"
gpt_build 1 1; run
check "D3 Claude login there, Claude units off: ❌ Jarvis"     fails_with "Jarvis: сервис channel-jarvis работает"
check "D3 Claude login there, Claude units off: ❌ Coder"      fails_with "Coder: сервис channel-coder работает"
check "D3 Claude login there, Claude units off: ❌ Richard"    fails_with "Richard: сервис claude-richard работает"
check "D3 Claude login there: Auditor/Lead still ⚠ (GPT only)" bash -c 'grep -qF "⚠ Auditor: сервис hermes-auditor не запущен" "$1" && grep -qF "⚠ Руководитель: сервис hermes-lead не запущен" "$1"' _ "${TDIR}/out"
gpt_build 0 0; run
check "D3 no GPT unit and no status line: ❌ Jarvis"           fails_with "Jarvis: сервис channel-jarvis работает"
check "D3 no GPT unit: ❌ Auditor service"                     fails_with "Auditor: сервис hermes-auditor работает"
check "D3 no GPT unit: ❌ Auditor login"                       fails_with "Auditor: вход ChatGPT сделан"
check "D3 no GPT unit: ❌ Auditor bridge"                      fails_with "Auditor: мост для задач от агентов работает"
check "D3 no GPT unit: ❌ Lead"                                fails_with "Руководитель: сервис hermes-lead (или claude-lead) работает"
gpt_build 0 1; mkdir -p "$H/.hermes-gpt"; echo '{"credential_pool":{"openai-codex":[{"x":1}]}}' >"$H/.hermes-gpt/auth.json"; run
check "D3 logged in but the unit is off: ❌ again (not waiting for login)" fails_with "Jarvis: сервис channel-jarvis работает"

# --- no guard.conf ---------------------------------------------------------------------------------
OUT=$(PATH="${BIN}:${PATH}" NEUROOTDEL_GUARD_CONF="${TDIR}/none" bash "$V" 2>&1) && RC=0 || RC=$?
check "no guard.conf: exit 2"                  test "$RC" -eq 2

# --- #2068 G5: the GPT agents' memory in the nightly backup ---------------------------------------
build intensive; mkcoder; mkauditor; run
check "G5 hermes home, no archive yet: backup line ✅"  out_has "✅ Ночной бэкап берёт память GPT-агентов"
mkdir -p "$H/.hermes-lead" "$H/backups/memory"; echo soul >"$H/.hermes-lead/SOUL.md"; touch -d '-1 hour' "$H/.hermes-lead/SOUL.md"
tar -C "$H" -czf "$H/backups/memory/memory-20261217-0330.tar.gz" .hermes/SOUL.md
run
check "G5 newest archive misses ~/.hermes-lead/SOUL.md: ❌" fails_with "Ночной бэкап берёт память GPT-агентов"
tar -C "$H" -czf "$H/backups/memory/memory-20261217-0331.tar.gz" .hermes/SOUL.md .hermes-lead/SOUL.md
touch -d '+1 min' "$H/backups/memory/memory-20261217-0331.tar.gz"
run
check "G5 newest archive holds every Hermes SOUL.md: ✅" out_has "✅ Ночной бэкап берёт память GPT-агентов"
build workshop; run
check "G5 no Hermes home: no backup line"        not out_has "память GPT-агентов"
check "no guard.conf: says what to do"         grep -q 'Запусти установщик снова' <<<"$OUT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
