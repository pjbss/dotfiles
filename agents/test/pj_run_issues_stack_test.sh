#!/bin/bash
# pj_run_issues_stack_test.sh
#
# End-to-end tests for bin/pj-run-issues' stack mode, up to a drained stack:
# its refusals, where a fresh stack starts, resuming one, and a failing gh
# stack call. (The plain two-layer run is in pj_run_issues_stack_handoff_test.sh,
# beside the handoff it ends with.) Fixture and stub: pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# --- refusals, all before any claude invocation ---

project="$(make_stacked_repo stack-draft "draft")"
env_log="$fixture_root/stack-draft-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project"
assert_exit_code 1 "$rc" "a stacked issue whose plan is a draft is refused"
assert_contains "$out" "isn't approved" "the refusal says the plan needs approving"
assert_not_ok "no claude invocation happened before the draft-plan refusal" test -s "$env_log"

project="$(make_stacked_repo stack-detached)"
git -C "$project" checkout -q --detach
env_log="$fixture_root/stack-detached-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project" --on-current
assert_exit_code 1 "$rc" "a fresh --on-current stacked run on a detached HEAD is refused"
assert_contains "$out" "detached" "the refusal says HEAD is detached"
assert_not_ok "no claude invocation happened before the detached-HEAD refusal" test -s "$env_log"

# A new stack starts on the plan's trunk, so the trunk has to be a local
# branch: a sandbox clone may only have it as origin/<trunk>.
project="$(make_stacked_repo stack-no-trunk)"
sed -i.bak 's/^Trunk: .*/Trunk: not-here/' "$project/issues/plan.md" && rm "$project/issues/plan.md.bak"
env_log="$fixture_root/stack-no-trunk-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project"
assert_exit_code 1 "$rc" "a stacked run whose trunk isn't a local branch is refused"
assert_contains "$out" "'not-here', isn't a local branch" "the refusal names the missing trunk"
assert_contains "$out" "--on-current" "and offers building on the checked-out branch instead"
assert_not_ok "no claude invocation happened before the missing-trunk refusal" test -s "$env_log"
assert_eq "" "$(gh_log "$project" | grep -v -e '--version' || true)" "and no gh stack call was made"

# A layer branch can't be created under a path that is already a branch:
# git refuses w/01-slice while a branch named `w` exists. Most likely when
# the stack is built on a worktree branch the plan's prefix was named after.
project="$(make_stacked_repo stack-prefix-clash)"
git -C "$project" branch w
env_log="$fixture_root/stack-prefix-clash-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project"
assert_exit_code 1 "$rc" "a layer branch nested under an existing branch is refused"
assert_contains "$out" "w/01-slice" "the refusal names the layer branch"
assert_contains "$out" "'w'" "and the branch in its way"
assert_contains "$out" "prefix" "and says to change the plan's branch prefix"
assert_not_ok "no claude invocation happened before the prefix-clash refusal" test -s "$env_log"
assert_eq "" "$(gh_log "$project" | grep -v -e '--version' || true)" "and no gh stack call was made"

# --- a fresh stack off the plan's trunk ---
#
# A sandbox worktree already has its own branch. The stack still starts on
# the plan's trunk, where it gets published; if the checked-out branch has
# commits of its own, the run says they're left out.


project="$(make_prework_repo stack-default-trunk)"
trunk="$(sed -n 's/^Trunk: //p' "$project/issues/plan.md")"
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 0 "$rc" "a fresh stacked run off the plan's trunk runs to completion"
calls="$(gh_log "$project")"
assert_contains "$calls" "stack init --base $trunk w/01-slice" "layer 1 is created on the plan's trunk, not the checked-out branch"
assert_eq "1" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 gets exactly one commit on the trunk"
assert_not_ok "the checked-out branch's own commit isn't in the stack" \
	git -C "$project" merge-base --is-ancestor elsewhere w/02-slice
assert_contains "$out" "elsewhere, the checked-out branch, has 1 commit(s) that $trunk doesn't" "the run says what it leaves out"
assert_contains "$out" "--on-current builds on elsewhere instead" "and how to build on it instead"
handoff="$(printf '%s\n' "$out" | sed -n '/the stack is built/,$p')"
assert_not_contains "$handoff" "gh stack init" "the handoff has nothing to re-point"

# --on-current builds on the checked-out branch, and the handoff says how to
# point the stack at the plan's trunk before publishing.

project="$(make_prework_repo stack-off-trunk)"
trunk="$(sed -n 's/^Trunk: //p' "$project/issues/plan.md")"
STUB_GH_DIR="$STUBS" run_loop "$project" --on-current
assert_exit_code 0 "$rc" "a fresh --on-current stacked run off the plan's trunk runs to completion"
calls="$(gh_log "$project")"
assert_contains "$calls" "stack init --base elsewhere w/01-slice" "layer 1 is created on the checked-out branch"
assert_eq "1" "$(commits_between "$project" elsewhere w/01-slice)" "layer 1 gets exactly one commit on top of it"
assert_contains "$out" "reviewing the whole stack, elsewhere...w/02-slice" "the stack review covers only the layers, from the branch they were built on"
handoff="$(printf '%s\n' "$out" | sed -n '/the stack is built/,$p')"
assert_contains "$handoff" "built on elsewhere" "the handoff says what the stack was built on"
assert_contains "$handoff" "gh stack unstack --local" "and how to point it at the plan's trunk: drop the old record"
assert_contains "$handoff" "gh stack init --base $trunk w/01-slice w/02-slice" "then adopt the layers onto the trunk"
assert_ok "dropping the record comes before adopting the layers" \
	test "$(line_of "$handoff" "unstack --local")" -lt "$(line_of "$handoff" "init --base $trunk")"
assert_contains "$handoff" "1 commit(s) that $trunk doesn't" "and warns that layer 1's pull request carries the branch's own commit"

# A worktree branch level with the trunk (the usual sandbox placeholder)
# leaves nothing out, so the run has nothing to warn about.

project="$(make_stacked_repo stack-level-branch)"
trunk="$(git -C "$project" branch --show-current)"
git -C "$project" checkout -q -b placeholder
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 0 "$rc" "a fresh stacked run on a branch level with the trunk runs to completion"
calls="$(gh_log "$project")"
assert_contains "$calls" "stack init --base $trunk w/01-slice" "layer 1 is created on the plan's trunk, not the placeholder"
assert_not_contains "$out" "won't be in the stack" "and nothing is reported as left out"
assert_eq "1" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 gets exactly one commit on the trunk"
handoff="$(printf '%s\n' "$out" | sed -n '/the stack is built/,$p')"
assert_not_contains "$handoff" "gh stack init" "the handoff has nothing to re-point"

no_gh="$fixture_root/no-gh-stack"
mkdir -p "$no_gh"
printf '#!/bin/sh\necho "unknown command \\"stack\\" for \\"gh\\"" >&2\nexit 1\n' > "$no_gh/gh"
chmod +x "$no_gh/gh"
project="$(make_stacked_repo stack-no-gh)"
env_log="$fixture_root/stack-no-gh-env.log"
STUB_GH_DIR="$no_gh" STUB_ENV_LOG="$env_log" run_loop "$project"
assert_exit_code 1 "$rc" "a stacked run without gh stack is refused"
assert_contains "$out" "gh-stack" "the refusal names the missing extension"
assert_not_ok "no claude invocation happened before the missing-extension refusal" test -s "$env_log"

# --- resuming on an existing stack ---

project="$(make_stacked_repo stack-resume)"
trunk="$(git -C "$project" branch --show-current)"
(
	cd "$project"
	PATH="$STUBS:$PATH"
	gh stack init --base "$trunk" w/01-slice >/dev/null </dev/null
	echo "layer 1" > layer1.txt && git add layer1.txt && git commit -q -m "Implement 001-slice"
	mkdir -p issues/done && mv issues/001-slice.md issues/done/
	sed -i.bak 's/^- \[ \]/- [x]/' issues/done/001-slice.md && rm issues/done/001-slice.md.bak
	gh stack add w/02-slice >/dev/null </dev/null
	# Resumed from the worktree's own branch, which isn't in the stack, as a
	# sandbox run is: the trunk can't be checked out in a worktree. Layer 2's
	# branch is somewhere other than HEAD, so the one-commit check has to
	# count from the branch it lands on, or layer 1's commit would be folded
	# into layer 2's.
	git checkout -q -b placeholder "$trunk"
)
setup_calls="$(gh_log "$project" | wc -l | tr -d ' ')"
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 0 "$rc" "a resumed stacked run completes"
resumed_calls="$(gh_log "$project" | sed "1,${setup_calls}d")"
assert_not_contains "$resumed_calls" "stack init" "resuming makes no init call"
assert_not_contains "$resumed_calls" "stack add" "and no add call for a branch the stack already has"
assert_eq "w/02-slice" "$(git -C "$project" branch --show-current)" "layer 2's existing branch is checked out"
assert_eq "1" "$(commits_between "$project" w/01-slice w/02-slice)" "and layer 2 is committed there, once"
assert_ok "layer 2 still sits on layer 1's commit, rather than folding it in" \
	git -C "$project" merge-base --is-ancestor w/01-slice w/02-slice
assert_not_contains "$out" "rewinding" "checking out an existing layer isn't mistaken for a premature commit"

# A run stopped by --max-issues, resumed from the branch it started on: layer
# 2 doesn't exist yet, and the stack layer 1 began is the one to build on.
project="$(make_stacked_repo stack-resume-capped)"
trunk="$(git -C "$project" branch --show-current)"
git -C "$project" checkout -q -b placeholder
env_log="$fixture_root/stack-resume-capped-env.log"
STUB_GH_DIR="$STUBS" STUB_ENV_LOG="$env_log" run_loop "$project" --max-issues 1
assert_exit_code 0 "$rc" "the first, capped run builds layer 1"
assert_exit_code 0 "$rc" "a stacked run stopped by --max-issues still exits 0"
assert_eq "0" "$(count_calls "$env_log" stack)" "it sends no stack review while plan issues are open"
assert_contains "$out" "still has open issues" "and says that's why"
# The stub implementer doesn't tick its criteria off, as pj-tdd does.
sed -i.bak 's/^- \[ \]/- [x]/' "$project/issues/done/001-slice.md" && rm "$project/issues/done/001-slice.md.bak"
git -C "$project" checkout -q placeholder
setup_calls="$(gh_log "$project" | wc -l | tr -d ' ')"
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 0 "$rc" "the run resumed from the worktree's branch completes"
resumed_calls="$(gh_log "$project" | sed "1,${setup_calls}d")"
assert_not_contains "$resumed_calls" "stack init" "it starts no second stack"
assert_contains "$resumed_calls" "stack add w/02-slice" "it adds layer 2 to the existing stack"
assert_eq "1" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 keeps its one commit"
assert_eq "1" "$(commits_between "$project" w/01-slice w/02-slice)" "layer 2 is one commit on top of layer 1"

# --- a gh stack call that fails ---

project="$(make_stacked_repo stack-add-fails)"
trunk="$(git -C "$project" branch --show-current)"
git -C "$project" branch w/02-slice
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 1 "$rc" "a failing gh stack add stops the run with exit 1"
assert_contains "$out" "gh stack add w/02-slice" "the stop names the command that failed"
assert_eq "1" "$(commits_between "$project" "$trunk" w/01-slice)" "layer 1 was committed before the failure"
assert_eq "0" "$(commits_between "$project" "$trunk" w/02-slice)" "nothing was committed for layer 2"
assert_not_ok "layer 2 was never implemented" test -f "$project/stub-work-002-slice.txt"

# --- unstacked queues never touch gh ---

project="$(make_repo stack-unstacked 2)"
STUB_GH_DIR="$STUBS" run_loop "$project"
assert_exit_code 0 "$rc" "an unstacked queue runs as before with the stub gh on PATH"
assert_eq "" "$(gh_log "$project")" "an unstacked queue makes no gh calls at all"


assert_report
