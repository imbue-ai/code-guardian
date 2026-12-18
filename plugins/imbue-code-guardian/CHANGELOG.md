# Changelog

Notable changes to the `imbue-code-guardian` plugin. The version is the `version`
field in both `plugins/imbue-code-guardian/.claude-plugin/plugin.json` and
`plugins/imbue-code-guardian/.codex-plugin/plugin.json`. Keep them in sync. A release
is a version bump plus a merge to `main`; each harness installs the versioned plugin.

This file starts at 0.5.0. For earlier releases, read the git history.

## [0.8.0]

- In Claude Code, the Stop hook lets a turn end without checking anything while a
  background subagent is still running. Claude Code lists running background work
  in the Stop input's `background_tasks`, and the subagent's completion starts the
  next turn, so the hook checks at the end of that turn instead. Before, a turn
  that ended to wait for a review agent was blocked and told to run the review it
  was already running. Agents kept every turn open until `/autofix`'s fix agent
  finished, and could do nothing else meanwhile. Running shell and monitor tasks
  don't count, since a session can end with one still running. Codex sends no
  `background_tasks`, so its hook is unchanged.
- `/autofix` may run its `verify-and-fix` agent in the background. While it runs,
  the agent may do work outside the review set (`/verify-conversation`, CI checks,
  answering the user), and ends its turn when it has nothing else to do. In Codex,
  every skill still waits for its agents before ending the turn.
- The Stop hook's gate report says review agents can run in the background
  (Claude Code only).

## [0.7.1]

- The Stop hook finishes sooner when it has nothing to report. Claude Code holds
  the next turn until every Stop hook exits, so the hook's run time is paid at
  the end of every turn. On a sandboxed (gVisor) workspace, where each process
  start costs several milliseconds, an enabled hook that passes on a clean
  checkout went from 1.20 s to 0.41 s median. It starts about a fifth as many
  processes and subshells (29, down from 138):
  - A settings file and its `.local.json` sibling are parsed once per script, by
    one `jq`, and every later read is answered from that. Each read used to
    start up to two.
  - Under bash 5.1 or later a log line starts no process. It used to start
    `date`, `head`, `xxd`, `dirname` and `mkdir`.
  - The three listings of the uncommitted-changes check run side by side.

  What a setting resolves to is unchanged (env var, then `.local.json`, then the
  settings file, then the default), as is every message the hook prints.
  `config_utils.sh` gains `read_json_config_into` and `read_json_array_into`,
  which set a variable without a subshell, plus `load_json_config` and
  `forget_json_configs`.

## [0.7.0]

- New `stop_hook.reviewable_markdown_paths`: git pathspecs naming `.md` files that
  still need review when `skip_informational` is on. A branch that changed only
  markdown used to skip autofix, architecture review and the PR/CI step entirely,
  which let skill edits through unreviewed, since a skill is markdown an agent
  runs. A repo can now list its skills (e.g. `[".agents/skills"]` or
  `[":(glob)**/SKILL.md"]`), and a branch touching only those files gets the full
  review. Unset, the behaviour is unchanged.

## [0.6.2]

- The Stop hook exits sooner when `stop_hook.enabled_when` switches it off. In
  Claude Code it used to start the full orchestrator, about ten processes, before
  reading the setting; it now reads it in the entry point and starts only `jq`
  (plus `bash -c` when the value is an expression rather than empty or `false`).
  On a sandboxed (gVisor) workspace that runs this hook on every turn, the
  switched-off hook went from 0.23 s to 0.05 s median. Reading any setting also
  no longer starts `tr` and `sed`.

## [0.6.1]

- `include_all_agent_sessions` no longer scans the machine-wide `~/.claude/projects`
  tree in Claude Code. The scan is meant for one agent's own config dir, which mngr
  provides by setting `CLAUDE_CONFIG_DIR` for an agent with an isolated config dir.
  With the variable unset (plain Claude Code, Paseo, Sculptor) it fell back to every
  session ever run on the machine -- on one machine 3309 files and 139MB filtered,
  far past the review's 3MB limit, so the conversation gate could not run. It now
  runs only when `CLAUDE_CONFIG_DIR` is set, and otherwise skips with a note on
  stderr. Codex discovery already limits this source to the current checkout and is
  unchanged.

- Claude transcript discovery exited 1 when `include_all_agent_sessions` was on and
  `include_subagents` off, despite printing a correct transcript list.

## [0.6.0]

- Add native Codex plugin packaging and marketplace installation, sharing the
  existing skills, categories, review gates, and multi-repository pipeline.
- Adapt the Stop hook's session root, transcript-path capture, and blocking output
  for Codex while preserving Claude Code's hook behavior.
- Discover Codex current, tracked, same-checkout, archived, and subagent rollouts;
  parse messages, tool calls/results, and reasoning without losing source lines.
- Conversation reviews now refuse to mark missing or empty transcripts as verified.
- Background Codex conversation reviews follow the parent thread chain to review
  the user-facing conversation instead of the review agent's own transcript.
- Document installation, hook trust, and launcher-specific enable expressions,
  including Paseo's `PASEO_AGENT_ID`.

## [0.5.0]

### Changed

- **Conversation review now defaults to the session it is scoped to.** `verify_conversation.include_all_agent_sessions`
  and `verify_conversation.include_subagents` both changed from `true` to `false`. The gate previously
  reviewed every transcript in the whole `~/.claude/projects` tree, plus every subagent transcript
  under each -- on one machine, 680 files and 34MB, well past the skill's own 3MB refusal threshold.
  It now reviews the current session, plus the tracked session chain for the task when running under
  mngr. Set either key back to `true` in `.reviewer/settings.json` to restore the old scope; a repo
  that already sets them explicitly is unaffected, since a default only applies when the key is absent.

  `include_subagents` is off for a second reason beyond volume: in a subagent transcript the `[user]`
  record is never a person. The first is the parent agent's spawn prompt and the rest are almost
  entirely tool results, while the issue categories are written in terms of what "the user" said.

- `/verify-conversation`'s argument examples now state what is included by default, and cover
  widening the scope as well as narrowing it.

### Fixed

- **Messages sent mid-turn were invisible to the conversation reviewer.** Text typed while the
  assistant was working is recorded as a `queued_command` attachment, not a `user` record, and its
  text lives under a different key. The filter dropped it entirely -- so an assistant that changed
  course on a correction looked like it had deviated on its own. These now render as `[steering]`,
  in position within the turn.

- **Machine-written records were attributed to the user.** Harness task notifications, system
  reminders, stop-hook feedback, and messages relayed from other agents all rendered as `[user]`.
  Sender is now read from `origin.kind` and `isMeta`, which name the author positively: harness
  notes and relayed peer messages carry their own `[harness-note]` and `[peer-message]` tags, and
  task notifications are held back unless `--task-notifications` asks for them.

- The current session could not be found outside mngr: the `current` source keyed only on
  `$MNGR_CLAUDE_SESSION_ID`. It now falls back to `$CLAUDE_CODE_SESSION_ID`, which Claude Code sets
  natively.

- `--help` printed the flags but not the module docstring, which is the only place recording
  which message types show by default and that task notifications are held back.

- `--all` silently dropped every attachment record, despite claiming to show everything. Attachment
  payloads are now shown, capped at 200 characters like other payloads, with the cut marked. Steering
  text is exempt from the cap and never truncated.

- `test_multi_dir_stop_hook.sh` failed 14 of 75 checks wherever git's `init.defaultBranch` was not
  `main`: the bare origin the fixture builds was created without `-b main`, so its HEAD pointed at
  an unborn branch of another name and the four scenarios that clone it got an empty working tree.
  The fixture now pins the branch instead of inheriting it.

### Added

- `tests/test_filter_transcript.py` -- 53 checks over a synthetic transcript, run with
  `python3 tests/test_filter_transcript.py`. No pytest dependency.

- `--task-notifications` flag on `filter_transcript.py`, to include the subagent completion notices
  that are hidden by default.
