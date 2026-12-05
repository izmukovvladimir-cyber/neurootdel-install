#!/usr/bin/env python3
"""Tests for lib/client_skill_refs_check.py. Run: python3 tests/test_client_skill_refs_check.py"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SRC = Path(__file__).resolve().parent.parent / "lib" / "client_skill_refs_check.py"
FAIL = 0
NAMES = r"Иван\s+Петров|стоматолог(?!ии)\w*|правил\w*\s+Евгени\w+"


def check(label: str, ok: bool, extra: str = "") -> None:
    global FAIL
    FAIL += not ok
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f"  {extra}"))


def make(files: dict[str, str]) -> Path:
    lab = Path(tempfile.mkdtemp())
    root = lab / "agent-one" / ".claude"
    root.mkdir(parents=True)
    for rel, text in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")
    return lab


def run(lab: Path, *args: str, src: Path = SRC):
    env = {"CSRC_LAB": str(lab), "CSRC_BIN": str(lab / "nobin"), "PATH": "/usr/bin:/bin"}
    extra = [] if "--names" in args else ["--names", NAMES]
    r = subprocess.run([sys.executable, str(src), *args, *extra], text=True, capture_output=True, env=env)
    return r.returncode, r.stdout


GOOD = {
    "CLAUDE.md": "Скилл `skills/demo/SKILL.md`, правила core/rules.md, файл `README.md`.\n",
    "core/rules.md": "см. core/school/playbooks/README.md и playbooks/README.md\n",
    "core/school/playbooks/README.md": "# плейбуки\n",
    "skills/demo/SKILL.md": "# demo\nссылка skills/demo/ref.md\n",
    "skills/demo/ref.md": "x\n",
    "README.md": "x\n",
}

rc, out = run(make(GOOD), "agent-one")
check("clean agent: exit 0", rc == 0 and "0 finding" in out, out)

rc, out = run(make({**GOOD, "CLAUDE.md": "Скилл skills/ghost и skills/demo/nope.md, `core/NOPE.md`, `POMOSHCHNIK_APPLY.md`\n"}), "agent-one")
check("missing skill, skill file, path, bare file: exit 1",
      rc == 1 and all(x in out for x in ("MISSING-SKILL", "skills/ghost", "MISSING-PATH", "skills/demo/nope.md",
                                         "core/NOPE.md", "MISSING-FILE", "POMOSHCHNIK_APPLY.md")), out)

rc, out = run(make({**GOOD, "skills/demo/critic.md": "Проект: Иван Петров, врач-стоматолог.\nПостоянные правила Евгения.\n"}), "agent-one")
check("former client's name found in a skill file", rc == 1 and out.count("FORMER-CLIENT") >= 2, out)

rc, out = run(make({**GOOD, "core/school/03.md": "лектор Евгений ведёт вебинар, тема стоматологии\n"}), "agent-one")
check("Евгений alone / стоматологии are not the former client", rc == 0, out)

rc, out = run(make({**GOOD, "core/rules.md": "Иван Петров была прежним клиентом refs-ok\n"}), "agent-one")
check("refs-ok marker skips the line", rc == 0, out)

rc, out = run(make({**GOOD, "core/school/archive/old.md": "Иван Петров skills/ghost\n", "skills/demo/old.md.bak-1": "Иван Петров\n",
                    "core/school/course/transcripts/t.md": "Иван Петров\n"}), "agent-one")
check("archive, .bak and transcripts are not scanned", rc == 0, out)

rc, out = run(make({**GOOD, "core/rules.md": "`core/<name>.md` `work/YYYYMMDD/x` `core/a*.md` core/x{1,2}.md st_v1..v4\n"}), "agent-one")
check("placeholders are skipped", rc == 0, out)

rc, out = run(make({**GOOD, "core/rules.md": "файл `helper.py`\n"}), "agent-one")
check("bare file missing", rc == 1, out)
lab = make({**GOOD, "core/rules.md": "файл `helper.py`\n"})
(lab / "nobin").mkdir()
(lab / "nobin" / "helper.py").write_text("")
rc, out = run(lab, "agent-one")
check("bare file found in bin: clean", rc == 0, out)

rc, out = run(make({**GOOD, "CLAUDE.md": "skills/ghost\n"}), "agent-one", "--json")
data = json.loads(out)
check("--json output", rc == 1 and data and data[0]["kind"] == "MISSING-SKILL" and data[0]["file"] == "CLAUDE.md", out)

rc, _ = run(make(GOOD), "no-such-agent")
check("unknown agent: exit 2", rc == 2)
rc, _ = run(make(GOOD), "Bad Name")
check("bad name: exit 2", rc == 2)
rc, _ = run(make(GOOD), src=SRC)
check("no args: exit 2", rc == 2)

# mutants
src = SRC.read_text(encoding="utf-8")
mutants = {
    "missing skill dir not reported": ('if not (root / "skills" / name).is_dir():', "if False:"),
    "former client not reported": ("if former:", "if False:"),
    "refs-ok ignored": ("if OK_MARK in line:\n                continue", "if False:\n                continue"),
    "archive scanned": ('"archive", "transcripts",', '"transcripts",'),
}
for name, (old, new) in mutants.items():
    assert src.count(old) == 1, name
    tmp = Path(tempfile.mkdtemp()) / "client_skill_refs_check.py"
    tmp.write_text(src.replace(old, new), encoding="utf-8")
    probes = [
        ({**GOOD, "CLAUDE.md": "skills/ghost\n"}, 1),
        ({**GOOD, "core/rules.md": "Иван Петров\n"}, 1),
        ({**GOOD, "core/rules.md": "Иван Петров refs-ok\n"}, 0),
        ({**GOOD, "core/school/archive/old.md": "Иван Петров skills/ghost\n"}, 0),
    ]
    caught = any(run(make(files), "agent-one", src=tmp)[0] != want for files, want in probes)
    check(f"mutant «{name}» caught", caught)

print(f"\n{'OK' if not FAIL else 'FAILED'}: {FAIL} failed")
sys.exit(1 if FAIL else 0)
