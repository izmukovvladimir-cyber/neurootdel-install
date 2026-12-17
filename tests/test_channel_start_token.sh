#!/usr/bin/env bash
# #2068 Codex token r1 HIGH: the token file is read by channel-start.sh AS the role, never by systemd as root.
# A fake tmux records whether CLAUDE_CODE_OAUTH_TOKEN reached the session; nothing real is started.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
start="$here/../templates/channel-start.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "ok   $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
mkdir -p "$tmp/bin" "$tmp/home/.secrets"; chmod 700 "$tmp/home/.secrets"
cat > "$tmp/bin/tmux" <<'T'
#!/usr/bin/env bash
case "$*" in *new-session*) if [[ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]]; then echo "token:${#CLAUDE_CODE_OAUTH_TOKEN}"; else echo notoken; fi > "$TMUX_OUT";; esac
exit 1
T
chmod +x "$tmp/bin/tmux"
run() { # run <token file> -> prints what the fake tmux saw; stderr to $tmp/err
    TMUX_OUT="$tmp/out" PATH="$tmp/bin:/usr/bin:/bin" NEUROOTDEL_CLAUDE_TOKEN_FILE="$1" \
        bash "$start" s1 true 2>"$tmp/err" >/dev/null; cat "$tmp/out"; }
f="$tmp/home/.secrets/claude-oauth.env"
printf 'CLAUDE_CODE_OAUTH_TOKEN="sk-ant-oat01-TESTONLY1234567890"\n' > "$f"; chmod 600 "$f"
[[ "$(run "$f")" == token:31 ]] && ok "valid file: token reaches the session" || bad "valid file: $(cat "$tmp/out")"
grep -q TESTONLY "$tmp/err" && bad "value printed to stderr" || ok "value never printed"
chmod 640 "$f"; [[ "$(run "$f")" == notoken ]] && ok "group-readable file ignored" || bad "group-readable accepted"
grep -q "failed its checks" "$tmp/err" && ok "refusal logged" || bad "refusal not logged"
chmod 600 "$f"
printf 'CLAUDE_CODE_OAUTH_TOKEN=x\n' > "$tmp/other.env"; chmod 600 "$tmp/other.env"
mv "$f" "$f.real"; ln -s "$tmp/other.env" "$f"
[[ "$(run "$f")" == notoken ]] && ok "symlinked token file refused" || bad "symlink followed"
rm "$f"; mv "$f.real" "$f"
chmod 777 "$tmp/home/.secrets"; [[ "$(run "$f")" == notoken ]] && ok "world-writable dir refused" || bad "world-writable dir accepted"
chmod 700 "$tmp/home/.secrets"
[[ "$(run "$tmp/home/.secrets/missing.env")" == notoken ]] && ok "missing file: starts without token" || bad "missing file"
[[ "$(TMUX_OUT="$tmp/out" PATH="$tmp/bin:/usr/bin:/bin" bash "$start" s1 true 2>/dev/null >/dev/null; cat "$tmp/out")" == notoken ]] \
    && ok "no variable: unchanged behaviour" || bad "no variable"
echo "PASS=$pass FAIL=$fail"; [[ $fail -eq 0 ]]
