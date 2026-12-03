#!/bin/bash
# pj_run_issues_stack_review_test.sh
#
# End-to-end tests for the whole-stack review bin/pj-run-issues sends once a
# stack is drained, and the pj-stack-verify run before it. (Its fix phase is
# in pj_run_issues_stack_fix_test.sh.) Fixture and stub:
# pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# --- the whole-stack review, once the stack is drained ---

project="$(make_stacked_repo stack-review-rejects)"
trunk="$(git -C "$project" branch --show-current)"
STUB_GH_DIR="$STUBS" STUB_STACK_VERDICT=changes-requested run_loop "$project"
assert_exit_code 1 "$rc" "a re-review still requesting changes stops the run with exit 1"
assert_ok "its findings are printed under stak" grep -q -E 'stak +↳ .*STUB_FIX_LAYER1' <<<"$out"
assert_contains "$out" "Layer: w/01-slice" "with the layer that owns each one"
assert_eq "2" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 keeps its issue commit and its fix commit"
assert_eq "2" "$(commits_between "$project" w/01-slice w/02-slice)" "and so does layer 2"
assert_contains "$out" "no second fix wave" "there is no second round of fixes"
assert_contains "$out" "run pj-stack-verify and the pj-review-stack skill yourself" "and the stop says how to finish by hand"

project="$(make_stacked_repo stack-review-nofile)"
STUB_GH_DIR="$STUBS" STUB_STACK_MODE=nofile run_loop "$project"
assert_exit_code 1 "$rc" "a stack review that writes no verdict stops the run"
assert_contains "$out" "issues/reviews/stack.md" "naming the missing verdict file"

# A layer red at verify time but green during the run: the gate fails only on
# layer 1 with nothing staged, which the per-issue gate never sees (the work
# is staged then) but pj-stack-verify does.
project="$(make_stacked_repo stack-verify-red)"
env_log="$fixture_root/stack-verify-red-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project" \
	--test-cmd 'if git diff --cached --quiet && [ "$(git branch --show-current)" = w/01-slice ]; then echo VERIFY_LAYER_RED; exit 1; fi'
assert_exit_code 1 "$rc" "a layer failing pj-stack-verify stops the run with exit 1"
assert_contains "$out" "fails on w/01-slice" "the failing layer is named as the one that fails"
assert_eq "0" "$(count_calls "$env_log" stack)" "no stack review is sent after a failed verify"

# A gate that selects what to run by what changed (pj-affected-tests) finds
# nothing changed on a clean layer checkout, so pj-stack-verify must run it as
# the full sweep. This gate fails only with PJ_TEST_SCOPE=all on layer 1: the
# per-issue gates (no scope) and the sweep (scope all, but on layer 2) pass.
project="$(make_stacked_repo stack-verify-scope)"
env_log="$fixture_root/stack-verify-scope-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project" \
	--test-cmd 'if [ "${PJ_TEST_SCOPE:-}" = all ] && [ "$(git branch --show-current)" = w/01-slice ]; then echo SCOPED_RED; exit 1; fi'
assert_exit_code 1 "$rc" "pj-stack-verify runs each layer's gate as the full sweep (PJ_TEST_SCOPE=all)"
assert_eq "0" "$(count_calls "$env_log" stack)" "so a layer red under the sweep stops the run before the stack review"

# --no-review skips the stack review, a model review like the others, but
# not the per-layer gate, the way it never skips the per-issue gate.
project="$(make_stacked_repo stack-noreview-red)"
STUB_GH_DIR="$STUBS" run_loop "$project" --no-review \
	--test-cmd 'if git diff --cached --quiet && [ "$(git branch --show-current)" = w/01-slice ]; then echo VERIFY_LAYER_RED; exit 1; fi'
assert_exit_code 1 "$rc" "--no-review still runs pj-stack-verify, and a red layer stops the run"
project="$(make_stacked_repo stack-noreview-green)"
env_log="$fixture_root/stack-noreview-green-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project" --no-review
assert_exit_code 0 "$rc" "a green stack under --no-review exits 0"
assert_contains "$out" "all 2 layer(s) pass" "after verifying every layer"
assert_eq "0" "$(count_calls "$env_log" stack)" "but sends no stack review"
assert_contains "$out" "skipping the stack review: --no-review" "and says why"

assert_report
