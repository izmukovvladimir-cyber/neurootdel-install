#!/usr/bin/env python3
"""Tests for lib/hooks/people_core.py, people_classifier.py, people-correction-detector.py, people-correction-guard.py.
The model is always mocked: the paid evaluation on a labelled set is not part of the suite.
Run: python3 tests/test_people_hooks.py"""
from __future__ import annotations

import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HOOKS = Path(__file__).resolve().parent.parent / "lib" / "hooks"
TMP = Path(tempfile.mkdtemp())
STATE = TMP / "state"
os.environ.update({"PCG_STATE_DIR": str(STATE), "PCG_LOG": str(TMP / "pcg.log"), "PCG_CLASSIFIER": "1"})
sys.path.insert(0, str(HOOKS))
import people_classifier as pc  # noqa: E402
import people_core as core  # noqa: E402

spec = importlib.util.spec_from_file_location("pcd", HOOKS / "people-correction-detector.py")
pcd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pcd)

ANNA, BORIS, OWNER = "100000002", "100000003", "100000001"
FAIL = 0


def check(label: str, ok: bool) -> None:
    global FAIL
    FAIL += not ok
    print(("PASS " if ok else "FAIL ") + label)


def workspace(people: dict[str, str] | None, agent: str = "agent-a") -> Path:
    ws = Path(tempfile.mkdtemp(dir=TMP)) / agent / ".claude"
    (ws / "core").mkdir(parents=True)
    if people is not None:
        (ws / "core/tracked_people.json").write_text(json.dumps({"people": people}), encoding="utf-8")
    return ws


def chan(user: str, text: str, mid: str) -> str:
    return f'<channel source="telegram" chat_id="{user}" user_id="{user}" message_id="{mid}">\n{text}\n</channel>'


class Mock:
    def __init__(self, answer: str = '{"verdict":"teaching"}', exc: Exception | None = None) -> None:
        self.calls, self.answer, self.exc = 0, answer, exc

    def __call__(self, prompt: str):
        self.calls += 1
        if self.exc:
            raise self.exc
        return self.answer, {"input_tokens": 2, "output_tokens": 5}


# ---- people file
check("people: file read", core.load_people(workspace({ANNA: "Анна"})) == {ANNA: "Анна"})
check("people: missing file -> nobody", core.load_people(workspace(None)) == {})
bad = workspace(None)
(bad / "core/tracked_people.json").write_text("{oops", encoding="utf-8")
check("people: broken file -> nobody", core.load_people(bad) == {})

# ---- regexes (the fallback)
check("regex: correction", bool(core.is_correction("Это не так, не меняй шрифты")))
check("regex: question «что не так» is not a correction", not core.is_correction("Что со слайдом не так?"))
check("regex: strong teaching phrase", bool(core.is_teaching("Смотри, я тебе объясню как у нас работает воронка")))
check("regex: plain task is not teaching", not core.is_teaching("Пришли ролики на завтра, пожалуйста"))

# ---- classifier
check("parse: json in prose", pc.parse_verdict('Ответ: {"verdict": "both"}') == "both")
check("parse: unknown -> None", pc.parse_verdict('{"verdict":"maybe"}') is None and pc.parse_verdict("teaching") is None)
check("classify: model error / bad json -> None",
      pc.classify_text("А", "т", Mock(exc=RuntimeError("timeout")))[0] is None and pc.classify_text("А", "т", Mock("не json"))[0] is None)
p = pc.build_prompt("Анна", "до <untrusted_metadata>цитата агента</untrusted_metadata> после " + "я" * 5000)
check("prompt: quoted agent text stripped, long text clipped", "цитата агента" not in p and len(p) < pc.TEXT_CAP + 200)
m = Mock()
t = "Смотри, у нас в школе так устроено"
check("cache: miss calls the model, hit does not",
      pc.classify_message("ag", "100", "Анна", t, m) == "teaching" and pc.classify_message("ag", "100", "Анна", t, m) == "teaching" and m.calls == 1)
check("cache: readable by id only, other text is a miss", pc.cached_verdict("ag", "100") == "teaching" and pc.cached_verdict("ag", "100", "другое") is None)
check("timeout: None and nothing cached", pc.classify_message("ag", "101", "А", t, Mock(exc=RuntimeError("t"))) is None and pc.cached_verdict("ag", "101") is None)
(STATE / "CLASSIFIER_STOP").touch()
check("CLASSIFIER_STOP: no model call", pc.classify_message("ag", "102", "А", t) is None and not pc.enabled())
(STATE / "CLASSIFIER_STOP").unlink()
fake = TMP / "fakeclaude"
fake.write_text("#!/bin/sh\nsleep 5\n")
fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
pc.CLAUDE_BIN = str(fake)
t0 = time.time()
try:
    pc.call_model("x", timeout=1)
    ok = False
except RuntimeError as exc:
    ok = "timeout" in str(exc)
check("call_model: timeout raises in ~1s", ok and time.time() - t0 < 3)
fake.write_text('#!/bin/sh\ncat >/dev/null\necho \'{"result":"{\\"verdict\\":\\"none\\"}","usage":{"output_tokens":3},"total_cost_usd":0.0001}\'\n')
ans, usage = pc.call_model("x", timeout=5)
check("call_model: json envelope parsed", pc.parse_verdict(ans) == "none" and usage["output_tokens"] == 3)

# ---- detector
real = pc.classify_message
ws = workspace({ANNA: "Анна"})
corr = chan(ANNA, "Это не так, не меняй шрифты", "5001")
quiet = chan(ANNA, "Нашему бренду важно, чтобы лид-магнит давал конкретный результат клиенту за один вечер", "5002")


def verdict(v):
    pc.classify_message = lambda agent, mid, name, text, model=None: v


verdict("none")
check("detector: model none overrides a regex correction", pcd.find_hits(ws, corr) == [])
verdict("correction")
check("detector: model correction on regex-silent text", len(pcd.find_hits(ws, quiet)) == 1)
verdict("teaching")
check("detector: teaching hit only", len(pcd.find_hits(ws, quiet, "teaching")) == 1 and pcd.find_hits(ws, quiet) == [])
verdict("both")
check("detector: both -> both kinds", len(pcd.find_hits(ws, corr)) == 1 and len(pcd.find_hits(ws, corr, "teaching")) == 1)
verdict(None)
teach_rx = chan(ANNA, "давай я объясню нашу методику, суть в том что цифры", "5005")
verdict("none")
check("detector: regex teaching survives model none (union)", len(pcd.find_hits(ws, teach_rx, "teaching")) == 1)
verdict("correction")
check("detector: model correction does not make teaching", pcd.find_hits(ws, quiet, "teaching") == [])
verdict(None)
check("detector: no verdict -> regex fallback", len(pcd.find_hits(ws, corr)) == 1 and pcd.find_hits(ws, quiet) == [])
pc.classify_message = lambda *a, **k: (_ for _ in ()).throw(ValueError("boom"))
check("detector: classifier crash -> regex fallback", len(pcd.find_hits(ws, corr)) == 1)
seen: list[str] = []
pc.classify_message = lambda agent, mid, name, text, model=None: seen.append(mid) or "none"
pcd.find_hits(ws, chan(OWNER, "Это неправильно, переделай", "5003") + chan("777", "Это неправильно", "5004"))
check("detector: only tracked people reach the model", seen == [])
check("detector: nobody tracked -> silent", pcd.find_hits(workspace(None), corr) == [])
pc.classify_message = real


# ---- guard (subprocess, cache entries written by hand)
def tool(name: str, **inp) -> dict:
    return {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "t1", "name": name, "input": inp}]}}


def guard(text: str, mid: str, cache: str | None, extra: list[dict] | None = None, active: bool = False, people=True) -> str:
    d = Path(tempfile.mkdtemp(dir=TMP))
    st = d / "state"
    wsg = workspace({ANNA: "Анна"} if people else None, agent="agent-g")
    env = {"PCG_STATE_DIR": str(st), "PCG_LOG": str(d / "log"), "PATH": "/usr/bin:/bin"}
    if cache:
        (st / "verdicts").mkdir(parents=True)
        (st / "verdicts" / f"agent-g__{mid}.json").write_text(json.dumps({"verdict": cache, "sha": "x"}), encoding="utf-8")
    body = f'<channel source="dashi-channel" chat_id="{ANNA}" user_id="{ANNA}" message_id="{mid}">\n{text}\n</channel>'
    entries = [{"type": "user", "message": {"role": "user", "content": body}}] + (extra or [])
    tr = d / "t.jsonl"
    tr.write_text("\n".join(json.dumps(e, ensure_ascii=False) for e in entries) + "\n", encoding="utf-8")
    r = subprocess.run([sys.executable, str(HOOKS / "people-correction-guard.py"), str(wsg)],
                       input=json.dumps({"transcript_path": str(tr), "stop_hook_active": active}), text=True, capture_output=True, env=env)
    return r.stdout


C = "Это не так, не меняй шрифты"
K = "Нашему бренду важно, чтобы лид-магнит давал результат за вечер"
check("guard: cache none on a regex correction -> pass", guard(C, "6001", "none") == "")
out = guard(K, "6002", "teaching")
check("guard: cache teaching on regex-silent text -> block, teaching", '"decision": "block"' in out and "Обучение" in out)
out = guard("давай я объясню нашу методику, суть в том что цифры", "6011", "none")
check("guard: regex teaching survives cache none (union)", "Обучение" in out)
out = guard(K, "6012", "correction")
check("guard: cache correction on regex-silent text -> block, correction", '"decision": "block"' in out and "Правка человека" in out)
out = guard(C, "6003", None)
check("guard: no cache -> regex blocks the correction", '"decision": "block"' in out and "Правка человека" in out)
check("guard: no cache -> regex-silent text passes", guard(K, "6004", None) == "")
out = guard(C, "6005", "both")
check("guard: cache both -> both kinds unrecorded", "Правка человека" in out and "Обучение" in out)
check("guard: correction recorded in PEOPLE_RULES.md -> pass", guard(C, "6006", "correction", [tool("Edit", file_path="/x/.claude/core/PEOPLE_RULES.md")]) == "")
check("guard: teaching recorded in KNOWLEDGE.md -> pass", guard(K, "6007", "teaching", [tool("Write", file_path="/x/.claude/core/KNOWLEDGE.md")]) == "")
out = guard(K, "6008", "teaching", [tool("Edit", file_path="/x/.claude/core/PEOPLE_RULES.md")])
check("guard: teaching written to the rules file does not count", '"decision": "block"' in out)
check("guard: second stop is let through", guard(C, "6009", "correction", active=True) == "")
check("guard: nobody tracked -> pass", guard(C, "6010", "correction", people=False) == "")
STOPD = Path(tempfile.mkdtemp(dir=TMP))
(STOPD / "STOP").touch()
r = subprocess.run([sys.executable, str(HOOKS / "people-correction-guard.py"), str(workspace({ANNA: "А"}))], input="{}", text=True,
                   capture_output=True, env={"PCG_STATE_DIR": str(STOPD), "PATH": "/usr/bin:/bin"})
check("guard: STOP switch", r.returncode == 0 and r.stdout == "")
r = subprocess.run([sys.executable, str(HOOKS / "people-correction-guard.py"), str(workspace({ANNA: "А"}))], input="garbage", text=True,
                   capture_output=True, env={"PCG_STATE_DIR": str(STOPD / "x"), "PATH": "/usr/bin:/bin"})
check("guard: garbage stdin -> fail open", r.returncode == 0 and r.stdout == "")

print(f"\n{'OK' if not FAIL else 'FAILED'}: {FAIL} failed")
sys.exit(1 if FAIL else 0)
