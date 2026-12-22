# Tests for scripts/check-env.sh. Offline failure paths only: claude is
# never on PATH, so the smoke test is always skipped and no network call
# is made. nexus is a stub when present.

load helpers

setup() {
  REPO_ROOT="$(fw_repo_root)"
  CHECK_ENV="${REPO_ROOT}/scripts/check-env.sh"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "$FAKE_HOME"
  # A PATH with only the tools check-env needs, plus whatever stubs a test
  # puts in bin/. No claude, so the smoke test never runs.
  SAFE_BIN="${BATS_TEST_TMPDIR}/safe-bin"
  mkdir -p "$SAFE_BIN" "${BATS_TEST_TMPDIR}/bin"
  local tool
  for tool in bash env dirname grep jq cat tr tail; do
    ln -sf "$(command -v "$tool")" "$SAFE_BIN/$tool"
  done
  OFFLINE_PATH="${BATS_TEST_TMPDIR}/bin:$SAFE_BIN"
}

run_check_env() {
  run env "PATH=$OFFLINE_PATH" "HOME=$FAKE_HOME" "$CHECK_ENV"
}

@test "PATH without claude: exits nonzero with an install hint and NOT READY" {
  stub_nexus
  run_check_env
  [ "$status" -ne 0 ]
  [[ "$output" == *"claude CLI not found"* ]]
  [[ "$output" == *"npm install -g @anthropic-ai/claude-code"* ]]
  [[ "$output" == *"NOT READY"* ]]
}

@test "PATH without nexus: reports the Nexus CLI fix" {
  run_check_env
  [ "$status" -ne 0 ]
  [[ "$output" == *"nexus CLI not found"* ]]
}

@test "PATH without jq: reports the jq fix" {
  stub_nexus
  rm "$SAFE_BIN/jq"
  run_check_env
  [ "$status" -ne 0 ]
  [[ "$output" == *"jq not found on PATH"* ]]
}

@test "signed in to Nexus: names the account" {
  stub_nexus
  run_check_env
  [[ "$output" == *"signed in to Nexus as account acct-stub"* ]]
}

@test "not signed in to Nexus: fails with nexus login" {
  stub_nexus '#!/usr/bin/env bash
echo "{\"auth\":{\"signedIn\":false}}"'
  run_check_env
  [ "$status" -ne 0 ]
  [[ "$output" == *"not signed in to Nexus"* ]]
  [[ "$output" == *"run: nexus login"* ]]
}

@test "expired Nexus key: fails with nexus login" {
  stub_nexus '#!/usr/bin/env bash
echo "{\"auth\":{\"signedIn\":true,\"accountId\":\"a\"},\"keyExpiresAt\":\"2001-01-01T00:00:00.000Z\"}"'
  run_check_env
  [ "$status" -ne 0 ]
  [[ "$output" == *"Nexus key has expired"* ]]
}

@test "Nexus key expiring within two days: warns" {
  local soon
  soon="$(jq -nr '(now + 3600) | todate')"
  stub_nexus "#!/usr/bin/env bash
echo '{\"auth\":{\"signedIn\":true,\"accountId\":\"a\"},\"keyExpiresAt\":\"${soon}\"}'"
  run_check_env
  [[ "$output" == *"Nexus key expires in 0 hour(s)"* ]]
}

@test "Nexus switched on globally: warns to run nexus claude off" {
  stub_nexus
  mkdir -p "${FAKE_HOME}/.claude"
  printf '{"env":{"ANTHROPIC_BASE_URL":"https://api.fireworks.ai/inference"}}\n' >"${FAKE_HOME}/.claude/settings.json"
  run_check_env
  [[ "$output" == *"override found in"* ]]
  [[ "$output" == *"nexus claude off"* ]]
}
