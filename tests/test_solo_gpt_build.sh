#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# SOLO GPT build (scripts/build-solo-gpt.sh): the artifact is the gpt-only profile and nothing of TEAM / AGENCY.
#   static  : the artifact's file list is exactly scripts/solo-gpt.files; no coder / richard / jarvis / channel / team /
#             agency / skills / hooks / memory files; every file but install.sh is byte-identical to the tested one;
#   refusal : the artifact refuses --profile default, the team flags, rollback modes and environment that would enable
#             team parts or another template tree; the environment cannot switch the build flag; a normal build is unchanged;
#   licence : the SOLO_LICENSE_CHECK hook refuses by default, passes only with the test variable, is not asked for --uninstall;
#   no-Claude: the artifact itself runs the end-to-end install / repeat / uninstall (tests/test_gpt_only_e2e.sh, SOLO_E2E=1)
#             with a fake claude that must stay silent.
# Nothing is published: the artifact is built into a temp dir.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TDIR="$(mktemp -d)"
trap 'rm -rf "${TDIR:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1
PASS=0; FAIL=0
check() { local name=$1; shift; if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$name"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name" >&2; fi; }

# --- build -------------------------------------------------------------------------------------------------------
bash "${REPO}/scripts/build-solo-gpt.sh" "${TDIR}/dist" > "${TDIR}/build.out" 2>&1
check "build: rc 0"                                    test $? -eq 0
ART="$(sed -n 's/^artifact: //p' "${TDIR}/build.out")"
TAR="$(sed -n 's/^tarball:  //p' "${TDIR}/build.out")"
check "build: artifact dir and tarball exist"          bash -c "[[ -d '$ART' && -f '$TAR' ]]"
EXPECT="$(grep -vE '^(#|$)' "${REPO}/scripts/solo-gpt.files" | LC_ALL=C sort)"
GOT="$(cd "$ART" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)"
check "static: the artifact holds exactly the listed files" test "$GOT" = "$EXPECT"
check "static: file count printed = files on disk"     test "$(sed -n 's/^files: *//p' "${TDIR}/build.out")" = "$(wc -l <<<"$GOT")"
check "static: the tarball holds the same files"       test "$(tar -tzf "$TAR" | grep -vc '/$')" = "$(wc -l <<<"$GOT")"
check "static: no coder/richard/jarvis/channel/team/agency/skills/hooks/memory/shared path" \
    bash -c "! grep -qiE '(^|/)(coder|richard|jarvis|channel|team|agency|skills|hooks|memory|shared|rules|solo/)' <<<'$GOT'"
check "static: no unit file but hermes-gpt"            test "$(grep -c '\.service$' <<<"$GOT")" = 1
for f in $(grep -v '^install.sh$' <<<"$GOT"); do
    [[ "$f" == lib/solo-gpt-license.sh ]] && continue
    check "static: ${f} is byte-identical to the tested file" cmp -s "${REPO}/${f}" "${ART}/${f}"
done
check "static: install.sh differs from the repo's only in the baked flag line" \
    bash -c "[[ \$(diff '${REPO}/install.sh' '${ART}/install.sh' | grep -c '^[<>]') -eq 2 ]]"
check "static: the flag is baked read-only"            grep -qx 'readonly SOLO_GPT_BUILD=1' "${ART}/install.sh"
check "static: the repo build keeps the flag 0"        grep -qx 'SOLO_GPT_BUILD=0   #@SOLO_GPT_BUILD@' "${REPO}/install.sh"
check "static: the artifact never clones the full repo (preflight refuses a missing templates dir)" \
    grep -q 'never fetches the full installer repo' "${ART}/install.sh"
# every repo file that is TEAM / AGENCY stays out
LEFT=0
while IFS= read -r f; do grep -qxF "$f" <<<"$GOT" && LEFT=$((LEFT + 1)); done < <(cd "$REPO" && git ls-files templates/memory templates/shared templates/solo templates/rules skills lib/hooks templates/channel-jarvis.service templates/channel-coder.service 2>/dev/null)
check "static: none of the repo's memory/shared/solo/rules/skills/hooks/channel files shipped" test "$LEFT" -eq 0

# --- a leftover or an unremovable previous build dir never reaches the artifact -------------------------------------
VER="$(basename "$ART")"
DIST2="${TDIR}/dist2"
mkdir -p "${DIST2}/${VER}/ro"
printf 'stray\n' > "${DIST2}/${VER}/ro/coder-stray.sh"
chmod 0555 "${DIST2}/${VER}/ro"          # rm -r of this tree fails (no write on ro/)
RCB=0; bash "${REPO}/scripts/build-solo-gpt.sh" "$DIST2" > "${TDIR}/build2.out" 2>&1 || RCB=$?
check "build: a previous dir that cannot be removed stops the build (rc != 0)" test "$RCB" -ne 0
check "build: ... and no tarball with the stray file was made"   bash -c "[[ ! -e '${DIST2}/${VER}.tar.gz' ]]"
chmod 0755 "${DIST2}/${VER}/ro"
RCB=0; bash "${REPO}/scripts/build-solo-gpt.sh" "$DIST2" > "${TDIR}/build3.out" 2>&1 || RCB=$?
check "build: with a removable leftover the build succeeds"      test "$RCB" -eq 0
check "build: ... and the leftover is not in the artifact"       bash -c "[[ ! -e '${DIST2}/${VER}/ro' ]] && ! tar -tzf '${DIST2}/${VER}.tar.gz' | grep -q stray"
check "build: ... exact file set (18)"                           test "$(cd "${DIST2}/${VER}" && find . -type f | wc -l)" -eq 18
check "build: the onboarding skill, its brief bank and the SOUL trigger ship" bash -c 'for f in templates/hermes-skills/onboarding/SKILL.md templates/hermes-skills/onboarding/references/brief-bank.md templates/hermes-soul-onboarding.md; do test -s "$1/$f" || exit 1; done' _ "${DIST2}/${VER}"
check "build: the shipped brief bank is the repo template, byte for byte (= the Claude skill's: tests/test_onboarding.sh)" cmp -s "${DIST2}/${VER}/templates/hermes-skills/onboarding/references/brief-bank.md" "${REPO}/templates/hermes-skills/onboarding/references/brief-bank.md"
check "build: the Python ownership module is in the artifact and the profile lib calls it" bash -c "[[ -f '${DIST2}/${VER}/lib/gpt_ownership.py' ]] && grep -q 'lib/gpt_ownership.py' '${DIST2}/${VER}/lib/gpt-only-profile.sh' && tar -tzf '${DIST2}/${VER}.tar.gz' | grep -q 'lib/gpt_ownership.py'"
check "build: ... and it compiles on this Python (3.8+ syntax)" python3 -I -c "import ast,sys; ast.parse(open('${DIST2}/${VER}/lib/gpt_ownership.py').read())"

# --- refusals ------------------------------------------------------------------------------------------------------
solo_rc() {   # <install.sh> <args...>: the guard, in a fresh shell, with the environment as given by the caller
    local f=$1; shift
    ( export INSTALL_SH_SOURCED_FOR_TESTING=1; source "$f" >/dev/null 2>&1; set +e; solo_gpt_guard "$@" ) >/dev/null 2>&1
    echo $?
}
A="${ART}/install.sh"
check "refuse: --profile default"                      test "$(solo_rc "$A" --profile default)" -ne 0
check "refuse: --profile=default"                      test "$(solo_rc "$A" --profile=default)" -ne 0
check "refuse: --profile claude"                       test "$(solo_rc "$A" --profile claude)" -ne 0
for flag in --solo --update --azv-owner-rules "--stage workshop" --stage=intensive --rollback "--update-rollback x" --bogus; do
    # shellcheck disable=SC2086
    check "refuse: ${flag}"                            test "$(solo_rc "$A" $flag)" -ne 0
    # shellcheck disable=SC2086
    check "refuse: --profile gpt-only ${flag}"         test "$(solo_rc "$A" --profile gpt-only $flag)" -ne 0
done
check "allow: no arguments (the build is gpt-only)"    test "$(solo_rc "$A")" -eq 0
check "allow: --profile gpt-only"                      test "$(solo_rc "$A" --profile gpt-only)" -eq 0
check "allow: --profile=gpt-only"                      test "$(solo_rc "$A" --profile=gpt-only)" -eq 0
check "allow: --uninstall"                             test "$(solo_rc "$A" --profile gpt-only --uninstall)" -eq 0
for v in NEUROOTDEL_CODER_BOT_TOKEN NEUROOTDEL_GROUP_WATCH_CHAT_ID NEUROOTDEL_TEMPLATES_DIR NEUROOTDEL_INSTALLER_ROOT \
         NEUROOTDEL_STAGE NEUROOTDEL_AZV_KEY NEUROOTDEL_TEAM_MODE NEUROOTDEL_AGENCY_MODE NEUROOTDEL_SUPERVISOR_TG_ID \
         NEUROOTDEL_INSTALL_REF NEUROOTDEL_PLUGIN_COMMIT EDGELAB_STAGE EDGELAB_CODER_BOT_TOKEN; do
    check "refuse: environment ${v}"                   bash -c "export ${v}=x; $(declare -f solo_rc); [[ \$(solo_rc '$A' --profile gpt-only) -ne 0 ]]"
done
check "env cannot switch the build flag off"           bash -c "export SOLO_GPT_BUILD=0; $(declare -f solo_rc); [[ \$(solo_rc '$A' --profile default) -ne 0 ]]"
check "a normal build is unchanged: default profile allowed" test "$(solo_rc "${REPO}/install.sh" --profile default)" -eq 0
check "a normal build: env cannot turn the SOLO guard on" bash -c "export SOLO_GPT_BUILD=1; $(declare -f solo_rc); [[ \$(solo_rc '${REPO}/install.sh' --profile default) -eq 0 ]]"
# through main(): the very first word decides, nothing else runs
main_rc() { ( export INSTALL_SH_SOURCED_FOR_TESTING=1 SOLO_LICENSE_TEST_OK=1; source "$A" >/dev/null 2>&1; set +e; main "$@" ) >/dev/null 2>&1; echo $?; }
check "main: --profile default refused"                test "$(main_rc --profile default)" -ne 0
check "main: --solo refused"                           test "$(main_rc --solo)" -ne 0
check "main: --rollback refused (nothing is rolled back)" test "$(main_rc --rollback)" -ne 0

# --- the licence hook -----------------------------------------------------------------------------------------------
lic_rc() {   # [NAME=value] -- run solo_gpt_license against the artifact with that one variable exported
    ( export INSTALL_SH_SOURCED_FOR_TESTING=1; [[ $# -eq 0 ]] || export "$1"; source "$A" >/dev/null 2>&1; set +e; INSTALLER_ROOT="$ART"; GPT_UNINSTALL=${LIC_UNINSTALL:-0}; solo_gpt_license ) >/dev/null 2>&1
    echo $?
}
check "licence: the stub refuses by default"           test "$(lic_rc)" -ne 0
check "licence: passes only with the test variable"    test "$(lic_rc SOLO_LICENSE_TEST_OK=1)" -eq 0
check "licence: any other value refuses"               test "$(lic_rc SOLO_LICENSE_TEST_OK=yes)" -ne 0
check "licence: not asked for --uninstall"             test "$(LIC_UNINSTALL=1 lic_rc)" -eq 0
check "licence: the shipped file is the refusing stub" grep -q '^SOLO_LICENSE_STUB=1$' "${ART}/lib/solo-gpt-license.sh"
check "licence: the contract paragraph is in the hook file" grep -q 'Contract (one paragraph)' "${ART}/lib/solo-gpt-license.sh"

# --- no Claude: the artifact runs the whole install / repeat / uninstall --------------------------------------------
E2E="$(E2E_REPO="$ART" SOLO_E2E=1 bash "${REPO}/tests/test_gpt_only_e2e.sh" 2>&1 || true)"
printf '%s\n' "$E2E" | grep -E '^FAIL' >&2 || true
check "no-Claude: the artifact's end-to-end run has no failure" bash -c "grep -qE ' 0 failed' <<<'$(tail -n 2 <<<"$E2E" | tr "'" ' ')'"
check "no-Claude: ... and ran the full set (>= 20 checks)" test "$(grep -c '^ok' <<<"$E2E")" -ge 20

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
