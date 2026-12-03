#!/bin/bash
# skill_contracts_test.sh
#
# Checks the parts of agents/skills/*/SKILL.md that code reads. The workflow
# skills define document templates (PRD, plan, issue, test plan, review
# verdicts) whose header lines, headings and tables bin/pj-issues,
# bin/pj-run-issues and agents/lib parse. Each template is extracted from its
# SKILL.md, filled in the way the skill tells the agent to fill it, and fed to
# the real parser, so a template edit that breaks the parser fails here.
#
# The skills' prose is deliberately not pinned: rewording a paragraph should
# never fail a test.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/../.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$DOTFILES_HOME/agents/lib/issues.sh"
. "$DOTFILES_HOME/agents/lib/stack.sh"

skills="$DOTFILES_HOME/agents/skills"
run_issues="$DOTFILES_HOME/bin/pj-run-issues"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

# skill_template SKILL -- the body of the skill's first ```markdown fence: the
# document template it tells the agent to write.
skill_template() {
	awk '/^```markdown$/ { inside = 1; next } inside && /^```$/ { exit } inside' "$skills/$1/SKILL.md"
}

# --- frontmatter: every skill is named after its directory ---
#
# Claude Code and Copilot CLI both discover a skill by these two fields.

for skill_md in "$skills"/*/SKILL.md; do
	name="$(basename "$(dirname "$skill_md")")"
	frontmatter="$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } NR > 1' "$skill_md")"
	assert_ok "$name: frontmatter names the skill after its directory" grep -q -x -F "name: $name" <<<"$frontmatter"
	assert_ok "$name: frontmatter has a description" grep -q -E '^description: .{20,}' <<<"$frontmatter"
done

# --- PRD and test plan: Status lines ---
#
# pj_issues_doc_status reads the first word of the first `Status:` line. The
# template line lists the values; the skill writes the first, and a later step
# replaces it with the other one and a date.

# set_status TEMPLATE VALUE -- TEMPLATE with its `Status: draft | VALUE
# (YYYY-MM-DD)` line set to `Status: VALUE (<date>)`.
set_status() {
	sed -E "s/^Status: draft \| $2 \(YYYY-MM-DD\)$/Status: $2 (2026-01-01)/" <<<"$1"
}

prd="$fixture_root/prd.md"
prd_template="$(skill_template pj-write-prd)"
printf '%s\n' "$prd_template" >"$prd"
assert_eq "draft" "$(pj_issues_doc_status "$prd")" "pj-write-prd: a new PRD reads as draft"
set_status "$prd_template" approved >"$prd"
assert_eq "approved" "$(pj_issues_doc_status "$prd")" "pj-write-prd: an approved PRD reads as approved"

test_plan="$fixture_root/test-plan.md"
test_plan_template="$(skill_template pj-write-test-plan)"
printf '%s\n' "$test_plan_template" >"$test_plan"
assert_eq "draft" "$(pj_issues_doc_status "$test_plan")" "pj-write-test-plan: a drafted test plan reads as draft"
set_status "$test_plan_template" final >"$test_plan"
assert_eq "final" "$(pj_issues_doc_status "$test_plan")" \
	"pj-write-test-plan: a finalized test plan reads as final, which the loop requires"

# The loop's handoff lists the test plan's case IDs with this pattern.
case_pattern="$(sed -n "s/.*grep -o '\(\^### [^']*\)'.*/\1/p" "$run_issues" | head -n 1)"
assert_ok "pj-run-issues still lists test plan cases by heading" test -n "$case_pattern"
assert_eq "### MT-1 ### EC-1" "$(grep -o "$case_pattern" "$test_plan" | tr '\n' ' ' | sed 's/ $//')" \
	"pj-write-test-plan: manual cases and charters have headings the handoff lists"

# --- plan, and the issues cut from it, through pj-issues validate ---

issues_dir="$fixture_root/issues"
mkdir -p "$issues_dir"
plan="$issues_dir/plan.md"

# The header values and the placeholders in branch names, filled in.
set_status "$(skill_template pj-write-plan)" approved |
	sed -e 's|^Trunk: .*|Trunk: main|' -e 's|^Test plan: .*|Test plan: issues/test-plan.md|' \
		-e 's|<prefix>|feat|g' -e 's|<slug>|thing|g' >"$plan"

assert_eq "approved" "$(pj_issues_doc_status "$plan")" "pj-write-plan: an approved plan reads as approved"
assert_eq "main" "$(pj_issues_doc_header "$plan" Trunk)" "pj-write-plan: the loop reads the Trunk: header"
assert_eq "issues/test-plan.md" "$(pj_issues_doc_header "$plan" "Test plan")" \
	"pj-write-plan: the loop reads the Test plan: header"
assert_eq "feat/01-thing" "$(pj_issues_plan_layer_branch "$plan" 1)" "pj-write-plan: Stack row 1's Branch cell parses"
assert_eq "feat/02-thing" "$(pj_issues_plan_layer_branch "$plan" 2)" "pj-write-plan: Stack row 2's Branch cell parses"

# render_issue N [BLOCKER] -- pj-plan-issues' template for layer N, blocked
# by the issue file BLOCKER, or by nothing.
render_issue() {
	local blocked_by
	if [ -n "${2:-}" ]; then
		blocked_by="s|issues/NNN-previous-layer\.md|issues/$2|; /^(Or, for layer 1/d"
	else
		blocked_by='/^- Blocked by /d'
	fi
	skill_template pj-plan-issues |
		sed -e "s|<prefix>/NN-<slug>|feat/0$1-thing|" -e "s| Layer N\$| Layer $1|" -e "$blocked_by"
}

render_issue 1 >"$issues_dir/001-first.md"
render_issue 2 001-first.md >"$issues_dir/002-second.md"

validate() {
	(cd "$fixture_root" && PJ_ISSUES_DIR="$issues_dir" "$DOTFILES_HOME/bin/pj-issues" validate 2>&1)
}

assert_eq "feat/01-thing" "$(pj_issues_branch "$issues_dir/001-first.md")" "pj-plan-issues: ## Branch parses"
assert_eq "issues/plan.md" "$(pj_issues_plan_ref "$issues_dir/001-first.md")" "pj-plan-issues: ## Plan section names the plan"
assert_eq "2" "$(pj_issues_plan_layer "$issues_dir/002-second.md")" "pj-plan-issues: ## Plan section names the layer"
assert_eq "" "$(pj_issues_blockers "$issues_dir/001-first.md")" "pj-plan-issues: layer 1 is blocked by nothing"
assert_eq "001-first.md" "$(pj_issues_blockers "$issues_dir/002-second.md")" "pj-plan-issues: layer 2 is blocked by layer 1"
assert_eq "issues: ok" "$(validate)" "pj-plan-issues: issues cut from pj-write-plan's plan pass pj-issues validate"
assert_eq "$issues_dir/001-first.md" "$(cd "$fixture_root" && PJ_ISSUES_DIR="$issues_dir" "$DOTFILES_HOME/bin/pj-issues" next)" \
	"pj-plan-issues: layer 1 is the next issue"

# The same tree with one branch out of step with the plan's Stack table, to
# prove validate compared them.
render_issue 2 001-first.md | sed 's|^feat/02-thing$|feat/02-other|' >"$issues_dir/002-second.md"
assert_not_ok "validate fails when an issue's branch differs from its Stack row" validate

# --- review verdicts ---
#
# pj-run-issues accepts exactly the first lines its judge_verdict case lists.
# Each review skill must offer exactly those.

accepted="$(sed -n 's/^[[:space:]]*"\(Verdict: [a-z-]*\)")$/\1/p' "$run_issues" | sort -u)"
assert_eq "2" "$(grep -c . <<<"$accepted")" "pj-run-issues accepts two verdict lines"
for skill in pj-review pj-review-quality pj-review-stack; do
	assert_eq "$accepted" "$(grep '^Verdict: ' "$skills/$skill/SKILL.md" | sort -u)" \
		"$skill: offers exactly the verdict lines pj-run-issues accepts"
done

# The handoff counts each layer's carried-over notes with this pattern.
note_pattern="$(sed -n "s/.*grep -c '\(\^[^']*note[^']*\)'.*/\1/p" "$run_issues" | head -n 1)"
assert_ok "pj-run-issues still counts carried-over notes" test -n "$note_pattern"
for skill in pj-review pj-review-quality; do
	assert_ok "$skill: a [note] finding in its template is one the handoff counts" \
		grep -q -e "$note_pattern" <<<"$(skill_template "$skill")"
done

# pj-review-stack's findings go through the parser the fix pass uses: each
# blocking finding's owning layer comes from its `Layer:` line.
stack_review="$fixture_root/stack.md"
{
	echo "Verdict: changes-requested"
	echo
	skill_template pj-review-stack | sed 's|<prefix>/NN-<slug>|feat/01-thing|'
} >"$stack_review"
assert_eq "$(printf 'feat/01-thing\t<short label>')" "$(pj_stack_blocking_findings "$stack_review")" \
	"pj-review-stack: a blocking finding's label and owning layer parse"
assert_contains "$(pj_stack_layer_findings "$stack_review" feat/01-thing)" "What's wrong across the layers" \
	"pj-review-stack: the owning layer's fix prompt gets the finding's text"

# --- file names the loop computes and a skill writes ---
#
# pj-run-issues reads issues/reviews/<issue slug>.md and .quality.md, and
# issues/reviews/stack<plan name minus "plan">.md, and asks pj-commit for a
# Review: trailer naming the last.

for pair in \
	'pj-review:`issues/reviews/NNN-slug.md`' \
	'pj-review-quality:`issues/reviews/NNN-slug.quality.md`' \
	'pj-review-stack:`issues/reviews/stack.md`' \
	'pj-review-stack:`issues/reviews/stack-<name>.md`' \
	'pj-commit:Review: issues/reviews/stack.md'; do
	skill="${pair%%:*}"
	path="${pair#*:}"
	assert_ok "$skill: names $path" grep -q -F -e "$path" "$skills/$skill/SKILL.md"
done

assert_report
