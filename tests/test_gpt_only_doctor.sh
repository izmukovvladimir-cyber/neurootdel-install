#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# The server doctor of the gpt-only profile, THROUGH install.sh (main -> parse_args -> profile_guard -> preflight -> gpt_only_main),
# in the same sandbox as tests/test_gpt_only_e2e.sh: the profile installs a second Hermes agent on GPT, the doctor (~/.hermes-richard,
# unit hermes-richard, own Telegram bot), next to the main agent (~/.hermes, hermes-gpt).
#   (a) install with both tokens: the doctor's unit, home, .env (its own token), role, config, marker; still no Claude anywhere;
#   (b) no doctor token, no tty: refused before anything is written, the message names NEUROOTDEL_RICHARD_BOT_TOKEN;
#   (c) the doctor's bot equal to the agent's: refused; a foreign ~/.hermes-richard or hermes-richard unit: refused;
#   (d) --uninstall: everything both agents' installer wrote is gone, foreign files survive;
#   (e) the doctor's unit is enabled only with the ChatGPT login in ~/.hermes-richard (the agent's login does not count).
# No root, no Hermes, no network: every system tool is a PATH shim, the engine download and getMe are stubs.
# Run: bash tests/test_gpt_only_doctor.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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

ROOT="${TDIR}/root"
HOME_A="${ROOT}/home/agent"
SYSD="${ROOT}/systemd"
CROND="${ROOT}/cron.d"
LIBD="${ROOT}/lib"
LOGS="${TDIR}/logs"
SHIM="${TDIR}/shim"
HH="${HOME_A}/.hermes"
DH="${HOME_A}/.hermes-richard"
TOKEN_G="444555666:GPTabcdefghijklmnopqrstuvwxyz0123456"
TOKEN_R="333333333:RICfakefakefakefakefakefakefake0003"
mkdir -p "$HOME_A" "$SYSD" "$CROND" "$LIBD" "$LOGS" "$SHIM"
chmod 0755 "$HOME_A" "$SYSD" "$CROND" "$LIBD"

# --- foreign files that must survive -------------------------------------------------------------------------
printf 'export FOO=1\n' > "${HOME_A}/.bashrc"
printf 'owner notes\n' > "${HOME_A}/notes.txt"
printf '[Unit]\nDescription=foreign\n' > "${SYSD}/other.service"
printf 'planted by the owner\n' > "${HOME_A}/planted.txt"
FOREIGN=("${HOME_A}/.bashrc" "${HOME_A}/notes.txt" "${SYSD}/other.service" "${HOME_A}/planted.txt")
foreign_hash() { sha256sum "${FOREIGN[@]}" | sha256sum | cut -c1-16; }
tree_hash() { ( cd "$ROOT" && find . -mindepth 1 \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) | sort | sha256sum | cut -c1-16 ); }
# what the engine (its installer, its config commands, the owner's login) made in the two Hermes homes is not the installer's
tree_hash_ex() { ( cd "$ROOT" && find . -mindepth 1 \( -path '*/.hermes' -o -path '*/.hermes-richard' -o -path '*/hermes-agent*' \
    -o -path '*/cfgstore*' -o -name auth.json \) -prune -o \( -type f -printf '%p %m ' -exec sha256sum {} \; -o -printf '%p %m %y\n' \) \
    | sort | sha256sum | cut -c1-16 ); }
engine_only_left() {   # <hermes home>: absent, or nothing but the engine's own output and the owner's login
    [[ ! -e "$1" ]] || [[ -z "$(find "$1" -mindepth 1 -maxdepth 1 ! -name hermes-agent ! -name cfgstore ! -name auth.json ! -name .neurootdel-gpt-kept)" ]]
}

# --- fake os-release, copy of install.sh with only the root check and the os-release path replaced ---------------
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "${ROOT}/os-release"
sed -e 's/\[\[ \$EUID -ne 0 \]\]/[[ 0 -ne 0 ]]/g' -e "s#/etc/os-release#${ROOT}/os-release#g" "${REPO}/install.sh" > "${TDIR}/install-copy.sh"

# --- shims ----------------------------------------------------------------------------------------------------------
mkshim() { printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "%s/%s.log"\nexit %s\n' "$LOGS" "$1" "$2" > "${SHIM}/$1"; chmod +x "${SHIM}/$1"; }
for t in claude node npm bun; do mkshim "$t" 97; done
mkshim curl 22
for t in crontab codex apt-get chown add-apt-repository update-alternatives useradd; do mkshim "$t" 0; done
printf '#!/usr/bin/env bash\nexit 1\n' > "${SHIM}/fuser"
printf '#!/usr/bin/env bash\nprintf "install ok installed"\n' > "${SHIM}/dpkg-query"
cat > "${SHIM}/id" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == -u && -n "${2:-}" ]]; then echo 1000; exit 0; fi
exec /usr/bin/id "$@"
SH
cat > "${SHIM}/sudo" <<'SH'
#!/usr/bin/env bash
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
# systemctl: "show <unit>" answers for THAT unit (loaded from our unit dir when its file is there); FAKE_FRAGMENT_<unit stem>
# makes that one unit loaded from somewhere else (another party's unit of the same name)
cat > "${SHIM}/systemctl" <<SH
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${LOGS}/systemctl.log"
if [[ "\$1" == show ]]; then
    u="\${!#}"; v="FAKE_FRAGMENT_\${u%.service}"; v="\${v//-/_}"
    if [[ -n "\${!v:-}" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "\${!v}"
    elif [[ -f "${SYSD}/\$u" ]]; then printf 'FragmentPath=%s\nLoadState=loaded\n' "${SYSD}/\$u"
    else printf 'FragmentPath=\nLoadState=not-found\n'; fi
    exit 0
fi
if [[ "\$1" == is-active ]]; then echo inactive; exit 3; fi
exit 0
SH
chmod +x "${SHIM}"/*

# --- the wrapper: install.sh's own main(), with the system paths and the two network steps replaced ------------------
cat > "${TDIR}/run.sh" <<SH
#!/usr/bin/env bash
export INSTALL_SH_SOURCED_FOR_TESTING=1 NEUROOTDEL_TEMPLATES_DIR="${REPO}/templates" NEUROOTDEL_INSTALLER_ROOT="${REPO}"
source "${TDIR}/install-copy.sh"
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
tg_get_me() { printf '{"ok":true,"result":{"username":"doctor_test_bot"}}'; }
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
    # SEED_SKILLS=1: the engine seeds its bundled skills into ~/.hermes/skills (a server installed before the onboarding
    # skill: the dirs are the engine's, not this profile's)
    if [[ -n "\${SEED_SKILLS:-}" && ! -e "\${AGENT_HOME}/.hermes/skills" ]]; then
        mkdir -p "\${AGENT_HOME}/.hermes/skills/meta/engine-skill" && echo seeded > "\${AGENT_HOME}/.hermes/skills/meta/engine-skill/SKILL.md"
    fi
}
main "\$@"
SH
# run_install_sh <log name> <args...> -- install.sh's main, no tty, claude first on PATH, Claude settings in the env.
# The doctor's token is DOC_TOKEN (unset DOC_TOKEN: no NEUROOTDEL_RICHARD_BOT_TOKEN at all).
run_install_sh() {
    local name=$1; shift
    ( export PATH="${SHIM}:${PATH}" ANTHROPIC_API_KEY="sk-ant-api03-not-real" CLAUDE_CODE_OAUTH_TOKEN="not-real" \
             NEUROOTDEL_NONINTERACTIVE=1 NEUROOTDEL_BOT_TOKEN="${AGENT_TOKEN-$TOKEN_G}" \
             NEUROOTDEL_TG_USER_ID=555 NEUROOTDEL_USER_NAME=Anna NEUROOTDEL_TIMEZONE=Asia/Bangkok
      unset NEUROOTDEL_RICHARD_BOT_TOKEN EDGELAB_RICHARD_BOT_TOKEN
      [[ -z "${DOC_TOKEN+x}" ]] || export NEUROOTDEL_RICHARD_BOT_TOKEN="$DOC_TOKEN"
      bash "${TDIR}/run.sh" "$@" ) >"${LOGS}/${name}.out" 2>&1
}
login_at() {   # <hermes home>: the owner's ChatGPT login there (what `hermes auth add openai-codex` leaves)
    printf '{"credential_pool":{"openai-codex":[{"id":"x","access_token":"at-not-real","refresh_token":"rt-not-real"}]}}\n' > "$1/auth.json"
}

set +e
H0="$(tree_hash)"
H0EX="$(tree_hash_ex)"
F0="$(foreign_hash)"

# --- (b) no doctor token, no tty: refused before anything is written --------------------------------------------------
( unset DOC_TOKEN; run_install_sh nodoc --profile gpt-only ); RC=$?
check "(b) no doctor token, non-interactive: refused (rc != 0)"         test "$RC" -ne 0
check "(b) ... the message names NEUROOTDEL_RICHARD_BOT_TOKEN"           grep -q 'NEUROOTDEL_RICHARD_BOT_TOKEN' "${LOGS}/nodoc.out"
check "(b) ... and says the doctor is mandatory (ru + en)"              bash -c "grep -q 'server doctor' '${LOGS}/nodoc.out' && grep -q 'Доктор сервера' '${LOGS}/nodoc.out' && grep -qi 'mandatory' '${LOGS}/nodoc.out'"
check "(b) ... no marker written"                                       test ! -e "${LIBD}/profile"
check "(b) ... no ~/.hermes, no ~/.hermes-richard"                      bash -c "[[ ! -e '${HH}' && ! -e '${DH}' ]]"
check "(b) ... before the package step (apt never ran)"                 test ! -e "${LOGS}/apt-get.log"
check "(b) ... the tree is unchanged"                                   test "$(tree_hash)" = "$H0"

# --- (c) the doctor's bot is the agent's bot: refused ------------------------------------------------------------------
DOC_TOKEN="$TOKEN_G" run_install_sh same --profile gpt-only; RC=$?
check "(c) doctor token equal to the agent's: refused (rc != 0)"        test "$RC" -ne 0
check "(c) ... says one bot cannot serve both"                          grep -qi 'same' "${LOGS}/same.out"
check "(c) ... the tree is unchanged"                                   test "$(tree_hash)" = "$H0"
DOC_TOKEN="444555666:DOCabcdefghijklmnopqrstuvwxyz0123456" run_install_sh samebot --profile gpt-only; RC=$?
check "(c) another token of the agent's bot (same bot id): refused"     test "$RC" -ne 0
check "(c) ... the tree is unchanged"                                   test "$(tree_hash)" = "$H0"
DOC_TOKEN="not-a-token" run_install_sh badfmt --profile gpt-only; RC=$?
check "(c) malformed doctor token: refused, tree unchanged"             bash -c "[[ $RC -ne 0 ]] && [[ '$(tree_hash)' == '$H0' ]]"
mkdir -p "$DH"; printf 'mine\n' > "${DH}/notes"
DOC_TOKEN="$TOKEN_R" run_install_sh foreignhome --profile gpt-only; RC=$?
check "(c) a ~/.hermes-richard this profile did not make: refused"      test "$RC" -ne 0
check "(c) ... says it needs a clean server"                            grep -q 'needs a clean server' "${LOGS}/foreignhome.out"
check "(c) ... the foreign dir is untouched"                            bash -c "[[ \"\$(cat '${DH}/notes')\" == mine && \$(ls -A '${DH}' | wc -l) -eq 1 ]]"
rm -rf -- "${DH:?}"
check "(c) ... and nothing else was written"                            test "$(tree_hash)" = "$H0"
( export FAKE_FRAGMENT_hermes_richard=/usr/lib/systemd/system/hermes-richard.service; DOC_TOKEN="$TOKEN_R" run_install_sh foreignunit --profile gpt-only ); RC=$?
check "(c) a loaded hermes-richard unit that is not this profile's: refused" test "$RC" -ne 0
check "(c) ... the tree is unchanged"                                   test "$(tree_hash)" = "$H0"
printf '[Unit]\nDescription=someone else\n' > "${SYSD}/hermes-richard.service"
DOC_TOKEN="$TOKEN_R" run_install_sh foreignfile --profile gpt-only; RC=$?
check "(c) a hermes-richard.service file this profile did not write: refused" test "$RC" -ne 0
check "(c) ... the file is untouched"                                   grep -qx 'Description=someone else' "${SYSD}/hermes-richard.service"
rm -f -- "${SYSD}/hermes-richard.service"
check "(c) ... and nothing else was written"                            test "$(tree_hash)" = "$H0"

# --- (a) install with both tokens ------------------------------------------------------------------------------------
: > "${LOGS}/systemctl.log"
DOC_TOKEN="$TOKEN_R" run_install_sh first --profile gpt-only; RC=$?
tail -n 3 "${LOGS}/first.out" >&2 || true
U="${SYSD}/hermes-richard.service"
check "(a) install with both tokens: rc 0"                              test "$RC" -eq 0
check "(a) the agent is still there (hermes-gpt, ~/.hermes)"            bash -c "[[ -f '${SYSD}/hermes-gpt.service' && -f '${HH}/SOUL.md' ]]"
check "(a) hermes-richard.service is in the unit dir"                   test -f "$U"
check "(a) ... its HERMES_HOME is ~/.hermes-richard"                    grep -qx "Environment=\"HERMES_HOME=${DH}\"" "$U"
check "(a) ... it runs the shared pinned engine as the agent user"      bash -c "grep -qx 'ExecStart=\"${HH}/hermes-agent/.hermes/bin/hermes\" \"gateway\" \"run\"' '$U' && grep -qx 'User=neurootdel' '$U'"
check "(a) ... no placeholder left in it"                               bash -c "! grep -q '{{' '$U'"
# the unit body is the TEAM doctor's GPT unit (templates/hermes-richard.service), only its comments and description differ
REF_U="${TDIR}/ref-richard.service"
( export INSTALL_SH_SOURCED_FOR_TESTING=1; source "${REPO}/install.sh" >/dev/null 2>&1
  render_template "${REPO}/templates/hermes-richard.service" "$REF_U" USER neurootdel HOME "$HOME_A" HERMES_HOME "$DH" \
      HERMES_BIN "${HH}/hermes-agent/.hermes/bin/hermes" ) >/dev/null 2>&1
check "(a) ... same body as the TEAM template hermes-richard.service" \
    bash -c "diff <(grep -vE '^(#|Description=)' '$REF_U') <(grep -vE '^(#|Description=)' '$U') >/dev/null"
check "(a) the doctor's .env holds the doctor's token"                  grep -qx "TELEGRAM_BOT_TOKEN=${TOKEN_R}" "${DH}/.env"
check "(a) ... not the agent's token"                                   bash -c "! grep -qF '${TOKEN_G}' '${DH}/.env'"
check "(a) ... the owner is the allowed user"                           grep -qx 'TELEGRAM_ALLOWED_USERS=555' "${DH}/.env"
check "(a) ... no api_server (port 8642 is the agent's)"                bash -c "! grep -q '^API_SERVER_' '${DH}/.env'"
check "(a) ... mode 600"                                                test "$(stat -c %a "${DH}/.env")" = 600
check "(a) the agent's .env still holds the agent's token"              grep -qx "TELEGRAM_BOT_TOKEN=${TOKEN_G}" "${HH}/.env"
check "(a) the doctor's SOUL.md is the doctor role"                     bash -c "grep -q 'доктор сервера' '${DH}/SOUL.md' && grep -q 'hermes-gpt' '${DH}/SOUL.md'"
check "(a) ... not the agent's role"                                    bash -c "! cmp -s '${HH}/SOUL.md' '${DH}/SOUL.md'"
check "(a) the agent: onboarding skill + brief bank (same as the TEAM main agent)" bash -c "cmp -s '${HH}/skills/meta/onboarding/SKILL.md' '${REPO}/templates/hermes-skills/onboarding/SKILL.md' && cmp -s '${HH}/skills/meta/onboarding/references/brief-bank.md' '${REPO}/skills/onboarding/references/brief-bank.md'"
check "(a) the agent's SOUL: onboarding trigger (agent name first, exam)" bash -c "grep -q '^## Знакомство с владельцем' '${HH}/SOUL.md' && grep -q 'первым вопросом имя агента' '${HH}/SOUL.md'"
check "(a) the doctor: no onboarding (skill, SOUL)"                     bash -c "[[ ! -e '${DH}/skills/meta/onboarding' ]] && ! grep -q 'Знакомство с владельцем' '${DH}/SOUL.md'"
check "(a) the doctor's plugins: factcheck + secretguard files"         bash -c "[[ -s '${DH}/plugins/factcheck/__init__.py' && -s '${DH}/plugins/secretguard/__init__.py' ]]"
check "(a) ... enabled: factcheck + secretguard only"                   bash -c "[[ \"\$(sort '${DH}/cfgstore/plugins' | paste -sd,)\" == factcheck,secretguard ]]"
check "(a) the doctor's provider is openai-codex"                       bash -c "[[ \"\$(cat '${DH}/cfgstore/model.provider')\" == openai-codex ]]"
check "(a) ... and a GPT model"                                         bash -c "[[ \"\$(cat '${DH}/cfgstore/model.default')\" =~ ^gpt-[0-9] ]]"
check "(a) no claude-* / channel-* unit"                                bash -c "! ls '${SYSD}' | grep -qE '^(claude-|channel-)'"
check "(a) exactly the two units of the profile (and the foreign one)"  test "$(ls "$SYSD" | sort | paste -sd,)" = "hermes-gpt.service,hermes-richard.service,other.service"
check "(a) no .claude anywhere in the sandbox"                          test -z "$(find "$ROOT" -name '.claude' -o -name '.claude.json' -o -name 'claude-*')"
check "(a) no anthropic / ANTHROPIC anywhere in the written files"      bash -c "! grep -rIil 'anthropic' '${ROOT}'"
check "(a) the fake claude was never called"                            empty "${LOGS}/claude.log"
for rel in ".hermes-richard" ".hermes-richard/SOUL.md" ".hermes-richard/.env" ".hermes-richard/plugins/secretguard/__init__.py" \
           ".hermes-richard/plugins/factcheck/__init__.py" "hermes-richard.service"; do
    check "(a) the marker lists ${rel}"                                 bash -c "grep -P '^M\t.*\t\Q${rel}\E\$' '${LIBD}/profile' >/dev/null"
done
check "(a) no ChatGPT login: the doctor's unit is not enabled"          bash -c "! grep -qE '^systemctl (enable|restart) hermes-richard' '${LOGS}/systemctl.log'"
check "(a) ... it is kept off"                                          grep -q '^systemctl disable --now hermes-richard.service' "${LOGS}/systemctl.log"
check "(a) the final notes give the doctor's own login command"         grep -qF "HERMES_HOME=${DH} " "${LOGS}/first.out"
check "(a) foreign files byte-identical"                                test "$(foreign_hash)" = "$F0"
H1="$(tree_hash)"

# --- repeat: idempotent; the doctor's token is kept from its .env ----------------------------------------------------
DOC_TOKEN="$TOKEN_R" run_install_sh repeat --profile gpt-only; RC=$?
check "repeat: rc 0"                                                    test "$RC" -eq 0
check "repeat: the tree equals the first install"                       test "$(tree_hash)" = "$H1"
( unset DOC_TOKEN; AGENT_TOKEN="" run_install_sh repeat2 --profile gpt-only ); RC=$?
check "repeat without any token in the env (both kept in the .env files): rc 0" test "$RC" -eq 0
check "... the tree still equals the first install"                    test "$(tree_hash)" = "$H1"
check "... the doctor's token is still the doctor's"                    grep -qx "TELEGRAM_BOT_TOKEN=${TOKEN_R}" "${DH}/.env"
DOC_TOKEN="$TOKEN_G" run_install_sh repeatsame --profile gpt-only; RC=$?
check "repeat with the doctor token = the agent's: refused, tree unchanged" bash -c "[[ $RC -ne 0 ]] && [[ '$(tree_hash)' == '$H1' ]]"

# --- (e) the doctor's unit follows ITS login, not the agent's ----------------------------------------------------------
login_at "$HH"
: > "${LOGS}/systemctl.log"
DOC_TOKEN="$TOKEN_R" run_install_sh login-agent --profile gpt-only; RC=$?
check "(e) agent logged in, doctor not: rc 0"                           test "$RC" -eq 0
check "(e) ... hermes-gpt enabled and started"                          bash -c "grep -q '^systemctl enable hermes-gpt.service' '${LOGS}/systemctl.log' && grep -q '^systemctl restart hermes-gpt.service' '${LOGS}/systemctl.log'"
check "(e) ... hermes-richard NOT enabled (the agent's login is not his)" bash -c "! grep -qE '^systemctl (enable|restart) hermes-richard' '${LOGS}/systemctl.log'"
check "(e) ... the doctor's login command is printed"                   grep -qF "HERMES_HOME=${DH} " "${LOGS}/login-agent.out"
login_at "$DH"
: > "${LOGS}/systemctl.log"
DOC_TOKEN="$TOKEN_R" run_install_sh login-both --profile gpt-only; RC=$?
check "(e) doctor logged in: rc 0"                                      test "$RC" -eq 0
check "(e) ... hermes-richard enabled and started"                      bash -c "grep -q '^systemctl enable hermes-richard.service' '${LOGS}/systemctl.log' && grep -q '^systemctl restart hermes-richard.service' '${LOGS}/systemctl.log'"
rm -f -- "${HH}/auth.json"
: > "${LOGS}/systemctl.log"
DOC_TOKEN="$TOKEN_R" run_install_sh login-doc --profile gpt-only; RC=$?
check "(e) only the doctor logged in: hermes-richard on, hermes-gpt off" \
    bash -c "[[ $RC -eq 0 ]] && grep -q '^systemctl enable hermes-richard.service' '${LOGS}/systemctl.log' && ! grep -q '^systemctl enable hermes-gpt' '${LOGS}/systemctl.log'"
printf '{"credential_pool":{"anthropic":[{"access_token":"x"}],"openai-codex":[{"access_token":"y"}]}}\n' > "${DH}/auth.json"
H_BAD="$(tree_hash)"
DOC_TOKEN="$TOKEN_R" run_install_sh foreigncred --profile gpt-only; RC=$?
check "(e) another provider in the doctor's credential pool: refused"   test "$RC" -ne 0
check "(e) ... the tree is unchanged"                                   test "$(tree_hash)" = "$H_BAD"
login_at "$DH"
check "(e) systemctl never named a Claude unit"                         bash -c "! grep -qE 'channel-|claude' '${LOGS}/systemctl.log'"

# --- (d) uninstall -----------------------------------------------------------------------------------------------------
cp "${DH}/auth.json" "${TDIR}/doc-auth.ref"
: > "${LOGS}/systemctl.log"
# an uninstall cut right after it removed the doctor's role: its journal is there, the next run finishes the plan
JOURNAL="${ROOT}/.lib.gpt-uninstall-plan"
( export GPT_OWNERSHIP_FAULT="crash-after-unlink@.hermes-richard/SOUL.md\$"; run_install_sh uninstall-cut --uninstall ); RC=$?
check "(d) an uninstall cut after the doctor's SOUL.md: rc != 0"        test "$RC" -ne 0
check "(d) ... its journal is there, the doctor's role is gone, the agent's role not yet" \
    bash -c "[[ -f '${JOURNAL}' && ! -e '${DH}/SOUL.md' && -f '${HH}/SOUL.md' && -d '${DH}/plugins' ]]"
run_install_sh uninstall --uninstall; RC=$?
check "(d) --uninstall: rc 0"                                           test "$RC" -eq 0
check "(d) ... the journal of the cut run is finished and gone"         test ! -e "$JOURNAL"
check "(d) the doctor's unit is stopped/disabled, then its file is gone" bash -c "grep -q '^systemctl disable hermes-richard.service' '${LOGS}/systemctl.log' && [[ ! -e '${U}' ]]"
check "(d) the agent's unit file is gone"                               test ! -e "${SYSD}/hermes-gpt.service"
check "(d) every file the installer wrote in ~/.hermes-richard is gone" \
    bash -c "[[ ! -e '${DH}/SOUL.md' && ! -e '${DH}/.env' && ! -e '${DH}/plugins' ]]"
check "(d) every file the installer wrote in ~/.hermes is gone"         bash -c "[[ ! -e '${HH}/SOUL.md' && ! -e '${HH}/.env' && ! -e '${HH}/plugins' ]]"
check "(d) ... the onboarding skill too"                                bash -c "[[ ! -e '${HH}/skills/meta/onboarding/SKILL.md' && ! -e '${HH}/skills/meta/onboarding/references/brief-bank.md' ]]"
check "(d) marker, lib files and cron file are gone"                    bash -c "[[ ! -e '${LIBD}/profile' && ! -e '${LIBD}/hermes-memory-flush.py' && -z \"\$(ls -A '${CROND}')\" ]]"
check "(d) what is left of the Hermes homes is the engine's and the owner's login only" bash -c "$(declare -f engine_only_left); engine_only_left '${HH}' && engine_only_left '${DH}'"
check "(d) the owner's login in ~/.hermes-richard is kept byte-identical" cmp -s "${TDIR}/doc-auth.ref" "${DH}/auth.json"
check "(d) the tree equals the pre-install tree (engine output and logins aside)" test "$(tree_hash_ex)" = "$H0EX"
check "(d) the planted foreign file and the other foreign files survive" test "$(foreign_hash)" = "$F0"
check "(d) the fake claude was never called"                            empty "${LOGS}/claude.log"
run_install_sh uninstall2 --uninstall; RC=$?
check "(d) a second uninstall: rc 0, nothing to do"                     bash -c "[[ $RC -eq 0 ]] && [[ '$(tree_hash_ex)' == '$H0EX' ]]"

# --- (f) the engine's installer makes ~/.hermes/skills itself (stage config, bundled skills): used, never claimed ----
rm -rf -- "${HH:?}" "${DH:?}"   # the engine leftovers of (d): a clean server again
( export SEED_SKILLS=1; DOC_TOKEN="$TOKEN_R" run_install_sh seeded --profile gpt-only ); RC=$?
check "(f) install over the engine's skills dir: rc 0"                  test "$RC" -eq 0
check "(f) ... the engine's dir was not claimed (it stays after the uninstall below)" test -d "${HH}/skills/meta/engine-skill"
check "(f) ... the onboarding skill is written next to the engine's skills" \
    bash -c "cmp -s '${HH}/skills/meta/onboarding/SKILL.md' '${REPO}/templates/hermes-skills/onboarding/SKILL.md' && grep -qx seeded '${HH}/skills/meta/engine-skill/SKILL.md'"
login_at "$HH"; login_at "$DH"
run_install_sh seeded-uninstall --uninstall; RC=$?
check "(f) --uninstall: rc 0, the onboarding skill is gone"              bash -c "[[ $RC -eq 0 && ! -e '${HH}/skills/meta/onboarding' ]]"
check "(f) ... the engine's skill and its dirs survive"                  grep -qx seeded "${HH}/skills/meta/engine-skill/SKILL.md"

[[ -z "${DEBUG_TREE:-}" ]] || { cd "$ROOT" && find . -mindepth 1 | sort; cat "${LOGS}/uninstall.out"; } >&2
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
