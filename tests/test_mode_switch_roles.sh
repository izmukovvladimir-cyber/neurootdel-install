#!/usr/bin/env bash
# #2068 stages 3-4: the TEAM engine switch from chat (reviewer decision: one `mode <gpt|claude>` moves every
# enabled role together: main agent, Coder, Richard, Auditor and, since TEAM = 5 agents, the Lead (Руководитель); no
# per-role targets).
# Roles and their engine units (lib/agent-mode-switch.sh CLAUDE_UNIT / GPT_UNIT):
#   jarvis  channel-jarvis <-> hermes-gpt      coder   channel-coder  <-> hermes-coder
#   richard claude-richard <-> hermes-richard  auditor claude-auditor <-> hermes-auditor
#   lead    claude-lead    <-> hermes-lead
# Shown here:
#   T1 per role: `mode status` before / after shows engine + the model each unit is configured with;
#      `mode gpt from=<role>` and `mode claude from=<role>` (asked from every role's chat) move ALL roles;
#      the project dir and the last edit (made in GPT mode) survive both switches;
#   T2 one role fails (start / stop, both directions) -> every role already switched is rolled back, rc 5,
#      the failing role is named;
#   T3 preflight refusals, nothing changed: a role without one of its engines (rc 4, both directions), a role with
#      both engines enabled (rc 5), a target engine of another role already running (rc 5);
#   T4 a role installed but not enabled is reported and never touched;
#   T5 a rollback that cannot finish for one role: rc 6, marker stays, `resolved` checks the whole team;
#   T6 per-role targets (`mode gpt coder`) stay refused by the request grammar;
#   T7 Codex team r1: is-enabled error (H1), a role on the target not running / dying / old engine re-enabled (H2),
#      lost role list for `resolved` (H3), a missing second engine of the main agent / on "already" (M1), drop-in
#      resets of ExecStart / EnvironmentFile / Environment in status (M2), a stale mode file in status (M3);
#   T8 Codex team r2: an unconfirmed state of the old engine before success (H2), a truncated / duplicated role
#      list for `resolved` (H3), an empty CLAUDE_MODEL override (M2), the status header vs a stale mode file (M3),
#      a GPT-only server: `mode gpt` rc 0 "already", `mode claude` rc 4.
# Reuses the sandbox of tests/test_mode_switch.sh (setup/put_receipt/... taken from it verbatim): fake systemctl
# with state, temp root, throwaway receipt key. SIMULATION: no root, no systemd, no network, no real engines.
# Run: bash tests/test_mode_switch_roles.sh
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
PASS=0; FAIL=0
check() { local d="$1"; shift; if "$@"; then PASS=$((PASS + 1)); echo "ok   $d"; else FAIL=$((FAIL + 1)); echo "FAIL $d" >&2; fi; }
U="$(id -un)"
KEYS="$(mktemp -d)"
trap 'rm -rf "${KEYS:?}"' EXIT
openssl genpkey -algorithm ed25519 -out "${KEYS}/receipt.key" 2>/dev/null
openssl pkey -in "${KEYS}/receipt.key" -pubout -out "${KEYS}/receipt.pub" 2>/dev/null
# the helpers of test_mode_switch.sh, from `setup() {` through `backups() {...}`
HELPERS="$(sed -n '/^setup() {/,/^backups() {/p' "${REPO}/tests/test_mode_switch.sh")"
[[ "$HELPERS" == *"put_receipt()"* && "$HELPERS" == *"backups() {"* ]] || { echo "helpers of test_mode_switch.sh moved" >&2; exit 1; }
eval "$HELPERS"

ROLES=(jarvis coder richard auditor lead)
declare -A CU=([jarvis]=channel-jarvis [coder]=channel-coder [richard]=claude-richard [auditor]=claude-auditor [lead]=claude-lead)
declare -A GU=([jarvis]=hermes-gpt [coder]=hermes-coder [richard]=hermes-richard [auditor]=hermes-auditor [lead]=hermes-lead)
# Test fixtures of the configured models. The Claude ones and gpt-6.1-sol are the installer's defaults
# (install.sh AGENT_MODEL_DEFAULT, DOCTOR_MODEL_DEFAULT, AUDITOR_MODEL_DEFAULT); the others are fixture ids, chosen
# different per role so the status line proves it read THAT role's config.
declare -A CM=([jarvis]=claude-opus-5-5 [coder]=claude-opus-5-5-coder-fixture [richard]=claude-sonnet-5-5 [auditor]=claude-auditor-fixture [lead]=claude-lead-fixture)
declare -A GM=([jarvis]=gpt-main-fixture [coder]=gpt-coder-fixture [richard]=gpt-richard-fixture [auditor]=gpt-6.1-sol [lead]=gpt-lead-fixture)
declare -A HH=([jarvis]=.hermes [coder]=.hermes-coder [richard]=.hermes-richard [auditor]=.hermes-auditor [lead]=.hermes-lead)

# team_install -- every role with both engines installed, the way the installer's templates render them
# (ExecStart --model for the channel units, EnvironmentFile CLAUDE_MODEL for Richard, HERMES_HOME/config.yaml
# model.default for Hermes); the Claude engines enabled + active (team in Claude mode).
team_install() {
    local r d="$R/etc/systemd/system"
    for r in "${ROLES[@]}"; do
        if [[ "$r" == richard ]]; then
            printf '[Service]\nEnvironmentFile=/opt/richard/.env\nExecStart=/opt/richard/venv/bin/python /opt/richard/launch/richard_launch.py\n' > "$d/${CU[$r]}.service"
        else
            printf '[Service]\nExecStart=/bin/bash /x/channel-start.sh %s claude --model %s --dangerously-skip-permissions\n' "${CU[$r]}" "${CM[$r]}" > "$d/${CU[$r]}.service"
        fi
        printf '[Service]\nExecStart="/x/hermes" "gateway" "run"\nEnvironment="HERMES_HOME=/home/agent/%s"\n' "${HH[$r]}" > "$d/${GU[$r]}.service"
        mkdir -p "$R/home/agent/${HH[$r]}"
        printf 'model:\n  default: %s\n  provider: openai-codex\ndisplay:\n  platforms: {}\n' "${GM[$r]}" > "$R/home/agent/${HH[$r]}/config.yaml"
        rm -f "$R/fake/enabled-${GU[$r]}" "$R/fake/active-${GU[$r]}"
        : > "$R/fake/enabled-${CU[$r]}"; : > "$R/fake/active-${CU[$r]}"
    done
    mkdir -p "$R/opt/richard"
    printf 'TELEGRAM_BOT_TOKEN=123:SECRET-TOKEN-NEVER-PRINTED\nCLAUDE_MODEL=%s\n' "${CM[richard]}" > "$R/opt/richard/.env"
    chmod 0600 "$R/opt/richard/.env"
}
# all_units -- E/A of every unit of every role
all_units() { local r u o=""; for r in "${ROLES[@]}"; do for u in "${CU[$r]}" "${GU[$r]}"; do o+="$u:$([[ -e "$R/fake/enabled-$u" ]] && echo E || echo -)$([[ -e "$R/fake/active-$u" ]] && echo A || echo -) "; done; done; echo "${o% }"; }
want() {   # want <claude|gpt> -- all_units when the whole team runs on that engine
    local r o=""
    for r in "${ROLES[@]}"; do
        if [[ "$1" == claude ]]; then o+="${CU[$r]}:EA ${GU[$r]}:-- "; else o+="${CU[$r]}:-- ${GU[$r]}:EA "; fi
    done
    echo "${o% }"
}
ALL_CLAUDE="$(want claude)"; ALL_GPT="$(want gpt)"
sw() { bash "$R/lib/agent-mode-switch.sh" "$@" 2>&1; }
swrc() { local rc=0; bash "$R/lib/agent-mode-switch.sh" "$@" >"$R/out" 2>&1 || rc=$?; echo "$rc"; }
st() { bash "$R/lib/agent-mode-switch.sh" status; }
# status_ok <engine> -- every role line of `status` says that engine, its unit and its configured model
status_ok() {
    local out r m u; out="$(st)"
    for r in "${ROLES[@]}"; do
        if [[ "$1" == claude ]]; then u="${CU[$r]}"; m="${CM[$r]}"; else u="${GU[$r]}"; m="${GM[$r]}"; fi
        grep -q -- "^role=$r engine=$1 unit=$u state=enabled/active model=$m " <<<"$out" || { echo "status: no line for $r/$1/$u/$m in: $out" >&2; return 1; }
    done
}
mutating_calls() { grep -cE '^(stop|start|enable|disable) ' "$R/fake/calls" 2>/dev/null || true; }
last_edit() { tail -n 1 "$R/home/agent/projects/site/index.html"; }

echo "engines of the switch (agent-mode-switch.sh):"
grep -E '^declare -A (CLAUDE|GPT)_UNIT=' "${REPO}/lib/agent-mode-switch.sh" || echo "    (no team table: main agent only)"

# ---------- T1: team switch from every role's chat, both directions ----------
for role in "${ROLES[@]}"; do
    setup; put_receipt TEAM; team_install
    check "[$role] status before: every role on claude with its own model" status_ok claude
    echo "EVIDENCE [$role] status before:"; st | sed 's/^/    /'
    M0=$(wsm)
    req "${role}-to-gpt" "mode gpt from=${role}"
    run
    check "[$role] claude -> gpt from chat: DONE" has "${role}-to-gpt" 'DONE mode gpt from='"${role}"
    check "[$role] claude -> gpt: result names every role" has "${role}-to-gpt" 'roles: jarvis channel-jarvis->hermes-gpt, coder channel-coder->hermes-coder, richard claude-richard->hermes-richard, auditor claude-auditor->hermes-auditor, lead claude-lead->hermes-lead'
    check "[$role] claude -> gpt: mode file gpt" test "$(mode_now)" = gpt
    check "[$role] claude -> gpt: all 5 roles on their GPT unit, Claude units off" test "$(all_units)" = "$ALL_GPT"
    check "[$role] status after: every role on gpt with its own model" status_ok gpt
    check "[$role] claude -> gpt: project dir + workspace sha unchanged" test "$(wsm)" = "$M0"
    echo "EVIDENCE [$role] to-gpt: $(res "${role}-to-gpt" | cut -c1-400)"
    echo "EVIDENCE [$role] status after to-gpt:"; st | sed 's/^/    /'
    # the team works in GPT mode and edits the project; then asks back
    printf '<p>правка в режиме GPT (%s)</p>\n' "$role" >> "$R/home/agent/projects/site/index.html"
    ME=$(wsm); LE="$(last_edit)"
    req "${role}-to-claude" "mode claude from=${role}"
    run
    check "[$role] gpt -> claude from chat: DONE" has "${role}-to-claude" 'DONE mode claude from='"${role}"
    check "[$role] gpt -> claude: mode file claude" test "$(mode_now)" = claude
    check "[$role] gpt -> claude: all 5 roles back on Claude, GPT units off" test "$(all_units)" = "$ALL_CLAUDE"
    check "[$role] status after the return: every role on claude with its own model" status_ok claude
    check "[$role] gpt -> claude: the last edit (made in GPT mode) is the last line of the project file" test "$(last_edit)" = "$LE"
    check "[$role] gpt -> claude: workspace = the state after the edit" test "$(wsm)" = "$ME"
    echo "EVIDENCE [$role] to-claude: $(res "${role}-to-claude" | cut -c1-400)"
    echo "EVIDENCE [$role] manifest start=$M0 after-edit-in-gpt=$ME after-return=$(wsm) last-edit='$(last_edit)'"
    teardown
done

# chat `mode status`: read-only, every role's engine and model in the one result line; secrets never in it
setup; put_receipt TEAM; team_install
req st1 'mode status from=coder'
run
check "chat status: DONE" has st1 'DONE mode status from=coder'
check "chat status: names each role with engine + model" bash -c "r=\"\$(cat '$R/var/lib/${U}-requests/results/st1.result')\"; [[ \"\$r\" == *'role=jarvis engine=claude unit=channel-jarvis'*'model=claude-opus-5-5'* && \"\$r\" == *'role=richard engine=claude unit=claude-richard state=enabled/active model=claude-sonnet-5-5 (from /opt/richard/.env CLAUDE_MODEL)'* && \"\$r\" == *'role=auditor engine=claude unit=claude-auditor'* ]]"
check "chat status: the bot token of Richard's env file is never printed" bash -c "! grep -q SECRET-TOKEN '$R/var/lib/${U}-requests/results/st1.result'"
check "chat status: no unit touched" test "$(mutating_calls)" = 0
echo "EVIDENCE chat status: $(res st1 | cut -c1-900)"
teardown

# ---------- T2: one role fails -> every role already switched is rolled back ----------
setup; put_receipt TEAM; team_install
: > "$R/fake/fail-start-hermes-richard"
rc=$(swrc gpt)
check "T2a start of hermes-richard fails: rc 5" test "$rc" = 5
check "T2a: result names the failing role" grep -q 'failed (role richard: engine hermes-richard did not come up), rolled back to claude; roles rolled back: jarvis coder richard auditor' "$R/out"
check "T2a: every role back on Claude, nothing left on GPT" test "$(all_units)" = "$ALL_CLAUDE"
check "T2a: mode file as before (none)" test "$(mode_now)" = none
check "T2a: no unfinished marker" test ! -e "$R/var/lib/${U}-mode/switch-unfinished"
echo "EVIDENCE T2a: $(tail -n1 "$R/out" | cut -c1-300)"
rm -f "$R/fake/fail-start-hermes-richard"; : > "$R/fake/fail-stop-channel-coder"
rc=$(swrc gpt)
check "T2b stop of channel-coder fails: rc 5" test "$rc" = 5
check "T2b: result names role coder, rolled back jarvis+coder" grep -q 'failed (role coder: stop channel-coder), rolled back to claude; roles rolled back: jarvis coder' "$R/out"
check "T2b: every role back on Claude (the main agent started again)" test "$(all_units)" = "$ALL_CLAUDE"
echo "EVIDENCE T2b: $(tail -n1 "$R/out" | cut -c1-300)"
rm -f "$R/fake/fail-stop-channel-coder"
check "T2: after the failures the switch works" test "$(swrc gpt)" = 0
check "T2: ... and everything is on GPT" test "$(all_units)" = "$ALL_GPT"
: > "$R/fake/die-claude-auditor"   # the Auditor's Claude engine dies right after its start
rc=$(swrc claude)
check "T2c gpt -> claude, claude-auditor does not stay up: rc 5" test "$rc" = 5
check "T2c: result names role auditor" grep -q 'failed (role auditor: engine claude-auditor did not come up), rolled back to gpt' "$R/out"
check "T2c: every role back on GPT" test "$(all_units)" = "$ALL_GPT"
check "T2c: mode file still gpt" test "$(mode_now)" = gpt
echo "EVIDENCE T2c: $(tail -n1 "$R/out" | cut -c1-300)"
teardown

# ---------- T3: preflight refusals, nothing changed ----------
setup; put_receipt TEAM; team_install
rm -f "$R/etc/systemd/system/hermes-coder.service"
: > "$R/fake/calls"
rc=$(swrc gpt)
check "T3a coder without its GPT engine: rc 4" test "$rc" = 4
check "T3a: names role coder and hermes-coder" grep -q 'role coder has no gpt engine installed (hermes-coder.service)' "$R/out"
check "T3a: nothing changed (units, mode, no mutating systemctl call)" bash -c "[[ '$(all_units | sed 's/hermes-coder:-- //')' == '$(want claude | sed 's/hermes-coder:-- //')' && '$(mode_now)' == none && '$(mutating_calls)' == 0 ]]"
check "T3a: status says the other engine is missing" bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=coder engine=claude .* other=hermes-coder NOT INSTALLED'"
teardown
setup; put_receipt TEAM; team_install
check "T3b: to gpt first" test "$(swrc gpt)" = 0
rm -f "$R/etc/systemd/system/claude-auditor.service"
: > "$R/fake/calls"
rc=$(swrc claude)
check "T3b way back with the Auditor's Claude engine missing: rc 4 (symmetric, refused before anything)" test "$rc" = 4
check "T3b: names role auditor" grep -q 'role auditor has no claude engine installed (claude-auditor.service)' "$R/out"
check "T3b: still all on GPT, no mutating call" bash -c "[[ '$(all_units | sed 's/claude-auditor:-- //')' == '$(want gpt | sed 's/claude-auditor:-- //')' && '$(mutating_calls)' == 0 ]]"
teardown
setup; put_receipt TEAM; team_install
: > "$R/fake/enabled-hermes-richard"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "T3c richard with both engines enabled: rc 5" test "$rc" = 5
check "T3c: names role richard" grep -q 'role richard has both engines enabled' "$R/out"
check "T3c: no mutating call" test "$(mutating_calls)" = 0
rm -f "$R/fake/enabled-hermes-richard"; : > "$R/fake/active-hermes-coder"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "T3d hermes-coder already running next to channel-coder: rc 5" test "$rc" = 5
check "T3d: names role coder" grep -q 'role coder: the gpt engine (hermes-coder) is already active' "$R/out"
check "T3d: no mutating call, no backup left" bash -c "[[ '$(mutating_calls)' == 0 && '$(backups)' == 0 ]]"
teardown
# T3e: a stale mode file (says gpt) while the main agent's units say claude: a team switch would leave the main
# agent behind -> refused
setup; put_receipt TEAM; team_install
mkdir -p "$R/var/lib/${U}-mode"; printf 'gpt\n' > "$R/var/lib/${U}-mode/mode"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "T3e stale mode file gpt, main agent on channel-jarvis: rc 5" test "$rc" = 5
check "T3e: says the mode file and the units disagree" grep -q 'the mode file says gpt but the main agent.s units say claude' "$R/out"
check "T3e: nothing changed (all on Claude, no mutating call)" bash -c "[[ '$(all_units)' == '$ALL_CLAUDE' && '$(mutating_calls)' == 0 ]]"
teardown
# T3f: a role already on the target (coder on hermes-coder) whose other engine still runs (channel-coder started by
# hand, disabled): two engines on one bot -> refused
setup; put_receipt TEAM; team_install
rm -f "$R/fake/enabled-channel-coder"; : > "$R/fake/enabled-hermes-coder"; : > "$R/fake/active-hermes-coder"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "T3f coder on gpt with channel-coder still active: rc 5" test "$rc" = 5
check "T3f: names role coder and channel-coder" grep -q 'role coder: already on gpt, but its claude engine (channel-coder) is active' "$R/out"
check "T3f: no mutating call, no backup left" bash -c "[[ '$(mutating_calls)' == 0 && '$(backups)' == 0 ]]"
teardown

# ---------- T4: a role installed but not enabled (e.g. Richard without his token) is not touched ----------
setup; put_receipt TEAM; team_install
rm -f "$R/fake/enabled-claude-richard" "$R/fake/active-claude-richard"
: > "$R/fake/calls"
rc=$(swrc gpt)
check "T4 richard not enabled: switch done" test "$rc" = 0
check "T4: result says richard not switched" grep -q 'not enabled, not switched: richard' "$R/out"
check "T4: no mutating call on Richard's units" test "$(grep -E '^(stop|start|enable|disable) ' "$R/fake/calls" | grep -cE '(claude|hermes)-richard' || true)" = 0
check "T4: status says richard installed, not enabled" bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=richard engine=none (installed, not enabled'"
teardown

# ---------- T5: a rollback that cannot finish for one role ----------
setup; put_receipt TEAM; team_install
: > "$R/fake/fail-start-hermes-auditor"; : > "$R/fake/fail-disable-hermes-auditor"
rc=$(swrc gpt)
check "T5 auditor cannot be put back: rc 6" test "$rc" = 6
check "T5: result says the rollback did not finish, names role auditor" grep -q 'failed (role auditor: engine hermes-auditor did not come up); roles rolled back: jarvis coder richard auditor lead and the rollback did not finish' "$R/out"
check "T5: unfinished marker stays" test -e "$R/var/lib/${U}-mode/switch-unfinished"
check "T5: the next switch is refused (rc 6)" test "$(swrc gpt)" = 6
rm -f "$R/fake/fail-disable-hermes-auditor" "$R/fake/fail-start-hermes-auditor"
: > "$R/fake/enabled-hermes-coder"; : > "$R/fake/active-hermes-coder"   # hand restore gone wrong: coder on both
rc=$(swrc resolved)
check "T5 resolved with coder on both engines: rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
rm -f "$R/fake/enabled-hermes-coder" "$R/fake/active-hermes-coder"
bash "$R/bin/systemctl" disable hermes-auditor; bash "$R/bin/systemctl" enable claude-auditor; bash "$R/bin/systemctl" start claude-auditor
# a role of the unfinished switch left with BOTH engines disabled still counts (taken from the backup's role list)
bash "$R/bin/systemctl" disable claude-richard; bash "$R/bin/systemctl" stop claude-richard
rc=$(swrc resolved)
check "T5 resolved with richard on no engine (both disabled): rc 6, names role richard" bash -c "[[ '$rc' == 6 ]] && grep -q 'role richard: no engine runs' '$R/out'"
bash "$R/bin/systemctl" enable claude-richard; bash "$R/bin/systemctl" start claude-richard
rc=$(swrc resolved)
check "T5 resolved after the owner's restore: rc 0, marker gone, mode claude" bash -c "[[ '$rc' == 0 && ! -e '$R/var/lib/${U}-mode/switch-unfinished' && '$(mode_now)' == claude ]]"
teardown

# ---------- T6: no per-role engine switch: the grammar refuses a role target ----------
setup; put_receipt TEAM; team_install
for role in "${ROLES[@]}"; do
    req "pr-${role}-g" "mode gpt ${role}"; req "pr-${role}-c" "mode claude ${role}"
done
run
for role in "${ROLES[@]}"; do
    check "[$role] per-role 'mode gpt ${role}': REJECT (not in grammar)" has "pr-${role}-g" REJECT
    check "[$role] per-role 'mode claude ${role}': REJECT (not in grammar)" has "pr-${role}-c" REJECT
done
check "per-role requests: nothing switched" bash -c "[[ '$(all_units)' == '$ALL_CLAUDE' && '$(mode_now)' == none ]]"
teardown

# ---------- T7: Codex team r1 (H1-H3, M1-M3) ----------
# H1: `systemctl is-enabled` of an enabled role's unit gives no answer: never read as "not enabled" (the role would
# be skipped and the rest of the team switched): refused before anything changes
setup; put_receipt TEAM; team_install
: > "$R/fake/state-channel-coder"; : > "$R/fake/calls"   # is-enabled channel-coder answers nothing
rc=$(swrc gpt)
check "H1 is-enabled error on channel-coder: refused rc 5" test "$rc" = 5
check "H1: names role coder and channel-coder" grep -q 'role coder: .*channel-coder' "$R/out"
check "H1: nothing changed (all on Claude, no mutating call, no backup)" bash -c "[[ '$(all_units)' == '$ALL_CLAUDE' && '$(mutating_calls)' == 0 && '$(backups)' == 0 ]]"
check "H1: status shows the role as UNKNOWN, not as not enabled" bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=coder engine=UNKNOWN'"
echo "EVIDENCE H1: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
# H2a: a role already on the target whose engine does not run (enabled, not active): refused before anything changes
setup; put_receipt TEAM; team_install
rm -f "$R/fake/enabled-channel-coder" "$R/fake/active-channel-coder"; : > "$R/fake/enabled-hermes-coder"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "H2a coder already on gpt, hermes-coder enabled/inactive: refused rc 5" test "$rc" = 5
check "H2a: names role coder and hermes-coder" grep -q 'role coder: already on gpt, but its gpt engine (hermes-coder) is enabled/inactive' "$R/out"
check "H2a: no mutating call, no backup" bash -c "[[ '$(mutating_calls)' == 0 && '$(backups)' == 0 ]]"
echo "EVIDENCE H2a: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
# H2b: the whole team is checked before success: a role not switched (already on gpt) whose engine dies during
# the switch = no success, the switched roles are rolled back
setup; put_receipt TEAM; team_install
rm -f "$R/fake/enabled-channel-coder" "$R/fake/active-channel-coder"; : > "$R/fake/enabled-hermes-coder"; : > "$R/fake/active-hermes-coder"
cat > "$R/bin/systemctl.die" <<EOF
#!/usr/bin/env bash
"$R/bin/systemctl" "\$@"; rc=\$?
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then rm -f "$R/fake/active-hermes-coder"; fi
exit \$rc
EOF
chmod +x "$R/bin/systemctl.die"
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.die" swrc gpt)
check "H2b hermes-coder (not switched) dies during the switch: rc 5, not done" test "$rc" = 5
check "H2b: names role coder / hermes-coder" grep -q 'role coder: hermes-coder is enabled/inactive' "$R/out"
check "H2b: the main agent is back on Claude" bash -c "[[ -e '$R/fake/enabled-channel-jarvis' && -e '$R/fake/active-channel-jarvis' && ! -e '$R/fake/enabled-hermes-gpt' && ! -e '$R/fake/active-hermes-gpt' ]]"
echo "EVIDENCE H2b: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
# H2c: the old engine of a switched role is enabled again behind the switch's back: not a success
setup; put_receipt TEAM; team_install
cat > "$R/bin/systemctl.reen" <<EOF
#!/usr/bin/env bash
"$R/bin/systemctl" "\$@"; rc=\$?
if [[ "\$1" == start && "\$2" == hermes-richard ]]; then echo enabled > "$R/fake/state-claude-richard"; fi
exit \$rc
EOF
chmod +x "$R/bin/systemctl.reen"
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.reen" swrc gpt)
check "H2c claude-richard enabled again after the switch: rc 5, not done" test "$rc" = 5
check "H2c: names role richard / claude-richard" grep -q 'role richard: claude-richard is enabled/inactive' "$R/out"
check "H2c: mode file as before (none)" test "$(mode_now)" = none
echo "EVIDENCE H2c: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
# H3: `resolved` with the role list of the unfinished team switch lost keeps the lock (rc 6)
h3_unfinished() {   # T5's unfinished switch, then the owner's restore with richard left on no engine
    setup; put_receipt TEAM; team_install
    : > "$R/fake/fail-start-hermes-auditor"; : > "$R/fake/fail-disable-hermes-auditor"
    swrc gpt >/dev/null
    rm -f "$R/fake/fail-disable-hermes-auditor" "$R/fake/fail-start-hermes-auditor"
    bash "$R/bin/systemctl" disable hermes-auditor; bash "$R/bin/systemctl" enable claude-auditor; bash "$R/bin/systemctl" start claude-auditor
    bash "$R/bin/systemctl" disable claude-richard; bash "$R/bin/systemctl" stop claude-richard
    BK="$(awk '{print $2}' "$R/var/lib/${U}-mode/switch-unfinished")"
}
h3_unfinished
check "H3 (the scenario: marker names a team backup with a role list)" test -f "$BK/roles"
rm -f "$BK/roles"
rc=$(swrc resolved)
check "H3 backup/roles gone, richard on no engine: resolved rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
check "H3: says the role list is missing" grep -q 'role list of the unfinished team switch' "$R/out"
echo "EVIDENCE H3 roles gone: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
h3_unfinished
printf 'jarvis\nnobody\n' > "$BK/roles"
rc=$(swrc resolved)
check "H3 backup/roles with an unknown role: resolved rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_unfinished
rm -rf "$BK"
rc=$(swrc resolved)
check "H3 the backup dir itself gone: resolved rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_unfinished
rm -f "$BK/roles"; printf 'backup %s\n' "$BK" > "$R/var/lib/${U}-mode/switch-unfinished"   # old marker format
rc=$(swrc resolved)
check "H3 old marker format + role dirs, no role list: resolved rc 6 (a team backup that lost its list)" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
# an unfinished switch of the main agent only (format before the team switch: no role list, no role dirs) still resolves
setup; put_receipt TEAM; team_install
OB="$R/var/lib/${U}-mode/backups/20261201-000000-000000000-old0"; mkdir -p -m 0700 "$OB"; printf 'claude\n' > "$OB/from"
printf 'backup %s\n' "$OB" > "$R/var/lib/${U}-mode/switch-unfinished"
rc=$(swrc resolved)
check "H3 old single-agent backup (no role list, no role dirs): resolved rc 0, marker gone" bash -c "[[ '$rc' == 0 && ! -e '$R/var/lib/${U}-mode/switch-unfinished' && '$(mode_now)' == claude ]]"
teardown
# M1a: the main agent's second engine (the way back) missing: refused like any other role (rc 4)
setup; put_receipt TEAM; team_install
rm -f "$R/etc/systemd/system/channel-jarvis.service"; : > "$R/fake/calls"
rc=$(swrc gpt)
check "M1a channel-jarvis.service missing, mode gpt: rc 4" test "$rc" = 4
check "M1a: names the main agent's claude engine" grep -q 'the main agent has no claude engine installed (channel-jarvis.service)' "$R/out"
check "M1a: no mutating call" test "$(mutating_calls)" = 0
teardown
# M1b/M1c: "already in that mode" does not skip the check of both engines
setup; put_receipt TEAM; team_install
check "M1b: to gpt first" test "$(swrc gpt)" = 0
rm -f "$R/etc/systemd/system/channel-coder.service"
rc=$(swrc gpt)
check "M1b already on gpt, coder's claude engine missing: rc 4, not 'already'" test "$rc" = 4
check "M1b: names role coder" grep -q 'role coder has no claude engine installed (channel-coder.service)' "$R/out"
printf '[Service]\nExecStart=/bin/true\n' > "$R/etc/systemd/system/channel-coder.service"
rm -f "$R/etc/systemd/system/channel-jarvis.service"
rc=$(swrc gpt)
check "M1c already on gpt, the main agent's claude engine missing: rc 4" test "$rc" = 4
teardown
# M1d: "already in that mode" with a role whose engine is down: not reported as fine
setup; put_receipt TEAM; team_install
rm -f "$R/fake/active-channel-coder"
rc=$(swrc claude)
check "M1d already on claude, channel-coder enabled/inactive: rc 5, not 'already'" bash -c "[[ '$rc' == 5 ]] && grep -q 'role coder: channel-coder is enabled/inactive' '$R/out'"
teardown
# M2: status reads the model from the EFFECTIVE unit: a drop-in `ExecStart=` / `EnvironmentFile=` resets the list
setup; put_receipt TEAM; team_install
mkdir -p "$R/etc/systemd/system/channel-coder.service.d" "$R/opt/coder"
printf '[Service]\nExecStart=\nExecStart=/bin/bash /x/channel-start.sh channel-coder claude --dangerously-skip-permissions\nEnvironmentFile=/opt/coder/.env\n' > "$R/etc/systemd/system/channel-coder.service.d/override.conf"
printf 'CLAUDE_MODEL=claude-dropin-fixture\n' > "$R/opt/coder/.env"
check "M2a drop-in resets ExecStart (no --model): model from its EnvironmentFile, not the overridden --model" \
    bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=coder engine=claude unit=channel-coder state=enabled/active model=claude-dropin-fixture (from /opt/coder/.env CLAUDE_MODEL)'"
mkdir -p "$R/etc/systemd/system/claude-richard.service.d"
printf '[Service]\nEnvironmentFile=\n' > "$R/etc/systemd/system/claude-richard.service.d/override.conf"
check "M2b drop-in resets EnvironmentFile: richard's model unknown, not the reset file's" \
    bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=richard engine=claude unit=claude-richard state=enabled/active model=unknown '"
printf '[Service]\nEnvironmentFile=-/opt/richard/extra.env\n' > "$R/etc/systemd/system/claude-richard.service.d/override.conf"
printf 'FOO=1\n' > "$R/opt/richard/extra.env"
check "M2c a second EnvironmentFile without the model: the first one still counts (all files are read)" \
    bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=richard engine=claude unit=claude-richard state=enabled/active model=claude-sonnet-5-5 (from /opt/richard/.env CLAUDE_MODEL)'"
mkdir -p "$R/etc/systemd/system/hermes-auditor.service.d"
printf '[Service]\nEnvironment=\n' > "$R/etc/systemd/system/hermes-auditor.service.d/override.conf"
rm -f "$R/fake/enabled-claude-auditor" "$R/fake/active-claude-auditor"; : > "$R/fake/enabled-hermes-auditor"; : > "$R/fake/active-hermes-auditor"
check "M2d (gpt engine) drop-in resets Environment=: no HERMES_HOME, model unknown, not the reset one's" \
    bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=auditor engine=gpt unit=hermes-auditor state=enabled/active model=unknown (from no HERMES_HOME in hermes-auditor)'"
echo "EVIDENCE M2 status:"; st | sed 's/^/    /'
teardown
# M3: status shows what the main agent's units say, and flags a mode file that disagrees
setup; put_receipt TEAM; team_install
mkdir -p "$R/var/lib/${U}-mode"; printf 'claude\n' > "$R/var/lib/${U}-mode/mode"
rm -f "$R/fake/enabled-channel-jarvis" "$R/fake/active-channel-jarvis"; : > "$R/fake/enabled-hermes-gpt"; : > "$R/fake/active-hermes-gpt"
out="$(st)"
check "M3 stale mode file claude, hermes-gpt enabled+active: status shows engine=gpt for the main agent" \
    grep -q '^role=jarvis engine=gpt unit=hermes-gpt state=enabled/active model=gpt-main-fixture' <<<"$out"
check "M3: the disagreement with the mode file is named" grep -q '^role=jarvis .*MODE FILE SAYS claude' <<<"$out"
echo "EVIDENCE M3 status:"; sed 's/^/    /' <<<"$out"
teardown

# ---------- T8: Codex team r2 (H2, H3, M2, M3, GPT-only server) ----------
# R2-H2: the old engine of a switched role whose unit file vanished during the switch while systemd still has it
# loaded (is-enabled gives no usable answer): its state is unconfirmed, so the switch is never a success
setup; put_receipt TEAM; team_install
cat > "$R/bin/systemctl.gone" <<EOF
#!/usr/bin/env bash
"$R/bin/systemctl" "\$@"; rc=\$?
if [[ "\$1" == start && "\$2" == hermes-richard ]]; then rm -f "$R/etc/systemd/system/claude-richard.service"; : > "$R/fake/state-claude-richard"; fi
exit \$rc
EOF
chmod +x "$R/bin/systemctl.gone"
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.gone" swrc gpt)
check "R2-H2 old engine claude-richard: file gone + no is-enabled answer before the final check: not rc 0" bash -c "[[ '$rc' == 5 || '$rc' == 6 ]]"
check "R2-H2: the unknown state of claude-richard is named" grep -q 'role richard: claude-richard: state unknown' "$R/out"
check "R2-H2: not reported done" bash -c "! grep -q 'mode claude -> gpt done' '$R/out'"
check "R2-H2: the unfinished marker is kept when the rollback did not finish" bash -c "[[ '$rc' == 5 || -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
echo "EVIDENCE R2-H2 rc=$rc: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
# R2-H3: a role list that lost a line (or got a duplicate) never releases the lock
h3_ready() {   # h3_unfinished, then the owner's restore of richard too: an intact list resolves from here
    h3_unfinished
    bash "$R/bin/systemctl" enable claude-richard; bash "$R/bin/systemctl" start claude-richard
}
h3_ready
cp "$BK/roles" "$R/roles.orig"
printf 'jarvis\n' > "$BK/roles"
bash "$R/bin/systemctl" disable channel-coder; bash "$R/bin/systemctl" stop channel-coder
rc=$(swrc resolved)
check "R2-H3a roles truncated to jarvis, role-coder exists, coder on no engine: resolved rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
check "R2-H3a: says the role list does not match" grep -q 'role list of the unfinished team switch' "$R/out"
echo "EVIDENCE R2-H3a: $(tail -n1 "$R/out" | cut -c1-300)"
teardown
h3_ready
printf 'jarvis\ncoder\ncoder\nrichard\nauditor\n' > "$BK/roles"
rc=$(swrc resolved)
check "R2-H3b roles with a duplicate line (team otherwise restored): resolved rc 6, marker kept" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_ready
printf 'jarvis\ncoder\nauditor\n' > "$BK/roles"; rm -rf "$BK/role-richard"
bash "$R/bin/systemctl" disable claude-richard; bash "$R/bin/systemctl" stop claude-richard
rc=$(swrc resolved)
check "R2-H3c list AND role dir of richard both gone (consistent but truncated): the marker's checksum keeps the lock (rc 6)" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_ready
printf 'backup %s team-v1\n' "$BK" > "$R/var/lib/${U}-mode/switch-unfinished"   # marker of b694929: no checksum
printf 'jarvis\ncoder\nauditor\n' > "$BK/roles"
bash "$R/bin/systemctl" disable claude-richard; bash "$R/bin/systemctl" stop claude-richard
rc=$(swrc resolved)
check "R2-H3d marker team-v1 (no checksum), roles without richard, role-richard exists: rc 6 (cross-check with role dirs)" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_ready
printf 'backup %s team-v1\n' "$BK" > "$R/var/lib/${U}-mode/switch-unfinished"   # no checksum: only the dup check
printf 'jarvis\ncoder\ncoder\nrichard\nauditor\n' > "$BK/roles"
rc=$(swrc resolved)
check "R2-H3f marker team-v1 (no checksum), a duplicate line, team restored: rc 6 (each role once)" bash -c "[[ '$rc' == 6 && -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
h3_ready
rc=$(swrc resolved)
check "R2-H3e intact list after the owner's restore: resolved rc 0, marker gone" bash -c "[[ '$rc' == 0 && ! -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
teardown
# R2-M2: a later EnvironmentFile that sets CLAUDE_MODEL empty clears the earlier value
setup; put_receipt TEAM; team_install
mkdir -p "$R/etc/systemd/system/claude-richard.service.d"
printf '[Service]\nEnvironmentFile=-/opt/richard/second.env\n' > "$R/etc/systemd/system/claude-richard.service.d/override.conf"
printf 'CLAUDE_MODEL=\n' > "$R/opt/richard/second.env"
out="$(st)"
no_line() { ! grep -q -- "$1" <<<"$2"; }
check "R2-M2 second EnvironmentFile with CLAUDE_MODEL= : richard's model is not the earlier one" no_line '^role=richard .*model=claude-sonnet-5-5' "$out"
check "R2-M2: richard's model shows as unknown (set empty)" grep -q '^role=richard engine=claude unit=claude-richard state=enabled/active model=unknown (from CLAUDE_MODEL set empty in /opt/richard/second.env' <<<"$out"
printf 'CLAUDE_MODEL=""\n' > "$R/opt/richard/second.env"
check "R2-M2: quoted empty value too" bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=richard .*model=unknown (from CLAUDE_MODEL set empty'"
printf 'ANTHROPIC_MODEL=\n' > "$R/opt/richard/second.env"
check "R2-M2: an empty ANTHROPIC_MODEL does not clear CLAUDE_MODEL (each variable on its own)" \
    bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q '^role=richard .*model=claude-sonnet-5-5 (from /opt/richard/.env CLAUDE_MODEL)'"
echo "EVIDENCE R2-M2: $(grep '^role=richard' <<<"$out")"
teardown
# R2-M3: the status header is computed from the main agent's units; the recorded mode is shown aside when it differs
setup; put_receipt TEAM; team_install
mkdir -p "$R/var/lib/${U}-mode"; printf 'claude\n' > "$R/var/lib/${U}-mode/mode"
rm -f "$R/fake/enabled-channel-jarvis" "$R/fake/active-channel-jarvis"; : > "$R/fake/enabled-hermes-gpt"; : > "$R/fake/active-hermes-gpt"
out="$(st)"
check "R2-M3 stale mode file claude, main agent on hermes-gpt: header mode=gpt recorded_mode=claude stale=yes" test "$(head -n1 <<<"$out")" = "mode=gpt recorded_mode=claude stale=yes"
check "R2-M3: header and the main agent's line agree" grep -q '^role=jarvis engine=gpt ' <<<"$out"
printf 'gpt\n' > "$R/var/lib/${U}-mode/mode"
check "R2-M3: mode file in agreement: header is just mode=gpt" test "$(bash "$R/lib/agent-mode-switch.sh" status | head -n1)" = "mode=gpt"
echo "EVIDENCE R2-M3 header: $(head -n1 <<<"$out")"
teardown
# GPT-only server (no Claude engine installed at all, by design): `mode gpt` with a healthy GPT engine is a no-op
# with rc 0; `mode claude` keeps refusing (rc 4); a GPT engine that is down or a Claude unit that runs is not "fine"
gpt_only() {   # main agent on hermes-gpt only (+ optional extra GPT roles), no Claude unit file anywhere
    local r
    setup; put_receipt TEAM
    rm -f "$R/etc/systemd/system/channel-jarvis.service" "$R/fake/enabled-channel-jarvis" "$R/fake/active-channel-jarvis"
    : > "$R/fake/enabled-hermes-gpt"; : > "$R/fake/active-hermes-gpt"
    for r in "$@"; do
        printf '[Service]\nExecStart=/bin/true\n' > "$R/etc/systemd/system/${GU[$r]}.service"
        : > "$R/fake/enabled-${GU[$r]}"; : > "$R/fake/active-${GU[$r]}"
    done
    : > "$R/fake/calls"
}
gpt_only
rc=$(swrc gpt)
check "GPT-only: mode gpt with hermes-gpt enabled+active: rc 0" test "$rc" = 0
check "GPT-only: says already in mode gpt" grep -q '^already in mode gpt, nothing changed' "$R/out"
check "GPT-only: no mutating call, no backup, no marker" bash -c "[[ '$(mutating_calls)' == 0 && '$(backups)' == 0 && ! -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
echo "EVIDENCE GPT-only mode gpt: $(tail -n1 "$R/out")"
rc=$(swrc claude)
check "GPT-only: mode claude refused rc 4 (no Claude engine), nothing changed" bash -c "[[ '$rc' == 4 && '$(mutating_calls)' == 0 ]] && grep -q 'claude engine (channel-jarvis) is not installed' '$R/out'"
teardown
gpt_only
printf 'not-found\n' > "$R/fake/state-channel-jarvis"   # what a newer systemd answers for a unit that does not exist
rc=$(swrc gpt)
check "GPT-only: is-enabled channel-jarvis = not-found (real systemd): still rc 0" test "$rc" = 0
teardown
gpt_only coder
rc=$(swrc gpt)
check "GPT-only with a GPT-only Coder (hermes-coder, no channel-coder): mode gpt rc 0" test "$rc" = 0
teardown
gpt_only
rm -f "$R/fake/active-hermes-gpt"
rc=$(swrc gpt)
check "GPT-only, hermes-gpt enabled but not running: not 'already' (rc 5)" bash -c "[[ '$rc' == 5 ]] && grep -q 'hermes-gpt is enabled/inactive' '$R/out'"
teardown
gpt_only
: > "$R/fake/active-channel-jarvis"   # a Claude unit loaded from elsewhere runs next to it
rc=$(swrc gpt)
check "GPT-only, a channel-jarvis without a unit file here is active: not 'already' (rc 5)" bash -c "[[ '$rc' == 5 ]] && grep -q 'channel-jarvis' '$R/out'"
teardown

# Codex team r3 M4: on a GPT-only server an absent Claude unit counts as off only when systemd CONFIRMS it: an empty
# is-enabled answer is no confirmation; `systemctl show` (LoadState / ActiveState / UnitFileState, rc 0) decides
gpt_only
: > "$R/fake/state-channel-jarvis"   # is-enabled answers nothing (rc 0); is-active says inactive
rc=$(swrc gpt)
check "R3-M4 GPT-only, is-enabled gives no answer while inactive: no false confirmation (rc 5)" bash -c "[[ '$rc' == 5 ]] && grep -q 'channel-jarvis (no unit file here) not confirmed' '$R/out'"
echo "EVIDENCE R3-M4 empty is-enabled: $(tail -n1 "$R/out")"
teardown
# show_fake <rc> <lines> -- a systemctl that answers `show` itself, everything else as the sandbox one
show_fake() {
    cat > "$R/bin/systemctl.show" <<EOS
#!/usr/bin/env bash
if [[ "\$1" == show ]]; then printf '$2'; exit $1; fi
exec "$R/bin/systemctl" "\$@"
EOS
    chmod +x "$R/bin/systemctl.show"
}
gpt_only
: > "$R/fake/state-channel-jarvis"
show_fake 0 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.show" swrc gpt)
check "R3-M4 GPT-only, show confirms LoadState=not-found + inactive (is-enabled silent): rc 0" test "$rc" = 0
teardown
gpt_only
: > "$R/fake/state-channel-jarvis"
show_fake 1 ''
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.show" swrc gpt)
check "R3-M4 GPT-only, show fails (rc 1): not confirmed (rc 5)" test "$rc" = 5
teardown
gpt_only
show_fake 0 'LoadState=loaded\nActiveState=inactive\nUnitFileState=enabled\n'
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.show" swrc gpt)
check "R3-M4 GPT-only, show: loaded from elsewhere and enabled: not confirmed (rc 5)" test "$rc" = 5
teardown
gpt_only
show_fake 0 'LoadState=not-found\nActiveState=inactive\nUnitFileState=enabled\n'
rc=$(NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.show" swrc gpt)
check "R3-M4 GPT-only, show: not-found but UnitFileState=enabled (stale cache): not confirmed (rc 5)" test "$rc" = 5
teardown
# Codex team r3 H3: a root-owned not-ready marker of an engine (written by the installer when the engine's inputs
# are incomplete) blocks the switch, in both directions and for "already", until the installer clears it
setup; put_receipt TEAM; team_install
mkdir -p "$R/var/lib/${U}-mode/engine-not-ready"
printf 'role=coder unit=hermes-coder\n' > "$R/var/lib/${U}-mode/engine-not-ready/hermes-coder"
: > "$R/fake/calls"
rc=$(swrc gpt)
check "R3-H3 marker of hermes-coder: mode gpt refused rc 4, role and engine named, nothing changed" \
    bash -c "[[ '$rc' == 4 && '$(mutating_calls)' == 0 ]] && grep -q 'role coder: engine hermes-coder is not ready' '$R/out'"
echo "EVIDENCE R3-H3: $(tail -n1 "$R/out")"
rc=$(swrc claude)
check "R3-H3 marker: mode claude (already) refused rc 4 too" test "$rc" = 4
rm -f "$R/var/lib/${U}-mode/engine-not-ready/hermes-coder"
rc=$(swrc gpt)
check "R3-H3 marker cleared: mode gpt rc 0" test "$rc" = 0
teardown
setup; put_receipt TEAM; team_install
rm -f "$R/etc/systemd/system/channel-coder.service" "$R/etc/systemd/system/hermes-coder.service" "$R/fake/enabled-channel-coder" "$R/fake/active-channel-coder"
mkdir -p "$R/var/lib/${U}-mode/engine-not-ready"
printf 'x\n' > "$R/var/lib/${U}-mode/engine-not-ready/hermes-coder"
rc=$(swrc gpt)
check "R3-H3 marker of a role that is not part of the team: no block (rc 0)" test "$rc" = 0
teardown
# Codex team r4 H-R4-2: a second engine unit written by this installer (tag line) needs the installer's positive
# ready stamp too: without it (the marker could not be written) the switch refuses rc 4; units without the tag
# (installed before the stamp existed) keep the marker-only rule
setup; put_receipt TEAM; team_install
sed -i '1i # neurootdel-ready-stamp: required' "$R/etc/systemd/system/hermes-coder.service"
: > "$R/fake/calls"
rc=$(swrc gpt)
check "R4-H2 tagged hermes-coder without a ready stamp: mode gpt refused rc 4, engine named, nothing changed" \
    bash -c "[[ '$rc' == 4 && '$(mutating_calls)' == 0 ]] && grep -q 'role coder: engine hermes-coder is not confirmed ready' '$R/out'"
echo "EVIDENCE R4-H2 stamp: $(tail -n1 "$R/out")"
mkdir -p "$R/var/lib/${U}-mode/engine-ready"
printf 'role=coder unit=hermes-coder state=complete\n' > "$R/var/lib/${U}-mode/engine-ready/hermes-coder"
rc=$(swrc gpt)
check "R4-H2 tagged hermes-coder with its ready stamp: mode gpt rc 0" test "$rc" = 0
teardown
# Codex team r4 H-R4-2: the marker check runs as soon as the team is known, before the mode-file consistency check
setup; put_receipt TEAM; team_install
mkdir -p "$R/var/lib/${U}-mode"; printf 'gpt\n' > "$R/var/lib/${U}-mode/mode"     # the units say claude: a stale mode file (rc 5 on its own)
mkdir -p "$R/var/lib/${U}-mode/engine-not-ready"
printf 'role=coder unit=hermes-coder\n' > "$R/var/lib/${U}-mode/engine-not-ready/hermes-coder"
rc=$(swrc claude)
check "R4-H2 marker + mode file that disagrees with the units: rc 4 (marker first), engine named" \
    bash -c "[[ '$rc' == 4 ]] && grep -q 'engine hermes-coder is not ready' '$R/out'"
teardown

# ---------- D31 (Codex team r6): the fifth role (lead, last in team order) does not come up, both directions ----------
# the four roles before it are switched already; every one of the five goes back to where it was
setup; put_receipt TEAM; team_install
: > "$R/fake/fail-start-hermes-lead"
rc=$(swrc gpt)
check "D31 claude -> gpt, hermes-lead does not start: rc 5" test "$rc" = 5
check "D31 claude -> gpt: names role lead, all five rolled back" \
    grep -q 'failed (role lead: .*hermes-lead.*), rolled back to claude; roles rolled back: jarvis coder richard auditor lead' "$R/out"
check "D31 claude -> gpt: all five roles back on Claude, nothing on GPT" test "$(all_units)" = "$ALL_CLAUDE"
check "D31 claude -> gpt: mode file as before (none), no unfinished marker" \
    bash -c "[[ '$(mode_now)' == none && ! -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
echo "EVIDENCE D31 to-gpt: $(tail -n1 "$R/out" | cut -c1-300)"
rm -f "$R/fake/fail-start-hermes-lead"
check "D31: without the failure the team goes to GPT (rc 0)" test "$(swrc gpt)" = 0
check "D31: ... all five on GPT" test "$(all_units)" = "$ALL_GPT"
: > "$R/fake/fail-start-claude-lead"
rc=$(swrc claude)
check "D31 gpt -> claude, claude-lead does not start: rc 5" test "$rc" = 5
check "D31 gpt -> claude: names role lead, all five rolled back" \
    grep -q 'failed (role lead: .*claude-lead.*), rolled back to gpt; roles rolled back: jarvis coder richard auditor lead' "$R/out"
check "D31 gpt -> claude: all five roles back on GPT, nothing on Claude" test "$(all_units)" = "$ALL_GPT"
check "D31 gpt -> claude: mode file still gpt, no unfinished marker" \
    bash -c "[[ '$(mode_now)' == gpt && ! -e '$R/var/lib/${U}-mode/switch-unfinished' ]]"
echo "EVIDENCE D31 to-claude: $(tail -n1 "$R/out" | cut -c1-300)"
teardown

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
