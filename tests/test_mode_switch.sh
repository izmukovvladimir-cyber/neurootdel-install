#!/usr/bin/env bash
# #2068 stage 4: the GPT <-> Claude mode switch from chat, end to end through the root request carrier.
# The agent drops `mode gpt` / `mode claude` into its request dir (as from chat); agents-root-requests.sh (test mode,
# every path re-rooted into a temp dir, fake systemctl with state) runs lib/agent-mode-switch.sh. Checked: the tariff
# receipt gate (signed by the server copy's code with a throwaway key), the backup, the workspace sha manifest
# before / after / after the return trip, and the rollback on every injected failure. No root, no network.
# Run: bash tests/test_mode_switch.sh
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

setup() {
    R="$(mktemp -d)"
    [[ "$R" == /tmp/* || "$R" == /home/* ]] || { echo "temp dir must be under /tmp or /home" >&2; exit 1; }
    mkdir -p "$R"/{fake,bin,lib,etc/systemd/system,var/log,"var/lib/${U}-requests/requests","var/lib/${U}-requests/results"}
    cp "${REPO}/lib/agents-root-requests.sh" "${REPO}/lib/agent-mode-switch.sh" "${REPO}/lib/azv-receipt.py" "$R/lib/"
    cp "${KEYS}/receipt.pub" "$R/lib/azv-receipt.pub"
    cat >"$R/guard.conf" <<EOF
AGENT_USER="${U}"
AGENT_HOME="/home/agent"
CONFIG_ROOT="/etc/plugin"
AZV_LICENSE_DIR="/var/lib/neurootdel/license"
EOF
    printf 'mode-switch-test-machine\n' > "$R/etc/machine-id"
    for u in channel-jarvis hermes-gpt; do printf '[Service]\nExecStart=/bin/true\n' > "$R/etc/systemd/system/$u.service"; done
    : > "$R/fake/enabled-channel-jarvis"; : > "$R/fake/active-channel-jarvis"
    # the workspace: Claude workspace, a project, a link, the GPT engine's notes
    local ws="$R/home/agent/.claude-lab/jarvis/.claude"
    mkdir -p "$ws/core/hot" "$R/home/agent/projects/site" "$R/home/agent/.hermes/memories"
    printf '# Agent\nТы Тест.\n' > "$ws/CLAUDE.md"
    printf '# handoff\n- открыто: позвонить\n' > "$ws/core/hot/handoff.md"
    printf '<h1>site</h1>\n' > "$R/home/agent/projects/site/index.html"
    chmod 0600 "$R/home/agent/projects/site/index.html"
    ln -s ../projects/site "$R/home/agent/.claude-lab/site-link"
    printf 'GPT memory line\n' > "$R/home/agent/.hermes/memories/MEMORY.md"
    printf 'soul\n' > "$R/home/agent/.hermes/SOUL.md"
    mem_fixture   # the memory of all five roles, both engines, at the installer's paths (#2068 item 64)
    cat >"$R/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
F="$NEUROOTDEL_RR_ROOT/fake"; echo "$*" >>"$F/calls"
# persistent enablement = fake/enabled-<u> (/etc links), runtime = fake/runtime-<u> (/run links)
rt=0; u=""; for a in "${@:2}"; do if [[ "$a" == --runtime ]]; then rt=1; else u="$a"; fi; done
H="$NEUROOTDEL_RR_ROOT/home/agent"
[[ -e "$F/err-query" && "$1" == is-* ]] && exit 1          # systemctl gives no answer at all
if [[ "$1" == enable || "$1" == disable ]] && (( rt )); then
    if [[ "$1" == enable ]]; then : > "$F/runtime-$u"; else rm -f "$F/runtime-$u"; fi
    exit 0
fi
case "$1" in
  is-enabled) if [[ -e "$F/state-$u" ]]; then cat "$F/state-$u"; exit 0
              elif [[ -e "$F/enabled-$u" ]]; then echo enabled
              elif [[ -e "$F/runtime-$u" ]]; then echo enabled-runtime
              else echo disabled; exit 1; fi ;;
  is-active) if [[ -e "$F/active-$u" && ! -e "$F/die-$u" ]]; then echo active
             elif [[ -e "$F/activating-$u" ]]; then echo activating; exit 3
             else echo inactive; exit 3; fi ;;
  enable) : > "$F/enabled-$u" ;;
  disable) if [[ -e "$F/fail-disable-$u" ]]; then
               if [[ -e "$F/long-err" ]]; then printf 'E%.0s' {1..700} >&2; fi
               if [[ -e "$F/multi-err" ]]; then printf 'Failed to disable unit: Access denied\r\nSee system logs\nand systemctl status %s for details\n' "$u" >&2; fi
               echo "Failed to disable unit $u" >&2; exit 1; fi
           rm -f "$F/enabled-$u"
           # some systemd versions also drop the /run links on a plain disable: both models are tested
           if [[ -e "$F/disable-clears-runtime" ]]; then rm -f "$F/runtime-$u"; fi ;;
  start) [[ -e "$F/fail-start-$u" ]] && exit 1
         if [[ -e "$F/touch-ws-$u" ]]; then printf 'changed\n' >> "$H/.claude-lab/jarvis/.claude/CLAUDE.md"
             printf 'new\n' > "$H/projects/site/added.txt"; fi
         if [[ -e "$F/evil-ws-$u" ]]; then   # names with a newline that spell a path outside the workspace
             mkdir -p "$H/projects/evil"$'\n'"$(cat "$F/evil-ws-$u")"
             : > "$H/projects/evil"$'\n'"$(cat "$F/evil-ws-$u")/keep.txt"
             printf 'x\n' > "$H/projects/added-by-agent.txt"; fi
         if [[ -e "$F/swap-ws-$u" ]]; then   # the parent of a workspace entry becomes a link out of the workspace
             mv "$H/.hermes" "$H/.hermes-real"; ln -s "$(cat "$F/swap-ws-$u")" "$H/.hermes"; fi
         if [[ -e "$F/loop-$u" ]]; then : > "$F/activating-$u"; exit 0; fi   # crashes at once, auto-restart loop
         : > "$F/active-$u" ;;
  stop) [[ -e "$F/fail-stop-$u" ]] && { echo "Failed to stop $u" >&2; exit 1; }
        rm -f "$F/active-$u" "$F/activating-$u" ;;
esac
exit 0
EOF
    chmod +x "$R/bin/systemctl"
    export NEUROOTDEL_RR_TEST=1 NEUROOTDEL_RR_ROOT="$R" NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl" \
        NEUROOTDEL_RR_CRONTAB=/bin/false NEUROOTDEL_GUARD_CONF="$R/guard.conf"
}
teardown() { rm -rf "${R:?}"; }
# #2068 item 64: the memory of the five roles of a TEAM install, one MEMORY.md per engine of each role, at the paths
# the installer gives them (AGENT_HOME=/home/agent, guard.conf above). Literal here, independent of the switch's code:
#   Claude auto memory = <config dir>/projects/<slug of the session's git root>/memory (install_team_refs, install.sh
#     "mem_dir"; slug = every char outside [A-Za-z0-9] -> '-'). Git root = the role's plugin clone
#     ~/.claude-lab/<role>/.claude/dashi-plugin-claude-code; config dir ~/.claude, the Auditor's own ~/.claude-auditor
#     (role_claude_dir); Richard's claude-code-telegram works in APPROVED_DIRECTORY=/home/<user> (templates/richard.env)
#   Hermes memory = <HERMES_HOME>/memories (hermes-memory-flush.py): ~/.hermes-gpt|-coder|-richard|-lead
#     (role_hermes_home, lead_hermes_home); ~/.hermes is the Auditor's (auditor_hermes_home)
MEM_ROLES=(jarvis coder richard auditor lead)
declare -A MEM_PRIMARY=([jarvis]=claude [coder]=claude [richard]=claude [auditor]=gpt [lead]=gpt)
declare -A MEM_FILE=(
    [jarvis/claude]=.claude/projects/-home-agent--claude-lab-jarvis--claude-dashi-plugin-claude-code/memory/MEMORY.md
    [coder/claude]=.claude/projects/-home-agent--claude-lab-coder--claude-dashi-plugin-claude-code/memory/MEMORY.md
    [richard/claude]=.claude/projects/-home-agent/memory/MEMORY.md
    [auditor/claude]=.claude-auditor/projects/-home-agent--claude-lab-auditor--claude-dashi-plugin-claude-code/memory/MEMORY.md
    [lead/claude]=.claude/projects/-home-agent--claude-lab-lead--claude-dashi-plugin-claude-code/memory/MEMORY.md
    [jarvis/gpt]=.hermes-gpt/memories/MEMORY.md [coder/gpt]=.hermes-coder/memories/MEMORY.md
    [richard/gpt]=.hermes-richard/memories/MEMORY.md [auditor/gpt]=.hermes/memories/MEMORY.md
    [lead/gpt]=.hermes-lead/memories/MEMORY.md)
# mem_fixture -- each role's memory as the engines keep it: Claude = the installer's MEMORY.md index (TAG rendered) with
# one owner's rule line of that role + the note it links; Hermes = entries split by a section sign + USER.md.
# MEM0[<role>/<engine>] = sha256 of what was written (from the text, not read back): the "before" of mem_check.
declare -A MEM0=()
mem_fixture() {
    local r e f txt
    for r in "${MEM_ROLES[@]}"; do
        for e in claude gpt; do
            f="$R/home/agent/${MEM_FILE[$r/$e]}"; mkdir -p "${f%/*}"
            if [[ "$e" == claude ]]; then
                txt="$(sed 's/{{TAG}}/neurootdel-test/g' "${REPO}/templates/memory/MEMORY.md")"$'\n'"- [${r}: owner's rule](feedback-${r}-owner-rule.md) - правило владельца роли ${r}"$'\n'
                printf -- '- %s: owner said so on 2026-12-01\n' "$r" > "${f%/*}/feedback-${r}-owner-rule.md"
            else
                txt="Роль ${r}: проект site, деплой через root-заявку"$'\n§\n'"Роль ${r}: владелец просит короткие ответы"$'\n'
                printf 'owner of %s: Тест\n' "$r" > "${f%/*}/USER.md"
            fi
            printf '%s' "$txt" > "$f"
            MEM0[$r/$e]="$(printf '%s' "$txt" | sha256sum | cut -c1-16)"
        done
    done
}
# mem_sha <role> <engine> -- sha256 (16 hex) of that MEMORY.md now, MISSING when it is gone
mem_sha() { local f="$R/home/agent/${MEM_FILE[$1/$2]}"; if [[ -f "$f" ]]; then sha256sum < "$f" | cut -c1-16; else echo MISSING; fi; }
# mem_check <point> -- one check per role, named by role and switch point: each MEMORY.md of the role has the sha it
# had before the first switch; a mismatch names the engine and the file that changed
mem_check() {
    local r e now changed
    for r in "${MEM_ROLES[@]}"; do
        now=""; changed=""
        for e in claude gpt; do
            now+="$e=$(mem_sha "$r" "$e") "
            [[ "$(mem_sha "$r" "$e")" == "${MEM0[$r/$e]}" ]] || changed+=" CHANGED $e ~/${MEM_FILE[$r/$e]} (before ${MEM0[$r/$e]})"
        done
        check "memory[$r] $1: ${now% }${changed:- = before}" test -z "$changed"
    done
}
# put_receipt <tariff> [server id] [key] -- what the activation server signs for this machine
put_receipt() {
    python3 - "${REPO}/server-copy/agent-activate.py" "${KEYS}/receipt.key" "$R" "$1" "${2:-}" <<'PY'
import base64, hashlib, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
r, tariff = Path(sys.argv[3]), sys.argv[4]
mid = "".join((r / "etc/machine-id").read_text().split())
server = sys.argv[5] or hashlib.sha256((mid + "agent-za-vecher-v1").encode()).hexdigest()
lic = r / "var/lib/neurootdel/license"; lic.mkdir(parents=True, exist_ok=True)
(lic / "receipt.json").write_bytes(base64.b64decode(A.sign_receipt(A.receipt_payload("AZV-TEST-0000-0000-0001", server, tariff), Path(sys.argv[2]))))
(lic / "tariff").write_text(tariff + "\n")
(lic / "key.sha256").write_text(A.key_hash("AZV-TEST-0000-0000-0001") + "\n")   # what install.sh stores with it
PY
}
req() { printf '%s\n' "$2" >"$R/var/lib/${U}-requests/requests/$1.tmp"; mv "$R/var/lib/${U}-requests/requests/$1.tmp" "$R/var/lib/${U}-requests/requests/$1"; }
run() { bash "$R/lib/agents-root-requests.sh"; }
res() { cat "$R/var/lib/${U}-requests/results/$1.result" 2>/dev/null || true; }
has() { grep -q -- "$2" <<<"$(res "$1")"; }
# the test's own manifest of the workspace (independent of the switch's): sha256 of files, link targets, dir modes
# #2068 item 64: every role's memory too (~/.claude, ~/.claude-auditor, every Hermes home), not only .hermes
WSM_ROOTS=(.claude-lab projects .hermes .hermes-gpt .hermes-coder .hermes-richard .hermes-lead .claude .claude-auditor)
wsm() { ( cd "$R/home/agent" && e=() && for d in "${WSM_ROOTS[@]}"; do if [[ -e "$d" || -L "$d" ]]; then e+=("$d"); fi; done
    find "${e[@]}" \( -type f -printf '%m ' -exec sha256sum {} \; \) -o \( -type l -printf '%p -> %l\n' \) -o \( -type d -printf '%m %p\n' \) | LC_ALL=C sort | sha256sum | cut -c1-16 ); }
mode_now() { cat "$R/var/lib/${U}-mode/mode" 2>/dev/null || echo none; }
units() { local u o=""; for u in channel-jarvis hermes-gpt; do o+="$u:$([[ -e "$R/fake/enabled-$u" ]] && echo E || echo -)$([[ -e "$R/fake/active-$u" ]] && echo A || echo -) "; done; echo "${o% }"; }
backups() { find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l; }

# 1. grammar of the new request kind
setup; put_receipt TEAM
req g1 'mode foo'; req g2 'mode gpt extra'; req g3 'mode'; req g4 'mode gpt; rm -rf /'
run
for n in g1 g2 g3 g4; do check "grammar: rejects $n" has "$n" REJECT; done
check "grammar: nothing switched by rejected requests" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown

# 2. TEAM receipt: Claude -> GPT -> Claude from chat, workspace byte-identical, backup made
setup; put_receipt TEAM
M0=$(wsm)
mem_check "before the first switch (main agent switch)"
req s1 'mode gpt from=jarvis'
run
check "switch to gpt: DONE" has s1 'DONE mode gpt'
check "switch to gpt: says tariff TEAM and backup" has s1 'mode claude -> gpt done (tariff=TEAM'
check "switch to gpt: mode file gpt" test "$(mode_now)" = gpt
check "switch to gpt: hermes-gpt enabled+active, channel-jarvis off" test "$(units)" = "channel-jarvis:-- hermes-gpt:EA"
B1="$(find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d | head -n1)"
check "switch to gpt: backup holds unit states, units, workspace copy, manifest" \
    bash -c "[[ -s '$B1/files.tgz' && -s '$B1/manifest-before' && -f '$B1/state-claude' && -f '$B1/channel-jarvis.service' ]]"
check "switch to gpt: the backup is root-only (0700)" test "$(stat -c %a "$B1")" = 700
M1=$(wsm)
check "switch to gpt: workspace sha manifest unchanged" test "$M1" = "$M0"
mem_check "after claude->gpt (main agent switch)"
req s2 'mode claude from=jarvis'
run
check "return to claude: DONE" has s2 'DONE mode claude'
check "return to claude: mode file claude, units as at the start" bash -c "[[ '$(mode_now)' == claude && '$(units)' == 'channel-jarvis:EA hermes-gpt:--' ]]"
M2=$(wsm)
check "return to claude: workspace sha manifest unchanged after the return trip" test "$M2" = "$M0"
mem_check "after gpt->claude (main agent switch)"
echo "EVIDENCE mode-switch manifest before=$M0 after-gpt=$M1 after-return=$M2"
req s3 'mode claude'
run
check "same mode again: DONE, nothing changed" bash -c "grep -q 'already in mode claude' <<<'$(res s3)' && [[ \$(find '$R/var/lib/${U}-mode/backups' -mindepth 1 -maxdepth 1 -type d | wc -l) == 2 ]]"
teardown

# 2b. #2068 item 64: the TEAM switch (all five roles) Claude -> GPT -> Claude keeps the memory of EVERY role, checked
# per role at the three points, and the switch's own backup holds it. Units as test_mode_switch_roles.sh team_install,
# with the installer's Hermes homes (main agent ~/.hermes-gpt, Auditor ~/.hermes).
declare -A MS_CU=([jarvis]=channel-jarvis [coder]=channel-coder [richard]=claude-richard [auditor]=claude-auditor [lead]=claude-lead)
declare -A MS_GU=([jarvis]=hermes-gpt [coder]=hermes-coder [richard]=hermes-richard [auditor]=hermes-auditor [lead]=hermes-lead)
declare -A MS_HH=([jarvis]=.hermes-gpt [coder]=.hermes-coder [richard]=.hermes-richard [auditor]=.hermes [lead]=.hermes-lead)
ms_team_install() {
    local r d="$R/etc/systemd/system"
    for r in "${MEM_ROLES[@]}"; do
        if [[ "$r" == richard ]]; then
            printf '[Service]\nEnvironmentFile=/opt/richard/.env\nExecStart=/opt/richard/venv/bin/python /opt/richard/launch/richard_launch.py\n' > "$d/${MS_CU[$r]}.service"
        else
            printf '[Service]\nExecStart=/bin/bash /x/channel-start.sh %s claude --model claude-opus-5-5 --dangerously-skip-permissions\n' "${MS_CU[$r]}" > "$d/${MS_CU[$r]}.service"
        fi
        printf '[Service]\nExecStart="/x/hermes" "gateway" "run"\nEnvironment="HERMES_HOME=/home/agent/%s"\n' "${MS_HH[$r]}" > "$d/${MS_GU[$r]}.service"
        printf 'model:\n  default: gpt-%s-fixture\n  provider: openai-codex\n' "$r" > "$R/home/agent/${MS_HH[$r]}/config.yaml"
        rm -f "$R/fake/enabled-${MS_GU[$r]}" "$R/fake/active-${MS_GU[$r]}"
        : > "$R/fake/enabled-${MS_CU[$r]}"; : > "$R/fake/active-${MS_CU[$r]}"
    done
    mkdir -p "$R/opt/richard"; printf 'CLAUDE_MODEL=claude-sonnet-5-5\n' > "$R/opt/richard/.env"
}
# team_trip [<role> <claude|gpt>] -- Claude -> GPT -> Claude for the whole team; with a role given, ONLY that role's
# MEMORY.md of that engine is changed between the two switches (the substitution): mem_check must name exactly it.
declare -A TT_SHA=()
team_trip() {
    local mr="${1:-}" me="${2:-}" r e b m0 pt
    setup; put_receipt TEAM; ms_team_install
    m0=$(wsm)
    for r in "${MEM_ROLES[@]}"; do for e in claude gpt; do TT_SHA[$r/$e/before]=$(mem_sha "$r" "$e"); done; done
    mem_check "before the first switch (team)"
    req tg 'mode gpt from=jarvis'; run
    check "team claude -> gpt: DONE" has tg 'DONE mode gpt from=jarvis'
    check "team claude -> gpt: all five roles moved" has tg 'roles: jarvis channel-jarvis->hermes-gpt, coder channel-coder->hermes-coder, richard claude-richard->hermes-richard, auditor claude-auditor->hermes-auditor, lead claude-lead->hermes-lead'
    b="$(find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d | head -n1)"
    for r in "${MEM_ROLES[@]}"; do
        for e in claude gpt; do
            check "team claude -> gpt: the switch's backup holds memory[$r] $e (files.tgz + its before sha in manifest-before)" \
                bash -c 'tar -tzf "$1/files.tgz" | grep -qxF -- "$2" && grep -qF -- " $2 $3" "$1/manifest-before"' _ "$b" "${MEM_FILE[$r/$e]}" "${MEM0[$r/$e]}"
        done
    done
    mem_check "after claude->gpt (team)"
    for r in "${MEM_ROLES[@]}"; do for e in claude gpt; do TT_SHA[$r/$e/gpt]=$(mem_sha "$r" "$e"); done; done
    check "team claude -> gpt: whole-tree workspace sha manifest unchanged" test "$(wsm)" = "$m0"
    if [[ -n "$mr" ]]; then
        printf -- '- [substitution test](feedback-substitution.md) - only %s %s changed\n' "$mr" "$me" >> "$R/home/agent/${MEM_FILE[$mr/$me]}"
        echo "SUBSTITUTION between the switches: only memory[$mr] $me ~/${MEM_FILE[$mr/$me]} changed"
    fi
    req tc 'mode claude from=jarvis'; run
    check "team gpt -> claude: DONE" has tc 'DONE mode claude from=jarvis'
    mem_check "after gpt->claude (team)"
    for r in "${MEM_ROLES[@]}"; do for e in claude gpt; do TT_SHA[$r/$e/claude]=$(mem_sha "$r" "$e"); done; done
    check "team gpt -> claude: whole-tree workspace sha manifest unchanged" test "$(wsm)" = "$m0"
    for r in "${MEM_ROLES[@]}"; do for e in claude gpt; do
        pt="${TT_SHA[$r/$e/before]} ${TT_SHA[$r/$e/gpt]} ${TT_SHA[$r/$e/claude]}"
        echo "EVIDENCE memory-table role=$r engine=$e$([[ "${MEM_PRIMARY[$r]}" == "$e" ]] && echo '(primary)') before/after-gpt/after-claude: $pt"
    done; done
    teardown
}
# MS_MUTATE_ROLE=<role> [MS_MUTATE_ENGINE=claude|gpt]: the substitution inside the counted run (the suite goes red on
# that role's check), used to show the failing line; unset = the plain trip, every check green
MS_MR="${MS_MUTATE_ROLE:-}"; MS_ME=""
if [[ -n "$MS_MR" ]]; then
    [[ " ${MEM_ROLES[*]} " == *" $MS_MR "* ]] || { echo "MS_MUTATE_ROLE: one of ${MEM_ROLES[*]}" >&2; exit 2; }
    MS_ME="${MS_MUTATE_ENGINE:-${MEM_PRIMARY[$MS_MR]}}"
    [[ "$MS_ME" == claude || "$MS_ME" == gpt ]] || { echo "MS_MUTATE_ENGINE: claude or gpt" >&2; exit 2; }
fi
team_trip "$MS_MR" "$MS_ME"

# substitution test: per role, per engine, only that MEMORY.md changes between the switches; the run (in a subshell,
# its counts its own) must fail on exactly the check of that role after gpt->claude and on the whole-tree manifest,
# and on nothing else: the other four roles' checks pass at every point
DETECTED=0
for r in "${MEM_ROLES[@]}"; do
    for e in "${MEM_PRIMARY[$r]}" $([[ "${MEM_PRIMARY[$r]}" == claude ]] && echo gpt || echo claude); do
        out="${KEYS}/subst-$r-$e.out"
        ( PASS=0; FAIL=0; team_trip "$r" "$e" ) > "$out" 2>&1 || true
        mfail="$(grep '^FAIL memory\[' "$out" || true)"
        others_ok="$(grep -c '^ok   memory\[' "$out" || true)"
        allfail="$(grep -c '^FAIL ' "$out" || true)"
        check "substitution $r/$e: the only failing role check is memory[$r] after gpt->claude, naming $e" \
            bash -c '[[ "$(wc -l <<<"$1")" == 1 && "$1" == "FAIL memory[$2] after gpt->claude (team): "*"CHANGED $3 "* ]]' _ "$mfail" "$r" "$e"
        check "substitution $r/$e: the other roles' checks passed at all 3 points (14 of 15 role checks ok)" test "$others_ok" = 14
        check "substitution $r/$e: nothing else failed but the whole-tree manifest after gpt->claude (2 FAIL lines)" \
            bash -c '[[ "$1" == 2 ]] && grep -q "^FAIL team gpt -> claude: whole-tree workspace sha manifest unchanged" "$2"' _ "$allfail" "$out"
        if [[ "$mfail" == "FAIL memory[$r] after gpt->claude"* && "$others_ok" == 14 && "$allfail" == 2 && "$e" == "${MEM_PRIMARY[$r]}" ]]; then
            DETECTED=$((DETECTED + 1))
        fi
        echo "EVIDENCE substitution role=$r engine=$e failing: ${mfail:-<none>} | other role checks ok: $others_ok/14 | FAIL lines: $allfail"
    done
done
check "substitution: detection per role $DETECTED/5" test "$DETECTED" = 5
echo "EVIDENCE substitution detection $DETECTED/5"

# 2c. #2068 item 64 r2 (Codex stage34 P2): the memory of every role comes back from the switch's backup after a FORCED
# rollback. The damage comes after the snapshot (every engine down, files.tgz written) and is the agent's own write:
# only the agent writes memory, the switch never does. The switch is then made to fail on the LAST role (hermes-lead
# does not start), so all five roles are rolled back. The contract (H3, Codex r1; header of the switch, docs):
#   - the rollback restores units + mode file and never touches the workspace: a damaged MEMORY.md stays as the agent
#     left it, an undamaged one is not touched at all (sha, inode, mtime, ctime), and the result says the workspace
#     changed and that the before snapshot is in the backup;
#   - the restore is the owner's step from that backup, as the agent user: runuser -u <agent> -- tar -xzf - -C <home>
#     < <backup>/files.tgz (here the caller: test mode has no runuser). After it every MEMORY.md has exactly its sha
#     in manifest-before; restoring one role's memory dirs from the same archive leaves the other roles untouched.
# A rollback that wrote memory back itself would discard what the agent wrote during a failed switch (H3).
mem_path() { printf '%s/home/agent/%s' "$R" "${MEM_FILE[$1/$2]}"; }
mem_full() { local f; f="$(mem_path "$1" "$2")"; if [[ -f "$f" ]]; then sha256sum < "$f" | cut -d' ' -f1; else echo MISSING; fi; }
# mem_stat <role> <engine> -- sha + inode + mtime + ctime: equal = the file was not written, replaced or chmod-ed
mem_stat() { local f; f="$(mem_path "$1" "$2")"; if [[ -f "$f" ]]; then echo "$(mem_full "$1" "$2") $(stat -c '%i %y %z' -- "$f")"; else echo MISSING; fi; }
# manifest_sha <backup dir> <rel path> -- the file's sha256 as the switch's manifest-before recorded it
manifest_sha() { awk -v p="$2" '$1 == "f" && $3 == p { print $4; exit }' "$1/manifest-before"; }
team_units() { local r o=""; for r in "${MEM_ROLES[@]}"; do
    o+="${MS_CU[$r]}:$([[ -e "$R/fake/enabled-${MS_CU[$r]}" ]] && echo E || echo -)$([[ -e "$R/fake/active-${MS_CU[$r]}" ]] && echo A || echo -) "
    o+="${MS_GU[$r]}:$([[ -e "$R/fake/enabled-${MS_GU[$r]}" ]] && echo E || echo -)$([[ -e "$R/fake/active-${MS_GU[$r]}" ]] && echo A || echo -) "; done; echo "${o% }"; }
DAMAGED_SHA="$(printf 'DAMAGED\n' | sha256sum | cut -d' ' -f1)"
# rb_restore <label> <role...> -- the named roles' memory is damaged after the snapshot (Claude MEMORY.md overwritten,
# GPT MEMORY.md deleted), the team switch claude -> gpt fails on the last role and rolls back; then the checks above
rb_restore() {
    local label=$1 r e b u0 rc=0 dmg; shift
    local -a dam=("$@") dirs=()
    local -A st0=()
    setup; put_receipt TEAM; ms_team_install
    u0="$(team_units)"; local m0; m0=$(wsm)
    : > "$R/fake/damage-overwrite"; : > "$R/fake/damage-remove"
    for r in "${dam[@]}"; do
        printf '%s\n' "${MEM_FILE[$r/claude]}" >> "$R/fake/damage-overwrite"
        printf '%s\n' "${MEM_FILE[$r/gpt]}" >> "$R/fake/damage-remove"
    done
    for r in "${MEM_ROLES[@]}"; do for e in claude gpt; do st0[$r/$e]="$(mem_stat "$r" "$e")"; done; done
    cat > "$R/bin/systemctl.dmg" <<'EOF'
#!/usr/bin/env bash
# the agent's own writes once every engine is down and the snapshot is made: at the first start of the switch
F="$NEUROOTDEL_RR_ROOT/fake"; H="$NEUROOTDEL_RR_ROOT/home/agent"
if [[ "$1" == start && ! -e "$F/damaged" ]]; then
    : > "$F/damaged"
    if compgen -G "$NEUROOTDEL_RR_ROOT/var/lib/*-mode/backups/*/snapshot-ok" >/dev/null; then : > "$F/damaged-after-snapshot"; fi
    while IFS= read -r p; do printf 'DAMAGED\n' > "$H/$p"; done < "$F/damage-overwrite"
    while IFS= read -r p; do rm -f -- "$H/$p"; done < "$F/damage-remove"
fi
exec "$NEUROOTDEL_RR_ROOT/bin/systemctl" "$@"
EOF
    chmod +x "$R/bin/systemctl.dmg"
    : > "$R/fake/fail-start-hermes-lead"   # the forced failure: the last role's target engine does not start
    NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.dmg" bash "$R/lib/agent-mode-switch.sh" gpt > "$R/out" 2>&1 || rc=$?
    rm -f "$R/fake/fail-start-hermes-lead"
    check "$label: forced failure on the last role rolled the whole team back (rc 5)" \
        bash -c '[[ $1 == 5 ]] && grep -qF "rolled back to claude; roles rolled back: jarvis coder richard auditor lead" "$2"' _ "$rc" "$R/out"
    check "$label: the damage came after the switch's snapshot (snapshot-ok was there)" test -e "$R/fake/damaged-after-snapshot"
    check "$label: every role's units are back as before" test "$(team_units)" = "$u0"
    b="$(find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d | head -n1)"
    for r in "${MEM_ROLES[@]}"; do
        dmg=0; [[ " ${dam[*]} " == *" $r "* ]] && dmg=1
        for e in claude gpt; do
            check "$label: manifest-before holds memory[$r] $e with its sha before the switch" \
                test "$(manifest_sha "$b" "${MEM_FILE[$r/$e]}" | cut -c1-16)" = "${MEM0[$r/$e]}"
            if (( dmg )); then
                if [[ "$e" == claude ]]; then
                    check "$label: the rollback keeps memory[$r] claude as the agent left it (H3, not written by root)" \
                        test "$(mem_full "$r" claude)" = "$DAMAGED_SHA"
                else
                    check "$label: the rollback keeps memory[$r] gpt as the agent left it (deleted, H3)" test "$(mem_full "$r" gpt)" = MISSING
                fi
            else
                check "$label: the rollback did not touch undamaged memory[$r] $e (sha, inode, mtime, ctime)" test "$(mem_stat "$r" "$e")" = "${st0[$r/$e]}"
            fi
        done
    done
    check "$label: the result says the agent changed the workspace and the before snapshot is in the backup" \
        grep -q 'workspace changed by the agent since the switch started (.*), kept as is; the before snapshot is in the backup' "$R/out"
    # the owner's restore, as the agent user: the whole archive (documented command) when every role was damaged,
    # else only the damaged roles' memory dirs
    # (a failing tar is a FAIL below, never the end of the suite)
    local trc=0
    if (( ${#dam[@]} == ${#MEM_ROLES[@]} )); then
        tar -xzf - -C "$R/home/agent" < "$b/files.tgz" 2> "$R/restore.err" || trc=$?
    else
        for r in "${dam[@]}"; do dirs+=("${MEM_FILE[$r/claude]%/*}" "${MEM_FILE[$r/gpt]%/*}"); done
        tar -xzf - -C "$R/home/agent" -- "${dirs[@]}" < "$b/files.tgz" 2> "$R/restore.err" || trc=$?
    fi
    check "$label: the owner's restore from files.tgz ran clean (tar rc $trc$([[ -s "$R/restore.err" ]] && printf ': %s' "$(head -n1 "$R/restore.err")"))" \
        test "$trc" = 0
    for r in "${MEM_ROLES[@]}"; do
        dmg=0; [[ " ${dam[*]} " == *" $r "* ]] && dmg=1
        for e in claude gpt; do
            if (( dmg )); then
                check "$label: restored from the backup, memory[$r] $e = its sha in manifest-before" \
                    test "$(mem_full "$r" "$e")" = "$(manifest_sha "$b" "${MEM_FILE[$r/$e]}")"
            else
                check "$label: the restore of the damaged roles did not touch memory[$r] $e (sha, inode, mtime, ctime)" \
                    test "$(mem_stat "$r" "$e")" = "${st0[$r/$e]}"
            fi
            echo "EVIDENCE rollback-restore case=$label role=$r engine=$e damaged=$dmg before=${MEM0[$r/$e]} manifest=$(manifest_sha "$b" "${MEM_FILE[$r/$e]}" | cut -c1-16) after-restore=$(mem_full "$r" "$e" | cut -c1-16)"
        done
    done
    check "$label: after the restore the whole-tree workspace sha manifest is as before the switch" test "$(wsm)" = "$m0"
    teardown
}
rb_restore "rollback+restore, all 5 roles damaged" "${MEM_ROLES[@]}"
for r in "${MEM_ROLES[@]}"; do rb_restore "rollback+restore, only $r damaged" "$r"; done

# 3. the tariff gate: refused before anything changes
refused() {   # <name> <expected text>: the request failed, nothing changed, no backup
    check "$1: FAIL result" has "$1" "FAIL mode gpt"
    check "$1: says why" has "$1" "$2"
    check "$1: units unchanged" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
    check "$1: mode file not written, no backup" bash -c "[[ '$(mode_now)' == none && '$(backups)' == 0 ]]"
    check "$1: workspace unchanged" test "$(wsm)" = "$M0"
}
setup; put_receipt SOLO; M0=$(wsm); req solo 'mode gpt'; run; refused solo 'tariff refused (rc 6)'; teardown
setup; put_receipt SOLO; printf 'TEAM\n' > "$R/var/lib/neurootdel/license/tariff"; M0=$(wsm)
req edited 'mode gpt'; run; refused edited 'tariff refused (rc 7)'; teardown
setup; put_receipt TEAM; python3 - "$R/var/lib/neurootdel/license/receipt.json" <<'PY'
import base64, json, sys
d = json.load(open(sys.argv[1])); b = json.loads(base64.b64decode(d["payload"])); b["tariff"] = "AGENCY"
d["payload"] = base64.b64encode(json.dumps(b, sort_keys=True, separators=(",", ":")).encode()).decode()
open(sys.argv[1], "w").write(json.dumps(d))
PY
printf 'AGENCY\n' > "$R/var/lib/neurootdel/license/tariff"; M0=$(wsm)
req forged 'mode gpt'; run; refused forged 'tariff refused (rc 3)'; teardown
setup; put_receipt TEAM "$(printf 'c%.0s' {1..64})"; M0=$(wsm); req othersrv 'mode gpt'; run; refused othersrv 'tariff refused (rc 5)'; teardown
setup; M0=$(wsm); req norcpt 'mode gpt'; run; refused norcpt 'tariff refused'; teardown
setup; put_receipt TEAM; cp "${REPO}/lib/azv-receipt.pub" "$R/lib/azv-receipt.pub"; M0=$(wsm)
req placeholder 'mode gpt'; run; refused placeholder 'tariff refused (rc 3)'; teardown
setup; put_receipt TEAM; rm "$R/etc/systemd/system/hermes-gpt.service"; M0=$(wsm)
req noengine 'mode gpt'; run; refused noengine 'engine (hermes-gpt) is not installed'; teardown

# 4. failures after the backup: everything rolls back
rolled_back() {   # <name>
    check "$1: FAIL says rolled back" has "$1" 'rolled back to claude'
    check "$1: units back as before" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
    check "$1: mode file back (none before)" test "$(mode_now)" = none
    check "$1: workspace byte-identical to before" test "$(wsm)" = "$M0"
    check "$1: a backup was made first" test "$(backups)" = 1
}
setup; put_receipt TEAM; M0=$(wsm); : > "$R/fake/fail-start-hermes-gpt"
req failstart 'mode gpt'; run; rolled_back failstart; teardown
setup; put_receipt TEAM; M0=$(wsm); : > "$R/fake/die-hermes-gpt"
req dies 'mode gpt'; run; rolled_back dies; teardown
# H3 (Codex r1): a workspace write during the switch is the agent's own work: kept and reported, not rolled back
setup; put_receipt TEAM; M0=$(wsm); : > "$R/fake/touch-ws-hermes-gpt"
req touched 'mode gpt'; run
check "H3 touched: the switch is DONE (a workspace write is not a failure)" has touched 'DONE mode gpt'
check "H3 touched: says the agent changed the workspace and it was kept" has touched 'workspace changed by the agent since the switch started'
check "H3 touched: the file the agent added is kept" test -e "$R/home/agent/projects/site/added.txt"
check "H3 touched: the agent's edit of CLAUDE.md is kept" grep -q changed "$R/home/agent/.claude-lab/jarvis/.claude/CLAUDE.md"
check "H3 touched: the 0600 mode of a project file is kept" test "$(stat -c %a "$R/home/agent/projects/site/index.html")" = 600
teardown
# H3: the switch fails AND the agent wrote meanwhile: units and mode go back, the agent's writes stay
setup; put_receipt TEAM; : > "$R/fake/touch-ws-hermes-gpt"; : > "$R/fake/die-hermes-gpt"
req touchdie 'mode gpt'; run
check "H3 touched+fail: rolled back" has touchdie 'rolled back to claude'
check "H3 touched+fail: units back" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
check "H3 touched+fail: the agent's new file is NOT deleted by root" test -e "$R/home/agent/projects/site/added.txt"
check "H3 touched+fail: the agent's edit is NOT reverted by root" grep -q changed "$R/home/agent/.claude-lab/jarvis/.claude/CLAUDE.md"
teardown

# C1 (Codex r1): names with a newline in the workspace must never make root delete a file outside it
setup; put_receipt TEAM
V="$R/victim"; mkdir -p "$V"; printf 'precious\n' > "$V/keep.txt"
printf '%s' "$V" > "$R/fake/evil-ws-hermes-gpt"; : > "$R/fake/die-hermes-gpt"
req evil 'mode gpt'; run
check "C1 newline names: the run failed and rolled back" has evil 'rolled back to claude'
check "C1 newline names: the file outside the workspace is still there" test "$(cat "$V/keep.txt" 2>/dev/null)" = precious
check "C1 newline names: root deleted nothing in the workspace either" test -e "$R/home/agent/projects/added-by-agent.txt"
teardown

# C2 (Codex r1): a workspace parent swapped for a link between backup and restore: root writes nothing through it
setup; put_receipt TEAM
V="$R/victim2"; mkdir -p "$V"
printf '%s' "$V" > "$R/fake/swap-ws-hermes-gpt"; : > "$R/fake/die-hermes-gpt"
req swap 'mode gpt'; run
check "C2 swapped parent: the run failed and rolled back" has swap 'rolled back to claude'
check "C2 swapped parent: nothing written into the link target outside the workspace" test -z "$(ls -A "$V")"
check "C2 swapped parent: the backup has no absolute paths (agent-relative snapshot)" \
    bash -c "! tar -tzf \"\$(find '$R/var/lib/${U}-mode/backups' -name files.tgz | head -n1)\" | grep -q '^/'"
teardown

# H1 (Codex r1): every backup step is checked; a missing piece = nothing changed
setup; put_receipt TEAM; M0=$(wsm); chmod 000 "$R/etc/systemd/system/channel-jarvis.service"
req bkcp 'mode gpt'; run
chmod 644 "$R/etc/systemd/system/channel-jarvis.service"
check "H1 unit file not copyable: FAIL backup failed" has bkcp 'backup failed'
check "H1 unit file not copyable: units unchanged" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
check "H1 unit file not copyable: mode file not written, no backup left" bash -c "[[ '$(mode_now)' == none && '$(backups)' == 0 ]]"
teardown
setup; put_receipt TEAM; : > "$R/fake/err-query"
req bkst 'mode gpt'; run
check "H1/H2 systemctl gives no unit state: FAIL backup failed, never guessed as disabled" has bkst 'backup failed'
check "H1/H2 systemctl gives no unit state: units unchanged" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown
setup; put_receipt TEAM; mkdir -p "$R/var/lib/${U}-mode"; : > "$R/var/lib/${U}-mode/backups"   # a file where the dir goes
req bkmk 'mode gpt'; run
check "H1 backup dir cannot be made (mktemp): FAIL backup failed" has bkmk 'backup failed'
check "H1 backup dir cannot be made: units unchanged" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown

# H2 (Codex r1): a rollback whose systemctl disable/stop fails is NOT reported as rolled back: rc 6
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"
req rbdis 'mode gpt'; run
check "H2 disable fails in rollback: FAIL says the rollback did not finish" has rbdis 'rollback did not finish'
check "H2 disable fails in rollback: never says rolled back" bash -c "! grep -q 'rolled back to' <<<'$(res rbdis)'"
check "H2 disable fails in rollback: names the backup dir" has rbdis "restore from $R/var/lib/${U}-mode/backups/"
teardown
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >/dev/null 2>&1 || rc=$?
check "H2 disable fails in rollback: exit code 6 (direct call)" test "$rc" = 6
teardown
# the target comes up, the mode file cannot be written, and the target then refuses to stop: still active
setup; put_receipt TEAM; : > "$R/fake/fail-stop-hermes-gpt"; mkdir -p "$R/var/lib/${U}-mode/mode.new"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H2 stop fails in rollback: exit code 6" test "$rc" = 6
check "H2 stop fails in rollback: says it did not finish" grep -q 'rollback did not finish' "$R/out"
check "H2 stop fails in rollback: the result is the last line" bash -c "tail -n1 '$R/out' | grep -q 'restore from .*/backups/.* by hand'"
teardown

# H-R3-1 (Codex r3): an unfinished switch must never leave both engines up, and the installer must see it.
# guard_rc -- rc of install.sh's engine guard (the first step of main, also run by activation / --update) here
guard_rc() {
    (
        export INSTALL_SH_SOURCED_FOR_TESTING=1 NEUROOTDEL_AZV_LICENSE_DIR="$R/var/lib/neurootdel/license"
        # shellcheck disable=SC1091
        source "${REPO}/install.sh"
        set +e
        AZV_MODE_FILE="$R/var/lib/${U}-mode/mode"
        azv_engine_guard
    ) >"$R/guard.out" 2>"$R/guard.err"
    echo $?
}
MARK="var/lib/${U}-mode/switch-unfinished"
# GPT came up, the mode file cannot be written, the rollback's `stop hermes-gpt` fails and GPT stays active
setup; put_receipt TEAM; : > "$R/fake/fail-stop-hermes-gpt"; mkdir -p "$R/var/lib/${U}-mode/mode.new"
check "H-R3-1 before: the installer guard lets a Claude-mode server through" test "$(guard_rc)" = 0
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R3-1 GPT active, mode write fails, stop GPT fails: rc 6" test "$rc" = 6
check "H-R3-1 (the scenario happened: hermes-gpt is still active)" test -e "$R/fake/active-hermes-gpt"
check "H-R3-1 Claude is NOT started next to the running GPT" test ! -e "$R/fake/active-channel-jarvis"
check "H-R3-1 Claude is left disabled too (a reboot does not start it next to GPT)" test ! -e "$R/fake/enabled-channel-jarvis"
check "H-R3-1 the result says why Claude was not started" grep -q 'hermes-gpt not confirmed stopped' "$R/out"
check "H-R3-1 a persistent switch-unfinished marker names the backup" grep -q "backups/" "$R/$MARK"
check "H-R3-1 a repeated install / activation / update is blocked by the installer guard" test "$(guard_rc)" != 0
check "H-R3-1 the installer says the switch did not finish and how to resolve it" \
    bash -c "grep -q 'не завершилась' '$R/guard.err' && grep -q 'agent-mode-switch.sh resolved' '$R/guard.err'"
rc=0; bash "$R/lib/agent-mode-switch.sh" claude >"$R/out2" 2>&1 || rc=$?
check "H-R3-1 a new switch is refused while unfinished (rc 6), nothing started" \
    bash -c "[[ $rc == 6 && ! -e '$R/fake/active-channel-jarvis' ]] && grep -q 'earlier switch did not finish' '$R/out2'"
check "H-R3-1 status names the unfinished switch" bash -c "bash '$R/lib/agent-mode-switch.sh' status | grep -q 'unfinished-switch: backup '"
rc=0; bash "$R/lib/agent-mode-switch.sh" resolved >"$R/out3" 2>&1 || rc=$?
check "H-R3-1 resolved refuses while GPT still runs and Claude is down (rc 6), marker kept" \
    bash -c "[[ $rc == 6 && -e '$R/$MARK' ]]"
# the owner restores by hand: GPT stopped (it is already disabled), Claude started
rm -f "$R/fake/fail-stop-hermes-gpt" "$R/fake/active-hermes-gpt"
: > "$R/fake/enabled-channel-jarvis"; : > "$R/fake/active-channel-jarvis"
rmdir "$R/var/lib/${U}-mode/mode.new"   # the cause of the failed mode write is gone too
rc=0; bash "$R/lib/agent-mode-switch.sh" resolved >"$R/out3" 2>&1 || rc=$?
check "H-R3-1 resolved after the manual restore: rc 0, mode file claude, marker gone" \
    bash -c "[[ $rc == 0 && '$(cat "$R/var/lib/${U}-mode/mode" 2>/dev/null)' == claude && ! -e '$R/$MARK' ]]"
check "H-R3-1 after resolved the installer guard lets it through again" test "$(guard_rc)" = 0
teardown
# the switch is killed after the target started and before the mode file was written (no mode file before)
setup; put_receipt TEAM
cat > "$R/bin/systemctl.kill" <<EOF
#!/usr/bin/env bash
"$R/bin/systemctl" "\$@"; rc=\$?
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then kill -9 "\$PPID"; fi
exit \$rc
EOF
chmod +x "$R/bin/systemctl.kill"
rc=0; NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.kill" bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R3-1 killed between start and mode write: (the kill happened, GPT active, no mode file)" \
    bash -c "[[ $rc == 137 && -e '$R/fake/active-hermes-gpt' && ! -e '$R/var/lib/${U}-mode/mode' ]]"
check "H-R3-1 killed between start and mode write: the marker stays" test -e "$R/$MARK"
check "H-R3-1 killed between start and mode write: the installer guard blocks" test "$(guard_rc)" != 0
rc=0; bash "$R/lib/agent-mode-switch.sh" resolved >"$R/out3" 2>&1 || rc=$?
check "H-R3-1 killed run, one engine up (GPT): resolved writes mode gpt and clears the marker" \
    bash -c "[[ $rc == 0 && '$(cat "$R/var/lib/${U}-mode/mode" 2>/dev/null)' == gpt && ! -e '$R/$MARK' ]]"
g="$(guard_rc)"
check "H-R3-1 killed run resolved to GPT: the installer still refuses (GPT mode now recorded)" \
    bash -c "[[ $g != 0 ]] && grep -q 'mode claude' '$R/guard.err'"
teardown
# the rollback stops the target but cannot disable it: the old engine is not enabled next to it (both at boot)
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R3-1 target still enabled after the rollback: rc 6, the marker stays" bash -c "[[ $rc == 6 && -e '$R/$MARK' ]]"
check "H-R3-1 target still enabled: the old engine is left disabled and stopped (never both enabled)" \
    bash -c "[[ -e '$R/fake/enabled-hermes-gpt' && ! -e '$R/fake/enabled-channel-jarvis' && ! -e '$R/fake/active-channel-jarvis' ]]"
teardown
# a target already running next to the current engine (started by hand): refused before anything changes
setup; put_receipt TEAM; : > "$R/fake/active-hermes-gpt"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R3-1 target already running: refused (rc 5), nothing changed, no backup, no marker" \
    bash -c "[[ $rc == 5 && '$(units)' == 'channel-jarvis:EA hermes-gpt:-A' && '$(backups)' == 0 && ! -e '$R/$MARK' ]] && grep -q 'already active' '$R/out'"
teardown

# H-R4-1 (Codex r4): both engines enabled for autostart (Claude EA, GPT E-) and the GPT start fails: the switch
# must not "restore" two enabled engines and call it rolled back. Refused before anything changes.
setup; put_receipt TEAM; : > "$R/fake/enabled-hermes-gpt"; : > "$R/fake/fail-start-hermes-gpt"
check "H-R4-1 (the scenario: channel-jarvis:EA hermes-gpt:E-)" test "$(units)" = "channel-jarvis:EA hermes-gpt:E-"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R4-1 both engines enabled: refused (rc 5), says why" \
    bash -c "[[ $rc == 5 ]] && tail -n1 '$R/out' | grep -q 'both engines are enabled for autostart'"
check "H-R4-1 both engines enabled: nothing changed (no stop/start/enable/disable, units as before)" \
    bash -c "[[ '$(units)' == 'channel-jarvis:EA hermes-gpt:E-' ]] && ! grep -qE '^(stop|start|enable|disable) ' '$R/fake/calls'"
check "H-R4-1 both engines enabled: no backup, no marker, never 'rolled back'" \
    bash -c "[[ '$(backups)' == 0 && ! -e '$R/$MARK' ]] && ! grep -q 'rolled back' '$R/out'"
teardown
# the same incompatible saved states reach the rollback anyway (the backup says GPT was enabled too: here forged
# after the preflight, at the first change): the rollback never re-enables Claude next to an enabled GPT, rc 6
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"
cat > "$R/bin/systemctl.forge" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == stop && "\$2" == channel-jarvis && ! -e "$R/fake/forged" ]]; then
    : > "$R/fake/forged"; : > "$R/fake/enabled-hermes-gpt"
    for d in "$R/var/lib/${U}-mode/backups"/*/; do printf 'enabled inactive\n' > "\$d/state-gpt"; done
fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.forge"
rc=0; NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.forge" bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H-R4-1 rollback with both saved enabled: rc 6, marker kept, never 'rolled back'" \
    bash -c "[[ -e '$R/fake/forged' && $rc == 6 && -e '$R/$MARK' ]] && ! grep -q 'rolled back to' '$R/out'"
check "H-R4-1 rollback with both saved enabled: never two engines enabled (Claude left disabled and stopped)" \
    bash -c "[[ ! ( -e '$R/fake/enabled-channel-jarvis' && -e '$R/fake/enabled-hermes-gpt' ) && ! -e '$R/fake/active-channel-jarvis' ]]"
check "H-R4-1 rollback with both saved enabled: the installer guard refuses" test "$(guard_rc)" != 0
teardown

# M-R4-1 (Codex r4): the mode file is a directory. `resolved` must not publish into it and clear the marker.
setup; put_receipt TEAM
cat > "$R/bin/systemctl.kill" <<EOF
#!/usr/bin/env bash
"$R/bin/systemctl" "\$@"; rc=\$?
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then kill -9 "\$PPID"; fi
exit \$rc
EOF
chmod +x "$R/bin/systemctl.kill"
rc=0; NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.kill" bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "M-R4-1 (the scenario: killed switch, GPT EA, Claude --, marker)" \
    bash -c "[[ $rc == 137 && '$(units)' == 'channel-jarvis:-- hermes-gpt:EA' && -e '$R/$MARK' ]]"
mkdir "$R/var/lib/${U}-mode/mode"
rc=0; bash "$R/lib/agent-mode-switch.sh" resolved >"$R/out3" 2>&1 || rc=$?
check "M-R4-1 mode file is a directory: resolved rc 6, marker kept" bash -c "[[ $rc == 6 && -e '$R/$MARK' ]]"
check "M-R4-1 mode file is a directory: nothing published inside it" \
    bash -c "[[ -z \"\$(ls -A '$R/var/lib/${U}-mode/mode')\" && ! -e '$R/var/lib/${U}-mode/mode.new' ]]"
check "M-R4-1 mode file is a directory: the installer guard refuses" test "$(guard_rc)" != 0
rm -rf "$R/var/lib/${U}-mode/mode"
rc=0; bash "$R/lib/agent-mode-switch.sh" resolved >"$R/out3" 2>&1 || rc=$?
check "M-R4-1 directory gone: resolved writes the regular mode file gpt and clears the marker" \
    bash -c "[[ $rc == 0 && -f '$R/var/lib/${U}-mode/mode' && '$(cat "$R/var/lib/${U}-mode/mode" 2>/dev/null)' == gpt && ! -e '$R/$MARK' ]]"
teardown
# the main switch with a directory where the mode file goes: refused before anything changes, the mode never
# lands inside the directory with rc 0
setup; put_receipt TEAM; mkdir -p "$R/var/lib/${U}-mode/mode"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "M-R4-1 switch with a directory as mode file: not done (rc != 0), nothing inside the directory" \
    bash -c "[[ $rc != 0 && -z \"\$(ls -A '$R/var/lib/${U}-mode/mode')\" ]]"
check "M-R4-1 switch with a directory as mode file: refused, units unchanged, no marker" \
    bash -c "[[ $rc == 5 && '$(units)' == 'channel-jarvis:EA hermes-gpt:--' && ! -e '$R/$MARK' ]] && grep -q 'not a regular file' '$R/out'"
teardown
# the directory appears during the switch (after the preflight, when GPT starts): the mode is never published
# into it with rc 0; the switch does not finish cleanly and the marker stays
setup; put_receipt TEAM
cat > "$R/bin/systemctl.mkdir" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then mkdir -p "$R/var/lib/${U}-mode/mode"; fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.mkdir"
rc=0; NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.mkdir" bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "M-R4-1 directory made mid-switch: not done, nothing inside it, marker kept (rc 6), guard refuses" \
    bash -c "[[ $rc == 6 && -z \"\$(ls -A '$R/var/lib/${U}-mode/mode')\" && -e '$R/$MARK' && '$(guard_rc)' != 0 ]]"
check "M-R4-1 directory made mid-switch: GPT stopped again, never two engines enabled" \
    bash -c "[[ ! -e '$R/fake/active-hermes-gpt' && ! ( -e '$R/fake/enabled-channel-jarvis' && -e '$R/fake/enabled-hermes-gpt' ) ]]"
teardown

# H2 (review): an engine saved while still starting (activating) is started again by the rollback
setup; put_receipt TEAM; rm -f "$R/fake/active-channel-jarvis"; : > "$R/fake/activating-channel-jarvis"
: > "$R/fake/fail-start-hermes-gpt"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
check "H2 old engine was activating: rolled back (rc 5)" test "$rc" = 5
check "H2 old engine was activating: it runs again after the rollback" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown
# H1 (review): the workspace cannot be listed / snapshotted as the agent: no switch
setup; put_receipt TEAM; chmod 000 "$R/home/agent/projects"
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>&1 || rc=$?
chmod 755 "$R/home/agent/projects"
check "H1 workspace not readable for the snapshot: failed and rolled back (rc 5)" test "$rc" = 5
check "H1 workspace not readable: says snapshot" grep -q 'workspace snapshot' "$R/out"
check "H1 workspace not readable: units as before" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown

# M2 (Codex r1): one lock with --update / --update-rollback / activation (install.sh azv_state_lock)
setup; put_receipt TEAM
mkdir -p "$R/var/lib/neurootdel"
( exec 9>"$R/var/lib/neurootdel/state.lock"; flock 9; : > "$R/locked"; sleep 5 ) &
LP=$!
for _ in $(seq 50); do [[ -e "$R/locked" ]] && break; sleep 0.1; done
req locked 'mode gpt'; run
kill "$LP" 2>/dev/null || true; wait "$LP" 2>/dev/null || true
check "M2 update holds the state lock: mode switch refused" has locked 'FAIL mode gpt'
check "M2 update holds the state lock: says what runs" has locked 'update'
check "M2 update holds the state lock: units unchanged, no backup" bash -c "[[ '$(units)' == 'channel-jarvis:EA hermes-gpt:--' && '$(backups)' == 0 ]]"
teardown

# M4 (Codex r1): a valid TEAM receipt of ANOTHER key of this server does not count for this installation
setup; put_receipt TEAM
python3 -c 'import hashlib,sys; print(hashlib.sha256(b"AZV-0THR-0000-0000-0009").hexdigest())' > "$R/var/lib/neurootdel/license/key.sha256"
M0=$(wsm); req otherkey 'mode gpt'; run; refused otherkey 'tariff refused (rc 4)'
teardown
setup; put_receipt TEAM; rm "$R/var/lib/neurootdel/license/key.sha256"
M0=$(wsm); req nokeysha 'mode gpt'; run; refused nokeysha 'not bound to the key'
teardown

# M5 (Codex r1): the reason of a tariff refusal is IN the one result line (not a separate line that can get lost)
setup; put_receipt SOLO
rc=0; bash "$R/lib/agent-mode-switch.sh" gpt >"$R/out" 2>"$R/err" || rc=$?
check "M5 direct call: rc 3" test "$rc" = 3
check "M5 direct call: one line carries both the refusal and its reason" grep -q 'mode switch refused: tariff refused (rc 6).*nothing changed' "$R/err"
teardown

# M1 (Codex r1): a licence write cut after its commit point is finished before the check, not refused
setup; put_receipt SOLO
L="$R/var/lib/neurootdel/license"
python3 - "${REPO}/server-copy/agent-activate.py" "${KEYS}/receipt.key" "$R" <<'PY'
import base64, hashlib, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("agent_activate", sys.argv[1]); A = importlib.util.module_from_spec(spec)
sys.modules["agent_activate"] = A; spec.loader.exec_module(A)
r = Path(sys.argv[3]); mid = "".join((r / "etc/machine-id").read_text().split())
server = hashlib.sha256((mid + "agent-za-vecher-v1").encode()).hexdigest()
lic = r / "var/lib/neurootdel/license"
raw = base64.b64decode(A.sign_receipt(A.receipt_payload("AZV-TEST-0000-0000-0001", server, "TEAM"), Path(sys.argv[2])))
# state of a store cut between the receipt rename and the tariff rename: new receipt, old tariff, journal
(lic / "receipt.json").write_bytes(raw)
(lic / ".tariff.new").write_text("TEAM\n")
(lic / ".key.sha256.new").write_text(A.key_hash("AZV-TEST-0000-0000-0001") + "\n")
# the journal names every member of the generation: "<sha256> <size> <name>" (Codex r2 M-R2-1)
members = {"receipt.json": raw, "tariff": b"TEAM\n", "key.sha256": (A.key_hash("AZV-TEST-0000-0000-0001") + "\n").encode()}
(lic / ".pending").write_text("".join(f"{hashlib.sha256(d).hexdigest()} {len(d)} {n}\n" for n, d in members.items()))
PY
req cut 'mode gpt'; run
check "M1 cut licence write: the switch is DONE with the new TEAM tariff" has cut 'tariff=TEAM'
check "M1 cut licence write: the tariff file was completed" test "$(cat "$L/tariff")" = TEAM
check "M1 cut licence write: the journal is gone" test ! -e "$L/.pending"
teardown

# M6 (Codex r1): the result line with the backup path survives any amount of diagnostics before it
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"; : > "$R/fake/long-err"
req longerr 'mode gpt'; run
check "M6 long systemctl errors (real switch): the result keeps 'restore from <backup> by hand' in full" \
    bash -c "grep -Eq 'restore from $R/var/lib/${U}-mode/backups/[0-9]{8}-[0-9]{6}-[0-9]{9}-[A-Za-z0-9]{4} by hand' <<<'$(res longerr)'"
teardown
setup
cat > "$R/lib/agent-mode-switch.sh" <<'EOF'
#!/usr/bin/env bash
for i in 1 2 3 4 5 6 7 8; do printf 'rollback: diagnostic line %s %s\n' "$i" "$(printf 'x%.0s' {1..80})" >&2; done
echo "mode switch claude -> gpt failed (engine) and the rollback did not finish (2 problems): restore from /var/lib/agent-mode/backups/20261215-000000-AbCd by hand" >&2
exit 6
EOF
req stub 'mode gpt'; run
check "M6 stub with 700 chars of diagnostics: the full backup path is in the result" has stub 'restore from /var/lib/agent-mode/backups/20261215-000000-AbCd by hand'
check "M6 stub: the result comes first, the diagnostics after it" has stub 'FAIL mode gpt: mode switch claude -> gpt failed'
teardown

# ---- Codex r2 regressions ------------------------------------------------------------------------------------------
# runuser stand-ins: called exactly like runuser (-u <user> -- <cmd...>), so the production branch of as_agent runs
mkru() {   # <name> <body run for tar> -- other commands pass through
    cat > "$R/bin/$1" <<EOF
#!/usr/bin/env bash
[[ "\$1" == -u && -n "\$2" && "\$3" == -- ]] || { echo "runuser: bad usage" >&2; exit 125; }
shift 3
if [[ " \$* " == *" tar "* ]]; then $2; fi
exec "\$@"
EOF
    chmod +x "$R/bin/$1"
}
sw() { rc=0; bash "$R/lib/agent-mode-switch.sh" "$1" >"$R/out" 2>&1 || rc=$?; }
# H-R2-2: the snapshot is accepted only when it is really there
setup; put_receipt TEAM; mkru ru-ok ':'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-ok" sw gpt
check "H-R2-2 runuser stand-in, all fine: switch done (rc 0)" test "$rc" = 0
check "H-R2-2 runuser stand-in, all fine: the snapshot reads back" bash -c "tar -tzf \"\$(find '$R/var/lib/${U}-mode/backups' -name files.tgz | head -n1)\" | grep -q '^projects/'"
teardown
setup; put_receipt TEAM; mkru ru-failtar 'exit 1'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-failtar" sw gpt
check "H-R2-2 runuser fails before tar (rc 1, no output): no switch, rolled back (rc 5)" test "$rc" = 5
check "H-R2-2 runuser fails before tar: says snapshot" grep -q 'workspace snapshot' "$R/out"
check "H-R2-2 runuser fails before tar: units as before" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown
setup; put_receipt TEAM; mkru ru-garbage 'printf "not a tar archive"; echo "tar: projects/site: file changed as we read it" >&2; exit 1'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-garbage" sw gpt
check "H-R2-2 tar rc 1 with a broken archive: no switch, rolled back (rc 5)" test "$rc" = 5
check "H-R2-2 tar rc 1 with a broken archive: units as before" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown
setup; put_receipt TEAM; mkru ru-empty 'exit 1'
mkru ru-otherrc1 'echo "tar: projects: Cannot open: Permission denied" >&2; exit 1'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-otherrc1" sw gpt
check "H-R2-2 tar rc 1 with another complaint than a changed file: no switch (rc 5)" test "$rc" = 5
teardown
setup; put_receipt TEAM; mkru ru-changed '"$@"; echo "tar: projects/site/index.html: file changed as we read it" >&2; exit 1'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-changed" sw gpt
check "H-R2-2 tar rc 1 'file changed as we read it' with a complete archive: switch done (rc 0)" test "$rc" = 0
teardown
setup; put_receipt TEAM
# files.tgz cannot be opened: a directory sits where it goes (made when the old engine stops, after the backup)
cat > "$R/bin/systemctl.wrap" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == stop && "\$2" == channel-jarvis && ! -e "$R/fake/blocked" ]]; then
    d=\$(find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d | head -n1); mkdir -p "\$d/files.tgz"; : > "$R/fake/blocked"
fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.wrap"
NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.wrap" sw gpt
check "H-R2-2 files.tgz cannot be opened (redirection fails): no switch, rolled back (rc 5)" test "$rc" = 5
check "H-R2-2 files.tgz cannot be opened: units as before" test "$(units)" = "channel-jarvis:EA hermes-gpt:--"
teardown

# M-R3-2 (Codex r3): after a failed snapshot the report never promises a snapshot that is not there
setup; put_receipt TEAM; : > "$R/fake/touch-ws-channel-jarvis"   # the old engine writes once it is back
cat > "$R/bin/systemctl.wrap" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == stop && "\$2" == channel-jarvis && ! -e "$R/fake/blocked" ]]; then
    d=\$(find "$R/var/lib/${U}-mode/backups" -mindepth 1 -maxdepth 1 -type d | head -n1); mkdir -p "\$d/files.tgz"; : > "$R/fake/blocked"
fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.wrap"
NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.wrap" sw gpt
check "M-R3-2 files.tgz cannot be opened, the old engine changes the workspace on restart: rc 5" test "$rc" = 5
check "M-R3-2 (the workspace really changed after the rollback)" grep -q 'workspace changed by the agent' "$R/out"
check "M-R3-2 the result says there is no usable snapshot" bash -c "tail -n1 '$R/out' | grep -q 'NO usable snapshot of before'"
check "M-R3-2 the result does not claim the before snapshot is in the backup" \
    bash -c "! grep -q 'before snapshot is in the backup' '$R/out'"
teardown
setup; put_receipt TEAM; : > "$R/fake/touch-ws-channel-jarvis"
mkru ru-garbage2 'printf "not a tar archive"; exit 0'
NEUROOTDEL_RR_RUNUSER="$R/bin/ru-garbage2" sw gpt
check "M-R3-2 tar rc 0 but the archive is broken (snapshot_ok fails): rc 5, says no usable snapshot" \
    bash -c "[[ $rc == 5 ]] && tail -n1 '$R/out' | grep -q 'NO usable snapshot of before' && ! grep -q 'before snapshot is in the backup' '$R/out'"
teardown
setup; put_receipt TEAM; rm -rf "$R/home/agent/projects" "$R/home/agent/.claude-lab" "$R/home/agent/.hermes"
# #2068 item 64: the roles' memory is part of the workspace now, so "empty" means without it too
for d in "${WSM_ROOTS[@]}"; do rm -rf "${R:?}/home/agent/$d"; done
: > "$R/fake/die-hermes-gpt"
cat > "$R/bin/systemctl.mk" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then mkdir -p "$R/home/agent/projects"; echo new > "$R/home/agent/projects/new.txt"; fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.mk"
NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.mk" sw gpt
check "M-R3-2 empty workspace before, the new engine wrote, rolled back: rc 5 with its own message" \
    bash -c "[[ $rc == 5 ]] && tail -n1 '$R/out' | grep -q 'workspace was empty before, there is no snapshot to restore'"
teardown

# H-R2-3: an engine enabled only for this boot (enabled-runtime) comes back exactly so, or the run says rc 6
for model in etc-only clears-runtime; do
    setup; put_receipt TEAM; rm -f "$R/fake/enabled-channel-jarvis"; : > "$R/fake/runtime-channel-jarvis"
    [[ "$model" == clears-runtime ]] && : > "$R/fake/disable-clears-runtime"
    : > "$R/fake/fail-start-hermes-gpt"
    sw gpt
    check "H-R2-3 [$model] enabled-runtime old engine, target fails: rc 5 with enabled-runtime back, or an honest rc 6" \
        bash -c "[[ $rc == 6 ]] || [[ $rc == 5 && -e '$R/fake/runtime-channel-jarvis' && ! -e '$R/fake/enabled-channel-jarvis' && -e '$R/fake/active-channel-jarvis' ]]"
    check "H-R2-3 [$model] never 'rolled back' with the runtime enablement lost" \
        bash -c "! { grep -q 'rolled back to claude' '$R/out' && [[ ! -e '$R/fake/runtime-channel-jarvis' ]]; }"
    teardown
    setup; put_receipt TEAM; rm -f "$R/fake/enabled-channel-jarvis"; : > "$R/fake/runtime-channel-jarvis"
    [[ "$model" == clears-runtime ]] && : > "$R/fake/disable-clears-runtime"
    sw gpt
    check "H-R2-3 [$model] switch away from an enabled-runtime engine: done and its runtime enablement is gone too" \
        bash -c "[[ $rc == 0 && ! -e '$R/fake/runtime-channel-jarvis' && ! -e '$R/fake/enabled-channel-jarvis' ]]"
    teardown
done
setup; put_receipt TEAM; printf 'masked\n' > "$R/fake/state-hermes-gpt"
sw gpt
check "H-R2-3 a unit state the rollback cannot restore (masked): refused before anything changes (rc 5)" test "$rc" = 5
check "H-R2-3 masked: says backup failed / not restorable" grep -q 'backup failed' "$R/out"
check "H-R2-3 masked: units unchanged, no backup" bash -c "[[ '$(units)' == 'channel-jarvis:EA hermes-gpt:--' && '$(backups)' == 0 ]]"
teardown

# M-R2-4: a workspace entry the new engine creates (projects/ did not exist) is reported, also after a rollback
setup; put_receipt TEAM; rm -rf "$R/home/agent/projects" "$R/home/agent/.claude-lab/site-link"
cat > "$R/bin/systemctl.mk" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then mkdir -p "$R/home/agent/projects"; echo new > "$R/home/agent/projects/new.txt"; fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.mk"
NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.mk" sw gpt
check "M-R2-4 new projects/ made by the new engine: done (rc 0)" test "$rc" = 0
check "M-R2-4 new projects/ made by the new engine: reported as a workspace change" grep -q 'workspace changed by the agent' "$R/out"
teardown
setup; put_receipt TEAM; rm -rf "$R/home/agent/projects" "$R/home/agent/.claude-lab/site-link"; : > "$R/fake/die-hermes-gpt"
cat > "$R/bin/systemctl.mk" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == start && "\$2" == hermes-gpt ]]; then mkdir -p "$R/home/agent/projects"; echo new > "$R/home/agent/projects/new.txt"; fi
exec "$R/bin/systemctl" "\$@"
EOF
chmod +x "$R/bin/systemctl.mk"
NEUROOTDEL_RR_SYSTEMCTL="$R/bin/systemctl.mk" sw gpt
check "M-R2-4 rollback after the new engine wrote: rc 5" test "$rc" = 5
check "M-R2-4 rollback after the new engine wrote: the result reports the change, not 'not touched'" \
    bash -c "tail -n1 '$R/out' | grep -q 'workspace changed by the agent' && ! grep -q 'workspace not touched' '$R/out'"
teardown

# M-R2-5: a multi-line (CR/LF) systemctl error keeps the result ONE line, ahead of the diagnostics
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"; : > "$R/fake/multi-err"
req multi 'mode gpt'; run
r="$(res multi)"; head_part="${r%% | diag:*}"
check "M-R2-5 multi-line systemctl error: the result part says the rollback did not finish" grep -q 'rollback did not finish' <<<"$head_part"
check "M-R2-5 multi-line systemctl error: the result part names the backup to restore from" grep -q "restore from $R/var/lib/${U}-mode/backups/.* by hand" <<<"$head_part"
teardown
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"; : > "$R/fake/multi-err"
sw gpt
check "M-R2-5 direct call: rc 6 and the last line carries the whole result" \
    bash -c "[[ $rc == 6 ]] && tail -n1 '$R/out' | grep -q '^mode switch claude -> gpt failed .*rollback did not finish.*restore from .* by hand$'"
teardown

# M-R2-6: failed attempts do not pile up backups; the current backup is never the one pruned
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"
for i in 1 2 3 4 5; do sw gpt; done
last="$(sed -n 's/.*(backup \(.*\))$/\1/p' "$R/out" | tail -n1)"
check "M-R2-6 five failed switches: at most 3 backups left" test "$(backups)" -le 3
check "M-R2-6 five failed switches: the backup the last result names is there" test -n "$last" -a -d "$last"
teardown
setup; put_receipt TEAM
mkdir -p -m 0700 "$R/var/lib/${U}-mode/backups"
for s in a b c; do mkdir -m 0700 "$R/var/lib/${U}-mode/backups/99991231-235959-999999999-zzz$s"; done   # sort after any real name
sw gpt
cur="$(sed -n 's/.*; backup \(.*\)$/\1/p' "$R/out" | tail -n1)"
check "M-R2-6 old backups that sort after the new one: the switch is done" test "$rc" = 0
check "M-R2-6 old backups that sort after the new one: the current backup is kept" test -n "$cur" -a -d "$cur"
check "M-R2-6 at most 3 backups after the prune" test "$(backups)" -le 3
teardown
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/fail-disable-hermes-gpt"
sw gpt; first="$(sed -n 's/.*restore from \(.*\) by hand$/\1/p' "$R/out" | tail -n1)"
rm -f "$R/fake/fail-disable-hermes-gpt"
# the owner's manual restore (GPT disabled, Claude enabled and running), then closes it (H-R3-1)
rm -f "$R/fake/enabled-hermes-gpt"; : > "$R/fake/enabled-channel-jarvis"; : > "$R/fake/active-channel-jarvis"
sw resolved
check "M-R2-6 (the unfinished switch was resolved, so the next switches really run)" test "$rc" = 0
for i in 1 2 3 4; do sw gpt; done
check "M-R2-6 a backup whose rollback did not finish is never pruned" test -n "$first" -a -d "$first"
teardown
setup; put_receipt TEAM
mkdir -p -m 0700 "$R/var/lib/${U}-mode/backups/20000101-000000-000000000-kill"   # a switch killed half way
: > "$R/var/lib/${U}-mode/backups/20000101-000000-000000000-kill/in-progress"
for to in gpt claude gpt claude; do sw "$to"; done
check "M-R2-6 four done switches after one killed half way: they all went through" test "$rc" = 0
check "M-R2-6 the backup of the killed attempt (in-progress) is never pruned" test -d "$R/var/lib/${U}-mode/backups/20000101-000000-000000000-kill"
check "M-R2-6 finished attempts leave no in-progress marker" \
    test "$(find "$R/var/lib/${U}-mode/backups" -name in-progress | wc -l)" = 1
teardown

# H2 (r1, still open per r2): an old engine caught in a restart loop (activating) after the rollback is not "back"
setup; put_receipt TEAM; : > "$R/fake/fail-start-hermes-gpt"; : > "$R/fake/loop-channel-jarvis"
sw gpt
check "H2 old engine in a restart loop after the rollback: rc 6, not rolled back" \
    bash -c "[[ $rc == 6 ]] && ! grep -q 'rolled back to claude' '$R/out'"
teardown

# 5. direct call: status and usage
setup; put_receipt TEAM
check "direct: status says claude" test "$(bash "$R/lib/agent-mode-switch.sh" status | head -n1)" = "mode=claude"
rc=0; bash "$R/lib/agent-mode-switch.sh" bogus >/dev/null 2>&1 || rc=$?
check "direct: unknown mode = usage (rc 2)" test "$rc" = 2
rc=0; NEUROOTDEL_RR_TEST=0 bash "$R/lib/agent-mode-switch.sh" gpt >/dev/null 2>&1 || rc=$?
check "direct: outside test mode a non-root run is refused (rc 2), nothing changed" bash -c "[[ $rc == 2 && '$(units)' == 'channel-jarvis:EA hermes-gpt:--' ]]"
teardown

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
