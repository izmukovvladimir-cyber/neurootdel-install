#!/usr/bin/env bash
# agent-mode-switch.sh -- switches the WHOLE team (main agent, Coder, Richard, Auditor, Lead: every enabled role) between
# the Claude engine and the GPT engine and back (#2068 stages 3-4). Root only. From chat any role asks for it through
# the root request carrier (agents-root-requests.sh: `mode gpt`, `mode claude`, `mode status`); by hand:
# sudo bash <lib dir>/agent-mode-switch.sh <gpt|claude|status|resolved>.
#
# What a switch is: every role's engine unit changes (CLAUDE_UNIT <-> GPT_UNIT below; the main agent: claude =
# channel-jarvis, gpt = hermes-gpt) and the mode file records it. Nothing else. Both engines of every enabled role
# must already be installed on the server (their unit files present); installing a missing engine is the
# installer's job, the switch refuses instead. All or nothing: one role failing rolls back every role touched.
# The steps below are per role of the team where they name engines or units.
#
# The workspace (project files, memory, owner files) belongs to the agent user, who can write it at any time.
# Root therefore never writes, deletes or unpacks anything there and never trusts a path, name or link from it
# (Codex r1 C1/C2): the workspace snapshot and its manifests are made AS THE AGENT USER (runuser) and only their
# byte streams land in root's own backup dir. A workspace change during the switch is the agent's own work: it
# is kept and reported, never rolled back (H3). Putting the snapshot back is an owner's decision, done as the
# agent user:  runuser -u <agent> -- tar -xzf - -C <agent home> < <backup>/files.tgz
#
# Order (nothing changes before step 6):
#   1. one state lock shared with --update, --update-rollback and the licence write of install.sh (M2);
#   2. every role's enablement is a confirmed answer of systemctl (Codex team r1 H1); as soon as the team is known no
#      engine of it may carry the installer's not-ready marker, and a tagged second-engine unit needs its ready stamp
#      (Codex team r3 H3, r4 H-R4-2: rc 4, before any other check of the team), no unit of the team may be
#      state=incomplete in the installer's stored dual-engine.status and no TEAM-preparation state (team-preparing)
#      may be there (Codex team r5 H-R5-1: rc 4, every not-ready engine named); both engine unit files of
#      every role of the team exist (M1), then: the requested mode differs from the current one, or "already in
#      that mode" only when the whole team runs there (H2);
#   3. tariff: the receipt in AZV_LICENSE_DIR (guard.conf) must carry the activation server's signature, the key
#      of this installation (key.sha256 written with it), this server, an unedited tariff file and a tariff that
#      covers `mode-switch` (lib/azv-receipt.py, FEATURES); an interrupted licence write is finished first;
#   4. (both engine units of every role checked in 2);
#   5. backup into STATE/backups/<ts>/ (root's, 0700): the mode file, both unit files, their enabled/active
#      states; every step is checked and the backup is complete or the run stops here (H1); refused here too: a
#      target that already runs, both engines enabled for autostart (Codex r4 H-R4-1), a mode file that is not a
#      regular file (M-R4-1);
#   6. stop the current engine; snapshot the workspace while its engine is stopped (files.tgz + manifest-before,
#      both made by the agent user);
#   7. disable the current engine, enable + start the target, write the mode file, check the target is active,
#      then the whole team: every role's target enabled + active, its other engine disabled + stopped (H2);
#      manifest-after says whether the workspace changed (reported, not a failure);
#   8. any failure in 6-7: the target is stopped/disabled, the previous engine's states and the mode file come
#      back from the backup, and both units are read again: a unit that is not as saved = rc 6 (H2).
#
# Exit codes: 0 done (or already in that mode); 2 usage / lock busy; 3 tariff refused; 4 target engine not
#             installed; 5 failed (backup or switch) and rolled back; 6 failed and the rollback did not finish
#             (or an earlier switch did not finish: see below).
# Unfinished switch (Codex r3 H-R3-1): from the moment the first engine is touched until the attempt ends with
# rc 0 or a confirmed rollback (rc 5), STATE/switch-unfinished exists (it names the backup). A run killed half way
# or a rollback that did not finish leaves it. While it is there this switch refuses to run and install.sh
# (azv_mode_guard) refuses activation, --update, --update-rollback and every install path: both engines may be
# up. The owner restores by hand (exactly one engine enabled and running, the other disabled and stopped), then
# runs `agent-mode-switch.sh resolved`: it checks exactly that against systemctl, writes the mode file of the
# engine that runs and only then removes the marker. The marker of a team switch reads `backup <dir> team-v2 <sha256
# of the role list>`: then the backup's role list must be there, name each role once, match the backup's role-* dirs
# and that checksum, else the marker stays (Codex team r1 H3, r2 H3; a team-v1 marker has no checksum, the rest holds).
# GPT-only server (no Claude unit file of any role, install.sh --profile gpt-only): `mode gpt` answers "already" (rc 0)
# when the GPT engines run and the absent Claude units are confirmed down; `mode claude` is refused (rc 4).
# The LAST output line is always the result and names the backup dir when there is one (M6).
# Supported unit states (both engines): enabled, enabled-runtime, disabled; anything else (masked, static, linked,
# ...) is refused before anything changes, because the rollback could not put it back exactly (Codex r2 H-R2-3).
# Test mode: NEUROOTDEL_RR_TEST=1 re-roots every system path under NEUROOTDEL_RR_ROOT, systemctl = NEUROOTDEL_RR_SYSTEMCTL
# (the same variables as agents-root-requests.sh); the agent user is the caller, so no runuser, unless
# NEUROOTDEL_RR_RUNUSER names a stand-in that is then called exactly like runuser (-u <user> -- <cmd...>).
set -euo pipefail
umask 027

LIB="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
CONF="${NEUROOTDEL_GUARD_CONF:-$LIB/guard.conf}"
[[ -f "$CONF" ]] || { echo "missing: $CONF" >&2; exit 2; }
ROOT=""
SYSTEMCTL=/usr/bin/systemctl
TEST_MODE=0
if [[ "${NEUROOTDEL_RR_TEST:-0}" == "1" ]]; then
    TEST_MODE=1
    ROOT="${NEUROOTDEL_RR_ROOT:?NEUROOTDEL_RR_ROOT required in test mode}"
    [[ "$ROOT" == /tmp/* || "$ROOT" == /home/* ]] || { echo "bad NEUROOTDEL_RR_ROOT" >&2; exit 2; }
    SYSTEMCTL="${NEUROOTDEL_RR_SYSTEMCTL:?}"
else
    [[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 2; }
    [[ "$(stat -c '%U' -- "$CONF")" == root && ! -L "$CONF" ]] || { echo "refused: $CONF is not root's" >&2; exit 2; }
    (( (8#$(stat -c '%a' -- "$CONF") & 8#022) == 0 )) || { echo "refused: $CONF is group/world writable" >&2; exit 2; }
fi
# shellcheck disable=SC1090
. "$CONF"
U="${AGENT_USER:?AGENT_USER missing in guard.conf}"
[[ "$U" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { echo "bad AGENT_USER" >&2; exit 2; }
[[ "${AGENT_HOME:-}" =~ ^/[A-Za-z0-9._/-]+$ ]] || { echo "bad AGENT_HOME" >&2; exit 2; }
LICENSE_DIR="${AZV_LICENSE_DIR:-}"
[[ "$LICENSE_DIR" =~ ^/[A-Za-z0-9._/-]+$ ]] || LICENSE_DIR="/var/lib/neurootdel/license"

readonly STATE="$ROOT/var/lib/${U}-mode"
readonly MODE_FILE="$STATE/mode"
readonly UNFINISHED="$STATE/switch-unfinished"   # read by install.sh azv_mode_guard too (H-R3-1)
# Codex team r3 H3: install.sh keeps a root-owned marker <dir>/<unit> for every second engine whose inputs are
# incomplete (it may keep the unit of an engine that runs); no switch while one of the team's engines has one
readonly NOT_READY_DIR="$STATE/engine-not-ready"
# Codex team r4 H-R4-2: the positive side. Every second-engine unit install.sh writes starts with READY_TAG; such a
# unit counts as ready only with the installer's stamp READY_DIR/<unit> (written once the engine is complete,
# removed before it is prepared again), so a marker that could not be written leaves no switchable pair
readonly READY_DIR="$STATE/engine-ready"
readonly READY_TAG='# neurootdel-ready-stamp: required'
# Codex team r5 H-R5-1: two more layers, so an installer that stopped or failed half way (a marker it could not write,
# a stamp it could not remove) never leaves a switchable pair:
#   TEAM_PREP  install.sh writes it BEFORE it changes any engine (state=preparing, one unit=<u> line per second engine
#              of the run) and removes it only when every enabled role ended complete; a run that ends with
#              incomplete roles rewrites it (state=incomplete), an update rollback that made an engine look more
#              ready than the update left it writes state=rollback. While it is there no switch runs (rc 4, units named).
#   DE_STATUS  the installer's per-role result (dual-engine.status in INSTALL_STATE_ROOT, the dir of the licence dir:
#              another dir than STATE): a unit of the team whose stored line says state=incomplete is not ready.
readonly TEAM_PREP="$STATE/team-preparing"
readonly UNIT_DIR="$ROOT/etc/systemd/system"
readonly MACHINE_ID="$ROOT/etc/machine-id"
readonly LIC="$ROOT$LICENSE_DIR"
# the same file install.sh locks (azv_state_lock): dirname of the licence dir + /state.lock
readonly SHARED_LOCK="$(dirname -- "$LIC")/state.lock"
# install.sh INSTALL_STATE_ROOT/dual-engine.status (the licence dir is INSTALL_STATE_ROOT/license)
readonly DE_STATUS="$(dirname -- "$LIC")/dual-engine.status"
readonly HOME_R="$ROOT$AGENT_HOME"
# The workspace, relative to the agent home: the agents' work, the GPT engine's notes and the memory of EVERY role
# of the team on both engines (#2068 item 64: the backup held only ~/.hermes/memories, 1 role of 5). The paths are
# the installer's (install.sh):
#   Claude auto memory = <config dir>/projects/<slug of the session's git root>/memory, slug = every char outside
#   [A-Za-z0-9] -> '-' (install_team_refs). Git root of a channel role = its plugin clone
#   ~/.claude-lab/<role>/.claude/dashi-plugin-claude-code; config dir ~/.claude, the Auditor's own ~/.claude-auditor
#   (role_claude_dir); Richard's claude-code-telegram runs in APPROVED_DIRECTORY = the agent home (richard.env).
#   Hermes memory = <HERMES_HOME>/memories: ~/.hermes-gpt, -coder, -richard, -lead (role_hermes_home, lead_hermes_home),
#   ~/.hermes is the Auditor's (auditor_hermes_home).
claude_mem() { printf '%s/projects/%s/memory' "$1" "$(printf '%s' "$2" | sed 's/[^A-Za-z0-9]/-/g')"; }
plugin_root() { printf '%s/.claude-lab/%s/.claude/dashi-plugin-claude-code' "$AGENT_HOME" "$1"; }
WORKSPACE=(.claude-lab projects .hermes/memories .hermes/SOUL.md
    "$(claude_mem .claude "$(plugin_root jarvis)")" .hermes-gpt/memories
    "$(claude_mem .claude "$(plugin_root coder)")" .hermes-coder/memories
    "$(claude_mem .claude "$AGENT_HOME")" .hermes-richard/memories
    "$(claude_mem .claude-auditor "$(plugin_root auditor)")"
    "$(claude_mem .claude "$(plugin_root lead)")" .hermes-lead/memories)
declare -A UNIT=([claude]=channel-jarvis [gpt]=hermes-gpt)
readonly KEEP_BACKUPS=3
# Team switch (#2068 stages 3-4, reviewer decision): one `mode <gpt|claude>` moves EVERY enabled role together.
# Per role: the unit of its Claude engine and of its GPT (Hermes) engine. jarvis = the main agent (always part of
# the switch, the mode file is its record); coder, richard, auditor take part when one of their engine units is
# installed AND enabled for autostart (a role installed but disabled, e.g. Richard without a token, is reported and
# not touched). An enabled role must have BOTH engine units installed, in both directions: a role that could go one
# way only would leave no way back. The variant names below are what the installer must install; today it installs
# channel-coder, claude-richard and hermes-auditor only (see docs/tariffs-and-mode-switch.md).
readonly ROLES=(jarvis coder richard auditor lead)
declare -A CLAUDE_UNIT=([jarvis]=channel-jarvis [coder]=channel-coder [richard]=claude-richard [auditor]=claude-auditor [lead]=claude-lead)
declare -A GPT_UNIT=([jarvis]=hermes-gpt [coder]=hermes-coder [richard]=hermes-richard [auditor]=hermes-auditor [lead]=hermes-lead)
# set_role <role> -- UNIT names that role's engines: every unit function below works on UNIT
set_role() { UNIT[claude]="${CLAUDE_UNIT[$1]}"; UNIT[gpt]="${GPT_UNIT[$1]}"; }
# MAIN -- the main agent of this install: the role whose engine the mode file records, always part of the team,
# switched first. jarvis on every install, unless the installer recorded a TEAM role selection without it (guard.conf
# TEAM_ROLES, install.sh --roles, #2068 decision 2: e.g. lead,richard); then the first selected role in the order
# lead, coder, auditor, richard. An unknown role name in TEAM_ROLES stops the switch (nothing changed).
MAIN=jarvis
if [[ -n "${TEAM_ROLES:-}" ]]; then
    [[ "$TEAM_ROLES" =~ ^[a-z]+(,[a-z]+)*$ ]] || { echo "bad TEAM_ROLES in $CONF" >&2; exit 2; }
    for _r in ${TEAM_ROLES//,/ }; do
        [[ -n "${CLAUDE_UNIT[$_r]:-}" ]] || { echo "bad TEAM_ROLES in $CONF: unknown role $_r" >&2; exit 2; }
    done
    if [[ ",$TEAM_ROLES," != *,jarvis,* ]]; then
        for _r in lead coder auditor richard; do
            if [[ ",$TEAM_ROLES," == *",$_r,"* ]]; then MAIN=$_r; break; fi
        done
    fi
    unset _r
fi
readonly MAIN
set_role "$MAIN"
# needs_ready_stamp <unit> -- rc 0 when its unit file carries READY_TAG on a line of its own (H-R4-2); rc 1 when it
# has no tag, there is no unit file (refused later as not installed) or it cannot be read: an unreadable unit file
# cannot be backed up either, and step 5 refuses the switch then (Codex r1 H1: "backup failed", nothing changed)
needs_ready_stamp() {
    local f="$UNIT_DIR/$1.service"
    [[ -f "$f" ]] || return 1
    grep -qxF -- "$READY_TAG" "$f" 2>/dev/null
}
# prep_refusal -- rc 0 + PREP_MSG when the installer's TEAM preparation is not finished (TEAM_PREP there, H-R5-1).
# Only a regular file is read (a FIFO would block); its state and units are taken only in their own format. Anything
# else in that place (a dir, a link, an unreadable file) refuses too: the installer never writes such a thing.
PREP_MSG=""
prep_refusal() {
    local st="" units="" l
    PREP_MSG=""
    [[ -e "$TEAM_PREP" || -L "$TEAM_PREP" ]] || return 1
    if [[ -f "$TEAM_PREP" && ! -L "$TEAM_PREP" && -r "$TEAM_PREP" ]]; then
        while IFS= read -r l; do
            if [[ "$l" =~ ^state=([a-z-]{1,20})$ ]]; then st="${BASH_REMATCH[1]}"
            elif [[ "$l" =~ ^unit=([A-Za-z0-9._@-]{1,64})$ ]]; then units+="${BASH_REMATCH[1]} "; fi
        done < <(head -n 40 -- "$TEAM_PREP" 2>/dev/null)
    fi
    units="${units% }"
    PREP_MSG="mode switch refused: the installer's TEAM preparation is not finished (state=${st:-unknown}; engines: ${units:-every second engine, the list is not readable}; see $TEAM_PREP and dual-engine.status); fix what it names and re-run the installer; nothing changed"
}
# status_incomplete <unit> -- rc 0 when the installer's stored result (DE_STATUS) says that unit is incomplete. No
# file = nothing stored (no TEAM install yet, an older installer). Something there that is not a regular readable
# file counts as incomplete for every unit (fail closed).
status_incomplete() {
    [[ -e "$DE_STATUS" || -L "$DE_STATUS" ]] || return 1
    [[ -f "$DE_STATUS" && ! -L "$DE_STATUS" && -r "$DE_STATUS" ]] || return 0
    grep -qE "^role=[a-z]+ unit=$1 state=incomplete( |\$)" -- "$DE_STATUS" 2>/dev/null
}
# claude_login_ok -- #2068 H1: on an install with a TEAM role selection (guard.conf TEAM_ROLES) the installer may have
# put the team on GPT because the server had no Claude login (install.sh _team_gpt_start); its Claude engines are
# installed but cannot start then. rc 0 when every role of TEAM has a Claude login: its config dir (~/.claude, the
# Auditor's ~/.claude-auditor) holds .credentials.json with claudeAiOauth.accessToken and refreshToken (the format
# install.sh _claude_logged_in_at checks), or the closed token file ~/.secrets/claude-oauth.env carries
# CLAUDE_CODE_OAUTH_TOKEN and the role's Claude unit names it (install.sh _unit_add_envfile). Read as the agent user,
# rc only: no token value is printed.
CLAUDE_CREDS_PY='import json, os, stat, sys
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    with os.fdopen(fd, "rb") as fh:
        if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
            sys.exit(1)
        d = json.loads(fh.read(1 << 20).decode("utf-8"))
except Exception:
    sys.exit(1)
o = d.get("claudeAiOauth") if isinstance(d, dict) else None
ok = isinstance(o, dict) and all(isinstance(o.get(k), str) and o.get(k).strip() for k in ("accessToken", "refreshToken"))
sys.exit(0 if ok else 1)'
claude_login_ok() {
    local r d tok=0 tf="$HOME_R/.secrets/claude-oauth.env"
    if [[ -f "$tf" && ! -L "$tf" ]] \
            && as_agent grep -qE '^[[:space:]]*CLAUDE_CODE_OAUTH_TOKEN[[:space:]]*=[[:space:]]*[^[:space:]]' -- "$tf" 2>/dev/null; then
        tok=1
    fi
    for r in "${TEAM[@]}"; do
        d="$HOME_R/.claude"; [[ "$r" == auditor ]] && d="$HOME_R/.claude-auditor"
        as_agent python3 -I -c "$CLAUDE_CREDS_PY" "$d/.credentials.json" >/dev/null 2>&1 && continue
        (( tok )) && grep -q '^Environment=NEUROOTDEL_CLAUDE_TOKEN_FILE=' -- "$UNIT_DIR/${CLAUDE_UNIT[$r]}.service" 2>/dev/null && continue
        return 1
    done
    return 0
}
# rdir <backup dir> <role> -- where a role's part of the backup lives (the main agent's stays at the top, as before)
rdir() { if [[ "$2" == "$MAIN" ]]; then printf '%s' "$1"; else printf '%s/role-%s' "$1" "$2"; fi; }

say() { printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }
# one_line <text...> -- CR/LF of embedded errors (systemctl, tar) folded: the result must stay ONE line (M-R2-5)
one_line() { local s="$*"; s="${s//$'\r'/ }"; printf '%s' "${s//$'\n'/ | }"; }
fail() { local rc=$1; shift; say "$(one_line "$*")" >&2; exit "$rc"; }

# as_agent <cmd...> -- run as the agent user (never as root on the agent's tree); stdin/stdout pass through.
as_agent() {
    local ru=""
    if (( TEST_MODE )); then
        ru="${NEUROOTDEL_RR_RUNUSER:-}"
        [[ -n "$ru" ]] || { "$@"; return; }
    else
        for ru in /usr/sbin/runuser /sbin/runuser; do [[ -x "$ru" ]] && break; done
        [[ -x "$ru" ]] || { warn "runuser not found"; return 1; }
    fi
    "$ru" -u "$U" -- "$@" 8>&-   # the agent's processes never inherit root's lock fd
}

current_mode() {
    local m=""
    [[ -f "$MODE_FILE" ]] && m="$(head -n1 -- "$MODE_FILE")"
    case "$m" in
        claude|gpt) say "$m" ;;
        *) # no record yet: the engine that is enabled decides, Claude when neither says
           if [[ "$("$SYSTEMCTL" is-enabled "${UNIT[gpt]}" 2>/dev/null || true)" == enabled \
                 && "$("$SYSTEMCTL" is-enabled "${UNIT[claude]}" 2>/dev/null || true)" != enabled ]]; then say gpt; else say claude; fi ;;
    esac
}

machine_hash() {
    local mid
    [[ -r "$MACHINE_ID" ]] || return 1
    mid="$(tr -d '[:space:]' < "$MACHINE_ID")"
    [[ -n "$mid" ]] || return 1
    printf '%s%s' "$mid" "agent-za-vecher-v1" | sha256sum | cut -d' ' -f1
}

# tariff_ok -- 0 = the receipt allows the switch (TARIFF_INFO = its summary); else TARIFF_ERR says why (M5: the
# reason travels in a variable into the one result line, never lost in a command substitution).
TARIFF_ERR=""; TARIFF_INFO=""
tariff_ok() {
    local mh out rc=0 keysha=""
    mh="$(machine_hash)" || { TARIFF_ERR="no machine-id: the receipt cannot be checked"; return 1; }
    if [[ -d "$LIC" ]]; then
        out="$(python3 "$LIB/azv-receipt.py" recover --dir "$LIC" 2>&1)" \
            || { TARIFF_ERR="tariff refused (rc 3): ${out##*azv-receipt: }"; return 1; }
    fi
    if [[ -e "$LIC/receipt.json" ]]; then
        # M4: the receipt must be the one of the key this server was activated with
        keysha="$(head -c 65 -- "$LIC/key.sha256" 2>/dev/null | tr -d '[:space:]')" || keysha=""
        [[ "$keysha" =~ ^[0-9a-f]{64}$ ]] \
            || { TARIFF_ERR="tariff refused (rc 3): the receipt is not bound to the key of this installation (no key.sha256), activate again with the installer"; return 1; }
    fi
    out="$(python3 "$LIB/azv-receipt.py" verify --receipt "$LIC/receipt.json" --pubkey "$LIB/azv-receipt.pub" \
        --server-id "$mh" --tariff-file "$LIC/tariff" --key-sha "${keysha:-0}" --need mode-switch 2>&1)" || rc=$?
    if (( rc != 0 )); then TARIFF_ERR="tariff refused (rc $rc): ${out##*azv-receipt: }"; return 1; fi
    TARIFF_INFO="$out"
}

# unit_state <unit> -> "enabled active" as systemctl says; an answer systemctl cannot give = error, never a guess.
unit_state() {
    local en act
    en="$("$SYSTEMCTL" is-enabled "$1" 2>/dev/null || true)"
    act="$("$SYSTEMCTL" is-active "$1" 2>/dev/null || true)"
    case "$en" in
        enabled|enabled-runtime|disabled) ;;
        static|masked|masked-runtime|indirect|linked|linked-runtime|alias|generated|transient)
           warn "systemctl is-enabled $1: $en is not a state this switch can restore exactly"; return 1 ;;
        *) warn "systemctl is-enabled $1: no usable answer (${en:-empty})"; return 1 ;;
    esac
    case "$act" in
        active|reloading|inactive|failed|activating|deactivating|maintenance|refreshing) ;;
        *) warn "systemctl is-active $1: no usable answer (${act:-empty})"; return 1 ;;
    esac
    printf '%s %s\n' "$en" "$act"
}

# backup_role <dir> <role> <from> -- one role's part of the backup (unit states, unit files, from) into
# rdir <dir> <role>; every step checked, rc 1 + BACKUP_ERR on the first missing piece.
backup_role() {
    local d m st
    d="$(rdir "$1" "$2")"
    if [[ "$d" != "$1" ]]; then install -d -m 0700 -- "$d" || { BACKUP_ERR="cannot create $d"; return 1; }; fi
    set_role "$2"
    for m in claude gpt; do
        st="$(unit_state "${UNIT[$m]}" 2>"$d/state-err")" \
            || { BACKUP_ERR="state of ${UNIT[$m]}: $(head -c 200 -- "$d/state-err" 2>/dev/null || echo unknown)"; return 1; }
        printf '%s\n' "$st" > "$d/state-$m" || { BACKUP_ERR="cannot write $d/state-$m"; return 1; }
        if [[ -f "$UNIT_DIR/${UNIT[$m]}.service" ]]; then
            cp -p -- "$UNIT_DIR/${UNIT[$m]}.service" "$d/${UNIT[$m]}.service" \
                && cmp -s -- "$UNIT_DIR/${UNIT[$m]}.service" "$d/${UNIT[$m]}.service" \
                || { BACKUP_ERR="copy of ${UNIT[$m]}.service failed"; return 1; }
        fi
    done
    printf '%s\n' "$3" > "$d/from" && [[ "$(cat -- "$d/from")" == "$3" ]] \
        || { BACKUP_ERR="cannot write $d/from"; return 1; }
    # complete or nothing: both states readable back
    for m in claude gpt; do
        [[ -s "$d/state-$m" ]] || { BACKUP_ERR="state-$m of $2 missing"; return 1; }
    done
}

# backup_state <from> -- root's part of the backup (mode file; per role of the team: unit files, unit states)
# into a new BACKUP_DIR. Every step is checked (the function runs in a condition, so errexit does not); a missing
# piece = rc 1 and the half backup is removed, nothing else changed yet.
BACKUP_DIR=""; BACKUP_ERR=""
backup_state() {
    local dir r
    BACKUP_DIR=""
    install -d -m 0700 -- "$STATE/backups" || { BACKUP_ERR="cannot create $STATE/backups"; return 1; }
    # nanoseconds in the name: the name order is the creation order, also within one second (prune, M-R2-6)
    dir="$(mktemp -d "$STATE/backups/$(date -u +%Y%m%d-%H%M%S-%N)-XXXX")" || dir=""
    [[ -n "$dir" && "$dir" == "$STATE/backups/"* && -d "$dir" && ! -L "$dir" ]] \
        || { BACKUP_ERR="mktemp in $STATE/backups failed"; return 1; }
    BACKUP_DIR="$dir"
    chmod 0700 -- "$dir" || { BACKUP_ERR="chmod $dir failed"; return 1; }
    for r in "${TEAM[@]}"; do backup_role "$dir" "$r" "${CUR[$r]}" || return 1; done
    set_role "$MAIN"
    if [[ -f "$MODE_FILE" ]]; then
        cp -p -- "$MODE_FILE" "$dir/mode" && cmp -s -- "$MODE_FILE" "$dir/mode" \
            || { BACKUP_ERR="copy of the mode file failed"; return 1; }
    fi
    # read back: `resolved` keeps the lock without this list (Codex team r1 H3)
    printf '%s\n' "${TEAM[@]}" > "$dir/roles" && [[ "$(cat -- "$dir/roles")" == "$(printf '%s\n' "${TEAM[@]}")" ]] \
        || { BACKUP_ERR="cannot write $dir/roles"; return 1; }
    # until this attempt ends with rc 0 or 5 the backup is the only record of the state before it (a run killed
    # half way leaves this marker): prune never removes it (M-R2-6)
    : > "$dir/in-progress" || { BACKUP_ERR="cannot write $dir/in-progress"; return 1; }
}

# ws_rel -- the workspace entries that exist (relative to the agent home), checked by the agent user; a failed
# write of the list is a failure (H-R2-2), and only names of WORKSPACE are taken back from it (ws_entries).
ws_rel() {
    as_agent bash -c 'cd -- "$1" || exit 1; shift; for p; do if [[ -e "$p" || -L "$p" ]]; then printf "%s\0" "$p" || exit 1; fi; done' \
        _ "$HOME_R" "${WORKSPACE[@]}"
}
# ws_entries <file> -- REL = the entries of a ws_rel list; a name that is not in WORKSPACE = rc 1
REL=()
ws_entries() {
    local p w ok
    REL=()
    mapfile -d '' -t REL < "$1" || return 1
    for p in "${REL[@]}"; do
        ok=0; for w in "${WORKSPACE[@]}"; do [[ "$p" == "$w" ]] && ok=1; done
        (( ok )) || return 1
    done
}

# ws_manifest -- sha256 + mode of every file, mode of every dir, target of every link; made by the agent user,
# only the text lands in root's file. Used to REPORT a change, never to delete or restore anything.
ws_manifest() {
    as_agent bash -c 'set -o pipefail; cd -- "$1" || exit 1; shift; (( $# )) || exit 0
        find "$@" \( -type f -printf "f %m %p " -exec sha256sum {} \; \) -o \( -type l -printf "l %p -> %l\n" \) \
            -o \( -type d -printf "d %m %p\n" \) | sed "s/  -\$//" | LC_ALL=C sort' _ "$HOME_R" "$@"
}

# snapshot_ok <tgz> <entries...> -- the archive reads back as a whole (gzip + tar listing; root only lists it,
# never unpacks it) and holds every listed workspace entry.
snapshot_ok() {
    local tgz=$1 p list; shift
    [[ -f "$tgz" && ! -L "$tgz" && -s "$tgz" ]] || return 1
    list="$(tar -tzf "$tgz" 2>/dev/null)" || return 1
    for p; do grep -qxF -e "$p" -e "$p/" <<<"$list" || return 1; done
}

# ws_snapshot <dir> -- files.tgz + manifest-before of the workspace, both as the agent user (relative paths,
# no -P: whoever restores it does so inside the agent home, as the agent). H-R2-2: root opens the output files
# first (a redirection failure is caught as such, never mistaken for an exit code of tar), and the archive is
# accepted only when it reads back complete after tar rc 0, or rc 1 whose only complaint is a file that changed
# while read. A runuser that fails before tar runs, an empty or broken archive = no snapshot, no switch.
ws_snapshot() {
    local dir=$1 trc=0 line
    # through a file, not a process substitution: a failing ws_rel (no runuser, home unreadable) must count
    ws_rel > "$dir/ws-entries" || { warn "workspace entries could not be listed as $U"; return 1; }
    ws_entries "$dir/ws-entries" || { warn "workspace entry list unreadable or not the workspace"; return 1; }
    # M-R3-2: manifest-before exists only when complete (written aside, renamed on success), and the archive
    # counts as a snapshot only once snapshot_ok passed (marker snapshot-ok; snapshot-empty: nothing to archive)
    ws_manifest "${REL[@]}" > "$dir/manifest-before.part" && mv -f -- "$dir/manifest-before.part" "$dir/manifest-before" \
        || { warn "workspace manifest failed"; return 1; }
    if (( ${#REL[@]} == 0 )); then
        : > "$dir/snapshot-empty" || { warn "cannot write $dir/snapshot-empty"; return 1; }
        return 0
    fi
    if ! exec 5>"$dir/files.tgz" 6>"$dir/tar.err"; then
        exec 5>&- 6>&-
        warn "workspace snapshot failed: cannot open $dir/files.tgz for writing"; return 1
    fi
    # LC_ALL=C: the "file changed as we read it" check below reads tar's own (untranslated) words
    as_agent env LC_ALL=C tar -C "$HOME_R" -czf - --numeric-owner -- "${REL[@]}" >&5 2>&6 5>&- 6>&- || trc=$?
    exec 5>&- 6>&-
    if (( trc == 1 )); then
        # rc 1 counts only as GNU tar's "file changed as we read it" (the agent's other processes keep writing)
        [[ -s "$dir/tar.err" ]] || { warn "workspace snapshot failed: rc 1 and not a word from tar (runuser?)"; return 1; }
        while IFS= read -r line; do
            [[ -z "$line" || "$line" == *": file changed as we read it" ]] \
                || { warn "workspace snapshot failed: $(head -c 300 -- "$dir/tar.err")"; return 1; }
        done < "$dir/tar.err"
        warn "workspace snapshot: some files changed while read (kept as they are)"
    elif (( trc != 0 )); then warn "workspace snapshot failed (rc $trc): $(head -c 300 -- "$dir/tar.err")"; return 1; fi
    snapshot_ok "$dir/files.tgz" "${REL[@]}" \
        || { warn "workspace snapshot failed: $dir/files.tgz does not read back complete"; return 1; }
    : > "$dir/snapshot-ok" || { warn "cannot write $dir/snapshot-ok"; return 1; }
}

# ws_report <dir> -- WS_REPORT: whether the workspace changed since the snapshot. The entries are listed AGAIN,
# so one the new engine created (e.g. projects/) counts too (M-R2-4); the same words after a done switch and
# after a rollback. Reported only, never acted on.
WS_REPORT=""
ws_report() {
    local dir=$1 n snap
    if [[ ! -f "$dir/manifest-before" ]]; then
        WS_REPORT="workspace not read (the switch stopped before a complete manifest of it)"; return 0
    fi
    # M-R3-2: a restore is offered only for an archive that passed snapshot_ok
    if [[ -e "$dir/snapshot-ok" ]]; then snap="the before snapshot is in the backup"
    elif [[ -e "$dir/snapshot-empty" ]]; then snap="the workspace was empty before, there is no snapshot to restore"
    else snap="NO usable snapshot of before (the snapshot failed), nothing to restore from"; fi
    n="$(wc -l < "$dir/manifest-before")"
    if ! ws_rel > "$dir/ws-entries-after" || ! ws_entries "$dir/ws-entries-after" \
            || ! ws_manifest "${REL[@]}" > "$dir/manifest-after"; then
        WS_REPORT="workspace not re-read after the switch; $snap"; return 0
    fi
    if cmp -s -- "$dir/manifest-before" "$dir/manifest-after"; then
        WS_REPORT="workspace unchanged ($n entries)"
    else
        n="$( { diff -- "$dir/manifest-before" "$dir/manifest-after" || true; } | grep -c '^[<>]' || true)"
        WS_REPORT="workspace changed by the agent since the switch started ($n manifest lines differ), kept as is; $snap"
    fi
}

ROLLBACK_ERR=(); TOUCHED=()
rb_err() { ROLLBACK_ERR+=("$(one_line "$*")"); }
# sysctl_do <verb> <unit> -- one systemctl call of the rollback; its error (as one line) goes into ROLLBACK_ERR
sysctl_do() { local out; out="$("$SYSTEMCTL" "$@" 2>&1)" || rb_err "$1 $2: ${out:-failed}"; }
# set_enabled <unit> <enabled|enabled-runtime|disabled> -- exactly that enablement: persistent links (/etc) and
# runtime links (/run) both as saved; used by the switch and by the rollback (H-R2-3).
set_enabled() {
    case "$2" in
        enabled) "$SYSTEMCTL" enable "$1" ;;
        enabled-runtime) "$SYSTEMCTL" disable "$1" && "$SYSTEMCTL" enable --runtime "$1" ;;
        disabled) "$SYSTEMCTL" disable "$1" && "$SYSTEMCTL" disable --runtime "$1" ;;
        *) echo "unsupported state $2" >&2; return 1 ;;
    esac
}
restore_unit() {   # <unit> <saved "enabled active"> [start allowed: 1|0]
    local en act out
    read -r en act <<<"$2"
    if [[ "${3:-1}" != 1 ]]; then
        # H-R3-1: the other engine may still run or start at boot: this one stays disabled and stopped, so neither
        # now nor after a reboot do two engines answer one bot
        out="$(set_enabled "$1" disabled 2>&1)" || rb_err "keep $1 disabled: ${out:-failed}"
        sysctl_do stop "$1"
        rb_err "$1 left disabled and stopped (see above), restore by hand"
        return 0
    fi
    out="$(set_enabled "$1" "$en" 2>&1)" || rb_err "restore $en of $1: ${out:-failed}"
    if running "$act"; then sysctl_do start "$1"; else sysctl_do stop "$1"; fi
}

# mode_file_is <mode> -- MODE_FILE is a regular file (not a link, not a directory) whose first line is <mode>
mode_file_is() { [[ -f "$MODE_FILE" && ! -L "$MODE_FILE" && "$(head -n1 -- "$MODE_FILE" 2>/dev/null)" == "$1" ]]; }
# publish_mode <mode> -- write MODE_FILE aside and rename it over; -T: a directory at MODE_FILE is an error, never
# a place to move the file into (Codex r4 M-R4-1); then read back
publish_mode() {
    printf '%s\n' "$1" > "$MODE_FILE.new" && mv -fT -- "$MODE_FILE.new" "$MODE_FILE" && mode_file_is "$1"
}
same_bool() { [[ "$1" == "$2" ]]; }
# running <is-active answer> -- the unit runs or is on its way (a slow notify start, an auto-restart, a reload)
running() { case "$1" in active|activating|reloading|refreshing) return 0 ;; esac; return 1; }
b() { if "$@"; then echo 1; else echo 0; fi; }

# rollback_units <role backup dir> <to> -- one role's engine units back to the saved states (UNIT = that role's,
# set_role first); errors go into ROLLBACK_ERR, which the caller does not clear (the team rollback collects all).
rollback_units() {
    local dir=$1 to=$2 from m saved fsaved fen now sen sact nen nact out tact ten start_ok=1
    from="$(cat -- "$dir/from")" || { rb_err "cannot read $dir/from"; return 1; }
    sysctl_do stop "${UNIT[$to]}"
    saved=""
    if saved="$(cat -- "$dir/state-$to")"; then restore_unit "${UNIT[$to]}" "$saved"; else rb_err "cannot read state-$to"; fi
    sen=""; sact=""; read -r sen sact <<<"$saved" || true
    # H-R3-1: the previous engine is enabled and started again only once the target is confirmed down and, when
    # it was disabled before, confirmed disabled (main refuses a switch whose target already runs). A target that
    # may still run or start at boot (stop/disable failed, no answer, still deactivating) = the previous engine
    # stays disabled and stopped: two engines must never answer one bot; the run ends with rc 6.
    if ! running "$sact"; then
        tact="$("$SYSTEMCTL" is-active "${UNIT[$to]}" 2>/dev/null || true)"
        case "$tact" in
            inactive|failed) ;;
            *) start_ok=0
               rb_err "${UNIT[$to]} not confirmed stopped (${tact:-no answer}): ${UNIT[$from]} is not started next to it" ;;
        esac
    fi
    # Codex r4 H-R4-1: the final autostart states must be compatible whatever was saved. The previous engine gets
    # its enablement back only when the target is confirmed disabled now; a target that stays enabled (its saved
    # state, a failed disable, no answer) = the previous engine stays disabled and stopped, rc 6: never two
    # engines enabled for the next boot.
    fen=""; ten=""
    if fsaved="$(cat -- "$dir/state-$from")"; then
        read -r fen _ <<<"$fsaved" || true
        if [[ "$start_ok" == 1 && "$fen" != disabled ]]; then
            ten="$("$SYSTEMCTL" is-enabled "${UNIT[$to]}" 2>/dev/null || true)"
            [[ "$ten" == disabled ]] || { start_ok=0
                rb_err "${UNIT[$to]} not confirmed disabled (${ten:-no answer}): ${UNIT[$from]} is not enabled next to it"; }
        fi
        restore_unit "${UNIT[$from]}" "$fsaved" "$start_ok"
    else rb_err "cannot read state-$from"; fi
    # read both units again: whatever systemctl said above, the result counts (H2); the enablement must be
    # exactly the saved one, enabled-runtime is neither enabled nor disabled (H-R2-3)
    for m in "$to" "$from"; do
        saved="$(cat -- "$dir/state-$m" 2>/dev/null)" || continue
        read -r sen sact <<<"$saved"
        if ! now="$(unit_state "${UNIT[$m]}" 2>/dev/null)"; then rb_err "${UNIT[$m]}: state unknown after rollback"; continue; fi
        read -r nen nact <<<"$now"
        [[ "$sen" == "$nen" ]] || rb_err "${UNIT[$m]} is $nen, was $sen"
        # an engine that was up must be up again (active), not caught in a restart loop (activating)
        if [[ "$sact" == active ]]; then
            [[ "$nact" == active ]] || rb_err "${UNIT[$m]} is $nact, was $sact"
        else
            same_bool "$(b running "$sact")" "$(b running "$nact")" || rb_err "${UNIT[$m]} is $nact, was $sact"
        fi
    done
}

# rollback <backup dir> <to> -- units of every touched role (TOUCHED, last first) and the mode file; the workspace
# is the agent's and stays as it is. 0 = every role and the mode file are exactly as saved.
rollback() {
    local dir=$1 to=$2 i r
    ROLLBACK_ERR=()
    # -T: a directory at MODE_FILE is an error, never a place to copy into (Codex r4 M-R4-1)
    if [[ -f "$dir/mode" ]]; then cp -pT -- "$dir/mode" "$MODE_FILE" || rb_err "mode file not restored"
    else rm -f -- "$MODE_FILE" || rb_err "mode file not removed"; fi
    for (( i = ${#TOUCHED[@]} - 1; i >= 0; i-- )); do
        r="${TOUCHED[$i]}"; set_role "$r"
        rollback_units "$(rdir "$dir" "$r")" "$to"
    done
    set_role "$MAIN"
    # the mode file is exactly the saved one (a regular file with its bytes), or absent when there was none (M-R4-1)
    if [[ -f "$dir/mode" ]]; then
        mode_file_is "$(head -n1 -- "$dir/mode")" && cmp -s -- "$dir/mode" "$MODE_FILE" \
            || rb_err "$MODE_FILE is not the saved mode file"
    elif [[ -e "$MODE_FILE" || -L "$MODE_FILE" ]]; then rb_err "$MODE_FILE exists, there was none"; fi
    (( ${#ROLLBACK_ERR[@]} == 0 ))
}

# prune <current backup dir> -- after every finished attempt, done or rolled back (M-R2-6): at most KEEP_BACKUPS
# backups stay, newest first by name (= creation order, see backup_state). The current one always stays and
# counts; a backup whose rollback did not finish (marker rollback-unfinished) or whose attempt never ended (marker
# in-progress: the run was killed) is never removed: the owner needs it to restore by hand.
prune() {
    local keep=$1 d n=1 rc=0
    local -a all=()
    mapfile -t all < <(find "$STATE/backups" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | LC_ALL=C sort -r)
    for d in "${all[@]}"; do
        [[ -n "$d" ]] || continue
        [[ "$STATE/backups/$d" == "$keep" || -e "$STATE/backups/$d/rollback-unfinished" \
            || -e "$STATE/backups/$d/in-progress" ]] && continue
        n=$((n + 1))
        if (( n > KEEP_BACKUPS )); then rm -rf -- "${STATE:?}/backups/$d" || rc=1; fi
    done
    return "$rc"
}

# roles_sum <file> -- sha256 of a role list file (the marker of a team switch carries it, Codex team r2 H3)
roles_sum() { local h; h="$(sha256sum -- "$1" 2>/dev/null)" || return 1; printf '%s' "${h%% *}"; }

# rp <role> -- the prefix that names a role other than the main agent in a result line ("role coder: ")
rp() { [[ "$1" == "$MAIN" ]] || printf 'role %s: ' "$1"; }

# give_up <from> <to> <what failed> -- roll back every touched role and exit 5 (done) or 6 (not finished).
give_up() {
    local from=$1 to=$2 why=$3 e back=""
    rm -f -- "$MODE_FILE.new" 2>/dev/null || true
    (( ${#TEAM[@]} > 1 )) && back="; roles rolled back: ${TOUCHED[*]:-none}"
    if rollback "$BACKUP_DIR" "$to"; then
        ws_report "$BACKUP_DIR"
        rm -f -- "$BACKUP_DIR/in-progress" || warn "cannot clear $BACKUP_DIR/in-progress"
        rm -f -- "$UNFINISHED" || warn "cannot clear $UNFINISHED: install.sh stays blocked until it is removed"
        prune "$BACKUP_DIR" || warn "old backups not pruned"
        fail 5 "mode switch $from -> $to failed ($why), rolled back to $from${back}; $WS_REPORT (backup $BACKUP_DIR)"
    fi
    for e in "${ROLLBACK_ERR[@]}"; do warn "rollback: $e"; done
    : > "$BACKUP_DIR/rollback-unfinished" || warn "cannot mark $BACKUP_DIR as unfinished"
    # the switch-unfinished marker stays (H-R3-1): it names this backup and blocks install.sh until `resolved`
    prune "$BACKUP_DIR" || warn "old backups not pruned"
    fail 6 "mode switch $from -> $to failed ($why)${back} and the rollback did not finish (${#ROLLBACK_ERR[@]} problems: ${ROLLBACK_ERR[0]:0:120}), installer and switch blocked until agent-mode-switch.sh resolved: restore from $BACKUP_DIR by hand"
}

# is_on <is-enabled answer> -- enabled for autostart (persistent or runtime links)
is_on() { [[ "$1" == enabled || "$1" == enabled-runtime ]]; }

# plan_team -- TEAM = the roles a switch moves: the main agent always, every other role whose Claude or GPT unit
# is installed and enabled; SKIPPED = installed roles that are not enabled (reported, never touched); CUR[role] =
# the engine the role runs on now (main agent: current_mode; other roles: the enabled unit, "both" when both are).
# Reads systemctl only, changes nothing.
# units_engine <role> -- the engine the role's units say it is on: claude / gpt (exactly that one enabled), both,
# none (neither enabled). Reads systemctl only.
# Codex team r1 H1: an answer that is not a confirmed state is never read as "not enabled" (the role would be
# skipped and the rest of the team switched without it): on = enabled / enabled-runtime; off = disabled, or no unit
# file here; anything else (no answer, an error, masked, static, ...) = UE unknown, UE_ERR names the unit and answer.
# Sets UE / UE_ERR (no subshell, so the reason is kept); UNIT = the role's afterwards.
UE=""; UE_ERR=""
units_engine() {
    local m a
    local -A on=()
    set_role "$1"; UE_ERR=""
    for m in claude gpt; do
        a="$("$SYSTEMCTL" is-enabled "${UNIT[$m]}" 2>/dev/null || true)"; a="${a%%$'\n'*}"
        if is_on "$a"; then on[$m]=1
        elif [[ "$a" == disabled || ! -f "$UNIT_DIR/${UNIT[$m]}.service" ]]; then on[$m]=0
        else a="$(safe_val "$a")"; UE_ERR+="${UNIT[$m]} is-enabled: ${a:-no usable answer}; "; fi
    done
    if [[ -n "$UE_ERR" ]]; then UE=unknown; UE_ERR="${UE_ERR%; }"
    elif (( on[claude] && on[gpt] )); then UE=both
    elif (( on[claude] )); then UE=claude
    elif (( on[gpt] )); then UE=gpt
    else UE=none; fi
}
# PLAN_ERR -- roles other than the main agent whose enablement could not be read (H1): a switch refuses, `resolved`
# counts them (their unit_state fails), status shows them as UNKNOWN. The main agent is always in the team: its
# units are read by the backup (unit_state) and by team_check, which refuse such an answer themselves.
TEAM=(); SKIPPED=(); declare -A CUR=(); PLAN_ERR=""
plan_team() {
    local r
    TEAM=("$MAIN"); SKIPPED=(); CUR=(["$MAIN"]="$(current_mode)"); PLAN_ERR=""
    for r in "${ROLES[@]}"; do
        [[ "$r" == "$MAIN" ]] && continue
        set_role "$r"
        [[ -f "$UNIT_DIR/${UNIT[claude]}.service" || -f "$UNIT_DIR/${UNIT[gpt]}.service" ]] || continue
        units_engine "$r"
        if [[ "$UE" == none ]]; then SKIPPED+=("$r"); continue; fi
        [[ "$UE" == unknown ]] && PLAN_ERR+="role $r: $UE_ERR; "
        CUR[$r]="$UE"
        TEAM+=("$r")
    done
    set_role "$MAIN"
}

# team_check <engine> -- TEAM_ERR = what keeps the team from being exactly on <engine>: for every role of TEAM the
# <engine> unit enabled (or enabled-runtime) and active, the other one disabled and stopped (the invariant of
# `resolved`, Codex team r1 H2). Reads systemctl only. 0 = holds.
# Codex team r2 H2: a state of either engine that systemctl cannot confirm is a failure, whether or not its unit
# file is still there (systemd may keep a unit loaded after its file went). The one exception is GPT_ONLY (set by
# main, only for `mode gpt` on a server with no Claude unit file of any role): there the Claude units do not exist
# by design and count as off only when systemctl confirms them not running and not enabled (absent_off).
TEAM_ERR=""; GPT_ONLY=0
# absent_off <unit> -- a unit with no file here that systemd CONFIRMS down (Codex team r3 M4: an empty is-enabled
# answer may be an unknown unit or a failed query, so it is no confirmation). `systemctl show` must answer (rc 0):
# ActiveState inactive/failed and LoadState not-found (or loaded from elsewhere with UnitFileState disabled). An
# answer without LoadState (a systemctl that cannot `show`) falls back to the plain queries, strictly: is-active
# inactive/failed and is-enabled exactly disabled / not-found.
absent_off() {
    local out ls as fs en act
    [[ ! -e "$UNIT_DIR/$1.service" && ! -L "$UNIT_DIR/$1.service" ]] || return 1
    out="$("$SYSTEMCTL" show --property=LoadState,ActiveState,UnitFileState "$1" 2>/dev/null)" || return 1
    ls="$(sed -n 's/^LoadState=//p' <<<"$out" | head -n 1)"
    as="$(sed -n 's/^ActiveState=//p' <<<"$out" | head -n 1)"
    fs="$(sed -n 's/^UnitFileState=//p' <<<"$out" | head -n 1)"
    if [[ -n "$ls" ]]; then
        [[ "$as" == inactive || "$as" == failed ]] || return 1
        [[ ( "$ls" == not-found && ( -z "$fs" || "$fs" == disabled ) ) || ( "$ls" == loaded && "$fs" == disabled ) ]]
        return
    fi
    en="$("$SYSTEMCTL" is-enabled "$1" 2>/dev/null || true)"; en="${en%%$'\n'*}"
    act="$("$SYSTEMCTL" is-active "$1" 2>/dev/null || true)"; act="${act%%$'\n'*}"
    [[ "$act" == inactive || "$act" == failed ]] || return 1
    [[ "$en" == disabled || "$en" == not-found ]]
}
team_check() {
    local to=$1 o=claude r st en act
    [[ "$to" == claude ]] && o=gpt
    TEAM_ERR=""
    for r in "${TEAM[@]}"; do
        set_role "$r"
        if st="$(unit_state "${UNIT[$to]}" 2>/dev/null)"; then
            read -r en act <<<"$st"
            { is_on "$en" && [[ "$act" == active ]]; } || TEAM_ERR+="$(rp "$r")${UNIT[$to]} is $en/$act; "
        else TEAM_ERR+="$(rp "$r")${UNIT[$to]}: state unknown; "; fi
        if (( GPT_ONLY )) && [[ "$o" == claude ]]; then
            absent_off "${UNIT[$o]}" || TEAM_ERR+="$(rp "$r")${UNIT[$o]} (no unit file here) not confirmed stopped and disabled; "
        elif st="$(unit_state "${UNIT[$o]}" 2>/dev/null)"; then
            read -r en act <<<"$st"
            [[ "$en" == disabled && ( "$act" == inactive || "$act" == failed ) ]] \
                || TEAM_ERR+="$(rp "$r")${UNIT[$o]} is $en/$act; "
        else TEAM_ERR+="$(rp "$r")${UNIT[$o]}: state unknown; "; fi
    done
    set_role "$MAIN"
    TEAM_ERR="${TEAM_ERR%; }"
    [[ -z "$TEAM_ERR" ]]
}

# ---------- what each role actually runs: engine, unit, model (status) ----------

# safe_val <text> -- a model id / path fit for the one result line, else nothing
safe_val() { [[ "$1" =~ ^[A-Za-z0-9._:/@+-]{1,120}$ ]] && printf '%s' "$1"; return 0; }
# unit_values <unit> <key> -- the effective values of a list directive (ExecStart, EnvironmentFile, Environment),
# one per line, as systemd builds them: the unit file, then <unit>.service.d/*.conf in name order, each line appends
# and an empty assignment (`Key=`) clears everything before it (Codex team r1 M2). Root's own files under /etc/systemd.
unit_values() {
    local u=$1 k=$2 f line
    local -a vals=()
    for f in "$UNIT_DIR/$u.service" "$UNIT_DIR/$u.service.d"/*.conf; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ "$line" =~ ^[[:space:]]*${k}[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            line="${BASH_REMATCH[1]%"${BASH_REMATCH[1]##*[![:space:]]}"}"
            if [[ -z "$line" ]]; then vals=(); else vals+=("$line"); fi
        done < <(timeout 5 head -c 262144 -- "$f" 2>/dev/null)
    done
    (( ${#vals[@]} == 0 )) || printf '%s\n' "${vals[@]}"
}
# yaml_model -- model.default of a Hermes config.yaml on stdin ("model:" block with "default:", or "model: <id>")
yaml_model() {
    awk '/^model:[[:space:]]*(#.*)?$/ { m = 1; next }
         m && /^[^[:space:]#]/ { m = 0 }
         m && /^[[:space:]]+default:/ { sub(/^[[:space:]]+default:[[:space:]]*/, ""); sub(/[[:space:]]+#.*$/, ""); gsub(/["\047]/, ""); print; exit }
         /^model:[[:space:]]*[^[:space:]#]/ { sub(/^model:[[:space:]]*/, ""); sub(/[[:space:]]+#.*$/, ""); gsub(/["\047]/, ""); print; exit }'
}
# model_of <unit> <engine> -- MODEL + MODEL_SRC: the model this unit's engine is configured to run, read from the
# unit's effective config: Claude = `--model` of ExecStart, else CLAUDE_MODEL / ANTHROPIC_MODEL of its
# EnvironmentFile; GPT = model.default of $HERMES_HOME/config.yaml (read AS THE AGENT: the file is in its home).
MODEL=""; MODEL_SRC=""
model_of() {
    local u=$1 e=$2 v w ef src="" hh line k
    local -a efs=()
    local -A mset=() mval=() msrc=()
    MODEL=""; MODEL_SRC=""
    [[ -f "$UNIT_DIR/$u.service" ]] || { MODEL="-"; MODEL_SRC="unit not installed"; return 0; }
    if [[ "$e" == claude ]]; then
        # the effective ExecStart is the last one (a service of type simple/notify has exactly one)
        v="$(unit_values "$u" ExecStart | tail -n 1 | sed -n 's/^.*[[:space:]]--model[[:space:]=]\{1,\}\([^[:space:]]*\).*$/\1/p')"
        if [[ -n "$(safe_val "$v")" ]]; then MODEL="$v"; MODEL_SRC="$u ExecStart --model"; return 0; fi
        # every EnvironmentFile of the effective list is read in order, a later one overrides an earlier one
        mapfile -t efs < <(unit_values "$u" EnvironmentFile)
        v=""
        for ef in "${efs[@]}"; do
            ef="${ef#-}"
            [[ "$ef" =~ ^/[A-Za-z0-9._/-]+$ ]] || continue
            # read AS THE AGENT: the env file of Richard lies in a dir the agent owns (/opt/richard), so root never
            # opens it or follows a link there. Only the model line is taken; the file also holds the bot token,
            # nothing else of it is printed.
            # each assignment comes back as "NAME=<value>", per variable (Codex team r2 M2): no line = the file does
            # not set it, "NAME=" = it sets it EMPTY, which clears what an earlier line or file set (systemd: a
            # later assignment of the same variable wins; the other variable is not touched)
            w="$(as_agent timeout 5 bash -c '[[ -f "$1" && ! -L "$1" ]] && sed -n "s/^\(CLAUDE_MODEL\|ANTHROPIC_MODEL\)=[\"]\{0,1\}\([^\"]*\)[\"]\{0,1\}\$/\1=\2/p" -- "$1"' _ "$ROOT$ef" 2>/dev/null)" || w=""
            while IFS= read -r line; do
                case "$line" in
                    CLAUDE_MODEL=*) mset[CLAUDE_MODEL]=1; mval[CLAUDE_MODEL]="${line#*=}"; msrc[CLAUDE_MODEL]="$ef" ;;
                    ANTHROPIC_MODEL=*) mset[ANTHROPIC_MODEL]=1; mval[ANTHROPIC_MODEL]="${line#*=}"; msrc[ANTHROPIC_MODEL]="$ef" ;;
                esac
            done <<<"$w"
        done
        # CLAUDE_MODEL (the installer's variable) decides when set at all; ANTHROPIC_MODEL only without it
        for k in CLAUDE_MODEL ANTHROPIC_MODEL; do
            [[ -n "${mset[$k]:-}" ]] || continue
            v="${mval[$k]}"; src="${msrc[$k]}"
            if [[ -z "$v" ]]; then MODEL="unknown"; MODEL_SRC="$k set empty in $src, the engine default applies"; return 0; fi
            if [[ -n "$(safe_val "$v")" ]]; then MODEL="$v"; MODEL_SRC="$src $k"; return 0; fi
            break
        done
        MODEL="unknown"; MODEL_SRC="no --model in $u and no CLAUDE_MODEL in its EnvironmentFile"; return 0
    fi
    hh="$(unit_values "$u" Environment | sed -n 's/^\(.*[[:space:]"]\)\{0,1\}HERMES_HOME=\([^"[:space:]]*\).*$/\2/p' | tail -n 1)"
    [[ "$hh" =~ ^/[A-Za-z0-9._/-]+$ ]] || { MODEL="unknown"; MODEL_SRC="no HERMES_HOME in $u"; return 0; }
    v="$(as_agent timeout 5 bash -c '[[ -f "$1" && ! -L "$1" ]] && head -c 262144 -- "$1"' _ "$ROOT$hh/config.yaml" 2>/dev/null | yaml_model)" || v=""
    if [[ -n "$(safe_val "$v")" ]]; then MODEL="$v"; MODEL_SRC="$hh/config.yaml model.default"; return 0; fi
    MODEL="unknown"; MODEL_SRC="no model.default in $hh/config.yaml"
}

# status -- line 1: the team mode (+ an unfinished switch); then one line per role of the installer: the engine
# it runs on, the unit, its states and the model that unit is configured with.
status() {
    local r e st en act line hm hdr rec
    install -d -m 0755 "$STATE"
    # Codex team r2 M3: the header names what the main agent's units run (the same answer as its line below); the
    # mode file is only the record and is shown aside when it says something else. No engine enabled for autostart
    # = mode=none, both = mode=both, no usable answer = mode=unknown (with the record next to it).
    units_engine "$MAIN"; set_role "$MAIN"
    rec=""
    if [[ -e "$MODE_FILE" || -L "$MODE_FILE" ]]; then
        # only a regular file is read (a FIFO there would block status)
        if [[ -f "$MODE_FILE" && ! -L "$MODE_FILE" ]]; then rec="$(head -n1 -- "$MODE_FILE" 2>/dev/null || true)"; fi
        [[ "$rec" == claude || "$rec" == gpt ]] || rec=invalid   # unreadable, empty, a directory, anything else
    fi
    case "$UE" in
        claude|gpt) hm="$UE"; hdr="mode=$hm"
                    [[ -n "$rec" && "$rec" != "$hm" ]] && hdr+=" recorded_mode=$rec stale=yes" ;;
        *) hm="$UE"; hdr="mode=$hm recorded_mode=${rec:-none}" ;;
    esac
    if [[ -e "$UNFINISHED" ]]; then
        say "$hdr unfinished-switch: $(one_line "$(head -c 300 -- "$UNFINISHED" 2>/dev/null)")"
    else say "$hdr"; fi
    plan_team
    local mf="" note
    for r in "${ROLES[@]}"; do
        set_role "$r"
        e=""; note=""
        if [[ "$r" == "$MAIN" ]]; then
            # Codex team r1 M3: the main agent's units decide what it runs; the mode file is only the record, a
            # disagreement is shown, never hidden behind the file
            units_engine "$MAIN"
            mf="$(head -n1 -- "$MODE_FILE" 2>/dev/null || true)"
            case "$UE" in
                claude|gpt|both) e="$UE" ;;
                unknown) say "$(one_line "role=$r engine=UNKNOWN ($UE_ERR; mode file says ${mf:-nothing}): a switch refuses")"; continue ;;
                *) e="${CUR[$MAIN]}"; note=" (no engine enabled for autostart)" ;;
            esac
            [[ ( "$e" == claude || "$e" == gpt ) && -n "$mf" && "$mf" != "$e" ]] \
                && note+=" MODE FILE SAYS $(safe_val "$mf" || true) (stale: the units above are what runs; a switch refuses until fixed)"
        else
            local x; for x in "${TEAM[@]}"; do [[ "$x" == "$r" ]] && e="${CUR[$r]}"; done
        fi
        if [[ "$e" == unknown ]]; then
            units_engine "$r"
            say "$(one_line "role=$r engine=UNKNOWN ($UE_ERR): a switch refuses")"; continue
        fi
        if [[ -z "$e" ]]; then
            if [[ -f "$UNIT_DIR/${UNIT[claude]}.service" || -f "$UNIT_DIR/${UNIT[gpt]}.service" ]]; then
                say "role=$r engine=none (installed, not enabled: not switched)"
            else say "role=$r engine=none (not installed)"; fi
            continue
        fi
        if [[ "$e" == both ]]; then say "role=$r engine=BOTH (${UNIT[claude]} and ${UNIT[gpt]} enabled: broken, a switch refuses)"; continue; fi
        st="$(unit_state "${UNIT[$e]}" 2>/dev/null)" || st="unknown unknown"
        read -r en act <<<"$st"
        model_of "${UNIT[$e]}" "$e"
        line="role=$r engine=$e unit=${UNIT[$e]} state=$en/$act model=$MODEL (from $MODEL_SRC)"
        # the other engine of the role: installed or not (a team switch needs both)
        local o=gpt; [[ "$e" == gpt ]] && o=claude
        [[ -f "$UNIT_DIR/${UNIT[$o]}.service" ]] && line+=" other=${UNIT[$o]}" || line+=" other=${UNIT[$o]} NOT INSTALLED"
        say "$(one_line "$line$note")"
    done
    set_role "$MAIN"
    exit 0
}

# resolved -- closes a switch that did not finish (marker UNFINISHED, H-R3-1). Accepted only when systemctl shows,
# for every role of the team, exactly one engine enabled and active and the other disabled and stopped, and all
# roles on the same engine; then the mode file names that engine and the marker goes. Anything else = rc 6 and
# the marker stays.
resolved() {
    local m r on="" ron st en act bad=""
    [[ -e "$UNFINISHED" ]] || { say "no unfinished switch, nothing to do (mode=$(current_mode))"; exit 0; }
    plan_team
    # the roles the unfinished switch had in its team count too, even when none of their engines is enabled now
    # (a rollback that did not finish may leave a role with both engines disabled): read from root's own backup
    # named by the marker, only known role names taken
    # Codex team r1 H3: the marker of a team switch says so (`backup <dir> team-v1`); its role list must be there
    # and valid, else the lock stays (rc 6). A marker without the format word is older: a backup with role dirs
    # or a role list is a team one and needs a valid list too; one with neither is a main-agent-only switch.
    local bdir="" fmt="" msum="" x y seen team=0
    local -a broles=()
    read -r _ bdir fmt msum _ < "$UNFINISHED" 2>/dev/null || true
    [[ "$bdir" == "$STATE/backups/"* && "$bdir" != *..* && -d "$bdir" && ! -L "$bdir" ]] \
        || fail 6 "not resolved: the backup named by $UNFINISHED (${bdir:-none}) is gone, the roles of the unfinished switch cannot be told; marker $UNFINISHED kept"
    case "$fmt" in
        team-v2) team=1
            [[ "$msum" =~ ^[0-9a-f]{64}$ ]] \
                || fail 6 "not resolved: $UNFINISHED names a team switch but carries no checksum of its role list; marker kept" ;;
        team-v1) team=1 ;;
        "") [[ -e "$bdir/roles" || -L "$bdir/roles" ]] && team=1
            for x in "${ROLES[@]}"; do [[ -e "$bdir/role-$x" ]] && team=1; done ;;
        *) fail 6 "not resolved: $UNFINISHED has an unknown format ($(safe_val "$fmt")); marker kept" ;;
    esac
    if (( team )); then
        local ok=0 main=0
        local -A dup=()
        if [[ -f "$bdir/roles" && ! -L "$bdir/roles" && -r "$bdir/roles" ]] && mapfile -t broles < "$bdir/roles"; then
            ok=1
            for x in "${broles[@]}"; do
                y=0; for r in "${ROLES[@]}"; do [[ "$r" == "$x" ]] && y=1; done
                (( y )) || { ok=0; continue; }
                # Codex team r2 H3: every role once
                [[ -z "${dup[$x]:-}" ]] || ok=0
                dup[$x]=1
                [[ "$x" == "$MAIN" ]] && main=1
            done
            # Codex team r2 H3: complete: the list names exactly the roles whose part the backup holds (role-<name>
            # dirs; the main agent's part is at the top), and with a team-v2 marker it is byte for byte the list the
            # switch wrote (its checksum is in the marker, outside the backup)
            for r in "${ROLES[@]}"; do
                [[ "$r" == "$MAIN" ]] && continue
                if [[ -e "$bdir/role-$r" || -L "$bdir/role-$r" ]]; then [[ -n "${dup[$r]:-}" ]] || ok=0
                elif [[ -n "${dup[$r]:-}" ]]; then ok=0; fi
            done
            [[ "$fmt" != team-v2 || "$(roles_sum "$bdir/roles" || true)" == "$msum" ]] || ok=0
        fi
        (( ok && main )) \
            || fail 6 "not resolved: the role list of the unfinished team switch ($bdir/roles) is missing, unreadable, incomplete or altered (each role once, the main agent included, exactly the role-* dirs of the backup and the checksum in the marker); restore by hand and put the list back as the switch wrote it (one role per line); marker $UNFINISHED kept"
        for x in "${broles[@]}"; do
            seen=0; for y in "${TEAM[@]}"; do [[ "$y" == "$x" ]] && seen=1; done
            (( seen )) || TEAM+=("$x")
        done
    fi
    for r in "${TEAM[@]}"; do
        set_role "$r"; ron=""
        for m in claude gpt; do
            st="$(unit_state "${UNIT[$m]}" 2>/dev/null)" || { bad+="${UNIT[$m]}: state unknown; "; continue; }
            read -r en act <<<"$st"
            if [[ "$act" == active && "$en" != disabled ]]; then
                [[ -z "$ron" ]] || bad+="$(rp "$r")both engines run; "
                ron=$m
            elif [[ "$en" != disabled || ( "$act" != inactive && "$act" != failed ) ]]; then
                bad+="${UNIT[$m]} is $en/$act; "
            fi
        done
        if [[ -z "$ron" ]]; then bad+="$(rp "$r")no engine runs; "
        elif [[ -z "$on" ]]; then on=$ron
        elif [[ "$on" != "$ron" ]]; then bad+="role $r runs $ron, the main agent $on (one engine for the whole team); "; fi
    done
    set_role "$MAIN"
    [[ -z "$bad" ]] \
        || fail 6 "not resolved: ${bad%; } (needed: one engine enabled+active, the other disabled+inactive); marker $UNFINISHED kept"
    if ! publish_mode "$on"; then
        rm -f -- "$MODE_FILE.new" 2>/dev/null || true
        fail 6 "not resolved: the mode file $MODE_FILE could not be written as a regular file (a directory or link there?); marker $UNFINISHED kept"
    fi
    rm -f -- "$UNFINISHED" || fail 6 "not resolved: cannot remove $UNFINISHED"
    say "resolved: mode=$on, the unfinished switch is closed"
    exit 0
}

main() {
    local to="${1:-}" from r o e u
    case "$to" in
        gpt|claude) ;;
        status) status ;;
        resolved) ;;
        *) fail 2 "usage: agent-mode-switch.sh <gpt|claude|status|resolved>" ;;
    esac
    cd /
    install -d -m 0755 "$STATE" "$(dirname -- "$SHARED_LOCK")"
    exec 8>"$SHARED_LOCK"
    flock -n 8 || fail 2 "mode switch refused: another mode switch, --update, --update-rollback or activation is running, nothing changed"
    [[ "$to" == resolved ]] && resolved
    # H-R3-1: after a switch that did not finish both engines may be up: nothing runs until the owner resolved it
    [[ ! -e "$UNFINISHED" ]] \
        || fail 6 "mode switch refused: an earlier switch did not finish ($(head -c 200 -- "$UNFINISHED" 2>/dev/null)); restore by hand, then run agent-mode-switch.sh resolved; nothing changed"
    plan_team
    # Codex team r1 H1: a role whose enablement systemctl could not tell is never skipped: refused
    [[ -z "$PLAN_ERR" ]] \
        || fail 5 "mode switch refused: systemctl gave no usable state: ${PLAN_ERR%; }; check those units first; nothing changed"
    # Codex team r3 H3: an engine the installer marked not ready (inputs incomplete: lost login, token, a stale unit it
    # could not remove) is no engine to switch to or back to, even if its unit file is there; refused before anything
    # else (also before "already"), until the installer has prepared it again and removed the marker. Codex team r4
    # H-R4-2: checked as soon as the team is known (before the mode-file / units consistency check), and a unit the
    # installer tagged (READY_TAG) also needs its positive ready stamp: no stamp = not confirmed ready (the marker
    # may not have been writable), refused the same way. A unit without the tag keeps the marker-only rule.
    # Codex team r5 H-R5-1: every engine of the team that is not ready is named (one refusal, all of them), and the
    # installer's stored result counts too (another dir than the marker and the stamp).
    local nr=""
    for r in "${TEAM[@]}"; do
        for e in claude gpt; do
            u="${CLAUDE_UNIT[$r]}"; [[ "$e" == gpt ]] && u="${GPT_UNIT[$r]}"
            if [[ -e "$NOT_READY_DIR/$u" || -L "$NOT_READY_DIR/$u" ]]; then
                nr+="role $r: engine $u is not ready (the installer marked it incomplete, see $NOT_READY_DIR/$u and dual-engine.status); "
            elif needs_ready_stamp "$u" && [[ ! -f "$READY_DIR/$u" || -L "$READY_DIR/$u" ]]; then
                nr+="role $r: engine $u is not confirmed ready (no installer stamp $READY_DIR/$u; see dual-engine.status); "
            elif status_incomplete "$u"; then
                nr+="role $r: engine $u is incomplete in the installer's result ($DE_STATUS); "
            fi
        done
    done
    [[ -z "$nr" ]] || fail 4 "mode switch refused: ${nr}fix its inputs and re-run the installer; nothing changed"
    # Codex team r5 H-R5-1: an installer run that did not finish its TEAM preparation (stopped, killed, or ended with an
    # engine it could neither mark nor un-stamp) blocks every switch, "already" too
    if prep_refusal; then fail 4 "$PREP_MSG"; fi
    from="$(current_mode)"
    o=claude; [[ "$to" == claude ]] && o=gpt
    # the main agent's engine is taken from the mode file; when its units clearly say the other engine, the mode
    # file is stale and a team switch would split the team (main agent left behind): refused, nothing changed
    units_engine "$MAIN"; local ju="$UE"; set_role "$MAIN"
    if [[ ( "$ju" == claude || "$ju" == gpt ) && "$ju" != "$from" ]]; then
        fail 5 "mode switch refused: the mode file says $from but the main agent's units say $ju (${UNIT[$ju]} enabled); check agent-mode-switch.sh status and fix the mode file or the units by hand first; nothing changed"
    fi
    # Codex team r1 M1: every role of the team (the main agent too) has BOTH engines installed (a role that could go
    # one way only would leave no way back) and not both enabled for autostart (Codex r4 H-R4-1, per role); checked
    # before "already in that mode" too
    [[ -f "$UNIT_DIR/${UNIT[$to]}.service" ]] \
        || fail 4 "mode switch refused: the ${to} engine (${UNIT[$to]}) is not installed on this server, nothing changed"
    # GPT-only server (install.sh --profile gpt-only: no Claude at all, by design): not one Claude unit file of any
    # role is here. Then `mode gpt` may only answer "already" (no switch, so no way back is needed); `mode claude`
    # was refused just above. Anything that would change a unit still needs both engines of every role (below).
    GPT_ONLY=0
    if [[ "$to" == gpt ]]; then
        GPT_ONLY=1
        for r in "${ROLES[@]}"; do
            [[ -e "$UNIT_DIR/${CLAUDE_UNIT[$r]}.service" || -L "$UNIT_DIR/${CLAUDE_UNIT[$r]}.service" ]] && GPT_ONLY=0
        done
    fi
    local -a SWITCH=()
    if (( GPT_ONLY )); then
        for r in "${TEAM[@]}"; do [[ "${CUR[$r]}" == gpt ]] || SWITCH+=("$r"); done
        (( ${#SWITCH[@]} == 0 )) \
            || fail 4 "mode switch refused: the main agent has no ${o} engine installed (${UNIT[$o]}.service) and not all of the team is on gpt (${SWITCH[*]}); the team switch needs both engines (the way back), nothing changed"
        team_check gpt \
            || fail 5 "mode switch refused: GPT-only server, the team is recorded on gpt but not all of it runs there: $TEAM_ERR; fix by hand (agent-mode-switch.sh status); nothing changed"
        say "already in mode gpt, nothing changed (GPT-only server: no Claude engine installed)"; exit 0
    fi
    [[ -f "$UNIT_DIR/${UNIT[$o]}.service" ]] \
        || fail 4 "mode switch refused: the main agent has no ${o} engine installed (${UNIT[$o]}.service); the team switch needs both engines (the way back), nothing changed"
    for r in "${TEAM[@]}"; do
        [[ "$r" == "$MAIN" ]] && continue
        set_role "$r"
        for e in claude gpt; do
            [[ -f "$UNIT_DIR/${UNIT[$e]}.service" ]] \
                || fail 4 "mode switch refused: role $r has no ${e} engine installed (${UNIT[$e]}.service); the team switch moves every enabled role and needs both engines of each; nothing changed"
        done
        [[ "${CUR[$r]}" != both ]] \
            || fail 5 "mode switch refused: role $r has both engines enabled for autostart (${UNIT[claude]}, ${UNIT[gpt]}), disable the one that must not run first; nothing changed"
    done
    set_role "$MAIN"
    # SWITCH = the roles of the team not on the target engine yet (in team order: the main agent first)
    for r in "${TEAM[@]}"; do [[ "${CUR[$r]}" == "$to" ]] || SWITCH+=("$r"); done
    if (( ${#SWITCH[@]} == 0 )); then
        # Codex team r1 H2: "already" only when the whole team really is there (target up, other engine off)
        team_check "$to" \
            || fail 5 "mode switch refused: the team is recorded on $to but not all of it runs there: $TEAM_ERR; fix by hand (agent-mode-switch.sh status); nothing changed"
        say "already in mode $to, nothing changed"; exit 0
    fi
    [[ "$from" == "$to" ]] && from="$o"   # the main agent is there already, the other roles come from $o
    # #2068 H1: a team the installer put on GPT for want of a Claude login never goes to Claude engines that cannot
    # start (a half switch, rolled back at best): refused before anything changes, until the owner has logged in
    if [[ "$to" == claude && -n "${TEAM_ROLES:-}" ]] && ! claude_login_ok; then
        fail 4 "mode switch refused: нет входа в Claude: сначала войдите (sudo -u $U -H bash -lc 'claude auth login'), затем снова mode claude; nothing changed"
    fi
    tariff_ok || fail 3 "mode switch refused: ${TARIFF_ERR}; nothing changed"
    if ! backup_state "$from"; then
        [[ -n "$BACKUP_DIR" && "$BACKUP_DIR" == "$STATE/backups/"* ]] && rm -rf -- "$BACKUP_DIR"
        fail 5 "mode switch refused: backup failed (${BACKUP_ERR}), nothing changed"
    fi
    local tst="" cen="" gen="" d
    for r in "${TEAM[@]}"; do
        set_role "$r"; d="$(rdir "$BACKUP_DIR" "$r")"
        # H-R3-1: a target that already runs (started by hand next to the current engine) would be "restored"
        # running by a rollback: refused before anything changes
        if [[ "${CUR[$r]}" != "$to" ]]; then
            tst=""; read -r _ tst < "$d/state-$to" || tst=""
            if running "$tst"; then
                rm -rf -- "$BACKUP_DIR"
                fail 5 "mode switch refused: $(rp "$r")the ${to} engine (${UNIT[$to]}) is already ${tst} next to the current one, stop it first; nothing changed"
            fi
        else
            # a role already on the target is not switched, so nothing below would notice its other engine still
            # running next to it (started by hand): two engines on one bot, refused before anything changes
            tst=""; read -r _ tst < "$d/state-$o" || tst=""
            if running "$tst"; then
                rm -rf -- "$BACKUP_DIR"
                fail 5 "mode switch refused: $(rp "$r")already on ${to}, but its ${o} engine (${UNIT[$o]}) is ${tst} next to it, stop it first; nothing changed"
            fi
            # Codex team r1 H2: nor would anything below notice that its engine on the target does not run
            # (enabled/failed): the team would be reported switched with this role down
            tst=""; read -r cen tst < "$d/state-$to" || tst=""
            if [[ "$tst" != active ]]; then
                rm -rf -- "$BACKUP_DIR"
                fail 5 "mode switch refused: $(rp "$r")already on ${to}, but its ${to} engine (${UNIT[$to]}) is ${cen:-unknown}/${tst:-unknown}, not running; start it or fix it first; nothing changed"
            fi
        fi
        # Codex r4 H-R4-1: both engines enabled for autostart is a broken server state (both start at boot); a
        # rollback would "restore" it. Refused before anything changes: the owner disables the engine that must not run.
        cen=""; gen=""
        read -r cen _ < "$d/state-claude" || cen=""
        read -r gen _ < "$d/state-gpt" || gen=""
        if [[ "$cen" != disabled && "$gen" != disabled ]]; then
            rm -rf -- "$BACKUP_DIR"
            fail 5 "mode switch refused: $(rp "$r")both engines are enabled for autostart (${UNIT[claude]} ${cen:-unknown}, ${UNIT[gpt]} ${gen:-unknown}), disable the one that must not run first; nothing changed"
        fi
    done
    set_role "$MAIN"
    # Codex r4 M-R4-1: something other than a regular file where the mode file goes (a directory, a link) would
    # swallow the new mode file: refused before anything changes
    if [[ ( -e "$MODE_FILE" || -L "$MODE_FILE" ) && ( ! -f "$MODE_FILE" || -L "$MODE_FILE" ) ]]; then
        rm -rf -- "$BACKUP_DIR"
        fail 5 "mode switch refused: $MODE_FILE is not a regular file (a directory or link), remove it first; nothing changed"
    fi
    # H-R3-1: set before the first engine is touched; cleared only at rc 0 or after a confirmed rollback, so a run
    # killed anywhere in between (e.g. after the target started, before the mode file) leaves it
    # team-v2 <sha256>: `resolved` then requires the backup's role list (Codex team r1 H3), exactly this one: the
    # checksum of the canonical list (one role per line, team order) lives here, outside the backup (Codex team r2 H3)
    local rsum; rsum="$(roles_sum "$BACKUP_DIR/roles")" || rsum=""
    if [[ ! "$rsum" =~ ^[0-9a-f]{64}$ ]] || ! printf 'backup %s team-v2 %s\n' "$BACKUP_DIR" "$rsum" > "$UNFINISHED"; then
        rm -f -- "$UNFINISHED"; rm -rf -- "$BACKUP_DIR"
        fail 5 "mode switch refused: cannot write $UNFINISHED, nothing changed"
    fi
    # all or nothing: a role joins TOUCHED before its first unit is touched; any failure rolls back every touched
    # role (last first) and the mode file
    TOUCHED=()
    for r in "${SWITCH[@]}"; do
        TOUCHED+=("$r"); set_role "$r"
        if ! "$SYSTEMCTL" stop "${UNIT[$o]}" >/dev/null 2>&1; then
            local why; why="$(rp "$r")stop ${UNIT[$o]}"   # named before UNIT goes back to the main agent
            set_role "$MAIN"; give_up "$from" "$to" "$why"
        fi
    done
    set_role "$MAIN"
    # every engine of the team is down now: the workspace snapshot sees no engine writing
    ws_snapshot "$BACKUP_DIR" || give_up "$from" "$to" "workspace snapshot"
    for r in "${SWITCH[@]}"; do
        set_role "$r"
        if ! { set_enabled "${UNIT[$o]}" disabled >/dev/null 2>&1 \
                && "$SYSTEMCTL" enable "${UNIT[$to]}" >/dev/null 2>&1 \
                && "$SYSTEMCTL" start "${UNIT[$to]}" >/dev/null 2>&1; }; then
            local why; why="$(rp "$r")engine ${UNIT[$to]} did not come up"
            set_role "$MAIN"; give_up "$from" "$to" "$why"
        fi
    done
    set_role "$MAIN"
    publish_mode "$to" || give_up "$from" "$to" "engine ${UNIT[$to]} did not come up (mode file not written)"
    local done_roles=""
    for r in "${SWITCH[@]}"; do
        set_role "$r"
        if [[ "$("$SYSTEMCTL" is-active "${UNIT[$to]}" 2>/dev/null || true)" != active ]]; then
            local why; why="$(rp "$r")engine ${UNIT[$to]} did not come up"
            set_role "$MAIN"; give_up "$from" "$to" "$why"
        fi
        done_roles+="$r ${UNIT[$o]}->${UNIT[$to]}, "
    done
    set_role "$MAIN"
    # Codex team r1 H2: success only when the WHOLE team (switched or not) is on the target: its engine enabled and
    # active, the other one disabled and stopped
    team_check "$to" || give_up "$from" "$to" "the team is not on $to after the switch: $TEAM_ERR"
    rm -f -- "$BACKUP_DIR/in-progress" || warn "cannot clear $BACKUP_DIR/in-progress"
    rm -f -- "$UNFINISHED" || warn "cannot clear $UNFINISHED: install.sh stays blocked until it is removed"
    prune "$BACKUP_DIR" || warn "old backups not pruned"
    ws_report "$BACKUP_DIR"
    local roles_txt=""
    if (( ${#TEAM[@]} > 1 )); then
        roles_txt="; roles: ${done_roles%, }"
        (( ${#SKIPPED[@]} )) && roles_txt+="; not enabled, not switched: ${SKIPPED[*]}"
    fi
    say "$(one_line "mode $from -> $to done (${TARIFF_INFO%% issued_at*})${roles_txt}; $WS_REPORT; backup $BACKUP_DIR")"
    exit 0
}

main "$@"
