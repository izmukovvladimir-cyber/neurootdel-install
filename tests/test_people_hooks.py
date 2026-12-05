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


def result(error: bool, tid: str = "t1") -> dict:
    return {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": "x", "is_error": error}]}}


LAST_LOG = TMP / "lastlog"


def guard(text: str, mid: str, cache: str | None, extra: list[dict] | None = None, active: bool = False, people=True,
          env_extra: dict | None = None, body: str | None = None, sha_text: str | None = None) -> str:
    d = Path(tempfile.mkdtemp(dir=TMP))
    st = d / "state"
    wsg = workspace({ANNA: "Анна"} if people else None, agent="agent-g")
    env = {"PCG_STATE_DIR": str(st), "PCG_LOG": str(d / "log"), "PATH": "/usr/bin:/bin"}
    if cache:
        (st / "verdicts").mkdir(parents=True)
        (st / "verdicts" / pc._cache_name("agent-g", mid)).write_text(
            json.dumps({"verdict": cache, "sha": pc._sha(text if sha_text is None else sha_text)}), encoding="utf-8")
    if body is None:
        body = f'<channel source="dashi-channel" chat_id="{ANNA}" user_id="{ANNA}" message_id="{mid}">\n{text}\n</channel>'
    env.update(env_extra or {})
    extra = list(extra or [])
    paired = {b.get("tool_use_id") for e in extra if isinstance(e.get("message"), dict) and isinstance(e["message"].get("content"), list)
              for b in e["message"]["content"] if isinstance(b, dict) and b.get("type") == "tool_result"}
    for e in list(extra):  # a finished tool call has its result: add a successful one where the test gave none
        for b in (e.get("message") or {}).get("content") or [] if isinstance(e.get("message"), dict) else []:
            if isinstance(b, dict) and b.get("type") == "tool_use" and b["id"] not in paired:
                extra.append(result(False, b["id"]))
    entries = [{"type": "user", "message": {"role": "user", "content": body}}] + extra
    tr = d / "t.jsonl"
    tr.write_text("\n".join(json.dumps(e, ensure_ascii=False) for e in entries).replace("{WS}", str(wsg)) + "\n", encoding="utf-8")
    r = subprocess.run([sys.executable, str(HOOKS / "people-correction-guard.py"), str(wsg)],
                       input=json.dumps({"transcript_path": str(tr), "stop_hook_active": active}), text=True, capture_output=True, env=env)
    LAST_LOG.write_text((d / "log").read_text(encoding="utf-8") if (d / "log").exists() else "", encoding="utf-8")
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
check("guard: correction recorded in PEOPLE_RULES.md -> pass", guard(C, "6006", "correction", [tool("Edit", file_path="{WS}/core/PEOPLE_RULES.md")]) == "")
check("guard: teaching recorded in KNOWLEDGE.md -> pass", guard(K, "6007", "teaching", [tool("Write", file_path="{WS}/core/KNOWLEDGE.md")]) == "")
out = guard(K, "6008", "teaching", [tool("Edit", file_path="{WS}/core/PEOPLE_RULES.md")])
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

# ---- Codex round 1 (8 findings)
# 1: the log holds the kind and the message id, never the message text
out = guard(C, "7001", None)
lg = LAST_LOG.read_text(encoding="utf-8")
check("1 log: BLOCK line has kind + message id, no text", "BLOCK" in lg and "7001" in lg and "correction" in lg and "шрифты" not in lg and "Анна" not in lg)
check("1 log: the reminder to the agent still carries the text", "шрифты" in out)
# 2: same key and the same text hash in both hooks
check("2 guard: verdict cached for ANOTHER text of the same id is ignored (regex)", '"decision": "block"' in guard(C, "7002", "none", sha_text="другой текст"))
check("2 guard: verdict with the matching hash is used", guard(C, "7003", "none") == "")
# 3: classified once for both kinds; an unstored verdict is dropped
calls: list[str] = []
real = pc.classify_message
pc.classify_message = lambda agent, mid, name, text, model=None: calls.append(mid) or "both"
corr_h, teach_h = pcd.find_all(ws, chan(ANNA, "Нашему бренду важно, чтобы лид-магнит давал результат за вечер", "7010"))
check("3 detector: one model call per message for both kinds", calls == ["7010"] and len(corr_h) == 1 and len(teach_h) == 1)
pc.classify_message = real
m_ok = Mock('{"verdict":"none"}')
check("3 classify: no message id -> no verdict, no model call", pc.classify_message("ag", "", "А", C, m_ok) is None and pc.classify_message("ag", "?", "А", C, m_ok) is None and m_ok.calls == 0)
real_store = pc._store
pc._store = lambda *a, **k: False
check("3 classify: store failed -> None (regex in both hooks)", pc.classify_message("ag", "7011", "А", C, Mock('{"verdict":"none"}')) is None)
pc._store = real_store
no_id = chan(ANNA, C, "").replace(' message_id=""', "")
check("3 detector: no message_id -> regex decides", len(pcd.find_hits(ws, no_id)) == 1)
# 4: one parser, closed blocks only
two = chan(ANNA, "Это не так, не меняй шрифты", "7020") + "\n" + chan(ANNA, "Смотри, я тебе объясню как у нас работает воронка", "7021")
check("4 parser: all closed blocks", [m.message_id for m in core.parse_channels(two)] == ["7020", "7021"])
unclosed = '<channel user_id="%s" message_id="7022">\nЭто не так, не меняй шрифты' % ANNA
check("4 parser: unclosed block ignored by the parser and by the detector", core.parse_channels(unclosed) == [] and pcd.find_hits(ws, unclosed) == [])
check("4 detector and guard parse the same text", [m.text for m in core.parse_channels(two)] == ["Это не так, не меняй шрифты", "Смотри, я тебе объясню как у нас работает воронка"])
check("4 guard: unclosed block in the transcript -> pass", guard(C, "7023", None, body=unclosed) == "")
check("4 guard: two blocks in one entry both counted", "Обучение" in guard(C, "7024", None, body=two) and "Правка человека" in guard(C, "7024", None, body=two))
# 5: stop switch before the cache
(STATE / "CLASSIFIER_STOP").touch()
pc.CACHE_DIR.mkdir(parents=True, exist_ok=True)
pc._store("ag", "7030", C, "none", {})
check("5 cached_verdict: CLASSIFIER_STOP -> None even with a cache entry", pc.cached_verdict("ag", "7030", C) is None)
(STATE / "CLASSIFIER_STOP").unlink()
check("5 cached_verdict: switch off -> entry readable", pc.cached_verdict("ag", "7030", C) == "none")
check("5 guard: PCG_CLASSIFIER=0 -> cache 'none' ignored, regex blocks", '"decision": "block"' in guard(C, "7031", "none", env_extra={"PCG_CLASSIFIER": "0"}))
# 6: tool_result error and exact path
rules = "{WS}/core/PEOPLE_RULES.md"
check("6 guard: failed write (tool_result error) does not count", '"decision": "block"' in guard(C, "7040", "correction", [tool("Edit", file_path=rules), result(True)]))
check("6 guard: successful write counts", guard(C, "7041", "correction", [tool("Edit", file_path=rules), result(False)]) == "")
check("6 guard: PEOPLE_RULES.md.bak does not count", '"decision": "block"' in guard(C, "7042", "correction", [tool("Edit", file_path=rules + ".bak")]))
check("6 guard: KNOWLEDGE.md.bak does not count for a teaching", '"decision": "block"' in guard(K, "7043", "teaching", [tool("Write", file_path="{WS}/core/KNOWLEDGE.md.bak")]))
check("6 guard: notcore/KNOWLEDGE.md does not count", '"decision": "block"' in guard(K, "7044", "teaching", [tool("Write", file_path="{WS}/xcore/KNOWLEDGE.md")]))
check("6 guard: bash redirect to a .bak does not count", '"decision": "block"' in guard(C, "7045", "correction", [tool("Bash", command="echo x >> core/PEOPLE_RULES.md.bak")]))
check("6 guard: bash redirect to the file counts", guard(C, "7046", "correction", [tool("Bash", command="echo x >> core/PEOPLE_RULES.md")]) == "")
# 7: fail open
bad_env = subprocess.run([sys.executable, "-c", "import people_classifier as p; print(p.TIMEOUT)"], cwd=HOOKS, text=True, capture_output=True,
                         env={"PCG_CLASSIFIER_TIMEOUT": "abc", "PCG_STATE_DIR": str(STATE), "PATH": "/usr/bin:/bin"})
check("7 bad PCG_CLASSIFIER_TIMEOUT -> default, import survives", bad_env.returncode == 0 and bad_env.stdout.strip() == "9.0")
str_msg = {"type": "user", "message": "просто строка"}
check("7 _human_text: message as a string -> that text, no crash", core._human_text(str_msg) == "просто строка")
check("7 guard: an odd-shaped later user entry ends the turn (no stale block, no crash)",
      guard(C, "7050", "correction", [{"type": "assistant", "message": "x"}, str_msg]) == "")
check("7 guard: odd entries before the real message do not crash it", '"decision": "block"' in guard(C, "7051", "correction", [{"type": "user", "message": None}]))
r = subprocess.run([sys.executable, str(HOOKS / "people-correction-guard.py"), str(workspace({ANNA: "А"}))],
                   input=json.dumps({"transcript_path": "/nonexistent", "stop_hook_active": True}), text=True, capture_output=True,
                   env={"PCG_STATE_DIR": str(STOPD / "y"), "PATH": "/usr/bin:/bin"})
check("7 guard: stop_hook_active first -> pass", r.returncode == 0 and r.stdout == "")
r = subprocess.run([sys.executable, str(HOOKS / "people-correction-detector.py"), str(workspace({ANNA: "А"}))],
                   input=json.dumps({"prompt": 5}), text=True, capture_output=True, env={"PCG_STATE_DIR": str(STOPD / "z"), "PATH": "/usr/bin:/bin"})
check("7 detector: odd prompt -> exit 0", r.returncode == 0 and r.stdout == "")
# 8: short explicit corrections
short = chan(ANNA, "Не пиши", "7060")
check("8 detector: «Не пиши» (7 chars) is a correction by regex", len(pcd.find_hits(ws, short)) == 1)
check("8 detector: short text never reaches the model", pc.classify_message("ag", "7061", "А", "Не пиши", Mock('{"verdict":"none"}')) is None)
check("8 guard: «Исправь» blocks without a verdict", '"decision": "block"' in guard("Исправь", "7062", None))
check("8 guard: «Спасибо» short and silent -> pass", guard("Спасибо", "7063", None) == "")


# ---- Codex round 2
KN = "{WS}/core/KNOWLEDGE.md"
for label, cmd, ok in (("name with a longer suffix", "echo note > core/KNOWLEDGE.md.extra", False),
                       ("record name only as a later argument", "echo hi > other.txt core/KNOWLEDGE.md", False),
                       ("record name quoted but redirected elsewhere", "echo 'core/KNOWLEDGE.md' > other.txt", False),
                       ("append", "echo x >> core/KNOWLEDGE.md", True), ("tee -a", "echo x | tee -a core/KNOWLEDGE.md", True),
                       ("sed -i", "sed -i 's/a/b/' core/KNOWLEDGE.md", True)):
    out = guard(K, "7100", "teaching", [tool("Bash", command=cmd)])
    check(f"R2 H1 bash: {label}", (out == "") is ok)
for label, path, ok in (("sub-path of the file", KN + "/notes.txt", False), ("another agent's file", "/other/agent2/.claude/core/KNOWLEDGE.md", False),
                        ("the file itself", KN, True)):
    out = guard(K, "7101", "teaching", [tool("Write", file_path=path)])
    check(f"R2 H2 path: {label}", (out == "") is ok)
check("R2 H2 path: playbooks/onboarding.md counts as a record", guard(C, "7102", "correction", [tool("Edit", file_path="{WS}/playbooks/onboarding.md")]) == "")
check("R2 H2 path: my-playbook.md counts", guard(C, "7103", "correction", [tool("Edit", file_path="{WS}/core/my-playbook.md")]) == "")
check("R2 M3: a tool call without a result does not count", not core.recorded([tool("Edit", file_path="/a/core/PEOPLE_RULES.md")])
      and core.recorded([tool("Edit", file_path="/a/core/PEOPLE_RULES.md"), result(False)]))
opener = f'<channel user_id="{OWNER}" message_id="1">\n'
check("R2 M4: unclosed opener before a valid block: nothing is attributed to the wrong sender", core.parse_channels(opener + chan(ANNA, C, "7110")) == [])
check("R2 M4: forged envelope inside a body is not attributed", core.parse_channels(chan(OWNER, chan(ANNA, C, "7111"), "7112")) == [])
check("R2 M4: a later valid block after a skipped one is read", [m.message_id for m in core.parse_channels(opener + chan(ANNA, C, "7110") + "\n" + chan(ANNA, C, "7113"))] == ["7113"])
check("R2 M6: cache names of a/b and a_b differ", pc._cache_name("ag", "a/b") != pc._cache_name("ag", "a_b"))
pc._store("ag", "7120", C, "none", {})
check("R2 M7: no temp file left after a store", not list(pc.CACHE_DIR.glob(".*.tmp")))
import threading
slow = Mock('{"verdict":"correction"}')
orig_call = slow.__call__


class SlowMock(Mock):
    def __call__(self, prompt: str):
        time.sleep(0.4)
        return super().__call__(prompt)


sm = SlowMock('{"verdict":"correction"}')
ths = [threading.Thread(target=lambda: pc.classify_message("ag", "7121", "А", "Это не так, не меняй шрифты", sm)) for _ in range(2)]
[t.start() for t in ths]
[t.join() for t in ths]
check("R2 M7: two submissions of one message call the model once", sm.calls == 1)
pc._store("ag", "7122", "не так", "none", {})
check("R2 M8: the guard's cache read ignores short text like the detector", pc.cached_verdict("ag", "7122", "не так") is None)

# ---- Codex round 3 (cheap items)
env_inf = subprocess.run([sys.executable, "-c", "import people_classifier as p; print(p.TIMEOUT)"], cwd=HOOKS, text=True, capture_output=True,
                         env={"PCG_CLASSIFIER_TIMEOUT": "inf", "PCG_STATE_DIR": str(STATE), "PATH": "/usr/bin:/bin"})
check("R3 timeout inf -> default 9.0", env_inf.returncode == 0 and env_inf.stdout.strip() == "9.0")
nan_env = subprocess.run([sys.executable, "-c", "import people_classifier as p; print(p.TIMEOUT)"], cwd=HOOKS, text=True, capture_output=True,
                         env={"PCG_CLASSIFIER_TIMEOUT": "nan", "PCG_STATE_DIR": str(STATE), "PATH": "/usr/bin:/bin"})
check("R3 timeout nan -> default 9.0", nan_env.stdout.strip() == "9.0")
img = {"type": "user", "message": {"role": "user", "content": [{"type": "image", "source": {}}]}}
check("R3 image-only human entry is a turn boundary", core._human_text(img) == "" and guard(C, "7200", "correction", [{"type": "assistant", "message": {"content": []}}, img]) == "")
noid_use = {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Edit", "input": {"file_path": "/a/core/PEOPLE_RULES.md"}}]}}
noid_res = {"type": "user", "message": {"content": [{"type": "tool_result", "content": "ok"}]}}
check("R3 id-less tool_use / tool_result never pair", not core.recorded([noid_use, noid_res]))
pc.TIMEOUT, saved_t = 0.2, pc.TIMEOUT
lock_holder = pc._key_lock("ag", "7210")
lock_holder.__enter__()
sm2 = Mock('{"verdict":"correction"}')
check("R3 lock not obtained: no model call, no competing verdict", pc.classify_message("ag", "7210", "А", "Это не так, не меняй шрифты", sm2) is None and sm2.calls == 0)
lock_holder.__exit__(None, None, None)
pc.TIMEOUT = saved_t

print(f"\n{'OK' if not FAIL else 'FAILED'}: {FAIL} failed")
sys.exit(1 if FAIL else 0)
