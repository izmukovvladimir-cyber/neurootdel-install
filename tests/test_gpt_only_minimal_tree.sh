#!/usr/bin/env bash
# Acceptance run of the SOLO GPT files in isolation (Hermes's scenario): a copy of the tree with ONLY the files of
# scripts/solo-gpt.files, scripts/solo-gpt.files and scripts/build-solo-gpt.sh, tests/test_gpt_only_e2e.sh and
# tests/test_solo_gpt_build.sh; both suites run with a clean environment (env -i, PATH=/usr/bin:/bin, a temporary HOME and
# TMPDIR) and, when this script runs as root, as an unprivileged uid without supplementary groups (setpriv).
# Without root the uid is whatever the caller is: the privilege drop cannot be done and is reported, never faked.
# The root branch (setpriv, chowned private home/tmp, 0755 work dir) is correct by construction and NOT verified on the build host
# (no root there): it is verified by whoever runs this as root.
# Run: bash tests/test_gpt_only_minimal_tree.sh [repo]
set -euo pipefail
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
W="$(mktemp -d)"
trap 'rm -rf "${W:?}"' EXIT
chmod 0755 "$W"      # mktemp makes it 0700: the unprivileged test uid must be able to traverse it (its parent, /tmp, is world-searchable)
PASS=0; FAIL=0
check() { local n=$1; shift; if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$n"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n" >&2; fi; }

T="${W}/tree"; mkdir -p "$T" "${W}/home" "${W}/tmp"
while IFS= read -r f; do
    [[ -z "$f" || "$f" == \#* ]] && continue
    mkdir -p "${T}/$(dirname "$f")"; cp -p "${REPO}/${f}" "${T}/${f}"
done < "${REPO}/scripts/solo-gpt.files"
for f in scripts/solo-gpt.files scripts/build-solo-gpt.sh tests/test_gpt_only_e2e.sh tests/test_solo_gpt_build.sh; do
    mkdir -p "${T}/$(dirname "$f")"; cp -p "${REPO}/${f}" "${T}/${f}"
done
chmod -R a+rX "$T"
check "the minimal tree holds only the solo files + the build script + the two suites" \
    test "$(cd "$T" && find . -type f | wc -l)" -eq $(( $(grep -vc '^\(#\|$\)' "${REPO}/scripts/solo-gpt.files") + 4 ))

DROP=()
if [[ "$(id -u)" == 0 ]] && command -v setpriv >/dev/null 2>&1; then
    # root branch: the test uid gets a PRIVATE home and tmp that it owns; everything else it only reads (the tree: a+rX under a 0755 dir)
    TUID="$(id -u nobody)"; TGID="$(id -g nogroup 2>/dev/null || id -g nobody)"
    chown -R "${TUID}:${TGID}" "${W}/home" "${W}/tmp"; chmod 0700 "${W}/home" "${W}/tmp"
    DROP=(setpriv --reuid="$TUID" --regid="$TGID" --clear-groups)
else
    printf 'note: not root, no privilege drop (uid %s, groups: %s)\n' "$(id -u)" "$(id -G)" >&2
fi
# a file system whose directory fsync answers EBADF (the acceptance host) lets the install work and stops the uninstall by design
# (r17 N4): both are checked in tests/test_gpt_only_no_claude.sh, rounds 18 and 19 (19: through install.sh), so these suites run without that fault
run() {   # <suite> <logfile>
    "${DROP[@]}" env -i PATH=/usr/bin:/bin HOME="${W}/home" TMPDIR="${W}/tmp" LANG=C.UTF-8 bash "${T}/tests/$1" > "$2" 2>&1
}
RC=0; run test_gpt_only_e2e.sh "${W}/e2e.log" || RC=$?
check "e2e suite: rc 0"                                  test "$RC" -eq 0
check "e2e suite: every check passes (73 of 73)"          grep -q '^73 passed, 0 failed' "${W}/e2e.log"
RC=0; run test_solo_gpt_build.sh "${W}/build.log" || RC=$?
check "build suite: rc 0"                                test "$RC" -eq 0
check "build suite: no failure"                          bash -c "! grep -q '^FAIL' '${W}/build.log' && grep -q ' 0 failed' '${W}/build.log'"
[[ "$FAIL" == 0 ]] || { tail -n 8 "${W}/e2e.log" >&2; tail -n 5 "${W}/build.log" >&2; }
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
