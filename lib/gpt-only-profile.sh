#!/usr/bin/env bash
# gpt-only-profile.sh -- the gpt-only profile of install.sh (sudo bash install.sh --profile gpt-only).
# Sourced by install.sh only for that profile; the default profile never loads this file.
#
# What it installs: the agent, Hermes (pinned engine) on the owner's ChatGPT login (provider openai-codex), its
# Telegram bot, the role SOUL.md, the onboarding skill (meta/onboarding + brief bank), the plugins factcheck + secretguard,
# the nightly memory save (Hermes memory tools
# of the Auditor, hermes-memory-flush.py via hermes-auditor-reset.sh --nightly-flush), the systemd unit hermes-gpt;
# and the server doctor (Richard) on the same engine, mandatory: the layout of his GPT engine in a TEAM install (Hermes
# home ~/.hermes-richard = role_hermes_home richard, unit hermes-richard), his own Telegram bot and ChatGPT login, the
# doctor role (templates/gpt-only-DOCTOR.md), the same plugins.
# What it never installs: the Claude CLI, Node, Bun, the Telegram channel plugin, the Claude Richard (claude-richard),
# Coder, Jarvis units,
# the Claude hooks / settings.json, the guard and reset scripts that watch Claude sessions, the root request carrier.
# No Claude fallback: there is no Anthropic credential anywhere in this profile and the installer refuses a
# non-GPT model. The components without a GPT path are listed in docs/gpt-only-profile.md (blockers).
#
# Run order: gpt_only_main = preflight, apt, user, gpt_only_apply, gpt_only_enable_services, final notes.
# Uninstall: sudo bash install.sh --profile gpt-only --uninstall (gpt_only_uninstall).
# Ownership (what is ours, what may be deleted) lives in lib/gpt_ownership.py; this file only orchestrates it.
# Paths of the system dirs are variables so the test can point them at a temp dir.

GPT_UNIT="hermes-gpt"
GPT_SYSTEMD_DIR="${GPT_SYSTEMD_DIR:-/etc/systemd/system}"
GPT_CRON_DIR="${GPT_CRON_DIR:-/etc/cron.d}"
# lib files of the profile: <repo path>:<installed name>:<mode>
GPT_LIB_FILES=(
    "lib/hermes-memory-flush.py:hermes-memory-flush.py:0644"
    "lib/hermes-session-reset.py:hermes-session-reset.py:0644"
    "lib/hermes-auditor-reset.sh:hermes-auditor-reset.sh:0755"
    "lib/gpt-only/guard_conf.py:guard_conf.py:0644"
)
GPT_PLUGINS=(factcheck secretguard)
# the server doctor: unit and Hermes home of Richard's GPT engine as a TEAM install names them (RICHARD_GPT_UNIT, role_hermes_home)
GPT_DOCTOR_UNIT="$RICHARD_GPT_UNIT"
GPT_DOCTOR_REL=".${RICHARD_GPT_UNIT}"
GPT_DOCTOR_BOT_TOKEN=""

gpt_only_hermes_home() { printf '%s/.hermes' "$AGENT_HOME"; }
gpt_only_doctor_home() { role_hermes_home richard; }
gpt_only_state_dir()   { printf '%s/.claude-lab/shared/state/hermes-auditor-reset' "$AGENT_HOME"; }

# _gpt_lock -- ONE lock over a whole install / repeat / uninstall run (file in /run, or GPT_LOCK_FILE). A second run
# refuses at once and changes nothing. Held until this process ends; taking it twice is a no-op.
GPT_LOCK_FILE="${GPT_LOCK_FILE:-/run/neurootdel-gpt-only.lock}"
GPT_LOCK_HELD=0
_gpt_lock() {
    [[ "$GPT_LOCK_HELD" == 1 ]] && return 0
    command -v flock >/dev/null 2>&1 || die "flock is missing (util-linux): cannot guard against two runs at once."
    [[ ! -L "$GPT_LOCK_FILE" ]] || die "The lock file ${GPT_LOCK_FILE} is a symlink: refusing to follow it, nothing was changed."
    exec {GPT_LOCK_FD}>>"$GPT_LOCK_FILE" || die "Could not open the lock file ${GPT_LOCK_FILE}."
    flock -n "$GPT_LOCK_FD" || die "Another gpt-only install or uninstall is running (lock ${GPT_LOCK_FILE}): nothing was changed. Wait for it and run again."
    GPT_LOCK_HELD=1
}

# _gpt_stat <path> / _gpt_astat <path> -- what is there: prints the file type; rc 0 exists, 1 absent (and only then),
# 2 the check itself failed. A failed check is never "absent". (As root: paths of the agent are looked at by the module.)
_gpt_stat_run() {
    local out rc=0
    out=$(LC_ALL=C "$@" 2>&1) || rc=$?
    if [[ "$rc" == 0 ]]; then printf '%s' "$out"; return 0; fi
    [[ "$out" == *"No such file or directory"* ]] && return 1
    warn "Cannot check ${!#}: ${out}"
    return 2
}
_gpt_stat()  { _gpt_stat_run stat -c %F -- "$1"; }
# _gpt_journal -- the plan journal of an uninstall: next to the lib dir, in its parent (lib/gpt_ownership.py, class Journal).
# It outlives the marker and the lib dir, so an interrupted uninstall is found and finished without them.
_gpt_journal() { printf '%s/.%s.gpt-uninstall-plan' "$(dirname -- "$GUARD_LIB_DIR")" "$(basename -- "$GUARD_LIB_DIR")"; }
# _gpt_unit_state [unit] -- who owns the loaded unit of our name (systemctl show, not just a file under /etc); the unit is
# hermes-gpt unless another is named (the doctor's hermes-richard):
# rc 0 not loaded at all, or loaded from our own file; 1 loaded from somewhere else (not ours); 2 systemd cannot say.
_gpt_unit_state() {
    local out frag load u=${1:-$GPT_UNIT}
    out=$(LC_ALL=C systemctl show -p FragmentPath -p LoadState "${u}.service" 2>&1) || { warn "systemctl show ${u} failed: ${out}"; return 2; }
    frag=$(sed -n 's/^FragmentPath=//p' <<<"$out" | head -n 1)
    load=$(sed -n 's/^LoadState=//p' <<<"$out" | head -n 1)
    [[ -n "$load" ]] || { warn "systemctl show ${u}: no LoadState in the answer."; return 2; }
    [[ "$load" == not-found ]] && return 0
    [[ "$frag" == "${GPT_SYSTEMD_DIR}/${u}.service" ]] && return 0
    warn "A unit named ${u} is loaded (${load}) from '${frag:-nowhere}', not from ${GPT_SYSTEMD_DIR}/${u}.service: it is not this profile's, it is left alone."
    return 1
}

# --- Python 3 ownership module (the interpreter check, _gpt_py / _gpt_python_ok / _gpt_python_msg, is in install.sh: it runs before preflight) ------------------------------------------------------------------------------------
# The accounting (marker, manifest, sha256, claims, deletion) is lib/gpt_ownership.py: it is the only code that writes
# or deletes what this profile owns. GPT_PYTHON picks the interpreter (tests point it elsewhere).
GPT_UID=""; GPT_GID=""
_gpt_ids() {   # the agent's numeric ids, for the files the module makes in its home
    GPT_UID="${GPT_AGENT_UID:-$(id -u "$AGENT_USER" 2>/dev/null)}"; GPT_GID="${GPT_AGENT_GID:-$(id -g "$AGENT_USER" 2>/dev/null)}"
    [[ "$GPT_UID" =~ ^[0-9]+$ && "$GPT_GID" =~ ^[0-9]+$ ]] || die "Cannot read the numeric ids of ${AGENT_USER}: nothing was written."
}
_gpt_own() {
    local a=(--marker "${GUARD_LIB_DIR}/profile" --home "$AGENT_HOME" --lib "$GUARD_LIB_DIR" --systemd "$GPT_SYSTEMD_DIR" --cron "$GPT_CRON_DIR")
    [[ -z "$GPT_UID" ]] || a+=(--uid "$GPT_UID" --gid "$GPT_GID")
    "$(_gpt_py)" "${INSTALLER_ROOT}/lib/gpt_ownership.py" "${a[@]}" "$@"
}
# _gpt_check <root> <rel> -- absent | ours | edited | foreign | dir-ours | dir-foreign | symlink | other; an error dies
_gpt_check() {
    local out
    out=$(_gpt_own check --root "$1" --rel "$2") || die "Could not check ${1}:${2}: nothing was changed."
    printf '%s' "$out"
}
# _gpt_w <root> <rel> <src> <mode> [extra args] -- the module's atomic write; "kept as the owner edited it" is not an error
_gpt_w() {
    local rc=0 root=$1 rel=$2 src=$3 mode=$4; shift 4
    _gpt_own write --root "$root" --rel "$rel" --src "$src" --mode "$mode" "$@" >/dev/null || rc=$?
    case "$rc" in
        0) return 0 ;;
        3) warn "Kept ${rel} as you edited it; the installer's version was not written."; return 0 ;;
        *) return "$rc" ;;
    esac
}
# _gpt_state_leftover -- rc 0 when ~/.claude-lab is only the state dir chain an uninstall of this profile leaves (the cron's run.lock
# and reset.log, the owner's STOP; lib/gpt_ownership.py leftover): those files are not the installer's to remove, and a new install
# reuses that dir without claiming it. rc 1 for anything else; a failed check dies.
_gpt_state_leftover() {
    local out
    out=$(_gpt_own leftover) || die "Could not check ${AGENT_HOME}/.claude-lab: nothing was changed."
    [[ "$out" == leftover ]]
}
# _gpt_home_kept <home rel> -- rc 0 when that Hermes home is the one an uninstall of this profile kept (its mark names this very
# directory: lib/gpt_ownership.py kept-check); rc 1 for anything else; a failed check dies.
_gpt_home_kept() {
    local out
    out=$(_gpt_own kept-check --root home --rel "$1") || die "Could not check ${AGENT_HOME}/${1}: nothing was changed."
    [[ "$out" == kept ]]
}
# _gpt_dir <home rel> <mode> <kept home rel> -- a dir of the profile: made and recorded when absent, ours as it is; a dir an uninstall
# of this profile kept (inside the marked home <kept home rel>) is used as it is, never claimed. Anything else: rc 1.
_gpt_dir() {
    case "$(_gpt_check home "$1")" in
        absent|dir-ours) _gpt_own mkdir --root home --rel "$1" --mode "$2" >/dev/null ;;
        dir-foreign) _gpt_home_kept "$3" ;;
        *) return 1 ;;
    esac
}
# _gpt_env_token [home rel] -- TELEGRAM_BOT_TOKEN kept in ~/.hermes/.env (or in <home rel>/.env: the doctor's);
# rc 2 when the file cannot be read (absent is just empty)
_gpt_env_token() {
    local txt rc=0
    txt=$(_gpt_own cat --root home --rel "${1:-.hermes}/.env") || rc=$?
    [[ "$rc" == 1 ]] && return 0
    [[ "$rc" == 0 ]] || return 2
    sed -n 's/^[[:space:]]*TELEGRAM_BOT_TOKEN=//p' <<<"$txt" | tail -n 1 | tr -d '"'"'"'[:space:]'
}

# gpt_only_model_ok <model> -- the GPT family only: gpt-<digit>..., letters, digits, dot, dash.
gpt_only_model_ok() {
    [[ "${1:-}" =~ ^gpt-[0-9][A-Za-z0-9._-]{0,48}$ ]]
}

# gpt_only_precheck -- every refusal that needs no write, run BEFORE the first system change (packages, user, files):
# Python is there, the model is in the GPT family, the paths are plain, the server does not run the Claude stack, and on a
# first install none of the profile's own targets exists already (this install must own everything it later removes).
# It runs before the agent user exists: the agent's paths are looked at by the module as root, never through sudo -u.
gpt_only_precheck() {
    local p model rc s
    _gpt_python_ok || die "$(_gpt_python_msg)"
    model="$(env_value GPT_MODEL)"
    [[ -n "$model" ]] || model="$GPT_MODEL_DEFAULT"
    gpt_only_model_ok "$model" \
        || die "Model '${model}' is not in the GPT family (gpt-*): the gpt-only profile has no other engine."
    [[ "$AGENT_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Bad agent user name: ${AGENT_USER}."
    for p in "$AGENT_HOME" "$GUARD_LIB_DIR"; do
        [[ "$p" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "Path with unsupported characters: ${p}."
    done
    for p in "$AGENT_HOME" "$GUARD_LIB_DIR" "$GPT_SYSTEMD_DIR" "$GPT_CRON_DIR"; do
        [[ "$(readlink -m -- "$p")" == "$p" ]] \
            || die "The configured path ${p} contains a symlink or a '..': give the real path. Nothing was changed."
    done
    for p in "${GPT_SYSTEMD_DIR}/channel-jarvis.service" "${GPT_SYSTEMD_DIR}/channel-coder.service" \
             "${GPT_SYSTEMD_DIR}/claude-richard.service" "${GPT_SYSTEMD_DIR}/claude-gateway.service" \
             "${JARVIS_ENV_DIR}" "${AGENT_HOME}/.claude" "${AGENT_HOME}/.local/bin/claude"; do
        _gpt_stat "$p" >/dev/null && rc=0 || rc=$?
        [[ "$rc" != 2 ]] || die "Could not check ${p}: nothing was changed."
        if [[ "$rc" == 0 ]]; then
            die "This server already has the Claude stack (${p}). The gpt-only profile is for a clean server: it has no Claude at all."
        fi
    done
    gpt_only_inputs_present
    _gpt_creds_check
    _gpt_stat "${GUARD_LIB_DIR}/profile" >/dev/null && rc=0 || rc=$?
    [[ "$rc" != 2 ]] || die "Could not check ${GUARD_LIB_DIR}/profile: nothing was changed."
    if [[ "$rc" == 0 ]]; then
        [[ -f "${GUARD_LIB_DIR}/profile" && ! -L "${GUARD_LIB_DIR}/profile" ]] \
            || die "${GUARD_LIB_DIR}/profile is not a gpt-only marker: refusing to touch this server."
        s=$(head -n 1 "${GUARD_LIB_DIR}/profile") || die "Could not read ${GUARD_LIB_DIR}/profile: nothing was changed."
        [[ "$s" == gpt-only ]] || die "${GUARD_LIB_DIR}/profile is not a gpt-only marker: refusing to touch this server."
        _gpt_paths_check
    else
        s=$(_gpt_check home .claude-lab)
        [[ "$s" == absent ]] || _gpt_state_leftover \
            || die "${AGENT_HOME}/.claude-lab exists and was not made by this profile: the gpt-only profile needs a clean server."
    fi
    for p in "$GPT_UNIT" "$GPT_DOCTOR_UNIT"; do
        rc=0; _gpt_unit_state "$p" || rc=$?
        [[ "$rc" != 2 ]] || die "systemd cannot say what ${p} is: nothing was changed."
        [[ "$rc" == 0 ]] || die "A unit named ${p} that is not this profile's is already loaded: nothing was changed."
    done
    # every target is free, or recorded by THIS install as ours (the state dir: or the leftover of an earlier uninstall, reused as is)
    for p in "home:.hermes" "home:${GPT_DOCTOR_REL}" "home:.claude-lab/shared/state/hermes-auditor-reset"; do
        s=$(_gpt_check "${p%%:*}" "${p#*:}")
        [[ "$s" == absent || "$s" == dir-ours ]] && continue
        [[ "$s" == dir-foreign && "$p" != *hermes-auditor-reset ]] && _gpt_home_kept "${p#*:}" && continue
        [[ "$s" == dir-foreign && "$p" == *hermes-auditor-reset ]] && _gpt_state_leftover && continue
        die "${AGENT_HOME}/${p#*:} exists and was not made by this profile (or an earlier run of it was cut short before it could be proven): the gpt-only profile needs a clean server (it removes only what it made). If it is empty and yours, remove it and run again."
    done
    for p in "sysd:${GPT_UNIT}.service" "sysd:${GPT_DOCTOR_UNIT}.service" "cron:${AGENT_USER}-gpt-memory" "lib:guard.conf" "lib:guard_conf.py" \
             "lib:hermes-memory-flush.py" "lib:hermes-session-reset.py" "lib:hermes-auditor-reset.sh"; do
        s=$(_gpt_check "${p%%:*}" "${p#*:}")
        [[ "$s" == absent || "$s" == ours || "$s" == published || "$s" == edited ]] \
            || die "${p#*:} (${p%%:*}) exists and was not made by this profile: the gpt-only profile needs a clean server (it removes only what it made)."
    done
}

# _gpt_creds_check -- the agent has ONE engine: the Hermes credential pool may hold only openai-codex and the .env no
# key of another provider (Anthropic/Claude, Gemini, OpenRouter, ... any *_API_KEY / *_OAUTH_TOKEN except OpenAI's).
# A file that cannot be read or parsed stops the install as well: "unknown" is not "clean". The files are read by the
# module as root (the agent user may not exist yet). Both Hermes homes of the profile: the agent's and the doctor's.
_gpt_creds_check() {
    _gpt_creds_check_home .hermes
    _gpt_creds_check_home "$GPT_DOCTOR_REL"
}
# _gpt_creds_check_home <home rel> -- the check above for one Hermes home (~/<home rel>)
_gpt_creds_check_home() {
    local f txt rc foreign lines rel=$1
    f="${AGENT_HOME}/${rel}/auth.json"
    rc=0; txt=$(_gpt_own cat --root home --rel "${rel}/auth.json") || rc=$?
    case "$rc" in
        0)
            jq -e . <<<"$txt" >/dev/null 2>&1 || die "${f} cannot be read as JSON: the credentials cannot be checked, install stopped."
            foreign=$(jq -r '((.credential_pool // {}) | keys | map(select(. != "openai-codex")) | length) > 0' <<<"$txt" 2>/dev/null) \
                || die "${f} has an unexpected shape: the credentials cannot be checked, install stopped."
            [[ "$foreign" == false ]] || die "${f} holds credentials of another provider: remove them, this profile has one engine (openai-codex)." ;;
        1) ;;
        *) die "${f} cannot be read: the credentials cannot be checked, install stopped." ;;
    esac
    f="${AGENT_HOME}/${rel}/.env"
    rc=0; txt=$(_gpt_own cat --root home --rel "${rel}/.env") || rc=$?
    case "$rc" in
        0)
            # any secret-shaped variable other than the ones this profile writes (bot token, local api key) and OpenAI's
            rc=0
            lines=$(grep -iE '^[[:space:]]*(export[[:space:]]+)?[A-Za-z0-9_]*(KEY|TOKEN|SECRET|PASSWORD|CREDENTIAL)[A-Za-z0-9_]*[[:space:]]*=' <<<"$txt") || rc=$?
            case "$rc" in
                0)
                    rc=0
                    grep -viE '^[[:space:]]*(export[[:space:]]+)?(TELEGRAM_BOT_TOKEN|API_SERVER_KEY|OPENAI_[A-Za-z0-9_]*)[[:space:]]*=' <<<"$lines" >/dev/null || rc=$?
                    case "$rc" in
                        0) die "${f} holds a key or token this profile did not write (another provider?): remove it, this profile has one engine (openai-codex)." ;;
                        1) ;;
                        *) die "${f} cannot be read: the credentials cannot be checked, install stopped." ;;
                    esac ;;
                1) ;;
                *) die "${f} cannot be read: the credentials cannot be checked, install stopped." ;;
            esac ;;
        1) ;;
        *) die "${f} cannot be read: the credentials cannot be checked, install stopped." ;;
    esac
}

# gpt_only_inputs_present -- what an unattended run cannot continue without, checked before the first system change.
gpt_only_inputs_present() {
    local existing_tok doc_existing doc_env agent_tok
    existing_tok=$(_gpt_env_token) || die "Could not read ${AGENT_HOME}/.hermes/.env: nothing was changed."
    doc_existing=$(_gpt_env_token "$GPT_DOCTOR_REL") || die "Could not read $(gpt_only_doctor_home)/.env: nothing was changed."
    doc_env=$(env_value RICHARD_BOT_TOKEN | tr -d '[:space:]')
    if is_noninteractive; then
        [[ -n "$(env_value BOT_TOKEN)" || -n "$existing_tok" ]] \
            || die "The agent needs its own Telegram bot: give its token in NEUROOTDEL_BOT_TOKEN (create it in @BotFather)."
        [[ -n "$doc_env" || -n "$doc_existing" ]] || die "$(_gpt_doctor_token_msg)"
        [[ "${TG_USER_ID:-$(env_value TG_USER_ID)}" =~ ^[0-9]+$ ]] \
            || die "Give the owner's Telegram numeric user ID in NEUROOTDEL_TG_USER_ID (from @userinfobot)."
        if [[ -n "$(env_value BOT_TOKEN)" ]]; then
            validate_tg_token "$(env_value BOT_TOKEN | tr -d '[:space:]')" || die "NEUROOTDEL_BOT_TOKEN format invalid (expected '<digits>:<30+ chars>')."
        fi
        local tz="${OPERATOR_TIMEZONE:-$(env_value TIMEZONE)}"
        [[ -z "$tz" || "$tz" =~ ^[A-Za-z][A-Za-z0-9_+/-]{0,63}$ ]] || die "Bad timezone: ${tz}."
    fi
    if [[ -n "$doc_env" ]]; then
        validate_tg_token "$doc_env" \
            || die "NEUROOTDEL_RICHARD_BOT_TOKEN (the server doctor's bot) format invalid (expected '<digits>:<30+ chars>'): nothing was changed."
    fi
    agent_tok=$(env_value BOT_TOKEN | tr -d '[:space:]')
    _gpt_same_bot "${agent_tok:-$existing_tok}" "${doc_env:-$doc_existing}" && die "$(_gpt_same_bot_msg)"
    return 0
}

# _gpt_doctor_token_msg -- the refusal when the doctor's bot token is missing (no tty), in Russian and English
_gpt_doctor_token_msg() {
    printf '%s' "Доктор сервера (${DOCTOR_NAME:-Richard}) обязателен в профиле gpt-only: нужен токен его собственного Telegram-бота в NEUROOTDEL_RICHARD_BOT_TOKEN (бот из @BotFather, не бот агента). The server doctor (${DOCTOR_NAME:-Richard}) is mandatory in the gpt-only profile: give the token of his own Telegram bot in NEUROOTDEL_RICHARD_BOT_TOKEN (create it in @BotFather; not the agent's bot). Nothing was changed."
}
# _gpt_same_bot <token> <token> -- rc 0 when both are given and belong to the same bot (the id before ':' is the bot):
# one bot has one poller, so the agent and the doctor can never share one.
_gpt_same_bot() {
    [[ -n "$1" && -n "$2" && "${1%%:*}" == "${2%%:*}" ]]
}
_gpt_same_bot_msg() {
    printf '%s' "Доктору сервера нужен свой бот, не бот агента. The server doctor's bot token is the same bot as the agent's: one bot has one poller, give the doctor his own bot (NEUROOTDEL_RICHARD_BOT_TOKEN, from @BotFather). Nothing was changed."
}

# _gpt_state_get <key> -- a value from the marker, empty if none.
_gpt_state_get() {   # rc 2 = the marker could not be read (empty output then does NOT mean "no value")
    local out
    out=$(sed -n "s/^$1=//p" "${GUARD_LIB_DIR}/profile" 2>/dev/null) || return 2
    printf '%s' "${out%%$'\n'*}"
}

# _gpt_paths_check -- the paths of this run must be the ones the marker recorded: a server installed under another home or
# unit/cron dir is never touched (nor is another one's files removed) through this lib dir.
_gpt_paths_check() {
    local pair key now
    for pair in "AGENT_USER:$AGENT_USER" "AGENT_HOME:$AGENT_HOME" "AGENT_HOME_REAL:$(readlink -f -- "$AGENT_HOME")" \
                "SYSTEMD_DIR:$GPT_SYSTEMD_DIR" "CRON_DIR:$GPT_CRON_DIR"; do
        key=${pair%%:*}; now=${pair#*:}
        [[ "$(_gpt_state_get "$key")" == "$now" ]] \
            || die "${key} now is '${now}', the install recorded '$(_gpt_state_get "$key")': the paths differ from the install, nothing was changed."
    done
}

# gpt_only_collect_inputs -- owner data and the bot token. The token never prints.
gpt_only_collect_inputs() {
    [[ -n "${OPERATOR_NAME:-}" ]] || prompt_or_env OPERATOR_NAME NEUROOTDEL_USER_NAME "Как к вам обращаться?" "friend"
    [[ -n "${OPERATOR_TIMEZONE:-}" ]] || prompt_or_env OPERATOR_TIMEZONE NEUROOTDEL_TIMEZONE "Таймзона (IANA: Europe/Moscow, ...)" "Europe/Moscow"
    [[ -n "${TG_USER_ID:-}" ]] || prompt_or_env TG_USER_ID NEUROOTDEL_TG_USER_ID "Ваш Telegram numeric user ID (from @userinfobot)" ""
    [[ "$TG_USER_ID" =~ ^[0-9]+$ ]] || die "Telegram user ID must be a positive integer (got: ${TG_USER_ID:-<empty>})."
    [[ "$OPERATOR_TIMEZONE" =~ ^[A-Za-z][A-Za-z0-9_+/-]{0,63}$ ]] || die "Bad timezone: ${OPERATOR_TIMEZONE}."
    OPERATOR_NAME="${OPERATOR_NAME//[\"\\\$\`]/}"

    local tok resp existing hh
    hh=$(gpt_only_hermes_home)
    existing=$(_gpt_env_token) || die "Could not read ${hh}/.env: nothing was changed."
    tok="$(env_value BOT_TOKEN)"
    if [[ -z "$tok" && -z "$existing" ]]; then
        is_noninteractive && die "The agent needs its own Telegram bot: give its token in NEUROOTDEL_BOT_TOKEN (create it in @BotFather)."
        _tty_read tok "Токен бота агента из @BotFather (формат 1234567890:ABC...): " -s || die "No answer for the bot token."
    fi
    tok="${tok//[[:space:]]/}"
    AUDITOR_BOT_TOKEN=""
    if [[ -n "$tok" ]]; then
        validate_tg_token "$tok" || die "Bot token format invalid (expected '<digits>:<30+ chars>')."
        resp=$(tg_get_me "$tok")
        [[ "$(jq -r '.ok // false' <<<"$resp" 2>/dev/null)" == "true" ]] \
            || die "The bot token was rejected by Telegram (getMe failed): copy it again from @BotFather, or check the network."
        AUDITOR_BOT_TOKEN="$tok"
        ok "Bot verified: @$(jq -r '.result.username // "?"' <<<"$resp")"
    else
        log "Bot token kept from ${hh}/.env."
    fi
    _gpt_doctor_collect "${tok:-$existing}"
}

# _gpt_doctor_collect <agent token> -- the server doctor's own bot (mandatory): NEUROOTDEL_RICHARD_BOT_TOKEN, else the token
# kept in ~/.hermes-richard/.env on a repeat, else asked on the tty; no tty and none of these: refused. Never the agent's bot.
_gpt_doctor_collect() {
    local agent_tok=$1 dtok dexisting dh resp
    dh=$(gpt_only_doctor_home)
    dexisting=$(_gpt_env_token "$GPT_DOCTOR_REL") || die "Could not read ${dh}/.env: nothing was changed."
    dtok="$(env_value RICHARD_BOT_TOKEN)"
    if [[ -z "$dtok" && -z "$dexisting" ]]; then
        is_noninteractive && die "$(_gpt_doctor_token_msg)"
        _tty_read dtok "Токен бота доктора сервера (${DOCTOR_NAME:-Richard}) из @BotFather, отдельный бот, не бот агента: " -s \
            || die "No answer for the server doctor's bot token."
    fi
    dtok="${dtok//[[:space:]]/}"
    GPT_DOCTOR_BOT_TOKEN=""
    if [[ -n "$dtok" ]]; then
        validate_tg_token "$dtok" || die "The server doctor's bot token format invalid (expected '<digits>:<30+ chars>')."
        _gpt_same_bot "$agent_tok" "$dtok" && die "$(_gpt_same_bot_msg)"
        resp=$(tg_get_me "$dtok")
        [[ "$(jq -r '.ok // false' <<<"$resp" 2>/dev/null)" == "true" ]] \
            || die "The server doctor's bot token was rejected by Telegram (getMe failed): copy it again from @BotFather, or check the network."
        GPT_DOCTOR_BOT_TOKEN="$dtok"
        ok "Doctor bot verified: @$(jq -r '.result.username // "?"' <<<"$resp")"
    else
        _gpt_same_bot "$agent_tok" "$dexisting" && die "$(_gpt_same_bot_msg)"
        log "Doctor's bot token kept from ${dh}/.env."
    fi
}

# _gpt_soul <hermes_home> -- the role from templates/gpt-only-SOUL.md. The engine's default SOUL.md (not ours: the engine
# made it) is kept once as SOUL.md.bak-install and replaced; a SOUL.md this install wrote and the owner then edited stays
# as it is and the new text goes next to it as SOUL.md.new-install.
_gpt_soul() {
    local hh=$1 tmp st
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    render_template "${TEMPLATES_DIR}/gpt-only-SOUL.md" "$tmp" USER_NAME "${OPERATOR_NAME:-владелец}" TIMEZONE "${OPERATOR_TIMEZONE:-Europe/Moscow}" || return 1
    # the same onboarding trigger as the TEAM main agent (_hermes_soul_addons): the agent is the owner's main agent
    cat "${TEMPLATES_DIR}/hermes-soul-onboarding.md" >>"$tmp" || return 1
    _gpt_role_write "$hh" .hermes "$tmp"
}

# _gpt_doctor_soul <hermes_home> -- the server doctor's role from templates/gpt-only-DOCTOR.md (the doctor of THIS profile:
# the agent unit is hermes-gpt, no root, no other engine), written into ~/.hermes-richard/SOUL.md like the agent's role.
_gpt_doctor_soul() {
    local hh=$1 tmp
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    render_template "${TEMPLATES_DIR}/gpt-only-DOCTOR.md" "$tmp" \
        DOCTOR_NAME "${DOCTOR_NAME:-Richard}" USER_NAME "${OPERATOR_NAME:-владелец}" TIMEZONE "${OPERATOR_TIMEZONE:-Europe/Moscow}" \
        USER "$AGENT_USER" AGENT_UNIT "$GPT_UNIT" AGENT_HERMES_HOME "$(gpt_only_hermes_home)" \
        DOCTOR_UNIT "$GPT_DOCTOR_UNIT" HERMES_HOME "$hh" || return 1
    _gpt_role_write "$hh" "$GPT_DOCTOR_REL" "$tmp"
}

# _gpt_role_write <hermes_home> <home rel> <rendered role> -- SOUL.md of that home through the ownership module (see _gpt_soul)
_gpt_role_write() {
    local hh=$1 rel=$2 tmp=$3 st
    [[ -s "$tmp" ]] || return 1
    chmod 0644 "$tmp" || return 1
    st=$(_gpt_check home "${rel}/SOUL.md") || return 1
    case "$st" in
        absent|ours|published) _gpt_w home "${rel}/SOUL.md" "$tmp" 600 ;;
        edited)
            _gpt_w home "${rel}/SOUL.md.new-install" "$tmp" 600 || return 1
            warn "Role kept as you edited it; the installer's version is in ${hh}/SOUL.md.new-install." ;;
        foreign) _gpt_w home "${rel}/SOUL.md" "$tmp" 600 --backup-suffix .bak-install ;;
        *) warn "${hh}/SOUL.md is a ${st} -- role not written."; return 1 ;;
    esac
}

# _gpt_config <hermes_home> <model> -- provider pinned to openai-codex on EVERY run, the model too unless the stored one is a GPT
# model (a drift is put back; a GPT model the owner picked stays, an old installer default moves; NEUROOTDEL_GPT_MODEL overrides), plugins on, no interim Telegram
# messages. The same rules for the agent's home and the doctor's.
_gpt_config() {
    local hh=$1 model=$2 cur p
    cur=$(_hermes_at "$hh" config get model.provider 2>/dev/null || true)
    [[ "$cur" == openai-codex ]] || _hermes_at "$hh" config set model.provider openai-codex >/dev/null \
        || die "hermes config set model.provider failed in ${hh}."
    cur=$(_hermes_at "$hh" config get model.default 2>/dev/null || true)
    # #2068 G1: a default of an earlier installer (GPT_MODEL_OLD_DEFAULTS) is moved to GPT_MODEL_DEFAULT too
    if [[ -n "$(env_value GPT_MODEL)" ]] || ! gpt_only_model_ok "$cur" || _gpt_old_default "$cur"; then
        _hermes_at "$hh" config set model.default "$model" >/dev/null || die "hermes config set model.default failed in ${hh}."
    fi
    _hermes_at "$hh" config set display.platforms.telegram.interim_assistant_messages false >/dev/null \
        || warn "hermes config set display.platforms.telegram.interim_assistant_messages failed in ${hh}."
    for p in "${GPT_PLUGINS[@]}"; do
        _hermes_at "$hh" plugins enable "$p" --no-allow-tool-override >/dev/null 2>&1 \
            || warn "Plugin ${p} not enabled in ${hh} -- run: sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=${hh} $(auditor_hermes_bin) plugins enable ${p}'"
    done
}

# _gpt_cron -- the nightly memory save, hourly tick that acts only in the 03:xx hour of the owner's clock.
_gpt_cron() {
    local st tmp
    st=$(gpt_only_state_dir)
    # the state dir an earlier uninstall left (the cron's lock and log, the owner's STOP in it) is used as it is, never claimed
    if [[ "$(_gpt_check home .claude-lab/shared/state/hermes-auditor-reset)" != dir-foreign ]] || ! _gpt_state_leftover; then
        _gpt_own mkdir --root home --rel .claude-lab/shared/state/hermes-auditor-reset --mode 700 --parents >/dev/null \
            || return 1
    fi
    tmp=$(mktemp) || return 1
    TMPFILES+=("$tmp")
    cat > "$tmp" <<CRON
# ${INSTALL_TAG} v${INSTALLER_VERSION} gpt-only: the agent's nightly memory save (hermes-memory-flush.py) in the 03:xx hour of
# the owner's clock. Quiet: nothing goes to a chat. Stop: touch ${st}/STOP ; remove this file to uninstall.
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
50 * * * * ${AGENT_USER} /usr/bin/flock -n ${st}/run.lock /bin/bash ${GUARD_LIB_DIR}/hermes-auditor-reset.sh --nightly-flush >> ${st}/reset.log 2>&1
CRON
    [[ $? -eq 0 && -s "$tmp" ]] || return 1
    _gpt_w cron "${AGENT_USER}-gpt-memory" "$tmp" 644
}

# _gpt_lib_files -- the memory tools + guard.conf into the lib dir (the marker is already there).
_gpt_lib_files() {
    local spec src name mode tmp
    for spec in "${GPT_LIB_FILES[@]}"; do
        IFS=: read -r src name mode <<<"$spec"
        [[ -f "${INSTALLER_ROOT}/${src}" ]] || die "Missing ${INSTALLER_ROOT}/${src}."
        _gpt_w lib "$name" "${INSTALLER_ROOT}/${src}" "$mode" || die "Could not write ${GUARD_LIB_DIR}/${name}."
    done
    tmp=$(mktemp) || die "Could not create a temporary file."
    TMPFILES+=("$tmp")
    cat > "$tmp" <<CONF
# ${INSTALL_TAG} gpt-only profile: settings of the agent's memory tools (no secrets).
AGENT_USER="${AGENT_USER}"
AGENT_HOME="${AGENT_HOME}"
OWNER_NAME="${OPERATOR_NAME}"
OWNER_TIMEZONE="${OPERATOR_TIMEZONE}"
CONF
    [[ $? -eq 0 && -s "$tmp" ]] || die "Could not prepare ${GUARD_LIB_DIR}/guard.conf."
    _gpt_w lib guard.conf "$tmp" 644 || die "Could not write ${GUARD_LIB_DIR}/guard.conf."
}

# gpt_only_apply -- everything the profile writes. The refusals (gpt_only_precheck, foreign credentials, the token)
# come before the first profile write. Every write goes through the ownership module and is recorded as it is made;
# what the engine's own installer or its config commands make is the engine's, not recorded, never deleted by us.
gpt_only_apply() {
    local model hh unit_tmp p f
    _gpt_lock
    gpt_only_precheck
    model="$(env_value GPT_MODEL)"
    [[ -n "$model" ]] || model="$GPT_MODEL_DEFAULT"
    gpt_only_collect_inputs

    step 8 "Installing the gpt-only agent (Hermes on GPT, systemd: ${GPT_UNIT})"
    hh=$(gpt_only_hermes_home)
    _gpt_ids
    _gpt_own init --user "$AGENT_USER" >/dev/null || die "Could not write the profile marker ${GUARD_LIB_DIR}/profile: nothing was installed."
    _gpt_dir .hermes 700 .hermes \
        || die "${hh} could not be claimed (it exists and was not made by this profile, or an error): nothing was written there."
    _install_hermes_engine
    _gpt_dir .hermes/plugins 755 .hermes || die "Could not create ${hh}/plugins."
    _gpt_soul "$hh" || die "Could not write the role ${hh}/SOUL.md."
    _gpt_own env --root home --rel .hermes/.env --owner "$TG_USER_ID" --port "$HERMES_API_PORT" <<<"$AUDITOR_BOT_TOKEN" >/dev/null \
        || die "Could not write ${hh}/.env (a symlink, a foreign object or an error): nothing of it was changed."
    for p in "${GPT_PLUGINS[@]}"; do
        _gpt_dir ".hermes/plugins/${p}" 755 .hermes || die "Could not create ${hh}/plugins/${p}."
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _gpt_w home ".hermes/plugins/${p}/$(basename "$f")" "$f" 644 \
                || die "Could not write plugin file ${hh}/plugins/${p}/$(basename "$f")."
        done
    done
    # onboarding by the brief (agent name first, ~/knowledge, exam), the same skill and brief bank as the TEAM main agent
    # ~/.hermes/skills is seeded by the engine at its first start: on a server installed before this skill it is the
    # engine's dir, used as it is (never claimed); only a missing dir is made and recorded as ours
    for p in skills skills/meta skills/meta/onboarding skills/meta/onboarding/references; do
        case "$(_gpt_check home ".hermes/${p}")" in
            absent) _gpt_own mkdir --root home --rel ".hermes/${p}" --mode 755 >/dev/null || die "Could not create ${hh}/${p}." ;;
            dir-ours|dir-foreign) ;;
            *) die "${hh}/${p} is not a plain directory: the onboarding skill was not written." ;;
        esac
    done
    for f in SKILL.md references/brief-bank.md; do
        _gpt_w home ".hermes/skills/meta/onboarding/${f}" "${TEMPLATES_DIR}/hermes-skills/onboarding/${f}" 644 \
            || die "Could not write the onboarding skill file ${hh}/skills/meta/onboarding/${f}."
    done
    _gpt_config "$hh" "$model"
    _gpt_creds_check_home .hermes
    _gpt_lib_files
    _gpt_cron || die "The nightly memory cron was not written."

    unit_tmp=$(mktemp); TMPFILES+=("$unit_tmp")
    render_template "${TEMPLATES_DIR}/hermes-gpt.service" "$unit_tmp" \
        USER "$AGENT_USER" HOME "$AGENT_HOME" HERMES_HOME "$hh" HERMES_BIN "$(auditor_hermes_bin)"
    _gpt_w sysd "${GPT_UNIT}.service" "$unit_tmp" 644 || die "Could not write ${GPT_SYSTEMD_DIR}/${GPT_UNIT}.service."
    ok "gpt-only agent installed: ${hh} (role SOUL.md, plugins ${GPT_PLUGINS[*]}), unit ${GPT_UNIT}, nightly memory save."
    _gpt_doctor_apply "$model"
}

# _gpt_doctor_apply <model> -- the server doctor: his Hermes home ~/.hermes-richard (claimed and recorded like ~/.hermes), role,
# .env with his own bot and the owner (no api_server: port 8642 is the agent's), plugins, config on the shared pinned engine,
# and the unit hermes-richard. Every write goes through the ownership module, so the marker knows each of them.
_gpt_doctor_apply() {
    local model=$1 dh rel=$GPT_DOCTOR_REL p f unit_tmp
    dh=$(gpt_only_doctor_home)
    _gpt_dir "$rel" 700 "$rel" \
        || die "${dh} could not be claimed (it exists and was not made by this profile, or an error): nothing was written there."
    _gpt_dir "${rel}/plugins" 755 "$rel" || die "Could not create ${dh}/plugins."
    _gpt_doctor_soul "$dh" || die "Could not write the doctor's role ${dh}/SOUL.md."
    _gpt_own env --root home --rel "${rel}/.env" --owner "$TG_USER_ID" --port "" <<<"$GPT_DOCTOR_BOT_TOKEN" >/dev/null \
        || die "Could not write ${dh}/.env (a symlink, a foreign object or an error): nothing of it was changed."
    for p in "${GPT_PLUGINS[@]}"; do
        _gpt_dir "${rel}/plugins/${p}" 755 "$rel" || die "Could not create ${dh}/plugins/${p}."
        for f in "${TEMPLATES_DIR}/hermes-plugins/${p}"/*; do
            [[ -f "$f" ]] || continue
            _gpt_w home "${rel}/plugins/${p}/$(basename "$f")" "$f" 644 \
                || die "Could not write plugin file ${dh}/plugins/${p}/$(basename "$f")."
        done
    done
    _gpt_config "$dh" "$model"
    _gpt_creds_check_home "$rel"
    unit_tmp=$(mktemp); TMPFILES+=("$unit_tmp")
    _gpt_doctor_unit "$dh" "$unit_tmp" || die "Could not prepare the unit ${GPT_DOCTOR_UNIT}."
    _gpt_w sysd "${GPT_DOCTOR_UNIT}.service" "$unit_tmp" 644 || die "Could not write ${GPT_SYSTEMD_DIR}/${GPT_DOCTOR_UNIT}.service."
    ok "Server doctor installed: ${dh} (doctor role, own bot, plugins ${GPT_PLUGINS[*]}), unit ${GPT_DOCTOR_UNIT}."
}

# _gpt_doctor_unit <hermes_home> <dst> -- the doctor's unit. Its body is the one of templates/hermes-richard.service (Richard's
# GPT engine in a TEAM install), which is the body of templates/hermes-gpt.service: it is rendered from hermes-gpt.service with
# the doctor's Hermes home, its comment header and Description replaced, so the SOLO GPT artifact ships one unit template only.
_gpt_doctor_unit() {
    local hh=$1 dst=$2 body
    body=$(mktemp) || return 1
    TMPFILES+=("$body")
    render_template "${TEMPLATES_DIR}/hermes-gpt.service" "$body" \
        USER "$AGENT_USER" HOME "$AGENT_HOME" HERMES_HOME "$hh" HERMES_BIN "$(auditor_hermes_bin)" || return 1
    grep -q '^Description=' "$body" || return 1
    {
        printf '%s\n' "# Server doctor of the gpt-only profile (Hermes Agent, model through the owner's ChatGPT login, own Telegram bot," \
            "# own Hermes home ${hh}). Installed by neurootdel-install; enabled once that home has the ChatGPT login." \
            "# Stop: sudo systemctl disable --now ${GPT_DOCTOR_UNIT}"
        sed -e '/^#/d' -e 's/^Description=.*/Description=Server doctor -- Hermes gateway (Telegram, openai-codex)/' "$body"
    } > "$dst" || return 1
    [[ -s "$dst" ]]
}

# gpt_only_enable_services -- each unit (the agent's, the doctor's) is enabled and started only once the ChatGPT login exists
# in ITS Hermes home (the owner's step):
# a boot before the login would start a gateway that has no engine behind it.
gpt_only_enable_services() {
    local rc u
    _gpt_lock
    for u in "$GPT_UNIT" "$GPT_DOCTOR_UNIT"; do
        rc=0; _gpt_unit_state "$u" || rc=$?
        [[ "$rc" != 2 ]] || die "systemd cannot say what ${u} is: no enable, start or stop was issued."
        [[ "$rc" == 0 ]] || die "A unit named ${u} that is not this profile's is loaded: no enable, start or stop was issued."
    done
    systemctl daemon-reload || die "systemctl daemon-reload failed: the units ${GPT_UNIT}, ${GPT_DOCTOR_UNIT} were not enabled or started."
    if _auditor_logged_in; then
        systemctl enable "${GPT_UNIT}.service" --quiet || die "systemctl enable ${GPT_UNIT} failed: the agent is not set to start at boot."
        systemctl restart "${GPT_UNIT}.service" || die "${GPT_UNIT} is enabled, but it did not start -- check 'journalctl -u ${GPT_UNIT}'."
        ok "${GPT_UNIT} enabled + started."
    else
        # a login that vanished stops a unit enabled earlier; a failure here leaves a running agent without a login: fail the run
        systemctl disable --now "${GPT_UNIT}.service" || die "systemctl disable --now ${GPT_UNIT} failed: the unit may still be running."
        log "${GPT_UNIT} stays off until the ChatGPT login under ${AGENT_USER} (final notes): then sudo systemctl enable --now ${GPT_UNIT}."
    fi
    # the doctor: the same rule on HIS home (his own login, in ~/.hermes-richard/auth.json; the agent's login does not count)
    if _hermes_logged_in_at "$(gpt_only_doctor_home)"; then
        systemctl enable "${GPT_DOCTOR_UNIT}.service" --quiet || die "systemctl enable ${GPT_DOCTOR_UNIT} failed: the server doctor is not set to start at boot."
        systemctl restart "${GPT_DOCTOR_UNIT}.service" || die "${GPT_DOCTOR_UNIT} is enabled, but it did not start -- check 'journalctl -u ${GPT_DOCTOR_UNIT}'."
        ok "${GPT_DOCTOR_UNIT} enabled + started."
    else
        systemctl disable --now "${GPT_DOCTOR_UNIT}.service" || die "systemctl disable --now ${GPT_DOCTOR_UNIT} failed: the unit may still be running."
        log "${GPT_DOCTOR_UNIT} stays off until the ChatGPT login in $(gpt_only_doctor_home) (final notes): then sudo systemctl enable --now ${GPT_DOCTOR_UNIT}."
    fi
}

# _gpt_sync_journal_dir -- fsync of the directory of the uninstall journal: by the module, or without Python by coreutils sync with that
# directory as its operand (an fsync of it; coreutils 8.24+, the release that added --file-system: an older sync ignores operands and
# confirms nothing, so it is not used). rc != 0 = not confirmed, with the reason on stderr. No such directory: nothing to confirm
# (only a check that says so: a check that fails is not "absent").
_gpt_sync_journal_dir() {
    local d rc=0
    d=$(dirname -- "$GUARD_LIB_DIR")
    if _gpt_python_ok; then
        _gpt_own sync-journal-dir
        return
    fi
    _gpt_stat "$d" >/dev/null || rc=$?
    [[ "$rc" != 1 ]] || return 0
    [[ "$rc" == 0 ]] || { err "Could not check ${d}, the directory of the uninstall journal."; return 1; }
    if ! command -v sync >/dev/null 2>&1 || ! sync --help 2>/dev/null | grep -q -- '--file-system'; then
        err "Without Python 3.8+ only coreutils 8.24+ sync can fsync ${d}, and this system has no such sync."
        return 1
    fi
    sync -- "$d" || { err "sync of ${d}, the directory of the uninstall journal, failed."; return 1; }
}

# _gpt_unit_off <unit> -- an uninstall step before any file is removed: our unit stopped (and confirmed stopped) and disabled;
# any doubt stops the uninstall with every file still there.
_gpt_unit_off() {
    local u=$1 st
    st=$(systemctl is-active "${u}.service" 2>/dev/null || true)
    [[ -n "$st" ]] || die "Cannot read the state of ${u} from systemd: nothing was removed. Check systemd and run the uninstall again."
    case "$st" in
        inactive|failed|unknown) ;;
        active|activating|reloading|deactivating)
            systemctl stop "${u}.service" 2>/dev/null || true
            st=$(systemctl is-active "${u}.service" 2>/dev/null || true)
            case "$st" in
                inactive|failed|unknown) ;;
                *) die "${u} is still running (${st:-?}) and could not be stopped: no file was removed. Stop it and run the uninstall again." ;;
            esac ;;
        *) die "Unexpected state of ${u} (${st}): no file was removed. Check it and run the uninstall again." ;;
    esac
    systemctl disable "${u}.service" || die "systemctl disable ${u} failed: nothing was removed. Fix it and run the uninstall again."
}

# gpt_only_uninstall -- removes what the profile wrote and nothing else: the ownership module deletes only regular files
# whose sha256 is still the recorded one and directories it made that are empty. The agent user, the owner's files, edited
# files and everything the engine made stay (a "Kept" line says so). Any read error stops the run with the marker kept.
# Nothing to remove (already uninstalled) is rc 0.
gpt_only_uninstall() {
    local first st rc jrc out line unit_ours=1 doc_ours=1
    _gpt_lock
    rc=0; _gpt_stat "${GUARD_LIB_DIR}/profile" >/dev/null || rc=$?
    [[ "$rc" != 2 ]] || die "Could not check ${GUARD_LIB_DIR}/profile: nothing was removed."
    jrc=0; _gpt_stat "$(_gpt_journal)" >/dev/null || jrc=$?
    [[ "$jrc" != 2 ]] || die "Could not check $(_gpt_journal): nothing was removed."
    if [[ "$rc" == 1 && "$jrc" == 1 ]]; then
        # an uninstall whose last fsync (the removal of its journal) failed leaves exactly this: confirm it before saying so
        _gpt_sync_journal_dir \
            || die "Could not confirm on disk that the last uninstall finished (see above): run --uninstall again."
        ok "Nothing to do: this server has no gpt-only install (${GUARD_LIB_DIR}/profile)."
        return 0
    fi
    _gpt_python_ok || die "$(_gpt_python_msg)"
    # a pending journal must be a complete, valid plan before anything is touched (the unit stop below included)
    if [[ "$jrc" == 0 ]]; then
        _gpt_own plan-check || die "The uninstall journal $(_gpt_journal) cannot be used (see above): nothing was changed, it stays as it is."
    fi
    # the marker is gone and the journal of an interrupted uninstall is there: the unit file step already ran, finish the plan
    [[ "$rc" == 1 ]] && { unit_ours=0; doc_ours=0; }
    if [[ "$rc" == 0 ]]; then
        [[ -f "${GUARD_LIB_DIR}/profile" && ! -L "${GUARD_LIB_DIR}/profile" ]] \
            || die "${GUARD_LIB_DIR}/profile is not a gpt-only marker: refusing to touch this server."
        first=$(head -n 1 "${GUARD_LIB_DIR}/profile") || die "Could not read ${GUARD_LIB_DIR}/profile: nothing was removed."
        [[ "$first" == gpt-only ]] || die "${GUARD_LIB_DIR}/profile is not a gpt-only marker: refusing to touch this server."
        _gpt_paths_check
        # another party's unit of the same name is not ours to stop or disable: the loaded unit must come from our own file
        rc=0; _gpt_unit_state || rc=$?
        [[ "$rc" != 2 ]] || die "systemd cannot say what ${GPT_UNIT} is: nothing was removed. Check systemd and run the uninstall again."
        [[ "$rc" == 0 ]] || unit_ours=0
        # the same for the doctor's unit (an install made before the profile had the doctor has none: not ours, left alone)
        rc=0; _gpt_unit_state "$GPT_DOCTOR_UNIT" || rc=$?
        [[ "$rc" != 2 ]] || die "systemd cannot say what ${GPT_DOCTOR_UNIT} is: nothing was removed. Check systemd and run the uninstall again."
        [[ "$rc" == 0 ]] || doc_ours=0
    fi
    if [[ "$unit_ours" == 1 ]]; then
        st=$(_gpt_check sysd "${GPT_UNIT}.service")
        [[ "$st" == ours ]] || unit_ours=0
    fi
    if [[ "$doc_ours" == 1 ]]; then
        st=$(_gpt_check sysd "${GPT_DOCTOR_UNIT}.service")
        [[ "$st" == ours ]] || doc_ours=0
    fi
    # the plan is saved (first run) or confirmed (resume) on disk BEFORE the unit is stopped or disabled, under the same lock
    rc=0; _gpt_own uninstall-prepare || rc=$?
    case "$rc" in
        0) ;;
        4) err "The uninstall refused (see above): ${GPT_UNIT} was not stopped or disabled, no file was removed. Resolve the cause named above and run --uninstall again."
           exit 4 ;;
        *) die "The uninstall stopped before its journal $(_gpt_journal) was saved or confirmed on disk (see above): ${GPT_UNIT} was not stopped or disabled, no file was removed. Fix the cause and run --uninstall again." ;;
    esac
    [[ "$unit_ours" == 1 ]] && _gpt_unit_off "$GPT_UNIT"
    [[ "$doc_ours" == 1 ]] && _gpt_unit_off "$GPT_DOCTOR_UNIT"
    out=$(mktemp) || die "Could not create a temporary file."; TMPFILES+=("$out")
    rc=0; _gpt_own uninstall > "$out" || rc=$?
    # what the run kept is shown BEFORE the exit code is looked at: a killed run (rc 137) or exit 5 may have dropped the journal, and
    # this output is then the only place that names the owner's objects
    kept_n=0
    while IFS=$'\t' read -r line root rel why; do
        [[ "$line" == kept ]] && { warn "Kept ${root}:${rel}: ${why}"; kept_n=1; }
    done < "$out"
    case "$rc" in
        0) ;;
        4) if grep -qx conflict "$out"; then
               err "The uninstall refused (see above): both objects and the journal $(_gpt_journal) stay. Resolve it and run --uninstall again."
           else
               err "The uninstall refused (see above): the journal $(_gpt_journal) stays. Resolve the cause named above and run --uninstall again."
           fi
           exit 4 ;;
        5) err "Every step of the uninstall is done and its journal is removed, but the disk did not confirm that removal (see above). Run --uninstall again: it confirms it."
           exit 5 ;;
        *) die "The uninstall stopped (see above): its journal $(_gpt_journal) (or the marker) stays, nothing foreign was touched. Fix the cause and run --uninstall again." ;;
    esac
    systemctl daemon-reload || warn "systemctl daemon-reload failed after the unit file was removed: run it yourself."
    # a unit that had failed stays listed as "failed" after its file is gone until its state is reset (cosmetic, never fatal)
    [[ "$unit_ours" == 1 ]] && { systemctl reset-failed "${GPT_UNIT}.service" >/dev/null 2>&1 || true; }
    [[ "$doc_ours" == 1 ]] && { systemctl reset-failed "${GPT_DOCTOR_UNIT}.service" >/dev/null 2>&1 || true; }
    [[ "$kept_n" == 0 ]] || warn "Kept: some paths are not what this install wrote (changed since, made by someone else or by the engine)."
    # a Hermes home kept (the engine's output, the owner's login) carries a mark with its identity: a new install of this profile
    # may use it again, a home of anyone else still stops it (_gpt_home_free)
    for rel in .hermes "$GPT_DOCTOR_REL"; do
        _gpt_own kept-mark --root home --rel "$rel" >/dev/null \
            || warn "${AGENT_HOME}/${rel} is kept but not marked: a new install will ask for a clean server (remove it if it is yours)."
    done
    ok "gpt-only profile removed."
}

# _gpt_final_notes -- the owner's ChatGPT login step and the boundaries.
_gpt_final_notes() {
    local hh bin dh
    hh=$(gpt_only_hermes_home); bin=$(auditor_hermes_bin); dh=$(gpt_only_doctor_home)
    cat <<EON

  Профиль gpt-only: агент и доктор сервера (${DOCTOR_NAME:-Richard}), оба на GPT, Claude на сервере нет и не будет.
  1. Вход в ChatGPT делает владелец, под ${AGENT_USER}, по разу для каждой папки Hermes. В ChatGPT: Settings -> Security ->
     включить device code authorization for Codex. Затем агент:

       sudo -u ${AGENT_USER} -H bash -lc 'HERMES_HOME=${hh} ${bin} auth add openai-codex --type oauth --no-browser'
       sudo systemctl enable --now ${GPT_UNIT}
       systemctl is-active ${GPT_UNIT}

     и доктор сервера (свой бот, своя папка ${dh}, свой вход):

       $(_hermes_login_cmd "$dh")
       sudo systemctl enable --now ${GPT_DOCTOR_UNIT}
       systemctl is-active ${GPT_DOCTOR_UNIT}

  2. Установщик закрепляет провайдера openai-codex и GPT-модель, держит пул ключей без других провайдеров и отказывает
     модели не из семейства gpt-*. Саму команду /model движка он не контролирует: уйти на другую модель агент может только
     если вы сами положите ключ другого провайдера. Профиль меняется только установщиком:
     sudo bash install.sh --profile gpt-only (повтор), --profile gpt-only --uninstall (снять).
  3. Чего в профиле нет (нет пути на GPT): docs/gpt-only-profile.md, раздел «Блокеры».

EON
}

# gpt_only_main -- the whole profile run, as root. INSTALLER_ROOT / TEMPLATES_DIR are final here (preflight ran).
gpt_only_main() {
    # Python first, before the lock and anything else; an uninstall needs it only when there is an install to remove
    local need_py=1 mrc=0
    if [[ "${GPT_UNINSTALL:-0}" == "1" ]]; then
        _gpt_stat "${GUARD_LIB_DIR}/profile" >/dev/null || mrc=$?
        [[ "$mrc" != 2 ]] || die "Could not check ${GUARD_LIB_DIR}/profile: nothing was removed."
        if [[ "$mrc" != 0 ]]; then
            mrc=0; _gpt_stat "$(_gpt_journal)" >/dev/null || mrc=$?
            [[ "$mrc" != 2 ]] || die "Could not check $(_gpt_journal): nothing was removed."
            [[ "$mrc" == 0 ]] || need_py=0
        fi
    fi
    if [[ "$need_py" == 1 ]]; then _gpt_python_ok || die "$(_gpt_python_msg)"; fi
    _gpt_lock
    banner
    if [[ "${GPT_UNINSTALL:-0}" == "1" ]]; then
        gpt_only_uninstall
        return 0
    fi
    gpt_only_precheck
    install_apt_deps
    require_step_packages
    ensure_agent_user
    gpt_only_apply
    gpt_only_enable_services
    _gpt_final_notes
}
