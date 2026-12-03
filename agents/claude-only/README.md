# agents/claude-only/

Claude-only extensions: content with no GitHub Copilot equivalent
(subagents, multi-step Workflow scripts). Kept separate from
`agents/skills/` (the tool-neutral core) so it's obvious at a glance what's
portable and what isn't.

`dotfiles-sync-agents` renders this directory into the Claude adapter's
output only. The Copilot adapter (rendering into `~/.copilot/skills/`, see
`issues/done/019-copilot-skill-sync.md`) never scans `agents/claude-only/`,
so it skips this content entirely rather than attempt a lossy translation.

## Layout

- `subagents/<name>.md` — a Claude Code subagent definition (YAML
  frontmatter + markdown system prompt), rendered at full fidelity into
  `~/.claude/agents/<name>.md`.
- `workflows/<name>.js` — a Claude Code Workflow script, rendered at full
  fidelity into `~/.claude/workflows/<name>.js`. There are none yet, so the
  directory doesn't exist; create it and drop a script in to have it
  rendered.
- `hooks/*` — Claude Code hook scripts, copied into `~/.claude/hooks/` and
  made executable. See [Hooks](#hooks).
- `settings.json` — its `hooks` entries are merged into
  `~/.claude/settings.json` alongside any hooks of the user's own; every
  other setting there is left alone.

## Hooks

Each hook reads Claude Code's JSON payload on stdin. Tests:
`make test PATTERN=hooks` (`agents/test/hooks_test.sh`).

| Hook | Event (`settings.json`) | Armed | What it does |
| --- | --- | --- | --- |
| `pj-hook-session-start.sh` | SessionStart | always | Prints a short preamble into the session's context: whether it's in a pj sandbox, the test command (`PJ_TEST_CMD`, else `./.pj/test`, else `make test`), and `pj-issues status` when there's an `issues/` dir. Never blocks. |
| `pj-hook-guard-bash.sh` | PreToolUse on Bash, Write, Edit, NotebookEdit | always; more rules in a sandbox (`/etc/pj-sandbox`) and during a loop run (`PJ_RUN_ISSUES=1`) | Refuses (exit 2, reason to the model) calls outside the task. Everywhere: running `install.sh` without a `HOME=` on that same command, and a recursive `rm` (`-r`, `-R` or `--recursive`, with or without `-f`) on `/`, `~` or `$HOME`. Sandbox or loop run: publishing (`gh stack submit/push/sync/merge/link/unstack/delete`, `gh pr create/merge`). Sandbox only: `git push`, `git remote add/set-url`, `sudo`, a download piped into a shell, and writes (`file_path` or `notebook_path`, after resolving `..`) outside `/workspace` and temp space or into a git directory's hooks/config. Bash is matched per simple command on argv, after stripping `VAR=val` prefixes and wrappers (`env`, `sudo`, `command`, `exec`, ...), so merely mentioning `install.sh` is fine. Fails closed: no `python3` or an analysis error refuses the call. |
| `pj-hook-verify-edit.sh` | PostToolUse on Write, Edit | always | Syntax-checks a written shell file (`.sh`/`.bash`/`.zsh`, or a shebang naming sh, bash, dash, zsh or ksh) with `<shell> -n`. An error comes back as `{"decision": "block", "reason": ...}`, which the model sees. |
| `pj-hook-stop-tests.sh` | Stop | only with `PJ_STOP_TESTS=1` (set by `pj-run-issues`) | Runs the gate (`PJ_TEST_CMD` from `PJ_PROJECT_ROOT`, else `./.pj/test` or `make test` in the session's cwd) and refuses to stop while it's red, handing back the last 40 lines. When the payload's `stop_hook_active` is true it lets the stop through without re-running, so it blocks at most once in a row. Its `settings.json` timeout (1200s) must exceed the slowest suite it gates. |

`pj-hook-lib.sh` holds helpers the hooks source (the test-command resolution
shared by the session-start and Stop hooks); no event points at it.
