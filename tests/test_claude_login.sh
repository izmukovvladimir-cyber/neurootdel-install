#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# #2068: the Claude engine of a GPT-default role (claude-lead, claude-auditor) accepts EITHER login:
#   - <claude config dir>/.credentials.json with claudeAiOauth.accessToken + refreshToken (as before), OR
#   - the role's closed env file ~/.secrets/claude-oauth.env with a non-empty CLAUDE_CODE_OAUTH_TOKEN: a regular file
#     (no symlink), owned by the role user, mode 600 or stricter, in a dir that is not group- or world-writable;
#     then (and only then) the unit names it (Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=<that path>); channel-start.sh reads it as the role.
# The token value never reaches any output, log, unit, status line or other file; no .credentials.json is made.
# Checked here (install.sh sourced, system paths re-rooted into a temp dir, root / systemd / network stubbed, a fake
# token only; no root, no network, no real systemd):
#   L1 credentials.json login -> ok, no EnvironmentFile for the token file
#   L2 token file login -> ok (lead and auditor), the unit names the token file (never EnvironmentFile=); mode 400 also ok
#   L3 empty token (bare, quoted, blank, other keys only) -> refused
#   L4 no token file -> refused
#   L5 mode 644 / 640 / 700 -> refused
#   L6 foreign owner -> refused: the role user is declared as ANOTHER account than the file's owner (no root needed,
#      the owner check itself runs; the real run additionally reads as the role user, which cannot open a foreign
#      600 file at all)
#   L7 symlink (file or dir) -> refused; dir group- or world-writable -> refused
#   L8 the token value is in no output, log line, unit or other file of the sandbox; both logins -> credentials win
# Run: bash tests/test_claude_login.sh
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
# a different existing account for L6 (the role user that does NOT own the file)
U_OTHER=""
for u in nobody daemon root; do
    if id -u "$u" >/dev/null 2>&1 && [[ "$(id -u "$u")" != "$(id -u)" ]]; then U_OTHER=$u; break; fi
done
TOKEN_L="555555555:LEAfakefakefakefakefakefakefake0005"
TOKEN_A="444444444:AUDfakefakefakefakefakefakefake0004"
# fake long-lived Claude token (format only); must never appear anywhere but in its own file
OAUTH_FIX="sk-ant-oat01-FAKEOAUTHFIXTURE0007xyz"
OAUTH_RE="FAKEOAUTHFIXTURE"
SECRET_A="SECRETACCESSFIXTURE0001"; SECRET_R="SECRETREFRESHFIXTURE0002"
good_claude_creds() { printf '{"claudeAiOauth": {"accessToken": "%s", "refreshToken": "%s", "expiresAt": 1}}\n' "$SECRET_A" "$SECRET_R" >"$1"; }
MCP_OK='{"mcpServers": {"dashi-channel": {"command": "bun", "args": ["run", "--cwd", ".", "--silent", "start"]}}}'

# fresh -- a new root R with a re-rooted install.sh copy, templates, the roles' bot token sources; NO Claude login
fresh() {
    R="$(mktemp -d "${TOP}/r.XXXX")"
    mkdir -p "$R"/{tpl,etc/systemd/system,etc/plugin,var/lib/neurootdel,opt/richard,home/agent}
    sed -e "s#^readonly RICHARD_HOME=.*#readonly RICHARD_HOME=\"${R}/opt/richard\"#" \
        -e "s#/etc/systemd/system/#${R}/etc/systemd/system/#g" \
        "${REPO}/install.sh" >"${R}/install.sh"
    cp -r "${REPO}/templates/." "$R/tpl/"
    mkdir -p "$R/home/agent/.hermes" "$R/home/agent/.hermes-lead" "$R/home/agent/.bun/bin" "$R/home/agent/.claude" \
        "$R/home/agent/.claude-auditor"
    printf 'TELEGRAM_BOT_TOKEN=%s\nAPI_SERVER_PORT=8642\n' "$TOKEN_A" >"$R/home/agent/.hermes/.env"
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=555\n' "$TOKEN_L" >"$R/home/agent/.hermes-lead/.env"
    printf '#!/bin/sh\nexit 0\n' >"$R/home/agent/.bun/bin/bun"; chmod +x "$R/home/agent/.bun/bin/bun"
    chmod 0755 "$R/home/agent"
}
# token_file <content> [file mode] [dir mode] -- the role's closed env file
TOKF() { printf '%s/home/agent/.secrets/claude-oauth.env' "$R"; }
token_file() {
    mkdir -p "$R/home/agent/.secrets"
    printf '%s' "$1" >"$(TOKF)"
    chmod "${2:-600}" "$(TOKF)"
    chmod "${3:-700}" "$R/home/agent/.secrets"
}

# load -- source the re-rooted install.sh in THIS shell, stub root / systemd / network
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
    GUARD_LIB_DIR="$R/usr/local/lib/agent"
    CHANNEL_START_BIN="${GUARD_LIB_DIR}/channel-start.sh"
    CHANNEL_CONFIRM_BIN="${GUARD_LIB_DIR}/channel-confirm.sh"
    INSTALL_STATE_ROOT="$R/var/lib/neurootdel"
    TG_USER_ID="555"; AGENT_MODEL="claude-opus-5-5"
    tg_get_me() { printf '{"ok": true, "result": {"username": "fixture_bot"}}\n'; }
    as_agent() { "$@"; }
    fix_owner() { :; }
    write_as_user() { mkdir -p "$(dirname "$2")"; cp "$1" "$2"; chmod "${3:-0644}" "$2"; }
    install() {    # drop -o/-g (the sandbox user cannot chown to root)
        local args=()
        while (($#)); do case $1 in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
        command install "${args[@]}"
    }
    step() { :; }
    systemctl() { :; }
    checkout_plugin() { mkdir -p "$1/plugin"; printf '%s\n' "$MCP_OK" >"$1/plugin/.mcp.json"; }
}

# run_role <role> -- _second_engine_claude for that role; its output, SE_MISSING and the login hints go to $R/out
run_role() {
    SE_MISSING=(); DUAL_ENGINE_LOGINS=()
    _second_engine_claude "$1" >"$R/out" 2>&1
    { printf 'MISSING: %s\n' "${SE_MISSING[@]}"; printf 'LOGIN: %s\n' "${DUAL_ENGINE_LOGINS[@]}"; } >>"$R/out"
}
UNIT() { printf '%s/etc/systemd/system/claude-%s.service' "$R" "$1"; }
login_missing() { grep -q '^MISSING: Claude login' "$R/out"; }
has_envfile()   { grep -qxF "Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=$(TOKF)" "$(UNIT "$1")" && ! grep -q "^EnvironmentFile=.*claude-oauth.env" "$(UNIT "$1")"; }
# the token value nowhere in the sandbox but its own file, nor in the captured output
token_nowhere() {
    ! grep -rqs --exclude="claude-oauth.env" -e "$OAUTH_RE" "$R" && ! grep -qs -e "$OAUTH_RE" "$R/out"
}
no_fabricated_creds() { [[ ! -e "$R/home/agent/.claude/.credentials.json" && ! -e "$R/home/agent/.claude-auditor/.credentials.json" ]]; }
# scenario <name> <setup cmd...> -- fresh sandbox, setup, lead engine, in a subshell
refused() {   # refused <label> <setup...>
    local label=$1; shift
    (
        fresh; "$@"; load; run_role lead
        [[ -z "${SHOW:-}" ]] || { echo "--- $label"; cat "$R/out"; } >&2
        check "$label: refused (Claude login missing)" login_missing
        check "$label: no claude-lead unit" test ! -e "$(UNIT lead)"
        check "$label: token value in no output / file" token_nowhere
    )
}

# --- L1 credentials.json -----------------------------------------------------------------------------------------
(
    fresh; good_claude_creds "$R/home/agent/.claude/.credentials.json"; load; run_role lead
    check "L1 credentials.json: login ok" not login_missing
    check "L1 credentials.json: unit written" test -f "$(UNIT lead)"
    check "L1 credentials.json: no EnvironmentFile for the token file" not grep -q 'claude-oauth.env' "$(UNIT lead)"
)

# --- L2 token file ------------------------------------------------------------------------------------------------
(
    fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; run_role lead
    [[ -z "${SHOW:-}" ]] || { echo "--- L2"; cat "$R/out"; } >&2
    check "L2 token file (lead): login ok" not login_missing
    check "L2 token file (lead): unit written" test -f "$(UNIT lead)"
    check "L2 token file (lead): unit has EnvironmentFile=<token file>" has_envfile lead
    check "L2 token file (lead): channel.env still loaded" grep -qxF "EnvironmentFile=${CONFIG_ROOT}/lead/channel.env" "$(UNIT lead)"
    check "L2 token file (lead): token file loaded AFTER channel.env" bash -c \
        'a=$(grep -n "^EnvironmentFile=.*/channel.env$" "$1" | cut -d: -f1); b=$(grep -nxF "Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=$2" "$1" | cut -d: -f1); [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]]' _ "$(UNIT lead)" "$(TOKF)"
    check "L2 token file (lead): no .credentials.json fabricated" no_fabricated_creds
    check "L2/L8 token file (lead): token value in no output / file" token_nowhere
    check "L2 token file (lead): file untouched (mode 600)" test "$(stat -c %a "$(TOKF)")" = 600
)
(
    fresh; token_file "# long-lived token"$'\n'"CLAUDE_CODE_OAUTH_TOKEN=\"${OAUTH_FIX}\""$'\n'; load; run_role auditor
    [[ -z "${SHOW:-}" ]] || { echo "--- L2 auditor"; cat "$R/out"; } >&2
    check "L2 token file (auditor, quoted): login ok" not login_missing
    check "L2 token file (auditor): unit has EnvironmentFile=<token file>" has_envfile auditor
    check "L2 token file (auditor): read-only drop-in written" test -f "$R/etc/systemd/system/claude-auditor.service.d/10-readonly.conf"
    check "L2 token file (auditor): no .credentials.json fabricated" no_fabricated_creds
    check "L2/L8 token file (auditor): token value in no output / file" token_nowhere
)
(
    fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 400; load; run_role lead
    check "L2 token file mode 400: login ok" not login_missing
    check "L2 token file mode 400: unit has EnvironmentFile" has_envfile lead
)

# --- L3 empty token -----------------------------------------------------------------------------------------------
refused "L3 empty token"              token_file $'CLAUDE_CODE_OAUTH_TOKEN=\n'
refused "L3 empty quoted token"       token_file $'CLAUDE_CODE_OAUTH_TOKEN=""\n'
refused "L3 blank token"              token_file $'CLAUDE_CODE_OAUTH_TOKEN=   \n'
refused "L3 empty file"               token_file ''
refused "L3 other keys only"          token_file $'ANTHROPIC_MODEL=x\n# CLAUDE_CODE_OAUTH_TOKEN=commented\n'
refused "L3 last assignment empty"    token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\nCLAUDE_CODE_OAUTH_TOKEN=\n'

# --- L4 missing ---------------------------------------------------------------------------------------------------
empty_secrets_dir() { mkdir -p "$R/home/agent/.secrets"; chmod 700 "$R/home/agent/.secrets"; }
refused "L4 no .secrets dir"          true
refused "L4 .secrets dir, no file"    empty_secrets_dir

# --- L5 mode ------------------------------------------------------------------------------------------------------
refused "L5 mode 644"                 token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 644
refused "L5 mode 640"                 token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 640
refused "L5 mode 700"                 token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 700

# --- L6 foreign owner ---------------------------------------------------------------------------------------------
if [[ -n "$U_OTHER" ]]; then
    (
        fresh; token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load
        AGENT_USER="$U_OTHER"    # the role user is another account than the file's owner (this test user)
        run_role lead
        check "L6 foreign owner ($U_OTHER role, file of $U_ME): refused" login_missing
        check "L6 foreign owner: no unit" test ! -e "$(UNIT lead)"
        check "L6 foreign owner: token value in no output / file" token_nowhere
    )
else
    echo FAIL >>"$RESULTS"; echo "FAIL L6: no second account to play the role user" >&2
fi

# --- L7 symlink, dir --------------------------------------------------------------------------------------------
link_file() {
    mkdir -p "$R/home/agent/.secrets"; chmod 700 "$R/home/agent/.secrets"
    printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$OAUTH_FIX" >"$R/home/agent/.secrets/real.env"; chmod 600 "$R/home/agent/.secrets/real.env"
    ln -s real.env "$(TOKF)"
}
link_dir() {
    mkdir -p "$R/home/agent/.real-secrets"; chmod 700 "$R/home/agent/.real-secrets"
    printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$OAUTH_FIX" >"$R/home/agent/.real-secrets/claude-oauth.env"
    chmod 600 "$R/home/agent/.real-secrets/claude-oauth.env"
    ln -s .real-secrets "$R/home/agent/.secrets"
}
# a symlink's target holds the token by design here: token_nowhere skips only claude-oauth.env, so the target files
# are named claude-oauth.env (link_dir) or excluded below
refused_link() {
    local label=$1; shift
    (
        fresh; "$@"; load; run_role lead
        check "$label: refused (Claude login missing)" login_missing
        check "$label: no claude-lead unit" test ! -e "$(UNIT lead)"
        check "$label: token value in no output" not grep -qs -e "$OAUTH_RE" "$R/out"
    )
}
refused_link "L7 symlink token file"  link_file
refused_link "L7 symlinked .secrets dir" link_dir
refused "L7 dir world-writable"       token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 600 777
refused "L7 dir group-writable"       token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 600 770
refused "L7 dir sticky world-writable" token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n' 600 1777
(
    fresh; mkdir -p "$(TOKF)"; chmod 700 "$R/home/agent/.secrets"; load; run_role lead
    check "L7 token path is a dir: refused" login_missing
)

# --- L8 both logins: the credentials win, no EnvironmentFile ------------------------------------------------------
(
    fresh; good_claude_creds "$R/home/agent/.claude/.credentials.json"
    token_file "CLAUDE_CODE_OAUTH_TOKEN=${OAUTH_FIX}"$'\n'; load; run_role lead
    check "L8 both logins: login ok" not login_missing
    check "L8 both logins: credentials used, no EnvironmentFile for the token file" not grep -q 'claude-oauth.env' "$(UNIT lead)"
    check "L8 both logins: token value in no output / file" token_nowhere
)
# the refusal names both ways to log in, never the value
(
    fresh; load; run_role lead
    check "L8 refusal names .credentials.json" bash -c 'grep "^MISSING: Claude login" "$1" | grep -q ".credentials.json"' _ "$R/out"
    check "L8 login hint names the token file (as a shell comment after the command)" bash -c \
        'grep "^LOGIN: lead: " "$1" | grep -q "claude auth login.  # or CLAUDE_CODE_OAUTH_TOKEN=... in $2"' _ "$R/out" "$(TOKF)"
)

ok=$(grep -c '^ok$' "$RESULTS" || true); fail=$(grep -c '^FAIL$' "$RESULTS" || true)
echo "test_claude_login: ${ok} ok, ${fail} failed"
[[ "$fail" == 0 ]]
