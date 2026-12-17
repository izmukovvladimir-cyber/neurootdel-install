#!/usr/bin/env python3
"""Lines of earlier installer releases that the current release no longer has.

usage: gen-previous-lines.py <old release tree> <current tree> [out file]

`install.sh --update` takes a line the update removed from a file for the owner's own text, unless
the installer wrote it. The installer of the previous release is not on the server, so its lines
travel in lib/update-previous-lines.txt (read like every other file under lib/ by the check).
This script writes that file: every line of the old release (docs, tests, .git left out) that is
not in the current one (the output file itself is never read). Run it once per release the students may still run.
"""
from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

SKIP = {".git", "docs", "tests", "evidence", "server-copy"}
OWN = ("lib", "update-previous-lines.txt")   # the file this script writes: never an input
HERE = Path(__file__).resolve().parent.parent


def _helper():
    spec = importlib.util.spec_from_file_location("azv_update", HERE / "lib" / "azv-update.py")
    mod = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    spec.loader.exec_module(mod)
    return mod


def lines_of(tree: Path, mod) -> set[str]:
    known = mod.InstallerText()
    for p in sorted(tree.rglob("*")):
        rel = p.relative_to(tree).parts
        if rel[0] in SKIP or rel == OWN or "__pycache__" in rel or not p.is_file() or p.is_symlink():
            continue
        data = mod._read_regular(str(p))
        lines = mod._lines(data) if data is not None and len(data) <= mod.TEXT_LIMIT else None
        if lines is not None:
            known.add_text("\n".join(lines))
    return known.exact


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    mod = _helper()
    old, cur = lines_of(Path(argv[1]), mod), lines_of(Path(argv[2]), mod)
    delta = sorted(old - cur)
    out = Path(argv[3]) if len(argv) > 3 else HERE / "lib" / "update-previous-lines.txt"
    out.write_text("\n".join(delta) + "\n", encoding="utf-8")
    print(f"{len(delta)} lines -> {out}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
