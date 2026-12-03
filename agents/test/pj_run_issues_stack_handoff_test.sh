#!/bin/bash
# pj_run_issues_stack_handoff_test.sh
#
# End-to-end tests for bin/pj-run-issues' stack mode run to the end: an
# approved two-layer stack, built, reviewed as a whole, and handed off with
# its test plan finalized -- and the ways that handoff can go wrong. Fixture
# and stub: pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# --- a two-layer stack, from the trunk, through to its handoff ---
#
# One run serves every check of an approved stack below: how its layers are
# built, the whole-stack review, and the handoff. Its quality reviews and its
# stack review each carry a note, which approve all the same.

project="$(make_stacked_repo stack-fresh)"
trunk="$(git -C "$project" branch --show-current)"
env_log="$fixture_root/stack-fresh-env.log"
prompt_log="$fixture_root/stack-fresh-prompts.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" STUB_PROMPT_LOG="$prompt_log" \
	STUB_QUALITY_SEVERITY=note STUB_STACK_FINDINGS=notes run_loop "$project"
assert_exit_code 0 "$rc" "a two-layer stacked queue runs to completion"
calls="$(gh_log "$project")"
assert_contains "$calls" "stack init --base $trunk w/01-slice" "layer 1's branch is created with init on the trunk"
assert_contains "$calls" "stack top" "layer 2 first moves to the top of the stack"
assert_contains "$calls" "stack add w/02-slice" "and adds its branch there"
assert_eq "1" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 gets exactly one commit"
assert_eq "1" "$(commits_between "$project" w/01-slice w/02-slice)" "layer 2 gets exactly one commit, on top of layer 1"
assert_ok "layer 2's branch contains layer 1's commit" git -C "$project" merge-base --is-ancestor w/01-slice w/02-slice
assert_eq "w/02-slice" "$(git -C "$project" branch --show-current)" "the run ends on the top layer"
assert_eq "" "$(printf '%s\n' "$calls" | grep -v '\[stdin:/dev/null\]$' || true)" \
	"every gh call the loop made had stdin from /dev/null"

# --- the whole-stack review, once the stack is drained ---

assert_exit_code 0 "$rc" "a drained stack with an approving stack review exits 0"
assert_eq "1" "$(count_calls "$env_log" stack)" "the stack review runs once, in its own invocation"
assert_ok "its verdict goes to issues/reviews/stack.md, named after the plan" test -f "$project/issues/reviews/stack.md"
verify_line="$(line_of "$out" "all 2 layer(s) pass")"
review_line="$(line_of "$out" "stub: reviewed the stack")"
assert_ok "pj-stack-verify runs on every layer before the stack review" test "${verify_line:-999999}" -lt "${review_line:-0}"
assert_ok "the stack reviewer's lines are labeled stak" grep -q -E 'stak +.*stub: reviewed the stack' <<<"$out"
assert_exit_code 0 "$rc" "a stack review with only notes approves the run"
assert_eq "0" "$(count_calls "$env_log" stackfix)" "and no fix agent runs"

# --- the handoff: the test plan finalized, then what to verify and publish ---

assert_exit_code 0 "$rc" "an approved stack ends the run with exit 0"
assert_exit_code 0 "$rc" "a stack whose quality reviews carry notes still completes"
assert_ok "each layer's row counts the notes its reviews carried" \
	grep -q -E "^ +1 +w/01-slice .*quality: approved +\(1 note\(s\)" <<<"$out"
assert_eq "1" "$(count_calls "$env_log" testplan)" "the test plan is finalized once, in its own invocation"
last_stack="$({ grep -n '^stack ' "$env_log" || true; } | tail -1 | cut -d: -f1)"
finalize="$({ grep -n '^testplan ' "$env_log" || true; } | head -1 | cut -d: -f1)"
assert_ok "after the last stack-review prompt" test "${finalize:-0}" -gt "${last_stack:-999999}"
assert_contains "$(cat "$prompt_log")" "pj-write-test-plan skill in finalize mode on issues/test-plan-stub.md" "naming the test plan the plan's header names"
assert_ok "the test plan ends up final" grep -q '^Status: final' "$project/issues/test-plan-stub.md"
assert_eq "" "$(git -C "$project" status --porcelain)" "finalizing leaves the tree clean"
handoff="$(printf '%s\n' "$out" | sed -n '/the stack is built/,$p')"
w1="$(git -C "$project" rev-parse --short w/01-slice)"
w2="$(git -C "$project" rev-parse --short w/02-slice)"
assert_ok "the handoff lists layer 1 with its branch, commit and both verdicts" \
	grep -q -E "^ +1 +w/01-slice +$w1 +spec: approved +quality: approved" <<<"$handoff"
assert_ok "and layer 2" grep -q -E "^ +2 +w/02-slice +$w2 +spec: approved +quality: approved" <<<"$handoff"
assert_ok "bottom to top" test "$(line_of "$handoff" "w/01-slice")" -lt "$(line_of "$handoff" "w/02-slice")"
assert_contains "$handoff" "issues/reviews/stack.md" "the handoff names the stack review"
assert_contains "$handoff" "every layer passes" "and that pj-stack-verify passed on every layer"
assert_contains "$handoff" "issues/test-plan-stub.md" "and the test plan"
assert_contains "$handoff" "MT-1" "with its manual cases"
assert_contains "$handoff" "EC-1" "and charters"
assert_contains "$handoff" "gh stack submit" "and the next command, publishing"
assert_not_contains "$handoff" "gh stack init" "inside a sandbox, nothing needs recreating on the host: the stack's record is in the shared git directory"
assert_contains "$handoff" "pj-sbx-publish" "and it points at the host-side publish command"
assert_not_contains "$out" "review the branch one commit at a time" "the unstacked ending isn't printed too"

project="$(make_stacked_repo stack-handoff-host)"
RUN_MARKER="$fixture_root/no-sandbox-here" STUB_GH_DIR="$STUBS" run_loop "$project" --force
assert_exit_code 0 "$rc" "a stacked run outside a sandbox (--force) also completes"
assert_contains "$out" "gh stack submit" "it still hands off"
assert_not_contains "$out" "gh stack init" "but without any re-init line"
assert_not_contains "$out" "pj-sbx-publish" "or the sandbox's publish pointer"

project="$(make_stacked_repo stack-handoff-dirty)"
STUB_GH_DIR="$STUBS" STUB_TESTPLAN_MODE=dirty run_loop "$project"
assert_exit_code 1 "$rc" "a finalize that changes the repository stops the run"
assert_contains "$out" "changed the repository" "and says so"

project="$(make_stacked_repo stack-no-test-plan)"
sed -i.bak '/^Test plan:/d' "$project/issues/plan.md" && rm -f "$project/issues/plan.md.bak"
env_log="$fixture_root/stack-no-test-plan-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project"
assert_exit_code 1 "$rc" "a plan with no Test plan: line is refused"
assert_contains "$out" "no 'Test plan:' line" "naming what's missing"
assert_not_ok "before any claude invocation" test -s "$env_log"

project="$(make_stacked_repo stack-handoff-draft)"
STUB_GH_DIR="$STUBS" STUB_TESTPLAN_MODE=draft run_loop "$project"
assert_exit_code 1 "$rc" "a finalize that leaves the test plan a draft stops the run"
assert_contains "$out" "isn't final" "and says so"

docs_color="$(phase_color_of docs)"
assert_eq "$(printf '\033[1m\033[32m')" "$docs_color" "docs is bold green in phase_color"
for label in tdd rev qual stak fix gate git loop; do
	assert_ok "docs' color differs from $label's" test "$docs_color" != "$(phase_color_of "$label")"
done

stak_color="$(phase_color_of stak)"
assert_eq "$(printf '\033[1m\033[36m')" "$stak_color" "stak is bold cyan in phase_color"
for label in tdd rev qual fix gate git loop; do
	assert_ok "stak's color differs from $label's" test "$stak_color" != "$(phase_color_of "$label")"
done

# --- docs ---

assert_contains "$readme_flat" "stack mode" "the README describes stack mode"
assert_contains "$readme_flat" "gh stack init --base" "including how it creates the first layer"
assert_contains "$header_flat" "Stack mode" "the script header describes stack mode"
assert_contains "$header_flat" "isn't approved" "and its refusals"
assert_contains "$readme_flat" "pj-review-stack" "the README describes the whole-stack review"
assert_contains "$readme_flat" "in the layer that owns it" "and its fix phase"
assert_contains "$header_flat" "exactly one re-review" "the script header describes the fix phase"
assert_contains "$header_flat" "handoff" "the script header describes the handoff"
step5="$(sed -n '/^\*\*5\. /,/^\*\*6\. /p' "$DOTFILES_HOME/README" | tr '\n' ' ')"
assert_contains "$step5" "handoff" "README step 5 describes the handoff"
assert_contains "$step5" "gh stack submit" "and that publishing is the human's gh stack submit"
assert_not_contains "$readme_flat" "\`issues/manual-tests.md\` is what connects them" "the README intro points at the test plan for planned work"
assert_contains "$header_flat" "pj-review-stack" "and so does the script header"

assert_report
