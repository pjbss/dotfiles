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

if output="$(sh -c "$gate_cmd" 2>&1)"; then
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
