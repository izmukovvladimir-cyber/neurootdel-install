#!/usr/bin/env python3
"""Check that what a client agent's rules point at exists, and that no former client's name is left in them (#2033).

Usage: client_skill_refs_check.py <agent> [--json]
Scans CLAUDE.md, core/*.md, core/school/**/*.md and skills/**/*.md of ~/.claude-lab/<agent>/.claude
(archives, backups, venvs, intake are not scanned) and reports:
  - MISSING-SKILL: `skills/<name>` that is not a directory of the agent;
  - MISSING-PATH:  `skills/<name>/<file>`, `core/...`, `work/...`, `tools/...`, `scripts/...`, `funnels/...` that does not exist
                   (placeholders <..>, {..}, *, $ and dates like YYYY are skipped);
  - MISSING-FILE:  a `NAME.md|py|sh|txt|json|csv` in backticks, no slash, that exists nowhere in the agent folder or ~/bin;
  - FORMER-CLIENT: a name of the previous client (--names REGEX, or FORMER_CLIENT) outside archives.
A line that carries the marker «refs-ok» is skipped (a deliberate historical mention).
Exit: 0 clean, 1 findings, 2 bad usage / agent folder missing.
Why: an agent handed over from one client to the next keeps judging by the old client's rules and names.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from dataclasses import dataclass
from pathlib import Path

LAB = Path(os.environ.get("CSRC_LAB", str(Path.home() / ".claude-lab")))
BIN = Path(os.environ.get("CSRC_BIN", str(Path.home() / "bin")))
FORMER_CLIENT: dict[str, str] = {}  # agent -> regex of the previous client's names; or pass --names REGEX
SKIP_PARTS = {"archive", "transcripts", "node_modules", "venv", "intake", "var", "tmp", "out", "dashi-plugin-claude-code",
              ".git", "__pycache__", ".claude-config", "skills.orig-link"}
OK_MARK = "refs-ok"
TOP_DIRS = ("core", "work", "tools", "scripts", "funnels", "playbooks")
SKILL_RE = re.compile(r"(?<![\w/.-])skills/([A-Za-z0-9_.-]+)((?:/[A-Za-z0-9_.{}<>*$-]+)*)")
PATH_RE = re.compile(r"(?<![\w/.-])((?:" + "|".join(TOP_DIRS) + r")/[A-Za-z0-9_.{}<>*$/-]+)")
FILE_RE = re.compile(r"`([A-Za-z0-9_.-]+\.(?:md|py|sh|txt|json|csv))`")
PLACEHOLDER_RE = re.compile(r"[<>{}*$]|YYYY|NNN|\.\.\.|\bXX")


@dataclass
class Finding:
    kind: str
    file: str
    line: int
    what: str

    def as_dict(self) -> dict[str, object]:
        return {"kind": self.kind, "file": self.file, "line": self.line, "what": self.what}


def scan_files(root: Path) -> list[Path]:
    out: list[Path] = []
    top = [root / "CLAUDE.md"]
    top += sorted((root / "core").glob("*.md"))
    top += sorted((root / "core" / "school").rglob("*.md"))
    skills = root / "skills"
    if skills.is_dir():
        top += sorted(skills.rglob("*.md"))
    for p in top:
        rel = p.relative_to(root).parts[:-1]
        if not p.is_file() or any(x in SKIP_PARTS or x.startswith("archive_") for x in rel):
            continue
        if ".bak" in p.name:
            continue
        out.append(p)
    return out


def known_names(root: Path) -> set[str]:
    names: set[str] = set()
    for dirpath, dirs, files in os.walk(root, followlinks=True):
        dirs[:] = [d for d in dirs if (d not in SKIP_PARTS or d == "transcripts") and not d.startswith("archive_")]
        names.update(files)
    if BIN.is_dir():
        names.update(p.name for p in BIN.iterdir())
    return names


def _clean(token: str) -> str:
    return token.rstrip(".,;:)]»\"'`").rstrip("/")


def check_agent(agent: str, names_re: str | None = None) -> list[Finding]:
    root = LAB / agent / ".claude"
    if not root.is_dir():
        raise FileNotFoundError(str(root))
    pattern = names_re or FORMER_CLIENT.get(agent)
    former = re.compile(pattern, re.I) if pattern else None
    existing = known_names(root)
    findings: list[Finding] = []
    for path in scan_files(root):
        rel = str(path.relative_to(root))
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for n, line in enumerate(lines, 1):
            if OK_MARK in line:
                continue
            for m in SKILL_RE.finditer(line):
                name, sub = _clean(m.group(1)), _clean(m.group(2))
                full = f"skills/{name}{sub}"
                if PLACEHOLDER_RE.search(full) or "{" in name:
                    continue
                if not (root / "skills" / name).is_dir():
                    findings.append(Finding("MISSING-SKILL", rel, n, f"skills/{name}"))
                elif sub and not (root / full).exists():
                    findings.append(Finding("MISSING-PATH", rel, n, full))
            for m in PATH_RE.finditer(line):
                tok = _clean(m.group(1))
                if PLACEHOLDER_RE.search(tok) or ".." in tok or "/" not in tok or tok.startswith("skills/"):
                    continue
                if not any((base / tok).exists() for base in (root, path.parent, root / "core" / "school")):
                    findings.append(Finding("MISSING-PATH", rel, n, tok))
            for m in FILE_RE.finditer(line):
                if m.group(1) not in existing and not PLACEHOLDER_RE.search(m.group(1)):
                    findings.append(Finding("MISSING-FILE", rel, n, m.group(1)))
            if former:
                for m in former.finditer(line):
                    findings.append(Finding("FORMER-CLIENT", rel, n, m.group(0)))
    seen: set[tuple[str, str, int, str]] = set()
    uniq: list[Finding] = []
    for f in findings:
        key = (f.kind, f.file, f.line, f.what)
        if key not in seen:
            seen.add(key)
            uniq.append(f)
    return uniq


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("agent")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--names", help="regex of the former client's names (default: FORMER_CLIENT[agent])")
    try:
        ns = ap.parse_args(argv)
    except SystemExit:
        return 2
    if not re.fullmatch(r"[a-z0-9-]+", ns.agent):
        print("bad agent name", file=sys.stderr)
        return 2
    try:
        findings = check_agent(ns.agent, ns.names)
    except FileNotFoundError as exc:
        print(f"agent folder not found: {exc}", file=sys.stderr)
        return 2
    if ns.json:
        print(json.dumps([f.as_dict() for f in findings], ensure_ascii=False, indent=1))
    else:
        for f in findings:
            print(f"{f.kind:14} {f.file}:{f.line}  {f.what}")
        print(f"client_skill_refs_check {ns.agent}: {len(findings)} finding(s)")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
