#!/usr/bin/env python3
"""#2068 GPT path parity, the parts that run without the installer:
  G2 lib/hermes-skills-archive.py (skills by role, first pass deferred until the engine seeded its skills, one pass only,
     symlinks never followed, --scan by the role file);
  G5 lib/memory-backup.sh takes every Hermes home (memories, SOUL.md, AGENTS.md, handoff.md, decisions.md, skills)
     and ~/business, never auth.json / .env;
  G7 templates/hermes-plugins/continuity (a new session gets handoff.md, reminders, the 15 KB cap).
Run: python3 tests/test_gpt_parity.py
"""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
REPO = Path(__file__).resolve().parent.parent
ARCHIVER = REPO / "lib" / "hermes-skills-archive.py"
BACKUP = REPO / "lib" / "memory-backup.sh"
PLUGIN = REPO / "templates" / "hermes-plugins" / "continuity"


def seed(home: Path, *rels: str) -> None:
    for rel in rels:
        d = home / "skills" / rel
        d.mkdir(parents=True, exist_ok=True)
        (d / "SKILL.md").write_text(f"---\nname: {rel.split('/')[-1]}\ndescription: fixture {rel}\n---\n# {rel}\n")


def active(home: Path) -> list[str]:
    return sorted(p.parent.relative_to(home / "skills").as_posix() for p in (home / "skills").rglob("SKILL.md"))


def run_archiver(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-I", str(ARCHIVER), *args], capture_output=True, text=True, check=False)


class Archiver(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name) / ".hermes-lead"
        self.home.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def test_deferred_until_the_engine_seeds(self):
        seed(self.home, "meta/onboarding")
        r = run_archiver("--home", str(self.home), "--role", "lead")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse((self.home / "skills-archive" / ".first-pass-done").exists(), "stamped before any skill to sort")
        seed(self.home, "productivity/docx", "mlops/train", "gaming/chess")
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertEqual(active(self.home), ["meta/onboarding", "meta/skills-archive", "productivity/docx"])
        self.assertTrue((self.home / "skills-archive" / "mlops" / "train" / "SKILL.md").is_file())
        self.assertFalse((self.home / "skills" / "mlops").exists(), "empty category dir left behind")
        idx = (self.home / "skills-archive" / "INDEX.md").read_text()
        self.assertIn("`gaming/chess`", idx)
        self.assertIn("fixture mlops/train", idx)
        meta = (self.home / "skills" / "meta" / "skills-archive" / "SKILL.md").read_text()
        self.assertIn("Архив скиллов (2 шт.)", meta)
        self.assertIn(str(self.home / "skills-archive"), meta)

    def test_one_pass_only(self):
        seed(self.home, "productivity/docx", "mlops/train")
        run_archiver("--home", str(self.home), "--role", "lead")
        seed(self.home, "owner/mine", "later/bundled")      # made after the pass: stays active
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertIn("owner/mine", active(self.home))
        self.assertIn("later/bundled", active(self.home))

    def test_symlinks_never_followed_or_moved(self):
        outside = Path(self.tmp.name) / "outside" / "evil"
        outside.mkdir(parents=True)
        (outside / "SKILL.md").write_text("---\ndescription: outside\n---\n")
        seed(self.home, "productivity/docx", "mlops/train")
        (self.home / "skills" / "linked").symlink_to(outside.parent)
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertTrue((outside / "SKILL.md").is_file())
        self.assertTrue((self.home / "skills" / "linked").is_symlink())
        self.assertFalse((self.home / "skills-archive" / "linked").exists())

    def test_symlinked_skills_dir_untouched(self):
        real = Path(self.tmp.name) / "real-skills"
        (real / "mlops" / "train").mkdir(parents=True)
        (real / "mlops" / "train" / "SKILL.md").write_text("x")
        (self.home / "skills").symlink_to(real)
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertTrue((real / "mlops" / "train" / "SKILL.md").is_file())

    def test_scan_by_role_file(self):
        doc = Path(self.tmp.name) / ".hermes-richard"
        doc.mkdir()
        seed(doc, "software-development/github", "productivity/docx")
        (doc / ".neurootdel-role").write_text("richard\n")
        other = Path(self.tmp.name) / ".hermes-other"     # no role file: never touched
        other.mkdir()
        seed(other, "productivity/docx", "mlops/train")
        r = run_archiver("--scan", self.tmp.name)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(active(doc), ["meta/skills-archive", "software-development/github"])
        self.assertEqual(active(other), ["mlops/train", "productivity/docx"])

    def test_nothing_of_the_owner_deleted(self):
        seed(self.home, "productivity/docx", "mlops/train")
        (self.home / "skills" / "owner-notes").mkdir()
        (self.home / "skills" / "owner-notes" / "draft.txt").write_text("mine")
        (self.home / "skills" / "mlops" / "DESCRIPTION.md").write_text("category")
        (self.home / "skills" / "gaming" / "chess").mkdir(parents=True)          # a skill being written
        (self.home / "skills" / "gaming" / "chess" / "skill.md").write_text("draft")
        seed(self.home, "gaming/go")
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertEqual((self.home / "skills" / "owner-notes" / "draft.txt").read_text(), "mine")
        self.assertEqual((self.home / "skills" / "gaming" / "chess" / "skill.md").read_text(), "draft")
        self.assertFalse((self.home / "skills" / "mlops").exists())
        self.assertEqual((self.home / "skills-archive" / "mlops" / "DESCRIPTION.md").read_text(), "category")

    def test_archive_made_by_hand_is_kept(self):
        seed(self.home, "productivity/docx", "mlops/train")
        (self.home / "skills-archive").mkdir()
        (self.home / "skills-archive" / "INDEX.md").write_text("- `gaming/chess` (x): y\n")
        run_archiver("--home", str(self.home), "--role", "lead")
        self.assertIn("mlops/train", active(self.home))
        self.assertTrue((self.home / "skills-archive" / ".first-pass-done").is_file())

    def test_dangling_link_in_the_archive_does_not_stop_the_pass(self):
        seed(self.home, "mlops/train", "gaming/chess", "productivity/docx")
        (self.home / "skills-archive" / "mlops").mkdir(parents=True)
        (self.home / "skills-archive" / "mlops" / "train").symlink_to(Path(self.tmp.name) / "nowhere")
        r = run_archiver("--home", str(self.home), "--role", "lead")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("mlops/train", active(self.home))
        self.assertTrue((self.home / "skills-archive" / "gaming" / "chess" / "SKILL.md").is_file())

    def test_role_sets_match_the_live_reference(self):
        spec = importlib.util.spec_from_file_location("hsa", ARCHIVER)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        self.assertEqual(len(mod.ROLE_SKILLS["lead"]), 16)
        self.assertEqual(len(mod.ROLE_SKILLS["richard"]), 9)
        self.assertEqual(set(mod.ROLE_SKILLS), {"lead", "richard", "jarvis", "coder", "auditor"})
        for role, keep in mod.ROLE_SKILLS.items():
            self.assertLessEqual(len(keep), 20, role)


class Continuity(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        os.environ["HERMES_HOME"] = str(self.home)
        spec = importlib.util.spec_from_file_location("plug_continuity", PLUGIN / "__init__.py",
                                                      submodule_search_locations=[str(PLUGIN)])
        self.mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.mod)

    def tearDown(self):
        os.environ.pop("HERMES_HOME", None)
        self.tmp.cleanup()

    def test_new_session_gets_open_items_once(self):
        (self.home / "handoff.md").write_text("# Открытое\n\n- клиент X ждёт прайс до 20.12\n")
        r = self.mod.on_pre_llm_call(session_id="s1")
        self.assertIn("клиент X ждёт прайс", r["context"])
        self.assertIn("decisions.md", r["context"])
        self.assertIsNone(self.mod.on_pre_llm_call(session_id="s1"))
        self.assertIn("клиент X", self.mod.on_pre_llm_call(session_id="s2")["context"])

    def test_empty_template_gives_a_pointer_only(self):
        (self.home / "handoff.md").write_text((REPO / "templates" / "hermes-handoff.md").read_text())
        r = self.mod.on_pre_llm_call(session_id="s1")
        self.assertIn("Открытых пунктов", r["context"])

    def test_plain_text_items_without_list_markers(self):
        (self.home / "handoff.md").write_text("# Открытое\n\n## Сейчас в работе\nДелаю отчёт по продажам, жду файл\n")
        ctx = self.mod.on_pre_llm_call(session_id="s1")["context"]
        self.assertIn("Делаю отчёт по продажам", ctx)
        self.assertNotIn("Открытых пунктов", ctx)

    def test_template_paragraph_matches_the_template_file(self):
        tpl = (REPO / "templates" / "hermes-handoff.md").read_text()
        self.assertFalse(self.mod._has_items(tpl))

    def test_reminder_every_n_turns(self):
        (self.home / "handoff.md").write_text("- a\n")
        got = [self.mod.on_pre_llm_call(session_id="s") for _ in range(self.mod.REMIND_EVERY)]
        self.assertIsNotNone(got[0])
        self.assertTrue(all(g is None for g in got[1:-1]))
        self.assertIn("Напоминание", got[-1]["context"])

    def test_over_the_cap_and_cut(self):
        (self.home / "handoff.md").write_text("- item\n" + "x" * (16 * 1024))
        ctx = self.mod.on_pre_llm_call(session_id="s")["context"]
        self.assertIn("больше потолка 15 КБ", ctx)
        self.assertIn("дальше обрезано", ctx)
        self.assertLess(len(ctx), self.mod.MAX_INJECT + 1500)

    def test_symlinked_handoff_not_read(self):
        secret = self.home / "secret.txt"
        secret.write_text("- secret line\n")
        (self.home / "handoff.md").symlink_to(secret)
        ctx = self.mod.on_pre_llm_call(session_id="s")["context"]
        self.assertNotIn("secret line", ctx)

    def test_registers_pre_llm_call(self):
        hooks = []
        self.mod.register(type("Ctx", (), {"register_hook": lambda _s, n, f: hooks.append(n)})())
        self.assertEqual(hooks, ["pre_llm_call"])
        self.assertIn("pre_llm_call", (PLUGIN / "plugin.yaml").read_text())


class Backup(unittest.TestCase):
    def test_hermes_homes_and_business_in_the_archive(self):
        with tempfile.TemporaryDirectory() as t:
            h = Path(t) / "home"
            for name in (".hermes", ".hermes-lead"):
                hh = h / name
                (hh / "memories").mkdir(parents=True)
                (hh / "memories" / "MEMORY.md").write_text("m")
                (hh / "SOUL.md").write_text("s")
                (hh / "AGENTS.md").write_text("a")
                (hh / "handoff.md").write_text("- open")
                (hh / "decisions.md").write_text("d")
                (hh / "skills" / "meta" / "onboarding").mkdir(parents=True)
                (hh / "skills" / "meta" / "onboarding" / "SKILL.md").write_text("o")
                (hh / ".env").write_text("TELEGRAM_BOT_TOKEN=x")
                (hh / "auth.json").write_text("{}")
                (hh / "state.db").write_text("db")
            (h / "business").mkdir()
            (h / "business" / "PROFILE.md").write_text("p")
            conf = Path(t) / "guard.conf"
            conf.write_text(f'AGENT_USER="x"\nAGENT_HOME="{h}"\nCHANNEL_AGENTS=""\n')
            env = {**os.environ, "NEUROOTDEL_GUARD_CONF": str(conf), "MEMBK_DEST": str(Path(t) / "bk")}
            r = subprocess.run(["bash", str(BACKUP)], env=env, capture_output=True, text=True, check=False)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            arc = next((Path(t) / "bk").glob("memory-*.tar.gz"))
            names = set(tarfile.open(arc).getnames())
            for name in (".hermes", ".hermes-lead"):
                for f in ("memories/MEMORY.md", "SOUL.md", "AGENTS.md", "handoff.md", "decisions.md",
                          "skills/meta/onboarding/SKILL.md"):
                    self.assertIn(f"{name}/{f}", names)
                for f in (".env", "auth.json", "state.db"):
                    self.assertNotIn(f"{name}/{f}", names)
            self.assertIn("business/PROFILE.md", names)


if __name__ == "__main__":
    unittest.main(verbosity=2)
