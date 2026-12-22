# Shared helpers for the fireworks-delegate bats suite.
# Load from a .bats file with: load helpers

# Print the absolute path of the repo under test (the parent of tests/).
fw_repo_root() {
  cd "${BATS_TEST_DIRNAME}/.." && pwd
}

# Create an isolated fixture git repo at ${BATS_TEST_TMPDIR}/repo with one
# commit on branch main, then make it the working directory.
setup_fixture_repo() {
  local repo="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "$repo"
  git init -q -b main "$repo"
  git -C "$repo" config user.email "bats@example.invalid"
  git -C "$repo" config user.name "Bats Test"
  printf 'fixture seed\n' >"${repo}/seed.txt"
  git -C "$repo" add seed.txt
  git -C "$repo" commit -q -m "seed commit"
  cd "$repo" || return 1
}

# Write a fake task spec to ${BATS_TEST_TMPDIR}/task.md and print its path.
write_task_spec() {
  local spec="${BATS_TEST_TMPDIR}/task.md"
  printf 'do an offline task\n' >"$spec"
  printf '%s\n' "$spec"
}

# Create a bare origin repo at ${BATS_TEST_TMPDIR}/origin.git, wire it into
# the fixture repo as the origin remote, and push the initial main with -u.
# Prints the bare repo path. Offline: the remote is a plain local directory.
setup_origin_remote() {
  local origin="${BATS_TEST_TMPDIR}/origin.git"
  git init -q --bare -b main "$origin"
  git remote add origin "$origin"
  git push -q -u origin main
  printf '%s\n' "$origin"
}

# Install a stub nexus CLI at ${BATS_TEST_TMPDIR}/bin/nexus and prepend that
# directory to PATH. `nexus claude on` behaves like Nexus CLI 0.12.8:
# - With NEXUS_CLAUDE_KEY_HELPER=always it writes an apiKeyHelper and blank
#   credential guards. If its environment holds another Claude credential
#   it ignores that and writes the raw Fireworks key as a custom header,
#   and an ANTHROPIC_API_KEY is also recorded in ~/.claude.json (here
#   ${BATS_TEST_TMPDIR}/claude.json, so no test can touch the real one).
# - An OpenAI key saved with `nexus auto` (here STUB_NEXUS_OPENAI_KEY) is
#   written as a custom header either way.
# - `on` registers its --settings-path until `off` is called with it
#   (here in ${BATS_TEST_TMPDIR}/nexus-registered.txt). `off` fails and
#   leaves the entry when the settings file is not valid JSON.
# STUB_NEXUS_ON_SLEEP makes `on` pause after registering,
# STUB_NEXUS_OFF_SLEEP makes `off` pause before unregistering, and
# STUB_NEXUS_BROKEN_JSON makes `on` write a settings file that is cut off. Two overlapping
# on/off steps create ${BATS_TEST_TMPDIR}/nexus-overlap. Every call appends
# its argv and NEXUS_CLAUDE_KEY_HELPER to ${BATS_TEST_TMPDIR}/nexus-call.txt.
# `nexus status --json` prints a signed-in account whose key expires in
# 2099. Pass a full replacement script as $1 to override the behavior.
stub_nexus() {
  local bin_dir="${BATS_TEST_TMPDIR}/bin"
  local body="${1:-}"
  mkdir -p "$bin_dir"
  if [ -z "$body" ]; then
    # shellcheck disable=SC2016 # expands when the stub runs, not here
    body='#!/usr/bin/env bash
if [ "$1" = status ]; then
  printf "%s\n" "{\"auth\":{\"signedIn\":true,\"accountId\":\"acct-stub\"},\"keyExpiresAt\":\"2099-01-01T00:00:00.000Z\"}"
  exit 0
fi
printf "argv: %s\nkey_helper: %s\n" "$*" "${NEXUS_CLAUDE_KEY_HELPER:-}" >> "${BATS_TEST_TMPDIR}/nexus-call.txt"
action="$2"
while [ $# -gt 0 ]; do
  [ "$1" = --settings-path ] && out="$2"
  shift
done
registered="${BATS_TEST_TMPDIR}/nexus-registered.txt"
busy="${BATS_TEST_TMPDIR}/nexus-busy"
# Set when on or off can use the lock descriptor of fw-claude.sh.
if { true >&9; } 2>/dev/null; then touch "${BATS_TEST_TMPDIR}/nexus-has-lock-fd"; fi
other_auth="${ANTHROPIC_API_KEY:-}${ANTHROPIC_AUTH_TOKEN:-}${CLAUDE_CODE_OAUTH_TOKEN:-}${CLAUDE_CODE_USE_BEDROCK:-}${CLAUDE_CODE_USE_VERTEX:-}${CLAUDE_CODE_USE_FOUNDRY:-}${ANTHROPIC_PROFILE:-}${ANTHROPIC_FEDERATION_RULE_ID:-}"
if [ "$action" = off ]; then
  [ -z "$other_auth" ] || touch "${BATS_TEST_TMPDIR}/nexus-off-saw-credentials"
  if [ -e "$busy/on-running" ]; then touch "${BATS_TEST_TMPDIR}/nexus-off-during-on"; fi
  touch "${BATS_TEST_TMPDIR}/nexus-off-started"
  sleep "${STUB_NEXUS_OFF_SLEEP:-0}"
  if ! jq -e . "$out" >/dev/null 2>&1; then
    echo "$out is not valid JSON"
    exit 1
  fi
  if [ -f "$registered" ]; then
    grep -vxF "$out" "$registered" > "$registered.new"
    mv "$registered.new" "$registered"
  fi
  rm -rf "$busy"
  exit 0
fi
mkdir "$busy" 2>/dev/null || touch "${BATS_TEST_TMPDIR}/nexus-overlap"
touch "$busy/on-running"
printf "%s\n" "$out" >> "$registered"
sleep "${STUB_NEXUS_ON_SLEEP:-0}"
rm -f "$busy/on-running"
if [ -n "${STUB_NEXUS_BROKEN_JSON:-}" ]; then
  echo "{broken" > "$out"
  exit 0
fi
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  printf "approved\n" > "${BATS_TEST_TMPDIR}/claude.json"
fi
headers="X-Title: Claude Code"
[ -z "${STUB_NEXUS_OPENAI_KEY:-}" ] || headers="$headers\\nx-openai-api-key: $STUB_NEXUS_OPENAI_KEY"
auth="\"apiKeyHelper\":\"stub-key-helper\","
guards="\"ANTHROPIC_API_KEY\":\"\",\"ANTHROPIC_AUTH_TOKEN\":\"\","
if [ -n "$other_auth" ] || [ "${NEXUS_CLAUDE_KEY_HELPER:-}" != always ] || [ -n "${STUB_NEXUS_KEY_UNSTORED:-}" ]; then
  headers="X-Fireworks-Api-Key: fw_stub_raw_key\\n$headers"
  auth=""
  guards=""
  echo "Kept the Fireworks key in Claude Code settings.json: stub reason for fw_stub_raw_key"
fi
cat > "$out" <<JSON
{"env":{${guards}"ANTHROPIC_BASE_URL":"https://stub.test/inference","ANTHROPIC_CUSTOM_HEADERS":"$headers","CLAUDE_CODE_PLUGIN_DIRS":"/stub/plugin"},
 ${auth}"statusLine":{"type":"command","command":"stub"},
 "modelPicker":{"options":[]},"hooks":{"UserPromptSubmit":[]}}
JSON'
  fi
  printf '%s\n' "$body" >"${bin_dir}/nexus"
  chmod +x "${bin_dir}/nexus"
  export PATH="${bin_dir}:${PATH}"
  # fw-claude.sh keeps its temp settings and lock under TMPDIR; a private
  # one keeps tests from sharing a lock with each other or a real run.
  export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
  mkdir -p "$TMPDIR"
}

# Install a stub claude CLI at ${BATS_TEST_TMPDIR}/bin/claude and prepend
# that directory to PATH, plus the default stub nexus (see stub_nexus) so
# fw-claude.sh can build its settings offline. The default stub creates KIMI_WAS_HERE.txt in
# the current directory, echoes a fake transcript line, and exits 0. Pass a
# full replacement script (including the shebang line) as $1 to override
# the behavior, for example a stub that exits nonzero or sleeps.
stub_claude() {
  local bin_dir="${BATS_TEST_TMPDIR}/bin"
  local body="${1:-}"
  mkdir -p "$bin_dir"
  if [ -z "$body" ]; then
    body='#!/usr/bin/env bash
printf "KIMI WAS HERE\n" > KIMI_WAS_HERE.txt
printf "fake transcript line from stub claude\n"
exit 0'
  fi
  printf '%s\n' "$body" >"${bin_dir}/claude"
  chmod +x "${bin_dir}/claude"
  export PATH="${bin_dir}:${PATH}"
  [ -x "${bin_dir}/nexus" ] || stub_nexus
}
