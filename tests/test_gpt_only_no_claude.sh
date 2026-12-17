#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # eval strings, globals read by sourced fns, overrides
# Tests for the gpt-only profile of install.sh (--profile gpt-only): no Claude anywhere.
#   static   : nothing the profile installs or schedules names the claude binary, anthropic, CLAUDE_CODE_*,
#              ~/.claude paths or a Claude unit;
#   dynamic  : the profile runs with a fake `claude` first on PATH (logs the call, exits 97): the log stays empty;
#              node / npm / bun are not called either (no Claude CLI, no channel plugin);
#   a clean install, a repeated install (same file tree), an uninstall (tree back to the start);
#   boundaries: the model only inside the GPT family, no Claude engine from the chat layer, the profile changes only
#              through the installer (a default run on a gpt-only server and a gpt-only run on a Claude server stop).
# No root, no Hermes, no network: engine, systemctl, crontab, apt and getMe are stubs; every write goes into a temp dir.
# Run: bash tests/test_gpt_only_no_claude.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TDIR="$(mktemp -d)"
trap 'rm -rf "${TDIR:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1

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
not()    { ! "$@"; }
hasnt()  { ! grep -qE -- "$2" "$1"; }
empty()  { [[ ! -s "$1" ]]; }
# preservation checks compare BYTES against a separate reference file made from the expected text (not a line match)
REFDIR="$(mktemp -d "${TDIR}/ref.XXXXXX")"
export REFDIR
printf 'foreign\n' > "${REFDIR}/foreign"
printf 'foreign env\n' > "${REFDIR}/foreign_env"
same_as() {   # $1 = the expected text, $2 = the file
    local ref; ref="$(mktemp "${REFDIR}/r.XXXXXX")"; printf '%s\n' "$1" > "$ref"; cmp -s "$ref" "$2"
}
any_same() {   # $1 = the expected text, $2 = a dir, $3 = a name glob: some file of that dir (any depth) is byte-identical to the text
    local ref f; ref="$(mktemp "${REFDIR}/r.XXXXXX")"; printf '%s\n' "$1" > "$ref"
    while IFS= read -r f; do cmp -s "$ref" "$f" && return 0; done < <(find "$2" -type f -name "$3")
    return 1
}

export INSTALL_SH_SOURCED_FOR_TESTING=1
export NEUROOTDEL_TEMPLATES_DIR="${REPO}/templates"
export NEUROOTDEL_INSTALLER_ROOT="$REPO"
# shellcheck disable=SC1091
source "${REPO}/install.sh"
set +e

# --- the profile code exists ---------------------------------------------------------------------------------
PROFILE_LIB="${REPO}/lib/gpt-only-profile.sh"
check "profile lib is in the repo" test -f "$PROFILE_LIB"
# shellcheck disable=SC1090
[[ -f "$PROFILE_LIB" ]] && source "$PROFILE_LIB"
# The engine's own output under ~/.hermes (hermes-agent, cfgstore) is the engine's: an uninstall keeps it and marks the home
# (.neurootdel-gpt-kept), and a new install refuses any other ~/.hermes it did not make. Tests that install again after an uninstall stand in for the owner and remove that
# residue, unless KEEP_RESIDUE=1 (the round-10 tests that look at the residue itself).
eval "$(declare -f gpt_only_uninstall | sed '1s/gpt_only_uninstall/_real_gpt_only_uninstall/')"
gpt_only_uninstall() {
    local rc=0 d
    _real_gpt_only_uninstall "$@" || rc=$?
    d="$(gpt_only_hermes_home)"
    if [[ "$rc" -eq 0 && "${KEEP_RESIDUE:-0}" != 1 && ! -e "${GUARD_LIB_DIR}/profile" && -d "$d" && ! -L "$d" ]] \
       && [[ -z "$(find "$d" -mindepth 1 -maxdepth 1 ! -name hermes-agent ! -name cfgstore ! -name .neurootdel-gpt-kept)" ]]; then
        rm -r "${d:?}"
    fi
    d="$(gpt_only_doctor_home)"   # the doctor's home: the engine's config output only
    if [[ "$rc" -eq 0 && "${KEEP_RESIDUE:-0}" != 1 && ! -e "${GUARD_LIB_DIR}/profile" && -d "$d" && ! -L "$d" ]] \
       && [[ -z "$(find "$d" -mindepth 1 -maxdepth 1 ! -name cfgstore)" ]]; then
        rm -r "${d:?}"
    fi
    return "$rc"
}
check "profile lib defines gpt_only_apply"     declare -F gpt_only_apply
check "profile lib defines gpt_only_uninstall" declare -F gpt_only_uninstall
check "install.sh has profile_guard"           declare -F profile_guard

# --- sandbox: every system path is a temp dir -----------------------------------------------------------------
ROOT="${TDIR}/root"
FAKE_HOME="${ROOT}/home"
SYSD="${ROOT}/systemd"
CROND="${ROOT}/cron.d"
LIBD="${ROOT}/lib"
mkdir -p "$FAKE_HOME" "$SYSD" "$CROND" "$LIBD" "${TDIR}/logs" "${TDIR}/shim"
printf 'owner file\n' > "${FAKE_HOME}/.bashrc"     # must survive the uninstall untouched

apply_install_names new
AGENT_HOME="$FAKE_HOME"
GUARD_LIB_DIR="$LIBD"
CONFIG_ROOT="${ROOT}/etc"
JARVIS_ENV_DIR="${CONFIG_ROOT}/jarvis"
CODER_ENV_DIR="${CONFIG_ROOT}/coder"
GPT_SYSTEMD_DIR="$SYSD"
GPT_CRON_DIR="$CROND"
GPT_LOCK_FILE="${TDIR}/gpt.lock"
export GPT_AGENT_UID="$(id -u)" GPT_AGENT_GID="$(id -g)"
as_agent() { "$@"; }
fix_owner() { :; }
_gpt_user_exists() { return 0; }
step() { :; }
_install_base() {    # drop -o/-g: the sandbox user cannot chown to root
    local args=()
    while (($#)); do case $1 in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
    command install "${args[@]}"
}
install() { _install_base "$@"; }
tg_get_me() { printf '{"ok":true,"result":{"username":"gpt_test_bot"}}'; }
_agent_write() {   # same contract as the real one, no python hop through sudo
    mkdir -p "$(dirname "$2")"; cp "$1" "$2"; chmod "$3" "$2"
}
OPERATOR_NAME="Анна"; OPERATOR_LANGUAGE="Russian"; OPERATOR_TIMEZONE="Asia/Bangkok"; TG_USER_ID="555"
HH="${FAKE_HOME}/.hermes"
TOKEN_G="444555666:GPTabcdefghijklmnopqrstuvwxyz0123456"
# the server doctor is mandatory in the profile: every run here has his own bot (tests/test_gpt_only_doctor.sh covers his absence)
export NEUROOTDEL_RICHARD_BOT_TOKEN="333333333:RICfakefakefakefakefakefakefake0003"
DH="${FAKE_HOME}/.hermes-richard"

# Shims: the fake claude logs and exits 97; the Node side of the Claude stack must not be touched either.
mkshim() { printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "%s/logs/%s.log"\nexit %s\n' "$TDIR" "$1" "$2" > "${TDIR}/shim/$1"; chmod +x "${TDIR}/shim/$1"; }
mkshim claude 97
mkshim node 97
mkshim npm 97
mkshim bun 97
mkshim curl 22        # no network in this test: any curl call is a failure of the test, not a download
cat > "${TDIR}/shim/systemctl" <<SH
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${TDIR}/logs/systemctl.log"
if [[ "\$1" == show ]]; then
    u="\${!#}"   # the unit asked about (hermes-gpt, or the doctor's hermes-richard)
    if [[ -n "\${FAKE_FRAGMENT:-}" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "\$FAKE_FRAGMENT"
    elif [[ -f "${SYSD}/\$u" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "${SYSD}/\$u"
    else printf 'FragmentPath=\nLoadState=not-found\n'; fi
    exit 0
fi
[[ "\$1" == daemon-reload && "\${FAKE_RELOAD_FAIL:-0}" == 1 ]] && exit 1
[[ -n "\${FAKE_FAIL_VERB:-}" && "\$1" == "\$FAKE_FAIL_VERB" ]] && { echo "systemctl: \$1 failed" >&2; exit 1; }
if [[ "\$1" == is-active ]]; then
    if [[ "\${FAKE_UNIT_ACTIVE:-0}" == 1 ]]; then echo active; exit 0; fi
    echo inactive; exit 3
fi
exit 0
SH
chmod +x "${TDIR}/shim/systemctl"
mkshim crontab 0
mkshim useradd 0
mkshim apt-get 0
mkshim codex 0
: > "${TDIR}/logs/claude.log"

# The engine: a fake hermes that keeps its config in files under HERMES_HOME (idempotent like the real one).
_install_hermes_engine() {
    local bin; bin="$(auditor_hermes_bin)"
    mkdir -p "$(dirname "$bin")"
    cat > "$bin" <<'FAKE'
#!/usr/bin/env bash
d="${HERMES_HOME:?}/cfgstore"; mkdir -p "$d"
case "$1 $2" in
    "config get") cat "$d/$3" 2>/dev/null ;;
    "config set") printf '%s' "$4" > "$d/$3" ;;
    "plugins enable") grep -qx "$3" "$d/plugins" 2>/dev/null || echo "$3" >> "$d/plugins" ;;
esac
exit 0
FAKE
    chmod +x "$bin"
}

# --- helpers: tree hash, static dependency scan -----------------------------------------------------------------
# What the ENGINE's installer and config commands make under ~/.hermes (hermes-agent, cfgstore, the dir that holds them)
# is the engine's: the profile never records it and never deletes it, so the tree hash leaves it out. Everything else counts.
# The same for the server doctor's ~/.hermes-richard (the engine's config commands write cfgstore there too).
tree_hash() {   # path, mode and content of every entry under ROOT (not mtimes)
    ( cd "$ROOT" && find . -mindepth 1 \( -path '*/.hermes/hermes-agent' -o -path '*/.hermes/cfgstore' -o -path '*/.hermes-richard/cfgstore' \) -prune -o \
        ! -name .neurootdel-gpt-kept ! -path '*/.hermes' ! -path '*/.hermes-richard' \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 )
}
# What counts as a Claude dependency: the binary being run, anthropic, CLAUDE_CODE_*, ~/.claude paths, Claude units.
# The workspace dir name ".claude-lab" is a layout name, not a dependency, and is not matched.
DEP_I='anthropic'
DEP_CS='(^|[[:space:];&|(`"'"'"'/=])claude([[:space:]]+(-|auth|plugin|update|mcp|login|doctor)|$)|command -v claude|which claude|bin/claude|CLAUDE_CODE_|CLAUDE_CLI_PATH|CLAUDE_MODEL|ANTHROPIC_|(~|\$HOME|\$\{?AGENT_HOME\}?|/home/[A-Za-z0-9_-]+)/\.claude(/|\.json|$|[^-A-Za-z0-9_])|\.credentials\.json|/ "\.claude"|claude-(richard|gateway|code-telegram)|channel-(jarvis|coder)|dashi-plugin|vladimir-plugin/jarvis'
scan_deps() {   # prints every dependency hit under <dir>
    grep -rIiEn -- "$DEP_I" "$1" 2>/dev/null
    grep -rIEn -- "$DEP_CS" "$1" 2>/dev/null
    return 0
}

run_install() {   # one full apply + enable, with the shims first on PATH, the env poisoned with Claude settings
    (
        export PATH="${TDIR}/shim:${PATH}"
        export ANTHROPIC_API_KEY="sk-ant-api03-test-not-real" CLAUDE_CODE_OAUTH_TOKEN="not-real"
        export NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"
        PROFILE=gpt-only
        gpt_only_apply && gpt_only_enable_services
    ) >"${TDIR}/logs/install.out" 2>&1
}

# --- the checks themselves are not vacuous -----------------------------------------------------------------------
mkdir -p "${TDIR}/plant"
printf 'claude -p "x" --model sonnet\nexport CLAUDE_CODE_OAUTH_TOKEN=x\ncat ~/.claude/settings.json\n' > "${TDIR}/plant/a.sh"
check "scan sees a claude call in a planted file"      test -n "$(scan_deps "${TDIR}/plant")"
check "scan sees the default profile's channel unit"   test -n "$(scan_deps "${REPO}/templates/channel-jarvis.service")"
check "scan sees the default profile's claude watcher" test -n "$(scan_deps "${REPO}/lib/claude-auth-watch.sh")"
( export PATH="${TDIR}/shim:${PATH}"; claude -p test ) >/dev/null 2>&1
check "the claude shim exits 97 and logs a call"       bash -c "[[ -s '${TDIR}/logs/claude.log' ]]"
: > "${TDIR}/logs/claude.log"

# --- option parsing ------------------------------------------------------------------------------------------------
pa_rc() { ( PROFILE=default; GPT_UNINSTALL=0; SOLO=0; UPDATE_MODE=0; AZV_OWNER_RULES_ONLY=0; STAGE_ARG=""; parse_args "$@" ) >/dev/null 2>&1; echo $?; }
check "parse: --profile gpt-only ok"            test "$(pa_rc --profile gpt-only)" -eq 0
check "parse: --profile=gpt-only ok"            test "$(pa_rc --profile=gpt-only)" -eq 0
check "parse: unknown profile refused"          test "$(pa_rc --profile claude)" -ne 0
check "parse: gpt-only with --solo refused"     test "$(pa_rc --profile gpt-only --solo)" -ne 0
check "parse: gpt-only with --stage refused"    test "$(pa_rc --profile gpt-only --stage workshop)" -ne 0
check "parse: --uninstall alone, no marker: nothing to do, ok" test "$(pa_rc --uninstall)" -eq 0
printf 'something-else\n' > "${LIBD}/profile"
check "parse: --uninstall alone with a foreign marker refused" test "$(pa_rc --uninstall)" -ne 0
rm -f "${LIBD}/profile"
check "parse: --uninstall with gpt-only ok"     test "$(pa_rc --profile gpt-only --uninstall)" -eq 0
check "parse: default args unchanged"           test "$(pa_rc --stage workshop)" -eq 0

# --- (a) clean install -----------------------------------------------------------------------------------------
H0="$(tree_hash)"
run_install; RC=$?
check "clean install: rc 0" test "$RC" -eq 0
H1="$(tree_hash)"
check "clean install: wrote something" test "$H0" != "$H1"
check "dynamic: fake claude never called"          empty "${TDIR}/logs/claude.log"
check "dynamic: node/npm/bun never called"         bash -c "[[ ! -e '${TDIR}/logs/node.log' && ! -e '${TDIR}/logs/npm.log' && ! -e '${TDIR}/logs/bun.log' ]]"
check "dynamic: no network call"                   bash -c "[[ ! -e '${TDIR}/logs/curl.log' ]]"
HITS="$(scan_deps "$ROOT")"
check "static: scan of the installed tree is empty" test -z "$HITS"
[[ -n "$HITS" ]] && printf '%s\n' "$HITS" | head -20 >&2
check "hermes unit installed"                       test -f "${SYSD}/hermes-gpt.service"
check "no channel / richard / bridge units"         bash -c "! ls '${SYSD}' | grep -vx 'hermes-richard.service' | grep -qE 'channel-|richard|bridge|claude'"
check "the doctor's GPT unit is the only richard unit" test -f "${SYSD}/hermes-richard.service"
check "no root request carrier installed"           test ! -e "${LIBD}/agents-root-requests.sh"
check "no read-only drop-in (the agent works)"      test ! -e "${SYSD}/hermes-gpt.service.d"
check "memory job lib installed"                    test -f "${LIBD}/hermes-memory-flush.py"
check "memory cron has one nightly-flush line"      bash -c "[[ \$(grep -c -- '--nightly-flush' '${CROND}'/*) -eq 1 ]]"
check "provider pinned to openai-codex"             bash -c "[[ \"\$(cat '${HH}/cfgstore/model.provider')\" == openai-codex ]]"
check "plugins: factcheck + secretguard only"       bash -c "[[ \"\$(sort '${HH}/cfgstore/plugins' | paste -sd,)\" == factcheck,secretguard ]]"
check ".env has the bot token and no Anthropic key" bash -c "grep -q '^TELEGRAM_BOT_TOKEN=' '${HH}/.env' && ! grep -qiE 'anthropic|CLAUDE' '${HH}/.env'"
check "profile marker says gpt-only"                bash -c "[[ \"\$(head -n1 '${LIBD}/profile')\" == gpt-only ]]"
check "no ChatGPT login yet: unit not enabled"      bash -c "! grep -qE 'enable|restart' '${TDIR}/logs/systemctl.log'"

# --- (b) repeated install: same tree, no duplicated lines ----------------------------------------------------
run_install; RC=$?
check "repeat install: rc 0"                  test "$RC" -eq 0
check "repeat install: tree unchanged"        test "$(tree_hash)" = "$H1"
check "repeat install: still one cron line"   bash -c "[[ \$(cat '${CROND}'/* | grep -c -- '--nightly-flush') -eq 1 ]]"
check "repeat install: two unit files (agent, doctor)" bash -c "[[ \$(ls '${SYSD}' | paste -sd,) == hermes-gpt.service,hermes-richard.service ]]"
check "repeat install: claude still silent"   empty "${TDIR}/logs/claude.log"
printf 'anthropic' > "${HH}/cfgstore/model.provider"      # something drifted the provider behind the installer's back
run_install
check "repeat install: provider pinned back"  bash -c "[[ \"\$(cat '${HH}/cfgstore/model.provider')\" == openai-codex ]]"

printf 'claude-opus-5-5' > "${HH}/cfgstore/model.default"   # the stored model drifted to a non-GPT one
run_install
check "repeat install: non-GPT stored model put back" bash -c "[[ \"\$(cat '${HH}/cfgstore/model.default')\" == gpt-6.3-astra ]]"

# --- boundaries -----------------------------------------------------------------------------------------------
check "model: gpt-6.1-sol is GPT family"        gpt_only_model_ok gpt-6.1-sol
check "model: gpt-6.2-astra is GPT family"      gpt_only_model_ok gpt-6.2-astra
check "model: claude-opus-5-5 refused"          not gpt_only_model_ok claude-opus-5-5
check "model: alias opus refused"               not gpt_only_model_ok opus
check "model: alias sonnet refused"             not gpt_only_model_ok sonnet
check "model: empty refused"                    not gpt_only_model_ok ""
check "model: injection refused"                not gpt_only_model_ok 'gpt-6;rm -rf /'
H_BEFORE="$(tree_hash)"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" NEUROOTDEL_GPT_MODEL=claude-opus-5-5
  gpt_only_apply ) >/dev/null 2>&1
check "install with a Claude model: refused"    test $? -ne 0
check "install with a Claude model: no change"  test "$(tree_hash)" = "$H_BEFORE"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" NEUROOTDEL_GPT_MODEL=gpt-6.2-astra
  gpt_only_apply ) >/dev/null 2>&1
check "install with another GPT model: accepted" bash -c "[[ \"\$(cat '${HH}/cfgstore/model.default')\" == gpt-6.2-astra ]]"
check "SOUL states the chat boundary"           grep -q 'Движок не переключается из чата' "${HH}/SOUL.md"
guard_rc() { ( PROFILE=$1; profile_guard ) >/dev/null 2>&1; echo $?; }   # in THIS shell: sourced functions are not in a child bash
check "default run on a gpt-only server stops"  test "$(guard_rc default)" -ne 0
check "gpt-only run on the same server is fine" test "$(guard_rc gpt-only)" -eq 0
touch "${SYSD}/channel-jarvis.service"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >"${TDIR}/logs/foreign.out" 2>&1
check "gpt-only run on a Claude server stops"   test $? -ne 0
check "... and says why"                        grep -q 'already has the Claude stack' "${TDIR}/logs/foreign.out"
rm -f "${SYSD}/channel-jarvis.service"

printf '{"credential_pool":{"openai-codex":[{"x":1}],"anthropic":[{"x":1}]}}' > "${HH}/auth.json"
H_BEFORE="$(tree_hash)"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >"${TDIR}/logs/cred.out" 2>&1
check "foreign provider credential: install refused" test $? -ne 0
check "foreign provider credential: nothing written" test "$(tree_hash)" = "$H_BEFORE"
printf '{"credential_pool":{"openai-codex":[{"x":1}]}}' > "${HH}/auth.json"
run_install
check "only the openai-codex credential: install fine" test $? -eq 0
check "logged in: hermes-gpt enabled and started"      bash -c "grep -q 'enable hermes-gpt.service' '${TDIR}/logs/systemctl.log' && grep -q 'restart hermes-gpt.service' '${TDIR}/logs/systemctl.log'"
check "systemctl never touched a Claude unit"          bash -c "! sed 's/hermes-richard\.service//g' '${TDIR}/logs/systemctl.log' | grep -qE 'channel-|claude|richard'"
printf '{broken' > "${HH}/auth.json"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "unreadable auth.json: install refused (unknown is not clean)" test $? -ne 0
rm -f "${HH}/auth.json" "${HH}/.env"
printf 'GEMINI_API_KEY=x\n' >> "${HH}/.env"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "another provider's key in .env: install refused"  test $? -ne 0
sed -i '/GEMINI/d' "${HH}/.env"
printf '{"credential_pool":"invalid"}' > "${HH}/auth.json"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "auth.json of an unexpected shape: install refused" test $? -ne 0
printf '{"credential_pool":{"openai-codex":[{"x":1}]}}' > "${HH}/auth.json"
printf 'TOGETHER_API_KEY=x\n' >> "${HH}/.env"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "any unknown secret-shaped key in .env: install refused" test $? -ne 0
sed -i '/TOGETHER/d' "${HH}/.env"
rm -f "${HH}/auth.json" "${HH}/.env"
printf 'owner role, own words\n' > "${HH}/SOUL.md"      # the owner replaced the role and dropped the installer's phrase
run_install
check "owner-edited SOUL.md stays"                      same_as 'owner role, own words' "${HH}/SOUL.md"
check "... new text goes next to it"                    test -f "${HH}/SOUL.md.new-install"
rm -f "${HH}/SOUL.md" "${HH}/SOUL.md.new-install" "${HH}/SOUL.md.bak-install"
run_install
printf 'ANTHROPIC_API_KEY=x\n' >> "${HH}/.env"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "Anthropic key in .env: install refused"       test $? -ne 0
sed -i '/ANTHROPIC/d' "${HH}/.env"
run_install

# --- (c) uninstall: the tree returns to the start ---------------------------------------------------------------
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="bad"; gpt_only_precheck ) >/dev/null 2>&1
check "malformed bot token: refused in the precheck, before apt" test $? -ne 0
H_BEFORE="$(tree_hash)"
( export PATH="${TDIR}/shim:${PATH}" FAKE_UNIT_ACTIVE=1; gpt_only_uninstall ) >/dev/null 2>&1
check "uninstall: a unit that will not stop -> refused"  test $? -ne 0
# the plan journal is saved before the unit is stopped (r21), so a refused stop leaves that journal (a repeat resumes it) and nothing else
J0="$(dirname -- "$GUARD_LIB_DIR")/.$(basename -- "$GUARD_LIB_DIR").gpt-uninstall-plan"
check "uninstall: ... the journal of the started uninstall is there"  test -f "$J0"
[[ -f "$J0" ]] && mv -- "$J0" "${TDIR}/j0.aside"
H_AFTER="$(tree_hash)"
[[ -f "${TDIR}/j0.aside" ]] && mv -- "${TDIR}/j0.aside" "$J0"
check "uninstall: ... and nothing was removed (the journal aside)" test "$H_AFTER" = "$H_BEFORE"
# the login file and the .env that the earlier tests edited by hand are the owner's now: they stay, the test removes them by hand
rm -f "${HH}/auth.json" "${HH}/.env"
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >"${TDIR}/logs/uninstall.out" 2>&1
check "uninstall: rc 0"                         test $? -eq 0
check "uninstall: tree equals the pre-install tree" test "$(tree_hash)" = "$H0"
check "uninstall: owner file kept"              same_as 'owner file' "${FAKE_HOME}/.bashrc"
check "uninstall: claude still silent"          empty "${TDIR}/logs/claude.log"

# --- a first install refuses what it did not make, before any write ---------------------------------------------
H0b="$(tree_hash)"
mkdir -p "${HH}"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >"${TDIR}/logs/pre.out" 2>&1
check "existing ~/.hermes: first install refused"  test $? -ne 0
check "... and says it needs a clean server"       grep -q 'needs a clean server' "${TDIR}/logs/pre.out"
rmdir "${HH}"
check "... refusal wrote nothing"                  test "$(tree_hash)" = "$H0b"
( AGENT_HOME="${ROOT}/home dir"; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "path with a space: refused before writing"  test $? -ne 0
check "env NEUROOTDEL_PROFILE does not switch the profile" bash -c "[[ \"\$(NEUROOTDEL_PROFILE=gpt-only INSTALL_SH_SOURCED_FOR_TESTING=1 NEUROOTDEL_TEMPLATES_DIR='${REPO}/templates' bash -c 'source ${REPO}/install.sh; echo \$PROFILE' 2>/dev/null)\" == default ]]"

# a marker without the recorded paths (not written by this installer): both install and uninstall refuse, nothing changes
mkdir -p "$LIBD"; printf 'gpt-only\n' > "${LIBD}/profile"
check "bare marker: default already refuses"       test "$(guard_rc default)" -ne 0
H_BARE="$(tree_hash)"
run_install
check "bare marker: install refused"               test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "bare marker: uninstall refused"             test $? -ne 0
check "bare marker: nothing changed"               test "$(tree_hash)" = "$H_BARE"
rm -f "${LIBD}/profile"

# --- an interrupted install is a gpt-only server: default refuses it, uninstall clears it -------------------------
( _install_hermes_engine() { return 1; }; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "engine step fails: install stops"           test $? -ne 0
check "interrupted install: marker already there"  test -f "${LIBD}/profile"
check "interrupted install: default refuses"       test "$(guard_rc default)" -ne 0
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "interrupted install: uninstall works"       test $? -eq 0
check "interrupted install: tree back to the start" test "$(tree_hash)" = "$H0"

# --- (a) AGENT_HOME changed between install and uninstall: refuse, lose nothing --------------------------------------
HOME2="${ROOT}/home2"
mkdir -p "${HOME2}/.hermes" "${HOME2}/docs"
printf 'foreign hermes file\n' > "${HOME2}/.hermes/notes.txt"
printf 'foreign doc\n' > "${HOME2}/docs/a.md"
run_install
H_A1="$(tree_hash)"
( AGENT_HOME="$HOME2"; export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >"${TDIR}/logs/a.out" 2>&1
check "(a) uninstall with another AGENT_HOME: refused"      test $? -ne 0
check "(a) ... says the paths differ from the install"      grep -q 'differ from the install' "${TDIR}/logs/a.out"
check "(a) ... nothing changed anywhere (both homes, lib)"  test "$(tree_hash)" = "$H_A1"
check "(a) ... the foreign .hermes file is intact"          same_as 'foreign hermes file' "${HOME2}/.hermes/notes.txt"
( AGENT_HOME="$HOME2"; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "(a) install with another AGENT_HOME on the same lib dir: refused" test $? -ne 0
check "(a) ... nothing changed"                             test "$(tree_hash)" = "$H_A1"
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "(a) uninstall with the recorded paths works"         test $? -eq 0
rm -r "$HOME2"
check "(a) tree back to the start"                          test "$(tree_hash)" = "$H0"

# --- (b) cut between the marker and the state, on a lib dir this install creates --------------------------------
LIB_SAVE="$GUARD_LIB_DIR"
GUARD_LIB_DIR="${ROOT}/lib2"
printf 'foreign\n' > "${FAKE_HOME}/keep.txt"
H0c="$(tree_hash)"
cut_install() {   # $1 = a GPT_OWNERSHIP_FAULT item: the module fails (or the process dies) at that point
    (
        export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"
        export GPT_OWNERSHIP_FAULT="$1"
        gpt_only_apply
    ) >/dev/null 2>&1
}
cut_install "fail-before-rename@profile.state"   # nothing in the module writes a second state file: the install completes
RC_B1=$?
[[ -f "${GUARD_LIB_DIR}/profile" ]] && ( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "(b) cut at the state write: uninstall leaves the original tree" test "$(tree_hash)" = "$H0c"
cut_install "fail-before-marker-rename"
check "(b) cut at the marker write: install stops"          test $? -ne 0
check "(b) ... and leaves the original tree (no empty lib dir)" test "$(tree_hash)" = "$H0c"
check "(b) the foreign file survived"                       same_as foreign "${FAKE_HOME}/keep.txt"
rm -f "${FAKE_HOME}/keep.txt"
GUARD_LIB_DIR="$LIB_SAVE"

# --- round 4: ownership per resource, symlinked home, unreadable marker ----------------------------------------------
# H1: the install is cut BEFORE it makes anything of its own; later someone else puts files at the target paths.
( _install_hermes_engine() { return 1; }; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck && _gpt_ids && _gpt_own init --user "$AGENT_USER" ) >/dev/null 2>&1
mkdir -p "${HH}"; printf 'someone elses hermes\n' > "${HH}/own.txt"
printf '[Unit]\nDescription=someone elses\n' > "${SYSD}/hermes-gpt.service"
printf 'foreign lib\n' > "${LIBD}/guard.conf"
H_F1="$(sha256sum "${HH}/own.txt" "${SYSD}/hermes-gpt.service" "${LIBD}/guard.conf" | sha256sum)"
run_install
check "H1 foreign files at our targets after a cut install: install refused" test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >"${TDIR}/logs/h1.out" 2>&1
check "H1 uninstall succeeds"                                   test $? -eq 0
check "H1 ... foreign .hermes, unit and guard.conf byte-identical" test "$(sha256sum "${HH}/own.txt" "${SYSD}/hermes-gpt.service" "${LIBD}/guard.conf" | sha256sum)" = "$H_F1"
check "H1 ... the marker carries no entry for them, so nothing was named for removal" bash -c "! grep -q 'removed' '${TDIR}/logs/h1.out' || ! grep -E 'removed.*(own.txt|guard.conf|hermes-gpt)' '${TDIR}/logs/h1.out'"
check "H1 ... marker removed"                                   test ! -e "${LIBD}/profile"
rm -r "${HH}"; rm -f "${SYSD}/hermes-gpt.service" "${LIBD}/guard.conf"
check "H1 tree back to the start after removing the foreign files" test "$(tree_hash)" = "$H0"

# H2: AGENT_HOME that is (or goes through) a symlink is refused: the configured path must be the real one.
mkdir -p "${ROOT}/hA"; ln -s "${ROOT}/hA" "${ROOT}/homelink"
AGENT_HOME_SAVE="$AGENT_HOME"; AGENT_HOME="${ROOT}/homelink"
run_install; RC_H2=$?
check "H2 install under a symlinked home is refused"             test "$RC_H2" -ne 0
check "H2 ... says to give the real path"                        grep -q 'real path' "${TDIR}/logs/install.out"
check "H2 ... nothing was written behind the link"               test -z "$(ls -A "${ROOT}/hA")"
AGENT_HOME="$AGENT_HOME_SAVE"
rm "${ROOT}/homelink"; rm -r "${ROOT}/hA"
check "H2 tree back to the start"                               test "$(tree_hash)" = "$H0"

# H3: a marker that cannot be read is never replaced by a partial copy.
run_install
cp "${LIBD}/profile" "${TDIR}/marker.copy"
chmod 000 "${LIBD}/profile"
( _gpt_ids; _gpt_own mkdir --root home --rel somedir --mode 755 ) >/dev/null 2>&1
check "H3 unreadable marker: update refused"                    test $? -ne 0
chmod 644 "${LIBD}/profile"
check "H3 ... marker intact"                                    cmp -s "${LIBD}/profile" "${TDIR}/marker.copy"
check "H3 ... and nothing was made"                             test ! -e "${FAKE_HOME}/somedir"
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "H3 uninstall works afterwards, tree back to the start"   test "$(tree_hash)" = "$H0"

# --- round 5 ----------------------------------------------------------------------------------------------------------
# HIGH-1: a foreign running unit of our name is neither stopped nor disabled by the uninstall.
( _install_hermes_engine() { return 1; }; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck && _gpt_ids && _gpt_own init --user "$AGENT_USER" ) >/dev/null 2>&1
printf '[Unit]\nDescription=someone elses\n' > "${SYSD}/hermes-gpt.service"
L0=$(wc -l < "${TDIR}/logs/systemctl.log")
( export PATH="${TDIR}/shim:${PATH}" FAKE_UNIT_ACTIVE=1; gpt_only_uninstall ) >/dev/null 2>&1
check "R5-1 foreign active unit: uninstall rc 0"           test $? -eq 0
check "R5-1 ... no stop / disable of hermes-gpt was issued" bash -c "! tail -n +$((L0+1)) '${TDIR}/logs/systemctl.log' | grep -qE 'stop|disable'"
check "R5-1 ... the foreign unit file is intact"           grep -q 'someone elses' "${SYSD}/hermes-gpt.service"
rm -f "${SYSD}/hermes-gpt.service"
check "R5-1 tree back to the start"                         test "$(tree_hash)" = "$H0"

# HIGH-2: an update cut after the new sha is recorded and before the file is replaced is still our own file.
run_install
OPERATOR_TIMEZONE_SAVE="$OPERATOR_TIMEZONE"; OPERATOR_TIMEZONE="Europe/Berlin"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"
  export GPT_OWNERSHIP_FAULT="fail-before-rename@guard.conf"
  gpt_only_apply ) >/dev/null 2>&1
OPERATOR_TIMEZONE="$OPERATOR_TIMEZONE_SAVE"
run_install
check "R5-2 install after a cut update is accepted"        test $? -eq 0
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "R5-2 uninstall after it: tree back to the start"    test "$(tree_hash)" = "$H0"

# HIGH-3: the engine is cut after it made a part of ~/.hermes: the home is already marked, uninstall removes it.
( _install_hermes_engine() { mkdir -p "${HH}/hermes-agent/part"; printf x > "${HH}/hermes-agent/part/f"; die "engine cut"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R5-3 engine cut halfway: install stops"             test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}" KEEP_RESIDUE=1; gpt_only_uninstall ) >/dev/null 2>&1
check "R5-3 ... uninstall leaves only the unrecorded engine residue (never a wipe)" test "$(cd "$HH" && find . -type f ! -name .neurootdel-gpt-kept | sort | paste -sd,)" = "./hermes-agent/part/f"
rm -r "${HH}"
check "R5-3 tree back to the start once the residue is removed by hand" test "$(tree_hash)" = "$H0"

# HIGH-4: a directory that appears between the check and the claim is never adopted.
mkdir -p "${HH}"; printf 'foreign\n' > "${HH}/f.txt"
( export PATH="${TDIR}/shim:${PATH}"; _gpt_ids; _gpt_own init --user "$AGENT_USER"; _gpt_own mkdir --root home --rel .hermes --mode 700 ) >/dev/null 2>&1
check "R5-4 existing foreign dir: claim refused"           test $? -ne 0
check "R5-4 ... it holds no token and its file is intact"  bash -c "[[ \"\$(ls -A '${HH}')\" == f.txt ]] && cmp -s \"\$REFDIR/foreign\" '${HH}/f.txt'"
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "R5-4 ... uninstall keeps the foreign dir"           same_as foreign "${HH}/f.txt"
rm -r "${HH}"
check "R5-4 tree back to the start"                         test "$(tree_hash)" = "$H0"

# HIGH-5: a failed removal is an error: the marker stays and the next uninstall can finish.
run_install
H_R5="$(tree_hash)"
( export PATH="${TDIR}/shim:${PATH}" GPT_OWNERSHIP_FAULT="fail-before-unlink@plugin.yaml"; gpt_only_uninstall ) >"${TDIR}/logs/r55.out" 2>&1
check "R5-5 removal failure: uninstall fails"              test $? -ne 0
check "R5-5 ... the marker is still there"                 test -f "${LIBD}/profile"
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "R5-5 ... the next uninstall finishes, tree back to the start" test "$(tree_hash)" = "$H0"

# =============================== round 7 (Codex r7) =====================================================================
unin() { ( export PATH="${TDIR}/shim:${PATH}" "$@"; gpt_only_uninstall ) >"${TDIR}/logs/unin.out" 2>&1; }
H7="$(tree_hash)"

# HIGH-1: uninstall deletes only manifest files whose sha still matches; the owner's files are never touched.
run_install
printf 'owner note\n' > "${HH}/notes.txt"
printf 'owner edited role\n' > "${HH}/SOUL.md"
run_install
check "R7-1 repeat install after the owner's edits: rc 0"          test $? -eq 0
unin
check "R7-1 uninstall: rc 0"                                       test $? -eq 0
check "R7-1 owner's notes.txt survives byte-identical"             same_as 'owner note' "${HH}/notes.txt"
check "R7-1 owner's edited SOUL.md survives byte-identical"        same_as 'owner edited role' "${HH}/SOUL.md"
check "R7-1 only the owner's two files are left (our .new-install copy went)" test "$(cd "$HH" && find . -type f ! -path './hermes-agent/*' ! -path './cfgstore/*' ! -name .neurootdel-gpt-kept | LC_ALL=C sort | paste -sd,)" = "./SOUL.md,./notes.txt"
check "R7-1 the install's own files are gone (.env, token, marker)" bash -c "[[ ! -e '${HH}/.env' && ! -e '${HH}/.gpt-only-owner' && ! -e '${LIBD}/profile' ]]"
check "R7-1 the output says what was kept"                         grep -q 'Kept' "${TDIR}/logs/unin.out"
rm -r "$HH"
check "R7-1 tree back to the start once the owner removes his files" test "$(tree_hash)" = "$H7"

# HIGH-2: an error while checking or reading is a failure, never "absent" or "not ours"; the marker stays; a retry finishes.
run_install
( export PATH="${TDIR}/shim:${PATH}" GPT_OWNERSHIP_FAULT="fail-read@guard.conf"; gpt_only_uninstall ) >"${TDIR}/logs/r72.out" 2>&1
check "R7-2 sha read error: uninstall fails"                       test $? -ne 0
check "R7-2 ... the marker is kept"                                test -f "${LIBD}/profile"
check "R7-2 ... and nothing was removed (the check pass comes first)" bash -c "[[ -f '${LIBD}/guard.conf' && -f '${SYSD}/hermes-gpt.service' ]]"
unin
check "R7-2 ... the retry succeeds"                                test $? -eq 0
check "R7-2 ... and restores the original tree"                    test "$(tree_hash)" = "$H7"
run_install
chmod 000 "${HH}"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck ) >/dev/null 2>&1
check "R7-2 precheck: a failing check inside ~/.hermes is not 'absent'" test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >/dev/null 2>&1
check "R7-2 uninstall: a failing check of ~/.hermes fails, marker kept" bash -c "[[ -f '${LIBD}/profile' ]]"
chmod 755 "${HH}"
unin
check "R7-2 ... retry restores the original tree"                  test "$(tree_hash)" = "$H7"

# HIGH-3: a loaded unit of our name that is not our /etc file is never touched.
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" FAKE_FRAGMENT=/usr/lib/systemd/system/hermes-gpt.service; gpt_only_precheck ) >"${TDIR}/logs/r73.out" 2>&1
check "R7-3 foreign loaded unit: first install refused"            test $? -ne 0
run_install
L0=$(wc -l < "${TDIR}/logs/systemctl.log")
( export PATH="${TDIR}/shim:${PATH}" FAKE_FRAGMENT=/usr/lib/systemd/system/hermes-gpt.service; gpt_only_enable_services ) >/dev/null 2>&1
check "R7-3 enable on a foreign loaded unit: refused"              test $? -ne 0
check "R7-3 ... no enable / restart / disable was issued"          bash -c "! tail -n +$((L0+1)) '${TDIR}/logs/systemctl.log' | grep -qE ' (enable|restart|disable|stop)'"
L0=$(wc -l < "${TDIR}/logs/systemctl.log")
( export PATH="${TDIR}/shim:${PATH}" FAKE_RELOAD_FAIL=1; gpt_only_enable_services ) >/dev/null 2>&1
check "R7-3 a failing daemon-reload is not swallowed"              test $? -ne 0
check "R7-3 ... nothing was enabled after it"                      bash -c "! tail -n +$((L0+1)) '${TDIR}/logs/systemctl.log' | grep -qE ' (enable|restart)'"
L0=$(wc -l < "${TDIR}/logs/systemctl.log")
unin FAKE_FRAGMENT=/usr/lib/systemd/system/hermes-gpt.service FAKE_UNIT_ACTIVE=1
check "R7-3 uninstall with a foreign loaded unit: no stop / disable" bash -c "! tail -n +$((L0+1)) '${TDIR}/logs/systemctl.log' | grep -qE ' (stop|disable)'"
check "R7-3 ... and the tree is back (our own files were ours)"    test "$(tree_hash)" = "$H7"

# MEDIUM-1: one lock over the whole run: a second run refuses and changes nothing.
( flock -x 9; sleep 6 ) 9>"$GPT_LOCK_FILE" &
LOCKPID=$!
sleep 1
run_install
check "R7-4 install while another run holds the lock: refused"     test $? -ne 0
check "R7-4 ... nothing changed"                                   test "$(tree_hash)" = "$H7"
check "R7-4 ... the message says another run is in progress"       grep -q 'Another' "${TDIR}/logs/install.out"
wait "$LOCKPID"
run_install
check "R7-4 after the lock is released the install works"          test $? -eq 0
( flock -x 9; sleep 6 ) 9>"$GPT_LOCK_FILE" &
LOCKPID=$!
sleep 1
unin
check "R7-4 uninstall while locked: refused too"                   test $? -ne 0
check "R7-4 ... nothing changed (the install is still there)"      test -f "${LIBD}/profile"
wait "$LOCKPID"
unin
check "R7-4 uninstall works, tree back"                            test "$(tree_hash)" = "$H7"

# MEDIUM-2: an interrupted rmdir window is recoverable (the copy atomicity is R8-9).
run_install
( export PATH="${TDIR}/shim:${PATH}" GPT_OWNERSHIP_FAULT="fail-after-rmdir@.hermes/plugins/factcheck"; gpt_only_uninstall ) >/dev/null 2>&1
check "R7-5 a cut between the token and the rmdir: uninstall fails"  test $? -ne 0
check "R7-5 ... the marker is kept for the retry"                  test -f "${LIBD}/profile"
unin
check "R7-5 ... the retry finishes and restores the tree"          test "$(tree_hash)" = "$H7"

# MEDIUM-3: uninstall twice is fine.
run_install
unin
unin
check "R7-6 second uninstall: rc 0"                                test $? -eq 0
check "R7-6 ... says there is nothing to do"                       grep -qi 'nothing to' "${TDIR}/logs/unin.out"
check "R7-6 ... and changes nothing"                               test "$(tree_hash)" = "$H7"


# =============================== round 8 (Codex r8, Hermes probe) ============================================================
eval "_engine_orig() $(declare -f _install_hermes_engine | tail -n +2)"
H8="$(tree_hash)"
sha_of() { sha256sum -- "$1" | cut -d' ' -f1; }

# R8-1 (high): the first precheck of a clean install runs BEFORE the agent user exists: nothing may go through sudo -u.
( _gpt_user_exists() { return 1; }
  as_agent() { echo "sudo: unknown user ${AGENT_USER}" >&2; return 1; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck ) >"${TDIR}/logs/r81.out" 2>&1
check "R8-1 precheck before the agent user exists: rc 0 (no sudo -u on a missing user)" test $? -eq 0
check "R8-1 ... and it wrote nothing"                              test "$(tree_hash)" = "$H8"

# R8-2: an owner file next to ours survives every install, repeat and uninstall byte-identical (no snapshot ever names it).
run_install
printf 'owner note R8-2\n' > "${HH}/notes.txt"
N0=$(sha_of "${HH}/notes.txt")
( OPERATOR_TIMEZONE="Europe/Berlin"; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="fail-before-rename@guard.conf"; gpt_only_apply ) >"${TDIR}/logs/r82.out" 2>&1
check "R8-2 a cut in the middle of a repeat: the install stops (rc != 0)" test $? -ne 0
check "R8-2 ... notes.txt is byte-identical"                       test "$(sha_of "${HH}/notes.txt")" = "$N0"
run_install
check "R8-2 ... retry install: rc 0"                               test $? -eq 0
unin
check "R8-2 uninstall after the retries: rc 0"                     test $? -eq 0
check "R8-2 ... notes.txt survived byte-identical"                 test "$(sha_of "${HH}/notes.txt")" = "$N0"
rm -r "$HH"
check "R8-2 ... tree back to the start once notes.txt is removed"  test "$(tree_hash)" = "$H8"

# R8-3 (high): a symlink the engine makes (TAB / LF / .. in its target) is never recorded, so it cannot forge an entry or leave the home.
mkdir -p "${TDIR}/outside"; printf 'precious\n' > "${TDIR}/outside/precious.txt"
P0=$(sha_of "${TDIR}/outside/precious.txt")
( _install_hermes_engine() { _engine_orig
      ln -s "x"$'\n'"M"$'\t'"f"$'\t'"${P0}"$'\t'"${HH}/../../../outside/precious.txt" "${HH}/evil-nl"
      ln -s "a"$'\t'"b" "${HH}/evil-tab"
      ln -s ../outside "${HH}/evil-dotdot"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R8-3 install with hostile symlinks: rc 0"                   test $? -eq 0
check "R8-3 ... none of them is in the marker"                     bash -c "! grep -q 'evil' '${LIBD}/profile'"
unin
check "R8-3 uninstall: rc 0"                                       test $? -eq 0
check "R8-3 outside/precious.txt survived byte-identical"          test "$(sha_of "${TDIR}/outside/precious.txt")" = "$P0"
rm -f "${HH}/evil-nl" "${HH}/evil-tab" "${HH}/evil-dotdot"; rm -r "$HH" 2>/dev/null
check "R8-3 tree back to the start"                                test "$(tree_hash)" = "$H8"
# a hand-forged manifest line with .. in the path
run_install
printf 'M\thome\tf\t%s\t-\t../../../outside/precious.txt\n' "$P0" >> "${LIBD}/profile"
unin
check "R8-3 a forged manifest path with .. stops the uninstall"    test $? -ne 0
check "R8-3 a manifest path with .. is never deleted"              test "$(sha_of "${TDIR}/outside/precious.txt")" = "$P0"
sed -i '/outside\/precious/d' "${LIBD}/profile"
unin
rm -r "$HH"
# an intermediate directory replaced by a symlink to a copy outside
run_install
cp -r "${HH}/plugins" "${TDIR}/outside/plugins-copy"
O_PLUG="$(cd "${TDIR}/outside/plugins-copy" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -c1-16)"
rm -r "${HH}/plugins"; ln -s "${TDIR}/outside/plugins-copy" "${HH}/plugins"
unin
check "R8-3 a symlinked managed subdir: uninstall fails, nothing behind it is touched" test $? -ne 0
check "R8-3 files behind a symlinked managed subdir survive byte-identical" test "$(cd "${TDIR}/outside/plugins-copy" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -c1-16)" = "$O_PLUG"
rm -f "${HH}/plugins"
unin
rm -r "$HH" "${TDIR}/outside"
check "R8-3 tree back to the start (all hand cleanup done)"        test "$(tree_hash)" = "$H8"

# R8-4 (high): a failed read of the marker / a sha / a directory is a failure: the marker stays, nothing foreign goes, a retry finishes.
read_err_case() {   # <label> <setup run in the uninstall subshell> <undo run before the retry>
    run_install
    printf 'owner R8-4 %s\n' "$1" > "${HH}/notes.txt"; local n0; n0=$(sha_of "${HH}/notes.txt")
    ( eval "$2"; export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >"${TDIR}/logs/r84.out" 2>&1
    check "R8-4 ${1}: uninstall fails"                              test $? -ne 0
    check "R8-4 ${1}: the marker is kept"                           test -f "${LIBD}/profile" -o -e "${LIBD}/profile"
    check "R8-4 ${1}: notes.txt byte-identical"                     test "$(sha_of "${HH}/notes.txt")" = "$n0"
    eval "$3"
    unin
    check "R8-4 ${1}: the retry succeeds"                           test $? -eq 0
    check "R8-4 ${1}: notes.txt still byte-identical after the retry" test "$(sha_of "${HH}/notes.txt")" = "$n0"
    rm -r "$HH"
    check "R8-4 ${1}: tree back to the start"                       test "$(tree_hash)" = "$H8"
}
read_err_case "marker read error" 'chmod 000 "${LIBD}/profile"' 'chmod 644 "${LIBD}/profile"'
read_err_case "sha read error" 'export GPT_OWNERSHIP_FAULT="fail-read@plugin.yaml"' ':'
read_err_case "directory read error" 'chmod 000 "${HH}/plugins"' 'chmod 755 "${HH}/plugins"'

# R8-5 (high): the module never overwrites what is not the installer's (edited, or unrecorded).
run_install
printf 'owner edited plugin\n' > "${HH}/plugins/factcheck/plugin.yaml"
E0=$(sha_of "${HH}/plugins/factcheck/plugin.yaml")
run_install
check "R8-5 repeat install after the owner edited a plugin file: rc 0" test $? -eq 0
check "R8-5 ... the edited plugin file is byte-identical"          test "$(sha_of "${HH}/plugins/factcheck/plugin.yaml")" = "$E0"
printf 'owner file\n' > "${HH}/plugins/owner.txt"; W0=$(sha_of "${HH}/plugins/owner.txt")
( export PATH="${TDIR}/shim:${PATH}"; _gpt_ids; _gpt_own write --root home --rel .hermes/plugins/owner.txt --src "${TEMPLATES_DIR}/hermes-gpt.service" --mode 644 ) >/dev/null 2>&1
check "R8-5 a write on an unrecorded existing file: refused"       test $? -ne 0
check "R8-5 ... that file is byte-identical"                       test "$(sha_of "${HH}/plugins/owner.txt")" = "$W0"
unin
check "R8-5 uninstall: rc 0"                                       test $? -eq 0
check "R8-5 ... the edited plugin file survived (Kept)"            test "$(sha_of "${HH}/plugins/factcheck/plugin.yaml")" = "$E0"
check "R8-5 ... the unrecorded owner file survived"                test "$(sha_of "${HH}/plugins/owner.txt")" = "$W0"
rm -r "$HH"
check "R8-5 tree back to the start"                                test "$(tree_hash)" = "$H8"

# R8-6 (medium): a failing restart / enable / disable fails the run.
run_install
printf '{"credential_pool":{"openai-codex":[{"x":1}]}}' > "${HH}/auth.json"
( export PATH="${TDIR}/shim:${PATH}" FAKE_FAIL_VERB=restart; gpt_only_enable_services ) >/dev/null 2>&1
check "R8-6 restart fails: the run fails"                          test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}" FAKE_FAIL_VERB=enable; gpt_only_enable_services ) >/dev/null 2>&1
check "R8-6 enable fails: the run fails"                           test $? -ne 0
rm -f "${HH}/auth.json" "${HH}/.env"
( export PATH="${TDIR}/shim:${PATH}" FAKE_FAIL_VERB=disable; gpt_only_enable_services ) >/dev/null 2>&1
check "R8-6 disable --now fails (no login yet): the run fails"     test $? -ne 0
( export PATH="${TDIR}/shim:${PATH}" FAKE_FAIL_VERB=disable; gpt_only_uninstall ) >/dev/null 2>&1
check "R8-6 uninstall: disable fails -> uninstall fails"           test $? -ne 0
check "R8-6 ... the marker is kept and nothing was removed"        bash -c "[[ -f '${LIBD}/profile' && -f '${SYSD}/hermes-gpt.service' ]]"
unin
check "R8-6 ... the retry removes everything"                      test "$(tree_hash)" = "$H8"

# R8-7 (medium): a marker that cannot be saved stays byte-identical, never a marker made of the new entries only.
run_install
M0=$(sha_of "${LIBD}/profile")
( _gpt_ids; export GPT_OWNERSHIP_FAULT="fail-before-marker-rename"; printf 'x\n' > "${TDIR}/x.src"
  _gpt_own write --root home --rel .hermes/new-after.txt --src "${TDIR}/x.src" --mode 644 ) >/dev/null 2>&1
check "R8-7 the marker cannot be saved: the write fails"           test $? -ne 0
check "R8-7 ... the marker is byte-identical"                      test "$(sha_of "${LIBD}/profile")" = "$M0"
check "R8-7 ... and the file was not written"                      test ! -e "${HH}/new-after.txt"
unin
rm -r "$HH" 2>/dev/null

# R8-8 (medium): killed between mkdir and the end of the claim: the directory cannot be proven ours, so the retry refuses and
# leaves it; once the owner removes it the install works.
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="crash-after-mkdir@.hermes"; gpt_only_apply ) >/dev/null 2>&1
check "R8-8 killed right after mkdir: the install stopped"         test $? -ne 0
check "R8-8 ... an empty ~/.hermes is there, recorded as an intent" bash -c "[[ -d '${HH}' && -z \"\$(ls -A '${HH}')\" ]] && grep -q 'intent' '${LIBD}/profile'"
run_install
check "R8-8 the retry refuses (the directory cannot be proven to be ours)" test $? -ne 0
check "R8-8 ... and says why"                                      grep -q 'cut short\|proven' "${TDIR}/logs/install.out"
check "R8-8 ... the empty directory is untouched"                  test -d "${HH}"
rmdir "${HH}"
run_install
check "R8-8 once the owner removes it the retry install: rc 0"     test $? -eq 0
unin
check "R8-8 uninstall: tree back to the start"                     test "$(tree_hash)" = "$H8"

# R8-9 (medium): the .bak-install copy is atomic: the engine leaves its default SOUL.md, the copy is cut before it lands.
( _install_hermes_engine() { _engine_orig; printf 'engine default role\n' > "${HH}/SOUL.md"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="fail-before-backup-link@SOUL.md"; gpt_only_apply ) >"${TDIR}/logs/r89.out" 2>&1
RC9=$?
check "R8-9 the install reached the copy of the default role"      grep -q 'injected fault at before-backup-link' "${TDIR}/logs/r89.out"
check "R8-9 ... and failed"                                        test "$RC9" -ne 0
check "R8-9 a cut copy never leaves a partial .bak-install"        bash -c "[[ ! -e '${HH}/SOUL.md.bak-install' ]]"
check "R8-9 ... and no temp file stays behind"                     bash -c "[[ -z \"\$(ls -A '${HH}' | grep -F 'tmp')\" ]]"
check "R8-9 ... the engine's SOUL.md is untouched"                 same_as 'engine default role' "${HH}/SOUL.md"
unin
rm -r "$HH" 2>/dev/null
check "R8-9 the cut install is removed, tree back"                 test "$(tree_hash)" = "$H8"

# =============================== round 10 (Codex r9 findings + Hermes 747-752): ownership accounting ===================
# Behavioural tests: they say what must hold on disk, not how. Both the cut mechanisms of the old shell code and the module's
# fault points are set where a cut is needed, each implementation reacts to its own.
H10="$(tree_hash)"
STATE_D="${FAKE_HOME}/.claude-lab/shared/state/hermes-auditor-reset"
cut_at_mkdir() {   # $1 = before | after: the install dies right before / right after it makes ~/.hermes
    (
        if [[ "$1" == after ]]; then
            as_agent() { if [[ "$1" == mkdir && "${!#}" == "${HH}" ]]; then "$@"; exit 9; fi; "$@"; }
            export GPT_OWNERSHIP_FAULT="crash-after-mkdir@.hermes"
        else
            as_agent() { if [[ "$1" == mkdir && "${!#}" == "${HH}" ]]; then exit 9; fi; "$@"; }
            export GPT_OWNERSHIP_FAULT="crash-before-mkdir@.hermes"
        fi
        export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply
    ) >/dev/null 2>&1
}
rm_all_home() { rm -rf -- "${HH:?}" "${DH:?}" "${FAKE_HOME:?}/.claude-lab" 2>/dev/null; }

# (a) high: a retry never writes through a symlink standing where ~/.hermes was
cut_at_mkdir after
mkdir -p "${TDIR}/out10a"
rm -r "${HH}" 2>/dev/null; ln -s "${TDIR}/out10a" "${HH}"
run_install
check "R10-a ~/.hermes became a symlink to an outside dir: the retry refuses"   test $? -ne 0
check "R10-a ... the outside dir stays empty"                      test -z "$(ls -A "${TDIR}/out10a")"
rm -f "${HH}"; unin; rm_all_home; rm -r "${TDIR}/out10a"
check "R10-a tree back to the start"                               test "$(tree_hash)" = "$H10"

# (b) high: a symlinked plugins dir never lets a repeat overwrite the files behind it
run_install
mkdir -p "${TDIR}/out10b"; cp -r "${HH}/plugins/." "${TDIR}/out10b/"
O10B="$(cd "${TDIR}/out10b" && find . -type f -printf '%p %i ' -exec sha256sum {} \; | LC_ALL=C sort | sha256sum | cut -c1-16)"
rm -r "${HH}/plugins"; ln -s "${TDIR}/out10b" "${HH}/plugins"
run_install
check "R10-b symlinked plugins dir: the repeat refuses"            test $? -ne 0
check "R10-b ... files behind the link: same inodes, same bytes"   test "$(cd "${TDIR}/out10b" && find . -type f -printf '%p %i ' -exec sha256sum {} \; | LC_ALL=C sort | sha256sum | cut -c1-16)" = "$O10B"
rm -f "${HH}/plugins"; unin; rm_all_home; rm -r "${TDIR}/out10b"
check "R10-b tree back to the start"                               test "$(tree_hash)" = "$H10"

# (c) high: a read error on .env stops the install, .env is not rewritten
run_install
sed -i 's/^TELEGRAM_BOT_TOKEN=.*/TELEGRAM_BOT_TOKEN=999000999:ownerOwnerOwnerOwnerOwnerOwner12/' "${HH}/.env"
E10="$(sha_of "${HH}/.env")"
(   as_agent() { if [[ "$1" == xargs || "$1" == sha256sum ]]; then cat >/dev/null 2>&1; echo "sha256sum: ${HH}/.env: Input/output error" >&2; return 1; fi; "$@"; }
    export GPT_OWNERSHIP_FAULT="fail-read@.env"
    export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R10-c .env cannot be read: the install stops"               test $? -ne 0
check "R10-c ... .env bytes unchanged"                             test "$(sha_of "${HH}/.env")" = "$E10"
unin; rm_all_home
check "R10-c tree back to the start"                               test "$(tree_hash)" = "$H10"

# (d) high: after a successful update the old file no longer counts as ours
run_install
cp "${FAKE_HOME}/../lib/guard.conf" "${TDIR}/guard.A" 2>/dev/null || cp "${LIBD}/guard.conf" "${TDIR}/guard.A"
OPERATOR_NAME_SAVE="$OPERATOR_NAME"; OPERATOR_NAME="Boris"
run_install
check "R10-d repeat with another owner name: rc 0"                 test $? -eq 0
check "R10-d ... guard.conf now holds the new name"                grep -q 'OWNER_NAME="Boris"' "${LIBD}/guard.conf"
cp "${TDIR}/guard.A" "${LIBD}/guard.conf"
run_install
check "R10-d owner put the OLD guard.conf back: a repeat leaves it" cmp -s "${TDIR}/guard.A" "${LIBD}/guard.conf"
unin
check "R10-d ... and the uninstall leaves it too"                  cmp -s "${TDIR}/guard.A" "${LIBD}/guard.conf"
OPERATOR_NAME="$OPERATOR_NAME_SAVE"
rm -f "${LIBD}/guard.conf"; rm_all_home
check "R10-d tree back to the start"                               test "$(tree_hash)" = "$H10"

# (e) high (Hermes 747-752): runtime files in the state dir are deleted only if the installer wrote them
run_install
printf 'owner STOP\n' > "${STATE_D}/STOP"; printf 'owner log\n' > "${STATE_D}/reset.log"
printf 'owner lock\n' > "${STATE_D}/run.lock"; printf 'owner fp\n' > "${STATE_D}/flushed-fp"; printf '3\n' > "${STATE_D}/flush-fails"
S10="$(cd "${STATE_D}" && sha256sum STOP reset.log run.lock flushed-fp flush-fails | sha256sum)"
unin
check "R10-e uninstall: rc 0"                                      test $? -eq 0
check "R10-e owner's STOP, reset.log, run.lock, flushed-fp, flush-fails survive byte-identical" test "$(cd "${STATE_D}" && sha256sum STOP reset.log run.lock flushed-fp flush-fails | sha256sum)" = "$S10"
rm_all_home
check "R10-e tree back to the start"                               test "$(tree_hash)" = "$H10"

# (f) high: a file that appears while the installer runs is not claimed
run_install
(   _install_hermes_engine() { _engine_orig; printf 'owner made me during the run\n' > "${HH}/appeared-during-run.txt"; }
    export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R10-f repeat install with a file appearing meanwhile: rc 0" test $? -eq 0
unin
check "R10-f the file that appeared survives the uninstall"        same_as 'owner made me during the run' "${HH}/appeared-during-run.txt"
rm_all_home
check "R10-f tree back to the start"                               test "$(tree_hash)" = "$H10"

# (g) high: an unreadable marker is an error, never "no marker"
run_install
chmod 000 "${LIBD}/profile"
( PROFILE=default; profile_guard ) >/dev/null 2>&1
check "R10-g unreadable marker: profile_guard with the default profile fails" test $? -ne 0
chmod 644 "${LIBD}/profile"
( PROFILE=default; profile_guard ) >/dev/null 2>&1
check "R10-g ... readable again: the guard refuses the default profile as before" test $? -ne 0
unin; rm_all_home

# M-a: the precheck before the agent user exists never goes through sudo -u
rm -f "${TDIR}/as_agent.calls"
( _gpt_user_exists() { return 1; }
  as_agent() { echo "$*" >> "${TDIR}/as_agent.calls"; echo "sudo: unknown user ${AGENT_USER}" >&2; return 1; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck ) >/dev/null 2>&1
check "R10-Ma precheck before the user exists: rc 0"               test $? -eq 0
check "R10-Ma ... zero calls of as_agent"                          test ! -s "${TDIR}/as_agent.calls"

# M-b: killed after the record of the directory and before the mkdir: the retry finishes
cut_at_mkdir before
check "R10-Mb killed before the mkdir: nothing of ~/.hermes is there" test ! -e "${HH}"
run_install
check "R10-Mb the retry install: rc 0"                             test $? -eq 0
unin; rm_all_home
check "R10-Mb tree back to the start"                              test "$(tree_hash)" = "$H10"

# M-c: a repeat under set -e after the owner edited an engine-made file
run_install
printf 'owner-line\n' >> "${HH}/cfgstore/plugins"
( set -e; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R10-Mc repeat under set -e after an edit of an engine file: rc 0" test $? -eq 0
unin; rm_all_home

# M-d: a link target ending in a newline is not confused with the owner's link of the same visible name
( _install_hermes_engine() { _engine_orig; ln -s $'foo\n' "${HH}/lnk"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
rm "${HH}/lnk"; ln -s foo "${HH}/lnk"
unin
check "R10-Md the owner's link survives the uninstall"             test -L "${HH}/lnk"
rm_all_home

# M-e: an error while checking at uninstall is an error
run_install
chmod 000 "${HH}/plugins/factcheck"
unin
check "R10-Me unreadable plugin dir: uninstall fails"              test $? -ne 0
check "R10-Me ... the marker stays"                                test -e "${LIBD}/profile"
chmod 755 "${HH}/plugins/factcheck"
unin
check "R10-Me ... the retry succeeds"                              test $? -eq 0
rm_all_home
check "R10-Me tree back to the start"                              test "$(tree_hash)" = "$H10"

# Python 3.8+ is checked before any change
PYBAD="${TDIR}/py-old"; printf '#!/usr/bin/env bash\n[[ "$1" == "-c" ]] && exit 1\nexit 1\n' > "$PYBAD"; chmod +x "$PYBAD"
for PYX in "${TDIR}/no-such-python" "$PYBAD"; do
    ( export GPT_PYTHON="$PYX" PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >"${TDIR}/logs/py.out" 2>&1
    RCP=$?
    check "R10-py ($(basename "$PYX")): install refused cleanly"      test "$RCP" -ne 0
    check "R10-py ... says Python 3.8 is needed"                      grep -q 'Python 3.8' "${TDIR}/logs/py.out"
    check "R10-py ... nothing changed"                                test "$(tree_hash)" = "$H10"
done
run_install
( export GPT_PYTHON="${TDIR}/no-such-python"; unin )
unin GPT_PYTHON="${TDIR}/no-such-python"
check "R10-py uninstall without Python: refused"                   test $? -ne 0
check "R10-py ... the install is still there"                      test -e "${LIBD}/profile"
unin; rm_all_home
check "R10-py tree back to the start"                              test "$(tree_hash)" = "$H10"

# the module is the one that does the accounting: a clean install leaves manifest lines, an uninstall leaves none of ours
run_install
check "R10-mod the marker holds manifest lines"                    grep -q $'^M\t' "${LIBD}/profile"
unin; rm_all_home

# byte-for-byte: failure, retry, uninstall -- foreign files intact, own files gone only when unchanged
run_install
printf 'owner note\n' > "${HH}/notes.txt"; printf 'owner state\n' > "${STATE_D}/STOP"
printf 'owner edited unit\n' >> "${SYSD}/hermes-gpt.service"
FB="$(sha256sum "${HH}/notes.txt" "${STATE_D}/STOP" "${SYSD}/hermes-gpt.service" "${FAKE_HOME}/.bashrc" | sha256sum)"
( OPERATOR_TIMEZONE="Europe/Berlin"; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="fail-before-rename@guard.conf"; gpt_only_apply ) >/dev/null 2>&1
check "R10-bytes a cut repeat fails"                               test $? -ne 0
run_install
unin
check "R10-bytes after failure, retry and uninstall the foreign and edited files are byte-identical" test "$(sha256sum "${HH}/notes.txt" "${STATE_D}/STOP" "${SYSD}/hermes-gpt.service" "${FAKE_HOME}/.bashrc" | sha256sum)" = "$FB"
check "R10-bytes ... the unchanged own files are gone"             bash -c "[[ ! -e '${LIBD}/guard.conf' && ! -e '${HH}/.env' && ! -e '${HH}/plugins' && ! -e '${LIBD}/profile' && ! -e '${CROND}/'*gpt-memory ]]"
rm_all_home; rm -f "${SYSD}/hermes-gpt.service"
check "R10-bytes tree back to the start once the owner removes his files" test "$(tree_hash)" = "$H10"

# =============================== round 11 (Codex r10: 8 high, 3 medium; Hermes: short writes) ===========================
# Each case is a reproduction first (it must fail on the code of round 10) and the check that the fix holds. Hostile or failing
# syscalls come from tests/helpers/gpt_ownership_shim (R11_* variables), cuts from the old shell overrides and GPT_OWNERSHIP_FAULT.
H11="$(tree_hash)"
SHIM11="${REPO}/tests/helpers/gpt_ownership_shim"
STATE_D="${FAKE_HOME}/.claude-lab/shared/state/hermes-auditor-reset"
rm_all_home() { rm -rf -- "${HH:?}" "${DH:?}" "${FAKE_HOME:?}/.claude-lab" 2>/dev/null; }
cut_at_mkdir() {   # $1 = before | after
    (
        if [[ "$1" == after ]]; then
            as_agent() { if [[ "$1" == mkdir && "${!#}" == "${HH}" ]]; then "$@"; exit 9; fi; "$@"; }
            export GPT_OWNERSHIP_FAULT="crash-after-mkdir@.hermes"
        else
            as_agent() { if [[ "$1" == mkdir && "${!#}" == "${HH}" ]]; then exit 9; fi; "$@"; }
            export GPT_OWNERSHIP_FAULT="crash-before-mkdir@.hermes"
        fi
        export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply
    ) >/dev/null 2>&1
}
shim_install() { ( export PYTHONPATH="$SHIM11" "$@"; run_install ); }   # run_install with R11_* variables set
shim_unin()    { ( export PYTHONPATH="$SHIM11"; unin "$@" ); }

# 1 (high): an intent record is no proof that the installer made a directory
cut_at_mkdir before
mkdir -p "${HH}"
run_install; RC=$?
check "R11-1 intent record, then a foreign empty ~/.hermes appears: the retry refuses" test "$RC" -ne 0
check "R11-1 ... the foreign directory is still there"             test -d "${HH}"
unin KEEP_RESIDUE=1
check "R11-1 ... and an uninstall leaves it"                       test -d "${HH}"
rmdir "${HH}"; unin; rm_all_home
check "R11-1 tree back to the start"                               test "$(tree_hash)" = "$H11"
cut_at_mkdir after
run_install; RC=$?
check "R11-1b killed right after mkdir (made by us, unproven): the retry refuses and says why" test "$RC" -ne 0
check "R11-1b ... the empty directory is left alone"               test -d "${HH}"
unin KEEP_RESIDUE=1
check "R11-1b ... an uninstall leaves it too"                      test -d "${HH}"
rmdir "${HH}"; run_install
check "R11-1b ... after the owner removes it the install works"    test $? -eq 0
unin; rm_all_home

# 2 (high): a parent directory that another process creates first is never claimed
( export PYTHONPATH="$SHIM11" R11_MKDIR_RACE=".claude-lab"; run_install ) 
check "R11-2 a parent created by someone else at the same moment: the install stops" test $? -ne 0
unin
check "R11-2 the foreign directory survives the uninstall"         test -d "${FAKE_HOME}/.claude-lab"
rm_all_home
check "R11-2 tree back to the start"                               test "$(tree_hash)" = "$H11"

# 3 (high): an unfinished write, or a backup somebody else made, gives no right to delete
run_install
sed 's#Asia/Bangkok#Europe/Berlin#' "${LIBD}/guard.conf" > "${TDIR}/guard.B"
( OPERATOR_TIMEZONE="Europe/Berlin"; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="fail-before-rename@guard.conf"; gpt_only_apply ) >/dev/null 2>&1
cp "${TDIR}/guard.B" "${LIBD}/guard.conf.foreign"; mv "${LIBD}/guard.conf.foreign" "${LIBD}/guard.conf"
unin
check "R11-3 a foreign file with the content of an unfinished write survives the uninstall" cmp -s "${TDIR}/guard.B" "${LIBD}/guard.conf"
rm -f "${LIBD}/guard.conf"; rm_all_home
( _install_hermes_engine() { _engine_orig; printf 'engine default role\n' > "${HH}/SOUL.md"; }
  export PYTHONPATH="$SHIM11" R11_APPEAR='SOUL.md.bak-install|engine default role\n'
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
unin KEEP_RESIDUE=1
check "R11-3b a backup that somebody else made first is not removed by the uninstall" same_as 'engine default role' "${HH}/SOUL.md.bak-install"
rm_all_home

# 4 (high): the ownership of .env is tied to the object the installer published
run_install
cp "${HH}/.env" "${TDIR}/env.same"; cp "${TDIR}/env.same" "${HH}/.env.foreign"; mv "${HH}/.env.foreign" "${HH}/.env"
unin
check "R11-4 a foreign file with the same bytes as our .env (other inode) survives the uninstall" cmp -s "${TDIR}/env.same" "${HH}/.env"
rm_all_home
eval "_auditor_env_real() $(declare -f _auditor_env | tail -n +2)"
( _auditor_env() { _auditor_env_real "$@"; printf 'foreign env\n' > "$1/.env"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
FEV=0; grep -q 'foreign env' "${HH}/.env" 2>/dev/null && FEV=1
unin
check "R11-4b a .env replaced right after the write is not deleted (nothing to check once the installer has no shell writer)" bash -c "[[ $FEV -eq 0 ]] || cmp -s \"\$REFDIR/foreign_env\" '${HH}/.env'"
rm_all_home

# 5 (high): the root of the agent home is opened without following a symlink swapped in at the last moment
mkdir -p "${TDIR}/out11"
( export PYTHONPATH="$SHIM11" R11_SWAP_OPEN="${FAKE_HOME}|${TDIR}/out11"; run_install )
check "R11-5 the home directory swapped for a symlink during the run: the install stops" test $? -ne 0
check "R11-5 ... nothing was written behind the link"              test -z "$(ls -A "${TDIR}/out11")"
rm -f "${FAKE_HOME}"; [[ -d "${FAKE_HOME}.aside" ]] && mv "${FAKE_HOME}.aside" "${FAKE_HOME}"
unin; rm_all_home; rm -r "${TDIR}/out11"
check "R11-5 tree back to the start"                               test "$(tree_hash)" = "$H11"

# 6 (high): a marker whose directory cannot be checked is an error, not "no marker"
mkdir -p "${TDIR}/noacc/lib"; chmod 000 "${TDIR}/noacc"
( GUARD_LIB_DIR="${TDIR}/noacc/lib"; PROFILE=default; profile_guard ) >/dev/null 2>&1
check "R11-6 lib dir behind an unreadable parent: the guard fails"  test $? -ne 0
( GUARD_LIB_DIR="${TDIR}/noacc/lib"; export PATH="${TDIR}/shim:${PATH}"; gpt_only_uninstall ) >"${TDIR}/logs/r116.out" 2>&1
check "R11-6 ... an uninstall fails instead of 'nothing to do'"    test $? -ne 0
chmod 755 "${TDIR}/noacc"; rm -r "${TDIR}/noacc"

# 7 (high): nothing is replaced or deleted that changed after the check
( export PYTHONPATH="$SHIM11" R11_APPEAR='guard.conf|foreign guard\n'; run_install )
check "R11-7a a foreign guard.conf appearing before the publish: the install stops" test $? -ne 0
check "R11-7a ... it is byte-identical"                            same_as 'foreign guard' "${LIBD}/guard.conf"
unin; rm -f "${LIBD}/guard.conf"; rm_all_home
run_install
shim_unin R11_SWAP_FILE='guard.conf|foreign swapped\n'
check "R11-7b a file swapped for a foreign one just before the delete: the foreign file survives" same_as 'foreign swapped' "${LIBD}/guard.conf"
rm -f "${LIBD}/guard.conf"; rm_all_home
run_install
OPERATOR_TIMEZONE_SAVE="$OPERATOR_TIMEZONE"; OPERATOR_TIMEZONE="Europe/Berlin"
( export PYTHONPATH="$SHIM11" R11_SWAP_DST='guard.conf|foreign update\n' GPT_OWNERSHIP_FAULT="swap-before-exchange@guard.conf"
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
OPERATOR_TIMEZONE="$OPERATOR_TIMEZONE_SAVE"
check "R11-7c a file swapped for a foreign one just before an update replaces it: the foreign file survives" same_as 'foreign update' "${LIBD}/guard.conf"
rm -f "${LIBD}/guard.conf"; unin; rm_all_home

# 8 (high, Hermes): short writes never publish an incomplete file
( export PYTHONPATH="$SHIM11" R11_SHORT_WRITE=3; run_install )
check "R11-8 writes of 3 bytes at a time: the install completes"   test $? -eq 0
check "R11-8 ... every file is complete (lib files and plugin files equal the sources)" bash -c "cmp -s '${REPO}/lib/gpt-only/guard_conf.py' '${LIBD}/guard_conf.py' && cmp -s '${REPO}/lib/hermes-memory-flush.py' '${LIBD}/hermes-memory-flush.py' && cmp -s '${REPO}/templates/hermes-plugins/factcheck/plugin.yaml' '${HH}/plugins/factcheck/plugin.yaml' && cmp -s '${REPO}/lib/hermes-session-reset.py' '${LIBD}/hermes-session-reset.py'"
shim_unin R11_SHORT_WRITE=3
check "R11-8 ... and the uninstall (a complete marker) removes it all" test "$(tree_hash)" = "$H11"
rm_all_home
( export PYTHONPATH="$SHIM11" R11_ZERO_WRITE=1; run_install )
check "R11-8 a write that returns 0: the install fails, no loop"   test $? -ne 0
check "R11-8 ... and publishes no file of ours"                    bash -c "[[ ! -e '${LIBD}/guard_conf.py' && ! -e '${SYSD}/hermes-gpt.service' ]]"
unin; rm_all_home

# 10 (medium): a failing step of the role or the cron is not swallowed
( render_template() { return 1; }; set -e; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R11-10 the role cannot be rendered: the install stops"      test $? -ne 0
check "R11-10 ... and no empty SOUL.md was published"              test ! -e "${HH}/SOUL.md"
unin; rm_all_home
( mktemp() { [[ "${FUNCNAME[1]}" == _gpt_cron ]] && return 1; command mktemp "$@"; }; set -e; export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R11-10 the cron text cannot be prepared: the install stops" test $? -ne 0
check "R11-10 ... and no empty cron file was published"            bash -c "[[ -z \"\$(find '${CROND}' -type f)\" ]]"
unin; rm_all_home

# 11 (medium): a FIFO where a credentials file is expected is a refusal, never a hang
mkdir -p "${HH}"; mkfifo "${HH}/auth.json"
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_precheck ) >/dev/null 2>&1 &
PPID11=$!
( sleep 12; kill "$PPID11" 2>/dev/null ) >/dev/null 2>&1 &
WD11=$!
wait "$PPID11" 2>/dev/null; RC11=$?
kill "$WD11" 2>/dev/null; wait "$WD11" 2>/dev/null
check "R11-11 FIFO instead of auth.json: refused (rc != 0), not hung (rc 143)" bash -c "[[ $RC11 -ne 0 && $RC11 -ne 143 ]]"
pkill -P "$$" -x cat 2>/dev/null
rm -f "${HH}/auth.json"; rmdir "${HH}" 2>/dev/null
check "R11-11 tree back to the start"                              test "$(tree_hash)" = "$H11"

# =============================== round 12 (Codex r11, judged against the threat model) =================================
# In the model: I/O errors, cuts at any point, links that already exist, the owner's normal concurrent edits, the root/user boundary.
# Each case below is a reproduction first (red on a9fbbd0) and the check that the fix holds.
H12="$(tree_hash)"
SHIM11="${REPO}/tests/helpers/gpt_ownership_shim"
rm_all_home() { rm -rf -- "${HH:?}" "${DH:?}" "${FAKE_HOME:?}/.claude-lab" 2>/dev/null; }
shim_install() { ( export PYTHONPATH="$SHIM11" "$@"; run_install ); }
shim_unin()    { ( export PYTHONPATH="$SHIM11"; unin "$@" ); }

# H1: a symlink in the configured path of a root is refused (the configured path must be the real one)
mkdir -p "${ROOT}/hA"; ln -s "${ROOT}/hA" "${ROOT}/homelink"
( AGENT_HOME="${ROOT}/homelink"; run_install )
check "R12-H1 AGENT_HOME is a symlink: the install refuses"        test $? -ne 0
check "R12-H1 ... nothing was written behind it"                   test -z "$(ls -A "${ROOT}/hA")"
( AGENT_HOME="${ROOT}/homelink"; unin ); rm -f "${ROOT}/homelink"; rm -r "${ROOT}/hA"; rm_all_home
mkdir -p "${ROOT}/libreal"; ln -s "${ROOT}/libreal" "${ROOT}/liblink"
( GUARD_LIB_DIR="${ROOT}/liblink"; run_install )
check "R12-H1 the lib dir is a symlink: the install refuses"       test $? -ne 0
check "R12-H1 ... nothing was written behind it"                   test -z "$(ls -A "${ROOT}/libreal")"
rm -f "${ROOT}/liblink"; rm -r "${ROOT}/libreal"; unin; rm_all_home
check "R12-H1 tree back to the start"                              test "$(tree_hash)" = "$H12"

# H4: an error after the exchange never deletes the object that was displaced
run_install
OPERATOR_TIMEZONE_SAVE="$OPERATOR_TIMEZONE"; OPERATOR_TIMEZONE="Europe/Berlin"
shim_install R11_EIO_OPEN='.guard.conf.tmp.'
RC=$?
OPERATOR_TIMEZONE="$OPERATOR_TIMEZONE_SAVE"
check "R12-H4 a read error right after the exchange: the install fails" test "$RC" -ne 0
check "R12-H4 ... the displaced guard.conf (old content) is still there" bash -c "grep -rqF 'OWNER_TIMEZONE=\"Asia/Bangkok\"' '${LIBD}'"
unin; rm -f "${LIBD}"/.guard.conf* "${LIBD}/guard.conf"; rm_all_home

# H6: an edit of .env by the owner between our read and our write is not lost
run_install
shim_install R11_EDIT_AT_OPEN='.env|3|OWNER_NOTE=keepme\n'
check "R12-H6 owner edit between the read and the write of .env survives" grep -q 'OWNER_NOTE=keepme' "${HH}/.env"
unin; rm_all_home

# H7: the foreign SOUL.md always keeps a copy, and an uninstall never deletes that copy
( _install_hermes_engine() { _engine_orig; printf 'engine default role\n' > "${HH}/SOUL.md"; printf 'owner older backup\n' > "${HH}/SOUL.md.bak-install"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
check "R12-H7 a different backup is already there: the original SOUL.md is still kept somewhere" any_same 'engine default role' "${HH}" 'SOUL.md*'
check "R12-H7 ... and the owner's older backup is untouched"       same_as 'owner older backup' "${HH}/SOUL.md.bak-install"
unin KEEP_RESIDUE=1
check "R12-H7 ... after the uninstall the original is still there" any_same 'engine default role' "${HH}" 'SOUL.md*'
rm_all_home
( _install_hermes_engine() { _engine_orig; printf 'engine default role\n' > "${HH}/SOUL.md"; }
  export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G"; gpt_only_apply ) >/dev/null 2>&1
unin KEEP_RESIDUE=1
check "R12-H7 plain case: the copy of the foreign SOUL.md survives the uninstall" same_as 'engine default role' "${HH}/SOUL.md.bak-install"
rm_all_home

# H8: an error while the uninstall checks an object is a failure, the marker stays, a retry finishes
run_install
shim_unin R11_EIO_OPEN='.guard.conf.rm.'
check "R12-H8 a read error on the object being removed: uninstall fails" test $? -ne 0
check "R12-H8 ... the marker is kept"                              test -e "${LIBD}/profile"
check "R12-H8 ... the object is back under its name"               test -s "${LIBD}/guard.conf"
unin
check "R12-H8 ... the retry finishes: tree back to the start"      test "$(tree_hash)" = "$H12"

# H9: the lib dir is removed only if it is the directory this install made
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib3"
run_install
mv "${ROOT}/lib3" "${ROOT}/lib3.orig"; mkdir "${ROOT}/lib3"; cp "${ROOT}/lib3.orig/profile" "${ROOT}/lib3/profile"
unin
check "R12-H9 a different (empty) directory under the lib dir name is not removed" test -d "${ROOT}/lib3"
rm -rf "${ROOT}/lib3" "${ROOT}/lib3.orig"; GUARD_LIB_DIR="$LIB_SAVE"; rm_all_home
rm -f "${SYSD}"/hermes-gpt.service "${SYSD}"/hermes-richard.service "${CROND}"/*gpt-memory 2>/dev/null
check "R12-H9 tree back to the start"                              test "$(tree_hash)" = "$H12"

# M3: the lock file is never followed through a symlink and never truncated
printf 'precious\n' > "${TDIR}/victim"; ln -s "${TDIR}/victim" "${TDIR}/lock.link"
( GPT_LOCK_FILE="${TDIR}/lock.link"; run_install )
check "R12-M3 lock file is a symlink: the install refuses"         test $? -ne 0
check "R12-M3 ... the file behind it is intact"                    same_as precious "${TDIR}/victim"
printf 'keep\n' > "${TDIR}/lock.plain"
( GPT_LOCK_FILE="${TDIR}/lock.plain"; run_install )
check "R12-M3 an existing lock file keeps its content"             same_as keep "${TDIR}/lock.plain"
unin; rm_all_home

# M4: a SOUL.md published but not yet confirmed (cut) is taken over by the retry
( export PATH="${TDIR}/shim:${PATH}" NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="$TOKEN_G" GPT_OWNERSHIP_FAULT="crash-after-publish@SOUL.md"; gpt_only_apply ) >/dev/null 2>&1
check "R12-M4 cut right after the SOUL.md publish"                 test $? -ne 0
run_install
check "R12-M4 the retry install: rc 0"                             test $? -eq 0
unin
check "R12-M4 uninstall: tree back to the start"                   test "$(tree_hash)" = "$H12"

# =============================== round 13 (Codex r12b: an exact journal of an interrupted removal, no name search) ==============
# Each case is a reproduction first (H2/H6/H7/M4 red on 3742c5d, H5/H8/H9/M5 red on the r12 working copy) and the check that the fix holds.
H13="$(tree_hash)"
one_of() { find "$1" -maxdepth 1 -name "$2" | head -n 1; }

# H2: an interrupt right after the exchange keeps the displaced (old) object
run_install
cp "${LIBD}/guard.conf" "${TDIR}/guard.conf.ref"
OPERATOR_TIMEZONE_SAVE="$OPERATOR_TIMEZONE"; OPERATOR_TIMEZONE="Europe/Berlin"
( export GPT_OWNERSHIP_FAULT="intr-after-exchange@guard.conf"; run_install )
RC=$?
OPERATOR_TIMEZONE="$OPERATOR_TIMEZONE_SAVE"
check "R13-H2 an interrupt right after the exchange: the install fails"  test "$RC" -ne 0
D13="$(one_of "$LIBD" '.guard.conf.tmp.*')"
check "R13-H2 ... the displaced old guard.conf is kept, byte-identical"  bash -c "[[ -n '$D13' ]] && cmp -s '${TDIR}/guard.conf.ref' '$D13'"
unin; rm -f "${LIBD}"/.guard.conf* "${LIBD}/guard.conf"; rm_all_home

# H6 / H9: a lib dir this install made (the marker is the only file in it). It is checked BEFORE the marker goes; a failure or a cut
# there leaves the marker at its path; a failing final rmdir puts the marker back; in every case the retry finishes.
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib4"
run_install
cp "${GUARD_LIB_DIR}/profile" "${TDIR}/profile.ref"
unin GPT_OWNERSHIP_FAULT="fail-lib-check@lib"
check "R13-H6 a failing lib-dir check: uninstall fails"                  test $? -ne 0
check "R13-H6 ... the marker is at its path, byte-identical"             cmp -s "${TDIR}/profile.ref" "${GUARD_LIB_DIR}/profile"
unin GPT_OWNERSHIP_FAULT="crash-lib-check@lib"
check "R13-H6 a crash at the lib-dir check: uninstall dies"              test $? -ne 0
check "R13-H6 ... the marker is still at its path (the dir was not moved)" cmp -s "${TDIR}/profile.ref" "${GUARD_LIB_DIR}/profile"
unin GPT_OWNERSHIP_FAULT="fail-lib-rmdir@lib"
check "R13-H9 the lib dir cannot be removed: uninstall fails"            test $? -ne 0
check "R13-H9 ... the uninstall journal keeps the state for the retry (r14: the marker is gone, the plan is not)" \
    test -f "$(dirname -- "$GUARD_LIB_DIR")/.$(basename -- "$GUARD_LIB_DIR").gpt-uninstall-plan"
unin
check "R13-H6 the retry finishes: the lib dir this install made is gone" test ! -e "${GUARD_LIB_DIR}"
GUARD_LIB_DIR="$LIB_SAVE"
rm_all_home
check "R13-H6 tree back to the start"                                    test "$(tree_hash)" = "$H13"

# H7: a foreign object swapped in just before the delete and a restore that fails: nothing is lost, the run fails, a retry puts it back
run_install
shim_unin R11_SWAP_FILE='guard.conf|foreign swapped\n' GPT_OWNERSHIP_FAULT="fail-restore@guard.conf"
check "R13-H7 the restore of a foreign object fails: uninstall fails"    test $? -ne 0
check "R13-H7 ... the marker is kept"                                    test -f "${LIBD}/profile"
Q13="$(one_of "$LIBD" '.guard.conf.rm.*')"
check "R13-H7 ... the foreign object is kept under its private name"     bash -c "[[ -n '$Q13' ]]"
check "R13-H7 ... byte-identical"                                        same_as 'foreign swapped' "${Q13:-/nonexistent}"
unin
check "R13-H7 the retry puts the foreign object back under its name"     same_as 'foreign swapped' "${LIBD}/guard.conf"
rm -f "${LIBD}/guard.conf"; rm_all_home

# M5/H5: cut after the move, then the original name is taken by a new object and the moved one is foreign: both stay, the marker stays, explicit refusal
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
check "R13-H5 a cut right after the move aside: uninstall dies"          test $? -ne 0
Q13="$(one_of "$LIBD" '.guard.conf.rm.*')"
check "R13-H5 ... the object is under a private name"                    bash -c "[[ -n '$Q13' && ! -e '${LIBD}/guard.conf' ]]"
printf 'foreign moved aside\n' > "$Q13"
printf 'new owner file\n' > "${LIBD}/guard.conf"
unin
check "R13-M5 the name is taken and the moved object is foreign: uninstall refuses (exit 4)"  test $? -eq 4
check "R13-M5 ... the message names both paths"                          bash -c "grep -qF '$Q13' '${TDIR}/logs/unin.out' && grep -qF '${LIBD}/guard.conf' '${TDIR}/logs/unin.out'"
check "R13-M5 ... the marker stays"                                      test -f "${LIBD}/profile"
check "R13-M5 ... the moved object is intact"                            same_as 'foreign moved aside' "$Q13"
check "R13-M5 ... the new object is intact"                              same_as 'new owner file' "${LIBD}/guard.conf"
unin
check "R13-M5 a repeat sees the same state and refuses again (exit 4)"   test $? -eq 4
rm -f "$Q13" "${LIBD}/guard.conf"
unin
check "R13-M5 once the owner has resolved it the retry finishes"         test "$(tree_hash)" = "$H13"

# M5 (kept path, our own object): the moved object is OURS and the name is taken: ours goes, the new object stays
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
printf 'new owner file\n' > "${LIBD}/guard.conf"
unin
check "R13-M5 a moved object that is ours and a taken name: uninstall finishes" test $? -eq 0
check "R13-M5 ... the new object is intact"                              same_as 'new owner file' "${LIBD}/guard.conf"
check "R13-M5 ... nothing is left under a private name"                  test -z "$(one_of "$LIBD" '.guard.conf.rm.*')"
rm -f "${LIBD}/guard.conf"; rm_all_home

# H5 (directory): the same for a directory that was moved aside
run_install
unin GPT_OWNERSHIP_FAULT='crash-after-rename@.hermes/plugins/factcheck$'
check "R13-H5 dir: a cut right after the directory was moved aside"      test $? -ne 0
P13="${HH}/plugins"
Q13="$(one_of "$P13" '.factcheck.rm.*')"
check "R13-H5 dir: it sits under a private name"                         bash -c "[[ -n '$Q13' ]]"
rmdir "$Q13"; mkdir "$Q13"; printf 'foreign dir content\n' > "${Q13}/f.txt"
mkdir "${P13}/factcheck"; printf 'new dir content\n' > "${P13}/factcheck/g.txt"
unin
check "R13-H5 dir: the name is taken and the moved dir is foreign: refuses (exit 4)" test $? -eq 4
check "R13-H5 dir: the message names both paths"                         bash -c "grep -qF '$Q13' '${TDIR}/logs/unin.out' && grep -qF '${P13}/factcheck' '${TDIR}/logs/unin.out'"
check "R13-H5 dir: the moved dir content is intact"                      same_as 'foreign dir content' "${Q13}/f.txt"
check "R13-H5 dir: the new dir content is intact"                        same_as 'new dir content' "${P13}/factcheck/g.txt"
check "R13-H5 dir: the marker stays"                                     test -f "${LIBD}/profile"
rm -rf "$Q13" "${P13}/factcheck"
unin
check "R13-H5 dir: once resolved the retry finishes"                     test -z "$(find "$LIBD" -mindepth 1 -maxdepth 1 -name 'profile')"
rm_all_home

# H5: a cut after the note was written and before the move: the retry clears the note and finishes
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-journal@guard.conf"
check "R13-H5 a cut between the note and the move: uninstall dies"       test $? -ne 0
unin
check "R13-H5 ... the retry finishes: tree back to the start"            test "$(tree_hash)" = "$H13"
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
unin
check "R13-H5 a cut after the move: the retry removes our own object, tree back" test "$(tree_hash)" = "$H13"

# H8: a lookalike of the private name is never touched and never put back as the managed file
run_install
rm -f "${LIBD}/guard.conf"
printf 'personal one\n' > "${LIBD}/.guard.conf.rm.personal"
printf 'personal two\n' > "${LIBD}/.guard.conf.rm.0123456789"
unin
check "R13-H8 uninstall with lookalike names around: rc 0"               test $? -eq 0
check "R13-H8 ... the file with a free-form suffix is untouched"         same_as 'personal one' "${LIBD}/.guard.conf.rm.personal"
check "R13-H8 ... the file with a hex-looking suffix is untouched"       same_as 'personal two' "${LIBD}/.guard.conf.rm.0123456789"
check "R13-H8 ... neither was put back as guard.conf"                    test ! -e "${LIBD}/guard.conf"
rm -f "${LIBD}"/.guard.conf.rm.*; rm_all_home
check "R13 tree back to the start"                                       test "$(tree_hash)" = "$H13"

# M4: a failing second grep over the .env lines stops the install
(
    _gpt_own() { case "$*" in *auth.json*) return 1 ;; *.env*) printf 'GEMINI_API_KEY=x\n' ;; esac; }
    grep() { if [[ "$1" == -viE ]]; then return 2; fi; command grep "$@"; }
    die() { echo "died: $*" >&2; exit 1; }
    _gpt_creds_check
) >/dev/null 2>&1
check "R13-M4 the credentials grep fails (rc 2): the check stops"       test $? -ne 0

# =============================== round 14 (Codex r13: a durable PLAN journal of the uninstall, outside profile and lib) ==========
# The red part (H6/H7/H10 and M6 red on the r13 working copy) first, then every transition of the plan cut and killed.
H14="$(tree_hash)"
jpath() { printf '%s/.%s.gpt-uninstall-plan' "$(dirname -- "$GUARD_LIB_DIR")" "$(basename -- "$GUARD_LIB_DIR")"; }
pending_rm() {   # $1 = rel in root lib: a DURABLE record still says the removal of $1 is unfinished (r13: RMPEND, r14: a todo step)
    grep -qP "^RMPEND=lib\t${1//./\\.}\t" "${GUARD_LIB_DIR}/profile" 2>/dev/null \
        || grep -qP "^S\ttodo\tf\tlib\t[^\t]*\t[^\t]*\t[^\t]*\t${1//./\\.}\t" "$(jpath)" 2>/dev/null
}

# H6: an fsync error right after the marker is removed (lib dir this install made): the state survives and the retry finishes
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib14a"
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK='profile'
check "R14-H6 an fsync error right after the marker went: uninstall fails"     test $? -ne 0
unin
check "R14-H6 ... the retry finishes: the lib dir this install made is gone"   test ! -e "$GUARD_LIB_DIR"
check "R14-H6 ... and no journal is left"                                      test ! -e "$(jpath)"
[[ -d "$GUARD_LIB_DIR" ]] && rm -rf -- "${GUARD_LIB_DIR:?}"
GUARD_LIB_DIR="$LIB_SAVE"; rm_all_home
check "R14-H6 tree back to the start"                                          test "$(tree_hash)" = "$H14"

# H7: a cut inside an older link()/unlink() put-back: the foreign object under both names (one inode). The retry finishes it by itself.
run_install
shim_unin R11_SWAP_FILE='guard.conf|foreign swapped\n' GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
check "R14-H7 a foreign object moved aside, then a cut: uninstall dies"        test $? -ne 0
Q14="$(one_of "$LIBD" '.guard.conf.rm.*')"
check "R14-H7 ... it sits under the private name, byte-identical"              same_as 'foreign swapped' "${Q14:-/nonexistent}"
[[ -n "$Q14" ]] && ln "$Q14" "${LIBD}/guard.conf"
unin
check "R14-H7 both names on one inode: the retry finishes (rc 0, no refusal)"  test $? -eq 0
check "R14-H7 ... the foreign object is at its name, byte-identical"           same_as 'foreign swapped' "${LIBD}/guard.conf"
check "R14-H7 ... nothing is left under a private name"                        test -z "$(one_of "$LIBD" '.guard.conf.rm.*')"
check "R14-H7 ... the uninstall is complete (no marker, no journal)"           bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
rm -f "${LIBD}/guard.conf" "${LIBD}"/.guard.conf.rm.*; [[ -f "${LIBD}/profile" ]] && unin; rm_all_home
check "R14-H7 tree back to the start"                                          test "$(tree_hash)" = "$H14"

# H10: the record of a removal is not cleared before the removal is durable (a directory fsync error right after the unlink)
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK='.guard.conf.rm.'
check "R14-H10 a directory fsync error right after the removal: uninstall fails" test $? -ne 0
check "R14-H10 ... the removal is still recorded as unfinished"                pending_rm guard.conf
unin
check "R14-H10 ... the retry finishes: tree back to the start"                 test "$(tree_hash)" = "$H14"

# --- the plan journal: where it is, what a pending one blocks, the conflict keeps it ------------------------------------------------
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib14b"         # a lib dir this install makes: the marker and lib steps are planned
printf 'owner data\n' > "${REFDIR}/r14owner"
printf 'owner file\n' > "${REFDIR}/r14bashrc"
cut_setup() {   # install; then the owner puts a file into a plugin dir the install made (that dir and its parents are put back)
    run_install
    cp "${REFDIR}/r14owner" "${HH}/plugins/factcheck/owner.txt"
}
cut_clean() { rm_all_home; [[ -e "$GUARD_LIB_DIR" ]] && rm -rf -- "${GUARD_LIB_DIR:?}"; rm -f -- "$(jpath)" "$(jpath).new"; }
owner_ok() { cmp -s "${REFDIR}/r14owner" "${HH}/plugins/factcheck/owner.txt" && cmp -s "${REFDIR}/r14bashrc" "${FAKE_HOME}/.bashrc"; }
kill_at() {   # [VAR=value ...]: run the uninstall in the background, wait for its wait point, kill the Python process with SIGKILL
    local sync="${TDIR}/r14.sync" pid="" bg i
    rm -f "$sync"
    ( export PATH="${TDIR}/shim:${PATH}" GPT_OWNERSHIP_SYNC="$sync" "$@"; gpt_only_uninstall ) >"${TDIR}/logs/kill.out" 2>&1 &
    bg=$!
    for ((i = 0; i < 600; i++)); do [[ -s "$sync" ]] && break; sleep 0.05; done
    [[ -s "$sync" ]] && pid=$(cat "$sync")
    [[ -n "$pid" ]] && kill -9 "$pid"
    wait "$bg"
    KILL_RC=$?
    KILLED=0
    [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null && KILLED=1
    return 0
}

# the reference: an uninterrupted uninstall of the same setup, traced
cut_setup
: > "${TDIR}/r14.trace"
unin GPT_OWNERSHIP_TRACE="${TDIR}/r14.trace"
check "R14 an uninterrupted uninstall of the reference setup: rc 0"         test $? -eq 0
HREF="$(tree_hash)"
NEV="$(wc -l < "${TDIR}/r14.trace")"
check "R14 ... the owner's files are byte-identical"                       owner_ok
check "R14 ... no journal is left"                                          bash -c "[[ ! -e '$(jpath)' && ! -e '$(jpath).new' ]]"
check "R14 ... the plan has transitions to cut (${NEV} traced events)"      test "$NEV" -ge 20
cut_clean

# the order of durability, read from the trace of the reference run
python3 -I - "${TDIR}/r14.trace" "$(dirname -- "$GUARD_LIB_DIR")" > "${TDIR}/logs/r14order.out" 2>&1 <<'PY'
import os, sys
ev = []
for line in open(sys.argv[1]):
    k, _, d = line.rstrip("\n").partition(" ")
    ev.append((k, d))
jdir = os.path.realpath(sys.argv[2])
rp = lambda p: os.path.realpath(p)
errs = []
def first(k, d):
    return next((i for i, e in enumerate(ev) if e == (k, d)), None)
pw, pr, pd = first("journal-write", "plan"), first("journal-rename", "plan"), first("journal-durable", "plan")
muts = [i for i, (k, _) in enumerate(ev) if k == "mutate"]
if None in (pw, pr, pd) or not pw < pr < pd:
    errs.append("the plan is not written, renamed and made durable in that order")
else:
    if not any(k == "fsync-dir" and rp(d) == jdir for k, d in ev[pr:pd]):
        errs.append("the journal directory is not fsynced before the plan counts as durable")
    if not muts or muts[0] < pd:
        errs.append("a change happens before the plan is durable")
steps, prev = 0, pd if pd is not None else 0
for i, (k, d) in enumerate(ev):
    if k == "journal-write" and d.startswith("step:"):
        seg = ev[prev + 1:i]
        last = {}
        for j, (k2, d2) in enumerate(seg):
            if k2 == "mutate":
                last[os.path.dirname(rp(d2.split(" ")[-1]))] = j
        for dd, j in last.items():
            if not any(k3 == "fsync-dir" and rp(d3) == dd for k3, d3 in seg[j + 1:]):
                errs.append("%s is marked done before the change in %s was fsynced" % (d, dd))
        nxt = next((x for x in range(i, len(ev)) if ev[x] == ("journal-durable", d)), None)
        if nxt is None or any(ev[x][0] == "mutate" for x in range(i, nxt)):
            errs.append("%s: a change happens before its mark is durable" % d)
        steps += 1
    if k == "journal-durable":
        prev = i
ju = first("journal-unlink", "journal")
lastdur = max([i for i, (k, _) in enumerate(ev) if k == "journal-durable"] or [-1])
if ju is None or ju < lastdur or any(i > ju for i in muts):
    errs.append("the journal is not removed last")
elif not any(k == "fsync-dir" and rp(d) == jdir for k, d in ev[ju + 1:]):
    errs.append("the removal of the journal is not fsynced")
if steps < 10:
    errs.append("only %d step marks" % steps)
print("steps=%d events=%d" % (steps, len(ev)))
for e in errs:
    print("ORDER: " + e)
sys.exit(1 if errs else 0)
PY
check "R14-FSYNC plan durable before the first change, each step fsynced before its mark, journal removed last" test $? -eq 0
NSTEPS="$(sed -n 's/^steps=\([0-9]*\).*/\1/p' "${TDIR}/logs/r14order.out")"

# where the journal lives: next to the lib dir (outside it and outside the marker); the plan is there before anything changes
snap() { ( cd "$ROOT" && find . -mindepth 1 ! -name '*.gpt-uninstall-plan*' \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum ); }
cut_setup
S14="$(snap)"
kill_at GPT_OWNERSHIP_FAULT="wait-after-plan@plan"
check "R14-J SIGKILL right after the plan is durable: the uninstall stops"   bash -c "[[ $KILL_RC -ne 0 && $KILLED -eq 1 ]]"
check "R14-J ... the journal is at <parent of lib>/.<lib>.gpt-uninstall-plan" test -f "$(jpath)"
check "R14-J ... it is outside the lib dir"                                 test -z "$(find "$GUARD_LIB_DIR" -name '*gpt-uninstall-plan*')"
check "R14-J ... it names every step with exact names and identities"       bash -c "grep -qP '^S\ttodo\tf\tlib\t[0-9a-f]{64}\t[0-9]+:[0-9]+\t\.guard\.conf\.rm\.[0-9a-f]{10}\tguard\.conf\t' '$(jpath)'"
check "R14-J ... nothing else changed yet (marker and files in place)"      test "$(snap)" = "$S14"
run_install
check "R14-J a new install while the journal is pending: refused"           test $? -ne 0
check "R14-J ... the refusal names the journal"                            grep -qF "$(jpath)" "${TDIR}/logs/install.out"
unin
check "R14-J the retry finishes the plan: same tree as an uninterrupted run" test "$(tree_hash)" = "$HREF"
check "R14-J ... the owner's files are byte-identical"                     owner_ok
cut_clean

# a conflict of two different objects keeps both AND the journal, exit 4, and the repeat refuses the same way
cut_setup
shim_unin R11_SWAP_FILE='guard.conf|foreign moved\n' GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
Q14="$(one_of "$GUARD_LIB_DIR" '.guard.conf.rm.*')"
printf 'new owner file\n' > "${GUARD_LIB_DIR}/guard.conf"
unin
check "R14-C a foreign moved object and a taken name: exit 4"              test $? -eq 4
check "R14-C ... the message names both paths"                             bash -c "grep -qF '$Q14' '${TDIR}/logs/unin.out' && grep -qF '${GUARD_LIB_DIR}/guard.conf' '${TDIR}/logs/unin.out'"
check "R14-C ... the moved object is byte-identical"                       same_as 'foreign moved' "${Q14:-/nonexistent}"
check "R14-C ... the new object is byte-identical"                         same_as 'new owner file' "${GUARD_LIB_DIR}/guard.conf"
check "R14-C ... the journal stays"                                        test -f "$(jpath)"
unin
check "R14-C the repeat refuses the same way (exit 4), the journal stays"  bash -c "[[ $? -eq 4 && -f '$(jpath)' ]]"
rm -f -- "$Q14" "${GUARD_LIB_DIR}/guard.conf"
unin
check "R14-C once resolved the retry finishes: same tree as an uninterrupted run" test "$(tree_hash)" = "$HREF"
cut_clean

# every transition: the uninstall dies right after its n-th traced event (each change, journal write, rename, fsync), then the retry
CUT_BAD=""; CUT_RC=""
for ((n = 1; n <= NEV; n++)); do
    cut_setup
    rm -f "${TDIR}/r14.cut1" "${TDIR}/r14.cnt1"
    unin GPT_OWNERSHIP_CUT_AT="$n" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r14.cut1" GPT_OWNERSHIP_CUT_COUNT="${TDIR}/r14.cnt1"
    [[ $? -ne 0 ]] && grep -q "^cut ${n} " "${TDIR}/r14.cut1" 2>/dev/null || CUT_RC+=" $n"
    unin
    { [[ $? -eq 0 && "$(tree_hash)" == "$HREF" ]] && owner_ok; } || CUT_BAD+=" $n"
    cut_clean
done
check "R14-CUT all ${NEV} single cuts stop the run"                         test -z "$CUT_RC"
check "R14-CUT ... and the retry ends at the uninterrupted result, owner bytes intact (bad:${CUT_BAD:- none})" test -z "$CUT_BAD"

# double cuts: SIGKILL (the process kills itself with signal 9) after event n, then the retry is cut after event m, then the last run
# finishes. Each cut is proven on its own (r15 N3): its exit status AND the cut record GPT_OWNERSHIP_CUT_MARK names the event that fired.
# A retry that has fewer than m events at all is counted apart, and only with its proof (r16 N6): rc 0, no cut record, its trace file
# (made empty before the run) holds fewer than m events, AND the tree right after it already is the uninterrupted result with the owner's
# bytes intact. A missing or empty trace on its own proves nothing.
dbl_short_ok() {   # $1 = rc of the retry, $2 = m
    [[ "$1" -eq 0 && ! -e "${TDIR}/r14.cut2" && -f "${TDIR}/r14.t2" ]] && [[ "$(wc -l < "${TDIR}/r14.t2")" -lt "$2" ]] \
        && [[ "$(tree_hash)" == "$HREF" ]] && owner_ok
}
cut_setup
rm -f "${TDIR}/r14.cnt1"; unin GPT_OWNERSHIP_CUT_AT="5:kill" GPT_OWNERSHIP_CUT_COUNT="${TDIR}/r14.cnt1"
rm -f "${TDIR}/r14.cut2"; : > "${TDIR}/r14.t2"
check "R16-N6 CUT2: a retry that ran nothing (rc 0, no cut record, empty trace) is not taken for a short retry" not dbl_short_ok 0 6
unin; cut_clean
DBL_BAD=""; DBL_BOTH=0; DBL_SHORT=0
for ((n = 1; n <= NEV; n++)); do
    m=$(( (n * 7) % 6 + 1 ))
    cut_setup
    rm -f "${TDIR}/r14.cut1" "${TDIR}/r14.cut2" "${TDIR}/r14.cnt1" "${TDIR}/r14.cnt2"; : > "${TDIR}/r14.t2"
    unin GPT_OWNERSHIP_CUT_AT="${n}:kill" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r14.cut1" GPT_OWNERSHIP_CUT_COUNT="${TDIR}/r14.cnt1"; rc1=$?
    unin GPT_OWNERSHIP_CUT_AT="$m" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r14.cut2" GPT_OWNERSHIP_TRACE="${TDIR}/r14.t2" GPT_OWNERSHIP_CUT_COUNT="${TDIR}/r14.cnt2"; rc2=$?
    if [[ $rc1 -eq 0 ]] || ! grep -q "^cut ${n}:kill " "${TDIR}/r14.cut1" 2>/dev/null; then
        DBL_BAD+=" ${n}(first cut unproven)"
    elif [[ $rc2 -ne 0 ]] && grep -q "^cut ${m} " "${TDIR}/r14.cut2" 2>/dev/null; then
        DBL_BOTH=$((DBL_BOTH + 1))
    elif dbl_short_ok "$rc2" "$m"; then
        DBL_SHORT=$((DBL_SHORT + 1))
    else
        DBL_BAD+=" ${n}(second cut unproven)"
    fi
    unin
    { [[ $? -eq 0 && "$(tree_hash)" == "$HREF" ]] && owner_ok; } || DBL_BAD+=" $n"
    cut_clean
done
check "R14-CUT2 ${NEV} double cuts: ${DBL_BOTH} with both cuts proven, ${DBL_SHORT} whose retry had fewer than m events (proven by rc 0, its trace and the reference tree); all end at the uninterrupted result (bad:${DBL_BAD:- none})" \
    bash -c "[[ -z '$DBL_BAD' && $((DBL_BOTH + DBL_SHORT)) -eq $NEV ]]"

# SIGKILL from outside at the key boundaries: the process holds at the point and the test kills it with kill -9
KILL_BAD=""; NKILL=0
for wp in "wait-after-plan@plan" "wait-after-journal@guard.conf" "wait-after-rename@guard.conf" "wait-after-unlink@guard.conf" \
          "wait-after-mark@lib:guard.conf" 'wait-after-rmdir@.hermes/plugins/secretguard$' "wait-restore@factcheck" \
          "wait-lib-check@lib" "wait-after-marker-unlink@lib" "wait-lib-rmdir@lib" "wait-journal-rename@step:" "wait-journal-drop@journal"; do
    cut_setup
    kill_at GPT_OWNERSHIP_FAULT="$wp"
    NKILL=$((NKILL + 1))
    [[ $KILLED -eq 1 && $KILL_RC -ne 0 ]] || KILL_BAD+=" ${wp}(not killed)"
    unin
    { [[ $? -eq 0 && "$(tree_hash)" == "$HREF" ]] && owner_ok; } || KILL_BAD+=" ${wp}"
    cut_clean
done
# double SIGKILL: the retry is killed again while it finishes the same step (a put-back, a half-done removal)
for pair in "wait-restore@factcheck|wait-restore@factcheck" "wait-after-rename@guard.conf|wait-after-mark@lib:guard.conf" \
            "wait-after-marker-unlink@lib|wait-lib-rmdir@lib"; do
    cut_setup
    kill_at GPT_OWNERSHIP_FAULT="${pair%%|*}"; k1=$KILLED
    kill_at GPT_OWNERSHIP_FAULT="${pair##*|}"; k2=$KILLED
    NKILL=$((NKILL + 1))
    [[ $k1 -eq 1 && $k2 -eq 1 ]] || KILL_BAD+=" ${pair}(not killed)"
    unin
    { [[ $? -eq 0 && "$(tree_hash)" == "$HREF" ]] && owner_ok; } || KILL_BAD+=" ${pair}"
    cut_clean
done
check "R14-KILL ${NKILL} external kill -9 scenarios (12 single, 3 double): each retry ends at the uninterrupted result (bad:${KILL_BAD:- none})" test -z "$KILL_BAD"

# H7 again in the new journal: a cut while the retry puts a foreign object back leaves no second name the next run trips over
cut_setup
shim_unin R11_SWAP_FILE='guard.conf|foreign swapped\n' GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
unin GPT_OWNERSHIP_FAULT="crash-restore@guard.conf"
check "R14-H7 the retry is cut right before the put-back"                  test $? -ne 0
unin
check "R14-H7 ... the next run finishes (rc 0)"                            test $? -eq 0
check "R14-H7 ... the foreign object is at its name, byte-identical"       same_as 'foreign swapped' "${GUARD_LIB_DIR}/guard.conf"
check "R14-H7 ... nothing under a private name, no journal"                bash -c "[[ -z \"\$(find '$GUARD_LIB_DIR' -name '.guard.conf.rm.*')\" && ! -e '$(jpath)' ]]"
cut_clean
GUARD_LIB_DIR="$LIB_SAVE"
check "R14 tree back to the start"                                          test "$(tree_hash)" = "$H14"

# =============================== round 15 (Codex r14: exact names of install leftovers, an exclusive journal temp, retry fsyncs) ===
# Each case is red on the r14 working copy first: N2 (a hardlink neighbour of the displaced temp), N1 (a foreign .new), H7 (a symlink
# and a FIFO under two names), H10 (the retry fsyncs what it finishes before it marks the step); then the install update is cut after
# every traced event of the guard.conf write and the retry is checked.
H15="$(tree_hash)"
jpath() { printf '%s/.%s.gpt-uninstall-plan' "$(dirname -- "$GUARD_LIB_DIR")" "$(basename -- "$GUARD_LIB_DIR")"; }
one_of() { find "$1" -maxdepth 1 -name "$2" | head -n 1; }
install_tz() {   # $1 = a timezone (it changes only guard.conf), then VAR=value ...: one install with those variables
    local tz=$1; shift
    ( OPERATOR_TIMEZONE="$tz"; [[ $# -eq 0 ]] || export "$@"; run_install )
}
R15_TZ="Europe/Berlin"
displaced_of() { find "$LIBD" -maxdepth 1 -name '.guard.conf.tmp.*' ! -name '.guard.conf.tmp.personal' | head -n 1; }

# N2: the retry of a cut update removes only the recorded temp name; an owner's hardlink of the old object (same inode, a name with
# the temp prefix) stays
run_install
cp "${LIBD}/guard.conf" "${TDIR}/r15.old"
ln "${LIBD}/guard.conf" "${LIBD}/.guard.conf.tmp.personal"
install_tz "$R15_TZ" GPT_OWNERSHIP_FAULT="crash-after-exchange@guard.conf"
check "R15-N2 a cut right after the exchange of an update: the install dies"   test $? -ne 0
D15="$(displaced_of)"
check "R15-N2 ... the displaced old object sits under its temp name"           bash -c "[[ -n '$D15' ]] && cmp -s '${TDIR}/r15.old' '$D15'"
install_tz "$R15_TZ"
check "R15-N2 the retry finishes (rc 0)"                                       test $? -eq 0
check "R15-N2 ... the owner's hardlink with a lookalike name is intact"       cmp -s "${TDIR}/r15.old" "${LIBD}/.guard.conf.tmp.personal"
check "R15-N2 ... the recorded temp name of the cut run is gone"              bash -c "[[ -n '$D15' && ! -e '$D15' ]]"
check "R15-N2 ... guard.conf is the update"                                    grep -qF "\"${R15_TZ}\"" "${LIBD}/guard.conf"
check "R15-N2 ... the marker keeps no leftover record"                        bash -c "! grep -q '^D'\$'\\t' '${LIBD}/profile'"
rm -f "${LIBD}/.guard.conf.tmp.personal"; unin; rm_all_home
check "R15-N2 tree back to the start"                                          test "$(tree_hash)" = "$H15"

# N2 (staged): a cut after the record and before the exchange leaves the staged temp under the recorded name: the retry removes it
run_install
install_tz "$R15_TZ" GPT_OWNERSHIP_FAULT="crash-before-exchange@guard.conf"
check "R15-N2s a cut right before the exchange: the install dies"             test $? -ne 0
D15="$(displaced_of)"
check "R15-N2s ... the staged temp is there"                                   test -n "$D15"
[[ -n "$D15" ]] && ln "$D15" "${LIBD}/.guard.conf.tmp.personal"
install_tz "$R15_TZ"
check "R15-N2s the retry finishes (rc 0)"                                      test $? -eq 0
check "R15-N2s ... the staged temp under the recorded name is gone"           bash -c "[[ -n '$D15' && ! -e '$D15' ]]"
check "R15-N2s ... a hardlink of it under another name stays"                 test -f "${LIBD}/.guard.conf.tmp.personal"
rm -f "${LIBD}/.guard.conf.tmp.personal"; unin; rm_all_home
check "R15-N2s tree back to the start"                                         test "$(tree_hash)" = "$H15"

# N1: the plan temp is exclusive: a foreign .new (plain, or a hardlink of another file) is never truncated or written through
run_install
printf 'control new\n' > "$(jpath).new"
cp "$(jpath).new" "${TDIR}/r15.new.ref"
unin
check "R15-N1 a foreign <journal>.new: the uninstall finishes (rc 0)"          test $? -eq 0
check "R15-N1 ... the foreign .new is byte-identical"                          cmp -s "${TDIR}/r15.new.ref" "$(jpath).new"
rm -f "$(jpath).new"; rm_all_home
run_install
printf 'control linked\n' > "${TDIR}/r15.victim"; cp "${TDIR}/r15.victim" "${TDIR}/r15.victim.ref"
ln "${TDIR}/r15.victim" "$(jpath).new"
unin
check "R15-N1 <journal>.new is a hardlink of another file: the uninstall finishes (rc 0)" test $? -eq 0
check "R15-N1 ... the other file is byte-identical"                            cmp -s "${TDIR}/r15.victim.ref" "${TDIR}/r15.victim"
check "R15-N1 ... the hardlink is byte-identical"                              cmp -s "${TDIR}/r15.victim.ref" "$(jpath).new"
rm -f "$(jpath).new"; rm_all_home
run_install
unin GPT_OWNERSHIP_FAULT="crash-journal-rename@plan"
check "R15-N1 a cut after the plan was written, before it is published: the uninstall dies" test $? -ne 0
# tmpfile_probe <dir> [shim switches]: whether the journal temp in <dir> is made with O_TMPFILE, decided as the module decides it
# (Journal._new_tmp: the attribute and /proc/self/fd, then the open itself), under the shim switches of the run. Prints "yes",
# "absent: <why>" (no os.O_TMPFILE in this Python or no /proc/self/fd: the module never tries it) or "unsupported: <why>" (the open
# failed: the module falls back). One probe for rounds 15 and 16 (r17 NEW-2)
tmpfile_probe() {
    ( d=$1; shift; export PYTHONPATH="$SHIM11" "$@"; python3 -c '
import os, sys
if not getattr(os, "O_TMPFILE", 0) or not os.path.isdir("/proc/self/fd"):
    print("absent: this Python has no os.O_TMPFILE or this system no /proc/self/fd"); sys.exit()
try:
    os.close(os.open(sys.argv[1], os.O_RDWR | os.O_TMPFILE, 0o600))
    print("yes")
except OSError as e:
    print("unsupported: O_TMPFILE in %s: %s" % (sys.argv[1], e.strerror))
' "$d" )
}
# without O_TMPFILE the fallback may leave its own fresh <journal>.new.<10 hex> (r16 N7: round 16 checks both paths)
if [[ "$(tmpfile_probe "$(dirname -- "$GUARD_LIB_DIR")")" == yes ]]; then
    check "R15-N1 ... no plan and no temp of it is left"                       test -z "$(find "$(dirname -- "$GUARD_LIB_DIR")" -maxdepth 1 -name "$(basename -- "$(jpath)")*")"
else
    check "R15-N1 ... no plan is left, only the fallback's own fresh temp may be" \
        test -z "$(find "$(dirname -- "$GUARD_LIB_DIR")" -maxdepth 1 -name "$(basename -- "$(jpath)")*" | grep -Ev '\.new\.[0-9a-f]{10}$')"
    find "$(dirname -- "$GUARD_LIB_DIR")" -maxdepth 1 -name "$(basename -- "$(jpath)").new.*" -delete
fi
unin
check "R15-N1 ... the retry is not blocked and finishes (rc 0)"                test $? -eq 0
rm_all_home
check "R15-N1 tree back to the start"                                          test "$(tree_hash)" = "$H15"

# H7: the same foreign SYMLINK or FIFO under the original and the private name (one inode, as a cut inside an older link() put-back
# leaves it): the retry drops the private name and keeps the object, no refusal
printf 'link target\n' > "${TDIR}/r15.target"
for kind in symlink fifo; do
    run_install
    shim_unin R11_SWAP_FILE='guard.conf|foreign swapped\n' GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
    check "R15-H7 ${kind}: a foreign object moved aside, then a cut: uninstall dies"  test $? -ne 0
    Q15="$(one_of "$LIBD" '.guard.conf.rm.*')"
    if [[ -n "$Q15" ]]; then
        rm -f -- "$Q15"
        if [[ "$kind" == symlink ]]; then ln -s "${TDIR}/r15.target" "$Q15"; else mkfifo "$Q15"; fi
        ln -P "$Q15" "${LIBD}/guard.conf"
    fi
    check "R15-H7 ${kind}: ... both names are one inode"                       bash -c "[[ -n '$Q15' && \$(stat -c %d:%i '$Q15') == \$(stat -c %d:%i '${LIBD}/guard.conf') ]]"
    unin
    check "R15-H7 ${kind}: the retry finishes (rc 0, no refusal)"              test $? -eq 0
    if [[ "$kind" == symlink ]]; then
        check "R15-H7 symlink: ... guard.conf is that symlink, its target unchanged" bash -c "[[ -L '${LIBD}/guard.conf' && \$(readlink '${LIBD}/guard.conf') == '${TDIR}/r15.target' ]]"
        check "R15-H7 symlink: ... the target file is byte-identical"          same_as 'link target' "${TDIR}/r15.target"
    else
        check "R15-H7 fifo: ... guard.conf is that FIFO"                       test -p "${LIBD}/guard.conf"
    fi
    check "R15-H7 ${kind}: ... nothing is left under a private name"           test -z "$(one_of "$LIBD" '.guard.conf.rm.*')"
    check "R15-H7 ${kind}: ... the uninstall is complete (no marker, no journal)" bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
    rm -f -- "${LIBD}/guard.conf" "${LIBD}"/.guard.conf.rm.*; [[ -f "${LIBD}/profile" ]] && unin; rm_all_home
    check "R15-H7 ${kind}: tree back to the start"                             test "$(tree_hash)" = "$H15"
done

# H10: the retry confirms the journal (fsync of its directory) before it changes anything, and fsyncs the directory of a step it
# finds already done (the change of the cut run) BEFORE it marks the step: a removed file, a removed marker
JDIR15="$(realpath -- "$(dirname -- "$GUARD_LIB_DIR")")"; LIBR15="$(realpath -- "$LIBD")"
before_mark() {   # $1 = trace, $2 = dir: an fsync of dir comes before the first step mark of the run
    awk -v d="fsync-dir $2" '$0 == d { f = 1 } /^journal-write step:/ { exit !f } END { exit !f }' "$1"
}
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK='.guard.conf.rm.'
check "R15-H10 a directory fsync error right after the removal: uninstall fails" test $? -ne 0
: > "${TDIR}/r15.trace"
unin GPT_OWNERSHIP_TRACE="${TDIR}/r15.trace"
check "R15-H10 the retry finishes (rc 0)"                                      test $? -eq 0
check "R15-H10 ... its first event is the fsync of the journal directory"     test "$(head -n 1 "${TDIR}/r15.trace")" = "fsync-dir ${JDIR15}"
check "R15-H10 ... the lib dir is fsynced before the removal is marked done"  before_mark "${TDIR}/r15.trace" "$LIBR15"
rm_all_home
check "R15-H10 tree back to the start"                                         test "$(tree_hash)" = "$H15"
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK='profile'
check "R15-H10m a directory fsync error right after the marker went: uninstall fails" test $? -ne 0
: > "${TDIR}/r15.trace"
unin GPT_OWNERSHIP_TRACE="${TDIR}/r15.trace"
check "R15-H10m the retry finishes (rc 0)"                                     test $? -eq 0
check "R15-H10m ... the lib dir is fsynced before the marker step is marked"  before_mark "${TDIR}/r15.trace" "$LIBR15"
rm_all_home
check "R15-H10m tree back to the start"                                        test "$(tree_hash)" = "$H15"

# R15-ICUT: the update of guard.conf is cut after each traced event of its write (the record, the exchange, the temp unlink, the
# fsyncs; GPT_OWNERSHIP_CUT_REL scopes the count to that one write), each cut proven by its record; the retry install finishes, the
# owner's hardlink of the old object stays, no leftover and no record remains, and the uninstall gets the tree back to the start
icut_setup() { run_install; cp "${LIBD}/guard.conf" "${TDIR}/r15.old"; ln "${LIBD}/guard.conf" "${LIBD}/.guard.conf.tmp.personal"; }
icut_clean() { rm -f "${LIBD}/.guard.conf.tmp.personal"; unin; rm_all_home; }
icut_ok() {
    cmp -s "${TDIR}/r15.old" "${LIBD}/.guard.conf.tmp.personal" && [[ -z "$(displaced_of)" ]] \
        && grep -qF "\"${R15_TZ}\"" "${LIBD}/guard.conf" && ! grep -q $'^D\t' "${LIBD}/profile"
}
icut_setup
: > "${TDIR}/r15.itrace"
install_tz "$R15_TZ" GPT_OWNERSHIP_TRACE="${TDIR}/r15.itrace" GPT_OWNERSHIP_CUT_REL=guard.conf
check "R15-ICUT the uninterrupted update: rc 0"                                test $? -eq 0
NEVI="$(wc -l < "${TDIR}/r15.itrace")"
check "R15-ICUT ... the guard.conf write has transitions to cut (${NEVI} events: record, exchange, unlink, fsyncs)" test "$NEVI" -ge 5
check "R15-ICUT ... and the update leaves no leftover"                        icut_ok
icut_clean
ICUT_BAD=""
for ((n = 1; n <= NEVI; n++)); do
    icut_setup
    rm -f "${TDIR}/r15.icut"
    install_tz "$R15_TZ" GPT_OWNERSHIP_CUT_AT="$n" GPT_OWNERSHIP_CUT_REL=guard.conf GPT_OWNERSHIP_CUT_MARK="${TDIR}/r15.icut"
    { [[ $? -ne 0 ]] && grep -q "^cut ${n} " "${TDIR}/r15.icut" 2>/dev/null; } || ICUT_BAD+=" ${n}(cut unproven)"
    install_tz "$R15_TZ"
    { [[ $? -eq 0 ]] && icut_ok; } || ICUT_BAD+=" $n"
    icut_clean
    [[ "$(tree_hash)" == "$H15" ]] || ICUT_BAD+=" ${n}(tree)"
done
check "R15-ICUT all ${NEVI} cuts of the update: each proven, the retry ends without leftovers, the owner's hardlink intact (bad:${ICUT_BAD:- none})" test -z "$ICUT_BAD"
# the same for the FIRST write of guard.conf (link() of the staged temp, then the unlink of the temp name)
: > "${TDIR}/r15.atrace"
install_tz "$R15_TZ" GPT_OWNERSHIP_TRACE="${TDIR}/r15.atrace" GPT_OWNERSHIP_CUT_REL=guard.conf
check "R15-ICUTa the uninterrupted first install: rc 0"                       test $? -eq 0
NEVA="$(wc -l < "${TDIR}/r15.atrace")"
check "R15-ICUTa ... its guard.conf write has transitions to cut (${NEVA} events)" test "$NEVA" -ge 5
unin; rm_all_home
ICUTA_BAD=""
for ((n = 1; n <= NEVA; n++)); do
    rm -f "${TDIR}/r15.icut"
    install_tz "$R15_TZ" GPT_OWNERSHIP_CUT_AT="$n" GPT_OWNERSHIP_CUT_REL=guard.conf GPT_OWNERSHIP_CUT_MARK="${TDIR}/r15.icut"
    { [[ $? -ne 0 ]] && grep -q "^cut ${n} " "${TDIR}/r15.icut" 2>/dev/null; } || ICUTA_BAD+=" ${n}(cut unproven)"
    install_tz "$R15_TZ"
    { [[ $? -eq 0 && -z "$(displaced_of)" ]] && grep -qF "\"${R15_TZ}\"" "${LIBD}/guard.conf" && ! grep -q $'^D\t' "${LIBD}/profile"; } \
        || ICUTA_BAD+=" $n"
    unin; rm_all_home
    [[ "$(tree_hash)" == "$H15" ]] || ICUTA_BAD+=" ${n}(tree)"
done
check "R15-ICUTa all ${NEVA} cuts of the first write: each proven, the retry ends without a leftover temp (bad:${ICUTA_BAD:- none})" test -z "$ICUTA_BAD"
check "R15 tree back to the start"                                             test "$(tree_hash)" = "$H15"

# =============================== round 16 (Codex r15: the last fsync of the journal, a complete plan, CUT2 proof, both temp paths) ===
# Each case is red on the r15 working copy first (N6: its CUT2 check is in the round 14 part above).
H16="$(tree_hash)"
JNAME16="$(basename -- "$(jpath)")"
JDIR16="$(realpath -- "$(dirname -- "$GUARD_LIB_DIR")")"

# N4: an fsync error right after the journal itself went (every step done): a clear message and a non-zero exit; the retry finds neither
# marker nor journal and still confirms the journal directory (fsync) before it reports success; a retry whose fsync fails is no success
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK="$JNAME16"
check "R16-N4 a directory fsync error right after the journal went: uninstall fails"   test $? -ne 0
check "R16-N4 ... the message says every step is done and the removal is not confirmed" grep -qF "is not confirmed on disk" "${TDIR}/logs/unin.out"
check "R16-N4 ... it does not claim that the journal or the marker stays"      hasnt "${TDIR}/logs/unin.out" 'or the marker\) stays|remove it by hand'
check "R16-N4 ... marker and journal are gone (every step ran)"                bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
shim_unin R11_FSYNC_DIR=EIO
check "R16-N4 a retry whose directory fsync fails: not a success"              test $? -ne 0
check "R16-N4 ... and it does not say there is nothing to do"                  hasnt "${TDIR}/logs/unin.out" 'Nothing to do'
: > "${TDIR}/r16.trace"
unin GPT_OWNERSHIP_TRACE="${TDIR}/r16.trace"
check "R16-N4 the retry: rc 0, nothing to do"                                  bash -c "[[ $? -eq 0 ]] && grep -qF 'Nothing to do' '${TDIR}/logs/unin.out'"
check "R16-N4 ... it fsynced the journal directory first"                      test "$(head -n 1 "${TDIR}/r16.trace")" = "fsync-dir ${JDIR16}"
rm_all_home
check "R16-N4 tree back to the start"                                          test "$(tree_hash)" = "$H16"

# N5: only a complete, valid plan runs: a journal cut at any line boundary, a duplicate root, no or two marker steps, the lib step before
# the marker, the marker before an object step, a bad field, an info step marked todo, a wrong step count: each is refused before
# anything changes (journal byte-identical, tree unchanged, systemd not touched); the intact journal then finishes
plan_variant() {   # $1 = variant, $2 = out: the saved plan changed that way (a count line, where there is one, is kept true)
    python3 -I -c '
import sys
src, kind, out = sys.argv[1:]
lines = open(src).read().split("\n")[:-1]
if kind.startswith("cut:"):
    lines = lines[: int(kind[4:])]
else:
    st = [i for i, l in enumerate(lines) if l.startswith("S\t")]
    of = lambda k: [i for i in st if lines[i].split("\t")[2] in k]
    mk, lb, ob, fs, inf = of(("marker",)), of(("lib",)), of(("f", "d")), of(("f",)), of(("info",))
    def setf(i, n, v):
        f = lines[i].split("\t"); f[n] = v; lines[i] = "\t".join(f)
    if kind == "dupe-root":
        r = [i for i, l in enumerate(lines) if l.startswith("ROOT_home=")][0]
        lines.insert(r + 1, lines[r])
    elif kind == "no-marker":
        del lines[mk[0]]
    elif kind == "two-markers":
        lines.insert(mk[0], lines[mk[0]])
    elif kind == "lib-first":
        lines.insert(mk[0], lines.pop(lb[0]))
    elif kind == "marker-first":
        lines.insert(ob[0], lines.pop(mk[0]))
    elif kind == "bad-sha":
        setf(fs[0], 4, "zz")
    elif kind == "bad-marker-ident":
        setf(mk[0], 5, "x")
    elif kind == "info-todo":
        setf(inf[0], 1, "todo")
    n = sum(1 for l in lines if l.startswith("S\t"))
    if lines[-1].startswith("END\t"):
        lines[-1] = "END\t%d" % (n + (1 if kind == "count+1" else 0))
    elif kind == "count+1":
        lines.append("END\t%d" % (n + 1))
open(out, "w").write("".join(l + "\n" for l in lines))
' "${TDIR}/r16.plan" "$1" "$2"
}
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib16"          # a lib dir this install makes: the plan has a marker and a lib step
run_install
rm -f -- "${GUARD_LIB_DIR}/guard.conf"                            # a recorded file already gone: the plan has an info step
unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
check "R16-N5 a cut right after the plan was published: uninstall dies"       test $? -ne 0
cp "$(jpath)" "${TDIR}/r16.plan"
NL16="$(wc -l < "${TDIR}/r16.plan")"
check "R16-N5 ... the plan has object, info, marker and lib steps"            bash -c "grep -qP '^S\ttodo\tf\t' '${TDIR}/r16.plan' && grep -qP '^S\t[a-z]+\tinfo\t' '${TDIR}/r16.plan' && grep -qP '^S\ttodo\tmarker\t' '${TDIR}/r16.plan' && grep -qP '^S\ttodo\tlib\t' '${TDIR}/r16.plan'"
N5_BAD=""; N5_N=0
for v in $(seq 0 $((NL16 - 1)) | sed 's/^/cut:/') dupe-root no-marker two-markers lib-first marker-first bad-sha bad-marker-ident info-todo count+1; do
    plan_variant "$v" "${TDIR}/r16.var" || { N5_BAD+=" ${v}(variant)"; continue; }
    cp "${TDIR}/r16.var" "$(jpath)"
    h="$(tree_hash)"; sl="$(wc -l < "${TDIR}/logs/systemctl.log")"
    unin; rc=$?
    N5_N=$((N5_N + 1))
    { [[ $rc -ne 0 ]] && cmp -s "${TDIR}/r16.var" "$(jpath)" && [[ "$(tree_hash)" == "$h" ]] \
        && ! tail -n +"$((sl + 1))" "${TDIR}/logs/systemctl.log" | grep -qE '^systemctl (stop|disable) '; } || N5_BAD+=" $v"
done
check "R16-N5 ${N5_N} incomplete or invalid plans (${NL16} line cuts, 9 bad plans): each refused before any change, journal kept (bad:${N5_BAD:- none})" \
    bash -c "[[ -z '$N5_BAD' && $N5_N -eq $((NL16 + 9)) ]]"
cp "${TDIR}/r16.plan" "$(jpath)"
unin
check "R16-N5 the intact plan then finishes (rc 0, no journal, no lib dir)"   bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '$GUARD_LIB_DIR' ]]"
[[ -e "$GUARD_LIB_DIR" ]] && rm -rf -- "${GUARD_LIB_DIR:?}"
GUARD_LIB_DIR="$LIB_SAVE"; rm_all_home
check "R16-N5 tree back to the start"                                          test "$(tree_hash)" = "$H16"

# N7: R15-N1 on both paths of the journal temp: O_TMPFILE (the usual one) and the O_EXCL fallback (forced: the shim answers EOPNOTSUPP
# to O_TMPFILE). In both a foreign <journal>.new, a hardlink of a control file, stays byte-identical, and so does the control file; a cut
# before the plan is published leaves no plan; only the fallback leaves its own fresh temp (<journal>.new.<10 hex>); the retry finishes.
# The O_TMPFILE path runs only where the test file system really has it: a probe in the journal directory, under the same shim switches
# the run gets (tmpfile_probe, round 15); elsewhere a SKIP line with the reason. The fallback runs always.
# The probe is checked first: under the shim's file system without O_TMPFILE it says "unsupported"; where this Python or system has no
# O_TMPFILE at all (the module never tries it) the check is a SKIP line, not a failure
n7_selfcheck() {   # the shim switches of the run: prints "skip <why>", "ok" or "bad <what the probe said>"
    local p; p="$(tmpfile_probe "$JDIR16" "$@")"
    if [[ "$p" == absent* ]]; then printf 'skip %s\n' "${p#absent: }"; return; fi
    p="$(tmpfile_probe "$JDIR16" "$@" R11_NO_O_TMPFILE=1)"
    if [[ "$p" == unsupported*'not supported'* ]]; then echo ok; else printf 'bad %s\n' "$p"; fi
}
n7="$(n7_selfcheck)"
if [[ "$n7" == skip* ]]; then
    printf 'SKIP R16-N7 the probe self-check: %s\n' "${n7#skip }"
else
    check "R16-N7 the probe is real: a file system without O_TMPFILE (shim) is reported unavailable" test "$n7" = ok
fi
printf 'control 16\n' > "${TDIR}/r16.ctl.ref"
own_temps() { find "$JDIR16" -maxdepth 1 -name "${JNAME16}.new.*" | grep -cE '\.new\.[0-9a-f]{10}$'; }
for mode in tmpfile excl; do
    sw=(); [[ "$mode" == excl ]] && sw=(R11_NO_O_TMPFILE=1)
    if [[ "$mode" == tmpfile ]]; then
        why16="$(tmpfile_probe "$JDIR16" "${sw[@]}")"
        [[ "$why16" == yes ]] || { printf 'SKIP R16-N7 tmpfile: %s\n' "$why16"; continue; }
    fi
    run_install
    cp "${TDIR}/r16.ctl.ref" "${TDIR}/r16.ctl"; ln "${TDIR}/r16.ctl" "$(jpath).new"
    shim_unin "${sw[@]}" GPT_OWNERSHIP_FAULT="crash-journal-rename@plan"
    check "R16-N7 ${mode}: a cut before the plan is published: the uninstall dies" test $? -ne 0
    check "R16-N7 ${mode}: ... no plan is published"                          test ! -e "$(jpath)"
    own="$(own_temps)"
    if [[ "$mode" == excl ]]; then
        check "R16-N7 excl: ... the fallback ran: its own fresh temp is there (one)" test "$own" -eq 1
    else
        check "R16-N7 tmpfile: ... no temp of it is left"                     test "$own" -eq 0
    fi
    check "R16-N7 ${mode}: ... the foreign .new and the control file are byte-identical" bash -c "cmp -s '${TDIR}/r16.ctl.ref' '$(jpath).new' && cmp -s '${TDIR}/r16.ctl.ref' '${TDIR}/r16.ctl'"
    shim_unin "${sw[@]}"
    check "R16-N7 ${mode}: the retry finishes (rc 0, no marker, no plan)"     bash -c "[[ $? -eq 0 && ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
    check "R16-N7 ${mode}: ... the foreign .new and the control file are byte-identical" bash -c "cmp -s '${TDIR}/r16.ctl.ref' '$(jpath).new' && cmp -s '${TDIR}/r16.ctl.ref' '${TDIR}/r16.ctl'"
    run_install
    shim_unin "${sw[@]}"
    check "R16-N7 ${mode}: an uninterrupted uninstall: rc 0, the foreign .new intact" bash -c "[[ $? -eq 0 ]] && cmp -s '${TDIR}/r16.ctl.ref' '$(jpath).new'"
    check "R16-N7 ${mode}: ... it leaves no temp of its own"                  test "$(own_temps)" -eq "$own"
    find "$JDIR16" -maxdepth 1 -name "${JNAME16}.new.*" -delete
    rm -f -- "$(jpath).new" "${TDIR}/r16.ctl"; rm_all_home
    check "R16-N7 ${mode}: tree back to the start"                            test "$(tree_hash)" = "$H16"
done
check "R16 tree back to the start"                                             test "$(tree_hash)" = "$H16"
# =============================== round 17 (Codex r16: a plan the run could have written, no success unconfirmed, refusals named right) ===
# Each case is red on the r16 working copy first (N7: the temp-path probe is in the round 16 part above).
H17="$(tree_hash)"
JNAME17="$(basename -- "$(jpath)")"
JDIR17="$(realpath -- "$(dirname -- "$GUARD_LIB_DIR")")"

# N5: the statuses of a plan follow the run: the steps that execute (f, d, the marker, a lib step planned todo) are done in order, so a done
# step never follows a todo one; a lib step kept at planning has no identity, an executed one a dev:ino; the private name is the one the
# planner makes for that rel; a todo, removed or gone step has no reason, a kept one has. Any other plan is refused before anything changes
# (journal byte-identical, tree unchanged, systemd not touched); a plan the run can write (a lib step kept at planning) still finishes
plan_variant17() {   # $1 = variant, $2 = out: the saved plan changed that way (the count line stays true)
    python3 -I -c '
import sys
src, kind, out = sys.argv[1:]
lines = open(src).read().split("\n")[:-1]
st = [i for i, l in enumerate(lines) if l.startswith("S\t")]
of = lambda k: [i for i in st if lines[i].split("\t")[2] in k]
mk, lb, ob, fs = of(("marker",)), of(("lib",)), of(("f", "d")), of(("f",))
def setf(i, **kv):
    f = lines[i].split("\t")
    for k, v in kv.items():
        f[["S", "status", "kind", "root", "sha", "ident", "q", "rel", "why"].index(k)] = v
    lines[i] = "\t".join(f)
if kind == "late-marker":            # Codex r16: an object step todo, the marker removed, the lib step todo
    setf(mk[0], status="removed")
elif kind == "late-lib":             # the lib dir removed while the marker is todo
    setf(lb[0], status="removed")
elif kind == "late-lib-kept":        # the lib step executed (kept, with its dev:ino) while the marker is todo
    setf(lb[0], status="kept", why="holds files this install did not write")
elif kind == "late-object":          # the last object step done while the first is todo
    setf(ob[-1], status="removed")
elif kind == "lib-kept-garbage":     # every step done, the lib step kept with an identity no writer makes
    for i in ob:
        setf(i, status="gone")
    setf(mk[0], status="removed"); setf(lb[0], status="kept", ident="garbage", why="x")
elif kind == "q-other-name":         # a well-formed private name of another rel
    setf(fs[0], q=".zzz.rm.0123456789")
elif kind == "todo-with-why":
    setf(fs[0], why="x")
elif kind == "kept-without-why":
    setf(ob[0], status="kept")
elif kind == "removed-with-why":
    setf(ob[0], status="removed", why="x")
elif kind == "lib-planned-kept":     # valid: the lib dir was not the one this install made at planning time
    setf(lb[0], status="kept", ident="-", why="is not the directory this install made")
open(out, "w").write("".join(l + "\n" for l in lines))
' "${TDIR}/r17.plan" "$1" "$2"
}
LIB_SAVE="$GUARD_LIB_DIR"; GUARD_LIB_DIR="${ROOT}/lib17"          # a lib dir this install makes: the plan has a marker and a lib step
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
check "R17-N5 a cut right after the plan was published: uninstall dies"       test $? -ne 0
cp "$(jpath)" "${TDIR}/r17.plan"
check "R17-N5 ... the plan has two or more object steps, a marker and a lib step" bash -c "[[ \$(grep -cP '^S\ttodo\t[fd]\t' '${TDIR}/r17.plan') -ge 2 ]] && grep -qP '^S\ttodo\tmarker\t' '${TDIR}/r17.plan' && grep -qP '^S\ttodo\tlib\t' '${TDIR}/r17.plan'"
N5_BAD=""; N5_N=0
for v in late-marker late-lib late-lib-kept late-object lib-kept-garbage q-other-name todo-with-why kept-without-why removed-with-why; do
    plan_variant17 "$v" "${TDIR}/r17.var" || { N5_BAD+=" ${v}(variant)"; continue; }
    cmp -s "${TDIR}/r17.var" "${TDIR}/r17.plan" && { N5_BAD+=" ${v}(unchanged)"; continue; }
    cp "${TDIR}/r17.var" "$(jpath)"
    h="$(tree_hash)"; sl="$(wc -l < "${TDIR}/logs/systemctl.log")"
    unin; rc=$?
    N5_N=$((N5_N + 1))
    { [[ $rc -ne 0 ]] && cmp -s "${TDIR}/r17.var" "$(jpath)" && [[ "$(tree_hash)" == "$h" ]] && grep -qF 'is malformed' "${TDIR}/logs/unin.out" \
        && ! tail -n +"$((sl + 1))" "${TDIR}/logs/systemctl.log" | grep -qE '^systemctl (stop|disable) '; } || N5_BAD+=" $v"
done
check "R17-N5 ${N5_N} plans the run cannot write: each refused as malformed before any change, journal kept (bad:${N5_BAD:- none})" \
    bash -c "[[ -z '$N5_BAD' && $N5_N -eq 9 ]]"
plan_variant17 lib-planned-kept "${TDIR}/r17.var"; cp "${TDIR}/r17.var" "$(jpath)"
unin
check "R17-N5 a lib step kept at planning time is a valid plan: it finishes (rc 0, no journal, no marker, the lib dir stays)" \
    bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '${GUARD_LIB_DIR}/profile' && -d '$GUARD_LIB_DIR' ]]"
[[ -e "$GUARD_LIB_DIR" ]] && rm -rf -- "${GUARD_LIB_DIR:?}"
GUARD_LIB_DIR="$LIB_SAVE"; rm_all_home
check "R17-N5 tree back to the start"                                          test "$(tree_hash)" = "$H17"

# N4: no success without a confirmed fsync, also without Python: neither marker nor journal is there (an uninstall whose last fsync failed
# leaves exactly this), so coreutils sync of the journal directory (fsync of that one directory) confirms it; a failing sync, or a sync
# that cannot fsync one directory (older than coreutils 8.24: it ignores its operands), is a refusal with a reason and a non-zero exit
mkdir -p "${TDIR}/sync-ok" "${TDIR}/sync-eio" "${TDIR}/sync-old"
for d in ok eio old; do
    { printf '#!/usr/bin/env bash\n'
      printf 'if [[ "${1:-}" == --help ]]; then %s; exit 0; fi\n' "$([[ $d == old ]] && echo "echo 'Usage: sync'" || echo "echo '  -f, --file-system      sync the file systems that contain the files'")"
      printf 'printf "%%s\\n" "$*" >> "%s/logs/sync-%s.log"\n' "$TDIR" "$d"
      printf 'exit %s\n' "$([[ $d == eio ]] && echo 1 || echo 0)"; } > "${TDIR}/sync-${d}/sync"
    chmod +x "${TDIR}/sync-${d}/sync"; : > "${TDIR}/logs/sync-${d}.log"
done
NOPY17="${TDIR}/no-such-python"
check "R17-N4 the starting state: neither marker nor journal"                 bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
unin GPT_PYTHON="$NOPY17" PATH="${TDIR}/sync-eio:${TDIR}/shim:${PATH}"
check "R17-N4 no Python, the sync of the journal directory fails: not a success" test $? -ne 0
check "R17-N4 ... it does not say there is nothing to do, it says why"        bash -c "! grep -qF 'Nothing to do' '${TDIR}/logs/unin.out' && grep -qF 'Could not confirm on disk' '${TDIR}/logs/unin.out'"
check "R17-N4 ... the sync was asked for the journal directory"              grep -qxF -- "-- $(dirname -- "$GUARD_LIB_DIR")" "${TDIR}/logs/sync-eio.log"
unin GPT_PYTHON="$NOPY17" PATH="${TDIR}/sync-old:${TDIR}/shim:${PATH}"
check "R17-N4 no Python, a sync that cannot fsync one directory: not a success" test $? -ne 0
check "R17-N4 ... it does not say there is nothing to do, it names the missing sync" bash -c "! grep -qF 'Nothing to do' '${TDIR}/logs/unin.out' && grep -qF 'coreutils 8.24' '${TDIR}/logs/unin.out'"
check "R17-N4 ... that sync was never trusted with an operand"               empty "${TDIR}/logs/sync-old.log"
unin GPT_PYTHON="$NOPY17" PATH="${TDIR}/sync-ok:${TDIR}/shim:${PATH}"
check "R17-N4 no Python, the sync of the journal directory works: rc 0, nothing to do" bash -c "[[ $? -eq 0 ]] && grep -qF 'Nothing to do' '${TDIR}/logs/unin.out'"
check "R17-N4 ... after that sync of the journal directory"                  grep -qxF -- "-- $(dirname -- "$GUARD_LIB_DIR")" "${TDIR}/logs/sync-ok.log"
# the first run whose last fsync fails: exactly exit 5 and the shell's own message for it
run_install
shim_unin R11_FSYNC_EIO_AFTER_UNLINK="$JNAME17"
check "R17-N4 a failed fsync after the journal went: exit 5 exactly"          test $? -eq 5
check "R17-N4 ... with the shell's message for it"                            grep -qF "the disk did not confirm that removal" "${TDIR}/logs/unin.out"
unin; rm_all_home
check "R17-N4 tree back to the start"                                          test "$(tree_hash)" = "$H17"

# N8: the shell names a conflict only for a real one (an object under the private name and another under the original name); any other
# refusal keeps its own reason (from the module) and exit 4
run_install
unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
cp -p "${LIBD}/profile" "${TDIR}/r17.marker"; mv -f "${TDIR}/r17.marker" "${LIBD}/profile"     # same bytes, a new inode: not the planned marker
cp "${LIBD}/profile" "${TDIR}/r17.marker.ref"
unin
check "R17-N8 the marker changed after the plan: refused, exit 4"             test $? -eq 4
check "R17-N8 ... the module's reason is shown"                               grep -qF "changed after the uninstall planned its removal" "${TDIR}/logs/unin.out"
check "R17-N8 ... no conflict of two objects is claimed"                      hasnt "${TDIR}/logs/unin.out" 'both objects'
check "R17-N8 ... the shell says it refused and the journal stays"            grep -qF "The uninstall refused (see above)" "${TDIR}/logs/unin.out"
check "R17-N8 ... the marker and the journal stay"                            bash -c "cmp -s '${TDIR}/r17.marker.ref' '${LIBD}/profile' && test -f '$(jpath)'"
rm -f -- "$(jpath)"; unin; rm_all_home
check "R17-N8 the marker case cleaned up: tree back to the start"             test "$(tree_hash)" = "$H17"
run_install
shim_unin R11_SWAP_FILE='guard.conf|foreign moved\n' GPT_OWNERSHIP_FAULT="crash-after-rename@guard.conf"
Q17="$(find "$GUARD_LIB_DIR" -maxdepth 1 -name '.guard.conf.rm.*' | head -n 1)"
printf 'new owner file\n' > "${GUARD_LIB_DIR}/guard.conf"
unin
check "R17-N8 a real conflict: exit 4"                                        test $? -eq 4
check "R17-N8 ... the shell names the conflict of both objects"               grep -qF "both objects and the journal" "${TDIR}/logs/unin.out"
rm -f -- "${Q17:-/nonexistent}" "${GUARD_LIB_DIR}/guard.conf"; unin; rm_all_home
check "R17-N8 the conflict case cleaned up: tree back to the start"           test "$(tree_hash)" = "$H17"

check "R17 tree back to the start"                                             test "$(tree_hash)" = "$H17"
# =============================== round 18 (Codex r17: no journal fsync error is tolerated, a plan names each object once, one O_TMPFILE probe) ===
# Each case is red on the r17 working copy first (NEW-2: the probe shared by rounds 15 and 16 is in the round 15 part above).
H18="$(tree_hash)"
JNAME18="$(basename -- "$(jpath)")"
JDIR18="$(realpath -- "$(dirname -- "$GUARD_LIB_DIR")")"

# N4: on every path of the uninstall journal a directory fsync error stops the run, whatever its errno (EBADF, EINVAL, EOPNOTSUPP: what
# file systems without a directory fsync answer): the plan saved before any change, a resumed plan, a step, the removal of the journal
# (exit 5) and the confirmation of a repeat. No success, no confirmation, no fsync-dir or journal-durable in the trace for it. The install
# still works on such a file system (outside the journal: its writes are re-checked by sha256 and dev:ino before any removal)
but_journal() {   # the tree hash with the journal set aside (it is the only path a refused save may leave)
    local j; j="$(jpath)"
    if [[ -e "$j" ]]; then mv -- "$j" "${TDIR}/r18.jaside"; tree_hash; mv -- "${TDIR}/r18.jaside" "$j"; else tree_hash; fi
}
for e in EBADF EINVAL EOPNOTSUPP; do
    ( export PYTHONPATH="$SHIM11" R11_FSYNC_DIR="$e"; run_install )
    check "R18-N4 ${e}: the install works where a directory fsync answers ${e}" bash -c "[[ $? -eq 0 && -f '${LIBD}/profile' ]]"
    h="$(but_journal)"; : > "${TDIR}/r18.trace"
    shim_unin R11_FSYNC_DIR="$e" GPT_OWNERSHIP_TRACE="${TDIR}/r18.trace"
    check "R18-N4 ${e}: the saved plan is not confirmed: the uninstall fails"  test $? -ne 0
    h2="$(but_journal)"
    check "R18-N4 ${e}: ... no change was made (no mutate, the tree but the journal unchanged)" \
        bash -c "! grep -q '^mutate ' '${TDIR}/r18.trace' && [[ '$h2' == '$h' && -f '${LIBD}/profile' ]]"
    check "R18-N4 ${e}: ... the trace claims no directory fsync and no durable plan" bash -c "! grep -qE '^(fsync-dir|journal-durable) ' '${TDIR}/r18.trace'"
    if [[ -f "$(jpath)" ]]; then
        cp "$(jpath)" "${TDIR}/r18.plan"; h="$(tree_hash)"; : > "${TDIR}/r18.trace"
        shim_unin R11_FSYNC_DIR="$e" GPT_OWNERSHIP_TRACE="${TDIR}/r18.trace"
        check "R18-N4 ${e}: a resumed plan whose directory fsync fails: the uninstall fails" test $? -ne 0
        h2="$(tree_hash)"
        check "R18-N4 ${e}: ... nothing changed: journal byte-identical, tree unchanged, no fsync-dir" \
            bash -c "cmp -s '${TDIR}/r18.plan' '$(jpath)' && [[ '$h2' == '$h' ]] && ! grep -qE '^(mutate|fsync-dir) ' '${TDIR}/r18.trace'"
    else
        check "R18-N4 ${e}: ... a published (unconfirmed) plan to resume is there" false
        unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
    fi
    shim_unin R11_FSYNC_EIO_AFTER_UNLINK='.guard.conf.rm.' R11_FSYNC_AFTER_UNLINK_ERRNO="$e"
    check "R18-N4 ${e}: a step whose directory fsync fails after its unlink: the uninstall fails" test $? -ne 0
    check "R18-N4 ${e}: ... that step stays todo in the journal"              grep -qP '^S\ttodo\tf\tlib\t.*\tguard\.conf\t-$' "$(jpath)"
    shim_unin R11_FSYNC_EIO_AFTER_UNLINK="$JNAME18" R11_FSYNC_AFTER_UNLINK_ERRNO="$e"
    check "R18-N4 ${e}: the fsync after the journal went fails: exit 5 exactly" test $? -eq 5
    check "R18-N4 ${e}: ... marker and journal are gone (every step ran)"     bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
    shim_unin R11_FSYNC_DIR="$e"
    check "R18-N4 ${e}: a repeat whose confirmation fsync fails: not a success" test $? -ne 0
    check "R18-N4 ${e}: ... and it does not say there is nothing to do"       hasnt "${TDIR}/logs/unin.out" 'Nothing to do'
    unin
    check "R18-N4 ${e}: a repeat that confirms: rc 0, nothing to do"          bash -c "[[ $? -eq 0 ]] && grep -qF 'Nothing to do' '${TDIR}/logs/unin.out'"
    rm_all_home
    check "R18-N4 ${e}: tree back to the start"                               test "$(tree_hash)" = "$H18"
done
# without Python: a failed check of the journal directory is not "no such directory": no sync, no "Nothing to do", a reason
mkdir -p "${TDIR}/stat-eio18" "${TDIR}/sync-ok18"
STAT18="$(command -v stat)"
printf '#!/usr/bin/env bash\nif [[ "${!#}" == "%s" ]]; then echo "stat: cannot statx '"'"'${!#}'"'"': Input/output error" >&2; exit 1; fi\nexec "%s" "$@"\n' \
    "$(dirname -- "$GUARD_LIB_DIR")" "$STAT18" > "${TDIR}/stat-eio18/stat"
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == --help ]]; then echo "  -f, --file-system"; exit 0; fi\nprintf "%%s\\n" "$*" >> "%s/logs/sync-ok18.log"\n' \
    "$TDIR" > "${TDIR}/sync-ok18/sync"
chmod +x "${TDIR}/stat-eio18/stat" "${TDIR}/sync-ok18/sync"; : > "${TDIR}/logs/sync-ok18.log"
check "R18-N4 the starting state: neither marker nor journal"                 bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
unin GPT_PYTHON="${TDIR}/no-such-python" PATH="${TDIR}/stat-eio18:${TDIR}/sync-ok18:${TDIR}/shim:${PATH}"
check "R18-N4 no Python, the journal directory cannot be checked: not a success" test $? -ne 0
check "R18-N4 ... no 'Nothing to do', the failed check is named"              bash -c "! grep -qF 'Nothing to do' '${TDIR}/logs/unin.out' && grep -qF 'Input/output error' '${TDIR}/logs/unin.out'"
check "R18-N4 ... nothing was confirmed by sync"                              empty "${TDIR}/logs/sync-ok18.log"
unin GPT_PYTHON="${TDIR}/no-such-python" PATH="${TDIR}/sync-ok18:${TDIR}/shim:${PATH}"
check "R18-N4 no Python, the check and the sync work: rc 0, nothing to do"    bash -c "[[ $? -eq 0 ]] && grep -qF 'Nothing to do' '${TDIR}/logs/unin.out'"
check "R18 N4 tree back to the start"                                          test "$(tree_hash)" = "$H18"

# NEW-1: a plan names each object once: two steps of one (root, rel) among the f, d and info steps (f/f, f/info, d/f) are refused as
# malformed before anything changes (journal byte-identical, tree unchanged, systemd not touched); the plan the run wrote still finishes
plan_dup18() {   # $1 = variant, $2 = out: the saved plan with a second step for one object (the count line stays true)
    python3 -I -c '
import sys
src, kind, out = sys.argv[1:]
lines = open(src).read().split("\n")[:-1]
st = [i for i, l in enumerate(lines) if l.startswith("S\t")]
of = lambda k: [i for i in st if lines[i].split("\t")[2] == k]
fs, ds = of("f"), of("d")
f = lines[fs[0]].split("\t")
if kind == "f-f":                    # the same file step twice
    lines.insert(fs[0] + 1, lines[fs[0]])
elif kind == "f-info":               # a file step and an info step of the same rel
    lines.insert(fs[0] + 1, "\t".join(["S", "gone", "info", f[3], "-", "-", "-", f[7], "-"]))
elif kind == "d-f":                  # a directory step and a file step of the same rel (the private name the planner makes for it)
    d = lines[ds[0]].split("\t")
    leaf = d[7].split("/")[-1]
    lines.insert(ds[0], "\t".join(["S", "todo", "f", d[3], f[4], f[5], "." + leaf[:40] + ".rm.0123456789", d[7], "-"]))
lines[-1] = "END\t%d" % sum(1 for l in lines if l.startswith("S\t"))
open(out, "w").write("".join(l + "\n" for l in lines))
' "${TDIR}/r18.plan" "$1" "$2"
}
for v in f-f f-info d-f; do
    run_install
    unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
    cp "$(jpath)" "${TDIR}/r18.plan"
    plan_dup18 "$v" "${TDIR}/r18.var"
    check "R18-NEW1 ${v}: the variant has one step more than the plan"        test "$(grep -c $'^S\t' "${TDIR}/r18.var")" -eq "$(( $(grep -c $'^S\t' "${TDIR}/r18.plan") + 1 ))"
    cp "${TDIR}/r18.var" "$(jpath)"
    h="$(tree_hash)"; sl="$(wc -l < "${TDIR}/logs/systemctl.log")"
    unin
    check "R18-NEW1 ${v}: refused (rc != 0, 'is malformed')"                 bash -c "[[ $? -ne 0 ]] && grep -qF 'is malformed' '${TDIR}/logs/unin.out'"
    h2="$(tree_hash)"
    check "R18-NEW1 ${v}: ... journal byte-identical, tree unchanged"         bash -c "cmp -s '${TDIR}/r18.var' '$(jpath)' && [[ '$h2' == '$h' ]]"
    check "R18-NEW1 ${v}: ... no systemctl stop or disable"                   bash -c "! tail -n +$((sl + 1)) '${TDIR}/logs/systemctl.log' | grep -qE '^systemctl (stop|disable) '"
    cp "${TDIR}/r18.plan" "$(jpath)"
    unin
    check "R18-NEW1 ${v}: the plan the run wrote finishes (rc 0, no journal, no marker)" bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '${LIBD}/profile' ]]"
    rm -f -- "$(jpath)"; unin; rm_all_home
    check "R18-NEW1 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H18"
done

# NEW-2: the probe of rounds 15 and 16 on a Python without os.O_TMPFILE (or a system without /proc/self/fd) reports that as a SKIP
# line, not a failure; the O_EXCL fallback runs regardless (round 16)
n7_out="$(n7_selfcheck R11_NO_O_TMPFILE_ATTR=1)"
check "R18-NEW2 a Python without O_TMPFILE: the probe self-check is a SKIP, not a failure" bash -c "[[ '$n7_out' == 'skip '* ]]"
check "R18-NEW2 ... the probe names it: no O_TMPFILE"                          bash -c "[[ '$(tmpfile_probe "$JDIR18" R11_NO_O_TMPFILE_ATTR=1)' == absent* ]]"

check "R18 tree back to the start"                                             test "$(tree_hash)" = "$H18"

# =============================== round 19 (Codex r18: the marker path is the marker step's alone, an install temp stays recorded until it is gone) ===
# Each case is red on the r18 working copy first (NEW-5: the public entrypoint on a file system without a directory fsync is the e2e suite
# run with E2E_FSYNC_DIR=EBADF below).
H19="$(tree_hash)"
# NEW-3: lib/profile is named only by the marker step: an f, d or info step of that path next to the marker step is refused as malformed
# before anything changes (journal byte-identical, tree unchanged, systemd not touched); the plan the run wrote still finishes
plan_marker19() {   # $1 = variant, $2 = out: the saved plan with one more step for lib/profile right before the marker step
    python3 -I -c '
import sys
src, kind, out = sys.argv[1:]
lines = open(src).read().split("\n")[:-1]
st = [i for i, l in enumerate(lines) if l.startswith("S\t")]
m = [i for i in st if lines[i].split("\t")[2] == "marker"][0]
k = lines[m].split("\t")                      # S todo marker lib <sha> <ident> - profile -
q = ".profile.rm.0123456789"                  # the private name tmp_name() makes for profile
step = {"f-marker": ["S", "todo", "f", "lib", k[4], k[5], q, "profile", "-"],
        "d-marker": ["S", "todo", "d", "lib", "-", k[5], q, "profile", "-"],
        "info-marker": ["S", "gone", "info", "lib", "-", "-", "-", "profile", "-"]}[kind]
lines.insert(m, "\t".join(step))
lines[-1] = "END\t%d" % sum(1 for l in lines if l.startswith("S\t"))
open(out, "w").write("".join(l + "\n" for l in lines))
' "${TDIR}/r19.plan" "$1" "$2"
}
for v in f-marker d-marker info-marker; do
    run_install
    unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan"
    cp "$(jpath)" "${TDIR}/r19.plan"
    plan_marker19 "$v" "${TDIR}/r19.var"
    check "R19-NEW3 ${v}: the variant has one step more than the plan, for lib/profile" \
        bash -c "[[ \$(grep -c \$'^S\t' '${TDIR}/r19.var') -eq \$(( \$(grep -c \$'^S\t' '${TDIR}/r19.plan') + 1 )) ]] && [[ \$(grep -cP '^S\t\w+\t\w+\tlib\t.*\tprofile\t-$' '${TDIR}/r19.var') -eq 2 ]]"
    cp "${TDIR}/r19.var" "$(jpath)"
    h="$(tree_hash)"; sl="$(wc -l < "${TDIR}/logs/systemctl.log")"
    unin
    check "R19-NEW3 ${v}: refused (rc != 0, 'is malformed')"                 bash -c "[[ $? -ne 0 ]] && grep -qF 'is malformed' '${TDIR}/logs/unin.out'"
    h2="$(tree_hash)"
    check "R19-NEW3 ${v}: ... journal byte-identical, tree unchanged, marker there" \
        bash -c "cmp -s '${TDIR}/r19.var' '$(jpath)' && [[ '$h2' == '$h' && -f '${LIBD}/profile' ]]"
    check "R19-NEW3 ${v}: ... no systemctl stop or disable"                   bash -c "! tail -n +$((sl + 1)) '${TDIR}/logs/systemctl.log' | grep -qE '^systemctl (stop|disable) '"
    cp "${TDIR}/r19.plan" "$(jpath)"
    unin
    check "R19-NEW3 ${v}: the plan the run wrote finishes (rc 0, no journal, no marker)" bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '${LIBD}/profile' ]]"
    rm -f -- "$(jpath)"; unin; rm_all_home
    check "R19-NEW3 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H19"
done

# NEW-4: a new file is published by link() and its temp name is then unlinked: when that unlink fails, the run fails and the marker keeps
# the pending entry and the D record of that exact name; a repeat removes the temp through the record. A foreign object put on that
# name meanwhile is not removed (byte-identical).
for v in retry foreign; do
    ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".guard.conf.tmp."; run_install )
    check "R19-NEW4 ${v}: the unlink of the install temp fails after the publish: the install fails" test $? -ne 0
    check "R19-NEW4 ${v}: ... and says the temp could not be removed"       grep -qF 'could not be removed' "${TDIR}/logs/install.out"
    t19="$(one_of "$LIBD" '.guard.conf.tmp.*')"; t19="${t19##*/}"
    check "R19-NEW4 ${v}: ... the temp is there, a hardlink of the published guard.conf" \
        bash -c "[[ -n '$t19' && -f '${LIBD}/guard.conf' ]] && [[ \$(stat -c %d:%i '${LIBD}/${t19}') == \$(stat -c %d:%i '${LIBD}/guard.conf') ]]"
    check "R19-NEW4 ${v}: ... the marker keeps the D record of that exact name" \
        bash -c "[[ -n '$t19' ]] && grep -qP '^D\tlib\t\Q${t19}\E\t.*\tguard\.conf$' '${LIBD}/profile'"
    check "R19-NEW4 ${v}: ... and the pending entry of guard.conf"           grep -qP '^M\tlib\tf\t-\t-\t[0-9a-f]{64}\t[0-9]+:[0-9]+\tguard\.conf$' "${LIBD}/profile"
    if [[ "$v" == foreign && -n "$t19" ]]; then          # the owner's object on that name: a new inode, other bytes
        rm -f -- "${LIBD:?}/${t19}"; printf 'foreign\n' > "${LIBD}/${t19}"
    fi
    run_install
    check "R19-NEW4 ${v}: the repeat install works (rc 0)"                   test $? -eq 0
    check "R19-NEW4 ${v}: ... no D record is left"                           bash -c "! grep -q \$'^D\t' '${LIBD}/profile'"
    if [[ "$v" == retry ]]; then
        check "R19-NEW4 retry: ... the temp is removed"                      bash -c "[[ -n '$t19' && ! -e '${LIBD}/${t19}' ]] && [[ -z \"\$(find '${LIBD}' -name '.guard.conf.tmp.*')\" ]]"
    else
        check "R19-NEW4 foreign: ... the foreign object on the temp name stays byte-identical" bash -c "[[ -n '$t19' ]] && cmp -s '${REFDIR}/foreign' '${LIBD}/${t19}'"
        rm -f -- "${LIBD:?}/${t19}"
    fi
    unin
    check "R19-NEW4 ${v}: the uninstall works (rc 0)"                        test $? -eq 0
    rm_all_home
    check "R19-NEW4 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H19"
done

# NEW-5: the public entrypoint on a file system whose directory fsync answers EBADF: install.sh's own main (the e2e harness, run with
# E2E_FSYNC_DIR=EBADF in a clean environment) installs, and its uninstall refuses with a reason, twice, the files intact
E2E19="${TDIR}/logs/e2e-ebadf19.out"
env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" LANG=C.UTF-8 E2E_FSYNC_DIR=EBADF bash "${REPO}/tests/test_gpt_only_e2e.sh" > "$E2E19" 2>&1
check "R19-NEW5 install.sh where a directory fsync answers EBADF: the e2e run in that mode passes (rc 0, 0 failed)" \
    bash -c "[[ $? -eq 0 ]] && grep -qE '^[0-9]+ passed, 0 failed$' '$E2E19'"
check "R19-NEW5 ... the shim was in force (EBADF really injected)"            grep -qF 'ok   the test shim loads under the run' "$E2E19"
check "R19-NEW5 ... install and repeat install through install.sh: rc 0"     bash -c "grep -qx 'ok   install.sh --profile gpt-only: rc 0' '$E2E19' && grep -qx 'ok   repeat: rc 0' '$E2E19'"
check "R19-NEW5 ... both uninstalls refused (rc != 0, reason named), tree but the journal unchanged" \
    bash -c "[[ \$(grep -c '^ok   uninstall [12] where a directory fsync answers EBADF: refused' '$E2E19') -eq 2 && \$(grep -c '^ok   ... the reason is named' '$E2E19') -eq 2 && \$(grep -c '^ok   ... tree hash (journal aside) equals the one before the uninstall' '$E2E19') -eq 2 ]]"

check "R19 tree back to the start"                                             test "$(tree_hash)" = "$H19"

# =============================== round 20 (Codex r19: a failed temp unlink after the exchange keeps its record, the marker path is reserved in the manifest) ===
# Each case is red on the r19 working copy first.
H20="$(tree_hash)"
# NEW-6: an existing file is replaced by an exchange and the displaced object, now under the temp name, is then unlinked: when that
# unlink fails, the run fails and the marker keeps the pending entry (the new version is published) and the D record of that exact
# name; a repeat removes the displaced object through the record. A foreign object put on that name meanwhile stays byte-identical.
for v in retry foreign; do
    run_install
    old20="$(stat -c %d:%i "${LIBD}/guard.conf")"; osha20="$(sha256sum < "${LIBD}/guard.conf" | cut -c1-64)"
    ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".guard.conf.tmp."; OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R20-NEW6 ${v}: the unlink of the displaced object fails after the exchange: the install fails" test $? -ne 0
    check "R20-NEW6 ${v}: ... and says the temp could not be removed"       grep -qF 'could not be removed' "${TDIR}/logs/install.out"
    t20="$(one_of "$LIBD" '.guard.conf.tmp.*')"; t20="${t20##*/}"
    nsha20="$(sha256sum < "${LIBD}/guard.conf" | cut -c1-64)"
    check "R20-NEW6 ${v}: ... the new version is published, the old object is under the temp name" \
        bash -c "[[ -n '$t20' && '$nsha20' != '$osha20' ]] && [[ \$(stat -c %d:%i '${LIBD}/${t20}') == '$old20' ]]"
    check "R20-NEW6 ${v}: ... the marker keeps the D record of that exact name (displaced = the old object)" \
        bash -c "[[ -n '$t20' ]] && grep -qP '^D\tlib\t\Q${t20}\E\t[0-9a-f]{64}\t[0-9]+:[0-9]+\t${osha20}\t${old20}\tguard\.conf$' '${LIBD}/profile'"
    check "R20-NEW6 ${v}: ... and the pending entry of guard.conf: old confirmed, new version pending" \
        grep -qP "^M\tlib\tf\t${osha20}\t${old20}\t${nsha20}\t[0-9]+:[0-9]+\tguard\.conf$" "${LIBD}/profile"
    if [[ "$v" == foreign && -n "$t20" ]]; then          # the owner's object on that name: a new inode, other bytes
        rm -f -- "${LIBD:?}/${t20}"; printf 'foreign\n' > "${LIBD}/${t20}"
    fi
    ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R20-NEW6 ${v}: the repeat install works (rc 0)"                   test $? -eq 0
    check "R20-NEW6 ${v}: ... no D record is left, guard.conf is ours with the new version" \
        bash -c "! grep -q \$'^D\t' '${LIBD}/profile' && grep -qP '^M\tlib\tf\t${nsha20}\t[0-9]+:[0-9]+\t-\t-\tguard\.conf$' '${LIBD}/profile'"
    if [[ "$v" == retry ]]; then
        check "R20-NEW6 retry: ... the displaced object is removed"         bash -c "[[ -n '$t20' && ! -e '${LIBD}/${t20}' ]] && [[ -z \"\$(find '${LIBD}' -name '.guard.conf.tmp.*')\" ]]"
    else
        check "R20-NEW6 foreign: ... the foreign object on the temp name stays byte-identical" bash -c "[[ -n '$t20' ]] && cmp -s '${REFDIR}/foreign' '${LIBD}/${t20}'"
    fi
    unin
    check "R20-NEW6 ${v}: the uninstall works (rc 0)"                        test $? -eq 0
    check "R20-NEW6 ${v}: ... guard.conf is removed"                         test ! -e "${LIBD}/guard.conf"
    if [[ "$v" == foreign ]]; then
        check "R20-NEW6 foreign: ... the foreign object still stays byte-identical" bash -c "[[ -n '$t20' ]] && cmp -s '${REFDIR}/foreign' '${LIBD}/${t20}'"
        rm -f -- "${LIBD:?}/${t20}"
    fi
    rm_all_home
    check "R20-NEW6 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H20"
done

# NEW-7: lib/profile is reserved in the manifest too: a manifest line for it is refused as malformed before anything changes (no unit
# stop or disable, no journal, marker byte-identical, tree unchanged), also where the run would be cut right after saving its plan;
# with the line gone the uninstall works
for v in inactive active cut; do
    run_install
    cp "${LIBD}/profile" "${TDIR}/r20.marker"
    printf 'M\tlib\tf\t-\t-\t-\t-\tprofile\n' >> "${LIBD}/profile"
    cp "${LIBD}/profile" "${TDIR}/r20.bad"
    h="$(tree_hash)"; sl="$(wc -l < "${TDIR}/logs/systemctl.log")"
    case "$v" in
        inactive) unin ;;
        active)   unin FAKE_UNIT_ACTIVE=1 ;;
        cut)      unin GPT_OWNERSHIP_FAULT="crash-after-plan@plan" ;;
    esac
    check "R20-NEW7 ${v}: refused (rc != 0, 'malformed manifest line')"     bash -c "[[ $? -ne 0 ]] && grep -qF 'malformed manifest line' '${TDIR}/logs/unin.out'"
    h2="$(tree_hash)"
    check "R20-NEW7 ${v}: ... no journal, marker byte-identical, tree unchanged" \
        bash -c "[[ ! -e '$(jpath)' ]] && cmp -s '${TDIR}/r20.bad' '${LIBD}/profile' && [[ '$h2' == '$h' ]]"
    check "R20-NEW7 ${v}: ... no systemctl stop or disable"                  bash -c "! tail -n +$((sl + 1)) '${TDIR}/logs/systemctl.log' | grep -qE '^systemctl (stop|disable) '"
    cp "${TDIR}/r20.marker" "${LIBD}/profile"
    unin
    check "R20-NEW7 ${v}: with the line gone the uninstall works (rc 0, no journal, no marker)" bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '${LIBD}/profile' ]]"
    rm_all_home
    check "R20-NEW7 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H20"
done

# NEW-7: a freshly built plan passes the same validator as a loaded journal (Plan.parse) before it is saved: a plan that breaks it (here
# a planner that adds an info step for lib/profile) is refused before any journal is written or anything changes
run_install
h="$(tree_hash)"
python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import gpt_ownership as g
orig = g.build_plan
def bad_plan(st, tree, ctx):
    plan = orig(st, tree, ctx)
    m = [s["kind"] for s in plan.steps].index("marker")
    plan.steps.insert(m, dict(zip(g.PLAN_FIELDS, ("gone", "info", "lib", "-", "-", "-", "profile", "-"))))
    return plan
g.build_plan = bad_plan
sys.exit(g.main(sys.argv[2:]))
' "${REPO}/lib" --marker "${LIBD}/profile" --home "$FAKE_HOME" --lib "$LIBD" --systemd "$SYSD" --cron "$CROND" uninstall \
    >"${TDIR}/logs/r20v.out" 2>&1
check "R20-NEW7 validator: a built plan that breaks the journal rules is refused (rc 2)" test $? -eq 2
check "R20-NEW7 validator: ... and says so"                                  grep -qF 'breaks the rules of the uninstall journal' "${TDIR}/logs/r20v.out"
h2="$(tree_hash)"
check "R20-NEW7 validator: ... no journal, tree unchanged"                   bash -c "[[ ! -e '$(jpath)' && '$h2' == '$h' ]]"
unin
check "R20-NEW7 validator: the uninstall without the fault works (rc 0)"     test $? -eq 0
rm_all_home
check "R20 tree back to the start"                                           test "$(tree_hash)" = "$H20"

# =============================== round 21 (Codex r20: an interrupt after the exchange keeps both records, the journal is durable before the unit is touched) ===
# Each case is red on the r20 working copy first.
H21="$(tree_hash)"
norm_hash() {   # the tree hash with what every fresh install makes anew blanked: the dev:ino fields of the marker and the random
                # API_SERVER_KEY of ~/.hermes/.env (with the sha256 of that file in the marker); everything else must match.
                # Only READS the tree: the blanking is done on a separate copy (cp -a), so no inode and no byte of ROOT changes
    local c h
    c="$(mktemp -d "${TDIR}/norm.XXXXXX")"
    cp -a -- "${ROOT}/." "$c/"
    sed -i -E 's/[0-9]+:[0-9]+/X/g; s/^(M\thome\tf\t)[0-9a-f]{64}(\t.*\t\.hermes\/\.env)$/\1X\2/' "${c}/${LIBD#"${ROOT}/"}/profile"
    sed -i -E 's/^API_SERVER_KEY=.*/API_SERVER_KEY=X/' "${c}/${HH#"${ROOT}/"}/.env"
    h="$(ROOT="$c"; tree_hash)"; rm -rf -- "${c:?}"; printf '%s' "$h"
}
# the result of an uninterrupted second run (Europe/Berlin over a default install), the reference for the retry below
run_install; ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
HREF21="$(norm_hash)"
unin
check "R21 reference run: ~/.hermes/.env is removed, nothing is left (before any cleanup)" \
    bash -c "[[ ! -e '${HH}/.env' && '$(tree_hash)' == '$H21' ]]"
rm_all_home
check "R21 reference run: tree back to the start"                            test "$(tree_hash)" = "$H21"

# NEW-8: an interrupt (KeyboardInterrupt) right after the exchange of an existing file: the run fails and, as for a failed unlink of the
# displaced object (NEW-6), the marker keeps the pending entry (the new version is published) and the D record of that exact temp name;
# the repeat removes the displaced object through the record and ends where an uninterrupted run ends. A foreign object put on the temp
# name meanwhile stays byte-identical.
for v in retry foreign; do
    run_install
    old21="$(stat -c %d:%i "${LIBD}/guard.conf")"; osha21="$(sha256sum < "${LIBD}/guard.conf" | cut -c1-64)"
    ( export GPT_OWNERSHIP_FAULT="intr-after-exchange@guard.conf"; OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R21-NEW8 ${v}: an interrupt right after the exchange: the install fails" test $? -ne 0
    t21="$(one_of "$LIBD" '.guard.conf.tmp.*')"; t21="${t21##*/}"
    nsha21="$(sha256sum < "${LIBD}/guard.conf" | cut -c1-64)"
    check "R21-NEW8 ${v}: ... the new version is published, the old object is under the temp name" \
        bash -c "[[ -n '$t21' && '$nsha21' != '$osha21' ]] && [[ \$(stat -c %d:%i '${LIBD}/${t21}') == '$old21' ]]"
    check "R21-NEW8 ${v}: ... the marker keeps the D record of that exact name (displaced = the old object)" \
        bash -c "[[ -n '$t21' ]] && grep -qP '^D\tlib\t\Q${t21}\E\t[0-9a-f]{64}\t[0-9]+:[0-9]+\t${osha21}\t${old21}\tguard\.conf$' '${LIBD}/profile'"
    check "R21-NEW8 ${v}: ... and the pending entry of guard.conf: old confirmed, new version pending" \
        grep -qP "^M\tlib\tf\t${osha21}\t${old21}\t${nsha21}\t[0-9]+:[0-9]+\tguard\.conf$" "${LIBD}/profile"
    if [[ "$v" == foreign && -n "$t21" ]]; then          # the owner's object on that name: a new inode, other bytes
        rm -f -- "${LIBD:?}/${t21}"; printf 'foreign\n' > "${LIBD}/${t21}"
    fi
    ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R21-NEW8 ${v}: the repeat install works (rc 0)"                   test $? -eq 0
    check "R21-NEW8 ${v}: ... no D record is left, guard.conf is ours with the new version" \
        bash -c "! grep -q \$'^D\t' '${LIBD}/profile' && grep -qP '^M\tlib\tf\t${nsha21}\t[0-9]+:[0-9]+\t-\t-\tguard\.conf$' '${LIBD}/profile'"
    if [[ "$v" == retry ]]; then
        check "R21-NEW8 retry: ... the displaced object is removed"         bash -c "[[ -n '$t21' && ! -e '${LIBD}/${t21}' ]] && [[ -z \"\$(find '${LIBD}' -name '.guard.conf.tmp.*')\" ]]"
        check "R21-NEW8 retry: ... the tree equals the one an uninterrupted run leaves (inode numbers aside)" test "$(norm_hash)" = "$HREF21"
    else
        check "R21-NEW8 foreign: ... the foreign object on the temp name stays byte-identical" bash -c "[[ -n '$t21' ]] && cmp -s '${REFDIR}/foreign' '${LIBD}/${t21}'"
        mv -- "${LIBD}/${t21}" "${TDIR}/r21.foreign"
        check "R21-NEW8 foreign: ... with the foreign object aside, the tree equals the uninterrupted run's" test "$(norm_hash)" = "$HREF21"
        mv -- "${TDIR}/r21.foreign" "${LIBD}/${t21}"
    fi
    unin
    check "R21-NEW8 ${v}: the uninstall works (rc 0)"                        test $? -eq 0
    check "R21-NEW8 ${v}: ... guard.conf is removed"                         test ! -e "${LIBD}/guard.conf"
    if [[ "$v" == foreign ]]; then
        check "R21-NEW8 foreign: ... the foreign object still stays byte-identical" bash -c "[[ -n '$t21' ]] && cmp -s '${REFDIR}/foreign' '${LIBD}/${t21}'"
        rm -f -- "${LIBD:?}/${t21}"
    fi
    check "R21-NEW8 ${v}: ... ~/.hermes/.env is removed, nothing is left (before any cleanup)" \
        bash -c "[[ ! -e '${HH}/.env' && '$(tree_hash)' == '$H21' ]]"
    rm_all_home
    check "R21-NEW8 ${v}: tree back to the start"                            test "$(tree_hash)" = "$H21"
done

# NEW-9: the uninstall journal is saved (first run) or confirmed (resume) BEFORE the unit is stopped or disabled, under the same lock:
# where a directory fsync answers EBADF neither happens, so an active, enabled unit of ours stays active and enabled on both paths and
# systemctl gets no stop and no disable. A stateful systemctl stand-in (state in a file, never the real systemctl) records the calls.
mkdir -p "${TDIR}/shim21"
SC21="${TDIR}/sc21.state"
cat > "${TDIR}/shim21/systemctl" <<SH
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${TDIR}/logs/systemctl.log"
printf '%s\n' "\$*" >> "${TDIR}/logs/sc21.calls"
read -r act ena < "${SC21}"
if [[ "\$1" == show ]]; then
    u="\${!#}"   # the unit asked about (hermes-gpt, or the doctor's hermes-richard)
    if [[ -f "${SYSD}/\$u" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "${SYSD}/\$u"
    else printf 'FragmentPath=\nLoadState=not-found\n'; fi
    exit 0
fi
case "\$1" in
    is-active)  echo "\$act"; [[ "\$act" == active ]]; exit ;;
    is-enabled) echo "\$ena"; [[ "\$ena" == enabled ]]; exit ;;
    stop)       act=inactive ;;
    start)      act=active ;;
    disable)    ena=disabled ;;
    enable)     ena=enabled ;;
esac
printf '%s %s\n' "\$act" "\$ena" > "${SC21}"
exit 0
SH
chmod +x "${TDIR}/shim21/systemctl"
sc21_unin() { ( export PYTHONPATH="$SHIM11"; unin PATH="${TDIR}/shim21:${TDIR}/shim:${PATH}" "$@" ); }
no_stop21() { ! grep -qE '^(stop|disable) ' "${TDIR}/logs/sc21.calls"; }
run_install
for p in first resume; do
    printf 'active enabled\n' > "$SC21"; : > "${TDIR}/logs/sc21.calls"
    [[ "$p" == resume ]] && cp "$(jpath)" "${TDIR}/r21.plan"
    h="$(tree_hash)"
    sc21_unin R11_FSYNC_DIR=EBADF
    check "R21-NEW9 ${p}: a directory fsync answers EBADF: the uninstall fails" test $? -ne 0
    check "R21-NEW9 ${p}: ... the reason is the journal (cannot write / sync it)" \
        grep -qE 'cannot (write|sync the directory of) the uninstall journal' "${TDIR}/logs/unin.out"
    check "R21-NEW9 ${p}: ... no systemctl stop and no disable"              no_stop21
    check "R21-NEW9 ${p}: ... the unit stays active and enabled"             grep -qx 'active enabled' "$SC21"
    check "R21-NEW9 ${p}: ... marker, unit file and lib files are still there" \
        bash -c "[[ -f '${LIBD}/profile' && -f '${SYSD}/hermes-gpt.service' && -f '${LIBD}/guard.conf' ]]"
    if [[ "$p" == first ]]; then
        check "R21-NEW9 first: ... a published (unconfirmed) plan to resume is there" test -f "$(jpath)"
    else
        h2="$(tree_hash)"
        check "R21-NEW9 resume: ... journal byte-identical, tree unchanged"  bash -c "cmp -s '${TDIR}/r21.plan' '$(jpath)' && [[ '$h2' == '$h' ]]"
    fi
done
printf 'active enabled\n' > "$SC21"; : > "${TDIR}/logs/sc21.calls"
sc21_unin
check "R21-NEW9 without the fault the uninstall works (rc 0, no journal, no marker)" bash -c "[[ $? -eq 0 && ! -e '$(jpath)' && ! -e '${LIBD}/profile' ]]"
check "R21-NEW9 ... and it stopped and disabled the unit first"             bash -c "grep -qx 'inactive disabled' '$SC21' && grep -q '^stop ' '${TDIR}/logs/sc21.calls' && grep -q '^disable ' '${TDIR}/logs/sc21.calls'"
rm_all_home
check "R21 tree back to the start"                                           test "$(tree_hash)" = "$H21"

# =============================== round 22 (Codex r21: an interrupt after link() or after the temp unlink keeps the record; norm_hash only reads) ===
# Each case is red on the r21 working copy first.
H22="$(tree_hash)"
rm -rf -- "${TDIR:?}/r22.root0"; cp -a -- "$ROOT" "${TDIR}/r22.root0"
reset22() {   # after the checks of a case: the sandbox back to the start, so a failed case cannot spill into the next one
    rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r22.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"
}
# NEW-11: norm_hash (round 21) reads the tree and changes nothing: the marker and ~/.hermes/.env keep their inode and their bytes, and
# after the uninstall nothing of the install is left BEFORE the environment is cleaned (.env included).
run_install; ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
cp -p -- "${LIBD}/profile" "${TDIR}/r22.m0"; cp -p -- "${HH}/.env" "${TDIR}/r22.e0"
im22="$(stat -c %d:%i "${LIBD}/profile")"; ie22="$(stat -c %d:%i "${HH}/.env")"
n1="$(norm_hash)"; n2="$(norm_hash)"
check "R22-NEW11 norm_hash is stable (two calls agree)"                       test "$n1" = "$n2"
check "R22-NEW11 ... the marker keeps its inode and bytes"                   bash -c "[[ \$(stat -c %d:%i '${LIBD}/profile') == '$im22' ]] && cmp -s '${TDIR}/r22.m0' '${LIBD}/profile'"
check "R22-NEW11 ... ~/.hermes/.env keeps its inode and bytes"               bash -c "[[ \$(stat -c %d:%i '${HH}/.env') == '$ie22' ]] && cmp -s '${TDIR}/r22.e0' '${HH}/.env'"
check "R22-NEW11 ... and leaves no file of its own in the test dir"          bash -c "[[ -z \"\$(find '${TDIR}' -maxdepth 1 -name 'r21.*side' -o -maxdepth 1 -name 'norm.*')\" ]]"
rm -f -- "${TDIR}/r22.m0" "${TDIR}/r22.e0"
unin
check "R22-NEW11 the uninstall after norm_hash works (rc 0)"                 test $? -eq 0
check "R22-NEW11 ... ~/.hermes/.env is removed (before any cleanup)"         test ! -e "${HH}/.env"
check "R22-NEW11 ... nothing of the install is left (before any cleanup)"    test "$(tree_hash)" = "$H22"
reset22

# NEW-10: a real interrupt (SIGINT -> KeyboardInterrupt) of the guard.conf write at each of its traced events, on the first install
# (link() of the staged temp, then the temp unlink) and on an update (the exchange, then the temp unlink). The process holds at the event
# (GPT_OWNERSHIP_CUT_AT=<n>:hold) and gets SIGINT there, so the except BaseException path runs (a crash would bypass it). Before the
# publication the write is rolled back; from the link()/exchange on, the marker keeps the published version (pending or confirmed, with
# its dev:ino) and the record of the temp name, the repeat ends where an uninterrupted run ends, and a foreign object put on the temp
# name while the process holds (after link(): over the staged temp; after the unlink: on the free name) stays byte-identical.
intr_at() {   # $1 = event number: one Berlin install of guard.conf, held at that event and interrupted with SIGINT; $2 = foreign: first
              # a foreign object is put on the recorded temp name. Sets INTR_RC, T22 (the recorded temp name, "" if none)
    local n=$1 v=$2 sync="${TDIR}/r22.sync" pid="" bg i
    rm -f -- "$sync" "${TDIR}/r22.mark"; T22=""
    set -m
    ( OPERATOR_TIMEZONE="Europe/Berlin"; export GPT_OWNERSHIP_CUT_AT="${n}:hold" GPT_OWNERSHIP_CUT_REL=guard.conf \
        GPT_OWNERSHIP_SYNC="$sync" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r22.mark"; run_install ) &
    bg=$!
    set +m
    for ((i = 0; i < 600; i++)); do [[ -s "$sync" ]] && break; sleep 0.05; done
    [[ -s "$sync" ]] && pid=$(cat "$sync")
    T22="$(grep -P '^D\tlib\t[^\t]+\t.*\tguard\.conf$' "${LIBD}/profile" | cut -f3 | head -n 1)"
    if [[ "$v" == foreign && -n "$T22" ]]; then
        rm -f -- "${LIBD:?}/${T22}"; cp -- "${REFDIR}/foreign" "${LIBD}/${T22}"
    fi
    [[ -n "$pid" ]] && kill -INT "$pid"
    wait "$bg"
    INTR_RC=$?
    return 0
}
gsha() { sha256sum < "${LIBD}/guard.conf" | cut -c1-64; }
gid()  { stat -c %d:%i "${LIBD}/guard.conf"; }
accounted() {   # guard.conf holds $1 and the marker names that sha with the current dev:ino (pending or confirmed)
    local s i; [[ -f "${LIBD}/guard.conf" ]] || return 1
    s="$(gsha)"; i="$(gid)"; [[ "$s" == "$1" ]] || return 1
    grep -qP "^M\tlib\tf\t(\Q${s}\E\t\Q${i}\E\t-\t-|[0-9a-f-]+\t[0-9:-]+\t\Q${s}\E\t\Q${i}\E)\tguard\.conf$" "${LIBD}/profile"
}
temps_left() { find "$LIBD" -maxdepth 1 -name '.guard.conf.tmp.*' ! -name "${1:-//}" | head -n 1; }
for b in first update; do
    # the reference: the same write uninterrupted, traced
    [[ "$b" == update ]] && run_install
    old22=""; [[ "$b" == update ]] && old22="$(gsha)"
    : > "${TDIR}/r22.trace"
    ( OPERATOR_TIMEZONE="Europe/Berlin"; export GPT_OWNERSHIP_TRACE="${TDIR}/r22.trace" GPT_OWNERSHIP_CUT_REL=guard.conf; run_install )
    check "R22-NEW10 ${b}: the uninterrupted write: rc 0"                    test $? -eq 0
    new22="$(gsha)"; HREF22="$(norm_hash)"
    NEV22="$(wc -l < "${TDIR}/r22.trace")"
    PUB22="$(grep -nE '^mutate (link|exchange) ' "${TDIR}/r22.trace" | head -n 1 | cut -d: -f1)"
    want=link; [[ "$b" == update ]] && want=exchange
    check "R22-NEW10 ${b}: ... the write has events to interrupt, the publication (${want}) is event ${PUB22:-none} of ${NEV22}" \
        bash -c "[[ '$NEV22' -ge 4 && -n '$PUB22' ]] && sed -n '${PUB22}p' '${TDIR}/r22.trace' | grep -q '^mutate ${want} ' \
                 && sed -n '$((PUB22 + 1))p' '${TDIR}/r22.trace' | grep -q '^mutate unlink '"
    unin; reset22
    for ((n = 1; n <= NEV22; n++)); do
        for v in retry foreign; do
            tag="R22-NEW10 ${b} @${n} ${v}"
            [[ "$b" == update ]] && run_install
            intr_at "$n" "$v"
            check "${tag}: SIGINT at the held event: the install fails, the hold is proven" \
                bash -c "[[ $INTR_RC -ne 0 ]] && grep -q '^cut ${n}:hold ' '${TDIR}/r22.mark'"
            if (( n >= PUB22 )); then
                check "${tag}: ... published: the marker accounts for the new guard.conf (sha + dev:ino)" accounted "$new22"
                check "${tag}: ... every temp name left is recorded in a D record" \
                    bash -c "t=\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*' ! -name '${T22:-//}' -printf '%f\n'); \
                             for x in \$t; do grep -qP \"^D\tlib\t\Q\$x\E\t\" '${LIBD}/profile' || exit 1; done"
                if (( n <= PUB22 + 1 )); then
                    check "${tag}: ... the D record of that temp name is kept (the repeat sweeps it)" \
                        bash -c "[[ -n '$T22' ]] && grep -qP '^D\tlib\t\Q${T22}\E\t.*\tguard\.conf$' '${LIBD}/profile'"
                fi
            else
                if [[ "$b" == first ]]; then
                    check "${tag}: ... not published: no guard.conf, no marker entry for it" \
                        bash -c "[[ ! -e '${LIBD}/guard.conf' ]] && ! grep -qP '\tguard\.conf$' '${LIBD}/profile'"
                else
                    check "${tag}: ... not published: the old guard.conf and its confirmed entry stay" \
                        bash -c "[[ \$(sha256sum < '${LIBD}/guard.conf' | cut -c1-64) == '$old22' ]] && grep -qP '^M\tlib\tf\t${old22}\t[0-9]+:[0-9]+\t-\t-\tguard\.conf$' '${LIBD}/profile'"
                fi
                check "${tag}: ... rolled back: no D record" bash -c "! grep -qP '^D\t' '${LIBD}/profile'"
                if [[ "$v" == retry ]]; then check "${tag}: ... no temp is left" test -z "$(temps_left)"; fi
            fi
            if [[ "$v" == foreign && -n "$T22" ]]; then
                check "${tag}: ... the foreign object on the temp name is byte-identical" cmp -s "${REFDIR}/foreign" "${LIBD}/${T22}"
            fi
            ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
            check "${tag}: the repeat install works (rc 0)"                  test $? -eq 0
            check "${tag}: ... no D record, guard.conf confirmed with the new version" \
                bash -c "! grep -q \$'^D\t' '${LIBD}/profile' && grep -qP '^M\tlib\tf\t${new22}\t[0-9]+:[0-9]+\t-\t-\tguard\.conf$' '${LIBD}/profile'"
            if [[ "$v" == foreign && -n "$T22" ]]; then
                check "${tag}: ... the foreign object is still byte-identical" cmp -s "${REFDIR}/foreign" "${LIBD}/${T22}"
                mv -- "${LIBD}/${T22}" "${TDIR}/r22.foreign"
                check "${tag}: ... with it aside, no other temp, the tree equals the uninterrupted run's" \
                    bash -c "[[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*')\" && '$(norm_hash)' == '$HREF22' ]]"
                mv -- "${TDIR}/r22.foreign" "${LIBD}/${T22}"
            else
                check "${tag}: ... no temp, the tree equals the uninterrupted run's" \
                    bash -c "[[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*')\" && '$(norm_hash)' == '$HREF22' ]]"
            fi
            unin
            check "${tag}: the uninstall works (rc 0), guard.conf removed"  bash -c "[[ $? -eq 0 && ! -e '${LIBD}/guard.conf' ]]"
            if [[ "$v" == foreign && -n "$T22" ]]; then
                check "${tag}: ... the foreign object survives the uninstall" cmp -s "${REFDIR}/foreign" "${LIBD}/${T22}"
                rm -f -- "${LIBD:?}/${T22}"
            fi
            check "${tag}: ... nothing of the install is left (before any cleanup)" test "$(tree_hash)" = "$H22"
            reset22
        done
    done
done
check "R22 tree back to the start"                                           test "$(tree_hash)" = "$H22"
rm -rf -- "${TDIR:?}/r22.root0"

# =============================== round 23 (Codex r22: an interrupt before the publication keeps the D record while the cleanup is unconfirmed) ===
# Each case is red on the r22 working copy first (eio-unlink, eio-read, foreign-eio-read).
H23="$(tree_hash)"
rm -rf -- "${TDIR:?}/r23.root0"; cp -a -- "$ROOT" "${TDIR}/r23.root0"
reset23() {
    rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r23.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"
}
# NEW-12: SIGINT while the guard.conf write holds at its first traced event (the fsync of the marker save that holds the pending entry and
# the D record, before link()/the exchange). The rollback removes the staged temp only while it is confirmed to be the staged object and
# drops the D record only when the temp name is confirmed free or confirmed to hold a foreign object (as sweep_recorded does). Variants:
#   eio-unlink        the unlink of the staged temp fails (EIO): the temp stays, so the D record of that exact name must stay
#   eio-read          the staged temp cannot be read (EIO on open): unconfirmed, the temp and its D record stay
#   absent            the temp name is free when the handler looks (the test removed it): no temp, no D record
#   foreign-eio-read  a foreign object on the temp name that cannot be read: unconfirmed, it is not touched and the D record stays;
#                     the repeat sweep reads it, sees a foreign object, leaves it and drops the record
#   foreign-eio-unlink a foreign object on the temp name (readable), unlink would fail anyway: never touched, no D record
intr23() {   # $1 = variant. One Berlin install of guard.conf, held at event 1, interrupted with SIGINT. Sets INTR23_RC, T23 (the recorded temp name)
    local v=$1 sync="${TDIR}/r23.sync" pid="" bg i env=()
    rm -f -- "$sync" "${TDIR}/r23.mark"; T23=""
    case $v in
        eio-unlink|foreign-eio-unlink) env=(PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".guard.conf.tmp.") ;;
        eio-read|foreign-eio-read)     env=(PYTHONPATH="$SHIM11" R11_EIO_OPEN=".guard.conf.tmp.") ;;
    esac
    set -m
    ( OPERATOR_TIMEZONE="Europe/Berlin"; export GPT_OWNERSHIP_CUT_AT="1:hold" GPT_OWNERSHIP_CUT_REL=guard.conf \
        GPT_OWNERSHIP_SYNC="$sync" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r23.mark" "${env[@]}"; run_install ) &
    bg=$!
    set +m
    for ((i = 0; i < 600; i++)); do [[ -s "$sync" ]] && break; sleep 0.05; done
    [[ -s "$sync" ]] && pid=$(cat "$sync")
    T23="$(grep -P '^D\tlib\t[^\t]+\t.*\tguard\.conf$' "${LIBD}/profile" | cut -f3 | head -n 1)"
    case $v in
        absent) [[ -n "$T23" ]] && rm -f -- "${LIBD:?}/${T23}" ;;
        foreign-*) [[ -n "$T23" ]] && { rm -f -- "${LIBD:?}/${T23}"; cp -- "${REFDIR}/foreign" "${LIBD}/${T23}"; } ;;
    esac
    [[ -n "$pid" ]] && kill -INT "$pid"
    wait "$bg"
    INTR23_RC=$?
    return 0
}
g23sha() { sha256sum < "${LIBD}/guard.conf" | cut -c1-64; }
for b in first update; do
    [[ "$b" == update ]] && run_install
    old23="-"; oid23="-"
    [[ "$b" == update ]] && { old23="$(g23sha)"; oid23="$(stat -c %d:%i "${LIBD}/guard.conf")"; }
    ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R23-NEW12 ${b}: the uninterrupted write: rc 0"                    test $? -eq 0
    new23="$(g23sha)"; HREF23="$(norm_hash)"
    unin; reset23
    for v in eio-unlink eio-read absent foreign-eio-read foreign-eio-unlink; do
        tag="R23-NEW12 ${b} ${v}"
        [[ "$b" == update ]] && { run_install; oid23="$(stat -c %d:%i "${LIBD}/guard.conf")"; }
        intr23 "$v"
        check "${tag}: SIGINT at event 1 (before the publication): the install fails, the hold is proven" \
            bash -c "[[ $INTR23_RC -ne 0 && -n '$T23' ]] && grep -q '^cut 1:hold fsync-dir ' '${TDIR}/r23.mark'"
        if [[ "$b" == first ]]; then
            check "${tag}: ... not published: no guard.conf, no M entry for it" \
                bash -c "[[ ! -e '${LIBD}/guard.conf' ]] && ! grep -qP '^M\t.*\tguard\.conf$' '${LIBD}/profile'"
        else
            check "${tag}: ... not published: the old guard.conf (same inode) and its confirmed entry stay" \
                bash -c "[[ \$(sha256sum < '${LIBD}/guard.conf' | cut -c1-64) == '$old23' && \$(stat -c %d:%i '${LIBD}/guard.conf') == '$oid23' ]] \
                         && grep -qP '^M\tlib\tf\t${old23}\t\Q${oid23}\E\t-\t-\tguard\.conf$' '${LIBD}/profile'"
        fi
        case $v in
            eio-unlink|eio-read)
                check "${tag}: ... the staged temp is left (the cleanup failed) and holds the new version" \
                    bash -c "[[ -f '${LIBD}/${T23}' && \$(sha256sum < '${LIBD}/${T23}' | cut -c1-64) == '$new23' ]]"
                check "${tag}: ... its exact D record is kept on disk (staged sha + dev:ino, displaced object)" \
                    bash -c "grep -qP \"^D\tlib\t\Q${T23}\E\t${new23}\t\$(stat -c %d:%i '${LIBD}/${T23}')\t\Q${old23}\E\t\Q${oid23}\E\tguard\.conf\$\" '${LIBD}/profile' \
                             && [[ \$(grep -c \$'^D\t' '${LIBD}/profile') -eq 1 ]]" ;;
            absent)
                check "${tag}: ... the temp name is free and its D record is dropped" \
                    bash -c "[[ ! -e '${LIBD}/${T23}' ]] && ! grep -qP '^D\t' '${LIBD}/profile' && [[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*')\" ]]" ;;
            foreign-eio-read)
                check "${tag}: ... the unreadable foreign object is untouched (byte-identical)" cmp -s "${REFDIR}/foreign" "${LIBD}/${T23}"
                check "${tag}: ... unconfirmed: the D record of that name is kept" \
                    bash -c "grep -qP '^D\tlib\t\Q${T23}\E\t${new23}\t.*\tguard\.conf$' '${LIBD}/profile'" ;;
            foreign-eio-unlink)
                check "${tag}: ... the foreign object is untouched (byte-identical)" cmp -s "${REFDIR}/foreign" "${LIBD}/${T23}"
                check "${tag}: ... confirmed foreign: the D record is dropped (as sweep_recorded), no other temp" \
                    bash -c "! grep -qP '^D\t' '${LIBD}/profile' && [[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*' ! -name '${T23}')\" ]]" ;;
        esac
        ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
        check "${tag}: the repeat install (no injected error) works (rc 0)"   test $? -eq 0
        check "${tag}: ... no D record, guard.conf confirmed with the new version" \
            bash -c "! grep -q \$'^D\t' '${LIBD}/profile' && grep -qP '^M\tlib\tf\t${new23}\t[0-9]+:[0-9]+\t-\t-\tguard\.conf$' '${LIBD}/profile'"
        if [[ "$v" == foreign-* ]]; then
            check "${tag}: ... the foreign object is still byte-identical" cmp -s "${REFDIR}/foreign" "${LIBD}/${T23}"
            mv -- "${LIBD}/${T23}" "${TDIR}/r23.foreign"
            check "${tag}: ... with it aside, no other temp, the tree equals the uninterrupted run's" \
                bash -c "[[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*')\" && '$(norm_hash)' == '$HREF23' ]]"
            mv -- "${TDIR}/r23.foreign" "${LIBD}/${T23}"
        else
            check "${tag}: ... no temp is left, the tree equals the uninterrupted run's" \
                bash -c "[[ -z \"\$(find '${LIBD}' -maxdepth 1 -name '.guard.conf.tmp.*')\" && '$(norm_hash)' == '$HREF23' ]]"
        fi
        unin
        check "${tag}: the uninstall works (rc 0), guard.conf removed"      bash -c "[[ $? -eq 0 && ! -e '${LIBD}/guard.conf' ]]"
        if [[ "$v" == foreign-* ]]; then
            check "${tag}: ... the foreign object survives the uninstall" cmp -s "${REFDIR}/foreign" "${LIBD}/${T23}"
            rm -f -- "${LIBD:?}/${T23}"
        fi
        check "${tag}: ... nothing of the install is left (before any cleanup)" test "$(tree_hash)" = "$H23"
        reset23
    done
done
check "R23 tree back to the start"                                           test "$(tree_hash)" = "$H23"
rm -rf -- "${TDIR:?}/r23.root0"
# =============================== round 24 (Codex r23 NEW-13: the D record goes only after the temp's own directory is synced) ===
# The temp lives in another directory than the marker: ~/.hermes/SOUL.md (root home), the marker in lib. Each case is red on the r23 copy first.
H24="$(tree_hash)"
rm -rf -- "${TDIR:?}/r24.root0"; cp -a -- "$ROOT" "${TDIR}/r24.root0"
reset24() {
    rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r24.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"
}
S24=".hermes/SOUL.md"
EIO24="/.hermes|${S24}"     # R11_FSYNC_DIR_EIO_AT: every fsync of ~/.hermes fails with EIO, only in the SOUL.md write command
# NEW-13: SIGINT while the SOUL.md write holds at its first traced event (the fsync of the marker save with the pending entry and the D
# record, before link()/the exchange). Variants:
#   unlink-ok-fsync-eio  the handler removes the staged temp, the fsync of ~/.hermes fails (EIO, once): the D record stays. The repeat finds
#                        the name free; with ~/.hermes fsync failing it must keep the exact D record (it cannot confirm the unlink is durable)
#   foreign-fsync-eio    a foreign object on the temp name, every fsync of ~/.hermes fails: the handler and the repeat keep the D record,
#                        the foreign object stays byte-identical
#   unlink-ok-direct     as unlink-ok-fsync-eio, the repeat with no injected error comes right after (the traced order of that repeat)
#   lstat-eio            the temp name cannot be looked at (EIO on lstat), in the handler and in the repeat: the temp and its D record stay
# Then a repeat with no injected error: rc 0, no D record, no temp, the confirmed entry, the tree of the uninterrupted run; the uninstall
# brings the tree back.
intr24() {   # $1 = variant. One Berlin install, the SOUL.md write held at event 1, interrupted with SIGINT. Sets INTR24_RC, T24
    local v=$1 sync="${TDIR}/r24.sync" pid="" bg i env=()
    rm -f -- "$sync" "${TDIR}/r24.mark"; T24=""
    case $v in
        unlink-ok-*)         env=(PYTHONPATH="$SHIM11" R11_FSYNC_EIO_AFTER_UNLINK=".SOUL.md.tmp.") ;;
        foreign-fsync-eio)   env=(PYTHONPATH="$SHIM11" R11_FSYNC_DIR_EIO_AT="$EIO24") ;;
        lstat-eio)           env=(PYTHONPATH="$SHIM11" R11_EIO_LSTAT=".SOUL.md.tmp.") ;;
    esac
    set -m
    ( OPERATOR_TIMEZONE="Europe/Berlin"; export GPT_OWNERSHIP_CUT_AT="1:hold" GPT_OWNERSHIP_CUT_REL="$S24" \
        GPT_OWNERSHIP_SYNC="$sync" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r24.mark" "${env[@]}"; run_install ) &
    bg=$!
    set +m
    for ((i = 0; i < 600; i++)); do [[ -s "$sync" ]] && break; sleep 0.05; done
    [[ -s "$sync" ]] && pid=$(cat "$sync")
    T24="$(grep -P '^D\thome\t[^\t]+\t.*\t\.hermes/SOUL\.md$' "${LIBD}/profile" | cut -f3 | head -n 1)"
    [[ "$v" == foreign-* && -n "$T24" ]] && { rm -f -- "${HH:?}/${T24}"; cp -- "${REFDIR}/foreign" "${HH}/${T24}"; }
    [[ -n "$pid" ]] && kill -INT "$pid"
    wait "$bg"
    INTR24_RC=$?
    return 0
}
s24sha() { sha256sum < "${HH}/SOUL.md" | cut -c1-64; }
dline24() { grep -P "^D\thome\t\Q${T24}\E\t" "${LIBD}/profile"; }
for b in first update; do
    [[ "$b" == update ]] && run_install
    ( OPERATOR_TIMEZONE="Europe/Berlin"; run_install )
    check "R24-NEW13 ${b}: the uninterrupted write: rc 0"                    test $? -eq 0
    new24="$(s24sha)"; HREF24="$(norm_hash)"
    unin; reset24
    for v in unlink-ok-fsync-eio unlink-ok-direct foreign-fsync-eio lstat-eio; do
        tag="R24-NEW13 ${b} ${v}"
        old24="-"; oid24="-"
        [[ "$b" == update ]] && { run_install; old24="$(s24sha)"; oid24="$(stat -c %d:%i "${HH}/SOUL.md")"; }
        intr24 "$v"
        check "${tag}: SIGINT at event 1 (before the publication): the install fails, the hold is proven" \
            bash -c "[[ $INTR24_RC -ne 0 && -n '$T24' ]] && grep -q '^cut 1:hold fsync-dir ' '${TDIR}/r24.mark'"
        if [[ "$b" == first ]]; then
            check "${tag}: ... not published: no SOUL.md, no M entry for it" \
                bash -c "[[ ! -e '${HH}/SOUL.md' ]] && ! grep -qP '^M\thome\t.*\t\.hermes/SOUL\.md$' '${LIBD}/profile'"
        else
            check "${tag}: ... not published: the old SOUL.md (same inode) and its confirmed entry stay" \
                bash -c "[[ \$(sha256sum < '${HH}/SOUL.md' | cut -c1-64) == '$old24' && \$(stat -c %d:%i '${HH}/SOUL.md') == '$oid24' ]] \
                         && grep -qP '^M\thome\tf\t${old24}\t\Q${oid24}\E\t-\t-\t\.hermes/SOUL\.md$' '${LIBD}/profile'"
        fi
        D24="$(dline24)"
        check "${tag}: ... the handler keeps exactly one D record, of that temp name, with the staged sha" \
            bash -c "[[ \$(grep -c \$'^D\t' '${LIBD}/profile') -eq 1 ]] && grep -qP '^D\thome\t\Q${T24}\E\t${new24}\t[0-9]+:[0-9]+\t\Q${old24}\E\t\Q${oid24}\E\t\.hermes/SOUL\.md$' '${LIBD}/profile'"
        case $v in
            unlink-ok-*)
                check "${tag}: ... the staged temp was removed (the unlink went through, its fsync did not)" test ! -e "${HH}/${T24}"
                rep=(PYTHONPATH="$SHIM11" R11_FSYNC_DIR_EIO_AT="$EIO24") ;;
            foreign-fsync-eio)
                check "${tag}: ... the foreign object is untouched (byte-identical)" cmp -s "${REFDIR}/foreign" "${HH}/${T24}"
                rep=(PYTHONPATH="$SHIM11" R11_FSYNC_DIR_EIO_AT="$EIO24") ;;
            lstat-eio)
                check "${tag}: ... the staged temp is left and holds the new version" \
                    bash -c "[[ -f '${HH}/${T24}' && \$(sha256sum < '${HH}/${T24}' | cut -c1-64) == '$new24' ]]"
                rep=(PYTHONPATH="$SHIM11" R11_EIO_LSTAT=".SOUL.md.tmp.") ;;
        esac
        # the repeat with the error still there: it cannot confirm the temp's directory, so the exact D line stays on disk
        if [[ "$v" != *-direct ]]; then
            ( OPERATOR_TIMEZONE="Europe/Berlin"; export "${rep[@]}"; run_install )
            rc24=$?
            check "${tag}: the repeat with the error still there fails (rc != 0)"  test "$rc24" -ne 0
            check "${tag}: ... the exact D line is still on disk, the only one"   \
                bash -c "[[ -n '$D24' && \$(grep -c \$'^D\t' '${LIBD}/profile') -eq 1 ]] && grep -qxF -- '$D24' '${LIBD}/profile'"
            case $v in
                unlink-ok-fsync-eio) check "${tag}: ... no temp of SOUL.md is there" \
                    bash -c "[[ -z \"\$(find '${HH}' -maxdepth 1 -name '.SOUL.md.tmp.*')\" ]]" ;;
                foreign-fsync-eio)   check "${tag}: ... the foreign object is still byte-identical" cmp -s "${REFDIR}/foreign" "${HH}/${T24}" ;;
                lstat-eio)           check "${tag}: ... the staged temp is still there with the new version" \
                    bash -c "[[ \$(sha256sum < '${HH}/${T24}' | cut -c1-64) == '$new24' ]]" ;;
            esac
        fi
        # the repeat with no injected error, traced: the temp's directory is synced before the marker save that drops the D record
        : > "${TDIR}/r24.trace"
        ( OPERATOR_TIMEZONE="Europe/Berlin"; export GPT_OWNERSHIP_TRACE="${TDIR}/r24.trace" GPT_OWNERSHIP_CUT_REL="$S24"; run_install )
        check "${tag}: the repeat (no injected error) works (rc 0)"           test $? -eq 0
        check "${tag}: ... its first traced event is the fsync of ~/.hermes (before the marker save without the D record)" \
            bash -c "[[ \"\$(head -n 1 '${TDIR}/r24.trace')\" == 'fsync-dir ${HH}' ]]"
        check "${tag}: ... no D record, SOUL.md confirmed with the new version" \
            bash -c "! grep -q \$'^D\t' '${LIBD}/profile' && grep -qP '^M\thome\tf\t${new24}\t[0-9]+:[0-9]+\t-\t-\t\.hermes/SOUL\.md$' '${LIBD}/profile' \
                     && [[ \$(s=\$(sha256sum < '${HH}/SOUL.md'); echo \${s:0:64}) == '$new24' ]]"
        if [[ "$v" == foreign-* ]]; then
            check "${tag}: ... the foreign object is still byte-identical" cmp -s "${REFDIR}/foreign" "${HH}/${T24}"
            mv -- "${HH}/${T24}" "${TDIR}/r24.foreign"
            check "${tag}: ... with it aside, no other temp, the tree equals the uninterrupted run's" \
                bash -c "[[ -z \"\$(find '${HH}' -maxdepth 1 -name '.SOUL.md.tmp.*')\" && '$(norm_hash)' == '$HREF24' ]]"
            mv -- "${TDIR}/r24.foreign" "${HH}/${T24}"
        else
            check "${tag}: ... no temp is left, the tree equals the uninterrupted run's" \
                bash -c "[[ -z \"\$(find '${HH}' -maxdepth 1 -name '.SOUL.md.tmp.*')\" && '$(norm_hash)' == '$HREF24' ]]"
        fi
        unin
        check "${tag}: the uninstall works (rc 0), SOUL.md removed"          bash -c "[[ $? -eq 0 && ! -e '${HH}/SOUL.md' ]]"
        if [[ "$v" == foreign-* ]]; then
            check "${tag}: ... the foreign object survives the uninstall" cmp -s "${REFDIR}/foreign" "${HH}/${T24}"
            rm -f -- "${HH:?}/${T24}"
        fi
        check "${tag}: ... nothing of the install is left (before any cleanup)" test "$(tree_hash)" = "$H24"
        reset24
    done
done
check "R24 tree back to the start"                                           test "$(tree_hash)" = "$H24"
rm -rf -- "${TDIR:?}/r24.root0"

# =============================== round 25 (Codex r24 NEW-14: the temp of a merge over the owner's file is recorded, the owner's object is kept) ===
# A synthetic file at the root of home (sample.txt), written with policy "merge" (the env command) over an object that is not ours:
#   foreign  the owner's file, never recorded
#   edited   a file this install wrote (recorded) that the owner then edited
# Cases (each red on the r24 copy first, where a merge over the owner's file wrote no record at all):
#   pre-unlink-eio   SIGINT before the exchange, the unlink of the staged temp fails (EIO): the message says "stays recorded" and the
#                    record really is on the disk; a repeat with the error still there keeps it, a clean repeat removes the staged temp
#   pre-fsync-eio    SIGINT before the exchange, the staged temp is removed, the fsync of its directory fails: the record stays on disk
#   pre-unrecorded   the record of the temp cannot be saved (the marker rename fails) and the unlink of the staged temp fails: the
#                    message must NOT say "stays recorded", it names the path and says it is not recorded; nothing removes that file
#   post-unlink-eio  after the exchange the unlink of the displaced object (the owner's) fails: it is kept, recorded as kept (K line),
#                    the message names where it is; a repeat and the uninstall never remove it, the uninstall names it
#   post-intr        SIGINT right after the exchange: the record names the temp, the repeat finds the owner's object there and records it
#                    as kept instead of dropping its record
#   post-fsync-eio   the displaced object is removed (the ordinary merge), the fsync of its directory fails: the record stays on disk
# Every check of a record re-reads the marker from the disk. After every case: a clean repeat (the tree of an uninterrupted run) and
# the uninstall (the tree of the uninstall of an uninterrupted run, with the kept object of the owner aside).
H25="$(tree_hash)"
rm -rf -- "${TDIR:?}/r25.root0"; cp -a -- "$ROOT" "${TDIR}/r25.root0"
reset25() { rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r25.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"; }
S25="${FAKE_HOME}/sample.txt"
TOK25="000000:SYNTHETIC-not-a-token"
own25() { python3 "${REPO}/lib/gpt_ownership.py" --marker "${LIBD}/profile" --home "$FAKE_HOME" --lib "$LIBD" --systemd "$SYSD" --cron "$CROND" "$@"; }
env25() { printf '%s\n' "$TOK25" | own25 env --root home --rel sample.txt --owner 555 --port 8642 >"${TDIR}/r25.out" 2>"${TDIR}/r25.err"; }
sha25() { sha256sum < "$1" | cut -c1-64; }
temps25() { find "$FAKE_HOME" -maxdepth 1 -name '.sample.txt.tmp.*' -printf '%f\n'; }
rec25() { grep -P "^[DF]\thome\t[^\t]+\t.*\tsample\.txt$" "${LIBD}/profile"; }     # every temp record of sample.txt, from the disk
setup25() {   # $1 = foreign | edited: a fresh install, then the owner's sample.txt. Sets ORIG25 (sha), OID25 (dev:ino), a byte copy
    reset25; run_install
    printf 'SAMPLE=synthetic\nAPI_SERVER_KEY=synthetic-key\nAPI_SERVER_PORT=8642\nTELEGRAM_ALLOWED_USERS=555\n' > "${TDIR}/r25.base"
    if [[ "$1" == foreign ]]; then
        cp -- "${TDIR}/r25.base" "$S25"
    else
        own25 write --root home --rel sample.txt --src "${TDIR}/r25.base" --mode 644 >/dev/null
        printf 'OWNER=edit\n' >> "$S25"
    fi
    cp -- "$S25" "${TDIR}/r25.orig"; ORIG25="$(sha25 "$S25")"; OID25="$(stat -c %d:%i "$S25")"
}
h25() {   # norm_hash with the kept object $1 (if any) and the K lines left out (only a copy is changed)
    local c h
    c="$(mktemp -d "${TDIR}/h25.XXXXXX")"
    cp -a -- "${ROOT}/." "$c/"
    [[ -n "${1:-}" ]] && rm -f -- "${c:?}/${FAKE_HOME#"${ROOT}/"}/$1"
    sed -i -E '/^K\t/d; s/[0-9]+:[0-9]+/X/g; s/^(M\thome\tf\t)[0-9a-f]{64}(\t.*\t\.hermes\/\.env)$/\1X\2/' "${c}/${LIBD#"${ROOT}/"}/profile"
    sed -i -E 's/^API_SERVER_KEY=.*/API_SERVER_KEY=X/' "${c}/${HH#"${ROOT}/"}/.env"
    h="$(ROOT="$c"; tree_hash)"; rm -rf -- "${c:?}"; printf '%s' "$h"
}
intr25() {   # $1 = fault point (before-exchange | after-exchange), the rest = env. The env command holds there, then SIGINT. Sets RC25, T25
    local pt=$1 sync="${TDIR}/r25.sync" pid="" bg i; shift
    rm -f -- "$sync"; T25=""
    set -m
    ( export GPT_OWNERSHIP_FAULT="wait-${pt}@sample.txt\$" GPT_OWNERSHIP_SYNC="$sync" "$@"; env25 ) &
    bg=$!
    set +m
    for ((i = 0; i < 600; i++)); do [[ -s "$sync" ]] && break; sleep 0.05; done
    [[ -s "$sync" ]] && pid=$(cat "$sync")
    T25="$(temps25 | head -n 1)"
    [[ -n "$pid" ]] && kill -INT "$pid"
    wait "$bg"
    RC25=$?
    return 0
}
for t in foreign edited; do
    # the uninterrupted merge: the reference trees after it and after its uninstall
    setup25 "$t"; env25
    check "R25-NEW14 ${t}: the uninterrupted merge works (rc 0), no temp, no record" \
        bash -c "[[ $? -eq 0 && -z \"\$(find '$FAKE_HOME' -maxdepth 1 -name '.sample.txt.tmp.*')\" ]] && ! grep -qP '^[DFK]\t' '${LIBD}/profile'"
    NEW25="$(sha25 "$S25")"; HREF25="$(h25)"
    cp -- "$S25" "${TDIR}/r25.new"
    unin; HUN25="$(tree_hash)"
    for v in pre-unlink-eio pre-fsync-eio pre-unrecorded post-unlink-eio post-intr post-fsync-eio; do
        tag="R25-NEW14 ${t} ${v}"
        setup25 "$t"
        K25=""
        case $v in
            pre-unlink-eio)  intr25 before-exchange PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp." ;;
            pre-fsync-eio)   intr25 before-exchange PYTHONPATH="$SHIM11" R11_FSYNC_EIO_AFTER_UNLINK=".sample.txt.tmp." ;;
            pre-unrecorded)  ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp." GPT_OWNERSHIP_FAULT="fail-before-marker-rename@"; env25 )
                             RC25=$?; T25="$(temps25 | head -n 1)" ;;
            post-unlink-eio) ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp."; env25 ); RC25=$?; T25="$(temps25 | head -n 1)" ;;
            post-intr)       intr25 after-exchange ;;
            post-fsync-eio)  ( export PYTHONPATH="$SHIM11" R11_FSYNC_EIO_AFTER_UNLINK=".sample.txt.tmp."; env25 ); RC25=$?
                             T25="$(rec25 | cut -f3 | head -n 1)" ;;
        esac
        check "${tag}: the merge fails (rc != 0) and names its temp"            bash -c "[[ $RC25 -ne 0 && -n '$T25' ]]"
        case $v in
            pre-*)
                check "${tag}: ... not published: the owner's sample.txt is the same object (bytes and dev:ino)" \
                    bash -c "cmp -s '${TDIR}/r25.orig' '$S25' && [[ \$(stat -c %d:%i '$S25') == '$OID25' ]]" ;;
            post-*)
                check "${tag}: ... published: sample.txt holds the merged version"  test "$(sha25 "$S25")" = "$NEW25" ;;
        esac
        case $v in
            pre-unlink-eio|post-intr)
                check "${tag}: ... the message says it stays recorded"            grep -q 'stays recorded' "${TDIR}/r25.err"
                check "${tag}: ... and it is: exactly one record on disk, of that temp name, with the staged sha and the owner's object" \
                    bash -c "[[ \$(grep -c \$'^[DF]\t' '${LIBD}/profile') -eq 1 ]] \
                             && grep -qP '^F\thome\t\Q${T25}\E\t${NEW25}\t[0-9]+:[0-9]+\t${ORIG25}\t\Q${OID25}\E\tsample\.txt$' '${LIBD}/profile'" ;;
            pre-fsync-eio)
                check "${tag}: ... the staged temp was removed (the unlink went through, its fsync did not)"  test ! -e "${FAKE_HOME}/${T25}"
                check "${tag}: ... the message says it stays recorded"            grep -q 'stays recorded' "${TDIR}/r25.err"
                check "${tag}: ... and it is: exactly one record on disk, of that temp name" \
                    bash -c "[[ \$(grep -c \$'^[DF]\t' '${LIBD}/profile') -eq 1 ]] && grep -qP '^F\thome\t\Q${T25}\E\t${NEW25}\t' '${LIBD}/profile'" ;;
            pre-unrecorded)
                check "${tag}: ... the staged temp is left with the new version"  test "$(sha25 "${FAKE_HOME}/${T25}")" = "$NEW25"
                check "${tag}: ... nothing on disk records it"                   bash -c "! grep -qP '^[DFK]\t' '${LIBD}/profile'"
                check "${tag}: ... so the message does NOT say it stays recorded" not grep -q 'stays recorded' "${TDIR}/r25.err"
                check "${tag}: ... it names the full path and says it is not recorded" \
                    bash -c "grep -qF -- '${FAKE_HOME}/${T25}' '${TDIR}/r25.err' && grep -q 'NOT recorded' '${TDIR}/r25.err'" ;;
            post-unlink-eio)
                check "${tag}: ... the owner's object is kept under the temp name (bytes and dev:ino)" \
                    bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]]"
                check "${tag}: ... the marker on disk records it as kept: one exact K line, no temp record" \
                    bash -c "[[ \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 1 ]] && ! grep -qP '^[DF]\t' '${LIBD}/profile' \
                             && grep -qxP 'K\thome\t${ORIG25}\t\Q${OID25}\E\tsample\.txt\t\Q${T25}\E' '${LIBD}/profile'"
                check "${tag}: ... the message names its full path, kept and recorded" \
                    bash -c "grep -qF -- '${FAKE_HOME}/${T25}' '${TDIR}/r25.err' && grep -q 'kept' '${TDIR}/r25.err' && ! grep -q 'NOT recorded' '${TDIR}/r25.err'"
                K25="$T25" ;;
            post-fsync-eio)
                check "${tag}: ... the displaced object went (the ordinary merge), no temp is there" test -z "$(temps25)"
                check "${tag}: ... the record of that temp name is on disk, the only one" \
                    bash -c "[[ \$(grep -c \$'^[DF]\t' '${LIBD}/profile') -eq 1 ]] && grep -qP '^F\thome\t\Q${T25}\E\t${NEW25}\t' '${LIBD}/profile'" ;;
        esac
        if [[ "$v" == post-intr ]]; then
            check "${tag}: ... the temp name holds the owner's object (bytes and dev:ino)" \
                bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]]"
        fi
        if [[ "$v" == pre-unlink-eio ]]; then
            D25="$(rec25)"
            ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp."; env25 )
            check "${tag}: the repeat with the error still there fails (rc != 0)"  test $? -ne 0
            check "${tag}: ... the exact record is still on disk, the only one, the staged temp still there" \
                bash -c "[[ -n '$D25' && \$(grep -c \$'^[DF]\t' '${LIBD}/profile') -eq 1 ]] && grep -qxF -- '$D25' '${LIBD}/profile' \
                         && [[ \$(sha256sum < '${FAKE_HOME}/${T25}' | cut -c1-64) == '$NEW25' ]]"
        fi
        # the repeat with no injected error
        env25
        check "${tag}: the repeat (no injected error) works (rc 0), sample.txt merged" bash -c "[[ $? -eq 0 && \$(sha256sum < '$S25' | cut -c1-64) == '$NEW25' ]]"
        check "${tag}: ... no temp record is left on disk"                     bash -c "! grep -qP '^[DF]\t' '${LIBD}/profile'"
        case $v in
            post-intr)
                check "${tag}: ... it found the owner's object and recorded it as kept: one exact K line" \
                    bash -c "[[ \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 1 ]] && grep -qxP 'K\thome\t${ORIG25}\t\Q${OID25}\E\tsample\.txt\t\Q${T25}\E' '${LIBD}/profile'"
                check "${tag}: ... and said where it is"                       grep -qF -- "${FAKE_HOME}/${T25}" "${TDIR}/r25.err"
                K25="$T25" ;;
            post-unlink-eio)
                check "${tag}: ... the K line is still on disk"                 grep -qxP "K\thome\t${ORIG25}\t\Q${OID25}\E\tsample\.txt\t\Q${T25}\E" "${LIBD}/profile" ;;
            pre-unrecorded)
                check "${tag}: ... the unrecorded staged temp is not touched (no proof it is ours on disk)" test "$(sha25 "${FAKE_HOME}/${T25}")" = "$NEW25"
                rm -f -- "${FAKE_HOME:?}/${T25}" ;;   # the owner removes it, as the message told
        esac
        if [[ -n "$K25" ]]; then
            check "${tag}: ... the owner's object is still there, the same object (bytes and dev:ino)" \
                bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${K25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${K25}') == '$OID25' ]]"
        fi
        LEFT25="$(temps25 | grep -vxF -- "${K25:-//}" || true)"; HNOW25="$(h25 "$K25")"      # in this shell: bash -c does not see temps25
        check "${tag}: ... no other temp, the tree equals the uninterrupted run's"  \
            bash -c "[[ -z '$LEFT25' && -n '$HNOW25' && '$HNOW25' == '$HREF25' ]]"
        unin
        check "${tag}: the uninstall works (rc 0), sample.txt stays merged"     bash -c "[[ $? -eq 0 ]] && cmp -s '${TDIR}/r25.new' '$S25'"
        if [[ -n "$K25" ]]; then
            check "${tag}: ... the owner's object survives the uninstall (bytes and dev:ino)" \
                bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${K25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${K25}') == '$OID25' ]]"
            check "${tag}: ... the uninstall names it as kept"                  grep -qF -- "Kept home:${K25}" "${TDIR}/logs/unin.out"
            rm -f -- "${FAKE_HOME:?}/${K25}"
        fi
        check "${tag}: ... the tree equals the uninstall of the uninterrupted run" test "$(tree_hash)" = "$HUN25"
    done
done
reset25
check "R25 tree back to the start"                                           test "$(tree_hash)" = "$H25"
rm -rf -- "${TDIR:?}/r25.root0"
# =============================== round 26 (Codex r25 NEW-15..18: an unfinished F record is settled by the uninstall; F -> K ordering) ===
# NEW-15  a direct uninstall (no repeat install between the cut and the uninstall) settles every F record: the staged temp is removed
#         (a step of the durable plan, the directory synced before the step is marked), the owner's displaced object is kept and named
#         ("Kept home:<path>"), a temp name that holds anything else stops the uninstall with the full path and the marker stays.
# NEW-16  the F record becomes K only after the directory of the object is synced (an fsync failure there leaves F on disk).
# NEW-17  "recorded as kept" is said only when the marker re-read from the disk holds the K line; with only the F record left the
#         message says so (and names the path).
# NEW-18  the R25 leftover check runs in this shell (a bash -c cannot see the function): proven below, the strict form catches a stray.
# Every case is red on the r25 copy first.
H26="$(tree_hash)"
rm -rf -- "${TDIR:?}/r26.root0"; cp -a -- "$ROOT" "${TDIR}/r26.root0"
reset25() { rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r26.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"; }
leftover25() { temps25 | grep -vxF -- "${1:-//}" || true; }
# NEW-18: the old form of the check passes with a stray temp present (the hole), the strict one does not
reset25; run_install
printf 'stray\n' > "${FAKE_HOME}/.sample.txt.tmp.0123456789"
bash -c "[[ -z \"\$(temps25 | grep -vxF -- '//')\" ]]" 2>/dev/null; OLDRC26=$?
check "R26-NEW18: the old form (function inside bash -c) passes although a stray temp is there (the hole)" test "$OLDRC26" -eq 0
check "R26-NEW18: the strict form sees the stray temp"                             test -n "$(leftover25 '')"
check "R26-NEW18: ... and lets only the named kept object through"                 test -z "$(leftover25 '.sample.txt.tmp.0123456789')"
check "R26-NEW18: no check in this file calls temps25 inside a bash -c string"     bash -c "! grep -nE 'bash -c \"[^\"]*\\\$\\(temps25' '${REPO}/tests/test_gpt_only_no_claude.sh'"
rm -f -- "${FAKE_HOME:?}/.sample.txt.tmp.0123456789"

hasF26() { grep -c $'^F\t' "${LIBD}/profile"; }
hasK26() { grep -c $'^K\t' "${LIBD}/profile"; }
for t in foreign edited; do
    # the references: the uninstall of an install with the owner's sample.txt, and of one with the uninterrupted merge
    setup25 "$t"; env25; NEW25="$(sha25 "$S25")"; cp -- "$S25" "${TDIR}/r25.new"
    unin; HUNM26="$(tree_hash)"
    setup25 "$t"; unin; HREF26="$(tree_hash)"
    # --- NEW-15 (1): SIGINT before the exchange, the unlink of the staged temp fails (EIO), then a DIRECT uninstall
    tag="R26-NEW15 ${t} staged-temp"
    setup25 "$t"
    intr25 before-exchange PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp."
    check "${tag}: the merge was cut: the staged temp and exactly one F record are there" \
        bash -c "[[ $RC25 -ne 0 && -n '$T25' && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 && \$(sha256sum < '${FAKE_HOME}/${T25}' | cut -c1-64) == '$NEW25' ]]"
    cp -a -- "${FAKE_HOME}/${T25}" "${TDIR}/r26.staged"
    rm -f -- "${TDIR}/r26.trace"
    unin GPT_OWNERSHIP_TRACE="${TDIR}/r26.trace"; RCU26=$?
    check "${tag}: the direct uninstall works (rc 0)"                           test "$RCU26" -eq 0
    check "${tag}: ... the staged temp (new .env content) is gone"             test ! -e "${FAKE_HOME}/${T25}"
    check "${tag}: ... the owner's sample.txt is the same object (bytes and dev:ino)" \
        bash -c "cmp -s '${TDIR}/r25.orig' '$S25' && [[ \$(stat -c %d:%i '$S25') == '$OID25' ]]"
    check "${tag}: ... marker and journal are gone, the tree equals the uninstall without a cut" \
        bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' && '$(tree_hash)' == '$HREF26' ]]"
    check "${tag}: ... the directory was synced after the unlink and before the step was marked done (trace)" \
        awk 'BEGIN{r=1} /^mutate unlink .*sample\.txt\.tmp.*\.rm\./{u=1;next} u&&/^fsync-dir/{f=1} u&&/^journal-write step/{if(f)r=0; exit} END{exit r}' "${TDIR}/r26.trace"
    # --- NEW-15 (1b): the staged temp was removed, the fsync of its directory failed: the record only is left
    tag="R26-NEW15 ${t} temp-gone"
    setup25 "$t"
    intr25 before-exchange PYTHONPATH="$SHIM11" R11_FSYNC_EIO_AFTER_UNLINK=".sample.txt.tmp."
    check "${tag}: cut, temp already unlinked, one F record on disk"           bash -c "[[ $RC25 -ne 0 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 && ! -e '${FAKE_HOME}/${T25}' ]]"
    unin; RCU26=$?
    check "${tag}: the direct uninstall works (rc 0), marker gone, tree equals the uninstall without a cut" \
        bash -c "[[ $RCU26 -eq 0 && ! -e '${LIBD}/profile' && '$(tree_hash)' == '$HREF26' ]]"
    # --- NEW-15 (doubt): the temp name holds something that is neither object: nothing is removed, the marker stays
    tag="R26-NEW15 ${t} doubt"
    setup25 "$t"
    intr25 before-exchange PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp."
    rm -f -- "${FAKE_HOME:?}/${T25}"; cp -- "${REFDIR}/foreign" "${FAKE_HOME}/${T25}"; FID26="$(stat -c %d:%i "${FAKE_HOME}/${T25}")"
    unin; RCU26=$?
    check "${tag}: the uninstall refuses (rc != 0), the marker and the F record stay, no journal" \
        bash -c "[[ $RCU26 -ne 0 && -f '${LIBD}/profile' && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 && ! -e '$(jpath)' ]]"
    check "${tag}: ... it names the full path of the temp"                      grep -qF -- "${FAKE_HOME}/${T25}" "${TDIR}/logs/unin.out"
    check "${tag}: ... the foreign object is untouched (bytes and dev:ino)" \
        bash -c "cmp -s '${REFDIR}/foreign' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$FID26' ]]"
    rm -f -- "${FAKE_HOME:?}/${T25}"
    unin; RCU26=$?
    check "${tag}: once the owner moved it away the uninstall works (rc 0), tree equals the uninstall without a cut" \
        bash -c "[[ $RCU26 -eq 0 && ! -e '${LIBD}/profile' && '$(tree_hash)' == '$HREF26' ]]"
    # --- NEW-15 (2): SIGINT right after the exchange, then a DIRECT uninstall: the owner's object is kept and named
    tag="R26-NEW15 ${t} displaced"
    setup25 "$t"
    intr25 after-exchange
    check "${tag}: cut: one F record, the owner's object under the temp name" \
        bash -c "[[ $RC25 -ne 0 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 ]] && cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}'"
    unin; RCU26=$?
    check "${tag}: the direct uninstall works (rc 0), sample.txt stays merged" bash -c "[[ $RCU26 -eq 0 ]] && cmp -s '${TDIR}/r25.new' '$S25'"
    check "${tag}: ... the owner's object survives (bytes and dev:ino)" \
        bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]]"
    check "${tag}: ... the uninstall names it: Kept home:<temp>"                grep -qF -- "Kept home:${T25}" "${TDIR}/logs/unin.out"
    rm -f -- "${FAKE_HOME:?}/${T25}"
    check "${tag}: ... the tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM26"
    # --- NEW-16: the exchange is durable before F becomes K
    tag="R26-NEW16 ${t}"
    setup25 "$t"; rm -f -- "${TDIR}/r26.trace"
    ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp." GPT_OWNERSHIP_TRACE="${TDIR}/r26.trace"; env25 ); RC26=$?
    T26="$(temps25 | head -n 1)"
    check "${tag}: the displaced object is kept (unlink fails): rc != 0, named temp"  bash -c "[[ $RC26 -ne 0 && -n '$T26' ]]"
    check "${tag}: ... the directory of the object is synced after the exchange (trace)" \
        awk 'BEGIN{r=1} /^mutate exchange /{e=1;next} e&&/^fsync-dir .*\/home$/{r=0; exit} END{exit r}' "${TDIR}/r26.trace"
    setup25 "$t"
    ( export PYTHONPATH="$SHIM11" R11_EIO_UNLINK=".sample.txt.tmp." R11_FSYNC_DIR_EIO_AT="/home|env"; env25 ); RC26=$?
    T26="$(temps25 | head -n 1)"
    check "${tag}: the fsync of its directory fails: rc != 0, the owner's object is under the temp name" \
        bash -c "[[ $RC26 -ne 0 && -n '$T26' ]] && cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T26}'"
    check "${tag}: ... the F record stays on disk and there is NO K line (the exchange is not confirmed)" \
        bash -c "[[ \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 && \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 0 ]]"
    check "${tag}: ... the message names the full path"                         grep -qF -- "${FAKE_HOME}/${T26}" "${TDIR}/r25.err"
    check "${tag}: ... and does not say it is recorded as kept"                 not grep -q 'recorded as kept' "${TDIR}/r25.err"
    env25; RC26=$?
    check "${tag}: the repeat (no error) works and records it as kept: one K line, no F" \
        bash -c "[[ $RC26 -eq 0 && \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 1 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 0 ]]"
    # --- NEW-17: the message follows the marker as it is on the disk
    tag="R26-NEW17 ${t}"
    setup25 "$t"
    intr25 after-exchange
    ( export GPT_OWNERSHIP_FAULT="fail-before-marker-rename@"; env25 ); RC26=$?
    check "${tag}: the repeat whose marker save fails: rc != 0, the F record is still the only record, no K" \
        bash -c "[[ $RC26 -ne 0 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 && \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 0 ]]"
    check "${tag}: ... the message names the full path of the owner's object"   grep -qF -- "${FAKE_HOME}/${T25}" "${TDIR}/r25.err"
    check "${tag}: ... and does not claim it is recorded as kept"               not grep -q 'recorded as kept' "${TDIR}/r25.err"
    env25; RC26=$?
    check "${tag}: the next clean repeat works, one K line, and says it is recorded as kept" \
        bash -c "[[ $RC26 -eq 0 && \$(grep -c \$'^K\t' '${LIBD}/profile') -eq 1 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 0 ]] \
                 && grep -q 'recorded as kept' '${TDIR}/r25.err' && grep -qF -- '${FAKE_HOME}/${T25}' '${TDIR}/r25.err'"
    unin
    rm -f -- "${FAKE_HOME:?}/${T25}"
    check "${tag}: the uninstall afterwards works, tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM26"
done
reset25
check "R26 tree back to the start"                                           test "$(tree_hash)" = "$H26"
rm -rf -- "${TDIR:?}/r26.root0"
# =============================== round 27 (Codex r26 NEW-19: kept/info only after the directory of the temp is confirmed; NEW-20: kept lines before the journal goes) ===
# NEW-19  a cut right after the exchange, then an uninstall whose prepare cannot fsync the directory of the displaced object: the plan
#         is NOT published (no journal), the marker and the F record stay, both objects are untouched. A repeat without the error works.
# NEW-20  the kept line is printed before the journal is dropped, and an uninstall that ends with exit 5 (the drop is not confirmed on
#         disk) still lists the kept object.
# Every case is red on the r26 copy first.
H27="$(tree_hash)"
rm -rf -- "${TDIR:?}/r27.root0"; cp -a -- "$ROOT" "${TDIR}/r27.root0"
reset25() { rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r27.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"; }
for t in foreign edited; do
    setup25 "$t"; env25; cp -- "$S25" "${TDIR}/r25.new"
    unin; HUNM27="$(tree_hash)"
    tag="R27-NEW19 ${t}"
    setup25 "$t"
    intr25 after-exchange
    check "${tag}: cut after the exchange: one F record, the owner's object under the temp name" \
        bash -c "[[ $RC25 -ne 0 && \$(grep -c \$'^F\t' '${LIBD}/profile') -eq 1 ]] && cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}'"
    cp -- "${LIBD}/profile" "${TDIR}/r27.marker"; cp -- "$S25" "${TDIR}/r27.merged"
    unin PYTHONPATH="$SHIM11" R11_FSYNC_DIR_EIO_AT="/home|uninstall-prepare"; RCU27=$?
    check "${tag}: the directory of the displaced object cannot be synced in uninstall-prepare: the uninstall fails" test "$RCU27" -ne 0
    check "${tag}: ... no journal was published"                                test ! -e "$(jpath)"
    check "${tag}: ... the marker is byte-identical (the F record stays)"        cmp -s "${TDIR}/r27.marker" "${LIBD}/profile"
    check "${tag}: ... both objects are untouched (the owner's under the temp name, the merged sample.txt)" \
        bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]] && cmp -s '${TDIR}/r27.merged' '$S25'"
    check "${tag}: ... the message names the full path of the temp"              grep -qF -- "${FAKE_HOME}/${T25}" "${TDIR}/logs/unin.out"
    unin; RCU27=$?
    check "${tag}: the repeat without the error works (rc 0) and names the owner's object" \
        bash -c "[[ $RCU27 -eq 0 ]] && grep -qF -- 'Kept home:${T25}' '${TDIR}/logs/unin.out' && cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}'"
    rm -f -- "${FAKE_HOME:?}/${T25}"
    check "${tag}: ... the tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM27"
    # NEW-20: exit 5 (the removal of the journal is not confirmed) still lists the kept object
    tag="R27-NEW20 ${t}"
    setup25 "$t"
    intr25 after-exchange
    unin PYTHONPATH="$SHIM11" R11_FSYNC_EIO_AFTER_UNLINK=".lib.gpt-uninstall-plan"; RCU27=$?
    check "${tag}: the drop of the journal is not confirmed: exit 5"            test "$RCU27" -eq 5
    check "${tag}: ... the marker and the journal are gone (all steps done)"    bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
    check "${tag}: ... and the output still names the owner's object: Kept home:<temp>" grep -qF -- "Kept home:${T25}" "${TDIR}/logs/unin.out"
    check "${tag}: ... the owner's object is there (bytes and dev:ino)" \
        bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]]"
    unin
    rm -f -- "${FAKE_HOME:?}/${T25}"
    check "${tag}: the repeat confirms it, the tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM27"
done
reset25
check "R27 tree back to the start"                                           test "$(tree_hash)" = "$H27"
rm -rf -- "${TDIR:?}/r27.root0"
# =============================== round 28 (Codex r27 NEW-20: a killed run still shows the Kept lines) ===
# SIGKILL of the uninstall right after the unlink of its journal (event journal-unlink): marker and journal are gone, the run's output
# file holds the kept line; the shell must show it before it looks at the exit code (rc 137 went to die without it). Red on the r27 copy.
H28="$(tree_hash)"
rm -rf -- "${TDIR:?}/r28.root0"; cp -a -- "$ROOT" "${TDIR}/r28.root0"
reset25() { rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r28.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"; }
for t in foreign edited; do
    setup25 "$t"; env25; unin; HUNM28="$(tree_hash)"
    tag="R28-NEW20 ${t}"
    # the event number of journal-unlink in an uninstall of this state (both processes of the uninstall count in one file)
    setup25 "$t"; intr25 after-exchange
    rm -f -- "${TDIR}/r28.trace"
    unin GPT_OWNERSHIP_TRACE="${TDIR}/r28.trace"
    N28="$(grep -n '^journal-unlink ' "${TDIR}/r28.trace" | head -n 1 | cut -d: -f1)"
    check "${tag}: the reference uninstall names the kept object and has a journal-unlink event" \
        bash -c "[[ -n '$N28' ]] && grep -qF -- 'Kept home:${T25}' '${TDIR}/logs/unin.out'"
    rm -f -- "${FAKE_HOME:?}/${T25}"
    setup25 "$t"; intr25 after-exchange
    rm -f -- "${TDIR}/r28.cnt" "${TDIR}/r28.mark"
    unin GPT_OWNERSHIP_CUT_AT="${N28}:kill" GPT_OWNERSHIP_CUT_MARK="${TDIR}/r28.mark" GPT_OWNERSHIP_CUT_COUNT="${TDIR}/r28.cnt"; RCU28=$?
    check "${tag}: the uninstall was killed at journal-unlink (rc != 0, the cut is proven)" \
        bash -c "[[ $RCU28 -ne 0 ]] && grep -q 'journal-unlink' '${TDIR}/r28.mark'"
    check "${tag}: ... marker and journal are gone"                              bash -c "[[ ! -e '${LIBD}/profile' && ! -e '$(jpath)' ]]"
    check "${tag}: ... the output still names the owner's object: Kept home:<temp>" grep -qF -- "Kept home:${T25}" "${TDIR}/logs/unin.out"
    check "${tag}: ... the owner's object is there (bytes and dev:ino)" \
        bash -c "cmp -s '${TDIR}/r25.orig' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$OID25' ]]"
    unin
    rm -f -- "${FAKE_HOME:?}/${T25}"
    check "${tag}: a repeat is harmless, the tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM28"
done
reset25
check "R28 tree back to the start"                                           test "$(tree_hash)" = "$H28"
rm -rf -- "${TDIR:?}/r28.root0"
# =============================== round 29 (Codex r28 NEW-21: an F record is never dropped over an object it cannot name) ===
# The owner edited his displaced object in place under the temp name (same inode, new sha256) after a cut: neither the staged nor the
# replaced object any more. The repeat install must keep the F record and stop with the full path (as the direct uninstall does); once
# the owner moved the object away the repeat works. Red on the r28 copy (the record was dropped, nothing named the object).
H29="$(tree_hash)"
rm -rf -- "${TDIR:?}/r29.root0"; cp -a -- "$ROOT" "${TDIR}/r29.root0"
reset25() { rm_all_home; rm -rf -- "${ROOT:?}"; cp -a -- "${TDIR}/r29.root0" "$ROOT"; rm -f -- "$(jpath)" "$(jpath).new"; }
for t in foreign edited; do
    tag="R29-NEW21 ${t}"
    setup25 "$t"; env25; cp -- "$S25" "${TDIR}/r25.new"; unin; HUNM29="$(tree_hash)"
    setup25 "$t"
    intr25 after-exchange
    printf 'owner edit after the cut\n' >> "${FAKE_HOME}/${T25}"
    cp -- "${FAKE_HOME}/${T25}" "${TDIR}/r29.edited"; EID29="$(stat -c %d:%i "${FAKE_HOME}/${T25}")"
    cp -- "${LIBD}/profile" "${TDIR}/r29.marker"
    env25; RC29=$?
    check "${tag}: the repeat install stops (rc != 0)"                           test "$RC29" -ne 0
    check "${tag}: ... the F record is still on disk, the marker is byte-identical" cmp -s "${TDIR}/r29.marker" "${LIBD}/profile"
    check "${tag}: ... the message names the full path of the temp"              grep -qF -- "${FAKE_HOME}/${T25}" "${TDIR}/r25.err"
    check "${tag}: ... the edited object is untouched (bytes and dev:ino)" \
        bash -c "cmp -s '${TDIR}/r29.edited' '${FAKE_HOME}/${T25}' && [[ \$(stat -c %d:%i '${FAKE_HOME}/${T25}') == '$EID29' ]]"
    unin; RCU29=$?
    check "${tag}: the direct uninstall stops as well, naming the path, the marker stays" \
        bash -c "[[ $RCU29 -ne 0 && -f '${LIBD}/profile' ]] && grep -qF -- '${FAKE_HOME}/${T25}' '${TDIR}/logs/unin.out'"
    mv -- "${FAKE_HOME}/${T25}" "${TDIR}/r29.moved"                              # the owner moves it away
    env25; RC29=$?
    check "${tag}: once it is moved away the repeat works (rc 0), no F record left" \
        bash -c "[[ $RC29 -eq 0 ]] && ! grep -qP '^[DF]\t' '${LIBD}/profile'"
    unin
    check "${tag}: the uninstall afterwards works, tree equals the uninstall of the uninterrupted merge" test "$(tree_hash)" = "$HUNM29"
done
reset25
check "R29 tree back to the start"                                           test "$(tree_hash)" = "$H29"
rm -rf -- "${TDIR:?}/r29.root0"
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
