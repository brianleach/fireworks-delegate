# fireworks-delegate

A Claude Code skill that lets Claude act as a pure orchestrator: it plans
and decomposes work, then delegates implementation tasks to OSS models on
Fireworks AI through your [Nexus](https://docs.fireworks.ai/fireworks-nexus/overview)
account, instead of spawning Claude subagents. Each delegated task runs
in a headless Claude Code session (`claude -p`) pointed at Fireworks'
Anthropic-compatible endpoint, inside an isolated git worktree. Claude reviews the diff and merges or
rejects it.

The point: implementation tokens are billed to your Fireworks Nexus
account (default model is Nexus Auto, `auto[1m]`, which picks an open
model per turn; a Nexus plan does not include pinning a single Fireworks
model), while your Anthropic subscription only pays for planning
and review. No second harness to install: the delegate is the same
`claude` CLI you already run, and it picks up the target repo's
CLAUDE.md, hooks, and skills natively.

## How it works

1. Claude runs `scripts/check-env.sh` to verify the toolchain.
2. Claude writes self-contained task specs to `.fw-tasks/`.
3. `scripts/delegate.sh <spec>` creates a git worktree under
   `.fw-worktrees/<name>`, runs `claude -p` there with the spec as the
   prompt, captures the session transcript to `.fw-worktrees/<name>.log`,
   and prints a diff stat. With `--pr` it also pushes the branch and opens
   a draft GitHub PR whose body carries the task spec and the log tail.
4. Claude reviews the diff and either merges it with
   `scripts/collect.sh <name> --merge`, sends the task back for one
   revision, or takes it over. Claude posts its review to the PR and only
   auto-merges small, low-risk diffs; larger diffs wait for the human to
   decide on the PR.

Independent tasks run in parallel worktrees.

The Nexus connection is scoped to each delegate run, and Nexus is never
switched on globally. `nexus claude on` normally rewrites
`~/.claude/settings.json`, which reroutes every Claude Code session on
the machine. Instead, `scripts/fw-claude.sh` runs it with
`--settings-path` and `--data-dir` pointed at a private temp
directory, keeps only the connection (Fireworks base URL and the Nexus
key helper), unregisters it again with `nexus claude off` on the same
paths (Nexus records every settings path it writes in
`~/.nexus/config.json`), and hands the copy to the delegate with `claude
--settings`. That short step runs under a lock so parallel delegates do
not race on the Nexus config; it is a kernel lock, so a killed delegate
never leaves it held. The temp directory is removed when the
run ends. Your
interactive sessions and global settings are never touched, so there is
nothing to switch back afterwards.

The delegate authenticates with the key from the Nexus key store (the OS
keychain, or Nexus's encrypted file where no keychain is available),
fetched through `apiKeyHelper`, so the scripts never write it to disk or
put it in a process list. If Nexus writes a raw key into the temp
settings anyway, the settings are deleted and the run is refused. The
same goes for an OpenAI key saved with `nexus auto`, which Nexus always
writes there: `nexus auto --providers fireworks` keeps it out. Provider
settings of your own (Bedrock, Vertex, Foundry, or an Anthropic proxy set
with `ANTHROPIC_BASE_URL`), exported or in `~/.claude/settings.json`, are
overridden for delegates, which go to Fireworks. The key helper
also forces API-key auth over your claude.ai login: Nexus Auto stays on
Fireworks open models, which Nexus documents as zero data retention, and
never bills turns to your Claude subscription.

Delegate sessions run with edits auto-accepted and the Bash tool
pre-approved (they must run your test suite), not with a blanket
permission bypass: deny rules from your Claude Code settings still apply.
In the rare case a delegate does hit a denial (a configured deny rule
firing, or a write outside its worktree), `delegate.sh` prints a warning
next to the diff stat and the full denial text is in the transcript log.
Two trade-offs of the Fireworks endpoint to know about: Anthropic's
server-side WebSearch and WebFetch tools are unavailable (the scripts
disallow them), and prompt caching should not be counted on: a live run
has reported cache reads, but how much of a run is cached has not been
measured.

## Install

1. Make sure the `claude` CLI is installed (it is, if you're reading this
   as a Claude Code user; otherwise see
   https://code.claude.com/docs/en/setup).

2. Install the [Nexus CLI](https://docs.fireworks.ai/nexus/cli) and sign
   in to your Nexus account:

   ```sh
   nexus login
   ```

   That is all: do not run `nexus claude on`. The skill scopes Nexus to
   each delegate run and leaves your global Claude Code settings alone.
   Browser sign-in keys expire after 7 days; `check-env.sh` warns two
   days ahead, and `nexus login` renews the key. The scripts also need
   `jq` on PATH.

3. Clone this repo anywhere and symlink it into your Claude Code skills:

   ```sh
   git clone https://github.com/brianleach/fireworks-delegate.git
   cd fireworks-delegate
   ./install.sh
   ```

4. Verify:

   ```sh
   ./scripts/check-env.sh
   ```

## Usage

In any Claude Code session, trigger the skill with phrases like:

- "delegate to fireworks: add pagination to the orders list"
- "delegate this to nexus"
- "delegate this to oss models"

Claude then plans, writes task specs, and drives the scripts. You can also
run the scripts by hand:

```sh
# delegate a task spec
scripts/delegate.sh .fw-tasks/01-add-pagination.md

# use another model ID (it must be one your Fireworks plan includes; a
# Nexus plan includes the Nexus router, so other Fireworks IDs return 403)
scripts/delegate.sh .fw-tasks/01-add-pagination.md --model <model-id>

# delegate and open a draft GitHub PR for review: the branch is pushed
# and the PR body carries the task spec and the log tail
scripts/delegate.sh .fw-tasks/01-add-pagination.md --pr

# review, then merge or discard
scripts/collect.sh 01-add-pagination           # show diff
scripts/collect.sh 01-add-pagination --merge   # accept
scripts/collect.sh 01-add-pagination --reject  # discard

# state the base branch explicitly when the recorded one is missing
# or wrong
scripts/collect.sh 01-add-pagination --base main
```

When a PR exists, `collect.sh` keeps it in sync: `--merge` pushes the
base branch to origin (when the repo has one) so the PR flips to merged,
and `--reject` closes the PR.

Environment knobs:

- `FW_DELEGATE_TIMEOUT_SECS`: per-task wall clock limit (default 1800)
- `FW_SMOKE_TIMEOUT_SECS`: check-env smoke test limit (default 120)
- `FW_NEXUS_LOCK_WAIT_SECS`: how long a delegate waits for another one
  to finish its Nexus setup step (default 60)
- `FW_BASE_URL`: override the Fireworks endpoint (passed to Nexus as
  `--base-url`; Nexus picks the endpoint for your account otherwise)

## Cost note

Delegated implementation is billed to your Nexus account at Fireworks
rates, through Nexus Auto. Only Claude's
planning and review turns consume your Anthropic plan. Check current
rates at https://fireworks.ai/pricing before running large batches.

## Related projects

- [phi-delegate](https://github.com/brianleach/phi-delegate): a sibling
  skill with the same headless delegate shape, which isolates work that
  may touch PHI in a separately authenticated session.

## License

MIT
