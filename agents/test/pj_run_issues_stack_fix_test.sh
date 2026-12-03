#!/bin/bash
# pj_run_issues_stack_fix_test.sh
#
# End-to-end tests for the fix phase of bin/pj-run-issues' whole-stack review:
# each blocking finding fixed in the layer that owns it, bottom first, then
# one re-review. Fixture and stub: pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# --- the fix phase: fixed in the owning layer, bottom first, re-reviewed once ---


project="$(make_stacked_repo stack-fix)"
trunk="$(git -C "$project" branch --show-current)"
env_log="$fixture_root/stack-fix-env.log"
fix_logs="$fixture_root/stack-fix-prompts"
mkdir -p "$fix_logs"
stop_log="$fixture_root/stack-fix-stop.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" STUB_STOP_LOG="$stop_log" STUB_FIX_LOG_DIR="$fix_logs" \
	STUB_STACK_VERDICTS="changes-requested approved" run_loop "$project"
assert_exit_code 0 "$rc" "blocking findings fixed in their layers, then re-approved, exit 0"
assert_contains "$(cat "$stop_log")" "stackfix PJ_STOP_TESTS=1" "a stack-review fix runs with the Stop hook armed"
for call in stack testplan; do
	assert_contains "$(cat "$stop_log")" "$call PJ_STOP_TESTS=unset" "the $call session runs without it"
done
assert_eq "w/01-slice w/02-slice" "$(tr '\n' ' ' < "$fix_logs/order" | sed 's/ $//')" "each affected layer is fixed once, bottom first"
assert_eq "2" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 gets exactly one fix commit on top of its issue commit"
assert_eq "2" "$(commits_between "$project" w/01-slice w/02-slice)" "and so does layer 2"
assert_contains "$(git -C "$project" log -1 --format=%B w/01-slice)" "Review: issues/reviews/stack.md" "layer 1's fix commit carries a Review: trailer naming the stack review"
assert_contains "$(git -C "$project" log -1 --format=%B w/02-slice)" "Review: issues/reviews/stack.md" "and so does layer 2's"
assert_ok "layer 2's branch contains layer 1's fix commit (it was rebased upstack)" \
	git -C "$project" merge-base --is-ancestor w/01-slice w/02-slice
assert_eq "2" "$(count_calls "$env_log" stack)" "the stack is reviewed exactly twice: once, then once more after the fixes"
second_verify="$(nth_line_of "$out" "all 2 layer(s) pass" 2)"
second_review="$(nth_line_of "$out" "stub: reviewed the stack" 2)"
assert_ok "pj-stack-verify runs again after the fixes, before the re-review" \
	test "${second_verify:-999999}" -lt "${second_review:-0}"
assert_contains "$(cat "$fix_logs/w_01-slice.prompt")" "STUB_DETAIL_LAYER1" "layer 1's fix prompt holds its own finding"
assert_not_contains "$(cat "$fix_logs/w_01-slice.prompt")" "STUB_DETAIL_LAYER2" "and not layer 2's"
assert_contains "$(cat "$fix_logs/w_02-slice.prompt")" "STUB_DETAIL_LAYER2" "layer 2's fix prompt holds its own finding"
assert_not_contains "$(cat "$fix_logs/w_02-slice.prompt")" "STUB_DETAIL_LAYER1" "and not layer 1's"
assert_not_contains "$(cat "$fix_logs/w_02-slice.prompt")" "STUB_STACK_NOTE" "notes are never handed to a fixer"
assert_eq "w/02-slice" "$(git -C "$project" branch --show-current)" "the run ends on the top layer"
assert_eq "" "$(git -C "$project" status --porcelain)" "with a clean tree"

# A fixer that commits anyway is rewound, so its layer still ends with exactly
# one fix commit -- the one this loop made, with the Review: trailer.
project="$(make_stacked_repo stack-fix-eager)"
trunk="$(git -C "$project" branch --show-current)"
STUB_GH_DIR="$STUBS" STUB_FIX_MODE=eagercommit STUB_STACK_VERDICTS="changes-requested approved" run_loop "$project"
assert_exit_code 0 "$rc" "a fixer that commits anyway doesn't fail the fix phase"
assert_contains "$out" "the fix on w/01-slice was committed despite the instruction not to -- rewinding" "its premature commit is rewound"
assert_eq "2" "$(commits_between "$project" "$trunk" w/01-slice)" "the layer still gets exactly one fix commit"
assert_contains "$(git -C "$project" log -1 --format=%B w/01-slice)" "Review: issues/reviews/stack.md" "and it's the loop's own, with the Review: trailer"

project="$(make_stacked_repo stack-fix-conflict)"
fix_logs="$fixture_root/stack-fix-conflict-prompts"
mkdir -p "$fix_logs"
STUB_GH_DIR="$STUBS" STUB_FIX_LOG_DIR="$fix_logs" STUB_FIX_MODE=conflict \
	STUB_STACK_VERDICTS="changes-requested approved" run_loop "$project"
assert_exit_code 1 "$rc" "a failing gh stack rebase stops the run with exit 1"
assert_contains "$out" "gh stack rebase --upstack --no-trunk" "naming the command that failed"
assert_eq "w/01-slice" "$(tr '\n' ' ' < "$fix_logs/order" | sed 's/ $//')" "before the next layer's fix runs"

# Each bad-owner review also holds a valid layer-1 finding, and would approve
# on a re-review: without the owner check, layer 1 would be fixed, the bad
# finding dropped, and the run would end green.
for mode in nolayer unknown; do
	project="$(make_stacked_repo "stack-fix-$mode")"
	env_log="$fixture_root/stack-fix-$mode-env.log"
	STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" STUB_STACK_VERDICTS="changes-requested approved" \
		STUB_STACK_FINDINGS="$mode" run_loop "$project"
	assert_exit_code 1 "$rc" "a blocking finding with a bad owner ($mode) stops the run"
	assert_eq "0" "$(count_calls "$env_log" stackfix)" "before any fix agent runs ($mode)"
	assert_eq "1" "$(count_calls "$env_log" stack)" "and before any re-review ($mode)"
	case "$mode" in
		nolayer) assert_contains "$out" "'STUB_ORPHAN_FINDING' has no 'Layer:' line" "the stop names the finding with no owner" ;;
		unknown) assert_contains "$out" "names 'w/99-missing', which isn't a branch of this stack" "the stop names the unknown owner" ;;
	esac
done

project="$(make_stacked_repo stack-fix-none)"
env_log="$fixture_root/stack-fix-none-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" STUB_STACK_VERDICT=changes-requested STUB_STACK_FINDINGS=none run_loop "$project"
assert_exit_code 1 "$rc" "changes requested with no blocking finding stops the run"
assert_contains "$out" "names no [blocking] finding" "and says so"
assert_eq "0" "$(count_calls "$env_log" stackfix)" "without running a fixer"

# A gate that goes red only once layer 1's fix exists: every earlier gate,
# the sweep and pj-stack-verify run before any fix and pass.
project="$(make_stacked_repo stack-fix-red-gate)"
fix_logs="$fixture_root/stack-fix-red-gate-prompts"
mkdir -p "$fix_logs"
STUB_GH_DIR="$STUBS" STUB_FIX_LOG_DIR="$fix_logs" STUB_STACK_VERDICTS="changes-requested approved" \
	run_loop "$project" --test-cmd 'test ! -f stub-fix-w_01-slice.txt'
assert_exit_code 1 "$rc" "a red gate after a fix stops the run"
assert_contains "$out" "is failing after the fix on w/01-slice" "naming the layer whose fix broke it"
assert_eq "w/01-slice" "$(tr '\n' ' ' < "$fix_logs/order" | sed 's/ $//')" "before the next layer's fix"

assert_report
