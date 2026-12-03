#!/bin/sh
# pj-hook-verify-edit.sh
#
# PostToolUse hook on Write/Edit. Syntax-checks a shell file the moment it's
# written, so a broken script surfaces as feedback on the edit that broke it
# rather than as a confusing failure several steps later.
#
# Always exits 0; the edit has already happened by the time a PostToolUse hook
# runs. A syntax error is reported as `{"decision": "block", "reason": ...}`
# on stdout, which Claude Code hands to the model as feedback on that tool call
# (a systemMessage would reach only the user). The real gate is the Stop hook,
# which refuses to let a session finish with a red test suite.
#
# Scoped to shell files on purpose: this repo is shell, and a hook that tried to
# be a universal linter would either be wrong for most projects or slow for all
# of them. Per-project checks belong in that project's `make lint`. Checked are
# .sh/.bash/.zsh files, and extensionless files whose shebang names sh, bash,
# dash, zsh or ksh (directly or through env).

set -eu

# shebang_interpreter FILE -- the interpreter's basename from FILE's #! line,
# looking through `env` (and its options) to the program it runs.
shebang_interpreter() {
	head -1 "$1" 2>/dev/null | awk '
		/^#!/ {
			sub(/^#![ \t]*/, "")
			n = split($0, word, /[ \t]+/)
			name = word[1]
			sub(/.*\//, "", name)
			if (name == "env") {
				name = ""
				for (i = 2; i <= n; i++) {
					if (word[i] !~ /^-/ && word[i] !~ /=/) {
						name = word[i]
						sub(/.*\//, "", name)
						break
					}
				}
			}
			print name
		}'
}

file_path="$(cat | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get("tool_input", {}).get("file_path", "") or "")
except Exception:
    print("")
' 2>/dev/null || true)"

[ -n "$file_path" ] || exit 0
[ -f "$file_path" ] || exit 0

case "$file_path" in
	*.sh) interpreter="sh" ;;
	*.bash) interpreter="bash" ;;
	*.zsh) interpreter="zsh" ;;
	*)
		# No extension: fall back to the shebang, which is how the bin/
		# commands in this repo (no extension, mixed sh and zsh) get checked.
		interpreter="$(shebang_interpreter "$file_path")"
		case "$interpreter" in
			sh | bash | dash | zsh | ksh) ;;
			*) exit 0 ;;
		esac
		;;
esac

command -v "$interpreter" >/dev/null 2>&1 || exit 0

if ! errors="$("$interpreter" -n "$file_path" 2>&1)"; then
	printf '%s' "$errors" | python3 -c '
import json, sys
print(json.dumps({
    "decision": "block",
    "reason": "Syntax error in %s (%s -n):\n%s\nFix it before moving on." % (sys.argv[1], sys.argv[2], sys.stdin.read()),
}))
' "$file_path" "$interpreter" 2>/dev/null || true
fi

exit 0
