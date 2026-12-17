#!/usr/bin/env bash
# build-solo-gpt.sh -- packs the SOLO GPT installer artifact: the gpt-only profile and nothing of the TEAM / AGENCY stack.
# Usage: bash scripts/build-solo-gpt.sh [OUT_DIR]      (default OUT_DIR: ./dist)
# Result: OUT_DIR/solo-gpt-<installer version>/  (the exact file list of scripts/solo-gpt.files, install.sh with the
# SOLO_GPT_BUILD line baked to 1) and OUT_DIR/solo-gpt-<version>.tar.gz. Prints the artifact path and the file count.
# Nothing is published or uploaded.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:-${repo}/dist}"
list="${repo}/scripts/solo-gpt.files"
deny='(^|/)(coder|richard|jarvis|channel|team|agency|hooks|skills|memory|shared|rules|checklists|learned-practices)[^/]*(/|$)|templates/solo/|claude|anthropic|team-rules|agency'

[[ -f "$list" ]] || { echo "missing: $list" >&2; exit 1; }
version=$(sed -n 's/^readonly INSTALLER_VERSION="\(.*\)"/\1/p' "${repo}/install.sh")
[[ -n "$version" ]] || { echo "no INSTALLER_VERSION in install.sh" >&2; exit 1; }
name="solo-gpt-${version}"
dest="${out}/${name}"
[[ -n "$out" && "$dest" != "/" ]] || { echo "bad OUT_DIR" >&2; exit 1; }
# a previous build dir is removed completely or the build stops: a leftover file must never be packed into the artifact
if [[ -e "$dest" || -L "$dest" ]]; then
    rm -r -- "${dest:?}" || { echo "cannot remove the previous build dir ${dest}: build stopped" >&2; exit 1; }
fi
[[ ! -e "$dest" ]] || { echo "previous build dir ${dest} is still there: build stopped" >&2; exit 1; }
rm -f -- "${out}/${name}.tar.gz" || { echo "cannot remove the previous tarball: build stopped" >&2; exit 1; }
mkdir -p "$dest"

count=0
while IFS= read -r f; do
    [[ -z "$f" || "$f" == \#* ]] && continue
    if [[ "$f" =~ $deny ]]; then echo "refused: ${f} looks like a TEAM/AGENCY/Claude component" >&2; exit 1; fi
    [[ -f "${repo}/${f}" ]] || { echo "missing: ${f}" >&2; exit 1; }
    mkdir -p "${dest}/$(dirname "$f")"
    cp -p -- "${repo}/${f}" "${dest}/${f}"
    count=$((count + 1))
done < "$list"

# bake the build flag: exactly one line changes
grep -c '^SOLO_GPT_BUILD=0   #@SOLO_GPT_BUILD@$' "${dest}/install.sh" | grep -qx 1 || { echo "install.sh: the SOLO_GPT_BUILD line is missing or not unique" >&2; exit 1; }
sed -i 's/^SOLO_GPT_BUILD=0   #@SOLO_GPT_BUILD@$/readonly SOLO_GPT_BUILD=1/' "${dest}/install.sh"
grep -qx 'readonly SOLO_GPT_BUILD=1' "${dest}/install.sh" || { echo "bake failed" >&2; exit 1; }
chmod 0755 "${dest}/install.sh"

got="$(cd "$dest" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)"
want="$(grep -vE '^(#|$)' "$list" | LC_ALL=C sort)"
[[ "$got" == "$want" ]] || { echo "the build dir does not hold exactly the listed files: build stopped" >&2; exit 1; }
[[ -z "$(cd "$dest" && find . -not -type f -not -type d)" ]] || { echo "the build dir holds something that is not a plain file: build stopped" >&2; exit 1; }

( cd "$out" && tar --sort=name --mtime='2000-01-01' --owner=0 --group=0 --numeric-owner -czf "${name}.tar.gz" "$name" )
echo "artifact: ${dest}"
echo "tarball:  ${out}/${name}.tar.gz"
echo "files:    ${count}"
