#!/usr/bin/env python3
"""Skills by role for a Hermes home (#2068 G2): the role's skills stay active, the rest goes to an archive.

Installed by neurootdel-install into <lib dir>. Run as the agent user:
  - by the installer for each Hermes role it writes:  hermes-skills-archive.py --home <hermes home> --role <role>
  - hourly from /etc/cron.d/<user>-hermes-skills:      hermes-skills-archive.py --scan <agent home>
    (every <agent home>/.hermes* dir with a .neurootdel-role file, the installer writes it).

Why: every active skill costs context on every turn. The owner's rule (15-20 active, the rest in an archive the agent
knows and pulls on demand): <home>/skills keeps the role's set plus every meta/* skill (onboarding, skills-archive);
everything else moves to <home>/skills-archive/<category>/<name>, listed in skills-archive/INDEX.md and in the index
skill skills/meta/skills-archive/SKILL.md, which tells the agent how to use an archived skill.

One archive pass per home. The engine seeds its bundled skills into <home>/skills when the gateway first starts,
which may be after the install: until a pass has found a skill to sort (anything outside meta/), nothing is stamped
and the cron tries again. After the pass, skills-archive/.first-pass-done is written and later runs move nothing:
a skill the owner or the agent made after that pass stays active, and so does an archived skill the owner moved back.
A home that already has skills-archive/INDEX.md (sorted by hand before this tool) is stamped as it is. On the first
pass of an older home, a skill the agent made itself before it is archived like any other (moved, listed in the
index, never deleted). Only category dirs the pass emptied are removed (their DESCRIPTION.md moves along).
A later run (installer --update, cron) only refreshes the index skill. Symlinks are never followed or moved.
The engine's skills sync treats a bundled skill missing from <home>/skills as deleted by the user and does not seed
it again (stated in the #2068 brief for tools/skills_sync.py; not checked against the engine here).

Exit codes: 0 done (or nothing to do yet), 2 bad arguments.
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import time
from pathlib import Path

# The role sets. lead / richard: the live reference of 17.12.2026 (the first client's server). jarvis / coder /
# auditor: picked from the same two lists by profession (marketer, programmer, independent checker).
ROLE_SKILLS: dict[str, tuple[str, ...]] = {
    "lead": (
        "productivity/google-workspace", "productivity/docx", "productivity/pdf", "productivity/xlsx",
        "productivity/powerpoint", "productivity/meeting-action-items", "productivity/document-to-action-items",
        "productivity/weekly-review-planning", "research/grounded-citations", "research/competitor-news-monitor",
        "creative/humanizer", "email/email-inbox-triage", "media/youtube-content", "web/blocked-page-recovery",
        "autonomous-ai-agents/hermes-agent", "software-development/hermes-agent-skill-authoring",
    ),
    "richard": (
        "software-development/systematic-debugging", "software-development/codebase-inspection",
        "software-development/github", "software-development/python-debugpy",
        "software-development/hermes-agent-skill-authoring", "devops/sdlc-review", "autonomous-ai-agents/hermes-agent",
        "web/blocked-page-recovery", "research/grounded-citations",
    ),
    "jarvis": (
        "creative/humanizer", "research/grounded-citations", "research/competitor-news-monitor",
        "media/youtube-content", "email/email-inbox-triage", "productivity/google-workspace", "productivity/docx",
        "productivity/pdf", "web/blocked-page-recovery", "autonomous-ai-agents/hermes-agent",
    ),
    "coder": (
        "software-development/systematic-debugging", "software-development/codebase-inspection",
        "software-development/github", "software-development/python-debugpy",
        "software-development/hermes-agent-skill-authoring", "devops/sdlc-review", "autonomous-ai-agents/hermes-agent",
        "web/blocked-page-recovery", "research/grounded-citations",
    ),
    "auditor": (
        "research/grounded-citations", "software-development/codebase-inspection", "devops/sdlc-review",
        "web/blocked-page-recovery", "autonomous-ai-agents/hermes-agent",
    ),
}
STAMP = ".first-pass-done"
ROLE_FILE = ".neurootdel-role"
DESC_RE = re.compile(r"^description:\s*(.+)$", re.M)


def desc(skill_md: Path) -> str:
    try:
        m = DESC_RE.search(skill_md.read_text(encoding="utf-8", errors="ignore"))
    except OSError:
        return ""
    return (m.group(1).strip().strip("\"'") if m else "")[:200]


def skill_dirs(root: Path) -> list[str]:
    """rel paths (posix) of every dir under root holding a SKILL.md; symlinked dirs and files are skipped."""
    out = []
    if not root.is_dir() or root.is_symlink():
        return out
    for cur, dirs, files in os.walk(root, followlinks=False):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and not (Path(cur) / d).is_symlink())
        p = Path(cur)
        if "SKILL.md" in files and not (p / "SKILL.md").is_symlink() and p != root:
            out.append(p.relative_to(root).as_posix())
            dirs[:] = []   # a skill's own subfolders are part of it
    return sorted(out)


def log(home: Path, msg: str) -> None:
    ar = home / "skills-archive"
    try:
        ar.mkdir(exist_ok=True)
        with open(ar / "archive.log", "a", encoding="utf-8") as fh:
            fh.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {msg}\n")
    except OSError:
        pass


def index_rows(ar: Path) -> list[str]:
    return [f"- `{rel}` ({ar / rel}/SKILL.md): {desc(ar / rel / 'SKILL.md')}" for rel in skill_dirs(ar)]


def write_index(home: Path) -> int:
    sk, ar = home / "skills", home / "skills-archive"
    rows = index_rows(ar)
    if not rows:
        return 0
    (ar / "INDEX.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    meta = sk / "meta" / "skills-archive"
    if meta.is_symlink() or (sk / "meta").is_symlink():
        return len(rows)
    meta.mkdir(parents=True, exist_ok=True)
    body = (
        "---\nname: skills-archive\n"
        f"description: Архив скиллов ({len(rows)} шт.). Открой, когда для задачи нет подходящего активного скилла.\n"
        "---\n# Архив скиллов\n\n"
        "Активными держим только скиллы твоей роли, чтобы каждый ход не тратил лишнего.\n"
        f"Остальные лежат в архиве: `{ar}`. Каждый ход они не грузятся.\n\n"
        "Как пользоваться:\n"
        "1. Перед новой задачей, которую активные скиллы не покрывают, прочитай список ниже.\n"
        "2. Если подходящий скилл есть, прочитай его `SKILL.md` по указанному пути целиком и работай по нему.\n"
        "3. Если пользуешься скиллом из архива часто (3+ раз за неделю), скажи владельцу: его стоит сделать активным\n"
        f"   (перенести папку из `{ar}` в `{sk}`; установщик его обратно не уберёт).\n\n"
        "## Список\n" + "\n".join(rows) + "\n"
    )
    target = meta / "SKILL.md"
    if not target.is_symlink():
        target.write_text(body, encoding="utf-8")
    return len(rows)


def archive(home: Path, role: str) -> int:
    """One home. Returns the number of skills moved by this run."""
    keep = set(ROLE_SKILLS[role])
    sk, ar = home / "skills", home / "skills-archive"
    if home.is_symlink() or sk.is_symlink() or ar.is_symlink():
        log(home, "symlink on the path, nothing moved")
        return 0
    moved = 0
    if not (ar / STAMP).exists():
        candidates = [rel for rel in skill_dirs(sk) if not rel.startswith("meta/")]
        if not candidates:
            return 0   # the engine has not seeded its skills yet: the cron comes back
        if (ar / "INDEX.md").is_file():
            # an archive made by hand before this tool (the first client's server): it is the owner's sorting
            (ar / STAMP).write_text(f"role={role} moved=0 (archive made before, kept)\n", encoding="utf-8")
            log(home, "archive made before this tool: kept as it is, nothing moved")
            write_index(home)
            return 0
        ar.mkdir(exist_ok=True)
        emptied: set[Path] = set()
        for rel in candidates:
            if rel in keep:
                continue
            src, dst = sk / rel, ar / rel
            if os.path.lexists(dst):
                log(home, f"exists in the archive, left active: {rel}")
                continue
            try:
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.move(str(src), str(dst))
            except OSError as exc:
                log(home, f"not moved ({type(exc).__name__}), left active: {rel}")
                continue
            moved += 1
            emptied.add(src.parent)
        # only the category dirs this pass emptied go, and only when nothing is left in them but the category's
        # DESCRIPTION.md (it moves along to the archive); nothing of the owner is ever deleted
        for d in sorted(emptied, key=lambda x: len(x.parts), reverse=True):
            while d != sk and sk in d.parents and d.is_dir() and not d.is_symlink():
                left = [c.name for c in d.iterdir()]
                if left == ["DESCRIPTION.md"] and not (d / "DESCRIPTION.md").is_symlink():
                    tgt = ar / d.relative_to(sk) / "DESCRIPTION.md"
                    if not os.path.lexists(tgt):
                        shutil.move(str(d / "DESCRIPTION.md"), str(tgt))
                        left = []
                if left:
                    break
                d.rmdir()
                d = d.parent
        (ar / STAMP).write_text(f"role={role} moved={moved} active={len(skill_dirs(sk))}\n", encoding="utf-8")
        log(home, f"first pass: role={role} moved={moved}")
    write_index(home)
    return moved


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--home", type=Path)
    g.add_argument("--scan", type=Path, help="agent home: every .hermes* dir with a .neurootdel-role file")
    ap.add_argument("--role", choices=sorted(ROLE_SKILLS))
    a = ap.parse_args()
    if a.home is not None:
        if not a.role:
            ap.error("--home needs --role")
        if not a.home.is_dir():
            print(f"no such Hermes home: {a.home}", file=sys.stderr)
            return 2
        n = archive(a.home, a.role)
        print(f"{a.home}: moved={n} active={len(skill_dirs(a.home / 'skills'))}")
        return 0
    for hh in sorted(a.scan.glob(".hermes*")):
        rf = hh / ROLE_FILE
        if not hh.is_dir() or hh.is_symlink() or not rf.is_file() or rf.is_symlink():
            continue
        role = rf.read_text(encoding="utf-8", errors="ignore").strip()
        if role in ROLE_SKILLS:
            try:
                archive(hh, role)
            except OSError as exc:   # one home must not stop the others; the next cron run tries again
                log(hh, f"pass failed ({type(exc).__name__})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
