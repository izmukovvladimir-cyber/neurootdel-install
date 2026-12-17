#!/usr/bin/env bash
# neurootdel-install -- НЕЙРООТДЕЛ AI Agent installer (3-Claude architecture)
#
# Installs on a fresh Ubuntu 22.04 / 24.04 VPS:
#   - neurootdel user (dedicated, non-login-privileged); a server that already
#     has an edgelab install keeps the edgelab user and its paths
#     (see select_install_names)
#   - Node.js 22 + Python 3.12 + Claude Code CLI
#   - Jarvis: izmukovvladimir-cyber/dashi-plugin-claude-code (pinned commit, PLUGIN_COMMIT_DEFAULT) -> systemd unit channel-jarvis
#     (a server that still runs the old claude-gateway is migrated; see --rollback)
#   - Richard: izmukovvladimir-cyber/claude-code-telegram v1.6.0 -> systemd unit claude-richard
#   - Auditor (optional, own bot): Hermes Agent (NousResearch, pinned commit HERMES_COMMIT) on GPT through the
#     owner's ChatGPT login -> systemd units hermes-auditor + hermes-auditor-bridge
#
# Both agents share Anthropic Max OAuth from /home/neurootdel/.claude/
# Operator runs `sudo -u neurootdel -i bash -lc 'claude auth login'` once after install finishes.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/izmukovvladimir-cyber/neurootdel-install/main/install.sh -o /root/neurootdel-install.sh && sudo bash /root/neurootdel-install.sh
#   # or
#   sudo bash /root/neurootdel-install.sh
#   sudo bash /root/neurootdel-install.sh --rollback   # Jarvis back to the old claude-gateway unit
#   sudo bash /root/neurootdel-install.sh --solo # «Агент за вечер»: asks for the personal key first
#                                  # (or NEUROOTDEL_AZV_KEY=...), stops without a valid one
#   sudo bash /root/neurootdel-install.sh --solo --tariff TEAM   # asks for TEAM features: the signed tariff receipt
#                                  # of the activation must cover them (docs/tariffs-and-mode-switch.md)
#   sudo bash /root/neurootdel-install.sh --stage workshop    # stage 1: Jarvis + Richard
#   sudo bash /root/neurootdel-install.sh --stage intensive   # stage 2: adds Coder + Auditor
#   sudo bash /root/neurootdel-install.sh --solo --tariff TEAM --roles lead,richard   # TEAM for one client: only the
#                                  # chosen roles (jarvis coder richard auditor lead; richard = the server doctor, always
#                                  # required); a later run with a wider --roles adds roles (docs/2068-roles-and-doctor.md)
#   sudo bash /root/neurootdel-install.sh --azv-owner-rules   # installed «Агент за вечер»: rules 1-4 -> 9-13, Superpowers off
#   sudo NEUROOTDEL_AZV_KEY=... bash /root/neurootdel-install.sh --update   # installed «Агент за вечер»: current
#                                  # rules, hooks, soul; copy first, memory and owner files kept, no questions
#   sudo bash /root/neurootdel-install.sh --update-rollback [dir]   # back to the copy of the last --update
#   sudo neurootdel-verify                                    # end-of-stage check, any time
#   sudo bash /root/neurootdel-install.sh --profile gpt-only  # the agent + the server doctor on GPT (Hermes + ChatGPT login), no Claude at all
#   sudo bash /root/neurootdel-install.sh --profile gpt-only --uninstall   # take that profile off again
#
# Every agent has its OWN Telegram bot, and within a stage every bot is required: the installer asks
# again until the token passes getMe and is not another agent's bot (no tty: stops instead).
# Without --stage the installer asks for the stage; without a tty it takes the stage this server is
# already on (intensive when Coder or Auditor is here or their tokens are given), else workshop.
#
# Env overrides (non-interactive). The old EDGELAB_* names are still accepted
# when the NEUROOTDEL_* one is not set:
#   NEUROOTDEL_JARVIS_BOT_TOKEN   Jarvis Telegram bot token
#   NEUROOTDEL_JARVIS_BOT_USER    Jarvis bot @username (no @)
#   NEUROOTDEL_RICHARD_BOT_TOKEN  Richard Telegram bot token
#   NEUROOTDEL_RICHARD_BOT_USER   Richard bot @username (no @)
#   NEUROOTDEL_CODER_BOT_TOKEN    Coder (technical specialist) bot token, required at --stage intensive
#   NEUROOTDEL_CODER_BOT_USER     Coder bot @username (no @)
#   NEUROOTDEL_AUDITOR_BOT_TOKEN  Auditor (Hermes on GPT) bot token, required at --stage intensive
#   NEUROOTDEL_STAGE              workshop | intensive (same as --stage)
#   NEUROOTDEL_ROLES              chosen TEAM roles, e.g. lead,richard (same as --roles; richard always in it);
#                                 only the bots of the chosen roles are required
#   NEUROOTDEL_AUDITOR_BOT_USER   Auditor bot @username (no @)
#   NEUROOTDEL_AUDITOR_MODEL      Auditor model on the ChatGPT login (default: GPT_MODEL_DEFAULT)
#   NEUROOTDEL_TG_USER_ID        Operator Telegram numeric ID
#   NEUROOTDEL_SUPERVISOR_TG_ID   Optional second trusted Telegram numeric ID (installer
#                                 supervisor) for the starter secrets rule; empty = none
#   NEUROOTDEL_USER_NAME          Operator display name (for Jarvis CLAUDE.md)
#   NEUROOTDEL_LANGUAGE           Operator language (default: Russian)
#   NEUROOTDEL_TIMEZONE           Operator timezone (default: Europe/Moscow)
#   NEUROOTDEL_AGENT_NAME         Main agent's name (default: Jarvis)
#   NEUROOTDEL_DOCTOR_NAME        Server-doctor's name (default: Richard)
#   NEUROOTDEL_AGENT_MODEL        Model id of the main agent (default: AGENT_MODEL_DEFAULT)
#   NEUROOTDEL_DOCTOR_MODEL       Model id of the server-doctor (default: DOCTOR_MODEL_DEFAULT)
#   NEUROOTDEL_BRIEF_DIR          Where the client's brief and call transcripts lie, e.g.
#                                 ~/knowledge/istochniki/ (empty = "бриф не передан")
#   NEUROOTDEL_CORRECTION_GROUP_CHAT_IDS  Groups (-100...) where the owner's corrections are caught
#   NEUROOTDEL_BACKUP_REPO        Owner's PRIVATE GitHub repo for the nightly off-server memory copy,
#                                 git@github.com:<owner>/<repo>.git (kept on re-run; "" = copy off).
#                                 Later or instead: sudo neurootdel-offsite-setup <repo>

set -euo pipefail

# =============================================================================
# CONSTANTS
# =============================================================================

readonly INSTALLER_VERSION="3.1.0"
# SOLO GPT build (scripts/build-solo-gpt.sh): the build rewrites this ONE line to "readonly SOLO_GPT_BUILD=1". Here it is
# a plain 0 that the environment cannot change; a SOLO artifact refuses everything but the gpt-only profile (solo_gpt_guard).
SOLO_GPT_BUILD=0   #@SOLO_GPT_BUILD@
readonly PLUGIN_REPO="https://github.com/izmukovvladimir-cyber/dashi-plugin-claude-code.git"
# Every install gets the SAME plugin code: one pinned commit of the fork (owner-only
# service commands, d846493). NEUROOTDEL_PLUGIN_COMMIT overrides it (40 hex chars).
readonly PLUGIN_COMMIT_DEFAULT="d846493201d02b92399404c9b2a89a6dbcd89ab5"
readonly JARVIS_UNIT="channel-jarvis"
# Optional second channel agent (technical specialist): installed only with its own bot token.
readonly CODER_UNIT="channel-coder"
readonly CODER_WEBHOOK_PORT="8090"
# Optional Auditor: Hermes Agent (NousResearch) with its own bot, model through the owner's ChatGPT login
# (provider openai-codex). Same engine version as the reference install (v0.22.2). The engine's own installer is
# taken from the same commit and checked by sha256 before it runs.
readonly AUDITOR_UNIT="hermes-auditor"
readonly AUDITOR_BRIDGE_UNIT="hermes-auditor-bridge"
readonly HERMES_COMMIT="d923a5eb487a17c0a68801bba9ef0f56c81040a8"
readonly HERMES_INSTALLER_URL="https://raw.githubusercontent.com/NousResearch/hermes-agent/${HERMES_COMMIT}/scripts/install.sh"
readonly HERMES_INSTALLER_SHA256="f4cdb0e20f1aca2c3871a76b962fd4db61510f549cf973759c753ac13349beb5"
readonly HERMES_API_PORT="8642"
readonly AUDITOR_PLUGINS=(factcheck secretguard readonly)
# #2068 G1 (Vladimir 12628): ONE GPT model for every Hermes role (lead, richard, jarvis-gpt, coder, auditor, the
# gpt-only profile). GPT_MODEL_OLD_DEFAULTS: defaults of earlier installers; a home still on one of them is moved to
# GPT_MODEL_DEFAULT on the next run (a model the owner picked stays). AUDITOR_MODEL_DEFAULT is the old name.
readonly GPT_MODEL_DEFAULT="gpt-6.3-astra"
readonly GPT_MODEL_OLD_DEFAULTS=(gpt-6.1-sol)
readonly AUDITOR_MODEL_DEFAULT="$GPT_MODEL_DEFAULT"
# TEAM install (#2068): the SECOND engine of every enabled role, installed disabled for lib/agent-mode-switch.sh.
# The names are its CLAUDE_UNIT / GPT_UNIT tables (main agent hermes-gpt, Coder hermes-coder, Richard hermes-richard,
# Auditor claude-auditor); see install_second_engines.
readonly MAIN_GPT_UNIT="hermes-gpt"
readonly CODER_GPT_UNIT="hermes-coder"
readonly RICHARD_GPT_UNIT="hermes-richard"
readonly AUDITOR_CLAUDE_UNIT="claude-auditor"
readonly AUDITOR_WEBHOOK_PORT="8091"
# Руководитель (lead, Vladimir 15.12: TEAM = 5 agents): default engine GPT. Primary hermes-lead (Hermes home
# ~/.hermes-lead, role templates/lead-SOUL.md, its own bot), second engine claude-lead (Claude channel on the owner's
# shared ~/.claude like Jarvis and Coder, webhook LEAD_WEBHOOK_PORT), both in the switch's tables. Asked at the
# intensive stage.
readonly LEAD_UNIT="hermes-lead"
readonly LEAD_CLAUDE_UNIT="claude-lead"
readonly LEAD_WEBHOOK_PORT="8092"
readonly ROLE_GPT_PLUGINS=(factcheck secretguard)
# Codex team r3 M3: a second engine without these is incomplete; the other plugins may degrade (named)
readonly ROLE_GPT_PLUGINS_REQUIRED=(secretguard)
# the files every Hermes plugin template must carry (an empty plugin dir is no plugin)
readonly HERMES_PLUGIN_FILES=(__init__.py plugin.yaml)
# Pre-plugin Jarvis (v3.0.x). Kept on disk for --rollback, never deleted.
readonly LEGACY_GATEWAY_UNIT="claude-gateway"
readonly LEGACY_GATEWAY_DIR_NAME="claude-gateway"
readonly RICHARD_REPO_SPEC="git+https://github.com/izmukovvladimir-cyber/claude-code-telegram@v1.6.0"
readonly RICHARD_HOME="/opt/richard"
# Explicit model ids (an alias like "opus" moves under the agents silently).
readonly AGENT_MODEL_DEFAULT="claude-opus-5-5"
readonly DOCTOR_MODEL_DEFAULT="claude-sonnet-5-5"
readonly NODE_MAJOR="22"

# Template bundle (inherited from v2.2.6 -- pinned SHAs for supply chain).
readonly TEMPLATE_REPO="https://github.com/izmukovvladimir-cyber/public-architecture-claude-code.git"
readonly TEMPLATE_SHA="93cc7ddf10c03472616a3a32ff7e6ac731ebe6f2"
readonly SUPERPOWERS_REPO="https://github.com/izmukovvladimir-cyber/superpowers.git"
readonly SUPERPOWERS_SHA="04bad33282e792ecfd1007a138331f1e6b288eed"

# 6 skills from template + 7 bundled with installer = 13 total (the workshop promises
# "ten base skills plus skill-finder and codex-check"; skill-creator = Anthropic's official one, Apache-2.0,
# makes the owner's own skill when skill-finder finds none).
readonly SKILLS_FROM_TEMPLATE=(groq-voice markdown-new perplexity-research datawrapper excalidraw youtube-transcript)
readonly SKILLS_FROM_INSTALLER=(onboarding self-compiler quick-reminders present skill-finder codex-check skill-creator)

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
readonly TEMPLATES_DIR_DEFAULT="${_SCRIPT_DIR}/templates"
readonly INSTALLER_ROOT_DEFAULT="${_SCRIPT_DIR}"
unset _SCRIPT_DIR
readonly CURL_OPTS=(-fsSL --max-time 60 --retry 2 --retry-delay 3)

# =============================================================================
# INSTALL NAMES: neurootdel for new servers, edgelab kept where it already lives
# =============================================================================

# import_legacy_env -- an old EDGELAB_<X> fills NEUROOTDEL_<X> when that is unset,
# so instructions and scripts written for the old installer keep working.
import_legacy_env() {
    local old new
    for old in $(compgen -v EDGELAB_ || true); do
        new="NEUROOTDEL_${old#EDGELAB_}"
        [[ "$old" == EDGELAB_FACT_GATE_* ]] && continue   # new keys: NEUROOTDEL_ only, "" must clear
        if [[ -z "${!new:-}" && -n "${!old:-}" ]]; then
            export "${new}=${!old}"
        fi
    done
}

# env_value <SUFFIX> -- NEUROOTDEL_<SUFFIX>, else EDGELAB_<SUFFIX>, else empty.
env_value() {
    local new="NEUROOTDEL_$1" old="EDGELAB_$1"
    printf '%s' "${!new:-${!old:-}}"
}

# detect_install_names [root] -- prints "new" or "legacy".
# legacy = this server already carries an edgelab install (user, ~/.claude,
# sudoers or /etc/dashi-plugin): live agents read those paths, so a re-run
# keeps them and never creates a second user next to them.
# Order: edgelab install files > neurootdel install files > bare edgelab user.
# A neurootdel install wins only over a leftover edgelab user without files.
# [root] is a filesystem prefix for tests; empty = this server.
detect_install_names() {
    local root="${1:-}"
    if [[ -d "${root}/home/edgelab/.claude" \
          || -f "${root}/etc/sudoers.d/edgelab-agents" \
          || -d "${root}/etc/dashi-plugin" ]]; then
        echo legacy     # a live edgelab install wins over any neurootdel leftover
    elif [[ -d "${root}/home/neurootdel/.claude" || -f "${root}/etc/sudoers.d/neurootdel-agents" ]]; then
        echo new
    elif grep -q '^edgelab:' "${root}/etc/passwd" 2>/dev/null; then
        echo legacy     # bare edgelab user: still never a second user next to it
    else
        echo new
    fi
}

# apply_install_names <new|legacy> -- sets every name that differs between the two.
apply_install_names() {
    case "$1" in
        new)
            AGENT_USER="neurootdel"
            INSTALL_TAG="neurootdel-install"
            CONFIG_ROOT="/etc/vladimir-plugin"
            SUDO_ALIAS="NEUROOTDEL"
            ;;
        legacy)
            AGENT_USER="edgelab"
            INSTALL_TAG="edgelab-install"
            CONFIG_ROOT="/etc/dashi-plugin"
            SUDO_ALIAS="EDGELAB"
            ;;
        *)
            return 1
            ;;
    esac
    INSTALL_NAMES="$1"
    AGENT_HOME="/home/${AGENT_USER}"
    JARVIS_ENV_DIR="${CONFIG_ROOT}/jarvis"
    CODER_ENV_DIR="${CONFIG_ROOT}/coder"
    CHANNEL_CONFIRM_BIN="/usr/local/lib/${AGENT_USER}/channel-confirm.sh"
    CHANNEL_START_BIN="/usr/local/lib/${AGENT_USER}/channel-start.sh"
    # Guard scripts (agents-reset, memory-backup, watchdog, hooks) + guard.conf.
    GUARD_LIB_DIR="/usr/local/lib/${AGENT_USER}"
    # Root-owned apt wrapper: the only apt path in sudoers (plain `apt-get *` = root).
    APT_WRAPPER_BIN="/usr/local/sbin/${AGENT_USER}-apt-install"
    SUDOERS_FILE="/etc/sudoers.d/${AGENT_USER}-agents"
    LEGACY_BACKUP_ROOT="/var/backups/${INSTALL_TAG}"
    INSTALL_STATE_ROOT="/var/lib/${INSTALL_TAG}"
    # End-of-stage check (lib/verify-stage.sh), one name for the student on every server.
    VERIFY_BIN="/usr/local/bin/neurootdel-verify"
    # Off-server memory copy setup (lib/offsite-setup.sh): deploy key, repo, access check.
    OFFSITE_SETUP_BIN="/usr/local/bin/neurootdel-offsite-setup"
}

# select_install_names [root] -- one place that decides all names, run at load time.
select_install_names() {
    apply_install_names "$(detect_install_names "${1:-}")"
}

import_legacy_env
select_install_names ""   # "" = this server

TEMPLATES_DIR="${NEUROOTDEL_TEMPLATES_DIR:-$TEMPLATES_DIR_DEFAULT}"
INSTALLER_ROOT="${NEUROOTDEL_INSTALLER_ROOT:-$INSTALLER_ROOT_DEFAULT}"
TEMPLATE_CLONE_DIR=""
INSTALLER_SKILLS_DIR=""

# «Агент за вечер» (--solo): the closed part of the agent is unlocked by a personal key
# bound to this server. Without --solo none of this runs.
readonly AZV_SALT="agent-za-vecher-v1"
AZV_ACTIVATE_URL="${NEUROOTDEL_AZV_URL:-https://hooks.vladimir-izhmukov.ru/agent/activate}"
AZV_MACHINE_ID_FILE="${NEUROOTDEL_AZV_MACHINE_ID_FILE:-/etc/machine-id}"
AZV_STAGE_DIR="${NEUROOTDEL_AZV_STAGE_DIR:-${INSTALL_STATE_ROOT}/azv}"
AZV_AGENT_DIR="${NEUROOTDEL_AZV_AGENT_DIR:-${AGENT_HOME}/.claude-lab/jarvis/.claude/azv}"
# Tariff receipt (#2068): signed by the activation server (Ed25519), checked with lib/azv-receipt.pub by
# lib/azv-receipt.py, kept here as receipt.json + tariff (root's). SOLO < TEAM < AGENCY.
AZV_LICENSE_DIR="${NEUROOTDEL_AZV_LICENSE_DIR:-${INSTALL_STATE_ROOT}/license}"
AZV_TARIFF_ARG=SOLO   # --tariff: the tariff features this run asks for; never from the environment
SOLO=0
# Install profile: default (the Claude stack, unchanged) or gpt-only (lib/gpt-only-profile.sh, no Claude).
PROFILE=default   # changed only by the --profile option, never by the environment
GPT_UNINSTALL=0

# =============================================================================
# TERMINAL OUTPUT
# =============================================================================

if [[ -t 1 ]]; then
    C_RED='\033[0;31m'; C_GREEN='\033[0;32m'; C_YELLOW='\033[1;33m'
    C_BLUE='\033[0;34m'; C_BOLD='\033[1m'; C_NC='\033[0m'
else
    C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''; C_NC=''
fi

log()  { printf '%b[%s]%b %s\n' "$C_BLUE" "$(date +%H:%M:%S)" "$C_NC" "$*"; }
ok()   { printf '%b✓%b %s\n' "$C_GREEN" "$C_NC" "$*"; }
warn() { printf '%b!%b %s\n' "$C_YELLOW" "$C_NC" "$*" >&2; }
err()  { printf '%b✗%b %s\n' "$C_RED" "$C_NC" "$*" >&2; }
die()  { err "$*"; exit 1; }

step() {
    local n="$1"; shift
    printf '\n%b== Step %s: %s ==%b\n' "$C_BOLD" "$n" "$*" "$C_NC"
}

banner() {
    printf '
%b' "$C_YELLOW"
    cat <<EOF
  ==============================================================
     НЕЙРООТДЕЛ AI Agent
     neurootdel-install v${INSTALLER_VERSION} -- 3-Claude edition
  ==============================================================
EOF
    printf '%b\n' "$C_NC"
}

# =============================================================================
# HELPERS
# =============================================================================

apt_get() {
    local tries=0
    local max_tries=20
    while fuser /var/lib/dpkg/lock-frontend &>/dev/null || fuser /var/lib/apt/lists/lock &>/dev/null; do
        ((tries++))
        if (( tries > max_tries )); then
            die "Another apt/dpkg process holds the lock for too long. Aborting."
        fi
        sleep 3
    done
    DEBIAN_FRONTEND=noninteractive apt-get "$@"
}

# Tmp tracking -- mirrors v2.2.6 cleanup trap.
TMPFILES=()
TMPDIRS=()
_cleanup() {
    local f d
    for f in "${TMPFILES[@]:-}"; do
        [[ -n "$f" && -f "$f" ]] && rm -f "$f" || true
    done
    for d in "${TMPDIRS[@]:-}"; do
        [[ -n "$d" && -d "$d" ]] && rm -rf "$d" || true
    done
    _update_abort
}
trap _cleanup EXIT

is_noninteractive() {
    [[ "$(env_value NONINTERACTIVE)" == "1" ]] || [[ ! -t 0 ]]
}

# prompt_or_env VAR ENV_NAME "prompt" [default] [--secret]
# shellcheck disable=SC2034  # out_ref is a nameref, writes propagate to caller
prompt_or_env() {
    local -n out_ref=$1
    local env_name=$2
    local prompt=$3
    local default=${4:-}
    local secret=${5:-}
    local env_val="${!env_name:-}"
    # Old name still accepted: NEUROOTDEL_X falls back to EDGELAB_X.
    if [[ -z "$env_val" && "$env_name" == NEUROOTDEL_* ]]; then
        env_val="$(env_value "${env_name#NEUROOTDEL_}")"
    fi

    if [[ -n "$env_val" ]]; then
        out_ref="$env_val"
        return 0
    fi

    if is_noninteractive; then
        # No tty (root-Claude runs the installer that way): behave like Enter.
        # An empty token keeps the value already written on this server.
        if [[ -z "$default" ]]; then
            warn "Non-interactive: ${env_name} not set -- left empty (an existing value on this server is kept)."
        fi
        out_ref="$default"
        return 0
    fi

    local answer=""
    if [[ -n "$default" ]]; then
        prompt="${prompt} [${default}]"
    fi
    prompt="${prompt}: "

    if [[ "$secret" == "--secret" ]]; then
        read -r -s -p "$prompt" answer </dev/tty
        echo ""
    else
        read -r -p "$prompt" answer </dev/tty
    fi

    if [[ -z "$answer" && -n "$default" ]]; then
        answer="$default"
    fi
    out_ref="$answer"
}

# Simple {{KEY}} -> VALUE substitution from template file into dst.
# Usage: render_template src dst KEY1 VAL1 [KEY2 VAL2 ...]
render_template() {
    local src=$1 dst=$2; shift 2
    [[ -f "$src" ]] || die "Template not found: $src"

    local tmp
    tmp=$(mktemp)
    cp "$src" "$tmp"

    while (($# >= 2)); do
        local key="$1" val="$2"; shift 2
        # Use python for safe literal replace (no regex surprises in values).
        python3 - "$tmp" "{{${key}}}" "$val" <<'PY'
import sys, pathlib
path, needle, repl = sys.argv[1], sys.argv[2], sys.argv[3]
p = pathlib.Path(path)
p.write_text(p.read_text().replace(needle, repl))
PY
    done

    mv "$tmp" "$dst"
}

as_agent() {
    sudo -u "$AGENT_USER" -H -- env -C "$AGENT_HOME" "$@"
}

# Install a file at dst owned by a specific user, 0600 by default.
install_as_user() {
    local src=$1 dst=$2 owner=$3 mode=${4:-0600}
    install -m "$mode" -o "$owner" -g "$owner" "$src" "$dst"
}

# write_as_user: copy SRC to DST owned by AGENT_USER. Works even when SRC is
# a root-owned 0600 mktemp file that the agent user cannot read.
write_as_user() {
    local src="$1" dst="$2" mode="${3:-0644}"
    local dst_dir
    dst_dir=$(dirname "$dst")
    if [[ ! -d "$dst_dir" ]]; then
        install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$dst_dir"
    fi
    install -o "$AGENT_USER" -g "$AGENT_USER" -m "$mode" "$src" "$dst"
}

# fix_owner: recursively chown to the agent user (-h affects symlinks).
fix_owner() {
    local path="$1"
    [[ -e "$path" ]] || return 0
    chown -RhP "${AGENT_USER}:${AGENT_USER}" "$path"
}

# ---------------------------------------------------------------------------
# «Агент за вечер» activation (--solo only)
# ---------------------------------------------------------------------------

# azv_machine_hash -- sha256(machine-id + product salt): what the key gets bound to.
azv_machine_hash() {
    [[ -r "$AZV_MACHINE_ID_FILE" ]] || return 1
    local mid
    mid=$(tr -d '[:space:]' < "$AZV_MACHINE_ID_FILE")
    [[ -n "$mid" ]] || return 1
    printf '%s%s' "$mid" "$AZV_SALT" | sha256sum | cut -d' ' -f1
}

# azv_archive_safe <tar.gz> -- only regular files and dirs, relative paths, no "..".
azv_archive_safe() {
    local listing names
    listing=$(tar -tvzf "$1" 2>/dev/null) || return 1
    names=$(tar -tzf "$1" 2>/dev/null) || return 1
    [[ -n "$names" ]] || return 1
    if grep -qv '^[-d]' <<<"$listing"; then
        return 1
    fi
    if grep -qE '(^/|(^|/)\.\.(/|$))' <<<"$names"; then
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Tariff receipt (#2068). The activation server records the tariff of each key (from the order) and returns
# a receipt {key_sha256, server_id, tariff, issued_at, version} signed with its Ed25519 key. Upgrade = a new
# activation with the key of an upgrade purchase; the receipt cannot be raised here.
# ---------------------------------------------------------------------------

_azv_receipt() { python3 "${INSTALLER_ROOT}/lib/azv-receipt.py" "$@"; }
_azv_receipt_pub() { printf '%s' "${INSTALLER_ROOT}/lib/azv-receipt.pub"; }

# azv_requested_need -- the tariff the END STATE of this run needs, known before anything is asked (H5): --tariff,
# and TEAM whenever Coder or Auditor will be on this server afterwards: --stage / NEUROOTDEL_STAGE intensive, an
# intensive stage recorded here (an update keeps it), a Coder/Auditor bot already here or its token given.
azv_requested_need() {
    local need="${AZV_TARIFF_ARG:-SOLO}" s="${STAGE_ARG:-$(env_value STAGE)}"
    if [[ "$need" == SOLO ]] && { [[ "$s" == intensive || "$(_stage_recorded)" == intensive ]] \
            || [[ -n "$(_bot_existing_token coder)" || -n "$(_bot_existing_token auditor)" || -n "$(_bot_existing_token lead)" ]] \
            || [[ -n "$(env_value CODER_BOT_TOKEN)" || -n "$(env_value AUDITOR_BOT_TOKEN)" || -n "$(env_value LEAD_BOT_TOKEN)" ]] \
            || _roles_need_team; }; then
        need=TEAM
    fi
    printf '%s\n' "$need"
}

# azv_final_need -- the same from what this run really installs (after collect_inputs): TEAM when the stage is
# intensive or Coder / Auditor get installed (their tokens, given or kept), whatever the arguments said.
azv_final_need() {
    local need="${AZV_TARIFF_ARG:-SOLO}"
    if [[ "$need" == SOLO ]] && { [[ "${STAGE:-}" == intensive ]] || coder_wanted || auditor_wanted || lead_wanted; }; then
        need=TEAM
    fi
    printf '%s\n' "$need"
}

# azv_server -- this run is or touches a «Агент за вечер» install: --solo / --update, the payload is here, or a
# receipt is. A plain course install (no key ever) is not tariffed.
azv_server() {
    [[ "${SOLO:-0}" == 1 || "${UPDATE_MODE:-0}" == 1 || -d "$AZV_AGENT_DIR" \
        || -e "${AZV_LICENSE_DIR}/receipt.json" || -e "${AZV_LICENSE_DIR}/tariff" ]]
}

# azv_tariff_gate -- every path that turns TEAM capabilities on goes through here before the first install step
# (main, after collect_inputs): on a «Агент за вечер» server the stored receipt must cover azv_final_need.
# It is also the engine guard of every such install path (Codex r2 H-R2-4): a plain run (no --solo / --update) on a
# server switched to the GPT engine would install and start Claude next to it; refused here, under the state lock
# (no mode switch can start in between), before install_jarvis and enable_services.
azv_tariff_gate() {
    local need
    azv_server || return 0
    azv_state_lock
    azv_mode_guard
    need=$(azv_final_need)
    AZV_LICENSE_CHECK "$need" \
        || die "Тариф этого сервера не покрывает то, что ставит этот запуск (нужен ${need}: Coder/Auditor или --tariff). Ничего не установлено."
}

# azv_engine_guard -- the first step of main on every Claude install path (Codex r2 H-R2-4): on a «Агент за вечер»
# server switched to the GPT engine nothing is installed at all (no packages, no Claude CLI, no agent files), under
# the state lock. azv_tariff_gate checks again later; azv_activate / _update_lock check on their own paths too.
azv_engine_guard() {
    azv_server || return 0
    azv_state_lock
    azv_mode_guard
}

# azv_state_lock -- one root-owned lock for every change of the licence or the engine: --solo activation,
# --update, --update-rollback and agent-mode-switch.sh take the same file (M2). Held until the process exits.
AZV_STATE_LOCK_FD=""
azv_state_lock() {
    [[ -z "$AZV_STATE_LOCK_FD" ]] || return 0
    local d
    d=$(dirname "$AZV_LICENSE_DIR")
    install -d -m 0755 "$d" || die "Не удалось создать ${d}. Ничего не менял."
    exec {AZV_STATE_LOCK_FD}>"${d}/state.lock" || die "Не удалось взять замок ${d}/state.lock. Ничего не менял."
    if ! flock -n "$AZV_STATE_LOCK_FD"; then
        AZV_STATE_LOCK_FD=""
        die "Сейчас идёт другое изменение (обновление, откат, активация или смена режима). Дождись конца и запусти снова. Ничего не менял."
    fi
}

# azv_mode_guard -- this installer (re)starts the Claude engine (channel-jarvis) and its --update stops/copies only
# the Claude side: on a server switched to the GPT engine (agent-mode-switch.sh, mode file "gpt") it would run two
# engines on one bot. Refuse before the agent is touched (activation, update, update-rollback, the tariff gate of
# every other install path); the owner switches back first (root request `mode claude`).
# A switch that did not finish (marker switch-unfinished next to the mode file: rollback rc 6 or a run killed half
# way) may have left both engines up whatever the mode file says: refused too until the owner ran
# `agent-mode-switch.sh resolved` (Codex r3 H-R3-1).
AZV_GPT_RERUN_SAID=0
azv_mode_guard() {
    local f="${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}" u
    u="$(dirname "$f")/switch-unfinished"
    if [[ -e "$u" || -L "$u" ]]; then
        die "Смена движка (Claude/GPT) не завершилась (${u}): могут работать оба движка сразу. Верни состояние по резервной копии, которую назвал переключатель, затем: sudo bash ${GUARD_LIB_DIR:-/usr/local/lib/${AGENT_USER}}/agent-mode-switch.sh resolved. Агента не трогал."
    fi
    if [[ -f "$f" && "$(head -n1 "$f" 2>/dev/null)" == gpt ]]; then
        if _gpt_first_rerun; then
            (( AZV_GPT_RERUN_SAID )) && return 0
            AZV_GPT_RERUN_SAID=1
            log "Режим GPT сохраняется (${f}): команда по ролям (${TEAM_ROLES_SEL}) без входа в Claude, вернуться на Claude нельзя. Установщик продолжает в режиме GPT, Claude-движки не запускает."
            return 0
        fi
        die "Агент сейчас на движке GPT (${f}). Сначала верни режим Claude (заявка \`mode claude\`), потом запускай установщик. Агента не трогал."
    fi
}

# _gpt_first_rerun -- #2068 D2: a plain installer run (not --solo / --update / rollback, default profile) with a role
# selection on a server with NO Claude login at all (the GPT-first case of H1, _team_gpt_start): there is no Claude to
# return to, so a mode gpt server may be re-run (finish the install after the ChatGPT logins, add roles later); the
# run keeps GPT mode (enable_services starts the GPT engines only). With a Claude login the owner switches back first.
# Review R1: the predicate IS _team_gpt_start (selection + dual_engine_wanted + no Claude login), the one
# enable_services takes the GPT path on, so the guard never admits a run that would then start Claude engines next to
# the GPT ones (a selection without a TEAM role on a SOLO tariff), and admits a --solo re-run of a GPT-first TEAM.
_gpt_first_rerun() {
    [[ "${UPDATE_MODE:-0}" != 1 ]] || return 1
    _team_gpt_start
}

# _azv_license_msg <rc> -- the owner's sentence for a refused receipt (azv-receipt.py verify exit codes).
_azv_license_msg() {
    case "$1" in
        4) printf 'квитанция выдана на другой ключ' ;;
        5) printf 'квитанция выдана на другой сервер' ;;
        6) printf 'тариф в квитанции ниже нужного (повышение тарифа: новая покупка и новая активация с новым ключом)' ;;
        7) printf 'файл тарифа на сервере правили руками, он не совпадает с подписанной квитанцией' ;;
        *) printf 'подпись квитанции не сходится или квитанция повреждена' ;;
    esac
}

# AZV_LICENSE_CHECK <feature|tariff> [--allow-missing | --missing-ok] [--legacy-ok] -- the real licence check
# (sibling of the SOLO GPT hook SOLO_LICENSE_CHECK): the receipt stored on this server must carry the server's
# signature, be issued for THIS server, match the plain tariff file, and cover the feature. rc 0 = licensed;
# anything else = refuse (message on stderr). An interrupted licence write is finished (or dropped) FIRST, and
# only then is it decided whether a receipt is there (Codex r2 H-R2-5).
#   --allow-missing  no stored receipt at all is fine (an r29 install before receipts; the activation of this run
#                    brings one); a present one is checked for integrity only (SOLO), never skipped;
#   --missing-ok     no stored receipt at all is fine; a present one must cover the feature in full (--update);
#   --legacy-ok      a receipt stored before key.sha256 existed (49407cb: receipt.json + tariff, no key.sha256)
#                    is checked without the key binding. Only for runs where an online activation with the key
#                    follows before anything is installed (--solo, --update): it stores key.sha256 (H-R2-1).
#                    Offline checks (the tariff gate, the mode switch) still refuse such a receipt.
AZV_LICENSE_CHECK() {
    local need=$1 mhash out rc=0 keysha missing=refuse legacy=0 a
    shift
    for a in "$@"; do
        case "$a" in
            --allow-missing) missing=integrity ;;
            --missing-ok) missing=need ;;
            --legacy-ok) legacy=1 ;;
            *) err "AZV_LICENSE_CHECK: unknown option ${a}"; return 2 ;;
        esac
    done
    # recover below may write the licence dir: never next to a running store / mode switch (re-entrant lock)
    azv_state_lock
    # a licence write cut half way is finished (or dropped) first: receipt + tariff + key always one generation
    if [[ -d "$AZV_LICENSE_DIR" ]] && ! out=$(_azv_receipt recover --dir "$AZV_LICENSE_DIR" 2>&1); then
        err "Квитанция тарифа не принята: запись лицензии прервана и не восстанавливается (${out##*azv-receipt: }). Ничего не менял. Напиши куратору."
        return 3
    fi
    if [[ ! -e "${AZV_LICENSE_DIR}/receipt.json" && ! -e "${AZV_LICENSE_DIR}/tariff" ]]; then
        [[ "$missing" != refuse ]] && return 0
        err "Нет квитанции тарифа (${AZV_LICENSE_DIR}/receipt.json): сначала активация ключом, sudo bash ${UPDATE_SCRIPT_PATH} --solo"
        return 3
    fi
    mhash=$(azv_machine_hash) || { err "Не удалось прочитать ${AZV_MACHINE_ID_FILE}: квитанцию не с чем сверить."; return 3; }
    # M4: the stored receipt must be the one of the key this installation was activated with (key.sha256 is
    # written in the same generation); an older receipt of another key on this server does not count.
    keysha=$(head -c 65 "${AZV_LICENSE_DIR}/key.sha256" 2>/dev/null | tr -d '[:space:]') || keysha=""
    if [[ ! "$keysha" =~ ^[0-9a-f]{64}$ ]]; then
        if [[ "$legacy" == 1 && ! -e "${AZV_LICENSE_DIR}/key.sha256" && ! -L "${AZV_LICENSE_DIR}/key.sha256" ]]; then
            keysha=""   # signature, server and tariff file still checked below; the activation binds the key
            log "Квитанция тарифа без привязки к ключу (старый формат): проверяю подпись и сервер, ключ привяжет активация этого запуска."
        else
            err "Квитанция тарифа не принята: она не привязана к ключу этой установки (нет ${AZV_LICENSE_DIR}/key.sha256). Активируй ключ заново: sudo bash ${UPDATE_SCRIPT_PATH} --solo"
            return 3
        fi
    fi
    [[ "$missing" == integrity ]] && need=SOLO   # integrity only: the new activation is checked against the need
    out=$(_azv_receipt verify --receipt "${AZV_LICENSE_DIR}/receipt.json" --pubkey "$(_azv_receipt_pub)" \
        --server-id "$mhash" --tariff-file "${AZV_LICENSE_DIR}/tariff" --key-sha "$keysha" --need "$need" 2>&1) || rc=$?
    if [[ "$rc" != 0 ]]; then
        err "Квитанция тарифа не принята: $(_azv_license_msg "$rc"). Ничего не менял. Напиши куратору."
        return "$rc"
    fi
    log "Квитанция тарифа: ${out}"
}

# azv_license_store <receipt file> <key sha256> -- the verified receipt, its tariff and the key hash into
# AZV_LICENSE_DIR (root's) as one generation (M1): azv-receipt.py store journals the write, so a cut leaves
# the old generation or one that the next check finishes, never a new receipt beside an old tariff.
azv_license_store() {
    local src=$1 keysha=$2 tariff
    tariff=$(_azv_receipt store --dir "$AZV_LICENSE_DIR" --receipt "$src" --key-sha "$keysha" 2>&1) \
        || die "Квитанция тарифа не записалась (${tariff##*azv-receipt: }). Напиши куратору."
    AZV_TARIFF="$tariff"
}

# azv_activate -- step 0b of --solo: no valid key for this server, no install.
azv_activate() {
    step 0b "Активация личного ключа «Агент за вечер»"
    local key="" mhash body code archive msg hdrs rvalue receipt keysha need out rc=0
    prompt_or_env key NEUROOTDEL_AZV_KEY "Личный ключ (AZV-XXXX-XXXX-XXXX-XXXX)" "" --secret
    key="${key//[[:space:]]/}"
    if [[ -z "$key" ]]; then
        die "Без личного ключа установка не продолжается. Ключ пришёл в чат после оплаты. Запусти так: sudo NEUROOTDEL_AZV_KEY=<ключ> bash /root/neurootdel-install.sh --solo"
    fi
    if [[ ! "$key" =~ ^[A-Za-z0-9-]{16,40}$ ]]; then
        die "Ключ выглядит неверно, ожидается вид AZV-XXXX-XXXX-XXXX-XXXX. Скопируй его из чата целиком."
    fi
    mhash=$(azv_machine_hash) \
        || die "Не удалось прочитать ${AZV_MACHINE_ID_FILE}, без него ключ к серверу не привязать. Напиши куратору."
    need=$(azv_requested_need)
    # One licence change at a time, and none during an update/rollback/mode switch (M2); checks after the lock.
    azv_state_lock
    azv_mode_guard
    # A receipt already here must still be the signed one (a locally edited receipt or tariff file stops the run).
    # A receipt of the format before key.sha256 is re-activated here (H-R2-1): this activation binds the key.
    AZV_LICENSE_CHECK SOLO --allow-missing --legacy-ok || die "Квитанция тарифа на сервере изменена. Ничего не установлено."
    archive=$(mktemp)
    hdrs=$(mktemp)
    receipt=$(mktemp)
    TMPFILES+=("$archive" "$hdrs" "$receipt")
    body=$(printf '{"key":"%s","machine_hash":"%s"}' "$key" "$mhash")
    # No --retry: a POST may already have bound the key, and 429 retries burn the limit.
    code=$(curl -sS --max-time 60 -o "$archive" -D "$hdrs" -w '%{http_code}' \
        -H 'Content-Type: application/json' --data-binary "$body" \
        "$AZV_ACTIVATE_URL" 2>/dev/null) || code="000"
    case "$code" in
        200) ;;
        000)
            die "Сервер активации не отвечает. Проверь интернет на сервере и запусти установщик снова."
            ;;
        *)
            msg=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("message", ""))' \
                "$archive" 2>/dev/null || true)
            die "Активация не прошла (код ${code}). ${msg:-Напиши куратору.}"
            ;;
    esac
    # The tariff receipt: signature of the activation server, this key, this server, the tariff this run needs.
    rvalue=$(tr -d '\r' < "$hdrs" | sed -n 's/^[Xx]-[Aa][Zz][Vv]-[Rr]eceipt:[[:space:]]*//p' | tail -n 1)
    [[ -n "$rvalue" ]] \
        || die "Сервер активации не прислал квитанцию тарифа. Ничего не установлено. Напиши куратору."
    printf '%s\n' "$rvalue" > "${receipt}.hdr"
    TMPFILES+=("${receipt}.hdr")
    _azv_receipt from-header "${receipt}.hdr" "$receipt" 2>/dev/null \
        || die "Квитанция тарифа повреждена. Ничего не установлено. Напиши куратору."
    keysha=$(_azv_receipt keysha "$key" 2>/dev/null) \
        || die "Ключ не сверить с квитанцией (вид AZV-XXXX-XXXX-XXXX-XXXX). Ничего не установлено. Напиши куратору."
    out=$(_azv_receipt verify --receipt "$receipt" --pubkey "$(_azv_receipt_pub)" --key-sha "$keysha" \
        --server-id "$mhash" --need "$need" 2>&1) || rc=$?
    [[ "$rc" == 0 ]] \
        || die "Квитанция тарифа не принята: $(_azv_license_msg "$rc"). Ничего не установлено. Напиши куратору."
    azv_archive_safe "$archive" \
        || die "Архив от сервера активации повреждён. Запусти установщик снова или напиши куратору."
    rm -rf "${AZV_STAGE_DIR:?}"
    install -d -m 0700 "$AZV_STAGE_DIR"
    tar -xzf "$archive" -C "$AZV_STAGE_DIR" --no-same-owner --no-same-permissions \
        || die "Не удалось распаковать материалы. Запусти установщик снова."
    # stored only once the materials are unpacked (M1): a failed unpack keeps the previous receipt
    azv_license_store "$receipt" "$keysha"
    ok "Квитанция тарифа принята: ${out}"
    ok "Ключ принят, личные материалы агента получены"
}

# azv_install_payload -- the unlocked part goes into the agent workspace (after install_jarvis).
azv_install_payload() {
    if ! role_selected jarvis; then
        log "Личные материалы агента не раскладываю: Jarvis не выбран (роли: ${TEAM_ROLES_SEL})."
        return 0
    fi
    step 9b "Раскладываю личные материалы агента"
    [[ -d "$AZV_STAGE_DIR" ]] || die "Нет материалов активации (${AZV_STAGE_DIR}). Запусти установщик с --solo снова."
    # Written as the agent user, never as root: the target is in the agent's own
    # workspace, and a symlink planted there must not turn this into a root write.
    as_agent mkdir -p -m 0755 "$AZV_AGENT_DIR" \
        || die "Не удалось создать ${AZV_AGENT_DIR}. Напиши куратору."
    tar -C "$AZV_STAGE_DIR" -cf - . | as_agent tar -xf - -C "$AZV_AGENT_DIR" --no-same-owner \
        || die "Не удалось разложить материалы в ${AZV_AGENT_DIR}. Напиши куратору."
    ok "Материалы лежат в ${AZV_AGENT_DIR}"
    azv_wire_payload
}

# azv_wire_payload -- makes the session actually use the payload: each
# azv/skills/<name>/ is symlinked into the workspace skills dir (the one the
# plugin's .claude/skills points at), and azv/soul/*.md are @-included from the
# workspace CLAUDE.md inside a marker block that is rewritten on every run.
azv_wire_payload() {
    local ws skills_dir claude_md rel src name link cur
    ws=$(dirname "$AZV_AGENT_DIR")
    skills_dir="${ws}/skills"
    claude_md="${ws}/CLAUDE.md"
    rel=$(basename "$AZV_AGENT_DIR")

    as_agent mkdir -p "$skills_dir" || die "Не удалось создать ${skills_dir}. Напиши куратору."
    for src in "${AZV_AGENT_DIR}"/skills/*/; do
        [[ -f "${src}SKILL.md" ]] || continue
        src=${src%/}
        name=$(basename "$src")
        [[ "$name" == _* ]] && continue
        link="${skills_dir}/${name}"
        if [[ -L "$link" ]]; then
            cur=$(readlink "$link")
            if [[ "$cur" != "${AZV_AGENT_DIR}/skills/"* ]]; then
                warn "Навык ${name}: ${link} уже ссылается на ${cur}, оставляю как есть."
                continue
            fi
        elif [[ -e "$link" ]]; then
            warn "Навык ${name}: в ${skills_dir} уже есть свой ${name}, оставляю как есть."
            continue
        fi
        as_agent ln -sfnT "$src" "$link" || die "Не удалось подключить навык ${name}. Напиши куратору."
    done

    local block f
    block="<!-- azv:begin (written by neurootdel-install --solo, rewritten on re-run) -->"$'\n'
    if [[ -f "${AZV_AGENT_DIR}/soul/CLAUDE.md" ]]; then
        block+="@${rel}/soul/CLAUDE.md"$'\n'
    fi
    for f in "${AZV_AGENT_DIR}"/soul/*.md; do
        [[ -f "$f" ]] || continue
        name=$(basename "$f")
        [[ "$name" == CLAUDE.md || "$name" == _* ]] && continue
        # Already pulled in by soul/CLAUDE.md itself -- do not load it twice.
        if [[ -f "${AZV_AGENT_DIR}/soul/CLAUDE.md" ]] \
                && grep -qE "^@(\./)?${name//./\\.}[[:space:]]*$" "${AZV_AGENT_DIR}/soul/CLAUDE.md"; then
            continue
        fi
        block+="@${rel}/soul/${name}"$'\n'
    done
    block+="<!-- azv:end -->"

    # Read and write as the agent user: CLAUDE.md lives in the agent's workspace.
    local current=""
    if as_agent test -f "$claude_md"; then
        current=$(as_agent cat "$claude_md") || die "Не удалось прочитать ${claude_md}. Напиши куратору."
    fi
    AZV_BLOCK="$block" python3 -c '
import os, re, sys
text, block = sys.stdin.read(), os.environ["AZV_BLOCK"]
text = re.sub(r"\n*<!-- azv:begin[^\n]*-->.*?<!-- azv:end -->\n?", "\n", text, flags=re.S).rstrip("\n")
sys.stdout.write((text + "\n\n" if text else "") + block + "\n")
' <<<"$current" | as_agent sh -c 'cat > "$1.azv-tmp" && mv -f "$1.azv-tmp" "$1"' _ "$claude_md" \
        || die "Не удалось записать ${claude_md}. Напиши куратору."
    ok "Личные навыки подключены в ${skills_dir}, душа агента подключена в ${claude_md}"
}

# ---------------------------------------------------------------------------
# Template / skill sourcing
# ---------------------------------------------------------------------------

fetch_template() {
    if [[ -n "$TEMPLATE_CLONE_DIR" && -d "$TEMPLATE_CLONE_DIR" ]]; then
        echo "$TEMPLATE_CLONE_DIR"
        return 0
    fi

    local dir
    dir=$(mktemp -d)
    TMPDIRS+=("$dir")

    log "Cloning pinned template @ ${TEMPLATE_SHA:0:8}..." >&2
    if ! git clone --quiet "$TEMPLATE_REPO" "$dir" >&2; then
        err "Failed to clone template repo from ${TEMPLATE_REPO}"
        return 1
    fi
    if ! git -C "$dir" checkout --quiet "$TEMPLATE_SHA" 2>/dev/null; then
        err "Failed to checkout SHA ${TEMPLATE_SHA}"
        return 1
    fi

    TEMPLATE_CLONE_DIR="$dir"
    echo "$dir"
}

locate_installer_skills() {
    if [[ -n "$INSTALLER_SKILLS_DIR" && -d "$INSTALLER_SKILLS_DIR" ]]; then
        echo "$INSTALLER_SKILLS_DIR"
        return 0
    fi

    if [[ -d "${INSTALLER_ROOT}/skills" ]]; then
        INSTALLER_SKILLS_DIR="${INSTALLER_ROOT}/skills"
        echo "$INSTALLER_SKILLS_DIR"
        return 0
    fi

    # curl | bash path: no local skills/ dir, clone installer repo.
    local dir
    dir=$(mktemp -d)
    TMPDIRS+=("$dir")
    log "Cloning installer bundled skills..." >&2
    if ! git clone --quiet --depth 1 "https://github.com/izmukovvladimir-cyber/neurootdel-install.git" "$dir" >&2; then
        err "Failed to clone installer repo for bundled skills."
        return 1
    fi
    if [[ ! -d "${dir}/skills" ]]; then
        err "Installer repo has no skills/ subtree."
        return 1
    fi
    INSTALLER_SKILLS_DIR="${dir}/skills"
    echo "$INSTALLER_SKILLS_DIR"
}

# install_skill_bundle SRC DST_PARENT NAME -- atomic same-fs rsync+mv.
install_skill_bundle() {
    local src="$1" dst_parent="$2" skill_name="$3"

    if [[ ! -d "$src" ]]; then
        err "install_skill_bundle: source '${src}' not found."
        return 1
    fi

    local dst="${dst_parent}/${skill_name}"
    mkdir -p "$dst_parent"

    local stage="${dst_parent}/.${skill_name}.staging.$$"
    rm -rf "$stage" 2>/dev/null || true
    mkdir -p "$stage"
    TMPDIRS+=("$stage")

    if ! rsync -a --delete "${src}/" "${stage}/${skill_name}/"; then
        rm -rf "$stage"
        err "install_skill_bundle: rsync failed for '${skill_name}'."
        return 1
    fi

    if [[ -d "$dst" ]]; then
        rm -rf "${dst}.prev" 2>/dev/null || true
        mv "$dst" "${dst}.prev"
    fi

    if ! mv "${stage}/${skill_name}" "$dst"; then
        err "install_skill_bundle: mv of staged '${skill_name}' failed."
        if [[ -d "${dst}.prev" ]]; then
            mv "${dst}.prev" "$dst" || true
            warn "Restored previous version of '${skill_name}'."
        fi
        rm -rf "$stage"
        return 1
    fi

    rm -rf "${dst}.prev" 2>/dev/null || true
    rm -rf "$stage" 2>/dev/null || true

    # Always fix ownership on the installed skill -- this guards against
    # partial-failure paths where the outer fix_owner is skipped.
    fix_owner "$dst"
    return 0
}

validate_tg_token() {
    local token=$1
    # Format: <digits>:<alphanum-dash-underscore>, at least 8:30 chars.
    [[ "$token" =~ ^[0-9]{6,}:[A-Za-z0-9_-]{30,}$ ]]
}

tg_get_me() {
    local token=$1
    # The URL holds the token: pass it in a curl config on stdin, never in argv (ps, /proc).
    curl "${CURL_OPTS[@]}" -K - 2>/dev/null <<<"url = \"https://api.telegram.org/bot${token}/getMe\"" || true
}

# =============================================================================
# PREFLIGHT
# =============================================================================

preflight() {
    step 0 "Preflight checks"

    if [[ $EUID -ne 0 ]]; then
        die "Run as root: sudo $0"
    fi

    if [[ ! -r /etc/os-release ]]; then
        die "Cannot read /etc/os-release -- unsupported OS."
    fi
    # shellcheck disable=SC1091
    . /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        die "Unsupported OS: ID=${ID:-unknown}. Ubuntu 22.04 or 24.04 required."
    fi

    case "${VERSION_ID:-}" in
        22.04|24.04)
            ok "Ubuntu ${VERSION_ID} detected."
            ;;
        *)
            if [[ "${NEUROOTDEL_ALLOW_UNTESTED_UBUNTU:-0}" == "1" ]]; then
                warn "Ubuntu ${VERSION_ID:-?} is untested. Continuing (NEUROOTDEL_ALLOW_UNTESTED_UBUNTU=1)."
            else
                die "Ubuntu ${VERSION_ID:-?} is untested. Require 22.04 or 24.04, or set NEUROOTDEL_ALLOW_UNTESTED_UBUNTU=1."
            fi
            ;;
    esac

    if ! command -v curl &>/dev/null; then
        log "Bootstrapping curl..."
        apt_get update -qq
        apt_get install -y -qq curl
    fi

    if ! curl "${CURL_OPTS[@]}" -o /dev/null https://api.github.com/ 2>/dev/null; then
        warn "Network check to api.github.com failed. Installer may fail later."
    fi

    # When run via `curl | bash`, the script lives in /tmp and has no sibling
    # templates/ or skills/ dirs. Clone the installer repo into a tmp dir and
    # re-point TEMPLATES_DIR / INSTALLER_ROOT to that clone.
    if [[ ! -d "$TEMPLATES_DIR" ]]; then
        [[ "$SOLO_GPT_BUILD" != 1 ]] || die "Templates not found at ${TEMPLATES_DIR}: the SOLO GPT artifact is complete as shipped and never fetches the full installer repo."
        if ! command -v git &>/dev/null; then
            apt_get update -qq
            apt_get install -y -qq git
        fi
        local clone_dir
        clone_dir=$(mktemp -d)
        TMPDIRS+=("$clone_dir")
        log "Templates not found at ${TEMPLATES_DIR}; cloning installer repo..."
        if ! git clone --quiet --depth 1 --branch "${NEUROOTDEL_INSTALL_REF:-main}" \
                https://github.com/izmukovvladimir-cyber/neurootdel-install.git "$clone_dir"; then
            warn "Clone of branch ${NEUROOTDEL_INSTALL_REF:-main} failed; falling back to default branch."
            rm -rf "$clone_dir"
            clone_dir=$(mktemp -d)
            TMPDIRS+=("$clone_dir")
            git clone --quiet --depth 1 \
                https://github.com/izmukovvladimir-cyber/neurootdel-install.git "$clone_dir" \
                || die "Failed to clone installer repo for templates/skills."
        fi
        TEMPLATES_DIR="${clone_dir}/templates"
        INSTALLER_ROOT="$clone_dir"
        [[ -d "$TEMPLATES_DIR" ]] || die "Cloned repo has no templates/ dir."
    fi

    ok "Preflight passed."
}

# =============================================================================
# STEP 1: APT DEPENDENCIES
# =============================================================================

# _apt_touches_installed PKG... -- dry run; prints the already installed
# packages the install would upgrade or remove. Returns 1 when apt cannot
# resolve the install at all.
_apt_touches_installed() {
    local sim
    if ! sim=$(apt_get install -s -y --no-upgrade "$@" 2>/dev/null); then
        return 1
    fi
    # Removals are tagged so the upgrade allowlist below can never excuse them.
    awk '/^Inst [^ ]+ \[/ {print $2} /^Remv / {print "remove:" $2}' <<<"$sim" | sort -u | tr '\n' ' '
}

# Installed packages that may be upgraded along the way: pure python
# libraries, no services behind them (python3-venv pulls them on 24.04).
readonly APT_UPGRADE_OK=(python3-setuptools python3-pkg-resources python3-setuptools-whl python3-pip-whl python3-wheel)

# _apt_blocking "<touched list>" -- the part of the list NOT in APT_UPGRADE_OK.
_apt_blocking() {
    local pkg ok out=()
    for pkg in $1; do
        for ok in "${APT_UPGRADE_OK[@]}"; do
            if [[ "${pkg%%:*}" == "$ok" ]]; then
                continue 2
            fi
        done
        out+=("$pkg")
    done
    printf '%s' "${out[*]:-}"
}

# _apt_install_checked PKG... -- dry run, then install when it touches only
# allowlisted packages. Returns 1 (nothing installed) otherwise; the reason
# is in $APT_LAST_BLOCK.
APT_LAST_BLOCK=""
_apt_install_checked() {
    local touched blocking
    if ! touched=$(_apt_touches_installed "$@"); then
        APT_LAST_BLOCK="apt cannot resolve it"
        return 1
    fi
    blocking=$(_apt_blocking "$touched")
    if [[ -n "$blocking" ]]; then
        APT_LAST_BLOCK="$blocking"
        return 1
    fi
    log "apt: installing missing $*"
    # Called in `if` context, where set -e is off: fail loudly by hand.
    apt_get install -y -qq --no-upgrade "$@" || die "apt-get install $* failed."
    if [[ -n "${touched// /}" ]]; then
        log "apt: попутно обновлены: ${touched% }"
    fi
}

# apt_install_missing PKG... -- installs only packages that are not installed
# yet; installed ones are never upgraded (on a lived-in server an upgrade of
# systemd / udev / resolved / sudo restarts them under other people's services).
# --no-upgrade covers only the named packages, so a dry run guards their
# dependencies: a package that would upgrade/remove anything installed is
# skipped with a warning and the command to run by hand.
APT_SKIPPED=()
apt_install_missing() {
    local pkg missing=()
    for pkg in "$@"; do
        if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
            continue
        fi
        missing+=("$pkg")
    done
    if ((${#missing[@]} == 0)); then
        return 0
    fi

    if _apt_install_checked "${missing[@]}"; then
        return 0
    fi
    # Together they touch something installed: one by one, each dry-run
    # right before its own install (a set is only as safe as its own run).
    for pkg in "${missing[@]}"; do
        if ! _apt_install_checked "$pkg"; then
            # a required Python package goes on to install_required_py_pkgs (#2068 D1): no command for the owner
            if [[ " ${APT_REQUIRED_PY[*]} " == *" ${pkg} "* ]]; then
                log "apt: ${pkg} touches installed packages (${APT_LAST_BLOCK}); required -- installed below."
                continue
            fi
            APT_SKIPPED+=("$pkg")
            warn "apt: ${pkg} NOT installed -- it would upgrade/remove installed packages: ${APT_LAST_BLOCK}. If that is fine: sudo apt-get install ${pkg}"
        fi
    done
}

# Packages later steps cannot do without (checked by dpkg status, whoever
# installed them): downloads, clones, JSON, skills rsync, as_agent, the
# tmux unit, bun's unzip, crontab, Richard's venv + the embedded helpers.
APT_REQUIRED=(ca-certificates curl git jq rsync sudo tmux unzip cron)
APT_REQUIRED_PY=(python3 python3-venv)

# install_required_py_pkgs -- #2068 D1: the Python packages the run cannot do without (APT_REQUIRED_PY) are
# installed by Step 1 itself even when their dry run upgrades installed packages: on a clean Ubuntu 24.04
# python3-venv pulls a newer python3.12 / libpython3.12-stdlib from -updates, so the safe path above skips it
# and the run used to stop with a command for the owner that does exactly this. The upgrades are logged.
# A dry run that would REMOVE anything (or does not resolve) is never forced: require_step_packages stops then.
install_required_py_pkgs() {
    local pkg touched
    for pkg in "${APT_REQUIRED_PY[@]}"; do
        if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
            continue
        fi
        if ! touched=$(_apt_touches_installed "$pkg"); then
            warn "apt: ${pkg} (required) does not resolve; Step 1 stops below."
            continue
        fi
        if [[ " ${touched} " == *" remove:"* ]]; then
            warn "apt: ${pkg} (required) NOT installed -- it would remove installed packages: ${touched% }"
            continue
        fi
        log "apt: installing required ${pkg}"
        # review R2: --no-remove makes apt itself refuse a removal the dry run above did not show (a changed mirror)
        apt_get install -y -qq --no-upgrade --no-remove "$pkg" || die "apt-get install ${pkg} failed."
        if [[ -n "${touched// /}" ]]; then
            log "apt: ${pkg} (required): попутно обновлены: ${touched% }"
        fi
    done
}

# require_step_packages -- stop BEFORE any agent is installed when a required
# package is missing, so a failed run leaves no half-installed server and a
# re-run after the printed apt-get goes straight through.
require_step_packages() {
    local pkg missing=()
    for pkg in "${APT_REQUIRED[@]}" "${APT_REQUIRED_PY[@]}"; do
        if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
            missing+=("$pkg")
        fi
    done
    if ((${#missing[@]} == 0)); then
        return 0
    fi
    err "Stopped before installing the agents: required package(s) missing: ${missing[*]}"
    err "Nothing of Jarvis/Richard is installed yet. Install them (this may upgrade other packages), then run install.sh again:"
    err "    sudo apt-get install ${missing[*]}"
    exit 1
}

install_apt_deps() {
    step 1 "Installing apt dependencies"

    apt_get update -qq
    apt_install_missing \
        ca-certificates gnupg lsb-release software-properties-common \
        sudo \
        curl wget git jq rsync openssh-client \
        build-essential \
        systemd \
        logrotate \
        cron \
        unzip tmux

    # Python 3.12: native on Ubuntu 24.04. On 22.04 we need deadsnakes PPA
    # because the default python3 is 3.10 and Day 1 promises "Python 3.12+".
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${VERSION_ID:-}" in
        22.04)
            if ! command -v python3.12 >/dev/null 2>&1; then
                log "Adding deadsnakes PPA for Python 3.12 (Ubuntu 22.04)."
                add-apt-repository -y ppa:deadsnakes/ppa >/dev/null
                apt_get update -qq
            fi
            APT_REQUIRED_PY=(python3.12 python3.12-venv)
            apt_install_missing python3.12 python3.12-venv python3.12-dev python3-pip
            # Point /usr/bin/python3 -> python3.12 so `python3 --version` shows 3.12.
            update-alternatives --install /usr/bin/python3 python3 /usr/bin/python3.12 100 >/dev/null 2>&1 || true
            update-alternatives --set python3 /usr/bin/python3.12 >/dev/null 2>&1 || true
            ;;
        24.04|*)
            apt_install_missing python3 python3-venv python3-pip python3-dev
            ;;
    esac
    install_required_py_pkgs

    local py_ver
    py_ver=$(python3 --version 2>&1 | awk '{print $2}')
    ok "Base packages installed (python3=${py_ver})."
}

# =============================================================================
# STEP 2: NODE.JS 22
# =============================================================================

install_node() {
    step 2 "Installing Node.js ${NODE_MAJOR}"

    if command -v node &>/dev/null; then
        local current_major
        current_major=$(node -v 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')
        # v22 or newer is fine and is not ours to touch (may be another
        # tool's node, e.g. a /usr/local/bin symlink).
        if [[ "$current_major" =~ ^[0-9]+$ ]] && ((current_major >= NODE_MAJOR)); then
            ok "Node.js $(node -v) already installed (>= v${NODE_MAJOR}) -- left as is."
            return 0
        fi
        warn "Node.js $(node -v) present but older than v${NODE_MAJOR}; installing v${NODE_MAJOR}."
    fi

    curl "${CURL_OPTS[@]}" "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash -
    apt_get install -y -qq nodejs
    ok "Node.js $(node -v) installed."
}

# check_node_for_agent -- warn only. No installer step needs node (Claude
# CLI is a native binary, the plugin runs on Bun); a node the agent cannot run
# (symlink into a 0700 /root) is reported, never replaced.
check_node_for_agent() {
    if as_agent node -v >/dev/null 2>&1; then
        return 0
    fi
    local where
    where=$(command -v node 2>/dev/null || echo "not on PATH")
    warn "node does not run as ${AGENT_USER} (${where} -> $(readlink -f "$where" 2>/dev/null || echo '?')). Left as is: the install does not need it; agents that call node will fail until it is fixed."
}

# =============================================================================
# STEP 4: CLAUDE CODE CLI
# =============================================================================

install_claude_cli() {
    step 4 "Installing Claude Code CLI (per-user for ${AGENT_USER})"

    local claude_bin="${AGENT_HOME}/.local/bin/claude"

    if [[ -x "$claude_bin" ]]; then
        ok "Claude CLI already installed at ${claude_bin}."
        # Best-effort update; never block install on update failure.
        as_agent "$claude_bin" update >/dev/null 2>&1 || warn "claude update non-zero; continuing."
        _ensure_path_export
        return 0
    fi

    local installer_tmp
    installer_tmp=$(mktemp)
    TMPFILES+=("$installer_tmp")

    curl "${CURL_OPTS[@]}" https://claude.ai/install.sh -o "$installer_tmp" \
        || die "Failed to download Claude Code installer."
    chmod 644 "$installer_tmp"

    # Run Anthropic's installer as the agent user so binary lands at ~/.local/bin/claude.
    as_agent bash "$installer_tmp"

    if [[ ! -x "$claude_bin" ]]; then
        die "Claude CLI install failed -- ${claude_bin} not found."
    fi

    local ver
    ver=$(as_agent "$claude_bin" --version 2>/dev/null || echo "unknown")
    ok "Claude CLI v${ver} installed at ${claude_bin}."

    _ensure_path_export
}

# Expose ~/.local/bin on the agent user's PATH for non-interactive SSH + systemd.
# .bashrc aborts on non-interactive shells, so prepend before the PS1 guard.
# .profile runs in full for login shells -- append is fine.
_ensure_path_export() {
    local marker="# Added by ${INSTALL_TAG}: expose ~/.local/bin"
    local export_line='export PATH="$HOME/.local/bin:$PATH"'

    local rc_entry rc placement
    for rc_entry in "${AGENT_HOME}/.bashrc:prepend" "${AGENT_HOME}/.profile:append"; do
        rc="${rc_entry%:*}"
        placement="${rc_entry##*:}"

        if [[ ! -f "$rc" ]]; then
            as_agent touch "$rc"
        fi

        if grep -Fq "$marker" "$rc" 2>/dev/null; then
            continue
        fi

        local tmp
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        if [[ "$placement" == "prepend" ]]; then
            { echo "$marker"; echo "$export_line"; echo ''; cat "$rc"; } >"$tmp"
        else
            { cat "$rc"; echo ''; echo "$marker"; echo "$export_line"; } >"$tmp"
        fi
        install -o "$AGENT_USER" -g "$AGENT_USER" -m 0644 "$tmp" "$rc"
    done
}

# =============================================================================
# STEP 4b: BUN (runtime of the Telegram channel plugin)
# =============================================================================

install_bun() {
    step 4b "Installing Bun (per-user for ${AGENT_USER})"

    local bun_bin="${AGENT_HOME}/.bun/bin/bun"
    if [[ -x "$bun_bin" ]]; then
        ok "Bun $(as_agent "$bun_bin" --version 2>/dev/null || echo '?') already installed."
        return 0
    fi

    # bun.sh/install unpacks a zip; fresh Ubuntu ships without unzip.
    if ! command -v unzip &>/dev/null; then
        apt_get install -y -qq unzip
    fi

    local installer_tmp
    installer_tmp=$(mktemp)
    TMPFILES+=("$installer_tmp")
    curl "${CURL_OPTS[@]}" https://bun.sh/install -o "$installer_tmp" \
        || die "Failed to download Bun installer."
    chmod 644 "$installer_tmp"

    # As the agent user, so the binary lands at ~/.bun/bin/bun (the unit PATH has it).
    as_agent bash "$installer_tmp" >/dev/null

    if [[ ! -x "$bun_bin" ]]; then
        die "Bun install failed -- ${bun_bin} not found."
    fi
    ok "Bun $(as_agent "$bun_bin" --version 2>/dev/null || echo '?') installed at ${bun_bin}."
}

# =============================================================================
# STEP 3: AGENT USER
# =============================================================================

ensure_agent_user() {
    step 3 "Ensuring '${AGENT_USER}' system user"
    if [[ "$INSTALL_NAMES" == "legacy" ]]; then
        log "Existing ${AGENT_USER} install found: keeping user ${AGENT_USER} and its paths (${JARVIS_ENV_DIR})."
    fi

    if id -u "$AGENT_USER" &>/dev/null; then
        ok "User '${AGENT_USER}' already exists."
    else
        useradd --create-home --shell /bin/bash "$AGENT_USER"
        ok "User '${AGENT_USER}' created."
    fi

    # Make sure home is usable.
    if [[ ! -d "$AGENT_HOME" ]]; then
        die "Home dir ${AGENT_HOME} missing after useradd."
    fi
    chown "${AGENT_USER}:${AGENT_USER}" "$AGENT_HOME"
    chmod 0755 "$AGENT_HOME"
}

# =============================================================================
# STEP 5: OPERATOR INPUTS
# =============================================================================

# Globals set by collect_inputs
JARVIS_BOT_TOKEN=""
JARVIS_BOT_USERNAME=""
RICHARD_BOT_TOKEN=""
RICHARD_BOT_USERNAME=""
# 1 = Richard's step skipped. Only --update of a server installed without him (decision #1902) sets it; a new --solo
# install requires the doctor (#2068, 12741).
RICHARD_SKIPPED=0
# --solo with no tty and no Jarvis token anywhere (#1920 a): Jarvis is installed, channel-jarvis stays off.
JARVIS_SKIPPED=0
# Coder bot (third bot), required at the intensive stage. Empty = kept from this server or not this stage.
CODER_BOT_TOKEN=""
CODER_BOT_USERNAME=""
CODER_INSTALLED=0
AUDITOR_BOT_TOKEN=""
AUDITOR_BOT_USERNAME=""
AUDITOR_INSTALLED=0
# Руководитель (lead) bot (fifth bot), required at the intensive stage like Coder and Auditor.
LEAD_BOT_TOKEN=""
LEAD_BOT_USERNAME=""
LEAD_INSTALLED=0
LEAD_ENGINE_OK=0      # install_lead: config and the required plugin (secretguard) are on; enable_services needs it
# Codex team r6 H-R6-6: an earlier run installed the lead (its units, stamps or home are here) but no token for it is
# there now: the role is still part of the TEAM and ends incomplete (never skipped like a server that had no lead)
LEAD_PRESENT=0
# Codex team r6 H-R6-1: main() sets the TEAM-preparation state before the first engine of the team changes
# (team_prep_begin) and only team_prep_finish removes it, once the second engines (TEAM_PREP_READY, set by
# install_second_engines), the lead's primary engine and the shared Claude hooks are all in place and (Codex team r7
# H-R7-1) enable_services has run with every role of the install enabled in systemd
TEAM_PREP_HOLD=0
TEAM_PREP_READY=0
TG_USER_ID=""
# Optional second trusted id (installer supervisor), NEUROOTDEL_SUPERVISOR_TG_ID; empty = none.
SUPERVISOR_TG_ID=""
OPERATOR_NAME=""
OPERATOR_LANGUAGE=""
OPERATOR_TIMEZONE=""
# Install stage: workshop = Jarvis + Richard, intensive = + Coder + Auditor. Set by resolve_stage.
STAGE=""
STAGE_ARG=""
# --azv-owner-rules: only the --solo rules swap + Superpowers off in an installed «Агент за вечер».
AZV_OWNER_RULES_ONLY=0
# Where the bot and stage questions read answers from (tests point it at a file). Opened once
# (TTY_FD), so a question asked again reads the NEXT answer.
TTY_IN="/dev/tty"
TTY_FD=""

# _tty_read <var> <prompt> [-s] -- one answer line from TTY_IN; rc 1 when there is none.
_tty_read() {
    local -n _tty_out=$1
    local prompt=$2 flags=(-r)
    [[ "${3:-}" == "-s" ]] && flags+=(-s)
    if [[ -z "$TTY_FD" ]]; then
        exec {TTY_FD}<"$TTY_IN" || return 1
    fi
    _tty_out=""
    read "${flags[@]}" -u "$TTY_FD" -p "$prompt" _tty_out || return 1
    [[ "${3:-}" == "-s" ]] && echo ""
    return 0
}

# _legacy_gateway_token -- the Jarvis bot token of the old claude-gateway on this server, empty if none.
_legacy_gateway_token() {
    local legacy_dir="${AGENT_HOME}/${LEGACY_GATEWAY_DIR_NAME}" t=""
    [[ -f "${legacy_dir}/config.json" ]] || return 0
    t=$(jq -r '.agents.jarvis.bot_token // ""' "${legacy_dir}/config.json" 2>/dev/null || true)
    if [[ -z "$t" && -s "${legacy_dir}/secrets/bot-token" ]]; then
        t=$(tr -d '[:space:]' < "${legacy_dir}/secrets/bot-token")
    fi
    printf '%s' "$t"
}

# _bot_label <agent> -- the name the student sees.
_bot_label() {
    case "$1" in
        jarvis) echo Jarvis ;; richard) echo Richard ;; coder) echo Coder ;; auditor) echo Auditor ;; lead) echo Lead ;;
    esac
}

# _bot_existing_token <agent> -- the token already written on this server for that agent, empty if none.
_bot_existing_token() {
    local t=""
    case "$1" in
        jarvis)
            t=$(_env_token "${JARVIS_ENV_DIR}/channel.env")
            [[ -n "$t" ]] || t=$(_legacy_gateway_token)
            ;;
        richard) t=$(_env_token "${RICHARD_HOME}/.env") ;;
        coder)   t=$(_env_token "${CODER_ENV_DIR}/channel.env") ;;
        auditor) t=$(_auditor_env_token) ;;
        lead)    t=$(_lead_env_token) ;;
    esac
    printf '%s' "$t"
}

# _bot_clash <agent> <token> -- true when the token is the bot of ANOTHER agent. Same bot = same id
# before ':' (a re-issued token keeps it). Compared with this run's answers AND the tokens already
# written on this server: an empty answer on a re-run is not "no bot". Two pollers on one bot fight (409).
_bot_clash() {
    local self=$1 id="${2%%:*}" a var t
    [[ -n "$id" ]] || return 1
    for a in jarvis richard coder auditor lead; do
        [[ "$a" == "$self" ]] && continue
        var="${a^^}_BOT_TOKEN"
        for t in "${!var:-}" "$(_bot_existing_token "$a")"; do
            [[ -n "$t" && "${t%%:*}" == "$id" ]] && return 0
        done
    done
    return 1
}

# collect_bot_token <agent> -- the agent's own bot token, required. Sets <AGENT>_BOT_TOKEN and
# <AGENT>_BOT_USERNAME. A token passes when its format is right, it is not another agent's bot and
# Telegram getMe answers ok. An empty answer keeps the token already written on this server (re-run),
# after the same three checks: a revoked or shared bot is not kept silently.
# With a tty the question repeats until a token passes; a token from env, or a run without a tty,
# stops the installer instead (nobody is there to answer again). The token is never printed.
# collect_bot_token <agent> optional -- no token at all (no env, none on this server, empty answer
# or no tty) returns 1 with a warning instead of a stop; a token that is given is checked as above.
collect_bot_token() {
    local agent=$1 optional=${2:-} label up tok resp why from_env=0 have_old=0 kept prompt
    label=$(_bot_label "$agent")
    up="${agent^^}"
    local -n tok_out="${up}_BOT_TOKEN"
    local -n user_out="${up}_BOT_USERNAME"
    user_out="$(env_value "${up}_BOT_USER")"
    tok="$(env_value "${up}_BOT_TOKEN")"
    [[ -n "$tok" ]] && from_env=1
    [[ -n "$(_bot_existing_token "$agent")" ]] && have_old=1
    prompt="Токен бота ${label} из @BotFather (свой бот у каждого агента, формат 1234567890:ABC...)"
    [[ "$have_old" == "1" ]] && prompt="${prompt}, Enter = оставить уже записанный"

    while :; do
        if [[ "$from_env" == "0" ]]; then
            tok=""
            if ! is_noninteractive; then
                _tty_read tok "${prompt}: " -s || die "No answer for the ${label} bot token (input closed)."
            fi
        fi
        tok="${tok//[[:space:]]/}"
        kept=0
        if [[ -z "$tok" && "$have_old" == "1" ]]; then
            tok=$(_bot_existing_token "$agent")
            kept=1
        fi
        if [[ -z "$tok" && "$optional" == optional ]]; then
            if [[ "$agent" == jarvis ]]; then
                warn "${label}: no bot token -- installed without its bot, ${JARVIS_UNIT} stays off until the token is in ${JARVIS_ENV_DIR}/channel.env (final notes)."
            else
                warn "${label}: no bot token -- ${label} is skipped. Add later: sudo NEUROOTDEL_${up}_BOT_TOKEN=<token> bash install.sh --solo"
            fi
            return 1
        elif [[ -z "$tok" ]]; then
            why="${label} needs its own bot: create it in @BotFather (docs/lesson-create-bots.md) and give its token (NEUROOTDEL_${up}_BOT_TOKEN without a tty)."
        elif ! validate_tg_token "$tok"; then
            why="${label} token format invalid (expected '<digits>:<30+ chars>')."
        elif _bot_clash "$agent" "$tok"; then
            why="${label} token must be a SEPARATE bot (not another agent's bot) -- create one in @BotFather."
        else
            resp=$(tg_get_me "$tok")
            if [[ "$(jq -r '.ok // false' <<<"$resp" 2>/dev/null)" == "true" ]]; then
                if [[ "$kept" == "1" ]]; then
                    tok_out=""
                    log "${label}: bot token kept from this server (checked)."
                    return 0
                fi
                tok_out="$tok"
                [[ -n "$user_out" ]] || user_out=$(jq -r '.result.username // ""' <<<"$resp" 2>/dev/null)
                ok "${label} bot verified: @${user_out:-?}"
                return 0
            fi
            why="${label} token rejected by Telegram (getMe failed): copy it again from @BotFather, or check the network."
        fi
        [[ "$kept" == "1" ]] && why="${label} bot already on this server does not pass: ${why}"
        if [[ "$from_env" == "1" ]] || is_noninteractive; then
            die "$why"
        fi
        warn "$why Try again."
    done
}

# solo_doctor_guard -- a new --solo (Claude) install (not --update) needs the doctor's bot like every build (#2068, Vladimir 12741). Without a tty the
# token must be in the env or already on this server; refused before anything is installed or written.
solo_doctor_guard() {
    [[ "$SOLO" == "1" && "$UPDATE_MODE" != "1" ]] || return 0
    is_noninteractive || return 0
    [[ -n "$(env_value RICHARD_BOT_TOKEN)" || -n "$(_bot_existing_token richard)" ]] && return 0
    die "Доктор обязателен: --solo ставится вместе с доктором сервера (Richard), нужен токен его собственного Telegram-бота в NEUROOTDEL_RICHARD_BOT_TOKEN (бот из @BotFather, не бот агента). The server doctor (Richard) is mandatory in --solo: give the token of his own Telegram bot in NEUROOTDEL_RICHARD_BOT_TOKEN. Nothing was changed."
}

# _stage_recorded -- INSTALL_STAGE from this server's guard.conf, empty if none.
_stage_recorded() {
    _guard_conf_get "${GUARD_LIB_DIR}/guard.conf" INSTALL_STAGE
}

# --- TEAM role selection (#2068, decision 2 of 17.12.2026) -------------------------------------------------------------
# `--roles lead,richard` (or NEUROOTDEL_ROLES in the env file) installs only the named roles, names as in the code:
# jarvis (main agent), coder, richard (server doctor), auditor, lead (Руководитель). Without a selection nothing changes:
# every role of the stage, as before. A role that is not chosen is not installed at all (no bot asked, no unit, no
# workspace or Hermes home); its token is not required. The doctor is in every selection (decision 1: a server doctor
# in every build). The selection is kept in guard.conf (TEAM_ROLES) for a later run, neurootdel-verify and
# lib/agent-mode-switch.sh (its main agent when jarvis is not chosen). A later run with a wider --roles adds roles on
# top of the installed ones; a role already installed is never dropped by a run (a narrower list keeps it).
readonly TEAM_ROLE_NAMES=(jarvis coder richard auditor lead)
ROLES_ARG=""        # --roles of this run
TEAM_ROLES_SEL=""   # the selection of this install, in TEAM_ROLE_NAMES order; empty = no selection (every role)

# role_selected <role> -- the role belongs to this install (always, when there is no selection)
role_selected() { [[ -z "$TEAM_ROLES_SEL" || ",${TEAM_ROLES_SEL}," == *",$1,"* ]]; }
# _team_main_role -- the main agent of this install as lib/agent-mode-switch.sh picks it (MAIN): jarvis, unless the
# selection leaves Jarvis out; then the first chosen role of lead, coder, auditor, richard (H1: guard.conf MAIN_AGENT,
# so auth-watch / offsite alerts reach a session that exists)
_team_main_role() {
    local r
    if role_selected jarvis; then printf 'jarvis'; return 0; fi
    for r in lead coder auditor richard; do
        if role_selected "$r"; then printf '%s' "$r"; return 0; fi
    done
    printf 'jarvis'
}
# _roles_need_team -- the selection holds a role of the intensive stage (TEAM): Coder, Auditor or Lead
_roles_need_team() { [[ ",${TEAM_ROLES_SEL}," =~ ,(coder|auditor|lead), ]]; }

# _roles_canon <list> -- a comma / space separated role list -> "a,b" in TEAM_ROLE_NAMES order, each role once.
# rc 1 and the first unknown name on stdout when a name is not a role.
_roles_canon() {
    local r n out="" ok
    local -a names=()
    local -A want=()
    [[ "$1" =~ ^[a-z,[:space:]]*$ ]] || { printf '%s' "$1"; return 1; }
    read -r -a names <<<"${1//,/ }"
    for r in "${names[@]}"; do
        ok=0
        for n in "${TEAM_ROLE_NAMES[@]}"; do [[ "$r" == "$n" ]] && ok=1; done
        (( ok )) || { printf '%s' "$r"; return 1; }
        want[$r]=1
    done
    for n in "${TEAM_ROLE_NAMES[@]}"; do
        if [[ -n "${want[$n]:-}" ]]; then out+="${out:+,}${n}"; fi
    done
    printf '%s' "$out"
}

# resolve_team_roles -- TEAM_ROLES_SEL from --roles / NEUROOTDEL_ROLES and the selection an earlier run recorded in
# guard.conf (TEAM_ROLES). Runs in main before anything is installed or changed: every refusal leaves the server as it was.
resolve_team_roles() {
    local req="${ROLES_ARG:-$(env_value ROLES)}" rec sel merged
    rec=$(_guard_conf_get "${GUARD_LIB_DIR}/guard.conf" TEAM_ROLES)
    if [[ -n "$rec" ]]; then
        rec=$(_roles_canon "$rec") \
            || die "${GUARD_LIB_DIR}/guard.conf: TEAM_ROLES names an unknown role (${rec}). Fix or remove that line. Nothing was changed."
    fi
    if [[ -z "$req" ]]; then
        TEAM_ROLES_SEL="$rec"
        [[ -z "$rec" ]] || log "Roles of this install (recorded in ${GUARD_LIB_DIR}/guard.conf): ${rec}."
        return 0
    fi
    sel=$(_roles_canon "$req") \
        || die "--roles: '${sel}' is not a role. Roles: ${TEAM_ROLE_NAMES[*]} (e.g. --roles lead,richard). Nothing was changed."
    [[ -n "$sel" ]] || die "--roles is empty. Roles: ${TEAM_ROLE_NAMES[*]} (e.g. --roles lead,richard). Nothing was changed."
    [[ ",${sel}," == *,richard,* ]] \
        || die "Доктор обязателен: роль richard (доктор сервера) входит в каждую сборку, добавь её: --roles ${sel},richard. The server doctor (richard) is mandatory in every build. Nothing was changed."
    if [[ -z "$rec" && -n "$(_stage_recorded)" ]]; then
        die "This server is already installed with every role of its stage (no role selection in ${GUARD_LIB_DIR}/guard.conf): --roles cannot narrow it. Run the installer without --roles. Nothing was changed."
    fi
    if [[ -n "$rec" ]]; then
        merged=$(_roles_canon "${rec},${sel}")
        [[ "$merged" == "$sel" ]] \
            || warn "Roles already installed here stay (the installer never removes a role): ${rec}. Roles of this run: ${merged}."
        sel="$merged"
    fi
    TEAM_ROLES_SEL="$sel"
    log "Roles of this install: ${TEAM_ROLES_SEL} (only these are installed; every one needs its own bot)."
}

# team_mem_preflight -- #2068 D4: a role selection runs one Hermes gateway per role in GPT mode (and a Claude engine
# per role on Claude); 5 of them did not fit a 2-CPU / 4 GB / no-swap host (load 110). Before anything is installed:
# RAM (MemTotal) below TEAM_MEM_BASE_MB + TEAM_MEM_ROLE_MB per chosen role = refused with the numbers, unless
# NEUROOTDEL_SKIP_MEM_CHECK=1 (then a warning). No selection (default installs) and --update: no check.
readonly TEAM_MEM_BASE_MB=2048 TEAM_MEM_ROLE_MB=512
_mem_total_mb() { awk '/^MemTotal:/ {printf "%d\n", $2 / 1024; exit}' /proc/meminfo 2>/dev/null; }
_mb_gb() { awk -v m="$1" 'BEGIN {printf "%.1f", m / 1024}'; }
team_mem_preflight() {
    local n have need txt
    [[ -n "$TEAM_ROLES_SEL" && "${UPDATE_MODE:-0}" != 1 ]] || return 0
    n=$(tr ',' '\n' <<<"$TEAM_ROLES_SEL" | grep -c .)
    need=$(( TEAM_MEM_BASE_MB + TEAM_MEM_ROLE_MB * n ))
    have=$(_mem_total_mb)
    if [[ ! "$have" =~ ^[0-9]+$ ]]; then
        warn "Объём памяти сервера не прочитан (/proc/meminfo): проверка памяти для ролей пропущена."
        return 0
    fi
    (( have >= need )) && return 0
    txt="Не хватает памяти для выбранных ролей: ролей ${n} (${TEAM_ROLES_SEL}), нужно примерно $(_mb_gb "$need") ГБ (база $(_mb_gb "$TEAM_MEM_BASE_MB") ГБ + $(_mb_gb "$TEAM_MEM_ROLE_MB") ГБ на роль), на сервере $(_mb_gb "$have") ГБ. Каждая роль держит свой шлюз Hermes, на таком сервере они не поместятся и сервер встанет под нагрузкой."
    if [[ "$(env_value SKIP_MEM_CHECK)" == 1 ]]; then
        warn "${txt} Продолжаю: задано NEUROOTDEL_SKIP_MEM_CHECK=1."
        return 0
    fi
    die "${txt} Выбери меньше ролей (--roles), возьми сервер с памятью от $(_mb_gb "$need") ГБ, или, если уверен, запусти с NEUROOTDEL_SKIP_MEM_CHECK=1. Ничего не установлено."
}

# resolve_stage -- STAGE from, in order: --stage, NEUROOTDEL_STAGE, --solo (workshop), this server
# (intensive when guard.conf says so or Coder/Auditor already have a bot here or their tokens are
# given), the student's answer (tty), else workshop with a line saying how to add the intensive.
resolve_stage() {
    local s="${STAGE_ARG:-$(env_value STAGE)}" ans="" want=workshop
    if [[ -n "$TEAM_ROLES_SEL" ]]; then
        # a role selection decides the stage: Coder, Auditor or Lead chosen = intensive (TEAM), else workshop
        if _roles_need_team; then want=intensive; fi
        [[ -z "$s" || "$s" == "$want" ]] \
            || die "--stage ${s} does not match the chosen roles ${TEAM_ROLES_SEL} (${want} stage): drop --stage, --roles decides."
        STAGE="$want"
        log "Install stage: ${STAGE}, chosen roles: ${TEAM_ROLES_SEL} (every role has its own bot; a role not chosen is not installed)."
        return 0
    fi
    if [[ -n "$s" ]]; then
        [[ "$s" == workshop || "$s" == intensive ]] || die "Stage must be workshop or intensive (got: ${s})."
        STAGE="$s"
    elif [[ "${SOLO:-0}" == "1" ]]; then
        STAGE=workshop
    elif [[ "$(_stage_recorded)" == intensive || -n "$(_bot_existing_token coder)" || -n "$(_bot_existing_token auditor)" \
            || -n "$(_bot_existing_token lead)" || -n "$(env_value CODER_BOT_TOKEN)" || -n "$(env_value AUDITOR_BOT_TOKEN)" \
            || -n "$(env_value LEAD_BOT_TOKEN)" ]]; then
        STAGE=intensive
    elif ! is_noninteractive; then
        while [[ "$ans" != 1 && "$ans" != 2 ]]; do
            _tty_read ans "Этап установки: 1 = мастер-класс (Jarvis и Richard), 2 = интенсив (ещё Coder, Auditor и Руководитель): " \
                || die "No answer to the stage question: run with --stage workshop or --stage intensive."
        done
        STAGE=$([[ "$ans" == 2 ]] && echo intensive || echo workshop)
    else
        STAGE=workshop
        warn "No --stage given: workshop stage (Jarvis + Richard). Coder, Auditor and Lead: sudo bash install.sh --stage intensive"
    fi
    log "Install stage: ${STAGE} ($([[ "$STAGE" == intensive ]] && echo "Jarvis, Richard, Coder, Auditor, Lead" || echo "Jarvis, Richard"); every agent has its own bot)."
}

# Roles of this install (resolve_role_settings): names, explicit model ids, brief location.
MAIN_AGENT_NAME="Jarvis"
DOCTOR_NAME="Richard"
AGENT_MODEL="$AGENT_MODEL_DEFAULT"
DOCTOR_MODEL="$DOCTOR_MODEL_DEFAULT"
BRIEF_DIR=""
# Installed unit of the main agent: a re-run reads the model it runs with from here.
JARVIS_UNIT_FILE="/etc/systemd/system/${JARVIS_UNIT}.service"
# The doctor's .env: a re-run reads the model he runs with from here (install_richard keeps it).
RICHARD_ENV_FILE="${RICHARD_HOME}/.env"

# _role_value <SUFFIX> <default> <regex> <what> -- env NEUROOTDEL_<SUFFIX> when it matches, else default.
_role_value() {
    local v
    v="$(env_value "$1")"
    if [[ -z "$v" ]]; then
        printf '%s' "$2"
    elif [[ "$v" =~ $3 ]]; then
        printf '%s' "$v"
    else
        warn "NEUROOTDEL_$1 '${v}' is not a valid $4 -- using '${2:-empty}'."
        printf '%s' "$2"
    fi
}

# resolve_role_settings -- names, model ids and brief dir from the install data, checked.
# Names: env of this run -> the names saved in guard.conf by an earlier run -> Jarvis/Richard,
# so a re-run without the env never renames a team the owner already has.
resolve_role_settings() {
    # Names and paths go into CLAUDE.md, .env and guard.conf: no quotes, $, `, braces, separators.
    local name_re='^[^][ "{}\\$`<>|;&,=/[:cntrl:]][^]["{}\\$`<>|;&,=/[:cntrl:]]{0,39}$'
    # A full id carries a version (…-<digit>…): aliases like opus/sonnet/default are refused.
    local model_re='^[a-z][a-z0-9._-]{0,40}-[0-9][a-z0-9._-]{0,40}(\[[a-z0-9]{1,8}\])?$'
    local brief_re='^[~/][^"{}\\$`<>|;&[:cntrl:]]{0,200}$'
    local conf="${GUARD_LIB_DIR}/guard.conf" saved_agent saved_doctor saved_model saved_dmodel saved_brief
    saved_agent=$(_guard_conf_get "$conf" AGENT_LABELS | tr ',' '\n' | sed -n 's/^jarvis=//p' | head -n 1)
    saved_doctor=$(_guard_conf_get "$conf" DOCTOR_NAME)
    [[ "$saved_agent" =~ $name_re ]] || saved_agent="Jarvis"
    [[ "$saved_doctor" =~ $name_re ]] || saved_doctor="Richard"
    # The model the installed unit runs with, and the brief the agent's CLAUDE.md points to (kept on re-run).
    saved_model=$(sed -n 's/^ExecStart=.* --model \([^ ]*\) .*$/\1/p' "$JARVIS_UNIT_FILE" 2>/dev/null | head -n 1) || saved_model=""
    [[ "$saved_model" =~ $model_re ]] || saved_model="$AGENT_MODEL_DEFAULT"
    saved_dmodel=$(sed -n 's/^CLAUDE_MODEL=["]\{0,1\}\([^"]*\)["]\{0,1\}$/\1/p' "$RICHARD_ENV_FILE" 2>/dev/null | tail -n 1) || saved_dmodel=""
    [[ "$saved_dmodel" =~ $model_re ]] || saved_dmodel="$DOCTOR_MODEL_DEFAULT"
    saved_brief=$(sed -n 's/^- Где бриф и созвоны клиента: \(.*\) (первоисточники;.*$/\1/p' \
        "${AGENT_HOME}/.claude-lab/jarvis/.claude/CLAUDE.md" 2>/dev/null | head -n 1) || saved_brief=""
    [[ "$saved_brief" =~ $brief_re ]] || saved_brief=""
    MAIN_AGENT_NAME=$(_role_value AGENT_NAME "$saved_agent" "$name_re" "name")
    DOCTOR_NAME=$(_role_value DOCTOR_NAME "$saved_doctor" "$name_re" "name")
    AGENT_MODEL=$(_role_value AGENT_MODEL "$saved_model" "$model_re" "model id")
    DOCTOR_MODEL=$(_role_value DOCTOR_MODEL "$saved_dmodel" "$model_re" "model id")
    BRIEF_DIR=$(_role_value BRIEF_DIR "$saved_brief" "$brief_re" "path (~/... or /...)")
    ok "Roles: ${MAIN_AGENT_NAME} (${AGENT_MODEL}), ${DOCTOR_NAME} (${DOCTOR_MODEL}), brief: ${BRIEF_DIR:-не передан}"
}

collect_inputs() {
    step 5 "Collecting operator inputs"

    resolve_stage
    # Interactive flow (TTY present): installer asks the student for all values.
    # Non-interactive flow (NEUROOTDEL_NONINTERACTIVE=1 or no TTY): bot tokens come from env
    # (or stay as already written on this server); operator profile falls back to safe defaults.
    if ! is_noninteractive; then
        cat <<BRIEF

The installer will now ask a few questions. Every agent needs its OWN Telegram bot:
$([[ -n "$TEAM_ROLES_SEL" ]] && echo "ONE bot for each chosen role (${TEAM_ROLES_SEL})" && exit 0; [[ "$STAGE" == intensive ]] && echo "FIVE bots this stage (Jarvis, Richard, Coder, Auditor, Lead = Руководитель)" || echo "TWO bots this stage (Jarvis, Richard)"), create them in @BotFather beforehand
(docs/lesson-create-bots.md), and your numeric Telegram user ID (from @userinfobot).
Every bot is required: a wrong token is asked again. Tokens are hidden while typing.

BRIEF
    fi

    # Re-run: Enter (or no env) keeps the owner name, id, language and timezone an earlier run
    # saved in guard.conf. An install made before OWNER_LANGUAGE existed: the agent's USER.md.
    local conf="${GUARD_LIB_DIR}/guard.conf" saved_name saved_id saved_lang saved_tz
    saved_name=$(_guard_conf_get "$conf" OWNER_NAME)
    saved_id=$(_guard_conf_get "$conf" OWNER_TG_ID)
    [[ "$saved_id" =~ ^[0-9]+$ ]] || saved_id=""
    saved_lang=$(_guard_conf_get "$conf" OWNER_LANGUAGE)
    if [[ -z "$saved_lang" ]]; then
        saved_lang=$(sed -n 's/^\*\*Preferred language:\*\* *\(.*[^ ]\) *$/\1/p' \
            "${AGENT_HOME}/.claude-lab/jarvis/.claude/core/USER.md" 2>/dev/null | head -n 1) || saved_lang=""
    fi
    local lang_re='^[^"\\$`<>|;&[:cntrl:]]{1,40}$'
    [[ "$saved_lang" =~ $lang_re ]] || saved_lang=""
    saved_tz=$(_guard_conf_get "$conf" OWNER_TIMEZONE)
    [[ "$saved_tz" =~ ^[A-Za-z][A-Za-z0-9_+/-]{0,63}$ ]] || saved_tz=""
    prompt_or_env OPERATOR_NAME     NEUROOTDEL_USER_NAME  "Как к вам обращаться?"                "${saved_name:-friend}"
    prompt_or_env OPERATOR_LANGUAGE NEUROOTDEL_LANGUAGE   "Язык общения (English / Russian / ...)" "${saved_lang:-Russian}"
    prompt_or_env OPERATOR_TIMEZONE NEUROOTDEL_TIMEZONE   "Таймзона (IANA: Europe/Moscow, Asia/Bangkok, ...)" "${saved_tz:-Europe/Moscow}"

    if ! role_selected jarvis; then
        log "Jarvis (main agent) is not among the chosen roles (${TEAM_ROLES_SEL}): its bot is not asked."
    elif [[ "$SOLO" == "1" ]] && is_noninteractive; then
        # The guide runs --solo through «!» in Claude Code (no tty) before the bot exists (ch. 8).
        collect_bot_token jarvis optional || JARVIS_SKIPPED=1
    else
        collect_bot_token jarvis
    fi
    # the doctor is in every build: his bot is required in --solo too (#2068 decision 1, Vladimir 12741). --update only
    # refreshes what is on the server: a server installed without him (#1902) is updated as it was, no doctor added.
    if [[ "$SOLO" == "1" && "$UPDATE_MODE" == "1" && -z "$TEAM_ROLES_SEL" ]]; then
        collect_bot_token richard optional || RICHARD_SKIPPED=1
    else
        collect_bot_token richard
    fi
    # A re-run with a role selection (roles added later, #2068 decision 2): a doctor's token kept on this server is his
    # token for this run too; enable_services and his second engine read RICHARD_BOT_TOKEN, an empty one would leave
    # the doctor "without token" (not enabled, out of the mode switch).
    if [[ -n "$TEAM_ROLES_SEL" && -z "$RICHARD_BOT_TOKEN" && "$RICHARD_SKIPPED" != 1 ]]; then
        RICHARD_BOT_TOKEN="$(_bot_existing_token richard)"
    fi
    prompt_or_env TG_USER_ID       NEUROOTDEL_TG_USER_ID \
        "Ваш Telegram numeric user ID (from @userinfobot)" \
        "$saved_id"

    SUPERVISOR_TG_ID="$(env_value SUPERVISOR_TG_ID)"

    if [[ "$STAGE" == intensive ]]; then
        if role_selected coder; then collect_coder_input; fi
        if role_selected auditor; then collect_auditor_input; fi
        if role_selected lead; then collect_lead_input; fi
    else
        log "Workshop stage: Coder, Auditor and Lead are not asked (intensive: sudo bash install.sh --stage intensive)."
    fi

    if [[ -n "$TG_USER_ID" && ! "$TG_USER_ID" =~ ^[0-9]+$ ]]; then
        die "Telegram user ID must be a positive integer (got: ${TG_USER_ID})."
    fi
    if [[ -n "$SUPERVISOR_TG_ID" && ! "$SUPERVISOR_TG_ID" =~ ^[0-9]+$ ]]; then
        die "NEUROOTDEL_SUPERVISOR_TG_ID must be a positive integer (got: ${SUPERVISOR_TG_ID})."
    fi

    ok "Inputs collected: name=${OPERATOR_NAME}, tz=${OPERATOR_TIMEZONE}, lang=${OPERATOR_LANGUAGE}, stage=${STAGE}"
}

# _env_token <env_file> -- TELEGRAM_BOT_TOKEN from an env file (root reads it), empty if none.
_env_token() {
    [[ -r "$1" ]] || return 0
    sed -n 's/^[[:space:]]*TELEGRAM_BOT_TOKEN=//p' "$1" | tail -n 1 | tr -d '"'"'"'[:space:]'
}

# _coder_bot_clash <coder_token> -- true when it is another agent's bot (see _bot_clash).
_coder_bot_clash() {
    _bot_clash coder "$1"
}

# collect_coder_input -- the Coder bot token (third bot), required at the intensive stage.
collect_coder_input() {
    collect_bot_token coder
}

# _auditor_bot_clash <auditor_token> -- true when it is another agent's bot (see _bot_clash).
_auditor_bot_clash() {
    _bot_clash auditor "$1"
}

# collect_auditor_input -- the Auditor bot token (its own bot), required at the intensive stage.
collect_auditor_input() {
    collect_bot_token auditor
}

# collect_lead_input -- the Руководитель (lead) bot token (fifth bot, TEAM = 5 agents), required at the intensive stage.
# A server that already ran the intensive stage before the lead existed (guard.conf INSTALL_STAGE=intensive, or
# --update), without a lead token in this run's env or on the server and without a tty to ask: the lead is skipped
# with a warning, the update / re-run of the other four goes on (nobody is there to create the fifth bot).
# Codex team r6 H-R6-6: a lead an earlier run installed whose token is gone is not "no lead": no skip line here,
# install_lead keeps the role in the TEAM as incomplete (the mode switch refuses, rc 4) and says how to fix it.
collect_lead_input() {
    if is_noninteractive && [[ -z "$(env_value LEAD_BOT_TOKEN)" && -z "$(_bot_existing_token lead)" ]] \
            && [[ "${UPDATE_MODE:-0}" == 1 || "$(_stage_recorded)" == intensive ]]; then
        if lead_was_installed; then
            warn "Lead (Руководитель) is installed on this server, but its bot token is gone ($(lead_hermes_home)/.env) and there is no tty to ask: the Lead stays NOT ready (see below)."
            return 0
        fi
        collect_bot_token lead optional || true
        return 0
    fi
    collect_bot_token lead
}

# =============================================================================
# STEP 6: INSTALL JARVIS
# =============================================================================

# Plugin config.json defaults (TELEGRAM_STATE_DIR/config.json), one entry per
# "section key json-value". A key is added only when it is missing: an owner
# value is never changed, a section that is not an object is left alone.
# webhook on: the agents guard nudges through it and the fallback-reply Stop hook posts to it
# (127.0.0.1 only, bearer TELEGRAM_WEBHOOK_TOKEN from channel.env).
# permission_gate on: hooks/owner-gate.py asks the owner through it (Allow/Deny card, only the owner taps);
# 180 s, the hook waits 170 s and is registered with a 200 s timeout.
readonly CHANNEL_CONFIG_DEFAULTS=(
    "hud enabled false"
    "webhook enabled true"
    "permission_gate enabled true"
    "permission_gate timeout_ms 180000"
)

# _channel_config_merge <cfg> -- prints the merged JSON. rc 0 = changed,
# 1 = nothing to add, 3 = the file is not exactly one JSON object.
_channel_config_merge() {
    python3 - "$1" "${CHANNEL_CONFIG_DEFAULTS[@]}" <<'PY'
import json
import sys
from pathlib import Path

path, defaults = Path(sys.argv[1]), sys.argv[2:]
data = {}
if path.exists():
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (ValueError, UnicodeDecodeError):
        sys.exit(3)
    if not isinstance(data, dict):
        sys.exit(3)
changed = not path.exists()
for spec in defaults:
    section, key, raw = spec.split(" ", 2)
    value = json.loads(raw)
    if section not in data:
        data[section] = {key: value}
        changed = True
        continue
    sec = data[section]
    if isinstance(sec, dict):
        if key not in sec:
            sec[key] = value
            changed = True
    else:
        print(f"{section} is not an object, {section}.{key} left unset", file=sys.stderr)
print(json.dumps(data, ensure_ascii=False, indent=2))
sys.exit(0 if changed else 1)
PY
}

# ensure_channel_config_defaults <cfg> -- writes the defaults into the plugin config.
ensure_channel_config_defaults() {
    local cfg="$1" tmp rc=0 mode=0600
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    _channel_config_merge "$cfg" > "$tmp" || rc=$?
    case "$rc" in
        0)
            [[ -e "$cfg" ]] && mode=$(stat -c %a "$cfg")
            write_as_user "$tmp" "$cfg" "$mode"
            ;;
        1) ;;
        *) warn "Cannot parse ${cfg}; plugin defaults (${CHANNEL_CONFIG_DEFAULTS[*]}) not applied." ;;
    esac
}

# plugin_commit -- the pinned plugin commit (NEUROOTDEL_PLUGIN_COMMIT or the default).
plugin_commit() {
    local c
    c="$(env_value PLUGIN_COMMIT)"
    c="${c:-$PLUGIN_COMMIT_DEFAULT}"
    [[ "$c" =~ ^[0-9a-f]{40}$ ]] || die "NEUROOTDEL_PLUGIN_COMMIT must be a full 40-char commit id."
    printf '%s' "$c"
}

# checkout_plugin <plugin_root> -- the plugin at exactly the pinned commit (detached HEAD).
# A fresh install clones it; a re-run moves a clean checkout to the pin and keeps a
# checkout with local edits as it is (warning), so an owner's hand change is never lost.
checkout_plugin() {
    local root=$1 pin head
    pin="$(plugin_commit)"
    if [[ ! -d "${root}/.git" ]]; then
        as_agent git init -q "$root" || die "git init failed in ${root}."
        as_agent git -C "$root" remote add origin "$PLUGIN_REPO" || die "git remote add failed in ${root}."
    fi
    head="$(as_agent git -C "$root" rev-parse -q --verify HEAD 2>/dev/null || true)"
    if [[ "$head" == "$pin" ]]; then
        ok "Plugin already at pinned commit ${pin:0:12}."
        return 0
    fi
    if [[ -n "$head" && -n "$(as_agent git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
        warn "Plugin checkout ${root} has local edits -- kept at ${head:0:12}, pinned ${pin:0:12} NOT applied."
        return 0
    fi
    log "Plugin: checking out pinned commit ${pin:0:12}."
    as_agent git -C "$root" fetch -q --depth 1 origin "$pin" \
        || die "Could not fetch plugin commit ${pin} from ${PLUGIN_REPO}."
    as_agent git -C "$root" -c advice.detachedHead=false checkout -q --detach "$pin" \
        || die "Could not check out plugin commit ${pin}."
    [[ "$(as_agent git -C "$root" rev-parse HEAD)" == "$pin" ]] || die "Plugin HEAD is not the pinned commit."
}

# _install_channel_shared -- what the other channel roles (Coder, the Lead's and Richard's Claude engines) need from
# install_jarvis when Jarvis is not a chosen role: the shared dirs and the channel start / confirm scripts.
_install_channel_shared() {
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" \
        "${AGENT_HOME}/.claude-lab" \
        "${AGENT_HOME}/.claude-lab/shared" \
        "${AGENT_HOME}/.claude-lab/shared/state"
    install -d -m 0755 -o root -g root "$(dirname "$CHANNEL_CONFIRM_BIN")"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/channel-confirm.sh" "$CHANNEL_CONFIRM_BIN"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/channel-start.sh" "$CHANNEL_START_BIN"
    ok "Jarvis not installed (not a chosen role: ${TEAM_ROLES_SEL}); shared channel scripts in $(dirname "$CHANNEL_CONFIRM_BIN")."
}

install_jarvis() {
    if ! role_selected jarvis; then
        step 6 "Jarvis is not among the chosen roles: shared channel files only"
        _install_channel_shared
        return 0
    fi
    step 6 "Installing Jarvis (Telegram channel plugin, systemd: ${JARVIS_UNIT})"

    local wsroot="${AGENT_HOME}/.claude-lab/jarvis/.claude"
    local plugin_root="${wsroot}/dashi-plugin-claude-code"
    local plugin_dir="${plugin_root}/plugin"
    local state_dir="${AGENT_HOME}/.claude-lab/shared/state/jarvis/telegram"
    local env_file="${JARVIS_ENV_DIR}/channel.env"

    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" \
        "${AGENT_HOME}/.claude-lab" \
        "${AGENT_HOME}/.claude-lab/jarvis" \
        "$wsroot" \
        "${AGENT_HOME}/.claude-lab/shared" \
        "${AGENT_HOME}/.claude-lab/shared/state"
    install -d -m 0700 -o "$AGENT_USER" -g "$AGENT_USER" \
        "${AGENT_HOME}/.claude-lab/shared/state/jarvis" \
        "$state_dir"

    # Pinned HUD status message off: a restart re-sends it and the user reads
    # it as a duplicate reply. Only a missing key is added; an owner value is kept.
    ensure_channel_config_defaults "${state_dir}/config.json"

    # Full agent workspace (CLAUDE.md + core/USER.md + stub cold memory).
    # Existing files are kept, so a re-run never wipes the agent's memory.
    _write_agent_workspace "$wsroot"

    # The plugin lives inside the workspace: claude runs in plugin/ and picks
    # up the agent CLAUDE.md from the parent dirs.
    checkout_plugin "$plugin_root"
    [[ -f "${plugin_dir}/.mcp.json" ]] || die "Plugin checkout has no plugin/.mcp.json (${plugin_root})."
    as_agent env -C "$plugin_dir" "${AGENT_HOME}/.bun/bin/bun" install \
        || die "bun install failed in ${plugin_dir}."

    # Server that still runs the old gateway: reuse its token / allowlist.
    _collect_jarvis_channel_inputs "$env_file"

    _write_channel_env "$env_file" "$state_dir" "$wsroot"

    # Without it the folder-trust prompt sits on "No, exit", the Enter from
    # channel-confirm closes claude and the unit restarts in a loop. Both the
    # repo root (claude 2.1.x takes the git root as the project) and plugin/.
    if ! _accept_trust_dialog "${AGENT_HOME}/.claude.json" "$plugin_root" "$plugin_dir"; then
        warn "Could not mark ${plugin_root} as trusted in ${AGENT_HOME}/.claude.json -- Jarvis may stop on the trust prompt."
    fi
    # Pre-approve the channel MCP server from plugin/.mcp.json: otherwise the
    # first start shows the approval dialog, the Enter from channel-confirm
    # rejects it and claude writes disabledMcpjsonServers:["dashi-channel"].
    if ! _approve_channel_mcp "${plugin_root}/.claude/settings.local.json" "${plugin_dir}/.claude/settings.local.json"; then
        warn "Could not pre-approve dashi-channel in ${plugin_root}/.claude/settings.local.json -- Jarvis may start without the channel."
    fi

    install -d -m 0755 -o root -g root "$(dirname "$CHANNEL_CONFIRM_BIN")"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/channel-confirm.sh" "$CHANNEL_CONFIRM_BIN"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/channel-start.sh" "$CHANNEL_START_BIN"

    local unit_tmp
    unit_tmp=$(mktemp)
    TMPFILES+=("$unit_tmp")
    render_jarvis_unit "$unit_tmp" "$plugin_dir" "$env_file"
    _first_engine_unit_token "$unit_tmp" || die "Could not name the Claude token file in ${JARVIS_UNIT}.service."
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${JARVIS_UNIT}.service"

    fix_owner "${AGENT_HOME}/.claude-lab"
    ok "Jarvis installed: plugin ${plugin_dir}, env ${env_file}, unit ${JARVIS_UNIT}"
}

# coder_wanted -- true when this run got a Coder token or this server already has one
# in the Coder channel.env (a re-run without answers keeps an installed Coder).
coder_wanted() {
    role_selected coder || return 1
    [[ -n "$CODER_BOT_TOKEN" ]] || _env_has_value "${CODER_ENV_DIR}/channel.env" TELEGRAM_BOT_TOKEN
}

# install_coder -- the optional technical specialist, set up exactly like Jarvis: its own
# workspace from templates/coder-*.md, its own plugin checkout, channel.env (webhook port
# CODER_WEBHOOK_PORT) and unit channel-coder. Without a bot token it is skipped cleanly.
install_coder() {
    if ! coder_wanted; then
        log "Coder skipped: intensive stage, its own bot (sudo bash install.sh --stage intensive)."
        return 0
    fi
    # The token that will really run (this answer or the one kept in the Coder channel.env) must
    # not be the Jarvis or Richard bot: two pollers on one bot fight (409).
    if _coder_bot_clash "${CODER_BOT_TOKEN:-$(_env_token "${CODER_ENV_DIR}/channel.env")}"; then
        die "Coder bot is the same bot as Jarvis or Richard -- give Coder its own bot (@BotFather) and re-run."
    fi
    step 6 "Installing Coder (Telegram channel plugin, systemd: ${CODER_UNIT})"

    local wsroot="${AGENT_HOME}/.claude-lab/coder/.claude"
    local plugin_root="${wsroot}/dashi-plugin-claude-code"
    local plugin_dir="${plugin_root}/plugin"
    local state_dir="${AGENT_HOME}/.claude-lab/shared/state/coder/telegram"
    local env_file="${CODER_ENV_DIR}/channel.env"
    local shared_groq="${AGENT_HOME}/.claude-lab/shared/secrets/groq-api-key"
    local groq=""

    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" \
        "${AGENT_HOME}/.claude-lab" \
        "${AGENT_HOME}/.claude-lab/coder" \
        "$wsroot" \
        "${AGENT_HOME}/.claude-lab/shared" \
        "${AGENT_HOME}/.claude-lab/shared/state"
    install -d -m 0700 -o "$AGENT_USER" -g "$AGENT_USER" \
        "${AGENT_HOME}/.claude-lab/shared/state/coder" \
        "$state_dir"
    ensure_channel_config_defaults "${state_dir}/config.json"

    _write_agent_workspace "$wsroot" coder

    checkout_plugin "$plugin_root"
    [[ -f "${plugin_dir}/.mcp.json" ]] || die "Plugin checkout has no plugin/.mcp.json (${plugin_root})."
    as_agent env -C "$plugin_dir" "${AGENT_HOME}/.bun/bin/bun" install \
        || die "bun install failed in ${plugin_dir}."

    if ! _env_has_value "$env_file" GROQ_API_KEY && [[ -s "$shared_groq" ]]; then
        groq="$shared_groq"
    fi
    _write_channel_env "$env_file" "$state_dir" "$wsroot" \
        coder "$CODER_WEBHOOK_PORT" "$CODER_BOT_TOKEN" "$TG_USER_ID" "$groq"

    if ! _accept_trust_dialog "${AGENT_HOME}/.claude.json" "$plugin_root" "$plugin_dir"; then
        warn "Could not mark ${plugin_root} as trusted in ${AGENT_HOME}/.claude.json -- Coder may stop on the trust prompt."
    fi
    if ! _approve_channel_mcp "${plugin_root}/.claude/settings.local.json" "${plugin_dir}/.claude/settings.local.json"; then
        warn "Could not pre-approve dashi-channel in ${plugin_root}/.claude/settings.local.json -- Coder may start without the channel."
    fi

    # channel-confirm.sh / channel-start.sh are shared with Jarvis (installed by install_jarvis).
    local unit_tmp
    unit_tmp=$(mktemp)
    TMPFILES+=("$unit_tmp")
    render_template "${TEMPLATES_DIR}/${CODER_UNIT}.service" "$unit_tmp" \
        USER           "$AGENT_USER" \
        HOME           "$AGENT_HOME" \
        PLUGIN_DIR     "$plugin_dir" \
        ENV_FILE       "$env_file" \
        CONFIRM_SCRIPT "$CHANNEL_CONFIRM_BIN" \
        START_SCRIPT   "$CHANNEL_START_BIN" \
        MODEL          "$AGENT_MODEL"
    _first_engine_unit_token "$unit_tmp" || die "Could not name the Claude token file in ${CODER_UNIT}.service."
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${CODER_UNIT}.service"

    fix_owner "${AGENT_HOME}/.claude-lab/coder"
    CODER_INSTALLED=1
    ok "Coder installed: plugin ${plugin_dir}, env ${env_file}, unit ${CODER_UNIT}"
}

# =============================================================================
# OPTIONAL AUDITOR: Hermes Agent on GPT (ChatGPT login), own bot, bridge to the agents
# =============================================================================

auditor_hermes_home() { printf '%s/.hermes' "$AGENT_HOME"; }
auditor_hermes_bin()  { printf '%s/hermes-agent/.hermes/bin/hermes' "$(auditor_hermes_home)"; }
auditor_bus_dir()     { printf '%s/var/lib/auditor-bus' "$AGENT_HOME"; }

# _auditor_env_token -- TELEGRAM_BOT_TOKEN kept in ~/.hermes/.env, read BY the agent user (its home).
_auditor_env_token() {
    as_agent sed -n 's/^[[:space:]]*TELEGRAM_BOT_TOKEN=//p' "$(auditor_hermes_home)/.env" 2>/dev/null \
        | tail -n 1 | tr -d '"'"'"'[:space:]'
}

auditor_wanted() {
    role_selected auditor || return 1
    [[ -n "$AUDITOR_BOT_TOKEN" || -n "$(_auditor_env_token)" ]]
}

# _hermes <args...> -- the pinned Hermes CLI as the agent user, on the Auditor's own home.
_hermes() {
    as_agent env HERMES_HOME="$(auditor_hermes_home)" "$(auditor_hermes_bin)" "$@"
}

# _auditor_logged_in -- true when the ChatGPT (openai-codex) login is in the Hermes credential pool.
_auditor_logged_in() {
    local auth
    auth="$(auditor_hermes_home)/auth.json"
    # read BY the agent user: the file lives in its home
    as_agent jq -e '(.credential_pool["openai-codex"] // []) | length > 0' "$auth" >/dev/null 2>&1
}

# _install_hermes_engine -- Hermes at HERMES_COMMIT through the engine's own installer taken from that commit
# (sha256 checked). An existing checkout at another commit is left alone: a live auditor is never up- or
# downgraded behind the owner's back.
_install_hermes_engine() {
    local hh bin head dir inst
    hh=$(auditor_hermes_home)
    bin=$(auditor_hermes_bin)
    if [[ -x "$bin" ]]; then
        head=$(as_agent git -C "${hh}/hermes-agent" rev-parse HEAD 2>/dev/null || true)
        if [[ "$head" == "$HERMES_COMMIT" ]]; then
            ok "Hermes already at ${HERMES_COMMIT:0:12}."
        else
            warn "Hermes is already installed at ${head:0:12} (installer pins ${HERMES_COMMIT:0:12}) -- left as it is."
        fi
        return 0
    fi
    apt_install_missing libatomic1 || true   # the engine's Node needs it; its installer can not sudo as the agent
    dir=$(mktemp -d)
    TMPDIRS+=("$dir")
    chmod 0755 "$dir"
    inst="${dir}/hermes-install.sh"
    curl "${CURL_OPTS[@]}" "$HERMES_INSTALLER_URL" -o "$inst" || die "Could not download the Hermes installer."
    echo "${HERMES_INSTALLER_SHA256}  ${inst}" | sha256sum -c --quiet - \
        || die "Hermes installer checksum mismatch -- refusing to run it."
    chmod 0644 "$inst"
    as_agent env HERMES_HOME="$hh" bash "$inst" --commit "$HERMES_COMMIT" --hermes-home "$hh" \
            --skip-setup --skip-browser --skip-computer-use </dev/null \
        || die "Hermes install failed (log: ${hh}/logs/install.log)."
    [[ -x "$bin" ]] || die "Hermes installed, but ${bin} is missing."
    ok "Hermes installed at ${HERMES_COMMIT:0:12}."
}

# _auditor_soul <hermes_home> -- the role from templates/auditor-SOUL.md. A SOUL.md the installer did not write
# (the engine's default) is kept as .bak-install and replaced; our own one (the owner may have edited it) stays,
# a changed template goes next to it as SOUL.md.new-install. Every read and write in the agent's home is done BY
# the agent user (a symlink planted there never makes root read or write somewhere else).
_auditor_soul() {
    local hh=$1 tmp soul
    soul="${hh}/SOUL.md"
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    render_template "${TEMPLATES_DIR}/auditor-SOUL.md" "$tmp" \
        USER_NAME   "${OPERATOR_NAME:-владелец}" \
        TIMEZONE    "${OPERATOR_TIMEZONE:-Europe/Moscow}" \
        AGENT_NAME  "$MAIN_AGENT_NAME" \
        DOCTOR_NAME "$DOCTOR_NAME" \
        MAIN_HANDOFF "$(_doctor_main_agent handoff)" \
        MAIN_SKILLS  "$(_doctor_main_agent skills)"
    chmod 0644 "$tmp"
    if as_agent test -L "$soul"; then
        warn "${soul} is a symlink -- Auditor role not written."
        return 1
    fi
    if ! as_agent test -e "$soul"; then
        _agent_write "$tmp" "$soul" 600
    elif ! as_agent grep -qF "установщик Нейроотдела" "$soul"; then
        as_agent cp -p --no-clobber -- "$soul" "${soul}.bak-install" || return 1
        _agent_write "$tmp" "$soul" 600
    elif ! as_agent cmp -s - "$soul" <"$tmp"; then
        _agent_write "$tmp" "${soul}.new-install" 600 || return 1
        warn "Auditor role kept as you edited it; the installer's version is in ${soul}.new-install."
    fi
}

# Runs AS the agent user: merges ~/.hermes/.env (argv: path, owner id, api port; the bot token on stdin, never
# argv). Sets the bot token (when given), the owner as the only allowed user (when unset), the local api_server
# for the bridge (127.0.0.1, random key made once). Other keys of the file stay. Exit 3: the file is a symlink.
_AUDITOR_ENV_PY=$(cat <<'PY'
import os, re, secrets, sys, tempfile

path, owner, port = sys.argv[1], sys.argv[2], sys.argv[3]
token = sys.stdin.read().strip()
if os.path.islink(path):
    sys.exit(3)
lines = []
if os.path.exists(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
key_re = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$")
have = {}
for i, line in enumerate(lines):
    m = key_re.match(line)
    if m and not line.lstrip().startswith("#"):
        have[m.group(1)] = (i, m.group(2).strip("'\""))

def put(key, value, force):
    if key in have:
        if force or not have[key][1]:
            lines[have[key][0]] = f"{key}={value}"
    else:
        lines.append(f"{key}={value}")
        have[key] = (len(lines) - 1, value)

if token:
    put("TELEGRAM_BOT_TOKEN", token, True)
if owner:
    put("TELEGRAM_ALLOWED_USERS", owner, False)
if port:   # empty port = no api_server (the second engines of other roles: 8642 is the Auditor's bridge)
    put("API_SERVER_KEY", secrets.token_hex(32), False)
    put("API_SERVER_HOST", "127.0.0.1", True)
    put("API_SERVER_PORT", port, False)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".env.")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
except BaseException:
    os.unlink(tmp)
    raise
PY
)

# _auditor_env <hermes_home> -- see _AUDITOR_ENV_PY.
_auditor_env() {
    local hh=$1 rc=0
    as_agent python3 -c "$_AUDITOR_ENV_PY" "${hh}/.env" "$TG_USER_ID" "$HERMES_API_PORT" \
        <<<"$AUDITOR_BOT_TOKEN" || rc=$?
    [[ $rc -eq 3 ]] && warn "${hh}/.env is a symlink -- not written."
    return "$rc"
}

# _auditor_config -- model on the ChatGPT login, plugins on, no interim Telegram messages (they skip the plugin
# checks). The model is set on the first install or when NEUROOTDEL_AUDITOR_MODEL is given; a model the owner
# picked later with `hermes model` stays.
_auditor_config() {
    local model p cur
    model="$(env_value AUDITOR_MODEL)"
    cur=$(_hermes config get model.provider 2>/dev/null || true)
    if [[ "$cur" != *openai-codex* ]]; then
        _hermes config set model.provider openai-codex >/dev/null || warn "hermes config set model.provider failed."
        model="${model:-$GPT_MODEL_DEFAULT}"
    elif [[ -z "$model" ]] && _gpt_old_default "$(_hermes config get model.default 2>/dev/null || true)"; then
        model=$GPT_MODEL_DEFAULT
    fi
    if [[ -n "$model" ]]; then
        _hermes config set model.default "$model" >/dev/null || warn "hermes config set model.default failed."
    fi
    _hermes config set display.platforms.telegram.interim_assistant_messages false >/dev/null \
        || warn "hermes config set display.platforms.telegram.interim_assistant_messages failed."
    for p in "${AUDITOR_PLUGINS[@]}"; do
        _hermes plugins enable "$p" --no-allow-tool-override >/dev/null 2>&1 \
            || warn "Auditor plugin ${p} not enabled -- run: sudo -u ${AGENT_USER} -H bash -lc 'hermes plugins enable ${p}'"
    done
}

# install_auditor -- the optional Auditor: Hermes (pinned), role, plugins factcheck / secretguard / readonly, the
# bridge to the channel agents, units hermes-auditor (+ read-only drop-in) and hermes-auditor-bridge.
# Without a bot token it is skipped cleanly. The ChatGPT login is the owner's step (final notes, lesson).
install_auditor() {
    if ! auditor_wanted; then
        log "Auditor skipped: intensive stage, its own bot (sudo bash install.sh --stage intensive)."
        return 0
    fi
    if _auditor_bot_clash "${AUDITOR_BOT_TOKEN:-$(_auditor_env_token)}"; then
        die "Auditor bot is the same bot as Jarvis, Richard or Coder -- give the Auditor its own bot (@BotFather) and re-run."
    fi
    step 12 "Installing Auditor (Hermes on GPT, systemd: ${AUDITOR_UNIT} + ${AUDITOR_BRIDGE_UNIT})"

    local hh bus p f unit_tmp
    hh=$(auditor_hermes_home)
    bus=$(auditor_bus_dir)

    _install_hermes_engine
    as_agent mkdir -p "$hh" "${hh}/plugins" "${bus}/inbox" "${bus}/work" "${bus}/done" "${bus}/failed" \
        || die "Could not create ${hh} / ${bus} as ${AGENT_USER}."
    as_agent chmod 0700 "$hh" "$bus" || true
    # The read-only drop-in names these "-<path>": a path missing at unit start is skipped and stays read-only
    # under ProtectHome, so on a clean server Hermes could not create its state dir and Telegram never connected.
    as_agent mkdir -p "${AGENT_HOME}/.local/state/hermes" "${AGENT_HOME}/.cache" \
        || die "Could not create ${AGENT_HOME}/.local/state/hermes / ${AGENT_HOME}/.cache as ${AGENT_USER}."

    _auditor_soul "$hh" || die "Could not write the Auditor role ${hh}/SOUL.md."
    _auditor_env "$hh" || die "Could not write ${hh}/.env."
    for p in "${AUDITOR_PLUGINS[@]}"; do
        as_agent mkdir -p "${hh}/plugins/${p}" || die "Could not create ${hh}/plugins/${p}."
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _agent_write "$f" "${hh}/plugins/${p}/$(basename "$f")" 644 \
                || die "Could not write Auditor plugin file ${hh}/plugins/${p}/$(basename "$f")."
        done
    done
    _auditor_config
    _hermes_role_extras auditor "$hh"

    unit_tmp=$(mktemp)
    TMPFILES+=("$unit_tmp")
    render_template "${TEMPLATES_DIR}/${AUDITOR_UNIT}.service" "$unit_tmp" \
        USER "$AGENT_USER" HOME "$AGENT_HOME" HERMES_HOME "$hh" HERMES_BIN "$(auditor_hermes_bin)"
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${AUDITOR_UNIT}.service"
    install -d -m 0755 -o root -g root "/etc/systemd/system/${AUDITOR_UNIT}.service.d"
    render_template "${TEMPLATES_DIR}/hermes-auditor-readonly.conf" "$unit_tmp" HOME "$AGENT_HOME" HERMES_HOME "$hh"
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${AUDITOR_UNIT}.service.d/10-readonly.conf"
    render_template "${TEMPLATES_DIR}/${AUDITOR_BRIDGE_UNIT}.service" "$unit_tmp" \
        USER "$AGENT_USER" LIB_DIR "$GUARD_LIB_DIR" BUS_DIR "$bus"
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${AUDITOR_BRIDGE_UNIT}.service"

    install_auditor_reset_cron || warn "Auditor session reset cron not written: the Auditor session will grow without a reset."

    AUDITOR_INSTALLED=1
    ok "Auditor installed: ${hh} (role SOUL.md, plugins ${AUDITOR_PLUGINS[*]}), units ${AUDITOR_UNIT}, ${AUDITOR_BRIDGE_UNIT}"
}

# install_auditor_reset_cron -- session hygiene of the Auditor, only with the Auditor (lib/hermes-auditor-reset.sh):
# every 10 min a session over 250k (average turn) is reset after its memory is saved (restart through the root
# request carrier), and nightly at 03:xx of the owner's clock the day's memory is saved. Runs as the agent user.
install_auditor_reset_cron() {
    local st="${AGENT_HOME}/.claude-lab/shared/state/hermes-auditor-reset"
    as_agent mkdir -p "$st" || return 1
    as_agent chmod 0700 "$st" || true
    _install_cron_file "${AGENT_USER}-hermes-reset" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: Auditor (hermes-auditor) session reset at 250k, memory saved first
# (hermes-auditor-reset.sh), and the nightly memory save at 03:xx of the owner's clock. Quiet: nothing goes to a chat.
# Stop: touch ${st}/STOP ; remove this file to uninstall. Log: ${st}/reset.log
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
*/10 * * * * ${AGENT_USER} /usr/bin/flock -n ${st}/run.lock /bin/bash ${GUARD_LIB_DIR}/hermes-auditor-reset.sh >> ${st}/reset.log 2>&1
50 * * * * ${AGENT_USER} /bin/bash ${GUARD_LIB_DIR}/hermes-auditor-reset.sh --nightly-flush >> ${st}/reset.log 2>&1
CRON
)"
}

# =============================================================================
# РУКОВОДИТЕЛЬ (LEAD): its own bot, Hermes on GPT by default (Vladimir 15.12: TEAM = 5 agents)
# =============================================================================
# Receives a task from the owner, gives the Marketer (the main agent) content and promotion, the Programmer (Coder)
# the technical part, the Doctor diagnostics, the Auditor the independent check, and hands the owner one combined
# result after the Auditor confirmed it (templates/lead-SOUL.md). Asked at the intensive stage like Coder and Auditor.
# Default engine GPT: hermes-lead (Hermes home ~/.hermes-lead, the lead's bot in its .env, plugins factcheck /
# secretguard), enabled here; its Claude engine claude-lead is the second engine (install_second_engines).

lead_hermes_home() { printf '%s/.%s' "$AGENT_HOME" "$LEAD_UNIT"; }   # ~/.hermes-lead

# _lead_env_token -- TELEGRAM_BOT_TOKEN kept in ~/.hermes-lead/.env, read BY the agent user (its home, no symlink).
_lead_env_token() {
    as_agent bash -c '[[ -f "$1" && ! -L "$1" ]] && sed -n "s/^[[:space:]]*TELEGRAM_BOT_TOKEN=//p" -- "$1"' _ "$(lead_hermes_home)/.env" 2>/dev/null \
        | tail -n 1 | tr -d '"'"'"'[:space:]'
}

# lead_wanted -- this run got a lead token or the server already has one (a re-run keeps an installed lead)
lead_wanted() {
    role_selected lead || return 1
    [[ -n "$LEAD_BOT_TOKEN" || -n "$(_lead_env_token)" ]]
}

# lead_was_installed -- an earlier run installed the lead on this server, whatever happened to its token since (Codex
# team r6 H-R6-6): one of its two unit files, or its Hermes home with the role text or the .env (read BY the agent
# user). None of them = a server that never had a lead, or one whose lead was removed as documented (units and
# ~/.hermes-lead gone; a stale ready stamp / not-ready marker of claude-lead alone does not count).
# _lead_lost_token_text -- what a lead with a lost token means here and how to bring it back: on a TEAM install the
# role is incomplete and blocks the mode switch (fixed by an --update with the token); elsewhere there is no switch
# and no --update, the intensive stage is run again with the token
_lead_lost_token_text() {
    if dual_engine_wanted; then
        printf 'the Lead is NOT ready (incomplete) and the mode switch refuses (rc 4) until the token is back: sudo NEUROOTDEL_LEAD_BOT_TOKEN=<token> bash install.sh --update'
    else
        printf 'the Lead is NOT ready until the token is back: sudo NEUROOTDEL_LEAD_BOT_TOKEN=<token> bash install.sh --stage intensive'
    fi
}
lead_was_installed() {
    local u
    for u in "/etc/systemd/system/${LEAD_UNIT}.service" "/etc/systemd/system/${LEAD_CLAUDE_UNIT}.service"; do
        [[ -e "$u" || -L "$u" ]] && return 0
    done
    as_agent bash -c '[[ -e "$1/SOUL.md" || -L "$1/SOUL.md" || -e "$1/.env" || -L "$1/.env" ]]' _ "$(lead_hermes_home)" 2>/dev/null
}

# install_lead -- the Руководитель on its default engine: Hermes (pinned, shared with the Auditor), role SOUL.md from
# templates/lead-SOUL.md, .env with the lead's bot and the owner (no api_server: 8642 is the Auditor's bridge),
# plugins, config (provider openai-codex, a GPT model), unit hermes-lead. Without a bot token it is skipped cleanly.
# The ChatGPT login is the owner's step (final notes). Everything in the agent's home is written BY the agent user.
install_lead() {
    if ! lead_wanted; then
        if lead_was_installed; then
            # Codex team r6 H-R6-6: an existing lead lost its token: still a role of the TEAM, ends incomplete
            # (install_second_engines names it, the TEAM-preparation state stays, the switch refuses with rc 4)
            LEAD_PRESENT=1; LEAD_ENGINE_OK=0
            warn "Lead (Руководитель) is installed on this server, but its bot token is gone ($(lead_hermes_home)/.env): $(_lead_lost_token_text)"
            return 0
        fi
        log "Lead (Руководитель) skipped: intensive stage, its own bot (sudo bash install.sh --stage intensive)."
        return 0
    fi
    if _bot_clash lead "${LEAD_BOT_TOKEN:-$(_lead_env_token)}"; then
        die "Lead bot is the same bot as another agent -- give the Lead (Руководитель) its own bot (@BotFather) and re-run."
    fi
    step 12 "Installing Lead (Руководитель, Hermes on GPT, systemd: ${LEAD_UNIT})"
    local hh tmp unit_tmp p f rc=0
    hh=$(lead_hermes_home)
    _install_hermes_engine
    as_agent mkdir -p "$hh" "${hh}/plugins" || die "Could not create ${hh} as ${AGENT_USER}."
    as_agent chmod 0700 "$hh" || true
    [[ -f "$(_role_soul_template lead)" ]] || die "Template $(_role_soul_template lead) missing -- the installer copy is incomplete."
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    _role_soul_render lead "$tmp"
    _hermes_soul_addons lead "$hh" "$tmp"
    chmod 0644 "$tmp"
    _role_file_write "${hh}/SOUL.md" "$tmp" 600 || die "Could not write the Lead role ${hh}/SOUL.md."
    # the token on stdin, never argv; an empty one keeps the token already in the file
    as_agent python3 -c "$_AUDITOR_ENV_PY" "${hh}/.env" "$TG_USER_ID" "" <<<"$LEAD_BOT_TOKEN" || rc=$?
    [[ $rc -eq 3 ]] && warn "${hh}/.env is a symlink -- not written."
    [[ $rc -eq 0 ]] || die "Could not write ${hh}/.env."
    for p in "${ROLE_GPT_PLUGINS_REQUIRED[@]}"; do
        for f in "${HERMES_PLUGIN_FILES[@]}"; do
            [[ -s "${TEMPLATES_DIR}/hermes-plugins/${p}/${f}" ]] \
                || die "Template ${TEMPLATES_DIR}/hermes-plugins/${p}/${f} missing -- the installer copy is incomplete."
        done
    done
    for p in "${ROLE_GPT_PLUGINS[@]}"; do
        as_agent mkdir -p "${hh}/plugins/${p}" || die "Could not create ${hh}/plugins/${p}."
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _agent_write "$f" "${hh}/plugins/${p}/$(basename "$f")" 644 \
                || die "Could not write Lead plugin file ${hh}/plugins/${p}/$(basename "$f")."
        done
    done
    SE_MISSING=(); SE_DEGRADED=(); SE_PLUGIN_SKIP=" "
    LEAD_ENGINE_OK=1
    _role_hermes_config "$hh" || { warn "hermes config of ${hh} not set (model.provider / model.default)."; LEAD_ENGINE_OK=0; }
    if (( ${#SE_MISSING[@]} )); then
        # a required plugin (secretguard, the outbound secret barrier) is not on: hermes-lead is not enabled
        warn "Lead: ${SE_MISSING[*]} -- ${LEAD_UNIT} is not enabled until that is fixed (re-run the installer)."
        LEAD_ENGINE_OK=0
    fi
    SE_MISSING=(); SE_DEGRADED=()
    _hermes_role_extras lead "$hh"
    unit_tmp=$(mktemp)
    TMPFILES+=("$unit_tmp")
    render_template "${TEMPLATES_DIR}/${LEAD_UNIT}.service" "$unit_tmp" \
        USER "$AGENT_USER" HOME "$AGENT_HOME" HERMES_HOME "$hh" HERMES_BIN "$(auditor_hermes_bin)"
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${LEAD_UNIT}.service"
    LEAD_INSTALLED=1
    ok "Lead (Руководитель) installed: ${hh} (role SOUL.md, plugins ${ROLE_GPT_PLUGINS[*]}), unit ${LEAD_UNIT}"
}

# =============================================================================
# TEAM INSTALL: BOTH ENGINES FOR EVERY ENABLED ROLE (#2068, lib/agent-mode-switch.sh)
# =============================================================================
# The team switch moves every enabled role between its Claude and its GPT engine and refuses (rc 4) while one of a
# role's two unit files is missing. A TEAM install therefore also writes each enabled role's SECOND engine. It is
# never enabled or started here (the switch does that; enable_services leaves it alone):
#   main agent  channel-jarvis + hermes-gpt      Hermes home ~/.hermes-gpt,     role templates/gpt-only-SOUL.md
#   Coder       channel-coder  + hermes-coder    Hermes home ~/.hermes-coder,   role templates/coder-CLAUDE.md
#   Richard     claude-richard + hermes-richard  Hermes home ~/.hermes-richard, role templates/richard-DOCTOR.md
#   Auditor     hermes-auditor + claude-auditor  Claude channel on its own config dir ~/.claude-auditor, role
#               templates/auditor-SOUL.md, the kernel read-only restrictions of hermes-auditor (copied from its drop-in)
#   Lead        hermes-lead    + claude-lead     Claude channel on the owner's shared ~/.claude (its hooks), role
#               templates/lead-SOUL.md (Руководитель: GPT is its default engine, Claude the second); the role is
#               complete only with its primary engine fit to run too (Codex team r6 H-R6-5, _lead_primary_check)
# Each role's bot token is read from that role's existing secret source (the file its primary engine reads).
# Fail closed: a second engine's unit file is written only when every input of it is there (token, templates, the
# owner's login in that engine's home, the engine itself). Anything missing = no unit file for it (so the switch
# keeps refusing; a stale one from an earlier run is removed unless it runs), the role and the missing input are
# named in the output, in the final notes and in INSTALL_STATE_ROOT/dual-engine.status; the rest of the install goes on.
readonly SECOND_ENGINE_ROLES=(jarvis coder richard auditor lead)
DUAL_ENGINE_LINES=()      # one status line per role (status file, final notes)
DUAL_ENGINE_LOGINS=()     # the owner's login commands still to run
HERMES_ENGINE_OK=0
SE_MISSING=()
SE_PLUGIN_SKIP=" "        # optional Hermes plugins without a template in this role (not enabled)
SE_DEGRADED=()            # optional parts that did not come up (the role is still complete; named in the status)
SE_UNBLOCKED=()           # not-ready engines nothing could block the switch for (no marker, unit kept): install stops
_plugin_required() { local q; for q in "${ROLE_GPT_PLUGINS_REQUIRED[@]}"; do [[ "$q" == "$1" ]] && return 0; done; return 1; }

# dual_engine_wanted -- this run is a TEAM install: the default profile on a «Агент за вечер» server whose end state
# needs TEAM or more (azv_final_need: --tariff, intensive stage, Coder or Auditor). A plain course install has no
# receipt, so the switch could never run there: nothing is added.
dual_engine_wanted() {
    [[ "${PROFILE:-default}" == default ]] || return 1
    azv_server || return 1
    case "$(azv_final_need)" in TEAM|AGENCY) return 0 ;; esac
    return 1
}

second_engine_unit() {
    case "$1" in
        jarvis) printf '%s' "$MAIN_GPT_UNIT" ;;
        coder) printf '%s' "$CODER_GPT_UNIT" ;;
        richard) printf '%s' "$RICHARD_GPT_UNIT" ;;
        auditor) printf '%s' "$AUDITOR_CLAUDE_UNIT" ;;
        lead) printf '%s' "$LEAD_CLAUDE_UNIT" ;;
    esac
}
# role_hermes_home <role> -- ~/.hermes-gpt, ~/.hermes-coder, ~/.hermes-richard (~/.hermes is the Auditor's)
role_hermes_home() { printf '%s/.%s' "$AGENT_HOME" "$(second_engine_unit "$1")"; }
auditor_claude_dir() { printf '%s/.claude-auditor' "$AGENT_HOME"; }
# role_claude_dir <role> -- the Claude config dir of a role whose Claude engine is its second: the Auditor's own
# ~/.claude-auditor (read-only engine, own login); the lead uses the shared ~/.claude like Jarvis and Coder, so the
# user-level hooks of setup_agent_hooks (block-dangerous, protect-files, owner gate ...) and the owner's one Claude
# login apply to it too (review of r6: an own config dir would run it without those hooks)
role_claude_dir() {
    case "$1" in
        auditor) auditor_claude_dir ;;
        *) printf '%s/.claude' "$AGENT_HOME" ;;
    esac
}

# _second_engine_role_on <role> -- the role is enabled in this install, so the switch moves it: the main agent
# always; Coder and Auditor when installed by this run; Richard when he has a token (enable_services enables him
# only then; installed without one he is skipped by the switch too).
_second_engine_role_on() {
    case "$1" in
        jarvis) role_selected jarvis ;;
        coder) [[ "$CODER_INSTALLED" == 1 ]] ;;
        richard) [[ "$RICHARD_SKIPPED" != 1 && -n "$RICHARD_BOT_TOKEN" ]] ;;
        auditor) [[ "$AUDITOR_INSTALLED" == 1 ]] ;;
        # the lead: installed by this run, or installed before and its token lost (H-R6-6: incomplete, not skipped)
        lead) [[ "$LEAD_INSTALLED" == 1 || "$LEAD_PRESENT" == 1 ]] ;;
        *) return 1 ;;
    esac
}

# _role_token_src <role> -- the one place the role's bot token lives (what its primary engine reads)
_role_token_src() {
    case "$1" in
        jarvis) printf '%s/channel.env' "$JARVIS_ENV_DIR" ;;
        coder) printf '%s/channel.env' "$CODER_ENV_DIR" ;;
        richard) printf '%s/.env' "$RICHARD_HOME" ;;
        auditor) printf '%s/.env' "$(auditor_hermes_home)" ;;
        lead) printf '%s/.env' "$(lead_hermes_home)" ;;
    esac
}
# _role_token <role> -- that token, for the caller to pass on stdin (never argv, never printed). The channel.env
# files are root's (root:agent 0640 in a root dir); Richard's .env and ~/.hermes/.env lie in dirs the agent owns:
# read BY the agent user, a symlink there is not followed.
_role_token() {
    local f
    f=$(_role_token_src "$1")
    case "$1" in
        jarvis|coder) _env_token "$f" ;;
        *) as_agent bash -c '[[ -f "$1" && ! -L "$1" ]] && sed -n "s/^[[:space:]]*TELEGRAM_BOT_TOKEN=//p" -- "$1"' _ "$f" 2>/dev/null \
               | tail -n 1 | tr -d '"'"'"'[:space:]' ;;
    esac
}

# _role_token_check <role> <token> -- rc 0 = a token of the bot format; else the missing input is recorded (the
# source is the agent's to edit: a malformed value must never reach _write_channel_env, which dies on it).
_role_token_check() {
    if [[ -z "$2" ]]; then
        SE_MISSING+=("bot token (TELEGRAM_BOT_TOKEN in $(_role_token_src "$1"))")
        return 1
    fi
    if ! validate_tg_token "$2"; then
        SE_MISSING+=("bot token (TELEGRAM_BOT_TOKEN in $(_role_token_src "$1") is not in the bot token format)")
        return 1
    fi
}

# _hermes_at <hermes_home> <args...> -- the pinned Hermes CLI as the agent user, on that home.
_hermes_at() {
    local hh=$1
    shift
    as_agent env HERMES_HOME="$hh" "$(auditor_hermes_bin)" "$@"
}
# _hermes_logged_in_at <hermes_home> -- the owner's ChatGPT (openai-codex) login is in that home's credential pool:
# auth.json is exactly ONE JSON document (jq -s: with several documents plain `jq -e` would let the last one decide,
# Codex team r4 M-R4-1), an object, and the pool holds at least one entry (an object) with an access_token or
# refresh_token string that has a non-blank character (Codex team r3 M2: an entry with only an id, an empty or blank
# token or a broken file is no login).
# Read BY the agent user; jq prints nothing (rc only), so no secret reaches the output.
_hermes_logged_in_at() {
    as_agent jq -e -s '
        def tok: type == "string" and test("\\S");
        length == 1 and (.[0] | type == "object"
            and (.credential_pool | type) == "object"
            and ((.credential_pool["openai-codex"] // []) | type) == "array"
            and ([(.credential_pool["openai-codex"] // [])[]
                  | select(type == "object")
                  | select((.access_token | tok) or (.refresh_token | tok))] | length > 0))' \
        "$1/auth.json" >/dev/null 2>&1
}
# _claude_logged_in_at <claude_config_dir> -- a usable Claude login there: .credentials.json is exactly ONE JSON
# document, an object with claudeAiOauth.accessToken and claudeAiOauth.refreshToken strings that have a non-blank
# character (the format Claude Code writes; the refresh token is what keeps the login alive, see agents-guard.py
# cred_has_refresh). Codex team r3 M2 / r4 M-R4-1: `{}`, a broken file, several documents or a missing / blank token
# is no login. Read BY the agent user, rc only.
_claude_logged_in_at() {
    as_agent jq -e -s '
        def tok: type == "string" and test("\\S");
        length == 1 and (.[0] | type == "object" and (.claudeAiOauth | type) == "object"
            and (.claudeAiOauth.accessToken | tok) and (.claudeAiOauth.refreshToken | tok))' \
        "$1/.credentials.json" >/dev/null 2>&1
}
# claude_token_env_file -- the role's closed env file with a long-lived Claude token (CLAUDE_CODE_OAUTH_TOKEN=...,
# made by `claude setup-token`): the other accepted Claude login (#2068). The unit only names it
# (Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=); channel-start.sh, running AS the role, checks and reads it at every
# start. Never EnvironmentFile=: systemd reads that as root, so a role could point it at a root-only file (Codex r1).
claude_token_env_file() { printf '%s/.secrets/claude-oauth.env' "$AGENT_HOME"; }
# The check of that file, run BY the agent user (argv: path, uid of the role user). rc 0 only when: its dir is a real
# dir (no symlink), owned by the role user or root, not group- or world-writable; the file is opened without
# following a symlink, is a regular file owned by the role user with mode 600 or stricter (no x, nothing for
# group / other); and the LAST CLAUDE_CODE_OAUTH_TOKEN= assignment (systemd: the last one wins) has a non-blank value
# once one pair of quotes is removed. Prints nothing: the value never leaves this process.
_CLAUDE_TOKEN_ENV_PY=$(cat <<'PY'
import os, re, stat, sys
path, uid = sys.argv[1], int(sys.argv[2])
try:
    ds = os.lstat(os.path.dirname(path))
    if not stat.S_ISDIR(ds.st_mode) or ds.st_uid not in (uid, 0) or ds.st_mode & 0o022:
        sys.exit(1)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
except OSError:
    sys.exit(1)
with os.fdopen(fd, "rb") as fh:
    st = os.fstat(fh.fileno())
    if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o177:
        sys.exit(1)
    data = fh.read(1 << 16)
try:
    text = data.decode("utf-8")
except UnicodeDecodeError:
    sys.exit(1)
val = None
for line in text.splitlines():
    m = re.match(r"\s*CLAUDE_CODE_OAUTH_TOKEN\s*=(.*)$", line)
    if m:
        val = m.group(1).strip()
if val and len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
    val = val[1:-1]
sys.exit(0 if val is not None and re.search(r"\S", val) else 1)
PY
)
# _claude_token_env_ok [file] -- rc 0 = a usable token login in the role's closed env file (see above). Read BY the
# agent user (isolated mode: no module from its home dir is imported), rc only; an unknown role user = no login.
_claude_token_env_ok() {
    local uid
    uid=$(id -u "$AGENT_USER" 2>/dev/null) && [[ "$uid" =~ ^[0-9]+$ ]] || return 1
    as_agent python3 -I -c "$_CLAUDE_TOKEN_ENV_PY" "${1:-$(claude_token_env_file)}" "$uid" >/dev/null 2>&1
}
# _unit_add_envfile <unit file> <env file> -- names the token file for channel-start.sh: one
# Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=<file> line right after the unit's first EnvironmentFile= (the channel.env).
# The file itself is read by the role at start, never by systemd as root. rc 1 when the line is not in the result.
_unit_add_envfile() {
    local u=$1 ef=$2 t
    t=$(mktemp) || return 1
    TMPFILES+=("$t")
    EF="$ef" awk '{ print } !done && /^EnvironmentFile=/ { print "Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=" ENVIRON["EF"]; done = 1 }' "$u" >"$t" \
        && cat -- "$t" >"$u" && grep -qxF -- "Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=${ef}" "$u"
}
# _first_engine_creds -- the shared Claude login file of the FIRST Claude engines (Jarvis, Coder, Richard).
_first_engine_creds() { printf '%s/.claude/.credentials.json' "$AGENT_HOME"; }
# _first_engine_login_ok -- the first Claude engines can log in: the shared .credentials.json is there, else the role's
# closed token file passes _claude_token_env_ok (#2068 defect C). rc only; the token value is never read here.
_first_engine_login_ok() { [[ -f "$(_first_engine_creds)" ]] || _claude_token_env_ok; }
# _first_engine_unit_token <rendered unit file> -- a first-engine unit: when there is no .credentials.json but the
# token file is usable, name it (Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE= via _unit_add_envfile, never
# EnvironmentFile=; channel-start.sh / richard_launch.py read it as the role). Otherwise the unit stays as it was.
# rc 1 = the line was due and is not in the unit.
_first_engine_unit_token() {
    [[ -f "$(_first_engine_creds)" ]] && return 0
    _claude_token_env_ok || return 0
    _unit_add_envfile "$1" "$(claude_token_env_file)"
}
# _team_gpt_start -- #2068 H1: a TEAM install with a role selection (--roles) on a server with no Claude login at all:
# neither a usable shared ~/.claude/.credentials.json (_claude_logged_in_at) nor the closed token file
# (_claude_token_env_ok). The first client's case (ChatGPT only, no Claude subscription). Then the team starts in GPT
# mode: enable_services enables every chosen role's GPT engine instead of its Claude one and records mode gpt, and a
# missing Claude login of a role whose second engine is Claude (lead, auditor) does not keep that engine from being
# installed and stamped ready (installed, not required: agent-mode-switch.sh refuses `mode claude` until a login is
# there). Without a selection, or with a Claude login, nothing changes. rc only.
_team_gpt_start() {
    [[ -n "$TEAM_ROLES_SEL" ]] || return 1
    dual_engine_wanted || return 1
    ! _claude_logged_in_at "$(role_claude_dir lead)" && ! _claude_token_env_ok
}
_hermes_login_cmd() {
    printf "sudo -u %s -H bash -lc 'HERMES_HOME=%s %s auth add openai-codex --type oauth --no-browser'" \
        "$AGENT_USER" "$1" "$(auditor_hermes_bin)"
}
_claude_login_cmd() {   # [claude config dir] (default: the Auditor's)
    printf "sudo -u %s -H bash -lc 'CLAUDE_CONFIG_DIR=%s claude auth login'" "$AGENT_USER" "${1:-$(auditor_claude_dir)}"
}

_role_soul_template() {
    case "$1" in
        jarvis) printf '%s/gpt-only-SOUL.md' "$TEMPLATES_DIR" ;;
        coder) printf '%s/coder-CLAUDE.md' "$TEMPLATES_DIR" ;;
        richard) printf '%s/richard-DOCTOR.md' "$TEMPLATES_DIR" ;;
        auditor) printf '%s/auditor-SOUL.md' "$TEMPLATES_DIR" ;;
        lead) printf '%s/lead-SOUL.md' "$TEMPLATES_DIR" ;;
    esac
}
# _role_soul_render <role> <dst> -- the role's own text, filled exactly as for its primary engine
_role_soul_render() {
    case "$1" in
        jarvis) render_template "$(_role_soul_template jarvis)" "$2" \
                    USER_NAME "${OPERATOR_NAME:-владелец}" TIMEZONE "${OPERATOR_TIMEZONE:-Europe/Moscow}" ;;
        coder) render_template "$(_role_soul_template coder)" "$2" \
                    USER_NAME "$OPERATOR_NAME" LANGUAGE "$OPERATOR_LANGUAGE" TIMEZONE "$OPERATOR_TIMEZONE" \
                    USER "$AGENT_USER" CONFIG_ROOT "$CONFIG_ROOT" AGENT_NAME "$MAIN_AGENT_NAME" DOCTOR_NAME "$DOCTOR_NAME" ;;
        richard) render_doctor_role "$2" ;;
        auditor|lead) render_template "$(_role_soul_template "$1")" "$2" \
                    USER_NAME "${OPERATOR_NAME:-владелец}" TIMEZONE "${OPERATOR_TIMEZONE:-Europe/Moscow}" \
                    AGENT_NAME "$MAIN_AGENT_NAME" DOCTOR_NAME "$DOCTOR_NAME" \
                    MAIN_HANDOFF "$(_doctor_main_agent handoff)" MAIN_SKILLS "$(_doctor_main_agent skills)"
                [[ "$1" != lead ]] || _role_set_filter "$2" ;;
    esac
}

# _role_on_here <role> -- the role is part of THIS install (#2068 G4): chosen (role_selected) and, for the Coder and
# the Auditor, installed by this run (CODER_INSTALLED / AUDITOR_INSTALLED: install_lead runs after both). Jarvis is
# installed whenever chosen; the doctor is in every build.
_role_on_here() {
    role_selected "$1" || return 1
    case "$1" in
        coder) [[ "${CODER_INSTALLED:-0}" == 1 ]] ;;
        auditor) [[ "${AUDITOR_INSTALLED:-0}" == 1 ]] ;;
        *) return 0 ;;
    esac
}

# _role_set_filter <file> -- the role set of THIS install in a rendered role text (#2068 G4, templates/lead-SOUL.md):
# a line starting with {{?cond}} stays (without the marker) only when cond holds; cond = term[+term...], a term is
# jarvis | coder | auditor | exec (an executor: jarvis or coder), "!" before a term negates it.
_role_set_filter() {
    local on="" r
    for r in jarvis coder auditor; do _role_on_here "$r" && on+="${r},"; done
    [[ ",${on}" == *,jarvis,* || ",${on}" == *,coder,* ]] && on+="exec,"
    python3 - "$1" "$on" <<'PY'
import re, sys, pathlib
path, on = pathlib.Path(sys.argv[1]), set(filter(None, sys.argv[2].split(",")))
mark = re.compile(r"^\{\{\?([!a-z+]+)\}\}")
out = []
for line in path.read_text(encoding="utf-8").splitlines(keepends=True):
    m = mark.match(line)
    if m:
        terms = m.group(1).split("+")
        if not all((t[1:] not in on) if t.startswith("!") else (t in on) for t in terms):
            continue
        line = line[m.end():]
    out.append(line)
path.write_text("".join(out), encoding="utf-8")
PY
}

# =============================================================================
# GPT PATH PARITY (#2068 G2, G3, G6, G7): what our live Claude agents have, in every Hermes role home
# =============================================================================
# _hermes_role_extras <role> <hermes home> -- run for every Hermes role the installer writes (install_lead,
# _second_engine_hermes, install_auditor), BY the agent user, after its SOUL.md and config:
#   G6  AGENTS.md (the team rules, compressed; owner edits kept like SOUL.md) and handoff.md / decisions.md (seeded
#       once, never overwritten: the agent keeps them); not for the read-only Auditor;
#   G3  the main agent (lead; jarvis when it is the main role): skill meta/onboarding and ~/business (700);
#   G7  plugin continuity (a new session starts from handoff.md), copied and enabled; optional, degrades; not for
#       the Auditor;
#   G2  skills by role (lib/hermes-skills-archive.py: first pass now if the engine already seeded its skills, else
#       the hourly cron <user>-hermes-skills does it), the role written to .neurootdel-role for that cron.
# Nothing here blocks the role: a part that fails is named in a warning.
HERMES_SKILLS_CRON_DONE=0
_hermes_wants_onboarding() {
    case "$1" in
        lead) return 0 ;;
        jarvis) [[ "$(_team_main_role)" == jarvis ]] ;;
        *) return 1 ;;
    esac
}
_hermes_soul_addons() {   # <role> <hermes home> <rendered SOUL.md>: the Hermes-only sections appended
    local role=$1 hh=$2 out=$3 t
    t=$(mktemp); TMPFILES+=("$t")
    render_template "${TEMPLATES_DIR}/hermes-soul-rules.md" "$t" HERMES_HOME "$hh" LIB "$GUARD_LIB_DIR" ROLE "$role"
    cat "$t" >>"$out"
    if _hermes_wants_onboarding "$role"; then
        cat "${TEMPLATES_DIR}/hermes-soul-onboarding.md" >>"$out"
    fi
}
_hermes_role_extras() {
    local role=$1 hh=$2 t f p
    t=$(mktemp); TMPFILES+=("$t")
    printf '%s\n' "$role" >"$t"
    _agent_write "$t" "${hh}/.neurootdel-role" 644 || warn "${hh}/.neurootdel-role not written: its skills are not sorted by role."
    # G6 (not the Auditor: it checks and never writes, its plugin readonly refuses file writes; its memory is kept
    # by its own session reset and nightly flush, hermes-auditor-reset.sh)
    if [[ "$role" != auditor ]]; then
        render_template "${TEMPLATES_DIR}/hermes-AGENTS.md" "$t" HERMES_HOME "$hh"
        _role_file_write "${hh}/AGENTS.md" "$t" 644 || warn "${hh}/AGENTS.md (team rules) not written."
        for f in handoff decisions; do
            _agent_write "${TEMPLATES_DIR}/hermes-${f}.md" "${hh}/${f}.md" 600 1 || warn "${hh}/${f}.md not written."
        done
    fi
    # G3
    if _hermes_wants_onboarding "$role"; then
        if as_agent mkdir -p "${hh}/skills/meta/onboarding/references"; then
            _role_file_write "${hh}/skills/meta/onboarding/SKILL.md" "${TEMPLATES_DIR}/hermes-skills/onboarding/SKILL.md" 644 \
                || warn "${hh}/skills/meta/onboarding/SKILL.md not written: no onboarding for ${role}."
            # the brief bank of the Claude skill (skills/onboarding), kept byte-identical in templates/ for the SOLO GPT build
            _role_file_write "${hh}/skills/meta/onboarding/references/brief-bank.md" \
                "${TEMPLATES_DIR}/hermes-skills/onboarding/references/brief-bank.md" 644 \
                || warn "${hh}/skills/meta/onboarding/references/brief-bank.md not written: onboarding of ${role} has no brief bank."
        else
            warn "${hh}/skills/meta/onboarding not created: no onboarding for ${role}."
        fi
        SE_TREE_ERR=""
        _agent_mkdirs 0700 "${AGENT_HOME}/business" || warn "${AGENT_HOME}/business not created (${SE_TREE_ERR})."
    fi
    # G7 (not the Auditor, as G6)
    p=continuity
    if [[ "$role" != auditor ]] && as_agent mkdir -p "${hh}/plugins/${p}"; then
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _agent_write "$f" "${hh}/plugins/${p}/$(basename "$f")" 644 || warn "${hh}/plugins/${p}/$(basename "$f") not written."
        done
        _hermes_at "$hh" plugins enable "$p" --no-allow-tool-override >/dev/null 2>&1 \
            || warn "Plugin ${p} not enabled in ${hh} (a new session will not start from handoff.md) -- run: sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=${hh} $(auditor_hermes_bin) plugins enable ${p}'"
    fi
    # G2
    as_agent python3 -I - --home "$hh" --role "$role" <"${INSTALLER_ROOT}/lib/hermes-skills-archive.py" >/dev/null \
        || warn "Skills of ${hh} not sorted by role now (the hourly cron tries again)."
    if (( ! HERMES_SKILLS_CRON_DONE )); then
        install_hermes_skills_cron && HERMES_SKILLS_CRON_DONE=1 \
            || warn "Cron ${AGENT_USER}-hermes-skills not written: skills seeded after the install stay active."
    fi
}

# install_hermes_skills_cron -- hourly, as the agent user: the first archive pass of every Hermes role home (the
# engine seeds its bundled skills at the first gateway start, after the install). A home already sorted is a no-op.
install_hermes_skills_cron() {
    _install_cron_file "${AGENT_USER}-hermes-skills" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: skills by role in every Hermes home (hermes-skills-archive.py, #2068 G2):
# the first pass after the engine seeded its skills; later runs only refresh the index skill. Quiet.
# Log: <hermes home>/skills-archive/archive.log ; remove this file to stop.
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
23 * * * * ${AGENT_USER} /usr/bin/python3 -I ${GUARD_LIB_DIR}/hermes-skills-archive.py --scan ${AGENT_HOME} >/dev/null 2>&1
CRON
)"
}

# _role_file_write <dst> <rendered> [mode] -- a role file of a second engine, BY the agent user. The installer keeps
# the text it wrote last as <dst>.installed: unchanged since then = replaced by the new text; edited by the owner =
# kept, the new text goes beside it as <dst>.new-install; a file the installer never wrote (an engine default) =
# kept once as <dst>.bak-install and replaced. A symlink = nothing written, rc 1.
_role_file_write() {
    local dst=$1 src=$2 mode=${3:-600}
    if as_agent test -L "$dst" || as_agent test -L "${dst}.installed"; then
        warn "${dst} is a symlink -- role not written."
        return 1
    fi
    if as_agent test -e "$dst"; then
        if as_agent cmp -s - "$dst" <"$src"; then
            _agent_write "$src" "${dst}.installed" "$mode"
            return
        fi
        if as_agent test -e "${dst}.installed"; then
            if ! as_agent cmp -s -- "${dst}.installed" "$dst"; then
                _agent_write "$src" "${dst}.new-install" "$mode" || return 1
                warn "${dst} kept as you edited it; the installer's version is in ${dst}.new-install."
                return 0
            fi
        else
            as_agent cp -p --no-clobber -- "$dst" "${dst}.bak-install" || return 1
        fi
    fi
    _agent_write "$src" "$dst" "$mode" && _agent_write "$src" "${dst}.installed" "$mode"
}

# _gpt_old_default <output of `hermes config get model.default`> -- it names a default of an earlier installer
# (GPT_MODEL_OLD_DEFAULTS) as a whole word. rc only.
_gpt_old_default() {
    local w o
    for w in ${1//[=:\"\'\`,]/ }; do
        for o in "${GPT_MODEL_OLD_DEFAULTS[@]}"; do [[ "$w" == "$o" ]] && return 0; done
    done
    return 1
}

# _role_hermes_config <hermes_home> -- provider openai-codex, a GPT model (NEUROOTDEL_GPT_MODEL or the default, set
# on the first install or when given; one the owner picked later stays), no interim messages, plugins on.
# Codex team r3 M3: a required plugin (ROLE_GPT_PLUGINS_REQUIRED: secretguard, the outbound secret barrier) that
# cannot be enabled goes into SE_MISSING (role incomplete); the others (factcheck: a quality aid that checks numbers
# in replies, no security barrier) may degrade: named in SE_DEGRADED, the status line and a warning.
_role_hermes_config() {
    local hh=$1 model cur p
    model="$(env_value GPT_MODEL)"
    if [[ -n "$model" && ! "$model" =~ ^gpt-[0-9][A-Za-z0-9._-]{0,48}$ ]]; then
        warn "NEUROOTDEL_GPT_MODEL '${model}' is not a GPT model id (gpt-*) -- not used."
        model=""
    fi
    cur=$(_hermes_at "$hh" config get model.provider 2>/dev/null || true)
    if [[ "$cur" != *openai-codex* ]]; then
        _hermes_at "$hh" config set model.provider openai-codex >/dev/null || return 1
        model="${model:-$GPT_MODEL_DEFAULT}"
    elif [[ -z "$model" ]] && _gpt_old_default "$(_hermes_at "$hh" config get model.default 2>/dev/null || true)"; then
        model=$GPT_MODEL_DEFAULT   # G1: a default an earlier installer set moves to today's
    fi
    if [[ -n "$model" ]]; then
        _hermes_at "$hh" config set model.default "$model" >/dev/null || return 1
    fi
    _hermes_at "$hh" config set display.platforms.telegram.interim_assistant_messages false >/dev/null \
        || warn "hermes config set display.platforms.telegram.interim_assistant_messages failed in ${hh}."
    for p in "${ROLE_GPT_PLUGINS[@]}"; do
        [[ "$SE_PLUGIN_SKIP" != *" ${p} "* ]] || continue   # its template is missing (already named, degraded)
        _hermes_at "$hh" plugins enable "$p" --no-allow-tool-override >/dev/null 2>&1 && continue
        if _plugin_required "$p"; then
            SE_MISSING+=("plugin ${p} enabled in ${hh} (hermes plugins enable ${p} failed)")
        else
            SE_DEGRADED+=("plugin ${p} not enabled")
            warn "Plugin ${p} not enabled in ${hh} (the engine runs without it) -- run: sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=${hh} $(auditor_hermes_bin) plugins enable ${p}'"
        fi
    done
}

# _second_engine_hermes <role> -- the GPT engine of jarvis / coder / richard: its own Hermes home (SOUL.md from the
# role's template, .env with the role's bot token and the owner, plugins, config) and, only when nothing is missing,
# its unit. Missing inputs go into SE_MISSING; the home is still prepared as far as it can be (the owner logs in there).
_second_engine_hermes() {
    local role=$1 unit hh tpl soul_tpl tok p f tmp rc tbad
    unit=$(second_engine_unit "$role")
    hh=$(role_hermes_home "$role")
    tpl="${TEMPLATES_DIR}/${unit}.service"
    soul_tpl=$(_role_soul_template "$role")
    [[ -f "$tpl" ]] || SE_MISSING+=("template ${tpl}")
    [[ -f "$soul_tpl" ]] || SE_MISSING+=("template ${soul_tpl}")
    tok=$(_role_token "$role") || tok=""   # an absent or unreadable source = no token (errexit-safe)
    _role_token_check "$role" "$tok" || tok=""
    if [[ "$HERMES_ENGINE_OK" != 1 ]]; then
        SE_MISSING+=("Hermes engine ($(auditor_hermes_bin))")
        return 0
    fi
    if ! as_agent mkdir -p "$hh" "${hh}/plugins"; then
        SE_MISSING+=("Hermes home ${hh} (cannot create)")
        return 0
    fi
    as_agent chmod 0700 "$hh" || true
    if [[ -f "$soul_tpl" ]]; then
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        _role_soul_render "$role" "$tmp"
        _hermes_soul_addons "$role" "$hh" "$tmp"
        chmod 0644 "$tmp"
        _role_file_write "${hh}/SOUL.md" "$tmp" 600 || SE_MISSING+=("role file ${hh}/SOUL.md (not written)")
    fi
    # the token on stdin, never argv; no api_server (empty port): the Auditor's bridge owns 8642
    rc=0
    as_agent python3 -c "$_AUDITOR_ENV_PY" "${hh}/.env" "$TG_USER_ID" "" <<<"$tok" || rc=$?
    [[ $rc -eq 3 ]] && warn "${hh}/.env is a symlink -- not written."
    [[ $rc -eq 0 ]] || SE_MISSING+=("${hh}/.env (not written)")
    SE_PLUGIN_SKIP=" "
    for p in "${ROLE_GPT_PLUGINS[@]}"; do
        # Codex team r3 M3: the template must carry the plugin's files (an empty dir passed before); a required
        # plugin without them = incomplete, another one degrades (not copied, not enabled, named)
        tbad=""
        for f in "${HERMES_PLUGIN_FILES[@]}"; do
            [[ -f "${TEMPLATES_DIR}/hermes-plugins/${p}/${f}" && -s "${TEMPLATES_DIR}/hermes-plugins/${p}/${f}" ]] \
                || tbad+="${TEMPLATES_DIR}/hermes-plugins/${p}/${f} "
        done
        if [[ -n "$tbad" ]]; then
            if _plugin_required "$p"; then
                SE_MISSING+=("template ${tbad% }")
            else
                SE_DEGRADED+=("plugin ${p} template missing")
                SE_PLUGIN_SKIP+="${p} "
                warn "Plugin ${p}: template files missing (${tbad% }) -- ${hh} runs without it."
            fi
            continue
        fi
        as_agent mkdir -p "${hh}/plugins/${p}" || { SE_MISSING+=("plugin dir ${hh}/plugins/${p}"); continue; }
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _agent_write "$f" "${hh}/plugins/${p}/$(basename "$f")" 644 \
                || SE_MISSING+=("plugin file ${hh}/plugins/${p}/$(basename "$f")")
        done
    done
    _role_hermes_config "$hh" || SE_MISSING+=("Hermes config ${hh}/config.yaml (model.provider / model.default not set)")
    _hermes_role_extras "$role" "$hh"
    _hermes_logged_in_at "$hh" || {
        SE_MISSING+=("ChatGPT login (openai-codex in ${hh}/auth.json)")
        DUAL_ENGINE_LOGINS+=("${role}: $(_hermes_login_cmd "$hh")")
    }
    (( ${#SE_MISSING[@]} == 0 )) || return 0
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    render_template "$tpl" "$tmp" USER "$AGENT_USER" HOME "$AGENT_HOME" HERMES_HOME "$hh" HERMES_BIN "$(auditor_hermes_bin)"
    _se_tag_unit "$tmp" || { SE_MISSING+=("unit file ${unit}.service (ready-stamp tag not written)"); return 0; }
    install -m 0644 -o root -g root "$tmp" "/etc/systemd/system/${unit}.service" \
        || SE_MISSING+=("unit file ${unit}.service (not written)")
}

# _agent_mkdirs <mode> <dir>... -- dirs inside AGENT_HOME, created and chmod-ed BY the agent user (Codex team r3 C1:
# root never creates, re-owns or chmods anything along a path the agent controls, so a link planted there reaches
# only what the agent itself may touch). Every component below AGENT_HOME must be a real dir: a symlink, a non-dir
# or a failed mkdir / chmod = rc 1, the path and the reason in SE_TREE_ERR. <mode> goes on each named dir.
SE_TREE_ERR=""
_agent_mkdirs() {
    local mode=$1 d p c
    local -a comps
    shift
    for d in "$@"; do
        if [[ "$d" != "$AGENT_HOME"/* || "${d}/" == */../* || "${d}/" == */./* ]]; then
            SE_TREE_ERR="$d (not a plain path inside ${AGENT_HOME})"
            return 1
        fi
        p=$AGENT_HOME
        IFS=/ read -r -a comps <<<"${d#"$AGENT_HOME"/}"
        for c in "${comps[@]}"; do
            [[ -n "$c" ]] || continue
            p+="/$c"
            if as_agent test -L "$p"; then SE_TREE_ERR="$p (a symlink)"; return 1; fi
            if ! as_agent test -d "$p"; then
                if as_agent test -e "$p" || ! as_agent mkdir -- "$p"; then
                    SE_TREE_ERR="$p (not a dir and cannot be created by ${AGENT_USER})"
                    return 1
                fi
            fi
        done
        as_agent chmod "$mode" -- "$d" || { SE_TREE_ERR="$d (chmod ${mode} by ${AGENT_USER} failed)"; return 1; }
    done
}

# _agent_edit <file> <mode> <fn> [args...] -- runs `<fn> <copy> [args...]` on a root-private copy of a file in the
# agent's tree (read BY the agent user; no file = no copy) and writes the result back BY the agent user
# (_agent_write: never through a symlink). Codex team r3 C1: root itself neither reads nor writes there. Mode: the
# existing file's, else <mode>. A symlink or something other than a regular file = left as it is, rc 1; else the rc
# of <fn> (an unchanged copy is not written back).
_agent_edit() {
    local file=$1 mode=$2 fn=$3 dir w rc=0 m
    shift 3
    if as_agent test -L "$file" || { as_agent test -e "$file" && ! as_agent test -f "$file"; }; then
        warn "${file} is a symlink or not a regular file -- left as it is."
        return 1
    fi
    # Codex team r4 M-R4-2: this runs under `|| SE_MISSING+=(...)`, where set -e does not stop it: a failed or empty
    # mktemp would turn every path below into one under / (written by root); each step is checked instead
    dir=$(mktemp -d) || { warn "No temp dir for ${file} -- left as it is."; return 1; }
    [[ -n "$dir" && "$dir" == /* && -d "$dir" && ! -L "$dir" ]] || { warn "No temp dir for ${file} -- left as it is."; return 1; }
    TMPDIRS+=("$dir")
    w="${dir}/$(basename "$file")"
    if as_agent test -e "$file"; then
        as_agent cat -- "$file" >"${dir}/.orig" || { warn "${file} unreadable -- left as it is."; return 1; }
        cp -- "${dir}/.orig" "$w" || { warn "No working copy of ${file} -- left as it is."; return 1; }
        m=$(as_agent stat -c %a -- "$file" 2>/dev/null) && [[ "$m" =~ ^[0-7]{3,4}$ ]] && mode=$m
    fi
    "$fn" "$w" "$@" || rc=$?
    (( rc == 0 )) || return "$rc"
    [[ -f "$w" ]] || return 0
    if [[ -f "${dir}/.orig" ]] && cmp -s -- "${dir}/.orig" "$w"; then return 0; fi
    # the helper's backup of the first change (<file>.bak-install) goes beside the file too, never over an older one
    if [[ -f "${w}.bak-install" ]]; then
        _agent_write "${w}.bak-install" "${file}.bak-install" "$mode" 1 || true
    fi
    _agent_write "$w" "$file" "$mode"
}

# _unit_confirmed_off <unit> -- systemd CONFIRMS the unit neither runs nor starts at boot: ActiveState inactive /
# failed and (LoadState not-found, or loaded with UnitFileState disabled), whether or not its file is here (a loaded
# unit keeps running after its file went). `systemctl show` must answer (rc 0); an answer without LoadState is read
# from the plain queries, strictly (is-active inactive / failed, is-enabled disabled / not-found; an empty answer is
# no confirmation). Anything else (no answer, an error, enabled, running, masked, static, ...) = rc 1.
# Codex team r3 H1 / M1. UNIT_STATE_TXT = what systemd said, for the message.
UNIT_STATE_TXT=""
_unit_confirmed_off() {
    local u=$1 out ls as fs en act
    UNIT_STATE_TXT="no answer from systemctl"
    out=$(systemctl show --property=LoadState,ActiveState,UnitFileState "$u" 2>/dev/null) || return 1
    ls=$(sed -n 's/^LoadState=//p' <<<"$out" | head -n 1)
    as=$(sed -n 's/^ActiveState=//p' <<<"$out" | head -n 1)
    fs=$(sed -n 's/^UnitFileState=//p' <<<"$out" | head -n 1)
    if [[ -n "$ls" ]]; then
        UNIT_STATE_TXT=$(printf 'LoadState=%s ActiveState=%s UnitFileState=%s' "$ls" "${as:-?}" "${fs:-?}" | tr -cd 'A-Za-z0-9=._ -' | head -c 160)
        [[ "$as" == inactive || "$as" == failed ]] || return 1
        [[ ( "$ls" == not-found && ( -z "$fs" || "$fs" == disabled ) ) || ( "$ls" == loaded && "$fs" == disabled ) ]]
        return
    fi
    en=$(systemctl is-enabled "$u" 2>/dev/null || true); en=${en%%$'\n'*}
    act=$(systemctl is-active "$u" 2>/dev/null || true); act=${act%%$'\n'*}
    UNIT_STATE_TXT=$(printf 'is-enabled=%s is-active=%s' "${en:-none}" "${act:-none}" | tr -cd 'A-Za-z0-9=._ -' | head -c 160)
    [[ "$act" == inactive || "$act" == failed ]] || return 1
    [[ "$en" == disabled || "$en" == not-found ]]
}

# Not-ready markers (Codex team r3 H3): <dir of the mode file>/engine-not-ready/<unit>, root's (dir 0755, file 0644;
# role, unit and what is missing, never a secret). Set before a role's second engine is prepared, removed only once
# that engine is complete; lib/agent-mode-switch.sh refuses (rc 4) while a marker of any engine of its team is there,
# whether or not the unit file was kept (a running engine keeps its unit).
_engine_marker_dir() { printf '%s/engine-not-ready' "$(dirname -- "${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}")"; }
_engine_mark_not_ready() {   # <unit> <text>
    local d tmp
    d=$(_engine_marker_dir)
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    printf '%s\n' "$2" >"$tmp"
    install -d -m 0755 -o root -g root "$(dirname -- "$d")" "$d" 2>/dev/null \
        && install -m 0644 -o root -g root "$tmp" "${d}/${1}" 2>/dev/null
}
# cleared = gone afterwards (a failed rm, or one that left the name there, is rc 1)
_engine_clear_not_ready() {
    local f
    f="$(_engine_marker_dir)/${1}"
    rm -f -- "$f" 2>/dev/null || true
    [[ ! -e "$f" && ! -L "$f" ]]
}
# Ready stamps (Codex team r4 H-R4-2: a positive confirmation the switch checks, so a marker that cannot be written
# does not leave a switchable pair): <dir of the mode file>/engine-ready/<unit>, root's (0644, the status line, no
# secret), written only once a role's second engine is complete, removed before it is prepared again. Every second
# engine unit this installer writes carries SE_READY_TAG as its first line; lib/agent-mode-switch.sh refuses (rc 4)
# a tagged unit without its stamp. A unit without the tag (written before the stamp existed) keeps the marker-only
# rule there, and install_second_engines stops the install when such a unit stays while its marker cannot be written.
readonly SE_READY_TAG='# neurootdel-ready-stamp: required'
_engine_ready_dir() { printf '%s/engine-ready' "$(dirname -- "${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}")"; }
_engine_stamp_ready() {   # <unit> <text>
    local d tmp
    d=$(_engine_ready_dir)
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    printf '%s\n' "$2" >"$tmp" || return 1
    install -d -m 0755 -o root -g root "$(dirname -- "$d")" "$d" 2>/dev/null \
        && install -m 0644 -o root -g root "$tmp" "${d}/${1}" 2>/dev/null
}
_engine_unstamp_ready() {   # <unit>; rc 1 = the stamp may still be there
    local f
    f="$(_engine_ready_dir)/${1}"
    rm -f -- "$f" 2>/dev/null || true
    [[ ! -e "$f" && ! -L "$f" ]]
}
# _se_tag_unit <rendered unit> -- SE_READY_TAG as its first line (see above)
_se_tag_unit() {
    local f=$1 t
    t=$(mktemp) || return 1
    TMPFILES+=("$t")
    { printf '%s\n' "$SE_READY_TAG" && cat -- "$f"; } >"$t" && cat -- "$t" >"$f" \
        && [[ "$(head -n 1 -- "$f")" == "$SE_READY_TAG" ]]
}
# _se_switch_unblocked <unit> -- rc 0 when nothing would stop the switch from taking this engine although it is not
# ready: its unit file is still here and either carries no tag (only a marker could block it) or its stamp may
# still be there. Only asked when the marker could not be written.
_se_switch_unblocked() {
    local f="/etc/systemd/system/${1}.service"
    [[ -e "$f" || -L "$f" ]] || return 1
    if [[ -f "$f" ]] && grep -qxF -- "$SE_READY_TAG" "$f" 2>/dev/null; then
        [[ -e "$(_engine_ready_dir)/${1}" || -L "$(_engine_ready_dir)/${1}" ]]
        return
    fi
    return 0
}
# _se_migrate_tag <unit> -- Codex team r5 H-R5-1 (migration): a second-engine unit an older installer wrote (no
# SE_READY_TAG, so the switch only knew the marker for it) gets the tag in place before its role is prepared. Its
# stamp is gone by then (removed just before, or never written), so from here on the switch needs this run to stamp
# it complete. Only a regular file is touched; the rest of its text stays as it is (a running unit keeps its config,
# the tag is a comment). rc 0 = tagged (or nothing to do), rc 1 = an untagged unit is still there.
_se_migrate_tag() {
    local f="/etc/systemd/system/${1}.service" tmp
    [[ -e "$f" || -L "$f" ]] || return 0
    [[ -f "$f" && ! -L "$f" ]] || return 1
    grep -qxF -- "$SE_READY_TAG" "$f" 2>/dev/null && return 0
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    cat -- "$f" >"$tmp" && _se_tag_unit "$tmp" && install -m 0644 -o root -g root "$tmp" "$f" \
        && grep -qxF -- "$SE_READY_TAG" "$f" 2>/dev/null
}

# TEAM-preparation state (Codex team r5 H-R5-1): <dir of the mode file>/team-preparing, root's (0644): a line
# state=<preparing|incomplete|rollback> and one unit=<u> line per second engine it covers (no secret). Written BEFORE
# any engine of the run is changed and removed only when every enabled role ended complete and the status file is
# written, so a run that is killed, dies or ends incomplete leaves it; lib/agent-mode-switch.sh refuses (rc 4, the
# units named) while it is there. Written atomically (a temp file in the same dir, renamed).
_team_prep_file() { printf '%s/team-preparing' "$(dirname -- "${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}")"; }
_team_prep_set() {   # <state> <unit>...
    local f d tmp st=$1 u
    shift
    f=$(_team_prep_file)
    d=$(dirname -- "$f")
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    { printf 'state=%s\n' "$st" && for u in "$@"; do printf 'unit=%s\n' "$u"; done; } >"$tmp" || return 1
    [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || return 1
    install -d -m 0755 -o root -g root "$d" 2>/dev/null \
        && install -m 0644 -o root -g root "$tmp" "${f}.new" 2>/dev/null \
        && mv -f -- "${f}.new" "$f" 2>/dev/null \
        && [[ -f "$f" ]] && cmp -s -- "$tmp" "$f"
}
_team_prep_clear() {   # rc 1 = it may still be there
    local f
    f=$(_team_prep_file)
    rm -f -- "$f" "${f}.new" 2>/dev/null || true
    [[ ! -e "$f" && ! -L "$f" ]]
}
# team_prep_begin -- Codex team r6 H-R6-1: main() calls it before the first engine of the team changes (before
# install_jarvis: the primary engines, the shared Hermes, the lead's home and units all come after it). On a TEAM
# install the TEAM-preparation state is written (every second engine named) or the installer stops here, before any
# engine is touched. From here on install_second_engines only records success (TEAM_PREP_READY); team_prep_finish
# removes the state.
team_prep_begin() {
    local r
    local -a units=()
    dual_engine_wanted || return 0
    for r in "${SECOND_ENGINE_ROLES[@]}"; do units+=("$(second_engine_unit "$r")"); done
    _team_prep_set preparing "${units[@]}" \
        || die "TEAM preparation state $(_team_prep_file) cannot be written: no engine of the team was changed. Fix that dir (root's, writable), then re-run the installer."
    TEAM_PREP_HOLD=1
    TEAM_PREP_READY=0
}
# team_prep_note -- the line a stop of the installer adds while the TEAM-preparation state holds the switch
team_prep_note() {
    (( TEAM_PREP_HOLD )) || return 0
    printf ' The mode switch stays blocked (TEAM preparation state %s) until an installer run ends complete.' "$(_team_prep_file)"
}
# _role_primary_unit <role> -- the unit of the role's default engine (the one enable_services enables)
_role_primary_unit() {
    case "$1" in
        jarvis) printf '%s' "$JARVIS_UNIT" ;;
        coder) printf '%s' "$CODER_UNIT" ;;
        richard) printf 'claude-richard' ;;
        auditor) printf '%s' "$AUDITOR_UNIT" ;;
        lead) printf '%s' "$LEAD_UNIT" ;;
    esac
}
# _team_prep_roles_enabled -- Codex team r7 H-R7-1: lib/agent-mode-switch.sh (plan_team) puts into its team only the
# roles with an engine unit installed AND enabled in systemd (the main agent always). So before the TEAM-preparation
# state goes, every role this install enables (_second_engine_role_on) besides the main agent must have one of its two
# units there and enabled (enabled / enabled-runtime) as the switch reads it; otherwise the switch would move the team
# without that role. Not so (or no answer from systemd) = rc 1, TEAM_PREP_OFF = both units of each such role,
# TEAM_PREP_OFF_TXT = what systemd said, per role.
TEAM_PREP_OFF=()
TEAM_PREP_OFF_TXT=""
_team_prep_roles_enabled() {
    local r u a on txt
    local -a units
    TEAM_PREP_OFF=(); TEAM_PREP_OFF_TXT=""
    for r in "${SECOND_ENGINE_ROLES[@]}"; do
        [[ "$r" == jarvis ]] && continue
        _second_engine_role_on "$r" || continue
        units=("$(_role_primary_unit "$r")" "$(second_engine_unit "$r")")
        on=0; txt=""
        for u in "${units[@]}"; do
            a=$(systemctl is-enabled "$u" 2>/dev/null || true); a=${a%%$'\n'*}
            if [[ -f "/etc/systemd/system/${u}.service" && ( "$a" == enabled || "$a" == enabled-runtime ) ]]; then on=1; fi
            txt+="${u}: $(printf '%s' "${a:-no answer}" | tr -cd 'A-Za-z0-9._ -' | head -c 40), "
        done
        if (( ! on )); then
            TEAM_PREP_OFF+=("${units[@]}")
            TEAM_PREP_OFF_TXT+="role ${r}: not enabled in systemd (${txt%, }); "
        fi
    done
    (( ${#TEAM_PREP_OFF[@]} == 0 ))
}
# team_prep_finish -- main() after install_second_engines, setup_agent_hooks, install_team_refs AND enable_services
# succeeded (Codex team r7 H-R7-1: a run killed before or inside enable_services leaves the state, so the switch never
# sees a TEAM whose fifth role is prepared but not enabled yet): the TEAM-preparation state goes only when every second
# engine and the lead's primary engine ended complete (TEAM_PREP_READY) and every role of this install is enabled in
# systemd (_team_prep_roles_enabled); otherwise it stays (as install_second_engines left it, or rewritten
# state=not-enabled naming the units of the roles that are not enabled).
team_prep_finish() {
    (( TEAM_PREP_HOLD )) || return 0
    if (( TEAM_PREP_READY )) && ! _team_prep_roles_enabled; then
        # a failed rewrite keeps the state written before (it never goes here)
        _team_prep_set not-enabled "${TEAM_PREP_OFF[@]}" || true
        warn "${TEAM_PREP_OFF_TXT%; }: the mode switch would move the team without it, so it stays blocked ($(_team_prep_file)); fix what enable_services said above, then re-run the installer."
    elif (( TEAM_PREP_READY )); then
        _team_prep_clear \
            || warn "Could not remove $(_team_prep_file): the team is complete, but the mode switch stays blocked until it is gone (rm it as root, or re-run the installer)."
    else
        warn "TEAM preparation not complete: the mode switch stays blocked ($(_team_prep_file)); fix what is named above, then re-run the installer."
    fi
    TEAM_PREP_HOLD=0
}
# _lead_primary_check -- Codex team r6 H-R6-5: the switch starts hermes-lead on `mode gpt`, so the lead's role is
# complete only when its primary engine is fit to run as well: install_lead ran in full (config and the required
# plugin secretguard on: LEAD_ENGINE_OK) and the owner's ChatGPT login is in its Hermes home. Missing = SE_MISSING.
_lead_primary_check() {
    local hh
    hh=$(lead_hermes_home)
    if [[ "$LEAD_INSTALLED" != 1 ]]; then
        SE_MISSING+=("primary engine ${LEAD_UNIT} (not installed by this run: its bot token is missing)")
    elif [[ "$LEAD_ENGINE_OK" != 1 ]]; then
        SE_MISSING+=("primary engine ${LEAD_UNIT} (its Hermes config or the required plugin secretguard is not on)")
    fi
    if ! _hermes_logged_in_at "$hh"; then
        SE_MISSING+=("ChatGPT login of the primary engine ${LEAD_UNIT} (${hh}/auth.json)")
        DUAL_ENGINE_LOGINS+=("lead: $(_hermes_login_cmd "$hh")")
    fi
}
# _de_status_switch_file -- the ONE dual-engine.status lib/agent-mode-switch.sh reads (DE_STATUS): in the dir of the
# licence dir the switch takes from guard.conf (AZV_LICENSE_DIR, written by install_guard: so --update-rollback run
# without NEUROOTDEL_AZV_LICENSE_DIR still reads a moved one), this run's AZV_LICENSE_DIR while guard.conf has none,
# with the switch's own rule for a licence dir it would not take (then /var/lib/neurootdel/license)
_de_status_switch_file() {
    local l=""
    l=$(_guard_conf_get "${GUARD_LIB_DIR}/guard.conf" AZV_LICENSE_DIR 2>/dev/null) || l=""
    [[ -n "$l" ]] || l="$AZV_LICENSE_DIR"
    [[ "$l" =~ ^/[A-Za-z0-9._/-]+$ ]] || l=/var/lib/neurootdel/license
    printf '%s/dual-engine.status' "$(dirname -- "$l")"
}
# _de_status_says_incomplete <unit> -- the stored status names that unit incomplete, read exactly as the switch reads
# it (status_incomplete: that one file only; none = nothing stored; something there that is no regular readable file =
# incomplete). Codex team r7 M-R7-1: r6 read every copy, so a stale "incomplete" in INSTALL_STATE_ROOT's copy made an
# engine look refused that the switch takes; a disagreement of the copies is named on its own (_de_status_copies_note).
_de_status_says_incomplete() {
    local f
    f=$(_de_status_switch_file)
    [[ -e "$f" || -L "$f" ]] || return 1
    [[ -f "$f" && ! -L "$f" && -r "$f" ]] || return 0
    grep -qE "^role=[a-z]+ unit=${1} state=incomplete( |\$)" -- "$f" 2>/dev/null
}
# _de_status_copies_note -- Codex team r7 M-R7-1: when the licence dir is moved there are two copies; the installer
# writes both alike, so a difference comes from outside (a rollback of older copies, a hand edit): said, with the one
# the switch reads
_de_status_copies_note() {
    local a b
    a="${INSTALL_STATE_ROOT}/dual-engine.status"
    b=$(_de_status_switch_file)
    [[ "$a" != "$b" ]] || return 0
    [[ -e "$a" || -L "$a" || -e "$b" || -L "$b" ]] || return 0
    cmp -s -- "$a" "$b" 2>/dev/null && return 0
    warn "The copies of dual-engine.status differ: ${a} and ${b}; the mode switch reads only ${b}. Re-run the installer (sudo bash ${UPDATE_SCRIPT_PATH} --update) to write both again."
}
# _de_status_files -- every dual-engine.status install_second_engines writes (the update backup holds them all):
# INSTALL_STATE_ROOT's, and the copy in the dir of the licence dir when NEUROOTDEL_AZV_LICENSE_DIR moved it (the one
# lib/agent-mode-switch.sh reads)
_de_status_files() {
    local m
    printf '%s\n' "${INSTALL_STATE_ROOT}/dual-engine.status"
    m="$(dirname -- "$AZV_LICENSE_DIR")"
    [[ "$m" == "$INSTALL_STATE_ROOT" ]] || printf '%s\n' "${m}/dual-engine.status"
}

# _auditor_mcp_config <plugin MCP config> <dst> -- Codex team r3 H2 / r4 H-R4-1: the Auditor's Claude engine gets
# exactly ONE MCP server, the channel's, and <dst> is written from the installer's OWN template, never copied:
#   {"mcpServers": {"dashi-channel": {"type": "stdio", "command": "<agent home>/.bun/bin/bun",
#                                     "args": ["run", "--cwd", "<plugin dir>", ("--shell=bun",) "--silent", "start"]}}}
# i.e. the plugin's own `start` script from its pinned checkout, the same bun the installer ran `bun install` with.
# The plugin's config (read BY the agent user) must still say that is how the channel starts (the launch contract
# of the supported plugin): one JSON object, mcpServers["dashi-channel"] an object with no keys but command / args /
# type, type absent or "stdio", command exactly "bun" (or that absolute bun), args a non-empty array of strings,
# either exactly ["./src/server.ts"] (the pinned plugin d846493; its `start` script runs the same file) or
# each one of run / --cwd / --shell=bun / --silent / start / "." / "${CLAUDE_PLUGIN_ROOT}" / the plugin dir, every
# --cwd followed by "." / "${CLAUDE_PLUGIN_ROOT}" / the plugin dir, the last one "start". Anything else (another
# command, transport, script, env, ...) = rc 1: the role is incomplete, nothing is written. <dst> is root:agent 0640
# in a root dir; the unit passes it with --strict-mcp-config --mcp-config, so no other MCP source counts (user /
# project settings, .claude.json, claude.ai connectors, which the unit also switches off). Other servers in the
# plugin's file are left out and named.
_auditor_mcp_config() {
    local src=$1 dst=$2 raw tmp extra pdir bun
    pdir=$(dirname -- "$src")
    bun="${AGENT_HOME}/.bun/bin/bun"
    { as_agent test -f "$src" && ! as_agent test -L "$src"; } || return 1
    as_agent test -x "$bun" || return 1
    raw=$(as_agent cat -- "$src" 2>/dev/null) || return 1
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    jq -e -s --arg dir "$pdir" --arg bun "$bun" '
        def roots: [".", "${CLAUDE_PLUGIN_ROOT}", $dir];
        def words: ["run", "--cwd", "--shell=bun", "--silent", "start"] + roots;
        select(length == 1) | .[0]
        | select(type == "object" and (.mcpServers | type) == "object")
        | .mcpServers["dashi-channel"]
        | select(type == "object")
        | select((keys - ["command", "args", "type"]) == [])
        | select((has("type") | not) or .type == "stdio")
        | select(.command == "bun" or .command == $bun)
        | select((.args | type) == "array" and (.args | length) > 0 and (.args | length) <= 8)
        | select(
            # the pinned plugin (d846493) launches its server directly; its `start` script is the same file
            (.args == ["./src/server.ts"] or .args == ["src/server.ts"] or .args == [$dir + "/src/server.ts"])
            or ((all(.args[]; type == "string" and (. as $a | any(words[]; . == $a))))
                and .args[-1] == "start"
                and (.args as $v | all(range(0; $v | length) | select($v[.] == "--cwd") | $v[. + 1];
                                       . as $c | any(roots[]; . == $c)))))
        | {mcpServers: {"dashi-channel": {type: "stdio", command: $bun,
            args: (["run", "--cwd", $dir] + (if any(.args[]; . == "--shell=bun") then ["--shell=bun"] else [] end)
                   + ["--silent", "start"])}}}' <<<"$raw" >"$tmp" 2>/dev/null || return 1
    extra=$(jq -r '.mcpServers | keys - ["dashi-channel"] | join(", ")' <<<"$raw" 2>/dev/null | tr -cd 'A-Za-z0-9._, -' | head -c 200) || extra=""
    [[ -z "$extra" ]] || warn "${src}: MCP servers other than dashi-channel are left out for the Auditor: ${extra}"
    install -d -m 0755 -o root -g root "$(dirname -- "$(dirname -- "$dst")")" \
        && install -d -m 0750 -o root -g "$AGENT_USER" "$(dirname -- "$dst")" \
        && install -m 0640 -o root -g "$AGENT_USER" "$tmp" "$dst"
}

# _auditor_claude_dropin <dst> -- the read-only drop-in of claude-auditor: every hardening line of hermes-auditor's
# drop-in (all [Service] settings but its own ReadWritePaths / ReadOnlyPaths) in place of @HARDENING@, then the paths
# of the Claude engine's own state. rc 1 when the hardening lines cannot be taken over (never a looser drop-in).
_auditor_claude_dropin() {
    local dst=$1 hard tmp
    hard=$(sed -n '/^\[Service\]/,$p' "${TEMPLATES_DIR}/hermes-auditor-readonly.conf" \
        | grep -E '^[A-Za-z]+=' | grep -vE '^(ReadWritePaths|ReadOnlyPaths)=') || return 1
    grep -qx 'ProtectHome=read-only' <<<"$hard" || return 1
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    render_template "${TEMPLATES_DIR}/${AUDITOR_CLAUDE_UNIT}-readonly.conf" "$tmp" \
        HOME "$AGENT_HOME" CLAUDE_DIR "$(auditor_claude_dir)" \
        STATE_DIR "${AGENT_HOME}/.claude-lab/shared/state/auditor/telegram"
    grep -qx '@HARDENING@' "$tmp" || return 1
    HARD="$hard" awk '$0 == "@HARDENING@" { print ENVIRON["HARD"]; next } { print }' "$tmp" >"$dst" || return 1
    grep -qx 'ProtectHome=read-only' "$dst"
}

# _second_engine_claude <auditor|lead> -- the Claude engine of a role whose default engine is GPT: a channel like the
# Coder's (own plugin checkout, channel.env with the role's bot from its Hermes .env, its own webhook port), the role's
# text as CLAUDE.md, exactly one MCP server (the channel's, --strict-mcp-config). The Auditor: its OWN Claude config
# dir (own login, write tools denied, the secret guard on outbound tools) and the kernel read-only drop-in of
# hermes-auditor (unit + drop-in only when nothing is missing). The lead (Руководитель) coordinates and is not
# read-only: the shared ~/.claude like Coder (its hooks and the owner's login), nothing written there.
# Codex team r3 C1: everything inside the agent's home is made and written BY the agent user.
_second_engine_claude() {
    local role=$1 unit cdir ws plugin_root plugin_dir state_dir env_file mcp tok f tmp unit_tmp guard port label ro=0
    local deny_filter token_env hint
    unit=$(second_engine_unit "$role")
    cdir=$(role_claude_dir "$role")
    case "$role" in
        auditor) port="$AUDITOR_WEBHOOK_PORT"; label=Auditor; ro=1 ;;
        lead) port="$LEAD_WEBHOOK_PORT"; label=Lead ;;
        *) SE_MISSING+=("Claude engine of role ${role} (not supported)"); return 0 ;;
    esac
    ws="${AGENT_HOME}/.claude-lab/${role}/.claude"
    plugin_root="${ws}/dashi-plugin-claude-code"
    plugin_dir="${plugin_root}/plugin"
    state_dir="${AGENT_HOME}/.claude-lab/shared/state/${role}/telegram"
    env_file="${CONFIG_ROOT}/${role}/channel.env"
    mcp="${CONFIG_ROOT}/${role}/mcp-channel.json"
    guard="${cdir}/hooks/secret-outbound-guard.py"
    for f in "${TEMPLATES_DIR}/${unit}.service" "$(_role_soul_template "$role")" "${TEMPLATES_DIR}/secret-outbound-guard.py"; do
        [[ -f "$f" ]] || SE_MISSING+=("template ${f}")
    done
    if (( ro )); then
        for f in "${TEMPLATES_DIR}/${unit}-readonly.conf" "${TEMPLATES_DIR}/hermes-auditor-readonly.conf"; do
            [[ -f "$f" ]] || SE_MISSING+=("template ${f}")
        done
    fi
    tok=$(_role_token "$role") || tok=""
    _role_token_check "$role" "$tok" || tok=""

    # every path the drop-in makes read-only exists before the first start: systemd skips a missing "-" path and
    # the engine could then create it (a CLAUDE.md, agents/ or skills/ of its own) inside its writable dir.
    # Made BY the agent user; a link on any of these paths or a dir that cannot be made = incomplete, nothing more
    # is written for this role (Codex team r3 C1)
    SE_TREE_ERR=""
    if ! { _agent_mkdirs 0755 "${AGENT_HOME}/.claude-lab" "${AGENT_HOME}/.claude-lab/${role}" "$ws" \
                "${AGENT_HOME}/.claude-lab/shared" "${AGENT_HOME}/.claude-lab/shared/state" \
            && _agent_mkdirs 0700 "${AGENT_HOME}/.claude-lab/shared/state/${role}" "$state_dir" \
            && { (( ! ro )) || { _agent_mkdirs 0700 "$cdir" \
                && _agent_mkdirs 0755 "${cdir}/hooks" "${cdir}/plugins" "${cdir}/skills" "${cdir}/agents" "${cdir}/commands"; }; }; }; then
        SE_MISSING+=("${label} dir ${SE_TREE_ERR}")
        return 0
    fi
    if (( ro )); then
        printf '{}\n' | as_agent python3 -c "$_AGENT_FILE_PY" write "${cdir}/settings.local.json" 600 1 || [[ $? -eq 4 ]] \
            || SE_MISSING+=("${cdir}/settings.local.json (not written)")
        : | as_agent python3 -c "$_AGENT_FILE_PY" write "${cdir}/CLAUDE.md" 644 1 || [[ $? -eq 4 ]] \
            || SE_MISSING+=("${cdir}/CLAUDE.md (not written)")
    fi
    # the channel plugin also reads <state dir>/.env (TELEGRAM_CONFIG_FILE etc.): it exists and is read-only too
    : | as_agent python3 -c "$_AGENT_FILE_PY" write "${state_dir}/.env" 600 1 || [[ $? -eq 4 ]] \
        || SE_MISSING+=("${state_dir}/.env (not written)")
    _agent_edit "${state_dir}/config.json" 600 ensure_channel_config_defaults \
        || SE_MISSING+=("channel config ${state_dir}/config.json (not written)")
    if [[ -f "$(_role_soul_template "$role")" ]]; then
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        _role_soul_render "$role" "$tmp"
        chmod 0644 "$tmp"
        _role_file_write "${ws}/CLAUDE.md" "$tmp" 644 || SE_MISSING+=("role file ${ws}/CLAUDE.md (not written)")
    fi
    # the checkout fetches over the network and dies on failure: in a subshell, a failure is a missing input
    if ! ( checkout_plugin "$plugin_root" && [[ -f "${plugin_dir}/.mcp.json" ]] \
            && as_agent env -C "$plugin_dir" "${AGENT_HOME}/.bun/bin/bun" install ); then
        SE_MISSING+=("channel plugin ${plugin_dir} (checkout or bun install failed)")
    elif ! _auditor_mcp_config "${plugin_dir}/.mcp.json" "$mcp"; then
        SE_MISSING+=("channel MCP server dashi-channel in ${plugin_dir}/.mcp.json (not the supported launch: bun run ... start, stdio, no other keys; ${mcp} not written)")
    fi
    if [[ -n "$tok" ]]; then
        _write_channel_env "$env_file" "$state_dir" "$ws" "$role" "$port" "$tok" "$TG_USER_ID" ""
    fi
    f="${cdir}/.claude.json"; (( ro )) || f="${AGENT_HOME}/.claude.json"   # the shared dir: ~/.claude.json, as Coder
    _accept_trust_dialog "$f" "$plugin_root" "$plugin_dir" \
        || warn "Could not mark ${plugin_root} as trusted in ${cdir}/.claude.json -- the ${label}'s Claude engine may stop on the trust prompt."
    # first layer (tools), the kernel drop-in is the second: the Auditor checks and never edits; the lead only gets
    # the one MCP server (it coordinates, its tools stay)
    deny_filter='.permissions = (.permissions // {}) | .permissions.deny = (((.permissions.deny // []) + $deny) | unique)
         | .enabledMcpjsonServers = ["dashi-channel"] | .enableAllProjectMcpServers = false'
    if (( ro )); then
        _agent_edit "${cdir}/settings.json" 644 merge_json_file "$deny_filter" \
            --argjson deny '["Write","Edit","MultiEdit","NotebookEdit"]' \
            || SE_MISSING+=("settings ${cdir}/settings.json (write tools not denied)")
    fi
    # the lead: the shared settings (and their hooks, secret guard included) belong to setup_agent_hooks, untouched here
    if (( ro )) && [[ -f "${TEMPLATES_DIR}/secret-outbound-guard.py" ]]; then
        # always written (atomically, BY the agent user): a symlink in its place is refused, never just compared
        _agent_write "${TEMPLATES_DIR}/secret-outbound-guard.py" "$guard" 755 \
            || SE_MISSING+=("secret guard ${guard} (not written: a symlink or not writable)")
        _agent_edit "${cdir}/settings.json" 644 ensure_secret_guard_hook "$guard" "${TG_USER_ID:-}" \
            || SE_MISSING+=("secret guard hook in ${cdir}/settings.json")
    fi
    # a Claude login: the config dir's .credentials.json, else the role's closed token file (then, and only then, the
    # unit loads that file: EnvironmentFile=). Nothing is copied or made from either; the value never reaches this shell.
    token_env=""
    if ! _claude_logged_in_at "$cdir"; then
        if _claude_token_env_ok; then
            token_env=$(claude_token_env_file)
        elif _team_gpt_start; then
            # H1: the team starts in GPT mode; this engine is installed for a later `mode claude`, which refuses
            # until the owner has logged in to Claude (the login is not required to finish the install)
            SE_DEGRADED+=("Claude login not there yet (GPT mode: mode claude refuses until the owner logs in)")
            if (( ro )); then
                DUAL_ENGINE_LOGINS+=("${role}: $(_claude_login_cmd "$cdir")")
            else
                DUAL_ENGINE_LOGINS+=("${role}: sudo -u ${AGENT_USER} -H bash -lc 'claude auth login'")
            fi
        else
            SE_MISSING+=("Claude login (${cdir}/.credentials.json: claudeAiOauth.accessToken and refreshToken)")
            # the other way, as a shell comment (the line stays a command to copy)
            hint="  # or CLAUDE_CODE_OAUTH_TOKEN=... in $(claude_token_env_file) (a regular file of ${AGENT_USER}, mode 600)"
            if (( ro )); then
                DUAL_ENGINE_LOGINS+=("${role}: $(_claude_login_cmd "$cdir")${hint}")
            else
                DUAL_ENGINE_LOGINS+=("${role}: sudo -u ${AGENT_USER} -H bash -lc 'claude auth login'${hint}")
            fi
        fi
    fi
    (( ${#SE_MISSING[@]} == 0 )) || return 0
    unit_tmp=$(mktemp)
    TMPFILES+=("$unit_tmp")
    render_template "${TEMPLATES_DIR}/${unit}.service" "$unit_tmp" \
        USER "$AGENT_USER" HOME "$AGENT_HOME" PLUGIN_DIR "$plugin_dir" ENV_FILE "$env_file" MCP_CONFIG "$mcp" \
        CONFIRM_SCRIPT "$CHANNEL_CONFIRM_BIN" START_SCRIPT "$CHANNEL_START_BIN" MODEL "$AGENT_MODEL" CLAUDE_DIR "$cdir"
    # Codex team r3 H2: never a unit that would load MCP servers beyond the verified channel config
    if ! grep -qF -- "--strict-mcp-config --mcp-config ${mcp} " "$unit_tmp" \
            || ! grep -qx 'Environment=ENABLE_CLAUDEAI_MCP_SERVERS=false' "$unit_tmp"; then
        SE_MISSING+=("unit template ${TEMPLATES_DIR}/${unit}.service (no --strict-mcp-config --mcp-config / connectors not off)")
        return 0
    fi
    if [[ -n "$token_env" ]] && ! _unit_add_envfile "$unit_tmp" "$token_env"; then
        SE_MISSING+=("unit file ${unit}.service (NEUROOTDEL_CLAUDE_TOKEN_FILE=${token_env} not added)")
        return 0
    fi
    _se_tag_unit "$unit_tmp" || { SE_MISSING+=("unit file ${unit}.service (ready-stamp tag not written)"); return 0; }
    if (( ! ro )); then
        install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${unit}.service" \
            || SE_MISSING+=("unit file ${unit}.service (not written)")
        return 0
    fi
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    if ! _auditor_claude_dropin "$tmp"; then
        SE_MISSING+=("read-only drop-in (hardening of hermes-auditor-readonly.conf not taken over)")
        return 0
    fi
    install -d -m 0755 -o root -g root "/etc/systemd/system/${unit}.service.d"
    install -m 0644 -o root -g root "$tmp" "/etc/systemd/system/${unit}.service.d/10-readonly.conf" \
        || { SE_MISSING+=("drop-in ${unit}.service.d/10-readonly.conf (not written)"); return 0; }
    install -m 0644 -o root -g root "$unit_tmp" "/etc/systemd/system/${unit}.service" \
        || SE_MISSING+=("unit file ${unit}.service (not written)")
}

# _second_engine_drop_stale <unit> -- an incomplete second engine leaves no unit file from an earlier run once systemd
# CONFIRMS it disabled and stopped (_unit_confirmed_off, Codex team r3 M1): then its unit file goes and, of its
# drop-ins, only the installer's own (claude-auditor.service.d/10-readonly.conf); the owner's drop-ins and the dir
# holding them stay. A unit that runs, is enabled or whose state systemd cannot confirm keeps every file (warned).
# Either way the not-ready marker (install_second_engines) keeps the switch refusing until the role is complete.
_second_engine_drop_stale() {
    local u=$1 f d
    f="/etc/systemd/system/${u}.service"
    d="/etc/systemd/system/${u}.service.d"
    [[ -e "$f" || -L "$f" || -e "${d}/10-readonly.conf" ]] || return 0
    if ! _unit_confirmed_off "$u"; then
        warn "${u} is not confirmed disabled and stopped (${UNIT_STATE_TXT}): its unit is left although its inputs are incomplete; the mode switch stays blocked (not-ready marker) -- fix them and re-run the installer."
        return 0
    fi
    if [[ -L "$f" ]]; then
        warn "${f} is a link, not the installer's file -- left; the mode switch stays blocked (not-ready marker)."
        return 0
    fi
    if ! rm -f -- "$f"; then
        warn "Could not remove ${f} -- the mode switch stays blocked (not-ready marker) until the role is complete."
        return 0
    fi
    if [[ "$u" == "$AUDITOR_CLAUDE_UNIT" ]]; then
        rm -f -- "${d}/10-readonly.conf" || warn "Could not remove ${d}/10-readonly.conf."
    fi
    rmdir -- "$d" 2>/dev/null || true   # only when empty: the owner's drop-ins stay
    log "${u}.service removed: its inputs are incomplete, no half engine pair is left for the mode switch."
}

# install_second_engines -- see the section head. Never dies on a missing input; writes the status file.
install_second_engines() {
    local r u state line summary="" tmp m joined marker_ok prep_ok status_ok=0 blocked
    local -a prep_units=() bad_units=()
    TEAM_PREP_READY=0
    dual_engine_wanted || return 0
    step 12 "Installing the second engine of every enabled role (TEAM: Claude <-> GPT switch)"
    DUAL_ENGINE_LINES=(); DUAL_ENGINE_LOGINS=(); SE_UNBLOCKED=()
    # Codex team r5 H-R5-1: the TEAM-preparation state goes first, before any engine of this run changes (also before
    # the Hermes engine download); written = the condition for preparing any role, like the marker per role below
    for r in "${SECOND_ENGINE_ROLES[@]}"; do
        _second_engine_role_on "$r" && prep_units+=("$(second_engine_unit "$r")")
    done
    prep_ok=1
    _team_prep_set preparing "${prep_units[@]}" || prep_ok=0
    (( prep_ok )) || warn "TEAM preparation state $(_team_prep_file) not written: no second engine is prepared in this run."
    # one Hermes engine for every Hermes home (the Auditor's pinned checkout); a failed download = incomplete roles
    HERMES_ENGINE_OK=0
    # (a subshell: the engine install dies on a failed download, here that only marks the Hermes roles incomplete)
    if [[ -x "$(auditor_hermes_bin)" ]] || ( _install_hermes_engine ); then
        if [[ -x "$(auditor_hermes_bin)" ]]; then HERMES_ENGINE_OK=1; fi
    fi
    for r in "${SECOND_ENGINE_ROLES[@]}"; do
        u=$(second_engine_unit "$r")
        SE_MISSING=()
        if ! _second_engine_role_on "$r"; then
            line="role=${r} unit=${u} state=skipped (role not enabled)"
            state=skipped
        else
            # Codex team r3 H3 / r4 H-R4-2: a written not-ready marker is the condition for preparing the role at all
            # (set before anything is prepared, cleared only once it is complete), and its ready stamp goes first
            # (a stamp that cannot go here is tried again below when the role ends incomplete, and named there;
            # a complete role writes it anew)
            marker_ok=1
            _engine_mark_not_ready "$u" "role=${r} unit=${u} state=preparing" || marker_ok=0
            _engine_unstamp_ready "$u" || true
            # Codex team r5 H-R5-1 (migration): a unit of an older installer (no tag) is tagged now, so the stamp
            # removed above (or never written) blocks it until this run stamps it complete
            _se_migrate_tag "$u" || SE_MISSING+=("ready-stamp tag on the existing ${u}.service (not written)")
            SE_DEGRADED=()
            if (( ! prep_ok )); then
                SE_MISSING+=("TEAM preparation state $(_team_prep_file) (not written: the role is not prepared)")
            elif (( ! marker_ok )); then
                SE_MISSING+=("not-ready marker $(_engine_marker_dir)/${u} (not written: the role is not prepared)")
            elif (( ${#SE_MISSING[@]} )); then
                :   # an old unit that could not be tagged: not prepared either
            else
                _second_engine_prepare "$r"
                # Codex team r6 H-R6-5: the lead's readiness covers its primary engine too
                [[ "$r" == lead ]] && _lead_primary_check
            fi
            if (( ${#SE_MISSING[@]} == 0 )); then
                line="role=${r} unit=${u} state=complete"
                if (( ${#SE_DEGRADED[@]} )); then
                    joined=""
                    for m in "${SE_DEGRADED[@]}"; do joined+="${m}; "; done
                    line+=" degraded=${joined%; }"
                fi
                # the stamp first, then the marker: the switch never sees neither; a failure of either = not complete
                if ! _engine_stamp_ready "$u" "$line"; then
                    SE_MISSING+=("ready stamp $(_engine_ready_dir)/${u} (not written)")
                elif ! _engine_clear_not_ready "$u"; then
                    SE_MISSING+=("not-ready marker $(_engine_marker_dir)/${u} (not removed)")
                fi
            fi
            if (( ${#SE_MISSING[@]} == 0 )); then
                state=complete
            else
                _engine_unstamp_ready "$u" || SE_MISSING+=("ready stamp $(_engine_ready_dir)/${u} (not removed)")
                joined=""
                for m in "${SE_MISSING[@]}"; do joined+="${m}; "; done
                line="role=${r} unit=${u} state=incomplete missing=${joined%; }"
                state=INCOMPLETE
                bad_units+=("$u")
                warn "role ${r}: second engine ${u} NOT installed (incomplete): missing ${line#*missing=} -- the mode switch refuses until it is complete (fix it, then re-run the installer)."
                if (( marker_ok )); then
                    # the text of the marker written above is updated; if that fails the old one must still be there
                    _engine_mark_not_ready "$u" "$line" \
                        || [[ -f "$(_engine_marker_dir)/${u}" ]] || marker_ok=0
                fi
                _second_engine_drop_stale "$u"
                if (( ! marker_ok )) && _se_switch_unblocked "$u"; then
                    SE_UNBLOCKED+=("$u")
                fi
            fi
        fi
        DUAL_ENGINE_LINES+=("$line")
        summary+="${r} ${u} ${state}, "
    done
    for line in "${DUAL_ENGINE_LOGINS[@]}"; do
        warn "owner's login still to do (${line%%:*}): ${line#*: }"
    done
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    printf '%s\n' "${DUAL_ENGINE_LINES[@]}" >"$tmp"
    if install -d -m 0755 -o root -g root "$INSTALL_STATE_ROOT" \
            && install -m 0644 -o root -g root "$tmp" "${INSTALL_STATE_ROOT}/dual-engine.status" \
            && cmp -s -- "$tmp" "${INSTALL_STATE_ROOT}/dual-engine.status"; then
        status_ok=1
    else
        warn "Could not write ${INSTALL_STATE_ROOT}/dual-engine.status."
    fi
    # lib/agent-mode-switch.sh reads it from the dir of the licence dir (INSTALL_STATE_ROOT unless
    # NEUROOTDEL_AZV_LICENSE_DIR moved the licence): a copy there, or the run counts as status not written
    m="$(dirname -- "$AZV_LICENSE_DIR")"
    if [[ "$m" != "$INSTALL_STATE_ROOT" ]]; then
        install -d -m 0755 -o root -g root "$m" && install -m 0644 -o root -g root "$tmp" "${m}/dual-engine.status" \
            && cmp -s -- "$tmp" "${m}/dual-engine.status" \
            || { warn "Could not write ${m}/dual-engine.status."; status_ok=0; }
    fi
    if [[ "$summary" == *INCOMPLETE* ]]; then
        warn "second engines: ${summary%, } (status: ${INSTALL_STATE_ROOT}/dual-engine.status)"
    else
        ok "second engines: ${summary%, } (status: ${INSTALL_STATE_ROOT}/dual-engine.status)"
    fi
    # Codex team r5 H-R5-1: the TEAM-preparation state goes only after a run in which every enabled role is complete
    # and the status file is written; otherwise it stays and names what is not ready (if even that rewrite fails, the
    # state written at the start, with every unit of the run, is still there)
    # Codex team r6 H-R6-1: inside main() (TEAM_PREP_HOLD) the state stays until team_prep_finish, after the shared
    # Claude hooks are on too; here only the result is recorded
    if (( prep_ok && status_ok )) && (( ${#bad_units[@]} == 0 && ${#SE_UNBLOCKED[@]} == 0 )); then
        if (( TEAM_PREP_HOLD )); then
            TEAM_PREP_READY=1
        else
            _team_prep_clear \
                || warn "Could not remove $(_team_prep_file): every second engine is complete, but the mode switch stays blocked until it is gone (rm it as root, or re-run the installer)."
        fi
    elif (( prep_ok )); then
        if (( status_ok )); then
            _team_prep_set incomplete "${bad_units[@]}" || true
        else
            _team_prep_set status-not-written "${prep_units[@]}" || true
        fi
    fi
    # Codex team r4 H-R4-2 / r5 H-R5-1: an engine that is not ready, whose unit stays and for which neither a not-ready
    # marker could be written nor a ready stamp is missing: the install stops here (the dir must be fixed). The switch
    # still refuses while the TEAM-preparation state or the stored status (state=incomplete) names it.
    if (( ${#SE_UNBLOCKED[@]} )); then
        blocked=""
        [[ -f "$(_team_prep_file)" ]] && blocked+=" $(_team_prep_file)"
        for u in "${SE_UNBLOCKED[@]}"; do
            if _de_status_says_incomplete "$u"; then blocked+=" $(_de_status_switch_file)"; break; fi
        done
        if [[ -n "$blocked" ]]; then
            die "not ready: ${SE_UNBLOCKED[*]}: its unit is still there and no not-ready marker could be written in $(_engine_marker_dir) (nor its ready stamp in $(_engine_ready_dir) removed). The mode switch stays blocked by${blocked}. Do not switch modes; fix that dir (root's, writable), then re-run the installer."
        fi
        die "cannot block the mode switch for ${SE_UNBLOCKED[*]}: not ready, its unit is still there and no not-ready marker could be written in $(_engine_marker_dir) (nor its ready stamp in $(_engine_ready_dir) removed, nor the TEAM preparation state or the status file written). Do not switch modes; fix those dirs (root's, writable), then re-run the installer."
    fi
}

# _second_engine_prepare <role> -- the second engine of that role (see the section head)
_second_engine_prepare() {
    case "$1" in
        auditor|lead) _second_engine_claude "$1" ;;
        *) _second_engine_hermes "$1" ;;
    esac
}

# _dual_engine_final_notes -- what the TEAM switch still needs, per role (only after a TEAM install).
_dual_engine_final_notes() {
    (( ${#DUAL_ENGINE_LINES[@]} )) || return 0
    local line
    printf '  %b2b.%b Second engines for the Claude <-> GPT team switch (installed disabled; the switch turns them on):\n' "$C_YELLOW" "$C_NC"
    for line in "${DUAL_ENGINE_LINES[@]}"; do printf '        %s\n' "$line"; done
    if (( ${#DUAL_ENGINE_LOGINS[@]} )); then
        printf '      The owner logs in once per engine home, then runs the installer again:\n'
        for line in "${DUAL_ENGINE_LOGINS[@]}"; do printf '        %s\n' "${line#*: }"; done
    fi
    printf '      Until every enabled role is complete, `mode gpt` / `mode claude` refuses (rc 4) and names the role.\n\n'
}

# _engine_partner_blocks <unit> -- the other engine of a role is NOT confirmed disabled and stopped (Codex team r3 H1:
# enabled, running without autostart, starting, or a state systemd cannot tell, with or without its unit file here):
# enable_services then neither enables nor starts this role's primary engine (two engines on one bot token).
# UNIT_STATE_TXT names what systemd said.
_engine_partner_blocks() { ! _unit_confirmed_off "$1"; }

# render_jarvis_unit <dst> <plugin_dir> <env_file> -- the main agent's unit, explicit model id.
render_jarvis_unit() {
    render_template "${TEMPLATES_DIR}/${JARVIS_UNIT}.service" "$1" \
        USER           "$AGENT_USER" \
        HOME           "$AGENT_HOME" \
        PLUGIN_DIR     "$2" \
        ENV_FILE       "$3" \
        CONFIRM_SCRIPT "$CHANNEL_CONFIRM_BIN" \
        START_SCRIPT   "$CHANNEL_START_BIN" \
        MODEL          "$AGENT_MODEL"
}

# Jarvis channel inputs, per field: operator answer -> current channel.env
# (render_channel_env keeps its values) -> old gateway config (first migration
# only, so a token rotated in channel.env is never replaced by the stale one).
JARVIS_ALLOWED_IDS=""
JARVIS_GROQ_KEY_FILE=""

# _env_has_value <env_file> <KEY> -- true when KEY=<non-empty> is in the file.
_env_has_value() {
    [[ -f "$1" ]] && grep -qE "^[[:space:]]*${2}=[^[:space:]]" "$1"
}

_collect_jarvis_channel_inputs() {
    local env_file=${1:-}
    local legacy_dir="${AGENT_HOME}/${LEGACY_GATEWAY_DIR_NAME}"
    local legacy_cfg="${legacy_dir}/config.json"
    local shared_groq="${AGENT_HOME}/.claude-lab/shared/secrets/groq-api-key"
    local legacy_groq="${legacy_dir}/secrets/groq-api-key"

    JARVIS_ALLOWED_IDS="$TG_USER_ID"
    JARVIS_GROQ_KEY_FILE=""
    if _env_has_value "$env_file" GROQ_API_KEY; then
        :   # key already in channel.env (maybe rotated there) -- keep it
    elif [[ -s "$shared_groq" ]]; then
        JARVIS_GROQ_KEY_FILE="$shared_groq"
    elif [[ -s "$legacy_groq" ]]; then
        JARVIS_GROQ_KEY_FILE="$legacy_groq"
    fi

    if [[ ! -f "$legacy_cfg" ]]; then
        return 0
    fi
    if [[ -z "$JARVIS_BOT_TOKEN" ]] && ! _env_has_value "$env_file" TELEGRAM_BOT_TOKEN; then
        local legacy_token
        legacy_token=$(_legacy_gateway_token)
        if [[ -n "$legacy_token" ]]; then
            if validate_tg_token "$legacy_token"; then
                JARVIS_BOT_TOKEN="$legacy_token"
                log "Jarvis bot token taken from the old gateway (${legacy_dir})."
            else
                warn "Old gateway token has an unexpected format -- not reused."
            fi
        fi
    fi
    if [[ -z "$JARVIS_ALLOWED_IDS" ]] && ! _env_has_value "$env_file" TELEGRAM_ALLOWED_USER_IDS; then
        JARVIS_ALLOWED_IDS=$(jq -r '[(.allowed_user_ids // .allowlist_user_ids // [])[] | tostring] | join(",")' \
            "$legacy_cfg" 2>/dev/null || true)
    fi
    return 0
}

# _write_channel_env <env_file> <state_dir> <workspace_root> [agent port token user_ids groq_file]
# root:<agent user> 0640 -- systemd reads it for the unit, the agent may read it.
# Without the optional args it writes the Jarvis env from the Jarvis answers.
_write_channel_env() {
    local env_file=$1 state_dir=$2 ws_root=$3
    local agent=jarvis port="" token=$JARVIS_BOT_TOKEN ids=$JARVIS_ALLOWED_IDS groq=$JARVIS_GROQ_KEY_FILE
    if (($# > 3)); then
        agent=$4 port=$5 token=$6 ids=$7 groq=$8
    fi
    local env_dir tmp
    env_dir=$(dirname "$env_file")
    tmp=$(mktemp)
    TMPFILES+=("$tmp")

    CHANNEL_ENV_TOKEN="$token" CHANNEL_ENV_AGENT_ID="$agent" CHANNEL_ENV_PORT="$port" \
    CHANNEL_ENV_CMD_TRUSTED="$(env_value COMMAND_TRUSTED_IDS)" render_channel_env \
        "$env_file" "$ids" "$groq" "$state_dir" "$ws_root" >"$tmp" \
        || die "Could not build ${env_file}."

    install -d -m 0755 -o root -g root "$(dirname "$env_dir")"
    install -d -m 0750 -o root -g "$AGENT_USER" "$env_dir"
    install -m 0640 -o root -g "$AGENT_USER" "$tmp" "$env_file"
}

# render_channel_env <existing_env|""> <user_ids_csv> <groq_key_file|""> <state_dir> <workspace_root>
# Prints the channel.env to stdout; the bot token comes in $CHANNEL_ENV_TOKEN
# (never argv). A value the operator left empty keeps what the existing file
# already holds, so a re-run without answers does not blank the bot.
render_channel_env() {
    python3 - "$@" <<'PY'
import os
import re
import sys
from pathlib import Path

import secrets

existing_path, user_ids_new, groq_file, state_dir, ws_root = sys.argv[1:6]

existing: dict[str, str] = {}
if existing_path and Path(existing_path).is_file():
    for line in Path(existing_path).read_text().splitlines():
        m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)=(.*)$", line)
        if m:
            existing[m.group(1)] = m.group(2).strip().strip('"').strip("'")


def csv(value: str) -> list[str]:
    return [p.strip() for p in value.split(",") if p.strip()]


token = os.environ.get("CHANNEL_ENV_TOKEN", "").strip() or existing.get("TELEGRAM_BOT_TOKEN", "")
if token and not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]{30,}", token):
    sys.exit("channel.env: TELEGRAM_BOT_TOKEN has an unexpected format")

old_ids = csv(existing.get("TELEGRAM_ALLOWED_USER_IDS", ""))
new_ids_in = csv(user_ids_new)
if new_ids_in and new_ids_in[0] in old_ids:
    # Same owner re-running the installer (clean reinstall): keep everyone already
    # allowed, owner first. A different owner id still replaces the list.
    user_ids = new_ids_in + [u for u in old_ids if u not in new_ids_in]
else:
    user_ids = new_ids_in or old_ids
for uid in user_ids:
    if not re.fullmatch(r"[0-9]+", uid):
        sys.exit(f"channel.env: user id {uid!r} is not a number")

# DM chat id == user id. gate.ts drops every DM whose chat is not listed, so
# the owner's id always goes in; ids added by hand (groups) stay.
chat_ids = csv(existing.get("TELEGRAM_ALLOWED_CHAT_IDS", ""))
chat_ids += [uid for uid in user_ids if uid not in chat_ids]

groq = ""
if groq_file and Path(groq_file).is_file():
    groq = Path(groq_file).read_text().strip()
groq = groq or existing.get("GROQ_API_KEY", "")

# Which agent this env belongs to (jarvis by default; coder for the optional second agent).
agent = os.environ.get("CHANNEL_ENV_AGENT_ID", "").strip() or "jarvis"
if not re.fullmatch(r"[a-z0-9-]+", agent):
    sys.exit(f"channel.env: agent id {agent!r} is not [a-z0-9-]")
port_default = os.environ.get("CHANNEL_ENV_PORT", "").strip() or "8089"
if not re.fullmatch(r"[0-9]{2,5}", port_default):
    sys.exit(f"channel.env: webhook port {port_default!r} is not a number")
label = "Jarvis" if agent == "jarvis" else agent.capitalize()

managed = {
    "TELEGRAM_BOT_TOKEN": token,
    "TELEGRAM_ALLOWED_USER_IDS": ",".join(user_ids),
    "TELEGRAM_ALLOWED_CHAT_IDS": ",".join(chat_ids),
    "AGENT_ID": existing.get("AGENT_ID") or agent,
    "TELEGRAM_WORKSPACE_ROOT": existing.get("TELEGRAM_WORKSPACE_ROOT") or ws_root,
    "TELEGRAM_STATE_DIR": existing.get("TELEGRAM_STATE_DIR") or state_dir,
    "TELEGRAM_WEBHOOK_HOST": existing.get("TELEGRAM_WEBHOOK_HOST") or "127.0.0.1",
    "TELEGRAM_WEBHOOK_PORT": existing.get("TELEGRAM_WEBHOOK_PORT") or port_default,
    # Bearer of the local webhook (guard nudges, fallback replies); generated once, then kept.
    "TELEGRAM_WEBHOOK_TOKEN": existing.get("TELEGRAM_WEBHOOK_TOKEN") or secrets.token_hex(24),
}
# "Allow this command?" prompts: pinned to the owner (the first id), so team
# members added to TELEGRAM_ALLOWED_USER_IDS later by hand never get them.
# A new owner answer re-pins; otherwise the pinned value is kept.
new_ids = csv(user_ids_new)
perm_ids = new_ids[0] if new_ids else (
    existing.get("TELEGRAM_PERMISSION_ALLOWED_USER_IDS", "") or (user_ids[0] if user_ids else ""))
if perm_ids:
    managed["TELEGRAM_PERMISSION_ALLOWED_USER_IDS"] = perm_ids
# Service commands (/new, /compact, /stop, /status, panel buttons...): only the owner,
# plus the trusted ids given to the installer (NEUROOTDEL_COMMAND_TRUSTED_IDS). Same
# pinning as above: a new owner answer re-pins, otherwise the existing value is kept.
trusted = csv(os.environ.get("CHANNEL_ENV_CMD_TRUSTED", ""))
for uid in trusted:
    if not re.fullmatch(r"[0-9]+", uid):
        sys.exit(f"channel.env: trusted command id {uid!r} is not a number")
old_cmd = csv(existing.get("TELEGRAM_COMMAND_OWNER_IDS", ""))
if new_ids and (not old_cmd or old_cmd[0] != new_ids[0]):
    cmd_ids = [new_ids[0]]  # a new owner: the old trusted list belonged to someone else
else:
    cmd_ids = old_cmd or (user_ids[:1] if user_ids else [])  # same owner: hand-added ids stay
cmd_ids += [t for t in trusted if t not in cmd_ids]
if cmd_ids:
    managed["TELEGRAM_COMMAND_OWNER_IDS"] = ",".join(cmd_ids)
if groq:
    managed["GROQ_API_KEY"] = groq

for key, value in managed.items():
    if re.search(r"[\s\"'\\]", value):
        sys.exit(f"channel.env: {key} contains whitespace or quotes")

out = [
    f"# {label} Telegram channel. Written by the installer; a re-run keeps your values.",
    "# Fill the three TELEGRAM_* lines (bot token from @BotFather, your numeric id",
    "# from @userinfobot in BOTH id lines), then restart:",
    f"#   sudo systemctl enable channel-{agent} && sudo systemctl restart channel-{agent}",
    "# TELEGRAM_ALLOWED_CHAT_IDS must contain your id too: without it every private",
    "# message is dropped silently. Voice needs GROQ_API_KEY=<key> (optional).",
    "# TELEGRAM_EXPECTED_BOT_ID is set at every start from the token (channel-start.sh).",
    "# Permission prompts (\"allow this command?\") go ONLY to the owner:",
    "# TELEGRAM_PERMISSION_ALLOWED_USER_IDS is set once to the first id and kept, so",
    "# team members you add to TELEGRAM_ALLOWED_USER_IDS later never get them.",
    "# Service commands (/new, /compact, /stop, /status, ...) and panel buttons obey",
    "# ONLY TELEGRAM_COMMAND_OWNER_IDS (owner + trusted ids); others get one refusal line.",
    "# Without TELEGRAM_ALLOWED_USER_IDS the plugin refuses to start.",
]
out += [f"{k}={v}" for k, v in managed.items()]
# The expected bot id is only the token prefix; channel-start.sh derives it
# at every start, a stale copy after a bot change would stop the plugin.
extras = {k: v for k, v in existing.items() if k not in managed and k != "TELEGRAM_EXPECTED_BOT_ID"}
if extras:
    out.append("# --- kept from the previous file ---")
    out += [f"{k}={v}" for k, v in extras.items()]
print("\n".join(out))
PY
}

# merge_env_file <rendered> <existing> <answer_keys_csv> -- prints the merged
# KEY=VALUE file. Answer keys: the rendered (operator) value wins unless it is
# empty. Every other key: the existing value wins (hand edits survive).
# Keys only in the existing file are kept at the end. Comments follow the
# rendered file. Exit 3: the existing file has something this parser does not
# fully understand (multi-line value, odd line, repeated key, $-interpolation)
# -- keep that file as it is.
merge_env_file() {
    python3 - "$@" <<'PY'
import re
import sys
from pathlib import Path

rendered_path, existing_path, answer_csv = sys.argv[1:4]
answer_keys = {k for k in answer_csv.split(",") if k}
line_re = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
# The existing file may be hand-edited: accept `export KEY = value` too.
# Anything this parser does not fully understand (a quote that does not close
# on its own line, a line that is not KEY=value) -> exit 3, file kept as is.
existing_re = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$")
closed_re = re.compile(r"""^(?:"(?:[^"\\]|\\.)*"|'[^'\\]*')$""")

existing: dict[str, str] = {}
for line in Path(existing_path).read_text().splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    m = existing_re.match(line)
    if not m:
        sys.exit(3)
    value = m.group(2)
    if value[:1] in ("'", '"') and not closed_re.match(value):
        sys.exit(3)
    if m.group(1) in existing:    # repeated key: which one wins is not ours to guess
        sys.exit(3)
    if "$" in value:              # interpolation depends on line order we change
        sys.exit(3)
    existing[m.group(1)] = value

out: list[str] = []
seen: set[str] = set()
for line in Path(rendered_path).read_text().splitlines():
    m = line_re.match(line)
    if not m:
        out.append(line)
        continue
    key, value = m.group(1), m.group(2)
    seen.add(key)
    if key in existing:
        if key in answer_keys:
            if not value.strip():
                value = existing[key]
        else:
            value = existing[key]
    out.append(f"{key}={value}")

extras = [(k, v) for k, v in existing.items() if k not in seen]
if extras:
    out.append("")
    out.append("# --- kept from the previous file ---")
    out += [f"{k}={v}" for k, v in extras]
print("\n".join(out))
PY
}

# _accept_trust_dialog <claude_json> <project_dir>... -- sets
# projects[<dir>].hasTrustDialogAccepted=true for each dir and takes
# dashi-channel off its disabledMcpjsonServers; keeps every other key.
# Also approves external CLAUDE.md imports (hasClaudeMdExternalIncludesApproved
# + ...WarningShown): the agent CLAUDE.md sits above the git root and its
# @core/*.md and @~/.claude-lab/shared/*.md are "external"; the approval
# dialog is answered by channel-confirm's Enter = "No", and then every @import
# is silently skipped for the life of the install.
_accept_trust_dialog() {
    as_agent python3 - "$@" <<'PY'
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

path, projects_to_trust = Path(sys.argv[1]), sys.argv[2:]
data: dict = {}
mode = 0o600
if path.exists():
    try:
        data = json.loads(path.read_text() or "{}")
    except json.JSONDecodeError as exc:
        sys.exit(f"{path}: not valid JSON ({exc}); left untouched")
    if not isinstance(data, dict):
        sys.exit(f"{path}: top level is not an object; left untouched")
    mode = path.stat().st_mode & 0o777
    backup = path.with_name(path.name + ".bak-install")
    if not backup.exists():
        shutil.copy2(path, backup)

projects = data.setdefault("projects", {})
if not isinstance(projects, dict):
    sys.exit(f"{path}: 'projects' is not an object; left untouched")
for project in projects_to_trust:
    entry = projects.setdefault(project, {})
    if not isinstance(entry, dict):
        sys.exit(f"{path}: projects[{project}] is not an object; left untouched")
    entry["hasTrustDialogAccepted"] = True
    entry["hasClaudeMdExternalIncludesApproved"] = True
    entry["hasClaudeMdExternalIncludesWarningShown"] = True
    disabled = entry.get("disabledMcpjsonServers")
    if isinstance(disabled, list) and "dashi-channel" in disabled:
        entry["disabledMcpjsonServers"] = [s for s in disabled if s != "dashi-channel"]
# First TUI start otherwise stops on the theme picker, which nobody answers.
data.setdefault("hasCompletedOnboarding", True)

fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".claude.json.")
with os.fdopen(fd, "w") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
os.chmod(tmp, mode)
os.replace(tmp, path)
PY
}

# _approve_channel_mcp <settings.local.json>... -- in each file: dashi-channel and
# the four gbrain-* servers into enabledMcpjsonServers, out of
# disabledMcpjsonServers (repairs a first start that rejected them); every other
# key kept. Mirrors the live agents. gbrain-* land in the workspace .mcp.json on
# intensive day 3; until then a listed name without a server is ignored by claude,
# and without it the Enter from channel-confirm rejects them on the first restart.
_approve_channel_mcp() {
    as_agent python3 - "$@" <<'PY'
import json
import os
import sys
import tempfile
from pathlib import Path

SERVERS = ["dashi-channel", "gbrain-memory", "gbrain-recall", "gbrain-swarm", "gbrain-tasks"]
for arg in sys.argv[1:]:
    path = Path(arg)
    data: dict = {}
    mode = 0o600    # new file: private; an existing one keeps its own mode
    if path.exists():
        mode = path.stat().st_mode & 0o777
        try:
            data = json.loads(path.read_text() or "{}")
        except json.JSONDecodeError as exc:
            sys.exit(f"{path}: not valid JSON ({exc}); left untouched")
        if not isinstance(data, dict):
            sys.exit(f"{path}: top level is not an object; left untouched")
    enabled = data.get("enabledMcpjsonServers", [])
    disabled = data.get("disabledMcpjsonServers", [])
    if not isinstance(enabled, list) or not isinstance(disabled, list):
        sys.exit(f"{path}: MCP server lists are not arrays; left untouched")
    enabled.extend(s for s in SERVERS if s not in enabled)
    data["enabledMcpjsonServers"] = enabled
    if any(s in SERVERS for s in disabled):
        data["disabledMcpjsonServers"] = [s for s in disabled if s not in SERVERS]
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".settings.local.")
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    os.chmod(tmp, mode)
    os.replace(tmp, path)
PY
}

# _write_if_absent SRC DST MODE -- write_as_user, but an existing file wins
# (the agent's CLAUDE.md and memory survive a re-run of the installer).
_write_if_absent() {
    if [[ -e "$2" ]]; then
        return 0
    fi
    write_as_user "$@"
}

# _brief_line -- the role's pointer to the client's brief and calls (BRIEF_DIR), or the mark that none was given.
_brief_line() {
    if [[ -n "$BRIEF_DIR" ]]; then
        printf -- '- Где бриф и созвоны клиента: %s (первоисточники; открывай Read, когда задача касается клиента, его продукта или договорённостей)' "$BRIEF_DIR"
    else
        printf -- '- Бриф не передан: первоисточников клиента на сервере нет, договорённости спрашивай у владельца.'
    fi
}

# render_agent_claude_md <dst> -- the main agent's CLAUDE.md from the install data (--solo: the
# solo template, no team and no code rules: the soul is the role).
render_agent_claude_md() {
    local tpl="${TEMPLATES_DIR}/CLAUDE.md"
    [[ "${SOLO:-0}" == "1" ]] && tpl="${TEMPLATES_DIR}/solo/CLAUDE.md"
    render_template "$tpl" "$1" \
        AGENT_NAME "$MAIN_AGENT_NAME" \
        AGENT_ROLE "operator's daily AI assistant" \
        USER_NAME  "$OPERATOR_NAME" \
        LANGUAGE   "$OPERATOR_LANGUAGE" \
        TIMEZONE   "$OPERATOR_TIMEZONE" \
        BRIEF_LINE "$([[ "${SOLO:-0}" == "1" && -z "$BRIEF_DIR" ]] || _brief_line)"
}

# _write_agent_workspace <wsroot> [jarvis|coder] -- lays down CLAUDE.md + core/ tree for
# Jarvis (default) or Coder (templates/coder-CLAUDE.md + templates/coder-rules.md).
# Matches prod smoke-check #5: ls ~/.claude-lab/jarvis/.claude/ must show
# CLAUDE.md, USER.md (under core/), skills/.
_write_agent_workspace() {
    local ws="$1" kind="${2:-jarvis}"

    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" \
        "$ws" \
        "${ws}/core" \
        "${ws}/core/hot" \
        "${ws}/core/warm" \
        "${ws}/skills" \
        "${ws}/logs"

    # CLAUDE.md (top-level)
    local claude_md_tmp
    claude_md_tmp=$(mktemp)
    TMPFILES+=("$claude_md_tmp")
    if [[ "$kind" == coder ]]; then
        render_template "${TEMPLATES_DIR}/coder-CLAUDE.md" "$claude_md_tmp" \
            USER_NAME   "$OPERATOR_NAME" \
            LANGUAGE    "$OPERATOR_LANGUAGE" \
            TIMEZONE    "$OPERATOR_TIMEZONE" \
            USER        "$AGENT_USER" \
            CONFIG_ROOT "$CONFIG_ROOT" \
            AGENT_NAME  "$MAIN_AGENT_NAME" \
            DOCTOR_NAME "$DOCTOR_NAME"
    else
        render_agent_claude_md "$claude_md_tmp"
    fi
    _write_if_absent "$claude_md_tmp" "${ws}/CLAUDE.md" 0644

    # core/USER.md -- operator profile; a name given at install is the main agent's chosen name (skill onboarding)
    local user_tmp name_line=""
    [[ "$MAIN_AGENT_NAME" == "Jarvis" || "$kind" == coder ]] || name_line="**Имя агента:** ${MAIN_AGENT_NAME}"$'\n'
    user_tmp=$(mktemp)
    TMPFILES+=("$user_tmp")
    cat > "$user_tmp" <<UEOF
# USER.md -- Operator profile
<!-- onboarding:installer-default -->

**Name:** ${OPERATOR_NAME}
**Timezone:** ${OPERATOR_TIMEZONE}
**Preferred language:** ${OPERATOR_LANGUAGE}
${name_line}
## Notes
- Edit this file freely -- the agent reads it on every start.
UEOF
    _write_if_absent "$user_tmp" "${ws}/core/USER.md" 0644

    # core/rules.md
    local rules_tmp
    rules_tmp=$(mktemp)
    TMPFILES+=("$rules_tmp")
    cat > "$rules_tmp" <<'REOF'
# Rules

- Ask before destructive operations (rm -rf, DROP TABLE, sudo on shared infra).
- Never commit secrets. Never print tokens/keys in plain text.
- On each correction of the owner: one feedback note in auto memory + one line in MEMORY.md (route and command: ~/.claude-lab/shared/team-rules.md, «Memory»). Not here, not in LEARNINGS.md.
- Prefer small, reversible changes.

## One reply per question

- На один вопрос человека одно сообщение. Промежуточные статусы человеку не слать. Итог «готово» один раз, в конце.
- Уже ответил по теме: дополнение только если появилось новое. Повторять «готово» другими словами нельзя.
- Побудка из группы = ответ в группу, в личку тот же ответ не дублировать.
- Отправил человеку сообщение из handoff = сразу вычеркни этот пункт в handoff, в том же ходе.
- После рестарта, прежде чем отправлять что-то из handoff, открой этот чат и проверь, не ушло ли уже. Ушло = вычеркни, не повторяй.
REOF
    if [[ "$kind" == coder ]]; then
        render_template "${TEMPLATES_DIR}/coder-rules.md" "$rules_tmp" \
            TIMEZONE "$OPERATOR_TIMEZONE" \
            USER     "$AGENT_USER"
    fi
    if [[ "$kind" != coder && "$SOLO" == "1" ]]; then
        # --solo: the global already says «да» before deleting, secrets and the correction route (rules 9-13,
        # RED); this file keeps only the owner's corrections and the one-reply rule, in fewer bytes per turn.
        cat > "$rules_tmp" <<'SREOF'
# Rules

- On each correction of the owner: one line here, in this file, in the same turn (rule 12).

## Один ответ на вопрос

- На вопрос одно сообщение, без промежуточных статусов; «готово» один раз в конце, другими словами не повторяешь.
- Побудка из группы: ответ в группу, не в личку.
- Меняешь маленькими обратимыми шагами.
- Отправил пункт из handoff: вычеркни его в том же ходе. После рестарта сначала проверь чат, не ушло ли уже.
SREOF
    fi
    _write_if_absent "$rules_tmp" "${ws}/core/rules.md" 0644
    if [[ "$kind" != coder && "$SOLO" == "1" ]]; then
        _azv_fix_file rules "${ws}/core/rules.md"
    fi

    # Stub cold memory + hot/warm files so @includes in CLAUDE.md resolve.
    local stub_tmp
    stub_tmp=$(mktemp)
    TMPFILES+=("$stub_tmp")

    printf '# MEMORY.md\n\nLong-term notes.\n' > "$stub_tmp"
    _write_if_absent "$stub_tmp" "${ws}/core/MEMORY.md" 0644

    if [[ "$kind" != coder && "$SOLO" == "1" ]]; then
        # One carrier for the owner's corrections in --solo: core/rules.md (owner-work rule 12).
        printf '# LEARNINGS.md\n\nПоправки владельца сюда не пишутся: строкой в core/rules.md (правило 12).\n' > "$stub_tmp"
    else
        printf '# LEARNINGS.md\n\nOne line per correction.\n' > "$stub_tmp"
    fi
    _write_if_absent "$stub_tmp" "${ws}/core/LEARNINGS.md" 0644

    printf '# recent.md -- full journal (NOT in @include)\n' > "$stub_tmp"
    _write_if_absent "$stub_tmp" "${ws}/core/hot/recent.md" 0644

    printf '# handoff.md -- open items only (@include)\n\nClosed items leave one line in core/warm/decisions.md; "Last 15 actions" go to core/archive/last-actions.md.\n' > "$stub_tmp"
    _write_if_absent "$stub_tmp" "${ws}/core/hot/handoff.md" 0644

    printf '# decisions.md -- last 14 days of decisions (@include)\n' > "$stub_tmp"
    _write_if_absent "$stub_tmp" "${ws}/core/warm/decisions.md" 0644

    # The owner's business knowledge: the main agent runs the full onboarding (skills/onboarding) into it.
    [[ "$kind" == coder ]] || _write_knowledge_skeleton
}

# _write_knowledge_skeleton -- ~/knowledge/: one folder per brief block A-I + istochniki/ keisy/ media/, a README
# index, the sources register and open-questions.md (skills/onboarding/references/brief-bank.md, section 3).
# Shared by every role (same user), already in the memory backup. Only what is missing is created: an existing
# dir keeps its mode and owner, an existing file its text; a symlink anywhere on the way = nothing written.
KNOWLEDGE_BLOCKS=(01-lichnost 02-produkty 03-klienty 04-konkurenty 05-kontent-ton 06-prodazhi 07-cifry-celi 08-tabu
                  09-komanda)
_write_knowledge_skeleton() {
    local kd="${AGENT_HOME}/knowledge" d tmp
    for d in "$kd" "${kd}/istochniki" "${kd}/keisy" "${kd}/media" "${KNOWLEDGE_BLOCKS[@]/#/${kd}/}"; do
        if [[ -L "$d" ]]; then
            warn "${d} is a symlink -- knowledge/ skeleton not written."
            return 0
        fi
        if [[ ! -d "$d" ]] && { [[ -e "$d" ]] || ! install -d -m 0700 -o "$AGENT_USER" -g "$AGENT_USER" "$d"; }; then
            warn "${d} is not a directory and cannot be created -- knowledge/ skeleton not written."
            return 0
        fi
    done
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    cat >"$tmp" <<'KEOF'
# knowledge/ -- бизнес владельца

Знания о бизнесе владельца для всей команды. Заполняет основной агент по навыку `onboarding`
(справочник `skills/onboarding/references/brief-bank.md`); остальные роли читают отсюда и
не переспрашивают. Каждый факт: одна строка, в конце источник и дата. Неподтверждённое помечено
«черновик из материалов».

| Папка | Что внутри |
|---|---|
| `istochniki/` | сырьё как прислали; реестр в `istochniki/README.md` |
| `01-lichnost/` | путь, регалии, роль и образ, методика (`methodika.md`), убеждения |
| `02-produkty/` | продукты, тарифы, цены (публичная / только на созвоне), ёмкость |
| `03-klienty/` | портрет, сегменты, боли, желания, возражения и ответы, частые вопросы |
| `04-konkurenty/` | конкуренты ссылками, что нравится и нет, референсы и антиреференсы |
| `05-kontent-ton/` | зачем соцсети, аккаунты, лучшие и худшие ролики, форматы, визуал |
| `06-prodazhi/` | путь клиента, переписка, созвон, воронки, лид-магниты, что пробовали |
| `07-cifry-celi/` | точка А с датой, заявки и продажи, цель на 3 месяца, календарь |
| `08-tabu/` | табу, нельзя обещать, закрытое личное, согласия на кейсы |
| `09-komanda/` | люди и роли, согласование, часовые пояса, где общаться |
| `keisy/` | кейсы и отзывы, поле «можно публично: да / нет / без лица» |
| `media/` | индекс фото и видео владельца в `media/README.md` |
| `open-questions.md` | что не выяснено, кому задать, когда спросили |

Секретов, паролей, реквизитов, паспортных данных и телефонов здесь нет.
KEOF
    _write_if_absent "$tmp" "${kd}/README.md" 0600
    printf '# Реестр источников

| Файл | Дата | Откуда | Что внутри | Разобран |
|---|---|---|---|---|
' >"$tmp"
    _write_if_absent "$tmp" "${kd}/istochniki/README.md" 0600
    printf '# Фото и видео владельца

| Что | Где лежит | Можно публиковать |
|---|---|---|
' >"$tmp"
    _write_if_absent "$tmp" "${kd}/media/README.md" 0600
    printf '# Открытые вопросы

| Вопрос | Блок | Кому задать | Когда спросили | Статус |
|---|---|---|---|---|
' >"$tmp"
    _write_if_absent "$tmp" "${kd}/open-questions.md" 0600
}

# =============================================================================
# STEP 7: INSTALL RICHARD
# =============================================================================

# render_richard_env <dst> -- Richard's .env: bot, owner, explicit model, his rules sources.
render_richard_env() {
    render_template "${TEMPLATES_DIR}/richard.env" "$1" \
        RICHARD_BOT_TOKEN    "$RICHARD_BOT_TOKEN" \
        RICHARD_BOT_USERNAME "$RICHARD_BOT_USERNAME" \
        TG_USER_ID           "$TG_USER_ID" \
        USER                 "$AGENT_USER" \
        DOCTOR_MODEL         "$DOCTOR_MODEL" \
        RICHARD_HOME         "$RICHARD_HOME"
}

# _doctor_main_agent <line|restart|handoff|skills> -- for templates/richard-DOCTOR.md (#2068 G4): who the main agent of THIS install
# is (_team_main_role: Jarvis, or the first chosen of lead / coder / auditor), its unit and folder (line); how the
# doctor restarts it (restart: whole lines with their newline, empty when there is nobody to restart). Jarvis renders
# exactly as before, plus its GPT unit on a TEAM install.
_doctor_main_agent() {
    local gpt="" role
    role=$(_team_main_role)
    if [[ "$1" == line ]]; then
        case "$role" in
            jarvis) dual_engine_wanted && gpt=" (в режиме GPT \`${MAIN_GPT_UNIT}\`)"
                    printf '%s: основной агент владельца, служба `%s`%s, рабочая папка\n  `%s/.claude-lab/jarvis/.claude/`.' \
                        "$MAIN_AGENT_NAME" "$JARVIS_UNIT" "$gpt" "$AGENT_HOME" ;;
            lead) printf 'Руководитель: основной агент владельца, служба `%s` (движок GPT; на движке Claude `%s`),\n  его папка `%s`.' \
                        "$LEAD_UNIT" "$LEAD_CLAUDE_UNIT" "$(lead_hermes_home)" ;;
            coder) dual_engine_wanted && gpt=" (в режиме GPT \`${CODER_GPT_UNIT}\`)"
                   printf 'Coder: основной агент владельца, служба `%s`%s, рабочая папка\n  `%s/.claude-lab/coder/.claude/`.' \
                        "$CODER_UNIT" "$gpt" "$AGENT_HOME" ;;
            auditor) printf 'Auditor: основной агент владельца, служба `%s`, его папка `%s`.' "$AUDITOR_UNIT" "$(auditor_hermes_home)" ;;
            *) printf 'Других агентов, кроме тебя, на этом сервере сейчас нет.' ;;
        esac
        return 0
    fi
    if [[ "$1" == handoff || "$1" == skills ]]; then
        local ws=""
        case "$role" in
            jarvis) ws="${AGENT_HOME}/.claude-lab/jarvis/.claude" ;;
            coder) ws="${AGENT_HOME}/.claude-lab/coder/.claude" ;;
        esac
        if [[ "$1" == handoff ]]; then
            case "$role" in
                jarvis|coder) printf '`%s/core/hot/handoff.md`' "$ws" ;;
                lead) printf '`%s/handoff.md`' "$(lead_hermes_home)" ;;
                auditor) printf '`%s/handoff.md`' "$(auditor_hermes_home)" ;;
                *) printf 'основного агента на сервере нет' ;;
            esac
        else
            case "$role" in
                jarvis|coder) printf '`%s/skills-index.md` (движок GPT: инструмент `skills_list`)' "$ws" ;;
                *) printf 'инструмент `skills_list`, затем `skill_view`' ;;
            esac
        fi
        return 0
    fi
    case "$role" in
        jarvis|coder)
            local u=$JARVIS_UNIT; [[ "$role" == coder ]] && u=$CODER_UNIT
            printf -- '- Перезапуск основного агента: `echo %s > /tmp/channel-restart-request` (сторож перезапустит,\n  когда его ход закончится). Прямой `systemctl restart %s` только если очередь не сработала\n  за 2 минуты.\n' "$role" "$u" ;;
        lead) printf -- '- Перезапуск Руководителя очередью сторожа не делается: называешь владельцу точную команду\n  `sudo systemctl restart %s` (в режиме Claude `%s`) и ждёшь, пока он её выполнит.\n' \
                    "$LEAD_UNIT" "$LEAD_CLAUDE_UNIT" ;;
        auditor) printf -- '- Перезапуск Аудитора: называешь владельцу точную команду `sudo systemctl restart %s` и ждёшь.\n' "$AUDITOR_UNIT" ;;
    esac
}

# render_doctor_role <dst> -- the doctor's role file: the client's agent names come from this install.
render_doctor_role() {
    local restart
    restart="$(_doctor_main_agent restart; printf x)"; restart=${restart%x}
    render_template "${TEMPLATES_DIR}/richard-DOCTOR.md" "$1" \
        MAIN_LINE "$(_doctor_main_agent line)" \
        MAIN_RESTART "$restart" \
        MAIN_HANDOFF "$(_doctor_main_agent handoff)" \
        MAIN_SKILLS  "$(_doctor_main_agent skills)" \
        DOCTOR_NAME "$DOCTOR_NAME" \
        AGENT_NAME  "$MAIN_AGENT_NAME" \
        AGENT_UNIT  "$JARVIS_UNIT" \
        USER_NAME   "$OPERATOR_NAME" \
        TIMEZONE    "$OPERATOR_TIMEZONE" \
        HOME        "$AGENT_HOME" \
        LIB         "$GUARD_LIB_DIR"
}

install_richard() {
    step 7 "Installing Richard (claude-code-telegram)"
    if [[ "$RICHARD_SKIPPED" == "1" ]]; then
        warn "Richard skipped: --solo without his bot token."
        return 0
    fi

    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$RICHARD_HOME"

    local venv="${RICHARD_HOME}/venv"
    if [[ ! -x "${venv}/bin/python" ]]; then
        sudo -u "$AGENT_USER" -H -- env -C "$RICHARD_HOME" python3 -m venv "$venv"
    fi

    sudo -u "$AGENT_USER" -H -- env -C "$RICHARD_HOME" "${venv}/bin/pip" install --upgrade pip --quiet
    sudo -u "$AGENT_USER" -H -- env -C "$RICHARD_HOME" "${venv}/bin/pip" install "$RICHARD_REPO_SPEC" --quiet

    if [[ ! -x "${venv}/bin/claude-telegram-bot" ]]; then
        die "Richard install did not produce 'claude-telegram-bot' binary in ${venv}/bin/."
    fi

    # Launcher that masks the bot token in every log line: httpx logs the
    # api.telegram.org/bot<TOKEN>/... URL at INFO and the unit sends stdout to
    # journald. Kept outside site-packages, so a pip upgrade does not undo it.
    [[ -f "${TEMPLATES_DIR}/richard-launch.py" ]] || die "Template not found: ${TEMPLATES_DIR}/richard-launch.py"
    install -d -m 0755 -o root -g root "${RICHARD_HOME}/launch"
    install -m 0644 -o root -g root "${TEMPLATES_DIR}/richard-launch.py" \
        "${RICHARD_HOME}/launch/richard_launch.py"

    # Doctor's role (names, powers, report form): root-owned, read by the launcher into his
    # system prompt, so it holds whatever directory his sessions run in.
    local role_tmp
    role_tmp=$(mktemp)
    TMPFILES+=("$role_tmp")
    render_doctor_role "$role_tmp"
    install -m 0644 -o root -g root "$role_tmp" "${RICHARD_HOME}/DOCTOR.md"

    # .env
    local env_tmp
    env_tmp=$(mktemp)
    render_richard_env "$env_tmp"
    # Re-run (migration): an Enter on the token / id questions must not
    # blank a working Richard -- merge with the existing .env, back it up.
    local richard_env="${RICHARD_HOME}/.env"
    if [[ -f "$richard_env" ]]; then
        local merged_tmp
        merged_tmp=$(mktemp)
        TMPFILES+=("$merged_tmp")
        local merge_rc=0
        # The model is an answer only when given this run; otherwise a hand-set one stays.
        local answers=TELEGRAM_BOT_TOKEN,TELEGRAM_BOT_USERNAME,ALLOWED_USERS
        [[ "$(env_value DOCTOR_MODEL)" == "$DOCTOR_MODEL" ]] && answers+=",CLAUDE_MODEL"
        merge_env_file "$env_tmp" "$richard_env" "$answers" >"$merged_tmp" \
            || merge_rc=$?
        if [[ "$merge_rc" -eq 3 ]]; then
            warn "${richard_env} has lines the installer cannot merge safely -- left as it is (edit it by hand if needed)."
            cp "$richard_env" "$merged_tmp"
        elif [[ "$merge_rc" -ne 0 ]]; then
            die "Could not merge ${richard_env}."
        fi
        if ! cmp -s "$merged_tmp" "$richard_env"; then
            install -m 0600 -o "$AGENT_USER" -g "$AGENT_USER" \
                "$richard_env" "${richard_env}.bak-$(date +%Y%m%d-%H%M%S)"
        fi
        mv "$merged_tmp" "$env_tmp"
    fi
    install_as_user "$env_tmp" "$richard_env" "$AGENT_USER" 0600
    rm -f "$env_tmp"

    # systemd unit
    local unit_tmp
    unit_tmp=$(mktemp)
    render_template "${TEMPLATES_DIR}/claude-richard.service" "$unit_tmp" \
        USER "$AGENT_USER"
    _first_engine_unit_token "$unit_tmp" || die "Could not name the Claude token file in claude-richard.service."
    install -m 0644 -o root -g root "$unit_tmp" /etc/systemd/system/claude-richard.service
    rm -f "$unit_tmp"

    ok "Richard installed at ${RICHARD_HOME}"
}

# =============================================================================
# STEP 8: GLOBAL ~/.claude/ (OAuth creds live here, shared by Jarvis + Richard)
# =============================================================================

# Starter agent rules: one source, templates/AGENT-RULES-STARTER.md, appended
# to the global CLAUDE.md between these markers (fresh install and re-run alike).
readonly STARTER_RULES_BEGIN='<!-- agent-rules-starter:begin -->'
readonly STARTER_RULES_END='<!-- agent-rules-starter:end -->'
# Phrase of rule 4; a file that already has it carries the rules in some form.
readonly STARTER_RULES_PROBE='Понял так'

# _starter_rules_block -- prints the starter rules wrapped in the markers, with the
# trusted ids filled in: owner = TG_USER_ID (empty -> "владелец." without an id),
# supervisor = SUPERVISOR_TG_ID (empty -> its line is omitted). Ids are digits only.
_starter_rules_block() {
    local src="${TEMPLATES_DIR}/AGENT-RULES-STARTER.md" owner="${TG_USER_ID:-}" sup="${SUPERVISOR_TG_ID:-}"
    # --solo: rules 0 and 5-8 in the owner-work wording, no code rules 1-4 (a fresh file; an installed
    # one is converted by _azv_fix starter).
    [[ "${SOLO:-0}" == "1" ]] && src="${TEMPLATES_DIR}/solo/AGENT-RULES-STARTER.md"
    [[ -f "$src" ]] || die "Template not found: $src"
    [[ -z "$owner" || "$owner" =~ ^[0-9]+$ ]] || die "Telegram user ID must be a positive integer (got: ${owner})."
    [[ -z "$sup" || "$sup" =~ ^[0-9]+$ ]] || die "NEUROOTDEL_SUPERVISOR_TG_ID must be a positive integer (got: ${sup})."
    printf '\n%s\n' "$STARTER_RULES_BEGIN"
    awk -v owner="$owner" -v sup="$sup" '
        function put(s, key, val,    i) {
            while ((i = index(s, key)) > 0) s = substr(s, 1, i - 1) val substr(s, i + length(key))
            return s
        }
        index($0, "{{SUPERVISOR_TG_ID}}") && sup == "" { next }
        {
            line = $0
            if (owner == "") line = put(line, ", Telegram id {{OWNER_TG_ID}}", "")
            line = put(line, "{{OWNER_TG_ID}}", owner)
            line = put(line, "{{SUPERVISOR_TG_ID}}", sup)
            print line
        }' "$src"
    printf '%s\n' "$STARTER_RULES_END"
}

# ensure_starter_rules FILE -- for an already installed global CLAUDE.md:
# appends the starter rules when the file has neither the markers nor the
# rule-4 phrase. Backs the file up first and never rewrites the owner's text.
# Idempotent: a re-run finds the markers and does nothing.
ensure_starter_rules() {
    local dst
    dst=$(readlink -f -- "$1") || return 0
    [[ -f "$dst" ]] || return 0
    if grep -qF -- "$STARTER_RULES_BEGIN" "$dst" || grep -qF -- "$STARTER_RULES_PROBE" "$dst"; then
        return 0
    fi

    local tmp bak mode
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    cat -- "$dst" > "$tmp"
    # Keep the owner's last line intact when the file lacks a final newline.
    if [[ -s "$tmp" && -n "$(tail -c1 "$tmp")" ]]; then
        printf '\n' >> "$tmp"
    fi
    _starter_rules_block >> "$tmp"

    bak="${dst}.bak-$(date +%Y%m%d-%H%M%S)-starter-rules"
    cp -p -- "$dst" "$bak" || die "Cannot back up ${dst}; starter rules not added."
    mode=$(stat -c '%a' -- "$dst")
    write_as_user "$tmp" "$dst" "$mode"
    ok "Starter rules appended to ${dst} (backup: ${bak})."
}

# «Агент за вечер» (--solo): one agent-bot and no programmers. The solo texts differ from the full
# install in three files, all changed in place by _azv_fix (the full install keeps them as they are):
#   starter  global CLAUDE.md: code rules 1-4 of the starter block cut, rules 0 and 5-8 stay, its
#            header and closing line in the solo wording, the owner-work rules 9-13
#            (templates/AGENT-RULES-OWNER-WORK.md, their own markers) right after the block;
#   team     shared/team-rules.md: no «Skills first» (Superpowers is not installed), the owner's
#            correction goes as one line into core/rules.md (rule 12), not into auto memory;
#   rules    core/rules.md stub: its correction line points here, at core/rules.md.
readonly OWNER_WORK_BEGIN='<!-- agent-rules-owner-work:begin -->'
readonly OWNER_WORK_END='<!-- agent-rules-owner-work:end -->'
# Heading of rule 11; a file that already has it carries the block, pasted by hand.
readonly OWNER_WORK_PROBE='Тест глазами живого человека'

# _azv_fix <starter|team|rules> <in> <out> -- writes <in> with the solo texts into <out>. Only
# exact known lines are replaced; a line the owner edited stays as it is. rc 0 = written,
# 1 = nothing to change, other = error.
_azv_fix() {
    local tpl="${TEMPLATES_DIR}/AGENT-RULES-OWNER-WORK.md"
    [[ -f "$tpl" ]] || die "Template not found: $tpl"
    python3 - "$1" "$2" "$3" "$tpl" "$STARTER_RULES_BEGIN" "$STARTER_RULES_END" \
        "$OWNER_WORK_BEGIN" "$OWNER_WORK_END" "$OWNER_WORK_PROBE" "${TEMPLATES_DIR}/shared/team-rules.md" \
        "${TEMPLATES_DIR}/AGENT-RULES-STARTER.md" <<'PY3'
import re
import sys

kind, inp, out, tpl, s_begin, s_end, o_begin, o_end, probe, team_tpl, starter_tpl = sys.argv[1:12]
with open(inp, encoding="utf-8", newline="") as fh:
    lines = fh.read().splitlines(keepends=True)

STARTER_HEAD = ("Правила закрывают девять мест, где ИИ-агент обычно тупит.",
                "Правила закрывают места, где агент обычно тупит.")
STARTER_TAIL = (("**Правила работают, если:** в диффах меньше лишних изменений, реже приходится переписывать",
                 "переусложнённое, и вопросы задаются до работы, а не после переделки."),
                "Правила работают, если: меньше переделок, агент не трогает лишнего и помнит сказанное с первого раза.")
RULES_OLD = ("- On each correction of the owner: one feedback note in auto memory + one line in MEMORY.md "
             "(route and command: ~/.claude-lab/shared/team-rules.md, «Memory»). Not here, not in LEARNINGS.md.")
RULES_NEW = ("- On each correction of the owner: one line here, in this file, in the same turn "
             "(route: ~/.claude-lab/shared/team-rules.md, «Memory»). Not in auto memory, not in LEARNINGS.md.")
TEAM_ROUTE_FIRST = "- The owner's correction has ONE route. Fix it, then: a feedback note in your auto memory + one line in"
TEAM_ROUTE_LAST = "  Not into core/rules.md, CLAUDE.md, LEARNINGS.md or a lessons file: one rule, one carrier."
TEAM_ROUTE_NEW = [
    "- The owner's correction has ONE route. Fix it, then, in the same turn: one short line in core/rules.md\n",
    "  (what to do from now on, in the owner's words) and answer «Записал в правила».\n",
    "  Not into auto memory, CLAUDE.md, LEARNINGS.md or a lessons file: one rule, one carrier.\n",
]
TEAM_CANCEL_PREFIX = "- Cancel: a new note with `--cancels <old slug>`"
TEAM_SKILLS = "## Skills first"
TEAM_CANCEL_NEW = "- Cancel: rewrite or delete that line in core/rules.md («отменяет X»).\n"
# Rule 8 «Решаю сам» and the team «Thinking» line push the solo agent to decide and argue; the solo
# texts say the same as rule 9: do what was asked, an idea is one line after the task.
STARTER_R8 = "## 8. "
STARTER_R8_OWNER = "- К владельцу идёшь только с "
STARTER_R8_LEGACY = "- К владельцу идёшь только с тремя вещами: деньги, доступы, обещания клиентам и людям."
STARTER_R8_FREE = "  Новую строку с его поправкой в core/rules.md пишешь без вопроса."
SOLO_R8 = [
    "## 8. Что решаешь сам\n",
    "\n",
    "- Внутри поручения сам решаешь, как его сделать: порядок шагов и как проверить. По таким мелочам\n",
    "  владельца не дёргаешь.\n",
    "- Что делать и что менять в его текстах и вещах, решает он (правило 9).\n",
    "\n",
]
TEAM_THINK_FIRST = "- The owner's idea or plan: your own assessment, the better option, a factual argument. Agree only with a"
TEAM_THINK_NEW = [
    "- The owner's request: do exactly what was asked (rule 9). Your own idea is one line after the task,\n",
    "  done only after «да».\n",
]


def eol(line: str) -> str:
    return line[len(line.rstrip("\r\n")):] or "\n"


def bare(line: str) -> str:
    return line.rstrip("\r\n")


def span(begin: str, end: str) -> tuple[int, int] | None:
    bs = [i for i, ln in enumerate(lines) if bare(ln) == begin]
    es = [i for i, ln in enumerate(lines) if bare(ln) == end]
    if len(bs) == 1 and len(es) == 1 and bs[0] < es[0]:
        return bs[0], es[0]
    return None


changed = False

if kind == "starter":
    sp = span(s_begin, s_end)
    if sp is not None:
        b, e = sp
        one = next((i for i in range(b + 1, e) if lines[i].startswith("## 1. ")), None)
        five = None if one is None else next(
            (i for i in range(one + 1, e) if lines[i].startswith("## 5. ")), None)
        if one is not None and five is not None:
            del lines[one:five]
            changed = True
        b, e = span(s_begin, s_end)
        for i in range(b + 1, e):
            if bare(lines[i]) == STARTER_HEAD[0]:
                lines[i] = STARTER_HEAD[1] + eol(lines[i])
                changed = True
        for i in range(b + 1, e - 1):
            if bare(lines[i]) == STARTER_TAIL[0][0] and bare(lines[i + 1]) == STARTER_TAIL[0][1]:
                lines[i:i + 2] = [STARTER_TAIL[1] + eol(lines[i + 1])]
                changed = True
                break
        # Rule 8 as the template wrote it (up to the «---» before the closing line) -> the solo rule 8.
        with open(starter_tpl, encoding="utf-8") as fh:
            st = fh.read().splitlines()
        t8 = next((k for k, ln in enumerate(st) if ln.startswith(STARTER_R8)), None)
        t8_end = None if t8 is None else next((k for k in range(t8 + 1, len(st)) if st[k] == "---"), None)
        b, e = span(s_begin, s_end)
        r8 = next((i for i in range(b + 1, e) if lines[i].startswith(STARTER_R8)), None)
        if t8 is not None and t8_end is not None and r8 is not None:
            part = st[t8:t8_end]
            # An install before #1920 has rule 8 with the old «тремя вещами» line in place of the owner's
            # «да» list: the template part with that one line instead of the list (up to the blank line).
            # An install of the #1920 hooks branch: the list without the closing correction-line exception.
            parts = [part, [ln for ln in part if ln != STARTER_R8_FREE]]
            k = next((n for n, ln in enumerate(part) if ln.startswith(STARTER_R8_OWNER)), None)
            if k is not None:
                k_end = next((n for n in range(k + 1, len(part)) if not part[n].strip()), len(part))
                parts.append(part[:k] + [STARTER_R8_LEGACY] + part[k_end:])
            for cand in parts:
                if r8 + len(cand) < e and [bare(x) for x in lines[r8:r8 + len(cand)]] == cand:
                    lines[r8:r8 + len(cand)] = SOLO_R8
                    changed = True
                    break
    text = "".join(lines)
    # Present = both markers, or pasted by hand: the rule-11 heading and every heading 9-13.
    marked = o_begin in text and o_end in text
    pasted = probe in text and all(
        any(ln.startswith(f"## {n}. ") for ln in lines) for n in range(9, 14))
    if not marked and not pasted:
        with open(tpl, encoding="utf-8", newline="") as fh:
            block = fh.read()
        if not block.endswith("\n"):
            block += "\n"
        owner = ["\n", o_begin + "\n", block, o_end + "\n"]
        sp = span(s_begin, s_end)
        if sp is not None:
            lines[sp[1] + 1:sp[1] + 1] = owner
        else:
            if lines and not lines[-1].endswith("\n"):
                lines[-1] += "\n"
            lines += owner
        changed = True
elif kind == "rules":
    for i, ln in enumerate(lines):
        if bare(ln) == RULES_OLD:
            lines[i] = RULES_NEW + eol(ln)
            changed = True
elif kind == "team":
    # Only text exactly as the installer wrote it (template lines, {{X}} = any value) is replaced;
    # a part the owner edited stays as it is.
    with open(team_tpl, encoding="utf-8") as fh:
        tl = fh.read().splitlines()

    def tpl_part(first: str, stop) -> list[str]:
        i = next(k for k, ln in enumerate(tl) if ln.startswith(first))
        j = next(k for k in range(i + 1, len(tl) + 1) if k == len(tl) or stop(k, tl[k]))
        return tl[i:j]

    def pattern(t: str) -> re.Pattern[str]:
        parts = re.split(r"\{\{[A-Z_]+\}\}", t)
        return re.compile(".+?".join(re.escape(x) for x in parts) + r"\Z")

    def exact_at(i: int, part: list[str]) -> bool:
        return i + len(part) <= len(lines) and all(
            pattern(t).match(bare(lines[i + k])) for k, t in enumerate(part))

    skills = tpl_part(TEAM_SKILLS, lambda k, ln: ln.startswith("## "))
    route = tpl_part(TEAM_ROUTE_FIRST, lambda k, ln: bare(tl[k - 1]) == TEAM_ROUTE_LAST)
    cancel = tpl_part(TEAM_CANCEL_PREFIX, lambda k, ln: True)
    think = tpl_part(TEAM_THINK_FIRST, lambda k, ln: not ln.startswith("  "))
    t = next((i for i, ln in enumerate(lines) if bare(ln) == TEAM_THINK_FIRST), None)
    if t is not None:
        if exact_at(t, think):
            lines[t:t + len(think)] = TEAM_THINK_NEW
            changed = True
        else:
            print("team-rules: «Thinking» edited by the owner -- left as it is.", file=sys.stderr)
    h = next((i for i, ln in enumerate(lines) if bare(ln) == TEAM_SKILLS), None)
    if h is not None:
        if exact_at(h, skills):
            del lines[h:h + len(skills)]
            changed = True
        else:
            print("team-rules: «Skills first» edited by the owner -- left as it is.", file=sys.stderr)
    # The route and its «Cancel» line move together: both as written, or both left as they are.
    f = next((i for i, ln in enumerate(lines) if bare(ln) == TEAM_ROUTE_FIRST), None)
    c = next((i for i, ln in enumerate(lines) if ln.startswith(TEAM_CANCEL_PREFIX)), None)
    if f is not None or c is not None:
        if f is not None and c is not None and c > f and exact_at(f, route) and exact_at(c, cancel):
            lines[c] = TEAM_CANCEL_NEW
            lines[f:f + len(route)] = TEAM_ROUTE_NEW
            changed = True
        else:
            print("team-rules: the correction route or its «Cancel» line was edited by the owner -- "
                  "both left as they are.", file=sys.stderr)
else:
    sys.exit(2)

if not changed:
    sys.exit(1)
with open(out, "w", encoding="utf-8", newline="") as fh:
    fh.write("".join(lines))
PY3
}

# _azv_fix_tmp <kind> <file> -- the solo texts applied to a file the installer is about to write
# (fresh render, root's tmp); rc 0 also when there was nothing to change.
_azv_fix_tmp() {
    local out rc=0
    out=$(mktemp)
    TMPFILES+=("$out")
    _azv_fix "$1" "$2" "$out" || rc=$?
    [[ "$rc" -eq 1 ]] && return 0
    [[ "$rc" -eq 0 ]] || die "Cannot lay down the --solo texts (${1}) in ${2}."
    cat -- "$out" > "$2"
}

# _azv_fix_file <kind> <file> -- the solo texts in an installed file: read once as the agent
# user, backup next to it (.bak-<date>-owner-work), both written as the agent user, the rest of
# the text kept.
# A missing file is skipped; someone else's file (a link to /etc/...) stops. Idempotent.
_azv_fix_file() {
    local kind=$1 dst
    dst=$(readlink -f -- "$2") || return 0
    [[ -f "$dst" ]] || return 0
    # A link the agent user planted to someone else's file (/etc/...) is never rewritten as root.
    [[ "$(stat -c %U -- "$dst")" == "$AGENT_USER" ]] \
        || die "${dst} is not owned by ${AGENT_USER}; --solo texts not changed."

    local tmp bak_tmp bak mode rc=0
    tmp=$(mktemp)
    bak_tmp=$(mktemp)
    TMPFILES+=("$tmp" "$bak_tmp")
    # Read once, as the agent user: a file swapped for a link to a root-only file after the
    # check above is unreadable here, so no secret lands in the result or the backup.
    as_agent cat -- "$dst" > "$bak_tmp" || die "Cannot read ${dst} as ${AGENT_USER}; --solo texts not changed."
    _azv_fix "$kind" "$bak_tmp" "$tmp" || rc=$?
    [[ "$rc" -eq 1 ]] && return 0
    [[ "$rc" -eq 0 ]] || die "Cannot update ${dst} (rc=${rc}); file left as it was."

    # Backup and file are written AS THE AGENT USER (_agent_write): a symlink planted at either
    # name or a swapped parent dir can only point the write at the agent's own files.
    bak="${dst}.bak-$(date +%Y%m%d-%H%M%S)-owner-work"
    mode=$(stat -c '%a' -- "$dst")
    _agent_write "$bak_tmp" "$bak" "$mode" || die "Cannot back up ${dst}; --solo texts not changed."
    _agent_write "$tmp" "$dst" "$mode" || die "Cannot write ${dst} (backup: ${bak})."
    ok "--solo texts (${kind}) in ${dst} (backup: ${bak})."
}

# ensure_azv_owner_rules FILE -- the starter part of the above for an installed global CLAUDE.md.
ensure_azv_owner_rules() {
    _azv_fix_file starter "$1"
}

# RED secrets rule: passwords, keys, access and internal details go out only by
# the owner's decision. Its own block, so installs made before it get it too.
readonly RED_SECRETS_BEGIN='<!-- red-secrets-rule:begin -->'

# sha256 of the begin..end block of every earlier edition of templates/RED-SECRETS-RULE.md. The
# edition before the current one answered "уточню" even to the trusted (starter rules «Секреты»):
# a block still byte-identical to one of these is replaced by the current one; an edited one stays.
readonly RED_SECRETS_OLD_SHA256="942dd670dde3e00deec4328918e2f712833d0b27b1e3a7ead630de2ff2f21d34
56db8e4056bfbe7171b187bb695ba8a226d4e2cd2013b88b8dbe63c49c6433c8
c3f803a595808025a3be06853f4d5c4ec86d752a7857ec43b4920dfb10ea8548
4d3b60dd8802d160d025af787dcca2cd7db7604f34da7380f55ba1d114f12a8f"

# _red_secrets_upgrade <file> <template> <out> -- writes <file> with its block swapped for the
# template's block into <out>; rc 0 = written, 1 = nothing to upgrade (edited, ambiguous, current).
_red_secrets_upgrade() {
    RED_OLD="$RED_SECRETS_OLD_SHA256" python3 - "$@" <<'PY2'
import hashlib
import os
import sys

BEGIN, END = b"<!-- red-secrets-rule:begin -->", b"<!-- red-secrets-rule:end -->"


def span(data: bytes) -> tuple[int, int] | None:
    if data.count(BEGIN) != 1 or data.count(END) != 1:
        return None
    i, j = data.find(BEGIN), data.find(END)
    return (i, j + len(END)) if i < j else None


with open(sys.argv[1], "rb") as fh:
    cur = fh.read()
with open(sys.argv[2], "rb") as fh:
    tpl = fh.read()
cs, ts = span(cur), span(tpl)
if cs is None or ts is None:
    sys.exit(1)
old = set(os.environ["RED_OLD"].split())
if hashlib.sha256(cur[cs[0]:cs[1]]).hexdigest() not in old:
    sys.exit(1)
with open(sys.argv[3], "wb") as fh:
    fh.write(cur[:cs[0]] + tpl[ts[0]:ts[1]] + cur[cs[1]:])
PY2
}

# ensure_red_secrets_rule <CLAUDE.md> -- appends templates/RED-SECRETS-RULE.md
# once (backup first). A file that already has the marker keeps its block, unless the block is an
# untouched earlier edition (RED_SECRETS_OLD_SHA256): then it is swapped for the current one.
ensure_red_secrets_rule() {
    local dst src="${TEMPLATES_DIR}/RED-SECRETS-RULE.md"
    [[ -f "$src" ]] || die "Template not found: $src"
    dst=$(readlink -f -- "$1") || return 0
    [[ -f "$dst" ]] || return 0

    local tmp bak mode
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    if grep -qF -- "$RED_SECRETS_BEGIN" "$dst"; then
        _red_secrets_upgrade "$dst" "$src" "$tmp" || return 0
        bak="${dst}.bak-$(date +%Y%m%d-%H%M%S)-red-secrets"
        cp -p -- "$dst" "$bak" || die "Cannot back up ${dst}; RED secrets rule not updated."
        mode=$(stat -c '%a' -- "$dst")
        write_as_user "$tmp" "$dst" "$mode"
        ok "RED secrets rule updated to the current edition in ${dst} (backup: ${bak})."
        return 0
    fi
    cat -- "$dst" > "$tmp"
    if [[ -s "$tmp" && -n "$(tail -c1 "$tmp")" ]]; then
        printf '\n' >> "$tmp"
    fi
    cat -- "$src" >> "$tmp"

    bak="${dst}.bak-$(date +%Y%m%d-%H%M%S)-red-secrets"
    cp -p -- "$dst" "$bak" || die "Cannot back up ${dst}; RED secrets rule not added."
    mode=$(stat -c '%a' -- "$dst")
    write_as_user "$tmp" "$dst" "$mode"
    ok "RED secrets rule appended to ${dst} (backup: ${bak})."
}

# ensure_secret_guard_hook <settings.json> <guard.py> [owner_id] -- adds the PreToolUse hook
# that stops outbound messages carrying passwords/keys/tokens; idempotent by the
# script name, every other key kept, backup before the first change. With an owner id the
# hook runs as `python3 <guard> --owner <id>` (a reply to the owner's personal chat passes);
# an entry with another or no owner id is updated in place.
ensure_secret_guard_hook() {
    local dst=$1 guard=$2 owner=${3:-} tmp rc=0 mode=644
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    python3 - "$dst" "$guard" "$tmp" "$owner" <<'PY' || rc=$?
import json
import re
import sys
from pathlib import Path

path, guard, out, owner = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), sys.argv[4]
MATCHER = "mcp__dashi-channel__reply|mcp__dashi-channel__edit_message|mcp__gbrain-swarm__notify"
base = f"python3 {guard}"
cmd = base + (f" --owner {owner}" if re.fullmatch(r"[1-9][0-9]{0,19}", owner) else "")
data: dict = {}
if path.exists():
    try:
        data = json.loads(path.read_text() or "{}")
    except json.JSONDecodeError as exc:
        sys.exit(f"{path}: not valid JSON ({exc}); left untouched")
    if not isinstance(data, dict):
        sys.exit(f"{path}: top level is not an object; left untouched")
hooks = data.setdefault("hooks", {})
pre = hooks.setdefault("PreToolUse", []) if isinstance(hooks, dict) else None
if not isinstance(pre, list):
    sys.exit(f"{path}: hooks.PreToolUse is not an array; left untouched")
def guard_hooks(entry: object) -> list[dict]:
    """This guard's command hooks in an entry that covers every outbound tool."""
    if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
        return []
    if not set(MATCHER.split("|")) <= set(str(entry.get("matcher", "")).split("|")):
        return []
    return [h for h in entry["hooks"] if isinstance(h, dict) and h.get("type") == "command"
            and (str(h.get("command", "")).strip() == base
                 or str(h.get("command", "")).strip().startswith(f"{base} --owner "))]
mine = [h for e in pre for h in guard_hooks(e)]
if any(str(h.get("command", "")).strip() == cmd for h in mine):
    sys.exit(3)  # already wired with this owner
if mine:
    mine[0]["command"] = cmd
else:
    pre.append({"matcher": MATCHER, "hooks": [{"type": "command", "command": cmd, "timeout": 10}]})
out.write_text(json.dumps(data, indent=2) + "\n")
PY
    [[ $rc -eq 3 ]] && return 0
    [[ $rc -eq 0 ]] || return "$rc"
    if [[ -f "$dst" ]]; then
        mode=$(stat -c '%a' -- "$dst")
        [[ -f "${dst}.bak-install" ]] || cp -p -- "$dst" "${dst}.bak-install" || return 1
    fi
    write_as_user "$tmp" "$dst" "$mode"
}

# ensure_fact_gate_hook <settings.json> <gate.py> <owner_id|""> -- adds the PreToolUse
# hook that stops a reply to the owner carrying a number nobody checked in this turn
# (fact-number-gate.py); idempotent by the script path, every other key kept, backup
# before the first change. An entry with another owner id is updated in place.
ensure_fact_gate_hook() {
    local dst=$1 gate=$2 owner=$3 tmp rc=0 mode=644
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    python3 - "$dst" "$gate" "$owner" "$tmp" <<'PY' || rc=$?
import json
import sys
from pathlib import Path

path, gate, owner, out = Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4])
MATCHER = "mcp__dashi-channel__reply|mcp__dashi-channel__edit_message"
cmd = f"python3 {gate} agent" + (f" --owner {owner}" if owner else "")
data: dict = {}
if path.exists():
    try:
        data = json.loads(path.read_text() or "{}")
    except json.JSONDecodeError as exc:
        sys.exit(f"{path}: not valid JSON ({exc}); left untouched")
    if not isinstance(data, dict):
        sys.exit(f"{path}: top level is not an object; left untouched")
hooks = data.setdefault("hooks", {})
pre = hooks.setdefault("PreToolUse", []) if isinstance(hooks, dict) else None
if not isinstance(pre, list):
    sys.exit(f"{path}: hooks.PreToolUse is not an array; left untouched")
mine = [h for e in pre if isinstance(e, dict) and isinstance(e.get("hooks"), list)
        and set(MATCHER.split("|")) <= set(str(e.get("matcher", "")).split("|"))
        for h in e["hooks"] if isinstance(h, dict) and h.get("type") == "command"
        and str(h.get("command", "")).strip().startswith(f"python3 {gate} ")]
if any(str(h.get("command", "")).strip() == cmd for h in mine):
    sys.exit(3)  # already wired with this owner
if mine:
    mine[0]["command"] = cmd
else:
    pre.append({"matcher": MATCHER, "hooks": [{"type": "command", "command": cmd, "timeout": 10}]})
out.write_text(json.dumps(data, indent=2) + "\n")
PY
    [[ $rc -eq 3 ]] && return 0
    [[ $rc -eq 0 ]] || return "$rc"
    if [[ -f "$dst" ]]; then
        mode=$(stat -c '%a' -- "$dst")
        [[ -f "${dst}.bak-install" ]] || cp -p -- "$dst" "${dst}.bak-install" || return 1
    fi
    write_as_user "$tmp" "$dst" "$mode"
}

setup_global_claude() {
    step 8 "Setting up ${AGENT_HOME}/.claude/ (shared OAuth dir)"

    local claude_dir="${AGENT_HOME}/.claude"
    install -d -m 0700 -o "$AGENT_USER" -g "$AGENT_USER" "$claude_dir"
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "${claude_dir}/plugins"

    local settings_json="${claude_dir}/settings.json"
    if [[ ! -f "$settings_json" ]]; then
        local tmp
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        cat > "$tmp" <<'SJEOF'
{
  "env": {
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "400000"
  },
  "permissions": {
    "allow": [
      "Bash(npm:*)", "Bash(node:*)", "Bash(git:*)",
      "Bash(python3:*)", "Bash(pip3:*)",
      "Bash(cat:*)", "Bash(ls:*)", "Bash(mkdir:*)",
      "Bash(chmod:*)", "Bash(echo:*)",
      "Read", "Write", "Edit"
    ]
  }
}
SJEOF
        write_as_user "$tmp" "$settings_json" 0644
    fi

    local guard="${claude_dir}/hooks/secret-outbound-guard.py"
    [[ -f "${TEMPLATES_DIR}/secret-outbound-guard.py" ]] \
        || die "Template not found: ${TEMPLATES_DIR}/secret-outbound-guard.py"
    if ! cmp -s -- "${TEMPLATES_DIR}/secret-outbound-guard.py" "$guard"; then
        if [[ -f "$guard" ]]; then
            cp -p -- "$guard" "${guard}.bak-$(date +%Y%m%d-%H%M%S)" \
                || die "Cannot back up ${guard}; guard not updated."
        fi
        write_as_user "${TEMPLATES_DIR}/secret-outbound-guard.py" "$guard" 0755
    fi
    ensure_secret_guard_hook "$settings_json" "$guard" "${TG_USER_ID:-}" \
        || die "Cannot add the secret guard hook to ${settings_json}."

    # Hard numbers gate: a number the agent did not check in this turn never reaches the owner.
    local factgate="${claude_dir}/hooks/fact-number-gate.py"
    [[ -f "${TEMPLATES_DIR}/fact-number-gate.py" ]] \
        || die "Template not found: ${TEMPLATES_DIR}/fact-number-gate.py"
    if ! cmp -s -- "${TEMPLATES_DIR}/fact-number-gate.py" "$factgate"; then
        if [[ -f "$factgate" ]]; then
            cp -p -- "$factgate" "${factgate}.bak-$(date +%Y%m%d-%H%M%S)" \
                || die "Cannot back up ${factgate}; gate not updated."
        fi
        write_as_user "${TEMPLATES_DIR}/fact-number-gate.py" "$factgate" 0755
    fi
    ensure_fact_gate_hook "$settings_json" "$factgate" "${TG_USER_ID:-}" \
        || die "Cannot add the fact gate hook to ${settings_json}."

    local mcp_json="${claude_dir}/mcp.json"
    if [[ ! -f "$mcp_json" ]]; then
        local tmp
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        echo '{"mcpServers": {}}' > "$tmp"
        write_as_user "$tmp" "$mcp_json" 0644
    fi

    # Global CLAUDE.md -- loaded by every Claude Code session under the agent user.
    # Shared by Jarvis (chat agent) and Richard (server-doctor) so Richard is
    # not blind about the owner, language, and safety rules.
    local global_claude_md="${claude_dir}/CLAUDE.md"
    if [[ ! -f "$global_claude_md" ]]; then
        local tmp
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        local gtpl="${TEMPLATES_DIR}/global-CLAUDE.md"
        # --solo: a short owner-work global; the team one stays on disk as a reference (install_team_refs).
        [[ "$SOLO" == "1" ]] && gtpl="${TEMPLATES_DIR}/solo/global-CLAUDE.md"
        render_template "$gtpl" "$tmp" \
            USER       "$AGENT_USER" \
            USER_NAME  "$OPERATOR_NAME" \
            TG_ID      "$TG_USER_ID" \
            LANGUAGE   "$OPERATOR_LANGUAGE" \
            TIMEZONE   "$OPERATOR_TIMEZONE"
        _starter_rules_block >> "$tmp"
        if [[ "$SOLO" == "1" ]]; then
            _azv_fix_tmp starter "$tmp"
        fi
        write_as_user "$tmp" "$global_claude_md" 0644
    else
        ensure_starter_rules "$global_claude_md"
        if [[ "$SOLO" == "1" ]]; then
            ensure_azv_owner_rules "$global_claude_md"
        fi
    fi
    ensure_red_secrets_rule "$global_claude_md"

    fix_owner "$claude_dir"
    ok "${claude_dir} ready."
}

# =============================================================================
# STEP 9: SKILLS (6 from template + 4 bundled = 10)
# =============================================================================

install_skills() {
    if ! role_selected jarvis; then
        log "Skills: Jarvis is not among the chosen roles (${TEAM_ROLES_SEL}): no skills dir of his is created."
        return 0
    fi
    step 9 "Installing ${#SKILLS_FROM_TEMPLATE[@]} template + ${#SKILLS_FROM_INSTALLER[@]} bundled skills"

    local dst_parent="${AGENT_HOME}/.claude-lab/jarvis/.claude/skills"
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$dst_parent"

    local installed=()

    # Called in this shell, not in $(...): the clone dir must land in TMPDIRS of the
    # process whose EXIT trap removes it.
    local tpl_dir
    if fetch_template >/dev/null; then
        tpl_dir="$TEMPLATE_CLONE_DIR"
        local tpl_skills_root="${tpl_dir}/skills"
        [[ -d "$tpl_skills_root" ]] || tpl_skills_root="$tpl_dir"

        local name
        for name in "${SKILLS_FROM_TEMPLATE[@]}"; do
            local src="${tpl_skills_root}/${name}"
            if [[ ! -d "$src" ]]; then
                warn "Template skill '${name}' missing -- skipping."
                continue
            fi
            if install_skill_bundle "$src" "$dst_parent" "$name"; then
                installed+=("$name")
            fi
        done
    else
        warn "Template fetch failed -- template skills skipped."
    fi

    local skills_src
    if locate_installer_skills >/dev/null; then
        skills_src="$INSTALLER_SKILLS_DIR"
        local name
        for name in "${SKILLS_FROM_INSTALLER[@]}"; do
            local src="${skills_src}/${name}"
            if [[ ! -d "$src" ]]; then
                warn "Bundled skill '${name}' missing -- skipping."
                continue
            fi
            if install_skill_bundle "$src" "$dst_parent" "$name"; then
                installed+=("$name")
            fi
        done
    else
        warn "Installer skills dir not found -- bundled skills skipped."
    fi

    fix_owner "$dst_parent"
    link_skills_into_plugin "$dst_parent" "${AGENT_HOME}/.claude-lab/jarvis/.claude/dashi-plugin-claude-code"
    ok "Skills installed: ${installed[*]:-<none>} (${#installed[@]}/$(( ${#SKILLS_FROM_TEMPLATE[@]} + ${#SKILLS_FROM_INSTALLER[@]} )))"

    # Coder gets the same set in its own skills dir (a copy, so each agent may change its own).
    # Only missing skills are copied: a re-run never overwrites what the owner changed there.
    if [[ "$CODER_INSTALLED" == "1" ]]; then
        local coder_skills="${AGENT_HOME}/.claude-lab/coder/.claude/skills" copied=0 present=0
        install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$coder_skills"
        for name in "${installed[@]}"; do
            if [[ -e "${coder_skills}/${name}" ]]; then
                present=$((present + 1))
            elif install_skill_bundle "${dst_parent}/${name}" "$coder_skills" "$name"; then
                copied=$((copied + 1))
            fi
        done
        fix_owner "$coder_skills"
        link_skills_into_plugin "$coder_skills" "${AGENT_HOME}/.claude-lab/coder/.claude/dashi-plugin-claude-code"
        ok "Coder skills: ${copied} copied, ${present} already there (kept) in ${coder_skills}"
    fi
    install_skills_index
}

# skills_index_render <skills dir> <dst> -- one line per skill <skills dir>/<name>/SKILL.md: the name and the
# frontmatter description, trimmed to 160 chars. Dot dirs and <name>.prev of install_skill_bundle are skipped.
skills_index_render() {
    python3 - "$1" >"$2" <<'PY'
import re
import sys
from pathlib import Path

LIMIT = 160
BLOCK = {"", ">", "|", ">-", "|-", ">+", "|+"}


def description(md: Path) -> str:
    try:
        lines = md.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""
    if not lines or lines[0].strip() != "---":
        return ""
    parts: list[str] = []
    grab = False
    for ln in lines[1:]:
        if ln.strip() == "---":
            break
        if grab:
            if ln[:1] in (" ", "\t") or not ln.strip():
                parts.append(ln.strip())
                continue
            break
        m = re.match(r"description:\s*(.*)$", ln)
        if m:
            v = m.group(1).strip()
            if v not in BLOCK:
                parts.append(v)
            grab = True
    text = re.sub(r"\s+", " ", " ".join(p for p in parts if p)).strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        text = text[1:-1].strip()
    if len(text) > LIMIT:
        text = text[:LIMIT].rsplit(" ", 1)[0].rstrip(" ,.;:") + "…"
    return text


root = Path(sys.argv[1])
names = sorted(d.name for d in root.iterdir()
               if not d.name.startswith(".") and not d.name.endswith(".prev") and (d / "SKILL.md").is_file())
print("# Навыки (skills-index.md)\n")
print("Собирает установщик при установке и обновлении: правка руками перезапишется.")
print("Навык целиком: `skills/<имя>/SKILL.md`. Нужного нет, по порядку:")
print("1. индекс локального архива навыков, если он есть на сервере;")
print("2. skill-finder (skills.sh, со своей проверкой безопасности), ставишь только по слову владельца;")
print("3. не нашлось: предложи владельцу свой навык: делаете работу по шагам вместе, потом упаковываешь её")
print("   навыком `skill-creator`, даёшь имя и говоришь, как его вызывать.\n")
for n in names:
    d = description(root / n / "SKILL.md")
    print(f"- `{n}`: {d}" if d else f"- `{n}`")
if not names:
    print("- навыков нет")
PY
}

# install_skills_index -- skills-index.md beside the skills of Jarvis and of Coder (when its workspace is there),
# rewritten on every install and update: the route map of every role points at it.
install_skills_index() {
    local ws tmp
    for ws in "${AGENT_HOME}/.claude-lab/jarvis/.claude" "${AGENT_HOME}/.claude-lab/coder/.claude"; do
        [[ -d "${ws}/skills" ]] || continue
        if [[ -L "${ws}/skills-index.md" ]]; then
            warn "${ws}/skills-index.md is a symlink -- skills index not written."
            continue
        fi
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        if skills_index_render "${ws}/skills" "$tmp"; then
            write_as_user "$tmp" "${ws}/skills-index.md" 0644
        else
            warn "Skills index for ${ws} not built."
        fi
    done
}

# link_skills_into_plugin <skills_dir> <plugin_root>
# claude runs in <plugin_root>/plugin and takes the plugin git root as the
# project, so <workspace>/skills is never discovered. A symlink at
# <plugin_root>/.claude/skills attaches them. An existing real dir is kept.
link_skills_into_plugin() {
    local skills_dir=$1 plugin_root=$2
    local link="${plugin_root}/.claude/skills"
    [[ -d "$plugin_root" ]] || { warn "Plugin dir ${plugin_root} missing -- skills not linked into the session."; return 0; }
    if [[ -e "$link" && ! -L "$link" ]]; then
        warn "${link} is a real directory -- left as is; skills in ${skills_dir} may not be visible to Jarvis."
        return 0
    fi
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "${plugin_root}/.claude"
    ln -sfnT "$skills_dir" "$link"
    chown -h "${AGENT_USER}:${AGENT_USER}" "$link" 2>/dev/null || true
    log "Skills linked into the session: ${link} -> ${skills_dir}"
}

# =============================================================================
# STEP 10: SUPERPOWERS PLUGIN
# =============================================================================

# merge_json_file <file> <jq filter> [jq args...] -- applies the filter to a JSON
# object file owned by the agent user and writes it back only when it changed.
# A missing file starts as {}. A file that is not one JSON object is left as it is.
# The first change is backed up to <file>.bak-install.
merge_json_file() {
    local file=$1 filter=$2
    shift 2
    local tmp mode=0644
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    if [[ -e "$file" ]]; then
        if ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$file" >/dev/null 2>&1; then
            warn "${file} is not one JSON object -- left as it is."
            return 1
        fi
        mode=$(stat -c %a "$file")
        jq "$@" "$filter" "$file" > "$tmp" || { warn "jq failed on ${file} -- left as it is."; return 1; }
        if jq -e --slurpfile new "$tmp" '. == $new[0]' "$file" >/dev/null 2>&1; then
            return 0
        fi
        [[ -e "${file}.bak-install" ]] || cp -p "$file" "${file}.bak-install"
    else
        jq -n "$@" "{} | ${filter}" > "$tmp" || { warn "jq failed for new ${file}."; return 1; }
    fi
    write_as_user "$tmp" "$file" "$mode"
}

# enable_superpowers <checkout> -- switches the plugin ON for the agent user.
# Claude Code reads enabledPlugins in ~/.claude/settings.json; plugins/config.json
# alone (what earlier versions wrote) leaves the plugin installed but off.
# The checkout is registered as a local (directory) marketplace and installed
# through the CLI; settings.json gets the same two keys directly, so the plugin
# is on even when the CLI step failed. An explicit owner "false" is kept.
enable_superpowers() {
    local sp_dir=$1
    local manifest="${sp_dir}/.claude-plugin/marketplace.json"
    local settings="${AGENT_HOME}/.claude/settings.json"
    local installed="${AGENT_HOME}/.claude/plugins/installed_plugins.json"
    local claude_bin="${AGENT_HOME}/.local/bin/claude"
    local mname pname pid

    if [[ ! -f "$manifest" ]]; then
        warn "Superpowers checkout has no .claude-plugin/marketplace.json -- plugin NOT enabled."
        return 1
    fi
    mname=$(jq -er '.name' "$manifest" 2>/dev/null) || mname=""
    pname=$(jq -er '.plugins[0].name' "$manifest" 2>/dev/null) || pname=""
    if [[ ! "$mname" =~ ^[A-Za-z0-9._-]+$ || ! "$pname" =~ ^[A-Za-z0-9._-]+$ ]]; then
        warn "Superpowers marketplace.json has no usable names -- plugin NOT enabled."
        return 1
    fi
    pid="${pname}@${mname}"

    # Settings are checked BEFORE the CLI touches them: a broken file stays as it
    # is, and an owner "false" is never turned back on by `plugin install`.
    if [[ -e "$settings" ]] && ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$settings" >/dev/null 2>&1; then
        warn "${settings} is not one JSON object -- left as it is, ${pid} NOT enabled."
        return 1
    fi
    if [[ -e "$settings" ]] && jq -e --arg id "$pid" '.enabledPlugins[$id]? == false' "$settings" >/dev/null 2>&1; then
        warn "${pid} is set to false in ${settings} by the owner -- left off."
        return 0
    fi

    if [[ -x "$claude_bin" ]]; then
        as_agent "$claude_bin" plugin marketplace add "$sp_dir" --scope user >/dev/null 2>&1 \
            || log "claude plugin marketplace add: not added (already known or CLI refused)."
        if ! jq -e --arg id "$pid" '(.plugins[$id] // []) | any(.scope? == "user")' "$installed" >/dev/null 2>&1; then
            as_agent "$claude_bin" plugin install "$pid" --scope user >/dev/null 2>&1 \
                || warn "claude plugin install ${pid} failed -- enabling through settings.json only."
        fi
    else
        warn "claude CLI not found at ${claude_bin} -- enabling through settings.json only."
    fi

    merge_json_file "$settings" '
        .enabledPlugins = (.enabledPlugins // {})
        | (if .enabledPlugins | has($id) then . else .enabledPlugins[$id] = true end)
        | .extraKnownMarketplaces = (.extraKnownMarketplaces // {})
        | (if .extraKnownMarketplaces | has($m) then .
           else .extraKnownMarketplaces[$m] = {source: {source: "directory", path: $p}} end)' \
        --arg id "$pid" --arg m "$mname" --arg p "$sp_dir" \
        || { warn "Could not write ${settings} -- ${pid} NOT enabled."; return 1; }

    if jq -e --arg id "$pid" '.enabledPlugins[$id] == true' "$settings" >/dev/null 2>&1; then
        ok "Superpowers enabled: ${pid} (enabledPlugins in ${settings})."
    else
        warn "${pid} is set to false in ${settings} by the owner -- left off."
    fi
}

install_superpowers() {
    step 10 "Installing Superpowers plugin @ ${SUPERPOWERS_SHA:0:8}"

    local plugins_dir="${AGENT_HOME}/.claude/plugins"
    local sp_dir="${plugins_dir}/superpowers"
    local cfg="${plugins_dir}/config.json"

    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$plugins_dir"

    if [[ -d "$sp_dir" ]]; then
        log "Superpowers already present -- pinning SHA."
        as_agent git -C "$sp_dir" fetch --depth=1 origin "$SUPERPOWERS_SHA" 2>/dev/null \
            || warn "Superpowers fetch failed -- keeping existing checkout."
        as_agent git -C "$sp_dir" checkout --quiet "$SUPERPOWERS_SHA" 2>/dev/null \
            || warn "Superpowers checkout of pinned SHA failed."
    else
        as_agent git clone --quiet --depth 1 "$SUPERPOWERS_REPO" "$sp_dir" \
            || { warn "Failed to clone Superpowers -- skipping."; return 0; }
        as_agent git -C "$sp_dir" fetch --depth=1 origin "$SUPERPOWERS_SHA" 2>/dev/null \
            || warn "Superpowers fetch of pinned SHA failed -- using HEAD."
        as_agent git -C "$sp_dir" checkout --quiet "$SUPERPOWERS_SHA" 2>/dev/null \
            || warn "Superpowers checkout of pinned SHA failed -- using HEAD."
    fi

    # Switch it on (enabledPlugins). Before the legacy config.json below, whose
    # early returns must not leave the plugin installed but off.
    enable_superpowers "$sp_dir" || true

    # Defensive jq merge of plugins config.
    local tmp
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    local abs_path="$sp_dir"

    if [[ -f "$cfg" ]]; then
        if ! jq -e 'type=="object"' "$cfg" >/dev/null 2>&1; then
            local backup
            backup="${cfg}.bak.$(date +%s)"
            cp "$cfg" "$backup" 2>/dev/null || true
            warn "Existing ${cfg} is not a JSON object -- backed up to $(basename "$backup"); skipping merge."
            fix_owner "$plugins_dir"
            return 0
        fi
        if ! jq --arg p "$abs_path" \
                '.plugins = ((.plugins // {}) + {"superpowers": {"enabled": true, "path": $p}})' \
                "$cfg" > "$tmp" 2>/dev/null; then
            warn "jq merge of plugins config failed -- leaving ${cfg} untouched."
            return 0
        fi
        [[ ! -s "$tmp" ]] && { warn "jq empty output -- skipping."; return 0; }
    else
        if ! jq -n --arg p "$abs_path" \
                '{plugins: {superpowers: {enabled: true, path: $p}}}' > "$tmp" 2>/dev/null; then
            warn "Failed to write initial plugins config -- skipping."
            return 0
        fi
    fi
    write_as_user "$tmp" "$cfg" 0644

    fix_owner "$plugins_dir"
    ok "Superpowers installed at ${sp_dir}"
}

# disable_superpowers -- --solo: «Агент за вечер» runs without Superpowers (its brainstorm/plan
# skills make a single owner-facing agent propose its own ideas and redo work). Switches it off
# where install_superpowers switched it on: enabledPlugins "<name>@..." true -> false in
# ~/.claude/settings.json and plugins.superpowers.enabled true -> false in plugins/config.json.
# Reversible (set back to true), nothing deleted, each changed file backed up next to it first
# (.bak-<date>-superpowers-off). Idempotent; a missing file is skipped; rc 1 when a file that is
# a symlink, someone else's or broken JSON was left as it is (warned).
disable_superpowers() {
    local settings="${AGENT_HOME}/.claude/settings.json"
    local cfg="${AGENT_HOME}/.claude/plugins/config.json"
    local manifest="${AGENT_HOME}/.claude/plugins/superpowers/.claude-plugin/marketplace.json"
    local pname="" f filter tmp mode bak_tmp bak left=0

    pname=$(jq -er '.plugins[0].name' "$manifest" 2>/dev/null) || pname=""
    [[ "$pname" =~ ^[A-Za-z0-9._-]+$ ]] || pname="superpowers"

    for f in "$settings" "$cfg"; do
        [[ -e "$f" || -L "$f" ]] || continue
        if [[ -L "$f" || ! -f "$f" || "$(stat -c %U -- "$f")" != "$AGENT_USER" ]]; then
            warn "${f} is a symlink, not a file or not owned by ${AGENT_USER} -- left as it is, Superpowers not switched off there."
            left=1
            continue
        fi
        tmp=$(mktemp)
        bak_tmp=$(mktemp)
        TMPFILES+=("$tmp" "$bak_tmp")
        # Read once, as the agent user (a swap to a root-only file after the check stays unread).
        as_agent cat -- "$f" > "$bak_tmp" || {
            warn "Cannot read ${f} as ${AGENT_USER} -- left as it is, Superpowers not switched off there."
            left=1
            continue
        }
        jq -s -e 'length == 1 and (.[0] | type) == "object"' "$bak_tmp" >/dev/null 2>&1 || {
            warn "${f} is not one JSON object -- left as it is, Superpowers not switched off there."
            left=1
            continue
        }
        if [[ "$f" == "$settings" ]]; then
            filter='if (.enabledPlugins | type) == "object" then .enabledPlugins |= with_entries(
                        if (.key | startswith($n + "@")) and .value == true then .value = false else . end)
                    else . end'
        else
            filter='if (.plugins.superpowers? | type) == "object" and .plugins.superpowers.enabled == true
                    then .plugins.superpowers.enabled = false else . end'
        fi
        jq --arg n "$pname" "$filter" "$bak_tmp" > "$tmp" 2>/dev/null || { warn "jq failed on ${f} -- left as it is."; left=1; continue; }
        jq -e -n --slurpfile a "$bak_tmp" --slurpfile b "$tmp" '$a == $b' >/dev/null 2>&1 && continue
        bak="${f}.bak-$(date +%Y%m%d-%H%M%S)-superpowers-off"
        mode=$(stat -c '%a' -- "$f")
        _agent_write "$bak_tmp" "$bak" "$mode" || die "Cannot back up ${f}; Superpowers not switched off."
        if ! _agent_write "$tmp" "$f" "$mode"; then
            warn "Cannot write ${f} -- Superpowers not switched off there (backup: ${bak})."
            left=1
            continue
        fi
        ok "Superpowers switched off in ${f} (backup: ${bak})."
    done
    return "$left"
}

# =============================================================================
# STEP 11: SUDOERS (passwordless narrow-scope for agent self-repair)
# =============================================================================

# render_sudoers -- prints the sudoers file for the agent user to stdout.
# apt is NOT listed: `sudo apt-get *` takes -o APT::Update::Pre-Invoke::=<cmd>
# and is full root. Package installs go through ${APT_WRAPPER_BIN} only.
render_sudoers() {
    cat <<SUDOERS
# ${INSTALL_TAG} v${INSTALLER_VERSION} -- passwordless sudo for '${AGENT_USER}'.
# Scope: systemctl + journalctl for the agent units, plus package installs
# through ${APT_WRAPPER_BIN} (plain package names only, no apt options).
# claude-gateway stays listed: it is the --rollback target on migrated servers.

Cmnd_Alias ${SUDO_ALIAS}_SYSTEMCTL = \\
    /usr/bin/systemctl start claude-gateway, \\
    /usr/bin/systemctl stop claude-gateway, \\
    /usr/bin/systemctl restart claude-gateway, \\
    /usr/bin/systemctl status claude-gateway, \\
    /usr/bin/systemctl is-active claude-gateway, \\
    /usr/bin/systemctl enable claude-gateway, \\
    /usr/bin/systemctl disable claude-gateway, \\
    /usr/bin/systemctl start ${JARVIS_UNIT}, \\
    /usr/bin/systemctl stop ${JARVIS_UNIT}, \\
    /usr/bin/systemctl restart ${JARVIS_UNIT}, \\
    /usr/bin/systemctl status ${JARVIS_UNIT}, \\
    /usr/bin/systemctl is-active ${JARVIS_UNIT}, \\
    /usr/bin/systemctl enable ${JARVIS_UNIT}, \\
    /usr/bin/systemctl disable ${JARVIS_UNIT}, \\
    /usr/bin/systemctl start claude-richard, \\
    /usr/bin/systemctl stop claude-richard, \\
    /usr/bin/systemctl restart claude-richard, \\
    /usr/bin/systemctl status claude-richard, \\
    /usr/bin/systemctl is-active claude-richard, \\
    /usr/bin/systemctl enable claude-richard, \\
    /usr/bin/systemctl disable claude-richard, \\
    /usr/bin/systemctl daemon-reload

Cmnd_Alias ${SUDO_ALIAS}_JOURNAL = \\
    /usr/bin/journalctl -u claude-gateway, \\
    /usr/bin/journalctl -u claude-gateway *, \\
    /usr/bin/journalctl -u ${JARVIS_UNIT}, \\
    /usr/bin/journalctl -u ${JARVIS_UNIT} *, \\
    /usr/bin/journalctl -u claude-richard, \\
    /usr/bin/journalctl -u claude-richard *

Cmnd_Alias ${SUDO_ALIAS}_APT = ${APT_WRAPPER_BIN}

${AGENT_USER} ALL=(root) NOPASSWD: ${SUDO_ALIAS}_SYSTEMCTL, ${SUDO_ALIAS}_JOURNAL, ${SUDO_ALIAS}_APT
SUDOERS
}

install_sudoers() {
    step 11 "Granting ${AGENT_USER} narrow passwordless sudo"

    local sudoers_file="$SUDOERS_FILE"
    local tmp
    tmp=$(mktemp)
    TMPFILES+=("$tmp")

    render_sudoers > "$tmp"

    # Validate syntax before installing -- a broken sudoers can lock out sudo.
    if ! visudo -cf "$tmp" >/dev/null 2>&1; then
        err "Generated sudoers failed visudo -cf syntax check. Aborting install to avoid lockout."
        return 1
    fi

    # Wrapper first: the sudoers rule must never point at a missing or
    # user-writable file. /usr/local/sbin is root-owned.
    install -d -m 0755 -o root -g root "$(dirname "$APT_WRAPPER_BIN")"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/agent-apt-install.sh" "$APT_WRAPPER_BIN"

    install -m 0440 -o root -g root "$tmp" "$sudoers_file"
    ok "Sudoers installed at ${sudoers_file} (0440), apt only via ${APT_WRAPPER_BIN}."
}

# =============================================================================
# STEP 12: MEMORY ROTATION SCRIPTS + CRON
# =============================================================================

# _coder_memory_cron_lines <scripts_dir> -- the same four jobs for the Coder workspace
# (AGENT_WS points the scripts at it), five minutes after the Jarvis ones; empty without Coder.
_coder_memory_cron_lines() {
    [[ "${CODER_INSTALLED:-0}" == "1" ]] || return 0
    local s=$1 ws="${AGENT_HOME}/.claude-lab/coder/.claude" log="${AGENT_HOME}/.claude-lab/coder/logs/memory-cron.log"
    printf '%s\n' \
        "35 4 * * * AGENT_WS=${ws} ${s}/rotate-warm.sh >> ${log} 2>&1" \
        "5 5 * * *  AGENT_WS=${ws} ${s}/trim-hot.sh >> ${log} 2>&1" \
        "5 6 * * *  AGENT_WS=${ws} ${s}/compress-warm.sh >> ${log} 2>&1" \
        "5 21 * * * AGENT_WS=${ws} ${s}/memory-rotate.sh >> ${log} 2>&1"
}

# Install the 4 memory-rotation scripts into the jarvis workspace and register
# them with the agent user's crontab: rotate-warm / trim-hot / compress-warm /
# memory-rotate. (ov-session-sync is not scheduled: it idles without OpenViking.)
install_memory_cron() {
    if ! role_selected jarvis; then
        log "Memory rotation: Jarvis is not among the chosen roles (${TEAM_ROLES_SEL}): his scripts and cron are not installed."
        return 0
    fi
    step 12 "Installing memory-rotation scripts + cron"

    local scripts_src
    if [[ -d "${INSTALLER_ROOT}/scripts" ]]; then
        scripts_src="${INSTALLER_ROOT}/scripts"
    else
        warn "scripts/ directory missing at ${INSTALLER_ROOT} -- memory cron skipped."
        return 0
    fi

    local scripts_dst="${AGENT_HOME}/.claude-lab/jarvis/scripts"
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$scripts_dst"

    local logs_dst="${AGENT_HOME}/.claude-lab/jarvis/logs"
    install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$logs_dst"

    local name
    local installed=()
    local required=(trim-hot rotate-warm compress-warm memory-rotate)
    for name in "${required[@]}"; do
        local src="${scripts_src}/${name}.sh"
        if [[ ! -f "$src" ]]; then
            # Every job of the block must be on cron. A partial
            # install would leave dead cron entries pointing at missing files
            # -- fail loud so the student doesn't ship a half-wired workspace.
            err "Memory script '${name}.sh' missing at ${src} -- refusing partial install."
            return 1
        fi
        install -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "$src" "${scripts_dst}/${name}.sh"
        installed+=("$name")
    done

    # Ensure cron service is enabled + running. On minimal Ubuntu images
    # (LXC, cloud) the cron package is installed but not auto-started.
    # --update: enabled only; cron stays stopped until the after snapshot (update_finish starts it).
    systemctl enable $([[ "$UPDATE_MODE" == "1" ]] || echo --now) cron 2>/dev/null \
        || warn "cron service not started -- memory rotation will run after next reboot."

    # Merge cron lines with the agent user's existing crontab without clobbering it.
    # Marker lets us update on reinstall instead of duplicating entries.
    local marker="# ${INSTALL_TAG} v${INSTALLER_VERSION}: memory rotation"
    local cron_block
    # CRON_TZ pins the schedule to UTC so the Day-2 diagnostic contract
    # (04:30/05:00/06:00/21:00 UTC) fires at the same wall-clock moment
    # regardless of the host's system timezone. HOME= is set because scripts
    # rely on $HOME under `set -u`; on some minimal images cron does not
    # always export HOME to the user's actual home directory.
    cron_block=$(cat <<CRON
${marker}
CRON_TZ=UTC
HOME=${AGENT_HOME}
30 4 * * * ${scripts_dst}/rotate-warm.sh >> ${logs_dst}/memory-cron.log 2>&1
0 5 * * *  ${scripts_dst}/trim-hot.sh >> ${logs_dst}/memory-cron.log 2>&1
0 6 * * *  ${scripts_dst}/compress-warm.sh >> ${logs_dst}/memory-cron.log 2>&1
0 21 * * * ${scripts_dst}/memory-rotate.sh >> ${logs_dst}/memory-cron.log 2>&1
# ${INSTALL_TAG} memory rotation end
CRON
)
    local coder_lines
    coder_lines=$(_coder_memory_cron_lines "$scripts_dst")
    if [[ -n "$coder_lines" ]]; then
        install -d -m 0755 -o "$AGENT_USER" -g "$AGENT_USER" "${AGENT_HOME}/.claude-lab/coder/logs"
        cron_block="${cron_block%$'\n'*}"$'\n'"${coder_lines}"$'\n'"${cron_block##*$'\n'}"
    fi

    local current_tmp new_tmp
    current_tmp=$(mktemp)
    new_tmp=$(mktemp)
    TMPFILES+=("$current_tmp" "$new_tmp")

    # Fetch current crontab (empty is fine on first run).
    crontab -u "$AGENT_USER" -l 2>/dev/null > "$current_tmp" || true

    # Strip any previous managed block so we can re-insert the current one.
    python3 - "$current_tmp" "$new_tmp" <<'PY'
import re, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, encoding='utf-8') as f:
    text = f.read()
cleaned = re.sub(
    r'# (?:edgelab|neurootdel)-install v[0-9.]+: memory rotation.*?# (?:edgelab|neurootdel)-install memory rotation end\n?',
    '',
    text,
    flags=re.DOTALL,
)
open(dst, 'w', encoding='utf-8').write(cleaned.rstrip() + ('\n' if cleaned.strip() else ''))
PY

    # Append new block.
    printf '%s\n' "$cron_block" >> "$new_tmp"

    if ! crontab -u "$AGENT_USER" "$new_tmp" 2>/dev/null; then
        err "Failed to install crontab for ${AGENT_USER} -- memory rotation will not run. Day-2 self-diagnostic will flag this as a failure."
        return 1
    fi

    # Verify the block actually landed so a silent crontab discard doesn't slip through.
    if ! crontab -u "$AGENT_USER" -l 2>/dev/null | grep -q "${INSTALL_TAG} memory rotation end"; then
        err "crontab accepted the file but memory-rotation block is not visible on read-back."
        return 1
    fi

    ok "Memory cron installed: ${installed[*]}"
}

# =============================================================================
# STEP 12b: AGENT GUARD (session reset, memory backup, watchdog, hooks) -- ON
# =============================================================================

# Scripts from lib/ go to GUARD_LIB_DIR (root-owned: the watchdog runs as root and
# must never execute a file the agent can edit). guard.conf next to them carries
# the install names; it holds no secrets.

# _guard_conf_value <value> -- drops what guard.conf cannot hold (quotes, \, $, `, newlines).
_guard_conf_value() {
    printf '%s' "$1" | tr -d '"\\$`\n\r'
}

# _guard_conf_get <file> <KEY> -- a value from an existing guard.conf, empty if none.
_guard_conf_get() {
    [[ -f "$1" ]] || return 0
    sed -n "s/^${2}=\"\\([^\"]*\\)\"\$/\\1/p" "$1" | tail -n 1
}

# _env_is_set <NAME> -- NEUROOTDEL_<NAME> is set, even to "" (FACT_GATE_* keys have no
# EDGELAB_ name).
_env_is_set() {
    local new="NEUROOTDEL_$1"
    [[ -n "${!new+x}" ]]
}

# _gate_conf_pick <existing> <KEY> -- NEUROOTDEL_<KEY> if set (an empty one clears), else the
# value already in guard.conf.
_gate_conf_pick() {
    local new="NEUROOTDEL_$2"
    if _env_is_set "$2"; then printf '%s' "${!new}"; else _guard_conf_get "$1" "$2"; fi
}

# _guard_conf_has <file> <KEY> -- the key is in an existing guard.conf (even with "").
_guard_conf_has() {
    [[ -f "$1" ]] && grep -q "^${2}=" "$1"
}

# render_guard_conf [existing] -- prints guard.conf. Answers from this run win; the
# owner's own choices in an existing file (agents list, labels, alert route) are kept
# when this run gave none.
render_guard_conf() {
    local existing="${1:-}"
    local agents labels mode chat wrules wclaude wturn fself fbots furl fenv fstyle stage cgroups offsite chan
    agents=$(_guard_conf_get "$existing" CHANNEL_AGENTS)
    wrules="$(env_value WEIGHT_RULES_KB)"
    [[ -n "$wrules" ]] || wrules=$(_guard_conf_get "$existing" WEIGHT_RULES_KB)
    [[ -z "$wrules" || "$wrules" =~ ^[1-9][0-9]{0,4}$ ]] || { warn "WEIGHT_RULES_KB '${wrules}' is not a number -- using 30."; wrules=""; }
    wclaude="$(env_value WEIGHT_CLAUDE_KB)"
    [[ -n "$wclaude" ]] || wclaude=$(_guard_conf_get "$existing" WEIGHT_CLAUDE_KB)
    [[ -z "$wclaude" || "$wclaude" =~ ^[1-9][0-9]{0,4}$ ]] || { warn "WEIGHT_CLAUDE_KB '${wclaude}' is not a number -- using 40."; wclaude=""; }
    wturn="$(env_value WEIGHT_TURN_KB)"
    [[ -n "$wturn" ]] || wturn=$(_guard_conf_get "$existing" WEIGHT_TURN_KB)
    [[ -z "$wturn" || "$wturn" =~ ^[1-9][0-9]{0,4}$ ]] || { warn "WEIGHT_TURN_KB '${wturn}' is not a number -- using 100."; wturn=""; }
    labels=$(_guard_conf_get "$existing" AGENT_LABELS)
    # A name given this run (NEUROOTDEL_AGENT_NAME) replaces the main agent's label.
    if [[ -n "$(env_value AGENT_NAME)" ]]; then
        labels=$(printf '%s' "$labels" | tr ',' '\n' | { grep -v '^jarvis=' || true; } | paste -sd, -)
        labels="jarvis=${MAIN_AGENT_NAME}${labels:+,${labels}}"
    fi
    mode="$(env_value GUARD_ALERTS)"
    [[ -n "$mode" ]] || mode=$(_guard_conf_get "$existing" ALERT_MODE)
    case "${mode:-outbox}" in
        outbox|telegram|log) mode="${mode:-outbox}" ;;
        *) warn "NEUROOTDEL_GUARD_ALERTS='${mode}' is not outbox|telegram|log -- using outbox."; mode=outbox ;;
    esac
    chat="$(env_value GUARD_ALERT_CHAT_ID)"
    [[ -n "$chat" ]] || chat=$(_guard_conf_get "$existing" ALERT_TG_CHAT_ID)
    [[ -z "$chat" || "$chat" =~ ^-?[0-9]+$ ]] || { warn "Alert chat id '${chat}' is not a number -- ignored."; chat=""; }
    # Fact-check gate: the agent's own bot id is the numeric part of its token (public, not a secret).
    # Order: env (an empty one clears), then the key in guard.conf (an empty one stays empty),
    # then, only when neither has it, the id from the token.
    fself=$(_gate_conf_pick "$existing" FACT_GATE_SELF_IDS)
    if ! _env_is_set FACT_GATE_SELF_IDS && ! _guard_conf_has "$existing" FACT_GATE_SELF_IDS && [[ "${JARVIS_BOT_TOKEN:-}" =~ ^([0-9]+): ]]; then fself="${BASH_REMATCH[1]}"; fi
    [[ -z "$fself" || "$fself" =~ ^[0-9]+([\ ,]+[0-9]+)*$ ]] || { warn "FACT_GATE_SELF_IDS '${fself}' is not a list of ids -- ignored."; fself=""; }
    # Coder installed: it is a channel agent watched by the guard, and its bot id is "self" for the
    # gate too (one guard.conf serves both sessions). Owner choices are kept: an env SELF_IDS wins,
    # an empty SELF_IDS stays empty.
    if [[ "${CODER_INSTALLED:-0}" == "1" ]]; then
        agents="${agents:-jarvis}"
        [[ " ${agents} " == *" coder "* ]] || agents="${agents} coder"
        labels="${labels:-jarvis=Jarvis}"
        [[ ",${labels}," == *",coder="* ]] || labels="${labels},coder=Coder"
        if ! _env_is_set FACT_GATE_SELF_IDS && [[ -n "$fself" && "${CODER_BOT_TOKEN:-}" =~ ^([0-9]+): ]]; then
            [[ " ${fself//,/ } " == *" ${BASH_REMATCH[1]} "* ]] || fself="${fself} ${BASH_REMATCH[1]}"
        fi
    fi
    fbots=$(_gate_conf_pick "$existing" FACT_GATE_BOT_IDS)
    if ! _env_is_set FACT_GATE_BOT_IDS && ! _guard_conf_has "$existing" FACT_GATE_BOT_IDS && [[ "${RICHARD_BOT_TOKEN:-}" =~ ^([0-9]+): ]]; then fbots="${BASH_REMATCH[1]}"; fi
    [[ -z "$fbots" || "$fbots" =~ ^[0-9]+([\ ,]+[0-9]+)*$ ]] || { warn "FACT_GATE_BOT_IDS '${fbots}' is not a list of ids -- ignored."; fbots=""; }
    furl=$(_gate_conf_pick "$existing" FACT_GATE_CHIP_URL)
    [[ -z "$furl" || "$furl" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?$ ]] || { warn "FACT_GATE_CHIP_URL '${furl}' is not http(s)://host[:port] -- chip off."; furl=""; }
    fenv=$(_gate_conf_pick "$existing" FACT_GATE_CHIP_ENV)
    [[ -z "$fenv" || "$fenv" =~ ^/[A-Za-z0-9._/-]+$ ]] || { warn "FACT_GATE_CHIP_ENV '${fenv}' is not an absolute path -- chip off."; fenv=""; }
    fstyle=$(_gate_conf_pick "$existing" FACT_GATE_STYLE_BANNED)
    ftstd=$(_gate_conf_pick "$existing" FACT_GATE_TEXT_STANDARD)
    [[ -z "$ftstd" || "$ftstd" =~ ^[01]$ ]] || { warn "FACT_GATE_TEXT_STANDARD '${ftstd}' is not 0 or 1 -- left on."; ftstd=""; }
    # --solo: one personal agent; the hooks read AGENT_MODE (lighter fact check, the read-whole-message line
    # instead of «не соглашайся»). A solo server keeps it on a re-run without the flag. The text standard is
    # off by default there: its checklist starts empty and no solo text tells the agent about it.
    local amode=team
    if [[ "$SOLO" == "1" || "$(_guard_conf_get "$existing" AGENT_MODE)" == solo ]]; then
        amode=solo
        if [[ -z "$ftstd" ]] && ! _env_is_set FACT_GATE_TEXT_STANDARD && ! _guard_conf_has "$existing" FACT_GATE_TEXT_STANDARD; then
            ftstd=0
        fi
    fi
    # The stage never goes back: a workshop re-run on an intensive server keeps Coder and Auditor checked.
    # the channel agents the guard watches; Jarvis not chosen (--roles): he is not one of them, the list may be empty
    chan="${agents:-jarvis}"
    if ! role_selected jarvis; then
        chan=$(tr ' ' '\n' <<<"${agents:-}" |{ grep -vx jarvis || true; } | paste -sd' ' -)
    fi
    stage="${STAGE:-workshop}"
    [[ "$(_guard_conf_get "$existing" INSTALL_STAGE)" == intensive ]] && stage=intensive
    # Groups whose owner messages count as corrections: only this explicit list (kept on re-run).
    cgroups=$(_gate_conf_pick "$existing" CORRECTION_GROUP_CHAT_IDS)
    [[ -z "$cgroups" || "$cgroups" =~ ^-[0-9]+([\ ,]+-[0-9]+)*$ ]] || { warn "CORRECTION_GROUP_CHAT_IDS '${cgroups}' is not a list of group ids (-100...) -- no group counts."; cgroups=""; }
    # Off-server memory copy repo (memory-offsite.sh): env (an empty one clears), else kept; https form accepted.
    offsite=$(_gate_conf_pick "$existing" BACKUP_REPO)
    _env_is_set BACKUP_REPO || offsite=$(_guard_conf_get "$existing" OFFSITE_REPO)
    if [[ "$offsite" =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/?$ ]]; then
        offsite="git@github.com:${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}.git"
    fi
    [[ -z "$offsite" || "$offsite" =~ ^git@github\.com:[A-Za-z0-9_-][A-Za-z0-9_.-]*/[A-Za-z0-9_-][A-Za-z0-9_.-]*\.git$ ]] \
        || { warn "NEUROOTDEL_BACKUP_REPO '${offsite}' is not git@github.com:<owner>/<repo>.git -- off-server copy off."; offsite=""; }
    cat <<EOF
# ${INSTALL_TAG} v${INSTALLER_VERSION}: settings of the agent guard scripts. No secrets here.
# A re-run of the installer rewrites this file and keeps CHANNEL_AGENTS, AGENT_LABELS,
# ALERT_MODE, ALERT_TG_CHAT_ID and the WEIGHT_* caps unless new values are given.
# WEIGHT_RULES_KB / WEIGHT_CLAUDE_KB: caps of core/rules.md and CLAUDE.md in the nightly
#                        memory weight watch (journals handoff/decisions: 15 KB, fixed).
# WEIGHT_TURN_KB:        cap of the WHOLE turn (CLAUDE.md, every nested @, global files,
#                        the MEMORY.md index), same watch.
# ALERT_MODE: outbox   = alerts are JSON files in /var/lib/${AGENT_USER}-guard/outbox
#                        (read them: python3 ${GUARD_LIB_DIR}/agents-guard.py --drain),
#                        plus the log /var/log/${AGENT_USER}-guard.log;
#             telegram = the same, and each alert is also sent by the Richard bot
#                        (token from RICHARD_ENV) to ALERT_TG_CHAT_ID (default: owner);
#             log      = only the log.
# FACT_GATE_* (hooks/fact-check-gate.py, the check of a reply/edit before it is sent; kept on re-run):
#   (an env NEUROOTDEL_FACT_GATE_<KEY> wins, set to "" it clears the key)
#   SELF_IDS     the agent's own Telegram bot id(s) (default: from the Jarvis bot token);
#   BOT_IDS      other bot accounts never taken for a person (default: the Richard bot id);
#   CHIP_URL     optional Telegram user-account chip, http://host:port (empty = tag check and
#                ready-post exception off, the gate makes no network calls);
#   CHIP_ENV     file with CHIP_API_TOKEN=... readable by the agent (needed with CHIP_URL);
#   STYLE_BANNED optional comma-separated banned words, «word*» = stem (empty = no style check);
#   TEXT_STANDARD 1 (default; --solo: 0) = a finished text for people («Текст поста:» + the piece) is denied
#                until checklists/text-standard.md was Read in the turn; 0 = off.
# AGENT_MODE: team, or solo (--solo, kept on re-run): fact-check-gate.py checks lighter, critical-check.py
#   asks to read the whole message and do what was asked instead of «не соглашайся».
# INSTALL_STAGE: workshop (Jarvis + Richard) or intensive (+ Coder + Auditor), what verify-stage.sh checks;
# SKILLS_EXPECTED: skills the installer gives each channel agent (verify-stage.sh counts them).
# CORRECTION_GROUP_CHAT_IDS: groups (-100...) where the owner's messages are caught as corrections by
#   hooks/correction-detector.py; empty = only the owner's private chat. Kept on re-run, an env
#   NEUROOTDEL_CORRECTION_GROUP_CHAT_IDS wins ("" clears).
# OFFSITE_REPO: the owner's private GitHub repo of the nightly off-server memory copy (memory-offsite.sh),
#   empty = no copy off the server (the morning watch and neurootdel-verify say so). Set it with
#   sudo neurootdel-offsite-setup <repo>; kept on re-run, an env NEUROOTDEL_BACKUP_REPO wins ("" clears).
AGENT_USER="$(_guard_conf_value "$AGENT_USER")"
AGENT_HOME="$(_guard_conf_value "$AGENT_HOME")"
LIB_DIR="$(_guard_conf_value "$GUARD_LIB_DIR")"
CONFIG_ROOT="$(_guard_conf_value "$CONFIG_ROOT")"
AZV_LICENSE_DIR="$(_guard_conf_value "$AZV_LICENSE_DIR")"
CHANNEL_AGENTS="$(_guard_conf_value "$chan")"
MAIN_AGENT="$(_team_main_role)"
AGENT_LABELS="$(_guard_conf_value "${labels:-jarvis=${MAIN_AGENT_NAME}}")"
OWNER_NAME="$(_guard_conf_value "$OPERATOR_NAME")"
OWNER_TG_ID="$(_guard_conf_value "$TG_USER_ID")"
OWNER_TIMEZONE="$(_guard_conf_value "${OPERATOR_TIMEZONE:-Europe/Moscow}")"
OWNER_LANGUAGE="$(_guard_conf_value "${OPERATOR_LANGUAGE:-Russian}")"
RICHARD_UNIT="claude-richard"
DOCTOR_NAME="$(_guard_conf_value "$DOCTOR_NAME")"
RICHARD_ENV="$(_guard_conf_value "${RICHARD_HOME}/.env")"
ALERT_MODE="${mode}"
ALERT_TG_CHAT_ID="$(_guard_conf_value "$chat")"
WEIGHT_RULES_KB="${wrules:-30}"
WEIGHT_CLAUDE_KB="${wclaude:-40}"
WEIGHT_TURN_KB="${wturn:-100}"
FACT_GATE_SELF_IDS="$(_guard_conf_value "$fself")"
FACT_GATE_BOT_IDS="$(_guard_conf_value "$fbots")"
FACT_GATE_CHIP_URL="$(_guard_conf_value "$furl")"
FACT_GATE_CHIP_ENV="$(_guard_conf_value "$fenv")"
FACT_GATE_STYLE_BANNED="$(_guard_conf_value "$fstyle")"
FACT_GATE_TEXT_STANDARD="${ftstd:-1}"
AGENT_MODE="${amode}"
INSTALL_STAGE="${stage}"
SKILLS_EXPECTED="$(( ${#SKILLS_FROM_TEMPLATE[@]} + ${#SKILLS_FROM_INSTALLER[@]} ))"
CORRECTION_GROUP_CHAT_IDS="$(_guard_conf_value "$cgroups")"
OFFSITE_REPO="${offsite}"
EOF
    if [[ -n "$TEAM_ROLES_SEL" ]]; then
        printf '# TEAM_ROLES: the roles chosen for this install (install.sh --roles, #2068); verify and the mode switch read it\n'
        printf 'TEAM_ROLES="%s"\n' "$TEAM_ROLES_SEL"
    fi
}

# _install_cron_file <name> <body> -- /etc/cron.d/<name>, root 0644, written atomically.
_install_cron_file() {
    local name=$1 body=$2 tmp
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    printf '%s\n' "$body" > "$tmp"
    install -m 0644 -o root -g root "$tmp" "/etc/cron.d/${name}"
}

# add_hook <settings.json> <event> <matcher|""> <command> <timeout> [own-marker]
# Adds one command hook unless an entry with the same matcher already runs the same
# command (owner hooks are kept). own-regex matches OUR earlier command of that event
# as a whole (anchored); such a command is replaced, so a changed port leaves one hook.
# An owner command that merely calls the same script never matches the full pattern.
add_hook() {
    local file=$1 ev=$2 matcher=$3 cmd=$4 to=$5 own=${6:-}
    merge_json_file "$file" '
        .hooks = (.hooks // {})
        | .hooks[$ev] = ((.hooks[$ev] // [])
            | (if $own == "" then .
               else map(if (.hooks | type) == "array"
                        then .hooks |= map(select(((.command? // "") | test($own) and . != $cmd) | not))
                        else . end)
                    | map(select((.hooks | type) != "array" or (.hooks | length) > 0))
               end)
            | if any(.[]?; ((.matcher // "") == $m) and any((.hooks // [])[]?; .command? == $cmd)) then .
              else . + [((if $m == "" then {} else {matcher: $m} end)
                         + {hooks: [{type: "command", command: $cmd, timeout: ($to | tonumber)}]})]
              end)' \
        --arg ev "$ev" --arg m "$matcher" --arg cmd "$cmd" --arg to "$to" --arg own "$own"
}

# _re_escape <text> -- the text as a literal inside a jq (Oniguruma) regex.
_re_escape() {
    printf '%s' "$1" | sed 's/[][\\.*^$+?(){}|]/\\&/g'
}

# setup_agent_hooks -- every hook goes into a settings.json the session REALLY reads:
#   user  ~/.claude/settings.json (every session of the agent user, Richard's too: his
#         cwd is the home dir): compact reminder, dangerous-command and protected-file stops,
#         command log, review reminder;
#   main agent: <plugin>/plugin/.claude/settings.json (claude runs with cwd plugin/):
#         correction capture and its closer, «зашей» gate, auto-recall, critical thinking, fact-check gate,
#         fallback reply, lessons at start, pre-compaction flush; Jarvis also the paragraph gate and the
#         text critics gate.
# A file under <workspace>/.claude/settings.json would never load: claude does not run there.
setup_agent_hooks() {
    step 12 "Switching the agent hooks on (user + plugin settings.json)"

    local lib="$GUARD_LIB_DIR" hooks="${GUARD_LIB_DIR}/hooks"
    local user_settings="${AGENT_HOME}/.claude/settings.json"
    local fail=0

    add_hook "$user_settings" SessionStart compact "python3 ${lib}/compact-open-items-reminder.py" 20 || fail=1
    add_hook "$user_settings" SessionStart startup "python3 ${lib}/compact-open-items-reminder.py" 20 || fail=1
    # what a restart cut off and the agent-run jobs to pick up, told once (lib/interrupted-work-notice.py)
    add_hook "$user_settings" SessionStart startup "python3 ${lib}/interrupted-work-notice.py" 15 || fail=1
    add_hook "$user_settings" PreToolUse Bash "python3 ${hooks}/block-dangerous.py" 10 || fail=1
    add_hook "$user_settings" PreToolUse 'Edit|Write|MultiEdit' "bash ${hooks}/protect-files.sh" 10 || fail=1
    add_hook "$user_settings" PreToolUse Bash "bash ${hooks}/log-commands.sh" 5 || fail=1
    add_hook "$user_settings" PostToolUse 'Edit|Write|MultiEdit' "bash ${hooks}/review-reminder.sh" 5 || fail=1
    merge_json_file "$user_settings" '.env = (.env // {}) | (if .env | has("CLAUDE_CODE_AUTO_COMPACT_WINDOW") then . else .env.CLAUDE_CODE_AUTO_COMPACT_WINDOW = "400000" end)' || fail=1

    if role_selected jarvis; then
        _setup_plugin_hooks jarvis "$JARVIS_ENV_DIR" 8089 || fail=1
    fi
    if [[ "$CODER_INSTALLED" == "1" ]]; then
        _setup_plugin_hooks coder "$CODER_ENV_DIR" "$CODER_WEBHOOK_PORT" || fail=1
    fi

    if [[ "$fail" -ne 0 ]]; then
        err "Some hooks were NOT switched on -- see the warnings above."
        return 1
    fi
    ok "Hooks on: ${user_settings} (all sessions), plugin settings of jarvis$([[ "$CODER_INSTALLED" == "1" ]] && echo " + coder")."
}

# _setup_plugin_hooks <agent> <env_dir> <default_port> -- the per-agent hooks in
# ~/.claude-lab/<agent>/.claude/dashi-plugin-claude-code/plugin/.claude/settings.json
# (the service's cwd): correction capture, auto-recall, critical thinking, fact-check gate,
# fallback reply (webhook port from <env_dir>/channel.env), lessons at start, pre-compaction flush;
# the Coder also gets the Codex commit gate (lib/hooks/codex-commit-guard.py).
_setup_plugin_hooks() {
    local agent=$1 env_dir=$2 default_port=$3
    local lib="$GUARD_LIB_DIR" hooks="${GUARD_LIB_DIR}/hooks"
    local ws="${AGENT_HOME}/.claude-lab/${agent}/.claude"
    local plugin_dir="${ws}/dashi-plugin-claude-code/plugin"
    local plugin_settings="${plugin_dir}/.claude/settings.json"
    local fact_state="${AGENT_HOME}/.claude-lab/shared/state/${agent}/factcheck"
    local fail=0

    if [[ -d "$plugin_dir" ]]; then
        as_agent mkdir -p "${plugin_dir}/.claude" "$fact_state" || fail=1
        local port
        port=$(sed -n 's/^TELEGRAM_WEBHOOK_PORT=\([0-9]*\)$/\1/p' "${env_dir}/channel.env" 2>/dev/null | tail -n 1)
        add_hook "$plugin_settings" UserPromptSubmit "" "python3 ${hooks}/correction-detector.py ${ws}" 10 || fail=1
        add_hook "$plugin_settings" UserPromptSubmit "" "python3 ${hooks}/auto-recall.py ${agent}" 10 || fail=1
        add_hook "$plugin_settings" UserPromptSubmit "" "python3 ${hooks}/critical-check.py" 5 || fail=1
        # The gate checks edits too; an entry of an earlier install (matcher reply only) is moved to the new matcher.
        local fact_cmd="python3 ${hooks}/fact-check-gate.py ${fact_state}"
        merge_json_file "$plugin_settings" '
            if (.hooks.PreToolUse | type) == "array" then
                .hooks.PreToolUse |= (map(if .matcher == $old and (.hooks | type) == "array"
                                          then .hooks |= map(select(.command? != $cmd)) else . end)
                                      | map(select((.hooks | type) != "array" or (.hooks | length) > 0)))
            else . end' --arg old mcp__dashi-channel__reply --arg cmd "$fact_cmd" || fail=1
        add_hook "$plugin_settings" PreToolUse 'mcp__dashi-channel__reply|mcp__dashi-channel__edit_message' "$fact_cmd" 10 || fail=1
        add_hook "$plugin_settings" Stop "" "TELEGRAM_FALLBACK_REPLY_URL='http://127.0.0.1:${port:-$default_port}/hooks/fallback-reply' ${AGENT_HOME}/.bun/bin/bun '${plugin_dir}/scripts/fallback-reply-hook.ts'" 30 \
            "^TELEGRAM_FALLBACK_REPLY_URL='http://127\\.0\\.0\\.1:[0-9]+/hooks/fallback-reply' $(_re_escape "${AGENT_HOME}/.bun/bin/bun") '$(_re_escape "${plugin_dir}/scripts/fallback-reply-hook.ts")'\$" || fail=1
        add_hook "$plugin_settings" SessionStart "" "python3 ${hooks}/learnings-engine.py ${ws} top" 10 || fail=1
        add_hook "$plugin_settings" PreCompact 'manual|auto' "bash ${hooks}/precompact-flush.sh ${agent}" 40 || fail=1
        # The owner's bots, services, cron, files and the agent's own rules/settings: only after the owner's
        # «Allow» tap (plugin permission_gate route). Waits up to 170 s, so the hook timeout is 200.
        add_hook "$plugin_settings" PreToolUse 'Bash|Edit|Write|MultiEdit|NotebookEdit|mcp__.*' "python3 ${hooks}/owner-gate.py ${agent}" 200 || fail=1
        # The owner's correction is recorded before the turn ends (correction-detector leaves the marker).
        add_hook "$plugin_settings" PostToolUse Bash "python3 ${hooks}/correction-closed.py clear ${ws}" 10 || fail=1
        add_hook "$plugin_settings" Stop "" "python3 ${hooks}/correction-closed.py stop ${ws}" 10 || fail=1
        # «Зашей»: the rule ends in a check that fires; «готово» only after the test.
        local reply_m='mcp__dashi-channel__reply|mcp__dashi-channel__edit_message'
        add_hook "$plugin_settings" UserPromptSubmit "" "python3 ${hooks}/rule-stitch-gate.py prompt ${ws}" 10 || fail=1
        add_hook "$plugin_settings" PreToolUse "$reply_m" "python3 ${hooks}/rule-stitch-gate.py guard ${ws}" 10 || fail=1
        add_hook "$plugin_settings" PostToolUse 'Bash|mcp__gbrain-swarm__notify' "python3 ${hooks}/rule-stitch-gate.py clear ${ws}" 10 || fail=1
        add_hook "$plugin_settings" Stop "" "python3 ${hooks}/rule-stitch-gate.py stop ${ws}" 10 || fail=1
        if [[ "$agent" == jarvis ]]; then
            # The agent that writes to people: no wall of text (guard.conf PARAGRAPH_GATE), and a text the
            # critics rejected does not go out as is (armed only while the editorial loop is on).
            as_agent mkdir -p "${AGENT_HOME}/.claude-lab/shared/state/${agent}/paragraph-gate" \
                "${AGENT_HOME}/.claude-lab/shared/state/critics" || fail=1
            add_hook "$plugin_settings" PreToolUse "$reply_m" "python3 ${hooks}/paragraph-gate.py ${AGENT_HOME}/.claude-lab/shared/state/${agent}/paragraph-gate" 10 || fail=1
            add_hook "$plugin_settings" PreToolUse "$reply_m" "python3 ${hooks}/text-critics-gate.py ${AGENT_HOME}/.claude-lab/shared/state/critics" 20 || fail=1
        fi
        if [[ "$agent" == coder ]]; then
            # git commit/push only after a fresh Codex APPROVE (the codex-check script writes the marker);
            # armed only while Codex is switched on, installed and logged in, and CODEX_COMMIT_GUARD is not 0.
            add_hook "$plugin_settings" PreToolUse Bash "python3 ${hooks}/codex-commit-guard.py check ${agent}" 10 || fail=1
            # A «Зашить правило» task from jarvis ends in a report back to jarvis.
            add_hook "$plugin_settings" UserPromptSubmit "" "python3 ${hooks}/rule-stitch-gate.py cprompt ${ws}" 10 || fail=1
            add_hook "$plugin_settings" PostToolUse mcp__gbrain-swarm__notify "python3 ${hooks}/rule-stitch-gate.py cclear ${ws}" 10 || fail=1
            add_hook "$plugin_settings" Stop "" "python3 ${hooks}/rule-stitch-gate.py cstop ${ws}" 10 || fail=1
        fi
    else
        warn "Plugin dir ${plugin_dir} missing -- ${agent} hooks NOT set."
        fail=1
    fi

    return "$fail"
}

# install_agents_guard_cron -- the root watchdog, once a minute (stall, login, limit,
# owner unanswered, restart queue). Alerts follow ALERT_MODE in guard.conf.
# #2068 D3: flock -n in the line (like root-requests / resource): under load a tick that has not ended
# yet makes cron skip the next one instead of starting another python (85 copies piled up on a 2-CPU
# host). Its own lock file: the script's state lock (.lock in the state dir) must stay free for it.
install_agents_guard_cron() {
    install -d -m 0700 -o root -g root "/var/lib/${AGENT_USER}-guard"
    _install_cron_file "${AGENT_USER}-agents-guard" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: agents guard (stall/login/limit/owner unanswered/restart queue).
# Stop: touch /var/lib/${AGENT_USER}-guard/STOP ; alerts: python3 ${GUARD_LIB_DIR}/agents-guard.py --drain
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
* * * * * root /usr/bin/flock -n /run/${AGENT_USER}-agents-guard.lock /usr/bin/python3 ${GUARD_LIB_DIR}/agents-guard.py >/dev/null 2>>/var/log/${AGENT_USER}-guard.err
CRON
)"
}

# install_auth_watch_cron -- the hourly Claude login watch (claude-auth-watch.sh): a lost login
# reaches the owner by the agent's own bot instead of a silent agent.
install_auth_watch_cron() {
    install -d -m 0700 -o root -g root "/var/lib/${AGENT_USER}-auth-watch"
    _install_cron_file "${AGENT_USER}-auth-watch" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: Claude login watch ("Not logged in" on an agent screen, no login at all,
# long-lived token close to expiry) -> one line to the owner by the agent's own bot.
# Stop: touch /var/lib/${AGENT_USER}-auth-watch/STOP ; remove this file to uninstall.
# Long-lived token (claude setup-token): echo YYYY-MM-DD > /var/lib/${AGENT_USER}-auth-watch/oauth-issued
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
17 * * * * root /bin/bash ${GUARD_LIB_DIR}/claude-auth-watch.sh >> /var/log/${AGENT_USER}-auth-watch.log 2>&1
CRON
)"
}

# install_memory_weight_cron -- the nightly weight watch of the always-loaded memory (rule 5b).
# Hourly; --auto weighs only in the 04:xx hour of the owner's clock (OWNER_TIMEZONE in guard.conf),
# after the 04:00 session reset, so the server timezone and clock changes do not matter.
install_memory_weight_cron() {
    install -d -m 0700 -o root -g root "/var/lib/${AGENT_USER}-memory-weight"
    _install_cron_file "${AGENT_USER}-memory-weight" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: memory weight watch (rule 5b): handoff/decisions > 15 KB,
# core/rules.md > WEIGHT_RULES_KB, CLAUDE.md > WEIGHT_CLAUDE_KB, whole turn > WEIGHT_TURN_KB (guard.conf)
# -> one signal to the agent a day (04:xx); 10:xx re-check, still heavy -> one outbox line per agent.
# Stop: touch /var/lib/${AGENT_USER}-memory-weight/STOP ; remove this file to uninstall.
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
20 * * * * root /usr/bin/python3 ${GUARD_LIB_DIR}/memory_weight_watch.py --auto >> /var/log/${AGENT_USER}-memory-weight.log 2>&1
CRON
)"
}

# install_service_watch_cron <shared_state> -- the small watchdogs, all on from the start.
# Alerts of the root ones go through outbox-put.py (ALERT_MODE in guard.conf).
install_service_watch_cron() {
    local st=$1 u="$AGENT_USER" lib="$GUARD_LIB_DIR"
    as_agent mkdir -p "${st}/disk-clean" "${st}/claude-usage" "${st}/command-log" "${st}/review-reminder" \
        || die "Could not create watchdog state dirs as ${u}."
    _install_cron_file "${u}-service-watch" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: service watchdogs. Remove this file to uninstall all five.
# Stops: resource   touch /var/lib/${u}-resource/STOP
#        disk-clean touch ${st}/disk-clean/STOP
#        manifest   touch /var/lib/${u}-cron-manifest/STOP
#        autosync   touch /var/lib/${u}-autosync/STOP
#        usage      touch ${st}/claude-usage/STOP   (report: python3 ${lib}/claude-usage-digest.py)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/bin/flock -n /run/${u}-resource.lock /bin/bash ${lib}/resource-watchdog.sh >/dev/null 2>>/var/log/${u}-resource.err
*/10 * * * * ${u} /bin/bash ${lib}/disk-clean-old.sh >/dev/null 2>>${st}/disk-clean/cron.err
23 * * * * root /bin/bash ${lib}/cron-manifest-watchdog.sh >/dev/null 2>>/var/log/${u}-cron-manifest.err
*/30 * * * * root /usr/bin/flock -n /run/${u}-autosync.lock /bin/bash ${lib}/agents-git-autosync.sh >/dev/null 2>>/var/log/${u}-autosync.err
17 * * * * ${u} [ -e ${st}/claude-usage/STOP ] || /usr/bin/timeout 900 /usr/bin/python3 ${lib}/claude-usage-collector.py >/dev/null 2>&1
CRON
)"
}

# install_root_requests_cron -- the root request carrier (agents-root-requests.sh): agents without
# sudo ask for restart / allow-user / allow-chat / revoke-user / permissions / model / model-revert /
# cron-restore with a one-line file; root runs only the pre-written action. No sudoers line needed.
install_root_requests_cron() {
    local u="$AGENT_USER" base="/var/lib/${AGENT_USER}-requests"
    install -d -m 0755 -o root -g root "$base"
    install -d -m 0770 -o "$u" -g "$u" "${base}/requests"
    install -d -m 0750 -o root -g "$u" "${base}/results"
    _install_cron_file "${u}-root-requests" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: root request carrier for the agents (agents-root-requests.sh), every minute.
# Requests: ${base}/requests (${u}), results: ${base}/results, journal: /var/log/${u}-root-requests.log.
# Stop: touch /etc/${u}-root-requests.STOP ; remove this file to uninstall. Memo: ~/.claude-lab/shared/TOOLS-root-requests.md
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
* * * * * root /usr/bin/flock -n /run/${u}-root-requests.lock /bin/bash ${GUARD_LIB_DIR}/agents-root-requests.sh >/dev/null 2>>/var/log/${u}-root-requests.err
CRON
)"
}

# install_verify_command -- `neurootdel-verify` (VERIFY_BIN): the end-of-stage check, for the student
# (sudo) and the agents any time. A link to the root-owned copy in the lib dir.
install_verify_command() {
    install -d -m 0755 -o root -g root "$(dirname "$VERIFY_BIN")"
    ln -sfn "${GUARD_LIB_DIR}/verify-stage.sh" "$VERIFY_BIN" \
        || warn "Could not link ${VERIFY_BIN}; run the check as: sudo bash ${GUARD_LIB_DIR}/verify-stage.sh"
}

# install_agent_run_linger -- lib/agent-run.py starts long work as a unit of the agent user's OWN systemd manager
# (systemd-run --user), so a restart or a session reset of the agent does not kill it. That manager runs without a
# login only when lingering is on for the agent user. A refusal is a warning: agent-run then says so on each start.
install_agent_run_linger() {
    if ! command -v loginctl >/dev/null 2>&1 || ! loginctl enable-linger "$AGENT_USER" 2>/dev/null; then
        warn "Lingering not enabled for ${AGENT_USER}: agent-run jobs will not start (run: sudo loginctl enable-linger ${AGENT_USER})."
    fi
}

# install_memory_offsite -- the nightly off-server copy of the memory to the owner's private GitHub repo
# (memory-offsite.sh, as the agent user) and its morning watch (memory-offsite-watch.sh, root). The
# deploy key is made now; the repo comes from NEUROOTDEL_BACKUP_REPO or later from neurootdel-offsite-setup.
install_memory_offsite() {
    local st="${AGENT_HOME}/backups/offsite"
    bash "${GUARD_LIB_DIR}/offsite-setup.sh" --init \
        || warn "Off-server copy: deploy key not made; run: sudo neurootdel-offsite-setup"
    install -d -m 0700 -o root -g root "/var/lib/${AGENT_USER}-offsite-watch"
    ln -sfn "${GUARD_LIB_DIR}/offsite-setup.sh" "$OFFSITE_SETUP_BIN" \
        || warn "Could not link ${OFFSITE_SETUP_BIN}; run: sudo bash ${GUARD_LIB_DIR}/offsite-setup.sh"
    _install_cron_file "${AGENT_USER}-memory-offsite" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: nightly OFF-SERVER copy of the agents' memory to the owner's private GitHub
# repo (OFFSITE_REPO in ${GUARD_LIB_DIR}/guard.conf; set it: sudo $(basename "$OFFSITE_SETUP_BIN") <repo>).
# Hourly; --auto copies at 03:45 and watches at 09:40 by the owner's clock. No force push, secrets masked.
# Stops: copy touch ${st}/STOP ; watch touch /var/lib/${AGENT_USER}-offsite-watch/STOP. Log: ${st}/offsite.log
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
45 * * * * ${AGENT_USER} /bin/bash ${GUARD_LIB_DIR}/memory-offsite.sh --auto 2>>${st}/offsite.err
40 * * * * root /bin/bash ${GUARD_LIB_DIR}/memory-offsite-watch.sh --auto >> /var/log/${AGENT_USER}-offsite-watch.log 2>&1
CRON
)"
}

install_guard() {
    step 12 "Installing agent guard: session reset, memory backup, watchdog (cron ON)"

    local src="${INSTALLER_ROOT}/lib"
    [[ -d "$src" ]] || die "lib/ directory missing at ${INSTALLER_ROOT} -- guard scripts cannot be installed."

    install -d -m 0755 -o root -g root "$GUARD_LIB_DIR"
    install -d -m 0755 -o root -g root "${GUARD_LIB_DIR}/hooks"
    local f
    for f in "$src"/*.py "$src"/*.sh "$src"/hooks/*.py "$src"/hooks/*.sh; do
        [[ -f "$f" ]] || continue
        install -m 0755 -o root -g root "$f" "${GUARD_LIB_DIR}/${f#"$src"/}"
    done
    # the receipt public key for the mode switch (agent-mode-switch.sh checks the tariff, #2068)
    if [[ -f "${src}/azv-receipt.pub" ]]; then
        install -m 0644 -o root -g root "${src}/azv-receipt.pub" "${GUARD_LIB_DIR}/azv-receipt.pub"
    fi

    local conf="${GUARD_LIB_DIR}/guard.conf" conf_tmp
    conf_tmp=$(mktemp)
    TMPFILES+=("$conf_tmp")
    render_guard_conf "$conf" > "$conf_tmp"
    install -m 0644 -o root -g root "$conf_tmp" "$conf"

    # State and backup dirs live in the agent's home: created BY the agent user, so a
    # path the agent swapped for a symlink never hands it a root-owned target.
    local shared_state="${AGENT_HOME}/.claude-lab/shared/state"
    as_agent mkdir -p "${shared_state}/agents-reset" "${shared_state}/quiet-restart" \
        "${AGENT_HOME}/backups/memory" "${AGENT_HOME}/backups/offsite" \
        || die "Could not create guard state dirs as ${AGENT_USER}."
    as_agent chmod 0700 "${shared_state}/agents-reset" "${shared_state}/quiet-restart" \
        "${AGENT_HOME}/backups" "${AGENT_HOME}/backups/memory" "${AGENT_HOME}/backups/offsite" || true

    systemctl enable $([[ "$UPDATE_MODE" == "1" ]] || echo --now) cron 2>/dev/null \
        || warn "cron service not started -- guard jobs will run after next reboot."

    local reset_state="${shared_state}/agents-reset"
    _install_cron_file "${AGENT_USER}-agents-reset" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: session reset of the channel agents (agents-reset.sh).
# Every 10 min; --auto picks the run by the owner's clock (OWNER_TIMEZONE in guard.conf),
# so the server timezone does not matter: nightly 04:00 every agent (night-all, busy ones retried
# every 10 min up to 6 times), by context size 06:00-22:59.
# Stop: touch ${reset_state}/STOP ; remove this file to uninstall. Log: ${reset_state}/agents-reset.log
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
*/10 * * * * ${AGENT_USER} /usr/bin/flock -n ${reset_state}/run.lock /bin/bash ${GUARD_LIB_DIR}/agents-reset.sh --auto >> ${reset_state}/cron.log 2>&1
CRON
)"

    local bk="${AGENT_HOME}/backups/memory"
    _install_cron_file "${AGENT_USER}-memory-backup" "$(cat <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION}: nightly local backup of the agents' memory (memory-backup.sh).
# Hourly; --auto backs up only at 03:30 by the owner's clock, before the 04:00 reset.
# Stop: touch ${bk}/STOP (or delete this file).
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
30 * * * * ${AGENT_USER} /bin/bash ${GUARD_LIB_DIR}/memory-backup.sh --auto >> ${bk}/backup.log 2>&1
CRON
)"

    install_memory_offsite
    install_agents_guard_cron
    install_service_watch_cron "$shared_state"
    install_memory_weight_cron
    install_auth_watch_cron
    install_root_requests_cron
    install_verify_command
    install_agent_run_linger
    ok "Guard installed in ${GUARD_LIB_DIR}; cron: /etc/cron.d/${AGENT_USER}-{agents-reset,memory-backup,memory-offsite,agents-guard,service-watch,memory-weight,auth-watch,root-requests}"
}

# =============================================================================
# STEP 12c: GROUP WATCH (wakes the agent on group messages) -- files always, ON only with a chip
# =============================================================================

# The channel plugin does not see group updates. lib/group-watch.py reads a group through a
# Telegram user-account chip and wakes the agent via its webhook. The installer has no chip,
# so the unit is only written; one instance is enabled when this run names a group and a chip:
#   NEUROOTDEL_GROUP_WATCH_CHAT_ID  group id (-100...)       NEUROOTDEL_GROUP_WATCH_CHIP  http://127.0.0.1:<port>
# optional: _NAME (instance, default main), _TITLE, _AGENT (default jarvis), _BOT_ID (default: from the
# agent's bot token), _BOT_USERNAME, _CHIP_ENV_FILE, _ALL_HUMAN (0|1, default 0), _NAME_REGEX,
# _PEER_BOT_IDS, _IGNORE_IDS, _BOT_WAKES_PER_HOUR, _WHISPER_URL, _FEED (0|1), _STAGING_UID.
# Stop: touch /var/lib/<user>-group-watch/<name>/STOP, or systemctl disable --now <user>-group-watch@<name>.

# _gw_clean <value> -- one line for a systemd EnvironmentFile: no quotes, backslashes, $, backticks, newlines.
_gw_clean() {
    printf '%s' "$1" | tr -d '"\\$`\n\r'
}

# _gw_quoted <value> -- a value written in single quotes (systemd keeps it literal, backslashes too).
_gw_quoted() {
    printf '%s' "$1" | tr -d "'\n\r"
}

# _gw_bot_id <channel.env> -- the numeric part of the bot token (the bot's public id); the token is never printed.
_gw_bot_id() {
    [[ -f "$1" ]] || return 0
    sed -n 's/^TELEGRAM_BOT_TOKEN=["]\{0,1\}\([0-9][0-9]*\):.*/\1/p' "$1" | tail -n 1
}

# _gw_bot_username <agent> <channel.env> -- the bot's @username without @: NEUROOTDEL_GROUP_WATCH_BOT_USERNAME,
# else this run's Jarvis answer (agent jarvis only), else getMe with the agent's own token (never printed).
_gw_bot_username() {
    local agent=$1 envf=$2 user token resp
    user="$(env_value GROUP_WATCH_BOT_USERNAME)"
    if [[ -z "$user" && "$agent" == jarvis ]]; then
        user="${JARVIS_BOT_USERNAME:-}"
    fi
    if [[ -z "$user" && -f "$envf" ]]; then
        token=$(sed -n 's/^TELEGRAM_BOT_TOKEN=["]\{0,1\}\([^"]*\)["]\{0,1\}$/\1/p' "$envf" | tail -n 1)
        if [[ -n "$token" ]] && validate_tg_token "$token"; then
            resp=$(tg_get_me "$token")
            user=$(printf '%s' "$resp" | jq -r 'if .ok == true then (.result.username // "") else "" end' 2>/dev/null || true)
        fi
    fi
    printf '%s' "${user#@}"
}

# render_group_watch_unit -- the template unit, one instance per group.
render_group_watch_unit() {
    local conf_dir=$1
    cat <<EOF
# ${INSTALL_TAG} v${INSTALLER_VERSION}: group watcher (lib/group-watch.py), one instance per group.
# Settings: ${conf_dir}/%i.env. Stop: touch /var/lib/${AGENT_USER}-group-watch/%i/STOP
# or: systemctl disable --now ${AGENT_USER}-group-watch@%i
[Unit]
Description=Group watcher %i: wakes the agent on messages in a Telegram group (user-account chip)
After=network-online.target
Wants=network-online.target
ConditionPathExists=${conf_dir}/%i.env

[Service]
Type=simple
EnvironmentFile=${conf_dir}/%i.env
Environment=PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 ${GUARD_LIB_DIR}/group-watch.py
Restart=on-failure
RestartSec=30
# 2 = settings incomplete: fix the env file instead of restarting forever.
RestartPreventExitStatus=2
# Group texts in the state dir stay private to root.
UMask=0077
PrivateTmp=yes
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF
}

# render_group_watch_env <name> <chat_id> <chip> -- the instance's env file from NEUROOTDEL_GROUP_WATCH_*.
# Prints nothing and returns 1 when a value is malformed.
render_group_watch_env() {
    local name=$1 chat=$2 chip=$3
    local agent title bot_id bot_user chip_env all_human name_re peers ignore bot_cap whisper feed staging_uid
    agent="$(env_value GROUP_WATCH_AGENT)"; agent="${agent:-jarvis}"
    title="$(_gw_quoted "$(env_value GROUP_WATCH_TITLE)")"
    bot_id="$(env_value GROUP_WATCH_BOT_ID)"
    [[ -n "$bot_id" ]] || bot_id="$(_gw_bot_id "${CONFIG_ROOT}/${agent}/channel.env")"
    bot_user="$(_gw_bot_username "$agent" "${CONFIG_ROOT}/${agent}/channel.env")"
    chip_env="$(_gw_clean "$(env_value GROUP_WATCH_CHIP_ENV_FILE)")"
    all_human="$(env_value GROUP_WATCH_ALL_HUMAN)"; all_human="${all_human:-0}"
    name_re="$(_gw_quoted "$(env_value GROUP_WATCH_NAME_REGEX)")"
    peers="$(env_value GROUP_WATCH_PEER_BOT_IDS)"
    ignore="$(env_value GROUP_WATCH_IGNORE_IDS)"
    bot_cap="$(env_value GROUP_WATCH_BOT_WAKES_PER_HOUR)"; bot_cap="${bot_cap:-6}"
    whisper="$(env_value GROUP_WATCH_WHISPER_URL)"
    feed="$(env_value GROUP_WATCH_FEED)"; feed="${feed:-0}"
    staging_uid="$(env_value GROUP_WATCH_STAGING_UID)"
    [[ -n "$staging_uid" ]] || staging_uid="$(id -u "$AGENT_USER" 2>/dev/null || true)"
    local bad=""
    [[ "$name" =~ ^[a-z0-9-]{1,32}$ ]] || bad+=" NAME"
    [[ "$chat" =~ ^-[0-9]+$ ]] || bad+=" CHAT_ID"
    [[ "$chip" =~ ^http://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]] || bad+=" CHIP"
    [[ "$agent" =~ ^[a-z0-9-]+$ ]] || bad+=" AGENT"
    [[ "$bot_id" =~ ^[0-9]+$ ]] || bad+=" BOT_ID"
    [[ "$bot_user" =~ ^[A-Za-z0-9_]{3,64}$ ]] || bad+=" BOT_USERNAME"   # the tag is the default call: required
    [[ "$all_human" =~ ^[01]$ ]] || bad+=" ALL_HUMAN"
    [[ "$feed" =~ ^[01]$ ]] || bad+=" FEED"
    [[ "$peers" =~ ^[0-9,\ ]*$ ]] || bad+=" PEER_BOT_IDS"
    [[ "$ignore" =~ ^[0-9,\ ]*$ ]] || bad+=" IGNORE_IDS"
    [[ "$bot_cap" =~ ^[0-9]+$ ]] || bad+=" BOT_WAKES_PER_HOUR"
    [[ -z "$whisper" || "$whisper" =~ ^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._/-]*)?$ ]] || bad+=" WHISPER_URL"
    [[ "$staging_uid" =~ ^[0-9]+$ ]] || bad+=" STAGING_UID"
    if [[ -n "$bad" ]]; then
        warn "Group watch: bad NEUROOTDEL_GROUP_WATCH_{${bad# }} -- instance not written."
        return 1
    fi
    cat <<EOF
# ${INSTALL_TAG} v${INSTALLER_VERSION}: group watcher instance ${name}. A re-run with
# NEUROOTDEL_GROUP_WATCH_CHAT_ID rewrites this file; without it the file is kept as is.
GW_CHAT_ID=${chat}
GW_TITLE='${title}'
GW_CHIP=${chip%/}
GW_CHIP_ENV_FILE=${chip_env}
GW_AGENT=${agent}
GW_BOT_ID=${bot_id}
GW_BOT_USERNAME=${bot_user}
GW_ALL_HUMAN=${all_human}
GW_NAME_REGEX='${name_re}'
GW_PEER_BOT_IDS=${peers}
GW_IGNORE_IDS=${ignore}
GW_BOT_WAKES_PER_HOUR=${bot_cap}
GW_WHISPER_URL=${whisper}
GW_FEED=${feed}
GW_BASE=/var/lib/${AGENT_USER}-group-watch/${name}
GW_STAGING=/dev/shm/${AGENT_USER}-group-watch-${name}
GW_STAGING_UID=${staging_uid}
EOF
}

# install_group_watch -- template unit always; one instance on only with CHAT_ID + CHIP.
install_group_watch() {
    local unit_dir="${GROUP_WATCH_SYSTEMD_DIR:-/etc/systemd/system}"
    local conf_dir="${GROUP_WATCH_CONF_DIR:-/etc/${AGENT_USER}/group-watch}"
    local unit="${AGENT_USER}-group-watch@"
    local tmp
    tmp=$(mktemp); TMPFILES+=("$tmp")
    render_group_watch_unit "$conf_dir" >"$tmp"
    install -m 0644 -o root -g root "$tmp" "${unit_dir}/${unit}.service"
    install -d -m 0750 -o root -g root "$conf_dir"

    local chat chip name
    chat="$(env_value GROUP_WATCH_CHAT_ID)"
    chip="$(env_value GROUP_WATCH_CHIP)"
    name="$(env_value GROUP_WATCH_NAME)"; name="${name:-main}"
    if [[ -z "$chat" || -z "$chip" ]]; then
        GROUP_WATCH_STATUS="off"
        log "Group watch: unit ${unit}.service written, not enabled (no NEUROOTDEL_GROUP_WATCH_CHAT_ID/CHIP)."
        return 0
    fi
    local env_tmp
    env_tmp=$(mktemp); TMPFILES+=("$env_tmp")
    if ! render_group_watch_env "$name" "$chat" "$chip" >"$env_tmp"; then
        GROUP_WATCH_STATUS="error"
        return 0
    fi
    install -m 0640 -o root -g root "$env_tmp" "${conf_dir}/${name}.env"
    local agent allowed
    agent=$(sed -n 's/^GW_AGENT=//p' "${conf_dir}/${name}.env")
    allowed=$(sed -n 's/^TELEGRAM_ALLOWED_CHAT_IDS=["]\{0,1\}\([^"]*\)["]\{0,1\}$/\1/p' "${CONFIG_ROOT}/${agent}/channel.env" 2>/dev/null | tail -n 1)
    if [[ ",${allowed}," != *",${chat},"* ]]; then
        warn "Group watch: ${chat} is not in TELEGRAM_ALLOWED_CHAT_IDS of ${CONFIG_ROOT}/${agent}/channel.env -- the helper refuses to wake for it until it is added."
    fi
    systemctl daemon-reload
    # restart, not start: a re-run must pick up the rewritten env file.
    if systemctl enable "${unit}${name}.service" --quiet && systemctl restart "${unit}${name}.service"; then
        GROUP_WATCH_STATUS="on:${name}"
        ok "Group watch ${name} on for chat ${chat} (${unit}${name})."
    else
        GROUP_WATCH_STATUS="error"
        warn "Group watch ${name}: enable failed -- check 'journalctl -u ${unit}${name}'."
    fi
}

# _AGENT_FILE_PY -- runs AS THE AGENT USER (never root) on a path inside the agent's home,
# so a symlink the agent planted can only point root's work at the agent's own files.
#   write  <dst> <mode> <if_absent 0|1>   content on stdin; atomic replace; rc 4 = kept as is
#   block  <file> <tag> <name> <body>     the BEGIN/END block of <name>; bytes outside stay as
#                                         they are; rc 3 = ambiguous markers, 4 = no change
# The final path component must not be a symlink (O_NOFOLLOW); a missing file for "block" = 5.
_AGENT_FILE_PY=$(cat <<'PY'
import os, sys, tempfile

def nofollow_read(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as fh:
        return fh.read()

def atomic_write(path, data, mode):
    d = os.path.dirname(path) or "."
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".inst.")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise

op = sys.argv[1]
if op == "write":
    dst, mode, if_absent = sys.argv[2], int(sys.argv[3], 8), sys.argv[4] == "1"
    if os.path.islink(dst):
        sys.exit(3)
    if if_absent and os.path.lexists(dst):
        sys.exit(4)
    atomic_write(dst, sys.stdin.buffer.read(), mode)
    sys.exit(0)

path, tag, name, body = sys.argv[2:6]
if not os.path.lexists(path):
    sys.exit(5)
try:
    text = nofollow_read(path)
except OSError:
    sys.exit(3)
begin = f"<!-- BEGIN {tag}: {name} -->".encode()
end = f"<!-- END {tag}: {name} -->".encode()
lines = text.splitlines(keepends=True)
bare = [ln.rstrip(b"\r\n") for ln in lines]
bi = [i for i, ln in enumerate(bare) if ln == begin]
ei = [i for i, ln in enumerate(bare) if ln == end]
# Any other line carrying the marker text (inline, indented) is ambiguous too.
loose = sum(1 for ln in bare if (begin in ln or end in ln) and ln not in (begin, end))
nl = b"\r\n" if b"\r\n" in text else b"\n"
block = [begin + nl] + [ln.encode() + nl for ln in body.rstrip("\n").split("\n")] + [end + nl]
if loose or len(bi) > 1 or len(ei) > 1 or len(bi) != len(ei) or (bi and ei[0] < bi[0]):
    sys.exit(3)
if bi:
    tail = lines[ei[0]]
    if not tail.endswith((b"\n", b"\r")):
        block[-1] = block[-1].rstrip(b"\r\n")
    new = b"".join(lines[: bi[0]] + block + lines[ei[0] + 1 :])
else:
    sep = b"" if not text else (nl if text.endswith((b"\n", b"\r")) else nl + nl)
    new = text + sep + b"".join(block)
if new == text:
    sys.exit(4)
atomic_write(path, new, os.stat(path, follow_symlinks=False).st_mode & 0o7777)
PY
)

# _agent_write <src> <dst> <mode> [if_absent 0|1] -- the file goes in BY the agent user.
_agent_write() {
    local src=$1 dst=$2 mode=$3 if_absent=${4:-0} rc=0
    as_agent python3 -c "$_AGENT_FILE_PY" write "$dst" "$mode" "$if_absent" <"$src" || rc=$?
    case "$rc" in
        0|4) return 0 ;;
        3) warn "${dst} is a symlink -- not written."; return 1 ;;
        *) warn "${dst} not written."; return 1 ;;
    esac
}

# _ensure_marked_block <file> <name> <body> -- the installer's own lines in a file the
# owner also edits live ONLY between "<!-- BEGIN <tag>: <name> -->" and the matching END.
# One clean pair: the body between them is replaced; no markers: the block is appended;
# anything else (two BEGINs, END first, marker inside a line): left alone, rc 1.
_ensure_marked_block() {
    local file=$1 name=$2 body=$3 rc=0
    as_agent python3 -c "$_AGENT_FILE_PY" block "$file" "$INSTALL_TAG" "$name" "$body" </dev/null || rc=$?
    case "$rc" in
        0|4) return 0 ;;
        5) warn "${file} missing -- block '${name}' not added."; return 1 ;;
        3) warn "${file}: markers of '${name}' are ambiguous or the file is a symlink -- left as it is."; return 1 ;;
        *) warn "${file}: block '${name}' not written."; return 1 ;;
    esac
}

# _dedup_red_secrets_rule <project CLAUDE.md> -- the RED block belongs to ~/.claude/CLAUDE.md, which
# every session loads (ensure_red_secrets_rule). A copy of it in an agent's CLAUDE.md loads it twice per
# turn. Removed only when that copy is byte-identical to the global block (one begin/end pair in each
# file, a backup <file>.bak-<date>-red-dedup first); a copy that differs is the owner's role wording
# and stays. A missing file, a symlink or no global block: nothing to do.
_dedup_red_secrets_rule() {
    local dst=$1 global="${AGENT_HOME}/.claude/CLAUDE.md" rc=0
    [[ -f "$dst" && ! -L "$dst" && -f "$global" ]] || return 0
    as_agent python3 - "$dst" "$global" "$(date +%Y%m%d-%H%M%S)" <<'PY2' || rc=$?
import os
import sys
import tempfile
from pathlib import Path

BEGIN, END = b"<!-- red-secrets-rule:begin -->", b"<!-- red-secrets-rule:end -->"


def span(data: bytes) -> tuple[int, int] | None:
    if data.count(BEGIN) != 1 or data.count(END) != 1:
        return None
    i, j = data.find(BEGIN), data.find(END)
    return (i, j + len(END)) if i < j else None


def read_nofollow(path: Path) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as fh:
        return fh.read()


def write_new(path: Path, data: bytes, mode: int) -> None:
    """Exclusive create (never through a symlink or over an existing name)."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
    with os.fdopen(fd, "wb") as fh:
        fh.write(data)


dst, glob = Path(sys.argv[1]), Path(sys.argv[2])
local, ref = read_nofollow(dst), glob.read_bytes()   # bytes: CRLF vs LF is a difference, not a match
ls, gs = span(local), span(ref)
if ls is None or gs is None or local[ls[0]:ls[1]] != ref[gs[0]:gs[1]]:
    sys.exit(0)
i, j = ls
if local[j:j + 1] == b"\n":
    j += 1
if local[i - 2:i] == b"\n\n":
    i -= 1          # the blank line the block was appended after
mode = os.stat(dst, follow_symlinks=False).st_mode & 0o7777
write_new(dst.with_name(f"{dst.name}.bak-{sys.argv[3]}-red-dedup"), local, mode)
fd, tmp = tempfile.mkstemp(dir=str(dst.parent), prefix=f".{dst.name}.red-dedup.")
try:
    os.fchmod(fd, mode)
    with os.fdopen(fd, "wb") as fh:
        fh.write(local[:i] + local[j:])
    os.replace(tmp, dst)
except BaseException:
    os.unlink(tmp)
    raise
print(f"RED block copy removed from {dst} (same as the global one).")
PY2
    (( rc == 0 )) || { warn "${dst}: RED block copy not checked."; return 1; }
}

# _install_learned_practices <plugin_dir> -- the learned-practices pack for one channel agent.
#   <plugin_dir>/.claude/rules/learned-practices.md: project rule, claude (cwd plugin/) loads it
#     on every turn;
#   <plugin_dir>/.claude/learned-practices/learned-practices-more.md: read on demand, the path the
#     main file names ("learned-practices/learned-practices-more.md next to rules/").
# Written only when missing: the owner's edits survive every re-run. Richard is not covered: his
# claude runs in the home dir, whose .claude/rules is ~/.claude/rules, loaded by every agent of
# this user, so a copy there would load twice into Jarvis and Coder.
# --solo: the main file is a reference too (learned-practices/learned-practices.md, Read on demand, the
# pointer is in the agent's CLAUDE.md): it is written for agents that code and work in a team. A copy an
# earlier install put into rules/ is moved there when it is still the template; an edited one stays.
_install_learned_practices() {
    local base="${1}/.claude" tdir="${TEMPLATES_DIR}" fail=0 main
    as_agent mkdir -p "${base}/rules" "${base}/learned-practices" \
        || { warn "Could not create ${base}/rules as ${AGENT_USER}."; return 1; }
    main="${base}/rules/learned-practices.md"
    if [[ "$SOLO" == "1" ]]; then
        main="${base}/learned-practices/learned-practices.md"
        _retire_solo_rules_copy "${base}/rules/learned-practices.md" "${tdir}/rules/learned-practices.md" "$main"
        # The owner's edited copy stayed in rules/: it is the one in use, no second copy next to it.
        [[ -e "${base}/rules/learned-practices.md" || -L "${base}/rules/learned-practices.md" ]] && main=""
    fi
    if [[ -n "$main" ]]; then
        _agent_write "${tdir}/rules/learned-practices.md" "$main" 0644 1 || fail=1
    fi
    _agent_write "${tdir}/learned-practices/learned-practices-more.md" \
        "${base}/learned-practices/learned-practices-more.md" 0644 1 || fail=1
    return "$fail"
}

# _retire_solo_rules_copy <loaded copy> <template> <reference path> -- --solo: a file an earlier install
# put where every turn loads it moves to its reference path, only when it is still the template and the
# reference name is free. Anything else stays (warning, no failure): the owner's text is never dropped.
_retire_solo_rules_copy() {
    local src=$1 tpl=$2 dst=$3
    [[ -e "$src" || -L "$src" ]] || return 0
    if [[ -L "$src" ]] || ! cmp -s "$src" "$tpl"; then
        warn "${src} differs from the template (owner's) -- left in place; it loads on every turn."
        return 0
    fi
    if [[ -e "$dst" || -L "$dst" ]]; then
        warn "${dst} already exists -- ${src} left in place."
        return 0
    fi
    if ! as_agent mv -n -- "$src" "$dst" || [[ -e "$src" ]]; then
        warn "Could not move ${src} to ${dst} -- it still loads on every turn."
    fi
    return 0
}

# _install_code_rules <plugin_dir> -- code style rules (bash/python/typescript.md) as project rules
# of ONE agent: <plugin_dir>/.claude/rules/, loaded on every turn by the claude that runs in plugin/.
# Only the Coder gets them: in ~/.claude/rules they loaded into every agent of the user (Jarvis,
# Richard) and cost each non-coder turn ~2.6 KB of rules it never applies. Written only when missing.
_install_code_rules() {
    local base="${1}/.claude/rules" f fail=0
    as_agent mkdir -p "$base" || { warn "Could not create ${base} as ${AGENT_USER}."; return 1; }
    for f in bash python typescript; do
        _agent_write "${TEMPLATES_DIR}/rules/${f}.md" "${base}/${f}.md" 0644 1 || fail=1
    done
    return "$fail"
}

# _retire_home_code_rules -- an older install wrote the code style rules into ~/.claude/rules, which
# every agent of the user loads. A copy still equal to the template is moved to
# ~/.claude/rules.off-<tag>/ (kept, not deleted; the Coder has its own copy, _install_code_rules).
# A copy the owner edited, a symlink or a name already taken in the off dir stays where it is
# (warning, no failure): the installer never drops an owner's text.
_retire_home_code_rules() {
    local dir="${AGENT_HOME}/.claude/rules" off="${AGENT_HOME}/.claude/rules.off-${INSTALL_TAG}" f src
    for f in bash python typescript; do
        src="${dir}/${f}.md"
        [[ -e "$src" || -L "$src" ]] || continue
        if [[ -L "$src" ]] || ! cmp -s "$src" "${TEMPLATES_DIR}/rules/${f}.md"; then
            warn "${src} differs from the template (owner's) -- left in place; it loads into every agent."
            continue
        fi
        if [[ -e "${off}/${f}.md" || -L "${off}/${f}.md" ]]; then
            warn "${off}/${f}.md already exists -- ${src} left in place."
            continue
        fi
        if ! as_agent mkdir -p "$off" || ! as_agent mv -n -- "$src" "${off}/${f}.md" || [[ -e "$src" ]]; then
            warn "Could not move ${src} to ${off}/ -- it still loads into every agent."
        fi
    done
    return 0
}

# _install_memory_layout <mem_dir> -- the auto-memory layout of one channel agent:
#   MEMORY.md + index-*.md and the distilled lessons templates/memory/feedback-*.md, written only when
#   missing (owner's from then on); the lessons' link lines live in managed blocks refreshed on every
#   run: templates/memory/lessons-index.md -> "memory-lessons" in MEMORY.md (loads every turn),
#   lessons-index-tools.md -> "memory-lessons-tools" in index-infra.md (tool/platform lessons, read on
#   demand). An older file without the markers gets the block appended.
_install_memory_layout() {
    local mem=$1 tdir="${TEMPLATES_DIR}" fail=0 f tmp idx tidx
    # An unreadable or empty lessons index must not wipe the managed blocks with an empty body.
    idx=$(cat "${tdir}/memory/lessons-index.md") && [[ -n "$idx" ]] \
        || { warn "lessons-index.md missing or empty -- memory layout skipped."; return 1; }
    tidx=$(cat "${tdir}/memory/lessons-index-tools.md") && [[ -n "$tidx" ]] \
        || { warn "lessons-index-tools.md missing or empty -- memory layout skipped."; return 1; }
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    local mem_tpl="${tdir}/memory/MEMORY.md"
    [[ "$SOLO" == "1" ]] && mem_tpl="${tdir}/solo/MEMORY.md"
    render_template "$mem_tpl" "$tmp" TAG "$INSTALL_TAG" \
        && _agent_write "$tmp" "${mem}/MEMORY.md" 0644 1 || fail=1
    for f in index-work index-people index-content; do
        _agent_write "${tdir}/memory/${f}.md" "${mem}/${f}.md" 0644 1 || fail=1
    done
    render_template "${tdir}/memory/index-infra.md" "$tmp" TAG "$INSTALL_TAG" \
        && _agent_write "$tmp" "${mem}/index-infra.md" 0644 1 || fail=1
    for f in "${tdir}"/memory/feedback-*.md; do
        [[ -f "$f" ]] || continue
        _agent_write "$f" "${mem}/${f##*/}" 0644 1 || fail=1
    done
    if [[ "$SOLO" == "1" ]]; then
        # --solo: the starter lessons are developers' experience; their index goes to index-infra.md (read on
        # demand, named in MEMORY.md), the block in MEMORY.md (every turn) stays empty.
        _ensure_marked_block "${mem}/MEMORY.md" memory-lessons "" || fail=1
        _ensure_marked_block "${mem}/index-infra.md" memory-lessons "$idx" || fail=1
    else
        _ensure_marked_block "${mem}/MEMORY.md" memory-lessons "$idx" || fail=1
    fi
    _ensure_marked_block "${mem}/index-infra.md" memory-lessons-tools "$tidx" || fail=1
    return "$fail"
}

# _install_solo_refs <shared dir> -- --solo: the team global stays on disk as a reference
# (shared/GLOBAL-TEAM-RULES.md, written when missing, its first line says it yields to the solo texts);
# the pointer to it is in the team-rules block of the agent's CLAUDE.md.
_install_solo_refs() {
    local shared=$1 tmp body ref="${1}/GLOBAL-TEAM-RULES.md" fail=0
    tmp=$(mktemp)
    body=$(mktemp)
    TMPFILES+=("$tmp" "$body")
    render_template "${TEMPLATES_DIR}/global-CLAUDE.md" "$body" \
        USER "$AGENT_USER" USER_NAME "$OPERATOR_NAME" TG_ID "$TG_USER_ID" \
        LANGUAGE "$OPERATOR_LANGUAGE" TIMEZONE "$OPERATOR_TIMEZONE"
    {
        printf '%s\n\n' "> Справочник, каждым ходом не грузится. Где он спорит с ~/.claude/CLAUDE.md (правила 9-13) или с душой агента, правы они; поправки владельца пишутся в core/rules.md."
        cat -- "$body"
    } > "$tmp" || fail=1
    _agent_write "$tmp" "$ref" 0644 1 || fail=1
    return "$fail"
}

# install_team_refs -- the shared team references, code style rules and the memory layout.
#   managed (rewritten on every run):  ~/.claude-lab/shared/team-rules.md and the @-line to it
#                                      between markers in the agent's CLAUDE.md;
#   written only when missing (owner's from then on): shared/{STAFF,AGENTS,TOOLS,
#     PARALLEL-AGENTS,LEARNINGS,LESSONS-STARTER,ROLE-ACCEPTANCE}.md, auto-memory MEMORY.md + index-*.md
#     + feedback-*.md lessons (_install_memory_layout; their index block in MEMORY.md is managed),
#     library/INDEX.md, core/archive/, the learned-practices pack (_install_learned_practices),
#     code style rules for the Coder only (_install_code_rules; ~/.claude/rules copy retired).
# Every file lands through the agent user (_agent_write), never a root write into its home.
install_team_refs() {
    step 12 "Installing team rules, references, code style rules, memory layout"

    local tdir="${TEMPLATES_DIR}"
    local shared="${AGENT_HOME}/.claude-lab/shared"
    local ws="${AGENT_HOME}/.claude-lab/jarvis/.claude"
    # Auto memory sits under the git root the session runs in (the plugin clone).
    local mem_dir
    mem_dir="${AGENT_HOME}/.claude/projects/$(printf '%s' "${ws}/dashi-plugin-claude-code" | sed 's/[^A-Za-z0-9]/-/g')/memory"
    local fail=0 f tmp

    # jws=0: Jarvis is not a chosen role, nothing goes into his workspace (the shared references still do)
    local jws=1
    role_selected jarvis || jws=0
    if (( jws )); then
        as_agent mkdir -p "$shared" "$mem_dir" \
            "${ws}/core/archive" "${ws}/library" || die "Could not create reference dirs as ${AGENT_USER}."
    else
        as_agent mkdir -p "$shared" || die "Could not create reference dirs as ${AGENT_USER}."
    fi

    for f in team-rules STAFF AGENTS TOOLS PARALLEL-AGENTS LEARNINGS LESSONS-STARTER ROLE-ACCEPTANCE; do
        tmp=$(mktemp)
        TMPFILES+=("$tmp")
        render_template "${tdir}/shared/${f}.md" "$tmp" \
            USER_NAME "$OPERATOR_NAME" LIB "$GUARD_LIB_DIR" CONFIG_ROOT "$CONFIG_ROOT" USER "$AGENT_USER" \
            AGENT_NAME "$MAIN_AGENT_NAME" DOCTOR_NAME "$DOCTOR_NAME"
        if [[ "$f" == team-rules ]]; then
            if [[ "$SOLO" == "1" ]]; then
                _azv_fix_tmp team "$tmp"
            fi
            _agent_write "$tmp" "${shared}/${f}.md" 0644 0 || fail=1
        else
            _agent_write "$tmp" "${shared}/${f}.md" 0644 1 || fail=1
        fi
    done

    # Code style rules are the Coder's only (_install_code_rules below); an old copy for all agents goes off.
    _retire_home_code_rules

    if (( jws )); then
        _install_memory_layout "$mem_dir" || fail=1
        _agent_write "${tdir}/memory/library-INDEX.md" "${ws}/library/INDEX.md" 0644 1 || fail=1
    fi

    # --solo: one agent and no programmers; the team rules, the root request memo and the team global are
    # references (Read on demand), one pointer line each in the agent's CLAUDE.md, never an @ (every turn).
    local team_line="@~/.claude-lab/shared/team-rules.md"
    local root_line="@~/.claude-lab/shared/TOOLS-root-requests.md"
    if [[ "$SOLO" == "1" ]]; then
        # Laid down first: the pointer names the reference only when it is there (an owner-edited copy kept
        # in rules/ loads every turn and needs no pointer).
        if (( jws )); then _install_learned_practices "${ws}/dashi-plugin-claude-code/plugin" || fail=1; fi
        local lp_line=""
        if [[ -f "${ws}/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md" ]]; then
            # shellcheck disable=SC2088  # a path for the agent to read, ~ stays literal
            lp_line=$'\n'"- опыт агентов: ~/.claude-lab/jarvis/.claude/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md"
        fi
        # shellcheck disable=SC2088  # paths for the agent to read, ~ stays literal
        team_line="Справочники (Read по задаче):
- код, git, сервер: ~/.claude-lab/shared/GLOBAL-TEAM-RULES.md${lp_line}
- второй агент: ~/.claude-lab/shared/team-rules.md"
        root_line="- заявка root: ~/.claude-lab/shared/TOOLS-root-requests.md"
    fi
    if [[ "$SOLO" == "1" ]]; then
        _install_solo_refs "$shared" || fail=1
    fi
    if (( jws )); then
        _ensure_marked_block "${ws}/CLAUDE.md" team-rules "$team_line" || fail=1
        _dedup_red_secrets_rule "${ws}/CLAUDE.md" || fail=1
    fi

    # Root request carrier memo (managed): how to ask for a privileged action, @ in each channel agent.
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    render_template "${tdir}/shared/TOOLS-root-requests.md" "$tmp" LIB "$GUARD_LIB_DIR" USER "$AGENT_USER"
    _agent_write "$tmp" "${shared}/TOOLS-root-requests.md" 0644 0 || fail=1
    if (( jws )); then _ensure_marked_block "${ws}/CLAUDE.md" root-requests "$root_line" || fail=1; fi

    # Editorial loop (codex-check skill + text-critics.sh): settings OFF until the owner logs into
    # Codex, and an empty text standard. Both written only when missing: the owner's from then on.
    as_agent mkdir -p "${shared}/checklists" || fail=1
    tmp=$(mktemp)
    TMPFILES+=("$tmp")
    render_template "${tdir}/editorial.conf" "$tmp" USER "$AGENT_USER"
    _agent_write "$tmp" "${shared}/editorial.conf" 0644 1 || fail=1
    _agent_write "${tdir}/checklists/text-standard.md" "${shared}/checklists/text-standard.md" 0644 1 || fail=1
    # The owner's sample texts by genre (text standard step 0, critics' samples): the folder and how to fill it.
    as_agent mkdir -p "${shared}/checklists/samples" || fail=1
    _agent_write "${tdir}/checklists/samples-README.md" "${shared}/checklists/samples/README.md" 0644 1 || fail=1

    # Coder: the same team rules, auto-memory layout and archive/library dirs in its own workspace.
    if [[ "$CODER_INSTALLED" == "1" ]]; then
        local cws="${AGENT_HOME}/.claude-lab/coder/.claude" cmem
        cmem="${AGENT_HOME}/.claude/projects/$(printf '%s' "${cws}/dashi-plugin-claude-code" | sed 's/[^A-Za-z0-9]/-/g')/memory"
        as_agent mkdir -p "$cmem" "${cws}/core/archive" "${cws}/library" \
            || die "Could not create Coder reference dirs as ${AGENT_USER}."
        _install_memory_layout "$cmem" || fail=1
        _agent_write "${tdir}/memory/library-INDEX.md" "${cws}/library/INDEX.md" 0644 1 || fail=1
        # --solo (also on TEAM): the learned practices go to the reference dir (not loaded every turn), so the
        # Coder's CLAUDE.md names them, as Jarvis's does (the pointer only when the reference is there).
        local coder_team_line="@~/.claude-lab/shared/team-rules.md"
        if [[ "$SOLO" == "1" ]]; then
            _install_learned_practices "${cws}/dashi-plugin-claude-code/plugin" || fail=1
            if [[ -f "${cws}/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md" ]]; then
                # shellcheck disable=SC2088  # a path for the agent to read, ~ stays literal
                coder_team_line+=$'\n'"- опыт агентов: ~/.claude-lab/coder/.claude/dashi-plugin-claude-code/plugin/.claude/learned-practices/learned-practices.md"
            fi
        fi
        _ensure_marked_block "${cws}/CLAUDE.md" team-rules "$coder_team_line" || fail=1
        _dedup_red_secrets_rule "${cws}/CLAUDE.md" || fail=1
        _ensure_marked_block "${cws}/CLAUDE.md" root-requests "@~/.claude-lab/shared/TOOLS-root-requests.md" || fail=1
    fi

    if [[ "$SOLO" != "1" ]] && (( jws )); then
        _install_learned_practices "${ws}/dashi-plugin-claude-code/plugin" || fail=1
    fi
    if [[ "$CODER_INSTALLED" == "1" ]]; then
        if [[ "$SOLO" != "1" ]]; then   # --solo: laid down above, before the pointer to it
            _install_learned_practices "${AGENT_HOME}/.claude-lab/coder/.claude/dashi-plugin-claude-code/plugin" || fail=1
        fi
        _install_code_rules "${AGENT_HOME}/.claude-lab/coder/.claude/dashi-plugin-claude-code/plugin" || fail=1
    fi

    if [[ "$fail" -ne 0 ]]; then
        err "Team references are not all in place -- see the warnings above."
        return 1
    fi
    ok "Team rules on (@ in ${ws}/CLAUDE.md); references in ${shared}; memory layout in ${mem_dir}."
}

# =============================================================================
# STEP 13: SYSTEMD ENABLE (do not start yet -- OAuth + tokens required first)
# =============================================================================

# _enable_gpt_engine <role> <claude unit> <gpt unit> -- #2068 H1 (_team_gpt_start): the role starts on its GPT engine,
# enabled for autostart and started once its Hermes home holds the owner's ChatGPT login. Never next to its Claude
# engine: that one must be confirmed disabled and stopped (else nothing changes, warned).
_enable_gpt_engine() {
    local r=$1 cu=$2 gu=$3
    if [[ ! -f "/etc/systemd/system/${gu}.service" ]]; then
        warn "${gu} NOT enabled: the GPT engine of role ${r} is not installed (see dual-engine.status) and there is no Claude login for ${cu} -- role ${r} does not run until one of them is fixed (then re-run the installer)."
    elif _engine_partner_blocks "$cu"; then
        warn "${gu} NOT enabled: ${cu} is not confirmed disabled and stopped (${UNIT_STATE_TXT}); stop it first."
    else
        systemctl enable "${gu}.service" --quiet
        if _hermes_logged_in_at "$(role_hermes_home "$r")"; then
            if systemctl restart "${gu}.service" 2>/dev/null; then
                ok "${gu} enabled + started (GPT mode: no Claude login on this server)."
            else
                warn "${gu} enabled, but start failed -- check 'journalctl -u ${gu}'."
            fi
        else
            log "${gu} enabled -- will start after the ChatGPT login in $(role_hermes_home "$r") (final notes)."
        fi
    fi
}

# _role_gpt_engine <role> -- "<unit> <Hermes home>" of the role's GPT engine (the one GPT mode runs)
_role_gpt_engine() {
    case "$1" in
        jarvis) printf '%s %s' "$MAIN_GPT_UNIT" "$(role_hermes_home jarvis)" ;;
        coder) printf '%s %s' "$CODER_GPT_UNIT" "$(role_hermes_home coder)" ;;
        richard) printf '%s %s' "$RICHARD_GPT_UNIT" "$(role_hermes_home richard)" ;;
        auditor) printf '%s %s' "$AUDITOR_UNIT" "$(auditor_hermes_home)" ;;
        lead) printf '%s %s' "$LEAD_UNIT" "$(lead_hermes_home)" ;;
    esac
}
# _team_gpt_roles_ready -- #2068 D2: every role of this install (_second_engine_role_on) has its GPT engine unit
# installed and enabled in systemd and the owner's ChatGPT login in its Hermes home. rc 1 = not; TEAM_GPT_NOT_READY
# names what is missing, per role.
TEAM_GPT_NOT_READY=()
_team_gpt_roles_ready() {
    local r u hh a
    TEAM_GPT_NOT_READY=()
    for r in "${SECOND_ENGINE_ROLES[@]}"; do
        _second_engine_role_on "$r" || continue
        read -r u hh <<<"$(_role_gpt_engine "$r")"
        a=$(systemctl is-enabled "$u" 2>/dev/null || true); a=${a%%$'\n'*}
        if [[ ! -f "/etc/systemd/system/${u}.service" || "$a" != enabled ]]; then
            TEAM_GPT_NOT_READY+=("${r}: ${u} not enabled")
        elif ! _hermes_logged_in_at "$hh"; then
            TEAM_GPT_NOT_READY+=("${r}: no ChatGPT login in ${hh}")
        fi
    done
    (( ${#TEAM_GPT_NOT_READY[@]} == 0 ))
}

# _team_gpt_record_mode -- #2068 H1: after enable_services in GPT mode the mode file of lib/agent-mode-switch.sh says
# gpt, once systemd shows the main agent's GPT engine enabled and its Claude engine confirmed off (else not written,
# warned: the switch's status then names what runs).
_team_gpt_record_mode() {
    local m cu gu a f d
    m=$(_team_main_role)
    case "$m" in
        jarvis) cu=$JARVIS_UNIT; gu=$MAIN_GPT_UNIT ;;
        coder) cu=$CODER_UNIT; gu=$CODER_GPT_UNIT ;;
        richard) cu=claude-richard; gu=$RICHARD_GPT_UNIT ;;
        auditor) cu=$AUDITOR_CLAUDE_UNIT; gu=$AUDITOR_UNIT ;;
        *) cu=$LEAD_CLAUDE_UNIT; gu=$LEAD_UNIT ;;
    esac
    a=$(systemctl is-enabled "$gu" 2>/dev/null || true); a=${a%%$'\n'*}
    if [[ "$a" != enabled ]]; then
        warn "mode gpt NOT recorded: the main agent's GPT engine ${gu} is not enabled (${a:-no answer}); see: agent-mode-switch.sh status"
        return 0
    fi
    if ! _unit_confirmed_off "$cu"; then
        warn "mode gpt NOT recorded: ${cu} is not confirmed disabled and stopped (${UNIT_STATE_TXT}); see: agent-mode-switch.sh status"
        return 0
    fi
    # #2068 D2: only once the GPT engines of every chosen role are complete and enabled. A first pass before the
    # ChatGPT logins must not record gpt: the next run (after the logins) would be refused by azv_mode_guard.
    local -a incomplete=()
    _team_gpt_roles_ready || incomplete=("${TEAM_GPT_NOT_READY[@]}")
    if (( TEAM_PREP_HOLD )) && (( ! TEAM_PREP_READY )); then incomplete+=("TEAM preparation not complete"); fi
    if (( ${#incomplete[@]} )); then
        printf -v a '%s; ' "${incomplete[@]}"
        warn "mode gpt NOT recorded: the GPT engines of the chosen roles are not complete yet (${a%; }). Do the ChatGPT logins named above, then re-run the installer."
        return 0
    fi
    f="${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}"
    d=$(dirname -- "$f")
    if install -d -m 0755 -o root -g root "$d" && printf 'gpt\n' >"${f}.new" && mv -fT -- "${f}.new" "$f" \
            && [[ -f "$f" && ! -L "$f" && "$(head -n1 -- "$f")" == gpt ]]; then
        ok "Mode recorded: gpt (${f}) -- no Claude login on this server, the team runs on its GPT engines; \`mode claude\` works once the owner has logged in to Claude."
    else
        rm -f -- "${f}.new" 2>/dev/null || true
        warn "Could not write ${f} (mode gpt): the switch reads the mode from the main agent's units instead."
    fi
}

enable_services() {
    step 13 "Enabling systemd services (and starting if OAuth is already set up)"

    systemctl daemon-reload

    # #2068 H1: a role selection and no Claude login at all = the team starts on its GPT engines
    local gpt_start=0
    if _team_gpt_start; then
        gpt_start=1
        log "No Claude login on this server (${AGENT_HOME}/.claude/.credentials.json, $(claude_token_env_file)): every chosen role starts on its GPT engine (mode gpt)."
    fi

    local oauth_ready="no"
    if _first_engine_login_ok; then   # .credentials.json, else the role's usable token file (#2068)
        oauth_ready="yes"
    fi

    # Always enable (on-boot auto-start). If tokens are present we also try
    # start -- but only when OAuth credentials exist, otherwise the unit crashes.
    # Decide by the written channel.env: a token filled in by hand earlier
    # counts even when this run got no answer.
    if ! role_selected jarvis; then
        log "${JARVIS_UNIT}: Jarvis is not among the chosen roles (${TEAM_ROLES_SEL}), not installed."
    elif ! _env_has_value "${JARVIS_ENV_DIR}/channel.env" TELEGRAM_BOT_TOKEN; then
        log "${JARVIS_UNIT} NOT enabled (no token) -- fill ${JARVIS_ENV_DIR}/channel.env, see the final notes."
    elif (( gpt_start )); then
        _enable_gpt_engine jarvis "$JARVIS_UNIT" "$MAIN_GPT_UNIT"
    elif _engine_partner_blocks "$MAIN_GPT_UNIT"; then
        warn "${JARVIS_UNIT} NOT enabled: the main agent runs on ${MAIN_GPT_UNIT} (mode switch) or its state is not confirmed disabled and stopped (${UNIT_STATE_TXT}); switch back with \`mode claude\` or stop it first."
    elif ! _retire_legacy_gateway; then
        # Two pollers on one bot token fight (409): no start while the old one runs.
        warn "${JARVIS_UNIT} NOT started: old ${LEGACY_GATEWAY_UNIT} is still running. Stop it, then: sudo systemctl enable ${JARVIS_UNIT} && sudo systemctl restart ${JARVIS_UNIT}"
    else
        systemctl enable "${JARVIS_UNIT}.service" --quiet
        if [[ "$oauth_ready" == "yes" ]]; then
            # restart, not start: a re-run must pick up the new channel.env.
            if systemctl restart "${JARVIS_UNIT}.service" 2>/dev/null; then
                ok "${JARVIS_UNIT} enabled + started."
            else
                warn "${JARVIS_UNIT} enabled, but start failed -- check 'journalctl -u ${JARVIS_UNIT}'."
            fi
        else
            log "${JARVIS_UNIT} enabled -- will start after OAuth under ${AGENT_USER}."
        fi
    fi

    if [[ "$CODER_INSTALLED" == "1" ]]; then
        if ! _env_has_value "${CODER_ENV_DIR}/channel.env" TELEGRAM_BOT_TOKEN; then
            log "${CODER_UNIT} NOT enabled (no token in ${CODER_ENV_DIR}/channel.env)."
        elif (( gpt_start )); then
            _enable_gpt_engine coder "$CODER_UNIT" "$CODER_GPT_UNIT"
        elif _engine_partner_blocks "$CODER_GPT_UNIT"; then
            warn "${CODER_UNIT} NOT enabled: the Coder runs on ${CODER_GPT_UNIT} (mode switch) or its state is not confirmed disabled and stopped (${UNIT_STATE_TXT})."
        else
            systemctl enable "${CODER_UNIT}.service" --quiet
            if [[ "$oauth_ready" == "yes" ]]; then
                if systemctl restart "${CODER_UNIT}.service" 2>/dev/null; then
                    ok "${CODER_UNIT} enabled + started."
                else
                    warn "${CODER_UNIT} enabled, but start failed -- check 'journalctl -u ${CODER_UNIT}'."
                fi
            else
                log "${CODER_UNIT} enabled -- will start after OAuth under ${AGENT_USER}."
            fi
        fi
    fi

    if [[ "$AUDITOR_INSTALLED" == "1" ]] && _engine_partner_blocks "$AUDITOR_CLAUDE_UNIT"; then
        # the switch moved the Auditor to its Claude engine: hermes-auditor next to it = two engines on one bot
        warn "${AUDITOR_UNIT} NOT enabled: the Auditor runs on ${AUDITOR_CLAUDE_UNIT} (mode switch) or its state is not confirmed disabled and stopped (${UNIT_STATE_TXT}); ${AUDITOR_UNIT} stays as it was."
    elif [[ "$AUDITOR_INSTALLED" == "1" ]]; then
        systemctl enable "${AUDITOR_UNIT}.service" "${AUDITOR_BRIDGE_UNIT}.service" --quiet
        if _auditor_logged_in; then
            if systemctl restart "${AUDITOR_UNIT}.service" "${AUDITOR_BRIDGE_UNIT}.service" 2>/dev/null; then
                ok "${AUDITOR_UNIT} + ${AUDITOR_BRIDGE_UNIT} enabled + started."
            else
                warn "${AUDITOR_UNIT} enabled, but start failed -- check 'journalctl -u ${AUDITOR_UNIT}'."
            fi
        else
            log "${AUDITOR_UNIT} enabled -- will start after the ChatGPT login under ${AGENT_USER} (final notes)."
        fi
    fi

    # Руководитель (lead): GPT is its default engine, like the Auditor's
    if [[ "$LEAD_INSTALLED" == "1" ]] && _engine_partner_blocks "$LEAD_CLAUDE_UNIT"; then
        warn "${LEAD_UNIT} NOT enabled: the Lead runs on ${LEAD_CLAUDE_UNIT} (mode switch) or its state is not confirmed disabled and stopped (${UNIT_STATE_TXT}); ${LEAD_UNIT} stays as it was."
    elif [[ "$LEAD_INSTALLED" == "1" && "$LEAD_ENGINE_OK" != "1" ]]; then
        warn "${LEAD_UNIT} NOT enabled: its Hermes config or the required plugin secretguard is not on (see above); re-run the installer."
    elif [[ "$LEAD_INSTALLED" == "1" ]]; then
        systemctl enable "${LEAD_UNIT}.service" --quiet
        if _hermes_logged_in_at "$(lead_hermes_home)"; then
            if systemctl restart "${LEAD_UNIT}.service" 2>/dev/null; then
                ok "${LEAD_UNIT} enabled + started."
            else
                warn "${LEAD_UNIT} enabled, but start failed -- check 'journalctl -u ${LEAD_UNIT}'."
            fi
        else
            log "${LEAD_UNIT} enabled -- will start after the ChatGPT login in $(lead_hermes_home) (final notes)."
        fi
    fi

    if [[ -n "$RICHARD_BOT_TOKEN" ]] && (( gpt_start )); then
        # the doctor on GPT: claude-richard stays installed, disabled, for a later `mode claude`
        _enable_gpt_engine richard claude-richard "$RICHARD_GPT_UNIT"
    elif [[ -n "$RICHARD_BOT_TOKEN" ]] && _engine_partner_blocks "$RICHARD_GPT_UNIT"; then
        warn "claude-richard NOT enabled: Richard runs on ${RICHARD_GPT_UNIT} (mode switch) or its state is not confirmed disabled and stopped (${UNIT_STATE_TXT})."
    elif [[ -n "$RICHARD_BOT_TOKEN" ]]; then
        systemctl enable claude-richard.service --quiet
        if [[ "$oauth_ready" == "yes" ]]; then
            # restart, not start: a Richard already running keeps its old environment (no token file) under start
            if systemctl restart claude-richard.service 2>/dev/null; then
                ok "claude-richard enabled + started."
            else
                warn "claude-richard enabled, but start failed -- check 'journalctl -u claude-richard'."
            fi
        else
            log "claude-richard enabled -- will start after OAuth under ${AGENT_USER}."
        fi
    else
        log "claude-richard NOT enabled (no token)."
    fi

    if (( gpt_start )); then _team_gpt_record_mode; fi
}

# _retire_legacy_gateway -- migrated server: back up and stop claude-gateway.
# Its files stay on disk; `install.sh --rollback` turns it back on.
# Returns 1 (gateway left as it was, or still active/enabled) when the backup
# or the stop fails.
_retire_legacy_gateway() {
    local unit_file="/etc/systemd/system/${LEGACY_GATEWAY_UNIT}.service"
    local legacy_dir="${AGENT_HOME}/${LEGACY_GATEWAY_DIR_NAME}"
    if [[ ! -f "$unit_file" ]]; then
        return 0
    fi
    if ! systemctl is-enabled --quiet "$LEGACY_GATEWAY_UNIT" 2>/dev/null \
            && ! systemctl is-active --quiet "$LEGACY_GATEWAY_UNIT" 2>/dev/null; then
        return 0    # already retired by an earlier run
    fi

    # No backup, no switch: the gateway keeps running untouched.
    local backup_dir
    backup_dir="${LEGACY_BACKUP_ROOT}/claude-gateway-$(date +%Y%m%d-%H%M%S)"
    if ! install -d -m 0700 -o root -g root "$LEGACY_BACKUP_ROOT" "$backup_dir" \
            || ! cp -a "$unit_file" "${backup_dir}/"; then
        err "Backup of ${unit_file} to ${backup_dir} failed."
        return 1
    fi
    if [[ -d "$legacy_dir" ]] && ! tar -C "$AGENT_HOME" --exclude="${LEGACY_GATEWAY_DIR_NAME}/.venv" \
            -czf "${backup_dir}/claude-gateway-dir.tgz" "$LEGACY_GATEWAY_DIR_NAME"; then
        err "Backup of ${legacy_dir} to ${backup_dir} failed."
        return 1
    fi

    systemctl disable --now "${LEGACY_GATEWAY_UNIT}.service" --quiet || true
    # Still running now, or enabled to come back at boot: both mean two pollers.
    if systemctl is-active --quiet "$LEGACY_GATEWAY_UNIT" 2>/dev/null \
            || systemctl is-enabled --quiet "$LEGACY_GATEWAY_UNIT" 2>/dev/null; then
        err "Could not stop + disable ${LEGACY_GATEWAY_UNIT} (backup: ${backup_dir})."
        return 1
    fi
    ok "Old ${LEGACY_GATEWAY_UNIT} stopped + disabled (backup: ${backup_dir}). Undo: sudo bash install.sh --rollback"
}

# =============================================================================
# ROLLBACK (--rollback): Jarvis back to the old claude-gateway unit
# =============================================================================

rollback_to_gateway() {
    if [[ $EUID -ne 0 ]]; then
        die "Run as root: sudo $0 --rollback"
    fi

    if [[ ! -f "/etc/systemd/system/${LEGACY_GATEWAY_UNIT}.service" ]]; then
        # Checked first: with nothing to return to, a working Jarvis stays up.
        warn "No ${LEGACY_GATEWAY_UNIT} unit on this server (installed straight on the plugin) -- nothing to return to, ${JARVIS_UNIT} left as it is."
        return 0
    fi
    if [[ -f "/etc/systemd/system/${JARVIS_UNIT}.service" ]]; then
        systemctl disable --now "${JARVIS_UNIT}.service" --quiet || true
        if systemctl is-active --quiet "$JARVIS_UNIT" 2>/dev/null \
                || systemctl is-enabled --quiet "$JARVIS_UNIT" 2>/dev/null; then
            die "Could not stop + disable ${JARVIS_UNIT}; not starting ${LEGACY_GATEWAY_UNIT} next to it (one bot token, two pollers)."
        fi
        ok "${JARVIS_UNIT} stopped + disabled (plugin files kept)."
    fi

    systemctl daemon-reload
    systemctl enable --now "${LEGACY_GATEWAY_UNIT}.service" --quiet \
        || die "Could not start ${LEGACY_GATEWAY_UNIT} -- check 'journalctl -u ${LEGACY_GATEWAY_UNIT}'."
    ok "${LEGACY_GATEWAY_UNIT} enabled + started. Switch to the plugin again: sudo bash install.sh"
}

# =============================================================================
# FINAL BANNER
# =============================================================================

# report_claude_plan [credentials.json] -- prints the plan of the Claude account the
# agents run on (subscriptionType only; tokens are never read out). "pro" gets a
# warning: its usage limit stops a working agent for hours several times a day.
report_claude_plan() {
    local cred=${1:-"${AGENT_HOME}/.claude/.credentials.json"} plan
    if [[ ! -s "$cred" && $# -eq 0 ]] && _claude_token_env_ok; then
        # token login (#2068): no .credentials.json, so no plan to read; the value is never looked at
        ok "Claude account: logged in by the long-lived token in $(claude_token_env_file) (the plan is not readable from it)."
        return 0
    fi
    if [[ ! -s "$cred" ]]; then
        warn "Claude account: not logged in yet. After 'claude auth login' check the plan:"
        warn "  sudo -u ${AGENT_USER} jq -r .claudeAiOauth.subscriptionType ${cred}"
        return 0
    fi
    plan=$(jq -r '.claudeAiOauth.subscriptionType // "unknown" | tostring | .[0:32]' "$cred" 2>/dev/null) || plan="unreadable"
    plan=${plan//[^A-Za-z0-9_.-]/}
    case "${plan,,}" in
        pro)
            if [[ "${SOLO:-0}" == "1" ]]; then
                # One personal agent («Агент за вечер») is sold for Pro: no «too small», only when to move up.
                ok "Claude account plan: pro -- enough for one personal agent on a normal day; if the limit"
                ok "  stops it often, move to Max."
            else
                warn "Claude account plan: pro -- too small for agents that work all day: the usage limit"
                warn "  stops them for hours. Use Max (max) for this server."
            fi ;;
        "")
            warn "Claude account plan: unknown" ;;
        *)
            ok "Claude account plan: ${plan}" ;;
    esac
}

# _auditor_final_notes -- the owner's ChatGPT login step for the Auditor (only when it is installed).
# _offsite_pubkey -- the public deploy key read AS the agent (a link it planted never makes root print
# another file), shown only when it has the shape of a key.
_offsite_pubkey() {
    local k
    k=$(as_agent head -n 1 -- "${AGENT_HOME}/.ssh/offsite_ed25519.pub" 2>/dev/null | head -c 2000 || true)
    if [[ "$k" =~ ^ssh-ed25519\ [A-Za-z0-9+/]+=*(\ [A-Za-z0-9._@-]*)?$ ]]; then printf '%s' "$k"
    else printf '<no key yet: sudo %s>' "$(basename "$OFFSITE_SETUP_BIN")"; fi
}

# _offsite_final_notes -- the off-server memory copy: on, or the key and the three steps to turn it on.
_offsite_final_notes() {
    local repo
    repo=$(_guard_conf_get "${GUARD_LIB_DIR}/guard.conf" OFFSITE_REPO)
    if [[ -n "$repo" ]]; then
        printf '  %b2b.%b Off-server memory copy: nightly to %s (check: sudo %s %s)\n' "$C_YELLOW" "$C_NC" "$repo" "$(basename "$OFFSITE_SETUP_BIN")" "$repo"
        return 0
    fi
    cat <<EON
  $(printf '%b' "$C_YELLOW")2b.$(printf '%b' "$C_NC") Off-server memory copy is OFF (no GitHub repo given). The STUDENT makes a PRIVATE repo on github.com,
      adds this deploy key there (Settings -> Deploy keys, "Allow write access"):

        $(_offsite_pubkey)

      then: sudo $(basename "$OFFSITE_SETUP_BIN") git@github.com:<owner>/<repo>.git

EON
}

_auditor_final_notes() {
    [[ "$AUDITOR_INSTALLED" == "1" ]] || return 0
    local state="not logged in yet"
    _auditor_logged_in && state="logged in"
    cat <<EON
  $(printf '%b' "$C_YELLOW")2a.$(printf '%b' "$C_NC") Auditor (Hermes on GPT), ChatGPT login: ${state}. The STUDENT does it (their ChatGPT account),
      once, under ${AGENT_USER}. In ChatGPT: Settings -> Security -> enable device code authorization for Codex. Then:

        sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=$(auditor_hermes_home) $(auditor_hermes_bin) auth add openai-codex --type oauth --no-browser'

      Open the link it prints, enter the code, then start and check:

        sudo systemctl restart ${AUDITOR_UNIT} ${AUDITOR_BRIDGE_UNIT}
        systemctl is-active ${AUDITOR_UNIT} ${AUDITOR_BRIDGE_UNIT}
        sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=$(auditor_hermes_home) $(auditor_hermes_bin) plugins list'

      Model: ${GPT_MODEL_DEFAULT} by default; another one: sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=$(auditor_hermes_home) $(auditor_hermes_bin) model'
      Agents give it tasks: python3 ${GUARD_LIB_DIR}/auditor-ask.py --from jarvis "task"
      Lesson: docs/lesson-auditor.md in the installer repo.

EON
}

# _lead_final_notes -- the owner's ChatGPT login step for the Lead (Руководитель, only when it is installed).
# Codex team r6 M-R6-2: the start step depends on which engine of the lead may run: while claude-lead runs (or its
# state is not confirmed off) hermes-lead is never started by hand (two engines on one bot), the team switch moves it;
# a primary engine that is not fit to run is not started either; on a TEAM install the installer re-run checks both
# engines and starts hermes-lead itself.
_lead_final_notes() {
    local state="not logged in yet" hh start
    hh=$(lead_hermes_home)
    if [[ "$LEAD_INSTALLED" != "1" ]]; then
        [[ "$LEAD_PRESENT" == "1" ]] || return 0
        cat <<EON
  $(printf '%b' "$C_YELLOW")2c.$(printf '%b' "$C_NC") Lead (Руководитель): installed on this server, but its bot token is gone (${hh}/.env):
      $(_lead_lost_token_text)

EON
        return 0
    fi
    _hermes_logged_in_at "$hh" && state="logged in"
    if _engine_partner_blocks "$LEAD_CLAUDE_UNIT"; then
        start="Do NOT start ${LEAD_UNIT} by hand: the Lead runs on ${LEAD_CLAUDE_UNIT} now (team mode claude, the same bot).
      After the login re-run the installer (it checks both engines of the Lead), then move the whole team with
      the switch: \`mode gpt\` in the chat, or: sudo bash ${GUARD_LIB_DIR}/agent-mode-switch.sh gpt"
    elif [[ "$LEAD_ENGINE_OK" != "1" ]]; then
        start="${LEAD_UNIT} stays off: its Hermes config or the required plugin secretguard is not on (see the warnings
      above). Fix that, then re-run the installer; do not start ${LEAD_UNIT} by hand."
    elif dual_engine_wanted; then
        start="Then re-run the installer: it checks both engines of the Lead and starts ${LEAD_UNIT} (only while
      ${LEAD_CLAUDE_UNIT} is off). Check: systemctl is-active ${LEAD_UNIT}"
    else
        start="Then start and check:

        sudo systemctl restart ${LEAD_UNIT}
        systemctl is-active ${LEAD_UNIT}"
    fi
    cat <<EON
  $(printf '%b' "$C_YELLOW")2c.$(printf '%b' "$C_NC") Lead (Руководитель, Hermes on GPT by default), ChatGPT login: ${state}. Once, under ${AGENT_USER}:

        $(_hermes_login_cmd "$hh")

      ${start}

      Role: ${hh}/SOUL.md (templates/lead-SOUL.md). Its Claude engine ${LEAD_CLAUDE_UNIT} is the second engine of the
      TEAM switch (2b). Remove the role: sudo systemctl disable --now ${LEAD_UNIT} ${LEAD_CLAUDE_UNIT}

EON
}

# _coder_unit_word -- " channel-coder" when Coder is installed, else nothing (for the command lines).
_coder_unit_word() {
    [[ "$CODER_INSTALLED" == "1" ]] && printf ' %s' "$CODER_UNIT"
    return 0
}

# _richard_unit_word -- " claude-richard" unless --solo skipped Richard (no unit on this server).
_richard_unit_word() {
    [[ "$RICHARD_SKIPPED" == "1" ]] || printf ' %s' claude-richard
    return 0
}

# _jarvis_no_bot_notes -- the Russian how-to when --solo ran without the Jarvis bot (#1920 a); else nothing.
_jarvis_no_bot_notes() {
    [[ "$JARVIS_SKIPPED" == "1" ]] || return 0
    printf '\n\n%bОсновной агент: бот пока не подключён, служба %s не включена.%b Создай бота у @BotFather (/newbot),\n' \
        "$C_YELLOW" "$JARVIS_UNIT" "$C_NC"
    printf '  впиши его строкой TELEGRAM_BOT_TOKEN=<токен> в %s/channel.env\n' "$JARVIS_ENV_DIR"
    printf '  (свой id из @userinfobot в TELEGRAM_ALLOWED_USER_IDS и TELEGRAM_ALLOWED_CHAT_IDS), затем:\n'
    printf '      systemctl enable --now %s\n' "$JARVIS_UNIT"
}

final_instructions() {
    local jarvis_label="@${JARVIS_BOT_USERNAME:-<fill-in>}"
    local richard_label="@${RICHARD_BOT_USERNAME:-<fill-in>}"
    local tokens_filled sp_plugin_line="" sp_check_line=""
    # --solo installs no Superpowers: no lines about it.
    if [[ "$SOLO" != "1" ]]; then
        sp_plugin_line=$'\n'"  - Plugin:    ${AGENT_HOME}/.claude/plugins/superpowers/"
        sp_check_line=$'\n'"        ls ${AGENT_HOME}/.claude/plugins/superpowers/skills/ 2>/dev/null | wc -l"
    fi
    tokens_filled="Jarvis token: $([[ -n "$JARVIS_BOT_TOKEN" ]] && echo yes || echo no), Richard token: $([[ -n "$RICHARD_BOT_TOKEN" ]] && echo yes || echo no), your user ID: $([[ -n "$TG_USER_ID" ]] && echo yes || echo no)"

    cat <<EOF

$(printf '%b' "$C_GREEN")================================================================================
  НЕЙРООТДЕЛ: neurootdel-install v${INSTALLER_VERSION} complete.  Agent-native flow: the root-Claude
  agent will configure the rest.  Do NOT run commands by hand below.
================================================================================$(printf '%b' "$C_NC")

Installed on this VPS:
  - User:      ${AGENT_USER} (${AGENT_HOME})
  - Claude:    ${AGENT_HOME}/.local/bin/claude  (per-user, on PATH)
  - Jarvis:    ${AGENT_HOME}/.claude-lab/jarvis/.claude/  (systemd: ${JARVIS_UNIT})
               env: ${JARVIS_ENV_DIR}/channel.env
  - Coder:     $([[ "$CODER_INSTALLED" == "1" ]] && echo "${AGENT_HOME}/.claude-lab/coder/.claude/  (systemd: ${CODER_UNIT}, env: ${CODER_ENV_DIR}/channel.env, bot: @${CODER_BOT_USERNAME:-<fill-in>})" || echo "not installed: intensive stage (its own bot): sudo bash install.sh --stage intensive")
  - Richard:   $([[ "$RICHARD_SKIPPED" == "1" ]] && echo "not installed: --solo without his bot (add: sudo NEUROOTDEL_RICHARD_BOT_TOKEN=<token> bash install.sh --solo)" || echo "${RICHARD_HOME}                       (systemd: claude-richard)")
  - Lead:      $([[ "$LEAD_INSTALLED" == "1" ]] && echo "$(lead_hermes_home)/  (Руководитель, Hermes on GPT, systemd: ${LEAD_UNIT}, Claude engine: ${LEAD_CLAUDE_UNIT}, bot: @${LEAD_BOT_USERNAME:-<fill-in>}, role: $(lead_hermes_home)/SOUL.md)" || { [[ "$LEAD_PRESENT" == "1" ]] && echo "installed, NOT ready: its bot token is gone (see 2c)"; } || echo "not installed: intensive stage (its own bot): sudo bash install.sh --stage intensive")
  - Auditor:   $([[ "$AUDITOR_INSTALLED" == "1" ]] && echo "$(auditor_hermes_home)/  (Hermes on GPT, systemd: ${AUDITOR_UNIT} + ${AUDITOR_BRIDGE_UNIT}, bot: @${AUDITOR_BOT_USERNAME:-<fill-in>}, role: $(auditor_hermes_home)/SOUL.md)" || echo "not installed: intensive stage (its own bot): sudo bash install.sh --stage intensive")
  - Skills:    ${AGENT_HOME}/.claude-lab/jarvis/.claude/skills/  ($(( ${#SKILLS_FROM_TEMPLATE[@]} + ${#SKILLS_FROM_INSTALLER[@]} )) skills)
  - Login watch: hourly, the agent's own bot tells you when Claude login is lost
                 (stop: touch /var/lib/${AGENT_USER}-auth-watch/STOP)${sp_plugin_line}
  - Sudoers:   ${SUDOERS_FILE}  (narrow, 0440)

$(printf '%b' "$C_BOLD")Tokens filled during install:$(printf '%b' "$C_NC") ${tokens_filled}$(_jarvis_no_bot_notes)

$(printf '%b' "$C_BOLD")NEXT STEPS -- these are for the root-Claude agent, not the student:$(printf '%b' "$C_NC")

  $(printf '%b' "$C_YELLOW")1.$(printf '%b' "$C_NC") One-time Anthropic OAuth under ${AGENT_USER} (interactive -- opens browser):

        sudo -u ${AGENT_USER} -i bash -lc 'claude auth login'

      Credentials land in ${AGENT_HOME}/.claude/ and are shared by both agents.
      Check the plan$([[ "$SOLO" == "1" ]] && echo " (pro is enough for one agent; Max if the limit stops it often)" || echo ' (must not be "pro")'): sudo -u ${AGENT_USER} jq -r .claudeAiOauth.subscriptionType ${AGENT_HOME}/.claude/.credentials.json

  $(printf '%b' "$C_YELLOW")2.$(printf '%b' "$C_NC") If tokens were skipped during install, fill them now and restart:

        # Jarvis: ${JARVIS_ENV_DIR}/channel.env --
        #   TELEGRAM_BOT_TOKEN=<token>, and your id in BOTH
        #   TELEGRAM_ALLOWED_USER_IDS=<id> and TELEGRAM_ALLOWED_CHAT_IDS=<id>
        #   Permission prompts ("allow this command?") go only to TELEGRAM_ALLOWED_USER_IDS
        # Richard: $([[ "$RICHARD_SKIPPED" == "1" ]] && echo "not installed -- sudo NEUROOTDEL_RICHARD_BOT_TOKEN=<token> bash install.sh --solo" || echo "${RICHARD_HOME}/.env -- TELEGRAM_BOT_TOKEN=..., ALLOWED_USERS=<id>")

        sudo systemctl enable ${JARVIS_UNIT}$(_coder_unit_word)$(_richard_unit_word)
        sudo systemctl restart ${JARVIS_UNIT}$(_coder_unit_word)$(_richard_unit_word)
        sudo systemctl status  ${JARVIS_UNIT}$(_coder_unit_word)$(_richard_unit_word) --no-pager
        sudo journalctl -u ${JARVIS_UNIT} -f       # Jarvis logs
        sudo -u ${AGENT_USER} tmux -L ${JARVIS_UNIT} capture-pane -p -t ${JARVIS_UNIT} | tail -30   # Jarvis screen

      Undo the switch to the plugin (servers that had claude-gateway):

        sudo bash install.sh --rollback

$(_auditor_final_notes)
$(_lead_final_notes)
$(_dual_engine_final_notes)
$(_offsite_final_notes)
  $(printf '%b' "$C_YELLOW")3.$(printf '%b' "$C_NC") Smoke-checks:

        id ${AGENT_USER}                                      # uid >= 1000
        node -v                                                 # v22+
        python3 --version                                       # 3.12+
        sudo -u ${AGENT_USER} bash -lc 'which claude'         # ${AGENT_HOME}/.local/bin/claude
        ls ${AGENT_HOME}/.claude-lab/jarvis/.claude/          # CLAUDE.md, core/, skills/
        systemctl is-active ${JARVIS_UNIT}                       # active (after steps 1+2)
$([[ "$RICHARD_SKIPPED" == "1" ]] || printf '\n        systemctl is-active claude-richard                      # active (after steps 1+2)')$([[ "$CODER_INSTALLED" == "1" ]] && printf '\n        systemctl is-active %s                       # active (after steps 1+2)' "$CODER_UNIT")
        ls -la ${SUDOERS_FILE}                    # exists, 0440
        ls ${AGENT_HOME}/.claude-lab/jarvis/.claude/skills/ | wc -l   # $(( ${#SKILLS_FROM_TEMPLATE[@]} + ${#SKILLS_FROM_INSTALLER[@]} ))${sp_check_line}

  $(printf '%b' "$C_YELLOW")4.$(printf '%b' "$C_NC") Group watch (status: ${GROUP_WATCH_STATUS:-off}). The main agent does not see group messages by itself;
      with a Telegram user-account chip on this server, turn it on for a group (its id also goes into
      TELEGRAM_ALLOWED_CHAT_IDS of ${JARVIS_ENV_DIR}/channel.env):

        sudo NEUROOTDEL_GROUP_WATCH_CHAT_ID=<-100...> NEUROOTDEL_GROUP_WATCH_CHIP=http://127.0.0.1:<port> bash install.sh
        # every human message wakes it only with NEUROOTDEL_GROUP_WATCH_ALL_HUMAN=1 (default: tag/reply/name)
        # stop: sudo touch /var/lib/${AGENT_USER}-group-watch/main/STOP && sudo systemctl disable --now ${AGENT_USER}-group-watch@main

  $(printf '%b' "$C_YELLOW")5.$(printf '%b' "$C_NC") Student talks to the main agent in Telegram: ${jarvis_label} (it asks for its name at the first meeting)
$([[ "$RICHARD_SKIPPED" == "1" ]] || printf '      If the main agent dies, the student messages the doctor:  %s\n' "$richard_label")

  $(printf '%b' "$C_YELLOW")6.$(printf '%b' "$C_NC") End-of-stage check (stage: ${STAGE:-workshop}), runs below now and any time later,
      after the logins of steps 1-2 run it again, every line must be ✅:

        sudo neurootdel-verify

EOF
}

# =============================================================================
# MAIN
# =============================================================================

# parse_args <args...> -- --solo, --azv-owner-rules, --stage workshop|intensive (or --stage=...). A wrong stage stops here.
parse_args() {
    while (($#)); do
        case "$1" in
            --solo) SOLO=1 ;;
            --azv-owner-rules) AZV_OWNER_RULES_ONLY=1 ;;
            --update) UPDATE_MODE=1; SOLO=1 ;;
            --profile)
                [[ $# -ge 2 ]] || die "--profile needs a value: default or gpt-only."
                PROFILE="$2"; shift ;;
            --profile=*) PROFILE="${1#--profile=}" ;;
            --uninstall) GPT_UNINSTALL=1 ;;
            --stage)
                [[ $# -ge 2 ]] || die "--stage needs a value: workshop or intensive."
                STAGE_ARG="$2"; shift ;;
            --stage=*) STAGE_ARG="${1#--stage=}"; [[ -n "$STAGE_ARG" ]] || die "--stage needs a value: workshop or intensive." ;;
            --tariff)
                [[ $# -ge 2 ]] || die "--tariff needs a value: SOLO, TEAM or AGENCY."
                AZV_TARIFF_ARG="$2"; shift ;;
            --tariff=*) AZV_TARIFF_ARG="${1#--tariff=}" ;;
            --roles)
                [[ $# -ge 2 ]] || die "--roles needs a value, e.g. --roles lead,richard (roles: ${TEAM_ROLE_NAMES[*]})."
                ROLES_ARG="$2"; shift ;;
            --roles=*) ROLES_ARG="${1#--roles=}"
                [[ -n "$ROLES_ARG" ]] || die "--roles needs a value, e.g. --roles lead,richard (roles: ${TEAM_ROLE_NAMES[*]})." ;;
            *) warn "Unknown argument ignored: $1" ;;
        esac
        shift
    done
    [[ -z "$STAGE_ARG" || "$STAGE_ARG" == workshop || "$STAGE_ARG" == intensive ]] \
        || die "--stage must be workshop or intensive (got: ${STAGE_ARG:-<empty>})."
    [[ "$AZV_TARIFF_ARG" == SOLO || "$AZV_TARIFF_ARG" == TEAM || "$AZV_TARIFF_ARG" == AGENCY ]] \
        || die "--tariff must be SOLO, TEAM or AGENCY (got: ${AZV_TARIFF_ARG:-<empty>})."
    [[ "$PROFILE" == default || "$PROFILE" == gpt-only ]] \
        || die "--profile must be default or gpt-only (got: ${PROFILE:-<empty>})."
    # --uninstall alone: the marker says which profile this server has
    # (no marker at all: an uninstall that already ran, "nothing to do"; a marker of another kind is refused below)
    if [[ "$GPT_UNINSTALL" == 1 && "$PROFILE" == default ]]; then
        local mk first
        mk=$(_marker_kind "${GUARD_LIB_DIR}/profile") \
            || die "${GUARD_LIB_DIR}/profile cannot be checked: nothing was changed."
        if [[ "$mk" == absent ]]; then
            PROFILE=gpt-only
        elif [[ "$mk" == file ]]; then
            first=$(head -n 1 "${GUARD_LIB_DIR}/profile") || die "Could not read ${GUARD_LIB_DIR}/profile: nothing was changed."
            [[ "$first" != gpt-only ]] || PROFILE=gpt-only
        fi
    fi
    [[ "$GPT_UNINSTALL" != 1 || "$PROFILE" == gpt-only ]] || die "--uninstall works only with --profile gpt-only."
    if [[ "$PROFILE" == gpt-only && ( "$SOLO" == 1 || "$UPDATE_MODE" == 1 || "$AZV_OWNER_RULES_ONLY" == 1 || -n "$STAGE_ARG" ) ]]; then
        die "--profile gpt-only does not combine with --solo, --update, --azv-owner-rules or --stage."
    fi
    # #2068 decision 2: a role selection is a TEAM install choice; gpt-only has its fixed set (agent + doctor), an
    # update keeps the roles recorded on the server
    if [[ -n "$ROLES_ARG" || -n "$(env_value ROLES)" ]]; then
        [[ "$PROFILE" != gpt-only ]] \
            || die "--roles (NEUROOTDEL_ROLES) is for the TEAM install; the gpt-only profile always installs its agent and the server doctor. Nothing was changed."
        [[ "$UPDATE_MODE" != 1 && "$AZV_OWNER_RULES_ONLY" != 1 ]] \
            || die "--roles (NEUROOTDEL_ROLES) does not combine with --update or --azv-owner-rules: they keep the roles recorded on this server. Add roles with: sudo bash install.sh --roles <list>. Nothing was changed."
    fi
}

# --- gpt-only profile: checks that must run before anything is installed or changed ---------------------------------------
# _gpt_py -- the interpreter of lib/gpt_ownership.py (GPT_PYTHON overrides it, for the tests).
_gpt_py() { printf '%s' "${GPT_PYTHON:-python3}"; }
_gpt_python_ok() {
    local py; py=$(_gpt_py)
    command -v "$py" >/dev/null 2>&1 || return 1
    "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1
}
_gpt_python_msg() { printf 'Python 3.8 or newer is needed (%s): nothing was changed. Install it (apt install python3) and run the installer again.' "$(_gpt_py)"; }
# _marker_kind <path> -- absent | file | other; rc 2 (and a message) when the path cannot be checked: a failing check is never "absent"
_marker_kind() {
    local out rc=0
    out=$(LC_ALL=C stat -c %F -- "$1" 2>&1) || rc=$?
    if [[ "$rc" == 0 ]]; then
        case "$out" in "regular file"|"regular empty file") echo file ;; *) echo other ;; esac
        return 0
    fi
    if [[ "$out" == *"No such file or directory"* ]]; then echo absent; return 0; fi
    printf 'Cannot check %s: %s\n' "$1" "$out" >&2
    return 2
}

# profile_guard -- the profile of a server changes only through the installer, on purpose: a server installed with
# gpt-only (marker <lib dir>/profile) is not touched by a default run, which would put the Claude stack on it.
profile_guard() {
    local have="" kind
    kind=$(_marker_kind "${GUARD_LIB_DIR}/profile") \
        || die "${GUARD_LIB_DIR}/profile cannot be checked: the profile of this server is unknown, nothing was changed."
    case "$kind" in
        absent) ;;
        file) have=$(head -n 1 "${GUARD_LIB_DIR}/profile") \
                || die "Could not read ${GUARD_LIB_DIR}/profile: the profile of this server cannot be read, nothing was changed." ;;
        *) die "${GUARD_LIB_DIR}/profile is not a plain file: the profile of this server cannot be read, nothing was changed." ;;
    esac
    if [[ "$have" == gpt-only && "$PROFILE" != gpt-only ]]; then
        die "This server is installed with the gpt-only profile (no Claude). To change it: sudo bash install.sh --profile gpt-only --uninstall first."
    fi
}

# azv_refresh_correction_hooks -- installed «Агент за вечер»: the two correction hooks of this
# installer (their solo branch sends the owner's correction to core/rules.md) into the root-owned
# lib dir, the previous copy kept as .bak-<date>-owner-work. A file already current, a hook not on
# this install, or one an old guard_conf.py could not run is left alone.
azv_refresh_correction_hooks() {
    local n src dst left=0
    if [[ ! -d "${GUARD_LIB_DIR}/hooks" || -L "${GUARD_LIB_DIR}" || -L "${GUARD_LIB_DIR}/hooks" ]]; then
        warn "${GUARD_LIB_DIR}/hooks missing -- correction hooks not updated."
        return 1
    fi
    for n in correction-detector.py correction-closed.py; do
        src="${INSTALLER_ROOT}/lib/hooks/${n}"
        dst="${GUARD_LIB_DIR}/hooks/${n}"
        [[ -f "$src" ]] || { warn "${src} missing -- ${n} not updated."; left=1; continue; }
        # Not there = not registered on this install: nothing to update. A guard_conf.py older than
        # the hooks (no correction_group_chat_ids, before 05.11) would break them: left as they are.
        [[ -f "$dst" ]] || continue
        if ! grep -qF correction_group_chat_ids "${GUARD_LIB_DIR}/guard_conf.py" 2>/dev/null; then
            warn "${GUARD_LIB_DIR}/guard_conf.py is older than the correction hooks -- ${n} not updated (full re-run with --solo needed)."
            left=1
            continue
        fi
        cmp -s -- "$src" "$dst" && continue
        if [[ -f "$dst" ]]; then
            cp -p -- "$dst" "${dst}.bak-$(date +%Y%m%d-%H%M%S)-owner-work" \
                || { warn "Cannot back up ${dst} -- not updated."; left=1; continue; }
        fi
        install -m 0755 -o root -g root "$src" "$dst" || { warn "Cannot write ${dst}."; left=1; continue; }
        ok "Correction hook updated: ${dst}."
    done
    return "$left"
}

# azv_owner_rules_only -- --azv-owner-rules: on an installed «Агент за вечер» swaps the starter
# rules 1-4 for the owner-work rules 9-13 in the global CLAUDE.md, puts the solo texts into
# shared/team-rules.md and core/rules.md (_azv_fix), switches Superpowers off, updates the
# correction hooks (azv_refresh_correction_hooks) and
# does nothing else (no packages, questions, key, services). Stops on a server without --solo
# materials.
azv_owner_rules_only() {
    local f="${AGENT_HOME}/.claude/CLAUDE.md" real
    [[ -d "$AZV_AGENT_DIR" ]] \
        || die "Не найдено ${AZV_AGENT_DIR}: эта команда только для установленного «Агента за вечер»."
    real=$(readlink -f -- "$f") && [[ -f "$real" ]] \
        || die "Не найден файл ${f}: агент на этом сервере ещё не установлен."
    ensure_azv_owner_rules "$f"
    _azv_fix_file team "${AGENT_HOME}/.claude-lab/shared/team-rules.md"
    _azv_fix_file rules "${AGENT_HOME}/.claude-lab/jarvis/.claude/core/rules.md"
    ok "Правила работы с владельцем (9-13) стоят в ${f}, правки владельца пишутся в core/rules.md."
    if disable_superpowers; then
        ok "Superpowers выключен."
    else
        warn "Superpowers выключен не везде, причина выше. Напиши куратору."
    fi
    azv_refresh_correction_hooks || warn "Хуки поправок обновлены не все, причина выше. Напиши куратору."
    ok "Агент подхватит изменения с новой сессии (ночной сброс или перезапуск)."
}

# =============================================================================
# --update: an installed «Агент за вечер» gets the current rules, hooks and soul (#1920 d)
# =============================================================================
# The update IS the --solo re-run (kept values: owner, bot, names, models; owner files written
# only when missing; installer lines only between markers or as exact template lines), wrapped in:
#   update_prepare  agent stopped, every agent file copied (files.tgz + manifest) before anything;
#   update_finish   what changed, checked: memory, journals and the login byte for byte, the bot
#                   and access keys of channel.env, and every line the update removed from a text
#                   file must be the installer's own (report.txt); one result line + rollback line;
#   update_rollback puts back only what the update changed and drops only what it added.
UPDATE_MODE=0
UPDATE_DIR=""
UPDATE_DONE=0
UPDATE_BACKUP_ROOT="${LEGACY_BACKUP_ROOT}"
UPDATE_LAST_FILE="${INSTALL_STATE_ROOT}/last-update"
UPDATE_SYSTEMD_DIR="/etc/systemd/system"
UPDATE_CRON_DIR="/etc/cron.d"
UPDATE_CRONTAB_DIR="/var/spool/cron/crontabs"
UPDATE_SCRIPT_PATH="/root/neurootdel-install.sh"
UPDATE_REQUIRE_ROOT=1   # tests: 0
UPDATE_RICHARD_DIR="${RICHARD_HOME}"

# _update_units -- the agent units this install may have.
# cron too: its memory jobs (rotate, trim) and the guard must not write or restart anything between
# the two snapshots (crontab(1) itself works without the daemon).
# Codex team r5 (update / rollback): every engine unit of the team is here, both engines of every role, so the copy
# holds them together with the readiness state (_update_roots) and the update stops and starts them alike.
_update_units() {
    printf '%s\n' "$JARVIS_UNIT" "$CODER_UNIT" claude-richard "$AUDITOR_UNIT" "$AUDITOR_BRIDGE_UNIT" "$AUDITOR_CLAUDE_UNIT" \
        "$MAIN_GPT_UNIT" "$CODER_GPT_UNIT" "$RICHARD_GPT_UNIT" "$LEAD_UNIT" "$LEAD_CLAUDE_UNIT" cron
}
# _update_ready_roots -- the readiness state of the TEAM switch (Codex team r5 section 5): ready stamps, not-ready
# markers, the TEAM-preparation state, the mode file and the stored per-role result. In the copy together with the
# units, so a rollback puts back units and readiness of the same version (with or without READY_TAG). Every copy of
# the stored result is in it (Codex team r6 M-R6-1: the one next to a moved licence dir is what the switch reads).
_update_ready_roots() {
    printf '%s\n' "$(_engine_ready_dir)" "$(_engine_marker_dir)" "$(_team_prep_file)" \
        "${AZV_MODE_FILE:-/var/lib/${AGENT_USER}-mode/mode}"
    _de_status_files
}
# _se_switch_accepts <unit> [unit dir] [skip the TEAM-preparation state: 1] -- rc 0 when lib/agent-mode-switch.sh
# would take this second engine as ready: its unit file is there, no not-ready marker, a tagged unit has its stamp,
# the stored status the switch reads (_de_status_switch_file, Codex team r7 M-R7-1) does not say incomplete and no
# TEAM-preparation state is there (unless skipped: the engine's own layers only).
_se_switch_accepts() {
    local u=$1 f="${2:-/etc/systemd/system}/${1}.service"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    [[ ! -e "$(_engine_marker_dir)/${u}" && ! -L "$(_engine_marker_dir)/${u}" ]] || return 1
    if grep -qxF -- "$SE_READY_TAG" "$f" 2>/dev/null; then
        [[ -f "$(_engine_ready_dir)/${u}" && ! -L "$(_engine_ready_dir)/${u}" ]] || return 1
    fi
    ! _de_status_says_incomplete "$u" || return 1
    [[ "${3:-0}" == 1 ]] && return 0
    [[ ! -e "$(_team_prep_file)" && ! -L "$(_team_prep_file)" ]]
}
# _update_accepted_units [skip the TEAM-preparation state: 1] -- the second engines the switch would take now (one
# per line)
_update_accepted_units() {
    local r u
    for r in "${SECOND_ENGINE_ROLES[@]}"; do
        u=$(second_engine_unit "$r")
        _se_switch_accepts "$u" "$UPDATE_SYSTEMD_DIR" "${1:-0}" && printf '%s\n' "$u"
    done
    return 0
}
# _team_prep_is_preparing -- the TEAM-preparation state says state=preparing: the one team_prep_begin wrote for a run
# that then stopped before install_second_engines rewrote it (incomplete / status-not-written) or team_prep_finish
# removed it. It names no engine as not ready by itself, so a rollback after such a run takes the engines' own layers
# (marker, stamp, stored status) as what the update found (Codex team r6 review: an update that died in, say,
# install_jarvis is rolled back to a usable switch, as before team_prep_begin existed).
_team_prep_is_preparing() {
    local f
    f=$(_team_prep_file)
    [[ -f "$f" && ! -L "$f" ]] && [[ "$(head -n 1 -- "$f" 2>/dev/null)" == state=preparing ]]
}
# _update_rollback_reblock <accepted before the rollback> -- Codex team r5 section 5: a rollback puts back the units
# and the readiness state of the copy, which may make an engine look MORE ready than the update just found it (a
# stamp back, a marker gone, a TEAM-preparation state gone, an untagged unit back over a tagged one without stamp).
# Such an engine is blocked again (its not-ready marker, which every switch since the marker honours, and the
# TEAM-preparation state state=rollback) until the installer has checked it again. Nothing is ever unblocked here.
# Codex team r6 M-R6-1: the ready stamp the copy brought back goes too (a third layer: a tagged unit without its stamp
# is refused), and the result is CHECKED: rc 1 (and no "blocked" line) when the switch would still take one of them.
_update_rollback_reblock() {
    local before=$1 u l
    local -a again=() keep=() still=()
    _de_status_copies_note
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        grep -qxF -- "$u" <<<"$before" || again+=("$u")
    done < <(_update_accepted_units)
    (( ${#again[@]} )) || return 0
    if [[ -f "$(_team_prep_file)" && ! -L "$(_team_prep_file)" ]]; then
        while IFS= read -r l; do
            [[ "$l" =~ ^unit=([A-Za-z0-9._@-]{1,64})$ ]] && keep+=("${BASH_REMATCH[1]}")
        done < "$(_team_prep_file)"
    fi
    for u in "${again[@]}"; do
        _engine_mark_not_ready "$u" "unit=${u} state=rollback (the update rollback put back an older readiness; re-run the installer to check it again)" \
            || warn "Could not write the not-ready marker of ${u}."
    done
    _team_prep_set rollback "${keep[@]}" "${again[@]}" \
        || warn "Could not write $(_team_prep_file)."
    for u in "${again[@]}"; do
        _engine_unstamp_ready "$u" || warn "Could not remove the ready stamp of ${u}."
    done
    for u in "${again[@]}"; do
        _se_switch_accepts "$u" "$UPDATE_SYSTEMD_DIR" && still+=("$u")
    done
    if (( ${#still[@]} )); then
        err "Откат вернул прежнее состояние готовности движков ${again[*]}, но переключение режима НЕ удалось заблокировать для ${still[*]}: ни отметка неготовности ($(_engine_marker_dir)), ни состояние подготовки ($(_team_prep_file)) не записались, отметка готовности ($(_engine_ready_dir)) не удалилась. Не переключай режим (mode gpt / mode claude): исправь эти папки (root, запись) и проверь установщиком: sudo bash ${UPDATE_SCRIPT_PATH} --update. Напиши куратору."
        return 1
    fi
    warn "Откат вернул прежнее состояние готовности движков ${again[*]}: переключение режима (mode gpt / mode claude) заблокировано, пока установщик не проверит их снова (sudo bash ${UPDATE_SCRIPT_PATH} --update)."
}

# _update_unit_running <unit> -- active, or on its way (activating / reloading) = running.
_update_unit_running() {
    case "$(systemctl is-active "$1" 2>/dev/null)" in
        active|activating|reloading) return 0 ;;
        *) return 1 ;;
    esac
}

# _update_roots -- every place the installer writes for the agent (existing ones only), one per line.
_update_roots() {
    local p u
    for p in "${AGENT_HOME}/.claude" "${AGENT_HOME}/.claude-lab" "${AGENT_HOME}/.claude.json" \
            "${AGENT_HOME}/.bashrc" "${AGENT_HOME}/.profile" "$GUARD_LIB_DIR" "$CONFIG_ROOT" \
            "$AZV_STAGE_DIR" "$AZV_LICENSE_DIR" "$SUDOERS_FILE" "$APT_WRAPPER_BIN" "$VERIFY_BIN" "$OFFSITE_SETUP_BIN" \
            "${UPDATE_RICHARD_DIR}/.env" "${UPDATE_RICHARD_DIR}/DOCTOR.md" "${UPDATE_RICHARD_DIR}/launch" \
            "${UPDATE_CRONTAB_DIR}/${AGENT_USER}" "${UPDATE_SYSTEMD_DIR}/${AUDITOR_UNIT}.service.d" \
            "${UPDATE_SYSTEMD_DIR}/${AUDITOR_CLAUDE_UNIT}.service.d"; do
        [[ -e "$p" || -L "$p" ]] && printf '%s\n' "$p"
    done
    while IFS= read -r u; do
        [[ -e "${UPDATE_SYSTEMD_DIR}/${u}.service" ]] && printf '%s\n' "${UPDATE_SYSTEMD_DIR}/${u}.service"
    done < <(_update_units)
    while IFS= read -r p; do
        [[ -e "$p" || -L "$p" ]] && printf '%s\n' "$p"
    done < <(_update_ready_roots)
    for p in "${UPDATE_CRON_DIR}/${AGENT_USER}"-* "${UPDATE_SYSTEMD_DIR}/${AGENT_USER}"-*.service; do
        [[ -e "$p" ]] && printf '%s\n' "$p"
    done
    return 0
}

# _update_config <file> -- the check's settings: roots, strict files, managed dirs, installer sources.
_update_config() {
    local roots_json src=() ws="${AGENT_HOME}/.claude-lab/jarvis/.claude"
    roots_json=$(_update_roots | python3 -c 'import json,sys; print(json.dumps([l.rstrip("\n") for l in sys.stdin if l.strip()]))')
    src+=("$INSTALLER_ROOT" "$AZV_STAGE_DIR")
    [[ -n "$TEMPLATE_CLONE_DIR" && -d "$TEMPLATE_CLONE_DIR" ]] && src+=("$TEMPLATE_CLONE_DIR")
    UPD_ROOTS="$roots_json" UPD_DIR="$UPDATE_DIR" UPD_STAGE="$AZV_STAGE_DIR" UPD_AZV="$AZV_AGENT_DIR" \
    UPD_MANAGED="$(printf '%s\n' "$GUARD_LIB_DIR" "$AZV_STAGE_DIR" "$AZV_LICENSE_DIR" "${ws}/dashi-plugin-claude-code" \
        "${AGENT_HOME}/.claude-lab/coder/.claude/dashi-plugin-claude-code" "${AGENT_HOME}/.claude/plugins" \
        "${AGENT_HOME}/.claude-lab/lead/.claude/dashi-plugin-claude-code" "$(_update_ready_roots)" \
        "${AGENT_HOME}/.claude.json" "$APT_WRAPPER_BIN" "$VERIFY_BIN" "$OFFSITE_SETUP_BIN" \
        "${AGENT_HOME}/.claude-lab/shared/state/agents-reset")" \
    UPD_TAG="$INSTALL_TAG" UPD_SOURCES="$(printf '%s\n' "${src[@]}")" python3 - "$1" <<'PY'
import json, os, sys
lines = lambda k: [x for x in os.environ[k].split("\n") if x]
# One set of roots for both snapshots and the rollback: those of this run plus those recorded before.
roots_file = os.path.join(os.environ["UPD_DIR"], "roots.json")
roots = json.loads(os.environ["UPD_ROOTS"])
if os.path.exists(roots_file):
    with open(roots_file, encoding="utf-8") as fh:
        roots = sorted(set(roots) | set(json.load(fh)))
cfg = {
    "backup_dir": os.environ["UPD_DIR"],
    "roots": roots,
    # the installer's own marker blocks: <!-- BEGIN <tag>: name --> and <!-- <name>:begin -->
    "block_tags": [os.environ["UPD_TAG"], ":azv", ":agent-rules-starter", ":agent-rules-owner-work", ":red-secrets-rule"],
    "azv_stage": os.environ["UPD_STAGE"],
    "azv_agent_dir": os.environ["UPD_AZV"],
    "managed": lines("UPD_MANAGED"),
    "sources": lines("UPD_SOURCES"),
    # memory and journals of every agent, the login: never touched by an update, byte for byte
    "strict": [
        r"/\.claude-lab/[^/]+/\.claude/core/(hot|warm|archive)/",
        r"/\.claude-lab/[^/]+/\.claude/core/(MEMORY|USER|LEARNINGS|TONE_OF_VOICE)\.md$",
        r"/\.claude-lab/[^/]+/\.claude/core/[^/]+\.jsonl$",
        r"/\.claude/projects/[^/]+/memory/(?!MEMORY\.md$|index-[a-z-]+\.md$)",
        r"/\.claude/\.credentials\.json$",
    ],
}
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump(cfg, fh, ensure_ascii=False, indent=1)
with open(os.path.join(cfg["backup_dir"], "roots.json"), "w", encoding="utf-8") as fh:
    json.dump(cfg["roots"], fh, ensure_ascii=False)
PY
}

# _update_lock -- one --update or --update-rollback at a time (held until the process exits).
_update_lock() {
    install -d -m 0755 "$(dirname "$UPDATE_LAST_FILE")"
    exec {UPDATE_LOCK_FD}>"$(dirname "$UPDATE_LAST_FILE")/update.lock" \
        || die "Не удалось взять замок обновления. Напиши куратору."
    flock -n "$UPDATE_LOCK_FD" || die "Обновление или откат уже идёт. Дождись конца и запусти снова."
    azv_state_lock   # and no mode switch or activation meanwhile (M2)
    # both --update and --update-rollback start the Claude units again (was-active): never on a server switched
    # to the GPT engine (Codex r2 H-R2-4: the shared lock alone does not look at the mode)
    azv_mode_guard
}

# update_prepare -- checks this is an installed «Агент за вечер», stops the agent and copies every
# agent file into ${UPDATE_BACKUP_ROOT}/update-<ts>/ (files.tgz, manifest, the check helper).
update_prepare() {
    step U "Обновление «Агента за вечер»: копия всего перед обновлением"
    [[ -d "$AZV_AGENT_DIR" ]] \
        || die "Не найдено ${AZV_AGENT_DIR}: --update только для установленного «Агента за вечер». Новый сервер ставится с --solo."
    [[ -f "${JARVIS_ENV_DIR}/channel.env" ]] \
        || die "Не найден ${JARVIS_ENV_DIR}/channel.env: агент на этом сервере не установлен до конца. Напиши куратору."
    [[ -n "$(env_value AZV_KEY)" ]] \
        || die "Нужен твой личный ключ, тот же, что при установке: sudo NEUROOTDEL_AZV_KEY=<ключ> bash ${UPDATE_SCRIPT_PATH} --update"
    local helper="${INSTALLER_ROOT}/lib/azv-update.py" u n need
    [[ -f "$helper" ]] || die "${helper} missing -- the installer copy is incomplete. Download it again."
    _update_lock   # takes the state lock and refuses a server switched to GPT (azv_mode_guard)
    # Under the lock (M2), before anything is copied or stopped (#2068): the receipt on this server must be the
    # signed one of this installation's key, and it must already cover what the update keeps here (H5: an
    # intensive profile with Coder/Auditor needs TEAM). No receipt yet (r29): the activation of this run brings
    # one and is checked against the same need. Whether a receipt is there is decided by AZV_LICENSE_CHECK AFTER
    # it finished an interrupted licence write (H-R2-5): a receipt that recovery brings back must cover the need.
    # A receipt of the format before key.sha256 passes without the key binding: the activation of this run binds it.
    need=$(azv_requested_need)
    AZV_LICENSE_CHECK "$need" --missing-ok --legacy-ok \
        || die "Квитанция тарифа на сервере не покрывает ${need} (Coder/Auditor остаются после обновления), изменена или чужая: обновление не начинал, ничего не менял."
    # No questions: everything is kept from this server (owner, bot, names, models, stage).
    export NEUROOTDEL_NONINTERACTIVE=1
    install -d -m 0700 "$UPDATE_BACKUP_ROOT"
    UPDATE_DIR=$(mktemp -d "${UPDATE_BACKUP_ROOT}/update-$(date +%Y%m%d-%H%M%S)-XXXX") \
        || die "Не удалось создать копию в ${UPDATE_BACKUP_ROOT}. Ничего не менял."
    chmod 0700 "$UPDATE_DIR"
    install -m 0600 "$helper" "${UPDATE_DIR}/azv-update.py"
    # Agent stopped: nothing writes its memory while it is copied and checked; enable_services starts it.
    : > "${UPDATE_DIR}/was-active"
    while IFS= read -r u; do
        if _update_unit_running "$u"; then
            printf '%s\n' "$u" >> "${UPDATE_DIR}/was-active"
            systemctl stop "$u" 2>/dev/null || { _update_start_units; die "Не удалось остановить ${u}, обновление не начинал."; }
        fi
    done < <(_update_units)
    _update_config "${UPDATE_DIR}/config.json"
    n=$(_update_roots | tr '\n' '\0' | xargs -0 python3 "${UPDATE_DIR}/azv-update.py" manifest \
        "${UPDATE_DIR}/manifest-before.json" "${UPDATE_DIR}/files.list") \
        || die "Не удалось составить список файлов агента. Ничего не менял, агент: sudo systemctl start ${JARVIS_UNIT}"
    # Any tar complaint, or a copy that differs from the manifest (two passes) = no update.
    # Hard links stored as plain files: a rollback never ties a path to another file's inode.
    if ! tar --null --no-recursion --hard-dereference -T "${UPDATE_DIR}/files.list" -czf "${UPDATE_DIR}/files.tgz" \
            --numeric-owner 2>"${UPDATE_DIR}/tar.err" \
        || ! python3 "${UPDATE_DIR}/azv-update.py" verify "${UPDATE_DIR}/manifest-before.json" \
            "${UPDATE_DIR}/files.tgz" >>"${UPDATE_DIR}/tar.err" 2>&1; then
        _update_start_units
        die "Копия не записалась (${UPDATE_DIR}/tar.err). Ничего не менял, агент запущен как был. Запусти обновление ещё раз."
    fi
    chmod 0600 "${UPDATE_DIR}"/*
    install -d -m 0755 "$(dirname "$UPDATE_LAST_FILE")"
    printf '%s\n' "$UPDATE_DIR" > "$UPDATE_LAST_FILE"
    ok "Копия: ${n} файлов агента в ${UPDATE_DIR}"
}

# _update_start_units [dir] -- starts again every unit that ran before the update (was-active).
_update_start_units() {
    local dir="${1:-$UPDATE_DIR}" u
    [[ -n "$dir" && -f "${dir}/was-active" ]] || return 0
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        _update_unit_running "$u" || systemctl start "$u" 2>/dev/null \
            || warn "Не стартовал ${u}: journalctl -u ${u}"
    done < "${dir}/was-active"
}

# update_check -- what the update changed, while the agent is still stopped (nothing else writes):
# changes.json + manifest-after.json for the rollback, report.txt, UPDATE_CHECK_LINE for update_finish.
UPDATE_CHECK_LINE=""
update_check() {
    local u
    # Anything an install step started (a unit, cron) is stopped again: the after snapshot is taken
    # with nothing else writing, or not at all (update_finish then reports the check as failed).
    UPDATE_CHECK_LINE=""
    while IFS= read -r u; do
        if _update_unit_running "$u" && ! systemctl stop "$u" 2>/dev/null; then
            warn "Не удалось остановить ${u} перед проверкой."
            return 0
        fi
    done < <(_update_units)
    _update_config "${UPDATE_DIR}/config.json"
    UPDATE_CHECK_LINE=$(python3 "${UPDATE_DIR}/azv-update.py" check "${UPDATE_DIR}/config.json") || UPDATE_CHECK_LINE=""
    chmod 0600 "${UPDATE_DIR}"/*
}

# _update_refresh_after <file>... -- Codex team r7 H-R7-1: team_prep_finish runs after update_check (the services must
# be on first), so the TEAM-preparation state it removes or rewrites is recorded again as the update left it; without
# that the rollback would find it "changed since" and not put back the state from before the update.
_update_refresh_after() {
    [[ -n "$UPDATE_DIR" && -f "${UPDATE_DIR}/azv-update.py" ]] || return 0
    python3 "${UPDATE_DIR}/azv-update.py" refresh "$UPDATE_DIR" "$@" >/dev/null \
        || warn "Не удалось записать в ${UPDATE_DIR} итоговое состояние $*: откат этого обновления может не вернуть его прежнее состояние (после отката проверь: sudo bash ${UPDATE_SCRIPT_PATH} --update)."
}

# update_finish -- after enable_services: what ran before runs again, one result line + the rollback.
update_finish() {
    local line="$UPDATE_CHECK_LINE" problems soul
    _update_start_units
    UPDATE_DONE=1
    if [[ -z "$line" ]]; then
        warn "Проверка после обновления не прошла. Откат: sudo bash ${UPDATE_SCRIPT_PATH} --update-rollback ${UPDATE_DIR}"
        return 1
    fi
    problems=$(sed -n 's/.* problems=\([0-9]*\).*/\1/p' <<<"$line")
    soul=$(sed -n 's/.* soul_edits=\([0-9]*\).*/\1/p' <<<"$line")
    log "Проверка: ${line} (подробно: ${UPDATE_DIR}/report.txt)"
    if [[ "${soul:-0}" != "0" ]]; then
        warn "Файлы души, которые правили руками, заменены новыми (${soul}); прежние лежат в копии, список в report.txt."
    fi
    if [[ "${problems:-1}" == "0" ]]; then
        ok "Обновление готово: правила, хуки и душа новые, память и настройки владельца на месте. Откат: sudo bash ${UPDATE_SCRIPT_PATH} --update-rollback ${UPDATE_DIR}"
    else
        warn "Обновление прошло, но задело файлы владельца (${problems}, список в ${UPDATE_DIR}/report.txt). Откат: sudo bash ${UPDATE_SCRIPT_PATH} --update-rollback ${UPDATE_DIR}"
        return 1
    fi
}

# _update_abort -- EXIT trap part: an update that stopped half way says how to roll back and
# starts the agent again, so the owner is not left without it.
_update_abort() {
    [[ "$UPDATE_MODE" == "1" && -n "$UPDATE_DIR" && "$UPDATE_DONE" != "1" ]] || return 0
    err "Обновление не закончилось. Откат: sudo bash ${UPDATE_SCRIPT_PATH} --update-rollback ${UPDATE_DIR}"
    # Recorded before anything starts: the rollback then knows exactly what the half update left.
    if [[ -f "${UPDATE_DIR}/files.tgz" && ! -f "${UPDATE_DIR}/changes.json" ]]; then
        _update_config "${UPDATE_DIR}/config.json" 2>/dev/null || true
        python3 "${UPDATE_DIR}/azv-update.py" check "${UPDATE_DIR}/config.json" >/dev/null 2>&1 || true
    fi
    _update_start_units
}

# update_rollback [dir] -- back to the copy (default: the last update). Only what the update changed
# is put back and only what it added and nobody touched since is removed; the rest stays as it is now.
update_rollback() {
    local dir="${1:-}" u line base f accepted reblocked skip_prep
    [[ "$UPDATE_REQUIRE_ROOT" != "1" || $EUID -eq 0 ]] || die "Run as root: sudo bash ${UPDATE_SCRIPT_PATH} --update-rollback"
    [[ -n "$dir" ]] || dir=$(cat "$UPDATE_LAST_FILE" 2>/dev/null) || true
    [[ -n "$dir" && -f "${dir}/files.tgz" && -f "${dir}/azv-update.py" ]] \
        || die "Копия обновления не найдена (${dir:-нет записи в ${UPDATE_LAST_FILE}}). Напиши куратору."
    # The helper runs as root: only a copy this installer made (inside the backup root, no symlink
    # on the way, root's own and closed to others) is trusted.
    dir=$(readlink -f -- "$dir"); base=$(readlink -f -- "$UPDATE_BACKUP_ROOT")
    [[ "$dir" == "${base}/update-"* && "$(dirname "$dir")" == "$base" ]] \
        || die "Откат берётся только из копии в ${UPDATE_BACKUP_ROOT}/update-*. Напиши куратору."
    if [[ "$UPDATE_REQUIRE_ROOT" == "1" ]]; then
        for f in "$base" "$dir" "${dir}/azv-update.py" "${dir}/files.tgz"; do
            [[ ! -L "$f" && "$(stat -c %u -- "$f")" == 0 && $(( 0$(stat -c %a -- "$f") & 022 )) -eq 0 ]] \
                || die "Копия ${dir} не закрыта от других (${f}), откат не запускаю. Напиши куратору."
        done
    fi
    _update_lock
    # Nothing is touched while an agent could still write: a unit that does not stop = no rollback.
    while IFS= read -r u; do
        if _update_unit_running "$u" && ! systemctl stop "$u" 2>/dev/null; then
            _update_start_units "$dir"
            die "Не удалось остановить ${u}, откат не начинал. Напиши куратору."
        fi
    done < <(_update_units)
    # the baseline: what the switch would take now; a TEAM-preparation state of an update that stopped before it
    # checked any engine (state=preparing) is no finding about one engine, so it is left out of the baseline (the
    # re-block check after the rollback still counts it)
    skip_prep=0
    _team_prep_is_preparing && skip_prep=1
    accepted=$(_update_accepted_units "$skip_prep")
    if ! line=$(python3 "${dir}/azv-update.py" rollback "$dir"); then
        reblocked=1
        _update_rollback_reblock "$accepted" || reblocked=0
        _update_start_units "$dir"
        (( reblocked )) || die "Откат не прошёл (что менялось, не записано или ошибка выше), копия цела: ${dir}. Переключение режима НЕ заблокировано (см. выше): не переключай режим. Агент запущен как был. Напиши куратору."
        die "Откат не прошёл (что менялось, не записано или ошибка выше), копия цела: ${dir}. Агент запущен как был. Напиши куратору."
    fi
    # Codex team r6 M-R6-1: no "done" when an engine the rollback made more ready could not be blocked again
    reblocked=1
    _update_rollback_reblock "$accepted" || reblocked=0
    systemctl daemon-reload 2>/dev/null || true
    _update_start_units "$dir"
    (( reblocked )) || die "Файлы откачены (${line}), но переключение режима НЕ заблокировано (см. выше): не переключай режим, сначала sudo bash ${UPDATE_SCRIPT_PATH} --update. Агент работает как до обновления."
    ok "Откат готов (${line}). Агент работает как до обновления."
}

# run_stage_verify -- the end-of-stage check (verify-stage.sh): what was taught and installed, ✅/❌.
# A ❌ right after install is normal before the logins (services start after them): the final notes
# say to run `sudo neurootdel-verify` again once they are done. Never fails the install itself.
run_stage_verify() {
    step 14 "End-of-stage check (${STAGE}): what is installed and working"
    local v="${GUARD_LIB_DIR}/verify-stage.sh"
    if [[ ! -f "$v" ]]; then
        warn "${v} missing -- the end-of-stage check did not run."
        return 0
    fi
    if bash "$v" --stage "$STAGE"; then
        ok "End-of-stage check: everything passed."
    else
        warn "End-of-stage check has ❌ above. Fix them (hint under each), then run again: sudo neurootdel-verify"
    fi
}

# solo_gpt_guard <args...> -- the SOLO GPT artifact is the gpt-only profile and nothing else: it refuses the default
# profile, every flag of the team/agency stack, and any environment variable that would switch such a part on or point
# the installer at another template tree. Runs before anything else; a normal build (SOLO_GPT_BUILD=0) skips it.
solo_gpt_guard() {
    local a v
    [[ "$SOLO_GPT_BUILD" == 1 ]] || return 0
    while (($#)); do
        a=$1
        case "$a" in
            --profile)      shift; v=${1:-}; [[ "$v" == gpt-only ]] || die "SOLO GPT build: only --profile gpt-only exists here (got '${v}')." ;;
            --profile=*)    [[ "${a#--profile=}" == gpt-only ]] || die "SOLO GPT build: only --profile gpt-only exists here (got '${a#--profile=}')." ;;
            --uninstall)    ;;
            *) die "SOLO GPT build: '${a}' is not available (this artifact installs the SOLO gpt-only agent only)." ;;
        esac
        shift
    done
    while IFS= read -r v; do
        v=${v%%=*}
        case "$v" in
            NEUROOTDEL_TEMPLATES_DIR|NEUROOTDEL_INSTALLER_ROOT|EDGELAB_TEMPLATES_DIR|EDGELAB_INSTALLER_ROOT|\
            NEUROOTDEL_INSTALL_REF|NEUROOTDEL_PLUGIN_COMMIT|NEUROOTDEL_STAGE|NEUROOTDEL_SUPERVISOR_TG_ID|NEUROOTDEL_AZV_*|\
            NEUROOTDEL_CODER_*|NEUROOTDEL_GROUP_WATCH_*|NEUROOTDEL_COMMAND_TRUSTED_IDS|NEUROOTDEL_TEAM*|NEUROOTDEL_AGENCY*|\
            EDGELAB_STAGE|EDGELAB_SUPERVISOR_TG_ID|EDGELAB_AZV_*|EDGELAB_CODER_*|EDGELAB_GROUP_WATCH_*|EDGELAB_TEAM*|EDGELAB_AGENCY*)
                die "SOLO GPT build: the environment variable ${v} would enable parts outside the SOLO tier; unset it." ;;
        esac
    done < <(compgen -e)
}

# solo_gpt_license -- SOLO GPT artifact only: the purchase check (hook point SOLO_LICENSE_CHECK in lib/solo-gpt-license.sh;
# the real check is server-side and replaces that file). Not asked for --uninstall.
solo_gpt_license() {
    [[ "$SOLO_GPT_BUILD" == 1 && "$GPT_UNINSTALL" != 1 ]] || return 0
    [[ -f "${INSTALLER_ROOT}/lib/solo-gpt-license.sh" ]] || die "SOLO GPT build: lib/solo-gpt-license.sh is missing."
    # shellcheck disable=SC1091
    source "${INSTALLER_ROOT}/lib/solo-gpt-license.sh"
    SOLO_LICENSE_CHECK || die "SOLO GPT build: the licence check did not pass; nothing was installed."
}

main() {
    solo_gpt_guard "$@"
    if [[ "$SOLO_GPT_BUILD" == 1 ]]; then set -- --profile gpt-only "$@"; fi
    if [[ "${1:-}" == "--rollback" ]]; then
        rollback_to_gateway
        return 0
    fi
    if [[ "${1:-}" == "--update-rollback" ]]; then
        update_rollback "${2:-}"
        return 0
    fi
    parse_args "$@"
    profile_guard
    if [[ "$PROFILE" == gpt-only ]]; then
        # before the first change of any kind (preflight installs git and clones): the Python of the ownership module
        local need_py=1 mk0
        if [[ "$GPT_UNINSTALL" == 1 ]]; then
            mk0=$(_marker_kind "${GUARD_LIB_DIR}/profile") || die "${GUARD_LIB_DIR}/profile cannot be checked: nothing was changed."
            # an interrupted uninstall leaves its plan journal next to the lib dir (lib/gpt-only-profile.sh, _gpt_journal): Python is needed
            [[ "$mk0" == file || -e "$(dirname -- "$GUARD_LIB_DIR")/.$(basename -- "$GUARD_LIB_DIR").gpt-uninstall-plan" ]] || need_py=0
        fi
        if [[ "$need_py" == 1 ]]; then _gpt_python_ok || die "$(_gpt_python_msg)"; fi
        preflight
        solo_gpt_license
        # shellcheck disable=SC1091
        source "${INSTALLER_ROOT}/lib/gpt-only-profile.sh"
        gpt_only_main
        return 0
    fi
    if [[ "$AZV_OWNER_RULES_ONLY" == "1" ]]; then
        preflight
        azv_owner_rules_only
        return 0
    fi

    # #2068 decision 2: the chosen roles, checked before anything is installed or changed
    resolve_team_roles
    solo_doctor_guard
    team_mem_preflight
    azv_engine_guard
    banner
    preflight
    if [[ "$UPDATE_MODE" == "1" ]]; then
        update_prepare
    fi
    if [[ "$SOLO" == "1" ]]; then
        azv_activate
    fi
    install_apt_deps
    require_step_packages
    install_node
    ensure_agent_user
    check_node_for_agent
    install_claude_cli
    install_bun
    collect_inputs
    resolve_role_settings
    azv_tariff_gate
    # Codex team r6 H-R6-1: the switch is blocked from before the first engine change of the team until
    # team_prep_finish below (an interrupted run, a failed lead engine or failed hooks leave it blocked)
    team_prep_begin
    install_jarvis
    install_coder
    install_richard
    setup_global_claude
    install_skills
    if [[ "$SOLO" == "1" ]]; then
        azv_install_payload
        install_skills_index
    fi
    if [[ "$SOLO" == "1" ]]; then
        disable_superpowers || warn "Superpowers is not switched off everywhere -- see the warnings above."
    else
        install_superpowers
    fi
    install_sudoers
    install_memory_cron
    install_guard
    install_group_watch
    install_auditor
    install_lead
    install_second_engines
    setup_agent_hooks || die "Hooks are not all on; fix the warnings above and re-run the installer.$(team_prep_note)"
    install_team_refs || die "Team references are not all in place; fix the warnings above and re-run the installer.$(team_prep_note)"
    if [[ "$UPDATE_MODE" == "1" ]]; then
        update_check
    fi
    enable_services
    # Codex team r7 H-R7-1: the switch opens only after the services of every role are enabled (checked in systemd)
    team_prep_finish
    if [[ "$UPDATE_MODE" == "1" ]]; then
        _update_refresh_after "$(_team_prep_file)"
    fi
    if [[ "$UPDATE_MODE" == "1" ]]; then
        run_stage_verify
        update_finish
        return
    fi
    report_claude_plan
    final_instructions
    run_stage_verify
}

# Tests source this file with INSTALL_SH_SOURCED_FOR_TESTING=1 to reach helpers.
if [[ "${INSTALL_SH_SOURCED_FOR_TESTING:-0}" != "1" ]]; then
    main "$@"
fi
