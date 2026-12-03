#!/bin/sh
# check.sh DOTFILES_DIR
#
# The non-interactive half of dotfiles-test-install (`--check`): runs
# DOTFILES_DIR/install.sh twice against the current $HOME, then asserts that
# the result is what a working install looks like. Prints a PASS:/FAIL: line
# per check and exits non-zero if any check failed.
#
# Meant to run inside the throwaway container as the sandbox user, whose $HOME
# exists only there. It runs install.sh against whatever $HOME it is given, so
# never run it on a real machine with your real $HOME.

if [ "$#" -ne 1 ] || [ ! -f "$1/install.sh" ]; then
	echo "usage: check.sh DOTFILES_DIR (a checkout containing install.sh)" >&2
	exit 2
fi

DOTFILES_DIR="$(cd -P "$1" && pwd)"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-check.XXXXXX")" || exit 1
failures=0

pass() { echo "PASS: $1"; }
fail() {
	echo "FAIL: $1"
	failures=$((failures + 1))
}

# check NAME COMMAND...
#
# Passes NAME if COMMAND succeeds, fails it otherwise.
check() {
	_check_name="$1"
	shift
	if "$@"; then pass "$_check_name"; else fail "$_check_name"; fi
}

# count_backups
#
# Echoes how many *.dotfiles-backup.* files and directories exist under $HOME
# (the checkout itself excluded).
count_backups() {
	find "$HOME" -path "$DOTFILES_DIR" -prune -o -name '*.dotfiles-backup.*' -print 2>/dev/null | wc -l | tr -d ' '
}

# links_into_repo PATH
#
# Succeeds if PATH is a symlink whose target lies inside the checkout.
links_into_repo() {
	[ -L "$1" ] || return 1
	case "$(readlink "$1")" in
		"$DOTFILES_DIR"/*) return 0 ;;
	esac
	return 1
}

# run_install LABEL
#
# Runs install.sh from the checkout, streaming its output, and records its
# exit status in $install_status.
run_install() {
	echo "=== install.sh ($1) ==="
	(cd "$DOTFILES_DIR" && ./install.sh)
	install_status=$?
	echo "=== install.sh ($1) exited $install_status ==="
	echo
}

run_install "1st run"
if [ "$install_status" -eq 0 ]; then
	pass "first install.sh run exits 0"
else
	fail "first install.sh run exits 0 (got $install_status)"
fi

backups_before="$(count_backups)"
run_install "2nd run"
if [ "$install_status" -eq 0 ]; then
	pass "second install.sh run exits 0"
else
	fail "second install.sh run exits 0 (got $install_status)"
fi
backups_after="$(count_backups)"
if [ "$backups_after" -eq "$backups_before" ]; then
	pass "second install.sh run makes no new *.dotfiles-backup.* files"
else
	fail "second install.sh run makes no new *.dotfiles-backup.* files ($backups_before before, $backups_after after)"
	find "$HOME" -path "$DOTFILES_DIR" -prune -o -name '*.dotfiles-backup.*' -print 2>/dev/null | sed 's/^/    /'
fi

echo "=== checks ==="

check "~/.zshrc is a symlink into the repo" links_into_repo "$HOME/.zshrc"
check "~/.vim is a symlink into the repo" links_into_repo "$HOME/.vim"

if git config --global --get-all include.path 2>/dev/null |
	grep -qxF "$DOTFILES_DIR/git/gitconfig.partial"; then
	pass "git include.path lists git/gitconfig.partial"
else
	fail "git include.path lists git/gitconfig.partial (got: $(git config --global --get-all include.path 2>&1 | tr '\n' ' '))"
fi

# --includes: the alias lives in git/gitconfig.partial, reached through the
# include above, and `git config --global` doesn't follow includes without it.
if git config --global --includes alias.up 2>/dev/null | grep -qF -- '--rebase-merges'; then
	pass "git alias.up contains --rebase-merges"
else
	fail "git alias.up contains --rebase-merges (got: $(git config --global --includes alias.up 2>&1))"
fi

# Interactive zsh with no terminal: anything on stderr is a startup error
# (a module failing to source, a missing command, a bad option).
zsh -ic exit </dev/null >"$LOG_DIR/zsh.out" 2>"$LOG_DIR/zsh.err"
zsh_status=$?
if [ "$zsh_status" -eq 0 ] && [ ! -s "$LOG_DIR/zsh.err" ]; then
	pass "zsh -ic exit starts without error output"
else
	fail "zsh -ic exit starts without error output (exit $zsh_status)"
	sed 's/^/    /' "$LOG_DIR/zsh.err"
fi

missing_skills=""
skill_count=0
for skill_dir in "$DOTFILES_DIR"/agents/skills/*/; do
	[ -f "$skill_dir/SKILL.md" ] || continue
	skill_count=$((skill_count + 1))
	skill_name="$(basename "$skill_dir")"
	[ -f "$HOME/.claude/skills/$skill_name/SKILL.md" ] || missing_skills="$missing_skills $skill_name"
done
if [ "$skill_count" -gt 0 ] && [ -z "$missing_skills" ]; then
	pass "~/.claude/skills has the repo's $skill_count skill(s)"
else
	fail "~/.claude/skills has the repo's skills (repo has $skill_count; missing:${missing_skills:- none})"
fi

if ! command -v python3 >/dev/null 2>&1; then
	fail "~/.claude/settings.json is valid JSON with hooks (python3 not installed to check it)"
elif python3 -c '
import json, sys
with open(sys.argv[1]) as handle:
    settings = json.load(handle)
sys.exit(0 if settings.get("hooks") else 1)
' "$HOME/.claude/settings.json" 2>"$LOG_DIR/settings.err"; then
	pass "~/.claude/settings.json is valid JSON with hooks"
else
	fail "~/.claude/settings.json is valid JSON with hooks"
	sed 's/^/    /' "$LOG_DIR/settings.err"
fi

if command -v vim >/dev/null 2>&1; then
	vim -es -c qa </dev/null >"$LOG_DIR/vim.out" 2>&1
	vim_status=$?
	if [ "$vim_status" -eq 0 ] && [ ! -s "$LOG_DIR/vim.out" ]; then
		pass "vim -es -c qa exits cleanly"
	else
		fail "vim -es -c qa exits cleanly (exit $vim_status)"
		sed 's/^/    /' "$LOG_DIR/vim.out"
	fi
else
	echo "SKIP: vim not installed -- vim -es -c qa not checked"
fi

rm -rf "$LOG_DIR"

echo
if [ "$failures" -eq 0 ]; then
	echo "check.sh: all checks passed"
else
	echo "check.sh: $failures check(s) failed" >&2
	exit 1
fi
