#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# End-to-end test of the gpt-only profile THROUGH install.sh (main -> parse_args -> profile_guard -> preflight ->
# gpt_only_main), not through the profile functions:
#   install.sh --profile gpt-only   (clean), the same again (repeat), install.sh --uninstall
# Nothing is real: a copy of install.sh whose only edits are the root check and the os-release path runs under a wrapper
# that points the agent home / lib dir / unit dir / cron dir at a temp tree; apt, useradd, sudo, systemctl, crontab,
# codex, chown, id, fuser, dpkg-query are PATH shims; the engine download and getMe are stubs. A fake `claude`
# (logs, exits 97) is first on PATH. Foreign files planted before the install must survive byte-identical.
# Run: bash tests/test_gpt_only_e2e.sh
set -euo pipefail

# E2E_REPO points the run at another tree, e.g. the unpacked SOLO GPT artifact (then SOLO_E2E=1: the artifact is run
# as shipped, from its own directory, with only the licence stub opened by the test variable).
REPO="${E2E_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOLO_E2E="${SOLO_E2E:-0}"
# E2E_FSYNC_DIR=<errno name> (EBADF: the acceptance host's file system) runs install.sh with the test shim, whose fsync() of a directory
# answers that errno: the install works as usual, the uninstall refuses safely and changes nothing (round 19 of
# tests/test_gpt_only_no_claude.sh runs it; the shim is a harness input of the repo, not a file of the SOLO tree)
E2E_FSYNC_DIR="${E2E_FSYNC_DIR:-}"
TDIR="$(mktemp -d)"
trap '[[ -n "${KEEP_TDIR:-}" ]] || rm -rf "${TDIR:?}"' EXIT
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
empty() { [[ ! -s "$1" ]]; }
same_as() {   # $1 = the expected text, $2 = the file: byte-for-byte against a separate reference file
    local ref; ref="$(mktemp -p "$TDIR")"; printf '%s\n' "$1" > "$ref"; cmp -s "$ref" "$2"
}

ROOT="${TDIR}/root"
HOME_A="${ROOT}/home/agent"
SYSD="${ROOT}/systemd"
CROND="${ROOT}/cron.d"
LIBD="${ROOT}/lib"
LOGS="${TDIR}/logs"
SHIM="${TDIR}/shim"
mkdir -p "$HOME_A/docs" "$SYSD" "$CROND" "$LIBD" "$LOGS" "$SHIM"
chmod 0755 "$HOME_A" "$HOME_A/docs" "$SYSD" "$CROND" "$LIBD"

# --- foreign files that must survive -------------------------------------------------------------------------
printf 'export FOO=1\n' > "${HOME_A}/.bashrc"
printf 'owner notes\n' > "${HOME_A}/notes.txt"
printf '# doc\n' > "${HOME_A}/docs/x.md"
printf '*/5 * * * * agent /usr/bin/true  # foreign cron line\n' > "${CROND}/foreign-job"
printf '[Unit]\nDescription=foreign\n' > "${SYSD}/other.service"
printf '#!/bin/sh\necho other tool\n' > "${LIBD}/other-tool.sh"
FOREIGN=("${HOME_A}/.bashrc" "${HOME_A}/notes.txt" "${HOME_A}/docs/x.md" "${CROND}/foreign-job" "${SYSD}/other.service" "${LIBD}/other-tool.sh")
foreign_hash() { sha256sum "${FOREIGN[@]}" | sha256sum | cut -c1-16; }
tree_hash() { ( cd "$ROOT" && find . -mindepth 1 \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 ); }
# what the engine's own installer made under ~/.hermes is the engine's: the profile never recorded it and never deletes it
# (the same for the server doctor's ~/.hermes-richard: the engine's config commands write there too)
tree_hash_ex() { ( cd "$ROOT" && find . -mindepth 1 \( -path '*/.hermes' -o -path '*/.hermes/hermes-agent*' -o -path '*/.hermes/cfgstore*' \
    -o -path '*/.hermes-richard' -o -path '*/.hermes-richard/cfgstore*' \) -prune -o \
    \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 ); }
engine_only_left() {   # whatever is left of ~/.hermes and ~/.hermes-richard is the engine stub's output and nothing else
    local d
    d="$(find "$ROOT" -type d -name .hermes | head -n 1)"
    [[ -z "$d" ]] || [[ -z "$(find "$d" -mindepth 1 -maxdepth 1 ! -name hermes-agent ! -name cfgstore ! -name .neurootdel-gpt-kept)" ]] || return 1
    d="$(find "$ROOT" -type d -name .hermes-richard | head -n 1)"
    [[ -z "$d" ]] || [[ -z "$(find "$d" -mindepth 1 -maxdepth 1 ! -name cfgstore ! -name .neurootdel-gpt-kept)" ]]
}

# --- fake os-release, copy of install.sh with only the root check and the os-release path replaced ---------------
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "${ROOT}/os-release"
COPY_DIR="$TDIR"
if [[ "$SOLO_E2E" == 1 ]]; then COPY_DIR="${TDIR}/solo"; cp -r "$REPO" "$COPY_DIR"; fi
sed -e 's/\[\[ \$EUID -ne 0 \]\]/[[ 0 -ne 0 ]]/g' -e "s#/etc/os-release#${ROOT}/os-release#g" "${REPO}/install.sh" > "${COPY_DIR}/install-copy.sh"
check "the copy differs from install.sh only in the root check and the os-release path" \
    bash -c "[[ \$(diff '${REPO}/install.sh' '${COPY_DIR}/install-copy.sh' | grep -c '^>') -le 6 ]]"

# --- shims ----------------------------------------------------------------------------------------------------------
mkshim() { printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "%s/%s.log"\nexit %s\n' "$LOGS" "$1" "$2" > "${SHIM}/$1"; chmod +x "${SHIM}/$1"; }
for t in claude node npm bun; do mkshim "$t" 97; done
for t in curl; do mkshim "$t" 22; done
for t in crontab codex apt-get chown add-apt-repository update-alternatives; do mkshim "$t" 0; done
# the agent user does NOT exist at the start: id -u fails and sudo -u <user> refuses until useradd runs (as on a clean server)
export NOUSER_FLAG="${TDIR}/no-user"
: > "$NOUSER_FLAG"
printf '#!/usr/bin/env bash\nprintf "useradd %%s\\n" "$*" >> "%s/useradd.log"\nrm -f "$NOUSER_FLAG"\nexit 0\n' "$LOGS" > "${SHIM}/useradd"
printf '#!/usr/bin/env bash\nexit 1\n' > "${SHIM}/fuser"
printf '#!/usr/bin/env bash\nprintf "install ok installed"\n' > "${SHIM}/dpkg-query"
cat > "${SHIM}/id" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == -u && -n "${2:-}" ]]; then [[ -e "${NOUSER_FLAG:-/nonexistent}" && "$2" == neurootdel ]] && exit 1; echo 1000; exit 0; fi
exec /usr/bin/id "$@"
SH
cat > "${SHIM}/sudo" <<'SH'
#!/usr/bin/env bash
if [[ -e "${NOUSER_FLAG:-/nonexistent}" ]]; then
    for a in "$@"; do [[ "$a" == neurootdel ]] && { echo "sudo: unknown user neurootdel" >&2; exit 1; }; done
fi
while (($#)) && [[ "$1" != -- ]]; do shift; done
shift
exec "$@"
SH
cat > "${SHIM}/install" <<'SH'
#!/usr/bin/env bash
args=()
while (($#)); do case $1 in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
exec /usr/bin/install "${args[@]}"
SH
cat > "${SHIM}/systemctl" <<SH
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${LOGS}/systemctl.log"
if [[ "\$1" == show ]]; then
    u="\${!#}"   # the unit asked about (hermes-gpt, or the doctor's hermes-richard)
    if [[ -n "\${FAKE_FRAGMENT:-}" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "\$FAKE_FRAGMENT"
    elif [[ -f "${SYSD}/\$u" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "${SYSD}/\$u"
    else printf 'FragmentPath=\nLoadState=not-found\n'; fi
    exit 0
fi
[[ "\$1" == daemon-reload && "\${FAKE_RELOAD_FAIL:-0}" == 1 ]] && exit 1
if [[ "\$1" == is-active ]]; then echo inactive; exit 3; fi
exit 0
SH
chmod +x "${SHIM}"/*

# --- the wrapper: install.sh's own main(), with the system paths and the two network steps replaced ------------------
cat > "${TDIR}/run.sh" <<SH
#!/usr/bin/env bash
export INSTALL_SH_SOURCED_FOR_TESTING=1
if [[ "${SOLO_E2E}" == 1 ]]; then export SOLO_LICENSE_TEST_OK=1; else export NEUROOTDEL_TEMPLATES_DIR="${REPO}/templates" NEUROOTDEL_INSTALLER_ROOT="${REPO}"; fi
source "${COPY_DIR}/install-copy.sh"
apply_install_names new
AGENT_HOME="${HOME_A}"
GUARD_LIB_DIR="${LIBD}"
CONFIG_ROOT="${ROOT}/etc"
JARVIS_ENV_DIR="\${CONFIG_ROOT}/jarvis"
CODER_ENV_DIR="\${CONFIG_ROOT}/coder"
GPT_SYSTEMD_DIR="${SYSD}"
GPT_CRON_DIR="${CROND}"
GPT_LOCK_FILE="${TDIR}/gpt.lock"
GPT_AGENT_UID="$(id -u)"; GPT_AGENT_GID="$(id -g)"
export GPT_SYSTEMD_DIR GPT_CRON_DIR GPT_LOCK_FILE GPT_AGENT_UID GPT_AGENT_GID
tg_get_me() { printf '{"ok":true,"result":{"username":"e2e_bot"}}'; }
_install_hermes_engine() {
    local bin="\$(auditor_hermes_bin)"
    mkdir -p "\$(dirname "\$bin")"
    cat > "\$bin" <<'FAKE'
#!/usr/bin/env bash
d="\${HERMES_HOME:?}/cfgstore"; mkdir -p "\$d"
case "\$1 \$2" in
    "config get") cat "\$d/\$3" 2>/dev/null ;;
    "config set") printf '%s' "\$4" > "\$d/\$3" ;;
    "plugins enable") grep -qx "\$3" "\$d/plugins" 2>/dev/null || echo "\$3" >> "\$d/plugins" ;;
esac
exit 0
FAKE
    chmod +x "\$bin"
}
main "\$@"
SH
run_install_sh() {   # install.sh's main with the given arguments, claude first on PATH, Claude settings in the env
    ( export PATH="${SHIM}:${PATH}" ANTHROPIC_API_KEY="sk-ant-api03-not-real" CLAUDE_CODE_OAUTH_TOKEN="not-real" \
             NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="444555666:GPTabcdefghijklmnopqrstuvwxyz0123456" \
             NEUROOTDEL_RICHARD_BOT_TOKEN="333333333:RICfakefakefakefakefakefakefake0003" \
             NEUROOTDEL_TG_USER_ID=555 NEUROOTDEL_USER_NAME=Anna NEUROOTDEL_TIMEZONE=Asia/Bangkok
      if [[ -n "$E2E_FSYNC_DIR" ]]; then export PYTHONPATH="${REPO}/tests/helpers/gpt_ownership_shim" R11_FSYNC_DIR="$E2E_FSYNC_DIR"; fi
      bash "${TDIR}/run.sh" "$@" ) >"${LOGS}/$1.out" 2>&1
}

set +e
GPT_LOCK_FILE_E2E="${TDIR}/gpt.lock"
H0="$(tree_hash)"
tree_hash_ex_pre() { printf %s "$H0EX"; }
H0EX="$(tree_hash_ex)"
F0="$(foreign_hash)"

# --- Python 3.8+ is checked before preflight, before the lock and before any package step ----------------------------------
( export GPT_PYTHON="${TDIR}/no-such-python"; run_install_sh --profile gpt-only ); RCPY=$?
check "no usable Python: install.sh refuses (rc != 0)"          test "$RCPY" -ne 0
check "... says Python 3.8 is needed"                           grep -q 'Python 3.8' "${LOGS}/--profile.out"
check "... before preflight (no 'Ubuntu detected' step)"        bash -c "! grep -q 'detected' '${LOGS}/--profile.out'"
check "... no lock file, no package step, nothing changed"      bash -c "[[ ! -e '${GPT_LOCK_FILE_E2E}' && ! -e '${LOGS}/apt-get.log' ]] && [[ \"\$(cd '${ROOT}' && find . -type f | wc -l)\" -ge 0 ]]"
check "... the tree is unchanged"                               test "$(tree_hash)" = "$H0"

# --- clean install through install.sh ---------------------------------------------------------------------------------
run_install_sh --profile gpt-only; RC=$?
tail -n 3 "${LOGS}/--profile.out" >&2 || true
check "install.sh --profile gpt-only: rc 0"             test "$RC" -eq 0
H1="$(tree_hash)"
# the same without the marker (it records device:inode of what the run wrote) and the agent's .env (a fresh API_SERVER_KEY):
# a later fresh install repeats neither
tree_hash_nm() { ( cd "$ROOT" && find . -mindepth 1 ! -path "./${LIBD#"${ROOT}/"}/profile" ! -path './home/agent/.hermes/.env' ! -name .neurootdel-gpt-kept \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 ); }
H1NM="$(tree_hash_nm)"
check "clean install on a server where the agent user did not exist: user created by the run" bash -c "[[ ! -e '${NOUSER_FLAG}' && -s '${LOGS}/useradd.log' ]]"
check "clean install wrote the profile"                 test "$H1" != "$H0"
check "the marker holds the ownership manifest written by lib/gpt_ownership.py" bash -c "grep -q \$'^M\t' '${LIBD}/profile'"
check "hermes unit, cron file, lib files, marker are there" bash -c "[[ -f '${SYSD}/hermes-gpt.service' && -f '${CROND}/neurootdel-gpt-memory' && -f '${LIBD}/profile' && -f '${LIBD}/hermes-memory-flush.py' ]]"
check "fake claude: log empty"                          empty "${LOGS}/claude.log"
check "node / npm / bun never called"                   bash -c "[[ ! -e '${LOGS}/node.log' && ! -e '${LOGS}/npm.log' && ! -e '${LOGS}/bun.log' ]]"
check "no Claude unit touched through systemctl"        bash -c "! sed 's/hermes-richard\.service//g' '${LOGS}/systemctl.log' | grep -qE 'channel-|claude|richard'"
check "no Anthropic key reached the agent's .env"       bash -c "! grep -qiE 'anthropic|claude' '${HOME_A}/.hermes/.env'"
check "foreign files byte-identical after install"      test "$(foreign_hash)" = "$F0"
check "the unrelated agent-home dir is untouched"       same_as 'owner notes' "${HOME_A}/notes.txt"

# --- repeat install --------------------------------------------------------------------------------------------------
cp "${LOGS}/--profile.out" "${LOGS}/first.out"
run_install_sh --profile gpt-only; RC=$?
check "repeat: rc 0"                                    test "$RC" -eq 0
check "repeat: tree hash equals the first install"      test "$(tree_hash)" = "$H1"
check "repeat: one cron line, not two"                  bash -c "[[ \$(cat '${CROND}'/* | grep -c -- '--nightly-flush') -eq 1 ]]"
check "repeat: fake claude still silent"                empty "${LOGS}/claude.log"
check "repeat: foreign files byte-identical"            test "$(foreign_hash)" = "$F0"

# --- a default run on this server stops; a wrong-profile uninstall alone is not needed -----------------------------------
run_install_sh --stage workshop; RC=$?
check "default install.sh on a gpt-only server: refused" test "$RC" -ne 0
check "... and changed nothing"                         test "$(tree_hash)" = "$H1"

# cron_tick -- the installed cron runs, as on a live server between install and uninstall (used at the end of this test).
# Each line of the profile's cron file is run once as cron would (field 7 on is the command, the agent user is this user): its
# flock and its log redirect leave run.lock and reset.log in the state dir (acceptance 70, defect A). HAR_HOUR keeps the
# nightly save itself out of it (not the 03:xx hour).
cron_tick() {
    local line cmd n=0
    while IFS= read -r line; do
        [[ "$line" =~ ^[0-9*] ]] || continue
        cmd=$(awk '{for (i = 7; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "")}' <<<"$line")
        ( export HAR_HOUR=12; bash -c "$cmd" ) || return 1
        n=$((n + 1))
    done < "${CROND}/neurootdel-gpt-memory"
    [[ "$n" -gt 0 ]]
}
STATE_E2E="${HOME_A}/.claude-lab/shared/state/hermes-auditor-reset"
state_sum() { ( cd "$STATE_E2E" && stat -c '%n %i %s %a' -- * && sha256sum -- * ) | sha256sum | cut -c1-16; }
claude_lab_list() { ( cd "$HOME_A" && find .claude-lab | LC_ALL=C sort | tr '\n' ' ' ); }

# --- uninstall through install.sh ------------------------------------------------------------------------------------
# an uninstall of an existing install needs Python too: refused before preflight and before the lock, the install stays untouched
rm -f "${GPT_LOCK_FILE_E2E}"; H_BEFORE_UNIN="$(tree_hash)"
( export GPT_PYTHON="${TDIR}/no-such-python"; run_install_sh --uninstall ); RCPU=$?
check "no usable Python: --uninstall of an existing install is refused" test "$RCPU" -ne 0
check "... before preflight and before the lock"                bash -c "! grep -q 'detected' '${LOGS}/--uninstall.out' && [[ ! -e '${GPT_LOCK_FILE_E2E}' ]]"
check "... and the install is untouched"                        test "$(tree_hash)" = "$H_BEFORE_UNIN"
if [[ -n "$E2E_FSYNC_DIR" ]]; then
    # the journal of the uninstall (beside the lib dir) is the only path a refused uninstall may leave: the hash sets it aside
    JOURNAL_E2E="$(dirname -- "$LIBD")/.$(basename -- "$LIBD").gpt-uninstall-plan"
    tree_hash_nj() { ( cd "$ROOT" && find . -mindepth 1 ! -path "./${JOURNAL_E2E#"${ROOT}/"}" \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 ); }
    check "the test shim loads under the run's environment (${E2E_FSYNC_DIR} is really injected)" \
        test "$(PYTHONPATH="${REPO}/tests/helpers/gpt_ownership_shim" R11_FSYNC_DIR="$E2E_FSYNC_DIR" python3 -c 'import os; print(os.fsync.__module__)')" = sitecustomize
    H_BEFORE_UNIN_NJ="$(tree_hash_nj)"
    for n in 1 2; do
        run_install_sh --uninstall; RC=$?; cp "${LOGS}/--uninstall.out" "${LOGS}/uninstall-${E2E_FSYNC_DIR}-${n}.out"
        check "uninstall ${n} where a directory fsync answers ${E2E_FSYNC_DIR}: refused (rc != 0)" test "$RC" -ne 0
        check "... the reason is named (its journal cannot be saved or confirmed, with the errno text)" \
            bash -c "grep -qE 'cannot (write|sync the directory of) the uninstall journal' '${LOGS}/--uninstall.out' && grep -qF \"\$(python3 -c 'import errno, os; print(os.strerror(errno.${E2E_FSYNC_DIR}))')\" '${LOGS}/--uninstall.out'"
        check "... no success is claimed"                    bash -c "! grep -qE 'profile removed|Nothing to do' '${LOGS}/--uninstall.out'"
        check "... marker, unit and lib files are still there" \
            bash -c "[[ -f '${LIBD}/profile' && -f '${SYSD}/hermes-gpt.service' && -f '${LIBD}/hermes-memory-flush.py' ]]"
        check "... tree hash (journal aside) equals the one before the uninstall" test "$(tree_hash_nj)" = "$H_BEFORE_UNIN_NJ"
        check "... foreign files byte-identical"             test "$(foreign_hash)" = "$F0"
        check "... fake claude still silent"                 empty "${LOGS}/claude.log"
    done
    printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
    [[ "$FAIL" -eq 0 ]]
    exit
fi
run_install_sh --uninstall; RC=$?
check "install.sh --uninstall: rc 0"                    test "$RC" -eq 0
check "uninstall: tree equals the pre-install tree (engine output kept)" test "$(tree_hash_ex)" = "$(tree_hash_ex_pre)"
check "uninstall: only the engine's own output is left under ~/.hermes" engine_only_left
check "uninstall: foreign files byte-identical"         test "$(foreign_hash)" = "$F0"
check "uninstall: fake claude still silent"             empty "${LOGS}/claude.log"
run_install_sh --uninstall; RC=$?
check "second uninstall: rc 0, nothing to do"           test "$RC" -eq 0
check "second uninstall: changed nothing"               test "$(tree_hash_ex)" = "$(tree_hash_ex_pre)"
check "uninstall: the unit's failed state is cleared"   grep -q 'reset-failed hermes-gpt.service' "${LOGS}/systemctl.log"

# --- install, the cron runs, --uninstall, install again on the same server (acceptance 70, defect A) --------------------------
# What the engine made under ~/.hermes stays after an uninstall; the uninstall marks the home it kept, and a new install uses
# that home again. Where a test needs a clean tree it stands in for the owner and removes that residue.
engine_only_left && rm -rf -- "${HOME_A:?}/.hermes" "${HOME_A:?}/.hermes-richard"
run_install_sh --profile gpt-only; RC=$?
check "install again on the clean tree: rc 0"           test "$RC" -eq 0
cron_tick; RC=$?
check "the installed cron line ran (rc 0)"              test "$RC" -eq 0
check "... it left run.lock and reset.log in the state dir, as on the live server" \
    bash -c "[[ -f '${STATE_E2E}/run.lock' && -f '${STATE_E2E}/reset.log' ]]"
# what a live server has by then (duet-1612): the owner's ChatGPT logins, the plugins' own files, the nightly save's marks
login_e2e() { printf '{"credential_pool":{"openai-codex":[{"id":"x"}]}}\n' > "$1/auth.json"; }
login_e2e "${HOME_A}/.hermes"; login_e2e "${HOME_A}/.hermes-richard"
printf 'plugin state\n' > "${HOME_A}/.hermes/plugins/factcheck/state.json"
printf 'plugin state\n' > "${HOME_A}/.hermes/plugins/secretguard/state.json"
printf 'fp\n' > "${STATE_E2E}/flushed-fp"; printf '1\n' > "${STATE_E2E}/flush-fails"
S_RT="$(state_sum)"; H2NM="$(tree_hash_nm)"
run_install_sh --uninstall; RC=$?
check "uninstall after the cron ran: rc 0"              test "$RC" -eq 0
check "... the cron's run.lock and reset.log stay untouched (the installer did not write them)" test "$(state_sum)" = "$S_RT"
check "... ~/.claude-lab holds nothing but that state dir chain" \
    test "$(claude_lab_list)" = ".claude-lab .claude-lab/shared .claude-lab/shared/state .claude-lab/shared/state/hermes-auditor-reset .claude-lab/shared/state/hermes-auditor-reset/flush-fails .claude-lab/shared/state/hermes-auditor-reset/flushed-fp .claude-lab/shared/state/hermes-auditor-reset/reset.log .claude-lab/shared/state/hermes-auditor-reset/run.lock "
check "... foreign files byte-identical"                test "$(foreign_hash)" = "$F0"
check "... the owner's logins and the plugins' files are kept, both homes carry the kept mark" \
    bash -c "[[ -f '${HOME_A}/.hermes/auth.json' && -f '${HOME_A}/.hermes-richard/auth.json' && -f '${HOME_A}/.hermes/plugins/factcheck/state.json' \
              && -f '${HOME_A}/.hermes/.neurootdel-gpt-kept' && -f '${HOME_A}/.hermes-richard/.neurootdel-gpt-kept' ]]"
run_install_sh --profile gpt-only; RC=$?; cp "${LOGS}/--profile.out" "${LOGS}/reinstall.out"
check "install after --uninstall, over the homes it kept (no manual cleanup): rc 0" test "$RC" -eq 0
check "... the owner's logins byte-identical"           bash -c "grep -q openai-codex '${HOME_A}/.hermes/auth.json' && grep -q openai-codex '${HOME_A}/.hermes-richard/auth.json'"
check "... the kept homes are used, not claimed (no .hermes dir line in the marker)" bash -c "! grep -qP '\t\.hermes(-richard)?$' '${LIBD}/profile'"
check "... no 'needs a clean server' refusal"           bash -c "! grep -q 'needs a clean server' '${LOGS}/reinstall.out'"
check "... tree hash (marker and .env aside) equals the install before the uninstall" test "$(tree_hash_nm)" = "$H2NM"
check "... the agent's .env holds the bot token again"  grep -q '^TELEGRAM_BOT_TOKEN=444555666:' "${HOME_A}/.hermes/.env"
check "... the state dir it left is reused, not claimed (no .claude-lab path in the marker)" bash -c "! grep -q 'claude-lab' '${LIBD}/profile'"
check "... the cron's files are untouched"              test "$(state_sum)" = "$S_RT"
run_install_sh --profile gpt-only; RC=$?
check "repeat over the reused state dir: rc 0"           test "$RC" -eq 0
check "... same tree (marker and .env aside)"           test "$(tree_hash_nm)" = "$H2NM"
cron_tick
S_RT="$(state_sum)"
run_install_sh --uninstall; RC=$?
check "uninstall of the reinstall: rc 0"                test "$RC" -eq 0
check "... the state dir and the cron's files stay as they were" test "$(state_sum)" = "$S_RT"
# the pre-install tree had no ~/.claude-lab: leaving that chain out of today's tree must give the pre-install hash
check "... everything else is back to the pre-install tree (engine output kept)" \
    test "$(cd "$ROOT" && find . -mindepth 1 \( -path '*/.hermes' -o -path '*/.hermes/hermes-agent*' -o -path '*/.hermes/cfgstore*' -o -path '*/.hermes-richard' -o -path '*/.claude-lab' \) -prune -o \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16)" = "$H0EX"
check "... foreign files byte-identical"                test "$(foreign_hash)" = "$F0"

# the owner's STOP in that state dir is the owner's: it is kept, and an install still accepts the leftover
printf 'stop\n' > "${STATE_E2E}/STOP"
engine_only_left && rm -rf -- "${HOME_A:?}/.hermes" "${HOME_A:?}/.hermes-richard"
run_install_sh --profile gpt-only; RC=$?
check "install over the leftover with the owner's STOP: rc 0" test "$RC" -eq 0
check "... STOP byte-identical"                         same_as 'stop' "${STATE_E2E}/STOP"
run_install_sh --uninstall; RC=$?
check "... its uninstall: rc 0, STOP still byte-identical" bash -c "[[ $RC -eq 0 ]] && grep -qx stop '${STATE_E2E}/STOP'"
engine_only_left && rm -rf -- "${HOME_A:?}/.hermes" "${HOME_A:?}/.hermes-richard"

# a ~/.hermes this profile did not keep is still refused, a mark copied from another directory included (it names that dir)
mkdir -p "${HOME_A}/.hermes"; printf 'mine\n' > "${HOME_A}/.hermes/own.txt"
printf 'gpt-only uninstall kept this directory 1:1\n' > "${HOME_A}/.hermes/.neurootdel-gpt-kept"
HF="$(tree_hash_ex)"
run_install_sh --profile gpt-only; RC=$?
check "a foreign ~/.hermes with a forged kept mark: refused" bash -c "[[ $RC -ne 0 ]] && grep -q 'needs a clean server' '${LOGS}/--profile.out'"
check "... nothing changed"                             bash -c "[[ '$(tree_hash_ex)' == '$HF' ]] && grep -qx mine '${HOME_A}/.hermes/own.txt'"
rm -rf -- "${HOME_A:?}/.hermes"

# anything else in ~/.claude-lab is not that leftover: refused as before, nothing changed
for bad in symlink extra-file extra-dir; do
    case "$bad" in
        symlink)    mv -- "${STATE_E2E}/reset.log" "${TDIR}/reset.log.aside"; ln -s -- "${HOME_A}/notes.txt" "${STATE_E2E}/reset.log" ;;
        extra-file) printf 'owner\n' > "${STATE_E2E}/notes.md" ;;
        extra-dir)  mkdir -p -- "${HOME_A}/.claude-lab/shared/memory" ;;
    esac
    H_BAD="$(tree_hash)"
    run_install_sh --profile gpt-only; RC=$?
    check "~/.claude-lab with a ${bad} beside the leftover: install refused" test "$RC" -ne 0
    check "... says it needs a clean server"            grep -q 'needs a clean server' "${LOGS}/--profile.out"
    check "... nothing changed"                         test "$(tree_hash)" = "$H_BAD"
    case "$bad" in
        symlink)    rm -f -- "${STATE_E2E}/reset.log"; mv -- "${TDIR}/reset.log.aside" "${STATE_E2E}/reset.log" ;;
        extra-file) rm -f -- "${STATE_E2E}/notes.md" ;;
        extra-dir)  rmdir -- "${HOME_A}/.claude-lab/shared/memory" ;;
    esac
done
check "owner notes untouched by the symlink case"       same_as 'owner notes' "${HOME_A}/notes.txt"
rm -rf -- "${HOME_A:?}/.claude-lab"
check "with the leftover removed by hand: the tree equals the pre-install tree (engine output kept)" test "$(tree_hash_ex)" = "$(tree_hash_ex_pre)"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
