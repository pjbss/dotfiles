#!/bin/bash
# pj_run_issues_test.sh
#
# End-to-end tests for bin/pj-run-issues, the autonomous loop: its refusals,
# the unstacked happy path and what its console shows, and the ways a single
# issue can stop a run. The stub `claude`, the fixture repos and the helpers
# are in pj_run_issues_fixture.sh, shared with the other pj_run_issues_*_test.sh
# files -- split up so test/run.sh can run them in parallel.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# === refusals ===============================================================

repo="$(make_repo refusals 1)"

if out="$(cd "$repo" && PATH="$stub_bin:$PATH" PJ_SANDBOX_MARKER="$fixture_root/absent" \
	NO_COLOR=1 "$RUN_ISSUES" 2>&1)"; then rc=0; else rc=$?; fi
assert_exit_code 1 "$rc" "refuses to run outside a sandbox"
assert_contains "$out" "not inside a sandbox" "the refusal says why"
assert_contains "$out" "--force" "the refusal names the escape hatch"

echo "dirty" > "$repo/untracked-change.txt"
git -C "$repo" add -A
run_loop "$repo"
assert_exit_code 1 "$rc" "refuses to start on a dirty working tree"
assert_contains "$out" "exactly one reviewable commit" "the dirty-tree refusal explains why it matters"
git -C "$repo" reset -q --hard HEAD
rm -f "$repo/untracked-change.txt"

mv "$repo/Makefile" "$repo/Makefile.hidden"
run_loop "$repo"
assert_exit_code 1 "$rc" "refuses when the project has no Makefile"
assert_contains "$out" "make test" "the missing-Makefile refusal names the contract it needs"
assert_contains "$out" "executable .pj/test" "the missing-Makefile refusal names .pj/test as a way to supply a gate"
assert_ok "and names it before the flag" \
	sh -c 'case "$1" in *.pj/test*--test-cmd*) exit 0 ;; *) exit 1 ;; esac' _ "$out"
mv "$repo/Makefile.hidden" "$repo/Makefile"

python3 - "$repo/issues/001-slice.md" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path).read()
open(path, "w").write(
    text.replace("None - can start immediately", "- Blocked by `issues/099-ghost.md`"))
PYEOF
run_loop "$repo"
assert_exit_code 1 "$rc" "refuses to start when the issue tree doesn't validate"
assert_contains "$out" "validate" "the invalid-tree refusal points at pj-issues validate"
git -C "$repo" checkout -q -- . 2>/dev/null || true

# issues/ has to be ignored: the loop stages with `git add -A`, so its run logs
# would otherwise be committed with the work.
repo="$(make_repo unignored 1)"
printf '' > "$fixture_root/unignored/.gitignore"
git -C "$repo" commit -q -m "stop ignoring issues/" -- .gitignore
env_log="$fixture_root/unignored-env.log"
STUB_ENV_LOG="$env_log" run_loop "$repo"
assert_exit_code 1 "$rc" "refuses to start when issues/ isn't gitignored"
assert_contains "$out" "issues/ isn't gitignored" "the refusal names the problem, not a dirty tree"
assert_contains "$out" "Add 'issues/' to .gitignore" "and says how to fix it"
assert_not_contains "$out" "working tree is dirty" "rather than the misleading dirty-tree refusal"
assert_not_ok "no claude invocation happened before the refusal" test -s "$env_log"

# Tracked and ignored at once: the ignore rule doesn't stop `git add -A`
# staging changes to files git already tracks.
repo="$(make_repo trackedissues 1)"
git -C "$repo" add -f issues/001-slice.md
git -C "$repo" commit -q -m "track an issue"
run_loop "$repo"
assert_exit_code 1 "$rc" "refuses to start when part of issues/ is tracked"
assert_contains "$out" "git rm -r --cached issues" "the refusal says how to untrack it"

# === dry run ================================================================

repo="$(make_repo dryrun 2)"
run_loop "$repo" --dry-run
assert_exit_code 0 "$rc" "--dry-run exits 0"
assert_contains "$out" "001-slice.md" "--dry-run lists the queue"
assert_not_ok "--dry-run makes no commits" test -f "$repo/stub-work-001-slice.txt"
assert_not_ok "--dry-run creates no run log" test -d "$repo/issues/runs"

# === happy path =============================================================

repo="$(make_repo happy 3)"
run_loop "$repo"
assert_exit_code 0 "$rc" "a clean run over three dependent issues exits 0"
assert_contains "$out" "queue drained" "a completed run says the queue is drained"

commit_subjects="$(git -C "$repo" log --format=%s | head -3 | tr '\n' ' ')"
assert_contains "$commit_subjects" "Implement 003-slice" "the last issue produced a commit"
assert_contains "$commit_subjects" "Implement 001-slice" "the first issue produced a commit"
assert_eq "4" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "exactly one commit per issue, on top of the initial commit"

assert_ok "every issue ended up in issues/done" test -f "$repo/issues/done/003-slice.md"
assert_ok "a verdict file was written for each issue" test -f "$repo/issues/reviews/003-slice.md"
assert_ok "the run was logged" bash -c "ls -d '$repo/issues/runs/'*/run.log >/dev/null 2>&1"
assert_eq "" "$(cd "$repo" && git status --porcelain)" "the loop leaves a clean working tree"

# --- what the console showed while that happened ---------------------------
#
# The point of the whole arrangement: an unattended run you can't see is one
# you can't tell from a hung one, and three agents sharing a terminal are only
# auditable afterwards if every line says which of them produced it.
assert_contains "$out" "tdd" "the implementing phase labels its lines"
assert_contains "$out" "rev" "the review phase is labeled separately from the implementation"
assert_contains "$out" "gate" "the make test gate is labeled too"
assert_contains "$out" "Bash" "the agent's tool calls are rendered, not just its final message"
assert_contains "$out" "make test ... " "the gate announces itself before running, so a slow suite doesn't look like a hang"
assert_contains "$out" "pass" "a green gate says so on that same line"
assert_contains "$out" "issues/prd.md" "a subagent's tool call is rendered too"
assert_contains "$out" "STUB_SUITE_PASSED" \
	"an approved verdict shows what the reviewer checked, including whether it ran the suite itself"
assert_contains "$out" "↳" "a subagent's work is indented under the phase that spawned it"
assert_not_contains "$out" '"type":"assistant"' \
	"the console shows rendered lines, never the raw event stream"
assert_not_contains "$out" "commands_changed" "session bookkeeping never reaches the console"

run_dir="$(ls -d "$repo/issues/runs/"*/ | head -1)"
assert_ok "the raw event stream is archived beside the rendered log" \
	test -f "$run_dir/001-slice.jsonl"
assert_contains "$(cat "$run_dir/001-slice.jsonl")" '"type":"result"' \
	"the archive is claude's untouched stream, for when the rendering dropped what you needed"
assert_contains "$(cat "$run_dir/001-slice.log")" "Bash" \
	"the issue log holds the rendered lines"
assert_not_contains "$(cat "$run_dir/001-slice.log")" '"type":"assistant"' \
	"the rendered log isn't a second copy of the JSONL"
assert_ok "each phase archives its own stream" test -f "$run_dir/001-slice.review.jsonl"

# === review happens before the commit, not after it =========================

# The property the whole arrangement rests on: a commit that no reviewer has
# seen should never exist, not even briefly. Asserted on the order the phases
# appear in the console, which is the only place the sequence is observable.
#
# One plain one-issue run serves every check below that needs nothing more:
# this ordering, the two review lenses, the root gate, the unstacked ending
# and the absent manual test plan. The logs it is handed are written outside
# the repo, so they change nothing about the run itself.
repo="$(make_repo one-issue 1)"
env_log="$fixture_root/one-issue-env.log"
STUB_ENV_LOG="$env_log" run_loop "$repo"
assert_exit_code 0 "$rc" \
	"a one-issue run exits 0: both lenses approving lets it through, a root 'make test' is found unnamed, and no manual test plan is needed"
review_line="$(printf '%s\n' "$out" | grep -n "reviewing 001-slice.md" | head -1 | cut -d: -f1)"
commit_line="$(printf '%s\n' "$out" | grep -n "committing 001-slice.md" | head -1 | cut -d: -f1)"
assert_ok "the review is reported before the commit is made" \
	test "$review_line" -lt "$commit_line"
assert_contains "$(cat "$repo/stub-call-001-slice.txt")" "Do not commit" \
	"the implementing agent is told to leave its work uncommitted"

# --- two review lenses, both approving ---
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "the approved issue is committed"
assert_eq "1" "$(count_calls "$env_log" review)" "the spec review runs once, in its own invocation"
assert_eq "1" "$(count_calls "$env_log" quality)" "the quality review runs once, in its own invocation"
assert_ok "the quality verdict goes to its own file" test -f "$repo/issues/reviews/001-slice.quality.md"
assert_ok "the spec verdict keeps its file" test -f "$repo/issues/reviews/001-slice.md"
assert_ok "the quality reviewer's own lines are labeled qual" \
	grep -q -E 'qual +.*stub: quality-reviewed 001-slice.md' <<<"$out"

# Every child the loop starts carries the loop marker, which the guard hook
# reads to refuse publishing a stack even on the host.
assert_eq "" "$(grep -v 'PJ_RUN_ISSUES=1$' "$env_log" || true)" "every invocation the loop made sees PJ_RUN_ISSUES=1"
assert_contains "$(cat "$env_log")" "commit " "the marker check covered the commit invocation too"

# --- the gate it found: a root 'make test' target ---
assert_contains "$(cat "$repo/stub-call-001-slice.txt")" "PJ_TEST_CMD=make test" \
	"a root target resolves to plain 'make test'"
assert_contains "$out" "make test ... " "the root gate's progress line names 'make test'"

# --- no manual test plan, and no stack ---
assert_not_contains "$out" "manual-tests.md" \
	"nothing is said about a manual test plan that was never written"
assert_eq "0" "$(count_calls "$env_log" stack)" "an unstacked run sends no stack review"
assert_eq "0" "$(count_calls "$env_log" testplan)" "and finalizes no test plan"
assert_contains "$out" "review the branch one commit at a time" "it keeps its ending"
assert_contains "$(cat "$repo"/issues/runs/*/run.log)" "pj-review verdict for 001-slice.md" \
	"the run log says which issue each verdict was for"

# === --max-issues ===========================================================

repo="$(make_repo capped 3)"
run_loop "$repo" --max-issues 1
assert_exit_code 0 "$rc" "--max-issues exits 0"
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "--max-issues 1 stops after exactly one issue"
assert_ok "the second issue is left for a later run" test -f "$repo/issues/002-slice.md"
assert_contains "$out" "done -- 1 issue(s) completed" "a run capped by --max-issues ends as done, not stopped"

for bad in one 0 -1 ''; do
	repo="$(make_repo "badmax-${bad:-empty}" 2)"
	env_log="$fixture_root/badmax-${bad:-empty}-env.log"
	STUB_ENV_LOG="$env_log" run_loop "$repo" --max-issues "$bad"
	assert_exit_code 1 "$rc" "--max-issues '$bad' is refused"
	assert_contains "$out" "positive whole number" "the --max-issues '$bad' refusal says what it wants"
	assert_not_ok "no issue is started on --max-issues '$bad'" test -s "$env_log"
done

# === pj-tdd leaving an issue for a human ====================================

repo="$(make_repo partial 2)"
STUB_MODE=partial run_loop "$repo"
unset STUB_MODE
assert_exit_code 1 "$rc" "an issue left for a human stops the run with a non-zero exit"
assert_contains "$out" "left it for a human" "the run says the issue needs a human"
assert_not_contains "$out" "done --" "a stopped run doesn't claim to be done"
assert_ok "the unfinished issue stays in issues/, not done/" test -f "$repo/issues/001-slice.md"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "no commit is made for an unfinished issue"

# === an issue that changed nothing ==========================================

repo="$(make_repo nochanges 2)"
STUB_MODE=nochanges run_loop "$repo"
unset STUB_MODE
assert_contains "$out" "produced no changes" "an issue that changed nothing stops the run"
assert_contains "$out" "committing nothing" "the message says why that is worth stopping for"
assert_exit_code 1 "$rc" "an issue that changed nothing exits non-zero"
assert_ok "the issue is moved back out of done/, since nothing was committed for it" \
	test -f "$repo/issues/001-slice.md"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "nothing is committed when nothing was built"
assert_not_ok "there is nothing to review, so no reviewer is spent on it" \
	test -d "$repo/issues/reviews"

# === an implementation that commits anyway ==================================

# The instruction not to commit is an instruction to an agent, so the loop has
# to hold whether or not it was followed. Rewound rather than refused: the work
# is all still there, and stranding a finished issue would be the worse answer.
repo="$(make_repo eagercommit 1)"
STUB_MODE=eagercommit run_loop "$repo"
unset STUB_MODE
assert_exit_code 0 "$rc" "a premature commit doesn't fail the run"
assert_contains "$out" "rewinding" "the loop says it rewound the premature commit"
assert_contains "$out" "reviewing" "the rewound work is reviewed like any other"
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" \
	"the issue still ends up as exactly one commit"
assert_contains "$(git -C "$repo" log --format=%s -1)" "Implement 001-slice" \
	"and it is the reviewed commit this loop made, not the premature one"

# === review requesting changes it never gets ================================

repo="$(make_repo rejected 2)"
STUB_VERDICT=changes-requested run_loop "$repo"
unset STUB_VERDICT
assert_exit_code 1 "$rc" "a run whose review keeps requesting changes exits non-zero"
assert_contains "$out" "remediation pass 2 of 2" "the loop attempts two remediation passes"
assert_not_contains "$out" "remediation pass 3" "and no third"
assert_contains "$out" "stopping for a human" "it stops rather than looping on remediation"
assert_ok "the unresolved issue is moved back out of done/ so a later run doesn't skip it" \
	test -f "$repo/issues/001-slice.md"
assert_not_ok "the unresolved issue is no longer marked done" test -f "$repo/issues/done/001-slice.md"
assert_not_ok "the blocked follow-on issue was never started" test -f "$repo/stub-work-002-slice.txt"

# The findings are the substance of the review. Printing only the verdict made
# an enforced review look like a skipped one, and left no way to judge whether
# the remediation pass had addressed what was actually wrong.
assert_contains "$out" "STUB_FINDING_LABEL" "a changes-requested verdict puts its findings on the console"
assert_contains "$out" "STUB_FINDING_DETAIL" "including the detail under each finding, not just its heading"
assert_contains "$out" "↳" "the findings are printed subordinate to the verdict line"

# Nothing unreviewed is ever committed, so an issue the review never cleared
# leaves the history untouched -- the queue and the branch cannot disagree.
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" \
	"work the review never approved is never committed"
assert_contains "$out" "left staged and uncommitted" \
	"the run says where the unapproved work actually is"
assert_ok "and it really is still there, rather than discarded" \
	bash -c "cd '$repo' && ! git diff --cached --quiet"

# === --no-review ============================================================

repo="$(make_repo noreview-lenses 1)"
env_log="$fixture_root/noreview-env.log"
STUB_ENV_LOG="$env_log" run_loop "$repo" --no-review
assert_exit_code 0 "$rc" "--no-review exits 0"
assert_not_ok "--no-review writes no verdict file" test -d "$repo/issues/reviews"
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "--no-review still commits the work"
assert_not_contains "$(cat "$env_log")" "review " "--no-review never invokes the spec review"
assert_not_contains "$(cat "$env_log")" "quality " "--no-review never invokes the quality review"

assert_report
