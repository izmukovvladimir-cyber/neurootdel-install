#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# #2068, decisions of 17.12.2026: a TEAM install "под запрос клиента" (--roles / NEUROOTDEL_ROLES) and the doctor in
# every build. First client: only the Руководитель (lead) + the doctor (richard), in GPT mode.
#   R1 --roles lead,richard through install.sh's REAL main() (the sandbox and stubs of tests/test_install_dual_engine.sh:
#      re-rooted system paths, fake systemctl with state, Hermes / plugin checkout stubbed, fake tokens): rc 0; only the
#      chosen roles are installed (lead hermes-lead + claude-lead, richard hermes-richard + claude-richard); Jarvis,
#      Coder, Auditor: no unit, no env dir, no workspace, no Hermes home; their tokens are not asked; dual-engine.status
#      says skipped for them; the TEAM-preparation state is gone; guard.conf records TEAM_ROLES and no Jarvis channel;
#   R2 the real mode switch on that install (main agent = lead): `mode gpt` -> hermes-lead + hermes-richard active,
#      claude-* inactive; `mode claude` and back; status names the lead as main agent;
#   R3 refusals before anything changes: --roles lead (no doctor) = "доктор обязателен"; an unknown role; a chosen role
#      without its bot token; --roles on a server installed with every role; --stage that contradicts the roles;
#   R4 roles added later: a re-run with --roles lead,richard,coder on top of R1 adds the Coder (both engines) and
#      leaves the lead's and the doctor's units, memory, login and tokens as they were; a narrower list keeps them;
#   R5 no selection: role_selected is true for every role, guard.conf has no TEAM_ROLES line (as before), MAIN_AGENT jarvis;
#   R6 (H1) --roles lead,richard on a server with NO Claude login (no ~/.claude/.credentials.json, no token file: the
#      first client, ChatGPT only): rc 0 and the team starts in GPT mode: hermes-lead + hermes-richard enabled and
#      active, claude-lead installed but not required (complete, the login deferred), claude-* off, mode file gpt, no
#      TEAM-preparation state, `status` rc 0 mode=gpt, `mode gpt` already; `mode claude` refused (rc 4, "нет входа в
#      Claude: сначала войдите", nothing changed; an unusable credentials file the same); once a Claude login is there
#      `mode claude` moves both roles and `mode gpt` brings them back; guard.conf MAIN_AGENT is the lead.
# Run: bash tests/test_team_roles.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
TOP="$(mktemp -d)"
trap 'rm -rf "${TOP:?}"' EXIT
[[ "$TOP" == /tmp/* || "$TOP" == /home/* ]] || { echo "temp dir must be under /tmp or /home" >&2; exit 1; }
RESULTS="${TOP}/results"; : >"$RESULTS"

# The harness of tests/test_install_dual_engine.sh, taken from it verbatim (read, never edited): check/has/not, the
# fake tokens, the receipt key, fresh/load/sw/... and main_stubs/run_main.
DE="${REPO}/tests/test_install_dual_engine.sh"
eval "$(sed -n '/^check() {/,/^# D1: TEAM install/p' "$DE" | sed '$d')"
eval "$(sed -n '/^main_stubs() {/,/^run_main() {/p' "$DE")"
eval "$(sed -n '/^PREP() {/p' "$DE")"
UNITS_OF() { (cd "$(SD)" && ls -1 ./*.service 2>/dev/null | sed 's#^\./##; s#\.service$##' | sort | paste -sd' ' -); }

# roles_sandbox -- a fresh server with nothing of Jarvis, Coder or the Auditor (fresh() lays fixtures for all five)
roles_sandbox() {
    fresh; load
    rm -rf "$R/etc/plugin/jarvis" "$R/etc/plugin/coder" "$R/home/agent/.hermes" "$R/home/agent/.hermes-gpt" \
        "$R/home/agent/.hermes-coder" "$R/home/agent/.claude-auditor"
    # a first install: the lead and the doctor get their tokens from the env file, nothing of them on the server yet
    rm -f "$R/home/agent/.hermes-lead/.env" "$R/opt/richard/.env"
    printf 'CLAUDE_MODEL=claude-sonnet-5-5\n' >"$R/opt/richard/.env"
    eval "orig_$(declare -f collect_inputs)"
    eval "orig_$(declare -f install_jarvis)"
    eval "orig_$(declare -f install_coder)"
    eval "orig_$(declare -f install_auditor)"
    eval "orig_$(declare -f install_skills)"
    eval "orig_$(declare -f install_memory_cron)"
    eval "orig_$(declare -f enable_services)"
    main_stubs
    collect_inputs() { orig_collect_inputs; }
    install_jarvis() { orig_install_jarvis; }
    install_coder() { orig_install_coder; }
    install_auditor() { orig_install_auditor; }
    install_skills() { orig_install_skills; }
    install_memory_cron() { orig_install_memory_cron; }
    enable_services() { orig_enable_services; }
    # the doctor's primary engine (install_richard: the pinned claude-code-telegram) stays stubbed; it writes his token
    # where the real one does, so the second engine finds it
    install_richard() { printf 'TELEGRAM_BOT_TOKEN=%s\nALLOWED_USERS=555\nCLAUDE_MODEL=claude-sonnet-5-5\n' "$RICHARD_BOT_TOKEN" >"${RICHARD_HOME}/.env"; }
    _retire_legacy_gateway() { return 0; }
    # guard.conf as install_guard writes it (render_guard_conf, real), inside main where the run's state lives
    install_guard() { guard_conf_now; }
    CODER_INSTALLED=0; AUDITOR_INSTALLED=0; RICHARD_BOT_TOKEN=""; RICHARD_SKIPPED=0; JARVIS_BOT_TOKEN=""
    UPDATE_MODE=0; SOLO=0; STAGE_ARG=""; ROLES_ARG=""; TEAM_ROLES_SEL=""; PROFILE=default
    export NEUROOTDEL_TG_USER_ID=555 NEUROOTDEL_NONINTERACTIVE=1
    unset NEUROOTDEL_JARVIS_BOT_TOKEN NEUROOTDEL_CODER_BOT_TOKEN NEUROOTDEL_AUDITOR_BOT_TOKEN NEUROOTDEL_STAGE \
        NEUROOTDEL_LEAD_BOT_TOKEN NEUROOTDEL_RICHARD_BOT_TOKEN NEUROOTDEL_ROLES
}
# guard_conf_now -- guard.conf as install_guard would write it at the end of this run (render_guard_conf, real)
guard_conf_now() { mkdir -p "$GUARD_LIB_DIR"; render_guard_conf "${GUARD_LIB_DIR}/guard.conf" >"$R/guard.new" && mv "$R/guard.new" "${GUARD_LIB_DIR}/guard.conf"; }
# switch_conf -- the switch's guard.conf of the sandbox gets the recorded selection (install_guard puts it into the lib dir)
switch_conf() { grep -q '^TEAM_ROLES=' "$R/guard.conf" || grep '^TEAM_ROLES=' "${GUARD_LIB_DIR}/guard.conf" >>"$R/guard.conf"; }
absent() { [[ ! -e "$1" && ! -L "$1" ]]; }
# real_guards -- the engine guard and the tariff gate of install.sh as they are (main_stubs stubs them)
real_guards() { eval "$(sed -n '/^azv_engine_guard() {/,/^}/p; /^azv_tariff_gate() {/,/^}/p' "$R/install.sh")"
    _azv_receipt_pub() { printf '%s' "$R/lib/azv-receipt.pub"; }   # the sandbox receipt: its key, its machine
    AZV_MACHINE_ID_FILE="$R/etc/machine-id"; }

# =============================================================================================================
# R1 + R2 + R4: lead + richard, the switch, then the Coder added
# =============================================================================================================
(
roles_sandbox
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
ROLES_ARG="lead,richard"
run_main "$R/out"
show "R1 main --roles lead,richard" "$R/out"
check "R1 --roles lead,richard: main rc 0" test "$MAIN_RC" = 0
check "R1 the selection is logged" grep -q 'Roles of this install: richard,lead' "$R/out"
check "R1 stage intensive (the lead is a TEAM role)" grep -q 'Install stage: intensive, chosen roles: richard,lead' "$R/out"
check "R1 the lead's units: hermes-lead + claude-lead" test -f "$(SD)/hermes-lead.service" -a -f "$(SD)/claude-lead.service"
check "R1 the doctor's units: claude-richard + hermes-richard" test -f "$(SD)/claude-richard.service" -a -f "$(SD)/hermes-richard.service"
check "R1 exactly these four units (nothing of jarvis/coder/auditor)" test "$(UNITS_OF)" = "claude-lead claude-richard hermes-lead hermes-richard"
for d in "$R/etc/plugin/jarvis" "$R/etc/plugin/coder" "$R/home/agent/.claude-lab/jarvis" "$R/home/agent/.claude-lab/coder" \
        "$R/home/agent/.hermes-gpt" "$R/home/agent/.hermes-coder" "$R/home/agent/.claude-auditor" \
        "$R/home/agent/.hermes/.env" "$R/home/agent/.hermes/SOUL.md"; do
    check "R1 not installed: ${d#"$R"}" absent "$d"
done
check "R1 status: jarvis skipped" grep -qx 'role=jarvis unit=hermes-gpt state=skipped (role not enabled)' "$(statusf)"
check "R1 status: coder skipped" grep -qx 'role=coder unit=hermes-coder state=skipped (role not enabled)' "$(statusf)"
check "R1 status: auditor skipped" grep -qx 'role=auditor unit=claude-auditor state=skipped (role not enabled)' "$(statusf)"
check "R1 status: lead complete" grep -qx 'role=lead unit=claude-lead state=complete' "$(statusf)"
check "R1 status: richard complete" grep -qx 'role=richard unit=hermes-richard state=complete' "$(statusf)"
check "R1 TEAM-preparation state gone (switch open)" test ! -e "$(PREP)"
check "R1 tokens of roles not chosen never asked" not grep -qE 'Jarvis needs|Coder needs|Auditor needs|NEUROOTDEL_(JARVIS|CODER|AUDITOR)_BOT_TOKEN' "$R/out"
check "R1 the doctor's GPT engine carries HIS token" has "$R/home/agent/.hermes-richard/.env" "TELEGRAM_BOT_TOKEN=${TOKEN_R}"
check "R1 the lead's .env carries ITS token" grep -qx "TELEGRAM_BOT_TOKEN=${TOKEN_L}" "$R/home/agent/.hermes-lead/.env"
check "R1 enabled: hermes-lead and claude-richard, not channel-jarvis" bash -c 'test -e "$1/enabled-hermes-lead" -a -e "$1/enabled-claude-richard" -a ! -e "$1/enabled-channel-jarvis"' _ "$R/fake"
check "R1 no token in the installer output" no_token_in "$R/out"
check "R1 guard.conf records the roles" grep -qx 'TEAM_ROLES="richard,lead"' "${GUARD_LIB_DIR}/guard.conf"
check "R1 guard.conf: no Jarvis channel to watch" grep -qx 'CHANNEL_AGENTS=""' "${GUARD_LIB_DIR}/guard.conf"
check "R1 guard.conf: MAIN_AGENT is the lead (Jarvis not chosen)" grep -qx 'MAIN_AGENT="lead"' "${GUARD_LIB_DIR}/guard.conf"
check "R1 with a Claude login: no GPT start, no mode file written" bash -c '! grep -q "every chosen role starts on its GPT engine" "$1" && test ! -e "$2"' _ "$R/out" "$AZV_MODE_FILE"

# --- R2 the real switch, main agent = lead ---
switch_conf
rc=0; sw status >"$R/st0" 2>&1 || rc=$?
show "R2 status before" "$R/st0"
check "R2 status: the lead is the main agent (its mode heads the status), jarvis not installed" \
    bash -c 'head -n1 "$1" | grep -qx "mode=gpt" && grep -qx "role=jarvis engine=none (not installed)" "$1"' _ "$R/st0"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "R2 mode gpt (rc $rc)" "$R/sw1"
check "R2 mode gpt: rc 0" test "$rc" = 0
check "R2 mode gpt: the doctor moved to hermes-richard" grep -q 'richard claude-richard->hermes-richard' "$R/sw1"
check "R2 mode gpt: hermes-lead + hermes-richard active" bash -c 'test -e "$1/active-hermes-lead" -a -e "$1/active-hermes-richard"' _ "$R/fake"
check "R2 mode gpt: claude-lead + claude-richard inactive and disabled" \
    bash -c 'test ! -e "$1/active-claude-lead" -a ! -e "$1/active-claude-richard" -a ! -e "$1/enabled-claude-lead" -a ! -e "$1/enabled-claude-richard"' _ "$R/fake"
check "R2 mode gpt: no jarvis unit touched" not grep -qE 'channel-jarvis|hermes-gpt' "$R/fake/calls"
rc=0; sw gpt >"$R/sw2" 2>&1 || rc=$?
check "R2 mode gpt again: rc 0 already" bash -c '[[ "$1" == 0 ]] && grep -q "already in mode gpt" "$2"' _ "$rc" "$R/sw2"
rc=0; sw claude >"$R/sw3" 2>&1 || rc=$?
show "R2 mode claude (rc $rc)" "$R/sw3"
check "R2 mode claude: rc 0" test "$rc" = 0
check "R2 mode claude: claude-lead + claude-richard active, hermes-* off" \
    bash -c 'test -e "$1/active-claude-lead" -a -e "$1/active-claude-richard" -a ! -e "$1/active-hermes-lead" -a ! -e "$1/active-hermes-richard"' _ "$R/fake"
rc=0; sw gpt >"$R/sw4" 2>&1 || rc=$?
check "R2 back to gpt: rc 0, both roles on hermes" \
    bash -c '[[ "$2" == 0 ]] && test -e "$1/active-hermes-lead" -a -e "$1/active-hermes-richard" -a ! -e "$1/active-claude-lead" -a ! -e "$1/active-claude-richard"' _ "$R/fake" "$rc"

# --- R4 the Coder added on top (a later request of the client) ---
mkdir -p "$R/home/agent/.hermes-lead/memories" "$R/home/agent/.hermes-richard/memories"
printf 'lead remembers the client\n' >"$R/home/agent/.hermes-lead/memories/MEMORY.md"
printf 'doctor remembers the server\n' >"$R/home/agent/.hermes-richard/memories/MEMORY.md"
mkdir -p "$R/home/agent/.hermes-coder"; good_hermes_auth "$R/home/agent/.hermes-coder/auth.json"   # the owner's login there
sum_before=$(cd "$R" && sha256sum etc/systemd/system/hermes-lead.service etc/systemd/system/claude-lead.service \
    etc/systemd/system/hermes-richard.service etc/systemd/system/claude-richard.service home/agent/.hermes-lead/.env \
    home/agent/.hermes-lead/auth.json home/agent/.hermes-richard/.env home/agent/.hermes-richard/auth.json \
    home/agent/.hermes-lead/memories/MEMORY.md home/agent/.hermes-richard/memories/MEMORY.md opt/richard/.env)
unset NEUROOTDEL_LEAD_BOT_TOKEN NEUROOTDEL_RICHARD_BOT_TOKEN   # a re-run: their tokens are on the server
export NEUROOTDEL_CODER_BOT_TOKEN="$TOKEN_C"
ROLES_ARG="lead,richard,coder"; TEAM_ROLES_SEL=""; CODER_INSTALLED=0; LEAD_INSTALLED=0; LEAD_ENGINE_OK=0; RICHARD_BOT_TOKEN=""
run_main "$R/out4"
show "R4 main --roles lead,richard,coder" "$R/out4"
check "R4 add coder: main rc 0" test "$MAIN_RC" = 0
check "R4 add coder: selection = coder,richard,lead" grep -q 'Roles of this install: coder,richard,lead' "$R/out4"
check "R4 add coder: channel-coder + hermes-coder installed" test -f "$(SD)/channel-coder.service" -a -f "$(SD)/hermes-coder.service"
check "R4 add coder: still no jarvis / auditor unit" bash -c '! ls "$1" | grep -qE "^(channel-jarvis|hermes-gpt|hermes-auditor|claude-auditor)\.service$"' _ "$(SD)"
check "R4 add coder: status coder complete, lead + richard complete" \
    bash -c 'grep -qx "role=coder unit=hermes-coder state=complete" "$1" && grep -qx "role=lead unit=claude-lead state=complete" "$1" && grep -qx "role=richard unit=hermes-richard state=complete" "$1"' _ "$(statusf)"
sum_after=$(cd "$R" && sha256sum etc/systemd/system/hermes-lead.service etc/systemd/system/claude-lead.service \
    etc/systemd/system/hermes-richard.service etc/systemd/system/claude-richard.service home/agent/.hermes-lead/.env \
    home/agent/.hermes-lead/auth.json home/agent/.hermes-richard/.env home/agent/.hermes-richard/auth.json \
    home/agent/.hermes-lead/memories/MEMORY.md home/agent/.hermes-richard/memories/MEMORY.md opt/richard/.env)
check "R4 add coder: units, tokens, logins and memory of lead + richard byte for byte as before" test "$sum_before" = "$sum_after"
check "R4 add coder: the running engines of lead + richard untouched (GPT mode kept: no enable of their Claude engines)" \
    bash -c 'test -e "$1/active-hermes-lead" -a -e "$1/active-hermes-richard" -a ! -e "$1/enabled-claude-lead" -a ! -e "$1/enabled-claude-richard"' _ "$R/fake"
check "R4 guard.conf: TEAM_ROLES now coder,richard,lead" grep -qx 'TEAM_ROLES="coder,richard,lead"' "${GUARD_LIB_DIR}/guard.conf"
check "R4 guard.conf: the Coder is a watched channel, Jarvis is not" grep -qx 'CHANNEL_AGENTS="coder"' "${GUARD_LIB_DIR}/guard.conf"
# a narrower list later never drops an installed role
TEAM_ROLES_SEL=""; ROLES_ARG="richard"
resolve_team_roles >"$R/out5" 2>&1
check "R4 narrower --roles richard: the installed roles stay (selection coder,richard,lead)" test "$TEAM_ROLES_SEL" = "coder,richard,lead"
check "R4 narrower --roles richard: says so" grep -q 'Roles already installed here stay' "$R/out5"
# no --roles on a re-run: the recorded selection
TEAM_ROLES_SEL=""; ROLES_ARG=""
resolve_team_roles >"$R/out6" 2>&1
check "R4 re-run without --roles: the recorded selection" test "$TEAM_ROLES_SEL" = "coder,richard,lead"
)

# =============================================================================================================
# R3: refusals, nothing changed
# =============================================================================================================
refused() {   # refused <label> <text> -- main stopped (rc 1) with <text>, before any team engine
    check "$1: rc 1" test "$MAIN_RC" = 1
    check "$1: says '$2'" grep -qF -- "$2" "$R/out"
    check "$1: nothing installed (no unit, no TEAM state, no status)" \
        bash -c 'test -z "$(ls "$1" | grep -E "^(hermes-lead|claude-lead|hermes-richard|hermes-gpt|channel-jarvis)\.service$")" -a ! -e "$2" -a ! -e "$3"' _ "$(SD)" "$(PREP)" "$(statusf)"
}
(
roles_sandbox
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
ROLES_ARG="lead"
run_main "$R/out"; show "R3 --roles lead" "$R/out"
refused "R3 --roles lead (no doctor)" "Доктор обязателен"
check "R3 --roles lead: the fix is named (--roles lead,richard)" grep -qF -- '--roles lead,richard' "$R/out"
)
(
roles_sandbox
export NEUROOTDEL_ROLES="lead,richard,boss" NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
run_main "$R/out"; show "R3 unknown role (env file)" "$R/out"
refused "R3 NEUROOTDEL_ROLES with an unknown role" "'boss' is not a role"
)
(
roles_sandbox
export NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"   # the lead is chosen, its bot is not given
ROLES_ARG="lead,richard"
run_main "$R/out"; show "R3 chosen lead without its token" "$R/out"
refused "R3 chosen lead without its bot token" "NEUROOTDEL_LEAD_BOT_TOKEN"
)
(
roles_sandbox
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L"   # the doctor is chosen, his bot is not given
ROLES_ARG="lead,richard"
run_main "$R/out"; show "R3 doctor without his token" "$R/out"
refused "R3 chosen doctor without his bot token" "NEUROOTDEL_RICHARD_BOT_TOKEN"
)
(
roles_sandbox
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R" NEUROOTDEL_STAGE=workshop
ROLES_ARG="lead,richard"
run_main "$R/out"; show "R3 stage contradicts roles" "$R/out"
refused "R3 --stage workshop with the lead chosen" "does not match the chosen roles"
)
(
roles_sandbox
# a server installed before with every role (guard.conf has a stage, no selection): --roles cannot narrow it
mkdir -p "$GUARD_LIB_DIR"; printf 'INSTALL_STAGE="intensive"\n' >"${GUARD_LIB_DIR}/guard.conf"
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
ROLES_ARG="lead,richard"
run_main "$R/out"; show "R3 full server narrowed" "$R/out"
refused "R3 --roles on a server installed with every role" "cannot narrow it"
)

# =============================================================================================================
# R5: no selection = every role, guard.conf as before
# =============================================================================================================
(
fresh; load
TEAM_ROLES_SEL=""; ROLES_ARG=""; unset NEUROOTDEL_ROLES
resolve_team_roles >/dev/null 2>&1
ok5=1; for r in jarvis coder richard auditor lead; do role_selected "$r" || ok5=0; done
check "R5 no --roles: every role selected" test "$ok5" = 1
check "R5 no --roles: jarvis' second engine still part of the team" _second_engine_role_on jarvis
STAGE=intensive
render_guard_conf "" >"$R/g5"
check "R5 no --roles: guard.conf without TEAM_ROLES" not grep -q 'TEAM_ROLES' "$R/g5"
check "R5 no --roles: CHANNEL_AGENTS as before (jarvis coder)" grep -qx 'CHANNEL_AGENTS="jarvis coder"' "$R/g5"
check "R5 no --roles: MAIN_AGENT jarvis as before" grep -qx 'MAIN_AGENT="jarvis"' "$R/g5"
rm -f "$R/home/agent/.claude/.credentials.json"
check "R5 no --roles, no Claude login: no GPT start (unchanged)" not _team_gpt_start
)

# =============================================================================================================
# R6 (#2068 H1): lead + richard, no Claude login on the server -> the team starts in GPT mode
# =============================================================================================================
(
roles_sandbox
rm -f "$R/home/agent/.claude/.credentials.json" "$R/home/agent/.secrets/claude-oauth.env"
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
ROLES_ARG="lead,richard"
run_main "$R/out"
show "R6 main --roles lead,richard, no Claude login" "$R/out"
check "R6 no Claude login: main rc 0" test "$MAIN_RC" = 0
check "R6 no Claude login: the installer says the team starts on GPT" grep -q 'every chosen role starts on its GPT engine (mode gpt)' "$R/out"
check "R6 no Claude login: the four units installed (claude-lead too, for a later mode claude)" \
    test "$(UNITS_OF)" = "claude-lead claude-richard hermes-lead hermes-richard"
check "R6 no Claude login: status lead complete, the Claude login deferred" \
    grep -qx 'role=lead unit=claude-lead state=complete degraded=Claude login not there yet (GPT mode: mode claude refuses until the owner logs in)' "$(statusf)"
check "R6 no Claude login: status richard complete" grep -qx 'role=richard unit=hermes-richard state=complete' "$(statusf)"
check "R6 no Claude login: TEAM-preparation state gone" test ! -e "$(PREP)"
check "R6 no Claude login: hermes-lead + hermes-richard enabled and active" \
    bash -c 'test -e "$1/enabled-hermes-lead" -a -e "$1/active-hermes-lead" -a -e "$1/enabled-hermes-richard" -a -e "$1/active-hermes-richard"' _ "$R/fake"
check "R6 no Claude login: claude-lead + claude-richard neither enabled nor active" \
    bash -c 'test ! -e "$1/enabled-claude-lead" -a ! -e "$1/active-claude-lead" -a ! -e "$1/enabled-claude-richard" -a ! -e "$1/active-claude-richard"' _ "$R/fake"
check "R6 no Claude login: mode file records gpt" bash -c 'test "$(head -n1 "$1")" = gpt' _ "$AZV_MODE_FILE"
check "R6 no Claude login: guard.conf MAIN_AGENT is the lead" grep -qx 'MAIN_AGENT="lead"' "${GUARD_LIB_DIR}/guard.conf"
check "R6 no Claude login: no token in the installer output" no_token_in "$R/out"

switch_conf
rc=0; sw status >"$R/st6" 2>&1 || rc=$?
show "R6 status (rc $rc)" "$R/st6"
check "R6 status: rc 0, mode=gpt, no stale record" bash -c '[[ "$1" == 0 ]] && head -n1 "$2" | grep -qx "mode=gpt"' _ "$rc" "$R/st6"
check "R6 status: the doctor runs hermes-richard" grep -q '^role=richard engine=gpt unit=hermes-richard state=enabled/active' "$R/st6"
check "R6 status: the lead runs hermes-lead" grep -q '^role=lead engine=gpt unit=hermes-lead state=enabled/active' "$R/st6"
rc=0; sw gpt >"$R/sw6a" 2>&1 || rc=$?
show "R6 mode gpt (rc $rc)" "$R/sw6a"
check "R6 mode gpt: rc 0 already" bash -c '[[ "$1" == 0 ]] && grep -q "already in mode gpt" "$2"' _ "$rc" "$R/sw6a"
units6=$(cd "$R/fake" && ls -1 enabled-* active-* 2>/dev/null | sort | paste -sd' ' -)
rc=0; sw claude >"$R/sw6b" 2>&1 || rc=$?
show "R6 mode claude without a login (rc $rc)" "$R/sw6b"
check "R6 mode claude, no login: refused rc 4" test "$rc" = 4
check "R6 mode claude, no login: says 'нет входа в Claude: сначала войдите'" grep -qF 'нет входа в Claude: сначала войдите' "$R/sw6b"
check "R6 mode claude, no login: nothing changed (units, mode file, no unfinished switch, no backup)" \
    bash -c 'test "$(cd "$1/fake" && ls -1 enabled-* active-* 2>/dev/null | sort | paste -sd" " -)" = "$2" -a "$(head -n1 "$3")" = gpt \
        -a ! -e "$(dirname "$3")/switch-unfinished" -a ! -e "$(dirname "$3")/backups"' _ "$R" "$units6" "$AZV_MODE_FILE"
printf '{}\n' >"$R/home/agent/.claude/.credentials.json"
rc=0; sw claude >"$R/sw6c" 2>&1 || rc=$?
check "R6 mode claude, an unusable credentials file: refused rc 4 the same way" \
    bash -c '[[ "$1" == 4 ]] && grep -qF "нет входа в Claude: сначала войдите" "$2"' _ "$rc" "$R/sw6c"
good_claude_creds "$R/home/agent/.claude/.credentials.json"
rc=0; sw claude >"$R/sw6d" 2>&1 || rc=$?
show "R6 mode claude after the login (rc $rc)" "$R/sw6d"
check "R6 mode claude after the login: rc 0" test "$rc" = 0
check "R6 mode claude after the login: claude-lead + claude-richard active, hermes-* off" \
    bash -c 'test -e "$1/active-claude-lead" -a -e "$1/active-claude-richard" -a ! -e "$1/active-hermes-lead" -a ! -e "$1/active-hermes-richard"' _ "$R/fake"
check "R6 mode claude after the login: mode file claude" bash -c 'test "$(head -n1 "$1")" = claude' _ "$AZV_MODE_FILE"
check "R6 no secret in the switch output" no_secret_in "$R/sw6d"
rc=0; sw gpt >"$R/sw6e" 2>&1 || rc=$?
check "R6 back to gpt: rc 0, both roles on hermes" \
    bash -c '[[ "$2" == 0 ]] && test -e "$1/active-hermes-lead" -a -e "$1/active-hermes-richard" -a ! -e "$1/active-claude-lead" -a ! -e "$1/active-claude-richard"' _ "$R/fake" "$rc"
)

# =============================================================================================================
# R7 (#2068 D2, the live install of the first client): --roles lead,richard, NO Claude login AND no ChatGPT login yet
# (pass 1), the receipt stored, the REAL engine guard and tariff gate (azv_engine_guard / azv_tariff_gate). Pass 1 must
# not record mode gpt while the chosen roles' GPT engines are incomplete; pass 2 after the ChatGPT logins goes through
# (no "Сначала верни режим Claude") and records gpt with hermes-lead + hermes-richard active. Then mode gpt is there and
# a GPT-first re-run (no Claude on the server) with --roles lead,richard,coder is allowed and adds the Coder, GPT kept,
# no Claude unit started. A default install (no selection) on a gpt server keeps today's refusal.
# =============================================================================================================
(
roles_sandbox
real_guards
rm -f "$R/home/agent/.claude/.credentials.json" "$R/home/agent/.secrets/claude-oauth.env" \
    "$R/home/agent/.hermes-lead/auth.json" "$R/home/agent/.hermes-richard/auth.json"
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R"
ROLES_ARG="lead,richard"
run_main "$R/out1"
show "R7 pass 1 (no Claude, no ChatGPT login)" "$R/out1"
check "R7 pass 1: main rc 0" test "$MAIN_RC" = 0
check "R7 pass 1: the lead incomplete, its ChatGPT login named" \
    grep -q '^role=lead unit=claude-lead state=incomplete missing=.*ChatGPT login of the primary engine hermes-lead' "$(statusf)"
check "R7 pass 1: mode gpt NOT recorded while the GPT engines are incomplete" \
    bash -c 'test ! -e "$1" || test "$(head -n1 "$1")" != gpt' _ "$AZV_MODE_FILE"
check "R7 pass 1: says why the mode is not recorded" grep -q 'mode gpt NOT recorded' "$R/out1"
check "R7 pass 1: no Claude unit enabled or active" \
    bash -c 'test ! -e "$1/enabled-claude-lead" -a ! -e "$1/active-claude-lead" -a ! -e "$1/enabled-claude-richard" -a ! -e "$1/active-claude-richard"' _ "$R/fake"
# the owner places the ChatGPT logins, then runs the installer again (tokens are on the server now)
good_hermes_auth "$R/home/agent/.hermes-lead/auth.json"
mkdir -p "$R/home/agent/.hermes-richard"; good_hermes_auth "$R/home/agent/.hermes-richard/auth.json"
unset NEUROOTDEL_LEAD_BOT_TOKEN NEUROOTDEL_RICHARD_BOT_TOKEN
TEAM_ROLES_SEL=""; LEAD_INSTALLED=0; LEAD_ENGINE_OK=0; RICHARD_BOT_TOKEN=""
run_main "$R/out2"
show "R7 pass 2 (ChatGPT logins placed)" "$R/out2"
check "R7 pass 2: main rc 0" test "$MAIN_RC" = 0
check "R7 pass 2: not refused by the mode guard" not grep -q 'Сначала верни режим Claude' "$R/out2"
check "R7 pass 2: mode file records gpt" bash -c 'test "$(head -n1 "$1")" = gpt' _ "$AZV_MODE_FILE"
check "R7 pass 2: hermes-lead + hermes-richard enabled and active" \
    bash -c 'test -e "$1/enabled-hermes-lead" -a -e "$1/active-hermes-lead" -a -e "$1/enabled-hermes-richard" -a -e "$1/active-hermes-richard"' _ "$R/fake"
check "R7 pass 2: status lead + richard complete" \
    bash -c 'grep -q "^role=lead unit=claude-lead state=complete" "$1" && grep -qx "role=richard unit=hermes-richard state=complete" "$1"' _ "$(statusf)"
check "R7 pass 2: TEAM-preparation state gone" test ! -e "$(PREP)"
# --- a GPT-first re-run on mode gpt adds the Coder ("по запросу") ---
mkdir -p "$R/etc/plugin/coder" "$R/home/agent/.hermes-coder"; good_hermes_auth "$R/home/agent/.hermes-coder/auth.json"
export NEUROOTDEL_CODER_BOT_TOKEN="$TOKEN_C"
ROLES_ARG="lead,richard,coder"; TEAM_ROLES_SEL=""; CODER_INSTALLED=0; LEAD_INSTALLED=0; LEAD_ENGINE_OK=0; RICHARD_BOT_TOKEN=""
run_main "$R/out3"
show "R7 GPT-first re-run --roles lead,richard,coder" "$R/out3"
check "R7 re-run on mode gpt: main rc 0" test "$MAIN_RC" = 0
check "R7 re-run on mode gpt: the guard lets it through (says so)" grep -q 'Режим GPT сохраняется' "$R/out3"
check "R7 re-run on mode gpt: not refused" not grep -q 'Сначала верни режим Claude' "$R/out3"
check "R7 re-run on mode gpt: hermes-coder installed, enabled and active" \
    bash -c 'test -f "$2/hermes-coder.service" -a -e "$1/enabled-hermes-coder" -a -e "$1/active-hermes-coder"' _ "$R/fake" "$(SD)"
check "R7 re-run on mode gpt: mode stays gpt" bash -c 'test "$(head -n1 "$1")" = gpt' _ "$AZV_MODE_FILE"
check "R7 re-run on mode gpt: lead + doctor still on hermes" \
    bash -c 'test -e "$1/active-hermes-lead" -a -e "$1/active-hermes-richard"' _ "$R/fake"
check "R7 re-run on mode gpt: no Claude unit enabled or active" \
    bash -c '! ls "$1" | grep -qE "^(enabled|active)-(claude-|channel-)"' _ "$R/fake"
check "R7 re-run on mode gpt: guard.conf TEAM_ROLES coder,richard,lead" grep -qx 'TEAM_ROLES="coder,richard,lead"' "${GUARD_LIB_DIR}/guard.conf"
# --- with a Claude login on the server the old guard holds (it can switch back first) ---
good_claude_creds "$R/home/agent/.claude/.credentials.json"
TEAM_ROLES_SEL=""; ROLES_ARG=""; CODER_INSTALLED=0; LEAD_INSTALLED=0; LEAD_ENGINE_OK=0; RICHARD_BOT_TOKEN=""
run_main "$R/out4"
show "R7 re-run on mode gpt with a Claude login" "$R/out4"
check "R7 Claude login + mode gpt: refused as before" \
    bash -c '[[ "$1" == 1 ]] && grep -q "Сначала верни режим Claude" "$2"' _ "$MAIN_RC" "$R/out4"
)
(
# a default install (no role selection) on a server in mode gpt: refused as before, even without a Claude login
roles_sandbox
real_guards
rm -f "$R/home/agent/.claude/.credentials.json"
mkdir -p "$(dirname "$AZV_MODE_FILE")"; printf 'gpt\n' >"$AZV_MODE_FILE"
run_main "$R/out5"
show "R7 default install on mode gpt" "$R/out5"
check "R7 default install on mode gpt: refused as before" \
    bash -c '[[ "$1" == 1 ]] && grep -q "Сначала верни режим Claude" "$2"' _ "$MAIN_RC" "$R/out5"
)

# =============================================================================================================
# R8 (#2068 D4): memory preflight of a role selection (each role runs its own Hermes gateway in GPT mode): ~2 GB base +
# 0.5 GB per role. 5 roles on a 4 GB host (MemTotal ~3.8 GB, no swap: the live host froze at load 110) are refused
# before anything is installed, with the numbers; NEUROOTDEL_SKIP_MEM_CHECK=1 lets it through with a warning;
# 2 roles on 8 GB pass silently; no selection = no check (default installs as before).
# =============================================================================================================
(
fresh; load
_mem_total_mb() { printf '3900\n'; }
TEAM_ROLES_SEL="jarvis,coder,richard,auditor,lead"; UPDATE_MODE=0; unset NEUROOTDEL_SKIP_MEM_CHECK
rc=0; ( team_mem_preflight ) >"$R/m1" 2>&1 || rc=$?
show "R8 5 roles on 4 GB (rc $rc)" "$R/m1"
check "R8 5 roles on 4 GB: refused" test "$rc" != 0
check "R8 5 roles on 4 GB: says the need (4.5 GB) and what is there (3.8 GB) in Russian" \
    bash -c 'grep -q "Не хватает памяти" "$1" && grep -q "4\.5 ГБ" "$1" && grep -q "3\.8 ГБ" "$1"' _ "$R/m1"
check "R8 5 roles on 4 GB: names the override" grep -q 'NEUROOTDEL_SKIP_MEM_CHECK=1' "$R/m1"
rc=0; ( NEUROOTDEL_SKIP_MEM_CHECK=1 team_mem_preflight ) >"$R/m2" 2>&1 || rc=$?
check "R8 override NEUROOTDEL_SKIP_MEM_CHECK=1: goes on, with a warning" bash -c '[[ "$1" == 0 ]] && grep -q "Не хватает памяти" "$2"' _ "$rc" "$R/m2"
_mem_total_mb() { printf '7900\n'; }
TEAM_ROLES_SEL="richard,lead"
rc=0; ( team_mem_preflight ) >"$R/m3" 2>&1 || rc=$?
check "R8 2 roles on 8 GB: passes silently" bash -c '[[ "$1" == 0 ]] && test ! -s "$2"' _ "$rc" "$R/m3"
_mem_total_mb() { printf '3900\n'; }
TEAM_ROLES_SEL=""
rc=0; ( team_mem_preflight ) >"$R/m4" 2>&1 || rc=$?
check "R8 no selection: no check (default installs unchanged)" bash -c '[[ "$1" == 0 ]] && test ! -s "$2"' _ "$rc" "$R/m4"
)
(
# through main: refused before any unit, TEAM state or status
roles_sandbox
_mem_total_mb() { printf '3900\n'; }
export NEUROOTDEL_LEAD_BOT_TOKEN="$TOKEN_L" NEUROOTDEL_RICHARD_BOT_TOKEN="$TOKEN_R" NEUROOTDEL_CODER_BOT_TOKEN="$TOKEN_C" \
    NEUROOTDEL_JARVIS_BOT_TOKEN="$TOKEN_J" NEUROOTDEL_AUDITOR_BOT_TOKEN="$TOKEN_A"
ROLES_ARG="jarvis,coder,richard,auditor,lead"
run_main "$R/out"; show "R8 main 5 roles on 4 GB" "$R/out"
refused "R8 main --roles (5) on 4 GB" "Не хватает памяти"
)

PASSN=$(grep -c '^ok$' "$RESULTS" || true); FAILN=$(grep -c '^FAIL$' "$RESULTS" || true)
printf '\nPASS=%s FAIL=%s\n' "$PASSN" "$FAILN"
[[ "$FAILN" == 0 ]]
