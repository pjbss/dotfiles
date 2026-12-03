#!/bin/bash
# pj_run_issues_gate_test.sh
#
# End-to-end tests for how bin/pj-run-issues finds its project and its test
# gate -- a nested project, a nested or ambiguous suite, --test-cmd, a
# project-owned .pj/test -- and for a red gate stopping the run. Fixture and
# stub: pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# === the project is the cwd, not the repo root ==============================

# A monorepo package: the git root holds nothing of its own.
project="$(make_repo nested 2 app)"
run_loop "$project"
assert_exit_code 0 "$rc" "a project in a subdirectory of the repo runs from where it is"
assert_ok "the work lands in the project directory" test -f "$project/stub-work-001-slice.txt"
assert_ok "the issues consumed are the project's own" test -f "$project/issues/done/002-slice.md"
assert_eq "3" "$(git -C "$project" log --oneline | wc -l | tr -d ' ')" \
	"a nested project still gets exactly one commit per issue"

run_loop "$fixture_root/nested"
assert_exit_code 1 "$rc" "the repo root of a nested project is not itself a project"
assert_contains "$out" "not the repository root" \
	"the refusal explains that the loop anchors on the directory it was run from"

# === finding the gate =======================================================

# The PRD and issues sit at the top, where the paths written in them resolve,
# while the suite belongs to one subproject -- the shape that used to fail the
# preflight outright.
#
# PJ_TEST_DIR is set on the way in to prove it is dropped rather than passed
# through: the loop's own parent may well be another run that still sets it.
project="$(make_repo autodiscover 1 "" backend)"
env_log="$fixture_root/autodiscover-env.log"
STUB_ENV_LOG="$env_log" PJ_TEST_DIR="$fixture_root/stale" run_loop "$project"
assert_exit_code 0 "$rc" "a single nested 'make test' target is found without being named"
assert_contains "$out" "gating on 'make -C backend test'" \
	"the run says which command it settled on"
assert_contains "$out" "make -C backend test ... " \
	"the gate's progress line names the command it is about to run"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_CMD=make -C backend test" \
	"the Stop hook is handed the same command, so the red-test gate isn't silently skipped"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_PROJECT_ROOT=$project" \
	"the Stop hook is told where to run it from"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_DIR=unset" \
	"no invocation receives PJ_TEST_DIR, even when the loop itself was given one"
assert_contains "$(cat "$env_log")" "commit PJ_TEST_DIR=unset PJ_TEST_CMD=make -C backend test PJ_PROJECT_ROOT=$project" \
	"the commit invocation gets PJ_TEST_CMD and PJ_PROJECT_ROOT, and no PJ_TEST_DIR"
assert_eq "0" "$(grep -vc "PJ_TEST_DIR=unset PJ_TEST_CMD=make -C backend test PJ_PROJECT_ROOT=$project PJ_RUN_ISSUES=1\$" "$env_log" || true)" \
	"no invocation of any kind gets a different environment"

# Every call path, not just the implementing one: review, remediation and
# commit each get the same environment. A changes-requested verdict is what
# drives the loop through all four.
project="$(make_repo everycall 1 "" backend)"
env_log="$fixture_root/everycall-env.log"
prompt_log="$fixture_root/everycall-prompts.log"
STUB_ENV_LOG="$env_log" STUB_PROMPT_LOG="$prompt_log" STUB_VERDICT=changes-requested \
	PJ_TEST_DIR="$fixture_root/stale" run_loop "$project"
for call in tdd review quality remediate; do
	assert_contains "$(cat "$env_log")" "$call PJ_TEST_DIR=unset PJ_TEST_CMD=make -C backend test PJ_PROJECT_ROOT=$project" \
		"the $call invocation gets PJ_TEST_CMD and PJ_PROJECT_ROOT, and no PJ_TEST_DIR"
done
# The session-start hook announces the gate from PJ_TEST_CMD, so the prompts
# carry no second copy of it that could drift from the first.
assert_contains "$(cat "$prompt_log")" "requested changes to your" \
	"the prompt log really holds the remediate prompt, so the checks below cover it"
assert_not_contains "$(cat "$prompt_log")" "make -C backend test" \
	"no tdd, review or remediate prompt names the test command"
assert_not_contains "$(cat "$prompt_log")" "test gate" \
	"no tdd, review or remediate prompt says where to run tests"

# The discovered directory goes into a string that `sh -c` runs, in the gate
# and in the Stop hook alike, so a name the shell would split or expand has to
# arrive as one word.
project="$(make_repo spacedir 1 "" "bob's app")"
run_loop "$project"
assert_exit_code 0 "$rc" "a suite discovered under a directory with a space and a quote still gates the run"
assert_contains "$out" "make -C 'bob'\\''s app' test ... " \
	"the discovered directory is shell-quoted into the command"
assert_ok "and the gate really ran that suite, rather than failing and stopping" \
	test -f "$project/issues/done/001-slice.md"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_CMD=make -C 'bob'\\''s app' test" \
	"the Stop hook is handed the same quoted command"
assert_ok "and that command works when run the way the hook runs it" \
	sh -c "cd '$project' && make -C 'bob'\\''s app' test"

project="$(make_repo ambiguous 1 "" backend)"
mkdir -p "$project/frontend"
printf 'test:\n\t@true\n' > "$project/frontend/Makefile"
git -C "$project" add -A
git -C "$project" commit -q -m "add a second suite"
run_loop "$project"
assert_exit_code 0 "$rc" "two candidate suites no longer need --test-cmd to start"
assert_contains "$out" "gating on '$DOTFILES_HOME/bin/pj-affected-tests'" \
	"several suites gate on pj-affected-tests, which runs the ones each change touches"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_CMD=$DOTFILES_HOME/bin/pj-affected-tests" \
	"the agents -- implementer, reviewers and Stop hook alike -- are handed the same gate"

# The stub's work lands at the project root, which no suite covers, so the
# per-issue gate runs nothing and passes; only the end-of-run sweep runs every
# suite -- and the broken one stops the run there, not on the issue.
project="$(make_repo affected-sweep 1 "" backend)"
mkdir -p "$project/frontend"
printf 'test:\n\t@false\n' > "$project/frontend/Makefile"
git -C "$project" add -A
git -C "$project" commit -q -m "add a broken second suite"
run_loop "$project"
assert_exit_code 1 "$rc" "a suite the change didn't touch is still caught, by the sweep"
assert_contains "$out" "full sweep is failing" "it is the sweep, not the per-issue gate, that fails"
assert_eq "3" "$(git -C "$project" log --oneline | wc -l | tr -d ' ')" \
	"the issue's own gate selected only what it touched, so its commit was made"

project="$(make_repo explicit-gate 1 "" backend)"
mkdir -p "$project/frontend"
printf 'test:\n\t@true\n' > "$project/frontend/Makefile"
git -C "$project" add -A
git -C "$project" commit -q -m "add a second suite"
run_loop "$project" --test-cmd 'make -C backend test'
assert_exit_code 0 "$rc" "--test-cmd still overrides the discovered gate"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_CMD=make -C backend test" \
	"--test-cmd gates on exactly that command"
assert_contains "$out" "make -C backend test ... " "the gate runs the command it was given"

# Where the gate ran, reported by the gate itself. `pwd -P` on both sides,
# because macOS's TMPDIR is a symlink.
project="$(make_repo cmdroot 1 "" backend)"
run_loop "$project" --test-cmd 'pwd -P > gate-cwd.txt'
assert_exit_code 0 "$rc" "a --test-cmd that isn't make at all is run as given"
assert_eq "$(cd "$project" && pwd -P)" "$(cat "$project/gate-cwd.txt" 2>/dev/null)" \
	"the gate command runs with the project root as its working directory"

project="$(make_repo redcmd 2 "" backend)"
run_loop "$project" --test-cmd 'echo CMD_TAIL_LINE; exit 3'
assert_contains "$out" "'echo CMD_TAIL_LINE; exit 3' is failing" "a red --test-cmd stops the run"
assert_contains "$out" "CMD_TAIL_LINE" "the red command's output tail is printed"
assert_not_ok "the review never runs over a red gate" test -f "$project/issues/reviews/001-slice.md"
assert_not_ok "the next issue is never started" test -f "$project/stub-work-002-slice.txt"

# === a project-owned .pj/test ===============================================

# add_pj_test PROJECT BODY [MODE] -- commit BODY as PROJECT/.pj/test, executable
# unless MODE says otherwise. Committed, because the loop refuses a dirty tree.
add_pj_test() {
	mkdir -p "$1/.pj"
	printf '#!/bin/sh\n%s\n' "$2" > "$1/.pj/test"
	chmod "${3:-755}" "$1/.pj/test"
	git -C "$1" add -A
	git -C "$1" commit -q -m "add .pj/test"
}

# It also records where it ran: invoked from the project root as ./.pj/test,
# it reports the root rather than .pj/.
project="$(make_repo pjtest 1 "" backend)"
add_pj_test "$project" 'echo PJ_TEST_RAN >> pj-test-runs.txt; pwd -P > gate-cwd.txt'
run_loop "$project"
assert_exit_code 0 "$rc" "an executable .pj/test gates the run with no flag passed"
assert_contains "$(cat "$project/pj-test-runs.txt" 2>/dev/null)" "PJ_TEST_RAN" \
	"the gate really ran .pj/test"
assert_eq "$(cd "$project" && pwd -P)" "$(cat "$project/gate-cwd.txt" 2>/dev/null)" \
	".pj/test runs with the project root as its working directory"

# A root target that would also pass, so only the record of what ran tells the
# two apart.
project="$(make_repo pjtestroot 1)"
add_pj_test "$project" 'echo PJ_TEST_RAN >> pj-test-runs.txt'
run_loop "$project"
assert_contains "$(cat "$project/stub-call-001-slice.txt")" "PJ_TEST_CMD=./.pj/test" \
	".pj/test wins over a root 'make test' target"

project="$(make_repo pjtestflag 1)"
add_pj_test "$project" 'echo PJ_TEST_RAN >> pj-test-runs.txt'
run_loop "$project" --test-cmd 'make test'
assert_exit_code 0 "$rc" "--test-cmd alongside a .pj/test runs clean"
assert_not_ok "--test-cmd wins over .pj/test" test -f "$project/pj-test-runs.txt"

project="$(make_repo pjtestred 2 "" backend)"
add_pj_test "$project" 'echo PJ_TEST_TAIL_LINE; exit 4'
run_loop "$project"
assert_contains "$out" "'./.pj/test' is failing" "a red .pj/test stops the run"
assert_contains "$out" "PJ_TEST_TAIL_LINE" "the red .pj/test's output tail is printed"
assert_not_ok "the review never runs over a red .pj/test" test -f "$project/issues/reviews/001-slice.md"
assert_not_ok "the next issue is never started" test -f "$project/stub-work-002-slice.txt"

project="$(make_repo pjtestenv 1)"
add_pj_test "$project" 'true'
env_log="$fixture_root/pjtestenv-env.log"
STUB_ENV_LOG="$env_log" STUB_VERDICT=changes-requested run_loop "$project"
assert_contains "$out" "gating on './.pj/test'" "the run announces that it is gating on .pj/test"
for call in tdd review remediate; do
	assert_contains "$(cat "$env_log")" "$call PJ_TEST_DIR=unset PJ_TEST_CMD=./.pj/test PJ_PROJECT_ROOT=$project" \
		"the $call invocation hands the Stop hook the .pj/test invocation"
done
assert_ok "and that invocation works when run the way the hook runs it" \
	sh -c "cd '$project' && ./.pj/test"

# Falling through to the root target here would gate the run on the wrong suite
# -- the failure this ordering exists to prevent.
project="$(make_repo pjtestnoexec 1)"
add_pj_test "$project" 'echo PJ_TEST_RAN >> pj-test-runs.txt' 644
run_loop "$project"
assert_exit_code 1 "$rc" "a .pj/test that isn't executable is refused"
assert_contains "$out" "chmod +x" "the refusal says to make it executable"
assert_not_ok "it doesn't fall through to 'make test' and start work" \
	test -f "$project/stub-call-001-slice.txt"

project="$(make_repo badtestcmd 1)"
run_loop "$project" --test-cmd
assert_exit_code 1 "$rc" "--test-cmd with no value is refused instead of crashing the shell"
assert_contains "$out" "needs a command" "the refusal says what --test-cmd wants"

run_loop "$project" --test-cmd ''
assert_exit_code 1 "$rc" "--test-cmd with an empty value is refused too"
assert_contains "$out" "needs a command" "the empty-value refusal says what --test-cmd wants"

run_loop "$project" --test-dir backend
assert_exit_code 1 "$rc" "--test-dir is no longer accepted"
assert_contains "$out" "unknown argument '--test-dir'" "--test-dir gets the unknown-argument refusal"

out="$("$RUN_ISSUES" --help 2>&1)"
assert_contains "$out" "--test-cmd" "--help describes --test-cmd"
assert_contains "$out" "--on-current" "--help describes --on-current"
assert_not_contains "$out" "--test-dir" "--help no longer mentions --test-dir"
assert_not_ok "the script's own header no longer mentions --test-dir" grep -q -- '--test-dir' "$RUN_ISSUES"
assert_contains "$out" ".pj/test" "--help describes .pj/test as part of the resolution order"
assert_contains "$(cat "$DOTFILES_HOME/README")" ".pj/test" "the README describes .pj/test too"

# === a red suite in the subdirectory stops the run ==========================

# The point of resolving the gate at all: it has to be able to fail. A run that
# gates on the wrong Makefile -- or on none -- is an unattended run with no gate.
project="$(make_repo redgate 2 "" backend)"
printf 'test:\n\t@echo GATE_DETAIL_LINE; exit 1\n' > "$project/backend/Makefile"
git -C "$project" add -A
git -C "$project" commit -q -m "make the suite red"
run_loop "$project"
assert_contains "$out" "'make -C backend test' is failing" "a red suite in the gate directory stops the run"
assert_exit_code 1 "$rc" "a red gate makes the run exit non-zero"
assert_not_contains "$out" "done --" "a run stopped by a red gate doesn't claim to be done"
assert_ok "the issue is moved back to issues/, since it was never committed" \
	test -f "$project/issues/001-slice.md"
assert_not_ok "and is no longer filed as done" test -f "$project/issues/done/001-slice.md"
assert_ok "its work is still in the tree" test -f "$project/stub-work-001-slice.txt"
assert_contains "$out" "GATE_DETAIL_LINE" \
	"a red gate prints the output on the spot -- the reason the run stopped shouldn't need a log dive"
assert_not_ok "the next issue is never started" test -f "$project/stub-work-002-slice.txt"

assert_report
