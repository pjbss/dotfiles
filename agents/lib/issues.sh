# issues.sh
#
# Reading and querying the local issue tree that `pj-plan-issues` writes and
# `pj-tdd` consumes (agents/skills/pj-plan-issues/SKILL.md defines the file
# template these functions parse). Meant to be sourced, not executed.
#
# The dependency graph is each issue's `## Blocked by` section, and an issue
# is ready once every blocker file has been moved into `issues/done/`. These
# functions make that rule executable, so the queue can be drained
# unattended and a blocker naming an issue that doesn't exist gets caught.
#
# The filesystem stays the source of truth: no index, no database, no state
# file to fall out of sync. `issues/` is deliberately gitignored working state,
# so anything derived from it is recomputed on every call rather than cached.
#
# An issue file is `issues/NNN-kebab-slug.md`, with a leading three-digit
# number. That pattern is what distinguishes an issue from the PRD(s) sitting
# beside it (`issues/prd.md`, `issues/prd-<name>.md`), which are not work items
# and must never show up in the queue.

# pj_issues_number FILE
#
# Echoes an issue file's zero-padded number (the `NNN` of `NNN-slug.md`), or
# nothing if the basename isn't shaped like an issue file.
#
# Matched with a shell pattern rather than basename and sed: the scan calls it
# for every file in issues/, and the loop scans on every iteration.
pj_issues_number() {
	pn_base="${1##*/}"
	case "$pn_base" in
		[0-9][0-9][0-9]-*.md) printf '%s\n' "${pn_base%"${pn_base#???}"}" ;;
	esac
}

# pj_issues_is_issue_file FILE
#
# True for `NNN-slug.md`, false for a PRD or any other stray markdown.
pj_issues_is_issue_file() {
	case "${1##*/}" in
		[0-9][0-9][0-9]-*.md) return 0 ;;
		*) return 1 ;;
	esac
}

# pj_issues_section FILE HEADING
#
# Echoes the body of the `## HEADING` section, up to the next `##` heading or
# end of file. Empty (and exit 1) if the section is absent -- which is how
# validation distinguishes "section missing" from "section present but empty".
pj_issues_section() {
	body="$(awk -v heading="## $2" '
		$0 == heading { in_section = 1; next }
		in_section && /^## / { exit }
		in_section { print }
	' "$1")"

	printf '%s\n' "$body"

	grep -qxF "## $2" "$1"
}

# PJ_ISSUES_FS -- the field separator of pj_issues__records' output: ASCII
# unit separator, which no issue field contains, and which `read` (unlike a
# tab) never collapses when a field is empty.
PJ_ISSUES_FS="$(printf '\037')"

# pj_issues__records FILE... -- one awk pass over every FILE, printing one
# record per file: PJ_ISSUES_FS-separated fields
#
#   path, has-Branch-heading (1/0), branch, plan ref, plan layer,
#   blockers (space-separated, sorted, unique), has-criteria (1/0),
#   has-unchecked-criteria (1/0), the `What to build` / `Acceptance criteria`
#   / `Blocked by` headings present (1/0 each), and a closing `.`
#
# The field readers below each answer one of these; validate, which wants all
# of them for every file, reads them here instead, from one process per tree
# rather than several per field per file. Each field means exactly what the
# matching reader prints: a section is the body of its heading's first
# occurrence, up to the next `## ` heading.
pj_issues__records() {
	[ "$#" -gt 0 ] || return 0
	awk -v fs="$PJ_ISSUES_FS" '
		function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
		function flush(  i, j, t, list) {
			# Insertion sort: the blocker lists are a handful long.
			for (i = 2; i <= nb; i++) {
				t = b[i]
				for (j = i - 1; j >= 1 && b[j] > t; j--) b[j + 1] = b[j]
				b[j + 1] = t
			}
			list = ""
			for (i = 1; i <= nb; i++) list = list (list == "" ? "" : " ") b[i]
			rec[file] = file fs (("## Branch") in seen) fs branch fs ref fs layer fs list fs \
				has_ac fs has_unchecked fs (("## What to build") in seen) fs \
				(("## Acceptance criteria") in seen) fs (("## Blocked by") in seen) fs "."
		}
		FNR == 1 {
			if (file != "") flush()
			file = FILENAME
			split("", seen); split("", ended); split("", bseen); nb = 0
			sec = ""; branch = ""; plan_line = ""; ref = ""; layer = ""
			has_ac = 0; has_unchecked = 0
		}
		# A section ends for good at the next different heading; its own
		# heading repeated straight after it continues it.
		/^## / {
			if ($0 != sec) {
				if (sec != "") ended[sec] = 1
				sec = ($0 in ended) ? "" : $0
			}
			seen[$0] = 1
			next
		}
		sec == "## Branch" && branch == "" && NF { branch = trim($0) }
		sec == "## Plan section" && plan_line == "" && NF {
			plan_line = trim($0)
			if (match(plan_line, /^`issues\/[^`]*\.md`/)) ref = substr(plan_line, 2, RLENGTH - 2)
			rest = plan_line
			while (match(rest, /Layer [0-9]+/)) {
				layer = substr(rest, RSTART + 6, RLENGTH - 6)
				rest = substr(rest, RSTART + RLENGTH)
			}
		}
		sec == "## Blocked by" {
			rest = $0
			while (match(rest, /issues\/[0-9][0-9][0-9]-[A-Za-z0-9._-]*\.md/)) {
				name = substr(rest, RSTART + 7, RLENGTH - 7)
				rest = substr(rest, RSTART + RLENGTH)
				if (!(name in bseen)) { bseen[name] = 1; b[++nb] = name }
			}
		}
		sec == "## Acceptance criteria" {
			line = $0
			if (sub(/^- \[[ x]\] */, "", line) && line != "") has_ac = 1
			line = $0
			if (sub(/^- \[ \] */, "", line) && line != "") has_unchecked = 1
		}
		# In argument order, and an empty file -- which never reaches
		# FNR == 1 -- still gets its (all-empty) record.
		END {
			if (file != "") flush()
			for (i = 1; i < ARGC; i++) {
				if (ARGV[i] in rec) print rec[ARGV[i]]
				else print ARGV[i] fs 0 fs fs fs fs fs 0 fs 0 fs 0 fs 0 fs 0 fs "."
			}
		}
	' "$@"
}

# pj_issues__field FILE N -- field N of FILE's pj_issues__records record,
# printed with a newline unless it is empty. Cut out by parameter expansion,
# so reading one field costs the one awk and nothing more.
pj_issues__field() {
	pf_rest="$(pj_issues__records "$1")"
	pf_n="$2"
	while [ "$pf_n" -gt 1 ]; do
		pf_rest="${pf_rest#*"$PJ_ISSUES_FS"}"
		pf_n=$((pf_n - 1))
	done
	pf_value="${pf_rest%%"$PJ_ISSUES_FS"*}"
	[ -z "$pf_value" ] || printf '%s\n' "$pf_value"
}

# pj_issues_blockers FILE
#
# Echoes one blocker issue *basename* per line (e.g. `003-foo.md`), read from
# the file's `## Blocked by` section. Echoes nothing for an unblocked issue.
#
# Matched on the backticked `issues/NNN-slug.md` reference rather than on the
# "Blocked by" prose around it, so the surrounding wording is free to vary --
# and so the literal template line `None - can start immediately`, which
# contains no such reference, naturally yields no blockers with no special
# case for it.
pj_issues_blockers() {
	for pb_blocker in $(pj_issues__field "$1" 6); do
		printf '%s\n' "$pb_blocker"
	done
}

# pj_issues_state FILE ISSUES_DIR
#
# Echoes `done`, `ready`, or `blocked`. An issue is done when it lives under
# ISSUES_DIR/done/, and ready when every issue its `## Blocked by` names is
# itself done -- the rule pj-tdd/SKILL.md states in prose, made executable.
#
# A blocker naming a file that exists nowhere is treated as *not* satisfied
# (so the issue reads as blocked rather than silently ready). `validate`
# reports that case as the authoring error it is.
pj_issues_state() {
	issue_file="$1"
	issues_dir="$2"

	case "$issue_file" in
		"$issues_dir"/done/*) echo done; return 0 ;;
	esac

	for blocker in $(pj_issues_blockers "$issue_file"); do
		if [ ! -f "$issues_dir/done/$blocker" ]; then
			echo blocked
			return 0
		fi
	done

	echo ready
}

# pj_issues_scan ISSUES_DIR
#
# Echoes every open issue file path (ISSUES_DIR/NNN-*.md), number-sorted.
# PRDs, `done/`, and anything not shaped like an issue file are excluded.
pj_issues_scan() {
	find "$1" -maxdepth 1 -type f -name '*.md' 2>/dev/null |
		while read -r candidate; do
			pj_issues_is_issue_file "$candidate" && echo "$candidate"
		done |
		sort
}

# pj_issues_scan_done ISSUES_DIR
pj_issues_scan_done() {
	find "$1/done" -maxdepth 1 -type f -name '*.md' 2>/dev/null |
		while read -r candidate; do
			pj_issues_is_issue_file "$candidate" && echo "$candidate"
		done |
		sort
}

# pj_issues_next ISSUES_DIR
#
# Echoes the path of the lowest-numbered ready issue and returns 0, or echoes
# nothing and returns 1 when nothing is ready. Lowest-numbered rather than
# arbitrary so a run is reproducible: the same tree always drains in the same
# order, which matters when a failed run has to be re-read after the fact.
pj_issues_next() {
	for issue_file in $(pj_issues_scan "$1"); do
		if [ "$(pj_issues_state "$issue_file" "$1")" = ready ]; then
			echo "$issue_file"
			return 0
		fi
	done

	return 1
}

# pj_issues_unchecked_criteria FILE
#
# Echoes each unchecked `- [ ]` acceptance criterion. Used to catch an issue
# filed into done/ with work left on it -- the one inconsistency the
# filesystem-as-state design can't rule out structurally.
pj_issues_unchecked_criteria() {
	pj_issues_section "$1" "Acceptance criteria" 2>/dev/null |
		sed -n 's/^- \[ \] *//p'
}

# pj_issues_validate_file FILE ISSUES_DIR
#
# Echoes one problem per line, returns non-zero if there were any. Checks the
# things that silently break an unattended run: a missing section the loop
# reads, a blocker pointing at a file that doesn't exist, an empty acceptance
# criteria list (nothing for the reviewer to check against), and unfinished
# criteria on an issue already filed as done. Variables are prefixed `vf_`
# because POSIX sh has no `local`, and a caller counting problems of its own
# must not have its counter reset by this one.
pj_issues_validate_file() {
	vf_file="$1"
	vf_dir="$2"
	vf_problems=0

	IFS="$PJ_ISSUES_FS" read -r _ _ _ _ _ vf_blockers vf_has_ac vf_has_unchecked \
		vf_has_build vf_has_ac_heading vf_has_blocked_heading _ <<-EOF
		$(pj_issues__records "$vf_file")
	EOF

	for vf_heading in "What to build" "Acceptance criteria" "Blocked by"; do
		case "$vf_heading" in
			"What to build") vf_has="$vf_has_build" ;;
			"Acceptance criteria") vf_has="$vf_has_ac_heading" ;;
			*) vf_has="$vf_has_blocked_heading" ;;
		esac
		if [ "$vf_has" != 1 ]; then
			echo "$vf_file: missing '## $vf_heading' section"
			vf_problems=$((vf_problems + 1))
		fi
	done

	if [ "$vf_has_ac" != 1 ]; then
		echo "$vf_file: no acceptance criteria -- nothing for a reviewer to verify against"
		vf_problems=$((vf_problems + 1))
	fi

	for vf_blocker in $vf_blockers; do
		if [ ! -f "$vf_dir/$vf_blocker" ] && [ ! -f "$vf_dir/done/$vf_blocker" ]; then
			echo "$vf_file: blocked by 'issues/$vf_blocker', which doesn't exist"
			vf_problems=$((vf_problems + 1))
		fi

		if [ "$vf_blocker" = "$(basename "$vf_file")" ]; then
			echo "$vf_file: blocks itself"
			vf_problems=$((vf_problems + 1))
		fi
	done

	case "$vf_file" in
		"$vf_dir"/done/*)
			if [ "$vf_has_unchecked" = 1 ]; then
				echo "$vf_file: in done/ with unchecked acceptance criteria"
				vf_problems=$((vf_problems + 1))
			fi
			;;
	esac

	[ "$vf_problems" -eq 0 ]
}

# pj_issues_find_cycle ISSUES_DIR
#
# Echoes the basenames still standing after repeatedly stripping every issue
# whose blockers are all satisfied -- i.e. the members of a dependency cycle,
# or anything transitively stuck behind one. Echoes nothing when the graph is
# acyclic.
#
# Done by iterative peeling rather than a depth-first search because POSIX sh
# has no recursion-friendly data structures, and the graphs here are tens of
# nodes at most.
pj_issues_find_cycle() {
	issues_dir="$1"

	remaining=""
	for issue_file in $(pj_issues_scan "$issues_dir"); do
		remaining="$remaining $(basename "$issue_file")"
	done

	satisfied=""
	for issue_file in $(pj_issues_scan_done "$issues_dir"); do
		satisfied="$satisfied $(basename "$issue_file")"
	done

	# `NAME:BLOCKERS` lines, one per open issue, read once rather than on
	# every pass, and looked up below without forking.
	fc_table="
$(pj_issues__records $(pj_issues_scan "$issues_dir") |
		awk -F "$PJ_ISSUES_FS" '{ n = split($1, p, "/"); print p[n] ":" $6 }')
"

	while :; do
		peeled=""
		still_stuck=""

		for name in $remaining; do
			blocked=0
			fc_blockers="${fc_table#*"
$name:"}"
			fc_blockers="${fc_blockers%%"
"*}"
			for blocker in $fc_blockers; do
				# A blocker naming a file that exists nowhere is an
				# authoring error, not a cycle -- validate reports it
				# separately. Ignoring it here keeps this function's
				# output meaning exactly "these are in a cycle".
				[ -f "$issues_dir/$blocker" ] || continue

				case " $satisfied " in
					*" $blocker "*) ;;
					*) blocked=1 ;;
				esac
			done

			if [ "$blocked" -eq 0 ]; then
				satisfied="$satisfied $name"
				peeled=1
			else
				still_stuck="$still_stuck $name"
			fi
		done

		remaining="$still_stuck"
		[ -n "$peeled" ] || break
	done

	for name in $remaining; do
		echo "$name"
	done
}

# --- Plans and stacked issues ----------------------------------------------
#
# pj-write-plan writes issues/plan[-name].md: `Key: value` header lines, a
# `## Stack` table with one row per layer, and one `## Layer N` section each.
# pj-plan-issues cuts one issue per layer, adding `## Branch` (the layer's
# bare branch name) and `## Plan section` (`` `issues/plan.md` Layer N ``).
# The helpers below read those, for `validate` here and the loop's stack mode.

# pj_issues_doc_status FILE
#
# Echoes the first word after `Status: ` on the document's first `Status:`
# line -- `draft`, `approved` or `final` -- or nothing. Found by key rather than
# by line number: it is line 1 of a PRD but sits under a title in a plan.
pj_issues_doc_status() {
	sed -n 's/^Status: \([a-z][a-z]*\).*/\1/p' "$1" | head -n 1
}

# pj_issues_doc_header FILE KEY
#
# Echoes the value of the first `KEY: value` line, or nothing. Matched
# literally (KEY may contain a space, e.g. `Test plan`); only the first match
# counts, so prose further down that happens to start with the key can't
# override the header.
pj_issues_doc_header() {
	awk -v prefix="$2: " 'index($0, prefix) == 1 { print substr($0, length(prefix) + 1); exit }' "$1"
}

# pj_issues_plan_layer_branch PLAN N
#
# Echoes the Branch cell of row N in the plan's `## Stack` table, or nothing.
pj_issues_plan_layer_branch() {
	pj_issues_section "$1" "Stack" 2>/dev/null |
		awk -F'|' -v layer="$2" '
			{
				number = $2; branch = $3
				gsub(/^[ \t]+|[ \t]+$/, "", number)
				gsub(/^[ \t]+|[ \t]+$/, "", branch)
			}
			number == layer { print branch; exit }
		'
}

# pj_issues_first_line FILE HEADING -- the first non-blank line of a section,
# trimmed of surrounding whitespace.
pj_issues_first_line() {
	pj_issues_section "$1" "$2" 2>/dev/null |
		awk 'NF { gsub(/^[ \t]+|[ \t]+$/, ""); print; exit }'
}

# pj_issues_branch FILE -- the issue's `## Branch`, or nothing if unstacked.
pj_issues_branch() {
	pj_issues__field "$1" 3
}

# pj_issues_plan_ref FILE -- the plan path its `## Plan section` names, as
# written (`issues/plan-x.md`), or nothing.
pj_issues_plan_ref() {
	pj_issues__field "$1" 4
}

# pj_issues_plan_file ISSUES_DIR FILE -- the issue's plan as a path under
# ISSUES_DIR (`issues/plan-x.md` -> ISSUES_DIR/plan-x.md), or nothing if
# unstacked. Doesn't check that the file exists.
pj_issues_plan_file() {
	pf_ref="$(pj_issues_plan_ref "$2")"
	[ -z "$pf_ref" ] || printf '%s/%s\n' "$1" "${pf_ref#issues/}"
}

# pj_issues_plan_layer FILE -- the N of its `## Plan section`'s `Layer N`.
pj_issues_plan_layer() {
	pj_issues__field "$1" 5
}

# pj_issues_branch_blocker BRANCH -- prints the existing branch that stops
# BRANCH from being created, and succeeds, when one of BRANCH's parent paths
# is itself a branch of the current repository: git stores refs as paths, so
# while `wtools-988` exists, `wtools-988/01-x` can't. Fails when nothing is in
# the way.
pj_issues_branch_blocker() {
	bb_path="$1"
	while [ "${bb_path%/*}" != "$bb_path" ]; do
		bb_path="${bb_path%/*}"
		if git show-ref --verify --quiet "refs/heads/$bb_path"; then
			printf '%s\n' "$bb_path"
			return 0
		fi
	done
	return 1
}

# pj_issues_stack_problem MESSAGE -- prints one validate_stack problem and
# counts it. Variables here are prefixed `vs_` because POSIX sh has no
# `local`, and the helpers validate_stack calls set unprefixed globals.
pj_issues_stack_problem() {
	echo "$1"
	vs_problems=$((vs_problems + 1))
}

# pj_issues_validate_stack ISSUES_DIR
#
# Echoes one problem per line, naming the issue file and the rule broken, and
# returns non-zero if there were any. Does nothing for an unstacked tree: the
# rules apply only once some open issue has a `## Branch`, and then:
#
# - every open issue is a stack layer (a non-empty `## Branch`), all naming
#   the same plan in `## Plan section`, and that plan exists;
# - branch names are unique across the plan's open and done issues (the
#   order and Stack-row rules below cover open issues only);
# - `Blocked by` forms one chain: at most one blocker each, no blocker shared,
#   each layer blocked by the open issue just below it, and only the lowest
#   open layer unblocked or sitting on a done issue;
# - issue numbers follow layer order, and each branch equals its layer's
#   `Branch` cell in the plan's `## Stack` table;
# - inside a git repository, no open layer's branch that doesn't exist yet
#   sits under an existing branch (`wtools-988/01-x` beside `wtools-988`),
#   which git couldn't create. Most likely when the plan's prefix was named
#   after the sandbox's own task branch, and cheapest to fix before the plan
#   is approved rather than when a run starts.
#
# The loop builds one branch per layer on top of the one below, so any of
# these going wrong means a stack built in the wrong order or onto the wrong
# branch -- caught here, before a run starts, rather than halfway through it.
#
# Each file is parsed once, by pj_issues__records, and the loops below read
# those records: the per-field readers would fork several processes per field
# per file, which made validate the slowest step of starting a stacked run.
pj_issues_validate_stack() {
	vs_dir="$1"
	vs_open="$(pj_issues_scan "$vs_dir")"
	vs_problems=0

	# shellcheck disable=SC2086 # word-split on purpose, as everywhere here
	vs_open_recs="$(pj_issues__records $vs_open)"

	vs_stacked=""
	while IFS="$PJ_ISSUES_FS" read -r vs_file vs_has_branch _; do
		[ "$vs_has_branch" != 1 ] || vs_stacked=1
	done <<-EOF
		$vs_open_recs
	EOF
	[ -n "$vs_stacked" ] || return 0

	# shellcheck disable=SC2046
	vs_done_recs="$(pj_issues__records $(pj_issues_scan_done "$vs_dir"))"

	# Every open issue is a layer of one plan, and the plan exists.
	vs_plan=""
	vs_plan_first=""
	while IFS="$PJ_ISSUES_FS" read -r vs_file _ vs_branch vs_ref _; do
		[ -n "$vs_file" ] || continue
		if [ -z "$vs_branch" ]; then
			pj_issues_stack_problem "$vs_file: no '## Branch' -- once any open issue is a stack layer, every open issue must be one"
		fi

		if [ -z "$vs_ref" ]; then
			pj_issues_stack_problem "$vs_file: no '## Plan section' naming its plan and layer"
		elif [ -z "$vs_plan" ]; then
			vs_plan="$vs_ref"
			vs_plan_first="$vs_file"
		elif [ "$vs_ref" != "$vs_plan" ]; then
			pj_issues_stack_problem "$vs_file: names plan '$vs_ref', but $vs_plan_first names '$vs_plan' -- a stack has one plan"
		fi
	done <<-EOF
		$vs_open_recs
	EOF

	vs_plan_file=""
	if [ -n "$vs_plan" ]; then
		if [ -f "$vs_dir/${vs_plan#issues/}" ]; then
			vs_plan_file="$vs_dir/${vs_plan#issues/}"
		else
			pj_issues_stack_problem "$vs_plan_first: plan '$vs_plan' doesn't exist"
		fi
	fi

	# Branch names are unique across the plan's issues, open and done, in
	# issue-number order: a done layer's branch already exists in git, so a
	# new layer reusing its name would collide with it.
	vs_members="$(printf '%s\n%s\n' "$vs_open_recs" "$vs_done_recs" |
		awk -F "$PJ_ISSUES_FS" -v plan="$vs_plan" '
			plan != "" && $4 == plan { n = split($1, p, "/"); print p[n] FS $1 FS $3 }
		' | sort)"

	vs_seen="
"
	while IFS="$PJ_ISSUES_FS" read -r _ vs_file vs_branch; do
		[ -n "$vs_branch" ] || continue
		case "$vs_seen" in
			*"
$vs_branch "*)
				vs_other="${vs_seen#*"
$vs_branch "}"
				pj_issues_stack_problem "$vs_file: branch '$vs_branch' is also used by ${vs_other%%"
"*} -- branch names must be unique"
				;;
		esac
		vs_seen="$vs_seen$vs_branch $vs_file
"
	done <<-EOF
		$vs_members
	EOF

	# A layer branch git can't create would stop a run part-way, inside a gh
	# call, after the layers below it were already built.
	if git rev-parse --git-dir >/dev/null 2>&1; then
		while IFS="$PJ_ISSUES_FS" read -r vs_file _ vs_branch _; do
			[ -n "$vs_branch" ] || continue
			git show-ref --verify --quiet "refs/heads/$vs_branch" && continue
			if vs_blocker="$(pj_issues_branch_blocker "$vs_branch")"; then
				pj_issues_stack_problem "$vs_file: branch '$vs_branch' can't be created while a branch named '$vs_blocker' exists -- git stores branches as paths. Change the plan's branch prefix (e.g. to '$vs_blocker-stack/') and each issue's '## Branch' to match"
			fi
		done <<-EOF
			$vs_open_recs
		EOF
	fi

	# Open issues follow the plan's layer order and match its Stack rows. Done
	# issues are left out: a plan replaced in place has new rows that the
	# previous stack's done issues no longer match, and that's not an error.
	vs_prev_layer=""
	while IFS="$PJ_ISSUES_FS" read -r vs_file _ vs_branch vs_ref vs_layer _; do
		[ -n "$vs_file" ] || continue
		[ "$vs_ref" = "$vs_plan" ] || continue
		if [ -z "$vs_layer" ]; then
			pj_issues_stack_problem "$vs_file: '## Plan section' names no 'Layer N'"
			continue
		fi
		if [ -n "$vs_prev_layer" ] && [ "$vs_layer" -le "$vs_prev_layer" ]; then
			pj_issues_stack_problem "$vs_file: Layer $vs_layer comes after Layer $vs_prev_layer in issue order -- issues must be numbered in the plan's layer order"
		fi
		vs_prev_layer="$vs_layer"

		[ -n "$vs_plan_file" ] || continue
		vs_row="$(pj_issues_plan_layer_branch "$vs_plan_file" "$vs_layer")"
		if [ -z "$vs_row" ]; then
			pj_issues_stack_problem "$vs_file: the plan has no Stack row $vs_layer"
		elif [ -n "$vs_branch" ] && [ "$vs_branch" != "$vs_row" ]; then
			pj_issues_stack_problem "$vs_file: branch '$vs_branch' differs from the plan's Stack row $vs_layer ('$vs_row')"
		fi
	done <<-EOF
		$vs_open_recs
	EOF

	# Blocked by forms a single chain, each open layer on the one below it.
	vs_prev=""
	vs_blocker_seen="
"
	while IFS="$PJ_ISSUES_FS" read -r vs_file _ _ _ _ vs_blockers _; do
		[ -n "$vs_file" ] || continue
		vs_count=0
		vs_open_blocker=""
		for vs_blocker in $vs_blockers; do
			vs_count=$((vs_count + 1))
			if [ -f "$vs_dir/$vs_blocker" ]; then
				vs_open_blocker="$vs_blocker"
			fi

			case "$vs_blocker_seen" in
				*"
$vs_blocker "*)
					vs_other="${vs_blocker_seen#*"
$vs_blocker "}"
					pj_issues_stack_problem "$vs_file: shares its blocker '$vs_blocker' with ${vs_other%%"
"*} -- the stack must be a single chain"
					;;
			esac
			vs_blocker_seen="$vs_blocker_seen$vs_blocker $vs_file
"
		done

		if [ "$vs_count" -gt 1 ]; then
			pj_issues_stack_problem "$vs_file: blocked by $vs_count issues -- a stack layer is blocked only by the layer below it"
		fi

		if [ -z "$vs_prev" ]; then
			if [ -n "$vs_open_blocker" ]; then
				pj_issues_stack_problem "$vs_file: the lowest open layer is blocked by open '$vs_open_blocker' -- it may only sit on a done issue, or nothing"
			fi
		elif [ -z "$vs_open_blocker" ]; then
			pj_issues_stack_problem "$vs_file: only the lowest open layer may be unblocked or blocked by a done issue -- this one belongs on '$vs_prev'"
		elif [ "$vs_count" -eq 1 ] && [ "$vs_open_blocker" != "$vs_prev" ]; then
			pj_issues_stack_problem "$vs_file: blocked by '$vs_open_blocker', but the layer below it is '$vs_prev'"
		fi

		vs_prev="${vs_file##*/}"
	done <<-EOF
		$vs_open_recs
	EOF

	[ "$vs_problems" -eq 0 ]
}
