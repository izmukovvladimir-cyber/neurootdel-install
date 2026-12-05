#!/usr/bin/env python3
"""Nightly day review: turn the owner's and the tracked people's corrections of the past day into durable lessons.

Why: an agent forgets what it was told in chat when the session resets. Once a night, before the reset:
1. Read the agents' Claude Code transcripts of the last 24 h and keep ONLY Telegram messages of the owner (guard.conf
   OWNER_TG_ID) and of the people tracked for the agent (<workspace>/core/tracked_people.json), each with the agent reply
   sent right before it. A regex of correction phrases (broad on purpose) drops small talk; texts that look like a teaching are
   added from people_core.is_teaching_broad. Capped per agent (CAP). No candidates = no model call.
2. One isolated `claude -p` run per agent (subscription, no tools, no MCP, no settings, no session file) turns the
   candidates into lessons: "correction" (a rule), or "teaching" (a fact about the business, from a tracked person).
3. Corrections are written as items of core/LEARNINGS.md (deduplicated against what is already there, repeats merged in
   place); teachings go to the section «Из обучения (day-review)» of core/KNOWLEDGE.md. The SessionStart hook
   day-review-hook.py shows the newest ones to the next session.
Never writes CLAUDE.md or rules.md. Fail-open: a model error leaves that agent untouched.

Usage: day_review.py [--apply] [--hours N] [--now ISO] [--auto] [agent ...]   (no agents = every channel agent of guard.conf)
--auto: cron mode, runs once per day in the 03:xx hour of the owner's clock. Dry run (no --apply) prints the summary only.
Stop: touch ~/.claude-lab/shared/state/day-review/STOP.
"""
from __future__ import annotations

import argparse
import difflib
import json
import logging
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "hooks"))
import guard_conf  # noqa: E402

CONF = guard_conf.load()
HOME = CONF.agent_home
STATE_DIR = Path(os.environ.get("DAY_REVIEW_STATE", str(HOME / ".claude-lab/shared/state/day-review")))
STOP_FILE = STATE_DIR / "STOP"
LOG_DIR = STATE_DIR / "log"
LAB = CONF.lab
OWNER_ID = CONF.owner_tg_id
OWNER_NAME = CONF.owner_name or "owner"
CLAUDE_BIN = os.environ.get("DAY_REVIEW_CLAUDE_BIN") or shutil.which("claude") or str(HOME / ".local/bin/claude")
CLAUDE_CONFIG = os.environ.get("CLAUDE_CONFIG_DIR", "")  # the agent's own login; empty = the default ~/.claude
MODEL = os.environ.get("DAY_REVIEW_MODEL", "sonnet")
MODEL_TIMEOUT = 240
CAP = 25  # candidates per agent per night
MAX_LESSONS = 8  # lessons per agent per night
TEXT_CAP = 700
REPLY_CAP = 400
DIGEST_CAP = 9000
SIMILAR = 0.72  # mechanical dedupe threshold on the rule line
LEARNINGS_WARN = 40_000  # cold file, not @included; only flagged in the night summary
try:
    from zoneinfo import ZoneInfo
    LOCAL_TZ = ZoneInfo(CONF.owner_timezone)
except Exception:  # noqa: BLE001  bad timezone name: UTC rather than a crash
    LOCAL_TZ = timezone.utc
DEFAULT_AGENTS = tuple(CONF.channel_agents)

log = logging.getLogger("day_review")


def tracked_people(agent: str) -> dict[str, str]:
    """{user_id: name}: the owner plus the people tracked for the agent. Fail-open to the owner alone."""
    people = {OWNER_ID: OWNER_NAME} if OWNER_ID else {}
    try:
        import people_core
        people.update(people_core.load_people(CONF.workspace(agent)))
    except ImportError:
        log.warning("people_core unavailable, only the owner is tracked")
    return people


CHANNEL_RE = re.compile(r"<channel\b([^>]*)>(.*?)(?=<untrusted_metadata|</channel>|\Z)", re.S)
ATTR_RE = re.compile(r'(\w+)="([^"]*)"')
MEDIA_RE = re.compile(r"<media\b([^>]*)/?>", re.S)
REPLY_SUFFIX = "__reply"

# Broad on purpose: the model makes the real call, the regex only drops small talk.
CORRECTION_RE = re.compile(
    r"не так|не то\b|я же (говорил|просил|писал)|говорил же|сколько раз|зачем|нахуя|нахера|"
    r"не надо|не нужно|не делай|не пиши|не шли|не присылай|почему (опять|снова|ты|не|весь)|опять|снова|"
    r"переделай|переделать|исправь|неправильн|ошиб|запомни|зашей|всегда|никогда|впредь|"
    r"я просил|не просил|стоп\b|хватит|прекрати|заебал|задолбал|бля|хуйн|какого хуя|"
    r"нельзя|запрещ|важно|лучш\w* решени|ты должен|должны|не понял[аи]? меня|"
    r"не меняй|не трогай|не убирай|не добавляй|убери|замени|поправь|перепиши|не используй|только так|"
    r"не нравится|в следующий раз|больше не|"
    r"!!!|\?\?",
    re.IGNORECASE,
)
SECRET_RES = (
    re.compile(r"\b\d{8,10}:[A-Za-z0-9_-]{30,}\b"),
    re.compile(r"\b(?:sk|pk|rk|ghp|gho|ghs|glpat|xox[abpr])[-_][A-Za-z0-9_-]{12,}"),
    re.compile(r"\b[A-Za-z0-9+/_=-]{32,}\b"),
    re.compile(r"(?i)(парол\w*|password|token|токен|ключ)(\s*[:=]\s*)\S+"),
)

SYSTEM_PROMPT = (
    "You review a day of chats between the operator (and, for some agents, the named people he works "
    "with) and one of his AI agents. Each candidate message is labelled with its author. "
    "Find the CORRECTIONS of the agent by the author and the author's explicit standing orders (запомни, зашей, всегда, "
    "никогда, «не так», «я же говорил», «зачем», «не надо», rejections, «переделай», angry tone). "
    "Plain questions, approvals, tasks, payments, chit-chat and texts forwarded from other people are NOT "
    "corrections. A one-off task request (\"fix X\", \"why is X broken\") is not a lesson unless it shows a "
    "repeated way of working the agent must change. For each real correction write ONE durable rule the agent must follow from now on, "
    "general enough to prevent the same mistake, concrete enough to act on. "
    "SECOND TYPE, teaching: when a named person (not the operator) EXPLAINS to the agent how things work (the method, "
    "the product, the business, the course, the clients, a process, domain facts), that is a lesson with \"kind\":\"teaching\"; "
    "its \"rule\" is the fact or principle itself in Russian, one or two lines, self-contained, with no instruction tone. "
    "A correction or standing order has \"kind\":\"correction\". One message can give both: write two lessons. "
    "You get the agent's existing rules: if a lesson repeats a day-review item (id DR-...), set "
    "duplicate_of to that id; if it is already fully covered by another existing rule, set duplicate_of "
    "to \"existing\"; else null. Several messages about the same thing = one lesson listing all msg ids. "
    "Answer with JSON only, no prose: {\"lessons\":[{\"msg_ids\":[\"11036\"],\"quote\":\"short exact "
    "quote in Russian, <=120 chars\",\"kind\":\"correction|teaching\",\"rule\":\"one line, English (Russian for teaching), <=200 chars; when the author is not the operator "
    "start it with the author's name and a colon\",\"why\":\"one line, English\","
    "\"how\":\"one line, English\",\"duplicate_of\":null}]}. No corrections: {\"lessons\":[]}. "
    f"At most {MAX_LESSONS} lessons. Never copy passwords, tokens, keys or personal data."
)


@dataclass
class Candidate:
    msg_id: str
    ts: str
    text: str
    prev_reply: str = ""
    who: str = OWNER_NAME


@dataclass
class Item:
    """One day-review lesson already in LEARNINGS.md."""
    id: str
    rule: str
    meta_line: str
    repeats: int = 0
    msgs: list[str] = field(default_factory=list)


@dataclass
class AgentResult:
    agent: str
    candidates: int = 0
    added: list[dict] = field(default_factory=list)
    merged: list[dict] = field(default_factory=list)
    skipped: list[dict] = field(default_factory=list)
    teaching: list[dict] = field(default_factory=list)
    knowledge_missing: bool = False
    error: str = ""


# --------------------------------------------------------------------------- transcripts

def project_roots() -> list[Path]:
    roots = sorted(HOME.glob(".claude*/projects")) + sorted(LAB.glob("*/.claude/.claude-config/projects"))
    return [r for r in roots if r.is_dir()]


def transcripts(agent: str, roots: list[Path], since: datetime) -> list[Path]:
    seen: set[Path] = set()
    out: list[Path] = []
    for root in roots:
        pdir = root / guard_conf.project_dir_name(str(CONF.workspace(agent) / "dashi-plugin-claude-code/plugin"))
        if not pdir.is_dir():
            continue
        for p in pdir.glob("*.jsonl"):
            real = p.resolve()
            if real in seen or not real.is_file():
                continue
            seen.add(real)
            if real.stat().st_mtime >= since.timestamp():
                out.append(real)
    return sorted(out, key=lambda p: p.stat().st_mtime)


def _text_blocks(content: object) -> list[str]:
    if isinstance(content, str):
        return [content]
    if isinstance(content, list):
        return [b.get("text") or "" for b in content if isinstance(b, dict) and b.get("type") == "text"]
    return []


def _parse_ts(value: str) -> datetime | None:
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except (ValueError, AttributeError):
        return None


def inbound_body(raw: str) -> str:
    """Message text: media tags replaced by a voice transcript or caption, if any."""
    def media(m: re.Match) -> str:
        attrs = dict(ATTR_RE.findall(m.group(1)))
        return attrs.get("transcript") or attrs.get("caption") or ""
    return re.sub(r"\s+", " ", MEDIA_RE.sub(media, raw)).strip()


def parse_owner_messages(lines: list[str], since: datetime, until: datetime,
                         people: dict[str, str] | None = None) -> list[Candidate]:
    """Telegram messages of the owner and of the tracked people in [since, until) with the agent reply sent right before each."""
    people = people or {OWNER_ID: OWNER_NAME}
    out: list[Candidate] = []
    last_reply = ""
    for line in lines:
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if not isinstance(o, dict) or o.get("isSidechain"):
            continue
        content = (o.get("message") or {}).get("content")
        if o.get("type") == "assistant" and isinstance(content, list):
            for b in content:
                if (isinstance(b, dict) and b.get("type") == "tool_use"
                        and str(b.get("name", "")).endswith(REPLY_SUFFIX)):
                    last_reply = str((b.get("input") or {}).get("text") or "")
            continue
        if o.get("type") != "user":
            continue
        for text in _text_blocks(content):
            for m in CHANNEL_RE.finditer(text):
                attrs = dict(ATTR_RE.findall(m.group(1)))
                if attrs.get("source") != "telegram" or attrs.get("user_id") not in people:
                    continue
                ts = _parse_ts(attrs.get("ts", "")) or _parse_ts(str(o.get("timestamp", "")))
                if ts is None or not (since <= ts < until):
                    continue
                body = inbound_body(m.group(2))
                if not body:
                    continue
                out.append(Candidate(attrs.get("message_id", ""), ts.isoformat(), body, last_reply,
                                     people[attrs["user_id"]]))
    return out


def collect(agent: str, roots: list[Path], since: datetime, until: datetime) -> list[Candidate]:
    by_id: dict[str, Candidate] = {}
    people = tracked_people(agent)
    for path in transcripts(agent, roots, since):
        with path.open(encoding="utf-8", errors="replace") as fh:
            for c in parse_owner_messages(fh, since, until, people):
                by_id.setdefault(c.msg_id or f"{c.ts}", c)
    return sorted(by_id.values(), key=lambda c: c.ts)


def is_candidate(text: str) -> bool:
    if text.startswith("[Inter-agent") or len(text) < 3:
        return False
    return bool(CORRECTION_RE.search(text))


def is_teaching_candidate(c: Candidate) -> bool:
    """A tracked person (not the operator) who looks to be explaining how things work. Fail-open: no match."""
    if c.who == OWNER_NAME or c.text.startswith("[Inter-agent") or len(c.text) < 8:
        return False
    try:
        import people_core
        return bool(people_core.is_teaching_broad(c.text))
    except ImportError:
        return False


def select(cands: list[Candidate], done_ids: set[str], cap: int = CAP) -> list[Candidate]:
    picked = [c for c in cands if c.msg_id not in done_ids and (is_candidate(c.text) or is_teaching_candidate(c))]
    return picked[-cap:]


def redact(text: str) -> str:
    for rx in SECRET_RES[:3]:
        text = rx.sub("[скрыто]", text)
    return SECRET_RES[3].sub(r"\1\2[скрыто]", text)


# --------------------------------------------------------------------------- playbook

META_RE = re.compile(r"<!-- dr (.*?) -->")
TITLE_RE = re.compile(r"^### \d{4}-\d{2}-\d{2} \| day-review \| (.*)$")


def learnings_path(agent: str) -> Path:
    return LAB / agent / ".claude/core/LEARNINGS.md"


def parse_items(text: str) -> list[Item]:
    items: list[Item] = []
    lines = text.splitlines()
    for i, line in enumerate(lines):
        m = META_RE.search(line)
        if not m:
            continue
        attrs = dict(kv.split("=", 1) for kv in m.group(1).split() if "=" in kv)
        rule = ""
        for back in range(i - 1, max(i - 4, -1), -1):
            t = TITLE_RE.match(lines[back])
            if t:
                rule = t.group(1).strip()
                break
        msgs = [x for x in attrs.get("msgs", "").split(",") if x]
        try:
            rep = int(attrs.get("repeats", "0"))
        except ValueError:
            rep = 0
        items.append(Item(attrs.get("id", ""), rule, line, rep, msgs))
    return items


def rules_digest(agent: str, learnings: str) -> str:
    """What the model needs for dedupe: day-review items, LEARNINGS tail, rules.md headings and bold lines."""
    parts = [f"{it.id}: {it.rule}" for it in parse_items(learnings)]
    parts.append(learnings[-5000:])
    rules = LAB / agent / ".claude/core/rules.md"
    try:
        for line in rules.read_text(encoding="utf-8").splitlines():
            if line.startswith("#") or line.lstrip("- ").startswith("**"):
                parts.append(line[:200])
    except OSError:
        pass
    return "\n".join(parts)[-DIGEST_CAP:]


def _norm(s: str) -> str:
    return re.sub(r"[^\w ]+", " ", s.lower()).strip()


def plan(lessons: list[dict], items: list[Item], done_ids: set[str]) -> list[tuple[str, dict, Item | None]]:
    """Deltas: ("add", lesson, None) | ("merge", lesson, item) | ("skip", lesson, None)."""
    by_id = {it.id: it for it in items}
    known_msgs = {m for it in items for m in it.msgs} | done_ids
    out: list[tuple[str, dict, Item | None]] = []
    fresh: list[dict] = []
    for les in lessons[:MAX_LESSONS]:
        ids = [str(x) for x in les.get("msg_ids") or [] if str(x)]
        les["msg_ids"] = ids
        if ids and all(i in known_msgs for i in ids):
            out.append(("skip", les, None))
            continue
        dup = les.get("duplicate_of")
        if dup == "existing":
            out.append(("skip", les, None))
            continue
        target = by_id.get(str(dup)) if dup else None
        if target is None:
            rule = _norm(les.get("rule", ""))
            best = max(items, key=lambda it: difflib.SequenceMatcher(None, rule, _norm(it.rule)).ratio(),
                       default=None)
            if best and difflib.SequenceMatcher(None, rule, _norm(best.rule)).ratio() >= SIMILAR:
                target = best
        if target is None:
            prev = next((f for f in fresh if difflib.SequenceMatcher(
                None, _norm(les.get("rule", "")), _norm(f.get("rule", ""))).ratio() >= SIMILAR), None)
            if prev is not None:
                prev["msg_ids"] = list(dict.fromkeys(prev["msg_ids"] + ids))
                out.append(("skip", les, None))
                continue
            fresh.append(les)
            out.append(("add", les, None))
        else:
            out.append(("merge", les, target))
    return out


def _one_line(s: object, cap: int) -> str:
    return redact(re.sub(r"\s+", " ", str(s or "")).strip())[:cap]


def render(les: dict, item_id: str, day: str) -> str:
    msgs = ",".join(les["msg_ids"])
    return (
        f"\n### {day} | day-review | {_one_line(les.get('rule'), 300)}\n"
        f"<!-- dr id={item_id} helped=0 harmed=0 repeats=0 protected=1 msgs={msgs} -->\n"
        f"- {les.get('who') or OWNER_NAME} (msg {msgs.replace(',', ', ')}): «{_one_line(les.get('quote'), 160)}»\n"
        f"- Why: {_one_line(les.get('why'), 260)}\n"
        f"- How to apply: {_one_line(les.get('how'), 300)}\n"
    )


def apply_deltas(text: str, deltas: list[tuple[str, dict, Item | None]], day: str) -> tuple[str, list[dict], list[dict]]:
    """Return new file text, added and merged lessons. Existing text is only touched on a meta line."""
    added: list[dict] = []
    merged: list[dict] = []
    stamp = day.replace("-", "")
    used = {it.id for it in parse_items(text)}
    n = 1
    tail = ""
    for op, les, item in deltas:
        if op == "merge" and item is not None:
            msgs = list(dict.fromkeys(item.msgs + les["msg_ids"]))
            new_meta = re.sub(r"repeats=\d+", f"repeats={item.repeats + 1}", item.meta_line)
            new_meta = re.sub(r"msgs=[^ ]*", f"msgs={','.join(msgs)}", new_meta)
            text = text.replace(item.meta_line, new_meta, 1)
            item.meta_line, item.repeats, item.msgs = new_meta, item.repeats + 1, msgs
            merged.append({**les, "id": item.id, "repeats": item.repeats})
        elif op == "add":
            while f"DR-{stamp}-{n:02d}" in used:
                n += 1
            item_id = f"DR-{stamp}-{n:02d}"
            used.add(item_id)
            tail += render(les, item_id, day)
            added.append({**les, "id": item_id})
    if tail:
        if not text.strip():
            text = "# LEARNINGS.md\n\nCorrections from the owner and tracked people. Day-review items are written nightly by day_review.py.\n"
        text = text.rstrip("\n") + "\n" + tail
    return text, added, merged


# --------------------------------------------------------------------------- knowledge

KNOWLEDGE_SECTION = "## Из обучения (day-review)"


def knowledge_path(agent: str) -> Path:
    return LAB / agent / ".claude/core/KNOWLEDGE.md"


def add_knowledge(text: str, items: list[dict], day: str) -> tuple[str, list[dict]]:
    """Append teaching lines to the day-review section of KNOWLEDGE.md. A msg id already named in the file is skipped."""
    present = set(re.findall(r"(?<!\d)\d{3,7}(?!\d)", text))
    added: list[dict] = []
    lines: list[str] = []
    stamp = datetime.strptime(day, "%Y-%m-%d").strftime("%d.%m")
    for les in items:
        ids = [str(i) for i in les.get("msg_ids") or []]
        if ids and all(i in present for i in ids):
            continue
        lines.append(f"- {stamp} {les.get('who') or OWNER_NAME} (msg {', '.join(ids)}): {_one_line(les.get('rule'), 400)}")
        present.update(ids)
        added.append(les)
    if not lines:
        return text, []
    body = text.rstrip("\n")
    m = re.search(rf"^{re.escape(KNOWLEDGE_SECTION)}[^\n]*\n", body + "\n", re.M)
    if not m:
        return body + f"\n\n{KNOWLEDGE_SECTION}\n" + "\n".join(lines) + "\n", added
    nxt = re.search(r"^## ", (body + "\n")[m.end():], re.M)
    end = m.end() + nxt.start() if nxt else len(body) + 1
    head, tail = (body + "\n")[:end].rstrip("\n"), (body + "\n")[end:]
    return head + "\n" + "\n".join(lines) + "\n" + (("\n" + tail) if tail else ""), added


# --------------------------------------------------------------------------- model

def build_prompt(agent: str, cands: list[Candidate], digest: str) -> str:
    rows = []
    for c in cands:
        msk = (_parse_ts(c.ts) or datetime.now(timezone.utc)).astimezone(LOCAL_TZ).strftime("%d.%m %H:%M")
        prev = _one_line(c.prev_reply, REPLY_CAP)
        rows.append(f"--- msg {c.msg_id} ({msk} local)\nagent said before: {prev or '-'}\n"
                    f"{c.who.upper()}: {_one_line(c.text, TEXT_CAP)}")
    return (f"AGENT: {agent}\n\nEXISTING RULES (for duplicate_of):\n{digest}\n\n"
            f"CANDIDATE MESSAGES:\n" + "\n".join(rows))


def call_claude(prompt: str, timeout: int = MODEL_TIMEOUT) -> str:
    """One isolated claude -p run: no tools, no MCP, no settings (so no hooks), no session file."""
    cwd = STATE_DIR / "cwd"
    cwd.mkdir(parents=True, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC"))}
    env.update({"HOME": str(HOME), "PATH": f"{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin"})
    if CLAUDE_CONFIG:
        env["CLAUDE_CONFIG_DIR"] = CLAUDE_CONFIG
    args = [CLAUDE_BIN, "-p", "--model", MODEL, "--system-prompt", SYSTEM_PROMPT, "--tools", "",
            "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
            "--output-format", "text"]
    with tempfile.TemporaryFile() as fin:
        fin.write(prompt.encode("utf-8"))
        fin.seek(0)
        proc = subprocess.Popen(args, stdin=fin, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                cwd=cwd, env=env, start_new_session=True)
        try:
            out, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise RuntimeError(f"model timeout {timeout}s") from None
    if proc.returncode != 0:
        raise RuntimeError(f"model exit {proc.returncode}")
    return out.decode("utf-8", errors="replace")


def parse_model(out: str) -> list[dict]:
    m = re.search(r"\{.*\}", out, re.S)
    if not m:
        raise ValueError("no JSON in model answer")
    data = json.loads(m.group(0))
    lessons = data.get("lessons") if isinstance(data, dict) else None
    if not isinstance(lessons, list):
        raise ValueError("no lessons list")
    good = [x for x in lessons if isinstance(x, dict) and x.get("rule") and x.get("msg_ids")]
    return good


# --------------------------------------------------------------------------- run

def load_state(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp-day-review")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def review_agent(agent: str, since: datetime, until: datetime, day: str, apply: bool,
                 done_ids: set[str], model: Callable[[str], str], roots: list[Path],
                 lpath: Path | None = None) -> AgentResult:
    res = AgentResult(agent)
    cands = select(collect(agent, roots, since, until), done_ids)
    res.candidates = len(cands)
    if not cands:
        return res
    lpath = lpath or learnings_path(agent)
    try:
        text = lpath.read_text(encoding="utf-8")
    except FileNotFoundError:
        text = ""
    try:
        lessons = parse_model(model(build_prompt(agent, cands, rules_digest(agent, text))))
    except (RuntimeError, ValueError, OSError) as exc:
        res.error = f"{type(exc).__name__}: {exc}"
        log.warning("%s: model failed, nothing written: %s", agent, res.error)
        return res
    who_by_id = {c.msg_id: c.who for c in cands}
    for les in lessons:
        les["who"] = next((who_by_id[str(i)] for i in les.get("msg_ids") or [] if str(i) in who_by_id), OWNER_NAME)
    teach = [les for les in lessons if les.get("kind") == "teaching" and les["who"] != OWNER_NAME]
    lessons = [les for les in lessons if les not in teach]
    deltas = plan(lessons, parse_items(text), done_ids)
    res.skipped = [les for op, les, _ in deltas if op == "skip"]
    new_text, res.added, res.merged = apply_deltas(text, deltas, day)
    kpath = knowledge_path(agent)
    ktext = kpath.read_text(encoding="utf-8") if kpath.is_file() else ""
    if teach:
        if kpath.is_file():
            new_ktext, res.teaching = add_knowledge(ktext, teach, day)
        else:
            res.knowledge_missing, res.teaching, new_ktext = True, list(teach), ktext
    retry = {str(i) for les in teach for i in les.get("msg_ids") or []} if res.knowledge_missing else set()
    if apply:
        if new_text != text:
            if text:
                bak = lpath.with_name(lpath.name + ".bak-day-review")
                write_atomic(bak, text)
            write_atomic(lpath, new_text)
        if teach and kpath.is_file() and new_ktext != ktext:
            write_atomic(kpath.with_name(kpath.name + ".bak-day-review"), ktext)
            write_atomic(kpath, new_ktext)
        done_ids.update(c.msg_id for c in cands if c.msg_id not in retry)
    return res


def summary(day: str, results: list[AgentResult], apply: bool) -> str:
    out = [f"# Day review {day} ({'apply' if apply else 'dry run'})", ""]
    for r in results:
        if not r.candidates and not r.error:
            continue
        head = (f"## {r.agent}: candidates {r.candidates}, added {len(r.added)}, merged {len(r.merged)}, "
                f"skipped {len(r.skipped)}, teaching {len(r.teaching)}")
        out.append(head + (f", FAIL {r.error}" if r.error else ""))
        for les in r.added:
            out.append(f"- ADD {les['id']} (msg {','.join(les['msg_ids'])}): {_one_line(les.get('rule'), 220)}")
            out.append(f"  quote: «{_one_line(les.get('quote'), 160)}»; how: {_one_line(les.get('how'), 220)}")
        for les in r.merged:
            out.append(f"- MERGE into {les['id']} repeats={les['repeats']} (msg {','.join(les['msg_ids'])}): {_one_line(les.get('rule'), 160)}")
        for les in r.teaching:
            out.append(f"- TEACH -> KNOWLEDGE.md (msg {','.join(les['msg_ids'])}, {les.get('who')}): {_one_line(les.get('rule'), 220)}")
        if r.knowledge_missing:
            out.append("  core/KNOWLEDGE.md does not exist: teaching NOT written, retried next night "
                       "(the agent creates the file)")
        for les in r.skipped:
            out.append(f"- skip dup={les.get('duplicate_of')} (msg {','.join(les.get('msg_ids') or [])}): {_one_line(les.get('rule'), 160)}")
        out.append("")
    heavy = [f"{r.agent} {learnings_path(r.agent).stat().st_size // 1024} KB" for r in results
             if learnings_path(r.agent).is_file() and learnings_path(r.agent).stat().st_size > LEARNINGS_WARN]
    if heavy:
        out.append(f"LEARNINGS over {LEARNINGS_WARN // 1024} KB (owner archives old entries): {', '.join(heavy)}")
    quiet = [r.agent for r in results if not r.candidates and not r.error]
    if quiet:
        out.append(f"No candidates: {', '.join(quiet)}")
    return "\n".join(out) + "\n"


def run(agents: list[str], now: datetime, hours: float, apply: bool,
        model: Callable[[str], str] = call_claude, state_dir: Path = STATE_DIR,
        roots: list[Path] | None = None, workers: int = 3) -> tuple[list[AgentResult], str]:
    since, until = now - timedelta(hours=hours), now
    day = (since + (until - since) / 2).astimezone(LOCAL_TZ).strftime("%Y-%m-%d")  # the day reviewed, not the run date
    roots = project_roots() if roots is None else roots
    state = load_state(state_dir / "state.json")
    done: dict[str, list[str]] = state.get("done") if isinstance(state.get("done"), dict) else {}
    done_sets = {a: set(done.get(a, [])) for a in agents}
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futs = {a: pool.submit(review_agent, a, since, until, day, apply, done_sets[a], model, roots)
                for a in agents}
        results = []
        for a, f in futs.items():
            try:
                results.append(f.result())
            except Exception as exc:  # one broken agent must not hide the others
                log.exception("%s: crashed", a)
                results.append(AgentResult(a, error=f"crash {type(exc).__name__}: {exc}"))
    text = summary(day, results, apply)
    if apply:
        for r in results:
            if r.added or r.merged:
                write_atomic(state_dir / "latest" / f"{r.agent}.json", json.dumps(
                    {"date": day, "written": now.isoformat(),
                     "lessons": [{"id": x["id"], "rule": _one_line(x.get("rule"), 220),
                                  "how": _one_line(x.get("how"), 300), "msg_ids": x["msg_ids"],
                                  "op": "merge" if x in r.merged else "add"} for x in r.added + r.merged]},
                    ensure_ascii=False, indent=1))
        for a in agents:
            done[a] = sorted(done_sets[a], key=lambda s: int(s) if s.isdigit() else 0)[-800:]
        write_atomic(state_dir / "state.json", json.dumps({"done": done, "last_run": now.isoformat()},
                                                          ensure_ascii=False, indent=1))
    return results, text


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--apply", action="store_true", help="write LEARNINGS, state, hook data, summary")
    ap.add_argument("--hours", type=float, default=24.0, help="window length back from now")
    ap.add_argument("--now", help="ISO time to end the window at (testing/backfill)")
    ap.add_argument("--auto", action="store_true", help="cron mode: once a day, in the 03:xx hour of the owner's clock")
    ap.add_argument("agents", nargs="*", default=list(DEFAULT_AGENTS))
    try:
        ns = ap.parse_args(argv)
    except SystemExit:
        return 2
    logging.basicConfig(level=logging.INFO, format="%(asctime)s day-review %(message)s", stream=sys.stderr)
    if STOP_FILE.exists():
        print(f"day-review: STOP ({STOP_FILE}), skipped")
        return 0
    marker = STATE_DIR / "auto-last-day"
    if ns.auto:
        local = datetime.now(timezone.utc).astimezone(LOCAL_TZ)
        if local.hour != 3 or (marker.exists() and marker.read_text(encoding="utf-8").strip() == local.strftime("%Y-%m-%d")):
            return 0
        ns.apply = True
    now = _parse_ts(ns.now) if ns.now else datetime.now(timezone.utc)
    if now is None:
        return 2
    t0 = time.monotonic()
    results, text = run([a for a in ns.agents if re.fullmatch(r"[\w-]+", a)], now, ns.hours, ns.apply)
    if ns.apply:
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        day = (now - timedelta(hours=ns.hours / 2)).astimezone(LOCAL_TZ).strftime("%Y-%m-%d")
        write_atomic(LOG_DIR / f"{day}.md", text)
    else:
        sys.stdout.write(text)
    if ns.auto:
        write_atomic(marker, datetime.now(timezone.utc).astimezone(LOCAL_TZ).strftime("%Y-%m-%d"))
    failed = [r for r in results if r.error]
    added = sum(len(r.added) for r in results)
    merged = sum(len(r.merged) for r in results)
    print(f"day-review: {'apply' if ns.apply else 'dry'} added={added} merged={merged} "
          f"failed={','.join(r.agent for r in failed) or '-'} {int(time.monotonic() - t0)}s")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
