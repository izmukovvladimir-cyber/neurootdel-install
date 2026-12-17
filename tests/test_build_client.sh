#!/usr/bin/env bash
# The client copy of the installer carries the production receipt public key, never the placeholder or a test key
# (scripts/build-client.sh). Temp keys only; the production key is never read here. No root needed.
# Run: bash tests/test_build_client.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TDIR="$(mktemp -d)"
trap 'rm -rf "${TDIR:?}"' EXIT
B="${REPO}/scripts/build-client.sh"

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
not() { ! "$@"; }

openssl genpkey -algorithm ed25519 -out "${TDIR}/prod.key" 2>/dev/null
openssl pkey -in "${TDIR}/prod.key" -pubout -out "${TDIR}/prod.pub" 2>/dev/null
openssl genpkey -algorithm ed25519 -out "${TDIR}/test.key" 2>/dev/null
openssl pkey -in "${TDIR}/test.key" -pubout -out "${TDIR}/test.pub" 2>/dev/null
sha256sum "${TDIR}/prod.pub" | cut -d' ' -f1 >"${TDIR}/fp"
export RELEASE_RECEIPT_SHA256_FILE="${TDIR}/fp"

check "fingerprint of the production key is committed (64 hex)" \
    bash -c '[[ "$(tr -dc 0-9a-f <"$1")" =~ ^[0-9a-f]{64}$ ]]' _ "${REPO}/scripts/receipt-pub.sha256"
check "the committed fingerprint is a hash, no key material in the repo" not grep -rq 'BEGIN PUBLIC KEY\|PRIVATE KEY' "${REPO}/scripts/receipt-pub.sha256" "${REPO}/lib/azv-receipt.pub"
check "release check refuses the repo as it is (placeholder)" not bash "$B" --check "$REPO"

OUT="${TDIR}/out"
check "build with the production key passes" bash -c 'bash "$1" --receipt-pub "$2" "$3" >"$3.log" 2>&1' _ "$B" "${TDIR}/prod.pub" "$OUT"
V=$(sed -n 's/^readonly INSTALLER_VERSION="\(.*\)"/\1/p' "${REPO}/install.sh")
D="${OUT}/neurootdel-${V}"
check "artifact carries exactly the production key" cmp -s "${TDIR}/prod.pub" "${D}/lib/azv-receipt.pub"
check "artifact passes the release check" bash "$B" --check "$D"
check "artifact has the installer and its lib" test -s "${D}/install.sh" -a -s "${D}/lib/azv-receipt.py"
check "artifact holds no __pycache__ or worktree leftovers" bash -c '[[ -z "$(find "$1" -name __pycache__ -o -name "*.pyc")" ]]' _ "$D"
check "artifact: only the client paths at the top (install.sh README.md lib scripts skills templates)" \
    test "$(cd "$D" && ls -A | LC_ALL=C sort | paste -sd' ')" = "README.md install.sh lib scripts skills templates"
check "artifact: no activation server code, docs, evidence, tests" \
    bash -c '[[ ! -e "$1/server-copy" && ! -e "$1/docs" && ! -e "$1/evidence" && ! -e "$1/tests" ]]' _ "$D"
check "artifact: scripts/ holds only the memory scripts the installer copies" \
    test "$(cd "${D}/scripts" && ls -A | LC_ALL=C sort | paste -sd' ')" = "compress-warm.sh memory-rotate.sh ov-session-sync.sh rotate-warm.sh trim-hot.sh"
check "artifact: every path the installer reads from its root is there" \
    bash -c 'for p in lib/azv-receipt.py lib/agent-run.py templates/hermes-soul-rules.md skills/onboarding/references/brief-bank.md scripts/trim-hot.sh; do test -s "$1/$p" || exit 1; done' _ "$D"
check "tarball written" test -s "${OUT}/neurootdel-${V}.tar.gz"
check "tarball carries the production key" bash -c 'tar -xzOf "$1" "$2/lib/azv-receipt.pub" | cmp -s - "$3"' _ "${OUT}/neurootdel-${V}.tar.gz" "neurootdel-${V}" "${TDIR}/prod.pub"

check "build refuses a test key" not bash "$B" --receipt-pub "${TDIR}/test.pub" "${TDIR}/out2"
check "... and leaves no artifact" test ! -e "${TDIR}/out2"
check "build refuses a private key" not bash "$B" --receipt-pub "${TDIR}/prod.key" "${TDIR}/out3"
check "build refuses the placeholder" not bash "$B" --receipt-pub "${REPO}/lib/azv-receipt.pub" "${TDIR}/out4"
cp -r "$D" "${TDIR}/swapped"
cp "${TDIR}/test.pub" "${TDIR}/swapped/lib/azv-receipt.pub"
check "release check catches a test key swapped into a built tree" not bash "$B" --check "${TDIR}/swapped"
check "release check refuses an empty fingerprint file" \
    not env RELEASE_RECEIPT_SHA256_FILE=/dev/null bash "$B" --check "$D"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
