# help.sh
#
# Shared plumbing for the `pj-*` commands: `--help` text read from each
# script's own header comment (so usage can't drift from a separate string),
# and the one-line summaries `pj-help` indexes. Meant to be sourced, not
# executed directly.

# sandbox_wants_help ARGS...
#
# True if --help or -h is anywhere among ARGS.
sandbox_wants_help() {
	for arg in "$@"; do
		case "$arg" in
			--help | -h) return 0 ;;
		esac
	done
	return 1
}

# sandbox_fail MESSAGE
#
# Prints "<command>: MESSAGE" to stderr, the command name in red when color.sh
# enabled color, and exits 1.
sandbox_fail() {
	printf '%s%s:%s %s\n' "${C_RED:-}" "${0##*/}" "${C_RESET:-}" "$1" >&2
	exit 1
}

# sandbox_script_help SCRIPT_PATH
#
# Prints SCRIPT_PATH's leading comment block with the `# ` markers stripped,
# skipping a shebang and stopping at the first non-comment line.
sandbox_script_help() {
	script_path="$1"

	awk '
		NR == 1 && /^#!/ { next }
		/^#/ { sub(/^# ?/, ""); print; next }
		{ exit }
	' "$script_path"
}

# sandbox_help_prescan SCRIPT_PATH ARGS...
#
# Prints SCRIPT_PATH's header (sandbox_script_help) and exits 0 when any of
# ARGS is `--help` or `-h`, wherever it sits -- so --help answers before
# anything else in the script gets the chance to refuse.
sandbox_help_prescan() {
	help_script="$1"
	shift
	for help_arg in "$@"; do
		case "$help_arg" in
			--help | -h)
				sandbox_script_help "$help_script"
				exit 0
				;;
		esac
	done
}

# sandbox_comment_block_above FILE LINE_PREFIX
#
# Prints the comment block directly above the first line of FILE starting with
# the literal LINE_PREFIX, markers stripped as in sandbox_script_help. For a
# function's doc comment, e.g. `pj-sbx-ssh() {` in zsh/modules/sandbox.zsh.
# Prints nothing if there's no match or no comment directly above it.
sandbox_comment_block_above() {
	file_path="$1"
	line_prefix="$2"

	awk -v prefix="$line_prefix" '
		index($0, prefix) == 1 { print buf; exit }
		/^#/ { line = $0; sub(/^# ?/, "", line); buf = (buf == "" ? line : buf "\n" line); next }
		{ buf = "" }
	' "$file_path"
}

# sandbox_help_summary HEADER_TEXT
#
# Prints "name\tdescription" from a stripped header: name is the title line's
# first word (so `pj-sbx-ssh <task-name>` gives `pj-sbx-ssh`), description the
# first non-blank line after it. Prints nothing for an empty header.
sandbox_help_summary() {
	header_text="$1"

	printf '%s\n' "$header_text" | awk '
		NR == 1 { split($0, parts, /[ \t]/); name = parts[1]; next }
		NF == 0 { next }
		{ print name "\t" $0; exit }
	'
}
