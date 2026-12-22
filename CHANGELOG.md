# Changelog

All notable changes to this project are documented in this file. The
format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- Delegates run on the user's Fireworks Nexus account. The default model
  is Nexus Auto (`auto[1m]`). A Nexus plan includes only the router, so
  pinning another Fireworks ID with `--model` returns 403.
  `fw-claude.sh` has `nexus claude on` write a throwaway settings file
  (`--settings-path` and `--data-dir` in a temp dir), keeps only the base
  URL and key helper, unregisters with `nexus claude off` on the same
  paths under a lock, and passes the copy with `claude --settings`, so
  Nexus is never switched on globally and other Claude Code sessions are
  unaffected. `~/.nexus/config.json` keeps no enabled claude entry or temp
  path from a run, though the first run on a config without a claude
  entry adds a disabled one. The key comes from the Nexus key store
  through its key helper, with other Claude credentials in the
  environment hidden from Nexus, and a run is refused if the temp
  settings hold a raw key (including an OpenAI key saved with
  `nexus auto`).
- The Nexus setup step unregisters on errors and signals too, and its lock
  is released by the kernel when its owner dies.
- `fw-claude.sh` forwards TERM, INT, HUP, and ALRM to claude, so a
  delegate timeout stops the session instead of orphaning it.
- `check-env.sh` checks for the nexus CLI, jq, a signed-in Nexus account,
  and the key's expiry, and warns when Nexus looks switched on globally.
  The direct curl endpoint check is gone: the smoke test covers it.
- Docs and preflight warnings refer to the Nexus CLI, Fireworks' new name
  for FireConnect. The default model is an `accounts/fireworks/routers/`
  ID, not a `firerouter/*` ID, so the November 10 retirement of
  `firerouter/*` does not affect delegate runs.

### Removed

- `FIREWORKS_API_KEY`, the `.env` file, and `scripts/load-env.sh`. The
  Nexus key store is the only credential source. `FW_BASE_URL` still
  works as an environment variable and is passed to Nexus as
  `--base-url`.

## [0.3.0] - 2026-08-24

### Added

- Optional `.env` at the skill repo root (gitignored) for
  `FIREWORKS_API_KEY` and `FW_BASE_URL`, loaded by the new
  `scripts/load-env.sh` helper; environment variables always win.
- delegate.sh scans the transcript after each run and prints a warning
  when the delegate hit any permission denials, so a blocked action is
  visible next to the diff stat instead of hiding in the log.

### Changed

- Delegation now runs on headless Claude Code sessions instead of
  OpenCode: `delegate.sh` invokes `claude -p` pointed at Fireworks'
  Anthropic compatibility endpoint (`api.fireworks.ai/inference`),
  scoped per invocation through the new `scripts/fw-claude.sh` wrapper.
  The orchestrator session stays on Anthropic; global Claude Code
  settings are never modified. Delegate sessions run with
  `--permission-mode acceptEdits` and the Bash tool pre-approved (no
  `--dangerously-skip-permissions`), so configured deny rules still
  apply.
- Default model ID drops the OpenCode provider prefix:
  `accounts/fireworks/routers/kimi-k3-us`. A legacy `fireworks-ai/`
  prefix on `--model` is accepted and stripped.
- Delegate logs are now the session transcript in stream-json format
  (one JSON event per line, including every tool call and its output).
  The PR body log tail truncates long lines to stay under GitHub's
  size limit.
- `check-env.sh` now verifies the claude CLI, the `FIREWORKS_API_KEY`
  environment variable, and the compatibility endpoint via curl before
  smoke-testing through the same wrapper delegate.sh uses; it also
  warns about conflicting `ANTHROPIC_*` env entries in Claude Code
  settings files (as left by `fireconnect claude on`).

### Removed

- The OpenCode dependency, its auth-store detection, and the OpenCode
  gitignore entries.

## [0.2.1] - 2026-08-11

### Fixed

- PR bodies redact the embedded log tail: `$HOME` becomes `~` and
  secret-shaped lines (API keys, bearer tokens, `*_KEY=` style
  assignments) are replaced with `[redacted]`. The on-disk log stays
  complete.
- `collect.sh --merge` survives a rejected base-branch push (branch
  protection): it warns with recovery steps, keeps the remote branch so
  an open PR stays intact, and still cleans up locally.
- Task specs reach the model as a `.fw-task.md` file in the worktree
  instead of one giant argv string, avoiding ARG_MAX limits and letting
  the model re-read the spec mid-run. The file is removed before
  auto-commit and can never land on the branch.

### Changed

- Script header comments no longer duplicate usage(); `--help` is the
  single source of truth.

## [0.2.0] - 2026-08-11

### Added

- `--pr` flag on delegate.sh: pushes the branch and opens a draft PR
  with the task spec and log tail as the body; degrades gracefully
  without an origin remote or gh.
- `--base <branch>` flag on collect.sh to state the base branch when
  the recorded one is missing or wrong.
- SKILL.md: PR-based review protocol and a human approval rule; Claude
  auto-merges only small, low-risk diffs.
- collect.sh keeps PR state in sync: merge pushes the base branch and
  deletes the remote branch, reject closes the PR.

### Changed

- delegate.log moved from inside the worktree to
  `.fw-worktrees/<name>.log`; logs are kept after merge or reject.
- usage() output of both scripts is now proper help text.

### Fixed

- collect.sh no longer falls back to the current branch when the base
  record is missing; missing or deleted base branches are hard errors.
- Names are sanitized and validated as git refs in both scripts,
  rejecting traversal-shaped and git-invalid names.
- Task specs starting with a hyphen are no longer parsed as opencode
  flags.
- check-env.sh provider check is time-bounded and immune to pipefail
  SIGPIPE false failures.
- Recovery path when a branch exists but its worktree directory is
  gone (`collect.sh <name> --reject`).

## [0.1.0] - 2026-08-11

Initial release.

### Added

- `SKILL.md`: the orchestration protocol Claude Code follows, covering
  preflight, task spec authoring, complexity routing between Kimi and
  Claude, parallel delegation, mandatory diff review with one revision
  round, and per-task commits.
- `scripts/check-env.sh`: preflight verifying the OpenCode CLI, a
  Fireworks API key (env var or OpenCode auth store), provider
  resolution, and a live smoke test against the default Kimi K3 US
  router, with actionable fix instructions on failure.
- `scripts/delegate.sh`: runs a task spec in an isolated git worktree
  under `.fw-worktrees/<name>` via `opencode run`, with model override,
  configurable timeout, full logging to `delegate.log`, and auto-commit
  of the delegated work. Parallel-safe across worktrees.
- `scripts/collect.sh`: reviews a finished worktree's diff and merges
  (`--merge`) or discards (`--reject`) it.
- `install.sh`: idempotent symlink install into `~/.claude/skills/`.
- Offline bats test suite (18 tests) covering the scripts' argument
  handling, happy paths, failure paths, and cleanup, using a stubbed
  `opencode` binary and fixture git repos.
- GitHub Actions CI running shellcheck and the bats suite on Ubuntu and
  macOS.
- README with FireConnect-first setup instructions and a cost note on
  Fireworks serverless pricing.

[0.3.0]: https://github.com/brianleach/fireworks-delegate/compare/v0.2.1...2669654417a480483b4410e8088383675e6ded5b
[0.2.1]: https://github.com/brianleach/fireworks-delegate/releases/tag/v0.2.1
[0.2.0]: https://github.com/brianleach/fireworks-delegate/releases/tag/v0.2.0
[0.1.0]: https://github.com/brianleach/fireworks-delegate/releases/tag/v0.1.0
