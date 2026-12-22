#!/usr/bin/env bash
# Shared wrapper: run the claude CLI against Fireworks with the user's
# Nexus account, scoped to this one invocation. Used by check-env.sh and
# delegate.sh. Run with no arguments for usage.
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "usage: fw-claude.sh <model> [claude args...]" >&2
  echo "  <model> is auto[1m] (Nexus Auto) or another model ID your Fireworks plan includes" >&2
  exit 1
fi
model="$1"
shift

# The model is interpolated into a JSON literal below; reject anything
# outside the characters Fireworks model IDs and the [1m] suffix use.
case "$model" in
  *[!A-Za-z0-9/._\[\]-]*)
    echo "error: model contains unexpected characters: $model" >&2
    exit 1
    ;;
esac

for tool in claude nexus jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool not found on PATH (run scripts/check-env.sh for install hints)" >&2
    exit 1
  fi
done

# `nexus claude on` normally rewrites ~/.claude/settings.json, which
# reroutes every Claude Code session on the machine. Pointing
# --settings-path and --data-dir at a private temp dir makes it write a
# throwaway settings file instead, so Nexus still owns the endpoint,
# headers, and key lookup while nothing global changes. A fresh dir per
# run keeps parallel delegates from racing on one file.
#
# NEXUS_CLAUDE_KEY_HELPER=always makes the file fetch the key from the
# Nexus key store through apiKeyHelper, so the key is never written to
# disk or argv. It also forces API-key auth over the claude.ai login, so
# Nexus Auto stays on Fireworks open models and never bills turns to the
# user's Claude subscription.
state_dir="$(mktemp -d "${TMPDIR:-/tmp}/fw-nexus.XXXXXX")"
nexus_settings="$state_dir/nexus-settings.json"
nexus_paths=(--settings-path "$nexus_settings" --data-dir "$state_dir/data")

# Any other Claude credential or provider switch in the environment makes
# Nexus ignore NEXUS_CLAUDE_KEY_HELPER and write the raw key into the
# settings file, and an ANTHROPIC_API_KEY also makes it edit
# ~/.claude.json. claude itself would pick these over the key helper. So
# nexus and claude both run without them.
provider_switches=(
  CLAUDE_CODE_USE_BEDROCK
  CLAUDE_CODE_USE_VERTEX
  CLAUDE_CODE_USE_FOUNDRY
  CLAUDE_CODE_USE_MANTLE
  CLAUDE_CODE_USE_ANTHROPIC_AWS
  CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD
)
without_other_auth=(env
  -u ANTHROPIC_API_KEY
  -u ANTHROPIC_AUTH_TOKEN
  -u ANTHROPIC_PROFILE
  -u ANTHROPIC_FEDERATION_RULE_ID
  -u CLAUDE_CODE_OAUTH_TOKEN
)
for name in "${provider_switches[@]}"; do
  without_other_auth+=(-u "$name")
done

# nexus does not inherit the lock (fd 9), so a background process it
# starts cannot keep it.
run_nexus() {
  "${without_other_auth[@]}" NEXUS_CLAUDE_KEY_HELPER=always nexus "$@" 2>&1 9>&-
}

redact() {
  sed -E 's/(fw_|sk-)[A-Za-z0-9_-]+/\1[redacted]/g'
}

# `nexus claude on` records every --settings-path it writes in
# ~/.nexus/config.json and marks the claude harness enabled there. From
# the moment it starts until `nexus claude off` has run on the same
# paths, every way out of this script has to go through unregister.
registered=0
unregister() {
  local out
  # `off` refuses a settings file that is not valid JSON, and nothing in
  # this one is needed any more.
  printf '{}\n' >"$nexus_settings"
  if ! out="$(run_nexus claude off "${nexus_paths[@]}")"; then
    echo "error: nexus claude off failed for the delegate's temp settings ($nexus_settings); check ~/.nexus/config.json" >&2
    printf '%s\n' "$out" | redact >&2
    return 1
  fi
  registered=0
}

# shellcheck disable=SC2317,SC2329 # invoked by the EXIT trap
cleanup() {
  trap '' TERM INT HUP ALRM
  if [ "$registered" -eq 1 ]; then unregister || true; fi
  rm -rf "$state_dir"
}
trap cleanup EXIT
# Explicit traps make bash wait for a running nexus before it exits, so
# `off` never overtakes an `on` that is still writing.
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
trap 'exit 142' ALRM

# Parallel delegates would race on Nexus's read-modify-write of that
# config, so the on/copy/off step runs under a lock. It is a kernel lock on
# fd 9, which goes away with its owner even on SIGKILL: there is no stale
# lock to detect, and no race between waiters over who removes it. The
# file only records the owner's pid for the timeout message. macOS has no
# flock command, but perl takes the same lock on the shell's descriptor.
lock_file="${TMPDIR:-/tmp}/fw-nexus-$UID.lock"
try_lock() {
  if command -v flock >/dev/null 2>&1; then
    flock -n 9
  else
    perl -e 'use Fcntl ":flock"; open(my $lock, ">>&=", 9) or exit 1; exit(flock($lock, LOCK_EX | LOCK_NB) ? 0 : 1)'
  fi
}
exec 9>>"$lock_file"
lock_wait_ticks=$((${FW_NEXUS_LOCK_WAIT_SECS:-60} * 2))
waited=0
until try_lock; do
  if [ "$waited" -ge "$lock_wait_ticks" ]; then
    echo "error: timed out waiting for $lock_file, held by pid $(cat "$lock_file")" >&2
    exit 1
  fi
  sleep 0.5
  waited=$((waited + 1))
done
printf '%s\n' "$$" >"$lock_file"

printf '{}\n' >"$nexus_settings"
nexus_args=(claude on --non-interactive --skip-install-check "${nexus_paths[@]}")
if [ -n "${FW_BASE_URL:-}" ]; then
  nexus_args+=(--base-url "$FW_BASE_URL")
fi
registered=1
if ! nexus_out="$(run_nexus "${nexus_args[@]}")"; then
  echo "error: nexus could not build delegate settings (signed in? run: nexus login)" >&2
  printf '%s\n' "$nexus_out" | redact >&2
  exit 1
fi

# Nexus still writes a raw key when its key store cannot serve the helper,
# and always adds an OpenAI key saved with `nexus auto`. Refuse both.
raw_key="$(jq -r '
  [.. | strings | scan("(?:^|[^A-Za-z0-9_/.-])(fw_|sk-)[A-Za-z0-9]") | .[0]]
  | if index("fw_") then "fireworks" elif index("sk-") then "openai" else "" end' "$nexus_settings")"
case "$raw_key" in
  fireworks)
    echo "error: nexus put a raw Fireworks key in the delegate's temp settings instead of its key helper; not running claude on it" >&2
    printf '%s\n' "$nexus_out" | grep 'Kept the Fireworks key' | redact >&2 || true
    exit 1
    ;;
  openai)
    echo "error: nexus put the OpenAI key saved with 'nexus auto' in the delegate's temp settings; not running claude on it" >&2
    echo "keep it out with: nexus auto --providers fireworks (nexus auto --reset undoes that; both apply to all your Nexus use)" >&2
    exit 1
    ;;
esac

# Keep only the connection: the env block and the key helper. Nexus's
# status line, rate hook, model picker, and plugin are interactive extras
# a headless delegate does not need, and the picker would leak Fireworks
# models into the user's shared /model cache. The provider switches are
# blanked because one set in ~/.claude/settings.json would otherwise send
# the delegate, and the key, to that provider.
settings_file="$state_dir/settings.json"
jq --arg model "$model" --arg switches "${provider_switches[*]}" '{
    env: ((.env // {}) | del(.CLAUDE_CODE_PLUGIN_DIRS) + {
      ANTHROPIC_MODEL: $model,
      ANTHROPIC_DEFAULT_OPUS_MODEL: $model,
      ANTHROPIC_DEFAULT_SONNET_MODEL: $model,
      ANTHROPIC_DEFAULT_HAIKU_MODEL: $model,
      CLAUDE_CODE_SUBAGENT_MODEL: $model
    } + ($switches | split(" ") | map({(.): ""}) | add)),
    apiKeyHelper: .apiKeyHelper
  }' "$nexus_settings" >"$settings_file"
unregister || exit 1
exec 9>&-

if [ "$(jq -r '.apiKeyHelper // empty' "$settings_file")" = "" ] ||
  [ "$(jq -r '.env.ANTHROPIC_BASE_URL // empty' "$settings_file")" = "" ]; then
  echo "error: nexus wrote settings without a base URL or key helper; upgrade it (nexus upgrade) and retry" >&2
  exit 1
fi

# Every model slot points at the delegate model: with API-key auth to
# Fireworks, a slot left on a Claude model would fail for lack of an
# Anthropic credential. WebSearch and WebFetch are Anthropic server-side
# tools the Fireworks endpoint rejects.
# CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT keeps claude from
# hanging on the context-window lookup for model IDs it does not know.
#
# Not exec, so the EXIT trap can remove the temp dir. claude runs as a
# background child instead, with stdin passed through explicitly, and
# termination signals are forwarded to it: delegate.sh's timeout (a
# perl alarm on machines without coreutils) signals only this wrapper,
# and without forwarding claude would keep editing the worktree after
# the run was declared over.
"${without_other_auth[@]}" \
  ANTHROPIC_SMALL_FAST_MODEL="$model" \
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
  CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT=1 \
  claude --model "$model" --settings "$settings_file" \
  --disallowedTools "WebSearch,WebFetch" "$@" <&0 &
child=$!
trap 'kill -TERM "$child" 2>/dev/null' TERM INT HUP ALRM
status=0
wait "$child" || status=$?
# A trapped signal makes wait return early; wait again for claude to exit.
if kill -0 "$child" 2>/dev/null; then
  status=0
  wait "$child" || status=$?
fi
exit "$status"
