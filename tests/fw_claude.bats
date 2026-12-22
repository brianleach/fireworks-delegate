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

# Take the delegate lock from another process and keep it for $1 seconds.
hold_lock() {
  lock_file="$TMPDIR/fw-nexus-$UID.lock"
  printf '4242\n' >"$lock_file"
  perl -e 'use Fcntl ":flock"; open(F, ">>", $ARGV[0]) or die; flock(F, LOCK_EX) or die; open(R, ">", $ARGV[2]); sleep $ARGV[1]' \
    "$lock_file" "$1" "$BATS_TEST_TMPDIR/lock-held" 3>&- &
  wait_for "$BATS_TEST_TMPDIR/lock-held"
}

# Wait up to 10 seconds for a path to exist.
wait_for() {
  local tries=0
  until [ -e "$1" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 100 ] || return 1
    sleep 0.1
  done
}

@test "a held lock makes the run wait, then proceeds once released" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  hold_lock 2
  local start=$SECONDS
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude ran"* ]]
  [ $((SECONDS - start)) -ge 1 ]
}

@test "a lock held past FW_NEXUS_LOCK_WAIT_SECS: exits nonzero naming the lock and its owner" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  hold_lock 4
  run env FW_NEXUS_LOCK_WAIT_SECS=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"timed out waiting for $lock_file, held by pid 4242"* ]]
  [[ "$output" != *"claude ran"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/nexus-call.txt" ]
}

@test "the lock is free while claude runs" {
  stub_claude '#!/usr/bin/env bash
[ "$2" = nested ] || FW_NEXUS_LOCK_WAIT_SECS=1 "$FW_CLAUDE" nested -p "hi"
echo "claude ran $2"'
  export FW_CLAUDE
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude ran nested"* ]]
}

@test "SIGKILL during nexus claude on: waiting runs take the lock over, one at a time" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  STUB_NEXUS_ON_SLEEP=3 "$FW_CLAUDE" "auto[1m]" -p "hi" 3>&- &
  local killed=$! i pids=""
  wait_for "$BATS_TEST_TMPDIR/nexus-busy"
  [ "$(cat "$TMPDIR/fw-nexus-$UID.lock")" = "$killed" ]
  for i in 1 2 3 4; do
    STUB_NEXUS_ON_SLEEP=0.3 "$FW_CLAUDE" "auto[1m]" -p "hi" >"$BATS_TEST_TMPDIR/out.$i" 2>&1 3>&- &
    pids="$pids $!"
  done
  kill -KILL "$killed"
  wait "$killed" || true
  # The killed run never reached off, so its own busy marker is stale.
  sleep 0.5
  rm -rf "$BATS_TEST_TMPDIR/nexus-busy"
  for i in $pids; do wait "$i"; done
  for i in 1 2 3 4; do grep -q "claude ran" "$BATS_TEST_TMPDIR/out.$i"; done
  [ ! -e "$BATS_TEST_TMPDIR/nexus-overlap" ]
}

@test "without flock on PATH the lock still excludes, through perl" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  local safe_bin="$BATS_TEST_TMPDIR/safe-bin" tool
  mkdir -p "$safe_bin"
  for tool in bash env jq sed grep perl mktemp mkdir rmdir rm mv cat sleep touch; do
    ln -s "$(command -v "$tool")" "$safe_bin/$tool"
  done
  hold_lock 4
  run env "PATH=$BATS_TEST_TMPDIR/bin:$safe_bin" FW_NEXUS_LOCK_WAIT_SECS=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"timed out waiting for"* ]]
  wait
  run env "PATH=$BATS_TEST_TMPDIR/bin:$safe_bin" "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude ran"* ]]
}

@test "credentials exported in the shell reach neither nexus nor claude" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"
env | grep -E "^(ANTHROPIC_(API_KEY|AUTH_TOKEN|PROFILE|FEDERATION_RULE_ID)|CLAUDE_CODE_(OAUTH_TOKEN|USE_[A-Z_]+))=" || true'
  local name
  for name in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN \
    CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
    CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS \
    CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD \
    ANTHROPIC_PROFILE ANTHROPIC_FEDERATION_RULE_ID; do
    run env "$name=leftover" "$FW_CLAUDE" "auto[1m]" -p "hi"
    echo "$name: $output"
    [ "$status" -eq 0 ]
    [ "$output" = "claude ran" ]
  done
  [ ! -e "$BATS_TEST_TMPDIR/claude.json" ]
  [ ! -e "$BATS_TEST_TMPDIR/nexus-off-saw-credentials" ]
}

@test "a raw Fireworks key in the temp settings: refuses with Nexus's reason, no key shown" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run env STUB_NEXUS_KEY_UNSTORED=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"raw Fireworks key"* ]]
  [[ "$output" == *"stub reason for fw_[redacted]"* ]]
  [[ "$output" != *"stub_raw_key"* ]]
  [[ "$output" != *"claude ran"* ]]
  [ ! -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
  [ -z "$(ls -d "$TMPDIR"/fw-nexus.* 2>/dev/null)" ]
}

@test "an OpenAI key saved in Nexus: refuses, says how to keep it out, no key shown" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run env STUB_NEXUS_OPENAI_KEY=sk-stub-openai "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenAI key"* ]]
  [[ "$output" == *"nexus auto --providers fireworks"* ]]
  [[ "$output" != *"stub-openai"* ]]
  [[ "$output" != *"claude ran"* ]]
  [ ! -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
}

@test "a signal during nexus claude on: unregisters, then removes the temp dir and frees the lock" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  local sig wrapper code
  for sig in TERM HUP ALRM; do
    rm -rf "$BATS_TEST_TMPDIR/nexus-busy"
    STUB_NEXUS_ON_SLEEP=1 "$FW_CLAUDE" "auto[1m]" -p "hi" >"$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    wrapper=$!
    wait_for "$BATS_TEST_TMPDIR/nexus-busy"
    [ -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
    kill -"$sig" "$wrapper"
    code=0
    wait "$wrapper" || code=$?
    [ "$code" -gt 128 ]
    [ ! -e "$BATS_TEST_TMPDIR/nexus-off-during-on" ]
    [ ! -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
    [ -z "$(ls -d "$TMPDIR"/fw-nexus.* 2>/dev/null)" ]
    run cat "$BATS_TEST_TMPDIR/out"
    [[ "$output" != *"claude ran"* ]]
  done
  run env FW_NEXUS_LOCK_WAIT_SECS=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
}

@test "more signals while nexus claude off runs in cleanup do not stop it" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  # Its own process group, so the second signal also reaches nexus itself.
  STUB_NEXUS_ON_SLEEP=1 STUB_NEXUS_OFF_SLEEP=1 perl -e 'setpgrp(0, 0); exec @ARGV' \
    "$FW_CLAUDE" "auto[1m]" -p "hi" >"$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
  local wrapper=$!
  wait_for "$BATS_TEST_TMPDIR/nexus-busy/on-running"
  kill -TERM "$wrapper"
  wait_for "$BATS_TEST_TMPDIR/nexus-off-started"
  kill -TERM -- "-$wrapper"
  wait "$wrapper" || true
  [ ! -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
  [ -z "$(ls -d "$TMPDIR"/fw-nexus.* 2>/dev/null)" ]
}

@test "nexus does not inherit the lock descriptor" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/nexus-has-lock-fd" ]
}

@test "settings from nexus that are not valid JSON: still unregisters before exiting" {
  stub_claude '#!/usr/bin/env bash
echo "claude ran"'
  run env STUB_NEXUS_BROKEN_JSON=1 "$FW_CLAUDE" "auto[1m]" -p "hi"
  [ "$status" -ne 0 ]
  [[ "$output" != *"claude ran"* ]]
  [[ "$output" != *"nexus claude off failed"* ]]
  [ -e "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
  [ ! -s "$BATS_TEST_TMPDIR/nexus-registered.txt" ]
}

@test "cloud provider switches in the shell or user settings do not reach the delegate" {
  # Like claude, which lets --settings outrank the user settings file, and
  # both outrank the environment.
  stub_claude '#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --settings ] && settings="$2"; shift; done
jq -rn --slurpfile user "$HOME/.claude/settings.json" --slurpfile delegate "$settings" "
  env + \$user[0].env + \$delegate[0].env | to_entries[]
  | select((.key | startswith(\"CLAUDE_CODE_USE_\")) and .value != \"\") | .key"
echo "claude ran"'
  mkdir -p "$BATS_TEST_TMPDIR/home/.claude"
  local name
  for name in BEDROCK VERTEX FOUNDRY MANTLE ANTHROPIC_AWS ANTHROPIC_GOOGLE_CLOUD; do
    name="CLAUDE_CODE_USE_$name"
    printf '{"env":{}}\n' >"$BATS_TEST_TMPDIR/home/.claude/settings.json"
    run env "HOME=$BATS_TEST_TMPDIR/home" "$name=1" "$FW_CLAUDE" "auto[1m]" -p "hi"
    echo "shell: $output"
    [ "$output" = "claude ran" ]
    printf '{"env":{"%s":"1"}}\n' "$name" >"$BATS_TEST_TMPDIR/home/.claude/settings.json"
    run env "HOME=$BATS_TEST_TMPDIR/home" "$FW_CLAUDE" "auto[1m]" -p "hi"
    echo "settings: $output"
    [ "$output" = "claude ran" ]
  done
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
