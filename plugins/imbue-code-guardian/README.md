# imbue-code-guardian

Automated code review enforcement for Claude Code and Codex. When enabled, a Stop hook runs a full pipeline: commit enforcement, branch syncing, PR/CI checks, and review gates (autofix, architecture, conversation).

**The hook is off by default.** Enable it after installing.

## Install

Claude transcript discovery requires Bash 4 or newer. On macOS, put an installed
modern Bash ahead of `/bin` on `PATH`; the system `/bin/bash` 3.2 is too old.

```
claude plugin marketplace add imbue-ai/code-guardian && claude plugin install imbue-code-guardian@imbue-code-guardian
```

### Codex

Requires a Codex version with plugin Stop hooks (tested with 0.154.0), plus
`bash`, `git`, `jq`, and `python3`. CI checks also need an authenticated `gh`.
Claude Code is not required for Codex installation or reviews.

```sh
codex plugin marketplace add imbue-ai/code-guardian
codex plugin add imbue-code-guardian@imbue-code-guardian
```

Review and trust the installed hook using `/hooks` in the Codex CLI. Installation
alone does not authorize hooks: Codex skips new or changed hook definitions until
trusted. Start a new session to load the installed skills and hooks. This also
applies when Codex is launched through Paseo.

Use `$imbue-code-guardian:reviewer-enable`, `$imbue-code-guardian:autofix`, `$imbue-code-guardian:verify-architecture`, and
`$imbue-code-guardian:verify-conversation` in Codex. The shared skills explain native tool and subagent
usage; review procedures and `.reviewer/` markers are shared with Claude Code.

For local development, replace the marketplace source above with this checkout's
absolute path. To test an unmerged branch, use
`codex plugin marketplace add imbue-ai/code-guardian --ref <branch>`.

See [Codex hooks](https://learn.chatgpt.com/docs/hooks) for the trust requirements.

## Enabling the stop hook

After installing, enable enforcement:

```
/imbue-code-guardian:reviewer-enable
```

The argument is an optional shell expression controlling when enforcement fires. For example, to only enforce when a specific env var is set:

```
/imbue-code-guardian:reviewer-enable test -n "${MY_AGENT_ENV_VAR:-}"
```

To enable only under mngr, Sculptor, or Paseo, set `stop_hook.enabled_when` in
`.reviewer/settings.json` to:

```json
"test -n \"${MNGR_AGENT_STATE_DIR:-}\" || test -n \"${SCULPTOR_API_PORT:-}\" || test -n \"${PASEO_AGENT_ID:-}\""
```

Paseo launches the installed provider CLI, so no Paseo-specific hook is needed.

To turn enforcement off entirely, run `/imbue-code-guardian:reviewer-disable`; re-running `reviewer-enable` restores the prior expression. Individual gates toggle separately via the per-gate skills below (e.g. `reviewer-ci-disable`).

## Pipeline

When enabled, the stop hook orchestrator runs every time the agent finishes a response. It reviews the root repo plus any [additional directories](#reviewing-multiple-directories). The full pipeline:

1. **Waiting on a background subagent** (Claude Code only) -- if the Stop input lists a running subagent in `background_tasks`, the turn is a pause rather than a finish: the hook lets it end without checking anything, and checks at the end of the turn the subagent's result starts. This lets `/autofix` run its fix agent in the background without tripping the gates. Running shell and monitor tasks don't count, since a session can end with one still running.
2. **Stuck agent detection** -- if the hook has blocked N consecutive times at the same state (across all reviewed dirs), let the agent through to prevent infinite loops.
3. **Per-dir non-review steps** (run concurrently, one set per reviewed dir, each scoped to that repo):
   - **Uncommitted changes check** -- all changes must be committed (or gitignored) before the hook passes.
   - **Fetch and merge base branch** -- fetches all remotes, merges the base branch, and pushes merge commits.
   - **Docs-only / empty-diff detection** -- if only `.md` files changed (or nothing changed) vs base, that dir needs no review/PR, unless one of them is under `stop_hook.reviewable_markdown_paths`.
   - **Push + PR check** -- pushes to the remote and verifies a PR exists (so CI starts early). If no PR exists and `ci.require_pr` is true, blocks to create one.
4. **Unified review gates** (once per cycle, covering every reviewed dir): autofix (per-commit), architecture verification (per-branch), conversation review (per-commit, session-scoped/root-only). One `/autofix` and one `/verify-architecture` cover all dirs.
5. **CI gate** -- once review gates pass, polls each dir's PR check status until complete.
6. **Unified report** -- all unsatisfied dirs/gates are reported together so the agent knows everything it still needs to do.

## Skills

- **autofix** -- Iteratively find and fix code issues on a branch. Spawns fresh-context agents for each pass, presents fixes for review, and reverts any you reject.
- **verify-architecture** -- Assess whether the approach on a branch fits existing codebase patterns. Generates independent solution proposals before examining the diff to avoid confirmation bias. Runs once per branch (not per commit), but should be re-run after fundamental architecture changes.
- **verify-conversation** -- Review the conversation transcript for behavioral issues (misleading behavior, disobeyed instructions, feedback worth saving).

## Configuration

Settings live in `.reviewer/settings.json` (checked-in project defaults) with `.reviewer/settings.local.json` overrides (gitignored, per-worktree). The `.reviewer/` directory must sit at the repo's toplevel: a settings file found anywhere else (e.g. a vendored copy of a repo that ships one, nested inside a larger repo's tree) does not govern the repo it happens to sit in, and the hook skips rather than act on it.

Every config key also has a corresponding environment variable that takes precedence over both files. The mapping is `key.subkey` → `CODE_GUARDIAN_KEY__SUBKEY` (uppercased, dots replaced with double underscores so the section boundary stays recoverable from the env var name). For example:

- `stop_hook.base_branch` → `CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH`
- `ci.is_enabled` → `CODE_GUARDIAN_CI__IS_ENABLED`
- `autofix.append_to_prompt` → `CODE_GUARDIAN_AUTOFIX__APPEND_TO_PROMPT`

Lookup precedence (first non-empty wins): env var → `settings.local.json` → `settings.json` → built-in default. An unset env var, or one set to the empty string, falls through to the file lookup.

### Enable/disable skills

- **reviewer-enable** -- Enable the stop hook. Optionally takes a shell expression for when to enforce.
- **reviewer-disable** -- Disable the stop hook entirely (short-circuits the master switch; reviewer-enable restores it).
- **reviewer-init-categories** -- Copy the default issue categories to `.reviewer/` for customization.
- **reviewer-autofix-enable / disable** -- Toggle the autofix gate.
- **reviewer-autofix-all-issues / ignore-minor-issues** -- Control issue severity threshold for unattended autofix.
- **reviewer-ci-enable / disable** -- Toggle the CI gate.
- **reviewer-verify-conversation-enable / disable** -- Toggle the conversation review gate.
- **reviewer-verify-architecture-enable / disable** -- Toggle the architecture verification gate.

### Config keys

#### Stop hook pipeline

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `stop_hook.enabled_when` | string | `""` | Shell expression; hook runs only when this exits 0. Empty = disabled. Evaluated once, from the **root** config -- it is the master switch for the whole hook. |
| `stop_hook.base_branch` | string | `"main"` | Base branch for merge/diff operations. |
| `stop_hook.remote` | string | `"origin"` | Git remote to fetch/merge/push against. |
| `stop_hook.require_committed` | bool | `true` | Enforce all changes committed before hook passes. |
| `stop_hook.uncommitted_exempt_paths` | list | `[]` | Git pathspecs whose uncommitted changes the `require_committed` check ignores -- for expected machine-generated state, e.g. a vendored subtree a dev loop rsyncs into the working tree. The hook never discards this state: git still refuses to merge over it, and when that is the *only* thing blocking the base-branch merge the hook fails with a distinct message naming those paths (rather than reporting a merge conflict that isn't one), leaving it to the repo to drop and regenerate them. Committed changes under these paths are still diffed, reviewed, and pushed normally. |
| `stop_hook.fetch_and_merge` | bool | `true` | Fetch/merge/push base branch on each stop. |
| `stop_hook.skip_informational` | bool | `true` | Skip checks when only .md files changed (or nothing changed) vs base. |
| `stop_hook.reviewable_markdown_paths` | list | `[]` | Git pathspecs for `.md` files that `skip_informational` does not skip: a change under one gets the full review. For markdown an agent executes, such as skills and the references they load, e.g. `[".agents/skills"]` or `[":(glob)**/SKILL.md"]`. |
| `stop_hook.log_file` | string | `".reviewer/logs/stop_hook.jsonl"` | JSONL log file path (per reviewed dir; anchored inside each dir). |
| `stop_hook.max_consecutive_blocks` | int | `3` | Safety hatch: let agent through after this many consecutive blocks at the same state. |
| `stop_hook.additional_git_directories` | list | `[]` | Extra self-contained repos to review alongside the root (root config only). See [Reviewing multiple directories](#reviewing-multiple-directories). |

#### CI

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `ci.is_enabled` | bool | `true` | Enable CI polling as a gate. |
| `ci.require_pr` | bool | `true` | If true, block when no PR exists. If false, skip CI when no PR. |
| `ci.timeout` | int | `600` | Max seconds for CI polling. |
| `ci.poll_interval` | int | `15` | Seconds between CI polls. |

#### Review gates

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `autofix.is_enabled` | bool | `true` | Enable autofix gate (per-commit). |
| `autofix.append_to_prompt` | string | `""` | Extra instructions appended to autofix skill invocation. |
| `verify_conversation.is_enabled` | bool | `true` | Enable conversation review gate (per-commit). |
| `verify_conversation.append_to_prompt` | string | `""` | Extra instructions appended to verify-conversation skill invocation. |
| `verify_architecture.is_enabled` | bool | `true` | Enable architecture verification gate (per-branch). |
| `verify_architecture.append_to_prompt` | string | `""` | Extra instructions appended to verify-architecture skill invocation. |

## Conversation transcripts

The review skill explicitly selects its runtime with `CODE_GUARDIAN_HARNESS=claude`
or `CODE_GUARDIAN_HARNESS=codex`. Direct script callers should set this override
when nesting one CLI inside the other; otherwise discovery uses session environment
variables, which child processes may inherit.
The filter accepts both Claude JSONL and Codex rollout JSONL, keeping original line
numbers for incremental reviews. Codex's `response_item` records provide messages,
tool calls/results, and reasoning summaries; duplicate event records are hidden
by default. Injected messages with harness provenance are not labeled as human input.

For Codex, the default sources are the current thread and prior threads whose
Stop hooks recorded a transcript path in this checkout's `.reviewer/outputs/codex/`.
Before the first Stop, the current rollout is located by `CODEX_THREAD_ID` (or
`CODEX_SESSION_ID`) beneath `CODEX_HOME` (default `~/.codex`). Archived rollouts
are also searched. Missing current or tracked transcripts fail discovery and must
not create a successful review marker.

`verify_conversation.include_all_agent_sessions` adds top-level Codex rollouts
whose recorded working directory matches this checkout; it does not pull in other
projects from a shared Codex home. `include_subagents` recursively includes rollouts
whose metadata names one of the selected threads as parent.

For Claude, the default sources are the current session and, under mngr, the
tracked session chain. `include_all_agent_sessions` adds every session under
`$CLAUDE_CONFIG_DIR/projects`, and runs only when `CLAUDE_CONFIG_DIR` is set, as
mngr does for an agent with an isolated config dir. When it is unset (plain Claude
Code, Paseo, Sculptor), the scan is skipped with a note on stderr, because the
default `~/.claude` holds every session on the machine rather than one agent's.

The `INCLUDE_TRACKED`, `INCLUDE_CURRENT`, `INCLUDE_AGENT_DIR`, and
`INCLUDE_SUBAGENTS` environment overrides work for both harnesses.

Codex's transcript format is not a stable API. If a rollout is missing or cannot be
read, the skill reports that limitation rather than treating an empty review as a pass.

## Reviewing multiple directories

By default the hook reviews only the repo it runs in. To also review other git working directories -- for example a separately-versioned repo nested inside your checkout (its own `.git`, remote, and base branch, gitignored from the outer repo) -- list them in the **root** config:

```json
{ "stop_hook": { "additional_git_directories": [".external_worktrees/default-workspace-template"] } }
```

Key properties:

- **Self-contained per repo.** Each listed dir must be a distinct git repo with its own `.reviewer/settings.json` (plus optional `.local.json`). That config is the sole source of truth for how the dir is reviewed: its `base_branch`, `remote`, which gates run, `ci.*`, etc. Its markers, logs, and PR/CI outputs all live inside its own `.reviewer/`, exactly as if the hook ran there standalone.
- **Root is always reviewed** implicitly; the list only *adds* directories. Paths are relative to the root repo.
- **Absent dirs are skipped.** The root config is shared by every checkout, but a nested repo is typically only present in the checkouts actively working on it. A listed dir that doesn't exist is quietly ignored (noted in the log), so the list can name a dir that is only sometimes cloned.
- **Hard error on misconfiguration.** A listed dir that *does* exist but is not a distinct git repo, is not the toplevel of its own repo, or lacks its own `.reviewer/settings.json`, blocks the hook -- so a dir that is really there can never silently go unreviewed.
- **Global vs. per-dir.** `stop_hook.enabled_when` (master switch) is read once from the root config; the conversation-review gate is session-scoped and runs once at the root. Everything else (base branch, remote, autofix/architecture/CI, uncommitted enforcement, docs-only skip) is per-dir. The `CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH` env override is likewise root-scoped: it is per-agent config for the agent's own repo (e.g. mngr exports it per worktree), so a secondary dir's base branch always comes from that dir's own settings.
- **Unified review gates.** There is one `/autofix` and one `/verify-architecture` per stop cycle covering all dirs -- not one per dir. Each spawns a **single** review sub-agent that holds every reviewed repo's full diff at once and reviews them together, so cross-repo coupling (e.g. one repo consuming an interface another repo changed) is caught natively; fixes land in whichever repo the issue lives in. Each dir keeps its own dir-local markers, so a gate is satisfied only when every changed dir has a current marker. Because the invocation is unified, each changed dir's own `autofix.append_to_prompt` / `verify_architecture.append_to_prompt` is folded (deduped) into the single command hint -- a secondary dir's extra instructions are not dropped. (`verify_conversation.append_to_prompt` stays root-only, since conversation review is root-scoped.)
- **Toggling a dir's gates.** The per-gate toggle skills (`reviewer-autofix-*`, `reviewer-ci-*`, `reviewer-verify-architecture-*`) accept an optional directory argument to target that dir's `.reviewer/settings.local.json`; without one they edit the root's.
- **Gitignore the generated reviewer state.** Each reviewed repo must gitignore `.reviewer/outputs/` and `.reviewer/logs/` (the hook writes there every run) and `.reviewer/settings.local.json` (the `reviewer-*` toggle skills write it); otherwise the uncommitted-changes check will trip. `.reviewer/settings.json` is committed.
- **Known limitation.** Gates key off each dir's own HEAD/diff. If a sibling changes a surface a dependent dir consumes while the dependent dir's own diff is unchanged, the single review pass still sees both dirs and can flag the impact, but there is no forced re-review of the unchanged consuming dir.

## Stuck agent detection

The orchestrator tracks consecutive blocked attempts at the same *composite state* (all reviewed dirs' HEADs) in `.reviewer/outputs/stop_hook_consecutive_blocks`. After `stop_hook.max_consecutive_blocks` (default 3) consecutive blocks, it lets the agent through with a warning. This is a unified safety hatch covering all dirs and gates (review gates and CI).

## Issue categories

The plugin ships default issue categories. To customize them for your project, run `/imbue-code-guardian:reviewer-init-categories` to copy the defaults to `.reviewer/code-issue-categories.md` and `.reviewer/conversation-issue-categories.md`, then edit directly. The skills check `.reviewer/` first, falling back to plugin defaults.

The shipped defaults under `agents/categories/` are generated from [imbue-ai/vet](https://github.com/imbue-ai/vet) by `scripts/generate_verify_skills.py`; change them there, not here. A pre-commit hook checks the generated files still match vet, and needs `VET_REPO` pointing at a vet checkout:

```bash
git clone https://github.com/imbue-ai/vet.git ../vet
export VET_REPO="$(cd ../vet && pwd)"
pre-commit install
```

The hook only runs on commits that touch the generator or one of the generated files. Those commits fail with `VET_REPO must be set` if the variable is missing, so export it in your shell profile rather than per-command.

## Agents

- **verify-and-fix** -- Autonomous code verifier and fixer (used by autofix)
- **analyze-architecture** -- Evaluates whether branch changes fit codebase patterns (used by verify-architecture)
- **validate-diff** -- Quick sanity check on a branch's diff (used by autofix and verify-architecture)
- **review-conversation** -- Reviews conversation transcripts for behavioral issues (used by verify-conversation)

## Tests

```sh
python3 tests/test_filter_transcript.py
python3 -m unittest discover -s tests -p test_codex.py
python3 -m unittest discover -s tests -p test_export_transcript_paths.py
bash tests/test_multi_dir_stop_hook.sh
```
