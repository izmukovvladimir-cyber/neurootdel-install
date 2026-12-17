#!/usr/bin/env bash
# build-client.sh -- the client copy of the installer (SOLO Claude, TEAM, AGENCY): the committed tree of HEAD with the
# PRODUCTION public key of the tariff receipt in lib/azv-receipt.pub, checked before anything is packed. Only the paths
# listed in scripts/client.files ship.
#
# Why: the repo ships lib/azv-receipt.pub as a placeholder (every receipt check fails closed) and stands put a test key
# there; a client server needs the activation server's production public key, or the tariff check refuses the install.
# The production key is not committed; only its fingerprint is (scripts/receipt-pub.sha256, sha256 of the PEM file).
#
# Usage:
#   bash scripts/build-client.sh --receipt-pub <production public key PEM> [OUT_DIR]   (default OUT_DIR: ./dist)
#       -> OUT_DIR/neurootdel-<installer version>/ and OUT_DIR/neurootdel-<version>.tar.gz
#   bash scripts/build-client.sh --check <tree>
#       -> rc 0 only when <tree>/lib/azv-receipt.pub is an Ed25519 public key with the production fingerprint
# Only a PUBLIC key is ever read; a private key given by mistake is refused. Nothing is published or uploaded.
# RELEASE_RECEIPT_SHA256_FILE overrides the fingerprint file (tests only).
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sha_file="${RELEASE_RECEIPT_SHA256_FILE:-${repo}/scripts/receipt-pub.sha256}"

# check_key <pem> -- rc 0 = an Ed25519 public key whose file sha256 is the production fingerprint.
check_key() {
    local pem=$1 want got
    [[ -f "$pem" && ! -L "$pem" ]] || { echo "release check: ${pem} missing or a symlink" >&2; return 1; }
    if grep -q 'PRIVATE KEY' "$pem"; then
        echo "release check: ${pem} holds a PRIVATE key; only the public key ships" >&2
        return 1
    fi
    if ! openssl pkey -pubin -in "$pem" -noout -text 2>/dev/null | grep -q '^ED25519 Public-Key'; then
        echo "release check: ${pem} is not an Ed25519 public key (placeholder or test stub?)" >&2
        return 1
    fi
    want=$(tr -dc '0-9a-f' < "$sha_file" 2>/dev/null || true)
    [[ ${#want} -eq 64 ]] || { echo "release check: no production fingerprint in ${sha_file}" >&2; return 1; }
    got=$(sha256sum "$pem" | cut -d' ' -f1)
    if [[ "$got" != "$want" ]]; then
        echo "release check: ${pem} is not the production receipt key (sha256 ${got:0:12}..., expected ${want:0:12}...): a test key must never reach a client" >&2
        return 1
    fi
}

if [[ "${1:-}" == --check ]]; then
    [[ -n "${2:-}" ]] || { echo "usage: build-client.sh --check <tree>" >&2; exit 2; }
    check_key "${2}/lib/azv-receipt.pub"
    echo "release check: ok (production receipt key)"
    exit 0
fi

[[ "${1:-}" == --receipt-pub && -n "${2:-}" ]] || { echo "usage: build-client.sh --receipt-pub <public key PEM> [OUT_DIR]" >&2; exit 2; }
pub=$2
out="${3:-${repo}/dist}"
check_key "$pub" || { echo "build stopped: the key given is not the production public key" >&2; exit 1; }

version=$(sed -n 's/^readonly INSTALLER_VERSION="\(.*\)"/\1/p' "${repo}/install.sh")
[[ -n "$version" ]] || { echo "no INSTALLER_VERSION in install.sh" >&2; exit 1; }
name="neurootdel-${version}"
dest="${out}/${name}"
[[ -n "$out" && "$dest" != "/" ]] || { echo "bad OUT_DIR" >&2; exit 1; }
if [[ -e "$dest" || -L "$dest" ]]; then
    rm -r -- "${dest:?}" || { echo "cannot remove the previous build dir ${dest}: build stopped" >&2; exit 1; }
fi
rm -f -- "${out}/${name}.tar.gz" || { echo "cannot remove the previous tarball: build stopped" >&2; exit 1; }
mkdir -p "$dest"

# the committed tree only (no stray file of the working copy, no __pycache__), and only the paths of scripts/client.files:
# the activation server code, docs, evidence and tests never reach a client
list="${repo}/scripts/client.files"
[[ -f "$list" ]] || { echo "missing: ${list}" >&2; exit 1; }
mapfile -t paths < <(grep -vE '^(#|$)' "$list")
(( ${#paths[@]} )) || { echo "empty: ${list}" >&2; exit 1; }
deny='^(server-copy|docs|evidence|tests)(/|$)|^scripts/(build-|client\.files|solo-gpt\.files|receipt-pub)'
for f in "${paths[@]}"; do
    if [[ "$f" =~ $deny ]]; then echo "refused: ${f} must never ship to a client" >&2; exit 1; fi
done
git -C "$repo" archive --format=tar HEAD -- "${paths[@]}" | tar -x -C "$dest"
for f in "${paths[@]}"; do
    [[ -e "${dest}/${f}" ]] || { echo "missing in HEAD: ${f}: build stopped" >&2; exit 1; }
done
install -m 0644 -- "$pub" "${dest}/lib/azv-receipt.pub"
check_key "${dest}/lib/azv-receipt.pub" || { echo "build stopped: the key in the build dir did not pass" >&2; exit 1; }

( cd "$out" && tar --sort=name --mtime='2000-01-01' --owner=0 --group=0 --numeric-owner -czf "${name}.tar.gz" "$name" )
echo "artifact: ${dest} (HEAD $(git -C "$repo" rev-parse --short HEAD))"
echo "tarball:  ${out}/${name}.tar.gz"
