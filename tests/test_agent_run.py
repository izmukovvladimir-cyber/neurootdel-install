#!/usr/bin/env python3
"""Tests for lib/agent-run.py, lib/interrupted-work-notice.py and the agent-run part of the Hermes plugin continuity.

No systemd, no root: the job wrapper runs in-process, the state lives in a temp dir.
Run: python3 tests/test_agent_run.py
"""
from __future__ import annotations

import importlib.util
import io
import json
import os
import re
import sys
import tempfile
import time
import unittest
from collections import namedtuple
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
LIB = REPO / "lib"
_TMP = tempfile.mkdtemp()
_CONF = Path(_TMP) / "guard.conf"
_CONF.write_text('AGENT_USER="agentuser"\nOWNER_TIMEZONE="Asia/Makassar"\n', encoding="utf-8")
os.environ["NEUROOTDEL_GUARD_CONF"] = str(_CONF)
ID = "20261217-100000-abcd"


def load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ar = load("agent_run", LIB / "agent-run.py")
iwn = load("iwn", LIB / "interrupted-work-notice.py")
cont = load("plug_continuity_ar", REPO / "templates" / "hermes-plugins" / "continuity" / "__init__.py")


def seed_job(base: Path, agent: str = "jarvis", **kw: object) -> Path:
    adir = base / agent
    adir.mkdir(parents=True, exist_ok=True)
    data = {"id": ID, "agent": agent, "name": "render", "cmd_short": "ffmpeg -i", "started": "x",
            "started_ts": int(time.time()), "state": "running", "exit": None, "next": "склеить ролик",
            "log": str(adir / f"{ID}.log"), "pid": None}
    data.update(kw)
    ar.write_status(adir / f"{ID}.json", data)
    return adir


class AgentRun(unittest.TestCase):
    def setUp(self) -> None:
        self.d = tempfile.mkdtemp()
        ar.BASE = Path(self.d)

    def test_run_done_and_fail(self) -> None:
        a = seed_job(ar.BASE)
        self.assertEqual(ar.cmd_run(["jarvis", ID, "--", "bash", "-c", "echo hi; exit 0"]), 0)
        data = ar.read_status(a / f"{ID}.json") or {}
        self.assertEqual((data["state"], data["exit"]), ("done", 0))
        self.assertIsInstance(data["finished_ts"], int)
        self.assertTrue(data["finished"].endswith("WITA"), data["finished"])  # the owner's timezone of guard.conf
        self.assertEqual((a / f"{ID}.log").read_text().strip(), "hi")
        self.assertEqual(ar.cmd_run(["jarvis", ID, "--", "bash", "-c", "exit 7"]), 7)
        data = ar.read_status(a / f"{ID}.json") or {}
        self.assertEqual((data["state"], data["exit"]), ("fail", 7))

    def test_missing_binary_is_fail(self) -> None:
        a = seed_job(ar.BASE)
        self.assertEqual(ar.cmd_run(["jarvis", ID, "--", "/nonexistent/prog"]), 127)
        self.assertEqual((ar.read_status(a / f"{ID}.json") or {})["state"], "fail")
        self.assertIn("cannot start", (a / f"{ID}.log").read_text())

    def test_bad_run_args_refused(self) -> None:
        self.assertEqual(ar.cmd_run(["jarvis", "../x", "--", "true"]), 2)
        self.assertEqual(ar.cmd_run(["jarvis", "--", "true"]), 2)

    def test_dead_wrapper_reads_lost(self) -> None:
        self.assertEqual(ar.effective_state({"state": "running", "pid": 999999999}), "lost")
        self.assertEqual(ar.effective_state({"state": "running", "pid": None}), "lost")
        self.assertEqual(ar.effective_state({"state": "done"}), "done")
        self.assertFalse(ar.pid_alive(os.getpid(), ID))  # this process is not the wrapper of ID

    def test_note_retells_finished(self) -> None:
        a = seed_job(ar.BASE, state="done")
        (a / f"{ID}.told").write_text("done")
        self.assertEqual(ar.cmd_note(["jarvis", ID, "новый шаг"]), 0)
        self.assertEqual((ar.read_status(a / f"{ID}.json") or {})["next"], "новый шаг")
        self.assertFalse((a / f"{ID}.told").exists())

    def test_list_open_hides_told(self) -> None:
        a = seed_job(ar.BASE, state="done")
        (a / f"{ID}.told").write_text("done")
        buf = io.StringIO()
        with redirect_stdout(buf):
            ar.cmd_list(["jarvis", "--open"])
        self.assertEqual(buf.getvalue(), "")
        with redirect_stdout(buf):
            ar.cmd_list(["jarvis"])
        self.assertIn(ID, buf.getvalue())

    def test_start_refuses_low_disk_bad_agent_usage(self) -> None:
        usage = namedtuple("usage", "total used free")
        orig = ar.shutil.disk_usage
        ar.shutil.disk_usage = lambda _p: usage(10, 10, 1)
        try:
            with redirect_stderr(io.StringIO()):
                self.assertEqual(ar.cmd_start(["jarvis", "n", "--", "true"]), 3)
        finally:
            ar.shutil.disk_usage = orig
        self.assertEqual(list(Path(self.d).iterdir()), [])
        with self.assertRaises(SystemExit):
            ar.agent_dir("../x")
        with redirect_stderr(io.StringIO()):
            self.assertEqual(ar.cmd_start(["jarvis", "n"]), 2)
            self.assertEqual(ar.cmd_start(["jarvis", "--", "true"]), 2)

    def test_start_failure_marks_fail_and_hints_linger(self) -> None:
        class Res:
            returncode, stderr = 1, "Failed to connect to bus"
        orig = ar.subprocess.run
        ar.subprocess.run = lambda *a, **k: Res()
        err = io.StringIO()
        try:
            with redirect_stderr(err), redirect_stdout(io.StringIO()):
                self.assertEqual(ar.cmd_start(["jarvis", "n", "--next", "дальше", "--", "true"]), 1)
        finally:
            ar.subprocess.run = orig
        self.assertIn("enable-linger", err.getvalue())
        files = list((ar.BASE / "jarvis").glob("*.json"))
        self.assertEqual(len(files), 1)
        data = ar.read_status(files[0]) or {}
        self.assertEqual((data["state"], data["next"]), ("fail", "дальше"))

    def test_start_passes_env_names_only(self) -> None:
        seen: list[list[str]] = []

        class Res:
            returncode, stderr = 0, ""

        def fake(cmd: list[str], **_k: object) -> Res:
            seen.append(cmd)
            return Res()
        os.environ["AGENT_RUN_TEST_SECRET"] = "s3cr3t-value"
        orig = ar.subprocess.run
        ar.subprocess.run = fake
        try:
            with redirect_stdout(io.StringIO()):
                self.assertEqual(ar.cmd_start(["jarvis", "n", "--", "true"]), 0)
        finally:
            ar.subprocess.run = orig
            del os.environ["AGENT_RUN_TEST_SECRET"]
        cmd = seen[0]
        self.assertEqual(cmd[:2], ["systemd-run", "--user"])
        self.assertIn("--setenv=AGENT_RUN_TEST_SECRET", cmd)
        self.assertNotIn("s3cr3t-value", " ".join(cmd))
        self.assertNotIn("--setenv=XDG_RUNTIME_DIR", cmd)
        self.assertIn("_run", cmd)

    def test_split_and_short(self) -> None:
        self.assertEqual(ar.split_dashdash(["a", "--", "b", "--", "c"]), (["a"], ["b", "--", "c"]))
        self.assertEqual(ar.short_cmd(["/usr/bin/ffmpeg", "-i", "a"]), "ffmpeg -i")


class Notice(unittest.TestCase):
    def setUp(self) -> None:
        d = Path(tempfile.mkdtemp())
        iwn.STATE_DIR = d / "interrupted"
        iwn.RUN_DIR = d / "agent-run"

    def hook(self, agent: str | None, payload: dict | None = None) -> str:
        for k in ("AGENT_ID", "TELEGRAM_WORKSPACE_ROOT"):
            os.environ.pop(k, None)
        if agent:
            os.environ["AGENT_ID"] = agent
        old = sys.stdin
        sys.stdin = io.StringIO(json.dumps(payload or {}))
        buf = io.StringIO()
        try:
            with redirect_stdout(buf):
                self.assertEqual(iwn.main([]), 0)
        finally:
            sys.stdin = old
            os.environ.pop("AGENT_ID", None)
        return buf.getvalue()

    def ctx(self, out: str) -> str:
        return json.loads(out)["hookSpecificOutput"]["additionalContext"]

    def test_record_then_told_once(self) -> None:
        self.assertEqual(iwn.main(["--record", "jarvis", "daily-reset", "--job", "STALE 4242 11000 ffmpeg"]), 0)
        rec = json.loads((iwn.STATE_DIR / "jarvis.json").read_text())
        self.assertEqual(rec["procs"][0]["cmd"], "ffmpeg")
        ctx = self.ctx(self.hook("jarvis"))
        self.assertRegex(ctx, r"^Рестарт \d\d:\d\d WITA прервал: ffmpeg\. ")
        self.assertTrue((iwn.STATE_DIR / "jarvis.json.shown").exists())
        self.assertEqual(self.hook("jarvis"), "")

    def test_record_nothing_to_cut_writes_nothing(self) -> None:
        iwn.main(["--record", "jarvis", "daily-reset", "--job", "NONE"])
        iwn.main(["--record", "jarvis", "guard", "--job", "ERR systemctl: OSError"])
        self.assertFalse((iwn.STATE_DIR / "jarvis.json").exists())
        iwn.main(["--record", "jarvis", "guard", "--turn", "--job", "NONE"])
        self.assertIn("идущий ход", self.ctx(self.hook("jarvis")))

    def test_record_bad_args_never_fail(self) -> None:
        with redirect_stderr(io.StringIO()):
            self.assertEqual(iwn.main(["--record", "jarvis"]), 0)
        self.assertEqual(iwn.main(["--record", "../x", "r", "--job", "JOB 1 70 sh"]), 0)
        self.assertFalse(iwn.STATE_DIR.exists())

    def test_old_record_not_news(self) -> None:
        iwn.STATE_DIR.mkdir(parents=True)
        (iwn.STATE_DIR / "coder.json").write_text(json.dumps(
            {"ts": int(time.time()) - 7 * 3600, "procs": [{"cmd": "ffmpeg"}]}))
        self.assertEqual(self.hook("coder"), "")
        self.assertFalse((iwn.STATE_DIR / "coder.json").exists())

    def test_agent_from_cwd_and_unknown_silent(self) -> None:
        iwn.main(["--record", "lead", "guard", "--job", "JOB 1 70 python3 build.py"])
        self.assertIn("python3 build.py", self.ctx(self.hook(None, {"cwd": iwn.LAB + "lead/.claude/x"})))
        self.assertEqual(self.hook(None, {"cwd": "/srv"}), "")

    def test_agent_run_jobs_told_per_state(self) -> None:
        a = seed_job(iwn.RUN_DIR, "coder", state="done", exit=0, finished_ts=int(time.time()))
        ctx = self.ctx(self.hook("coder"))
        self.assertIn(f"agent-run {ID} render: done exit=0, дальше: склеить ролик", ctx)
        self.assertIn("Продолжи с указанного шага", ctx)
        self.assertEqual((a / f"{ID}.told").read_text(), "done")
        self.assertEqual(self.hook("coder"), "")
        ar.BASE = iwn.RUN_DIR
        ar.cmd_note(["coder", ID, "выложить"])  # a new next step of a finished job is told again
        self.assertIn("дальше: выложить", self.ctx(self.hook("coder")))

    def test_running_with_dead_wrapper_is_lost_and_week_old_skipped(self) -> None:
        seed_job(iwn.RUN_DIR, "jarvis", pid=999999999)
        self.assertIn(": lost", self.ctx(self.hook("jarvis")))
        seed_job(iwn.RUN_DIR, "gpt", state="done", finished_ts=int(time.time()) - 8 * 86400)
        self.assertEqual(self.hook("gpt"), "")


class HermesContinuity(unittest.TestCase):
    def setUp(self) -> None:
        d = Path(tempfile.mkdtemp())
        self.home = d / "hh"
        self.home.mkdir()
        (self.home / ".neurootdel-role").write_text("lead\n")
        self.run_base = d / "agent-run"
        os.environ["HERMES_HOME"] = str(self.home)
        os.environ["AGENT_RUN_BASE"] = str(self.run_base)
        cont._turns.clear()

    def tearDown(self) -> None:
        os.environ.pop("HERMES_HOME", None)
        os.environ.pop("AGENT_RUN_BASE", None)

    def test_job_told_on_any_turn_once(self) -> None:
        cont.build_context("s1")  # turn 1: handoff only
        a = seed_job(self.run_base, "lead", state="fail", exit=3, finished_ts=int(time.time()))
        ctx = cont.build_context("s1") or ""
        self.assertIn(f"agent-run {ID} render: fail exit=3, дальше: склеить ролик", ctx)
        self.assertEqual((a / f"{ID}.told").read_text(), "fail")
        self.assertIsNone(cont.build_context("s1"))

    def test_other_role_and_bad_role_silent(self) -> None:
        seed_job(self.run_base, "jarvis", state="done")
        cont.build_context("s2")
        self.assertIsNone(cont.build_context("s2"))
        (self.home / ".neurootdel-role").write_text("../jarvis\n")
        self.assertEqual(cont.agent_run_lines(), [])


class Wiring(unittest.TestCase):
    def test_reset_records_before_restart(self) -> None:
        sh = (LIB / "agents-reset.sh").read_text()
        rec, restart = sh.index("interrupted-work-notice.py\" --record"), sh.index('if send_reset "$agent"; then')
        self.assertLess(rec, restart)

    def test_guard_records_as_agent_with_home(self) -> None:
        src = (LIB / "agents-guard.py").read_text()
        self.assertRegex(src, r'"runuser", "-u", USER, "--", "env", f"HOME=\{HOME\}"')
        self.assertIn('turn=True)', src)

    def test_rules_name_the_tool_without_our_names(self) -> None:
        for rel in ("templates/shared/team-rules.md", "templates/hermes-soul-rules.md"):
            text = (REPO / rel).read_text()
            self.assertIn("{{LIB}}/agent-run.py start", text, rel)
        for rel in ("lib/agent-run.py", "lib/interrupted-work-notice.py",
                    "templates/hermes-plugins/continuity/__init__.py"):
            text = (REPO / rel).read_text()
            self.assertIsNone(re.search(r"edgelab|koder|/home/[a-z]|1815303740", text), rel)


if __name__ == "__main__":
    unittest.main()
