#!/usr/bin/env bash
# update.sh -- move the agent to the versions pinned in the latest codex-agent-init.
# Pulls this repo (fast-forward only), then reruns install.sh with the agent name and
# workspace saved in agent.conf. install.sh is idempotent: it re-checks out the kit and the
# plugin at the new pins, refreshes our skills and blocks, and the plugin installer reuses
# its saved settings.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${CAI_PREFIX:-$HOME/.local/share/codex-agent-init}"
CONF="$PREFIX/agent.conf"

say() { echo "[codex-agent-init] $*"; }
die() { echo "[codex-agent-init] ОШИБКА: $*" >&2; exit 1; }

[ -f "$CONF" ] || die "нет $CONF: сначала запусти ./install.sh"
conf() { sed -n "s/^$1=//p" "$CONF" | head -n1; }
name="$(conf AGENT_NAME)"; ws="$(conf AGENT_HOME)"
[ -n "$name" ] && [ -n "$ws" ] || die "в $CONF нет AGENT_NAME или AGENT_HOME"

if [ "${CAI_NO_PULL:-0}" != 1 ]; then
  say "обновляю codex-agent-init"
  git -C "$ROOT" pull -q --ff-only || die "не удалось обновить репозиторий (локальные правки?)"
fi
exec bash "$ROOT/install.sh" --agent-name "$name" --workspace "$ws" "$@"
