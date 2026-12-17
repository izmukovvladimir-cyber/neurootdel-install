#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# #2068 defect C: the FIRST Claude engines of a role (Jarvis = channel-jarvis, Coder = channel-coder, Richard =
# claude-richard) accept the same login as the second engines (tests/test_claude_login.sh):
#   - ~/.claude/.credentials.json (as before), OR
#   - the role's closed token file ~/.secrets/claude-oauth.env that passes _claude_token_env_ok: then (and only
#     then, no .credentials.json) the unit names it as Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=<file>, never as
#     EnvironmentFile=; the token value reaches no unit, output or other file.
# Neither of the two: the unit stays as it was and the old "not logged in yet" hint stays.
# Checked here with the real install_jarvis / install_coder / install_richard (root, systemd, network stubbed, a fake
# token only), plus enable_services (a login-ready start) and report_claude_plan.
# Run: bash tests/test_first_engine_token.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
TOP="$(mktemp -d)"
trap 'rm -rf "${TOP:?}"' EXIT
[[ "$TOP" == /tmp/* || "$TOP" == /home/* ]] || { echo "temp dir must be under /tmp or /home" >&2; exit 1; }

RESULTS="${TOP}/results"; : >"$RESULTS"
check() {
    local name=$1; shift
    if "$@"; then
        echo ok >>"$RESULTS"; printf 'ok   %s\n' "$name"
    else
        echo FAIL >>"$RESULTS"; printf 'FAIL %s\n' "$name" >&2
    fi
}
not() { ! "$@"; }

U_ME="$(id -un)"
TOKEN_J="123456789:AAHabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_C="777888999:CCHabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_R="222333444:RRHabcdefghijklmnopqrstuvwxyz0123456"
OAUTH_FIX="sk-ant-oat01-FAKEOAUTHFIXTURE0007xyz"
OAUTH_RE="FAKEOAUTHFIXTURE"
MCP_OK='{"mcpServers": {"dashi-channel": {"command": "bun", "args": ["run", "--cwd", ".", "--silent", "start"]}}}'

# fresh -- a new root R with a re-rooted install.sh copy and templates; NO Claude login
fresh() {
    R="$(mktemp -d "${TOP}/r.XXXX")"
    mkdir -p "$R"/{tpl,etc/systemd/system,etc/plugin,var/lib/neurootdel,opt/richard,home/agent,libexec}
    sed -e "s#^readonly RICHARD_HOME=.*#readonly RICHARD_HOME=\"${R}/opt/richard\"#" \
        -e "s#/etc/systemd/system/#${R}/etc/systemd/system/#g" \
        "${REPO}/install.sh" >"${R}/install.sh"
    cp -r "${REPO}/templates/." "$R/tpl/"
    mkdir -p "$R/home/agent/.bun/bin" "$R/home/agent/.claude"
    printf '#!/bin/sh\nexit 0\n' >"$R/home/agent/.bun/bin/bun"; chmod +x "$R/home/agent/.bun/bin/bun"
    chmod 0755 "$R/home/agent"
    # Richard's venv as pip would leave it
    mkdir -p "$R/opt/richard/venv/bin"
    printf '#!/bin/sh\n' >"$R/opt/richard/venv/bin/python"; printf '#!/bin/sh\n' >"$R/opt/richard/venv/bin/claude-telegram-bot"
    chmod +x "$R/opt/richard/venv/bin/python" "$R/opt/richard/venv/bin/claude-telegram-bot"
}
TOKF() { printf '%s/home/agent/.secrets/claude-oauth.env' "$R"; }
token_file() {   # <content> [file mode] [dir mode]
    mkdir -p "$R/home/agent/.secrets"
    printf '%s' "$1" >"$(TOKF)"
    chmod "${2:-600}" "$(TOKF)"
    chmod "${3:-700}" "$R/home/agent/.secrets"
}
good_creds() { printf '{"claudeAiOauth": {"accessToken": "A1", "refreshToken": "R1"}}\n' >"$R/home/agent/.claude/.credentials.json"; }

load() {
    export INSTALL_SH_SOURCED_FOR_TESTING=1
    export NEUROOTDEL_TEMPLATES_DIR="$R/tpl"
    export NEUROOTDEL_INSTALLER_ROOT="$REPO"
    # shellcheck disable=SC1091
    source "${R}/install.sh"
    set +e
    apply_install_names new
    AGENT_USER="$U_ME"
    TEMPLATES_DIR="$R/tpl"
    AGENT_HOME="$R/home/agent"
    CONFIG_ROOT="$R/etc/plugin"
    JARVIS_ENV_DIR="${CONFIG_ROOT}/jarvis"
    CODER_ENV_DIR="${CONFIG_ROOT}/coder"
    GUARD_LIB_DIR="$R/usr/local/lib/agent"
    CHANNEL_START_BIN="$R/libexec/channel-start.sh"
    CHANNEL_CONFIRM_BIN="$R/libexec/channel-confirm.sh"
    INSTALL_STATE_ROOT="$R/var/lib/neurootdel"
    TG_USER_ID="555"; AGENT_MODEL="claude-opus-5-5"
    OPERATOR_NAME="Anna"; OPERATOR_LANGUAGE="Russian"; OPERATOR_TIMEZONE="Asia/Bangkok"
    JARVIS_BOT_TOKEN="$TOKEN_J"; CODER_BOT_TOKEN="$TOKEN_C"; RICHARD_BOT_TOKEN="$TOKEN_R"; RICHARD_SKIPPED=0
    tg_get_me() { printf '{"ok": true, "result": {"username": "fixture_bot"}}\n'; }
    as_agent() { case "$1" in git) [[ " $* " == *" rev-parse "* ]] && printf '%s\n' "$PLUGIN_COMMIT_DEFAULT"; return 0 ;; env) return 0 ;; *) "$@" ;; esac; }
    fix_owner() { :; }
    write_as_user() { mkdir -p "$(dirname "$2")"; cp "$1" "$2"; chmod "${3:-0644}" "$2"; }
    install() {    # drop -o/-g (the sandbox user cannot chown to root)
        local args=()
        while (($#)); do case $1 in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
        command install "${args[@]}"
    }
    sudo() { :; }
    step() { :; }
    systemctl() { :; }
    checkout_plugin() { mkdir -p "$1/plugin" "$1/.git"; printf '%s\n' "$MCP_OK" >"$1/plugin/.mcp.json"; }
    _coder_bot_clash() { return 1; }
}

# roles_install -- the three first-engine installers, output to $R/out
roles_install() {
    {
        install_jarvis
        CODER_INSTALLED=0; install_coder
        install_richard
    } >"$R/out" 2>&1 </dev/null
}
UJ() { printf '%s/etc/systemd/system/channel-jarvis.service' "$R"; }
UC() { printf '%s/etc/systemd/system/channel-coder.service' "$R"; }
UR() { printf '%s/etc/systemd/system/claude-richard.service' "$R"; }
has_line()   { grep -qxF "Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=$(TOKF)" "$1"; }
no_envfile() { ! grep -q "^EnvironmentFile=.*claude-oauth" "$1"; }
no_token_line() { ! grep -q 'NEUROOTDEL_CLAUDE_TOKEN_FILE\|claude-oauth' "$1"; }
# the token value nowhere in the sandbox but its own file, nor in the captured output
token_nowhere() { ! grep -rqs --exclude="claude-oauth.env" -e "$OAUTH_RE" "$R"; }

# --- T1 token file only (the live stand of 17.12): every first unit names it ---------------------------------------
(
    fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; roles_install
    [[ -z "${SHOW:-}" ]] || { echo "--- T1"; cat "$R/out"; } >&2
    for role in J C R; do
        u=$("U$role")
        check "T1 token only (${role}): unit written" test -f "$u"
        check "T1 token only (${role}): Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=<file>" has_line "$u"
        check "T1 token only (${role}): never EnvironmentFile= for the token file" no_envfile "$u"
        check "T1 token only (${role}): own EnvironmentFile= still first, the line right after it" bash -c \
            'a=$(grep -n "^EnvironmentFile=" "$1" | head -1 | cut -d: -f1); b=$(grep -n "^Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=" "$1" | cut -d: -f1); [[ -n "$a" && "$b" == $((a+1)) ]]' _ "$u"
        check "T1 token only (${role}): one such line" test "$(grep -c '^Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=' "$u")" = 1
    done
    check "T1 token only: Jarvis ExecStart unchanged" grep -q "^ExecStart=/bin/bash ${CHANNEL_START_BIN} channel-jarvis " "$(UJ)"
    check "T1 token only: no .credentials.json fabricated" test ! -e "$R/home/agent/.claude/.credentials.json"
    check "T1 token only: token value in no output / file" token_nowhere
    check "T1 token only: token value not in the install output" not grep -q "$OAUTH_RE" "$R/out"
)

# --- T2 .credentials.json (with or without the token file): no line, as before -------------------------------------
(
    fresh; good_creds; load; roles_install
    for role in J C R; do
        check "T2 credentials only (${role}): no token line" no_token_line "$("U$role")"
    done
)
(
    fresh; good_creds; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; roles_install
    for role in J C R; do
        check "T2 both logins (${role}): credentials win, no token line" no_token_line "$("U$role")"
    done
    check "T2 both logins: token value in no output / file" token_nowhere
)

# --- T3 neither: units as before, no token line ----------------------------------------------------------------------
(
    fresh; load; roles_install
    for role in J C R; do
        check "T3 no login (${role}): unit written, no token line" bash -c '[[ -f "$1" ]] && ! grep -q "NEUROOTDEL_CLAUDE_TOKEN_FILE\|claude-oauth" "$1"' _ "$("U$role")"
    done
)

# --- T4 an unusable token file (mode 644, empty, symlink): refused like for the second engines ----------------------
for bad in 644 640 700; do
    (
        fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' "$bad"; load; roles_install
        check "T4 token file mode ${bad}: no line in any first unit" bash -c 'for u in "$@"; do grep -q NEUROOTDEL_CLAUDE_TOKEN_FILE "$u" && exit 1; done; exit 0' _ "$(UJ)" "$(UC)" "$(UR)"
    )
done
(
    fresh; token_file $'CLAUDE_CODE_OAUTH_TOKEN=\n'; load; roles_install
    check "T4 empty token: no line in any first unit" bash -c 'for u in "$@"; do grep -q NEUROOTDEL_CLAUDE_TOKEN_FILE "$u" && exit 1; done; exit 0' _ "$(UJ)" "$(UC)" "$(UR)"
)
(
    fresh; mkdir -p "$R/home/agent/.secrets"; chmod 700 "$R/home/agent/.secrets"
    printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$OAUTH_FIX" >"$R/home/agent/.secrets/real.env"; chmod 600 "$R/home/agent/.secrets/real.env"
    ln -s real.env "$(TOKF)"; load; roles_install
    check "T4 symlinked token file: no line in any first unit" bash -c 'for u in "$@"; do grep -q NEUROOTDEL_CLAUDE_TOKEN_FILE "$u" && exit 1; done; exit 0' _ "$(UJ)" "$(UC)" "$(UR)"
)

# --- T5 login-ready start (enable_services) -------------------------------------------------------------------------
# systemctl is recorded: with a login the main agent is restarted, without it only enabled ("will start after OAuth")
start_calls() {   # prints the systemctl calls of enable_services
    CALLS="$R/calls"; : >"$CALLS"
    systemctl() { printf '%s\n' "$*" >>"$CALLS"; }
    _env_has_value() { return 0; }
    _engine_partner_blocks() { return 1; }
    _retire_legacy_gateway() { return 0; }
    _hermes_logged_in_at() { return 1; }
    _auditor_logged_in() { return 1; }
    CODER_INSTALLED=1; AUDITOR_INSTALLED=0; LEAD_INSTALLED=0
    enable_services >"$R/out" 2>&1 </dev/null
}
(
    fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; start_calls
    check "T5 token only: channel-jarvis restarted" grep -qx 'restart channel-jarvis.service' "$CALLS"
    check "T5 token only: channel-coder restarted" grep -qx 'restart channel-coder.service' "$CALLS"
    check "T5 token only: claude-richard restarted (running one gets the token)" grep -qx 'restart claude-richard.service' "$CALLS"
)
(
    fresh; good_creds; load; start_calls
    check "T5 credentials: channel-jarvis restarted" grep -qx 'restart channel-jarvis.service' "$CALLS"
)
(
    fresh; load; start_calls
    check "T5 no login: nothing started" not grep -q '^restart\|^start' "$CALLS"
    check "T5 no login: old hint kept" grep -q 'will start after OAuth' "$R/out"
)
(
    fresh; token_file $'CLAUDE_CODE_OAUTH_TOKEN=\n'; load; start_calls
    check "T5 empty token: nothing started" not grep -q '^restart\|^start' "$CALLS"
)

# --- T6 the end-of-install account line -----------------------------------------------------------------------------
(
    fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; report_claude_plan >"$R/out" 2>&1
    check "T6 token only: no 'not logged in yet'" not grep -q 'not logged in yet' "$R/out"
    check "T6 token only: says the token login" grep -q 'logged in by the long-lived token' "$R/out"
    check "T6 token only: token value not printed" not grep -q "$OAUTH_RE" "$R/out"
)
(
    fresh; load; report_claude_plan >"$R/out" 2>&1
    check "T6 no login: 'not logged in yet' as before" grep -q 'not logged in yet' "$R/out"
)
(
    fresh; good_creds; load; report_claude_plan >"$R/out" 2>&1
    check "T6 credentials: plan reported, not the token line" bash -c '! grep -q "not logged in yet\|long-lived" "$1" && grep -q "Claude account plan" "$1"' _ "$R/out"
)

ok=$(grep -c '^ok$' "$RESULTS" || true); fail=$(grep -c '^FAIL$' "$RESULTS" || true)
echo "test_first_engine_token: ${ok} ok, ${fail} failed"
[[ "$fail" == 0 && "$ok" -gt 0 ]]
