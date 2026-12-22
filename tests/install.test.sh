#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2329  # test idioms: a && pass || bad, literal $ in sh -c, trap
# End-to-end test of install.sh against a fake plugin repo, the real kit checkout,
# a fake codex and a fake crontab. Never touches the real HOME or crontab.
# Usage: KIT_CHECKOUT=/path/to/tg-agent-init bash tests/install.test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT_CHECKOUT="${KIT_CHECKOUT:?set KIT_CHECKOUT to a tg-agent-init checkout}"
fail=0
pass() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

T="$(mktemp -d)"
cleanup() { chmod -R u+w "$T" 2>/dev/null || true; find "$T" -delete 2>/dev/null || true; }
trap cleanup EXIT
export HOME="$T/home"; mkdir -p "$HOME"
FAKEBIN="$T/fakebin"; mkdir -p "$FAKEBIN"

# fake codex
cat > "$FAKEBIN/codex" <<'EOF'
#!/bin/sh
[ "$1" = "--version" ] && echo "codex-cli ${FAKE_CODEX_VERSION:-0.180.0}"
exit 0
EOF
# fake bun: the plugin installer needs it, ours only checks that it is there
printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/bun"
# fake systemctl: logs every call; is-active answers from $HOME/service-active
cat > "$FAKEBIN/systemctl" <<'EOF'
#!/bin/sh
echo "$*" >> "$HOME/systemctl-log"
case "$*" in
  *is-active*) [ -f "$HOME/service-active" ] ;;
  *"restart krotov"*) [ -n "${FAKE_SERVICE_DEAD:-}" ] || touch "$HOME/service-active" ;;
  *) exit 0 ;;
esac
EOF
# fake crontab: -l prints the file, - replaces it
cat > "$FAKEBIN/crontab" <<'EOF'
#!/bin/sh
f="$HOME/.fake-crontab"
case "$1" in -l) [ -f "$f" ] && cat "$f" || exit 1 ;; -) cat > "$f" ;; esac
EOF
chmod +x "$FAKEBIN"/*

# fake plugin repo: install.sh records its args and writes a starter AGENTS.md
PSRC="$T/plugin-src"; mkdir -p "$PSRC"
cat > "$PSRC/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$HOME/plugin-args"
echo "${XDG_RUNTIME_DIR:-unset}" > "$HOME/plugin-xdg"
ws=""; while (( $# )); do [ "$1" = --workspace ] && ws="$2"; shift; done
d="$(cd "$(dirname "$0")" && pwd)"; mkdir -p "$d/plugin"
[ -e "$d/plugin/.env" ] || { printf 'TELEGRAM_BOT_TOKEN=x\nKROT_ACK_REACTION=off\n' > "$d/plugin/.env"; chmod 600 "$d/plugin/.env"; }
mkdir -p "$ws"; [ -e "$ws/AGENTS.md" ] || printf '# Профиль агента\n\nстартовый текст\n' > "$ws/AGENTS.md"
if [ "${FAKE_PLUGIN_RC3_ONCE:-0}" = 1 ] && [ ! -e "$HOME/rc3-done" ]; then
  touch "$HOME/rc3-done"; FAKE_PLUGIN_RC=3
fi
if [ "${FAKE_PLUGIN_RC:-0}" = 3 ]; then
  echo "!!! ACTION REQUIRED"; echo "  sudo install -D -o root -m 644 /tmp/x /etc/codex/x"
fi
exit "${FAKE_PLUGIN_RC:-0}"
EOF
chmod +x "$PSRC/install.sh"
git -C "$PSRC" init -q && git -C "$PSRC" add . \
  && git -C "$PSRC" -c user.name=t -c user.email=t@t commit -qm init

# a fake plugin patch: install.sh must apply it and commit it on top of the pin
PCLONE="$T/plugin-patchwork"; git clone -q "$PSRC" "$PCLONE"
echo patched > "$PCLONE/patched.txt"; git -C "$PCLONE" add -N patched.txt
export CAI_PATCH_DIR="$T/patches"; mkdir -p "$CAI_PATCH_DIR"
git -C "$PCLONE" diff > "$CAI_PATCH_DIR/0001-fake.patch"

printf 'bot-token\n' > "$T/token"; chmod 600 "$T/token"
# fake agent-login: everything already logged in
printf 'print("google   logged in")\nprint("github   logged in")\nprint("vercel   logged in")\n' > "$T/agent-login.py"

# a skill dir the owner made by hand: must be moved aside, never deleted
mkdir -p "$HOME/.codex/skills/gws"; echo mine > "$HOME/.codex/skills/gws/SKILL.md"

run_install() {
  env PATH="$FAKEBIN:/usr/local/bin:/usr/bin:/bin" HOME="$HOME" KIT_SKIP_DEPS=1 \
    CAI_PLUGIN_REPO="$PSRC" CAI_PLUGIN_REF="$(git -C "$PSRC" rev-parse HEAD)" \
    CAI_KIT_REPO="$KIT_CHECKOUT" CAI_KIT_REF="$(git -C "$KIT_CHECKOUT" rev-parse HEAD)" \
    CAI_TEST_SLEEP=0 CAI_TEST_AGENT_LOGIN="$T/agent-login.py" \
    "$@" bash "$ROOT/install.sh" --non-interactive --agent-name Test --token-file "$T/token" --owner-id 123456789 "${EXTRA[@]}" < /dev/null
}
EXTRA=()

rc=0; run_install > "$T/out1" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "install exits 0" || { bad "install rc=$rc"; tail -20 "$T/out1"; }
grep -q 'restart krotov-telegram.service' "$HOME/systemctl-log" && pass "service restarted at the end" \
  || bad "no restart: $(cat "$HOME/systemctl-log" 2>/dev/null)"
grep -q '^== Done. Agent .Test.' "$T/out1" && pass "done summary printed" || bad "no summary"
python3 -c 'import re,sys; sys.exit(1 if re.search("[А-Яа-яЁё]", open(sys.argv[1]).read()) else 0)' "$T/out1" \
  && pass "screen output is English" || { bad "Russian on screen"; grep '[А-Яа-я]' "$T/out1" | head -3; }
n="$(wc -l < "$T/out1")"; [ "$n" -le 30 ] && pass "short output ($n lines)" || bad "output $n lines"
# `su - user` leaves XDG_RUNTIME_DIR unset: install.sh must find the user's runtime folder
mkdir -p "$T/run/$(id -u)"
rc=0; env -u XDG_RUNTIME_DIR CAI_RUNTIME_BASE="$T/run" bash -c "$(declare -f run_install); EXTRA=(); T='$T'; FAKEBIN='$FAKEBIN'; PSRC='$PSRC'; KIT_CHECKOUT='$KIT_CHECKOUT'; ROOT='$ROOT'; run_install" > "$T/out-xdg" 2>&1 || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$HOME/plugin-xdg")" = "$T/run/$(id -u)" ] && pass "su without XDG_RUNTIME_DIR: runtime folder found" \
  || bad "XDG_RUNTIME_DIR not set for the plugin (rc=$rc): $(cat "$HOME/plugin-xdg")"
EXTRA=(--hooks --approval-mode never)
rc=0; run_install > "$T/out2" 2>&1 || rc=$?
EXTRA=()
[ "$rc" = 0 ] && pass "rerun exits 0" || { bad "rerun rc=$rc"; tail -20 "$T/out2"; }

args="$(tr '\n' ' ' < "$HOME/plugin-args" 2>/dev/null || true)"
case "$args" in *"--non-interactive --agent-name Test --workspace $HOME/agent"*"--token-file $T/token --owner-id 123456789 --hooks --approval-mode never"*)
  pass "plugin installer got the flags" ;; *) bad "plugin args: $args" ;; esac
grep -q 'chattr' "$T/out1" && pass "installer prints the root steps" || bad "no root steps hint"

S="$HOME/.codex/skills"
[ -f "$S/groq-voice/SKILL.md" ] && [ -f "$S/groq-voice/.codex-agent-init" ] \
  && pass "kit skill installed with marker" || bad "groq-voice missing"
[ -f "$S/groq-voice/scripts/transcribe.sh" ] && [ ! -L "$S/groq-voice" ] \
  && pass "skill is a real copy with scripts" || bad "groq-voice not a full copy"
[ ! -e "$S/finance" ] && pass "skill outside v1 not installed" || bad "finance installed"
compgen -G "$HOME/.codex/skills-replaced/gws.*" >/dev/null \
  && grep -q mine "$HOME"/.codex/skills-replaced/gws.*/SKILL.md \
  && pass "hand-made skill moved aside" || bad "hand-made gws lost"

[ -x "$HOME/.local/bin/kit-env" ] && pass "kit-env on PATH" || bad "kit-env missing"
grep -q 'AGENT_KEYS_FILE=' "$HOME/.local/bin/agent-keys" 2>/dev/null \
  && pass "agent-keys shim points at the key file" || bad "agent-keys shim missing"

# The plugin's skill tells the agent to run `brain`, but the plugin ships only its source.
printf '#!/bin/sh\nprintf "%%s|" "$@"\n' > "$FAKEBIN/bun"
out="$(env -i PATH=/usr/bin:/bin HOME="$HOME" sh -c '. "$HOME/.profile" && brain remember "two words"' 2>&1)" || true
[ "$out" = "$HOME/.local/share/codex-agent-init/plugin/codex-brain/bin/brain.ts|remember|two words|" ] \
  && pass "brain command runs the plugin's memory CLI" || bad "brain: $out"
printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/bun"

n="$(grep -c '^# codex-agent-init:begin' "$HOME/.profile" 2>/dev/null || true)"
[ "$n" = 1 ] && pass "profile block once" || bad "profile blocks: $n"

printf 'GROQ_API_KEY="gsk_x"\n' > "$HOME/.config/codex-agent-init/keys.env"
out="$(env -i PATH=/usr/bin:/bin HOME="$HOME" sh -c '. "$HOME/.profile" && printf %s "$GROQ_API_KEY"' 2>&1)"
[ "$out" = "gsk_x" ] && pass "login profile loads keys" || bad "profile: $out"

# voice: the plugin transcribes with GROQ_API_KEY from its own .env, synced from keys.env
PENV="$HOME/.local/share/codex-agent-init/plugin/plugin/.env"
SYNC="$HOME/.local/share/codex-agent-init/bin/voice-key-sync"
sync_run() { env PATH="$FAKEBIN:/usr/bin:/bin" HOME="$HOME" "$SYNC"; }
rm -f "$HOME/systemctl-log" "$HOME/service-active"
rc=0; out="$(sync_run 2>&1)" || rc=$?
[ "$rc" = 0 ] && grep -qx 'GROQ_API_KEY="gsk_x"' "$PENV" && grep -qx 'TELEGRAM_BOT_TOKEN=x' "$PENV" \
  && pass "voice key synced into plugin .env" || bad "sync rc=$rc: $out"
[ "$(stat -c %a "$PENV")" = 600 ] && pass "plugin .env stays 600" || bad "plugin .env mode"
case "$out" in *gsk_x*) bad "sync printed the key" ;; *) pass "sync never prints the key" ;; esac
grep -q restart "$HOME/systemctl-log" 2>/dev/null && bad "restarted a stopped service" \
  || pass "stopped service not restarted"
touch "$HOME/service-active"
printf 'GROQ_API_KEY="gsk_y"\n' > "$HOME/.config/codex-agent-init/keys.env"
sync_run > /dev/null 2>&1
n="$(grep -c '^GROQ_API_KEY=' "$PENV" || true)"
[ "$n" = 1 ] && grep -qx 'GROQ_API_KEY="gsk_y"' "$PENV" && pass "changed key replaced once" || bad "key lines: $n"
grep -q 'restart krotov-telegram.service' "$HOME/systemctl-log" && pass "running service restarted" \
  || bad "no restart: $(cat "$HOME/systemctl-log" 2>/dev/null)"
rm -f "$HOME/systemctl-log"; sync_run > /dev/null 2>&1
grep -q restart "$HOME/systemctl-log" 2>/dev/null && bad "restart without a change" || pass "no restart when unchanged"
rm -f "$HOME/service-active"
grep -q 'voice-key-sync' "$HOME/.local/bin/agent-keys" && pass "agent-keys syncs the voice key" \
  || bad "agent-keys does not sync"

# plugin patch committed, the copy stays clean for the plugin's /doctor
PD="$HOME/.local/share/codex-agent-init/plugin"
[ -f "$PD/patched.txt" ] && [ -z "$(git -C "$PD" status --porcelain --untracked-files=no)" ] \
  && [ "$(git -C "$PD" log -1 --format=%s)" = "codex-agent-init: 0001-fake" ] \
  && [ "$(git -C "$PD" rev-parse HEAD~1)" = "$(git -C "$PSRC" rev-parse HEAD)" ] \
  && pass "plugin patch applied and committed on the pin" || bad "plugin patch: $(git -C "$PD" log --oneline -3)"
git -C "$PD" ls-files --error-unmatch plugin/.env > /dev/null 2>&1 \
  && bad "plugin settings committed" || pass "plugin settings never committed"
# bot commands rendered with this server's paths, read reaction on, one line each
CD="$HOME/.local/share/codex-agent-init/commands"
for f in onboard check; do
  [ -f "$CD/$f.md" ] && grep -q '^description: ' "$CD/$f.md" && pass "command /$f rendered" || bad "no /$f"
done
grep -l '@[A-Z_]*@' "$CD"/*.md && bad "placeholders left" || pass "no placeholders left"
grep -q "$HOME/agent/AGENTS.md" "$CD/onboard.md" && pass "/onboard points at the workspace" || bad "/onboard path"
grep -q 'groq-voice' "$CD/check.md" && pass "/check lists the skills" || bad "/check skills"
# the round-trip /check keeps must really work in the kit workspace
KWS="$HOME/.local/share/codex-agent-init/kit-ws"
out="$(env PATH="$FAKEBIN:/usr/bin:/bin" HOME="$HOME" AGENT_WS="$KWS" python3 "$KWS/kit/bin/agent-selfcheck" --json 2>/dev/null || true)"
printf '%s' "$out" | python3 -c 'import json,sys; r=[c for c in json.load(sys.stdin) if c["name"]=="quick-reminders round-trip"]; sys.exit(0 if r and r[0]["status"]=="works" else 1)' \
  && pass "/check reminders round-trip works" || bad "reminders round-trip: $(printf '%s' "$out" | grep -o '"quick-reminders round-trip"[^}]*' | head -1)"
for kv in "KROT_ACK_REACTION=\"eyes\"" "KROT_CODEX_COMMANDS_DIR=\"$CD\""; do
  k="${kv%%=*}"; n="$(grep -c "^$k=" "$PENV" || true)"
  [ "$n" = 1 ] && grep -qx "$kv" "$PENV" && pass "plugin env $k set once" || bad "plugin env $k lines: $n"
done

# a run cut off between apply and commit: the next run must recover by itself
git -C "$PD" -c advice.detachedHead=false checkout -q --detach "$(git -C "$PSRC" rev-parse HEAD)"
git -C "$PD" apply --index "$CAI_PATCH_DIR/0001-fake.patch"
rc=0; run_install > "$T/out10" 2>&1 || rc=$?
[ "$rc" = 0 ] && [ "$(git -C "$PD" log -1 --format=%s)" = "codex-agent-init: 0001-fake" ] \
  && pass "half-applied patch recovered on rerun" || { bad "recover rc=$rc"; tail -5 "$T/out10"; }

A="$HOME/agent/AGENTS.md"
grep -q 'стартовый текст' "$A" && pass "plugin starter text kept" || bad "starter text lost"
for rule in 'текст ошибки' 'без согласия владельца' 'расшифровывает сам'; do
  grep -q "$rule" "$A" && pass "overlay rule: $rule" || bad "overlay misses: $rule"
done
[ -f "$HOME/.codex/AGENTS.md" ] && pass "owner instructions file exists" || bad "no ~/.codex/AGENTS.md"
n="$(grep -c 'codex-agent-init:begin' "$A" || true)"
[ "$n" = 1 ] && pass "AGENTS.md overlay once" || bad "overlay blocks: $n"
grep -qx '## Основной диалог: диспетчер' "$A" && pass "dispatcher section in AGENTS.md" || bad "no dispatcher section"
CFG="$HOME/.codex/config.toml"
n="$(grep -c '^features\.multi_agent_v2\.enabled = true' "$CFG" 2>/dev/null || true)"
[ "$n" = 1 ] && pass "subagents setting once after rerun" || bad "multi_agent_v2 enabled lines: $n"
grep -q '^features\.multi_agent_v2\.multi_agent_mode_hint_text = """' "$CFG" && pass "subagent hint text set" || bad "no hint text"
python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); sys.exit(0 if t["features"]["multi_agent_v2"]["enabled"] is True else 1)' "$CFG" \
  && pass "config.toml parses, subagents enabled" || bad "config.toml broken"
cp "$CFG" "$T/config.saved"
# a bare `multi_agent_v2 = true` in [features] is replaced; other settings in the file stay
printf 'model = "x"\n\n[features]\ngoals = true\nmulti_agent_v2 = true\n\n[tui]\nfoo = 1\n' > "$CFG"
rc=0; run_install > "$T/out11" 2>&1 || rc=$?
python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); f=t["features"]; sys.exit(0 if f["goals"] and f["multi_agent_v2"]["enabled"] is True and t["model"]=="x" and t["tui"]["foo"]==1 else 1)' "$CFG" \
  && [ "$rc" = 0 ] && pass "bare multi_agent_v2 line replaced by the table" || { bad "bare line rc=$rc"; cat "$CFG"; }
# the owner's own choice is kept as it is
printf '[features]\nmulti_agent_v2 = false\n' > "$CFG"
rc=0; run_install > "$T/out12" 2>&1 || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$CFG")" = "$(printf '[features]\nmulti_agent_v2 = false')" ] \
  && grep -q 'off by your multi_agent_v2 setting' "$T/out12" && ! grep -q 'Основной диалог: диспетчер' "$A" && pass "owner's multi_agent_v2 = false kept, no dispatcher rule" || { bad "false not kept rc=$rc"; cat "$CFG"; }
# back to the installed state for the steps below
cp "$T/config.saved" "$CFG"; run_install > "$T/out13" 2>&1 || bad "reinstall after config cases failed"
# the helper on its own: odd but valid files are migrated or left byte-for-byte as they were
ES() { python3 "$ROOT/lib/enable-subagents.py" "$1" "$ROOT/templates/multi-agent.toml"; }
EC="$T/es"; mkdir -p "$EC"
v2on() { python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); sys.exit(0 if t["features"]["multi_agent_v2"]["enabled"] is True else 1)' "$1"; }
printf 'features.multi_agent_v2 = true\r\nmodel = "x"\r\n' > "$EC/dotted"
rc=0; ES "$EC/dotted" || rc=$?
[ "$rc" = 0 ] && v2on "$EC/dotted" && grep -q '^model = "x"' "$EC/dotted" && pass "helper: dotted CRLF line migrated" || bad "dotted rc=$rc"
printf 'note = """\nmulti_agent_v2 = true\n"""\n[features]\nmulti_agent_v2 = true\n' > "$EC/ml"
rc=0; ES "$EC/ml" || rc=$?
python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); sys.exit(0 if "multi_agent_v2 = true" in t["note"] else 1)' "$EC/ml" \
  && [ "$rc" = 0 ] && v2on "$EC/ml" && pass "helper: multiline string untouched" || { bad "multiline rc=$rc"; cat "$EC/ml"; }
for case in 'features = { goals = true }' 'model = ' $'[features.multi_agent_v2]\nenabled = false'; do
  printf '%s\n' "$case" > "$EC/keep"; cp "$EC/keep" "$EC/keep.orig"
  rc=0; ES "$EC/keep" || rc=$?
  { [ "$rc" = 3 ] || [ "$rc" = 5 ]; } && cmp -s "$EC/keep" "$EC/keep.orig" \
    && pass "helper: left as is ($rc): ${case%%$'\n'*}" || bad "helper changed: $case (rc=$rc)"
done
printf 'model = "x"\n' > "$EC/target"; chmod 640 "$EC/target"; ln -s target "$EC/link"
rc=0; ES "$EC/link" || rc=$?
[ "$rc" = 0 ] && [ -L "$EC/link" ] && v2on "$EC/target" && [ "$(stat -c %a "$EC/target")" = 640 ] \
  && pass "helper: symlink and mode kept" || bad "symlink rc=$rc"
rc=0; ES "$EC/new.toml" || rc=$?
[ "$rc" = 0 ] && v2on "$EC/new.toml" && [ "$(stat -c %a "$EC/new.toml")" = 600 ] && pass "helper: new file, mode 600" || bad "new file rc=$rc"
printf 'model = "x"\n\n[tui]\ntheme = "dark"\n' > "$EC/tui"
rc=0; ES "$EC/tui" || rc=$?
[ "$rc" = 0 ] && v2on "$EC/tui" && printf 'top = 1\n' >> "$EC/tui" \
  && python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); sys.exit(0 if t["tui"]["top"]==1 and "top" not in t["features"]["multi_agent_v2"] else 1)' "$EC/tui" \
  && [ "$(grep -n 'multi_agent_v2' "$EC/tui" | head -1 | cut -d: -f1)" -lt "$(grep -n '^\[tui\]' "$EC/tui" | cut -d: -f1)" ] \
  && pass "helper: setting goes above the first header" || { bad "tui rc=$rc"; cat "$EC/tui"; }
cp "$EC/tui" "$EC/tui.orig"; rc=0; ES "$EC/tui" || rc=$?
[ "$rc" = 2 ] && cmp -s "$EC/tui" "$EC/tui.orig" && pass "helper: already on, rc 2, no change" || bad "rerun rc=$rc"

n="$(grep -c 'snapshot.sh' "$HOME/.fake-crontab" 2>/dev/null || true)"
[ "$n" = 1 ] && pass "snapshot cron line once" || bad "cron lines: $n"
C="$HOME/.local/share/codex-agent-init/agent.conf"
grep -qx "AGENT_HOME=\"$HOME/agent\"" "$C" 2>/dev/null && pass "agent.conf points at workspace" \
  || bad "agent.conf wrong"

grep -E 'WARN|ERROR' "$T/out1" "$T/out2" && bad "installer warned" || pass "no warnings"

# owner's Telegram account: unattended runs never ask; the wrapper registers the server in
# config.toml next to the owner's own settings and removes it again, no network needed
grep -q 'telegram account:' "$T/out1" && bad "unattended run asked about Telegram" \
  || pass "unattended run skips the Telegram question"
grep -q 'Личный аккаунт Telegram владельца' "$A" && pass "overlay rule: Telegram account" \
  || bad "overlay misses the Telegram rule"
TGW="$HOME/.local/bin/agent-telegram"
CFG="$HOME/.codex/config.toml"
tg() { env PATH="/usr/bin:/bin" HOME="$HOME" "$TGW" "$@"; }
[ -x "$TGW" ] && grep -q -- '--runtime codex' "$TGW" && grep -q -- "--secrets-dir \"$HOME/.config/codex-agent-init\"" "$TGW" \
  && pass "agent-telegram wrapper written" || bad "agent-telegram wrapper"
rc=0; out="$(tg status 2>&1)" || rc=$?
[ "$rc" = 1 ] && grep -q 'account:  not connected' <<< "$out" && grep -q 'not registered (codex)' <<< "$out" \
  && pass "agent-telegram status: not connected" || bad "status rc=$rc: $out"
had_cfg=0; [ ! -e "$CFG" ] || { had_cfg=1; cp -p "$CFG" "$T/config.before"; }
printf '\n# owner line\nmodel_reasoning_effort = "high"\n' >> "$CFG"
TGS="$HOME/.config/codex-agent-init/telegram.env"
( umask 077; printf 'TELEGRAM_API_ID="12345"\nTELEGRAM_API_HASH="%s"\nTELEGRAM_SESSION_STRING="%s"\n' \
  "0123456789abcdef0123456789abcdef" "1BVtAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==" > "$TGS" )
rc=0; out="$(tg register 2>&1)" || rc=$?
[ "$rc" = 0 ] && python3 - "$CFG" "$KWS/kit/bin/agent-telegram" <<'PY' && pass "register writes [mcp_servers.telegram]" || bad "register rc=$rc: $out"
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
s = cfg["mcp_servers"]["telegram"]
assert cfg["model_reasoning_effort"] == "high", "owner setting lost"
assert s["args"][:2] == [sys.argv[2], "run"], s["args"]
assert s["default_tools_approval_mode"] == "writes"
assert s["tools"]["mark_as_read"]["approval_mode"] == "approve"
assert "1BVtAAAA" not in open(sys.argv[1]).read(), "session in config.toml"
PY
case "$out" in *AAAAAAAAAA*) bad "register printed the session" ;; *) pass "register never prints the session" ;; esac
rc=0; out="$(tg remove 2>&1)" || rc=$?
[ "$rc" = 0 ] && [ ! -e "$TGS" ] && ! grep -q 'mcp_servers.telegram' "$CFG" \
  && grep -q 'model_reasoning_effort = "high"' "$CFG" \
  && pass "remove deletes the session and the server, keeps the rest" || bad "remove rc=$rc: $out"
if [ "$had_cfg" = 1 ]; then cp -p "$T/config.before" "$CFG"; else rm -f "$CFG"; fi

rc=0; env PATH="/usr/bin:/bin" HOME="$HOME" bash "$HOME/.local/share/codex-agent-init/bin/snapshot.sh" \
  > "$T/snap" 2>&1 || rc=$?
git -C "$HOME/agent" rev-parse -q --verify refs/heads/auto-snapshots > /dev/null \
  && pass "snapshot commits the workspace" || { bad "snapshot rc=$rc"; cat "$T/snap"; \
  tail -5 "$HOME/.local/state/codex-agent-init/snapshot.log" 2>/dev/null; }

rm -f "$HOME/plugin-args"
rc=0; env PATH="$FAKEBIN:/usr/local/bin:/usr/bin:/bin" HOME="$HOME" KIT_SKIP_DEPS=1 CAI_NO_PULL=1 \
  CAI_PLUGIN_REPO="$PSRC" CAI_PLUGIN_REF="$(git -C "$PSRC" rev-parse HEAD)" \
  CAI_KIT_REPO="$KIT_CHECKOUT" CAI_KIT_REF="$(git -C "$KIT_CHECKOUT" rev-parse HEAD)" \
  bash "$ROOT/update.sh" > "$T/out4" 2>&1 || rc=$?
args="$(tr '\n' ' ' < "$HOME/plugin-args" 2>/dev/null || true)"
[ "$rc" = 0 ] && case "$args" in *"--agent-name Test --workspace $HOME/agent"*) true ;; *) false ;; esac \
  && pass "update.sh reruns install with saved settings" || { bad "update rc=$rc args=$args"; tail -5 "$T/out4"; }

# plugin exit 3 = installed, but the owner must act (root step): finish our steps, keep rc 3
rm -f "$HOME/.codex/AGENTS.md"
rc=0; run_install FAKE_PLUGIN_RC=3 > "$T/out6" 2>&1 || rc=$?
[ "$rc" = 3 ] && [ -e "$HOME/.codex/AGENTS.md" ] \
  && grep -q '^sudo install -D -o root -m 644 /tmp/x /etc/codex/x && sudo chattr +i ' "$T/out6" \
  && pass "plugin rc 3: one root command, rc 3 kept" || { bad "plugin rc3 rc=$rc"; tail -12 "$T/out6"; }

# interactive: answers from env, Enter after the root step reinstalls the hooks
rm -f "$HOME/plugin-args" "$HOME/rc3-done"
rc=0; env PATH="$FAKEBIN:/usr/local/bin:/usr/bin:/bin" HOME="$HOME" KIT_SKIP_DEPS=1 \
  CAI_PLUGIN_REPO="$PSRC" CAI_PLUGIN_REF="$(git -C "$PSRC" rev-parse HEAD)" \
  CAI_KIT_REPO="$KIT_CHECKOUT" CAI_KIT_REF="$(git -C "$KIT_CHECKOUT" rev-parse HEAD)" \
  CAI_TEST_SLEEP=0 CAI_TEST_AGENT_LOGIN="$T/agent-login.py" FAKE_PLUGIN_RC3_ONCE=1 \
  CAI_ROLE=r CAI_ROLE_DESCRIPTION=d CAI_CHARACTER=c CAI_OWNER_NAME=Kris CAI_OWNER_ADDRESS=Kris \
  CAI_TZ=Asia/Makassar CAI_LANGUAGE=Russian \
  bash "$ROOT/install.sh" --agent-name Test < /dev/null > "$T/out8" 2>&1 || rc=$?
args="$(tr '\n' ' ' < "$HOME/plugin-args" 2>/dev/null || true)"
[ "$rc" = 0 ] && case "$args" in *--hooks*) true ;; *) false ;; esac && grep -q 'Root step' "$T/out8" \
  && pass "interactive root step reinstalls hooks" || { bad "interactive rc=$rc args=$args"; tail -15 "$T/out8"; }
grep -q 'google: already logged in' "$T/out8" && pass "logins checked" || bad "no logins step"
grep -q 'telegram account: later: agent-telegram setup' "$T/out8" \
  && pass "Telegram account question defaults to No" || bad "no Telegram account question"
grep -q 'Timezone: Asia/Makassar' "$HOME/agent/AGENTS.md" 2>/dev/null \
  || grep -q "timezone: Asia/Makassar" "$HOME/agent/AGENTS.md" && pass "profile in AGENTS.md" || bad "no profile"
grep -qx 'TZ="Asia/Makassar"' "$C" && pass "answers saved" || bad "answers not saved"
rm -f "$HOME/.codex/AGENTS.md"
rc=0; run_install FAKE_PLUGIN_RC=1 > "$T/out7" 2>&1 || rc=$?
[ "$rc" = 1 ] && [ ! -e "$HOME/.codex/AGENTS.md" ] \
  && pass "plugin failure stops install" || bad "plugin rc1 rc=$rc"

rm -f "$HOME/service-active"
rc=0; run_install FAKE_SERVICE_DEAD=1 > "$T/out9" 2>&1 || rc=$?
[ "$rc" = 1 ] && grep -q 'NOT running' "$T/out9" && pass "dead service fails the install" \
  || { bad "dead service rc=$rc"; tail -5 "$T/out9"; }

rc=0; run_install FAKE_CODEX_VERSION=0.142.3 > "$T/out3" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -q '0.177.1' "$T/out3" && pass "old codex refused" || bad "old codex rc=$rc"

NOBUN="$T/nobun"; mkdir -p "$NOBUN"; cp "$FAKEBIN/codex" "$FAKEBIN/crontab" "$NOBUN/"
rc=0; env PATH="$NOBUN:/usr/bin:/bin" HOME="$HOME" KIT_SKIP_DEPS=1 \
  bash "$ROOT/install.sh" --agent-name Test > "$T/out5" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -q 'bun' "$T/out5" && pass "missing bun refused" || bad "no bun rc=$rc"

# the real patches apply to the pinned plugin (needs a plugin checkout with history)
if [ -n "${PLUGIN_CHECKOUT:-}" ]; then
  ref="$(sed -n 's/^PLUGIN_REF=//p' "$ROOT/versions.env" | tr -d '"')"
  git clone -q "$PLUGIN_CHECKOUT" "$T/real-plugin" && git -C "$T/real-plugin" checkout -q --detach "$ref"
  ok=1; for p in "$ROOT"/patches/plugin/*.patch; do git -C "$T/real-plugin" apply --check "$p" || ok=0; done
  [ "$ok" = 1 ] && pass "real patches apply to PLUGIN_REF" || bad "real patch does not apply"
fi

[ -z "${SHOW_OUT:-}" ] || { echo "--- out1"; cat "$T/out1"; echo "--- out6"; cat "$T/out6"; echo "--- out8"; cat "$T/out8"; }
exit "$fail"
