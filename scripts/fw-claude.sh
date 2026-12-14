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
lock_dir="${TMPDIR:-/tmp}/fw-nexus.lock"
have_lock=0
# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
  rm -rf "$state_dir"
  if [ "$have_lock" -eq 1 ]; then rmdir "$lock_dir" 2>/dev/null || true; fi
}
trap cleanup EXIT

# `nexus claude on` records every --settings-path it writes in
# ~/.nexus/config.json and marks the claude harness enabled there, so
# each run unregisters with `nexus claude off` on the same paths as soon
# as the settings are copied out. Parallel delegates would race on that
# read-modify-write, so the on/copy/off step runs under a lock.
lock_wait_ticks=$((${FW_NEXUS_LOCK_WAIT_SECS:-60} * 2))
waited=0
until mkdir "$lock_dir" 2>/dev/null; do
  if [ "$waited" -ge "$lock_wait_ticks" ]; then
    echo "error: timed out waiting for $lock_dir (remove it if no delegate is starting)" >&2
    exit 1
  fi
  sleep 0.5
  waited=$((waited + 1))
done
have_lock=1

nexus_settings="$state_dir/nexus-settings.json"
printf '{}\n' >"$nexus_settings"
nexus_paths=(--settings-path "$nexus_settings" --data-dir "$state_dir/data")
nexus_args=(claude on --non-interactive --skip-install-check "${nexus_paths[@]}")
if [ -n "${FW_BASE_URL:-}" ]; then
  nexus_args+=(--base-url "$FW_BASE_URL")
fi
if ! nexus_out="$(NEXUS_CLAUDE_KEY_HELPER=always nexus "${nexus_args[@]}" 2>&1)"; then
  echo "error: nexus could not build delegate settings (signed in? run: nexus login)" >&2
  printf '%s\n' "$nexus_out" | sed -E 's/fw_[A-Za-z0-9]+/fw_[redacted]/g' >&2
  exit 1
fi

# Keep only the connection: the env block and the key helper. Nexus's
# status line, rate hook, model picker, and plugin are interactive extras
# a headless delegate does not need, and the picker would leak Fireworks
# models into the user's shared /model cache.
settings_file="$state_dir/settings.json"
jq --arg model "$model" '{
    env: ((.env // {}) | del(.CLAUDE_CODE_PLUGIN_DIRS) + {
      ANTHROPIC_MODEL: $model,
      ANTHROPIC_DEFAULT_OPUS_MODEL: $model,
      ANTHROPIC_DEFAULT_SONNET_MODEL: $model,
      ANTHROPIC_DEFAULT_HAIKU_MODEL: $model,
      CLAUDE_CODE_SUBAGENT_MODEL: $model
    }),
    apiKeyHelper: .apiKeyHelper
  }' "$nexus_settings" >"$settings_file"
if ! nexus_out="$(nexus claude off "${nexus_paths[@]}" 2>&1)"; then
  echo "error: nexus claude off failed for the delegate's temp settings; check ~/.nexus/config.json" >&2
  printf '%s\n' "$nexus_out" | sed -E 's/fw_[A-Za-z0-9]+/fw_[redacted]/g' >&2
  exit 1
fi
rmdir "$lock_dir"
have_lock=0

if [ "$(jq -r '.apiKeyHelper // empty' "$settings_file")" = "" ] ||
  [ "$(jq -r '.env.ANTHROPIC_BASE_URL // empty' "$settings_file")" = "" ]; then
  echo "error: nexus wrote settings without a base URL or key helper; upgrade it (nexus upgrade) and retry" >&2
  exit 1
fi

# Every model slot points at the delegate model: with API-key auth to
# Fireworks, a slot left on a Claude model would fail for lack of an
# Anthropic credential. WebSearch and WebFetch are Anthropic server-side
# tools the Fireworks endpoint rejects. ANTHROPIC_API_KEY, AUTH_TOKEN,
# and the cloud-provider switches are dropped so only the key helper
# authenticates. CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT
# keeps claude from hanging on the context-window lookup for model IDs
# it does not know.
#
# Not exec, so the EXIT trap can remove the temp dir. claude runs as a
# background child instead, with stdin passed through explicitly, and
# termination signals are forwarded to it: delegate.sh's timeout (a
# perl alarm on machines without coreutils) signals only this wrapper,
# and without forwarding claude would keep editing the worktree after
# the run was declared over.
env \
  -u ANTHROPIC_API_KEY \
  -u ANTHROPIC_AUTH_TOKEN \
  -u CLAUDE_CODE_USE_BEDROCK \
  -u CLAUDE_CODE_USE_VERTEX \
  -u CLAUDE_CODE_USE_FOUNDRY \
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
