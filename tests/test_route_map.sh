#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2329  # globals read by sourced fns, overrides
# Tests for the route map and the skills index, no root needed:
#   every role template (main, solo, coder, doctor, auditor, lead, gpt-only) carries one "## Карта: куда идти"
#   section of a bounded size that names the business knowledge, the skills index or the engine's skills tool,
#   G-Brain last and the missing-skill order; Claude roles name core/hot/handoff.md, Hermes roles the engine memory;
#   rendered role files keep no placeholder; skills_index_render writes one line per skill from the frontmatter
#   (folded and plain descriptions, trimmed, .prev/dot dirs skipped); install_skills writes skills-index.md for
#   Jarvis and Coder and a re-run rewrites it; a symlinked index is never written through.
# Run: bash tests/test_route_map.sh [--show DIR]   (--show: leave a rendered CLAUDE.md and skills-index.md in DIR)
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHOW=""
[[ "${1:-}" == --show ]] && SHOW=${2:?--show DIR}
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
has() { grep -qF -- "$2" "$1"; }
not_has() { ! grep -qF -- "$2" "$1"; }
# map_of <file> -- the "## Карта: куда идти" section up to the next "## " heading
map_of() { awk '/^## Карта: куда идти$/{on=1; print; next} on && /^## /{exit} on' "$1"; }

T="${REPO}/templates"
CLAUDE_ROLES=("$T/CLAUDE.md" "$T/coder-CLAUDE.md")
SOLO_T="$T/solo/CLAUDE.md"   # compact list form: the solo turn has a hard weight budget (tests/test_solo_context.sh)
HERMES_ROLES=("$T/auditor-SOUL.md" "$T/lead-SOUL.md" "$T/gpt-only-SOUL.md" "$T/gpt-only-DOCTOR.md")
for f in "${CLAUDE_ROLES[@]}" "${HERMES_ROLES[@]}" "$T/richard-DOCTOR.md"; do
    n=${f#"$T"/}
    map_of "$f" >"${TDIR}/map"
    check "${n}: one map section"            test "$(grep -cx '## Карта: куда идти' "$f")" -eq 1
    check "${n}: map 10-24 lines"            bash -c 'n=$(grep -c . "$0"); [[ $n -ge 10 && $n -le 24 ]]' "${TDIR}/map"
    check "${n}: start from the map"         has "${TDIR}/map" "Каждую задачу начинаешь с этой карты: открываешь только названный файл или раздел, по всем папкам не ищешь."
    check "${n}: business facts in knowledge" grep -qE '~/knowledge/README.md|\{\{HOME\}\}/knowledge/README.md' "${TDIR}/map"
    check "${n}: G-Brain recall last row"     bash -c 'grep "^|" "$0" | tail -n 1 | grep -qF "G-Brain \`recall\`, если подключён"' "${TDIR}/map"
    check "${n}: missing-skill order"         has "${TDIR}/map" "индекс локального архива навыков, если он есть на сервере"
    check "${n}: skill-finder only by owner"  grep -qE 'ставишь только по слову владельца' "${TDIR}/map"
    check "${n}: else own skill via skill-creator" bash -c 'tr "\n" " " <"$0" | grep -qE "не нашлось: предложи +владельцу свой навык.*skill-creator.*даёшь имя и говоришь, как его вызывать"' "${TDIR}/map"
done
for f in "${CLAUDE_ROLES[@]}"; do
    n=${f#"$T"/}
    map_of "$f" >"${TDIR}/map"
    for k in '`core/rules.md`' '`core/hot/handoff.md`' '`core/warm/decisions.md`' '`skills-index.md`' 'автопамять'; do
        check "${n}: map names ${k}"         has "${TDIR}/map" "$k"
    done
done
for f in "${HERMES_ROLES[@]}"; do
    n=${f#"$T"/}
    map_of "$f" >"${TDIR}/map"
    check "${n}: engine memory tool"         has "${TDIR}/map" 'инструмент `memory`'
    case "$n" in
        auditor-SOUL.md|lead-SOUL.md) ;;   # skills row from the install ({{MAIN_SKILLS}}), checked rendered below
        *) check "${n}: engine skills tool"  has "${TDIR}/map" 'инструмент `skills_list`' ;;
    esac
done
for f in "$T/auditor-SOUL.md" "$T/lead-SOUL.md"; do
    map_of "$f" >"${TDIR}/map"
    check "${f#"$T"/}: team open items from the install" has "${TDIR}/map" '| открытое и обещанное команды | {{MAIN_HANDOFF}} |'
    check "${f#"$T"/}: skills row from the install"      has "${TDIR}/map" '| навык | {{MAIN_SKILLS}} |'
    check "${f#"$T"/}: no fixed Jarvis path"             not_has "$f" '.claude-lab/jarvis/'
done
map_of "$T/gpt-only-DOCTOR.md" >"${TDIR}/map"
check "gpt-only-DOCTOR.md: map names the agent unit and its folder" bash -c 'grep -qF "systemctl status {{AGENT_UNIT}}" "$0" && grep -qF "{{AGENT_HERMES_HOME}}" "$0"' "${TDIR}/map"
awk '/^## Карта: куда идти$/{on=1} on && /^$/{exit} on' "$SOLO_T" >"${TDIR}/map"   # ends at the blank line before the @includes
check "solo: one map section"            test "$(grep -cx '## Карта: куда идти' "$SOLO_T")" -eq 1
check "solo: map compact (<=6 lines)"    test "$(grep -c . "${TDIR}/map")" -le 6
check "solo: start from the map"         has "${TDIR}/map" "Начинаешь с карты, открываешь только названное, всё подряд не ищешь."
for k in '`~/knowledge/README.md`' '`skills-index.md`' 'нужного нет: порядок в его шапке'; do
    check "solo: map names ${k}"         has "${TDIR}/map" "$k"
done
check "solo: G-Brain last"               bash -c 'tail -n 1 "$0" | grep -qF "G-Brain \`recall\`, если подключён"' <(grep . "${TDIR}/map")
check "coder: second engine names skills_list" bash -c "awk '/^## Карта: куда идти\$/,/^## Первое/' '$T/coder-CLAUDE.md' | grep -qF 'инструмент \`skills_list\`'"
check "coder: old memory map replaced"   bash -c "! grep -q '^## Карта памяти' '$T/coder-CLAUDE.md'"
check "doctor: map takes the main agent's skills index and handoff from the install" bash -c "grep -qF '{{MAIN_SKILLS}}' '$T/richard-DOCTOR.md' && grep -qF '{{MAIN_HANDOFF}}' '$T/richard-DOCTOR.md'"
check "skill-creator: shipped with its licence" bash -c 'grep -qx "name: skill-creator" "$0/SKILL.md" && grep -q "Apache License" "$0/LICENSE.txt"' "${REPO}/skills/skill-creator"
check "skill-creator: bundled by the installer" grep -qE '^readonly SKILLS_FROM_INSTALLER=\(.*\bskill-creator\b' "${REPO}/install.sh"
check "maps: no fleet names/paths"       bash -c '! grep -liE "edgelab|владимир|vladimir|1815303740|/home/" "$@"' _ \
    "${CLAUDE_ROLES[@]}" "$SOLO_T" "${HERMES_ROLES[@]}" "$T/richard-DOCTOR.md"

# --- installer in a sandbox ------------------------------------------------------------------------------------
FAKE_HOME="${TDIR}/home"
mkdir -p "$FAKE_HOME" "${TDIR}/etc"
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

# rendered role files: no placeholder left
_write_agent_workspace "${TDIR}/ws-main" >/dev/null 2>&1
_write_agent_workspace "${TDIR}/ws-coder" coder >/dev/null 2>&1
SOLO=1 _write_agent_workspace "${TDIR}/ws-solo" >/dev/null 2>&1
render_doctor_role "${TDIR}/DOCTOR.md"
for r in auditor lead jarvis; do _role_soul_render "$r" "${TDIR}/SOUL-${r}.md"; done
for f in ws-main/CLAUDE.md ws-coder/CLAUDE.md ws-solo/CLAUDE.md DOCTOR.md SOUL-auditor.md SOUL-lead.md SOUL-jarvis.md; do
    check "rendered ${f}: map present"     grep -qx '## Карта: куда идти' "${TDIR}/${f}"
    check "rendered ${f}: no placeholder"  bash -c "! grep -q '{{' '${TDIR}/${f}'"
done
check "rendered DOCTOR.md: home path filled" has "${TDIR}/DOCTOR.md" "${FAKE_HOME}/knowledge/README.md"
check "rendered DOCTOR.md: Jarvis skills index named" has "${TDIR}/DOCTOR.md" "${FAKE_HOME}/.claude-lab/jarvis/.claude/skills-index.md"
check "rendered DOCTOR.md: Jarvis handoff named" has "${TDIR}/DOCTOR.md" "${FAKE_HOME}/.claude-lab/jarvis/.claude/core/hot/handoff.md"
for r in auditor lead; do
    check "rendered SOUL-${r}.md: main agent's handoff (Jarvis here)" has "${TDIR}/SOUL-${r}.md" "| открытое и обещанное команды | \`${FAKE_HOME}/.claude-lab/jarvis/.claude/core/hot/handoff.md\` |"
    check "rendered SOUL-${r}.md: main agent's skills index + GPT tool" bash -c 'grep -qF "${FAKE_HOME}/.claude-lab/jarvis/.claude/skills-index.md" "$0" && grep -qF "инструмент \`skills_list\`" "$0"' "${TDIR}/SOUL-${r}.md"
done
# main agent = the Руководитель (no Jarvis chosen): the map follows the install, not a Jarvis path
ORIG_ROLE_SELECTED=$(declare -f role_selected)
role_selected() { [[ "$1" == lead || "$1" == richard ]]; }
_role_soul_render lead "${TDIR}/SOUL-lead-main.md"
_role_soul_render auditor "${TDIR}/SOUL-auditor-main.md"
for f in SOUL-lead-main.md SOUL-auditor-main.md; do
    check "rendered ${f} (lead is main): handoff of the lead's own home" has "${TDIR}/${f}" "| открытое и обещанное команды | \`$(lead_hermes_home)/handoff.md\` |"
    check "rendered ${f} (lead is main): no Jarvis path, no placeholder" bash -c '! grep -qE "claude-lab/jarvis|\{\{" "$0"' "${TDIR}/${f}"
done
eval "$ORIG_ROLE_SELECTED"

# skills_index_render on hand-made skills
S="${TDIR}/skills"; mkdir -p "$S/alpha" "$S/beta" "$S/gamma" "$S/beta.prev" "$S/.staging" "$S/nofm" "$S/empty"
printf -- '---\nname: alpha\ndescription: >\n  Первая строка описания,\n  вторая строка.\n---\n# body\ndescription: not this\n' >"$S/alpha/SKILL.md"
printf -- '---\nname: beta\ndescription: "Короткое описание в кавычках"\n---\n' >"$S/beta/SKILL.md"
printf -- '---\nname: beta-old\ndescription: old\n---\n' >"$S/beta.prev/SKILL.md"
printf -- '---\nname: staged\ndescription: staged\n---\n' >"$S/.staging/SKILL.md"
LONG=$(printf 'слово%.0s ' {1..60})
printf -- '---\nname: gamma\ndescription: %s\nlicense: MIT\n---\n' "$LONG" >"$S/gamma/SKILL.md"
printf -- '# no frontmatter\n' >"$S/nofm/SKILL.md"
skills_index_render "$S" "${TDIR}/idx.md"
check "index: folded description joined" grep -qxF -- '- `alpha`: Первая строка описания, вторая строка.' "${TDIR}/idx.md"
check "index: quotes stripped"           grep -qxF -- '- `beta`: Короткое описание в кавычках' "${TDIR}/idx.md"
check "index: long one trimmed with …"   bash -c 'l=$(grep -F -- "- \`gamma\`: " "$0"); [[ "$l" == *"…" && ${#l} -le 180 ]]' "${TDIR}/idx.md"
check "index: next key not swallowed"    bash -c "! grep -q 'license' '${TDIR}/idx.md'"
check "index: no frontmatter -> name only" grep -qxF -- '- `nofm`' "${TDIR}/idx.md"
check "index: dir without SKILL.md skipped" bash -c "! grep -qF '\`empty\`' '${TDIR}/idx.md'"
check "index: .prev and dot dirs skipped" bash -c "! grep -qE 'beta.prev|staging|beta-old' '${TDIR}/idx.md'"
check "index: one line per skill"        test "$(grep -c '^- `' "${TDIR}/idx.md")" -eq 4
check "index: order 1 archive"           has "${TDIR}/idx.md" "1. индекс локального архива навыков, если он есть на сервере;"
check "index: order 2 skill-finder"      has "${TDIR}/idx.md" "2. skill-finder (skills.sh, со своей проверкой безопасности), ставишь только по слову владельца;"
check "index: order 3 own via skill-creator" has "${TDIR}/idx.md" "навыком \`skill-creator\`, даёшь имя и говоришь, как его вызывать."
mkdir -p "${TDIR}/none"; skills_index_render "${TDIR}/none" "${TDIR}/idx0.md"
check "index: empty dir says so"         grep -qx -- '- навыков нет' "${TDIR}/idx0.md"

# install_skills writes the index for Jarvis and Coder from the real bundled skills
mkdir -p "${FAKE_HOME}/.claude-lab/jarvis/.claude" "${FAKE_HOME}/.claude-lab/coder/.claude"
TPL="${TDIR}/tpl"; mkdir -p "${TPL}/skills"
for s in "${SKILLS_FROM_TEMPLATE[@]}"; do
    mkdir -p "${TPL}/skills/${s}"; printf -- '---\nname: %s\ndescription: шаблонный навык %s\n---\n' "$s" "$s" >"${TPL}/skills/${s}/SKILL.md"
done
TEMPLATE_CLONE_DIR="$TPL"
CODER_INSTALLED=1
install_skills >/dev/null 2>&1
TOTAL=$(( ${#SKILLS_FROM_TEMPLATE[@]} + ${#SKILLS_FROM_INSTALLER[@]} ))
for a in jarvis coder; do
    IDX="${FAKE_HOME}/.claude-lab/${a}/.claude/skills-index.md"
    check "install ${a}: skills-index.md written" test -s "$IDX"
    check "install ${a}: one line per installed skill (${TOTAL})" test "$(grep -c '^- `' "$IDX")" -eq "$TOTAL"
    check "install ${a}: skill-creator installed" test -s "${FAKE_HOME}/.claude-lab/${a}/.claude/skills/skill-creator/SKILL.md"
    check "install ${a}: onboarding described" grep -qE '^- `onboarding`: Знакомство агента с владельцем' "$IDX"
done
mkdir -p "${FAKE_HOME}/.claude-lab/jarvis/.claude/skills/my-own"
printf -- '---\nname: my-own\ndescription: свой навык владельца\n---\n' >"${FAKE_HOME}/.claude-lab/jarvis/.claude/skills/my-own/SKILL.md"
install_skills_index >/dev/null 2>&1
check "re-run: owner's skill in the index" grep -qxF -- '- `my-own`: свой навык владельца' "${FAKE_HOME}/.claude-lab/jarvis/.claude/skills-index.md"
CI="${FAKE_HOME}/.claude-lab/coder/.claude/skills-index.md"
rm -f "$CI"; ln -s "${TDIR}/elsewhere.md" "$CI"
install_skills_index >/dev/null 2>&1
check "symlinked index not written through" test ! -e "${TDIR}/elsewhere.md"

if [[ -n "$SHOW" ]]; then
    mkdir -p "$SHOW"
    cp "${FAKE_HOME}/.claude-lab/jarvis/.claude/skills-index.md" "${SHOW}/skills-index.md"
    cp "${TDIR}/ws-main/CLAUDE.md" "${SHOW}/jarvis-CLAUDE.md"
    cp "${TDIR}/ws-solo/CLAUDE.md" "${SHOW}/solo-CLAUDE.md"
    cp "${TDIR}/DOCTOR.md" "${SHOW}/DOCTOR.md"
    cp "${TDIR}/SOUL-lead.md" "${SHOW}/lead-SOUL.md"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
