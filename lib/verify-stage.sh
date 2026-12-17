#!/usr/bin/env bash
# verify-stage.sh -- end-of-stage check: what was taught and installed, one line per item, ✅ or ❌,
# and under every ❌ how to fix it. Run by the installer at the end of each stage and by the student
# (sudo neurootdel-verify) or an agent at any time. Reads only; changes nothing on the server.
#
# Stages: workshop = Jarvis + Richard, intensive = + Coder + Auditor. Default: INSTALL_STAGE from
# guard.conf. An agent installed outside the stage (a bot already on this server) is checked too.
# Per agent: service active, own bot answers getMe, owner in the allowlist, workspace, CLAUDE.md and
# rules present, @-paths of CLAUDE.md resolve, the team-rules @-line is there, hooks on, skills. Server: starter rules,
# memory rotation, guard, login watch, backup, the owner's sample texts, root requests. Auditor: Hermes service,
# ChatGPT login, bridge.
# Editorial loop: «выключено» while EDITORIAL_ENABLED=0 (not a failure).
#
# Tokens: read from the env files, sent to curl through stdin (-K -), never argv, never printed.
# Exit: 0 = all ✅, 1 = at least one ❌, 2 = usage / no guard.conf.
# Tests: NEUROOTDEL_GUARD_CONF (guard.conf), VERIFY_CRON_DIR (/etc/cron.d), VERIFY_VAR_LIB (/var/lib),
#        VERIFY_ETC (/etc); systemctl, curl, crontab, jq are taken from PATH.
set -uo pipefail

LIB="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
CONF="${NEUROOTDEL_GUARD_CONF:-$LIB/guard.conf}"
CRON_DIR="${VERIFY_CRON_DIR:-/etc/cron.d}"
VAR_LIB="${VERIFY_VAR_LIB:-/var/lib}"
ETC="${VERIFY_ETC:-/etc}"

usage() { echo "usage: $(basename "$0") [--stage workshop|intensive]" >&2; exit 2; }

STAGE=""
while (($#)); do
    case "$1" in
        --stage) STAGE="${2:-}"; shift ;;
        --stage=*) STAGE="${1#--stage=}" ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
    shift
done

[[ -f "$CONF" ]] || { echo "❌ нет ${CONF}: установщик не дошёл до сторожа. Запусти установщик снова." >&2; exit 2; }
# shellcheck disable=SC1090
. "$CONF"
STAGE="${STAGE:-${INSTALL_STAGE:-workshop}}"
[[ "$STAGE" == workshop || "$STAGE" == intensive ]] || usage

U="${AGENT_USER:-neurootdel}"
H="${AGENT_HOME:-/home/${U}}"
CR="${CONFIG_ROOT:-/etc/vladimir-plugin}"
OWNER="${OWNER_TG_ID:-}"
HERMES_HOME="${H}/.hermes"

PASS=0
FAIL=0
WARN=0
WAITING=()   # roles that cannot run until the owner logs in (⚠, not ❌): named again before the verdict
yes_() { PASS=$((PASS + 1)); printf '✅ %s\n' "$1"; }
no_()  { FAIL=$((FAIL + 1)); printf '❌ %s\n   как починить: %s\n' "$1" "$2"; }
# warn_ <text> -- not a failure: a thing that comes later by itself or was left out on purpose.
warn_() { WARN=$((WARN + 1)); printf '⚠ %s\n' "$1"; }
# waiting_ <role> <text> -- a ⚠ for a role that is installed but does not run until a login is made.
waiting_() { WAITING+=("$1"); warn_ "$2"; }
# check <text> <fix hint> <command...> -- one line of the checklist.
check() {
    local text=$1 hint=$2; shift 2
    if "$@" >/dev/null 2>&1; then yes_ "$text"; else no_ "$text" "$hint"; fi
}
section() { printf '\n%s\n' "$1"; }

# env_get <file> <KEY> -- a value from an env file, quotes and spaces stripped; empty if none.
env_get() {
    [[ -r "$1" ]] || return 0
    sed -n "s/^[[:space:]]*${2}=//p" "$1" | tail -n 1 | tr -d '"'"'"'[:space:]'
}

unit_active() { [[ "$(systemctl is-active "$1" 2>/dev/null)" == active ]]; }

# bot_ok <env_file> -- the bot in that file answers getMe. The URL with the token goes through stdin.
bot_ok() {
    local t resp
    t=$(env_get "$1" TELEGRAM_BOT_TOKEN)
    [[ "$t" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] || return 1
    resp=$(printf 'url = "https://api.telegram.org/bot%s/getMe"\n' "$t" | curl -s -m 15 -K - 2>/dev/null) || return 1
    [[ "$resp" == *'"ok":true'* ]]
}

# owner_in <env_file> <KEY> -- the owner's Telegram id is in that comma/space list.
owner_in() {
    local v
    [[ "$OWNER" =~ ^[0-9]+$ ]] || return 1
    v=$(env_get "$1" "$2")
    [[ ",${v//[[:space:]]/}," == *",${OWNER},"* ]]
}

# owner_in_both <channel.env> -- the owner in both lists: user ids (who may write) and chat ids (where).
owner_in_both() { owner_in "$1" TELEGRAM_ALLOWED_USER_IDS && owner_in "$1" TELEGRAM_ALLOWED_CHAT_IDS; }

# BOT_FILES: "<label>=<env file>" of every agent checked; bots_unique: no two share one bot (same id
# before ':'), two pollers on one bot take each other's messages.
BOT_FILES=()
bots_unique() {
    local pair id seen=" "
    for pair in "${BOT_FILES[@]}"; do
        id=$(env_get "${pair#*=}" TELEGRAM_BOT_TOKEN)
        id="${id%%:*}"
        [[ -n "$id" ]] || continue
        [[ "$seen" == *" ${id} "* ]] && return 1
        seen="${seen}${id} "
    done
    return 0
}

# at_paths_ok <CLAUDE.md> [skip...] -- every "@path" line of the file points at an existing file
# (~ = the agent's home, a relative path is taken from the file's dir); a path written exactly as one
# of <skip> is not checked.
at_paths_ok() {
    local f=$1 dir p s
    shift
    [[ -f "$f" ]] || return 1
    dir=$(dirname "$f")
    while IFS= read -r p; do
        p="${p#@}"
        p="${p%%[[:space:]]*}"
        [[ -n "$p" ]] || continue
        for s in "$@"; do [[ "$p" == "$s" ]] && continue 2; done
        case "$p" in
            "~/"*) p="${H}/${p#\~/}" ;;
            /*) ;;
            *) p="${dir}/${p}" ;;
        esac
        [[ -e "$p" ]] || return 1
    done < <(grep -E '^@[^[:space:]]+' "$f")
    return 0
}

# solo_refs_ok <CLAUDE.md> <plugin dir> -- --solo: shared/team-rules.md exists and CLAUDE.md names it; learned
# practices: the reference, when it is there, is named in CLAUDE.md by its path; without it the owner's copy
# kept in rules/ (it loads every turn, no pointer needed).
solo_refs_ok() {
    local lp="${2}/.claude/learned-practices/learned-practices.md"
    [[ -f "${H}/.claude-lab/shared/team-rules.md" ]] && grep -qF "shared/team-rules.md" "$1" 2>/dev/null || return 1
    if [[ -f "$lp" ]]; then
        grep -qF -e "${lp#"${H}/"}" -e "$lp" "$1" 2>/dev/null
    else
        [[ -f "${2}/.claude/rules/learned-practices.md" ]]
    fi
}

# team_rules_linked <CLAUDE.md> -- a line of its own "@~/.claude-lab/shared/team-rules.md" (or the same
# path written from the agent's home), outside fenced code blocks (an @ there is an example, not loaded). A CLAUDE.md "upgraded" by hand to an old template loses this line,
# and with it rule zero, task closing and paid items; at_paths_ok cannot see a line that is gone.
team_rules_linked() {
    local f=$1 p
    [[ -f "$f" ]] || return 1
    while IFS= read -r p; do
        p="${p#@}"
        p="${p%"${p##*[![:space:]]}"}"
        [[ "$p" == "~/.claude-lab/shared/team-rules.md" || "$p" == "${H}/.claude-lab/shared/team-rules.md" ]] && return 0
    done < <(awk '
        # a fence opens with 3+ ` or ~ (up to 3 spaces in) and closes only with the same char, at least as long,
        # nothing but spaces after it (CommonMark); a line inside a fence is never an @-include
        function run(line, c,    n) { n = 0; while (substr(line, n + 1, 1) == c) n++; return n }
        {
            line = $0; sub(/\r$/, "", line); ind = line; sub(/^ {0,3}/, "", ind)
            ch = substr(ind, 1, 1)
            if (ch == "`" || ch == "~") {
                n = run(ind, ch)
                if (n >= 3) {
                    rest = substr(ind, n + 1)
                    if (!open) {
                        # a ``` line with another ` after it is inline code, not a fence
                        if (!(ch == "`" && index(rest, "`") > 0)) { open = 1; fch = ch; flen = n; next }
                    }
                    if (ch == fch && n >= flen && rest ~ /^[ \t]*$/) { open = 0; next }
                }
            }
            if (!open && line ~ /^@[^[:space:]]+[[:space:]]*$/) print line
        }' "$f")
    return 1
}

# has_all <file> <needle...> -- every needle is in the file.
has_all() {
    local f=$1 n; shift
    [[ -f "$f" ]] || return 1
    for n in "$@"; do grep -qF -- "$n" "$f" || return 1; done
}

# skills_ok <skills_dir> <plugin_root> -- at least SKILLS_EXPECTED skills, linked into the session.
skills_ok() {
    local n
    [[ -d "$1" ]] || return 1
    n=$(find "$1" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) | wc -l)
    [[ "$n" -ge "${SKILLS_EXPECTED:-1}" && -e "${2}/.claude/skills" ]]
}

# starter_ok <CLAUDE.md> -- the starter rules block (or, in an older file, its rule-4 phrase), as the installer checks.
starter_ok() { grep -qF -- "<!-- agent-rules-starter:begin -->" "$1" || grep -qF -- "Понял так" "$1"; }

cron_on() { [[ -f "${CRON_DIR}/$1" && ! -e "$2" ]]; }
# hermes_homes -- the GPT (Hermes) agents' homes of this server that hold a role (SOUL.md), one per line
hermes_homes() { local d; for d in "$H"/.hermes "$H"/.hermes-*; do [[ -d "$d" && ! -L "$d" && -f "$d/SOUL.md" ]] && printf '%s\n' "$d"; done; return 0; }
# hermes_backup_ok -- #2068 G5: the nightly backup takes the GPT agents' memory: the installed memory-backup.sh carries
# the Hermes part, and the newest archive (once there is one) holds the SOUL.md of every Hermes home older than it.
hermes_backup_ok() {
    local last listing d
    grep -q '^HERMES_PARTS=' "$LIB/memory-backup.sh" 2>/dev/null || return 1
    last=$(find "${H}/backups/memory" -maxdepth 1 -name 'memory-*.tar.gz' -type f -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | cut -d' ' -f2-)
    [[ -n "$last" ]] || return 0
    # an archive made before memory-backup.sh was updated could not hold them yet: the next night shows
    [[ "$last" -nt "$LIB/memory-backup.sh" ]] || return 0
    listing=$(tar -tzf "$last" 2>/dev/null) || return 1
    while IFS= read -r d; do
        [[ -n "$d" && ! "$d/SOUL.md" -nt "$last" ]] || continue
        grep -qx "${d#"$H"/}/SOUL.md" <<<"$listing" || return 1
    done <<<"$(hermes_homes)"
}

agent_crontab() {
    if [[ $EUID -eq 0 ]]; then crontab -u "$U" -l 2>/dev/null; else crontab -l 2>/dev/null; fi
}

# offsite_fresh <cron file> <stop> <status> -- the copy is on and its last run is OK, at most 30 h old.
# No run yet (no status) is not a copy: ❌ until the first one (neurootdel-offsite-setup makes it at once).
offsite_fresh() {
    local st t tag rest
    [[ -f "$1" && ! -e "$2" && -f "$3" ]] || return 1
    read -r st t tag rest <"$3" || return 1
    [[ "$st" == OK && "$t" =~ ^[0-9]+$ ]] || return 1
    # The OK must be of the repo in guard.conf now, not of an earlier one.
    [[ "$tag" == "$(printf '%s' "${OFFSITE_REPO:-}" | sha256sum | cut -c1-12)" ]] || return 1
    local now
    now=$(date +%s)
    (( t <= now + 600 && now - t < 30 * 3600 ))
}

listed_in() { [[ " ${2} " == *" ${1} "* ]]; }

auditor_logged_in() {
    jq -e '(.credential_pool["openai-codex"] // []) | length > 0' "${HERMES_HOME}/auth.json" >/dev/null 2>&1
}

# gpt_login_in <hermes home> -- the ChatGPT login (openai-codex) is in that home's auth.json
gpt_login_in() {
    jq -e '(.credential_pool["openai-codex"] // []) | length > 0' "${1}/auth.json" >/dev/null 2>&1
}

# claude_login_here -- a Claude login on this server (the same two places the installer looks at)
claude_login_here() { [[ -s "${H}/.claude/.credentials.json" || -s "${H}/.secrets/claude-oauth.env" ]]; }

# gpt_waits_login <unit> <hermes home> -- the GPT engine is there (its unit file is installed, or dual-engine.status
# names it as missing only the ChatGPT login) and cannot start because the ChatGPT login is not made yet.
gpt_waits_login() {
    gpt_login_in "$2" && return 1
    [[ -e "${ETC}/systemd/system/${1}.service" ]] && return 0
    grep -qE "unit=${1} .*missing=ChatGPT login" "${VAR_LIB}/${U}-install/dual-engine.status" 2>/dev/null
}

# engine_service_check <label> <claude unit> <gpt unit> <gpt home> <fix hint> -- a role that runs on either engine:
# the Claude unit or its GPT unit active = ✅; both off only because there is no ChatGPT login (and no Claude login
# for the Claude unit either) = ⚠ with the reason; anything else = ❌ as before.
engine_service_check() {
    local label=$1 cu=$2 gu=$3 gh=$4 hint=$5
    if unit_active "$cu" || unit_active "$gu"; then
        yes_ "${label}: сервис ${cu} работает"   # either engine counts; the line keeps its text
    elif ! claude_login_here && gpt_waits_login "$gu" "$gh"; then
        waiting_ "$label" "${label}: сервис ${gu} не запущен: нет входа ChatGPT (и входа Claude). Вход по подсказке установщика, затем запусти установщик снова"
    else
        no_ "${label}: сервис ${cu} работает" "$hint"
    fi
}

SUDO_HINT="запусти проверку через sudo: sudo neurootdel-verify"

# --- channel agents (Jarvis, Coder) ---------------------------------------------------------------
check_channel_agent() {
    local agent=$1 label=$2 unit="channel-$1"
    local env="${CR}/${agent}/channel.env" ws="${H}/.claude-lab/${agent}/.claude"
    local plugin="${ws}/dashi-plugin-claude-code/plugin"
    section "${label} (${agent})"
    BOT_FILES+=("${label}=${env}")
    local gpt_unit="hermes-gpt"
    [[ "$agent" == coder ]] && gpt_unit="hermes-coder"
    engine_service_check "$label" "$unit" "$gpt_unit" "${H}/.${gpt_unit}" \
        "после входа в Claude: sudo systemctl restart ${unit}; причина в журнале: sudo journalctl -u ${unit} -n 50"
    check "${label}: свой бот отвечает Telegram (getMe)" \
        "впиши токен своего бота из @BotFather в ${env} (TELEGRAM_BOT_TOKEN), урок docs/lesson-create-bots.md; без доступа к файлу ${SUDO_HINT}" \
        bot_ok "$env"
    check "${label}: владелец в списке доступа бота" \
        "твой id из @userinfobot в TELEGRAM_ALLOWED_USER_IDS и TELEGRAM_ALLOWED_CHAT_IDS файла ${env}, затем sudo systemctl restart ${unit}" \
        owner_in_both "$env"
    check "${label}: рабочая папка, CLAUDE.md и правила на месте" \
        "запусти установщик снова: он допишет недостающие файлы в ${ws}, твои не тронет" \
        ws_files_ok "$ws"
    # core/TONE_OF_VOICE.md is written by the first meeting (onboarding); before it (USER.md still holds the
    # installer's marker) its absence is expected, a ⚠ instead of a ❌.
    local later=()
    if [[ ! -e "${ws}/core/TONE_OF_VOICE.md" ]] && grep -qxF "@core/TONE_OF_VOICE.md" "${ws}/CLAUDE.md" 2>/dev/null \
        && grep -qF "onboarding:installer-default" "${ws}/core/USER.md" 2>/dev/null; then
        later=(core/TONE_OF_VOICE.md)
    fi
    check "${label}: файлы по ссылкам @ из CLAUDE.md существуют (загружаются)" \
        "открой ${ws}/CLAUDE.md, найди строку с @ на несуществующий файл: верни файл или убери строку" \
        at_paths_ok "${ws}/CLAUDE.md" "${later[@]}"
    if ((${#later[@]})); then
        warn_ "${label}: core/TONE_OF_VOICE.md появится после знакомства (агент спросит о тоне в первом разговоре)"
    fi
    if [[ "${AGENT_MODE:-team}" == solo ]]; then
        # --solo: team rules and learned practices are references (Read on demand), not loaded every turn.
        check "${label}: справочники на месте (правила команды, learned-practices) и названы в CLAUDE.md" \
            "запусти установщик снова с --solo: он положит справочники и строку-указатель в ${ws}/CLAUDE.md" \
            solo_refs_ok "${ws}/CLAUDE.md" "$plugin"
    else
        check "${label}: правила команды подключены (@team-rules.md в CLAUDE.md)" \
            "запусти установщик снова: он вернёт в ${ws}/CLAUDE.md строку @~/.claude-lab/shared/team-rules.md" \
            team_rules_linked "${ws}/CLAUDE.md"
        check "${label}: практики learned-practices подключены" \
            "запусти установщик снова: он положит ${plugin}/.claude/rules/learned-practices.md" \
            test -f "${plugin}/.claude/rules/learned-practices.md"
    fi
    check "${label}: хуки включены (проверка фактов, ответ при сбое, сброс памяти перед сжатием)" \
        "запусти установщик снова: шаг хуков пишет ${plugin}/.claude/settings.json" \
        has_all "${plugin}/.claude/settings.json" fact-check-gate.py correction-detector.py fallback-reply-hook.ts precompact-flush.sh learnings-engine.py
    check "${label}: навыки на месте (не меньше ${SKILLS_EXPECTED:-?}) и видны в сессии" \
        "запусти установщик снова: недостающие навыки докопируются в ${ws}/skills" \
        skills_ok "${ws}/skills" "${ws}/dashi-plugin-claude-code"
    check "${label}: сторож следит за агентом" \
        "добавь ${agent} в CHANNEL_AGENTS файла ${CONF} (или запусти установщик снова)" \
        listed_in "$agent" "${CHANNEL_AGENTS:-}"
}

# ws_files_ok <workspace> -- CLAUDE.md and core/rules.md are both there.
ws_files_ok() { [[ -f "${1}/CLAUDE.md" && -f "${1}/core/rules.md" ]]; }

section_server() {
    local guard_stop="${VAR_LIB}/${U}-guard/STOP"
    section "Сервер: правила, память, сторожа"
    check "У каждого агента свой бот (ни один бот не делят двое)" \
        "создай в @BotFather отдельного бота агенту, у которого токен совпал с чужим (урок docs/lesson-create-bots.md), впиши его токен и перезапусти этого агента" \
        bots_unique
    check "Стартовые правила агентов в общем CLAUDE.md" \
        "запусти установщик снова: он допишет блок стартовых правил в ${H}/.claude/CLAUDE.md (с копией)" \
        starter_ok "${H}/.claude/CLAUDE.md"
    check "Правило про пароли и доступы в общем CLAUDE.md" \
        "запусти установщик снова: он допишет блок в ${H}/.claude/CLAUDE.md" \
        has_all "${H}/.claude/CLAUDE.md" "<!-- red-secrets-rule:begin -->"
    check "Хуки защиты всех сессий (опасные команды, защита файлов)" \
        "запусти установщик снова: шаг хуков пишет ${H}/.claude/settings.json" \
        has_all "${H}/.claude/settings.json" block-dangerous.py protect-files.sh compact-open-items-reminder.py
    role_on jarvis && check "Ротация памяти по расписанию (crontab ${U})" \
        "запусти установщик снова; без sudo проверка не видит чужой crontab: ${SUDO_HINT}" \
        bash -c '[[ "$1" == *"memory rotation end"* ]]' _ "$(agent_crontab)"
    check "Ночной сброс сессий агентов" \
        "запусти установщик снова; если стоит стоп: rm ${H}/.claude-lab/shared/state/agents-reset/STOP" \
        cron_on "${U}-agents-reset" "${H}/.claude-lab/shared/state/agents-reset/STOP"
    check "Сторож агентов следит (раз в минуту)" \
        "запусти установщик снова; если стоит стоп: sudo rm ${guard_stop}" \
        cron_on "${U}-agents-guard" "$guard_stop"
    check "Сторож входа в Claude (раз в час)" \
        "запусти установщик снова; если стоит стоп: sudo rm ${VAR_LIB}/${U}-auth-watch/STOP" \
        cron_on "${U}-auth-watch" "${VAR_LIB}/${U}-auth-watch/STOP"
    check "Ночной бэкап памяти" \
        "запусти установщик снова; если стоит стоп: rm ${H}/backups/memory/STOP" \
        cron_on "${U}-memory-backup" "${H}/backups/memory/STOP"
    if [[ -n "$(hermes_homes)" ]]; then
        check "Ночной бэкап берёт память GPT-агентов (дома Hermes, ~/business)" \
            "запусти установщик снова: он обновит ${LIB}/memory-backup.sh; последний архив: ${H}/backups/memory" \
            hermes_backup_ok
    fi
    if [[ -z "${OFFSITE_REPO:-}" ]]; then
        no_ "Копии памяти вне сервера нет (репозиторий GitHub не подключён)" \
            "sudo neurootdel-offsite-setup покажет ключ и 3 шага: приватный репозиторий, ключ в Deploy keys с записью, команда с адресом репозитория"
    else
        check "Копия памяти вне сервера (GitHub, каждую ночь)" \
            "последний прогон не OK или его ещё не было: причина в ${H}/backups/offsite/offsite.log; доступ проверит и сразу выгрузит: sudo neurootdel-offsite-setup ${OFFSITE_REPO}; если стоит стоп: rm ${H}/backups/offsite/STOP" \
            offsite_fresh "${CRON_DIR}/${U}-memory-offsite" "${H}/backups/offsite/STOP" "${H}/backups/offsite/last"
    fi
    samples_line
    check "Заявки агентов на root (раз в минуту)" \
        "запусти установщик снова; если стоит стоп: sudo rm ${ETC}/${U}-root-requests.STOP" \
        cron_on "${U}-root-requests" "${ETC}/${U}-root-requests.STOP"
}

# samples_count <dir> -- genres of the owner's sample texts: the file name is the genre (post.md, post.txt and
# post-2.md are one genre «post»); non-empty .md/.txt other than README.md; at most 5.
samples_count() {
    local d=$1 f g n
    local -A seen=()
    [[ -d "$d" ]] || { echo 0; return; }
    for f in "$d"/*.md "$d"/*.txt; do
        [[ -f "$f" && -s "$f" && "$(basename "$f")" != README.md ]] || continue
        grep -q '[^[:space:]]' "$f" || continue
        g=$(basename "$f"); g="${g%.*}"; g="${g,,}"
        [[ "$g" =~ ^(.*[^-_[:space:]0-9])[-_[:space:]]*[0-9]+$ ]] && g="${BASH_REMATCH[1]}"
        seen["$g"]=1
    done
    n=${#seen[@]}
    ((n > 5)) && n=5
    echo "$n"
}

# samples_line -- «Образцы текстов: N из 5 жанров»: ✅ from one, ❌ at zero on the intensive, ⏸ on the workshop.
samples_line() {
    local d="${H}/.claude-lab/shared/checklists/samples" n
    n=$(samples_count "$d")
    if ((n > 0)); then
        yes_ "Образцы текстов: ${n} из 5 жанров"
    elif [[ "$STAGE" == intensive ]]; then
        no_ "Образцы текстов: 0 из 5 жанров" \
            "перешли агенту 5 своих лучших текстов разных жанров и скажи «разложи как образцы по жанрам»; как устроено: ${d}/README.md"
    else
        printf '⏸ Образцы текстов: 0 из 5 жанров (заполняешь в День 3, раздел про образцы)\n'
    fi
}

# role_on <role> -- the role belongs to this install: guard.conf TEAM_ROLES (install.sh --roles, #2068) names it, or
# there is no selection (every role of the stage, as before). A role not chosen is not installed and not checked.
role_on() { [[ -z "${TEAM_ROLES:-}" || ",${TEAM_ROLES}," == *",$1,"* ]]; }
# not_chosen <label> -- the line for a role the owner did not choose for this client (no error, no warning)
not_chosen() { printf 'ℹ %s не выбран для этого сервера (роли: %s): не ставился и не проверяется\n' "$1" "$TEAM_ROLES"; }

# richard_skipped <env> <unit> -- --solo without Richard's bot: no token in his env file (missing or
# readable and empty; an unreadable one proves nothing) and his service not running.
richard_skipped() {
    [[ "${AGENT_MODE:-team}" == solo ]] || return 1
    [[ ! -e "$1" || -r "$1" ]] || return 1
    [[ -z "$(env_get "$1" TELEGRAM_BOT_TOKEN)" ]] && ! unit_active "$2"
}

check_richard() {
    local env="${RICHARD_ENV:-/opt/richard/.env}" unit="${RICHARD_UNIT:-claude-richard}"
    section "Richard"
    if richard_skipped "$env" "$unit"; then
        warn_ "Richard не ставился (соло без токена). Добавить позже: sudo NEUROOTDEL_RICHARD_BOT_TOKEN=<токен> bash install.sh --solo"
        check "Общий CLAUDE.md на месте, файлы по ссылкам @ существуют" \
            "запусти установщик снова: он восстановит ${H}/.claude/CLAUDE.md" \
            at_paths_ok "${H}/.claude/CLAUDE.md"
        return 0
    fi
    BOT_FILES+=("Richard=${env}")
    # the TEAM mode switch may run him on his GPT engine (hermes-richard): either engine running counts
    engine_service_check "Richard" "$unit" hermes-richard "${H}/.hermes-richard" \
        "после входа в Claude: sudo systemctl restart ${unit}; причина: sudo journalctl -u ${unit} -n 50"
    check "Richard: свой бот отвечает Telegram (getMe)" \
        "впиши токен отдельного бота Richard в ${env} (TELEGRAM_BOT_TOKEN), урок docs/lesson-create-bots.md; без доступа ${SUDO_HINT}" \
        bot_ok "$env"
    check "Richard: владелец в списке доступа бота" \
        "твой id из @userinfobot в ALLOWED_USERS файла ${env}, затем sudo systemctl restart ${unit}" \
        owner_in "$env" ALLOWED_USERS
    check "Richard: общий CLAUDE.md на месте, файлы по ссылкам @ существуют" \
        "запусти установщик снова: он восстановит ${H}/.claude/CLAUDE.md" \
        at_paths_ok "${H}/.claude/CLAUDE.md"
}

check_auditor() {
    local bus="${H}/var/lib/auditor-bus"
    section "Auditor (Hermes)"
    BOT_FILES+=("Auditor=${HERMES_HOME}/.env")
    # installed but waiting for the ChatGPT login = ⚠ (the owner's step), a missing unit stays ❌
    local aud_waits=0
    gpt_waits_login hermes-auditor "$HERMES_HOME" && aud_waits=1
    if (( aud_waits )) && ! unit_active hermes-auditor; then
        waiting_ Auditor "Auditor: сервис hermes-auditor не запущен: нет входа ChatGPT (после входа: sudo systemctl restart hermes-auditor)"
    else
        check "Auditor: сервис hermes-auditor работает" \
            "после входа ChatGPT (урок docs/lesson-auditor.md): sudo systemctl restart hermes-auditor; причина: sudo journalctl -u hermes-auditor -n 50" \
            unit_active hermes-auditor
    fi
    if (( aud_waits )); then
        warn_ "Auditor: вход ChatGPT не сделан: нет входа ChatGPT (урок docs/lesson-auditor.md, команда auth add openai-codex)"
    else
        check "Auditor: вход ChatGPT сделан" \
            "войди своим ChatGPT по уроку docs/lesson-auditor.md (команда auth add openai-codex); без доступа ${SUDO_HINT}" \
            auditor_logged_in
    fi
    check "Auditor: свой бот отвечает Telegram (getMe)" \
        "впиши токен отдельного бота Auditor в ${HERMES_HOME}/.env (TELEGRAM_BOT_TOKEN) или запусти установщик с --stage intensive" \
        bot_ok "${HERMES_HOME}/.env"
    check "Auditor: владелец в списке доступа бота" \
        "твой id из @userinfobot в TELEGRAM_ALLOWED_USERS файла ${HERMES_HOME}/.env, затем sudo systemctl restart hermes-auditor" \
        owner_in "${HERMES_HOME}/.env" TELEGRAM_ALLOWED_USERS
    check "Auditor: роль SOUL.md и плагины проверки на месте" \
        "запусти установщик снова с --stage intensive" \
        bash -c '[[ -f "$1/SOUL.md" && -d "$1/plugins/factcheck" && -d "$1/plugins/secretguard" && -d "$1/plugins/readonly" ]]' _ "$HERMES_HOME"
    check "Auditor: сброс сессии аудитора по расписанию (250k, память сохраняется до сброса)" \
        "запусти установщик снова с --stage intensive; если стоит стоп: rm ${H}/.claude-lab/shared/state/hermes-auditor-reset/STOP" \
        cron_on "${U}-hermes-reset" "${H}/.claude-lab/shared/state/hermes-auditor-reset/STOP"
    if (( aud_waits )) && ! unit_active hermes-auditor && [[ -e "${ETC}/systemd/system/hermes-auditor-bridge.service" ]]; then
        warn_ "Auditor: мост hermes-auditor-bridge не запущен: нет входа ChatGPT у Auditor"
    else
        check "Auditor: мост для задач от агентов работает" \
            "sudo systemctl restart hermes-auditor-bridge; если стоит стоп: rm ${bus}/STOP" \
            bash -c '[[ "$(systemctl is-active hermes-auditor-bridge 2>/dev/null)" == active && -d "$1/inbox" && ! -e "$1/STOP" ]]' _ "$bus"
    fi
}

# check_lead -- the Руководитель (hermes-lead, or claude-lead after `mode claude`): checked when chosen (--roles)
check_lead() {
    local env="${H}/.hermes-lead/.env"
    section "Руководитель (lead)"
    BOT_FILES+=("Lead=${env}")
    if ! unit_active hermes-lead && ! unit_active claude-lead && gpt_waits_login hermes-lead "${H}/.hermes-lead"; then
        waiting_ Руководитель "Руководитель: сервис hermes-lead не запущен: нет входа ChatGPT (после входа: sudo systemctl restart hermes-lead)"
    else
        check "Руководитель: сервис hermes-lead (или claude-lead) работает" \
            "после входа ChatGPT: sudo systemctl restart hermes-lead; причина: sudo journalctl -u hermes-lead -n 50" \
            bash -c 'for u in hermes-lead claude-lead; do [[ "$(systemctl is-active "$u" 2>/dev/null)" == active ]] && exit 0; done; exit 1'
    fi
    check "Руководитель: свой бот отвечает Telegram (getMe)" \
        "впиши токен отдельного бота Руководителя в ${env} (TELEGRAM_BOT_TOKEN), урок docs/lesson-create-bots.md; без доступа ${SUDO_HINT}" \
        bot_ok "$env"
    check "Руководитель: владелец в списке доступа бота" \
        "твой id из @userinfobot в TELEGRAM_ALLOWED_USERS файла ${env}, затем sudo systemctl restart hermes-lead" \
        owner_in "$env" TELEGRAM_ALLOWED_USERS
}

check_editorial() {
    local conf="${H}/.claude-lab/shared/editorial.conf" en bin
    section "Редакционный контур"
    en=$(env_get "$conf" EDITORIAL_ENABLED)
    if [[ "$en" != 1 ]]; then
        printf '⏸ Редакционный контур: выключено (включается по уроку docs/lesson-editorial.md)\n'
        return 0
    fi
    bin=$(env_get "$conf" CODEX_CHECK_BIN)
    bin="${bin/#\~/$H}"
    check "Редакционный контур: навык codex-check на месте" \
        "запусти установщик снова или поправь CODEX_CHECK_BIN в ${conf}" \
        test -f "$bin"
    check "Редакционный контур: Codex установлен" \
        "установи Codex CLI по уроку docs/lesson-editorial.md или поставь EDITORIAL_ENABLED=0 в ${conf}" \
        bash -c 'command -v codex || [[ -x "$1/.local/bin/codex" ]]' _ "$H"
}

# --- run -------------------------------------------------------------------------------------------
printf 'Проверка этапа: %s (%s)\n' "$STAGE" \
    "$([[ "$STAGE" == intensive ]] && echo "Jarvis, Richard, Coder, Auditor" || echo "Jarvis, Richard")"

[[ -z "${TEAM_ROLES:-}" ]] || printf 'Роли этого сервера (выбраны при установке): %s\n' "$TEAM_ROLES"
if role_on jarvis; then check_channel_agent jarvis Jarvis; else not_chosen Jarvis; fi
check_richard
coder_here=0
[[ -n "$(env_get "${CR}/coder/channel.env" TELEGRAM_BOT_TOKEN)" ]] && coder_here=1
if ! role_on coder; then
    not_chosen Coder
elif [[ "$STAGE" == intensive || "$coder_here" == 1 ]]; then
    check_channel_agent coder Coder
fi
auditor_here=0
[[ -f "${HERMES_HOME}/.env" ]] && auditor_here=1
if ! role_on auditor; then
    not_chosen Auditor
elif [[ "$STAGE" == intensive || "$auditor_here" == 1 ]]; then
    check_auditor
fi
if [[ -n "${TEAM_ROLES:-}" ]]; then
    if role_on lead; then check_lead; else not_chosen Руководитель; fi
fi
section_server
check_editorial

printf '\nИтог: %s ✅, %s ❌%s\n' "$PASS" "$FAIL" "$( ((WARN)) && printf ', %s ⚠' "$WARN")"
((${#WAITING[@]})) && printf '⏸ Не работают, пока не сделан вход (ChatGPT или Claude, по движку роли): %s\n' "${WAITING[*]}"
if [[ "$FAIL" -gt 0 ]]; then
    printf 'Почини строки с ❌ по подсказкам и запусти снова: sudo neurootdel-verify\n'
    exit 1
fi
if ((${#WAITING[@]})); then
    printf 'Этап %s установлен, но роли не запущены до входа: %s. Сделай вход по подсказкам установщика и запусти проверку снова.\n' "$STAGE" "${WAITING[*]}"
else
    printf 'Этап %s пройден и установлен полностью.\n' "$STAGE"
fi
exit 0
