#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# #2068 GPT path: the Hermes roles (lead, richard, jarvis-gpt, coder, auditor) get what our live Claude agents have.
# install.sh's REAL main() / install functions on the sandbox of tests/test_install_dual_engine.sh (re-rooted system
# paths, fake systemctl, Hermes CLI stubbed, fake tokens; no root, no network, no real systemd).
#   G1 one GPT model constant (gpt-6.3-astra) for every Hermes role; an old installer default is moved to it, a model
#      the owner picked stays;
#   G2 skills by role: the role's set stays active, the rest goes to <home>/skills-archive with INDEX.md and the index
#      skill meta/skills-archive; a re-run moves nothing again, keeps a skill the owner brought back; cron for the
#      first pass after the engine seeds its skills;
#   G3 onboarding for the lead (and the GPT engine of the main agent jarvis): skill meta/onboarding, ~/business, the
#      SOUL trigger on a missing ~/business/PROFILE.md; the doctor gets none of it;
#   G4 the lead's SOUL follows the role set (team table only installed roles; no executors and no Auditor = the lead
#      works itself with a self-check); the doctor's role names the real main agent (hermes-lead on lead+richard);
#   G6 AGENTS.md (compressed team rules) + handoff.md / decisions.md in every Hermes home, kept on a re-run;
#   G7 the continuity plugin is copied and enabled in every Hermes role;
#   R1 _gpt_first_rerun == _team_gpt_start (+ not --update) over a matrix of states.
# Run: bash tests/test_gpt_parity.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
TOP="$(mktemp -d)"
trap 'rm -rf "${TOP:?}"' EXIT
[[ "$TOP" == /tmp/* || "$TOP" == /home/* ]] || { echo "temp dir must be under /tmp or /home" >&2; exit 1; }
RESULTS="${TOP}/results"; : >"$RESULTS"

# The harness of tests/test_install_dual_engine.sh and the roles sandbox of tests/test_team_roles.sh (read, never edited)
DE="${REPO}/tests/test_install_dual_engine.sh"
TR="${REPO}/tests/test_team_roles.sh"
eval "$(sed -n '/^check() {/,/^# D1: TEAM install/p' "$DE" | sed '$d')"
eval "$(sed -n '/^main_stubs() {/,/^run_main() {/p' "$DE")"
eval "$(sed -n '/^roles_sandbox() {/,/^}/p; /^guard_conf_now() {/p' "$TR")"

HA="home/agent"
# skills of a fresh Hermes home as the engine seeds them (fixture names: two of the lead's set, two of the doctor's,
# the rest belongs to no role)
seed_skills() {   # seed_skills <hermes home> <rel>...
    local hh=$1 rel; shift
    for rel in "$@"; do
        mkdir -p "$hh/skills/$rel"
        printf -- '---\nname: %s\ndescription: fixture skill %s\n---\n# %s\n' "${rel##*/}" "$rel" "$rel" >"$hh/skills/$rel/SKILL.md"
    done
}
SEED=(productivity/docx creative/humanizer software-development/github devops/sdlc-review mlops/fixture-train
      gaming/fixture-chess)
active_of() { (cd "$1/skills" && find . -name SKILL.md | sed 's#^\./##; s#/SKILL.md$##' | sort | paste -sd' ' -); }
archived_of() { (cd "$1/skills-archive" 2>/dev/null && find . -name SKILL.md | sed 's#^\./##; s#/SKILL.md$##' | sort | paste -sd' ' -); }
# the Hermes CLI stub of the harness plus `config get model.default` (the last default line, as the engine keeps one)
model_get_stub() {
    eval "orig_hermes_$(declare -f _hermes_at)"
    _hermes_at() {
        if [[ "${*:2}" == "config get model.default" ]]; then
            printf '%s|%s\n' "$1" "${*:2}" >>"$R/hermes.calls"
            sed -n 's/^  default: //p' "$1/config.yaml" 2>/dev/null | tail -n 1
            return 0
        fi
        orig_hermes__hermes_at "$@"
    }
}

# =============================================================================================================
# P1: the first client's install: --roles lead,richard, no Claude login (GPT start), then a re-run
# =============================================================================================================
(
roles_sandbox
model_get_stub
rm -f "$R/$HA/.claude/.credentials.json" "$R/$HA/.secrets/claude-oauth.env"
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
LH="$R/$HA/.hermes-lead"; DH="$R/$HA/.hermes-richard"
seed_skills "$LH" "${SEED[@]}" meta/fixture-meta
seed_skills "$DH" "${SEED[@]}"
ROLES_ARG="lead,richard"
run_main "$R/out"
show "P1 main --roles lead,richard (no Claude)" "$R/out"
check "P1 main rc 0" test "$MAIN_RC" = 0

# --- G1 ---
check "G1 one constant: GPT_MODEL_DEFAULT=gpt-6.3-astra" test "${GPT_MODEL_DEFAULT:-}" = gpt-6.3-astra
check "G1 lead: model.default gpt-6.3-astra" has "$R/hermes.calls" "${LH}|config set model.default gpt-6.3-astra"
check "G1 doctor: model.default gpt-6.3-astra" has "$R/hermes.calls" "${DH}|config set model.default gpt-6.3-astra"
check "G1 no other GPT model literal in the installer or lib" \
    bash -c '! grep -rnE "gpt-[0-9]+\.[0-9]+-[a-z]+" "$1/install.sh" "$1/lib" | grep -vE "GPT_MODEL_DEFAULT=|GPT_MODEL_OLD_DEFAULTS="' _ "$REPO"

# --- G2 ---
check "G2 lead: active = its set + meta" test "$(active_of "$LH")" = "creative/humanizer meta/fixture-meta meta/onboarding meta/skills-archive productivity/docx"
check "G2 lead: the rest archived" test "$(archived_of "$LH")" = "devops/sdlc-review gaming/fixture-chess mlops/fixture-train software-development/github"
check "G2 lead: INDEX.md names each archived skill with its path" \
    bash -c 'for s in devops/sdlc-review gaming/fixture-chess mlops/fixture-train software-development/github; do grep -qF "\`$s\` ($1/skills-archive/$s/SKILL.md)" "$1/skills-archive/INDEX.md" || exit 1; done' _ "$LH"
check "G2 lead: index skill lists the archive" bash -c 'grep -q "^name: skills-archive" "$1" && grep -qF "mlops/fixture-train" "$1"' _ "$LH/skills/meta/skills-archive/SKILL.md"
check "G2 doctor: active = his set + meta" test "$(active_of "$DH")" = "devops/sdlc-review meta/skills-archive software-development/github"
check "G2 doctor: docx and humanizer archived" bash -c 'test -f "$1/skills-archive/productivity/docx/SKILL.md" -a -f "$1/skills-archive/creative/humanizer/SKILL.md"' _ "$DH"
check "G2 cron: the first pass after the engine seeds its skills" grep -q 'hermes-skills-archive.py --scan' "$R/cron.d/${AGENT_USER}-hermes-skills"
check "G2 role marker in each home" bash -c 'test "$(cat "$1/.neurootdel-role")" = lead -a "$(cat "$2/.neurootdel-role")" = richard' _ "$LH" "$DH"

# --- G3 ---
check "G3 lead: onboarding skill installed" bash -c 'grep -q "^name: onboarding" "$1" && grep -q "сначала изучаешь сам" "$1" && grep -q "только про пробелы" "$1" && grep -q "PROFILE.md" "$1"' _ "$LH/skills/meta/onboarding/SKILL.md"
OB="$LH/skills/meta/onboarding"
check "G3 lead: brief bank shipped next to the skill (same file as the Claude skill)" cmp -s "$OB/references/brief-bank.md" "${REPO}/skills/onboarding/references/brief-bank.md"
check "G3 onboarding = the Claude one: agent name first, knowledge, exam, brief bank" bash -c 'grep -q "Имя агента — первый вопрос знакомства" "$1" && grep -qF "~/knowledge/istochniki/" "$1" && grep -q "^## Шаг 6. Экзамен" "$1" && grep -qF "references/brief-bank.md" "$1" && grep -qF "onboarding-state.md" "$1"' _ "$OB/SKILL.md"
check "G3 onboarding keeps Hermes tools, no Claude-only ones" bash -c 'grep -qF "инструмент \`memory\`" "$1" && grep -qF "\`delegate_task\`" "$1" && ! grep -qE "feedback-note.py|автопамят|субагент|CLAUDE.md" "$1"' _ "$OB/SKILL.md"
check "G3 lead SOUL: onboarding trigger names the agent name and the exam" bash -c 'grep -q "первым вопросом имя агента" "$1" && grep -q "экзамен" "$1"' _ "$LH/SOUL.md"
check "G3 lead SOUL: trigger on a missing ~/business/PROFILE.md" bash -c 'grep -q "^## Знакомство с владельцем" "$1" && grep -qF "~/business/PROFILE.md" "$1" && grep -q "onboarding" "$1"' _ "$LH/SOUL.md"
check "G3 ~/business exists (mode 700)" test "$(stat -c %a "$R/$HA/business")" = 700
check "G3 doctor: no onboarding (skill, SOUL)" bash -c 'test ! -e "$1/skills/meta/onboarding" && ! grep -q "Знакомство с владельцем" "$1/SOUL.md"' _ "$DH"

# --- G4 ---
check "G4 lead SOUL: Доктор row" grep -q '^| Доктор | Richard |' "$LH/SOUL.md"
check "G4 lead SOUL: no rows of roles not installed" not grep -qE '^\| (Маркетолог|Программист|Аудитор) \|' "$LH/SOUL.md"
check "G4 lead SOUL: works itself with a self-check" bash -c 'grep -q "делаешь сам" "$1" && grep -q "проверено, чем" "$1"' _ "$LH/SOUL.md"
check "G4 lead SOUL: never sends to an Auditor that is not here" not grep -qE 'отдаёшь Аудитору|подтверждения Аудитора' "$LH/SOUL.md"
check "G4 lead SOUL: no placeholder or marker left" not grep -q '{{' "$LH/SOUL.md"
check "agent-run: lead SOUL names the tool with its role id" grep -qF "agent-run.py start lead " "$LH/SOUL.md"
check "agent-run: doctor SOUL names the tool with its role id" grep -qF "agent-run.py start richard " "$DH/SOUL.md"
check "G4 doctor SOUL names the real main agent (hermes-lead)" bash -c 'grep -q "Руководитель: основной агент владельца, служба \`hermes-lead\`" "$1"' _ "$DH/SOUL.md"
check "G4 doctor SOUL: no Jarvis / channel-jarvis on this server" not grep -qE 'channel-jarvis|Jarvis|claude-lab/jarvis' "$DH/SOUL.md"

# --- G6 ---
for hh in "$LH" "$DH"; do
    n=${hh##*/}
    check "G6 ${n}: AGENTS.md with the team rules" bash -c 'grep -q "живой след" "$1" && grep -q "Закрываем?" "$1" && grep -q "handoff.md" "$1" && grep -q "15 КБ" "$1" && ! grep -q "{{" "$1"' _ "$hh/AGENTS.md"
    check "G6 ${n}: AGENTS.md under 4 KB (with a real home path)" \
        bash -c 'test "$(sed "s#$2#/home/neurootdel/${2##*/}#g" "$1" 2>/dev/null | wc -c)" -le 4096 -a -s "$1"' _ "$hh/AGENTS.md" "$hh"
    check "G6 ${n}: handoff.md and decisions.md" test -f "$hh/handoff.md" -a -f "$hh/decisions.md"
    check "G6 ${n}: SOUL points to AGENTS.md and handoff.md" bash -c 'grep -qF "$2/AGENTS.md" "$1" && grep -qF "$2/handoff.md" "$1"' _ "$hh/SOUL.md" "$hh"
    # --- G7 ---
    check "G7 ${n}: continuity plugin copied" test -s "$hh/plugins/continuity/__init__.py" -a -s "$hh/plugins/continuity/plugin.yaml"
    check "G7 ${n}: continuity plugin enabled" grep -q "^${hh}|plugins enable continuity" "$R/hermes.calls"
done

# --- re-run: owner's work kept, nothing archived twice ---
printf '# handoff\n- open: client X waits for the price list\n' >"$LH/handoff.md"
mkdir -p "$LH/skills/gaming"; mv "$LH/skills-archive/gaming/fixture-chess" "$LH/skills/gaming/"        # the owner wants it active
seed_skills "$LH" owner/my-own-skill                                      # made later by the owner / the agent
sed -i '/fixture-chess/d' "$LH/skills-archive/INDEX.md"
sum_idx=$(sort "$LH/skills-archive/INDEX.md" | sha256sum)
unset NEUROOTDEL_LEAD_BOT_TOKEN NEUROOTDEL_RICHARD_BOT_TOKEN
ROLES_ARG=""; TEAM_ROLES_SEL=""; LEAD_INSTALLED=0; LEAD_ENGINE_OK=0; RICHARD_BOT_TOKEN=""
run_main "$R/out2"
show "P1 re-run" "$R/out2"
check "P1 re-run: main rc 0" test "$MAIN_RC" = 0
check "G2 re-run: a skill the owner brought back stays active" test -f "$LH/skills/gaming/fixture-chess/SKILL.md"
check "G2 re-run: a skill made later stays active" test -f "$LH/skills/owner/my-own-skill/SKILL.md"
check "G2 re-run: nothing archived twice (INDEX unchanged)" test "$(sort "$LH/skills-archive/INDEX.md" | sha256sum)" = "$sum_idx"
check "G6 re-run: handoff.md kept as the agent wrote it" grep -q 'client X waits' "$LH/handoff.md"
check "G6 re-run: AGENTS.md still there" test -s "$LH/AGENTS.md"
)

# =============================================================================================================
# P2: the whole team (no selection, every input there): jarvis-gpt onboarding, the full table, the doctor as before
# =============================================================================================================
(
fresh; load; model_get_stub
install_lead >"$R/out" 2>&1
install_second_engines >>"$R/out" 2>&1
show "P2 lead + second engines" "$R/out"
GH="$R/$HA/.hermes-gpt"; CH="$R/$HA/.hermes-coder"; LH="$R/$HA/.hermes-lead"; DH="$R/$HA/.hermes-richard"
check "G3 jarvis-gpt (main agent): onboarding skill + SOUL trigger" \
    bash -c 'test -s "$1/skills/meta/onboarding/SKILL.md" && grep -q "^## Знакомство с владельцем" "$1/SOUL.md"' _ "$GH"
check "G3 coder: no onboarding" bash -c 'test ! -e "$1/skills/meta/onboarding" && ! grep -q "Знакомство с владельцем" "$1/SOUL.md"' _ "$CH"
check "G4 lead SOUL (all roles): every row" bash -c 'for r in "Маркетолог | Jarvis" "Программист | Coder" "Доктор | Richard" "Аудитор | Auditor"; do grep -qF "| $r |" "$1" || exit 1; done' _ "$LH/SOUL.md"
check "G4 lead SOUL (all roles): Auditor confirms before the owner gets it" grep -q 'Только после подтверждения Аудитора' "$LH/SOUL.md"
check "G4 lead SOUL (all roles): no self-work branch" not grep -q 'делаешь сам' "$LH/SOUL.md"
check "G4 doctor (jarvis main): channel-jarvis as before" grep -q 'Jarvis: основной агент владельца, служба `channel-jarvis`' "$DH/SOUL.md"
for hh in "$GH" "$CH" "$DH" "$LH"; do
    n=${hh##*/}
    check "G1 ${n}: gpt-6.3-astra" has "$R/hermes.calls" "${hh}|config set model.default gpt-6.3-astra"
    check "G6 ${n}: AGENTS.md + handoff.md + decisions.md" test -s "$hh/AGENTS.md" -a -f "$hh/handoff.md" -a -f "$hh/decisions.md"
    check "G7 ${n}: continuity plugin" test -s "$hh/plugins/continuity/__init__.py"
done
# the Auditor's home gets the same extras (install_auditor calls the same function)
calls_extras() { declare -f install_auditor | grep -q '_hermes_role_extras auditor'; }
check "auditor: install_auditor runs the Hermes role extras" calls_extras
_hermes_role_extras auditor "$R/$HA/.hermes" >>"$R/out" 2>&1
check "G6/G7 auditor (read-only): no AGENTS.md, handoff.md, continuity" \
    test ! -e "$R/$HA/.hermes/AGENTS.md" -a ! -e "$R/$HA/.hermes/handoff.md" -a ! -e "$R/$HA/.hermes/plugins/continuity"
check "G2 auditor: role marker for the skills cron" test "$(cat "$R/$HA/.hermes/.neurootdel-role")" = auditor
check "G3 auditor: no onboarding" test ! -e "$R/$HA/.hermes/skills/meta/onboarding"
)

# =============================================================================================================
# P3: lead + richard + coder (an executor, no Auditor): the lead hands out and checks itself
# =============================================================================================================
(
fresh; load; model_get_stub
TEAM_ROLES_SEL="coder,richard,lead"
tmpf="$R/lead.soul"; _role_soul_render lead "$tmpf"
check "G4 lead+coder: Программист row, no Маркетолог / Аудитор rows" \
    bash -c 'grep -q "^| Программист | Coder |" "$1" && ! grep -qE "^\| (Маркетолог|Аудитор) \|" "$1"' _ "$tmpf"
check "G4 lead+coder: hands out, own check instead of the Auditor" \
    bash -c 'grep -q "Аудитора в этой установке нет" "$1" && ! grep -q "делаешь сам" "$1"' _ "$tmpf"
TEAM_ROLES_SEL="auditor,richard,lead"
_role_soul_render lead "$tmpf"
check "G4 lead+auditor (no executors): works itself, the Auditor checks" \
    bash -c 'grep -q "делаешь сам" "$1" && grep -q "^| Аудитор | Auditor |" "$1" && grep -q "Только после подтверждения Аудитора" "$1"' _ "$tmpf"
# the doctor when the Coder is the main agent (no jarvis, no lead)
TEAM_ROLES_SEL="coder,richard"
render_doctor_role "$tmpf"
check "G4 doctor (coder main): names channel-coder" bash -c 'grep -q "служба \`channel-coder\`" "$1" && ! grep -q "channel-jarvis" "$1"' _ "$tmpf"
# G1: an old installer default is moved, an owner's choice stays
hh="$R/$HA/.hermes-old"; mkdir -p "$hh"; printf 'model:\n  provider: openai-codex\n  default: gpt-6.1-sol\n' >"$hh/config.yaml"
_role_hermes_config "$hh" >/dev/null 2>&1
check "G1 old installer default gpt-6.1-sol -> gpt-6.3-astra" has "$R/hermes.calls" "${hh}|config set model.default gpt-6.3-astra"
hh="$R/$HA/.hermes-own"; mkdir -p "$hh"; printf 'model:\n  provider: openai-codex\n  default: gpt-6.2-astra\n' >"$hh/config.yaml"
_role_hermes_config "$hh" >/dev/null 2>&1
check "G1 a model the owner picked stays" not grep -q "^${hh}|config set model.default" "$R/hermes.calls"
)

# =============================================================================================================
# R1: the GPT-first re-run admits exactly when enable_services takes the GPT path (_team_gpt_start)
# =============================================================================================================
(
fresh; load
mism=""
for solo in 0 1; do for sel in "" "lead,richard" "jarvis,richard"; do for tariff in SOLO TEAM; do for login in 0 1; do
    SOLO=$solo; TEAM_ROLES_SEL=$sel; AZV_TARIFF_ARG=$tariff; UPDATE_MODE=0; PROFILE=default; STAGE=""
    LEAD_BOT_TOKEN="$TOKEN_L"; CODER_INSTALLED=0; AUDITOR_INSTALLED=0
    if (( login )); then good_claude_creds "$R/$HA/.claude/.credentials.json"; else rm -f "$R/$HA/.claude/.credentials.json"; fi
    a=0; _gpt_first_rerun && a=1
    b=0; _team_gpt_start && b=1
    [[ "$a" == "$b" ]] || mism+=" solo=$solo sel=${sel:-none} tariff=$tariff login=$login rerun=$a team_gpt=$b;"
done; done; done; done
[[ -z "$mism" ]] || printf 'R1 mismatches:%s\n' "$mism" >&2
check "R1 _gpt_first_rerun == _team_gpt_start over 24 states" test -z "$mism"
rm -f "$R/$HA/.claude/.credentials.json"; SOLO=1; TEAM_ROLES_SEL="lead,richard"; AZV_TARIFF_ARG=TEAM; UPDATE_MODE=1
check "R1 --update never admitted" not _gpt_first_rerun
)

PASSN=$(grep -c '^ok$' "$RESULTS" || true); FAILN=$(grep -c '^FAIL$' "$RESULTS" || true)
printf '\nPASS=%s FAIL=%s\n' "$PASSN" "$FAILN"
[[ "$FAILN" == 0 ]]
