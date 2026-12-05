#!/usr/bin/env python3
"""Tests for day_review.py and day-review-hook.py. Run: python3 tests/test_day_review.py"""
from __future__ import annotations

import importlib.util
import io
import dataclasses
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parent.parent / "lib"
BIN = LIB  # day_review.py sits in lib/, its hook in lib/hooks/
_CONF_DIR = Path(tempfile.mkdtemp())
_CONF = _CONF_DIR / "guard.conf"
_CONF.write_text('AGENT_USER="tester"\nAGENT_HOME="%s"\nOWNER_NAME="Owner"\nOWNER_TG_ID="100000001"\n'
                 'CHANNEL_AGENTS="jarvis coder"\nOWNER_TIMEZONE="Europe/Moscow"\n' % _CONF_DIR, encoding="utf-8")
os.environ["NEUROOTDEL_GUARD_CONF"] = str(_CONF)
os.environ["DAY_REVIEW_STATE"] = str(_CONF_DIR / "state")


def load(name: str, path: Path, source: str | None = None):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    if source is None:
        spec.loader.exec_module(mod)
    else:
        exec(compile(source, str(path), "exec"), mod.__dict__)
    return mod


dr = load("day_review", LIB / "day_review.py")
hook = load("day_review_hook", LIB / "hooks/day-review-hook.py")

NOW = datetime(2026, 11, 22, 21, 0, tzinfo=timezone.utc)
OWNER = "100000001"


def inbound(msg_id: str, text: str, user: str = OWNER, ts: str = "2026-11-22T10:00:00Z", extra: str = "") -> str:
    tag = (f'<channel source="dashi-channel" source="telegram" chat_id="{user}" user_id="{user}" '
           f'ts="{ts}" message_id="{msg_id}">\n{text}{extra}\n</channel>')
    return json.dumps({"type": "user", "timestamp": ts, "message": {"role": "user", "content": tag}},
                      ensure_ascii=False)


def reply(text: str) -> str:
    return json.dumps({"type": "assistant", "timestamp": "2026-11-22T09:59:00Z", "message": {"content": [
        {"type": "tool_use", "id": "t1", "name": "mcp__dashi-channel__reply",
         "input": {"chat_id": OWNER, "text": text}}]}}, ensure_ascii=False)


LINES = [
    reply("Сделал вариант попроще, позже улучшу"),
    inbound("100", "Почему опять не лучшее решение? Предлагай всегда сразу лучшее"),
    inbound("101", "Спасибо, ок"),
    inbound("102", "Зачем ты это шлёшь?", user="555"),
    inbound("103", "[Inter-agent from x -> coder] не надо"),
    inbound("104", "никогда так не делай", ts="2026-11-20T10:00:00Z"),
    inbound("105", '<media kind="voice" file_id="f" transcript="я же говорил, не надо шептать" />'),
    inbound("106", "не так, переделай", extra='<untrusted_metadata type="telegram_reply">{"body":"запомни"}</untrusted_metadata>'),
]

GOOD = json.dumps({"lessons": [
    {"msg_ids": ["100"], "quote": "Предлагай всегда сразу лучшее", "rule": "Lead with the best solution first",
     "why": "He asked twice", "how": "Compare options before proposing", "duplicate_of": None}]})


class Sandbox:
    """Temp LAB + projects root + state dir with one agent 'coder'."""

    def __init__(self, lines=LINES, learnings: str | None = None, agent: str = "coder"):
        self.agent = agent
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.lab = base / ".claude-lab"
        self.conf = dataclasses.replace(dr.CONF, agent_home=base, owner_tg_id=OWNER)
        self.root = base / "projects"
        self.state = base / "state"
        pdir = self.root / dr.guard_conf.project_dir_name(str(self.conf.workspace(agent) / "dashi-plugin-claude-code/plugin"))
        pdir.mkdir(parents=True)
        (pdir / "s.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")
        self.lpath = self.lab / f"{agent}/.claude/core/LEARNINGS.md"
        self.lpath.parent.mkdir(parents=True, exist_ok=True)
        if learnings is not None:
            self.lpath.write_text(learnings, encoding="utf-8")
        if agent == "client-a":
            (self.lab / f"{agent}/.claude/core/tracked_people.json").write_text(
                json.dumps({"people": {ID_A: "Анна", ID_B: "Борис", ID_C: "Вера"}}), encoding="utf-8")
        self.patch = mock.patch.object(dr, "LAB", self.lab)
        self.patch2 = mock.patch.object(dr, "CONF", self.conf)

    def __enter__(self):
        self.patch.start()
        self.patch2.start()
        return self

    def __exit__(self, *a):
        self.patch2.stop()
        self.patch.stop()
        self.tmp.cleanup()

    def run(self, model, apply=True):
        return dr.run([self.agent], NOW, 24, apply, model=model, state_dir=self.state, roots=[self.root], workers=1)


class FilterTests(unittest.TestCase):
    def test_picks_owner_corrections_only(self):
        cands = dr.parse_owner_messages(LINES, NOW - timedelta(hours=24), NOW)
        ids = [c.msg_id for c in cands]
        self.assertNotIn("102", ids)  # other user
        self.assertNotIn("104", ids)  # outside the window
        sel = [c.msg_id for c in dr.select(cands, set())]
        self.assertEqual(sel, ["100", "105", "106"])  # 101 thanks, 103 inter-agent dropped

    def test_prev_reply_voice_and_metadata(self):
        cands = {c.msg_id: c for c in dr.parse_owner_messages(LINES, NOW - timedelta(hours=24), NOW)}
        self.assertIn("попроще", cands["100"].prev_reply)
        self.assertEqual(cands["105"].text, "я же говорил, не надо шептать")
        self.assertNotIn("запомни", cands["106"].text)  # quoted metadata is not his words

    def test_done_ids_skipped(self):
        cands = dr.parse_owner_messages(LINES, NOW - timedelta(hours=24), NOW)
        self.assertEqual([c.msg_id for c in dr.select(cands, {"100", "105"})], ["106"])

    def test_redact(self):
        s = dr.redact("token: abc123 и 1234567890:AAAbbbCCCdddEEEfffGGGhhhIIIjjjKKKl")
        self.assertNotIn("abc123", s)
        self.assertNotIn("AAAbbb", s)


class DedupeTests(unittest.TestCase):
    def existing(self):
        les = {"msg_ids": ["50"], "rule": "Lead with the best solution first", "quote": "q", "why": "w", "how": "h"}
        text, added, _ = dr.apply_deltas("# L\n", [("add", les, None)], "2026-11-21")
        return text

    def test_similar_rule_merges_in_place(self):
        text = self.existing()
        items = dr.parse_items(text)
        self.assertEqual(items[0].id, "DR-20261121-01")
        deltas = dr.plan([{"msg_ids": ["100"], "rule": "Lead with the best solution first!"}], items, set())
        self.assertEqual(deltas[0][0], "merge")
        new, added, merged = dr.apply_deltas(text, deltas, "2026-11-22")
        self.assertEqual(added, [])
        self.assertIn("repeats=1", new)
        self.assertIn("msgs=50,100", new)
        self.assertIn("protected=1", new)
        self.assertEqual(new.count("### "), 1)  # merged, not appended

    def test_known_msg_and_existing_rule_skip(self):
        items = dr.parse_items(self.existing())
        d1 = dr.plan([{"msg_ids": ["50"], "rule": "anything else"}], items, set())
        d2 = dr.plan([{"msg_ids": ["7"], "rule": "Totally different", "duplicate_of": "existing"}], items, set())
        self.assertEqual((d1[0][0], d2[0][0]), ("skip", "skip"))

    def test_new_rule_adds_with_fresh_id(self):
        text = self.existing()
        deltas = dr.plan([{"msg_ids": ["8"], "rule": "Never whisper in voiceovers"}], dr.parse_items(text), set())
        new, added, _ = dr.apply_deltas(text, deltas, "2026-11-21")
        self.assertEqual(added[0]["id"], "DR-20261121-02")
        self.assertTrue(new.startswith(text.rstrip("\n")))  # existing text untouched

    def test_same_night_duplicates_collapse(self):
        deltas = dr.plan([{"msg_ids": ["1"], "rule": "Never whisper in voiceovers"},
                          {"msg_ids": ["2"], "rule": "Never whisper in voiceovers."}], [], set())
        self.assertEqual([d[0] for d in deltas], ["add", "skip"])
        self.assertEqual(deltas[0][1]["msg_ids"], ["1", "2"])


class RunTests(unittest.TestCase):
    def test_apply_writes_learnings_state_and_hook(self):
        with Sandbox(learnings="# LEARNINGS\nold entry\n") as sb:
            results, _ = sb.run(lambda p: GOOD)
            self.assertEqual(len(results[0].added), 1)
            text = sb.lpath.read_text(encoding="utf-8")
            self.assertIn("old entry", text)
            self.assertIn("Lead with the best solution first", text)
            state = json.loads((sb.state / "state.json").read_text())
            self.assertIn("100", state["done"]["coder"])
            data = json.loads((sb.state / "latest/coder.json").read_text())
            out = hook.render("coder", data, NOW + timedelta(hours=1))
            self.assertIn("DR-20261122-01", out)
            self.assertEqual(hook.render("coder", data, NOW + timedelta(days=3)), "")
            # second night over the same messages: nothing new, no model call
            calls = []
            results, _ = sb.run(lambda p: calls.append(p) or GOOD)
            self.assertEqual((calls, results[0].added), ([], []))

    def test_dry_run_writes_nothing(self):
        with Sandbox(learnings="x\n") as sb:
            results, _ = sb.run(lambda p: GOOD, apply=False)
            self.assertEqual(len(results[0].added), 1)
            self.assertEqual(sb.lpath.read_text(), "x\n")
            self.assertFalse(sb.state.exists())

    def test_fail_open_on_model_error(self):
        def boom(_p):
            raise RuntimeError("model exit 1")
        for bad in (boom, lambda p: "sorry, no json"):
            with Sandbox(learnings="keep\n") as sb:
                results, text = sb.run(bad)
                self.assertTrue(results[0].error)
                self.assertEqual(sb.lpath.read_text(), "keep\n")
                state = json.loads((sb.state / "state.json").read_text())
                self.assertEqual(state["done"]["coder"], [])  # retried next night
                self.assertIn("FAIL", text)

    def test_stop_file(self):
        with tempfile.TemporaryDirectory() as d:
            stop = Path(d) / "STOP"
            stop.touch()
            with mock.patch.object(dr, "STOP_FILE", stop), mock.patch.object(dr, "run") as run:
                buf = io.StringIO()
                with redirect_stdout(buf):
                    rc = dr.main(["--apply", "coder"])
            self.assertEqual(rc, 0)
            run.assert_not_called()
            self.assertIn("STOP", buf.getvalue())

    def test_hook_cwd_and_garbage(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(hook, "LATEST", Path(d)):
            (Path(d) / "coder.json").write_text(json.dumps({"date": "x", "written": NOW.isoformat(),
                                                            "lessons": [{"id": "DR-1", "rule": "r", "how": "h"}]}))
            for stdin, expect in ((json.dumps({"cwd": "/home/tester/.claude-lab/coder/.claude/x"}), "DR-1"),
                                  ("not json", ""), (json.dumps({"cwd": "/tmp"}), "")):
                buf = io.StringIO()
                with mock.patch.object(sys, "stdin", io.StringIO(stdin)), redirect_stdout(buf), \
                        mock.patch.object(hook, "datetime", wraps=datetime) as dt:
                    dt.now.return_value = NOW
                    hook.main()
                self.assertEqual(expect in buf.getvalue() if expect else buf.getvalue(), True if expect else "")


MUTANTS = {
    "tracked people ignored": ("people.update(people_core.load_people(CONF.workspace(agent)))", "pass"),
    "author label dropped": ('f"{c.who.upper()}: {_one_line(c.text, TEXT_CAP)}"', 'f"OWNER: {_one_line(c.text, TEXT_CAP)}"'),
    "owner check removed": ('attrs.get("user_id") not in people', 'False'),
    "regex prefilter bypassed": ("return bool(CORRECTION_RE.search(text))", "return True"),
    "known msg dedupe removed": ("if ids and all(i in known_msgs for i in ids):", "if False:"),
    "teaching routed as correction": ('les.get("kind") == "teaching" and', 'False and'),
    "missing KNOWLEDGE.md still marks done": ("if c.msg_id not in retry)", "if True)"),
    "teaching candidates not selected": ("or is_teaching_candidate(c))]", ")]"),
    "fail-open broken (write on error)": ("res.error = f\"{type(exc).__name__}: {exc}\"\n", "lessons = []\n"),
}


ID_A, ID_B, ID_C = "100000002", "100000003", "100000004"
PEOPLE_LINES = [
    reply("Сделала пост списком"),
    inbound("200", "Пиши связным текстом, не обрывками. Переделай", user=ID_A),
    inbound("201", "не меняй шрифты, я же просила", user=ID_B),
    inbound("202", "Спасибо, отлично", user=ID_C),
    inbound("203", "Зачем ты так сделала? Никогда не шли файлом", user="777"),
]
PEOPLE_GOOD = json.dumps({"lessons": [
    {"msg_ids": ["200"], "quote": "Пиши связным текстом", "rule": "Anna: write connected prose, not fragments",
     "why": "asked", "how": "no bullet fragments", "duplicate_of": None},
    {"msg_ids": ["201"], "quote": "не меняй шрифты", "rule": "Boris: never change the fonts",
     "why": "asked", "how": "keep fonts", "duplicate_of": None}]})


class PeopleTests(unittest.TestCase):
    """corrections of the people tracked for a client agent are reviewed like the owner's."""

    def test_tracked_people_per_agent(self):
        with Sandbox(agent="client-a"):
            people = dr.tracked_people("client-a")
            self.assertEqual({OWNER, ID_A, ID_B, ID_C}, set(people))
            self.assertEqual(people[ID_B], "Борис")
            self.assertEqual(set(dr.tracked_people("coder")), {OWNER})

    def test_people_messages_become_candidates_only_for_their_agent(self):
        win = (NOW - timedelta(hours=24), NOW)
        with Sandbox(agent="client-a"):
            people = dr.parse_owner_messages(PEOPLE_LINES, *win, dr.tracked_people("client-a"))
            self.assertEqual([c.msg_id for c in dr.select(people, set())], ["200", "201"])
            self.assertEqual([c.who for c in dr.select(people, set())], ["Анна", "Борис"])
            other = dr.parse_owner_messages(PEOPLE_LINES, *win)  # default = the owner alone
            self.assertEqual(other, [])

    def test_prompt_labels_author_and_lesson_keeps_name(self):
        with Sandbox(lines=PEOPLE_LINES, agent="client-a") as sb:
            seen = []
            results, _ = sb.run(lambda p: seen.append(p) or PEOPLE_GOOD)
            self.assertIn("АННА: Пиши связным", seen[0])
            self.assertIn("БОРИС: не меняй", seen[0])
            self.assertNotIn("ID_C", seen[0])
            self.assertEqual(len(results[0].added), 2)
            text = sb.lpath.read_text(encoding="utf-8")
            self.assertIn("Анна (msg 200)", text)
            self.assertIn("Борис (msg 201)", text)
            self.assertNotIn("the owner (msg 200)", text)
            self.assertIn("201", json.loads((sb.state / "state.json").read_text())["done"]["client-a"])


TEACH_TEXT = "Смотри, Маша, я тебе объясню нашу концепцию. У нас в школе три ступени, первая это знакомство с цифрами."
TEACH_LINES = [
    reply("Сделала пост"),
    inbound("300", TEACH_TEXT, user=ID_A),
    inbound("301", "не меняй шрифты, я же просила", user=ID_B),
    inbound("302", "Пришли ролики на завтра, пожалуйста", user=ID_C),
    inbound("303", TEACH_TEXT, user=OWNER),
]
TEACH_MODEL = json.dumps({"lessons": [
    {"msg_ids": ["300"], "kind": "teaching", "quote": "у нас в школе три ступени",
     "rule": "В школе три ступени, первая знакомство с цифрами", "why": "-", "how": "-", "duplicate_of": None},
    {"msg_ids": ["301"], "kind": "correction", "quote": "не меняй шрифты", "rule": "Boris: never change the fonts",
     "why": "asked", "how": "keep fonts", "duplicate_of": None}]})


class TeachingTests(unittest.TestCase):
    """a person's explanation is a second type; it goes to core/KNOWLEDGE.md, not to LEARNINGS.md."""

    def kpath(self, sb):
        return sb.lab / "client-a/.claude/core/KNOWLEDGE.md"

    def test_teaching_is_a_candidate_for_a_tracked_person_only(self):
        win = (NOW - timedelta(hours=24), NOW)
        with Sandbox(agent="client-a"):
            cands = dr.parse_owner_messages(TEACH_LINES, *win, dr.tracked_people("client-a"))
        self.assertEqual([c.msg_id for c in dr.select(cands, set())], ["300", "301"])  # not the task 302, not the owner 303

    def test_split_correction_to_learnings_teaching_to_knowledge(self):
        with Sandbox(lines=TEACH_LINES, agent="client-a") as sb:
            self.kpath(sb).parent.mkdir(parents=True, exist_ok=True)
            self.kpath(sb).write_text("# KNOWLEDGE\n\n## Школа\n- факт\n", encoding="utf-8")
            results, text = sb.run(lambda p: TEACH_MODEL)
            r = results[0]
            self.assertEqual((len(r.added), len(r.teaching)), (1, 1))
            k = self.kpath(sb).read_text(encoding="utf-8")
            self.assertIn("## Из обучения (day-review)", k)
            self.assertIn("Анна (msg 300): В школе три ступени", k)
            self.assertIn("## Школа\n- факт", k)
            lr = sb.lpath.read_text(encoding="utf-8")
            self.assertIn("Борис (msg 301)", lr)
            self.assertNotIn("три ступени", lr)
            self.assertIn("TEACH -> KNOWLEDGE.md (msg 300, Анна)", text)
            done = json.loads((sb.state / "state.json").read_text())["done"]["client-a"]
            self.assertIn("300", done)

    def test_second_run_does_not_duplicate_and_section_is_reused(self):
        with Sandbox(lines=TEACH_LINES, agent="client-a") as sb:
            self.kpath(sb).parent.mkdir(parents=True, exist_ok=True)
            self.kpath(sb).write_text("# K\n\n## Из обучения (day-review)\n- 01.12 Борис (msg 111): раньше\n\n## Другое\n- x\n",
                                      encoding="utf-8")
            sb.run(lambda p: TEACH_MODEL)
            k = self.kpath(sb).read_text(encoding="utf-8")
            self.assertLess(k.index("msg 111"), k.index("msg 300"))
            self.assertLess(k.index("msg 300"), k.index("## Другое"))
            before = k
            sb.state.joinpath("state.json").unlink()  # forget done ids: the file itself must dedupe
            sb.run(lambda p: TEACH_MODEL)
            self.assertEqual(self.kpath(sb).read_text(encoding="utf-8"), before)

    def test_missing_knowledge_file_is_not_created_and_message_is_retried(self):
        with Sandbox(lines=TEACH_LINES, agent="client-a") as sb:
            results, text = sb.run(lambda p: TEACH_MODEL)
            self.assertTrue(results[0].knowledge_missing)
            self.assertFalse(self.kpath(sb).exists())
            self.assertIn("does not exist", text)
            done = json.loads((sb.state / "state.json").read_text())["done"]["client-a"]
            self.assertNotIn("300", done)
            self.assertIn("301", done)

    def test_dry_run_writes_nothing_and_owner_teaching_stays_a_correction(self):
        with Sandbox(lines=TEACH_LINES, agent="client-a") as sb:
            self.kpath(sb).parent.mkdir(parents=True, exist_ok=True)
            self.kpath(sb).write_text("# K\n", encoding="utf-8")
            results, text = sb.run(lambda p: TEACH_MODEL, apply=False)
            self.assertEqual(self.kpath(sb).read_text(encoding="utf-8"), "# K\n")
            self.assertEqual(len(results[0].teaching), 1)
            owner = json.dumps({"lessons": [{"msg_ids": ["303"], "kind": "teaching", "quote": "q", "rule": "r",
                                             "why": "w", "how": "h", "duplicate_of": None}]})
            results, _ = sb.run(lambda p: owner, apply=False)
            self.assertEqual(len(results[0].teaching), 0)

    def test_prompt_asks_for_kind(self):
        self.assertIn('"kind":"teaching"', dr.SYSTEM_PROMPT.replace('\\"', '"'))


class MutantTests(unittest.TestCase):
    """Each mutant of day_review.py must make at least one test above fail."""

    def test_mutants_are_killed(self):
        src = (BIN / "day_review.py").read_text(encoding="utf-8")
        global dr
        orig = dr
        try:
            for name, (old, new) in MUTANTS.items():
                self.assertIn(old, src, name)
                dr = load(f"day_review_mut", BIN / "day_review.py", src.replace(old, new, 1))
                suite = unittest.TestSuite()
                for case in (FilterTests, DedupeTests, RunTests, PeopleTests, TeachingTests):
                    suite.addTests(unittest.defaultTestLoader.loadTestsFromTestCase(case))
                res = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(suite)
                self.assertFalse(res.wasSuccessful(), f"mutant survived: {name}")
        finally:
            dr = orig


if __name__ == "__main__":
    unittest.main(verbosity=1)
