#!/usr/bin/env bash
# update.sh -- move the agent to the versions pinned in the latest codex-agent-init.
# Pulls this repo (fast-forward only), then reruns install.sh unattended with the answers
# saved in agent.conf. install.sh is idempotent: it re-checks out the kit and the plugin at
# the new pins, refreshes our skills and blocks, and the plugin keeps its bot and settings.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${CAI_PREFIX:-$HOME/.local/share/codex-agent-init}"
CONF="$PREFIX/agent.conf"

say() { echo "[update] $*"; }
die() { echo "[update] ERROR: $*" >&2; exit 1; }

[ -f "$CONF" ] || die "no $CONF: run ./install.sh first"
# KEY="value" (current) or KEY=value (older installs).
conf() { sed -n "s/^$1=//p" "$CONF" | head -n1 | sed 's/^"\(.*\)"$/\1/'; }
name="$(conf AGENT_NAME)"; ws="$(conf AGENT_HOME)"
[ -n "$name" ] && [ -n "$ws" ] || die "$CONF has no AGENT_NAME or AGENT_HOME"

if [ "${CAI_NO_PULL:-0}" != 1 ]; then
  say "pulling codex-agent-init"
  git -C "$ROOT" pull -q --ff-only || die "could not update the repo (local changes?)"
fi
exec bash "$ROOT/install.sh" --non-interactive --agent-name "$name" --workspace "$ws" "$@"
