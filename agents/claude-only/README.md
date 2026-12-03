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
- `hooks/` + `settings.json` — Claude Code hook scripts, rendered into
  `~/.claude/hooks/`, and the `hooks` entries that run them, merged into
  `~/.claude/settings.json` alongside any hooks of the user's own.
