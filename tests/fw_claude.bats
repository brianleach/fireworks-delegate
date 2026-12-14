# Tests for scripts/fw-claude.sh. Fully offline: claude and nexus are
# stubs on PATH.

load helpers

setup() {
  REPO_ROOT="$(fw_repo_root)"
  FW_CLAUDE="${REPO_ROOT}/scripts/fw-claude.sh"
  cd "$BATS_TEST_TMPDIR"
}

# A claude stub that prints its argv, the settings file it was given, and
# whether that file still exists, so tests can inspect the scoped setup.
settings_echo_claude='#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in --settings) settings="$2" ;; esac
  printf "arg: %s\n" "$1"
  shift
done
printf "settings_path: %s\n" "$settings"
printf "settings: %s\n" "$(tr -d "\n" < "$settings")"
printf "api_key: %s\n" "${ANTHROPIC_API_KEY-unset}"
printf "auth_token: %s\n" "${ANTHROPIC_AUTH_TOKEN-unset}"
printf "model_window: %s\n" "${CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT:-}"
exit 0'

@test "no arguments: exits nonzero with usage" {
  run "$FW_CLAUDE"
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: fw-claude.sh"* ]]
}

@test "model with unexpected characters is rejected" {
  stub_claude
  run "$FW_CLAUDE" 'bad"model' -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unexpected characters"* ]]
}

@test "nexus missing from PATH: exits nonzero naming it" {
  stub_claude
  rm "${BATS_TEST_TMPDIR}/bin/nexus"
  run env "PATH=${BATS_TEST_TMPDIR}/bin:/usr/bin:/bin" "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nexus not found on PATH"* ]]
}

@test "nexus failure: exits nonzero, points at nexus login, redacts keys" {
  stub_nexus '#!/usr/bin/env bash
echo "No Fireworks API key found fw_secret123"
exit 1'
  stub_claude
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nexus login"* ]]
  [[ "$output" == *"fw_[redacted]"* ]]
  [[ "$output" != *"fw_secret123"* ]]
}

@test "nexus settings without a key helper: exits nonzero before running claude" {
  stub_nexus '#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --settings-path ] && out="$2"; shift; done
printf "%s\n" "{\"env\":{\"ANTHROPIC_BASE_URL\":\"https://stub.test/inference\"}}" > "$out"'
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"without a base URL or key helper"* ]]
  [[ "$output" != *"claude ran"* ]]
}

@test "asks nexus for a private settings file with the key helper, never global settings" {
  stub_claude "$settings_echo_claude"
  run "$FW_CLAUDE" "auto[1m]" -p "hello"
  [ "$status" -eq 0 ]
  local call
  call="$(cat "${BATS_TEST_TMPDIR}/nexus-call.txt")"
  [[ "$call" == *"argv: claude on "* ]]
  call="$(grep -A1 "argv: claude on " "${BATS_TEST_TMPDIR}/nexus-call.txt")"
  [[ "$call" == *"--settings-path "* ]]
  [[ "$call" == *"--data-dir "* ]]
  [[ "$call" != *".claude/settings.json"* ]]
  [[ "$call" == *"key_helper: always"* ]]
}

@test "unregisters from nexus with claude off on the same temp paths" {
  stub_claude "$settings_echo_claude"
  run "$FW_CLAUDE" "auto[1m]" -p "hello"
  [ "$status" -eq 0 ]
  local on_paths off_paths
  on_paths="$(sed -n 's/^argv: claude on .*\(--settings-path [^ ]* --data-dir [^ ]*\).*/\1/p' "${BATS_TEST_TMPDIR}/nexus-call.txt")"
  off_paths="$(sed -n 's/^argv: claude off \(.*\)/\1/p' "${BATS_TEST_TMPDIR}/nexus-call.txt")"
  [ -n "$on_paths" ]
  [ "$on_paths" = "$off_paths" ]
}

@test "nexus claude off failure: exits nonzero before running claude" {
  stub_nexus '#!/usr/bin/env bash
if [ "$2" = off ]; then echo "off broke"; exit 1; fi
while [ $# -gt 0 ]; do [ "$1" = --settings-path ] && out="$2"; shift; done
printf "%s\n" "{\"env\":{\"ANTHROPIC_BASE_URL\":\"https://s.test\"},\"apiKeyHelper\":\"h\"}" > "$out"'
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"nexus claude off failed"* ]]
  [[ "$output" != *"claude ran"* ]]
}

@test "a held lock makes the run wait, then proceeds once released" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  mkdir -p "$TMPDIR/fw-nexus.lock"
  ( sleep 2; rmdir "$TMPDIR/fw-nexus.lock" ) &
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude ran"* ]]
  [ ! -e "$TMPDIR/fw-nexus.lock" ]
}

@test "a lock held past FW_NEXUS_LOCK_WAIT_SECS: exits nonzero naming the lock" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  mkdir -p "$TMPDIR/fw-nexus.lock"
  run env FW_NEXUS_LOCK_WAIT_SECS=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"timed out waiting for"*"fw-nexus.lock"* ]]
  [[ "$output" != *"claude ran"* ]]
  [ -d "$TMPDIR/fw-nexus.lock" ]
}

@test "runs claude on the trimmed Nexus settings with every model slot pinned" {
  stub_claude "$settings_echo_claude"
  run env ANTHROPIC_API_KEY=leftover ANTHROPIC_AUTH_TOKEN=leftover \
    "$FW_CLAUDE" "auto[1m]" -p "hello"
  [ "$status" -eq 0 ]
  [[ "$output" == *"arg: --model"*"arg: auto[1m]"* ]]
  [[ "$output" == *"arg: --disallowedTools"*"arg: WebSearch,WebFetch"* ]]
  [[ "$output" == *"arg: -p"*"arg: hello"* ]]
  local settings
  settings="$(printf '%s\n' "$output" | sed -n 's/^settings: //p')"
  [ "$(jq -r .apiKeyHelper <<<"$settings")" = "stub-key-helper" ]
  [ "$(jq -r .env.ANTHROPIC_BASE_URL <<<"$settings")" = "https://stub.test/inference" ]
  [ "$(jq -r .env.ANTHROPIC_DEFAULT_HAIKU_MODEL <<<"$settings")" = "auto[1m]" ]
  [ "$(jq -r .env.CLAUDE_CODE_SUBAGENT_MODEL <<<"$settings")" = "auto[1m]" ]
  [ "$(jq -r '.env | has("CLAUDE_CODE_PLUGIN_DIRS")' <<<"$settings")" = "false" ]
  [ "$(jq -r 'has("statusLine") or has("modelPicker") or has("hooks")' <<<"$settings")" = "false" ]
  [[ "$output" == *"api_key: unset"* ]]
  [[ "$output" == *"auth_token: unset"* ]]
  [[ "$output" == *"model_window: 1"* ]]
}

@test "removes the temp settings dir after claude exits, keeping its status" {
  stub_claude '#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --settings ] && echo "settings_path: $2"; shift; done
exit 3'
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 3 ]
  local path
  path="$(printf '%s\n' "$output" | sed -n 's/^settings_path: //p')"
  [ -n "$path" ]
  [ ! -e "$path" ]
}

@test "a signal to the wrapper stops claude instead of orphaning it" {
  stub_claude '#!/usr/bin/env bash
sleep 3
touch "${BATS_TEST_TMPDIR}/claude-kept-running"'
  "$FW_CLAUDE" "auto[1m]" -p "hi" &
  local wrapper=$!
  sleep 1
  kill -ALRM "$wrapper"
  wait "$wrapper" || true
  sleep 3
  [ ! -e "${BATS_TEST_TMPDIR}/claude-kept-running" ]
}

@test "stdin reaches claude" {
  stub_claude '#!/usr/bin/env bash
printf "stdin: %s\n" "$(cat)"'
  run bash -c 'printf "piped prompt" | "$1" "auto[1m]" -p' _ "$FW_CLAUDE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"stdin: piped prompt"* ]]
}

@test "FW_BASE_URL is passed to nexus as --base-url" {
  stub_claude "$settings_echo_claude"
  run env FW_BASE_URL=https://us.api.fireworks.ai/inference "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  grep -q -- "--base-url https://us.api.fireworks.ai/inference" "${BATS_TEST_TMPDIR}/nexus-call.txt"
}
