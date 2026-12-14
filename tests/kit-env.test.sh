#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2329  # test idioms: a && pass || bad, literal $ in sh -c, trap
# Tests for bin/kit-env: keys reach a child started with Codex's allowlisted env only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT_ENV="$ROOT/bin/kit-env"
fail=0
pass() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

home="$(mktemp -d)"
cleanup() { find "$home" -delete 2>/dev/null || true; }
trap cleanup EXIT
mkdir -p "$home/.config/codex-agent-init"
kf="$home/.config/codex-agent-init/keys.env"
printf '%s\n' '# agent keys' 'GROQ_API_KEY="gsk_test123"' 'BAD_KEY="a$(touch x)"' \
  'not a line' 'LD_PRELOAD="/tmp/evil.so"' 'JINA_API_KEY="jina_9"' > "$kf"
chmod 600 "$kf"

run() { env -i PATH="/usr/bin:/bin" HOME="$home" "$@"; }

out="$(run "$KIT_ENV" sh -c 'printf %s "$GROQ_API_KEY"')"
[ "$out" = "gsk_test123" ] && pass "key visible in allowlisted child" || bad "key missing: '$out'"

out="$(run "$KIT_ENV" sh -c 'printf %s "${BAD_KEY-unset}"')"
[ "$out" = "unset" ] && pass "shell-active value ignored" || bad "bad value loaded: '$out'"

out="$(run "$KIT_ENV" sh -c 'printf %s "${LD_PRELOAD-unset}"')"
[ "$out" = "unset" ] && pass "non-key name ignored" || bad "LD_PRELOAD loaded: '$out'"

out="$(run GROQ_API_KEY=override "$KIT_ENV" sh -c 'printf %s "$GROQ_API_KEY"')"
[ "$out" = "override" ] && pass "existing env wins" || bad "env overridden: '$out'"

out="$(run "$KIT_ENV" --export)"
expected="$(printf '%s\n' 'export GROQ_API_KEY="gsk_test123"' 'export JINA_API_KEY="jina_9"')"
[ "$out" = "$expected" ] && pass "--export prints only safe keys" || bad "--export: '$out'"

out="$(run "$KIT_ENV" --export | env -i PATH=/usr/bin:/bin sh -c '. /dev/stdin; printf %s "$JINA_API_KEY"')"
[ "$out" = "jina_9" ] && pass "--export output is sourceable" || bad "sourced: '$out'"

rm -f "$kf"
out="$(run "$KIT_ENV" sh -c 'printf %s "${GROQ_API_KEY-unset}"')"
[ "$out" = "unset" ] && pass "missing file is a no-op" || bad "missing file: '$out'"

rc=0; run "$KIT_ENV" sh -c 'exit 7' || rc=$?
[ "$rc" -eq 7 ] && pass "exit code passed through" || bad "wrong exit code: $rc"

rc=0; run "$KIT_ENV" 2>/dev/null || rc=$?
[ "$rc" -ne 0 ] && pass "no command is an error" || bad "no command accepted"

out="$(run "$KIT_ENV" --export)"
[ -z "$out" ] && pass "--export without file prints nothing" || bad "--export no file: '$out'"

exit "$fail"
