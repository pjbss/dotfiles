#!/bin/sh
# pj-hook-stop-tests.sh
#
# Stop hook. Refuses to let a session finish while the test gate is red: exit 2
# prevents the stop and hands the failure output back to the model, so it keeps
# working instead of reporting done over a broken suite.
#
# This is the gate that makes an unattended run trustworthy. Everything else in
# the loop is about *what* gets built; this is the one thing standing between
# "the agent said it finished" and "the tests actually pass".
#
# Opt-in via PJ_STOP_TESTS=1, which bin/pj-run-issues sets for its own child
# processes. It must not be on by default for interactive sessions: holding a
# person's session hostage over a test that was already failing when they sat
# down -- or one unrelated to what they just asked about -- is how a safety gate
# earns itself a permanent `disableAllHooks`.
#
# The gate runs to completion within the Stop hook's timeout in settings.json,
# so that timeout has to exceed the slowest suite it gates.
#
# The gate is PJ_TEST_CMD: a command, run with `sh -c` from PJ_PROJECT_ROOT (or
# the session's own working directory when that isn't set). A command rather
# than a directory is what lets one gate span several packages of a monorepo,
# e.g. `make -C backend test && make -C frontend test`. A PJ_PROJECT_ROOT that
# doesn't exist skips the gate rather than running the command somewhere else.
#
# Without PJ_TEST_CMD, the gate is the project's own test command in the
# session's working directory, resolved as pj-hook-session-start.sh announces
# it: an executable ./.pj/test, else `make test`. A project with neither is
# silently skipped rather than treated as passing or failing, since this hook
# is synced to every project.
#
# One block per stop, never a loop: when the payload's stop_hook_active is
# true, this stop follows one a Stop hook already refused, so it is allowed
# without re-running the suite. That flag belongs to the session, so a session
# that dies mid-retry can't leave anything behind that waves through the next
# session's first red run.
#
# A stop over a tree the gate already passed on is let through without
# re-running it. A session stops many times, often having changed nothing
# since the last stop (a question answered, a plan discussed), and a suite
# that takes minutes would otherwise be paid for on every one of them. Inside
# a git work tree, a green run records a key for what it tested -- HEAD, the
# diff against it, every untracked file's name and content, and the gate
# command and directory -- in the git dir's pj-last-green; a stop whose key
# matches skips the gate. Only green runs are recorded, so a red tree is
# always re-run, and outside git there is no key, so nothing is ever skipped.

set -eu

[ "${PJ_STOP_TESTS:-}" = "1" ] || exit 0

. "$(dirname "$0")/pj-hook-lib.sh"

# Line 1: stop_hook_active as 1/0. Line 2 on: cwd.
parsed="$(python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    data = {}
print("1" if data.get("stop_hook_active") is True else "0")
print(data.get("cwd") or "")
' 2>/dev/null || true)"
stop_hook_active="$(printf '%s\n' "$parsed" | sed -n 1p)"
cwd="$(printf '%s\n' "$parsed" | sed -n '2,$p')"

if [ "$stop_hook_active" = "1" ]; then
	echo "pj-hook-stop-tests: this stop already follows a refused one -- letting the session stop without re-running the gate. If the suite was red, do not treat this work as finished." >&2
	exit 0
fi

if [ -n "${PJ_TEST_CMD:-}" ]; then
	gate_dir="${PJ_PROJECT_ROOT:-$cwd}"
else
	gate_dir="$cwd"
fi

# Skipping beats falling back to whatever directory this hook happens to have
# been started in: a gate run against the wrong project would gate the session
# on a suite that never sees the code it wrote.
[ -z "$gate_dir" ] || cd "$gate_dir" 2>/dev/null || exit 0

if [ -n "${PJ_TEST_CMD:-}" ]; then
	gate_cmd="$PJ_TEST_CMD"
else
	gate_cmd="$(pj_hook_project_test_cmd)"
	[ -n "$gate_cmd" ] || exit 0
fi

# tree_key -- prints a hash of everything the gate's verdict depends on, or
# fails outside a git work tree (or if any part of it can't be read), in which
# case the gate always runs. Untracked files are hashed by content through
# git, since a new test file the suite discovers is as much a change as an
# edit to a tracked one. Read from the top of the work tree, not the gate's
# directory: a gate run in one package of a monorepo can still read files
# outside it. Always called in a command substitution, so its cd is its own.
tree_key() {
	tk_dir="$(pwd -P)"
	tk_top="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$tk_top" ] || return 1
	cd "$tk_top" || return 1
	tk_head="$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
	tk_diff="$(git diff HEAD --binary 2>/dev/null || git diff --cached --binary)" || return 1
	tk_untracked="$(git -c core.quotePath=false ls-files -o --exclude-standard)" || return 1
	tk_untracked_hashes=""
	if [ -n "$tk_untracked" ]; then
		tk_untracked_hashes="$(printf '%s\n' "$tk_untracked" | git hash-object --stdin-paths)" || return 1
	fi
	printf 'cmd %s\ndir %s\nscope %s\nhead %s\n%s\n%s\n%s\n' \
		"$gate_cmd" "$tk_dir" "${PJ_TEST_SCOPE:-}" "$tk_head" \
		"$tk_diff" "$tk_untracked" "$tk_untracked_hashes" |
		git hash-object --stdin
}

last_green=""
key=""
if key="$(tree_key)" && [ -n "$key" ]; then
	last_green="$(git rev-parse --git-dir)/pj-last-green"
	if [ "$(cat "$last_green" 2>/dev/null || true)" = "$key" ]; then
		exit 0
	fi
fi

if output="$(sh -c "$gate_cmd" 2>&1)"; then
	# Recorded under the key computed before the run: that is the tree the
	# gate actually passed on.
	[ -z "$last_green" ] || printf '%s\n' "$key" 2>/dev/null >"$last_green" || true
	exit 0
fi

{
	echo "pj-hook-stop-tests: '$gate_cmd' is failing -- not finishing yet."
	echo
	printf '%s\n' "$output" | tail -40
	echo
	echo "Fix the failures above, then stop. If a failure is pre-existing and unrelated to this work, say so explicitly rather than leaving it unmentioned."
} >&2

exit 2
