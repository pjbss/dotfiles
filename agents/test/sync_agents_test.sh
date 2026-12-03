#!/bin/bash
# sync_agents_test.sh
#
# Tests for bin/dotfiles-sync-agents -- the render engine that is the single
# delivery path for skills, subagents, hooks and settings, on the host and
# (because install.sh runs it in the guest too) inside every spawned sandbox.
# It had no tests at all before this, while being the one script whose failure
# mode is "an agent silently runs with the wrong instructions".
#
# Works against a synthetic dotfiles tree in a tmpdir rather than this repo:
# the script derives its source root from its own location, so copying it into
# a fake tree is what makes it possible to test deleting a skill (pruning)
# without deleting a real one. $HOME is redirected per run and never touched.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

fake_dotfiles="$fixture_root/dotfiles"
fake_home="$fixture_root/home"

mkdir -p "$fake_dotfiles/bin" "$fake_dotfiles/agents/skills" "$fake_dotfiles/agents/claude-only/hooks" \
	"$fake_dotfiles/agents/claude-only/subagents" "$fake_dotfiles/agents/claude-only/commands" \
	"$fake_dotfiles/lib" "$fake_home/.claude"
cp "$DOTFILES_HOME/bin/dotfiles-sync-agents" "$fake_dotfiles/bin/"
cp "$DOTFILES_HOME/lib/backup.sh" "$fake_dotfiles/lib/"

write_skill() {
	mkdir -p "$fake_dotfiles/agents/skills/$1"
	printf -- '---\nname: %s\ndescription: A test skill.\ntags: [test]\n---\n\nBody.\n' "$1" \
		> "$fake_dotfiles/agents/skills/$1/SKILL.md"
}

run_sync() {
	if out="$(HOME="$fake_home" COPILOT_HOME="$fake_home/.copilot" \
		"$fake_dotfiles/bin/dotfiles-sync-agents" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# Every hook command in the rendered settings.json, one per line.
hook_commands() {
	python3 -c '
import json, sys
for groups in json.load(open(sys.argv[1])).get("hooks", {}).values():
    for group in groups:
        for hook in group.get("hooks", []):
            print(hook.get("command"))
' "$fake_home/.claude/settings.json"
}

count_backups() {
	find "$1" -maxdepth 1 -name "$2.dotfiles-backup.*" | wc -l | tr -d ' '
}

write_skill alpha
write_skill beta
printf -- '---\nname: a-subagent\ndescription: x\ntools: Read\n---\n\nBody.\n' \
	> "$fake_dotfiles/agents/claude-only/subagents/a-subagent.md"
printf '#!/bin/sh\nexit 0\n' > "$fake_dotfiles/agents/claude-only/hooks/a-hook.sh"
printf -- '---\ndescription: x\n---\n\nBody.\n' > "$fake_dotfiles/agents/claude-only/commands/a-command.md"
printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "true"}]}]}}\n' \
	> "$fake_dotfiles/agents/claude-only/settings.json"

# A settings file with live user state, exactly as a real one would be.
printf '{"model": "opus[1m]", "tui": {"theme": "dark"}}\n' > "$fake_home/.claude/settings.json"

# --- first render ---

run_sync
assert_exit_code 0 "$rc" "a first sync succeeds"
assert_ok "a skill is rendered for Claude Code" test -f "$fake_home/.claude/skills/alpha/SKILL.md"
assert_ok "a skill is rendered for Copilot CLI" test -f "$fake_home/.copilot/skills/alpha/SKILL.md"
assert_ok "a subagent is rendered" test -f "$fake_home/.claude/agents/a-subagent.md"
assert_ok "a command is rendered" test -f "$fake_home/.claude/commands/a-command.md"
assert_ok "a hook script is rendered" test -f "$fake_home/.claude/hooks/a-hook.sh"
assert_ok "a rendered hook script is executable -- Claude Code execs it directly" test -x "$fake_home/.claude/hooks/a-hook.sh"

assert_contains "$(cat "$fake_home/.copilot/skills/alpha/SKILL.md")" "name: alpha" "the Copilot copy keeps name/description"
assert_not_contains "$(cat "$fake_home/.copilot/skills/alpha/SKILL.md")" "tags:" "the Copilot copy drops the tags field it has no equivalent for"

# --- the settings merge must not eat live user state ---

settings="$(cat "$fake_home/.claude/settings.json")"
assert_contains "$settings" '"model"' "merging hooks preserves an existing model setting"
assert_contains "$settings" '"theme"' "merging hooks preserves existing nested tui settings"
assert_contains "$settings" '"Stop"' "the managed hooks block is merged in"
assert_ok "the pre-existing settings file was backed up before being rewritten" \
	bash -c "ls '$fake_home/.claude/'settings.json.dotfiles-backup.* >/dev/null 2>&1"

# --- a second run is a no-op on settings ---

backups_before="$(ls "$fake_home/.claude/" | grep -c 'settings.json.dotfiles-backup' || true)"
run_sync
backups_after="$(ls "$fake_home/.claude/" | grep -c 'settings.json.dotfiles-backup' || true)"
assert_eq "$backups_before" "$backups_after" "re-running does not make a second backup when the hooks are already current"
assert_contains "$out" "already current" "re-running says the hooks are already current"

# --- pruning: a skill removed from the repo is removed from the render ---

rm -rf "$fake_dotfiles/agents/skills/beta"
run_sync
assert_not_ok "a skill deleted from the repo is pruned from ~/.claude/skills" test -d "$fake_home/.claude/skills/beta"
assert_not_ok "a skill deleted from the repo is pruned from the Copilot render too" test -d "$fake_home/.copilot/skills/beta"
assert_ok "the remaining skill is untouched by the prune" test -f "$fake_home/.claude/skills/alpha/SKILL.md"
assert_contains "$out" "pruned" "pruning says what it removed"

# --- pruning never touches what this script didn't write ---

mkdir -p "$fake_home/.claude/skills/hand-authored"
printf -- '---\nname: hand-authored\ndescription: not from dotfiles\n---\n' \
	> "$fake_home/.claude/skills/hand-authored/SKILL.md"
printf '#!/bin/sh\n' > "$fake_home/.claude/hooks/hand-authored-hook.sh"

run_sync
assert_ok "a hand-authored skill sitting alongside the managed ones survives a sync" \
	test -f "$fake_home/.claude/skills/hand-authored/SKILL.md"
assert_ok "a hand-authored hook survives a sync" test -f "$fake_home/.claude/hooks/hand-authored-hook.sh"

# --- pruning applies to subagents and hooks too (the old no-prune bug) ---

rm -f "$fake_dotfiles/agents/claude-only/subagents/a-subagent.md"
rm -f "$fake_dotfiles/agents/claude-only/hooks/a-hook.sh"
run_sync
assert_not_ok "a subagent deleted from the repo is pruned" test -f "$fake_home/.claude/agents/a-subagent.md"
assert_not_ok "a hook deleted from the repo is pruned" test -f "$fake_home/.claude/hooks/a-hook.sh"

# --- a subagent installed by an earlier sync and since deleted is pruned ---

printf -- '---\nname: dotfiles-example\ndescription: x\ntools: Read\n---\n\nBody.\n' \
	> "$fake_dotfiles/agents/claude-only/subagents/dotfiles-example.md"
run_sync
assert_ok "the example subagent is installed while it is in the repo" \
	test -f "$fake_home/.claude/agents/dotfiles-example.md"
rm -f "$fake_dotfiles/agents/claude-only/subagents/dotfiles-example.md"
run_sync
assert_not_ok "the example subagent is pruned from ~/.claude/agents once deleted from the repo" \
	test -f "$fake_home/.claude/agents/dotfiles-example.md"

# --- the hooks merge keeps the user's own hook entries ---

printf '#!/bin/sh\nexit 0\n' > "$fake_dotfiles/agents/claude-only/hooks/b-hook.sh"
cat > "$fake_dotfiles/agents/claude-only/settings.json" <<'JSON'
{"hooks": {
  "Stop": [{"hooks": [{"type": "command", "command": "$HOME/.claude/hooks/b-hook.sh"}]}],
  "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "$HOME/.claude/hooks/b-hook.sh"}]}]
}}
JSON
# The user's live settings: their own Stop hook, their own hook script that
# lives in ~/.claude/hooks/ (hand-authored-hook.sh, created above), and a stale
# entry for a pj-hook-* script the repo no longer ships, grouped beside the
# user's own entry.
cat > "$fake_home/.claude/settings.json" <<'JSON'
{"model": "opus[1m]", "hooks": {
  "Stop": [{"hooks": [{"type": "command", "command": "/usr/local/bin/my-stop.sh"}]}],
  "PostToolUse": [{"matcher": "Write", "hooks": [
    {"type": "command", "command": "~/.claude/hooks/hand-authored-hook.sh"},
    {"type": "command", "command": "$HOME/.claude/hooks/pj-hook-retired.sh --flag"}
  ]}]
}}
JSON

backups_before="$(count_backups "$fake_home/.claude" settings.json)"
run_sync
assert_exit_code 0 "$rc" "a sync over user-owned hooks succeeds"
commands="$(hook_commands)"
assert_contains "$commands" "/usr/local/bin/my-stop.sh" "the user's own hook entry survives the merge"
assert_contains "$commands" "~/.claude/hooks/hand-authored-hook.sh" \
	"a user hook whose script sits in ~/.claude/hooks/ but wasn't written by the sync survives"
assert_not_contains "$commands" "pj-hook-retired" "a stale managed pj-hook-* entry is dropped"
assert_eq "2" "$(printf '%s\n' "$commands" | grep -c 'b-hook.sh')" "each of the repo's entries is added exactly once"
assert_contains "$(cat "$fake_home/.claude/settings.json")" '"model"' "the merge still leaves other keys alone"
assert_eq "$((backups_before + 1))" "$(count_backups "$fake_home/.claude" settings.json)" \
	"rewriting the hooks backs the settings file up"

settings_before="$(cat "$fake_home/.claude/settings.json")"
backups_before="$(count_backups "$fake_home/.claude" settings.json)"
run_sync
assert_eq "$settings_before" "$(cat "$fake_home/.claude/settings.json")" "a second merge changes nothing"
assert_eq "$backups_before" "$(count_backups "$fake_home/.claude" settings.json)" "a second merge makes no new backup"
assert_contains "$out" "already current" "a second merge says the hooks are already current"

# --- without a settings.json in the repo, the managed entries are removed ---

rm -f "$fake_dotfiles/agents/claude-only/settings.json" "$fake_dotfiles/agents/claude-only/hooks/b-hook.sh"
backups_before="$(count_backups "$fake_home/.claude" settings.json)"
run_sync
assert_exit_code 0 "$rc" "a sync with no repo settings.json succeeds"
assert_not_ok "the dropped hook script is pruned" test -f "$fake_home/.claude/hooks/b-hook.sh"
commands="$(hook_commands)"
assert_not_contains "$commands" "b-hook.sh" "settings no longer point at the pruned hook script"
assert_contains "$commands" "/usr/local/bin/my-stop.sh" "the user's own hook entries are kept when the repo's are removed"
assert_contains "$commands" "hand-authored-hook.sh" "a user hook in ~/.claude/hooks/ is kept when the repo's are removed"
assert_eq "$((backups_before + 1))" "$(count_backups "$fake_home/.claude" settings.json)" \
	"removing the managed hooks backs the settings file up"

backups_before="$(count_backups "$fake_home/.claude" settings.json)"
run_sync
assert_eq "$backups_before" "$(count_backups "$fake_home/.claude" settings.json)" \
	"with nothing left to remove, a re-run makes no new backup"

# --- a hand-written skill or subagent sharing a repo name is backed up ---

mkdir -p "$fake_home/.claude/skills/gamma" "$fake_home/.copilot/skills/gamma"
printf 'hand-written claude gamma\n' > "$fake_home/.claude/skills/gamma/SKILL.md"
printf 'hand-written copilot gamma\n' > "$fake_home/.copilot/skills/gamma/SKILL.md"
printf 'hand-written subagent\n' > "$fake_home/.claude/agents/c-subagent.md"
write_skill gamma
# A local skill of the same name renders over the public one in the same run;
# that second render must not back up the first.
mkdir -p "$fake_dotfiles/local/skills/gamma"
cp "$fake_dotfiles/agents/skills/gamma/SKILL.md" "$fake_dotfiles/local/skills/gamma/SKILL.md"
printf -- '---\nname: c-subagent\ndescription: x\ntools: Read\n---\n\nBody.\n' \
	> "$fake_dotfiles/agents/claude-only/subagents/c-subagent.md"

run_sync
assert_exit_code 0 "$rc" "a sync over hand-written namesakes succeeds"
assert_eq "1" "$(count_backups "$fake_home/.claude/skills-backup" gamma)" "a hand-written Claude skill is backed up exactly once"
assert_eq "1" "$(count_backups "$fake_home/.copilot/skills-backup" gamma)" "a hand-written Copilot skill is backed up exactly once"
assert_eq "0" "$(count_backups "$fake_home/.claude/skills" gamma)" \
	"the Claude skill backup is moved out of skills/, so it can't load as a duplicate skill"
assert_eq "0" "$(count_backups "$fake_home/.copilot/skills" gamma)" \
	"the Copilot skill backup is moved out of skills/, so it can't load as a duplicate skill"
assert_eq "1" "$(count_backups "$fake_home/.claude/agents" c-subagent.md)" "a hand-written subagent is backed up"
assert_contains "$(cat "$fake_home/.claude/skills-backup"/gamma.dotfiles-backup.*/SKILL.md)" "hand-written claude gamma" \
	"the Claude skill backup holds the hand-written content"
assert_contains "$(cat "$fake_home/.copilot/skills-backup"/gamma.dotfiles-backup.*/SKILL.md)" "hand-written copilot gamma" \
	"the Copilot skill backup holds the hand-written content"
assert_contains "$(cat "$fake_home/.claude/agents"/c-subagent.md.dotfiles-backup.*)" "hand-written subagent" \
	"the subagent backup holds the hand-written content"
assert_contains "$(cat "$fake_home/.claude/skills/gamma/SKILL.md")" "name: gamma" "the repo's skill takes the name's place"
assert_contains "$(cat "$fake_home/.claude/agents/c-subagent.md")" "name: c-subagent" "the repo's subagent takes the name's place"
assert_contains "$out" "backed up $fake_home/.claude/skills/gamma -> $fake_home/.claude/skills-backup/gamma.dotfiles-backup." \
	"the skill backup is reported with where it went"
assert_contains "$out" "backed up $fake_home/.claude/agents/c-subagent.md" "the subagent backup is reported"

run_sync
assert_eq "1" "$(count_backups "$fake_home/.claude/skills-backup" gamma)" "a re-run does not back up the repo's own render"
assert_eq "1" "$(count_backups "$fake_home/.claude/agents" c-subagent.md)" "a re-run does not back up the repo's own subagent"
assert_not_contains "$out" "backed up" "a re-run backs nothing up"

# --- two backups of one path within the same second both survive ---
#
# Backup names carry a timestamp with only second resolution, and successive
# syncs routinely land in the same second. A `date` stub on PATH freezes the
# clock so the collision happens on every run rather than by luck.

frozen_bin="$fixture_root/frozen-date"
frozen_stamp="20260101000000"
mkdir -p "$frozen_bin"
printf '#!/bin/sh\necho %s\n' "$frozen_stamp" > "$frozen_bin/date"
chmod +x "$frozen_bin/date"

printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "first-shipped"}]}]}}\n' \
	> "$fake_dotfiles/agents/claude-only/settings.json"
backups_before="$(count_backups "$fake_home/.claude" settings.json)"
PATH="$frozen_bin:$PATH" run_sync
assert_exit_code 0 "$rc" "a sync with a frozen clock succeeds"
printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "second-shipped"}]}]}}\n' \
	> "$fake_dotfiles/agents/claude-only/settings.json"
PATH="$frozen_bin:$PATH" run_sync
assert_eq "$((backups_before + 2))" "$(count_backups "$fake_home/.claude" settings.json)" \
	"two settings rewrites in the same second leave two backups"
assert_not_contains "$(cat "$fake_home/.claude/settings.json.dotfiles-backup.$frozen_stamp")" "first-shipped" \
	"the first same-second settings backup still holds the settings from before the first rewrite"
assert_contains "$(cat "$fake_home/.claude/settings.json.dotfiles-backup.$frozen_stamp.1")" "first-shipped" \
	"the second same-second settings backup gets a .1 suffix instead of overwriting the first"

mkdir -p "$fake_home/.claude/skills/delta"
printf 'hand-written delta one\n' > "$fake_home/.claude/skills/delta/SKILL.md"
write_skill delta
PATH="$frozen_bin:$PATH" run_sync
rm -rf "$fake_dotfiles/agents/skills/delta"
PATH="$frozen_bin:$PATH" run_sync
mkdir -p "$fake_home/.claude/skills/delta"
printf 'hand-written delta two\n' > "$fake_home/.claude/skills/delta/SKILL.md"
write_skill delta
PATH="$frozen_bin:$PATH" run_sync
assert_eq "2" "$(count_backups "$fake_home/.claude/skills-backup" delta)" \
	"two hand-written skills backed up in the same second leave two backups"
assert_contains "$(cat "$fake_home/.claude/skills-backup/delta.dotfiles-backup.$frozen_stamp/SKILL.md")" \
	"hand-written delta one" "the first same-second skill backup is not overwritten"
assert_contains "$(cat "$fake_home/.claude/skills-backup/delta.dotfiles-backup.$frozen_stamp.1/SKILL.md")" \
	"hand-written delta two" "the second same-second skill backup gets a .1 suffix"

# --- a hand-broken settings file is reported, not overwritten ---

printf '{ this is not json\n' > "$fake_home/.claude/settings.json"
printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "changed"}]}]}}\n' \
	> "$fake_dotfiles/agents/claude-only/settings.json"

run_sync
assert_exit_code 1 "$rc" "a settings file that isn't valid JSON fails the sync rather than being silently replaced"
assert_contains "$out" "not valid JSON" "the failure says what's wrong"
assert_contains "$(cat "$fake_home/.claude/settings.json")" "this is not json" "the unparseable settings file is left exactly as found"

assert_report
