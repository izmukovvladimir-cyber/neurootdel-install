#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2329  # globals read by sourced fns, overrides
# Tests for the onboarding interview, no root needed:
#   skills/onboarding/SKILL.md is a working skill (no stub), names the triggers, the steps on the brief bank
#   (materials -> knowledge/ -> interview on gaps -> USER.md/TONE -> G-Brain -> exam), the state file and the safe
#   secrets route; references/brief-bank.md holds the bank without client names or our paths; the agent templates
#   carry the trigger and include TONE_OF_VOICE.md; install.sh marks a fresh USER.md as the installer default (and
#   never touches a filled one) and lays ~/knowledge/; install_skills lays the skill into Jarvis and Coder.
# Run: bash tests/test_onboarding.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
has()   { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qiE -- "$2" "$1"; }

SK="${REPO}/skills/onboarding/SKILL.md"
MARK='<!-- onboarding:installer-default -->'
OLD_LINE='- Edit this file freely -- the agent reads it on every start.'

# --- the skill itself -------------------------------------------------------------------
check "skill: exists"                    test -s "$SK"
check "skill: frontmatter name"          grep -qx 'name: onboarding' "$SK"
check "skill: no stub / Firebase / Day-N" hasnt "$SK" 'stub|firebase|day-n'
check "skill: installer marker trigger"  has "$SK" "$MARK"
check "skill: old-install trigger line"  has "$SK" "$OLD_LINE"
check "skill: TONE_OF_VOICE trigger"     has "$SK" "Нет \`core/TONE_OF_VOICE.md\`"
check "skill: owner request trigger"     has "$SK" "настрой меня"
check "skill: state file"                has "$SK" "core/onboarding-state.md"
check "skill: in-progress checked first" has "$SK" "Проверяется ПЕРВЫМ и независимо от признаков ниже"
check "skill: backups never overwritten" has "$SK" ".bak-<ГГГГММДД-ЧЧММСС>-onboarding"
check "skill: no tone-stub trigger"      bash -c "! grep -n 'TONE_OF_VOICE' '$SK' | grep -qF 'onboarding:installer-default'"
check "skill: existing tone kept"        has "$SK" "Если файл уже есть (в любом режиме"
check "skill: resumable statuses"        bash -c "grep -qF 'in-progress | paused | declined | done' '$SK'"
check "skill: one question at a time"    has "$SK" "Один вопрос за сообщение"
check "skill: name is the first question" has "$SK" "**Имя агента — первый вопрос знакомства.**"
check "skill: name stored in USER.md"    has "$SK" "строкой \`**Имя агента:** <имя>\` под \`**Preferred language:**\`"
check "skill: technical ids unchanged"   has "$SK" "Служебные имена (каталог \`jarvis\`, служба \`channel-jarvis\`) не меняешь"
check "skill: deep unpacking, whole bank" has "$SK" "полная распаковка по всему банку"
check "tpl CLAUDE.md: name from USER.md" has "${REPO}/templates/CLAUDE.md" "Your name is the line \`**Имя агента:**\` in core/USER.md"
check "tpl solo: name from USER.md"      has "${REPO}/templates/solo/CLAUDE.md" "Имя в core/USER.md («**Имя агента:**»), нет: сначала спроси."
check "tpl solo: no forced greeting name" hasnt "${REPO}/templates/solo/CLAUDE.md" "Привет, я \{\{AGENT_NAME"
PREV=0
for b in "## Шаг 1. Материалы" "## Шаг 2. Разбор в \`~/knowledge/\`" "## Шаг 3. Интервью только по пробелам" \
         "## Шаг 4. \`core/USER.md\` и \`core/TONE_OF_VOICE.md\`" "## Шаг 5. Индекс в G-Brain" "## Шаг 6. Экзамен"; do
    AT=$(grep -nF -- "$b" "$SK" | head -n 1 | cut -d: -f1)
    check "skill: step in order: ${b}"   test "${AT:-0}" -gt "$PREV"
    PREV=${AT:-999999}
done
for b in "## Короткий проход (Coder, Доктор, Аудитор)" "## Сервисы и ключи"; do
    check "skill: section ${b}"          has "$SK" "$b"
done
check "skill: full path main assistant only" has "$SK" "| Главный ассистент (тексты, контент, день владельца) | \`~/.claude-lab/jarvis/\` | шаги 1-6 полностью |"
check "skill: doctor/auditor short pass" has "$SK" "| Доктор сервера, Аудитор | домашний каталог, \`~/.hermes\` | короткий проход: роль, границы, отчёты |"
check "skill: voice / call recording"    has "$SK" "Нет материалов — расскажите голосом или пришлите запись созвона"
check "skill: no separate 3-5 texts ask" has "$SK" "Отдельную просьбу «пришли 3-5 текстов для тона» не делаешь"
check "skill: fact with source and date" has "$SK" "Каждый факт со ссылкой на источник и датой"
check "skill: never re-ask materials"    has "$SK" "Что материалы уже ответили, не спрашиваешь никогда"
check "skill: М→С drafts in batches"     has "$SK" "Сверка черновиков М→С пачками"
check "skill: tone from owner materials" has "$SK" "правила тона выводишь из материалов"
check "skill: gbrain skip noted"         has "$SK" "gbrain: не подключён, пропущено"
check "skill: exam pass criteria"        has "$SK" "не меньше 13 из 15 верно по оценке владельца и ни одной выдумки в табу и ценах"
check "skill: exam fail -> gaps, re-exam" has "$SK" "пересдаёшь незачтённые"
check "skill: step statuses"             has "$SK" "materials | digest | interview | exam | done"
check "skill: short enough (<=250 lines)" test "$(wc -l <"$SK")" -le 250
check "skill: names the reference"       has "$SK" "references/brief-bank.md"
BB="${REPO}/skills/onboarding/references/brief-bank.md"
check "bank: exists"                     test -s "$BB"
check "bank: 80 questions A-I"           test "$(grep -cE '^\| [A-I][0-9]+ \|' "$BB")" -eq 80
check "bank: every question flagged"     test "$(grep -cE '^\| [A-I][0-9]+ \|.*\| (М|М→С|С) \|$' "$BB")" -eq 80
check "bank: 15 materials"               test "$(sed -n '/^## 2\./,/^## 3\./p' "$BB" | grep -cE '^\| [0-9]+ \|')" -eq 15
check "bank: 15 exam questions"          test "$(sed -n '/^## 4\./,$p' "$BB" | grep -cE '^\| [0-9]+ \|')" -eq 15
check "bank: pass criteria"              has "$BB" "не меньше 13 из 15 верно"
check "bank: knowledge layout"           has "$BB" "open-questions.md"
check "bank+skill: no client/our names or paths" bash -c "! grep -niE 'наталь|виктори|кравченк|мартынов|школ[аеуы]? (нумеролог|психоанализ)|цайслер|козьяков|edgelab|/home/|client-|zoom \\\`|\\[(Т15|П07|ШБ|МБ|М01|SMM|ПК|Ш15|CL:)' '$BB' '$SK'"
check "skill: no secrets in chat"        has "$SK" "Пароли, токены и ключи в чат НЕ просить и НЕ принимать"
check "skill: secrets file route"        has "$SK" "~/.claude-lab/shared/secrets/<сервис>-api-key"
check "skill: secret check w/o printing" has "$SK" "stat -c '%a'"
CHMOD_AT=$(grep -n '^chmod 600 ~/.claude-lab/shared/secrets/' "$SK" | head -n 1 | cut -d: -f1)
NANO_AT=$(grep -n '^nano ~/.claude-lab/shared/secrets/' "$SK" | head -n 1 | cut -d: -f1)
check "skill: 600 before the key is typed" test "${CHMOD_AT:-0}" -gt 0 -a "${NANO_AT:-0}" -gt "${CHMOD_AT:-0}"
check "skill: marker is no licence to overwrite" has "$SK" "метка разрешает знакомство, но НЕ слепую перезапись"
check "skill: summary before write"      has "$SK" "Только после его «да»"
check "skill: re-run does not overwrite" has "$SK" "Повторный запуск (файл уже заполнен): ничего не затирать"
check "skill: keeps installer fields"    has "$SK" "**Preferred language:**"
check "skill: feedback-note route"       has "$SK" "feedback-note.py <memory dir> add"
check "skill: writes TONE_OF_VOICE.md"   has "$SK" "**\`core/TONE_OF_VOICE.md\`**"
check "skill: no private names/ids/IPs"  hasnt "$SK" 'edgelab|Владимир|Vladimir|Светлан|Гостев|1815303740|izmuk|([0-9]{1,3}\.){3}[0-9]{1,3}'
check "skill: listed in installer"       grep -qE '^readonly SKILLS_FROM_INSTALLER=\(.*\bonboarding\b' "${REPO}/install.sh"

# --- templates: trigger + tone include ---------------------------------------------------
for t in CLAUDE.md coder-CLAUDE.md; do
    f="${REPO}/templates/${t}"
    check "tpl ${t}: installer marker"   has "$f" "$MARK"
    check "tpl ${t}: names the skill"    has "$f" "skills/onboarding/SKILL.md"
    check "tpl ${t}: resume on in-progress" has "$f" "status: in-progress"
    check "tpl ${t}: TONE_OF_VOICE missing" has "$f" "core/TONE_OF_VOICE.md"
    check "tpl ${t}: tone included after USER" \
        bash -c "grep -A1 -x '@core/USER.md' '$f' | grep -qx '@core/TONE_OF_VOICE.md'"
done
check "install.sh: marker in USER.md heredoc" \
    bash -c "grep -A1 -x '# USER.md -- Operator profile' '${REPO}/install.sh' | grep -qxF '$MARK'"
check "install.sh: old line still the same" has "${REPO}/install.sh" "$OLD_LINE"

# --- install.sh in a sandbox -------------------------------------------------------------
FAKE_HOME="${TDIR}/home"
mkdir -p "$FAKE_HOME" "${TDIR}/etc" "${TDIR}/libexec"
sed -e "s#^readonly RICHARD_HOME=.*#readonly RICHARD_HOME=\"${TDIR}/richard\"#" \
    -e "s#/etc/systemd/system/#${TDIR}/systemd/#g" \
    "${REPO}/install.sh" >"${TDIR}/install.sh"

export INSTALL_SH_SOURCED_FOR_TESTING=1
export NEUROOTDEL_TEMPLATES_DIR="${REPO}/templates"
export NEUROOTDEL_INSTALLER_ROOT="$REPO"
# shellcheck disable=SC1091
source "${TDIR}/install.sh"
set +e
apply_install_names new
AGENT_HOME="$FAKE_HOME"
CONFIG_ROOT="${TDIR}/etc"
GUARD_LIB_DIR="${TDIR}/lib"
AGENT_USER="$(id -un)"
as_agent() { "$@"; }
fix_owner() { :; }
install() {    # drop -o/-g/-m: the sandbox user cannot chown to root
    local args=()
    while (($#)); do case $1 in -o|-g|-m) shift 2 ;; *) args+=("$1"); shift ;; esac; done
    command install "${args[@]}"
}
step() { :; }
OPERATOR_NAME="Анна"; OPERATOR_LANGUAGE="Russian"; OPERATOR_TIMEZONE="Asia/Bangkok"; TG_USER_ID="555"

for kind in jarvis coder; do
    WS="${TDIR}/ws-${kind}"
    _write_agent_workspace "$WS" "$kind" >/dev/null 2>&1
    check "ws ${kind}: USER.md marked default" has "${WS}/core/USER.md" "$MARK"
    check "ws ${kind}: USER.md keeps old line" has "${WS}/core/USER.md" "$OLD_LINE"
    check "ws ${kind}: no TONE_OF_VOICE yet"  test ! -e "${WS}/core/TONE_OF_VOICE.md"
    check "ws ${kind}: default name not written as chosen" bash -c "! grep -q 'Имя агента' '${WS}/core/USER.md'"
    check "ws ${kind}: CLAUDE.md trigger"     has "${WS}/CLAUDE.md" "skills/onboarding/SKILL.md"
    check "ws ${kind}: CLAUDE.md tone include" grep -qx '@core/TONE_OF_VOICE.md' "${WS}/CLAUDE.md"
    check "ws ${kind}: no placeholder left"   bash -c "! grep -q '{{' '${WS}/CLAUDE.md'"
    if [[ "$kind" == jarvis ]]; then
        for d in istochniki 01-lichnost 02-produkty 03-klienty 04-konkurenty 05-kontent-ton 06-prodazhi 07-cifry-celi \
                 08-tabu 09-komanda keisy media; do
            check "knowledge: ${d}/"         test -d "${FAKE_HOME}/knowledge/${d}"
        done
        for f in README.md istochniki/README.md media/README.md open-questions.md; do
            check "knowledge: ${f}"          test -s "${FAKE_HOME}/knowledge/${f}"
        done
        check "knowledge: README lists every block" bash -c 'for d in 01-lichnost 09-komanda keisy istochniki; do grep -qF "\`$d/\`" "$0" || exit 1; done' "${FAKE_HOME}/knowledge/README.md"
        echo "- Продукт: курс. [со слов владельца, 2026-12-17]" >>"${FAKE_HOME}/knowledge/README.md"
        cp "${FAKE_HOME}/knowledge/README.md" "${TDIR}/kn.expected"
    else
        check "ws coder: no knowledge of its own" test ! -e "${WS}/knowledge"
    fi
    # A filled profile (what the interview writes) survives a re-run untouched.
    printf '# USER.md -- Operator profile\n\n**Name:** Анна\n**Timezone:** Asia/Bangkok\n**Preferred language:** русский\n\n## Роль агента\n- тексты\n' >"${WS}/core/USER.md"
    cp "${WS}/core/USER.md" "${TDIR}/user-${kind}.expected"
    _write_agent_workspace "$WS" "$kind" >/dev/null 2>&1
    check "ws ${kind}: re-run keeps filled USER.md" cmp -s "${WS}/core/USER.md" "${TDIR}/user-${kind}.expected"
    [[ "$kind" == jarvis ]] && check "knowledge: re-run keeps the owner's text" cmp -s "${FAKE_HOME}/knowledge/README.md" "${TDIR}/kn.expected"
done

# A name the owner gave at install is the chosen name: the main agent's USER.md carries it, Coder's does not.
MAIN_AGENT_NAME="Мира"
_write_agent_workspace "${TDIR}/ws-named" >/dev/null 2>&1
_write_agent_workspace "${TDIR}/ws-named-coder" coder >/dev/null 2>&1
check "named: USER.md keeps the chosen name" grep -qx '\*\*Имя агента:\*\* Мира' "${TDIR}/ws-named/core/USER.md"
check "named: marker still right after header" bash -c "grep -A1 -x '# USER.md -- Operator profile' '${TDIR}/ws-named/core/USER.md' | grep -qxF '$MARK'"
check "named: blank line kept before ## Notes" bash -c "grep -B1 -x '## Notes' '${TDIR}/ws-named/core/USER.md' | head -n 1 | grep -qx ''"
check "named: old-install line still there" has "${TDIR}/ws-named/core/USER.md" "$OLD_LINE"
check "named: coder USER.md has no agent name" bash -c "! grep -q 'Имя агента' '${TDIR}/ws-named-coder/core/USER.md'"
MAIN_AGENT_NAME="Jarvis"

# A symlinked ~/knowledge is never written through.
SAVED_HOME=$AGENT_HOME
AGENT_HOME="${TDIR}/home-link"; mkdir -p "$AGENT_HOME" "${TDIR}/elsewhere"
ln -s "${TDIR}/elsewhere" "${AGENT_HOME}/knowledge"
_write_knowledge_skeleton >/dev/null 2>&1
check "knowledge: symlink not written through" test -z "$(ls -A "${TDIR}/elsewhere")"
AGENT_HOME="${TDIR}/home-file"; mkdir -p "$AGENT_HOME"; : >"${AGENT_HOME}/knowledge"
( set -e; _write_knowledge_skeleton >/dev/null 2>&1; echo survived ) >"${TDIR}/kf.out" 2>&1
check "knowledge: a file in the way warns, never aborts" grep -qx survived "${TDIR}/kf.out"
AGENT_HOME=$SAVED_HOME

# The interview keeps **Preferred language:**; a re-run of install.sh reads it back with its own sed.
LANG_SED=$(grep -o "sed -n 's/^\\\\\*\\\\\*Preferred language:[^']*'" "${REPO}/install.sh" | head -n 1 | sed "s/^sed -n '//; s/'\$//")
check "install.sh: language sed found"  test -n "$LANG_SED"
check "re-run reads language from a filled profile" \
    test "$(sed -n "$LANG_SED" "${TDIR}/ws-jarvis/core/USER.md" | head -n 1)" = "русский"

# install_skills: the new skill reaches Jarvis and Coder.
TPL="${TDIR}/tpl"; mkdir -p "${TPL}/skills"
for s in "${SKILLS_FROM_TEMPLATE[@]}"; do mkdir -p "${TPL}/skills/${s}"; printf -- '---\nname: %s\n---\n' "$s" >"${TPL}/skills/${s}/SKILL.md"; done
TEMPLATE_CLONE_DIR="$TPL"  # fetch_template() reuses a ready clone dir (no network)
CODER_INSTALLED=1
install_skills >/dev/null 2>&1
for a in jarvis coder; do
    check "skills ${a}: onboarding installed" cmp -s "${FAKE_HOME}/.claude-lab/${a}/.claude/skills/onboarding/SKILL.md" "$SK"
    check "skills ${a}: brief bank installed" test -s "${FAKE_HOME}/.claude-lab/${a}/.claude/skills/onboarding/references/brief-bank.md"
done

check "brief bank: the Hermes copy (SOLO GPT build) is byte-identical to the Claude skill's" cmp -s "${REPO}/skills/onboarding/references/brief-bank.md" "${REPO}/templates/hermes-skills/onboarding/references/brief-bank.md"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
