#!/usr/bin/env bash
# channel-start.sh <session> <command...> -- installed by the installer as
# /usr/local/lib/<agent user>/channel-start.sh, ExecStart of channel-<agent>.
#
# The plugin checks getMe against TELEGRAM_EXPECTED_BOT_ID and, when it is not
# set, against a hard-coded upstream bot id -> "bot_id mismatch" for every
# student bot; an empty value fails its schema. The id is the token prefix,
# so derive it here at every start: a token written by hand into channel.env
# just works, and a bot change never leaves a stale id behind.
set -euo pipefail

session="${1:?session name}"
shift

token="${TELEGRAM_BOT_TOKEN:-}"
if [[ "$token" =~ ^([0-9]+): ]]; then
    export TELEGRAM_EXPECTED_BOT_ID="${BASH_REMATCH[1]}"
else
    # No usable token: the plugin exits on its own; never pass an empty id.
    unset TELEGRAM_EXPECTED_BOT_ID
fi

# Claude token login (#2068): the unit names the role's closed env file; it is checked and read HERE, as the role,
# with the same rules as the installer's check (no symlink, regular file of this uid, mode 600 or stricter, dir not
# group/world-writable and owned by this uid or root). A file that fails is ignored with one line in the journal;
# the value is never printed.
if [[ -n "${NEUROOTDEL_CLAUDE_TOKEN_FILE:-}" ]]; then
    read -r -d '' _tok_py <<'PYCHECK' || true
import os, re, stat, sys
path, uid = sys.argv[1], int(sys.argv[2])
try:
    ds = os.lstat(os.path.dirname(path))
    if not stat.S_ISDIR(ds.st_mode) or ds.st_uid not in (uid, 0) or ds.st_mode & 0o022:
        sys.exit(1)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
except OSError:
    sys.exit(1)
with os.fdopen(fd, "rb") as fh:
    st = os.fstat(fh.fileno())
    if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_mode & 0o177 or st.st_size > (1 << 16):
        sys.exit(1)
    data = fh.read(1 << 16)
try:
    text = data.decode("utf-8")
except UnicodeDecodeError:
    sys.exit(1)
val = None
for line in text.splitlines():
    m = re.match(r"\s*CLAUDE_CODE_OAUTH_TOKEN\s*=(.*)$", line)
    if m:
        val = m.group(1).strip()
if val and len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
    val = val[1:-1]
if val is None or not re.fullmatch(r"\S+", val):
    sys.exit(1)
sys.stdout.write(val)
PYCHECK
    if _oauth=$(python3 -I -c "$_tok_py" "$NEUROOTDEL_CLAUDE_TOKEN_FILE" "$(id -u)") && [[ -n "$_oauth" ]]; then
        export CLAUDE_CODE_OAUTH_TOKEN="$_oauth"
    else
        echo "channel-start: the Claude token file failed its checks; starting without it" >&2
    fi
    unset _oauth _tok_py NEUROOTDEL_CLAUDE_TOKEN_FILE
fi

# Dedicated tmux server per agent, and ExecStart runs only while the unit is
# not active: any server still on this socket is a leftover, and it would give
# the new session its OLD environment (old token, old id). Start clean.
# kill-server returns before the old server is gone; wait (max ~5 s) until
# it stops answering, or new-session may still land in the dying one.
if tmux -L "$session" kill-server >/dev/null 2>&1; then
    for _ in $(seq 1 50); do
        tmux -L "$session" list-sessions >/dev/null 2>&1 || break
        sleep 0.1
    done
fi
exec tmux -L "$session" new-session -d -s "$session" "$@"
