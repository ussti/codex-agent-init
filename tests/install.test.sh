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
ws=""; while (( $# )); do [ "$1" = --workspace ] && ws="$2"; shift; done
mkdir -p "$ws"; [ -e "$ws/AGENTS.md" ] || printf '# Профиль агента\n\nстартовый текст\n' > "$ws/AGENTS.md"
EOF
chmod +x "$PSRC/install.sh"
git -C "$PSRC" init -q && git -C "$PSRC" add . \
  && git -C "$PSRC" -c user.name=t -c user.email=t@t commit -qm init

printf 'bot-token\n' > "$T/token"; chmod 600 "$T/token"

# a skill dir the owner made by hand: must be moved aside, never deleted
mkdir -p "$HOME/.codex/skills/gws"; echo mine > "$HOME/.codex/skills/gws/SKILL.md"

run_install() {
  env PATH="$FAKEBIN:/usr/local/bin:/usr/bin:/bin" HOME="$HOME" KIT_SKIP_DEPS=1 \
    CAI_PLUGIN_REPO="$PSRC" CAI_PLUGIN_REF="$(git -C "$PSRC" rev-parse HEAD)" \
    CAI_KIT_REPO="$KIT_CHECKOUT" CAI_KIT_REF="$(git -C "$KIT_CHECKOUT" rev-parse HEAD)" \
    "$@" bash "$ROOT/install.sh" --agent-name Test --token-file "$T/token" --owner-id 42
}

rc=0; run_install > "$T/out1" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "install exits 0" || { bad "install rc=$rc"; tail -20 "$T/out1"; }
rc=0; run_install > "$T/out2" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "rerun exits 0" || { bad "rerun rc=$rc"; tail -20 "$T/out2"; }

args="$(tr '\n' ' ' < "$HOME/plugin-args" 2>/dev/null || true)"
case "$args" in *"--agent-name Test"*"--workspace $HOME/agent"*"--non-interactive --token-file $T/token"*"--owner-id 42"*)
  pass "plugin installer got the flags" ;; *) bad "plugin args: $args" ;; esac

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

n="$(grep -c '^# codex-agent-init:begin' "$HOME/.profile" 2>/dev/null || true)"
[ "$n" = 1 ] && pass "profile block once" || bad "profile blocks: $n"

printf 'GROQ_API_KEY="gsk_x"\n' > "$HOME/.config/codex-agent-init/keys.env"
out="$(env -i PATH=/usr/bin:/bin HOME="$HOME" sh -c '. "$HOME/.profile" && printf %s "$GROQ_API_KEY"' 2>&1)"
[ "$out" = "gsk_x" ] && pass "login profile loads keys" || bad "profile: $out"

A="$HOME/agent/AGENTS.md"
grep -q 'стартовый текст' "$A" && pass "plugin starter text kept" || bad "starter text lost"
n="$(grep -c 'codex-agent-init:begin' "$A" || true)"
[ "$n" = 1 ] && pass "AGENTS.md overlay once" || bad "overlay blocks: $n"

n="$(grep -c 'snapshot.sh' "$HOME/.fake-crontab" 2>/dev/null || true)"
[ "$n" = 1 ] && pass "snapshot cron line once" || bad "cron lines: $n"
C="$HOME/.local/share/codex-agent-init/agent.conf"
grep -qx "AGENT_HOME=$HOME/agent" "$C" 2>/dev/null && pass "agent.conf points at workspace" \
  || bad "agent.conf wrong"

grep -E 'WARN|ОШИБКА' "$T/out1" "$T/out2" && bad "installer warned" || pass "no warnings"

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

rc=0; run_install FAKE_CODEX_VERSION=0.142.3 > "$T/out3" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -q '0.177.1' "$T/out3" && pass "old codex refused" || bad "old codex rc=$rc"

exit "$fail"
