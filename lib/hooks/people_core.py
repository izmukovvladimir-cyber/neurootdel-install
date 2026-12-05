#!/usr/bin/env python3
"""Shared logic of the people-correction hooks: who is tracked, what a correction / a teaching is, what counts as recorded.

A tracked person is anyone besides the owner whose chat messages the agent must learn from (a colleague, an expert, a client's
manager). They are listed per agent in <workspace>/core/tracked_people.json: {"people": {"<telegram user id>": "<name>"}}.
Empty or missing file = nothing tracked, every hook below stays silent. The installer writes the empty file; fill it by hand or
with NEUROOTDEL_TRACKED_PEOPLE="id=Name,id=Name" at install time.

Two kinds of message: a «correction» (a rule for how to act or write from now on; it goes to core/PEOPLE_RULES.md or a tone /
text / playbook file) and a «teaching» (facts about the business; it goes to core/KNOWLEDGE.md). The kind comes from the
small-model classifier (people_classifier.py, cached by message_id); without a verdict the regexes below decide.
Used by people-correction-detector.py (UserPromptSubmit), people-correction-guard.py (Stop) and day_review.py (nightly).
Stop switch: touch ~/.claude-lab/shared/state/people-correction-guard/STOP (classifier only: CLASSIFIER_STOP there).
"""
from __future__ import annotations

import json
import logging
import os
import re
import sys
import time
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger("people_correction_guard")

STATE_DIR = Path(os.environ.get("PCG_STATE_DIR", str(Path.home() / ".claude-lab/shared/state/people-correction-guard")))
LOG_PATH = Path(os.environ.get("PCG_LOG", str(STATE_DIR / "people-correction.log")))
PEOPLE_FILE = "core/tracked_people.json"

# Negations start at a word boundary («мне нужно» must not match «не нужно»); loose words («всегда», «ошибк», «нельзя», «хватит»,
# bare «не нужно») are out: they fire on questions and one-off orders.
_W = r"(?<![а-яёА-ЯЁ\w])"
CORRECTION_RE = re.compile(
    _W + r"(?:не так\b|не меняй|не трогай|не убирай|не добавляй|неправильн|неверн|переделай|переделать|переделыв|перепиши|"
    r"исправь|поправь|не надо|не нужны|(?:нам|мне|тоже) не нужно|не делай|не пиши|не используй|не берём|не берем|"
    r"перешифруй|твоя ошибка|никогда|впредь|запомни|в следующий раз|больше не|только так|"
    r"не нравится|я же (?:говорила|просила|писала)|я (?:просила|говорила)|"
    r"(?:ещё|еще) раз (?:говорю|пишу|прошу)|вместо этого|простым языком|человеческим языком|человеческ\w+ язык)",
    re.I,
)
QUESTION_RE = re.compile(r"\bчто\b[^.?!\n]{0,40}\bне так\b", re.I)  # «Что со слайдом не так?» is a question
META_RE = re.compile(r"<untrusted_metadata\b.*?</untrusted_metadata>", re.S)  # quoted previous agent message


def is_correction(text: str) -> re.Match[str] | None:
    return CORRECTION_RE.search(QUESTION_RE.sub(" ", text))


# Second type, «обучение»: a tracked person explains how things work (the method, the
# product, the business, the process, the clients). That is knowledge to remember, not a rule to obey; it goes to
# core/KNOWLEDGE.md. Strong phrases fire on any length; a long text (voice notes) needs school vocabulary.
TEACHING_RE = re.compile(
    _W + r"(?:я (?:тебе |вам )?(?:объясню|расскажу|поясню)|объясняю|(?:давай|сейчас) объясню|"
    r"наш[ауе]? (?:концепци|методик|методолог|подход|принцип|систем)\w*|по (?:нашей |этой )?(?:методике|методологии)|"
    r"к нам пришла|у нас в (?:школе|курсе|методе|проекте)|"
    r"смотри,? (?:у нас|правило|так вот)|правило такое|вот как (?:это )?(?:у нас )?(?:работает|устроено)|"
    r"как (?:это )?(?:у нас )?устроен|(?:короткие )?\w+ мы делаем как\b|знай,? что|имей в виду,? что|"
    r"чтобы ты (?:понимала|знала)|ты должна (?:понимать|знать)|это (?:называется|означает)|"
    r"суть (?:в том|такая|метода)|дело в том,? что|разница (?:между|в том))",
    re.I,
)
# School / product vocabulary: a long message that talks about the method, webinars, lead magnets or the course carries knowledge.
DOMAIN_RE = re.compile(
    _W + r"(?:вебинар|эфир|лид.?магнит|кодов\w+ слов|конкурент|школ|курс\b|курсе|ступен|урок|методик|методолог|экспертиз|воронк|"
    r"прогрев|донор|продукт|аудитор|тариф|ниш[аеиу]\b)",
    re.I,
)
# Regex cannot separate teaching from a task that carries a fact: the strict tier below may BLOCK a turn when no model verdict
# exists, the broad tier only picks candidates for the nightly model review (day_review.py).
TEACHING_STRICT_LEN = 450   # chars of a long explanation that needs no strong phrase
TEACHING_BROAD_LEN = 150


def is_teaching(text: str) -> re.Match[str] | None:
    """Strict test (guard, detector): a strong phrase («я тебе объясню», «у нас в школе»), or a long text in school vocabulary."""
    m = TEACHING_RE.search(text)
    if m:
        return m
    if len(text) >= TEACHING_STRICT_LEN:
        return DOMAIN_RE.search(text)
    return None


def is_teaching_broad(text: str) -> re.Match[str] | None:
    """Broad test (day_review candidates, coverage --broad): strict, or any text of 150+ chars in school vocabulary."""
    return is_teaching(text) or (DOMAIN_RE.search(text) if len(text) >= TEACHING_BROAD_LEN else None)


# Files whose edit counts as "recorded".
# A path boundary on both sides: no prefix lookalike (xcore/...), no longer name after the match (.bak, .extra, /sub), a directory match
# (references/, core/school/) takes anything below it.
_HEAD = r"(?<![\w.\-])"
_TAIL = r"(?:(?<=/)|(?![\w.\-/~]))"
RECORD_PATH_RE = re.compile(
    r"(?:" + _HEAD + r"core/(?:PEOPLE_RULES|TONE_OF_VOICE|TEXT_RULES|rules|\w+_RULES|\w+_CANON|\w+_STYLE)\.md|" + _HEAD + r"PEOPLE_RULES\.md|"
    r"(?<![\w\-])playbooks?(?:[\w\-]*\.md|/)|(?<![\w\-])[\w\-]*playbook[\w\-]*\.md|"
    r"/skills/[^/\s]+/(?:SKILL\.md|references/))" + _TAIL
)
# Where a teaching is recorded: the knowledge file, not a rules file.
KNOWLEDGE_PATH_RE = re.compile(_HEAD + r"core/KNOWLEDGE\.md" + _TAIL)
# A Bash command counts only when a write operator points AT a rules file (not 2>&1, not a grep of it).
def _bash_write_res(rec: str) -> tuple[re.Pattern[str], ...]:
    """A write operator whose DESTINATION token is a record file (not 2>&1, not a grep of it, not the name in a later argument)."""
    return (
        re.compile(r"(?:(?<![\d&])>>?|\btee\b(?:\s+-a)?|\bsed\s+-i\S*(?:\s+-\S+)*(?:\s+'[^']*'|\s+\"[^\"]*\")?)"
                   r"\s*(?!/dev/null)[\"']?[^\s|;&<>\"']*?(?:" + rec + ")"),
        re.compile(r"(?:" + rec + r")[^\n]*?(?:\.write_text\(|\.write\(|\.open\([^)]*['\"][wa])"),
        re.compile(r"\b(?:cp|mv)\s+\S+\s+[\"']?\S*?(?:" + rec + ")"),
    )


BASH_WRITE_RES = _bash_write_res(RECORD_PATH_RE.pattern)
KNOWLEDGE_WRITE_RES = _bash_write_res(KNOWLEDGE_PATH_RE.pattern)
# One rule for every hook: a block counts only when it is CLOSED by </channel>; an unclosed tail is ignored (it may be forged or cut).
CHANNEL_RE = re.compile(r"<channel\b([^>]*)>(.*?)</channel>", re.S)
OPENER_RE = re.compile(r"<channel\b")
ATTR_RE = re.compile(r'(\w+)="([^"]*)"')
TAIL_BYTES = 3 * 1024 * 1024


@dataclass
class Message:
    user_id: str
    text: str
    message_id: str = ""


def _log(msg: str) -> None:
    try:
        LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
        with LOG_PATH.open("a", encoding="utf-8") as fh:
            fh.write(f"[{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}] {msg[:500]}\n")
    except OSError:
        pass


def _entries(transcript: Path) -> list[dict]:
    with transcript.open("rb") as fh:
        fh.seek(0, os.SEEK_END)
        size = fh.tell()
        fh.seek(max(0, size - TAIL_BYTES))
        raw = fh.read().decode("utf-8", "replace")
    out: list[dict] = []
    for line in raw.split("\n")[1:] if size > TAIL_BYTES else raw.split("\n"):
        line = line.strip()
        if not line:
            continue
        try:
            d = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(d, dict) and d.get("type") in ("user", "assistant"):
            out.append(d)
    return out


def _human_text(entry: dict) -> str | None:
    """Text of a human user entry, None for tool results and non-user entries."""
    if entry.get("type") != "user":
        return None
    msg = entry.get("message")
    if isinstance(msg, str):
        return msg  # a user entry of an odd shape still ends the previous turn
    c = msg.get("content") if isinstance(msg, dict) else None
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        parts = [b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text"]
        if not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
            return "\n".join(str(p) for p in parts)  # image-only / non-text human entry: still a turn boundary (empty text)
    return None


def parse_channels(text: str) -> list[Message]:
    """Every closed <channel> block of the text as a Message. The ONLY parser: both hooks use it, so the text (and its hash) is identical."""
    out: list[Message] = []
    for m in CHANNEL_RE.finditer(text):
        if OPENER_RE.search(m.group(2)):
            continue  # another opener inside: an unclosed block or a forged envelope, attribution is ambiguous: skip the whole match
        attrs = dict(ATTR_RE.findall(m.group(1)))
        body = META_RE.sub("", m.group(2))
        # voice/video messages carry their words in the transcript attribute
        tr = " ".join(v for k, v in ATTR_RE.findall(body) if k == "transcript")
        plain = re.sub(r"<[^>]+>", " ", body).strip()
        out.append(Message(attrs.get("user_id", ""), (plain + " " + tr).strip(), attrs.get("message_id", "")))
    return out


def parse_channel(text: str) -> Message | None:
    """First closed block, None when there is none."""
    msgs = parse_channels(text)
    return msgs[0] if msgs else None


def current_turn(entries: list[dict]) -> tuple[list[Message], list[dict]]:
    """Human channel messages of the last turn and every entry from the first of them on."""
    idx = [i for i, e in enumerate(entries) if _human_text(e) is not None]
    if not idx:
        return [], []
    first = last = idx[-1]
    msgs: list[Message] = []
    pos = len(idx) - 1
    while pos >= 0:
        i = idx[pos]
        # stop when an assistant entry sits between this human message and the next one of the group
        if pos < len(idx) - 1 and any(entries[j].get("type") == "assistant" for j in range(i + 1, idx[pos + 1])):
            break
        first = i
        msgs.extend(parse_channels(_human_text(entries[i]) or ""))
        pos -= 1
    return msgs, entries[first:]


def _path_matches(path_re: re.Pattern[str], path: str, root: Path | None = None) -> bool:
    """The edited file IS a record file of THIS agent: the regex carries the path boundaries, a non-directory match must end the path,
    and an absolute path must sit inside the agent's own directory (another agent's core/KNOWLEDGE.md does not count)."""
    p = os.path.normpath(path)
    if root is not None and os.path.isabs(p):
        r = os.path.normpath(str(root))
        if p != r and not p.startswith(r + os.sep):
            return False
    return any(m.group().endswith("/") or m.end() == len(p) for m in path_re.finditer(p))


def _tool_results(turn: list[dict]) -> dict[str, bool]:
    """{tool_use id: is_error} of every tool_result in the turn."""
    out: dict[str, bool] = {}
    for e in turn:
        msg = e.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if e.get("type") != "user" or not isinstance(content, list):
            continue
        for b in content:
            if isinstance(b, dict) and b.get("type") == "tool_result":
                if b.get("tool_use_id"):  # an id-less result pairs with nothing
                    out[str(b["tool_use_id"])] = b.get("is_error") is True
    return out


def _wrote(turn: list[dict], path_re: re.Pattern[str], bash_res: tuple[re.Pattern[str], ...], root: Path | None = None) -> bool:
    """A write counts only with a paired tool_result that is not an error (an interrupted or failed call does not)."""
    results = _tool_results(turn)
    for e in turn:
        if e.get("type") != "assistant":
            continue
        msg = e.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        for b in content if isinstance(content, list) else []:
            if not (isinstance(b, dict) and b.get("type") == "tool_use"):
                continue
            if not b.get("id") or results.get(str(b["id"]), True) is not False:
                continue  # no id or no successful paired result: the write is not credited
            inp = b.get("input") if isinstance(b.get("input"), dict) else {}
            name = b.get("name", "")
            if name in ("Edit", "Write", "MultiEdit", "NotebookEdit"):
                if _path_matches(path_re, str(inp.get("file_path", "")), root):
                    return True
            elif name == "Bash":
                cmd = str(inp.get("command", ""))
                if any(r.search(cmd) for r in bash_res):
                    return True
    return False


def recorded(turn: list[dict], root: Path | None = None) -> bool:
    return _wrote(turn, RECORD_PATH_RE, BASH_WRITE_RES, root)


def recorded_teaching(turn: list[dict], root: Path | None = None) -> bool:
    return _wrote(turn, KNOWLEDGE_PATH_RE, KNOWLEDGE_WRITE_RES, root)


def load_people(ws: Path) -> dict[str, str]:
    """{telegram user_id: name} tracked for the agent whose workspace is `ws`; {} when the file is missing or broken."""
    try:
        data = json.loads((ws / PEOPLE_FILE).read_text(encoding="utf-8"))
        people = data.get("people") if isinstance(data, dict) else None
        return {str(k): str(v) for k, v in people.items()} if isinstance(people, dict) else {}
    except (OSError, ValueError):
        return {}


def agent_of(ws: Path) -> str:
    """Agent name of a workspace <lab>/<agent>/.claude."""
    return ws.parent.name


def knowledge_missing(ws: Path) -> bool:
    return not (ws / "core/KNOWLEDGE.md").is_file()


def _verdict(agent: str, m: Message) -> str | None:
    """Cached classifier verdict of THIS text of the message (people_classifier); None = use the regexes."""
    if not m.message_id or m.message_id == "?":
        return None
    try:
        import people_classifier  # noqa: PLC0415
        return people_classifier.cached_verdict(agent, m.message_id, m.text)
    except Exception:  # noqa: BLE001  fail-open: no verdict = the regexes decide
        return None


def kinds_from(verdict: str | None, text: str) -> tuple[bool, bool]:
    """(is correction, is teaching) by the policy: correction = model verdict, regex only without one; teaching = regex OR verdict."""
    corr = verdict in ("correction", "both") if verdict else bool(is_correction(text))
    return corr, bool(is_teaching(text)) or verdict in ("teaching", "both")


def kinds_of(agent: str, m: Message) -> tuple[bool, bool]:
    return kinds_from(_verdict(agent, m), m.text)


def _safe_id(mid: str) -> str:
    return re.sub(r"[^\w.-]", "_", mid)[:32] or "?"


def evaluate_full(ws: Path, transcript: Path) -> tuple[str, str, list[str], str]:
    """Return ("pass"|"block", log detail WITHOUT message text, unrecorded kinds, detail with the text for the agent's reminder)."""
    agent = agent_of(ws)
    root = ws.parent
    people = load_people(ws)
    if not people:
        return "pass", "agent not tracked", [], ""
    msgs, turn = current_turn(_entries(transcript))
    tracked = [m for m in msgs if m.user_id in people and m.text.strip()]
    flags = {id(m): kinds_of(agent, m) for m in tracked}
    corr = [m for m in tracked if flags[id(m)][0]]
    teach = [m for m in tracked if flags[id(m)][1]]
    if not corr and not teach:
        return "pass", "no tracked correction", [], ""
    kinds: list[str] = []
    parts: list[str] = []
    safe: list[str] = []
    if corr and not recorded(turn, root):
        kinds.append("correction")
        who = ", ".join(sorted({people[m.user_id] for m in corr}))
        parts.append(f"{who}: {corr[-1].text.replace(chr(10), ' ')[:160]}")
        safe.append("correction msg " + ",".join(_safe_id(m.message_id) for m in corr))
    if teach and not recorded_teaching(turn, root):
        kinds.append("teaching")
        who = ", ".join(sorted({people[m.user_id] for m in teach}))
        parts.append(f"обучение, {who}: {teach[-1].text.replace(chr(10), ' ')[:160]}")
        safe.append("teaching msg " + ",".join(_safe_id(m.message_id) for m in teach))
    if not kinds:
        return "pass", "recorded", [], ""
    return "block", "; ".join(safe), kinds, " | ".join(parts)


def evaluate_kinds(ws: Path, transcript: Path) -> tuple[str, str, list[str]]:
    """Return ("pass"|"block", detail with the text for the reminder, unrecorded kinds). Do not write this detail to a log."""
    verdict, safe, kinds, detail = evaluate_full(ws, transcript)
    return verdict, detail or safe, kinds


def evaluate(ws: Path, transcript: Path) -> tuple[str, str]:
    """Return ("pass"|"block", detail)."""
    verdict, detail, _ = evaluate_kinds(ws, transcript)
    return verdict, detail


REASON = (
    "Правка человека не записана. {detail}\n"
    "До конца хода запиши её в файл правил: core/PEOPLE_RULES.md (или TONE_OF_VOICE.md / TEXT_RULES.md / "
    "плейбук, если правка про тон, тексты или конкретный процесс): кто сказал, номер сообщения, что именно "
    "и как делать теперь. Одна-две строки, дословно по смыслу, без пересказа своими словами. "
    "Потом доведи ответ человеку. Если это была не правка, а обычная реплика, просто заверши ход ещё раз."
)
REASON_TEACHING = (
    "Обучение от человека не записано. {detail}\n"
    "До конца хода запиши, что тебе объяснили, в core/KNOWLEDGE.md: кто сказал, номер сообщения, "
    "факт или принцип своими словами, в нужный раздел, без дневника (старое переписывай на месте). "
    "Это знание, а не правило поведения: правила идут в PEOPLE_RULES.md. {create}"
    "Потом доведи ответ человеку. Если это была обычная реплика, просто заверши ход ещё раз."
)
CREATE_HINT = "Файла core/KNOWLEDGE.md ещё нет: создай его (заголовок, разделы по темам). "


def build_reason(ws: Path, detail: str, kinds: list[str]) -> str:
    parts: list[str] = []
    if "correction" in kinds:
        parts.append(REASON.format(detail=detail.split(" | ")[0] if "teaching" in kinds else detail))
    if "teaching" in kinds:
        d = next((x for x in detail.split(" | ") if x.startswith("обучение")), detail)
        parts.append(REASON_TEACHING.format(detail=d, create=CREATE_HINT if knowledge_missing(ws) else ""))
    return "\n\n".join(parts)


