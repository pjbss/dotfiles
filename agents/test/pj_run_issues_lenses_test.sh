#!/bin/bash
# pj_run_issues_lenses_test.sh
#
# End-to-end tests for bin/pj-run-issues' two review lenses -- spec and
# quality -- and the remediation passes between them, plus which sessions run
# with the Stop hook armed. Fixture and stub: pj_run_issues_fixture.sh.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$TEST_DIR/pj_run_issues_fixture.sh"

# === the Stop hook is armed only where code is written =====================

# A reviewer runs with permissions disabled too, and a red suite at its Stop
# hook would tell it to fix code. Inherited PJ_STOP_TESTS=1 has to be dropped
# from those sessions as well.
#
# The same run -- a quality objection fixed in one remediation pass -- is
# where the one-pass checks under "two review lenses" below look too.
repo="$(make_repo lenses-one-pass 1)"
stop_log="$fixture_root/lenses-one-pass-stop.log"
env_log="$fixture_root/lenses-one-pass-env.log"
remediate_log="$fixture_root/lenses-one-pass-remediate.log"
PJ_STOP_TESTS=1 STUB_STOP_LOG="$stop_log" STUB_ENV_LOG="$env_log" STUB_REMEDIATE_LOG="$remediate_log" \
	STUB_QUALITY_VERDICTS="changes-requested approved" run_loop "$repo"
assert_exit_code 0 "$rc" "the Stop-hook fixture runs clean"
for call in tdd remediate; do
	assert_contains "$(cat "$stop_log")" "$call PJ_STOP_TESTS=1" "the $call session runs with the Stop hook armed"
done
for call in review quality commit; do
	assert_contains "$(cat "$stop_log")" "$call PJ_STOP_TESTS=unset" "the $call session runs without it"
done
assert_eq "" "$(grep -v -e '^tdd PJ_STOP_TESTS=1$' -e '^remediate PJ_STOP_TESTS=1$' "$stop_log" | grep -v 'PJ_STOP_TESTS=unset$' || true)" \
	"no other session is armed"

# === two review lenses ======================================================

assert_exit_code 0 "$rc" "a quality objection fixed in one pass lets the issue through"
assert_eq "1" "$(count_calls "$env_log" remediate)" "exactly one remediation pass ran"
assert_contains "$out" "remediation pass 1 of 2" "the console counts the pass"
assert_not_contains "$out" "remediation pass 2" "and there was no second"
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "the issue is committed after the pass"
assert_contains "$(cat "$remediate_log")" "issues/reviews/001-slice.md" "the remediation prompt names the spec verdict file"
assert_contains "$(cat "$remediate_log")" "issues/reviews/001-slice.quality.md" "and the quality verdict file"
assert_contains "$(cat "$remediate_log")" "[blocking]" "it tells the fixer which findings to fix"
assert_contains "$(cat "$remediate_log")" "[pre-existing]" "and which to leave alone"
assert_eq "2" "$(count_calls "$env_log" review)" "both lenses re-run after the pass: spec"
assert_eq "2" "$(count_calls "$env_log" quality)" "both lenses re-run after the pass: quality"

repo="$(make_repo lenses-two-passes 1)"
env_log="$fixture_root/lenses-two-passes-env.log"
STUB_ENV_LOG="$env_log" STUB_QUALITY_VERDICTS="changes-requested changes-requested approved" run_loop "$repo"
assert_exit_code 0 "$rc" "a quality objection fixed on the second pass lets the issue through"
assert_eq "2" "$(count_calls "$env_log" remediate)" "two remediation passes ran"
assert_contains "$out" "remediation pass 2 of 2" "the console counts both passes"
assert_eq "2" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "the issue is committed after the second pass"

repo="$(make_repo lenses-exhausted 1)"
env_log="$fixture_root/lenses-exhausted-env.log"
STUB_ENV_LOG="$env_log" STUB_QUALITY_VERDICTS="changes-requested" run_loop "$repo"
assert_exit_code 1 "$rc" "changes requested on all three attempts stops the run"
assert_eq "2" "$(count_calls "$env_log" remediate)" "after exactly two remediation passes"
assert_contains "$out" "after 2 remediation passes" "the console says how many passes ran"
assert_ok "the unresolved issue is back in issues/" test -f "$repo/issues/001-slice.md"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "nothing was committed"
assert_ok "the work is left staged" bash -c "cd '$repo' && ! git diff --cached --quiet"

repo="$(make_repo lenses-no-quality-file 1)"
STUB_QUALITY_MODE=nofile run_loop "$repo"
assert_exit_code 1 "$rc" "a quality review that writes no verdict file stops the run"
assert_contains "$out" "001-slice.quality.md" "the stop names the missing quality verdict file"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "nothing is committed without both verdicts"

# A verdict file left over from an earlier attempt must never stand in for a
# review that didn't happen: the remediated code would ship unreviewed.
repo="$(make_repo lenses-stale-quality 1)"
STUB_QUALITY_MODE=firstonly STUB_VERDICTS="changes-requested approved" run_loop "$repo"
assert_exit_code 1 "$rc" "a quality verdict left from an earlier attempt is never reused"
assert_contains "$out" "001-slice.quality.md" "the stop names the missing quality verdict"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "the remediated work isn't committed on a stale verdict"

repo="$(make_repo lenses-garbled 1)"
STUB_QUALITY_VERDICTS="maybe" run_loop "$repo"
assert_exit_code 1 "$rc" "an unrecognized quality verdict stops the run"
assert_contains "$out" "unrecognized verdict line 'Verdict: maybe'" "the stop quotes the line it couldn't read"
assert_eq "1" "$(git -C "$repo" log --oneline | wc -l | tr -d ' ')" "nothing is committed on an unreadable verdict"
assert_ok "an issue stopped on in review is moved back to issues/" test -f "$repo/issues/001-slice.md"

repo="$(make_repo lenses-findings 1)"
STUB_VERDICTS="changes-requested approved" STUB_QUALITY_VERDICTS="changes-requested approved" run_loop "$repo"
assert_exit_code 0 "$rc" "both lenses objecting once, then approving, lets the issue through"
assert_ok "the spec findings are printed under rev" grep -q -E 'rev +↳ .*STUB_FINDING_LABEL' <<<"$out"
assert_ok "the quality findings are printed under qual" grep -q -E 'qual +↳ .*STUB_QUALITY_FINDING_LABEL' <<<"$out"

# The docs describe what the loop now does.
assert_contains "$readme_flat" '`pj-review-quality` for how the code reads' "the README describes the second review lens"
assert_contains "$readme_flat" "up to two remediation passes" "the README describes two remediation passes"
assert_contains "$header_flat" "pj-review-quality for how the code reads" "the script header describes the second review lens"
assert_contains "$header_flat" "up to two remediation passes" "the script header describes two remediation passes"

qual_color="$(phase_color_of qual)"
assert_eq "$(printf '\033[1m\033[35m')" "$qual_color" "qual is bold magenta in phase_color"
for label in tdd rev fix gate git loop; do
	assert_ok "qual's color differs from $label's" test "$qual_color" != "$(phase_color_of "$label")"
done

assert_report
