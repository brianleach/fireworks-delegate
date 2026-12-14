#!/usr/bin/env bash
# Preflight check for the fireworks-delegate skill.
# Verifies: claude, nexus, and jq installed, a signed-in Nexus account
# with an unexpired key, and a live smoke test through claude -p against
# the default model. Exits nonzero with fix instructions if anything is
# missing.
set -euo pipefail

DEFAULT_MODEL="auto[1m]"
SMOKE_TIMEOUT_SECS="${FW_SMOKE_TIMEOUT_SECS:-120}"
KEY_EXPIRY_WARN_SECS=$((2 * 24 * 3600))
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

failures=0

# Portable timeout: prefer coreutils timeout/gtimeout, fall back to perl alarm.
with_timeout() {
  local secs="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$secs" "$@"
  else
    perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
  fi
}

pass() { printf 'ok    %s\n' "$1"; }
warn() {
  printf 'warn  %s\n' "$1"
  printf '      note: %s\n' "$2"
}
fail() {
  printf 'FAIL  %s\n' "$1"
  printf '      fix: %s\n' "$2"
  failures=$((failures + 1))
}

# 1. Tools on PATH
if command -v claude >/dev/null 2>&1; then
  pass "claude CLI found: $(command -v claude) ($(claude --version 2>/dev/null || echo 'version unknown'))"
else
  fail "claude CLI not found on PATH" \
    "install Claude Code: npm install -g @anthropic-ai/claude-code   (or see https://code.claude.com/docs/en/setup)"
fi
have_nexus=0
if command -v nexus >/dev/null 2>&1; then
  have_nexus=1
  pass "nexus CLI found: $(command -v nexus)"
else
  fail "nexus CLI not found on PATH" \
    "install the Nexus CLI and sign in: see https://docs.fireworks.ai/nexus/cli (do NOT run nexus claude on; this skill never needs it)"
fi
have_jq=0
if command -v jq >/dev/null 2>&1; then
  have_jq=1
  pass "jq found: $(command -v jq)"
else
  fail "jq not found on PATH" "install jq: brew install jq   (or apt-get install jq)"
fi

# 2. Nexus account signed in, with a key that is not about to expire.
# Browser sign-in keys expire after 7 days by default.
if [ "$have_nexus" -eq 1 ] && [ "$have_jq" -eq 1 ]; then
  nexus_status="$(nexus status --json 2>/dev/null || true)"
  if [ "$(printf '%s' "$nexus_status" | jq -r '.auth.signedIn // false' 2>/dev/null)" = "true" ]; then
    pass "signed in to Nexus as account $(printf '%s' "$nexus_status" | jq -r '.auth.accountId // "unknown"')"
    secs_left="$(printf '%s' "$nexus_status" |
      jq -r '(.keyExpiresAt // empty) | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 - now | floor' 2>/dev/null || true)"
    if [ -n "$secs_left" ] && [ "$secs_left" -le 0 ]; then
      fail "Nexus key has expired" "run: nexus login"
    elif [ -n "$secs_left" ] && [ "$secs_left" -lt "$KEY_EXPIRY_WARN_SECS" ]; then
      warn "Nexus key expires in $((secs_left / 3600)) hour(s)" \
        "delegate runs fail once it expires; run nexus login to renew it"
    fi
  else
    fail "not signed in to Nexus" "run: nexus login"
  fi
fi

# 3. Global Nexus routing. `nexus claude on` writes an env block and key
# helper into the user settings, which reroutes every Claude Code session
# on the machine. Delegate runs do not need it (their --settings outrank
# the user file), but it breaks the user's other sessions, so warn.
for settings_file in "${HOME}/.claude/settings.json" ".claude/settings.json" ".claude/settings.local.json"; do
  if [ -f "$settings_file" ] &&
    grep -Eq '"ANTHROPIC_(AUTH_TOKEN|API_KEY|CUSTOM_HEADERS|BASE_URL)"' "$settings_file" 2>/dev/null; then
    warn "Anthropic endpoint or auth override found in $settings_file" \
      "if Nexus is switched on globally, run nexus claude off: this skill scopes Nexus to each delegate run and does not need it"
  fi
done

# 4. Smoke test: one-shot claude -p through fw-claude.sh, the exact path
# delegate.sh uses.
if [ "$failures" -eq 0 ]; then
  printf '...   smoke test: claude -p via fw-claude.sh (model %s, timeout %ss)\n' "$DEFAULT_MODEL" "$SMOKE_TIMEOUT_SECS"
  smoke_output=""
  if smoke_output=$(with_timeout "$SMOKE_TIMEOUT_SECS" "$SCRIPT_DIR/fw-claude.sh" "$DEFAULT_MODEL" \
    -p "Reply with the single word: ready" </dev/null 2>&1) && [ -n "$smoke_output" ]; then
    pass "smoke test succeeded (model responded: $(printf '%s' "$smoke_output" | tail -c 200 | tr '\n' ' '))"
  else
    fail "smoke test against $DEFAULT_MODEL failed" \
      "try manually: scripts/fw-claude.sh '$DEFAULT_MODEL' -p \"say hello\". A 403 saying Nexus Auto is only available on Nexus means the signed-in account is not on Nexus. Output was: $(printf '%s' "$smoke_output" | tail -c 300 | tr '\n' ' ')"
  fi
else
  printf 'skip  smoke test (fix the failures above first)\n'
fi

echo
if [ "$failures" -gt 0 ]; then
  echo "check-env: NOT READY ($failures problem(s) found)"
  exit 1
fi
echo "check-env: ready to delegate"
