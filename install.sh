#!/usr/bin/env bash
# install.sh -- turn this Linux user into a Telegram agent on Codex CLI.
#
# Same flow as tg-agent-init's install-server.sh: a few questions, a bot token check, the
# skill keys, then the quiet install (kit skills, Telegram plugin, AGENTS.md, hourly
# snapshot), the Codex login, one root command when the protection needs it, optional
# logins and the GitHub backup, a restart and a final check. Full output goes to the log;
# the screen gets one line per step.
#
# Interactive by default. Unattended: --non-interactive (or CAI_NONINTERACTIVE=1) and the
# answers as flags or env vars: CAI_AGENT_NAME, CAI_ROLE, CAI_ROLE_DESCRIPTION,
# CAI_CHARACTER, CAI_OWNER_NAME, CAI_OWNER_ADDRESS, CAI_OWNER_ID, CAI_TZ, CAI_LANGUAGE,
# CAI_BOT_TOKEN (or --token-file). A rerun takes the saved answers as defaults and keeps
# the bot of the existing install. Every step is idempotent.
set -euo pipefail
umask 077

# `su - user` starts no login session, so XDG_RUNTIME_DIR is unset and every
# `systemctl --user` call fails with "Failed to connect to bus". The user's systemd
# still runs (linger), so point the variable at its runtime folder when that exists.
RUNTIME_BASE="${CAI_RUNTIME_BASE:-/run/user}"
if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "$RUNTIME_BASE/$(id -u)" ]; then
  XDG_RUNTIME_DIR="$RUNTIME_BASE/$(id -u)"
  export XDG_RUNTIME_DIR
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${CAI_PREFIX:-$HOME/.local/share/codex-agent-init}"
CONF_DIR="$HOME/.config/codex-agent-init"
KEYS_FILE="$CONF_DIR/keys.env"
CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
LOCAL_BIN="$HOME/.local/bin"
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/codex-agent-init"
LOG="$LOG_DIR/install.log"
AGENT_CONF="$PREFIX/agent.conf"
PLUGIN_DIR="$PREFIX/plugin"
PLUGIN_ENV="$PLUGIN_DIR/plugin/.env"
UNIT="krotov-telegram.service"
readonly MD_BEGIN="<!-- codex-agent-init:begin -->" MD_END="<!-- codex-agent-init:end -->"
readonly SH_BEGIN="# codex-agent-init:begin" SH_END="# codex-agent-init:end"
SKILL_MARKER=".codex-agent-init"
CRON_TAG="# codex-agent-init"
readonly -a V1_SKILLS=(
  skill-creator quick-reminders skill-finder learnings check
  markdown-new perplexity-research agent-browser crawl4ai
  groq-voice youtube-transcript gws cal
)

say() { echo "[install] $*"; }
die() { echo "[install] ERROR: $*" >&2; exit 1; }

usage() {
  cat <<'HELP'
Usage:
  ./install.sh                       interactive install (recommended)
  ./install.sh --non-interactive [--agent-name NAME] [--token-file FILE] [--owner-id ID]
               [--workspace DIR] [--no-start] [--hooks | --no-hooks]
               [--approval-mode never|standard|risky]
  ./install.sh --dry-run

--agent-name     the agent's name
--workspace      agent working folder, default ~/agent
--token-file     file with the bot token (mode 600) instead of the hidden prompt
--owner-id       your Telegram numeric ID
--no-start       do not start the service
--non-interactive  ask nothing: flags, CAI_* env vars and saved answers only
--hooks, --no-hooks, --approval-mode  passed to the plugin installer as is
HELP
}

# Read KEY from versions.env as data; CAI_<KEY> in the environment wins (tests, forks).
pin() {
  local key="$1" override="CAI_$1" line
  if [ -n "${!override:-}" ]; then printf '%s\n' "${!override}"; return 0; fi
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "${line%%=*}" = "$key" ]; then printf '%s\n' "${line#*=}"; return 0; fi
  done < "$ROOT/versions.env"
  die "versions.env has no $key"
}

workspace=""; token_file=""; start=1; dry_run=0; hooks_flag=""
NONINTERACTIVE="${CAI_NONINTERACTIVE:-0}"
passthrough=()  # plugin installer flags we only forward
while (( $# )); do
  case "$1" in
    --agent-name|--workspace|--token-file|--owner-id)
      [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"
      case "$1" in
        --agent-name) CAI_AGENT_NAME="$2" ;; --workspace) workspace="$2" ;;
        --token-file) token_file="$2" ;; --owner-id) CAI_OWNER_ID="$2" ;;
      esac
      shift 2 ;;
    --start) start=1; shift ;;
    --no-start) start=0; shift ;;
    --hooks|--no-hooks) hooks_flag="$1"; shift ;;
    --approval-mode)
      [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"
      passthrough+=("$1" "$2"); shift 2 ;;
    --non-interactive) NONINTERACTIVE=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option $1, see ./install.sh --help" ;;
  esac
done

if [ "$dry_run" = 1 ]; then
  say "plan: questions, bot check, keys, kit $(pin KIT_REF | cut -c1-12), plugin $(pin PLUGIN_REF | cut -c1-12),"
  say "AGENTS.md, hourly snapshot, Codex login, root step if needed, logins, restart, check"
  exit 0
fi
[ "$(id -u)" != 0 ] || die "do not run as root: create a separate user for the agent"
[ -z "$token_file" ] || [ -f "$token_file" ] || die "no token file: $token_file"

# ---------------------------------------------------------------- preflight
say "preflight"
for bin in git python3 crontab curl jq; do
  command -v "$bin" > /dev/null || die "missing command: $bin"
done
command -v bun > /dev/null || die "bun not found (the bot runs on it): npm install -g bun"
command -v codex > /dev/null || die "codex not found: npm install -g @openai/codex"
CODEX_MIN="$(pin CODEX_MIN)"
codex_version="$(codex --version 2> /dev/null | awk '{print $NF}')"
if [ "$(printf '%s\n%s\n' "$CODEX_MIN" "$codex_version" | sort -V | head -n1)" != "$CODEX_MIN" ]; then
  die "codex $CODEX_MIN or newer required, found: ${codex_version:-unknown}"
fi
mkdir -p "$PREFIX" "$LOG_DIR" "$LOCAL_BIN" "$CODEX_HOME/skills"
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
printf '== install %s\n' "$(date -u +%FT%TZ)" > "$LOG"

# run_logged WHAT CMD...: output to the log; on failure the log tail and a stop.
run_logged() {
  local what="$1" rc=0; shift
  "$@" >> "$LOG" 2>&1 || rc=$?
  [ "$rc" = 0 ] && return 0
  tail -n 15 "$LOG" >&2
  die "$what failed (exit $rc), full log: $LOG"
}

# ---------------------------------------------------------------- answers
# Validators: print the problem and fail, stay silent on a good value. Values go into
# KEY="value" files: no expansion characters.
plain_problem() {
  # shellcheck disable=SC1003 # a single backslash in a single-quoted pattern
  case "$1" in
    *'"'*|*'$'*|*'`'*|*'\'*) echo "must not contain \" \$ \` or \\"; return 1 ;;
    *$'\n'*|*$'\r'*) echo "must be one line"; return 1 ;;
  esac
}
valid_plain() { local err; err="$(plain_problem "$1")" || { echo "the answer $err"; return 1; }; }
# shellcheck disable=SC2329 # called through ask
valid_agent_name() {
  [ -n "${1//[[:space:]]/}" ] && [ "${#1}" -le 64 ] || { echo "agent name: 1-64 characters"; return 1; }
  valid_plain "$1"
}
valid_owner_id() {
  [[ "$1" =~ ^[1-9][0-9]{4,14}$ ]] || { echo "owner ID must be a positive number"; return 1; }
}
# On a rerun the plugin keeps its owner: an empty answer is fine there.
# shellcheck disable=SC2329 # called through ask
valid_owner_id_or_kept() {
  [ -z "$1" ] && [ -e "$PLUGIN_ENV" ] && return 0
  valid_owner_id "$1"
}
valid_timezone() {
  [ -f "/usr/share/zoneinfo/$1" ] || { echo "unknown timezone: $1"; return 1; }
}

# ask VAR "prompt" "default" validator: a set VAR wins, then the prompt, then the default.
# A typed answer the validator rejects is asked again; a bad preset value stops the install.
ask() {
  local var="$1" prompt="$2" def="$3" valid="$4" val="${!1:-}" typed=0 err
  while :; do
    if [ -z "${!var:-}" ] && [ "$NONINTERACTIVE" != 1 ]; then
      typed=1
      read -r -p "$prompt [$def]: " val || typed=0
    fi
    val="${val:-$def}"
    if err="$("$valid" "$val")"; then
      printf -v "$var" '%s' "$val"
      return 0
    fi
    [ "$typed" = 1 ] || die "$prompt: $err"
    echo "[install] $err -- type it again"
    val=""
  done
}

# conf_val FILE KEY: value of KEY="value" or KEY=value, never sourced.
conf_val() {
  sed -n "s/^$2=//p" "$1" 2> /dev/null | head -n1 | sed 's/^"\(.*\)"$/\1/' || true
}
md_val() { sed -n "s/^\*\*$2:\*\* *//p" "$1" 2> /dev/null | head -n1 || true; }

# Defaults: the saved answers of this agent; on a first install, optionally the owner
# answers of a tg-agent-init agent of this Linux user.
d_name="assistant"; d_role="Personal assistant"
d_desc="Personal assistant, strategist and coach."; d_char="Direct, concrete, no flattery."
d_owner="Owner"; d_address=""; d_owner_id=""; d_tz="UTC"; d_lang="English"
SIBLING_KEYS=""
if [ -f "$AGENT_CONF" ]; then
  v="$(conf_val "$AGENT_CONF" AGENT_NAME)"; d_name="${v:-$d_name}"
  v="$(conf_val "$AGENT_CONF" AGENT_ROLE)"; d_role="${v:-$d_role}"
  v="$(conf_val "$AGENT_CONF" ROLE_DESCRIPTION)"; d_desc="${v:-$d_desc}"
  v="$(conf_val "$AGENT_CONF" CHARACTER)"; d_char="${v:-$d_char}"
  v="$(conf_val "$AGENT_CONF" OPERATOR_NAME)"; d_owner="${v:-$d_owner}"
  d_address="$(conf_val "$AGENT_CONF" OPERATOR_ADDRESS)"
  d_owner_id="$(conf_val "$AGENT_CONF" OWNER_CHAT_ID)"
  v="$(conf_val "$AGENT_CONF" TZ)"; d_tz="${v:-$d_tz}"
  v="$(conf_val "$AGENT_CONF" LANGUAGE)"; d_lang="${v:-$d_lang}"
  [ -n "$workspace" ] || workspace="$(conf_val "$AGENT_CONF" AGENT_HOME)"
elif [ "$NONINTERACTIVE" != 1 ]; then
  for conf in "$HOME"/agents/*/.claude/agent.conf; do
    [ -f "$conf" ] || continue
    sib="$(conf_val "$conf" AGENT_NAME)"
    [ -n "$sib" ] && [ "$conf" = "$HOME/agents/$sib/.claude/agent.conf" ] || continue
    read -r -p "Agent '$sib' already lives here. Take your name, Telegram ID, timezone, language and skill keys from it? [Y/n] " yn || yn=n
    case "$yn" in [nN]*) break ;; esac
    user_md="$HOME/agents/$sib/.claude/core/USER.md"
    v="$(conf_val "$conf" OPERATOR_NAME)"; ! valid_plain "$v" > /dev/null || d_owner="${v:-$d_owner}"
    v="$(md_val "$user_md" 'Address as')"; ! valid_plain "$v" > /dev/null || d_address="$v"
    v="$(conf_val "$conf" OWNER_CHAT_ID)"; ! valid_owner_id "$v" > /dev/null || d_owner_id="$v"
    v="$(conf_val "$conf" TZ)"; ! valid_timezone "$v" > /dev/null || d_tz="$v"
    v="$(md_val "$user_md" Language)"; v="${v%% to operator*}"
    ! valid_plain "$v" > /dev/null || d_lang="${v:-$d_lang}"
    v="$(conf_val "$conf" SECRETS_DIR)"
    [ -z "$v" ] || [ ! -f "$v/keys.env" ] || SIBLING_KEYS="$v/keys.env"
    say "taken from $sib; the rest of the questions are about the new agent"
    break
  done
fi
workspace="${workspace:-$HOME/agent}"

echo "== codex agent installer =="
ask CAI_AGENT_NAME "Agent name" "$d_name" valid_agent_name
ask CAI_ROLE "Agent role (short)" "$d_role" valid_plain
ask CAI_ROLE_DESCRIPTION "Role description" "$d_desc" valid_plain
ask CAI_CHARACTER "Character / tone" "$d_char" valid_plain
ask CAI_OWNER_NAME "Your name" "$d_owner" valid_plain
ask CAI_OWNER_ADDRESS "How should the agent address you" "${d_address:-$CAI_OWNER_NAME}" valid_plain
ask CAI_OWNER_ID "Your Telegram numeric user ID (ask @userinfobot)" "$d_owner_id" valid_owner_id_or_kept
ask CAI_TZ "Timezone (IANA, e.g. Asia/Makassar)" "$d_tz" valid_timezone
ask CAI_LANGUAGE "Language the agent speaks to you" "$d_lang" valid_plain
valid_plain "$workspace" > /dev/null || die "workspace path must not contain \" \$ \` or \\"

# ---------------------------------------------------------------- bot check
BOT_USERNAME=""
tmp_token=""
cleanup() { [ -z "$tmp_token" ] || rm -f -- "$tmp_token"; }
trap cleanup EXIT
preset_token="${CAI_BOT_TOKEN:-}"; unset CAI_BOT_TOKEN  # never hand it to child processes
if [ -e "$PLUGIN_ENV" ]; then
  say "bot: keeping the one already installed"
elif [ -z "$token_file" ]; then
  # Sets TOKEN_ERR (empty when Telegram accepts the token) and BOT_USERNAME.
  check_bot_token() {
    local getme
    TOKEN_ERR=""
    if ! [[ "$BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]]; then
      TOKEN_ERR="bot token format is wrong"; return
    fi
    if [ "${CAI_TEST_SKIP_GETME:-0}" = 1 ]; then BOT_USERNAME="test_bot"; return; fi
    getme="$(printf 'url = "https://api.telegram.org/bot%s/getMe"\n' "$BOT_TOKEN" | curl -q -sS -m 20 -K - || true)"
    if [ "$(jq -r '.ok // false' <<< "$getme" 2> /dev/null)" != true ] \
       || [ "$(jq -r '.result.id' <<< "$getme")" != "${BOT_TOKEN%%:*}" ]; then
      TOKEN_ERR="Telegram rejected the token"; return
    fi
    BOT_USERNAME="$(jq -r '.result.username' <<< "$getme")"
  }
  BOT_TOKEN="$preset_token"
  while :; do
    typed=0
    if [ -z "$preset_token" ] && [ "$NONINTERACTIVE" != 1 ]; then
      typed=1
      read -r -s -p "Bot token from @BotFather (hidden): " BOT_TOKEN || typed=0
      echo
    fi
    check_bot_token
    [ -n "$TOKEN_ERR" ] || break
    [ "$typed" = 1 ] || die "$TOKEN_ERR"
    echo "[install] $TOKEN_ERR -- paste it again"
  done
  tmp_token="$(mktemp "$CONF_DIR/.token.XXXXXX")"
  printf '%s\n' "$BOT_TOKEN" > "$tmp_token"
  unset BOT_TOKEN
  token_file="$tmp_token"
  say "bot: @$BOT_USERNAME"
fi

# checkout REPO REF DIR: clone once, then fetch; always a detached HEAD on REF.
checkout() {
  local repo="$1" ref="$2" dir="$3"
  if [ -d "$dir/.git" ]; then
    git -C "$dir" fetch -q origin >> "$LOG" 2>&1 || echo "could not update $dir, using what is there" >> "$LOG"
  else
    run_logged "download $repo" git clone -q "$repo" "$dir"
  fi
  git -C "$dir" -c advice.detachedHead=false checkout -q --detach "$ref" >> "$LOG" 2>&1 \
    || die "$repo has no version $ref"
}

# ---------------------------------------------------------------- keys
KIT_DIR="$PREFIX/kit"
KIT_WS="$PREFIX/kit-ws"
checkout "$(pin KIT_REPO)" "$(pin KIT_REF)" "$KIT_DIR"
if [ -n "$SIBLING_KEYS" ] && [ ! -f "$KEYS_FILE" ]; then
  cp "$SIBLING_KEYS" "$KEYS_FILE"
  say "skill keys: taken"
fi
if [ "$NONINTERACTIVE" != 1 ]; then
  say "keys for skills -- paste each key you prepared; Enter skips one (later: agent-keys setup)"
  AGENT_KEYS_FILE="$KEYS_FILE" python3 "$KIT_DIR/kit/bin/agent-keys" setup || true
fi
[ ! -f "$KEYS_FILE" ] || chmod 600 "$KEYS_FILE"

# ---------------------------------------------------------------- kit + skills
say "kit and skills"
mkdir -p "$KIT_WS/core" "$KIT_WS/tools"
touch "$KIT_WS/core/rules.md" "$KIT_WS/tools/TOOLS.md"  # install-kit.sh appends Claude rules here
# The kit installer also adds Claude Code plugins; CLAUDE_BIN=true turns that step into a no-op.
run_logged "kit install" env CLAUDE_BIN=true bash "$KIT_DIR/kit/install-kit.sh" "$KIT_WS" "$PREFIX/claude-unused"

skill_source() {  # print the kit path of a skill from the manifest
  local cat skill _kind
  while IFS=$'\t' read -r cat skill _kind; do
    [ "$skill" = "$1" ] && { printf '%s\n' "$KIT_WS/kit/skills/$cat/$skill"; return 0; }
  done < "$KIT_WS/kit/manifest.tsv"
  return 1
}
install_skill() {
  local name="$1" src dest="$CODEX_HOME/skills/$1" backup
  src="$(skill_source "$name")" || { echo "skill $name is not in the kit, skipped" >> "$LOG"; return 0; }
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if [ -f "$dest/$SKILL_MARKER" ]; then
      rm -rf -- "$dest"  # our own copy from an earlier run
    else
      backup="$CODEX_HOME/skills-replaced/$name.$(date +%Y%m%d%H%M%S)"
      mkdir -p "$CODEX_HOME/skills-replaced"
      say "your own skill $name moved to $backup"
      mv -- "$dest" "$backup"
    fi
  fi
  cp -RL -- "$src" "$dest"
  printf 'installed by codex-agent-init from tg-agent-init %s\n' "$(pin KIT_REF)" > "$dest/$SKILL_MARKER"
}
for skill in "${V1_SKILLS[@]}"; do install_skill "$skill"; done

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
cat > "$LOCAL_BIN/agent-login" <<EOF
#!/bin/sh
# Logins for the kit skills: google | github | vercel | status. Written by codex-agent-init.
exec python3 "$KIT_WS/kit/bin/agent-login" "\$@"
EOF
chmod 755 "$LOCAL_BIN/agent-login"
cat > "$LOCAL_BIN/agent-telegram" <<EOF
#!/bin/sh
# The owner's own Telegram account for the agent: setup | status | remove. Written by codex-agent-init.
exec python3 "$KIT_WS/kit/bin/agent-telegram" "\$@" --runtime codex --codex-home "$CODEX_HOME" \\
  --secrets-dir "$CONF_DIR" --restart-hint "systemctl --user restart $UNIT"
EOF
chmod 755 "$LOCAL_BIN/agent-telegram"
# The plugin's memory skill calls `brain`, but the plugin ships only its source.
cat > "$LOCAL_BIN/brain" <<EOF
#!/bin/sh
# The agent's long-term memory (the plugin's codex-brain). Written by codex-agent-init.
exec "$(command -v bun)" "$PLUGIN_DIR/codex-brain/bin/brain.ts" "\$@"
EOF
chmod 755 "$LOCAL_BIN/brain"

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
export PATH="$LOCAL_BIN:$PATH"  # pipx tools from the kit (gws) for the logins below

# ---------------------------------------------------------------- Codex login
if codex login status >> "$LOG" 2>&1; then
  say "codex: logged in"
elif [ "$NONINTERACTIVE" != 1 ]; then
  say "codex: log in with your ChatGPT account (open the link, enter the code)"
  codex login --device-auth || die "codex login not finished; run the installer again"
else
  say "codex: not logged in -- run: codex login --device-auth"
fi

# ---------------------------------------------------------------- plugin
say "telegram plugin"
# A run cut off mid-patch leaves staged edits that would block the reapply: drop tracked
# edits only (the plugin's settings are ignored by its git, so they stay).
[ ! -d "$PLUGIN_DIR/.git" ] || git -C "$PLUGIN_DIR" reset -q --hard >> "$LOG" 2>&1 || true
checkout "$(pin PLUGIN_REPO)" "$(pin PLUGIN_REF)" "$PLUGIN_DIR"
# Our small plugin patches (patches/plugin/*.patch), committed on top of the pin so the copy
# stays clean for the plugin's own /doctor. A patch that no longer applies stops the install.
for patch in "${CAI_PATCH_DIR:-$ROOT/patches/plugin}"/*.patch; do
  [ -f "$patch" ] || continue
  # --index stages exactly the patch's files: the plugin's settings (bot token) never get in
  git -C "$PLUGIN_DIR" apply --index --check "$patch" >> "$LOG" 2>&1 \
    || die "plugin patch $(basename "$patch") does not apply to $(pin PLUGIN_REF)"
  git -C "$PLUGIN_DIR" apply --index "$patch"
  git -C "$PLUGIN_DIR" -c user.name=codex-agent-init -c user.email=codex-agent-init@localhost \
    -c commit.gpgsign=false commit -q --no-verify -m "codex-agent-init: $(basename "$patch" .patch)"
done
base_args=(--non-interactive --agent-name "$CAI_AGENT_NAME" --workspace "$workspace")
[ "$start" = 0 ] || base_args+=(--start)
plugin_args=("${base_args[@]}")
[ -z "$token_file" ] || plugin_args+=(--token-file "$token_file")
[ -z "$CAI_OWNER_ID" ] || plugin_args+=(--owner-id "$CAI_OWNER_ID")
[ -z "$hooks_flag" ] || plugin_args+=("$hooks_flag")
plugin_args+=("${passthrough[@]}")
# run_plugin: 0 ok, 3 installed but a root step is needed (setup-final-check.ts); else stop.
run_plugin() {
  local rc=0
  bash "$PLUGIN_DIR/install.sh" "$@" >> "$LOG" 2>&1 || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then
    tail -n 15 "$LOG" >&2
    die "plugin install failed (exit $rc), full log: $LOG"
  fi
  return "$rc"
}
plugin_log_from=$(( $(wc -l < "$LOG") + 1 ))
plugin_rc=0
run_plugin "${plugin_args[@]}" || plugin_rc=$?
cleanup; tmp_token=""
AGENT_KEYS_FILE="$KEYS_FILE" CAI_PREFIX="$PREFIX" "$BIN/voice-key-sync" >> "$LOG" 2>&1

# ---------------------------------------------------------------- bot commands + 👀
# /onboard and /check as the plugin's custom commands (they join the «/» menu through
# patches/plugin), rendered with this server's paths. Other files in the folder are the owner's.
COMMANDS_DIR="$PREFIX/commands"
mkdir -p "$COMMANDS_DIR"
for tpl in "$ROOT"/templates/commands/*.md; do
  text="$(cat "$tpl")"
  text="${text//@WORKSPACE@/"$workspace"}"
  text="${text//@COMMANDS_DIR@/"$COMMANDS_DIR"}"
  text="${text//@KIT_WS@/"$KIT_WS"}"
  text="${text//@KEYS_FILE@/"$KEYS_FILE"}"
  text="${text//@CODEX_HOME@/"$CODEX_HOME"}"
  text="${text//@SKILLS@/"${V1_SKILLS[*]}"}"
  printf '%s\n' "$text" > "$COMMANDS_DIR/$(basename "$tpl")"
done
# set_plugin_env KEY VALUE: one KEY line in the plugin's settings, ours wins over its default.
set_plugin_env() {
  local tmp
  [ -f "$PLUGIN_ENV" ] || return 0
  tmp="$(mktemp "$PLUGIN_ENV.XXXXXX")"
  { awk -v key="$1" '$0 !~ "^[[:space:]]*(export[[:space:]]+)?" key "[[:space:]]*="' "$PLUGIN_ENV" > "$tmp" \
    && printf '%s="%s"\n' "$1" "$2" >> "$tmp" \
    && chmod --reference="$PLUGIN_ENV" "$tmp" \
    && mv -f -- "$tmp" "$PLUGIN_ENV"; } || { rm -f -- "$tmp"; die "could not update the plugin settings"; }
}
set_plugin_env KROT_CODEX_COMMANDS_DIR "$COMMANDS_DIR"
set_plugin_env KROT_ACK_REACTION eyes  # 👀 on every owner message, as in tg-agent-init
say "bot commands: /onboard /check, read reaction on"

# ---------------------------------------------------------------- AGENTS.md + backup
mkdir -p "$workspace"
profile="$(cat <<EOF
## Agent and owner

- Name: $CAI_AGENT_NAME. Role: $CAI_ROLE. $CAI_ROLE_DESCRIPTION
- Character: $CAI_CHARACTER
- Owner: $CAI_OWNER_NAME, address them as «$CAI_OWNER_ADDRESS».${CAI_OWNER_ID:+ Telegram ID: $CAI_OWNER_ID.}
- Owner's timezone: $CAI_TZ. Speak to the owner in: $CAI_LANGUAGE.
EOF
)"
# Subagents (multi_agent_v2) in Codex's config: /doctor wants the [features.multi_agent_v2]
# table with a hint text. The helper writes only a result that parses and keeps every other
# setting; the owner's own multi_agent_v2 choice is kept. The dispatcher rule in AGENTS.md
# tells the agent to use subagents, so it goes in only when they are on.
for t in agents-overlay.md dispatcher.md; do [ -s "$ROOT/templates/$t" ] || die "missing templates/$t"; done
overlay="$(cat "$ROOT/templates/agents-overlay.md")"
rc=0; python3 "$ROOT/lib/enable-subagents.py" "$CODEX_HOME/config.toml" "$ROOT/templates/multi-agent.toml" || rc=$?
case "$rc" in
  0|2) say "subagents: on"; overlay+=$'\n\n'"$(cat "$ROOT/templates/dispatcher.md")" ;;
  3) say "subagents: off by your multi_agent_v2 setting, kept" ;;
  *) say "subagents: $CODEX_HOME/config.toml left as is (code $rc), /doctor shows what to add" ;;
esac
replace_block "$workspace/AGENTS.md" "$MD_BEGIN" "$MD_END" "$profile"$'\n\n'"$overlay"


# Codex's own instructions file: /doctor wants it present and locked by root (chattr +i).
[ -e "$CODEX_HOME/AGENTS.md" ] || printf '# Owner instructions for Codex\n' > "$CODEX_HOME/AGENTS.md"

for f in lib.sh snapshot.sh secret-scan.py notify-owner.sh backup-github.sh; do
  install -m 755 "$KIT_DIR/server/bin/$f" "$BIN/$f"
done
# Saved answers; backup-github.sh adds SNAPSHOT_REMOTE here, keep it.
remote="$(conf_val "$AGENT_CONF" SNAPSHOT_REMOTE)"
conf_tmp="$(mktemp "$AGENT_CONF.XXXXXX")"
{
  printf 'AGENT_NAME="%s"\nAGENT_HOME="%s"\nLOG_DIR="%s"\nSECRETS_DIR="%s"\n' \
    "$CAI_AGENT_NAME" "$workspace" "$LOG_DIR" "$CONF_DIR"
  printf 'AGENT_ROLE="%s"\nROLE_DESCRIPTION="%s"\nCHARACTER="%s"\n' \
    "$CAI_ROLE" "$CAI_ROLE_DESCRIPTION" "$CAI_CHARACTER"
  printf 'OPERATOR_NAME="%s"\nOPERATOR_ADDRESS="%s"\nOWNER_CHAT_ID="%s"\nTZ="%s"\nLANGUAGE="%s"\n' \
    "$CAI_OWNER_NAME" "$CAI_OWNER_ADDRESS" "$CAI_OWNER_ID" "$CAI_TZ" "$CAI_LANGUAGE"
  [ -z "$remote" ] || printf 'SNAPSHOT_REMOTE="%s"\n' "$remote"
} > "$conf_tmp"
mv -f -- "$conf_tmp" "$AGENT_CONF"
{ crontab -l 2> /dev/null | grep -vF "$CRON_TAG" || true
  echo "17 * * * * \"$BIN/snapshot.sh\" >> \"$LOG_DIR/cron.log\" 2>&1 $CRON_TAG"
} | crontab -
say "AGENTS.md and hourly snapshot"

# ---------------------------------------------------------------- root step
# Plugin exit 3: the command protection needs one root command. Show it as one line, wait,
# then reinstall the hooks so the agent gets full access.
locked() { lsattr -d "$1" 2> /dev/null | awk '{print $1}' | grep -q i; }
root_cmds=()
if [ "$plugin_rc" = 3 ]; then
  while IFS= read -r line; do root_cmds+=("$line"); done \
    < <(tail -n "+$plugin_log_from" "$LOG" \
          | sed -n 's/^[[:space:]]*\(sudo install -D -o root [^;&|`$]*\)$/\1/p' | awk '!seen[$0]++')
fi
locked "$CODEX_HOME/AGENTS.md" || root_cmds+=("sudo chattr +i $(printf %q "$CODEX_HOME/AGENTS.md")")
if [ "$plugin_rc" = 3 ] && [ "${#root_cmds[@]}" = 0 ]; then
  say "the plugin needs an action from you, read the end of $LOG"
fi
if [ "${#root_cmds[@]}" -gt 0 ]; then
  root_line="$(printf '%s && ' "${root_cmds[@]}")"; root_line="${root_line% && }"
  echo
  echo "== Root step: log in as root in a second terminal and run this one line:"
  echo
  echo "$root_line"
  echo
  if [ "$NONINTERACTIVE" != 1 ]; then
    read -r -p "Press Enter when done " _ || true
    if [ "$plugin_rc" = 3 ]; then
      say "telegram plugin: full access"
      plugin_rc=0
      run_plugin "${base_args[@]}" --hooks "${passthrough[@]}" || plugin_rc=$?
    fi
  elif [ "$plugin_rc" = 3 ]; then
    say "then run ./install.sh again"
  fi
fi

# ---------------------------------------------------------------- logins (optional)
if [ "$NONINTERACTIVE" != 1 ]; then
  say "logins -- optional, each can be done later"
  AGENT_LOGIN="${CAI_TEST_AGENT_LOGIN:-$KIT_WS/kit/bin/agent-login}"
  login_status="$(timeout 90 python3 "$AGENT_LOGIN" status 2> /dev/null || true)"
  for svc in google github vercel; do
    if grep -Eq "^$svc +logged in" <<< "$login_status"; then
      say "$svc: already logged in"
      continue
    fi
    read -r -p "Log in to $svc now? [y/N] " yn || yn=n
    case "$yn" in
      y|Y) python3 "$AGENT_LOGIN" "$svc" || say "$svc: not finished; later: agent-login $svc" ;;
      *) say "$svc: later: agent-login $svc" ;;
    esac
  done
  if [ -z "$(conf_val "$AGENT_CONF" SNAPSHOT_REMOTE)" ] \
     && command -v gh > /dev/null 2>&1 && gh auth status > /dev/null 2>&1; then
    read -r -p "Back up the agent to a private GitHub repo every hour? [Y/n] " yn || yn=n
    case "$yn" in
      n|N) say "backup: later: $BIN/backup-github.sh setup" ;;
      *) if bash "$BIN/backup-github.sh" setup >> "$LOG" 2>&1; then say "backup: on"
         else say "backup: not set up, see $LOG; later: $BIN/backup-github.sh setup"; fi ;;
    esac
  fi
  AGENT_TELEGRAM="${CAI_TEST_AGENT_TELEGRAM:-$LOCAL_BIN/agent-telegram}"
  read -r -p "Connect your personal Telegram account to the agent (it can read and send messages as you)? [y/N] " yn || yn=n
  case "$yn" in
    y|Y) "$AGENT_TELEGRAM" setup || say "telegram account: not finished; later: agent-telegram setup" ;;
    *) say "telegram account: later: agent-telegram setup" ;;
  esac
fi

# ---------------------------------------------------------------- restart + check
service="not started (--no-start)"
if [ "$start" = 1 ]; then
  # enable --now leaves a running bot on its old settings: restart it.
  systemctl --user restart "$UNIT" >> "$LOG" 2>&1 || true
  sleep "${CAI_TEST_SLEEP:-3}"
  if systemctl --user is-active --quiet "$UNIT"; then
    service="running"
  else
    service="NOT running: journalctl --user -u $UNIT -n 50"
    [ "$plugin_rc" != 0 ] || plugin_rc=1
  fi
fi
doctor="ok"
(cd "$PLUGIN_DIR/plugin" && bun run doctor) >> "$LOG" 2>&1 || doctor="problems, see $LOG"
[ "$plugin_rc" != 3 ] || doctor="limited until the root step is done, see $LOG"

echo
echo "== Done. Agent '$CAI_AGENT_NAME'${BOT_USERNAME:+ (@$BOT_USERNAME)}"
echo "  workspace:  $workspace"
echo "  service:    $service"
echo "  check:      $doctor"
echo "  add keys:   agent-keys setup"
echo "  logins:     agent-login google | github | vercel | status"
echo "  telegram:   agent-telegram setup | status | remove   (your own account, optional)"
echo "  next:       write /help to the bot"
exit "$plugin_rc"
