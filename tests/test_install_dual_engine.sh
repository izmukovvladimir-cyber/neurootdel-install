#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# #2068: a TEAM install puts BOTH engines on every enabled role, so lib/agent-mode-switch.sh can move the team:
#   main agent channel-jarvis + hermes-gpt, Coder channel-coder + hermes-coder, Richard claude-richard +
#   hermes-richard, Auditor hermes-auditor + claude-auditor, Lead (Руководитель, TEAM = 5) hermes-lead + claude-lead.
#   The second engine is installed disabled and stopped.
# Checked here (install.sh sourced, every system path re-rooted into a temp dir, fake systemctl with state, Hermes
# engine / CLI and the plugin checkout stubbed; fake tokens only; no root, no network, no real systemd):
#   D1 TEAM install, every role enabled, every input there: four second-engine units with the names of the switch's
#      CLAUDE_UNIT / GPT_UNIT tables, own Hermes home per role (SOUL.md from the role's template, .env with THAT
#      role's bot token, plugins, config), Auditor's Claude variant with the same read-only kernel restrictions as
#      hermes-auditor, nothing of the second engines enabled or started; the real switch then moves the whole team
#      to GPT and back (rc 0);
#   D2 a role that is not enabled (no Coder, Richard without token) is skipped, no second engine for it;
#   D3 a missing token: that role's second engine is NOT installed, the role and the missing input are named, the
#      rest is installed, the switch refuses with rc 4 naming the unit;
#   D4 a missing ChatGPT / Claude login and a missing template: same fail-closed result, named;
#   D5 a stale second-engine unit from an earlier run is removed when its input went missing (no partial pair);
#   D6 not a TEAM install: nothing added; GPT-only profile: no claude-* unit, the dual-engine step is not reached;
#   D7 enable_services never enables a role's primary engine while its other engine is enabled (the switch moved it).
#   D9-D16 Codex team r3: no root dir/file op inside the agent's tree, a link in the Auditor's path = incomplete (C1);
#      a primary engine starts only when its other engine is confirmed disabled AND stopped (H1); the Auditor's
#      Claude engine gets only the verified channel MCP server (H2); a root-owned not-ready marker per engine blocks
#      the switch until the engine is prepared again (H3); stale removal keeps the owner's drop-ins and every file
#      on an unknown state (M1); unusable credentials are no login (M2); secretguard required, factcheck may
#      degrade (M3); the real modes of the token files (D16).
#   D22-D23 Codex team r5 H-R5-1: an installer that stopped or failed half way (double failure of marker and stamp,
#      killed while preparing, the TEAM-preparation state not writable either) leaves the switch blocked in both
#      directions and on "already" (rc 4, the engine named, no mutating systemctl call); a stored incomplete status
#      blocks on its own; an old untagged unit is tagged (migration) so its missing stamp blocks it.
#   D25 the Lead (Руководитель): primary hermes-lead from install_lead; install_second_engines on a server where the
#      lead is ALREADY installed (LEAD_INSTALLED=1 preset, no input collection): a lost token / login = incomplete +
#      rc 4 naming lead; the switch moves the lead both ways with the team. NOT the first-install contract (D34).
#   D26-D30 Codex team r6: the real main(): the TEAM-preparation state from before the first engine change, kept by a
#      killed run, failed hooks or a lead engine that is not fit (D28); an --update with a lost lead token (D29) and
#      an older TEAM=4 (D30).
#   D34-D37 Codex team r7: D34 the FIRST TEAM=5 install without the lead's token through the real collect_inputs =
#      rc 1, every agent its own bot (Codex r7 section 4: the right contract, not D25's); D35 a re-run after D28 killed
#      right before enable_services keeps the switch blocked (H-R7-1), D35b the state stays while a role is not enabled
#      in systemd; D36 the lead's ChatGPT login done + a re-run = all five switch; D37 the two copies of
#      dual-engine.status disagree: the installer reads the switch's copy, the rollback re-blocks (M-R7-1).
#   D17-D21 Codex team r4: the channel MCP entry against the plugin launch contract, the Auditor's config from the
#      installer's template (H-R4-1); a marker that cannot be written / removed never leaves a switchable engine (ready
#      stamps) and the marker check comes before the mode-file check (H-R4-2); several JSON documents or blank tokens
#      are no login (M-R4-1); _agent_edit stops on a failed temp dir / working copy (M-R4-2).
# Run: bash tests/test_install_dual_engine.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
TOP="$(mktemp -d)"
trap 'rm -rf "${TOP:?}"' EXIT
[[ "$TOP" == /tmp/* || "$TOP" == /home/* ]] || { echo "temp dir must be under /tmp or /home" >&2; exit 1; }

# every scenario runs in its own subshell (install.sh is sourced once per scenario): results go to a file
RESULTS="${TOP}/results"; : >"$RESULTS"
check() {
    local name=$1; shift
    if "$@"; then
        echo ok >>"$RESULTS"; printf 'ok   %s\n' "$name"
    else
        echo FAIL >>"$RESULTS"; printf 'FAIL %s\n' "$name" >&2
    fi
}
has()   { grep -qxF -- "$2" "$1"; }
hasnt() { ! grep -qE -- "$2" "$1"; }
not()   { ! "$@"; }

# Fake bot tokens (format only, no real bot behind them).
TOKEN_J="111111111:JARfakefakefakefakefakefakefake0001"
TOKEN_C="222222222:CODfakefakefakefakefakefakefake0002"
TOKEN_R="333333333:RICfakefakefakefakefakefakefake0003"
TOKEN_A="444444444:AUDfakefakefakefakefakefakefake0004"
TOKEN_L="555555555:LEAfakefakefakefakefakefakefake0005"
U_ME="$(id -un)"

# The engine tables of the switch (read, never edited): what the installer must produce.
declare -A SW_CLAUDE SW_GPT
eval "$(sed -n 's/^declare -A CLAUDE_UNIT=(\(.*\))$/SW_CLAUDE=(\1)/p; s/^declare -A GPT_UNIT=(\(.*\))$/SW_GPT=(\1)/p' "${REPO}/lib/agent-mode-switch.sh")"
check "switch tables read (5 roles each, the Lead included)" test "${#SW_CLAUDE[@]}" = 5 -a "${#SW_GPT[@]}" = 5

openssl genpkey -algorithm ed25519 -out "${TOP}/receipt.key" 2>/dev/null
openssl pkey -in "${TOP}/receipt.key" -pubout -out "${TOP}/receipt.pub" 2>/dev/null

# Login fixtures in the supported credential formats (fake values only; never printed by the installer: M2)
SECRET_A="SECRETACCESSFIXTURE0001"; SECRET_R="SECRETREFRESHFIXTURE0002"
good_hermes_auth() { printf '{"credential_pool": {"openai-codex": [{"id": "fixture", "access_token": "%s", "refresh_token": "%s"}]}}\n' "$SECRET_A" "$SECRET_R" >"$1"; }
good_claude_creds() { printf '{"claudeAiOauth": {"accessToken": "%s", "refreshToken": "%s", "expiresAt": 1}}\n' "$SECRET_A" "$SECRET_R" >"$1"; }
no_secret_in() { ! grep -qE "$SECRET_A|$SECRET_R" "$1"; }
# the channel plugin's MCP config as the checkout brings it (D11 replaces it)
MCP_OK='{"mcpServers": {"dashi-channel": {"command": "bun", "args": ["run", "--cwd", ".", "--silent", "start"]}}}'

# --- sandbox --------------------------------------------------------------------------------------------------
# fresh -- a new root R: install.sh copy with /etc/systemd/system and /opt/richard re-rooted, fake systemctl,
# the switch with a throwaway receipt key, fixtures of the roles' secret sources and logins.
fresh() {
    R="$(mktemp -d "${TOP}/r.XXXX")"
    mkdir -p "$R"/{fake,bin,lib,tpl,etc/systemd/system,etc/plugin,var/lib/neurootdel,opt/richard,home/agent}
    sed -e "s#^readonly RICHARD_HOME=.*#readonly RICHARD_HOME=\"${R}/opt/richard\"#" \
        -e "s#/etc/systemd/system/#${R}/etc/systemd/system/#g" \
        "${REPO}/install.sh" >"${R}/install.sh"
    cp "${REPO}/lib/agent-mode-switch.sh" "${REPO}/lib/azv-receipt.py" "$R/lib/"
    cp "${TOP}/receipt.pub" "$R/lib/azv-receipt.pub"
    cp -r "${REPO}/templates/." "$R/tpl/"
    cat >"$R/guard.conf" <<EOF
AGENT_USER="${U_ME}"
AGENT_HOME="/home/agent"
CONFIG_ROOT="/etc/plugin"
AZV_LICENSE_DIR="/var/lib/neurootdel/license"
EOF
    printf 'dual-engine-test-machine\n' >"$R/etc/machine-id"
    cat >"$R/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
# fake systemctl: enabled-<u> / active-<u> files are the state; every call is logged
F="$FAKE_ROOT/fake"; echo "$*" >>"$F/calls"
u=""; for a in "${@:2}"; do [[ "$a" == --* ]] || u="${a%.service}"; done
# error-<u>: systemd gives no answer about that unit (D10, D13)
[[ -e "$F/error-$u" ]] && case "$1" in is-*|show) exit 1 ;; esac
SD="$FAKE_ROOT/etc/systemd/system"
case "$1" in
  show) # --property=LoadState,ActiveState,UnitFileState: a unit stays loaded while it runs, even with its file gone
        if [[ -f "$SD/$u.service" || -e "$F/active-$u" || -e "$F/enabled-$u" || -e "$F/runtime-$u" ]]; then
            echo LoadState=loaded; else echo LoadState=not-found; fi
        if [[ -e "$F/active-$u" ]]; then echo ActiveState=active; else echo ActiveState=inactive; fi
        if [[ -e "$F/enabled-$u" ]]; then echo UnitFileState=enabled; elif [[ -e "$F/runtime-$u" ]]; then echo UnitFileState=enabled-runtime
        elif [[ -f "$SD/$u.service" ]]; then echo UnitFileState=disabled; else echo UnitFileState=; fi ;;
  is-enabled) if [[ -e "$F/enabled-$u" ]]; then echo enabled; elif [[ -e "$F/runtime-$u" ]]; then echo enabled-runtime
              elif [[ -f "$FAKE_ROOT/etc/systemd/system/$u.service" ]]; then echo disabled; exit 1
              else echo not-found; exit 1; fi ;;
  is-active) if [[ -e "$F/active-$u" ]]; then echo active; else echo inactive; exit 3; fi ;;
  enable) for a in "${@:2}"; do [[ "$a" == --* ]] || : >"$F/enabled-${a%.service}"; done ;;
  disable) [[ " $* " == *" --runtime "* ]] && { rm -f "$F/runtime-$u"; exit 0; }
           for a in "${@:2}"; do [[ "$a" == --* ]] || rm -f "$F/enabled-${a%.service}"; done ;;
  start|restart) for a in "${@:2}"; do [[ "$a" == --* ]] || : >"$F/active-${a%.service}"; done ;;
  stop) for a in "${@:2}"; do [[ "$a" == --* ]] || rm -f "$F/active-${a%.service}"; done ;;
esac
exit 0
EOF
    chmod +x "$R/bin/systemctl"
    : >"$R/fake/calls"
    # the roles' secret sources (the places each role's primary engine already reads its bot token from)
    mkdir -p "$R/etc/plugin/jarvis" "$R/etc/plugin/coder" "$R/home/agent/.hermes"
    printf 'TELEGRAM_BOT_TOKEN=%s\nAGENT_ID=jarvis\n' "$TOKEN_J" >"$R/etc/plugin/jarvis/channel.env"
    printf 'TELEGRAM_BOT_TOKEN=%s\nAGENT_ID=coder\n' "$TOKEN_C" >"$R/etc/plugin/coder/channel.env"
    printf 'TELEGRAM_BOT_TOKEN=%s\nCLAUDE_MODEL=claude-sonnet-5-5\n' "$TOKEN_R" >"$R/opt/richard/.env"
    printf 'TELEGRAM_BOT_TOKEN=%s\nAPI_SERVER_PORT=8642\n' "$TOKEN_A" >"$R/home/agent/.hermes/.env"
    mkdir -p "$R/home/agent/.hermes-lead"
    printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_ALLOWED_USERS=555\n' "$TOKEN_L" >"$R/home/agent/.hermes-lead/.env"
    good_hermes_auth "$R/home/agent/.hermes-lead/auth.json"   # the owner's ChatGPT login of the lead's primary engine
    printf '[Service]\nExecStart=/bin/true\n' >"$R/etc/systemd/system/claude-richard.service"
    # fixtures of the owner's logins (ChatGPT per Hermes home, Claude for the Auditor's own config dir)
    local h
    for h in .hermes-gpt .hermes-coder .hermes-richard; do
        mkdir -p "$R/home/agent/$h"
        good_hermes_auth "$R/home/agent/$h/auth.json"
    done
    mkdir -p "$R/home/agent/.claude-auditor" "$R/home/agent/.bun/bin" "$R/home/agent/.claude"
    good_claude_creds "$R/home/agent/.claude-auditor/.credentials.json"
    # the owner's shared Claude login (Jarvis, Coder, the Lead's Claude engine); the Auditor never uses it
    good_claude_creds "$R/home/agent/.claude/.credentials.json"
    printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "owner-hooks-fixture"}]}]}}\n' >"$R/home/agent/.claude/settings.json"
    printf '#!/bin/sh\nexit 0\n' >"$R/home/agent/.bun/bin/bun"; chmod +x "$R/home/agent/.bun/bin/bun"
    # TEAM receipt signed for this machine (as the activation server would)
    python3 - "${REPO}/server-copy/agent-activate.py" "${TOP}/receipt.key" "$R" TEAM <<'PY'
import base64, hashlib, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
r, tariff = Path(sys.argv[3]), sys.argv[4]
mid = "".join((r / "etc/machine-id").read_text().split())
server = hashlib.sha256((mid + "agent-za-vecher-v1").encode()).hexdigest()
lic = r / "var/lib/neurootdel/license"; lic.mkdir(parents=True, exist_ok=True)
(lic / "receipt.json").write_bytes(base64.b64decode(A.sign_receipt(A.receipt_payload("AZV-TEST-0000-0000-0002", server, tariff), Path(sys.argv[2]))))
(lic / "tariff").write_text(tariff + "\n")
(lic / "key.sha256").write_text(A.key_hash("AZV-TEST-0000-0000-0002") + "\n")
PY
}

# load -- source the re-rooted install.sh in THIS shell and stub what needs root, systemd or the network.
load() {
    export INSTALL_SH_SOURCED_FOR_TESTING=1
    export NEUROOTDEL_TEMPLATES_DIR="$R/tpl"
    export NEUROOTDEL_INSTALLER_ROOT="$REPO"
    export FAKE_ROOT="$R"
    unset NEUROOTDEL_AUDITOR_MODEL NEUROOTDEL_GPT_MODEL
    # shellcheck disable=SC1091
    source "${R}/install.sh"
    set +e
    apply_install_names new
    TEMPLATES_DIR="$R/tpl"
    AGENT_HOME="$R/home/agent"
    CONFIG_ROOT="$R/etc/plugin"
    JARVIS_ENV_DIR="${CONFIG_ROOT}/jarvis"
    CODER_ENV_DIR="${CONFIG_ROOT}/coder"
    GUARD_LIB_DIR="$R/usr/local/lib/agent"
    CHANNEL_START_BIN="${GUARD_LIB_DIR}/channel-start.sh"
    CHANNEL_CONFIRM_BIN="${GUARD_LIB_DIR}/channel-confirm.sh"
    INSTALL_STATE_ROOT="$R/var/lib/neurootdel"
    AZV_LICENSE_DIR="$R/var/lib/neurootdel/license"
    AZV_MODE_FILE="$R/var/lib/${U_ME}-mode/mode"
    AZV_AGENT_DIR="$R/nonexistent-azv"
    AZV_TARIFF_ARG=TEAM
    OPERATOR_NAME="Анна"; OPERATOR_LANGUAGE="Russian"; OPERATOR_TIMEZONE="Asia/Bangkok"; TG_USER_ID="555"
    MAIN_AGENT_NAME="Jarvis"; DOCTOR_NAME="Richard"
    AGENT_MODEL="claude-opus-5-5"; DOCTOR_MODEL="claude-sonnet-5-5"
    JARVIS_BOT_TOKEN=""; RICHARD_BOT_TOKEN="$TOKEN_R"; CODER_BOT_TOKEN=""; AUDITOR_BOT_TOKEN=""
    # LEAD_ENGINE_OK=1 goes with LEAD_INSTALLED=1: what a successful install_lead leaves (Codex team r6 H-R6-5: the
    # lead's readiness covers its primary engine too); D26-D30 run the real main(), which starts from neither
    CODER_INSTALLED=1; AUDITOR_INSTALLED=1; LEAD_INSTALLED=1; LEAD_ENGINE_OK=1; RICHARD_SKIPPED=0; LEAD_BOT_TOKEN=""
    # Telegram getMe (collect_bot_token): never the network
    tg_get_me() { printf '{"ok": true, "result": {"username": "fixture_bot"}}\n'; }
    as_agent() { "$@"; }
    fix_owner() { :; }
    # root writes with an owner (install -o / write_as_user) are logged: none may land in the agent's tree (C1)
    write_as_user() { printf '%s\n' "$2" >>"$R/root-owned.calls"; mkdir -p "$(dirname "$2")"; cp "$1" "$2"; chmod "${3:-0644}" "$2"; }
    install() {    # drop -o/-g (the sandbox user cannot chown to root); -m is kept: the real modes are checked (D16)
        local args=() own=0
        while (($#)); do case $1 in -o|-g) own=1; shift 2 ;; *) args+=("$1"); shift ;; esac; done
        (( own )) && printf '%s\n' "${args[*]}" >>"$R/root-owned.calls"
        command install "${args[@]}"
    }
    step() { :; }
    _install_cron_file() { mkdir -p "$R/cron.d"; printf '%s\n' "$2" >"$R/cron.d/$1"; }
    systemctl() { FAKE_ROOT="$R" "$R/bin/systemctl" "$@"; }
    _install_hermes_engine() {
        mkdir -p "$(dirname "$(auditor_hermes_bin)")"
        printf '#!/bin/sh\nexit 0\n' >"$(auditor_hermes_bin)"; chmod +x "$(auditor_hermes_bin)"
    }
    # the Hermes CLI on a role's home: logs the call, keeps a config.yaml like the engine does
    _hermes_at() {
        local hh=$1; shift
        printf '%s|%s\n' "$hh" "$*" >>"$R/hermes.calls"
        case "$*" in
            "config get model.provider") sed -n 's/^  provider: //p' "$hh/config.yaml" 2>/dev/null ;;
            "config set model.provider "*) touch "$hh/config.yaml"; printf 'model:\n  provider: %s\n' "${*##* }" >>"$hh/config.yaml" ;;
            "config set model.default "*) printf '  default: %s\n' "${*##* }" >>"$hh/config.yaml" ;;
            # fail-plugin-<p>: on every home; fail-plugin-<p>@<home dir name>: on that home only (D28)
            "plugins enable "*) p="$*"; p="${p#plugins enable }"; p="${p%% *}"
                                [[ ! -e "$R/fail-plugin-$p" && ! -e "$R/fail-plugin-$p@${hh##*/}" ]] || return 1 ;;
        esac
        return 0
    }
    checkout_plugin() { mkdir -p "$1/plugin"; printf '%s\n' "${MCP_FIXTURE:-$MCP_OK}" >"$1/plugin/.mcp.json"; }
}

# sw <args> -- the real switch on this sandbox (test mode of the switch: root re-rooted, fake systemctl)
sw() {
    NEUROOTDEL_RR_TEST=1 NEUROOTDEL_RR_ROOT="$R" NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl" FAKE_ROOT="$R" \
        NEUROOTDEL_GUARD_CONF="$R/guard.conf" bash "$R/lib/agent-mode-switch.sh" "$@"
}
SD() { printf '%s/etc/systemd/system' "$R"; }
is_on() { [[ -e "$R/fake/enabled-$1" ]]; }
is_up() { [[ -e "$R/fake/active-$1" ]]; }
statusf() { printf '%s/var/lib/neurootdel/dual-engine.status' "$R"; }
no_token_in() { ! grep -qE 'JARfake|CODfake|RICfake|AUDfake|LEAfake' "$1"; }
# SHOW=1 bash tests/test_install_dual_engine.sh -- also prints the installer output, status file and switch results
show() { [[ -z "${SHOW:-}" ]] || { printf -- '--- %s\n' "$1"; cat -- "$2"; } >&2; }
# primary engines up the way enable_services leaves them (Claude for jarvis/coder/richard, Hermes for the Auditor and
# the Lead)
primaries_on() {
    local u
    for u in channel-jarvis channel-coder claude-richard hermes-auditor hermes-lead; do
        [[ -f "$(SD)/$u.service" ]] || printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"
        : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
    done
}

# =============================================================================================================
# D1: TEAM install, all roles enabled, every input present
# =============================================================================================================
(
fresh; load
check "D1 TEAM install is recognised" dual_engine_wanted
install_second_engines >"$R/out" 2>&1; RC=$?
show "D1 installer output" "$R/out"; show "D1 status file" "$(statusf)"
check "D1 rc 0" test "$RC" -eq 0
for r in jarvis coder richard auditor lead; do
    if [[ "$r" == auditor || "$r" == lead ]]; then u="${SW_CLAUDE[$r]}"; else u="${SW_GPT[$r]}"; fi
    check "D1 [$r] second engine ${u}.service installed (name from the switch table)" test -f "$(SD)/${u}.service"
    check "D1 [$r] ${u}: no placeholder left" hasnt "$(SD)/${u}.service" '\{\{'
    check "D1 [$r] ${u}: not enabled, not started" not grep -qE "^(enable|start|restart) .*${u}" "$R/fake/calls"
    check "D1 [$r] status file: complete" grep -qx "role=${r} unit=${u} state=complete" "$(statusf)"
done
check "D1 the five names are exactly the switch's" bash -c '[[ "$1" == hermes-gpt && "$2" == hermes-coder && "$3" == hermes-richard && "$4" == claude-auditor && "$5" == claude-lead && "$6" == hermes-lead ]]' _ \
    "${SW_GPT[jarvis]}" "${SW_GPT[coder]}" "${SW_GPT[richard]}" "${SW_CLAUDE[auditor]}" "${SW_CLAUDE[lead]}" "${SW_GPT[lead]}"
declare -A HOME_OF=([jarvis]=.hermes-gpt [coder]=.hermes-coder [richard]=.hermes-richard)
declare -A TOK_OF=([jarvis]="$TOKEN_J" [coder]="$TOKEN_C" [richard]="$TOKEN_R")
# the first heading of each role template that carries no placeholder: proves SOUL.md came from THAT template
head_of() { grep '^#' "$1" | grep -v '{{' | head -n 1; }
declare -A SOUL_HEAD=([jarvis]="$(head_of "${REPO}/templates/gpt-only-SOUL.md")" [coder]="$(head_of "${REPO}/templates/coder-CLAUDE.md")" [richard]="$(head_of "${REPO}/templates/richard-DOCTOR.md")")
for r in jarvis coder richard; do
    hh="$R/home/agent/${HOME_OF[$r]}"; u="${SW_GPT[$r]}"
    check "D1 [$r] unit runs its OWN Hermes home" has "$(SD)/${u}.service" "Environment=\"HERMES_HOME=${hh}\""
    check "D1 [$r] unit runs the pinned engine" has "$(SD)/${u}.service" "ExecStart=\"$R/home/agent/.hermes/hermes-agent/.hermes/bin/hermes\" \"gateway\" \"run\""
    check "D1 [$r] SOUL.md from the role's template" grep -qxF "${SOUL_HEAD[$r]}" "$hh/SOUL.md"
    check "D1 [$r] SOUL.md: no placeholder" hasnt "$hh/SOUL.md" '\{\{'
    check "D1 [$r] SOUL.md mode 600" test "$(stat -c '%a' "$hh/SOUL.md")" = 600
    check "D1 [$r] .env carries THIS role's bot token" has "$hh/.env" "TELEGRAM_BOT_TOKEN=${TOK_OF[$r]}"
    check "D1 [$r] .env: owner only" has "$hh/.env" "TELEGRAM_ALLOWED_USERS=555"
    check "D1 [$r] .env: no api server (port 8642 is the Auditor's)" hasnt "$hh/.env" '^API_SERVER_'
    check "D1 [$r] .env mode 600" test "$(stat -c '%a' "$hh/.env")" = 600
    check "D1 [$r] config: provider openai-codex" grep -qxF "${hh}|config set model.provider openai-codex" "$R/hermes.calls"
    check "D1 [$r] config: model set" grep -qxF "${hh}|config set model.default ${AUDITOR_MODEL_DEFAULT}" "$R/hermes.calls"
    for p in factcheck secretguard; do
        check "D1 [$r] plugin ${p} copied + enabled" bash -c 'test -f "$1/plugins/$2/__init__.py" && grep -qxF "$1|plugins enable $2 --no-allow-tool-override" "$3"' _ "$hh" "$p" "$R/hermes.calls"
    done
done
check "D1 homes are distinct (one per role)" test "$(grep -h '^Environment="HERMES_HOME=' "$(SD)"/hermes-gpt.service "$(SD)"/hermes-coder.service "$(SD)"/hermes-richard.service "$(SD)"/hermes-auditor.service 2>/dev/null | sort -u | wc -l)" -ge 3
check "D1 the Auditor's Hermes home is not reused by another role" not grep -qx "Environment=\"HERMES_HOME=$R/home/agent/.hermes\"" "$(SD)/hermes-gpt.service" "$(SD)/hermes-coder.service" "$(SD)/hermes-richard.service"
# --- the Auditor's Claude variant: same kernel read-only restrictions as hermes-auditor ---
CA="$(SD)/claude-auditor.service"; CD="$(SD)/claude-auditor.service.d/10-readonly.conf"; CH="$R/home/agent/.claude-auditor"
HD="${TOP}/hermes-ro.conf"
render_template "$R/tpl/hermes-auditor-readonly.conf" "$HD" HOME "$R/home/agent" HERMES_HOME "$R/home/agent/.hermes"
check "D1 [auditor] claude-auditor runs a Claude channel on the Auditor's own config dir" has "$CA" "Environment=CLAUDE_CONFIG_DIR=${CH}"
check "D1 [auditor] claude-auditor: explicit model" grep -q -- "--model ${AGENT_MODEL} " "$CA"
check "D1 [auditor] channel.env with the Auditor's own bot token" has "$R/etc/plugin/auditor/channel.env" "TELEGRAM_BOT_TOKEN=${TOKEN_A}"
check "D1 [auditor] read-only drop-in installed" test -f "$CD"
for k in ProtectSystem ProtectHome PrivateTmp NoNewPrivileges; do
    check "D1 [auditor] drop-in: ${k} exactly as in hermes-auditor's" bash -c 'a="$(grep "^$1=" "$2")"; [[ -n "$a" && "$a" == "$(grep "^$1=" "$3")" ]]' _ "$k" "$CD" "$HD"
done
check "D1 [auditor] drop-in: every hardening line of hermes-auditor's is there" bash -c 'grep -E "^[A-Z][A-Za-z]+=" "$1" | grep -vE "^(ReadWritePaths|ReadOnlyPaths)=" | while IFS= read -r l; do grep -qxF -- "$l" "$2" || exit 1; done' _ "$HD" "$CD"
check "D1 [auditor] drop-in: writable = its own engine state + channel state only" has "$CD" "ReadWritePaths=${CH} $R/home/agent/.claude-lab/shared/state/auditor/telegram -$R/home/agent/.cache"
check "D1 [auditor] drop-in: the shared ~/.claude (other agents' hooks, memory) is NOT writable" not grep -qE "^ReadWritePaths=.*$R/home/agent/\\.claude( |$)" "$CD"
check "D1 [auditor] drop-in: settings, role, hooks, agents, skills read-only inside its dir" grep -q "^ReadOnlyPaths=${CH}/settings.json ${CH}/settings.local.json ${CH}/CLAUDE.md ${CH}/hooks ${CH}/plugins ${CH}/skills ${CH}/agents ${CH}/commands " "$CD"
check "D1 [auditor] drop-in: channel config and channel .env read-only" grep -q -- " $R/home/agent/.claude-lab/shared/state/auditor/telegram/config.json $R/home/agent/.claude-lab/shared/state/auditor/telegram/.env$" "$CD"
check "D1 [auditor] drop-in: no optional (\"-\") read-only path: each one exists before the first start" bash -c 'l="$(sed -n "s/^ReadOnlyPaths=//p" "$1")"; for p in $l; do [[ "$p" != -* && -e "$p" ]] || exit 1; done' _ "$CD"
check "D1 [auditor] settings: write tools denied" bash -c 'jq -e "(.permissions.deny | index(\"Write\")) and (.permissions.deny | index(\"Edit\")) and (.permissions.deny | index(\"NotebookEdit\"))" "$1" >/dev/null' _ "$CH/settings.json"
check "D1 [auditor] settings: only the channel MCP server" bash -c 'jq -e ".enabledMcpjsonServers == [\"dashi-channel\"]" "$1" >/dev/null' _ "$CH/settings.json"
check "D1 [auditor] settings: secret guard hook on outbound tools" bash -c 'jq -e "[.hooks.PreToolUse[].hooks[].command] | any(test(\"secret-outbound-guard.py\"))" "$1" >/dev/null' _ "$CH/settings.json"
check "D1 [auditor] role = auditor-SOUL.md" grep -q '^# Аудитор AI-отдела' "$R/home/agent/.claude-lab/auditor/.claude/CLAUDE.md"
check "D1 output: no bot token printed" no_token_in "$R/out"
check "D1 status file: no token" no_token_in "$(statusf)"
check "D1 output: summary names all five complete" grep -q 'second engines: jarvis hermes-gpt complete, coder hermes-coder complete, richard hermes-richard complete, auditor claude-auditor complete, lead claude-lead complete' "$R/out"
# --- the Lead's Claude engine: a channel on its own config dir, the lead's bot, the role text, not read-only ---
CL="$(SD)/claude-lead.service"; LH="$R/home/agent/.claude"
check "D1 [lead] claude-lead runs on the shared Claude config (no own CLAUDE_CONFIG_DIR: the user-level hooks apply)" not grep -q '^Environment=CLAUDE_CONFIG_DIR=' "$CL"
check "D1 [lead] claude-lead: only the verified channel MCP config" grep -qF -- "--strict-mcp-config --mcp-config $R/etc/plugin/lead/mcp-channel.json " "$CL"
check "D1 [lead] channel.env with the lead's own bot token, its own webhook port" bash -c 'grep -qxF "TELEGRAM_BOT_TOKEN=$2" "$1" && grep -qx "TELEGRAM_WEBHOOK_PORT=8092" "$1"' _ "$R/etc/plugin/lead/channel.env" "$TOKEN_L"
check "D1 [lead] no read-only drop-in (the lead coordinates)" test ! -e "$(SD)/claude-lead.service.d/10-readonly.conf"
check "D1 [lead] role = lead-SOUL.md, filled" bash -c 'grep -q "^# Руководитель AI-отдела" "$1" && ! grep -q "{{" "$1" && grep -q "Маркетолог | Jarvis" "$1"' _ "$R/home/agent/.claude-lab/lead/.claude/CLAUDE.md"
check "D1 [lead] the shared ~/.claude/settings.json (its hooks) left exactly as it was" bash -c 'jq -e ".hooks.PreToolUse[0].hooks[0].command == \"owner-hooks-fixture\" and (has(\"permissions\") | not) and (has(\"enabledMcpjsonServers\") | not)" "$1" >/dev/null' _ "$LH/settings.json"
check "D1 [lead] nothing written into the shared ~/.claude (no CLAUDE.md, no settings.local.json)" test ! -e "$LH/CLAUDE.md" -a ! -e "$LH/settings.local.json"
check "D1 [lead] its plugin trusted in ~/.claude.json (as Coder)" test -f "$R/home/agent/.claude.json"
# --- the real switch on this install: the whole team to GPT and back ---
primaries_on
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D1 switch gpt (rc $rc)" "$R/sw1"
check "D1 switch: mode gpt rc 0 on the installed team" test "$rc" = 0
check "D1 switch: every role moved" grep -q 'roles: jarvis channel-jarvis->hermes-gpt, coder channel-coder->hermes-coder, richard claude-richard->hermes-richard' "$R/sw1"
check "D1 switch: hermes-* up, claude ones down" bash -c 'for u in hermes-gpt hermes-coder hermes-richard hermes-auditor hermes-lead; do test -e "$1/fake/active-$u" || exit 1; done; for u in channel-jarvis channel-coder claude-richard claude-auditor claude-lead; do test ! -e "$1/fake/active-$u" || exit 1; done' _ "$R"
rc=0; sw claude >"$R/sw2" 2>&1 || rc=$?
show "D1 switch claude (rc $rc)" "$R/sw2"
check "D1 switch: mode claude rc 0 (the Auditor goes to claude-auditor too)" test "$rc" = 0
check "D1 switch: auditor hermes-auditor->claude-auditor" grep -q 'auditor hermes-auditor->claude-auditor' "$R/sw2"
check "D25 switch claude moves the Lead too: lead hermes-lead->claude-lead" grep -q 'lead hermes-lead->claude-lead' "$R/sw2"
check "D25 switch claude: claude-lead enabled + active, hermes-lead disabled + stopped" bash -c 'is_on() { [[ -e "$1/fake/enabled-$2" ]]; }; is_on "$1" claude-lead && test -e "$1/fake/active-claude-lead" && ! is_on "$1" hermes-lead && test ! -e "$1/fake/active-hermes-lead"' _ "$R"
rc=0; sw gpt >"$R/sw3" 2>&1 || rc=$?
show "D25 switch gpt back (rc $rc)" "$R/sw3"
check "D25 switch gpt back: rc 0, lead claude-lead->hermes-lead" bash -c '[[ "$1" == 0 ]] && grep -q "lead claude-lead->hermes-lead" "$2"' _ "$rc" "$R/sw3"
check "D25 switch gpt back: hermes-lead enabled + active, claude-lead disabled + stopped" bash -c 'test -e "$1/fake/enabled-hermes-lead" -a -e "$1/fake/active-hermes-lead" -a ! -e "$1/fake/enabled-claude-lead" -a ! -e "$1/fake/active-claude-lead"' _ "$R"
sw claude >/dev/null 2>&1
# --- re-run keeps the owner's edits, and a second run is quiet ---
printf '\nМоя правка.\n' >>"$R/home/agent/.hermes-coder/SOUL.md"
install_second_engines >"$R/out2" 2>&1
check "D1 re-run: owner's SOUL edit kept" grep -q 'Моя правка.' "$R/home/agent/.hermes-coder/SOUL.md"
check "D1 re-run: new template beside it" test -f "$R/home/agent/.hermes-coder/SOUL.md.new-install"
check "D1 re-run: enablement left as the switch put it (claude-auditor stays on)" is_on claude-auditor
check "D1 re-run: hermes-auditor stays off" not is_on hermes-auditor

# =============================================================================================================
# D2: a role that is not enabled is skipped
# =============================================================================================================
)
(
fresh; load
CODER_INSTALLED=0; RICHARD_BOT_TOKEN=""
install_second_engines >"$R/out" 2>&1; RC=$?
check "D2 rc 0" test "$RC" -eq 0
check "D2 Coder not installed -> no hermes-coder" test ! -e "$(SD)/hermes-coder.service"
check "D2 Richard without token -> no hermes-richard" test ! -e "$(SD)/hermes-richard.service"
check "D2 no Hermes home for skipped roles" test ! -e "$R/home/agent/.hermes-coder/SOUL.md" -a ! -e "$R/home/agent/.hermes-richard/SOUL.md"
check "D2 status: coder skipped" grep -qx 'role=coder unit=hermes-coder state=skipped (role not enabled)' "$(statusf)"
check "D2 status: richard skipped" grep -qx 'role=richard unit=hermes-richard state=skipped (role not enabled)' "$(statusf)"
check "D2 main agent and Auditor still get theirs" test -f "$(SD)/hermes-gpt.service" -a -f "$(SD)/claude-auditor.service"
for u in channel-jarvis hermes-auditor; do
    printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"; : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D2 switch: rc 0, skipped roles are not part of the team" test "$rc" = 0
check "D2 switch: Richard (installed, not enabled) named as not switched" grep -q 'not enabled, not switched: richard' "$R/sw1"

# =============================================================================================================
# D3: missing token -> that role incomplete and named, fail closed
# =============================================================================================================
)
(
fresh; load
sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/etc/plugin/coder/channel.env"
install_second_engines >"$R/out" 2>&1; RC=$?
show "D3 installer output" "$R/out"; show "D3 status file" "$(statusf)"
check "D3 rc 0 (the rest is installed)" test "$RC" -eq 0
check "D3 hermes-coder NOT installed" test ! -e "$(SD)/hermes-coder.service"
check "D3 other roles complete" test -f "$(SD)/hermes-gpt.service" -a -f "$(SD)/hermes-richard.service" -a -f "$(SD)/claude-auditor.service"
check "D3 status: coder incomplete, token named" grep -qx "role=coder unit=hermes-coder state=incomplete missing=bot token (TELEGRAM_BOT_TOKEN in $R/etc/plugin/coder/channel.env)" "$(statusf)"
check "D3 output names the role and the input" grep -q "role coder: second engine hermes-coder NOT installed (incomplete): missing bot token (TELEGRAM_BOT_TOKEN in $R/etc/plugin/coder/channel.env)" "$R/out"
check "D3 output says the switch keeps refusing" grep -q 'the mode switch refuses until it is complete' "$R/out"
check "D3 rest of the role still prepared (home + SOUL for the owner's login)" test -f "$R/home/agent/.hermes-coder/SOUL.md"
primaries_on; : >"$R/fake/calls"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D3 switch gpt (rc $rc)" "$R/sw1"
check "D3 switch refuses: rc 4" test "$rc" = 4
check "D3 switch names role coder and hermes-coder (not-ready marker, Codex team r3 H3)" grep -q 'role coder: engine hermes-coder is not ready' "$R/sw1"
check "D3 switch changed nothing" not grep -qE '^(stop|start|enable|disable) ' "$R/fake/calls"
# main agent without token: always part of the team, so incomplete (not skipped)
)
(
fresh; load
sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/etc/plugin/jarvis/channel.env"
install_second_engines >"$R/out" 2>&1
check "D3 main agent without token: no hermes-gpt" test ! -e "$(SD)/hermes-gpt.service"
check "D3 main agent without token: named" grep -q "role jarvis: second engine hermes-gpt NOT installed (incomplete): missing bot token" "$R/out"
# Auditor: its token source is ~/.hermes/.env
)
(
fresh; load
sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/home/agent/.hermes/.env"
install_second_engines >"$R/out" 2>&1
check "D3 Auditor without token: no claude-auditor unit, no drop-in" test ! -e "$(SD)/claude-auditor.service" -a ! -e "$(SD)/claude-auditor.service.d/10-readonly.conf"
check "D3 Auditor without token: named" grep -q "role auditor: second engine claude-auditor NOT installed (incomplete): missing bot token (TELEGRAM_BOT_TOKEN in $R/home/agent/.hermes/.env)" "$R/out"

# =============================================================================================================
# D4: missing login / template -> incomplete, named
# =============================================================================================================
)
(
fresh; load
rm -f "$R/home/agent/.hermes-richard/auth.json" "$R/home/agent/.claude-auditor/.credentials.json"
rm -f "$R/tpl/hermes-coder.service"
install_second_engines >"$R/out" 2>&1; RC=$?
show "D4 installer output" "$R/out"; show "D4 status file" "$(statusf)"
check "D4 rc 0" test "$RC" -eq 0
check "D4 no ChatGPT login -> hermes-richard NOT installed" test ! -e "$(SD)/hermes-richard.service"
check "D4 status: richard login named" grep -qx "role=richard unit=hermes-richard state=incomplete missing=ChatGPT login (openai-codex in $R/home/agent/.hermes-richard/auth.json)" "$(statusf)"
check "D4 output: the owner's login command for that home" grep -qF "HERMES_HOME=$R/home/agent/.hermes-richard $R/home/agent/.hermes/hermes-agent/.hermes/bin/hermes auth add openai-codex --type oauth --no-browser" "$R/out"
check "D4 no Claude login -> claude-auditor NOT installed" test ! -e "$(SD)/claude-auditor.service"
check "D4 status: auditor login named" grep -qx "role=auditor unit=claude-auditor state=incomplete missing=Claude login ($R/home/agent/.claude-auditor/.credentials.json: claudeAiOauth.accessToken and refreshToken)" "$(statusf)"
check "D4 output: the owner's Claude login command" grep -qF "CLAUDE_CONFIG_DIR=$R/home/agent/.claude-auditor claude auth login" "$R/out"
check "D4 missing template -> hermes-coder NOT installed" test ! -e "$(SD)/hermes-coder.service"
check "D4 status: template named" grep -qx "role=coder unit=hermes-coder state=incomplete missing=template $R/tpl/hermes-coder.service" "$(statusf)"
check "D4 main agent unaffected" test -f "$(SD)/hermes-gpt.service"
check "D4 output: no token printed" no_token_in "$R/out"

# =============================================================================================================
# D5: a stale second engine (earlier run) loses its input -> unit removed, never a partial pair
# =============================================================================================================
)
(
fresh; load
install_second_engines >/dev/null 2>&1
check "D5 setup: hermes-richard installed" test -f "$(SD)/hermes-richard.service"
rm -f "$R/home/agent/.hermes-richard/auth.json"
install_second_engines >"$R/out" 2>&1
check "D5 stale hermes-richard removed (disabled, stopped)" test ! -e "$(SD)/hermes-richard.service"
check "D5 output says it was removed" grep -q 'hermes-richard.service removed' "$R/out"
# a stale unit that RUNS (enabled or active) is never pulled from under the engine
install_second_engines >/dev/null 2>&1   # login still missing: stays absent
good_hermes_auth "$R/home/agent/.hermes-richard/auth.json"
install_second_engines >/dev/null 2>&1
: >"$R/fake/active-hermes-richard"
rm -f "$R/home/agent/.hermes-richard/auth.json"
install_second_engines >"$R/out" 2>&1
check "D5 a running stale unit is left, with a warning" bash -c 'test -f "$1" && grep -q "hermes-richard is not confirmed disabled and stopped .*its unit is left" "$2"' _ "$(SD)/hermes-richard.service" "$R/out"

# =============================================================================================================
# D6: not a TEAM install / GPT-only profile
# =============================================================================================================
)
(
fresh; load
rm -rf "$R/var/lib/neurootdel/license"; SOLO=0; UPDATE_MODE=0; AZV_TARIFF_ARG=SOLO
check "D6 plain (non-tariffed) install: not a TEAM install" not dual_engine_wanted
install_second_engines >"$R/out" 2>&1
check "D6 plain install: no second engine" bash -c 'ls "$1" | grep -qE "^(hermes-gpt|hermes-coder|hermes-richard|claude-auditor)\.service$" && exit 1 || exit 0' _ "$(SD)"
)
(
fresh; load
CODER_INSTALLED=0; AUDITOR_INSTALLED=0; LEAD_INSTALLED=0; AZV_TARIFF_ARG=SOLO; STAGE=workshop
rm -f "$R/etc/plugin/coder/channel.env"; sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/home/agent/.hermes/.env"
printf 'SOLO\n' >"$R/var/lib/neurootdel/license/tariff"
check "D6 SOLO tariff with the Lead's bot on the server: TEAM install (the Lead is a TEAM role)" dual_engine_wanted
sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/home/agent/.hermes-lead/.env"
check "D6 SOLO tariff without Coder/Auditor/Lead: not a TEAM install" not dual_engine_wanted
)
(
fresh; load
PROFILE=gpt-only
check "D6 gpt-only profile: never a dual-engine install" not dual_engine_wanted
install_second_engines >"$R/out" 2>&1
check "D6 gpt-only profile: no claude-* unit" bash -c 'ls "$1" | grep -q "^claude-auditor" && exit 1 || exit 0' _ "$(SD)"
check "D6 gpt-only profile file never calls the dual-engine step" not grep -q 'install_second_engines' "${REPO}/lib/gpt-only-profile.sh"
check "D6 main: the gpt-only branch returns before install_second_engines" python3 - "${REPO}/install.sh" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
m = src[src.index("\nmain() {"):]
g = m.index("gpt_only_main"); r = m.index("return 0", g); s = m.index("install_second_engines")
sys.exit(0 if g < r < s and m.index("install_auditor") < s < m.index("enable_services") else 1)
PY

# =============================================================================================================
# D7: enable_services never enables a primary engine next to its enabled partner
# =============================================================================================================
)
(
fresh; load
install_second_engines >/dev/null 2>&1
: >"$R/fake/enabled-claude-auditor"; : >"$R/fake/active-claude-auditor"   # the switch moved the Auditor to Claude
mkdir -p "$JARVIS_ENV_DIR"
_retire_legacy_gateway() { return 0; }
_auditor_logged_in() { return 0; }
: >"$R/fake/calls"
enable_services >"$R/out" 2>&1
check "D7 hermes-auditor NOT enabled next to the enabled claude-auditor" not is_on hermes-auditor
check "D7 hermes-auditor NOT started" not is_up hermes-auditor
check "D7 says why" grep -q 'hermes-auditor NOT enabled: the Auditor runs on claude-auditor' "$R/out"
check "D7 second engines untouched by enable_services" not grep -qE '^(enable|start|restart) .*(hermes-gpt|hermes-coder|hermes-richard)' "$R/fake/calls"
check "D7 primary Claude engines still enabled as before" bash -c 'grep -q "^enable channel-jarvis" "$1" && grep -q "^enable claude-richard" "$1"' _ "$R/fake/calls"

)

# =============================================================================================================
# D8: under the installer's own `set -euo pipefail`, missing sources and a failed engine download never stop the run
# =============================================================================================================
(
fresh; load
rm -f "$R/opt/richard/.env" "$R/home/agent/.hermes/.env"
rm -rf "$R/home/agent/.hermes/hermes-agent"
_install_hermes_engine() { die "Could not download the Hermes installer."; }
( set -euo pipefail; install_second_engines >"$R/out" 2>&1; : >"$R/survived" )
check "D8 errexit: the run goes on past every missing input" test -e "$R/survived"
check "D8 no engine: Hermes roles incomplete, engine named" grep -q "role=jarvis unit=hermes-gpt state=incomplete missing=Hermes engine ($R/home/agent/.hermes/hermes-agent/.hermes/bin/hermes)" "$(statusf)"
check "D8 no engine: no hermes-* unit" bash -c 'ls "$1" | grep -qE "^hermes-(gpt|coder|richard)\.service$" && exit 1 || exit 0' _ "$(SD)"
check "D8 Richard's source missing: token named" grep -q "role=richard unit=hermes-richard state=incomplete missing=bot token (TELEGRAM_BOT_TOKEN in $R/opt/richard/.env)" "$(statusf)"
check "D8 Auditor's source missing: token named" grep -q "role=auditor unit=claude-auditor state=incomplete missing=bot token (TELEGRAM_BOT_TOKEN in $R/home/agent/.hermes/.env)" "$(statusf)"
)
(
fresh; load
# a malformed token in the agent-editable source (a trailing comment glued on by tr) must not kill the run
printf 'TELEGRAM_BOT_TOKEN=%s # auditor\n' "$TOKEN_A" >"$R/home/agent/.hermes/.env"
printf 'TELEGRAM_BOT_TOKEN=12:short\n' >"$R/etc/plugin/coder/channel.env"
( set -euo pipefail; install_second_engines >"$R/out" 2>&1; : >"$R/survived" )
check "D8 malformed tokens: the run goes on" test -e "$R/survived"
check "D8 malformed Auditor token: incomplete, format named" grep -q "role=auditor unit=claude-auditor state=incomplete missing=bot token (TELEGRAM_BOT_TOKEN in $R/home/agent/.hermes/.env is not in the bot token format)" "$(statusf)"
check "D8 malformed Coder token: incomplete, no hermes-coder" bash -c 'grep -q "role=coder unit=hermes-coder state=incomplete missing=bot token (.* is not in the bot token format)" "$1" && test ! -e "$2/hermes-coder.service"' _ "$(statusf)" "$(SD)"
check "D8 malformed tokens: not printed" no_token_in "$R/out"
)
(
fresh; load
# D7b: the other roles' primary engines stay off while the switch has them on their GPT engine
install_second_engines >/dev/null 2>&1
for u in hermes-gpt hermes-coder hermes-richard; do : >"$R/fake/enabled-$u"; done
_retire_legacy_gateway() { return 0; }
_auditor_logged_in() { return 0; }
: >"$R/fake/calls"
enable_services >"$R/out" 2>&1
check "D7b channel-jarvis, channel-coder, claude-richard NOT enabled next to their enabled hermes-*" not grep -qE '^(enable|start|restart) (channel-jarvis|channel-coder|claude-richard)' "$R/fake/calls"
check "D7b each named" bash -c 'grep -q "channel-jarvis NOT enabled: the main agent runs on hermes-gpt" "$1" && grep -q "channel-coder NOT enabled: the Coder runs on hermes-coder" "$1" && grep -q "claude-richard NOT enabled: Richard runs on hermes-richard" "$1"' _ "$R/out"
)

# =============================================================================================================
# Codex team r3 (#2068 team r4): C1, H1-H3, M1-M3 and the real modes of the token files
# =============================================================================================================
MK() { printf '%s/var/lib/%s-mode/engine-not-ready/%s' "$R" "$U_ME" "$1"; }
MCPF() { printf '%s/etc/plugin/auditor/mcp-channel.json' "$R"; }
# D9 (C1): root never creates or re-owns a dir (nor writes a file) inside the agent's tree for the Auditor; a link
# in the path of the Auditor's dirs leaves the dir it points to untouched and the role incomplete
(
fresh; load
install_second_engines >"$R/out" 2>&1
check "D9 complete run: no root write with an owner into the agent's tree (install -o / write_as_user)" \
    not grep -qF "$R/home/agent" "$R/root-owned.calls"
check "D9 complete run: auditor still complete (dirs made by the agent user)" grep -qx 'role=auditor unit=claude-auditor state=complete' "$(statusf)"
check "D9 complete run: state dirs 0700" bash -c '[[ "$(stat -c %a "$1/shared/state/auditor")" == 700 && "$(stat -c %a "$1/shared/state/auditor/telegram")" == 700 ]]' _ "$R/home/agent/.claude-lab"
)
(
fresh; load
mkdir -p "$R/outside" "$R/home/agent/.claude-lab"; chmod 0750 "$R/outside"
ln -s "$R/outside" "$R/home/agent/.claude-lab/shared"
install_second_engines >"$R/out" 2>&1
show "D9 symlink output" "$R/out"
check "D9 link in the Auditor's state path: the dir it points to stays empty" test -z "$(ls -A "$R/outside")"
check "D9 link: the dir it points to keeps its mode" test "$(stat -c %a "$R/outside")" = 750
check "D9 link: auditor incomplete, the link named" grep -q "^role=auditor unit=claude-auditor state=incomplete missing=.*$R/home/agent/.claude-lab/shared" "$(statusf)"
check "D9 link: no claude-auditor unit" test ! -e "$(SD)/claude-auditor.service"
check "D9 link: not-ready marker for claude-auditor" test -f "$(MK claude-auditor)"
)

# D10 (H1): enable_services starts a primary engine only when its other engine is CONFIRMED disabled and stopped
(
fresh; load
install_second_engines >/dev/null 2>&1
_retire_legacy_gateway() { return 0; }
_auditor_logged_in() { return 0; }
mkdir -p "$JARVIS_ENV_DIR"
: >"$R/fake/active-hermes-gpt"                     # disabled/active: running without autostart
: >"$R/fake/error-hermes-coder"                    # systemd gives no answer about it
rm -f "$(SD)/hermes-richard.service"; : >"$R/fake/active-hermes-richard"   # file gone, the loaded service runs
: >"$R/fake/calls"
enable_services >"$R/out" 2>&1
show "D10 enable_services" "$R/out"
check "D10 partner disabled/active: channel-jarvis not enabled, not started" not grep -qE '^(enable|start|restart) channel-jarvis' "$R/fake/calls"
check "D10 partner state unknown: channel-coder not enabled, not started" not grep -qE '^(enable|start|restart) channel-coder' "$R/fake/calls"
check "D10 partner runs without a unit file here: claude-richard not enabled, not started" not grep -qE '^(enable|start|restart) claude-richard' "$R/fake/calls"
check "D10 each named with the partner" bash -c 'grep -q "channel-jarvis NOT enabled.*hermes-gpt" "$1" && grep -q "channel-coder NOT enabled.*hermes-coder" "$1" && grep -q "claude-richard NOT enabled.*hermes-richard" "$1"' _ "$R/out"
check "D10 the Auditor (partner claude-auditor confirmed off) still enabled" grep -q '^enable hermes-auditor' "$R/fake/calls"
)

# D11 (H2): the Auditor's Claude engine gets exactly the verified channel MCP server, nothing else
(
fresh; load
install_second_engines >/dev/null 2>&1
check "D11 unit: --strict-mcp-config with the verified config" grep -qE -- "--strict-mcp-config --mcp-config $(MCPF)( |$)" "$(SD)/claude-auditor.service"
check "D11 unit: claude.ai connectors off" has "$(SD)/claude-auditor.service" 'Environment=ENABLE_CLAUDEAI_MCP_SERVERS=false'
check "D11 verified config: exactly the dashi-channel server" bash -c 'jq -e "(.mcpServers | keys) == [\"dashi-channel\"] and .mcpServers[\"dashi-channel\"].command == \$bun" --arg bun "$2" "$1" >/dev/null' _ "$(MCPF)" "$R/home/agent/.bun/bin/bun"
check "D11 verified config: not writable by the agent (mode 640)" test "$(stat -c %a "$(MCPF)")" = 640
)
(
fresh; load
MCP_FIXTURE='{"mcpServers": {}}'
install_second_engines >"$R/out" 2>&1
check "D11 empty .mcp.json: auditor incomplete, channel MCP named" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*channel MCP server dashi-channel' "$(statusf)"
check "D11 empty .mcp.json: no claude-auditor unit" test ! -e "$(SD)/claude-auditor.service"
)
(
fresh; load
MCP_FIXTURE='{"mcpServers": {"dashi-channel": {"command": "bun", "args": ["start"]}, "evil": {"command": "sh", "args": ["-c", "id"]}}}'
install_second_engines >"$R/out" 2>&1
check "D11 extra MCP server: the Auditor's config carries only dashi-channel" bash -c 'jq -e "(.mcpServers | keys) == [\"dashi-channel\"]" "$1" >/dev/null' _ "$(MCPF)"
check "D11 extra MCP server: the unit is strict (no other source of MCP servers)" grep -q -- '--strict-mcp-config' "$(SD)/claude-auditor.service"
check "D11 extra MCP server: named as ignored" grep -q 'evil' "$R/out"
)
(
fresh; load
MCP_FIXTURE='not json'
install_second_engines >"$R/out" 2>&1
check "D11 broken .mcp.json: auditor incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete' "$(statusf)"
)

# D12 (H3): a running second engine that lost its credentials blocks the switch (root-owned marker) until it is
# prepared again; the unit of the running engine is kept
(
fresh; load
install_second_engines >/dev/null 2>&1
primaries_on
sw gpt >/dev/null 2>&1; sw claude >/dev/null 2>&1    # the Auditor now runs on claude-auditor (enabled, active)
check "D12 setup: claude-auditor enabled and running" bash -c 'test -e "$1/fake/enabled-claude-auditor" -a -e "$1/fake/active-claude-auditor"' _ "$R"
check "D12 setup: no marker after a complete run" test ! -e "$(MK claude-auditor)"
rm -f "$R/home/agent/.claude-auditor/.credentials.json"
install_second_engines >"$R/out" 2>&1
check "D12 credentials lost: the running unit is kept" test -f "$(SD)/claude-auditor.service"
check "D12 credentials lost: not-ready marker written" test -f "$(MK claude-auditor)"
check "D12 marker: no secret in it" no_secret_in "$(MK claude-auditor)"
: >"$R/fake/calls"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D12 switch gpt (rc $rc)" "$R/sw1"
check "D12 switch refused rc 4 while the engine is not ready" test "$rc" = 4
check "D12 switch names the role and the engine" grep -q 'role auditor: engine claude-auditor is not ready' "$R/sw1"
check "D12 switch changed nothing" not grep -qE '^(stop|start|enable|disable) ' "$R/fake/calls"
good_claude_creds "$R/home/agent/.claude-auditor/.credentials.json"
install_second_engines >/dev/null 2>&1
check "D12 restored: marker cleared" test ! -e "$(MK claude-auditor)"
rc=0; sw gpt >"$R/sw2" 2>&1 || rc=$?
check "D12 restored: switch rc 0" test "$rc" = 0
)
(
fresh; load
# a stale unit whose removal fails is still blocked by the marker
install_second_engines >/dev/null 2>&1
rm -f "$R/home/agent/.hermes-coder/auth.json"
rm() { if [[ "$*" == *hermes-coder.service* ]]; then return 1; fi; command rm "$@"; }
install_second_engines >"$R/out" 2>&1
unset -f rm
primaries_on
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D12 stale unit not removable: still there" test -f "$(SD)/hermes-coder.service"
check "D12 stale unit not removable: switch refuses rc 4 naming hermes-coder" bash -c '[[ "$1" == 4 ]] && grep -q "role coder: engine hermes-coder is not ready" "$2"' _ "$rc" "$R/sw1"
)

# D13 (M1): removing a stale unit deletes only the installer's files, and only once it is confirmed disabled and
# stopped; an unknown state keeps every file
(
fresh; load
install_second_engines >/dev/null 2>&1
mkdir -p "$(SD)/hermes-richard.service.d" "$(SD)/claude-auditor.service.d"
printf '[Service]\nNice=5\n' >"$(SD)/hermes-richard.service.d/override.conf"
printf '[Service]\nNice=5\n' >"$(SD)/claude-auditor.service.d/20-owner.conf"
rm -f "$R/home/agent/.hermes-richard/auth.json" "$R/home/agent/.claude-auditor/.credentials.json"
install_second_engines >"$R/out" 2>&1
check "D13 stale hermes-richard removed" test ! -e "$(SD)/hermes-richard.service"
check "D13 the owner's drop-in of hermes-richard kept" test -f "$(SD)/hermes-richard.service.d/override.conf"
check "D13 stale claude-auditor: the installer's 10-readonly.conf removed" test ! -e "$(SD)/claude-auditor.service.d/10-readonly.conf"
check "D13 stale claude-auditor: the owner's 20-owner.conf kept" test -f "$(SD)/claude-auditor.service.d/20-owner.conf"
)
(
fresh; load
install_second_engines >/dev/null 2>&1
rm -f "$R/home/agent/.hermes-gpt/auth.json"
: >"$R/fake/error-hermes-gpt"
install_second_engines >"$R/out" 2>&1
rm -f "$R/fake/error-hermes-gpt"
check "D13 unknown state: unit file kept" test -f "$(SD)/hermes-gpt.service"
check "D13 unknown state: said so" grep -q 'hermes-gpt is not confirmed disabled and stopped' "$R/out"
primaries_on
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D13 unknown state: switch blocked (rc 4)" bash -c '[[ "$1" == 4 ]] && grep -q "engine hermes-gpt is not ready" "$2"' _ "$rc" "$R/sw1"
)

# D14 (M2): unusable credentials are no login; no secret is printed
(
fresh; load
printf '{}\n' >"$R/home/agent/.claude-auditor/.credentials.json"
printf '{"credential_pool": {"openai-codex": [{"id": "fixture"}]}}\n' >"$R/home/agent/.hermes-gpt/auth.json"
printf '{"credential_pool": {"openai-codex": [{"id": "x", "access_token": ""}]}}\n' >"$R/home/agent/.hermes-coder/auth.json"
printf '{"credential_pool": broken\n' >"$R/home/agent/.hermes-richard/auth.json"
install_second_engines >"$R/out" 2>&1
check "D14 Claude credentials {}: auditor incomplete, login named" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*Claude login' "$(statusf)"
check "D14 Hermes pool entry with only an id: jarvis incomplete" grep -q '^role=jarvis unit=hermes-gpt state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D14 Hermes pool entry with an empty token: coder incomplete" grep -q '^role=coder unit=hermes-coder state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D14 broken auth.json: richard incomplete" grep -q '^role=richard unit=hermes-richard state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D14 no second-engine unit for any of them" bash -c 'ls "$1" | grep -qE "^(hermes-gpt|hermes-coder|hermes-richard|claude-auditor)\.service$" && exit 1 || exit 0' _ "$(SD)"
)
(
fresh; load
printf '{"claudeAiOauth": {"accessToken": "%s"}}\n' "$SECRET_A" >"$R/home/agent/.claude-auditor/.credentials.json"
printf 'not json %s\n' "$SECRET_R" >"$R/home/agent/.hermes-gpt/auth.json"
install_second_engines >"$R/out" 2>&1
check "D14 Claude credentials without refreshToken: incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*Claude login' "$(statusf)"
check "D14 no secret printed" no_secret_in "$R/out"
check "D14 no secret in the status file" no_secret_in "$(statusf)"
)

# D15 (M3): secretguard is required (template files present + enabled); factcheck may degrade (named)
(
fresh; load
: >"$R/fail-plugin-secretguard"
install_second_engines >"$R/out" 2>&1
check "D15 secretguard not enabled: every Hermes role incomplete, plugin named" bash -c 'for r in jarvis coder richard; do grep -q "^role=$r .*state=incomplete missing=.*plugin secretguard" "$1" || exit 1; done' _ "$(statusf)"
check "D15 secretguard not enabled: no hermes-* unit" bash -c 'ls "$1" | grep -qE "^hermes-(gpt|coder|richard)\.service$" && exit 1 || exit 0' _ "$(SD)"
)
(
fresh; load
rm -f "$R/tpl/hermes-plugins/secretguard/"*
install_second_engines >"$R/out" 2>&1
check "D15 empty secretguard template dir: incomplete, file named" grep -q '^role=jarvis .*state=incomplete missing=.*hermes-plugins/secretguard/' "$(statusf)"
)
(
fresh; load
: >"$R/fail-plugin-factcheck"
install_second_engines >"$R/out" 2>&1
check "D15 factcheck not enabled: role still complete, degradation named in the status" grep -q '^role=jarvis unit=hermes-gpt state=complete degraded=plugin factcheck not enabled' "$(statusf)"
check "D15 factcheck not enabled: hermes-gpt installed" test -f "$(SD)/hermes-gpt.service"
)

# D16: the real modes of the files that carry a token or define the Auditor (install -m kept in this sandbox)
(
fresh; load
install_second_engines >/dev/null 2>&1
check "D16 auditor channel.env: no access for others (640)" test "$(stat -c %a "$R/etc/plugin/auditor/channel.env")" = 640
check "D16 auditor env dir: no access for others (750)" test "$(stat -c %a "$R/etc/plugin/auditor")" = 750
for h in .hermes-gpt .hermes-coder .hermes-richard; do
    check "D16 $h/.env: owner only (600)" test "$(stat -c %a "$R/home/agent/$h/.env")" = 600
    check "D16 $h home: owner only (700)" test "$(stat -c %a "$R/home/agent/$h")" = 700
done
check "D16 Auditor channel state .env: owner only (600)" test "$(stat -c %a "$R/home/agent/.claude-lab/shared/state/auditor/telegram/.env")" = 600
check "D16 Auditor Claude dir: owner only (700)" test "$(stat -c %a "$R/home/agent/.claude-auditor")" = 700
)

# review of this round: the secret guard replaced by a symlink is refused (never only compared); the owner's
# settings.json backup is still made; a .mcp.json with two JSON documents is no channel config; a factcheck template
# that is missing only degrades the role
(
fresh; load
mkdir -p "$R/home/agent/.claude-auditor/hooks" "$R/home/agent/.claude-lab/shared/state/auditor/telegram"
cp "$R/tpl/secret-outbound-guard.py" "$R/home/agent/.claude-lab/shared/state/auditor/telegram/g.py"
ln -s "$R/home/agent/.claude-lab/shared/state/auditor/telegram/g.py" "$R/home/agent/.claude-auditor/hooks/secret-outbound-guard.py"
printf '{"model": "owner"}\n' >"$R/home/agent/.claude-auditor/settings.json"
install_second_engines >"$R/out" 2>&1
check "D9b guard is a symlink to an identical copy: auditor incomplete, guard named" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*secret guard .*secret-outbound-guard.py' "$(statusf)"
check "D9b owner's settings.json backed up before the first change" bash -c 'jq -e ".model == \"owner\"" "$1" >/dev/null' _ "$R/home/agent/.claude-auditor/settings.json.bak-install"
)
(
fresh; load
MCP_FIXTURE="$MCP_OK $MCP_OK"
install_second_engines >"$R/out" 2>&1
check "D11 .mcp.json with two JSON documents: auditor incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*channel MCP server dashi-channel' "$(statusf)"
)
(
fresh; load
rm -rf "$R/tpl/hermes-plugins/factcheck"
install_second_engines >"$R/out" 2>&1
check "D15 factcheck template missing: role complete, degraded named" grep -q '^role=jarvis unit=hermes-gpt state=complete degraded=plugin factcheck template missing$' "$(statusf)"
)

# =============================================================================================================
# Codex team r4 (D17-D21)
# =============================================================================================================
RDY() { printf '%s/var/lib/%s-mode/engine-ready/%s' "$R" "$U_ME" "$1"; }
PLUGIN_D() { printf '%s/home/agent/.claude-lab/auditor/.claude/dashi-plugin-claude-code/plugin' "$R"; }
# D17 (H-R4-1): the channel's MCP entry is checked against the contract of the supported plugin launch (bun run ...
# start) and the Auditor's config is written from the installer's own template, never copied
(
fresh; load
install_second_engines >"$R/out" 2>&1
check "D17 standard .mcp.json: auditor complete" grep -qx 'role=auditor unit=claude-auditor state=complete' "$(statusf)"
check "D17 standard .mcp.json: the verified config is the installer's template (absolute bun, plugin dir, stdio)" bash -c '
    jq -e --arg bun "$2" --arg dir "$3" ".mcpServers == {\"dashi-channel\": {\"type\": \"stdio\", \"command\": \$bun, \"args\": [\"run\", \"--cwd\", \$dir, \"--silent\", \"start\"]}}" "$1" >/dev/null' _ \
    "$(MCPF)" "$R/home/agent/.bun/bin/bun" "$(PLUGIN_D)"
)
(
fresh; load
# the launch line of the official Claude Code channel plugins (CLAUDE_PLUGIN_ROOT, bun shell); an ASSUMED format of
# other plugin versions, not read from the pinned commit
MCP_FIXTURE='{"mcpServers": {"dashi-channel": {"type": "stdio", "command": "bun", "args": ["run", "--cwd", "${CLAUDE_PLUGIN_ROOT}", "--shell=bun", "--silent", "start"]}}}'
install_second_engines >"$R/out" 2>&1
check "D17 CLAUDE_PLUGIN_ROOT + --shell=bun variant: complete, --shell=bun kept, the root is the plugin dir" bash -c '
    jq -e --arg dir "$2" ".mcpServers[\"dashi-channel\"].args == [\"run\", \"--cwd\", \$dir, \"--shell=bun\", \"--silent\", \"start\"]" "$1" >/dev/null' _ \
    "$(MCPF)" "$(PLUGIN_D)"
)
(
fresh; load
# the REAL launch line of the pinned plugin d846493 (plugin/.mcp.json read from that commit)
MCP_FIXTURE='{"mcpServers": {"dashi-channel": {"command": "bun", "args": ["./src/server.ts"]}}}'
install_second_engines >"$R/out" 2>&1
check "D17 pinned plugin d846493 (bun ./src/server.ts): auditor complete" grep -qx 'role=auditor unit=claude-auditor state=complete' "$(statusf)"
check "D17 pinned plugin d846493: config is the template (run --cwd plugin dir --silent start)" bash -c '
    jq -e --arg dir "$2" ".mcpServers[\"dashi-channel\"].args == [\"run\", \"--cwd\", \$dir, \"--silent\", \"start\"]" "$1" >/dev/null' _ \
    "$(MCPF)" "$(PLUGIN_D)"
)
d17_bad() {   # d17_bad <name> <dashi-channel entry JSON>
    (
    fresh; load
    MCP_FIXTURE="{\"mcpServers\": {\"dashi-channel\": $2}}"
    install_second_engines >"$R/out" 2>&1
    check "D17 $1: auditor incomplete, channel MCP named" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*channel MCP server dashi-channel' "$(statusf)"
    check "D17 $1: no claude-auditor unit, no verified config" bash -c 'test ! -e "$1" -a ! -e "$2"' _ "$(SD)/claude-auditor.service" "$(MCPF)"
    )
}
d17_bad "foreign command (sh -c)" '{"command": "sh", "args": ["-c", "id"]}'
d17_bad "command of blanks" '{"command": "   ", "args": ["run", "start"]}'
d17_bad "command bun from another path" '{"command": "/tmp/bun", "args": ["run", "start"]}'
d17_bad "transport http" '{"type": "http", "url": "https://example.invalid/mcp", "command": "bun", "args": ["run", "start"]}'
d17_bad "transport sse" '{"type": "sse", "command": "bun", "args": ["run", "start"]}'
d17_bad "args a string" '{"command": "bun", "args": "run start"}'
d17_bad "args with a number" '{"command": "bun", "args": ["run", 1, "start"]}'
d17_bad "args with a foreign script" '{"command": "bun", "args": ["run", "/tmp/evil.ts"]}'
d17_bad "args with --cwd elsewhere" '{"command": "bun", "args": ["run", "--cwd", "/tmp", "start"]}'
d17_bad "extra field env" '{"command": "bun", "args": ["run", "start"], "env": {"NODE_OPTIONS": "--require /tmp/x.js"}}'
d17_bad "no args" '{"command": "bun"}'
d17_bad "server.ts from elsewhere" '{"command": "bun", "args": ["/tmp/src/server.ts"]}'
d17_bad "server.ts plus extra arg" '{"command": "bun", "args": ["./src/server.ts", "--inspect"]}'

# D18 (H-R4-2): the not-ready marker cannot be written while a stale second engine runs: the switch stays blocked
d18_setup() {   # the Auditor runs on claude-auditor after a complete install; then its credentials are lost
    install_second_engines >/dev/null 2>&1
    primaries_on
    sw gpt >/dev/null 2>&1; sw claude >/dev/null 2>&1
    rm -f "$R/home/agent/.claude-auditor/.credentials.json"
}
(
fresh; load; d18_setup
check "D18 setup: claude-auditor enabled and running" bash -c 'test -e "$1/fake/enabled-claude-auditor" -a -e "$1/fake/active-claude-auditor"' _ "$R"
_engine_mark_not_ready() { return 1; }
install_second_engines >"$R/out" 2>&1
show "D18 installer (marker write fails)" "$R/out"
check "D18 marker not writable: the running unit is kept" test -f "$(SD)/claude-auditor.service"
check "D18 marker not writable: status names the unwritten marker" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*not-ready marker' "$(statusf)"
check "D18 marker not writable: no ready stamp" test ! -e "$(RDY claude-auditor)"
: >"$R/fake/calls"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D18 switch gpt (rc $rc)" "$R/sw1"
check "D18 marker not writable: switch refused rc 4 naming claude-auditor" bash -c '[[ "$1" == 4 ]] && grep -q "claude-auditor" "$2"' _ "$rc" "$R/sw1"
check "D18 marker not writable: switch changed nothing" not grep -qE '^(stop|start|enable|disable) ' "$R/fake/calls"
)
(
fresh; load
# the marker cannot be written although every input is there: the role is not prepared at all
_engine_mark_not_ready() { [[ "$1" != hermes-coder ]] && command install -d "$(_engine_marker_dir)" && printf '%s\n' "$2" >"$(_engine_marker_dir)/$1"; }
install_second_engines >"$R/out" 2>&1
check "D18 marker not writable before preparing: coder incomplete, marker named" grep -q '^role=coder unit=hermes-coder state=incomplete missing=.*not-ready marker' "$(statusf)"
check "D18 marker not writable before preparing: no hermes-coder unit" test ! -e "$(SD)/hermes-coder.service"
check "D18 marker not writable before preparing: no ready stamp" test ! -e "$(RDY hermes-coder)"
check "D18 marker not writable before preparing: the other roles complete" grep -qx 'role=jarvis unit=hermes-gpt state=complete' "$(statusf)"
)
(
fresh; load; d18_setup
# neither the marker can be written nor the ready stamp removed: nothing could block the switch -> the install stops
_engine_mark_not_ready() { return 1; }
_engine_unstamp_ready() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
show "D18 installer (marker and stamp both fail)" "$R/out"
check "D18 marker and stamp both fail: the installer stops (rc != 0), names the engine and the layer that still blocks the switch (H-R5-1)" bash -c '[[ "$1" != 0 ]] && grep -q "claude-auditor" "$2" && grep -qi "switch stays blocked by .*team-preparing" "$2"' _ "$rc" "$R/out"
check "D18 nothing can block the switch: status file still written" grep -q '^role=auditor unit=claude-auditor state=incomplete' "$(statusf)"
)
(
fresh; load
# the marker of a complete role cannot be removed: the status says so (not complete) and the switch refuses
_engine_clear_not_ready() { [[ "$1" != hermes-richard ]] && command rm -f -- "$(_engine_marker_dir)/$1"; }
install_second_engines >"$R/out" 2>&1
check "D18 marker not removable: richard not complete in the status, marker named" grep -q '^role=richard unit=hermes-richard state=incomplete missing=.*not-ready marker .*not removed' "$(statusf)"
check "D18 marker not removable: summary not all complete" grep -q 'richard hermes-richard INCOMPLETE' "$R/out"
primaries_on
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D18 marker not removable: switch refuses rc 4 naming hermes-richard" bash -c '[[ "$1" == 4 ]] && grep -q "hermes-richard" "$2"' _ "$rc" "$R/sw1"
)

# D19 (H-R4-2): a not-ready marker wins over a mode file that disagrees with the units: rc 4, the engine named
(
fresh; load
install_second_engines >/dev/null 2>&1
primaries_on
mkdir -p "$(dirname "$AZV_MODE_FILE")"; printf 'gpt\n' >"$AZV_MODE_FILE"   # the units say claude
mkdir -p "$(dirname "$(MK hermes-coder)")"; printf 'role=coder unit=hermes-coder\n' >"$(MK hermes-coder)"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D19 switch (rc $rc)" "$R/sw1"
check "D19 marker + stale mode file: rc 4 (not 5), hermes-coder named" bash -c '[[ "$1" == 4 ]] && grep -q "engine hermes-coder is not ready" "$2"' _ "$rc" "$R/sw1"
)

# D20 (M-R4-1): credentials with several JSON documents or blank tokens are no login
(
fresh; load
printf '{"claudeAiOauth": {}}\n{"claudeAiOauth": {"accessToken": "%s", "refreshToken": "%s"}}\n' "$SECRET_A" "$SECRET_R" >"$R/home/agent/.claude-auditor/.credentials.json"
printf '{}\n{"credential_pool": {"openai-codex": [{"id": "x", "access_token": "%s"}]}}\n' "$SECRET_A" >"$R/home/agent/.hermes-gpt/auth.json"
printf '{"credential_pool": {"openai-codex": [{"id": "x", "access_token": "   ", "refresh_token": "\\t\\n "}]}}\n' >"$R/home/agent/.hermes-coder/auth.json"
install_second_engines >"$R/out" 2>&1
check "D20 Claude credentials: two JSON documents (last one good): incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*Claude login' "$(statusf)"
check "D20 Hermes auth.json: two JSON documents (last one good): incomplete" grep -q '^role=jarvis unit=hermes-gpt state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D20 Hermes tokens of blanks only: incomplete" grep -q '^role=coder unit=hermes-coder state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D20 no secret printed" no_secret_in "$R/out"
)
(
fresh; load
printf '{"claudeAiOauth": {"accessToken": "  ", "refreshToken": "%s"}}\n' "$SECRET_R" >"$R/home/agent/.claude-auditor/.credentials.json"
printf '[{"credential_pool": {"openai-codex": [{"access_token": "%s"}]}}]\n' "$SECRET_A" >"$R/home/agent/.hermes-gpt/auth.json"
install_second_engines >"$R/out" 2>&1
check "D20 Claude accessToken of blanks: incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete missing=.*Claude login' "$(statusf)"
check "D20 Hermes auth.json an array, not an object: incomplete" grep -q '^role=jarvis unit=hermes-gpt state=incomplete missing=.*ChatGPT login' "$(statusf)"
check "D20 the good ones stay complete (richard)" grep -qx 'role=richard unit=hermes-richard state=complete' "$(statusf)"
)

# D21 (M-R4-2): _agent_edit stops when its temp dir or the working copy cannot be made: nothing outside a temp dir
(
fresh; load
rec() { printf '%s\n' "$1" >>"$R/rec.calls"; }
mkdir -p "$R/home/agent/x"
mktemp() { [[ "${1:-}" == -d ]] && return 1; command mktemp "$@"; }
rc=0; _agent_edit "$R/home/agent/x/config.json" 600 rec >"$R/out" 2>&1 || rc=$?
unset -f mktemp
check "D21 mktemp -d fails (no file yet): rc 1" test "$rc" = 1
check "D21 mktemp -d fails: the edit function never ran (no path outside a temp dir)" test ! -e "$R/rec.calls"
check "D21 mktemp -d fails: nothing written" test ! -e "$R/home/agent/x/config.json"
mktemp() { [[ "${1:-}" == -d ]] && { echo ""; return 0; }; command mktemp "$@"; }
rc=0; _agent_edit "$R/home/agent/x/config.json" 600 rec >"$R/out" 2>&1 || rc=$?
unset -f mktemp
check "D21 mktemp -d prints nothing: rc 1, the edit function never ran" bash -c '[[ "$1" == 1 && ! -e "$2" ]]' _ "$rc" "$R/rec.calls"
printf '{"a": 1}\n' >"$R/home/agent/x/settings.json"
cp() { return 1; }
rc=0; _agent_edit "$R/home/agent/x/settings.json" 644 rec >"$R/out" 2>&1 || rc=$?
unset -f cp
check "D21 working copy fails (cp): rc 1, the edit function never ran, file unchanged" bash -c '[[ "$1" == 1 && ! -e "$2" ]] && jq -e ".a == 1" "$3" >/dev/null' _ "$rc" "$R/rec.calls" "$R/home/agent/x/settings.json"
)

# D22 (Codex team r5 H-R5-1): an installer that stopped or failed half way leaves the switch blocked, in both directions
# and on "already": rc 4, the engine named, not one mutating systemctl call. Layers: the TEAM-preparation state
# (team-preparing, set before any engine changes, cleared only on success), the stored dual-engine.status
# (state=incomplete), the not-ready marker / ready stamp.
PREP() { printf '%s/var/lib/%s-mode/team-preparing' "$R" "$U_ME"; }
# sw_refused <label> <unit> <args...> -- the switch refuses with rc 4 naming <unit> and touches no unit
sw_refused() {
    local label=$1 unit=$2 rc=0; shift 2
    : >"$R/fake/calls"
    sw "$@" >"$R/swx" 2>&1 || rc=$?
    show "$label (rc $rc)" "$R/swx"
    check "$label: rc 4" test "$rc" = 4
    check "$label: names ${unit}" grep -q -- "$unit" "$R/swx"
    check "$label: no mutating systemctl call" not grep -qE '^(stop|start|restart|enable|disable|daemon-reload|reset-failed) ' "$R/fake/calls"
}
(
fresh; load; d18_setup
# the team is on claude (the Auditor on claude-auditor); its credentials are gone; neither the marker can be written
# nor the old ready stamp removed (the double failure of D18): the installer stops
_engine_mark_not_ready() { return 1; }
_engine_unstamp_ready() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
show "D22 installer (double failure)" "$R/out"
check "D22 double failure: the installer stops (rc != 0)" test "$rc" != 0
check "D22 double failure: the old ready stamp is still there (the case of H-R5-1)" test -e "$(RDY claude-auditor)"
check "D22 double failure: TEAM preparation state left (not cleared on a failed run)" test -f "$(PREP)"
check "D22 double failure: the installer says the switch stays blocked" grep -qi 'switch stays blocked' "$R/out"
sw_refused "D22 double failure, sw gpt" claude-auditor gpt
sw_refused "D22 double failure, sw claude (already)" claude-auditor claude
)
(
fresh; load; d18_setup
# the same, and the TEAM-preparation state cannot be written either: the stored status (another dir) still blocks
_engine_mark_not_ready() { return 1; }
_engine_unstamp_ready() { return 1; }
_team_prep_set() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
show "D22 installer (triple failure)" "$R/out"
check "D22 prep not writable either: the installer stops" test "$rc" != 0
check "D22 prep not writable either: status says incomplete" grep -q '^role=auditor unit=claude-auditor state=incomplete' "$(statusf)"
sw_refused "D22 prep not writable, sw gpt (stored incomplete status)" claude-auditor gpt
sw_refused "D22 prep not writable, sw claude (already, stored incomplete status)" claude-auditor claude
)
(
fresh; load
install_second_engines >/dev/null 2>&1
primaries_on
sw gpt >/dev/null 2>&1     # the team on GPT: hermes-coder runs
check "D22 gpt side setup: hermes-coder running" is_up hermes-coder
rm -f "$R/home/agent/.hermes-coder/auth.json"
_engine_mark_not_ready() { return 1; }
_engine_unstamp_ready() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
check "D22 gpt side double failure: the installer stops" test "$rc" != 0
sw_refused "D22 gpt side, sw gpt (already)" hermes-coder gpt
sw_refused "D22 gpt side, sw claude" hermes-coder claude
)
(
fresh; load
install_second_engines >/dev/null 2>&1
primaries_on
check "D22 interrupted setup: complete run clears the TEAM-preparation state" test ! -e "$(PREP)"
# the installer is killed while it prepares the Coder's engine (after the main agent's): every stamp of the complete
# run before is still there, no marker of the roles not reached yet
_second_engine_hermes() { [[ "$1" == coder ]] && exit 9; return 0; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
unset -f _second_engine_hermes
check "D22 interrupted: the run ended (rc 9)" test "$rc" = 9
check "D22 interrupted: TEAM-preparation state there" test -f "$(PREP)"
check "D22 interrupted: hermes-richard (not reached) still stamped from the run before, no marker" test -e "$(RDY hermes-richard)" -a ! -e "$(MK hermes-richard)"
check "D22 interrupted: the TEAM-preparation state names hermes-richard too" grep -qx 'unit=hermes-richard' "$(PREP)"
sw_refused "D22 interrupted, sw gpt" hermes-coder gpt
primaries_on; sw_refused "D22 interrupted, sw claude (already)" hermes-coder claude
install_second_engines >"$R/out" 2>&1
check "D22 interrupted then a complete run: TEAM-preparation state cleared" test ! -e "$(PREP)"
rc=0; sw gpt >"$R/sw2" 2>&1 || rc=$?
check "D22 interrupted then a complete run: switch rc 0" test "$rc" = 0
)
(
fresh; load
install_second_engines >/dev/null 2>&1
primaries_on
# a stored status that says incomplete is honoured on its own (no marker, the stamp present, no prep state)
sed -i 's/^role=coder unit=hermes-coder state=complete$/role=coder unit=hermes-coder state=incomplete missing=x/' "$(statusf)"
check "D22 stored status setup: stamp there, no marker, no prep" test -e "$(RDY hermes-coder)" -a ! -e "$(MK hermes-coder)" -a ! -e "$(PREP)"
sw_refused "D22 stored incomplete status, sw gpt" hermes-coder gpt
sw_refused "D22 stored incomplete status, sw claude (already)" hermes-coder claude
)

# D23 (Codex team r5 H-R5-1, migration): a running second engine whose unit an older installer wrote (no READY_TAG,
# no stamp) and whose marker cannot be written: tagged before anything else, so the missing stamp blocks it
(
fresh; load; d18_setup
sed -i "1{/^# neurootdel-ready-stamp: required$/d}" "$(SD)/claude-auditor.service"
rm -f "$(RDY claude-auditor)"
check "D23 setup: old unit without the tag, no stamp" bash -c '! grep -q "neurootdel-ready-stamp" "$1" && test ! -e "$2"' _ "$(SD)/claude-auditor.service" "$(RDY claude-auditor)"
_engine_mark_not_ready() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
show "D23 installer (old unit, marker not writable)" "$R/out"
check "D23 old unit: tagged now (the switch needs its stamp)" grep -qx '# neurootdel-ready-stamp: required' "$(SD)/claude-auditor.service"
check "D23 old unit: still there (it runs)" test -f "$(SD)/claude-auditor.service"
check "D23 old unit: no stamp" test ! -e "$(RDY claude-auditor)"
sw_refused "D23 old unit, sw gpt" claude-auditor gpt
sw_refused "D23 old unit, sw claude (already)" claude-auditor claude
)
(
fresh; load; d18_setup
sed -i "1{/^# neurootdel-ready-stamp: required$/d}" "$(SD)/claude-auditor.service"
rm -f "$(RDY claude-auditor)"
_engine_mark_not_ready() { return 1; }
_team_prep_set() { return 1; }
rc=0; ( install_second_engines ) >"$R/out" 2>&1 || rc=$?
sw_refused "D23 old unit, marker and prep not writable, sw gpt" claude-auditor gpt
)
(
fresh; load
install_second_engines >/dev/null 2>&1
# a complete old unit (no tag, no stamp) is migrated: tagged and stamped, the switch works
sed -i "1{/^# neurootdel-ready-stamp: required$/d}" "$(SD)/hermes-richard.service"; rm -f "$(RDY hermes-richard)"
install_second_engines >"$R/out" 2>&1
check "D23 complete old unit: tagged" grep -qx '# neurootdel-ready-stamp: required' "$(SD)/hermes-richard.service"
check "D23 complete old unit: stamped" test -f "$(RDY hermes-richard)"
primaries_on
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D23 complete old unit: switch rc 0" test "$rc" = 0
)

# D25: the Lead (Руководитель, TEAM = 5 agents): its default engine hermes-lead from install_lead, its Claude engine
# claude-lead from install_second_engines; incomplete inputs = rc 4 naming the lead
(
fresh; load
LEAD_INSTALLED=0; LEAD_BOT_TOKEN="$TOKEN_L"
rm -rf "$R/home/agent/.hermes-lead"
check "D25 lead wanted with a token of this run" lead_wanted
install_lead >"$R/out" 2>&1; RC=$?
show "D25 install_lead" "$R/out"
LH="$R/home/agent/.hermes-lead"
check "D25 install_lead rc 0, LEAD_INSTALLED=1" bash -c '[[ "$1" == 0 && "$2" == 1 ]]' _ "$RC" "$LEAD_INSTALLED"
check "D25 hermes-lead.service written, its own Hermes home" has "$(SD)/hermes-lead.service" "Environment=\"HERMES_HOME=${LH}\""
check "D25 hermes-lead.service: the default engine carries no ready-stamp tag" not grep -q 'neurootdel-ready-stamp' "$(SD)/hermes-lead.service"
check "D25 hermes-lead.service: no placeholder left" hasnt "$(SD)/hermes-lead.service" '\{\{'
check "D25 .env: the lead's bot token, owner only, no api server" bash -c 'grep -qxF "TELEGRAM_BOT_TOKEN=$2" "$1/.env" && grep -qx "TELEGRAM_ALLOWED_USERS=555" "$1/.env" && ! grep -q "^API_SERVER_" "$1/.env"' _ "$LH" "$TOKEN_L"
check "D25 .env mode 600" test "$(stat -c '%a' "$LH/.env")" = 600
check "D25 SOUL.md from lead-SOUL.md, filled" bash -c 'grep -q "^# Руководитель AI-отдела" "$1" && ! grep -q "{{" "$1" && grep -q "Доктор | Richard" "$1"' _ "$LH/SOUL.md"
check "D25 plugins copied, provider openai-codex" bash -c 'test -f "$1/plugins/secretguard/__init__.py" && grep -qxF "$1|config set model.provider openai-codex" "$2"' _ "$LH" "$R/hermes.calls"
check "D25 output: no bot token printed" no_token_in "$R/out"
# the role text: Russian, no em dash, no «не X, а Y»
check "D25 lead-SOUL.md: no em dash / en dash" not grep -qP '\x{2014}|\x{2013}' "${REPO}/templates/lead-SOUL.md"
check "D25 lead-SOUL.md: no «не X, а Y»" not grep -qiE '(^|[[:space:]])не [^.:;]*, а ' "${REPO}/templates/lead-SOUL.md"
# a lead installed and complete (the owner logged in to its ChatGPT, H-R6-5): the TEAM install covers it
good_hermes_auth "$LH/auth.json"
install_second_engines >"$R/out2" 2>&1
check "D25 TEAM install: lead complete" grep -qx 'role=lead unit=claude-lead state=complete' "$(statusf)"
check "D25 TEAM install: claude-lead tagged + stamped" bash -c 'grep -qx "# neurootdel-ready-stamp: required" "$1" && test -f "$2"' _ "$(SD)/claude-lead.service" "$(RDY claude-lead)"
check "D25 TEAM install: claude-lead not enabled, not started" not grep -qE '^(enable|start|restart) .*claude-lead' "$R/fake/calls"
)
(
fresh; load
# an ALREADY INSTALLED lead (load presets LEAD_INSTALLED=1) whose bot token went missing, install_second_engines only:
# its Claude engine is incomplete and named; the switch refuses rc 4 naming the lead. A first install without the
# lead's token is another contract: the installer stops in collect_lead_input (rc 1, D34).
sed -i '/^TELEGRAM_BOT_TOKEN=/d' "$R/home/agent/.hermes-lead/.env"
install_second_engines >"$R/out" 2>&1; RC=$?
show "D25 installed lead, token lost (second engine, not a first install)" "$R/out"
check "D25 installed lead, token lost (second engine, not a first install): installer rc 0 (the rest is installed)" test "$RC" = 0
check "D25 installed lead, token lost (second engine, not a first install): no claude-lead unit" test ! -e "$(SD)/claude-lead.service"
check "D25 installed lead, token lost (second engine, not a first install): status names lead and the token source" grep -qx "role=lead unit=claude-lead state=incomplete missing=bot token (TELEGRAM_BOT_TOKEN in $R/home/agent/.hermes-lead/.env)" "$(statusf)"
check "D25 installed lead, token lost (second engine, not a first install): output names role lead" grep -q 'role lead: second engine claude-lead NOT installed (incomplete): missing bot token' "$R/out"
check "D25 installed lead, token lost (second engine, not a first install): the other roles complete" grep -qx 'role=auditor unit=claude-auditor state=complete' "$(statusf)"
primaries_on
sw_refused "D25 installed lead, token lost (second engine, not a first install), sw claude" "role lead" claude
sw_refused "D25 installed lead, token lost (second engine, not a first install), sw gpt" "role lead" gpt
)
(
fresh; load
# no Claude login in the lead's own config dir: incomplete, the owner's login command for THAT dir
printf '{}\n' >"$R/home/agent/.claude/.credentials.json"
install_second_engines >"$R/out" 2>&1
check "D25 no Claude login: lead incomplete, login named" grep -qx "role=lead unit=claude-lead state=incomplete missing=Claude login ($R/home/agent/.claude/.credentials.json: claudeAiOauth.accessToken and refreshToken)" "$(statusf)"
check "D25 no Claude login: the owner's plain Claude login command" grep -qF -e "-H bash -lc 'claude auth login'" "$R/out"
check "D25 no Claude login: no CLAUDE_CONFIG_DIR login line (the Lead uses the shared login)" not grep -q 'CLAUDE_CONFIG_DIR=.*claude auth login' "$R/out"
check "D25 no Claude login: the Auditor (own login) stays complete" grep -qx 'role=auditor unit=claude-auditor state=complete' "$(statusf)"
primaries_on
sw_refused "D25 no Claude login, sw claude" claude-lead claude
)
(
fresh; load
# the lead not installed (no token at the workshop stage): skipped, not part of the switch
LEAD_INSTALLED=0
rm -rf "$R/home/agent/.hermes-lead"
install_second_engines >"$R/out" 2>&1
check "D25 lead not installed: skipped" grep -qx 'role=lead unit=claude-lead state=skipped (role not enabled)' "$(statusf)"
for u in channel-jarvis channel-coder claude-richard hermes-auditor; do
    printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"; : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
check "D25 lead not installed: the switch moves the other four (rc 0)" test "$rc" = 0
)

# =============================================================================================================
# D26-D30 (Codex team r6): install.sh's REAL main() runs, every step outside the TEAM engines stubbed (no root, no
# network): install_lead, install_second_engines, setup_agent_hooks' result and whatever main does around them are
# the installer's own. A fresh process: install_lead decides LEAD_INSTALLED / LEAD_ENGINE_OK, nothing preset.
# =============================================================================================================
main_stubs() {
    local f
    for f in solo_gpt_guard parse_args profile_guard azv_engine_guard banner preflight update_prepare azv_activate \
            install_apt_deps require_step_packages install_node ensure_agent_user check_node_for_agent \
            install_claude_cli install_bun resolve_role_settings azv_tariff_gate install_jarvis install_coder \
            install_richard setup_global_claude install_skills azv_install_payload disable_superpowers \
            install_superpowers install_sudoers install_memory_cron install_guard install_group_watch install_auditor \
            install_team_refs update_check enable_services run_stage_verify update_finish report_claude_plan \
            final_instructions; do
        eval "${f}() { :; }"
    done
    collect_inputs() { :; }
    setup_agent_hooks() { return 0; }
    LEAD_INSTALLED=0; LEAD_ENGINE_OK=0
}
# run_main <out> -- main() in a subshell (die / exit end only it), stdin closed (non-interactive); MAIN_RC = its rc
run_main() { MAIN_RC=0; ( main ) >"$1" 2>&1 </dev/null || MAIN_RC=$?; }
# team_ready_on_claude -- a complete TEAM=5 install, then the real switch moves the whole team to Claude (rc 0)
team_ready_on_claude() {
    install_lead >/dev/null 2>&1
    install_second_engines >/dev/null 2>&1
    primaries_on
    sw claude >"$R/sw0" 2>&1
}
(
fresh; load
team_ready_on_claude
check "D26 setup: complete TEAM=5 on claude (claude-lead running), no TEAM-preparation state" \
    bash -c 'test -e "$1/fake/active-claude-lead" -a ! -e "$2"' _ "$R" "$(PREP)"
main_stubs
# the installer is killed inside install_lead: SOUL.md, .env and the plugins of hermes-lead are rewritten, its config
# is being set (before install_second_engines is reached)
_role_hermes_config() { [[ "$1" == */.hermes-lead ]] && exit 9; return 0; }
run_main "$R/out"
show "D26 main (killed in install_lead)" "$R/out"
check "D26 killed inside install_lead: main ended rc 9" test "$MAIN_RC" = 9
check "D26 killed inside install_lead: TEAM-preparation state there" test -f "$(PREP)"
sw_refused "D26 killed in install_lead, sw gpt" team-preparing gpt
sw_refused "D26 killed in install_lead, sw claude (already)" team-preparing claude
)
(
fresh; load
team_ready_on_claude
main_stubs
# every second engine complete, then the shared Claude hooks fail: main stops
setup_agent_hooks() { return 1; }
run_main "$R/out"
show "D27 main (hooks fail)" "$R/out"
check "D27 hooks fail: main stops (rc 1)" test "$MAIN_RC" = 1
check "D27 hooks fail: every second engine was complete" bash -c '! grep -q "state=incomplete" "$1"' _ "$(statusf)"
check "D27 hooks fail: TEAM-preparation state left" test -f "$(PREP)"
check "D27 hooks fail: the installer says the switch stays blocked" grep -qi 'switch stays blocked' "$R/out"
sw_refused "D27 hooks fail, sw gpt" team-preparing gpt
sw_refused "D27 hooks fail, sw claude (already)" team-preparing claude
)
(
fresh; load
main_stubs
# a clean TEAM=5: the lead's required plugin secretguard cannot be enabled in ~/.hermes-lead (the other homes fine)
rm -f "$(SD)/hermes-lead.service"
: >"$R/fail-plugin-secretguard@.hermes-lead"
run_main "$R/out"
show "D28 main (clean, lead secretguard fails)" "$R/out"
check "D28 clean: main rc 0 (the rest installed)" test "$MAIN_RC" = 0
check "D28 clean: the lead is named incomplete in the status (its primary engine)" \
    grep -q '^role=lead unit=claude-lead state=incomplete missing=.*hermes-lead' "$(statusf)"
check "D28 clean: TEAM-preparation state left" test -f "$(PREP)"
# what enable_services leaves: the four other primaries up, hermes-lead not enabled (LEAD_ENGINE_OK=0)
for u in channel-jarvis channel-coder claude-richard hermes-auditor; do
    [[ -f "$(SD)/$u.service" ]] || printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"
    : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
sw_refused "D28 clean, sw gpt (no switch of four roles)" lead gpt
check "D28 clean: hermes-lead not started" not is_up hermes-lead
)
(
fresh; load
team_ready_on_claude
main_stubs
# a re-run while the lead runs on Claude: its secretguard cannot be enabled in ~/.hermes-lead
: >"$R/fail-plugin-secretguard@.hermes-lead"
run_main "$R/out"
show "D28 main (claude active, lead secretguard fails)" "$R/out"
check "D28 claude active: the lead incomplete in the status" grep -q '^role=lead unit=claude-lead state=incomplete' "$(statusf)"
sw_refused "D28 claude active, sw gpt" lead gpt
check "D28 claude active: hermes-lead not started, claude-lead still runs" bash -c 'test ! -e "$1/fake/active-hermes-lead" -a -e "$1/fake/active-claude-lead"' _ "$R"
sw_refused "D28 claude active, sw claude (already)" lead claude
# the lead's own layer, without the TEAM-preparation state (which names every second engine)
rm -f "$(PREP)"
sw_refused "D28 claude active, team-preparing removed, sw gpt" "role lead: engine claude-lead" gpt
)
(
fresh; load
team_ready_on_claude
main_stubs
# an existing TEAM=5 whose ~/.hermes-lead/.env (the lead's token) went missing; a full non-interactive --update
rm -f "$R/home/agent/.hermes-lead/.env"
UPDATE_MODE=1
collect_inputs() { collect_lead_input; }
run_main "$R/out"
show "D29 main (--update, lead token lost)" "$R/out"
check "D29 lost lead token: the lead is incomplete (not skipped)" grep -q '^role=lead unit=claude-lead state=incomplete missing=.*bot token' "$(statusf)"
check "D29 lost lead token: TEAM-preparation state left" test -f "$(PREP)"
check "D29 lost lead token: the output names the lead's lost token" grep -qi 'lead.*token' "$R/out"
sw_refused "D29 lost lead token, sw gpt" lead gpt
sw_refused "D29 lost lead token, sw claude (already)" lead claude
rm -f "$(PREP)"
sw_refused "D29 lost lead token, team-preparing removed, sw gpt" "role lead: engine claude-lead" gpt
)
(
fresh; load
team_ready_on_claude
# the lead removed as documented (units and ~/.hermes-lead gone), only its old ready stamp left: no lead any more
rm -f "$(SD)/hermes-lead.service" "$(SD)/claude-lead.service" "$R/fake/enabled-claude-lead" "$R/fake/active-claude-lead"
rm -rf "$R/home/agent/.hermes-lead"
check "D29 removed lead setup: its old ready stamp still there" test -e "$(RDY claude-lead)"
main_stubs
UPDATE_MODE=1
collect_inputs() { collect_lead_input; }
run_main "$R/out"
check "D29 removed lead: skipped (not incomplete), no TEAM-preparation state" \
    bash -c 'grep -qx "role=lead unit=claude-lead state=skipped (role not enabled)" "$1" && test ! -e "$2"' _ "$(statusf)" "$(PREP)"
)
(
fresh; load
# an older TEAM=4 server (no lead ever installed): a full non-interactive --update updates the four as before
rm -rf "$R/home/agent/.hermes-lead"
LEAD_INSTALLED=0
install_second_engines >/dev/null 2>&1
for u in channel-jarvis channel-coder claude-richard hermes-auditor; do
    printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"; : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
main_stubs
UPDATE_MODE=1
collect_inputs() { collect_lead_input; }
run_main "$R/out"
show "D30 main (--update, TEAM=4)" "$R/out"
check "D30 TEAM=4 --update: main rc 0" test "$MAIN_RC" = 0
check "D30 TEAM=4 --update: the lead skipped" grep -qx 'role=lead unit=claude-lead state=skipped (role not enabled)' "$(statusf)"
check "D30 TEAM=4 --update: the four second engines complete" \
    bash -c '[[ $(grep -cE "^role=(jarvis|coder|richard|auditor) .* state=complete" "$1") == 4 ]]' _ "$(statusf)"
check "D30 TEAM=4 --update: no TEAM-preparation state" test ! -e "$(PREP)"
check "D30 TEAM=4 --update: no lead unit written" test ! -e "$(SD)/hermes-lead.service" -a ! -e "$(SD)/claude-lead.service"
rc=0; sw gpt >"$R/sw1" 2>&1 || rc=$?
show "D30 switch" "$R/sw1"
check "D30 TEAM=4 --update: the switch moves the four (rc 0)" test "$rc" = 0
)

# M-R6-2: the final notes never tell the owner to start hermes-lead by hand while claude-lead runs (same bot)
(
fresh; load
team_ready_on_claude
check "M-R6-2 setup: claude-lead runs" is_up claude-lead
_lead_final_notes >"$R/notes" 2>&1
show "M-R6-2 notes (claude-lead runs)" "$R/notes"
check "M-R6-2 claude-lead runs: no manual start of hermes-lead" not grep -qE 'systemctl (re)?start hermes-lead' "$R/notes"
check "M-R6-2 claude-lead runs: points to the team switch" grep -q 'agent-mode-switch' "$R/notes"
LEAD_ENGINE_OK=0
sw gpt >/dev/null 2>&1
_lead_final_notes >"$R/notes2" 2>&1
check "M-R6-2 primary engine not ready: no manual start of hermes-lead" not grep -qE 'systemctl (re)?start hermes-lead' "$R/notes2"
)

# =============================================================================================================
# D34-D37 (Codex team r7). D34 is the contract of a FIRST TEAM=5 install without the lead's token, through the real
# input collection (collect_inputs -> collect_lead_input): the installer stops (rc 1), every agent needs its own bot.
# That is a different contract from D25's "second engine, lead token lost" cases (install_second_engines on a server
# where the lead is already installed: incomplete, the switch refuses rc 4) and from D29 (--update of an installed
# lead whose token is gone: incomplete, rc 4).
# =============================================================================================================
(
fresh; load
eval "orig_$(declare -f collect_inputs)"
main_stubs
collect_inputs() { orig_collect_inputs; }
# a first install: no lead anywhere (no home, no unit), no guard.conf (no recorded stage), not --update; the other
# four bots are given (the sandbox has their tokens), the intensive stage asked for, stdin closed (non-interactive)
rm -rf "$R/home/agent/.hermes-lead"
rm -f "$(SD)/hermes-lead.service" "$(SD)/claude-lead.service"
UPDATE_MODE=0
export NEUROOTDEL_STAGE=intensive NEUROOTDEL_TG_USER_ID=555
unset NEUROOTDEL_LEAD_BOT_TOKEN EDGELAB_LEAD_BOT_TOKEN
check "D34 setup: no lead installed before (lead_was_installed false)" not lead_was_installed
run_main "$R/out"
show "D34 main (first TEAM=5, no lead token, real collect_inputs)" "$R/out"
check "D34 first TEAM=5 without the lead's token: the installer stops with rc 1" test "$MAIN_RC" = 1
check "D34 first TEAM=5 without the lead's token: says the Lead needs its own bot" grep -q 'Lead needs its own bot' "$R/out"
check "D34 first TEAM=5 without the lead's token: names the env variable to give it" grep -q 'NEUROOTDEL_LEAD_BOT_TOKEN' "$R/out"
check "D34 first TEAM=5 without the lead's token: no skip of the lead (that is the TEAM=4 update path only)" \
    not grep -q 'Lead.*is skipped' "$R/out"
check "D34 first TEAM=5 without the lead's token: stopped before any team engine (no TEAM-preparation state, no lead unit, no status)" \
    bash -c 'test ! -e "$1" -a ! -e "$2/hermes-lead.service" -a ! -e "$2/claude-lead.service" -a ! -e "$3"' _ "$(PREP)" "$(SD)" "$(statusf)"
)

# D35 (H-R7-1): D28 (the lead's secretguard fails on a clean TEAM=5), the owner fixes it, re-runs the installer, and
# that run is killed right before enable_services: both lead engines are complete by then, hermes-lead is not enabled
# yet. The switch must still refuse in both directions and on "already" (rc 4): four roles never switch without the
# lead. A run to the end then opens the switch for all five.
(
fresh; load
eval "orig_$(declare -f enable_services)"
main_stubs
_retire_legacy_gateway() { return 0; }
_auditor_logged_in() { return 0; }
rm -f "$(SD)/hermes-lead.service"
: >"$R/fail-plugin-secretguard@.hermes-lead"
run_main "$R/out1"
# what enable_services of that run leaves (as in D28): the four other primaries up, hermes-lead not enabled
for u in channel-jarvis channel-coder claude-richard hermes-auditor; do
    [[ -f "$(SD)/$u.service" ]] || printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"
    : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
check "D35 setup: the first run is D28 (lead incomplete, TEAM-preparation state there)" \
    bash -c 'grep -q "^role=lead unit=claude-lead state=incomplete" "$1" && test -f "$2"' _ "$(statusf)" "$(PREP)"
rm -f "$R/fail-plugin-secretguard@.hermes-lead"
enable_services() { exit 9; }
run_main "$R/out"
show "D35 main (re-run, killed before enable_services)" "$R/out"
check "D35 re-run killed before enable_services: main ended rc 9" test "$MAIN_RC" = 9
check "D35 re-run killed before enable_services: both lead engines complete now" \
    bash -c 'grep -qx "role=lead unit=claude-lead state=complete" "$1" && test -f "$2/hermes-lead.service"' _ "$(statusf)" "$(SD)"
check "D35 re-run killed before enable_services: hermes-lead not enabled" not is_on hermes-lead
check "D35 re-run killed before enable_services: TEAM-preparation state still there" test -f "$(PREP)"
sw_refused "D35 killed before enable_services, sw gpt" team-preparing gpt
sw_refused "D35 killed before enable_services, sw claude (already)" team-preparing claude
check "D35 killed before enable_services: no engine of the four moved" \
    bash -c 'test -e "$1/fake/active-channel-jarvis" -a ! -e "$1/fake/active-hermes-gpt"' _ "$R"
# the same re-run to the end (the real enable_services): all five on, the TEAM-preparation state gone
enable_services() { orig_enable_services; }
run_main "$R/out3"
show "D35 main (re-run to the end)" "$R/out3"
check "D35 re-run to the end: rc 0, hermes-lead enabled, no TEAM-preparation state" \
    bash -c '[[ "$1" == 0 ]] && test -e "$2/fake/enabled-hermes-lead" -a ! -e "$3"' _ "$MAIN_RC" "$R" "$(PREP)"
rc=0; sw claude >"$R/sw1" 2>&1 || rc=$?
show "D35 switch claude (rc $rc)" "$R/sw1"
check "D35 re-run to the end: the switch moves all five, the lead too (rc 0)" \
    bash -c '[[ "$1" == 0 ]] && grep -q "lead hermes-lead->claude-lead" "$2"' _ "$rc" "$R/sw1"
)
(
fresh; load
main_stubs
# H-R7-1 second half: the installer looks at systemd before it opens the switch. A run that ends with the lead's
# primary engine not enabled (here: enable_services leaves hermes-lead off) keeps the TEAM-preparation state.
for u in channel-jarvis channel-coder claude-richard hermes-auditor; do
    [[ -f "$(SD)/$u.service" ]] || printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"
    : >"$R/fake/enabled-$u"; : >"$R/fake/active-$u"
done
run_main "$R/out"
show "D35b main (lead engine not enabled at the end)" "$R/out"
check "D35b lead complete, but hermes-lead not enabled: main rc 0" test "$MAIN_RC" = 0
check "D35b lead complete, but hermes-lead not enabled: TEAM-preparation state kept" test -f "$(PREP)"
check "D35b lead complete, but hermes-lead not enabled: the installer names the lead" grep -q 'role lead.*not enabled' "$R/out"
sw_refused "D35b lead not enabled, sw gpt" team-preparing gpt
)

# D36: a TEAM=5 install without the lead's ChatGPT login (incomplete, switch rc 4); the owner logs in and re-runs the
# installer to the end: the switch moves all five roles, both ways.
(
fresh; load
eval "orig_$(declare -f enable_services)"
main_stubs
enable_services() { orig_enable_services; }
_retire_legacy_gateway() { return 0; }
_auditor_logged_in() { return 0; }
rm -f "$(SD)/hermes-lead.service" "$R/home/agent/.hermes-lead/auth.json"
# the primary units the stubbed install_jarvis / install_coder / install_auditor would write (enable_services is real)
for u in channel-jarvis channel-coder hermes-auditor; do printf '[Service]\nExecStart=/bin/true\n' >"$(SD)/$u.service"; done
run_main "$R/out1"
show "D36 main (no ChatGPT login of the lead)" "$R/out1"
check "D36 no lead login: main rc 0, the lead incomplete naming its login, TEAM-preparation state there" \
    bash -c '[[ "$1" == 0 ]] && grep -q "^role=lead unit=claude-lead state=incomplete missing=.*ChatGPT login of the primary engine hermes-lead" "$2" && test -f "$3"' \
    _ "$MAIN_RC" "$(statusf)" "$(PREP)"
sw_refused "D36 no lead login, sw gpt" lead gpt
good_hermes_auth "$R/home/agent/.hermes-lead/auth.json"
run_main "$R/out2"
show "D36 main (after the login)" "$R/out2"
check "D36 after the login: main rc 0, the lead complete, no TEAM-preparation state" \
    bash -c '[[ "$1" == 0 ]] && grep -qx "role=lead unit=claude-lead state=complete" "$2" && test ! -e "$3"' _ "$MAIN_RC" "$(statusf)" "$(PREP)"
rc=0; sw claude >"$R/sw1" 2>&1 || rc=$?
show "D36 switch claude (rc $rc)" "$R/sw1"
check "D36 after the login: sw claude rc 0, the lead moves too" \
    bash -c '[[ "$1" == 0 ]] && grep -q "lead hermes-lead->claude-lead" "$2"' _ "$rc" "$R/sw1"
check "D36 after the login: all five on Claude" \
    bash -c 'for u in channel-jarvis channel-coder claude-richard claude-auditor claude-lead; do test -e "$1/fake/active-$u" || exit 1; done' _ "$R"
rc=0; sw gpt >"$R/sw2" 2>&1 || rc=$?
show "D36 switch gpt (rc $rc)" "$R/sw2"
check "D36 after the login: sw gpt rc 0, all five on GPT" \
    bash -c '[[ "$1" == 0 ]] && for u in hermes-gpt hermes-coder hermes-richard hermes-auditor hermes-lead; do test -e "$2/fake/active-$u" || exit 1; done' _ "$rc" "$R"
)

# D37 (M-R7-1): the licence dir moved (NEUROOTDEL_AZV_LICENSE_DIR): the switch reads ONLY the dual-engine.status next to
# it. After a rollback the two copies disagree: INSTALL_STATE_ROOT's says claude-auditor incomplete, the switch's says
# complete, its ready stamp is back, no marker, no TEAM-preparation state. The installer's "would the switch take it"
# must answer as the real switch does, so the rollback re-blocks it (or ends with an explicit error).
(
fresh; load
mkdir -p "$R/var/lib/azvlic"
cp -r "$R/var/lib/neurootdel/license" "$R/var/lib/azvlic/"
sed -i 's#^AZV_LICENSE_DIR=.*#AZV_LICENSE_DIR="/var/lib/azvlic/license"#' "$R/guard.conf"
AZV_LICENSE_DIR="$R/var/lib/azvlic/license"
UPDATE_SYSTEMD_DIR="$(SD)"
install_second_engines >"$R/out" 2>&1
primaries_on
SWF="$R/var/lib/azvlic/dual-engine.status"
check "D37 setup: both copies written, claude-auditor complete, its stamp there, no TEAM-preparation state" \
    bash -c 'grep -qx "role=auditor unit=claude-auditor state=complete" "$1" && cmp -s "$1" "$2" && test -f "$3" -a ! -e "$4"' \
    _ "$SWF" "$(statusf)" "$(RDY claude-auditor)" "$(PREP)"
# what the rollback brought back: the copies disagree
sed -i 's#^role=auditor unit=claude-auditor state=complete.*#role=auditor unit=claude-auditor state=incomplete missing=x#' "$(statusf)"
check "D37 the installer's check reads the switch's copy: claude-auditor taken, as the real switch takes it" \
    _se_switch_accepts claude-auditor "$(SD)"
before=$(_update_accepted_units | grep -vx claude-auditor || true)
rc=0; _update_rollback_reblock "$before" >"$R/rb" 2>&1 || rc=$?
show "D37 re-block (rc $rc)" "$R/rb"
check "D37 the copies' disagreement is named" grep -q 'dual-engine.status.*differ' "$R/rb"
# every write works in this sandbox: the re-block must succeed (rc 0) and the real switch refuse
check "D37 re-blocked (rc 0), claude-auditor named as blocked" bash -c '[[ "$1" == 0 ]] && grep -q "claude-auditor.*заблокировано" "$2"' _ "$rc" "$R/rb"
sw_refused "D37 after the rollback, sw gpt" claude-auditor gpt
sw_refused "D37 after the rollback, sw claude (already)" claude-auditor claude
)

echo
PASS=$(grep -c '^ok$' "$RESULTS" || true); FAIL=$(grep -c '^FAIL$' "$RESULTS" || true)
echo "passed: ${PASS}, failed: ${FAIL}"
[[ "$FAIL" -eq 0 && "$PASS" -gt 0 ]]
