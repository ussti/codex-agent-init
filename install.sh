#!/usr/bin/env bash
# install.sh -- turn this Linux user into a Telegram agent on Codex CLI.
# 1. Checks the user and the codex version.
# 2. Fetches the tg-agent-init kit at the pinned commit and installs its skills into
#    $CODEX_HOME/skills (real copies, marked as ours).
# 3. Puts kit-env and agent-keys on PATH; keys live in ~/.config/codex-agent-init/keys.env.
# 4. Fetches the codex-cli-telegram-plugin at the pinned commit and runs its own installer.
# 5. Adds our block to the workspace AGENTS.md and an hourly workspace snapshot to cron.
# Every step is idempotent: rerun after a failure or after bumping versions.env.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${CAI_PREFIX:-$HOME/.local/share/codex-agent-init}"
CONF_DIR="$HOME/.config/codex-agent-init"
KEYS_FILE="$CONF_DIR/keys.env"
CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
LOCAL_BIN="$HOME/.local/bin"
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/codex-agent-init"
readonly MD_BEGIN="<!-- codex-agent-init:begin -->" MD_END="<!-- codex-agent-init:end -->"
readonly SH_BEGIN="# codex-agent-init:begin" SH_END="# codex-agent-init:end"
SKILL_MARKER=".codex-agent-init"
CRON_TAG="# codex-agent-init"
readonly -a V1_SKILLS=(
  skill-creator quick-reminders skill-finder learnings check
  markdown-new perplexity-research agent-browser crawl4ai
  groq-voice youtube-transcript gws cal
)

say() { echo "[codex-agent-init] $*"; }
die() { echo "[codex-agent-init] ОШИБКА: $*" >&2; exit 1; }

usage() {
  cat <<'HELP'
Использование:
  ./install.sh --agent-name ИМЯ [--workspace ПАПКА] [--token-file ФАЙЛ] [--owner-id ID] [--start]
               [--hooks | --no-hooks] [--approval-mode never|standard|risky]
  ./install.sh --dry-run

--agent-name  имя агента (обязательно)
--workspace   рабочая папка агента, по умолчанию ~/agent
--token-file  файл с токеном бота (права 600); без него плагин спросит токен сам
--owner-id    Telegram ID владельца; без него плагин свяжет личку кодом
--start       сразу включить службу агента (нужен вход в Codex: codex login --device-auth)
--hooks, --no-hooks, --approval-mode  передаются установщику плагина как есть.
              После шага от root (строка sudo install, которую печатает плагин) повтори
              установку с --hooks: только тогда агент получает полный доступ к командам.
HELP
}

# Read KEY from versions.env as data; CAI_<KEY> in the environment wins (tests, forks).
pin() {
  local key="$1" override="CAI_$1" line
  if [ -n "${!override:-}" ]; then printf '%s\n' "${!override}"; return 0; fi
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "${line%%=*}" = "$key" ]; then printf '%s\n' "${line#*=}"; return 0; fi
  done < "$ROOT/versions.env"
  die "в versions.env нет $key"
}

agent_name=""; workspace="$HOME/agent"; token_file=""; owner_id=""; start=0; dry_run=0
passthrough=()  # plugin installer flags we only forward
while (( $# )); do
  case "$1" in
    --agent-name|--workspace|--token-file|--owner-id)
      [ $# -ge 2 ] && [ -n "$2" ] || die "после $1 нужно значение"
      case "$1" in
        --agent-name) agent_name="$2" ;; --workspace) workspace="$2" ;;
        --token-file) token_file="$2" ;; --owner-id) owner_id="$2" ;;
      esac
      shift 2 ;;
    --start) start=1; shift ;;
    --hooks|--no-hooks) passthrough+=("$1"); shift ;;
    --approval-mode)
      [ $# -ge 2 ] && [ -n "$2" ] || die "после $1 нужно значение"
      passthrough+=("$1" "$2"); shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "неизвестный параметр $1, смотри ./install.sh --help" ;;
  esac
done

if [ "$dry_run" = 1 ]; then
  say "план: проверить codex, поставить кит из tg-agent-init $(pin KIT_REF | cut -c1-12),"
  say "плагин Codex Telegram $(pin PLUGIN_REF | cut -c1-12), дописать AGENTS.md, включить бэкап"
  exit 0
fi
[ -n "$agent_name" ] || { usage; die "нужен --agent-name"; }
[ "$(id -u)" != 0 ] || die "не запускай от root: создай отдельного пользователя для агента"
[ -z "$token_file" ] || [ -f "$token_file" ] || die "нет файла с токеном: $token_file"

# --- 1. preflight -------------------------------------------------------------------------
for bin in git python3 crontab; do
  command -v "$bin" > /dev/null || die "не найдена программа $bin"
done
command -v bun > /dev/null || die "не найден bun (на нем работает бот): npm install -g bun"
command -v codex > /dev/null || die "не найден codex: npm install -g @openai/codex"
CODEX_MIN="$(pin CODEX_MIN)"
codex_version="$(codex --version 2> /dev/null | awk '{print $NF}')"
if [ "$(printf '%s\n%s\n' "$CODEX_MIN" "$codex_version" | sort -V | head -n1)" != "$CODEX_MIN" ]; then
  die "нужен codex $CODEX_MIN или новее, сейчас: ${codex_version:-не определить}"
fi
mkdir -p "$PREFIX" "$LOG_DIR" "$LOCAL_BIN" "$CODEX_HOME/skills"
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"

# checkout REPO REF DIR: clone once, then fetch; always a detached HEAD on REF.
checkout() {
  local repo="$1" ref="$2" dir="$3"
  if [ -d "$dir/.git" ]; then
    git -C "$dir" fetch -q origin || say "не удалось обновить $dir, беру то, что есть"
  else
    git clone -q "$repo" "$dir"
  fi
  git -C "$dir" -c advice.detachedHead=false checkout -q --detach "$ref" \
    || die "в $repo нет версии $ref"
}

# --- 2. kit -------------------------------------------------------------------------------
KIT_DIR="$PREFIX/kit"
KIT_WS="$PREFIX/kit-ws"
say "кит tg-agent-init"
checkout "$(pin KIT_REPO)" "$(pin KIT_REF)" "$KIT_DIR"
mkdir -p "$KIT_WS/core" "$KIT_WS/tools"
touch "$KIT_WS/core/rules.md" "$KIT_WS/tools/TOOLS.md"  # install-kit.sh appends Claude rules here
# The kit installer also adds Claude Code plugins; CLAUDE_BIN=true turns that step into a no-op.
CLAUDE_BIN=true bash "$KIT_DIR/kit/install-kit.sh" "$KIT_WS" "$PREFIX/claude-unused"

skill_source() {  # print the kit path of a skill from the manifest
  local cat skill _kind
  while IFS=$'\t' read -r cat skill _kind; do
    [ "$skill" = "$1" ] && { printf '%s\n' "$KIT_WS/kit/skills/$cat/$skill"; return 0; }
  done < "$KIT_WS/kit/manifest.tsv"
  return 1
}

install_skill() {
  local name="$1" src dest="$CODEX_HOME/skills/$1" backup
  src="$(skill_source "$name")" || { say "скилла $name нет в ките, пропускаю"; return 0; }
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if [ -f "$dest/$SKILL_MARKER" ]; then
      rm -rf -- "$dest"  # our own copy from an earlier run
    else
      backup="$CODEX_HOME/skills-replaced/$name.$(date +%Y%m%d%H%M%S)"
      mkdir -p "$CODEX_HOME/skills-replaced"
      say "переношу свой $dest в $backup"
      mv -- "$dest" "$backup"
    fi
  fi
  cp -RL -- "$src" "$dest"
  printf 'installed by codex-agent-init from tg-agent-init %s\n' "$(pin KIT_REF)" > "$dest/$SKILL_MARKER"
}
say "скиллы в $CODEX_HOME/skills"
for skill in "${V1_SKILLS[@]}"; do install_skill "$skill"; done

# --- 3. keys ------------------------------------------------------------------------------
BIN="$PREFIX/bin"
mkdir -p "$BIN"
install -m 755 "$ROOT/bin/kit-env" "$LOCAL_BIN/kit-env"
install -m 755 "$ROOT/bin/voice-key-sync" "$BIN/voice-key-sync"
# After the kit's agent-keys, hand the voice key to the plugin (it reads only its own .env).
cat > "$LOCAL_BIN/agent-keys" <<EOF
#!/bin/sh
# Adds service keys for the kit skills. Written by codex-agent-init.
AGENT_KEYS_FILE="$KEYS_FILE" python3 "$KIT_WS/kit/bin/agent-keys" "\$@" || exit \$?
AGENT_KEYS_FILE="$KEYS_FILE" CAI_PREFIX="$PREFIX" exec "$BIN/voice-key-sync"
EOF
chmod 755 "$LOCAL_BIN/agent-keys"

# replace_block FILE BEGIN END TEXT: put TEXT between the BEGIN/END marker lines in FILE,
# once, keeping the rest. Markers must be comments in the file's own syntax.
replace_block() {
  local file="$1" begin="$2" end="$3" text="$4" tmp
  tmp="$(mktemp "$file.XXXXXX")"
  if [ -f "$file" ]; then
    awk -v b="$begin" -v e="$end" '
      $0 == b { skip = 1; next }
      $0 == e { skip = 0; next }
      !skip' "$file" > "$tmp"
    sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$tmp"  # trim trailing blank lines
    [ -s "$tmp" ] && printf '\n' >> "$tmp"
  fi
  printf '%s\n%s\n%s\n' "$begin" "$text" "$end" >> "$tmp"
  if [ -f "$file" ]; then chmod --reference="$file" "$tmp"; else chmod 644 "$tmp"; fi
  mv -f -- "$tmp" "$file"
}
# Codex runs commands in a login shell: keys reach skills from here, kit-env is the fallback.
replace_block "$HOME/.profile" "$SH_BEGIN" "$SH_END" "$(cat <<'EOF'
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac
[ -x "$HOME/.local/bin/kit-env" ] && eval "$("$HOME/.local/bin/kit-env" --export)"
EOF
)"

# --- 4. plugin ----------------------------------------------------------------------------
PLUGIN_DIR="$PREFIX/plugin"
say "плагин Codex Telegram"
checkout "$(pin PLUGIN_REPO)" "$(pin PLUGIN_REF)" "$PLUGIN_DIR"
plugin_args=(--agent-name "$agent_name" --workspace "$workspace")
[ -z "$token_file" ] || plugin_args+=(--non-interactive --token-file "$token_file")
[ -z "$owner_id" ] || plugin_args+=(--owner-id "$owner_id")
[ "$start" = 0 ] || plugin_args+=(--start)
plugin_args+=("${passthrough[@]}")
# Plugin exit 3 = installed, but the owner must act (a root step); see its setup-final-check.ts.
# Finish our own steps then, and hand the 3 back at the end. Any other failure stops here.
plugin_rc=0
bash "$PLUGIN_DIR/install.sh" "${plugin_args[@]}" || plugin_rc=$?
[ "$plugin_rc" = 0 ] || [ "$plugin_rc" = 3 ] || exit "$plugin_rc"
AGENT_KEYS_FILE="$KEYS_FILE" CAI_PREFIX="$PREFIX" "$BIN/voice-key-sync"

# --- 5. AGENTS.md + backup ----------------------------------------------------------------
mkdir -p "$workspace"
replace_block "$workspace/AGENTS.md" "$MD_BEGIN" "$MD_END" "$(cat "$ROOT/templates/agents-overlay.md")"

# Codex's own instructions file: /doctor wants it present and locked by root (chattr +i).
[ -e "$CODEX_HOME/AGENTS.md" ] || printf '# Инструкции владельца для Codex\n' > "$CODEX_HOME/AGENTS.md"

for f in lib.sh snapshot.sh secret-scan.py notify-owner.sh backup-github.sh; do
  install -m 755 "$KIT_DIR/server/bin/$f" "$BIN/$f"
done
cat > "$PREFIX/agent.conf" <<EOF
AGENT_NAME=$agent_name
AGENT_HOME=$workspace
LOG_DIR=$LOG_DIR
SECRETS_DIR=$CONF_DIR
EOF
{ crontab -l 2> /dev/null | grep -vF "$CRON_TAG" || true
  echo "17 * * * * \"$BIN/snapshot.sh\" >> \"$LOG_DIR/cron.log\" 2>&1 $CRON_TAG"
} | crontab -

say "готово. Ключи сервисов: agent-keys. Логи: $LOG_DIR"
say "один раз от root (администратор сервера), если еще не сделано:"
say "  1. строка sudo install, которую выше напечатал установщик плагина: защита команд агента."
say "     Затем повтори ./install.sh --agent-name $agent_name --hooks, чтобы агент получил полный доступ."
say "  2. sudo chattr +i $CODEX_HOME/AGENTS.md: защита инструкций, без нее /doctor предупреждает."
if [ "$plugin_rc" = 3 ]; then
  say "установка завершена, но нужен шаг от root: см. блок «ТРЕБУЕТСЯ ДЕЙСТВИЕ» выше."
  exit 3
fi
