# fireworks-delegate

A Claude Code skill that lets Claude plan work and delegate implementation
tasks to OSS models on Fireworks AI via headless Claude Code sessions
(claude -p on the user's Fireworks Nexus account), instead of spawning
Claude subagents.

## Repo layout

- `SKILL.md` - the skill definition Claude Code loads (this repo is symlinked
  into `~/.claude/skills/fireworks-delegate`)
- `scripts/` - helper scripts invoked by the skill
  - `check-env.sh` - preflight: claude, nexus, and jq installed, Nexus
    signed in with an unexpired key, smoke test
  - `fw-claude.sh` - shared wrapper that has Nexus write a throwaway
    settings file and runs claude on it, scoped to one invocation
  - `delegate.sh` - run a task spec in an isolated git worktree via a
    headless claude -p session
  - `collect.sh` - review, merge, or reject a finished worktree
- `install.sh` - idempotently symlinks this repo into `~/.claude/skills/`
- `README.md` - install and usage docs

## Conventions

- Bash scripts use `set -euo pipefail` and must be shellcheck clean.
- No em dashes anywhere in generated docs. Use hyphens, commas, or colons.
- Never write API keys or absolute home paths into committed files. Use
  `$HOME` and relative paths.
- Runtime state lives under `.fw-worktrees/` (worktrees plus logs) and
  `.fw-tasks/` (task specs). Both are gitignored and must stay that way.
- Default model is Nexus Auto: `auto[1m]`. A Nexus plan includes only the
  router for open models, so other Fireworks IDs (e.g.
  `accounts/fireworks/routers/kimi-k3-us`) return 403.
- Delegate runs reach Fireworks only through the per-invocation settings
  file and environment that `fw-claude.sh` builds. Never run
  `nexus claude on` against real config or otherwise flip the user's
  global Claude Code configuration: it breaks their other sessions.
  `nexus claude on` is only ever called with `--settings-path` and
  `--data-dir` pointed at a temp dir, followed by `nexus claude off` on
  the same paths, under a lock, so `~/.nexus/config.json` keeps no enabled
  claude entry or temp path from a run (the first run on a config without
  a claude entry adds a disabled one). Every exit path after `on` starts
  must run `off`; only SIGKILL can skip it.
- The only credential is the user's Nexus key, read from the Nexus key
  store through `apiKeyHelper`. Never put it on argv, in a file, or in a
  log. Run every `nexus claude` call through `run_nexus`: with another
  Claude credential in the environment, Nexus writes the raw key instead.
  Delegates use API-key auth, never the claude.ai login, so Nexus Auto
  stays on Fireworks open models.
- Delegate sessions use `--permission-mode acceptEdits --allowedTools Bash`,
  never `--dangerously-skip-permissions`.
- AGENTS.md is a symlink to this file. Edit CLAUDE.md only.
