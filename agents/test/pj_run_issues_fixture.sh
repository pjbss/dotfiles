#!/bin/bash
# pj_run_issues_fixture.sh
#
# The shared fixture of the end-to-end tests for bin/pj-run-issues, the
# autonomous loop (agents/test/pj_run_issues*_test.sh), with `claude` replaced
# by a stub on PATH. That substitution is what makes the orchestration
# testable at all: the loop's job is deciding what to run, when to stop, and
# what state to leave behind, and none of that needs a real model.
#
# The refusals get as much attention as the happy path. An unattended loop that
# keeps going after something went wrong is worse than one that never ran --
# it buries the failure under later commits.
#
# Everything happens in throwaway git repos under a tmpdir; $HOME is untouched
# and $PJ_SANDBOX_MARKER stands in for /etc/pj-sandbox.
#
# The tests are split across several files, not for their subject matter but
# because test/run.sh runs files in parallel: each scenario is a full run of
# the loop, dozens of processes deep, and one file holding all of them took
# minutes on its own. Sourced (after test/assert.sh) by each of them, with
# DOTFILES_HOME and TEST_DIR already set; the shebang is for test/lint.sh.

# The loop exports PJ_RUN_ISSUES=1 to its children, and the tests below assert
# that. Inherited from an outer loop (this suite runs as the gate of one), it
# would make those assertions pass whether or not this loop exported it.
unset PJ_RUN_ISSUES

RUN_ISSUES="$DOTFILES_HOME/bin/pj-run-issues"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

marker="$fixture_root/sandbox-marker"
printf 'marker\n' > "$marker"

stub_bin="$fixture_root/stub-bin"
mkdir -p "$stub_bin"

# A stub `claude` that performs the mechanical part of what each prompt asks
# for. $STUB_MODE steers it so each scenario below can be driven without a
# model: "normal" completes the issue, "partial" leaves it in issues/ the way
# pj-tdd does for a human-only criterion, "nochanges" closes the issue without
# touching anything, and "eagercommit" commits despite being told not to.
cat > "$stub_bin/claude" <<'STUB'
#!/bin/sh
set -eu
prompt=""
stream=""
while [ $# -gt 0 ]; do
	case "$1" in
		-p) prompt="${2:-}"; shift 2 ;;
		--output-format)
			[ "${2:-}" = "stream-json" ] && stream=1
			shift 2 ;;
		*) shift ;;
	esac
done

# say_stub TEXT -- one unit of output in whichever format the loop asked for.
#
# The streaming form is a real, if minimal, stream-json transcript: session
# noise the renderer must drop, a tool call, a subagent's nested tool call, the
# agent's own words, and a result. Emitting the real shape is what makes these
# tests exercise the renderer rather than route around it.
say_stub() {
	if [ -z "$stream" ]; then
		printf '%s\n' "$1"
		return
	fi
	printf '%s\n' '{"type":"system","subtype":"init","cwd":"/workspace"}'
	printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_stub","name":"Bash","input":{"command":"make test"}}]},"parent_tool_use_id":null}'
	printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_nested","name":"Read","input":{"file_path":"issues/prd.md"}}]},"parent_tool_use_id":"toolu_stub"}'
	printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]},"parent_tool_use_id":null}\n' "$1"
	printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"duration_ms":1234,"total_cost_usd":0.01}'
}

# Matched on the bare NNN-slug.md, not on a leading `issues/`, because the
# prompts refer to the same issue by several paths: issues/NNN-x.md when
# implementing, issues/done/NNN-x.md when reviewing.
issue_name="$(printf '%s' "$prompt" | grep -o '[0-9][0-9][0-9]-[A-Za-z0-9._-]*\.md' | head -1)"
issue_file="issues/$issue_name"

case "$prompt" in
	*"pj-review-stack skill"*) call=stack ;;
	*"requested changes in stack layer"*) call=stackfix ;;
	*"pj-write-test-plan skill"*) call=testplan ;;
	*"pj-review-quality skill"*) call=quality ;;
	*"pj-review skill"*) call=review ;;
	*"pj-commit skill"*) call=commit ;;
	*"requested changes to your"*) call=remediate ;;
	*"pj-tdd skill"*) call=tdd ;;
	*) call=other ;;
esac

# One line per invocation, whatever it was asked to do, when a test wants to
# check that every call path -- not just the implementing one -- got the same
# environment. Kept outside the repo so it never becomes part of the work.
if [ -n "${STUB_ENV_LOG:-}" ]; then
	printf '%s PJ_TEST_DIR=%s PJ_TEST_CMD=%s PJ_PROJECT_ROOT=%s PJ_RUN_ISSUES=%s\n' "$call" \
		"${PJ_TEST_DIR:-unset}" "${PJ_TEST_CMD:-unset}" "${PJ_PROJECT_ROOT:-unset}" "${PJ_RUN_ISSUES:-unset}" \
		>> "$STUB_ENV_LOG"
fi

# Whether the Stop hook would be armed, per invocation.
if [ -n "${STUB_STOP_LOG:-}" ]; then
	printf '%s PJ_STOP_TESTS=%s\n' "$call" "${PJ_STOP_TESTS:-unset}" >> "$STUB_STOP_LOG"
fi

# Every prompt, in full, for a test that wants to check what none of them say.
if [ -n "${STUB_PROMPT_LOG:-}" ]; then
	printf '%s\n' "$prompt" >> "$STUB_PROMPT_LOG"
fi

# next_verdict KIND LIST -- the Nth word of LIST on this run's Nth KIND
# review, and the last word once the list runs out, so a test can script how
# successive attempts go. Counted in the repo's git dir: outside the work, and
# fresh for every test's new repo.
next_verdict() {
	count_file="$(git rev-parse --absolute-git-dir)/stub-$1.count"
	n=$(($(cat "$count_file" 2>/dev/null || echo 0) + 1))
	echo "$n" > "$count_file"
	set -- $2
	[ "$n" -le $# ] || n=$#
	eval "printf '%s' \"\${$n}\""
}

case "$prompt" in
	*"pj-review-stack skill"*)
		stack_file="$(printf '%s' "$prompt" | grep -o 'issues/reviews/stack[A-Za-z0-9._-]*\.md' | head -1)"
		verdict="$(next_verdict stack "${STUB_STACK_VERDICTS:-${STUB_STACK_VERDICT:-approved}}")"
		# The findings' shape. By default a blocking finding for each of
		# layers 2 and 1 -- layer 2 listed first, so a fix order that followed
		# the file instead of the stack would show -- plus a note. nolayer and
		# unknown add a bad-owner blocking finding beside a valid layer-1 one,
		# so skipping the owner check would visibly fix layer 1 anyway. none:
		# changes requested with no blocking finding at all. notes: an approval
		# carrying only a note.
		layer1='STUB_FIX_LAYER1** -- `src/stub.sh:9`
   Layer: w/01-slice
   STUB_DETAIL_LAYER1'
		case "$verdict:${STUB_STACK_FINDINGS:-}" in
			approved:notes) findings='1. **[note] STUB_STACK_NOTE** -- `src/stub.sh:3`
   Layer: w/02-slice
   a note, not a blocker' ;;
			approved:*) findings='None.' ;;
			*:nolayer) findings="1. **[blocking] STUB_ORPHAN_FINDING** -- \`src/stub.sh:5\`
   no owner named
2. **[blocking] $layer1" ;;
			*:unknown) findings="1. **[blocking] STUB_UNKNOWN_LAYER** -- \`src/stub.sh:5\`
   Layer: w/99-missing
   names a branch the stack does not have
2. **[blocking] $layer1" ;;
			*:none) findings='1. **[note] STUB_STACK_NOTE** -- `src/stub.sh:3`
   Layer: w/02-slice
   a note, not a blocker' ;;
			*) findings="1. **[blocking] STUB_FIX_LAYER2** -- \`src/stub.sh:12\`
   Layer: w/02-slice
   STUB_DETAIL_LAYER2
2. **[note] STUB_STACK_NOTE** -- \`src/stub.sh:3\`
   Layer: w/02-slice
   a note, not a blocker
3. **[blocking] $layer1" ;;
		esac
		if [ "${STUB_STACK_MODE:-}" != nofile ]; then
			mkdir -p issues/reviews
			cat > "$stack_file" <<VERDICT
Verdict: $verdict

## Reviewed

stub stack review

## Findings

$findings

## Carried-over notes

None.
VERDICT
		fi
		say_stub "stub: reviewed the stack -> $verdict"
		;;

	*"pj-write-test-plan skill"*)
		test_plan="$(printf '%s' "$prompt" | grep -o 'issues/test-plan[A-Za-z0-9._-]*\.md' | head -1)"
		status="final (2026-11-23)"
		[ "${STUB_TESTPLAN_MODE:-}" = draft ] && status="draft"
		# dirty: the finalize also edits a tracked file, which it must not.
		[ "${STUB_TESTPLAN_MODE:-}" = dirty ] && echo "stray edit" >> stub-work-001-slice.txt
		cat > "$test_plan" <<PLAN
# Test plan — stub

Status: $status
Plan: issues/plan.md

## 4. Manual test cases

### MT-1 — stub manual case

## 5. Exploratory charters

### EC-1 — Explore the seams with the stub to discover drift
PLAN
		say_stub "stub: finalized $test_plan -> $status"
		;;

	*"requested changes in stack layer"*)
		branch="$(printf '%s' "$prompt" | grep -o 'w/[0-9][0-9]-[a-z-]*' | head -1)"
		if [ -n "${STUB_FIX_LOG_DIR:-}" ]; then
			printf '%s\n' "$prompt" > "$STUB_FIX_LOG_DIR/$(printf '%s' "$branch" | tr / _).prompt"
			printf '%s\n' "$branch" >> "$STUB_FIX_LOG_DIR/order"
		fi
		# conflict: layer 1's fix writes the file layer 2's own commit adds,
		# so rebasing layer 2 onto it conflicts for real.
		if [ "${STUB_FIX_MODE:-}" = conflict ] && [ "$branch" = w/01-slice ]; then
			echo "a conflicting fix" > stub-work-002-slice.txt
		else
			echo "fixed" >> "stub-fix-$(printf '%s' "$branch" | tr / _).txt"
		fi
		# eagercommit: the fixer commits despite being told not to.
		if [ "${STUB_FIX_MODE:-}" = eagercommit ]; then
			git add -A
			git commit -q -m "Premature fix on $branch"
		fi
		say_stub "stub: fixed $branch"
		;;

	*"pj-review-quality skill"*)
		verdict="$(next_verdict quality "${STUB_QUALITY_VERDICTS:-approved}")"
		# nofile never writes the verdict; firstonly writes it on the first
		# quality review only, so a later attempt finds just the stale one.
		quality_call="$(cat "$(git rev-parse --absolute-git-dir)/stub-quality.count")"
		case "${STUB_QUALITY_MODE:-}" in
			nofile) write_quality="" ;;
			firstonly) write_quality="$([ "$quality_call" -eq 1 ] && echo 1 || true)" ;;
			*) write_quality=1 ;;
		esac
		if [ -n "$write_quality" ]; then
			mkdir -p issues/reviews
			cat > "issues/reviews/${issue_name%.md}.quality.md" <<VERDICT
Verdict: $verdict

## Reviewed

\`issues/$issue_name\`

## Findings

1. **[${STUB_QUALITY_SEVERITY:-blocking}] STUB_QUALITY_FINDING_LABEL** -- \`src/stub.sh:7\`
   STUB_QUALITY_FINDING_DETAIL
VERDICT
		fi
		say_stub "stub: quality-reviewed $issue_name -> $verdict"
		;;

	*"pj-review skill"*)
		verdict="$(next_verdict spec "${STUB_VERDICTS:-${STUB_VERDICT:-approved}}")"
		mkdir -p issues/reviews
		# Both sections, in the shape pj-review's SKILL.md specifies, so the
		# tests can tell which of them the loop puts on the console.
		cat > "issues/reviews/${issue_name%.md}.md" <<VERDICT
Verdict: $verdict

## Reviewed

\`issues/$issue_name\`, \`make test\`: STUB_SUITE_PASSED

## Findings

1. **STUB_FINDING_LABEL** -- \`src/stub.sh:41\`
   STUB_FINDING_DETAIL
VERDICT
		say_stub "stub: reviewed $issue_name -> $verdict"
		;;

	*"pj-commit skill"*)
		git add -A
		case "$prompt" in
			*"stack-review fix"*)
				review="$(printf '%s' "$prompt" | grep -o 'issues/reviews/stack[A-Za-z0-9._-]*\.md' | head -1)"
				git commit -q -m "Fix stack review findings

Stub fix.

Review: $review"
				say_stub "stub: committed a stack-review fix"
				;;
			*)
				git commit -q -m "Implement ${issue_name%.md}

Stub implementation.

Issue: issues/$issue_name"
				say_stub "stub: committed $issue_name"
				;;
		esac
		;;

	*"requested changes to your"*)
		[ -z "${STUB_REMEDIATE_LOG:-}" ] || printf '%s\n' "$prompt" >> "$STUB_REMEDIATE_LOG"
		echo "remediated" >> "stub-work-${issue_name%.md}.txt"
		say_stub "stub: remediated $issue_name"
		;;

	*"pj-tdd skill"*)
		case "${STUB_MODE:-normal}" in
			partial)
				say_stub "stub: left $issue_name in issues/ for a human"
				exit 0
				;;
			nochanges)
				mkdir -p issues/done
				mv "$issue_file" "issues/done/$issue_name"
				say_stub "stub: closed $issue_name without changing anything"
				exit 0
				;;
			eagercommit)
				# An implementation that commits despite being told not to.
				# The loop rewinds it rather than stranding the work.
				echo "did work" >> "stub-work-${issue_name%.md}.txt"
				mkdir -p issues/done
				mv "$issue_file" "issues/done/$issue_name"
				git add -A
				git commit -q -m "Premature ${issue_name%.md}"
				say_stub "stub: committed $issue_name despite being asked not to"
				exit 0
				;;
		esac

		# What the loop handed this invocation, so the tests can assert on
		# the environment and prompt a real agent would have received.
		{
			echo "PJ_TEST_DIR=${PJ_TEST_DIR:-unset}"
			echo "PJ_TEST_CMD=${PJ_TEST_CMD:-unset}"
			echo "PJ_PROJECT_ROOT=${PJ_PROJECT_ROOT:-unset}"
			echo "$prompt"
		} > "stub-call-${issue_name%.md}.txt"

		echo "did work" >> "stub-work-${issue_name%.md}.txt"
		mkdir -p issues/done
		mv "$issue_file" "issues/done/$issue_name"
		say_stub "stub: implemented $issue_name, left uncommitted"
		;;
esac
STUB
chmod +x "$stub_bin/claude"

# Every fixture repo is a copy of a template built once per shape, rather than
# a fresh `git init` and commit for each scenario.
fixture_templates="$fixture_root/.templates"
mkdir -p "$fixture_templates"

# template_path KIND ARG... -- where the template for one shape lives.
template_path() {
	printf '%s/%s' "$fixture_templates" "$(printf '%s-' "$@" | tr -c 'A-Za-z0-9-' _)"
}

# make_repo NAME ISSUE_COUNT [PROJECT_SUBDIR] [MAKEFILE_SUBDIR] -> echoes the
# project path (what the loop is run from, which is not always the repo root)
#
# PROJECT_SUBDIR puts the project -- issues/ and the work -- below the git root,
# the shape of a monorepo package. MAKEFILE_SUBDIR puts the `make test` gate
# below the project, the shape of a repo whose PRD and issues sit at the top
# while the suite belongs to one subproject.
make_repo() {
	local template
	template="$(template_path repo "$2" "${3:-}" "${4:-}")"
	[ -d "$template" ] || build_repo "$template" "$2" "${3:-}" "${4:-}"
	cp -Rp "$template" "$fixture_root/$1"
	echo "$fixture_root/$1${3:+/$3}"
}

# build_repo REPO ISSUE_COUNT [PROJECT_SUBDIR] [MAKEFILE_SUBDIR] -- builds
# make_repo's template at REPO.
build_repo() {
	local repo="$1"
	local project="$repo${3:+/$3}"
	local makefile_dir="$project${4:+/$4}"

	mkdir -p "$project/issues" "$makefile_dir"
	git -C "$repo" init -q
	git -C "$repo" config user.email test@example.com
	git -C "$repo" config user.name test

	printf 'test:\n\t@true\n' > "$makefile_dir/Makefile"
	# Only issues/ is ignored -- the stub's work file has to be a *tracked*
	# change, or its `git add -A && git commit` stages nothing and quietly
	# produces no commit.
	printf 'issues/\n' > "$repo/.gitignore"

	local n=1
	while [ "$n" -le "$2" ]; do
		local number
		number="$(printf '%03d' "$n")"
		local blocked="None - can start immediately"
		if [ "$n" -gt 1 ]; then
			blocked="- Blocked by \`issues/$(printf '%03d' $((n - 1)))-slice.md\`"
		fi
		cat > "$project/issues/$number-slice.md" <<-ISSUE
			## Parent PRD

			\`issues/prd.md\`

			## What to build

			Slice $n.

			## Acceptance criteria

			- [ ] Slice $n works

			## Blocked by

			$blocked

			## User stories addressed

			- User story 1
		ISSUE
		n=$((n + 1))
	done

	git -C "$repo" add -A
	git -C "$repo" commit -q -m "init"
}

# run_loop PROJECT_DIR [ARGS...]
#
# The loop's stdin is a regular file, not /dev/null: a test asserting that the
# loop gives each gh call </dev/null must not pass merely because the suite
# itself was started with stdin from /dev/null, as it is under an agent.
run_loop() {
	local repo="$1"
	shift
	if out="$(cd "$repo" && PATH="$stub_bin:${STUB_GH_DIR:+$STUB_GH_DIR:}$PATH" \
		PJ_SANDBOX_MARKER="${RUN_MARKER:-$marker}" \
		STUB_MODE="${STUB_MODE:-normal}" STUB_VERDICT="${STUB_VERDICT:-approved}" \
		NO_COLOR=1 "$RUN_ISSUES" "$@" <"$marker" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# --- helpers the test files share ---

# count_calls LOG CALL -- how many invocations of one kind the stub logged.
count_calls() {
	grep -c "^$2 " "$1" || true
}

# The docs describe what the loop now does.
readme_flat="$(tr '\n' ' ' < "$DOTFILES_HOME/README" | tr -s ' ')"
header_flat="$(sed -n '1,/^set -eu/p' "$RUN_ISSUES" | tr '\n' ' ' | tr -s ' ')"

# phase_color, lifted out of the script with the palette forced on: the
# console colors every qual line with it.
phase_color_of() {
	local fn
	fn="$(sed -n '/^phase_color() {/,/^}/p' "$RUN_ISSUES")"
	bash -c '
		. "$1/sandbox/lib/color.sh"
		sandbox_color_supported() { return 0; }
		sandbox_color_init
		eval "$2"
		phase_color "$3"
	' _ "$DOTFILES_HOME" "$fn" "$1"
}

STUBS="$TEST_DIR/stubs"

# make_stacked_repo NAME [PLAN_STATUS] -- make_repo's two slices, cut from an
# approved plan as layers w/01-slice and w/02-slice on the repo's current
# branch as trunk. Passes pj-issues validate. Echoes the project path.
make_stacked_repo() {
	local status="${2:-approved (2026-11-21)}"
	local template
	template="$(template_path stacked "$status")"
	if [ ! -d "$template" ]; then
		build_repo "$template" 2
		local trunk
		trunk="$(git -C "$template" branch --show-current)"
		local n
		for n in 1 2; do
			printf '\n## Branch\n\nw/0%s-slice\n\n## Plan section\n\n`issues/plan.md` Layer %s\n' "$n" "$n" \
				>> "$template/issues/00$n-slice.md"
		done
		printf '# Plan — x\n\nStatus: %s\nTrunk: %s\nTest plan: issues/test-plan-stub.md\n\n## Stack\n\n| # | Branch | Delivers | Depends on | ~non-test lines |\n|---|---|---|---|---|\n| 1 | w/01-slice | US-1 | trunk | 10 |\n| 2 | w/02-slice | US-2 | 1 | 10 |\n' \
			"$status" "$trunk" > "$template/issues/plan.md"
	fi
	cp -Rp "$template" "$fixture_root/$1"
	echo "$fixture_root/$1"
}

gh_log() { cat "$(git -C "$1" rev-parse --absolute-git-dir)/stub-gh.log" 2>/dev/null || true; }
commits_between() { git -C "$1" rev-list --count "$2..$3"; }
# line_of TEXT NEEDLE -- the number of the first line of TEXT containing NEEDLE.
line_of() { printf '%s\n' "$1" | { grep -n -F -e "$2" || true; } | head -1 | cut -d: -f1; }

# make_prework_repo NAME -- make_stacked_repo, checked out on a branch
# `elsewhere` that has one commit the trunk doesn't.
make_prework_repo() {
	local project
	project="$(make_stacked_repo "$1")"
	git -C "$project" checkout -q -b elsewhere
	echo "prework" > "$project/prework.txt"
	git -C "$project" add prework.txt
	git -C "$project" commit -q -m "Prework on elsewhere"
	echo "$project"
}

# nth_line_of TEXT NEEDLE N -- the line number of the Nth line containing NEEDLE.
nth_line_of() { printf '%s\n' "$1" | { grep -n -F -e "$2" || true; } | sed -n "${3}p" | cut -d: -f1; }
