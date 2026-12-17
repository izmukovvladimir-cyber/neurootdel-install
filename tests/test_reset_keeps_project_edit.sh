#!/usr/bin/env bash
# #2068 stages 3-4 demonstration: after a session reset the project is kept AND an edit made before the reset
# is there for the new session. Runs the repo's lib/agents-reset.sh --night (the nightly reset of every channel
# agent) in a temp sandbox with the REAL lib/agent-handoff-flush.py and lib/guard_conf.py. Only the sensors
# (hold, live turn, context size, background job) and the restart itself (send_reset = systemctl restart) are
# stubs: SIMULATION, no systemd, no Claude, no network. The stub restart records the reset and what a fresh
# session would load from disk at that moment.
# Run: bash tests/test_reset_keeps_project_edit.sh
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
PASS=0; FAIL=0
check() { local d="$1"; shift; if "$@"; then PASS=$((PASS + 1)); echo "ok   $d"; else FAIL=$((FAIL + 1)); echo "FAIL $d" >&2; fi; }
S="$(mktemp -d)"
trap 'rm -rf "${S:?}"' EXIT
H="$S/home"; L="$S/lib"
mkdir -p "$L" "$S/fakebin"
cp "$REPO/lib/agent-handoff-flush.py" "$REPO/lib/guard_conf.py" "$L/"
printf "print('w')\n" > "$L/include_weight.py"
cat > "$L/guard.conf" <<EOF
AGENT_HOME="$H"
CHANNEL_AGENTS="jarvis coder"
OWNER_TIMEZONE="UTC"
EOF
export NEUROOTDEL_GUARD_CONF="$L/guard.conf"

# the reset script under test, with the sensors and the restart stubbed right before its main part
STUBS='on_hold() { return 1; }
has_active_tasks() { return 1; }
pane_busy() { return 1; }
running_job() { echo NONE; }
agent_context_size() { printf "1000\t/tmp/%s.jsonl\n" "$1"; }
newest_turn_ts() { echo 1000; }
sleep() { :; }
send_reset() {   # the restart: record it and what a fresh session of this agent reads from disk now
    local ws="$AGENT_HOME/.claude-lab/$1/.claude"
    echo "$1" >> "$SANDBOX/resets"
    mkdir -p "$SANDBOX/new-session-$1"
    cp "$ws/CLAUDE.md" "$ws/core/hot/handoff.md" "$SANDBOX/new-session-$1/" 2>/dev/null || true
    cp "$ws/core/archive/last-actions.md" "$SANDBOX/new-session-$1/" 2>/dev/null || true
    cp "$AGENT_HOME/projects/site/index.html" "$SANDBOX/new-session-$1/index.html" 2>/dev/null || true
    return 0
}'
python3 - "$REPO/lib/agents-reset.sh" "$L/agents-reset.sh" "$S" "$STUBS" <<'PY'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
anchor = 'log "=== agents-reset start ==="'
assert anchor in src, "anchor moved"
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(anchor, f"SANDBOX={sys.argv[3]}\n{sys.argv[4]}\n{anchor}", 1))
PY

# the workspace: two channel agents, the owner's project, the jarvis session journal
for a in jarvis coder; do
    mkdir -p "$H/.claude-lab/$a/.claude/core/hot"
    printf '# %s\n@core/hot/handoff.md\n' "$a" > "$H/.claude-lab/$a/.claude/CLAUDE.md"
    printf '# handoff %s\n- открыто: дописать раздел «Цены»\n' "$a" > "$H/.claude-lab/$a/.claude/core/hot/handoff.md"
done
mkdir -p "$H/projects/site/css"
printf '<h1>Студия</h1>\n<p>Цены: по запросу</p>\n' > "$H/projects/site/index.html"
printf 'body{margin:0}\n' > "$H/projects/site/css/main.css"
ws_sum() { ( cd "$H/projects" && find . -type f -exec sha256sum {} + | LC_ALL=C sort | sha256sum | cut -c1-16 ); }
P0="$(ws_sum)"

# the edit before the reset: the agent rewrites the price line (its Edit lands in its session journal)
sed -i 's|<p>Цены: по запросу</p>|<p>Цены: от 5000 ₽ (правка до сброса)</p>|' "$H/projects/site/index.html"
P1="$(ws_sum)"
E1="$(sha256sum "$H/projects/site/index.html" | cut -c1-16)"
JD="$H/.claude/projects/$(printf '%s' "$H/.claude-lab/jarvis/.claude" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$JD"
NOWZ="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
python3 - "$JD/session-1.jsonl" "$NOWZ" "$H/projects/site/index.html" <<'PY'
import json, sys
line = {"type": "assistant", "timestamp": sys.argv[2], "message": {"content": [
    {"type": "tool_use", "name": "Edit", "input": {"file_path": sys.argv[3], "old_string": "по запросу", "new_string": "от 5000 ₽"}}]}}
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(line, ensure_ascii=False) + "\n")
PY
# coder has a session journal too (no key actions in it): without one the flush refuses and the reset skips it
mkdir -p "$H/.claude/projects/$(printf '%s' "$H/.claude-lab/coder/.claude" | sed 's/[^A-Za-z0-9]/-/g')"
check "setup: the edit changed the project before the reset" test "$P1" != "$P0"

rc=0; out="$(PATH="$S/fakebin:/usr/local/bin:/usr/bin:/bin" bash "$L/agents-reset.sh" --night 2>&1)" || rc=$?
echo "--- agents-reset.sh --night rc=$rc"
LOG="$H/.claude-lab/shared/state/agents-reset/agents-reset.log"
sed -n '1,40p' "$LOG" 2>/dev/null | sed 's/^/LOG /'
check "reset: rc 0" test "$rc" = 0
check "reset: both channel agents were reset (new sessions)" bash -c "[[ \$(sort '$S/resets' | tr '\n' ' ') == 'coder jarvis ' ]]"
check "reset: flush ran before the reset (log says flushed, no skipped: flush failed)" \
    bash -c "grep -q 'handoff-flush' '$LOG' && ! grep -q 'flush failed' '$LOG'"
P2="$(ws_sum)"
check "project kept: the whole project tree is byte-identical to the state right after the edit" test "$P2" = "$P1"
check "project kept: css untouched" bash -c "[[ \$(cat '$H/projects/site/css/main.css') == 'body{margin:0}' ]]"
check "edit applied: index.html after the reset carries the edit" grep -q 'от 5000 ₽ (правка до сброса)' "$H/projects/site/index.html"
check "edit applied: index.html sha equals the edited one" test "$(sha256sum "$H/projects/site/index.html" | cut -c1-16)" = "$E1"
NS="$S/new-session-jarvis"
check "new session reads the edited project file (taken at the restart)" grep -q 'от 5000 ₽' "$NS/index.html"
check "new session's handoff keeps the hand-written open item" grep -q 'дописать раздел «Цены»' "$NS/handoff.md"
check "new session's handoff points at the last-actions archive" grep -q 'core/archive/last-actions.md' "$NS/handoff.md"
check "new session's last actions name the edit made before the reset" grep -q 'Edit projects/site/index.html' "$NS/last-actions.md"
check "new session: CLAUDE.md still @includes the handoff" grep -q '^@core/hot/handoff.md' "$NS/CLAUDE.md"
echo "EVIDENCE reset project_sum before_edit=$P0 after_edit=$P1 after_reset=$P2 index_sha=$E1"
echo "EVIDENCE reset last-actions: $(grep -m1 'Edit projects/site/index.html' "$NS/last-actions.md" || echo none)"
printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
